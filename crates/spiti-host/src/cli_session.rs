use std::{
    collections::HashSet,
    env,
    path::Path,
    process::{Command, Stdio},
    time::{Duration, Instant},
};

use notes_peer::history::CommitActor;

use crate::write_tx::{EditSession, sha256_hex};

/// Maximum `session_id` length preserved verbatim by `notes_peer::history::format_agent_session_message`.
const MAX_ATTRIBUTED_SESSION_ID_CHARS: usize = 64;

/// Maximum parent-process hops walked when disambiguating inherited harness env vars.
const MAX_ANCESTOR_HOPS: usize = 16;

/// Upper bound on `mosaico session find <pubkey> --json` resolution on write commands.
const MOSAICO_LOOKUP_TIMEOUT: Duration = Duration::from_millis(1500);

/// Resolved caller identity for a `spiti` CLI invocation.
///
/// Separates two distinct concerns:
/// - `baseline_session_id`: local SQLite `session_read_baseline` key used for optimistic
///   concurrency across `spiti read` and whole-note `spiti edit` / delete.
/// - `attribution`: optional Loro `agent-session:` commit attribution (Changes UI, coalescing,
///   and `ignore_agent_edits` hook suppression). Never populated for plain human terminal
///   sessions (`TERM_SESSION_ID`, `ITERM_SESSION_ID`, `TMUX_PANE`, etc.).
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ResolvedCliSession {
    pub baseline_session_id: String,
    pub attribution: Option<EditSession>,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum Harness {
    Agy,
    Codex,
    ClaudeCode,
    Pi,
    Grok,
    Opencode,
    Goose,
    Hermes,
    Kimi,
}

impl Harness {
    const ALL: [Self; 9] = [
        Self::Agy,
        Self::Codex,
        Self::ClaudeCode,
        Self::Pi,
        Self::Grok,
        Self::Opencode,
        Self::Goose,
        Self::Hermes,
        Self::Kimi,
    ];

    fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "agy" | "antigravity" => Some(Self::Agy),
            "codex" => Some(Self::Codex),
            "claude-code" | "claude" => Some(Self::ClaudeCode),
            "pi" => Some(Self::Pi),
            "grok" => Some(Self::Grok),
            "opencode" => Some(Self::Opencode),
            "goose" => Some(Self::Goose),
            "hermes" => Some(Self::Hermes),
            "kimi" => Some(Self::Kimi),
            _ => None,
        }
    }

    fn prefix(self) -> &'static str {
        match self {
            Self::Agy => "agy",
            Self::Codex => "codex",
            Self::ClaudeCode => "claude",
            Self::Pi => "pi",
            Self::Grok => "grok",
            Self::Opencode => "opencode",
            Self::Goose => "goose",
            Self::Hermes => "hermes",
            Self::Kimi => "kimi",
        }
    }

    fn native_session_env_keys(self) -> &'static [&'static str] {
        match self {
            Self::Agy => &["ANTIGRAVITY_CONVERSATION_ID"],
            Self::Codex => &["CODEX_THREAD_ID"],
            Self::ClaudeCode => &["CLAUDE_CODE_SESSION_ID", "CLAUDE_SESSION_ID"],
            Self::Pi => &["PI_SESSION_ID"],
            Self::Grok => &["GROK_SESSION_ID"],
            Self::Opencode => &["OPENCODE_SESSION_ID"],
            Self::Goose => &["GOOSE_SESSION_ID"],
            Self::Hermes => &["HERMES_SESSION_ID"],
            Self::Kimi => &["KIMI_SESSION_ID"],
        }
    }

    fn native_session_value(self, env_get: &impl Fn(&str) -> Option<String>) -> Option<String> {
        self.native_session_env_keys()
            .iter()
            .find_map(|key| trimmed_var(env_get, key))
    }
}

/// Resolve the caller's CLI session identity from the current process environment
/// (and nearest harness ancestor only when needed to disambiguate inherited agent env vars).
///
/// Fast path for read commands: never shells out to `mosaico`.
pub fn resolve_current_cli_session() -> Option<ResolvedCliSession> {
    resolve_cli_session_with(|key| env::var(key).ok(), || find_nearest_ancestor_harness())
}

/// Resolve the caller's CLI session identity for write commands (`edit`, `apply`, `mv`, `attach`),
/// additionally enriching Mosaico actor identity (`CommitActor`) from env or bounded
/// `mosaico session find <pubkey> --json`.
pub fn resolve_current_cli_write_session() -> Option<ResolvedCliSession> {
    resolve_cli_write_session_with(
        |key| env::var(key).ok(),
        || find_nearest_ancestor_harness(),
        lookup_mosaico_session_by_pubkey,
    )
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) struct MosaicoSessionLookup {
    pub handle: String,
    pub title: Option<String>,
}

pub(crate) fn resolve_cli_write_session_with<E, A, L>(
    env_get: E,
    ancestor_harness_fn: A,
    mosaico_lookup_fn: L,
) -> Option<ResolvedCliSession>
where
    E: Fn(&str) -> Option<String>,
    A: FnOnce() -> Option<Harness>,
    L: FnOnce(&str) -> Option<MosaicoSessionLookup>,
{
    let (mut resolved, allow_mosaico_actor) =
        resolve_cli_session_inner(&env_get, ancestor_harness_fn)?;
    if !allow_mosaico_actor {
        return Some(resolved);
    }
    let Some(attribution) = resolved.attribution.as_mut() else {
        return Some(resolved);
    };
    if attribution.id == crate::hooks::HOOK_LOOPBACK_SESSION_ID {
        return Some(resolved);
    }
    let Some(pubkey) = trimmed_var(&env_get, "MOSAICO_PUBKEY") else {
        return Some(resolved);
    };

    if let Some(handle) = trimmed_var(&env_get, "MOSAICO_HANDLE")
        .or_else(|| trimmed_var(&env_get, "SPITI_ACTOR_HANDLE"))
        && let Some(actor) = CommitActor::new("mosaico", &pubkey, &handle)
    {
        attribution.actor = Some(actor);
        return Some(resolved);
    }

    if let Some(found) = mosaico_lookup_fn(&pubkey) {
        if let Some(actor) = CommitActor::new("mosaico", &pubkey, &found.handle) {
            attribution.actor = Some(actor);
        }
        if attribution.title.is_none() {
            attribution.title = found
                .title
                .map(|t| t.trim().to_owned())
                .filter(|t| !t.is_empty());
        }
    }
    Some(resolved)
}

fn lookup_mosaico_session_by_pubkey(pubkey: &str) -> Option<MosaicoSessionLookup> {
    let mut child = Command::new("mosaico")
        .args(["session", "find", pubkey, "--json"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let deadline = Instant::now() + MOSAICO_LOOKUP_TIMEOUT;
    loop {
        match child.try_wait() {
            Ok(Some(_)) => break,
            Ok(None) => {
                if Instant::now() >= deadline {
                    let _ = child.kill();
                    let _ = child.wait();
                    return None;
                }
                std::thread::sleep(Duration::from_millis(15));
            }
            Err(_) => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
        }
    }
    let output = child.wait_with_output().ok()?;
    if !output.status.success() {
        return None;
    }
    #[derive(serde::Deserialize)]
    struct MosaicoCliSessionRow {
        #[serde(default)]
        pubkey: Option<String>,
        #[serde(default)]
        npub: Option<String>,
        #[serde(default)]
        handle: Option<String>,
        #[serde(default)]
        title: Option<String>,
    }

    #[derive(serde::Deserialize)]
    struct MosaicoCliSessionsResponse {
        #[serde(default)]
        sessions: Vec<MosaicoCliSessionRow>,
    }

    let parsed: MosaicoCliSessionsResponse = serde_json::from_slice(&output.stdout).ok()?;
    let session = parsed
        .sessions
        .into_iter()
        .find(|row| row.pubkey.as_deref() == Some(pubkey) || row.npub.as_deref() == Some(pubkey))?;
    let handle = session
        .handle
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())?
        .to_owned();
    let title = session
        .title
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);
    Some(MosaicoSessionLookup { handle, title })
}

pub(crate) fn resolve_cli_session_with<E, A>(
    env_get: E,
    ancestor_harness_fn: A,
) -> Option<ResolvedCliSession>
where
    E: Fn(&str) -> Option<String>,
    A: FnOnce() -> Option<Harness>,
{
    resolve_cli_session_inner(env_get, ancestor_harness_fn).map(|(resolved, _)| resolved)
}

fn resolve_cli_session_inner<E, A>(
    env_get: E,
    ancestor_harness_fn: A,
) -> Option<(ResolvedCliSession, bool)>
where
    E: Fn(&str) -> Option<String>,
    A: FnOnce() -> Option<Harness>,
{
    let agent_proof = trimmed_var(&env_get, "AGENT_NSEC")
        .and_then(|nsec| notes_peer::nostr_identity::NostrKeypair::from_nsec(&nsec).ok())
        .map(|kp| {
            let now_ms = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0);
            notes_peer::nostr_identity::SignedAgentProof::sign(&kp, now_ms)
        });
    let explicit_title = trimmed_var(&env_get, "SPITI_SESSION_TITLE");

    // 0. Hook subprocess loopback marker always takes precedence so hook write-backs
    //    never re-trigger hooks locally or across P2P sync.
    if trimmed_var(&env_get, "SPITI_HOOK_LOOPBACK").as_deref() == Some("1") {
        let id = crate::hooks::HOOK_LOOPBACK_SESSION_ID.to_owned();
        return Some((
            ResolvedCliSession {
                baseline_session_id: id.clone(),
                attribution: Some(EditSession {
                    id,
                    title: explicit_title,
                    actor: None,
                    agent_proof,
                }),
            },
            false,
        ));
    }

    // 1. Explicit SPITI_SESSION_ID always wins verbatim (household-agent, scripts, tests)
    //    and must never inherit ambient Mosaico actor identity from an outer shell.
    if let Some(id) = trimmed_var(&env_get, "SPITI_SESSION_ID") {
        return Some((
            ResolvedCliSession {
                baseline_session_id: id.clone(),
                attribution: Some(EditSession {
                    id,
                    title: explicit_title,
                    actor: None,
                    agent_proof,
                }),
            },
            false,
        ));
    }

    // 2. Agent harness / Mosaico session fallback (provides both read-baseline and attribution).
    let mosaico_harness =
        trimmed_var(&env_get, "MOSAICO_OBSERVED_HARNESS").and_then(|v| Harness::parse(&v));
    let mosaico_id = trimmed_var(&env_get, "MOSAICO_PTY_SESSION")
        .or_else(|| trimmed_var(&env_get, "MOSAICO_ENDPOINT_ID"))
        .or_else(|| trimmed_var(&env_get, "MOSAICO_PUBKEY"));

    let native_matches: Vec<(Harness, String)> = Harness::ALL
        .iter()
        .filter_map(|&harness| {
            harness
                .native_session_value(&env_get)
                .map(|val| (harness, val))
        })
        .collect();

    if mosaico_harness.is_some() || mosaico_id.is_some() || !native_matches.is_empty() {
        let ancestor_harness = ancestor_harness_fn();
        let resolved = resolve_agent_session(
            ancestor_harness,
            mosaico_harness,
            mosaico_id.as_deref(),
            &native_matches,
            explicit_title,
            agent_proof,
        )?;
        let allow_mosaico_actor = match (ancestor_harness, mosaico_harness) {
            (Some(active), Some(mh)) => active == mh,
            _ => true,
        };
        return Some((resolved, allow_mosaico_actor));
    }

    if let Some(proof) = agent_proof {
        let id = format!("agent:{}", proof.npub);
        return Some((
            ResolvedCliSession {
                baseline_session_id: id.clone(),
                attribution: Some(EditSession {
                    id,
                    title: explicit_title,
                    agent_proof: Some(proof),
                    actor: None,
                }),
            },
            false,
        ));
    }

    // 3. Interactive terminal/multiplexer fallback (read-baseline ONLY; never attributed as Agent).
    resolve_terminal_baseline(&env_get).map(|baseline_session_id| {
        (
            ResolvedCliSession {
                baseline_session_id,
                attribution: None,
            },
            false,
        )
    })
}

fn resolve_agent_session(
    ancestor_harness: Option<Harness>,
    mosaico_harness: Option<Harness>,
    mosaico_id: Option<&str>,
    native_matches: &[(Harness, String)],
    title: Option<String>,
    agent_proof: Option<notes_peer::nostr_identity::SignedAgentProof>,
) -> Option<ResolvedCliSession> {
    let find_native = |target: Harness| -> Option<&str> {
        native_matches
            .iter()
            .find(|(h, _)| *h == target)
            .map(|(_, v)| v.as_str())
    };

    let make_agent = |id: String| -> ResolvedCliSession {
        ResolvedCliSession {
            baseline_session_id: id.clone(),
            attribution: Some(EditSession {
                id,
                title,
                agent_proof,
                actor: None,
            }),
        }
    };

    if let Some(active) = ancestor_harness {
        if let Some(raw) = find_native(active) {
            return normalize_prefixed_id(active.prefix(), raw).map(make_agent);
        }
        let other_native_present = native_matches.iter().any(|(h, _)| *h != active);
        if mosaico_harness == Some(active) || (mosaico_harness.is_none() && !other_native_present) {
            if let Some(mid) = mosaico_id {
                return normalize_prefixed_id("mosaico", mid).map(make_agent);
            }
        }
        // An unidentifiable child harness was launched inside another agent's environment.
        // Fail closed instead of stealing the parent/ancestor agent's session or terminal ID.
        return None;
    }

    if let Some(mh) = mosaico_harness {
        if let Some(raw) = find_native(mh) {
            return normalize_prefixed_id(mh.prefix(), raw).map(make_agent);
        }
        if let Some(mid) = mosaico_id {
            return normalize_prefixed_id("mosaico", mid).map(make_agent);
        }
        return None;
    }

    if native_matches.len() == 1 {
        let (harness, ref raw) = native_matches[0];
        return normalize_prefixed_id(harness.prefix(), raw).map(make_agent);
    }

    if let Some(mid) = mosaico_id {
        return normalize_prefixed_id("mosaico", mid).map(make_agent);
    }

    // Multiple conflicting native harness env vars with no active-harness disambiguator:
    // fail closed rather than guessing the wrong session.
    None
}

fn resolve_terminal_baseline(env_get: &impl Fn(&str) -> Option<String>) -> Option<String> {
    // Innermost multiplexer pane takes precedence over outer terminal tab/window so
    // sibling panes in one terminal window never share a read baseline.
    if let Some(pane) = trimmed_var(env_get, "TMUX_PANE") {
        let scoped = match trimmed_var(env_get, "TMUX") {
            Some(tmux) => {
                // TMUX format: "<socket_path>,<server_pid>,<session_idx>"
                let server = tmux.rsplit_once(',').map_or(tmux.as_str(), |(s, _)| s);
                format!("tmux:{server}:{pane}")
            }
            None => format!("tmux-pane:{pane}"),
        };
        return normalize_prefixed_id("term", &scoped);
    }
    if let Some(pane) = trimmed_var(env_get, "ZELLIJ_PANE_ID") {
        let scoped = match trimmed_var(env_get, "ZELLIJ_SESSION_NAME") {
            Some(session) => format!("zellij:{session}:{pane}"),
            None => format!("zellij:{pane}"),
        };
        return normalize_prefixed_id("term", &scoped);
    }
    if let Some(sty) = trimmed_var(env_get, "STY") {
        let scoped = match trimmed_var(env_get, "WINDOW") {
            Some(win) => format!("screen:{sty}:{win}"),
            None => format!("screen:{sty}"),
        };
        return normalize_prefixed_id("term", &scoped);
    }
    if let Some(pane) = trimmed_var(env_get, "WEZTERM_PANE") {
        return normalize_prefixed_id("term", &format!("wezterm:{pane}"));
    }
    if let Some(win) = trimmed_var(env_get, "KITTY_WINDOW_ID") {
        return normalize_prefixed_id("term", &format!("kitty:{win}"));
    }
    if let Some(id) = trimmed_var(env_get, "ITERM_SESSION_ID") {
        return normalize_prefixed_id("term", &format!("iterm:{id}"));
    }
    if let Some(id) = trimmed_var(env_get, "TERM_SESSION_ID") {
        return normalize_prefixed_id("term", &format!("term-session:{id}"));
    }
    if let Some(id) = trimmed_var(env_get, "WT_SESSION") {
        return normalize_prefixed_id("term", &format!("wt:{id}"));
    }
    None
}

/// Produce a deterministic, collision-resistant ID prefixed with `prefix-` that always fits
/// within Loro's 64-char `agent-session:` ID limit and never contains `:` or control chars.
fn normalize_prefixed_id(prefix: &str, raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let clean_verbatim = trimmed.chars().all(|c| !c.is_control() && c != ':')
        && prefix.chars().count() + 1 + trimmed.chars().count() <= MAX_ATTRIBUTED_SESSION_ID_CHARS;
    if clean_verbatim {
        Some(format!("{prefix}-{trimmed}"))
    } else {
        let digest = sha256_hex(trimmed);
        Some(format!("{prefix}-{}", &digest[..32]))
    }
}

fn trimmed_var(env_get: &impl Fn(&str) -> Option<String>, key: &str) -> Option<String> {
    env_get(key)
        .map(|v| v.trim().to_owned())
        .filter(|v| !v.is_empty())
}

fn find_nearest_ancestor_harness() -> Option<Harness> {
    let mut pid = read_parent_and_args(std::process::id())?.0;
    let mut seen = HashSet::new();
    for _ in 0..MAX_ANCESTOR_HOPS {
        if pid <= 1 || !seen.insert(pid) {
            return None;
        }
        let (ppid, args) = read_parent_and_args(pid)?;
        if let Some(harness) = classify_harness_argv(&args) {
            return Some(harness);
        }
        pid = ppid;
    }
    None
}

fn read_parent_and_args(pid: u32) -> Option<(u32, Vec<String>)> {
    #[cfg(target_os = "linux")]
    {
        if let Some(res) = read_linux_proc(pid) {
            return Some(res);
        }
    }
    read_ps_parent_and_args(pid)
}

#[cfg(target_os = "linux")]
fn read_linux_proc(pid: u32) -> Option<(u32, Vec<String>)> {
    let stat = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    let after_comm = stat.rsplit_once(") ")?.1;
    let ppid = after_comm.split_whitespace().nth(1)?.parse::<u32>().ok()?;
    let cmdline = std::fs::read(format!("/proc/{pid}/cmdline")).ok()?;
    let args = cmdline
        .split(|&b| b == 0)
        .filter(|part| !part.is_empty())
        .map(|part| String::from_utf8_lossy(part).into_owned())
        .collect::<Vec<_>>();
    Some((ppid, args))
}

fn read_ps_parent_and_args(pid: u32) -> Option<(u32, Vec<String>)> {
    let out = Command::new("ps")
        .args(["-o", "ppid=,args=", "-p", &pid.to_string()])
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let text = String::from_utf8(out.stdout).ok()?;
    let line = text.trim();
    if line.is_empty() {
        return None;
    }
    let mut parts = line.split_whitespace();
    let ppid = parts.next()?.parse::<u32>().ok()?;
    let args = parts.map(str::to_owned).collect::<Vec<_>>();
    Some((ppid, args))
}

pub(crate) fn classify_harness_argv(argv: &[String]) -> Option<Harness> {
    let exe = argv.first()?;
    let exe_base = executable_basename(exe).to_ascii_lowercase();
    match exe_base.as_str() {
        "agy" => return Some(Harness::Agy),
        "codex" => return Some(Harness::Codex),
        "claude" | "claude-agent-acp" => return Some(Harness::ClaudeCode),
        "pi" | "pi-coding-agent" => return Some(Harness::Pi),
        "grok" => return Some(Harness::Grok),
        "opencode" => return Some(Harness::Opencode),
        "goose" => return Some(Harness::Goose),
        "hermes" | "hermes-acp" => return Some(Harness::Hermes),
        "kimi" => return Some(Harness::Kimi),
        _ => {}
    }

    let is_js_runtime = matches!(exe_base.as_str(), "node" | "nodejs" | "bun" | "deno");
    if is_js_runtime {
        for arg in argv.iter().skip(1) {
            let lower = arg.to_ascii_lowercase();
            if lower.contains("/pi-coding-agent/")
                || lower.ends_with("/pi-coding-agent")
                || executable_basename(&lower) == "pi"
            {
                return Some(Harness::Pi);
            }
            if lower.contains("/@anthropic-ai/claude-code/")
                || lower.contains("claude-agent-acp")
                || executable_basename(&lower) == "claude"
            {
                return Some(Harness::ClaudeCode);
            }
            if lower.contains("/@openai/codex/") || executable_basename(&lower) == "codex" {
                return Some(Harness::Codex);
            }
            if lower.contains("/@moonshot-ai/kimi-code/") || executable_basename(&lower) == "kimi" {
                return Some(Harness::Kimi);
            }
        }
    }

    let is_python = exe_base.starts_with("python");
    if is_python {
        if let Some(script) = argv.get(1) {
            let script_base = executable_basename(script).to_ascii_lowercase();
            if matches!(script_base.as_str(), "hermes" | "hermes-acp") {
                return Some(Harness::Hermes);
            }
        }
    }

    None
}

fn executable_basename(path: &str) -> &str {
    Path::new(path)
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or(path)
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use super::*;

    fn env_map(pairs: &[(&str, &str)]) -> impl Fn(&str) -> Option<String> {
        let map: HashMap<String, String> = pairs
            .iter()
            .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
            .collect();
        move |key: &str| map.get(key).cloned()
    }

    #[test]
    fn explicit_spiti_session_id_wins_verbatim() {
        let resolved = resolve_cli_session_with(
            env_map(&[
                ("SPITI_SESSION_ID", "custom:session-1"),
                ("SPITI_SESSION_TITLE", "Kitchen research"),
                (
                    "ANTIGRAVITY_CONVERSATION_ID",
                    "cd7b5453-918d-41a4-b9f8-cc85445b81e4",
                ),
                ("PI_SESSION_ID", "stale-pi"),
                ("TERM_SESSION_ID", "w0t0p0:1234"),
            ]),
            || unreachable!("explicit SPITI_SESSION_ID must not inspect process ancestry"),
        )
        .expect("resolved");
        assert_eq!(resolved.baseline_session_id, "custom:session-1");
        assert_eq!(
            resolved.attribution,
            Some(EditSession {
                id: "custom:session-1".into(),
                title: Some("Kitchen research".into()),
                agent_proof: None,
                actor: None,
            })
        );
    }

    #[test]
    fn agy_dispatched_by_mosaico_ignores_leaked_pi_session_id() {
        let resolved = resolve_cli_session_with(
            env_map(&[
                (
                    "ANTIGRAVITY_CONVERSATION_ID",
                    "cd7b5453-918d-41a4-b9f8-cc85445b81e4",
                ),
                ("MOSAICO_OBSERVED_HARNESS", "agy"),
                (
                    "MOSAICO_ENDPOINT_ID",
                    "agy-1797404323-76586-a0ed904a8e15eac6-1",
                ),
                (
                    "MOSAICO_PUBKEY",
                    "17574644c2fdfe008d8ee146bba02c3457c79f9043ff350d3d714084e2773530",
                ),
                ("PI_SESSION_ID", "01a27d34-3a0f-728b-a41f-9a061c931a9e"),
            ]),
            || Some(Harness::Agy),
        )
        .expect("resolved");
        assert_eq!(
            resolved.baseline_session_id,
            "agy-cd7b5453-918d-41a4-b9f8-cc85445b81e4"
        );
        assert_eq!(
            resolved.attribution,
            Some(EditSession {
                id: "agy-cd7b5453-918d-41a4-b9f8-cc85445b81e4".into(),
                title: None,
                agent_proof: None,
                actor: None,
            })
        );
    }

    #[test]
    fn agy_subagent_is_isolated_from_parent_mosaico_session() {
        let parent = resolve_cli_session_with(
            env_map(&[
                ("ANTIGRAVITY_CONVERSATION_ID", "parent-conv-1"),
                ("ANTIGRAVITY_ROOT_CONVERSATION_ID", "parent-conv-1"),
                ("MOSAICO_OBSERVED_HARNESS", "agy"),
                ("MOSAICO_ENDPOINT_ID", "agy-ep-1"),
                ("MOSAICO_PUBKEY", "aaaa"),
            ]),
            || Some(Harness::Agy),
        )
        .expect("parent");
        let child = resolve_cli_session_with(
            env_map(&[
                ("ANTIGRAVITY_CONVERSATION_ID", "child-conv-2"),
                ("ANTIGRAVITY_ROOT_CONVERSATION_ID", "parent-conv-1"),
                ("MOSAICO_OBSERVED_HARNESS", "agy"),
                ("MOSAICO_ENDPOINT_ID", "agy-ep-1"),
                ("MOSAICO_PUBKEY", "aaaa"),
            ]),
            || Some(Harness::Agy),
        )
        .expect("child");
        assert_ne!(parent.baseline_session_id, child.baseline_session_id);
        assert_ne!(parent.attribution, child.attribution);
        assert_eq!(child.baseline_session_id, "agy-child-conv-2");
    }

    #[test]
    fn mosaico_claude_without_native_id_ignores_leaked_pi_session_id() {
        let resolved = resolve_cli_session_with(
            env_map(&[
                ("MOSAICO_OBSERVED_HARNESS", "claude-code"),
                ("MOSAICO_PTY_SESSION", "pty-claude-42"),
                ("MOSAICO_ENDPOINT_ID", "pty-claude-42"),
                (
                    "MOSAICO_PUBKEY",
                    "17574644c2fdfe008d8ee146bba02c3457c79f9043ff350d3d714084e2773530",
                ),
                ("PI_SESSION_ID", "01a27d34-3a0f-728b-a41f-9a061c931a9e"),
            ]),
            || Some(Harness::ClaudeCode),
        )
        .expect("resolved");
        assert_eq!(resolved.baseline_session_id, "mosaico-pty-claude-42");
        assert_eq!(
            resolved.attribution.as_ref().map(|s| s.id.as_str()),
            Some("mosaico-pty-claude-42")
        );
    }

    #[test]
    fn nested_codex_inside_mosaico_claude_uses_codex_thread_id() {
        let resolved = resolve_cli_session_with(
            env_map(&[
                ("CODEX_THREAD_ID", "01a25f2c-2fc3-7552-b5da-a56521d4e8ed"),
                ("MOSAICO_OBSERVED_HARNESS", "claude-code"),
                ("MOSAICO_PTY_SESSION", "pty-claude-42"),
            ]),
            || Some(Harness::Codex),
        )
        .expect("resolved");
        assert_eq!(
            resolved.baseline_session_id,
            "codex-01a25f2c-2fc3-7552-b5da-a56521d4e8ed"
        );
    }

    #[test]
    fn nested_unidentifiable_child_harness_fails_closed_instead_of_stealing_parent() {
        let resolved = resolve_cli_session_with(
            env_map(&[
                ("ANTIGRAVITY_CONVERSATION_ID", "parent-agy"),
                ("MOSAICO_OBSERVED_HARNESS", "agy"),
                ("MOSAICO_ENDPOINT_ID", "ep-agy"),
                ("TERM_SESSION_ID", "w0t0p0:parent-term"),
            ]),
            || Some(Harness::ClaudeCode),
        );
        assert_eq!(resolved, None);
    }

    #[test]
    fn conflicting_native_vars_without_disambiguator_fail_closed() {
        let resolved = resolve_cli_session_with(
            env_map(&[("PI_SESSION_ID", "pi-1"), ("CODEX_THREAD_ID", "codex-1")]),
            || None,
        );
        assert_eq!(resolved, None);
    }

    #[test]
    fn single_native_harness_var_works_without_ancestor_harness() {
        let resolved = resolve_cli_session_with(env_map(&[("PI_SESSION_ID", "pi-abc")]), || None)
            .expect("resolved");
        assert_eq!(resolved.baseline_session_id, "pi-pi-abc");
        assert_eq!(
            resolved.attribution.as_ref().map(|s| s.id.as_str()),
            Some("pi-pi-abc")
        );
    }

    #[test]
    fn human_terminal_sets_baseline_without_agent_attribution() {
        let resolved = resolve_cli_session_with(
            env_map(&[(
                "TERM_SESSION_ID",
                "w0t0p0:12345678-1234-1234-1234-1234567890AB",
            )]),
            || unreachable!("plain terminal must not inspect process ancestry"),
        )
        .expect("resolved");
        assert!(resolved.baseline_session_id.starts_with("term-"));
        assert!(resolved.baseline_session_id.len() <= MAX_ATTRIBUTED_SESSION_ID_CHARS);
        assert_eq!(resolved.attribution, None);
    }

    #[test]
    fn tmux_panes_in_same_iterm_tab_do_not_collide() {
        let pane_a = resolve_cli_session_with(
            env_map(&[
                ("ITERM_SESSION_ID", "w0t0p0:SAME"),
                ("TERM_SESSION_ID", "w0t0p0:SAME"),
                ("TMUX", "/private/tmp/tmux-501/default,1234,0"),
                ("TMUX_PANE", "%1"),
            ]),
            || None,
        )
        .expect("pane_a");
        let pane_b = resolve_cli_session_with(
            env_map(&[
                ("ITERM_SESSION_ID", "w0t0p0:SAME"),
                ("TERM_SESSION_ID", "w0t0p0:SAME"),
                ("TMUX", "/private/tmp/tmux-501/default,1234,0"),
                ("TMUX_PANE", "%2"),
            ]),
            || None,
        )
        .expect("pane_b");
        assert_ne!(pane_a.baseline_session_id, pane_b.baseline_session_id);
        assert_eq!(pane_a.attribution, None);
        assert_eq!(pane_b.attribution, None);
    }

    #[test]
    fn long_mosaico_pubkey_hashes_cleanly_within_64_char_loro_limit() {
        let pk1 = "17574644c2fdfe008d8ee146bba02c3457c79f9043ff350d3d714084e2773530";
        let pk2 = "17574644c2fdfe008d8ee146bba02c3457c79f9043ff350d3d714084e2773531";
        let r1 =
            resolve_cli_session_with(env_map(&[("MOSAICO_PUBKEY", pk1)]), || None).expect("r1");
        let r2 =
            resolve_cli_session_with(env_map(&[("MOSAICO_PUBKEY", pk2)]), || None).expect("r2");
        assert!(r1.baseline_session_id.len() <= MAX_ATTRIBUTED_SESSION_ID_CHARS);
        assert!(r2.baseline_session_id.len() <= MAX_ATTRIBUTED_SESSION_ID_CHARS);
        assert_ne!(r1.baseline_session_id, r2.baseline_session_id);
        assert!(!r1.baseline_session_id.contains(':'));
    }

    #[test]
    fn bare_environment_returns_none() {
        assert_eq!(
            resolve_cli_session_with(env_map(&[("SPITI_HOOK_ID", "my-hook")]), || None),
            None
        );
    }

    #[test]
    fn classify_harness_argv_matches_real_launch_shapes_without_false_positives() {
        let to_vec = |xs: &[&str]| xs.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>();
        assert_eq!(
            classify_harness_argv(&to_vec(&["agy", "acp"])),
            Some(Harness::Agy)
        );
        assert_eq!(
            classify_harness_argv(&to_vec(&["/Users/pablo/.codex/bin/codex", "app-server"])),
            Some(Harness::Codex)
        );
        assert_eq!(
            classify_harness_argv(&to_vec(&[
                "node",
                "/opt/homebrew/lib/node_modules/@earendil-works/pi-coding-agent/dist/cli.js"
            ])),
            Some(Harness::Pi)
        );
        assert_eq!(
            classify_harness_argv(&to_vec(&["python3", "/usr/local/bin/hermes-acp"])),
            Some(Harness::Hermes)
        );
        // Mosaico PTY supervisor wrapping agy must NOT be misclassified as agy itself.
        assert_eq!(
            classify_harness_argv(&to_vec(&[
                "/Users/pablo/.local/bin/mosaico",
                "__pty-supervisor",
                "--id",
                "agy-123",
                "--",
                "agy",
                "--dangerously-skip-permissions",
            ])),
            None
        );
    }

    #[test]
    fn write_session_resolves_mosaico_actor_from_env_fast_path() {
        let mut lookup_called = false;
        let resolved = resolve_cli_write_session_with(
            env_map(&[
                ("ANTIGRAVITY_CONVERSATION_ID", "conv-123"),
                ("MOSAICO_PUBKEY", "abcdef123456"),
                ("MOSAICO_HANDLE", "yonder-468-agy"),
            ]),
            || Some(Harness::Agy),
            |_| {
                lookup_called = true;
                None
            },
        )
        .expect("resolved");
        assert!(!lookup_called);
        let attr = resolved.attribution.expect("attribution");
        assert_eq!(attr.id, "agy-conv-123");
        assert_eq!(
            attr.actor,
            CommitActor::new("mosaico", "abcdef123456", "@yonder-468-agy")
        );
    }

    #[test]
    fn write_session_resolves_mosaico_actor_from_lookup_and_populates_title() {
        let resolved = resolve_cli_write_session_with(
            env_map(&[
                ("CODEX_THREAD_ID", "thread-9"),
                ("MOSAICO_PUBKEY", "pk-999"),
            ]),
            || Some(Harness::Codex),
            |pk| {
                assert_eq!(pk, "pk-999");
                Some(MosaicoSessionLookup {
                    handle: "@mesa-063-codex".to_owned(),
                    title: Some("Title projection".to_owned()),
                })
            },
        )
        .expect("resolved");
        let attr = resolved.attribution.expect("attribution");
        assert_eq!(attr.id, "codex-thread-9");
        assert_eq!(attr.title.as_deref(), Some("Title projection"));
        assert_eq!(
            attr.actor,
            CommitActor::new("mosaico", "pk-999", "@mesa-063-codex")
        );
    }

    #[test]
    fn write_session_degrades_honestly_when_mosaico_lookup_fails() {
        let resolved = resolve_cli_write_session_with(
            env_map(&[
                ("CODEX_THREAD_ID", "thread-9"),
                ("MOSAICO_PUBKEY", "pk-offline"),
            ]),
            || Some(Harness::Codex),
            |_| None,
        )
        .expect("resolved");
        let attr = resolved.attribution.expect("attribution");
        assert_eq!(attr.id, "codex-thread-9");
        assert_eq!(attr.actor, None);
    }

    #[test]
    fn write_session_never_attributes_plain_human_terminal() {
        let resolved = resolve_cli_write_session_with(
            env_map(&[("ITERM_SESSION_ID", "w0t0p0:HUMAN")]),
            || None,
            |_| {
                panic!("lookup must not run for human terminal sessions");
            },
        )
        .expect("resolved");
        assert_eq!(resolved.attribution, None);
    }

    #[test]
    fn write_session_does_not_attach_ambient_mosaico_actor_to_explicit_session_or_mismatched_harness()
     {
        let explicit = resolve_cli_write_session_with(
            env_map(&[
                ("SPITI_SESSION_ID", "nightly-bot"),
                ("MOSAICO_PUBKEY", "pk-ambient"),
                ("MOSAICO_HANDLE", "@ambient-agent"),
            ]),
            || None,
            |_| panic!("lookup must not run for explicit SPITI_SESSION_ID"),
        )
        .expect("explicit");
        let explicit_attr = explicit.attribution.expect("attr");
        assert_eq!(explicit_attr.id, "nightly-bot");
        assert_eq!(explicit_attr.actor, None);

        let child = resolve_cli_write_session_with(
            env_map(&[
                ("CODEX_THREAD_ID", "codex-child-1"),
                ("MOSAICO_OBSERVED_HARNESS", "agy"),
                ("MOSAICO_PUBKEY", "pk-parent-agy"),
                ("MOSAICO_HANDLE", "@parent-agy"),
            ]),
            || Some(Harness::Codex),
            |_| {
                panic!(
                    "lookup must not run when child harness disagrees with MOSAICO_OBSERVED_HARNESS"
                )
            },
        )
        .expect("child");
        let child_attr = child.attribution.expect("attr");
        assert_eq!(child_attr.id, "codex-codex-child-1");
        assert_eq!(child_attr.actor, None);
    }

    #[test]
    fn write_session_falls_back_to_lookup_when_env_handle_is_invalid() {
        let resolved = resolve_cli_write_session_with(
            env_map(&[
                ("CODEX_THREAD_ID", "thread-2"),
                ("MOSAICO_PUBKEY", "pk-valid"),
                ("MOSAICO_HANDLE", "@"),
            ]),
            || Some(Harness::Codex),
            |_| {
                Some(MosaicoSessionLookup {
                    handle: "@recovered-codex".to_owned(),
                    title: None,
                })
            },
        )
        .expect("resolved");
        let attr = resolved.attribution.expect("attr");
        assert_eq!(
            attr.actor,
            CommitActor::new("mosaico", "pk-valid", "@recovered-codex")
        );
    }
}

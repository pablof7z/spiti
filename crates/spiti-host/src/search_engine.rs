use std::{
    collections::{HashMap, HashSet},
    env,
    ffi::OsStr,
    io::{Read, Write},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    thread,
    time::{Duration, Instant},
};

use anyhow::{Context, Result, bail, ensure};
use notes_peer::{
    LogicalPathMapping, PeerRoster, SearchNote, logical_path::PathResolver,
    workspace_path::WorkspacePath,
};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::{
    cli_path::sanitize_search_result,
    outline::{CapturedReadNote, DocumentOutline},
    workspace_peer::NoteListItem,
};

/// A member record passed to `spiti-search-engine` for `"me"` / `@mention` / `assigned` rules.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct SearchMember {
    pub id: String,
    pub name: String,
    pub detail: Option<String>,
    pub active: bool,
    pub hidden: bool,
}

/// Roster and property schema context passed to `spiti-search-engine`.
#[derive(Clone, Debug, Default)]
pub struct SearchRoster {
    pub current_member_id: Option<String>,
    pub(crate) members: Vec<SearchMember>,
    pub property_types: std::collections::HashMap<String, String>,
}

impl SearchRoster {
    pub(crate) fn from_parts(
        roster: Option<PeerRoster>,
        property_types: HashMap<String, String>,
    ) -> Self {
        Self {
            current_member_id: roster.as_ref().and_then(|r| r.current_member_id.clone()),
            members: roster
                .map(|r| {
                    r.members
                        .into_iter()
                        .map(|member| SearchMember {
                            id: member.id,
                            name: member.name,
                            detail: member.detail,
                            active: member.active,
                            hidden: member.hidden,
                        })
                        .collect()
                })
                .unwrap_or_default(),
            property_types,
        }
    }
}

/// Note content as consumed by the evaluator. Storage metadata stays in notes-peer.
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchEngineNote {
    pub path: String,
    #[serde(rename = "text")]
    pub markdown: String,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    pub properties: HashMap<String, notes_peer::property_schema::PropertyObservation>,
}

impl From<SearchNote> for SearchEngineNote {
    fn from(note: SearchNote) -> Self {
        Self {
            path: note.path,
            markdown: note.markdown,
            created_at_ms: note.created_at_ms,
            updated_at_ms: note.updated_at_ms,
            properties: note.properties,
        }
    }
}

/// Owned snapshot payload exchanged between `ControlRequest::SearchSnapshot`, CLI search,
/// and `spiti-search-engine`.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchSnapshotPayload {
    pub group: String,
    #[serde(rename = "group_id")]
    pub group_id: String,
    #[serde(default)]
    pub member_id: Option<String>,
    #[serde(default)]
    pub members: Vec<SearchMember>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub presence: Option<Vec<Value>>,
    #[serde(default)]
    pub property_types: HashMap<String, String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub unavailable_property_keys: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub match_only: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub match_path: Option<String>,
    #[serde(default)]
    pub notes: Vec<SearchEngineNote>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub view_definitions: Vec<notes_peer::view_definition::ViewDefinition>,
    #[serde(default)]
    pub catalog_mappings: Vec<notes_peer::LogicalPathMapping>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub view: Option<Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub view_path: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub extra_text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub time_zone: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub note_query: Option<Value>,
    pub now_ms: i64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchEvalEntry {
    pub path: String,
    pub title: String,
    pub kind: String,
    #[serde(default)]
    pub tags: Vec<String>,
    pub updated_at_ms: i64,
    pub is_archived: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchEvalTodoItem {
    pub id: String,
    pub text: String,
    pub level: i64,
    pub is_checked: bool,
    #[serde(default)]
    pub parent_id: Option<String>,
    #[serde(default)]
    pub link_target: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchEvalTodoGroup {
    pub path: String,
    pub title: String,
    #[serde(default)]
    pub items: Vec<SearchEvalTodoItem>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchEvalCalendarItem {
    pub id: String,
    pub path: String,
    pub title: String,
    pub property_key: String,
    pub property_type: String,
    pub start_ms: i64,
    pub end_ms: i64,
    pub is_all_day: bool,
}

/// Typed 6-field response emitted by `spiti-search-engine`.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchEvalResponse {
    #[serde(default)]
    pub matching_count: usize,
    #[serde(default)]
    pub matching_note_paths: Vec<String>,
    #[serde(default)]
    pub entries: Vec<SearchEvalEntry>,
    #[serde(default)]
    pub todo_groups: Vec<SearchEvalTodoGroup>,
    #[serde(default)]
    pub calendar_items: Vec<SearchEvalCalendarItem>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kanban_board: Option<Value>,
}

/// Typed CLI output for `spiti search`.
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchCommandOutput {
    pub group: String,
    #[serde(flatten)]
    pub result: SearchEvalResponse,
}

pub enum StderrMode {
    Inherit,
    Capture {
        max_bytes: usize,
        snippet_bytes: usize,
    },
}

pub struct SearchEnginePolicy {
    pub timeout: Option<Duration>,
    pub max_stdout_bytes: Option<usize>,
    pub stderr_mode: StderrMode,
}

/// Runs `spiti-search-engine` with the given serializable request and execution policy,
/// decoding stdout once into `SearchEvalResponse`.
pub fn evaluate<R: Serialize>(
    engine_path: &Path,
    request: &R,
    policy: SearchEnginePolicy,
) -> Result<SearchEvalResponse> {
    let input_bytes =
        serde_json::to_vec(request).context("serialize spiti-search-engine payload")?;
    evaluate_bytes(engine_path, input_bytes, policy)
}

/// Runs `spiti-search-engine` with pre-serialized request bytes and execution policy,
/// decoding stdout once into `SearchEvalResponse`.
pub fn evaluate_bytes(
    engine_path: &Path,
    input_bytes: Vec<u8>,
    policy: SearchEnginePolicy,
) -> Result<SearchEvalResponse> {
    let mut cmd = Command::new(engine_path);
    cmd.stdin(Stdio::piped()).stdout(Stdio::piped());
    match policy.stderr_mode {
        StderrMode::Inherit => {
            cmd.stderr(Stdio::inherit());
        }
        StderrMode::Capture { .. } => {
            cmd.stderr(Stdio::piped());
        }
    }
    let mut child = cmd
        .spawn()
        .with_context(|| format!("spawn spiti-search-engine at {}", engine_path.display()))?;

    let max_stdout = policy.max_stdout_bytes;
    let stdout_handle = child.stdout.take().map(|mut stdout| {
        thread::spawn(move || {
            let mut captured = Vec::new();
            let mut chunk = [0u8; 4096];
            loop {
                match stdout.read(&mut chunk) {
                    Ok(0) => break,
                    Ok(n) => {
                        if let Some(limit) = max_stdout {
                            let remaining = limit.saturating_sub(captured.len());
                            if remaining > 0 {
                                captured.extend_from_slice(&chunk[..n.min(remaining)]);
                            }
                        } else {
                            captured.extend_from_slice(&chunk[..n]);
                        }
                    }
                    Err(err) if err.kind() == std::io::ErrorKind::Interrupted => continue,
                    Err(_) => break,
                }
            }
            captured
        })
    });

    let stderr_capture_cfg = match policy.stderr_mode {
        StderrMode::Inherit => None,
        StderrMode::Capture {
            max_bytes,
            snippet_bytes,
        } => Some((max_bytes, snippet_bytes)),
    };
    let stderr_handle = stderr_capture_cfg.and_then(|(max_bytes, _)| {
        child.stderr.take().map(|mut stderr| {
            thread::spawn(move || {
                let mut captured = Vec::new();
                let mut chunk = [0u8; 4096];
                loop {
                    match stderr.read(&mut chunk) {
                        Ok(0) => break,
                        Ok(n) => {
                            let remaining = max_bytes.saturating_sub(captured.len());
                            if remaining > 0 {
                                captured.extend_from_slice(&chunk[..n.min(remaining)]);
                            }
                        }
                        Err(err) if err.kind() == std::io::ErrorKind::Interrupted => continue,
                        Err(_) => break,
                    }
                }
                String::from_utf8_lossy(&captured).trim().to_owned()
            })
        })
    });

    let stdin_handle = child.stdin.take().map(|mut stdin| {
        thread::spawn(move || stdin.write_all(&input_bytes).and_then(|_| stdin.flush()))
    });

    let status = if let Some(limit) = policy.timeout {
        let deadline = Instant::now() + limit;
        let mut timed_out = false;
        let exit_status = loop {
            match child.try_wait() {
                Ok(Some(status)) => break Some(status),
                Ok(None) => {
                    if Instant::now() >= deadline {
                        timed_out = true;
                        let _ = child.kill();
                        let _ = child.wait();
                        break None;
                    }
                    thread::sleep(Duration::from_millis(20));
                }
                Err(_) => {
                    let _ = child.kill();
                    let _ = child.wait();
                    break None;
                }
            }
        };
        if timed_out {
            bail!("spiti-search-engine timed out after {}s", limit.as_secs());
        }
        exit_status.context("failed waiting for spiti-search-engine")?
    } else {
        child
            .wait()
            .context("failed waiting for spiti-search-engine")?
    };

    let stdin_res = stdin_handle.and_then(|h| h.join().ok());
    let stdout_bytes = stdout_handle
        .and_then(|h| h.join().ok())
        .unwrap_or_default();
    let stderr_text = stderr_handle
        .and_then(|h| h.join().ok())
        .unwrap_or_default();

    if !status.success() {
        if let Some((_, snippet_bytes)) = stderr_capture_cfg {
            let detail = if stderr_text.is_empty() {
                format!("exited with status {}", status.code().unwrap_or(-1))
            } else {
                truncate_utf8_snippet(&stderr_text, snippet_bytes)
            };
            bail!("spiti-search-engine failed: {detail}");
        }
        bail!("Spiti search evaluator failed");
    }

    if let Some(Err(err)) = stdin_res {
        return Err(err).context("send query to search evaluator");
    }

    serde_json::from_slice(&stdout_bytes).context("invalid JSON from spiti-search-engine")
}

fn truncate_utf8_snippet(s: &str, max_bytes: usize) -> String {
    if s.len() <= max_bytes {
        return s.to_owned();
    }
    let mut end = max_bytes;
    while end > 0 && !s.is_char_boundary(end) {
        end -= 1;
    }
    format!("{}...", &s[..end])
}

pub enum QueryRead {
    Markdown(String),
    Json(Value),
}

pub struct EvaluatedSearch {
    pub group: String,
    result: SearchEvalResponse,
    resolver: PathResolver,
    active_paths: HashSet<String>,
    notes: HashMap<String, SearchEngineNote>,
}

impl EvaluatedSearch {
    pub fn from_snapshot(
        snapshot: SearchSnapshotPayload,
        result: SearchEvalResponse,
    ) -> Result<Self> {
        let mappings = snapshot
            .catalog_mappings
            .into_iter()
            .map(LogicalPathMapping::into_path_info)
            .collect::<Result<Vec<_>>>()?;
        let active_paths = mappings
            .iter()
            .map(|mapping| mapping.storage_path.comparison_key())
            .collect();
        let notes = snapshot
            .notes
            .into_iter()
            .map(|note| (note.path.clone(), note))
            .collect();
        Ok(Self {
            group: snapshot.group,
            result,
            resolver: PathResolver::from_resolved_paths(mappings),
            active_paths,
            notes,
        })
    }

    pub fn into_search_result(mut self) -> SearchCommandOutput {
        sanitize_search_result(&mut self.result, &self.resolver);
        SearchCommandOutput {
            group: self.group,
            result: self.result,
        }
    }

    fn selected_notes(&self) -> Result<Vec<&SearchEngineNote>> {
        self.result
            .entries
            .iter()
            .map(|entry| {
                self.notes
                    .get(&entry.path)
                    .context("search result has no captured note")
            })
            .collect()
    }

    pub fn list(&self) -> Result<Vec<NoteListItem>> {
        self.selected_notes()?
            .into_iter()
            .map(|note| {
                let path = WorkspacePath::parse(&note.path)?;
                Ok(NoteListItem {
                    path: self.resolver.logical_for_storage(&path).as_str().to_owned(),
                    created_at_ms: note.created_at_ms,
                    updated_at_ms: note.updated_at_ms,
                    created_by: note.properties.get("created_by").and_then(|observation| {
                        notes_peer::property_schema::parse_member_reference(&observation.raw)
                            .map(|(id, _)| id)
                    }),
                })
            })
            .collect()
    }

    pub fn read(&self, structured: bool) -> Result<QueryRead> {
        let matches = self.selected_notes()?;
        ensure!(!matches.is_empty(), "no notes match the query");
        ensure!(
            matches.len() == 1,
            "query matches multiple notes; narrow it or use --limit 1"
        );
        let captured = matches[0];
        if !structured {
            return Ok(QueryRead::Markdown(captured.markdown.clone()));
        }
        let path = WorkspacePath::parse(&captured.path)?;
        let mut rendered = DocumentOutline::render_captured_note(
            &path,
            &captured.markdown,
            0,
            &self.resolver,
            &captured.properties,
            &|path| self.active_paths.contains(&path.comparison_key()),
            &|path| {
                Ok(self.notes.get(path.as_str()).map(|note| CapturedReadNote {
                    markdown: note.markdown.clone(),
                    properties: note.properties.clone(),
                }))
            },
        )?;
        rendered["created_at_ms"] = captured.created_at_ms.into();
        rendered["updated_at_ms"] = captured.updated_at_ms.into();
        Ok(QueryRead::Json(rendered))
    }
}

pub(crate) fn engine_presence(item: notes_peer::PeerNotePresence) -> Value {
    serde_json::json!({
        "path": item.path,
        "activeCount": item.active.len(),
        "lastSeenMs": item.last_seen_ms,
        "lastEndpoint": item.last_endpoint,
        "lastPresentity": item.last_presentity,
        "lastName": item.last_name,
        "active": item.active.into_iter().map(|peer| serde_json::json!({
            "endpoint": peer.endpoint,
            "presentity": peer.presentity,
            "name": peer.name,
            "editing": peer.editing,
            "activity": peer.activity,
        })).collect::<Vec<_>>(),
    })
}

/// Wire request shared by CLI search and hook evaluation.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct SearchEngineRequest<'a> {
    #[serde(rename = "group_id")]
    pub group_id: String,
    pub member_id: Option<String>,
    pub members: Vec<SearchMember>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub presence: Option<Vec<Value>>,
    pub property_types: HashMap<String, String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub unavailable_property_keys: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub match_only: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub match_path: Option<String>,
    pub notes: Vec<SearchEngineNote>,
    #[serde(skip_serializing_if = "<[notes_peer::view_definition::ViewDefinition]>::is_empty")]
    pub view_definitions: &'a [notes_peer::view_definition::ViewDefinition],
    pub catalog_mappings: &'a [notes_peer::LogicalPathMapping],
    #[serde(skip_serializing_if = "Option::is_none")]
    pub view: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub view_path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub time_zone: Option<&'a str>,
    pub now_ms: i64,
}

/// Resolves the `spiti-search-engine` executable path, checking `SPITI_SEARCH_ENGINE`
/// first, then a sibling binary beside the current executable, then `PATH`, and on
/// macOS/Catalyst standard local CLI install directories (including `~/.cargo/bin`).
pub fn resolve_search_engine_path() -> Result<PathBuf> {
    let override_path = env::var_os("SPITI_SEARCH_ENGINE");
    let current_exe = env::current_exe().context("resolve current executable path")?;
    let path_env = env::var_os("PATH");
    let home = env::var_os("HOME");
    resolve_search_engine_path_with(
        override_path.as_deref(),
        &current_exe,
        path_env.as_deref(),
        home.as_deref(),
    )
}

fn resolve_search_engine_path_with(
    override_path: Option<&OsStr>,
    current_exe: &Path,
    path_env: Option<&OsStr>,
    home: Option<&OsStr>,
) -> Result<PathBuf> {
    if let Some(override_path) = override_path.filter(|v| !v.is_empty()) {
        let path = PathBuf::from(override_path);
        ensure!(
            path.is_file(),
            "spiti-search-engine not found at {} (set SPITI_SEARCH_ENGINE or install beside spiti)",
            path.display()
        );
        return Ok(path);
    }

    let sibling = current_exe.with_file_name("spiti-search-engine");
    if sibling.is_file() {
        return Ok(sibling);
    }

    if let Some(path_env) = path_env.filter(|v| !v.is_empty()) {
        for dir in env::split_paths(path_env) {
            if dir.as_os_str().is_empty() {
                continue;
            }
            let candidate = dir.join("spiti-search-engine");
            if candidate.is_file() {
                return Ok(candidate);
            }
        }
    }

    #[cfg(any(target_os = "macos", target_abi = "macabi"))]
    {
        let mut candidates = Vec::new();
        if let Some(home) = home.filter(|v| !v.is_empty()) {
            let home_dir = PathBuf::from(home);
            candidates.push(home_dir.join(".local/bin/spiti-search-engine"));
            candidates.push(home_dir.join(".cargo/bin/spiti-search-engine"));
        }
        candidates.push(PathBuf::from("/opt/homebrew/bin/spiti-search-engine"));
        candidates.push(PathBuf::from("/usr/local/bin/spiti-search-engine"));
        for candidate in candidates {
            if candidate.is_file() {
                return Ok(candidate);
            }
        }
    }

    #[cfg(not(any(target_os = "macos", target_abi = "macabi")))]
    let _ = home;

    bail!(
        "spiti-search-engine not found at {} (set SPITI_SEARCH_ENGINE or install beside spiti)",
        sibling.display()
    );
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use tempfile::TempDir;

    #[test]
    fn resolves_from_path_when_not_beside_exe() {
        let tmp = TempDir::new().unwrap();
        let app_exe = tmp.path().join("Spiti+.app/Contents/MacOS/Spiti");
        let bin_dir = tmp.path().join("custom-bin");
        fs::create_dir_all(&bin_dir).unwrap();
        let engine = bin_dir.join("spiti-search-engine");
        fs::write(&engine, b"").unwrap();

        let path_env = env::join_paths([&bin_dir]).unwrap();
        let resolved =
            resolve_search_engine_path_with(None, &app_exe, Some(path_env.as_os_str()), None)
                .unwrap();
        assert_eq!(resolved, engine);
    }

    #[cfg(any(target_os = "macos", target_abi = "macabi"))]
    #[test]
    fn resolves_from_cargo_bin_when_running_from_mac_app() {
        let tmp = TempDir::new().unwrap();
        let app_exe = tmp.path().join("Spiti+.app/Contents/MacOS/Spiti");
        let cargo_bin = tmp.path().join(".cargo/bin");
        fs::create_dir_all(&cargo_bin).unwrap();
        let engine = cargo_bin.join("spiti-search-engine");
        fs::write(&engine, b"").unwrap();

        let resolved = resolve_search_engine_path_with(
            None,
            &app_exe,
            Some(OsStr::new("/usr/bin:/bin")),
            Some(tmp.path().as_os_str()),
        )
        .unwrap();
        assert_eq!(resolved, engine);
    }
}

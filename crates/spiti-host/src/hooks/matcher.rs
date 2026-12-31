use std::{
    collections::{BTreeMap, HashMap, HashSet},
    path::PathBuf,
    sync::Arc,
};

use notes_peer::{frontmatter::normalized_key, spiti_extension_core::CommandInvocationContext};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use uuid::Uuid;

use crate::{
    cli_path::display_path_without_catalog,
    config::{HookAppCommand, HookConfig, HookContextField, HookEvent, slugify_group_name},
    search_engine::SearchRoster,
};

const DIFF_CONTEXT_LINES: usize = 2;
const DIFF_LCS_CELL_LIMIT: usize = 250_000;

#[derive(Clone, Copy)]
enum DiffOp {
    Equal(usize, usize),
    Delete(usize),
    Insert(usize),
}

/// Computes a unified line diff with 2 lines of context and `@@` hunk headers.
/// Returns `None` when `before` and `after` have identical lines.
/// Falls back to a linear `-`/`+` hunk if `lines_before * lines_after > 250_000`
/// on the changed middle region so pathological files stay O(N) fast.
pub fn unified_line_diff(before: &str, after: &str) -> Option<String> {
    if before == after {
        return None;
    }
    let a: Vec<&str> = before.lines().collect();
    let b: Vec<&str> = after.lines().collect();
    if a == b {
        return None;
    }

    let mut prefix = 0usize;
    while prefix < a.len() && prefix < b.len() && a[prefix] == b[prefix] {
        prefix += 1;
    }
    let mut suffix = 0usize;
    while suffix + prefix < a.len()
        && suffix + prefix < b.len()
        && a[a.len() - 1 - suffix] == b[b.len() - 1 - suffix]
    {
        suffix += 1;
    }

    let a_mid = &a[prefix..a.len() - suffix];
    let b_mid = &b[prefix..b.len() - suffix];

    let mut ops = Vec::with_capacity(a.len() + b.len());
    for i in 0..prefix {
        ops.push(DiffOp::Equal(i, i));
    }

    if a_mid.is_empty() {
        for j in 0..b_mid.len() {
            ops.push(DiffOp::Insert(prefix + j));
        }
    } else if b_mid.is_empty() {
        for i in 0..a_mid.len() {
            ops.push(DiffOp::Delete(prefix + i));
        }
    } else if a_mid.len().saturating_mul(b_mid.len()) <= DIFF_LCS_CELL_LIMIT {
        let m = a_mid.len();
        let n = b_mid.len();
        let cols = n + 1;
        let mut dp = vec![0u32; (m + 1) * cols];
        for i in (0..m).rev() {
            for j in (0..n).rev() {
                dp[i * cols + j] = if a_mid[i] == b_mid[j] {
                    dp[(i + 1) * cols + (j + 1)] + 1
                } else {
                    dp[(i + 1) * cols + j].max(dp[i * cols + (j + 1)])
                };
            }
        }
        let (mut i, mut j) = (0usize, 0usize);
        while i < m && j < n {
            if a_mid[i] == b_mid[j] {
                ops.push(DiffOp::Equal(prefix + i, prefix + j));
                i += 1;
                j += 1;
            } else if dp[(i + 1) * cols + j] >= dp[i * cols + (j + 1)] {
                ops.push(DiffOp::Delete(prefix + i));
                i += 1;
            } else {
                ops.push(DiffOp::Insert(prefix + j));
                j += 1;
            }
        }
        while i < m {
            ops.push(DiffOp::Delete(prefix + i));
            i += 1;
        }
        while j < n {
            ops.push(DiffOp::Insert(prefix + j));
            j += 1;
        }
    } else {
        for i in 0..a_mid.len() {
            ops.push(DiffOp::Delete(prefix + i));
        }
        for j in 0..b_mid.len() {
            ops.push(DiffOp::Insert(prefix + j));
        }
    }

    let a_suf_start = a.len() - suffix;
    let b_suf_start = b.len() - suffix;
    for k in 0..suffix {
        ops.push(DiffOp::Equal(a_suf_start + k, b_suf_start + k));
    }

    let mut hunks: Vec<(usize, usize)> = Vec::new();
    for (idx, op) in ops.iter().enumerate() {
        if matches!(op, DiffOp::Equal(_, _)) {
            continue;
        }
        let start = idx.saturating_sub(DIFF_CONTEXT_LINES);
        let end = (idx + DIFF_CONTEXT_LINES + 1).min(ops.len());
        if let Some(last) = hunks.last_mut()
            && start <= last.1
        {
            last.1 = last.1.max(end);
        } else {
            hunks.push((start, end));
        }
    }
    if hunks.is_empty() {
        return None;
    }

    let mut out = String::new();
    for (start, end) in hunks {
        let slice = &ops[start..end];
        let a_count = slice
            .iter()
            .filter(|op| matches!(op, DiffOp::Equal(_, _) | DiffOp::Delete(_)))
            .count();
        let b_count = slice
            .iter()
            .filter(|op| matches!(op, DiffOp::Equal(_, _) | DiffOp::Insert(_)))
            .count();

        let a_start = if a_count == 0 {
            ops[..start]
                .iter()
                .rev()
                .find_map(|op| match *op {
                    DiffOp::Equal(ai, _) | DiffOp::Delete(ai) => Some(ai + 1),
                    DiffOp::Insert(_) => None,
                })
                .unwrap_or(0)
        } else {
            slice
                .iter()
                .find_map(|op| match *op {
                    DiffOp::Equal(ai, _) | DiffOp::Delete(ai) => Some(ai + 1),
                    DiffOp::Insert(_) => None,
                })
                .unwrap_or(1)
        };
        let b_start = if b_count == 0 {
            ops[..start]
                .iter()
                .rev()
                .find_map(|op| match *op {
                    DiffOp::Equal(_, bi) | DiffOp::Insert(bi) => Some(bi + 1),
                    DiffOp::Delete(_) => None,
                })
                .unwrap_or(0)
        } else {
            slice
                .iter()
                .find_map(|op| match *op {
                    DiffOp::Equal(_, bi) | DiffOp::Insert(bi) => Some(bi + 1),
                    DiffOp::Delete(_) => None,
                })
                .unwrap_or(1)
        };

        use std::fmt::Write as _;
        let _ = writeln!(out, "@@ -{a_start},{a_count} +{b_start},{b_count} @@");
        for op in slice {
            match *op {
                DiffOp::Equal(ai, _) => {
                    let _ = writeln!(out, " {}", a[ai]);
                }
                DiffOp::Delete(ai) => {
                    let _ = writeln!(out, "-{}", a[ai]);
                }
                DiffOp::Insert(bi) => {
                    let _ = writeln!(out, "+{}", b[bi]);
                }
            }
        }
    }

    Some(out)
}

/// Matches a workspace note path against a glob pattern supporting `*` (single
/// segment), `**` (zero or more segments), and `?` (single non-slash char).
pub fn glob_matches(pattern: &str, path: &str) -> bool {
    let pat = pattern.trim().trim_start_matches('/');
    let target = path.trim().trim_start_matches('/');
    if pat.is_empty() {
        return target.is_empty();
    }
    let pat_segs: Vec<&str> = pat.split('/').collect();
    let path_segs: Vec<&str> = target.split('/').collect();

    // If any segment contains `**` mixed with other characters (e.g. `**.md`),
    // fall back to character-level glob matching.
    if pat_segs
        .iter()
        .any(|seg| seg.contains("**") && *seg != "**")
    {
        return glob_matches_chars(pat, target);
    }

    let n = pat_segs.len();
    let m = path_segs.len();
    let mut dp = vec![vec![false; m + 1]; n + 1];
    dp[0][0] = true;
    for i in 1..=n {
        if pat_segs[i - 1] == "**" {
            dp[i][0] = dp[i - 1][0];
        }
    }
    for i in 1..=n {
        for j in 1..=m {
            if pat_segs[i - 1] == "**" {
                dp[i][j] = dp[i - 1][j] || dp[i][j - 1];
            } else if segment_matches(pat_segs[i - 1], path_segs[j - 1]) {
                dp[i][j] = dp[i - 1][j - 1];
            }
        }
    }
    dp[n][m]
}

fn segment_matches(pattern: &str, text: &str) -> bool {
    let p: Vec<char> = pattern.chars().collect();
    let t: Vec<char> = text.chars().collect();
    let (mut pi, mut ti) = (0usize, 0usize);
    let mut star_pi: Option<usize> = None;
    let mut star_ti: usize = 0;

    while ti < t.len() {
        if pi < p.len() && (p[pi] == '?' || p[pi] == t[ti]) {
            pi += 1;
            ti += 1;
        } else if pi < p.len() && p[pi] == '*' {
            star_pi = Some(pi);
            star_ti = ti;
            pi += 1;
        } else if let Some(sp) = star_pi {
            pi = sp + 1;
            star_ti += 1;
            ti = star_ti;
        } else {
            return false;
        }
    }
    while pi < p.len() && p[pi] == '*' {
        pi += 1;
    }
    pi == p.len()
}

fn glob_matches_chars(pattern: &str, text: &str) -> bool {
    let p: Vec<char> = pattern.chars().collect();
    let t: Vec<char> = text.chars().collect();
    let n = p.len();
    let m = t.len();
    let mut dp = vec![vec![false; m + 1]; n + 1];
    dp[0][0] = true;
    for i in 1..=n {
        if p[i - 1] == '*' {
            dp[i][0] = dp[i - 1][0];
        }
    }
    for i in 1..=n {
        let is_double_star =
            p[i - 1] == '*' && ((i >= 2 && p[i - 2] == '*') || (i < n && p[i] == '*'));
        for j in 1..=m {
            if p[i - 1] == '*' {
                dp[i][j] = dp[i - 1][j] || ((is_double_star || t[j - 1] != '/') && dp[i][j - 1]);
            } else if (p[i - 1] == '?' && t[j - 1] != '/') || p[i - 1] == t[j - 1] {
                dp[i][j] = dp[i - 1][j - 1];
            }
        }
    }
    dp[n][m]
}

pub(super) fn scalar_value_string(value: &Value) -> String {
    match value {
        Value::String(s) => s.trim().to_owned(),
        Value::Number(n) => n.to_string(),
        Value::Bool(b) => {
            if *b {
                "true".to_owned()
            } else {
                "false".to_owned()
            }
        }
        Value::Null => String::new(),
        other => other.to_string(),
    }
}

pub fn group_matches(
    hook_group: Option<&str>,
    group_id: Uuid,
    group_name: Option<&str>,
    group_slug: Option<&str>,
) -> bool {
    let Some(selector) = hook_group.map(str::trim).filter(|s| !s.is_empty()) else {
        return true;
    };
    if selector == "*" {
        return true;
    }
    if selector.eq_ignore_ascii_case(&group_id.to_string()) {
        return true;
    }
    if let Some(slug) = group_slug
        && selector.eq_ignore_ascii_case(slug)
    {
        return true;
    }
    if let Some(name) = group_name {
        if selector.eq_ignore_ascii_case(name) {
            return true;
        }
        let derived = slugify_group_name(name);
        if !derived.is_empty() && selector.eq_ignore_ascii_case(&derived) {
            return true;
        }
    }
    false
}

/// Sentinel session ID stamped when a hook subprocess invokes `spiti` edits so
/// hook write-backs are deterministically suppressed even across P2P sync.
pub const HOOK_LOOPBACK_SESSION_ID: &str = "hook-loopback";

/// Explicit attribution of where a note mutation originated.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum EditOrigin {
    /// Unspecified origin (falls back to `is_local_device` + `agent_session_id`).
    #[default]
    Unknown,
    /// Interactive human edit inside the co-hosted GUI app (e.g. `Spiti+.app` on Mac).
    HumanUi,
    /// Local CLI or agent edit routed through the control socket.
    CliAgent,
    /// Mutation triggered by a hook subprocess (loopback).
    HookLoopback,
    /// Mutation received over P2P sync from a remote peer.
    Remote,
}

#[derive(Clone, Debug)]
pub struct NoteEventContext {
    pub event: HookEvent,
    pub group_id: Uuid,
    pub group_name: Option<String>,
    pub group_slug: Option<String>,
    pub note_id: Option<String>,
    pub path: String,
    pub logical_path: Option<String>,
    pub file_path: PathBuf,
    pub note_metadata: notes_peer::NoteMetadata,
    pub timestamp_ms: i64,
    pub content_sha256: Option<String>,
    pub author_id: Option<String>,
    pub author_name: Option<String>,
    pub agent_session_id: Option<String>,
    pub is_local_device: bool,
    pub edit_origin: EditOrigin,
    pub added_lines: u32,
    pub removed_lines: u32,
    pub frontmatter: BTreeMap<String, Value>,
    pub properties: HashMap<String, notes_peer::property_schema::PropertyObservation>,
    pub unavailable_property_keys: Vec<String>,
    pub search_roster: Arc<SearchRoster>,
    pub related_notes: Vec<notes_peer::SearchNote>,
    pub catalog_mappings_at_deletion: Option<Vec<notes_peer::LogicalPathMapping>>,
    pub presence: Option<notes_peer::PeerNotePresence>,
    pub attachment_kinds: Vec<notes_peer::workspace_path::AttachmentKind>,
    pub body: Option<String>,
    pub diff: Option<String>,
    pub archived_at_event: bool,
}

impl NoteEventContext {
    pub fn effective_logical_path(&self) -> String {
        self.logical_path
            .clone()
            .unwrap_or_else(|| display_path_without_catalog(&self.path))
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MatchDecision {
    pub matched: bool,
    pub reason: Option<String>,
}

impl MatchDecision {
    fn yes() -> Self {
        Self {
            matched: true,
            reason: None,
        }
    }

    fn no(reason: impl Into<String>) -> Self {
        Self {
            matched: false,
            reason: Some(reason.into()),
        }
    }
}

pub fn evaluate_hook(hook: &HookConfig, ctx: &NoteEventContext) -> MatchDecision {
    if ctx.archived_at_event {
        return MatchDecision::no("note is archived");
    }
    if !hook.enabled {
        return MatchDecision::no("hook is disabled");
    }
    if !group_matches(
        hook.group.as_deref(),
        ctx.group_id,
        ctx.group_name.as_deref(),
        ctx.group_slug.as_deref(),
    ) {
        return MatchDecision::no("group does not match");
    }
    if !hook.events.contains(&ctx.event) {
        return MatchDecision::no(format!(
            "event '{}' not subscribed by hook",
            ctx.event.as_str()
        ));
    }
    let effective_origin = if ctx.agent_session_id.as_deref() == Some(HOOK_LOOPBACK_SESSION_ID) {
        EditOrigin::HookLoopback
    } else if ctx.edit_origin != EditOrigin::Unknown {
        ctx.edit_origin
    } else if ctx.is_local_device {
        if ctx.agent_session_id.is_some() {
            EditOrigin::CliAgent
        } else {
            EditOrigin::Unknown
        }
    } else {
        EditOrigin::Remote
    };

    match effective_origin {
        EditOrigin::HookLoopback => {
            if hook.ignore_local || hook.ignore_agent_edits {
                return MatchDecision::no("hook loopback edit ignored");
            }
        }
        EditOrigin::HumanUi => {
            // Local interactive UI edits on a unified Mac node fire default hooks.
        }
        EditOrigin::CliAgent => {
            if hook.ignore_agent_edits {
                return MatchDecision::no("agent edit ignored (ignore_agent_edits=true)");
            }
            if hook.ignore_local && ctx.is_local_device {
                return MatchDecision::no("local device edit ignored (ignore_local=true)");
            }
        }
        EditOrigin::Remote => {
            if hook.ignore_agent_edits && ctx.agent_session_id.is_some() {
                return MatchDecision::no("agent edit ignored (ignore_agent_edits=true)");
            }
        }
        EditOrigin::Unknown => {
            if hook.ignore_local && ctx.is_local_device {
                return MatchDecision::no("local device edit ignored (ignore_local=true)");
            }
            if hook.ignore_agent_edits && ctx.agent_session_id.is_some() {
                return MatchDecision::no("agent edit ignored (ignore_agent_edits=true)");
            }
        }
    }
    let display_path = ctx.effective_logical_path();
    if !hook.paths.is_empty()
        && !hook
            .paths
            .iter()
            .any(|p| glob_matches(p, &ctx.path) || glob_matches(p, &display_path))
    {
        return MatchDecision::no("note path does not match configured path globs");
    }
    if !hook.attachment_kinds.is_empty()
        && !ctx
            .attachment_kinds
            .iter()
            .any(|kind| hook.attachment_kinds.contains(kind))
    {
        return MatchDecision::no("note has no matching attachment kinds");
    }
    MatchDecision::yes()
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct HookPayload {
    pub hook_id: String,
    pub event: HookEvent,
    pub group: String,
    #[serde(skip)]
    pub(super) workspace_group_id: Option<Uuid>,
    pub group_name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub note_id: Option<String>,
    pub path: String,
    pub file_path: String,
    pub timestamp_ms: i64,
    pub content_sha256: Option<String>,
    pub author_name: Option<String>,
    pub agent_session_id: Option<String>,
    pub is_local_device: bool,
    pub added_lines: u32,
    pub removed_lines: u32,
    pub frontmatter: BTreeMap<String, Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub body: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub diff: Option<String>,
}

impl HookPayload {
    pub fn from_context(hook: &HookConfig, ctx: &NoteEventContext) -> Self {
        let group = ctx
            .group_slug
            .clone()
            .unwrap_or_else(|| ctx.group_id.to_string());
        Self {
            hook_id: hook.id.clone(),
            event: ctx.event,
            group,
            workspace_group_id: Some(ctx.group_id).filter(|id| !id.is_nil()),
            group_name: ctx.group_name.clone(),
            note_id: ctx.note_id.clone(),
            path: ctx.effective_logical_path(),
            file_path: ctx.file_path.to_string_lossy().into_owned(),
            timestamp_ms: ctx.timestamp_ms,
            content_sha256: ctx.content_sha256.clone(),
            author_name: ctx.author_name.clone(),
            agent_session_id: ctx.agent_session_id.clone(),
            is_local_device: ctx.is_local_device,
            added_lines: ctx.added_lines,
            removed_lines: ctx.removed_lines,
            frontmatter: ctx.frontmatter.clone(),
            body: if hook.needs_body() {
                ctx.body.clone()
            } else {
                None
            },
            diff: if hook.needs_diff() {
                ctx.diff.clone()
            } else {
                None
            },
        }
    }
}

/// Single-pass, injection-safe event placeholder substitution for `HookAppCommand.arguments`.
///
/// Supported placeholders: `{event.path}`, `{event.event}`, `{event.group}`, `{event.author}`,
/// `{event.diff}`, `{event.body}`, and `{event.frontmatter.<key>}`. Substituted values are never
/// re-scanned, so note content or frontmatter containing `{event.*}` cannot trigger expansion.
pub fn render_hook_arguments(
    args: &BTreeMap<String, String>,
    payload: &HookPayload,
) -> BTreeMap<String, String> {
    args.iter()
        .map(|(k, v)| (k.clone(), render_hook_argument_value(v, payload)))
        .collect()
}

fn render_hook_argument_value(template: &str, payload: &HookPayload) -> String {
    let mut out = String::with_capacity(template.len());
    let mut rest = template;
    while let Some(brace_idx) = rest.find('{') {
        out.push_str(&rest[..brace_idx]);
        let candidate = &rest[brace_idx..];
        if let Some(after) = candidate.strip_prefix("{event.path}") {
            out.push_str(&payload.path);
            rest = after;
        } else if let Some(after) = candidate.strip_prefix("{event.event}") {
            out.push_str(payload.event.as_str());
            rest = after;
        } else if let Some(after) = candidate.strip_prefix("{event.group}") {
            out.push_str(&payload.group);
            rest = after;
        } else if let Some(after) = candidate.strip_prefix("{event.author}") {
            if let Some(author) = payload.author_name.as_deref() {
                out.push_str(author);
            }
            rest = after;
        } else if let Some(after) = candidate.strip_prefix("{event.diff}") {
            if let Some(diff) = payload.diff.as_deref() {
                out.push_str(diff);
            }
            rest = after;
        } else if let Some(after) = candidate.strip_prefix("{event.body}") {
            if let Some(body) = payload.body.as_deref() {
                out.push_str(body);
            }
            rest = after;
        } else if let Some(after_prefix) = candidate.strip_prefix("{event.frontmatter.")
            && let Some(end) = after_prefix.find('}')
        {
            let key = after_prefix[..end].trim();
            if let Some(val) = payload.frontmatter.get(key).or_else(|| {
                let norm = normalized_key(key);
                payload
                    .frontmatter
                    .iter()
                    .find(|(fk, _)| normalized_key(fk) == norm)
                    .map(|(_, v)| v)
            }) {
                out.push_str(&scalar_value_string(val));
            }
            rest = &after_prefix[end + 1..];
        } else {
            out.push('{');
            rest = &candidate[1..];
        }
    }
    out.push_str(rest);
    out
}

/// Builds a `CommandInvocationContext::HookEvent` containing only the fields selected
/// by `app_cmd.context` (or per-event defaults when `app_cmd.context` is empty).
pub fn build_hook_invocation_context(
    hook: &HookConfig,
    app_cmd: &HookAppCommand,
    payload: &HookPayload,
) -> CommandInvocationContext {
    let fields: HashSet<HookContextField> = if app_cmd.context.is_empty() {
        let mut defaults = HashSet::from([HookContextField::Path, HookContextField::Event]);
        if hook.include_body {
            defaults.insert(HookContextField::Body);
        }
        if hook.include_diff && payload.event != HookEvent::NoteCreated {
            defaults.insert(HookContextField::Diff);
        }
        defaults
    } else {
        app_cmd.context.iter().copied().collect()
    };

    let include_diff = fields.contains(&HookContextField::Diff)
        && payload.event != HookEvent::NoteCreated
        && payload.diff.is_some();

    CommandInvocationContext::HookEvent {
        event: fields
            .contains(&HookContextField::Event)
            .then(|| payload.event.as_str().to_owned()),
        hook_id: Some(payload.hook_id.clone()),
        group: fields
            .contains(&HookContextField::Group)
            .then(|| payload.group.clone()),
        path: fields
            .contains(&HookContextField::Path)
            .then(|| payload.path.clone()),
        author: fields
            .contains(&HookContextField::Author)
            .then(|| payload.author_name.clone())
            .flatten(),
        added_lines: include_diff.then_some(payload.added_lines),
        removed_lines: include_diff.then_some(payload.removed_lines),
        frontmatter: if fields.contains(&HookContextField::Frontmatter) {
            payload.frontmatter.clone()
        } else {
            BTreeMap::new()
        },
        body: if fields.contains(&HookContextField::Body) {
            payload.body.clone()
        } else {
            None
        },
        diff: if include_diff {
            payload.diff.clone()
        } else {
            None
        },
    }
}

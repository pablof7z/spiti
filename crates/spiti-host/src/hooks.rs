use std::{
    collections::{BTreeMap, HashMap, HashSet},
    fs::{self, OpenOptions},
    io::{Read, Write},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::{Arc, Mutex},
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

use anyhow::{Context, Result, bail};
use iroh::EndpointId;
use notes_peer::{
    LocalNotes,
    checkpoint::{CheckpointStore, RoomDelta},
    history::{
        extract_note_changes_with_limit, latest_commit_attribution, note_last_saved_ms,
        parse_agent_session_message,
    },
    logical_path::LogicalPath,
    view_definition::{ViewDefinition, capture_view_definitions},
    workspace::{CATALOG_ROOM, CatalogEntry, SETTINGS_ROOM, parse_note_room_uuid},
    workspace_path::WorkspacePath,
};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use tokio::{
    sync::{RwLock, Semaphore, watch},
    task::JoinHandle,
};
use uuid::Uuid;

use crate::{
    cli_path::{display_path_without_catalog, missing_note_error, resolve_existing_with_hint},
    config::{
        HookAction, HookAppCommand, HookConfig, HookContextField, HookEvent, slugify_group_name,
        validate_hooks,
    },
    daemon::GroupManager,
    hook_store::ActiveHookSnapshot,
    mac_ipc::{
        DUPLICATE_COMMAND_OWNER_REASON, MacUiCommandBridge, MacUiRunParams, UiCommandBridgeSlot,
        dispatch_ui_run_command, list_ui_commands, merge_command_catalogs,
        new_ui_command_bridge_slot,
    },
    plugin_prop_delta::{
        diff_indexed_plugin_props, read_all_indexed_plugin_props_by_uuid,
        resolve_current_plugin_version,
    },
    search_engine::{
        SearchEngineNote, SearchEngineRequest, SearchRoster, engine_presence,
        resolve_search_engine_path,
    },
    workspace_peer::FolderWorkspace,
    write_tx::sha256_hex,
};
use notes_peer::frontmatter::normalized_key;
use notes_peer::spiti_plugin_api::{CommandInvocationContext, parse_canonical_plugin_command_id};

pub const MAX_CONCURRENT_HOOKS: usize = 4;
pub const HOOK_ERRORS_FILENAME: &str = "hook-errors.json";
const MAX_ERROR_SNIPPET_BYTES: usize = 512;
const SEARCH_ENGINE_TIMEOUT: Duration = Duration::from_secs(10);
const MAX_SEARCH_STDOUT_BYTES: usize = 4 * 1024 * 1024;
const MAX_SEARCH_STDERR_BYTES: usize = 8 * 1024;
const DIFF_CONTEXT_LINES: usize = 2;
const DIFF_LCS_CELL_LIMIT: usize = 250_000;
const PLUGIN_SUBSCRIBER_DEBOUNCE: Duration = Duration::from_millis(250);
const PLUGIN_SUBSCRIBER_MAX_WAIT: Duration = Duration::from_millis(1000);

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

fn scalar_value_string(value: &Value) -> String {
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

pub struct HookSearchScope {
    catalog_mappings: Vec<notes_peer::LogicalPathMapping>,
    view_path: Option<String>,
    view_definitions: Vec<ViewDefinition>,
    target_archived: bool,
}

impl HookSearchScope {
    pub fn is_archived(&self) -> bool {
        self.target_archived
    }
}

/// Hook path routing and admission from one file catalog generation.
pub struct HookSearchCatalog {
    generation: u64,
    files: notes_peer::checkpoint::FileCatalog,
}

impl HookSearchCatalog {
    pub fn load(store: &mut CheckpointStore) -> Result<Self> {
        Ok(Self {
            generation: store.change_log().current_seq(),
            files: store.file_catalog()?,
        })
    }

    fn cached<'a>(cache: &'a mut Option<Self>, store: &mut CheckpointStore) -> Result<&'a Self> {
        let generation = store.change_log().current_seq();
        if cache
            .as_ref()
            .is_none_or(|catalog| catalog.generation != generation)
        {
            *cache = Some(Self::load(store)?);
        }
        Ok(cache.as_ref().expect("catalog was just loaded or reused"))
    }

    pub fn resolve_note_with_hint(
        &self,
        raw: &str,
    ) -> Result<(LogicalPath, Option<&CatalogEntry>, Option<LogicalPath>)> {
        let resolver = self.files.resolver();
        let (logical, storage, hint) = resolve_existing_with_hint(raw, resolver)?;
        let winner = storage.and_then(|path| self.files.winning_claim_at(&path));
        let hint = hint.filter(|path| {
            resolver
                .resolve_existing(path)
                .is_some_and(|resolved| !self.files.is_archived(&resolved))
        });
        Ok((logical, winner, hint))
    }

    fn logical_path(&self, path: &str) -> Option<String> {
        let storage = WorkspacePath::parse_normalized(path).ok()?;
        Some(
            self.files
                .resolver()
                .logical_for_storage(&storage)
                .as_str()
                .to_owned(),
        )
    }

    pub fn scope(
        &self,
        store: &CheckpointStore,
        view_path: Option<&str>,
        target_path: &str,
        deleted_body: Option<&str>,
    ) -> Result<HookSearchScope> {
        let archived = self
            .files
            .is_archived_with_previous_content(&WorkspacePath::parse(target_path)?, deleted_body);
        Self::make_search_scope(store, &self.files, view_path, archived)
    }

    pub fn populate_attachment_kinds(&self, store: &CheckpointStore, ctx: &mut NoteEventContext) {
        if let Some(body) = ctx.body.as_deref() {
            ctx.attachment_kinds =
                note_attachment_kinds(store, self.files.resolver(), &ctx.path, body);
        }
    }

    fn make_search_scope(
        store: &CheckpointStore,
        catalog: &notes_peer::checkpoint::FileCatalog,
        view_path: Option<&str>,
        target_archived: bool,
    ) -> Result<HookSearchScope> {
        let view_definitions = if target_archived {
            Vec::new()
        } else {
            view_path
                .map(|path| {
                    capture_view_definitions(path, |definition| {
                        store.read_view_definition(catalog, definition)
                    })
                })
                .transpose()?
                .unwrap_or_default()
        };
        Ok(HookSearchScope {
            catalog_mappings: catalog
                .active_paths()
                .map(|path| notes_peer::LogicalPathMapping::from_path(catalog.resolver(), path))
                .collect(),
            view_path: view_definitions.first().map(|view| view.path.clone()),
            view_definitions,
            target_archived,
        })
    }
}

fn hook_query(hook: &HookConfig) -> Option<Value> {
    let mut clauses: Vec<_> = hook.where_clause.iter().cloned().collect();
    clauses.extend(hook.frontmatter.iter().map(|(key, value)| {
        let field = format!("property:{}", normalized_key(key));
        if value == "*" {
            serde_json::json!([field, "exists"])
        } else {
            serde_json::json!([field, "=", value])
        }
    }));
    if clauses.is_empty() {
        return None;
    }
    let filter = if clauses.len() == 1 {
        clauses.pop().expect("single hook query clause")
    } else {
        serde_json::json!({"all": clauses})
    };
    Some(serde_json::json!({
        "viewAs": hook.view_as.as_deref().unwrap_or("notes"),
        "where": filter,
    }))
}

fn build_search_engine_payload<'a>(
    hook: &'a HookConfig,
    ctx: &'a NoteEventContext,
    roster: &SearchRoster,
    scope: &'a HookSearchScope,
) -> SearchEngineRequest<'a> {
    let member_id = hook
        .as_member
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .or_else(|| roster.current_member_id.clone());
    let note = SearchEngineNote {
        path: ctx.path.clone(),
        markdown: ctx.body.clone().unwrap_or_default(),
        created_at_ms: ctx.note_metadata.created_at_ms,
        updated_at_ms: ctx.note_metadata.updated_at_ms,
        properties: ctx.properties.clone(),
    };
    SearchEngineRequest {
        group_id: ctx.group_id.to_string(),
        member_id,
        members: roster.members.clone(),
        presence: ctx.presence.clone().map(|note| vec![engine_presence(note)]),
        property_types: roster.property_types.clone(),
        unavailable_property_keys: ctx.unavailable_property_keys.clone(),
        match_only: Some(true),
        match_path: Some(ctx.path.clone()),
        notes: std::iter::once(note)
            .chain(
                ctx.related_notes
                    .iter()
                    .cloned()
                    .map(SearchEngineNote::from),
            )
            .filter(|note| {
                !scope
                    .view_definitions
                    .iter()
                    .any(|definition| definition.path == note.path)
            })
            .collect(),
        catalog_mappings: ctx
            .catalog_mappings_at_deletion
            .as_deref()
            .unwrap_or(&scope.catalog_mappings),
        view_definitions: &scope.view_definitions,
        view: hook_query(hook),
        view_path: scope.view_path.clone(),
        time_zone: hook.time_zone.as_deref(),
        now_ms: ctx.timestamp_ms,
    }
}

/// Evaluates a hook's `where` / `view_path` query against `ctx` by invoking
/// `spiti-search-engine` with threaded stdin, chunked stdout/stderr draining,
/// and a hard 10-second timeout.
pub async fn evaluate_search_query(
    hook: &HookConfig,
    ctx: &NoteEventContext,
    roster: &SearchRoster,
    scope: HookSearchScope,
) -> Result<bool> {
    let engine = resolve_search_engine_path()?;
    evaluate_search_query_with_engine(&engine, hook, ctx, roster, scope).await
}

pub async fn evaluate_search_query_with_engine(
    engine_path: &Path,
    hook: &HookConfig,
    ctx: &NoteEventContext,
    roster: &SearchRoster,
    scope: HookSearchScope,
) -> Result<bool> {
    if scope.target_archived {
        return Ok(false);
    }
    let payload = build_search_engine_payload(hook, ctx, roster, &scope);
    let input_bytes =
        serde_json::to_vec(&payload).context("serialize spiti-search-engine payload")?;
    let engine = engine_path.to_path_buf();
    let target_path = ctx.path.clone();

    tokio::task::spawn_blocking(move || {
        let start = Instant::now();
        let mut child = Command::new(&engine)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .with_context(|| format!("spawn spiti-search-engine at {}", engine.display()))?;

        let stdout_handle = child.stdout.take().map(|mut stdout| {
            thread::spawn(move || {
                let mut captured = Vec::new();
                let mut chunk = [0u8; 4096];
                loop {
                    match stdout.read(&mut chunk) {
                        Ok(0) => break,
                        Ok(n) => {
                            let remaining = MAX_SEARCH_STDOUT_BYTES.saturating_sub(captured.len());
                            if remaining > 0 {
                                captured.extend_from_slice(&chunk[..n.min(remaining)]);
                            }
                        }
                        Err(err) if err.kind() == std::io::ErrorKind::Interrupted => continue,
                        Err(_) => break,
                    }
                }
                captured
            })
        });

        let stderr_handle = child.stderr.take().map(|mut stderr| {
            thread::spawn(move || {
                let mut captured = Vec::new();
                let mut chunk = [0u8; 4096];
                loop {
                    match stderr.read(&mut chunk) {
                        Ok(0) => break,
                        Ok(n) => {
                            let remaining = MAX_SEARCH_STDERR_BYTES.saturating_sub(captured.len());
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
        });

        if let Some(mut stdin) = child.stdin.take() {
            thread::spawn(move || {
                let _ = stdin.write_all(&input_bytes);
                let _ = stdin.flush();
            });
        }

        let deadline = start + SEARCH_ENGINE_TIMEOUT;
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
            bail!(
                "spiti-search-engine timed out after {}s",
                SEARCH_ENGINE_TIMEOUT.as_secs()
            );
        }

        let Some(status) = exit_status else {
            bail!("failed waiting for spiti-search-engine");
        };

        let stdout_bytes = stdout_handle
            .and_then(|h| h.join().ok())
            .unwrap_or_default();
        let stderr_text = stderr_handle
            .and_then(|h| h.join().ok())
            .unwrap_or_default();

        if !status.success() {
            let detail = if stderr_text.is_empty() {
                format!("exited with status {}", status.code().unwrap_or(-1))
            } else {
                truncate_utf8(&stderr_text, MAX_ERROR_SNIPPET_BYTES)
            };
            bail!("spiti-search-engine failed: {detail}");
        }

        let result: Value = serde_json::from_slice(&stdout_bytes)
            .context("invalid JSON from spiti-search-engine")?;
        let matching_paths = result
            .get("matchingNotePaths")
            .and_then(Value::as_array)
            .context("spiti-search-engine response missing matchingNotePaths")?;
        Ok(matching_paths.iter().any(|p| {
            p.as_str()
                .is_some_and(|s| s.eq_ignore_ascii_case(&target_path))
        }))
    })
    .await
    .context("spiti-search-engine worker task failed")?
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct HookPayload {
    pub hook_id: String,
    pub event: HookEvent,
    pub group: String,
    #[serde(skip)]
    workspace_group_id: Option<Uuid>,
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

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct HookTestMatchOutcome {
    pub matched: bool,
    pub reason: String,
    pub payload: HookPayload,
}

/// Evaluates an unsaved draft hook against a live note in `manager` without
/// launching any hook command or plugin action.
pub async fn test_hook_match(
    manager: &GroupManager,
    hook: HookConfig,
    group: Option<&str>,
    path: &str,
    event: HookEvent,
    origin: Option<&str>,
) -> Result<HookTestMatchOutcome> {
    validate_hooks(std::slice::from_ref(&hook))?;
    let entry = manager.resolve(group).await?;
    let group_id = entry.group_id;
    let group_name = entry.name.read().await.clone();
    let markdown_dir = entry.markdown_dir.clone();
    let workspace = entry.workspace.clone();
    let peer = entry.peer.clone();
    let local_endpoint: EndpointId = peer.endpoint_id().parse()?;

    let hook_for_build = hook.clone();
    let path_for_build = path.to_owned();
    let origin_for_build = origin.map(str::to_owned);
    let (ctx, scope, archived) = tokio::task::spawn_blocking(move || {
        workspace.with_checkpoint(|store, _| {
            let catalog = HookSearchCatalog::load(store)?;
            let (logical, existing, hint) = catalog.resolve_note_with_hint(&path_for_build)?;
            let Some(claim) = existing else {
                bail!("{}", missing_note_error(&logical, hint.as_ref()));
            };
            let storage_path = claim.path.as_str().to_owned();
            let mut ctx = build_note_context_from_store(
                &peer,
                store,
                &catalog,
                group_id,
                group_name,
                &markdown_dir,
                local_endpoint,
                claim.document,
                storage_path.clone(),
                event,
                false,
            )?;
            if hook_for_build.enabled && !hook_for_build.attachment_kinds.is_empty() {
                catalog.populate_attachment_kinds(store, &mut ctx);
            }
            if let Some(raw_origin) = origin_for_build.as_deref() {
                match raw_origin.trim().to_ascii_lowercase().as_str() {
                    "human_ui" | "human" => {
                        ctx.edit_origin = EditOrigin::HumanUi;
                        ctx.is_local_device = true;
                        ctx.agent_session_id = None;
                    }
                    "remote" => {
                        ctx.edit_origin = EditOrigin::Remote;
                        ctx.is_local_device = false;
                        ctx.agent_session_id = None;
                    }
                    "cli_agent" | "agent" => {
                        ctx.edit_origin = EditOrigin::CliAgent;
                        ctx.is_local_device = true;
                        ctx.agent_session_id = Some("test-agent".to_owned());
                    }
                    "hook_loopback" | "loopback" => {
                        ctx.edit_origin = EditOrigin::HookLoopback;
                        ctx.is_local_device = true;
                        ctx.agent_session_id = Some(HOOK_LOOPBACK_SESSION_ID.to_owned());
                    }
                    _ => {}
                }
            }
            let scope = catalog.scope(
                store,
                hook_for_build.view_path.as_deref(),
                &storage_path,
                None,
            )?;
            let archived = scope.is_archived();
            let query = if !archived && hook_for_build.has_search_query() {
                Some((scope, ctx.search_roster.clone()))
            } else {
                None
            };
            Ok((ctx, query, archived))
        })
    })
    .await
    .context("hook test-match worker task failed")??;

    let payload = HookPayload::from_context(&hook, &ctx);
    let fast = evaluate_hook(&hook, &ctx);
    if archived || !fast.matched {
        return Ok(HookTestMatchOutcome {
            matched: false,
            reason: if archived {
                "note is archived".to_owned()
            } else {
                fast.reason.unwrap_or_else(|| "did not match".to_owned())
            },
            payload,
        });
    }

    if let Some((scope, roster)) = scope {
        let matched = evaluate_search_query(&hook, &ctx, &roster, scope).await?;
        Ok(HookTestMatchOutcome {
            matched,
            reason: if matched {
                "matched fast filters and View/where query".to_owned()
            } else {
                "note did not match hook where/view_path query".to_owned()
            },
            payload,
        })
    } else {
        Ok(HookTestMatchOutcome {
            matched: true,
            reason: "matched hook filters".to_owned(),
            payload,
        })
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct HookLogEntry {
    pub timestamp_ms: i64,
    pub hook_id: String,
    pub event: HookEvent,
    pub group: String,
    pub path: String,
    pub status: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub exit_code: Option<i32>,
    pub duration_ms: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct HookErrorEntry {
    pub hook: String,
    pub path: String,
    pub exit_code: Option<i32>,
    pub error: String,
    pub timestamp_ms: i64,
}

pub fn hook_errors_path_for_log(log_path: &Path) -> PathBuf {
    log_path.with_file_name(HOOK_ERRORS_FILENAME)
}

fn summarize_hook_error(entry: &HookLogEntry) -> String {
    if let Some(raw) = entry.error.as_deref() {
        for line in raw.lines() {
            let trimmed = line.trim();
            if !trimmed.is_empty() {
                return truncate_utf8(trimmed, MAX_ERROR_SNIPPET_BYTES);
            }
        }
    }
    if let Some(code) = entry.exit_code {
        format!("exited with status {code}")
    } else {
        entry.status.clone()
    }
}

/// Serialized, atomic owner for `~/.spiti/daemon/hook-errors.json`.
/// Only stores currently failing hooks; a newer successful run clears its entry.
pub struct HookErrorStore {
    path: PathBuf,
    lock: Mutex<()>,
}

impl HookErrorStore {
    pub fn new(path: PathBuf) -> Self {
        Self {
            path,
            lock: Mutex::new(()),
        }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn read_all(&self) -> Result<BTreeMap<String, HookErrorEntry>> {
        let _guard = self.lock.lock().unwrap_or_else(|e| e.into_inner());
        Self::read_unlocked(&self.path)
    }

    fn read_unlocked(path: &Path) -> Result<BTreeMap<String, HookErrorEntry>> {
        if !path.exists() {
            return Ok(BTreeMap::new());
        }
        let text = fs::read_to_string(path).with_context(|| format!("read {}", path.display()))?;
        let trimmed = text.trim();
        if trimmed.is_empty() {
            return Ok(BTreeMap::new());
        }
        Ok(serde_json::from_str(trimmed).unwrap_or_default())
    }

    pub fn record_outcome(&self, entry: &HookLogEntry) -> Result<()> {
        if entry.hook_id.is_empty() {
            return Ok(());
        }
        let _guard = self.lock.lock().unwrap_or_else(|e| e.into_inner());
        let mut map = Self::read_unlocked(&self.path)?;

        if let Some(existing) = map.get(&entry.hook_id)
            && entry.timestamp_ms < existing.timestamp_ms
        {
            return Ok(());
        }

        let changed = if entry.status == "ok" {
            map.remove(&entry.hook_id).is_some()
        } else {
            let next = HookErrorEntry {
                hook: entry.hook_id.clone(),
                path: entry.path.clone(),
                exit_code: entry.exit_code,
                error: summarize_hook_error(entry),
                timestamp_ms: entry.timestamp_ms,
            };
            let prev = map.insert(entry.hook_id.clone(), next.clone());
            prev.as_ref() != Some(&next)
        };

        if !changed {
            return Ok(());
        }

        if map.is_empty() {
            if self.path.exists() {
                fs::remove_file(&self.path)
                    .with_context(|| format!("remove {}", self.path.display()))?;
            }
            return Ok(());
        }

        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent)
                .with_context(|| format!("create directory {}", parent.display()))?;
        }
        let tmp_name = format!(
            ".{}.tmp.{}",
            self.path
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or(HOOK_ERRORS_FILENAME),
            std::process::id()
        );
        let tmp_path = self.path.with_file_name(tmp_name);
        let bytes = serde_json::to_vec_pretty(&map)?;
        let mut open_opts = OpenOptions::new();
        open_opts.create(true).write(true).truncate(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            open_opts.mode(0o600);
        }
        let mut file = open_opts
            .open(&tmp_path)
            .with_context(|| format!("open {}", tmp_path.display()))?;
        file.write_all(&bytes)?;
        file.sync_all()?;
        drop(file);
        fs::rename(&tmp_path, &self.path)
            .with_context(|| format!("rename {} to {}", tmp_path.display(), self.path.display()))?;
        Ok(())
    }
}

fn record_hook_error_outcome(store: &HookErrorStore, entry: &HookLogEntry) {
    if let Err(err) = store.record_outcome(entry) {
        eprintln!(
            "Failed to update hook errors {}: {err:#}",
            store.path().display()
        );
    }
}

#[derive(Clone, Debug)]
pub struct HookExecutionResult {
    pub entry: HookLogEntry,
}

fn sanitize_env_key(key: &str) -> String {
    let mut out = String::with_capacity(key.len());
    for ch in key.chars() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch.to_ascii_uppercase());
        } else {
            out.push('_');
        }
    }
    out
}

fn truncate_utf8(input: &str, max_bytes: usize) -> String {
    if input.len() <= max_bytes {
        return input.to_owned();
    }
    let mut end = max_bytes;
    while end > 0 && !input.is_char_boundary(end) {
        end -= 1;
    }
    format!("{}...", &input[..end])
}

pub(crate) fn now_epoch_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

#[cfg(any(target_os = "macos", target_abi = "macabi", test))]
fn enrich_hook_path(current_path: Option<&str>, home: Option<&str>) -> String {
    let mut parts: Vec<String> = current_path
        .unwrap_or("")
        .split(':')
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect();
    let mut extras: Vec<String> = vec![
        "/opt/homebrew/bin".to_owned(),
        "/opt/homebrew/sbin".to_owned(),
        "/usr/local/bin".to_owned(),
    ];
    if let Some(h) = home.filter(|h| !h.is_empty()) {
        extras.push(format!("{h}/.local/bin"));
        extras.push(format!("{h}/.cargo/bin"));
    }
    for extra in extras {
        if !parts.iter().any(|p| p == &extra) {
            parts.push(extra);
        }
    }
    parts.join(":")
}

fn build_hook_env(payload: &HookPayload) -> Vec<(String, String)> {
    let author = payload.author_name.as_deref().unwrap_or("").to_owned();
    let mut vars = vec![
        ("SPITI_HOOK_ID".to_owned(), payload.hook_id.clone()),
        ("SPITI_HOOK_LOOPBACK".to_owned(), "1".to_owned()),
        ("SPITI_EVENT".to_owned(), payload.event.as_str().to_owned()),
        ("SPITI_GROUP".to_owned(), payload.group.clone()),
        ("SPITI_NOTE_PATH".to_owned(), payload.path.clone()),
        ("SPITI_NOTE_FILE".to_owned(), payload.file_path.clone()),
        ("SPITI_AUTHOR".to_owned(), author),
        (
            "SPITI_CONTENT_SHA256".to_owned(),
            payload.content_sha256.clone().unwrap_or_default(),
        ),
    ];
    #[cfg(any(target_os = "macos", target_abi = "macabi"))]
    {
        let current_path = std::env::var("PATH").ok();
        let home = std::env::var("HOME").ok();
        let enriched = enrich_hook_path(current_path.as_deref(), home.as_deref());
        if !enriched.is_empty() {
            vars.push(("PATH".to_owned(), enriched));
        }
    }
    for (k, v) in &payload.frontmatter {
        let sanitized = sanitize_env_key(k);
        if !sanitized.is_empty() {
            vars.push((format!("SPITI_FM_{sanitized}"), scalar_value_string(v)));
        }
    }
    vars
}

/// Appends a privacy-safe JSONL log record (never includes note bodies).
pub fn append_hook_log(log_path: &Path, entry: &HookLogEntry) -> Result<()> {
    if let Some(parent) = log_path.parent() {
        fs::create_dir_all(parent)
            .with_context(|| format!("create hook log directory {}", parent.display()))?;
    }
    let mut open_opts = OpenOptions::new();
    open_opts.create(true).append(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        open_opts.mode(0o600);
    }
    let mut file = open_opts
        .open(log_path)
        .with_context(|| format!("open hook log {}", log_path.display()))?;
    let line = serde_json::to_string(entry)?;
    writeln!(file, "{line}")?;
    Ok(())
}

/// Reads the most recent `limit` entries from `hooks.log.jsonl` (oldest to newest).
pub fn read_hook_log(log_path: &Path, limit: usize) -> Result<Vec<HookLogEntry>> {
    if !log_path.exists() || limit == 0 {
        return Ok(Vec::new());
    }
    let text = fs::read_to_string(log_path)
        .with_context(|| format!("read hook log {}", log_path.display()))?;
    let mut entries = Vec::new();
    for line in text.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Ok(entry) = serde_json::from_str::<HookLogEntry>(trimmed) {
            entries.push(entry);
        }
    }
    if entries.len() > limit {
        entries.drain(0..entries.len() - limit);
    }
    Ok(entries)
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

fn resolve_compiled_headless_plugin_action(command_id: &str) -> Option<(String, String)> {
    let (plugin_id, action_id) = parse_canonical_plugin_command_id(command_id)?;
    let registry = notes_peer::plugins::PluginRegistry::from_compiled();
    if registry.owns_headless_command(command_id) {
        Some((plugin_id.to_owned(), action_id.to_owned()))
    } else {
        None
    }
}

async fn check_headless_hook_owner(
    bridge: &dyn MacUiCommandBridge,
    command_id: &str,
) -> Result<(), String> {
    let daemon = notes_peer::plugins::PluginRegistry::from_compiled()
        .command_descriptors()
        .map_err(|error| error.to_string())?;
    let ui = list_ui_commands(bridge).await?;
    let (_, collisions) = merge_command_catalogs(
        daemon
            .into_iter()
            .chain(ui)
            .filter(|command| command.id == command_id),
    );
    if collisions.contains(command_id) {
        return Err(DUPLICATE_COMMAND_OWNER_REASON.to_owned());
    }
    Ok(())
}

/// Executes a configured hook (either a shell-free command or a unified app/plugin command)
/// and records a privacy-safe JSONL log entry.
pub async fn execute_hook(
    hook: HookConfig,
    payload: HookPayload,
    log_path: Option<PathBuf>,
    peer: Option<Arc<LocalNotes>>,
    ui_bridge: Option<Arc<dyn MacUiCommandBridge>>,
) -> HookExecutionResult {
    let timeout_dur = Duration::from_secs(hook.timeout_secs.max(1));
    let started_ms = now_epoch_ms();
    let group_label = payload.group.clone();
    let hook_id = hook.id.clone();
    let event = payload.event;
    let note_path = payload.path.clone();

    if let HookAction::AppCommand(app_cmd) = hook.action.clone() {
        let rendered_args = render_hook_arguments(&app_cmd.arguments, &payload);
        let invocation_ctx = build_hook_invocation_context(&hook, &app_cmd, &payload);
        let normalized_command_id = app_cmd.command_id.trim().to_ascii_lowercase();

        let owner_check_started = Instant::now();
        let headless = resolve_compiled_headless_plugin_action(&normalized_command_id);
        let owner_error = match (&headless, &ui_bridge) {
            (Some(_), Some(bridge)) => match tokio::time::timeout(
                timeout_dur,
                check_headless_hook_owner(bridge.as_ref(), &normalized_command_id),
            )
            .await
            {
                Ok(result) => result.err(),
                Err(_) => Some("Timed out checking command ownership with the Mac app.".to_owned()),
            },
            _ => None,
        };
        let entry = if let Some(error) = owner_error {
            HookLogEntry {
                timestamp_ms: started_ms,
                hook_id,
                event,
                group: group_label,
                path: note_path,
                status: "unavailable".to_owned(),
                exit_code: None,
                duration_ms: owner_check_started.elapsed().as_millis() as u64,
                error: Some(truncate_utf8(&error, MAX_ERROR_SNIPPET_BYTES)),
            }
        } else if let Some((plugin_id, action_id)) = headless {
            let timeout_hook_id = hook_id.clone();
            let timeout_group_label = group_label.clone();
            let timeout_note_path = note_path.clone();
            let join = tokio::task::spawn_blocking(move || {
                let start = Instant::now();
                let Some(peer) = peer else {
                    return HookLogEntry {
                        timestamp_ms: started_ms,
                        hook_id,
                        event,
                        group: group_label,
                        path: note_path,
                        status: "plugin_error".to_owned(),
                        exit_code: None,
                        duration_ms: start.elapsed().as_millis() as u64,
                        error: Some(
                            "app_command plugin hook requires an attached LocalNotes peer".into(),
                        ),
                    };
                };
                let args_json = match serde_json::to_string(&rendered_args) {
                    Ok(s) => s,
                    Err(err) => {
                        return HookLogEntry {
                            timestamp_ms: started_ms,
                            hook_id,
                            event,
                            group: group_label,
                            path: note_path,
                            status: "plugin_error".to_owned(),
                            exit_code: None,
                            duration_ms: start.elapsed().as_millis() as u64,
                            error: Some(format!("serialize app_command arguments: {err}")),
                        };
                    }
                };
                match peer.invoke_plugin_note_action_with_context(
                    note_path.clone(),
                    plugin_id,
                    action_id,
                    args_json,
                    HOOK_LOOPBACK_SESSION_ID.to_owned(),
                    "agent".to_owned(),
                    Some(invocation_ctx),
                ) {
                    Ok(res) if res.ok => HookLogEntry {
                        timestamp_ms: started_ms,
                        hook_id,
                        event,
                        group: group_label,
                        path: note_path,
                        status: "ok".to_owned(),
                        exit_code: Some(0),
                        duration_ms: start.elapsed().as_millis() as u64,
                        error: None,
                    },
                    Ok(res) => HookLogEntry {
                        timestamp_ms: started_ms,
                        hook_id,
                        event,
                        group: group_label,
                        path: note_path,
                        status: "plugin_error".to_owned(),
                        exit_code: Some(1),
                        duration_ms: start.elapsed().as_millis() as u64,
                        error: Some(truncate_utf8(&res.payload_json, MAX_ERROR_SNIPPET_BYTES)),
                    },
                    Err(err) => HookLogEntry {
                        timestamp_ms: started_ms,
                        hook_id,
                        event,
                        group: group_label,
                        path: note_path,
                        status: "plugin_error".to_owned(),
                        exit_code: None,
                        duration_ms: start.elapsed().as_millis() as u64,
                        error: Some(truncate_utf8(&err.to_string(), MAX_ERROR_SNIPPET_BYTES)),
                    },
                }
            });

            match tokio::time::timeout(timeout_dur, join).await {
                Ok(Ok(e)) => e,
                Ok(Err(err)) => HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id: timeout_hook_id,
                    event,
                    group: timeout_group_label,
                    path: timeout_note_path,
                    status: "plugin_error".to_owned(),
                    exit_code: None,
                    duration_ms: 0,
                    error: Some(format!("plugin hook worker panicked: {err}")),
                },
                Err(_) => HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id: timeout_hook_id,
                    event,
                    group: timeout_group_label,
                    path: timeout_note_path,
                    status: "timeout".to_owned(),
                    exit_code: None,
                    duration_ms: timeout_dur.as_millis() as u64,
                    error: Some(format!(
                        "plugin hook timed out after {}s",
                        timeout_dur.as_secs()
                    )),
                },
            }
        } else {
            let start = Instant::now();
            let (Some(bridge), Some(workspace_group_id)) = (&ui_bridge, payload.workspace_group_id)
            else {
                let entry = HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "unavailable".to_owned(),
                    exit_code: None,
                    duration_ms: start.elapsed().as_millis() as u64,
                    error: Some(if ui_bridge.is_none() {
                        format!(
                            "UI command '{normalized_command_id}' requires an active Spiti+.app UI host"
                        )
                    } else {
                        "The hook's workspace could not be identified.".to_owned()
                    }),
                };
                if let Some(ref path) = log_path
                    && let Err(err) = append_hook_log(path, &entry)
                {
                    eprintln!("Failed to write hook log {}: {err:#}", path.display());
                }
                return HookExecutionResult { entry };
            };
            let rendered_arg_values: serde_json::Map<String, serde_json::Value> = rendered_args
                .into_iter()
                .map(|(k, v)| (k, serde_json::Value::String(v)))
                .collect();
            let params = MacUiRunParams {
                id: normalized_command_id.clone(),
                activate: app_cmd.activate,
                path: Some(note_path.clone()),
                workspace_address: notes_peer::workspace_url::workspace_address_for_group_id(
                    workspace_group_id.hyphenated().to_string(),
                ),
                invocation_context: Some(invocation_ctx),
                arguments: rendered_arg_values,
            };
            match tokio::time::timeout(
                timeout_dur,
                dispatch_ui_run_command(bridge.as_ref(), params),
            )
            .await
            {
                Ok(Ok(resp)) if resp.ok => HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "ok".to_owned(),
                    exit_code: Some(0),
                    duration_ms: start.elapsed().as_millis() as u64,
                    error: None,
                },
                Ok(Ok(resp)) if resp.unavailable => HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "unavailable".to_owned(),
                    exit_code: None,
                    duration_ms: start.elapsed().as_millis() as u64,
                    error: resp
                        .error
                        .map(|e| truncate_utf8(&e, MAX_ERROR_SNIPPET_BYTES)),
                },
                Ok(Ok(resp)) => HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "ui_error".to_owned(),
                    exit_code: Some(1),
                    duration_ms: start.elapsed().as_millis() as u64,
                    error: resp
                        .error
                        .map(|e| truncate_utf8(&e, MAX_ERROR_SNIPPET_BYTES)),
                },
                Ok(Err(err)) => HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "ui_error".to_owned(),
                    exit_code: None,
                    duration_ms: start.elapsed().as_millis() as u64,
                    error: Some(truncate_utf8(&err, MAX_ERROR_SNIPPET_BYTES)),
                },
                Err(_) => HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "timeout".to_owned(),
                    exit_code: None,
                    duration_ms: timeout_dur.as_millis() as u64,
                    error: Some(format!(
                        "UI command hook timed out after {}s",
                        timeout_dur.as_secs()
                    )),
                },
            }
        };

        if let Some(ref path) = log_path
            && let Err(err) = append_hook_log(path, &entry)
        {
            eprintln!("Failed to write hook log {}: {err:#}", path.display());
        }
        return HookExecutionResult { entry };
    }

    let blocking_result = tokio::task::spawn_blocking(move || {
        let start = Instant::now();
        let command_args = match &hook.action {
            HookAction::Command(cmd) => cmd.clone(),
            HookAction::AppCommand(_) => unreachable!("handled above"),
        };

        let json_bytes = match serde_json::to_vec(&payload) {
            Ok(bytes) => bytes,
            Err(err) => {
                return HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "spawn_error".to_owned(),
                    exit_code: None,
                    duration_ms: start.elapsed().as_millis() as u64,
                    error: Some(format!("serialize payload: {err}")),
                };
            }
        };

        let mut cmd = Command::new(&command_args[0]);
        cmd.args(&command_args[1..])
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::piped());
        for (k, v) in build_hook_env(&payload) {
            cmd.env(k, v);
        }

        let mut child = match cmd.spawn() {
            Ok(c) => c,
            Err(err) => {
                return HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "spawn_error".to_owned(),
                    exit_code: None,
                    duration_ms: start.elapsed().as_millis() as u64,
                    error: Some(truncate_utf8(&err.to_string(), MAX_ERROR_SNIPPET_BYTES)),
                };
            }
        };

        const MAX_STDERR_CAPTURE_BYTES: usize = 8 * 1024;
        let stderr_handle = child.stderr.take().map(|mut stderr| {
            thread::spawn(move || {
                let mut captured = Vec::new();
                let mut chunk = [0u8; 4096];
                loop {
                    match stderr.read(&mut chunk) {
                        Ok(0) => break,
                        Ok(n) => {
                            let remaining = MAX_STDERR_CAPTURE_BYTES.saturating_sub(captured.len());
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
        });

        if let Some(mut stdin) = child.stdin.take() {
            thread::spawn(move || {
                let _ = stdin.write_all(&json_bytes);
                let _ = stdin.flush();
            });
        }

        let deadline = start + timeout_dur;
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

        let stderr_text = if !timed_out && exit_status.is_some() {
            stderr_handle
                .and_then(|h| h.join().ok())
                .unwrap_or_default()
        } else {
            String::new()
        };
        let duration_ms = start.elapsed().as_millis() as u64;

        if timed_out {
            HookLogEntry {
                timestamp_ms: started_ms,
                hook_id,
                event,
                group: group_label,
                path: note_path,
                status: "timeout".to_owned(),
                exit_code: None,
                duration_ms,
                error: Some(format!("hook timed out after {}s", timeout_dur.as_secs())),
            }
        } else if let Some(status) = exit_status {
            let code = status.code();
            if status.success() {
                HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "ok".to_owned(),
                    exit_code: code,
                    duration_ms,
                    error: None,
                }
            } else {
                let err = if stderr_text.is_empty() {
                    format!("exited with status {}", code.unwrap_or(-1))
                } else {
                    truncate_utf8(&stderr_text, MAX_ERROR_SNIPPET_BYTES)
                };
                HookLogEntry {
                    timestamp_ms: started_ms,
                    hook_id,
                    event,
                    group: group_label,
                    path: note_path,
                    status: "failed".to_owned(),
                    exit_code: code,
                    duration_ms,
                    error: Some(err),
                }
            }
        } else {
            HookLogEntry {
                timestamp_ms: started_ms,
                hook_id,
                event,
                group: group_label,
                path: note_path,
                status: "failed".to_owned(),
                exit_code: None,
                duration_ms,
                error: Some("failed waiting for hook child process".to_owned()),
            }
        }
    })
    .await;

    let entry = match blocking_result {
        Ok(e) => e,
        Err(err) => HookLogEntry {
            timestamp_ms: started_ms,
            hook_id: String::new(),
            event,
            group: String::new(),
            path: String::new(),
            status: "failed".to_owned(),
            exit_code: None,
            duration_ms: 0,
            error: Some(format!("hook worker panicked: {err}")),
        },
    };

    if let Some(ref path) = log_path
        && let Err(err) = append_hook_log(path, &entry)
    {
        eprintln!("Failed to write hook log {}: {err:#}", path.display());
    }

    HookExecutionResult { entry }
}

/// Builds a `NoteEventContext` by inspecting a note directly from a `CheckpointStore`
/// (used by both the live watcher and `spiti hooks test`).
pub fn build_note_context_from_store(
    peer: &LocalNotes,
    store: &CheckpointStore,
    catalog: &HookSearchCatalog,
    group_id: Uuid,
    group_name: Option<String>,
    markdown_dir: &Path,
    local_endpoint: EndpointId,
    note_uuid: Uuid,
    path: String,
    event: HookEvent,
    fallback_is_local: bool,
) -> Result<NoteEventContext> {
    let logical_path = catalog.logical_path(&path);
    let room = format!("note/{note_uuid}");
    let checkpoint = if event == HookEvent::NoteDeleted || !store.contains(&room)? {
        None
    } else {
        Some(store.load(&room)?)
    };
    build_note_context(
        peer,
        store,
        &catalog.files,
        group_id,
        group_name,
        markdown_dir,
        local_endpoint,
        Some(note_uuid),
        path,
        logical_path,
        event,
        fallback_is_local,
        checkpoint.as_ref().map(|cp| &cp.document),
    )
}

pub(crate) fn load_plugin_room_doc(
    store: &CheckpointStore,
    note_uuid: Uuid,
) -> Result<Option<loro::LoroDoc>> {
    let plugin_room = notes_peer::plugins::note_data::plugin_data_room(note_uuid);
    if !store.contains(&plugin_room)? {
        return Ok(None);
    }
    Ok(Some(store.load(&plugin_room)?.document))
}

#[allow(clippy::too_many_arguments)]
fn build_note_context(
    peer: &LocalNotes,
    store: &CheckpointStore,
    files: &notes_peer::checkpoint::FileCatalog,
    group_id: Uuid,
    group_name: Option<String>,
    markdown_dir: &Path,
    local_endpoint: EndpointId,
    note_uuid: Option<Uuid>,
    path: String,
    logical_path: Option<String>,
    event: HookEvent,
    fallback_is_local: bool,
    document: Option<&loro::LoroDoc>,
) -> Result<NoteEventContext> {
    let projection = peer.property_read_context(store)?;
    let (roster, types, unavailable_property_keys) = peer.captured_query_context(&projection);
    let search_roster = Arc::new(SearchRoster::from_parts(roster, types));
    let group_slug = group_name
        .as_deref()
        .map(slugify_group_name)
        .filter(|s| !s.is_empty());
    let file_path = markdown_dir.join(&path);
    let note_id = note_uuid.map(|u| u.to_string());

    let Some((note_uuid, document)) = note_uuid.zip(document) else {
        return Ok(NoteEventContext {
            event,
            group_id,
            group_name,
            group_slug,
            note_id,
            path,
            logical_path,
            file_path,
            timestamp_ms: now_epoch_ms(),
            note_metadata: Default::default(),
            content_sha256: None,
            author_id: None,
            author_name: None,
            agent_session_id: None,
            is_local_device: fallback_is_local,
            edit_origin: EditOrigin::Unknown,
            added_lines: 0,
            removed_lines: 0,
            frontmatter: BTreeMap::new(),
            properties: HashMap::new(),
            unavailable_property_keys,
            search_roster,
            related_notes: Vec::new(),
            catalog_mappings_at_deletion: None,
            presence: None,
            attachment_kinds: Vec::new(),
            body: None,
            diff: None,
            archived_at_event: false,
        });
    };

    let text = document.get_text("content").to_string();
    let content_sha256 = Some(sha256_hex(&text));
    let room = format!("note/{note_uuid}");
    let (observed, note_metadata) =
        peer.project_note_properties(store, &projection, &room, &text, document)?;
    let frontmatter = hook_frontmatter(&observed.values);
    let linked_notes = capture_linked_query_notes(peer, store, files, &projection, &path, &text)?;

    let latest = extract_note_changes_with_limit(
        document,
        store.author(),
        local_endpoint,
        projection.people(),
        1,
    )?
    .pop();

    let (
        timestamp_ms,
        author_id,
        author_name,
        agent_session_id,
        is_local_device,
        added_lines,
        removed_lines,
        previous_markdown,
    ) = if let Some(change) = latest {
        (
            if change.timestamp_ms > 0 {
                change.timestamp_ms
            } else {
                now_epoch_ms()
            },
            change.author_id,
            change.author_name,
            change.agent_session_id,
            change.is_local_device,
            change.added_lines,
            change.removed_lines,
            change.previous_markdown,
        )
    } else {
        (
            now_epoch_ms(),
            None,
            None,
            None,
            fallback_is_local,
            0,
            0,
            None,
        )
    };
    let diff = previous_markdown
        .as_deref()
        .and_then(|prev| unified_line_diff(prev, &text));

    let presence = projection.note_presence(&room, &path);
    let is_agent_author = projection
        .people()
        .zip(author_id.as_deref())
        .is_some_and(|(roster, id)| roster.is_agent_npub(id));

    Ok(NoteEventContext {
        event,
        group_id,
        group_name,
        group_slug,
        note_id,
        path,
        logical_path,
        file_path,
        timestamp_ms,
        note_metadata,
        content_sha256,
        author_id,
        author_name,
        agent_session_id,
        is_local_device,
        edit_origin: if is_agent_author {
            EditOrigin::CliAgent
        } else {
            EditOrigin::Unknown
        },
        added_lines,
        removed_lines,
        frontmatter,
        properties: observed.values,
        unavailable_property_keys,
        search_roster,
        related_notes: linked_notes,
        catalog_mappings_at_deletion: None,
        presence,
        attachment_kinds: Vec::new(),
        body: Some(text),
        diff,
        archived_at_event: false,
    })
}

fn capture_linked_query_notes(
    peer: &LocalNotes,
    store: &CheckpointStore,
    catalog: &notes_peer::checkpoint::FileCatalog,
    projection: &notes_peer::PropertyReadContext,
    parent_path: &str,
    markdown: &str,
) -> Result<Vec<notes_peer::SearchNote>> {
    let source = WorkspacePath::parse(parent_path)?;
    let mut seen = HashSet::from([source.comparison_key()]);
    let mut notes = Vec::new();
    for link in notes_peer::link_rewrite::extract_internal_links(markdown) {
        let Some(path) = catalog
            .resolver()
            .resolve_note_link(&link.target_path, &source)
        else {
            continue;
        };
        let Some(candidate) = catalog.exact(&path) else {
            continue;
        };
        if catalog.is_archived(&candidate.path) || !seen.insert(candidate.path.comparison_key()) {
            continue;
        }
        let checkpoint = store.load(&candidate.room)?;
        let document = &checkpoint.document;
        let markdown = document.get_text("content").to_string();
        let (properties, history) =
            peer.project_note_properties(store, projection, &candidate.room, &markdown, document)?;
        notes.push(notes_peer::SearchNote {
            path: candidate.path.as_str().to_owned(),
            markdown,
            properties: properties.values,
            created_at_ms: history.created_at_ms,
            updated_at_ms: history.updated_at_ms,
        });
    }
    Ok(notes)
}

fn capture_event_mappings(
    catalog: &notes_peer::checkpoint::FileCatalog,
    source: &str,
    linked: &[notes_peer::SearchNote],
) -> Result<Vec<notes_peer::LogicalPathMapping>> {
    std::iter::once(source)
        .chain(linked.iter().map(|note| note.path.as_str()))
        .map(|path| {
            let path = WorkspacePath::parse(path)?;
            Ok(notes_peer::LogicalPathMapping::from_path(
                catalog.resolver(),
                &path,
            ))
        })
        .collect()
}

pub(crate) fn hook_frontmatter(
    properties: &HashMap<String, notes_peer::property_schema::PropertyObservation>,
) -> BTreeMap<String, Value> {
    use notes_peer::property_schema::PropertyProvider;
    properties
        .iter()
        .filter(|(_, observed)| {
            matches!(
                observed.provider,
                PropertyProvider::Authored | PropertyProvider::Plugin
            )
        })
        .map(|(key, observed)| {
            let value = match observed.provider {
                PropertyProvider::Plugin => Value::String(observed.raw.clone()),
                _ => observed.json_scalar(),
            };
            (key.clone(), value)
        })
        .collect()
}

#[derive(Clone, Debug)]
struct KnownNoteState {
    path: String,
    content_sha256: String,
    frontmatter: BTreeMap<String, Value>,
    note_metadata: notes_peer::NoteMetadata,
    properties: HashMap<String, notes_peer::property_schema::PropertyObservation>,
    unavailable_property_keys: Vec<String>,
    search_roster: Arc<SearchRoster>,
    presence: Option<notes_peer::PeerNotePresence>,
    related_notes: Vec<notes_peer::SearchNote>,
    catalog_mappings: Vec<notes_peer::LogicalPathMapping>,
    last_markdown: String,
    last_saved_ms: Option<i64>,
    last_version: loro::VersionVector,
    archived: bool,
    last_plugin_version: Option<loro::VersionVector>,
    attachment_kinds: Option<Vec<notes_peer::workspace_path::AttachmentKind>>,
}

pub(crate) fn has_non_agent_change_since(
    doc: &loro::LoroDoc,
    prev_version: Option<&loro::VersionVector>,
    people: Option<&notes_peer::group::People>,
) -> bool {
    let tips: Vec<loro::ID> = doc.oplog_frontiers().iter().collect();
    if tips.is_empty() {
        return false;
    }
    let mut saw_human = false;
    let _ = doc.travel_change_ancestors(&tips, &mut |meta| {
        let end_counter = meta.id.counter.saturating_add(meta.len as i32);
        let prev_counter = prev_version
            .and_then(|vv| vv.get(&meta.id.peer).copied())
            .unwrap_or(0);
        if end_counter <= prev_counter {
            return std::ops::ControlFlow::Continue(());
        }
        let (agent_id, _) = parse_agent_session_message(Some(meta.message()));
        let is_agent_peer = people.is_some_and(|p| {
            matches!(
                p.author_for_peer_id(meta.id.peer),
                Some(notes_peer::group::PeerAuthor::Nostr(member)) if member.is_agent
            )
        });
        if agent_id.is_none() && !is_agent_peer {
            saw_human = true;
            return std::ops::ControlFlow::Break(());
        }
        std::ops::ControlFlow::Continue(())
    });
    saw_human
}

#[derive(Clone, Debug)]
struct RecordedPluginPropChange {
    has_non_agent: bool,
    is_agent_author: bool,
    attribution: Option<notes_peer::history::CommitAttribution>,
}

#[derive(Clone, Debug)]
struct PendingNote {
    deadline: tokio::time::Instant,
    saw_remote: bool,
    is_explicit_save: bool,
    plugin_props_changed: bool,
    plugin_props_has_non_agent: bool,
    plugin_props_is_agent_author: bool,
    plugin_props_attribution: Option<notes_peer::history::CommitAttribution>,
}

impl PendingNote {
    fn new(deadline: tokio::time::Instant, saw_remote: bool, is_explicit_save: bool) -> Self {
        Self {
            deadline,
            saw_remote,
            is_explicit_save,
            plugin_props_changed: false,
            plugin_props_has_non_agent: false,
            plugin_props_is_agent_author: false,
            plugin_props_attribution: None,
        }
    }

    fn recorded_plugin_props(&self) -> Option<RecordedPluginPropChange> {
        self.plugin_props_changed.then(|| RecordedPluginPropChange {
            has_non_agent: self.plugin_props_has_non_agent,
            is_agent_author: self.plugin_props_is_agent_author,
            attribution: self.plugin_props_attribution.clone(),
        })
    }
}

#[derive(Clone, Debug)]
struct PendingPluginSubscriber {
    first_seen: tokio::time::Instant,
    deadline: tokio::time::Instant,
    saw_remote: bool,
}

fn enqueue_plugin_subscriber(
    pending_plugin_subscribers: &mut HashMap<Uuid, PendingPluginSubscriber>,
    uuid: Uuid,
    now: tokio::time::Instant,
    saw_remote: bool,
) {
    pending_plugin_subscribers
        .entry(uuid)
        .and_modify(|entry| {
            let capped = entry.first_seen + PLUGIN_SUBSCRIBER_MAX_WAIT;
            entry.deadline = std::cmp::min(capped, now + PLUGIN_SUBSCRIBER_DEBOUNCE);
            entry.saw_remote |= saw_remote;
        })
        .or_insert_with(|| PendingPluginSubscriber {
            first_seen: now,
            deadline: now + PLUGIN_SUBSCRIBER_DEBOUNCE,
            saw_remote,
        });
}

fn diff_known_plugin_props_for_uuid(
    store: &mut CheckpointStore,
    uuid: Uuid,
    known_plugin_props: &mut HashMap<Uuid, BTreeMap<String, String>>,
) -> Result<bool> {
    match known_plugin_props.get_mut(&uuid) {
        Some(existing) => {
            let changed = diff_indexed_plugin_props(store, uuid, existing)?;
            if existing.is_empty() {
                known_plugin_props.remove(&uuid);
            }
            Ok(changed)
        }
        None => {
            let mut current = BTreeMap::new();
            let changed = diff_indexed_plugin_props(store, uuid, &mut current)?;
            if changed && !current.is_empty() {
                known_plugin_props.insert(uuid, current);
            }
            Ok(changed)
        }
    }
}

fn last_saved_advanced(current: Option<i64>, previous: Option<i64>) -> bool {
    match (current, previous) {
        (Some(curr), Some(prev)) => curr > prev,
        (Some(_), None) => true,
        (None, _) => false,
    }
}

fn snapshot_known_notes(
    peer: &LocalNotes,
    store: &mut CheckpointStore,
    compute_attachment_kinds: bool,
) -> Result<HashMap<Uuid, KnownNoteState>> {
    let mut map = HashMap::new();
    let files = store.file_catalog()?;
    let projection = peer.property_read_context_preloaded(store, false)?;
    let (roster, types, unavailable_property_keys) = peer.captured_query_context(&projection);
    let search_roster = Arc::new(SearchRoster::from_parts(roster, types));
    let live_assets = compute_attachment_kinds.then(|| live_assets_map(store));
    for entry in files.winning_claims() {
        let room = format!("note/{}", entry.document);
        let (text, last_saved_ms, last_version, note_metadata, properties) =
            if store.contains(&room)? {
                let cp = store.load(&room)?;
                let text = cp.document.get_text("content").to_string();
                let saved = note_last_saved_ms(&cp.document);
                let vv = cp.document.oplog_vv();
                let (resolved, metadata) =
                    peer.project_note_properties(store, &projection, &room, &text, &cp.document)?;
                (text, saved, vv, metadata, resolved.values)
            } else {
                (
                    String::new(),
                    None,
                    loro::VersionVector::new(),
                    Default::default(),
                    HashMap::new(),
                )
            };
        let sha = sha256_hex(&text);
        let frontmatter = hook_frontmatter(&properties);
        let archived = files.is_archived(&entry.path);
        let related_notes = if archived {
            Vec::new()
        } else {
            capture_linked_query_notes(
                peer,
                store,
                &files,
                &projection,
                entry.path.as_str(),
                &text,
            )?
        };
        let plugin_room = notes_peer::plugins::note_data::plugin_data_room(entry.document);
        let last_plugin_version = resolve_current_plugin_version(store, &plugin_room)
            .ok()
            .flatten();
        let attachment_kinds = live_assets.as_ref().map(|assets| {
            note_attachment_kinds_with_assets(files.resolver(), entry.path.as_str(), &text, assets)
        });
        map.insert(
            entry.document,
            KnownNoteState {
                path: entry.path.as_str().to_owned(),
                content_sha256: sha,
                frontmatter,
                note_metadata,
                properties,
                unavailable_property_keys: unavailable_property_keys.clone(),
                search_roster: Arc::clone(&search_roster),
                presence: projection.note_presence(&room, entry.path.as_str()),
                catalog_mappings: capture_event_mappings(
                    &files,
                    entry.path.as_str(),
                    &related_notes,
                )?,
                related_notes,
                last_markdown: text,
                last_saved_ms,
                last_version,
                archived,
                last_plugin_version,
                attachment_kinds,
            },
        );
    }
    Ok(map)
}

/// Delivers a note event to every compiled `PluginHookSubscriber` with
/// per-subscriber panic containment so one panicking or failing subscriber
/// never blocks delivery to healthy subscribers.
fn deliver_plugin_hook_event(
    subscribers: &[(
        String,
        Arc<dyn notes_peer::spiti_plugin_api::PluginHookSubscriber>,
    )],
    ctx: &notes_peer::spiti_plugin_api::PluginHookContext,
) -> Vec<(String, notes_peer::spiti_plugin_api::PluginError)> {
    let mut failures = Vec::new();
    for (plugin_id, sub) in subscribers {
        let result = notes_peer::plugins::guard::call_plugin(
            plugin_id,
            "hook_subscriber.on_note_event",
            || sub.on_note_event(ctx),
        );
        if let Err(err) = result {
            eprintln!(
                "spiti daemon: plugin hook subscriber `{plugin_id}` failed for {}: {err}",
                ctx.logical_path
            );
            failures.push((plugin_id.clone(), err));
        }
    }
    failures
}

fn dispatch_newly_published_plugin_subscribers(
    workspace: &Arc<FolderWorkspace>,
    known_published_uuids: &mut HashSet<Uuid>,
    known_plugin_props: &mut HashMap<Uuid, BTreeMap<String, String>>,
    pending_plugin_subscribers: &mut HashMap<Uuid, PendingPluginSubscriber>,
    has_plugin_subscribers: bool,
    now: tokio::time::Instant,
    saw_remote: bool,
) {
    let _ = workspace.with_checkpoint(|store, _| {
        let files = store.file_catalog()?;
        let current_published: HashSet<Uuid> =
            files.winning_claims().map(|entry| entry.document).collect();
        // Prune removed, tombstoned, or demoted UUIDs without touching
        // already-published surviving entries before `parse_plugin_data_room` diffs them.
        known_plugin_props.retain(|uuid, _| current_published.contains(uuid));
        let newly_published: Vec<Uuid> = current_published
            .iter()
            .copied()
            .filter(|uuid| !known_published_uuids.contains(uuid))
            .collect();
        if !newly_published.is_empty() {
            let new_rooms: Vec<String> = newly_published
                .iter()
                .map(|uuid| notes_peer::workspace::note_room(*uuid))
                .collect();
            let room_refs: Vec<&str> = new_rooms.iter().map(String::as_str).collect();
            for prop in store.read_indexed_plugin_properties_for_rooms(&room_refs, true)? {
                let Some(uuid) = parse_note_room_uuid(&prop.room) else {
                    continue;
                };
                known_plugin_props
                    .entry(uuid)
                    .or_default()
                    .entry(prop.key)
                    .or_insert(prop.value);
            }
            if has_plugin_subscribers {
                for uuid in newly_published {
                    enqueue_plugin_subscriber(pending_plugin_subscribers, uuid, now, saw_remote);
                }
            }
        }
        *known_published_uuids = current_published;
        Ok(())
    });
}

fn dispatch_plugin_hook_subscribers(
    group_id: Uuid,
    peer: &Arc<LocalNotes>,
    workspace: &Arc<FolderWorkspace>,
    note_uuid: Uuid,
    saw_remote: bool,
    subscribers: &[(
        String,
        Arc<dyn notes_peer::spiti_plugin_api::PluginHookSubscriber>,
    )],
    semaphore: &Arc<Semaphore>,
) {
    let peer = Arc::clone(peer);
    let workspace = Arc::clone(workspace);
    let subscribers: Vec<_> = subscribers
        .iter()
        .map(|(id, sub)| (id.clone(), Arc::clone(sub)))
        .collect();
    let sem = Arc::clone(semaphore);

    tokio::spawn(async move {
        let Ok(_permit) = sem.acquire_owned().await else {
            return;
        };
        let _ = tokio::task::spawn_blocking(move || {
            let resolved = workspace
                .with_checkpoint(|store, _| {
                    let files = store.file_catalog()?;
                    let Some(entry) = files.winning_claim_for(note_uuid) else {
                        return Ok(None);
                    };
                    if entry.document != note_uuid || files.is_archived(&entry.path) {
                        return Ok(None);
                    }
                    let logical_path = files
                        .resolver()
                        .logical_for_storage(&entry.path)
                        .as_str()
                        .to_owned();
                    let note_room = format!("note/{note_uuid}");
                    if !store.contains(&note_room)? {
                        return Ok(None);
                    }
                    let document = store.load(&note_room)?.document;
                    let text = document.get_text("content").to_string();
                    let projection = peer.property_read_context(store)?;
                    let (observed, _) = peer.project_note_properties(
                        store,
                        &projection,
                        &note_room,
                        &text,
                        &document,
                    )?;
                    let properties_json =
                        serde_json::to_string(&hook_frontmatter(&observed.values))?;
                    Ok(Some((logical_path, properties_json)))
                })
                .ok()
                .flatten();
            let Some((logical_path, properties_json)) = resolved else {
                return;
            };
            let ctx = notes_peer::spiti_plugin_api::PluginHookContext {
                group_id: group_id.to_string(),
                event: "note.updated".to_string(),
                logical_path,
                properties_json,
                is_local_edit: !saw_remote,
                is_agent_edit: false,
            };
            let _ = deliver_plugin_hook_event(&subscribers, &ctx);
        })
        .await;
    });
}

/// Spawns a background watcher for one `RunningGroup` that listens to
/// `CheckpointStore::change_log()`, debounces bursts per `(note, hook)`, suppresses loops
/// and duplicate content hashes, and runs matching hooks with bounded concurrency.
#[allow(clippy::too_many_arguments)]
pub fn spawn_group_hook_watcher(
    group_id: Uuid,
    group_name: Arc<RwLock<Option<String>>>,
    markdown_dir: PathBuf,
    workspace: Arc<FolderWorkspace>,
    peer: Arc<LocalNotes>,
    hooks: Vec<HookConfig>,
    hooks_log_path: PathBuf,
    semaphore: Arc<Semaphore>,
    stop_rx: watch::Receiver<bool>,
) -> JoinHandle<()> {
    let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(
        &hooks_log_path,
    )));
    spawn_group_hook_watcher_with_error_store(
        group_id,
        group_name,
        markdown_dir,
        workspace,
        peer,
        hooks,
        hooks_log_path,
        error_store,
        semaphore,
        stop_rx,
    )
}

#[allow(clippy::too_many_arguments)]
pub fn spawn_group_hook_watcher_with_error_store(
    group_id: Uuid,
    group_name: Arc<RwLock<Option<String>>>,
    markdown_dir: PathBuf,
    workspace: Arc<FolderWorkspace>,
    peer: Arc<LocalNotes>,
    hooks: Vec<HookConfig>,
    hooks_log_path: PathBuf,
    error_store: Arc<HookErrorStore>,
    semaphore: Arc<Semaphore>,
    stop_rx: watch::Receiver<bool>,
) -> JoinHandle<()> {
    let (_tx, rx) = watch::channel(Arc::new(ActiveHookSnapshot {
        revision: String::new(),
        hooks_enabled: true,
        hooks,
        sources: HashMap::new(),
    }));
    spawn_group_hook_watcher_with_engine(
        group_id,
        group_name,
        markdown_dir,
        workspace,
        peer,
        rx,
        hooks_log_path,
        error_store,
        semaphore,
        new_ui_command_bridge_slot(),
        stop_rx,
        None,
    )
}

#[allow(clippy::too_many_arguments)]
pub fn spawn_group_hook_watcher_live(
    group_id: Uuid,
    group_name: Arc<RwLock<Option<String>>>,
    markdown_dir: PathBuf,
    workspace: Arc<FolderWorkspace>,
    peer: Arc<LocalNotes>,
    active_rx: watch::Receiver<Arc<ActiveHookSnapshot>>,
    hooks_log_path: PathBuf,
    error_store: Arc<HookErrorStore>,
    semaphore: Arc<Semaphore>,
    ui_command_bridge: UiCommandBridgeSlot,
    stop_rx: watch::Receiver<bool>,
) -> JoinHandle<()> {
    spawn_group_hook_watcher_with_engine(
        group_id,
        group_name,
        markdown_dir,
        workspace,
        peer,
        active_rx,
        hooks_log_path,
        error_store,
        semaphore,
        ui_command_bridge,
        stop_rx,
        None,
    )
}

#[allow(clippy::too_many_arguments)]
fn spawn_group_hook_watcher_with_engine(
    group_id: Uuid,
    group_name: Arc<RwLock<Option<String>>>,
    markdown_dir: PathBuf,
    workspace: Arc<FolderWorkspace>,
    peer: Arc<LocalNotes>,
    active_rx: watch::Receiver<Arc<ActiveHookSnapshot>>,
    hooks_log_path: PathBuf,
    error_store: Arc<HookErrorStore>,
    semaphore: Arc<Semaphore>,
    ui_command_bridge: UiCommandBridgeSlot,
    stop_rx: watch::Receiver<bool>,
    engine_override: Option<PathBuf>,
) -> JoinHandle<()> {
    spawn_group_hook_watcher_inner(
        group_id,
        group_name,
        markdown_dir,
        workspace,
        peer,
        active_rx,
        hooks_log_path,
        error_store,
        semaphore,
        ui_command_bridge,
        stop_rx,
        engine_override,
        None,
    )
}

#[allow(clippy::too_many_arguments)]
fn spawn_group_hook_watcher_inner(
    group_id: Uuid,
    group_name: Arc<RwLock<Option<String>>>,
    markdown_dir: PathBuf,
    workspace: Arc<FolderWorkspace>,
    peer: Arc<LocalNotes>,
    mut active_rx: watch::Receiver<Arc<ActiveHookSnapshot>>,
    hooks_log_path: PathBuf,
    error_store: Arc<HookErrorStore>,
    semaphore: Arc<Semaphore>,
    ui_command_bridge: UiCommandBridgeSlot,
    mut stop_rx: watch::Receiver<bool>,
    engine_override: Option<PathBuf>,
    plugin_subscribers_override: Option<
        Vec<(
            String,
            Arc<dyn notes_peer::spiti_plugin_api::PluginHookSubscriber>,
        )>,
    >,
) -> JoinHandle<()> {
    tokio::spawn(async move {
        let local_endpoint: EndpointId = match peer.endpoint_id().parse() {
            Ok(ep) => ep,
            Err(err) => {
                eprintln!("Hook watcher disabled for group {group_id}: invalid endpoint id: {err}");
                return;
            }
        };

        let initial_snapshot = active_rx.borrow().clone();
        let initial_needs_attachment_kinds = initial_snapshot
            .hooks
            .iter()
            .any(|h| h.enabled && !h.attachment_kinds.is_empty());
        let init = workspace.with_checkpoint(|store, _| {
            let change_log = store.change_log();
            let cursor = change_log.current_seq();
            let known = snapshot_known_notes(&peer, store, initial_needs_attachment_kinds)?;
            let known_plugin_props = read_all_indexed_plugin_props_by_uuid(store)?;
            Ok((change_log, cursor, known, known_plugin_props))
        });
        let (change_log, mut cursor, initial_known, mut known_plugin_props) = match init {
            Ok(v) => v,
            Err(err) => {
                eprintln!("Hook watcher init failed for group {group_id}: {err:#}");
                return;
            }
        };

        let mut hooks_enabled = initial_snapshot.hooks_enabled;
        let mut hooks = initial_snapshot.hooks.clone();
        let mut known_published_uuids: HashSet<Uuid> = initial_known.keys().copied().collect();
        let mut hook_known: Vec<HashMap<Uuid, KnownNoteState>> = vec![initial_known; hooks.len()];
        let plugin_subscribers = plugin_subscribers_override.unwrap_or_else(|| {
            notes_peer::plugins::PluginRegistry::from_compiled().hook_subscribers()
        });
        let mut change_rx = change_log.subscribe();
        let mut pending: HashMap<(Uuid, usize), PendingNote> = HashMap::new();
        let mut pending_plugin_subscribers: HashMap<Uuid, PendingPluginSubscriber> = HashMap::new();

        loop {
            let next_hook_deadline = pending.values().map(|p| p.deadline).min();
            let next_plugin_deadline = pending_plugin_subscribers
                .values()
                .map(|p| p.deadline)
                .min();
            let next_deadline = match (next_hook_deadline, next_plugin_deadline) {
                (Some(a), Some(b)) => Some(std::cmp::min(a, b)),
                (Some(a), None) | (None, Some(a)) => Some(a),
                (None, None) => None,
            };

            tokio::select! {
                _ = stop_rx.changed() => {
                    if *stop_rx.borrow() {
                        break;
                    }
                }
                Ok(()) = active_rx.changed() => {
                    let next = active_rx.borrow_and_update().clone();
                    let prev_hooks = std::mem::replace(&mut hooks, next.hooks.clone());
                    let prev_hook_ids: Vec<String> =
                        prev_hooks.iter().map(|h| h.id.clone()).collect();
                    let prev_known = std::mem::take(&mut hook_known);
                    let mut prev_by_id: HashMap<String, HashMap<Uuid, KnownNoteState>> = prev_hooks
                        .into_iter()
                        .zip(prev_known)
                        .map(|(h, k)| (h.id, k))
                        .collect();
                    let next_needs_attachment_kinds = next
                        .hooks
                        .iter()
                        .any(|h| h.enabled && !h.attachment_kinds.is_empty());
                    let fallback_known = workspace
                        .with_checkpoint(|store, _| {
                            snapshot_known_notes(&peer, store, next_needs_attachment_kinds)
                        })
                        .unwrap_or_default();
                    hook_known = hooks
                        .iter()
                        .map(|h| {
                            prev_by_id
                                .remove(&h.id)
                                .unwrap_or_else(|| fallback_known.clone())
                        })
                        .collect();
                    hooks_enabled = next.hooks_enabled;
                    let next_idx_by_id: HashMap<&str, usize> = hooks
                        .iter()
                        .enumerate()
                        .filter(|(_, h)| h.enabled)
                        .map(|(idx, h)| (h.id.as_str(), idx))
                        .collect();
                    let prev_pending = std::mem::take(&mut pending);
                    for ((uuid, old_idx), entry) in prev_pending {
                        let Some(hook_id) = prev_hook_ids.get(old_idx) else {
                            continue;
                        };
                        let Some(&new_idx) = next_idx_by_id.get(hook_id.as_str()) else {
                            continue;
                        };
                        match pending.entry((uuid, new_idx)) {
                            std::collections::hash_map::Entry::Occupied(mut occupied) => {
                                let existing = occupied.get_mut();
                                if entry.is_explicit_save && !existing.is_explicit_save {
                                    existing.deadline = entry.deadline;
                                    existing.is_explicit_save = true;
                                } else {
                                    existing.deadline =
                                        std::cmp::min(existing.deadline, entry.deadline);
                                }
                                existing.saw_remote |= entry.saw_remote;
                                if entry.plugin_props_changed {
                                    existing.plugin_props_changed = true;
                                    existing.plugin_props_has_non_agent |=
                                        entry.plugin_props_has_non_agent;
                                    if entry.plugin_props_attribution.is_some() {
                                        existing.plugin_props_attribution =
                                            entry.plugin_props_attribution;
                                        existing.plugin_props_is_agent_author =
                                            entry.plugin_props_is_agent_author;
                                    }
                                }
                            }
                            std::collections::hash_map::Entry::Vacant(vacant) => {
                                vacant.insert(entry);
                            }
                        }
                    }
                }
                res = change_rx.changed() => {
                    if res.is_err() {
                        break;
                    }
                    let prev_cursor = cursor;
                    let delta = change_log.since(prev_cursor, None);
                    let now = tokio::time::Instant::now();
                    match delta {
                        RoomDelta::Rooms { next_seq, rooms } => {
                            cursor = next_seq;
                            let mut catalog_changed = false;
                            let mut settings_changed = false;
                            let mut assets_changed = false;
                            let mut catalog_remote = false;
                            let mut assets_remote = false;
                            let mut note_rooms: Vec<(Uuid, String, bool)> = Vec::new();
                            let mut plugin_rooms: Vec<(Uuid, String, bool)> = Vec::new();
                            for room in rooms {
                                if room == CATALOG_ROOM {
                                    catalog_changed = true;
                                    if change_log.has_remote_change_since(prev_cursor, CATALOG_ROOM) {
                                        catalog_remote = true;
                                    }
                                } else if room == SETTINGS_ROOM {
                                    settings_changed = true;
                                    if change_log.has_remote_change_since(prev_cursor, SETTINGS_ROOM)
                                    {
                                        catalog_remote = true;
                                    }
                                } else if room == notes_peer::workspace::ASSETS_ROOM {
                                    assets_changed = true;
                                    if change_log.has_remote_change_since(
                                        prev_cursor,
                                        notes_peer::workspace::ASSETS_ROOM,
                                    ) {
                                        assets_remote = true;
                                    }
                                } else if let Some(uuid) = parse_note_room_uuid(&room) {
                                    let saw_remote =
                                        change_log.has_remote_change_since(prev_cursor, &room);
                                    note_rooms.push((uuid, room, saw_remote));
                                } else if let Some(uuid) =
                                    notes_peer::plugins::note_data::parse_plugin_data_room(&room)
                                {
                                    let saw_remote =
                                        change_log.has_remote_change_since(prev_cursor, &room);
                                    plugin_rooms.push((uuid, room, saw_remote));
                                }
                            }
                            if catalog_changed {
                                dispatch_newly_published_plugin_subscribers(
                                    &workspace,
                                    &mut known_published_uuids,
                                    &mut known_plugin_props,
                                    &mut pending_plugin_subscribers,
                                    !plugin_subscribers.is_empty(),
                                    now,
                                    catalog_remote,
                                );
                            }
                            if catalog_changed || settings_changed {
                                schedule_catalog_diff(
                                    &workspace,
                                    &hooks,
                                    &hook_known,
                                    &mut pending,
                                    now,
                                    catalog_remote,
                                    settings_changed,
                                );
                            }
                            for (uuid, room, saw_remote) in note_rooms {
                                let current_last_saved_ms = workspace
                                    .with_checkpoint(|store, _| {
                                        if !store.contains(&room)? {
                                            return Ok(None);
                                        }
                                        Ok(note_last_saved_ms(&store.load(&room)?.document))
                                    })
                                    .ok()
                                    .flatten();
                                for (hook_idx, hook) in hooks.iter().enumerate() {
                                    if !hook.enabled {
                                        continue;
                                    }
                                    let prev_last_saved_ms = hook_known[hook_idx]
                                        .get(&uuid)
                                        .and_then(|k| k.last_saved_ms);
                                    let fire_saved_immediately =
                                        last_saved_advanced(current_last_saved_ms, prev_last_saved_ms)
                                            && hook.events.contains(&HookEvent::NoteSaved);
                                    let deadline = if fire_saved_immediately {
                                        now
                                    } else {
                                        now + Duration::from_secs(hook.debounce_secs)
                                    };
                                    pending
                                        .entry((uuid, hook_idx))
                                        .and_modify(|p| {
                                            if fire_saved_immediately {
                                                p.deadline = now;
                                                p.is_explicit_save = true;
                                            } else if !p.is_explicit_save {
                                                p.deadline = deadline;
                                            }
                                            p.saw_remote |= saw_remote;
                                        })
                                        .or_insert_with(|| {
                                            PendingNote::new(
                                                deadline,
                                                saw_remote,
                                                fire_saved_immediately,
                                            )
                                        });
                                }
                                if !plugin_subscribers.is_empty() {
                                    enqueue_plugin_subscriber(
                                        &mut pending_plugin_subscribers,
                                        uuid,
                                        now,
                                        saw_remote,
                                    );
                                }
                            }
                            if !plugin_rooms.is_empty() {
                                let _ = workspace.with_checkpoint(|store, _| {
                                    for (uuid, room, saw_remote) in plugin_rooms {
                                        let changed = match diff_known_plugin_props_for_uuid(
                                            store,
                                            uuid,
                                            &mut known_plugin_props,
                                        ) {
                                            Ok(changed) => changed,
                                            Err(_) => continue,
                                        };
                                        if !changed {
                                            let any_known = hook_known
                                                .iter()
                                                .any(|known_map| known_map.contains_key(&uuid));
                                            if any_known
                                                && let Ok(current_plugin_version) =
                                                    resolve_current_plugin_version(store, &room)
                                            {
                                                for known_map in &mut hook_known {
                                                    if let Some(known) = known_map.get_mut(&uuid) {
                                                        known.last_plugin_version =
                                                            current_plugin_version.clone();
                                                    }
                                                }
                                            }
                                            continue;
                                        }
                                        if hooks.iter().any(|h| h.enabled) {
                                            let current_plugin_version =
                                                resolve_current_plugin_version(store, &room)
                                                    .ok()
                                                    .flatten();
                                            let plugin_doc =
                                                load_plugin_room_doc(store, uuid).ok().flatten();
                                            let projection = peer.property_read_context(store).ok();
                                            let people =
                                                projection.as_ref().and_then(|p| p.people());
                                            let attr = plugin_doc.as_ref().and_then(|doc| {
                                                latest_commit_attribution(
                                                    doc,
                                                    store.author(),
                                                    local_endpoint,
                                                    people,
                                                )
                                            });
                                            let is_agent_author = people
                                                .zip(
                                                    attr.as_ref()
                                                        .and_then(|a| a.author_id.as_deref()),
                                                )
                                                .is_some_and(|(roster, id)| {
                                                    roster.is_agent_npub(id)
                                                });
                                            for (hook_idx, hook) in hooks.iter().enumerate() {
                                                if !hook.enabled {
                                                    continue;
                                                }
                                                let prev_plugin_version = hook_known[hook_idx]
                                                    .get(&uuid)
                                                    .and_then(|k| k.last_plugin_version.as_ref());
                                                let has_non_agent =
                                                    plugin_doc.as_ref().is_some_and(|doc| {
                                                        has_non_agent_change_since(
                                                            doc,
                                                            prev_plugin_version,
                                                            people,
                                                        )
                                                    });
                                                if let Some(known) =
                                                    hook_known[hook_idx].get_mut(&uuid)
                                                {
                                                    known.last_plugin_version =
                                                        current_plugin_version.clone();
                                                }
                                                let deadline =
                                                    now + Duration::from_secs(hook.debounce_secs);
                                                pending
                                                    .entry((uuid, hook_idx))
                                                    .and_modify(|p| {
                                                        if !p.is_explicit_save {
                                                            p.deadline = deadline;
                                                        }
                                                        p.saw_remote |= saw_remote;
                                                        p.plugin_props_changed = true;
                                                        p.plugin_props_has_non_agent |=
                                                            has_non_agent;
                                                        p.plugin_props_is_agent_author =
                                                            is_agent_author;
                                                        p.plugin_props_attribution = attr.clone();
                                                    })
                                                    .or_insert_with(|| PendingNote {
                                                        deadline,
                                                        saw_remote,
                                                        is_explicit_save: false,
                                                        plugin_props_changed: true,
                                                        plugin_props_has_non_agent: has_non_agent,
                                                        plugin_props_is_agent_author:
                                                            is_agent_author,
                                                        plugin_props_attribution: attr.clone(),
                                                    });
                                            }
                                        }
                                        if !plugin_subscribers.is_empty() {
                                            enqueue_plugin_subscriber(
                                                &mut pending_plugin_subscribers,
                                                uuid,
                                                now,
                                                saw_remote,
                                            );
                                        }
                                    }
                                    Ok(())
                                });
                            }
                            if assets_changed {
                                schedule_attachment_diff(
                                    &workspace,
                                    &hooks,
                                    &hook_known,
                                    &mut pending,
                                    now,
                                    assets_remote,
                                );
                            }
                        }
                        RoomDelta::FullSync { next_seq } => {
                            cursor = next_seq;
                            schedule_catalog_diff(
                                &workspace,
                                &hooks,
                                &hook_known,
                                &mut pending,
                                now,
                                true,
                                true,
                            );
                            if let Ok((current_published, new_plugin_props)) =
                                workspace.with_checkpoint(|store, _| {
                                    let current_published: HashSet<Uuid> = store
                                        .file_catalog()?
                                        .winning_claims()
                                        .map(|entry| entry.document)
                                        .collect();
                                    let new_plugin_props =
                                        read_all_indexed_plugin_props_by_uuid(store)?;
                                    Ok((current_published, new_plugin_props))
                                })
                            {
                                if !plugin_subscribers.is_empty() {
                                    for &uuid in &current_published {
                                        if !known_published_uuids.contains(&uuid) {
                                            enqueue_plugin_subscriber(
                                                &mut pending_plugin_subscribers,
                                                uuid,
                                                now,
                                                true,
                                            );
                                            continue;
                                        }
                                        let changed = match (
                                            known_plugin_props.get(&uuid),
                                            new_plugin_props.get(&uuid),
                                        ) {
                                            (None, None) => false,
                                            (Some(a), Some(b)) => a != b,
                                            (Some(a), None) => !a.is_empty(),
                                            (None, Some(b)) => !b.is_empty(),
                                        };
                                        if changed {
                                            enqueue_plugin_subscriber(
                                                &mut pending_plugin_subscribers,
                                                uuid,
                                                now,
                                                true,
                                            );
                                        }
                                    }
                                }
                                known_published_uuids = current_published;
                                known_plugin_props = new_plugin_props;
                            }
                        }
                    }
                }
                _ = async {
                    if let Some(dl) = next_deadline {
                        tokio::time::sleep_until(dl).await;
                    }
                }, if next_deadline.is_some() => {
                    let now = tokio::time::Instant::now();
                    let ready_plugin: Vec<(Uuid, PendingPluginSubscriber)> =
                        pending_plugin_subscribers
                            .iter()
                            .filter(|(_, p)| p.deadline <= now)
                            .map(|(uuid, p)| (*uuid, p.clone()))
                            .collect();
                    for (uuid, _) in &ready_plugin {
                        pending_plugin_subscribers.remove(uuid);
                    }
                    for (uuid, pending_info) in ready_plugin {
                        dispatch_plugin_hook_subscribers(
                            group_id,
                            &peer,
                            &workspace,
                            uuid,
                            pending_info.saw_remote,
                            &plugin_subscribers,
                            &semaphore,
                        );
                    }

                    let ready: Vec<((Uuid, usize), PendingNote)> = pending
                        .iter()
                        .filter(|(_, p)| p.deadline <= now)
                        .map(|(key, p)| (*key, p.clone()))
                        .collect();
                    for (key, _) in &ready {
                        pending.remove(key);
                    }
                    let current_group_name = group_name.read().await.clone();
                    // Reuse the catalog while draining ready hooks, without keeping the
                    // full snapshot resident while the watcher is idle.
                    let mut search_catalog = None;
                    for ((note_uuid, hook_idx), pending_info) in ready {
                        let hook = &hooks[hook_idx];
                        let emit_note_saved = pending_info.is_explicit_save
                            && hook.events.contains(&HookEvent::NoteSaved);
                        let recorded_plugin_props = pending_info.recorded_plugin_props();
                        let prepared = workspace.with_checkpoint(|store, _| {
                            let catalog = HookSearchCatalog::cached(&mut search_catalog, store)?;
                            let compute_attachment_kinds =
                                hook.enabled && !hook.attachment_kinds.is_empty();
                            let Some(ctx) = process_ready_note(
                                &peer,
                                store,
                                catalog,
                                group_id,
                                current_group_name.clone(),
                                &markdown_dir,
                                local_endpoint,
                                note_uuid,
                                pending_info.saw_remote,
                                emit_note_saved,
                                compute_attachment_kinds,
                                recorded_plugin_props.as_ref(),
                                &mut hook_known[hook_idx],
                            )? else {
                                return Ok(None);
                            };
                            if !evaluate_hook(hook, &ctx).matched {
                                return Ok(None);
                            }
                            let scope = hook.has_search_query().then(|| {
                                let scope = HookSearchCatalog::make_search_scope(store, &catalog.files, hook.view_path.as_deref(), false)?;
                                Ok::<_, anyhow::Error>((scope, ctx.search_roster.clone()))
                            });
                            Ok(Some((ctx, scope)))
                        });
                        let Ok(Some((ctx, scope))) = prepared else {
                            continue;
                        };
                        if !hooks_enabled || !hook.enabled {
                            continue;
                        }
                        let payload = HookPayload::from_context(hook, &ctx);
                        let hook_clone = hook.clone();
                        let log_path = hooks_log_path.clone();
                        let err_store = Arc::clone(&error_store);
                        let sem = semaphore.clone();
                        let gate_rx = active_rx.clone();
                        let peer_clone = Arc::clone(&peer);
                        let ui_bridge_clone = ui_command_bridge
                            .read()
                            .ok()
                            .and_then(|guard| guard.clone());
                        if let Some(scope) = scope {
                            let (scope, roster) = match scope {
                                Ok(prepared) => prepared,
                                Err(err) => {
                                    let entry = HookLogEntry {
                                        timestamp_ms: now_epoch_ms(),
                                        hook_id: hook.id.clone(),
                                        event: ctx.event,
                                        group: ctx
                                            .group_slug
                                            .clone()
                                            .unwrap_or_else(|| ctx.group_id.to_string()),
                                        path: ctx.effective_logical_path(),
                                        status: "search_error".to_owned(),
                                        exit_code: None,
                                        duration_ms: 0,
                                        error: Some(truncate_utf8(
                                            &err.to_string(),
                                            MAX_ERROR_SNIPPET_BYTES,
                                        )),
                                    };
                                    if let Err(log_err) = append_hook_log(&log_path, &entry) {
                                        eprintln!(
                                            "Failed to write hook log {}: {log_err:#}",
                                            log_path.display()
                                        );
                                    }
                                    record_hook_error_outcome(&err_store, &entry);
                                    continue;
                                }
                            };
                            let engine_override_clone = engine_override.clone();
                            tokio::spawn(async move {
                                if !gate_rx.borrow().is_hook_effectively_enabled(&hook_clone.id) {
                                    return;
                                }
                                let Ok(_permit) = sem.acquire_owned().await else {
                                    return;
                                };
                                if !gate_rx.borrow().is_hook_effectively_enabled(&hook_clone.id) {
                                    return;
                                }
                                let started = Instant::now();
                                let search_result = match engine_override_clone {
                                    Some(ref engine_path) => {
                                        evaluate_search_query_with_engine(
                                            engine_path,
                                            &hook_clone,
                                            &ctx,
                                            &roster,
                                            scope,
                                        )
                                        .await
                                    }
                                    None => {
                                        evaluate_search_query(
                                            &hook_clone,
                                            &ctx,
                                            &roster,
                                            scope,
                                        )
                                        .await
                                    }
                                };
                                match search_result {
                                    Ok(true) => {
                                        if !gate_rx
                                            .borrow()
                                            .is_hook_effectively_enabled(&hook_clone.id)
                                        {
                                            return;
                                        }
                                        let result = execute_hook(
                                            hook_clone,
                                            payload,
                                            Some(log_path),
                                            Some(peer_clone),
                                            ui_bridge_clone,
                                        )
                                        .await;
                                        record_hook_error_outcome(&err_store, &result.entry);
                                    }
                                    Ok(false) => {}
                                    Err(err) => {
                                        let entry = HookLogEntry {
                                            timestamp_ms: now_epoch_ms(),
                                            hook_id: hook_clone.id.clone(),
                                            event: ctx.event,
                                            group: ctx
                                                .group_slug
                                                .clone()
                                                .unwrap_or_else(|| ctx.group_id.to_string()),
                                            path: ctx.effective_logical_path(),
                                            status: "search_error".to_owned(),
                                            exit_code: None,
                                            duration_ms: started.elapsed().as_millis() as u64,
                                            error: Some(truncate_utf8(
                                                &err.to_string(),
                                                MAX_ERROR_SNIPPET_BYTES,
                                            )),
                                        };
                                        if let Err(log_err) = append_hook_log(&log_path, &entry) {
                                            eprintln!(
                                                "Failed to write hook log {}: {log_err:#}",
                                                log_path.display()
                                            );
                                        }
                                        record_hook_error_outcome(&err_store, &entry);
                                    }
                                }
                            });
                        } else {
                            tokio::spawn(async move {
                                if !gate_rx.borrow().is_hook_effectively_enabled(&hook_clone.id) {
                                    return;
                                }
                                let Ok(_permit) = sem.acquire_owned().await else {
                                    return;
                                };
                                if !gate_rx.borrow().is_hook_effectively_enabled(&hook_clone.id) {
                                    return;
                                }
                                let result = execute_hook(
                                    hook_clone,
                                    payload,
                                    Some(log_path),
                                    Some(peer_clone),
                                    ui_bridge_clone,
                                )
                                .await;
                                record_hook_error_outcome(&err_store, &result.entry);
                            });
                        }
                    }
                }
            }
        }
    })
}

fn schedule_catalog_diff(
    workspace: &FolderWorkspace,
    hooks: &[HookConfig],
    hook_known: &[HashMap<Uuid, KnownNoteState>],
    pending: &mut HashMap<(Uuid, usize), PendingNote>,
    now: tokio::time::Instant,
    saw_remote: bool,
    include_all_existing: bool,
) {
    let catalog_map: HashMap<Uuid, String> = workspace
        .with_checkpoint(|store, _| {
            let catalog = store.file_catalog()?;
            Ok(catalog
                .winning_claims()
                .map(|entry| (entry.document, entry.path.as_str().to_owned()))
                .collect())
        })
        .unwrap_or_default();

    for (hook_idx, hook) in hooks.iter().enumerate() {
        if !hook.enabled {
            continue;
        }
        let known_notes = &hook_known[hook_idx];
        let deadline = now + Duration::from_secs(hook.debounce_secs);

        for (uuid, path) in &catalog_map {
            let changed = include_all_existing
                || match known_notes.get(uuid) {
                    None => true,
                    Some(prev) => prev.path != *path,
                };
            if changed {
                pending
                    .entry((*uuid, hook_idx))
                    .and_modify(|p| {
                        if !p.is_explicit_save {
                            p.deadline = deadline;
                        }
                        p.saw_remote |= saw_remote;
                    })
                    .or_insert_with(|| PendingNote::new(deadline, saw_remote, false));
            }
        }
        for uuid in known_notes.keys() {
            if !catalog_map.contains_key(uuid) {
                pending
                    .entry((*uuid, hook_idx))
                    .and_modify(|p| {
                        if !p.is_explicit_save {
                            p.deadline = deadline;
                        }
                        p.saw_remote |= saw_remote;
                    })
                    .or_insert_with(|| PendingNote::new(deadline, saw_remote, false));
            }
        }
    }
}

fn live_assets_map(
    store: &CheckpointStore,
) -> HashMap<String, notes_peer::workspace_path::AssetPath> {
    store
        .contains(notes_peer::workspace::ASSETS_ROOM)
        .ok()
        .filter(|exists| *exists)
        .and_then(|_| store.load(notes_peer::workspace::ASSETS_ROOM).ok())
        .and_then(|cp| notes_peer::workspace_ops::live_assets_in_checkpoint(&cp).ok())
        .unwrap_or_default()
}

fn note_attachment_kinds_with_assets(
    resolver: &notes_peer::logical_path::PathResolver,
    storage_path: &str,
    markdown: &str,
    live_assets: &HashMap<String, notes_peer::workspace_path::AssetPath>,
) -> Vec<notes_peer::workspace_path::AttachmentKind> {
    let Ok(source) = WorkspacePath::parse(storage_path) else {
        return Vec::new();
    };
    let mut kinds = Vec::new();
    for asset in notes_peer::link_rewrite::referenced_assets_in_body(
        markdown,
        &source,
        resolver,
        live_assets,
    ) {
        if !kinds.contains(&asset.kind) {
            kinds.push(asset.kind);
        }
    }
    kinds
}

fn note_attachment_kinds(
    store: &CheckpointStore,
    resolver: &notes_peer::logical_path::PathResolver,
    storage_path: &str,
    markdown: &str,
) -> Vec<notes_peer::workspace_path::AttachmentKind> {
    let live_assets = live_assets_map(store);
    note_attachment_kinds_with_assets(resolver, storage_path, markdown, &live_assets)
}

fn schedule_attachment_diff(
    workspace: &FolderWorkspace,
    hooks: &[HookConfig],
    hook_known: &[HashMap<Uuid, KnownNoteState>],
    pending: &mut HashMap<(Uuid, usize), PendingNote>,
    now: tokio::time::Instant,
    saw_remote: bool,
) {
    let relevant_hooks: Vec<usize> = hooks
        .iter()
        .enumerate()
        .filter_map(|(idx, hook)| {
            (hook.enabled && !hook.attachment_kinds.is_empty()).then_some(idx)
        })
        .collect();
    if relevant_hooks.is_empty() {
        return;
    }
    let Ok(changed_pairs) = workspace.with_checkpoint(|store, _| {
        let files = store.file_catalog()?;
        let live_assets = live_assets_map(store);
        let mut changed = Vec::new();
        for entry in files.winning_claims() {
            if files.is_archived(&entry.path) {
                continue;
            }
            for &hook_idx in &relevant_hooks {
                let Some(prev) = hook_known[hook_idx].get(&entry.document) else {
                    continue;
                };
                let current_kinds = note_attachment_kinds_with_assets(
                    files.resolver(),
                    entry.path.as_str(),
                    &prev.last_markdown,
                    &live_assets,
                );
                let changed_for_hook = match prev.attachment_kinds.as_deref() {
                    Some(prev_kinds) => prev_kinds != current_kinds.as_slice(),
                    None => !current_kinds.is_empty(),
                };
                if changed_for_hook {
                    changed.push((entry.document, hook_idx));
                }
            }
        }
        Ok(changed)
    }) else {
        return;
    };
    for (uuid, hook_idx) in changed_pairs {
        let deadline = now + Duration::from_secs(hooks[hook_idx].debounce_secs);
        pending
            .entry((uuid, hook_idx))
            .and_modify(|p| {
                if !p.is_explicit_save {
                    p.deadline = deadline;
                }
                p.saw_remote |= saw_remote;
            })
            .or_insert_with(|| PendingNote::new(deadline, saw_remote, false));
    }
}

#[allow(clippy::too_many_arguments)]
fn process_ready_note(
    peer: &LocalNotes,
    store: &CheckpointStore,
    catalog: &HookSearchCatalog,
    group_id: Uuid,
    group_name: Option<String>,
    markdown_dir: &Path,
    local_endpoint: EndpointId,
    note_uuid: Uuid,
    saw_remote: bool,
    emit_note_saved: bool,
    compute_attachment_kinds: bool,
    recorded_plugin_props: Option<&RecordedPluginPropChange>,
    known_notes: &mut HashMap<Uuid, KnownNoteState>,
) -> Result<Option<NoteEventContext>> {
    let files = &catalog.files;
    let catalog_path = match files.winning_claim_for(note_uuid) {
        Some(winner) if winner.document == note_uuid => Some(winner.path.as_str().to_owned()),
        Some(_) => {
            // A live losing claim is neither an update to the winning note nor a deletion.
            known_notes.remove(&note_uuid);
            return Ok(None);
        }
        None => None,
    };

    let Some(path) = catalog_path else {
        let Some(prev) = known_notes.remove(&note_uuid) else {
            return Ok(None);
        };
        let logical_path = prev
            .catalog_mappings
            .first()
            .map(|path| path.logical_path.clone());
        let archived_by_ancestor = logical_path
            .as_deref()
            .map(LogicalPath::parse)
            .transpose()?
            .is_some_and(|path| files.logical_archive_ancestor(&path).is_some());
        let mut ctx = build_note_context(
            peer,
            store,
            files,
            group_id,
            group_name,
            markdown_dir,
            local_endpoint,
            Some(note_uuid),
            prev.path,
            logical_path,
            HookEvent::NoteDeleted,
            !saw_remote,
            None,
        )?;
        ctx.is_local_device = !saw_remote;
        ctx.frontmatter = prev.frontmatter;
        ctx.note_metadata = prev.note_metadata;
        ctx.archived_at_event = prev.archived || archived_by_ancestor;
        ctx.properties = prev.properties;
        ctx.unavailable_property_keys = prev.unavailable_property_keys;
        ctx.search_roster = prev.search_roster;
        ctx.presence = prev.presence;
        ctx.related_notes = prev.related_notes;
        ctx.catalog_mappings_at_deletion = Some(prev.catalog_mappings);
        ctx.diff = unified_line_diff(&prev.last_markdown, "");
        ctx.body = Some(prev.last_markdown);
        if compute_attachment_kinds {
            if let Some(prev_kinds) = prev.attachment_kinds {
                ctx.attachment_kinds = prev_kinds;
            } else {
                catalog.populate_attachment_kinds(store, &mut ctx);
            }
        }
        return Ok(Some(ctx));
    };

    let room = format!("note/{note_uuid}");
    if !store.contains(&room)? {
        return Ok(None);
    }

    let current_doc = store.load(&room)?.document;
    let current_last_saved_ms = note_last_saved_ms(&current_doc);
    let current_version = current_doc.oplog_vv();
    let plugin_room = notes_peer::plugins::note_data::plugin_data_room(note_uuid);
    let current_plugin_version = resolve_current_plugin_version(store, &plugin_room)?;
    let event = if emit_note_saved {
        HookEvent::NoteSaved
    } else if known_notes.contains_key(&note_uuid) {
        HookEvent::NoteUpdated
    } else {
        HookEvent::NoteCreated
    };

    let mut ctx = build_note_context(
        peer,
        store,
        files,
        group_id,
        group_name,
        markdown_dir,
        local_endpoint,
        Some(note_uuid),
        path.clone(),
        catalog.logical_path(&path),
        event,
        !saw_remote,
        Some(&current_doc),
    )?;
    if compute_attachment_kinds {
        catalog.populate_attachment_kinds(store, &mut ctx);
    }
    ctx.archived_at_event = files.is_archived(&WorkspacePath::parse(&path)?);

    let new_sha = ctx.content_sha256.clone().unwrap_or_default();
    let (
        body_changed,
        path_changed,
        props_changed,
        attachment_kinds_changed,
        explicit_save,
        note_advanced,
        plugin_advanced,
        prev_version,
        prev_plugin_version,
    ) = if let Some(prev) = known_notes.get(&note_uuid) {
        let body_changed = prev.content_sha256 != new_sha;
        let path_changed = prev.path != path;
        let props_changed = prev.frontmatter != ctx.frontmatter;
        let attachment_kinds_changed = compute_attachment_kinds
            && match prev.attachment_kinds.as_deref() {
                Some(prev_kinds) => prev_kinds != ctx.attachment_kinds.as_slice(),
                None => !ctx.attachment_kinds.is_empty(),
            };
        let explicit_save =
            emit_note_saved && last_saved_advanced(current_last_saved_ms, prev.last_saved_ms);
        let note_advanced = prev.last_version != current_version;
        let plugin_advanced = props_changed
            && (recorded_plugin_props.is_some()
                || prev.last_plugin_version != current_plugin_version);
        (
            body_changed,
            path_changed,
            props_changed,
            attachment_kinds_changed,
            explicit_save,
            note_advanced,
            plugin_advanced,
            Some(prev.last_version.clone()),
            prev.last_plugin_version.clone(),
        )
    } else {
        (
            true,
            true,
            true,
            false,
            emit_note_saved,
            true,
            false,
            None,
            None,
        )
    };

    if let Some(prev) = known_notes.get_mut(&note_uuid)
        && !body_changed
        && !path_changed
        && !props_changed
        && !attachment_kinds_changed
        && !explicit_save
    {
        prev.last_version = current_version;
        prev.archived = ctx.archived_at_event;
        prev.last_plugin_version = current_plugin_version;
        prev.attachment_kinds = compute_attachment_kinds.then(|| ctx.attachment_kinds.clone());
        return Ok(None);
    }

    let current_plugin_doc = if plugin_advanced && recorded_plugin_props.is_none() {
        load_plugin_room_doc(store, note_uuid)?
    } else {
        None
    };

    if !note_advanced && plugin_advanced {
        if let Some(recorded) = recorded_plugin_props {
            if let Some(attr) = recorded.attribution.as_ref() {
                ctx.timestamp_ms = if attr.timestamp_ms > 0 {
                    attr.timestamp_ms
                } else {
                    now_epoch_ms()
                };
                ctx.author_id = attr.author_id.clone();
                ctx.author_name = attr.author_name.clone();
                ctx.agent_session_id = attr.agent_session_id.clone();
                ctx.is_local_device = !saw_remote && attr.is_local_device;
            } else {
                ctx.timestamp_ms = now_epoch_ms();
                ctx.author_id = None;
                ctx.author_name = None;
                ctx.agent_session_id = None;
                ctx.is_local_device = !saw_remote;
            }
            if recorded.is_agent_author {
                ctx.edit_origin = EditOrigin::CliAgent;
            }
            if (ctx.agent_session_id.is_some() || ctx.edit_origin == EditOrigin::CliAgent)
                && recorded.has_non_agent
            {
                ctx.agent_session_id = None;
                if ctx.edit_origin == EditOrigin::CliAgent {
                    ctx.edit_origin = EditOrigin::Unknown;
                }
            }
        } else if let Some(plugin_doc) = current_plugin_doc.as_ref() {
            let projection = peer.property_read_context(store)?;
            if let Some(attr) = latest_commit_attribution(
                plugin_doc,
                store.author(),
                local_endpoint,
                projection.people(),
            ) {
                ctx.timestamp_ms = if attr.timestamp_ms > 0 {
                    attr.timestamp_ms
                } else {
                    now_epoch_ms()
                };
                ctx.author_id = attr.author_id;
                ctx.author_name = attr.author_name;
                ctx.agent_session_id = attr.agent_session_id;
                ctx.is_local_device = !saw_remote && attr.is_local_device;
            } else {
                ctx.timestamp_ms = now_epoch_ms();
                ctx.author_id = None;
                ctx.author_name = None;
                ctx.agent_session_id = None;
                ctx.is_local_device = !saw_remote;
            }
            let is_plugin_agent = projection
                .people()
                .zip(ctx.author_id.as_deref())
                .is_some_and(|(roster, id)| roster.is_agent_npub(id));
            if is_plugin_agent {
                ctx.edit_origin = EditOrigin::CliAgent;
            }
            if (ctx.agent_session_id.is_some() || ctx.edit_origin == EditOrigin::CliAgent)
                && has_non_agent_change_since(
                    plugin_doc,
                    prev_plugin_version.as_ref(),
                    projection.people(),
                )
            {
                ctx.agent_session_id = None;
                if ctx.edit_origin == EditOrigin::CliAgent {
                    ctx.edit_origin = EditOrigin::Unknown;
                }
            }
        }
        ctx.added_lines = 0;
        ctx.removed_lines = 0;
        ctx.diff = None;
    } else if !note_advanced
        && (props_changed || attachment_kinds_changed)
        && !body_changed
        && !path_changed
        && !explicit_save
    {
        // Resolved properties or linked attachments changed outside the note room.
        ctx.timestamp_ms = now_epoch_ms();
        ctx.author_id = None;
        ctx.author_name = None;
        ctx.agent_session_id = None;
        ctx.is_local_device = !saw_remote;
        ctx.added_lines = 0;
        ctx.removed_lines = 0;
        ctx.diff = None;
    } else {
        // If any commit in either changed room since the hook's last known version came from a
        // human, do not let a trailing agent edit inside the same debounce window suppress it.
        let projection = peer.property_read_context(store)?;
        let human_in_note =
            has_non_agent_change_since(&current_doc, prev_version.as_ref(), projection.people());
        let human_in_plugin = plugin_advanced
            && match recorded_plugin_props {
                Some(recorded) => recorded.has_non_agent,
                None => current_plugin_doc.as_ref().is_some_and(|pd| {
                    has_non_agent_change_since(
                        pd,
                        prev_plugin_version.as_ref(),
                        projection.people(),
                    )
                }),
            };
        if (ctx.agent_session_id.is_some() || ctx.edit_origin == EditOrigin::CliAgent)
            && (human_in_note || human_in_plugin)
        {
            ctx.agent_session_id = None;
            if ctx.edit_origin == EditOrigin::CliAgent {
                ctx.edit_origin = EditOrigin::Unknown;
            }
        }
        ctx.is_local_device = !saw_remote;
        if emit_note_saved && let Some(ts) = current_last_saved_ms {
            ctx.timestamp_ms = ts;
        }
        ctx.diff = if ctx.event == HookEvent::NoteCreated {
            None
        } else if let Some(prev) = known_notes.get(&note_uuid) {
            unified_line_diff(
                prev.last_markdown.as_str(),
                ctx.body.as_deref().unwrap_or(""),
            )
        } else {
            None
        };
    }

    known_notes.insert(
        note_uuid,
        KnownNoteState {
            path,
            content_sha256: new_sha,
            frontmatter: ctx.frontmatter.clone(),
            note_metadata: ctx.note_metadata.clone(),
            properties: ctx.properties.clone(),
            unavailable_property_keys: ctx.unavailable_property_keys.clone(),
            search_roster: Arc::clone(&ctx.search_roster),
            presence: ctx.presence.clone(),
            catalog_mappings: capture_event_mappings(files, &ctx.path, &ctx.related_notes)?,
            related_notes: ctx.related_notes.clone(),
            last_markdown: ctx.body.clone().unwrap_or_default(),
            last_saved_ms: current_last_saved_ms,
            last_version: current_version,
            archived: ctx.archived_at_event,
            last_plugin_version: current_plugin_version,
            attachment_kinds: compute_attachment_kinds.then(|| ctx.attachment_kinds.clone()),
        },
    );
    Ok(Some(ctx))
}

#[cfg(test)]
mod tests {
    use super::*;
    use loro::LoroDoc;
    use notes_peer::{
        checkpoint::RoomCheckpoint, workspace::Catalog, workspace_path::WorkspacePath,
    };
    use tempfile::tempdir;

    #[test]
    fn glob_matches_single_double_star_and_question_mark() {
        assert!(glob_matches(
            "projects/**/*.md",
            "projects/spiti/ideas/hooks.md"
        ));
        assert!(glob_matches("projects/**/*.md", "projects/hooks.md"));
        assert!(!glob_matches("projects/**/*.md", "inbox/hooks.md"));
        assert!(!glob_matches(
            "projects/**/*.md",
            "projects/spiti/hooks.txt"
        ));

        assert!(glob_matches("inbox/*.md", "inbox/note.md"));
        assert!(!glob_matches("inbox/*.md", "inbox/sub/note.md"));

        assert!(glob_matches("notes/day-?.md", "notes/day-1.md"));
        assert!(!glob_matches("notes/day-?.md", "notes/day-12.md"));

        assert!(glob_matches("**/*.md", "readme.md"));
        assert!(glob_matches("**/*.md", "a/b/c/readme.md"));
        assert!(glob_matches("**.md", "a/b/readme.md"));
    }

    fn sample_hook(id: &str, command: Vec<String>) -> HookConfig {
        HookConfig {
            id: id.to_owned(),
            enabled: true,
            group: Some("personal".to_owned()),
            events: vec![HookEvent::NoteUpdated],
            paths: vec!["projects/**/*.md".to_owned()],
            attachment_kinds: Vec::new(),
            frontmatter: BTreeMap::new(),
            where_clause: None,
            view_as: None,
            view_path: None,
            time_zone: None,
            as_member: None,
            ignore_local: true,
            ignore_agent_edits: true,
            debounce_secs: 0,
            timeout_secs: 5,
            action: HookAction::Command(command),
            include_body: false,
            include_diff: false,
        }
    }

    fn sample_ctx(is_local: bool, agent_session_id: Option<&str>) -> NoteEventContext {
        NoteEventContext {
            event: HookEvent::NoteUpdated,
            group_id: Uuid::nil(),
            group_name: Some("Personal".to_owned()),
            group_slug: Some("personal".to_owned()),
            note_id: None,
            path: "projects/spiti/ideas/hooks.md".to_owned(),
            logical_path: None,
            file_path: PathBuf::from("/tmp/projects/spiti/ideas/hooks.md"),
            note_metadata: Default::default(),
            timestamp_ms: 1_797_360_000_000,
            content_sha256: Some("abc123".to_owned()),
            author_id: Some("person-1".to_owned()),
            author_name: Some("Pablo".to_owned()),
            agent_session_id: agent_session_id.map(str::to_owned),
            is_local_device: is_local,
            edit_origin: EditOrigin::Unknown,
            added_lines: 2,
            removed_lines: 0,
            frontmatter: BTreeMap::from([(
                "workflow".to_owned(),
                Value::String("@tango-agy".into()),
            )]),
            properties: notes_peer::property_schema::resolve_note_properties(
                "---\nworkflow: '@tango-agy'\n---\nSECRET PRIVATE BODY",
                &HashMap::new(),
                HashMap::new(),
                &Default::default(),
                notes_peer::plugins::PluginRegistry::compiled(),
                &HashMap::new(),
            )
            .values,
            unavailable_property_keys: Vec::new(),
            search_roster: Default::default(),
            related_notes: Vec::new(),
            catalog_mappings_at_deletion: None,
            presence: None,
            attachment_kinds: Vec::new(),
            body: Some("---\nworkflow: '@tango-agy'\n---\nSECRET PRIVATE BODY".to_owned()),
            diff: Some("@@ -1,1 +1,1 @@\n-old\n+SECRET PRIVATE DIFF\n".to_owned()),
            archived_at_event: false,
        }
    }

    #[test]
    fn loop_prevention_blocks_local_and_agent_edits_by_default() {
        let hook = sample_hook("mosaico", vec!["/usr/bin/true".into()]);
        assert!(evaluate_hook(&hook, &sample_ctx(false, None)).matched);
        assert!(!evaluate_hook(&hook, &sample_ctx(true, None)).matched);
        assert!(!evaluate_hook(&hook, &sample_ctx(false, Some("sess-1"))).matched);

        let mut allow_all = hook;
        allow_all.ignore_local = false;
        allow_all.ignore_agent_edits = false;
        assert!(evaluate_hook(&allow_all, &sample_ctx(true, Some("sess-1"))).matched);
    }

    #[test]
    fn attachment_kinds_filters_matching_and_non_matching_notes() {
        let mut hook = sample_hook("voice-hook", vec!["/usr/bin/true".into()]);
        hook.attachment_kinds = vec![notes_peer::workspace_path::AttachmentKind::Audio];

        let mut no_attach = sample_ctx(false, None);
        no_attach.attachment_kinds = Vec::new();
        let res = evaluate_hook(&hook, &no_attach);
        assert!(!res.matched);
        assert_eq!(
            res.reason.as_deref(),
            Some("note has no matching attachment kinds")
        );

        let mut image_only = sample_ctx(false, None);
        image_only.attachment_kinds = vec![notes_peer::workspace_path::AttachmentKind::Image];
        let res = evaluate_hook(&hook, &image_only);
        assert!(!res.matched);
        assert_eq!(
            res.reason.as_deref(),
            Some("note has no matching attachment kinds")
        );

        let mut with_audio = sample_ctx(false, None);
        with_audio.attachment_kinds = vec![
            notes_peer::workspace_path::AttachmentKind::Image,
            notes_peer::workspace_path::AttachmentKind::Audio,
        ];
        assert!(evaluate_hook(&hook, &with_audio).matched);
    }

    #[test]
    fn process_ready_note_computes_attachment_kinds_for_live_and_deleted_notes() -> Result<()> {
        let dir = tempdir()?;
        let root = dir.path().join("notes");
        fs::create_dir_all(&root)?;
        let ws = FolderWorkspace::open(&dir.path().join("workspace.sqlite"), &root)?;
        let peer = ws.peer()?;
        let note_path = WorkspacePath::parse("projects/spiti/voice.md")?;
        peer.save_note(
            note_path.as_str().into(),
            "# Voice\n\n![Clip](voice/memo.m4a)\n".into(),
        )?;
        let (uuid, mut known) = ws.with_checkpoint(|store, _| {
            let uuid = store
                .file_catalog()?
                .winning_claim_at(&note_path)
                .unwrap()
                .document;
            Ok((uuid, HashMap::new()))
        })?;
        let endpoint = iroh::SecretKey::from_bytes(&[1; 32]).public();

        let created = ws
            .with_checkpoint(|store, _| {
                let catalog = HookSearchCatalog::load(store)?;
                process_ready_note(
                    &peer,
                    store,
                    &catalog,
                    Uuid::nil(),
                    None,
                    &root,
                    endpoint,
                    uuid,
                    true,
                    false,
                    true,
                    None,
                    &mut known,
                )
            })?
            .expect("created note should emit context");
        assert_eq!(
            created.attachment_kinds,
            vec![notes_peer::workspace_path::AttachmentKind::Audio]
        );

        peer.delete_notes_with_assets(vec![note_path.as_str().into()])?;
        let deleted = ws
            .with_checkpoint(|store, _| {
                let catalog = HookSearchCatalog::load(store)?;
                process_ready_note(
                    &peer,
                    store,
                    &catalog,
                    Uuid::nil(),
                    None,
                    &root,
                    endpoint,
                    uuid,
                    true,
                    false,
                    true,
                    None,
                    &mut known,
                )
            })?
            .expect("deleted note should emit context");
        assert_eq!(deleted.event, HookEvent::NoteDeleted);
        assert_eq!(
            deleted.attachment_kinds,
            vec![notes_peer::workspace_path::AttachmentKind::Audio]
        );
        Ok(())
    }

    #[test]
    fn note_deleted_reuses_attachment_kinds_snapshot_for_linked_asset_deleted_with_note()
    -> Result<()> {
        let dir = tempdir()?;
        let root = dir.path().join("notes");
        fs::create_dir_all(&root)?;
        let ws = FolderWorkspace::open(&dir.path().join("workspace.sqlite"), &root)?;
        let peer = ws.peer()?;
        let note_path = WorkspacePath::parse("projects/spiti/linked.md")?;
        let asset_path =
            notes_peer::workspace_path::AssetPath::parse("projects/spiti/linked/memo.m4a")?;
        let tmp_audio = dir.path().join("memo.m4a");
        fs::write(&tmp_audio, b"fake m4a bytes")?;
        peer.save_note(
            note_path.as_str().into(),
            "# Linked\n\n[Clip](linked/memo.m4a)\n".into(),
        )?;
        ws.with_checkpoint(|store, folder| {
            notes_peer::workspace_ops::import_asset_from_file(
                store,
                Some(folder),
                &tmp_audio,
                &asset_path,
            )?;
            Ok(())
        })?;
        let (uuid, mut known) = ws.with_checkpoint(|store, _| {
            let uuid = store
                .file_catalog()?
                .winning_claim_at(&note_path)
                .unwrap()
                .document;
            let known = snapshot_known_notes(&peer, store, true)?;
            Ok((uuid, known))
        })?;
        assert_eq!(
            known.get(&uuid).and_then(|s| s.attachment_kinds.as_deref()),
            Some([notes_peer::workspace_path::AttachmentKind::Audio].as_slice())
        );

        peer.delete_notes_with_assets(vec![note_path.as_str().into()])?;
        let endpoint = iroh::SecretKey::from_bytes(&[2; 32]).public();
        let deleted = ws
            .with_checkpoint(|store, _| {
                let catalog = HookSearchCatalog::load(store)?;
                process_ready_note(
                    &peer,
                    store,
                    &catalog,
                    Uuid::nil(),
                    None,
                    &root,
                    endpoint,
                    uuid,
                    true,
                    false,
                    true,
                    None,
                    &mut known,
                )
            })?
            .expect("deleted note should emit context");
        assert_eq!(deleted.event, HookEvent::NoteDeleted);
        assert_eq!(
            deleted.attachment_kinds,
            vec![notes_peer::workspace_path::AttachmentKind::Audio]
        );
        Ok(())
    }

    #[tokio::test]
    async fn watcher_fires_attachment_kinds_hook_when_linked_asset_arrives_in_assets_room()
    -> Result<()> {
        let dir = tempdir()?;
        let md_dir = dir.path().join("notes");
        fs::create_dir_all(&md_dir)?;
        let ws = Arc::new(FolderWorkspace::open(
            &dir.path().join("workspace.sqlite"),
            &md_dir,
        )?);
        let peer = Arc::new(ws.peer()?);
        let note_path = WorkspacePath::parse("projects/spiti/late.md")?;
        peer.save_note(
            note_path.as_str().into(),
            "# Late\n\n[Clip](late/memo.m4a)\n".into(),
        )?;

        let fires_file = dir.path().join("fires.jsonl");
        let hook_script = dir.path().join("on_hook.sh");
        write_executable(
            &hook_script,
            &format!(
                "#!/bin/sh\ncat >> '{}'\nprintf '\\n' >> '{}'\n",
                fires_file.display(),
                fires_file.display()
            ),
        )?;

        let mut hook = sample_hook("late-audio", vec![hook_script.to_string_lossy().into()]);
        hook.paths.clear();
        hook.frontmatter.clear();
        hook.events = vec![HookEvent::NoteUpdated];
        hook.attachment_kinds = vec![notes_peer::workspace_path::AttachmentKind::Audio];
        hook.ignore_local = false;
        hook.debounce_secs = 0;

        let log_file = dir.path().join("hooks.log.jsonl");
        let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_file)));
        let (stop_tx, stop_rx) = watch::channel(false);
        let (_active_tx, active_rx) = watch::channel(Arc::new(ActiveHookSnapshot {
            revision: String::new(),
            hooks_enabled: true,
            hooks: vec![hook],
            sources: HashMap::new(),
        }));
        let handle = spawn_group_hook_watcher_with_engine(
            Uuid::nil(),
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            active_rx,
            log_file,
            error_store,
            Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
            new_ui_command_bridge_slot(),
            stop_rx,
            None,
        );

        tokio::task::yield_now().await;
        assert!(
            !fires_file.exists(),
            "hook must not fire before linked asset arrives"
        );

        let tmp_audio = dir.path().join("memo.m4a");
        fs::write(&tmp_audio, b"late fake m4a")?;
        let asset_path =
            notes_peer::workspace_path::AssetPath::parse("projects/spiti/late/memo.m4a")?;
        ws.with_checkpoint(|store, folder| {
            notes_peer::workspace_ops::import_asset_from_file(
                store,
                Some(folder),
                &tmp_audio,
                &asset_path,
            )?;
            Ok(())
        })?;

        let raw = wait_for_test_lines(&fires_file, 1).await?;
        let _ = stop_tx.send(true);
        let _ = handle.await;

        let payload: Value = serde_json::from_str(raw.trim())?;
        assert_eq!(payload["hook_id"], "late-audio");
        assert_eq!(payload["event"], "note.updated");
        assert_eq!(payload["path"], "/projects/spiti/late");
        assert_eq!(payload["added_lines"], 0);
        assert_eq!(payload["removed_lines"], 0);
        assert!(payload.get("diff").is_none());
        Ok(())
    }

    #[tokio::test]
    async fn execute_hook_delivers_json_stdin_env_and_omits_body_from_log() -> Result<()> {
        let dir = tempdir()?;
        let out_file = dir.path().join("captured.json");
        let env_file = dir.path().join("captured.env");
        let log_file = dir.path().join("hooks.log.jsonl");
        let script = dir.path().join("capture.sh");
        fs::write(
            &script,
            format!(
                "#!/bin/sh\ncat > '{}'\nprintf '%s|%s' \"$SPITI_HOOK_ID\" \"$SPITI_FM_WORKFLOW\" > '{}'\n",
                out_file.display(),
                env_file.display(),
            ),
        )?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&script, fs::Permissions::from_mode(0o755))?;
        }

        let hook = sample_hook("mosaico-reply", vec![script.to_string_lossy().into_owned()]);
        let ctx = sample_ctx(false, None);
        let payload = HookPayload::from_context(&hook, &ctx);
        assert!(payload.body.is_none());

        let result = execute_hook(hook, payload, Some(log_file.clone()), None, None).await;
        assert_eq!(result.entry.status, "ok");
        assert_eq!(result.entry.exit_code, Some(0));

        let captured: Value = serde_json::from_str(&fs::read_to_string(&out_file)?)?;
        assert_eq!(captured["hook_id"], "mosaico-reply");
        assert_eq!(captured["path"], "/projects/spiti/ideas/hooks");
        assert_eq!(captured["frontmatter"]["workflow"], "@tango-agy");
        assert!(captured.get("body").is_none());

        assert_eq!(fs::read_to_string(&env_file)?, "mosaico-reply|@tango-agy");

        let log_raw = fs::read_to_string(&log_file)?;
        assert!(!log_raw.contains("SECRET PRIVATE BODY"));
        assert!(!log_raw.contains("SECRET PRIVATE DIFF"));
        let entries = read_hook_log(&log_file, 10)?;
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].hook_id, "mosaico-reply");
        assert_eq!(entries[0].status, "ok");
        Ok(())
    }

    #[tokio::test]
    async fn execute_hook_kills_child_on_timeout() -> Result<()> {
        let dir = tempdir()?;
        let log_file = dir.path().join("hooks.log.jsonl");
        let mut hook = sample_hook("slow-hook", vec!["/bin/sleep".into(), "10".into()]);
        hook.timeout_secs = 1;
        let payload = HookPayload::from_context(&hook, &sample_ctx(false, None));

        let started = Instant::now();
        let result = execute_hook(hook, payload, Some(log_file.clone()), None, None).await;
        assert_eq!(result.entry.status, "timeout");
        assert!(started.elapsed() < Duration::from_secs(4));
        let entries = read_hook_log(&log_file, 5)?;
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].status, "timeout");
        Ok(())
    }

    #[tokio::test]
    async fn watcher_coalesces_burst_skips_startup_and_fires_once() -> Result<()> {
        let dir = tempdir()?;
        let db_path = dir.path().join("workspace.sqlite");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;

        let ws = Arc::new(FolderWorkspace::open(&db_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);
        peer.create_group("Personal".into(), "Daemon".into(), false)?;
        let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;

        // Seed an existing note BEFORE starting the watcher (must NOT trigger on startup).
        let seed_uuid = Uuid::new_v4();
        let note_uuid = Uuid::new_v4();
        ws.with_checkpoint(|store, _| {
            let cat_cp = store.load(CATALOG_ROOM)?;
            let cat = Catalog::load(&cat_cp.document)?;
            cat.insert(
                &cat_cp.document,
                seed_uuid,
                &WorkspacePath::parse("projects/spiti/seed.md")?,
            )?;
            cat.insert(
                &cat_cp.document,
                note_uuid,
                &WorkspacePath::parse("projects/spiti/hooks.md")?,
            )?;
            store.save(CATALOG_ROOM, &cat_cp)?;

            let seed_doc = LoroDoc::new();
            seed_doc.set_peer_id(42)?;
            seed_doc
                .get_text("content")
                .insert(0, "---\nworkflow: \"@tango-agy\"\n---\nseed\n")?;
            seed_doc.commit();
            store.save(
                &format!("note/{seed_uuid}"),
                &RoomCheckpoint {
                    document: seed_doc,
                    confirmed_coverage: None,
                },
            )?;

            let note_doc = LoroDoc::new();
            note_doc.set_peer_id(42)?;
            note_doc
                .get_text("content")
                .insert(0, "---\nworkflow: \"@tango-agy\"\n---\ninitial\n")?;
            note_doc.commit();
            store.save(
                &format!("note/{note_uuid}"),
                &RoomCheckpoint {
                    document: note_doc,
                    confirmed_coverage: None,
                },
            )?;
            Ok(())
        })?;

        let count_file = dir.path().join("fires.txt");
        let script = dir.path().join("on_hook.sh");
        fs::write(
            &script,
            format!("#!/bin/sh\necho fired >> '{}'\n", count_file.display()),
        )?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&script, fs::Permissions::from_mode(0o755))?;
        }

        let mut hook = sample_hook("burst-hook", vec![script.to_string_lossy().into_owned()]);
        hook.debounce_secs = 1;
        let log_file = dir.path().join("hooks.log.jsonl");
        let (stop_tx, stop_rx) = watch::channel(false);
        let handle = spawn_group_hook_watcher(
            group_id,
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            vec![hook],
            log_file.clone(),
            Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
            stop_rx,
        );

        // Give the watcher a brief moment to complete its startup snapshot.
        tokio::time::sleep(Duration::from_millis(150)).await;
        assert!(!count_file.exists(), "startup snapshot must not fire hooks");

        // Simulate 3 rapid remote edits via `save_from_peer`.
        let remote_peer = iroh::SecretKey::generate().public();
        for step in 1..=3 {
            ws.with_checkpoint(|store, _| {
                let cp = store.load(&format!("note/{note_uuid}"))?;
                cp.document.set_peer_id(999)?;
                let len = cp.document.get_text("content").len_unicode();
                cp.document
                    .get_text("content")
                    .insert(len, &format!("reply {step}\n"))?;
                cp.document.commit();
                store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
                Ok(())
            })?;
            tokio::time::sleep(Duration::from_millis(100)).await;
        }

        wait_for_test_lines(&log_file, 1).await?;
        let _ = stop_tx.send(true);
        let _ = handle.await;

        let fires = fs::read_to_string(&count_file)?;
        assert_eq!(
            fires.lines().count(),
            1,
            "rapid edits within debounce window must coalesce into 1 hook fire"
        );
        Ok(())
    }

    #[tokio::test]
    async fn execute_hook_handles_large_payload_without_stdin_deadlock() -> Result<()> {
        let dir = tempdir()?;
        let log_file = dir.path().join("hooks.log.jsonl");
        let mut hook = sample_hook("no-stdin-read", vec!["/bin/sleep".into(), "10".into()]);
        hook.timeout_secs = 1;
        hook.include_body = true;

        let mut ctx = sample_ctx(false, None);
        ctx.body = Some("x".repeat(512 * 1024));
        let payload = HookPayload::from_context(&hook, &ctx);

        let started = Instant::now();
        let result = execute_hook(hook, payload, Some(log_file), None, None).await;
        assert_eq!(result.entry.status, "timeout");
        assert!(
            started.elapsed() < Duration::from_secs(4),
            "timeout loop must not block on stdin write"
        );
        Ok(())
    }

    #[tokio::test]
    async fn execute_hook_drains_verbose_stderr_without_sigpipe() -> Result<()> {
        let dir = tempdir()?;
        let script = dir.path().join("verbose_stderr.sh");
        // Write > 64 KiB to stderr (exceeding the 8 KiB capture cap) and exit 0.
        fs::write(
            &script,
            "#!/bin/sh\nawk 'BEGIN { for (i = 0; i < 2000; i++) print \"stderr-line-0123456789012345678901234567890123456789\" }' >&2\nexit 0\n",
        )?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&script, fs::Permissions::from_mode(0o755))?;
        }

        let hook = sample_hook(
            "verbose-stderr",
            vec![script.to_string_lossy().into_owned()],
        );
        let payload = HookPayload::from_context(&hook, &sample_ctx(false, None));
        let result = execute_hook(hook, payload, None, None, None).await;
        assert_eq!(result.entry.status, "ok");
        assert_eq!(result.entry.exit_code, Some(0));
        Ok(())
    }

    #[tokio::test]
    async fn execute_hook_timeout_does_not_hang_on_grandchild_holding_stderr() -> Result<()> {
        let dir = tempdir()?;
        let script = dir.path().join("grandchild.sh");
        fs::write(&script, "#!/bin/sh\nsleep 10 &\nsleep 10\n")?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&script, fs::Permissions::from_mode(0o755))?;
        }

        let mut hook = sample_hook(
            "grandchild-hook",
            vec![script.to_string_lossy().into_owned()],
        );
        hook.timeout_secs = 1;
        let payload = HookPayload::from_context(&hook, &sample_ctx(false, None));

        let started = Instant::now();
        let result = execute_hook(hook, payload, None, None, None).await;
        assert_eq!(result.entry.status, "timeout");
        assert!(
            started.elapsed() < Duration::from_secs(4),
            "timeout must not block waiting on grandchild stderr EOF"
        );
        Ok(())
    }

    #[tokio::test]
    async fn watcher_suppresses_local_forked_peer_edit_when_ignore_local() -> Result<()> {
        let dir = tempdir()?;
        let db_path = dir.path().join("workspace.sqlite");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;

        let ws = Arc::new(FolderWorkspace::open(&db_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);
        peer.create_group("Personal".into(), "Daemon".into(), false)?;
        let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;

        let note_uuid = Uuid::new_v4();
        ws.with_checkpoint(|store, _| {
            let cat_cp = store.load(CATALOG_ROOM)?;
            let cat = Catalog::load(&cat_cp.document)?;
            cat.insert(
                &cat_cp.document,
                note_uuid,
                &WorkspacePath::parse("projects/spiti/local.md")?,
            )?;
            store.save(CATALOG_ROOM, &cat_cp)?;

            let note_doc = LoroDoc::new();
            note_doc.set_peer_id(42)?;
            note_doc
                .get_text("content")
                .insert(0, "---\nworkflow: \"@tango-agy\"\n---\ninitial\n")?;
            note_doc.commit();
            store.save(
                &format!("note/{note_uuid}"),
                &RoomCheckpoint {
                    document: note_doc,
                    confirmed_coverage: None,
                },
            )?;
            Ok(())
        })?;

        let count_file = dir.path().join("fires.txt");
        let script = dir.path().join("on_hook.sh");
        fs::write(
            &script,
            format!("#!/bin/sh\necho fired >> '{}'\n", count_file.display()),
        )?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&script, fs::Permissions::from_mode(0o755))?;
        }

        let mut hook = sample_hook(
            "ignore-local-hook",
            vec![script.to_string_lossy().into_owned()],
        );
        hook.ignore_local = true;
        hook.debounce_secs = 0;

        let (stop_tx, stop_rx) = watch::channel(false);
        let handle = spawn_group_hook_watcher(
            group_id,
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            vec![hook],
            dir.path().join("hooks.log.jsonl"),
            Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
            stop_rx,
        );

        tokio::time::sleep(Duration::from_millis(150)).await;

        // Simulate a local reconcile commit with a forked peer ID (!= store.author()) saved via local `store.save`.
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(777_777)?;
            let len = cp.document.get_text("content").len_unicode();
            cp.document
                .get_text("content")
                .insert(len, "local edit from forked peer\n")?;
            cp.document.commit();
            store.save(&format!("note/{note_uuid}"), &cp)?;
            Ok(())
        })?;

        tokio::time::sleep(Duration::from_millis(400)).await;
        let _ = stop_tx.send(true);
        let _ = handle.await;

        assert!(
            !count_file.exists(),
            "local edit with forked peer ID must still be suppressed when ignore_local=true"
        );
        Ok(())
    }

    #[tokio::test]
    async fn watcher_honors_per_hook_debounce_secs() -> Result<()> {
        let dir = tempdir()?;
        let db_path = dir.path().join("workspace.sqlite");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;

        let ws = Arc::new(FolderWorkspace::open(&db_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);
        peer.create_group("Personal".into(), "Daemon".into(), false)?;
        let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;

        let note_uuid = Uuid::new_v4();
        ws.with_checkpoint(|store, _| {
            let cat_cp = store.load(CATALOG_ROOM)?;
            let cat = Catalog::load(&cat_cp.document)?;
            cat.insert(
                &cat_cp.document,
                note_uuid,
                &WorkspacePath::parse("projects/spiti/debounce.md")?,
            )?;
            store.save(CATALOG_ROOM, &cat_cp)?;

            let note_doc = LoroDoc::new();
            note_doc.set_peer_id(42)?;
            note_doc
                .get_text("content")
                .insert(0, "---\nworkflow: \"@tango-agy\"\n---\ninitial\n")?;
            note_doc.commit();
            store.save(
                &format!("note/{note_uuid}"),
                &RoomCheckpoint {
                    document: note_doc,
                    confirmed_coverage: None,
                },
            )?;
            Ok(())
        })?;

        let fast_file = dir.path().join("fast.txt");
        let slow_file = dir.path().join("slow.txt");
        let fast_script = dir.path().join("fast.sh");
        let slow_script = dir.path().join("slow.sh");
        fs::write(
            &fast_script,
            format!("#!/bin/sh\necho fast >> '{}'\n", fast_file.display()),
        )?;
        fs::write(
            &slow_script,
            format!("#!/bin/sh\necho slow >> '{}'\n", slow_file.display()),
        )?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&fast_script, fs::Permissions::from_mode(0o755))?;
            fs::set_permissions(&slow_script, fs::Permissions::from_mode(0o755))?;
        }

        let mut fast_hook = sample_hook(
            "fast-hook",
            vec![fast_script.to_string_lossy().into_owned()],
        );
        fast_hook.debounce_secs = 0;

        let mut slow_hook = sample_hook(
            "slow-hook",
            vec![slow_script.to_string_lossy().into_owned()],
        );
        slow_hook.debounce_secs = 2;

        let (stop_tx, stop_rx) = watch::channel(false);
        let handle = spawn_group_hook_watcher(
            group_id,
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            vec![fast_hook, slow_hook],
            dir.path().join("hooks.log.jsonl"),
            Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
            stop_rx,
        );

        tokio::time::sleep(Duration::from_millis(150)).await;

        let remote_peer = iroh::SecretKey::generate().public();
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(999)?;
            let len = cp.document.get_text("content").len_unicode();
            cp.document.get_text("content").insert(len, "edit 1\n")?;
            cp.document.commit();
            store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
            Ok(())
        })?;

        wait_for_test_lines(&fast_file, 1).await?;
        assert!(
            !slow_file.exists(),
            "2s debounce hook must not fire prematurely because of a 0s debounce sibling hook"
        );

        // Wait for slow_hook's 2s debounce to elapse and verify it fires.
        let result = wait_for_test_lines(&slow_file, 1).await?;
        let _ = stop_tx.send(true);
        let _ = handle.await;
        assert_eq!(result.lines().count(), 1);
        Ok(())
    }

    fn write_executable(path: &Path, content: &str) -> Result<()> {
        fs::write(path, content)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(path, fs::Permissions::from_mode(0o755))?;
        }
        Ok(())
    }

    async fn wait_for_test_lines(path: &Path, count: usize) -> Result<String> {
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                match fs::read_to_string(path) {
                    Ok(text) if text.ends_with('\n') && text.lines().count() >= count => {
                        return Ok(text);
                    }
                    Ok(_) => {}
                    Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                    Err(error) => return Err(error.into()),
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .with_context(|| format!("waiting for {count} lines in {}", path.display()))?
    }

    #[tokio::test]
    async fn evaluate_search_query_where_match_and_non_match() -> Result<()> {
        let dir = tempdir()?;
        let captured_path = dir.path().join("engine_input.json");
        let mock_engine = dir.path().join("mock-search-engine.sh");
        write_executable(
            &mock_engine,
            &format!(
                "#!/bin/sh\ncat > '{}'\nprintf '{{\"matchingNotePaths\":[\"PROJECTS/SPITI/IDEAS/HOOKS/README.MD\"]}}'\n",
                captured_path.display()
            ),
        )?;

        let mut hook = sample_hook("where-hook", vec!["/usr/bin/true".into()]);
        hook.where_clause = Some(serde_json::json!({
            "all": [
                ["path", "under", "projects/spiti"],
                ["property:mosaico", "exists"]
            ]
        }));
        hook.view_as = Some("todos".into());
        hook.time_zone = Some("Europe/Athens".into());
        hook.as_member = Some("11111111-2222-3333-4444-555555555555".into());

        let mut ctx = sample_ctx(false, None);
        ctx.path = "projects/spiti/ideas/hooks/README.md".into();
        ctx.logical_path = Some("/projects/spiti/ideas/hooks/README".into());
        let scope = || HookSearchScope {
            catalog_mappings: {
                let paths = [
                    WorkspacePath::parse(&ctx.path).unwrap(),
                    WorkspacePath::parse("projects/spiti/ideas/hooks.md").unwrap(),
                ];
                let resolver = notes_peer::logical_path::PathResolver::new(&paths);
                paths
                    .iter()
                    .map(|path| notes_peer::LogicalPathMapping::from_path(&resolver, path))
                    .collect()
            },
            view_path: None,
            view_definitions: Vec::new(),
            target_archived: false,
        };
        let matched = evaluate_search_query_with_engine(
            &mock_engine,
            &hook,
            &ctx,
            &SearchRoster::default(),
            scope(),
        )
        .await?;
        assert!(matched, "case-insensitive matchingNotePaths must match");

        let sent: Value = serde_json::from_str(&fs::read_to_string(&captured_path)?)?;
        assert_eq!(sent["group_id"], ctx.group_id.to_string());
        assert_eq!(sent["memberId"], "11111111-2222-3333-4444-555555555555");
        assert_eq!(sent["view"]["viewAs"], "todos");
        assert_eq!(sent["view"]["where"]["all"][0][0], "path");
        assert!(sent["viewPath"].is_null());
        assert!(sent["extraText"].is_null());
        assert_eq!(sent["timeZone"], "Europe/Athens");
        assert_eq!(sent["notes"].as_array().unwrap().len(), 1);
        assert_eq!(sent["notes"][0]["path"], ctx.path);
        assert_eq!(
            sent["catalogMappings"][1]["storagePath"],
            "projects/spiti/ideas/hooks.md"
        );

        // Non-match case.
        let mock_no_match = dir.path().join("mock-no-match.sh");
        write_executable(
            &mock_no_match,
            "#!/bin/sh\ncat >/dev/null\nprintf '{\"matchingNotePaths\":[]}'\n",
        )?;
        let not_matched = evaluate_search_query_with_engine(
            &mock_no_match,
            &hook,
            &ctx,
            &SearchRoster::default(),
            scope(),
        )
        .await?;
        assert!(!not_matched);
        Ok(())
    }

    #[tokio::test]
    async fn evaluate_search_query_keeps_view_definition_out_of_notes() -> Result<()> {
        let dir = tempdir()?;
        let captured_path = dir.path().join("view_input.json");
        let mock_engine = dir.path().join("mock-view-engine.sh");
        write_executable(
            &mock_engine,
            &format!(
                "#!/bin/sh\ncat > '{}'\nprintf '{{\"matchingNotePaths\":[\"projects/spiti/ideas/hooks.md\"]}}'\n",
                captured_path.display()
            ),
        )?;

        let mut hook = sample_hook("view-path-hook", vec!["/usr/bin/true".into()]);
        hook.view_path = Some(" /views/work-board ".into());

        let view_note = ViewDefinition {
            path: "views/work-board.md".into(),
            requested_path: "/views/work-board".into(),
            directory: "/views".into(),
            text: "```spiti-view\n{}\n```\n".into(),
        };
        let ctx = sample_ctx(false, None);
        let scope = HookSearchScope {
            catalog_mappings: vec![],
            view_path: Some(view_note.path.clone()),
            view_definitions: vec![view_note],
            target_archived: false,
        };
        let matched = evaluate_search_query_with_engine(
            &mock_engine,
            &hook,
            &ctx,
            &SearchRoster::default(),
            scope,
        )
        .await?;
        assert!(matched);

        let sent: Value = serde_json::from_str(&fs::read_to_string(&captured_path)?)?;
        assert!(sent["view"].is_null());
        assert_eq!(sent["viewPath"], "views/work-board.md");
        let notes = sent["notes"].as_array().unwrap();
        assert_eq!(notes.len(), 1);
        assert_eq!(notes[0]["path"], "projects/spiti/ideas/hooks.md");
        assert_eq!(sent["viewDefinitions"][0]["path"], "views/work-board.md");
        Ok(())
    }

    #[test]
    fn load_view_notes_normalizes_missing_md_and_loads_extends_base() -> Result<()> {
        let dir = tempdir()?;
        let db_path = dir.path().join("workspace.sqlite");
        let mut store = CheckpointStore::open(&db_path)?;

        let base_uuid = Uuid::new_v4();
        let child_uuid = Uuid::new_v4();
        let cat_doc = LoroDoc::new();
        let cat = Catalog::load(&cat_doc)?;
        cat.insert(&cat_doc, base_uuid, &WorkspacePath::parse("views/base.md")?)?;
        cat.insert(
            &cat_doc,
            child_uuid,
            &WorkspacePath::parse("views/child.md")?,
        )?;
        cat_doc.commit();
        store.save(
            CATALOG_ROOM,
            &RoomCheckpoint {
                document: cat_doc,
                confirmed_coverage: None,
            },
        )?;

        let base_doc = LoroDoc::new();
        base_doc
            .get_text("content")
            .insert(0, "---\ntype: view\n---\n```spiti-view\n{}\n```\n")?;
        base_doc.commit();
        store.save(
            &format!("note/{base_uuid}"),
            &RoomCheckpoint {
                document: base_doc,
                confirmed_coverage: None,
            },
        )?;

        let child_doc = LoroDoc::new();
        child_doc.get_text("content").insert(
            0,
            "---\ntype: view\n---\n\n# Child\n\n```spiti-view\n{\"extends\": \"/views/base\", \"viewAs\": \"notes\"}\n```\n",
        )?;
        child_doc.commit();
        store.save(
            &format!("note/{child_uuid}"),
            &RoomCheckpoint {
                document: child_doc,
                confirmed_coverage: None,
            },
        )?;

        let index_version = notes_peer::search_index::SEARCH_INDEX_VERSION_KEY;
        assert_eq!(store.setting(index_version)?, None);
        let mut cache = None;
        let scope = HookSearchCatalog::cached(&mut cache, &mut store)?.scope(
            &mut store,
            Some(" /views/child/ "),
            "projects/spiti/a.md",
            None,
        )?;
        assert_eq!(scope.view_path.as_deref(), Some("views/child.md"));
        assert_eq!(scope.catalog_mappings.len(), 2);
        assert_eq!(scope.view_definitions.len(), 2);
        assert_eq!(scope.view_definitions[0].path, "views/child.md");
        assert_eq!(scope.view_definitions[1].path, "views/base.md");

        let self_scope = HookSearchCatalog::load(&mut store)?.scope(
            &mut store,
            Some("views/child.MD"),
            "views/child.md",
            None,
        )?;
        assert_eq!(self_scope.view_path.as_deref(), Some("views/child.md"));
        assert_eq!(self_scope.view_definitions.len(), 2);
        assert_eq!(self_scope.view_definitions[0].path, "views/child.md");
        let repeated = HookSearchCatalog::cached(&mut cache, &mut store)?.scope(
            &mut store,
            Some("/views/child"),
            "projects/spiti/a.md",
            None,
        )?;
        assert_eq!(scope.catalog_mappings, repeated.catalog_mappings);

        let replacement = Uuid::new_v4();
        let checkpoint = store.load(CATALOG_ROOM)?;
        let catalog = Catalog::load(&checkpoint.document)?;
        catalog.delete(&checkpoint.document, child_uuid)?;
        catalog.insert(
            &checkpoint.document,
            replacement,
            &WorkspacePath::parse("views/child.md")?,
        )?;
        store.save(CATALOG_ROOM, &checkpoint)?;
        let document = LoroDoc::new();
        let replacement_body = "---\ntype: view\n---\n# Replacement\n\n```spiti-view\n{}\n```\n";
        document.get_text("content").insert(0, replacement_body)?;
        document.commit();
        store.save(
            &format!("note/{replacement}"),
            &RoomCheckpoint {
                document,
                confirmed_coverage: None,
            },
        )?;
        let refreshed = HookSearchCatalog::cached(&mut cache, &mut store)?.scope(
            &mut store,
            Some("/views/child"),
            "projects/spiti/a.md",
            None,
        )?;
        assert_eq!(refreshed.view_definitions.len(), 1);
        assert_eq!(refreshed.view_definitions[0].text, replacement_body);
        assert!(store.setting(index_version)?.is_some());
        Ok(())
    }

    #[tokio::test]
    async fn watcher_where_query_fires_skips_and_logs_search_error_without_body() -> Result<()> {
        let dir = tempdir()?;
        let db_path = dir.path().join("workspace.sqlite");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;

        let ws = Arc::new(FolderWorkspace::open(&db_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);
        peer.create_group("Personal".into(), "Daemon".into(), false)?;
        let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;

        let note_uuid = Uuid::new_v4();
        ws.with_checkpoint(|store, _| {
            let cat_cp = store.load(CATALOG_ROOM)?;
            let cat = Catalog::load(&cat_cp.document)?;
            cat.insert(
                &cat_cp.document,
                note_uuid,
                &WorkspacePath::parse("projects/spiti/query.md")?,
            )?;
            store.save(CATALOG_ROOM, &cat_cp)?;

            let note_doc = LoroDoc::new();
            note_doc.set_peer_id(42)?;
            note_doc
                .get_text("content")
                .insert(0, "---\nworkflow: \"@tango-agy\"\n---\ninitial\n")?;
            note_doc.commit();
            store.save(
                &format!("note/{note_uuid}"),
                &RoomCheckpoint {
                    document: note_doc,
                    confirmed_coverage: None,
                },
            )?;
            Ok(())
        })?;

        let mock_engine = dir.path().join("mock-engine.sh");
        let nonmatch_file = dir.path().join("nonmatch.txt");
        write_executable(
            &mock_engine,
            &format!(
                r#"#!/bin/sh
input="$(cat)"
case "$input" in
    *FORCE_FAIL*) echo 'engine boom' >&2; exit 1 ;;
    *NOTE_TRIGGER_TOKEN*) printf '%s' '{{"matchingNotePaths":["projects/spiti/query.md"]}}' ;;
    *) printf '%s' '{{"matchingNotePaths":[]}}'; echo evaluated >> '{}' ;;
esac
"#,
                nonmatch_file.display()
            ),
        )?;

        let fires_file = dir.path().join("fires.txt");
        let hook_script = dir.path().join("on_hook.sh");
        write_executable(
            &hook_script,
            &format!("#!/bin/sh\necho fired >> '{}'\n", fires_file.display()),
        )?;

        let mut hook = sample_hook("where-watcher", vec![hook_script.to_string_lossy().into()]);
        hook.paths.clear();
        hook.frontmatter.clear();
        hook.debounce_secs = 0;
        hook.where_clause = Some(serde_json::json!(["property:mosaico", "exists"]));

        let log_file = dir.path().join("hooks.log.jsonl");
        let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_file)));
        let (stop_tx, stop_rx) = watch::channel(false);
        let (_active_tx, active_rx) = watch::channel(Arc::new(ActiveHookSnapshot {
            revision: String::new(),
            hooks_enabled: true,
            hooks: vec![hook],
            sources: HashMap::new(),
        }));
        let handle = spawn_group_hook_watcher_with_engine(
            group_id,
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            active_rx,
            log_file.clone(),
            error_store,
            Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
            new_ui_command_bridge_slot(),
            stop_rx,
            Some(mock_engine),
        );

        // The watcher establishes its change cursor before its first await.
        tokio::task::yield_now().await;
        let remote_peer = iroh::SecretKey::generate().public();

        // 1. Non-matching edit: must NOT fire.
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(999)?;
            let len = cp.document.get_text("content").len_unicode();
            cp.document
                .get_text("content")
                .insert(len, "boring edit\n")?;
            cp.document.commit();
            store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
            Ok(())
        })?;
        wait_for_test_lines(&nonmatch_file, 1).await?;
        assert!(!fires_file.exists(), "non-matching where must not fire");

        // 2. Failing engine: must log `search_error` without note body and must NOT fire.
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(999)?;
            let len = cp.document.get_text("content").len_unicode();
            cp.document
                .get_text("content")
                .insert(len, "FORCE_FAIL SECRET_BODY_TEXT\n")?;
            cp.document.commit();
            store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
            Ok(())
        })?;
        let log_raw = wait_for_test_lines(&log_file, 1).await?;
        assert!(!fires_file.exists(), "engine error must not fire hook");
        assert!(!log_raw.contains("SECRET_BODY_TEXT"));
        let entries = read_hook_log(&log_file, 10)?;
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].status, "search_error");

        // 3. Matching edit (remove FORCE_FAIL, add NOTE_TRIGGER_TOKEN): must fire once.
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(999)?;
            let text = cp.document.get_text("content");
            let len = text.len_unicode();
            text.delete(0, len)?;
            text.insert(
                0,
                "---\nworkflow: \"@tango-agy\"\n---\nNOTE_TRIGGER_TOKEN\n",
            )?;
            cp.document.commit();
            store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
            Ok(())
        })?;
        wait_for_test_lines(&log_file, 2).await?;

        let _ = stop_tx.send(true);
        let _ = handle.await;

        let entries = read_hook_log(&log_file, 10)?;
        assert_eq!(entries.len(), 2);
        assert_eq!(entries[1].status, "ok");
        let fires = fs::read_to_string(&fires_file)?;
        assert_eq!(fires.lines().count(), 1, "matching where must fire once");
        Ok(())
    }

    #[test]
    fn unified_line_diff_handles_edits_additions_removals_unchanged_and_large_fallback() {
        // Unchanged -> None
        assert_eq!(unified_line_diff("a\nb\n", "a\nb\n"), None);

        // Addition at end with 2 lines of context
        let added = unified_line_diff("l1\nl2\nl3\nl4\n", "l1\nl2\nl3\nl4\nl5\n").unwrap();
        assert!(added.contains("@@ -3,2 +3,3 @@"));
        assert!(added.contains(" l3\n l4\n+l5\n"));

        // Removal
        let removed = unified_line_diff("a\nb\nc\n", "a\nc\n").unwrap();
        assert!(removed.contains("@@ -1,3 +1,2 @@"));
        assert!(removed.contains(" a\n-b\n c\n"));

        // Edit in the middle
        let edited =
            unified_line_diff("1\n2\n3\nold\n5\n6\n7\n", "1\n2\n3\nnew\n5\n6\n7\n").unwrap();
        assert!(edited.contains("@@ -2,5 +2,5 @@"));
        assert!(edited.contains(" 2\n 3\n-old\n+new\n 5\n 6\n"));

        // Pathological large middle region (> 250_000 cells) falls back cleanly without OOM.
        let big_before: String = (0..600).map(|i| format!("before-{i}\n")).collect();
        let big_after: String = (0..600).map(|i| format!("after-{i}\n")).collect();
        let big_diff = unified_line_diff(&big_before, &big_after).unwrap();
        assert!(big_diff.contains("@@ -1,600 +1,600 @@"));
        assert!(big_diff.contains("-before-0\n"));
        assert!(big_diff.contains("+after-599\n"));
    }

    #[test]
    fn hook_payload_respects_include_diff_flag() {
        let mut hook = sample_hook("diff-flag", vec!["/usr/bin/true".into()]);
        let ctx = sample_ctx(false, None);

        hook.include_diff = false;
        let payload_off = HookPayload::from_context(&hook, &ctx);
        assert!(payload_off.diff.is_none());
        let json_off = serde_json::to_value(&payload_off).unwrap();
        assert!(json_off.get("diff").is_none());

        hook.include_diff = true;
        let payload_on = HookPayload::from_context(&hook, &ctx);
        assert_eq!(payload_on.diff, ctx.diff);
        let json_on = serde_json::to_value(&payload_on).unwrap();
        assert_eq!(
            json_on["diff"].as_str(),
            Some("@@ -1,1 +1,1 @@\n-old\n+SECRET PRIVATE DIFF\n")
        );
    }

    #[tokio::test]
    async fn watcher_include_diff_delivers_changed_lines_and_keeps_log_private() -> Result<()> {
        let dir = tempdir()?;
        let db_path = dir.path().join("workspace.sqlite");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;

        let ws = Arc::new(FolderWorkspace::open(&db_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);
        peer.create_group("Personal".into(), "Daemon".into(), false)?;
        let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;

        let note_uuid = Uuid::new_v4();
        ws.with_checkpoint(|store, _| {
            let cat_cp = store.load(CATALOG_ROOM)?;
            let cat = Catalog::load(&cat_cp.document)?;
            cat.insert(
                &cat_cp.document,
                note_uuid,
                &WorkspacePath::parse("projects/spiti/diff-test.md")?,
            )?;
            store.save(CATALOG_ROOM, &cat_cp)?;

            let note_doc = LoroDoc::new();
            note_doc.set_peer_id(42)?;
            note_doc.get_text("content").insert(
                0,
                "---\nworkflow: \"@tango-agy\"\n---\n# Plan\n\nline one\nold line\n",
            )?;
            note_doc.commit();
            store.save(
                &format!("note/{note_uuid}"),
                &RoomCheckpoint {
                    document: note_doc,
                    confirmed_coverage: None,
                },
            )?;
            Ok(())
        })?;

        let captured_json = dir.path().join("captured_diff.json");
        let hook_script = dir.path().join("capture_diff.sh");
        write_executable(
            &hook_script,
            &format!("#!/bin/sh\ncat > '{}'\n", captured_json.display()),
        )?;

        let mut hook = sample_hook("diff-watcher", vec![hook_script.to_string_lossy().into()]);
        hook.debounce_secs = 0;
        hook.include_diff = true;
        hook.include_body = false;

        let log_file = dir.path().join("hooks.log.jsonl");
        let (stop_tx, stop_rx) = watch::channel(false);
        let handle = spawn_group_hook_watcher(
            group_id,
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            vec![hook],
            log_file.clone(),
            Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
            stop_rx,
        );

        tokio::time::sleep(Duration::from_millis(150)).await;

        let remote_peer = iroh::SecretKey::generate().public();
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(999)?;
            let text = cp.document.get_text("content");
            let len = text.len_unicode();
            text.delete(0, len)?;
            text.insert(
                0,
                "---\nworkflow: \"@tango-agy\"\n---\n# Plan\n\nline one\nPABLO_REPLY_SECRET\n",
            )?;
            cp.document.commit();
            store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
            Ok(())
        })?;

        let log_raw = wait_for_test_lines(&log_file, 1).await?;
        let _ = stop_tx.send(true);
        let _ = handle.await;

        let payload: Value = serde_json::from_str(&fs::read_to_string(&captured_json)?)?;
        assert!(payload.get("body").is_none());
        let diff = payload["diff"].as_str().expect("diff should be present");
        assert!(diff.contains("-old line\n"));
        assert!(diff.contains("+PABLO_REPLY_SECRET\n"));

        assert!(!log_raw.contains("PABLO_REPLY_SECRET"));
        Ok(())
    }

    #[tokio::test]
    async fn watcher_note_saved_fires_immediately_with_cumulative_diff_and_skips_startup()
    -> Result<()> {
        let dir = tempdir()?;
        let db_path = dir.path().join("workspace.sqlite");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;

        let ws = Arc::new(FolderWorkspace::open(&db_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);
        peer.create_group("Personal".into(), "Daemon".into(), false)?;
        let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;

        // Pre-existing note with a historical last_saved_ms so startup must NOT replay it.
        let note_uuid = Uuid::new_v4();
        ws.with_checkpoint(|store, _| {
            let cat_cp = store.load(CATALOG_ROOM)?;
            let cat = Catalog::load(&cat_cp.document)?;
            cat.insert(
                &cat_cp.document,
                note_uuid,
                &WorkspacePath::parse("projects/spiti/saved-test.md")?,
            )?;
            store.save(CATALOG_ROOM, &cat_cp)?;

            let note_doc = LoroDoc::new();
            note_doc.set_peer_id(42)?;
            note_doc.get_text("content").insert(
                0,
                "---\nworkflow: \"@tango-agy\"\n---\n# Draft\n\nbase line\n",
            )?;
            note_doc
                .get_map("note")
                .insert("last_saved_ms", 1_700_000_000_000i64)?;
            note_doc.commit();
            store.save(
                &format!("note/{note_uuid}"),
                &RoomCheckpoint {
                    document: note_doc,
                    confirmed_coverage: None,
                },
            )?;
            Ok(())
        })?;

        let payloads_file = dir.path().join("saved_payloads.jsonl");
        let hook_script = dir.path().join("capture_saved.sh");
        write_executable(
            &hook_script,
            &format!(
                "#!/bin/sh\ntr -d '\\n' >> '{p}'\nprintf '\\n' >> '{p}'\n",
                p = payloads_file.display()
            ),
        )?;

        // Hook listens to both note.updated and note.saved with 180s debounce.
        let mut hook = sample_hook("saved-watcher", vec![hook_script.to_string_lossy().into()]);
        hook.events = vec![HookEvent::NoteUpdated, HookEvent::NoteSaved];
        hook.debounce_secs = 180;
        hook.include_diff = true;
        hook.include_body = false;

        let log_file = dir.path().join("hooks.log.jsonl");
        let (stop_tx, stop_rx) = watch::channel(false);
        let handle = spawn_group_hook_watcher(
            group_id,
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            vec![hook],
            log_file.clone(),
            Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
            stop_rx,
        );

        // Startup must not fire for historical last_saved_ms.
        tokio::time::sleep(Duration::from_millis(200)).await;
        assert!(
            !payloads_file.exists(),
            "startup must not replay historical last_saved_ms"
        );

        let remote_peer = iroh::SecretKey::generate().public();

        // Two separate remote edits without explicit save -> debounced for 180s, must not fire yet.
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(999)?;
            let text = cp.document.get_text("content");
            let len = text.len_unicode();
            text.insert(len, "first edit line\n")?;
            cp.document.commit();
            store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
            Ok(())
        })?;
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(999)?;
            let text = cp.document.get_text("content");
            let len = text.len_unicode();
            text.insert(len, "second edit line\n")?;
            cp.document.commit();
            store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
            Ok(())
        })?;

        tokio::time::sleep(Duration::from_millis(200)).await;
        assert!(
            !payloads_file.exists(),
            "edits without explicit save must stay debounced for 180s"
        );

        // Explicit save commit advances last_saved_ms -> must fire note.saved immediately once with cumulative diff.
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(999)?;
            cp.document
                .get_map("note")
                .insert("last_saved_ms", 1_700_000_001_000i64)?;
            cp.document
                .set_next_commit_message(notes_peer::USER_SAVE_COMMIT_MESSAGE);
            cp.document.commit();
            store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
            Ok(())
        })?;

        let raw = wait_for_test_lines(&payloads_file, 1).await?;
        let lines: Vec<&str> = raw.lines().filter(|l| !l.trim().is_empty()).collect();
        assert_eq!(
            lines.len(),
            1,
            "explicit save must fire note.saved once without duplicate note.updated"
        );
        let payload: Value = serde_json::from_str(lines[0])?;
        assert_eq!(payload["event"].as_str(), Some("note.saved"));
        let diff = payload["diff"].as_str().expect("cumulative diff expected");
        assert!(diff.contains("+first edit line\n"));
        assert!(diff.contains("+second edit line\n"));

        // Explicit Cmd+S with unchanged content still fires note.saved when last_saved_ms advances.
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(999)?;
            cp.document
                .get_map("note")
                .insert("last_saved_ms", 1_700_000_002_000i64)?;
            cp.document
                .set_next_commit_message(notes_peer::USER_SAVE_COMMIT_MESSAGE);
            cp.document.commit();
            store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, true)?;
            Ok(())
        })?;

        let raw_after = wait_for_test_lines(&payloads_file, 2).await?;
        let _ = stop_tx.send(true);
        let _ = handle.await;
        let lines_after: Vec<&str> = raw_after.lines().filter(|l| !l.trim().is_empty()).collect();
        assert_eq!(
            lines_after.len(),
            2,
            "explicit save with unchanged text must still fire note.saved"
        );
        let second_payload: Value = serde_json::from_str(lines_after[1])?;
        assert_eq!(second_payload["event"].as_str(), Some("note.saved"));
        assert!(second_payload.get("diff").is_none());
        Ok(())
    }

    #[test]
    fn ready_hook_uses_the_winning_claim_and_preserves_a_real_deletion() -> Result<()> {
        let dir = tempdir()?;
        let mut store = CheckpointStore::open(&dir.path().join("workspace.sqlite"))?;
        let checkpoint = store.load(CATALOG_ROOM)?;
        let catalog = Catalog::load(&checkpoint.document)?;
        let winner = Uuid::from_u128(1);
        let loser = Uuid::from_u128(2);
        let winning_path = WorkspacePath::parse("views/shared.md")?;
        catalog.insert(
            &checkpoint.document,
            loser,
            &WorkspacePath::parse("views/SHARED.md")?,
        )?;
        store.save(CATALOG_ROOM, &checkpoint)?;
        let winning_body = "---\ntype: view\n---\n# Winner\n\n```spiti-view\n{}\n```\n";
        for (claim, body) in [(winner, winning_body), (loser, "# Losing body")] {
            let document = LoroDoc::new();
            document.get_text("content").insert(0, body)?;
            document.commit();
            store.save(
                &format!("note/{claim}"),
                &RoomCheckpoint {
                    document,
                    confirmed_coverage: None,
                },
            )?;
        }
        let peer = LocalNotes::open(
            dir.path()
                .join("workspace.sqlite")
                .to_string_lossy()
                .into_owned(),
        )?;
        let mut known = snapshot_known_notes(&peer, &mut store, false)?;
        assert!(known.contains_key(&loser));
        catalog.insert(&checkpoint.document, winner, &winning_path)?;
        store.save(CATALOG_ROOM, &checkpoint)?;
        let known_snapshot = snapshot_known_notes(&peer, &mut store, false)?;
        assert_eq!(known_snapshot.len(), 1);
        assert!(known_snapshot.contains_key(&winner));

        let endpoint = iroh::SecretKey::from_bytes(&[1; 32]).public();
        let mut cache = None;
        let mut process = |store: &mut CheckpointStore, note_uuid| -> Result<_> {
            let catalog = HookSearchCatalog::cached(&mut cache, store)?;
            let Some(ctx) = process_ready_note(
                &peer,
                store,
                catalog,
                Uuid::nil(),
                None,
                dir.path(),
                endpoint,
                note_uuid,
                true,
                false,
                false,
                None,
                &mut known,
            )?
            else {
                return Ok(None);
            };
            let scope = catalog.scope(store, Some("/views/shared"), &ctx.path, None)?;
            Ok(Some((ctx, scope)))
        };
        assert!(process(&mut store, loser)?.is_none());
        let (ctx, scope) = process(&mut store, winner)?.expect("winner should dispatch");
        assert_eq!(ctx.event, HookEvent::NoteCreated);
        assert_eq!(ctx.path, winning_path.as_str());
        assert_eq!(ctx.effective_logical_path(), "/views/shared");
        assert_eq!(ctx.body.as_deref(), Some(winning_body));
        assert_eq!(scope.view_path.as_deref(), Some(winning_path.as_str()));
        assert_eq!(scope.view_definitions.len(), 1);
        assert_eq!(
            scope.catalog_mappings[0].storage_path,
            winning_path.as_str()
        );

        let catalog = Catalog::load(&checkpoint.document)?;
        catalog.delete(&checkpoint.document, loser)?;
        store.save(CATALOG_ROOM, &checkpoint)?;
        assert!(process(&mut store, loser)?.is_none());
        // The configured View must remain resolvable for the deletion path. Here we
        // exercise the event itself because the deleted note was also the View.
        catalog.delete(&checkpoint.document, winner)?;
        store.save(CATALOG_ROOM, &checkpoint)?;
        let catalog = HookSearchCatalog::cached(&mut cache, &mut store)?;
        let deleted = process_ready_note(
            &peer,
            &store,
            catalog,
            Uuid::nil(),
            None,
            dir.path(),
            endpoint,
            winner,
            true,
            false,
            false,
            None,
            &mut known,
        )?
        .expect("genuine deletion should dispatch");
        assert_eq!(deleted.event, HookEvent::NoteDeleted);
        assert_eq!(deleted.effective_logical_path(), "/views/shared");
        assert_eq!(deleted.body.as_deref(), Some(winning_body));
        Ok(())
    }

    #[test]
    fn deleted_descendant_rechecks_surviving_archive_ancestors() -> Result<()> {
        let dir = tempdir()?;
        let root = dir.path().join("notes");
        fs::create_dir_all(&root)?;
        let workspace = FolderWorkspace::open(&dir.path().join("workspace.sqlite"), &root)?;
        let peer = workspace.peer()?;
        let child = WorkspacePath::parse("project/child.md")?;
        peer.save_note("project/README.md".into(), "# Project".into())?;
        peer.save_note(child.as_str().into(), "# Child".into())?;
        let (uuid, mut known) = workspace.with_checkpoint(|store, _| {
            let uuid = store
                .file_catalog()?
                .winning_claim_at(&child)
                .unwrap()
                .document;
            Ok((uuid, snapshot_known_notes(&peer, store, false)?))
        })?;
        assert!(!known[&uuid].archived);

        peer.save_note(
            "project/README.md".into(),
            "---\narchived: true\n---\n# Project".into(),
        )?;
        peer.delete_notes_with_assets(vec![child.as_str().into()])?;
        workspace.with_checkpoint(|store, _| {
            let catalog = HookSearchCatalog::load(store)?;
            let ctx = process_ready_note(
                &peer,
                store,
                &catalog,
                Uuid::nil(),
                None,
                &root,
                iroh::SecretKey::from_bytes(&[1; 32]).public(),
                uuid,
                false,
                false,
                false,
                None,
                &mut known,
            )?
            .expect("deletion should retain the previous observation");
            assert!(ctx.archived_at_event);
            Ok(())
        })
    }

    #[test]
    fn process_ready_note_does_not_swallow_human_edit_followed_by_agent_edit_in_same_window()
    -> Result<()> {
        let dir = tempdir()?;
        let store_path = dir.path().join("notes.sqlite");
        let md_dir = dir.path().join("md");
        fs::create_dir_all(&md_dir)?;
        let ws = FolderWorkspace::open(&store_path, &md_dir)?;
        let peer = ws.peer()?;
        peer.create_group("Personal".into(), "Daemon".into(), false)?;
        let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;
        let local_endpoint = iroh::SecretKey::from_bytes(&[1u8; 32]).public();
        let remote_peer = iroh::SecretKey::from_bytes(&[2u8; 32]).public();

        let note_uuid = Uuid::new_v4();
        let initial = "---\nmosaico: \"true\"\nmosaico-agent: amber-agy\n---\n\n# Work\n";
        ws.with_checkpoint(|store, _| {
            let cat_cp = store.load(CATALOG_ROOM)?;
            let cat = Catalog::load(&cat_cp.document)?;
            cat.insert(
                &cat_cp.document,
                note_uuid,
                &WorkspacePath::parse("projects/spiti/work/test.md")?,
            )?;
            store.save(CATALOG_ROOM, &cat_cp)?;

            let doc = LoroDoc::new();
            doc.set_peer_id(10)?;
            doc.get_text("content").insert(0, initial)?;
            doc.commit();
            store.save_from_peer(
                &format!("note/{note_uuid}"),
                &RoomCheckpoint {
                    document: doc,
                    confirmed_coverage: None,
                },
                remote_peer,
                false,
            )?;
            Ok(())
        })?;

        let mut known = ws.with_checkpoint(|store, _| snapshot_known_notes(&peer, store, false))?;
        let process = |known: &mut HashMap<Uuid, KnownNoteState>| {
            ws.with_checkpoint(|store, _| {
                let catalog = HookSearchCatalog::load(store)?;
                process_ready_note(
                    &peer,
                    store,
                    &catalog,
                    group_id,
                    Some("Personal".into()),
                    &md_dir,
                    local_endpoint,
                    note_uuid,
                    true,
                    false,
                    false,
                    None,
                    known,
                )
            })
        };

        // 1. Human adds a line, then an agent appends a status update before the debounce window fires.
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(20)?;
            let len = cp.document.get_text("content").len_unicode();
            cp.document
                .get_text("content")
                .insert(len, "\nHuman follow-up\n")?;
            cp.document.commit();

            cp.document.set_peer_id(30)?;
            let len2 = cp.document.get_text("content").len_unicode();
            cp.document
                .get_text("content")
                .insert(len2, "\nAgent note\n")?;
            cp.document.set_next_commit_message(
                &notes_peer::history::format_agent_session_message("amber-agy", None),
            );
            cp.document.commit();

            store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, false)?;
            Ok(())
        })?;

        let ctx = process(&mut known)?.expect("context expected");
        assert!(
            ctx.agent_session_id.is_none(),
            "trailing agent edit must not mask human edit in same debounce window"
        );

        // 2. A subsequent pure-agent edit MUST still set agent_session_id so ignore_agent_edits suppresses it.
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(30)?;
            let len = cp.document.get_text("content").len_unicode();
            cp.document
                .get_text("content")
                .insert(len, "\nPure agent edit\n")?;
            cp.document.set_next_commit_message(
                &notes_peer::history::format_agent_session_message("amber-agy", None),
            );
            cp.document.commit();
            store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, false)?;
            Ok(())
        })?;

        let agent_ctx = process(&mut known)?.expect("context expected");
        assert_eq!(agent_ctx.agent_session_id.as_deref(), Some("amber-agy"));

        // 3. A human edit that reverts back to the same SHA (skipped window) must advance
        //    last_version so a subsequent pure-agent edit is still suppressed.
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(20)?;
            let len = cp.document.get_text("content").len_unicode();
            cp.document.get_text("content").insert(len, "temp")?;
            cp.document.commit();
            cp.document.get_text("content").delete(len, 4)?;
            cp.document.commit();
            store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, false)?;
            Ok(())
        })?;
        assert!(process(&mut known)?.is_none());

        ws.with_checkpoint(|store, _| {
            let cp = store.load(&format!("note/{note_uuid}"))?;
            cp.document.set_peer_id(30)?;
            let len = cp.document.get_text("content").len_unicode();
            cp.document
                .get_text("content")
                .insert(len, "\nSecond pure agent edit\n")?;
            cp.document.set_next_commit_message(
                &notes_peer::history::format_agent_session_message("amber-agy", None),
            );
            cp.document.commit();
            store.save_from_peer(&format!("note/{note_uuid}"), &cp, remote_peer, false)?;
            Ok(())
        })?;

        let agent_ctx_2 = process(&mut known)?.expect("context expected");
        assert_eq!(agent_ctx_2.agent_session_id.as_deref(), Some("amber-agy"));
        Ok(())
    }

    #[test]
    fn hook_payload_stdin_json_contract() {
        let mut hook = sample_hook("mosaico-dispatch", vec!["/bin/true".into()]);
        let mut ctx = sample_ctx(false, None);
        ctx.event = HookEvent::NoteSaved;
        ctx.path = "projects/spiti/work/just-directories.md".into();
        ctx.logical_path = Some("/projects/spiti/work/just-directories".into());
        ctx.file_path = PathBuf::from("/tmp/spiti/projects/spiti/work/just-directories.md");
        ctx.timestamp_ms = 1_797_507_453_970;
        ctx.content_sha256 = Some("abc123".into());
        ctx.author_name = Some("Pablo".into());
        ctx.agent_session_id = None;
        ctx.is_local_device = false;
        ctx.added_lines = 3;
        ctx.removed_lines = 1;
        ctx.frontmatter.clear();
        ctx.frontmatter
            .insert("mosaico".into(), Value::String("true".into()));
        ctx.body = Some("# Title\n\nBody\n".into());
        ctx.diff = Some("@@ -1 +1 @@\n-old\n+new".into());

        hook.include_body = false;
        hook.include_diff = false;
        let minimal = serde_json::to_value(HookPayload::from_context(&hook, &ctx)).unwrap();
        assert_eq!(
            minimal,
            serde_json::json!({
                "hook_id": "mosaico-dispatch",
                "event": "note.saved",
                "group": "personal",
                "group_name": "Personal",
                "path": "/projects/spiti/work/just-directories",
                "file_path": "/tmp/spiti/projects/spiti/work/just-directories.md",
                "timestamp_ms": 1_797_507_453_970_i64,
                "content_sha256": "abc123",
                "author_name": "Pablo",
                "agent_session_id": null,
                "is_local_device": false,
                "added_lines": 3,
                "removed_lines": 1,
                "frontmatter": {
                    "mosaico": "true"
                }
            })
        );

        hook.include_body = true;
        hook.include_diff = true;
        let full = serde_json::to_value(HookPayload::from_context(&hook, &ctx)).unwrap();
        assert_eq!(
            full,
            serde_json::json!({
                "hook_id": "mosaico-dispatch",
                "event": "note.saved",
                "group": "personal",
                "group_name": "Personal",
                "path": "/projects/spiti/work/just-directories",
                "file_path": "/tmp/spiti/projects/spiti/work/just-directories.md",
                "timestamp_ms": 1_797_507_453_970_i64,
                "content_sha256": "abc123",
                "author_name": "Pablo",
                "agent_session_id": null,
                "is_local_device": false,
                "added_lines": 3,
                "removed_lines": 1,
                "frontmatter": {
                    "mosaico": "true"
                },
                "body": "# Title\n\nBody\n",
                "diff": "@@ -1 +1 @@\n-old\n+new"
            })
        );
    }

    #[test]
    fn hook_error_store_records_orders_recovers_and_persists_across_restart() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let errors_path = dir.path().join(HOOK_ERRORS_FILENAME);
        let store = Arc::new(HookErrorStore::new(errors_path.clone()));

        let make_entry = |hook_id: &str,
                          path: &str,
                          status: &str,
                          exit_code: Option<i32>,
                          error: Option<&str>,
                          ts: i64| HookLogEntry {
            timestamp_ms: ts,
            hook_id: hook_id.into(),
            event: HookEvent::NoteSaved,
            group: "personal".into(),
            path: path.into(),
            status: status.into(),
            exit_code,
            duration_ms: 42,
            error: error.map(str::to_owned),
        };

        // Concurrent failures for two distinct hooks both survive.
        let s1 = Arc::clone(&store);
        let s2 = Arc::clone(&store);
        let e1 = make_entry(
            "mosaico-dispatch",
            "/projects/spiti/work/just-directories",
            "failed",
            Some(1),
            Some("KeyError: 'group_id'\nsecond line"),
            2000,
        );
        let e2 = make_entry(
            "backup-hook",
            "/notes/a",
            "timeout",
            None,
            Some("hook timed out after 30s"),
            2000,
        );
        let t1 = thread::spawn(move || s1.record_outcome(&e1));
        let t2 = thread::spawn(move || s2.record_outcome(&e2));
        t1.join().unwrap()?;
        t2.join().unwrap()?;

        // Stale older success and stale older failure must not clobber a newer failure.
        store.record_outcome(&make_entry(
            "mosaico-dispatch",
            "/projects/spiti/work/older",
            "ok",
            Some(0),
            None,
            1500,
        ))?;
        store.record_outcome(&make_entry(
            "mosaico-dispatch",
            "/projects/spiti/work/older",
            "failed",
            Some(2),
            Some("older error"),
            1800,
        ))?;

        // Restarting (new HookErrorStore on same path) preserves unresolved entries.
        let restarted = HookErrorStore::new(errors_path.clone());
        let active = restarted.read_all()?;
        assert_eq!(active.len(), 2);
        assert_eq!(
            active["mosaico-dispatch"],
            HookErrorEntry {
                hook: "mosaico-dispatch".into(),
                path: "/projects/spiti/work/just-directories".into(),
                exit_code: Some(1),
                error: "KeyError: 'group_id'".into(),
                timestamp_ms: 2000,
            }
        );
        assert_eq!(active["backup-hook"].exit_code, None);
        assert_eq!(active["backup-hook"].error, "hook timed out after 30s");

        // Newer success clears only its own hook.
        restarted.record_outcome(&make_entry(
            "mosaico-dispatch",
            "/projects/spiti/work/just-directories",
            "ok",
            Some(0),
            None,
            2500,
        ))?;
        let remaining = restarted.read_all()?;
        assert_eq!(remaining.len(), 1);
        assert!(remaining.contains_key("backup-hook"));

        // Clearing the final failing hook removes the file cleanly.
        restarted.record_outcome(&make_entry(
            "backup-hook",
            "/notes/a",
            "ok",
            Some(0),
            None,
            2600,
        ))?;
        assert!(!errors_path.exists());
        assert!(restarted.read_all()?.is_empty());
        Ok(())
    }

    #[tokio::test]
    async fn direct_execute_hook_does_not_mutate_hook_errors_file() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let log_file = dir.path().join("hooks.log.jsonl");
        let errors_file = hook_errors_path_for_log(&log_file);

        let hook = sample_hook(
            "cli-test-hook",
            vec!["/nonexistent/spiti-missing-bin".into()],
        );
        let mut ctx = sample_ctx(false, None);
        ctx.event = HookEvent::NoteSaved;
        ctx.path = "notes/test.md".into();
        let payload = HookPayload::from_context(&hook, &ctx);

        let result = execute_hook(hook, payload, Some(log_file), None, None).await;
        assert_ne!(result.entry.status, "ok");
        assert!(!errors_file.exists());
        Ok(())
    }

    #[test]
    fn plugin_hook_subscriber_panic_does_not_block_healthy_subscribers() {
        use notes_peer::spiti_plugin_api::{PluginError, PluginHookContext, PluginHookSubscriber};
        use std::sync::atomic::{AtomicUsize, Ordering};

        struct PanickingSubscriber;
        impl PluginHookSubscriber for PanickingSubscriber {
            fn subscriber_id(&self) -> &'static str {
                "panicker"
            }
            fn on_note_event(&self, _ctx: &PluginHookContext) -> Result<(), PluginError> {
                panic!("subscriber exploded")
            }
        }

        struct FailingSubscriber;
        impl PluginHookSubscriber for FailingSubscriber {
            fn subscriber_id(&self) -> &'static str {
                "failer"
            }
            fn on_note_event(&self, _ctx: &PluginHookContext) -> Result<(), PluginError> {
                Err(PluginError::ProviderFailure("transient failure".into()))
            }
        }

        struct HealthySubscriber {
            seen: Arc<AtomicUsize>,
        }
        impl PluginHookSubscriber for HealthySubscriber {
            fn subscriber_id(&self) -> &'static str {
                "healthy"
            }
            fn on_note_event(&self, _ctx: &PluginHookContext) -> Result<(), PluginError> {
                self.seen.fetch_add(1, Ordering::SeqCst);
                Ok(())
            }
        }

        let healthy_seen = Arc::new(AtomicUsize::new(0));
        let subscribers: Vec<(String, Arc<dyn PluginHookSubscriber>)> = vec![
            ("panicker".to_string(), Arc::new(PanickingSubscriber)),
            ("failer".to_string(), Arc::new(FailingSubscriber)),
            (
                "healthy".to_string(),
                Arc::new(HealthySubscriber {
                    seen: Arc::clone(&healthy_seen),
                }),
            ),
        ];
        let ctx = PluginHookContext {
            group_id: "g1".to_string(),
            event: "note.updated".to_string(),
            logical_path: "/notes/test".to_string(),
            properties_json: "{}".to_string(),
            is_local_edit: true,
            is_agent_edit: false,
        };

        let failures = deliver_plugin_hook_event(&subscribers, &ctx);
        assert_eq!(healthy_seen.load(Ordering::SeqCst), 1);
        assert_eq!(failures.len(), 2);
        assert_eq!(failures[0].0, "panicker");
        assert!(failures[0].1.to_string().contains("panicked"));
        assert_eq!(failures[1].0, "failer");
        assert!(failures[1].1.to_string().contains("transient failure"));
    }

    #[tokio::test]
    async fn pause_prevents_queued_execution_waiting_for_permit_from_starting() -> Result<()> {
        let dir = tempfile::TempDir::new()?;
        let state_path = dir.path().join("state.loro");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;
        let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);
        let group_id = peer
            .group_id()?
            .as_deref()
            .and_then(|s| Uuid::parse_str(s).ok())
            .unwrap_or_else(Uuid::new_v4);

        let note_uuid = Uuid::new_v4();
        let room = format!("note/{note_uuid}");
        ws.with_checkpoint(|store, _| {
            let cat = store.load(CATALOG_ROOM)?;
            cat.document
                .get_map("paths")
                .insert("notes/queued.md", note_uuid.to_string())?;
            cat.document.commit();
            store.save(CATALOG_ROOM, &cat)?;
            let cp = store.load(&room)?;
            cp.document.get_text("content").insert(0, "# Queued\n")?;
            cp.document.commit();
            store.save(&room, &cp)?;
            Ok(())
        })?;

        let marker = dir.path().join("fired.marker");
        let script = dir.path().join("touch-marker.sh");
        fs::write(&script, format!("#!/bin/sh\ntouch {}\n", marker.display()))?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&script, fs::Permissions::from_mode(0o755))?;
        }

        let mut hook = sample_hook("pause-queued", vec![script.to_string_lossy().into_owned()]);
        hook.paths.clear();
        hook.frontmatter.clear();
        hook.debounce_secs = 0;

        let sem = Arc::new(Semaphore::new(1));
        // Hold the sole permit so the triggered hook queues waiting for an execution permit.
        let held_permit = sem.clone().acquire_owned().await?;

        let (active_tx, active_rx) = watch::channel(Arc::new(ActiveHookSnapshot {
            revision: "rev-1".to_owned(),
            hooks_enabled: true,
            hooks: vec![hook.clone()],
            sources: HashMap::new(),
        }));
        let log_file = dir.path().join("hooks.log.jsonl");
        let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_file)));
        let (stop_tx, stop_rx) = watch::channel(false);
        let handle = spawn_group_hook_watcher_live(
            group_id,
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            active_rx,
            log_file.clone(),
            error_store,
            sem.clone(),
            new_ui_command_bridge_slot(),
            stop_rx,
        );

        tokio::task::yield_now().await;
        let remote_peer = iroh::SecretKey::generate().public();
        ws.with_checkpoint(|store, _| {
            let cp = store.load(&room)?;
            cp.document.set_peer_id(999)?;
            let len = cp.document.get_text("content").len_unicode();
            cp.document.get_text("content").insert(len, "change\n")?;
            cp.document.commit();
            store.save_from_peer(&room, &cp, remote_peer, true)?;
            Ok(())
        })?;

        // Give the watcher time to debounce (0s) and spawn the task waiting on `sem.acquire_owned()`.
        tokio::time::sleep(Duration::from_millis(150)).await;

        // Pause the rule BEFORE releasing the permit.
        let mut paused_hook = hook.clone();
        paused_hook.enabled = false;
        active_tx.send_replace(Arc::new(ActiveHookSnapshot {
            revision: "rev-2".to_owned(),
            hooks_enabled: true,
            hooks: vec![paused_hook],
            sources: HashMap::new(),
        }));

        // Now release the permit; the queued task MUST NOT start the command.
        drop(held_permit);
        tokio::time::sleep(Duration::from_millis(250)).await;

        let _ = stop_tx.send(true);
        let _ = handle.await;
        assert!(
            !marker.exists(),
            "queued execution waiting for a permit must not start after Pause is acknowledged"
        );
        Ok(())
    }

    #[tokio::test]
    async fn plugin_property_update_fires_note_updated_and_respects_noop_and_agent_attribution()
    -> Result<()> {
        let dir = tempfile::TempDir::new()?;
        let state_path = dir.path().join("state.loro");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;
        let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);
        let group_id = peer
            .group_id()?
            .as_deref()
            .and_then(|s| Uuid::parse_str(s).ok())
            .unwrap_or_else(Uuid::new_v4);

        let initial_body = "# Trigger\n\nBody text\n";
        let expected_sha = sha256_hex(initial_body);
        peer.save_note("notes/trigger.md".into(), initial_body.into())?;

        let capture_file = dir.path().join("captured.jsonl");
        let script = dir.path().join("capture.sh");
        fs::write(
            &script,
            format!(
                "#!/bin/sh\ncat >> {}\necho >> {}\n",
                capture_file.display(),
                capture_file.display()
            ),
        )?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&script, fs::Permissions::from_mode(0o755))?;
        }

        let mut hook = sample_hook(
            "unified-prop-hook",
            vec![script.to_string_lossy().into_owned()],
        );
        hook.paths.clear();
        hook.frontmatter.clear();
        hook.events = vec![HookEvent::NoteUpdated, HookEvent::NoteSaved];
        hook.ignore_local = false;
        hook.ignore_agent_edits = true;
        hook.debounce_secs = 0;

        let log_file = dir.path().join("hooks.log.jsonl");
        let (stop_tx, stop_rx) = watch::channel(false);
        let handle = spawn_group_hook_watcher(
            group_id,
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            vec![hook],
            log_file.clone(),
            Arc::new(Semaphore::new(2)),
            stop_rx,
        );

        tokio::task::yield_now().await;
        tokio::time::sleep(Duration::from_millis(50)).await;

        // 1. Human sets plugin-owned property (`mosaico = true`) with body unchanged.
        let action_res = peer.invoke_plugin_note_action(
            "/notes/trigger".into(),
            "mosaico".into(),
            "set_enabled".into(),
            r#"{"enabled":true}"#.into(),
            "Pablo".into(),
            "human".into(),
            None,
        )?;
        assert!(action_res.ok && action_res.did_mutate);
        let mut payloads = Vec::new();
        for _ in 0..30 {
            let captured = fs::read_to_string(&capture_file).unwrap_or_default();
            payloads = captured
                .lines()
                .filter(|l| !l.trim().is_empty())
                .map(|l| serde_json::from_str::<Value>(l).unwrap())
                .collect();
            if !payloads.is_empty() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert_eq!(payloads.len(), 1, "expected 1 note.updated payload");
        assert_eq!(payloads[0]["event"], "note.updated");
        assert_eq!(payloads[0]["frontmatter"]["mosaico"], "true");
        assert_eq!(payloads[0]["content_sha256"], expected_sha);
        assert!(payloads[0]["agent_session_id"].is_null());

        // 2. Internal sidecar write leaving resolved properties unchanged must not fire.
        {
            use notes_peer::spiti_plugin_api::PluginNoteStore;
            let note_id = ws.with_checkpoint(|store, _| {
                let catalog = store.file_catalog()?;
                let wp = catalog
                    .resolver()
                    .resolve_existing(&LogicalPath::parse("/notes/trigger")?)
                    .expect("trigger note must exist");
                Ok(catalog.winning_claim_at(&wp).unwrap().document)
            })?;
            notes_peer::plugins::note_data::LoroPluginNoteStore::new(
                ws.store_mutex(),
                note_id,
                "/notes/trigger".to_owned(),
            )
            .upsert_entry("mosaico", "internal_cache", r#"{"k":1}"#)?;
        }
        tokio::time::sleep(Duration::from_millis(200)).await;
        let count_after_noop = fs::read_to_string(&capture_file)
            .unwrap_or_default()
            .lines()
            .filter(|l| !l.trim().is_empty())
            .count();
        assert_eq!(
            count_after_noop, 1,
            "internal sidecar no-op must not fire note.updated"
        );

        // 3. Agent-attributed plugin property write must be suppressed by ignore_agent_edits.
        peer.invoke_plugin_note_action(
            "/notes/trigger".into(),
            "mosaico".into(),
            "set_agent".into(),
            r#"{"agent":"lumen-815-agy"}"#.into(),
            "mosaico-hook".into(),
            "agent".into(),
            None,
        )?;
        tokio::time::sleep(Duration::from_millis(200)).await;
        let count_after_agent = fs::read_to_string(&capture_file)
            .unwrap_or_default()
            .lines()
            .filter(|l| !l.trim().is_empty())
            .count();
        assert_eq!(
            count_after_agent, 1,
            "agent-attributed plugin property write must be ignored when ignore_agent_edits=true"
        );

        // 4. Human clears `mosaico = false`; hook fires note.updated with key absent.
        peer.invoke_plugin_note_action(
            "/notes/trigger".into(),
            "mosaico".into(),
            "set_enabled".into(),
            r#"{"enabled":false}"#.into(),
            "Pablo".into(),
            "human".into(),
            None,
        )?;
        let mut payloads_after_clear = Vec::new();
        for _ in 0..30 {
            payloads_after_clear = fs::read_to_string(&capture_file)
                .unwrap_or_default()
                .lines()
                .filter(|l| !l.trim().is_empty())
                .map(|l| serde_json::from_str::<Value>(l).unwrap())
                .collect();
            if payloads_after_clear.len() >= 2 {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert_eq!(
            payloads_after_clear.len(),
            2,
            "clearing plugin-owned property must fire note.updated"
        );
        assert_eq!(payloads_after_clear[1]["event"], "note.updated");
        assert!(payloads_after_clear[1]["frontmatter"]["mosaico"].is_null());

        let _ = stop_tx.send(true);
        let _ = handle.await;
        Ok(())
    }

    #[test]
    fn render_hook_arguments_is_single_pass_and_resolves_frontmatter() {
        let mut fm = BTreeMap::new();
        fm.insert(
            "mosaico-agent".into(),
            Value::String("@architect-pi".into()),
        );
        fm.insert(
            "tricky".into(),
            Value::String("literal {event.path} stay literal".into()),
        );
        let payload = HookPayload {
            workspace_group_id: None,
            hook_id: "h1".into(),
            event: HookEvent::NoteUpdated,
            group: "personal".into(),
            group_name: Some("Personal".into()),
            note_id: None,
            path: "/projects/spiti/spec".into(),
            file_path: "/tmp/spec.md".into(),
            timestamp_ms: 1,
            content_sha256: None,
            author_name: Some("Pablo".into()),
            agent_session_id: None,
            is_local_device: true,
            added_lines: 1,
            removed_lines: 0,
            frontmatter: fm,
            body: Some("Body with {event.author}".into()),
            diff: Some("+line".into()),
        };
        let args = BTreeMap::from([
            ("agent".into(), "{event.frontmatter.mosaico-agent}".into()),
            (
                "ask_0".into(),
                "Check {event.path} ({event.event}) by {event.author}: {event.frontmatter.tricky}"
                    .into(),
            ),
            ("diff_copy".into(), "{event.diff}".into()),
            ("body_copy".into(), "{event.body}".into()),
        ]);
        let rendered = render_hook_arguments(&args, &payload);
        assert_eq!(rendered["agent"], "@architect-pi");
        assert_eq!(
            rendered["ask_0"],
            "Check /projects/spiti/spec (note.updated) by Pablo: literal {event.path} stay literal"
        );
        assert_eq!(rendered["diff_copy"], "+line");
        assert_eq!(rendered["body_copy"], "Body with {event.author}");
    }

    #[test]
    fn build_hook_invocation_context_respects_selected_fields_and_omits_diff_on_created() {
        let mut app_cmd = HookAppCommand {
            command_id: "plugin.mosaico.send-action".into(),
            arguments: BTreeMap::new(),
            context: vec![
                HookContextField::Path,
                HookContextField::Event,
                HookContextField::Diff,
            ],
            activate: false,
        };
        let hook = HookConfig {
            id: "ctx-test".into(),
            enabled: true,
            group: None,
            events: vec![HookEvent::NoteCreated, HookEvent::NoteUpdated],
            paths: vec![],
            attachment_kinds: Vec::new(),
            frontmatter: BTreeMap::new(),
            where_clause: None,
            view_as: None,
            view_path: None,
            time_zone: None,
            as_member: None,
            ignore_local: true,
            ignore_agent_edits: true,
            debounce_secs: 0,
            timeout_secs: 10,
            action: HookAction::AppCommand(app_cmd.clone()),
            include_body: false,
            include_diff: false,
        };
        let created_payload = HookPayload {
            workspace_group_id: None,
            hook_id: "ctx-test".into(),
            event: HookEvent::NoteCreated,
            group: "personal".into(),
            group_name: None,
            note_id: None,
            path: "/notes/new".into(),
            file_path: "/tmp/new.md".into(),
            timestamp_ms: 1,
            content_sha256: None,
            author_name: Some("Pablo".into()),
            agent_session_id: None,
            is_local_device: true,
            added_lines: 3,
            removed_lines: 0,
            frontmatter: BTreeMap::new(),
            body: Some("hello".into()),
            diff: Some("+hello".into()),
        };
        let created_ctx = build_hook_invocation_context(&hook, &app_cmd, &created_payload);
        match created_ctx {
            CommandInvocationContext::HookEvent {
                event,
                path,
                diff,
                body,
                author,
                ..
            } => {
                assert_eq!(event.as_deref(), Some("note.created"));
                assert_eq!(path.as_deref(), Some("/notes/new"));
                assert_eq!(diff, None, "note.created must omit diff");
                assert_eq!(body, None, "body was not selected");
                assert_eq!(author, None, "author was not selected");
            }
            _ => panic!("expected HookEvent"),
        }

        let mut updated_payload = created_payload;
        updated_payload.event = HookEvent::NoteUpdated;
        let updated_ctx = build_hook_invocation_context(&hook, &app_cmd, &updated_payload);
        match updated_ctx {
            CommandInvocationContext::HookEvent {
                event,
                path,
                diff,
                added_lines,
                ..
            } => {
                assert_eq!(event.as_deref(), Some("note.updated"));
                assert_eq!(path.as_deref(), Some("/notes/new"));
                assert_eq!(diff.as_deref(), Some("+hello"));
                assert_eq!(added_lines, Some(3));
            }
            _ => panic!("expected HookEvent"),
        }

        app_cmd.context.clear();
        let default_ctx = build_hook_invocation_context(&hook, &app_cmd, &updated_payload);
        match default_ctx {
            CommandInvocationContext::HookEvent {
                event,
                path,
                diff,
                body,
                ..
            } => {
                assert_eq!(event.as_deref(), Some("note.updated"));
                assert_eq!(path.as_deref(), Some("/notes/new"));
                assert_eq!(diff, None);
                assert_eq!(body, None);
            }
            _ => panic!("expected HookEvent"),
        }
    }

    #[tokio::test]
    async fn execute_hook_dispatches_ui_command_via_bridge_and_handles_unavailable() -> Result<()> {
        struct MockUiBridge {
            response_json: String,
            captured: Mutex<Option<String>>,
        }
        #[async_trait::async_trait]
        impl MacUiCommandBridge for MockUiBridge {
            async fn handle_command_json(&self, request_json: String) -> String {
                *self.captured.lock().unwrap() = Some(request_json);
                self.response_json.clone()
            }
        }

        let hook = HookConfig {
            id: "ui-cmd".into(),
            enabled: true,
            group: None,
            events: vec![HookEvent::NoteUpdated],
            paths: vec![],
            attachment_kinds: Vec::new(),
            frontmatter: BTreeMap::new(),
            where_clause: None,
            view_as: None,
            view_path: None,
            time_zone: None,
            as_member: None,
            ignore_local: true,
            ignore_agent_edits: true,
            debounce_secs: 0,
            timeout_secs: 5,
            action: HookAction::AppCommand(HookAppCommand {
                command_id: "workspace.new-note".into(),
                arguments: BTreeMap::from([("note".into(), "{event.path}".into())]),
                context: vec![HookContextField::Path, HookContextField::Event],
                activate: false,
            }),
            include_body: false,
            include_diff: false,
        };
        let workspace_group_id = Uuid::new_v4();
        let payload = HookPayload {
            hook_id: "ui-cmd".into(),
            event: HookEvent::NoteUpdated,
            group: "personal".into(),
            workspace_group_id: Some(workspace_group_id),
            group_name: None,
            note_id: None,
            path: "/notes/trigger".into(),
            file_path: "/tmp/trigger.md".into(),
            timestamp_ms: 1,
            content_sha256: None,
            author_name: None,
            agent_session_id: None,
            is_local_device: true,
            added_lines: 1,
            removed_lines: 0,
            frontmatter: BTreeMap::new(),
            body: None,
            diff: None,
        };

        // 1. Without a UI bridge, fails fast with `unavailable`.
        let no_bridge = execute_hook(hook.clone(), payload.clone(), None, None, None).await;
        assert_eq!(no_bridge.entry.status, "unavailable");

        // 2. With a UI bridge returning `unavailable: true`, records `unavailable`.
        let unavail_bridge = Arc::new(MockUiBridge {
            response_json:
                r#"{"ok":false,"error":"No active workspace window","unavailable":true}"#.into(),
            captured: Mutex::new(None),
        });
        let res_unavail = execute_hook(
            hook.clone(),
            payload.clone(),
            None,
            None,
            Some(unavail_bridge),
        )
        .await;
        assert_eq!(res_unavail.entry.status, "unavailable");

        // 3. With a UI bridge returning `ok: true`, sends typed `run` payload with `activate: false`.
        let ok_bridge = Arc::new(MockUiBridge {
            response_json: r#"{"ok":true}"#.into(),
            captured: Mutex::new(None),
        });
        let res_ok = execute_hook(
            hook.clone(),
            payload.clone(),
            None,
            None,
            Some(ok_bridge.clone()),
        )
        .await;
        assert_eq!(res_ok.entry.status, "ok");
        let captured_json: Value =
            serde_json::from_str(ok_bridge.captured.lock().unwrap().as_ref().unwrap())?;
        assert_eq!(captured_json["command"], "run");
        assert_eq!(captured_json["params"]["id"], "workspace.new-note");
        assert_eq!(captured_json["params"]["activate"], false);
        assert_eq!(captured_json["params"]["path"], "/notes/trigger");
        assert_eq!(
            captured_json["params"]["workspace_address"],
            notes_peer::workspace_url::workspace_address_for_group_id(
                workspace_group_id.hyphenated().to_string()
            )
            .unwrap()
        );
        assert_eq!(
            captured_json["params"]["arguments"]["note"],
            "/notes/trigger"
        );

        let unresolved_bridge = Arc::new(MockUiBridge {
            response_json: r#"{"ok":true}"#.into(),
            captured: Mutex::new(None),
        });
        let unresolved = execute_hook(
            hook.clone(),
            HookPayload {
                workspace_group_id: None,
                ..payload.clone()
            },
            None,
            None,
            Some(unresolved_bridge.clone()),
        )
        .await;
        assert_eq!(unresolved.entry.status, "unavailable");
        assert!(unresolved_bridge.captured.lock().unwrap().is_none());

        let mut duplicate_descriptor = notes_peer::plugins::PluginRegistry::from_compiled()
            .command_descriptors()?
            .into_iter()
            .find(|cmd| cmd.id == "plugin.pad.list")
            .expect("compiled Pad command");
        let mut duplicate_hook = hook.clone();
        duplicate_hook.action = HookAction::AppCommand(HookAppCommand {
            command_id: duplicate_descriptor.id.clone(),
            arguments: BTreeMap::new(),
            context: vec![HookContextField::Path],
            activate: false,
        });
        duplicate_descriptor.source = Some("mac_app".to_owned());
        let duplicate_bridge = Arc::new(MockUiBridge {
            response_json: serde_json::json!({
                "ok": true,
                "commands": [duplicate_descriptor]
            })
            .to_string(),
            captured: Mutex::new(None),
        });
        let duplicate = execute_hook(
            duplicate_hook,
            payload.clone(),
            None,
            None,
            Some(duplicate_bridge.clone()),
        )
        .await;
        assert_eq!(duplicate.entry.status, "unavailable");
        assert_eq!(
            duplicate.entry.error.as_deref(),
            Some(DUPLICATE_COMMAND_OWNER_REASON)
        );
        let request: Value =
            serde_json::from_str(duplicate_bridge.captured.lock().unwrap().as_ref().unwrap())?;
        assert_eq!(request["command"], "list-commands");

        // 4. UI-only plugin command (not in compiled headless Rust registry) routes through UI bridge.
        let mut ui_plugin_hook = hook;
        ui_plugin_hook.action = HookAction::AppCommand(HookAppCommand {
            command_id: "plugin.ui_only.open".into(),
            arguments: BTreeMap::new(),
            context: vec![HookContextField::Path],
            activate: false,
        });
        let plugin_bridge = Arc::new(MockUiBridge {
            response_json: r#"{"ok":true}"#.into(),
            captured: Mutex::new(None),
        });
        let res_ui_plugin = execute_hook(
            ui_plugin_hook,
            payload,
            None,
            None,
            Some(plugin_bridge.clone()),
        )
        .await;
        assert_eq!(res_ui_plugin.entry.status, "ok");
        let plugin_captured: Value =
            serde_json::from_str(plugin_bridge.captured.lock().unwrap().as_ref().unwrap())?;
        assert_eq!(plugin_captured["params"]["id"], "plugin.ui_only.open");
        Ok(())
    }

    #[test]
    fn adv_repro_1b_capture_linked_query_notes_leaks_unpublished_draft() -> Result<()> {
        let dir = tempfile::TempDir::new()?;
        let state_path = dir.path().join("state.loro");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;
        let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);

        peer.save_note(
            "index.md".into(),
            "# Index\n\nSee [Secret](secret-draft.md)\n".into(),
        )?;
        let draft = peer.create_draft(
            "".into(),
            Some("secret-draft.md".into()),
            "secret-draft".into(),
            "---\nstatus: private\n---\n# Secret Draft Body\n".into(),
        )?;
        assert!(draft.is_draft);

        let leaked = ws.with_checkpoint(|store, _| {
            let files = store.file_catalog()?;
            let projection = peer.property_read_context(store)?;
            capture_linked_query_notes(
                &peer,
                store,
                &files,
                &projection,
                "index.md",
                "# Index\n\nSee [Secret](secret-draft.md)\n",
            )
        })?;
        assert!(
            leaked.is_empty(),
            "UNPUBLISHED DRAFT LEAKED into hook related_notes via capture_linked_query_notes: {:?}",
            leaked
                .iter()
                .map(|n| (&n.path, &n.markdown))
                .collect::<Vec<_>>()
        );
        Ok(())
    }

    #[test]
    fn adv_repro_1c_read_note_by_logical_path_returns_draft_when_published_checkpoint_missing()
    -> Result<()> {
        let dir = tempfile::TempDir::new()?;
        let state_path = dir.path().join("state.loro");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;
        let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);

        let draft = peer.create_draft(
            "inbox".into(),
            Some("inbox/todo.md".into()),
            "todo".into(),
            "# SECRET UNPUBLISHED DRAFT\n".into(),
        )?;

        // Simulate mid-sync state: published entry in CATALOG_ROOM before its note/* checkpoint arrives.
        let pub_id = Uuid::new_v4();
        ws.with_checkpoint(|store, _| {
            let cat_doc = store.load(CATALOG_ROOM)?;
            let cat = Catalog::load(&cat_doc.document)?;
            cat.insert(
                &cat_doc.document,
                pub_id,
                &WorkspacePath::parse("inbox/todo.md")?,
            )?;
            store.save(CATALOG_ROOM, &cat_doc)?;
            Ok(())
        })?;

        let outcome = ws.read_note_by_logical_path("/inbox/todo", None, None, false, &peer)?;
        if let crate::workspace_peer::ReadNoteOutcome::Found {
            note_id,
            display_path,
            text,
            ..
        } = outcome
        {
            panic!(
                "read_note_by_logical_path LEAKED unpublished draft: note_id={note_id} (draft_id={}, pub_id={pub_id}), display_path={display_path:?}, text={text:?}",
                draft.note_id
            );
        }
        Ok(())
    }

    #[tokio::test]
    async fn adv_repro_4_plugin_subscribers_receive_duplicate_events_on_new_note_and_folder_publish_draft()
    -> Result<()> {
        use notes_peer::spiti_plugin_api::{PluginError, PluginHookContext, PluginHookSubscriber};
        use std::sync::Mutex as StdMutex;

        struct RecordingSub {
            events: Arc<StdMutex<Vec<(String, String)>>>,
        }
        impl PluginHookSubscriber for RecordingSub {
            fn subscriber_id(&self) -> &'static str {
                "recorder"
            }
            fn on_note_event(&self, ctx: &PluginHookContext) -> Result<(), PluginError> {
                self.events
                    .lock()
                    .unwrap()
                    .push((ctx.event.clone(), ctx.logical_path.clone()));
                Ok(())
            }
        }

        let dir = tempfile::TempDir::new()?;
        let state_path = dir.path().join("state.loro");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;
        let store = Arc::new(std::sync::Mutex::new(
            notes_peer::checkpoint::CheckpointStore::open(&state_path)?,
        ));
        let root = Arc::new(notes_peer::markdown::MarkdownRoot::open(&md_dir)?);
        let ws = Arc::new(FolderWorkspace::from_shared_store(
            Arc::clone(&store),
            &state_path,
            &md_dir,
        )?);
        let peer = Arc::new(LocalNotes::from_store_with_folder(store, Some(root))?);
        let group_id = Uuid::new_v4();

        let events = Arc::new(StdMutex::new(Vec::<(String, String)>::new()));
        let subscribers: Vec<(String, Arc<dyn PluginHookSubscriber>)> = vec![(
            "recorder".to_string(),
            Arc::new(RecordingSub {
                events: Arc::clone(&events),
            }),
        )];

        let (_active_tx, active_rx) = watch::channel(Arc::new(ActiveHookSnapshot {
            revision: String::new(),
            hooks_enabled: true,
            hooks: Vec::new(),
            sources: HashMap::new(),
        }));
        let log_file = dir.path().join("hooks.log.jsonl");
        let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_file)));
        let (stop_tx, stop_rx) = watch::channel(false);
        let handle = spawn_group_hook_watcher_inner(
            group_id,
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            active_rx,
            log_file,
            error_store,
            Arc::new(Semaphore::new(4)),
            new_ui_command_bridge_slot(),
            stop_rx,
            None,
            Some(subscribers),
        );
        tokio::task::yield_now().await;
        tokio::time::sleep(Duration::from_millis(50)).await;

        // Case A: normal new published note via save_note
        peer.save_note("projects/new-note.md".into(), "# Brand New\n".into())?;
        for _ in 0..30 {
            if !events.lock().unwrap().is_empty() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        tokio::time::sleep(Duration::from_millis(150)).await;
        let after_new_note = events.lock().unwrap().clone();

        // Case B: create_draft + folder-backed publish_draft
        events.lock().unwrap().clear();
        let draft = peer.create_draft(
            "projects".into(),
            Some("projects/temp.md".into()),
            "temp".into(),
            "# Draft\n".into(),
        )?;
        tokio::time::sleep(Duration::from_millis(400)).await;
        let during_draft = events.lock().unwrap().clone();

        peer.publish_draft(draft.path, Some("published-draft".into()))?;
        for _ in 0..30 {
            if !events.lock().unwrap().is_empty() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        tokio::time::sleep(Duration::from_millis(150)).await;
        let after_publish = events.lock().unwrap().clone();

        let _ = stop_tx.send(true);
        let _ = handle.await;

        assert!(
            after_new_note.len() == 1 && during_draft.is_empty() && after_publish.len() == 1,
            "DUPLICATE PLUGIN SUBSCRIBER DELIVERY: after_new_note={after_new_note:?} (expected 1), during_draft={during_draft:?} (expected 0), after_publish={after_publish:?} (expected 1)"
        );
        Ok(())
    }

    #[tokio::test]
    async fn non_property_plugin_writes_skip_hooks_and_subscribers_and_preserve_agent_suppression()
    -> Result<()> {
        use notes_peer::spiti_plugin_api::{
            PluginError, PluginHookContext, PluginHookSubscriber, PluginNoteStore,
        };
        use std::sync::Mutex as StdMutex;

        struct RecordingSub {
            events: Arc<StdMutex<Vec<(String, String)>>>,
        }
        impl PluginHookSubscriber for RecordingSub {
            fn subscriber_id(&self) -> &'static str {
                "recorder"
            }
            fn on_note_event(&self, ctx: &PluginHookContext) -> Result<(), PluginError> {
                self.events
                    .lock()
                    .unwrap()
                    .push((ctx.logical_path.clone(), ctx.properties_json.clone()));
                Ok(())
            }
        }

        let dir = tempfile::TempDir::new()?;
        let state_path = dir.path().join("state.loro");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;
        let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);
        let group_id = peer
            .group_id()?
            .as_deref()
            .and_then(|s| Uuid::parse_str(s).ok())
            .unwrap_or_else(Uuid::new_v4);

        peer.save_note("notes/trigger.md".into(), "# Trigger\n\nBody\n".into())?;
        let note_id = ws.with_checkpoint(|store, _| {
            let catalog = store.file_catalog()?;
            let wp = catalog
                .resolver()
                .resolve_existing(&LogicalPath::parse("/notes/trigger")?)
                .expect("trigger note must exist");
            Ok(catalog.winning_claim_at(&wp).unwrap().document)
        })?;

        let capture_file = dir.path().join("captured.jsonl");
        let script = dir.path().join("capture.sh");
        write_executable(
            &script,
            &format!(
                "#!/bin/sh\ncat >> '{}'\necho >> '{}'\n",
                capture_file.display(),
                capture_file.display()
            ),
        )?;

        let mut hook = sample_hook("prop-hook", vec![script.to_string_lossy().into_owned()]);
        hook.paths.clear();
        hook.frontmatter.clear();
        hook.events = vec![HookEvent::NoteUpdated];
        hook.ignore_local = false;
        hook.ignore_agent_edits = true;
        hook.debounce_secs = 0;

        let sub_events = Arc::new(StdMutex::new(Vec::<(String, String)>::new()));
        let subscribers: Vec<(String, Arc<dyn PluginHookSubscriber>)> = vec![(
            "recorder".to_string(),
            Arc::new(RecordingSub {
                events: Arc::clone(&sub_events),
            }),
        )];

        let (_active_tx, active_rx) = watch::channel(Arc::new(ActiveHookSnapshot {
            revision: String::new(),
            hooks_enabled: true,
            hooks: vec![hook],
            sources: HashMap::new(),
        }));
        let log_file = dir.path().join("hooks.log.jsonl");
        let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_file)));
        let (stop_tx, stop_rx) = watch::channel(false);
        let handle = spawn_group_hook_watcher_inner(
            group_id,
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            active_rx,
            log_file,
            error_store,
            Arc::new(Semaphore::new(4)),
            new_ui_command_bridge_slot(),
            stop_rx,
            None,
            Some(subscribers),
        );
        tokio::task::yield_now().await;
        tokio::time::sleep(Duration::from_millis(50)).await;

        // 1. Human non-property `pad` write must NOT fire user hooks or PluginHookSubscribers.
        notes_peer::plugins::note_data::LoroPluginNoteStore::new(
            ws.store_mutex(),
            note_id,
            "/notes/trigger".to_owned(),
        )
        .upsert_entry("pad", "thread-1", r#"{"status":"open"}"#)?;
        tokio::time::sleep(Duration::from_millis(400)).await;
        assert!(
            !capture_file.exists(),
            "non-property pad write must not fire user note.updated hook"
        );
        assert!(
            sub_events.lock().unwrap().is_empty(),
            "non-property pad write must not fire PluginHookSubscriber: {:?}",
            *sub_events.lock().unwrap()
        );

        // 2. Subsequent agent-attributed property write must STILL be suppressed by
        // ignore_agent_edits because step 1 advanced `last_plugin_version` past the human pad write.
        peer.invoke_plugin_note_action(
            "/notes/trigger".into(),
            "mosaico".into(),
            "set_agent".into(),
            r#"{"agent":"lumen-815-agy"}"#.into(),
            "mosaico-hook".into(),
            "agent".into(),
            None,
        )?;
        for _ in 0..30 {
            if !sub_events.lock().unwrap().is_empty() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        tokio::time::sleep(Duration::from_millis(150)).await;
        assert!(
            !capture_file.exists(),
            "agent-attributed plugin property write after human pad write must remain suppressed"
        );
        assert_eq!(
            sub_events.lock().unwrap().len(),
            1,
            "property-changing plugin write should notify PluginHookSubscriber"
        );

        // 3. Human property write fires user hook normally.
        peer.invoke_plugin_note_action(
            "/notes/trigger".into(),
            "mosaico".into(),
            "set_enabled".into(),
            r#"{"enabled":true}"#.into(),
            "Pablo".into(),
            "human".into(),
            None,
        )?;
        let raw = wait_for_test_lines(&capture_file, 1).await?;
        let first_line = raw
            .lines()
            .find(|l| !l.trim().is_empty())
            .expect("captured payload line");
        let payload: Value = serde_json::from_str(first_line)?;
        assert_eq!(payload["event"], "note.updated");
        assert_eq!(payload["frontmatter"]["mosaico"], "true");

        let _ = stop_tx.send(true);
        let _ = handle.await;
        Ok(())
    }

    #[tokio::test]
    async fn plugin_property_writes_coalesce_and_fire_with_same_batch_catalog_change() -> Result<()>
    {
        use notes_peer::spiti_plugin_api::{PluginError, PluginHookContext, PluginHookSubscriber};
        use std::sync::Mutex as StdMutex;

        struct RecordingSub {
            events: Arc<StdMutex<Vec<(String, String)>>>,
        }
        impl PluginHookSubscriber for RecordingSub {
            fn subscriber_id(&self) -> &'static str {
                "recorder"
            }
            fn on_note_event(&self, ctx: &PluginHookContext) -> Result<(), PluginError> {
                self.events
                    .lock()
                    .unwrap()
                    .push((ctx.logical_path.clone(), ctx.properties_json.clone()));
                Ok(())
            }
        }

        let dir = tempfile::TempDir::new()?;
        let state_path = dir.path().join("state.loro");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;
        let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);
        let group_id = peer
            .group_id()?
            .as_deref()
            .and_then(|s| Uuid::parse_str(s).ok())
            .unwrap_or_else(Uuid::new_v4);

        peer.save_note("notes/burst.md".into(), "# Burst\n".into())?;
        peer.save_note("notes/existing.md".into(), "# Existing\n".into())?;

        let capture_file = dir.path().join("captured.jsonl");
        let script = dir.path().join("capture.sh");
        write_executable(
            &script,
            &format!(
                "#!/bin/sh\ncat >> '{}'\necho >> '{}'\n",
                capture_file.display(),
                capture_file.display()
            ),
        )?;

        let mut hook = sample_hook("batch-hook", vec![script.to_string_lossy().into_owned()]);
        hook.paths = vec!["notes/existing.md".to_owned()];
        hook.frontmatter.clear();
        hook.events = vec![HookEvent::NoteUpdated];
        hook.ignore_local = false;
        hook.ignore_agent_edits = false;
        hook.debounce_secs = 0;

        let sub_events = Arc::new(StdMutex::new(Vec::<(String, String)>::new()));
        let subscribers: Vec<(String, Arc<dyn PluginHookSubscriber>)> = vec![(
            "recorder".to_string(),
            Arc::new(RecordingSub {
                events: Arc::clone(&sub_events),
            }),
        )];

        let (_active_tx, active_rx) = watch::channel(Arc::new(ActiveHookSnapshot {
            revision: String::new(),
            hooks_enabled: true,
            hooks: vec![hook],
            sources: HashMap::new(),
        }));
        let log_file = dir.path().join("hooks.log.jsonl");
        let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_file)));
        let (stop_tx, stop_rx) = watch::channel(false);
        let handle = spawn_group_hook_watcher_inner(
            group_id,
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            active_rx,
            log_file,
            error_store,
            Arc::new(Semaphore::new(4)),
            new_ui_command_bridge_slot(),
            stop_rx,
            None,
            Some(subscribers),
        );
        tokio::task::yield_now().await;
        tokio::time::sleep(Duration::from_millis(50)).await;

        // 1. Burst of rapid plugin property writes on /notes/burst coalesces to a single delivery.
        for agent in ["agent-1", "agent-2", "agent-3", "agent-final"] {
            peer.invoke_plugin_note_action(
                "/notes/burst".into(),
                "mosaico".into(),
                "set_agent".into(),
                format!(r#"{{"agent":"{agent}"}}"#),
                "Pablo".into(),
                "human".into(),
                None,
            )?;
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        for _ in 0..30 {
            if !sub_events.lock().unwrap().is_empty() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        tokio::time::sleep(Duration::from_millis(200)).await;
        let burst_events = sub_events.lock().unwrap().clone();
        assert_eq!(
            burst_events.len(),
            1,
            "rapid burst of plugin property writes must coalesce into 1 subscriber delivery: {burst_events:?}"
        );
        assert_eq!(burst_events[0].0, "/notes/burst");
        let burst_props: Value = serde_json::from_str(&burst_events[0].1)?;
        assert_eq!(burst_props["mosaico-agent"], "agent-final");

        // 2. CATALOG_ROOM + plugin/<existing> arriving in the same RoomDelta::Rooms batch
        // must NOT overwrite known_plugin_props for already-published /notes/existing before diffing.
        sub_events.lock().unwrap().clear();
        peer.save_note("notes/unrelated-new.md".into(), "# Unrelated\n".into())?;
        peer.invoke_plugin_note_action(
            "/notes/existing".into(),
            "mosaico".into(),
            "set_enabled".into(),
            r#"{"enabled":true}"#.into(),
            "Pablo".into(),
            "human".into(),
            None,
        )?;

        let raw = wait_for_test_lines(&capture_file, 1).await?;
        let first_line = raw
            .lines()
            .find(|l| !l.trim().is_empty())
            .expect("captured payload line");
        let hook_payload: Value = serde_json::from_str(first_line)?;
        assert_eq!(hook_payload["event"], "note.updated");
        assert_eq!(hook_payload["frontmatter"]["mosaico"], "true");

        for _ in 0..30 {
            let guard = sub_events.lock().unwrap();
            if guard.iter().any(|(path, _)| path == "/notes/existing") {
                break;
            }
            drop(guard);
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        let batch_sub_events = sub_events.lock().unwrap().clone();
        let existing_sub = batch_sub_events
            .iter()
            .find(|(path, _)| path == "/notes/existing")
            .expect("PluginHookSubscriber must fire for /notes/existing when CATALOG_ROOM + plugin/<uuid> arrive in same batch");
        let existing_props: Value = serde_json::from_str(&existing_sub.1)?;
        assert_eq!(existing_props["mosaico"], "true");

        let _ = stop_tx.send(true);
        let _ = handle.await;
        Ok(())
    }

    #[tokio::test]
    async fn full_sync_and_active_reload_preserve_plugin_subscribers_and_surviving_hooks()
    -> Result<()> {
        use notes_peer::spiti_plugin_api::{PluginError, PluginHookContext, PluginHookSubscriber};
        use std::sync::Mutex as StdMutex;

        struct RecordingSub {
            events: Arc<StdMutex<Vec<(String, String)>>>,
        }
        impl PluginHookSubscriber for RecordingSub {
            fn subscriber_id(&self) -> &'static str {
                "recorder"
            }
            fn on_note_event(&self, ctx: &PluginHookContext) -> Result<(), PluginError> {
                self.events
                    .lock()
                    .unwrap()
                    .push((ctx.logical_path.clone(), ctx.properties_json.clone()));
                Ok(())
            }
        }

        let dir = tempfile::TempDir::new()?;
        let state_path = dir.path().join("state.loro");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;
        let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);
        let group_id = peer
            .group_id()?
            .as_deref()
            .and_then(|s| Uuid::parse_str(s).ok())
            .unwrap_or_else(Uuid::new_v4);

        peer.save_note("notes/target.md".into(), "# Target\n".into())?;
        peer.save_note("notes/noise.md".into(), "# Noise\n".into())?;

        let keep_file = dir.path().join("keep.jsonl");
        let drop_file = dir.path().join("drop.jsonl");
        let keep_script = dir.path().join("keep.sh");
        let drop_script = dir.path().join("drop.sh");
        write_executable(
            &keep_script,
            &format!(
                "#!/bin/sh\ncat >> '{}'\necho >> '{}'\n",
                keep_file.display(),
                keep_file.display()
            ),
        )?;
        write_executable(
            &drop_script,
            &format!(
                "#!/bin/sh\ncat >> '{}'\necho >> '{}'\n",
                drop_file.display(),
                drop_file.display()
            ),
        )?;

        let mut keep_hook = sample_hook("keep", vec![keep_script.to_string_lossy().into_owned()]);
        keep_hook.paths = vec!["notes/target.md".to_owned()];
        keep_hook.frontmatter.clear();
        keep_hook.events = vec![HookEvent::NoteUpdated];
        keep_hook.ignore_local = false;
        keep_hook.ignore_agent_edits = false;
        keep_hook.debounce_secs = 1;

        let mut drop_hook = sample_hook("drop", vec![drop_script.to_string_lossy().into_owned()]);
        drop_hook.paths = vec!["notes/target.md".to_owned()];
        drop_hook.frontmatter.clear();
        drop_hook.events = vec![HookEvent::NoteUpdated];
        drop_hook.ignore_local = false;
        drop_hook.ignore_agent_edits = false;
        drop_hook.debounce_secs = 1;

        let sub_events = Arc::new(StdMutex::new(Vec::<(String, String)>::new()));
        let subscribers: Vec<(String, Arc<dyn PluginHookSubscriber>)> = vec![(
            "recorder".to_string(),
            Arc::new(RecordingSub {
                events: Arc::clone(&sub_events),
            }),
        )];

        let (active_tx, active_rx) = watch::channel(Arc::new(ActiveHookSnapshot {
            revision: "v1".into(),
            hooks_enabled: true,
            hooks: vec![keep_hook.clone(), drop_hook],
            sources: HashMap::new(),
        }));
        let log_file = dir.path().join("hooks.log.jsonl");
        let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_file)));
        let (stop_tx, stop_rx) = watch::channel(false);
        let handle = spawn_group_hook_watcher_inner(
            group_id,
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            active_rx,
            log_file,
            error_store,
            Arc::new(Semaphore::new(4)),
            new_ui_command_bridge_slot(),
            stop_rx,
            None,
            Some(subscribers),
        );
        tokio::task::yield_now().await;
        tokio::time::sleep(Duration::from_millis(50)).await;

        // 1. Trigger an edit and reload active_rx while both pending queues are armed:
        //    insert a new hook at index 0, shift "keep" to index 1, and drop "drop".
        peer.save_note("notes/target.md".into(), "# Target v2\n".into())?;
        tokio::time::sleep(Duration::from_millis(80)).await;

        let mut dummy_first = sample_hook("new-first", vec!["/usr/bin/true".into()]);
        dummy_first.paths = vec!["notes/never-match.md".to_owned()];
        dummy_first.frontmatter.clear();
        active_tx.send(Arc::new(ActiveHookSnapshot {
            revision: "v2".into(),
            hooks_enabled: true,
            hooks: vec![dummy_first, keep_hook],
            sources: HashMap::new(),
        }))?;

        // PluginHookSubscriber must remain untouched by active_rx reload and fire.
        for _ in 0..30 {
            if !sub_events.lock().unwrap().is_empty() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert!(
            sub_events
                .lock()
                .unwrap()
                .iter()
                .any(|(p, _)| p == "/notes/target"),
            "pending_plugin_subscribers must survive active_rx reload"
        );

        // Surviving hook "keep" (remapped from index 0 to index 1) must still fire; "drop" must not.
        let keep_raw = wait_for_test_lines(&keep_file, 1).await?;
        let keep_count = keep_raw.lines().filter(|l| !l.trim().is_empty()).count();
        assert_eq!(keep_count, 1);
        assert!(
            !drop_file.exists(),
            "removed hook must not fire after active_rx reload"
        );

        // 2. Overflow RoomChangeLog (>256 saves) together with a plugin property update on
        //    existing note /notes/target so RoomDelta::FullSync detects and enqueues it.
        sub_events.lock().unwrap().clear();
        peer.invoke_plugin_note_action(
            "/notes/target".into(),
            "mosaico".into(),
            "set_enabled".into(),
            r#"{"enabled":true}"#.into(),
            "Pablo".into(),
            "human".into(),
            None,
        )?;
        let noise_id = ws.with_checkpoint(|store, _| {
            let catalog = store.file_catalog()?;
            let wp = catalog
                .resolver()
                .resolve_existing(&LogicalPath::parse("/notes/noise")?)
                .expect("noise note must exist");
            Ok(catalog.winning_claim_at(&wp).unwrap().document)
        })?;
        ws.with_checkpoint(|store, _| {
            let noise_room = format!("note/{noise_id}");
            for i in 0..270 {
                let cp = store.load(&noise_room)?;
                cp.document
                    .get_text("content")
                    .update(&format!("# Noise {i}\n"), Default::default())?;
                cp.document.commit();
                store.save(&noise_room, &cp)?;
            }
            Ok(())
        })?;

        for _ in 0..40 {
            let guard = sub_events.lock().unwrap();
            if guard.iter().any(|(p, _)| p == "/notes/target") {
                break;
            }
            drop(guard);
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        let full_sync_events = sub_events.lock().unwrap().clone();
        let target_event = full_sync_events
            .iter()
            .find(|(p, _)| p == "/notes/target")
            .expect(
                "RoomDelta::FullSync must enqueue existing note with changed plugin properties",
            );
        let props: Value = serde_json::from_str(&target_event.1)?;
        assert_eq!(props["mosaico"], "true");

        let _ = stop_tx.send(true);
        let _ = handle.await;
        Ok(())
    }

    #[test]
    fn enqueue_plugin_subscriber_caps_deadline_at_max_wait() {
        let mut pending = HashMap::new();
        let uuid = Uuid::new_v4();
        let t0 = tokio::time::Instant::now();

        enqueue_plugin_subscriber(&mut pending, uuid, t0, false);
        assert_eq!(pending[&uuid].first_seen, t0);
        assert_eq!(pending[&uuid].deadline, t0 + PLUGIN_SUBSCRIBER_DEBOUNCE);
        assert!(!pending[&uuid].saw_remote);

        let t1 = t0 + Duration::from_millis(200);
        enqueue_plugin_subscriber(&mut pending, uuid, t1, true);
        assert_eq!(pending[&uuid].first_seen, t0);
        assert_eq!(pending[&uuid].deadline, t1 + PLUGIN_SUBSCRIBER_DEBOUNCE);
        assert!(pending[&uuid].saw_remote);

        let t2 = t0 + Duration::from_millis(900);
        enqueue_plugin_subscriber(&mut pending, uuid, t2, false);
        assert_eq!(pending[&uuid].first_seen, t0);
        assert_eq!(
            pending[&uuid].deadline,
            t0 + PLUGIN_SUBSCRIBER_MAX_WAIT,
            "deadline must be capped at first_seen + 1000ms"
        );
        assert!(
            pending[&uuid].saw_remote,
            "saw_remote must stay sticky across coalesced enqueues"
        );
    }

    #[tokio::test]
    async fn human_pad_write_inside_debounce_window_does_not_defeat_ignore_agent_edits()
    -> Result<()> {
        use notes_peer::spiti_plugin_api::PluginNoteStore;

        let dir = tempfile::TempDir::new()?;
        let state_path = dir.path().join("state.loro");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;
        let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);
        let group_id = peer
            .group_id()?
            .as_deref()
            .and_then(|s| Uuid::parse_str(s).ok())
            .unwrap_or_else(Uuid::new_v4);

        peer.save_note(
            "notes/task.md".into(),
            "---\nstatus: planning\n---\n# Task\n\nInitial body.\n".into(),
        )?;
        let note_id = ws.with_checkpoint(|store, _| {
            let catalog = store.file_catalog()?;
            let wp = catalog
                .resolver()
                .resolve_existing(&LogicalPath::parse("/notes/task")?)
                .expect("task note must exist");
            Ok(catalog.winning_claim_at(&wp).unwrap().document)
        })?;

        let capture_file = dir.path().join("captured.jsonl");
        let script = dir.path().join("capture.sh");
        write_executable(
            &script,
            &format!(
                "#!/bin/sh\ncat >> '{}'\necho >> '{}'\n",
                capture_file.display(),
                capture_file.display()
            ),
        )?;

        let mut hook = sample_hook(
            "debounce-agent-guard",
            vec![script.to_string_lossy().into()],
        );
        hook.paths = vec!["notes/task.md".to_owned()];
        hook.frontmatter.clear();
        hook.events = vec![HookEvent::NoteUpdated];
        hook.ignore_local = false;
        hook.ignore_agent_edits = true;
        hook.debounce_secs = 1;

        let log_file = dir.path().join("hooks.log.jsonl");
        let (stop_tx, stop_rx) = watch::channel(false);
        let handle = spawn_group_hook_watcher(
            group_id,
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            vec![hook],
            log_file,
            Arc::new(Semaphore::new(4)),
            stop_rx,
        );
        tokio::task::yield_now().await;
        tokio::time::sleep(Duration::from_millis(50)).await;

        // Repro 1: Agent edits frontmatter in note/<uuid>, then 150ms later (inside the 1s
        // debounce window) a human writes a non-property `pad` annotation.
        ws.with_checkpoint(|store, _| {
            let note_room = format!("note/{note_id}");
            let cp = store.load(&note_room)?;
            cp.document.get_text("content").update(
                "---\nstatus: in-progress\n---\n# Task\n\nInitial body.\n",
                Default::default(),
            )?;
            cp.document
                .set_next_commit_message("agent-session: agent-bot-1");
            cp.document.commit();
            store.save(&note_room, &cp)?;
            Ok(())
        })?;
        tokio::time::sleep(Duration::from_millis(150)).await;
        notes_peer::plugins::note_data::LoroPluginNoteStore::new(
            ws.store_mutex(),
            note_id,
            "/notes/task".to_owned(),
        )
        .upsert_entry("pad", "thread-1", r#"{"body":"Looks good"}"#)?;

        tokio::time::sleep(Duration::from_millis(1400)).await;
        assert!(
            !capture_file.exists(),
            "human non-property pad write inside debounce window must not cause agent frontmatter edit to fire"
        );

        // Repro 2: Agent writes a plugin property (`mosaico.set_agent`), then 150ms later
        // (inside the 1s debounce window) a human writes another non-property `pad` annotation.
        peer.invoke_plugin_note_action(
            "/notes/task".into(),
            "mosaico".into(),
            "set_agent".into(),
            r#"{"agent":"lumen-815-agy"}"#.into(),
            "mosaico-hook".into(),
            "agent".into(),
            None,
        )?;
        tokio::time::sleep(Duration::from_millis(150)).await;
        notes_peer::plugins::note_data::LoroPluginNoteStore::new(
            ws.store_mutex(),
            note_id,
            "/notes/task".to_owned(),
        )
        .upsert_entry("pad", "thread-2", r#"{"body":"Second review note"}"#)?;

        tokio::time::sleep(Duration::from_millis(1400)).await;
        assert!(
            !capture_file.exists(),
            "human non-property pad write inside debounce window must not cause agent plugin property write to fire"
        );

        // Control: Human sets a plugin property, then 150ms later an agent updates another
        // plugin property inside the same debounce window -> hook MUST still fire!
        peer.invoke_plugin_note_action(
            "/notes/task".into(),
            "mosaico".into(),
            "set_enabled".into(),
            r#"{"enabled":true}"#.into(),
            "Pablo".into(),
            "human".into(),
            None,
        )?;
        tokio::time::sleep(Duration::from_millis(150)).await;
        peer.invoke_plugin_note_action(
            "/notes/task".into(),
            "mosaico".into(),
            "set_agent".into(),
            r#"{"agent":"agent-followup"}"#.into(),
            "mosaico-hook".into(),
            "agent".into(),
            None,
        )?;

        let raw = wait_for_test_lines(&capture_file, 1).await?;
        let first_line = raw
            .lines()
            .find(|l| !l.trim().is_empty())
            .expect("captured payload line");
        let payload: Value = serde_json::from_str(first_line)?;
        assert_eq!(payload["event"], "note.updated");
        assert_eq!(payload["frontmatter"]["mosaico"], "true");
        assert!(payload["agent_session_id"].is_null());

        let _ = stop_tx.send(true);
        let _ = handle.await;
        Ok(())
    }

    #[tokio::test]
    async fn adv_repro_6_mark_note_saved_on_draft_causes_publish_draft_to_emit_note_saved_instead_of_note_created()
    -> Result<()> {
        let dir = tempfile::TempDir::new()?;
        let state_path = dir.path().join("state.loro");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;
        let store = Arc::new(std::sync::Mutex::new(
            notes_peer::checkpoint::CheckpointStore::open(&state_path)?,
        ));
        let root = Arc::new(notes_peer::markdown::MarkdownRoot::open(&md_dir)?);
        let ws = Arc::new(FolderWorkspace::from_shared_store(
            Arc::clone(&store),
            &state_path,
            &md_dir,
        )?);
        let peer = Arc::new(LocalNotes::from_store_with_folder(store, Some(root))?);
        peer.create_group("Draft Save Hook".into(), "Alex".into(), true)?;
        let group_id = Uuid::parse_str(&peer.group_id()?.unwrap())?;

        let payloads_file = dir.path().join("draft_publish_payloads.jsonl");
        let hook_script = dir.path().join("capture.sh");
        write_executable(
            &hook_script,
            &format!(
                "#!/bin/sh\ntr -d '\\n' >> '{p}'\nprintf '\\n' >> '{p}'\n",
                p = payloads_file.display()
            ),
        )?;

        let mut hook = sample_hook(
            "create-and-save",
            vec![hook_script.to_string_lossy().into()],
        );
        hook.events = vec![HookEvent::NoteCreated, HookEvent::NoteSaved];
        hook.paths = vec!["projects/**/*.md".to_owned()];
        hook.frontmatter.clear();
        hook.ignore_local = false;
        hook.debounce_secs = 0;

        let log_file = dir.path().join("hooks.log.jsonl");
        let (stop_tx, stop_rx) = watch::channel(false);
        let handle = spawn_group_hook_watcher(
            group_id,
            Arc::new(RwLock::new(Some("Personal".into()))),
            md_dir.clone(),
            ws.clone(),
            peer.clone(),
            vec![hook],
            log_file.clone(),
            Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
            stop_rx,
        );

        let draft = peer.create_draft(
            "projects".into(),
            Some("projects/draft.md".into()),
            "draft".into(),
            "# My Draft\n".into(),
        )?;
        // User hits Cmd+S while note is still an unpublished draft.
        peer.mark_note_saved(draft.path.clone())?;
        tokio::time::sleep(Duration::from_millis(200)).await;
        assert!(
            !payloads_file.exists(),
            "hook must not fire while draft is unpublished"
        );

        // Now publish the draft on the folder-backed workspace without bumping last_saved_ms.
        peer.publish_draft(draft.path, Some("published-note".into()))?;
        let raw = wait_for_test_lines(&payloads_file, 1).await?;
        tokio::time::sleep(Duration::from_millis(200)).await;
        let _ = stop_tx.send(true);
        let _ = handle.await;

        let all_events: Vec<String> = fs::read_to_string(&payloads_file)?
            .lines()
            .filter(|l| !l.trim().is_empty())
            .map(|l| {
                let v: Value = serde_json::from_str(l).unwrap();
                v["event"].as_str().unwrap_or("").to_owned()
            })
            .collect();
        let _ = raw;
        assert_eq!(
            all_events,
            vec!["note.created".to_string()],
            "publish_draft emitted wrong hook event(s) after mark_note_saved on draft: {all_events:?}"
        );
        Ok(())
    }

    #[test]
    fn adv_repro_7b_write_live_note_collides_with_draft_and_hides_it_from_editor_snapshot()
    -> Result<()> {
        let dir = tempfile::TempDir::new()?;
        let state_path = dir.path().join("state.loro");
        let md_dir = dir.path().join("markdown");
        fs::create_dir_all(&md_dir)?;
        let ws = Arc::new(FolderWorkspace::open(&state_path, &md_dir)?);
        let peer = Arc::new(ws.peer()?);

        let draft = peer.create_draft(
            "inbox".into(),
            Some("inbox/plan.md".into()),
            "plan".into(),
            "# My Draft\n".into(),
        )?;

        ws.write_live_note(
            &WorkspacePath::parse("inbox/plan.md")?,
            "# CLI Note\n",
            None,
        )?;

        let snap = peer.local_editor_snapshot()?;
        let draft_still_visible = snap
            .notes
            .iter()
            .any(|n| n.note_id == draft.note_id && n.is_draft);
        assert!(
            draft_still_visible,
            "write_live_note collided with draft {} and VANISHED it from local_editor_snapshot()! snapshot notes={:?}",
            draft.note_id,
            snap.notes
                .iter()
                .map(|n| (&n.path, &n.note_id, n.is_draft))
                .collect::<Vec<_>>()
        );
        Ok(())
    }
}

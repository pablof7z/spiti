use std::{
    collections::{HashMap, HashSet},
    sync::{Arc, Mutex},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use anyhow::{Result, ensure};
use notes_peer::{
    LocalNotes,
    checkpoint::FileProjection,
    history::format_agent_session_message,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use uuid::Uuid;

use crate::{
    cli_path::{display_path_without_catalog, resolve_for_write_checked},
    force::{ForceFlags, ForceOption},
    workspace_peer::FolderWorkspace,
};

pub const MAX_NOTE_BYTES: usize = 8 * 1024 * 1024;
const MAX_TOTAL_PACE_MS: u64 = 1_500;
const DEFAULT_STEP_PACE_MS: u64 = 50;

#[derive(Clone, Debug, Eq, PartialEq, Deserialize, Serialize)]
pub struct EditSession {
    pub id: String,
    #[serde(default)]
    pub title: Option<String>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct EditBase {
    pub sha256: String,
    pub text: String,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct EditAfter {
    pub text: String,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct EditItem {
    pub id: String,
    pub path: String,
    pub base: Option<EditBase>,
    pub after: Option<EditAfter>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct EditRequest {
    pub version: u32,
    pub id: String,
    #[serde(default)]
    pub session: Option<EditSession>,
    #[serde(default)]
    pub force: Vec<ForceOption>,
    pub edits: Vec<EditItem>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct EditResult {
    pub id: String,
    pub path: String,
    pub status: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub sha256: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub change_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub current_sha256: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub current_text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub conflict_summary: Option<String>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct EditResponse {
    pub version: u32,
    pub id: String,
    pub results: Vec<EditResult>,
}

#[derive(Default)]
pub struct PathLocks {
    locks: Mutex<HashMap<String, Arc<tokio::sync::Mutex<()>>>>,
}

impl PathLocks {
    pub fn for_path(&self, key: &str) -> Arc<tokio::sync::Mutex<()>> {
        let mut map = self.locks.lock().expect("path lock table");
        map.entry(key.to_owned())
            .or_insert_with(|| Arc::new(tokio::sync::Mutex::new(())))
            .clone()
    }
}

struct PresenceGuard<'a> {
    peer: &'a LocalNotes,
}

impl<'a> PresenceGuard<'a> {
    fn start(peer: &'a LocalNotes, path: &str, display_name: &str, offset: u32) -> Self {
        peer.set_open_note(
            Some(path.to_owned()),
            display_name.to_owned(),
            true,
            Some(offset),
            Some(offset),
        );
        Self { peer }
    }

    fn move_cursor(&self, start: u32, end: u32) {
        self.peer.update_presence_selection(Some(start), Some(end));
    }
}

impl Drop for PresenceGuard<'_> {
    fn drop(&mut self) {
        self.peer
            .set_open_note(None, String::new(), false, None, None);
    }
}

pub fn sha256_hex(text: &str) -> String {
    let digest = Sha256::digest(text.as_bytes());
    let mut out = String::with_capacity(64);
    for byte in digest {
        use std::fmt::Write;
        let _ = write!(&mut out, "{byte:02x}");
    }
    out
}

/// Detects top-level `lock: true` in closed leading YAML frontmatter (`--- ... ---`).
pub fn has_frontmatter_lock(markdown: &str) -> bool {
    let trimmed = markdown.strip_prefix('\u{feff}').unwrap_or(markdown);
    let mut lines = trimmed.lines();
    let Some(first) = lines.next() else {
        return false;
    };
    if first.trim() != "---" {
        return false;
    }
    let mut found_lock = false;
    for line in lines {
        let t = line.trim();
        if t == "---" || t == "..." {
            return found_lock;
        }
        // Only match top-level YAML keys (no leading indentation).
        if line.starts_with(' ') || line.starts_with('\t') {
            continue;
        }
        if let Some((key, raw_value)) = line.split_once(':')
            && is_lock_key(key.trim())
        {
            let value = raw_value
                .split('#')
                .next()
                .unwrap_or("")
                .trim()
                .trim_matches(|c| c == '"' || c == '\'');
            found_lock |= value.eq_ignore_ascii_case("true");
        }
    }
    false
}

fn is_lock_key(key: &str) -> bool {
    if key.starts_with('"') {
        return serde_json::from_str::<String>(key)
            .is_ok_and(|key| crate::frontmatter::normalized_key(&key) == "lock");
    }
    key.trim_matches('\'').eq_ignore_ascii_case("lock")
}

#[derive(Debug, Eq, PartialEq)]
pub enum MergeOutcome {
    Applied(String),
    Merged(String),
    Conflict(String),
}

#[derive(Clone, Debug, Eq, PartialEq)]
struct LineEdit {
    start: usize,
    end: usize,
    replacement: Vec<String>,
}

fn split_keep_lines(text: &str) -> Vec<String> {
    if text.is_empty() {
        return Vec::new();
    }
    text.split_inclusive('\n').map(str::to_owned).collect()
}

/// Computes minimal line-level edits transforming `base` into `target`.
fn diff_lines(base: &[String], target: &[String]) -> Vec<LineEdit> {
    let n = base.len();
    let m = target.len();
    let mut prefix = 0;
    while prefix < n && prefix < m && base[prefix] == target[prefix] {
        prefix += 1;
    }
    let mut suffix = 0;
    while suffix + prefix < n
        && suffix + prefix < m
        && base[n - 1 - suffix] == target[m - 1 - suffix]
    {
        suffix += 1;
    }
    let base_mid = &base[prefix..n - suffix];
    let target_mid = &target[prefix..m - suffix];
    if base_mid.is_empty() && target_mid.is_empty() {
        return Vec::new();
    }
    if base_mid.is_empty() || target_mid.is_empty() || base_mid.len() * target_mid.len() > 250_000 {
        return vec![LineEdit {
            start: prefix,
            end: n - suffix,
            replacement: target_mid.to_vec(),
        }];
    }

    // LCS DP table on the differing middle slice.
    let bm = base_mid.len();
    let tm = target_mid.len();
    let mut dp = vec![vec![0u32; tm + 1]; bm + 1];
    for i in (0..bm).rev() {
        for j in (0..tm).rev() {
            dp[i][j] = if base_mid[i] == target_mid[j] {
                dp[i + 1][j + 1] + 1
            } else {
                dp[i + 1][j].max(dp[i][j + 1])
            };
        }
    }

    let mut edits = Vec::new();
    let mut i = 0;
    let mut j = 0;
    while i < bm || j < tm {
        if i < bm && j < tm && base_mid[i] == target_mid[j] {
            i += 1;
            j += 1;
            continue;
        }
        let edit_start = prefix + i;
        let mut replacement = Vec::new();
        while i < bm || j < tm {
            if i < bm && j < tm && base_mid[i] == target_mid[j] {
                break;
            }
            if i < bm && (j == tm || dp[i + 1][j] >= dp[i][j + 1]) {
                i += 1;
            } else {
                replacement.push(target_mid[j].clone());
                j += 1;
            }
        }
        edits.push(LineEdit {
            start: edit_start,
            end: prefix + i,
            replacement,
        });
    }
    edits
}

/// Performs a line-level 3-way merge of `base -> after` against `base -> current`.
pub fn three_way_merge(base: &str, current: &str, after: &str) -> MergeOutcome {
    if current == base {
        return MergeOutcome::Applied(after.to_owned());
    }
    if after == current {
        return MergeOutcome::Applied(current.to_owned());
    }
    if after == base {
        return MergeOutcome::Merged(current.to_owned());
    }

    let base_lines = split_keep_lines(base);
    let curr_lines = split_keep_lines(current);
    let after_lines = split_keep_lines(after);

    let curr_edits = diff_lines(&base_lines, &curr_lines);
    let after_edits = diff_lines(&base_lines, &after_lines);

    // Check pairwise overlap between human (`curr_edits`) and agent (`after_edits`).
    for ce in &curr_edits {
        for ae in &after_edits {
            let overlaps = if ce.start == ce.end && ae.start == ae.end {
                ce.start == ae.start
            } else if ce.start == ce.end {
                ce.start >= ae.start && ce.start <= ae.end
            } else if ae.start == ae.end {
                ae.start >= ce.start && ae.start <= ce.end
            } else {
                ce.start < ae.end && ae.start < ce.end
            };
            if overlaps && ce != ae {
                return MergeOutcome::Conflict(format!(
                    "overlapping edit near line {}",
                    ce.start.min(ae.start) + 1
                ));
            }
        }
    }

    // Merge non-overlapping edits sorted by base start index.
    let mut combined: Vec<LineEdit> = Vec::with_capacity(curr_edits.len() + after_edits.len());
    for ce in curr_edits {
        combined.push(ce);
    }
    for ae in after_edits {
        if !combined.contains(&ae) {
            combined.push(ae);
        }
    }
    combined.sort_by_key(|e| (e.start, e.end));

    let mut merged = String::new();
    let mut cursor = 0usize;
    for edit in combined {
        if edit.start > cursor {
            for line in &base_lines[cursor..edit.start] {
                merged.push_str(line);
            }
        }
        for line in &edit.replacement {
            merged.push_str(line);
        }
        cursor = edit.end;
    }
    if cursor < base_lines.len() {
        for line in &base_lines[cursor..] {
            merged.push_str(line);
        }
    }
    MergeOutcome::Merged(merged)
}

fn validate_request(request: &EditRequest) -> Result<()> {
    ensure!(
        request.version == 1,
        "unsupported edit request version {}",
        request.version
    );
    ensure!(!request.id.trim().is_empty(), "edit request id is required");
    let mut ids = HashSet::new();
    for edit in &request.edits {
        ensure!(
            !edit.id.trim().is_empty() && ids.insert(edit.id.as_str()),
            "edit ids must be non-empty and unique"
        );
        ensure!(
            edit.base.is_some() || edit.after.is_some(),
            "edit {:?} cannot have both base and after null",
            edit.id
        );
        if let Some(base) = &edit.base {
            ensure!(
                base.text.len() <= MAX_NOTE_BYTES,
                "edit {:?} base exceeds note size limit",
                edit.id
            );
            ensure!(
                base.sha256.len() == 64
                    && sha256_hex(&base.text) == base.sha256.to_ascii_lowercase(),
                "edit {:?} base sha256 does not match base text",
                edit.id
            );
        }
        if let Some(after) = &edit.after {
            ensure!(
                after.text.len() <= MAX_NOTE_BYTES,
                "edit {:?} after exceeds note size limit",
                edit.id
            );
        }
    }
    Ok(())
}

fn presence_display_name(session: Option<&EditSession>) -> String {
    let title = session
        .and_then(|s| s.title.as_deref())
        .map(str::trim)
        .filter(|t| !t.is_empty());
    match title {
        Some(title) => {
            let clean: String = title.chars().filter(|c| !c.is_control()).take(48).collect();
            if clean.is_empty() {
                "Agent".to_owned()
            } else {
                format!("Agent · {clean}")
            }
        }
        None => "Agent".to_owned(),
    }
}

fn utf16_len(text: &str) -> u32 {
    text.encode_utf16().count().min(u32::MAX as usize) as u32
}

/// Computes progressive intermediate snapshots between `from` and `to` so open Spiti+
/// editors see the agent's cursor move and edits appear live in readable line chunks.
fn build_typing_steps(from: &str, to: &str) -> Vec<(String, u32)> {
    if from == to {
        return Vec::new();
    }
    let old_lines = split_keep_lines(from);
    let new_lines = split_keep_lines(to);
    let edits = diff_lines(&old_lines, &new_lines);
    if edits.is_empty() {
        return vec![(to.to_owned(), utf16_len(to))];
    }

    // Build progressive snapshots per changed hunk (chunking large inserts into <= 16 bursts).
    let mut steps: Vec<(String, u32)> = Vec::new();
    let mut current_lines = old_lines;
    let mut offset_delta: isize = 0;

    for edit in edits {
        let start = (edit.start as isize + offset_delta).max(0) as usize;
        let end = (edit.end as isize + offset_delta).max(start as isize) as usize;
        let prefix_utf16: u32 = current_lines[..start].iter().map(|l| utf16_len(l)).sum();

        // Remove replaced lines first if any, then insert new lines in bursts.
        current_lines.splice(start..end, std::iter::empty());
        if edit.replacement.is_empty() {
            steps.push((current_lines.concat(), prefix_utf16));
        } else {
            let total = edit.replacement.len();
            let chunk_size = total.div_ceil(12).max(1);
            let mut inserted = 0usize;
            let mut cursor_utf16 = prefix_utf16;
            while inserted < total {
                let take = (inserted + chunk_size).min(total);
                let slice = &edit.replacement[inserted..take];
                for line in slice {
                    cursor_utf16 = cursor_utf16.saturating_add(utf16_len(line));
                }
                current_lines.splice(
                    (start + inserted)..(start + inserted),
                    slice.iter().cloned(),
                );
                inserted = take;
                steps.push((current_lines.concat(), cursor_utf16));
            }
        }
        offset_delta += edit.replacement.len() as isize - (edit.end - edit.start) as isize;
    }

    if steps.last().map(|(t, _)| t.as_str()) != Some(to) {
        steps.push((to.to_owned(), utf16_len(to)));
    }
    steps
}

pub async fn apply_edit_request(
    workspace: &FolderWorkspace,
    peer: &LocalNotes,
    path_locks: &PathLocks,
    request: EditRequest,
    step_pace_ms: Option<u64>,
) -> Result<EditResponse> {
    validate_request(&request)?;
    let display_name = presence_display_name(request.session.as_ref());
    let commit_message = request
        .session
        .as_ref()
        .map(|s| format_agent_session_message(&s.id, s.title.as_deref()));

    let force_flags = ForceFlags::from_slice(&request.force);
    let mut results = Vec::with_capacity(request.edits.len());
    for edit in request.edits {
        let resolver = workspace.load_path_resolver()?;
        let (logical_path, resolved) =
            match resolve_for_write_checked(&edit.path, &resolver, &force_flags) {
                Ok(pair) => pair,
                Err(err) => {
                    let receipt_path = notes_peer::logical_path::LogicalPath::parse(&edit.path)
                        .map(|lp| lp.as_str().to_owned())
                        .unwrap_or_else(|_| display_path_without_catalog(&edit.path));
                    results.push(EditResult {
                        id: edit.id,
                        path: receipt_path,
                        status: "forbidden_path".into(),
                        sha256: None,
                        text: None,
                        change_id: None,
                        current_sha256: None,
                        current_text: None,
                        conflict_summary: Some(err.to_string()),
                    });
                    continue;
                }
            };
        let parsed_path = resolved.storage_path().clone();
        let display_path = logical_path.as_str().to_owned();

        let lock = path_locks.for_path(&parsed_path.comparison_key());
        let _guard = lock.lock().await;

        let existing = workspace.read_live_note(&parsed_path)?;

        // Enforce lock: true on existing notes before any edit or delete.
        if let Some((_, ref current_text)) = existing
            && has_frontmatter_lock(current_text)
        {
            results.push(EditResult {
                id: edit.id,
                path: display_path,
                status: "locked".into(),
                sha256: None,
                text: None,
                change_id: None,
                current_sha256: Some(sha256_hex(current_text)),
                current_text: None,
                conflict_summary: None,
            });
            continue;
        }

        match (&edit.base, &edit.after, existing) {
            // Create new note
            (None, Some(_after), Some((_, current_text))) => {
                results.push(EditResult {
                    id: edit.id,
                    path: display_path,
                    status: "already_exists".into(),
                    sha256: None,
                    text: None,
                    change_id: None,
                    current_sha256: Some(sha256_hex(&current_text)),
                    current_text: Some(current_text),
                    conflict_summary: None,
                });
            }
            (None, Some(after), None) => {
                let change_id = commit_live_note_steps(
                    workspace,
                    peer,
                    &parsed_path,
                    "",
                    &after.text,
                    &display_name,
                    commit_message.as_deref(),
                    step_pace_ms,
                )
                .await?;
                results.push(EditResult {
                    id: edit.id,
                    path: display_path,
                    status: "applied".into(),
                    sha256: Some(sha256_hex(&after.text)),
                    text: None,
                    change_id: Some(change_id),
                    current_sha256: None,
                    current_text: None,
                    conflict_summary: None,
                });
            }
            // Delete existing note
            (Some(_), None, None) => {
                results.push(EditResult {
                    id: edit.id,
                    path: display_path,
                    status: "not_found".into(),
                    sha256: None,
                    text: None,
                    change_id: None,
                    current_sha256: None,
                    current_text: None,
                    conflict_summary: None,
                });
            }
            (Some(base), None, Some((_, current_text))) => {
                let current_sha = sha256_hex(&current_text);
                if current_sha != base.sha256.to_ascii_lowercase() {
                    results.push(EditResult {
                        id: edit.id,
                        path: display_path,
                        status: "conflict".into(),
                        sha256: None,
                        text: None,
                        change_id: None,
                        current_sha256: Some(current_sha),
                        current_text: Some(current_text),
                        conflict_summary: Some("note modified since base revision".into()),
                    });
                } else {
                    workspace.delete_live_note(&parsed_path)?;
                    peer.nudge_sync();
                    results.push(EditResult {
                        id: edit.id,
                        path: display_path,
                        status: "applied".into(),
                        sha256: None,
                        text: None,
                        change_id: None,
                        current_sha256: None,
                        current_text: None,
                        conflict_summary: None,
                    });
                }
            }
            // Edit existing note
            (Some(_), Some(_), None) => {
                results.push(EditResult {
                    id: edit.id,
                    path: display_path,
                    status: "not_found".into(),
                    sha256: None,
                    text: None,
                    change_id: None,
                    current_sha256: None,
                    current_text: None,
                    conflict_summary: None,
                });
            }
            (Some(base), Some(after), Some((_, current_text))) => {
                match three_way_merge(&base.text, &current_text, &after.text) {
                    MergeOutcome::Conflict(summary) => {
                        results.push(EditResult {
                            id: edit.id,
                            path: display_path,
                            status: "conflict".into(),
                            sha256: None,
                            text: None,
                            change_id: None,
                            current_sha256: Some(sha256_hex(&current_text)),
                            current_text: Some(current_text),
                            conflict_summary: Some(summary),
                        });
                    }
                    MergeOutcome::Applied(final_text) => {
                        let change_id = commit_live_note_steps(
                            workspace,
                            peer,
                            &parsed_path,
                            &current_text,
                            &final_text,
                            &display_name,
                            commit_message.as_deref(),
                            step_pace_ms,
                        )
                        .await?;
                        results.push(EditResult {
                            id: edit.id,
                            path: display_path,
                            status: "applied".into(),
                            sha256: Some(sha256_hex(&final_text)),
                            text: None,
                            change_id: Some(change_id),
                            current_sha256: None,
                            current_text: None,
                            conflict_summary: None,
                        });
                    }
                    MergeOutcome::Merged(final_text) => {
                        let change_id = commit_live_note_steps(
                            workspace,
                            peer,
                            &parsed_path,
                            &current_text,
                            &final_text,
                            &display_name,
                            commit_message.as_deref(),
                            step_pace_ms,
                        )
                        .await?;
                        results.push(EditResult {
                            id: edit.id,
                            path: display_path,
                            status: "merged".into(),
                            sha256: Some(sha256_hex(&final_text)),
                            text: Some(final_text),
                            change_id: Some(change_id),
                            current_sha256: None,
                            current_text: None,
                            conflict_summary: None,
                        });
                    }
                }
            }
            (None, None, _) => unreachable!("validated above"),
        }
    }

    Ok(EditResponse {
        version: 1,
        id: request.id,
        results,
    })
}

#[allow(clippy::too_many_arguments)]
async fn commit_live_note_steps(
    workspace: &FolderWorkspace,
    peer: &LocalNotes,
    path: &WorkspacePath,
    from: &str,
    to: &str,
    display_name: &str,
    commit_message: Option<&str>,
    step_pace_ms: Option<u64>,
) -> Result<String> {
    let steps = build_typing_steps(from, to);
    if steps.is_empty() {
        let change_id = workspace.write_live_note(path, to, commit_message)?;
        peer.nudge_sync();
        return Ok(change_id);
    }

    let initial_offset = steps[0].1;
    let pace_ms = step_pace_ms.unwrap_or(DEFAULT_STEP_PACE_MS);
    let per_step_ms = if pace_ms == 0 || steps.len() <= 1 {
        0
    } else {
        pace_ms.min(MAX_TOTAL_PACE_MS / steps.len() as u64)
    };

    // Ensure the note exists in the catalog so `set_open_note` resolves its room immediately.
    let first_change_id = workspace.write_live_note(path, &steps[0].0, commit_message)?;
    peer.nudge_sync();
    let presence = PresenceGuard::start(peer, path.as_str(), display_name, initial_offset);

    let mut last_change_id = first_change_id;
    for (text, cursor) in steps.into_iter().skip(1) {
        if per_step_ms > 0 {
            tokio::time::sleep(Duration::from_millis(per_step_ms)).await;
        }
        presence.move_cursor(cursor, cursor);
        last_change_id = workspace.write_live_note(path, &text, commit_message)?;
    }
    peer.nudge_sync();

    // Brief settle pause when pacing is enabled so peers see final cursor before clear.
    if per_step_ms > 0 {
        tokio::time::sleep(Duration::from_millis(per_step_ms)).await;
    }
    drop(presence);
    Ok(last_change_id)
}

pub fn write_live_note_to_store(
    store: &mut notes_peer::checkpoint::CheckpointStore,
    files: &notes_peer::markdown::MarkdownRoot,
    path: &WorkspacePath,
    markdown: &str,
    commit_message: Option<&str>,
) -> Result<String> {
    save_live_note(store, files, path, markdown, commit_message, false)
}

#[derive(Debug)]
pub(crate) struct ProjectionChanged;

impl std::fmt::Display for ProjectionChanged {
    fn fmt(&self, out: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        out.write_str("the managed Markdown file changed before projection")
    }
}

impl std::error::Error for ProjectionChanged {}

pub(crate) fn save_live_note(
    store: &mut notes_peer::checkpoint::CheckpointStore,
    files: &notes_peer::markdown::MarkdownRoot,
    path: &WorkspacePath,
    markdown: &str,
    commit_message: Option<&str>,
    require_projection: bool,
) -> Result<String> {
    let catalog_doc = store.load(CATALOG_ROOM)?;
    let catalog = Catalog::load(&catalog_doc.document)?;
    let claims = catalog.claims();
    let matches = claims
        .get(&path.comparison_key())
        .map(Vec::as_slice)
        .unwrap_or_default();
    ensure!(matches.len() <= 1, "conflicting note paths");
    let id = if let Some(entry) = matches.first() {
        ensure!(
            entry.path == *path,
            "note path differs from the active claim"
        );
        entry.document
    } else {
        let id = Uuid::new_v4();
        catalog.insert(&catalog_doc.document, id, path)?;
        id
    };

    let room = format!("note/{id}");
    let checkpoint = store.load(&room)?;
    if checkpoint.document.oplog_vv().is_empty() {
        checkpoint
            .document
            .get_map("note")
            .insert("created", true)?;
    }
    let now_ms = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    checkpoint
        .document
        .get_map("note")
        .insert("updated_at_ms", now_ms)?;
    checkpoint
        .document
        .get_text("content")
        .update(markdown, Default::default())?;
    if let Some(message) = commit_message {
        checkpoint.document.set_next_commit_message(message);
    }
    checkpoint.document.commit();

    let previous = store.projection(&room)?;
    let expected = previous
        .as_ref()
        .and_then(|job| job.expected.as_deref())
        .map(blake3::Hash::from_hex)
        .transpose()?;
    let job_id = Uuid::new_v4();
    let outcome = files.project(job_id, path, expected, markdown)?;
    if require_projection && !matches!(outcome, notes_peer::markdown::ProjectionOutcome::Complete) {
        return Err(ProjectionChanged.into());
    }
    let new_expected = match outcome {
        notes_peer::markdown::ProjectionOutcome::Complete => {
            Some(blake3::hash(markdown.as_bytes()).to_hex().to_string())
        }
        _ => previous.and_then(|job| job.expected),
    };
    let projection = FileProjection {
        room: room.clone(),
        path: path.as_str().to_owned(),
        job: job_id,
        expected: new_expected,
        expected_version: checkpoint.document.oplog_vv().encode(),
        pending: false,
    };
    store.save_with_projection(
        &[(CATALOG_ROOM, &catalog_doc), (&room, &checkpoint)],
        Some(&projection),
    )?;

    let tip = checkpoint
        .document
        .oplog_frontiers()
        .iter()
        .next()
        .map(|id| format!("{}:{}", id.peer, id.counter))
        .unwrap_or_else(|| "0:0".into());
    Ok(tip)
}

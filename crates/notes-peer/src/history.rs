use std::ops::ControlFlow;

use anyhow::Result;
use iroh::EndpointId;
use loro::{ID, LoroDoc, LoroValue, ValueOrContainer, VersionVector};
use serde::{Deserialize, Serialize};

use crate::group::{PeerAuthor, People};
use crate::presence::EditTarget;

pub const RESTORE_COMMIT_MESSAGE: &str = "restore";
pub const USER_SAVE_COMMIT_MESSAGE: &str = "user-save";
pub const METADATA_BACKFILL_COMMIT_MESSAGE: &str = "metadata-backfill";
pub const AGENT_SESSION_PREFIX: &str = "agent-session:";
const AGENT_SESSION_V2_PREFIX: &str = "agent-session:v2:";

#[derive(Clone, Debug, Eq, PartialEq, Deserialize, Serialize)]
pub struct CommitActor {
    pub system: String,
    pub id: String,
    pub handle: String,
}

impl CommitActor {
    pub fn new(system: &str, id: &str, handle: &str) -> Option<Self> {
        let system: String = system
            .trim()
            .to_ascii_lowercase()
            .chars()
            .filter(|c| !c.is_control() && *c != ':')
            .take(32)
            .collect();
        let id: String = id
            .trim()
            .chars()
            .filter(|c| !c.is_control())
            .take(128)
            .collect();
        let raw_handle: String = handle
            .trim()
            .chars()
            .filter(|c| !c.is_control())
            .take(64)
            .collect();
        if system.is_empty() || id.is_empty() || raw_handle.is_empty() {
            return None;
        }
        let handle = if system == "mosaico" {
            let bare = raw_handle.trim_start_matches('@').trim();
            if bare.is_empty() {
                return None;
            }
            format!("@{bare}")
        } else {
            raw_handle
        };
        Some(Self { system, id, handle })
    }

    pub fn stable_id(&self) -> String {
        format!("{}:{}", self.system, self.id)
    }

    fn identity_key(&self) -> (&str, &str) {
        (self.system.as_str(), self.id.as_str())
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AgentCommitAttribution {
    pub session_id: String,
    pub session_title: Option<String>,
    pub actor: Option<CommitActor>,
}

#[derive(Deserialize, Serialize)]
struct CommitAttributionV2 {
    sid: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    actor: Option<CommitActor>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    targets: Vec<EditTarget>,
}

pub fn is_non_content_commit_message(msg: Option<&str>) -> bool {
    matches!(
        msg,
        Some(USER_SAVE_COMMIT_MESSAGE) | Some(METADATA_BACKFILL_COMMIT_MESSAGE)
    )
}

pub fn note_last_saved_ms(doc: &LoroDoc) -> Option<i64> {
    match doc.get_map("note").get("last_saved_ms") {
        Some(ValueOrContainer::Value(LoroValue::I64(ts))) if ts > 0 => Some(ts),
        _ => None,
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct NoteMetadata {
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    pub created_by_id: Option<String>,
    pub created_by_name: Option<String>,
    pub updated_by_id: Option<String>,
    pub updated_by_name: Option<String>,
}

pub fn note_updated_at_ms(doc: &LoroDoc) -> i64 {
    if let Some(ValueOrContainer::Value(LoroValue::I64(ts))) =
        doc.get_map("note").get("updated_at_ms")
        && ts > 0
    {
        return ts;
    }
    extract_note_metadata(doc, 0, None, None).updated_at_ms
}

pub fn note_created_at_ms(doc: &LoroDoc) -> i64 {
    if let Some(ValueOrContainer::Value(LoroValue::I64(ts))) =
        doc.get_map("note").get("created_at_ms")
        && ts > 0
    {
        return ts;
    }
    extract_note_metadata(doc, 0, None, None).created_at_ms
}

/// Returns the `VersionVector` covering only real content commits, excluding non-content
/// metadata commits (`USER_SAVE_COMMIT_MESSAGE`, `METADATA_BACKFILL_COMMIT_MESSAGE`) so
/// background `created_by` backfills and explicit-save markers never trigger false unseen dots.
pub fn content_oplog_vv(doc: &LoroDoc) -> loro::VersionVector {
    let tips: Vec<ID> = doc.oplog_frontiers().iter().collect();
    if tips.is_empty() {
        return loro::VersionVector::default();
    }
    let mut vv = loro::VersionVector::default();
    let _ = doc.travel_change_ancestors(&tips, &mut |meta| {
        if !is_non_content_commit_message(Some(meta.message())) {
            let end = meta.id.counter.saturating_add(meta.len as i32);
            let entry = vv.entry(meta.id.peer).or_insert(0);
            if end > *entry {
                *entry = end;
            }
        }
        ControlFlow::Continue(())
    });
    vv
}

pub fn extract_note_metadata(
    doc: &LoroDoc,
    local_author: u64,
    local_endpoint: Option<EndpointId>,
    people: Option<&People>,
) -> NoteMetadata {
    extract_note_metadata_with_local_npub(doc, local_author, local_endpoint, None, people)
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct IndexedNoteMetadata {
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    pub created_by: String,
    pub created_by_commit: String,
    pub updated_by: String,
    pub content_oplog_vv: Vec<u8>,
}

struct ScannedNoteMetadata {
    created_at_ms: i64,
    updated_at_ms: i64,
    map_created_by: Option<String>,
    first_commit: Option<(u64, Option<AgentCommitAttribution>)>,
    last_commit: Option<(u64, Option<AgentCommitAttribution>)>,
    content_vv: VersionVector,
}

fn scan_note_metadata_and_vv(doc: &LoroDoc) -> ScannedNoteMetadata {
    let map_updated_at_ms = match doc.get_map("note").get("updated_at_ms") {
        Some(ValueOrContainer::Value(LoroValue::I64(ts))) if ts > 0 => ts,
        _ => 0,
    };
    let map_created_at_ms = match doc.get_map("note").get("created_at_ms") {
        Some(ValueOrContainer::Value(LoroValue::I64(ts))) if ts > 0 => Some(ts),
        _ => None,
    };
    let map_created_by = match doc.get_map("note").get("created_by") {
        Some(ValueOrContainer::Value(LoroValue::String(s))) if !s.trim().is_empty() => {
            Some(s.trim().to_owned())
        }
        _ => None,
    };

    let tips: Vec<ID> = doc.oplog_frontiers().iter().collect();
    let mut first_commit: Option<(u32, u64, i64, Option<AgentCommitAttribution>)> = None;
    let mut last_content_commit: Option<(u32, u64, i64, Option<AgentCommitAttribution>)> = None;
    let mut last_any_commit: Option<(u32, u64, i64, Option<AgentCommitAttribution>)> = None;
    let mut earliest_ts_ms: Option<i64> = None;
    let mut content_vv = VersionVector::default();

    if !tips.is_empty() {
        let _ = doc.travel_change_ancestors(&tips, &mut |meta| {
            let is_content = !is_non_content_commit_message(meta.message.as_deref());
            if is_content {
                let end = meta.id.counter.saturating_add(meta.len as i32);
                let entry = content_vv.entry(meta.id.peer).or_insert(0);
                if end > *entry {
                    *entry = end;
                }
            }
            let attribution = parse_commit_attribution(meta.message.as_deref());
            let end_lamport = meta
                .lamport
                .saturating_add(meta.len as u32)
                .saturating_sub(1);
            if meta.timestamp > 0 {
                let ts_ms = meta.timestamp.saturating_mul(1000);
                earliest_ts_ms = Some(match earliest_ts_ms {
                    Some(prev) => prev.min(ts_ms),
                    None => ts_ms,
                });
            }
            if first_commit
                .as_ref()
                .is_none_or(|prev| (meta.lamport, meta.id.peer) < (prev.0, prev.1))
            {
                first_commit = Some((
                    meta.lamport,
                    meta.id.peer,
                    meta.timestamp,
                    attribution.clone(),
                ));
            }
            if last_any_commit
                .as_ref()
                .is_none_or(|prev| (end_lamport, meta.id.peer) > (prev.0, prev.1))
            {
                last_any_commit = Some((
                    end_lamport,
                    meta.id.peer,
                    meta.timestamp,
                    attribution.clone(),
                ));
            }
            if is_content
                && last_content_commit
                    .as_ref()
                    .is_none_or(|prev| (end_lamport, meta.id.peer) > (prev.0, prev.1))
            {
                last_content_commit =
                    Some((end_lamport, meta.id.peer, meta.timestamp, attribution));
            }
            ControlFlow::Continue(())
        });
    }

    let last_commit = last_content_commit.or(last_any_commit);
    let updated_at_ms = if map_updated_at_ms > 0 {
        map_updated_at_ms
    } else {
        last_commit
            .as_ref()
            .filter(|(_, _, ts, _)| *ts > 0)
            .map(|(_, _, ts, _)| ts.saturating_mul(1000))
            .unwrap_or(0)
    };
    let created_at_ms = map_created_at_ms
        .or(earliest_ts_ms)
        .unwrap_or(updated_at_ms);

    ScannedNoteMetadata {
        created_at_ms,
        updated_at_ms,
        map_created_by,
        first_commit: first_commit.map(|(_, peer_id, _, attr)| (peer_id, attr)),
        last_commit: last_commit.map(|(_, peer_id, _, attr)| (peer_id, attr)),
        content_vv,
    }
}

fn encode_commit_author(peer_id: u64, attribution: Option<&AgentCommitAttribution>) -> String {
    match attribution {
        Some(attr) => format!("{peer_id}|{}", format_commit_attribution(attr)),
        None => peer_id.to_string(),
    }
}

fn decode_commit_author(raw: &str) -> Option<(u64, Option<AgentCommitAttribution>)> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    match trimmed.split_once('|') {
        Some((peer_str, msg)) => {
            let peer_id = peer_str.parse::<u64>().ok()?;
            Some((peer_id, parse_commit_attribution(Some(msg))))
        }
        None => Some((trimmed.parse::<u64>().ok()?, None)),
    }
}

/// Extracts all SQLite `search_note` metadata columns and `content_oplog_vv` in a single oplog pass.
pub fn extract_indexed_note_metadata(doc: &LoroDoc) -> IndexedNoteMetadata {
    let scanned = scan_note_metadata_and_vv(doc);
    let created_by = scanned.map_created_by.unwrap_or_default();
    let created_by_commit = if created_by.is_empty() {
        scanned
            .first_commit
            .as_ref()
            .map(|(peer_id, attr)| encode_commit_author(*peer_id, attr.as_ref()))
            .unwrap_or_default()
    } else {
        String::new()
    };
    let updated_by = scanned
        .last_commit
        .as_ref()
        .map(|(peer_id, attr)| encode_commit_author(*peer_id, attr.as_ref()))
        .unwrap_or_default();
    IndexedNoteMetadata {
        created_at_ms: scanned.created_at_ms,
        updated_at_ms: scanned.updated_at_ms,
        created_by,
        created_by_commit,
        updated_by,
        content_oplog_vv: scanned.content_vv.encode(),
    }
}

/// Resolves `NoteMetadata` from indexed `search_note` columns without decoding a `LoroDoc`.
#[allow(clippy::too_many_arguments)]
pub fn resolve_indexed_note_metadata(
    created_at_ms: i64,
    updated_at_ms: i64,
    created_by: &str,
    created_by_commit: &str,
    updated_by: &str,
    local_author: u64,
    local_endpoint: Option<EndpointId>,
    local_npub: Option<&str>,
    people: Option<&People>,
) -> NoteMetadata {
    let (created_by_id, created_by_name) = if !created_by.trim().is_empty() {
        let creator_id = created_by.trim().to_owned();
        let name = resolve_member_name(&creator_id, people);
        (Some(creator_id), name)
    } else if let Some((peer_id, attribution)) = decode_commit_author(created_by_commit) {
        resolve_commit_author(
            peer_id,
            attribution.as_ref(),
            local_author,
            local_endpoint,
            local_npub,
            people,
        )
    } else {
        (None, None)
    };
    let (updated_by_id, updated_by_name) =
        if let Some((peer_id, attribution)) = decode_commit_author(updated_by) {
            resolve_commit_author(
                peer_id,
                attribution.as_ref(),
                local_author,
                local_endpoint,
                local_npub,
                people,
            )
        } else {
            (None, None)
        };

    NoteMetadata {
        created_at_ms,
        updated_at_ms,
        created_by_id,
        created_by_name,
        updated_by_id,
        updated_by_name,
    }
}

pub fn extract_note_metadata_with_local_npub(
    doc: &LoroDoc,
    local_author: u64,
    local_endpoint: Option<EndpointId>,
    local_npub: Option<&str>,
    people: Option<&People>,
) -> NoteMetadata {
    let scanned = scan_note_metadata_and_vv(doc);

    let (created_by_id, created_by_name) = if let Some(creator_id) = scanned.map_created_by {
        let name = resolve_member_name(&creator_id, people);
        (Some(creator_id), name)
    } else {
        match scanned.first_commit {
            Some((peer_id, attribution)) => resolve_commit_author(
                peer_id,
                attribution.as_ref(),
                local_author,
                local_endpoint,
                local_npub,
                people,
            ),
            None => (None, None),
        }
    };
    let (updated_by_id, updated_by_name) = match scanned.last_commit {
        Some((peer_id, attribution)) => resolve_commit_author(
            peer_id,
            attribution.as_ref(),
            local_author,
            local_endpoint,
            local_npub,
            people,
        ),
        None => (None, None),
    };

    NoteMetadata {
        created_at_ms: scanned.created_at_ms,
        updated_at_ms: scanned.updated_at_ms,
        created_by_id,
        created_by_name,
        updated_by_id,
        updated_by_name,
    }
}
const MAX_AGENT_SESSION_TITLE_CHARS: usize = 60;
const COALESCE_GAP_MS: i64 = 30_000;
const MAX_BURST_SPAN_MS: i64 = 300_000;
const DEFAULT_HISTORY_LIMIT: usize = 100;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CommitAttribution {
    pub timestamp_ms: i64,
    pub author_id: Option<String>,
    pub author_name: Option<String>,
    pub agent_session_id: Option<String>,
    pub is_local_device: bool,
}

/// Resolves attribution from the latest causal commit in any Loro document
/// (e.g. a `plugin/<note_uuid>` sidecar room) without checking out note text.
pub fn latest_commit_attribution(
    doc: &LoroDoc,
    local_author: u64,
    local_endpoint: EndpointId,
    people: Option<&People>,
) -> Option<CommitAttribution> {
    let tips: Vec<ID> = doc.oplog_frontiers().iter().collect();
    if tips.is_empty() {
        return None;
    }
    let mut best: Option<(u32, u64, i64, Option<String>)> = None;
    let _ = doc.travel_change_ancestors(&tips, &mut |meta| {
        let end_lamport = meta
            .lamport
            .saturating_add(meta.len as u32)
            .saturating_sub(1);
        let (agent_session_id, _) = parse_agent_session_message(meta.message.as_deref());
        let candidate = (end_lamport, meta.id.peer, meta.timestamp, agent_session_id);
        if best
            .as_ref()
            .is_none_or(|prev| (candidate.0, candidate.1) > (prev.0, prev.1))
        {
            best = Some(candidate);
        }
        ControlFlow::Continue(())
    });
    let (_, peer_id, timestamp, agent_session_id) = best?;
    let (author_id, author_name, is_local_device) =
        resolve_author_opt(peer_id, local_author, Some(local_endpoint), None, people);
    Some(CommitAttribution {
        timestamp_ms: if timestamp > 0 {
            timestamp.saturating_mul(1000)
        } else {
            0
        },
        author_id,
        author_name,
        agent_session_id,
        is_local_device,
    })
}

fn sanitize_session_id(session_id: &str) -> String {
    session_id
        .trim()
        .chars()
        .filter(|c| !c.is_control() && *c != ':')
        .take(64)
        .collect()
}

fn sanitize_session_title(session_title: Option<&str>) -> Option<String> {
    let clean: String = session_title
        .unwrap_or_default()
        .trim()
        .chars()
        .filter(|c| !c.is_control())
        .take(MAX_AGENT_SESSION_TITLE_CHARS)
        .collect();
    if clean.is_empty() { None } else { Some(clean) }
}

pub fn format_agent_session_message(session_id: &str, session_title: Option<&str>) -> String {
    let clean_id = sanitize_session_id(session_id);
    match sanitize_session_title(session_title) {
        None => format!("{AGENT_SESSION_PREFIX}{clean_id}"),
        Some(clean_title) => format!("{AGENT_SESSION_PREFIX}{clean_id}:{clean_title}"),
    }
}

pub fn format_commit_attribution(attribution: &AgentCommitAttribution) -> String {
    let clean_id = sanitize_session_id(&attribution.session_id);
    let clean_title = sanitize_session_title(attribution.session_title.as_deref());
    let clean_actor = attribution
        .actor
        .as_ref()
        .and_then(|actor| CommitActor::new(&actor.system, &actor.id, &actor.handle));
    if clean_actor.is_none() && clean_id != "v2" {
        return format_agent_session_message(&clean_id, clean_title.as_deref());
    }
    let payload = CommitAttributionV2 {
        sid: clean_id,
        title: clean_title,
        actor: clean_actor,
        targets: Vec::new(),
    };
    match serde_json::to_string(&payload) {
        Ok(json) => format!("{AGENT_SESSION_V2_PREFIX}{json}"),
        Err(_) => format_agent_session_message(&payload.sid, payload.title.as_deref()),
    }
}

/// Attach per-note edit targets only to the commit that changed that note.
pub fn format_commit_with_targets(message: &str, targets: &[EditTarget]) -> String {
    let Some(mut payload) = message
        .strip_prefix(AGENT_SESSION_V2_PREFIX)
        .and_then(|json| serde_json::from_str::<CommitAttributionV2>(json).ok())
    else {
        return message.into();
    };
    payload.targets = targets.to_vec();
    format!(
        "{AGENT_SESSION_V2_PREFIX}{}",
        serde_json::to_string(&payload).expect("serializable commit attribution")
    )
}

pub fn parse_commit_attribution(message: Option<&str>) -> Option<AgentCommitAttribution> {
    parse_commit(message).map(|(actor, _)| actor)
}

fn parse_commit(message: Option<&str>) -> Option<(AgentCommitAttribution, Vec<EditTarget>)> {
    let msg = message?;
    if let Some(v2_json) = msg.strip_prefix(AGENT_SESSION_V2_PREFIX) {
        let payload: CommitAttributionV2 = serde_json::from_str(v2_json).ok()?;
        let session_id = sanitize_session_id(&payload.sid);
        if session_id.is_empty() {
            return None;
        }
        let session_title = sanitize_session_title(payload.title.as_deref());
        let actor = payload
            .actor
            .and_then(|actor| CommitActor::new(&actor.system, &actor.id, &actor.handle));
        return Some((
            AgentCommitAttribution {
                session_id,
                session_title,
                actor,
            },
            payload.targets,
        ));
    }
    let rest = msg.strip_prefix(AGENT_SESSION_PREFIX)?;
    let (id, title) = match rest.split_once(':') {
        Some((id, title)) => (id.trim(), title.trim()),
        None => (rest.trim(), ""),
    };
    if id.is_empty() {
        return None;
    }
    let title = sanitize_session_title(Some(title));
    Some((
        AgentCommitAttribution {
            session_id: id.to_owned(),
            session_title: title,
            actor: None,
        },
        Vec::new(),
    ))
}

pub fn parse_agent_session_message(message: Option<&str>) -> (Option<String>, Option<String>) {
    match parse_commit_attribution(message) {
        Some(attr) => (Some(attr.session_id), attr.session_title),
        None => (None, None),
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct NoteChange {
    pub id: String,
    pub timestamp_ms: i64,
    pub author_id: Option<String>,
    pub author_name: Option<String>,
    pub agent_session_id: Option<String>,
    pub agent_session_title: Option<String>,
    pub actor_system: Option<String>,
    pub actor_id: Option<String>,
    pub actor_handle: Option<String>,
    pub is_local_device: bool,
    pub is_folder_sync: bool,
    pub is_restore: bool,
    pub markdown: String,
    pub previous_markdown: Option<String>,
    pub added_lines: u32,
    pub removed_lines: u32,
    pub edit_targets: Vec<EditTarget>,
}

#[derive(Clone)]
struct RawBucket {
    tip_id: ID,
    peer_id: u64,
    start_ts_ms: i64,
    end_ts_ms: i64,
    is_restore: bool,
    agent_session_id: Option<String>,
    agent_session_title: Option<String>,
    actor: Option<CommitActor>,
    edit_targets: Vec<EditTarget>,
    vv: VersionVector,
}

struct MaterializedVersion {
    tip_id: ID,
    peer_id: u64,
    start_ts_ms: i64,
    end_ts_ms: i64,
    is_restore: bool,
    agent_session_id: Option<String>,
    agent_session_title: Option<String>,
    actor: Option<CommitActor>,
    edit_targets: Vec<EditTarget>,
    markdown: String,
}

pub fn extract_note_changes(
    doc: &LoroDoc,
    local_author: u64,
    local_endpoint: EndpointId,
    people: Option<&People>,
) -> Result<Vec<NoteChange>> {
    extract_note_changes_with_limit(
        doc,
        local_author,
        local_endpoint,
        people,
        DEFAULT_HISTORY_LIMIT,
    )
}

pub fn extract_note_changes_with_limit(
    doc: &LoroDoc,
    local_author: u64,
    local_endpoint: EndpointId,
    people: Option<&People>,
    limit: usize,
) -> Result<Vec<NoteChange>> {
    let tips: Vec<ID> = doc.oplog_frontiers().iter().collect();
    if tips.is_empty() || limit == 0 {
        return Ok(Vec::new());
    }

    let mut raw = Vec::new();
    doc.travel_change_ancestors(&tips, &mut |meta| {
        raw.push(meta);
        ControlFlow::Continue(())
    })?;
    raw.reverse(); // ascending causal/Lamport order (oldest -> newest)

    // First pass: coalesce consecutive same-peer commits that already have Loro commit timestamps
    // within COALESCE_GAP_MS (so rapid keystrokes don't trigger hundreds of checkouts).
    let mut buckets: Vec<RawBucket> = Vec::with_capacity(raw.len());
    let mut vv = VersionVector::new();
    for meta in raw {
        let end_counter = meta.id.counter.saturating_add(meta.len as i32);
        let prev_counter = vv.get(&meta.id.peer).copied().unwrap_or(0);
        if end_counter > prev_counter {
            vv.insert(meta.id.peer, end_counter);
        }
        let is_restore = meta.message.as_deref() == Some(RESTORE_COMMIT_MESSAGE);
        let (agent_session_id, agent_session_title, actor, edit_targets) =
            match parse_commit(meta.message.as_deref()) {
                Some((attr, targets)) => (
                    Some(attr.session_id),
                    attr.session_title,
                    attr.actor,
                    targets,
                ),
                None => (None, None, None, Vec::new()),
            };
        let ts_ms = if meta.timestamp > 0 {
            meta.timestamp.saturating_mul(1000)
        } else {
            0
        };
        let tip_id = ID::new(meta.id.peer, end_counter.saturating_sub(1));

        let should_merge = buckets.last().is_some_and(|last| {
            !is_restore
                && edit_targets.is_empty()
                && last.edit_targets.is_empty()
                && !last.is_restore
                && last.peer_id == meta.id.peer
                && last.agent_session_id == agent_session_id
                && last.actor.as_ref().map(CommitActor::identity_key)
                    == actor.as_ref().map(CommitActor::identity_key)
                && last.end_ts_ms > 0
                && ts_ms > 0
                && ts_ms.saturating_sub(last.end_ts_ms) <= COALESCE_GAP_MS
                && ts_ms.saturating_sub(last.start_ts_ms) <= MAX_BURST_SPAN_MS
        });

        if should_merge {
            if let Some(last) = buckets.last_mut() {
                last.end_ts_ms = ts_ms;
                last.tip_id = tip_id;
                if last.agent_session_title.is_none() && agent_session_title.is_some() {
                    last.agent_session_title = agent_session_title;
                }
                if let Some(actor) = actor {
                    last.actor = Some(actor);
                }
                last.vv = vv.clone();
            }
        } else {
            buckets.push(RawBucket {
                tip_id,
                peer_id: meta.id.peer,
                start_ts_ms: ts_ms,
                end_ts_ms: ts_ms,
                is_restore,
                agent_session_id,
                agent_session_title,
                actor,
                edit_targets,
                vv: vv.clone(),
            });
        }
    }

    // Bound checkout work while keeping enough headroom for legacy coalescing & one baseline entry.
    let window = limit.saturating_mul(4).max(limit + 2);
    let start_index = buckets.len().saturating_sub(window);
    let slice = &buckets[start_index..];

    struct CheckoutRestoreGuard<'a>(&'a LoroDoc);
    impl Drop for CheckoutRestoreGuard<'_> {
        fn drop(&mut self) {
            let _ = self.0.try_checkout_to_latest();
        }
    }

    let mut versions: Vec<MaterializedVersion> = Vec::with_capacity(slice.len());
    let mut prev_map_ts: Option<i64> = None;
    let _restore_guard = CheckoutRestoreGuard(doc);

    for bucket in slice {
        let frontiers = doc.vv_to_frontiers(&bucket.vv);
        doc.checkout(&frontiers)?;
        let markdown = doc.get_text("content").to_string();
        let map_ts = match doc.get_map("note").get("updated_at_ms") {
            Some(ValueOrContainer::Value(LoroValue::I64(ts))) if ts > 0 => Some(ts),
            _ => None,
        };
        let map_ts_changed = map_ts.is_some() && map_ts != prev_map_ts;
        prev_map_ts = map_ts;

        let effective_ts = if bucket.end_ts_ms > 0 {
            if map_ts_changed {
                let ts = map_ts.unwrap_or(bucket.end_ts_ms);
                if (ts - bucket.end_ts_ms).abs() <= 5_000 {
                    ts
                } else {
                    bucket.end_ts_ms
                }
            } else {
                bucket.end_ts_ms
            }
        } else if map_ts_changed {
            map_ts.unwrap_or(0)
        } else {
            0
        };

        // Skip pure metadata/no-op commits that left note text unchanged (keep initial & restores).
        if let Some(last) = versions.last()
            && !bucket.is_restore
            && last.markdown == markdown
        {
            continue;
        }

        // Second pass coalesce for legacy commits whose timestamp came from note.updated_at_ms.
        let should_merge_legacy = versions.last().is_some_and(|last| {
            !bucket.is_restore
                && bucket.edit_targets.is_empty()
                && last.edit_targets.is_empty()
                && !last.is_restore
                && last.peer_id == bucket.peer_id
                && last.agent_session_id == bucket.agent_session_id
                && last.actor.as_ref().map(CommitActor::identity_key)
                    == bucket.actor.as_ref().map(CommitActor::identity_key)
                && last.end_ts_ms > 0
                && effective_ts > 0
                && effective_ts.saturating_sub(last.end_ts_ms) <= COALESCE_GAP_MS
                && effective_ts.saturating_sub(last.start_ts_ms) <= MAX_BURST_SPAN_MS
        });

        if should_merge_legacy {
            if let Some(last) = versions.last_mut() {
                last.end_ts_ms = effective_ts;
                last.tip_id = bucket.tip_id;
                if last.agent_session_title.is_none() && bucket.agent_session_title.is_some() {
                    last.agent_session_title = bucket.agent_session_title.clone();
                }
                if let Some(actor) = bucket.actor.clone() {
                    last.actor = Some(actor);
                }
                last.markdown = markdown;
            }
        } else {
            versions.push(MaterializedVersion {
                tip_id: bucket.tip_id,
                peer_id: bucket.peer_id,
                start_ts_ms: effective_ts,
                end_ts_ms: effective_ts,
                is_restore: bucket.is_restore,
                agent_session_id: bucket.agent_session_id.clone(),
                agent_session_title: bucket.agent_session_title.clone(),
                actor: bucket.actor.clone(),
                edit_targets: bucket.edit_targets.clone(),
                markdown,
            });
        }
    }

    doc.try_checkout_to_latest()?;

    let total = versions.len();
    let keep_from = total.saturating_sub(limit);
    let mut changes = Vec::with_capacity(total - keep_from);

    for index in keep_from..total {
        let current = &versions[index];
        let previous_markdown = if index > 0 {
            Some(versions[index - 1].markdown.clone())
        } else {
            None
        };
        let (added_lines, removed_lines) =
            line_diff_counts(previous_markdown.as_deref(), &current.markdown);
        let (author_id, author_name, is_folder_sync) =
            resolve_author(current.peer_id, local_author, local_endpoint, people);

        changes.push(NoteChange {
            id: format!("{}:{}", current.tip_id.peer, current.tip_id.counter),
            timestamp_ms: current.end_ts_ms,
            author_id,
            author_name,
            agent_session_id: current.agent_session_id.clone(),
            agent_session_title: current.agent_session_title.clone(),
            actor_system: current.actor.as_ref().map(|a| a.system.clone()),
            actor_id: current.actor.as_ref().map(|a| a.id.clone()),
            edit_targets: current.edit_targets.clone(),
            actor_handle: current.actor.as_ref().map(|a| a.handle.clone()),
            is_local_device: current.peer_id == local_author,
            is_folder_sync,
            is_restore: current.is_restore,
            markdown: current.markdown.clone(),
            previous_markdown,
            added_lines,
            removed_lines,
        });
    }

    changes.reverse(); // newest -> oldest
    Ok(changes)
}

fn resolve_member_name(member_id: &str, people: Option<&People>) -> Option<String> {
    let people = people?;
    if let Some(member) = people.nostr_members.get(member_id) {
        return Some(member.name.clone());
    }
    if let Ok(uuid) = uuid::Uuid::parse_str(member_id)
        && let Some(person) = people.people.get(&uuid)
    {
        return Some(person.name.clone());
    }
    None
}

fn resolve_commit_author(
    peer_id: u64,
    attribution: Option<&AgentCommitAttribution>,
    local_author: u64,
    local_endpoint: Option<EndpointId>,
    local_npub: Option<&str>,
    people: Option<&People>,
) -> (Option<String>, Option<String>) {
    if let Some(PeerAuthor::Nostr(member)) =
        people.and_then(|people| people.author_for_peer_id(peer_id))
    {
        return (Some(member.npub.clone()), Some(member.name.clone()));
    }
    if let Some(attr) = attribution {
        if let Some(actor) = &attr.actor {
            return (Some(actor.stable_id()), Some(actor.handle.clone()));
        }
        let name = match attr.session_title.as_deref() {
            Some(title) if !title.is_empty() => format!("Agent · {title}"),
            _ => "Agent".to_owned(),
        };
        return (Some(format!("agent:{}", attr.session_id)), Some(name));
    }
    let (id, name, _) =
        resolve_author_opt(peer_id, local_author, local_endpoint, local_npub, people);
    (id, name)
}

fn resolve_author(
    peer_id: u64,
    local_author: u64,
    local_endpoint: EndpointId,
    people: Option<&People>,
) -> (Option<String>, Option<String>, bool) {
    resolve_author_opt(peer_id, local_author, Some(local_endpoint), None, people)
}

fn resolve_author_opt(
    peer_id: u64,
    local_author: u64,
    local_endpoint: Option<EndpointId>,
    local_npub: Option<&str>,
    people: Option<&People>,
) -> (Option<String>, Option<String>, bool) {
    if let Some(people) = people {
        if let Some(author) = people.author_for_peer_id(peer_id) {
            return match author {
                PeerAuthor::Nostr(member) => {
                    (Some(member.npub.clone()), Some(member.name.clone()), false)
                }
                PeerAuthor::Person(person) => (
                    Some(person.id.to_string()),
                    Some(person.name.clone()),
                    false,
                ),
                PeerAuthor::FolderPeer => (None, Some("Folder sync".to_owned()), true),
            };
        }
        if peer_id == local_author
            && let Some(endpoint) = local_endpoint
        {
            if let Some(npub) = people.npub_for_endpoint(&endpoint)
                && let Some(member) = people.nostr_members.get(npub)
            {
                return (Some(member.npub.clone()), Some(member.name.clone()), false);
            }
            if let Some(person) = people
                .peers
                .get(&endpoint)
                .and_then(|peer| peer.person)
                .and_then(|id| people.people.get(&id))
            {
                return (
                    Some(person.id.to_string()),
                    Some(person.name.clone()),
                    false,
                );
            }
        }
    }
    if peer_id == local_author
        && let Some(npub) = local_npub
    {
        return (Some(npub.to_owned()), None, false);
    }
    (None, None, false)
}

fn split_lines(text: &str) -> Vec<&str> {
    if text.is_empty() {
        return Vec::new();
    }
    text.split('\n').collect()
}

fn line_diff_counts(previous: Option<&str>, current: &str) -> (u32, u32) {
    let new_lines = split_lines(current);
    let Some(previous) = previous else {
        return (new_lines.len() as u32, 0);
    };
    let old_lines = split_lines(previous);

    // Strip common prefix and suffix before DP.
    let mut prefix = 0;
    while prefix < old_lines.len()
        && prefix < new_lines.len()
        && old_lines[prefix] == new_lines[prefix]
    {
        prefix += 1;
    }
    let mut suffix = 0;
    while suffix + prefix < old_lines.len()
        && suffix + prefix < new_lines.len()
        && old_lines[old_lines.len() - 1 - suffix] == new_lines[new_lines.len() - 1 - suffix]
    {
        suffix += 1;
    }

    let old_mid = &old_lines[prefix..old_lines.len() - suffix];
    let new_mid = &new_lines[prefix..new_lines.len() - suffix];

    if old_mid.is_empty() {
        return (new_mid.len() as u32, 0);
    }
    if new_mid.is_empty() {
        return (0, old_mid.len() as u32);
    }

    // Exact LCS for ordinary notes; fast frequency fallback for very large diffs.
    if old_mid.len().saturating_mul(new_mid.len()) <= 160_000 {
        let cols = new_mid.len() + 1;
        let mut prev_row = vec![0u32; cols];
        let mut curr_row = vec![0u32; cols];
        for old_line in old_mid {
            curr_row[0] = 0;
            for (j, new_line) in new_mid.iter().enumerate() {
                curr_row[j + 1] = if old_line == new_line {
                    prev_row[j] + 1
                } else {
                    prev_row[j + 1].max(curr_row[j])
                };
            }
            std::mem::swap(&mut prev_row, &mut curr_row);
        }
        let lcs = prev_row[new_mid.len()] as usize;
        let added = (new_mid.len() - lcs) as u32;
        let removed = (old_mid.len() - lcs) as u32;
        (added, removed)
    } else {
        let mut counts = std::collections::HashMap::<&str, isize>::new();
        for line in old_mid {
            *counts.entry(line).or_insert(0) -= 1;
        }
        for line in new_mid {
            *counts.entry(line).or_insert(0) += 1;
        }
        let mut added = 0u32;
        let mut removed = 0u32;
        for delta in counts.into_values() {
            if delta > 0 {
                added = added.saturating_add(delta as u32);
            } else if delta < 0 {
                removed = removed.saturating_add((-delta) as u32);
            }
        }
        (added, removed)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::group::{Group, GroupPeer, GroupPerson, People};
    use loro::ExportMode;
    use std::collections::{BTreeMap, BTreeSet};
    use uuid::Uuid;

    fn test_people(alice_id: Uuid, alice_peer: u64, bob_id: Uuid, bob_peer: u64) -> People {
        let mut people = BTreeMap::new();
        people.insert(
            alice_id,
            GroupPerson {
                id: alice_id,
                name: "Alice".to_owned(),
                detail: None,
            },
        );
        people.insert(
            bob_id,
            GroupPerson {
                id: bob_id,
                name: "Bob".to_owned(),
                detail: None,
            },
        );
        let mut peers = BTreeMap::new();
        let alice_ep = iroh::SecretKey::generate().public();
        let bob_ep = iroh::SecretKey::generate().public();
        peers.insert(
            alice_ep,
            GroupPeer {
                endpoint: alice_ep,
                person: Some(alice_id),
                loro_peer_id: Some(alice_peer),
                extra_loro_peer_ids: Vec::new(),
                device_id: None,
                device_name: Some("Alice Mac".to_owned()),
                device_class: None,
            },
        );
        peers.insert(
            bob_ep,
            GroupPeer {
                endpoint: bob_ep,
                person: Some(bob_id),
                loro_peer_id: Some(bob_peer),
                extra_loro_peer_ids: Vec::new(),
                device_id: None,
                device_name: Some("Bob iPhone".to_owned()),
                device_class: None,
            },
        );
        People {
            group: Group {
                id: Uuid::new_v4(),
                name: "Test".to_owned(),
            },
            people,
            peers,
            avatars: BTreeMap::new(),
            auto_hide_properties: Vec::new(),
            revoked_people: BTreeSet::new(),
            revoked_peers: BTreeSet::new(),
            hidden_people: BTreeSet::new(),
            nostr_members: BTreeMap::new(),
            nostr_member_active: BTreeMap::new(),
            nostr_peers: BTreeMap::new(),
            nostr_loro_peers: BTreeMap::new(),
        }
    }

    #[test]
    fn extract_note_metadata_tracks_creator_and_updater_ignoring_user_save() {
        let alice_id = Uuid::new_v4();
        let bob_id = Uuid::new_v4();
        let people = test_people(alice_id, 101, bob_id, 202);

        // Alice creates the note.
        let doc_a = LoroDoc::new();
        doc_a.set_peer_id(101).unwrap();
        doc_a.set_record_timestamp(true);
        doc_a.get_map("note").insert("created", true).unwrap();
        doc_a
            .get_map("note")
            .insert("created_at_ms", 1_700_000_000_123i64)
            .unwrap();
        doc_a
            .get_map("note")
            .insert("updated_at_ms", 1_700_000_000_123i64)
            .unwrap();
        doc_a.get_text("content").insert(0, "# Hello\n").unwrap();
        doc_a.commit();

        // Bob edits the note.
        let doc_b = LoroDoc::new();
        doc_b.set_peer_id(202).unwrap();
        doc_b.set_record_timestamp(true);
        doc_b
            .import(&doc_a.export(ExportMode::Snapshot).unwrap())
            .unwrap();
        doc_b
            .get_map("note")
            .insert("updated_at_ms", 1_700_000_090_456i64)
            .unwrap();
        doc_b.get_text("content").insert(8, "World\n").unwrap();
        doc_b.commit();

        // Alice triggers a pure `user-save` marker commit; updated_by should remain Bob.
        doc_a
            .import(&doc_b.export(ExportMode::Snapshot).unwrap())
            .unwrap();
        doc_a
            .get_map("note")
            .insert("last_saved_ms", 1_700_000_095_000i64)
            .unwrap();
        doc_a.set_next_commit_message(USER_SAVE_COMMIT_MESSAGE);
        doc_a.commit();

        let meta = extract_note_metadata(&doc_a, 101, None, Some(&people));
        assert_eq!(meta.created_at_ms, 1_700_000_000_123);
        assert_eq!(meta.updated_at_ms, 1_700_000_090_456);
        assert_eq!(
            meta.created_by_id.as_deref(),
            Some(alice_id.to_string().as_str())
        );
        assert_eq!(meta.created_by_name.as_deref(), Some("Alice"));
        assert_eq!(
            meta.updated_by_id.as_deref(),
            Some(bob_id.to_string().as_str())
        );
        assert_eq!(meta.updated_by_name.as_deref(), Some("Bob"));
    }

    #[test]
    fn note_created_at_ms_falls_back_to_oplog_timestamp_for_legacy_docs() {
        let doc = LoroDoc::new();
        doc.set_peer_id(77).unwrap();
        doc.set_record_timestamp(true);
        doc.get_map("note").insert("created", true).unwrap();
        doc.get_map("note")
            .insert("updated_at_ms", 1_800_000_000_000i64)
            .unwrap();
        doc.get_text("content").insert(0, "Legacy note").unwrap();
        doc.commit();

        let created = note_created_at_ms(&doc);
        assert!(created > 0);
        // Legacy doc without `created_at_ms` derives from oplog commit timestamp (seconds * 1000).
        assert_eq!(created % 1000, 0);
        let meta = extract_note_metadata(&doc, 77, None, None);
        assert_eq!(created, meta.created_at_ms);
        assert_eq!(note_updated_at_ms(&doc), meta.updated_at_ms);
    }

    #[test]
    fn extract_note_metadata_ranks_concurrent_multi_op_commits_by_end_lamport() {
        let alice_id = Uuid::new_v4();
        let bob_id = Uuid::new_v4();
        let people = test_people(alice_id, 101, bob_id, 202);

        let base = LoroDoc::new();
        base.set_peer_id(101).unwrap();
        base.set_record_timestamp(true);
        base.get_map("note").insert("created", true).unwrap();
        base.get_text("content").insert(0, "a").unwrap();
        base.commit();

        // Alice makes a multi-op commit (starts at low lamport, ends at higher lamport).
        let doc_a = LoroDoc::new();
        doc_a.set_peer_id(101).unwrap();
        doc_a.set_record_timestamp(true);
        doc_a
            .import(&base.export(ExportMode::Snapshot).unwrap())
            .unwrap();
        doc_a.get_text("content").insert(1, "1234567890").unwrap();
        doc_a
            .get_map("note")
            .insert("updated_at_ms", 1_700_000_050_000i64)
            .unwrap();
        doc_a.commit();

        // Bob makes a concurrent single-op commit after a small bump, ending at a lower lamport than Alice's end.
        let doc_b = LoroDoc::new();
        doc_b.set_peer_id(202).unwrap();
        doc_b.set_record_timestamp(true);
        doc_b
            .import(&base.export(ExportMode::Snapshot).unwrap())
            .unwrap();
        doc_b.get_text("content").insert(1, "b").unwrap();
        doc_b.commit();
        doc_b
            .get_map("note")
            .insert("updated_at_ms", 1_700_000_010_000i64)
            .unwrap();
        doc_b.commit();

        doc_a
            .import(&doc_b.export(ExportMode::Snapshot).unwrap())
            .unwrap();

        let meta = extract_note_metadata(&doc_a, 101, None, Some(&people));
        assert_eq!(meta.updated_at_ms, 1_700_000_050_000);
        assert_eq!(meta.updated_by_name.as_deref(), Some("Alice"));
    }

    #[test]
    fn commit_attribution_roundtrip_v2_and_v1() {
        let actor = CommitActor::new("Mosaico", "pk-abc123", "yonder-468-agy").unwrap();
        assert_eq!(actor.system, "mosaico");
        assert_eq!(actor.id, "pk-abc123");
        assert_eq!(actor.handle, "@yonder-468-agy");
        assert_eq!(actor.stable_id(), "mosaico:pk-abc123");

        let attr = AgentCommitAttribution {
            session_id: "agy-conv-1".to_owned(),
            session_title: Some("Fix attribution".to_owned()),
            actor: Some(actor.clone()),
        };
        let encoded = format_commit_attribution(&attr);
        assert!(encoded.starts_with(AGENT_SESSION_V2_PREFIX));
        assert_eq!(parse_commit_attribution(Some(&encoded)), Some(attr));
        assert_eq!(
            parse_agent_session_message(Some(&encoded)),
            (
                Some("agy-conv-1".to_owned()),
                Some("Fix attribution".to_owned())
            )
        );

        // Historical v1 format continues to parse with actor: None.
        let v1_msg = format_agent_session_message("codex-42", Some("Nightly pass"));
        assert_eq!(
            parse_commit_attribution(Some(&v1_msg)),
            Some(AgentCommitAttribution {
                session_id: "codex-42".to_owned(),
                session_title: Some("Nightly pass".to_owned()),
                actor: None,
            })
        );

        // Malformed v2 payload fails closed instead of parsing "v2" as a session ID.
        assert_eq!(
            parse_commit_attribution(Some("agent-session:v2:{not-json")),
            None
        );

        // Literal session_id == "v2" without actor still uses the v2 JSON envelope so it
        // never collides with AGENT_SESSION_V2_PREFIX or allows title spoofing.
        let v2_sid = AgentCommitAttribution {
            session_id: "v2".to_owned(),
            session_title: Some(
                r#"{"sid":"spoof","actor":{"system":"mosaico","id":"1","handle":"@fake"}}"#
                    .to_owned(),
            ),
            actor: None,
        };
        let encoded_v2_sid = format_commit_attribution(&v2_sid);
        let parsed_v2_sid = parse_commit_attribution(Some(&encoded_v2_sid)).expect("parsed");
        assert_eq!(parsed_v2_sid.session_id, "v2");
        assert_eq!(parsed_v2_sid.actor, None);
    }

    #[test]
    fn extract_note_metadata_projects_mosaico_actor_over_committing_peer() {
        let daemon_id = Uuid::new_v4();
        let human_id = Uuid::new_v4();
        let people = test_people(daemon_id, 101, human_id, 202);

        let alpha = CommitActor::new("mosaico", "pk-alpha", "@alpha-001-agy").unwrap();
        let beta = CommitActor::new("mosaico", "pk-beta", "@beta-002-codex").unwrap();

        // Agent alpha creates the note through the daemon peer (101).
        let doc = LoroDoc::new();
        doc.set_peer_id(101).unwrap();
        doc.set_record_timestamp(true);
        doc.get_map("note").insert("created", true).unwrap();
        doc.get_map("note")
            .insert("created_at_ms", 1_700_000_000_000i64)
            .unwrap();
        doc.get_map("note")
            .insert("updated_at_ms", 1_700_000_000_000i64)
            .unwrap();
        doc.get_text("content").insert(0, "# Plan\n").unwrap();
        doc.set_next_commit_message(&format_commit_attribution(&AgentCommitAttribution {
            session_id: "agy-alpha".to_owned(),
            session_title: None,
            actor: Some(alpha.clone()),
        }));
        doc.commit();

        let meta_created = extract_note_metadata(&doc, 101, None, Some(&people));
        assert_eq!(
            meta_created.created_by_id.as_deref(),
            Some("mosaico:pk-alpha")
        );
        assert_eq!(
            meta_created.created_by_name.as_deref(),
            Some("@alpha-001-agy")
        );
        assert_eq!(
            meta_created.updated_by_id.as_deref(),
            Some("mosaico:pk-alpha")
        );
        assert_eq!(
            meta_created.updated_by_name.as_deref(),
            Some("@alpha-001-agy")
        );

        // Human (Bob, peer 202) edits the note: created_by stays @alpha, updated_by becomes Bob.
        let doc_human = LoroDoc::new();
        doc_human.set_peer_id(202).unwrap();
        doc_human.set_record_timestamp(true);
        doc_human
            .import(&doc.export(ExportMode::Snapshot).unwrap())
            .unwrap();
        doc_human
            .get_text("content")
            .insert(7, "Human line\n")
            .unwrap();
        doc_human
            .get_map("note")
            .insert("updated_at_ms", 1_700_000_010_000i64)
            .unwrap();
        doc_human.commit();

        let meta_human = extract_note_metadata(&doc_human, 101, None, Some(&people));
        assert_eq!(
            meta_human.created_by_id.as_deref(),
            Some("mosaico:pk-alpha")
        );
        assert_eq!(
            meta_human.created_by_name.as_deref(),
            Some("@alpha-001-agy")
        );
        assert_eq!(
            meta_human.updated_by_id.as_deref(),
            Some(human_id.to_string().as_str())
        );
        assert_eq!(meta_human.updated_by_name.as_deref(), Some("Bob"));

        // Agent beta edits through the same daemon peer (101): updated_by becomes @beta.
        doc.import(&doc_human.export(ExportMode::Snapshot).unwrap())
            .unwrap();
        doc.get_text("content").insert(18, "Beta line\n").unwrap();
        doc.get_map("note")
            .insert("updated_at_ms", 1_700_000_020_000i64)
            .unwrap();
        doc.set_next_commit_message(&format_commit_attribution(&AgentCommitAttribution {
            session_id: "codex-beta".to_owned(),
            session_title: Some("Follow up".to_owned()),
            actor: Some(beta),
        }));
        doc.commit();

        let meta_beta = extract_note_metadata(&doc, 101, None, Some(&people));
        assert_eq!(meta_beta.created_by_id.as_deref(), Some("mosaico:pk-alpha"));
        assert_eq!(meta_beta.created_by_name.as_deref(), Some("@alpha-001-agy"));
        assert_eq!(meta_beta.updated_by_id.as_deref(), Some("mosaico:pk-beta"));
        assert_eq!(
            meta_beta.updated_by_name.as_deref(),
            Some("@beta-002-codex")
        );
    }

    #[test]
    fn extract_note_metadata_projects_unresolved_v1_agent_honestly() {
        let daemon_id = Uuid::new_v4();
        let other_id = Uuid::new_v4();
        let people = test_people(daemon_id, 101, other_id, 202);

        let doc = LoroDoc::new();
        doc.set_peer_id(101).unwrap();
        doc.set_record_timestamp(true);
        doc.get_map("note").insert("created", true).unwrap();
        doc.get_text("content")
            .insert(0, "Historical agent edit\n")
            .unwrap();
        doc.set_next_commit_message(&format_agent_session_message("sess-1", Some("Triage")));
        doc.commit();

        let meta = extract_note_metadata(&doc, 101, None, Some(&people));
        assert_eq!(meta.created_by_id.as_deref(), Some("agent:sess-1"));
        assert_eq!(meta.created_by_name.as_deref(), Some("Agent · Triage"));
        assert_eq!(meta.updated_by_id.as_deref(), Some("agent:sess-1"));
        assert_eq!(meta.updated_by_name.as_deref(), Some("Agent · Triage"));
    }

    #[test]
    fn history_recovers_ordered_targets_after_sync_without_coalescing_adjacent_edits() -> Result<()>
    {
        let doc = LoroDoc::new();
        doc.set_record_timestamp(true);
        let text = doc.get_text("content");
        let actor = format_commit_attribution(&AgentCommitAttribution {
            session_id: "s1".into(),
            session_title: None,
            actor: CommitActor::new("agent", "a", "Ada"),
        });
        text.insert(0, "red blue")?;
        doc.set_next_commit_message(&actor);
        doc.commit();

        let targets = vec![
            EditTarget {
                start: 4,
                end: 8,
                inserted: 4,
            },
            EditTarget {
                start: 0,
                end: 3,
                inserted: 5,
            },
        ];
        text.update("green gold", Default::default())?;
        doc.set_next_commit_message(&format_commit_with_targets(&actor, &targets));
        doc.commit();
        text.insert(10, ".")?;
        doc.set_next_commit_message(&actor);
        doc.commit();

        let reader = LoroDoc::new();
        reader.import(&doc.export(ExportMode::Snapshot)?)?;
        let changes = extract_note_changes(&reader, 0, iroh::SecretKey::generate().public(), None)?;
        assert_eq!(changes.len(), 3);
        assert!(changes[0].edit_targets.is_empty());
        assert_eq!(changes[1].edit_targets, targets);
        assert_eq!(changes[1].previous_markdown.as_deref(), Some("red blue"));
        assert_eq!(changes[1].markdown, "green gold");
        assert_eq!(changes[1].actor_handle.as_deref(), Some("Ada"));
        Ok(())
    }

    #[test]
    fn extract_note_changes_keeps_two_agents_through_one_daemon_and_handle_reuse_separate() {
        let daemon_id = Uuid::new_v4();
        let other_id = Uuid::new_v4();
        let people = test_people(daemon_id, 101, other_id, 202);

        let doc = LoroDoc::new();
        doc.set_peer_id(101).unwrap();
        doc.set_record_timestamp(true);

        // Agent 1 edits.
        doc.get_text("content").insert(0, "line 1\n").unwrap();
        doc.set_next_commit_message(&format_commit_attribution(&AgentCommitAttribution {
            session_id: "shared-sid".to_owned(),
            session_title: None,
            actor: CommitActor::new("mosaico", "pk-1", "@reused-handle"),
        }));
        doc.commit();

        // Agent 2 edits immediately on the SAME daemon peer AND even with a reused handle
        // (different stable pubkey): must NOT coalesce with Agent 1.
        doc.get_text("content").insert(7, "line 2\n").unwrap();
        doc.set_next_commit_message(&format_commit_attribution(&AgentCommitAttribution {
            session_id: "shared-sid".to_owned(),
            session_title: None,
            actor: CommitActor::new("mosaico", "pk-2", "@reused-handle"),
        }));
        doc.commit();

        // Agent 2 makes a second edit in the same burst: SHOULD coalesce with Agent 2's row.
        doc.get_text("content").insert(14, "line 3\n").unwrap();
        doc.set_next_commit_message(&format_commit_attribution(&AgentCommitAttribution {
            session_id: "shared-sid".to_owned(),
            session_title: None,
            actor: CommitActor::new("mosaico", "pk-2", "@reused-handle"),
        }));
        doc.commit();

        let local_ep = iroh::SecretKey::generate().public();
        let changes = extract_note_changes(&doc, 999, local_ep, Some(&people)).unwrap();
        assert_eq!(changes.len(), 2);
        // Newest first: Agent 2 (coalesced lines 2+3), then Agent 1 (line 1).
        assert_eq!(changes[0].actor_system.as_deref(), Some("mosaico"));
        assert_eq!(changes[0].actor_id.as_deref(), Some("pk-2"));
        assert_eq!(changes[0].actor_handle.as_deref(), Some("@reused-handle"));
        // Committing peer provenance stays intact.
        assert_eq!(changes[0].author_name.as_deref(), Some("Alice"));
        assert_eq!(changes[1].actor_id.as_deref(), Some("pk-1"));
        assert_eq!(changes[1].actor_handle.as_deref(), Some("@reused-handle"));
        assert_eq!(changes[1].author_name.as_deref(), Some("Alice"));
    }
}

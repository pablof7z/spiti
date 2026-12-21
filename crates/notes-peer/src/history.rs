use std::ops::ControlFlow;

use anyhow::Result;
use iroh::EndpointId;
use loro::{ID, LoroDoc, LoroValue, ValueOrContainer, VersionVector};

use crate::group::{PeerAuthor, People};

pub const RESTORE_COMMIT_MESSAGE: &str = "restore";
pub const USER_SAVE_COMMIT_MESSAGE: &str = "user-save";
pub const METADATA_BACKFILL_COMMIT_MESSAGE: &str = "metadata-backfill";
pub const AGENT_SESSION_PREFIX: &str = "agent-session:";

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

pub fn extract_note_metadata_with_local_npub(
    doc: &LoroDoc,
    local_author: u64,
    local_endpoint: Option<EndpointId>,
    local_npub: Option<&str>,
    people: Option<&People>,
) -> NoteMetadata {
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
    let mut first_commit: Option<(u32, u64, i64)> = None;
    let mut last_content_commit: Option<(u32, u64, i64)> = None;
    let mut last_any_commit: Option<(u32, u64, i64)> = None;
    let mut earliest_ts_ms: Option<i64> = None;

    if !tips.is_empty() {
        let _ = doc.travel_change_ancestors(&tips, &mut |meta| {
            let start_entry = (meta.lamport, meta.id.peer, meta.timestamp);
            let end_lamport = meta
                .lamport
                .saturating_add(meta.len as u32)
                .saturating_sub(1);
            let end_entry = (end_lamport, meta.id.peer, meta.timestamp);
            if meta.timestamp > 0 {
                let ts_ms = meta.timestamp.saturating_mul(1000);
                earliest_ts_ms = Some(match earliest_ts_ms {
                    Some(prev) => prev.min(ts_ms),
                    None => ts_ms,
                });
            }
            if first_commit.is_none_or(|prev| (start_entry.0, start_entry.1) < (prev.0, prev.1)) {
                first_commit = Some(start_entry);
            }
            if last_any_commit.is_none_or(|prev| (end_entry.0, end_entry.1) > (prev.0, prev.1)) {
                last_any_commit = Some(end_entry);
            }
            if !is_non_content_commit_message(meta.message.as_deref())
                && last_content_commit
                    .is_none_or(|prev| (end_entry.0, end_entry.1) > (prev.0, prev.1))
            {
                last_content_commit = Some(end_entry);
            }
            ControlFlow::Continue(())
        });
    }

    let last_commit = last_content_commit.or(last_any_commit);
    let updated_at_ms = if map_updated_at_ms > 0 {
        map_updated_at_ms
    } else {
        last_commit
            .filter(|(_, _, ts)| *ts > 0)
            .map(|(_, _, ts)| ts.saturating_mul(1000))
            .unwrap_or(0)
    };
    let created_at_ms = map_created_at_ms
        .or(earliest_ts_ms)
        .unwrap_or(updated_at_ms);

    let (created_by_id, created_by_name) = if let Some(creator_id) = map_created_by {
        let name = resolve_member_name(&creator_id, people);
        (Some(creator_id), name)
    } else {
        match first_commit {
            Some((_, peer_id, _)) => {
                let (id, name, _) =
                    resolve_author_opt(peer_id, local_author, local_endpoint, local_npub, people);
                (id, name)
            }
            None => (None, None),
        }
    };
    let (updated_by_id, updated_by_name) = match last_commit {
        Some((_, peer_id, _)) => {
            let (id, name, _) =
                resolve_author_opt(peer_id, local_author, local_endpoint, local_npub, people);
            (id, name)
        }
        None => (None, None),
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

pub fn format_agent_session_message(session_id: &str, session_title: Option<&str>) -> String {
    let clean_id: String = session_id
        .trim()
        .chars()
        .filter(|c| !c.is_control() && *c != ':')
        .take(64)
        .collect();
    let clean_title: String = session_title
        .unwrap_or_default()
        .trim()
        .chars()
        .filter(|c| !c.is_control())
        .take(MAX_AGENT_SESSION_TITLE_CHARS)
        .collect();
    if clean_title.is_empty() {
        format!("{AGENT_SESSION_PREFIX}{clean_id}")
    } else {
        format!("{AGENT_SESSION_PREFIX}{clean_id}:{clean_title}")
    }
}

pub fn parse_agent_session_message(message: Option<&str>) -> (Option<String>, Option<String>) {
    let Some(rest) = message.and_then(|msg| msg.strip_prefix(AGENT_SESSION_PREFIX)) else {
        return (None, None);
    };
    let (id, title) = match rest.split_once(':') {
        Some((id, title)) => (id.trim(), title.trim()),
        None => (rest.trim(), ""),
    };
    if id.is_empty() {
        return (None, None);
    }
    let title = if title.is_empty() {
        None
    } else {
        Some(
            title
                .chars()
                .filter(|c| !c.is_control())
                .take(MAX_AGENT_SESSION_TITLE_CHARS)
                .collect(),
        )
    };
    (Some(id.to_owned()), title)
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct NoteChange {
    pub id: String,
    pub timestamp_ms: i64,
    pub author_id: Option<String>,
    pub author_name: Option<String>,
    pub agent_session_id: Option<String>,
    pub agent_session_title: Option<String>,
    pub is_local_device: bool,
    pub is_folder_sync: bool,
    pub is_restore: bool,
    pub markdown: String,
    pub previous_markdown: Option<String>,
    pub added_lines: u32,
    pub removed_lines: u32,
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
        let (agent_session_id, agent_session_title) =
            parse_agent_session_message(meta.message.as_deref());
        let ts_ms = if meta.timestamp > 0 {
            meta.timestamp.saturating_mul(1000)
        } else {
            0
        };
        let tip_id = ID::new(meta.id.peer, end_counter.saturating_sub(1));

        let should_merge = buckets.last().is_some_and(|last| {
            !is_restore
                && !last.is_restore
                && last.peer_id == meta.id.peer
                && last.agent_session_id == agent_session_id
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
                vv: vv.clone(),
            });
        }
    }

    // Bound checkout work while keeping enough headroom for legacy coalescing & one baseline entry.
    let window = limit.saturating_mul(4).max(limit + 2);
    let start_index = buckets.len().saturating_sub(window);
    let slice = &buckets[start_index..];

    let mut versions: Vec<MaterializedVersion> = Vec::with_capacity(slice.len());
    let mut prev_map_ts: Option<i64> = None;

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
                && !last.is_restore
                && last.peer_id == bucket.peer_id
                && last.agent_session_id == bucket.agent_session_id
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
            peer_scopes: BTreeMap::new(),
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
}

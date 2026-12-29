//! Incremental in-memory `SessionRoster` for Mosaico live session properties.
//!
//! Driven directly by Fava2's `.on_change(|change: ObservationChange| ...)`
//! callbacks on `groups`, `profiles`, `statuses`, and watched `channels` so
//! steady-state updates perform zero `EventStore::query` rescans after EOSE.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::sync::{Arc, Mutex};

use fava::ObservationChange;
use fava_primitives::{Event, EventId, PublicKey};
use serde::{Deserialize, Serialize};
use tokio::sync::watch;

use crate::client::{BaseSubKind, all_tag_values};
use crate::provider::{
    DecodedProfile, DecodedStatus, MosaicoSessionPropertyStateDto, decode_profile, decode_status,
    event_tag_rows, normalize_session_handle, now_unix_secs, resolve_handle_for_pubkey,
};

/// Client-owned monotonic revision clock + watch channel that survives
/// `update_local_config` session resets so async waiters never deadlock.
pub struct RosterRevisionClock {
    tx: watch::Sender<u64>,
}

impl Default for RosterRevisionClock {
    fn default() -> Self {
        Self::new()
    }
}

impl RosterRevisionClock {
    pub fn new() -> Self {
        let (tx, _rx) = watch::channel(1u64);
        Self { tx }
    }

    pub fn current(&self) -> u64 {
        *self.tx.borrow()
    }

    pub fn bump(&self) -> u64 {
        let mut next = 0u64;
        self.tx.send_modify(|v| {
            *v += 1;
            next = *v;
        });
        next
    }

    pub fn subscribe(&self) -> watch::Receiver<u64> {
        self.tx.subscribe()
    }
}

/// Wire DTO returned by `query_plugin("session_properties_delta", ...)`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MosaicoSessionPropertiesDeltaDto {
    pub revision: u64,
    pub full_snapshot: bool,
    pub changed: BTreeMap<String, MosaicoSessionPropertyStateDto>,
}

impl MosaicoSessionPropertiesDeltaDto {
    pub fn incomplete(revision: u64, normalized_handles: &[String]) -> Self {
        let mut changed = BTreeMap::new();
        for handle in normalized_handles {
            changed.insert(
                handle.clone(),
                MosaicoSessionPropertyStateDto {
                    unanswered_questions: None,
                    unanswered_count: 0,
                    complete: false,
                },
            );
        }
        Self {
            revision,
            full_snapshot: true,
            changed,
        }
    }
}

#[derive(Debug, Clone)]
struct RosterQuestion {
    event_id: String,
    author_pubkey: PublicKey,
    p_tag_pubkeys: Vec<PublicKey>,
    questions: Vec<nip29_questions::Question>,
}

#[derive(Debug, Clone)]
struct RosterAnswer {
    event_id: String,
    author_pubkey: PublicKey,
    p_tag_pubkeys: Vec<PublicKey>,
    created_at: u64,
    answers: Vec<nip29_questions::QuestionAnswer>,
}

#[derive(Debug, Default)]
struct ChannelRosterState {
    synced: bool,
    questions: HashMap<String, RosterQuestion>,
    question_ids_by_event: HashMap<EventId, String>,
    answers_by_root: HashMap<String, HashMap<EventId, RosterAnswer>>,
    answer_root_by_event: HashMap<EventId, String>,
}

#[derive(Debug, Clone)]
struct HandleTrackedState {
    group_ids: Vec<String>,
    state: MosaicoSessionPropertyStateDto,
    last_changed_rev: u64,
}

#[derive(Default)]
struct RosterInner {
    groups_synced: bool,
    profiles_synced: bool,
    statuses_synced: bool,
    group_events: HashMap<EventId, Arc<Event>>,
    profile_events: HashMap<EventId, Arc<Event>>,
    profiles_by_pk: HashMap<PublicKey, DecodedProfile>,
    backend_pks: HashSet<PublicKey>,
    status_events: HashMap<EventId, Arc<Event>>,
    statuses_by_pk: HashMap<PublicKey, DecodedStatus>,
    channels: HashMap<String, ChannelRosterState>,
    handle_states: HashMap<String, HandleTrackedState>,
    handle_removed_rev: HashMap<String, u64>,
    incremental_event_count: u64,
}

impl RosterInner {
    fn base_synced_flag_mut(&mut self, kind: BaseSubKind) -> &mut bool {
        match kind {
            BaseSubKind::Groups => &mut self.groups_synced,
            BaseSubKind::Profiles => &mut self.profiles_synced,
            BaseSubKind::Statuses => &mut self.statuses_synced,
        }
    }

    fn all_base_synced(&self) -> bool {
        self.groups_synced && self.profiles_synced && self.statuses_synced
    }
}

/// Single incremental session roster owned by a `RelaySession` and sharing
/// `MosaicoNip29Client`'s monotonic `RosterRevisionClock`.
pub struct SessionRoster {
    base_rev: u64,
    clock: Arc<RosterRevisionClock>,
    inner: Mutex<RosterInner>,
}

impl SessionRoster {
    pub fn new(clock: Arc<RosterRevisionClock>) -> Self {
        let base_rev = clock.current();
        Self {
            base_rev,
            clock,
            inner: Mutex::new(RosterInner::default()),
        }
    }

    pub fn apply_groups_change(&self, change: ObservationChange) {
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        inner.incremental_event_count +=
            (change.added_or_updated.len() + change.removed.len()) as u64;
        for id in change.removed.iter() {
            inner.group_events.remove(id);
        }
        for ev in change.added_or_updated.iter() {
            inner.group_events.insert(ev.id, Arc::clone(ev));
        }
    }

    pub fn apply_profiles_change(&self, change: ObservationChange) {
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        inner.incremental_event_count +=
            (change.added_or_updated.len() + change.removed.len()) as u64;
        let mut affected_pks = HashSet::new();
        for id in change.removed.iter() {
            if let Some(ev) = inner.profile_events.remove(id) {
                affected_pks.insert(ev.pubkey);
            }
        }
        for ev in change.added_or_updated.iter() {
            affected_pks.insert(ev.pubkey);
            inner.profile_events.insert(ev.id, Arc::clone(ev));
        }
        if affected_pks.is_empty() {
            return;
        }
        for pk in &affected_pks {
            let latest = inner
                .profile_events
                .values()
                .filter(|ev| ev.pubkey == *pk)
                .map(|ev| decode_profile(ev))
                .max_by_key(|p| p.created_at);
            match latest {
                Some(profile) => {
                    if profile.is_backend {
                        inner.backend_pks.insert(*pk);
                    } else {
                        inner.backend_pks.remove(pk);
                    }
                    inner.profiles_by_pk.insert(*pk, profile);
                }
                None => {
                    inner.profiles_by_pk.remove(pk);
                    inner.backend_pks.remove(pk);
                }
            }
        }
        recompute_handles(&mut inner, &self.clock);
    }

    pub fn apply_statuses_change(&self, change: ObservationChange) {
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        inner.incremental_event_count +=
            (change.added_or_updated.len() + change.removed.len()) as u64;
        let mut affected_pks = HashSet::new();
        for id in change.removed.iter() {
            if let Some(ev) = inner.status_events.remove(id) {
                affected_pks.insert(ev.pubkey);
            }
        }
        for ev in change.added_or_updated.iter() {
            affected_pks.insert(ev.pubkey);
            inner.status_events.insert(ev.id, Arc::clone(ev));
        }
        if affected_pks.is_empty() {
            return;
        }
        for pk in &affected_pks {
            let latest = inner
                .status_events
                .values()
                .filter(|ev| ev.pubkey == *pk)
                .map(|ev| decode_status(ev))
                .max_by_key(|s| s.created_at);
            match latest {
                Some(status) => {
                    inner.statuses_by_pk.insert(*pk, status);
                }
                None => {
                    inner.statuses_by_pk.remove(pk);
                }
            }
        }
        recompute_handles(&mut inner, &self.clock);
    }

    pub fn apply_channel_change(&self, group_id: &str, change: ObservationChange) {
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        inner.incremental_event_count +=
            (change.added_or_updated.len() + change.removed.len()) as u64;
        let ch = inner.channels.entry(group_id.to_string()).or_default();
        let mut qa_changed = false;

        for id in change.removed.iter() {
            if let Some(q_id) = ch.question_ids_by_event.remove(id) {
                ch.questions.remove(&q_id);
                qa_changed = true;
            }
            if let Some(root_id) = ch.answer_root_by_event.remove(id) {
                if let Some(bucket) = ch.answers_by_root.get_mut(&root_id) {
                    if bucket.remove(id).is_some() {
                        qa_changed = true;
                    }
                    if bucket.is_empty() {
                        ch.answers_by_root.remove(&root_id);
                    }
                }
            }
        }

        for ev in change.added_or_updated.iter() {
            let rows = event_tag_rows(ev);
            let questions = nip29_questions::parse_questions(&rows).unwrap_or_default();
            let has_answer = nip29_questions::has_answer_rows(&rows);
            if questions.is_empty() && !has_answer {
                continue;
            }
            let p_tag_pubkeys: Vec<PublicKey> = all_tag_values(ev, "p")
                .into_iter()
                .filter_map(|hex| PublicKey::from_hex(&hex).ok())
                .collect();
            let event_id_hex = ev.id.to_hex();

            if !questions.is_empty() {
                ch.question_ids_by_event.insert(ev.id, event_id_hex.clone());
                ch.questions.insert(
                    event_id_hex.clone(),
                    RosterQuestion {
                        event_id: event_id_hex.clone(),
                        author_pubkey: ev.pubkey,
                        p_tag_pubkeys: p_tag_pubkeys.clone(),
                        questions,
                    },
                );
                qa_changed = true;
            }

            if has_answer {
                if let Ok(contribution) =
                    nip29_questions::AnswerContribution::from_rows(&ev.content, &rows)
                {
                    let root_id = contribution.root_event_id().to_string();
                    ch.answer_root_by_event.insert(ev.id, root_id.clone());
                    ch.answers_by_root.entry(root_id).or_default().insert(
                        ev.id,
                        RosterAnswer {
                            event_id: event_id_hex,
                            author_pubkey: ev.pubkey,
                            p_tag_pubkeys,
                            created_at: ev.created_at.as_secs(),
                            answers: contribution.answers().to_vec(),
                        },
                    );
                    qa_changed = true;
                }
            }
        }

        if qa_changed {
            recompute_handles(&mut inner, &self.clock);
        }
    }

    pub(crate) fn mark_base_synced(&self, kind: BaseSubKind) {
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        let flag = inner.base_synced_flag_mut(kind);
        if !*flag {
            *flag = true;
            recompute_handles(&mut inner, &self.clock);
        }
    }

    pub(crate) fn mark_base_unsynced(&self, kind: BaseSubKind) {
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        let flag = inner.base_synced_flag_mut(kind);
        if *flag {
            *flag = false;
            recompute_handles(&mut inner, &self.clock);
        }
    }

    pub fn references_channel(&self, group_id: &str) -> bool {
        let Ok(inner) = self.inner.lock() else {
            return false;
        };
        inner
            .handle_states
            .values()
            .any(|tracked| tracked.group_ids.iter().any(|gid| gid == group_id))
    }

    pub fn mark_channel_synced(&self, group_id: &str) {
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        let ch = inner.channels.entry(group_id.to_string()).or_default();
        if !ch.synced {
            ch.synced = true;
            recompute_handles(&mut inner, &self.clock);
        }
    }

    pub fn mark_channel_unsynced(&self, group_id: &str) {
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        let changed = match inner.channels.get_mut(group_id) {
            Some(ch) if ch.synced => {
                ch.synced = false;
                true
            }
            _ => false,
        };
        if changed {
            recompute_handles(&mut inner, &self.clock);
        }
    }

    /// Returns unique channel `group_id`s currently referenced by any of `normalized_handles`.
    pub fn group_ids_for_handles(&self, normalized_handles: &[String]) -> Vec<String> {
        let Ok(inner) = self.inner.lock() else {
            return Vec::new();
        };
        let mut gids = BTreeSet::new();
        for handle in normalized_handles {
            if let Some(tracked) = inner.handle_states.get(handle) {
                for gid in &tracked.group_ids {
                    gids.insert(gid.clone());
                }
            }
        }
        gids.into_iter().collect()
    }

    /// Computes a full snapshot (when `since_revision == 0 || since_revision < base_rev`)
    /// or an exact per-handle delta strictly from the incremental in-memory roster.
    pub fn delta(
        &self,
        normalized_handles: &[String],
        since_revision: u64,
    ) -> MosaicoSessionPropertiesDeltaDto {
        let Ok(mut inner) = self.inner.lock() else {
            return MosaicoSessionPropertiesDeltaDto::incomplete(
                self.clock.current(),
                normalized_handles,
            );
        };
        // Re-check NIP-40 expirations in memory (O(statuses), zero Fava queries).
        recompute_handles(&mut inner, &self.clock);
        let current_rev = self.clock.current();
        let full_snapshot = since_revision == 0 || since_revision < self.base_rev;
        let mut changed = BTreeMap::new();

        for handle in normalized_handles {
            if let Some(tracked) = inner.handle_states.get(handle) {
                if full_snapshot || tracked.last_changed_rev > since_revision {
                    changed.insert(handle.clone(), tracked.state.clone());
                }
            } else if full_snapshot
                || inner
                    .handle_removed_rev
                    .get(handle)
                    .is_some_and(|&rev| rev > since_revision)
            {
                changed.insert(
                    handle.clone(),
                    MosaicoSessionPropertyStateDto {
                        unanswered_questions: None,
                        unanswered_count: 0,
                        complete: false,
                    },
                );
            }
        }

        MosaicoSessionPropertiesDeltaDto {
            revision: current_rev,
            full_snapshot,
            changed,
        }
    }

    #[cfg(test)]
    pub fn incremental_event_count(&self) -> u64 {
        self.inner
            .lock()
            .map(|g| g.incremental_event_count)
            .unwrap_or(0)
    }
}

fn recompute_handles(inner: &mut RosterInner, clock: &RosterRevisionClock) {
    let now = now_unix_secs();
    let base_synced = inner.all_base_synced();
    let mut next_entries: HashMap<
        String,
        (
            (u64, PublicKey),
            Vec<String>,
            MosaicoSessionPropertyStateDto,
        ),
    > = HashMap::new();

    for (pk, st) in &inner.statuses_by_pk {
        if st.expiration != 0 && st.expiration <= now {
            continue;
        }
        if inner.backend_pks.contains(pk) {
            continue;
        }
        let profile = inner.profiles_by_pk.get(pk);
        let raw_handle = profile
            .map(|p| p.handle.as_str())
            .filter(|h| !h.is_empty() && !h.starts_with("npub1"))
            .or_else(|| (!st.slug_hint.is_empty()).then_some(st.slug_hint.as_str()))
            .map(ToString::to_string)
            .unwrap_or_else(|| resolve_handle_for_pubkey(pk, &inner.profiles_by_pk));
        let handle = normalize_session_handle(&raw_handle);
        if handle.is_empty() {
            continue;
        }

        let candidate_rank = (st.created_at, *pk);
        if let Some((existing_rank, _, _)) = next_entries.get(&handle) {
            if *existing_rank >= candidate_rank {
                continue;
            }
        }

        let state = if !base_synced || st.channels_h.is_empty() {
            MosaicoSessionPropertyStateDto {
                unanswered_questions: None,
                unanswered_count: 0,
                complete: false,
            }
        } else {
            let mut complete = true;
            let mut seen_q_ids: HashSet<String> = HashSet::new();
            let mut unanswered_count: usize = 0;

            for gid in &st.channels_h {
                let Some(ch) = inner.channels.get(gid) else {
                    complete = false;
                    continue;
                };
                if !ch.synced {
                    complete = false;
                    continue;
                }
                for q in ch.questions.values() {
                    if q.author_pubkey != *pk {
                        continue;
                    }
                    if inner.backend_pks.contains(&q.author_pubkey)
                        || q.p_tag_pubkeys
                            .iter()
                            .any(|p| inner.backend_pks.contains(p))
                    {
                        continue;
                    }
                    let answered = ch
                        .answers_by_root
                        .get(&q.event_id)
                        .map(|answers| {
                            let candidates: Vec<nip29_questions::AnswerBundle> = answers
                                .values()
                                .filter(|a| {
                                    !inner.backend_pks.contains(&a.author_pubkey)
                                        && !a
                                            .p_tag_pubkeys
                                            .iter()
                                            .any(|p| inner.backend_pks.contains(p))
                                })
                                .map(|a| nip29_questions::AnswerBundle {
                                    event_id: a.event_id.clone(),
                                    author: resolve_handle_for_pubkey(
                                        &a.author_pubkey,
                                        &inner.profiles_by_pk,
                                    ),
                                    created_at: a.created_at,
                                    answers: a.answers.clone(),
                                })
                                .collect();
                            nip29_questions::select_answer(&q.questions, candidates).is_some()
                        })
                        .unwrap_or(false);

                    if !answered && seen_q_ids.insert(q.event_id.clone()) {
                        unanswered_count += 1;
                    }
                }
            }

            if complete {
                MosaicoSessionPropertyStateDto {
                    unanswered_questions: Some(unanswered_count > 0),
                    unanswered_count,
                    complete: true,
                }
            } else {
                MosaicoSessionPropertyStateDto {
                    unanswered_questions: None,
                    unanswered_count: 0,
                    complete: false,
                }
            }
        };

        next_entries.insert(handle, (candidate_rank, st.channels_h.clone(), state));
    }

    let mut changed_handles: Vec<String> = Vec::new();
    for (handle, (_, group_ids, state)) in &next_entries {
        let needs_update = match inner.handle_states.get(handle) {
            Some(prev) => prev.state != *state || prev.group_ids != *group_ids,
            None => true,
        };
        if needs_update {
            changed_handles.push(handle.clone());
        }
    }
    let removed_handles: Vec<String> = inner
        .handle_states
        .keys()
        .filter(|h| !next_entries.contains_key(*h))
        .cloned()
        .collect();

    if changed_handles.is_empty() && removed_handles.is_empty() {
        return;
    }

    let new_rev = clock.bump();
    for handle in removed_handles {
        inner.handle_states.remove(&handle);
        inner.handle_removed_rev.insert(handle, new_rev);
    }
    for handle in changed_handles {
        if let Some((_, group_ids, state)) = next_entries.remove(&handle) {
            inner.handle_removed_rev.remove(&handle);
            inner.handle_states.insert(
                handle,
                HandleTrackedState {
                    group_ids,
                    state,
                    last_changed_rev: new_rev,
                },
            );
        }
    }
}

//! Incremental in-memory `SessionRoster` for Mosaico live session properties.
//!
//! Driven directly by Fava2's `.on_change_admitted(|change: ObservationChange| ...)`
//! callbacks on `groups`, `profiles`, `statuses`, and watched `channels` so
//! steady-state updates recompute only affected handles and perform zero
//! `EventStore::query` rescans after EOSE.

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

fn bump_rev(tx: &watch::Sender<u64>) -> u64 {
    let mut next = 0u64;
    tx.send_modify(|v| {
        *v += 1;
        next = *v;
    });
    next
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
    pk_to_handle: HashMap<PublicKey, String>,
    handle_to_pks: HashMap<String, HashSet<PublicKey>>,
    channel_to_handles: HashMap<String, HashSet<String>>,
    handle_expirations: HashMap<String, u64>,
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

    fn resolve_handle(&self, pk: &PublicKey, st: &DecodedStatus) -> String {
        let profile = self.profiles_by_pk.get(pk);
        let raw_handle = profile
            .map(|p| p.handle.as_str())
            .filter(|h| !h.is_empty() && !h.starts_with("npub1"))
            .or_else(|| (!st.slug_hint.is_empty()).then_some(st.slug_hint.as_str()))
            .map(ToString::to_string)
            .unwrap_or_else(|| resolve_handle_for_pubkey(pk, &self.profiles_by_pk));
        normalize_session_handle(&raw_handle)
    }

    fn update_pk_handle_index(&mut self, pk: PublicKey) -> HashSet<String> {
        let mut affected = HashSet::new();
        if let Some(old_handle) = self.pk_to_handle.remove(&pk) {
            if let Some(set) = self.handle_to_pks.get_mut(&old_handle) {
                set.remove(&pk);
                if set.is_empty() {
                    self.handle_to_pks.remove(&old_handle);
                }
            }
            affected.insert(old_handle);
        }
        if !self.backend_pks.contains(&pk) {
            if let Some(st) = self.statuses_by_pk.get(&pk) {
                let handle = self.resolve_handle(&pk, st);
                if !handle.is_empty() {
                    self.pk_to_handle.insert(pk, handle.clone());
                    self.handle_to_pks
                        .entry(handle.clone())
                        .or_default()
                        .insert(pk);
                    affected.insert(handle);
                }
            }
        }
        affected
    }

    fn set_channel_membership(&mut self, handle: &str, old_gids: &[String], new_gids: &[String]) {
        for gid in old_gids {
            if let Some(set) = self.channel_to_handles.get_mut(gid) {
                set.remove(handle);
                if set.is_empty() {
                    self.channel_to_handles.remove(gid);
                }
            }
        }
        for gid in new_gids {
            self.channel_to_handles
                .entry(gid.clone())
                .or_default()
                .insert(handle.to_string());
        }
    }
}

/// Single incremental session roster owned by a `RelaySession` and sharing
/// `MosaicoNip29Client`'s monotonic revision watch sender.
pub struct SessionRoster {
    base_rev: u64,
    rev_tx: Arc<watch::Sender<u64>>,
    inner: Mutex<RosterInner>,
}

impl SessionRoster {
    pub fn new(rev_tx: Arc<watch::Sender<u64>>) -> Self {
        let base_rev = *rev_tx.borrow();
        Self {
            base_rev,
            rev_tx,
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
        let mut backend_changed = false;
        for pk in &affected_pks {
            let was_backend = inner.backend_pks.contains(pk);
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
                    if was_backend != profile.is_backend {
                        backend_changed = true;
                    }
                    inner.profiles_by_pk.insert(*pk, profile);
                }
                None => {
                    inner.profiles_by_pk.remove(pk);
                    if inner.backend_pks.remove(pk) {
                        backend_changed = true;
                    }
                }
            }
        }
        if backend_changed {
            // Backend pubkey classification can affect question/answer filtering across channels.
            let mut affected_handles: HashSet<String> =
                inner.handle_states.keys().cloned().collect();
            for pk in &affected_pks {
                affected_handles.extend(inner.update_pk_handle_index(*pk));
            }
            recompute_specific_handles(&mut inner, &self.rev_tx, &affected_handles);
        } else {
            let mut affected_handles = HashSet::new();
            for pk in &affected_pks {
                affected_handles.extend(inner.update_pk_handle_index(*pk));
            }
            recompute_specific_handles(&mut inner, &self.rev_tx, &affected_handles);
        }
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
        let mut affected_handles = HashSet::new();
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
            affected_handles.extend(inner.update_pk_handle_index(*pk));
        }
        recompute_specific_handles(&mut inner, &self.rev_tx, &affected_handles);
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
            recompute_handles_for_channel(&mut inner, &self.rev_tx, group_id);
        }
    }

    pub(crate) fn mark_base_synced(&self, kind: BaseSubKind) {
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        let flag = inner.base_synced_flag_mut(kind);
        if !*flag {
            *flag = true;
            let all_handles: HashSet<String> = inner
                .handle_to_pks
                .keys()
                .chain(inner.handle_states.keys())
                .cloned()
                .collect();
            recompute_specific_handles(&mut inner, &self.rev_tx, &all_handles);
        }
    }

    pub(crate) fn mark_base_unsynced(&self, kind: BaseSubKind) {
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        let flag = inner.base_synced_flag_mut(kind);
        if *flag {
            *flag = false;
            let all_handles: HashSet<String> = inner
                .handle_to_pks
                .keys()
                .chain(inner.handle_states.keys())
                .cloned()
                .collect();
            recompute_specific_handles(&mut inner, &self.rev_tx, &all_handles);
        }
    }

    pub fn references_channel(&self, group_id: &str) -> bool {
        let Ok(inner) = self.inner.lock() else {
            return false;
        };
        inner
            .channel_to_handles
            .get(group_id)
            .is_some_and(|handles| !handles.is_empty())
    }

    pub fn mark_channel_synced(&self, group_id: &str) {
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        let ch = inner.channels.entry(group_id.to_string()).or_default();
        if !ch.synced {
            ch.synced = true;
            recompute_handles_for_channel(&mut inner, &self.rev_tx, group_id);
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
            recompute_handles_for_channel(&mut inner, &self.rev_tx, group_id);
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
                *self.rev_tx.borrow(),
                normalized_handles,
            );
        };
        // Reap only handles whose NIP-40 expiration timestamp has elapsed (O(expiring)).
        reap_expired_handles(&mut inner, &self.rev_tx);
        let current_rev = *self.rev_tx.borrow();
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

fn recompute_handles_for_channel(
    inner: &mut RosterInner,
    rev_tx: &watch::Sender<u64>,
    group_id: &str,
) {
    let Some(handles) = inner.channel_to_handles.get(group_id).cloned() else {
        return;
    };
    recompute_specific_handles(inner, rev_tx, &handles);
}

fn reap_expired_handles(inner: &mut RosterInner, rev_tx: &watch::Sender<u64>) {
    let now = now_unix_secs();
    let expired: HashSet<String> = inner
        .handle_expirations
        .iter()
        .filter(|(_, exp)| **exp <= now)
        .map(|(h, _)| h.clone())
        .collect();
    if !expired.is_empty() {
        recompute_specific_handles(inner, rev_tx, &expired);
    }
}

fn compute_handle_state(
    inner: &RosterInner,
    handle: &str,
    now: u64,
) -> Option<(Vec<String>, u64, MosaicoSessionPropertyStateDto)> {
    let pks = inner.handle_to_pks.get(handle)?;
    let mut best: Option<((u64, PublicKey), &DecodedStatus)> = None;
    for pk in pks {
        if inner.backend_pks.contains(pk) {
            continue;
        }
        let Some(st) = inner.statuses_by_pk.get(pk) else {
            continue;
        };
        if st.expiration != 0 && st.expiration <= now {
            continue;
        }
        let rank = (st.created_at, *pk);
        if best.as_ref().is_none_or(|(best_rank, _)| rank > *best_rank) {
            best = Some((rank, st));
        }
    }
    let ((_, pk), st) = best?;
    let base_synced = inner.all_base_synced();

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
                if q.author_pubkey != pk {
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

    Some((st.channels_h.clone(), st.expiration, state))
}

fn recompute_specific_handles(
    inner: &mut RosterInner,
    rev_tx: &watch::Sender<u64>,
    handles: &HashSet<String>,
) {
    if handles.is_empty() {
        return;
    }
    let now = now_unix_secs();
    let mut updates: Vec<(String, Vec<String>, u64, MosaicoSessionPropertyStateDto)> = Vec::new();
    let mut removals: Vec<String> = Vec::new();

    for handle in handles {
        match compute_handle_state(inner, handle, now) {
            Some((group_ids, expiration, state)) => {
                let needs_update = match inner.handle_states.get(handle) {
                    Some(prev) => prev.state != state || prev.group_ids != group_ids,
                    None => true,
                };
                if needs_update {
                    updates.push((handle.clone(), group_ids, expiration, state));
                } else if expiration != 0 {
                    inner.handle_expirations.insert(handle.clone(), expiration);
                } else {
                    inner.handle_expirations.remove(handle);
                }
            }
            None => {
                if inner.handle_states.contains_key(handle) {
                    removals.push(handle.clone());
                } else {
                    inner.handle_expirations.remove(handle);
                }
            }
        }
    }

    if updates.is_empty() && removals.is_empty() {
        return;
    }

    let new_rev = bump_rev(rev_tx);
    for handle in removals {
        if let Some(prev) = inner.handle_states.remove(&handle) {
            inner.set_channel_membership(&handle, &prev.group_ids, &[]);
        }
        inner.handle_expirations.remove(&handle);
        inner.handle_removed_rev.insert(handle, new_rev);
    }
    for (handle, group_ids, expiration, state) in updates {
        let old_gids = inner
            .handle_states
            .get(&handle)
            .map(|prev| prev.group_ids.clone())
            .unwrap_or_default();
        inner.set_channel_membership(&handle, &old_gids, &group_ids);
        if expiration != 0 {
            inner.handle_expirations.insert(handle.clone(), expiration);
        } else {
            inner.handle_expirations.remove(&handle);
        }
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

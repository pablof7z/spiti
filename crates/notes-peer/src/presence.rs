use std::{
    collections::{BTreeMap, HashMap, VecDeque},
    sync::Mutex,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use anyhow::{Result, bail, ensure};
use iroh::{EndpointId, endpoint::Connection};
use loro::LoroValue;
use loro_internal::awareness::EphemeralStore;
use loro_protocol::{
    BatchId, CrdtType, JoinErrorCode, Permission, ProtocolMessage, UpdateStatusCode,
};
use serde::{Deserialize, Serialize};
use tokio::{
    sync::watch,
    time::{Instant, interval_at, sleep_until},
};
use uuid::Uuid;

use crate::{
    session::{IncomingRoom, next},
    transport::PeerStream,
};

pub(crate) const GROUP_PRESENCE_ROOM: &str = "presence/group";
pub(crate) const PUSH_V2: &[u8] = b"push/2";

const KIND: CrdtType = CrdtType::LoroEphemeralStore;
const LEASE: Duration = Duration::from_secs(8);
// Each ordered stream frame has its own temporary codec store. The stream
// lease expires presence using local monotonic time, regardless of clock skew.
const FRAME_STORE_TIMEOUT: i64 = i64::MAX;
const HEARTBEAT: Duration = Duration::from_secs(2);
const UPDATE_INTERVAL: Duration = Duration::from_millis(16);
const PRESENCE_LIMIT_V2: usize = 32 * 1024;
const MAX_IN_FLIGHT: usize = 8;
const MAX_ACTIVE_SLOTS_PER_PEER: usize = 64;
const MAX_RECENT_NOTES_PER_PEER: usize = 64;
const RECENT_WINDOW_MS: u64 = 60 * 60 * 1000;
const MAX_FUTURE_SKEW_MS: u64 = 60 * 1000;

#[derive(
    Clone, Debug, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize, uniffi::Enum,
)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Presentity {
    /// The household member owning the authenticated transport EndpointId.
    Member,
    /// A delegated external actor carried by an authorized host peer (e.g. spiti daemon).
    External {
        system: String,
        id: String,
        name: String,
    },
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum PresenceActivity {
    Viewing,
    Editing,
    Working { status: Option<String> },
}

/// A replacement in the pre-edit note body. All three lengths and offsets use UTF-16.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct EditTarget {
    pub start: u32,
    pub end: u32,
    pub inserted: u32,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PeerPresence {
    pub endpoint: String,
    pub presentity: Presentity,
    pub name: String,
    pub editing: bool,
    pub activity: PresenceActivity,
    pub selection_start: Option<u32>,
    pub selection_end: Option<u32>,
    #[uniffi(default = [])]
    pub edit_targets: Vec<EditTarget>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NotePresenceSummary {
    pub room: String,
    pub active: Vec<PeerPresence>,
    pub last_seen_ms: u64,
    pub last_endpoint: String,
    pub last_presentity: Presentity,
    pub last_name: String,
}

pub const ACTIVE_PRESENCE_PROPERTY_KEY: &str = "active_presence";

impl NotePresenceSummary {
    pub(crate) fn properties(
        &self,
    ) -> HashMap<String, crate::property_schema::PropertyObservation> {
        use crate::property_schema::{FfiPropertyType, PropertyObservation, PropertyProvider};
        let mut seen = std::collections::HashSet::new();
        let names = self
            .active
            .iter()
            .map(|peer| peer.name.trim())
            .filter(|name| !name.is_empty() && seen.insert(name.to_lowercase()))
            .collect::<Vec<_>>();
        if names.is_empty() {
            return HashMap::new();
        }
        HashMap::from([(
            ACTIVE_PRESENCE_PROPERTY_KEY.to_owned(),
            PropertyObservation {
                raw: names.join(", "),
                property_type: FfiPropertyType::String,
                provider: PropertyProvider::Presence,
            },
        )])
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
struct GroupSlotWire {
    room: String,
    session: Uuid,
    presentity: Presentity,
    name: String,
    editing: bool,
    activity: PresenceActivity,
    #[serde(default)]
    selection_start: Option<u32>,
    #[serde(default)]
    selection_end: Option<u32>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    edit_targets: Vec<EditTarget>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
struct RecentWire {
    room: String,
    last_seen_ms: u64,
    presentity: Presentity,
    name: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
struct GroupFrame {
    #[serde(default)]
    slots: Vec<GroupSlotWire>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    ready: BTreeMap<Uuid, (Uuid, String)>,
    #[serde(default)]
    recent: Vec<RecentWire>,
}

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum SlotKey {
    LocalMember,
    External {
        room: String,
        system: String,
        id: String,
    },
}

#[derive(Clone, Debug)]
struct LocalSlot {
    room: String,
    session: Uuid,
    presentity: Presentity,
    name: String,
    editing: bool,
    activity: PresenceActivity,
    selection_start: Option<u32>,
    selection_end: Option<u32>,
    edit_targets: Vec<EditTarget>,
    expires_at: Option<Instant>,
}

#[derive(Default)]
struct RemoteGroup {
    frame: GroupFrame,
}

#[derive(Default)]
struct PresenceState {
    ready: BTreeMap<Uuid, (Uuid, String)>,
    own_endpoint: Option<EndpointId>,
    viewed_room: Option<String>,
    local_slots: BTreeMap<SlotKey, LocalSlot>,
    local_recent: BTreeMap<String, RecentWire>,
    remote_group: BTreeMap<EndpointId, RemoteGroup>,
}

/// A short-lived edit announcement. Each viewer confirms its own input was saved.
pub struct EditPreview {
    session: Uuid,
    pub observed: bool,
    viewers: Vec<(Option<EndpointId>, Uuid)>,
}

pub(crate) struct Presence {
    state: Mutex<PresenceState>,
    local_group_rev: watch::Sender<u64>,
    preview_ready_rev: watch::Sender<u64>,
    visible: watch::Sender<(u64, Vec<PeerPresence>)>,
    group_summary: watch::Sender<(u64, Vec<NotePresenceSummary>)>,
}

impl Default for Presence {
    fn default() -> Self {
        Self {
            state: Mutex::default(),
            local_group_rev: watch::Sender::new(0),
            preview_ready_rev: watch::Sender::new(0),
            visible: watch::Sender::new((0, Vec::new())),
            group_summary: watch::Sender::new((0, Vec::new())),
        }
    }
}

impl Presence {
    pub fn set_own_endpoint(&self, endpoint: EndpointId) {
        if let Ok(mut state) = self.state.lock() {
            state.own_endpoint = Some(endpoint);
            self.publish_locked(&state);
        }
    }

    pub fn edit(
        &self,
        room: Option<String>,
        name: &str,
        editing: bool,
        selection_start: Option<u32>,
        selection_end: Option<u32>,
    ) {
        let Ok(mut state) = self.state.lock() else {
            return;
        };
        let now_ms = unix_now_ms();
        let prev_room = state
            .local_slots
            .get(&SlotKey::LocalMember)
            .map(|slot| slot.room.clone());
        let session = state
            .local_slots
            .get(&SlotKey::LocalMember)
            .filter(|slot| Some(&slot.room) == room.as_ref())
            .map(|slot| slot.session)
            .unwrap_or_else(Uuid::new_v4);
        let clean_name = sanitize_label(name, 60);
        let display_name = if clean_name.is_empty() {
            "Household member".into()
        } else {
            clean_name
        };
        let (selection_start, selection_end) = selection(selection_start, selection_end);
        state.viewed_room = room.clone();

        if let Some(prev) = prev_room
            && Some(&prev) != room.as_ref()
            && let Some((prev_presentity, prev_name)) = state
                .local_slots
                .get(&SlotKey::LocalMember)
                .map(|slot| (slot.presentity.clone(), slot.name.clone()))
        {
            record_recent(
                &mut state.local_recent,
                prev,
                now_ms,
                prev_presentity,
                prev_name,
            );
        }

        if let Some(room) = room {
            let activity = if editing {
                PresenceActivity::Editing
            } else {
                PresenceActivity::Viewing
            };
            state.local_slots.insert(
                SlotKey::LocalMember,
                LocalSlot {
                    room: room.clone(),
                    session,
                    presentity: Presentity::Member,
                    name: display_name.clone(),
                    editing,
                    activity,
                    selection_start,
                    selection_end,
                    edit_targets: Vec::new(),
                    expires_at: None,
                },
            );
            record_recent(
                &mut state.local_recent,
                room,
                now_ms,
                Presentity::Member,
                display_name,
            );
        } else {
            state.local_slots.remove(&SlotKey::LocalMember);
        }

        prune_recent(&mut state.local_recent, now_ms);
        self.bump_local_group();
        self.publish_locked(&state);
    }

    pub fn select(&self, start: Option<u32>, end: Option<u32>) {
        let Ok(mut state) = self.state.lock() else {
            return;
        };
        let (start, end) = selection(start, end);
        let Some(slot) = state.local_slots.get_mut(&SlotKey::LocalMember) else {
            return;
        };
        if (slot.selection_start, slot.selection_end) == (start, end) {
            return;
        }
        slot.selection_start = start;
        slot.selection_end = end;
        self.bump_local_group();
    }

    pub fn publish_external(
        &self,
        room: String,
        system: String,
        id: String,
        name: String,
        activity: PresenceActivity,
        ttl: Duration,
    ) -> Result<()> {
        self.publish_external_selection(room, system, id, name, activity, ttl, Vec::new())?;
        Ok(())
    }

    pub(crate) fn publish_external_selection(
        &self,
        room: String,
        system: String,
        id: String,
        name: String,
        activity: PresenceActivity,
        ttl: Duration,
        edit_targets: Vec<EditTarget>,
    ) -> Result<EditPreview> {
        ensure!(room.starts_with("note/"), "invalid presence room");
        let system = validate_system(&system)?;
        let id = validate_id(&id)?;
        let name = validate_name(&name)?;
        let activity = validate_activity(activity)?;
        ensure!(!ttl.is_zero(), "presence lease TTL must be positive");

        let mut state = self
            .state
            .lock()
            .map_err(|_| anyhow::anyhow!("presence unavailable"))?;
        let now_instant = Instant::now();
        let now_ms = unix_now_ms();
        reap_expired_locked(&mut state, now_instant, now_ms);

        let key = SlotKey::External {
            room: room.clone(),
            system: system.clone(),
            id: id.clone(),
        };
        if !state.local_slots.contains_key(&key) {
            ensure!(
                state.local_slots.len() < MAX_ACTIVE_SLOTS_PER_PEER,
                "too many active presence slots"
            );
        }
        let range = edit_targets.first().map(|t| (t.start, t.end));
        let session = state
            .local_slots
            .get(&key)
            .filter(|_| range.is_none())
            .map(|s| s.session)
            .unwrap_or_else(Uuid::new_v4);
        let mut viewers = Vec::new();
        if let Some(slot) = state.local_slots.get(&SlotKey::LocalMember)
            && slot.room == room
        {
            viewers.push((None, slot.session));
        }
        let mut observed = !viewers.is_empty()
            || state
                .local_slots
                .iter()
                .any(|(k, slot)| k != &key && slot.room == room);
        for (endpoint, remote) in &state.remote_group {
            for slot in &remote.frame.slots {
                if slot.room != room {
                    continue;
                }
                observed = true;
                if slot.presentity == Presentity::Member {
                    viewers.push((Some(*endpoint), slot.session));
                }
            }
        }
        let presentity = Presentity::External {
            system,
            id,
            name: name.clone(),
        };
        let editing = matches!(
            activity,
            PresenceActivity::Editing | PresenceActivity::Working { .. }
        );
        state.local_slots.insert(
            key,
            LocalSlot {
                room: room.clone(),
                session,
                presentity: presentity.clone(),
                name: name.clone(),
                editing,
                activity,
                selection_start: range.map(|r| r.0),
                selection_end: range.map(|r| r.1),
                edit_targets,
                expires_at: Some(now_instant + ttl),
            },
        );
        record_recent(&mut state.local_recent, room, now_ms, presentity, name);
        prune_recent(&mut state.local_recent, now_ms);
        self.bump_local_group();
        self.publish_locked(&state);
        Ok(EditPreview {
            session,
            observed,
            viewers,
        })
    }

    pub fn acknowledge_previews(&self, room: &str, markdown: &str) {
        let Ok(mut state) = self.state.lock() else {
            return;
        };
        let Some(member) = state
            .local_slots
            .get(&SlotKey::LocalMember)
            .filter(|s| s.room == room)
        else {
            return;
        };
        let member = member.session;
        let digest = blake3::hash(markdown.as_bytes()).to_hex().to_string();
        let ids = state
            .local_slots
            .values()
            .filter(|s| {
                s.room == room && s.selection_start.is_some() && s.presentity != Presentity::Member
            })
            .map(|s| s.session)
            .chain(
                state
                    .remote_group
                    .values()
                    .flat_map(|g| &g.frame.slots)
                    .filter(|s| {
                        s.room == room
                            && s.selection_start.is_some()
                            && s.presentity != Presentity::Member
                    })
                    .map(|s| s.session),
            );
        let next = ids
            .take(MAX_ACTIVE_SLOTS_PER_PEER)
            .map(|id| (id, (member, digest.clone())))
            .collect();
        if state.ready != next {
            state.ready = next;
            self.bump_local_group();
            self.bump_preview_ready();
        }
    }

    pub fn preview_ready(&self, preview: &EditPreview, markdown: &str) -> bool {
        let Ok(state) = self.state.lock() else {
            return false;
        };
        let digest = blake3::hash(markdown.as_bytes()).to_hex().to_string();
        preview.viewers.iter().all(|(endpoint, member)| {
            let ready = if endpoint.is_none() {
                Some(&state.ready)
            } else {
                endpoint
                    .and_then(|id| state.remote_group.get(&id))
                    .map(|g| &g.frame.ready)
            };
            ready
                .and_then(|r| r.get(&preview.session))
                .is_some_and(|(m, d)| m == member && d == &digest)
        })
    }

    pub(crate) fn finish_preview(&self, preview: &EditPreview) {
        if let Ok(mut state) = self.state.lock() {
            state
                .local_slots
                .retain(|_, slot| slot.session != preview.session);
            state.ready.remove(&preview.session);
            self.bump_local_group();
            self.publish_locked(&state);
        }
    }

    pub fn clear_external(&self, room: &str, system: &str, id: &str) -> bool {
        let Ok(mut state) = self.state.lock() else {
            return false;
        };
        let key = SlotKey::External {
            room: room.to_string(),
            system: system.trim().to_ascii_lowercase(),
            id: id.trim().to_string(),
        };
        let Some(removed) = state.local_slots.remove(&key) else {
            return false;
        };
        let now_ms = unix_now_ms();
        record_recent(
            &mut state.local_recent,
            removed.room,
            now_ms,
            removed.presentity,
            removed.name,
        );
        prune_recent(&mut state.local_recent, now_ms);
        self.bump_local_group();
        self.publish_locked(&state);
        true
    }

    pub fn clear_all_local(&self) {
        let Ok(mut state) = self.state.lock() else {
            return;
        };
        let now_ms = unix_now_ms();
        let removed: Vec<LocalSlot> = state.local_slots.values().cloned().collect();
        state.local_slots.clear();
        state.viewed_room = None;
        for slot in removed {
            record_recent(
                &mut state.local_recent,
                slot.room,
                now_ms,
                slot.presentity,
                slot.name,
            );
        }
        prune_recent(&mut state.local_recent, now_ms);
        self.bump_local_group();
        self.publish_locked(&state);
    }

    pub fn next_local_expiry(&self) -> Option<Instant> {
        let state = self.state.lock().ok()?;
        state
            .local_slots
            .values()
            .filter_map(|slot| slot.expires_at)
            .min()
    }

    pub fn reap_expired_local(&self) -> bool {
        let Ok(mut state) = self.state.lock() else {
            return false;
        };
        let changed = reap_expired_locked(&mut state, Instant::now(), unix_now_ms());
        if changed {
            self.bump_local_group();
            self.publish_locked(&state);
        }
        changed
    }

    pub fn local_group_changes(&self) -> watch::Receiver<u64> {
        self.local_group_rev.subscribe()
    }

    fn local_group_frame(&self) -> GroupFrame {
        let Ok(mut state) = self.state.lock() else {
            return GroupFrame::default();
        };
        let now_instant = Instant::now();
        let now_ms = unix_now_ms();
        if reap_expired_locked(&mut state, now_instant, now_ms) {
            self.publish_locked(&state);
        }
        prune_recent(&mut state.local_recent, now_ms);
        let slots = state
            .local_slots
            .values()
            .take(MAX_ACTIVE_SLOTS_PER_PEER)
            .map(|slot| GroupSlotWire {
                room: slot.room.clone(),
                session: slot.session,
                presentity: slot.presentity.clone(),
                name: slot.name.clone(),
                editing: slot.editing,
                activity: slot.activity.clone(),
                selection_start: slot.selection_start,
                selection_end: slot.selection_end,
                edit_targets: slot.edit_targets.clone(),
            })
            .collect();
        let mut recent: Vec<RecentWire> = state.local_recent.values().cloned().collect();
        recent.sort_by(|a, b| {
            b.last_seen_ms
                .cmp(&a.last_seen_ms)
                .then_with(|| a.room.cmp(&b.room))
        });
        recent.truncate(MAX_RECENT_NOTES_PER_PEER);
        GroupFrame {
            slots,
            recent,
            ready: state.ready.clone(),
        }
    }

    pub fn visible(&self) -> Vec<PeerPresence> {
        let _ = self.reap_expired_local();
        self.visible.borrow().1.clone()
    }

    pub fn group_summaries(&self) -> Vec<NotePresenceSummary> {
        let _ = self.reap_expired_local();
        self.group_summary.borrow().1.clone()
    }

    pub async fn changed(&self, after: u64) -> u64 {
        let mut visible = self.visible.subscribe();
        visible
            .wait_for(|(revision, _)| *revision != after)
            .await
            .expect("presence owns the sender")
            .0
    }

    pub async fn group_changed(&self, after: u64) -> u64 {
        let mut summary = self.group_summary.subscribe();
        summary
            .wait_for(|(revision, _)| *revision != after)
            .await
            .expect("presence owns the sender")
            .0
    }

    pub fn preview_ready_revision(&self) -> u64 {
        *self.preview_ready_rev.borrow()
    }

    pub async fn preview_ready_changed(&self, after: u64) -> u64 {
        let mut ready = self.preview_ready_rev.subscribe();
        *ready
            .wait_for(|revision| *revision != after)
            .await
            .expect("presence owns the sender")
    }

    pub fn interrupt_wait(&self) {
        self.visible
            .send_modify(|(revision, _)| *revision = revision.wrapping_add(1));
        self.group_summary
            .send_modify(|(revision, _)| *revision = revision.wrapping_add(1));
        self.bump_preview_ready();
    }

    fn bump_preview_ready(&self) {
        self.preview_ready_rev
            .send_modify(|revision| *revision = revision.wrapping_add(1));
    }

    fn bump_local_group(&self) {
        self.local_group_rev
            .send_modify(|rev| *rev = rev.wrapping_add(1));
    }

    fn publish_locked(&self, state: &PresenceState) {
        let now_ms = unix_now_ms();
        let cutoff_ms = now_ms.saturating_sub(RECENT_WINDOW_MS);

        // 1. Build fine-grained visible list for viewed_room (includes cursor selections).
        let mut visible_peers = Vec::new();
        if let Some(viewed_room) = state.viewed_room.as_deref() {
            let own_str = state
                .own_endpoint
                .map(|id| id.to_string())
                .unwrap_or_else(|| "local".into());
            for slot in state.local_slots.values() {
                if slot.room == viewed_room && !matches!(slot.presentity, Presentity::Member) {
                    visible_peers.push(PeerPresence {
                        endpoint: own_str.clone(),
                        presentity: slot.presentity.clone(),
                        name: slot.name.clone(),
                        editing: slot.editing,
                        activity: slot.activity.clone(),
                        selection_start: slot.selection_start,
                        selection_end: slot.selection_end,
                        edit_targets: slot.edit_targets.clone(),
                    });
                }
            }
            for (endpoint, group) in &state.remote_group {
                let ep = endpoint.to_string();
                for slot in &group.frame.slots {
                    if slot.room == viewed_room {
                        visible_peers.push(PeerPresence {
                            endpoint: ep.clone(),
                            presentity: slot.presentity.clone(),
                            name: slot.name.clone(),
                            editing: slot.editing,
                            activity: slot.activity.clone(),
                            selection_start: slot.selection_start,
                            selection_end: slot.selection_end,
                            edit_targets: slot.edit_targets.clone(),
                        });
                    }
                }
            }
        }

        // 2. Build coarse group-level summary (no cursor selections so typing never thrashes views).
        let mut by_room: BTreeMap<String, NotePresenceSummary> = BTreeMap::new();
        if let Some(own) = state.own_endpoint {
            let own_str = own.to_string();
            for slot in state.local_slots.values() {
                if !matches!(slot.presentity, Presentity::Member) {
                    add_active_summary(
                        &mut by_room,
                        &slot.room,
                        now_ms,
                        PeerPresence {
                            endpoint: own_str.clone(),
                            presentity: slot.presentity.clone(),
                            name: slot.name.clone(),
                            editing: slot.editing,
                            activity: slot.activity.clone(),
                            selection_start: None,
                            selection_end: None,
                            edit_targets: Vec::new(),
                        },
                    );
                }
            }
            for recent in state.local_recent.values() {
                if !matches!(recent.presentity, Presentity::Member) {
                    add_recent_summary(
                        &mut by_room,
                        cutoff_ms,
                        &recent.room,
                        &own_str,
                        recent.last_seen_ms,
                        &recent.presentity,
                        &recent.name,
                    );
                }
            }
        }
        for (endpoint, group) in &state.remote_group {
            let ep = endpoint.to_string();
            for slot in &group.frame.slots {
                add_active_summary(
                    &mut by_room,
                    &slot.room,
                    now_ms,
                    PeerPresence {
                        endpoint: ep.clone(),
                        presentity: slot.presentity.clone(),
                        name: slot.name.clone(),
                        editing: slot.editing,
                        activity: slot.activity.clone(),
                        selection_start: None,
                        selection_end: None,
                        edit_targets: Vec::new(),
                    },
                );
            }
            for recent in &group.frame.recent {
                add_recent_summary(
                    &mut by_room,
                    cutoff_ms,
                    &recent.room,
                    &ep,
                    recent.last_seen_ms,
                    &recent.presentity,
                    &recent.name,
                );
            }
        }

        let summaries: Vec<NotePresenceSummary> = by_room.into_values().collect();
        self.visible.send_if_modified(|(revision, visible)| {
            if *visible == visible_peers {
                return false;
            }
            *revision = revision.wrapping_add(1);
            *visible = visible_peers;
            true
        });
        self.group_summary.send_if_modified(|(revision, current)| {
            if coarse_summaries_equal(current, &summaries) {
                return false;
            }
            *revision = revision.wrapping_add(1);
            *current = summaries;
            true
        });
    }

    fn register_group(&self, peer: EndpointId) -> Result<GroupSubscription<'_>> {
        let mut state = self
            .state
            .lock()
            .map_err(|_| anyhow::anyhow!("presence unavailable"))?;
        ensure!(
            !state.remote_group.contains_key(&peer),
            "peer already has a group presence session"
        );
        state.remote_group.insert(peer, RemoteGroup::default());
        Ok(GroupSubscription {
            presence: self,
            peer,
        })
    }
}

fn unix_now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

fn coarse_summaries_equal(a: &[NotePresenceSummary], b: &[NotePresenceSummary]) -> bool {
    a.len() == b.len()
        && a.iter().zip(b.iter()).all(|(lhs, rhs)| {
            lhs.room == rhs.room
                && lhs.active == rhs.active
                && lhs.last_endpoint == rhs.last_endpoint
                && lhs.last_presentity == rhs.last_presentity
                && lhs.last_name == rhs.last_name
                && (!lhs.active.is_empty() || lhs.last_seen_ms == rhs.last_seen_ms)
        })
}

fn add_active_summary(
    by_room: &mut BTreeMap<String, NotePresenceSummary>,
    room: &str,
    now_ms: u64,
    peer: PeerPresence,
) {
    let entry = by_room
        .entry(room.to_string())
        .or_insert_with(|| NotePresenceSummary {
            room: room.to_string(),
            active: Vec::new(),
            last_seen_ms: now_ms,
            last_endpoint: peer.endpoint.clone(),
            last_presentity: peer.presentity.clone(),
            last_name: peer.name.clone(),
        });
    if now_ms >= entry.last_seen_ms {
        entry.last_seen_ms = now_ms;
        entry.last_endpoint = peer.endpoint.clone();
        entry.last_presentity = peer.presentity.clone();
        entry.last_name = peer.name.clone();
    }
    entry.active.push(PeerPresence {
        selection_start: None,
        selection_end: None,
        edit_targets: Vec::new(),
        ..peer
    });
}

fn add_recent_summary(
    by_room: &mut BTreeMap<String, NotePresenceSummary>,
    cutoff_ms: u64,
    room: &str,
    endpoint: &str,
    last_seen_ms: u64,
    presentity: &Presentity,
    name: &str,
) {
    if last_seen_ms < cutoff_ms {
        return;
    }
    match by_room.get_mut(room) {
        Some(entry) => {
            if last_seen_ms > entry.last_seen_ms {
                entry.last_seen_ms = last_seen_ms;
                entry.last_endpoint = endpoint.to_string();
                entry.last_presentity = presentity.clone();
                entry.last_name = name.to_string();
            }
        }
        None => {
            by_room.insert(
                room.to_string(),
                NotePresenceSummary {
                    room: room.to_string(),
                    active: Vec::new(),
                    last_seen_ms,
                    last_endpoint: endpoint.to_string(),
                    last_presentity: presentity.clone(),
                    last_name: name.to_string(),
                },
            );
        }
    }
}

fn sanitize_label(value: &str, max_chars: usize) -> String {
    value
        .trim()
        .chars()
        .filter(|c| !c.is_control())
        .take(max_chars)
        .collect()
}

fn validate_system(system: &str) -> Result<String> {
    let trimmed = system.trim().to_ascii_lowercase();
    ensure!(
        !trimmed.is_empty()
            && trimmed.len() <= 32
            && trimmed
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_'),
        "invalid external system identifier"
    );
    Ok(trimmed)
}

fn validate_id(id: &str) -> Result<String> {
    let trimmed = id.trim();
    ensure!(
        !trimmed.is_empty()
            && trimmed.chars().count() <= 128
            && !trimmed.chars().any(|c| c.is_control()),
        "invalid external actor id"
    );
    Ok(trimmed.to_string())
}

fn validate_name(name: &str) -> Result<String> {
    let trimmed = name.trim();
    ensure!(
        !trimmed.is_empty()
            && trimmed.chars().count() <= 60
            && !trimmed.chars().any(|c| c.is_control()),
        "invalid presence label"
    );
    Ok(trimmed.to_string())
}

fn validate_activity(activity: PresenceActivity) -> Result<PresenceActivity> {
    match activity {
        PresenceActivity::Viewing | PresenceActivity::Editing => Ok(activity),
        PresenceActivity::Working { status } => {
            let status = status
                .map(|s| sanitize_label(&s, 80))
                .filter(|s| !s.is_empty());
            Ok(PresenceActivity::Working { status })
        }
    }
}

fn validate_presentity(presentity: Presentity) -> Result<Presentity> {
    match presentity {
        Presentity::Member => Ok(Presentity::Member),
        Presentity::External { system, id, name } => Ok(Presentity::External {
            system: validate_system(&system)?,
            id: validate_id(&id)?,
            name: validate_name(&name)?,
        }),
    }
}

fn record_recent(
    recent: &mut BTreeMap<String, RecentWire>,
    room: String,
    last_seen_ms: u64,
    presentity: Presentity,
    name: String,
) {
    recent.insert(
        room.clone(),
        RecentWire {
            room,
            last_seen_ms,
            presentity,
            name,
        },
    );
}

fn prune_recent(recent: &mut BTreeMap<String, RecentWire>, now_ms: u64) {
    let cutoff = now_ms.saturating_sub(RECENT_WINDOW_MS);
    recent.retain(|_, entry| entry.last_seen_ms >= cutoff);
    if recent.len() > MAX_RECENT_NOTES_PER_PEER {
        let mut by_age: Vec<(String, u64)> = recent
            .iter()
            .map(|(room, entry)| (room.clone(), entry.last_seen_ms))
            .collect();
        by_age.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
        for (room, _) in by_age.into_iter().skip(MAX_RECENT_NOTES_PER_PEER) {
            recent.remove(&room);
        }
    }
}

fn reap_expired_locked(state: &mut PresenceState, now_instant: Instant, now_ms: u64) -> bool {
    let expired_keys: Vec<SlotKey> = state
        .local_slots
        .iter()
        .filter_map(|(key, slot)| {
            slot.expires_at
                .filter(|deadline| *deadline <= now_instant)
                .map(|_| key.clone())
        })
        .collect();
    if expired_keys.is_empty() {
        return false;
    }
    for key in expired_keys {
        if let Some(slot) = state.local_slots.remove(&key) {
            record_recent(
                &mut state.local_recent,
                slot.room,
                now_ms,
                slot.presentity,
                slot.name,
            );
        }
    }
    prune_recent(&mut state.local_recent, now_ms);
    true
}

fn selection(start: Option<u32>, end: Option<u32>) -> (Option<u32>, Option<u32>) {
    match (start, end) {
        (Some(start), Some(end)) => (Some(start.min(end)), Some(start.max(end))),
        (Some(position), None) => (Some(position), Some(position)),
        _ => (None, None),
    }
}

struct GroupSubscription<'a> {
    presence: &'a Presence,
    peer: EndpointId,
}

impl GroupSubscription<'_> {
    fn update(&self, frame: GroupFrame) -> Result<()> {
        let mut state = self
            .presence
            .state
            .lock()
            .map_err(|_| anyhow::anyhow!("presence unavailable"))?;
        let remote = state
            .remote_group
            .get_mut(&self.peer)
            .expect("registered group subscription");
        let ready_changed = remote.frame.ready != frame.ready;
        remote.frame = frame;
        if ready_changed {
            self.presence.bump_preview_ready();
        }
        self.presence.publish_locked(&state);
        Ok(())
    }
}

impl Drop for GroupSubscription<'_> {
    fn drop(&mut self) {
        if let Ok(mut state) = self.presence.state.lock() {
            state.remote_group.remove(&self.peer);
            self.presence.bump_preview_ready();
            self.presence.publish_locked(&state);
        }
    }
}

pub(crate) async fn request_group(
    connection: &Connection,
    proof: &[u8],
    presence: &Presence,
    access_changed: watch::Receiver<()>,
    allowed: impl Fn() -> bool,
) -> Result<()> {
    let (send, recv) = connection.open_bi().await?;
    let mut stream = PeerStream::new(send, recv);
    ensure!(allowed(), "presence approval required");
    stream
        .send(&ProtocolMessage::JoinRequest {
            crdt: KIND,
            room_id: GROUP_PRESENCE_ROOM.into(),
            auth: proof.to_vec(),
            version: PUSH_V2.to_vec(),
        })
        .await?;
    ensure!(
        matches!(next(&mut stream).await?, ProtocolMessage::JoinResponseOk {
            crdt: KIND, room_id, permission: Permission::Write, extra: Some(extra), .. }
            if room_id == GROUP_PRESENCE_ROOM && extra == PUSH_V2),
        "peer declined group presence"
    );
    let subscription = presence.register_group(connection.remote_id())?;
    exchange_group(&mut stream, true, &subscription, access_changed, allowed).await
}

pub(crate) async fn receive_group(
    incoming: IncomingRoom,
    peer: EndpointId,
    presence: &Presence,
    access_changed: watch::Receiver<()>,
    allowed: impl Fn() -> bool,
) -> Result<()> {
    let IncomingRoom {
        mut stream,
        room_id,
        version,
        ..
    } = incoming;
    if version != PUSH_V2 || room_id != GROUP_PRESENCE_ROOM || !allowed() {
        stream
            .send(&ProtocolMessage::JoinError {
                crdt: KIND,
                room_id,
                code: JoinErrorCode::AuthFailed,
                message: "Live presence approval required".into(),
                receiver_version: None,
                app_code: None,
            })
            .await?;
        bail!("live presence approval required");
    }
    let subscription = presence.register_group(peer)?;
    stream
        .send(&ProtocolMessage::JoinResponseOk {
            crdt: KIND,
            room_id: room_id.clone(),
            permission: Permission::Write,
            version: Vec::new(),
            extra: Some(PUSH_V2.to_vec()),
        })
        .await?;
    exchange_group(&mut stream, false, &subscription, access_changed, allowed).await
}

async fn exchange_group(
    stream: &mut PeerStream,
    requester: bool,
    subscription: &GroupSubscription<'_>,
    mut access_changed: watch::Receiver<()>,
    allowed: impl Fn() -> bool,
) -> Result<()> {
    let mut local_changes = subscription.presence.local_group_changes();
    let mut heartbeat = interval_at(Instant::now() + HEARTBEAT, HEARTBEAT);
    heartbeat.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    let mut expires = Instant::now() + LEASE;
    let mut outstanding = VecDeque::new();
    let mut sent: Option<GroupFrame> = None;
    let mut refresh = true;
    let mut next_send = Instant::now();
    let mut is_allowed = allowed();
    ensure!(is_allowed, "presence approval required");
    loop {
        let _ = local_changes.borrow_and_update();
        let frame = subscription.presence.local_group_frame();
        let next_expiry = subscription.presence.next_local_expiry();
        let mut pending =
            (refresh || sent.as_ref() != Some(&frame)) && outstanding.len() < MAX_IN_FLIGHT;
        if pending && Instant::now() >= next_send {
            ensure!(is_allowed, "presence approval required");
            let batch = send_group_update(stream, &frame).await?;
            if requester {
                outstanding.push_back(batch);
            }
            sent = Some(frame);
            refresh = false;
            pending = false;
            next_send = Instant::now() + UPDATE_INTERVAL;
        }
        tokio::select! {
            _ = sleep_until(next_send), if pending => {},
            _ = sleep_until(expires) => bail!("presence lease expired"),
            _ = async {
                if let Some(deadline) = next_expiry {
                    sleep_until(deadline).await;
                }
            }, if next_expiry.is_some() => {
                subscription.presence.reap_expired_local();
            }
            result = local_changes.changed() => result?,
            result = access_changed.changed() => {
                result?;
                is_allowed = allowed();
                ensure!(is_allowed, "presence approval required");
            }
            _ = heartbeat.tick() => refresh = true,
            message = next(stream) => {
                match message? {
                    ProtocolMessage::DocUpdate { crdt: KIND, room_id, mut updates, batch_id }
                        if room_id == GROUP_PRESENCE_ROOM && updates.len() == 1 => {
                        ensure!(is_allowed, "presence approval required");
                        let update = decode_group(&updates.pop().expect("checked update count"));
                        let status = if update.is_ok() { UpdateStatusCode::Ok } else { UpdateStatusCode::InvalidUpdate };
                        if let Ok(frame) = &update {
                            subscription.update(frame.clone())?;
                        }
                        if !requester {
                            stream.send(&ProtocolMessage::Ack {
                                crdt: KIND, room_id, ref_id: batch_id, status,
                            }).await?;
                        }
                        update?;
                        expires = Instant::now() + LEASE;
                    }
                    ProtocolMessage::Ack { crdt: KIND, room_id, ref_id, status: UpdateStatusCode::Ok }
                        if requester && room_id == GROUP_PRESENCE_ROOM && outstanding.front() == Some(&ref_id) => {
                        outstanding.pop_front();
                    }
                    ProtocolMessage::Leave { crdt: KIND, room_id }
                        if !requester && room_id == GROUP_PRESENCE_ROOM => return Ok(()),
                    _ => bail!("unexpected group presence message"),
                }
            }
        }
    }
}

async fn send_group_update(stream: &mut PeerStream, frame: &GroupFrame) -> Result<BatchId> {
    let updates = encode_group(frame)?;
    let mut id = [0; 8];
    id.copy_from_slice(&Uuid::new_v4().as_bytes()[..8]);
    let batch_id = BatchId(id);
    stream
        .send(&ProtocolMessage::DocUpdate {
            crdt: KIND,
            room_id: GROUP_PRESENCE_ROOM.into(),
            updates: vec![updates],
            batch_id,
        })
        .await?;
    Ok(batch_id)
}

fn encode_group(frame: &GroupFrame) -> Result<Vec<u8>> {
    let encode = |frame: &GroupFrame| -> Result<Vec<u8>> {
        let ephemeral = EphemeralStore::new(FRAME_STORE_TIMEOUT);
        ephemeral.set("group", LoroValue::from(serde_json::to_vec(frame)?));
        Ok(ephemeral.encode_all())
    };
    let bytes = encode(frame)?;
    if bytes.len() <= PRESENCE_LIMIT_V2
        || frame.slots.iter().all(|slot| slot.edit_targets.is_empty())
    {
        return Ok(bytes);
    }
    // A very large batch still previews its primary selection. Its commit
    // carries the full list for playback without using the presence frame budget.
    let mut compact = frame.clone();
    for slot in &mut compact.slots {
        slot.edit_targets.clear();
    }
    encode(&compact)
}

fn decode_group(bytes: &[u8]) -> Result<GroupFrame> {
    ensure!(
        bytes.len() <= PRESENCE_LIMIT_V2,
        "group presence update is too large"
    );
    let ephemeral = EphemeralStore::new(FRAME_STORE_TIMEOUT);
    ephemeral
        .apply(bytes)
        .map_err(|error| anyhow::anyhow!("{error}"))?;
    match ephemeral.get("group") {
        Some(LoroValue::Binary(bytes)) => {
            let raw: GroupFrame = serde_json::from_slice(bytes.as_slice())?;
            ensure!(
                raw.slots.len() <= MAX_ACTIVE_SLOTS_PER_PEER,
                "too many active presence slots"
            );
            ensure!(
                raw.recent.len() <= MAX_RECENT_NOTES_PER_PEER,
                "too many recent presence entries"
            );
            let now_ms = unix_now_ms();
            let max_allowed_ms = now_ms.saturating_add(MAX_FUTURE_SKEW_MS);
            let mut slots = Vec::with_capacity(raw.slots.len());
            for slot in raw.slots {
                ensure!(slot.room.starts_with("note/"), "invalid presence room");
                let presentity = validate_presentity(slot.presentity)?;
                let name = validate_name(&slot.name)?;
                let activity = validate_activity(slot.activity)?;
                let (selection_start, selection_end) =
                    selection(slot.selection_start, slot.selection_end);
                slots.push(GroupSlotWire {
                    room: slot.room,
                    session: slot.session,
                    presentity,
                    name,
                    editing: slot.editing,
                    activity,
                    selection_start,
                    selection_end,
                    edit_targets: slot.edit_targets,
                });
            }
            let mut recent = Vec::with_capacity(raw.recent.len());
            for entry in raw.recent {
                ensure!(entry.room.starts_with("note/"), "invalid presence room");
                let presentity = validate_presentity(entry.presentity)?;
                let name = validate_name(&entry.name)?;
                let last_seen_ms = entry.last_seen_ms.min(max_allowed_ms);
                recent.push(RecentWire {
                    room: entry.room,
                    last_seen_ms,
                    presentity,
                    name,
                });
            }
            ensure!(
                raw.ready.len() <= MAX_ACTIVE_SLOTS_PER_PEER,
                "too many editor acknowledgements"
            );
            Ok(GroupFrame {
                slots,
                recent,
                ready: raw.ready,
            })
        }
        None => Ok(GroupFrame::default()),
        _ => bail!("invalid group presence"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use iroh::SecretKey;

    #[test]
    fn group_frame_roundtrips_external_presentity_and_clamps_future_timestamps() -> Result<()> {
        let now_ms = unix_now_ms();
        let frame = GroupFrame {
            ready: BTreeMap::new(),
            slots: vec![GroupSlotWire {
                room: format!("note/{}", Uuid::new_v4()),
                session: Uuid::new_v4(),
                presentity: Presentity::External {
                    system: "mosaico".into(),
                    id: "gale-agy".into(),
                    name: "gale-agy".into(),
                },
                name: "gale-agy".into(),
                editing: true,
                activity: PresenceActivity::Working {
                    status: Some("Editing note".into()),
                },
                selection_start: Some(12),
                selection_end: Some(15),
                edit_targets: vec![
                    EditTarget {
                        start: 12,
                        end: 15,
                        inserted: 5,
                    },
                    EditTarget {
                        start: 2,
                        end: 4,
                        inserted: 0,
                    },
                ],
            }],
            recent: vec![RecentWire {
                room: format!("note/{}", Uuid::new_v4()),
                last_seen_ms: now_ms + 3_600_000,
                presentity: Presentity::External {
                    system: "mosaico".into(),
                    id: "gale-agy".into(),
                    name: "gale-agy".into(),
                },
                name: "gale-agy".into(),
            }],
        };
        let ephemeral = EphemeralStore::new(FRAME_STORE_TIMEOUT);
        ephemeral.set("group", LoroValue::from(serde_json::to_vec(&frame)?));
        let decoded = decode_group(&ephemeral.encode_all())?;
        assert_eq!(decoded.slots, frame.slots);
        assert_eq!(decoded.recent.len(), 1);
        assert!(decoded.recent[0].last_seen_ms <= unix_now_ms() + MAX_FUTURE_SKEW_MS);
        let mut large = frame;
        large.slots[0].edit_targets.resize(
            5_000,
            EditTarget {
                start: 9,
                end: 10,
                inserted: 2,
            },
        );
        let compact = decode_group(&encode_group(&large)?)?;
        assert_eq!(compact.slots[0].selection_start, Some(12));
        assert!(compact.slots[0].edit_targets.is_empty());
        Ok(())
    }

    #[tokio::test]
    async fn native_ttl_lease_reaps_expired_external_slot_into_recent_window() -> Result<()> {
        let presence = Presence::default();
        let own = SecretKey::from_bytes(&[7u8; 32]).public();
        presence.set_own_endpoint(own);
        let room = format!("note/{}", Uuid::new_v4());
        presence.publish_external(
            room.clone(),
            "mosaico".into(),
            "gale-agy".into(),
            "gale-agy".into(),
            PresenceActivity::Working { status: None },
            Duration::from_millis(30),
        )?;
        let before = presence.group_summaries();
        assert_eq!(before.len(), 1);
        assert_eq!(before[0].active.len(), 1);
        assert_eq!(
            before[0].active[0].presentity,
            Presentity::External {
                system: "mosaico".into(),
                id: "gale-agy".into(),
                name: "gale-agy".into(),
            }
        );

        tokio::time::sleep(Duration::from_millis(50)).await;
        assert!(presence.reap_expired_local());
        let after = presence.group_summaries();
        assert_eq!(after.len(), 1);
        assert!(after[0].active.is_empty());
        assert_eq!(after[0].room, room);
        assert_eq!(after[0].last_name, "gale-agy");
        Ok(())
    }

    #[test]
    fn cursor_selection_updates_do_not_bump_group_summary_revision() -> Result<()> {
        let presence = Presence::default();
        let room = format!("note/{}", Uuid::new_v4());
        let peer_id = SecretKey::from_bytes(&[9u8; 32]).public();
        let sub = presence.register_group(peer_id)?;
        presence.edit(Some(room.clone()), "Pablo", true, Some(0), Some(0));
        let mut slot = GroupSlotWire {
            room: room.clone(),
            session: Uuid::new_v4(),
            presentity: Presentity::Member,
            name: "Alice".into(),
            editing: true,
            activity: PresenceActivity::Editing,
            selection_start: Some(1),
            selection_end: Some(1),
            edit_targets: Vec::new(),
        };
        sub.update(GroupFrame {
            ready: BTreeMap::new(),
            slots: vec![slot.clone()],
            recent: Vec::new(),
        })?;
        let rev_before = presence.group_summary.borrow().0;
        let vis_before = presence.visible.borrow().0;

        slot.selection_start = Some(10);
        slot.selection_end = Some(15);
        sub.update(GroupFrame {
            ready: BTreeMap::new(),
            slots: vec![slot],
            recent: Vec::new(),
        })?;
        assert_ne!(presence.visible.borrow().0, vis_before);
        assert_eq!(presence.group_summary.borrow().0, rev_before);
        Ok(())
    }
}

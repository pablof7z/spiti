use std::{
    collections::{BTreeMap, BTreeSet, HashMap, HashSet, VecDeque},
    net::SocketAddr,
    path::{Path, PathBuf},
    sync::{Arc, Mutex, RwLock},
    time::Duration,
};

use anyhow::{Context, Result, ensure};
use futures_util::{StreamExt, stream::FuturesUnordered};
use iroh::{Endpoint, EndpointAddr, EndpointId, SecretKey, endpoint::Connection};
use loro::ExportMode;
use loro_protocol::{CrdtType, Permission};
use tokio::{
    sync::{Semaphore, watch},
    task::{JoinHandle, JoinSet},
    time::{sleep, timeout},
};
use uuid::Uuid;

use crate::{
    blobs::{
        BlobOp, LocalBlobStore, connect_blob, fetch_blob_from_peer, push_blob_to_peer,
        serve_blob_connection,
    },
    checkpoint::{
        CheckpointRead, CheckpointReader, CheckpointStore, RoomCheckpoint, RoomDelta, RoomStore,
    },
    ffi::{PeerNoteDownload, WorkspaceError},
    group::{self, Group, GroupInvite, PEOPLE_ROOM, People},
    logical_path::PathResolver,
    path_scope::{EffectiveScope, PathScope},
    plugins::note_data::{
        PLUGIN_DATA_ROOM, PluginDataCatalog, parse_plugin_data_room, plugin_data_room,
    },
    presence::{self, Presence},
    property_schema::PROPERTY_SCHEMA_ROOM,
    session::{
        RoomAccess, RoomDeclined, accept_join, accept_next_join, acknowledge_document_wave,
        begin_document_wave, exchange, finish_document_wave, receive_document,
    },
    transport::{ALPN, BLOB_ALPN, BLOB_ALPN_V2, PeerNetwork},
    workspace::{
        ASSETS_ROOM, AssetsCatalog, CATALOG_ROOM, Catalog, SETTINGS_ROOM, SettingsCatalog,
    },
    workspace_path::WorkspacePath,
};

const ENDPOINT_KEY: &str = "endpoint_key";
pub(crate) const LOCAL_FIXTURE: &str = "local-fixture";
const LOCAL_ROUTE: &str = "local-invite-route";
const INITIAL_SYNC_BACKOFF: Duration = Duration::from_secs(1);
const MAX_SYNC_BACKOFF: Duration = Duration::from_secs(30);
const INITIAL_PRESENCE_BACKOFF: Duration = Duration::from_millis(250);
const MAX_PRESENCE_BACKOFF: Duration = MAX_SYNC_BACKOFF;
const MAX_BLOB_LOG: usize = 256;
const DOCUMENT_WAVE_START: &str = "$spiti/document-wave-start";
const DOCUMENT_WAVE_END: &str = "$spiti/document-wave-end";

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum PeerSyncPhase {
    Synced,
    Syncing,
    Waiting,
    ApprovalRequired,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PeerSyncSnapshot {
    pub revision: u64,
    pub data_revision: u64,
    pub coverage_revision: u64,
    pub plugin_data_revision: u64,
    pub phase: PeerSyncPhase,
    pub connected_peers: u32,
    pub download: Option<PeerNoteDownload>,
    pub is_downloading_missing: bool,
    pub is_initial_sync_complete: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum PeerLinkState {
    Connecting,
    CatchingUp,
    Idle,
    BackingOff,
    ApprovalRequired,
}

#[derive(Clone, Copy, Debug)]
struct BlobAnnouncement {
    seq: u64,
    hash: [u8; 32],
    byte_len: u64,
    source: Option<EndpointId>,
}

#[derive(Default)]
struct BlobLog {
    seq: u64,
    entries: VecDeque<BlobAnnouncement>,
}

pub(crate) struct SyncHub {
    own_endpoint: RwLock<Option<EndpointId>>,
    peers: Mutex<BTreeMap<EndpointId, PeerLinkState>>,
    nudge: watch::Sender<u64>,
    peer_online: watch::Sender<(u64, Option<EndpointId>)>,
    state: watch::Sender<PeerSyncSnapshot>,
    blob_log: Mutex<BlobLog>,
    blob_seq: watch::Sender<u64>,
}

impl Default for SyncHub {
    fn default() -> Self {
        Self {
            own_endpoint: RwLock::new(None),
            peers: Mutex::default(),
            nudge: watch::Sender::new(0),
            peer_online: watch::Sender::new((0, None)),
            state: watch::Sender::new(PeerSyncSnapshot {
                revision: 0,
                data_revision: 0,
                coverage_revision: 0,
                plugin_data_revision: 0,
                phase: PeerSyncPhase::Waiting,
                connected_peers: 0,
                download: None,
                is_downloading_missing: false,
                is_initial_sync_complete: false,
            }),
            blob_log: Mutex::default(),
            blob_seq: watch::Sender::new(0),
        }
    }
}

impl SyncHub {
    pub fn set_own_endpoint(&self, endpoint: EndpointId) {
        if let Ok(mut guard) = self.own_endpoint.write() {
            *guard = Some(endpoint);
        }
    }

    fn own_endpoint(&self) -> Option<EndpointId> {
        self.own_endpoint.read().ok().and_then(|guard| *guard)
    }

    pub fn snapshot(&self) -> PeerSyncSnapshot {
        self.state.borrow().clone()
    }

    pub(crate) fn subscribe(&self) -> watch::Receiver<PeerSyncSnapshot> {
        self.state.subscribe()
    }

    pub fn nudge(&self) {
        self.nudge.send_modify(|v| *v = v.wrapping_add(1));
    }

    fn subscribe_nudge(&self) -> watch::Receiver<u64> {
        self.nudge.subscribe()
    }

    fn subscribe_peer_online(&self) -> watch::Receiver<(u64, Option<EndpointId>)> {
        self.peer_online.subscribe()
    }

    fn notify_peer_online(&self, id: EndpointId) {
        self.peer_online.send_modify(|(seq, peer)| {
            *seq = seq.wrapping_add(1);
            *peer = Some(id);
        });
    }

    pub(crate) fn note_blob_stored(
        &self,
        hash: [u8; 32],
        byte_len: u64,
        source: Option<EndpointId>,
    ) {
        let next_seq = {
            let Ok(mut log) = self.blob_log.lock() else {
                return;
            };
            log.seq = log.seq.wrapping_add(1);
            let seq = log.seq;
            if log.entries.len() == MAX_BLOB_LOG {
                log.entries.pop_front();
            }
            log.entries.push_back(BlobAnnouncement {
                seq,
                hash,
                byte_len,
                source,
            });
            seq
        };
        self.blob_seq.send_replace(next_seq);
    }

    fn current_blob_seq(&self) -> u64 {
        self.blob_log.lock().map(|log| log.seq).unwrap_or(0)
    }

    fn subscribe_blobs(&self) -> watch::Receiver<u64> {
        self.blob_seq.subscribe()
    }

    /// Returns `(next_seq, Some(newly_stored))` for blobs stored after `after_seq` whose
    /// `source != exclude_source`, or `(next_seq, None)` if the bounded log overflowed
    /// and the caller should fall back to a full in-scope local blob sync.
    fn blobs_since(
        &self,
        after_seq: u64,
        exclude_source: Option<EndpointId>,
    ) -> (u64, Option<Vec<([u8; 32], u64)>>) {
        let Ok(log) = self.blob_log.lock() else {
            return (after_seq, None);
        };
        let next_seq = log.seq;
        if next_seq == after_seq {
            return (next_seq, Some(Vec::new()));
        }
        if let Some(oldest) = log.entries.front().map(|entry| entry.seq)
            && after_seq + 1 < oldest
        {
            return (next_seq, None);
        }
        let mut seen = HashSet::new();
        let mut blobs = Vec::new();
        for entry in &log.entries {
            if entry.seq <= after_seq {
                continue;
            }
            if exclude_source.is_some() && entry.source == exclude_source {
                continue;
            }
            if seen.insert(entry.hash) {
                blobs.push((entry.hash, entry.byte_len));
            }
        }
        (next_seq, Some(blobs))
    }

    fn set_peer_roster(&self, ids: &BTreeSet<EndpointId>, store: &Mutex<CheckpointStore>) {
        if let Ok(mut peers) = self.peers.lock() {
            peers.retain(|id, _| ids.contains(id));
            for id in ids {
                peers.entry(*id).or_insert(PeerLinkState::Connecting);
            }
        }
        self.recompute(store, false, false, false, false);
    }

    fn set_peer_state(&self, id: EndpointId, next: PeerLinkState, store: &Mutex<CheckpointStore>) {
        let became_online = if let Ok(mut peers) = self.peers.lock() {
            let prev = peers.insert(id, next);
            matches!(next, PeerLinkState::CatchingUp | PeerLinkState::Idle)
                && !matches!(prev, Some(PeerLinkState::CatchingUp | PeerLinkState::Idle))
        } else {
            false
        };
        if became_online {
            self.notify_peer_online(id);
        }
        self.recompute(store, false, false, false, false);
    }

    pub(crate) fn note_remote_data(
        &self,
        store: &Mutex<CheckpointStore>,
        affects_download_progress: bool,
    ) {
        self.recompute(store, true, true, false, affects_download_progress);
    }

    pub(crate) fn note_remote_plugin_data(&self, store: &Mutex<CheckpointStore>) {
        self.recompute(store, false, false, true, false);
    }

    fn publish_remote_wave(
        &self,
        store: &Mutex<CheckpointStore>,
        data_changed: bool,
        coverage_changed: bool,
        plugin_data_changed: bool,
    ) {
        if data_changed || coverage_changed || plugin_data_changed {
            self.recompute(
                store,
                data_changed,
                coverage_changed,
                plugin_data_changed,
                data_changed || coverage_changed,
            );
        }
    }

    fn refresh_download_progress(&self, store: &Mutex<CheckpointStore>) {
        self.recompute(store, false, false, false, true);
    }

    fn note_coverage_changed(
        &self,
        store: &Mutex<CheckpointStore>,
        affects_download_progress: bool,
    ) {
        self.recompute(store, false, true, false, affects_download_progress);
    }

    pub(crate) fn note_local_data(&self, store: &Mutex<CheckpointStore>, refresh_progress: bool) {
        self.recompute(store, true, false, false, refresh_progress);
    }

    pub(crate) fn note_local_plugin_data(&self, store: &Mutex<CheckpointStore>) {
        self.recompute(store, false, false, true, false);
    }

    fn peer_inbound_connected(&self, id: EndpointId) {
        let should_nudge = self
            .peers
            .lock()
            .ok()
            .and_then(|peers| peers.get(&id).copied())
            .is_some_and(|state| matches!(state, PeerLinkState::BackingOff));
        self.notify_peer_online(id);
        if should_nudge {
            self.nudge();
        }
    }

    fn reset(&self) {
        if let Ok(mut peers) = self.peers.lock() {
            peers.clear();
        }
        self.state.send_modify(|snapshot| {
            snapshot.revision = snapshot.revision.wrapping_add(1);
            snapshot.phase = PeerSyncPhase::Waiting;
            snapshot.connected_peers = 0;
            snapshot.is_downloading_missing = false;
            snapshot.is_initial_sync_complete = false;
        });
    }

    fn recompute(
        &self,
        store: &Mutex<CheckpointStore>,
        bump_data_revision: bool,
        bump_coverage_revision: bool,
        bump_plugin_data_revision: bool,
        refresh_progress: bool,
    ) {
        let cached = {
            let current = self.state.borrow();
            (current.download.clone(), current.is_initial_sync_complete)
        };
        let (download, is_initial_sync_complete) = if refresh_progress || cached.0.is_none() {
            read_sync_progress(store, self.own_endpoint()).unwrap_or((None, false))
        } else {
            cached
        };
        let (total_peers, connected_peers, any_catching_up, any_approval_required) =
            match self.peers.lock() {
                Ok(peers) => {
                    let total = peers.len();
                    let connected = peers
                        .values()
                        .filter(|s| matches!(s, PeerLinkState::CatchingUp | PeerLinkState::Idle))
                        .count() as u32;
                    let catching_up = peers
                        .values()
                        .any(|s| matches!(s, PeerLinkState::CatchingUp));
                    let approval = peers
                        .values()
                        .any(|s| matches!(s, PeerLinkState::ApprovalRequired));
                    (total, connected, catching_up, approval)
                }
                Err(_) => (0, 0, false, false),
            };
        let missing_notes = download
            .as_ref()
            .map(|d| d.received < d.total)
            .unwrap_or(true);
        let is_downloading_missing = missing_notes && (any_catching_up || connected_peers > 0);
        let phase = if any_approval_required && connected_peers == 0 {
            PeerSyncPhase::ApprovalRequired
        } else if any_catching_up {
            PeerSyncPhase::Syncing
        } else if connected_peers > 0 || total_peers == 0 {
            PeerSyncPhase::Synced
        } else {
            PeerSyncPhase::Waiting
        };

        self.state.send_if_modified(|snapshot| {
            let changed = bump_data_revision
                || bump_coverage_revision
                || bump_plugin_data_revision
                || snapshot.phase != phase
                || snapshot.connected_peers != connected_peers
                || snapshot.download != download
                || snapshot.is_downloading_missing != is_downloading_missing
                || snapshot.is_initial_sync_complete != is_initial_sync_complete;
            if !changed {
                return false;
            }
            snapshot.revision = snapshot.revision.wrapping_add(1);
            if bump_data_revision {
                snapshot.data_revision = snapshot.data_revision.wrapping_add(1);
            }
            if bump_coverage_revision {
                snapshot.coverage_revision = snapshot.coverage_revision.wrapping_add(1);
            }
            if bump_plugin_data_revision {
                snapshot.plugin_data_revision = snapshot.plugin_data_revision.wrapping_add(1);
            }
            snapshot.phase = phase;
            snapshot.connected_peers = connected_peers;
            snapshot.download = download;
            snapshot.is_downloading_missing = is_downloading_missing;
            snapshot.is_initial_sync_complete = is_initial_sync_complete;
            true
        });
    }
}

fn maybe_block_in_place<F, R>(f: F) -> R
where
    F: FnOnce() -> R,
{
    match tokio::runtime::Handle::try_current() {
        Ok(handle) if handle.runtime_flavor() == tokio::runtime::RuntimeFlavor::MultiThread => {
            tokio::task::block_in_place(f)
        }
        _ => f(),
    }
}

pub(crate) fn read_own_scope_locked(
    storage: &CheckpointStore,
    own: Option<EndpointId>,
) -> Result<PathScope> {
    let Some(own) = own else {
        return Ok(PathScope::unrestricted());
    };
    let Some(people) = GroupMobile::people(storage)? else {
        return Ok(PathScope::unrestricted());
    };
    Ok(people.peer_scope(&own).clone())
}

pub(crate) fn read_note_download_locked(
    storage: &CheckpointStore,
    scope: &PathScope,
) -> Result<Option<PeerNoteDownload>> {
    if !storage.contains(CATALOG_ROOM)? {
        return Ok(None);
    }
    let (received, total) = match storage.note_download_counts_indexed(scope)? {
        Some(counts) => counts,
        None => {
            Catalog::note_download_counts(&storage.load(CATALOG_ROOM)?.document, storage, scope)?
        }
    };
    Ok(Some(PeerNoteDownload { received, total }))
}

fn read_sync_progress(
    store: &Mutex<CheckpointStore>,
    own: Option<EndpointId>,
) -> Result<(Option<PeerNoteDownload>, bool)> {
    maybe_block_in_place(|| {
        let storage = lock(store)?;
        let scope = read_own_scope_locked(&storage, own)?;
        let download = read_note_download_locked(&storage, &scope)?;
        let is_initial_sync_complete = storage.contains(PEOPLE_ROOM)?
            && download.as_ref().is_some_and(|d| d.received == d.total);
        Ok((download, is_initial_sync_complete))
    })
}

pub(crate) fn read_initial_sync_complete(
    store: &Mutex<CheckpointStore>,
    own: EndpointId,
) -> Result<bool> {
    Ok(read_sync_progress(store, Some(own))?.1)
}

pub(crate) struct GroupMobile {
    key: RwLock<SecretKey>,
    operation: tokio::sync::Mutex<()>,
    active: tokio::sync::Mutex<Activation>,
    pub presence: Arc<Presence>,
    pub sync: Arc<SyncHub>,
    pub blobs: LocalBlobStore,
}

#[derive(Default)]
struct Activation {
    generation: u64,
    peer: Option<ActivePeer>,
}

struct ActivePeer {
    endpoint: Endpoint,
    listener: JoinHandle<()>,
    presence_worker: Option<JoinHandle<()>>,
    sync_worker: Option<JoinHandle<()>>,
}

impl Drop for ActivePeer {
    fn drop(&mut self) {
        if let Some(worker) = &self.sync_worker {
            worker.abort();
        }
        if let Some(worker) = &self.presence_worker {
            worker.abort();
        }
        self.listener.abort();
    }
}

impl GroupMobile {
    pub fn new(store: &CheckpointStore, blobs: LocalBlobStore) -> Result<Self> {
        let bytes = store.insert_setting(ENDPOINT_KEY, &SecretKey::generate().to_bytes())?;
        let key = SecretKey::from_bytes(
            &bytes
                .try_into()
                .map_err(|_| anyhow::anyhow!("invalid endpoint key"))?,
        );
        let presence = Arc::new(Presence::default());
        presence.set_own_endpoint(key.public());
        let sync = Arc::new(SyncHub::default());
        sync.set_own_endpoint(key.public());
        Ok(Self {
            key: RwLock::new(key),
            operation: tokio::sync::Mutex::new(()),
            active: tokio::sync::Mutex::default(),
            presence,
            sync,
            blobs,
        })
    }

    pub fn endpoint_id(&self) -> EndpointId {
        self.secret_key().public()
    }

    pub async fn local_endpoint_addr(&self) -> Option<EndpointAddr> {
        let active = self.active.lock().await;
        active.peer.as_ref().map(|active| active.endpoint.addr())
    }

    pub fn sign_agent_auth(&self, payload: &[u8]) -> Vec<u8> {
        self.secret_key().sign(payload).to_bytes().to_vec()
    }

    fn secret_key(&self) -> SecretKey {
        self.key.read().expect("endpoint key lock").clone()
    }

    pub fn people(store: &impl crate::checkpoint::CheckpointRead) -> Result<Option<People>> {
        if store.contains(PEOPLE_ROOM)? {
            Ok(Some(People::load(&store.load(PEOPLE_ROOM)?.document)?))
        } else {
            Ok(None)
        }
    }

    pub fn create(
        &self,
        store: &mut CheckpointStore,
        name: &str,
        display_name: &str,
        local_fixture: bool,
    ) -> Result<Group> {
        let group = group::create(store, name, self.endpoint_id(), display_name)?;
        if local_fixture {
            store.set_setting(LOCAL_FIXTURE, b"1")?;
        }
        Ok(group)
    }

    pub fn issue(&self, store: &mut CheckpointStore, name: Option<&str>) -> Result<String> {
        let mut invite = group::issue(store, self.endpoint_id(), name)?;
        let local_fixture =
            store.setting(LOCAL_FIXTURE)?.is_some() || store.setting(LOCAL_ROUTE)?.is_some();
        if local_fixture
            && let Ok(active) = self.active.try_lock()
            && let Some(endpoint) = active.peer.as_ref().map(|active| &active.endpoint)
        {
            invite.loopback = endpoint
                .addr()
                .ip_addrs()
                .find(|address| address.ip().is_loopback())
                .copied();
        }
        invite.encode()
    }

    pub fn set_display_name(&self, store: &mut CheckpointStore, display_name: &str) -> Result<()> {
        group::rename_person(store, self.endpoint_id(), display_name)
    }

    pub fn set_avatar(&self, store: &mut CheckpointStore, avatar: Option<&[u8]>) -> Result<()> {
        group::set_person_avatar(store, self.endpoint_id(), avatar)
    }

    pub fn rename_group(&self, store: &mut CheckpointStore, name: &str) -> Result<Group> {
        group::rename_group(store, self.endpoint_id(), name)
    }

    pub fn set_path_scope(&self, store: &mut CheckpointStore, scope: PathScope) -> Result<()> {
        group::set_peer_path_scope(store, self.endpoint_id(), scope)
    }

    pub fn remove_member(&self, store: &mut CheckpointStore, person_id: Uuid) -> Result<()> {
        group::remove_member(store, self.endpoint_id(), person_id)
    }

    pub fn set_member_hidden(
        &self,
        store: &mut CheckpointStore,
        person_id: Uuid,
        hidden: bool,
    ) -> Result<()> {
        group::set_member_hidden(store, self.endpoint_id(), person_id, hidden)
    }

    pub fn upsert_virtual_member(
        &self,
        store: &mut CheckpointStore,
        stable_key: &str,
        name: &str,
        detail: Option<&str>,
    ) -> Result<group::GroupPerson> {
        group::upsert_virtual_member(store, self.endpoint_id(), stable_key, name, detail)
    }

    pub fn current_person_id(&self, store: &CheckpointStore) -> Result<Option<Uuid>> {
        let Some(roster) = Self::people(store)? else {
            return Ok(None);
        };
        Ok(roster
            .peers
            .get(&self.endpoint_id())
            .and_then(|peer| peer.person))
    }

    pub fn set_device_metadata(
        &self,
        store: &mut CheckpointStore,
        device_id: Uuid,
        device_name: &str,
        device_class: Option<&str>,
    ) -> Result<bool> {
        group::register_device_metadata(
            store,
            self.endpoint_id(),
            device_id,
            device_name,
            device_class,
        )
    }

    pub fn remove_device(
        &self,
        store: &mut CheckpointStore,
        target_device_id: Option<Uuid>,
        target_endpoint: Option<EndpointId>,
    ) -> Result<bool> {
        group::revoke_device_peers(store, self.endpoint_id(), target_device_id, target_endpoint)
    }

    pub fn local_route(&self, store: &CheckpointStore) -> Result<Option<(EndpointId, SocketAddr)>> {
        let local_fixture =
            store.setting(LOCAL_FIXTURE)?.is_some() || store.setting(LOCAL_ROUTE)?.is_some();
        if !local_fixture {
            return Ok(None);
        }
        if let Ok(active) = self.active.try_lock()
            && let Some(endpoint) = active.peer.as_ref().map(|active| &active.endpoint)
            && let Some(addr) = endpoint
                .addr()
                .ip_addrs()
                .find(|address| address.ip().is_loopback())
                .copied()
        {
            return Ok(Some((self.endpoint_id(), addr)));
        }
        read_local_route(store)
    }

    pub fn enroll_paired(
        &self,
        store: &mut CheckpointStore,
        secret_key_bytes: [u8; 32],
        people_snapshot: &[u8],
        device_id: Uuid,
        device_name: &str,
        device_class: Option<&str>,
        local_fixture: bool,
    ) -> Result<()> {
        ensure!(
            !store.contains(PEOPLE_ROOM)?,
            "this store already belongs to a group"
        );
        let key = SecretKey::from_bytes(&secret_key_bytes);
        let checkpoint = store.load(PEOPLE_ROOM)?;
        checkpoint.document.import(people_snapshot)?;
        let roster = People::load(&checkpoint.document)?;
        ensure!(
            roster.is_active_peer(&key.public()),
            "paired device key is not active in group roster"
        );
        store.set_setting(ENDPOINT_KEY, &secret_key_bytes)?;
        if local_fixture {
            store.set_setting(LOCAL_FIXTURE, b"1")?;
            if let Some(route) = crate::pairing::take_paired_local_route(&key.public()) {
                store.set_setting(LOCAL_ROUTE, &serde_json::to_vec(&route)?)?;
            }
        }
        store.save(PEOPLE_ROOM, &checkpoint)?;
        *self.key.write().expect("endpoint key lock") = key.clone();
        self.presence.set_own_endpoint(key.public());
        self.sync.set_own_endpoint(key.public());
        let _ = group::register_peer_author(store, key.public());
        let _ = group::register_device_metadata(
            store,
            key.public(),
            device_id,
            device_name,
            device_class,
        );
        Ok(())
    }

    pub fn set_auto_hide_properties(
        &self,
        store: &mut CheckpointStore,
        keys: &[String],
    ) -> Result<Vec<String>> {
        group::set_auto_hide_properties(store, self.endpoint_id(), keys)
    }

    /// Joins an existing Nostr-identity group using the caller's `nsec` (`NostrKeypair`) and
    /// a contact `EndpointAddr`. Authenticates via `SignedJoinAuth`, runs a 2-pass `PEOPLE_ROOM`
    /// exchange (registering this device's per-group `EndpointId` and `loro_peer_id` under `npub`)
    /// BEFORE exchanging `CATALOG_ROOM`, `note/*`, `ASSETS_ROOM`, and `BLOB_ALPN`.
    pub async fn join_with_nostr(
        &self,
        store: &Mutex<CheckpointStore>,
        group_id: Uuid,
        keypair: &crate::nostr_identity::NostrKeypair,
        contact: EndpointAddr,
        local_fixture: bool,
    ) -> Result<()> {
        let own = self.endpoint_id();
        {
            let mut storage = lock(store)?;
            ensure!(
                !storage.contains(PEOPLE_ROOM)?,
                "this store already belongs to a group"
            );
            save_store_nostr_nsec(&mut storage, &keypair.nsec())?;
            if local_fixture {
                storage.set_setting(LOCAL_FIXTURE, b"1")?;
                if let Some(ip) = contact.ip_addrs().next().copied() {
                    storage.set_setting(LOCAL_ROUTE, &serde_json::to_vec(&(contact.id, ip))?)?;
                }
            }
        }
        let key = self.key.read().expect("endpoint key lock").clone();
        let endpoint = network(local_fixture).bind(key, 0).await?;
        let conn = dial(&endpoint, contact.clone()).await?;
        let auth_bytes = build_join_auth(store, group_id, own);
        let auth = auth_bytes.as_slice();
        let mut rooms = SharedRooms {
            store,
            group_id,
            joining: None,
            remote_peer: Some(conn.remote_id()),
            sync: None,
            wave: None,
        };
        // Pass 1: Pull PEOPLE_ROOM from contact peer.
        exchange(&conn, PEOPLE_ROOM, auth, false, &mut rooms).await?;
        // Pass 2: Register own per-group EndpointId and loro_peer_id under our npub and push back
        // BEFORE exchanging CATALOG_ROOM, note/*, or opening BLOB_ALPN.
        {
            let mut storage = lock(store)?;
            let npub = keypair.npub();
            let author = storage.author();
            let _ = group::register_endpoint_for_npub(&mut storage, own, &npub)?;
            let _ = group::register_loro_peer_for_npub(&mut storage, author, &npub)?;
            for fork_id in storage.local_fork_authors()? {
                let _ = group::register_loro_peer_for_npub(&mut storage, fork_id, &npub)?;
            }
        }
        exchange(&conn, PEOPLE_ROOM, auth, false, &mut rooms).await?;
        // Now sync CATALOG_ROOM, assets + blobs (ahead of notes so inline embeds resolve
        // immediately), notes, and settings.
        exchange(&conn, CATALOG_ROOM, auth, true, &mut rooms).await?;
        exchange(&conn, ASSETS_ROOM, auth, true, &mut rooms).await?;
        let assets = AssetsCatalog::load(&rooms.load_room(ASSETS_ROOM)?.document)?;
        let mut missing_blobs = Vec::new();
        let mut local_blobs = Vec::new();
        for asset in assets.entries() {
            if self.blobs.has_blob(&asset.blake3_hash) {
                local_blobs.push((asset.blake3_hash, asset.byte_len));
            } else {
                missing_blobs.push((asset.blake3_hash, asset.byte_len));
            }
        }
        if !missing_blobs.is_empty() || !local_blobs.is_empty() {
            let blob_store = self.blobs.clone();
            if let Ok(blob_conn) = connect_blob(&endpoint, contact.clone()).await {
                for (hash, len) in missing_blobs {
                    if !blob_store.has_blob(&hash) {
                        let _ = fetch_blob_from_peer(&blob_conn, &blob_store, hash, len).await;
                    }
                }
                for (hash, len) in local_blobs {
                    let _ = push_blob_to_peer(&blob_conn, &blob_store, hash, len).await;
                }
            }
        }
        let note_rooms = {
            let storage = lock(store)?;
            Catalog::load(&storage.load(CATALOG_ROOM)?.document)?.note_rooms(&storage)?
        };
        for (_, room) in note_rooms {
            if let Err(err) = exchange(&conn, &room, auth, true, &mut rooms).await {
                if is_room_skipped(&err) {
                    continue;
                }
                return Err(err);
            }
        }
        let _ = exchange(&conn, SETTINGS_ROOM, auth, true, &mut rooms).await;
        endpoint.close().await;
        Ok(())
    }

    pub async fn enroll(
        &self,
        store: &Mutex<CheckpointStore>,
        token: &str,
        local_fixture: bool,
    ) -> Result<(), WorkspaceError> {
        let _operation = self.operation.lock().await;
        let invite = GroupInvite::decode(token).map_err(|_| WorkspaceError::InvalidInvite)?;
        if invite.loopback.is_some() && !local_fixture {
            return Err(WorkspaceError::InvalidInvite);
        }
        let result = async {
            ensure!(
                !lock(store)?.contains(PEOPLE_ROOM)?,
                "this store already belongs to a group"
            );
            let key = invite.secret();
            let endpoint = network(invite.loopback.is_some())
                .bind(key.clone(), 0)
                .await?;
            let result = join_with(&endpoint, store, &invite).await;
            endpoint.close().await;
            if let Err(error) = result
                && !lock(store)?.contains(PEOPLE_ROOM)?
            {
                return Err(error);
            }
            *self.key.write().expect("endpoint key lock") = key.clone();
            self.presence.set_own_endpoint(key.public());
            self.sync.set_own_endpoint(key.public());
            {
                let mut storage = lock(store)?;
                let _ = group::register_peer_author(&mut storage, key.public());
            }
            Ok(())
        }
        .await;
        result.map_err(peer_error)
    }

    pub async fn synchronize(
        &self,
        store: Arc<Mutex<CheckpointStore>>,
    ) -> Result<(), WorkspaceError> {
        let generation = self.active.lock().await.generation;
        let _operation = self.operation.lock().await;
        let result = async {
            {
                let mut storage = lock(&store)?;
                let _ = group::register_peer_author(&mut storage, self.endpoint_id());
            }
            let (group, network, addresses) = self.routes(&store)?;
            let group_id = group.id;
            let endpoint = self
                .endpoint(&network, store.clone(), group_id, generation, false, false)
                .await?;
            let mut rounds = addresses
                .into_iter()
                .map(|address| {
                    synchronize_with(
                        &endpoint,
                        address,
                        &store,
                        group_id,
                        Some(self.sync.clone()),
                        self.blobs.clone(),
                    )
                })
                .collect::<FuturesUnordered<_>>();
            let mut last_error = None;
            let mut connected = false;
            while let Some(round) = rounds.next().await {
                match round {
                    Ok(()) => connected = true,
                    Err(error) => last_error = Some(error),
                }
            }
            match last_error {
                Some(error) if !connected => Err(error),
                _ => Ok(()),
            }
        }
        .await;
        result.map_err(peer_error)
    }

    pub async fn start_presence(
        &self,
        store: Arc<Mutex<CheckpointStore>>,
    ) -> Result<(), WorkspaceError> {
        let generation = self.active.lock().await.generation;
        let (group, network, _) = self.routes(&store).map_err(peer_error)?;
        self.endpoint(&network, store, group.id, generation, true, false)
            .await
            .map_err(peer_error)?;
        Ok(())
    }

    pub async fn start_sync(
        &self,
        store: Arc<Mutex<CheckpointStore>>,
    ) -> Result<(), WorkspaceError> {
        let generation = self.active.lock().await.generation;
        {
            let mut storage = lock(&store).map_err(peer_error)?;
            let _ = group::register_peer_author(&mut storage, self.endpoint_id());
        }
        let (group, network, _) = self.routes(&store).map_err(peer_error)?;
        self.endpoint(&network, store, group.id, generation, false, true)
            .await
            .map_err(peer_error)?;
        Ok(())
    }

    pub fn nudge_sync(&self) {
        self.sync.nudge();
    }

    pub async fn wait_for_relay(&self, store: Arc<Mutex<CheckpointStore>>) -> Result<()> {
        let generation = self.active.lock().await.generation;
        let (group, network, _) = self.routes(&store)?;
        ensure!(
            matches!(network, PeerNetwork::Public),
            "group uses a local fixture"
        );
        let endpoint = self
            .endpoint(&network, store, group.id, generation, false, false)
            .await?;
        endpoint.online().await;
        Ok(())
    }

    fn routes(
        &self,
        store: &Mutex<CheckpointStore>,
    ) -> Result<(Group, PeerNetwork, Vec<EndpointAddr>)> {
        let storage = lock(store)?;
        routes(&storage, self.endpoint_id())
    }

    async fn endpoint(
        &self,
        network: &PeerNetwork,
        store: Arc<Mutex<CheckpointStore>>,
        group_id: Uuid,
        generation: u64,
        start_presence: bool,
        start_sync: bool,
    ) -> Result<Endpoint> {
        let mut active = self.active.lock().await;
        ensure!(active.generation == generation, "workspace peer paused");
        if active.peer.is_none() {
            let endpoint = network.bind(self.secret_key(), 0).await?;
            let listener = tokio::spawn(accept_peers(
                endpoint.clone(),
                store.clone(),
                group_id,
                self.presence.clone(),
                self.sync.clone(),
                self.blobs.clone(),
                matches!(network, PeerNetwork::Loopback),
            ));
            active.peer = Some(ActivePeer {
                endpoint,
                listener,
                presence_worker: None,
                sync_worker: None,
            });
        }
        let active = active.peer.as_mut().expect("activated endpoint");
        if start_presence && active.presence_worker.is_none() {
            active.presence_worker = Some(tokio::spawn(publish_presence(
                active.endpoint.clone(),
                store.clone(),
                group_id,
                self.presence.clone(),
                self.sync.clone(),
            )));
        }
        if start_sync && active.sync_worker.is_none() {
            active.sync_worker = Some(tokio::spawn(maintain_sync(
                active.endpoint.clone(),
                store,
                group_id,
                self.sync.clone(),
                self.blobs.clone(),
            )));
        }
        Ok(active.endpoint.clone())
    }

    pub async fn pause(&self) {
        let peer = {
            let mut active = self.active.lock().await;
            active.generation = active.generation.wrapping_add(1);
            self.presence.clear_all_local();
            self.sync.reset();
            active.peer.take()
        };
        if let Some(peer) = peer {
            peer.endpoint.close().await;
        }
    }
}

async fn join_with(
    endpoint: &Endpoint,
    store: &Mutex<CheckpointStore>,
    invite: &GroupInvite,
) -> Result<()> {
    let mut pending = invite
        .addresses()
        .map(|address| dial(endpoint, address))
        .collect::<FuturesUnordered<_>>();
    let mut last_error = None;
    while let Some(connection) = pending.next().await {
        let result = async {
            let connection = connection?;
            let mut rooms = SharedRooms {
                store,
                group_id: invite.group.id,
                joining: Some((invite, connection.remote_id())),
                remote_peer: Some(connection.remote_id()),
                sync: None,
                wave: None,
            };
            exchange(
                &connection,
                PEOPLE_ROOM,
                invite.group.id.as_bytes(),
                false,
                &mut rooms,
            )
            .await
        }
        .await;
        match result {
            Ok(()) => return Ok(()),
            Err(error) => last_error = Some(error),
        }
    }
    Err(last_error.context("invite contains no reachable peers")?)
}

struct RestrictedCatalogIndex {
    active_notes: HashMap<Uuid, WorkspacePath>,
    resolver: PathResolver,
}

enum CatalogScopeIndex {
    Unrestricted(HashSet<Uuid>),
    Restricted(RestrictedCatalogIndex),
}

struct ScopeSnapshot {
    effective_scope: EffectiveScope,
    catalog: CatalogScopeIndex,
    active_settings: HashMap<Uuid, crate::workspace_path::SettingsPath>,
}

impl ScopeSnapshot {
    fn load(
        storage: &CheckpointStore,
        group_id: Uuid,
        own: EndpointId,
        remote: EndpointId,
    ) -> Result<Option<Self>> {
        let Some(people) = GroupMobile::people(storage)? else {
            return Ok(None);
        };
        if people.group.id != group_id
            || !people.is_active_peer(&own)
            || !people.is_active_peer(&remote)
        {
            return Ok(None);
        }
        let effective_scope = people
            .peer_scope(&own)
            .intersect(people.peer_scope(&remote));
        let catalog = if effective_scope.is_unrestricted() {
            let active_ids = if storage.contains(CATALOG_ROOM)? {
                Catalog::active_ids(&storage.load(CATALOG_ROOM)?.document)?
            } else {
                HashSet::new()
            };
            CatalogScopeIndex::Unrestricted(active_ids)
        } else if storage.contains(CATALOG_ROOM)? {
            let catalog = Catalog::load(&storage.load(CATALOG_ROOM)?.document)?;
            let paths: Vec<WorkspacePath> = catalog.entries().map(|entry| entry.path).collect();
            let active_notes: HashMap<Uuid, WorkspacePath> = catalog
                .all_entries()
                .map(|entry| (entry.document, entry.path))
                .collect();
            let resolver = PathResolver::new(&paths);
            CatalogScopeIndex::Restricted(RestrictedCatalogIndex {
                active_notes,
                resolver,
            })
        } else {
            CatalogScopeIndex::Restricted(RestrictedCatalogIndex {
                active_notes: HashMap::new(),
                resolver: PathResolver::new(std::iter::empty()),
            })
        };
        let active_settings = if storage.contains(SETTINGS_ROOM)? {
            SettingsCatalog::load(&storage.load(SETTINGS_ROOM)?.document)?
                .entries()
                .map(|entry| (entry.document, entry.path))
                .collect()
        } else {
            HashMap::new()
        };
        Ok(Some(Self {
            effective_scope,
            catalog,
            active_settings,
        }))
    }

    fn note_access(&self, id: Uuid) -> RoomAccess {
        match &self.catalog {
            CatalogScopeIndex::Unrestricted(active_ids) => {
                if active_ids.contains(&id) {
                    RoomAccess::Allowed(Permission::Write)
                } else {
                    RoomAccess::NotFound
                }
            }
            CatalogScopeIndex::Restricted(index) => match index.active_notes.get(&id) {
                None => RoomAccess::NotFound,
                Some(wp)
                    if self
                        .effective_scope
                        .matches_workspace_path(wp, &index.resolver) =>
                {
                    RoomAccess::Allowed(Permission::Write)
                }
                Some(_) => RoomAccess::OutOfScope,
            },
        }
    }

    fn note_is_in_scope(&self, id: Uuid) -> bool {
        matches!(self.note_access(id), RoomAccess::Allowed(_))
    }

    fn room_access(&self, room: &str) -> RoomAccess {
        if matches!(
            room,
            PEOPLE_ROOM
                | CATALOG_ROOM
                | ASSETS_ROOM
                | SETTINGS_ROOM
                | PLUGIN_DATA_ROOM
                | PROPERTY_SCHEMA_ROOM
        ) {
            return RoomAccess::Allowed(Permission::Write);
        }
        if let Some(id) = room
            .strip_prefix("note/")
            .and_then(|raw| Uuid::parse_str(raw).ok())
        {
            if room != format!("note/{id}") {
                return RoomAccess::NotFound;
            }
            return self.note_access(id);
        }
        if let Some(id) = room
            .strip_prefix("settings/")
            .and_then(|raw| Uuid::parse_str(raw).ok())
        {
            if room != format!("settings/{id}") {
                return RoomAccess::NotFound;
            }
            let Some(sp) = self.active_settings.get(&id) else {
                return RoomAccess::NotFound;
            };
            return if self.effective_scope.is_unrestricted()
                || self.effective_scope.matches_settings_path(sp)
            {
                RoomAccess::Allowed(Permission::Write)
            } else {
                RoomAccess::OutOfScope
            };
        }
        if let Some(id) = parse_plugin_data_room(room) {
            return self.note_access(id);
        }
        RoomAccess::NotFound
    }

    fn in_scope_note_ids(&self) -> BTreeSet<Uuid> {
        let CatalogScopeIndex::Restricted(index) = &self.catalog else {
            return BTreeSet::new();
        };
        index
            .active_notes
            .iter()
            .filter(|(_, wp)| {
                self.effective_scope
                    .matches_workspace_path(wp, &index.resolver)
            })
            .map(|(id, _)| *id)
            .collect()
    }

    fn note_rooms(&self, storage: &CheckpointStore) -> Result<Vec<(bool, String)>> {
        match &self.catalog {
            CatalogScopeIndex::Unrestricted(_) => {
                Catalog::load(&storage.load(CATALOG_ROOM)?.document)?.note_rooms(storage)
            }
            CatalogScopeIndex::Restricted(index) => {
                let present = storage.present_note_rooms()?;
                let start_key = crate::start_page::resolve_store_start_page_storage_path(storage)
                    .ok()
                    .flatten()
                    .map(|wp| wp.comparison_key());
                let in_scope = index.active_notes.iter().filter_map(|(id, wp)| {
                    self.effective_scope
                        .matches_workspace_path(wp, &index.resolver)
                        .then_some((*id, wp))
                });
                Ok(crate::start_page::prioritize_note_rooms(
                    in_scope,
                    &present,
                    start_key.as_deref(),
                ))
            }
        }
    }
}

fn collect_in_scope_blobs(
    storage: &CheckpointStore,
    blobs: &LocalBlobStore,
    effective_scope: &EffectiveScope,
) -> Result<(Vec<([u8; 32], u64)>, Vec<([u8; 32], u64)>)> {
    if !storage.contains(ASSETS_ROOM)? {
        return Ok((Vec::new(), Vec::new()));
    }
    let assets = AssetsCatalog::load(&storage.load(ASSETS_ROOM)?.document)?;
    let mut seen = HashSet::new();
    let mut missing_blobs = Vec::new();
    let mut local_blobs = Vec::new();
    for asset in assets.entries() {
        if !effective_scope.matches_asset_path(&asset.path) {
            continue;
        }
        if !seen.insert(asset.blake3_hash) {
            continue;
        }
        if blobs.has_blob(&asset.blake3_hash) {
            local_blobs.push((asset.blake3_hash, asset.byte_len));
        } else {
            missing_blobs.push((asset.blake3_hash, asset.byte_len));
        }
    }
    Ok((missing_blobs, local_blobs))
}

fn spawn_in_scope_blob_sync(
    endpoint: &Endpoint,
    peer_addr: EndpointAddr,
    store: &Arc<Mutex<CheckpointStore>>,
    blobs: &LocalBlobStore,
    sync: Option<Arc<SyncHub>>,
    group_id: Uuid,
    own: EndpointId,
    remote: EndpointId,
    include_local: bool,
) {
    let Ok((missing_blobs, local_blobs)) = (|| -> Result<_> {
        let storage = lock(store)?;
        let Some(snapshot) = ScopeSnapshot::load(&storage, group_id, own, remote)? else {
            return Ok((Vec::new(), Vec::new()));
        };
        collect_in_scope_blobs(&storage, blobs, &snapshot.effective_scope)
    })() else {
        return;
    };
    let local_blobs = if include_local {
        local_blobs
    } else {
        Vec::new()
    };
    if !missing_blobs.is_empty() || !local_blobs.is_empty() {
        tokio::spawn(sync_blobs_with_peer(
            endpoint.clone(),
            peer_addr,
            store.clone(),
            blobs.clone(),
            sync,
            missing_blobs,
            local_blobs,
        ));
    }
}

#[allow(clippy::too_many_arguments)]
fn spawn_filtered_local_blob_push(
    endpoint: &Endpoint,
    peer_addr: EndpointAddr,
    store: &Arc<Mutex<CheckpointStore>>,
    blobs: &LocalBlobStore,
    sync: Option<Arc<SyncHub>>,
    group_id: Uuid,
    own: EndpointId,
    remote: EndpointId,
    candidates: Vec<([u8; 32], u64)>,
) {
    let Ok(local_blobs) = (|| -> Result<Vec<([u8; 32], u64)>> {
        let storage = lock(store)?;
        let Some(snapshot) = ScopeSnapshot::load(&storage, group_id, own, remote)? else {
            return Ok(Vec::new());
        };
        if snapshot.effective_scope.is_unrestricted() {
            return Ok(candidates
                .into_iter()
                .filter(|(hash, _)| blobs.has_blob(hash))
                .collect());
        }
        if !storage.contains(ASSETS_ROOM)? {
            return Ok(Vec::new());
        }
        let assets = AssetsCatalog::load(&storage.load(ASSETS_ROOM)?.document)?;
        let allowed_hashes: HashSet<[u8; 32]> = assets
            .entries()
            .filter(|entry| snapshot.effective_scope.matches_asset_path(&entry.path))
            .map(|entry| entry.blake3_hash)
            .collect();
        Ok(candidates
            .into_iter()
            .filter(|(hash, _)| allowed_hashes.contains(hash) && blobs.has_blob(hash))
            .collect())
    })() else {
        return;
    };
    if !local_blobs.is_empty() {
        tokio::spawn(sync_blobs_with_peer(
            endpoint.clone(),
            peer_addr,
            store.clone(),
            blobs.clone(),
            sync,
            Vec::new(),
            local_blobs,
        ));
    }
}

async fn synchronize_with(
    endpoint: &Endpoint,
    address: EndpointAddr,
    store: &Arc<Mutex<CheckpointStore>>,
    group_id: Uuid,
    sync: Option<Arc<SyncHub>>,
    blobs: LocalBlobStore,
) -> Result<()> {
    let conn = dial(endpoint, address.clone()).await?;
    let _ = catch_up(
        &conn,
        endpoint,
        address,
        endpoint.id(),
        store,
        group_id,
        sync,
        blobs,
        true,
    )
    .await?;
    Ok(())
}

#[allow(clippy::too_many_arguments)]
async fn catch_up(
    conn: &Connection,
    endpoint: &Endpoint,
    peer_addr: EndpointAddr,
    own: EndpointId,
    store: &Arc<Mutex<CheckpointStore>>,
    group_id: Uuid,
    sync: Option<Arc<SyncHub>>,
    blobs: LocalBlobStore,
    await_blobs: bool,
) -> Result<(EffectiveScope, BTreeSet<Uuid>)> {
    let remote = conn.remote_id();
    let mut rooms = SharedRooms {
        store: store.as_ref(),
        group_id,
        joining: None,
        remote_peer: Some(remote),
        sync: sync.clone(),
        wave: None,
    };
    let auth_bytes = build_join_auth(store.as_ref(), group_id, own);
    let auth = auth_bytes.as_slice();
    let remote_batches = begin_document_wave(conn, DOCUMENT_WAVE_START, auth).await?;
    rooms.begin_remote_wave();
    exchange(conn, PEOPLE_ROOM, auth, false, &mut rooms).await?;
    let updated_people = {
        let mut storage = lock(store)?;
        if let Some(kp) = load_store_nostr_keypair(&storage) {
            let npub = kp.npub();
            let author = storage.author();
            let mut updated = false;
            updated |= group::register_endpoint_for_npub(&mut storage, own, &npub)?;
            updated |= group::register_loro_peer_for_npub(&mut storage, author, &npub)?;
            for fork_id in storage.local_fork_authors()? {
                updated |= group::register_loro_peer_for_npub(&mut storage, fork_id, &npub)?;
            }
            updated
        } else {
            false
        }
    };
    if updated_people {
        exchange(conn, PEOPLE_ROOM, auth, false, &mut rooms).await?;
    }
    {
        let storage = lock(store)?;
        let people = GroupMobile::people(&storage)?.context("missing people file")?;
        ensure!(
            people.is_active_peer(&own) && people.is_active_peer(&remote),
            "peer was removed from the group"
        );
    }
    exchange(conn, CATALOG_ROOM, auth, true, &mut rooms).await?;
    let (scope_snapshot, note_rooms) = {
        let storage = lock(store)?;
        let snapshot = ScopeSnapshot::load(&storage, group_id, own, remote)?
            .context("peer was removed from the group")?;
        let note_rooms = snapshot.note_rooms(&storage)?;
        (snapshot, note_rooms)
    };
    // Exchange ASSETS_ROOM and start blob transfer BEFORE iterating through all note/*
    // rooms so inline attachments resolve immediately even on large workspaces over slow links.
    exchange(conn, ASSETS_ROOM, auth, true, &mut rooms).await?;
    let (missing_blobs, local_blobs) = {
        let storage = lock(store)?;
        collect_in_scope_blobs(&storage, &blobs, &scope_snapshot.effective_scope)?
    };
    let mut awaited_blobs = None;
    if !missing_blobs.is_empty() || !local_blobs.is_empty() {
        let fut = sync_blobs_with_peer(
            endpoint.clone(),
            peer_addr,
            store.clone(),
            blobs,
            sync.clone(),
            missing_blobs,
            local_blobs,
        );
        if await_blobs {
            awaited_blobs = Some(fut);
        } else {
            tokio::spawn(fut);
        }
    }
    for (_, room) in note_rooms {
        if let Err(err) = exchange(conn, &room, auth, true, &mut rooms).await {
            if is_room_skipped(&err) {
                continue;
            }
            return Err(err);
        }
    }
    if let Some(fut) = awaited_blobs {
        fut.await;
    }
    match exchange(conn, SETTINGS_ROOM, auth, true, &mut rooms).await {
        Ok(()) => {
            let settings = SettingsCatalog::load(&rooms.load_room(SETTINGS_ROOM)?.document)?;
            for entry in settings.entries() {
                if !scope_snapshot
                    .effective_scope
                    .matches_settings_path(&entry.path)
                {
                    continue;
                }
                if let Err(err) = exchange(
                    conn,
                    &format!("settings/{}", entry.document),
                    auth,
                    true,
                    &mut rooms,
                )
                .await
                {
                    if is_room_skipped(&err) {
                        continue;
                    }
                    return Err(err);
                }
            }
        }
        Err(err) if is_room_skipped(&err) => {}
        Err(err) => return Err(err),
    }
    match exchange(conn, PLUGIN_DATA_ROOM, auth, true, &mut rooms).await {
        Ok(()) => {
            let note_ids: Vec<Uuid> = {
                let catalog = rooms.load_room(PLUGIN_DATA_ROOM)?;
                PluginDataCatalog::active_note_ids(&catalog.document)
                    .into_iter()
                    .filter(|&id| scope_snapshot.note_is_in_scope(id))
                    .collect()
            };
            for note_id in note_ids {
                if let Err(err) =
                    exchange(conn, &plugin_data_room(note_id), auth, true, &mut rooms).await
                {
                    if is_room_skipped(&err) {
                        continue;
                    }
                    return Err(err);
                }
            }
        }
        Err(err) if is_room_skipped(&err) => {}
        Err(err) => return Err(err),
    }
    match exchange(conn, PROPERTY_SCHEMA_ROOM, auth, true, &mut rooms).await {
        Ok(()) => {}
        Err(err) if is_room_skipped(&err) => {}
        Err(err) => return Err(err),
    }
    let synced_in_scope_notes = scope_snapshot.in_scope_note_ids();
    rooms.finish_remote_wave();
    if remote_batches {
        finish_document_wave(conn, DOCUMENT_WAVE_END, auth).await?;
    }
    Ok((scope_snapshot.effective_scope, synced_in_scope_notes))
}

async fn push_rooms(
    conn: &Connection,
    own: EndpointId,
    store: &Mutex<CheckpointStore>,
    group_id: Uuid,
    sync: Option<Arc<SyncHub>>,
    dirty_rooms: &[String],
) -> Result<Vec<Uuid>> {
    let remote = conn.remote_id();
    let mut rooms = SharedRooms {
        store,
        group_id,
        joining: None,
        remote_peer: Some(remote),
        sync,
        wave: None,
    };
    let mut scope_snapshot = {
        let storage = lock(store)?;
        ScopeSnapshot::load(&storage, group_id, own, remote)?
            .context("peer was removed from the group")?
    };
    let auth_bytes = build_join_auth(store, group_id, own);
    let auth = auth_bytes.as_slice();
    let remote_batches = begin_document_wave(conn, DOCUMENT_WAVE_START, auth).await?;
    rooms.begin_remote_wave();
    // Always push PEOPLE_ROOM, CATALOG_ROOM, and ASSETS_ROOM ahead of note/* rooms so remote
    // peers have membership, catalog, and attachment metadata before note bodies arrive.
    let mut ordered_rooms: Vec<&String> = dirty_rooms.iter().collect();
    ordered_rooms.sort_by_key(|r| match r.as_str() {
        PEOPLE_ROOM => 0u8,
        CATALOG_ROOM => 1u8,
        ASSETS_ROOM | SETTINGS_ROOM => 2u8,
        _ => 3u8,
    });
    let mut pushed_notes = Vec::new();
    for room in ordered_rooms {
        match scope_snapshot.room_access(room) {
            RoomAccess::Allowed(_) => {}
            RoomAccess::OutOfScope | RoomAccess::NotFound => continue,
            RoomAccess::Denied => return Err(RoomDeclined::AuthFailed.into()),
        }
        let confirm = room != PEOPLE_ROOM;
        if let Err(err) = exchange(conn, room, auth, confirm, &mut rooms).await {
            if is_room_skipped(&err) {
                continue;
            }
            return Err(err);
        }
        if let Some(id) = room
            .strip_prefix("note/")
            .and_then(|raw| Uuid::parse_str(raw).ok())
            && room == &format!("note/{id}")
        {
            pushed_notes.push(id);
        }
        if matches!(room.as_str(), PEOPLE_ROOM | CATALOG_ROOM | SETTINGS_ROOM) {
            let storage = lock(store)?;
            scope_snapshot = ScopeSnapshot::load(&storage, group_id, own, remote)?
                .context("peer was removed from the group")?;
        }
    }
    rooms.finish_remote_wave();
    if remote_batches {
        finish_document_wave(conn, DOCUMENT_WAVE_END, auth).await?;
    }
    Ok(pushed_notes)
}

async fn maintain_sync(
    endpoint: Endpoint,
    store: Arc<Mutex<CheckpointStore>>,
    group_id: Uuid,
    sync: Arc<SyncHub>,
    blobs: LocalBlobStore,
) {
    let own = endpoint.id();
    let Ok(mut changed) = lock(&store).map(|store| store.access_changes()) else {
        return;
    };
    let mut connections = JoinSet::new();
    let mut active = BTreeMap::<EndpointId, (EndpointAddr, tokio::task::AbortHandle)>::new();
    loop {
        let routes = lock(&store).and_then(|store| routes(&store, own));
        let addresses: BTreeMap<_, _> = match routes {
            Ok((current, _, addresses)) if current.id == group_id => addresses
                .into_iter()
                .map(|address| (address.id, address))
                .collect(),
            _ => BTreeMap::new(),
        };
        let peer_ids: BTreeSet<EndpointId> = addresses.keys().copied().collect();
        sync.set_peer_roster(&peer_ids, &store);
        active.retain(|id, (address, job)| {
            let keep = !job.is_finished() && addresses.get(id) == Some(address);
            if !keep {
                job.abort();
            }
            keep
        });
        for (id, address) in addresses {
            active.entry(id).or_insert_with(|| {
                let job = connections.spawn(sync_with_peer(
                    endpoint.clone(),
                    address.clone(),
                    store.clone(),
                    group_id,
                    sync.clone(),
                    blobs.clone(),
                ));
                (address, job)
            });
        }
        tokio::select! {
            result = changed.changed() => { if result.is_err() { break; } }
            _ = connections.join_next(), if !connections.is_empty() => {}
        }
    }
}

async fn sync_with_peer(
    endpoint: Endpoint,
    address: EndpointAddr,
    store: Arc<Mutex<CheckpointStore>>,
    group_id: Uuid,
    sync: Arc<SyncHub>,
    blobs: LocalBlobStore,
) {
    let own = endpoint.id();
    let remote = address.id;
    let Ok((change_log, mut access_rx)) =
        lock(&store).map(|s| (s.change_log(), s.access_changes()))
    else {
        return;
    };
    let mut changes_rx = change_log.subscribe();
    let mut nudge_rx = sync.subscribe_nudge();
    let mut blob_rx = sync.subscribe_blobs();
    let mut backoff = INITIAL_SYNC_BACKOFF;
    let mut last_err: Option<String> = None;

    loop {
        sync.set_peer_state(remote, PeerLinkState::Connecting, &store);
        let conn = match dial(&endpoint, address.clone()).await {
            Ok(conn) => conn,
            Err(err) => {
                let msg = format!("{err:#}");
                if last_err.as_deref() != Some(msg.as_str()) {
                    eprintln!("[notes-peer] dial {} failed: {}", remote.fmt_short(), msg);
                    last_err = Some(msg);
                }
                sync.set_peer_state(remote, PeerLinkState::BackingOff, &store);
                tokio::select! {
                    _ = sleep(backoff) => {
                        backoff = (backoff * 2).min(MAX_SYNC_BACKOFF);
                    }
                    result = changes_rx.changed() => {
                        if result.is_err() { return; }
                        backoff = INITIAL_SYNC_BACKOFF;
                    }
                    result = nudge_rx.changed() => {
                        if result.is_err() { return; }
                        backoff = INITIAL_SYNC_BACKOFF;
                    }
                    result = access_rx.changed() => {
                        if result.is_err() { return; }
                        backoff = INITIAL_SYNC_BACKOFF;
                    }
                }
                continue;
            }
        };

        backoff = INITIAL_SYNC_BACKOFF;
        if last_err.take().is_some() {
            eprintln!("[notes-peer] connected to {}", remote.fmt_short());
        }
        sync.set_peer_state(remote, PeerLinkState::CatchingUp, &store);
        let _ = access_rx.borrow_and_update();
        let mut last_seq = change_log.current_seq();
        let mut last_blob_seq = sync.current_blob_seq();
        let _ = blob_rx.borrow_and_update();
        let (mut applied_scope, mut synced_in_scope_notes) = match catch_up(
            &conn,
            &endpoint,
            address.clone(),
            own,
            &store,
            group_id,
            Some(sync.clone()),
            blobs.clone(),
            false,
        )
        .await
        {
            Ok(result) => result,
            Err(err) => {
                let msg = format!("{err:#}");
                if last_err.as_deref() != Some(msg.as_str()) {
                    eprintln!(
                        "[notes-peer] catch_up {} failed: {}",
                        remote.fmt_short(),
                        msg
                    );
                    last_err = Some(msg);
                }
                if is_approval_required(&err) {
                    sync.set_peer_state(remote, PeerLinkState::ApprovalRequired, &store);
                    tokio::select! {
                        result = access_rx.changed() => { if result.is_err() { return; } }
                        result = nudge_rx.changed() => { if result.is_err() { return; } }
                        _ = sleep(MAX_SYNC_BACKOFF) => {}
                    }
                    continue;
                }
                sync.set_peer_state(remote, PeerLinkState::BackingOff, &store);
                sleep(backoff).await;
                backoff = (backoff * 2).min(MAX_SYNC_BACKOFF);
                continue;
            }
        };
        sync.set_peer_state(remote, PeerLinkState::Idle, &store);

        // Event-driven push loop over the persistent QUIC connection.
        let mut approval_required = false;
        loop {
            let remote_assets_changed = change_log.has_remote_change_since(last_seq, ASSETS_ROOM);
            match change_log.since(last_seq, Some(remote)) {
                RoomDelta::Rooms { next_seq, rooms } if !rooms.is_empty() => {
                    last_seq = next_seq;
                    let local_assets_changed = rooms.iter().any(|r| r == ASSETS_ROOM);
                    match push_rooms(&conn, own, &store, group_id, Some(sync.clone()), &rooms).await
                    {
                        Ok(pushed_notes) => {
                            if !applied_scope.is_unrestricted() {
                                synced_in_scope_notes.extend(pushed_notes);
                            }
                        }
                        Err(err) => {
                            approval_required = is_approval_required(&err);
                            break;
                        }
                    }
                    if local_assets_changed || remote_assets_changed {
                        spawn_in_scope_blob_sync(
                            &endpoint,
                            address.clone(),
                            &store,
                            &blobs,
                            Some(sync.clone()),
                            group_id,
                            own,
                            remote,
                            local_assets_changed,
                        );
                    }
                    continue;
                }
                RoomDelta::FullSync { next_seq } => {
                    last_seq = next_seq;
                    let blob_seq_before = sync.current_blob_seq();
                    let _ = access_rx.borrow_and_update();
                    sync.set_peer_state(remote, PeerLinkState::CatchingUp, &store);
                    match catch_up(
                        &conn,
                        &endpoint,
                        address.clone(),
                        own,
                        &store,
                        group_id,
                        Some(sync.clone()),
                        blobs.clone(),
                        false,
                    )
                    .await
                    {
                        Ok((scope, synced_notes)) => {
                            applied_scope = scope;
                            synced_in_scope_notes = synced_notes;
                            last_blob_seq = blob_seq_before;
                            sync.set_peer_state(remote, PeerLinkState::Idle, &store);
                        }
                        Err(err) => {
                            approval_required = is_approval_required(&err);
                            break;
                        }
                    }
                    continue;
                }
                RoomDelta::Rooms { next_seq, .. } => {
                    last_seq = next_seq;
                    if remote_assets_changed {
                        spawn_in_scope_blob_sync(
                            &endpoint,
                            address.clone(),
                            &store,
                            &blobs,
                            Some(sync.clone()),
                            group_id,
                            own,
                            remote,
                            false,
                        );
                    }
                }
            }

            tokio::select! {
                result = changes_rx.changed() => {
                    if result.is_err() { return; }
                }
                result = blob_rx.changed() => {
                    if result.is_err() { return; }
                    let (next_blob_seq, newly_stored) = sync.blobs_since(last_blob_seq, Some(remote));
                    last_blob_seq = next_blob_seq;
                    match newly_stored {
                        None => {
                            spawn_in_scope_blob_sync(
                                &endpoint,
                                address.clone(),
                                &store,
                                &blobs,
                                Some(sync.clone()),
                                group_id,
                                own,
                                remote,
                                true,
                            );
                        }
                        Some(candidates) if !candidates.is_empty() => {
                            spawn_filtered_local_blob_push(
                                &endpoint,
                                address.clone(),
                                &store,
                                &blobs,
                                Some(sync.clone()),
                                group_id,
                                own,
                                remote,
                                candidates,
                            );
                        }
                        Some(_) => {}
                    }
                }
                _ = conn.closed() => {
                    break;
                }
                result = access_rx.changed() => {
                    if result.is_err() { return; }
                    let (next_scope, current_in_scope_notes, own_missing_in_scope) =
                        match lock(&store) {
                            Ok(storage) => {
                                let snapshot =
                                    ScopeSnapshot::load(&storage, group_id, own, remote)
                                        .ok()
                                        .flatten();
                                let own_scope = read_own_scope_locked(&storage, Some(own))
                                    .unwrap_or_else(|_| PathScope::unrestricted());
                                let own_missing = !own_scope.is_unrestricted()
                                    && read_note_download_locked(&storage, &own_scope)
                                        .ok()
                                        .flatten()
                                        .is_some_and(|d| d.received < d.total);
                                match snapshot {
                                    Some(snap) => {
                                        let ids = snap.in_scope_note_ids();
                                        (Some(snap.effective_scope), ids, own_missing)
                                    }
                                    None => (None, BTreeSet::new(), own_missing),
                                }
                            }
                            Err(_) => (None, BTreeSet::new(), false),
                        };
                    let scope_changed = next_scope.as_ref() != Some(&applied_scope);
                    let newly_in_scope = !applied_scope.is_unrestricted()
                        && current_in_scope_notes
                            .iter()
                            .any(|id| !synced_in_scope_notes.contains(id));
                    if scope_changed || newly_in_scope || own_missing_in_scope {
                        let seq_before = change_log.current_seq();
                        let blob_seq_before = sync.current_blob_seq();
                        sync.set_peer_state(remote, PeerLinkState::CatchingUp, &store);
                        match catch_up(
                            &conn,
                            &endpoint,
                            address.clone(),
                            own,
                            &store,
                            group_id,
                            Some(sync.clone()),
                            blobs.clone(),
                            false,
                        )
                        .await
                        {
                            Ok((scope, synced_notes)) => {
                                applied_scope = scope;
                                synced_in_scope_notes = synced_notes;
                                last_seq = seq_before;
                                last_blob_seq = blob_seq_before;
                                sync.set_peer_state(remote, PeerLinkState::Idle, &store);
                            }
                            Err(err) => {
                                approval_required = is_approval_required(&err);
                                break;
                            }
                        }
                    } else if !applied_scope.is_unrestricted() {
                        synced_in_scope_notes.retain(|id| current_in_scope_notes.contains(id));
                    }
                }
                result = nudge_rx.changed() => {
                    if result.is_err() { return; }
                    let _ = access_rx.borrow_and_update();
                    let seq_before = change_log.current_seq();
                    let blob_seq_before = sync.current_blob_seq();
                    match catch_up(
                        &conn,
                        &endpoint,
                        address.clone(),
                        own,
                        &store,
                        group_id,
                        Some(sync.clone()),
                        blobs.clone(),
                        false,
                    )
                    .await
                    {
                        Ok((scope, synced_notes)) => {
                            applied_scope = scope;
                            synced_in_scope_notes = synced_notes;
                            last_seq = seq_before;
                            last_blob_seq = blob_seq_before;
                        }
                        Err(err) => {
                            approval_required = is_approval_required(&err);
                            break;
                        }
                    }
                }
            }
        }

        if approval_required {
            sync.set_peer_state(remote, PeerLinkState::ApprovalRequired, &store);
            tokio::select! {
                result = access_rx.changed() => { if result.is_err() { return; } }
                result = nudge_rx.changed() => { if result.is_err() { return; } }
                _ = sleep(MAX_SYNC_BACKOFF) => {}
            }
            continue;
        }
        sync.set_peer_state(remote, PeerLinkState::BackingOff, &store);
        tokio::select! {
            _ = sleep(backoff) => {
                backoff = (backoff * 2).min(MAX_SYNC_BACKOFF);
            }
            result = changes_rx.changed() => {
                if result.is_err() { return; }
                backoff = INITIAL_SYNC_BACKOFF;
            }
            result = nudge_rx.changed() => {
                if result.is_err() { return; }
                backoff = INITIAL_SYNC_BACKOFF;
            }
        }
    }
}

fn is_approval_required(error: &anyhow::Error) -> bool {
    matches!(
        error.downcast_ref::<RoomDeclined>(),
        Some(RoomDeclined::AuthFailed)
    )
}

fn is_room_skipped(error: &anyhow::Error) -> bool {
    matches!(
        error.downcast_ref::<RoomDeclined>(),
        Some(RoomDeclined::OutOfScope | RoomDeclined::NotFound)
    )
}

pub(crate) fn read_local_route(
    storage: &CheckpointStore,
) -> Result<Option<(EndpointId, SocketAddr)>> {
    storage
        .setting(LOCAL_ROUTE)?
        .map(|bytes| serde_json::from_slice::<(EndpointId, SocketAddr)>(&bytes))
        .transpose()
        .map_err(Into::into)
}

fn read_secret_key(storage: &CheckpointStore) -> Result<Option<SecretKey>> {
    let Some(bytes) = storage.setting(ENDPOINT_KEY)? else {
        return Ok(None);
    };
    let arr: [u8; 32] = bytes
        .try_into()
        .map_err(|_| anyhow::anyhow!("invalid endpoint key"))?;
    Ok(Some(SecretKey::from_bytes(&arr)))
}

const PEOPLE_PROPAGATION_TIMEOUT: Duration = Duration::from_secs(5);

/// Best-effort propagation of `PEOPLE_ROOM` from an inactive group store on disk to its
/// reachable peers so newly paired or revoked devices take effect without switching groups.
pub(crate) async fn propagate_people_room(state_path: &Path) -> Result<()> {
    let store = CheckpointStore::open(state_path)?;
    let Some(key) = read_secret_key(&store)? else {
        return Ok(());
    };
    let (group, peer_network, addresses) = match routes(&store, key.public()) {
        Ok(value) => value,
        Err(_) => return Ok(()),
    };
    if addresses.is_empty() {
        return Ok(());
    }
    let store = Arc::new(Mutex::new(store));
    let endpoint = peer_network.bind(key, 0).await?;
    let group_id = group.id;
    let _ = timeout(PEOPLE_PROPAGATION_TIMEOUT, async {
        let mut rounds = addresses
            .into_iter()
            .map(|address| {
                let endpoint = endpoint.clone();
                let store = store.clone();
                async move {
                    let conn = dial(&endpoint, address).await?;
                    let remote = conn.remote_id();
                    let mut rooms = SharedRooms {
                        store: &store,
                        group_id,
                        joining: None,
                        remote_peer: Some(remote),
                        sync: None,
                        wave: None,
                    };
                    exchange(&conn, PEOPLE_ROOM, group_id.as_bytes(), false, &mut rooms).await
                }
            })
            .collect::<FuturesUnordered<_>>();
        while rounds.next().await.is_some() {}
    })
    .await;
    let _ = timeout(Duration::from_secs(2), endpoint.close()).await;
    Ok(())
}

/// Runs `propagate_people_room` on the active Tokio runtime when called from async context
/// (avoiding blocking a `current_thread` runtime), or on a short-lived local runtime when
/// invoked synchronously from FFI / non-async callers.
pub(crate) fn spawn_or_run_people_propagation(state_path: PathBuf) {
    let has_routes = CheckpointStore::open(&state_path)
        .ok()
        .and_then(|store| {
            let key = read_secret_key(&store).ok()??;
            let (_, _, addresses) = routes(&store, key.public()).ok()?;
            Some(!addresses.is_empty())
        })
        .unwrap_or(false);
    if !has_routes {
        return;
    }
    if let Ok(handle) = tokio::runtime::Handle::try_current() {
        handle.spawn(async move {
            let _ = propagate_people_room(&state_path).await;
        });
    } else if let Ok(rt) = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    {
        let _ = rt.block_on(propagate_people_room(&state_path));
    }
}

fn routes(
    storage: &CheckpointStore,
    own: EndpointId,
) -> Result<(Group, PeerNetwork, Vec<EndpointAddr>)> {
    let people = GroupMobile::people(storage)?.context("this device is unlinked")?;
    if !people.is_active_peer(&own) {
        return Err(RoomDeclined::AuthFailed.into());
    }
    let local = read_local_route(storage)?;
    let local_fixture = storage.setting(LOCAL_FIXTURE)?.is_some() || local.is_some();
    let addresses = people
        .active_peer_endpoints()
        .into_iter()
        .filter(|peer| *peer != own)
        .filter_map(|peer| {
            if let Some((id, local)) = local {
                (id == peer).then(|| EndpointAddr::new(id).with_ip_addr(local))
            } else if local_fixture {
                None
            } else {
                Some(EndpointAddr::new(peer))
            }
        })
        .collect();
    Ok((people.group, network(local_fixture), addresses))
}

async fn publish_presence(
    endpoint: Endpoint,
    store: Arc<Mutex<CheckpointStore>>,
    group_id: Uuid,
    presence: Arc<Presence>,
    sync: Arc<SyncHub>,
) {
    let own = endpoint.id();
    let Ok(mut changed) = lock(&store).map(|store| store.access_changes()) else {
        return;
    };
    let mut connections = JoinSet::new();
    let mut active = BTreeMap::<EndpointId, (EndpointAddr, tokio::task::AbortHandle)>::new();
    loop {
        let routes = lock(&store).and_then(|store| routes(&store, own));
        let addresses: BTreeMap<_, _> = match routes {
            Ok((current, network, addresses)) if current.id == group_id => addresses
                .into_iter()
                .filter(|address| matches!(network, PeerNetwork::Loopback) || own < address.id)
                .map(|address| (address.id, address))
                .collect(),
            _ => BTreeMap::new(),
        };
        active.retain(|id, (address, job)| {
            let keep = !job.is_finished() && addresses.get(id) == Some(address);
            if !keep {
                job.abort();
            }
            keep
        });
        for (id, address) in addresses {
            active.entry(id).or_insert_with(|| {
                let job = connections.spawn(presence_with(
                    endpoint.clone(),
                    address.clone(),
                    store.clone(),
                    group_id,
                    presence.clone(),
                    sync.clone(),
                ));
                (address, job)
            });
        }
        let next_expiry = presence.next_local_expiry();
        tokio::select! {
            result = changed.changed() => { if result.is_err() { break; } }
            _ = async {
                if let Some(deadline) = next_expiry {
                    tokio::time::sleep_until(deadline).await;
                }
            }, if next_expiry.is_some() => {
                presence.reap_expired_local();
            }
            _ = connections.join_next(), if !connections.is_empty() => {}
        }
    }
}

fn next_presence_backoff(current: Duration) -> Duration {
    (current * 2).min(MAX_PRESENCE_BACKOFF)
}

async fn wait_for_peer_online(
    peer_online_rx: &mut watch::Receiver<(u64, Option<EndpointId>)>,
    target: EndpointId,
) -> Result<(), watch::error::RecvError> {
    loop {
        peer_online_rx.changed().await?;
        if peer_online_rx.borrow().1 == Some(target) {
            return Ok(());
        }
    }
}

async fn wait_for_presence_retry(
    delay: &mut Duration,
    target: EndpointId,
    access_rx: &mut watch::Receiver<()>,
    peer_online_rx: &mut watch::Receiver<(u64, Option<EndpointId>)>,
) -> bool {
    tokio::select! {
        _ = sleep(*delay) => {
            *delay = next_presence_backoff(*delay);
            true
        }
        result = access_rx.changed() => {
            if result.is_err() {
                return false;
            }
            *delay = INITIAL_PRESENCE_BACKOFF;
            true
        }
        result = wait_for_peer_online(peer_online_rx, target) => {
            if result.is_err() {
                return false;
            }
            *delay = INITIAL_PRESENCE_BACKOFF;
            true
        }
    }
}

async fn presence_with(
    endpoint: Endpoint,
    address: EndpointAddr,
    store: Arc<Mutex<CheckpointStore>>,
    group_id: Uuid,
    presence: Arc<Presence>,
    sync: Arc<SyncHub>,
) {
    let Ok(mut access_rx) = lock(&store).map(|store| store.access_changes()) else {
        return;
    };
    let mut peer_online_rx = sync.subscribe_peer_online();
    let mut delay = INITIAL_PRESENCE_BACKOFF;
    let mut warm: Option<Connection> = None;
    loop {
        let cached = warm
            .take()
            .filter(|connection| connection.close_reason().is_none());
        let reused = cached.is_some();
        let _ = access_rx.borrow_and_update();
        let _ = peer_online_rx.borrow_and_update();
        let result = async {
            let connection = match cached {
                Some(connection) => connection,
                None => dial(&endpoint, address.clone()).await?,
            };
            let allowed = || group_presence_allowed(&store, group_id, endpoint.id(), address.id);
            let access_changed = lock(&store)?.access_changes();
            presence::request_group(
                &connection,
                group_id.as_bytes(),
                &presence,
                access_changed,
                allowed,
            )
            .await?;
            Ok::<_, anyhow::Error>(connection)
        }
        .await;
        if let Ok(connection) = result {
            warm = Some(connection);
            delay = INITIAL_PRESENCE_BACKOFF;
        } else if reused {
            delay = INITIAL_PRESENCE_BACKOFF;
        } else if !wait_for_presence_retry(
            &mut delay,
            address.id,
            &mut access_rx,
            &mut peer_online_rx,
        )
        .await
        {
            return;
        }
    }
}

async fn accept_peers(
    endpoint: Endpoint,
    store: Arc<Mutex<CheckpointStore>>,
    group_id: Uuid,
    presence: Arc<Presence>,
    sync: Arc<SyncHub>,
    blobs: LocalBlobStore,
    loopback: bool,
) {
    let handshakes = Arc::new(Semaphore::new(8));
    let documents = Arc::new(Semaphore::new(8));
    let live = Arc::new(Semaphore::new(8));
    let blob_permits = Arc::new(Semaphore::new(8));
    let mut connections = JoinSet::new();
    loop {
        tokio::select! {
            incoming = endpoint.accept() => {
                let Some(incoming) = incoming else { break };
                let Ok(handshake) = handshakes.clone().try_acquire_owned() else { continue };
                let storage = store.clone();
                let presence = presence.clone();
                let sync = sync.clone();
                let blobs = blobs.clone();
                let own = endpoint.id();
                let documents = documents.clone();
                let live = live.clone();
                let blob_permits = blob_permits.clone();
                connections.spawn(async move {
                    let connection = timeout(Duration::from_secs(5), incoming).await??;
                    if connection.alpn() == BLOB_ALPN || connection.alpn() == BLOB_ALPN_V2 {
                        drop(handshake);
                        let _permit = blob_permits.try_acquire_owned()?;
                        let authorization = BlobAuthorization::new(
                            storage.clone(),
                            group_id,
                            own,
                            connection.remote_id(),
                        )?
                        .context("unauthorized blob peer")?;
                        let authorization = Arc::new(Mutex::new(authorization));
                        let authorize =
                            Arc::new(move |remote: EndpointId, _op: BlobOp, hash: [u8; 32]| {
                                authorization
                                    .lock()
                                    .map(|mut authorization| authorization.allowed(remote, hash))
                                    .unwrap_or(false)
                            });
                        let notify_store = storage.clone();
                        let notify_sync = sync.clone();
                        let remote_peer = connection.remote_id();
                        let stat_blobs = blobs.clone();
                        let on_blob_stored = Arc::new(move |hash: [u8; 32]| {
                            if let Ok(meta) = std::fs::metadata(stat_blobs.blob_path(&hash)) {
                                notify_sync.note_blob_stored(hash, meta.len(), Some(remote_peer));
                            }
                            notify_sync.note_remote_data(&notify_store, false);
                        });
                        serve_blob_connection(connection, blobs, authorize, on_blob_stored).await;
                        return Ok::<_, anyhow::Error>(());
                    }
                    let join = timeout(Duration::from_secs(5), accept_join(&connection)).await??;
                    drop(handshake);
                    if join.crdt == CrdtType::LoroEphemeralStore {
                        let _permit = live.try_acquire_owned()?;
                        return serve_presence(connection, join, own, &storage, group_id, &presence, loopback).await;
                    }
                    let _permit = documents.try_acquire_owned()?;
                    sync.peer_inbound_connected(connection.remote_id());
                    serve_documents(connection, join, own, &storage, group_id, sync).await
                });
            }
            _ = connections.join_next(), if !connections.is_empty() => {}
        }
    }
}

async fn sync_blobs_with_peer(
    endpoint: Endpoint,
    peer_addr: EndpointAddr,
    store: Arc<Mutex<CheckpointStore>>,
    blobs: LocalBlobStore,
    sync: Option<Arc<SyncHub>>,
    missing: Vec<([u8; 32], u64)>,
    local: Vec<([u8; 32], u64)>,
) {
    let remote = peer_addr.id;
    let Ok(conn) = connect_blob(&endpoint, peer_addr).await else {
        return;
    };
    for (hash, len) in missing {
        if blobs.has_blob(&hash) {
            continue;
        }
        if let Ok(true) = fetch_blob_from_peer(&conn, &blobs, hash, len).await {
            if let Some(sync) = &sync {
                sync.note_blob_stored(hash, len, Some(remote));
                sync.note_remote_data(&store, false);
            }
        }
    }
    for (hash, len) in local {
        let _ = push_blob_to_peer(&conn, &blobs, hash, len).await;
    }
}

async fn serve_presence(
    connection: Connection,
    mut join: crate::session::IncomingRoom,
    own: EndpointId,
    store: &Mutex<CheckpointStore>,
    group_id: Uuid,
    presence: &Presence,
    loopback: bool,
) -> Result<()> {
    let remote = connection.remote_id();
    // Public peers agree on a single requester. Loopback invite fixtures can
    // dial only their recorded contact, so the reachable side takes that role.
    ensure!(loopback || remote < own, "unexpected presence requester");
    loop {
        ensure!(
            join.crdt == CrdtType::LoroEphemeralStore,
            "unexpected room type"
        );
        let room = join.room_id.clone();
        let version = join.version.clone();
        let access_changed = lock(store)?.access_changes();
        let group_matches = join.auth == group_id.as_bytes();
        ensure!(
            room == presence::GROUP_PRESENCE_ROOM && version == presence::PUSH_V2,
            "unsupported presence protocol"
        );
        presence::receive_group(join, remote, presence, access_changed, || {
            group_matches && group_presence_allowed(store, group_id, own, remote)
        })
        .await?;
        join = accept_join(&connection).await?;
    }
}

fn group_presence_allowed(
    store: &Mutex<CheckpointStore>,
    group_id: Uuid,
    own: EndpointId,
    remote: EndpointId,
) -> bool {
    let Ok(storage) = lock(store) else {
        return false;
    };
    let Ok(Some(people)) = GroupMobile::people(&storage) else {
        return false;
    };
    people.group.id == group_id && people.is_active_peer(&own) && people.is_active_peer(&remote)
}

struct BlobScopeSnapshot {
    effective_scope: EffectiveScope,
}

impl BlobScopeSnapshot {
    fn load(
        storage: &impl CheckpointRead,
        group_id: Uuid,
        own: EndpointId,
        remote: EndpointId,
    ) -> Result<Option<Self>> {
        let Some(people) = GroupMobile::people(storage)? else {
            return Ok(None);
        };
        if people.group.id != group_id
            || !people.is_active_peer(&own)
            || !people.is_active_peer(&remote)
        {
            return Ok(None);
        }
        Ok(Some(Self {
            effective_scope: people
                .peer_scope(&own)
                .intersect(people.peer_scope(&remote)),
        }))
    }

    fn allows(&self, storage: &impl CheckpointRead, hash: [u8; 32]) -> Result<bool> {
        if self.effective_scope.is_unrestricted() {
            return Ok(true);
        }
        if !storage.contains(ASSETS_ROOM)? {
            return Ok(false);
        }
        let assets = AssetsCatalog::load(&storage.load(ASSETS_ROOM)?.document)?;
        Ok(assets.entries().any(|entry| {
            entry.blake3_hash == hash && self.effective_scope.matches_asset_path(&entry.path)
        }))
    }
}

struct BlobAuthorization {
    store: Arc<Mutex<CheckpointStore>>,
    reader: CheckpointReader,
    remote: EndpointId,
    membership_version: Option<Vec<u8>>,
    scope: Option<BlobScopeSnapshot>,
    group_id: Uuid,
    own: EndpointId,
}

impl BlobAuthorization {
    fn new(
        store: Arc<Mutex<CheckpointStore>>,
        group_id: Uuid,
        own: EndpointId,
        remote: EndpointId,
    ) -> Result<Option<Self>> {
        let mut reader = lock(&store)?.open_reader()?;
        let (scope, membership_version) = reader.with_read_transaction(|storage| {
            Ok((
                BlobScopeSnapshot::load(storage, group_id, own, remote)?,
                storage.applied_version(PEOPLE_ROOM)?,
            ))
        })?;
        Ok(scope.map(|scope| Self {
            store,
            reader,
            remote,
            membership_version,
            scope: Some(scope),
            group_id,
            own,
        }))
    }

    fn allowed(&mut self, remote: EndpointId, hash: [u8; 32]) -> bool {
        if remote != self.remote || self.store.is_poisoned() {
            return false;
        }
        let group_id = self.group_id;
        let own = self.own;
        let expected_remote = self.remote;
        let membership_version = &mut self.membership_version;
        let scope = &mut self.scope;
        self.reader
            .with_read_transaction(|storage| {
                let current_version = storage.applied_version(PEOPLE_ROOM)?;
                if current_version != *membership_version {
                    *scope = BlobScopeSnapshot::load(storage, group_id, own, expected_remote)?;
                    *membership_version = current_version;
                }
                let Some(scope) = scope.as_ref() else {
                    return Ok(false);
                };
                scope.allows(storage, hash)
            })
            .unwrap_or(false)
    }
}

async fn serve_documents(
    connection: Connection,
    mut join: crate::session::IncomingRoom,
    own: EndpointId,
    store: &Mutex<CheckpointStore>,
    group_id: Uuid,
    sync: Arc<SyncHub>,
) -> Result<()> {
    let remote = connection.remote_id();
    let mut access_rx = lock(store)?.access_changes();
    let _ = access_rx.borrow_and_update();
    let mut cached_scope: Option<Option<ScopeSnapshot>> = None;
    let mut rooms = SharedRooms {
        store,
        group_id,
        joining: None,
        remote_peer: Some(remote),
        sync: Some(sync),
        wave: None,
    };
    loop {
        if join.room_id == DOCUMENT_WAVE_START || join.room_id == DOCUMENT_WAVE_END {
            let starts_wave = join.room_id == DOCUMENT_WAVE_START;
            let (authorized_auth, registered) =
                authorize_document_wave_auth(store, group_id, own, remote, &join.auth)?;
            if registered {
                cached_scope = None;
            }
            acknowledge_document_wave(join, authorized_auth).await?;
            if authorized_auth {
                if starts_wave {
                    rooms.begin_remote_wave();
                } else {
                    rooms.finish_remote_wave();
                }
            }
            join = accept_next_join(&connection).await?;
            continue;
        }
        receive_document(join, &mut rooms, |rooms, room, auth| {
            let (authorized_auth, registered) =
                authorize_document_room_auth(rooms.store, group_id, own, remote, auth)?;
            if registered {
                cached_scope = None;
            }
            if !authorized_auth {
                return Ok(RoomAccess::Denied);
            }
            if access_rx.has_changed().unwrap_or(true) {
                cached_scope = None;
            }
            if cached_scope.is_none() {
                let storage = lock(rooms.store)?;
                let _ = access_rx.borrow_and_update();
                cached_scope = Some(ScopeSnapshot::load(&storage, group_id, own, remote)?);
            }
            Ok(match cached_scope.as_ref().and_then(Option::as_ref) {
                Some(snapshot) => snapshot.room_access(room),
                None => RoomAccess::Denied,
            })
        })
        .await?;
        join = accept_next_join(&connection).await?;
    }
}

fn authorize_document_room_auth(
    store: &Mutex<CheckpointStore>,
    group_id: Uuid,
    own: EndpointId,
    remote: EndpointId,
    auth: &[u8],
) -> Result<(bool, bool)> {
    // Established group peers are still checked against the cached ScopeSnapshot below. Avoid
    // reparsing PEOPLE_ROOM for every room in a document wave; large workspaces contain thousands.
    if auth == group_id.as_bytes() {
        return Ok((true, false));
    }
    let Some(Ok(signed)) = crate::nostr_identity::SignedJoinAuth::decode(auth) else {
        return Ok((false, false));
    };
    authorize_nostr_join_auth(store, group_id, own, remote, &signed)
}

fn authorize_document_wave_auth(
    store: &Mutex<CheckpointStore>,
    group_id: Uuid,
    own: EndpointId,
    remote: EndpointId,
    auth: &[u8],
) -> Result<(bool, bool)> {
    if auth == group_id.as_bytes() {
        let storage = lock(store)?;
        let Some(people) = GroupMobile::people(&storage)? else {
            return Ok((false, false));
        };
        return Ok((
            people.group.id == group_id
                && people.is_active_peer(&own)
                && people.is_active_peer(&remote),
            false,
        ));
    }
    let Some(Ok(signed)) = crate::nostr_identity::SignedJoinAuth::decode(auth) else {
        return Ok((false, false));
    };
    authorize_nostr_join_auth(store, group_id, own, remote, &signed)
}

fn authorize_nostr_join_auth(
    store: &Mutex<CheckpointStore>,
    group_id: Uuid,
    own: EndpointId,
    remote: EndpointId,
    signed: &crate::nostr_identity::SignedJoinAuth,
) -> Result<(bool, bool)> {
    if signed.verify(group_id, remote).is_err() {
        return Ok((false, false));
    }
    let mut storage = lock(store)?;
    let Some(people) = GroupMobile::people(&storage)? else {
        return Ok((false, false));
    };
    if people.group.id != group_id
        || !people.is_active_peer(&own)
        || !people.is_active_npub(&signed.npub)
    {
        return Ok((false, false));
    }
    let registered_endpoint =
        group::register_endpoint_for_npub(&mut storage, remote, &signed.npub).unwrap_or(false);
    let registered_loro =
        group::register_loro_peer_for_npub(&mut storage, signed.loro_peer_id, &signed.npub)
            .unwrap_or(false);
    Ok((true, registered_endpoint || registered_loro))
}

const STORE_NOSTR_NSEC_KEY: &str = "nostr_nsec";

pub(crate) fn save_store_nostr_nsec(store: &mut CheckpointStore, nsec: &str) -> Result<()> {
    let kp = crate::nostr_identity::NostrKeypair::from_nsec(nsec)?;
    store.set_setting(STORE_NOSTR_NSEC_KEY, kp.nsec().as_bytes())
}

pub(crate) fn load_store_nostr_keypair(
    store: &impl crate::checkpoint::CheckpointRead,
) -> Option<crate::nostr_identity::NostrKeypair> {
    let raw = store.setting(STORE_NOSTR_NSEC_KEY).ok().flatten()?;
    let text = std::str::from_utf8(&raw).ok()?;
    crate::nostr_identity::NostrKeypair::from_nsec(text).ok()
}

fn build_join_auth(store: &Mutex<CheckpointStore>, group_id: Uuid, own: EndpointId) -> Vec<u8> {
    if let Ok(storage) = lock(store)
        && let Some(kp) = load_store_nostr_keypair(&storage)
    {
        let now_ms = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);
        let signed = crate::nostr_identity::SignedJoinAuth::sign(
            &kp,
            group_id,
            own,
            storage.author(),
            now_ms,
        );
        if let Ok(encoded) = signed.encode() {
            return encoded;
        }
    }
    group_id.as_bytes().to_vec()
}

fn network(local_fixture: bool) -> PeerNetwork {
    if local_fixture {
        PeerNetwork::Loopback
    } else {
        PeerNetwork::Public
    }
}

async fn dial(endpoint: &Endpoint, address: EndpointAddr) -> Result<Connection> {
    Ok(timeout(Duration::from_secs(8), endpoint.connect(address, ALPN)).await??)
}

fn peer_error(error: anyhow::Error) -> WorkspaceError {
    if is_approval_required(&error) {
        WorkspaceError::ApprovalRequired
    } else {
        WorkspaceError::Unavailable
    }
}

fn lock(store: &Mutex<CheckpointStore>) -> Result<std::sync::MutexGuard<'_, CheckpointStore>> {
    store
        .lock()
        .map_err(|_| anyhow::anyhow!("workspace storage unavailable"))
}

#[derive(Default)]
struct RemoteWaveChanges {
    data_changed: bool,
    coverage_changed: bool,
    plugin_data_changed: bool,
}

struct SharedRooms<'a> {
    store: &'a Mutex<CheckpointStore>,
    group_id: Uuid,
    joining: Option<(&'a GroupInvite, EndpointId)>,
    remote_peer: Option<EndpointId>,
    sync: Option<Arc<SyncHub>>,
    wave: Option<RemoteWaveChanges>,
}

impl SharedRooms<'_> {
    fn begin_remote_wave(&mut self) {
        self.finish_remote_wave();
        self.wave = Some(RemoteWaveChanges::default());
    }

    fn finish_remote_wave(&mut self) {
        let Some(changes) = self.wave.take() else {
            return;
        };
        if let Some(sync) = &self.sync {
            sync.publish_remote_wave(
                self.store,
                changes.data_changed,
                changes.coverage_changed,
                changes.plugin_data_changed,
            );
        }
    }
}

impl Drop for SharedRooms<'_> {
    fn drop(&mut self) {
        self.finish_remote_wave();
    }
}

impl RoomStore for SharedRooms<'_> {
    fn load_room(&mut self, room: &str) -> Result<RoomCheckpoint> {
        lock(self.store)?.load(room)
    }

    fn persist_room(&mut self, room: &str, candidate: &RoomCheckpoint) -> Result<()> {
        let mut store = lock(self.store)?;
        let mut current = store.load(room)?;
        let version = current.document.oplog_vv();
        let coverage = current.confirmed_coverage.clone();
        let before_people = (room == PEOPLE_ROOM && !current.document.oplog_vv().is_empty())
            .then(|| People::load(&current.document))
            .transpose()?;
        let before_catalog = (room == CATALOG_ROOM)
            .then(|| Catalog::load(&current.document))
            .transpose()?;
        let before_assets = (room == ASSETS_ROOM)
            .then(|| AssetsCatalog::load(&current.document))
            .transpose()?;
        let before_settings = (room == SETTINGS_ROOM)
            .then(|| SettingsCatalog::load(&current.document))
            .transpose()?;
        if !version.includes_vv(&candidate.document.oplog_vv()) {
            current
                .document
                .import(&candidate.document.export(ExportMode::updates(&version))?)?;
        }
        let pending = candidate.document.export_pending_updates()?;
        if let Some(pending) = &pending {
            current.document.import(pending)?;
        }
        if let Some(before) = before_catalog {
            before.validate_successor(&Catalog::load(&current.document)?)?;
        }
        if let Some(before) = before_assets {
            before.validate_successor(&AssetsCatalog::load(&current.document)?)?;
        }
        if let Some(before) = before_settings {
            before.validate_successor(&SettingsCatalog::load(&current.document)?)?;
        }
        if room == PEOPLE_ROOM {
            let people = People::load(&current.document)?;
            if let Some(before) = before_people {
                before.validate_successor(&people)?;
            }
            ensure!(
                people.group.id == self.group_id,
                "membership belongs to another group"
            );
            if let Some((invite, contact)) = self.joining {
                let key = invite.secret();
                ensure!(
                    people.is_active_peer(&key.public()) && people.is_active_peer(&contact),
                    "invite key or contact is missing from the people file"
                );
                let key = key.to_bytes();
                let mut settings: Vec<(&str, &[u8])> = vec![(ENDPOINT_KEY, &key)];
                let local = invite
                    .loopback
                    .map(|address| serde_json::to_vec(&(contact, address)))
                    .transpose()?;
                if let Some(local) = &local {
                    settings.push((LOCAL_ROUTE, local));
                }
                return store.save_with_settings(&[(room, &current)], &settings);
            }
        }
        if let Some(confirmed) = &candidate.confirmed_coverage {
            current
                .confirmed_coverage
                .get_or_insert_with(Default::default)
                .merge(confirmed);
        }
        let content_changed = version != current.document.oplog_vv() || pending.is_some();
        let coverage_changed = coverage != current.confirmed_coverage;
        if content_changed || coverage_changed || !store.contains(room)? {
            if let Some(remote) = self.remote_peer {
                store.save_from_peer(room, &current, remote, content_changed)?;
            } else {
                store.save(room, &current)?;
            }
            drop(store);
            if room == PLUGIN_DATA_ROOM {
                // PLUGIN_DATA_ROOM never sets data_changed, coverage_changed, or plugin_data_changed.
            } else if parse_plugin_data_room(room).is_some() {
                if content_changed {
                    if let Some(wave) = &mut self.wave {
                        wave.plugin_data_changed = true;
                    } else if let Some(sync) = &self.sync {
                        sync.note_remote_plugin_data(self.store);
                    }
                }
            } else {
                let data_affects_download_progress = room == CATALOG_ROOM
                    || room == PEOPLE_ROOM
                    || (room.starts_with("note/") && version.is_empty());
                let coverage_affects_download_progress =
                    room.starts_with("note/") && coverage.is_none();
                if let Some(wave) = &mut self.wave {
                    if content_changed {
                        wave.data_changed = true;
                        if data_affects_download_progress && let Some(sync) = &self.sync {
                            sync.refresh_download_progress(self.store);
                        }
                    }
                    if coverage_changed {
                        wave.coverage_changed = true;
                        if coverage_affects_download_progress && let Some(sync) = &self.sync {
                            sync.refresh_download_progress(self.store);
                        }
                    }
                } else if content_changed && let Some(sync) = &self.sync {
                    sync.note_remote_data(self.store, data_affects_download_progress);
                } else if coverage_changed && let Some(sync) = &self.sync {
                    sync.note_coverage_changed(self.store, coverage_affects_download_progress);
                }
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::LocalNotes;

    #[test]
    fn established_group_room_auth_skips_people_reload() -> Result<()> {
        let directory = tempfile::tempdir()?;
        let store = Mutex::new(CheckpointStore::open(
            &directory.path().join("state.sqlite"),
        )?);
        let group_id = Uuid::new_v4();
        let own = SecretKey::generate().public();
        let remote = SecretKey::generate().public();

        assert_eq!(
            authorize_document_wave_auth(&store, group_id, own, remote, group_id.as_bytes())?,
            (false, false),
            "wave controls must reject group auth without an active roster"
        );
        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            let _guard = store.lock().expect("fresh store lock");
            panic!("poison the store lock");
        }));
        assert_eq!(
            authorize_document_room_auth(&store, group_id, own, remote, group_id.as_bytes())?,
            (true, false),
            "established group room auth must defer membership checks to ScopeSnapshot"
        );
        Ok(())
    }

    #[tokio::test]
    async fn unrestricted_scope_snapshot_caches_catalog_and_settings_access() -> Result<()> {
        let directory = tempfile::tempdir()?;
        let founder_path = directory.path().join("founder.sqlite");
        let guest_path = directory.path().join("guest.sqlite");
        let founder = LocalNotes::open(founder_path.to_string_lossy().into_owned())?;
        founder.create_group("Scope cache".into(), "Alex".into(), true)?;
        founder.start_presence().await?;
        let token = founder.issue_invite("Casey".into())?;
        let group_id = GroupInvite::decode(&token)?.group.id;
        let guest = LocalNotes::open(guest_path.to_string_lossy().into_owned())?;
        guest.enroll(token, true).await?;
        founder.synchronize().await?;

        let own: EndpointId = founder.endpoint_id().parse()?;
        let remote: EndpointId = guest.endpoint_id().parse()?;
        founder.pause().await;
        guest.pause().await;

        let mut store = CheckpointStore::open(&founder_path)?;
        let active_note_id = Uuid::new_v4();
        let tombstoned_note_id = Uuid::new_v4();
        let catalog_cp = store.load(CATALOG_ROOM)?;
        {
            let mut catalog = Catalog::load(&catalog_cp.document)?;
            catalog.insert(
                &catalog_cp.document,
                active_note_id,
                &WorkspacePath::parse("active.md")?,
            )?;
            catalog.record_insert(active_note_id, WorkspacePath::parse("active.md")?);
            catalog.insert(
                &catalog_cp.document,
                tombstoned_note_id,
                &WorkspacePath::parse("deleted.md")?,
            )?;
            catalog.record_insert(tombstoned_note_id, WorkspacePath::parse("deleted.md")?);
            catalog.delete(&catalog_cp.document, tombstoned_note_id)?;
        }
        store.save(CATALOG_ROOM, &catalog_cp)?;

        let active_settings_id = Uuid::new_v4();
        let tombstoned_settings_id = Uuid::new_v4();
        let settings_cp = store.load(SETTINGS_ROOM)?;
        {
            let mut settings = SettingsCatalog::load(&settings_cp.document)?;
            let active_sp = crate::workspace_path::SettingsPath::parse(".settings.json")?;
            settings.insert(&settings_cp.document, active_settings_id, &active_sp)?;
            settings.record_insert(active_settings_id, active_sp);
            let dead_sp = crate::workspace_path::SettingsPath::parse("sub/.settings.json")?;
            settings.insert(&settings_cp.document, tombstoned_settings_id, &dead_sp)?;
            settings.record_insert(tombstoned_settings_id, dead_sp);
            settings.tombstone(&settings_cp.document, tombstoned_settings_id)?;
        }
        store.save(SETTINGS_ROOM, &settings_cp)?;

        let snapshot = ScopeSnapshot::load(&store, group_id, own, remote)?
            .context("unrestricted active peer should produce a ScopeSnapshot")?;

        assert!(matches!(
            snapshot.room_access(&format!("note/{active_note_id}")),
            RoomAccess::Allowed(Permission::Write)
        ));
        assert!(matches!(
            snapshot.room_access(&plugin_data_room(active_note_id)),
            RoomAccess::Allowed(Permission::Write)
        ));
        assert!(matches!(
            snapshot.room_access(&format!("note/{tombstoned_note_id}")),
            RoomAccess::NotFound
        ));
        assert!(matches!(
            snapshot.room_access(&format!("settings/{active_settings_id}")),
            RoomAccess::Allowed(Permission::Write)
        ));
        assert!(matches!(
            snapshot.room_access(&format!("settings/{tombstoned_settings_id}")),
            RoomAccess::NotFound
        ));

        let mut access_rx = store.access_changes();
        let _ = access_rx.borrow_and_update();
        let new_settings_id = Uuid::new_v4();
        let settings_cp = store.load(SETTINGS_ROOM)?;
        {
            let settings = SettingsCatalog::load(&settings_cp.document)?;
            settings.insert(
                &settings_cp.document,
                new_settings_id,
                &crate::workspace_path::SettingsPath::parse("new/.settings.json")?,
            )?;
        }
        store.save(SETTINGS_ROOM, &settings_cp)?;
        assert!(
            access_rx.has_changed().unwrap_or(false),
            "saving SETTINGS_ROOM must invalidate cached ScopeSnapshots via access_changes"
        );
        let refreshed = ScopeSnapshot::load(&store, group_id, own, remote)?
            .context("refreshed ScopeSnapshot should load")?;
        assert!(matches!(
            refreshed.room_access(&format!("settings/{new_settings_id}")),
            RoomAccess::Allowed(Permission::Write)
        ));
        Ok(())
    }

    #[tokio::test]
    async fn blob_authorization_refreshes_membership_and_fails_closed() -> Result<()> {
        let directory = tempfile::tempdir()?;
        let founder_path = directory.path().join("founder.sqlite");
        let guest_path = directory.path().join("guest.sqlite");
        let founder = LocalNotes::open(founder_path.to_string_lossy().into_owned())?;
        founder.create_group("Blob authorization".into(), "Alex".into(), true)?;
        founder.start_presence().await?;
        let token = founder.issue_invite("Casey".into())?;
        let group_id = GroupInvite::decode(&token)?.group.id;
        let guest = LocalNotes::open(guest_path.to_string_lossy().into_owned())?;
        guest.enroll(token, true).await?;
        founder.synchronize().await?;

        let own: EndpointId = founder.endpoint_id().parse()?;
        let remote: EndpointId = guest.endpoint_id().parse()?;
        founder.pause().await;
        guest.pause().await;

        let store = Arc::new(Mutex::new(CheckpointStore::open(&founder_path)?));
        let mut authorization = BlobAuthorization::new(store.clone(), group_id, own, remote)?
            .context("active peer should be authorized")?;
        assert!(authorization.allowed(remote, [1; 32]));

        {
            let mut separate = CheckpointStore::open(&founder_path)?;
            group::set_peer_path_scope(&mut separate, remote, PathScope::parse(["/private"])?)?;
        }
        assert!(
            !authorization.allowed(remote, [2; 32]),
            "a separate store handle must invalidate cached membership authorization"
        );
        {
            let mut separate = CheckpointStore::open(&founder_path)?;
            group::set_peer_path_scope(&mut separate, remote, PathScope::unrestricted())?;
        }
        assert!(authorization.allowed(remote, [3; 32]));
        {
            let mut storage = lock(&store)?;
            group::set_peer_path_scope(&mut storage, remote, PathScope::parse(["/private"])?)?;
        }
        assert!(
            !authorization.allowed(remote, [4; 32]),
            "same-store access changes must invalidate cached membership authorization"
        );
        {
            let mut storage = lock(&store)?;
            group::set_peer_path_scope(&mut storage, remote, PathScope::unrestricted())?;
        }
        assert!(authorization.allowed(remote, [5; 32]));
        {
            let mut storage = lock(&store)?;
            let catalog = storage.load(CATALOG_ROOM)?;
            storage.save(CATALOG_ROOM, &catalog)?;
        }
        assert!(authorization.allowed(remote, [6; 32]));

        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            let _guard = store.lock().expect("fresh store lock");
            panic!("poison the store lock");
        }));
        assert!(
            !authorization.allowed(remote, [7; 32]),
            "authorization must fail closed when the store is poisoned"
        );
        Ok(())
    }

    #[tokio::test]
    async fn reopened_peer_downloads_missing_notes_before_rechecking_saved_notes() -> Result<()> {
        let directory = tempfile::tempdir()?;
        let founder_path = directory.path().join("founder.sqlite");
        let guest_path = directory.path().join("guest.sqlite");
        let founder = LocalNotes::open(founder_path.to_str().unwrap().into())?;
        founder.create_group("Download review".into(), "Alex".into(), true)?;
        for path in ["Saved.md", "home.md", "Missing.md"] {
            founder.save_note(path.into(), path.into())?;
        }
        founder.start_presence().await?;
        {
            let guest = LocalNotes::open(guest_path.to_str().unwrap().into())?;
            guest
                .enroll(founder.issue_invite("Casey".into())?, true)
                .await?;
            assert!(guest.note_download()?.is_none());
        }
        // Leave the guest with the checkpoints a partially completed pass
        // would have committed before the app closed.
        let (home, missing, saved) = {
            let source = CheckpointStore::open(&founder_path)?;
            let mut target = CheckpointStore::open(&guest_path)?;
            let catalog = source.load(CATALOG_ROOM)?;
            let rooms = Catalog::load(&catalog.document)?
                .entries()
                .map(|entry| {
                    (
                        entry.path.as_str().to_owned(),
                        format!("note/{}", entry.document),
                    )
                })
                .collect::<BTreeMap<_, _>>();
            let saved = rooms["Saved.md"].clone();
            target.save_all(&[(CATALOG_ROOM, &catalog), (&saved, &source.load(&saved)?)])?;
            let empty = target.load(&rooms["Missing.md"])?;
            target.save(&rooms["Missing.md"], &empty)?;
            (rooms["home.md"].clone(), rooms["Missing.md"].clone(), saved)
        };
        founder.save_note("Saved.md".into(), "Edited while Casey was offline".into())?;

        let reopened = LocalNotes::open(guest_path.to_str().unwrap().into())?;
        let progress = reopened.note_download()?.context("missing catalog")?;
        assert_eq!((progress.received, progress.total), (1, 3));
        assert_eq!(reopened.notes()?[0].path, "Saved.md");
        {
            let target = CheckpointStore::open(&guest_path)?;
            let catalog = Catalog::load(&target.load(CATALOG_ROOM)?.document)?;
            assert_eq!(
                catalog.note_rooms(&target)?,
                [(false, home), (false, missing), (true, saved)]
            );
        }
        reopened.synchronize().await?;
        let progress = reopened.note_download()?.context("missing catalog")?;
        assert_eq!((progress.received, progress.total), (3, 3));
        assert!(reopened.notes()?.iter().any(|note| {
            note.path == "Saved.md" && note.markdown == "Edited while Casey was offline"
        }));
        Ok(())
    }

    #[tokio::test]
    async fn an_ordinary_peer_can_accept_the_invite_with_the_issuer_offline() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let open = |name| LocalNotes::open(temp.path().join(name).to_string_lossy().into_owned());
        let founder = open("founder.sqlite")?;
        founder.create_group("Household".into(), "Alex".into(), true)?;
        founder.synchronize().await?;
        founder.save_note("home.md".into(), "From the first phone".into())?;

        let folder = open("folder.sqlite")?;
        folder.enroll(founder.issue_folder_invite()?, true).await?;
        folder.synchronize().await?;
        assert_eq!(folder.notes()?[0].markdown, "From the first phone");

        let token = founder.issue_invite("Casey".into())?;
        let mut invite = GroupInvite::decode(&token)?;
        folder.synchronize().await?;
        founder.pause().await;
        // Loopback fixture addresses are private to the harness. With Iroh
        // discovery, the same endpoint ID is resolved without a supplied address.
        assert!(
            folder
                .people_file()?
                .unwrap()
                .peers
                .iter()
                .any(|peer| peer.endpoint == invite.secret().public())
        );

        let folder_token = folder.issue_folder_invite()?;
        let folder_invite = GroupInvite::decode(&folder_token)?;
        invite.loopback = folder_invite.loopback;
        invite.contact_for_test(folder.endpoint_id().parse()?);
        let phone = open("phone.sqlite")?;
        phone.enroll(invite.encode()?, true).await?;
        phone.synchronize().await?;
        assert_eq!(phone.notes()?[0].markdown, "From the first phone");
        phone.save_note("home.md".into(), "From the second phone".into())?;
        phone.synchronize().await?;
        assert_eq!(folder.notes()?[0].markdown, "From the second phone");
        assert!(folder.notes()?[0].updated_at_ms > 0);
        assert_eq!(phone.roster()?.unwrap().members.len(), 2);

        let sample_jpeg = vec![0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4, 0xFF, 0xD9];
        let tmp_photo = temp.path().join("demo.jpg");
        std::fs::write(&tmp_photo, &sample_jpeg)?;
        phone
            .import_asset_from_file(tmp_photo.to_string_lossy().into_owned(), "demo.jpg".into())?;
        phone.synchronize().await?;
        let folder_asset_path = folder
            .local_asset_path("demo.jpg".into())?
            .expect("synced blob materialized locally");
        assert_eq!(std::fs::read(&folder_asset_path)?, sample_jpeg);

        let home_id = phone
            .notes()?
            .into_iter()
            .find(|n| n.path == "home.md")
            .map(|n| n.note_id)
            .context("missing home.md")?;
        phone.start_presence().await?;
        phone.set_open_note(
            Some(home_id.clone()),
            "Casey".into(),
            true,
            Some(5),
            Some(12),
        );
        folder.set_open_note(Some(home_id), "Folder".into(), false, Some(0), Some(0));
        wait_for_peer(&folder, |peers| !peers.is_empty()).await?;
        let visible = folder.collaborators();
        assert_eq!(visible.len(), 1);
        assert_eq!(visible[0].name, "Casey");
        assert!(visible[0].editing);
        assert_eq!(visible[0].selection_start, Some(5));
        assert_eq!(visible[0].selection_end, Some(12));

        let outsider = PeerNetwork::Loopback.bind(SecretKey::generate(), 0).await?;
        let connection = dial(&outsider, invite.addresses().next().unwrap()).await?;
        let bad = Mutex::new(CheckpointStore::open(&temp.path().join("outside.sqlite"))?);
        let mut rooms = SharedRooms {
            store: &bad,
            group_id: invite.group.id,
            joining: None,
            remote_peer: None,
            sync: None,
            wave: None,
        };
        let rejected = exchange(
            &connection,
            PEOPLE_ROOM,
            invite.group.id.as_bytes(),
            false,
            &mut rooms,
        )
        .await;
        assert!(rejected.is_err());
        Ok(())
    }

    #[tokio::test]
    async fn display_name_update_replicates_to_other_peers() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let open = |name| LocalNotes::open(temp.path().join(name).to_string_lossy().into_owned());
        let founder = open("founder.sqlite")?;
        founder.create_group("Household".into(), "Alex (iPhone)".into(), true)?;
        founder.synchronize().await?;

        let token = founder.issue_invite("Casey".into())?;
        let guest = open("guest.sqlite")?;
        guest.enroll(token, true).await?;
        guest.synchronize().await?;

        founder.set_display_name("  Alex  ".into())?;
        assert!(founder.set_display_name("   ".into()).is_err());
        let founder_roster = founder.roster()?.unwrap();
        let current_id = founder_roster.current_member_id.unwrap();
        assert_eq!(
            founder_roster
                .members
                .iter()
                .find(|member| member.id == current_id)
                .map(|member| member.name.as_str()),
            Some("Alex")
        );

        guest.synchronize().await?;
        let guest_roster = guest.roster()?.unwrap();
        let mut names: Vec<&str> = guest_roster
            .members
            .iter()
            .map(|member| member.name.as_str())
            .collect();
        names.sort_unstable();
        assert_eq!(names, vec!["Alex", "Casey"]);
        Ok(())
    }

    #[tokio::test]
    async fn avatar_update_and_removal_replicate_to_other_peers() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let open = |name| LocalNotes::open(temp.path().join(name).to_string_lossy().into_owned());
        let founder = open("founder.sqlite")?;
        founder.create_group("Household".into(), "Alex".into(), true)?;
        founder.synchronize().await?;

        let token = founder.issue_invite("Casey".into())?;
        let guest = open("guest.sqlite")?;
        guest.enroll(token, true).await?;
        guest.synchronize().await?;

        let avatar = vec![0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4];
        founder.set_avatar(Some(avatar.clone()))?;
        assert!(founder.set_avatar(Some(Vec::new())).is_err());
        assert!(
            founder
                .set_avatar(Some(vec![0u8; group::MAX_AVATAR_BYTES + 1]))
                .is_err()
        );

        guest.synchronize().await?;
        let guest_roster = guest.roster()?.unwrap();
        let alex_on_guest = guest_roster
            .members
            .iter()
            .find(|member| member.name == "Alex")
            .context("missing founder on guest")?;
        assert_eq!(alex_on_guest.avatar.as_deref(), Some(avatar.as_slice()));
        assert!(!alex_on_guest.endpoints.is_empty());

        founder.set_avatar(None)?;
        guest.synchronize().await?;
        let guest_roster_after = guest.roster()?.unwrap();
        let alex_after = guest_roster_after
            .members
            .iter()
            .find(|member| member.name == "Alex")
            .context("missing founder after clear")?;
        assert_eq!(alex_after.avatar, None);
        Ok(())
    }

    #[tokio::test]
    async fn group_rename_replicates_without_interrupting_sync_or_presence() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let open = |name| LocalNotes::open(temp.path().join(name).to_string_lossy().into_owned());
        let founder = open("founder.sqlite")?;
        founder.create_group("Household".into(), "Alex".into(), true)?;
        let original_id = founder.group_id()?.context("missing group id")?;
        founder.save_note("home.md".into(), "Initial note".into())?;
        founder.synchronize().await?;
        founder.start_presence().await?;

        let token = founder.issue_invite("Casey".into())?;
        let guest = open("guest.sqlite")?;
        guest.enroll(token, true).await?;
        guest.synchronize().await?;
        guest.start_presence().await?;
        assert_eq!(guest.group_id()?.as_deref(), Some(original_id.as_str()));
        assert_eq!(guest.group_name()?.as_deref(), Some("Household"));

        let home_id = founder
            .notes()?
            .into_iter()
            .find(|n| n.path == "home.md")
            .map(|n| n.note_id)
            .context("missing home.md")?;
        founder.set_open_note(
            Some(home_id.clone()),
            "Alex".into(),
            false,
            Some(0),
            Some(0),
        );
        guest.set_open_note(
            Some(home_id.clone()),
            "Casey".into(),
            false,
            Some(0),
            Some(0),
        );
        wait_for_peer(&founder, |peers| {
            peers.len() == 1 && peers[0].name == "Casey"
        })
        .await?;

        founder.rename_group("  Athens Home  ".into())?;
        assert_eq!(founder.group_name()?.as_deref(), Some("Athens Home"));
        assert_eq!(founder.group_id()?.as_deref(), Some(original_id.as_str()));
        assert!(founder.rename_group("   ".into()).is_err());

        guest.synchronize().await?;
        assert_eq!(guest.group_name()?.as_deref(), Some("Athens Home"));
        assert_eq!(guest.group_id()?.as_deref(), Some(original_id.as_str()));

        guest.save_note("home.md".into(), "Edited after rename".into())?;
        guest.synchronize().await?;
        assert_eq!(founder.notes()?[0].markdown, "Edited after rename");

        guest.set_open_note(Some(home_id), "Casey".into(), true, Some(4), Some(9));
        wait_for_peer(&founder, |peers| {
            peers
                .first()
                .is_some_and(|p| p.editing && p.selection_start == Some(4))
        })
        .await?;
        Ok(())
    }
    #[tokio::test]
    async fn presence_pushes_joins_cursors_and_leaves_without_a_sync_round() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let open = |name| LocalNotes::open(temp.path().join(name).to_string_lossy().into_owned());
        let a = open("a.sqlite")?;
        let b = open("b.sqlite")?;
        a.create_group("Presence experiment".into(), "Alex".into(), true)?;
        a.save_note("home.md".into(), "Synthetic shared note".repeat(32))?;
        a.save_note("Other.md".into(), "Another synthetic note".into())?;
        a.start_presence().await?;
        let invite = a.issue_invite("Casey".into())?;
        b.enroll(invite, true).await?;
        b.synchronize().await?;
        b.start_presence().await?;

        let notes_list = a.notes()?;
        let home_id = notes_list
            .iter()
            .find(|n| n.path == "home.md")
            .map(|n| n.note_id.clone())
            .context("missing home.md")?;
        let other_id = notes_list
            .iter()
            .find(|n| n.path == "Other.md")
            .map(|n| n.note_id.clone())
            .context("missing Other.md")?;
        let note = || Some(home_id.clone());
        a.set_open_note(note(), "Alex".into(), false, Some(0), Some(0));
        b.set_open_note(note(), "Casey".into(), false, Some(0), Some(0));
        wait_for_peer(&a, |peers| peers.len() == 1 && peers[0].name == "Casey").await?;
        wait_for_peer(&b, |peers| peers.len() == 1 && peers[0].name == "Alex").await?;

        let started = tokio::time::Instant::now();
        for cursor in 1..=200 {
            b.set_open_note(note(), "Casey".into(), true, Some(cursor), Some(cursor));
        }
        wait_for_peer(&a, |peers| {
            peers
                .first()
                .is_some_and(|p| p.editing && p.selection_start == Some(200))
        })
        .await?;
        eprintln!(
            "loopback burst to last cursor: {:.3} ms",
            started.elapsed().as_secs_f64() * 1000.0
        );

        a.set_open_note(Some(other_id), "Alex".into(), false, None, None);
        assert!(a.collaborators().is_empty());
        wait_for_peer(&b, |peers| peers.is_empty()).await?;
        a.set_open_note(note(), "Alex".into(), false, Some(5), Some(5));
        wait_for_peer(&b, |peers| {
            peers.first().is_some_and(|p| p.selection_start == Some(5))
        })
        .await?;
        assert_eq!(a.collaborators()[0].selection_start, Some(200));

        b.set_open_note(None, "Casey".into(), false, None, None);
        wait_for_peer(&a, |peers| peers.is_empty()).await?;
        b.set_open_note(note(), "Casey".into(), false, None, None);
        wait_for_peer(&a, |peers| !peers.is_empty()).await?;
        b.pause().await;
        wait_for_peer(&a, |peers| peers.is_empty()).await?;
        b.start_presence().await?;
        b.set_open_note(note(), "Casey".into(), false, None, None);
        wait_for_peer(&a, |peers| !peers.is_empty()).await?;

        let mut people = a.people_file()?.context("missing roster")?;
        let revoked: EndpointId = b.endpoint_id().parse()?;
        people.peers.retain(|p| p.endpoint != revoked);
        a.replace_people_file(people)?;
        timeout(
            Duration::from_millis(500),
            wait_for_peer(&a, |peers| peers.is_empty()),
        )
        .await??;
        Ok(())
    }

    struct TestRevisionObserver {
        tx: watch::Sender<u64>,
    }

    impl crate::subscription::RevisionObserver for TestRevisionObserver {
        fn on_revision(&self, revision: u64) {
            self.tx.send_replace(revision);
        }

        fn on_closed(&self, _reason: crate::subscription::StreamCloseReason) {}
    }

    async fn wait_for_peer(
        notes: &LocalNotes,
        predicate: impl Fn(&[crate::presence::PeerPresence]) -> bool,
    ) -> Result<()> {
        timeout(Duration::from_secs(3), async {
            let (tx, mut rx) = watch::channel(0u64);
            let _sub = notes
                .subscribe_presence_changes(Arc::new(TestRevisionObserver { tx }))
                .await;
            while !predicate(&notes.collaborators()) {
                let _ = rx.changed().await;
            }
        })
        .await
        .context("timed out waiting for presence")
    }

    async fn wait_for_group_presence(
        notes: &LocalNotes,
        predicate: impl Fn(&[crate::ffi::PeerNotePresence]) -> bool,
    ) -> Result<()> {
        timeout(Duration::from_secs(3), async {
            let (tx, mut rx) = watch::channel(0u64);
            let _sub = notes
                .subscribe_group_presence_changes(Arc::new(TestRevisionObserver { tx }))
                .await;
            while !predicate(&notes.group_presence().unwrap_or_default()) {
                let _ = rx.changed().await;
            }
        })
        .await
        .context("timed out waiting for group presence")
    }

    #[tokio::test]
    async fn group_presence_multiplexes_delegated_external_actors_and_expires_into_recent()
    -> Result<()> {
        use crate::presence::{PresenceActivity, Presentity};

        let temp = tempfile::tempdir()?;
        let a = LocalNotes::open(temp.path().join("a.sqlite").to_string_lossy().into_owned())?;
        let b = LocalNotes::open(temp.path().join("b.sqlite").to_string_lossy().into_owned())?;
        a.create_group("Presence".into(), "Alex".into(), true)?;
        a.save_note("Alpha.md".into(), "# Alpha\n".into())?;
        a.save_note("Beta.md".into(), "# Beta\n".into())?;
        a.start_presence().await?;
        let invite = a.issue_invite("Daemon".into())?;
        b.enroll(invite, true).await?;
        b.synchronize().await?;
        b.start_presence().await?;

        // Peer B publishes two external actors across two notes while Peer A has NO note open.
        b.publish_external_presence(
            "Alpha.md".into(),
            "mosaico".into(),
            "gale-agy".into(),
            "gale-agy".into(),
            PresenceActivity::Working {
                status: Some("Editing".into()),
            },
            1,
        )?;
        b.publish_external_presence(
            "Beta.md".into(),
            "mosaico".into(),
            "trail-agy".into(),
            "trail-agy".into(),
            PresenceActivity::Working { status: None },
            10,
        )?;

        // Peer A sees BOTH notes in group_presence() without opening either note.
        wait_for_group_presence(&a, |entries| {
            entries
                .iter()
                .any(|e| e.path == "Alpha.md" && e.active.len() == 1)
                && entries
                    .iter()
                    .any(|e| e.path == "Beta.md" && e.active.len() == 1)
        })
        .await?;

        // Opening Alpha.md on Peer A surfaces @gale-agy in collaborators().
        let alpha_id = a
            .notes()?
            .into_iter()
            .find(|n| n.path == "Alpha.md")
            .map(|n| n.note_id)
            .context("missing Alpha.md")?;
        a.set_open_note(Some(alpha_id), "Alex".into(), false, None, None);
        wait_for_peer(&a, |peers| {
            peers.iter().any(|p| {
                p.presentity
                    == Presentity::External {
                        system: "mosaico".into(),
                        id: "gale-agy".into(),
                        name: "gale-agy".into(),
                    }
            })
        })
        .await?;

        // Alpha.md's 1s lease expires natively in notes-peer and transitions into recent history.
        wait_for_group_presence(&a, |entries| {
            entries.iter().any(|e| {
                e.path == "Alpha.md"
                    && e.active.is_empty()
                    && e.last_name == "gale-agy"
                    && e.last_seen_ms > 0
            })
        })
        .await?;
        Ok(())
    }

    #[tokio::test]
    #[ignore = "requires the public Iroh relay"]
    async fn presence_pushes_over_public_relay_with_direct_udp_disabled() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let a_path = temp.path().join("a.sqlite");
        let a_notes = LocalNotes::open(a_path.to_string_lossy().into_owned())?;
        a_notes.create_group("Presence experiment".into(), "Alex".into(), false)?;
        a_notes.save_note("home.md".into(), "Synthetic shared note".into())?;
        let invite = GroupInvite::decode(&a_notes.issue_invite("Casey".into())?)?;
        let a_store = CheckpointStore::open(&a_path)?;
        let mut b_store = CheckpointStore::open(&temp.path().join("b.sqlite"))?;
        for room in [PEOPLE_ROOM, CATALOG_ROOM] {
            b_store.save(room, &a_store.load(room)?)?;
        }
        let room = format!(
            "note/{}",
            Catalog::load(&a_store.load(CATALOG_ROOM)?.document)?
                .entries()
                .next()
                .context("missing synthetic note")?
                .document
        );
        let a_secret = SecretKey::from_bytes(
            &a_store
                .setting(ENDPOINT_KEY)?
                .context("missing fixture identity")?
                .try_into()
                .expect("invalid test key"),
        );
        let bind = |key| async {
            crate::transport::public_endpoint_builder()
                .clear_ip_transports()
                .secret_key(key)
                .alpns(vec![ALPN.to_vec()])
                .bind()
                .await
        };
        let a = bind(a_secret).await?;
        let b = bind(invite.secret()).await?;
        let (a, a_store, b, b_store) = if a.id() < b.id() {
            (a, a_store, b, b_store)
        } else {
            (b, b_store, a, a_store)
        };
        timeout(Duration::from_secs(20), async {
            tokio::join!(a.online(), b.online());
        })
        .await?;

        let sender = Arc::new(Presence::default());
        let receiver = Arc::new(Presence::default());
        let b_blobs = b_store.blob_store().clone();
        let listener = tokio::spawn(accept_peers(
            b.clone(),
            Arc::new(Mutex::new(b_store)),
            invite.group.id,
            receiver.clone(),
            Arc::new(SyncHub::default()),
            b_blobs,
            false,
        ));
        let b_id = b.id();
        let connection = dial(&a, b.addr()).await?;
        assert!(
            connection
                .paths()
                .iter()
                .any(|path| path.is_selected() && path.is_relay())
        );
        receiver.edit(Some(room.clone()), "Viewer", false, None, None);
        sender.edit(Some(room.clone()), "Editor", true, Some(0), Some(0));
        let a_store = Mutex::new(a_store);
        let send = async {
            let access_changed = lock(&a_store)?.access_changes();
            presence::request_group(
                &connection,
                invite.group.id.as_bytes(),
                &sender,
                access_changed,
                || group_presence_allowed(&a_store, invite.group.id, a.id(), b_id),
            )
            .await
        };
        let measure = async {
            let mut visible_rx = receiver.subscribe_visible();
            async fn observed(
                peer: &Presence,
                visible_rx: &mut watch::Receiver<(u64, Vec<crate::presence::PeerPresence>)>,
                cursor: Option<u32>,
            ) -> Result<()> {
                timeout(Duration::from_secs(5), async {
                    while peer
                        .visible()
                        .first()
                        .is_none_or(|p| p.selection_start != cursor)
                    {
                        let _ = visible_rx.changed().await;
                    }
                })
                .await?;
                Ok(())
            }
            observed(&receiver, &mut visible_rx, Some(0)).await?;
            let mut samples = Vec::new();
            for cursor in 1..=120 {
                let started = tokio::time::Instant::now();
                sender.edit(
                    Some(room.clone()),
                    "Editor",
                    true,
                    Some(cursor),
                    Some(cursor),
                );
                observed(&receiver, &mut visible_rx, Some(cursor)).await?;
                samples.push(started.elapsed().as_secs_f64() * 1000.0);
                sleep(Duration::from_millis(20)).await;
            }
            samples.sort_by(f64::total_cmp);
            eprintln!(
                "relay cursor engine receipt, n=120: p50={:.2}ms p95={:.2}ms max={:.2}ms",
                samples[59], samples[113], samples[119]
            );
            sender.edit(None, "", false, None, None);
            Ok::<_, anyhow::Error>(())
        };
        tokio::try_join!(send, measure)?;
        timeout(Duration::from_secs(2), async {
            let mut visible_rx = receiver.subscribe_visible();
            while !receiver.visible().is_empty() {
                let _ = visible_rx.changed().await;
            }
        })
        .await?;
        listener.abort();
        tokio::join!(a.close(), b.close());
        Ok(())
    }

    #[tokio::test]
    #[ignore = "requires Iroh public discovery and relays"]
    async fn an_ordinary_peer_remains_available_over_public_iroh() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let open = |name| LocalNotes::open(temp.path().join(name).to_string_lossy().into_owned());

        let founder = open("founder.sqlite")?;
        founder.create_group("Household".into(), "Alex".into(), false)?;
        founder.synchronize().await?;
        founder.save_note(
            "home.md".into(),
            "Available with the first phone offline".into(),
        )?;

        let folder = open("folder.sqlite")?;
        let folder_token = founder.issue_folder_invite()?;
        enroll_over_public_network(&folder, &folder_token).await?;
        folder.synchronize().await?;

        let phone_token = founder.issue_invite("Casey".into())?;
        folder.synchronize().await?;
        founder.pause().await;
        let phone = open("phone.sqlite")?;
        enroll_over_public_network(&phone, &phone_token).await?;
        phone.synchronize().await?;
        assert_eq!(
            phone.notes()?[0].markdown,
            "Available with the first phone offline"
        );

        phone.save_note("home.md".into(), "Accepted by an ordinary peer".into())?;
        phone.synchronize().await?;
        assert_eq!(folder.notes()?[0].markdown, "Accepted by an ordinary peer");
        Ok(())
    }

    async fn wait_until_sync(
        peer: &LocalNotes,
        predicate: impl Fn(&PeerSyncSnapshot) -> bool,
    ) -> Result<PeerSyncSnapshot> {
        timeout(Duration::from_secs(10), async {
            let (tx, mut rx) = watch::channel(0u64);
            let _sub = peer
                .subscribe_sync_changes(Arc::new(TestRevisionObserver { tx }))
                .await;
            let mut snapshot = peer.sync_snapshot();
            while !predicate(&snapshot) {
                let _ = rx.changed().await;
                let rev = *rx.borrow_and_update();
                snapshot = peer.sync_snapshot();
                assert!(snapshot.revision >= rev);
            }
            Ok(snapshot)
        })
        .await?
    }

    #[tokio::test]
    async fn persistent_sync_pushes_edits_without_polling_and_stays_idle() -> Result<()> {
        let directory = tempfile::tempdir()?;
        let founder = LocalNotes::open(
            directory
                .path()
                .join("founder.sqlite")
                .to_str()
                .unwrap()
                .into(),
        )?;
        let guest = LocalNotes::open(
            directory
                .path()
                .join("guest.sqlite")
                .to_str()
                .unwrap()
                .into(),
        )?;
        founder.create_group("Persistent sync".into(), "Alex".into(), true)?;
        founder.save_note("home.md".into(), "Initial home".into())?;
        founder.start_sync().await?;
        guest
            .enroll(founder.issue_invite("Casey".into())?, true)
            .await?;
        guest.start_sync().await?;

        // Guest catches up automatically on connect without calling synchronize().
        let guest_synced = wait_until_sync(&guest, |s| {
            s.phase == PeerSyncPhase::Synced
                && s.connected_peers == 1
                && !s.is_downloading_missing
                && s.download
                    == Some(PeerNoteDownload {
                        received: 1,
                        total: 1,
                    })
        })
        .await?;
        assert_eq!(guest.notes()?[0].markdown, "Initial home");

        // Idle period: no spurious sync revisions or reloads when nothing changes.
        tokio::time::sleep(Duration::from_millis(400)).await;
        let after_idle = guest.sync_snapshot();
        assert_eq!(after_idle.revision, guest_synced.revision);
        assert_eq!(after_idle.data_revision, guest_synced.data_revision);

        // Guest edits a note -> pushed immediately over the warm connection without polling.
        guest.save_note(
            "home.md".into(),
            "Edited by Casey over persistent link".into(),
        )?;
        wait_until_sync(&founder, |_| {
            founder.notes().ok().is_some_and(|notes| {
                notes.iter().any(|n| {
                    n.path == "home.md" && n.markdown == "Edited by Casey over persistent link"
                })
            })
        })
        .await?;

        // Creating one note changes both the catalog and its note room. The receiver must publish
        // that remote document wave once so UI clients perform one full-workspace reload.
        let founder_before_create = founder.sync_snapshot();
        guest.save_note("NewNote.md".into(), "Brand new note".into())?;
        let founder_after = wait_until_sync(&founder, |s| {
            s.data_revision > founder_before_create.data_revision
                && founder
                    .notes()
                    .ok()
                    .is_some_and(|notes| notes.iter().any(|n| n.path == "NewNote.md"))
        })
        .await?;
        tokio::time::sleep(Duration::from_millis(400)).await;
        let founder_stable = founder.sync_snapshot();
        assert_eq!(
            founder_stable.data_revision,
            founder_before_create.data_revision + 1,
            "one remote catalog-plus-note wave must publish one data revision"
        );
        assert!(!founder_after.is_downloading_missing);
        let founder_notes: BTreeMap<_, _> = founder
            .notes()?
            .into_iter()
            .map(|n| (n.path, n.markdown))
            .collect();
        assert_eq!(
            founder_notes.get("home.md").map(String::as_str),
            Some("Edited by Casey over persistent link")
        );
        assert_eq!(
            founder_notes.get("NewNote.md").map(String::as_str),
            Some("Brand new note")
        );

        // Routine edits on already-downloaded workspace never flag is_downloading_missing.
        assert!(!guest.sync_snapshot().is_downloading_missing);

        guest.pause().await;
        founder.pause().await;
        Ok(())
    }

    #[tokio::test]
    async fn zero_op_catalog_note_converges_download_and_initial_sync_complete() -> Result<()> {
        let directory = tempfile::tempdir()?;
        let founder_path = directory.path().join("founder.sqlite");
        let guest_path = directory.path().join("guest.sqlite");
        let founder = LocalNotes::open(founder_path.to_str().unwrap().into())?;
        let guest = LocalNotes::open(guest_path.to_str().unwrap().into())?;
        founder.create_group("Zero-op note sync".into(), "Alex".into(), true)?;
        founder.save_note("home.md".into(), "Initial home".into())?;

        // Insert a genuine 0-op note into CATALOG_ROOM (no Loro ops in its note/<id> room).
        {
            let mut store = CheckpointStore::open(&founder_path)?;
            let catalog_cp = store.load(CATALOG_ROOM)?;
            let catalog = Catalog::load(&catalog_cp.document)?;
            catalog.insert(
                &catalog_cp.document,
                Uuid::new_v4(),
                &WorkspacePath::parse("ZeroOp.md")?,
            )?;
            store.save(CATALOG_ROOM, &catalog_cp)?;
        }

        founder.start_sync().await?;
        guest
            .enroll(founder.issue_invite("Casey".into())?, true)
            .await?;
        guest.start_sync().await?;

        let guest_synced = wait_until_sync(&guest, |s| {
            s.phase == PeerSyncPhase::Synced
                && s.connected_peers == 1
                && s.is_initial_sync_complete
                && !s.is_downloading_missing
                && s.download
                    == Some(PeerNoteDownload {
                        received: 2,
                        total: 2,
                    })
        })
        .await?;
        assert!(guest_synced.is_initial_sync_complete);
        assert!(!guest_synced.is_downloading_missing);

        // Pausing founder must not resurrect a stuck "1 of 2" waiting state on guest.
        founder.pause().await;
        let guest_after_pause = guest.sync_snapshot();
        assert_eq!(
            guest_after_pause.download,
            Some(PeerNoteDownload {
                received: 2,
                total: 2,
            })
        );
        assert!(guest_after_pause.is_initial_sync_complete);

        guest.pause().await;
        Ok(())
    }

    #[tokio::test]
    async fn idle_peer_with_unreceived_catalog_note_still_flags_is_downloading_missing()
    -> Result<()> {
        let directory = tempfile::tempdir()?;
        let store_path = directory.path().join("peer.sqlite");
        let store = Mutex::new(CheckpointStore::open(&store_path)?);
        let peer_id = iroh::SecretKey::from_bytes(&[7u8; 32]).public();
        {
            let mut guard = store.lock().unwrap();
            let catalog_cp = guard.load(CATALOG_ROOM)?;
            let catalog = Catalog::load(&catalog_cp.document)?;
            catalog.insert(
                &catalog_cp.document,
                Uuid::new_v4(),
                &WorkspacePath::parse("Pending.md")?,
            )?;
            guard.save(CATALOG_ROOM, &catalog_cp)?;
        }
        let hub = SyncHub::default();
        hub.note_remote_data(&store, true);
        hub.set_peer_state(peer_id, PeerLinkState::Idle, &store);
        let snap = hub.snapshot();
        assert_eq!(
            snap.download,
            Some(PeerNoteDownload {
                received: 0,
                total: 1,
            })
        );
        assert!(
            snap.is_downloading_missing,
            "connected Idle peer with genuinely unreceived note must flag is_downloading_missing"
        );
        Ok(())
    }

    #[tokio::test]
    async fn persistent_sync_catches_up_after_pause_and_resume() -> Result<()> {
        let directory = tempfile::tempdir()?;
        let founder = LocalNotes::open(
            directory
                .path()
                .join("founder.sqlite")
                .to_str()
                .unwrap()
                .into(),
        )?;
        let guest = LocalNotes::open(
            directory
                .path()
                .join("guest.sqlite")
                .to_str()
                .unwrap()
                .into(),
        )?;
        founder.create_group("Reconnect sync".into(), "Alex".into(), true)?;
        founder.save_note("home.md".into(), "Before pause".into())?;
        founder.start_sync().await?;
        guest
            .enroll(founder.issue_invite("Casey".into())?, true)
            .await?;
        guest.start_sync().await?;

        wait_until_sync(&guest, |s| {
            s.phase == PeerSyncPhase::Synced && s.connected_peers == 1
        })
        .await?;

        // Pause guest, make an edit while guest is offline, then resume guest.
        guest.pause().await;
        founder.save_note("home.md".into(), "Updated while Casey paused".into())?;

        guest.start_sync().await?;
        wait_until_sync(&guest, |s| {
            s.phase == PeerSyncPhase::Synced
                && guest.notes().ok().is_some_and(|notes| {
                    notes
                        .iter()
                        .any(|n| n.markdown == "Updated while Casey paused")
                })
        })
        .await?;

        guest.pause().await;
        founder.pause().await;
        Ok(())
    }

    #[test]
    fn sync_hub_blob_log_excludes_source_and_notifies_other_peers() {
        let hub = SyncHub::default();
        let peer_a = iroh::SecretKey::from_bytes(&[1u8; 32]).public();
        let peer_b = iroh::SecretKey::from_bytes(&[2u8; 32]).public();
        let hash1 = [0x11; 32];
        let hash2 = [0x22; 32];

        let start = hub.current_blob_seq();
        hub.note_blob_stored(hash1, 1024, Some(peer_a));
        hub.note_blob_stored(hash2, 2048, Some(peer_b));
        hub.note_blob_stored(hash1, 1024, Some(peer_a));

        let (seq_a, for_a) = hub.blobs_since(start, Some(peer_a));
        assert_eq!(seq_a, start + 3);
        assert_eq!(for_a, Some(vec![(hash2, 2048)]));

        let (seq_b, for_b) = hub.blobs_since(start, Some(peer_b));
        assert_eq!(seq_b, start + 3);
        assert_eq!(for_b, Some(vec![(hash1, 1024)]));

        let (seq_after, empty) = hub.blobs_since(seq_a, Some(peer_a));
        assert_eq!(seq_after, seq_a);
        assert_eq!(empty, Some(Vec::new()));
    }

    #[tokio::test]
    async fn live_attachment_and_fresh_client_receive_inline_image_bytes() -> Result<()> {
        let directory = tempfile::tempdir()?;
        let founder = LocalNotes::open(
            directory
                .path()
                .join("founder.sqlite")
                .to_str()
                .unwrap()
                .into(),
        )?;
        let sender = LocalNotes::open(
            directory
                .path()
                .join("sender.sqlite")
                .to_str()
                .unwrap()
                .into(),
        )?;
        founder.create_group("Inline image sync".into(), "Alex".into(), true)?;
        founder.start_sync().await?;
        sender
            .enroll(founder.issue_invite("Casey".into())?, true)
            .await?;
        sender.start_sync().await?;

        wait_until_sync(&sender, |s| {
            s.phase == PeerSyncPhase::Synced && s.connected_peers == 1
        })
        .await?;

        // Author a synthetic PNG attachment on the live peer and reference it via a relative embed.
        let synthetic_png = directory.path().join("synthetic.png");
        let png_bytes: &[u8] = &[
            0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, b'I', b'H',
            b'D', b'R', 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00,
            0x00, 0x90, 0x77, 0x53, 0xde, 0x00, 0x00, 0x00, 0x0c, b'I', b'D', b'A', b'T', 0x08,
            0xd7, 0x63, 0xf8, 0xcf, 0xc0, 0x00, 0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xdd, 0x8d,
            0xb0, 0x00, 0x00, 0x00, 0x00, b'I', b'E', b'N', b'D', 0xae, 0x42, 0x60, 0x82,
        ];
        std::fs::write(&synthetic_png, png_bytes)?;

        let asset_path = "components/palette/synthetic-shot.png";
        let imported = sender
            .import_asset_from_file(synthetic_png.to_str().unwrap().into(), asset_path.into())?;
        assert_eq!(imported.byte_len, png_bytes.len() as u64);
        sender.save_note(
            "components/palette.md".into(),
            "# Palette\n\n![Synthetic preview](palette/synthetic-shot.png)\n\n*Caption.*\n".into(),
        )?;

        // Wait until the live receiving peer has both the asset metadata and materialized bytes.
        timeout(Duration::from_secs(15), async {
            loop {
                if let Ok(Some(local_path)) = founder.local_asset_path(asset_path.into()) {
                    let received_bytes = std::fs::read(&local_path)?;
                    assert_eq!(received_bytes, png_bytes);
                    break Ok::<(), anyhow::Error>(());
                }
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
        })
        .await??;

        let assets = founder.list_assets()?;
        assert!(
            assets
                .iter()
                .any(|a| a.path == asset_path && a.local_path.is_some()),
            "receiving peer list_assets must report materialized local_path for synced attachment"
        );

        // Also verify a brand-new fresh peer enrolling after the attachment was published
        // receives both ASSETS_ROOM metadata and the blob bytes.
        let fresh = LocalNotes::open(
            directory
                .path()
                .join("fresh.sqlite")
                .to_str()
                .unwrap()
                .into(),
        )?;
        fresh
            .enroll(founder.issue_invite("Jordan".into())?, true)
            .await?;
        fresh.synchronize().await?;
        let fresh_local = fresh
            .local_asset_path(asset_path.into())?
            .expect("fresh peer must materialize synced PNG immediately after synchronize");
        assert_eq!(std::fs::read(&fresh_local)?, png_bytes);

        sender.pause().await;
        founder.pause().await;
        Ok(())
    }

    #[tokio::test]
    async fn remote_plugin_data_sync_bumps_only_plugin_data_revision_in_wave_and_non_wave()
    -> Result<()> {
        let directory = tempfile::tempdir()?;
        let founder = LocalNotes::open(
            directory
                .path()
                .join("founder.sqlite")
                .to_str()
                .unwrap()
                .into(),
        )?;
        let guest = LocalNotes::open(
            directory
                .path()
                .join("guest.sqlite")
                .to_str()
                .unwrap()
                .into(),
        )?;
        founder.create_group("Plugin revision isolation".into(), "Alex".into(), true)?;
        founder.save_note("Notes/Alpha.md".into(), "# Alpha\nHello world".into())?;
        founder.start_sync().await?;
        guest
            .enroll(founder.issue_invite("Casey".into())?, true)
            .await?;
        guest.start_sync().await?;

        wait_until_sync(&guest, |s| {
            s.phase == PeerSyncPhase::Synced
                && s.connected_peers == 1
                && !s.is_downloading_missing
                && s.download
                    == Some(PeerNoteDownload {
                        received: 1,
                        total: 1,
                    })
        })
        .await?;
        // Settle any initial coverage ACKs before measuring plugin-only remote sync.
        tokio::time::sleep(Duration::from_millis(300)).await;
        let _ = guest.drain_plugin_data_changes()?;
        let _ = founder.drain_plugin_data_changes()?;
        let founder_before = founder.sync_snapshot();

        // 1. Live 2-peer remote wave sync for a plugin/<uuid> write (guest -> founder).
        let action = guest.invoke_plugin_note_action(
            "/Notes/Alpha".into(),
            "mosaico".into(),
            "set_property".into(),
            r#"{"key":"mosaico","value":true}"#.into(),
            "Casey".into(),
            "human".into(),
            None,
        )?;
        assert!(action.did_mutate);
        // Own-origin write is skipped on guest's drain.
        let guest_delta = guest.drain_plugin_data_changes()?;
        assert!(!guest_delta.full_refresh);
        assert!(guest_delta.changed_notes.is_empty());
        assert!(guest_delta.updated_properties.is_empty());

        let founder_after = wait_until_sync(&founder, |s| {
            s.plugin_data_revision > founder_before.plugin_data_revision
        })
        .await?;
        tokio::time::sleep(Duration::from_millis(300)).await;
        let founder_stable = founder.sync_snapshot();

        assert_eq!(
            founder_stable.plugin_data_revision,
            founder_before.plugin_data_revision + 1,
            "one remote plugin write wave must bump plugin_data_revision once"
        );
        assert_eq!(
            founder_stable.data_revision, founder_before.data_revision,
            "remote plugin/<uuid> sync must not bump data_revision"
        );
        assert_eq!(
            founder_stable.coverage_revision, founder_before.coverage_revision,
            "remote plugin/<uuid> sync must not bump coverage_revision"
        );
        assert_eq!(
            founder_after.plugin_data_revision,
            founder_stable.plugin_data_revision
        );

        let founder_delta = founder.drain_plugin_data_changes()?;
        assert!(!founder_delta.full_refresh);
        assert_eq!(founder_delta.changed_notes.len(), 1);
        assert_eq!(founder_delta.changed_notes[0].logical_path, "/Notes/Alpha");
        assert_eq!(
            founder_delta.changed_notes[0].storage_path,
            "Notes/Alpha.md"
        );
        assert!(
            founder_delta
                .updated_properties
                .iter()
                .any(|p| p.plugin_id == "mosaico" && p.key == "mosaico" && p.value == "true"),
            "founder drain must include updated plugin property, got: {:?}",
            founder_delta.updated_properties
        );
        let second_drain = founder.drain_plugin_data_changes()?;
        assert!(!second_drain.full_refresh);
        assert!(second_drain.changed_notes.is_empty());
        assert!(second_drain.updated_properties.is_empty());

        // Pause/resume (SyncHub::reset) preserves plugin_data_revision monotonicity.
        let rev_before_pause = founder.sync_snapshot().plugin_data_revision;
        founder.pause().await;
        assert_eq!(
            founder.sync_snapshot().plugin_data_revision,
            rev_before_pause
        );
        guest.pause().await;
        Ok(())
    }

    #[test]
    fn shared_rooms_persist_room_isolates_plugin_data_and_ignores_catalog_and_coverage_acks()
    -> Result<()> {
        let dir = tempfile::tempdir()?;
        let store = Mutex::new(CheckpointStore::open(&dir.path().join("state.sqlite"))?);
        let sync = Arc::new(SyncHub::default());
        let remote_peer = SecretKey::from_bytes(&[7u8; 32]).public();
        let group_id = Uuid::new_v4();
        let note_id = Uuid::new_v4();
        let plugin_room = plugin_data_room(note_id);

        // Seed SyncHub with initial snapshot so we track exact revision deltas.
        let plugin_changes = store.lock().unwrap().plugin_change_log();

        // Helper to build a candidate checkpoint with content or coverage-only updates.
        let make_plugin_cp = |peer_id: u64, key: &str, val: &str| -> Result<RoomCheckpoint> {
            let doc = loro::LoroDoc::new();
            doc.set_peer_id(peer_id)?;
            doc.get_map("plugin:pad").insert(key, val)?;
            doc.commit();
            Ok(RoomCheckpoint {
                document: doc,
                confirmed_coverage: None,
            })
        };

        // 1. Non-wave persist_room on PLUGIN_DATA_ROOM: bumps NOTHING, enqueues NOTHING.
        {
            let before = sync.snapshot();
            let seq_before = plugin_changes.current_seq();
            let doc = loro::LoroDoc::new();
            doc.set_peer_id(101)?;
            PluginDataCatalog::mark_active(&doc, note_id)?;
            let candidate = RoomCheckpoint {
                document: doc,
                confirmed_coverage: None,
            };
            let mut rooms = SharedRooms {
                store: &store,
                group_id,
                joining: None,
                remote_peer: Some(remote_peer),
                sync: Some(sync.clone()),
                wave: None,
            };
            rooms.persist_room(PLUGIN_DATA_ROOM, &candidate)?;
            let after = sync.snapshot();
            assert_eq!(after.plugin_data_revision, before.plugin_data_revision);
            assert_eq!(after.data_revision, before.data_revision);
            assert_eq!(after.coverage_revision, before.coverage_revision);
            assert_eq!(plugin_changes.current_seq(), seq_before);
        }

        // 2. Wave persist_room on PLUGIN_DATA_ROOM: bumps NOTHING, enqueues NOTHING.
        {
            let before = sync.snapshot();
            let seq_before = plugin_changes.current_seq();
            let doc = loro::LoroDoc::new();
            doc.set_peer_id(102)?;
            PluginDataCatalog::mark_active(&doc, Uuid::new_v4())?;
            let candidate = RoomCheckpoint {
                document: doc,
                confirmed_coverage: None,
            };
            let mut rooms = SharedRooms {
                store: &store,
                group_id,
                joining: None,
                remote_peer: Some(remote_peer),
                sync: Some(sync.clone()),
                wave: None,
            };
            rooms.begin_remote_wave();
            rooms.persist_room(PLUGIN_DATA_ROOM, &candidate)?;
            rooms.finish_remote_wave();
            let after = sync.snapshot();
            assert_eq!(after.plugin_data_revision, before.plugin_data_revision);
            assert_eq!(after.data_revision, before.data_revision);
            assert_eq!(after.coverage_revision, before.coverage_revision);
            assert_eq!(plugin_changes.current_seq(), seq_before);
        }

        // 3. Non-wave persist_room on plugin/<uuid> with content change: bumps ONLY plugin_data_revision.
        {
            let before = sync.snapshot();
            let seq_before = plugin_changes.current_seq();
            let candidate = make_plugin_cp(201, "k1", r#"{"v":1}"#)?;
            let mut rooms = SharedRooms {
                store: &store,
                group_id,
                joining: None,
                remote_peer: Some(remote_peer),
                sync: Some(sync.clone()),
                wave: None,
            };
            rooms.persist_room(&plugin_room, &candidate)?;
            let after = sync.snapshot();
            assert_eq!(after.plugin_data_revision, before.plugin_data_revision + 1);
            assert_eq!(after.data_revision, before.data_revision);
            assert_eq!(after.coverage_revision, before.coverage_revision);
            assert_eq!(plugin_changes.current_seq(), seq_before + 1);
        }

        // 4. Coverage-only ACK on plugin/<uuid> (non-wave AND wave): bumps NOTHING, enqueues NOTHING.
        {
            let before = sync.snapshot();
            let seq_before = plugin_changes.current_seq();
            let current = store.lock().unwrap().load(&plugin_room)?;
            let cov = current.document.oplog_vv();
            let candidate = RoomCheckpoint {
                document: current.document,
                confirmed_coverage: Some(cov),
            };
            let mut rooms = SharedRooms {
                store: &store,
                group_id,
                joining: None,
                remote_peer: Some(remote_peer),
                sync: Some(sync.clone()),
                wave: None,
            };
            rooms.persist_room(&plugin_room, &candidate)?;
            let after_non_wave = sync.snapshot();
            assert_eq!(
                after_non_wave.plugin_data_revision,
                before.plugin_data_revision
            );
            assert_eq!(after_non_wave.data_revision, before.data_revision);
            assert_eq!(after_non_wave.coverage_revision, before.coverage_revision);
            assert_eq!(plugin_changes.current_seq(), seq_before);

            // Also test coverage-only ACK inside a wave with a new coverage peer.
            let mut cov2 = candidate.confirmed_coverage.clone().unwrap();
            cov2.insert(999, 0);
            let candidate_wave = RoomCheckpoint {
                document: store.lock().unwrap().load(&plugin_room)?.document,
                confirmed_coverage: Some(cov2),
            };
            rooms.begin_remote_wave();
            rooms.persist_room(&plugin_room, &candidate_wave)?;
            rooms.finish_remote_wave();
            let after_wave = sync.snapshot();
            assert_eq!(after_wave.plugin_data_revision, before.plugin_data_revision);
            assert_eq!(after_wave.data_revision, before.data_revision);
            assert_eq!(after_wave.coverage_revision, before.coverage_revision);
            assert_eq!(plugin_changes.current_seq(), seq_before);
        }

        // 5. Wave persist_room on plugin/<uuid> with content change: bumps ONLY plugin_data_revision.
        {
            let before = sync.snapshot();
            let seq_before = plugin_changes.current_seq();
            let candidate = make_plugin_cp(202, "k2", r#"{"v":2}"#)?;
            let mut rooms = SharedRooms {
                store: &store,
                group_id,
                joining: None,
                remote_peer: Some(remote_peer),
                sync: Some(sync.clone()),
                wave: None,
            };
            rooms.begin_remote_wave();
            rooms.persist_room(&plugin_room, &candidate)?;
            rooms.finish_remote_wave();
            let after = sync.snapshot();
            assert_eq!(after.plugin_data_revision, before.plugin_data_revision + 1);
            assert_eq!(after.data_revision, before.data_revision);
            assert_eq!(after.coverage_revision, before.coverage_revision);
            assert_eq!(plugin_changes.current_seq(), seq_before + 1);
        }

        Ok(())
    }

    #[tokio::test]
    async fn presence_backoff_reaches_sync_ceiling_and_wakes_on_peer_online_only() -> Result<()> {
        let mut delay = INITIAL_PRESENCE_BACKOFF;
        for _ in 0..10 {
            delay = next_presence_backoff(delay);
        }
        assert_eq!(delay, MAX_PRESENCE_BACKOFF);
        assert_eq!(MAX_PRESENCE_BACKOFF, MAX_SYNC_BACKOFF);

        let sync = SyncHub::default();
        let target = SecretKey::generate().public();
        let other = SecretKey::generate().public();
        let (_access_tx, mut access_rx) = watch::channel(());
        let mut peer_online_rx = sync.subscribe_peer_online();

        let mut backoff = Duration::from_secs(30);
        let waiter = tokio::spawn(async move {
            let cont =
                wait_for_presence_retry(&mut backoff, target, &mut access_rx, &mut peer_online_rx)
                    .await;
            (cont, backoff)
        });

        // Unrelated peer coming online must not wake the backoff waiter for `target`.
        sync.peer_inbound_connected(other);
        tokio::task::yield_now().await;
        assert!(!waiter.is_finished());

        // Target peer coming online immediately wakes the waiter and resets backoff.
        sync.peer_inbound_connected(target);
        let (cont, reset_backoff) = timeout(Duration::from_secs(2), waiter).await??;
        assert!(cont);
        assert_eq!(reset_backoff, INITIAL_PRESENCE_BACKOFF);
        Ok(())
    }

    async fn enroll_over_public_network(peer: &LocalNotes, token: &str) -> Result<()> {
        timeout(Duration::from_secs(60), async {
            loop {
                match peer.enroll(token.to_owned(), false).await {
                    Ok(()) => return Ok(()),
                    Err(WorkspaceError::Unavailable | WorkspaceError::ApprovalRequired) => {
                        tokio::time::sleep(Duration::from_secs(2)).await;
                    }
                    Err(error) => return Err(error.into()),
                }
            }
        })
        .await?
    }
}

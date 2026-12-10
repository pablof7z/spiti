use std::{
    collections::BTreeMap,
    net::SocketAddr,
    sync::{Arc, Mutex, RwLock},
    time::Duration,
};

use anyhow::{Context, Result, ensure};
use futures_util::{StreamExt, stream::FuturesUnordered};
use iroh::{Endpoint, EndpointAddr, EndpointId, SecretKey, endpoint::Connection};
use loro::ExportMode;
use loro_protocol::{CrdtType, JoinErrorCode, Permission};
use tokio::{
    sync::Semaphore,
    task::{JoinHandle, JoinSet},
    time::{sleep, timeout},
};
use uuid::Uuid;

use crate::{
    checkpoint::{CheckpointStore, RoomCheckpoint, RoomStore},
    ffi::WorkspaceError,
    group::{self, Group, GroupInvite, PEOPLE_ROOM, People},
    presence::{self, Presence},
    session::{RoomDeclined, accept_join, exchange, receive_document},
    transport::{ALPN, PeerNetwork},
    workspace::{ASSETS_ROOM, AssetsCatalog, CATALOG_ROOM, Catalog},
};

const ENDPOINT_KEY: &str = "endpoint_key";
const LOCAL_FIXTURE: &str = "local-fixture";
const LOCAL_ROUTE: &str = "local-invite-route";

pub(crate) struct GroupMobile {
    key: RwLock<SecretKey>,
    operation: tokio::sync::Mutex<()>,
    active: tokio::sync::Mutex<Activation>,
    pub presence: Arc<Presence>,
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
}

impl Drop for ActivePeer {
    fn drop(&mut self) {
        if let Some(worker) = &self.presence_worker {
            worker.abort();
        }
        self.listener.abort();
    }
}

impl GroupMobile {
    pub fn new(store: &CheckpointStore) -> Result<Self> {
        let bytes = store.insert_setting(ENDPOINT_KEY, &SecretKey::generate().to_bytes())?;
        let key = SecretKey::from_bytes(
            &bytes
                .try_into()
                .map_err(|_| anyhow::anyhow!("invalid endpoint key"))?,
        );
        Ok(Self {
            key: RwLock::new(key),
            operation: tokio::sync::Mutex::new(()),
            active: tokio::sync::Mutex::default(),
            presence: Arc::new(Presence::default()),
        })
    }

    pub fn endpoint_id(&self) -> EndpointId {
        self.secret_key().public()
    }

    pub fn sign_agent_auth(&self, payload: &[u8]) -> Vec<u8> {
        self.secret_key().sign(payload).to_bytes().to_vec()
    }

    fn secret_key(&self) -> SecretKey {
        self.key.read().expect("endpoint key lock").clone()
    }

    pub fn people(store: &CheckpointStore) -> Result<Option<People>> {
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

    pub fn set_display_name(
        &self,
        store: &mut CheckpointStore,
        display_name: &str,
    ) -> Result<()> {
        group::rename_person(store, self.endpoint_id(), display_name)
    }

    pub fn set_avatar(&self, store: &mut CheckpointStore, avatar: Option<&[u8]>) -> Result<()> {
        group::set_person_avatar(store, self.endpoint_id(), avatar)
    }

    pub fn rename_group(
        &self,
        store: &mut CheckpointStore,
        name: &str,
    ) -> Result<Group> {
        group::rename_group(store, self.endpoint_id(), name)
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
                .endpoint(&network, store.clone(), group_id, generation, false)
                .await?;
            let mut rounds = addresses
                .into_iter()
                .map(|address| synchronize_with(&endpoint, address, &store, group_id))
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
        self.endpoint(&network, store, group.id, generation, true)
            .await
            .map_err(peer_error)?;
        Ok(())
    }

    pub async fn wait_for_relay(&self, store: Arc<Mutex<CheckpointStore>>) -> Result<()> {
        let generation = self.active.lock().await.generation;
        let (group, network, _) = self.routes(&store)?;
        ensure!(matches!(network, PeerNetwork::Public), "group uses a local fixture");
        let endpoint = self.endpoint(&network, store, group.id, generation, false).await?;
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
                matches!(network, PeerNetwork::Loopback),
            ));
            active.peer = Some(ActivePeer {
                endpoint,
                listener,
                presence_worker: None,
            });
        }
        let active = active.peer.as_mut().expect("activated endpoint");
        if start_presence && active.presence_worker.is_none() {
            active.presence_worker = Some(tokio::spawn(publish_presence(
                active.endpoint.clone(),
                store,
                group_id,
                self.presence.clone(),
            )));
        }
        Ok(active.endpoint.clone())
    }

    pub async fn pause(&self) {
        let peer = {
            let mut active = self.active.lock().await;
            active.generation = active.generation.wrapping_add(1);
            self.presence.edit(None, "", false, None, None);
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

async fn synchronize_with(
    endpoint: &Endpoint,
    address: EndpointAddr,
    store: &Mutex<CheckpointStore>,
    group_id: Uuid,
) -> Result<()> {
    let conn = dial(endpoint, address).await?;
    let mut rooms = SharedRooms {
        store,
        group_id,
        joining: None,
    };
    let auth = group_id.as_bytes();
    exchange(&conn, PEOPLE_ROOM, auth, false, &mut rooms).await?;
    {
        let storage = lock(store)?;
        let people = GroupMobile::people(&storage)?.context("missing people file")?;
        ensure!(
            people.peers.contains_key(&endpoint.id())
                && people.peers.contains_key(&conn.remote_id()),
            "peer was removed from the group"
        );
    }
    exchange(&conn, CATALOG_ROOM, auth, true, &mut rooms).await?;
    let note_rooms = {
        let store = lock(store)?;
        Catalog::load(&store.load(CATALOG_ROOM)?.document)?.note_rooms(&store)?
    };
    for (_, room) in note_rooms {
        exchange(&conn, &room, auth, true, &mut rooms).await?;
    }
    if exchange(&conn, ASSETS_ROOM, auth, true, &mut rooms)
        .await
        .is_ok()
    {
        let assets = AssetsCatalog::load(&rooms.load_room(ASSETS_ROOM)?.document)?;
        for asset in assets.entries() {
            let _ = exchange(
                &conn,
                &format!("asset/{}", asset.document),
                auth,
                true,
                &mut rooms,
            )
            .await;
        }
    }
    Ok(())
}

fn routes(
    storage: &CheckpointStore,
    own: EndpointId,
) -> Result<(Group, PeerNetwork, Vec<EndpointAddr>)> {
    let people = GroupMobile::people(storage)?.context("this device is unlinked")?;
    if !people.peers.contains_key(&own) {
        return Err(RoomDeclined(JoinErrorCode::AuthFailed).into());
    }
    let local = storage
        .setting(LOCAL_ROUTE)?
        .map(|bytes| serde_json::from_slice::<(EndpointId, SocketAddr)>(&bytes))
        .transpose()?;
    let local_fixture = storage.setting(LOCAL_FIXTURE)?.is_some() || local.is_some();
    let addresses = people
        .peers
        .keys()
        .copied()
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

async fn presence_with(
    endpoint: Endpoint,
    address: EndpointAddr,
    store: Arc<Mutex<CheckpointStore>>,
    group_id: Uuid,
    presence: Arc<Presence>,
) {
    let mut local = presence.local();
    let mut delay = Duration::from_millis(250);
    let mut warm: Option<Connection> = None;
    loop {
        let room = match local.wait_for(Option::is_some).await {
            Ok(current) => current.as_ref().expect("waited for active note").0.clone(),
            Err(_) => return,
        };
        let cached = warm
            .take()
            .filter(|connection| connection.close_reason().is_none());
        let reused = cached.is_some();
        let result = async {
            let connection = match cached {
                Some(connection) => connection,
                None => dial(&endpoint, address.clone()).await?,
            };
            // A dial may finish after the editor has switched or closed the note.
            let room = local.borrow().as_ref().map(|(room, _)| room.clone());
            if let Some(room) = room {
                let allowed =
                    || note_presence_allowed(&store, group_id, endpoint.id(), address.id, &room);
                let access_changed = lock(&store)?.access_changes();
                presence::request(
                    &connection,
                    &room,
                    group_id.as_bytes(),
                    &presence,
                    access_changed,
                    allowed,
                )
                .await?;
            }
            Ok::<_, anyhow::Error>(connection)
        }
        .await;
        if let Ok(connection) = result {
            warm = Some(connection);
            delay = Duration::from_millis(250);
        } else if reused
            || local
                .borrow()
                .as_ref()
                .is_none_or(|(current, _)| current != &room)
        {
            delay = Duration::from_millis(250);
        } else {
            tokio::select! {
                _ = sleep(delay) => { delay = (delay * 2).min(Duration::from_secs(2)); }
                _ = local.wait_for(|activity| activity.as_ref().is_none_or(|(current, _)| current != &room)) => {
                    delay = Duration::from_millis(250);
                }
            }
        }
    }
}

async fn accept_peers(
    endpoint: Endpoint,
    store: Arc<Mutex<CheckpointStore>>,
    group_id: Uuid,
    presence: Arc<Presence>,
    loopback: bool,
) {
    let handshakes = Arc::new(Semaphore::new(8));
    let documents = Arc::new(Semaphore::new(8));
    let live = Arc::new(Semaphore::new(8));
    let mut connections = JoinSet::new();
    loop {
        tokio::select! {
            incoming = endpoint.accept() => {
                let Some(incoming) = incoming else { break };
                let Ok(handshake) = handshakes.clone().try_acquire_owned() else { continue };
                let storage = store.clone();
                let presence = presence.clone();
                let own = endpoint.id();
                let documents = documents.clone();
                let live = live.clone();
                connections.spawn(async move {
                    let (connection, join) = timeout(Duration::from_secs(5), async {
                        let connection = incoming.await?;
                        let join = accept_join(&connection).await?;
                        Ok::<_, anyhow::Error>((connection, join))
                    }).await??;
                    drop(handshake);
                    if join.crdt == CrdtType::LoroEphemeralStore {
                        let _permit = live.try_acquire_owned()?;
                        return serve_presence(connection, join, own, &storage, group_id, &presence, loopback).await;
                    }
                    let _permit = documents.try_acquire_owned()?;
                    serve_documents(connection, join, own, &storage, group_id).await
                });
            }
            _ = connections.join_next(), if !connections.is_empty() => {}
        }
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
        let access_changed = lock(store)?.access_changes();
        let group_matches = join.auth == group_id.as_bytes();
        presence::receive(join, remote, presence, access_changed, || {
            group_matches && note_presence_allowed(store, group_id, own, remote, &room)
        })
        .await?;
        join = accept_join(&connection).await?;
    }
}

fn note_presence_allowed(
    store: &Mutex<CheckpointStore>,
    group_id: Uuid,
    own: EndpointId,
    remote: EndpointId,
    room: &str,
) -> bool {
    room.starts_with("note/")
        && room_permission(store, group_id, own, remote, room)
            .ok()
            .flatten()
            .is_some()
}

fn room_permission(
    store: &Mutex<CheckpointStore>,
    group_id: Uuid,
    own: EndpointId,
    remote: EndpointId,
    room: &str,
) -> Result<Option<Permission>> {
    let storage = lock(store)?;
    let people = GroupMobile::people(&storage)?.context("missing people file")?;
    if people.group.id != group_id
        || !people.peers.contains_key(&own)
        || !people.peers.contains_key(&remote)
    {
        return Ok(None);
    }
    if room == PEOPLE_ROOM || room == CATALOG_ROOM || room == ASSETS_ROOM {
        return Ok(Some(Permission::Write));
    }
    if let Some(id) = room
        .strip_prefix("note/")
        .and_then(|id| Uuid::parse_str(id).ok())
    {
        let catalog = Catalog::load(&storage.load(CATALOG_ROOM)?.document)?;
        return Ok(catalog
            .entries()
            .any(|entry| entry.document == id && room == format!("note/{id}"))
            .then_some(Permission::Write));
    }
    if let Some(id) = room
        .strip_prefix("asset/")
        .and_then(|id| Uuid::parse_str(id).ok())
    {
        let assets = AssetsCatalog::load(&storage.load(ASSETS_ROOM)?.document)?;
        return Ok(assets
            .entries()
            .any(|entry| entry.document == id && room == format!("asset/{id}"))
            .then_some(Permission::Write));
    }
    Ok(None)
}

async fn serve_documents(
    connection: Connection,
    mut join: crate::session::IncomingRoom,
    own: EndpointId,
    store: &Mutex<CheckpointStore>,
    group_id: Uuid,
) -> Result<()> {
    let remote = connection.remote_id();
    let mut rooms = SharedRooms {
        store,
        group_id,
        joining: None,
    };
    loop {
        receive_document(join, &mut rooms, |rooms, room, auth| {
            if auth == group_id.as_bytes() {
                room_permission(rooms.store, group_id, own, remote, room)
            } else {
                Ok(None)
            }
        })
        .await?;
        join = accept_join(&connection).await?;
    }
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
    if error
        .downcast_ref::<RoomDeclined>()
        .is_some_and(|denial| denial.0 == JoinErrorCode::AuthFailed)
    {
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

struct SharedRooms<'a> {
    store: &'a Mutex<CheckpointStore>,
    group_id: Uuid,
    joining: Option<(&'a GroupInvite, EndpointId)>,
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
        let before_catalog = (room == CATALOG_ROOM)
            .then(|| Catalog::load(&current.document))
            .transpose()?;
        let before_assets = (room == ASSETS_ROOM)
            .then(|| AssetsCatalog::load(&current.document))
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
        if room == PEOPLE_ROOM {
            let people = People::load(&current.document)?;
            ensure!(
                people.group.id == self.group_id,
                "membership belongs to another group"
            );
            if let Some((invite, contact)) = self.joining {
                let key = invite.secret();
                ensure!(
                    people.peers.contains_key(&key.public()) && people.peers.contains_key(&contact),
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
        if version != current.document.oplog_vv()
            || coverage != current.confirmed_coverage
            || pending.is_some()
            || !store.contains(room)?
        {
            store.save(room, &current)?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::LocalNotes;

    #[tokio::test]
    async fn reopened_peer_downloads_missing_notes_before_rechecking_saved_notes() -> Result<()> {
        let directory = tempfile::tempdir()?;
        let founder_path = directory.path().join("founder.sqlite");
        let guest_path = directory.path().join("guest.sqlite");
        let founder = LocalNotes::open(founder_path.to_str().unwrap().into())?;
        founder.create_group("Download review".into(), "Alex".into(), true)?;
        for path in ["Saved.md", "README.md", "Missing.md"] {
            founder.save_note(path.into(), path.into())?;
        }
        founder.start_presence().await?;
        {
            let guest = LocalNotes::open(guest_path.to_str().unwrap().into())?;
            guest.enroll(founder.issue_invite("Casey".into())?, true).await?;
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
                .map(|entry| (entry.path.as_str().to_owned(), format!("note/{}", entry.document)))
                .collect::<BTreeMap<_, _>>();
            let saved = rooms["Saved.md"].clone();
            target.save_all(&[(CATALOG_ROOM, &catalog), (&saved, &source.load(&saved)?)])?;
            let empty = target.load(&rooms["Missing.md"])?;
            target.save(&rooms["Missing.md"], &empty)?;
            (rooms["README.md"].clone(), rooms["Missing.md"].clone(), saved)
        };
        founder.save_note("Saved.md".into(), "Edited while Casey was offline".into())?;

        let reopened = LocalNotes::open(guest_path.to_str().unwrap().into())?;
        let progress = reopened.note_download()?.context("missing catalog")?;
        assert_eq!((progress.received, progress.total), (1, 3));
        assert_eq!(reopened.notes()?[0].path, "Saved.md");
        {
            let target = CheckpointStore::open(&guest_path)?;
            let catalog = Catalog::load(&target.load(CATALOG_ROOM)?.document)?;
            assert_eq!(catalog.note_rooms(&target)?, [(false, home), (false, missing), (true, saved)]);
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
        founder.save_note("README.md".into(), "From the first phone".into())?;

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
        phone.save_note("README.md".into(), "From the second phone".into())?;
        phone.synchronize().await?;
        assert_eq!(folder.notes()?[0].markdown, "From the second phone");
        assert!(folder.notes()?[0].updated_at_ms > 0);
        assert_eq!(phone.roster()?.unwrap().members.len(), 2);

        let sample_jpeg = vec![0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4, 0xFF, 0xD9];
        phone.save_asset("assets/20261207-demo.jpg".into(), sample_jpeg.clone())?;
        phone.synchronize().await?;
        assert_eq!(
            folder.read_asset("assets/20261207-demo.jpg".into())?,
            Some(sample_jpeg)
        );

        phone.start_presence().await?;
        phone.set_open_note(
            Some("README.md".into()),
            "Casey".into(),
            true,
            Some(5),
            Some(12),
        );
        folder.set_open_note(
            Some("README.md".into()),
            "Folder".into(),
            false,
            Some(0),
            Some(0),
        );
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
        assert!(founder.set_avatar(Some(vec![0u8; group::MAX_AVATAR_BYTES + 1])).is_err());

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
        founder.save_note("README.md".into(), "Initial note".into())?;
        founder.synchronize().await?;
        founder.start_presence().await?;

        let token = founder.issue_invite("Casey".into())?;
        let guest = open("guest.sqlite")?;
        guest.enroll(token, true).await?;
        guest.synchronize().await?;
        guest.start_presence().await?;
        assert_eq!(guest.group_id()?.as_deref(), Some(original_id.as_str()));
        assert_eq!(guest.group_name()?.as_deref(), Some("Household"));

        founder.set_open_note(Some("README.md".into()), "Alex".into(), false, Some(0), Some(0));
        guest.set_open_note(Some("README.md".into()), "Casey".into(), false, Some(0), Some(0));
        wait_for_peer(&founder, |peers| peers.len() == 1 && peers[0].name == "Casey").await?;

        founder.rename_group("  Athens Home  ".into())?;
        assert_eq!(founder.group_name()?.as_deref(), Some("Athens Home"));
        assert_eq!(founder.group_id()?.as_deref(), Some(original_id.as_str()));
        assert!(founder.rename_group("   ".into()).is_err());

        guest.synchronize().await?;
        assert_eq!(guest.group_name()?.as_deref(), Some("Athens Home"));
        assert_eq!(guest.group_id()?.as_deref(), Some(original_id.as_str()));

        guest.save_note("README.md".into(), "Edited after rename".into())?;
        guest.synchronize().await?;
        assert_eq!(founder.notes()?[0].markdown, "Edited after rename");

        guest.set_open_note(Some("README.md".into()), "Casey".into(), true, Some(4), Some(9));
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
        a.save_note("README.md".into(), "Synthetic shared note".repeat(32))?;
        a.save_note("Other.md".into(), "Another synthetic note".into())?;
        a.start_presence().await?;
        let invite = a.issue_invite("Casey".into())?;
        b.enroll(invite, true).await?;
        b.synchronize().await?;
        b.start_presence().await?;

        let note = || Some("README.md".to_owned());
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

        a.set_open_note(Some("Other.md".into()), "Alex".into(), false, None, None);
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

    async fn wait_for_peer(
        notes: &LocalNotes,
        predicate: impl Fn(&[crate::presence::PeerPresence]) -> bool,
    ) -> Result<()> {
        timeout(Duration::from_secs(3), async {
            let mut revision = 0;
            while !predicate(&notes.collaborators()) {
                revision = notes.wait_for_presence_change(revision).await;
            }
        })
        .await
        .context("timed out waiting for presence")
    }

    #[tokio::test]
    #[ignore = "requires the public Iroh relay"]
    async fn presence_pushes_over_public_relay_with_direct_udp_disabled() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let a_path = temp.path().join("a.sqlite");
        let a_notes = LocalNotes::open(a_path.to_string_lossy().into_owned())?;
        a_notes.create_group("Presence experiment".into(), "Alex".into(), false)?;
        a_notes.save_note("README.md".into(), "Synthetic shared note".into())?;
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
            iroh::Endpoint::builder(iroh::endpoint::presets::N0)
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
        let listener = tokio::spawn(accept_peers(
            b.clone(),
            Arc::new(Mutex::new(b_store)),
            invite.group.id,
            receiver.clone(),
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
            presence::request(
                &connection,
                &room,
                invite.group.id.as_bytes(),
                &sender,
                access_changed,
                || note_presence_allowed(&a_store, invite.group.id, a.id(), b_id, &room),
            )
            .await
        };
        let measure = async {
            async fn observed(
                peer: &Presence,
                revision: &mut u64,
                cursor: Option<u32>,
            ) -> Result<()> {
                timeout(Duration::from_secs(5), async {
                    while peer
                        .visible()
                        .first()
                        .is_none_or(|p| p.selection_start != cursor)
                    {
                        *revision = peer.changed(*revision).await;
                    }
                })
                .await?;
                Ok(())
            }
            let mut revision = 0;
            observed(&receiver, &mut revision, Some(0)).await?;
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
                observed(&receiver, &mut revision, Some(cursor)).await?;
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
            let mut revision = 0;
            while !receiver.visible().is_empty() {
                revision = receiver.changed(revision).await;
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
            "README.md".into(),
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

        phone.save_note("README.md".into(), "Accepted by an ordinary peer".into())?;
        phone.synchronize().await?;
        assert_eq!(folder.notes()?[0].markdown, "Accepted by an ordinary peer");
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

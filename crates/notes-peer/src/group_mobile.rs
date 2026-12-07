use std::{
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
    task::{JoinHandle, JoinSet},
    time::timeout,
};
use uuid::Uuid;

use crate::{
    checkpoint::{CheckpointStore, RoomCheckpoint, RoomStore},
    ffi::WorkspaceError,
    group::{self, Environment, Group, GroupInvite, PEOPLE_ROOM, People},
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
    active: tokio::sync::Mutex<Option<ActivePeer>>,
    pub presence: Arc<Presence>,
}

struct ActivePeer {
    endpoint: Endpoint,
    listener: JoinHandle<()>,
}

impl Drop for ActivePeer {
    fn drop(&mut self) {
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
            active: tokio::sync::Mutex::new(None),
            presence: Arc::new(Presence::default()),
        })
    }

    pub fn endpoint_id(&self) -> EndpointId {
        self.secret_key().public()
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
        staging: bool,
        local_fixture: bool,
    ) -> Result<Group> {
        let group = group::create(
            store,
            name,
            environment(staging),
            self.endpoint_id(),
            display_name,
        )?;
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
            && let Some(endpoint) = active.as_ref().map(|active| &active.endpoint)
        {
            invite.loopback = endpoint
                .addr()
                .ip_addrs()
                .find(|address| address.ip().is_loopback())
                .copied();
        }
        invite.encode()
    }

    pub async fn enroll(
        &self,
        store: &Mutex<CheckpointStore>,
        token: &str,
        staging: bool,
        local_fixture: bool,
    ) -> Result<(), WorkspaceError> {
        let _operation = self.operation.lock().await;
        let invite = GroupInvite::decode(token).map_err(|_| WorkspaceError::InvalidInvite)?;
        if invite.group.environment != environment(staging)
            || (invite.loopback.is_some() && !local_fixture)
        {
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
            *self.key.write().expect("endpoint key lock") = key;
            Ok(())
        }
        .await;
        result.map_err(peer_error)
    }

    pub async fn synchronize(
        &self,
        store: Arc<Mutex<CheckpointStore>>,
    ) -> Result<(), WorkspaceError> {
        let _operation = self.operation.lock().await;
        let result = async {
            let (people, local_fixture, local_route) = {
                let storage = lock(&store)?;
                let people = Self::people(&storage)?.context("this device is unlinked")?;
                let local = storage
                    .setting(LOCAL_ROUTE)?
                    .map(|bytes| serde_json::from_slice::<(EndpointId, SocketAddr)>(&bytes))
                    .transpose()?;
                (
                    people,
                    storage.setting(LOCAL_FIXTURE)?.is_some() || local.is_some(),
                    local,
                )
            };
            let own = self.endpoint_id();
            if !people.peers.contains_key(&own) {
                return Err(RoomDeclined(JoinErrorCode::AuthFailed).into());
            }
            let network = network(local_fixture);
            let endpoint = self
                .endpoint(&network, store.clone(), people.group.clone())
                .await?;
            let mut rounds = FuturesUnordered::new();
            for peer in people.peers.values().filter(|peer| peer.endpoint != own) {
                let address = if let Some((id, local)) = local_route {
                    (id == peer.endpoint).then(|| EndpointAddr::new(id).with_ip_addr(local))
                } else if local_fixture {
                    None
                } else {
                    Some(EndpointAddr::new(peer.endpoint))
                };
                if let Some(address) = address {
                    rounds.push(synchronize_with(
                        &endpoint,
                        address,
                        &store,
                        &people.group,
                        &self.presence,
                    ));
                }
            }
            let mut last_error = None;
            let mut connected = false;
            while let Some(round) = rounds.next().await {
                match round {
                    Ok(()) => connected = true,
                    Err(error) => last_error = Some(error),
                }
            }
            if connected || last_error.is_none() {
                Ok(())
            } else {
                Err(last_error.expect("one peer attempt failed"))
            }
        }
        .await;
        result.map_err(peer_error)
    }

    async fn endpoint(
        &self,
        network: &PeerNetwork,
        store: Arc<Mutex<CheckpointStore>>,
        group: Group,
    ) -> Result<Endpoint> {
        let mut active = self.active.lock().await;
        if let Some(existing) = &*active {
            return Ok(existing.endpoint.clone());
        }
        let endpoint = network.bind(self.secret_key(), 0).await?;
        let listener = tokio::spawn(accept_peers(
            endpoint.clone(),
            store,
            group,
            self.presence.clone(),
        ));
        *active = Some(ActivePeer {
            endpoint: endpoint.clone(),
            listener,
        });
        Ok(endpoint)
    }

    pub async fn pause(&self) {
        let _operation = self.operation.lock().await;
        self.presence.edit(None, "", false, None, None);
        if let Some(active) = self.active.lock().await.take() {
            active.endpoint.close().await;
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
                group: &invite.group,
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
    group: &Group,
    presence: &Presence,
) -> Result<()> {
    let conn = dial(endpoint, address).await?;
    let mut rooms = SharedRooms {
        store,
        group,
        joining: None,
    };
    let auth = group.id.as_bytes();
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
    let catalog = Catalog::load(&rooms.load_room(CATALOG_ROOM)?.document)?;
    for note in catalog.entries() {
        exchange(
            &conn,
            &format!("note/{}", note.document),
            auth,
            true,
            &mut rooms,
        )
        .await?;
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
    if let Some(room) = presence.local_room() {
        let _ = presence::exchange(&conn, &room, auth, presence).await;
    }
    Ok(())
}

async fn accept_peers(
    endpoint: Endpoint,
    store: Arc<Mutex<CheckpointStore>>,
    group: Group,
    presence: Arc<Presence>,
) {
    let mut connections = JoinSet::new();
    loop {
        tokio::select! {
            incoming = endpoint.accept() => {
                let Some(incoming) = incoming else { break };
                if connections.len() >= 8 { continue; }
                let storage = store.clone();
                let group = group.clone();
                let presence = presence.clone();
                let own = endpoint.id();
                connections.spawn(async move {
                    if let Ok(Ok(connection)) = timeout(Duration::from_secs(5), incoming).await {
                        let _ = serve_peer(connection, own, &storage, &group, &presence).await;
                    }
                });
            }
            _ = connections.join_next(), if !connections.is_empty() => {}
        }
    }
}

async fn serve_peer(
    connection: Connection,
    own: EndpointId,
    store: &Mutex<CheckpointStore>,
    group: &Group,
    presence: &Presence,
) -> Result<()> {
    let remote = connection.remote_id();
    let admitted = {
        let checkpoint = lock(store)?;
        GroupMobile::people(&checkpoint)?.is_some_and(|people| people.peers.contains_key(&remote))
    };
    if !admitted {
        connection.close(0u32.into(), b"group membership required");
        return Ok(());
    }
    let mut rooms = SharedRooms {
        store,
        group,
        joining: None,
    };
    let authorize =
        |rooms: &mut SharedRooms<'_>, room: &str, auth: &[u8]| -> Result<Option<Permission>> {
            let storage = lock(rooms.store)?;
            let people = GroupMobile::people(&storage)?.context("missing people file")?;
            if !people.peers.contains_key(&own) {
                return Ok(None);
            }
            if auth != group.id.as_bytes() || !people.peers.contains_key(&remote) {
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
        };
    loop {
        let join = accept_join(&connection).await?;
        if join.crdt == CrdtType::LoroEphemeralStore {
            let allowed = join.room_id.starts_with("note/")
                && authorize(&mut rooms, &join.room_id, &join.auth)
                    .ok()
                    .flatten()
                    .is_some();
            presence::receive(join, allowed, remote, presence).await?;
        } else {
            receive_document(join, &mut rooms, authorize).await?;
        }
    }
}

fn environment(staging: bool) -> Environment {
    if staging {
        Environment::Staging
    } else {
        Environment::Production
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
    group: &'a Group,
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
                &people.group == self.group,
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
    async fn an_ordinary_peer_can_accept_the_invite_with_the_issuer_offline() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let open = |name| LocalNotes::open(temp.path().join(name).to_string_lossy().into_owned());
        let founder = open("founder.sqlite")?;
        founder.create_group("Household".into(), "Alex".into(), true, true)?;
        founder.synchronize().await?;
        founder.save_note("README.md".into(), "From the first phone".into())?;

        let folder = open("folder.sqlite")?;
        folder
            .enroll(founder.issue_folder_invite()?, true, true)
            .await?;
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
        phone.enroll(invite.encode()?, true, true).await?;
        phone.synchronize().await?;
        assert_eq!(phone.notes()?[0].markdown, "From the first phone");
        phone.save_note("README.md".into(), "From the second phone".into())?;
        phone.synchronize().await?;
        assert_eq!(folder.notes()?[0].markdown, "From the second phone");
        assert!(folder.notes()?[0].updated_at_ms > 0);
        assert_eq!(phone.roster()?.unwrap().members.len(), 2);

        // Verify binary photo asset sync & cursor selection presence across peers.
        let sample_jpeg = vec![0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4, 0xFF, 0xD9];
        phone.save_asset("assets/20261207-demo.jpg".into(), sample_jpeg.clone())?;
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
        phone.synchronize().await?;
        assert_eq!(
            folder.read_asset("assets/20261207-demo.jpg".into())?,
            Some(sample_jpeg)
        );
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
            group: &invite.group,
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
    #[ignore = "requires Iroh public discovery and relays"]
    async fn an_ordinary_peer_remains_available_over_public_iroh() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let open = |name| LocalNotes::open(temp.path().join(name).to_string_lossy().into_owned());

        let founder = open("founder.sqlite")?;
        founder.create_group("Household".into(), "Alex".into(), true, false)?;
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
                match peer.enroll(token.to_owned(), true, false).await {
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

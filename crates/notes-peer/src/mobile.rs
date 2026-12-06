use std::{
    sync::{Arc, Mutex},
    time::Duration,
};

use anyhow::{Context, Result, ensure};
use iroh::{Endpoint, EndpointAddr, SecretKey, endpoint::Connection};
use loro::ExportMode;
use loro_protocol::{CrdtType, JoinErrorCode, Permission};
use tokio::{
    task::{JoinHandle, JoinSet},
    time::timeout,
};

use crate::{
    checkpoint::{CheckpointStore, RoomCheckpoint, RoomStore},
    ffi::WorkspaceError,
    membership::{
        Environment, Invite, MEMBERSHIP_ROOM, Roster, VerifiedRoster, roster_proof, signed_roster,
    },
    presence::{self, Presence},
    provisioning::{Provisioning, decode_invite, encode_invite},
    session::{
        RoomDeclined, accept_join, exchange_room, now, receive_document, request_membership,
    },
    transport::ALPN,
    workspace::{CATALOG_ROOM, Catalog},
};

const PROVISIONING: &str = "provisioning";
const BLOCKED: &str = "peer_blocked";
const PEER_ROSTER: &str = "peer_roster";

struct ActivePeer {
    endpoint: Endpoint,
    listener: JoinHandle<()>,
}

impl Drop for ActivePeer {
    fn drop(&mut self) {
        self.listener.abort();
    }
}

pub(crate) struct MobilePeer {
    key: SecretKey,
    operation: tokio::sync::Mutex<()>,
    active: tokio::sync::Mutex<Option<ActivePeer>>,
    pub presence: Arc<Presence>,
}

impl MobilePeer {
    pub fn new(store: &CheckpointStore) -> Result<Self> {
        let bytes = store.insert_setting("endpoint_key", &SecretKey::generate().to_bytes())?;
        let key = SecretKey::from_bytes(
            &bytes
                .try_into()
                .map_err(|_| anyhow::anyhow!("invalid endpoint key"))?,
        );
        Ok(Self {
            key,
            operation: tokio::sync::Mutex::new(()),
            active: tokio::sync::Mutex::new(None),
            presence: Arc::new(Presence::default()),
        })
    }

    pub fn endpoint_id(&self) -> iroh::EndpointId {
        self.key.public()
    }

    pub fn provisioned(store: &CheckpointStore) -> Result<Option<Provisioning>> {
        store
            .setting(PROVISIONING)?
            .map(|bytes| serde_json::from_slice(&bytes).map_err(Into::into))
            .transpose()
    }

    pub fn roster(store: &CheckpointStore) -> Result<Option<Roster>> {
        let Some(destination) = Self::provisioned(store)? else {
            return Ok(None);
        };
        latest_proof(store, &destination)?
            .map(|proof| signed_roster(&proof, &destination.workspace))
            .transpose()
    }

    pub fn issue(&self, store: &CheckpointStore, name: String) -> Result<String> {
        let destination = Self::provisioned(store)?.context("no approved workspace")?;
        ensure!(
            store.setting(BLOCKED)?.as_deref() != Some(&[1]),
            "peer approval was withdrawn"
        );
        let proof = latest_proof(store, &destination)?.context("missing roster")?;
        let now = now()?;
        let roster = VerifiedRoster::verify(&proof, &destination.workspace, now, 1)?;
        let invite = Invite::issue(&destination.workspace, &roster, &self.key, name, now)?;
        encode_invite(destination, &invite)
    }

    pub async fn enroll(
        &self,
        store: &Mutex<CheckpointStore>,
        token: &str,
        staging: bool,
        local_fixture: bool,
    ) -> Result<(), WorkspaceError> {
        let _operation = self.operation.lock().await;
        let (destination, invite) =
            decode_invite(token).map_err(|_| WorkspaceError::InvalidInvite)?;
        let expected = if staging {
            Environment::Staging
        } else {
            Environment::Production
        };
        if destination.workspace.environment != expected {
            return Err(WorkspaceError::InvalidInvite);
        }
        if destination.loopback_port.is_some() && !local_fixture {
            return Err(WorkspaceError::InvalidInvite);
        }
        let existing = Self::provisioned(&*store.lock().map_err(|_| WorkspaceError::Read)?)
            .map_err(|_| WorkspaceError::Read)?;
        if existing.is_some_and(|existing| existing.workspace != destination.workspace) {
            return Err(WorkspaceError::InvalidInvite);
        }
        let address = destination
            .kind2_addr()
            .map_err(|_| WorkspaceError::Unavailable)?;
        if let Some(active) = self.active.lock().await.take() {
            active.endpoint.close().await;
        }
        let endpoint = destination
            .network()
            .bind(self.key.clone(), 0)
            .await
            .map_err(|_| WorkspaceError::Unavailable)?;
        if destination.loopback_port.is_none() {
            let _ = timeout(Duration::from_secs(5), endpoint.online()).await;
        }
        let result = async {
            let connection = dial(&endpoint, address).await?;
            request_membership(
                &connection,
                &destination.workspace,
                self.endpoint_id(),
                &invite,
                &mut MobileRooms(store),
            )
            .await?;
            let profile = serde_json::to_vec(&destination)?;
            let rooms = MobileRooms(store);
            let storage = rooms.lock()?;
            storage.set_setting(PROVISIONING, &profile)?;
            storage.set_setting(BLOCKED, &[0])
        }
        .await;
        endpoint.close().await;
        result.map_err(peer_error)
    }

    pub async fn synchronize(
        &self,
        store: Arc<Mutex<CheckpointStore>>,
    ) -> Result<(), WorkspaceError> {
        let _operation = self.operation.lock().await;
        let result = async {
            let mut rooms = MobileRooms(&store);
            let destination =
                Self::provisioned(&*rooms.lock()?)?.context("no approved workspace")?;
            let endpoint = self.endpoint(&destination, store.clone()).await?;
            let kind2 = self.sync_kind2(&endpoint, &destination, &mut rooms).await;
            if let Ok(roster) = rooms.approval(&destination)
                && roster.grant(self.endpoint_id(), now()?).is_some()
            {
                for peer in roster.endpoints() {
                    if peer == destination.workspace.kind2 || peer <= self.endpoint_id() {
                        continue;
                    }
                    if let Some(address) = destination.network().route(peer) {
                        let _ = sync_peer(&endpoint, address, &roster, &mut rooms, &self.presence)
                            .await;
                    }
                }
            }
            kind2
        }
        .await;
        result.map_err(|_| {
            let blocked = MobileRooms(&store)
                .lock()
                .and_then(|store| store.setting(BLOCKED))
                .is_ok_and(|value| value.as_deref() == Some(&[1]));
            if blocked {
                WorkspaceError::ApprovalRequired
            } else {
                WorkspaceError::Unavailable
            }
        })
    }

    async fn sync_kind2(
        &self,
        endpoint: &Endpoint,
        destination: &Provisioning,
        rooms: &mut MobileRooms<'_>,
    ) -> Result<()> {
        let connection = dial(endpoint, destination.kind2_addr()?).await?;
        let roster = request_membership(
            &connection,
            &destination.workspace,
            self.endpoint_id(),
            &[],
            rooms,
        )
        .await;
        if roster.as_ref().is_err_and(is_denial) {
            rooms.lock()?.set_setting(BLOCKED, &[1])?;
        }
        let roster = roster?;
        {
            let store = rooms.lock()?;
            let proof = latest_proof(&store, destination)?.context("missing roster")?;
            ensure!(
                crate::membership::roster_sequence(&proof, &destination.workspace)?
                    == roster.sequence(),
                "authority returned an older roster"
            );
            store.set_setting(BLOCKED, &[0])?;
        }
        exchange_workspace(&connection, &roster, rooms).await
    }

    async fn endpoint(
        &self,
        destination: &Provisioning,
        store: Arc<Mutex<CheckpointStore>>,
    ) -> Result<Endpoint> {
        let mut active = self.active.lock().await;
        if let Some(active) = &*active {
            return Ok(active.endpoint.clone());
        }
        let endpoint = destination.network().bind(self.key.clone(), 0).await?;
        if destination.loopback_port.is_none() {
            let _ = timeout(Duration::from_secs(5), endpoint.online()).await;
        }
        let listener = tokio::spawn(accept_peers(
            endpoint.clone(),
            destination.clone(),
            store,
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
        self.presence.edit(None, "", false);
        if let Some(active) = self.active.lock().await.take() {
            active.endpoint.close().await;
        }
    }
}

async fn sync_peer(
    endpoint: &Endpoint,
    address: EndpointAddr,
    roster: &VerifiedRoster,
    rooms: &mut MobileRooms<'_>,
    presence: &Presence,
) -> Result<()> {
    let connection = dial(endpoint, address).await?;
    exchange_workspace(&connection, roster, rooms).await?;
    if let Some(room) = presence.local_room() {
        let _ = presence::exchange(&connection, &room, roster.proof(), presence).await;
    }
    Ok(())
}

async fn exchange_workspace(
    connection: &Connection,
    roster: &VerifiedRoster,
    rooms: &mut MobileRooms<'_>,
) -> Result<()> {
    exchange_room(connection, CATALOG_ROOM, roster, rooms).await?;
    let catalog = Catalog::load(&rooms.load_room(CATALOG_ROOM)?.document)?;
    for entry in catalog.entries() {
        exchange_room(
            connection,
            &format!("note/{}", entry.document),
            roster,
            rooms,
        )
        .await?;
    }
    Ok(())
}

async fn accept_peers(
    endpoint: Endpoint,
    destination: Provisioning,
    store: Arc<Mutex<CheckpointStore>>,
    presence: Arc<Presence>,
) {
    let own_endpoint = endpoint.id();
    let mut connections = JoinSet::new();
    loop {
        tokio::select! {
            incoming = endpoint.accept() => {
                let Some(incoming) = incoming else { break };
                if connections.len() >= 8 { continue; }
                let destination = destination.clone();
                let store = store.clone();
                let presence = presence.clone();
                connections.spawn(async move {
                    if let Ok(Ok(connection)) = timeout(Duration::from_secs(10), incoming).await {
                        let _ = serve_peer(connection, own_endpoint, destination, &store, &presence).await;
                    }
                });
            }
            _ = connections.join_next(), if !connections.is_empty() => {}
        }
    }
}

async fn serve_peer(
    connection: Connection,
    own_endpoint: iroh::EndpointId,
    destination: Provisioning,
    store: &Mutex<CheckpointStore>,
    presence: &Presence,
) -> Result<()> {
    let mut rooms = MobileRooms(store);
    let timestamp = now()?;
    let current = rooms.approval(&destination)?;
    let remote = connection.remote_id();
    ensure!(
        current.grant(remote, timestamp).is_some()
            && current.grant(own_endpoint, timestamp).is_some(),
        "unapproved peer"
    );
    let authorize = |rooms: &mut MobileRooms<'_>, room: &str, proof: &[u8]| {
        let allowed = rooms.accept_proof(&destination, proof, own_endpoint, remote)?;
        if !allowed {
            return Ok(None);
        }
        if room == CATALOG_ROOM || rooms.has_note_room(room)? {
            Ok(Some(Permission::Write))
        } else {
            Ok(None)
        }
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

async fn dial(endpoint: &Endpoint, address: EndpointAddr) -> Result<iroh::endpoint::Connection> {
    Ok(timeout(Duration::from_secs(12), endpoint.connect(address, ALPN)).await??)
}

fn peer_error(error: anyhow::Error) -> WorkspaceError {
    if is_denial(&error) {
        WorkspaceError::ApprovalRequired
    } else {
        WorkspaceError::Unavailable
    }
}

fn is_denial(error: &anyhow::Error) -> bool {
    error
        .downcast_ref::<RoomDeclined>()
        .is_some_and(|denial| denial.0 == JoinErrorCode::AuthFailed)
}

fn latest_proof(store: &CheckpointStore, destination: &Provisioning) -> Result<Option<Vec<u8>>> {
    let checkpoint = store.load(MEMBERSHIP_ROOM)?;
    let authority = roster_proof(&checkpoint.document)?;
    let Some(peer) = store.setting(PEER_ROSTER)? else {
        return Ok(authority);
    };
    let sequence = crate::membership::roster_sequence(&peer, &destination.workspace)?;
    if let Some(bytes) = authority.as_ref()
        && crate::membership::roster_sequence(bytes, &destination.workspace)? >= sequence
    {
        return Ok(authority);
    }
    Ok(Some(peer))
}

struct MobileRooms<'a>(&'a Mutex<CheckpointStore>);

impl MobileRooms<'_> {
    fn approval(&self, destination: &Provisioning) -> Result<VerifiedRoster> {
        let store = self.lock()?;
        ensure!(
            store.setting(BLOCKED)?.as_deref() != Some(&[1]),
            "peer approval was withdrawn"
        );
        let proof = latest_proof(&store, destination)?.context("missing roster")?;
        VerifiedRoster::verify(&proof, &destination.workspace, now()?, 1)
    }

    fn accept_proof(
        &self,
        destination: &Provisioning,
        incoming: &[u8],
        local: iroh::EndpointId,
        remote: iroh::EndpointId,
    ) -> Result<bool> {
        let store = self.lock()?;
        ensure!(
            store.setting(BLOCKED)?.as_deref() != Some(&[1]),
            "peer approval was withdrawn"
        );
        let timestamp = now()?;
        let proof = latest_proof(&store, destination)?.context("missing roster")?;
        let sequence = crate::membership::roster_sequence(&proof, &destination.workspace)?;
        let roster = VerifiedRoster::verify(incoming, &destination.workspace, timestamp, sequence)?;
        if roster.sequence() > sequence {
            store.set_setting(PEER_ROSTER, incoming)?;
        }
        Ok(roster.grant(local, timestamp).is_some() && roster.grant(remote, timestamp).is_some())
    }

    fn has_note_room(&mut self, room: &str) -> Result<bool> {
        let Some(id) = room.strip_prefix("note/") else {
            return Ok(false);
        };
        let Ok(parsed) = uuid::Uuid::parse_str(id) else {
            return Ok(false);
        };
        let catalog = Catalog::load(&self.load_room(CATALOG_ROOM)?.document)?;
        Ok(id == parsed.to_string() && catalog.entries().any(|entry| entry.document == parsed))
    }

    fn lock(&self) -> Result<std::sync::MutexGuard<'_, CheckpointStore>> {
        self.0
            .lock()
            .map_err(|_| anyhow::anyhow!("workspace storage unavailable"))
    }
}

impl RoomStore for MobileRooms<'_> {
    fn load_room(&mut self, room: &str) -> Result<RoomCheckpoint> {
        self.lock()?.load(room)
    }

    fn persist_room(&mut self, room: &str, candidate: &RoomCheckpoint) -> Result<()> {
        let mut store = self.lock()?;
        if room == MEMBERSHIP_ROOM {
            return store.save(room, candidate);
        }
        let mut current = store.load(room)?;
        let version = current.document.oplog_vv();
        let coverage = current.kind2_coverage.clone();
        let before = (room == CATALOG_ROOM)
            .then(|| Catalog::load(&current.document))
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
        if let Some(before) = before {
            before.validate_successor(&Catalog::load(&current.document)?)?;
        }
        if let Some(confirmed) = &candidate.kind2_coverage {
            current
                .kind2_coverage
                .get_or_insert_with(Default::default)
                .merge(confirmed);
        }
        ensure!(
            current.document.oplog_vv().includes_vv(&version),
            "checkpoint lost integrated changes"
        );
        if version != current.document.oplog_vv()
            || coverage != current.kind2_coverage
            || pending.is_some()
            || !store.contains(room)?
        {
            store.save(room, &current)?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests;

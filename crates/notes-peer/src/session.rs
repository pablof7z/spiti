use std::time::{Duration, SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result, bail, ensure};
use iroh::endpoint::Connection;
use loro::{ExportMode, VersionVector};
use loro_protocol::{
    BatchId, CrdtType, JoinErrorCode, Permission, ProtocolMessage, UpdateStatusCode,
};
use tokio::time::timeout;
use uuid::Uuid;

use crate::{
    checkpoint::RoomStore,
    membership::{
        MEMBERSHIP_ROOM, VerifiedRoster, WorkspaceIdentity, roster_proof, roster_sequence,
    },
    transport::PeerStream,
    workspace::{CATALOG_ROOM, Catalog},
};

const FRAGMENT_SIZE: usize = 240 * 1024;
const MAX_BATCH_SIZE: usize = 8 * 1024 * 1024;
const BATCH_TIMEOUT: Duration = Duration::from_secs(30);

#[derive(Debug, thiserror::Error)]
#[error("peer declined the room")]
pub struct RoomDeclined(pub JoinErrorCode);

/// Exchanges one durable document room using the requester role.
pub async fn exchange_room(
    connection: &Connection,
    room: &str,
    roster: &VerifiedRoster,
    store: &mut impl RoomStore,
) -> Result<()> {
    ensure!(
        roster.grant(connection.remote_id(), now()?).is_some(),
        "peer lacks approval"
    );
    exchange(
        connection,
        room,
        roster.proof(),
        Some(roster.kind2()),
        store,
    )
    .await
}

pub async fn request_membership(
    connection: &Connection,
    workspace: &WorkspaceIdentity,
    local_endpoint: iroh::EndpointId,
    invite: &[u8],
    store: &mut impl RoomStore,
) -> Result<VerifiedRoster> {
    ensure!(
        connection.remote_id() == workspace.kind2,
        "wrong workspace authority peer"
    );
    // Read into a scratch document and verify its signed record before storing it.
    let checkpoint = store.load_room(MEMBERSHIP_ROOM)?;
    let minimum = roster_proof(&checkpoint.document)?
        .map(|bytes| roster_sequence(&bytes, workspace))
        .transpose()?
        .unwrap_or(1);
    let mut candidate = MembershipCheckpoint(checkpoint);
    exchange(connection, MEMBERSHIP_ROOM, invite, None, &mut candidate).await?;
    let timestamp = now()?;
    let proof = roster_proof(&candidate.0.document)?.context("missing workspace roster")?;
    let roster = VerifiedRoster::verify(&proof, workspace, timestamp, minimum)?;
    ensure!(
        roster.grant(local_endpoint, timestamp).is_some(),
        "installation was not approved"
    );
    store.persist_room(MEMBERSHIP_ROOM, &candidate.0)?;
    Ok(roster)
}

struct MembershipCheckpoint(crate::checkpoint::RoomCheckpoint);

impl RoomStore for MembershipCheckpoint {
    fn load_room(&mut self, _: &str) -> Result<crate::checkpoint::RoomCheckpoint> {
        Ok(crate::checkpoint::RoomCheckpoint {
            document: self.0.document.clone(),
            kind2_coverage: None,
        })
    }

    fn persist_room(&mut self, _: &str, _: &crate::checkpoint::RoomCheckpoint) -> Result<()> {
        Ok(())
    }
}

async fn exchange(
    connection: &Connection,
    room: &str,
    auth: &[u8],
    kind2: Option<iroh::EndpointId>,
    store: &mut impl RoomStore,
) -> Result<()> {
    let (send, recv) = connection.open_bi().await?;
    let mut stream = PeerStream::new(send, recv);
    let mut checkpoint = store.load_room(room)?;
    let local = checkpoint.document.oplog_vv();
    stream
        .send(&ProtocolMessage::JoinRequest {
            crdt: CrdtType::Loro,
            room_id: room.to_owned(),
            auth: auth.to_vec(),
            version: local.encode(),
        })
        .await?;

    let response = next(&mut stream).await?;
    if let ProtocolMessage::JoinError { room_id, code, .. } = &response {
        ensure!(room_id == room, "unexpected room response");
        return Err(RoomDeclined(*code).into());
    }
    let ProtocolMessage::JoinResponseOk {
        crdt: CrdtType::Loro,
        room_id,
        version,
        permission,
        ..
    } = response
    else {
        bail!("peer declined the room");
    };
    ensure!(room_id == room, "unexpected room response");
    ensure!(
        room != MEMBERSHIP_ROOM || permission == Permission::Read,
        "expected a read-only roster room"
    );
    let remote = VersionVector::decode(&version)?;
    if !local.includes_vv(&remote) {
        let (batch_id, updates) = receive_batch(&mut stream, room).await?;
        let imported = import_batch(room, &checkpoint.document, &updates);
        let status = if imported.is_err() {
            UpdateStatusCode::InvalidUpdate
        } else if store.persist_room(room, &checkpoint).is_err()
            || !checkpoint.document.oplog_vv().includes_vv(&remote)
        {
            UpdateStatusCode::AppError
        } else {
            UpdateStatusCode::Ok
        };
        if status != UpdateStatusCode::Ok {
            stream
                .send(&ProtocolMessage::Ack {
                    crdt: CrdtType::Loro,
                    room_id: room.to_owned(),
                    ref_id: batch_id,
                    status,
                })
                .await?;
            bail!("could not integrate the peer batch");
        }
    }

    let mut coverage = remote.clone();
    if !remote.includes_vv(&local) && permission == Permission::Write {
        let updates = checkpoint.document.export(ExportMode::updates(&remote))?;
        let batch_id = send_batch(&mut stream, room, updates).await?;
        let ProtocolMessage::Ack {
            crdt: CrdtType::Loro,
            room_id,
            ref_id,
            status,
        } = next(&mut stream).await?
        else {
            bail!("peer did not acknowledge the batch");
        };
        ensure!(
            room_id == room && ref_id == batch_id,
            "unexpected batch acknowledgement"
        );
        ensure!(
            status == UpdateStatusCode::Ok,
            "peer could not persist the batch"
        );
        coverage = checkpoint.document.oplog_vv();
    }
    if Some(connection.remote_id()) == kind2 {
        checkpoint.kind2_coverage = Some(coverage);
        store.persist_room(room, &checkpoint)?;
    }
    stream
        .send(&ProtocolMessage::Leave {
            crdt: CrdtType::Loro,
            room_id: room.to_owned(),
        })
        .await?;
    Ok(())
}

/// Handles one approved persistent room. The store owns what local durability
/// means, including Markdown materialization for a Kind2 note.
pub async fn receive_room(
    connection: &Connection,
    workspace: &WorkspaceIdentity,
    minimum_sequence: u64,
    store: &mut impl RoomStore,
    room_permission: impl FnOnce(&str) -> Option<Permission>,
) -> Result<()> {
    receive_room_with(connection, store, |_, room, auth| {
        let timestamp = now()?;
        let verified = VerifiedRoster::verify(auth, workspace, timestamp, minimum_sequence)?;
        Ok(verified
            .grant(connection.remote_id(), timestamp)
            .and_then(|_| room_permission(room)))
    })
    .await
}

pub async fn receive_room_with<S: RoomStore>(
    connection: &Connection,
    store: &mut S,
    authorize: impl FnOnce(&mut S, &str, &[u8]) -> Result<Option<Permission>>,
) -> Result<()> {
    receive_document(accept_join(connection).await?, store, authorize).await
}

pub(crate) struct IncomingRoom {
    pub stream: PeerStream,
    pub crdt: CrdtType,
    pub room_id: String,
    pub auth: Vec<u8>,
    pub version: Vec<u8>,
}

pub(crate) async fn accept_join(connection: &Connection) -> Result<IncomingRoom> {
    let (send, recv) = timeout(FRAME_WINDOW, connection.accept_bi()).await??;
    let mut stream = PeerStream::new(send, recv);
    let ProtocolMessage::JoinRequest {
        crdt,
        room_id,
        auth,
        version,
    } = next(&mut stream).await?
    else {
        bail!("room join required");
    };
    Ok(IncomingRoom {
        stream,
        crdt,
        room_id,
        auth,
        version,
    })
}

pub(crate) async fn receive_document<S: RoomStore>(
    joined: IncomingRoom,
    store: &mut S,
    authorize: impl FnOnce(&mut S, &str, &[u8]) -> Result<Option<Permission>>,
) -> Result<()> {
    let IncomingRoom {
        mut stream,
        crdt,
        room_id,
        auth,
        version,
    } = joined;
    ensure!(crdt == CrdtType::Loro, "unexpected room type");
    let permitted = authorize(store, &room_id, &auth).unwrap_or(None);
    let Some(permission) = permitted else {
        stream
            .send(&ProtocolMessage::JoinError {
                crdt: CrdtType::Loro,
                room_id,
                code: JoinErrorCode::AuthFailed,
                message: "Workspace approval required".to_owned(),
                receiver_version: None,
                app_code: None,
            })
            .await?;
        return Ok(());
    };

    let checkpoint = match store.load_room(&room_id) {
        Ok(checkpoint) => checkpoint,
        Err(_) => {
            stream
                .send(&ProtocolMessage::JoinError {
                    crdt: CrdtType::Loro,
                    room_id,
                    code: JoinErrorCode::AppError,
                    message: "Workspace storage unavailable".to_owned(),
                    receiver_version: None,
                    app_code: Some("storage_unavailable".to_owned()),
                })
                .await?;
            return Ok(());
        }
    };
    let local = checkpoint.document.oplog_vv();
    let Ok(remote) = VersionVector::decode(&version) else {
        stream
            .send(&ProtocolMessage::JoinError {
                crdt: CrdtType::Loro,
                room_id,
                code: JoinErrorCode::VersionUnknown,
                message: "Invalid document version".to_owned(),
                receiver_version: Some(local.encode()),
                app_code: None,
            })
            .await?;
        return Ok(());
    };
    stream
        .send(&ProtocolMessage::JoinResponseOk {
            crdt: CrdtType::Loro,
            room_id: room_id.clone(),
            permission,
            version: local.encode(),
            extra: None,
        })
        .await?;

    if !remote.includes_vv(&local) {
        let updates = checkpoint.document.export(ExportMode::updates(&remote))?;
        send_batch(&mut stream, &room_id, updates).await?;
    }

    if !local.includes_vv(&remote) && permission == Permission::Write {
        let (batch_id, updates) = receive_batch(&mut stream, &room_id).await?;
        let status = match import_batch(&room_id, &checkpoint.document, &updates) {
            Err(_) => UpdateStatusCode::InvalidUpdate,
            Ok(imported) => {
                let durable = store.persist_room(&room_id, &checkpoint);
                if durable.is_err()
                    || !checkpoint.document.oplog_vv().includes_vv(&remote)
                    || imported.pending.is_some()
                {
                    UpdateStatusCode::AppError
                } else {
                    UpdateStatusCode::Ok
                }
            }
        };
        stream
            .send(&ProtocolMessage::Ack {
                crdt: CrdtType::Loro,
                room_id: room_id.clone(),
                ref_id: batch_id,
                status,
            })
            .await?;
        if status != UpdateStatusCode::Ok {
            return Ok(());
        }
    }

    ensure!(
        matches!(
            next(&mut stream).await?,
            ProtocolMessage::Leave { crdt: CrdtType::Loro, room_id: left }
                if left == room_id
        ),
        "room leave required"
    );
    Ok(())
}

const FRAME_WINDOW: Duration = Duration::from_secs(30);

pub(crate) fn now() -> Result<u64> {
    Ok(SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs())
}

pub(crate) async fn next(stream: &mut PeerStream) -> Result<ProtocolMessage> {
    stream.receive().await?.context("peer closed the room")
}

fn import_batch(
    room: &str,
    document: &loro::LoroDoc,
    updates: &[Vec<u8>],
) -> Result<loro::ImportStatus> {
    let before = if room == CATALOG_ROOM {
        Some(Catalog::load(document)?)
    } else {
        None
    };
    let imported = document.import_batch(updates)?;
    if let Some(before) = before {
        before.validate_successor(&Catalog::load(document)?)?;
    }
    Ok(imported)
}

async fn send_batch(stream: &mut PeerStream, room: &str, data: Vec<u8>) -> Result<BatchId> {
    ensure!(
        data.len() <= MAX_BATCH_SIZE,
        "document update exceeds the batch limit"
    );
    let mut id = [0; 8];
    id.copy_from_slice(&Uuid::new_v4().as_bytes()[..8]);
    let batch_id = BatchId(id);
    if data.len() <= FRAGMENT_SIZE {
        stream
            .send(&ProtocolMessage::DocUpdate {
                crdt: CrdtType::Loro,
                room_id: room.to_owned(),
                updates: vec![data],
                batch_id,
            })
            .await?;
    } else {
        stream
            .send(&ProtocolMessage::DocUpdateFragmentHeader {
                crdt: CrdtType::Loro,
                room_id: room.to_owned(),
                batch_id,
                fragment_count: data.len().div_ceil(FRAGMENT_SIZE) as u64,
                total_size_bytes: data.len() as u64,
            })
            .await?;
        for (index, fragment) in data.chunks(FRAGMENT_SIZE).enumerate() {
            stream
                .send(&ProtocolMessage::DocUpdateFragment {
                    crdt: CrdtType::Loro,
                    room_id: room.to_owned(),
                    batch_id,
                    index: index as u64,
                    fragment: fragment.to_vec(),
                })
                .await?;
        }
    }
    Ok(batch_id)
}

async fn receive_batch(stream: &mut PeerStream, room: &str) -> Result<(BatchId, Vec<Vec<u8>>)> {
    timeout(BATCH_TIMEOUT, async {
        match next(stream).await? {
            ProtocolMessage::DocUpdate {
                crdt: CrdtType::Loro,
                room_id,
                updates,
                batch_id,
            } if room_id == room => Ok((batch_id, updates)),
            ProtocolMessage::DocUpdateFragmentHeader {
                crdt: CrdtType::Loro,
                room_id,
                batch_id,
                fragment_count,
                total_size_bytes,
            } if room_id == room => {
                let total = usize::try_from(total_size_bytes)?;
                ensure!(
                    total > 0 && total <= MAX_BATCH_SIZE,
                    "invalid fragment batch size"
                );
                ensure!((1..=64).contains(&fragment_count), "invalid fragment count");
                let mut data = Vec::with_capacity(total);
                for expected in 0..fragment_count {
                    let ProtocolMessage::DocUpdateFragment {
                        crdt: CrdtType::Loro,
                        room_id,
                        batch_id: received_id,
                        index,
                        fragment,
                    } = next(stream).await?
                    else {
                        bail!("expected an update fragment");
                    };
                    ensure!(
                        room_id == room && received_id == batch_id && index == expected,
                        "fragment does not match the batch"
                    );
                    ensure!(
                        !fragment.is_empty() && fragment.len() <= total - data.len(),
                        "invalid fragment length"
                    );
                    data.extend(fragment);
                }
                ensure!(data.len() == total, "fragment batch ended early");
                Ok((batch_id, vec![data]))
            }
            _ => bail!("expected a room update"),
        }
    })
    .await?
}

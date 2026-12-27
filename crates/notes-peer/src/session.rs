use std::time::Duration;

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
    transport::PeerStream,
    workspace::{
        ASSETS_ROOM, AssetsCatalog, CATALOG_ROOM, Catalog, SETTINGS_ROOM, SettingsCatalog,
    },
};

const FRAGMENT_SIZE: usize = 240 * 1024;
const MAX_BATCH_SIZE: usize = 8 * 1024 * 1024;
const BATCH_TIMEOUT: Duration = Duration::from_secs(30);
const APP_CODE_OUT_OF_SCOPE: &str = "out_of_scope";
const APP_CODE_ROOM_NOT_FOUND: &str = "room_not_found";
const APP_CODE_STORAGE_UNAVAILABLE: &str = "storage_unavailable";

pub(crate) enum RoomAccess {
    Allowed(Permission),
    OutOfScope,
    NotFound,
    Denied,
}

#[derive(Debug, thiserror::Error)]
pub(crate) enum RoomDeclined {
    #[error("room access denied")]
    AuthFailed,
    #[error("room outside peer path scope")]
    OutOfScope,
    #[error("room not found")]
    NotFound,
    #[error("room join declined ({code:?}, {app_code:?})")]
    Other {
        code: JoinErrorCode,
        app_code: Option<String>,
    },
}

pub(crate) async fn exchange(
    connection: &Connection,
    room: &str,
    auth: &[u8],
    confirm: bool,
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
    if let ProtocolMessage::JoinError {
        room_id,
        code,
        app_code,
        ..
    } = response
    {
        ensure!(room_id == room, "unexpected room response");
        let declined = match (code, app_code.as_deref()) {
            (JoinErrorCode::AuthFailed, _) => RoomDeclined::AuthFailed,
            (JoinErrorCode::AppError, Some(APP_CODE_OUT_OF_SCOPE)) => RoomDeclined::OutOfScope,
            (JoinErrorCode::AppError, Some(APP_CODE_ROOM_NOT_FOUND)) => RoomDeclined::NotFound,
            _ => RoomDeclined::Other { code, app_code },
        };
        return Err(declined.into());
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
    if confirm && checkpoint.confirmed_coverage.as_ref() != Some(&coverage) {
        checkpoint.confirmed_coverage = Some(coverage);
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

pub(crate) async fn begin_document_wave(
    connection: &Connection,
    room: &str,
    auth: &[u8],
) -> Result<bool> {
    document_wave_control(connection, room, auth).await
}

pub(crate) async fn finish_document_wave(
    connection: &Connection,
    room: &str,
    auth: &[u8],
) -> Result<()> {
    ensure!(
        document_wave_control(connection, room, auth).await?,
        "peer lost document wave support"
    );
    Ok(())
}

async fn document_wave_control(connection: &Connection, room: &str, auth: &[u8]) -> Result<bool> {
    let (send, recv) = connection.open_bi().await?;
    let mut stream = PeerStream::new(send, recv);
    stream
        .send(&ProtocolMessage::JoinRequest {
            crdt: CrdtType::Loro,
            room_id: room.to_owned(),
            auth: auth.to_vec(),
            version: Vec::new(),
        })
        .await?;
    match next(&mut stream).await? {
        ProtocolMessage::JoinResponseOk {
            crdt: CrdtType::Loro,
            room_id,
            ..
        } if room_id == room => {}
        ProtocolMessage::JoinError {
            room_id,
            code,
            app_code,
            ..
        } => {
            ensure!(room_id == room, "unexpected room response");
            let declined = match (code, app_code.as_deref()) {
                (JoinErrorCode::AuthFailed, _) => RoomDeclined::AuthFailed,
                (JoinErrorCode::AppError, Some(APP_CODE_OUT_OF_SCOPE)) => RoomDeclined::OutOfScope,
                (JoinErrorCode::AppError, Some(APP_CODE_ROOM_NOT_FOUND)) => return Ok(false),
                _ => RoomDeclined::Other { code, app_code },
            };
            return Err(declined.into());
        }
        _ => bail!("peer declined the document wave boundary"),
    }
    stream
        .send(&ProtocolMessage::Leave {
            crdt: CrdtType::Loro,
            room_id: room.to_owned(),
        })
        .await?;
    Ok(true)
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
    read_join(send, recv).await
}

pub(crate) async fn accept_next_join(connection: &Connection) -> Result<IncomingRoom> {
    let (send, recv) = connection.accept_bi().await?;
    read_join(send, recv).await
}

async fn read_join(
    send: iroh::endpoint::SendStream,
    recv: iroh::endpoint::RecvStream,
) -> Result<IncomingRoom> {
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

pub(crate) async fn acknowledge_document_wave(
    joined: IncomingRoom,
    authorized: bool,
) -> Result<()> {
    let IncomingRoom {
        mut stream,
        crdt,
        room_id,
        ..
    } = joined;
    ensure!(crdt == CrdtType::Loro, "unexpected room type");
    if !authorized {
        stream
            .send(&ProtocolMessage::JoinError {
                crdt: CrdtType::Loro,
                room_id,
                code: JoinErrorCode::AuthFailed,
                message: "Group membership required".to_owned(),
                receiver_version: None,
                app_code: None,
            })
            .await?;
        return Ok(());
    }
    stream
        .send(&ProtocolMessage::JoinResponseOk {
            crdt: CrdtType::Loro,
            room_id: room_id.clone(),
            permission: Permission::Read,
            version: Vec::new(),
            extra: None,
        })
        .await?;
    ensure!(
        matches!(
            next(&mut stream).await?,
            ProtocolMessage::Leave { crdt: CrdtType::Loro, room_id: left }
                if left == room_id
        ),
        "document wave leave required"
    );
    Ok(())
}

pub(crate) async fn receive_document<S: RoomStore>(
    joined: IncomingRoom,
    store: &mut S,
    authorize: impl FnOnce(&mut S, &str, &[u8]) -> Result<RoomAccess>,
) -> Result<()> {
    let IncomingRoom {
        mut stream,
        crdt,
        room_id,
        auth,
        version,
    } = joined;
    ensure!(crdt == CrdtType::Loro, "unexpected room type");
    let permission = match authorize(store, &room_id, &auth) {
        Ok(RoomAccess::Allowed(permission)) => permission,
        Ok(RoomAccess::OutOfScope) => {
            stream
                .send(&ProtocolMessage::JoinError {
                    crdt: CrdtType::Loro,
                    room_id,
                    code: JoinErrorCode::AppError,
                    message: "Room outside peer path scope".to_owned(),
                    receiver_version: None,
                    app_code: Some(APP_CODE_OUT_OF_SCOPE.to_owned()),
                })
                .await?;
            return Ok(());
        }
        Ok(RoomAccess::NotFound) => {
            stream
                .send(&ProtocolMessage::JoinError {
                    crdt: CrdtType::Loro,
                    room_id,
                    code: JoinErrorCode::AppError,
                    message: "Room not found".to_owned(),
                    receiver_version: None,
                    app_code: Some(APP_CODE_ROOM_NOT_FOUND.to_owned()),
                })
                .await?;
            return Ok(());
        }
        Ok(RoomAccess::Denied) => {
            stream
                .send(&ProtocolMessage::JoinError {
                    crdt: CrdtType::Loro,
                    room_id,
                    code: JoinErrorCode::AuthFailed,
                    message: "Group membership required".to_owned(),
                    receiver_version: None,
                    app_code: None,
                })
                .await?;
            return Ok(());
        }
        Err(_) => {
            stream
                .send(&ProtocolMessage::JoinError {
                    crdt: CrdtType::Loro,
                    room_id,
                    code: JoinErrorCode::AppError,
                    message: "Workspace storage unavailable".to_owned(),
                    receiver_version: None,
                    app_code: Some(APP_CODE_STORAGE_UNAVAILABLE.to_owned()),
                })
                .await?;
            return Ok(());
        }
    };

    let mut checkpoint = match store.load_room(&room_id) {
        Ok(checkpoint) => checkpoint,
        Err(_) => {
            stream
                .send(&ProtocolMessage::JoinError {
                    crdt: CrdtType::Loro,
                    room_id,
                    code: JoinErrorCode::AppError,
                    message: "Workspace storage unavailable".to_owned(),
                    receiver_version: None,
                    app_code: Some(APP_CODE_STORAGE_UNAVAILABLE.to_owned()),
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
                if room_id != crate::group::PEOPLE_ROOM {
                    checkpoint.confirmed_coverage = Some(remote.clone());
                }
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

pub(crate) async fn next(stream: &mut PeerStream) -> Result<ProtocolMessage> {
    stream.receive().await?.context("peer closed the room")
}

fn import_batch(
    room: &str,
    document: &loro::LoroDoc,
    updates: &[Vec<u8>],
) -> Result<loro::ImportStatus> {
    let before_people = if room == crate::group::PEOPLE_ROOM && !document.oplog_vv().is_empty() {
        Some(crate::group::People::load(document)?)
    } else {
        None
    };
    let before_catalog = if room == CATALOG_ROOM {
        Some(Catalog::load(document)?)
    } else {
        None
    };
    let before_assets = if room == ASSETS_ROOM {
        Some(AssetsCatalog::load(document)?)
    } else {
        None
    };
    let before_settings = if room == SETTINGS_ROOM {
        Some(SettingsCatalog::load(document)?)
    } else {
        None
    };
    let imported = document.import_batch(updates)?;
    if let Some(before) = before_people {
        before.validate_successor(&crate::group::People::load(document)?)?;
    }
    if let Some(before) = before_catalog {
        before.validate_successor(&Catalog::load(document)?)?;
    }
    if let Some(before) = before_assets {
        before.validate_successor(&AssetsCatalog::load(document)?)?;
    }
    if let Some(before) = before_settings {
        before.validate_successor(&SettingsCatalog::load(document)?)?;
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

#[cfg(test)]
mod tests;

use std::{
    collections::BTreeMap,
    sync::Mutex,
    time::{Duration, Instant},
};

use anyhow::{Result, ensure};
use iroh::{EndpointId, endpoint::Connection};
use loro::LoroValue;
use loro_internal::awareness::EphemeralStore;
use loro_protocol::{
    BatchId, CrdtType, JoinErrorCode, Permission, ProtocolMessage, UpdateStatusCode,
};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{
    session::{IncomingRoom, next},
    transport::PeerStream,
};

const KIND: CrdtType = CrdtType::LoroEphemeralStore;
const LEASE: Duration = Duration::from_secs(8);
const PRESENCE_LIMIT: usize = 1024;

#[derive(Clone, Deserialize, Serialize)]
struct Activity {
    session: Uuid,
    name: String,
    editing: bool,
    #[serde(default)]
    selection_start: Option<u32>,
    #[serde(default)]
    selection_end: Option<u32>,
}

#[derive(Clone, uniffi::Record)]
pub struct PeerPresence {
    pub endpoint: String,
    pub name: String,
    pub editing: bool,
    pub selection_start: Option<u32>,
    pub selection_end: Option<u32>,
}

#[derive(Default)]
pub(crate) struct Presence {
    state: Mutex<PresenceState>,
}

#[derive(Default)]
struct PresenceState {
    local: Option<(String, Activity)>,
    remote: BTreeMap<EndpointId, (Instant, Activity)>,
}

impl Presence {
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
        let session = state
            .local
            .as_ref()
            .filter(|(current, _)| Some(current) == room.as_ref())
            .map(|(_, activity)| activity.session)
            .unwrap_or_else(Uuid::new_v4);
        if state.local.as_ref().map(|(room, _)| room) != room.as_ref() {
            state.remote.clear();
        }
        let name: String = name
            .trim()
            .chars()
            .filter(|c| !c.is_control())
            .take(60)
            .collect();
        let (sel_start, sel_end) = match (selection_start, selection_end) {
            (Some(start), Some(end)) => (Some(start.min(end)), Some(start.max(end))),
            (Some(pos), None) => (Some(pos), Some(pos)),
            _ => (None, None),
        };
        state.local = room.map(|room| {
            (
                room,
                Activity {
                    session,
                    name: if name.is_empty() {
                        "Household member".into()
                    } else {
                        name
                    },
                    editing,
                    selection_start: sel_start,
                    selection_end: sel_end,
                },
            )
        });
    }

    pub fn local_room(&self) -> Option<String> {
        self.state
            .lock()
            .ok()?
            .local
            .as_ref()
            .map(|(room, _)| room.clone())
    }

    pub fn visible(&self) -> Vec<PeerPresence> {
        let Ok(mut state) = self.state.lock() else {
            return Vec::new();
        };
        state.remote.retain(|_, (time, _)| time.elapsed() < LEASE);
        state
            .remote
            .iter()
            .map(|(endpoint, (_, activity))| PeerPresence {
                endpoint: endpoint.to_string(),
                name: activity.name.clone(),
                editing: activity.editing,
                selection_start: activity.selection_start,
                selection_end: activity.selection_end,
            })
            .collect()
    }

    fn encode(&self, room: &str) -> Result<Vec<u8>> {
        let state = self
            .state
            .lock()
            .map_err(|_| anyhow::anyhow!("presence unavailable"))?;
        let ephemeral = EphemeralStore::new(8_000);
        if let Some((current, activity)) = &state.local
            && current == room
        {
            ephemeral.set("activity", LoroValue::from(serde_json::to_vec(activity)?));
        }
        Ok(ephemeral.encode_all())
    }

    fn import(&self, room: &str, endpoint: EndpointId, bytes: &[u8]) -> Result<()> {
        ensure!(
            bytes.len() <= PRESENCE_LIMIT,
            "presence update is too large"
        );
        let ephemeral = EphemeralStore::new(8_000);
        ephemeral
            .apply(bytes)
            .map_err(|error| anyhow::anyhow!("{error}"))?;
        let activity = match ephemeral.get("activity") {
            Some(LoroValue::Binary(bytes)) => {
                Some(serde_json::from_slice::<Activity>(bytes.as_slice())?)
            }
            None => None,
            _ => anyhow::bail!("invalid presence"),
        };
        let mut state = self
            .state
            .lock()
            .map_err(|_| anyhow::anyhow!("presence unavailable"))?;
        if state
            .local
            .as_ref()
            .is_some_and(|(current, _)| current == room)
        {
            if let Some(activity) = activity {
                ensure!(
                    !activity.name.is_empty()
                        && activity.name.chars().count() <= 60
                        && !activity.name.chars().any(|c| c.is_control()),
                    "invalid presence label"
                );
                state.remote.insert(endpoint, (Instant::now(), activity));
            } else {
                state.remote.remove(&endpoint);
            }
        }
        Ok(())
    }
}

pub(crate) async fn exchange(
    connection: &Connection,
    room: &str,
    proof: &[u8],
    presence: &Presence,
) -> Result<()> {
    let (send, recv) = connection.open_bi().await?;
    let mut stream = PeerStream::new(send, recv);
    stream
        .send(&ProtocolMessage::JoinRequest {
            crdt: KIND,
            room_id: room.to_owned(),
            auth: proof.to_vec(),
            version: Vec::new(),
        })
        .await?;
    ensure!(
        matches!(next(&mut stream).await?, ProtocolMessage::JoinResponseOk {
            crdt: KIND, room_id, permission: Permission::Write, .. } if room_id == room),
        "peer declined presence"
    );
    let (_, incoming) = read_update(&mut stream, room).await?;
    presence.import(room, connection.remote_id(), &incoming)?;
    let batch = send_update(&mut stream, room, presence.encode(room)?).await?;
    ensure!(
        matches!(next(&mut stream).await?, ProtocolMessage::Ack {
            crdt: KIND, room_id, ref_id, status: UpdateStatusCode::Ok } if room_id == room && ref_id == batch),
        "peer rejected presence"
    );
    stream
        .send(&ProtocolMessage::Leave {
            crdt: KIND,
            room_id: room.to_owned(),
        })
        .await
}

pub(crate) async fn receive(
    incoming: IncomingRoom,
    allowed: bool,
    peer: EndpointId,
    presence: &Presence,
) -> Result<()> {
    let IncomingRoom {
        mut stream,
        room_id,
        ..
    } = incoming;
    if !allowed {
        return stream
            .send(&ProtocolMessage::JoinError {
                crdt: KIND,
                room_id,
                code: JoinErrorCode::AuthFailed,
                message: "Workspace approval required".into(),
                receiver_version: None,
                app_code: None,
            })
            .await;
    }
    stream
        .send(&ProtocolMessage::JoinResponseOk {
            crdt: KIND,
            room_id: room_id.clone(),
            permission: Permission::Write,
            version: Vec::new(),
            extra: None,
        })
        .await?;
    send_update(&mut stream, &room_id, presence.encode(&room_id)?).await?;
    let (id, incoming) = read_update(&mut stream, &room_id).await?;
    let status = match presence.import(&room_id, peer, &incoming) {
        Ok(()) => UpdateStatusCode::Ok,
        Err(_) => UpdateStatusCode::InvalidUpdate,
    };
    stream
        .send(&ProtocolMessage::Ack {
            crdt: KIND,
            room_id: room_id.clone(),
            ref_id: id,
            status,
        })
        .await?;
    if status == UpdateStatusCode::Ok {
        ensure!(
            matches!(next(&mut stream).await?,
                ProtocolMessage::Leave { crdt: KIND, room_id: left } if left == room_id
            ),
            "presence leave required"
        );
    }
    Ok(())
}

async fn send_update(stream: &mut PeerStream, room: &str, update: Vec<u8>) -> Result<BatchId> {
    let mut id = [0; 8];
    id.copy_from_slice(&Uuid::new_v4().as_bytes()[..8]);
    let batch_id = BatchId(id);
    stream
        .send(&ProtocolMessage::DocUpdate {
            crdt: KIND,
            room_id: room.to_owned(),
            updates: vec![update],
            batch_id,
        })
        .await?;
    Ok(batch_id)
}

async fn read_update(stream: &mut PeerStream, room: &str) -> Result<(BatchId, Vec<u8>)> {
    let ProtocolMessage::DocUpdate {
        crdt: KIND,
        room_id,
        updates,
        batch_id,
    } = next(stream).await?
    else {
        anyhow::bail!("presence update required");
    };
    ensure!(
        room_id == room && updates.len() == 1,
        "invalid presence update"
    );
    Ok((
        batch_id,
        updates.into_iter().next().expect("checked update count"),
    ))
}

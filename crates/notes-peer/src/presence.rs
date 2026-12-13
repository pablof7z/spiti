use std::{
    collections::{BTreeMap, VecDeque},
    sync::Mutex,
    time::Duration,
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

const KIND: CrdtType = CrdtType::LoroEphemeralStore;
const PUSH: &[u8] = b"push/1";
const LEASE: Duration = Duration::from_secs(8);
// Each ordered stream frame has its own temporary codec store. The stream
// lease expires presence using local monotonic time, regardless of clock skew.
const FRAME_STORE_TIMEOUT: i64 = i64::MAX;
const HEARTBEAT: Duration = Duration::from_secs(2);
const UPDATE_INTERVAL: Duration = Duration::from_millis(16);
const PRESENCE_LIMIT: usize = 1024;
const MAX_IN_FLIGHT: usize = 8;

#[derive(Clone, Deserialize, PartialEq, Serialize)]
pub(crate) struct Activity {
    session: Uuid,
    name: String,
    editing: bool,
    #[serde(default)]
    selection_start: Option<u32>,
    #[serde(default)]
    selection_end: Option<u32>,
}

#[derive(Clone, PartialEq, uniffi::Record)]
pub struct PeerPresence {
    pub endpoint: String,
    pub name: String,
    pub editing: bool,
    pub selection_start: Option<u32>,
    pub selection_end: Option<u32>,
}

pub(crate) struct Presence {
    local: watch::Sender<Option<(String, Activity)>>,
    remote: Mutex<BTreeMap<EndpointId, Remote>>,
    visible: watch::Sender<(u64, Vec<PeerPresence>)>,
}

struct Remote {
    room: String,
    activity: Option<Activity>,
}

impl Default for Presence {
    fn default() -> Self {
        Self {
            local: watch::Sender::new(None),
            remote: Mutex::default(),
            visible: watch::Sender::new((0, Vec::new())),
        }
    }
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
        let Ok(remote) = self.remote.lock() else {
            return;
        };
        let session = self
            .local
            .borrow()
            .as_ref()
            .filter(|(current, _)| Some(current) == room.as_ref())
            .map(|(_, activity)| activity.session)
            .unwrap_or_else(Uuid::new_v4);
        let name: String = name
            .trim()
            .chars()
            .filter(|c| !c.is_control())
            .take(60)
            .collect();
        let (selection_start, selection_end) = selection(selection_start, selection_end);
        let update = room.map(|room| {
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
                    selection_start,
                    selection_end,
                },
            )
        });
        self.local.send_if_modified(|local| {
            if *local == update {
                return false;
            }
            *local = update;
            true
        });
        self.publish(&remote);
    }

    pub fn select(&self, start: Option<u32>, end: Option<u32>) {
        let selection = selection(start, end);
        self.local.send_if_modified(|local| {
            let Some((_, activity)) = local else {
                return false;
            };
            if selection == (activity.selection_start, activity.selection_end) {
                return false;
            }
            (activity.selection_start, activity.selection_end) = selection;
            true
        });
    }

    pub fn local(&self) -> watch::Receiver<Option<(String, Activity)>> {
        self.local.subscribe()
    }

    pub fn visible(&self) -> Vec<PeerPresence> {
        self.visible.borrow().1.clone()
    }

    pub async fn changed(&self, after: u64) -> u64 {
        let mut visible = self.visible.subscribe();
        visible
            .wait_for(|(revision, _)| *revision != after)
            .await
            .expect("presence owns the sender")
            .0
    }

    pub fn interrupt_wait(&self) {
        self.visible
            .send_modify(|(revision, _)| *revision = revision.wrapping_add(1));
    }

    fn publish(&self, remote: &BTreeMap<EndpointId, Remote>) {
        let local = self.local.borrow();
        let peers = remote
            .iter()
            .filter_map(|(endpoint, peer)| {
                let (room, _) = local.as_ref()?;
                let activity = peer.activity.as_ref()?;
                (room == &peer.room).then(|| PeerPresence {
                    endpoint: endpoint.to_string(),
                    name: activity.name.clone(),
                    editing: activity.editing,
                    selection_start: activity.selection_start,
                    selection_end: activity.selection_end,
                })
            })
            .collect::<Vec<_>>();
        self.visible.send_if_modified(|(revision, visible)| {
            if *visible == peers {
                return false;
            }
            *revision = revision.wrapping_add(1);
            *visible = peers;
            true
        });
    }

    fn register(&self, peer: EndpointId, room: &str) -> Result<Subscription<'_>> {
        let mut remote = self
            .remote
            .lock()
            .map_err(|_| anyhow::anyhow!("presence unavailable"))?;
        ensure!(
            !remote.contains_key(&peer),
            "peer already has a presence session"
        );
        remote.insert(
            peer,
            Remote {
                room: room.into(),
                activity: None,
            },
        );
        Ok(Subscription {
            presence: self,
            peer,
        })
    }
}

fn selection(start: Option<u32>, end: Option<u32>) -> (Option<u32>, Option<u32>) {
    match (start, end) {
        (Some(start), Some(end)) => (Some(start.min(end)), Some(start.max(end))),
        (Some(position), None) => (Some(position), Some(position)),
        _ => (None, None),
    }
}

struct Subscription<'a> {
    presence: &'a Presence,
    peer: EndpointId,
}

impl Subscription<'_> {
    fn update(&self, activity: Option<Activity>) -> Result<()> {
        let mut remote = self
            .presence
            .remote
            .lock()
            .map_err(|_| anyhow::anyhow!("presence unavailable"))?;
        remote
            .get_mut(&self.peer)
            .expect("registered subscription")
            .activity = activity;
        self.presence.publish(&remote);
        Ok(())
    }
}

impl Drop for Subscription<'_> {
    fn drop(&mut self) {
        if let Ok(mut remote) = self.presence.remote.lock() {
            remote.remove(&self.peer);
            self.presence.publish(&remote);
        }
    }
}

pub(crate) async fn request(
    connection: &Connection,
    room: &str,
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
            room_id: room.into(),
            auth: proof.to_vec(),
            version: PUSH.to_vec(),
        })
        .await?;
    ensure!(
        matches!(next(&mut stream).await?, ProtocolMessage::JoinResponseOk {
            crdt: KIND, room_id, permission: Permission::Write, extra: Some(extra), .. }
            if room_id == room && extra == PUSH),
        "peer declined live presence"
    );
    let subscription = presence.register(connection.remote_id(), room)?;
    exchange(
        &mut stream,
        room,
        true,
        &subscription,
        access_changed,
        allowed,
    )
    .await
}

pub(crate) async fn receive(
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
    if version != PUSH || !allowed() {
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
    let subscription = presence.register(peer, &room_id)?;
    stream
        .send(&ProtocolMessage::JoinResponseOk {
            crdt: KIND,
            room_id: room_id.clone(),
            permission: Permission::Write,
            version: Vec::new(),
            extra: Some(PUSH.to_vec()),
        })
        .await?;
    exchange(
        &mut stream,
        &room_id,
        false,
        &subscription,
        access_changed,
        allowed,
    )
    .await
}

async fn exchange(
    stream: &mut PeerStream,
    room: &str,
    requester: bool,
    subscription: &Subscription<'_>,
    mut access_changed: watch::Receiver<()>,
    allowed: impl Fn() -> bool,
) -> Result<()> {
    let mut local = subscription.presence.local();
    let mut heartbeat = interval_at(Instant::now() + HEARTBEAT, HEARTBEAT);
    heartbeat.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    let mut expires = Instant::now() + LEASE;
    let mut outstanding = VecDeque::new();
    let mut sent = None;
    let mut refresh = true;
    let mut next_send = Instant::now();
    let mut is_allowed = allowed();
    ensure!(is_allowed, "presence approval required");
    loop {
        let activity = local
            .borrow_and_update()
            .as_ref()
            .filter(|(current, _)| current == room)
            .map(|(_, activity)| activity.clone());
        if requester && activity.is_none() {
            stream
                .send(&ProtocolMessage::Leave {
                    crdt: KIND,
                    room_id: room.into(),
                })
                .await?;
            stream.finish()?;
            return Ok(());
        }
        let mut pending = (refresh || activity != sent) && outstanding.len() < MAX_IN_FLIGHT;
        if pending && Instant::now() >= next_send {
            ensure!(is_allowed, "presence approval required");
            let batch = send_update(stream, room, activity.as_ref()).await?;
            if requester {
                outstanding.push_back(batch);
            }
            sent = activity;
            refresh = false;
            pending = false;
            next_send = Instant::now() + UPDATE_INTERVAL;
        }
        tokio::select! {
            _ = sleep_until(next_send), if pending => {},
            _ = sleep_until(expires) => bail!("presence lease expired"),
            result = local.changed() => result?,
            result = access_changed.changed() => {
                result?;
                is_allowed = allowed();
                ensure!(is_allowed, "presence approval required");
            }
            _ = heartbeat.tick() => refresh = true,
            message = next(stream) => {
                match message? {
                    ProtocolMessage::DocUpdate { crdt: KIND, room_id, mut updates, batch_id }
                        if room_id == room && updates.len() == 1 => {
                        ensure!(is_allowed, "presence approval required");
                        let update = decode(&updates.pop().expect("checked update count"));
                        let status = if update.is_ok() { UpdateStatusCode::Ok } else { UpdateStatusCode::InvalidUpdate };
                        if let Ok(activity) = &update { subscription.update(activity.clone())?; }
                        if !requester {
                            stream.send(&ProtocolMessage::Ack {
                                crdt: KIND, room_id, ref_id: batch_id, status,
                            }).await?;
                        }
                        update?;
                        expires = Instant::now() + LEASE;
                    }
                    ProtocolMessage::Ack { crdt: KIND, room_id, ref_id, status: UpdateStatusCode::Ok }
                        if requester && room_id == room && outstanding.front() == Some(&ref_id) => {
                        outstanding.pop_front();
                    }
                    ProtocolMessage::Leave { crdt: KIND, room_id }
                        if !requester && room_id == room => return Ok(()),
                    _ => bail!("unexpected presence message"),
                }
            }
        }
    }
}

async fn send_update(
    stream: &mut PeerStream,
    room: &str,
    activity: Option<&Activity>,
) -> Result<BatchId> {
    let ephemeral = EphemeralStore::new(FRAME_STORE_TIMEOUT);
    if let Some(activity) = activity {
        ephemeral.set("activity", LoroValue::from(serde_json::to_vec(activity)?));
    }
    let mut id = [0; 8];
    id.copy_from_slice(&Uuid::new_v4().as_bytes()[..8]);
    let batch_id = BatchId(id);
    stream
        .send(&ProtocolMessage::DocUpdate {
            crdt: KIND,
            room_id: room.into(),
            updates: vec![ephemeral.encode_all()],
            batch_id,
        })
        .await?;
    Ok(batch_id)
}

fn decode(bytes: &[u8]) -> Result<Option<Activity>> {
    ensure!(
        bytes.len() <= PRESENCE_LIMIT,
        "presence update is too large"
    );
    let ephemeral = EphemeralStore::new(FRAME_STORE_TIMEOUT);
    ephemeral
        .apply(bytes)
        .map_err(|error| anyhow::anyhow!("{error}"))?;
    match ephemeral.get("activity") {
        Some(LoroValue::Binary(bytes)) => {
            let activity: Activity = serde_json::from_slice(bytes.as_slice())?;
            ensure!(
                !activity.name.is_empty()
                    && activity.name.chars().count() <= 60
                    && !activity.name.chars().any(|c| c.is_control()),
                "invalid presence label"
            );
            Ok(Some(activity))
        }
        None => Ok(None),
        _ => bail!("invalid presence"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn presence_frames_are_independent_of_the_senders_wall_clock() -> Result<()> {
        // The serialized Loro entry carries the sender's clock in milliseconds.
        #[derive(Serialize)]
        struct Entry {
            key: &'static str,
            value: Option<LoroValue>,
            timestamp: i64,
        }

        let activity = Activity {
            session: Uuid::nil(),
            name: "Editor".into(),
            editing: true,
            selection_start: Some(12),
            selection_end: Some(12),
        };
        let entry = Entry {
            key: "activity",
            value: Some(LoroValue::from(serde_json::to_vec(&activity)?)),
            timestamp: 0,
        };
        let frame = postcard::to_allocvec(&vec![entry])?;

        assert!(decode(&frame)? == Some(activity));
        Ok(())
    }
}

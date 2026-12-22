//! Direct ephemeral Iroh device-to-device pairing across joined groups.

use std::{
    collections::{BTreeSet, HashMap},
    net::SocketAddr,
    path::Path,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use bytes::Bytes;
use futures_util::{SinkExt, StreamExt, stream::FuturesUnordered};
use iroh::{
    Endpoint, EndpointAddr, EndpointId, RelayUrl, SecretKey, Watcher, endpoint::default_relay_mode,
};
use serde::{Deserialize, Serialize};
use tokio::{sync::watch, task::JoinSet, time::timeout};
use tokio_util::codec::{FramedRead, FramedWrite, LengthDelimitedCodec};
use uuid::Uuid;

use crate::{
    checkpoint::CheckpointStore,
    ffi::{LocalNotes, WorkspaceError},
    group::{self, Group, MAX_AVATAR_BYTES, PEOPLE_ROOM, People},
    path_scope::PathScope,
    transport::{PAIRING_ALPN, PeerNetwork},
};

const PAIRING_PROTOCOL_VERSION: u32 = 2;
const MAX_PAIRING_TOKEN: usize = 512;
const MAX_NOSTR_LINK_PAYLOAD: usize = 16 * 1024;
const MAX_PAIRING_FRAME: usize = 16 * 1024 * 1024;
const PAIRING_RELAY_READY_TIMEOUT: Duration = Duration::from_secs(5);
const PAIRING_IO_TIMEOUT: Duration = Duration::from_secs(30);
const PAIRING_SELECTION_TIMEOUT: Duration = Duration::from_secs(120);
const MAX_CONCURRENT_PAIRING_ATTEMPTS: usize = 16;
const ENDPOINT_KEY: &str = "endpoint_key";
pub const NOSTR_INVITE_ALPN: &[u8] = b"household/nostr-invite/1";

/// Endpoint address hint bundled inside Nostr link and invite QR payloads so dialing works
/// both over public Iroh relays and in local/loopback fixtures.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct NostrEndpointHint {
    pub endpoint_id: EndpointId,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relay: Option<RelayUrl>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub loopback: Option<SocketAddr>,
}

impl NostrEndpointHint {
    pub fn to_endpoint_addr(&self) -> EndpointAddr {
        let mut addr = EndpointAddr::new(self.endpoint_id);
        if let Some(local) = self.loopback {
            addr = addr.with_ip_addr(local);
        } else if let Some(relay) = &self.relay {
            addr = addr.with_relay_url(relay.clone());
        }
        addr
    }
}

/// Group entry inside a single-QR device-linking payload (`{ nsec, groups }`).
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct NostrLinkGroup {
    pub group_id: Uuid,
    pub group_name: String,
    pub contact_endpoints: Vec<NostrEndpointHint>,
}

/// Single-QR / copy-paste payload for linking Device B to Device A (`{ nsec, groups }`).
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct NostrLinkPayload {
    pub nsec: String,
    pub groups: Vec<NostrLinkGroup>,
}

impl NostrLinkPayload {
    pub fn encode(&self) -> Result<String> {
        let _ = crate::nostr_identity::NostrKeypair::from_nsec(&self.nsec)?;
        let encoded = URL_SAFE_NO_PAD.encode(serde_json::to_vec(self)?);
        ensure!(
            encoded.len() <= MAX_NOSTR_LINK_PAYLOAD,
            "nostr link payload too long"
        );
        Ok(encoded)
    }

    pub fn decode(raw: &str) -> Result<Self> {
        ensure!(
            raw.len() <= MAX_NOSTR_LINK_PAYLOAD,
            "nostr link payload too long"
        );
        let payload: Self = serde_json::from_slice(&URL_SAFE_NO_PAD.decode(raw.trim())?)?;
        let _ = crate::nostr_identity::NostrKeypair::from_nsec(&payload.nsec)?;
        Ok(payload)
    }
}

/// QR payload displayed by an invitee on their "Show my QR" screen.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct NostrInviteQr {
    pub npub: String,
    pub inbox_endpoint_id: EndpointId,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relay: Option<RelayUrl>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub loopback: Option<SocketAddr>,
}

impl NostrInviteQr {
    pub fn encode(&self) -> Result<String> {
        ensure!(
            crate::nostr_identity::is_valid_npub(&self.npub),
            "invalid npub in invite qr"
        );
        let encoded = URL_SAFE_NO_PAD.encode(serde_json::to_vec(self)?);
        ensure!(encoded.len() <= 1024, "nostr invite qr too long");
        Ok(encoded)
    }

    pub fn decode(raw: &str) -> Result<Self> {
        ensure!(raw.len() <= 1024, "nostr invite qr too long");
        let qr: Self = serde_json::from_slice(&URL_SAFE_NO_PAD.decode(raw.trim())?)?;
        ensure!(
            crate::nostr_identity::is_valid_npub(&qr.npub),
            "invalid npub in invite qr"
        );
        Ok(qr)
    }

    pub fn inbox_addr(&self) -> EndpointAddr {
        NostrEndpointHint {
            endpoint_id: self.inbox_endpoint_id,
            relay: self.relay.clone(),
            loopback: self.loopback,
        }
        .to_endpoint_addr()
    }
}

/// Bootstrap payload pushed by the inviter to the invitee's temporary `NostrInviteInbox`.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct NostrGroupBootstrap {
    pub group_id: Uuid,
    pub group_name: String,
    pub inviter_npub: String,
    pub contact_endpoints: Vec<NostrEndpointHint>,
}

/// Temporary Iroh listener opened ONLY while the invitee's "Show my QR" screen is visible.
/// Receives one `NostrGroupBootstrap` push and closes automatically on drop.
pub struct NostrInviteInbox {
    endpoint: Endpoint,
    qr: NostrInviteQr,
}

impl NostrInviteInbox {
    pub async fn open(npub: &str, local_fixture: bool) -> Result<Self> {
        let canonical = crate::nostr_identity::normalize_npub(npub).context("invalid npub")?;
        let key = SecretKey::generate();
        let net = if local_fixture {
            PeerNetwork::Loopback
        } else {
            PeerNetwork::Public
        };
        let endpoint = net.bind_with_alpn(key, 0, NOSTR_INVITE_ALPN).await?;
        let mut relay = None;
        let mut loopback = None;
        if local_fixture {
            loopback = endpoint
                .bound_sockets()
                .into_iter()
                .find(|s| s.ip().is_loopback());
        } else {
            let _ = timeout(PAIRING_RELAY_READY_TIMEOUT, endpoint.online()).await;
            relay = endpoint.addr().relay_urls().next().cloned();
        }
        let qr = NostrInviteQr {
            npub: canonical,
            inbox_endpoint_id: endpoint.id(),
            relay,
            loopback,
        };
        Ok(Self { endpoint, qr })
    }

    pub fn qr(&self) -> &NostrInviteQr {
        &self.qr
    }

    pub fn qr_token(&self) -> Result<String> {
        self.qr.encode()
    }

    /// Waits for one inviter to push a `NostrGroupBootstrap` payload over `NOSTR_INVITE_ALPN`.
    pub async fn receive_invite(&self, wait_timeout: Duration) -> Result<NostrGroupBootstrap> {
        let incoming = timeout(wait_timeout, self.endpoint.accept())
            .await
            .context("timed out waiting for invite push")?
            .context("invite inbox closed")?;
        let conn = incoming.await?;
        let (mut send, recv) = conn.accept_bi().await?;
        let mut framed = FramedRead::new(
            recv,
            LengthDelimitedCodec::builder()
                .max_frame_length(64 * 1024)
                .new_codec(),
        );
        let bytes = timeout(PAIRING_IO_TIMEOUT, framed.next())
            .await
            .context("timed out reading invite bootstrap")?
            .context("invite stream closed")??;
        let bootstrap: NostrGroupBootstrap = serde_json::from_slice(&bytes)?;
        let _ = send.write_all(b"OK").await;
        let _ = send.finish();
        Ok(bootstrap)
    }

    pub async fn close(self) {
        self.endpoint.close().await;
    }
}

/// Pushes a `NostrGroupBootstrap` payload to an invitee's open `NostrInviteInbox`.
pub async fn push_nostr_group_invite(
    qr: &NostrInviteQr,
    bootstrap: &NostrGroupBootstrap,
    local_fixture: bool,
) -> Result<()> {
    let key = SecretKey::generate();
    let net = if local_fixture {
        PeerNetwork::Loopback
    } else {
        PeerNetwork::Public
    };
    let endpoint = net.bind_with_alpns(key, 0, &[]).await?;
    let conn = timeout(
        Duration::from_secs(10),
        endpoint.connect(qr.inbox_addr(), NOSTR_INVITE_ALPN),
    )
    .await??;
    let (send, mut recv) = conn.open_bi().await?;
    let mut framed = FramedWrite::new(
        send,
        LengthDelimitedCodec::builder()
            .max_frame_length(64 * 1024)
            .new_codec(),
    );
    let bytes = serde_json::to_vec(bootstrap)?;
    timeout(PAIRING_IO_TIMEOUT, framed.send(Bytes::from(bytes))).await??;
    let mut ack = [0u8; 2];
    let _ = timeout(Duration::from_secs(5), recv.read_exact(&mut ack)).await;
    endpoint.close().await;
    Ok(())
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct PairingInvite {
    pub endpoint: EndpointId,
    pub token: [u8; 32],
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub loopback: Option<SocketAddr>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    relay: Option<RelayUrl>,
}

impl PairingInvite {
    pub fn encode(&self) -> Result<String> {
        let encoded = URL_SAFE_NO_PAD.encode(serde_json::to_vec(self)?);
        ensure!(encoded.len() <= MAX_PAIRING_TOKEN, "pairing token too long");
        Ok(encoded)
    }

    pub fn decode(raw: &str) -> Result<Self> {
        ensure!(raw.len() <= MAX_PAIRING_TOKEN, "pairing token too long");
        let mut invite: Self = serde_json::from_slice(&URL_SAFE_NO_PAD.decode(raw)?)?;
        ensure!(
            invite
                .loopback
                .is_none_or(|addr| addr.ip().is_loopback() && addr.port() != 0),
            "invalid pairing loopback address"
        );
        invite.relay = invite
            .relay
            .filter(|url| default_relay_mode().relay_map().contains(url));
        Ok(invite)
    }

    pub fn addr(&self) -> EndpointAddr {
        let mut addr = EndpointAddr::new(self.endpoint);
        if let Some(local) = self.loopback {
            addr = addr.with_ip_addr(local);
        } else if let Some(relay) = &self.relay {
            addr = addr.with_relay_url(relay.clone());
        }
        addr
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct PairRequest {
    version: u32,
    token: [u8; 32],
    device_id: Uuid,
    device_name: String,
    device_class: Option<String>,
    existing_group_ids: Vec<Uuid>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct WireGroupPreview {
    group_id: Uuid,
    group_name: String,
    is_active: bool,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct PairOffer {
    version: u32,
    display_name: String,
    avatar: Option<Vec<u8>>,
    previews: Vec<WireGroupPreview>,
    skipped_group_ids: Vec<Uuid>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct GroupSelection {
    group_id: Uuid,
    #[serde(default)]
    path_scope: PathScope,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct PairCommitRequest {
    selections: Vec<GroupSelection>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub(crate) struct PairedGroupBundle {
    pub(crate) group_id: Uuid,
    pub(crate) group_name: String,
    pub(crate) secret_key: [u8; 32],
    pub(crate) people_snapshot: Vec<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) local_route: Option<(EndpointId, SocketAddr)>,
    pub(crate) is_active: bool,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct PairCommitAck {
    groups: Vec<PairedGroupBundle>,
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct PairedGroupPreview {
    pub group_id: String,
    pub group_name: String,
    pub is_active: bool,
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct GroupPairingSelection {
    pub group_id: String,
    pub path_scope: Vec<String>,
}

#[derive(Clone, Debug, uniffi::Record)]
pub struct PairedGroupResult {
    pub group_id: String,
    pub group_name: String,
    pub secret_key: Vec<u8>,
    pub people_snapshot: Vec<u8>,
    pub is_active: bool,
}

#[derive(Clone, Debug, uniffi::Record)]
pub struct PairingTransferResult {
    pub display_name: String,
    pub avatar: Option<Vec<u8>>,
    pub groups: Vec<PairedGroupResult>,
    pub skipped_group_ids: Vec<String>,
}

fn constant_time_eq(a: &[u8; 32], b: &[u8; 32]) -> bool {
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

fn random_token() -> [u8; 32] {
    SecretKey::generate().to_bytes()
}

fn network(local_fixture: bool) -> PeerNetwork {
    if local_fixture {
        PeerNetwork::Loopback
    } else {
        PeerNetwork::Public
    }
}

static PAIRED_LOCAL_ROUTES: OnceLock<Mutex<HashMap<EndpointId, (EndpointId, SocketAddr)>>> =
    OnceLock::new();

fn stash_paired_local_route(paired_endpoint: EndpointId, route: (EndpointId, SocketAddr)) {
    if let Ok(mut map) = PAIRED_LOCAL_ROUTES.get_or_init(Default::default).lock() {
        if map.len() >= 64 {
            map.clear();
        }
        map.insert(paired_endpoint, route);
    }
}

pub(crate) fn take_paired_local_route(
    paired_endpoint: &EndpointId,
) -> Option<(EndpointId, SocketAddr)> {
    PAIRED_LOCAL_ROUTES
        .get_or_init(Default::default)
        .lock()
        .ok()
        .and_then(|mut map| map.remove(paired_endpoint))
}

pub(crate) fn read_pairing_group_preview(
    store: &CheckpointStore,
    issuer: EndpointId,
) -> Result<Option<Group>> {
    if !store.contains(PEOPLE_ROOM)? {
        return Ok(None);
    }
    let roster = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    if !roster.is_active_peer(&issuer) {
        return Ok(None);
    }
    Ok(Some(roster.group))
}

fn read_store_endpoint_id(store: &CheckpointStore) -> Result<Option<EndpointId>> {
    let Some(bytes) = store.setting(ENDPOINT_KEY)? else {
        return Ok(None);
    };
    let arr: [u8; 32] = bytes
        .try_into()
        .map_err(|_| anyhow::anyhow!("invalid endpoint key"))?;
    Ok(Some(SecretKey::from_bytes(&arr).public()))
}

struct PairingHostConfig {
    secret_token: [u8; 32],
    active_group: Option<Arc<LocalNotes>>,
    inactive_state_paths: Vec<String>,
    display_name: String,
    avatar: Option<Vec<u8>>,
    local_fixture: bool,
}

#[derive(Clone)]
enum OfferedTarget {
    Active,
    Inactive(String),
}

#[derive(uniffi::Object)]
pub struct DevicePairingHost {
    token_string: String,
    endpoint: Mutex<Option<Endpoint>>,
    cancel_tx: watch::Sender<bool>,
    config: Arc<PairingHostConfig>,
}

enum PairingAttemptError {
    Client,
    Host(WorkspaceError),
}

#[uniffi::export(async_runtime = "tokio")]
impl DevicePairingHost {
    #[uniffi::constructor]
    pub async fn start(
        active_group: Option<Arc<LocalNotes>>,
        inactive_state_paths: Vec<String>,
        display_name: String,
        avatar: Option<Vec<u8>>,
        local_fixture: bool,
    ) -> Result<Arc<Self>, WorkspaceError> {
        if let Some(bytes) = &avatar
            && (bytes.is_empty() || bytes.len() > MAX_AVATAR_BYTES)
        {
            return Err(WorkspaceError::Save);
        }
        let ephemeral_key = SecretKey::generate();
        let endpoint = network(local_fixture)
            .bind_with_alpn(ephemeral_key.clone(), 0, PAIRING_ALPN)
            .await
            .map_err(|_| WorkspaceError::Unavailable)?;
        let loopback = if local_fixture {
            endpoint
                .addr()
                .ip_addrs()
                .find(|addr| addr.ip().is_loopback())
                .copied()
        } else {
            None
        };
        let relay = if local_fixture {
            None
        } else {
            // The one-use endpoint may still be missing from public address lookup.
            let _ = timeout(PAIRING_RELAY_READY_TIMEOUT, endpoint.online()).await;
            endpoint
                .home_relay_status()
                .get()
                .into_iter()
                .find(|relay| relay.is_connected())
                .map(|relay| relay.url().clone())
        };
        let secret_token = random_token();
        let invite = PairingInvite {
            endpoint: ephemeral_key.public(),
            token: secret_token,
            loopback,
            relay,
        };
        let token_string = invite.encode().map_err(|_| WorkspaceError::Save)?;
        let (cancel_tx, _) = watch::channel(false);
        Ok(Arc::new(Self {
            token_string,
            endpoint: Mutex::new(Some(endpoint)),
            cancel_tx,
            config: Arc::new(PairingHostConfig {
                secret_token,
                active_group,
                inactive_state_paths,
                display_name,
                avatar,
                local_fixture,
            }),
        }))
    }

    pub fn pairing_token(&self) -> String {
        self.token_string.clone()
    }

    pub fn cancel(&self) {
        let _ = self.cancel_tx.send_replace(true);
    }

    /// Waits for a single authenticated device to complete preview-then-commit pairing,
    /// commits credentials only for the selected groups, and closes the ephemeral pairing
    /// endpoint. Returns the paired device's human-readable name.
    pub async fn wait_for_pairing(&self) -> Result<String, WorkspaceError> {
        let endpoint = {
            let mut guard = self
                .endpoint
                .lock()
                .map_err(|_| WorkspaceError::Unavailable)?;
            guard.take().ok_or(WorkspaceError::Unavailable)?
        };
        let mut cancel_rx = self.cancel_tx.subscribe();
        let commit_claimed = Arc::new(AtomicBool::new(false));
        let mut tasks = JoinSet::new();

        let outcome = loop {
            if *cancel_rx.borrow() {
                break Err(WorkspaceError::Unavailable);
            }
            tokio::select! {
                changed = cancel_rx.changed() => {
                    let _ = changed;
                    if *cancel_rx.borrow() {
                        break Err(WorkspaceError::Unavailable);
                    }
                }
                incoming = endpoint.accept(), if tasks.len() < MAX_CONCURRENT_PAIRING_ATTEMPTS => {
                    match incoming {
                        Some(inc) => {
                            let config = self.config.clone();
                            let commit_claimed = commit_claimed.clone();
                            let task_cancel_rx = self.cancel_tx.subscribe();
                            tasks.spawn(async move {
                                let conn = timeout(PAIRING_IO_TIMEOUT, inc)
                                    .await
                                    .map_err(|_| PairingAttemptError::Client)?
                                    .map_err(|_| PairingAttemptError::Client)?;
                                handle_connection(config, commit_claimed, task_cancel_rx, conn)
                                    .await
                            });
                        }
                        None => break Err(WorkspaceError::Unavailable),
                    }
                }
                Some(joined) = tasks.join_next(), if !tasks.is_empty() => {
                    match joined {
                        Ok(Ok(device_name)) => break Ok(device_name),
                        Ok(Err(PairingAttemptError::Client)) => {
                            // Reject unauthenticated/malformed/dropped/loser client attempts
                            // and keep waiting until a valid device commits or host cancels.
                        }
                        Ok(Err(PairingAttemptError::Host(err))) => {
                            // Surface local storage or inactive-group errors instead of swallowing them.
                            break Err(err);
                        }
                        Err(_) => break Err(WorkspaceError::Unavailable),
                    }
                }
            }
        };

        tasks.abort_all();
        while tasks.join_next().await.is_some() {}
        let _ = timeout(Duration::from_secs(2), endpoint.close()).await;
        outcome
    }
}

async fn handle_connection(
    config: Arc<PairingHostConfig>,
    commit_claimed: Arc<AtomicBool>,
    cancel_rx: watch::Receiver<bool>,
    conn: iroh::endpoint::Connection,
) -> std::result::Result<String, PairingAttemptError> {
    let (send, recv) = timeout(PAIRING_IO_TIMEOUT, conn.accept_bi())
        .await
        .map_err(|_| PairingAttemptError::Client)?
        .map_err(|_| PairingAttemptError::Client)?;
    let codec = LengthDelimitedCodec::builder()
        .max_frame_length(MAX_PAIRING_FRAME)
        .new_codec();
    let mut reader = FramedRead::new(recv, codec.clone());
    let mut writer = FramedWrite::new(send, codec);

    // Phase 1: Receive PairRequest and send read-only PairOffer (no Loro mutation, no keys minted).
    let raw = timeout(PAIRING_IO_TIMEOUT, reader.next())
        .await
        .map_err(|_| PairingAttemptError::Client)?
        .ok_or(PairingAttemptError::Client)?
        .map_err(|_| PairingAttemptError::Client)?;
    let req: PairRequest = serde_json::from_slice(&raw).map_err(|_| PairingAttemptError::Client)?;
    if req.version != PAIRING_PROTOCOL_VERSION {
        return Err(PairingAttemptError::Client);
    }
    if !constant_time_eq(&req.token, &config.secret_token) {
        return Err(PairingAttemptError::Client);
    }
    let clean_name = group::label(&req.device_name)
        .map_err(|_| PairingAttemptError::Client)?
        .to_owned();
    let clean_class = req
        .device_class
        .as_deref()
        .map(str::trim)
        .filter(|v| !v.is_empty())
        .map(|v| group::label(v).map(str::to_owned))
        .transpose()
        .map_err(|_| PairingAttemptError::Client)?;
    let existing: BTreeSet<Uuid> = req.existing_group_ids.into_iter().collect();

    let mut previews = Vec::new();
    let mut skipped = Vec::new();
    let mut seen_groups = BTreeSet::new();
    let mut offered_targets: HashMap<Uuid, OfferedTarget> = HashMap::new();

    if let Some(active) = &config.active_group
        && let Some(group) = active
            .pairing_group_preview()
            .map_err(|_| PairingAttemptError::Host(WorkspaceError::Save))?
        && seen_groups.insert(group.id)
    {
        if existing.contains(&group.id) {
            skipped.push(group.id);
        } else {
            offered_targets.insert(group.id, OfferedTarget::Active);
            previews.push(WireGroupPreview {
                group_id: group.id,
                group_name: group.name,
                is_active: true,
            });
        }
    }

    let inactive_paths = config.inactive_state_paths.clone();
    let existing_bg = existing.clone();
    let seen_bg = seen_groups.clone();
    let (inactive_previews, inactive_skipped, inactive_targets) =
        tokio::task::spawn_blocking(move || {
            let mut bg_previews = Vec::new();
            let mut bg_skipped = Vec::new();
            let mut bg_targets = Vec::new();
            let mut bg_seen = seen_bg;
            for path in &inactive_paths {
                let state_path = Path::new(path);
                if !state_path.exists() {
                    bail!("inactive group state path does not exist: {path}");
                }
                let store = CheckpointStore::open(state_path)
                    .with_context(|| format!("failed to open inactive group store: {path}"))?;
                if !store.contains(PEOPLE_ROOM)? {
                    continue;
                }
                let issuer = read_store_endpoint_id(&store)?
                    .with_context(|| format!("missing endpoint key in inactive group: {path}"))?;
                let Some(group) = read_pairing_group_preview(&store, issuer)? else {
                    continue;
                };
                if !bg_seen.insert(group.id) {
                    continue;
                }
                if existing_bg.contains(&group.id) {
                    bg_skipped.push(group.id);
                } else {
                    bg_targets.push((group.id, path.clone()));
                    bg_previews.push(WireGroupPreview {
                        group_id: group.id,
                        group_name: group.name,
                        is_active: false,
                    });
                }
            }
            Ok::<_, anyhow::Error>((bg_previews, bg_skipped, bg_targets))
        })
        .await
        .map_err(|_| PairingAttemptError::Host(WorkspaceError::Save))?
        .map_err(|_| PairingAttemptError::Host(WorkspaceError::Open))?;

    previews.extend(inactive_previews);
    skipped.extend(inactive_skipped);
    for (group_id, path) in inactive_targets {
        offered_targets.insert(group_id, OfferedTarget::Inactive(path));
    }

    let offer = PairOffer {
        version: PAIRING_PROTOCOL_VERSION,
        display_name: config.display_name.clone(),
        avatar: config.avatar.clone(),
        previews,
        skipped_group_ids: skipped,
    };
    let offer_payload =
        serde_json::to_vec(&offer).map_err(|_| PairingAttemptError::Host(WorkspaceError::Save))?;
    timeout(PAIRING_IO_TIMEOUT, writer.send(Bytes::from(offer_payload)))
        .await
        .map_err(|_| PairingAttemptError::Client)?
        .map_err(|_| PairingAttemptError::Client)?;

    // Phase 2: Wait for explicit PairCommitRequest (cancel/drop commits nothing).
    let commit_raw = timeout(PAIRING_SELECTION_TIMEOUT, reader.next())
        .await
        .map_err(|_| PairingAttemptError::Client)?
        .ok_or(PairingAttemptError::Client)?
        .map_err(|_| PairingAttemptError::Client)?;
    let commit_req: PairCommitRequest =
        serde_json::from_slice(&commit_raw).map_err(|_| PairingAttemptError::Client)?;

    let mut selected_ids = BTreeSet::new();
    let mut resolved_selections: Vec<(usize, OfferedTarget, PathScope)> =
        Vec::with_capacity(commit_req.selections.len());
    for (idx, selection) in commit_req.selections.into_iter().enumerate() {
        if !selected_ids.insert(selection.group_id) {
            return Err(PairingAttemptError::Client);
        }
        let Some(target) = offered_targets.get(&selection.group_id) else {
            return Err(PairingAttemptError::Client);
        };
        resolved_selections.push((idx, target.clone(), selection.path_scope));
    }

    if *cancel_rx.borrow() {
        return Err(PairingAttemptError::Client);
    }
    if commit_claimed
        .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
        .is_err()
    {
        return Err(PairingAttemptError::Client);
    }

    let mut active_selection: Option<(usize, PathScope)> = None;
    let mut inactive_to_commit: Vec<(usize, String, PathScope)> = Vec::new();
    for (idx, target, path_scope) in resolved_selections {
        match target {
            OfferedTarget::Active => {
                active_selection = Some((idx, path_scope));
            }
            OfferedTarget::Inactive(path) => {
                inactive_to_commit.push((idx, path, path_scope));
            }
        }
    }

    // Validate all selected targets BEFORE committing any group so missing/corrupt
    // stores or revoked issuers fail cleanly with zero mutations.
    if active_selection.is_some() {
        let active = config
            .active_group
            .as_ref()
            .ok_or(PairingAttemptError::Host(WorkspaceError::Save))?;
        active
            .validate_pairing_commit_ready()
            .map_err(|_| PairingAttemptError::Host(WorkspaceError::Save))?;
    }

    let mut ordered_bundles: Vec<Option<PairedGroupBundle>> =
        vec![None; active_selection.is_some() as usize + inactive_to_commit.len()];
    let mut committed_endpoints: Vec<CommittedEndpoint> = Vec::new();
    let mut paths_to_propagate: Vec<String> = Vec::new();

    if !inactive_to_commit.is_empty() {
        let req_device_id = req.device_id;
        let clean_name_bg = clean_name.clone();
        let clean_class_bg = clean_class.clone();
        let local_fixture = config.local_fixture;

        let committed_inactive = tokio::task::spawn_blocking(move || {
            // Phase 2a: Open and validate every selected inactive store before mutating any of them.
            let mut prepared = Vec::with_capacity(inactive_to_commit.len());
            for (idx, path, path_scope) in inactive_to_commit {
                let state_path = Path::new(&path);
                if !state_path.exists() {
                    return Err(WorkspaceError::Open);
                }
                let store = CheckpointStore::open(state_path).map_err(|_| WorkspaceError::Open)?;
                let issuer = read_store_endpoint_id(&store)
                    .map_err(|_| WorkspaceError::Save)?
                    .ok_or(WorkspaceError::Save)?;
                group::validate_linked_device_issuer(&store, issuer)
                    .map_err(|_| WorkspaceError::Save)?;
                prepared.push((idx, path, store, issuer, path_scope));
            }

            // Phase 2b: Commit each selected inactive group; if a later group fails,
            // monotonically revoke all endpoints minted in earlier groups during this attempt.
            let mut results: Vec<(usize, String, PairedGroupBundle)> =
                Vec::with_capacity(prepared.len());
            let mut committed_stores: Vec<(CheckpointStore, EndpointId, EndpointId)> =
                Vec::with_capacity(prepared.len());
            for (idx, path, mut store, issuer, path_scope) in prepared {
                let commit_step = (|| -> Result<PairedGroupBundle> {
                    let local_route = if local_fixture {
                        crate::group_mobile::read_local_route(&store)?
                    } else {
                        None
                    };
                    let (group, key, people_snapshot) = group::commit_linked_device_peer(
                        &mut store,
                        issuer,
                        req_device_id,
                        &clean_name_bg,
                        clean_class_bg.as_deref(),
                        &path_scope,
                    )?;
                    Ok(PairedGroupBundle {
                        group_id: group.id,
                        group_name: group.name,
                        secret_key: key.to_bytes(),
                        people_snapshot,
                        local_route,
                        is_active: false,
                    })
                })();
                match commit_step {
                    Ok(bundle) => {
                        let minted = SecretKey::from_bytes(&bundle.secret_key).public();
                        committed_stores.push((store, issuer, minted));
                        results.push((idx, path, bundle));
                    }
                    Err(_) => {
                        for (mut prior_store, prior_issuer, prior_minted) in committed_stores {
                            let _ = group::revoke_device_peers(
                                &mut prior_store,
                                prior_issuer,
                                None,
                                Some(prior_minted),
                            );
                        }
                        return Err(WorkspaceError::Save);
                    }
                }
            }
            Ok(results)
        })
        .await
        .map_err(|_| PairingAttemptError::Host(WorkspaceError::Save))?
        .map_err(PairingAttemptError::Host)?;

        for (idx, path, bundle) in committed_inactive {
            let minted = SecretKey::from_bytes(&bundle.secret_key).public();
            committed_endpoints.push(CommittedEndpoint::Inactive {
                path: path.clone(),
                endpoint: minted,
            });
            paths_to_propagate.push(path);
            ordered_bundles[idx] = Some(bundle);
        }
    }

    if let Some((idx, path_scope)) = active_selection {
        let active = config
            .active_group
            .as_ref()
            .ok_or(PairingAttemptError::Host(WorkspaceError::Save))?;
        match active.commit_linked_device_peer(
            req.device_id,
            &clean_name,
            clean_class.as_deref(),
            &path_scope,
            config.local_fixture,
        ) {
            Ok(bundle) => {
                let minted = SecretKey::from_bytes(&bundle.secret_key).public();
                committed_endpoints.push(CommittedEndpoint::Active(minted));
                ordered_bundles[idx] = Some(bundle);
            }
            Err(_) => {
                revoke_committed_endpoints(&config, committed_endpoints, false).await;
                return Err(PairingAttemptError::Host(WorkspaceError::Save));
            }
        }
    }

    if !paths_to_propagate.is_empty() {
        let mut propagations = paths_to_propagate
            .into_iter()
            .map(|path| async move {
                let _ = crate::group_mobile::propagate_people_room(Path::new(&path)).await;
            })
            .collect::<FuturesUnordered<_>>();
        while propagations.next().await.is_some() {}
    }

    let groups: Vec<PairedGroupBundle> = match ordered_bundles
        .into_iter()
        .map(|entry| entry.ok_or(WorkspaceError::Save))
        .collect::<std::result::Result<Vec<_>, _>>()
    {
        Ok(groups) => groups,
        Err(err) => {
            revoke_committed_endpoints(&config, committed_endpoints, true).await;
            return Err(PairingAttemptError::Host(err));
        }
    };

    let ack = PairCommitAck { groups };
    let ack_payload = match serde_json::to_vec(&ack) {
        Ok(payload) => payload,
        Err(_) => {
            revoke_committed_endpoints(&config, committed_endpoints, true).await;
            return Err(PairingAttemptError::Host(WorkspaceError::Save));
        }
    };
    let ack_sent = timeout(PAIRING_IO_TIMEOUT, writer.send(Bytes::from(ack_payload)))
        .await
        .is_ok_and(|res| res.is_ok())
        && writer.get_mut().finish().is_ok();
    if !ack_sent {
        revoke_committed_endpoints(&config, committed_endpoints, true).await;
        return Err(PairingAttemptError::Host(WorkspaceError::Unavailable));
    }
    // Wait briefly for the client to finish reading `PairCommitAck` (signaled by closing its
    // send stream) before `wait_for_pairing` tears down the ephemeral QUIC endpoint. If the
    // peer explicitly aborts reading (`STOP_SENDING`), revoke newly minted endpoints so zero
    // ghost peers remain. Never reset `commit_claimed` once credentials have been committed.
    let ack_aborted = timeout(Duration::from_secs(5), async {
        let mut stream_stopped = std::pin::pin!(writer.get_mut().stopped());
        let mut check_stopped = true;
        loop {
            tokio::select! {
                _ = reader.next() => return false,
                stopped = &mut stream_stopped, if check_stopped => {
                    if matches!(stopped, Ok(Some(_))) {
                        return true;
                    }
                    check_stopped = false;
                }
            }
        }
    })
    .await
    .unwrap_or(false);
    if ack_aborted {
        revoke_committed_endpoints(&config, committed_endpoints, true).await;
        return Err(PairingAttemptError::Host(WorkspaceError::Unavailable));
    }

    Ok(clean_name)
}

enum CommittedEndpoint {
    Active(EndpointId),
    Inactive { path: String, endpoint: EndpointId },
}

async fn revoke_committed_endpoints(
    config: &PairingHostConfig,
    committed: Vec<CommittedEndpoint>,
    propagate_inactive: bool,
) {
    if committed.is_empty() {
        return;
    }
    let mut inactive_revocations: Vec<(String, EndpointId)> = Vec::new();
    for entry in committed {
        match entry {
            CommittedEndpoint::Active(endpoint) => {
                if let Some(active) = &config.active_group {
                    let _ = active.revoke_linked_device_endpoint(endpoint);
                }
            }
            CommittedEndpoint::Inactive { path, endpoint } => {
                inactive_revocations.push((path, endpoint));
            }
        }
    }
    if inactive_revocations.is_empty() {
        return;
    }
    let propagate_paths: Vec<String> = inactive_revocations
        .iter()
        .map(|(path, _)| path.clone())
        .collect();
    let _ = tokio::task::spawn_blocking(move || {
        for (path, endpoint) in inactive_revocations {
            let Ok(mut store) = CheckpointStore::open(Path::new(&path)) else {
                continue;
            };
            let Ok(Some(issuer)) = read_store_endpoint_id(&store) else {
                continue;
            };
            let _ = group::revoke_device_peers(&mut store, issuer, None, Some(endpoint));
        }
    })
    .await;
    if propagate_inactive {
        let mut propagations = propagate_paths
            .into_iter()
            .map(|path| async move {
                let _ = crate::group_mobile::propagate_people_room(Path::new(&path)).await;
            })
            .collect::<FuturesUnordered<_>>();
        while propagations.next().await.is_some() {}
    }
}

struct LivePairingTransport {
    endpoint: Endpoint,
    conn: iroh::endpoint::Connection,
    reader: FramedRead<iroh::endpoint::RecvStream, LengthDelimitedCodec>,
    writer: FramedWrite<iroh::endpoint::SendStream, LengthDelimitedCodec>,
}

fn close_transport(live: LivePairingTransport, reason: &'static [u8]) {
    let LivePairingTransport {
        endpoint,
        conn,
        reader,
        writer,
    } = live;
    drop((reader, writer));
    conn.close(0u32.into(), reason);
    if let Ok(handle) = tokio::runtime::Handle::try_current() {
        handle.spawn(async move {
            let _ = timeout(Duration::from_secs(2), endpoint.close()).await;
        });
    } else {
        drop(endpoint);
    }
}

#[derive(uniffi::Object)]
pub struct PendingPairingSession {
    display_name: String,
    avatar: Option<Vec<u8>>,
    previews: Vec<WireGroupPreview>,
    skipped_group_ids: Vec<Uuid>,
    is_loopback: bool,
    transport: Mutex<Option<LivePairingTransport>>,
}

impl Drop for PendingPairingSession {
    fn drop(&mut self) {
        if let Ok(mut guard) = self.transport.lock()
            && let Some(live) = guard.take()
        {
            close_transport(live, b"pairing dropped");
        }
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PendingPairingSession {
    pub fn offered_groups(&self) -> Vec<PairedGroupPreview> {
        self.previews
            .iter()
            .map(|preview| PairedGroupPreview {
                group_id: preview.group_id.to_string(),
                group_name: preview.group_name.clone(),
                is_active: preview.is_active,
            })
            .collect()
    }

    pub fn skipped_group_ids(&self) -> Vec<String> {
        self.skipped_group_ids.iter().map(Uuid::to_string).collect()
    }

    pub fn display_name(&self) -> String {
        self.display_name.clone()
    }

    pub fn avatar(&self) -> Option<Vec<u8>> {
        self.avatar.clone()
    }

    pub fn cancel(&self) {
        if let Ok(mut guard) = self.transport.lock()
            && let Some(live) = guard.take()
        {
            close_transport(live, b"pairing cancelled");
        }
    }

    pub async fn commit(
        &self,
        selections: Vec<GroupPairingSelection>,
    ) -> Result<PairingTransferResult, WorkspaceError> {
        let offered_ids: BTreeSet<Uuid> = self.previews.iter().map(|p| p.group_id).collect();
        let mut selected_ids = BTreeSet::new();
        let mut wire_selections = Vec::with_capacity(selections.len());
        for selection in selections {
            let group_id =
                Uuid::parse_str(&selection.group_id).map_err(|_| WorkspaceError::Save)?;
            if !offered_ids.contains(&group_id) || !selected_ids.insert(group_id) {
                return Err(WorkspaceError::Save);
            }
            let path_scope =
                PathScope::parse(selection.path_scope).map_err(|_| WorkspaceError::Save)?;
            wire_selections.push(GroupSelection {
                group_id,
                path_scope,
            });
        }

        let live = {
            let mut guard = self
                .transport
                .lock()
                .map_err(|_| WorkspaceError::Unavailable)?;
            guard.take().ok_or(WorkspaceError::Unavailable)?
        };
        let LivePairingTransport {
            endpoint,
            conn: _conn,
            mut reader,
            mut writer,
        } = live;

        let result: Result<PairingTransferResult> = async {
            let commit_req = PairCommitRequest {
                selections: wire_selections,
            };
            let payload = serde_json::to_vec(&commit_req)?;
            timeout(PAIRING_IO_TIMEOUT, writer.send(Bytes::from(payload))).await??;

            let raw = timeout(PAIRING_IO_TIMEOUT, reader.next())
                .await?
                .context("pairing host closed stream without commit ack")??;
            let ack: PairCommitAck = serde_json::from_slice(&raw)?;
            let mut ack_ids = BTreeSet::new();
            ensure!(
                ack.groups.len() == selected_ids.len()
                    && ack
                        .groups
                        .iter()
                        .all(|group| selected_ids.contains(&group.group_id)
                            && ack_ids.insert(group.group_id)),
                "pairing commit ack did not match selected groups"
            );

            let _ = writer.get_mut().finish();
            // Wait for the host's stream close (or FIN ACK) before closing the QUIC endpoint
            // so CONNECTION_CLOSE cannot race our FIN.
            let _ = timeout(Duration::from_secs(2), writer.get_mut().stopped()).await;

            if self.is_loopback {
                for g in &ack.groups {
                    if let Some(route) = g.local_route {
                        let paired_ep = SecretKey::from_bytes(&g.secret_key).public();
                        stash_paired_local_route(paired_ep, route);
                    }
                }
            }

            Ok(PairingTransferResult {
                display_name: self.display_name.clone(),
                avatar: self.avatar.clone(),
                groups: ack
                    .groups
                    .into_iter()
                    .map(|g| PairedGroupResult {
                        group_id: g.group_id.to_string(),
                        group_name: g.group_name,
                        secret_key: g.secret_key.to_vec(),
                        people_snapshot: g.people_snapshot,
                        is_active: g.is_active,
                    })
                    .collect(),
                skipped_group_ids: self.skipped_group_ids.iter().map(Uuid::to_string).collect(),
            })
        }
        .await;

        let _ = timeout(Duration::from_secs(2), endpoint.close()).await;
        result.map_err(|_| WorkspaceError::Unavailable)
    }
}

#[uniffi::export]
pub fn is_valid_pairing_token(token: String) -> bool {
    PairingInvite::decode(&token).is_ok()
}

#[uniffi::export(async_runtime = "tokio")]
pub async fn start_selective_pairing(
    token: String,
    device_id: String,
    device_name: String,
    device_class: Option<String>,
    existing_group_ids: Vec<String>,
    local_fixture: bool,
) -> Result<Arc<PendingPairingSession>, WorkspaceError> {
    let invite = PairingInvite::decode(&token).map_err(|_| WorkspaceError::InvalidInvite)?;
    if invite.loopback.is_some() && !local_fixture {
        return Err(WorkspaceError::InvalidInvite);
    }
    let parsed_device_id = Uuid::parse_str(&device_id).map_err(|_| WorkspaceError::Save)?;
    let clean_name = group::label(&device_name)
        .map_err(|_| WorkspaceError::Save)?
        .to_owned();
    let clean_class = device_class
        .as_deref()
        .map(str::trim)
        .filter(|v| !v.is_empty())
        .map(|v| group::label(v).map(str::to_owned))
        .transpose()
        .map_err(|_| WorkspaceError::Save)?;
    let parsed_existing: Vec<Uuid> = existing_group_ids
        .iter()
        .filter_map(|raw| Uuid::parse_str(raw).ok())
        .collect();

    let is_loopback = invite.loopback.is_some();
    let client_key = SecretKey::generate();
    let endpoint = network(is_loopback)
        .bind_with_alpn(client_key, 0, PAIRING_ALPN)
        .await
        .map_err(|_| WorkspaceError::Unavailable)?;

    let session_result: Result<(PairOffer, LivePairingTransport)> = async {
        let conn = timeout(
            PAIRING_IO_TIMEOUT,
            endpoint.connect(invite.addr(), PAIRING_ALPN),
        )
        .await??;
        let (send, recv) = timeout(PAIRING_IO_TIMEOUT, conn.open_bi()).await??;
        let codec = LengthDelimitedCodec::builder()
            .max_frame_length(MAX_PAIRING_FRAME)
            .new_codec();
        let mut reader = FramedRead::new(recv, codec.clone());
        let mut writer = FramedWrite::new(send, codec);

        let request = PairRequest {
            version: PAIRING_PROTOCOL_VERSION,
            token: invite.token,
            device_id: parsed_device_id,
            device_name: clean_name,
            device_class: clean_class,
            existing_group_ids: parsed_existing,
        };
        let payload = serde_json::to_vec(&request)?;
        timeout(PAIRING_IO_TIMEOUT, writer.send(Bytes::from(payload))).await??;

        let raw = timeout(PAIRING_IO_TIMEOUT, reader.next())
            .await?
            .context("pairing host closed stream without offer")??;
        let offer: PairOffer = serde_json::from_slice(&raw)?;
        ensure!(
            offer.version == PAIRING_PROTOCOL_VERSION,
            "unsupported pairing offer version"
        );

        Ok((
            offer,
            LivePairingTransport {
                endpoint: endpoint.clone(),
                conn,
                reader,
                writer,
            },
        ))
    }
    .await;

    match session_result {
        Ok((offer, live)) => Ok(Arc::new(PendingPairingSession {
            display_name: offer.display_name,
            avatar: offer.avatar,
            previews: offer.previews,
            skipped_group_ids: offer.skipped_group_ids,
            is_loopback,
            transport: Mutex::new(Some(live)),
        })),
        Err(_) => {
            let _ = timeout(Duration::from_secs(2), endpoint.close()).await;
            Err(WorkspaceError::Unavailable)
        }
    }
}

#[uniffi::export(async_runtime = "tokio")]
pub async fn pair_with_device(
    token: String,
    device_id: String,
    device_name: String,
    device_class: Option<String>,
    existing_group_ids: Vec<String>,
    local_fixture: bool,
) -> Result<PairingTransferResult, WorkspaceError> {
    let session = start_selective_pairing(
        token,
        device_id,
        device_name,
        device_class,
        existing_group_ids,
        local_fixture,
    )
    .await?;
    let selections = session
        .offered_groups()
        .into_iter()
        .map(|preview| GroupPairingSelection {
            group_id: preview.group_id,
            path_scope: Vec::new(),
        })
        .collect();
    session.commit(selections).await
}

#[cfg(test)]
mod tests {
    use super::*;
    use iroh::{RelayMode, endpoint::presets};

    #[test]
    fn pairing_offer_relay_is_optional_for_v1_and_limited_to_configured_urls() -> Result<()> {
        #[derive(Serialize, Deserialize)]
        struct LegacyOffer {
            endpoint: EndpointId,
            token: [u8; 32],
            loopback: Option<SocketAddr>,
        }

        let old = LegacyOffer {
            endpoint: SecretKey::generate().public(),
            token: random_token(),
            loopback: None,
        };
        let token = URL_SAFE_NO_PAD.encode(serde_json::to_vec(&old)?);
        let mut decoded = PairingInvite::decode(&token)?;
        assert_eq!(decoded.endpoint, old.endpoint);
        assert_eq!(decoded.token, old.token);
        assert!(decoded.relay.is_none());

        let default_relay = default_relay_mode()
            .relay_map()
            .urls::<Vec<_>>()
            .pop()
            .context("missing default relay")?;
        decoded.relay = Some(default_relay.clone());
        let token = decoded.encode()?;
        let current = PairingInvite::decode(&token)?;
        assert_eq!(current.addr().relay_urls().next(), Some(&default_relay));
        let old_reader: LegacyOffer = serde_json::from_slice(&URL_SAFE_NO_PAD.decode(token)?)?;
        assert_eq!(old_reader.endpoint, old.endpoint);
        assert_eq!(old_reader.token, old.token);
        assert!(old_reader.loopback.is_none());

        decoded.relay = Some("https://unconfigured.example.invalid".parse()?);
        let ignored = PairingInvite::decode(&decoded.encode()?)?;
        assert_eq!(ignored.endpoint, old.endpoint);
        assert!(ignored.addr().relay_urls().next().is_none());
        Ok(())
    }

    #[tokio::test]
    async fn relay_only_pairing_requires_route_when_discovery_is_unavailable() -> Result<()> {
        timeout(Duration::from_secs(30), async {
            let (relay_map, relay, _server) = iroh::test_utils::run_relay_server().await?;
            let endpoint = || {
                Endpoint::builder(presets::Minimal)
                    .clear_ip_transports()
                    .alpns(vec![PAIRING_ALPN.to_vec()])
                    .relay_mode(RelayMode::Custom(relay_map.clone()))
                    .ca_tls_config(iroh_relay::tls::CaTlsConfig::insecure_skip_verify())
                    .bind()
            };
            let (client, host) = tokio::try_join!(endpoint(), endpoint())?;
            tokio::join!(client.online(), host.online());

            let mut invite = PairingInvite {
                endpoint: host.id(),
                token: random_token(),
                loopback: None,
                relay: None,
            };
            let error = client
                .connect(invite.addr(), PAIRING_ALPN)
                .await
                .expect_err("no lookup service can resolve this pairing endpoint");
            println!("Unhinted pairing failed: {error:#}");

            invite.relay = Some(relay);
            let pairing_addr = invite.addr();
            let accepted = async {
                Ok::<_, anyhow::Error>(host.accept().await.context("pairing host closed")?.await?)
            };
            let (outbound, inbound) = tokio::try_join!(
                async { Ok::<_, anyhow::Error>(client.connect(pairing_addr, PAIRING_ALPN).await?) },
                accepted,
            )?;
            assert_eq!(outbound.remote_id(), host.id());
            assert_eq!(inbound.remote_id(), client.id());
            drop((outbound, inbound));
            tokio::join!(client.close(), host.close());
            Ok(())
        })
        .await?
    }
}

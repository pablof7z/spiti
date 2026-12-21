//! Direct ephemeral Iroh device-to-device pairing across all joined groups.

use std::{
    collections::{BTreeSet, HashMap},
    net::SocketAddr,
    path::Path,
    sync::{Arc, Mutex, OnceLock},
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
use tokio::{sync::watch, time::timeout};
use tokio_util::codec::{FramedRead, FramedWrite, LengthDelimitedCodec};
use uuid::Uuid;

use crate::{
    checkpoint::CheckpointStore,
    ffi::{LocalNotes, WorkspaceError},
    group::{self, MAX_AVATAR_BYTES, PEOPLE_ROOM, People},
    transport::{PAIRING_ALPN, PeerNetwork},
};

const PAIRING_PROTOCOL_VERSION: u32 = 1;
const MAX_PAIRING_TOKEN: usize = 512;
const MAX_NOSTR_LINK_PAYLOAD: usize = 16 * 1024;
const MAX_PAIRING_FRAME: usize = 16 * 1024 * 1024;
const PAIRING_RELAY_READY_TIMEOUT: Duration = Duration::from_secs(5);
const PAIRING_IO_TIMEOUT: Duration = Duration::from_secs(30);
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
pub struct PairedGroupBundle {
    pub group_id: Uuid,
    pub group_name: String,
    pub secret_key: [u8; 32],
    pub people_snapshot: Vec<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub local_route: Option<(EndpointId, SocketAddr)>,
    pub is_active: bool,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct PairResponse {
    pub version: u32,
    pub display_name: String,
    pub avatar: Option<Vec<u8>>,
    pub groups: Vec<PairedGroupBundle>,
    pub skipped_group_ids: Vec<Uuid>,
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

fn prepare_bundle_from_store(
    store: &CheckpointStore,
    issuer: EndpointId,
    device_id: Uuid,
    device_name: &str,
    device_class: Option<&str>,
    existing: &BTreeSet<Uuid>,
    local_route: Option<(EndpointId, SocketAddr)>,
    is_active: bool,
) -> Result<Option<(Option<Uuid>, Option<PairedGroupBundle>)>> {
    if !store.contains(PEOPLE_ROOM)? {
        return Ok(None);
    }
    let roster = People::load(&store.load(PEOPLE_ROOM)?.document)?;
    if !roster.is_active_peer(&issuer) {
        return Ok(None);
    }
    if existing.contains(&roster.group.id) {
        return Ok(Some((Some(roster.group.id), None)));
    }
    let (group, key, people_snapshot) =
        group::prepare_peer_for_person(store, issuer, device_id, device_name, device_class)?;
    Ok(Some((
        None,
        Some(PairedGroupBundle {
            group_id: group.id,
            group_name: group.name,
            secret_key: key.to_bytes(),
            people_snapshot,
            local_route,
            is_active,
        }),
    )))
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

#[derive(uniffi::Object)]
pub struct DevicePairingHost {
    token_string: String,
    secret_token: [u8; 32],
    endpoint: Mutex<Option<Endpoint>>,
    cancel_tx: watch::Sender<bool>,
    active_group: Option<Arc<LocalNotes>>,
    inactive_state_paths: Vec<String>,
    display_name: String,
    avatar: Option<Vec<u8>>,
    local_fixture: bool,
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
            secret_token,
            endpoint: Mutex::new(Some(endpoint)),
            cancel_tx,
            active_group,
            inactive_state_paths,
            display_name,
            avatar,
            local_fixture,
        }))
    }

    pub fn pairing_token(&self) -> String {
        self.token_string.clone()
    }

    pub fn cancel(&self) {
        let _ = self.cancel_tx.send_replace(true);
    }

    /// Waits for a single authenticated device to pair, issues credentials across all joined
    /// groups, transfers the bundle, and closes the ephemeral pairing endpoint.
    /// Returns the paired device's human-readable name.
    pub async fn wait_for_pairing(&self) -> Result<String, WorkspaceError> {
        let endpoint = {
            let mut guard = self
                .endpoint
                .lock()
                .map_err(|_| WorkspaceError::Unavailable)?;
            guard.take().ok_or(WorkspaceError::Unavailable)?
        };
        let mut cancel_rx = self.cancel_tx.subscribe();
        let outcome = loop {
            if *cancel_rx.borrow() {
                break Err(WorkspaceError::Unavailable);
            }
            let incoming = tokio::select! {
                changed = cancel_rx.changed() => {
                    let _ = changed;
                    if *cancel_rx.borrow() {
                        break Err(WorkspaceError::Unavailable);
                    }
                    continue;
                }
                incoming = endpoint.accept() => {
                    match incoming {
                        Some(inc) => inc,
                        None => break Err(WorkspaceError::Unavailable),
                    }
                }
            };
            let conn = tokio::select! {
                changed = cancel_rx.changed() => {
                    let _ = changed;
                    if *cancel_rx.borrow() {
                        break Err(WorkspaceError::Unavailable);
                    }
                    continue;
                }
                res = incoming => {
                    match res {
                        Ok(conn) => conn,
                        Err(_) => continue,
                    }
                }
            };
            let handle_result = tokio::select! {
                changed = cancel_rx.changed() => {
                    let _ = changed;
                    if *cancel_rx.borrow() {
                        break Err(WorkspaceError::Unavailable);
                    }
                    continue;
                }
                res = self.handle_connection(conn) => res,
            };
            match handle_result {
                Ok(device_name) => break Ok(device_name),
                Err(PairingAttemptError::Client) => {
                    // Reject unauthenticated/malformed/dropped client attempts and keep waiting
                    // until a valid device pairs or the user cancels.
                    continue;
                }
                Err(PairingAttemptError::Host(err)) => {
                    // Surface local storage or inactive-group errors instead of swallowing them.
                    break Err(err);
                }
            }
        };
        let _ = timeout(Duration::from_secs(2), endpoint.close()).await;
        outcome
    }
}

impl DevicePairingHost {
    async fn handle_connection(
        &self,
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

        let raw = timeout(PAIRING_IO_TIMEOUT, reader.next())
            .await
            .map_err(|_| PairingAttemptError::Client)?
            .ok_or(PairingAttemptError::Client)?
            .map_err(|_| PairingAttemptError::Client)?;
        let req: PairRequest =
            serde_json::from_slice(&raw).map_err(|_| PairingAttemptError::Client)?;
        if req.version != PAIRING_PROTOCOL_VERSION {
            return Err(PairingAttemptError::Client);
        }
        if !constant_time_eq(&req.token, &self.secret_token) {
            return Err(PairingAttemptError::Client);
        }
        let clean_name = group::label(&req.device_name)
            .map_err(|_| PairingAttemptError::Client)?
            .to_owned();
        let existing: BTreeSet<Uuid> = req.existing_group_ids.into_iter().collect();

        let mut groups = Vec::new();
        let mut skipped = Vec::new();
        let mut seen_groups = BTreeSet::new();
        let mut active_snapshot_to_commit: Option<Vec<u8>> = None;

        if let Some(active) = &self.active_group
            && let Some((skipped_id, bundle)) = active
                .prepare_paired_bundle(
                    req.device_id,
                    &clean_name,
                    req.device_class.as_deref(),
                    &existing,
                    self.local_fixture,
                    true,
                )
                .map_err(|_| PairingAttemptError::Host(WorkspaceError::Save))?
        {
            if let Some(id) = skipped_id {
                seen_groups.insert(id);
                skipped.push(id);
            }
            if let Some(bundle) = bundle {
                seen_groups.insert(bundle.group_id);
                active_snapshot_to_commit = Some(bundle.people_snapshot.clone());
                groups.push(bundle);
            }
        }

        let inactive_paths = self.inactive_state_paths.clone();
        let req_device_id = req.device_id;
        let clean_name_bg = clean_name.clone();
        let req_device_class = req.device_class.clone();
        let existing_bg = existing.clone();
        let seen_bg = seen_groups.clone();
        let local_fixture = self.local_fixture;
        let (inactive_prepared, inactive_skipped) = tokio::task::spawn_blocking(move || {
            let mut bg_prepared: Vec<(String, PairedGroupBundle)> = Vec::new();
            let mut bg_skipped = Vec::new();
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
                let people = People::load(&store.load(PEOPLE_ROOM)?.document)?;
                if bg_seen.contains(&people.group.id) {
                    continue;
                }
                let local_route = if local_fixture {
                    crate::group_mobile::read_local_route(&store)?
                } else {
                    None
                };
                if let Some((skipped_id, bundle)) = prepare_bundle_from_store(
                    &store,
                    issuer,
                    req_device_id,
                    &clean_name_bg,
                    req_device_class.as_deref(),
                    &existing_bg,
                    local_route,
                    false,
                )? {
                    if let Some(id) = skipped_id
                        && bg_seen.insert(id)
                    {
                        bg_skipped.push(id);
                    }
                    if let Some(bundle) = bundle
                        && bg_seen.insert(bundle.group_id)
                    {
                        bg_prepared.push((path.clone(), bundle));
                    }
                }
            }
            Ok::<_, anyhow::Error>((bg_prepared, bg_skipped))
        })
        .await
        .map_err(|_| PairingAttemptError::Host(WorkspaceError::Save))?
        .map_err(|_| PairingAttemptError::Host(WorkspaceError::Open))?;

        let inactive_commits: Vec<(String, Vec<u8>)> = inactive_prepared
            .iter()
            .map(|(path, bundle)| (path.clone(), bundle.people_snapshot.clone()))
            .collect();
        groups.extend(inactive_prepared.into_iter().map(|(_, bundle)| bundle));
        skipped.extend(inactive_skipped);

        let response = PairResponse {
            version: PAIRING_PROTOCOL_VERSION,
            display_name: self.display_name.clone(),
            avatar: self.avatar.clone(),
            groups,
            skipped_group_ids: skipped,
        };
        let payload = serde_json::to_vec(&response)
            .map_err(|_| PairingAttemptError::Host(WorkspaceError::Save))?;
        timeout(PAIRING_IO_TIMEOUT, writer.send(Bytes::from(payload)))
            .await
            .map_err(|_| PairingAttemptError::Client)?
            .map_err(|_| PairingAttemptError::Client)?;
        writer
            .get_mut()
            .finish()
            .map_err(|_| PairingAttemptError::Client)?;

        // Wait for the client's clean EOF (sent by `pair_with_device` after reading
        // `PairResponse`) before committing credentials, so a client that drops before
        // receiving the bundle never leaves orphaned ghost peers in PEOPLE_ROOM.
        match timeout(Duration::from_secs(5), reader.next()).await {
            Ok(None) => {}
            _ => return Err(PairingAttemptError::Client),
        }

        // Persist prepared peer credentials only after the client confirmed receipt.
        if let (Some(active), Some(snapshot)) = (&self.active_group, active_snapshot_to_commit) {
            active
                .commit_paired_people_snapshot(&snapshot)
                .map_err(|_| PairingAttemptError::Host(WorkspaceError::Save))?;
        }
        if !inactive_commits.is_empty() {
            let paths_to_propagate: Vec<String> = inactive_commits
                .iter()
                .map(|(path, _)| path.clone())
                .collect();
            tokio::task::spawn_blocking(move || {
                for (path, snapshot) in inactive_commits {
                    let mut store = CheckpointStore::open(Path::new(&path))?;
                    group::commit_people_snapshot(&mut store, &snapshot)?;
                }
                Ok::<_, anyhow::Error>(())
            })
            .await
            .map_err(|_| PairingAttemptError::Host(WorkspaceError::Save))?
            .map_err(|_| PairingAttemptError::Host(WorkspaceError::Save))?;

            let mut propagations = paths_to_propagate
                .into_iter()
                .map(|path| async move {
                    let _ = crate::group_mobile::propagate_people_room(Path::new(&path)).await;
                })
                .collect::<FuturesUnordered<_>>();
            while propagations.next().await.is_some() {}
        }

        Ok(clean_name)
    }
}

pub(crate) fn prepare_paired_bundle_in_store(
    store: &CheckpointStore,
    issuer: EndpointId,
    device_id: Uuid,
    device_name: &str,
    device_class: Option<&str>,
    existing: &BTreeSet<Uuid>,
    local_route: Option<(EndpointId, SocketAddr)>,
    is_active: bool,
) -> Result<Option<(Option<Uuid>, Option<PairedGroupBundle>)>> {
    prepare_bundle_from_store(
        store,
        issuer,
        device_id,
        device_name,
        device_class,
        existing,
        local_route,
        is_active,
    )
}

#[uniffi::export]
pub fn is_valid_pairing_token(token: String) -> bool {
    PairingInvite::decode(&token).is_ok()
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
    let invite = PairingInvite::decode(&token).map_err(|_| WorkspaceError::InvalidInvite)?;
    if invite.loopback.is_some() && !local_fixture {
        return Err(WorkspaceError::InvalidInvite);
    }
    let parsed_device_id = Uuid::parse_str(&device_id).map_err(|_| WorkspaceError::Save)?;
    let clean_name = group::label(&device_name)
        .map_err(|_| WorkspaceError::Save)?
        .to_owned();
    let parsed_existing: Vec<Uuid> = existing_group_ids
        .iter()
        .filter_map(|raw| Uuid::parse_str(raw).ok())
        .collect();

    let client_key = SecretKey::generate();
    let endpoint = network(invite.loopback.is_some())
        .bind_with_alpn(client_key, 0, PAIRING_ALPN)
        .await
        .map_err(|_| WorkspaceError::Unavailable)?;

    let result: Result<PairingTransferResult> = async {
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
            device_class,
            existing_group_ids: parsed_existing,
        };
        let payload = serde_json::to_vec(&request)?;
        timeout(PAIRING_IO_TIMEOUT, writer.send(Bytes::from(payload))).await??;

        let raw = timeout(PAIRING_IO_TIMEOUT, reader.next())
            .await?
            .context("pairing host closed stream without response")??;
        let _ = writer.get_mut().finish();
        // Wait for the host's stream close (or FIN ACK) before closing the QUIC endpoint
        // so CONNECTION_CLOSE cannot race our FIN.
        let _ = timeout(Duration::from_secs(2), writer.get_mut().stopped()).await;
        let response: PairResponse = serde_json::from_slice(&raw)?;
        ensure!(
            response.version == PAIRING_PROTOCOL_VERSION,
            "unsupported pairing response version"
        );
        if invite.loopback.is_some() {
            for g in &response.groups {
                if let Some(route) = g.local_route {
                    let paired_ep = SecretKey::from_bytes(&g.secret_key).public();
                    stash_paired_local_route(paired_ep, route);
                }
            }
        }
        Ok(PairingTransferResult {
            display_name: response.display_name,
            avatar: response.avatar,
            groups: response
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
            skipped_group_ids: response
                .skipped_group_ids
                .into_iter()
                .map(|id| id.to_string())
                .collect(),
        })
    }
    .await;

    endpoint.close().await;
    result.map_err(|_| WorkspaceError::Unavailable)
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

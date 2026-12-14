//! Direct ephemeral Iroh device-to-device pairing across all joined groups.

use std::{
    collections::BTreeSet,
    net::SocketAddr,
    path::Path,
    sync::{Arc, Mutex},
    time::Duration,
};

use anyhow::{Context, Result, ensure};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use bytes::Bytes;
use futures_util::{SinkExt, StreamExt};
use iroh::{Endpoint, EndpointAddr, EndpointId, SecretKey};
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
const MAX_PAIRING_FRAME: usize = 16 * 1024 * 1024;
const PAIRING_IO_TIMEOUT: Duration = Duration::from_secs(30);
const ENDPOINT_KEY: &str = "endpoint_key";

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct PairingInvite {
    pub endpoint: EndpointId,
    pub token: [u8; 32],
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub loopback: Option<SocketAddr>,
}

impl PairingInvite {
    pub fn encode(&self) -> Result<String> {
        let encoded = URL_SAFE_NO_PAD.encode(serde_json::to_vec(self)?);
        ensure!(encoded.len() <= MAX_PAIRING_TOKEN, "pairing token too long");
        Ok(encoded)
    }

    pub fn decode(raw: &str) -> Result<Self> {
        ensure!(raw.len() <= MAX_PAIRING_TOKEN, "pairing token too long");
        let invite: Self = serde_json::from_slice(&URL_SAFE_NO_PAD.decode(raw)?)?;
        ensure!(
            invite
                .loopback
                .is_none_or(|addr| addr.ip().is_loopback() && addr.port() != 0),
            "invalid pairing loopback address"
        );
        Ok(invite)
    }

    pub fn addr(&self) -> EndpointAddr {
        let mut addr = EndpointAddr::new(self.endpoint);
        if let Some(local) = self.loopback {
            addr = addr.with_ip_addr(local);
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
    pub contacts: Vec<EndpointId>,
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

fn build_bundle_from_store(
    store: &mut CheckpointStore,
    issuer: EndpointId,
    device_id: Uuid,
    device_name: &str,
    device_class: Option<&str>,
    existing: &BTreeSet<Uuid>,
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
    let (group, key, people_snapshot, contacts) =
        group::issue_peer_for_person(store, issuer, device_id, device_name, device_class)?;
    Ok(Some((
        None,
        Some(PairedGroupBundle {
            group_id: group.id,
            group_name: group.name,
            secret_key: key.to_bytes(),
            people_snapshot,
            contacts,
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
        let secret_token = random_token();
        let invite = PairingInvite {
            endpoint: ephemeral_key.public(),
            token: secret_token,
            loopback,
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
                Err(_) => {
                    // Reject unauthenticated/malformed attempts and keep waiting until
                    // a valid device pairs or the user cancels.
                    continue;
                }
            }
        };
        let _ = timeout(Duration::from_secs(2), endpoint.close()).await;
        outcome
    }
}

impl DevicePairingHost {
    async fn handle_connection(&self, conn: iroh::endpoint::Connection) -> Result<String> {
        let (send, recv) = timeout(PAIRING_IO_TIMEOUT, conn.accept_bi()).await??;
        let codec = LengthDelimitedCodec::builder()
            .max_frame_length(MAX_PAIRING_FRAME)
            .new_codec();
        let mut reader = FramedRead::new(recv, codec.clone());
        let mut writer = FramedWrite::new(send, codec);

        let raw = timeout(PAIRING_IO_TIMEOUT, reader.next())
            .await?
            .context("pairing client closed stream before request")??;
        let req: PairRequest = serde_json::from_slice(&raw)?;
        ensure!(
            req.version == PAIRING_PROTOCOL_VERSION,
            "unsupported pairing version"
        );
        ensure!(
            constant_time_eq(&req.token, &self.secret_token),
            "invalid pairing token"
        );
        let clean_name = group::label(&req.device_name)?.to_owned();
        let existing: BTreeSet<Uuid> = req.existing_group_ids.into_iter().collect();

        let mut groups = Vec::new();
        let mut skipped = Vec::new();
        let mut seen_groups = BTreeSet::new();

        if let Some(active) = &self.active_group
            && let Some((skipped_id, bundle)) = active.issue_paired_bundle(
                req.device_id,
                &clean_name,
                req.device_class.as_deref(),
                &existing,
                true,
            )?
        {
            if let Some(id) = skipped_id {
                seen_groups.insert(id);
                skipped.push(id);
            }
            if let Some(bundle) = bundle {
                seen_groups.insert(bundle.group_id);
                groups.push(bundle);
            }
        }

        let inactive_paths = self.inactive_state_paths.clone();
        let req_device_id = req.device_id;
        let clean_name_bg = clean_name.clone();
        let req_device_class = req.device_class.clone();
        let existing_bg = existing.clone();
        let seen_bg = seen_groups.clone();
        let (inactive_groups, inactive_skipped) = tokio::task::spawn_blocking(move || {
            let mut bg_groups = Vec::new();
            let mut bg_skipped = Vec::new();
            let mut bg_seen = seen_bg;
            for path in &inactive_paths {
                let Ok(mut store) = CheckpointStore::open(Path::new(path)) else {
                    continue;
                };
                let Ok(Some(issuer)) = read_store_endpoint_id(&store) else {
                    continue;
                };
                if let Ok(Some(people)) = crate::group_mobile::GroupMobile::people(&store)
                    && bg_seen.contains(&people.group.id)
                {
                    continue;
                }
                if let Ok(Some((skipped_id, bundle))) = build_bundle_from_store(
                    &mut store,
                    issuer,
                    req_device_id,
                    &clean_name_bg,
                    req_device_class.as_deref(),
                    &existing_bg,
                    false,
                ) {
                    if let Some(id) = skipped_id
                        && bg_seen.insert(id)
                    {
                        bg_skipped.push(id);
                    }
                    if let Some(bundle) = bundle
                        && bg_seen.insert(bundle.group_id)
                    {
                        bg_groups.push(bundle);
                    }
                }
            }
            (bg_groups, bg_skipped)
        })
        .await
        .context("inactive group pairing task failed")?;
        groups.extend(inactive_groups);
        skipped.extend(inactive_skipped);

        let response = PairResponse {
            version: PAIRING_PROTOCOL_VERSION,
            display_name: self.display_name.clone(),
            avatar: self.avatar.clone(),
            groups,
            skipped_group_ids: skipped,
        };
        let payload = serde_json::to_vec(&response)?;
        timeout(PAIRING_IO_TIMEOUT, writer.send(Bytes::from(payload))).await??;
        writer.get_mut().finish()?;
        // Wait briefly for client to finish reading before closing connection.
        let _ = timeout(Duration::from_secs(5), reader.next()).await;
        Ok(clean_name)
    }
}

pub(crate) fn issue_paired_bundle_in_store(
    store: &mut CheckpointStore,
    issuer: EndpointId,
    device_id: Uuid,
    device_name: &str,
    device_class: Option<&str>,
    existing: &BTreeSet<Uuid>,
    is_active: bool,
) -> Result<Option<(Option<Uuid>, Option<PairedGroupBundle>)>> {
    build_bundle_from_store(
        store,
        issuer,
        device_id,
        device_name,
        device_class,
        existing,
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
        let response: PairResponse = serde_json::from_slice(&raw)?;
        ensure!(
            response.version == PAIRING_PROTOCOL_VERSION,
            "unsupported pairing response version"
        );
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

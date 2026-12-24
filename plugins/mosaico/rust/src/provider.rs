//! `MosaicoPathProvider` implementing `spiti_plugin_api::PathProvider` over
//! direct NIP-29 via Fava2.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use fava_event_builder::EventBuilder;
use fava_nip19::Nip19;
use fava_primitives::{Event, PublicKey};
use fava_signer::Signer;
use fava_signer_local::LocalSigner;
use fava_simple_groups::SimpleGroupMetadata;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use spiti_plugin_api::{
    ArtifactPayload, DeltaKind, NodeCapabilities, PathProvider, PluginError, ProviderAction,
    ProviderActionResult, ProviderContext, ProviderDelta, StatusTone, VirtualNode, VirtualPage,
    validate_rel_path,
};

use crate::client::{
    CHAT_BACKFILL_LIMIT, KIND_CHAT, MOSAICO_OP_SESSION_DISPATCH, MosaicoNip29Client,
    all_tag_values, custom_tag, ensure_hash_prefix, first_tag_value, has_tag, strip_hash_prefix,
};
use crate::mount_filters::MosaicoMountFilters;
use crate::signer::MosaicoLocalConfig;

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MosaicoViewMode {
    #[default]
    All,
    Channels,
    Sessions,
}

#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MosaicoMountOptions {
    #[serde(default)]
    pub view: MosaicoViewMode,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relay: Option<String>,
    #[serde(flatten)]
    pub(crate) filters: MosaicoMountFilters,
    #[serde(default)]
    pub include_stopped_sessions: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MosaicoMessageDto {
    pub id: String,
    pub from: String,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub is_self: bool,
    pub recipients: Vec<String>,
    pub body: String,
    pub created_at: u64,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub questions: Vec<nip29_questions::Question>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub answer: Option<nip29_questions::AnswerBundle>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MosaicoSessionSummaryDto {
    pub handle: String,
    pub agent: String,
    pub state: String,
    pub title: String,
    pub activity: String,
    pub host: String,
    pub running: bool,
    pub channels: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MosaicoPermanentAgentDto {
    pub slug: String,
    pub harness: String,
    pub use_criteria: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub source_kind: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub description: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MosaicoChannelPayloadDto {
    pub channel: String,
    pub about: String,
    pub online_agents: Vec<MosaicoSessionSummaryDto>,
    pub messages: Vec<MosaicoMessageDto>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MosaicoSessionPayloadDto {
    pub handle: String,
    pub agent: String,
    pub state: String,
    pub title: String,
    pub activity: String,
    pub host: String,
    pub channels: Vec<String>,
    pub messages: Vec<MosaicoMessageDto>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MosaicoRosterPayloadDto {
    pub workspace: Option<String>,
    pub sessions: Vec<MosaicoSessionSummaryDto>,
    pub permanent_agents: Vec<MosaicoPermanentAgentDto>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MosaicoSessionPropertyStateDto {
    pub unanswered_questions: Option<bool>,
    pub unanswered_count: usize,
    pub complete: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MosaicoSessionPropertiesSnapshotDto {
    pub revision: String,
    pub sessions: BTreeMap<String, MosaicoSessionPropertyStateDto>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MosaicoWaitSessionPropertiesDto {
    pub changed: bool,
    pub snapshot: MosaicoSessionPropertiesSnapshotDto,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MosaicoCatalogChannelDto {
    pub path: String,
    pub workspace: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub about: String,
}

#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct MosaicoCatalogDto {
    pub workspaces: Vec<String>,
    pub channels: Vec<MosaicoCatalogChannelDto>,
}

#[derive(Debug, Clone)]
struct DecodedProfile {
    pubkey: PublicKey,
    handle: String,
    agent_slug: String,
    host: String,
    workspace: String,
    is_backend: bool,
    agents: Vec<(String, String)>,
    workspaces: Vec<String>,
    created_at: u64,
}

#[derive(Debug, Clone)]
struct DecodedStatus {
    channels_h: Vec<String>,
    title: String,
    activity: String,
    state: String,
    host: String,
    workspace: String,
    slug_hint: String,
    expiration: u64,
    created_at: u64,
}

#[derive(Debug, Clone)]
struct ResolvedChannel {
    group_id: String,
    display_path: String,
    about: String,
    has_children: bool,
}

#[derive(Debug, Clone)]
struct LiveSessionRecord {
    pubkey: PublicKey,
    dto: MosaicoSessionSummaryDto,
    group_ids: Vec<String>,
}

/// Result of dispatching a rendered Mosaico Action prompt over NIP-29.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DispatchActionPromptResult {
    pub event_id: String,
    pub dispatched_new_session: bool,
    pub agent: Option<String>,
    pub channel: Option<String>,
    pub uri: String,
}

fn percent_encode_uri_component(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for byte in input.bytes() {
        let unreserved = byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.' | b'~');
        if unreserved {
            out.push(byte as char);
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

fn format_mosaico_channel_uri(
    channel: Option<&str>,
    group_id: &str,
    agent: Option<&str>,
    agent_key: PublicKey,
    relay: Option<&str>,
) -> String {
    let clean_channel = channel.unwrap_or_default().trim_matches('/');
    let encoded_channel = clean_channel
        .split('/')
        .filter(|seg| !seg.is_empty())
        .map(percent_encode_uri_component)
        .collect::<Vec<_>>()
        .join("/");
    let mut query = Vec::new();
    if let Some(agent) = agent {
        query.push(format!("agent={}", percent_encode_uri_component(agent)));
    }
    if encoded_channel.is_empty() || agent.is_none() {
        let coordinates = serde_json::json!(MosaicoRouteCoordinates {
            version: 1,
            group_id: encoded_channel.is_empty().then(|| group_id.to_string()),
            agent_key: agent.is_none().then(|| agent_key.to_hex()),
        });
        query.push(format!(
            "route={}",
            URL_SAFE_NO_PAD.encode(coordinates.to_string())
        ));
    }
    if let Some(relay) = relay {
        query.push(format!("relay={}", percent_encode_uri_component(relay)));
    }
    format!("mosaico://{encoded_channel}/?{}", query.join("&"))
}

fn displayed_agent_handle(handle: &str) -> Option<String> {
    let handle = handle.trim().trim_start_matches('@');
    (!handle.is_empty() && !handle.starts_with("npub1") && PublicKey::from_hex(handle).is_err())
        .then(|| handle.to_string())
}

#[derive(Default, Deserialize, Serialize)]
struct MosaicoRouteCoordinates {
    version: u8,
    group_id: Option<String>,
    agent_key: Option<String>,
}

impl MosaicoRouteCoordinates {
    fn decode(reference: Option<&str>) -> Result<Self, PluginError> {
        let Some(reference) = reference else {
            return Ok(Self::default());
        };
        let decoded = URL_SAFE_NO_PAD
            .decode(reference)
            .ok()
            .and_then(|bytes| serde_json::from_slice::<Self>(&bytes).ok())
            .filter(|coordinates| coordinates.version == 1);
        decoded.ok_or_else(|| PluginError::InvalidAction("Invalid Mosaico route reference.".into()))
    }

    fn channel_target<'a>(
        &'a self,
        channel: Option<&'a str>,
    ) -> Result<MosaicoReadTarget<'a>, PluginError> {
        MosaicoReadTarget::direct_channel(channel, self.group_id.as_deref())
    }
}

#[derive(Clone, Copy)]
enum MosaicoChannel<'a> {
    Name(&'a str),
    GroupID(&'a str),
}

#[derive(Clone, Copy)]
enum MosaicoReadTarget<'a> {
    Channel(MosaicoChannel<'a>),
    Mounted {
        context: &'a ProviderContext,
        path: &'a str,
    },
}

enum MosaicoActionOrigin<'a> {
    Mounted,
    DirectChannel { default_recipient: Option<&'a str> },
}

impl<'a> MosaicoActionOrigin<'a> {
    fn default_recipient(&self) -> Option<&'a str> {
        match self {
            Self::Mounted => None,
            Self::DirectChannel { default_recipient } => *default_recipient,
        }
    }
}

impl<'a> MosaicoReadTarget<'a> {
    fn mounted(context: &'a ProviderContext, path: &'a str) -> Self {
        match path.strip_prefix("channels/") {
            Some(channel) => Self::Channel(MosaicoChannel::Name(channel)),
            None => Self::Mounted { context, path },
        }
    }

    fn direct_channel(
        channel: Option<&'a str>,
        group_id: Option<&'a str>,
    ) -> Result<Self, PluginError> {
        if let Some(id) = group_id.filter(|id| !id.is_empty()) {
            return Ok(Self::Channel(MosaicoChannel::GroupID(id)));
        }
        let name = channel
            .map(|name| name.trim().trim_start_matches('#').trim_matches('/'))
            .filter(|name| !name.is_empty())
            .ok_or_else(|| {
                PluginError::InvalidAction("A channel name or group ID is required.".into())
            })?;
        Ok(Self::Channel(MosaicoChannel::Name(name)))
    }

    fn channel(self) -> Option<MosaicoChannel<'a>> {
        match self {
            Self::Channel(channel) => Some(channel),
            Self::Mounted { .. } => None,
        }
    }

    fn session(self) -> Option<&'a str> {
        match self {
            Self::Mounted { path, .. } => path.strip_prefix("sessions/"),
            Self::Channel(_) => None,
        }
    }
}

pub struct MosaicoPathProvider {
    client: Arc<MosaicoNip29Client>,
}

impl MosaicoPathProvider {
    fn direct_channel_options(relay: Option<&str>) -> MosaicoMountOptions {
        MosaicoMountOptions {
            relay: relay.map(str::to_string),
            ..MosaicoMountOptions::default()
        }
    }

    pub fn read_direct_channel(
        &self,
        channel: Option<&str>,
        route_reference: Option<&str>,
        relay: Option<&str>,
    ) -> Result<ArtifactPayload, PluginError> {
        let coordinates = MosaicoRouteCoordinates::decode(route_reference)?;
        self.read_target(
            &Self::direct_channel_options(relay),
            coordinates.channel_target(channel)?,
        )
    }

    pub fn poll_direct_channel(
        &self,
        channel: Option<&str>,
        route_reference: Option<&str>,
        relay: Option<&str>,
        since_cursor: Option<&str>,
        timeout: Duration,
    ) -> Result<Option<ProviderDelta>, PluginError> {
        let coordinates = MosaicoRouteCoordinates::decode(route_reference)?;
        self.poll_target(
            &Self::direct_channel_options(relay),
            coordinates.channel_target(channel)?,
            since_cursor,
            timeout,
        )
    }

    pub fn invoke_direct_channel(
        &self,
        channel: Option<&str>,
        route_reference: Option<&str>,
        relay: Option<&str>,
        action: ProviderAction,
    ) -> Result<ProviderActionResult, PluginError> {
        let coordinates = MosaicoRouteCoordinates::decode(route_reference)?;
        self.invoke_target(
            &Self::direct_channel_options(relay),
            coordinates.channel_target(channel)?,
            MosaicoActionOrigin::DirectChannel {
                default_recipient: coordinates.agent_key.as_deref(),
            },
            action,
        )
    }

    pub fn new(client: Arc<MosaicoNip29Client>) -> Self {
        Self { client }
    }

    pub fn update_local_config(&self, config: MosaicoLocalConfig) {
        self.client.update_local_config(config);
    }

    fn publish_session_mention(
        &self,
        relay: Option<&str>,
        group_id: &str,
        target: &str,
        target_pk: PublicKey,
        message: &str,
    ) -> Result<String, PluginError> {
        let body = displayed_agent_handle(target)
            .map(|handle| format!("@{handle}"))
            .filter(|mention| !message.contains(mention))
            .map_or_else(
                || message.to_string(),
                |mention| format!("{mention} {message}"),
            );
        let draft = EventBuilder::new()
            .kind(KIND_CHAT)
            .set_content(body)
            .tag(custom_tag("p", [target_pk.to_hex()]));
        self.client.publish_group_event(relay, group_id, draft)
    }

    fn dispatch_to_backend_agent(
        &self,
        relay: Option<&str>,
        backend_pk: PublicKey,
        target: &str,
        workspace: &str,
        route_group_id: &str,
        channel_group_ids: &[String],
        message: &str,
    ) -> Result<(String, String, PublicKey), PluginError> {
        let nonce = LocalSigner::generate().public_key().to_hex();
        let backend_hex = backend_pk.to_hex();
        let mut dispatch_draft = EventBuilder::new()
            .kind(KIND_CHAT)
            .set_content(format!("Dispatch @{target} in #{workspace}"))
            .tag(custom_tag("mosaico-op", [MOSAICO_OP_SESSION_DISPATCH]))
            .tag(custom_tag("p", [backend_hex.as_str()]))
            .tag(custom_tag("dispatch", [backend_hex.as_str(), target]))
            .tag(custom_tag("workspace", [workspace]))
            .tag(custom_tag("dispatch-nonce", [&nonce[..16]]));

        for ch in channel_group_ids {
            dispatch_draft = dispatch_draft.tag(custom_tag("channel", [ch.as_str()]));
        }

        // Step 1: publish `session.dispatch.v1` to spawn the session.
        let dispatch_event_id =
            self.client
                .publish_group_event(relay, route_group_id, dispatch_draft)?;

        // Step 2: wait for the spawned session's `kind:30315` ACK (`["e", dispatch_event_id]`),
        // then send the actual prompt `p`-tagged to that spawned session.
        let spawned_pubkey = self.client.wait_dispatch_ack(relay, &dispatch_event_id)?;
        let prompt_draft = EventBuilder::new()
            .kind(KIND_CHAT)
            .set_content(message.to_string())
            .tag(custom_tag("p", [spawned_pubkey.to_hex()]));
        let prompt_event_id =
            self.client
                .publish_group_event(relay, route_group_id, prompt_draft)?;

        Ok((dispatch_event_id, prompt_event_id, spawned_pubkey))
    }

    fn find_backend_for_agent<'a>(
        profiles: &'a HashMap<PublicKey, DecodedProfile>,
        target: &str,
        workspace_hint: Option<&str>,
    ) -> Option<&'a DecodedProfile> {
        profiles
            .values()
            .filter(|p| p.is_backend)
            .find(|p| {
                p.agents
                    .iter()
                    .any(|(slug, _)| slug.eq_ignore_ascii_case(target))
                    && workspace_hint.is_none_or(|ws| {
                        p.workspaces.is_empty()
                            || p.workspaces.iter().any(|w| w.eq_ignore_ascii_case(ws))
                    })
            })
            .or_else(|| {
                profiles.values().find(|p| {
                    p.is_backend
                        && p.agents
                            .iter()
                            .any(|(slug, _)| slug.eq_ignore_ascii_case(target))
                })
            })
    }

    /// Dispatches a rendered Mosaico Action prompt to either a live active session
    /// or a permanent agent (spawning a new session via `session.dispatch.v1`) over NIP-29.
    pub fn dispatch_action_prompt(
        &self,
        target: &str,
        message: &str,
        workspace_hint: Option<&str>,
        relay_override: Option<&str>,
    ) -> Result<DispatchActionPromptResult, PluginError> {
        let opts = MosaicoMountOptions {
            relay: relay_override.map(ToString::to_string),
            ..MosaicoMountOptions::default()
        };
        let channels = self.load_channels(&opts)?;
        let profiles = self.load_profiles(&opts).unwrap_or_default();
        let sessions = self
            .load_sessions(&opts, &profiles, &channels)
            .unwrap_or_default();

        // 1. If `target` matches an active session handle on the relay, message it directly.
        if let Some(session) = sessions
            .iter()
            .find(|s| s.dto.handle.eq_ignore_ascii_case(target))
            && let Some(group_id) = session.group_ids.first()
        {
            let event_id = self.publish_session_mention(
                opts.relay.as_deref(),
                group_id,
                target,
                session.pubkey,
                message,
            )?;
            let channel = channels
                .iter()
                .find(|c| c.group_id == *group_id)
                .map(|c| strip_hash_prefix(&c.display_path).to_string());
            let agent = displayed_agent_handle(&session.dto.handle);
            let uri = format_mosaico_channel_uri(
                channel.as_deref(),
                group_id,
                agent.as_deref(),
                session.pubkey,
                opts.relay.as_deref(),
            );
            return Ok(DispatchActionPromptResult {
                event_id,
                dispatched_new_session: false,
                agent,
                channel,
                uri,
            });
        }

        // 2. Otherwise resolve `target` as a permanent agent advertised by a Mosaico backend.
        let requested_workspace = workspace_hint
            .map(|w| strip_hash_prefix(w).trim().to_string())
            .filter(|w| !w.is_empty());

        let backend =
            Self::find_backend_for_agent(&profiles, target, requested_workspace.as_deref())
                .ok_or_else(|| {
                    PluginError::NotFound(format!(
                        "No active Mosaico session or permanent agent `{target}` found on relay"
                    ))
                })?;

        let workspace = requested_workspace
            .or_else(|| backend.workspaces.first().cloned())
            .or_else(|| {
                channels
                    .first()
                    .map(|c| strip_hash_prefix(&c.display_path).to_string())
            })
            .ok_or_else(|| {
                PluginError::InvalidAction(format!(
                    "Cannot determine workspace for permanent agent `{target}`"
                ))
            })?;

        let route_group_id = self
            .resolve_group_id(&workspace, &channels)
            .unwrap_or_else(|| strip_hash_prefix(&workspace).to_string());

        let (_, prompt_event_id, spawned_pubkey) = self.dispatch_to_backend_agent(
            opts.relay.as_deref(),
            backend.pubkey,
            target,
            &workspace,
            &route_group_id,
            std::slice::from_ref(&route_group_id),
            message,
        )?;

        let hydrated = self.hydrate_missing_profiles(&opts, &profiles, &[spawned_pubkey]);
        let resolved_agent = hydrated
            .get(&spawned_pubkey)
            .and_then(|p| displayed_agent_handle(&p.handle));
        let resolved_channel = channels
            .iter()
            .find(|c| c.group_id == route_group_id)
            .map(|c| strip_hash_prefix(&c.display_path).to_string());
        let uri = format_mosaico_channel_uri(
            resolved_channel.as_deref(),
            &route_group_id,
            resolved_agent.as_deref(),
            spawned_pubkey,
            opts.relay.as_deref(),
        );

        Ok(DispatchActionPromptResult {
            event_id: prompt_event_id,
            dispatched_new_session: true,
            agent: resolved_agent,
            channel: resolved_channel,
            uri,
        })
    }

    /// Discovers all workspaces and channels currently advertised on the relay
    /// without requiring an existing mount.
    pub fn load_catalog(
        &self,
        relay_override: Option<&str>,
    ) -> Result<MosaicoCatalogDto, PluginError> {
        let opts = MosaicoMountOptions {
            relay: relay_override.map(ToString::to_string),
            ..MosaicoMountOptions::default()
        };
        let channels = self.load_channels(&opts)?;
        let profiles = self.load_profiles(&opts).unwrap_or_default();
        let statuses = self.load_statuses(&opts).unwrap_or_default();

        let mut workspaces_by_lower: BTreeMap<String, String> = BTreeMap::new();
        let mut insert_workspace = |raw: &str| {
            let trimmed = strip_hash_prefix(raw.trim()).trim();
            if trimmed.is_empty() {
                return;
            }
            workspaces_by_lower
                .entry(trimmed.to_ascii_lowercase())
                .or_insert_with(|| trimmed.to_string());
        };

        for p in profiles.values() {
            for ws in &p.workspaces {
                insert_workspace(ws);
            }
            if !p.workspace.is_empty() {
                insert_workspace(&p.workspace);
            }
        }
        for st in statuses.values() {
            if !st.workspace.is_empty() {
                insert_workspace(&st.workspace);
            }
        }

        let mut catalog_channels: Vec<MosaicoCatalogChannelDto> =
            Vec::with_capacity(channels.len());
        for ch in channels {
            let root_ws = strip_hash_prefix(&ch.display_path)
                .split('/')
                .next()
                .unwrap_or("")
                .trim()
                .to_string();
            insert_workspace(&root_ws);
            catalog_channels.push(MosaicoCatalogChannelDto {
                path: ch.display_path,
                workspace: root_ws,
                about: ch.about,
            });
        }
        catalog_channels.sort_by(|a, b| {
            a.path
                .to_ascii_lowercase()
                .cmp(&b.path.to_ascii_lowercase())
                .then_with(|| a.path.cmp(&b.path))
        });

        Ok(MosaicoCatalogDto {
            workspaces: workspaces_by_lower.into_values().collect(),
            channels: catalog_channels,
        })
    }

    fn parse_options(ctx: &ProviderContext) -> MosaicoMountOptions {
        if ctx.options_json.trim().is_empty() {
            return MosaicoMountOptions::default();
        }
        serde_json::from_str(&ctx.options_json).unwrap_or_default()
    }

    fn load_profiles(
        &self,
        opts: &MosaicoMountOptions,
    ) -> Result<HashMap<PublicKey, DecodedProfile>, PluginError> {
        let events = self.client.fetch_profiles(opts.relay.as_deref())?;
        let mut by_pk: HashMap<PublicKey, DecodedProfile> = HashMap::new();
        merge_profile_events(&mut by_pk, events);
        Ok(by_pk)
    }

    fn hydrate_missing_profiles(
        &self,
        opts: &MosaicoMountOptions,
        profiles: &HashMap<PublicKey, DecodedProfile>,
        required: &[PublicKey],
    ) -> HashMap<PublicKey, DecodedProfile> {
        let missing: Vec<PublicKey> = required
            .iter()
            .copied()
            .filter(|pk| !profiles.contains_key(pk))
            .collect();
        if missing.is_empty() {
            return profiles.clone();
        }
        let mut merged = profiles.clone();
        if let Ok(events) = self
            .client
            .fetch_profiles_for_authors(opts.relay.as_deref(), &missing)
        {
            merge_profile_events(&mut merged, events);
        }
        merged
    }

    fn load_statuses(
        &self,
        opts: &MosaicoMountOptions,
    ) -> Result<HashMap<PublicKey, DecodedStatus>, PluginError> {
        let events = self.client.fetch_statuses(opts.relay.as_deref())?;
        let now = now_unix_secs();
        let mut by_pk: HashMap<PublicKey, DecodedStatus> = HashMap::new();
        for ev in events {
            let decoded = decode_status(&ev);
            match by_pk.get(&ev.pubkey) {
                Some(prev) if prev.created_at > decoded.created_at => {}
                _ => {
                    by_pk.insert(ev.pubkey, decoded);
                }
            }
        }
        // Filter out expired NIP-40 heartbeats.
        by_pk.retain(|_, st| st.expiration == 0 || st.expiration > now);
        Ok(by_pk)
    }

    fn load_channels(
        &self,
        opts: &MosaicoMountOptions,
    ) -> Result<Vec<ResolvedChannel>, PluginError> {
        let metas = self.client.fetch_group_metadata(opts.relay.as_deref())?;
        Ok(resolve_channel_paths(&metas))
    }

    fn load_sessions(
        &self,
        opts: &MosaicoMountOptions,
        profiles: &HashMap<PublicKey, DecodedProfile>,
        channels: &[ResolvedChannel],
    ) -> Result<Vec<LiveSessionRecord>, PluginError> {
        let statuses = self.load_statuses(opts)?;
        let status_pks: Vec<PublicKey> = statuses.keys().copied().collect();
        let profiles = self.hydrate_missing_profiles(opts, profiles, &status_pks);
        let path_by_group_id: HashMap<&str, &str> = channels
            .iter()
            .map(|c| (c.group_id.as_str(), c.display_path.as_str()))
            .collect();

        let mut out = Vec::new();
        for (pk, st) in statuses {
            let profile = profiles.get(&pk);
            if profile.is_some_and(|p| p.is_backend) {
                continue;
            }
            let running = is_live_state(&st.state);
            if !opts.include_stopped_sessions && !running {
                continue;
            }
            let handle = profile
                .map(|p| p.handle.as_str())
                .filter(|h| !h.is_empty() && !h.starts_with("npub1"))
                .or_else(|| (!st.slug_hint.is_empty()).then_some(st.slug_hint.as_str()))
                .map(ToString::to_string)
                .unwrap_or_else(|| resolve_handle_for_pubkey(&pk, &profiles));

            let agent = profile
                .map(|p| p.agent_slug.clone())
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| infer_agent_from_handle(&handle));

            let host = if !st.host.is_empty() {
                st.host.clone()
            } else {
                profile.map(|p| p.host.clone()).unwrap_or_default()
            };

            let group_ids = st.channels_h.clone();
            let display_channels: Vec<String> = st
                .channels_h
                .iter()
                .map(|gid| {
                    path_by_group_id
                        .get(gid.as_str())
                        .map(|p| (*p).to_string())
                        .unwrap_or_else(|| ensure_hash_prefix(gid))
                })
                .collect();

            let mut ws_names: Vec<&str> = Vec::new();
            if !st.workspace.is_empty() {
                ws_names.push(st.workspace.as_str());
            }
            if let Some(p) = profile {
                if !p.workspace.is_empty() {
                    ws_names.push(p.workspace.as_str());
                }
            }
            for ch in &display_channels {
                if let Some(root) = strip_hash_prefix(ch).split('/').next() {
                    if !root.is_empty() {
                        ws_names.push(root);
                    }
                }
            }

            if !opts.filters.matches_session(&ws_names, &display_channels) {
                continue;
            }

            out.push(LiveSessionRecord {
                pubkey: pk,
                group_ids,
                dto: MosaicoSessionSummaryDto {
                    handle,
                    agent,
                    state: st.state,
                    title: st.title,
                    activity: st.activity,
                    host,
                    running,
                    channels: display_channels,
                },
            });
        }
        out.sort_by(|a, b| a.dto.handle.cmp(&b.dto.handle));
        Ok(out)
    }

    fn load_permanent_agents(
        &self,
        opts: &MosaicoMountOptions,
        profiles: &HashMap<PublicKey, DecodedProfile>,
    ) -> Vec<MosaicoPermanentAgentDto> {
        let mut by_slug: BTreeMap<String, MosaicoPermanentAgentDto> = BTreeMap::new();
        for p in profiles.values().filter(|p| p.is_backend) {
            let ws_refs: Vec<&str> = p.workspaces.iter().map(String::as_str).collect();
            if !ws_refs.is_empty() && !opts.filters.matches_workspace_names(&ws_refs) {
                continue;
            }
            for (slug, desc) in &p.agents {
                if slug.trim().is_empty() {
                    continue;
                }
                let harness = infer_agent_from_handle(slug);
                let use_criteria = desc.trim().to_string();
                let description = if use_criteria.is_empty() {
                    format!("{} agent", display_harness_name(&harness))
                } else {
                    use_criteria.clone()
                };
                by_slug
                    .entry(slug.clone())
                    .or_insert_with(|| MosaicoPermanentAgentDto {
                        slug: slug.clone(),
                        harness,
                        use_criteria,
                        source_kind: "configured".to_string(),
                        description,
                    });
            }
        }
        by_slug.into_values().collect()
    }

    fn resolve_group_id(
        &self,
        channel_slug_or_hash: &str,
        channels: &[ResolvedChannel],
    ) -> Option<String> {
        let target_norm = ensure_hash_prefix(channel_slug_or_hash).to_ascii_lowercase();
        let raw_stripped = strip_hash_prefix(channel_slug_or_hash);
        channels
            .iter()
            .find(|c| {
                c.display_path.eq_ignore_ascii_case(&target_norm)
                    || c.group_id.eq_ignore_ascii_case(raw_stripped)
            })
            .map(|c| c.group_id.clone())
    }

    fn channel_nodes(&self, opts: &MosaicoMountOptions) -> Result<Vec<VirtualNode>, PluginError> {
        let channels = self.load_channels(opts)?;
        let profiles = self.load_profiles(opts).unwrap_or_default();
        let sessions = self
            .load_sessions(opts, &profiles, &channels)
            .unwrap_or_default();

        let mut agent_count_by_path: HashMap<String, u64> = HashMap::new();
        for s in &sessions {
            if !s.dto.running {
                continue;
            }
            for ch in &s.dto.channels {
                *agent_count_by_path
                    .entry(ch.to_ascii_lowercase())
                    .or_insert(0) += 1;
            }
        }

        Ok(channels
            .into_iter()
            .filter(|c| opts.filters.matches_channel(&c.display_path))
            .map(|c| {
                let slug = strip_hash_prefix(&c.display_path).to_string();
                let agents = agent_count_by_path
                    .get(&c.display_path.to_ascii_lowercase())
                    .copied()
                    .filter(|&n| n > 0);
                VirtualNode {
                    rel_path: format!("channels/{slug}"),
                    title: c.display_path,
                    resource_kind: "mosaico.channel".to_string(),
                    // Channels are listed flat under `channels`, so do not mark parent
                    // rooms as expandable containers that expand to empty.
                    is_container: false,
                    icon: Some("number".to_string()),
                    badge_text: agents.map(|n| n.to_string()),
                    status_tone: agents.map(|_| StatusTone::Active),
                }
            })
            .collect())
    }

    fn session_nodes(&self, opts: &MosaicoMountOptions) -> Result<Vec<VirtualNode>, PluginError> {
        let channels = self.load_channels(opts).unwrap_or_default();
        let profiles = self.load_profiles(opts)?;
        let sessions = self.load_sessions(opts, &profiles, &channels)?;
        Ok(sessions
            .into_iter()
            .map(|s| VirtualNode {
                rel_path: format!("sessions/{}", s.dto.handle),
                title: format!("@{}", s.dto.handle),
                resource_kind: "mosaico.session".to_string(),
                is_container: false,
                icon: Some("terminal".to_string()),
                badge_text: Some(s.dto.state.clone()),
                status_tone: Some(tone_for_state(&s.dto.state)),
            })
            .collect())
    }

    pub fn load_session_properties(
        &self,
        handles: &[String],
        relay_override: Option<&str>,
    ) -> MosaicoSessionPropertiesSnapshotDto {
        self.load_session_properties_with_groups(handles, relay_override)
            .0
    }

    pub fn wait_session_properties(
        &self,
        handles: &[String],
        since_revision: &str,
        timeout: Duration,
        relay_override: Option<&str>,
    ) -> Result<MosaicoWaitSessionPropertiesDto, PluginError> {
        let normalized_handles = normalize_session_handles(handles);
        let (initial, group_ids) =
            self.load_session_properties_with_groups(&normalized_handles, relay_override);
        if normalized_handles.is_empty() {
            return Ok(MosaicoWaitSessionPropertiesDto {
                changed: false,
                snapshot: initial,
            });
        }
        if since_revision.is_empty() || initial.revision != since_revision {
            return Ok(MosaicoWaitSessionPropertiesDto {
                changed: true,
                snapshot: initial,
            });
        }

        let _ = self
            .client
            .wait_any_change(relay_override, &group_ids, true, timeout);

        let (refreshed, _) =
            self.load_session_properties_with_groups(&normalized_handles, relay_override);
        let changed = refreshed.revision != since_revision;
        Ok(MosaicoWaitSessionPropertiesDto {
            changed,
            snapshot: refreshed,
        })
    }

    fn load_session_properties_with_groups(
        &self,
        handles: &[String],
        relay_override: Option<&str>,
    ) -> (MosaicoSessionPropertiesSnapshotDto, Vec<String>) {
        let normalized_handles = normalize_session_handles(handles);

        if normalized_handles.is_empty() {
            return (
                MosaicoSessionPropertiesSnapshotDto {
                    revision: RawFeedCursor::default().format_token(),
                    sessions: BTreeMap::new(),
                },
                Vec::new(),
            );
        }

        let opts = MosaicoMountOptions {
            relay: relay_override.map(ToString::to_string),
            include_stopped_sessions: true,
            ..MosaicoMountOptions::default()
        };

        let (channels, profiles, sessions) =
            match (self.load_channels(&opts), self.load_profiles(&opts)) {
                (Ok(channels), Ok(profiles)) => {
                    match self.load_sessions(&opts, &profiles, &channels) {
                        Ok(sessions) => (channels, profiles, sessions),
                        Err(_) => {
                            return (
                                Self::incomplete_session_properties_snapshot(&normalized_handles),
                                Vec::new(),
                            );
                        }
                    }
                }
                _ => {
                    return (
                        Self::incomplete_session_properties_snapshot(&normalized_handles),
                        Vec::new(),
                    );
                }
            };
        let _ = channels;

        let mut sessions_by_lower: HashMap<String, &LiveSessionRecord> = HashMap::new();
        for session in &sessions {
            sessions_by_lower.insert(session.dto.handle.to_ascii_lowercase(), session);
        }

        let mut channel_cache: HashMap<
            String,
            Result<(Vec<FoldedChannelMessage>, RawFeedCursor), ()>,
        > = HashMap::new();
        let mut watched_group_ids: BTreeSet<String> = BTreeSet::new();
        let mut combined_cursor = RawFeedCursor::default();
        let mut out_sessions: BTreeMap<String, MosaicoSessionPropertyStateDto> = BTreeMap::new();
        let mut state_sig_parts: Vec<String> = Vec::with_capacity(normalized_handles.len());

        for handle in &normalized_handles {
            let Some(session) = sessions_by_lower.get(handle) else {
                out_sessions.insert(
                    handle.clone(),
                    MosaicoSessionPropertyStateDto {
                        unanswered_questions: None,
                        unanswered_count: 0,
                        complete: false,
                    },
                );
                state_sig_parts.push(format!("{handle}=missing"));
                continue;
            };

            if session.group_ids.is_empty() {
                out_sessions.insert(
                    handle.clone(),
                    MosaicoSessionPropertyStateDto {
                        unanswered_questions: None,
                        unanswered_count: 0,
                        complete: false,
                    },
                );
                state_sig_parts.push(format!("{handle}=no_channels"));
                continue;
            }

            let mut complete = true;
            let mut seen_msg_ids: HashSet<String> = HashSet::new();
            let mut unanswered_count: usize = 0;

            for gid in &session.group_ids {
                watched_group_ids.insert(gid.clone());
                let entry = channel_cache.entry(gid.clone()).or_insert_with(|| {
                    self.fetch_folded_channel_messages(&opts, gid, CHAT_BACKFILL_LIMIT, &profiles)
                        .map_err(|_| ())
                });
                match entry {
                    Ok((messages, raw_cursor)) => {
                        combined_cursor.merge(raw_cursor);
                        for msg in messages {
                            if msg.author_pubkey == session.pubkey
                                && !msg.dto.questions.is_empty()
                                && msg.dto.answer.is_none()
                                && seen_msg_ids.insert(msg.dto.id.clone())
                            {
                                unanswered_count += 1;
                            }
                        }
                    }
                    Err(()) => {
                        complete = false;
                    }
                }
            }

            let state = if complete {
                MosaicoSessionPropertyStateDto {
                    unanswered_questions: Some(unanswered_count > 0),
                    unanswered_count,
                    complete: true,
                }
            } else {
                MosaicoSessionPropertyStateDto {
                    unanswered_questions: None,
                    unanswered_count: 0,
                    complete: false,
                }
            };
            state_sig_parts.push(format!(
                "{handle}={}:{}:{:?}",
                state.complete, state.unanswered_count, state.unanswered_questions
            ));
            out_sessions.insert(handle.clone(), state);
        }

        let revision = format!(
            "{}|{}",
            combined_cursor.format_token(),
            state_sig_parts.join(",")
        );
        (
            MosaicoSessionPropertiesSnapshotDto {
                revision,
                sessions: out_sessions,
            },
            watched_group_ids.into_iter().collect(),
        )
    }

    fn incomplete_session_properties_snapshot(
        normalized_handles: &[String],
    ) -> MosaicoSessionPropertiesSnapshotDto {
        let mut sessions = BTreeMap::new();
        let mut parts = Vec::with_capacity(normalized_handles.len());
        for handle in normalized_handles {
            sessions.insert(
                handle.clone(),
                MosaicoSessionPropertyStateDto {
                    unanswered_questions: None,
                    unanswered_count: 0,
                    complete: false,
                },
            );
            parts.push(format!("{handle}=unavailable"));
        }
        MosaicoSessionPropertiesSnapshotDto {
            revision: format!(
                "{}|{}",
                RawFeedCursor::default().format_token(),
                parts.join(",")
            ),
            sessions,
        }
    }

    fn fetch_folded_channel_messages(
        &self,
        opts: &MosaicoMountOptions,
        group_id: &str,
        limit: usize,
        profiles: &HashMap<PublicKey, DecodedProfile>,
    ) -> Result<(Vec<FoldedChannelMessage>, RawFeedCursor), PluginError> {
        let events = self
            .client
            .fetch_channel_messages(opts.relay.as_deref(), group_id, limit)?;
        let referenced_pks = collect_referenced_pubkeys(&events);
        let profiles = self.hydrate_missing_profiles(opts, profiles, &referenced_pks);
        let operator_pk = self.client.operator_pubkey(opts.relay.as_deref());
        Ok(fold_channel_messages(events, &profiles, operator_pk))
    }

    fn fetch_channel_message_dtos(
        &self,
        opts: &MosaicoMountOptions,
        group_id: &str,
        limit: usize,
        profiles: &HashMap<PublicKey, DecodedProfile>,
    ) -> Result<(Vec<MosaicoMessageDto>, RawFeedCursor), PluginError> {
        let (folded, cursor) =
            self.fetch_folded_channel_messages(opts, group_id, limit, profiles)?;
        Ok((folded.into_iter().map(|m| m.dto).collect(), cursor))
    }
}

struct FoldedChannelMessage {
    author_pubkey: PublicKey,
    dto: MosaicoMessageDto,
}

fn normalize_session_handle(raw: &str) -> String {
    raw.trim()
        .trim_start_matches('@')
        .trim()
        .to_ascii_lowercase()
}

fn normalize_session_handles(handles: &[String]) -> Vec<String> {
    let mut normalized: Vec<String> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    for raw in handles {
        let clean = normalize_session_handle(raw);
        if !clean.is_empty() && seen.insert(clean.clone()) {
            normalized.push(clean);
        }
    }
    normalized.sort();
    normalized
}

fn fold_channel_messages(
    events: Vec<Arc<Event>>,
    profiles: &HashMap<PublicKey, DecodedProfile>,
    operator_pk: Option<PublicKey>,
) -> (Vec<FoldedChannelMessage>, RawFeedCursor) {
    let mut raw_cursor = RawFeedCursor::default();
    for ev in &events {
        raw_cursor.observe(ev.created_at.as_secs(), &ev.id.to_hex());
    }
    let backend_pks: HashSet<PublicKey> = profiles
        .iter()
        .filter(|(_, p)| p.is_backend)
        .map(|(pk, _)| *pk)
        .collect();

    struct PendingMessage {
        author_pubkey: PublicKey,
        dto: MosaicoMessageDto,
        answer_root_id: Option<String>,
    }

    let mut pending: Vec<PendingMessage> = Vec::new();
    let mut answers_by_root: HashMap<String, Vec<nip29_questions::AnswerBundle>> = HashMap::new();
    let mut question_msg_ids: HashSet<String> = HashSet::new();

    for ev in events {
        if backend_pks.contains(&ev.pubkey) {
            continue;
        }
        let p_tags = all_tag_values(&ev, "p");
        let targets_backend = p_tags.iter().any(|hex_pk| {
            PublicKey::from_hex(hex_pk)
                .ok()
                .is_some_and(|pk| backend_pks.contains(&pk))
        });
        if targets_backend {
            continue;
        }
        let event_id = ev.id.to_hex();
        let created_at = ev.created_at.as_secs();
        let is_self = operator_pk.is_some_and(|op| op == ev.pubkey);
        let from = resolve_handle_for_pubkey(&ev.pubkey, profiles);
        let recipients = p_tags
            .into_iter()
            .map(|hex_pk| {
                PublicKey::from_hex(&hex_pk)
                    .map(|pk| resolve_handle_for_pubkey(&pk, profiles))
                    .unwrap_or(hex_pk)
            })
            .collect();

        let rows = event_tag_rows(&ev);
        let questions = nip29_questions::parse_questions(&rows).unwrap_or_default();
        if !questions.is_empty() {
            question_msg_ids.insert(event_id.clone());
        }

        let mut answer_root_id = None;
        if nip29_questions::has_answer_rows(&rows) {
            if let Ok(contribution) =
                nip29_questions::AnswerContribution::from_rows(&ev.content, &rows)
            {
                let root_id = contribution.root_event_id().to_string();
                answers_by_root.entry(root_id.clone()).or_default().push(
                    nip29_questions::AnswerBundle {
                        event_id: event_id.clone(),
                        author: from.clone(),
                        created_at,
                        answers: contribution.answers().to_vec(),
                    },
                );
                answer_root_id = Some(root_id);
            }
        }

        pending.push(PendingMessage {
            author_pubkey: ev.pubkey,
            dto: MosaicoMessageDto {
                id: event_id,
                from,
                is_self,
                recipients,
                body: rewrite_nostr_mentions(&ev.content, profiles),
                created_at,
                questions,
                answer: None,
            },
            answer_root_id,
        });
    }

    let mut out = Vec::with_capacity(pending.len());
    for mut item in pending {
        if let Some(root_id) = &item.answer_root_id {
            if question_msg_ids.contains(root_id) {
                continue;
            }
        }
        if !item.dto.questions.is_empty() {
            if let Some(candidates) = answers_by_root.remove(&item.dto.id) {
                item.dto.answer = nip29_questions::select_answer(&item.dto.questions, candidates);
            }
        }
        out.push(FoldedChannelMessage {
            author_pubkey: item.author_pubkey,
            dto: item.dto,
        });
    }
    out.sort_by(|a, b| {
        (a.dto.created_at, a.dto.id.as_str()).cmp(&(b.dto.created_at, b.dto.id.as_str()))
    });
    (out, raw_cursor)
}

impl PathProvider for MosaicoPathProvider {
    fn provider_id(&self) -> &'static str {
        "mosaico"
    }

    fn list_children(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<VirtualPage, PluginError> {
        let rel = validate_rel_path(rel_path)?;
        let opts = Self::parse_options(ctx);
        let all: Vec<VirtualNode> = match rel {
            "" => match opts.view {
                MosaicoViewMode::All => vec![
                    VirtualNode {
                        rel_path: "channels".to_string(),
                        title: "Channels".to_string(),
                        resource_kind: "mosaico.channels_index".to_string(),
                        is_container: true,
                        icon: Some("number".to_string()),
                        badge_text: None,
                        status_tone: None,
                    },
                    VirtualNode {
                        rel_path: "sessions".to_string(),
                        title: "Sessions".to_string(),
                        resource_kind: "mosaico.sessions_index".to_string(),
                        is_container: true,
                        icon: Some("person.2".to_string()),
                        badge_text: None,
                        status_tone: None,
                    },
                ],
                MosaicoViewMode::Channels => self.channel_nodes(&opts)?,
                MosaicoViewMode::Sessions => self.session_nodes(&opts)?,
            },
            "channels" => self.channel_nodes(&opts)?,
            "sessions" => self.session_nodes(&opts)?,
            _ => Vec::new(),
        };

        let offset = cursor
            .and_then(|c| c.parse::<usize>().ok())
            .unwrap_or(0)
            .min(all.len());
        let page_size = limit.clamp(1, 200);
        let end = (offset + page_size).min(all.len());
        let next_cursor = (end < all.len()).then(|| end.to_string());
        Ok(VirtualPage {
            nodes: all[offset..end].to_vec(),
            next_cursor,
        })
    }

    fn stat(&self, ctx: &ProviderContext, rel_path: &str) -> Result<VirtualNode, PluginError> {
        let rel = validate_rel_path(rel_path)?;
        let opts = Self::parse_options(ctx);
        match rel {
            "" => match opts.view {
                MosaicoViewMode::All => Ok(VirtualNode {
                    rel_path: String::new(),
                    title: "Mosaico".to_string(),
                    resource_kind: "mosaico.roster".to_string(),
                    is_container: true,
                    icon: Some("bubble.left.and.text.bubble.right".to_string()),
                    badge_text: None,
                    status_tone: None,
                }),
                MosaicoViewMode::Channels => Ok(VirtualNode {
                    rel_path: String::new(),
                    title: "Channels".to_string(),
                    resource_kind: "mosaico.channels_index".to_string(),
                    is_container: true,
                    icon: Some("number".to_string()),
                    badge_text: None,
                    status_tone: None,
                }),
                MosaicoViewMode::Sessions => Ok(VirtualNode {
                    rel_path: String::new(),
                    title: "Sessions".to_string(),
                    resource_kind: "mosaico.sessions_index".to_string(),
                    is_container: true,
                    icon: Some("person.2".to_string()),
                    badge_text: None,
                    status_tone: None,
                }),
            },
            "channels" => Ok(VirtualNode {
                rel_path: "channels".to_string(),
                title: "Channels".to_string(),
                resource_kind: "mosaico.channels_index".to_string(),
                is_container: true,
                icon: Some("number".to_string()),
                badge_text: None,
                status_tone: None,
            }),
            "sessions" => Ok(VirtualNode {
                rel_path: "sessions".to_string(),
                title: "Sessions".to_string(),
                resource_kind: "mosaico.sessions_index".to_string(),
                is_container: true,
                icon: Some("person.2".to_string()),
                badge_text: None,
                status_tone: None,
            }),
            r if r.starts_with("channels/") => {
                let slug = &r["channels/".len()..];
                Ok(VirtualNode {
                    rel_path: r.to_string(),
                    title: ensure_hash_prefix(slug),
                    resource_kind: "mosaico.channel".to_string(),
                    is_container: false,
                    icon: Some("number".to_string()),
                    badge_text: None,
                    status_tone: None,
                })
            }
            r if r.starts_with("sessions/") => {
                let handle = r["sessions/".len()..].trim_start_matches('@');
                Ok(VirtualNode {
                    rel_path: format!("sessions/{handle}"),
                    title: format!("@{handle}"),
                    resource_kind: "mosaico.session".to_string(),
                    is_container: false,
                    icon: Some("terminal".to_string()),
                    badge_text: None,
                    status_tone: None,
                })
            }
            _ => Err(PluginError::NotFound(rel.to_string())),
        }
    }

    fn read(&self, ctx: &ProviderContext, rel_path: &str) -> Result<ArtifactPayload, PluginError> {
        let rel = validate_rel_path(rel_path)?;
        let opts = Self::parse_options(ctx);

        if rel.is_empty() {
            let channels = self.load_channels(&opts).unwrap_or_default();
            let profiles = self.load_profiles(&opts)?;
            let sessions: Vec<MosaicoSessionSummaryDto> = self
                .load_sessions(&opts, &profiles, &channels)?
                .into_iter()
                .map(|s| s.dto)
                .collect();
            let permanent_agents = self.load_permanent_agents(&opts, &profiles);
            let dto = MosaicoRosterPayloadDto {
                workspace: opts.filters.workspace,
                sessions,
                permanent_agents,
            };
            let bytes = serde_json::to_vec(&dto)
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
            return Ok(ArtifactPayload {
                resource_kind: "mosaico.roster".to_string(),
                content_type: "application/json".to_string(),
                bytes,
                cursor: None,
                capabilities: NodeCapabilities {
                    readable: true,
                    streamable: false,
                    writable: true,
                },
            });
        }

        if let Some(channel) = rel.strip_prefix("channels/") {
            return self.read_channel(&opts, MosaicoChannel::Name(channel));
        }

        if let Some(raw_handle) = rel.strip_prefix("sessions/") {
            let handle = raw_handle.trim_start_matches('@');
            let mut session_opts = opts.clone();
            session_opts.include_stopped_sessions = true;
            let channels = self.load_channels(&session_opts)?;
            let profiles = self.load_profiles(&session_opts)?;
            let sessions = self.load_sessions(&session_opts, &profiles, &channels)?;
            let found = sessions
                .into_iter()
                .find(|s| s.dto.handle.eq_ignore_ascii_case(handle))
                .ok_or_else(|| PluginError::NotFound(format!("session @{handle}")))?;
            let mut seen_ids = HashSet::new();
            let mut messages = Vec::new();
            let mut combined_raw_cursor = RawFeedCursor::default();
            for gid in &found.group_ids {
                if let Ok((ch_msgs, raw_cursor)) = self.fetch_channel_message_dtos(
                    &session_opts,
                    gid,
                    CHAT_BACKFILL_LIMIT,
                    &profiles,
                ) {
                    combined_raw_cursor.merge(&raw_cursor);
                    for m in ch_msgs {
                        let mentions_session = m.from.eq_ignore_ascii_case(&found.dto.handle)
                            || m.recipients
                                .iter()
                                .any(|r| r.eq_ignore_ascii_case(&found.dto.handle))
                            || m.body.contains(&found.dto.handle);
                        if mentions_session && seen_ids.insert(m.id.clone()) {
                            messages.push(m);
                        }
                    }
                }
            }
            messages
                .sort_by(|a, b| (a.created_at, a.id.as_str()).cmp(&(b.created_at, b.id.as_str())));
            let session_cursor = format!(
                "{}:{}:{}:{}",
                combined_raw_cursor.format_token(),
                found.dto.state,
                found.dto.title,
                found.dto.activity
            );
            let dto = MosaicoSessionPayloadDto {
                handle: found.dto.handle,
                agent: found.dto.agent,
                state: found.dto.state,
                title: found.dto.title,
                activity: found.dto.activity,
                host: found.dto.host,
                channels: found.dto.channels,
                messages,
            };
            let bytes = serde_json::to_vec(&dto)
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
            return Ok(ArtifactPayload {
                resource_kind: "mosaico.session".to_string(),
                content_type: "application/json".to_string(),
                bytes,
                cursor: Some(session_cursor),
                capabilities: NodeCapabilities {
                    readable: true,
                    streamable: true,
                    writable: true,
                },
            });
        }

        if rel == "channels" || rel == "sessions" {
            let page = self.list_children(ctx, rel, None, 200)?;
            let bytes = serde_json::to_vec(&page)
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
            return Ok(ArtifactPayload {
                resource_kind: if rel == "channels" {
                    "mosaico.channels_index".to_string()
                } else {
                    "mosaico.sessions_index".to_string()
                },
                content_type: "application/json".to_string(),
                bytes,
                cursor: None,
                capabilities: NodeCapabilities {
                    readable: true,
                    streamable: false,
                    writable: false,
                },
            });
        }

        Err(PluginError::NotFound(rel.to_string()))
    }

    fn poll_delta(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        since_cursor: Option<&str>,
        timeout: Duration,
    ) -> Result<Option<ProviderDelta>, PluginError> {
        let target = MosaicoReadTarget::mounted(ctx, validate_rel_path(rel_path)?);
        self.poll_target(&Self::parse_options(ctx), target, since_cursor, timeout)
    }

    fn invoke(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        action: ProviderAction,
    ) -> Result<ProviderActionResult, PluginError> {
        let target = MosaicoReadTarget::mounted(ctx, validate_rel_path(rel_path)?);
        self.invoke_target(
            &Self::parse_options(ctx),
            target,
            MosaicoActionOrigin::Mounted,
            action,
        )
    }
}

impl MosaicoPathProvider {
    fn read_target(
        &self,
        opts: &MosaicoMountOptions,
        target: MosaicoReadTarget<'_>,
    ) -> Result<ArtifactPayload, PluginError> {
        match target {
            MosaicoReadTarget::Channel(slug) => self.read_channel(opts, slug),
            MosaicoReadTarget::Mounted { context, path } => self.read(context, path),
        }
    }

    fn channel_group_id(
        &self,
        target: MosaicoChannel<'_>,
        channels: &[ResolvedChannel],
    ) -> Result<String, PluginError> {
        match target {
            MosaicoChannel::GroupID(id) => Ok(id.to_string()),
            MosaicoChannel::Name(name) => self.resolve_group_id(name, channels).ok_or_else(|| {
                PluginError::NotFound(format!("channel {}", ensure_hash_prefix(name)))
            }),
        }
    }

    fn read_channel(
        &self,
        opts: &MosaicoMountOptions,
        target: MosaicoChannel<'_>,
    ) -> Result<ArtifactPayload, PluginError> {
        let channels = self.load_channels(opts)?;
        let profiles = self.load_profiles(opts)?;
        let group_id = self.channel_group_id(target, &channels)?;
        let channel_definition = channels.iter().find(|c| c.group_id == group_id);
        let about = channel_definition
            .map(|c| c.about.clone())
            .unwrap_or_default();
        let channel_display = channel_definition
            .map(|c| c.display_path.clone())
            .unwrap_or_else(|| "Mosaico Channel".to_string());
        let (messages, raw_cursor) =
            self.fetch_channel_message_dtos(&opts, &group_id, CHAT_BACKFILL_LIMIT, &profiles)?;
        let sessions = self
            .load_sessions(&opts, &profiles, &channels)
            .unwrap_or_default();
        let online_agents: Vec<MosaicoSessionSummaryDto> = sessions
            .into_iter()
            .filter(|session| session.dto.running && session.group_ids.contains(&group_id))
            .map(|session| session.dto)
            .collect();
        let cursor_token = raw_cursor.format_token();
        let dto = MosaicoChannelPayloadDto {
            channel: channel_display,
            about,
            online_agents,
            messages,
        };
        let bytes =
            serde_json::to_vec(&dto).map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        Ok(ArtifactPayload {
            resource_kind: "mosaico.channel".to_string(),
            content_type: "application/json".to_string(),
            bytes,
            cursor: Some(cursor_token),
            capabilities: NodeCapabilities {
                readable: true,
                streamable: true,
                writable: true,
            },
        })
    }

    fn poll_target(
        &self,
        opts: &MosaicoMountOptions,
        destination: MosaicoReadTarget<'_>,
        since_cursor: Option<&str>,
        timeout: Duration,
    ) -> Result<Option<ProviderDelta>, PluginError> {
        // Check immediately for updates that arrived between `read()` and `poll_delta()`
        // (avoids losing edge-triggered `Notify` wakeups).
        if since_cursor.is_some() {
            let current = self.read_target(opts, destination)?;
            if current.cursor.as_deref() != since_cursor {
                let cursor = current
                    .cursor
                    .clone()
                    .unwrap_or_else(|| since_cursor.unwrap_or_default().to_string());
                return Ok(Some(ProviderDelta {
                    cursor,
                    kind: DeltaKind::Refresh,
                    payload: Some(current),
                }));
            }
        }

        let channels = self.load_channels(&opts)?;
        let (group_ids, include_statuses) = if let Some(channel) = destination.channel() {
            (vec![self.channel_group_id(channel, &channels)?], false)
        } else if let Some(raw_handle) = destination.session() {
            let handle = raw_handle.trim_start_matches('@');
            let mut session_opts = opts.clone();
            session_opts.include_stopped_sessions = true;
            let profiles = self.load_profiles(&session_opts)?;
            let sessions = self.load_sessions(&session_opts, &profiles, &channels)?;
            let found = sessions
                .into_iter()
                .find(|s| s.dto.handle.eq_ignore_ascii_case(handle))
                .ok_or_else(|| PluginError::NotFound(format!("session @{handle}")))?;
            (found.group_ids, true)
        } else {
            return Ok(None);
        };

        let _ = self.client.wait_any_change(
            opts.relay.as_deref(),
            &group_ids,
            include_statuses,
            timeout,
        )?;

        let refreshed = self.read_target(opts, destination)?;
        if refreshed.cursor.as_deref() == since_cursor {
            return Ok(None);
        }
        let cursor = refreshed
            .cursor
            .clone()
            .unwrap_or_else(|| since_cursor.unwrap_or_default().to_string());
        Ok(Some(ProviderDelta {
            cursor,
            kind: DeltaKind::Refresh,
            payload: Some(refreshed),
        }))
    }

    fn invoke_target(
        &self,
        opts: &MosaicoMountOptions,
        destination: MosaicoReadTarget<'_>,
        origin: MosaicoActionOrigin<'_>,
        action: ProviderAction,
    ) -> Result<ProviderActionResult, PluginError> {
        let payload: Value = serde_json::from_str(&action.payload_json)
            .map_err(|e| PluginError::InvalidAction(format!("invalid payload_json: {e}")))?;

        match action.action_id.as_str() {
            "send_to_session" => {
                let target = payload
                    .get("target")
                    .and_then(Value::as_str)
                    .map(|s| s.trim().trim_start_matches('@'))
                    .filter(|s| !s.is_empty())
                    .or(origin.default_recipient())
                    .ok_or_else(|| {
                        PluginError::InvalidAction("missing target handle".to_string())
                    })?;
                let message = payload
                    .get("message")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| PluginError::InvalidAction("missing message".to_string()))?;

                let mut session_opts = opts.clone();
                session_opts.include_stopped_sessions = true;
                let channels = self.load_channels(&session_opts)?;
                let profiles = self.load_profiles(&session_opts)?;
                let sessions = self.load_sessions(&session_opts, &profiles, &channels)?;

                let target_session = sessions
                    .iter()
                    .find(|s| s.dto.handle.eq_ignore_ascii_case(target));
                let target_pk = target_session
                    .map(|s| s.pubkey)
                    .or_else(|| {
                        profiles
                            .values()
                            .find(|p| !p.is_backend && p.handle.eq_ignore_ascii_case(target))
                            .map(|p| p.pubkey)
                    })
                    .or_else(|| PublicKey::from_hex(target).ok())
                    .ok_or_else(|| {
                        PluginError::NotFound(format!(
                            "Mosaico session @{target} not found on relay"
                        ))
                    })?;

                let group_id = if let Some(channel) = destination.channel() {
                    self.channel_group_id(channel, &channels)?
                } else if let Some(gid) = target_session.and_then(|s| s.group_ids.first().cloned())
                {
                    gid
                } else {
                    return Err(PluginError::InvalidAction(format!(
                        "Cannot determine NIP-29 channel for @{target}"
                    )));
                };

                let event_id = self.publish_session_mention(
                    opts.relay.as_deref(),
                    &group_id,
                    target,
                    target_pk,
                    message,
                )?;
                let updated = self.read_target(opts, destination).ok();
                Ok(ProviderActionResult {
                    ok: true,
                    message: Some(match displayed_agent_handle(target) {
                        Some(handle) => format!("Sent to @{handle} ({event_id})"),
                        None => format!("Sent to the linked agent ({event_id})"),
                    }),
                    updated_payload: updated,
                })
            }
            "dispatch_agent" => {
                if matches!(origin, MosaicoActionOrigin::DirectChannel { .. }) {
                    return Err(PluginError::InvalidAction(
                        "Agent dispatch requires a mounted Mosaico view.".into(),
                    ));
                }
                let target = payload
                    .get("target")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| {
                        PluginError::InvalidAction("missing target agent".to_string())
                    })?;
                let workspace = payload
                    .get("workspace")
                    .and_then(Value::as_str)
                    .map(|s| strip_hash_prefix(s).trim())
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| PluginError::InvalidAction("missing workspace".to_string()))?;
                let message = payload
                    .get("message")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| PluginError::InvalidAction("missing message".to_string()))?;

                let channels = self.load_channels(&opts)?;
                let profiles = self.load_profiles(&opts)?;

                let backend = Self::find_backend_for_agent(&profiles, target, Some(workspace))
                    .ok_or_else(|| {
                        PluginError::NotFound(format!(
                            "No Mosaico backend advertising agent `{target}` for workspace `{workspace}`"
                        ))
                    })?;

                let route_group_id = self
                    .resolve_group_id(workspace, &channels)
                    .unwrap_or_else(|| strip_hash_prefix(workspace).to_string());
                let mut extra_channels: Vec<String> = payload
                    .get("channels")
                    .and_then(Value::as_array)
                    .map(|arr| {
                        arr.iter()
                            .filter_map(Value::as_str)
                            .map(|c| {
                                self.resolve_group_id(c, &channels)
                                    .unwrap_or_else(|| strip_hash_prefix(c).to_string())
                            })
                            .collect()
                    })
                    .unwrap_or_default();
                if extra_channels.is_empty() {
                    extra_channels.push(route_group_id.clone());
                }

                let (dispatch_event_id, prompt_event_id, _) = self.dispatch_to_backend_agent(
                    opts.relay.as_deref(),
                    backend.pubkey,
                    target,
                    workspace,
                    &route_group_id,
                    &extra_channels,
                    message,
                )?;

                Ok(ProviderActionResult {
                    ok: true,
                    message: Some(format!(
                        "Dispatched @{target} ({dispatch_event_id}, prompt {prompt_event_id})"
                    )),
                    updated_payload: None,
                })
            }
            "answer_question" => {
                let question_event_id = payload
                    .get("question_event_id")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| {
                        PluginError::InvalidAction("missing question_event_id".to_string())
                    })?;
                let answers_val = payload
                    .get("answers")
                    .ok_or_else(|| PluginError::InvalidAction("missing answers".to_string()))?;
                let answers: Vec<nip29_questions::QuestionAnswer> =
                    serde_json::from_value(answers_val.clone()).map_err(|e| {
                        PluginError::InvalidAction(format!("invalid answers payload: {e}"))
                    })?;

                let mut session_opts = opts.clone();
                session_opts.include_stopped_sessions = true;
                let channels = self.load_channels(&session_opts)?;
                let profiles = self.load_profiles(&session_opts)?;

                let candidate_group_ids: Vec<String> = if let Some(channel) = destination.channel()
                {
                    vec![self.channel_group_id(channel, &channels)?]
                } else if let Some(raw_handle) = destination.session() {
                    let handle = raw_handle.trim_start_matches('@');
                    let sessions = self.load_sessions(&session_opts, &profiles, &channels)?;
                    let found = sessions
                        .into_iter()
                        .find(|s| s.dto.handle.eq_ignore_ascii_case(handle))
                        .ok_or_else(|| PluginError::NotFound(format!("session @{handle}")))?;
                    found.group_ids
                } else {
                    return Err(PluginError::InvalidAction(
                        "answer_question requires a channel or session path".to_string(),
                    ));
                };

                let mut matched: Option<(String, Arc<Event>)> = None;
                for gid in &candidate_group_ids {
                    let events = self.client.fetch_channel_messages(
                        opts.relay.as_deref(),
                        gid,
                        CHAT_BACKFILL_LIMIT,
                    )?;
                    if let Some(ev) = events
                        .into_iter()
                        .find(|ev| ev.id.to_hex() == question_event_id)
                    {
                        matched = Some((gid.clone(), ev));
                        break;
                    }
                }
                let (target_group_id, question_event) = matched.ok_or_else(|| {
                    PluginError::NotFound(format!(
                        "question event {question_event_id} not found in channel cache"
                    ))
                })?;

                let rows = event_tag_rows(&question_event);
                let questions = nip29_questions::parse_questions(&rows).unwrap_or_default();
                if questions.is_empty() {
                    return Err(PluginError::InvalidAction(format!(
                        "event {question_event_id} does not contain valid structured questions"
                    )));
                }
                if !nip29_questions::valid_question_answers(&questions, &answers) {
                    return Err(PluginError::InvalidAction(
                        "answers failed validation against question schema".to_string(),
                    ));
                }

                let formatted = nip29_questions::format_answer_content(&questions, &answers);
                let author_handle = profiles
                    .get(&question_event.pubkey)
                    .map(|p| p.handle.as_str())
                    .filter(|h| !h.is_empty());
                let raw_content = match author_handle {
                    Some(handle) => format!("@{handle} {formatted}"),
                    None => formatted,
                };
                let content = truncate_chars(&raw_content, nip29_questions::MAX_CONTENT_CHARS);

                let contribution =
                    nip29_questions::AnswerContribution::new(question_event_id, content, answers)
                        .map_err(|e| PluginError::InvalidAction(e.to_string()))?;

                let mut draft = EventBuilder::new()
                    .kind(KIND_CHAT)
                    .set_content(contribution.content().to_string())
                    .tag(custom_tag("p", [question_event.pubkey.to_hex()]));
                for row in contribution.ordered_rows() {
                    if let Some((tag_name, rest)) = row.split_first() {
                        draft = draft.tag(custom_tag(tag_name, rest.iter().cloned()));
                    }
                }

                let event_id = self.client.publish_group_event(
                    opts.relay.as_deref(),
                    &target_group_id,
                    draft,
                )?;
                let updated = self.read_target(opts, destination).ok();
                Ok(ProviderActionResult {
                    ok: true,
                    message: Some(format!("Answered question ({event_id})")),
                    updated_payload: updated,
                })
            }
            other => Err(PluginError::InvalidAction(format!(
                "unsupported Mosaico action: {other}"
            ))),
        }
    }
}

#[derive(Debug, Default, Clone, PartialEq, Eq)]
struct RawFeedCursor {
    max_ts: u64,
    max_id: String,
    count: usize,
    id_digest: u64,
}

impl RawFeedCursor {
    fn observe(&mut self, created_at: u64, event_id: &str) {
        if (created_at, event_id) > (self.max_ts, self.max_id.as_str()) {
            self.max_ts = created_at;
            self.max_id = event_id.to_string();
        }
        self.count += 1;
        self.id_digest ^= fnv1a_64(event_id.as_bytes());
    }

    fn merge(&mut self, other: &Self) {
        if (other.max_ts, other.max_id.as_str()) > (self.max_ts, self.max_id.as_str()) {
            self.max_ts = other.max_ts;
            self.max_id = other.max_id.clone();
        }
        self.count += other.count;
        self.id_digest ^= other.id_digest;
    }

    fn format_token(&self) -> String {
        format!(
            "{}:{}:{}:{:016x}",
            self.max_ts, self.max_id, self.count, self.id_digest
        )
    }
}

fn fnv1a_64(bytes: &[u8]) -> u64 {
    let mut hash: u64 = 0xcbf29ce484222325;
    for &b in bytes {
        hash ^= u64::from(b);
        hash = hash.wrapping_mul(0x00000100000001b3);
    }
    hash
}

fn truncate_chars(value: &str, max_chars: usize) -> String {
    value.chars().take(max_chars).collect()
}

fn event_tag_rows(event: &Event) -> Vec<Vec<String>> {
    event.tags.iter().map(|t| t.as_slice().to_vec()).collect()
}

fn now_unix_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn short_pubkey(pk: &PublicKey) -> String {
    let hex = pk.to_hex();
    hex.chars().take(12).collect()
}

fn is_live_state(state: &str) -> bool {
    matches!(state, "working" | "idle" | "suspended")
}

fn merge_profile_events(by_pk: &mut HashMap<PublicKey, DecodedProfile>, events: Vec<Arc<Event>>) {
    for ev in events {
        let decoded = decode_profile(&ev);
        match by_pk.get(&ev.pubkey) {
            Some(prev) if prev.created_at > decoded.created_at => {}
            _ => {
                by_pk.insert(ev.pubkey, decoded);
            }
        }
    }
}

fn collect_referenced_pubkeys(events: &[Arc<Event>]) -> Vec<PublicKey> {
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    let mut push = |pk: PublicKey| {
        if seen.insert(pk) {
            out.push(pk);
        }
    };
    for ev in events {
        push(ev.pubkey);
        for hex_pk in all_tag_values(ev, "p") {
            if let Ok(pk) = PublicKey::from_hex(&hex_pk) {
                push(pk);
            }
        }
        let mut rest = ev.content.as_str();
        while let Some(idx) = rest.find("nostr:npub1") {
            let after_prefix = &rest[idx + "nostr:".len()..];
            let token_len = after_prefix
                .bytes()
                .take_while(|b| b.is_ascii_alphanumeric())
                .count();
            let bech32 = &after_prefix[..token_len];
            if let Ok(Nip19::Npub(pk)) = fava_nip19::decode(bech32) {
                push(pk);
            }
            rest = &after_prefix[token_len..];
        }
    }
    out
}

fn resolve_handle_for_pubkey(
    pk: &PublicKey,
    profiles: &HashMap<PublicKey, DecodedProfile>,
) -> String {
    if let Some(profile) = profiles.get(pk) {
        let trimmed = profile.handle.trim();
        if !trimmed.is_empty() && !trimmed.starts_with("npub1") {
            return trimmed.to_string();
        }
        let slug = profile.agent_slug.trim();
        if !slug.is_empty() {
            let suffix: String = pk.to_hex().chars().take(6).collect();
            return format!("{slug}-{suffix}");
        }
    }
    short_pubkey(pk)
}

/// Rewrites `nostr:npub1...` mentions in chat text into `@<handle>` using known
/// `kind:0` profiles so Spiti+ renders human-readable handles instead of raw Bech32.
fn rewrite_nostr_mentions(body: &str, profiles: &HashMap<PublicKey, DecodedProfile>) -> String {
    let mut out = String::with_capacity(body.len());
    let mut rest = body;
    while let Some(idx) = rest.find("nostr:npub1") {
        out.push_str(&rest[..idx]);
        let after_prefix = &rest[idx + "nostr:".len()..];
        let token_len = after_prefix
            .bytes()
            .take_while(|b| b.is_ascii_alphanumeric())
            .count();
        let bech32 = &after_prefix[..token_len];
        if let Ok(Nip19::Npub(pk)) = fava_nip19::decode(bech32) {
            out.push('@');
            out.push_str(&resolve_handle_for_pubkey(&pk, profiles));
        } else {
            out.push_str(&rest[idx..idx + "nostr:".len() + token_len]);
        }
        rest = &after_prefix[token_len..];
    }
    out.push_str(rest);
    out
}

fn infer_agent_from_handle(handle: &str) -> String {
    handle
        .rsplit('-')
        .next()
        .filter(|s| !s.is_empty())
        .unwrap_or(handle)
        .to_string()
}

fn decode_profile(event: &Event) -> DecodedProfile {
    let host = first_tag_value(event, "host")
        .unwrap_or_default()
        .to_string();
    let is_backend = has_tag(event, "backend");
    let agent_slug = first_tag_value(event, "agent-slug")
        .unwrap_or_default()
        .to_string();
    let name = serde_json::from_str::<Value>(&event.content)
        .ok()
        .and_then(|v| {
            ["display_name", "name"].into_iter().find_map(|k| {
                v.get(k)
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(ToString::to_string)
            })
        })
        .unwrap_or_default();

    let agents = if is_backend {
        event
            .tags
            .iter()
            .filter_map(|t| {
                let s = t.as_slice();
                if s.first().map(String::as_str) != Some("agent") {
                    return None;
                }
                let slug = s.get(1)?.trim().to_string();
                if slug.is_empty() {
                    return None;
                }
                let desc = s.get(2).cloned().unwrap_or_default();
                Some((slug, desc))
            })
            .collect()
    } else {
        Vec::new()
    };

    let workspaces = if is_backend {
        all_tag_values(event, "workspace")
    } else {
        Vec::new()
    };

    let workspace = if is_backend {
        String::new()
    } else {
        first_tag_value(event, "workspace")
            .unwrap_or_default()
            .to_string()
    };

    DecodedProfile {
        pubkey: event.pubkey,
        handle: name,
        agent_slug,
        host,
        workspace,
        is_backend,
        agents,
        workspaces,
        created_at: event.created_at.as_secs(),
    }
}

fn decode_status(event: &Event) -> DecodedStatus {
    let channels_h = all_tag_values(event, "h");
    let title = first_tag_value(event, "title")
        .unwrap_or_default()
        .to_string();
    let state = first_tag_value(event, "state")
        .unwrap_or("offline")
        .to_string();
    let host = first_tag_value(event, "host")
        .unwrap_or_default()
        .to_string();
    let workspace = first_tag_value(event, "workspace")
        .unwrap_or_default()
        .to_string();
    let slug_hint = first_tag_value(event, "slug")
        .unwrap_or_default()
        .to_string();
    let expiration = first_tag_value(event, "expiration")
        .and_then(|s| s.parse::<u64>().ok())
        .unwrap_or(0);

    DecodedStatus {
        channels_h,
        title,
        activity: event.content.clone(),
        state,
        host,
        workspace,
        slug_hint,
        expiration,
        created_at: event.created_at.as_secs(),
    }
}

fn resolve_channel_paths(metas: &[SimpleGroupMetadata]) -> Vec<ResolvedChannel> {
    let by_id: HashMap<&str, &SimpleGroupMetadata> =
        metas.iter().map(|m| (m.id.as_str(), m)).collect();
    let mut parents_with_children: HashSet<&str> = HashSet::new();
    for m in metas {
        if let Some(parent) = m.parent.as_deref().filter(|p| !p.is_empty()) {
            parents_with_children.insert(parent);
        }
        if !m.children.is_empty() {
            parents_with_children.insert(m.id.as_str());
        }
    }

    let mut out = Vec::with_capacity(metas.len());
    for m in metas {
        let mut parts: Vec<String> = Vec::new();
        let mut seen: HashSet<&str> = HashSet::new();
        let mut cur: Option<&SimpleGroupMetadata> = Some(m);
        while let Some(node) = cur {
            if !seen.insert(node.id.as_str()) {
                break;
            }
            let segment = node
                .name
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .unwrap_or(node.id.as_str());
            parts.push(segment.to_string());
            cur = node
                .parent
                .as_deref()
                .filter(|p| !p.is_empty())
                .and_then(|pid| by_id.get(pid).copied());
        }
        parts.reverse();
        let display_path = format!("#{}", parts.join("/"));
        out.push(ResolvedChannel {
            group_id: m.id.clone(),
            display_path,
            about: m.about.clone().unwrap_or_default(),
            has_children: parents_with_children.contains(m.id.as_str()),
        });
    }
    out.sort_by(|a, b| a.display_path.cmp(&b.display_path));
    out
}

fn display_harness_name(harness: &str) -> String {
    match harness.to_ascii_lowercase().as_str() {
        "agy" => "AGY".to_string(),
        "codex" => "Codex".to_string(),
        "goose" => "Goose".to_string(),
        "grok" => "Grok".to_string(),
        "pi" => "Pi".to_string(),
        "claude" | "claude_code" | "claudecode" => "Claude".to_string(),
        "opencode" => "OpenCode".to_string(),
        "hermes" => "Hermes".to_string(),
        "kimi" => "Kimi".to_string(),
        other if !other.is_empty() => other.to_string(),
        _ => "Mosaico".to_string(),
    }
}

fn tone_for_state(state: &str) -> StatusTone {
    match state {
        "working" => StatusTone::Active,
        "suspended" => StatusTone::Warning,
        _ => StatusTone::Neutral,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use fava_nip19::Nip19;
    use fava_primitives::{RelayUrl, Timestamp};
    use fava_simple_groups::KIND_SIMPLE_GROUP_METADATA;
    use fava_transport_mock::MockTransport;

    use crate::client::{KIND_PROFILE, KIND_STATUS};

    fn sign_event(signer: &LocalSigner, draft: EventBuilder) -> Event {
        let rt = tokio::runtime::Runtime::new().unwrap();
        rt.block_on(signer.sign(draft)).unwrap()
    }

    #[test]
    fn resolves_nested_channel_paths_from_nip29_metadata() {
        let relay_signer = LocalSigner::generate();
        let root_ev = sign_event(
            &relay_signer,
            EventBuilder::new()
                .kind(KIND_SIMPLE_GROUP_METADATA)
                .tag(custom_tag("d", ["household"]))
                .tag(custom_tag("name", ["household"]))
                .tag(custom_tag("about", ["Root"])),
        );
        let child_ev = sign_event(
            &relay_signer,
            EventBuilder::new()
                .kind(KIND_SIMPLE_GROUP_METADATA)
                .tag(custom_tag("d", ["household.android"]))
                .tag(custom_tag("name", ["android"]))
                .tag(custom_tag("parent", ["household"]))
                .tag(custom_tag("about", ["Android parity"])),
        );
        let metas = vec![
            SimpleGroupMetadata::from_event(&root_ev).unwrap(),
            SimpleGroupMetadata::from_event(&child_ev).unwrap(),
        ];
        let resolved = resolve_channel_paths(&metas);
        assert_eq!(resolved.len(), 2);
        assert_eq!(resolved[0].display_path, "#household");
        assert!(resolved[0].has_children);
        assert_eq!(resolved[1].display_path, "#household/android");
        assert_eq!(resolved[1].group_id, "household.android");
        assert!(!resolved[1].has_children);
    }

    #[test]
    fn lists_channels_sessions_messages_and_publishes_via_fava2_mock_relay() {
        let relay_url = "wss://nip29.test.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);

        let relay_signer = LocalSigner::generate();
        let backend_signer = LocalSigner::generate();
        let agent_signer = LocalSigner::generate();
        let operator_signer = LocalSigner::generate();
        let operator_nsec =
            fava_nip19::encode(&Nip19::Nsec(operator_signer.private_key_bytes())).unwrap();

        mock_relay.store([
            // 1. Seed NIP-29 kind:39000 group metadata
            sign_event(
                &relay_signer,
                EventBuilder::new()
                    .kind(KIND_SIMPLE_GROUP_METADATA)
                    .created_at(Timestamp::from_secs(100))
                    .tag(custom_tag("d", ["household"]))
                    .tag(custom_tag("name", ["household"]))
                    .tag(custom_tag("about", ["Root"])),
            ),
            sign_event(
                &relay_signer,
                EventBuilder::new()
                    .kind(KIND_SIMPLE_GROUP_METADATA)
                    .created_at(Timestamp::from_secs(100))
                    .tag(custom_tag("d", ["household.android"]))
                    .tag(custom_tag("name", ["android"]))
                    .tag(custom_tag("parent", ["household"]))
                    .tag(custom_tag("about", ["Android parity"])),
            ),
            // 2. Seed backend kind:0 profile advertising permanent agents
            sign_event(
                &backend_signer,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(100))
                    .set_content(r#"{"name":"mosaico-local"}"#)
                    .tag(custom_tag("host", ["m3"]))
                    .tag(custom_tag("backend", [] as [&str; 0]))
                    .tag(custom_tag("agent", ["work-organizer-pi", "Kanban triage"]))
                    .tag(custom_tag("workspace", ["household"])),
            ),
            // 3. Seed live agent session kind:0 + kind:30315 status
            sign_event(
                &agent_signer,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(100))
                    .set_content(r#"{"name":"quill-964-agy"}"#)
                    .tag(custom_tag("host", ["m3"]))
                    .tag(custom_tag("agent-slug", ["agy"]))
                    .tag(custom_tag("workspace", ["household"])),
            ),
            sign_event(
                &agent_signer,
                EventBuilder::new()
                    .kind(KIND_STATUS)
                    .created_at(Timestamp::from_secs(101))
                    .set_content("Working on Fava2 NIP-29")
                    .tag(custom_tag("d", ["status"]))
                    .tag(custom_tag("h", ["household"]))
                    .tag(custom_tag("title", ["Plugin architecture"]))
                    .tag(custom_tag("state", ["working"]))
                    .tag(custom_tag("host", ["m3"]))
                    .tag(custom_tag("workspace", ["household"])),
            ),
            // 4. Seed kind:9 messages in #household and #household/android
            sign_event(
                &agent_signer,
                EventBuilder::new()
                    .kind(KIND_CHAT)
                    .created_at(Timestamp::from_secs(102))
                    .set_content("Root msg")
                    .tag(custom_tag("h", ["household"])),
            ),
            sign_event(
                &agent_signer,
                EventBuilder::new()
                    .kind(KIND_CHAT)
                    .created_at(Timestamp::from_secs(103))
                    .set_content("Subchannel msg")
                    .tag(custom_tag("h", ["household.android"])),
            ),
        ]);

        let client = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some(relay_url.to_string()),
                nsec: Some(operator_nsec),
            },
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        ));
        let provider = MosaicoPathProvider::new(client);
        let ctx = ProviderContext {
            group_id: "g1".to_string(),
            mount_id: "m1".to_string(),
            options_json: r#"{"workspace":"household"}"#.to_string(),
        };

        let root = provider.list_children(&ctx, "", None, 50).unwrap();
        assert_eq!(root.nodes.len(), 2);

        let channels = provider.list_children(&ctx, "channels", None, 50).unwrap();
        assert_eq!(channels.nodes.len(), 2);
        assert_eq!(channels.nodes[0].rel_path, "channels/household");
        assert_eq!(channels.nodes[1].rel_path, "channels/household/android");

        // Exact channel filtering prevents #household/android messages leaking into #household
        let payload = provider.read(&ctx, "channels/household").unwrap();
        let dto: MosaicoChannelPayloadDto = serde_json::from_slice(&payload.bytes).unwrap();
        assert_eq!(dto.channel, "#household");
        assert_eq!(dto.messages.len(), 1);
        assert_eq!(dto.messages[0].body, "Root msg");
        assert_eq!(dto.messages[0].from, "quill-964-agy");

        // Roster includes both live sessions and permanent agents
        let roster_payload = provider.read(&ctx, "").unwrap();
        let roster: MosaicoRosterPayloadDto =
            serde_json::from_slice(&roster_payload.bytes).unwrap();
        assert_eq!(roster.sessions.len(), 1);
        assert_eq!(roster.sessions[0].handle, "quill-964-agy");
        assert_eq!(roster.permanent_agents.len(), 1);
        assert_eq!(roster.permanent_agents[0].slug, "work-organizer-pi");

        // Write-back publishes signed kind:9 directly into NIP-29 group via Fava2
        let send_res = provider
            .invoke(
                &ctx,
                "channels/household",
                ProviderAction {
                    action_id: "send_to_session".to_string(),
                    payload_json: r#"{"target":"quill-964-agy","message":"ship it"}"#.to_string(),
                },
            )
            .unwrap();
        assert!(send_res.ok);

        // Catalog discovers workspaces and channels directly from the relay without a mount
        let catalog = provider.load_catalog(None).unwrap();
        assert_eq!(catalog.workspaces, vec!["household".to_string()]);
        assert_eq!(catalog.channels.len(), 2);
        assert_eq!(catalog.channels[0].path, "#household");
        assert_eq!(catalog.channels[0].workspace, "household");
        assert_eq!(catalog.channels[0].about, "Root");
        assert_eq!(catalog.channels[1].path, "#household/android");
        assert_eq!(catalog.channels[1].workspace, "household");
        assert_eq!(catalog.channels[1].about, "Android parity");
    }

    fn build_question_event(
        signer: &LocalSigner,
        group_id: &str,
        created_at: u64,
        content: &str,
        questions: &[nip29_questions::Question],
    ) -> Event {
        let mut draft = EventBuilder::new()
            .kind(KIND_CHAT)
            .created_at(Timestamp::from_secs(created_at))
            .set_content(content.to_string())
            .tag(custom_tag("h", [group_id]));
        for row in nip29_questions::encode_questions(questions).unwrap() {
            let (tag_name, rest) = row.split_first().unwrap();
            draft = draft.tag(custom_tag(tag_name, rest.iter().cloned()));
        }
        sign_event(signer, draft)
    }

    fn build_answer_event(
        signer: &LocalSigner,
        group_id: &str,
        created_at: u64,
        target_pk: &PublicKey,
        root_event_id: &str,
        content: &str,
        answers: Vec<nip29_questions::QuestionAnswer>,
    ) -> Event {
        let contribution =
            nip29_questions::AnswerContribution::new(root_event_id, content, answers).unwrap();
        let mut draft = EventBuilder::new()
            .kind(KIND_CHAT)
            .created_at(Timestamp::from_secs(created_at))
            .set_content(contribution.content().to_string())
            .tag(custom_tag("h", [group_id]))
            .tag(custom_tag("p", [target_pk.to_hex()]));
        for row in contribution.ordered_rows() {
            let (tag_name, rest) = row.split_first().unwrap();
            draft = draft.tag(custom_tag(tag_name, rest.iter().cloned()));
        }
        sign_event(signer, draft)
    }

    fn sample_single_choice_question() -> nip29_questions::Question {
        nip29_questions::Question {
            id: "deploy".to_string(),
            kind: nip29_questions::QuestionKind::SingleChoice,
            short_title: "Deploy".to_string(),
            title: "Ship to TestFlight?".to_string(),
            description: Some("Build 42 passed all checks.".to_string()),
            options: vec![
                nip29_questions::QuestionOption {
                    id: "yes".to_string(),
                    title: "Ship now".to_string(),
                    description: Some("Upload to TestFlight".to_string()),
                },
                nip29_questions::QuestionOption {
                    id: "no".to_string(),
                    title: "Hold".to_string(),
                    description: None,
                },
            ],
        }
    }

    #[test]
    fn projects_questions_folds_answers_deterministically_and_advances_pre_folding_cursor() {
        let relay_url = "wss://nip29.questions.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);

        let relay_signer = LocalSigner::generate();
        let agent_signer = LocalSigner::generate();
        let operator_signer = LocalSigner::generate();
        let operator_nsec =
            fava_nip19::encode(&Nip19::Nsec(operator_signer.private_key_bytes())).unwrap();

        let q1 = build_question_event(
            &agent_signer,
            "household",
            100,
            "Ready to ship?",
            &[sample_single_choice_question()],
        );
        let q1_id = q1.id.to_hex();
        let later_msg = sign_event(
            &agent_signer,
            EventBuilder::new()
                .kind(KIND_CHAT)
                .created_at(Timestamp::from_secs(105))
                .set_content("Still standing by")
                .tag(custom_tag("h", ["household"])),
        );
        let orphan_root = "a".repeat(64);
        let orphan_answer = build_answer_event(
            &operator_signer,
            "household",
            106,
            &agent_signer.public_key(),
            &orphan_root,
            "@quill-964-agy Deploy: Hold",
            vec![nip29_questions::QuestionAnswer {
                question_id: "deploy".to_string(),
                values: vec!["no".to_string()],
            }],
        );

        mock_relay.store([
            sign_event(
                &relay_signer,
                EventBuilder::new()
                    .kind(KIND_SIMPLE_GROUP_METADATA)
                    .created_at(Timestamp::from_secs(90))
                    .tag(custom_tag("d", ["household"]))
                    .tag(custom_tag("name", ["household"])),
            ),
            sign_event(
                &agent_signer,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(90))
                    .set_content(r#"{"name":"quill-964-agy"}"#),
            ),
            sign_event(
                &operator_signer,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(90))
                    .set_content(r#"{"name":"pablo"}"#),
            ),
            q1,
            later_msg,
            orphan_answer,
        ]);

        let client = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some(relay_url.to_string()),
                nsec: Some(operator_nsec),
            },
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        ));
        let provider = MosaicoPathProvider::new(client);
        let ctx = ProviderContext {
            group_id: "g1".to_string(),
            mount_id: "m1".to_string(),
            options_json: r#"{"workspace":"household"}"#.to_string(),
        };

        // Initial read: q1 is unanswered, orphan answer remains visible.
        let initial = provider.read(&ctx, "channels/household").unwrap();
        let initial_cursor = initial.cursor.clone().unwrap();
        let dto: MosaicoChannelPayloadDto = serde_json::from_slice(&initial.bytes).unwrap();
        assert_eq!(dto.messages.len(), 3);
        assert_eq!(dto.messages[0].id, q1_id);
        assert_eq!(dto.messages[0].questions.len(), 1);
        assert!(dto.messages[0].answer.is_none());

        // Publish two answers for the non-latest question q1 (ts 110 and ts 120).
        let ans_early = build_answer_event(
            &operator_signer,
            "household",
            110,
            &agent_signer.public_key(),
            &q1_id,
            "@quill-964-agy Deploy: Hold",
            vec![nip29_questions::QuestionAnswer {
                question_id: "deploy".to_string(),
                values: vec!["no".to_string()],
            }],
        );
        let ans_late = build_answer_event(
            &operator_signer,
            "household",
            120,
            &agent_signer.public_key(),
            &q1_id,
            "@quill-964-agy Deploy: Ship now",
            vec![nip29_questions::QuestionAnswer {
                question_id: "deploy".to_string(),
                values: vec!["yes".to_string()],
            }],
        );
        let ans_late_id = ans_late.id.to_hex();
        let rt = tokio::runtime::Runtime::new().unwrap();
        rt.block_on(async {
            mock_relay.push(ans_early).await;
            mock_relay.push(ans_late).await;
        });

        // Pre-folding cursor must advance so poll_delta returns Some(...) even though answers fold.
        // The relay can deliver the two answers on separate subscription turns.
        let mut observed_cursor = initial_cursor.clone();
        let delta = (0..4)
            .find_map(|_| {
                let delta = provider
                    .poll_delta(
                        &ctx,
                        "channels/household",
                        Some(&observed_cursor),
                        Duration::from_millis(500),
                    )
                    .unwrap()?;
                observed_cursor.clone_from(&delta.cursor);
                delta.cursor.starts_with("120:").then_some(delta)
            })
            .expect("poll_delta should advance to the latest answer");
        assert_ne!(delta.cursor, initial_cursor);
        assert!(delta.cursor.starts_with("120:"));

        let updated: MosaicoChannelPayloadDto =
            serde_json::from_slice(&delta.payload.unwrap().bytes).unwrap();
        // Both answers are folded onto q1, so visible message count stays 3.
        assert_eq!(updated.messages.len(), 3);
        let winner = updated.messages[0]
            .answer
            .as_ref()
            .expect("winning answer should be projected onto q1");
        assert_eq!(winner.event_id, ans_late_id);
        assert_eq!(winner.author, "pablo");
        assert_eq!(winner.created_at, 120);
        assert_eq!(winner.answers[0].values, vec!["yes".to_string()]);
    }

    #[test]
    fn answer_question_routes_to_exact_group_in_channels_and_multi_channel_sessions_and_validates()
    {
        let relay_url = "wss://nip29.answer.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);

        let relay_signer = LocalSigner::generate();
        let agent_signer = LocalSigner::generate();
        let operator_signer = LocalSigner::generate();
        let operator_nsec =
            fava_nip19::encode(&Nip19::Nsec(operator_signer.private_key_bytes())).unwrap();

        let q_root = build_question_event(
            &agent_signer,
            "household",
            100,
            "Root question",
            &[sample_single_choice_question()],
        );
        let q_root_id = q_root.id.to_hex();

        let q_android = build_question_event(
            &agent_signer,
            "household.android",
            101,
            "Android question",
            &[sample_single_choice_question()],
        );
        let q_android_id = q_android.id.to_hex();

        mock_relay.store([
            sign_event(
                &relay_signer,
                EventBuilder::new()
                    .kind(KIND_SIMPLE_GROUP_METADATA)
                    .created_at(Timestamp::from_secs(90))
                    .tag(custom_tag("d", ["household"]))
                    .tag(custom_tag("name", ["household"])),
            ),
            sign_event(
                &relay_signer,
                EventBuilder::new()
                    .kind(KIND_SIMPLE_GROUP_METADATA)
                    .created_at(Timestamp::from_secs(90))
                    .tag(custom_tag("d", ["household.android"]))
                    .tag(custom_tag("name", ["android"]))
                    .tag(custom_tag("parent", ["household"])),
            ),
            sign_event(
                &agent_signer,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(90))
                    .set_content(r#"{"name":"quill-964-agy"}"#),
            ),
            sign_event(
                &operator_signer,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(90))
                    .set_content(r#"{"name":"pablo"}"#),
            ),
            // Session belongs to BOTH #household (first) and #household/android (second).
            sign_event(
                &agent_signer,
                EventBuilder::new()
                    .kind(KIND_STATUS)
                    .created_at(Timestamp::from_secs(95))
                    .set_content("Working")
                    .tag(custom_tag("d", ["status"]))
                    .tag(custom_tag("h", ["household"]))
                    .tag(custom_tag("h", ["household.android"]))
                    .tag(custom_tag("title", ["Multi-channel"]))
                    .tag(custom_tag("state", ["working"])),
            ),
            q_root,
            q_android,
        ]);

        let client = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some(relay_url.to_string()),
                nsec: Some(operator_nsec),
            },
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        ));
        let provider = MosaicoPathProvider::new(client);
        let ctx = ProviderContext {
            group_id: "g1".to_string(),
            mount_id: "m1".to_string(),
            options_json: r#"{"workspace":"household"}"#.to_string(),
        };

        // 1. Validation failures: invalid option ID and duplicate question ID.
        let bad_option = provider.invoke(
            &ctx,
            "channels/household",
            ProviderAction {
                action_id: "answer_question".to_string(),
                payload_json: serde_json::json!({
                    "question_event_id": q_root_id,
                    "answers": [{"question_id": "deploy", "values": ["bogus"]}]
                })
                .to_string(),
            },
        );
        assert!(matches!(bad_option, Err(PluginError::InvalidAction(_))));

        let dup_question = provider.invoke(
            &ctx,
            "channels/household",
            ProviderAction {
                action_id: "answer_question".to_string(),
                payload_json: serde_json::json!({
                    "question_event_id": q_root_id,
                    "answers": [
                        {"question_id": "deploy", "values": ["yes"]},
                        {"question_id": "deploy", "values": ["no"]}
                    ]
                })
                .to_string(),
            },
        );
        assert!(matches!(dup_question, Err(PluginError::InvalidAction(_))));

        // 2. Answer from channels/household.
        let ch_res = provider
            .invoke(
                &ctx,
                "channels/household",
                ProviderAction {
                    action_id: "answer_question".to_string(),
                    payload_json: serde_json::json!({
                        "question_event_id": q_root_id,
                        "answers": [{"question_id": "deploy", "values": ["yes"]}]
                    })
                    .to_string(),
                },
            )
            .unwrap();
        assert!(ch_res.ok);
        let ch_dto: MosaicoChannelPayloadDto =
            serde_json::from_slice(&ch_res.updated_payload.unwrap().bytes).unwrap();
        assert_eq!(
            ch_dto.messages[0].answer.as_ref().unwrap().answers[0].values,
            vec!["yes".to_string()]
        );

        // 3. Answer question living in the SECOND channel (#household/android) via sessions/quill-964-agy.
        let sess_res = provider
            .invoke(
                &ctx,
                "sessions/quill-964-agy",
                ProviderAction {
                    action_id: "answer_question".to_string(),
                    payload_json: serde_json::json!({
                        "question_event_id": q_android_id,
                        "answers": [{"question_id": "deploy", "values": ["no"]}]
                    })
                    .to_string(),
                },
            )
            .unwrap();
        assert!(sess_res.ok);
        let sess_dto: MosaicoSessionPayloadDto =
            serde_json::from_slice(&sess_res.updated_payload.unwrap().bytes).unwrap();
        let android_msg = sess_dto
            .messages
            .iter()
            .find(|m| m.id == q_android_id)
            .expect("android question should be present in session");
        assert_eq!(
            android_msg.answer.as_ref().unwrap().answers[0].values,
            vec!["no".to_string()]
        );

        // Inspect published events on the mock transport to verify exact tags and zero tts29 marker.
        let published: Vec<Event> = transport.events().into_iter().map(|(_, ev)| ev).collect();
        assert_eq!(published.len(), 2);

        let root_ans_ev = &published[0];
        assert_eq!(first_tag_value(root_ans_ev, "h"), Some("household"));
        assert_eq!(
            first_tag_value(root_ans_ev, "p"),
            Some(agent_signer.public_key().to_hex().as_str())
        );
        assert_eq!(root_ans_ev.content, "@quill-964-agy Deploy: Ship now");
        assert!(!has_tag(root_ans_ev, "tts29"));

        let android_ans_ev = &published[1];
        assert_eq!(
            first_tag_value(android_ans_ev, "h"),
            Some("household.android")
        );
        assert_eq!(
            first_tag_value(android_ans_ev, "p"),
            Some(agent_signer.public_key().to_hex().as_str())
        );
        assert_eq!(android_ans_ev.content, "@quill-964-agy Deploy: Hold");
        assert!(!has_tag(android_ans_ev, "tts29"));
        let rows = event_tag_rows(android_ans_ev);
        assert!(rows.contains(&vec![
            "e".to_string(),
            q_android_id,
            String::new(),
            "root".to_string(),
        ]));
        assert!(rows.contains(&vec![
            "answer".to_string(),
            "deploy".to_string(),
            "no".to_string(),
        ]));
    }

    #[test]
    fn answer_question_truncates_content_after_mention_prefix_for_long_freeform_answer() {
        let relay_url = "wss://nip29.freeform.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);

        let relay_signer = LocalSigner::generate();
        let agent_signer = LocalSigner::generate();
        let operator_signer = LocalSigner::generate();
        let operator_nsec =
            fava_nip19::encode(&Nip19::Nsec(operator_signer.private_key_bytes())).unwrap();

        let freeform_q = nip29_questions::Question {
            id: "notes".to_string(),
            kind: nip29_questions::QuestionKind::Freeform,
            short_title: "Notes".to_string(),
            title: "Release notes?".to_string(),
            description: None,
            options: vec![],
        };
        let q_ev = build_question_event(
            &agent_signer,
            "household",
            100,
            "Need release notes",
            &[freeform_q],
        );
        let q_id = q_ev.id.to_hex();

        mock_relay.store([
            sign_event(
                &relay_signer,
                EventBuilder::new()
                    .kind(KIND_SIMPLE_GROUP_METADATA)
                    .created_at(Timestamp::from_secs(90))
                    .tag(custom_tag("d", ["household"]))
                    .tag(custom_tag("name", ["household"])),
            ),
            sign_event(
                &agent_signer,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(90))
                    .set_content(r#"{"name":"quill-964-agy"}"#),
            ),
            q_ev,
        ]);

        let client = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some(relay_url.to_string()),
                nsec: Some(operator_nsec),
            },
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        ));
        let provider = MosaicoPathProvider::new(client);
        let ctx = ProviderContext {
            group_id: "g1".to_string(),
            mount_id: "m1".to_string(),
            options_json: r#"{"workspace":"household"}"#.to_string(),
        };

        let long_answer = "x".repeat(3_995);
        let res = provider
            .invoke(
                &ctx,
                "channels/household",
                ProviderAction {
                    action_id: "answer_question".to_string(),
                    payload_json: serde_json::json!({
                        "question_event_id": q_id,
                        "answers": [{"question_id": "notes", "values": [long_answer]}]
                    })
                    .to_string(),
                },
            )
            .expect("3,995-char freeform answer should succeed with truncated content");
        assert!(res.ok);

        let published: Vec<Event> = transport.events().into_iter().map(|(_, ev)| ev).collect();
        assert_eq!(published.len(), 1);
        assert!(published[0].content.starts_with("@quill-964-agy Notes: "));
        assert_eq!(
            published[0].content.chars().count(),
            nip29_questions::MAX_CONTENT_CHARS
        );
    }

    #[test]
    fn poll_delta_fires_when_answer_arrives_with_earlier_timestamp_than_latest_message() {
        let relay_url = "wss://nip29.skew.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);

        let relay_signer = LocalSigner::generate();
        let agent_signer = LocalSigner::generate();
        let operator_signer = LocalSigner::generate();
        let operator_nsec =
            fava_nip19::encode(&Nip19::Nsec(operator_signer.private_key_bytes())).unwrap();

        let q1 = build_question_event(
            &agent_signer,
            "household",
            100,
            "Ready to ship?",
            &[sample_single_choice_question()],
        );
        let q1_id = q1.id.to_hex();
        let later_msg = sign_event(
            &agent_signer,
            EventBuilder::new()
                .kind(KIND_CHAT)
                .created_at(Timestamp::from_secs(105))
                .set_content("Standing by")
                .tag(custom_tag("h", ["household"])),
        );

        mock_relay.store([
            sign_event(
                &relay_signer,
                EventBuilder::new()
                    .kind(KIND_SIMPLE_GROUP_METADATA)
                    .created_at(Timestamp::from_secs(90))
                    .tag(custom_tag("d", ["household"]))
                    .tag(custom_tag("name", ["household"])),
            ),
            sign_event(
                &agent_signer,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(90))
                    .set_content(r#"{"name":"quill-964-agy"}"#),
            ),
            sign_event(
                &operator_signer,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(90))
                    .set_content(r#"{"name":"pablo"}"#),
            ),
            q1,
            later_msg,
        ]);

        let client = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some(relay_url.to_string()),
                nsec: Some(operator_nsec),
            },
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        ));
        let provider = MosaicoPathProvider::new(client);
        let ctx = ProviderContext {
            group_id: "g1".to_string(),
            mount_id: "m1".to_string(),
            options_json: r#"{"workspace":"household"}"#.to_string(),
        };

        let initial = provider.read(&ctx, "channels/household").unwrap();
        let initial_cursor = initial.cursor.clone().unwrap();

        // Answer arrives with ts=104 (< latest message ts=105, simulating clock skew).
        let skewed_answer = build_answer_event(
            &operator_signer,
            "household",
            104,
            &agent_signer.public_key(),
            &q1_id,
            "@quill-964-agy Deploy: Ship now",
            vec![nip29_questions::QuestionAnswer {
                question_id: "deploy".to_string(),
                values: vec!["yes".to_string()],
            }],
        );
        let rt = tokio::runtime::Runtime::new().unwrap();
        rt.block_on(async {
            mock_relay.push(skewed_answer).await;
        });

        let delta = provider
            .poll_delta(
                &ctx,
                "channels/household",
                Some(&initial_cursor),
                Duration::from_millis(500),
            )
            .unwrap()
            .expect("poll_delta must fire even when answer timestamp < latest message timestamp");
        assert_ne!(delta.cursor, initial_cursor);

        let updated: MosaicoChannelPayloadDto =
            serde_json::from_slice(&delta.payload.unwrap().bytes).unwrap();
        assert_eq!(
            updated.messages[0].answer.as_ref().unwrap().answers[0].values,
            vec!["yes".to_string()]
        );
    }

    #[test]
    fn resolves_retired_npub_profile_to_agent_slug_and_marks_operator_is_self() {
        let relay_url = "wss://nip29.test.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);

        let relay_signer = LocalSigner::generate();
        let retired_signer = LocalSigner::generate();
        let operator_signer = LocalSigner::generate();
        let operator_nsec =
            fava_nip19::encode(&Nip19::Nsec(operator_signer.private_key_bytes())).unwrap();
        let retired_npub = fava_nip19::encode(&Nip19::Npub(retired_signer.public_key())).unwrap();

        mock_relay.store([
            sign_event(
                &relay_signer,
                EventBuilder::new()
                    .kind(KIND_SIMPLE_GROUP_METADATA)
                    .created_at(Timestamp::from_secs(100))
                    .tag(custom_tag("d", ["digdig"]))
                    .tag(custom_tag("name", ["digdig"])),
            ),
            sign_event(
                &retired_signer,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(100))
                    .set_content(format!(r#"{{"name":"{retired_npub}"}}"#))
                    .tag(custom_tag("agent-slug", ["codex"])),
            ),
            sign_event(
                &operator_signer,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(100))
                    .set_content(r#"{"display_name":"Pablo"}"#),
            ),
            sign_event(
                &retired_signer,
                EventBuilder::new()
                    .kind(KIND_CHAT)
                    .created_at(Timestamp::from_secs(101))
                    .set_content("Retired agent report")
                    .tag(custom_tag("h", ["digdig"])),
            ),
            sign_event(
                &operator_signer,
                EventBuilder::new()
                    .kind(KIND_CHAT)
                    .created_at(Timestamp::from_secs(102))
                    .set_content(format!("Thanks nostr:{retired_npub}"))
                    .tag(custom_tag("h", ["digdig"])),
            ),
        ]);

        let client = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some(relay_url.to_string()),
                nsec: Some(operator_nsec),
            },
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        ));
        let provider = MosaicoPathProvider::new(client);
        let ctx = ProviderContext {
            group_id: "g1".to_string(),
            mount_id: "m1".to_string(),
            options_json: "{}".to_string(),
        };

        let artifact = provider.read(&ctx, "channels/digdig").unwrap();
        let payload: MosaicoChannelPayloadDto = serde_json::from_slice(&artifact.bytes).unwrap();
        assert_eq!(payload.messages.len(), 2);

        let retired_hex_prefix: String = retired_signer
            .public_key()
            .to_hex()
            .chars()
            .take(6)
            .collect();
        let expected_retired = format!("codex-{retired_hex_prefix}");
        assert_eq!(payload.messages[0].from, expected_retired);
        assert!(!payload.messages[0].is_self);

        assert_eq!(payload.messages[1].from, "Pablo");
        assert!(payload.messages[1].is_self);
        assert_eq!(
            payload.messages[1].body,
            format!("Thanks @{expected_retired}")
        );
    }

    #[test]
    fn hydrates_missing_author_profiles_via_targeted_authors_query() {
        let relay_url = "wss://nip29.test.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);

        let relay_signer = LocalSigner::generate();
        let late_signer = LocalSigner::generate();

        mock_relay.store([
            sign_event(
                &relay_signer,
                EventBuilder::new()
                    .kind(KIND_SIMPLE_GROUP_METADATA)
                    .created_at(Timestamp::from_secs(100))
                    .tag(custom_tag("d", ["digdig"]))
                    .tag(custom_tag("name", ["digdig"])),
            ),
            sign_event(
                &late_signer,
                EventBuilder::new()
                    .kind(KIND_CHAT)
                    .created_at(Timestamp::from_secs(101))
                    .set_content("Hello from older session")
                    .tag(custom_tag("h", ["digdig"])),
            ),
        ]);

        let client = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some(relay_url.to_string()),
                nsec: None,
            },
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        ));
        let provider = MosaicoPathProvider::new(client);

        // Prime initial unfiltered profile subscription before the author's profile is stored,
        // then add the author's profile directly to relay storage (simulating a relay whose
        // unfiltered kind:0 cap omitted it, while an authors-filtered REQ returns it).
        let opts = MosaicoMountOptions::default();
        let initial_profiles = provider.load_profiles(&opts).unwrap();
        assert!(!initial_profiles.contains_key(&late_signer.public_key()));

        mock_relay.store([sign_event(
            &late_signer,
            EventBuilder::new()
                .kind(KIND_PROFILE)
                .created_at(Timestamp::from_secs(50))
                .set_content(r#"{"name":"implement-simple-cleaner-pipeline-codex"}"#),
        )]);

        let (messages, _) = provider
            .fetch_channel_message_dtos(&opts, "digdig", 20, &initial_profiles)
            .unwrap();
        assert_eq!(messages.len(), 1);
        assert_eq!(messages[0].from, "implement-simple-cleaner-pipeline-codex");
    }

    #[test]
    fn session_properties_tracks_open_and_answered_questions() {
        let relay_url = "wss://nip29.test.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);

        let relay_signer = LocalSigner::generate();
        let agent_a = LocalSigner::generate();
        let agent_b = LocalSigner::generate();
        let operator_signer = LocalSigner::generate();

        let q_event = build_question_event(
            &agent_a,
            "household",
            120,
            "Ready to deploy?",
            &[sample_single_choice_question()],
        );
        let q_root_id = q_event.id.to_hex();

        mock_relay.store([
            sign_event(
                &relay_signer,
                EventBuilder::new()
                    .kind(KIND_SIMPLE_GROUP_METADATA)
                    .created_at(Timestamp::from_secs(100))
                    .tag(custom_tag("d", ["household"]))
                    .tag(custom_tag("name", ["household"])),
            ),
            sign_event(
                &agent_a,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(101))
                    .set_content(r#"{"name":"flint-138-agy"}"#),
            ),
            sign_event(
                &agent_b,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(101))
                    .set_content(r#"{"name":"ember-agy"}"#),
            ),
            sign_event(
                &agent_a,
                EventBuilder::new()
                    .kind(KIND_STATUS)
                    .created_at(Timestamp::from_secs(102))
                    .tag(custom_tag("d", ["status"]))
                    .tag(custom_tag("state", ["working"]))
                    .tag(custom_tag("h", ["household"])),
            ),
            sign_event(
                &agent_b,
                EventBuilder::new()
                    .kind(KIND_STATUS)
                    .created_at(Timestamp::from_secs(102))
                    .tag(custom_tag("d", ["status"]))
                    .tag(custom_tag("state", ["idle"]))
                    .tag(custom_tag("h", ["household"])),
            ),
            q_event,
        ]);

        let client = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some(relay_url.to_string()),
                nsec: None,
            },
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        ));
        let provider = MosaicoPathProvider::new(client);

        let handles = vec!["@flint-138-agy".to_string(), "ember-agy".to_string()];
        let snap1 = provider.load_session_properties(&handles, None);
        assert_eq!(
            snap1.sessions.get("flint-138-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: Some(true),
                unanswered_count: 1,
                complete: true,
            })
        );
        assert_eq!(
            snap1.sessions.get("ember-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: Some(false),
                unanswered_count: 0,
                complete: true,
            })
        );

        // Publish a valid answer to the question; unanswered_questions must flip to Some(false).
        let answer_ev = build_answer_event(
            &operator_signer,
            "household",
            130,
            &agent_a.public_key(),
            &q_root_id,
            "@flint-138-agy Deploy: Ship now",
            vec![nip29_questions::QuestionAnswer {
                question_id: "deploy".to_string(),
                values: vec!["yes".to_string()],
            }],
        );
        let rt = tokio::runtime::Runtime::new().unwrap();
        rt.block_on(async {
            mock_relay.push(answer_ev).await;
        });

        let snap2 = provider.load_session_properties(&handles, None);
        assert_ne!(snap1.revision, snap2.revision);
        assert_eq!(
            snap2.sessions.get("flint-138-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: Some(false),
                unanswered_count: 0,
                complete: true,
            })
        );
    }

    #[test]
    fn session_properties_marks_incomplete_when_relay_unavailable_or_handle_unknown() {
        // 1. Unreachable / invalid relay -> complete=false, unanswered_questions=None.
        let client_no_relay = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some("not-a-valid-relay-url".to_string()),
                nsec: None,
            },
            Arc::new(MockTransport::new()) as Arc<dyn fava_relay::Transport>,
        ));
        let provider_no_relay = MosaicoPathProvider::new(client_no_relay);
        let unavailable =
            provider_no_relay.load_session_properties(&["flint-138-agy".to_string()], None);
        assert_eq!(
            unavailable.sessions.get("flint-138-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: None,
                unanswered_count: 0,
                complete: false,
            })
        );

        // 2. Reachable relay, unknown handle -> complete=false, unanswered_questions=None.
        let relay_url = "wss://nip29.test.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);
        let relay_signer = LocalSigner::generate();
        mock_relay.store([sign_event(
            &relay_signer,
            EventBuilder::new()
                .kind(KIND_SIMPLE_GROUP_METADATA)
                .created_at(Timestamp::from_secs(100))
                .tag(custom_tag("d", ["household"]))
                .tag(custom_tag("name", ["household"])),
        )]);
        let client = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some(relay_url.to_string()),
                nsec: None,
            },
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        ));
        let provider = MosaicoPathProvider::new(client);
        let unknown = provider.load_session_properties(&["ghost-agent".to_string()], None);
        assert_eq!(
            unknown.sessions.get("ghost-agent"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: None,
                unanswered_count: 0,
                complete: false,
            })
        );
    }

    #[test]
    fn wait_session_properties_wakes_on_question_arrival_and_answer() {
        let relay_url = "wss://nip29.test.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);

        let relay_signer = LocalSigner::generate();
        let agent_signer = LocalSigner::generate();
        let operator_signer = LocalSigner::generate();

        mock_relay.store([
            sign_event(
                &relay_signer,
                EventBuilder::new()
                    .kind(KIND_SIMPLE_GROUP_METADATA)
                    .created_at(Timestamp::from_secs(100))
                    .tag(custom_tag("d", ["household"]))
                    .tag(custom_tag("name", ["household"])),
            ),
            sign_event(
                &agent_signer,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(101))
                    .set_content(r#"{"name":"flint-138-agy"}"#),
            ),
            sign_event(
                &agent_signer,
                EventBuilder::new()
                    .kind(KIND_STATUS)
                    .created_at(Timestamp::from_secs(102))
                    .tag(custom_tag("d", ["status"]))
                    .tag(custom_tag("state", ["working"]))
                    .tag(custom_tag("h", ["household"])),
            ),
        ]);

        let client = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some(relay_url.to_string()),
                nsec: None,
            },
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        ));
        let provider = Arc::new(MosaicoPathProvider::new(client));
        let handles = vec!["flint-138-agy".to_string()];

        let initial = provider.load_session_properties(&handles, None);
        assert_eq!(
            initial.sessions["flint-138-agy"].unanswered_questions,
            Some(false)
        );

        // Spawn a background publisher that emits a question event shortly after wait begins.
        let q_event = build_question_event(
            &agent_signer,
            "household",
            150,
            "Ship this?",
            &[sample_single_choice_question()],
        );
        let q_root_id = q_event.id.to_hex();
        let relay_for_q = transport.relay(&relay);
        let q_thread = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(80));
            let rt = tokio::runtime::Runtime::new().unwrap();
            rt.block_on(async {
                relay_for_q.push(q_event).await;
            });
        });

        let wait_q = provider
            .wait_session_properties(&handles, &initial.revision, Duration::from_secs(3), None)
            .unwrap();
        q_thread.join().unwrap();
        assert!(wait_q.changed);
        assert_eq!(
            wait_q.snapshot.sessions["flint-138-agy"].unanswered_questions,
            Some(true)
        );

        // Now push the answer while waiting.
        let answer_ev = build_answer_event(
            &operator_signer,
            "household",
            160,
            &agent_signer.public_key(),
            &q_root_id,
            "@flint-138-agy Deploy: Ship now",
            vec![nip29_questions::QuestionAnswer {
                question_id: "deploy".to_string(),
                values: vec!["yes".to_string()],
            }],
        );
        let relay_for_a = transport.relay(&relay);
        let a_thread = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(80));
            let rt = tokio::runtime::Runtime::new().unwrap();
            rt.block_on(async {
                relay_for_a.push(answer_ev).await;
            });
        });

        let wait_a = provider
            .wait_session_properties(
                &handles,
                &wait_q.snapshot.revision,
                Duration::from_secs(3),
                None,
            )
            .unwrap();
        a_thread.join().unwrap();
        assert!(wait_a.changed);
        assert_eq!(
            wait_a.snapshot.sessions["flint-138-agy"].unanswered_questions,
            Some(false)
        );
    }

    #[test]
    fn session_properties_matches_questions_by_pubkey_without_profile() {
        let relay_url = "wss://nip29.test.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);

        let relay_signer = LocalSigner::generate();
        let slug_only_agent = LocalSigner::generate();

        // No kind:0 profile for slug_only_agent; discovered solely via status `slug` tag.
        let q_event = build_question_event(
            &slug_only_agent,
            "household",
            120,
            "Need confirmation?",
            &[sample_single_choice_question()],
        );

        mock_relay.store([
            sign_event(
                &relay_signer,
                EventBuilder::new()
                    .kind(KIND_SIMPLE_GROUP_METADATA)
                    .created_at(Timestamp::from_secs(100))
                    .tag(custom_tag("d", ["household"]))
                    .tag(custom_tag("name", ["household"])),
            ),
            sign_event(
                &slug_only_agent,
                EventBuilder::new()
                    .kind(KIND_STATUS)
                    .created_at(Timestamp::from_secs(102))
                    .tag(custom_tag("d", ["status"]))
                    .tag(custom_tag("state", ["working"]))
                    .tag(custom_tag("slug", ["slug-only-agy"]))
                    .tag(custom_tag("h", ["household"])),
            ),
            q_event,
        ]);

        let client = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some(relay_url.to_string()),
                nsec: None,
            },
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        ));
        let provider = MosaicoPathProvider::new(client);

        let snap = provider.load_session_properties(&["slug-only-agy".to_string()], None);
        assert_eq!(
            snap.sessions.get("slug-only-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: Some(true),
                unanswered_count: 1,
                complete: true,
            })
        );
    }

    #[test]
    fn session_properties_marks_session_with_empty_channels_incomplete() {
        let relay_url = "wss://nip29.test.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);

        let relay_signer = LocalSigner::generate();
        let channel_less_agent = LocalSigner::generate();

        mock_relay.store([
            sign_event(
                &relay_signer,
                EventBuilder::new()
                    .kind(KIND_SIMPLE_GROUP_METADATA)
                    .created_at(Timestamp::from_secs(100))
                    .tag(custom_tag("d", ["household"]))
                    .tag(custom_tag("name", ["household"])),
            ),
            sign_event(
                &channel_less_agent,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(101))
                    .set_content(r#"{"name":"no-channel-agy"}"#),
            ),
            sign_event(
                &channel_less_agent,
                EventBuilder::new()
                    .kind(KIND_STATUS)
                    .created_at(Timestamp::from_secs(102))
                    .tag(custom_tag("d", ["status"]))
                    .tag(custom_tag("state", ["working"])),
            ),
        ]);

        let client = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some(relay_url.to_string()),
                nsec: None,
            },
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        ));
        let provider = MosaicoPathProvider::new(client);

        let snap = provider.load_session_properties(&["no-channel-agy".to_string()], None);
        assert_eq!(
            snap.sessions.get("no-channel-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: None,
                unanswered_count: 0,
                complete: false,
            })
        );
    }

    #[test]
    fn session_properties_trims_whitespace_after_at_prefix() {
        assert_eq!(
            normalize_session_handle("  @  Flint-138-Agy  "),
            "flint-138-agy"
        );
        assert_eq!(normalize_session_handle("@@@   "), "");
        assert_eq!(
            normalize_session_handles(&["@ flint-138-agy".to_string(), "  @  ".to_string()]),
            vec!["flint-138-agy".to_string()]
        );
    }

    #[test]
    fn wait_session_properties_returns_immediately_on_empty_since_revision_or_empty_handles() {
        let relay_url = "wss://nip29.test.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);

        let relay_signer = LocalSigner::generate();
        let agent_signer = LocalSigner::generate();

        mock_relay.store([
            sign_event(
                &relay_signer,
                EventBuilder::new()
                    .kind(KIND_SIMPLE_GROUP_METADATA)
                    .created_at(Timestamp::from_secs(100))
                    .tag(custom_tag("d", ["household"]))
                    .tag(custom_tag("name", ["household"])),
            ),
            sign_event(
                &agent_signer,
                EventBuilder::new()
                    .kind(KIND_PROFILE)
                    .created_at(Timestamp::from_secs(101))
                    .set_content(r#"{"name":"flint-138-agy"}"#),
            ),
            sign_event(
                &agent_signer,
                EventBuilder::new()
                    .kind(KIND_STATUS)
                    .created_at(Timestamp::from_secs(102))
                    .tag(custom_tag("d", ["status"]))
                    .tag(custom_tag("state", ["idle"]))
                    .tag(custom_tag("h", ["household"])),
            ),
        ]);

        let client = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some(relay_url.to_string()),
                nsec: None,
            },
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        ));
        let provider = MosaicoPathProvider::new(client);

        // Empty since_revision must return immediately with changed=true (not block for 10s).
        let t0 = std::time::Instant::now();
        let res_empty_rev = provider
            .wait_session_properties(
                &["@ flint-138-agy".to_string()],
                "",
                Duration::from_secs(10),
                None,
            )
            .unwrap();
        assert!(t0.elapsed() < Duration::from_secs(2));
        assert!(res_empty_rev.changed);
        assert_eq!(
            res_empty_rev.snapshot.sessions["flint-138-agy"].unanswered_questions,
            Some(false)
        );

        // Handles that normalize to empty (e.g. ["@"]) must return immediately with changed=false.
        let t1 = std::time::Instant::now();
        let res_empty_handles = provider
            .wait_session_properties(
                &["@".to_string(), "  @@  ".to_string()],
                &res_empty_rev.snapshot.revision,
                Duration::from_secs(10),
                None,
            )
            .unwrap();
        assert!(t1.elapsed() < Duration::from_secs(2));
        assert!(!res_empty_handles.changed);
        assert!(res_empty_handles.snapshot.sessions.is_empty());
    }
}

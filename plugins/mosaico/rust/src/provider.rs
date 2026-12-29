//! `MosaicoPathProvider` implementing `spiti_plugin_api::PathProvider` over
//! direct NIP-29 via Fava2.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use fava_nip19::Nip19;
use fava_primitives::{Event, PublicKey};
use fava_simple_groups::SimpleGroupMetadata;
use serde::{Deserialize, Serialize};
use spiti_plugin_api::{
    ArtifactPayload, NodeCapabilities, PathProvider, PluginError, PluginRevisionStream,
    ProviderAction, ProviderActionResult, ProviderContext, StatusTone, VirtualNode, VirtualPage,
    validate_rel_path,
};

use crate::client::{
    CHAT_BACKFILL_LIMIT, MosaicoNip29Client, all_tag_values, ensure_hash_prefix, first_tag_value,
    has_tag, strip_hash_prefix,
};
use crate::mount_filters::MosaicoMountFilters;
use crate::roster::MosaicoSessionPropertiesDeltaDto;
use crate::signer::MosaicoLocalConfig;

mod conversation;
mod delivery;

use conversation::MosaicoResourcePath;
pub use delivery::DispatchActionPromptResult;
use delivery::MosaicoProviderAction;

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
pub(crate) struct DecodedProfile {
    #[allow(dead_code)]
    pub(crate) pubkey: PublicKey,
    pub(crate) handle: String,
    pub(crate) agent_slug: String,
    pub(crate) host: String,
    pub(crate) workspace: String,
    pub(crate) is_backend: bool,
    pub(crate) agents: Vec<(String, String)>,
    pub(crate) workspaces: Vec<String>,
    pub(crate) created_at: u64,
}

#[derive(Debug, Clone)]
pub(crate) struct DecodedStatus {
    pub(crate) channels_h: Vec<String>,
    pub(crate) title: String,
    pub(crate) activity: String,
    pub(crate) state: String,
    pub(crate) host: String,
    pub(crate) workspace: String,
    pub(crate) slug_hint: String,
    pub(crate) expiration: u64,
    pub(crate) created_at: u64,
}

#[derive(Debug, Clone)]
pub(super) struct ResolvedChannel {
    group_id: String,
    display_path: String,
    about: String,
    #[allow(dead_code)]
    has_children: bool,
}

#[derive(Debug, Clone)]
pub(super) struct LiveSessionRecord {
    pubkey: PublicKey,
    dto: MosaicoSessionSummaryDto,
    group_ids: Vec<String>,
}

pub struct MosaicoPathProvider {
    client: Arc<MosaicoNip29Client>,
}

impl MosaicoPathProvider {
    pub fn new(client: Arc<MosaicoNip29Client>) -> Self {
        Self { client }
    }

    pub fn update_local_config(&self, config: MosaicoLocalConfig) {
        self.client.update_local_config(config);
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
        ctx.options.deserialize().unwrap_or_default()
    }

    fn load_profiles(
        &self,
        opts: &MosaicoMountOptions,
    ) -> Result<HashMap<PublicKey, DecodedProfile>, PluginError> {
        let events = self.client.fetch_profiles(opts.relay.as_deref())?;
        Ok(decode_profiles_map(events))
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
        Ok(decode_statuses_map(events))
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
        Ok(build_live_session_records(
            opts, statuses, &profiles, channels,
        ))
    }

    fn load_online_agents_cached(
        &self,
        opts: &MosaicoMountOptions,
        group_id: &str,
        profiles: &HashMap<PublicKey, DecodedProfile>,
        channels: &[ResolvedChannel],
    ) -> Vec<MosaicoSessionSummaryDto> {
        let Ok((status_events, profile_events)) = self
            .client
            .query_cached_statuses_and_profiles(opts.relay.as_deref())
        else {
            return Vec::new();
        };
        let statuses = decode_statuses_map(status_events);
        let mut merged_profiles = profiles.clone();
        merge_profile_events(&mut merged_profiles, profile_events);
        build_live_session_records(opts, statuses, &merged_profiles, channels)
            .into_iter()
            .filter(|session| {
                session.dto.running && session.group_ids.iter().any(|gid| gid == group_id)
            })
            .map(|session| session.dto)
            .collect()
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
        resolve_group_id_in_channels(channel_slug_or_hash, channels)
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
                    rel_path: MosaicoResourcePath::Channel(&slug).rel_path().into_owned(),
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
                rel_path: MosaicoResourcePath::Session(&s.dto.handle)
                    .rel_path()
                    .into_owned(),
                title: format!("@{}", s.dto.handle),
                resource_kind: "mosaico.session".to_string(),
                is_container: false,
                icon: Some("terminal".to_string()),
                badge_text: Some(s.dto.state.clone()),
                status_tone: Some(tone_for_state(&s.dto.state)),
            })
            .collect())
    }

    pub fn session_properties_delta(
        &self,
        handles: &[String],
        since_revision: u64,
        relay_override: Option<&str>,
    ) -> MosaicoSessionPropertiesDeltaDto {
        self.client
            .session_properties_delta(handles, since_revision, relay_override)
    }

    pub fn subscribe_roster(&self) -> tokio::sync::watch::Receiver<u64> {
        self.client.subscribe_roster()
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
    dto: MosaicoMessageDto,
}

pub(crate) fn normalize_session_handle(raw: &str) -> String {
    raw.trim()
        .trim_start_matches('@')
        .trim()
        .to_ascii_lowercase()
}

pub(crate) fn normalize_session_handles(handles: &[String]) -> Vec<String> {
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
        out.push(FoldedChannelMessage { dto: item.dto });
    }
    out.sort_by(|a, b| {
        (a.dto.created_at, a.dto.id.as_str()).cmp(&(b.dto.created_at, b.dto.id.as_str()))
    });
    (out, raw_cursor)
}

impl MosaicoMountOptions {
    fn including_stopped_sessions(&self) -> Self {
        Self {
            include_stopped_sessions: true,
            ..self.clone()
        }
    }
}

impl MosaicoPathProvider {
    fn list_target(
        &self,
        opts: &MosaicoMountOptions,
        target: MosaicoResourcePath<'_>,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<VirtualPage, PluginError> {
        let all: Vec<VirtualNode> = match target {
            MosaicoResourcePath::Root => match opts.view {
                MosaicoViewMode::All => vec![
                    VirtualNode {
                        rel_path: MosaicoResourcePath::ChannelIndex.rel_path().into_owned(),
                        title: "Channels".to_string(),
                        resource_kind: "mosaico.channels_index".to_string(),
                        is_container: true,
                        icon: Some("number".to_string()),
                        badge_text: None,
                        status_tone: None,
                    },
                    VirtualNode {
                        rel_path: MosaicoResourcePath::SessionIndex.rel_path().into_owned(),
                        title: "Sessions".to_string(),
                        resource_kind: "mosaico.sessions_index".to_string(),
                        is_container: true,
                        icon: Some("person.2".to_string()),
                        badge_text: None,
                        status_tone: None,
                    },
                ],
                MosaicoViewMode::Channels => self.channel_nodes(opts)?,
                MosaicoViewMode::Sessions => self.session_nodes(opts)?,
            },
            MosaicoResourcePath::ChannelIndex => self.channel_nodes(opts)?,
            MosaicoResourcePath::SessionIndex => self.session_nodes(opts)?,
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

    fn read_target(
        &self,
        opts: &MosaicoMountOptions,
        target: MosaicoResourcePath<'_>,
    ) -> Result<ArtifactPayload, PluginError> {
        if matches!(target, MosaicoResourcePath::Root) {
            let channels = self.load_channels(opts).unwrap_or_default();
            let profiles = self.load_profiles(opts)?;
            let sessions: Vec<MosaicoSessionSummaryDto> = self
                .load_sessions(opts, &profiles, &channels)?
                .into_iter()
                .map(|s| s.dto)
                .collect();
            let permanent_agents = self.load_permanent_agents(opts, &profiles);
            let dto = MosaicoRosterPayloadDto {
                workspace: opts.filters.workspace.clone(),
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

        if let Some(channel) = target.channel() {
            return self.read_channel(opts, channel);
        }

        if let Some(handle) = target.session() {
            let session_opts = opts.including_stopped_sessions();
            let channels = self.load_channels(&session_opts)?;
            let profiles = self.load_profiles(&session_opts)?;
            let found =
                self.find_session_conversation(handle, &session_opts, &profiles, &channels)?;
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

        if matches!(
            target,
            MosaicoResourcePath::ChannelIndex | MosaicoResourcePath::SessionIndex
        ) {
            let page = self.list_target(opts, target, None, 200)?;
            let bytes = serde_json::to_vec(&page)
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
            return Ok(ArtifactPayload {
                resource_kind: if matches!(target, MosaicoResourcePath::ChannelIndex) {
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

        Err(PluginError::NotFound(target.rel_path().into_owned()))
    }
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
        self.list_target(
            &Self::parse_options(ctx),
            MosaicoResourcePath::mounted(validate_rel_path(rel_path)?),
            cursor,
            limit,
        )
    }

    fn stat(&self, ctx: &ProviderContext, rel_path: &str) -> Result<VirtualNode, PluginError> {
        let target = MosaicoResourcePath::mounted(validate_rel_path(rel_path)?);
        let opts = Self::parse_options(ctx);
        match target {
            MosaicoResourcePath::Root => match opts.view {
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
            MosaicoResourcePath::ChannelIndex => Ok(VirtualNode {
                rel_path: target.rel_path().into_owned(),
                title: "Channels".to_string(),
                resource_kind: "mosaico.channels_index".to_string(),
                is_container: true,
                icon: Some("number".to_string()),
                badge_text: None,
                status_tone: None,
            }),
            MosaicoResourcePath::SessionIndex => Ok(VirtualNode {
                rel_path: target.rel_path().into_owned(),
                title: "Sessions".to_string(),
                resource_kind: "mosaico.sessions_index".to_string(),
                is_container: true,
                icon: Some("person.2".to_string()),
                badge_text: None,
                status_tone: None,
            }),
            MosaicoResourcePath::Channel(slug) => Ok(VirtualNode {
                rel_path: target.rel_path().into_owned(),
                title: ensure_hash_prefix(slug),
                resource_kind: "mosaico.channel".to_string(),
                is_container: false,
                icon: Some("number".to_string()),
                badge_text: None,
                status_tone: None,
            }),
            MosaicoResourcePath::Session(handle) => Ok(VirtualNode {
                rel_path: target.rel_path().into_owned(),
                title: format!("@{handle}"),
                resource_kind: "mosaico.session".to_string(),
                is_container: false,
                icon: Some("terminal".to_string()),
                badge_text: None,
                status_tone: None,
            }),
            MosaicoResourcePath::Unknown(path) => Err(PluginError::NotFound(path.to_string())),
        }
    }

    fn read(&self, ctx: &ProviderContext, rel_path: &str) -> Result<ArtifactPayload, PluginError> {
        self.read_target(
            &Self::parse_options(ctx),
            MosaicoResourcePath::mounted(validate_rel_path(rel_path)?),
        )
    }

    fn open_stream(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
    ) -> Result<Box<dyn PluginRevisionStream>, PluginError> {
        let target = MosaicoResourcePath::mounted(validate_rel_path(rel_path)?);
        self.open_target_stream(&Self::parse_options(ctx), target)
    }

    fn invoke(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        action: ProviderAction,
    ) -> Result<ProviderActionResult, PluginError> {
        let target = MosaicoResourcePath::mounted(validate_rel_path(rel_path)?);
        let parsed = MosaicoProviderAction::decode_str(&action.action_id, &action.payload_json)?;
        self.invoke_target(&Self::parse_options(ctx), target, parsed)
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

pub(crate) fn event_tag_rows(event: &Event) -> Vec<Vec<String>> {
    event.tags.iter().map(|t| t.as_slice().to_vec()).collect()
}

pub(crate) fn now_unix_secs() -> u64 {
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

pub(super) fn merge_profile_events(
    by_pk: &mut HashMap<PublicKey, DecodedProfile>,
    events: Vec<Arc<Event>>,
) {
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

pub(super) fn decode_profiles_map(events: Vec<Arc<Event>>) -> HashMap<PublicKey, DecodedProfile> {
    let mut by_pk = HashMap::new();
    merge_profile_events(&mut by_pk, events);
    by_pk
}

pub(super) fn decode_statuses_map(events: Vec<Arc<Event>>) -> HashMap<PublicKey, DecodedStatus> {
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
    by_pk.retain(|_, st| st.expiration == 0 || st.expiration > now);
    by_pk
}

pub(super) fn build_live_session_records(
    opts: &MosaicoMountOptions,
    statuses: HashMap<PublicKey, DecodedStatus>,
    profiles: &HashMap<PublicKey, DecodedProfile>,
    channels: &[ResolvedChannel],
) -> Vec<LiveSessionRecord> {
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
            .unwrap_or_else(|| resolve_handle_for_pubkey(&pk, profiles));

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
    out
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

pub(crate) fn resolve_handle_for_pubkey(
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

#[derive(Deserialize)]
struct NostrProfileContent {
    display_name: Option<String>,
    name: Option<String>,
}

pub(crate) fn decode_profile(event: &Event) -> DecodedProfile {
    let host = first_tag_value(event, "host")
        .unwrap_or_default()
        .to_string();
    let is_backend = has_tag(event, "backend");
    let agent_slug = first_tag_value(event, "agent-slug")
        .unwrap_or_default()
        .to_string();
    let name = serde_json::from_str::<NostrProfileContent>(&event.content)
        .ok()
        .and_then(|c| {
            [c.display_name, c.name]
                .into_iter()
                .flatten()
                .find_map(|s| {
                    let trimmed = s.trim();
                    (!trimmed.is_empty()).then(|| trimmed.to_string())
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

pub(crate) fn decode_status(event: &Event) -> DecodedStatus {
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

pub(super) fn resolve_group_id_in_channels(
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

pub(super) fn resolve_channel_paths(metas: &[SimpleGroupMetadata]) -> Vec<ResolvedChannel> {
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
    use super::delivery::format_mosaico_channel_uri;
    use super::*;
    use std::time::Duration;
    use fava_event_builder::EventBuilder;
    use fava_nip19::Nip19;
    use fava_primitives::{RelayUrl, Timestamp};
    use fava_signer::Signer;
    use fava_signer_local::LocalSigner;
    use fava_simple_groups::KIND_SIMPLE_GROUP_METADATA;
    use fava_transport_mock::MockTransport;

    use crate::client::{KIND_CHAT, KIND_PROFILE, KIND_STATUS, custom_tag};

    fn sign_event(signer: &LocalSigner, draft: EventBuilder) -> Event {
        let rt = tokio::runtime::Runtime::new().unwrap();
        rt.block_on(signer.sign(draft)).unwrap()
    }

    #[test]
    fn unnamed_recipient_returns_a_channel_link() {
        assert_eq!(
            format_mosaico_channel_uri("household/android", None, None),
            "mosaico://household/android/"
        );
        assert_eq!(
            format_mosaico_channel_uri("household", Some("agent+test"), None),
            "mosaico://household/?agent=agent%2Btest"
        );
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
            options: spiti_plugin_api::JsonObject::from_json_str(r#"{"workspace":"household"}"#)
                .unwrap(),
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
        assert!(send_res.message.is_some());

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
            options: spiti_plugin_api::JsonObject::from_json_str(r#"{"workspace":"household"}"#)
                .unwrap(),
        };

        // Initial read: q1 is unanswered, orphan answer remains visible.
        let initial = provider.read(&ctx, "channels/household").unwrap();
        let initial_cursor = initial.cursor.clone().unwrap();
        let dto: MosaicoChannelPayloadDto = serde_json::from_slice(&initial.bytes).unwrap();
        assert_eq!(dto.messages.len(), 3);
        assert_eq!(dto.messages[0].id, q1_id);
        assert_eq!(dto.messages[0].questions.len(), 1);
        assert!(dto.messages[0].answer.is_none());

        // Open live stream and wait for initial sync before pushing answers.
        let rt = tokio::runtime::Runtime::new().unwrap();
        let mut stream = provider.open_stream(&ctx, "channels/household").unwrap();
        assert_eq!(stream.initial_revision().unwrap(), None);
        let _initial_rev = rt
            .block_on(async {
                tokio::time::timeout(Duration::from_secs(3), stream.next_revision()).await
            })
            .expect("initial stream revision should arrive")
            .expect("stream error")
            .expect("stream ended unexpectedly");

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
        rt.block_on(async {
            mock_relay.push(ans_early).await;
            mock_relay.push(ans_late).await;
        });

        // Pre-folding cursor must advance on live stream revision even though answers fold.
        // The relay can deliver the two answers on separate subscription turns.
        let (updated_cursor, updated) = rt
            .block_on(async {
                tokio::time::timeout(Duration::from_secs(3), async {
                    loop {
                        let rev = stream
                            .next_revision()
                            .await
                            .expect("stream error")
                            .expect("stream ended unexpectedly");
                        assert!(rev > 0);
                        let snap = provider.read(&ctx, "channels/household").unwrap();
                        let cur = snap.cursor.clone().unwrap();
                        if cur.starts_with("120:") {
                            let dto: MosaicoChannelPayloadDto =
                                serde_json::from_slice(&snap.bytes).unwrap();
                            return (cur, dto);
                        }
                    }
                })
                .await
            })
            .expect("open_stream should advance to the latest answer");
        assert_ne!(updated_cursor, initial_cursor);
        assert!(updated_cursor.starts_with("120:"));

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
            options: spiti_plugin_api::JsonObject::from_json_str(r#"{"workspace":"household"}"#)
                .unwrap(),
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
            options: spiti_plugin_api::JsonObject::from_json_str(r#"{"workspace":"household"}"#)
                .unwrap(),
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
        assert!(res.message.is_some());

        let published: Vec<Event> = transport.events().into_iter().map(|(_, ev)| ev).collect();
        assert_eq!(published.len(), 1);
        assert!(published[0].content.starts_with("@quill-964-agy Notes: "));
        assert_eq!(
            published[0].content.chars().count(),
            nip29_questions::MAX_CONTENT_CHARS
        );
    }

    #[test]
    fn open_stream_fires_when_answer_arrives_with_earlier_timestamp_than_latest_message() {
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
            options: spiti_plugin_api::JsonObject::from_json_str(r#"{"workspace":"household"}"#)
                .unwrap(),
        };

        let rt = tokio::runtime::Runtime::new().unwrap();
        let mut stream = provider.open_stream(&ctx, "channels/household").unwrap();
        assert_eq!(stream.initial_revision().unwrap(), None);
        let initial_rev = rt
            .block_on(async {
                tokio::time::timeout(Duration::from_secs(3), stream.next_revision()).await
            })
            .expect("initial stream revision should arrive")
            .expect("stream error")
            .expect("stream ended unexpectedly");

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
        rt.block_on(async {
            mock_relay.push(skewed_answer).await;
        });

        let next_rev = rt
            .block_on(async {
                tokio::time::timeout(Duration::from_secs(2), stream.next_revision()).await
            })
            .expect("open_stream must fire even when answer timestamp < latest message timestamp")
            .expect("stream error")
            .expect("stream ended unexpectedly");
        assert!(next_rev > initial_rev);

        let updated_artifact = provider.read(&ctx, "channels/household").unwrap();
        let updated_cursor = updated_artifact.cursor.clone().unwrap();
        assert_ne!(updated_cursor, initial_cursor);

        let updated: MosaicoChannelPayloadDto =
            serde_json::from_slice(&updated_artifact.bytes).unwrap();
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
            options: spiti_plugin_api::JsonObject::empty(),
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

    async fn wait_for_session_properties(
        provider: &MosaicoPathProvider,
        stream: &mut Box<dyn spiti_plugin_api::PluginRevisionStream>,
        handles: &[String],
        predicate: impl Fn(&MosaicoSessionPropertiesDeltaDto) -> bool,
    ) -> MosaicoSessionPropertiesDeltaDto {
        loop {
            let snap = provider.session_properties_delta(handles, 0, None);
            if predicate(&snap) {
                return snap;
            }
            tokio::time::timeout(Duration::from_secs(3), stream.next_revision())
                .await
                .expect("timed out waiting for session_roster stream revision")
                .expect("session_roster stream error")
                .expect("session_roster stream ended unexpectedly");
        }
    }

    #[test]
    fn session_properties_delta_tracks_open_and_answered_questions_incrementally() {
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
        let plugin = crate::MosaicoPlugin::with_client(Arc::clone(&client));
        let provider = MosaicoPathProvider::new(Arc::clone(&client));
        let rt = tokio::runtime::Runtime::new().unwrap();

        let handles = vec!["@flint-138-agy".to_string(), "ember-agy".to_string()];
        let mut init_stream = spiti_plugin_api::SpitiRustPlugin::open_stream(
            &plugin,
            "session_roster",
            "",
        )
        .unwrap();
        let _ = init_stream.initial_revision().unwrap();
        let snap1 = rt.block_on(wait_for_session_properties(
            &provider,
            &mut init_stream,
            &handles,
            |snap| {
                snap.changed
                    .get("flint-138-agy")
                    .is_some_and(|s| s.complete)
                    && snap.changed.get("ember-agy").is_some_and(|s| s.complete)
            },
        ));
        assert!(snap1.full_snapshot);
        assert_eq!(
            snap1.changed.get("flint-138-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: Some(true),
                unanswered_count: 1,
                complete: true,
            })
        );
        assert_eq!(
            snap1.changed.get("ember-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: Some(false),
                unanswered_count: 0,
                complete: true,
            })
        );

        let mut stream = spiti_plugin_api::SpitiRustPlugin::open_stream(
            &plugin,
            "session_roster",
            "",
        )
        .unwrap();
        assert_eq!(stream.initial_revision().unwrap(), Some(snap1.revision));

        // Ordinary chat message (no questions/answers) must NOT bump roster_rev or wake waiters.
        let chat_ev = sign_event(
            &agent_b,
            EventBuilder::new()
                .kind(KIND_CHAT)
                .created_at(Timestamp::from_secs(125))
                .tag(custom_tag("h", ["household"]))
                .set_content("just normal chatter"),
        );
        rt.block_on(async {
            mock_relay.push(chat_ev).await;
            let woke =
                tokio::time::timeout(Duration::from_millis(120), stream.next_revision()).await;
            assert!(
                woke.is_err(),
                "ordinary chat must not wake session_roster stream"
            );
        });

        // Publish a valid answer to the question; waiter must wake and delta must include ONLY flint-138-agy.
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
        let new_rev = rt.block_on(async {
            mock_relay.push(answer_ev).await;
            tokio::time::timeout(Duration::from_secs(2), stream.next_revision())
                .await
                .expect("answer must wake session_roster stream")
                .expect("session_roster stream error")
                .expect("session_roster stream ended unexpectedly")
        });
        assert!(new_rev > snap1.revision);

        let delta2 = provider.session_properties_delta(&handles, snap1.revision, None);
        assert!(!delta2.full_snapshot);
        assert_eq!(delta2.revision, new_rev);
        assert_eq!(
            delta2.changed.get("flint-138-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: Some(false),
                unanswered_count: 0,
                complete: true,
            })
        );
        assert!(
            !delta2.changed.contains_key("ember-agy"),
            "unchanged handle must not be re-emitted in incremental delta"
        );
    }

    #[test]
    fn session_properties_delta_marks_incomplete_when_relay_unavailable_or_handle_unknown() {
        let client_no_relay = Arc::new(MosaicoNip29Client::with_transport(
            MosaicoLocalConfig {
                relay: Some("not-a-valid-relay-url".to_string()),
                nsec: None,
            },
            Arc::new(MockTransport::new()) as Arc<dyn fava_relay::Transport>,
        ));
        let provider_no_relay = MosaicoPathProvider::new(client_no_relay);
        let unavailable =
            provider_no_relay.session_properties_delta(&["flint-138-agy".to_string()], 0, None);
        assert!(unavailable.full_snapshot);
        assert_eq!(
            unavailable.changed.get("flint-138-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: None,
                unanswered_count: 0,
                complete: false,
            })
        );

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
        let unknown = provider.session_properties_delta(&["ghost-agent".to_string()], 0, None);
        assert!(unknown.full_snapshot);
        assert_eq!(
            unknown.changed.get("ghost-agent"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: None,
                unanswered_count: 0,
                complete: false,
            })
        );
    }

    #[test]
    fn open_stream_session_roster_wakes_on_question_arrival_answer_and_config_reset() {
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
        let plugin = crate::MosaicoPlugin::with_client(Arc::clone(&client));
        let provider = Arc::new(MosaicoPathProvider::new(Arc::clone(&client)));
        let handles = vec!["flint-138-agy".to_string()];
        let rt = tokio::runtime::Runtime::new().unwrap();

        let mut init_stream = spiti_plugin_api::SpitiRustPlugin::open_stream(
            &plugin,
            "session_roster",
            "",
        )
        .unwrap();
        let _ = init_stream.initial_revision().unwrap();
        let initial = rt.block_on(wait_for_session_properties(
            &provider,
            &mut init_stream,
            &handles,
            |snap| {
                snap.changed
                    .get("flint-138-agy")
                    .is_some_and(|s| s.complete)
            },
        ));
        assert!(initial.full_snapshot);
        assert_eq!(
            initial.changed["flint-138-agy"].unanswered_questions,
            Some(false)
        );

        let mut stream = spiti_plugin_api::SpitiRustPlugin::open_stream(
            &plugin,
            "session_roster",
            "",
        )
        .unwrap();
        assert_eq!(stream.initial_revision().unwrap(), Some(initial.revision));

        // 1. Question arrival wakes waiter.
        let q_event = build_question_event(
            &agent_signer,
            "household",
            150,
            "Ship this?",
            &[sample_single_choice_question()],
        );
        let q_root_id = q_event.id.to_hex();
        let relay_for_q = transport.relay(&relay);
        let rev_after_q = rt.block_on(async {
            let push_task = tokio::spawn(async move {
                tokio::time::sleep(Duration::from_millis(40)).await;
                relay_for_q.push(q_event).await;
            });
            let next_rev = tokio::time::timeout(Duration::from_secs(3), stream.next_revision())
                .await
                .expect("question arrival must wake stream")
                .expect("stream error")
                .expect("stream ended unexpectedly");
            push_task.await.unwrap();
            next_rev
        });
        let delta_q = provider.session_properties_delta(&handles, initial.revision, None);
        assert!(!delta_q.full_snapshot);
        assert_eq!(delta_q.revision, rev_after_q);
        assert_eq!(
            delta_q.changed["flint-138-agy"].unanswered_questions,
            Some(true)
        );

        // 2. Answer arrival wakes waiter.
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
        let rev_after_a = rt.block_on(async {
            let push_task = tokio::spawn(async move {
                tokio::time::sleep(Duration::from_millis(40)).await;
                relay_for_a.push(answer_ev).await;
            });
            let next_rev = tokio::time::timeout(Duration::from_secs(3), stream.next_revision())
                .await
                .expect("answer arrival must wake stream")
                .expect("stream error")
                .expect("stream ended unexpectedly");
            push_task.await.unwrap();
            next_rev
        });
        let delta_a = provider.session_properties_delta(&handles, rev_after_q, None);
        assert!(!delta_a.full_snapshot);
        assert_eq!(delta_a.revision, rev_after_a);
        assert_eq!(
            delta_a.changed["flint-138-agy"].unanswered_questions,
            Some(false)
        );

        // 3. update_local_config resets sessions and MUST wake active waiter without deadlock,
        //    and the next delta with old rev MUST return full_snapshot = true.
        let provider_for_reset = Arc::clone(&provider);
        let relay_url_owned = relay_url.to_string();
        let rev_after_reset = rt.block_on(async {
            let reset_task = tokio::spawn(async move {
                tokio::time::sleep(Duration::from_millis(40)).await;
                provider_for_reset.update_local_config(MosaicoLocalConfig {
                    relay: Some(relay_url_owned),
                    nsec: None,
                });
            });
            let next_rev = tokio::time::timeout(Duration::from_secs(3), stream.next_revision())
                .await
                .expect("update_local_config must wake stream without deadlock")
                .expect("stream error")
                .expect("stream ended unexpectedly");
            reset_task.await.unwrap();
            next_rev
        });
        assert!(rev_after_reset > rev_after_a);
        let delta_after_reset = provider.session_properties_delta(&handles, rev_after_a, None);
        assert!(
            delta_after_reset.full_snapshot,
            "stale rev after config reset must force full_snapshot"
        );
        assert!(delta_after_reset.changed.contains_key("flint-138-agy"));
    }

    #[test]
    fn client_caches_default_signer_and_invalidates_on_config_update() {
        let relay_url = "wss://nip29.test.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);
        let relay_signer = LocalSigner::generate();
        let op_nsec_1 = "11".repeat(32);
        let op_nsec_2 = "22".repeat(32);
        let op_signer_1 = crate::signer::parse_local_signer(&op_nsec_1).unwrap();
        let op_signer_2 = crate::signer::parse_local_signer(&op_nsec_2).unwrap();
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
                nsec: Some(op_nsec_1),
            },
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        ));

        assert_eq!(client.operator_pubkey(None), Some(op_signer_1.public_key()));
        assert_eq!(client.signer_resolution_count(), 1);
        // Repeated calls reuse cached signer (0 additional derivations).
        assert_eq!(client.operator_pubkey(None), Some(op_signer_1.public_key()));
        assert_eq!(client.operator_pubkey(None), Some(op_signer_1.public_key()));
        assert_eq!(client.signer_resolution_count(), 1);

        // Config update invalidates cache and derives new signer once.
        client.update_local_config(MosaicoLocalConfig {
            relay: Some(relay_url.to_string()),
            nsec: Some(op_nsec_2),
        });
        assert_eq!(client.operator_pubkey(None), Some(op_signer_2.public_key()));
        assert_eq!(client.signer_resolution_count(), 2);
    }

    #[test]
    fn session_properties_matches_questions_by_pubkey_without_profile() {
        let relay_url = "wss://nip29.test.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);

        let relay_signer = LocalSigner::generate();
        let slug_only_agent = LocalSigner::generate();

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
        let plugin = crate::MosaicoPlugin::with_client(Arc::clone(&client));
        let provider = MosaicoPathProvider::new(client);
        let handles = vec!["slug-only-agy".to_string()];
        let rt = tokio::runtime::Runtime::new().unwrap();
        let mut stream = spiti_plugin_api::SpitiRustPlugin::open_stream(
            &plugin,
            "session_roster",
            "",
        )
        .unwrap();
        let _ = stream.initial_revision().unwrap();
        let snap = rt.block_on(wait_for_session_properties(
            &provider,
            &mut stream,
            &handles,
            |snap| {
                snap.changed
                    .get("slug-only-agy")
                    .is_some_and(|s| s.complete)
            },
        ));
        assert_eq!(
            snap.changed.get("slug-only-agy"),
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
        let _ = client.fetch_group_metadata(None).unwrap();
        let _ = client.fetch_profiles(None).unwrap();
        let _ = client.fetch_statuses(None).unwrap();
        let provider = MosaicoPathProvider::new(client);

        let snap = provider.session_properties_delta(&["no-channel-agy".to_string()], 0, None);
        assert_eq!(
            snap.changed.get("no-channel-agy"),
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
    fn interrogate_r1_channel_initial_sync_timeout_keeps_session_incomplete() {
        let relay_url = "wss://nip29.test.local";
        let relay = RelayUrl::parse(relay_url).unwrap();
        let transport = Arc::new(MockTransport::new());
        let mock_relay = transport.relay(&relay);

        let relay_signer = LocalSigner::generate();
        let agent_signer = LocalSigner::generate();
        let q_event = build_question_event(
            &agent_signer,
            "household",
            120,
            "Ready to ship?",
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
            q_event,
        ]);

        let client = Arc::new(
            MosaicoNip29Client::with_transport(
                MosaicoLocalConfig {
                    relay: Some(relay_url.to_string()),
                    nsec: None,
                },
                Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
            )
            .with_initial_sync_timeout(Duration::from_millis(80)),
        );
        let plugin = crate::MosaicoPlugin::with_client(Arc::clone(&client));
        let provider = MosaicoPathProvider::new(Arc::clone(&client));

        // Sync base subscriptions (groups, profiles, statuses) first.
        let _ = client.fetch_group_metadata(None).unwrap();
        let _ = client.fetch_profiles(None).unwrap();
        let _ = client.fetch_statuses(None).unwrap();

        // Now stall the channel REQ so EOSE never arrives.
        mock_relay.silent(true);
        let handles = vec!["flint-138-agy".to_string()];
        let timed_out = provider.session_properties_delta(&handles, 0, None);
        assert_eq!(
            timed_out.changed.get("flint-138-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: None,
                unanswered_count: 0,
                complete: false,
            }),
            "Channel REQ without EOSE must NOT latch ch.synced = true"
        );

        // Once the relay answers the held REQ and delivers EOSE, the session becomes complete.
        let mut stream = spiti_plugin_api::SpitiRustPlugin::open_stream(
            &plugin,
            "session_roster",
            "",
        )
        .unwrap();
        let _ = stream.initial_revision().unwrap();
        mock_relay.silent(false);
        let rt = tokio::runtime::Runtime::new().unwrap();
        rt.block_on(mock_relay.answer_held());
        let recovered = rt.block_on(wait_for_session_properties(
            &provider,
            &mut stream,
            &handles,
            |snap| {
                snap.changed
                    .get("flint-138-agy")
                    .is_some_and(|s| s.complete)
            },
        ));
        assert_eq!(
            recovered.changed.get("flint-138-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: Some(true),
                unanswered_count: 1,
                complete: true,
            })
        );
    }

    #[test]
    fn interrogate_r2_relay_closed_after_eose_unsyncs_and_evicts_channel() {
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
                    .tag(custom_tag("state", ["working"]))
                    .tag(custom_tag("h", ["household"])),
            ),
        ]);

        let client = Arc::new(
            MosaicoNip29Client::with_transport(
                MosaicoLocalConfig {
                    relay: Some(relay_url.to_string()),
                    nsec: None,
                },
                Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
            )
            .with_initial_sync_timeout(Duration::from_millis(80)),
        );
        let plugin = crate::MosaicoPlugin::with_client(Arc::clone(&client));
        let provider = Arc::new(MosaicoPathProvider::new(Arc::clone(&client)));
        let handles = vec!["flint-138-agy".to_string()];
        let rt = tokio::runtime::Runtime::new().unwrap();

        let mut init_stream = spiti_plugin_api::SpitiRustPlugin::open_stream(
            &plugin,
            "session_roster",
            "",
        )
        .unwrap();
        let _ = init_stream.initial_revision().unwrap();
        let initial = rt.block_on(wait_for_session_properties(
            &provider,
            &mut init_stream,
            &handles,
            |snap| {
                snap.changed
                    .get("flint-138-agy")
                    .is_some_and(|s| s.complete)
            },
        ));
        assert_eq!(
            initial.changed.get("flint-138-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: Some(false),
                unanswered_count: 0,
                complete: true,
            })
        );

        let channel_sub_id = transport
            .reqs()
            .into_iter()
            .find(|(_, _, filters)| {
                filters
                    .iter()
                    .any(|f| f.kinds.as_ref().is_some_and(|ks| ks.contains(&KIND_CHAT)))
            })
            .map(|(_, sub_id, _)| sub_id)
            .expect("channel kind:9 REQ must have been sent");
        let chat_req_count_before = transport
            .reqs()
            .into_iter()
            .filter(|(_, _, filters)| {
                filters
                    .iter()
                    .any(|f| f.kinds.as_ref().is_some_and(|ks| ks.contains(&KIND_CHAT)))
            })
            .count();

        let mut stream = spiti_plugin_api::SpitiRustPlugin::open_stream(
            &plugin,
            "session_roster",
            "",
        )
        .unwrap();
        assert_eq!(stream.initial_revision().unwrap(), Some(initial.revision));

        // Simulate relay sending CLOSED on the already-synced channel subscription.
        let relay_for_close = transport.relay(&relay);
        let sub_id_for_close = channel_sub_id.clone();
        let rev_after_close = rt.block_on(async {
            let close_task = tokio::spawn(async move {
                tokio::time::sleep(Duration::from_millis(20)).await;
                relay_for_close
                    .reply(fava_primitives::RelayMessage::Closed {
                        subscription_id: sub_id_for_close,
                        message: "restricted: members only".to_string(),
                    })
                    .await;
            });
            let next_rev = tokio::time::timeout(Duration::from_secs(3), stream.next_revision())
                .await
                .expect("CLOSED on synced channel must unsync and wake roster stream")
                .expect("stream error")
                .expect("stream ended unexpectedly");
            close_task.await.unwrap();
            next_rev
        });
        assert!(rev_after_close > initial.revision);

        // Immediately after CLOSED (inside the 1s backoff window), session_properties_delta must
        // report complete: false and must NOT open a replacement REQ yet.
        let after_close = provider.session_properties_delta(&handles, initial.revision, None);
        assert_eq!(
            after_close.changed.get("flint-138-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: None,
                unanswered_count: 0,
                complete: false,
            }),
            "CLOSED channel must report complete: false, unanswered_questions: None"
        );
        let chat_req_count_during_backoff = transport
            .reqs()
            .into_iter()
            .filter(|(_, _, filters)| {
                filters
                    .iter()
                    .any(|f| f.kinds.as_ref().is_some_and(|ks| ks.contains(&KIND_CHAT)))
            })
            .count();
        assert_eq!(
            chat_req_count_during_backoff, chat_req_count_before,
            "CLOSED channel must respect exponential backoff before re-subscribing"
        );

        // Wait for the scheduled retry task to re-subscribe and recover to complete: true.
        let recovered = rt.block_on(wait_for_session_properties(
            &provider,
            &mut stream,
            &handles,
            |snap| {
                snap.changed
                    .get("flint-138-agy")
                    .is_some_and(|s| s.complete)
            },
        ));
        assert_eq!(
            recovered.changed.get("flint-138-agy"),
            Some(&MosaicoSessionPropertyStateDto {
                unanswered_questions: Some(false),
                unanswered_count: 0,
                complete: true,
            }),
            "Evicted channel must retry and recover to complete: true once backoff expires"
        );
        let chat_req_count_after = transport
            .reqs()
            .into_iter()
            .filter(|(_, _, filters)| {
                filters
                    .iter()
                    .any(|f| f.kinds.as_ref().is_some_and(|ks| ks.contains(&KIND_CHAT)))
            })
            .count();
        assert!(
            chat_req_count_after > chat_req_count_before,
            "CLOSED channel subscription must be evicted and re-subscribed by retry task"
        );
    }

    #[test]
    fn interrogate_r3_resolve_defaults_invalidates_cache_on_env_mutation() {
        let _env_lock = crate::client::ENV_TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        struct EnvGuard {
            prev_relay: Option<std::ffi::OsString>,
            prev_nsec: Option<std::ffi::OsString>,
        }
        impl Drop for EnvGuard {
            fn drop(&mut self) {
                match &self.prev_relay {
                    Some(v) => unsafe { std::env::set_var("MOSAICO_RELAY", v) },
                    None => unsafe { std::env::remove_var("MOSAICO_RELAY") },
                }
                match &self.prev_nsec {
                    Some(v) => unsafe { std::env::set_var("MOSAICO_NSEC", v) },
                    None => unsafe { std::env::remove_var("MOSAICO_NSEC") },
                }
            }
        }
        let _guard = EnvGuard {
            prev_relay: std::env::var_os("MOSAICO_RELAY"),
            prev_nsec: std::env::var_os("MOSAICO_NSEC"),
        };

        let relay_a = "wss://nip29-env-a.test.local";
        let relay_b = "wss://nip29-env-b.test.local";
        let nsec_1 = "11".repeat(32);
        let nsec_2 = "22".repeat(32);
        let signer_1 = crate::signer::parse_local_signer(&nsec_1).unwrap();
        let signer_2 = crate::signer::parse_local_signer(&nsec_2).unwrap();

        let transport = Arc::new(MockTransport::new());
        let client = MosaicoNip29Client::with_transport(
            MosaicoLocalConfig::default(),
            Arc::clone(&transport) as Arc<dyn fava_relay::Transport>,
        );

        unsafe {
            std::env::set_var("MOSAICO_RELAY", relay_a);
            std::env::set_var("MOSAICO_NSEC", &nsec_1);
        }
        assert_eq!(client.operator_pubkey(None), Some(signer_1.public_key()));
        assert_eq!(client.signer_resolution_count(), 1);
        // Steady-state call hits cache with zero extra derivations.
        assert_eq!(client.operator_pubkey(None), Some(signer_1.public_key()));
        assert_eq!(client.signer_resolution_count(), 1);

        // Mutating MOSAICO_NSEC invalidates cache immediately.
        unsafe {
            std::env::set_var("MOSAICO_NSEC", &nsec_2);
        }
        assert_eq!(client.operator_pubkey(None), Some(signer_2.public_key()));
        assert_eq!(client.signer_resolution_count(), 2);

        // Mutating MOSAICO_RELAY invalidates cache immediately.
        unsafe {
            std::env::set_var("MOSAICO_RELAY", relay_b);
        }
        assert_eq!(client.operator_pubkey(None), Some(signer_2.public_key()));
        assert_eq!(client.signer_resolution_count(), 3);
    }

    #[test]
    fn interrogate_r4_duplicate_handles_deterministically_prefer_newest_status() {
        use crate::roster::{RosterRevisionClock, SessionRoster};
        use fava::ObservationChange;

        let older_signer = LocalSigner::generate();
        let newer_signer = LocalSigner::generate();

        let older_profile = Arc::new(sign_event(
            &older_signer,
            EventBuilder::new()
                .kind(KIND_PROFILE)
                .created_at(Timestamp::from_secs(100))
                .set_content(r#"{"name":"dup-agent"}"#),
        ));
        let newer_profile = Arc::new(sign_event(
            &newer_signer,
            EventBuilder::new()
                .kind(KIND_PROFILE)
                .created_at(Timestamp::from_secs(200))
                .set_content(r#"{"name":"dup-agent"}"#),
        ));
        let older_status = Arc::new(sign_event(
            &older_signer,
            EventBuilder::new()
                .kind(KIND_STATUS)
                .created_at(Timestamp::from_secs(100))
                .tag(custom_tag("d", ["status"]))
                .tag(custom_tag("state", ["working"]))
                .tag(custom_tag("h", ["household"])),
        ));
        let newer_status = Arc::new(sign_event(
            &newer_signer,
            EventBuilder::new()
                .kind(KIND_STATUS)
                .created_at(Timestamp::from_secs(200))
                .tag(custom_tag("d", ["status"]))
                .tag(custom_tag("state", ["working"]))
                .tag(custom_tag("h", ["household"])),
        ));
        let older_question = Arc::new(build_question_event(
            &older_signer,
            "household",
            120,
            "Old agent question?",
            &[sample_single_choice_question()],
        ));

        for iteration in 0..32 {
            let clock = Arc::new(RosterRevisionClock::new());
            let roster = SessionRoster::new(clock);
            let profiles = if iteration % 2 == 0 {
                vec![Arc::clone(&older_profile), Arc::clone(&newer_profile)]
            } else {
                vec![Arc::clone(&newer_profile), Arc::clone(&older_profile)]
            };
            let statuses = if iteration % 2 == 0 {
                vec![Arc::clone(&older_status), Arc::clone(&newer_status)]
            } else {
                vec![Arc::clone(&newer_status), Arc::clone(&older_status)]
            };
            roster.apply_profiles_change(ObservationChange {
                added_or_updated: profiles.into_iter().collect(),
                removed: Default::default(),
            });
            roster.apply_statuses_change(ObservationChange {
                added_or_updated: statuses.into_iter().collect(),
                removed: Default::default(),
            });
            roster.apply_channel_change(
                "household",
                ObservationChange {
                    added_or_updated: [Arc::clone(&older_question)].into_iter().collect(),
                    removed: Default::default(),
                },
            );
            roster.mark_base_synced(crate::client::BaseSubKind::Groups);
            roster.mark_base_synced(crate::client::BaseSubKind::Profiles);
            roster.mark_base_synced(crate::client::BaseSubKind::Statuses);
            roster.mark_channel_synced("household");

            let snap = roster.delta(&["dup-agent".to_string()], 0);
            assert_eq!(
                snap.changed.get("dup-agent"),
                Some(&MosaicoSessionPropertyStateDto {
                    unanswered_questions: Some(false),
                    unanswered_count: 0,
                    complete: true,
                }),
                "iteration {iteration}: newest status pubkey must win deterministically over older duplicate handle"
            );
        }
    }
}

//! `MosaicoPathProvider` implementing `spiti_plugin_api::PathProvider`.

use std::path::PathBuf;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use spiti_plugin_api::{
    ArtifactPayload, DeltaKind, NodeCapabilities, PathProvider, PluginError, ProviderAction,
    ProviderActionResult, ProviderContext, ProviderDelta, StatusTone, VirtualNode, VirtualPage,
    validate_rel_path,
};

use crate::client::{MosaicoSocketClient, ensure_hash_prefix, strip_hash_prefix};
use crate::signer::resolve_operator_nsec;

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
    pub workspace: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub include_workspaces: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub exclude_workspaces: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub include_channels: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub exclude_channels: Vec<String>,
    #[serde(default)]
    pub include_stopped_sessions: bool,
}

impl MosaicoMountOptions {
    fn normalize_token(raw: &str) -> Option<String> {
        let norm = strip_hash_prefix(raw.trim()).to_ascii_lowercase();
        (!norm.is_empty()).then_some(norm)
    }

    fn effective_include_workspaces(&self) -> Vec<String> {
        let mut out = Vec::new();
        if let Some(ws) = self.workspace.as_deref().and_then(Self::normalize_token) {
            out.push(ws);
        }
        for ws in &self.include_workspaces {
            if let Some(norm) = Self::normalize_token(ws) {
                if !out.contains(&norm) {
                    out.push(norm);
                }
            }
        }
        out
    }

    fn effective_exclude_workspaces(&self) -> Vec<String> {
        self.exclude_workspaces
            .iter()
            .filter_map(|ws| Self::normalize_token(ws))
            .collect()
    }

    fn matches_workspace_names(&self, ws_names: &[&str]) -> bool {
        let normalized: Vec<String> = ws_names
            .iter()
            .filter_map(|w| Self::normalize_token(w))
            .collect();
        let includes = self.effective_include_workspaces();
        if !includes.is_empty() && !normalized.iter().any(|w| includes.contains(w)) {
            return false;
        }
        let excludes = self.effective_exclude_workspaces();
        if !excludes.is_empty() && normalized.iter().any(|w| excludes.contains(w)) {
            return false;
        }
        true
    }

    fn channel_matches_pattern(channel_norm: &str, pattern_norm: &str) -> bool {
        channel_norm == pattern_norm
            || channel_norm
                .strip_prefix(pattern_norm)
                .is_some_and(|rest| rest.starts_with('/'))
    }

    fn matches_channel(&self, channel_ref: &str) -> bool {
        let Some(ch_norm) = Self::normalize_token(channel_ref) else {
            return false;
        };
        let root_ws = ch_norm.split('/').next().unwrap_or("");
        if !self.matches_workspace_names(&[root_ws]) {
            return false;
        }
        let include_channels: Vec<String> = self
            .include_channels
            .iter()
            .filter_map(|c| Self::normalize_token(c))
            .collect();
        if !include_channels.is_empty()
            && !include_channels
                .iter()
                .any(|pat| Self::channel_matches_pattern(&ch_norm, pat))
        {
            return false;
        }
        let exclude_channels: Vec<String> = self
            .exclude_channels
            .iter()
            .filter_map(|c| Self::normalize_token(c))
            .collect();
        if !exclude_channels.is_empty()
            && exclude_channels
                .iter()
                .any(|pat| Self::channel_matches_pattern(&ch_norm, pat))
        {
            return false;
        }
        true
    }

    fn matches_session(&self, ws_names: &[&str], channels: &[String]) -> bool {
        if !self.matches_workspace_names(ws_names) {
            return false;
        }
        let has_include_ch = self
            .include_channels
            .iter()
            .any(|c| Self::normalize_token(c).is_some());
        let has_exclude_ch = self
            .exclude_channels
            .iter()
            .any(|c| Self::normalize_token(c).is_some());
        if has_include_ch {
            return channels.iter().any(|ch| self.matches_channel(ch));
        }
        if has_exclude_ch && !channels.is_empty() {
            return channels.iter().any(|ch| self.matches_channel(ch));
        }
        true
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MosaicoMessageDto {
    pub id: String,
    pub from: String,
    pub recipients: Vec<String>,
    pub body: String,
    pub created_at: u64,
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

pub struct MosaicoPathProvider {
    client: MosaicoSocketClient,
}

impl MosaicoPathProvider {
    pub fn new(socket_override: Option<PathBuf>) -> Self {
        Self {
            client: MosaicoSocketClient::new(socket_override),
        }
    }

    fn parse_options(ctx: &ProviderContext) -> MosaicoMountOptions {
        if ctx.options_json.trim().is_empty() {
            return MosaicoMountOptions::default();
        }
        serde_json::from_str(&ctx.options_json).unwrap_or_default()
    }

    fn fetch_sessions(
        &self,
        opts: &MosaicoMountOptions,
    ) -> Result<Vec<MosaicoSessionSummaryDto>, PluginError> {
        let params = if opts.include_stopped_sessions {
            json!({})
        } else {
            json!({ "running_only": true })
        };
        let ok = self.client.call("operator_sessions", params)?;
        let raw_sessions = ok
            .get("sessions")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();

        let mut out = Vec::new();
        for s in raw_sessions {
            let handle = s.get("handle").and_then(Value::as_str).unwrap_or("").trim();
            if handle.is_empty() {
                continue;
            }
            let channels = extract_session_channels(&s);
            let ws_names: Vec<&str> = s
                .get("workspaces")
                .and_then(Value::as_array)
                .map(|arr| {
                    arr.iter()
                        .flat_map(|w| {
                            [
                                w.get("id").and_then(Value::as_str),
                                w.get("name").and_then(Value::as_str),
                            ]
                        })
                        .flatten()
                        .collect()
                })
                .unwrap_or_default();
            if !opts.matches_session(&ws_names, &channels) {
                continue;
            }
            out.push(MosaicoSessionSummaryDto {
                handle: handle.to_string(),
                agent: s
                    .get("agent")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string(),
                state: s
                    .get("state")
                    .and_then(Value::as_str)
                    .unwrap_or("offline")
                    .to_string(),
                title: s
                    .get("title")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string(),
                activity: s
                    .get("activity")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string(),
                host: s
                    .get("host")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string(),
                running: s.get("running").and_then(Value::as_bool).unwrap_or(false),
                channels,
            });
        }
        Ok(out)
    }

    fn fetch_permanent_agents(&self) -> Result<Vec<MosaicoPermanentAgentDto>, PluginError> {
        let ok = self.client.call("agent_inventory", json!({}))?;
        let raw = ok
            .get("agents")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        let mut out = Vec::new();
        for a in raw {
            let slug = a.get("slug").and_then(Value::as_str).unwrap_or("").trim();
            if slug.is_empty() {
                continue;
            }
            let harness = a
                .get("harness")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string();
            let use_criteria = a
                .get("use_criteria")
                .and_then(Value::as_str)
                .unwrap_or("")
                .trim()
                .to_string();
            let (source_kind, fallback_desc) = match a.get("source") {
                Some(Value::Object(map)) if map.contains_key("Durable") => {
                    ("configured".to_string(), "Configured agent".to_string())
                }
                Some(Value::Object(map)) if map.contains_key("DetectedProfile") => (
                    "native_profile".to_string(),
                    "Native agent profile".to_string(),
                ),
                Some(Value::String(s)) if s == "DetectedHarness" => (
                    "generic".to_string(),
                    format!("Generic {} agent", display_harness_name(&harness)),
                ),
                _ => ("agent".to_string(), "Mosaico agent".to_string()),
            };
            let description = if use_criteria.is_empty() {
                fallback_desc
            } else {
                use_criteria.clone()
            };
            out.push(MosaicoPermanentAgentDto {
                slug: slug.to_string(),
                harness,
                use_criteria,
                source_kind,
                description,
            });
        }
        Ok(out)
    }

    fn fetch_channel_entries(
        &self,
        opts: &MosaicoMountOptions,
    ) -> Result<Vec<(String, String, Option<u64>, bool)>, PluginError> {
        let includes = opts.effective_include_workspaces();
        let params = if includes.len() == 1 {
            json!({ "workspace": ensure_hash_prefix(&includes[0]) })
        } else {
            json!({ "recursive": true })
        };
        let ok = self.client.call("channel_list", params)?;
        let mut flat = Vec::new();
        if let Some(sections) = ok.get("sections").and_then(Value::as_array) {
            for sec in sections {
                if let Some(channels) = sec.get("channels").and_then(Value::as_array) {
                    flatten_channels(channels, &mut flat);
                }
            }
        }
        flat.retain(|(path, _, _, _)| opts.matches_channel(path));
        Ok(flat)
    }

    fn channel_nodes(&self, opts: &MosaicoMountOptions) -> Result<Vec<VirtualNode>, PluginError> {
        let entries = self.fetch_channel_entries(opts)?;
        Ok(entries
            .into_iter()
            .map(|(path, _about, agents, has_children)| {
                let slug = strip_hash_prefix(&path).to_string();
                VirtualNode {
                    rel_path: format!("channels/{slug}"),
                    title: path,
                    resource_kind: "mosaico.channel".to_string(),
                    is_container: has_children,
                    icon: Some("number".to_string()),
                    badge_text: agents.filter(|&n| n > 0).map(|n| n.to_string()),
                    status_tone: agents.filter(|&n| n > 0).map(|_| StatusTone::Active),
                }
            })
            .collect())
    }

    fn session_nodes(&self, opts: &MosaicoMountOptions) -> Result<Vec<VirtualNode>, PluginError> {
        let sessions = self.fetch_sessions(opts)?;
        Ok(sessions
            .into_iter()
            .map(|s| VirtualNode {
                rel_path: format!("sessions/{}", s.handle),
                title: format!("@{}", s.handle),
                resource_kind: "mosaico.session".to_string(),
                is_container: false,
                icon: Some("terminal".to_string()),
                badge_text: Some(s.state.clone()),
                status_tone: Some(tone_for_state(&s.state)),
            })
            .collect())
    }

    fn fetch_exact_channel_messages(
        &self,
        channel_with_hash: &str,
        limit: u32,
    ) -> Result<Vec<MosaicoMessageDto>, PluginError> {
        let target = ensure_hash_prefix(channel_with_hash);
        let ok = self.client.call(
            "channel_search",
            json!({
                "channels": [target],
                "limit": limit,
            }),
        )?;
        let mut messages = Vec::new();
        if let Some(channels) = ok.get("channels").and_then(Value::as_array) {
            for ch in channels {
                let ch_ref = ch.get("ref").and_then(Value::as_str).unwrap_or("");
                // Exact channel filter so subchannel messages do not leak into parent channels.
                if ch_ref != target {
                    continue;
                }
                if let Some(msgs) = ch.get("messages").and_then(Value::as_array) {
                    for m in msgs {
                        messages.push(MosaicoMessageDto {
                            id: m
                                .get("id")
                                .and_then(Value::as_str)
                                .unwrap_or("")
                                .to_string(),
                            from: m
                                .get("from")
                                .and_then(Value::as_str)
                                .unwrap_or("")
                                .to_string(),
                            recipients: m
                                .get("recipients")
                                .and_then(Value::as_array)
                                .map(|r| {
                                    r.iter()
                                        .filter_map(Value::as_str)
                                        .map(ToString::to_string)
                                        .collect()
                                })
                                .unwrap_or_default(),
                            body: m
                                .get("body")
                                .and_then(Value::as_str)
                                .unwrap_or("")
                                .to_string(),
                            created_at: m.get("created_at").and_then(Value::as_u64).unwrap_or(0),
                        });
                    }
                }
            }
        }
        messages.sort_by_key(|m| m.created_at);
        Ok(messages)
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
            let sessions = self.fetch_sessions(&opts)?;
            let permanent_agents = self.fetch_permanent_agents()?;
            let dto = MosaicoRosterPayloadDto {
                workspace: opts.workspace,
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

        if let Some(slug) = rel.strip_prefix("channels/") {
            let channel = ensure_hash_prefix(slug);
            let messages = self.fetch_exact_channel_messages(&channel, 50)?;
            let sessions = self.fetch_sessions(&opts).unwrap_or_default();
            let online_agents: Vec<MosaicoSessionSummaryDto> =
                sessions.into_iter().filter(|s| s.running).collect();
            let last_ts = messages.last().map(|m| m.created_at).unwrap_or(0);
            let last_id = messages.last().map(|m| m.id.clone()).unwrap_or_default();
            let dto = MosaicoChannelPayloadDto {
                channel,
                about: String::new(),
                online_agents,
                messages,
            };
            let bytes = serde_json::to_vec(&dto)
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
            return Ok(ArtifactPayload {
                resource_kind: "mosaico.channel".to_string(),
                content_type: "application/json".to_string(),
                bytes,
                cursor: Some(format!("{last_ts}:{last_id}")),
                capabilities: NodeCapabilities {
                    readable: true,
                    streamable: true,
                    writable: true,
                },
            });
        }

        if let Some(raw_handle) = rel.strip_prefix("sessions/") {
            let handle = raw_handle.trim_start_matches('@');
            let mut session_opts = opts.clone();
            session_opts.include_stopped_sessions = true;
            let sessions = self.fetch_sessions(&session_opts)?;
            let found = sessions
                .into_iter()
                .find(|s| s.handle == handle)
                .ok_or_else(|| PluginError::NotFound(format!("session @{handle}")))?;
            let mut messages = Vec::new();
            if let Some(primary_ch) = found.channels.first() {
                if let Ok(ch_msgs) = self.fetch_exact_channel_messages(primary_ch, 40) {
                    messages = ch_msgs
                        .into_iter()
                        .filter(|m| {
                            m.from == found.handle
                                || m.recipients.iter().any(|r| r.contains(&found.handle))
                                || m.body.contains(&found.handle)
                        })
                        .collect();
                }
            }
            let last_ts = messages.last().map(|m| m.created_at).unwrap_or(0);
            let last_id = messages.last().map(|m| m.id.clone()).unwrap_or_default();
            let dto = MosaicoSessionPayloadDto {
                handle: found.handle,
                agent: found.agent,
                state: found.state,
                title: found.title,
                activity: found.activity,
                host: found.host,
                channels: found.channels,
                messages,
            };
            let bytes = serde_json::to_vec(&dto)
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
            return Ok(ArtifactPayload {
                resource_kind: "mosaico.session".to_string(),
                content_type: "application/json".to_string(),
                bytes,
                cursor: Some(format!("{last_ts}:{last_id}")),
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
        let rel = validate_rel_path(rel_path)?;
        let channel = if let Some(slug) = rel.strip_prefix("channels/") {
            ensure_hash_prefix(slug)
        } else if let Some(raw_handle) = rel.strip_prefix("sessions/") {
            let handle = raw_handle.trim_start_matches('@');
            let mut opts = Self::parse_options(ctx);
            opts.include_stopped_sessions = true;
            let sessions = self.fetch_sessions(&opts)?;
            sessions
                .into_iter()
                .find(|s| s.handle == handle)
                .and_then(|s| s.channels.into_iter().next())
                .ok_or_else(|| PluginError::NotFound(format!("session @{handle}")))?
        } else {
            return Ok(None);
        };

        let since_ts = since_cursor
            .and_then(|c| c.split(':').next())
            .and_then(|s| s.parse::<u64>().ok());

        let events = self.client.poll_tail(&channel, since_ts, 20, timeout)?;
        if events.is_empty() {
            return Ok(None);
        }

        let refreshed = self.read(ctx, rel)?;
        if refreshed.cursor.as_deref() == since_cursor {
            return Ok(None);
        }
        let cursor = refreshed
            .cursor
            .clone()
            .unwrap_or_else(|| since_ts.unwrap_or(0).to_string());
        Ok(Some(ProviderDelta {
            cursor,
            kind: DeltaKind::Refresh,
            payload: Some(refreshed),
        }))
    }

    fn invoke(
        &self,
        ctx: &ProviderContext,
        rel_path: &str,
        action: ProviderAction,
    ) -> Result<ProviderActionResult, PluginError> {
        let rel = validate_rel_path(rel_path)?;
        let payload: Value = serde_json::from_str(&action.payload_json)
            .map_err(|e| PluginError::InvalidAction(format!("invalid payload_json: {e}")))?;

        match action.action_id.as_str() {
            "send_to_session" => {
                let target = payload
                    .get("target")
                    .and_then(Value::as_str)
                    .map(|s| s.trim().trim_start_matches('@'))
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| {
                        PluginError::InvalidAction("missing target handle".to_string())
                    })?;
                let message = payload
                    .get("message")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| PluginError::InvalidAction("missing message".to_string()))?;
                let nsec = resolve_operator_nsec()?;
                let res = self.client.call(
                    "session_send",
                    json!({
                        "target": target,
                        "nsec": nsec,
                        "message": message,
                    }),
                )?;
                let event_id = res.get("id").and_then(Value::as_str).unwrap_or("");
                let updated = self.read(ctx, rel).ok();
                Ok(ProviderActionResult {
                    ok: true,
                    message: Some(format!("Sent to @{target} ({event_id})")),
                    updated_payload: updated,
                })
            }
            "dispatch_agent" => {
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
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| PluginError::InvalidAction("missing workspace".to_string()))?;
                let message = payload
                    .get("message")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| PluginError::InvalidAction("missing message".to_string()))?;
                let nsec = resolve_operator_nsec()?;
                let mut params = json!({
                    "target": target,
                    "workspace": workspace,
                    "message": message,
                    "nsec": nsec,
                });
                if let Some(channels) = payload.get("channels").and_then(Value::as_array) {
                    params["channels"] = Value::Array(channels.clone());
                }
                let res = self.client.call("dispatch", params)?;
                let handle = res.get("handle").and_then(Value::as_str).unwrap_or(target);
                Ok(ProviderActionResult {
                    ok: true,
                    message: Some(format!("Dispatched @{handle}")),
                    updated_payload: None,
                })
            }
            other => Err(PluginError::InvalidAction(format!(
                "unsupported Mosaico action: {other}"
            ))),
        }
    }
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

fn flatten_channels(channels: &[Value], out: &mut Vec<(String, String, Option<u64>, bool)>) {
    for ch in channels {
        let path = ch.get("path").and_then(Value::as_str).unwrap_or("");
        let about = ch.get("about").and_then(Value::as_str).unwrap_or("");
        let agents = ch.get("agents").and_then(Value::as_u64);
        let children = ch.get("children").and_then(Value::as_array);
        let has_children = children.map(|c| !c.is_empty()).unwrap_or(false);
        if !path.is_empty() {
            out.push((
                ensure_hash_prefix(path),
                about.to_string(),
                agents,
                has_children,
            ));
        }
        if let Some(kids) = children {
            flatten_channels(kids, out);
        }
    }
}

fn extract_session_channels(session: &Value) -> Vec<String> {
    let mut out = Vec::new();
    if let Some(workspaces) = session.get("workspaces").and_then(Value::as_array) {
        for ws in workspaces {
            if let Some(channels) = ws.get("channels").and_then(Value::as_array) {
                for ch in channels {
                    if let Some(id) = ch
                        .get("id")
                        .and_then(Value::as_str)
                        .or_else(|| ch.get("name").and_then(Value::as_str))
                    {
                        out.push(ensure_hash_prefix(id));
                    }
                }
            }
        }
    }
    out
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
    use std::io::{BufRead, BufReader, Write};
    use std::os::unix::net::UnixListener;
    use std::thread;
    use tempfile::TempDir;

    fn spawn_mock_mosaico_daemon() -> (TempDir, PathBuf) {
        let dir = TempDir::new().unwrap();
        let sock_path = dir.path().join("daemon.sock");
        let listener = UnixListener::bind(&sock_path).unwrap();
        thread::spawn(move || {
            for conn in listener.incoming().flatten() {
                let mut reader = BufReader::new(conn.try_clone().unwrap());
                let mut writer = conn;
                let mut hello = String::new();
                if reader.read_line(&mut hello).unwrap_or(0) == 0 {
                    continue;
                }
                let _ = writeln!(writer, r#"{{"protocol":72,"daemon_version":"test"}}"#);
                let _ = writer.flush();

                let mut req_line = String::new();
                if reader.read_line(&mut req_line).unwrap_or(0) == 0 {
                    continue;
                }
                let req: Value = serde_json::from_str(req_line.trim()).unwrap();
                let method = req["method"].as_str().unwrap_or("");
                let resp = match method {
                    "channel_list" => json!({
                        "id": 1,
                        "ok": {
                            "sections": [{
                                "kind": "workspace",
                                "title": "Workspace",
                                "channels": [{
                                    "path": "#household",
                                    "about": "Root",
                                    "agents": 2,
                                    "children": [{
                                        "path": "#household/android",
                                        "about": "Android parity",
                                        "agents": 1
                                    }]
                                }]
                            }]
                        }
                    }),
                    "operator_sessions" => json!({
                        "id": 1,
                        "ok": {
                            "sessions": [{
                                "handle": "quill-964-agy",
                                "agent": "agy",
                                "state": "working",
                                "title": "Plugin architecture",
                                "activity": "",
                                "host": "m3",
                                "running": true,
                                "workspaces": [{
                                    "id": "household",
                                    "name": "household",
                                    "channels": [{"id": "household", "name": "household"}]
                                }]
                            }]
                        }
                    }),
                    "agent_inventory" => json!({
                        "id": 1,
                        "ok": {
                            "agents": [{
                                "slug": "work-organizer-pi",
                                "harness": "pi",
                                "use_criteria": "Kanban triage"
                            }]
                        }
                    }),
                    "channel_search" => json!({
                        "id": 1,
                        "ok": {
                            "channels": [
                                {
                                    "ref": "#household",
                                    "messages": [{
                                        "id": "m1",
                                        "from": "quill-964-agy",
                                        "recipients": ["pablo"],
                                        "body": "Root msg",
                                        "created_at": 100
                                    }]
                                },
                                {
                                    "ref": "#household/android",
                                    "messages": [{
                                        "id": "m2",
                                        "from": "meadow-codex",
                                        "recipients": [],
                                        "body": "Subchannel msg",
                                        "created_at": 101
                                    }]
                                }
                            ]
                        }
                    }),
                    "tail" => {
                        let ev = json!({
                            "id": 1,
                            "item": {
                                "category": "msg",
                                "ts": 102,
                                "channel": "#household",
                                "from": "quill-964-agy",
                                "to": "pablo",
                                "body": "New"
                            }
                        });
                        let _ = writeln!(writer, "{ev}");
                        let _ = writeln!(writer, r#"{{"id":1,"end":true}}"#);
                        let _ = writer.flush();
                        continue;
                    }
                    _ => json!({"id": 1, "error": {"code": "rpc_error", "message": "unknown"}}),
                };
                let _ = writeln!(writer, "{resp}");
                let _ = writer.flush();
            }
        });
        (dir, sock_path)
    }

    #[test]
    fn lists_channels_sessions_and_filters_exact_channel_messages() {
        let (_dir, sock) = spawn_mock_mosaico_daemon();
        let provider = MosaicoPathProvider::new(Some(sock));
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
        assert_eq!(dto.messages[0].id, "m1");

        // Roster includes both live sessions and permanent agents
        let roster_payload = provider.read(&ctx, "").unwrap();
        let roster: MosaicoRosterPayloadDto =
            serde_json::from_slice(&roster_payload.bytes).unwrap();
        assert_eq!(roster.sessions.len(), 1);
        assert_eq!(roster.sessions[0].handle, "quill-964-agy");
        assert_eq!(roster.permanent_agents.len(), 1);
        assert_eq!(roster.permanent_agents[0].slug, "work-organizer-pi");
    }

    #[test]
    fn view_mode_and_channel_workspace_filters_shape_mount_tree() {
        let (_dir, sock) = spawn_mock_mosaico_daemon();
        let provider = MosaicoPathProvider::new(Some(sock));

        let channels_ctx = ProviderContext {
            group_id: "g1".to_string(),
            mount_id: "m-ch".to_string(),
            options_json: serde_json::to_string(&MosaicoMountOptions {
                view: MosaicoViewMode::Channels,
                include_workspaces: vec!["household".to_string()],
                exclude_channels: vec!["#household/android".to_string()],
                ..Default::default()
            })
            .unwrap(),
        };
        assert_eq!(
            provider.stat(&channels_ctx, "").unwrap().resource_kind,
            "mosaico.channels_index"
        );
        let ch_root = provider.list_children(&channels_ctx, "", None, 50).unwrap();
        assert_eq!(ch_root.nodes.len(), 1);
        assert_eq!(ch_root.nodes[0].rel_path, "channels/household");

        let sessions_ctx = ProviderContext {
            group_id: "g1".to_string(),
            mount_id: "m-sess".to_string(),
            options_json: serde_json::to_string(&MosaicoMountOptions {
                view: MosaicoViewMode::Sessions,
                exclude_workspaces: vec!["household".to_string()],
                ..Default::default()
            })
            .unwrap(),
        };
        assert_eq!(
            provider.stat(&sessions_ctx, "").unwrap().resource_kind,
            "mosaico.sessions_index"
        );
        let sess_root = provider.list_children(&sessions_ctx, "", None, 50).unwrap();
        assert!(sess_root.nodes.is_empty());
    }
}

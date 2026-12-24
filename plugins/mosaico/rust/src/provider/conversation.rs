//! Channel destinations and the shared read and poll path for mounted and direct views.

use std::{borrow::Cow, collections::HashMap, time::Duration};

use fava_primitives::PublicKey;

use spiti_plugin_api::{ArtifactPayload, DeltaKind, NodeCapabilities, PluginError, ProviderDelta};

use super::{
    DecodedProfile, LiveSessionRecord, MosaicoChannelPayloadDto, MosaicoMountOptions,
    MosaicoPathProvider, MosaicoSessionSummaryDto, ResolvedChannel,
};
use crate::client::{CHAT_BACKFILL_LIMIT, ensure_hash_prefix};

#[derive(Clone, Copy)]
pub(super) enum MosaicoResourcePath<'a> {
    Root,
    ChannelIndex,
    SessionIndex,
    Channel(&'a str),
    Session(&'a str),
    Unknown(&'a str),
}

impl<'a> MosaicoResourcePath<'a> {
    const CHANNELS: &'static str = "channels";
    const SESSIONS: &'static str = "sessions";

    pub(super) fn mounted(path: &'a str) -> Self {
        match (path, path.split_once('/')) {
            ("", _) => Self::Root,
            (Self::CHANNELS, _) => Self::ChannelIndex,
            (Self::SESSIONS, _) => Self::SessionIndex,
            (_, Some((Self::CHANNELS, channel))) => Self::Channel(channel),
            (_, Some((Self::SESSIONS, handle))) => Self::Session(handle.trim_start_matches('@')),
            _ => Self::Unknown(path),
        }
    }

    pub(super) fn rel_path(self) -> Cow<'a, str> {
        match self {
            Self::Root => "".into(),
            Self::ChannelIndex => Self::CHANNELS.into(),
            Self::SessionIndex => Self::SESSIONS.into(),
            Self::Unknown(path) => path.into(),
            Self::Channel(channel) => format!("{}/{channel}", Self::CHANNELS).into(),
            Self::Session(handle) => format!("{}/{handle}", Self::SESSIONS).into(),
        }
    }

    pub(super) fn direct_channel(channel: &'a str) -> Result<Self, PluginError> {
        let name = channel.trim().trim_start_matches('#').trim_matches('/');
        if name.is_empty() {
            return Err(PluginError::InvalidAction(
                "A channel name is required.".into(),
            ));
        }
        Ok(Self::Channel(name))
    }

    pub(super) fn channel(self) -> Option<&'a str> {
        match self {
            Self::Channel(channel) => Some(channel),
            _ => None,
        }
    }

    pub(super) fn session(self) -> Option<&'a str> {
        match self {
            Self::Session(handle) => Some(handle),
            _ => None,
        }
    }
}

impl MosaicoPathProvider {
    pub(super) fn direct_channel_options(relay: Option<&str>) -> MosaicoMountOptions {
        MosaicoMountOptions {
            relay: relay.map(str::to_string),
            ..MosaicoMountOptions::default()
        }
    }

    pub fn read_direct_channel(
        &self,
        channel: &str,
        relay: Option<&str>,
    ) -> Result<ArtifactPayload, PluginError> {
        self.read_target(
            &Self::direct_channel_options(relay),
            MosaicoResourcePath::direct_channel(channel)?,
        )
    }

    pub fn poll_direct_channel(
        &self,
        channel: &str,
        relay: Option<&str>,
        since_cursor: Option<&str>,
        timeout: Duration,
    ) -> Result<Option<ProviderDelta>, PluginError> {
        self.poll_target(
            &Self::direct_channel_options(relay),
            MosaicoResourcePath::direct_channel(channel)?,
            since_cursor,
            timeout,
        )
    }

    pub(super) fn find_session_conversation(
        &self,
        handle: &str,
        opts: &MosaicoMountOptions,
        profiles: &HashMap<PublicKey, DecodedProfile>,
        channels: &[ResolvedChannel],
    ) -> Result<LiveSessionRecord, PluginError> {
        self.load_sessions(opts, profiles, channels)?
            .into_iter()
            .find(|session| session.dto.handle.eq_ignore_ascii_case(handle))
            .ok_or_else(|| PluginError::NotFound(format!("session @{handle}")))
    }

    pub(super) fn channel_group_id(
        &self,
        target: &str,
        channels: &[ResolvedChannel],
    ) -> Result<String, PluginError> {
        self.resolve_group_id(target, channels)
            .ok_or_else(|| PluginError::NotFound(format!("channel {}", ensure_hash_prefix(target))))
    }

    pub(super) fn read_channel(
        &self,
        opts: &MosaicoMountOptions,
        target: &str,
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

    pub(super) fn poll_target(
        &self,
        opts: &MosaicoMountOptions,
        destination: MosaicoResourcePath<'_>,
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
        } else if let Some(handle) = destination.session() {
            let session_opts = opts.including_stopped_sessions();
            let profiles = self.load_profiles(&session_opts)?;
            let found =
                self.find_session_conversation(handle, &session_opts, &profiles, &channels)?;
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
}

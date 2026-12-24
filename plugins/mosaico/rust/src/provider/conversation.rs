//! Channel destinations and the shared read and poll path for mounted and direct views.

use std::time::Duration;

use spiti_plugin_api::{
    ArtifactPayload, DeltaKind, NodeCapabilities, PathProvider, PluginError, ProviderContext,
    ProviderDelta,
};

use super::{
    MosaicoChannelPayloadDto, MosaicoMountOptions, MosaicoPathProvider, MosaicoSessionSummaryDto,
    ResolvedChannel,
};
use crate::client::{CHAT_BACKFILL_LIMIT, ensure_hash_prefix};

#[derive(Clone, Copy)]
pub(super) enum MosaicoReadTarget<'a> {
    Channel(&'a str),
    Mounted {
        context: &'a ProviderContext,
        path: &'a str,
    },
}

impl<'a> MosaicoReadTarget<'a> {
    pub(super) fn mounted(context: &'a ProviderContext, path: &'a str) -> Self {
        match path.strip_prefix("channels/") {
            Some(channel) => Self::Channel(channel),
            None => Self::Mounted { context, path },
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
            Self::Mounted { .. } => None,
        }
    }

    pub(super) fn session(self) -> Option<&'a str> {
        match self {
            Self::Mounted { path, .. } => path.strip_prefix("sessions/"),
            Self::Channel(_) => None,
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
            MosaicoReadTarget::direct_channel(channel)?,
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
            MosaicoReadTarget::direct_channel(channel)?,
            since_cursor,
            timeout,
        )
    }

    pub(super) fn read_target(
        &self,
        opts: &MosaicoMountOptions,
        target: MosaicoReadTarget<'_>,
    ) -> Result<ArtifactPayload, PluginError> {
        match target {
            MosaicoReadTarget::Channel(slug) => self.read_channel(opts, slug),
            MosaicoReadTarget::Mounted { context, path } => self.read(context, path),
        }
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
}

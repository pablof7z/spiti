//! Device-local and per-mount configuration for the TTS29 plugin.
//!
//! Credentials (`nsec`) stay strictly device-local (injected in-memory from
//! Keychain via Settings > TTS29) and are never synced in `.settings.json`
//! or returned over UniFFI.

use fava_signer_local::LocalSigner;
use serde::{Deserialize, Serialize};
use spiti_plugin_api::PluginError;

/// Device-local runtime configuration pushed from Settings > TTS29.
#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Tts29LocalConfig {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relay: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub nsec: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub blossom_urls: Vec<String>,
}

impl Tts29LocalConfig {
    pub fn normalized(mut self) -> Self {
        self.relay = normalize_opt(self.relay);
        self.group_id = normalize_opt(self.group_id);
        self.nsec = normalize_opt(self.nsec);
        self.blossom_urls = self
            .blossom_urls
            .into_iter()
            .map(|u| u.trim().trim_end_matches('/').to_string())
            .filter(|u| !u.is_empty())
            .collect();
        self
    }
}

/// Synced per-mount options stored in `ProviderContext.options_json`.
#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Tts29MountOptions {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relay: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group_id: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub blossom_urls: Vec<String>,
    #[serde(default)]
    pub include_archived: bool,
}

impl Tts29MountOptions {
    pub fn parse(options_json: &str) -> Result<Self, PluginError> {
        let trimmed = options_json.trim();
        if trimmed.is_empty() {
            return Ok(Self::default());
        }
        let parsed: Self = serde_json::from_str(trimmed).map_err(|e| {
            PluginError::InvalidConfig(format!("invalid TTS29 mount options JSON: {e}"))
        })?;
        Ok(Self {
            relay: normalize_opt(parsed.relay),
            group_id: normalize_opt(parsed.group_id),
            blossom_urls: parsed
                .blossom_urls
                .into_iter()
                .map(|u| u.trim().trim_end_matches('/').to_string())
                .filter(|u| !u.is_empty())
                .collect(),
            include_archived: parsed.include_archived,
        })
    }
}

/// Resolved, group-isolated connection target for a TTS29 mount.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct ResolvedTts29Target {
    pub relay: String,
    pub group_id: String,
    pub blossom_urls: Vec<String>,
    pub include_archived: bool,
}

impl ResolvedTts29Target {
    pub fn resolve(
        local: &Tts29LocalConfig,
        mount: &Tts29MountOptions,
    ) -> Result<Self, PluginError> {
        let relay = mount
            .relay
            .clone()
            .or_else(|| local.relay.clone())
            .ok_or_else(|| {
                PluginError::InvalidConfig(
                    "TTS29 relay URL is not configured (set it in Settings > TTS29 or the mount options)".into(),
                )
            })?;
        fava_primitives::RelayUrl::parse(&relay).map_err(|e| {
            PluginError::InvalidConfig(format!("invalid TTS29 relay URL `{relay}`: {e}"))
        })?;

        let group_id = mount
            .group_id
            .clone()
            .or_else(|| local.group_id.clone())
            .ok_or_else(|| {
                PluginError::InvalidConfig(
                    "TTS29 NIP-29 group ID is not configured (set it in Settings > TTS29 or the mount options)".into(),
                )
            })?;

        let blossom_urls = if !mount.blossom_urls.is_empty() {
            mount.blossom_urls.clone()
        } else {
            local.blossom_urls.clone()
        };

        Ok(Self {
            relay,
            group_id,
            blossom_urls,
            include_archived: mount.include_archived,
        })
    }
}

pub fn parse_local_signer(raw: &str) -> Result<LocalSigner, PluginError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(PluginError::InvalidConfig(
            "TTS29 signing key is empty".into(),
        ));
    }
    let bytes = tts29_protocol::parse_secret_key_bytes(trimmed)
        .map_err(|e| PluginError::InvalidConfig(format!("invalid TTS29 signing key: {e}")))?;
    LocalSigner::try_from(bytes)
        .map_err(|e| PluginError::InvalidConfig(format!("invalid TTS29 signing key: {e}")))
}

fn normalize_opt(value: Option<String>) -> Option<String> {
    value
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
}

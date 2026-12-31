//! Device-local Mosaico configuration & operator signing key resolver.
//!
//! Credentials (`nsec`) are resolved strictly locally inside `plugins/mosaico/rust`
//! (injected in-memory from Settings > Mosaico Keychain on iOS/Mac, or read from
//! local environment/config files on Mac/daemon). Never synced in `.settings.json`,
//! never returned over UniFFI, and never logged.
//!
//! IMPORTANT: Never falls back to `mosaicoPrivateKey` in `~/.mosaico/config.json`,
//! because Mosaico filters out messages authored by `backend_pubkey`.

use std::ffi::CStr;
use std::path::{Path, PathBuf};

use fava_signer_local::LocalSigner;
use serde::{Deserialize, Serialize};
use spiti_extension_core::ExtensionError;

/// Device-local runtime configuration pushed from Settings > Mosaico (or tests).
#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MosaicoLocalConfig {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relay: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub nsec: Option<String>,
}

impl MosaicoLocalConfig {
    pub fn normalized(mut self) -> Self {
        self.relay = self
            .relay
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        self.nsec = self
            .nsec
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        self
    }
}

/// Resolves the real user home directory, bypassing macOS App Sandbox container
/// `HOME` redirection via `getpwuid(getuid())->pw_dir` when available.
pub fn real_user_home() -> Option<PathBuf> {
    #[cfg(unix)]
    {
        // SAFETY: `getuid` and `getpwuid` are standard POSIX calls; we copy the
        // `pw_dir` string immediately before returning.
        unsafe {
            let pw = libc::getpwuid(libc::getuid());
            if !pw.is_null() && !(*pw).pw_dir.is_null() {
                if let Ok(dir) = CStr::from_ptr((*pw).pw_dir).to_str() {
                    if !dir.is_empty() {
                        return Some(PathBuf::from(dir));
                    }
                }
            }
        }
    }
    std::env::var_os("HOME").map(PathBuf::from)
}

/// Resolves the local Mosaico home directory matching Mosaico's own resolution rules.
pub fn resolve_mosaico_home() -> Option<PathBuf> {
    if let Ok(instance) = std::env::var("MOSAICO") {
        let trimmed = instance.trim();
        if !trimmed.is_empty() {
            let home = real_user_home()?;
            return Some(if trimmed == "default" {
                home.join(".mosaico")
            } else {
                home.join(".mosaico-instances").join(trimmed)
            });
        }
    }
    if let Ok(custom) = std::env::var("MOSAICO_HOME") {
        let trimmed = custom.trim();
        if !trimmed.is_empty() {
            return Some(PathBuf::from(trimmed));
        }
    }
    Some(real_user_home()?.join(".mosaico"))
}

/// Resolves the Mosaico NIP-29 relay URL.
///
/// Order: explicit override (mount option) -> device-local Settings > Mosaico ->
/// `MOSAICO_RELAY` env -> `~/.mosaico/config.json` `relay` (Mac/daemon convenience).
pub fn resolve_relay_url(
    mount_relay: Option<&str>,
    local_cfg: &MosaicoLocalConfig,
) -> Result<String, ExtensionError> {
    if let Some(url) = mount_relay.map(str::trim).filter(|s| !s.is_empty()) {
        return Ok(url.to_string());
    }
    if let Some(url) = local_cfg
        .relay
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        return Ok(url.to_string());
    }
    if let Ok(env_relay) = std::env::var("MOSAICO_RELAY") {
        let trimmed = env_relay.trim();
        if !trimmed.is_empty() {
            return Ok(trimmed.to_string());
        }
    }
    if let Some(mosaico_home) = resolve_mosaico_home() {
        let config_path = std::env::var_os("MOSAICO_CONFIG")
            .map(PathBuf::from)
            .unwrap_or_else(|| mosaico_home.join("config.json"));
        if let Some(url) = read_relay_from_config(&config_path) {
            return Ok(url);
        }
    }
    Err(ExtensionError::InvalidConfig(
        "Mosaico relay URL not configured. Set it in Settings → Mosaico.".to_string(),
    ))
}

/// Resolves an operator signing key (`nsec` or 64-char hex secret) without ever
/// touching `mosaicoPrivateKey`.
pub fn resolve_operator_nsec(local_cfg: &MosaicoLocalConfig) -> Result<String, ExtensionError> {
    if let Some(key) = local_cfg
        .nsec
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        return Ok(key.to_string());
    }
    if let Ok(env_key) = std::env::var("MOSAICO_NSEC") {
        let trimmed = env_key.trim();
        if !trimmed.is_empty() {
            return Ok(trimmed.to_string());
        }
    }

    if let Some(home) = real_user_home() {
        let dispatch_key = home.join(".spiti/daemon/mosaico-dispatch.nsec");
        if let Some(key) = read_trimmed_key_file(&dispatch_key) {
            return Ok(key);
        }
    }

    if let Some(mosaico_home) = resolve_mosaico_home() {
        let config_path = std::env::var_os("MOSAICO_CONFIG")
            .map(PathBuf::from)
            .unwrap_or_else(|| mosaico_home.join("config.json"));
        if let Some(key) = read_user_nsec_from_config(&config_path) {
            return Ok(key);
        }
    }

    Err(ExtensionError::CapabilityDenied(
        "No operator Mosaico signing key configured. Add your nsec in Settings → Mosaico."
            .to_string(),
    ))
}

/// Parses either a Bech32 `nsec1...` or 64-char hex secret key into a Fava2 `LocalSigner`.
pub fn parse_local_signer(raw: &str) -> Result<LocalSigner, ExtensionError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(ExtensionError::InvalidConfig(
            "Mosaico signing key is empty".to_string(),
        ));
    }
    if trimmed.starts_with("nsec1") || trimmed.starts_with("NSEC1") {
        let entity = fava_nip19::decode(trimmed)
            .map_err(|e| ExtensionError::InvalidConfig(format!("Invalid nsec: {e}")))?;
        return LocalSigner::try_from(entity)
            .map_err(|e| ExtensionError::InvalidConfig(format!("Invalid nsec key: {e}")));
    }
    let bytes = decode_hex_32(trimmed).ok_or_else(|| {
        ExtensionError::InvalidConfig(
            "Invalid Mosaico signing key (expected nsec1... or 64-char hex)".to_string(),
        )
    })?;
    LocalSigner::try_from(bytes)
        .map_err(|e| ExtensionError::InvalidConfig(format!("Invalid secret key: {e}")))
}

fn decode_hex_32(hex: &str) -> Option<[u8; 32]> {
    if hex.len() != 64 {
        return None;
    }
    let mut out = [0u8; 32];
    for (i, slot) in out.iter_mut().enumerate() {
        let pair = &hex[i * 2..i * 2 + 2];
        *slot = u8::from_str_radix(pair, 16).ok()?;
    }
    Some(out)
}

fn read_trimmed_key_file(path: &Path) -> Option<String> {
    let raw = std::fs::read_to_string(path).ok()?;
    let trimmed = raw.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_string())
}

#[derive(serde::Deserialize)]
struct MosaicoDiskConfig {
    // Explicitly ONLY `userNsec` — NEVER `mosaicoPrivateKey`.
    #[serde(rename = "userNsec")]
    user_nsec: Option<String>,
    relay: Option<String>,
}

fn read_disk_config(config_path: &Path) -> Option<MosaicoDiskConfig> {
    let raw = std::fs::read_to_string(config_path).ok()?;
    serde_json::from_str(&raw).ok()
}

fn read_user_nsec_from_config(config_path: &Path) -> Option<String> {
    let cfg = read_disk_config(config_path)?;
    let key = cfg.user_nsec?;
    let trimmed = key.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_string())
}

fn read_relay_from_config(config_path: &Path) -> Option<String> {
    let cfg = read_disk_config(config_path)?;
    let relay = cfg.relay?;
    let trimmed = relay.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use fava_nip19::Nip19;
    use fava_signer::Signer;
    use tempfile::TempDir;

    #[test]
    fn config_reader_ignores_mosaico_private_key() {
        let dir = TempDir::new().unwrap();
        let cfg = dir.path().join("config.json");
        std::fs::write(&cfg, r#"{"mosaicoPrivateKey": "nsec1backendonly"}"#).unwrap();
        assert_eq!(read_user_nsec_from_config(&cfg), None);

        std::fs::write(
            &cfg,
            r#"{"mosaicoPrivateKey": "nsec1backendonly", "userNsec": "nsec1operator", "relay": "wss://nip29.example.com"}"#,
        )
        .unwrap();
        assert_eq!(
            read_user_nsec_from_config(&cfg).as_deref(),
            Some("nsec1operator")
        );
        assert_eq!(
            read_relay_from_config(&cfg).as_deref(),
            Some("wss://nip29.example.com")
        );
    }

    #[test]
    fn parse_local_signer_accepts_nsec_and_hex() {
        let signer = LocalSigner::generate();
        let bytes = signer.private_key_bytes();
        let nsec = fava_nip19::encode(&Nip19::Nsec(bytes)).unwrap();
        let hex: String = bytes.iter().map(|b| format!("{b:02x}")).collect();

        assert_eq!(
            parse_local_signer(&nsec).unwrap().public_key(),
            signer.public_key()
        );
        assert_eq!(
            parse_local_signer(&hex).unwrap().public_key(),
            signer.public_key()
        );
        assert!(parse_local_signer("not-a-key").is_err());
    }
}

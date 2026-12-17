//! Local-only operator signing key resolver for Mosaico write-back actions.
//!
//! Keys are resolved strictly inside `plugins/mosaico/rust`, never synced in
//! `.settings.json`, never returned over UniFFI, and never logged.
//!
//! IMPORTANT: Never falls back to `mosaicoPrivateKey` in `~/.mosaico/config.json`,
//! because Mosaico filters out messages authored by `backend_pubkey` from
//! `channel_search` and `channel_read`.

use std::ffi::CStr;
use std::path::{Path, PathBuf};

use spiti_plugin_api::PluginError;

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
pub fn resolve_mosaico_home() -> Result<PathBuf, PluginError> {
    if let Ok(instance) = std::env::var("MOSAICO") {
        let trimmed = instance.trim();
        if !trimmed.is_empty() {
            let home = real_user_home().ok_or_else(|| {
                PluginError::ProviderFailure("Cannot determine user home directory".to_string())
            })?;
            return if trimmed == "default" {
                Ok(home.join(".mosaico"))
            } else {
                Ok(home.join(".mosaico-instances").join(trimmed))
            };
        }
    }
    if let Ok(custom) = std::env::var("MOSAICO_HOME") {
        let trimmed = custom.trim();
        if !trimmed.is_empty() {
            return Ok(PathBuf::from(trimmed));
        }
    }
    let home = real_user_home().ok_or_else(|| {
        PluginError::ProviderFailure("Cannot determine user home directory".to_string())
    })?;
    Ok(home.join(".mosaico"))
}

/// Resolves an operator signing key (`nsec` or hex secret) without ever touching
/// `mosaicoPrivateKey`.
pub fn resolve_operator_nsec() -> Result<String, PluginError> {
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

    if let Ok(mosaico_home) = resolve_mosaico_home() {
        let config_path = std::env::var_os("MOSAICO_CONFIG")
            .map(PathBuf::from)
            .unwrap_or_else(|| mosaico_home.join("config.json"));
        if let Some(key) = read_user_nsec_from_config(&config_path) {
            return Ok(key);
        }
    }

    Err(PluginError::CapabilityDenied(
        "No operator Mosaico signing key configured (set MOSAICO_NSEC or ~/.spiti/daemon/mosaico-dispatch.nsec)".to_string(),
    ))
}

fn read_trimmed_key_file(path: &Path) -> Option<String> {
    let raw = std::fs::read_to_string(path).ok()?;
    let trimmed = raw.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_string())
}

fn read_user_nsec_from_config(config_path: &Path) -> Option<String> {
    let raw = std::fs::read_to_string(config_path).ok()?;
    let parsed: serde_json::Value = serde_json::from_str(&raw).ok()?;
    // Explicitly ONLY `userNsec` — NEVER `mosaicoPrivateKey`.
    let key = parsed.get("userNsec")?.as_str()?.trim();
    (!key.is_empty()).then(|| key.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::TempDir;

    #[test]
    fn config_reader_ignores_mosaico_private_key() {
        let dir = TempDir::new().unwrap();
        let cfg = dir.path().join("config.json");
        std::fs::write(&cfg, r#"{"mosaicoPrivateKey": "nsec1backendonly"}"#).unwrap();
        assert_eq!(read_user_nsec_from_config(&cfg), None);

        std::fs::write(
            &cfg,
            r#"{"mosaicoPrivateKey": "nsec1backendonly", "userNsec": "nsec1operator"}"#,
        )
        .unwrap();
        assert_eq!(
            read_user_nsec_from_config(&cfg).as_deref(),
            Some("nsec1operator")
        );
    }
}

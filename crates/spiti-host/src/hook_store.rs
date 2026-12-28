use std::{
    collections::HashMap,
    fs,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};

use anyhow::{Context, Result, bail};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use sha2::{Digest, Sha256};
use tokio::sync::watch;

use crate::{
    config::{DaemonConfig, HookConfig, validate_hooks},
    hooks::journal::{HookErrorEntry, HookErrorStore, HookLogEntry, read_hook_log},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HookConfigSource {
    ConfigJson,
    HooksJson,
}

#[derive(Clone, Debug)]
pub struct ActiveHookSnapshot {
    pub revision: String,
    pub hooks_enabled: bool,
    pub hooks: Vec<HookConfig>,
    pub sources: HashMap<String, HookConfigSource>,
}

impl ActiveHookSnapshot {
    pub fn empty() -> Self {
        Self {
            revision: empty_revision(),
            hooks_enabled: true,
            hooks: Vec::new(),
            sources: HashMap::new(),
        }
    }

    /// Effective enablement: a rule can only run when both global hooks are enabled
    /// AND the rule itself is enabled. A per-rule Resume under global Pause stays paused.
    pub fn is_hook_effectively_enabled(&self, hook_id: &str) -> bool {
        self.hooks_enabled && self.hooks.iter().any(|h| h.id == hook_id && h.enabled)
    }

    pub fn hook_by_id(&self, hook_id: &str) -> Option<&HookConfig> {
        self.hooks.iter().find(|h| h.id == hook_id)
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ManagedHookView {
    pub config: HookConfig,
    pub source: HookConfigSource,
    pub effective_enabled: bool,
    pub last_run: Option<HookLogEntry>,
    pub last_error: Option<HookErrorEntry>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct HooksStatusReport {
    pub config_path: String,
    pub companion_hooks_path: String,
    pub hooks_log_path: String,
    pub active_revision: String,
    pub saved_revision: String,
    pub disk_revision: String,
    pub disk_changed: bool,
    pub hooks_enabled: bool,
    pub hooks: Vec<ManagedHookView>,
    pub recent_logs: Vec<HookLogEntry>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct HookApplyOutcome {
    pub saved: bool,
    pub activated: bool,
    pub conflict: bool,
    pub error: Option<String>,
    pub status: HooksStatusReport,
}

type ActivationHook = Arc<dyn Fn(&ActiveHookSnapshot) -> Result<()> + Send + Sync>;

/// Owns live hook configuration, source-preserving persistence, CAS conflict detection,
/// and the live `watch::Sender<Arc<ActiveHookSnapshot>>` observed by all hook watchers.
pub struct HookConfigStore {
    config_path: PathBuf,
    companion_hooks_path: PathBuf,
    hooks_log_path: PathBuf,
    error_store: Arc<HookErrorStore>,
    write_lock: tokio::sync::Mutex<()>,
    saved_revision: Mutex<String>,
    active_tx: watch::Sender<Arc<ActiveHookSnapshot>>,
    activation_hook: Mutex<Option<ActivationHook>>,
}

impl HookConfigStore {
    /// Creates a store backed by `config_path` and its sibling `hooks.json`,
    /// initialized from the already-loaded `hooks_enabled` and `hooks` state.
    pub fn new(
        config_path: PathBuf,
        hooks_log_path: PathBuf,
        error_store: Arc<HookErrorStore>,
        hooks_enabled: bool,
        hooks: Vec<HookConfig>,
    ) -> Self {
        let companion_hooks_path = companion_hooks_path_for(&config_path);
        let (disk_rev, sources) =
            load_disk_revision_and_sources(&config_path, &companion_hooks_path).unwrap_or_else(
                |_| {
                    let mut map = HashMap::new();
                    for h in &hooks {
                        map.insert(h.id.clone(), HookConfigSource::HooksJson);
                    }
                    (empty_revision(), map)
                },
            );
        let snapshot = Arc::new(ActiveHookSnapshot {
            revision: disk_rev.clone(),
            hooks_enabled,
            hooks,
            sources,
        });
        let (active_tx, _) = watch::channel(snapshot);
        Self {
            config_path,
            companion_hooks_path,
            hooks_log_path,
            error_store,
            write_lock: tokio::sync::Mutex::new(()),
            saved_revision: Mutex::new(disk_rev),
            active_tx,
            activation_hook: Mutex::new(None),
        }
    }

    pub fn subscribe(&self) -> watch::Receiver<Arc<ActiveHookSnapshot>> {
        self.active_tx.subscribe()
    }

    pub fn active_snapshot(&self) -> Arc<ActiveHookSnapshot> {
        self.active_tx.borrow().clone()
    }

    pub fn config_path(&self) -> &Path {
        &self.config_path
    }

    pub fn companion_hooks_path(&self) -> &Path {
        &self.companion_hooks_path
    }

    pub fn hooks_log_path(&self) -> &Path {
        &self.hooks_log_path
    }

    pub fn error_store(&self) -> &Arc<HookErrorStore> {
        &self.error_store
    }

    #[cfg(test)]
    pub fn set_activation_hook_for_tests(&self, hook: Option<ActivationHook>) {
        if let Ok(mut guard) = self.activation_hook.lock() {
            *guard = hook;
        }
    }

    /// Returns the host's current hook status, active/saved/disk revisions, and diagnostics.
    pub fn status(&self) -> HooksStatusReport {
        let active = self.active_snapshot();
        let saved_revision = self
            .saved_revision
            .lock()
            .map(|g| g.clone())
            .unwrap_or_else(|_| active.revision.clone());
        let disk_revision = compute_disk_revision(&self.config_path, &self.companion_hooks_path)
            .unwrap_or_else(|_| saved_revision.clone());
        let disk_changed = disk_revision != active.revision;

        let recent_logs = read_hook_log(&self.hooks_log_path, 50).unwrap_or_default();
        let mut last_run_by_hook: HashMap<String, HookLogEntry> = HashMap::new();
        for entry in &recent_logs {
            last_run_by_hook.insert(entry.hook_id.clone(), entry.clone());
        }
        let active_errors = self.error_store.read_all().unwrap_or_default();

        let hooks = active
            .hooks
            .iter()
            .map(|cfg| {
                let source = active
                    .sources
                    .get(&cfg.id)
                    .copied()
                    .unwrap_or(HookConfigSource::HooksJson);
                ManagedHookView {
                    effective_enabled: active.hooks_enabled && cfg.enabled,
                    last_run: last_run_by_hook.get(&cfg.id).cloned(),
                    last_error: active_errors.get(&cfg.id).cloned(),
                    source,
                    config: cfg.clone(),
                }
            })
            .collect();

        HooksStatusReport {
            config_path: self.config_path.to_string_lossy().into_owned(),
            companion_hooks_path: self.companion_hooks_path.to_string_lossy().into_owned(),
            hooks_log_path: self.hooks_log_path.to_string_lossy().into_owned(),
            active_revision: active.revision.clone(),
            saved_revision,
            disk_revision,
            disk_changed,
            hooks_enabled: active.hooks_enabled,
            hooks,
            recent_logs,
        }
    }

    /// Reloads `config.json` and `hooks.json` from disk, validates them, and activates
    /// the resulting snapshot if activation succeeds.
    pub async fn reload_from_disk(&self) -> Result<HookApplyOutcome> {
        let _guard = self.write_lock.lock().await;
        let loaded = load_disk_state(&self.config_path, &self.companion_hooks_path)?;
        if let Ok(mut saved) = self.saved_revision.lock() {
            *saved = loaded.revision.clone();
        }
        match self.activate_snapshot(loaded) {
            Ok(()) => Ok(HookApplyOutcome {
                saved: true,
                activated: true,
                conflict: false,
                error: None,
                status: self.status(),
            }),
            Err(err) => Ok(HookApplyOutcome {
                saved: true,
                activated: false,
                conflict: false,
                error: Some(format!("activation failed: {err:#}")),
                status: self.status(),
            }),
        }
    }

    /// Saves an edited (or newly created) hook rule at its existing config source,
    /// enforcing CAS against `expected_revision`, preserving unrelated fields,
    /// validating before writing, and activating live without restarting the host.
    pub async fn save_hook(
        &self,
        expected_revision: &str,
        original_id: Option<&str>,
        updated: HookConfig,
    ) -> Result<HookApplyOutcome> {
        let _guard = self.write_lock.lock().await;
        let disk = load_disk_state(&self.config_path, &self.companion_hooks_path)?;
        if disk.revision != expected_revision {
            return Ok(HookApplyOutcome {
                saved: false,
                activated: false,
                conflict: true,
                error: Some(format!(
                    "hooks configuration changed externally (expected revision {}, current disk revision {})",
                    short_rev(expected_revision),
                    short_rev(&disk.revision)
                )),
                status: self.status(),
            });
        }

        let target_lookup_id = original_id.unwrap_or(&updated.id);
        let target_source = disk
            .sources
            .get(target_lookup_id)
            .copied()
            .unwrap_or(HookConfigSource::HooksJson);

        // Compute candidate merged hook list to validate BEFORE writing any file.
        let mut merged_hooks = disk.hooks.clone();
        if let Some(pos) = merged_hooks.iter().position(|h| h.id == target_lookup_id) {
            merged_hooks[pos] = updated.clone();
        } else {
            merged_hooks.push(updated.clone());
        }
        if let Err(err) = validate_hooks(&merged_hooks) {
            return Ok(HookApplyOutcome {
                saved: false,
                activated: false,
                conflict: false,
                error: Some(format!("invalid hook configuration: {err:#}")),
                status: self.status(),
            });
        }

        // Persist ONLY into the owning source file, preserving unrelated fields.
        match target_source {
            HookConfigSource::ConfigJson => {
                persist_hook_in_config_json(&self.config_path, target_lookup_id, &updated)?;
            }
            HookConfigSource::HooksJson => {
                persist_hook_in_hooks_json(&self.companion_hooks_path, target_lookup_id, &updated)?;
            }
        }

        let reloaded = load_disk_state(&self.config_path, &self.companion_hooks_path)?;
        if let Ok(mut saved) = self.saved_revision.lock() {
            *saved = reloaded.revision.clone();
        }

        match self.activate_snapshot(reloaded) {
            Ok(()) => Ok(HookApplyOutcome {
                saved: true,
                activated: true,
                conflict: false,
                error: None,
                status: self.status(),
            }),
            Err(err) => Ok(HookApplyOutcome {
                saved: true,
                activated: false,
                conflict: false,
                error: Some(format!(
                    "saved to disk but activation failed (last active rules remain in effect): {err:#}"
                )),
                status: self.status(),
            }),
        }
    }

    /// Toggles either global `hooks_enabled` (`hook_id == None`) or a single hook's
    /// `enabled` flag (`hook_id == Some(id)`) at its existing source with CAS.
    pub async fn set_enabled(
        &self,
        expected_revision: &str,
        hook_id: Option<&str>,
        enabled: bool,
    ) -> Result<HookApplyOutcome> {
        if let Some(id) = hook_id {
            let disk = {
                let _guard = self.write_lock.lock().await;
                load_disk_state(&self.config_path, &self.companion_hooks_path)?
            };
            if disk.revision != expected_revision {
                return Ok(HookApplyOutcome {
                    saved: false,
                    activated: false,
                    conflict: true,
                    error: Some(format!(
                        "hooks configuration changed externally (expected revision {}, current disk revision {})",
                        short_rev(expected_revision),
                        short_rev(&disk.revision)
                    )),
                    status: self.status(),
                });
            }
            let Some(mut hook) = disk.hooks.into_iter().find(|h| h.id == id) else {
                return Ok(HookApplyOutcome {
                    saved: false,
                    activated: false,
                    conflict: false,
                    error: Some(format!("hook '{id}' not found")),
                    status: self.status(),
                });
            };
            hook.enabled = enabled;
            return self.save_hook(expected_revision, Some(id), hook).await;
        }

        let _guard = self.write_lock.lock().await;
        let disk = load_disk_state(&self.config_path, &self.companion_hooks_path)?;
        if disk.revision != expected_revision {
            return Ok(HookApplyOutcome {
                saved: false,
                activated: false,
                conflict: true,
                error: Some(format!(
                    "hooks configuration changed externally (expected revision {}, current disk revision {})",
                    short_rev(expected_revision),
                    short_rev(&disk.revision)
                )),
                status: self.status(),
            });
        }

        persist_global_enabled_in_config_json(&self.config_path, enabled)?;
        let reloaded = load_disk_state(&self.config_path, &self.companion_hooks_path)?;
        if let Ok(mut saved) = self.saved_revision.lock() {
            *saved = reloaded.revision.clone();
        }
        match self.activate_snapshot(reloaded) {
            Ok(()) => Ok(HookApplyOutcome {
                saved: true,
                activated: true,
                conflict: false,
                error: None,
                status: self.status(),
            }),
            Err(err) => Ok(HookApplyOutcome {
                saved: true,
                activated: false,
                conflict: false,
                error: Some(format!(
                    "saved to disk but activation failed (last active rules remain in effect): {err:#}"
                )),
                status: self.status(),
            }),
        }
    }

    fn activate_snapshot(&self, snapshot: ActiveHookSnapshot) -> Result<()> {
        if let Ok(guard) = self.activation_hook.lock()
            && let Some(ref hook) = *guard
        {
            hook(&snapshot)?;
        }
        self.active_tx.send_replace(Arc::new(snapshot));
        Ok(())
    }
}

pub fn companion_hooks_path_for(config_path: &Path) -> PathBuf {
    let dir = config_path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    dir.join("hooks.json")
}

fn empty_revision() -> String {
    compute_revision_from_bytes(None, None)
}

fn short_rev(rev: &str) -> &str {
    &rev[..rev.len().min(12)]
}

fn compute_revision_from_bytes(config_bytes: Option<&[u8]>, hooks_bytes: Option<&[u8]>) -> String {
    let mut hasher = Sha256::new();
    match config_bytes {
        Some(bytes) => {
            hasher.update(b"config:present:");
            hasher.update((bytes.len() as u64).to_le_bytes());
            hasher.update(bytes);
        }
        None => hasher.update(b"config:absent"),
    }
    match hooks_bytes {
        Some(bytes) => {
            hasher.update(b"hooks:present:");
            hasher.update((bytes.len() as u64).to_le_bytes());
            hasher.update(bytes);
        }
        None => hasher.update(b"hooks:absent"),
    }
    hasher
        .finalize()
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

pub fn compute_disk_revision(config_path: &Path, companion_hooks_path: &Path) -> Result<String> {
    let config_bytes = read_optional_bytes(config_path)?;
    let hooks_bytes = read_optional_bytes(companion_hooks_path)?;
    Ok(compute_revision_from_bytes(
        config_bytes.as_deref(),
        hooks_bytes.as_deref(),
    ))
}

fn read_optional_bytes(path: &Path) -> Result<Option<Vec<u8>>> {
    match fs::read(path) {
        Ok(bytes) => Ok(Some(bytes)),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(err) => Err(err).with_context(|| format!("read {}", path.display())),
    }
}

fn load_disk_revision_and_sources(
    config_path: &Path,
    companion_hooks_path: &Path,
) -> Result<(String, HashMap<String, HookConfigSource>)> {
    let state = load_disk_state(config_path, companion_hooks_path)?;
    Ok((state.revision, state.sources))
}

fn load_disk_state(config_path: &Path, companion_hooks_path: &Path) -> Result<ActiveHookSnapshot> {
    let config_bytes = read_optional_bytes(config_path)?;
    let hooks_bytes = read_optional_bytes(companion_hooks_path)?;
    let revision = compute_revision_from_bytes(config_bytes.as_deref(), hooks_bytes.as_deref());

    let raw_cfg: DaemonConfig = match config_bytes.as_deref() {
        Some(bytes) => serde_json::from_slice(bytes)
            .with_context(|| format!("parse daemon config {}", config_path.display()))?,
        None => DaemonConfig::default(),
    };

    let mut hooks = Vec::new();
    let mut sources = HashMap::new();
    for h in raw_cfg.hooks {
        sources.insert(h.id.clone(), HookConfigSource::ConfigJson);
        hooks.push(h);
    }

    if let Some(bytes) = hooks_bytes.as_deref() {
        let extra: Vec<HookConfig> = serde_json::from_slice(bytes)
            .with_context(|| format!("parse hooks config {}", companion_hooks_path.display()))?;
        for h in extra {
            sources.insert(h.id.clone(), HookConfigSource::HooksJson);
            hooks.push(h);
        }
    }

    validate_hooks(&hooks)?;
    Ok(ActiveHookSnapshot {
        revision,
        hooks_enabled: raw_cfg.hooks_enabled,
        hooks,
        sources,
    })
}

fn merge_hook_json_preserving_unknown(
    existing: Option<&Value>,
    updated: &HookConfig,
) -> Result<Value> {
    let updated_val = serde_json::to_value(updated)?;
    let Value::Object(updated_map) = updated_val else {
        bail!("serialized HookConfig is not a JSON object");
    };
    let mut merged = match existing {
        Some(Value::Object(existing_map)) => existing_map.clone(),
        _ => Map::new(),
    };
    // Remove known optional and mutually-exclusive action fields when cleared on `updated`,
    // while preserving unknown third-party keys.
    for optional_key in crate::config::HOOK_MUTABLE_JSON_KEYS {
        if !updated_map.contains_key(*optional_key) {
            merged.remove(*optional_key);
        }
    }
    for (k, v) in updated_map {
        merged.insert(k, v);
    }
    Ok(Value::Object(merged))
}

fn persist_hook_in_config_json(
    config_path: &Path,
    target_id: &str,
    updated: &HookConfig,
) -> Result<()> {
    let mut root: Map<String, Value> = match read_optional_bytes(config_path)? {
        Some(bytes) => {
            let val: Value = serde_json::from_slice(&bytes)
                .with_context(|| format!("parse {}", config_path.display()))?;
            match val {
                Value::Object(map) => map,
                _ => bail!("{} must be a JSON object", config_path.display()),
            }
        }
        None => Map::new(),
    };

    let hooks_arr = match root.get_mut("hooks") {
        Some(Value::Array(arr)) => arr,
        Some(_) => bail!("'hooks' in {} must be a JSON array", config_path.display()),
        None => {
            root.insert("hooks".to_owned(), Value::Array(Vec::new()));
            match root.get_mut("hooks") {
                Some(Value::Array(arr)) => arr,
                _ => unreachable!(),
            }
        }
    };

    if let Some(slot) = hooks_arr
        .iter_mut()
        .find(|item| item.get("id").and_then(Value::as_str) == Some(target_id))
    {
        *slot = merge_hook_json_preserving_unknown(Some(slot), updated)?;
    } else {
        hooks_arr.push(merge_hook_json_preserving_unknown(None, updated)?);
    }

    write_json_atomic(config_path, &Value::Object(root))
}

fn persist_global_enabled_in_config_json(config_path: &Path, enabled: bool) -> Result<()> {
    let mut root: Map<String, Value> = match read_optional_bytes(config_path)? {
        Some(bytes) => {
            let val: Value = serde_json::from_slice(&bytes)
                .with_context(|| format!("parse {}", config_path.display()))?;
            match val {
                Value::Object(map) => map,
                _ => bail!("{} must be a JSON object", config_path.display()),
            }
        }
        None => Map::new(),
    };
    root.insert("hooks_enabled".to_owned(), Value::Bool(enabled));
    write_json_atomic(config_path, &Value::Object(root))
}

fn persist_hook_in_hooks_json(
    hooks_path: &Path,
    target_id: &str,
    updated: &HookConfig,
) -> Result<()> {
    let mut hooks_arr: Vec<Value> = match read_optional_bytes(hooks_path)? {
        Some(bytes) => {
            let val: Value = serde_json::from_slice(&bytes)
                .with_context(|| format!("parse {}", hooks_path.display()))?;
            match val {
                Value::Array(arr) => arr,
                _ => bail!("{} must be a JSON array", hooks_path.display()),
            }
        }
        None => Vec::new(),
    };

    if let Some(slot) = hooks_arr
        .iter_mut()
        .find(|item| item.get("id").and_then(Value::as_str) == Some(target_id))
    {
        *slot = merge_hook_json_preserving_unknown(Some(slot), updated)?;
    } else {
        hooks_arr.push(merge_hook_json_preserving_unknown(None, updated)?);
    }

    write_json_atomic(hooks_path, &Value::Array(hooks_arr))
}

fn write_json_atomic(path: &Path, value: &Value) -> Result<()> {
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    fs::create_dir_all(parent).with_context(|| format!("create directory {}", parent.display()))?;
    let bytes = serde_json::to_vec_pretty(value)?;
    let tmp_name = format!(
        ".{}.tmp.{}",
        path.file_name().and_then(|n| n.to_str()).unwrap_or("hooks"),
        uuid::Uuid::new_v4()
    );
    let tmp_path = parent.join(tmp_name);
    fs::write(&tmp_path, &bytes)
        .with_context(|| format!("write temp config {}", tmp_path.display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&tmp_path, fs::Permissions::from_mode(0o600));
    }
    fs::rename(&tmp_path, path)
        .with_context(|| format!("replace {} with {}", path.display(), tmp_path.display()))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::{HookAction, HookEvent};
    use anyhow::anyhow;
    use tempfile::TempDir;

    fn sample_hook(id: &str) -> HookConfig {
        HookConfig {
            id: id.to_owned(),
            enabled: true,
            group: Some("personal".to_owned()),
            events: vec![HookEvent::NoteSaved],
            paths: Vec::new(),
            attachment_kinds: Vec::new(),
            frontmatter: Default::default(),
            where_clause: None,
            view_path: None,
            view_as: None,
            time_zone: None,
            as_member: None,
            ignore_local: true,
            ignore_agent_edits: true,
            debounce_secs: 5,
            timeout_secs: 30,
            include_body: false,
            include_diff: false,
            action: HookAction::Command(vec!["/bin/echo".to_owned(), "hello world".to_owned()]),
        }
    }

    #[tokio::test]
    async fn edits_each_rule_at_original_source_and_preserves_unrelated_fields() -> Result<()> {
        let dir = TempDir::new()?;
        let config_path = dir.path().join("config.json");
        let hooks_path = dir.path().join("hooks.json");
        let log_path = dir.path().join("hooks.log.jsonl");

        fs::write(
            &config_path,
            serde_json::to_vec_pretty(&serde_json::json!({
                "state_dir": "~/custom-state",
                "custom_unrelated": 42,
                "hooks_enabled": true,
                "hooks": [{
                    "id": "inline-rule",
                    "enabled": true,
                    "events": ["note.saved"],
                    "command": ["/bin/true"],
                    "x_preserved": "keep-me"
                }]
            }))?,
        )?;
        fs::write(
            &hooks_path,
            serde_json::to_vec_pretty(&serde_json::json!([{
                "id": "companion-rule",
                "enabled": true,
                "events": ["note.updated"],
                "command": ["/bin/echo", "arg with spaces"],
                "x_companion_extra": "still-here"
            }]))?,
        )?;

        let loaded = load_disk_state(&config_path, &hooks_path)?;
        let store = HookConfigStore::new(
            config_path.clone(),
            log_path.clone(),
            Arc::new(HookErrorStore::new(dir.path().join("hook-errors.json"))),
            loaded.hooks_enabled,
            loaded.hooks,
        );

        let initial = store.status();
        assert_eq!(initial.hooks.len(), 2);
        assert_eq!(initial.hooks[0].source, HookConfigSource::ConfigJson);
        assert_eq!(initial.hooks[1].source, HookConfigSource::HooksJson);

        // Edit inline rule -> stays in config.json, unrelated fields preserved
        let mut edited_inline = initial.hooks[0].config.clone();
        edited_inline.debounce_secs = 12;
        let out = store
            .save_hook(&initial.active_revision, Some("inline-rule"), edited_inline)
            .await?;
        assert!(out.saved && out.activated && !out.conflict);

        let cfg_val: Value = serde_json::from_slice(&fs::read(&config_path)?)?;
        assert_eq!(cfg_val["custom_unrelated"], 42);
        assert_eq!(cfg_val["state_dir"], "~/custom-state");
        assert_eq!(cfg_val["hooks"][0]["debounce_secs"], 12);
        assert_eq!(cfg_val["hooks"][0]["x_preserved"], "keep-me");

        // Edit companion rule -> stays in hooks.json, spaces in arg preserved
        let mut edited_comp = out.status.hooks[1].config.clone();
        edited_comp.action = HookAction::Command(vec!["/bin/echo".into(), "two words here".into()]);
        let out2 = store
            .save_hook(
                &out.status.active_revision,
                Some("companion-rule"),
                edited_comp,
            )
            .await?;
        assert!(out2.saved && out2.activated);

        let hooks_val: Value = serde_json::from_slice(&fs::read(&hooks_path)?)?;
        assert_eq!(hooks_val[0]["command"][1], "two words here");
        assert_eq!(hooks_val[0]["x_companion_extra"], "still-here");
        Ok(())
    }

    #[tokio::test]
    async fn external_write_overlapping_apply_is_rejected_with_conflict() -> Result<()> {
        let dir = TempDir::new()?;
        let config_path = dir.path().join("config.json");
        let hooks_path = dir.path().join("hooks.json");
        fs::write(
            &hooks_path,
            serde_json::to_vec_pretty(&vec![sample_hook("r1")])?,
        )?;

        let loaded = load_disk_state(&config_path, &hooks_path)?;
        let store = HookConfigStore::new(
            config_path.clone(),
            dir.path().join("hooks.log.jsonl"),
            Arc::new(HookErrorStore::new(dir.path().join("hook-errors.json"))),
            loaded.hooks_enabled,
            loaded.hooks,
        );
        let stale_rev = store.status().active_revision;

        // External write mutates hooks.json behind our back
        let mut external = sample_hook("r1");
        external.debounce_secs = 99;
        fs::write(&hooks_path, serde_json::to_vec_pretty(&vec![external])?)?;

        let mut our_edit = sample_hook("r1");
        our_edit.debounce_secs = 7;
        let out = store.save_hook(&stale_rev, Some("r1"), our_edit).await?;
        assert!(!out.saved);
        assert!(!out.activated);
        assert!(out.conflict);
        assert!(out.status.disk_changed);

        // External edit on disk was NOT overwritten
        let on_disk: Vec<HookConfig> = serde_json::from_slice(&fs::read(&hooks_path)?)?;
        assert_eq!(on_disk[0].debounce_secs, 99);
        Ok(())
    }

    #[tokio::test]
    async fn persistence_succeeds_but_activation_fails_reports_split_revisions() -> Result<()> {
        let dir = TempDir::new()?;
        let config_path = dir.path().join("config.json");
        let hooks_path = dir.path().join("hooks.json");
        fs::write(
            &hooks_path,
            serde_json::to_vec_pretty(&vec![sample_hook("r1")])?,
        )?;

        let loaded = load_disk_state(&config_path, &hooks_path)?;
        let store = HookConfigStore::new(
            config_path.clone(),
            dir.path().join("hooks.log.jsonl"),
            Arc::new(HookErrorStore::new(dir.path().join("hook-errors.json"))),
            loaded.hooks_enabled,
            loaded.hooks,
        );
        let rev0 = store.status().active_revision;
        store.set_activation_hook_for_tests(Some(Arc::new(|_| {
            Err(anyhow!("simulated watcher activation failure"))
        })));

        let mut edited = sample_hook("r1");
        edited.debounce_secs = 42;
        let out = store.save_hook(&rev0, Some("r1"), edited).await?;
        assert!(out.saved);
        assert!(!out.activated);
        assert_eq!(out.status.active_revision, rev0);
        assert_ne!(out.status.saved_revision, out.status.active_revision);
        // Active runtime still holds old debounce_secs = 5
        assert_eq!(store.active_snapshot().hooks[0].debounce_secs, 5);
        Ok(())
    }

    #[tokio::test]
    async fn per_rule_resume_under_global_pause_keeps_rule_effectively_paused() -> Result<()> {
        let dir = TempDir::new()?;
        let config_path = dir.path().join("config.json");
        let hooks_path = dir.path().join("hooks.json");
        let mut h = sample_hook("r1");
        h.enabled = false;
        fs::write(&hooks_path, serde_json::to_vec_pretty(&vec![h])?)?;

        let loaded = load_disk_state(&config_path, &hooks_path)?;
        let store = HookConfigStore::new(
            config_path.clone(),
            dir.path().join("hooks.log.jsonl"),
            Arc::new(HookErrorStore::new(dir.path().join("hook-errors.json"))),
            loaded.hooks_enabled,
            loaded.hooks,
        );

        let r0 = store.status().active_revision;
        let out1 = store.set_enabled(&r0, None, false).await?;
        assert!(out1.activated);
        assert!(!out1.status.hooks_enabled);

        // Resume rule individually while global pause is on
        let out2 = store
            .set_enabled(&out1.status.active_revision, Some("r1"), true)
            .await?;
        assert!(out2.activated);
        assert!(out2.status.hooks[0].config.enabled);
        assert!(!out2.status.hooks[0].effective_enabled);
        assert!(!store.active_snapshot().is_hook_effectively_enabled("r1"));
        Ok(())
    }

    #[tokio::test]
    async fn switching_between_shell_command_and_app_command_strips_mutually_exclusive_key()
    -> Result<()> {
        let dir = TempDir::new()?;
        let config_path = dir.path().join("config.json");
        let hooks_path = companion_hooks_path_for(&config_path);
        fs::write(
            &config_path,
            serde_json::to_vec_pretty(&serde_json::json!({
                "hooks": [
                    {
                        "id": "switchable",
                        "events": ["note.saved"],
                        "command": ["/bin/echo", "hi"]
                    }
                ]
            }))?,
        )?;

        let loaded = load_disk_state(&config_path, &hooks_path)?;
        let store = HookConfigStore::new(
            config_path.clone(),
            dir.path().join("hooks.log.jsonl"),
            Arc::new(HookErrorStore::new(dir.path().join("hook-errors.json"))),
            loaded.hooks_enabled,
            loaded.hooks,
        );

        let r0 = store.status().active_revision;
        let mut app_hook = sample_hook("switchable");
        app_hook.action = HookAction::AppCommand(crate::config::HookAppCommand {
            command_id: "plugin.mosaico.send-action".into(),
            arguments: Default::default(),
            context: vec![crate::config::HookContextField::Path],
            activate: false,
        });
        let out1 = store.save_hook(&r0, Some("switchable"), app_hook).await?;
        assert!(out1.saved && out1.activated);
        let raw_after_app: Value = serde_json::from_slice(&fs::read(&config_path)?)?;
        assert!(raw_after_app["hooks"][0].get("app_command").is_some());
        assert!(raw_after_app["hooks"][0].get("command").is_none());

        // Reload from disk succeeds and switching back strips `app_command`.
        let reloaded = load_disk_state(&config_path, &hooks_path)?;
        assert_eq!(reloaded.hooks.len(), 1);
        let shell_hook = sample_hook("switchable");
        let out2 = store
            .save_hook(&out1.status.active_revision, Some("switchable"), shell_hook)
            .await?;
        assert!(out2.saved && out2.activated);
        let raw_after_shell: Value = serde_json::from_slice(&fs::read(&config_path)?)?;
        assert!(raw_after_shell["hooks"][0].get("command").is_some());
        assert!(raw_after_shell["hooks"][0].get("app_command").is_none());
        Ok(())
    }
}

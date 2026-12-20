//! Sole parser, validator, and writer for `plugins.enabled` & `plugins.mounts`
//! stored inside Loro-synced `.settings.json` (`SettingsCatalog`).

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

use serde_json::{Map, Value};
use spiti_plugin_api::PluginError;

use crate::checkpoint::RoomCheckpoint;
use crate::logical_path::LogicalPath;
use crate::workspace::{SETTINGS_ROOM, SettingsCatalog, merge_settings_json, read_settings_json};

/// Loads the set of enabled plugin IDs from synced `.settings.json` rooms using any
/// `contains` + `load` pair (works on both `CheckpointStore` and read-only WAL `CheckpointReadTx`).
pub fn enabled_plugins_with<C, L>(contains: C, load: L) -> anyhow::Result<HashSet<String>>
where
    C: Fn(&str) -> anyhow::Result<bool>,
    L: Fn(&str) -> anyhow::Result<RoomCheckpoint>,
{
    if !contains(SETTINGS_ROOM)? {
        return Ok(HashSet::new());
    }
    let catalog_doc = load(SETTINGS_ROOM)?;
    let catalog = SettingsCatalog::load(&catalog_doc.document)?;
    let mut settings_map = HashMap::new();
    for group in catalog.claims().into_values() {
        let Some(winner) = group.iter().min_by_key(|entry| entry.document) else {
            continue;
        };
        let mut entries: Vec<_> = group.iter().collect();
        entries.sort_by_key(|entry| entry.document);
        let mut primary: Option<RoomCheckpoint> = None;
        for entry in entries {
            let room = format!("settings/{}", entry.document);
            if !contains(&room)? {
                continue;
            }
            let cp = load(&room)?;
            if let Some(p) = &primary {
                merge_settings_json(&p.document, &cp.document)?;
            } else {
                primary = Some(cp);
            }
        }
        if let Some(p) = primary {
            let merged = read_settings_json(&p.document)?;
            if !merged.is_empty() {
                settings_map.insert(
                    winner.path.scope_path(),
                    serde_json::to_string(&Value::Object(merged))?,
                );
            }
        }
    }
    Ok(parse_group_config_from_map(&settings_map)
        .enabled
        .into_iter()
        .collect())
}

/// Matcher describing where a virtual plugin mount attaches in the `LogicalPath` tree.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MountMatcher {
    Exact(LogicalPath),
    Pattern(String),
}

/// Validated plugin mount binding parsed from `.settings.json`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MountBinding {
    pub id: String,
    pub matcher: MountMatcher,
    pub plugin_id: String,
    pub options_json: String,
}

/// Full synced plugin configuration for a group.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct PluginGroupConfig {
    pub enabled: Vec<String>,
    pub mounts: Vec<MountBinding>,
}

impl PluginGroupConfig {
    pub fn is_enabled(&self, plugin_id: &str) -> bool {
        self.enabled.iter().any(|id| id == plugin_id)
    }
}

/// Validates a kebab-case plugin ID (`^[a-z0-9][a-z0-9-]{0,31}$`).
pub fn validate_plugin_id(id: &str) -> Result<(), PluginError> {
    if id.is_empty() || id.len() > 32 {
        return Err(PluginError::InvalidConfig(format!(
            "invalid plugin_id length: {id}"
        )));
    }
    let bytes = id.as_bytes();
    if !bytes[0].is_ascii_lowercase() && !bytes[0].is_ascii_digit() {
        return Err(PluginError::InvalidConfig(format!(
            "plugin_id must start with lowercase letter or digit: {id}"
        )));
    }
    if !bytes
        .iter()
        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || *b == b'-')
    {
        return Err(PluginError::InvalidConfig(format!(
            "plugin_id must be lowercase kebab-case: {id}"
        )));
    }
    Ok(())
}

/// Parses `PluginGroupConfig` from all synced `.settings.json` entries in a group.
pub fn parse_group_config(settings_by_scope: &BTreeMap<String, String>) -> PluginGroupConfig {
    let (enabled, mounts) = parse_group_mounts(settings_by_scope);
    PluginGroupConfig {
        enabled,
        mounts: mounts.into_values().map(|(_, binding)| binding).collect(),
    }
}

pub(crate) fn parse_group_mounts(
    settings_by_scope: &BTreeMap<String, String>,
) -> (Vec<String>, BTreeMap<String, (&str, MountBinding)>) {
    let mut enabled_set = BTreeSet::new();
    let mut mounts_by_id = BTreeMap::new();

    for (scope, raw_json) in settings_by_scope {
        let Ok(Value::Object(root)) = serde_json::from_str::<Value>(raw_json) else {
            continue;
        };
        let Some(Value::Object(plugins_obj)) = root.get("plugins") else {
            continue;
        };
        if scope.is_empty() || scope == "/" {
            if let Some(Value::Array(arr)) = plugins_obj.get("enabled") {
                for v in arr {
                    if let Some(id) = v.as_str() {
                        if validate_plugin_id(id).is_ok() {
                            enabled_set.insert(id.to_string());
                        }
                    }
                }
            }
        }
        if let Some(Value::Array(arr)) = plugins_obj.get("mounts") {
            for item in arr {
                if let Ok(binding) = parse_mount_value(item) {
                    mounts_by_id.insert(binding.id.clone(), (scope.as_str(), binding));
                }
            }
        }
    }

    (enabled_set.into_iter().collect(), mounts_by_id)
}

/// Reads `PluginGroupConfig` from a `SettingsCatalog` snapshot map.
pub fn parse_group_config_from_map(
    settings_by_scope: &std::collections::HashMap<String, String>,
) -> PluginGroupConfig {
    let ordered = settings_by_scope.clone().into_iter().collect();
    parse_group_config(&ordered)
}

/// Returns the source scope of the binding currently visible under this ID.
pub(crate) fn active_mount_scope(
    settings_by_scope: std::collections::HashMap<String, String>,
    mount_id: &str,
) -> Option<String> {
    let ordered = settings_by_scope.into_iter().collect();
    let (_, mut mounts) = parse_group_mounts(&ordered);
    mounts.remove(mount_id).map(|(scope, _)| scope.to_string())
}

/// Validates a mount pattern (must start with '/', have non-empty segments, and not match root '/' or '/*').
pub fn validate_mount_pattern(raw: &str) -> Result<String, PluginError> {
    let pat = raw.trim();
    if !pat.starts_with('/') || pat == "/" {
        return Err(PluginError::InvalidConfig(format!(
            "mount pattern must start with '/' and not be root: {pat}"
        )));
    }
    let segs: Vec<&str> = pat[1..].split('/').collect();
    if segs.is_empty() || segs.iter().any(|s| s.is_empty()) {
        return Err(PluginError::InvalidConfig(format!(
            "mount pattern has empty segments: {pat}"
        )));
    }
    if segs.len() == 1 && segs[0] == "*" {
        return Err(PluginError::InvalidConfig(
            "mount pattern cannot match root '/*'".to_string(),
        ));
    }
    Ok(pat.to_string())
}

pub(crate) fn parse_exact_mount_path(raw: &str) -> Result<LogicalPath, PluginError> {
    let logical = LogicalPath::parse(raw)
        .map_err(|_| PluginError::InvalidConfig(format!("invalid mount_path: {raw}")))?;
    if logical.is_root() {
        return Err(PluginError::InvalidConfig(
            "mount_path cannot be root '/'".to_string(),
        ));
    }
    Ok(logical)
}

fn parse_mount_options(raw: &str) -> Result<Value, PluginError> {
    if raw.trim().is_empty() {
        return Ok(Value::Object(Map::new()));
    }
    let val: Value = serde_json::from_str(raw)
        .map_err(|e| PluginError::InvalidConfig(format!("invalid options_json: {e}")))?;
    if !val.is_object() {
        return Err(PluginError::InvalidConfig(
            "mount options must be a JSON object".to_string(),
        ));
    }
    Ok(val)
}

impl MountBinding {
    /// Canonical constructor & validator shared by JSON parsing and FFI conversion.
    pub fn validated(
        raw_id: &str,
        raw_plugin_id: &str,
        raw_mount_path: Option<&str>,
        raw_pattern: Option<&str>,
        raw_options_json: &str,
    ) -> Result<Self, PluginError> {
        let id = raw_id.trim();
        if id.is_empty() {
            return Err(PluginError::InvalidConfig("mount missing id".to_string()));
        }
        let plugin_id = raw_plugin_id.trim();
        if plugin_id.is_empty() {
            return Err(PluginError::InvalidConfig(
                "mount missing plugin".to_string(),
            ));
        }
        validate_plugin_id(plugin_id)?;

        let mount_path_raw = raw_mount_path.map(str::trim).filter(|s| !s.is_empty());
        let pattern_raw = raw_pattern.map(str::trim).filter(|s| !s.is_empty());
        let matcher = match (mount_path_raw, pattern_raw) {
            (Some(mp), None) => MountMatcher::Exact(parse_exact_mount_path(mp)?),
            (None, Some(pat)) => MountMatcher::Pattern(validate_mount_pattern(pat)?),
            _ => {
                return Err(PluginError::InvalidConfig(
                    "mount must specify exactly one of mount_path or pattern".to_string(),
                ));
            }
        };

        let options_json = serde_json::to_string(&parse_mount_options(raw_options_json)?)
            .map_err(|e| PluginError::InvalidConfig(format!("invalid options: {e}")))?;

        Ok(Self {
            id: id.to_string(),
            matcher,
            plugin_id: plugin_id.to_string(),
            options_json,
        })
    }
}

/// Validates and parses one mount JSON object.
pub fn parse_mount_value(value: &Value) -> Result<MountBinding, PluginError> {
    let obj = value
        .as_object()
        .ok_or_else(|| PluginError::InvalidConfig("mount entry must be JSON object".to_string()))?;
    let id = obj
        .get("id")
        .and_then(Value::as_str)
        .ok_or_else(|| PluginError::InvalidConfig("mount missing id".to_string()))?;
    let plugin_id = obj
        .get("plugin")
        .and_then(Value::as_str)
        .ok_or_else(|| PluginError::InvalidConfig("mount missing plugin".to_string()))?;
    let mount_path_raw = obj.get("mount_path").and_then(Value::as_str);
    let pattern_raw = obj.get("pattern").and_then(Value::as_str);
    let options_json = extract_options_json(obj)?;
    MountBinding::validated(id, plugin_id, mount_path_raw, pattern_raw, &options_json)
}

fn extract_options_json(obj: &Map<String, Value>) -> Result<String, PluginError> {
    match obj.get("options") {
        None | Some(Value::Null) => Ok("{}".to_string()),
        Some(Value::Object(map)) => serde_json::to_string(map)
            .map_err(|e| PluginError::InvalidConfig(format!("invalid options: {e}"))),
        Some(_) => Err(PluginError::InvalidConfig(
            "mount options must be a JSON object".to_string(),
        )),
    }
}

/// Returns updated root `.settings.json` with `plugin_id` toggled in `plugins.enabled`.
pub fn set_plugin_enabled_in_root_json(
    existing_root_json: Option<&str>,
    plugin_id: &str,
    enabled: bool,
) -> Result<String, PluginError> {
    validate_plugin_id(plugin_id)?;
    let mut root = parse_root_object(existing_root_json)?;
    let plugins_obj = ensure_plugins_object(&mut root);
    let mut set: BTreeSet<String> = plugins_obj
        .get("enabled")
        .and_then(Value::as_array)
        .map(|arr| {
            arr.iter()
                .filter_map(Value::as_str)
                .map(ToString::to_string)
                .collect()
        })
        .unwrap_or_default();
    if enabled {
        set.insert(plugin_id.to_string());
    } else {
        set.remove(plugin_id);
    }
    plugins_obj.insert(
        "enabled".to_string(),
        Value::Array(set.into_iter().map(Value::String).collect()),
    );
    serde_json::to_string_pretty(&Value::Object(root))
        .map_err(|e| PluginError::InvalidConfig(e.to_string()))
}

/// Returns updated root `.settings.json` with `binding` inserted or updated by `id`.
pub fn upsert_mount_in_root_json(
    existing_root_json: Option<&str>,
    binding: &MountBinding,
) -> Result<String, PluginError> {
    let (raw_mp, raw_pat) = match &binding.matcher {
        MountMatcher::Exact(mp) => (Some(mp.as_str()), None),
        MountMatcher::Pattern(pat) => (None, Some(pat.as_str())),
    };
    let normalized = MountBinding::validated(
        &binding.id,
        &binding.plugin_id,
        raw_mp,
        raw_pat,
        &binding.options_json,
    )?;
    let options_val: Value = serde_json::from_str(&normalized.options_json)
        .map_err(|e| PluginError::InvalidConfig(format!("invalid options_json: {e}")))?;

    let mut entry = Map::new();
    entry.insert("id".to_string(), Value::String(normalized.id.clone()));
    entry.insert(
        "plugin".to_string(),
        Value::String(normalized.plugin_id.clone()),
    );
    match &normalized.matcher {
        MountMatcher::Exact(mp) => {
            entry.insert(
                "mount_path".to_string(),
                Value::String(mp.as_str().to_string()),
            );
        }
        MountMatcher::Pattern(pat) => {
            entry.insert("pattern".to_string(), Value::String(pat.clone()));
        }
    }
    entry.insert("options".to_string(), options_val);

    let mut root = parse_root_object(existing_root_json)?;
    let plugins_obj = ensure_plugins_object(&mut root);
    let mut mounts: Vec<Value> = plugins_obj
        .get("mounts")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    mounts.retain(|m| {
        m.get("id").and_then(Value::as_str).map(str::trim) != Some(normalized.id.as_str())
    });
    mounts.push(Value::Object(entry));
    plugins_obj.insert("mounts".to_string(), Value::Array(mounts));

    serde_json::to_string_pretty(&Value::Object(root))
        .map_err(|e| PluginError::InvalidConfig(e.to_string()))
}

pub(crate) enum MountOptionsUpdate {
    Applied(String),
    Conflict,
    Missing,
}

/// Changes only the options of the active mount in its settings scope.
pub(crate) fn update_mount_options_in_settings_json(
    existing: Option<&str>,
    expected: &MountBinding,
    options_json: &str,
) -> Result<MountOptionsUpdate, PluginError> {
    let mut root = parse_root_object(existing)?;
    let Some(mounts) = root
        .get_mut("plugins")
        .and_then(|plugins| plugins.get_mut("mounts"))
        .and_then(Value::as_array_mut)
    else {
        return Ok(MountOptionsUpdate::Missing);
    };
    for entry in mounts.iter_mut().rev() {
        let Ok(binding) = parse_mount_value(entry) else {
            continue;
        };
        if binding.id != expected.id {
            continue;
        }
        if &binding != expected {
            return Ok(MountOptionsUpdate::Conflict);
        }
        if let Some(fields) = entry.as_object_mut() {
            fields.insert("options".to_string(), parse_mount_options(options_json)?);
        }
        let updated = serde_json::to_string_pretty(&Value::Object(root))
            .map_err(|e| PluginError::InvalidConfig(e.to_string()))?;
        return Ok(MountOptionsUpdate::Applied(updated));
    }
    Ok(MountOptionsUpdate::Missing)
}

/// Removes a mount by `mount_id` from root `.settings.json`.
pub fn remove_mount_in_root_json(
    existing_root_json: Option<&str>,
    mount_id: &str,
) -> Result<String, PluginError> {
    let target_id = mount_id.trim();
    let mut root = parse_root_object(existing_root_json)?;
    let plugins_obj = ensure_plugins_object(&mut root);
    let mut mounts: Vec<Value> = plugins_obj
        .get("mounts")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    mounts.retain(|m| m.get("id").and_then(Value::as_str).map(str::trim) != Some(target_id));
    plugins_obj.insert("mounts".to_string(), Value::Array(mounts));
    serde_json::to_string_pretty(&Value::Object(root))
        .map_err(|e| PluginError::InvalidConfig(e.to_string()))
}

fn parse_root_object(existing: Option<&str>) -> Result<Map<String, Value>, PluginError> {
    match existing {
        None => Ok(Map::new()),
        Some(raw) if raw.trim().is_empty() => Ok(Map::new()),
        Some(raw) => match serde_json::from_str::<Value>(raw) {
            Ok(Value::Object(map)) => Ok(map),
            Ok(_) => Err(PluginError::InvalidConfig(
                "root .settings.json must be a JSON object".to_string(),
            )),
            Err(e) => Err(PluginError::InvalidConfig(format!(
                "corrupt root .settings.json: {e}"
            ))),
        },
    }
}

fn ensure_plugins_object(root: &mut Map<String, Value>) -> &mut Map<String, Value> {
    let entry = root
        .entry("plugins".to_string())
        .or_insert_with(|| Value::Object(Map::new()));
    if !entry.is_object() {
        *entry = Value::Object(Map::new());
    }
    entry.as_object_mut().expect("plugins object")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trips_enable_and_mounts_in_root_settings() {
        let s1 = set_plugin_enabled_in_root_json(None, "mosaico", true).unwrap();
        let binding = MountBinding {
            id: "spiti-mosaico".to_string(),
            matcher: MountMatcher::Exact(LogicalPath::parse("/projects/spiti/mosaico").unwrap()),
            plugin_id: "mosaico".to_string(),
            options_json: r#"{"workspace":"household"}"#.to_string(),
        };
        let s2 = upsert_mount_in_root_json(Some(&s1), &binding).unwrap();

        let mut map = BTreeMap::new();
        map.insert(String::new(), s2.clone());
        let cfg = parse_group_config(&map);
        assert!(cfg.is_enabled("mosaico"));
        assert_eq!(cfg.mounts.len(), 1);
        assert_eq!(cfg.mounts[0].id, "spiti-mosaico");

        let s3 = remove_mount_in_root_json(Some(&s2), "spiti-mosaico").unwrap();
        let mut map2 = BTreeMap::new();
        map2.insert(String::new(), s3);
        assert!(parse_group_config(&map2).mounts.is_empty());
    }
}

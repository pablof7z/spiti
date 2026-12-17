//! Sole parser, validator, and writer for `plugins.enabled` & `plugins.mounts`
//! stored inside Loro-synced `.settings.json` (`SettingsCatalog`).

use std::collections::{BTreeMap, BTreeSet};

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use spiti_plugin_api::PluginError;

use crate::logical_path::LogicalPath;

/// Matcher describing where a virtual plugin mount attaches in the `LogicalPath` tree.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum MountMatcher {
    Exact { mount_path: String },
    Pattern { pattern: String },
}

/// Validated plugin mount binding parsed from `.settings.json`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MountBinding {
    pub id: String,
    pub mount_path: Option<LogicalPath>,
    pub pattern: Option<String>,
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
    let mut enabled_set = BTreeSet::new();
    let mut mounts_by_id: BTreeMap<String, MountBinding> = BTreeMap::new();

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
                    mounts_by_id.insert(binding.id.clone(), binding);
                }
            }
        }
    }

    PluginGroupConfig {
        enabled: enabled_set.into_iter().collect(),
        mounts: mounts_by_id.into_values().collect(),
    }
}

/// Reads `PluginGroupConfig` from a `SettingsCatalog` snapshot map.
pub fn parse_group_config_from_map(
    settings_by_scope: &std::collections::HashMap<String, String>,
) -> PluginGroupConfig {
    let ordered: BTreeMap<String, String> = settings_by_scope
        .iter()
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect();
    parse_group_config(&ordered)
}

/// Validates and parses one mount JSON object.
pub fn parse_mount_value(value: &Value) -> Result<MountBinding, PluginError> {
    let obj = value
        .as_object()
        .ok_or_else(|| PluginError::InvalidConfig("mount entry must be JSON object".to_string()))?;
    let id = obj
        .get("id")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| PluginError::InvalidConfig("mount missing id".to_string()))?
        .to_string();
    let plugin_id = obj
        .get("plugin")
        .and_then(Value::as_str)
        .map(str::trim)
        .ok_or_else(|| PluginError::InvalidConfig("mount missing plugin".to_string()))?;
    validate_plugin_id(plugin_id)?;

    let mount_path_raw = obj
        .get("mount_path")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let pattern_raw = obj
        .get("pattern")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty());

    match (mount_path_raw, pattern_raw) {
        (Some(mp), None) => {
            let logical = LogicalPath::parse(mp)
                .map_err(|_| PluginError::InvalidConfig(format!("invalid mount_path: {mp}")))?;
            if logical.is_root() {
                return Err(PluginError::InvalidConfig(
                    "mount_path cannot be root '/'".to_string(),
                ));
            }
            let options_json = extract_options_json(obj)?;
            Ok(MountBinding {
                id,
                mount_path: Some(logical),
                pattern: None,
                plugin_id: plugin_id.to_string(),
                options_json,
            })
        }
        (None, Some(pat)) => {
            if !pat.starts_with('/') || pat == "/" {
                return Err(PluginError::InvalidConfig(format!(
                    "mount pattern must start with '/' and not be root: {pat}"
                )));
            }
            let options_json = extract_options_json(obj)?;
            Ok(MountBinding {
                id,
                mount_path: None,
                pattern: Some(pat.to_string()),
                plugin_id: plugin_id.to_string(),
                options_json,
            })
        }
        _ => Err(PluginError::InvalidConfig(
            "mount must specify exactly one of mount_path or pattern".to_string(),
        )),
    }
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
    validate_plugin_id(&binding.plugin_id)?;
    let options_val: Value = if binding.options_json.trim().is_empty() {
        Value::Object(Map::new())
    } else {
        serde_json::from_str(&binding.options_json)
            .map_err(|e| PluginError::InvalidConfig(format!("invalid options_json: {e}")))?
    };
    if !options_val.is_object() {
        return Err(PluginError::InvalidConfig(
            "options_json must be a JSON object".to_string(),
        ));
    }

    let mut entry = Map::new();
    entry.insert("id".to_string(), Value::String(binding.id.clone()));
    entry.insert(
        "plugin".to_string(),
        Value::String(binding.plugin_id.clone()),
    );
    match (&binding.mount_path, &binding.pattern) {
        (Some(mp), None) => {
            entry.insert(
                "mount_path".to_string(),
                Value::String(mp.as_str().to_string()),
            );
        }
        (None, Some(pat)) => {
            entry.insert("pattern".to_string(), Value::String(pat.clone()));
        }
        _ => {
            return Err(PluginError::InvalidConfig(
                "mount must specify exactly one of mount_path or pattern".to_string(),
            ));
        }
    }
    entry.insert("options".to_string(), options_val);

    // Re-validate through canonical parser
    let _ = parse_mount_value(&Value::Object(entry.clone()))?;

    let mut root = parse_root_object(existing_root_json)?;
    let plugins_obj = ensure_plugins_object(&mut root);
    let mut mounts: Vec<Value> = plugins_obj
        .get("mounts")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    mounts.retain(|m| m.get("id").and_then(Value::as_str) != Some(binding.id.as_str()));
    mounts.push(Value::Object(entry));
    plugins_obj.insert("mounts".to_string(), Value::Array(mounts));

    serde_json::to_string_pretty(&Value::Object(root))
        .map_err(|e| PluginError::InvalidConfig(e.to_string()))
}

/// Removes a mount by `mount_id` from root `.settings.json`.
pub fn remove_mount_in_root_json(
    existing_root_json: Option<&str>,
    mount_id: &str,
) -> Result<String, PluginError> {
    let mut root = parse_root_object(existing_root_json)?;
    let plugins_obj = ensure_plugins_object(&mut root);
    let mut mounts: Vec<Value> = plugins_obj
        .get("mounts")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    mounts.retain(|m| m.get("id").and_then(Value::as_str) != Some(mount_id));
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
            mount_path: Some(LogicalPath::parse("/projects/spiti/mosaico").unwrap()),
            pattern: None,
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

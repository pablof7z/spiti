//! Sole parser, validator, and writer for `plugins.mounts`
//! stored inside Loro-synced `.settings.json` (`SettingsCatalog`).
//!
//! Compiled plugins are available app-wide; unknown keys under `plugins` in
//! `.settings.json` are passively ignored.

use std::collections::BTreeMap;

use serde_json::{Map, Value};
use spiti_extension_core::{ExtensionError, JsonObject};

use crate::logical_path::LogicalPath;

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
    pub options: JsonObject,
}

/// Validates a kebab-case plugin ID (`^[a-z0-9][a-z0-9-]{0,31}$`).
pub fn validate_plugin_id(id: &str) -> Result<(), ExtensionError> {
    if id.is_empty() || id.len() > 32 {
        return Err(ExtensionError::InvalidConfig(format!(
            "invalid plugin_id length: {id}"
        )));
    }
    let bytes = id.as_bytes();
    if !bytes[0].is_ascii_lowercase() && !bytes[0].is_ascii_digit() {
        return Err(ExtensionError::InvalidConfig(format!(
            "plugin_id must start with lowercase letter or digit: {id}"
        )));
    }
    if !bytes
        .iter()
        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || *b == b'-')
    {
        return Err(ExtensionError::InvalidConfig(format!(
            "plugin_id must be lowercase kebab-case: {id}"
        )));
    }
    Ok(())
}

/// Parses validated plugin mount bindings from all synced `.settings.json` entries in a group.
pub(crate) fn parse_group_mounts(
    settings_by_scope: &BTreeMap<String, Map<String, Value>>,
) -> BTreeMap<String, (&str, MountBinding)> {
    let mut mounts_by_id = BTreeMap::new();

    for (scope, root) in settings_by_scope {
        let Some(Value::Object(plugins_obj)) = root.get("plugins") else {
            continue;
        };
        if let Some(Value::Array(arr)) = plugins_obj.get("mounts") {
            for item in arr {
                if let Ok(binding) = parse_mount_value(item) {
                    mounts_by_id.insert(binding.id.clone(), (scope.as_str(), binding));
                }
            }
        }
    }

    mounts_by_id
}

/// Parses synced per-plugin JSON settings objects (`plugins.settings.<plugin_id>`)
/// from all synced `.settings.json` entries in a group.
pub fn parse_group_plugin_settings(
    settings_by_scope: &BTreeMap<String, Map<String, Value>>,
) -> BTreeMap<String, JsonObject> {
    let mut settings_by_plugin = BTreeMap::new();
    for (scope, root) in settings_by_scope {
        if !(scope.is_empty() || scope == "/") {
            continue;
        }
        let Some(Value::Object(plugins_obj)) = root.get("plugins") else {
            continue;
        };
        if let Some(Value::Object(settings_map)) = plugins_obj.get("settings") {
            for (plugin_id, val) in settings_map {
                if validate_plugin_id(plugin_id).is_ok()
                    && let Ok(obj) = JsonObject::from_value(val.clone())
                {
                    settings_by_plugin.insert(plugin_id.clone(), obj);
                }
            }
        }
    }
    settings_by_plugin
}

/// Reads synced plugin mounts from a parsed `SettingsCatalog` snapshot map.
pub fn parse_group_mounts_from_map(
    settings_by_scope: &BTreeMap<String, Map<String, Value>>,
) -> Vec<MountBinding> {
    parse_group_mounts(settings_by_scope)
        .into_values()
        .map(|(_, binding)| binding)
        .collect()
}

/// Returns the source scope of the binding currently visible under this ID.
pub(crate) fn active_mount_scope(
    settings_by_scope: &BTreeMap<String, Map<String, Value>>,
    mount_id: &str,
) -> Option<String> {
    let mut mounts = parse_group_mounts(settings_by_scope);
    mounts.remove(mount_id).map(|(scope, _)| scope.to_string())
}

/// Validates a mount pattern (must start with '/', have non-empty segments, and not match root '/' or '/*').
pub fn validate_mount_pattern(raw: &str) -> Result<String, ExtensionError> {
    let pat = raw.trim();
    if !pat.starts_with('/') || pat == "/" {
        return Err(ExtensionError::InvalidConfig(format!(
            "mount pattern must start with '/' and not be root: {pat}"
        )));
    }
    let segs: Vec<&str> = pat[1..].split('/').collect();
    if segs.is_empty() || segs.iter().any(|s| s.is_empty()) {
        return Err(ExtensionError::InvalidConfig(format!(
            "mount pattern has empty segments: {pat}"
        )));
    }
    if segs.len() == 1 && segs[0] == "*" {
        return Err(ExtensionError::InvalidConfig(
            "mount pattern cannot match root '/*'".to_string(),
        ));
    }
    Ok(pat.to_string())
}

pub(crate) fn parse_exact_mount_path(raw: &str) -> Result<LogicalPath, ExtensionError> {
    let logical = LogicalPath::parse(raw)
        .map_err(|_| ExtensionError::InvalidConfig(format!("invalid mount_path: {raw}")))?;
    if logical.is_root() {
        return Err(ExtensionError::InvalidConfig(
            "mount_path cannot be root '/'".to_string(),
        ));
    }
    Ok(logical)
}

impl MountBinding {
    /// Canonical constructor & validator shared by JSON parsing and FFI conversion.
    pub fn validated(
        raw_id: &str,
        raw_plugin_id: &str,
        raw_mount_path: Option<&str>,
        raw_pattern: Option<&str>,
        options: JsonObject,
    ) -> Result<Self, ExtensionError> {
        let id = raw_id.trim();
        if id.is_empty() {
            return Err(ExtensionError::InvalidConfig(
                "mount missing id".to_string(),
            ));
        }
        let plugin_id = raw_plugin_id.trim();
        if plugin_id.is_empty() {
            return Err(ExtensionError::InvalidConfig(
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
                return Err(ExtensionError::InvalidConfig(
                    "mount must specify exactly one of mount_path or pattern".to_string(),
                ));
            }
        };

        Ok(Self {
            id: id.to_string(),
            matcher,
            plugin_id: plugin_id.to_string(),
            options,
        })
    }
}

/// Validates and parses one mount JSON object.
pub fn parse_mount_value(value: &Value) -> Result<MountBinding, ExtensionError> {
    let obj = value.as_object().ok_or_else(|| {
        ExtensionError::InvalidConfig("mount entry must be JSON object".to_string())
    })?;
    let id = obj
        .get("id")
        .and_then(Value::as_str)
        .ok_or_else(|| ExtensionError::InvalidConfig("mount missing id".to_string()))?;
    let plugin_id = obj
        .get("plugin")
        .and_then(Value::as_str)
        .ok_or_else(|| ExtensionError::InvalidConfig("mount missing plugin".to_string()))?;
    let mount_path_raw = obj.get("mount_path").and_then(Value::as_str);
    let pattern_raw = obj.get("pattern").and_then(Value::as_str);
    let options = extract_options(obj)?;
    MountBinding::validated(id, plugin_id, mount_path_raw, pattern_raw, options)
}

fn extract_options(obj: &Map<String, Value>) -> Result<JsonObject, ExtensionError> {
    match obj.get("options") {
        None | Some(Value::Null) => Ok(JsonObject::empty()),
        Some(Value::Object(map)) => Ok(JsonObject::from_map(map.clone())),
        Some(_) => Err(ExtensionError::InvalidConfig(
            "mount options must be a JSON object".to_string(),
        )),
    }
}

/// Updates `plugins.settings.<plugin_id>` in a parsed root `.settings.json` map
/// (or removes it when `settings` is `None`).
pub fn set_plugin_settings_in_root_map(
    root: &mut Map<String, Value>,
    plugin_id: &str,
    settings: Option<JsonObject>,
) -> Result<(), ExtensionError> {
    validate_plugin_id(plugin_id)?;
    let plugins_obj = ensure_plugins_object(root);
    let mut settings_map = plugins_obj
        .get("settings")
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();

    match settings {
        None => {
            settings_map.remove(plugin_id);
        }
        Some(obj) => {
            settings_map.insert(plugin_id.to_string(), obj.into_value());
        }
    }

    if settings_map.is_empty() {
        plugins_obj.remove("settings");
    } else {
        plugins_obj.insert("settings".to_string(), Value::Object(settings_map));
    }

    Ok(())
}

/// Inserts or updates `binding` by `id` inside a parsed root `.settings.json` map.
pub fn upsert_mount_in_root_map(
    root: &mut Map<String, Value>,
    binding: &MountBinding,
) -> Result<(), ExtensionError> {
    let (raw_mp, raw_pat) = match &binding.matcher {
        MountMatcher::Exact(mp) => (Some(mp.as_str()), None),
        MountMatcher::Pattern(pat) => (None, Some(pat.as_str())),
    };
    let normalized = MountBinding::validated(
        &binding.id,
        &binding.plugin_id,
        raw_mp,
        raw_pat,
        binding.options.clone(),
    )?;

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
    entry.insert("options".to_string(), normalized.options.into_value());

    let plugins_obj = ensure_plugins_object(root);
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

    Ok(())
}

pub(crate) enum MountOptionsUpdate {
    Applied,
    Conflict,
    Missing,
}

/// Changes only the options of the active mount in its settings scope map.
pub(crate) fn update_mount_options_in_settings_map(
    root: &mut Map<String, Value>,
    expected: &MountBinding,
    options: &JsonObject,
) -> Result<MountOptionsUpdate, ExtensionError> {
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
            fields.insert("options".to_string(), options.as_value().clone());
        }
        return Ok(MountOptionsUpdate::Applied);
    }
    Ok(MountOptionsUpdate::Missing)
}

/// Removes a mount by `mount_id` from a parsed root `.settings.json` map.
pub fn remove_mount_in_root_map(root: &mut Map<String, Value>, mount_id: &str) {
    let target_id = mount_id.trim();
    let plugins_obj = ensure_plugins_object(root);
    let mut mounts: Vec<Value> = plugins_obj
        .get("mounts")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    mounts.retain(|m| m.get("id").and_then(Value::as_str).map(str::trim) != Some(target_id));
    plugins_obj.insert("mounts".to_string(), Value::Array(mounts));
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
    fn round_trips_mounts_and_ignores_unknown_plugin_keys_in_root_settings() {
        let mut root: Map<String, Value> =
            serde_json::from_str(r#"{"plugins":{"enabled":["mosaico"]}}"#).unwrap();
        let binding = MountBinding {
            id: "spiti-mosaico".to_string(),
            matcher: MountMatcher::Exact(LogicalPath::parse("/projects/spiti/mosaico").unwrap()),
            plugin_id: "mosaico".to_string(),
            options: JsonObject::from_json_str(r#"{"workspace":"household"}"#).unwrap(),
        };
        upsert_mount_in_root_map(&mut root, &binding).unwrap();

        let mut map = BTreeMap::new();
        map.insert(String::new(), root.clone());
        let mounts = parse_group_mounts_from_map(&map);
        assert_eq!(mounts.len(), 1);
        assert_eq!(mounts[0].id, "spiti-mosaico");

        remove_mount_in_root_map(&mut root, "spiti-mosaico");
        let mut map2 = BTreeMap::new();
        map2.insert(String::new(), root);
        assert!(parse_group_mounts_from_map(&map2).is_empty());
    }
}

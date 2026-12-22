use std::collections::{BTreeMap, HashSet};

use serde_json::{Map as JsonMap, Value as JsonValue};

use crate::workspace_path::{SettingsPath, WorkspacePath};

pub const DEFAULT_LAYOUT_ID: &str = "default";
pub const DEFAULT_LAYOUT_NAME: &str = "Default";
pub const LAYOUTS_BY_PERSON_KEY: &str = "layouts_by_person";
pub const PINNED_BY_PERSON_KEY: &str = "pinned_by_person";

#[derive(uniffi::Record, Clone, Debug, PartialEq, Eq)]
pub struct WorkspaceLayoutRecord {
    pub id: String,
    pub order: u32,
    pub name: String,
    pub icon: Option<String>,
    pub root_paths: Vec<String>,
    pub pinned_paths: Vec<String>,
}

pub fn validate_layout_id(raw: &str) -> Option<String> {
    let normalized = raw.trim().to_ascii_lowercase();
    if normalized.is_empty() || normalized.len() > 64 {
        return None;
    }
    if normalized
        .bytes()
        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
    {
        Some(normalized)
    } else {
        None
    }
}

pub fn normalize_layout_name(id: &str, raw: &str) -> Option<String> {
    if id == DEFAULT_LAYOUT_ID {
        return Some(DEFAULT_LAYOUT_NAME.to_owned());
    }
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.chars().count() > 64 {
        return None;
    }
    if trimmed.chars().any(|ch| ch.is_control()) {
        return None;
    }
    Some(trimmed.to_owned())
}

pub fn normalize_layout_icon(raw: Option<&str>) -> Option<String> {
    let trimmed = raw?.trim();
    if trimmed.is_empty() || trimmed.chars().count() > 32 {
        return None;
    }
    if trimmed.chars().any(|ch| ch.is_control()) {
        return None;
    }
    Some(trimmed.to_owned())
}

fn normalize_root_paths_inner(id: &str, raw_paths: &[String], strict: bool) -> Option<Vec<String>> {
    if id == DEFAULT_LAYOUT_ID {
        return Some(Vec::new());
    }
    let mut seen = HashSet::new();
    let mut result = Vec::new();
    for raw in raw_paths {
        let parsed = match SettingsPath::from_scope_path(raw) {
            Ok(parsed) => parsed,
            Err(_) if !strict => continue,
            Err(_) => return None,
        };
        let scope = parsed.scope_path();
        if scope == "/" {
            if strict {
                return None;
            }
            continue;
        }
        let key = parsed.scope_comparison_key();
        if seen.insert(key) {
            result.push(scope);
        }
    }
    Some(result)
}

pub fn normalize_root_paths(id: &str, raw_paths: &[String]) -> Option<Vec<String>> {
    normalize_root_paths_inner(id, raw_paths, true)
}

pub fn normalize_pinned_paths(raw_paths: &[String]) -> Vec<String> {
    let mut seen = HashSet::new();
    let mut result = Vec::new();
    for raw in raw_paths {
        let Ok(parsed) = WorkspacePath::parse_normalized(raw) else {
            continue;
        };
        if seen.insert(parsed.comparison_key()) {
            result.push(parsed.as_str().to_owned());
        }
    }
    result
}

fn find_person_key_ci(map: &JsonMap<String, JsonValue>, person_key: &str) -> Option<String> {
    map.keys()
        .find(|key| key.eq_ignore_ascii_case(person_key))
        .cloned()
}

fn read_prior_pinned_paths(root: &JsonMap<String, JsonValue>, person_key: &str) -> Vec<String> {
    let Some(JsonValue::Object(pins_map)) = root.get(PINNED_BY_PERSON_KEY) else {
        return Vec::new();
    };
    let Some(existing_key) = find_person_key_ci(pins_map, person_key) else {
        return Vec::new();
    };
    let Some(JsonValue::Array(items)) = pins_map.get(&existing_key) else {
        return Vec::new();
    };
    let raw: Vec<String> = items
        .iter()
        .filter_map(|v| v.as_str().map(str::to_owned))
        .collect();
    normalize_pinned_paths(&raw)
}

fn parse_layout_entry(id: &str, obj: &JsonMap<String, JsonValue>) -> Option<WorkspaceLayoutRecord> {
    let id = validate_layout_id(id)?;
    let order = if id == DEFAULT_LAYOUT_ID {
        0
    } else {
        obj.get("order")
            .and_then(|v| v.as_u64())
            .and_then(|n| u32::try_from(n).ok())
            .unwrap_or(1)
    };
    let raw_name = obj
        .get("name")
        .and_then(|v| v.as_str())
        .unwrap_or(DEFAULT_LAYOUT_NAME);
    let name = normalize_layout_name(&id, raw_name).unwrap_or_else(|| {
        if id == DEFAULT_LAYOUT_ID {
            DEFAULT_LAYOUT_NAME.to_owned()
        } else {
            id.clone()
        }
    });
    let icon = normalize_layout_icon(obj.get("icon").and_then(|v| v.as_str()));
    let raw_roots: Vec<String> = obj
        .get("root_paths")
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|v| v.as_str().map(str::to_owned))
                .collect()
        })
        .unwrap_or_default();
    let root_paths = normalize_root_paths_inner(&id, &raw_roots, false).unwrap_or_default();
    let raw_pins: Vec<String> = obj
        .get("pinned_paths")
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|v| v.as_str().map(str::to_owned))
                .collect()
        })
        .unwrap_or_default();
    let pinned_paths = normalize_pinned_paths(&raw_pins);
    Some(WorkspaceLayoutRecord {
        id,
        order,
        name,
        icon,
        root_paths,
        pinned_paths,
    })
}

fn layout_record_to_json(record: &WorkspaceLayoutRecord) -> JsonValue {
    let mut map = JsonMap::new();
    map.insert("order".to_owned(), JsonValue::from(record.order));
    map.insert("name".to_owned(), JsonValue::String(record.name.clone()));
    if let Some(icon) = &record.icon {
        map.insert("icon".to_owned(), JsonValue::String(icon.clone()));
    }
    map.insert(
        "root_paths".to_owned(),
        JsonValue::Array(
            record
                .root_paths
                .iter()
                .map(|p| JsonValue::String(p.clone()))
                .collect(),
        ),
    );
    map.insert(
        "pinned_paths".to_owned(),
        JsonValue::Array(
            record
                .pinned_paths
                .iter()
                .map(|p| JsonValue::String(p.clone()))
                .collect(),
        ),
    );
    JsonValue::Object(map)
}

pub fn read_person_layouts(
    root: &JsonMap<String, JsonValue>,
    person_key: &str,
) -> Vec<WorkspaceLayoutRecord> {
    let mut records = Vec::new();
    let mut has_default = false;
    if let Some(JsonValue::Object(by_person)) = root.get(LAYOUTS_BY_PERSON_KEY)
        && let Some(existing_person_key) = find_person_key_ci(by_person, person_key)
        && let Some(JsonValue::Object(layouts_obj)) = by_person.get(&existing_person_key)
    {
        for (layout_id, val) in layouts_obj {
            if let JsonValue::Object(obj) = val
                && let Some(record) = parse_layout_entry(layout_id, obj)
            {
                if record.id == DEFAULT_LAYOUT_ID {
                    has_default = true;
                }
                records.push(record);
            }
        }
    }

    if !has_default {
        let prior_pins = read_prior_pinned_paths(root, person_key);
        records.push(WorkspaceLayoutRecord {
            id: DEFAULT_LAYOUT_ID.to_owned(),
            order: 0,
            name: DEFAULT_LAYOUT_NAME.to_owned(),
            icon: None,
            root_paths: Vec::new(),
            pinned_paths: prior_pins,
        });
    }

    records.sort_by(|a, b| a.order.cmp(&b.order).then_with(|| a.id.cmp(&b.id)));
    records
}

fn ensure_person_layouts_map<'a>(
    root: &'a mut JsonMap<String, JsonValue>,
    person_key: &str,
) -> Option<&'a mut JsonMap<String, JsonValue>> {
    let prior_pins = read_prior_pinned_paths(root, person_key);
    let had_entry = root
        .get(LAYOUTS_BY_PERSON_KEY)
        .and_then(|v| v.as_object())
        .and_then(|m| find_person_key_ci(m, person_key))
        .is_some();

    if let Some(JsonValue::Object(pins_map)) = root.get_mut(PINNED_BY_PERSON_KEY)
        && let Some(old_key) = find_person_key_ci(pins_map, person_key)
    {
        pins_map.remove(&old_key);
        if pins_map.is_empty() {
            root.remove(PINNED_BY_PERSON_KEY);
        }
    }

    let by_person = root
        .entry(LAYOUTS_BY_PERSON_KEY.to_owned())
        .or_insert_with(|| JsonValue::Object(JsonMap::new()))
        .as_object_mut()?;

    let existing_person_key = find_person_key_ci(by_person, person_key);
    let mut person_layouts = match existing_person_key.and_then(|k| by_person.remove(&k)) {
        Some(JsonValue::Object(obj)) => obj,
        Some(_) => return None,
        None => JsonMap::new(),
    };

    if !person_layouts.contains_key(DEFAULT_LAYOUT_ID) {
        let default_record = WorkspaceLayoutRecord {
            id: DEFAULT_LAYOUT_ID.to_owned(),
            order: 0,
            name: DEFAULT_LAYOUT_NAME.to_owned(),
            icon: None,
            root_paths: Vec::new(),
            pinned_paths: if had_entry { Vec::new() } else { prior_pins },
        };
        person_layouts.insert(
            DEFAULT_LAYOUT_ID.to_owned(),
            layout_record_to_json(&default_record),
        );
    }

    by_person.insert(person_key.to_owned(), JsonValue::Object(person_layouts));
    by_person.get_mut(person_key)?.as_object_mut()
}

pub fn upsert_person_layout(
    root: &mut JsonMap<String, JsonValue>,
    person_key: &str,
    raw: WorkspaceLayoutRecord,
) -> Result<(), ()> {
    let id = validate_layout_id(&raw.id).ok_or(())?;
    let name = normalize_layout_name(&id, &raw.name).ok_or(())?;
    let icon = normalize_layout_icon(raw.icon.as_deref());
    let root_paths = normalize_root_paths(&id, &raw.root_paths).ok_or(())?;
    let pinned_paths = normalize_pinned_paths(&raw.pinned_paths);
    let order = if id == DEFAULT_LAYOUT_ID {
        0
    } else {
        raw.order.max(1)
    };

    let normalized = WorkspaceLayoutRecord {
        id: id.clone(),
        order,
        name,
        icon,
        root_paths,
        pinned_paths,
    };

    let person_map = ensure_person_layouts_map(root, person_key).ok_or(())?;
    person_map.insert(id, layout_record_to_json(&normalized));
    Ok(())
}

pub fn delete_person_layout(
    root: &mut JsonMap<String, JsonValue>,
    person_key: &str,
    raw_layout_id: &str,
) -> Result<(), ()> {
    let id = validate_layout_id(raw_layout_id).ok_or(())?;
    if id == DEFAULT_LAYOUT_ID {
        return Err(());
    }
    let person_map = ensure_person_layouts_map(root, person_key).ok_or(())?;
    person_map.remove(&id);
    Ok(())
}

pub fn set_layout_note_pinned(
    root: &mut JsonMap<String, JsonValue>,
    person_key: &str,
    raw_layout_id: &str,
    path: &WorkspacePath,
    pinned: bool,
) -> Result<(), ()> {
    let id = validate_layout_id(raw_layout_id).ok_or(())?;
    let person_map = ensure_person_layouts_map(root, person_key).ok_or(())?;
    let existing = person_map
        .get(&id)
        .and_then(|v| v.as_object())
        .and_then(|obj| parse_layout_entry(&id, obj))
        .ok_or(())?;

    let target = path.comparison_key();
    let mut updated = existing;
    if pinned {
        if !updated.pinned_paths.iter().any(|p| {
            WorkspacePath::parse_normalized(p)
                .map(|wp| wp.comparison_key() == target)
                .unwrap_or(false)
        }) {
            updated.pinned_paths.push(path.as_str().to_owned());
        }
    } else {
        updated.pinned_paths.retain(|p| {
            WorkspacePath::parse_normalized(p)
                .map(|wp| wp.comparison_key() != target)
                .unwrap_or(true)
        });
    }

    person_map.insert(id, layout_record_to_json(&updated));
    Ok(())
}

fn remap_scope_path(scope: &str, dir_mapping: Option<(&str, &str)>) -> Option<String> {
    let (src_dir, dst_dir) = dir_mapping?;
    let current = SettingsPath::from_scope_path(scope).ok()?;
    let src = SettingsPath::from_scope_path(src_dir).ok()?;
    let dst = SettingsPath::from_scope_path(dst_dir).ok()?;
    current
        .remap_scope_prefix(&src, &dst)
        .map(|remapped| remapped.scope_path())
}

fn remap_pinned_array(pins: &mut [JsonValue], note_map_ci: &BTreeMap<String, String>) -> bool {
    let mut changed = false;
    for item in pins.iter_mut() {
        if let Some(s) = item.as_str()
            && let Ok(parsed) = WorkspacePath::parse_normalized(s)
            && let Some(remapped) = note_map_ci.get(&parsed.comparison_key())
            && remapped != s
        {
            *item = JsonValue::String(remapped.clone());
            changed = true;
        }
    }
    changed
}

fn prune_pinned_array(pins: &mut Vec<JsonValue>, deleted_note_keys: &HashSet<String>) -> bool {
    let before = pins.len();
    pins.retain(|item| {
        let Some(s) = item.as_str() else {
            return true;
        };
        let Ok(parsed) = WorkspacePath::parse_normalized(s) else {
            return true;
        };
        !deleted_note_keys.contains(&parsed.comparison_key())
    });
    pins.len() != before
}

pub fn reconcile_moved_paths(
    root: &mut JsonMap<String, JsonValue>,
    note_mapping: &BTreeMap<String, String>,
    dir_mapping: Option<(&str, &str)>,
) -> bool {
    if note_mapping.is_empty() && dir_mapping.is_none() {
        return false;
    }
    let note_map_ci: BTreeMap<String, String> = note_mapping
        .iter()
        .filter_map(|(k, v)| {
            WorkspacePath::parse_normalized(k)
                .ok()
                .map(|wp| (wp.comparison_key(), v.clone()))
        })
        .collect();

    let mut changed = false;

    if let Some(JsonValue::Object(by_person)) = root.get_mut(LAYOUTS_BY_PERSON_KEY) {
        for layouts_val in by_person.values_mut() {
            let Some(layouts_obj) = layouts_val.as_object_mut() else {
                continue;
            };
            for layout_val in layouts_obj.values_mut() {
                let Some(obj) = layout_val.as_object_mut() else {
                    continue;
                };
                if let Some(JsonValue::Array(pins)) = obj.get_mut("pinned_paths")
                    && remap_pinned_array(pins, &note_map_ci)
                {
                    changed = true;
                }
                if let Some(JsonValue::Array(roots)) = obj.get_mut("root_paths") {
                    for item in roots.iter_mut() {
                        if let Some(s) = item.as_str()
                            && let Some(remapped) = remap_scope_path(s, dir_mapping)
                            && remapped != s
                        {
                            *item = JsonValue::String(remapped);
                            changed = true;
                        }
                    }
                }
            }
        }
    }

    if let Some(JsonValue::Object(pins_by_person)) = root.get_mut(PINNED_BY_PERSON_KEY) {
        for pins_val in pins_by_person.values_mut() {
            if let Some(pins) = pins_val.as_array_mut()
                && remap_pinned_array(pins, &note_map_ci)
            {
                changed = true;
            }
        }
    }

    changed
}

pub fn reconcile_deleted_paths(
    root: &mut JsonMap<String, JsonValue>,
    deleted_note_keys: &HashSet<String>,
    remaining_note_keys: &HashSet<String>,
) -> bool {
    if deleted_note_keys.is_empty() {
        return false;
    }
    let mut changed = false;

    if let Some(JsonValue::Object(by_person)) = root.get_mut(LAYOUTS_BY_PERSON_KEY) {
        for layouts_val in by_person.values_mut() {
            let Some(layouts_obj) = layouts_val.as_object_mut() else {
                continue;
            };
            for layout_val in layouts_obj.values_mut() {
                let Some(obj) = layout_val.as_object_mut() else {
                    continue;
                };
                if let Some(JsonValue::Array(pins)) = obj.get_mut("pinned_paths")
                    && prune_pinned_array(pins, deleted_note_keys)
                {
                    changed = true;
                }
                if let Some(JsonValue::Array(roots)) = obj.get_mut("root_paths") {
                    let deleted_notes: Vec<WorkspacePath> = deleted_note_keys
                        .iter()
                        .filter_map(|key| WorkspacePath::parse_normalized(key).ok())
                        .collect();
                    let remaining_notes: Vec<WorkspacePath> = remaining_note_keys
                        .iter()
                        .filter_map(|key| WorkspacePath::parse_normalized(key).ok())
                        .collect();
                    let before = roots.len();
                    roots.retain(|item| {
                        let Some(s) = item.as_str() else {
                            return true;
                        };
                        let Ok(root_scope) = SettingsPath::from_scope_path(s) else {
                            return false;
                        };
                        if root_scope.scope_path() == "/" {
                            return false;
                        }
                        if !deleted_notes
                            .iter()
                            .any(|note| root_scope.contains_note(note))
                        {
                            return true;
                        }
                        remaining_notes
                            .iter()
                            .any(|note| root_scope.contains_note(note))
                    });
                    if roots.len() != before {
                        changed = true;
                    }
                }
            }
        }
    }

    if let Some(JsonValue::Object(pins_by_person)) = root.get_mut(PINNED_BY_PERSON_KEY) {
        for pins_val in pins_by_person.values_mut() {
            if let Some(pins) = pins_val.as_array_mut()
                && prune_pinned_array(pins, deleted_note_keys)
            {
                changed = true;
            }
        }
    }

    changed
}

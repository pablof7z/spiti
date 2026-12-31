//! Authoritative frontmatter property schema, type inference, tolerant value parsing,
//! YAML scalar codec, and CRDT storage (`PROPERTY_SCHEMA_ROOM`).

use std::collections::HashMap;

use anyhow::{Result, bail};
use loro::{LoroDoc, LoroValue};
use unicode_normalization::UnicodeNormalization;
use uuid::Uuid;

pub(crate) const MEMBER_REFERENCE_SCHEME: &str = "household-member";

/// Dedicated singleton CRDT room storing the workspace's property type registry.
/// Completely separate from `SETTINGS_ROOM` (`SettingsCatalog` / `.settings.json`).
pub const PROPERTY_SCHEMA_ROOM: &str = "property_schema";

/// Top-level `LoroMap` inside `PROPERTY_SCHEMA_ROOM` mapping normalized property key
/// to atomic wire type string (e.g. `"date"`, `"entity:member"`).
pub const PROPERTY_TYPES_MAP: &str = "property_types";

/// Atomic value type of a frontmatter property.
#[derive(
    Clone, Copy, Debug, PartialEq, Eq, Hash, serde::Deserialize, serde::Serialize, uniffi::Enum,
)]
#[serde(rename_all = "snake_case")]
pub enum FfiPropertyType {
    String,
    Number,
    Boolean,
    Date,
    Datetime,
    DateRange,
    Path,
    #[serde(rename = "entity:member")]
    EntityMember,
}

impl From<spiti_extension_core::PropertyType> for FfiPropertyType {
    fn from(kind: spiti_extension_core::PropertyType) -> Self {
        match kind {
            spiti_extension_core::PropertyType::Boolean => Self::Boolean,
            spiti_extension_core::PropertyType::Text => Self::String,
        }
    }
}

impl FfiPropertyType {
    pub fn as_wire(self) -> &'static str {
        match self {
            Self::String => "string",
            Self::Number => "number",
            Self::Boolean => "boolean",
            Self::Date => "date",
            Self::Datetime => "datetime",
            Self::DateRange => "date_range",
            Self::Path => "path",
            Self::EntityMember => "entity:member",
        }
    }

    pub fn from_wire(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "string" => Some(Self::String),
            "number" => Some(Self::Number),
            "boolean" => Some(Self::Boolean),
            "date" => Some(Self::Date),
            "datetime" => Some(Self::Datetime),
            "date_range" => Some(Self::DateRange),
            "path" => Some(Self::Path),
            "entity:member" => Some(Self::EntityMember),
            _ => None,
        }
    }
}

/// Tolerant parsed representation of a frontmatter scalar value for a given `FfiPropertyType`.
#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum FfiParsedPropertyValue {
    Text {
        value: String,
    },
    Number {
        value: f64,
        raw: String,
    },
    Boolean {
        value: bool,
    },
    Date {
        iso_date: String,
    },
    Datetime {
        iso_date: String,
        hour: u8,
        minute: u8,
        second: u8,
        raw: String,
    },
    DateRange {
        start_iso_date: String,
        start_hour: Option<u8>,
        start_minute: Option<u8>,
        end_iso_date: String,
        end_hour: Option<u8>,
        end_minute: Option<u8>,
        has_time: bool,
        raw: String,
    },
    Path {
        path: String,
    },
    EntityMember {
        member_id: String,
        fallback_label: Option<String>,
    },
    Mismatch {
        raw: String,
    },
}

/// Canonical property key normalization: Unicode NFC, trim whitespace/BOM,
/// collapse internal whitespace runs to a single ASCII space, and lowercase.
#[uniffi::export]
pub fn parse_property_yaml_scalar(raw: String) -> Option<String> {
    parse_property_yaml_scalar_str(&raw)
}

pub fn parse_property_yaml_scalar_str(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Some(String::new());
    }
    if trimmed.contains(['\n', '\r']) {
        return None;
    }
    if trimmed.starts_with('"') {
        if trimmed.len() >= 2 && trimmed.ends_with('"') {
            return serde_json::from_str::<String>(trimmed).ok();
        }
        return None;
    }
    if trimmed.starts_with('\'') {
        if trimmed.len() >= 2 && trimmed.ends_with('\'') {
            let inner = &trimmed[1..trimmed.len() - 1];
            return Some(inner.replace("''", "'"));
        }
        return None;
    }
    if matches!(
        trimmed.as_bytes()[0],
        b'[' | b'{' | b'|' | b'>' | b'&' | b'*'
    ) {
        return None;
    }
    if trimmed == "~" || trimmed.eq_ignore_ascii_case("null") {
        return Some(String::new());
    }
    Some(trimmed.to_owned())
}

/// Formats a single-line scalar YAML value for the given `FfiPropertyType`.
/// Valid booleans, numbers, dates, datetimes, and date ranges emit unquoted YAML scalars;
/// strings and values with YAML-significant syntax are JSON-quoted.
/// Returns `None` if `value` contains newlines.

#[uniffi::export]
pub fn normalize_property_key(raw: String) -> String {
    normalize_property_key_str(&raw)
}

pub fn normalize_property_key_str(raw: &str) -> String {
    let trimmed = raw.trim_matches(|c: char| c.is_whitespace() || c == '\u{feff}');
    if trimmed.is_empty() {
        return String::new();
    }
    let mut collapsed = String::with_capacity(trimmed.len());
    let mut in_ws = false;
    for ch in trimmed.nfc() {
        if ch.is_whitespace() || ch == '\u{feff}' {
            if !in_ws {
                collapsed.push(' ');
                in_ws = true;
            }
        } else {
            in_ws = false;
            collapsed.push(ch);
        }
    }
    let key = collapsed.to_lowercase();
    match key.as_str() {
        "created at" | "created-at" => "created_at".to_owned(),
        "created by" | "created-by" => "created_by".to_owned(),
        "updated at" | "updated-at" => "updated_at".to_owned(),
        "updated by" | "updated-by" => "updated_by".to_owned(),
        _ => key,
    }
}

/// True for plugin-computed / plugin-owned namespaced keys like `mosaico:unanswered-questions`.
#[uniffi::export]
pub fn is_plugin_computed_property_key(raw: String) -> bool {
    is_plugin_computed_property_key_str(&raw)
}

pub fn is_plugin_computed_property_key_str(raw: &str) -> bool {
    let key = normalize_property_key_str(raw);
    match key.split_once(':') {
        Some((prefix, suffix)) => !prefix.is_empty() && !suffix.is_empty(),
        None => false,
    }
}

/// History properties take precedence even when attribution is missing.
pub fn is_history_property_key(key: &str) -> bool {
    matches!(
        key,
        "created_at" | "created_by" | "updated_at" | "updated_by"
    )
}

pub fn is_observed_metadata_key(raw: &str) -> bool {
    let key = normalize_property_key_str(raw);
    is_history_property_key(&key) || key == crate::presence::ACTIVE_PRESENCE_PROPERTY_KEY
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Deserialize, serde::Serialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum PropertyProvider {
    Authored,
    History,
    Plugin,
    Presence,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Deserialize, serde::Serialize, uniffi::Record)]
#[serde(rename_all = "camelCase")]
pub struct PropertyObservation {
    pub raw: String,
    pub property_type: FfiPropertyType,
    pub provider: PropertyProvider,
}

impl PropertyObservation {
    pub fn json_scalar(&self) -> serde_json::Value {
        match parse_property_value_str(&self.raw, self.property_type) {
            FfiParsedPropertyValue::Number { value, .. } => {
                let trimmed = self.raw.trim();
                if !trimmed.contains(['.', 'e', 'E'])
                    && let Ok(int_val) = trimmed.parse::<i64>()
                {
                    serde_json::json!(int_val)
                } else {
                    serde_json::json!(value)
                }
            }
            FfiParsedPropertyValue::Boolean { value } => serde_json::Value::Bool(value),
            FfiParsedPropertyValue::EntityMember { fallback_label, .. }
                if self.provider == PropertyProvider::History =>
            {
                serde_json::json!(fallback_label)
            }
            _ => serde_json::Value::String(self.raw.clone()),
        }
    }
}

pub struct ResolvedNoteProperties {
    pub values: HashMap<String, PropertyObservation>,
    pub authored: Vec<crate::frontmatter::MarkdownProperty>,
}

pub fn resolve_note_properties(
    markdown: &str,
    plugin_values: &HashMap<String, String>,
    presence: HashMap<String, PropertyObservation>,
    history: &crate::history::NoteMetadata,
    registry: &crate::plugins::PluginRegistry,
    property_types: &HashMap<String, String>,
) -> ResolvedNoteProperties {
    let (_, mut authored) = crate::markdown::read_scalar_frontmatter(markdown);
    authored.retain(|property| {
        let key = normalize_property_key_str(&property.key);
        !is_observed_metadata_key(&key)
            && !is_plugin_computed_property_key_str(&key)
            && registry.property_owner(&key).is_none()
    });
    let mut values = HashMap::new();
    let mut observe = |key: &str, raw: String, yaml: Option<&str>, provider| {
        let key = normalize_property_key_str(key);
        let property_type = match provider {
            PropertyProvider::Presence => return,
            PropertyProvider::History => match key.as_str() {
                "created_at" | "updated_at" => FfiPropertyType::Datetime,
                _ => FfiPropertyType::EntityMember,
            },
            PropertyProvider::Plugin => match registry.property_kind(&key) {
                Some(kind) => kind.into(),
                None => return,
            },
            PropertyProvider::Authored => property_types
                .get(&key)
                .and_then(|wire| FfiPropertyType::from_wire(wire))
                .unwrap_or_else(|| {
                    if parse_member_reference(&raw).is_some() {
                        FfiPropertyType::EntityMember
                    } else if yaml
                        .map(str::trim)
                        .is_some_and(|y| y.starts_with('"') || y.starts_with('\''))
                    {
                        FfiPropertyType::String
                    } else {
                        infer_property_type_str(&raw)
                    }
                }),
        };
        values.insert(
            key,
            PropertyObservation {
                raw,
                property_type,
                provider,
            },
        );
    };
    for property in &authored {
        observe(
            &property.key,
            property.value.clone(),
            Some(property.yaml.as_str()),
            PropertyProvider::Authored,
        );
    }
    for (key, value) in plugin_values {
        observe(key, value.clone(), None, PropertyProvider::Plugin);
    }
    for (key, value) in history_property_values(history) {
        observe(&key, value, None, PropertyProvider::History);
    }
    values.extend(presence);
    ResolvedNoteProperties { values, authored }
}

pub fn history_property_values(history: &crate::history::NoteMetadata) -> HashMap<String, String> {
    let mut values = HashMap::new();
    for (key, timestamp_ms) in [
        ("created_at", history.created_at_ms),
        ("updated_at", history.updated_at_ms),
    ] {
        if timestamp_ms > 0
            && let Some(date) = chrono::DateTime::from_timestamp_millis(timestamp_ms)
        {
            let value = date.to_rfc3339_opts(chrono::SecondsFormat::Millis, true);
            values.insert(key.to_owned(), value);
        }
    }
    for (key, member, name) in [
        (
            "created_by",
            history.created_by_id.as_deref(),
            history.created_by_name.as_deref(),
        ),
        (
            "updated_by",
            history.updated_by_id.as_deref(),
            history.updated_by_name.as_deref(),
        ),
    ] {
        if let Some(id) = member {
            let reference = format!("{MEMBER_REFERENCE_SCHEME}:{id}");
            let value = match name.map(str::trim).filter(|name| !name.is_empty()) {
                Some(name) => {
                    let label = name
                        .replace(['\r', '\n'], " ")
                        .replace("](household-member:", "] (household-member:");
                    format!("[@{label}]({reference})")
                }
                None => reference,
            };
            values.insert(key.to_owned(), value);
        }
    }
    values
}

/// True for mechanical/read-only system frontmatter keys that are NOT user-typed properties.
/// Note: `type` is intentionally NOT a system key — it stays an ordinary editable user property.
#[uniffi::export]
pub fn is_system_property_key(raw: String) -> bool {
    is_system_property_key_str(&raw)
}

pub fn is_system_property_key_str(raw: &str) -> bool {
    let key = normalize_property_key_str(raw);
    if key.is_empty() {
        return false;
    }
    if is_plugin_computed_property_key_str(&key) {
        return true;
    }
    is_history_property_key(&key)
        || matches!(key.as_str(), "icon" | "pinned" | "archived" | "views")
}

#[uniffi::export]
pub fn property_type_from_wire(wire: String) -> Option<FfiPropertyType> {
    FfiPropertyType::from_wire(&wire)
}

#[uniffi::export]
pub fn property_type_to_wire(property_type: FfiPropertyType) -> String {
    property_type.as_wire().to_owned()
}

/// Pure, stateless, syntax-only type inference for an unregistered property value.
/// Never inspects key names, workspace paths, or household rosters.
#[uniffi::export]
pub fn infer_property_type(raw_value: String) -> FfiPropertyType {
    infer_property_type_str(&raw_value)
}

pub fn infer_property_type_str(raw_value: &str) -> FfiPropertyType {
    let trimmed = raw_value.trim();
    if trimmed.is_empty() {
        return FfiPropertyType::String;
    }
    if parse_date_range_strict(trimmed).is_some() {
        return FfiPropertyType::DateRange;
    }
    if parse_iso_datetime(trimmed).is_some() {
        return FfiPropertyType::Datetime;
    }
    if is_valid_iso_date(trimmed) {
        return FfiPropertyType::Date;
    }
    if parse_boolean(trimmed).is_some() {
        return FfiPropertyType::Boolean;
    }
    if parse_strict_number(trimmed).is_some() {
        return FfiPropertyType::Number;
    }
    if parse_member_reference(trimmed).is_some() {
        return FfiPropertyType::EntityMember;
    }
    FfiPropertyType::String
}

/// Tolerant parser for a scalar value under a declared `FfiPropertyType`.
/// Returns `FfiParsedPropertyValue::Mismatch { raw }` if the value does not conform.
#[uniffi::export]
pub fn parse_property_value(
    raw_value: String,
    property_type: FfiPropertyType,
) -> FfiParsedPropertyValue {
    parse_property_value_str(&raw_value, property_type)
}

pub fn parse_property_value_str(
    raw_value: &str,
    property_type: FfiPropertyType,
) -> FfiParsedPropertyValue {
    let trimmed = raw_value.trim();
    match property_type {
        FfiPropertyType::String => FfiParsedPropertyValue::Text {
            value: raw_value.to_owned(),
        },
        FfiPropertyType::Number => match parse_strict_number(trimmed) {
            Some(value) => FfiParsedPropertyValue::Number {
                value,
                raw: trimmed.to_owned(),
            },
            None => FfiParsedPropertyValue::Mismatch {
                raw: raw_value.to_owned(),
            },
        },
        FfiPropertyType::Boolean => match parse_boolean(trimmed) {
            Some(value) => FfiParsedPropertyValue::Boolean { value },
            None => FfiParsedPropertyValue::Mismatch {
                raw: raw_value.to_owned(),
            },
        },
        FfiPropertyType::Date => {
            if is_valid_iso_date(trimmed) {
                FfiParsedPropertyValue::Date {
                    iso_date: trimmed.to_owned(),
                }
            } else if let Some((iso_date, _, _, _)) = parse_iso_datetime(trimmed) {
                FfiParsedPropertyValue::Date { iso_date }
            } else {
                FfiParsedPropertyValue::Mismatch {
                    raw: raw_value.to_owned(),
                }
            }
        }
        FfiPropertyType::Datetime => {
            if let Some((iso_date, hour, minute, second)) = parse_iso_datetime(trimmed) {
                FfiParsedPropertyValue::Datetime {
                    iso_date,
                    hour,
                    minute,
                    second,
                    raw: trimmed.to_owned(),
                }
            } else if is_valid_iso_date(trimmed) {
                FfiParsedPropertyValue::Datetime {
                    iso_date: trimmed.to_owned(),
                    hour: 0,
                    minute: 0,
                    second: 0,
                    raw: trimmed.to_owned(),
                }
            } else {
                FfiParsedPropertyValue::Mismatch {
                    raw: raw_value.to_owned(),
                }
            }
        }
        FfiPropertyType::DateRange => match parse_date_range_strict(trimmed) {
            Some(parsed) => parsed,
            None => FfiParsedPropertyValue::Mismatch {
                raw: raw_value.to_owned(),
            },
        },
        FfiPropertyType::Path => {
            if trimmed.is_empty() || trimmed.contains(['\n', '\r']) {
                FfiParsedPropertyValue::Mismatch {
                    raw: raw_value.to_owned(),
                }
            } else {
                FfiParsedPropertyValue::Path {
                    path: trimmed.to_owned(),
                }
            }
        }
        FfiPropertyType::EntityMember => match parse_member_reference(trimmed) {
            Some((member_id, fallback_label)) => FfiParsedPropertyValue::EntityMember {
                member_id,
                fallback_label,
            },
            None => FfiParsedPropertyValue::Mismatch {
                raw: raw_value.to_owned(),
            },
        },
    }
}

#[uniffi::export]
pub fn normalize_property_date(raw: String, month_first: bool) -> Option<String> {
    normalize_property_date_str(&raw, month_first)
}

pub(crate) fn normalize_property_date_str(raw: &str, month_first: bool) -> Option<String> {
    if let FfiParsedPropertyValue::Date { iso_date } =
        parse_property_value_str(raw.trim_matches(['"', '\'']), FfiPropertyType::Date)
    {
        return Some(iso_date);
    }
    let mut parts = raw.trim().split(['/', '.']).filter(|part| !part.is_empty());
    let first = parts.next()?.parse::<u32>().ok()?;
    let second = parts.next()?.parse::<u32>().ok()?;
    let year = parts.next()?.parse::<u32>().ok()?;
    if parts.next().is_some() || !(1900..=2200).contains(&year) {
        return None;
    }
    let (month, day) = if first > 12 || (second <= 12 && !month_first) {
        (second, first)
    } else {
        (first, second)
    };
    let candidate = format!("{year:04}-{month:02}-{day:02}");
    is_valid_iso_date(&candidate).then_some(candidate)
}

/// Formats a single-line scalar YAML value for the given `FfiPropertyType`.
/// Valid booleans, numbers, dates, datetimes, and date ranges emit unquoted YAML scalars;
/// strings and values with YAML-significant syntax are JSON-quoted.
/// Returns `None` if `value` contains newlines.
#[uniffi::export]
pub fn format_property_yaml_scalar(
    value: String,
    property_type: FfiPropertyType,
) -> Option<String> {
    format_property_yaml_scalar_str(&value, property_type)
}

pub fn format_property_yaml_scalar_str(
    value: &str,
    property_type: FfiPropertyType,
) -> Option<String> {
    if value.contains(['\n', '\r']) {
        return None;
    }
    let trimmed = value.trim();
    match property_type {
        FfiPropertyType::Boolean => {
            if let Some(b) = parse_boolean(trimmed) {
                return Some(if b { "true" } else { "false" }.to_owned());
            }
        }
        FfiPropertyType::Number => {
            if parse_strict_number(trimmed).is_some() {
                return Some(trimmed.to_owned());
            }
        }
        FfiPropertyType::Date => {
            if is_valid_iso_date(trimmed) {
                return Some(trimmed.to_owned());
            }
        }
        FfiPropertyType::Datetime => {
            if parse_iso_datetime(trimmed).is_some() {
                return Some(trimmed.to_owned());
            }
        }
        FfiPropertyType::DateRange => {
            if parse_date_range_strict(trimmed).is_some() {
                return Some(trimmed.to_owned());
            }
        }
        FfiPropertyType::String | FfiPropertyType::Path | FfiPropertyType::EntityMember => {}
    }

    if needs_yaml_quotes(value) {
        serde_json::to_string(value).ok()
    } else {
        Some(value.to_owned())
    }
}

pub fn needs_yaml_quotes(s: &str) -> bool {
    if s.is_empty() || s.starts_with(' ') || s.ends_with(' ') {
        return true;
    }
    if matches!(
        s.to_ascii_lowercase().as_str(),
        "true" | "false" | "null" | "~" | "yes" | "no" | "on" | "off"
    ) {
        return true;
    }
    if s.parse::<i64>().is_ok() || s.parse::<f64>().is_ok() {
        return true;
    }
    if s.chars().any(|c| c == '\t' || c.is_control()) {
        return true;
    }
    if s.starts_with([
        '-', '?', ':', ',', '[', ']', '{', '}', '#', '&', '*', '!', '|', '>', '\'', '"', '%', '@',
        '`',
    ]) || s.contains(": ")
        || s.contains(" #")
    {
        return true;
    }
    false
}

/// Reads the synced workspace property registry from `PROPERTY_SCHEMA_ROOM`.
pub fn read_property_registry(document: &LoroDoc) -> HashMap<String, FfiPropertyType> {
    let deep = document.get_map(PROPERTY_TYPES_MAP).get_deep_value();
    let LoroValue::Map(map) = deep else {
        return HashMap::new();
    };
    let mut out = HashMap::new();
    for (k, v) in map.iter() {
        if let LoroValue::String(wire) = v
            && let Some(ty) = FfiPropertyType::from_wire(wire.as_str())
        {
            let norm = normalize_property_key_str(k);
            if !norm.is_empty() && !is_system_property_key_str(&norm) {
                out.insert(norm, ty);
            }
        }
    }
    out
}

/// Reads the synced workspace property registry as `<normalized_key> -> <wire_type>`.
pub fn read_property_registry_wire(document: &LoroDoc) -> HashMap<String, String> {
    read_property_registry(document)
        .into_iter()
        .map(|(k, ty)| (k, ty.as_wire().to_owned()))
        .collect()
}

/// Updates or removes one entry in `PROPERTY_TYPES_MAP` inside `PROPERTY_SCHEMA_ROOM`.
pub fn set_property_type_in_doc(
    document: &LoroDoc,
    key: &str,
    value_type: Option<FfiPropertyType>,
) -> Result<()> {
    let normalized = normalize_property_key_str(key);
    if normalized.is_empty() {
        bail!("property key cannot be empty");
    }
    if is_system_property_key_str(&normalized) {
        bail!("cannot register a property type for system key '{normalized}'");
    }
    let map = document.get_map(PROPERTY_TYPES_MAP);
    match value_type {
        Some(ty) => {
            map.insert(&normalized, ty.as_wire())?;
        }
        None => {
            map.delete(&normalized)?;
        }
    }
    document.commit();
    Ok(())
}

// MARK: - Syntax helpers

fn parse_boolean(trimmed: &str) -> Option<bool> {
    if trimmed.eq_ignore_ascii_case("true") {
        Some(true)
    } else if trimmed.eq_ignore_ascii_case("false") {
        Some(false)
    } else {
        None
    }
}

fn parse_strict_number(trimmed: &str) -> Option<f64> {
    if trimmed.is_empty() || trimmed.starts_with('+') {
        return None;
    }
    let unsigned = trimmed.strip_prefix('-').unwrap_or(trimmed);
    if unsigned.is_empty() {
        return None;
    }
    // Reject leading-zero multi-digit numbers (e.g. zip codes "01234", phone numbers)
    if unsigned.starts_with('0') && unsigned.len() > 1 && !unsigned.starts_with("0.") {
        return None;
    }
    // Reject non-decimal characters like inf/NaN/hex/whitespace
    if !unsigned.bytes().all(|b| b.is_ascii_digit() || b == b'.') {
        return None;
    }
    let dot_count = unsigned.bytes().filter(|&b| b == b'.').count();
    if dot_count > 1 || unsigned == "." || unsigned.starts_with('.') || unsigned.ends_with('.') {
        return None;
    }
    let parsed = trimmed.parse::<f64>().ok()?;
    if parsed.is_finite() {
        Some(parsed)
    } else {
        None
    }
}

fn is_leap_year(year: i32) -> bool {
    (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
}

fn days_in_month(year: i32, month: u32) -> u32 {
    match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 => {
            if is_leap_year(year) {
                29
            } else {
                28
            }
        }
        _ => 0,
    }
}

pub fn is_valid_iso_date(s: &str) -> bool {
    let b = s.as_bytes();
    if b.len() != 10 || b[4] != b'-' || b[7] != b'-' || !s.is_ascii() {
        return false;
    }
    let Ok(year) = s[0..4].parse::<i32>() else {
        return false;
    };
    let Ok(month) = s[5..7].parse::<u32>() else {
        return false;
    };
    let Ok(day) = s[8..10].parse::<u32>() else {
        return false;
    };
    (1900..=2200).contains(&year)
        && (1..=12).contains(&month)
        && (1..=days_in_month(year, month)).contains(&day)
}

/// Parses `YYYY-MM-DD HH:MM[:SS]` or `YYYY-MM-DDTHH:MM[:SS][Z|±HH:MM]`.
fn parse_iso_datetime(s: &str) -> Option<(String, u8, u8, u8)> {
    if s.len() < 16 {
        return None;
    }
    let date_part = s.get(..10)?;
    if !is_valid_iso_date(date_part) {
        return None;
    }
    let sep = s.as_bytes()[10];
    if sep != b'T' && sep != b't' && sep != b' ' {
        return None;
    }
    let mut time_part = &s[11..];
    // Strip optional trailing timezone (Z, +HH:MM, -HH:MM)
    if let Some(stripped) = time_part
        .strip_suffix('Z')
        .or_else(|| time_part.strip_suffix('z'))
    {
        time_part = stripped;
    } else if let Some(tz_start) = time_part.len().checked_sub(6)
        && let Some(tz) = time_part.get(tz_start..)
    {
        let tz_b = tz.as_bytes();
        if (tz_b[0] == b'+' || tz_b[0] == b'-')
            && tz_b[3] == b':'
            && tz_b[1..3].iter().all(u8::is_ascii_digit)
            && tz_b[4..6].iter().all(u8::is_ascii_digit)
        {
            time_part = &time_part[..tz_start];
        }
    }
    // Strip optional fractional seconds
    if let Some(dot) = time_part.find('.') {
        time_part = &time_part[..dot];
    }
    let (hour, minute, second) = parse_hms(time_part)?;
    Some((date_part.to_owned(), hour, minute, second))
}

fn parse_hms(s: &str) -> Option<(u8, u8, u8)> {
    let parts: Vec<&str> = s.split(':').collect();
    if parts.len() != 2 && parts.len() != 3 {
        return None;
    }
    if parts[0].len() != 2 || parts[1].len() != 2 {
        return None;
    }
    let hour = parts[0].parse::<u8>().ok()?;
    let minute = parts[1].parse::<u8>().ok()?;
    let second = if parts.len() == 3 {
        if parts[2].len() != 2 {
            return None;
        }
        parts[2].parse::<u8>().ok()?
    } else {
        0
    };
    if hour > 23 || minute > 59 || second > 59 {
        return None;
    }
    Some((hour, minute, second))
}

fn parse_date_range_strict(s: &str) -> Option<FfiParsedPropertyValue> {
    let (lhs, rhs) = if let Some((l, r)) = s.split_once("..") {
        (l.trim(), r.trim())
    } else if let Some((l, r)) = s.split_once(" to ") {
        (l.trim(), r.trim())
    } else {
        return None;
    };
    if lhs.is_empty() || rhs.is_empty() {
        return None;
    }

    let (start_date, start_hm) = if let Some((d, h, m, _)) = parse_iso_datetime(lhs) {
        (d, Some((h, m)))
    } else if is_valid_iso_date(lhs) {
        (lhs.to_owned(), None)
    } else {
        return None;
    };

    let (end_date, end_hm) = if let Some((d, h, m, _)) = parse_iso_datetime(rhs) {
        (d, Some((h, m)))
    } else if is_valid_iso_date(rhs) {
        (rhs.to_owned(), None)
    } else if start_hm.is_some()
        && let Some((h, m, _)) = parse_hms(rhs)
    {
        // Same-day shorthand: `2026-12-20 09:00..11:30`
        (start_date.clone(), Some((h, m)))
    } else {
        return None;
    };

    if end_date < start_date {
        return None;
    }
    let has_time = start_hm.is_some() || end_hm.is_some();
    Some(FfiParsedPropertyValue::DateRange {
        start_iso_date: start_date,
        start_hour: start_hm.map(|(h, _)| h),
        start_minute: start_hm.map(|(_, m)| m),
        end_iso_date: end_date,
        end_hour: end_hm.map(|(h, _)| h),
        end_minute: end_hm.map(|(_, m)| m),
        has_time,
        raw: s.to_owned(),
    })
}

/// Supplies the UUID key used by native UI models for a canonical member reference.
#[uniffi::export]
pub fn query_member_uuid(raw: String) -> Option<String> {
    let raw = raw.trim();
    if let Ok(id) = Uuid::parse_str(raw) {
        return Some(id.to_string());
    }
    let npub = crate::nostr_identity::normalize_npub(raw)?;
    let hash = blake3::hash(format!("Spiti workspace member:{npub}").as_bytes());
    let bytes = hash.as_bytes()[..16].try_into().ok()?;
    Some(Uuid::from_bytes(bytes).to_string())
}

/// Parses `[@Label](household-member:<id>)` or bare `household-member:<id>`,
/// accepting both canonical `npub1...` Nostr identities and UUIDs.
pub fn parse_member_reference(s: &str) -> Option<(String, Option<String>)> {
    let parse_id = |raw: &str| -> Option<String> {
        let trimmed = raw.trim();
        if let Some(npub) = crate::nostr_identity::normalize_npub(trimmed) {
            return Some(npub);
        }
        Uuid::parse_str(trimmed).ok().map(|u| u.to_string())
    };
    let trimmed = s.trim();
    if let Some(id_str) = trimmed
        .strip_prefix(MEMBER_REFERENCE_SCHEME)
        .and_then(|reference| reference.strip_prefix(':'))
    {
        let id = parse_id(id_str)?;
        return Some((id, None));
    }
    if let Some(rest) = trimmed.strip_prefix('[')
        && let Some((label_part, link_part)) = rest.split_once("](household-member:")
        && let Some(id_part) = link_part.strip_suffix(')')
    {
        let id = parse_id(id_part)?;
        let label = label_part.trim_start_matches('@').trim();
        let fallback = if label.is_empty() {
            None
        } else {
            Some(label.to_owned())
        };
        return Some((id, fallback));
    }
    None
}

#[derive(uniffi::Record)]
pub struct MemberPropertyChoice {
    pub name: String,
    pub label: String,
    pub reference: String,
}

pub(crate) fn resolve_member_property_choice<'a>(
    candidate: &str,
    choices: &'a [MemberPropertyChoice],
) -> Option<&'a str> {
    let folded = candidate.trim().to_lowercase();
    let mut matching = choices.iter().filter(|choice| {
        choice.name.to_lowercase() == folded || choice.label.to_lowercase() == folded
    });
    let first = matching.next()?;
    matching
        .next()
        .is_none()
        .then_some(first.reference.as_str())
}

#[uniffi::export]
pub fn resolve_member_property_reference(
    candidate: String,
    choices: Vec<MemberPropertyChoice>,
) -> Option<String> {
    resolve_member_property_choice(&candidate, &choices).map(str::to_owned)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn infers_unicode_text_without_splitting_utf8() {
        for value in [
            "123456789éabcdef",
            "abcd-é-xyz",
            "2026-12-20Té12345",
            "2026-12-20T14:30+1é:00",
            "2026-12-20 to 123456789éabcdef",
        ] {
            assert_eq!(infer_property_type_str(value), FfiPropertyType::String);
        }
        assert_eq!(
            infer_property_type_str("2026-12-20T14:30+01:00"),
            FfiPropertyType::Datetime
        );
    }

    #[test]
    fn normalizes_keys_with_nfc_whitespace_and_case() {
        assert_eq!(
            normalize_property_key_str("  Assigned   to "),
            "assigned to"
        );
        assert_eq!(normalize_property_key_str("\u{feff}Due"), "due");
        assert_eq!(normalize_property_key_str("e\u{0301}tat"), "\u{00e9}tat");
        assert_eq!(normalize_property_key_str("assigned_to"), "assigned_to");
        assert_ne!(
            normalize_property_key_str("assigned_to"),
            normalize_property_key_str("Assigned to")
        );
    }

    #[test]
    fn system_keys_exclude_type_and_user_conventions() {
        assert!(is_system_property_key_str("icon"));
        assert!(is_system_property_key_str("archived"));
        assert!(is_system_property_key_str("pinned"));
        assert!(is_system_property_key_str("views"));
        assert!(is_system_property_key_str("created_at"));
        assert!(is_system_property_key_str("Created At"));
        assert!(is_system_property_key_str("mosaico:unanswered-questions"));

        assert!(!is_system_property_key_str("type"));
        assert!(!is_system_property_key_str("due"));
        assert!(!is_system_property_key_str("date"));
        assert!(!is_system_property_key_str("date-range"));
        assert!(!is_system_property_key_str("Assigned to"));
        assert!(!is_system_property_key_str("assigned_to"));
        assert!(!is_system_property_key_str("status"));
    }

    #[test]
    fn infers_types_purely_from_syntax() {
        assert_eq!(infer_property_type_str("2026-12-20"), FfiPropertyType::Date);
        assert_eq!(
            infer_property_type_str("2026-12-20 14:30"),
            FfiPropertyType::Datetime
        );
        assert_eq!(
            infer_property_type_str("2026-12-20T14:30:00Z"),
            FfiPropertyType::Datetime
        );
        assert_eq!(
            infer_property_type_str("2026-12-20..2026-12-22"),
            FfiPropertyType::DateRange
        );
        assert_eq!(
            infer_property_type_str("2026-12-20 09:00..11:30"),
            FfiPropertyType::DateRange
        );
        assert_eq!(infer_property_type_str("true"), FfiPropertyType::Boolean);
        assert_eq!(infer_property_type_str("FALSE"), FfiPropertyType::Boolean);
        assert_eq!(infer_property_type_str("42"), FfiPropertyType::Number);
        assert_eq!(infer_property_type_str("-3.14"), FfiPropertyType::Number);
        assert_eq!(infer_property_type_str("01234"), FfiPropertyType::String);
        assert_eq!(
            infer_property_type_str("+15551234567"),
            FfiPropertyType::String
        );
        assert_eq!(
            infer_property_type_str(
                "[@Pablo](household-member:11111111-2222-3333-4444-555555555555)"
            ),
            FfiPropertyType::EntityMember
        );
        assert_eq!(
            infer_property_type_str("household-member:11111111-2222-3333-4444-555555555555"),
            FfiPropertyType::EntityMember
        );
        assert_eq!(
            infer_property_type_str("next Tuesday"),
            FfiPropertyType::String
        );
    }

    #[test]
    fn tolerant_parse_returns_mismatch_without_loss() {
        assert_eq!(
            parse_property_value_str("next Tuesday", FfiPropertyType::Date),
            FfiParsedPropertyValue::Mismatch {
                raw: "next Tuesday".to_owned()
            }
        );
        assert_eq!(
            parse_property_value_str(
                "[@Pablo](household-member:11111111-2222-3333-4444-555555555555)",
                FfiPropertyType::EntityMember
            ),
            FfiParsedPropertyValue::EntityMember {
                member_id: "11111111-2222-3333-4444-555555555555".to_owned(),
                fallback_label: Some("Pablo".to_owned()),
            }
        );
    }

    #[test]
    fn yaml_scalar_round_trips_unquoted_and_quoted() {
        assert_eq!(
            format_property_yaml_scalar_str("2026-12-20", FfiPropertyType::Date).as_deref(),
            Some("2026-12-20")
        );
        assert_eq!(
            format_property_yaml_scalar_str("true", FfiPropertyType::Boolean).as_deref(),
            Some("true")
        );
        assert_eq!(
            format_property_yaml_scalar_str("true", FfiPropertyType::String).as_deref(),
            Some("\"true\"")
        );
        assert_eq!(
            format_property_yaml_scalar_str(
                "[@Pablo](household-member:11111111-2222-3333-4444-555555555555)",
                FfiPropertyType::EntityMember
            )
            .as_deref(),
            Some("\"[@Pablo](household-member:11111111-2222-3333-4444-555555555555)\"")
        );
    }

    #[test]
    fn crdt_property_registry_rejects_system_keys_and_merges() {
        let doc = LoroDoc::new();
        assert!(
            set_property_type_in_doc(&doc, "archived", Some(FfiPropertyType::Boolean)).is_err()
        );
        set_property_type_in_doc(&doc, "Inspection Day", Some(FfiPropertyType::Date)).unwrap();
        set_property_type_in_doc(&doc, "Reviewer", Some(FfiPropertyType::EntityMember)).unwrap();
        let reg = read_property_registry(&doc);
        assert_eq!(reg.get("inspection day"), Some(&FfiPropertyType::Date));
        assert_eq!(reg.get("reviewer"), Some(&FfiPropertyType::EntityMember));
        set_property_type_in_doc(&doc, "Inspection Day", None).unwrap();
        assert!(!read_property_registry(&doc).contains_key("inspection day"));
    }
}

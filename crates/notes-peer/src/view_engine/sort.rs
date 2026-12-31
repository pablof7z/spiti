//! Canonical SortSpec codec, typed SortValue comparison, natural collation, and ItemSorter.

use std::{cmp::Ordering, collections::HashMap};

use chrono::TimeZone;
use chrono_tz::Tz;
use serde_json::{Map, Value};

use crate::{
    property_schema::{
        FfiParsedPropertyValue, FfiPropertyType, PropertyObservation, infer_property_type_str,
        normalize_property_key_str, parse_property_value_str,
    },
    view_engine::ViewEngineError,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum SortDirection {
    Asc,
    Desc,
}

impl SortDirection {
    pub fn from_wire(raw: &str) -> Result<Self, ViewEngineError> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "asc" | "ascending" => Ok(Self::Asc),
            "desc" | "descending" => Ok(Self::Desc),
            _ => Err(ViewEngineError::invalid(format!(
                "Unknown sort direction '{raw}'. Use ascending or descending."
            ))),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum SortKey {
    Title,
    CreatedAt,
    UpdatedAt,
    LastPresence,
    MatchingCount,
    Property(String),
}

impl SortKey {
    pub fn wire_key(&self) -> String {
        match self {
            Self::Title => "title".to_owned(),
            Self::CreatedAt => "createdAt".to_owned(),
            Self::UpdatedAt => "updatedAt".to_owned(),
            Self::LastPresence => "lastPresence".to_owned(),
            Self::MatchingCount => "matchingCount".to_owned(),
            Self::Property(key) => format!("property:{}", normalize_property_key_str(key)),
        }
    }

    pub fn from_wire(raw: &str, strict: bool) -> Option<Self> {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return None;
        }
        let lower = trimmed.to_ascii_lowercase();
        if lower.starts_with("property:") {
            let prop_key = trimmed["property:".len()..].trim();
            if prop_key.is_empty() {
                return None;
            }
            return Some(Self::Property(normalize_property_key_str(prop_key)));
        }
        if strict {
            return match trimmed {
                "title" => Some(Self::Title),
                "createdAt" => Some(Self::CreatedAt),
                "updatedAt" => Some(Self::UpdatedAt),
                "lastPresence" => Some(Self::LastPresence),
                "matchingCount" => Some(Self::MatchingCount),
                _ => None,
            };
        }
        match lower.as_str() {
            "alphabetical" | "title" | "name" => Some(Self::Title),
            "created_at" | "createdat" | "created" => Some(Self::CreatedAt),
            "updated_at" | "updatedat" | "updated" | "modified" | "changed" => {
                Some(Self::UpdatedAt)
            }
            "last_presence" | "lastpresence" | "presence_at" => Some(Self::LastPresence),
            "matching_count" | "matchingcount" => Some(Self::MatchingCount),
            _ => None,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct SortClause {
    pub key: SortKey,
    pub direction: SortDirection,
}

impl SortClause {
    pub fn from_wire_token(raw: &str, strict: bool) -> Result<Self, ViewEngineError> {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return Err(ViewEngineError::invalid(format!(
                "Unknown sort '{raw}'. Use updatedAt, createdAt, title, lastPresence, matchingCount, or property:<key>."
            )));
        }
        let (direction, key_part) = if let Some(rest) = trimmed.strip_prefix('-') {
            (SortDirection::Desc, rest)
        } else {
            (SortDirection::Asc, trimmed)
        };
        let key = SortKey::from_wire(key_part, strict).ok_or_else(|| {
            ViewEngineError::invalid(format!(
                "Unknown sort '{raw}'. Use updatedAt, createdAt, title, lastPresence, matchingCount, or property:<key>."
            ))
        })?;
        Ok(Self { key, direction })
    }

    pub fn wire_token(&self) -> String {
        let prefix = if self.direction == SortDirection::Desc {
            "-"
        } else {
            ""
        };
        format!("{prefix}{}", self.key.wire_key())
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct SortSpec {
    pub clauses: Vec<SortClause>,
    pub limit: Option<u32>,
}

impl SortSpec {
    pub fn default_recent() -> Self {
        Self {
            clauses: vec![SortClause {
                key: SortKey::UpdatedAt,
                direction: SortDirection::Desc,
            }],
            limit: None,
        }
    }

    pub fn default_title() -> Self {
        Self {
            clauses: vec![SortClause {
                key: SortKey::Title,
                direction: SortDirection::Asc,
            }],
            limit: None,
        }
    }

    pub fn new(clauses: Vec<SortClause>, limit: Option<u32>) -> Self {
        let clauses = if clauses.is_empty() {
            vec![SortClause {
                key: SortKey::Title,
                direction: SortDirection::Asc,
            }]
        } else {
            clauses
        };
        Self { clauses, limit }
    }

    pub fn with_limit(mut self, limit: Option<u32>) -> Self {
        self.limit = limit.map(|l| l.max(1));
        self
    }

    pub fn parse_raw(raw: &str, strict: bool) -> Result<Self, ViewEngineError> {
        let trimmed = raw.trim();
        if trimmed.starts_with('{') || trimmed.starts_with('[') {
            let val: Value = serde_json::from_str(trimmed)
                .map_err(|err| ViewEngineError::invalid(format!("Invalid sort spec: {err}")))?;
            return parse_sort_spec_json(&val, strict);
        }
        let clause = SortClause::from_wire_token(trimmed, strict)?;
        Ok(Self {
            clauses: vec![clause],
            limit: None,
        })
    }
}

pub fn validated_limit(limit: Option<i64>) -> Result<Option<u32>, ViewEngineError> {
    match limit {
        None => Ok(None),
        Some(v) if v <= 0 => Err(ViewEngineError::invalid(
            "Sort limit must be greater than 0.",
        )),
        Some(v) => u32::try_from(v)
            .map(Some)
            .map_err(|_| ViewEngineError::invalid("Sort limit is out of range.")),
    }
}

pub fn parse_sort_spec_json(value: &Value, strict: bool) -> Result<SortSpec, ViewEngineError> {
    if let Some(token) = value.as_str() {
        let clause = SortClause::from_wire_token(token, strict)?;
        return Ok(SortSpec {
            clauses: vec![clause],
            limit: None,
        });
    }
    if let Some(arr) = value.as_array() {
        if arr.is_empty() {
            return Err(ViewEngineError::invalid(
                "Sort array must contain at least one sort clause.",
            ));
        }
        let mut clauses = Vec::with_capacity(arr.len());
        for item in arr {
            let token = item.as_str().ok_or_else(|| {
                ViewEngineError::invalid(
                    "Expected a sort clause string such as -updatedAt or -property:priority.",
                )
            })?;
            clauses.push(SortClause::from_wire_token(token, strict)?);
        }
        return Ok(SortSpec {
            clauses,
            limit: None,
        });
    }
    if let Some(obj) = value.as_object()
        && let Some(by_val) = obj.get("by")
    {
        if strict {
            for key in obj.keys() {
                if key != "by" && key != "limit" {
                    return Err(ViewEngineError::invalid(format!(
                        "Unknown sort option '{key}'. Use by or limit."
                    )));
                }
            }
        }
        let clauses = if let Some(single) = by_val.as_str() {
            vec![SortClause::from_wire_token(single, strict)?]
        } else if let Some(arr) = by_val.as_array() {
            if arr.is_empty() {
                return Err(ViewEngineError::invalid(
                    "Sort array must contain at least one sort clause.",
                ));
            }
            let mut out = Vec::with_capacity(arr.len());
            for item in arr {
                let token = item.as_str().ok_or_else(|| {
                    ViewEngineError::invalid(
                        "Expected 'by' to be a sort string or array of sort clauses.",
                    )
                })?;
                out.push(SortClause::from_wire_token(token, strict)?);
            }
            out
        } else {
            return Err(ViewEngineError::invalid(
                "Expected 'by' to be a sort string or array of sort clauses.",
            ));
        };
        let limit = match obj.get("limit") {
            None | Some(Value::Null) => None,
            Some(v) => {
                let n = v.as_i64().ok_or_else(|| {
                    ViewEngineError::invalid("Sort limit must be a positive integer.")
                })?;
                validated_limit(Some(n))?
            }
        };
        return Ok(SortSpec { clauses, limit });
    }
    Err(ViewEngineError::invalid(
        "Expected a sort string such as -updatedAt, an array of sort clauses, or {\"by\": ..., \"limit\": ...}.",
    ))
}

pub fn serialize_sort_spec_json(spec: &SortSpec) -> Value {
    let by = if spec.clauses.len() == 1 {
        Value::String(spec.clauses[0].wire_token())
    } else {
        Value::Array(
            spec.clauses
                .iter()
                .map(|c| Value::String(c.wire_token()))
                .collect(),
        )
    };
    if let Some(limit) = spec.limit {
        let mut map = Map::new();
        map.insert("by".to_owned(), by);
        map.insert("limit".to_owned(), Value::from(limit));
        Value::Object(map)
    } else {
        by
    }
}

// MARK: - Typed SortValue & Natural Collation

#[derive(Clone, Debug, PartialEq)]
pub enum SortValue {
    Date(i64),
    Number(f64),
    Boolean(bool),
    Str(String),
    Missing,
}

impl SortValue {
    fn type_rank(&self) -> u8 {
        match self {
            Self::Date(_) => 0,
            Self::Number(_) => 1,
            Self::Boolean(_) => 2,
            Self::Str(_) => 3,
            Self::Missing => 4,
        }
    }

    pub fn parse_property(
        raw: &str,
        prop_type: Option<FfiPropertyType>,
        member_display_names: &HashMap<String, String>,
        tz: Tz,
    ) -> Self {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return Self::Missing;
        }
        let resolved = prop_type.unwrap_or_else(|| infer_property_type_str(trimmed));
        match parse_property_value_str(trimmed, resolved) {
            FfiParsedPropertyValue::Date { iso_date } => {
                if let Some(ms) = parse_iso_date_to_ms(&iso_date, tz) {
                    Self::Date(ms)
                } else {
                    Self::Str(trimmed.to_owned())
                }
            }
            FfiParsedPropertyValue::Datetime {
                iso_date,
                hour,
                minute,
                second,
                ..
            } => {
                if let Some(ms) = parse_iso_datetime_to_ms(&iso_date, hour, minute, second, tz) {
                    Self::Date(ms)
                } else {
                    Self::Str(trimmed.to_owned())
                }
            }
            FfiParsedPropertyValue::DateRange {
                start_iso_date,
                start_hour,
                start_minute,
                ..
            } => {
                let h = start_hour.unwrap_or(0);
                let m = start_minute.unwrap_or(0);
                if let Some(ms) = parse_iso_datetime_to_ms(&start_iso_date, h, m, 0, tz) {
                    Self::Date(ms)
                } else {
                    Self::Str(trimmed.to_owned())
                }
            }
            FfiParsedPropertyValue::Number { value, .. } => {
                if value.is_finite() {
                    Self::Number(value)
                } else {
                    Self::Str(trimmed.to_owned())
                }
            }
            FfiParsedPropertyValue::Boolean { value } => Self::Boolean(value),
            FfiParsedPropertyValue::EntityMember {
                member_id,
                fallback_label,
            } => {
                if let Some(name) = member_display_names
                    .get(&member_id)
                    .or_else(|| member_display_names.get(&member_id.to_ascii_lowercase()))
                {
                    Self::Str(name.clone())
                } else {
                    Self::Str(fallback_label.unwrap_or(member_id))
                }
            }
            FfiParsedPropertyValue::Path { path } => Self::Str(path),
            FfiParsedPropertyValue::Text { value } => Self::Str(value),
            FfiParsedPropertyValue::Mismatch { raw } => Self::Str(raw),
        }
    }

    pub fn compare(&self, other: &Self, direction: SortDirection) -> Ordering {
        match (self, other) {
            (Self::Missing, Self::Missing) => Ordering::Equal,
            (Self::Missing, _) => Ordering::Greater,
            (_, Self::Missing) => Ordering::Less,
            (Self::Date(a), Self::Date(b)) => apply_dir(a.cmp(b), direction),
            (Self::Number(a), Self::Number(b)) => apply_dir(a.total_cmp(b), direction),
            (Self::Boolean(a), Self::Boolean(b)) => apply_dir(a.cmp(b), direction),
            (Self::Str(a), Self::Str(b)) => apply_dir(natural_cmp(a, b), direction),
            _ => self.type_rank().cmp(&other.type_rank()),
        }
    }
}

fn apply_dir(ord: Ordering, dir: SortDirection) -> Ordering {
    match dir {
        SortDirection::Asc => ord,
        SortDirection::Desc => ord.reverse(),
    }
}

pub fn parse_iso_date_to_ms(iso_date: &str, tz: Tz) -> Option<i64> {
    parse_iso_datetime_to_ms(iso_date, 0, 0, 0, tz)
}

pub fn parse_iso_datetime_to_ms(
    iso_date: &str,
    hour: u8,
    minute: u8,
    second: u8,
    tz: Tz,
) -> Option<i64> {
    let date = chrono::NaiveDate::parse_from_str(iso_date, "%Y-%m-%d").ok()?;
    let naive = date.and_hms_opt(u32::from(hour), u32::from(minute), u32::from(second))?;
    let dt = tz
        .from_local_datetime(&naive)
        .earliest()
        .or_else(|| tz.from_local_datetime(&naive).latest())?;
    Some(dt.timestamp_millis())
}

/// Natural case-insensitive comparison matching macOS/iOS `localizedStandardCompare`
/// for ASCII/Unicode strings with embedded integer runs (e.g. `item 2` < `item 10`).
pub fn natural_cmp(a: &str, b: &str) -> Ordering {
    let mut ai = a.chars().peekable();
    let mut bi = b.chars().peekable();

    while ai.peek().is_some() && bi.peek().is_some() {
        let ac = *ai.peek().unwrap();
        let bc = *bi.peek().unwrap();
        if ac.is_ascii_digit() && bc.is_ascii_digit() {
            let mut a_num = String::new();
            while let Some(&c) = ai.peek() {
                if c.is_ascii_digit() {
                    a_num.push(c);
                    ai.next();
                } else {
                    break;
                }
            }
            let mut b_num = String::new();
            while let Some(&c) = bi.peek() {
                if c.is_ascii_digit() {
                    b_num.push(c);
                    bi.next();
                } else {
                    break;
                }
            }
            let a_trim = a_num.trim_start_matches('0');
            let b_trim = b_num.trim_start_matches('0');
            let ord = a_trim
                .len()
                .cmp(&b_trim.len())
                .then_with(|| a_trim.cmp(b_trim));
            if ord != Ordering::Equal {
                return ord;
            }
            // Equal numeric value: shorter leading-zero run sorts first.
            let len_ord = a_num.len().cmp(&b_num.len());
            if len_ord != Ordering::Equal {
                return len_ord;
            }
        } else {
            let ca = ai.next().unwrap();
            let cb = bi.next().unwrap();
            let la = ca.to_lowercase();
            let lb = cb.to_lowercase();
            let ord = la.cmp(lb);
            if ord != Ordering::Equal {
                return ord;
            }
        }
    }
    match (ai.peek(), bi.peek()) {
        (None, None) => Ordering::Equal,
        (None, Some(_)) => Ordering::Less,
        (Some(_), None) => Ordering::Greater,
        _ => unreachable!(),
    }
}

pub struct SortableProjection<'a> {
    pub title: &'a str,
    pub canonical_path: &'a str,
    pub created_at_ms: Option<i64>,
    pub updated_at_ms: Option<i64>,
    pub last_presence_ms: Option<i64>,
    pub matching_count: Option<u32>,
    pub resolved_properties: Option<&'a HashMap<String, PropertyObservation>>,
    pub member_display_names: &'a HashMap<String, String>,
}

impl<'a> SortableProjection<'a> {
    pub fn value_for(&self, key: &SortKey, tz: Tz) -> SortValue {
        match key {
            SortKey::Title => {
                let trimmed = self.title.trim();
                if trimmed.is_empty() {
                    SortValue::Missing
                } else {
                    SortValue::Str(trimmed.to_owned())
                }
            }
            SortKey::CreatedAt => self
                .created_at_ms
                .map(SortValue::Date)
                .unwrap_or(SortValue::Missing),
            SortKey::UpdatedAt => self
                .updated_at_ms
                .map(SortValue::Date)
                .unwrap_or(SortValue::Missing),
            SortKey::LastPresence => self
                .last_presence_ms
                .map(SortValue::Date)
                .unwrap_or(SortValue::Missing),
            SortKey::MatchingCount => self
                .matching_count
                .map(|c| SortValue::Number(f64::from(c)))
                .unwrap_or(SortValue::Missing),
            SortKey::Property(raw_key) => {
                let canonical = normalize_property_key_str(raw_key);
                let Some(obs) = self.resolved_properties.and_then(|m| m.get(&canonical)) else {
                    return SortValue::Missing;
                };
                SortValue::parse_property(
                    &obs.raw,
                    Some(obs.property_type),
                    self.member_display_names,
                    tz,
                )
            }
        }
    }
}

/// Decorate-Sort-Undecorate returning sorted indices (respecting `spec.limit`).
pub fn sort_indices<'a>(items: &[SortableProjection<'a>], spec: &SortSpec, tz: Tz) -> Vec<u32> {
    if let Some(0) = spec.limit {
        return Vec::new();
    }
    if items.len() <= 1 {
        let count = spec
            .limit
            .map_or(items.len(), |l| items.len().min(l as usize));
        return (0..count as u32).collect();
    }
    struct Decorated<'a> {
        index: u32,
        values: Vec<SortValue>,
        title: &'a str,
        canonical_path: &'a str,
    }
    let mut decorated: Vec<Decorated<'a>> = items
        .iter()
        .enumerate()
        .map(|(i, proj)| Decorated {
            index: i as u32,
            values: spec
                .clauses
                .iter()
                .map(|c| proj.value_for(&c.key, tz))
                .collect(),
            title: proj.title,
            canonical_path: proj.canonical_path,
        })
        .collect();

    decorated.sort_by(|lhs, rhs| {
        for (idx, clause) in spec.clauses.iter().enumerate() {
            let ord = lhs.values[idx].compare(&rhs.values[idx], clause.direction);
            if ord != Ordering::Equal {
                return ord;
            }
        }
        let title_ord = natural_cmp(lhs.title, rhs.title);
        if title_ord != Ordering::Equal {
            return title_ord;
        }
        lhs.canonical_path
            .to_lowercase()
            .cmp(&rhs.canonical_path.to_lowercase())
    });

    let take_len = spec
        .limit
        .map_or(decorated.len(), |l| decorated.len().min(l as usize));
    decorated
        .into_iter()
        .take(take_len)
        .map(|d| d.index)
        .collect()
}

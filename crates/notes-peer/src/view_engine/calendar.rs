//! Temporal property extraction (`date`, `datetime`, `date_range`) with IANA timezone math.

use std::collections::{HashMap, HashSet};

use chrono_tz::Tz;

use crate::{
    markdown::DocumentKind,
    property_schema::{
        FfiParsedPropertyValue, FfiPropertyType, infer_property_type_str,
        normalize_property_key_str, parse_property_value_str,
    },
    view_engine::sort::{parse_iso_date_to_ms, parse_iso_datetime_to_ms},
};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ExtractedCalendarItem {
    pub id: String,
    pub page_path: String,
    pub logical_path: String,
    pub title: String,
    pub icon: Option<String>,
    pub document_kind: DocumentKind,
    pub directory_label: Option<String>,
    pub updated_at_ms: i64,
    pub property_key: String,
    pub property_type: FfiPropertyType,
    pub start_ms: i64,
    pub end_ms: i64,
    pub is_all_day: bool,
    pub effective_tags: HashSet<String>,
    pub mentioned_member_ids: HashSet<String>,
    pub frontmatter_properties: HashMap<String, String>,
}

pub struct CalendarExtractionNote<'a> {
    pub storage_path: &'a str,
    pub logical_path: &'a str,
    pub title: &'a str,
    pub icon: Option<&'a str>,
    pub document_kind: DocumentKind,
    pub directory_label: Option<&'a str>,
    pub updated_at_ms: i64,
    pub authored_properties: &'a [(String, String)],
    pub effective_tags: &'a HashSet<String>,
    pub mentioned_member_ids: &'a HashSet<String>,
    pub frontmatter_properties: &'a HashMap<String, String>,
}

pub fn extract_calendar_items(
    note: &CalendarExtractionNote<'_>,
    property_types: &HashMap<String, FfiPropertyType>,
    tz: Tz,
) -> Vec<ExtractedCalendarItem> {
    let mut items = Vec::new();
    for (raw_key, raw_value) in note.authored_properties {
        let norm_key = normalize_property_key_str(raw_key);
        if norm_key.is_empty() {
            continue;
        }
        let prop_type = property_types
            .get(&norm_key)
            .copied()
            .unwrap_or_else(|| infer_property_type_str(raw_value));
        if !matches!(
            prop_type,
            FfiPropertyType::Date | FfiPropertyType::Datetime | FfiPropertyType::DateRange
        ) {
            continue;
        }
        let (start_ms, end_ms, is_all_day) = match parse_property_value_str(raw_value, prop_type) {
            FfiParsedPropertyValue::Date { iso_date } => {
                let Some(day_ms) = parse_iso_date_to_ms(&iso_date, tz) else {
                    continue;
                };
                (day_ms, day_ms, true)
            }
            FfiParsedPropertyValue::Datetime {
                iso_date,
                hour,
                minute,
                second,
                ..
            } => {
                let Some(start) = parse_iso_datetime_to_ms(&iso_date, hour, minute, second, tz)
                else {
                    continue;
                };
                (start, start + 30 * 60 * 1000, false)
            }
            FfiParsedPropertyValue::DateRange {
                start_iso_date,
                start_hour,
                start_minute,
                end_iso_date,
                end_hour,
                end_minute,
                has_time,
                ..
            } => {
                let Some(start) = parse_iso_datetime_to_ms(
                    &start_iso_date,
                    start_hour.unwrap_or(0),
                    start_minute.unwrap_or(0),
                    0,
                    tz,
                ) else {
                    continue;
                };
                let Some(end) = parse_iso_datetime_to_ms(
                    &end_iso_date,
                    end_hour.unwrap_or(0),
                    end_minute.unwrap_or(0),
                    0,
                    tz,
                ) else {
                    continue;
                };
                (start, end, !has_time)
            }
            _ => continue,
        };

        items.push(ExtractedCalendarItem {
            id: format!("{}#{norm_key}", note.storage_path),
            page_path: note.storage_path.to_owned(),
            logical_path: note.logical_path.to_owned(),
            title: note.title.to_owned(),
            icon: note.icon.map(str::to_owned),
            document_kind: note.document_kind,
            directory_label: note.directory_label.map(str::to_owned),
            updated_at_ms: note.updated_at_ms,
            property_key: raw_key.clone(),
            property_type: prop_type,
            start_ms,
            end_ms,
            is_all_day,
            effective_tags: note.effective_tags.clone(),
            mentioned_member_ids: note.mentioned_member_ids.clone(),
            frontmatter_properties: note.frontmatter_properties.clone(),
        });
    }
    items
}

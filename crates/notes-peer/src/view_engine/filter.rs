//! Filter AST, strict/lenient JSON codec, relative path binding, and operand validation.

use std::collections::{HashMap, HashSet};

use serde_json::{Map, Value};

use crate::{
    logical_path::{LogicalPath, is_explicit_relative_path},
    property_schema::{
        FfiParsedPropertyValue, FfiPropertyType, normalize_property_key_str,
        parse_property_value_str,
    },
    view_engine::ViewEngineError,
};

pub const CURRENT_USER_TOKEN: &str = "current_user";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum FilterMatchMode {
    All,
    Any,
}

impl FilterMatchMode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::All => "all",
            Self::Any => "any",
        }
    }

    pub fn from_wire(s: &str) -> Option<Self> {
        match s {
            "all" => Some(Self::All),
            "any" => Some(Self::Any),
            _ => None,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum FilterField {
    Type,
    Status,
    Mentions,
    Path,
    Tags,
    CreatedAt,
    UpdatedAt,
    Presence,
    LastPresence,
    Text,
    Property(String),
}

impl FilterField {
    pub fn wire_name(&self) -> String {
        match self {
            Self::Type => "type".to_owned(),
            Self::Status => "status".to_owned(),
            Self::Mentions => "mentions".to_owned(),
            Self::Path => "path".to_owned(),
            Self::Tags => "tags".to_owned(),
            Self::CreatedAt => "created_at".to_owned(),
            Self::UpdatedAt => "updated_at".to_owned(),
            Self::Presence => "presence".to_owned(),
            Self::LastPresence => "last_presence".to_owned(),
            Self::Text => "text".to_owned(),
            Self::Property(key) => format!("property:{key}"),
        }
    }

    pub fn from_wire(raw: &str) -> Result<Self, ViewEngineError> {
        let lower = raw.to_ascii_lowercase();
        match lower.as_str() {
            "type" => Ok(Self::Type),
            "status" => Ok(Self::Status),
            "mentions" => Ok(Self::Mentions),
            "path" => Ok(Self::Path),
            "tags" => Ok(Self::Tags),
            "created_at" | "createdat" => Ok(Self::CreatedAt),
            "updated_at" | "updatedat" => Ok(Self::UpdatedAt),
            "presence" | "active_presence" => Ok(Self::Presence),
            "last_presence" | "lastpresence" | "presence_at" => Ok(Self::LastPresence),
            "text" => Ok(Self::Text),
            _ => {
                if lower.starts_with("property:") {
                    let name = &raw["property:".len()..];
                    if name.is_empty() {
                        return Err(ViewEngineError::invalid(format!(
                            "Unknown field '{raw}'. Use property:Name for a frontmatter property."
                        )));
                    }
                    Ok(Self::Property(name.to_owned()))
                } else {
                    Err(ViewEngineError::invalid(format!(
                        "Unknown field '{raw}'. Use property:Name for a frontmatter property."
                    )))
                }
            }
        }
    }

    pub fn is_date_field(&self) -> bool {
        matches!(self, Self::CreatedAt | Self::UpdatedAt | Self::LastPresence)
    }

    pub fn is_property_field(&self) -> bool {
        matches!(self, Self::Property(_))
    }

    pub fn allowed_operators(&self) -> &'static [FilterOperator] {
        use FilterOperator::*;
        const DATE_OPS: &[FilterOperator] = &[
            LessThanOrEqual,
            LessThan,
            GreaterThanOrEqual,
            GreaterThan,
            Equals,
            NotEquals,
            Exists,
            IsEmpty,
        ];
        const CHOICE_OPS: &[FilterOperator] = &[Equals, NotEquals, InList, NotInList];
        const MENTION_OPS: &[FilterOperator] =
            &[InList, NotInList, Equals, NotEquals, IsEmpty, Exists];
        const PROPERTY_OPS: &[FilterOperator] = &[
            Equals,
            NotEquals,
            InList,
            NotInList,
            Contains,
            StartsWith,
            LessThan,
            LessThanOrEqual,
            GreaterThan,
            GreaterThanOrEqual,
            Exists,
            IsEmpty,
        ];
        match self {
            Self::Type | Self::Status => CHOICE_OPS,
            Self::Mentions => MENTION_OPS,
            Self::Path => &[InList, NotInList, StartsWith, Equals, NotEquals],
            Self::Tags => &[InList, NotInList, IsEmpty, Exists],
            Self::CreatedAt | Self::UpdatedAt | Self::LastPresence => DATE_OPS,
            Self::Presence => &[Exists, IsEmpty],
            Self::Text => &[Contains, NotEquals],
            Self::Property(_) => PROPERTY_OPS,
        }
    }

    pub fn allowed_operators_for_property_type(
        property_type: FfiPropertyType,
    ) -> &'static [FilterOperator] {
        use FilterOperator::*;
        match property_type {
            FfiPropertyType::Date | FfiPropertyType::Datetime | FfiPropertyType::DateRange => &[
                LessThanOrEqual,
                LessThan,
                GreaterThanOrEqual,
                GreaterThan,
                Equals,
                NotEquals,
                Exists,
                IsEmpty,
            ],
            FfiPropertyType::EntityMember => {
                &[InList, NotInList, Equals, NotEquals, IsEmpty, Exists]
            }
            FfiPropertyType::Boolean => &[Equals, NotEquals, InList, NotInList, Exists, IsEmpty],
            FfiPropertyType::Number => &[
                Equals,
                NotEquals,
                InList,
                NotInList,
                LessThan,
                LessThanOrEqual,
                GreaterThan,
                GreaterThanOrEqual,
                Exists,
                IsEmpty,
            ],
            FfiPropertyType::Path => &[
                InList, NotInList, StartsWith, Equals, NotEquals, Exists, IsEmpty,
            ],
            FfiPropertyType::String => &[
                Equals, NotEquals, InList, NotInList, Contains, StartsWith, Exists, IsEmpty,
            ],
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum FilterOperator {
    Equals,
    NotEquals,
    InList,
    NotInList,
    StartsWith,
    Contains,
    LessThan,
    LessThanOrEqual,
    GreaterThan,
    GreaterThanOrEqual,
    Exists,
    IsEmpty,
}

impl FilterOperator {
    pub fn from_wire(symbol: &str) -> Option<Self> {
        match symbol {
            "=" | "equals" => Some(Self::Equals),
            "!=" | "notEquals" => Some(Self::NotEquals),
            "in" | "inList" => Some(Self::InList),
            "not in" | "notInList" => Some(Self::NotInList),
            "under" | "startsWith" => Some(Self::StartsWith),
            "contains" => Some(Self::Contains),
            "<" | "lessThan" => Some(Self::LessThan),
            "<=" | "lessThanOrEqual" => Some(Self::LessThanOrEqual),
            ">" | "greaterThan" => Some(Self::GreaterThan),
            ">=" | "greaterThanOrEqual" => Some(Self::GreaterThanOrEqual),
            "exists" => Some(Self::Exists),
            "empty" | "isEmpty" => Some(Self::IsEmpty),
            _ => None,
        }
    }

    pub fn wire_symbol(self) -> &'static str {
        match self {
            Self::Equals => "=",
            Self::NotEquals => "!=",
            Self::InList => "in",
            Self::NotInList => "not in",
            Self::StartsWith => "under",
            Self::Contains => "contains",
            Self::LessThan => "<",
            Self::LessThanOrEqual => "<=",
            Self::GreaterThan => ">",
            Self::GreaterThanOrEqual => ">=",
            Self::Exists => "exists",
            Self::IsEmpty => "empty",
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::Equals => "is",
            Self::NotEquals => "is not",
            Self::InList => "is any of",
            Self::NotInList => "is none of",
            Self::StartsWith => "starts with",
            Self::Contains => "contains",
            Self::LessThan => "before",
            Self::LessThanOrEqual => "on or before",
            Self::GreaterThan => "after",
            Self::GreaterThanOrEqual => "on or after",
            Self::Exists => "is set",
            Self::IsEmpty => "is empty",
        }
    }

    pub fn requires_value(self) -> bool {
        !matches!(self, Self::Exists | Self::IsEmpty)
    }

    pub fn is_membership(self) -> bool {
        matches!(self, Self::InList | Self::NotInList)
    }

    pub fn is_comparison(self) -> bool {
        matches!(
            self,
            Self::LessThan | Self::LessThanOrEqual | Self::GreaterThan | Self::GreaterThanOrEqual
        )
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum RelativeDateUnit {
    Minutes,
    Hours,
    Days,
    Weeks,
    Months,
}

impl RelativeDateUnit {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Minutes => "minutes",
            Self::Hours => "hours",
            Self::Days => "days",
            Self::Weeks => "weeks",
            Self::Months => "months",
        }
    }

    pub fn from_wire(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "minutes" => Some(Self::Minutes),
            "hours" => Some(Self::Hours),
            "days" => Some(Self::Days),
            "weeks" => Some(Self::Weeks),
            "months" => Some(Self::Months),
            _ => None,
        }
    }

    pub fn is_sub_day(self) -> bool {
        matches!(self, Self::Minutes | Self::Hours)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum RelativeDateDirection {
    Ago,
    FromNow,
}

impl RelativeDateDirection {
    pub fn wire_value(self) -> &'static str {
        match self {
            Self::Ago => "ago",
            Self::FromNow => "in the future",
        }
    }

    pub fn from_wire(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "ago" => Some(Self::Ago),
            "in the future" | "from now" => Some(Self::FromNow),
            _ => None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum RelativeWindowDirection {
    Past,
    Next,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct RelativeDateWindow {
    pub direction: RelativeWindowDirection,
    pub days: u32,
}

impl RelativeDateWindow {
    pub fn bounds(self) -> (i64, i64) {
        let d = i64::from(self.days);
        match self.direction {
            RelativeWindowDirection::Past => (-d, 0),
            RelativeWindowDirection::Next => (0, d),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum DateFilterPreset {
    Overdue,
    Today,
    Next7Days,
    Past7Days,
    HasDate,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DatePresetCanonicalSpec {
    Presence(FilterOperator),
    RelativeDayComparison {
        op: FilterOperator,
        offset_days: i32,
        includes_missing: bool,
    },
    Window {
        window: RelativeDateWindow,
        negated: bool,
    },
}

impl DateFilterPreset {
    pub fn from_wire(raw: &str) -> Option<Self> {
        match raw {
            "overdue" => Some(Self::Overdue),
            "today" => Some(Self::Today),
            "next7Days" => Some(Self::Next7Days),
            "past7Days" => Some(Self::Past7Days),
            "hasDate" => Some(Self::HasDate),
            _ => None,
        }
    }

    pub fn canonical_spec(self, negated: bool) -> DatePresetCanonicalSpec {
        match self {
            Self::HasDate => DatePresetCanonicalSpec::Presence(if negated {
                FilterOperator::IsEmpty
            } else {
                FilterOperator::Exists
            }),
            Self::Today => DatePresetCanonicalSpec::RelativeDayComparison {
                op: if negated {
                    FilterOperator::NotEquals
                } else {
                    FilterOperator::Equals
                },
                offset_days: 0,
                includes_missing: negated,
            },
            Self::Overdue => DatePresetCanonicalSpec::RelativeDayComparison {
                op: if negated {
                    FilterOperator::GreaterThanOrEqual
                } else {
                    FilterOperator::LessThan
                },
                offset_days: 0,
                includes_missing: negated,
            },
            Self::Past7Days => DatePresetCanonicalSpec::Window {
                window: RelativeDateWindow {
                    direction: RelativeWindowDirection::Past,
                    days: 7,
                },
                negated,
            },
            Self::Next7Days => DatePresetCanonicalSpec::Window {
                window: RelativeDateWindow {
                    direction: RelativeWindowDirection::Next,
                    days: 7,
                },
                negated,
            },
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum FilterDateValue {
    Absolute(String),
    RelativeDays(i32),
    Relative {
        amount: u32,
        unit: RelativeDateUnit,
        direction: RelativeDateDirection,
    },
    Window(RelativeDateWindow),
    Preset(DateFilterPreset),
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct BoundedPathFilter {
    pub paths: Vec<String>,
    pub max_depth: i32,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum FilterValue {
    None,
    Str(String),
    StringList(Vec<String>),
    BoundedPaths(BoundedPathFilter),
    Date(FilterDateValue),
}

impl FilterValue {
    pub fn list_values(&self) -> Vec<&str> {
        match self {
            Self::StringList(list) => list.iter().map(String::as_str).collect(),
            Self::BoundedPaths(b) => b.paths.iter().map(String::as_str).collect(),
            Self::Str(s) if !s.is_empty() => vec![s.as_str()],
            _ => Vec::new(),
        }
    }

    pub fn trimmed_list_values(&self) -> Vec<&str> {
        self.list_values()
            .into_iter()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .collect()
    }

    pub fn max_path_depth(&self) -> Option<i32> {
        match self {
            Self::BoundedPaths(b) => Some(b.max_depth),
            _ => None,
        }
    }

    pub fn string_value(&self) -> &str {
        match self {
            Self::Str(s) => s.as_str(),
            _ => "",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct FilterRule {
    pub id: String,
    pub field: FilterField,
    pub op: FilterOperator,
    pub value: FilterValue,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct FilterGroup {
    pub id: String,
    pub match_mode: FilterMatchMode,
    pub children: Vec<FilterNode>,
}

impl Default for FilterGroup {
    fn default() -> Self {
        Self {
            id: "where".to_owned(),
            match_mode: FilterMatchMode::All,
            children: Vec::new(),
        }
    }
}

impl FilterGroup {
    pub fn is_empty(&self) -> bool {
        self.children.is_empty()
    }

    pub fn semantically_equals(&self, other: &Self) -> bool {
        self.match_mode == other.match_mode
            && self.children.len() == other.children.len()
            && self
                .children
                .iter()
                .zip(other.children.iter())
                .all(|(a, b)| a.semantically_equals(b))
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum FilterNode {
    Rule(FilterRule),
    Group(FilterGroup),
}

impl FilterNode {
    pub fn semantically_equals(&self, other: &Self) -> bool {
        match (self, other) {
            (Self::Rule(a), Self::Rule(b)) => {
                a.field == b.field && a.op == b.op && a.value == b.value
            }
            (Self::Group(a), Self::Group(b)) => a.semantically_equals(b),
            _ => false,
        }
    }
}

pub fn conjoin_filters(base: FilterGroup, overlay: FilterGroup) -> FilterGroup {
    if base.children.is_empty() && overlay.children.is_empty() {
        return FilterGroup {
            id: "resolved-where".to_owned(),
            match_mode: FilterMatchMode::All,
            children: Vec::new(),
        };
    }
    if base.children.is_empty() {
        return overlay;
    }
    if overlay.children.is_empty() {
        return base;
    }
    let mut children = Vec::new();
    if base.match_mode == FilterMatchMode::All {
        children.extend(base.children);
    } else {
        children.push(FilterNode::Group(base));
    }
    if overlay.match_mode == FilterMatchMode::All {
        children.extend(overlay.children);
    } else {
        children.push(FilterNode::Group(overlay));
    }
    FilterGroup {
        id: "resolved-where".to_owned(),
        match_mode: FilterMatchMode::All,
        children,
    }
}

/// Binds relative path operands (`./`, `../`, `.`) against `directory`.
/// Errors if a relative path appears when `directory` is `None` or escapes root.
pub fn prepare_filter(
    filter: &FilterGroup,
    directory: Option<&LogicalPath>,
) -> Result<FilterGroup, ViewEngineError> {
    let mut children = Vec::with_capacity(filter.children.len());
    for node in &filter.children {
        match node {
            FilterNode::Group(nested) => {
                children.push(FilterNode::Group(prepare_filter(nested, directory)?));
            }
            FilterNode::Rule(rule) => {
                if rule.field != FilterField::Path {
                    children.push(FilterNode::Rule(rule.clone()));
                    continue;
                }
                let mut bound = rule.clone();
                match &rule.value {
                    FilterValue::Str(s) => {
                        bound.value = FilterValue::Str(bind_filter_path(s, directory)?);
                    }
                    FilterValue::StringList(list) => {
                        let mut mapped = Vec::with_capacity(list.len());
                        for item in list {
                            mapped.push(bind_filter_path(item, directory)?);
                        }
                        bound.value = FilterValue::StringList(mapped);
                    }
                    FilterValue::BoundedPaths(bounded) => {
                        let mut mapped = Vec::with_capacity(bounded.paths.len());
                        for item in &bounded.paths {
                            mapped.push(bind_filter_path(item, directory)?);
                        }
                        bound.value = FilterValue::BoundedPaths(BoundedPathFilter {
                            paths: mapped,
                            max_depth: bounded.max_depth,
                        });
                    }
                    FilterValue::Date(_) | FilterValue::None => {}
                }
                children.push(FilterNode::Rule(bound));
            }
        }
    }
    Ok(FilterGroup {
        id: filter.id.clone(),
        match_mode: filter.match_mode,
        children,
    })
}

pub fn bind_filter_path(
    raw: &str,
    directory: Option<&LogicalPath>,
) -> Result<String, ViewEngineError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || !is_explicit_relative_path(trimmed) {
        return Ok(raw.to_owned());
    }
    let dir = directory.ok_or_else(|| {
        ViewEngineError::invalid(format!(
            "Relative path '{trimmed}' requires a file-backed View or host note."
        ))
    })?;
    let resolved = dir
        .resolve_relative(trimmed)
        .ok_or_else(|| ViewEngineError::invalid(format!("Invalid relative path '{trimmed}'.")))?;
    Ok(resolved.as_str().to_owned())
}

/// Validates filter property operands against registered property types and unavailable keys.
pub fn validate_filter_operands(
    group: &FilterGroup,
    property_types: &HashMap<String, FfiPropertyType>,
    unavailable: &HashSet<String>,
) -> Result<(), ViewEngineError> {
    for node in &group.children {
        match node {
            FilterNode::Group(child) => {
                validate_filter_operands(child, property_types, unavailable)?;
            }
            FilterNode::Rule(rule) => {
                let FilterField::Property(key) = &rule.field else {
                    continue;
                };
                let norm = normalize_property_key_str(key);
                if unavailable.contains(&norm) {
                    return Err(ViewEngineError::invalid(format!(
                        "Property '{key}' is unavailable in this group."
                    )));
                }
                let Some(&prop_type) = property_types.get(&norm) else {
                    continue;
                };
                let allowed = FilterField::allowed_operators_for_property_type(prop_type);
                if !allowed.contains(&rule.op) {
                    return Err(ViewEngineError::invalid(format!(
                        "Operator '{}' cannot be used with '{key}'.",
                        rule.op.label()
                    )));
                }
                if prop_type == FfiPropertyType::Number && rule.op.requires_value() {
                    let list = rule.value.list_values();
                    let all_numbers = !list.is_empty()
                        && list.iter().all(|raw| {
                            matches!(
                                parse_property_value_str(raw, FfiPropertyType::Number),
                                FfiParsedPropertyValue::Number { value, .. } if value.is_finite()
                            )
                        });
                    if !all_numbers {
                        return Err(ViewEngineError::invalid(format!(
                            "Property '{key}' requires a finite numeric operand."
                        )));
                    }
                }
            }
        }
    }
    Ok(())
}

// MARK: - JSON Codec (strict execution vs. lenient editor)

pub fn parse_filter_node_json(
    value: &Value,
    strict: bool,
    path_prefix: &str,
) -> Result<FilterNode, ViewEngineError> {
    if let Some(arr) = value.as_array() {
        Ok(FilterNode::Rule(parse_filter_rule_json(
            arr,
            strict,
            path_prefix,
        )?))
    } else if let Some(obj) = value.as_object() {
        let group = parse_filter_group_obj(obj, strict, path_prefix)?;
        if !strict && let Some(window_rule) = editable_date_window(&group) {
            return Ok(FilterNode::Rule(window_rule));
        }
        Ok(FilterNode::Group(group))
    } else {
        Err(ViewEngineError::invalid(
            "Expected a filter rule array or an all/any group object.",
        ))
    }
}

pub fn parse_filter_group_json(
    value: &Value,
    strict: bool,
    path_prefix: &str,
) -> Result<FilterGroup, ViewEngineError> {
    match parse_filter_node_json(value, strict, path_prefix)? {
        FilterNode::Group(group) => Ok(group),
        FilterNode::Rule(rule) => Ok(FilterGroup {
            id: path_prefix.to_owned(),
            match_mode: FilterMatchMode::All,
            children: vec![FilterNode::Rule(rule)],
        }),
    }
}

fn parse_filter_group_obj(
    obj: &Map<String, Value>,
    strict: bool,
    path_prefix: &str,
) -> Result<FilterGroup, ViewEngineError> {
    if obj.len() != 1 {
        return Err(ViewEngineError::invalid("Expected one all or any group."));
    }
    let (key, raw_children) = obj.iter().next().expect("len == 1");
    let match_mode = FilterMatchMode::from_wire(key)
        .ok_or_else(|| ViewEngineError::invalid("Expected one all or any group."))?;
    let arr = raw_children
        .as_array()
        .ok_or_else(|| ViewEngineError::invalid("Expected an array of filter nodes."))?;
    let mut children = Vec::with_capacity(arr.len());
    for (idx, item) in arr.iter().enumerate() {
        let child_id = format!("{path_prefix}.{key}.{idx}");
        children.push(parse_filter_node_json(item, strict, &child_id)?);
    }
    Ok(FilterGroup {
        id: path_prefix.to_owned(),
        match_mode,
        children,
    })
}

fn parse_filter_rule_json(
    arr: &[Value],
    strict: bool,
    node_id: &str,
) -> Result<FilterRule, ViewEngineError> {
    if arr.len() < 2 {
        return Err(ViewEngineError::invalid(
            "Filter rule must have at least [field, operator].",
        ));
    }
    if arr.len() > 3 {
        let field_name = arr[0].as_str().unwrap_or("unknown");
        return Err(ViewEngineError::invalid(format!(
            "Unexpected extra value in the {field_name} rule."
        )));
    }
    let field_name = arr[0]
        .as_str()
        .ok_or_else(|| ViewEngineError::invalid("Filter field must be a string."))?;
    let field = FilterField::from_wire(field_name)?;
    let symbol = arr[1]
        .as_str()
        .ok_or_else(|| ViewEngineError::invalid("Filter operator must be a string."))?;
    let op = FilterOperator::from_wire(symbol)
        .ok_or_else(|| ViewEngineError::invalid(format!("Unknown operator '{symbol}'.")))?;

    if strict && !field.allowed_operators().contains(&op) {
        return Err(ViewEngineError::invalid(format!(
            "Operator {symbol} does not apply to {field_name}."
        )));
    }

    let is_property_comparison = field.is_property_field() && op.is_comparison();

    let value = if arr.len() == 2 {
        if strict && op.requires_value() {
            return Err(ViewEngineError::invalid(format!(
                "Expected a value for {field_name}."
            )));
        }
        FilterValue::None
    } else {
        let raw_val = &arr[2];
        if field.is_date_field() {
            if strict && !op.requires_value() {
                return Err(ViewEngineError::invalid(format!(
                    "Unexpected date for {field_name} {symbol}."
                )));
            }
            FilterValue::Date(parse_date_value_json(raw_val, op, strict)?)
        } else if is_property_comparison {
            if let Some(text) = raw_val.as_str()
                && matches!(
                    parse_property_value_str(text, FfiPropertyType::Number),
                    FfiParsedPropertyValue::Number { value, .. } if value.is_finite()
                )
            {
                FilterValue::Str(text.to_owned())
            } else {
                FilterValue::Date(parse_date_value_json(raw_val, op, strict)?)
            }
        } else if field.is_property_field() {
            if !op.is_membership()
                && let Ok(rel) = parse_relative_date_tuple(raw_val)
            {
                FilterValue::Date(rel)
            } else if let Some(list) = parse_string_array(raw_val) {
                if strict
                    && (!op.is_membership()
                        || list.is_empty()
                        || list.iter().any(|s| s.trim().is_empty()))
                {
                    return Err(ViewEngineError::invalid(format!(
                        "Expected a non-empty list with in or not in for {field_name}."
                    )));
                }
                FilterValue::StringList(list)
            } else if let Some(text) = raw_val.as_str() {
                if strict && (op.is_membership() || !op.requires_value() || text.trim().is_empty())
                {
                    return Err(ViewEngineError::invalid(format!(
                        "Invalid value for {field_name} {symbol}."
                    )));
                }
                FilterValue::Str(text.to_owned())
            } else {
                return Err(ViewEngineError::invalid(format!(
                    "Invalid value for {field_name} {symbol}."
                )));
            }
        } else if field == FilterField::Path && raw_val.is_object() {
            let obj = raw_val.as_object().expect("is_object");
            let paths = obj
                .get("paths")
                .and_then(parse_string_array)
                .ok_or_else(|| {
                    ViewEngineError::invalid("Expected non-empty paths and a positive maxDepth.")
                })?;
            let max_depth = obj
                .get("maxDepth")
                .and_then(Value::as_i64)
                .and_then(|v| i32::try_from(v).ok())
                .ok_or_else(|| {
                    ViewEngineError::invalid("Expected non-empty paths and a positive maxDepth.")
                })?;
            if !field.allowed_operators().contains(&op)
                || max_depth <= 0
                || paths.is_empty()
                || paths.iter().any(|p| p.trim().is_empty())
            {
                return Err(ViewEngineError::invalid(
                    "Expected non-empty paths and a positive maxDepth.",
                ));
            }
            FilterValue::BoundedPaths(BoundedPathFilter { paths, max_depth })
        } else if let Some(list) = parse_string_array(raw_val) {
            if strict
                && (!op.is_membership()
                    || list.is_empty()
                    || list.iter().any(|s| s.trim().is_empty()))
            {
                return Err(ViewEngineError::invalid(format!(
                    "Expected a non-empty list with in or not in for {field_name}."
                )));
            }
            FilterValue::StringList(list)
        } else if let Some(text) = raw_val.as_str() {
            if strict && (op.is_membership() || !op.requires_value() || text.trim().is_empty()) {
                return Err(ViewEngineError::invalid(format!(
                    "Invalid value for {field_name} {symbol}."
                )));
            }
            FilterValue::Str(text.to_owned())
        } else {
            return Err(ViewEngineError::invalid(format!(
                "Invalid value for {field_name} {symbol}."
            )));
        }
    };

    Ok(FilterRule {
        id: node_id.to_owned(),
        field,
        op,
        value,
    })
}

fn parse_string_array(value: &Value) -> Option<Vec<String>> {
    let arr = value.as_array()?;
    let mut out = Vec::with_capacity(arr.len());
    for item in arr {
        out.push(item.as_str()?.to_owned());
    }
    Some(out)
}

fn parse_relative_date_tuple(value: &Value) -> Result<FilterDateValue, ViewEngineError> {
    let arr = value.as_array().ok_or_else(|| {
        ViewEngineError::invalid(
            "Expected [number, unit, \"ago\" or \"in the future\"] for a relative date.",
        )
    })?;
    if arr.len() != 3 {
        return Err(ViewEngineError::invalid(
            "Expected [number, unit, \"ago\" or \"in the future\"] for a relative date.",
        ));
    }
    let count = arr[0].as_u64().ok_or_else(|| {
        ViewEngineError::invalid(
            "Expected [number, unit, \"ago\" or \"in the future\"] for a relative date.",
        )
    })?;
    let unit = arr[1]
        .as_str()
        .and_then(RelativeDateUnit::from_wire)
        .ok_or_else(|| {
            ViewEngineError::invalid(
                "Expected [number, unit, \"ago\" or \"in the future\"] for a relative date.",
            )
        })?;
    let direction = arr[2]
        .as_str()
        .and_then(RelativeDateDirection::from_wire)
        .ok_or_else(|| {
            ViewEngineError::invalid(
                "Expected [number, unit, \"ago\" or \"in the future\"] for a relative date.",
            )
        })?;

    if unit == RelativeDateUnit::Days {
        let days = match direction {
            RelativeDateDirection::Ago => {
                if count == (i32::MAX as u64) + 1 {
                    i32::MIN
                } else if count <= i32::MAX as u64 {
                    -(count as i32)
                } else {
                    return Err(ViewEngineError::invalid(
                        "Relative date count is out of range.",
                    ));
                }
            }
            RelativeDateDirection::FromNow => i32::try_from(count)
                .map_err(|_| ViewEngineError::invalid("Relative date count is out of range."))?,
        };
        return Ok(FilterDateValue::RelativeDays(days));
    }

    let amount = u32::try_from(count)
        .map_err(|_| ViewEngineError::invalid("Relative date count is out of range."))?;
    Ok(FilterDateValue::Relative {
        amount,
        unit,
        direction,
    })
}

fn parse_date_value_json(
    value: &Value,
    op: FilterOperator,
    strict: bool,
) -> Result<FilterDateValue, ViewEngineError> {
    if value.is_array() {
        return parse_relative_date_tuple(value);
    }
    let text = value.as_str().ok_or_else(|| {
        ViewEngineError::invalid(
            "Expected a date such as 2026-12-14 or a relative date such as [7, \"days\", \"ago\"].",
        )
    })?;
    if !strict {
        if text == "today" && op != FilterOperator::Equals && op != FilterOperator::NotEquals {
            return Ok(FilterDateValue::RelativeDays(0));
        }
        if let Some(rest) = text.strip_prefix("today")
            && (rest.starts_with('+') || rest.starts_with('-'))
            && let Ok(days) = rest.parse::<i32>()
        {
            return Ok(FilterDateValue::RelativeDays(days));
        }
        if let Some(preset) = DateFilterPreset::from_wire(text) {
            return Ok(FilterDateValue::Preset(preset));
        }
        return Ok(FilterDateValue::Absolute(text.to_owned()));
    }
    if is_valid_flexible_date(text) {
        return Ok(FilterDateValue::Absolute(text.to_owned()));
    }
    Err(ViewEngineError::invalid(
        "Expected a date such as 2026-12-14 or a relative date such as [7, \"days\", \"ago\"].",
    ))
}

pub fn is_valid_flexible_date(raw: &str) -> bool {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return false;
    }
    if crate::property_schema::is_valid_iso_date(trimmed) {
        return true;
    }
    matches!(
        parse_property_value_str(trimmed, FfiPropertyType::Datetime),
        FfiParsedPropertyValue::Datetime { .. }
    ) || chrono::DateTime::parse_from_rfc3339(trimmed).is_ok()
}

pub fn serialize_filter_group_json(group: &FilterGroup) -> Result<Value, ViewEngineError> {
    let mut children = Vec::with_capacity(group.children.len());
    for child in &group.children {
        children.push(serialize_filter_node_json(child)?);
    }
    let mut map = Map::new();
    map.insert(group.match_mode.as_str().to_owned(), Value::Array(children));
    Ok(Value::Object(map))
}

pub fn serialize_filter_node_json(node: &FilterNode) -> Result<Value, ViewEngineError> {
    match node {
        FilterNode::Group(group) => serialize_filter_group_json(group),
        FilterNode::Rule(rule) => {
            if let Some(expanded) = expand_date_rule(rule) {
                return serialize_filter_node_json(&expanded);
            }
            let mut arr = vec![
                Value::String(rule.field.wire_name()),
                Value::String(rule.op.wire_symbol().to_owned()),
            ];
            match &rule.value {
                FilterValue::None => {}
                FilterValue::Str(s) => arr.push(Value::String(s.clone())),
                FilterValue::StringList(list) => {
                    arr.push(Value::Array(
                        list.iter().cloned().map(Value::String).collect(),
                    ));
                }
                FilterValue::BoundedPaths(bounded) => {
                    arr.push(serde_json::json!({
                        "paths": bounded.paths,
                        "maxDepth": bounded.max_depth,
                    }));
                }
                FilterValue::Date(FilterDateValue::Absolute(iso)) => {
                    arr.push(Value::String(iso.clone()));
                }
                FilterValue::Date(FilterDateValue::Preset(_))
                | FilterValue::Date(FilterDateValue::Window(_)) => {
                    return Err(ViewEngineError::invalid(
                        "Date presets and windows require a date field.",
                    ));
                }
                FilterValue::Date(FilterDateValue::RelativeDays(days)) => {
                    let mag = days.unsigned_abs();
                    let dir = if *days < 0 { "ago" } else { "in the future" };
                    arr.push(serde_json::json!([mag, "days", dir]));
                }
                FilterValue::Date(FilterDateValue::Relative {
                    amount,
                    unit,
                    direction,
                }) => {
                    arr.push(serde_json::json!([
                        amount,
                        unit.as_str(),
                        direction.wire_value()
                    ]));
                }
            }
            Ok(Value::Array(arr))
        }
    }
}

fn expand_date_rule(rule: &FilterRule) -> Option<FilterNode> {
    if !rule.field.is_date_field() && !rule.field.is_property_field() {
        return None;
    }
    if let FilterValue::Date(FilterDateValue::Window(window)) = rule.value {
        return Some(expand_date_window(window, rule));
    }
    let preset = match &rule.value {
        FilterValue::Date(FilterDateValue::Preset(p)) => *p,
        FilterValue::Str(s) if rule.field.is_date_field() => DateFilterPreset::from_wire(s)?,
        _ => return None,
    };
    if !rule.op.requires_value() {
        return Some(FilterNode::Rule(FilterRule {
            id: rule.id.clone(),
            field: rule.field.clone(),
            op: rule.op,
            value: FilterValue::None,
        }));
    }
    let bound = |op: FilterOperator, days: i32, suffix: &str| {
        FilterNode::Rule(FilterRule {
            id: format!("{}-{suffix}", rule.id),
            field: rule.field.clone(),
            op,
            value: FilterValue::Date(FilterDateValue::RelativeDays(days)),
        })
    };
    let missing = FilterNode::Rule(FilterRule {
        id: format!("{}-missing", rule.id),
        field: rule.field.clone(),
        op: FilterOperator::IsEmpty,
        value: FilterValue::None,
    });
    match preset.canonical_spec(rule.op == FilterOperator::NotEquals) {
        DatePresetCanonicalSpec::Presence(presence_op) => Some(FilterNode::Rule(FilterRule {
            id: rule.id.clone(),
            field: rule.field.clone(),
            op: presence_op,
            value: FilterValue::None,
        })),
        DatePresetCanonicalSpec::RelativeDayComparison {
            op,
            offset_days,
            includes_missing,
        } => {
            let cmp = bound(op, offset_days, "bound");
            if includes_missing && op != FilterOperator::NotEquals {
                Some(FilterNode::Group(FilterGroup {
                    id: rule.id.clone(),
                    match_mode: FilterMatchMode::Any,
                    children: vec![missing, cmp],
                }))
            } else {
                Some(cmp)
            }
        }
        DatePresetCanonicalSpec::Window { window, .. } => Some(expand_date_window(window, rule)),
    }
}

fn expand_date_window(window: RelativeDateWindow, rule: &FilterRule) -> FilterNode {
    let (lower_i64, upper_i64) = window.bounds();
    let lower_days = lower_i64.clamp(i64::from(i32::MIN), i64::from(i32::MAX)) as i32;
    let upper_days = upper_i64.clamp(i64::from(i32::MIN), i64::from(i32::MAX)) as i32;
    let bound = |op: FilterOperator, days: i32, suffix: &str| {
        FilterNode::Rule(FilterRule {
            id: format!("{}-{suffix}", rule.id),
            field: rule.field.clone(),
            op,
            value: FilterValue::Date(FilterDateValue::RelativeDays(days)),
        })
    };
    if rule.op == FilterOperator::NotEquals {
        let missing = FilterNode::Rule(FilterRule {
            id: format!("{}-missing", rule.id),
            field: rule.field.clone(),
            op: FilterOperator::IsEmpty,
            value: FilterValue::None,
        });
        FilterNode::Group(FilterGroup {
            id: rule.id.clone(),
            match_mode: FilterMatchMode::Any,
            children: vec![
                missing,
                bound(FilterOperator::LessThan, lower_days, "lower"),
                bound(FilterOperator::GreaterThan, upper_days, "upper"),
            ],
        })
    } else {
        FilterNode::Group(FilterGroup {
            id: rule.id.clone(),
            match_mode: FilterMatchMode::All,
            children: vec![
                bound(FilterOperator::GreaterThanOrEqual, lower_days, "lower"),
                bound(FilterOperator::LessThanOrEqual, upper_days, "upper"),
            ],
        })
    }
}

fn editable_date_window(group: &FilterGroup) -> Option<FilterRule> {
    let negated = group.match_mode == FilterMatchMode::Any;
    let first = if negated { 1 } else { 0 };
    if group.children.len() != first + 2 {
        return None;
    }
    let FilterNode::Rule(lower) = &group.children[first] else {
        return None;
    };
    let FilterNode::Rule(upper) = &group.children[first + 1] else {
        return None;
    };
    if !(lower.field.is_date_field() || lower.field.is_property_field())
        || lower.field != upper.field
        || lower.op
            != (if negated {
                FilterOperator::LessThan
            } else {
                FilterOperator::GreaterThanOrEqual
            })
        || upper.op
            != (if negated {
                FilterOperator::GreaterThan
            } else {
                FilterOperator::LessThanOrEqual
            })
    {
        return None;
    }
    let FilterValue::Date(FilterDateValue::RelativeDays(start)) = lower.value else {
        return None;
    };
    let FilterValue::Date(FilterDateValue::RelativeDays(end)) = upper.value else {
        return None;
    };
    if negated {
        let FilterNode::Rule(missing) = &group.children[0] else {
            return None;
        };
        if missing.field != lower.field || missing.op != FilterOperator::IsEmpty {
            return None;
        }
    }
    let window = if start == 0 && end > 0 {
        RelativeDateWindow {
            direction: RelativeWindowDirection::Next,
            days: end as u32,
        }
    } else if end == 0 && start < 0 && start != i32::MIN {
        RelativeDateWindow {
            direction: RelativeWindowDirection::Past,
            days: (-start) as u32,
        }
    } else {
        return None;
    };
    Some(FilterRule {
        id: group.id.clone(),
        field: lower.field.clone(),
        op: if negated {
            FilterOperator::NotEquals
        } else {
            FilterOperator::Equals
        },
        value: FilterValue::Date(FilterDateValue::Window(window)),
    })
}

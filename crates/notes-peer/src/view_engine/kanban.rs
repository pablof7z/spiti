//! Kanban board configuration, column matching, LogicalPathCatalog hierarchy folding,
//! write-action extraction, and DNF column satisfiability validation.

use std::collections::{HashMap, HashSet};

use serde_json::{Map, Value};

use crate::{
    logical_path::PathResolver,
    markdown::is_valid_frontmatter_key,
    property_schema::is_system_property_key_str,
    view_engine::{
        ViewEngineError,
        filter::{
            CURRENT_USER_TOKEN, FilterField, FilterGroup, FilterMatchMode, FilterNode,
            FilterOperator, FilterRule, FilterValue, parse_filter_group_json,
            serialize_filter_group_json,
        },
    },
    workspace_path::WorkspacePath,
};

pub const MAYBE_COLUMN_ID: &str = "__maybe__";
pub const DEFAULT_NOT_NOW_ID: &str = "not-now";
pub const DEFAULT_DONE_ID: &str = "done";
pub const DEFAULT_OPEN_TARGET: &str = "current";

pub const SUPPORTED_OPEN_TARGETS: &[&str] = &[
    "current",
    "split-right",
    "split-down",
    "new-tab",
    "background-tab",
    "new-window",
];

pub fn is_supported_kanban_open_target(raw: &str) -> bool {
    SUPPORTED_OPEN_TARGETS.contains(&raw)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum KanbanColumnColor {
    Blue,
    Indigo,
    Purple,
    Pink,
    Red,
    Orange,
    Yellow,
    Green,
    Teal,
    Slate,
}

impl KanbanColumnColor {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Blue => "blue",
            Self::Indigo => "indigo",
            Self::Purple => "purple",
            Self::Pink => "pink",
            Self::Red => "red",
            Self::Orange => "orange",
            Self::Yellow => "yellow",
            Self::Green => "green",
            Self::Teal => "teal",
            Self::Slate => "slate",
        }
    }

    pub fn from_wire(s: &str) -> Result<Self, ViewEngineError> {
        match s {
            "blue" => Ok(Self::Blue),
            "indigo" => Ok(Self::Indigo),
            "purple" => Ok(Self::Purple),
            "pink" => Ok(Self::Pink),
            "red" => Ok(Self::Red),
            "orange" => Ok(Self::Orange),
            "yellow" => Ok(Self::Yellow),
            "green" => Ok(Self::Green),
            "teal" => Ok(Self::Teal),
            "slate" => Ok(Self::Slate),
            _ => Err(ViewEngineError::invalid(format!(
                "Unknown Kanban column color '{s}'."
            ))),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum KanbanChildNotesMode {
    Separate,
    Grouped,
    Hidden,
}

impl KanbanChildNotesMode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Separate => "separate",
            Self::Grouped => "grouped",
            Self::Hidden => "hidden",
        }
    }

    pub fn from_wire(s: &str, strict: bool) -> Result<Self, ViewEngineError> {
        match s {
            "separate" => Ok(Self::Separate),
            "grouped" => Ok(Self::Grouped),
            "hidden" => Ok(Self::Hidden),
            _ => {
                if strict {
                    Err(ViewEngineError::invalid(format!(
                        "Unknown Kanban childNotes mode '{s}'. Use separate, grouped, or hidden."
                    )))
                } else {
                    Ok(Self::Separate)
                }
            }
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum KanbanColumnWriteAction {
    SetProperty { key: String, value: String },
    RemoveProperty { key: String },
    SetPropertyToCurrentUser { key: String },
    AddTags { tags: Vec<String> },
    MoveToDirectory { directory: String },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct KanbanColumn {
    pub id: String,
    pub title: String,
    pub color: KanbanColumnColor,
    pub starts_folded: bool,
    pub is_fallback: bool,
    pub filter: FilterGroup,
    pub child_property_key: Option<String>,
}

impl KanbanColumn {
    pub fn trimmed_child_property_key(&self) -> Option<&str> {
        self.child_property_key
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct KanbanBoardConfig {
    pub columns: Vec<KanbanColumn>,
    pub child_notes: KanbanChildNotesMode,
    pub open_target: String,
}

pub fn fizzy_defaults() -> KanbanBoardConfig {
    KanbanBoardConfig {
        columns: vec![
            KanbanColumn {
                id: DEFAULT_NOT_NOW_ID.to_owned(),
                title: "Not Now".to_owned(),
                color: KanbanColumnColor::Slate,
                starts_folded: true,
                is_fallback: false,
                filter: FilterGroup {
                    id: "where".to_owned(),
                    match_mode: FilterMatchMode::All,
                    children: vec![FilterNode::Rule(FilterRule {
                        id: "not-now-status".to_owned(),
                        field: FilterField::Property("status".to_owned()),
                        op: FilterOperator::Equals,
                        value: FilterValue::Str("not-now".to_owned()),
                    })],
                },
                child_property_key: None,
            },
            KanbanColumn {
                id: MAYBE_COLUMN_ID.to_owned(),
                title: "Maybe?".to_owned(),
                color: KanbanColumnColor::Indigo,
                starts_folded: false,
                is_fallback: true,
                filter: FilterGroup::default(),
                child_property_key: None,
            },
            KanbanColumn {
                id: DEFAULT_DONE_ID.to_owned(),
                title: "Done".to_owned(),
                color: KanbanColumnColor::Green,
                starts_folded: true,
                is_fallback: false,
                filter: FilterGroup {
                    id: "where".to_owned(),
                    match_mode: FilterMatchMode::All,
                    children: vec![FilterNode::Rule(FilterRule {
                        id: "done-status".to_owned(),
                        field: FilterField::Property("status".to_owned()),
                        op: FilterOperator::Equals,
                        value: FilterValue::Str("done".to_owned()),
                    })],
                },
                child_property_key: None,
            },
        ],
        child_notes: KanbanChildNotesMode::Separate,
        open_target: DEFAULT_OPEN_TARGET.to_owned(),
    }
}

pub fn parse_kanban_config_json(
    value: &Value,
    strict: bool,
) -> Result<KanbanBoardConfig, ViewEngineError> {
    let obj = value
        .as_object()
        .ok_or_else(|| ViewEngineError::invalid("kanbanConfig must be an object."))?;
    for key in obj.keys() {
        if key != "columns" && key != "childNotes" && key != "openTarget" {
            return Err(ViewEngineError::invalid(format!(
                "Unknown kanbanConfig field '{key}'."
            )));
        }
    }
    let raw_cols = obj
        .get("columns")
        .and_then(Value::as_array)
        .ok_or_else(|| ViewEngineError::invalid("kanbanConfig.columns must be an array."))?;
    let mut columns = Vec::with_capacity(raw_cols.len());
    for (idx, col_val) in raw_cols.iter().enumerate() {
        columns.push(parse_kanban_column_json(col_val, strict, idx)?);
    }
    let child_notes = match obj.get("childNotes") {
        None | Some(Value::Null) => KanbanChildNotesMode::Separate,
        Some(v) => {
            let s = v.as_str().ok_or_else(|| {
                ViewEngineError::invalid("kanbanConfig.childNotes must be a string.")
            })?;
            KanbanChildNotesMode::from_wire(s, strict)?
        }
    };
    let open_target = match obj.get("openTarget") {
        None | Some(Value::Null) => DEFAULT_OPEN_TARGET.to_owned(),
        Some(v) => {
            let s = v.as_str().ok_or_else(|| {
                ViewEngineError::invalid("kanbanConfig.openTarget must be a string.")
            })?;
            if !is_supported_kanban_open_target(s) {
                return Err(ViewEngineError::invalid(format!(
                    "Unsupported Kanban openTarget '{s}'. Use one of: {}.",
                    SUPPORTED_OPEN_TARGETS.join(", ")
                )));
            }
            s.to_owned()
        }
    };
    Ok(KanbanBoardConfig {
        columns,
        child_notes,
        open_target,
    })
}

fn parse_kanban_column_json(
    value: &Value,
    strict: bool,
    idx: usize,
) -> Result<KanbanColumn, ViewEngineError> {
    let obj = value
        .as_object()
        .ok_or_else(|| ViewEngineError::invalid("Kanban column must be an object."))?;
    const ALLOWED: &[&str] = &[
        "id",
        "title",
        "color",
        "startsFolded",
        "isFallback",
        "filter",
        "childPropertyKey",
    ];
    for key in obj.keys() {
        if !ALLOWED.contains(&key.as_str()) {
            return Err(ViewEngineError::invalid(format!(
                "Unknown Kanban column field '{key}'."
            )));
        }
    }
    let id = obj
        .get("id")
        .and_then(Value::as_str)
        .ok_or_else(|| ViewEngineError::invalid("Kanban column missing id."))?
        .to_owned();
    let title = obj
        .get("title")
        .and_then(Value::as_str)
        .ok_or_else(|| ViewEngineError::invalid("Kanban column missing title."))?
        .to_owned();
    let color_str = obj
        .get("color")
        .and_then(Value::as_str)
        .ok_or_else(|| ViewEngineError::invalid("Kanban column missing color."))?;
    let color = KanbanColumnColor::from_wire(color_str)?;
    let starts_folded = obj
        .get("startsFolded")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let is_fallback = obj
        .get("isFallback")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let filter = if is_fallback {
        FilterGroup::default()
    } else {
        match obj.get("filter") {
            None | Some(Value::Null) => FilterGroup::default(),
            Some(v) => parse_filter_group_json(v, strict, &format!("col.{idx}.filter"))?,
        }
    };
    let child_property_key = obj
        .get("childPropertyKey")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);

    Ok(KanbanColumn {
        id,
        title,
        color,
        starts_folded,
        is_fallback,
        filter,
        child_property_key,
    })
}

pub fn serialize_kanban_config_json(config: &KanbanBoardConfig) -> Result<Value, ViewEngineError> {
    let mut cols = Vec::with_capacity(config.columns.len());
    for col in &config.columns {
        let mut c = Map::new();
        c.insert("id".to_owned(), Value::String(col.id.clone()));
        c.insert("title".to_owned(), Value::String(col.title.clone()));
        c.insert(
            "color".to_owned(),
            Value::String(col.color.as_str().to_owned()),
        );
        c.insert("startsFolded".to_owned(), Value::Bool(col.starts_folded));
        if col.is_fallback {
            c.insert("isFallback".to_owned(), Value::Bool(true));
        }
        if !col.is_fallback && !col.filter.children.is_empty() {
            c.insert(
                "filter".to_owned(),
                serialize_filter_group_json(&col.filter)?,
            );
        }
        if let Some(key) = col.trimmed_child_property_key() {
            c.insert("childPropertyKey".to_owned(), Value::String(key.to_owned()));
        }
        cols.push(Value::Object(c));
    }
    let mut map = Map::new();
    map.insert("columns".to_owned(), Value::Array(cols));
    if config.child_notes != KanbanChildNotesMode::Separate {
        map.insert(
            "childNotes".to_owned(),
            Value::String(config.child_notes.as_str().to_owned()),
        );
    }
    if config.open_target != DEFAULT_OPEN_TARGET {
        map.insert(
            "openTarget".to_owned(),
            Value::String(config.open_target.clone()),
        );
    }
    Ok(Value::Object(map))
}

// MARK: - Write Actions

pub fn extract_kanban_write_actions(column: &KanbanColumn) -> Vec<KanbanColumnWriteAction> {
    if column.is_fallback {
        return Vec::new();
    }
    let mut actions = Vec::new();
    fn visit(group: &FilterGroup, actions: &mut Vec<KanbanColumnWriteAction>) {
        for node in &group.children {
            match node {
                FilterNode::Group(nested) => visit(nested, actions),
                FilterNode::Rule(rule) => append_write_action(rule, actions),
            }
        }
    }
    visit(&column.filter, &mut actions);
    actions
}

fn append_write_action(rule: &FilterRule, actions: &mut Vec<KanbanColumnWriteAction>) {
    match &rule.field {
        FilterField::Path => {
            if !matches!(
                rule.op,
                FilterOperator::StartsWith | FilterOperator::Equals | FilterOperator::InList
            ) {
                return;
            }
            let Some(first) = rule.value.list_values().into_iter().next() else {
                return;
            };
            let raw = first.trim_matches(|c: char| c == '/' || c.is_whitespace());
            if raw.is_empty() {
                return;
            }
            let dir = if raw.to_ascii_lowercase().ends_with(".md") {
                parent_directory_str(raw)
            } else {
                raw.to_owned()
            };
            if !dir.is_empty() {
                actions.push(KanbanColumnWriteAction::MoveToDirectory { directory: dir });
            }
        }
        FilterField::Tags => {
            if !matches!(rule.op, FilterOperator::Equals | FilterOperator::InList) {
                return;
            }
            let tags: Vec<String> = rule
                .value
                .list_values()
                .into_iter()
                .map(|s| {
                    s.trim_matches(|c: char| c == '#' || c.is_whitespace())
                        .to_owned()
                })
                .filter(|s| !s.is_empty())
                .collect();
            if !tags.is_empty() {
                actions.push(KanbanColumnWriteAction::AddTags { tags });
            }
        }
        FilterField::Property(raw_key) => {
            let key = raw_key.trim();
            if key.is_empty()
                || !is_valid_frontmatter_key(key.to_owned())
                || is_system_property_key_str(key)
            {
                return;
            }
            if rule.op == FilterOperator::IsEmpty {
                actions.push(KanbanColumnWriteAction::RemoveProperty {
                    key: key.to_owned(),
                });
            } else if matches!(rule.op, FilterOperator::Equals | FilterOperator::InList) {
                if matches!(rule.value, FilterValue::Date(_)) {
                    return;
                }
                let Some(val) = rule
                    .value
                    .list_values()
                    .into_iter()
                    .next()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                else {
                    return;
                };
                if val.eq_ignore_ascii_case(CURRENT_USER_TOKEN) {
                    actions.push(KanbanColumnWriteAction::SetPropertyToCurrentUser {
                        key: key.to_owned(),
                    });
                } else {
                    actions.push(KanbanColumnWriteAction::SetProperty {
                        key: key.to_owned(),
                        value: val.to_owned(),
                    });
                }
            }
        }
        _ => {}
    }
}

// MARK: - Hierarchy Folding

pub fn normalized_kanban_path_key(raw_path: &str) -> String {
    let normalized = WorkspacePath::parse_normalized(raw_path)
        .map(|wp| wp.as_str().to_owned())
        .unwrap_or_else(|_| raw_path.to_owned());
    normalized.trim_matches('/').to_lowercase()
}

pub fn parent_directory_str(dir: &str) -> String {
    let trimmed = dir.trim_matches('/');
    match trimmed.rsplit_once('/') {
        Some((parent, _)) => parent.to_owned(),
        None => String::new(),
    }
}

/// Folds on-board entry indices into `(root_idx, direct_child_indices)`.
pub fn fold_kanban_hierarchy(
    storage_paths: &[&str],
    include_direct_children: bool,
    resolver: &PathResolver,
) -> Vec<(usize, Vec<usize>)> {
    let mut owner_path_by_dir: HashMap<String, String> = HashMap::new();
    for &path in storage_paths {
        let dir = companion_dir_for_storage(path, resolver);
        if !dir.is_empty() {
            owner_path_by_dir.insert(dir, normalized_kanban_path_key(path));
        }
    }

    let mut nearest_parent_by_path: HashMap<String, String> = HashMap::new();
    for &path in storage_paths {
        let path_key = normalized_kanban_path_key(path);
        let owner_dir = companion_dir_for_storage(path, resolver);
        if !owner_dir.is_empty()
            && let Some(dir_owner) = owner_path_by_dir.get(&owner_dir)
            && dir_owner != &path_key
        {
            nearest_parent_by_path.insert(path_key, dir_owner.clone());
            continue;
        }
        let mut probe = parent_directory_str(&owner_dir);
        while !probe.is_empty() {
            if let Some(dir_owner) = owner_path_by_dir.get(&probe)
                && dir_owner != &path_key
            {
                nearest_parent_by_path.insert(path_key, dir_owner.clone());
                break;
            }
            probe = parent_directory_str(&probe);
        }
    }

    let mut direct_children_by_root: HashMap<String, Vec<usize>> = HashMap::new();
    if include_direct_children {
        for (idx, &path) in storage_paths.iter().enumerate() {
            let path_key = normalized_kanban_path_key(path);
            let Some(parent_path) = nearest_parent_by_path.get(&path_key) else {
                continue;
            };
            if !nearest_parent_by_path.contains_key(parent_path) {
                direct_children_by_root
                    .entry(parent_path.clone())
                    .or_default()
                    .push(idx);
            }
        }
    }

    let mut roots = Vec::new();
    for (idx, &path) in storage_paths.iter().enumerate() {
        let path_key = normalized_kanban_path_key(path);
        if nearest_parent_by_path.contains_key(&path_key) {
            continue;
        }
        let children = direct_children_by_root
            .remove(&path_key)
            .unwrap_or_default();
        roots.push((idx, children));
    }
    roots
}

fn companion_dir_for_storage(storage_path: &str, resolver: &PathResolver) -> String {
    let Ok(wp) = WorkspacePath::parse_normalized(storage_path) else {
        return String::new();
    };
    let dir = resolver.companion_dir_for_storage(&wp);
    dir.trim_matches('/').to_lowercase()
}

// MARK: - DNF Column Satisfiability Validator

const MAX_DNF_BRANCHES: usize = 64;

#[derive(Clone, Debug, PartialEq, Eq)]
enum ColumnConstraint {
    Empty { display_key: String },
    Value { display_key: String, value: String },
    CurrentUser { display_key: String },
}

impl ColumnConstraint {
    fn display_key(&self) -> &str {
        match self {
            Self::Empty { display_key }
            | Self::Value { display_key, .. }
            | Self::CurrentUser { display_key } => display_key,
        }
    }
}

pub fn validate_kanban_columns(
    columns: &[KanbanColumn],
    view_filter: &FilterGroup,
) -> HashMap<String, String> {
    let mut issues = HashMap::new();
    for column in columns {
        if let Some(issue) = validate_single_column(column, view_filter) {
            issues.insert(column.id.clone(), issue);
        }
    }
    issues
}

fn validate_single_column(column: &KanbanColumn, view_filter: &FilterGroup) -> Option<String> {
    let (constraints, conflict) = extract_column_constraints(column);
    if let Some(conflict) = conflict {
        return Some(conflict);
    }
    let branches = expand_dnf(view_filter, MAX_DNF_BRANCHES)?;
    if branches.is_empty() {
        return None;
    }
    let mut reasons = Vec::new();
    for branch in &branches {
        if let Some(reason) = branch_conflict_reason(branch, &constraints) {
            if !reasons.contains(&reason) {
                reasons.push(reason);
            }
        } else {
            return None;
        }
    }
    if reasons.is_empty() {
        Some("This column's rules can never match notes in this view.".to_owned())
    } else if reasons.len() == 1 {
        Some(format!("Unreachable column: {}.", reasons[0]))
    } else {
        Some(format!("Unreachable column: {}.", reasons.join("; ")))
    }
}

fn extract_column_constraints(
    column: &KanbanColumn,
) -> (HashMap<String, ColumnConstraint>, Option<String>) {
    if column.is_fallback || column.filter.match_mode != FilterMatchMode::All {
        return (HashMap::new(), None);
    }
    let mut map: HashMap<String, ColumnConstraint> = HashMap::new();
    for node in &column.filter.children {
        let FilterNode::Rule(rule) = node else {
            continue;
        };
        let FilterField::Property(raw_key) = &rule.field else {
            continue;
        };
        let display_key = raw_key.trim();
        if display_key.is_empty() {
            continue;
        }
        let next = if rule.op == FilterOperator::IsEmpty {
            ColumnConstraint::Empty {
                display_key: display_key.to_owned(),
            }
        } else if matches!(rule.op, FilterOperator::Equals | FilterOperator::InList) {
            let vals = rule.value.list_values();
            if vals.len() != 1 {
                continue;
            }
            let raw = vals[0].trim();
            if raw.is_empty() {
                continue;
            }
            if raw.eq_ignore_ascii_case(CURRENT_USER_TOKEN) {
                ColumnConstraint::CurrentUser {
                    display_key: display_key.to_owned(),
                }
            } else {
                ColumnConstraint::Value {
                    display_key: display_key.to_owned(),
                    value: raw.to_owned(),
                }
            }
        } else {
            continue;
        };

        let key = display_key.to_lowercase();
        if let Some(existing) = map.get(&key) {
            let compatible = match (existing, &next) {
                (ColumnConstraint::Empty { .. }, ColumnConstraint::Empty { .. })
                | (ColumnConstraint::CurrentUser { .. }, ColumnConstraint::CurrentUser { .. }) => {
                    true
                }
                (
                    ColumnConstraint::Value { value: a, .. },
                    ColumnConstraint::Value { value: b, .. },
                ) => a.eq_ignore_ascii_case(b),
                _ => false,
            };
            if !compatible {
                return (
                    HashMap::new(),
                    Some(format!(
                        "Column has conflicting filters for '{display_key}'."
                    )),
                );
            }
        } else {
            map.insert(key, next);
        }
    }
    (map, None)
}

fn expand_dnf<'a>(group: &'a FilterGroup, limit: usize) -> Option<Vec<Vec<&'a FilterRule>>> {
    if group.children.is_empty() {
        return Some(vec![Vec::new()]);
    }
    match group.match_mode {
        FilterMatchMode::Any => {
            let mut result = Vec::new();
            for child in &group.children {
                let child_branches = expand_child(child, limit)?;
                result.extend(child_branches);
                if result.len() > limit {
                    return None;
                }
            }
            Some(result)
        }
        FilterMatchMode::All => {
            let mut acc: Vec<Vec<&'a FilterRule>> = vec![Vec::new()];
            for child in &group.children {
                let child_branches = expand_child(child, limit)?;
                let mut next = Vec::with_capacity(limit.min(acc.len() * child_branches.len()));
                for lhs in &acc {
                    for rhs in &child_branches {
                        let mut combined = lhs.clone();
                        combined.extend_from_slice(rhs);
                        next.push(combined);
                        if next.len() > limit {
                            return None;
                        }
                    }
                }
                acc = next;
            }
            Some(acc)
        }
    }
}

fn expand_child<'a>(node: &'a FilterNode, limit: usize) -> Option<Vec<Vec<&'a FilterRule>>> {
    match node {
        FilterNode::Rule(rule) => Some(vec![vec![rule]]),
        FilterNode::Group(group) => expand_dnf(group, limit),
    }
}

fn branch_conflict_reason(
    branch: &[&FilterRule],
    constraints: &HashMap<String, ColumnConstraint>,
) -> Option<String> {
    if let Some(path_reason) = path_conflict_reason(branch) {
        return Some(path_reason);
    }
    for rule in branch {
        let FilterField::Property(raw_key) = &rule.field else {
            continue;
        };
        let key = raw_key.trim().to_lowercase();
        let Some(constraint) = constraints.get(&key) else {
            continue;
        };
        if let Some(reason) = property_conflict_reason(rule, constraint) {
            return Some(reason);
        }
    }
    None
}

fn normalize_dnf_path(raw: &str) -> String {
    raw.trim_matches(|c: char| c == '/' || c.is_whitespace())
        .to_lowercase()
}

fn is_path_under(path: &str, prefix: &str) -> bool {
    if prefix.is_empty() {
        return true;
    }
    path == prefix || path.starts_with(&format!("{prefix}/"))
}

fn is_path_excluded(candidate: &str, excluded: &HashSet<String>) -> bool {
    if excluded.is_empty() {
        return false;
    }
    if excluded.contains(candidate) {
        return true;
    }
    let mut current = candidate;
    while let Some((parent, _)) = current.rsplit_once('/') {
        if excluded.contains(parent) {
            return true;
        }
        current = parent;
    }
    false
}

fn path_conflict_reason(branch: &[&FilterRule]) -> Option<String> {
    let mut required_prefixes = Vec::new();
    let mut required_exact: Option<String> = None;
    let mut excluded_prefixes = Vec::new();
    let mut excluded_exact = HashSet::new();
    let mut required_in_lists = Vec::new();

    for rule in branch {
        if rule.field != FilterField::Path || rule.value.max_path_depth().is_some() {
            continue;
        }
        match rule.op {
            FilterOperator::StartsWith => {
                let p = normalize_dnf_path(rule.value.string_value());
                if !p.is_empty() {
                    required_prefixes.push(p);
                }
            }
            FilterOperator::Equals => {
                let p = normalize_dnf_path(rule.value.string_value());
                if !p.is_empty() {
                    if let Some(existing) = &required_exact
                        && existing != &p
                    {
                        return Some(format!("path cannot equal both '/{existing}' and '/{p}'"));
                    }
                    required_exact = Some(p);
                }
            }
            FilterOperator::NotEquals => {
                let p = normalize_dnf_path(rule.value.string_value());
                if !p.is_empty() {
                    excluded_exact.insert(p);
                }
            }
            FilterOperator::InList => {
                let list: Vec<String> = rule
                    .value
                    .list_values()
                    .into_iter()
                    .map(normalize_dnf_path)
                    .filter(|s| !s.is_empty())
                    .collect();
                if !list.is_empty() {
                    required_in_lists.push(list);
                }
            }
            FilterOperator::NotInList => {
                let list: Vec<String> = rule
                    .value
                    .list_values()
                    .into_iter()
                    .map(normalize_dnf_path)
                    .filter(|s| !s.is_empty())
                    .collect();
                excluded_prefixes.extend(list);
            }
            _ => {}
        }
    }

    for i in 0..required_prefixes.len() {
        for j in (i + 1)..required_prefixes.len() {
            let a = &required_prefixes[i];
            let b = &required_prefixes[j];
            if !is_path_under(a, b) && !is_path_under(b, a) {
                return Some(format!("path cannot be under both '/{a}' and '/{b}'"));
            }
        }
    }

    let deepest_required = required_prefixes
        .iter()
        .max_by_key(|p| p.len())
        .map(String::as_str)
        .unwrap_or("");

    if let Some(exact) = &required_exact {
        if !is_path_under(exact, deepest_required) {
            return Some(format!(
                "path '/{exact}' is not under '/{deepest_required}'"
            ));
        }
        if excluded_exact.contains(exact) {
            return Some(format!("path '/{exact}' is excluded"));
        }
        if let Some(ex) = excluded_prefixes.iter().find(|ex| is_path_under(exact, ex)) {
            return Some(format!("path '/{exact}' is excluded by '/{ex}'"));
        }
    } else if !deepest_required.is_empty()
        && let Some(ex) = excluded_prefixes
            .iter()
            .find(|ex| is_path_under(deepest_required, ex))
    {
        return Some(format!("path '/{deepest_required}' is excluded by '/{ex}'"));
    }

    let excluded_set: HashSet<String> = excluded_prefixes.into_iter().collect();
    for list in &required_in_lists {
        let any_compatible = list.iter().any(|candidate| {
            let prefix_ok = deepest_required.is_empty()
                || is_path_under(candidate, deepest_required)
                || is_path_under(deepest_required, candidate);
            let exact_ok = required_exact
                .as_deref()
                .is_none_or(|ex| is_path_under(ex, candidate));
            let not_excluded = !is_path_excluded(candidate, &excluded_set);
            prefix_ok && exact_ok && not_excluded
        });
        if !any_compatible {
            return Some(
                "required path filter conflicts with excluded or narrowed paths".to_owned(),
            );
        }
    }
    None
}

fn property_conflict_reason(rule: &FilterRule, constraint: &ColumnConstraint) -> Option<String> {
    let key = constraint.display_key();
    match constraint {
        ColumnConstraint::Empty { .. } => match rule.op {
            FilterOperator::Exists => Some(format!(
                "'{key}' must be empty, but the view requires '{key}' to be set"
            )),
            FilterOperator::Equals => {
                let val = rule.value.string_value().trim();
                (!val.is_empty()).then(|| {
                    format!("'{key}' must be empty, but the view requires '{key}' = '{val}'")
                })
            }
            FilterOperator::Contains | FilterOperator::StartsWith => {
                let val = rule.value.string_value().trim();
                (!val.is_empty()).then(|| {
                    format!("'{key}' must be empty, but the view requires '{key}' to match '{val}'")
                })
            }
            FilterOperator::InList => {
                let has_non_empty = rule
                    .value
                    .trimmed_list_values()
                    .into_iter()
                    .next()
                    .is_some();
                has_non_empty.then(|| {
                    format!("'{key}' must be empty, but the view requires '{key}' to be set")
                })
            }
            _ => None,
        },
        ColumnConstraint::Value { value: col_val, .. } => {
            let lower_col = col_val.to_lowercase();
            match rule.op {
                FilterOperator::IsEmpty => Some(format!(
                    "'{key}' = '{col_val}' conflicts with the view requiring '{key}' to be empty"
                )),
                FilterOperator::Equals => {
                    let val = rule.value.string_value().trim();
                    (!val.is_empty() && val.to_lowercase() != lower_col).then(|| {
                        format!(
                            "'{key}' = '{col_val}' conflicts with the view requiring '{key}' = '{val}'"
                        )
                    })
                }
                FilterOperator::NotEquals => {
                    let val = rule.value.string_value().trim();
                    (!val.is_empty() && val.to_lowercase() == lower_col)
                        .then(|| format!("'{key}' = '{col_val}' is excluded by the view"))
                }
                FilterOperator::InList => {
                    let list = rule.value.trimmed_list_values();
                    (!list.is_empty() && !list.iter().any(|v| v.to_lowercase() == lower_col))
                        .then(|| format!("'{key}' = '{col_val}' is not allowed by the view filter"))
                }
                FilterOperator::NotInList => {
                    let list = rule.value.trimmed_list_values();
                    list.iter()
                        .any(|v| v.to_lowercase() == lower_col)
                        .then(|| format!("'{key}' = '{col_val}' is excluded by the view filter"))
                }
                FilterOperator::Contains => {
                    let val = rule.value.string_value().trim();
                    (!val.is_empty() && !lower_col.contains(&val.to_lowercase()))
                        .then(|| format!("'{key}' = '{col_val}' does not contain '{val}'"))
                }
                FilterOperator::StartsWith => {
                    let val = rule.value.string_value().trim();
                    (!val.is_empty() && !lower_col.starts_with(&val.to_lowercase()))
                        .then(|| format!("'{key}' = '{col_val}' does not start with '{val}'"))
                }
                _ => None,
            }
        }
        ColumnConstraint::CurrentUser { .. } => (rule.op == FilterOperator::IsEmpty).then(|| {
            format!("'{key}' requires current user, but the view requires '{key}' to be empty")
        }),
    }
}

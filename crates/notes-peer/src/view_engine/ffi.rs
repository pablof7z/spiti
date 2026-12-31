//! UniFFI records, enums, flat FilterTree arena conversions, `LocalNotes` methods,
//! and exported free functions for the canonical Rust ViewEngine.

use std::collections::{HashMap, HashSet};

use crate::{
    LocalNotes,
    logical_path::LogicalPath,
    markdown::DocumentKind,
    property_schema::{FfiPropertyType, PropertyObservation, normalize_property_key_str},
    view_engine::{
        ViewEngineError, calendar, deps, eval, filter, kanban, planner, schema, sort, todos,
    },
    workspace_path::WorkspacePath,
};

// MARK: - Core Enums & Records

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiViewPresentation {
    Notes,
    Todos,
    Calendar,
    Contacts,
    Kanban,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiNotesViewLayout {
    List,
    Cards,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiTodoViewLayout {
    Nested,
    Grouped,
    List,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiCalendarViewLayout {
    Month,
    Agenda,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiSortDirection {
    Asc,
    Desc,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiSortKey {
    Title,
    CreatedAt,
    UpdatedAt,
    LastPresence,
    MatchingCount,
    Property { key: String },
}

#[derive(Clone, Debug, PartialEq, Eq, Hash, uniffi::Record)]
pub struct FfiSortClause {
    pub key: FfiSortKey,
    pub direction: FfiSortDirection,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash, uniffi::Record)]
pub struct FfiSortSpec {
    pub clauses: Vec<FfiSortClause>,
    pub limit: Option<u32>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiSortableItem {
    pub title: String,
    pub canonical_path: String,
    pub created_at_ms: Option<i64>,
    pub updated_at_ms: Option<i64>,
    pub last_presence_ms: Option<i64>,
    pub matching_count: Option<u32>,
    pub resolved_properties: HashMap<String, PropertyObservation>,
    pub member_display_names: HashMap<String, String>,
}

// MARK: - Flat UniFFI-Safe Filter Tree Arena

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiFilterMatchMode {
    All,
    Any,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiFilterField {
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
    Property { key: String },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiFilterOperator {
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

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiRelativeDateUnit {
    Minutes,
    Hours,
    Days,
    Weeks,
    Months,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiRelativeDateDirection {
    Ago,
    FromNow,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiDateFilterPreset {
    Overdue,
    Today,
    Next7Days,
    Past7Days,
    HasDate,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiRelativeWindowDirection {
    Past,
    Next,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiFilterDateValue {
    Absolute {
        iso: String,
    },
    RelativeDays {
        days: i32,
    },
    Relative {
        amount: u32,
        unit: FfiRelativeDateUnit,
        direction: FfiRelativeDateDirection,
    },
    Window {
        direction: FfiRelativeWindowDirection,
        days: u32,
    },
    Preset {
        preset: FfiDateFilterPreset,
    },
}

#[derive(Clone, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiFilterValue {
    None,
    Str { value: String },
    StringList { values: Vec<String> },
    BoundedPaths { paths: Vec<String>, max_depth: i32 },
    Date { value: FfiFilterDateValue },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiFilterChildRef {
    Group { index: u32 },
    Rule { index: u32 },
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiFilterRuleNode {
    pub id: String,
    pub field: FfiFilterField,
    pub op: FfiFilterOperator,
    pub value: FfiFilterValue,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiFilterGroupNode {
    pub id: String,
    pub match_mode: FfiFilterMatchMode,
    pub children: Vec<FfiFilterChildRef>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiFilterTree {
    pub root_group_index: u32,
    pub groups: Vec<FfiFilterGroupNode>,
    pub rules: Vec<FfiFilterRuleNode>,
}

// MARK: - Kanban, Eval Options & Result Records

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiKanbanColumnColor {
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

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiKanbanChildNotesMode {
    Separate,
    Grouped,
    Hidden,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum FfiKanbanColumnWriteAction {
    SetProperty { key: String, value: String },
    RemoveProperty { key: String },
    SetPropertyToCurrentUser { key: String },
    AddTags { tags: Vec<String> },
    MoveToDirectory { directory: String },
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiKanbanColumn {
    pub id: String,
    pub title: String,
    pub color: FfiKanbanColumnColor,
    pub starts_folded: bool,
    pub is_fallback: bool,
    pub filter: FfiFilterTree,
    pub child_property_key: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiKanbanBoardConfig {
    pub columns: Vec<FfiKanbanColumn>,
    pub child_notes: FfiKanbanChildNotesMode,
    pub open_target: String,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiViewDocument {
    pub id: String,
    pub title: String,
    pub icon: Option<String>,
    pub extends_path: Option<String>,
    pub filter: FfiFilterTree,
    pub sort: FfiSortSpec,
    pub view_as: FfiViewPresentation,
    pub notes_layout: FfiNotesViewLayout,
    pub todo_layout: FfiTodoViewLayout,
    pub calendar_layout: FfiCalendarViewLayout,
    pub kanban_config: Option<FfiKanbanBoardConfig>,
    pub show_matching_count: bool,
    pub show_unread_indicator: bool,
    pub row_properties: Option<Vec<String>>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiLiveNoteProperties {
    pub storage_path: String,
    pub properties: HashMap<String, PropertyObservation>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiNotePresence {
    pub storage_path: String,
    pub active_count: u32,
    pub last_seen_ms: i64,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiRetainedTodo {
    pub id: String,
    pub page_path: String,
    pub display_text: String,
    pub line_location: u32,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiPageTodoSignature {
    pub id: String,
    pub display_text: String,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiRetainedCalendarItem {
    pub id: String,
    pub page_path: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct FfiStickyRetentionInput {
    pub retained_entry_paths: Vec<String>,
    pub retained_todos: Vec<FfiRetainedTodo>,
    pub last_page_todo_signatures: HashMap<String, Vec<FfiPageTodoSignature>>,
    pub retained_calendar_items: Vec<FfiRetainedCalendarItem>,
}

#[derive(Clone, Debug, Default, uniffi::Record)]
pub struct FfiViewEvalOptions {
    pub extra_search_text: String,
    pub restriction: Option<FfiFilterTree>,
    pub current_member_id_override: Option<String>,
    pub current_member_names_override: Vec<String>,
    pub presence_override: Option<Vec<FfiNotePresence>>,
    pub live_properties: Vec<FfiLiveNoteProperties>,
    pub available_live_property_keys: Vec<String>,
    pub unseen_paths: Vec<String>,
    pub hidden_path_prefixes: Vec<String>,
    pub include_hidden: bool,
    pub include_view_notes: bool,
    pub excluding_host_path: Option<String>,
    pub candidate_path: Option<String>,
    pub sticky_retention: Option<FfiStickyRetentionInput>,
    pub uses_sort: bool,
    pub time_zone: Option<String>,
    pub now_ms: Option<i64>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiViewEntry {
    pub storage_path: String,
    pub logical_path: String,
    pub title: String,
    pub display_title: String,
    pub preview: Option<String>,
    pub short_description: Option<String>,
    pub description: Option<String>,
    pub icon: Option<String>,
    pub document_kind: DocumentKind,
    pub directory_label: Option<String>,
    pub tags: Vec<String>,
    pub frontmatter_properties: HashMap<String, String>,
    pub created_at_ms: Option<i64>,
    pub updated_at_ms: i64,
    pub is_archived: bool,
    pub is_pinned: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiViewTodoItem {
    pub id: String,
    pub page_path: String,
    pub line_location: u32,
    pub occurrence_index: u32,
    pub indent_level: u32,
    pub raw_line_text: String,
    pub raw_content: String,
    pub display_text: String,
    pub is_checked: bool,
    pub parent_id: Option<String>,
    pub sibling_group: String,
    pub link_target: Option<String>,
    pub linked_note_title: Option<String>,
    pub linked_note_path: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiViewTodoPageGroup {
    pub page_path: String,
    pub logical_path: String,
    pub title: String,
    pub icon: Option<String>,
    pub document_kind: DocumentKind,
    pub directory_label: Option<String>,
    pub updated_at_ms: i64,
    pub items: Vec<FfiViewTodoItem>,
    pub completed_items: Vec<FfiViewTodoItem>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiViewCalendarItem {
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
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiKanbanChildCard {
    pub entry: FfiViewEntry,
    pub property_value: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiKanbanCard {
    pub entry: FfiViewEntry,
    pub children: Vec<FfiKanbanChildCard>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiKanbanColumnBucket {
    pub id: String,
    pub column: Option<FfiKanbanColumn>,
    pub title: String,
    pub color: FfiKanbanColumnColor,
    pub is_catch_all: bool,
    pub starts_folded: bool,
    pub cards: Vec<FfiKanbanCard>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiKanbanBoardResult {
    pub buckets: Vec<FfiKanbanColumnBucket>,
    pub total_visible_count: u32,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiViewEvaluationResult {
    pub entries: Vec<FfiViewEntry>,
    pub todo_groups: Vec<FfiViewTodoPageGroup>,
    pub calendar_items: Vec<FfiViewCalendarItem>,
    pub kanban_board: Option<FfiKanbanBoardResult>,
    pub matching_note_paths: Vec<String>,
    pub matching_count: u32,
    pub has_unread: bool,
    pub non_matching_entry_paths: Vec<String>,
    pub non_matching_todo_ids: Vec<String>,
    pub non_matching_todo_group_paths: Vec<String>,
    pub non_matching_calendar_ids: Vec<String>,
    pub page_todo_signatures: HashMap<String, Vec<FfiPageTodoSignature>>,
    pub execution_error: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiResolvedViewEvaluation {
    pub resolved_view: FfiViewDocument,
    pub base_view_path: Option<String>,
    pub has_inline_overrides: bool,
    pub result: FfiViewEvaluationResult,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiViewSidebarSummary {
    pub view_id: String,
    pub matching_count: u32,
    pub has_unread: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FfiViewLiveDependency {
    pub referenced_property_keys: Vec<String>,
    pub depends_on_presence_info: bool,
    pub path_scope_prefixes: Option<Vec<String>>,
}

// MARK: - Conversions (Internal <-> FFI)

impl From<FfiStickyRetentionInput> for eval::StickyRetentionInput {
    fn from(s: FfiStickyRetentionInput) -> Self {
        Self {
            retained_entry_paths: s.retained_entry_paths,
            retained_todos: s
                .retained_todos
                .into_iter()
                .map(|t| eval::RetainedTodoInput {
                    id: t.id,
                    page_path: t.page_path,
                    display_text: t.display_text,
                    line_location: t.line_location,
                })
                .collect(),
            last_page_todo_signatures: s
                .last_page_todo_signatures
                .into_iter()
                .map(|(k, v)| {
                    (
                        k,
                        v.into_iter()
                            .map(|sig| eval::PageTodoSignature {
                                id: sig.id,
                                display_text: sig.display_text,
                            })
                            .collect(),
                    )
                })
                .collect(),
            retained_calendar_items: s
                .retained_calendar_items
                .into_iter()
                .map(|c| eval::RetainedCalendarInput {
                    id: c.id,
                    page_path: c.page_path,
                })
                .collect(),
        }
    }
}

pub fn filter_group_to_ffi(group: &filter::FilterGroup) -> FfiFilterTree {
    let mut groups = Vec::new();
    let mut rules = Vec::new();
    fn visit(
        g: &filter::FilterGroup,
        groups: &mut Vec<FfiFilterGroupNode>,
        rules: &mut Vec<FfiFilterRuleNode>,
    ) -> u32 {
        let my_idx = groups.len() as u32;
        groups.push(FfiFilterGroupNode {
            id: g.id.clone(),
            match_mode: match g.match_mode {
                filter::FilterMatchMode::All => FfiFilterMatchMode::All,
                filter::FilterMatchMode::Any => FfiFilterMatchMode::Any,
            },
            children: Vec::new(),
        });
        let mut child_refs = Vec::with_capacity(g.children.len());
        for child in &g.children {
            match child {
                filter::FilterNode::Group(sub) => {
                    let sub_idx = visit(sub, groups, rules);
                    child_refs.push(FfiFilterChildRef::Group { index: sub_idx });
                }
                filter::FilterNode::Rule(r) => {
                    let rule_idx = rules.len() as u32;
                    rules.push(rule_to_ffi(r));
                    child_refs.push(FfiFilterChildRef::Rule { index: rule_idx });
                }
            }
        }
        groups[my_idx as usize].children = child_refs;
        my_idx
    }
    let root_group_index = visit(group, &mut groups, &mut rules);
    FfiFilterTree {
        root_group_index,
        groups,
        rules,
    }
}

pub fn filter_group_from_ffi(tree: &FfiFilterTree) -> Result<filter::FilterGroup, ViewEngineError> {
    if tree.groups.is_empty() {
        return Ok(filter::FilterGroup::default());
    }
    let mut visiting = HashSet::new();
    build_group_from_arena(tree, tree.root_group_index, &mut visiting)
}

fn build_group_from_arena(
    tree: &FfiFilterTree,
    idx: u32,
    visiting: &mut HashSet<u32>,
) -> Result<filter::FilterGroup, ViewEngineError> {
    if !visiting.insert(idx) {
        return Err(ViewEngineError::invalid("Filter tree contains a cycle."));
    }
    let node = tree
        .groups
        .get(idx as usize)
        .ok_or_else(|| ViewEngineError::invalid("Filter tree group index out of bounds."))?;
    let mut children = Vec::with_capacity(node.children.len());
    for child in &node.children {
        match *child {
            FfiFilterChildRef::Group { index } => {
                children.push(filter::FilterNode::Group(build_group_from_arena(
                    tree, index, visiting,
                )?));
            }
            FfiFilterChildRef::Rule { index } => {
                let r = tree.rules.get(index as usize).ok_or_else(|| {
                    ViewEngineError::invalid("Filter tree rule index out of bounds.")
                })?;
                children.push(filter::FilterNode::Rule(rule_from_ffi(r)));
            }
        }
    }
    visiting.remove(&idx);
    Ok(filter::FilterGroup {
        id: node.id.clone(),
        match_mode: match node.match_mode {
            FfiFilterMatchMode::All => filter::FilterMatchMode::All,
            FfiFilterMatchMode::Any => filter::FilterMatchMode::Any,
        },
        children,
    })
}

fn rule_to_ffi(r: &filter::FilterRule) -> FfiFilterRuleNode {
    FfiFilterRuleNode {
        id: r.id.clone(),
        field: match &r.field {
            filter::FilterField::Type => FfiFilterField::Type,
            filter::FilterField::Status => FfiFilterField::Status,
            filter::FilterField::Mentions => FfiFilterField::Mentions,
            filter::FilterField::Path => FfiFilterField::Path,
            filter::FilterField::Tags => FfiFilterField::Tags,
            filter::FilterField::CreatedAt => FfiFilterField::CreatedAt,
            filter::FilterField::UpdatedAt => FfiFilterField::UpdatedAt,
            filter::FilterField::Presence => FfiFilterField::Presence,
            filter::FilterField::LastPresence => FfiFilterField::LastPresence,
            filter::FilterField::Text => FfiFilterField::Text,
            filter::FilterField::Property(k) => FfiFilterField::Property { key: k.clone() },
        },
        op: match r.op {
            filter::FilterOperator::Equals => FfiFilterOperator::Equals,
            filter::FilterOperator::NotEquals => FfiFilterOperator::NotEquals,
            filter::FilterOperator::InList => FfiFilterOperator::InList,
            filter::FilterOperator::NotInList => FfiFilterOperator::NotInList,
            filter::FilterOperator::StartsWith => FfiFilterOperator::StartsWith,
            filter::FilterOperator::Contains => FfiFilterOperator::Contains,
            filter::FilterOperator::LessThan => FfiFilterOperator::LessThan,
            filter::FilterOperator::LessThanOrEqual => FfiFilterOperator::LessThanOrEqual,
            filter::FilterOperator::GreaterThan => FfiFilterOperator::GreaterThan,
            filter::FilterOperator::GreaterThanOrEqual => FfiFilterOperator::GreaterThanOrEqual,
            filter::FilterOperator::Exists => FfiFilterOperator::Exists,
            filter::FilterOperator::IsEmpty => FfiFilterOperator::IsEmpty,
        },
        value: match &r.value {
            filter::FilterValue::None => FfiFilterValue::None,
            filter::FilterValue::Str(s) => FfiFilterValue::Str { value: s.clone() },
            filter::FilterValue::StringList(v) => FfiFilterValue::StringList { values: v.clone() },
            filter::FilterValue::BoundedPaths(b) => FfiFilterValue::BoundedPaths {
                paths: b.paths.clone(),
                max_depth: b.max_depth,
            },
            filter::FilterValue::Date(d) => FfiFilterValue::Date {
                value: match d {
                    filter::FilterDateValue::Absolute(iso) => {
                        FfiFilterDateValue::Absolute { iso: iso.clone() }
                    }
                    filter::FilterDateValue::RelativeDays(days) => {
                        FfiFilterDateValue::RelativeDays { days: *days }
                    }
                    filter::FilterDateValue::Relative {
                        amount,
                        unit,
                        direction,
                    } => FfiFilterDateValue::Relative {
                        amount: *amount,
                        unit: match unit {
                            filter::RelativeDateUnit::Minutes => FfiRelativeDateUnit::Minutes,
                            filter::RelativeDateUnit::Hours => FfiRelativeDateUnit::Hours,
                            filter::RelativeDateUnit::Days => FfiRelativeDateUnit::Days,
                            filter::RelativeDateUnit::Weeks => FfiRelativeDateUnit::Weeks,
                            filter::RelativeDateUnit::Months => FfiRelativeDateUnit::Months,
                        },
                        direction: match direction {
                            filter::RelativeDateDirection::Ago => FfiRelativeDateDirection::Ago,
                            filter::RelativeDateDirection::FromNow => {
                                FfiRelativeDateDirection::FromNow
                            }
                        },
                    },
                    filter::FilterDateValue::Window(w) => FfiFilterDateValue::Window {
                        direction: match w.direction {
                            filter::RelativeWindowDirection::Past => {
                                FfiRelativeWindowDirection::Past
                            }
                            filter::RelativeWindowDirection::Next => {
                                FfiRelativeWindowDirection::Next
                            }
                        },
                        days: w.days,
                    },
                    filter::FilterDateValue::Preset(p) => FfiFilterDateValue::Preset {
                        preset: match p {
                            filter::DateFilterPreset::Overdue => FfiDateFilterPreset::Overdue,
                            filter::DateFilterPreset::Today => FfiDateFilterPreset::Today,
                            filter::DateFilterPreset::Next7Days => FfiDateFilterPreset::Next7Days,
                            filter::DateFilterPreset::Past7Days => FfiDateFilterPreset::Past7Days,
                            filter::DateFilterPreset::HasDate => FfiDateFilterPreset::HasDate,
                        },
                    },
                },
            },
        },
    }
}

fn rule_from_ffi(r: &FfiFilterRuleNode) -> filter::FilterRule {
    filter::FilterRule {
        id: r.id.clone(),
        field: match &r.field {
            FfiFilterField::Type => filter::FilterField::Type,
            FfiFilterField::Status => filter::FilterField::Status,
            FfiFilterField::Mentions => filter::FilterField::Mentions,
            FfiFilterField::Path => filter::FilterField::Path,
            FfiFilterField::Tags => filter::FilterField::Tags,
            FfiFilterField::CreatedAt => filter::FilterField::CreatedAt,
            FfiFilterField::UpdatedAt => filter::FilterField::UpdatedAt,
            FfiFilterField::Presence => filter::FilterField::Presence,
            FfiFilterField::LastPresence => filter::FilterField::LastPresence,
            FfiFilterField::Text => filter::FilterField::Text,
            FfiFilterField::Property { key } => filter::FilterField::Property(key.clone()),
        },
        op: match r.op {
            FfiFilterOperator::Equals => filter::FilterOperator::Equals,
            FfiFilterOperator::NotEquals => filter::FilterOperator::NotEquals,
            FfiFilterOperator::InList => filter::FilterOperator::InList,
            FfiFilterOperator::NotInList => filter::FilterOperator::NotInList,
            FfiFilterOperator::StartsWith => filter::FilterOperator::StartsWith,
            FfiFilterOperator::Contains => filter::FilterOperator::Contains,
            FfiFilterOperator::LessThan => filter::FilterOperator::LessThan,
            FfiFilterOperator::LessThanOrEqual => filter::FilterOperator::LessThanOrEqual,
            FfiFilterOperator::GreaterThan => filter::FilterOperator::GreaterThan,
            FfiFilterOperator::GreaterThanOrEqual => filter::FilterOperator::GreaterThanOrEqual,
            FfiFilterOperator::Exists => filter::FilterOperator::Exists,
            FfiFilterOperator::IsEmpty => filter::FilterOperator::IsEmpty,
        },
        value: match &r.value {
            FfiFilterValue::None => filter::FilterValue::None,
            FfiFilterValue::Str { value } => filter::FilterValue::Str(value.clone()),
            FfiFilterValue::StringList { values } => {
                filter::FilterValue::StringList(values.clone())
            }
            FfiFilterValue::BoundedPaths { paths, max_depth } => {
                filter::FilterValue::BoundedPaths(filter::BoundedPathFilter {
                    paths: paths.clone(),
                    max_depth: *max_depth,
                })
            }
            FfiFilterValue::Date { value } => filter::FilterValue::Date(match value {
                FfiFilterDateValue::Absolute { iso } => {
                    filter::FilterDateValue::Absolute(iso.clone())
                }
                FfiFilterDateValue::RelativeDays { days } => {
                    filter::FilterDateValue::RelativeDays(*days)
                }
                FfiFilterDateValue::Relative {
                    amount,
                    unit,
                    direction,
                } => filter::FilterDateValue::Relative {
                    amount: *amount,
                    unit: match unit {
                        FfiRelativeDateUnit::Minutes => filter::RelativeDateUnit::Minutes,
                        FfiRelativeDateUnit::Hours => filter::RelativeDateUnit::Hours,
                        FfiRelativeDateUnit::Days => filter::RelativeDateUnit::Days,
                        FfiRelativeDateUnit::Weeks => filter::RelativeDateUnit::Weeks,
                        FfiRelativeDateUnit::Months => filter::RelativeDateUnit::Months,
                    },
                    direction: match direction {
                        FfiRelativeDateDirection::Ago => filter::RelativeDateDirection::Ago,
                        FfiRelativeDateDirection::FromNow => filter::RelativeDateDirection::FromNow,
                    },
                },
                FfiFilterDateValue::Window { direction, days } => {
                    filter::FilterDateValue::Window(filter::RelativeDateWindow {
                        direction: match direction {
                            FfiRelativeWindowDirection::Past => {
                                filter::RelativeWindowDirection::Past
                            }
                            FfiRelativeWindowDirection::Next => {
                                filter::RelativeWindowDirection::Next
                            }
                        },
                        days: *days,
                    })
                }
                FfiFilterDateValue::Preset { preset } => {
                    filter::FilterDateValue::Preset(match preset {
                        FfiDateFilterPreset::Overdue => filter::DateFilterPreset::Overdue,
                        FfiDateFilterPreset::Today => filter::DateFilterPreset::Today,
                        FfiDateFilterPreset::Next7Days => filter::DateFilterPreset::Next7Days,
                        FfiDateFilterPreset::Past7Days => filter::DateFilterPreset::Past7Days,
                        FfiDateFilterPreset::HasDate => filter::DateFilterPreset::HasDate,
                    })
                }
            }),
        },
    }
}

fn sort_spec_to_ffi(s: &sort::SortSpec) -> FfiSortSpec {
    FfiSortSpec {
        clauses: s
            .clauses
            .iter()
            .map(|c| FfiSortClause {
                key: match &c.key {
                    sort::SortKey::Title => FfiSortKey::Title,
                    sort::SortKey::CreatedAt => FfiSortKey::CreatedAt,
                    sort::SortKey::UpdatedAt => FfiSortKey::UpdatedAt,
                    sort::SortKey::LastPresence => FfiSortKey::LastPresence,
                    sort::SortKey::MatchingCount => FfiSortKey::MatchingCount,
                    sort::SortKey::Property(k) => FfiSortKey::Property { key: k.clone() },
                },
                direction: match c.direction {
                    sort::SortDirection::Asc => FfiSortDirection::Asc,
                    sort::SortDirection::Desc => FfiSortDirection::Desc,
                },
            })
            .collect(),
        limit: s.limit,
    }
}

fn sort_spec_from_ffi(s: &FfiSortSpec) -> sort::SortSpec {
    let clauses = s
        .clauses
        .iter()
        .map(|c| sort::SortClause {
            key: match &c.key {
                FfiSortKey::Title => sort::SortKey::Title,
                FfiSortKey::CreatedAt => sort::SortKey::CreatedAt,
                FfiSortKey::UpdatedAt => sort::SortKey::UpdatedAt,
                FfiSortKey::LastPresence => sort::SortKey::LastPresence,
                FfiSortKey::MatchingCount => sort::SortKey::MatchingCount,
                FfiSortKey::Property { key } => sort::SortKey::Property(key.clone()),
            },
            direction: match c.direction {
                FfiSortDirection::Asc => sort::SortDirection::Asc,
                FfiSortDirection::Desc => sort::SortDirection::Desc,
            },
        })
        .collect();
    sort::SortSpec::new(clauses, s.limit)
}

fn kanban_col_color_to_ffi(c: kanban::KanbanColumnColor) -> FfiKanbanColumnColor {
    match c {
        kanban::KanbanColumnColor::Blue => FfiKanbanColumnColor::Blue,
        kanban::KanbanColumnColor::Indigo => FfiKanbanColumnColor::Indigo,
        kanban::KanbanColumnColor::Purple => FfiKanbanColumnColor::Purple,
        kanban::KanbanColumnColor::Pink => FfiKanbanColumnColor::Pink,
        kanban::KanbanColumnColor::Red => FfiKanbanColumnColor::Red,
        kanban::KanbanColumnColor::Orange => FfiKanbanColumnColor::Orange,
        kanban::KanbanColumnColor::Yellow => FfiKanbanColumnColor::Yellow,
        kanban::KanbanColumnColor::Green => FfiKanbanColumnColor::Green,
        kanban::KanbanColumnColor::Teal => FfiKanbanColumnColor::Teal,
        kanban::KanbanColumnColor::Slate => FfiKanbanColumnColor::Slate,
    }
}

fn kanban_col_color_from_ffi(c: FfiKanbanColumnColor) -> kanban::KanbanColumnColor {
    match c {
        FfiKanbanColumnColor::Blue => kanban::KanbanColumnColor::Blue,
        FfiKanbanColumnColor::Indigo => kanban::KanbanColumnColor::Indigo,
        FfiKanbanColumnColor::Purple => kanban::KanbanColumnColor::Purple,
        FfiKanbanColumnColor::Pink => kanban::KanbanColumnColor::Pink,
        FfiKanbanColumnColor::Red => kanban::KanbanColumnColor::Red,
        FfiKanbanColumnColor::Orange => kanban::KanbanColumnColor::Orange,
        FfiKanbanColumnColor::Yellow => kanban::KanbanColumnColor::Yellow,
        FfiKanbanColumnColor::Green => kanban::KanbanColumnColor::Green,
        FfiKanbanColumnColor::Teal => kanban::KanbanColumnColor::Teal,
        FfiKanbanColumnColor::Slate => kanban::KanbanColumnColor::Slate,
    }
}

fn kanban_column_to_ffi(c: &kanban::KanbanColumn) -> FfiKanbanColumn {
    FfiKanbanColumn {
        id: c.id.clone(),
        title: c.title.clone(),
        color: kanban_col_color_to_ffi(c.color),
        starts_folded: c.starts_folded,
        is_fallback: c.is_fallback,
        filter: filter_group_to_ffi(&c.filter),
        child_property_key: c.child_property_key.clone(),
    }
}

fn kanban_column_from_ffi(c: &FfiKanbanColumn) -> Result<kanban::KanbanColumn, ViewEngineError> {
    Ok(kanban::KanbanColumn {
        id: c.id.clone(),
        title: c.title.clone(),
        color: kanban_col_color_from_ffi(c.color),
        starts_folded: c.starts_folded,
        is_fallback: c.is_fallback,
        filter: if c.is_fallback {
            filter::FilterGroup::default()
        } else {
            filter_group_from_ffi(&c.filter)?
        },
        child_property_key: c.child_property_key.clone(),
    })
}

fn view_doc_to_ffi(v: &schema::ViewDocument) -> FfiViewDocument {
    FfiViewDocument {
        id: v.id.clone(),
        title: v.title.clone(),
        icon: v.icon.clone(),
        extends_path: v.extends_path.clone(),
        filter: filter_group_to_ffi(&v.filter),
        sort: sort_spec_to_ffi(&v.sort),
        view_as: match v.view_as {
            schema::ViewPresentation::Notes => FfiViewPresentation::Notes,
            schema::ViewPresentation::Todos => FfiViewPresentation::Todos,
            schema::ViewPresentation::Calendar => FfiViewPresentation::Calendar,
            schema::ViewPresentation::Contacts => FfiViewPresentation::Contacts,
            schema::ViewPresentation::Kanban => FfiViewPresentation::Kanban,
        },
        notes_layout: match v.notes_layout {
            schema::NotesViewLayout::List => FfiNotesViewLayout::List,
            schema::NotesViewLayout::Cards => FfiNotesViewLayout::Cards,
        },
        todo_layout: match v.todo_layout {
            schema::TodoViewLayout::Nested => FfiTodoViewLayout::Nested,
            schema::TodoViewLayout::Grouped => FfiTodoViewLayout::Grouped,
            schema::TodoViewLayout::List => FfiTodoViewLayout::List,
        },
        calendar_layout: match v.calendar_layout {
            schema::CalendarViewLayout::Month => FfiCalendarViewLayout::Month,
            schema::CalendarViewLayout::Agenda => FfiCalendarViewLayout::Agenda,
        },
        kanban_config: v.kanban_config.as_ref().map(|kc| FfiKanbanBoardConfig {
            columns: kc.columns.iter().map(kanban_column_to_ffi).collect(),
            child_notes: match kc.child_notes {
                kanban::KanbanChildNotesMode::Separate => FfiKanbanChildNotesMode::Separate,
                kanban::KanbanChildNotesMode::Grouped => FfiKanbanChildNotesMode::Grouped,
                kanban::KanbanChildNotesMode::Hidden => FfiKanbanChildNotesMode::Hidden,
            },
            open_target: kc.open_target.clone(),
        }),
        show_matching_count: v.show_matching_count,
        show_unread_indicator: v.show_unread_indicator,
        row_properties: v.row_properties.clone(),
    }
}

fn view_doc_from_ffi(v: &FfiViewDocument) -> Result<schema::ViewDocument, ViewEngineError> {
    let kanban_config = match &v.kanban_config {
        None => None,
        Some(kc) => {
            let mut cols = Vec::with_capacity(kc.columns.len());
            for c in &kc.columns {
                cols.push(kanban_column_from_ffi(c)?);
            }
            Some(kanban::KanbanBoardConfig {
                columns: cols,
                child_notes: match kc.child_notes {
                    FfiKanbanChildNotesMode::Separate => kanban::KanbanChildNotesMode::Separate,
                    FfiKanbanChildNotesMode::Grouped => kanban::KanbanChildNotesMode::Grouped,
                    FfiKanbanChildNotesMode::Hidden => kanban::KanbanChildNotesMode::Hidden,
                },
                open_target: kc.open_target.clone(),
            })
        }
    };
    Ok(schema::ViewDocument {
        id: v.id.clone(),
        title: v.title.clone(),
        icon: v.icon.clone(),
        extends_path: v.extends_path.clone(),
        filter: filter_group_from_ffi(&v.filter)?,
        sort: sort_spec_from_ffi(&v.sort),
        view_as: match v.view_as {
            FfiViewPresentation::Notes => schema::ViewPresentation::Notes,
            FfiViewPresentation::Todos => schema::ViewPresentation::Todos,
            FfiViewPresentation::Calendar => schema::ViewPresentation::Calendar,
            FfiViewPresentation::Contacts => schema::ViewPresentation::Contacts,
            FfiViewPresentation::Kanban => schema::ViewPresentation::Kanban,
        },
        notes_layout: match v.notes_layout {
            FfiNotesViewLayout::List => schema::NotesViewLayout::List,
            FfiNotesViewLayout::Cards => schema::NotesViewLayout::Cards,
        },
        todo_layout: match v.todo_layout {
            FfiTodoViewLayout::Nested => schema::TodoViewLayout::Nested,
            FfiTodoViewLayout::Grouped => schema::TodoViewLayout::Grouped,
            FfiTodoViewLayout::List => schema::TodoViewLayout::List,
        },
        calendar_layout: match v.calendar_layout {
            FfiCalendarViewLayout::Month => schema::CalendarViewLayout::Month,
            FfiCalendarViewLayout::Agenda => schema::CalendarViewLayout::Agenda,
        },
        kanban_config,
        show_matching_count: v.show_matching_count,
        show_unread_indicator: v.show_unread_indicator,
        row_properties: v.row_properties.clone(),
    })
}

fn entry_to_ffi(e: eval::EvaluatedEntry) -> FfiViewEntry {
    FfiViewEntry {
        storage_path: e.storage_path,
        logical_path: e.logical_path,
        title: e.title,
        display_title: e.display_title,
        preview: e.preview,
        short_description: e.short_description,
        description: e.description,
        icon: e.icon,
        document_kind: e.document_kind,
        directory_label: e.directory_label,
        tags: e.tags,
        frontmatter_properties: e.frontmatter_properties,
        created_at_ms: e.created_at_ms,
        updated_at_ms: e.updated_at_ms,
        is_archived: e.is_archived,
        is_pinned: e.is_pinned,
    }
}

fn todo_item_to_ffi(t: todos::ExtractedTodoItem) -> FfiViewTodoItem {
    FfiViewTodoItem {
        id: t.id,
        page_path: t.page_path,
        line_location: t.line_location,
        occurrence_index: t.occurrence_index,
        indent_level: t.indent_level,
        raw_line_text: t.raw_line_text,
        raw_content: t.raw_content,
        display_text: t.display_text,
        is_checked: t.is_checked,
        parent_id: t.parent_id,
        sibling_group: t.sibling_group,
        link_target: t.link_target,
        linked_note_title: t.linked_note_title,
        linked_note_path: t.linked_note_path,
    }
}

fn eval_result_to_ffi(r: eval::ViewEvaluationResult) -> FfiViewEvaluationResult {
    FfiViewEvaluationResult {
        entries: r.entries.into_iter().map(entry_to_ffi).collect(),
        todo_groups: r
            .todo_groups
            .into_iter()
            .map(|g| FfiViewTodoPageGroup {
                page_path: g.page_path,
                logical_path: g.logical_path,
                title: g.title,
                icon: g.icon,
                document_kind: g.document_kind,
                directory_label: g.directory_label,
                updated_at_ms: g.updated_at_ms,
                items: g.items.into_iter().map(todo_item_to_ffi).collect(),
                completed_items: g
                    .completed_items
                    .into_iter()
                    .map(todo_item_to_ffi)
                    .collect(),
            })
            .collect(),
        calendar_items: r
            .calendar_items
            .into_iter()
            .map(|c: calendar::ExtractedCalendarItem| FfiViewCalendarItem {
                id: c.id,
                page_path: c.page_path,
                logical_path: c.logical_path,
                title: c.title,
                icon: c.icon,
                document_kind: c.document_kind,
                directory_label: c.directory_label,
                updated_at_ms: c.updated_at_ms,
                property_key: c.property_key,
                property_type: c.property_type,
                start_ms: c.start_ms,
                end_ms: c.end_ms,
                is_all_day: c.is_all_day,
            })
            .collect(),
        kanban_board: r.kanban_board.map(|b| FfiKanbanBoardResult {
            buckets: b
                .buckets
                .into_iter()
                .map(|bucket| FfiKanbanColumnBucket {
                    id: bucket.id,
                    column: bucket.column.as_ref().map(kanban_column_to_ffi),
                    title: bucket.title,
                    color: kanban_col_color_to_ffi(bucket.color),
                    is_catch_all: bucket.is_catch_all,
                    starts_folded: bucket.starts_folded,
                    cards: bucket
                        .cards
                        .into_iter()
                        .map(|card| FfiKanbanCard {
                            entry: entry_to_ffi(card.entry),
                            children: card
                                .children
                                .into_iter()
                                .map(|ch| FfiKanbanChildCard {
                                    entry: entry_to_ffi(ch.entry),
                                    property_value: ch.property_value,
                                })
                                .collect(),
                        })
                        .collect(),
                })
                .collect(),
            total_visible_count: b.total_visible_count,
        }),
        matching_note_paths: r.matching_note_paths,
        matching_count: r.matching_count,
        has_unread: r.has_unread,
        non_matching_entry_paths: r.non_matching_entry_paths,
        non_matching_todo_ids: r.non_matching_todo_ids,
        non_matching_todo_group_paths: r.non_matching_todo_group_paths,
        non_matching_calendar_ids: r.non_matching_calendar_ids,
        page_todo_signatures: r
            .page_todo_signatures
            .into_iter()
            .map(|(k, v)| {
                (
                    k,
                    v.into_iter()
                        .map(|sig| FfiPageTodoSignature {
                            id: sig.id,
                            display_text: sig.display_text,
                        })
                        .collect(),
                )
            })
            .collect(),
        execution_error: r.execution_error,
    }
}

// MARK: - UniFFI Exported Methods on `LocalNotes`

#[uniffi::export]
impl LocalNotes {
    pub fn evaluate_view(
        &self,
        view: FfiViewDocument,
        options: FfiViewEvalOptions,
    ) -> Result<FfiViewEvaluationResult, ViewEngineError> {
        let doc = view_doc_from_ffi(&view)?;
        let restriction = options
            .restriction
            .as_ref()
            .map(filter_group_from_ffi)
            .transpose()?;

        let mut store = self
            .store
            .lock()
            .map_err(|_| ViewEngineError::storage("failed to lock checkpoint store"))?;

        let live_keys = collect_live_property_keys(&options);
        let candidate_rooms = if options.candidate_path.is_some() {
            let catalog = store
                .file_catalog()
                .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
            candidate_rooms_for_path(&catalog, options.candidate_path.as_deref())
        } else if doc.view_as == schema::ViewPresentation::Notes
            && options.extra_search_text.trim().is_empty()
            && options.sticky_retention.is_none()
        {
            let eff = match &restriction {
                Some(r) => filter::conjoin_filters(doc.filter.clone(), r.clone()),
                None => doc.filter.clone(),
            };
            planner::plan_candidate_rooms(store.connection(), &eff, false, &live_keys)
        } else {
            None
        };

        let (workspace, _) =
            self.load_workspace_for_view_eval(&mut store, &options, candidate_rooms.as_ref())?;
        let res = workspace.evaluate(&doc, &options.extra_search_text, restriction.as_ref());
        Ok(eval_result_to_ffi(res))
    }

    pub fn evaluate_view_at_path(
        &self,
        view_path: String,
        options: FfiViewEvalOptions,
    ) -> Result<FfiResolvedViewEvaluation, ViewEngineError> {
        let restriction = options
            .restriction
            .as_ref()
            .map(filter_group_from_ffi)
            .transpose()?;

        let mut store = self
            .store
            .lock()
            .map_err(|_| ViewEngineError::storage("failed to lock checkpoint store"))?;
        let catalog = store
            .file_catalog()
            .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;

        let root_def = store
            .read_view_definition(&catalog, &view_path)
            .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?
            .ok_or_else(|| ViewEngineError::MissingView {
                path: view_path.clone(),
                detail: format!("View note not found at '{view_path}'"),
            })?;

        let root_source = schema::ViewDefinitionSource {
            path: root_def.path.clone(),
            markdown: root_def.text,
            directory: LogicalPath::parse(&root_def.directory).ok(),
        };
        let lookup = |target: &str| -> Option<schema::ViewDefinitionSource> {
            store
                .read_view_definition(&catalog, target)
                .ok()
                .flatten()
                .map(|d| schema::ViewDefinitionSource {
                    path: d.path,
                    markdown: d.text,
                    directory: LogicalPath::parse(&d.directory).ok(),
                })
        };
        let (resolved_view, base_view_path) =
            schema::resolve_execution_view(&root_source, &lookup)?;

        let candidate_rooms = candidate_rooms_for_path(&catalog, options.candidate_path.as_deref());
        let (workspace, _) =
            self.load_workspace_for_view_eval(&mut store, &options, candidate_rooms.as_ref())?;
        let res = workspace.evaluate(
            &resolved_view,
            &options.extra_search_text,
            restriction.as_ref(),
        );
        Ok(FfiResolvedViewEvaluation {
            resolved_view: view_doc_to_ffi(&resolved_view),
            base_view_path,
            has_inline_overrides: false,
            result: eval_result_to_ffi(res),
        })
    }

    pub fn evaluate_inline_view(
        &self,
        host_path: String,
        block_json: String,
        mut options: FfiViewEvalOptions,
    ) -> Result<FfiResolvedViewEvaluation, ViewEngineError> {
        let restriction = options
            .restriction
            .as_ref()
            .map(filter_group_from_ffi)
            .transpose()?;

        let mut store = self
            .store
            .lock()
            .map_err(|_| ViewEngineError::storage("failed to lock checkpoint store"))?;
        let catalog = store
            .file_catalog()
            .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;

        let host_directory = WorkspacePath::parse_normalized(&host_path)
            .ok()
            .and_then(|wp| {
                let comp = catalog.resolver().companion_dir_for_storage(&wp);
                if comp.is_empty() {
                    LogicalPath::parse("/").ok()
                } else {
                    LogicalPath::parse(&format!("/{comp}")).ok()
                }
            });

        let lookup = |target: &str| -> Option<schema::ViewDefinitionSource> {
            store
                .read_view_definition(&catalog, target)
                .ok()
                .flatten()
                .map(|d| schema::ViewDefinitionSource {
                    path: d.path,
                    markdown: d.text,
                    directory: LogicalPath::parse(&d.directory).ok(),
                })
        };

        let (resolved_view, base_view_path, has_inline_overrides) =
            schema::resolve_inline_view_block(
                &host_path,
                host_directory.as_ref(),
                &block_json,
                &lookup,
            )?;

        if options.excluding_host_path.is_none() {
            options.excluding_host_path = Some(host_path);
        }

        let candidate_rooms = candidate_rooms_for_path(&catalog, options.candidate_path.as_deref());
        let (workspace, _) =
            self.load_workspace_for_view_eval(&mut store, &options, candidate_rooms.as_ref())?;
        let res = workspace.evaluate(
            &resolved_view,
            &options.extra_search_text,
            restriction.as_ref(),
        );
        Ok(FfiResolvedViewEvaluation {
            resolved_view: view_doc_to_ffi(&resolved_view),
            base_view_path,
            has_inline_overrides,
            result: eval_result_to_ffi(res),
        })
    }

    pub fn evaluate_sidebar_summaries(
        &self,
        views: Vec<FfiViewDocument>,
        options: FfiViewEvalOptions,
    ) -> Result<Vec<FfiViewSidebarSummary>, ViewEngineError> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| ViewEngineError::storage("failed to lock checkpoint store"))?;
        let (workspace, _) = self.load_workspace_for_view_eval(&mut store, &options, None)?;

        let mut summaries = Vec::with_capacity(views.len());
        for ffi_view in &views {
            let doc = view_doc_from_ffi(ffi_view)?;
            if !doc.show_matching_count
                && (!doc.show_unread_indicator || options.unseen_paths.is_empty())
            {
                summaries.push(FfiViewSidebarSummary {
                    view_id: doc.id,
                    matching_count: 0,
                    has_unread: false,
                });
                continue;
            }
            let res = workspace.evaluate(&doc, "", None);
            summaries.push(FfiViewSidebarSummary {
                view_id: doc.id,
                matching_count: res.matching_count,
                has_unread: res.has_unread,
            });
        }
        Ok(summaries)
    }

    pub fn list_views(&self) -> Result<Vec<FfiViewDocument>, ViewEngineError> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| ViewEngineError::storage("failed to lock checkpoint store"))?;
        let views = self.list_view_documents_locked(&mut store)?;
        Ok(views.iter().map(view_doc_to_ffi).collect())
    }
}

fn candidate_rooms_for_path(
    catalog: &crate::checkpoint::FileCatalog,
    candidate_path: Option<&str>,
) -> Option<HashSet<String>> {
    let target = candidate_path?;
    let mut rooms = HashSet::new();
    if let Some(entry) = catalog
        .active()
        .find(|e| e.path.as_str().eq_ignore_ascii_case(target))
    {
        rooms.insert(entry.room.clone());
    }
    Some(rooms)
}

fn collect_live_property_keys(options: &FfiViewEvalOptions) -> HashSet<String> {
    let mut keys: HashSet<String> = options
        .available_live_property_keys
        .iter()
        .map(|k| normalize_property_key_str(k))
        .filter(|k| !k.is_empty())
        .collect();
    for entry in &options.live_properties {
        for k in entry.properties.keys() {
            let norm = normalize_property_key_str(k);
            if !norm.is_empty() {
                keys.insert(norm);
            }
        }
    }
    keys
}

// MARK: - UniFFI Exported Free Functions

#[uniffi::export]
pub fn sort_items(items: Vec<FfiSortableItem>, spec: FfiSortSpec) -> Vec<u32> {
    let parsed_spec = sort_spec_from_ffi(&spec);
    let projections: Vec<sort::SortableProjection<'_>> = items
        .iter()
        .map(|item| sort::SortableProjection {
            title: &item.title,
            canonical_path: &item.canonical_path,
            created_at_ms: item.created_at_ms,
            updated_at_ms: item.updated_at_ms,
            last_presence_ms: item.last_presence_ms,
            matching_count: item.matching_count,
            resolved_properties: Some(&item.resolved_properties),
            member_display_names: &item.member_display_names,
        })
        .collect();
    sort::sort_indices(&projections, &parsed_spec, chrono_tz::Tz::UTC)
}

#[uniffi::export]
pub fn parse_view_document(
    path: String,
    markdown: String,
    strict: bool,
) -> Result<FfiViewDocument, ViewEngineError> {
    let doc = schema::parse_view_document(&path, &markdown, strict)?;
    Ok(view_doc_to_ffi(&doc))
}

#[uniffi::export]
pub fn serialize_view_document(
    view: FfiViewDocument,
    existing_markdown: Option<String>,
) -> Result<String, ViewEngineError> {
    let doc = view_doc_from_ffi(&view)?;
    schema::serialize_view_document(&doc, existing_markdown.as_deref())
}

#[uniffi::export]
pub fn parse_inline_view_block(
    json: String,
    strict: bool,
) -> Result<FfiViewDocument, ViewEngineError> {
    let doc = schema::parse_inline_view_block(&json, strict)?;
    Ok(view_doc_to_ffi(&doc))
}

#[uniffi::export]
pub fn serialize_inline_view_block(view: FfiViewDocument) -> Result<String, ViewEngineError> {
    let doc = view_doc_from_ffi(&view)?;
    schema::serialize_inline_view_block(&doc)
}

#[uniffi::export]
pub fn extract_view_live_dependencies(
    view: FfiViewDocument,
) -> Result<FfiViewLiveDependency, ViewEngineError> {
    let doc = view_doc_from_ffi(&view)?;
    let dep = deps::extract_view_live_dependencies(&doc);
    Ok(FfiViewLiveDependency {
        referenced_property_keys: dep.referenced_property_keys,
        depends_on_presence_info: dep.depends_on_presence_info,
        path_scope_prefixes: dep.path_scope_prefixes,
    })
}

#[uniffi::export]
pub fn validate_kanban_columns(
    columns: Vec<FfiKanbanColumn>,
    view_filter: FfiFilterTree,
) -> Result<HashMap<String, String>, ViewEngineError> {
    let mut parsed_cols = Vec::with_capacity(columns.len());
    for c in &columns {
        parsed_cols.push(kanban_column_from_ffi(c)?);
    }
    let parsed_filter = filter_group_from_ffi(&view_filter)?;
    Ok(kanban::validate_kanban_columns(
        &parsed_cols,
        &parsed_filter,
    ))
}

#[uniffi::export]
pub fn extract_kanban_write_actions(
    column: FfiKanbanColumn,
) -> Result<Vec<FfiKanbanColumnWriteAction>, ViewEngineError> {
    let parsed = kanban_column_from_ffi(&column)?;
    Ok(kanban::extract_kanban_write_actions(&parsed)
        .into_iter()
        .map(|a| match a {
            kanban::KanbanColumnWriteAction::SetProperty { key, value } => {
                FfiKanbanColumnWriteAction::SetProperty { key, value }
            }
            kanban::KanbanColumnWriteAction::RemoveProperty { key } => {
                FfiKanbanColumnWriteAction::RemoveProperty { key }
            }
            kanban::KanbanColumnWriteAction::SetPropertyToCurrentUser { key } => {
                FfiKanbanColumnWriteAction::SetPropertyToCurrentUser { key }
            }
            kanban::KanbanColumnWriteAction::AddTags { tags } => {
                FfiKanbanColumnWriteAction::AddTags { tags }
            }
            kanban::KanbanColumnWriteAction::MoveToDirectory { directory } => {
                FfiKanbanColumnWriteAction::MoveToDirectory { directory }
            }
        })
        .collect())
}

#[uniffi::export]
pub fn parse_sort_spec(raw: String, strict: bool) -> Result<FfiSortSpec, ViewEngineError> {
    let spec = sort::SortSpec::parse_raw(&raw, strict)?;
    Ok(sort_spec_to_ffi(&spec))
}

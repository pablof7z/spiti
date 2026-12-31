//! Canonical `spiti-view` JSON schema, strict/lenient codec, 1-level `extends` resolution,
//! and Markdown serialization for standalone View notes and inline view blocks.

use std::collections::HashSet;

use serde_json::{Map, Value};

use crate::{
    logical_path::{LogicalPath, is_explicit_relative_path},
    markdown::{
        DocumentKind, fenced_markdown_body, fenced_markdown_body_range, frontmatter_metadata,
        split_verbatim_frontmatter, write_leading_h1,
    },
    property_schema::normalize_property_key_str,
    view_engine::{
        ViewEngineError,
        filter::{
            FilterGroup, conjoin_filters, parse_filter_group_json, prepare_filter,
            serialize_filter_group_json,
        },
        kanban::{
            KanbanBoardConfig, fizzy_defaults, parse_kanban_config_json,
            serialize_kanban_config_json,
        },
        sort::{SortSpec, parse_sort_spec_json, serialize_sort_spec_json, validated_limit},
    },
};

pub const VIEW_FENCE_LANGUAGE: &str = "spiti-view";
pub const DEFAULT_INLINE_LIMIT: u32 = 10;
pub const MIN_INLINE_LIMIT: u32 = 1;
pub const MAX_INLINE_LIMIT: u32 = 100;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ViewPresentation {
    Notes,
    Todos,
    Calendar,
    Contacts,
    Kanban,
}

impl ViewPresentation {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Notes => "notes",
            Self::Todos => "todos",
            Self::Calendar => "calendar",
            Self::Contacts => "contacts",
            Self::Kanban => "kanban",
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::Notes => "Notes",
            Self::Todos => "Todos",
            Self::Calendar => "Calendar",
            Self::Contacts => "Contacts",
            Self::Kanban => "Kanban",
        }
    }

    pub fn from_wire(s: &str) -> Result<Self, ViewEngineError> {
        match s {
            "notes" => Ok(Self::Notes),
            "todos" => Ok(Self::Todos),
            "calendar" => Ok(Self::Calendar),
            "contacts" => Ok(Self::Contacts),
            "kanban" => Ok(Self::Kanban),
            _ => Err(ViewEngineError::invalid(format!(
                "Unknown viewAs '{s}'. Use notes, todos, calendar, contacts, or kanban."
            ))),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum NotesViewLayout {
    List,
    Cards,
}

impl NotesViewLayout {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::List => "list",
            Self::Cards => "cards",
        }
    }

    pub fn from_wire(s: &str) -> Result<Self, ViewEngineError> {
        match s {
            "list" => Ok(Self::List),
            "cards" => Ok(Self::Cards),
            _ => Err(ViewEngineError::invalid(format!(
                "Unknown notesLayout '{s}'. Use list or cards."
            ))),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum TodoViewLayout {
    Nested,
    Grouped,
    List,
}

impl TodoViewLayout {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Nested => "nested",
            Self::Grouped => "grouped",
            Self::List => "list",
        }
    }

    pub fn from_wire(s: &str) -> Result<Self, ViewEngineError> {
        match s {
            "nested" => Ok(Self::Nested),
            "grouped" => Ok(Self::Grouped),
            "list" => Ok(Self::List),
            _ => Err(ViewEngineError::invalid(format!(
                "Unknown todoLayout '{s}'. Use nested, grouped, or list."
            ))),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum CalendarViewLayout {
    Month,
    Agenda,
}

impl CalendarViewLayout {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Month => "month",
            Self::Agenda => "agenda",
        }
    }

    pub fn from_wire(s: &str) -> Result<Self, ViewEngineError> {
        match s {
            "month" => Ok(Self::Month),
            "agenda" => Ok(Self::Agenda),
            _ => Err(ViewEngineError::invalid(format!(
                "Unknown calendarLayout '{s}'. Use month or agenda."
            ))),
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct BlockPayload {
    pub title: Option<String>,
    pub icon: Option<String>,
    pub extends_path: Option<String>,
    pub filter: Option<FilterGroup>,
    pub sort: Option<SortSpec>,
    pub view_as: Option<ViewPresentation>,
    pub notes_layout: Option<NotesViewLayout>,
    pub todo_layout: Option<TodoViewLayout>,
    pub calendar_layout: Option<CalendarViewLayout>,
    pub kanban_config: Option<KanbanBoardConfig>,
    pub show_matching_count: Option<bool>,
    pub show_unread_indicator: Option<bool>,
    pub row_properties: Option<Vec<String>>,
    pub limit: Option<u32>,
}

impl BlockPayload {
    pub fn clamped_limit(raw: u32) -> u32 {
        raw.clamp(MIN_INLINE_LIMIT, MAX_INLINE_LIMIT)
    }

    pub fn resolved_sort(&self, base: &SortSpec) -> SortSpec {
        let ordered = self.sort.clone().unwrap_or_else(|| base.clone());
        SortSpec {
            clauses: ordered.clauses,
            limit: self.limit.or(ordered.limit),
        }
    }

    pub fn has_meaningful_configuration(&self) -> bool {
        self.extends_path.is_some()
            || self.view_as.is_some()
            || self.filter.as_ref().is_some_and(|f| !f.children.is_empty())
            || self.todo_layout.is_some()
            || self.notes_layout.is_some()
            || self.row_properties.is_some()
            || self.calendar_layout.is_some()
            || self.kanban_config.is_some()
            || self.sort.is_some()
            || self.title.is_some()
    }

    pub fn from_view(view: &ViewDocument) -> Self {
        Self {
            title: None,
            icon: None,
            extends_path: trimmed_non_empty(view.extends_path.as_deref()),
            filter: (!view.filter.children.is_empty()).then(|| view.filter.clone()),
            sort: Some(view.sort.clone()),
            view_as: Some(view.view_as),
            notes_layout: Some(view.notes_layout),
            todo_layout: Some(view.todo_layout),
            calendar_layout: Some(view.calendar_layout),
            kanban_config: view.kanban_config.clone(),
            show_matching_count: Some(view.show_matching_count),
            show_unread_indicator: Some(view.show_unread_indicator),
            row_properties: normalize_row_properties(view.row_properties.as_deref()),
            limit: None,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ViewDocument {
    pub id: String,
    pub title: String,
    pub icon: Option<String>,
    pub extends_path: Option<String>,
    pub filter: FilterGroup,
    pub sort: SortSpec,
    pub view_as: ViewPresentation,
    pub notes_layout: NotesViewLayout,
    pub todo_layout: TodoViewLayout,
    pub calendar_layout: CalendarViewLayout,
    pub kanban_config: Option<KanbanBoardConfig>,
    pub show_matching_count: bool,
    pub show_unread_indicator: bool,
    pub row_properties: Option<Vec<String>>,
}

impl ViewDocument {
    pub fn effective_kanban_config(&self) -> KanbanBoardConfig {
        self.kanban_config.clone().unwrap_or_else(fizzy_defaults)
    }

    pub fn materialize(
        payload: BlockPayload,
        path: String,
        title: String,
        icon: Option<String>,
    ) -> Self {
        let sort = payload.resolved_sort(&SortSpec::default_recent());
        Self {
            id: path,
            title,
            icon,
            extends_path: trimmed_non_empty(payload.extends_path.as_deref()),
            filter: payload.filter.unwrap_or_default(),
            sort,
            view_as: payload.view_as.unwrap_or(ViewPresentation::Notes),
            notes_layout: payload.notes_layout.unwrap_or(NotesViewLayout::List),
            todo_layout: payload.todo_layout.unwrap_or(TodoViewLayout::Nested),
            calendar_layout: payload.calendar_layout.unwrap_or(CalendarViewLayout::Month),
            kanban_config: payload.kanban_config,
            show_matching_count: payload.show_matching_count.unwrap_or(true),
            show_unread_indicator: payload.show_unread_indicator.unwrap_or(false),
            row_properties: payload.row_properties,
        }
    }
}

pub fn trimmed_non_empty(value: Option<&str>) -> Option<String> {
    let trimmed = value?.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_owned())
}

pub fn normalize_row_properties(raw: Option<&[String]>) -> Option<Vec<String>> {
    let list = raw?;
    let mut seen = HashSet::new();
    let mut out = Vec::with_capacity(list.len());
    for item in list {
        let normalized = if let Some(custom) = item.strip_prefix("property:") {
            format!("property:{}", normalize_property_key_str(custom))
        } else {
            item.clone()
        };
        if seen.insert(normalized.clone()) {
            out.push(normalized);
        }
    }
    Some(out)
}

const ALLOWED_PAYLOAD_KEYS: &[&str] = &[
    "title",
    "icon",
    "extends",
    "where",
    "sort",
    "viewAs",
    "notesLayout",
    "todoLayout",
    "calendarLayout",
    "kanbanConfig",
    "showMatchingCount",
    "showUnreadIndicator",
    "rowProperties",
    "limit",
];

pub fn parse_block_payload_json(
    value: &Value,
    strict: bool,
    allow_retired_archive_option: bool,
) -> Result<BlockPayload, ViewEngineError> {
    let obj = value
        .as_object()
        .ok_or_else(|| ViewEngineError::invalid("View definition must be a JSON object."))?;

    for key in obj.keys() {
        if key == "archived" {
            if !allow_retired_archive_option {
                return Err(ViewEngineError::invalid(format!(
                    "Unknown View option '{key}'."
                )));
            }
            continue;
        }
        if strict && !ALLOWED_PAYLOAD_KEYS.contains(&key.as_str()) {
            return Err(ViewEngineError::invalid(format!(
                "Unknown View option '{key}'."
            )));
        }
    }

    if let Some(archived_val) = obj.get("archived") {
        let mode = archived_val.as_str().ok_or_else(|| {
            ViewEngineError::invalid(
                "This View uses an unsupported archived mode. Open archived notes by exact path.",
            )
        })?;
        let lower = mode.to_ascii_lowercase();
        if lower != "include" && lower != "exclude" {
            return Err(ViewEngineError::invalid(
                "This View uses an unsupported archived mode. Open archived notes by exact path.",
            ));
        }
    }

    let title = parse_opt_string(obj, "title")?;
    let icon = parse_opt_string(obj, "icon")?;
    let extends_path = parse_opt_string(obj, "extends")?;

    let filter = match obj.get("where") {
        None | Some(Value::Null) => None,
        Some(v) => Some(parse_filter_group_json(v, strict, "where")?),
    };

    let sort = match obj.get("sort") {
        None | Some(Value::Null) => None,
        Some(v) => Some(parse_sort_spec_json(v, strict)?),
    };

    let view_as = match obj.get("viewAs") {
        None | Some(Value::Null) => None,
        Some(v) => {
            let s = v
                .as_str()
                .ok_or_else(|| ViewEngineError::invalid("viewAs must be a string."))?;
            Some(ViewPresentation::from_wire(s)?)
        }
    };

    let notes_layout = match obj.get("notesLayout") {
        None | Some(Value::Null) => None,
        Some(v) => {
            let s = v
                .as_str()
                .ok_or_else(|| ViewEngineError::invalid("notesLayout must be a string."))?;
            Some(NotesViewLayout::from_wire(s)?)
        }
    };

    let todo_layout = match obj.get("todoLayout") {
        None | Some(Value::Null) => None,
        Some(v) => {
            let s = v
                .as_str()
                .ok_or_else(|| ViewEngineError::invalid("todoLayout must be a string."))?;
            Some(TodoViewLayout::from_wire(s)?)
        }
    };

    let calendar_layout = match obj.get("calendarLayout") {
        None | Some(Value::Null) => None,
        Some(v) => {
            let s = v
                .as_str()
                .ok_or_else(|| ViewEngineError::invalid("calendarLayout must be a string."))?;
            Some(CalendarViewLayout::from_wire(s)?)
        }
    };

    let kanban_config = match obj.get("kanbanConfig") {
        None | Some(Value::Null) => None,
        Some(v) => Some(parse_kanban_config_json(v, strict)?),
    };

    let show_matching_count = parse_opt_bool(obj, "showMatchingCount")?;
    let show_unread_indicator = parse_opt_bool(obj, "showUnreadIndicator")?;

    let row_properties = match obj.get("rowProperties") {
        None | Some(Value::Null) => None,
        Some(v) => {
            let arr = v
                .as_array()
                .ok_or_else(|| ViewEngineError::invalid("rowProperties must be an array."))?;
            let mut items = Vec::with_capacity(arr.len());
            for item in arr {
                let s = item.as_str().ok_or_else(|| {
                    ViewEngineError::invalid("rowProperties entries must be strings.")
                })?;
                items.push(s.to_owned());
            }
            normalize_row_properties(Some(&items))
        }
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

    Ok(BlockPayload {
        title: trimmed_non_empty(title.as_deref()),
        icon: trimmed_non_empty(icon.as_deref()),
        extends_path: trimmed_non_empty(extends_path.as_deref()),
        filter,
        sort,
        view_as,
        notes_layout,
        todo_layout,
        calendar_layout,
        kanban_config,
        show_matching_count,
        show_unread_indicator,
        row_properties,
        limit,
    })
}

fn parse_opt_string(
    obj: &Map<String, Value>,
    key: &str,
) -> Result<Option<String>, ViewEngineError> {
    match obj.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(s)) => Ok(Some(s.clone())),
        Some(_) => Err(ViewEngineError::invalid(format!("{key} must be a string."))),
    }
}

fn parse_opt_bool(obj: &Map<String, Value>, key: &str) -> Result<Option<bool>, ViewEngineError> {
    match obj.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Bool(b)) => Ok(Some(*b)),
        Some(_) => Err(ViewEngineError::invalid(format!(
            "{key} must be a boolean."
        ))),
    }
}

pub fn serialize_block_payload_json(payload: &BlockPayload) -> Result<Value, ViewEngineError> {
    let mut map = Map::new();
    if let Some(title) = trimmed_non_empty(payload.title.as_deref()) {
        map.insert("title".to_owned(), Value::String(title));
    }
    if let Some(icon) = trimmed_non_empty(payload.icon.as_deref()) {
        map.insert("icon".to_owned(), Value::String(icon));
    }
    if let Some(extends) = trimmed_non_empty(payload.extends_path.as_deref()) {
        map.insert("extends".to_owned(), Value::String(extends));
    }
    if let Some(filter) = &payload.filter
        && !filter.children.is_empty()
    {
        map.insert("where".to_owned(), serialize_filter_group_json(filter)?);
    }
    if let Some(sort) = &payload.sort {
        map.insert("sort".to_owned(), serialize_sort_spec_json(sort));
    }
    if let Some(view_as) = payload.view_as {
        map.insert(
            "viewAs".to_owned(),
            Value::String(view_as.as_str().to_owned()),
        );
    }
    if let Some(layout) = payload.notes_layout {
        map.insert(
            "notesLayout".to_owned(),
            Value::String(layout.as_str().to_owned()),
        );
    }
    if let Some(layout) = payload.todo_layout {
        map.insert(
            "todoLayout".to_owned(),
            Value::String(layout.as_str().to_owned()),
        );
    }
    if let Some(layout) = payload.calendar_layout {
        map.insert(
            "calendarLayout".to_owned(),
            Value::String(layout.as_str().to_owned()),
        );
    }
    if let Some(kanban) = &payload.kanban_config {
        map.insert(
            "kanbanConfig".to_owned(),
            serialize_kanban_config_json(kanban)?,
        );
    }
    if let Some(show) = payload.show_matching_count {
        map.insert("showMatchingCount".to_owned(), Value::Bool(show));
    }
    if let Some(show) = payload.show_unread_indicator {
        map.insert("showUnreadIndicator".to_owned(), Value::Bool(show));
    }
    if let Some(props) = &payload.row_properties {
        map.insert(
            "rowProperties".to_owned(),
            Value::Array(props.iter().cloned().map(Value::String).collect()),
        );
    }
    if let Some(limit) = payload.limit {
        map.insert(
            "limit".to_owned(),
            Value::from(BlockPayload::clamped_limit(limit)),
        );
    }
    Ok(Value::Object(map))
}

pub fn display_name_for_path(path: &str) -> String {
    let trimmed = path.trim().trim_matches('/');
    let stem = trimmed
        .rsplit('/')
        .next()
        .unwrap_or(trimmed)
        .strip_suffix(".md")
        .or_else(|| {
            trimmed
                .rsplit('/')
                .next()
                .unwrap_or(trimmed)
                .strip_suffix(".MD")
        })
        .unwrap_or_else(|| trimmed.rsplit('/').next().unwrap_or(trimmed));
    if stem.is_empty() {
        "Untitled".to_owned()
    } else {
        stem.replace('-', " ")
    }
}

pub fn extract_note_title(path: &str, body: &str) -> String {
    if let Some(h1) = crate::markdown::leading_h1(body) {
        let trimmed = h1.text.trim();
        if !trimmed.is_empty() {
            return trimmed.to_owned();
        }
    }
    for line in body.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with("```") || trimmed.starts_with("~~~") {
            continue;
        }
        let cleaned = trimmed.trim_start_matches('#').trim();
        if !cleaned.is_empty() {
            return cleaned.to_owned();
        }
    }
    display_name_for_path(path)
}

pub fn parse_view_document(
    path: &str,
    markdown: &str,
    strict: bool,
) -> Result<ViewDocument, ViewEngineError> {
    let meta = frontmatter_metadata(markdown);
    let is_view = meta.kind == Some(DocumentKind::View);
    let title = extract_note_title(path, meta.body);
    let icon = meta
        .properties
        .iter()
        .find(|(k, _)| normalize_property_key_str(k) == "icon")
        .map(|(_, v)| v.trim().to_owned())
        .filter(|v| !v.is_empty());

    if !is_view {
        return Err(ViewEngineError::invalid(format!(
            "View '{path}' does not contain a spiti-view definition."
        )));
    }
    let Some(json_str) = fenced_markdown_body(meta.body, VIEW_FENCE_LANGUAGE) else {
        if !strict {
            return Ok(ViewDocument::materialize(
                BlockPayload::default(),
                path.to_owned(),
                title,
                icon,
            ));
        }
        return Err(ViewEngineError::invalid(format!(
            "View '{path}' does not contain a spiti-view definition."
        )));
    };
    let parsed_json: Value = match serde_json::from_str(&json_str) {
        Ok(v) => v,
        Err(err) => {
            if !strict {
                return Ok(ViewDocument::materialize(
                    BlockPayload::default(),
                    path.to_owned(),
                    title,
                    icon,
                ));
            }
            return Err(ViewEngineError::invalid(format!(
                "Invalid spiti-view JSON in '{path}': {err}"
            )));
        }
    };
    let payload = match parse_block_payload_json(&parsed_json, strict, true) {
        Ok(p) => p,
        Err(err) => {
            if !strict {
                return Ok(ViewDocument::materialize(
                    BlockPayload::default(),
                    path.to_owned(),
                    title,
                    icon,
                ));
            }
            return Err(err);
        }
    };
    Ok(ViewDocument::materialize(
        payload,
        path.to_owned(),
        title,
        icon,
    ))
}

pub fn serialize_view_document(
    view: &ViewDocument,
    existing_markdown: Option<&str>,
) -> Result<String, ViewEngineError> {
    let json_val = serialize_block_payload_json(&BlockPayload::from_view(view))?;

    let clean_title = view.title.trim();
    let heading = if clean_title.is_empty() {
        display_name_for_path(&view.id)
    } else {
        clean_title.to_owned()
    };

    if let Some(existing) = existing_markdown {
        let mut working = existing.to_owned();
        let (is_view, has_icon) = {
            let meta = frontmatter_metadata(&working);
            let is_view = meta.kind == Some(DocumentKind::View);
            let has_icon = meta
                .properties
                .iter()
                .any(|(k, _)| normalize_property_key_str(k) == "icon");
            (is_view, has_icon)
        };
        if !is_view {
            working = crate::frontmatter::set_scalar_property(&working, "type", "view");
        }
        let desired_icon = trimmed_non_empty(view.icon.as_deref());
        if let Some(icon) = desired_icon {
            working = crate::frontmatter::set_scalar_property(&working, "icon", &icon);
        } else if has_icon {
            working = crate::frontmatter::remove_property(&working, "icon");
        }
        let original_view = parse_view_document(&view.id, &working, false)?;
        let original_json = serialize_block_payload_json(&BlockPayload::from_view(&original_view))?;
        let (fm, body) = split_verbatim_frontmatter(&working);
        let mut body = write_leading_h1(body, &heading, true);
        if original_json == json_val {
            return Ok(format!("{fm}{body}"));
        }
        let existing_fence = fenced_markdown_body_range(&body, VIEW_FENCE_LANGUAGE);
        let mut fields = existing_fence
            .clone()
            .and_then(|range| serde_json::from_str::<Map<String, Value>>(&body[range]).ok());
        let serialized = match &mut fields {
            Some(fields) => {
                for &key in ALLOWED_PAYLOAD_KEYS {
                    let updated = json_val.get(key);
                    if original_json.get(key) != updated {
                        match updated {
                            Some(value) => {
                                fields.insert(key.to_owned(), value.clone());
                            }
                            None => {
                                fields.remove(key);
                            }
                        }
                    }
                }
                serialize_view_json(fields)?
            }
            None => serialize_view_json(&json_val)?,
        };
        let newline = if body.contains("\r\n") { "\r\n" } else { "\n" };
        let serialized = serialized.replace('\n', newline);
        if let Some(range) = existing_fence {
            body.replace_range(range, &format!("{serialized}{newline}"));
        } else {
            body.push_str(&format!(
                "{newline}{newline}```{VIEW_FENCE_LANGUAGE}{newline}{serialized}{newline}```{newline}"
            ));
        }
        return Ok(format!("{fm}{body}"));
    }

    let json_str = serialize_view_json(&json_val)?;
    let body = format!("# {heading}\n\n```{VIEW_FENCE_LANGUAGE}\n{json_str}\n```\n");
    let mut fm_lines = vec!["---".to_owned(), "type: view".to_owned()];
    if let Some(icon) = trimmed_non_empty(view.icon.as_deref()) {
        fm_lines.push(format!("icon: {icon}"));
    }
    fm_lines.push("---".to_owned());
    Ok(format!("{}\n\n{body}", fm_lines.join("\n")))
}

fn serialize_view_json(value: &impl serde::Serialize) -> Result<String, ViewEngineError> {
    serde_json::to_string_pretty(value)
        .map_err(|err| ViewEngineError::invalid(format!("Failed to serialize view JSON: {err}")))
}

pub fn parse_inline_view_block(json: &str, strict: bool) -> Result<ViewDocument, ViewEngineError> {
    let trimmed = json.trim();
    let val: Value = serde_json::from_str(trimmed)
        .map_err(|err| ViewEngineError::invalid(format!("Invalid inline view JSON: {err}")))?;
    let payload = parse_block_payload_json(&val, strict, true)?;
    let presentation = payload.view_as.unwrap_or_else(|| {
        if payload.todo_layout.is_some() {
            ViewPresentation::Todos
        } else {
            ViewPresentation::Notes
        }
    });
    let default_title = presentation.label().to_owned();
    let title = payload.title.clone().unwrap_or(default_title);
    let icon = payload.icon.clone();
    let mut doc = ViewDocument::materialize(payload, "__inline__".to_owned(), title, icon);
    doc.view_as = presentation;
    Ok(doc)
}

pub fn serialize_inline_view_block(view: &ViewDocument) -> Result<String, ViewEngineError> {
    let payload = BlockPayload::from_view(view);
    let val = serialize_block_payload_json(&payload)?;
    serde_json::to_string_pretty(&val)
        .map_err(|err| ViewEngineError::invalid(format!("Failed to serialize inline view: {err}")))
}

pub struct ViewDefinitionSource {
    pub path: String,
    pub markdown: String,
    pub directory: Option<LogicalPath>,
}

pub fn merge_view_with_base(
    base: ViewDocument,
    override_payload: BlockPayload,
    id: String,
    fallback_title: Option<String>,
    fallback_icon: Option<String>,
    inherit_base_icon: bool,
    show_unread_override: Option<bool>,
) -> ViewDocument {
    let title = override_payload
        .title
        .clone()
        .filter(|t| !t.is_empty())
        .or(fallback_title)
        .unwrap_or_else(|| base.title.clone());
    let icon = override_payload
        .icon
        .clone()
        .or(fallback_icon)
        .or(if inherit_base_icon {
            base.icon.clone()
        } else {
            None
        });
    let filter = conjoin_filters(
        base.filter,
        override_payload.filter.clone().unwrap_or_default(),
    );
    let sort = override_payload.resolved_sort(&base.sort);
    ViewDocument {
        id,
        title,
        icon,
        extends_path: Some(base.id),
        filter,
        sort,
        view_as: override_payload.view_as.unwrap_or(base.view_as),
        notes_layout: override_payload.notes_layout.unwrap_or(base.notes_layout),
        todo_layout: override_payload.todo_layout.unwrap_or(base.todo_layout),
        calendar_layout: override_payload
            .calendar_layout
            .unwrap_or(base.calendar_layout),
        kanban_config: override_payload.kanban_config.or(base.kanban_config),
        show_matching_count: override_payload
            .show_matching_count
            .unwrap_or(base.show_matching_count),
        show_unread_indicator: show_unread_override
            .or(override_payload.show_unread_indicator)
            .unwrap_or(base.show_unread_indicator),
        row_properties: override_payload.row_properties.or(base.row_properties),
    }
}

/// Resolves a file-backed View (including 1-level `extends` and directory-relative path binding
/// BEFORE conjoining `base.filter` and `override.filter`).
pub fn resolve_execution_view<'a>(
    source: &ViewDefinitionSource,
    lookup: &dyn Fn(&str) -> Option<ViewDefinitionSource>,
) -> Result<(ViewDocument, Option<String>), ViewEngineError> {
    let (mut payload, title, icon) = parse_execution_definition(&source.path, &source.markdown)?;
    if let (Some(dir), Some(filter)) = (source.directory.as_ref(), payload.filter.as_ref()) {
        payload.filter = Some(prepare_filter(filter, Some(dir))?);
    }
    let Some(base_ref) = payload.extends_path.clone() else {
        return Ok((
            ViewDocument::materialize(payload, source.path.clone(), title, icon),
            None,
        ));
    };
    let lookup_target = if is_explicit_relative_path(&base_ref) {
        if let Some(dir) = source.directory.as_ref() {
            dir.resolve_relative(&base_ref)
                .map(|p| p.as_str().to_owned())
                .unwrap_or_else(|| base_ref.clone())
        } else {
            base_ref.clone()
        }
    } else {
        base_ref.clone()
    };
    let base_source = lookup(&lookup_target)
        .or_else(|| lookup(&base_ref))
        .ok_or_else(|| ViewEngineError::MissingBase {
            missing_path: base_ref.clone(),
            detail: format!("View '{}' extends missing View '{base_ref}'.", source.path),
        })?;
    let (base_payload, base_title, base_icon) =
        parse_execution_definition(&base_source.path, &base_source.markdown)?;
    if base_payload.extends_path.is_some() {
        return Err(ViewEngineError::ChainedBase {
            base_path: base_source.path.clone(),
            detail: format!(
                "View '{}' cannot extend '{}' because chained extends are not allowed.",
                source.path, base_source.path
            ),
        });
    }
    let mut base_view = ViewDocument::materialize(
        base_payload,
        base_source.path.clone(),
        base_title,
        base_icon,
    );
    if let Some(dir) = base_source.directory.as_ref() {
        base_view.filter = prepare_filter(&base_view.filter, Some(dir))?;
    }
    let base_id = base_view.id.clone();
    let merged = merge_view_with_base(
        base_view,
        payload,
        source.path.clone(),
        Some(title),
        icon,
        false,
        None,
    );
    Ok((merged, Some(base_id)))
}

/// Resolves an inline `spiti-view` block relative to `host_path`.
pub fn resolve_inline_view_block(
    host_path: &str,
    host_directory: Option<&LogicalPath>,
    block_json: &str,
    lookup: &dyn Fn(&str) -> Option<ViewDefinitionSource>,
) -> Result<(ViewDocument, Option<String>, bool), ViewEngineError> {
    let val: Value = serde_json::from_str(block_json.trim())
        .map_err(|err| ViewEngineError::invalid(format!("Invalid inline view JSON: {err}")))?;
    let mut payload = parse_block_payload_json(&val, true, true)?;
    if !payload.has_meaningful_configuration() {
        return Err(ViewEngineError::invalid(
            "Inline spiti-view block has no configuration.",
        ));
    }
    if let (Some(dir), Some(filter)) = (host_directory, payload.filter.as_ref()) {
        payload.filter = Some(prepare_filter(filter, Some(dir))?);
    }
    let resolved_id = format!("{host_path}#inline-view");
    let Some(base_ref) = payload.extends_path.clone() else {
        let presentation = payload.view_as.unwrap_or_else(|| {
            if payload.todo_layout.is_some() {
                ViewPresentation::Todos
            } else {
                ViewPresentation::Notes
            }
        });
        let default_title = presentation.label().to_owned();
        let title = payload.title.clone().unwrap_or(default_title);
        let icon = payload.icon.clone();
        let resolved_limit = payload
            .limit
            .map(BlockPayload::clamped_limit)
            .or_else(|| payload.sort.as_ref().and_then(|s| s.limit))
            .unwrap_or(DEFAULT_INLINE_LIMIT);
        let mut standalone = ViewDocument::materialize(payload, resolved_id, title, icon);
        standalone.view_as = presentation;
        standalone.sort = standalone.sort.with_limit(Some(resolved_limit));
        standalone.show_matching_count = true;
        standalone.show_unread_indicator = false;
        return Ok((standalone, None, true));
    };

    let lookup_target = if is_explicit_relative_path(&base_ref) {
        if let Some(dir) = host_directory {
            dir.resolve_relative(&base_ref)
                .map(|p| p.as_str().to_owned())
                .unwrap_or_else(|| base_ref.clone())
        } else {
            base_ref.clone()
        }
    } else {
        base_ref.clone()
    };
    let base_source = lookup(&lookup_target)
        .or_else(|| lookup(&base_ref))
        .ok_or_else(|| ViewEngineError::MissingBase {
            missing_path: base_ref.clone(),
            detail: format!("Inline view extends missing View '{base_ref}'."),
        })?;
    let (base_payload, base_title, base_icon) =
        parse_execution_definition(&base_source.path, &base_source.markdown)?;
    if base_payload.extends_path.is_some() {
        return Err(ViewEngineError::ChainedBase {
            base_path: base_source.path.clone(),
            detail: format!(
                "Inline view cannot extend '{}' because chained extends are not allowed.",
                base_source.path
            ),
        });
    }
    let mut base_view = ViewDocument::materialize(
        base_payload,
        base_source.path.clone(),
        base_title,
        base_icon,
    );
    if let Some(dir) = base_source.directory.as_ref() {
        base_view.filter = prepare_filter(&base_view.filter, Some(dir))?;
    }

    let resolved_limit = payload
        .limit
        .map(BlockPayload::clamped_limit)
        .or_else(|| payload.sort.as_ref().and_then(|s| s.limit))
        .or(base_view.sort.limit)
        .unwrap_or(DEFAULT_INLINE_LIMIT);

    let base_sort = base_view.sort.clone();
    let base_view_as = base_view.view_as;
    let base_todo_layout = base_view.todo_layout;
    let base_notes_layout = base_view.notes_layout;
    let base_row_properties = base_view.row_properties.clone();
    let base_calendar_layout = base_view.calendar_layout;
    let base_id = base_view.id.clone();

    let has_filter_override = payload
        .filter
        .as_ref()
        .is_some_and(|f| !f.children.is_empty());
    let has_sort_field = payload.sort.is_some();
    let has_view_as = payload.view_as.is_some();
    let has_todo_layout = payload.todo_layout.is_some();
    let has_notes_layout = payload.notes_layout.is_some();
    let has_row_props = payload.row_properties.is_some();
    let has_cal_layout = payload.calendar_layout.is_some();

    let mut merged = merge_view_with_base(
        base_view,
        payload,
        resolved_id,
        None,
        None,
        true,
        Some(false),
    );
    merged.sort = merged.sort.with_limit(Some(resolved_limit));

    let has_inline_overrides = has_filter_override
        || (has_sort_field && merged.sort != base_sort)
        || (has_view_as && merged.view_as != base_view_as)
        || (has_todo_layout && merged.todo_layout != base_todo_layout)
        || (has_notes_layout && merged.notes_layout != base_notes_layout)
        || (has_row_props && merged.row_properties != base_row_properties)
        || (has_cal_layout && merged.calendar_layout != base_calendar_layout);

    Ok((merged, Some(base_id), has_inline_overrides))
}

fn parse_execution_definition(
    path: &str,
    markdown: &str,
) -> Result<(BlockPayload, String, Option<String>), ViewEngineError> {
    let meta = frontmatter_metadata(markdown);
    if meta.kind != Some(DocumentKind::View) {
        return Err(ViewEngineError::invalid(format!(
            "View '{path}' does not contain a spiti-view definition."
        )));
    }
    let Some(json_str) = fenced_markdown_body(meta.body, VIEW_FENCE_LANGUAGE) else {
        return Err(ViewEngineError::invalid(format!(
            "View '{path}' does not contain a spiti-view definition."
        )));
    };
    let val: Value = serde_json::from_str(&json_str).map_err(|err| {
        ViewEngineError::invalid(format!("Invalid spiti-view JSON in '{path}': {err}"))
    })?;
    let payload = parse_block_payload_json(&val, true, true)?;
    let title = extract_note_title(path, meta.body);
    let icon = meta
        .properties
        .iter()
        .find(|(k, _)| normalize_property_key_str(k) == "icon")
        .map(|(_, v)| v.trim().to_owned())
        .filter(|v| !v.is_empty());
    Ok((payload, title, icon))
}

pub fn execution_query_from_payload(
    payload: BlockPayload,
) -> Result<ViewDocument, ViewEngineError> {
    if payload.extends_path.is_some() {
        return Err(ViewEngineError::invalid(
            "A query file cannot extend a View. Use --view with the workspace View path.",
        ));
    }
    let title = payload.title.clone().unwrap_or_else(|| "Search".to_owned());
    let icon = payload.icon.clone();
    let mut view = ViewDocument::materialize(payload, "__cli_search__".to_owned(), title, icon);
    view.filter = prepare_filter(&view.filter, None)?;
    Ok(view)
}

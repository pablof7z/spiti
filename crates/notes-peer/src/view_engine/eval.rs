//! Core recursive View evaluator: filter evaluation, chrono-tz date math, typo-tolerant text
//! matching, live-property overlay merge, Notes/Contacts/Todos/Calendar/Kanban projection,
//! and sticky-retention reconciliation & canonical re-sorting.

use std::collections::{HashMap, HashSet};

use chrono::{Duration, Months, NaiveDate, TimeZone};
use chrono_tz::Tz;
use unicode_casefold::UnicodeCaseFold;

use crate::{
    linked_checklist::read_checked_property,
    logical_path::PathResolver,
    markdown::{DocumentKind, frontmatter_metadata, hashtag_spans},
    property_schema::{
        FfiParsedPropertyValue, FfiPropertyType, PropertyObservation, PropertyProvider,
        infer_property_type_str, normalize_property_key_str, parse_member_reference,
        parse_property_value_str, query_member_uuid,
    },
    search_types::{QueryTypeOperand, excludes_from_content, query_type_operand},
    view_engine::{
        ViewEngineError,
        calendar::{CalendarExtractionNote, ExtractedCalendarItem, extract_calendar_items},
        filter::{
            CURRENT_USER_TOKEN, DatePresetCanonicalSpec, FilterDateValue, FilterField, FilterGroup,
            FilterMatchMode, FilterNode, FilterOperator, FilterRule, FilterValue,
            RelativeDateDirection, RelativeDateUnit, conjoin_filters, validate_filter_operands,
        },
        kanban::{
            KanbanBoardConfig, KanbanChildNotesMode, KanbanColumn, KanbanColumnColor,
            fold_kanban_hierarchy, normalized_kanban_path_key,
        },
        planner::normalized_path_prefix_query,
        schema::{ViewDocument, ViewPresentation, extract_note_title},
        sort::{
            SortSpec, SortableProjection, natural_cmp, parse_iso_date_to_ms,
            parse_iso_datetime_to_ms, sort_indices,
        },
        todos::{
            ExtractedTodoItem, ExtractedTodoPageGroup, HandleLookup, RosterMember,
            TodoExtractionNote, extract_mentioned_member_ids, extract_todo_page_group,
            fold_diacritics_lower, resolve_linked_checklists,
        },
    },
    workspace_path::WorkspacePath,
};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NotePresenceData {
    pub active_count: u32,
    pub last_seen_ms: i64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RetainedTodoInput {
    pub id: String,
    pub page_path: String,
    pub display_text: String,
    pub line_location: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PageTodoSignature {
    pub id: String,
    pub display_text: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RetainedCalendarInput {
    pub id: String,
    pub page_path: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct StickyRetentionInput {
    pub retained_entry_paths: Vec<String>,
    pub retained_todos: Vec<RetainedTodoInput>,
    pub last_page_todo_signatures: HashMap<String, Vec<PageTodoSignature>>,
    pub retained_calendar_items: Vec<RetainedCalendarInput>,
}

#[derive(Clone, Debug)]
pub struct EvalNoteInput {
    pub storage_path: String,
    pub markdown: String,
    pub created_at_ms: Option<i64>,
    pub updated_at_ms: i64,
    pub resolved_properties: HashMap<String, PropertyObservation>,
    pub is_archived: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct EvaluatedEntry {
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

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct KanbanChildCard {
    pub entry: EvaluatedEntry,
    pub property_value: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct KanbanCard {
    pub entry: EvaluatedEntry,
    pub children: Vec<KanbanChildCard>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct KanbanColumnBucket {
    pub id: String,
    pub column: Option<KanbanColumn>,
    pub title: String,
    pub color: KanbanColumnColor,
    pub is_catch_all: bool,
    pub starts_folded: bool,
    pub cards: Vec<KanbanCard>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct KanbanBoardResult {
    pub buckets: Vec<KanbanColumnBucket>,
    pub total_visible_count: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ViewEvaluationResult {
    pub entries: Vec<EvaluatedEntry>,
    pub todo_groups: Vec<ExtractedTodoPageGroup>,
    pub calendar_items: Vec<ExtractedCalendarItem>,
    pub kanban_board: Option<KanbanBoardResult>,
    pub matching_note_paths: Vec<String>,
    pub matching_count: u32,
    pub has_unread: bool,
    pub non_matching_entry_paths: Vec<String>,
    pub non_matching_todo_ids: Vec<String>,
    pub non_matching_todo_group_paths: Vec<String>,
    pub non_matching_calendar_ids: Vec<String>,
    pub page_todo_signatures: HashMap<String, Vec<PageTodoSignature>>,
    pub execution_error: Option<String>,
}

impl ViewEvaluationResult {
    pub fn with_error(detail: String) -> Self {
        Self {
            entries: Vec::new(),
            todo_groups: Vec::new(),
            calendar_items: Vec::new(),
            kanban_board: None,
            matching_note_paths: Vec::new(),
            matching_count: 0,
            has_unread: false,
            non_matching_entry_paths: Vec::new(),
            non_matching_todo_ids: Vec::new(),
            non_matching_todo_group_paths: Vec::new(),
            non_matching_calendar_ids: Vec::new(),
            page_todo_signatures: HashMap::new(),
            execution_error: Some(detail),
        }
    }
}

pub struct EvalWorkspaceConfig {
    pub resolver: PathResolver,
    pub roster: Vec<RosterMember>,
    pub current_member_uuid: Option<String>,
    pub current_member_names: HashSet<String>,
    pub property_types: HashMap<String, FfiPropertyType>,
    pub unavailable_property_keys: HashSet<String>,
    pub presence_by_lower_path: HashMap<String, NotePresenceData>,
    pub live_properties: HashMap<String, HashMap<String, PropertyObservation>>,
    pub available_live_property_keys: HashSet<String>,
    pub unseen_paths_lower: HashSet<String>,
    pub hidden_path_prefixes: Vec<String>,
    pub include_hidden: bool,
    pub include_view_notes: bool,
    pub excluding_host_path_lower: Option<String>,
    pub candidate_path: Option<String>,
    pub sticky_retention: Option<StickyRetentionInput>,
    pub uses_sort: bool,
    pub tz: Tz,
    pub now_ms: i64,
}

struct IndexedEntry {
    entry: EvaluatedEntry,
    lower_path: String,
    markdown: String,
    tag_set: HashSet<String>,
    mentioned_member_ids: HashSet<String>,
    searchable_text: String,
    is_hidden: bool,
    merged_properties: HashMap<String, PropertyObservation>,
}

pub struct EvalWorkspace {
    config: EvalWorkspaceConfig,
    handle_lookup: HandleLookup,
    member_display_names: HashMap<String, String>,
    entries: Vec<IndexedEntry>,
    entry_idx_by_lower_path: HashMap<String, usize>,
    todo_groups: Vec<ExtractedTodoPageGroup>,
    todo_idx_by_lower_path: HashMap<String, usize>,
    calendar_items: Vec<ExtractedCalendarItem>,
    calendar_paths_lower: HashSet<String>,
}

impl EvalWorkspace {
    pub fn build(notes: Vec<EvalNoteInput>, config: EvalWorkspaceConfig) -> Self {
        let handle_lookup = HandleLookup::build(&config.roster);
        let mut member_display_names = HashMap::new();
        for m in &config.roster {
            member_display_names.insert(m.canonical_uuid.clone(), m.name.clone());
            member_display_names.insert(m.id.to_ascii_lowercase(), m.name.clone());
        }

        let hidden_prefixes_norm: Vec<String> = config
            .hidden_path_prefixes
            .iter()
            .map(|p| normalized_path_prefix_query(p))
            .filter(|p| !p.is_empty())
            .collect();

        let mut entries = Vec::with_capacity(notes.len());
        let mut entry_idx_by_lower_path = HashMap::with_capacity(notes.len());
        let mut todo_groups = Vec::new();
        let mut calendar_items = Vec::new();
        let mut linked_checked_map: HashMap<String, (Option<bool>, String)> = HashMap::new();

        for note in notes {
            let lower_path = note.storage_path.to_lowercase();
            let logical_path = WorkspacePath::parse_normalized(&note.storage_path)
                .map(|wp| config.resolver.logical_for_storage(&wp).as_str().to_owned())
                .unwrap_or_else(|_| format!("/{}", note.storage_path.trim_start_matches('/')));

            let meta = frontmatter_metadata(&note.markdown);
            let doc_kind = meta.kind.unwrap_or(DocumentKind::Note);
            let title = extract_note_title(&note.storage_path, meta.body);
            let display_title = if note.is_archived {
                format!("{title} (Archived)")
            } else {
                title.clone()
            };

            let mut fm_props: HashMap<String, String> = HashMap::new();
            let mut authored_pairs: Vec<(String, String)> = Vec::new();
            for (k, v) in &meta.properties {
                let norm = normalize_property_key_str(k);
                let val = v.trim();
                if !norm.is_empty() && !val.is_empty() {
                    fm_props.insert(norm, val.to_owned());
                    authored_pairs.push((k.clone(), val.to_owned()));
                }
            }
            let is_pinned = fm_props
                .get("pinned")
                .is_some_and(|v| v.eq_ignore_ascii_case("true"));
            let icon = fm_props.get("icon").cloned();
            let short_description = fm_props.get("short-description").cloned();
            let description = fm_props.get("description").cloned();

            let directory_label = logical_path
                .trim_start_matches('/')
                .rsplit_once('/')
                .map(|(dir, _)| dir.to_owned())
                .filter(|d| !d.is_empty());

            let preview = extract_preview(meta.body, &title);

            let (tags, tag_set, mentioned_member_ids) = if excludes_from_content(doc_kind) {
                (Vec::new(), HashSet::new(), HashSet::new())
            } else {
                let mut tags_vec = Vec::new();
                let mut tags_set = HashSet::new();
                for span in hashtag_spans(meta.body) {
                    if tags_set.insert(span.tag.clone()) {
                        tags_vec.push(span.tag);
                    }
                }
                let mut mentions_set = HashSet::new();
                for id in extract_body_mentions_excluding_fences(meta.body, &handle_lookup) {
                    mentions_set.insert(id);
                }
                (tags_vec, tags_set, mentions_set)
            };

            let checked_property = read_checked_property(&note.markdown);
            linked_checked_map.insert(lower_path.clone(), (checked_property, title.clone()));

            let logical_key = normalized_path_prefix_query(&logical_path);
            let is_hidden = !hidden_prefixes_norm.is_empty()
                && hidden_prefixes_norm.iter().any(|pref| {
                    logical_key == *pref || logical_key.starts_with(&format!("{pref}/"))
                });

            let merged_properties = merge_live_properties(
                &note.resolved_properties,
                config
                    .live_properties
                    .get(&note.storage_path)
                    .or_else(|| config.live_properties.get(&lower_path)),
            );

            let mut searchable_parts = vec![title.clone(), logical_path.clone()];
            if let Some(p) = &preview {
                searchable_parts.push(p.clone());
            }
            for v in fm_props.values() {
                searchable_parts.push(v.clone());
            }
            let searchable_text = searchable_parts.join("\n");

            if !excludes_from_content(doc_kind) {
                let todo_body = editor_body_slice(&note.markdown);
                let todo_note = TodoExtractionNote {
                    storage_path: &note.storage_path,
                    logical_path: &logical_path,
                    title: &title,
                    icon: icon.as_deref(),
                    document_kind: doc_kind,
                    directory_label: directory_label.as_deref(),
                    updated_at_ms: note.updated_at_ms,
                    body: todo_body,
                    frontmatter_properties: &fm_props,
                };
                if let Some(group) = extract_todo_page_group(&todo_note, &handle_lookup) {
                    todo_groups.push(group);
                }

                let cal_note = CalendarExtractionNote {
                    storage_path: &note.storage_path,
                    logical_path: &logical_path,
                    title: &title,
                    icon: icon.as_deref(),
                    document_kind: doc_kind,
                    directory_label: directory_label.as_deref(),
                    updated_at_ms: note.updated_at_ms,
                    authored_properties: &authored_pairs,
                    effective_tags: &tag_set,
                    mentioned_member_ids: &mentioned_member_ids,
                    frontmatter_properties: &fm_props,
                };
                calendar_items.extend(extract_calendar_items(
                    &cal_note,
                    &config.property_types,
                    config.tz,
                ));
            }

            let entry = EvaluatedEntry {
                storage_path: note.storage_path.clone(),
                logical_path,
                title,
                display_title,
                preview,
                short_description,
                description,
                icon,
                document_kind: doc_kind,
                directory_label,
                tags,
                frontmatter_properties: fm_props,
                created_at_ms: note.created_at_ms,
                updated_at_ms: note.updated_at_ms,
                is_archived: note.is_archived,
                is_pinned,
            };

            let idx = entries.len();
            entry_idx_by_lower_path.insert(lower_path.clone(), idx);
            entries.push(IndexedEntry {
                entry,
                lower_path,
                markdown: note.markdown,
                tag_set,
                mentioned_member_ids,
                searchable_text,
                is_hidden,
                merged_properties,
            });
        }

        // Resolve link-only checklist `checked:` from target notes.
        resolve_linked_checklists(&mut todo_groups, &config.resolver, &linked_checked_map);

        let todo_idx_by_lower_path: HashMap<String, usize> = todo_groups
            .iter()
            .enumerate()
            .map(|(i, g)| (g.page_path.to_lowercase(), i))
            .collect();

        let calendar_paths_lower: HashSet<String> = calendar_items
            .iter()
            .map(|c| c.page_path.to_lowercase())
            .collect();

        Self {
            config,
            handle_lookup,
            member_display_names,
            entries,
            entry_idx_by_lower_path,
            todo_groups,
            todo_idx_by_lower_path,
            calendar_items,
            calendar_paths_lower,
        }
    }

    pub fn validate(
        &self,
        view: &ViewDocument,
        restriction: Option<&FilterGroup>,
    ) -> Result<(), ViewEngineError> {
        let effective_unavailable: HashSet<String> = self
            .config
            .unavailable_property_keys
            .iter()
            .map(|k| normalize_property_key_str(k))
            .filter(|k| !self.config.available_live_property_keys.contains(k))
            .collect();

        validate_filter_operands(
            &view.filter,
            &self.config.property_types,
            &effective_unavailable,
        )?;
        if let Some(r) = restriction {
            validate_filter_operands(r, &self.config.property_types, &effective_unavailable)?;
        }
        if view.view_as == ViewPresentation::Kanban {
            for col in &view.effective_kanban_config().columns {
                if !col.is_fallback {
                    validate_filter_operands(
                        &col.filter,
                        &self.config.property_types,
                        &effective_unavailable,
                    )?;
                }
            }
        }
        if self.config.uses_sort {
            for clause in &view.sort.clauses {
                if let crate::view_engine::sort::SortKey::Property(key) = &clause.key
                    && effective_unavailable.contains(&normalize_property_key_str(key))
                {
                    return Err(ViewEngineError::invalid(format!(
                        "Property '{key}' is unavailable in this group."
                    )));
                }
            }
        }
        Ok(())
    }

    pub fn evaluate(
        &self,
        view: &ViewDocument,
        extra_search_text: &str,
        restriction: Option<&FilterGroup>,
    ) -> ViewEvaluationResult {
        if let Err(err) = self.validate(view, restriction) {
            return ViewEvaluationResult::with_error(err.to_string());
        }

        let mut effective_group = match restriction {
            Some(r) => conjoin_filters(view.filter.clone(), r.clone()),
            None => view.filter.clone(),
        };
        let trimmed_extra = extra_search_text.trim();
        if !trimmed_extra.is_empty() {
            let text_rule = FilterNode::Rule(FilterRule {
                id: "__extra_search__".to_owned(),
                field: FilterField::Text,
                op: FilterOperator::Contains,
                value: FilterValue::Str(trimmed_extra.to_owned()),
            });
            if effective_group.match_mode == FilterMatchMode::All {
                effective_group.children.push(text_rule);
            } else {
                effective_group = FilterGroup {
                    id: "__extra_wrapper__".to_owned(),
                    match_mode: FilterMatchMode::All,
                    children: vec![FilterNode::Group(effective_group), text_rule],
                };
            }
        }

        let mut result = match view.view_as {
            ViewPresentation::Todos => {
                self.evaluate_todos(&effective_group, &view.sort, None, true)
            }
            ViewPresentation::Calendar => self.evaluate_calendar(&effective_group, &view.sort),
            ViewPresentation::Contacts => self.evaluate_entries(&effective_group, &view.sort, true),
            ViewPresentation::Notes => self.evaluate_entries(&effective_group, &view.sort, false),
            ViewPresentation::Kanban => self.evaluate_kanban(
                &effective_group,
                &view.sort,
                &view.effective_kanban_config(),
            ),
        };

        result.page_todo_signatures = self.current_page_todo_signatures();
        if let Some(sticky) = &self.config.sticky_retention {
            self.apply_sticky_retention(&mut result, &effective_group, view, sticky);
        }
        result
    }

    fn current_page_todo_signatures(&self) -> HashMap<String, Vec<PageTodoSignature>> {
        let mut out = HashMap::with_capacity(self.todo_groups.len());
        for group in &self.todo_groups {
            let sigs = group
                .all_items_sorted()
                .into_iter()
                .map(|item| PageTodoSignature {
                    id: item.id.clone(),
                    display_text: item.display_text.clone(),
                })
                .collect();
            out.insert(group.page_path.to_lowercase(), sigs);
        }
        out
    }

    fn should_include_hidden(&self, group: &FilterGroup) -> bool {
        if self.config.include_hidden || self.config.hidden_path_prefixes.is_empty() {
            return true;
        }
        explicitly_targets_hidden_path(group, &self.config.hidden_path_prefixes)
    }

    fn evaluate_todos(
        &self,
        group: &FilterGroup,
        sort: &SortSpec,
        include_hidden_override: Option<bool>,
        use_linked_properties: bool,
    ) -> ViewEvaluationResult {
        let include_hidden =
            include_hidden_override.unwrap_or_else(|| self.should_include_hidden(group));
        let mut matched_groups = Vec::new();
        let mut matching_paths = HashSet::new();
        let mut total_matching_items: u32 = 0;

        for page_group in &self.todo_groups {
            if let Some(cand) = &self.config.candidate_path
                && cand != &page_group.page_path
            {
                continue;
            }
            let lower_path = page_group.page_path.to_lowercase();
            let entry_idx = self.entry_idx_by_lower_path.get(&lower_path).copied();
            if !include_hidden && entry_idx.is_some_and(|i| self.entries[i].is_hidden) {
                continue;
            }
            let created_at_ms = entry_idx.and_then(|i| self.entries[i].entry.created_at_ms);
            let full_text = entry_idx.map(|i| self.entries[i].markdown.as_str());
            let has_calendar = self.calendar_paths_lower.contains(&lower_path);

            let mut matched_open = Vec::new();
            let mut matched_completed = Vec::new();

            for item in page_group.all_items_sorted() {
                let linked_idx = if use_linked_properties {
                    item.linked_note_path
                        .as_deref()
                        .and_then(|p| self.entry_idx_by_lower_path.get(&p.to_lowercase()).copied())
                } else {
                    None
                };

                let merged_fm = if let Some(li) = linked_idx {
                    let mut m = page_group.frontmatter_properties.clone();
                    for (k, v) in &self.entries[li].entry.frontmatter_properties {
                        m.insert(k.clone(), v.clone());
                    }
                    m
                } else {
                    page_group.frontmatter_properties.clone()
                };

                let merged_mentions = if let Some(li) = linked_idx {
                    let mut m = item.effective_mentioned_member_ids.clone();
                    m.extend(self.entries[li].mentioned_member_ids.iter().cloned());
                    m
                } else {
                    item.effective_mentioned_member_ids.clone()
                };

                let searchable = format!(
                    "{}\n{}\n{}",
                    page_group.title, item.display_text, page_group.page_path
                );
                let target = EvalTarget {
                    document_kind: page_group.document_kind,
                    has_todo: true,
                    has_calendar_date: has_calendar,
                    status: Some(if item.is_checked { "done" } else { "open" }),
                    storage_path: &page_group.page_path,
                    lower_path: &lower_path,
                    title: &page_group.title,
                    searchable_text: &searchable,
                    tags: &item.effective_tags,
                    mentioned_member_ids: &merged_mentions,
                    created_at_ms,
                    updated_at_ms: page_group.updated_at_ms,
                    properties: &merged_fm,
                    fallback_page_text: full_text,
                    linked_property_idx: linked_idx,
                };
                if self.eval_group(group, &target) {
                    if item.is_checked {
                        matched_completed.push(item.clone());
                    } else {
                        matched_open.push(item.clone());
                    }
                }
            }

            let count = (matched_open.len() + matched_completed.len()) as u32;
            if count > 0 {
                let display_title = entry_idx
                    .map(|i| self.entries[i].entry.display_title.clone())
                    .unwrap_or_else(|| page_group.title.clone());
                let (items, completed_items) =
                    if !matched_open.is_empty() && !matched_completed.is_empty() {
                        let mut both = matched_open;
                        both.extend(matched_completed);
                        both.sort_by_key(|it| it.line_location);
                        (both, Vec::new())
                    } else if matched_open.is_empty() {
                        (matched_completed, Vec::new())
                    } else {
                        (matched_open, matched_completed)
                    };
                matched_groups.push(ExtractedTodoPageGroup {
                    page_path: page_group.page_path.clone(),
                    logical_path: page_group.logical_path.clone(),
                    title: display_title,
                    icon: page_group.icon.clone(),
                    document_kind: page_group.document_kind,
                    directory_label: page_group.directory_label.clone(),
                    updated_at_ms: page_group.updated_at_ms,
                    frontmatter_properties: page_group.frontmatter_properties.clone(),
                    items,
                    completed_items,
                });
                matching_paths.insert(lower_path);
                total_matching_items += count;
            }
        }

        let sorted_groups = self.sort_todo_groups(matched_groups, sort);
        let entries: Vec<EvaluatedEntry> = sorted_groups
            .iter()
            .filter_map(|g| {
                self.entry_idx_by_lower_path
                    .get(&g.page_path.to_lowercase())
                    .map(|&i| self.entries[i].entry.clone())
            })
            .collect();
        let has_unread = matching_paths
            .iter()
            .any(|p| self.config.unseen_paths_lower.contains(p));
        let mut sorted_paths: Vec<String> = matching_paths.into_iter().collect();
        sorted_paths.sort();

        ViewEvaluationResult {
            entries,
            todo_groups: sorted_groups,
            calendar_items: Vec::new(),
            kanban_board: None,
            matching_note_paths: sorted_paths,
            matching_count: total_matching_items,
            has_unread,
            non_matching_entry_paths: Vec::new(),
            non_matching_todo_ids: Vec::new(),
            non_matching_todo_group_paths: Vec::new(),
            non_matching_calendar_ids: Vec::new(),
            page_todo_signatures: HashMap::new(),
            execution_error: None,
        }
    }

    fn evaluate_calendar(&self, group: &FilterGroup, sort: &SortSpec) -> ViewEvaluationResult {
        let include_hidden = self.should_include_hidden(group);
        let mut matched = Vec::new();
        let mut matching_paths = HashSet::new();

        for item in &self.calendar_items {
            if let Some(cand) = &self.config.candidate_path
                && cand != &item.page_path
            {
                continue;
            }
            let lower_path = item.page_path.to_lowercase();
            let entry_idx = self.entry_idx_by_lower_path.get(&lower_path).copied();
            if !include_hidden && entry_idx.is_some_and(|i| self.entries[i].is_hidden) {
                continue;
            }
            let created_at_ms = entry_idx.and_then(|i| self.entries[i].entry.created_at_ms);
            let searchable = format!("{}\n{}", item.title, item.page_path);
            let target = EvalTarget {
                document_kind: item.document_kind,
                has_todo: false,
                has_calendar_date: true,
                status: None,
                storage_path: &item.page_path,
                lower_path: &lower_path,
                title: &item.title,
                searchable_text: &searchable,
                tags: &item.effective_tags,
                mentioned_member_ids: &item.mentioned_member_ids,
                created_at_ms,
                updated_at_ms: item.updated_at_ms,
                properties: &item.frontmatter_properties,
                fallback_page_text: None,
                linked_property_idx: None,
            };
            if self.eval_group(group, &target) {
                matched.push(item.clone());
                matching_paths.insert(lower_path);
            }
        }

        let sorted = self.sort_calendar_items(matched, sort);
        let has_unread = matching_paths
            .iter()
            .any(|p| self.config.unseen_paths_lower.contains(p));
        let mut sorted_paths: Vec<String> = matching_paths.into_iter().collect();
        sorted_paths.sort();

        ViewEvaluationResult {
            entries: Vec::new(),
            todo_groups: Vec::new(),
            calendar_items: sorted.clone(),
            kanban_board: None,
            matching_note_paths: sorted_paths,
            matching_count: sorted.len() as u32,
            has_unread,
            non_matching_entry_paths: Vec::new(),
            non_matching_todo_ids: Vec::new(),
            non_matching_todo_group_paths: Vec::new(),
            non_matching_calendar_ids: Vec::new(),
            page_todo_signatures: HashMap::new(),
            execution_error: None,
        }
    }

    fn evaluate_entries(
        &self,
        group: &FilterGroup,
        sort: &SortSpec,
        contacts_only: bool,
    ) -> ViewEvaluationResult {
        let include_hidden = self.should_include_hidden(group);
        let should_union_todos =
            !contacts_only && !group.is_empty() && !contains_negated_rule(group);
        let todo_matched_paths: HashSet<String> = if should_union_todos {
            self.evaluate_todos(group, sort, Some(include_hidden), false)
                .matching_note_paths
                .into_iter()
                .collect()
        } else {
            HashSet::new()
        };

        let mut excluded_kinds = excluded_entry_kinds(group);
        if self.config.include_view_notes {
            excluded_kinds.remove(&DocumentKind::View);
        }

        let mut matched = Vec::new();
        let mut matching_paths = HashSet::new();

        for indexed in &self.entries {
            if let Some(cand) = &self.config.candidate_path
                && cand != &indexed.entry.storage_path
            {
                continue;
            }
            if !include_hidden && indexed.is_hidden {
                continue;
            }
            if excluded_kinds.contains(&indexed.entry.document_kind) {
                continue;
            }
            if contacts_only && indexed.entry.document_kind != DocumentKind::Contact {
                continue;
            }
            if self
                .config
                .excluding_host_path_lower
                .as_deref()
                .is_some_and(|ex| ex == indexed.lower_path)
            {
                continue;
            }
            if todo_matched_paths.contains(&indexed.lower_path) {
                matched.push(indexed.entry.clone());
                matching_paths.insert(indexed.lower_path.clone());
                continue;
            }
            let target = self.make_entry_target(indexed);
            if self.eval_group(group, &target) {
                matched.push(indexed.entry.clone());
                matching_paths.insert(indexed.lower_path.clone());
            }
        }

        let sorted = self.sort_entries(matched, sort);
        let has_unread = matching_paths
            .iter()
            .any(|p| self.config.unseen_paths_lower.contains(p));
        let mut sorted_paths: Vec<String> = matching_paths.into_iter().collect();
        sorted_paths.sort();

        ViewEvaluationResult {
            entries: sorted.clone(),
            todo_groups: Vec::new(),
            calendar_items: Vec::new(),
            kanban_board: None,
            matching_note_paths: sorted_paths,
            matching_count: sorted.len() as u32,
            has_unread,
            non_matching_entry_paths: Vec::new(),
            non_matching_todo_ids: Vec::new(),
            non_matching_todo_group_paths: Vec::new(),
            non_matching_calendar_ids: Vec::new(),
            page_todo_signatures: HashMap::new(),
            execution_error: None,
        }
    }

    fn evaluate_kanban(
        &self,
        group: &FilterGroup,
        sort: &SortSpec,
        config: &KanbanBoardConfig,
    ) -> ViewEvaluationResult {
        let base = self.evaluate_entries(group, sort, false);
        let fallback_col = config.columns.iter().find(|c| c.is_fallback);

        // Step 1: Match columns BEFORE hierarchy folding (invisible parents never swallow visible children).
        let mut assigned_col_by_key: HashMap<String, String> = HashMap::new();
        let mut on_board: Vec<EvaluatedEntry> = Vec::with_capacity(base.entries.len());

        for entry in base.entries {
            let key = normalized_kanban_path_key(&entry.storage_path);
            let matched_col = self
                .entry_idx_by_lower_path
                .get(&entry.storage_path.to_lowercase())
                .and_then(|&idx| {
                    let target = self.make_entry_target(&self.entries[idx]);
                    config.columns.iter().find(|col| {
                        !col.is_fallback
                            && !col.filter.children.is_empty()
                            && self.eval_group(&col.filter, &target)
                    })
                });
            if let Some(col) = matched_col {
                assigned_col_by_key.insert(key, col.id.clone());
                on_board.push(entry);
            } else if let Some(fb) = fallback_col {
                assigned_col_by_key.insert(key, fb.id.clone());
                on_board.push(entry);
            }
        }

        // Step 2: Fold hierarchy according to config.child_notes.
        let folded_indices: Vec<(usize, Vec<usize>)> = match config.child_notes {
            KanbanChildNotesMode::Separate => {
                (0..on_board.len()).map(|i| (i, Vec::new())).collect()
            }
            KanbanChildNotesMode::Hidden | KanbanChildNotesMode::Grouped => {
                let paths: Vec<&str> = on_board.iter().map(|e| e.storage_path.as_str()).collect();
                fold_kanban_hierarchy(
                    &paths,
                    config.child_notes == KanbanChildNotesMode::Grouped,
                    &self.config.resolver,
                )
            }
        };

        // Step 3: Place root cards into columns and format per-column childPropertyKey.
        let col_by_id: HashMap<&str, &KanbanColumn> =
            config.columns.iter().map(|c| (c.id.as_str(), c)).collect();
        let mut cards_by_col: HashMap<String, Vec<KanbanCard>> = HashMap::new();

        for (root_idx, child_indices) in folded_indices {
            let root_entry = &on_board[root_idx];
            let key = normalized_kanban_path_key(&root_entry.storage_path);
            let Some(col_id) = assigned_col_by_key.get(&key) else {
                continue;
            };
            let child_prop_key = col_by_id
                .get(col_id.as_str())
                .and_then(|c| c.trimmed_child_property_key());

            let children: Vec<KanbanChildCard> = child_indices
                .into_iter()
                .map(|ci| {
                    let child = &on_board[ci];
                    let property_value = child_prop_key
                        .and_then(|pk| self.format_child_property_value(pk, &child.storage_path));
                    KanbanChildCard {
                        entry: child.clone(),
                        property_value,
                    }
                })
                .collect();

            cards_by_col
                .entry(col_id.clone())
                .or_default()
                .push(KanbanCard {
                    entry: root_entry.clone(),
                    children,
                });
        }

        let mut assigned_fallback = false;
        let mut buckets = Vec::with_capacity(config.columns.len());
        for col in &config.columns {
            let cards = if col.is_fallback {
                if !assigned_fallback {
                    assigned_fallback = true;
                    cards_by_col.remove(&col.id).unwrap_or_default()
                } else {
                    Vec::new()
                }
            } else {
                cards_by_col.remove(&col.id).unwrap_or_default()
            };
            let title = col.title.trim();
            buckets.push(KanbanColumnBucket {
                id: col.id.clone(),
                column: (!col.is_fallback).then(|| col.clone()),
                title: if title.is_empty() {
                    col.title.clone()
                } else {
                    title.to_owned()
                },
                color: col.color,
                is_catch_all: col.is_fallback,
                starts_folded: col.starts_folded,
                cards,
            });
        }

        let total_visible_count: u32 = buckets.iter().map(|b| b.cards.len() as u32).sum();
        let mut visible_entries = Vec::new();
        let mut visible_paths = HashSet::new();
        for bucket in &buckets {
            for card in &bucket.cards {
                visible_entries.push(card.entry.clone());
                visible_paths.insert(card.entry.storage_path.to_lowercase());
                for child in &card.children {
                    visible_paths.insert(child.entry.storage_path.to_lowercase());
                }
            }
        }
        let has_unread = visible_paths
            .iter()
            .any(|p| self.config.unseen_paths_lower.contains(p));
        let mut sorted_paths: Vec<String> = visible_paths.into_iter().collect();
        sorted_paths.sort();

        ViewEvaluationResult {
            entries: visible_entries,
            todo_groups: Vec::new(),
            calendar_items: Vec::new(),
            kanban_board: Some(KanbanBoardResult {
                buckets,
                total_visible_count,
            }),
            matching_note_paths: sorted_paths,
            matching_count: total_visible_count,
            has_unread,
            non_matching_entry_paths: Vec::new(),
            non_matching_todo_ids: Vec::new(),
            non_matching_todo_group_paths: Vec::new(),
            non_matching_calendar_ids: Vec::new(),
            page_todo_signatures: HashMap::new(),
            execution_error: None,
        }
    }

    fn format_child_property_value(&self, raw_key: &str, storage_path: &str) -> Option<String> {
        let key = normalize_property_key_str(raw_key);
        let idx = *self
            .entry_idx_by_lower_path
            .get(&storage_path.to_lowercase())?;
        let obs = self.entries[idx].merged_properties.get(&key)?;
        let raw = obs.raw.trim();
        if raw.is_empty() {
            return None;
        }
        let formatted = match parse_property_value_str(raw, obs.property_type) {
            FfiParsedPropertyValue::EntityMember {
                member_id,
                fallback_label,
            } => {
                let uuid = query_member_uuid(member_id.clone());
                if let Some(m) = self.config.roster.iter().find(|m| {
                    m.id.eq_ignore_ascii_case(&member_id)
                        || uuid.as_deref() == Some(m.canonical_uuid.as_str())
                }) {
                    m.choice_label(&self.config.roster)
                } else {
                    fallback_label.unwrap_or_else(|| raw.to_owned())
                }
            }
            FfiParsedPropertyValue::Date { iso_date } => iso_date,
            FfiParsedPropertyValue::Datetime { raw, .. } => raw,
            FfiParsedPropertyValue::DateRange { raw, .. } => raw,
            FfiParsedPropertyValue::Boolean { value } => {
                if value {
                    "true".to_owned()
                } else {
                    "false".to_owned()
                }
            }
            FfiParsedPropertyValue::Number { raw, .. } => raw,
            FfiParsedPropertyValue::Path { path } => path,
            FfiParsedPropertyValue::Text { value } => value,
            FfiParsedPropertyValue::Mismatch { raw } => raw,
        };
        if formatted.is_empty() {
            Some(raw.to_owned())
        } else {
            Some(formatted)
        }
    }

    fn make_entry_target<'a>(&'a self, indexed: &'a IndexedEntry) -> EvalTarget<'a> {
        let todo_group = self
            .todo_idx_by_lower_path
            .get(&indexed.lower_path)
            .map(|&i| &self.todo_groups[i]);
        let has_todo = todo_group.is_some();
        let has_open_todo = todo_group.is_some_and(|g| !g.items.is_empty());
        let status = if has_todo {
            Some(if has_open_todo { "open" } else { "done" })
        } else {
            None
        };
        EvalTarget {
            document_kind: indexed.entry.document_kind,
            has_todo,
            has_calendar_date: self.calendar_paths_lower.contains(&indexed.lower_path),
            status,
            storage_path: &indexed.entry.storage_path,
            lower_path: &indexed.lower_path,
            title: &indexed.entry.title,
            searchable_text: &indexed.searchable_text,
            tags: &indexed.tag_set,
            mentioned_member_ids: &indexed.mentioned_member_ids,
            created_at_ms: indexed.entry.created_at_ms,
            updated_at_ms: indexed.entry.updated_at_ms,
            properties: &indexed.entry.frontmatter_properties,
            fallback_page_text: Some(&indexed.markdown),
            linked_property_idx: None,
        }
    }

    // MARK: - Sticky Retention (Exact 3-pass Todo & 2-pass Calendar Reconciliation)

    fn apply_sticky_retention(
        &self,
        result: &mut ViewEvaluationResult,
        effective_filter: &FilterGroup,
        view: &ViewDocument,
        sticky: &StickyRetentionInput,
    ) {
        // 1. Todos (3-pass reconciliation)
        if !sticky.retained_todos.is_empty() {
            let reconciled = self.reconcile_todos(sticky);
            let live_ids: HashSet<String> = result
                .todo_groups
                .iter()
                .flat_map(|g| g.all_items_sorted().into_iter().map(|i| i.id.clone()))
                .collect();
            let non_matching_ids: HashSet<String> = reconciled
                .into_iter()
                .map(|r| r.id)
                .filter(|id| !live_ids.contains(id))
                .collect();

            if !non_matching_ids.is_empty() {
                let mut groups = Vec::new();
                let mut stale_group_paths = Vec::new();
                for page_group in &self.todo_groups {
                    let all = page_group.all_items_sorted();
                    let live_items: Vec<ExtractedTodoItem> = all
                        .iter()
                        .filter(|i| live_ids.contains(&i.id))
                        .map(|i| (*i).clone())
                        .collect();
                    let stale_items: Vec<ExtractedTodoItem> = all
                        .iter()
                        .filter(|i| non_matching_ids.contains(&i.id))
                        .map(|i| (*i).clone())
                        .collect();
                    if live_items.is_empty() && stale_items.is_empty() {
                        continue;
                    }
                    let group_items = if !live_items.is_empty() {
                        live_items
                    } else {
                        stale_group_paths.push(page_group.page_path.to_lowercase());
                        stale_items
                    };
                    groups.push(ExtractedTodoPageGroup {
                        page_path: page_group.page_path.clone(),
                        logical_path: page_group.logical_path.clone(),
                        title: page_group.title.clone(),
                        icon: page_group.icon.clone(),
                        document_kind: page_group.document_kind,
                        directory_label: page_group.directory_label.clone(),
                        updated_at_ms: page_group.updated_at_ms,
                        frontmatter_properties: page_group.frontmatter_properties.clone(),
                        items: group_items,
                        completed_items: Vec::new(),
                    });
                }
                result.todo_groups = self.sort_todo_groups(groups, &view.sort);
                let mut nm_ids: Vec<String> = non_matching_ids.into_iter().collect();
                nm_ids.sort();
                stale_group_paths.sort();
                result.non_matching_todo_ids = nm_ids;
                result.non_matching_todo_group_paths = stale_group_paths;
            }
        }

        // 2. Entries (Notes & Contacts)
        if !sticky.retained_entry_paths.is_empty()
            && matches!(
                view.view_as,
                ViewPresentation::Notes | ViewPresentation::Contacts
            )
        {
            let live_paths: HashSet<String> = result
                .entries
                .iter()
                .map(|e| e.storage_path.to_lowercase())
                .collect();
            let candidate_stale: HashSet<String> = sticky
                .retained_entry_paths
                .iter()
                .map(|p| p.to_lowercase())
                .filter(|p| !live_paths.contains(p))
                .collect();
            if !candidate_stale.is_empty() {
                let excluded = excluded_entry_kinds(effective_filter);
                let mut surviving = Vec::new();
                let mut nm_paths = Vec::new();
                for indexed in &self.entries {
                    if !indexed.entry.is_archived
                        && !excluded.contains(&indexed.entry.document_kind)
                        && candidate_stale.contains(&indexed.lower_path)
                    {
                        surviving.push(indexed.entry.clone());
                        nm_paths.push(indexed.lower_path.clone());
                    }
                }
                if !surviving.is_empty() {
                    let mut combined = std::mem::take(&mut result.entries);
                    combined.extend(surviving);
                    result.entries = self.sort_entries(combined, &view.sort);
                    nm_paths.sort();
                    result.non_matching_entry_paths = nm_paths;
                }
            }
        }

        // 3. Calendar (2-pass reconciliation)
        if !sticky.retained_calendar_items.is_empty() && view.view_as == ViewPresentation::Calendar
        {
            let reconciled = self.reconcile_calendar_items(sticky);
            let live_ids: HashSet<String> =
                result.calendar_items.iter().map(|c| c.id.clone()).collect();
            let candidate_stale: HashSet<String> = reconciled
                .into_iter()
                .map(|r| r.id)
                .filter(|id| !live_ids.contains(id))
                .collect();
            if !candidate_stale.is_empty() {
                let surviving: Vec<ExtractedCalendarItem> = self
                    .calendar_items
                    .iter()
                    .filter(|c| candidate_stale.contains(&c.id))
                    .cloned()
                    .collect();
                if !surviving.is_empty() {
                    let mut nm_ids: Vec<String> = surviving.iter().map(|c| c.id.clone()).collect();
                    nm_ids.sort();
                    let mut combined = std::mem::take(&mut result.calendar_items);
                    combined.extend(surviving);
                    result.calendar_items = self.sort_calendar_items(combined, &view.sort);
                    result.non_matching_calendar_ids = nm_ids;
                }
            }
        }
    }

    fn reconcile_todos(&self, sticky: &StickyRetentionInput) -> Vec<RetainedTodoInput> {
        let mut current_by_page: HashMap<String, Vec<&ExtractedTodoItem>> = HashMap::new();
        for group in &self.todo_groups {
            let lower = group.page_path.to_lowercase();
            let is_archived = self
                .entry_idx_by_lower_path
                .get(&lower)
                .is_some_and(|&i| self.entries[i].entry.is_archived);
            if !is_archived {
                current_by_page.insert(lower, group.all_items_sorted());
            }
        }

        let mut claimed_ids: HashSet<String> = HashSet::new();
        let mut matched: HashMap<usize, RetainedTodoInput> = HashMap::new();

        // Pass 1: exact ID and exact displayText
        for (idx, retained) in sticky.retained_todos.iter().enumerate() {
            let page_lower = retained.page_path.to_lowercase();
            if let Some(items) = current_by_page.get(&page_lower)
                && let Some(hit) = items.iter().find(|it| {
                    !claimed_ids.contains(&it.id)
                        && it.id == retained.id
                        && it.display_text == retained.display_text
                })
            {
                claimed_ids.insert(hit.id.clone());
                matched.insert(
                    idx,
                    RetainedTodoInput {
                        id: hit.id.clone(),
                        page_path: page_lower,
                        display_text: hit.display_text.clone(),
                        line_location: hit.line_location,
                    },
                );
            }
        }

        // Pass 2: same pagePath + exact displayText (nearest lineLocation)
        for (idx, retained) in sticky.retained_todos.iter().enumerate() {
            if matched.contains_key(&idx) {
                continue;
            }
            let page_lower = retained.page_path.to_lowercase();
            if let Some(items) = current_by_page.get(&page_lower)
                && let Some(hit) = items
                    .iter()
                    .filter(|it| {
                        !claimed_ids.contains(&it.id) && it.display_text == retained.display_text
                    })
                    .min_by_key(|it| it.line_location.abs_diff(retained.line_location))
            {
                claimed_ids.insert(hit.id.clone());
                matched.insert(
                    idx,
                    RetainedTodoInput {
                        id: hit.id.clone(),
                        page_path: page_lower,
                        display_text: hit.display_text.clone(),
                        line_location: hit.line_location,
                    },
                );
            }
        }

        // Pass 3: in-place text edit at exact same ID (rejecting unrelated shifted items)
        for (idx, retained) in sticky.retained_todos.iter().enumerate() {
            if matched.contains_key(&idx) {
                continue;
            }
            let page_lower = retained.page_path.to_lowercase();
            if let Some(items) = current_by_page.get(&page_lower)
                && let Some(hit) = items
                    .iter()
                    .find(|it| !claimed_ids.contains(&it.id) && it.id == retained.id)
            {
                let prev_sigs = sticky
                    .last_page_todo_signatures
                    .get(&page_lower)
                    .map(Vec::as_slice)
                    .unwrap_or(&[]);
                let existed_elsewhere = prev_sigs
                    .iter()
                    .any(|s| s.display_text == hit.display_text && s.id != retained.id);
                if !existed_elsewhere {
                    claimed_ids.insert(hit.id.clone());
                    matched.insert(
                        idx,
                        RetainedTodoInput {
                            id: hit.id.clone(),
                            page_path: page_lower,
                            display_text: hit.display_text.clone(),
                            line_location: hit.line_location,
                        },
                    );
                }
            }
        }

        (0..sticky.retained_todos.len())
            .filter_map(|i| matched.remove(&i))
            .collect()
    }

    fn reconcile_calendar_items(
        &self,
        sticky: &StickyRetentionInput,
    ) -> Vec<RetainedCalendarInput> {
        let mut claimed_ids: HashSet<String> = HashSet::new();
        let mut matched: HashMap<usize, RetainedCalendarInput> = HashMap::new();

        // Pass 1: exact ID match
        for (idx, retained) in sticky.retained_calendar_items.iter().enumerate() {
            if let Some(hit) = self
                .calendar_items
                .iter()
                .find(|it| !claimed_ids.contains(&it.id) && it.id == retained.id)
            {
                claimed_ids.insert(hit.id.clone());
                matched.insert(
                    idx,
                    RetainedCalendarInput {
                        id: hit.id.clone(),
                        page_path: hit.page_path.to_lowercase(),
                    },
                );
            }
        }

        // Pass 2: same pagePath fallback
        for (idx, retained) in sticky.retained_calendar_items.iter().enumerate() {
            if matched.contains_key(&idx) {
                continue;
            }
            let page_lower = retained.page_path.to_lowercase();
            if let Some(hit) = self.calendar_items.iter().find(|it| {
                !claimed_ids.contains(&it.id) && it.page_path.to_lowercase() == page_lower
            }) {
                claimed_ids.insert(hit.id.clone());
                matched.insert(
                    idx,
                    RetainedCalendarInput {
                        id: hit.id.clone(),
                        page_path: hit.page_path.to_lowercase(),
                    },
                );
            }
        }

        (0..sticky.retained_calendar_items.len())
            .filter_map(|i| matched.remove(&i))
            .collect()
    }

    // MARK: - Sorting Helpers

    fn sort_entries(&self, entries: Vec<EvaluatedEntry>, sort: &SortSpec) -> Vec<EvaluatedEntry> {
        let projections: Vec<SortableProjection<'_>> = entries
            .iter()
            .map(|e| {
                let lower = e.storage_path.to_lowercase();
                let resolved_props = self
                    .entry_idx_by_lower_path
                    .get(&lower)
                    .map(|&i| &self.entries[i].merged_properties);
                SortableProjection {
                    title: &e.title,
                    canonical_path: &e.storage_path,
                    created_at_ms: e.created_at_ms,
                    updated_at_ms: Some(e.updated_at_ms),
                    last_presence_ms: self
                        .config
                        .presence_by_lower_path
                        .get(&lower)
                        .map(|p| p.last_seen_ms),
                    matching_count: None,
                    resolved_properties: resolved_props,
                    member_display_names: &self.member_display_names,
                }
            })
            .collect();
        let order = sort_indices(&projections, sort, self.config.tz);
        order
            .into_iter()
            .map(|i| entries[i as usize].clone())
            .collect()
    }

    fn sort_todo_groups(
        &self,
        groups: Vec<ExtractedTodoPageGroup>,
        sort: &SortSpec,
    ) -> Vec<ExtractedTodoPageGroup> {
        let projections: Vec<SortableProjection<'_>> = groups
            .iter()
            .map(|g| {
                let lower = g.page_path.to_lowercase();
                let entry_idx = self.entry_idx_by_lower_path.get(&lower).copied();
                SortableProjection {
                    title: &g.title,
                    canonical_path: &g.page_path,
                    created_at_ms: entry_idx.and_then(|i| self.entries[i].entry.created_at_ms),
                    updated_at_ms: Some(g.updated_at_ms),
                    last_presence_ms: self
                        .config
                        .presence_by_lower_path
                        .get(&lower)
                        .map(|p| p.last_seen_ms),
                    matching_count: Some(g.items.len() as u32),
                    resolved_properties: entry_idx.map(|i| &self.entries[i].merged_properties),
                    member_display_names: &self.member_display_names,
                }
            })
            .collect();
        let order = sort_indices(&projections, sort, self.config.tz);
        order
            .into_iter()
            .map(|i| groups[i as usize].clone())
            .collect()
    }

    fn sort_calendar_items(
        &self,
        items: Vec<ExtractedCalendarItem>,
        sort: &SortSpec,
    ) -> Vec<ExtractedCalendarItem> {
        let canonical_keys: Vec<String> = items
            .iter()
            .map(|it| format!("{}#{}", it.page_path, it.id))
            .collect();
        let projections: Vec<SortableProjection<'_>> = items
            .iter()
            .enumerate()
            .map(|(idx, it)| {
                let lower = it.page_path.to_lowercase();
                let entry_idx = self.entry_idx_by_lower_path.get(&lower).copied();
                SortableProjection {
                    title: &it.title,
                    canonical_path: &canonical_keys[idx],
                    created_at_ms: entry_idx.and_then(|i| self.entries[i].entry.created_at_ms),
                    updated_at_ms: Some(it.updated_at_ms),
                    last_presence_ms: self
                        .config
                        .presence_by_lower_path
                        .get(&lower)
                        .map(|p| p.last_seen_ms),
                    matching_count: None,
                    resolved_properties: entry_idx.map(|i| &self.entries[i].merged_properties),
                    member_display_names: &self.member_display_names,
                }
            })
            .collect();
        let order = sort_indices(&projections, sort, self.config.tz);
        order
            .into_iter()
            .map(|i| items[i as usize].clone())
            .collect()
    }

    // MARK: - Recursive Filter Evaluation

    fn eval_group(&self, group: &FilterGroup, target: &EvalTarget<'_>) -> bool {
        let non_empty: Vec<&FilterNode> = group
            .children
            .iter()
            .filter(|n| match n {
                FilterNode::Group(sub) => !sub.children.is_empty(),
                FilterNode::Rule(_) => true,
            })
            .collect();
        if non_empty.is_empty() {
            return true;
        }
        match group.match_mode {
            FilterMatchMode::All => non_empty.iter().all(|n| self.eval_node(n, target)),
            FilterMatchMode::Any => non_empty.iter().any(|n| self.eval_node(n, target)),
        }
    }

    fn eval_node(&self, node: &FilterNode, target: &EvalTarget<'_>) -> bool {
        match node {
            FilterNode::Group(sub) => self.eval_group(sub, target),
            FilterNode::Rule(rule) => self.eval_rule(rule, target),
        }
    }

    fn eval_rule(&self, rule: &FilterRule, target: &EvalTarget<'_>) -> bool {
        match &rule.field {
            FilterField::Type => self.eval_type_rule(rule.op, &rule.value, target),
            FilterField::Status => eval_status_rule(rule.op, &rule.value, target.status),
            FilterField::Mentions => {
                self.eval_mentions_rule(rule.op, &rule.value, target.mentioned_member_ids)
            }
            FilterField::Path => self.eval_path_rule(rule.op, &rule.value, target.storage_path),
            FilterField::Tags => eval_tags_rule(rule.op, &rule.value, target.tags),
            FilterField::CreatedAt => {
                self.eval_date_rule(rule.op, &rule.value, target.created_at_ms)
            }
            FilterField::UpdatedAt => {
                self.eval_date_rule(rule.op, &rule.value, Some(target.updated_at_ms))
            }
            FilterField::Presence => {
                let active = self
                    .config
                    .presence_by_lower_path
                    .get(target.lower_path)
                    .is_some_and(|p| p.active_count > 0);
                match rule.op {
                    FilterOperator::IsEmpty | FilterOperator::NotEquals => !active,
                    _ => active,
                }
            }
            FilterField::LastPresence => {
                let cand = self
                    .config
                    .presence_by_lower_path
                    .get(target.lower_path)
                    .map(|p| p.last_seen_ms);
                self.eval_date_rule(rule.op, &rule.value, cand)
            }
            FilterField::Text => self.eval_text_rule(rule.op, &rule.value, target),
            FilterField::Property(key) => {
                self.eval_property_rule(key, rule.op, &rule.value, target)
            }
        }
    }

    fn eval_type_rule(
        &self,
        op: FilterOperator,
        value: &FilterValue,
        target: &EvalTarget<'_>,
    ) -> bool {
        let types = value.trimmed_list_values();
        if types.is_empty() {
            return true;
        }
        let matches = types.iter().any(|raw| match query_type_operand(raw) {
            QueryTypeOperand::Todo => target.has_todo,
            QueryTypeOperand::Calendar => target.has_calendar_date,
            QueryTypeOperand::Document { kind } => target.document_kind == kind,
            QueryTypeOperand::Custom => target
                .properties
                .get("type")
                .is_some_and(|actual| property_equality_key(actual) == property_equality_key(raw)),
        });
        if matches!(op, FilterOperator::NotEquals | FilterOperator::NotInList) {
            !matches
        } else {
            matches
        }
    }

    fn eval_mentions_rule(
        &self,
        op: FilterOperator,
        value: &FilterValue,
        mentioned: &HashSet<String>,
    ) -> bool {
        match op {
            FilterOperator::IsEmpty => return mentioned.is_empty(),
            FilterOperator::Exists => return !mentioned.is_empty(),
            _ => {}
        }
        let tokens = value.trimmed_list_values();
        if tokens.is_empty() {
            return true;
        }
        let matches_any = tokens.iter().any(|token| {
            let lower = token.to_ascii_lowercase();
            if lower == CURRENT_USER_TOKEN || lower == "me" {
                return self
                    .config
                    .current_member_uuid
                    .as_deref()
                    .is_some_and(|id| mentioned.contains(id));
            }
            query_member_uuid((*token).to_owned()).is_some_and(|id| mentioned.contains(&id))
        });
        match op {
            FilterOperator::NotEquals | FilterOperator::NotInList => !matches_any,
            _ => matches_any,
        }
    }

    fn eval_path_rule(&self, op: FilterOperator, value: &FilterValue, storage_path: &str) -> bool {
        let prefixes = value.trimmed_list_values();
        if prefixes.is_empty() {
            return true;
        }
        let max_depth = value.max_path_depth();
        let strict_desc = op == FilterOperator::StartsWith;
        let matched = prefixes.iter().any(|p| {
            matches_path_prefix(
                storage_path,
                p,
                &self.config.resolver,
                max_depth,
                strict_desc,
            )
        });
        match op {
            FilterOperator::NotEquals | FilterOperator::NotInList => !matched,
            _ => matched,
        }
    }

    fn eval_date_rule(
        &self,
        op: FilterOperator,
        value: &FilterValue,
        candidate_ms: Option<i64>,
    ) -> bool {
        match op {
            FilterOperator::Exists => return candidate_ms.is_some(),
            FilterOperator::IsEmpty => return candidate_ms.is_none(),
            _ => {}
        }
        let Some(cand_ms) = candidate_ms else {
            return op == FilterOperator::NotEquals;
        };
        let tz = self.config.tz;
        let Some(now_dt) = tz.timestamp_millis_opt(self.config.now_ms).single() else {
            return false;
        };
        let Some(cand_dt) = tz.timestamp_millis_opt(cand_ms).single() else {
            return false;
        };
        let today = now_dt.date_naive();
        let cand_day = cand_dt.date_naive();
        let cand_offset = (cand_day - today).num_days();

        let date_val = match value {
            FilterValue::Date(d) => d.clone(),
            FilterValue::Str(s) => {
                if let Some(p) = crate::view_engine::filter::DateFilterPreset::from_wire(s) {
                    FilterDateValue::Preset(p)
                } else {
                    FilterDateValue::Absolute(s.clone())
                }
            }
            _ => return true,
        };

        match date_val {
            FilterDateValue::Window(window) => {
                let (lo, hi) = window.bounds();
                let in_win = cand_offset >= lo && cand_offset <= hi;
                if op == FilterOperator::NotEquals {
                    !in_win
                } else {
                    in_win
                }
            }
            FilterDateValue::Preset(preset) => {
                match preset.canonical_spec(op == FilterOperator::NotEquals) {
                    DatePresetCanonicalSpec::Presence(p_op) => p_op == FilterOperator::Exists,
                    DatePresetCanonicalSpec::RelativeDayComparison {
                        op: cmp_op,
                        offset_days,
                        ..
                    } => compare_ord(cand_offset, cmp_op, i64::from(offset_days)),
                    DatePresetCanonicalSpec::Window { window, negated } => {
                        let (lo, hi) = window.bounds();
                        let in_win = cand_offset >= lo && cand_offset <= hi;
                        if negated { !in_win } else { in_win }
                    }
                }
            }
            FilterDateValue::RelativeDays(offset) => {
                compare_ord(cand_offset, op, i64::from(offset))
            }
            FilterDateValue::Relative {
                amount,
                unit,
                direction,
            } => {
                if unit.is_sub_day() {
                    let delta = match unit {
                        RelativeDateUnit::Minutes => Duration::minutes(i64::from(amount)),
                        RelativeDateUnit::Hours => Duration::hours(i64::from(amount)),
                        _ => unreachable!(),
                    };
                    let threshold_ms = match direction {
                        RelativeDateDirection::Ago => self.config.now_ms - delta.num_milliseconds(),
                        RelativeDateDirection::FromNow => {
                            self.config.now_ms + delta.num_milliseconds()
                        }
                    };
                    return compare_ord(cand_ms, op, threshold_ms);
                }
                let threshold_day = match unit {
                    RelativeDateUnit::Days => match direction {
                        RelativeDateDirection::Ago => today - Duration::days(i64::from(amount)),
                        RelativeDateDirection::FromNow => today + Duration::days(i64::from(amount)),
                    },
                    RelativeDateUnit::Weeks => match direction {
                        RelativeDateDirection::Ago => today - Duration::weeks(i64::from(amount)),
                        RelativeDateDirection::FromNow => {
                            today + Duration::weeks(i64::from(amount))
                        }
                    },
                    RelativeDateUnit::Months => match direction {
                        RelativeDateDirection::Ago => today
                            .checked_sub_months(Months::new(amount))
                            .unwrap_or(today),
                        RelativeDateDirection::FromNow => today
                            .checked_add_months(Months::new(amount))
                            .unwrap_or(today),
                    },
                    _ => unreachable!(),
                };
                compare_ord(cand_day, op, threshold_day)
            }
            FilterDateValue::Absolute(iso) => {
                let Some(parsed_day) = parse_flexible_date_to_naive_date(&iso, tz) else {
                    return false;
                };
                compare_ord(cand_day, op, parsed_day)
            }
        }
    }

    fn eval_text_rule(
        &self,
        op: FilterOperator,
        value: &FilterValue,
        target: &EvalTarget<'_>,
    ) -> bool {
        let query = value.string_value().trim();
        if query.is_empty() {
            return true;
        }
        let matches = if let Some(tag_q) = query.strip_prefix('#') {
            let tag_lower = tag_q.to_lowercase();
            target.tags.iter().any(|t| t.contains(&tag_lower))
        } else if let Some(mention_q) = query.strip_prefix('@') {
            let mq = mention_q.trim();
            let mut matching_ids = HashSet::new();
            if !mq.is_empty() && !self.config.roster.is_empty() {
                let folded = fold_diacritics_lower(mq);
                if folded == "me" {
                    if let Some(id) = &self.config.current_member_uuid {
                        matching_ids.insert(id.clone());
                    } else if let Some(id) = self.handle_lookup.match_handle(mq) {
                        matching_ids.insert(id.to_owned());
                    }
                } else {
                    if let Some(id) = self.handle_lookup.match_handle(mq) {
                        matching_ids.insert(id.to_owned());
                    }
                    for m in &self.config.roster {
                        if m.active && !m.hidden && fold_diacritics_lower(&m.name).contains(&folded)
                        {
                            matching_ids.insert(m.canonical_uuid.clone());
                        }
                    }
                }
            }
            if !matching_ids.is_empty() {
                !target.mentioned_member_ids.is_disjoint(&matching_ids)
            } else {
                let full_text = target.fallback_page_text.unwrap_or("");
                contains_case_insensitive(target.searchable_text, query)
                    || contains_case_insensitive(full_text, query)
            }
        } else if contains_case_insensitive(target.searchable_text, query) {
            true
        } else {
            let full_text = target.fallback_page_text.unwrap_or("");
            if contains_case_insensitive(full_text, query) {
                true
            } else if let Some(typo) = TypoQuery::new(query) {
                typo.matches(target.title) || typo.matches(full_text)
            } else {
                false
            }
        };
        if op == FilterOperator::NotEquals {
            !matches
        } else {
            matches
        }
    }

    fn eval_property_rule(
        &self,
        key: &str,
        op: FilterOperator,
        value: &FilterValue,
        target: &EvalTarget<'_>,
    ) -> bool {
        let norm_key = normalize_property_key_str(key);
        let Some(&entry_idx) = self.entry_idx_by_lower_path.get(target.lower_path) else {
            return false;
        };
        let obs = target
            .linked_property_idx
            .and_then(|li| self.entries[li].merged_properties.get(&norm_key))
            .or_else(|| self.entries[entry_idx].merged_properties.get(&norm_key));

        let trimmed_actual = obs.map(|o| o.raw.trim()).filter(|s| !s.is_empty());
        match op {
            FilterOperator::Exists => return trimmed_actual.is_some(),
            FilterOperator::IsEmpty => return trimmed_actual.is_none(),
            _ => {}
        }

        let resolved_type = obs
            .map(|o| o.property_type)
            .or_else(|| self.config.property_types.get(&norm_key).copied())
            .unwrap_or_else(|| {
                trimmed_actual
                    .map(infer_property_type_str)
                    .unwrap_or(FfiPropertyType::String)
            });

        match resolved_type {
            FfiPropertyType::Date | FfiPropertyType::Datetime | FfiPropertyType::DateRange => {
                if let Some(actual) = trimmed_actual
                    && let FfiParsedPropertyValue::DateRange {
                        start_iso_date,
                        start_hour,
                        start_minute,
                        end_iso_date,
                        ..
                    } = parse_property_value_str(actual, resolved_type)
                {
                    if matches!(op, FilterOperator::Equals | FilterOperator::NotEquals) {
                        let raw_target = value.string_value().trim();
                        if !raw_target.is_empty()
                            && let (Ok(target_d), Ok(start_d), Ok(end_d)) = (
                                NaiveDate::parse_from_str(raw_target, "%Y-%m-%d"),
                                NaiveDate::parse_from_str(&start_iso_date, "%Y-%m-%d"),
                                NaiveDate::parse_from_str(&end_iso_date, "%Y-%m-%d"),
                            )
                        {
                            let overlaps = target_d >= start_d && target_d <= end_d;
                            return if op == FilterOperator::NotEquals {
                                !overlaps
                            } else {
                                overlaps
                            };
                        }
                    }
                    let start_ms = parse_iso_datetime_to_ms(
                        &start_iso_date,
                        start_hour.unwrap_or(0),
                        start_minute.unwrap_or(0),
                        0,
                        self.config.tz,
                    );
                    return self.eval_date_rule(op, value, start_ms);
                }
                let cand_ms = trimmed_actual.and_then(|actual| {
                    match parse_property_value_str(actual, resolved_type) {
                        FfiParsedPropertyValue::Date { iso_date } => {
                            parse_iso_date_to_ms(&iso_date, self.config.tz)
                        }
                        FfiParsedPropertyValue::Datetime {
                            iso_date,
                            hour,
                            minute,
                            second,
                            ..
                        } => parse_iso_datetime_to_ms(
                            &iso_date,
                            hour,
                            minute,
                            second,
                            self.config.tz,
                        ),
                        _ => None,
                    }
                });
                self.eval_date_rule(op, value, cand_ms)
            }
            FfiPropertyType::Number => {
                let Some(actual) = trimmed_actual else {
                    return matches!(op, FilterOperator::NotEquals | FilterOperator::NotInList);
                };
                let FfiParsedPropertyValue::Number {
                    value: actual_num, ..
                } = parse_property_value_str(actual, FfiPropertyType::Number)
                else {
                    return matches!(op, FilterOperator::NotEquals | FilterOperator::NotInList);
                };
                let raw_list = value.list_values();
                let wanted_nums: Vec<f64> = raw_list
                    .iter()
                    .filter_map(|raw| {
                        match parse_property_value_str(raw, FfiPropertyType::Number) {
                            FfiParsedPropertyValue::Number { value: n, .. } if n.is_finite() => {
                                Some(n)
                            }
                            _ => None,
                        }
                    })
                    .collect();
                if wanted_nums.len() != raw_list.len() || wanted_nums.is_empty() {
                    return false;
                }
                let target_num = wanted_nums[0];
                match op {
                    FilterOperator::Equals | FilterOperator::InList => {
                        wanted_nums.contains(&actual_num)
                    }
                    FilterOperator::NotEquals | FilterOperator::NotInList => {
                        !wanted_nums.contains(&actual_num)
                    }
                    FilterOperator::LessThan => actual_num < target_num,
                    FilterOperator::LessThanOrEqual => actual_num <= target_num,
                    FilterOperator::GreaterThan => actual_num > target_num,
                    FilterOperator::GreaterThanOrEqual => actual_num >= target_num,
                    _ => false,
                }
            }
            FfiPropertyType::Boolean => {
                let Some(actual) = trimmed_actual else {
                    return matches!(op, FilterOperator::NotEquals | FilterOperator::NotInList);
                };
                let FfiParsedPropertyValue::Boolean { value: actual_bool } =
                    parse_property_value_str(actual, FfiPropertyType::Boolean)
                else {
                    return matches!(op, FilterOperator::NotEquals | FilterOperator::NotInList);
                };
                let raw_list = value.list_values();
                let wanted: Vec<bool> = raw_list
                    .iter()
                    .filter_map(|raw| match raw.trim().to_ascii_lowercase().as_str() {
                        "true" | "yes" | "1" => Some(true),
                        "false" | "no" | "0" => Some(false),
                        _ => None,
                    })
                    .collect();
                if wanted.is_empty() || wanted.len() != raw_list.len() {
                    return false;
                }
                match op {
                    FilterOperator::Equals | FilterOperator::InList => {
                        wanted.contains(&actual_bool)
                    }
                    FilterOperator::NotEquals | FilterOperator::NotInList => {
                        !wanted.contains(&actual_bool)
                    }
                    _ => false,
                }
            }
            FfiPropertyType::EntityMember => {
                let Some(actual) = trimmed_actual else {
                    return matches!(op, FilterOperator::NotEquals | FilterOperator::NotInList);
                };
                let wanted = value.trimmed_list_values();
                match op {
                    FilterOperator::Equals
                    | FilterOperator::InList
                    | FilterOperator::NotEquals
                    | FilterOperator::NotInList => {
                        if wanted.is_empty() {
                            return false;
                        }
                        let actual_binding = self.bind_member_value(actual);
                        let matches = wanted.iter().any(|token| {
                            let lower = token.to_ascii_lowercase();
                            if lower == CURRENT_USER_TOKEN || lower == "me" {
                                return match &actual_binding {
                                    MemberBinding::Identified(id) => {
                                        self.config.current_member_uuid.as_deref()
                                            == Some(id.as_str())
                                    }
                                    MemberBinding::Ambiguous => false,
                                    MemberBinding::Unbound => {
                                        self.matches_current_user_property_value(actual)
                                    }
                                };
                            }
                            match (&actual_binding, self.bind_member_value(token)) {
                                (MemberBinding::Identified(a), MemberBinding::Identified(b)) => {
                                    a == &b
                                }
                                (MemberBinding::Unbound, MemberBinding::Unbound) => {
                                    actual.eq_ignore_ascii_case(token)
                                }
                                _ => false,
                            }
                        });
                        if matches!(op, FilterOperator::Equals | FilterOperator::InList) {
                            matches
                        } else {
                            !matches
                        }
                    }
                    FilterOperator::Contains => {
                        wanted.iter().any(|w| contains_case_insensitive(actual, w))
                    }
                    _ => true,
                }
            }
            FfiPropertyType::Path => {
                let Some(actual) = trimmed_actual else {
                    return matches!(op, FilterOperator::NotEquals | FilterOperator::NotInList);
                };
                let wanted = value.trimmed_list_values();
                if wanted.is_empty() {
                    return true;
                }
                let clean_actual = actual.trim_matches(|c: char| c == '/' || c.is_whitespace());
                let actual_lower = clean_actual.to_lowercase();
                let matches_token = |token: &str| {
                    let clean_tok = token.trim_matches(|c: char| c == '/' || c.is_whitespace());
                    let tok_lower = clean_tok.to_lowercase();
                    if op == FilterOperator::StartsWith {
                        actual_lower == tok_lower
                            || actual_lower.starts_with(&format!("{tok_lower}/"))
                    } else {
                        actual_lower == tok_lower
                    }
                };
                match op {
                    FilterOperator::Equals
                    | FilterOperator::InList
                    | FilterOperator::StartsWith => wanted.iter().any(|t| matches_token(t)),
                    FilterOperator::NotEquals | FilterOperator::NotInList => {
                        !wanted.iter().any(|t| matches_token(t))
                    }
                    FilterOperator::Contains => wanted
                        .iter()
                        .any(|w| contains_case_insensitive(clean_actual, w)),
                    _ => true,
                }
            }
            FfiPropertyType::String => {
                let Some(actual) = trimmed_actual else {
                    return matches!(op, FilterOperator::NotEquals | FilterOperator::NotInList);
                };
                if matches!(value, FilterValue::Date(_)) {
                    let cand_ms = parse_flexible_date_to_naive_date(actual, self.config.tz)
                        .and_then(|d| {
                            parse_iso_date_to_ms(&d.format("%Y-%m-%d").to_string(), self.config.tz)
                        });
                    return self.eval_date_rule(op, value, cand_ms);
                }
                let wanted = value.trimmed_list_values();
                if wanted.is_empty() {
                    return true;
                }
                match op {
                    FilterOperator::Equals
                    | FilterOperator::InList
                    | FilterOperator::NotEquals
                    | FilterOperator::NotInList => {
                        let actual_key = property_equality_key(actual);
                        let matches = wanted.iter().any(|tok| {
                            if tok.eq_ignore_ascii_case(CURRENT_USER_TOKEN) {
                                self.matches_current_user_property_value(actual)
                            } else {
                                property_equality_key(tok) == actual_key
                            }
                        });
                        if matches!(op, FilterOperator::NotEquals | FilterOperator::NotInList) {
                            !matches
                        } else {
                            matches
                        }
                    }
                    FilterOperator::Contains => {
                        wanted.iter().any(|w| contains_case_insensitive(actual, w))
                    }
                    FilterOperator::StartsWith => {
                        let actual_l = actual.to_lowercase();
                        wanted
                            .iter()
                            .any(|w| actual_l.starts_with(&w.to_lowercase()))
                    }
                    FilterOperator::LessThan => {
                        natural_cmp(actual, wanted[0]) == std::cmp::Ordering::Less
                    }
                    FilterOperator::LessThanOrEqual => {
                        natural_cmp(actual, wanted[0]) != std::cmp::Ordering::Greater
                    }
                    FilterOperator::GreaterThan => {
                        natural_cmp(actual, wanted[0]) == std::cmp::Ordering::Greater
                    }
                    FilterOperator::GreaterThanOrEqual => {
                        natural_cmp(actual, wanted[0]) != std::cmp::Ordering::Less
                    }
                    _ => true,
                }
            }
        }
    }

    fn bind_member_value(&self, raw: &str) -> MemberBinding {
        if let Some(uuid) = query_member_uuid(raw.to_owned()) {
            return MemberBinding::Identified(uuid);
        }
        if let Some((id, _)) = parse_member_reference(raw)
            && let Some(uuid) = query_member_uuid(id)
        {
            return MemberBinding::Identified(uuid);
        }
        if self.config.roster.is_empty() {
            return MemberBinding::Unbound;
        }
        let matching: Vec<&RosterMember> = self
            .config
            .roster
            .iter()
            .filter(|m| {
                m.name.eq_ignore_ascii_case(raw)
                    || m.choice_label(&self.config.roster)
                        .eq_ignore_ascii_case(raw)
            })
            .collect();
        match matching.len() {
            0 => MemberBinding::Unbound,
            1 => MemberBinding::Identified(matching[0].canonical_uuid.clone()),
            _ => MemberBinding::Ambiguous,
        }
    }

    fn matches_current_user_property_value(&self, raw: &str) -> bool {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return false;
        }
        if let Some(uuid) = query_member_uuid(trimmed.to_owned()) {
            return self.config.current_member_uuid.as_deref() == Some(uuid.as_str());
        }
        if let Some((id, fallback)) = parse_member_reference(trimmed) {
            if let Some(uuid) = query_member_uuid(id) {
                return self.config.current_member_uuid.as_deref() == Some(uuid.as_str());
            }
            if let Some(fb) = fallback
                && self
                    .config
                    .current_member_names
                    .contains(&fb.to_lowercase())
            {
                return true;
            }
        }
        self.config
            .current_member_names
            .contains(&trimmed.to_lowercase())
    }
}

enum MemberBinding {
    Identified(String),
    Ambiguous,
    Unbound,
}

struct EvalTarget<'a> {
    document_kind: DocumentKind,
    has_todo: bool,
    has_calendar_date: bool,
    status: Option<&'a str>,
    storage_path: &'a str,
    lower_path: &'a str,
    title: &'a str,
    searchable_text: &'a str,
    tags: &'a HashSet<String>,
    mentioned_member_ids: &'a HashSet<String>,
    created_at_ms: Option<i64>,
    updated_at_ms: i64,
    properties: &'a HashMap<String, String>,
    fallback_page_text: Option<&'a str>,
    linked_property_idx: Option<usize>,
}

fn eval_status_rule(op: FilterOperator, value: &FilterValue, actual: Option<&str>) -> bool {
    let actual_lower = actual.unwrap_or("").to_ascii_lowercase();
    let wanted: Vec<String> = value
        .trimmed_list_values()
        .into_iter()
        .map(str::to_ascii_lowercase)
        .collect();
    match op {
        FilterOperator::Exists => !actual_lower.is_empty(),
        FilterOperator::IsEmpty => actual_lower.is_empty(),
        FilterOperator::Equals | FilterOperator::InList => {
            !wanted.is_empty() && wanted.contains(&actual_lower)
        }
        FilterOperator::NotEquals | FilterOperator::NotInList => {
            wanted.is_empty() || !wanted.contains(&actual_lower)
        }
        _ => true,
    }
}

fn eval_tags_rule(op: FilterOperator, value: &FilterValue, tags: &HashSet<String>) -> bool {
    match op {
        FilterOperator::IsEmpty => return tags.is_empty(),
        FilterOperator::Exists => return !tags.is_empty(),
        _ => {}
    }
    let wanted: HashSet<String> = value
        .list_values()
        .into_iter()
        .map(|s| {
            s.trim_matches(|c: char| c == '#' || c.is_whitespace())
                .to_lowercase()
        })
        .filter(|s| !s.is_empty())
        .collect();
    if wanted.is_empty() {
        return true;
    }
    let has_any = !wanted.is_disjoint(tags);
    match op {
        FilterOperator::NotEquals | FilterOperator::NotInList => !has_any,
        _ => has_any,
    }
}

pub fn matches_path_prefix(
    candidate_storage_path: &str,
    raw_prefix: &str,
    resolver: &PathResolver,
    max_depth: Option<i32>,
    strict_descendants: bool,
) -> bool {
    let logical_prefix = normalized_path_prefix_query(raw_prefix);
    if logical_prefix.is_empty() && max_depth.is_none() {
        return true;
    }
    let candidate_logical = WorkspacePath::parse_normalized(candidate_storage_path)
        .map(|wp| resolver.logical_for_storage(&wp).comparison_key())
        .unwrap_or_else(|_| normalized_path_prefix_query(candidate_storage_path));

    if candidate_logical == logical_prefix {
        return !strict_descendants && max_depth.is_none();
    }
    let descendant_prefix = if logical_prefix.is_empty() {
        "/".to_owned()
    } else {
        format!("{logical_prefix}/")
    };
    if !candidate_logical.starts_with(&descendant_prefix) {
        return false;
    }
    let Some(limit) = max_depth else {
        return true;
    };
    let relative = &candidate_logical[descendant_prefix.len()..];
    let depth = relative.split('/').filter(|s| !s.is_empty()).count();
    depth > 0 && depth <= limit as usize
}

fn merge_live_properties(
    persisted: &HashMap<String, PropertyObservation>,
    live: Option<&HashMap<String, PropertyObservation>>,
) -> HashMap<String, PropertyObservation> {
    let Some(live_map) = live else {
        return persisted.clone();
    };
    let mut out: HashMap<String, PropertyObservation> = persisted
        .iter()
        .filter(|(_, v)| v.provider != PropertyProvider::Presence)
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect();
    for (k, observed) in live_map {
        let replace = match out.get(k) {
            None => true,
            Some(captured) => {
                observed.provider == PropertyProvider::Presence
                    || captured.provider == PropertyProvider::Authored
            }
        };
        if replace {
            out.insert(k.clone(), observed.clone());
        }
    }
    out
}

fn property_equality_key(raw: &str) -> String {
    raw.trim().case_fold().collect()
}

fn contains_case_insensitive(haystack: &str, needle: &str) -> bool {
    let h = fold_diacritics_lower(haystack);
    let n = fold_diacritics_lower(needle);
    h.contains(&n)
}

fn compare_ord<T: Ord>(lhs: T, op: FilterOperator, rhs: T) -> bool {
    match op {
        FilterOperator::Equals => lhs == rhs,
        FilterOperator::NotEquals => lhs != rhs,
        FilterOperator::LessThan => lhs < rhs,
        FilterOperator::LessThanOrEqual => lhs <= rhs,
        FilterOperator::GreaterThan => lhs > rhs,
        FilterOperator::GreaterThanOrEqual => lhs >= rhs,
        _ => lhs == rhs,
    }
}

fn parse_flexible_date_to_naive_date(raw: &str, tz: Tz) -> Option<NaiveDate> {
    let trimmed = raw.trim();
    if let Ok(d) = NaiveDate::parse_from_str(trimmed, "%Y-%m-%d") {
        return Some(d);
    }
    if let Ok(dt) = chrono::DateTime::parse_from_rfc3339(trimmed) {
        return Some(dt.with_timezone(&tz).date_naive());
    }
    if let FfiParsedPropertyValue::Datetime { iso_date, .. } =
        parse_property_value_str(trimmed, FfiPropertyType::Datetime)
    {
        return NaiveDate::parse_from_str(&iso_date, "%Y-%m-%d").ok();
    }
    None
}

fn contains_negated_rule(group: &FilterGroup) -> bool {
    group.children.iter().any(|n| match n {
        FilterNode::Rule(r) => matches!(
            r.op,
            FilterOperator::NotEquals | FilterOperator::NotInList | FilterOperator::IsEmpty
        ),
        FilterNode::Group(sub) => contains_negated_rule(sub),
    })
}

fn excluded_entry_kinds(group: &FilterGroup) -> HashSet<DocumentKind> {
    let mut excluded: HashSet<DocumentKind> = [DocumentKind::View, DocumentKind::Template]
        .into_iter()
        .collect();
    fn visit(group: &FilterGroup, excluded: &mut HashSet<DocumentKind>) {
        for child in &group.children {
            match child {
                FilterNode::Group(nested) => visit(nested, excluded),
                FilterNode::Rule(rule) => {
                    if rule.field != FilterField::Type
                        || !matches!(rule.op, FilterOperator::Equals | FilterOperator::InList)
                    {
                        continue;
                    }
                    for raw in rule.value.trimmed_list_values() {
                        if let QueryTypeOperand::Document { kind } = query_type_operand(raw)
                            && excludes_from_content(kind)
                        {
                            excluded.remove(&kind);
                        }
                    }
                }
            }
        }
    }
    visit(group, &mut excluded);
    excluded
}

fn explicitly_targets_hidden_path(group: &FilterGroup, hidden_prefixes: &[String]) -> bool {
    let hidden_norm: Vec<String> = hidden_prefixes
        .iter()
        .map(|p| normalized_path_prefix_query(p))
        .filter(|p| !p.is_empty())
        .collect();
    fn visit(group: &FilterGroup, hidden_norm: &[String]) -> bool {
        for node in &group.children {
            match node {
                FilterNode::Group(sub) => {
                    if visit(sub, hidden_norm) {
                        return true;
                    }
                }
                FilterNode::Rule(rule) => {
                    if rule.field != FilterField::Path {
                        continue;
                    }
                    if !matches!(
                        rule.op,
                        FilterOperator::Equals
                            | FilterOperator::StartsWith
                            | FilterOperator::InList
                    ) {
                        continue;
                    }
                    for raw in rule.value.trimmed_list_values() {
                        let key = normalized_path_prefix_query(raw);
                        if !key.is_empty()
                            && hidden_norm
                                .iter()
                                .any(|h| key == *h || key.starts_with(&format!("{h}/")))
                        {
                            return true;
                        }
                    }
                }
            }
        }
        false
    }
    visit(group, &hidden_norm)
}

fn editor_body_slice(markdown: &str) -> &str {
    let Ok(header) = crate::markdown::parse_frontmatter(markdown) else {
        return markdown;
    };
    let (prefix, _, body) = header.body_envelope();
    if !header.has_frontmatter() {
        return if prefix.is_empty() { markdown } else { body };
    }
    if header.semantic_properties().is_some() {
        body
    } else {
        markdown
    }
}

fn extract_body_mentions_excluding_fences(body: &str, lookup: &HandleLookup) -> Vec<String> {
    let mut open_fence = None;
    let mut ids = Vec::new();
    for line in body.lines() {
        if crate::link_rewrite::inside_fenced_code(line, &mut open_fence) {
            continue;
        }
        ids.extend(extract_mentioned_member_ids(line, lookup));
    }
    ids
}

fn extract_preview(body: &str, title: &str) -> Option<String> {
    let mut open_fence = None;
    let mut skipped_title = false;
    for line in body.lines() {
        if crate::link_rewrite::inside_fenced_code(line, &mut open_fence) {
            continue;
        }
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let cleaned = trimmed.trim_start_matches('#').trim();
        if cleaned.is_empty() {
            continue;
        }
        if !skipped_title && cleaned == title {
            skipped_title = true;
            continue;
        }
        return Some(cleaned.to_owned());
    }
    None
}

struct TypoQuery {
    words: Vec<Vec<char>>,
    allows_typo: Vec<bool>,
}

impl TypoQuery {
    fn new(query: &str) -> Option<Self> {
        let folded = fold_diacritics_lower(query);
        let words: Vec<Vec<char>> = folded
            .split_whitespace()
            .map(|w| w.chars().collect::<Vec<_>>())
            .collect();
        if words.is_empty() || !words.iter().all(|w| w.iter().all(|c| c.is_alphanumeric())) {
            return None;
        }
        let allows_typo: Vec<bool> = words
            .iter()
            .map(|w| w.len() >= 4 && w.iter().all(|c| c.is_alphabetic()))
            .collect();
        if !allows_typo.iter().any(|&b| b) {
            return None;
        }
        Some(Self { words, allows_typo })
    }

    fn matches(&self, text: &str) -> bool {
        let folded = fold_diacritics_lower(text);
        let candidates: Vec<Vec<char>> = folded
            .split(|c: char| !c.is_alphanumeric())
            .filter(|w| !w.is_empty())
            .map(|w| w.chars().collect())
            .collect();
        if candidates.len() < self.words.len() {
            return false;
        }
        for start in 0..=(candidates.len() - self.words.len()) {
            if self.matches_slice(&candidates[start..start + self.words.len()]) {
                return true;
            }
        }
        false
    }

    fn matches_slice(&self, candidates: &[Vec<char>]) -> bool {
        let mut used_typo = false;
        for (idx, cand) in candidates.iter().enumerate() {
            let word = &self.words[idx];
            if cand == word {
                continue;
            }
            if used_typo
                || !self.allows_typo[idx]
                || cand.len().abs_diff(word.len()) > 1
                || !cand.iter().all(|c| c.is_alphabetic())
                || !is_one_edit_apart(word, cand)
            {
                return false;
            }
            used_typo = true;
        }
        true
    }
}

fn is_one_edit_apart(a: &[char], b: &[char]) -> bool {
    let (shorter, longer) = if a.len() <= b.len() { (a, b) } else { (b, a) };
    let prefix = shorter
        .iter()
        .zip(longer.iter())
        .take_while(|(x, y)| x == y)
        .count();
    if shorter.len() < longer.len() {
        return shorter[prefix..] == longer[prefix + 1..];
    }
    if prefix == shorter.len() {
        return false;
    }
    if shorter[prefix + 1..] == longer[prefix + 1..] {
        return true;
    }
    prefix + 1 < shorter.len()
        && shorter[prefix] == longer[prefix + 1]
        && shorter[prefix + 1] == longer[prefix]
        && shorter[prefix + 2..] == longer[prefix + 2..]
}

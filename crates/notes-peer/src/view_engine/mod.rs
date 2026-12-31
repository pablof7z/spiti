//! Canonical Rust ViewEngine: parsing, validation, 1-level `extends` resolution,
//! SQLite WAL candidate planning, filter evaluation, sorting, sticky retention,
//! Kanban bucketing/folding, Todo extraction, Calendar projection, and live-dependency analysis.

pub mod calendar;
pub mod deps;
pub mod eval;
pub mod ffi;
pub mod filter;
pub mod kanban;
pub mod planner;
pub mod schema;
pub mod sort;
pub mod todos;

use std::{
    collections::{HashMap, HashSet},
    time::{SystemTime, UNIX_EPOCH},
};

use chrono_tz::Tz;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::{
    LogicalPathMapping, PeerNotePresence, PeerRoster,
    logical_path::{LogicalPath, PathResolver},
    markdown::DocumentKind,
    property_schema::{
        FfiPropertyType, PropertyObservation, normalize_property_key_str, parse_member_reference,
        query_member_uuid,
    },
    view_definition::{ViewDefinition, capture_view_definitions},
};

pub use eval::{
    EvalNoteInput, EvalWorkspace, EvalWorkspaceConfig, EvaluatedEntry, KanbanBoardResult,
    KanbanCard, KanbanChildCard, KanbanColumnBucket, NotePresenceData, PageTodoSignature,
    RetainedCalendarInput, RetainedTodoInput, StickyRetentionInput, ViewEvaluationResult,
};
pub use ffi::*;
pub use filter::{FilterGroup, conjoin_filters, prepare_filter};
pub use schema::{
    BlockPayload, ViewDefinitionSource, ViewDocument, ViewPresentation,
    execution_query_from_payload, parse_block_payload_json, resolve_execution_view,
    resolve_inline_view_block,
};
pub use sort::{SortClause, SortSpec};
pub use todos::RosterMember;

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum ViewEngineError {
    #[error("{detail}")]
    InvalidQuery { detail: String },
    #[error("{detail}")]
    MissingView { path: String, detail: String },
    #[error("{detail}")]
    MissingBase {
        missing_path: String,
        detail: String,
    },
    #[error("{detail}")]
    ChainedBase { base_path: String, detail: String },
    #[error("{detail}")]
    UnknownTimeZone { time_zone: String, detail: String },
    #[error("{detail}")]
    Storage { detail: String },
}

impl ViewEngineError {
    pub fn invalid(detail: impl Into<String>) -> Self {
        Self::InvalidQuery {
            detail: detail.into(),
        }
    }

    pub fn storage(detail: impl Into<String>) -> Self {
        Self::Storage {
            detail: detail.into(),
        }
    }
}

pub fn resolve_time_zone(raw: Option<&str>) -> Result<Tz, ViewEngineError> {
    let Some(ident) = raw.map(str::trim).filter(|s| !s.is_empty()) else {
        return Ok(Tz::UTC);
    };
    ident
        .parse::<Tz>()
        .map_err(|_| ViewEngineError::UnknownTimeZone {
            time_zone: ident.to_owned(),
            detail: format!("Unknown time zone '{ident}'"),
        })
}

pub fn now_epoch_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

pub fn parse_property_types_map(
    wire: &HashMap<String, String>,
) -> HashMap<String, FfiPropertyType> {
    let mut out = HashMap::with_capacity(wire.len());
    for (k, v) in wire {
        let norm = normalize_property_key_str(k);
        if !norm.is_empty()
            && let Some(pt) = FfiPropertyType::from_wire(v)
        {
            out.insert(norm, pt);
        }
    }
    out
}

pub fn roster_members_from_peer(roster: Option<&PeerRoster>) -> Vec<RosterMember> {
    let Some(r) = roster else {
        return Vec::new();
    };
    r.members
        .iter()
        .filter_map(|m| {
            let uuid = query_member_uuid(m.id.clone())?;
            Some(RosterMember {
                id: m.id.clone(),
                canonical_uuid: uuid,
                name: m.name.clone(),
                detail: m.detail.clone(),
                active: m.active,
                hidden: m.hidden,
            })
        })
        .collect()
}

pub fn presence_map_from_peer(presence: &[PeerNotePresence]) -> HashMap<String, NotePresenceData> {
    let mut out = HashMap::with_capacity(presence.len());
    for p in presence {
        if p.last_seen_ms > 0 {
            out.insert(
                p.path.to_lowercase(),
                NotePresenceData {
                    active_count: p.active.len() as u32,
                    last_seen_ms: p.last_seen_ms as i64,
                },
            );
        }
    }
    out
}

// MARK: - Rust-Only Host / CLI / Hook Evaluation Contracts

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NoteQueryOverlay {
    #[serde(default)]
    pub include_view_notes: bool,
    #[serde(default)]
    pub filter: Value,
    #[serde(default)]
    pub sort: Vec<String>,
    #[serde(default)]
    pub limit: Option<u32>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchEvaluateRequest {
    #[serde(default)]
    pub view_json: Option<Value>,
    #[serde(default)]
    pub view_path: Option<String>,
    #[serde(default)]
    pub extra_text: Option<String>,
    #[serde(default)]
    pub member_id_override: Option<String>,
    #[serde(default)]
    pub time_zone: Option<String>,
    #[serde(default)]
    pub note_query: Option<NoteQueryOverlay>,
    #[serde(default)]
    pub include_note_payload: bool,
    #[serde(default)]
    pub now_ms: Option<i64>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EvaluatedNotePayload {
    pub path: String,
    pub storage_path: String,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    pub created_by: Option<String>,
    pub markdown: String,
    pub properties: HashMap<String, Value>,
}

#[derive(Clone, Debug)]
pub struct SearchEvaluateResult {
    pub evaluation: ViewEvaluationResult,
    pub payloads: Vec<EvaluatedNotePayload>,
}

/// In-process snapshot input for daemon hooks (`match_only: true`, `uses_sort: false`).
pub struct SnapshotMatchInput {
    pub notes: Vec<EvalNoteInput>,
    pub catalog_mappings: Vec<LogicalPathMapping>,
    pub view_definitions: Vec<ViewDefinition>,
    pub view_json: Option<Value>,
    pub view_path: Option<String>,
    pub member_id: Option<String>,
    pub roster: Vec<RosterMember>,
    pub presence: Vec<PeerNotePresence>,
    pub property_types: HashMap<String, String>,
    pub unavailable_property_keys: Vec<String>,
    pub match_path: String,
    pub time_zone: Option<String>,
    pub now_ms: i64,
}

/// Evaluates whether `input.match_path` matches the hook's `view_path` / `view_json` query
/// in-process with `uses_sort: false` (matching `main.swift`'s `matchOnly: true`).
pub fn evaluate_snapshot_match(input: SnapshotMatchInput) -> Result<bool, ViewEngineError> {
    let tz = resolve_time_zone(input.time_zone.as_deref())?;
    let mappings = input
        .catalog_mappings
        .into_iter()
        .map(LogicalPathMapping::into_path_info)
        .collect::<anyhow::Result<Vec<_>>>()
        .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
    let resolver = PathResolver::from_resolved_paths(mappings);

    let (active_view, restriction) = resolve_view_and_restriction(
        input.view_path.as_deref(),
        input.view_json.as_ref(),
        &input.view_definitions,
        None,
    )?;

    let current_member_uuid = input
        .member_id
        .as_deref()
        .and_then(|raw| query_member_uuid(raw.to_owned()));
    let current_member_names: HashSet<String> = input
        .roster
        .iter()
        .filter(|m| current_member_uuid.as_deref() == Some(m.canonical_uuid.as_str()))
        .map(|m| m.name.trim().to_lowercase())
        .filter(|s| !s.is_empty())
        .collect();

    let config = EvalWorkspaceConfig {
        resolver,
        roster: input.roster,
        current_member_uuid,
        current_member_names,
        property_types: parse_property_types_map(&input.property_types),
        unavailable_property_keys: input
            .unavailable_property_keys
            .into_iter()
            .map(|k| normalize_property_key_str(&k))
            .collect(),
        presence_by_lower_path: presence_map_from_peer(&input.presence),
        live_properties: HashMap::new(),
        available_live_property_keys: HashSet::new(),
        unseen_paths_lower: HashSet::new(),
        hidden_path_prefixes: Vec::new(),
        include_hidden: true,
        include_view_notes: false,
        excluding_host_path_lower: None,
        candidate_path: Some(input.match_path.clone()),
        sticky_retention: None,
        uses_sort: false,
        tz,
        now_ms: input.now_ms,
    };

    let workspace = EvalWorkspace::build(input.notes, config);
    workspace.validate(&active_view, restriction.as_ref())?;

    let mut view_for_match = active_view;
    view_for_match.sort = SortSpec {
        clauses: Vec::new(),
        limit: None,
    };
    let result = workspace.evaluate(&view_for_match, "", restriction.as_ref());
    if let Some(err) = result.execution_error {
        return Err(ViewEngineError::invalid(err));
    }
    Ok(result
        .matching_note_paths
        .iter()
        .any(|p| p.eq_ignore_ascii_case(&input.match_path)))
}

fn resolve_view_and_restriction(
    view_path: Option<&str>,
    view_json: Option<&Value>,
    view_definitions: &[ViewDefinition],
    note_query: Option<&NoteQueryOverlay>,
) -> Result<(ViewDocument, Option<FilterGroup>), ViewEngineError> {
    let mut active_view = if let Some(raw_vp) = view_path.map(str::trim).filter(|s| !s.is_empty()) {
        let lookup = |target: &str| -> Option<ViewDefinitionSource> {
            view_definitions
                .iter()
                .find(|d| {
                    d.path.eq_ignore_ascii_case(target)
                        || d.requested_path.eq_ignore_ascii_case(target)
                })
                .map(|d| ViewDefinitionSource {
                    path: d.path.clone(),
                    markdown: d.text.clone(),
                    directory: LogicalPath::parse(&d.directory).ok(),
                })
        };
        let root_def = lookup(raw_vp).ok_or_else(|| ViewEngineError::MissingView {
            path: raw_vp.to_owned(),
            detail: format!("View note not found at '{raw_vp}'"),
        })?;
        resolve_execution_view(&root_def, &lookup)?.0
    } else if let Some(val) = view_json {
        let payload = parse_block_payload_json(val, true, false)?;
        execution_query_from_payload(payload)?
    } else {
        execution_query_from_payload(BlockPayload::default())?
    };

    let mut restriction = if view_path.is_some()
        && let Some(val) = view_json
    {
        let payload = parse_block_payload_json(val, true, false)?;
        Some(execution_query_from_payload(payload)?.filter)
    } else {
        None
    };

    if let Some(overlay) = note_query {
        if active_view.view_as != ViewPresentation::Notes {
            return Err(ViewEngineError::invalid(
                "Path listing and query reads require a Notes View.",
            ));
        }
        let raw_filter = if overlay.filter.is_null() {
            FilterGroup::default()
        } else {
            filter::parse_filter_group_json(&overlay.filter, true, "overlay")?
        };
        let prepared = prepare_filter(&raw_filter, None)?;
        restriction = Some(match restriction {
            Some(existing) => conjoin_filters(existing, prepared),
            None => prepared,
        });
        let clauses = if overlay.sort.is_empty() {
            active_view.sort.clauses.clone()
        } else {
            let mut parsed = Vec::with_capacity(overlay.sort.len());
            for tok in &overlay.sort {
                parsed.push(SortClause::from_wire_token(tok, true)?);
            }
            parsed
        };
        active_view.sort = SortSpec {
            clauses,
            limit: overlay.limit.or(active_view.sort.limit),
        };
    }

    Ok((active_view, restriction))
}

impl crate::LocalNotes {
    /// Evaluates a CLI/daemon `SearchEvaluateRequest` directly in-process over the SQLite WAL
    /// search tables (zero `LoroDoc` decodes, zero subprocesses).
    pub fn evaluate_search_request(
        &self,
        request: SearchEvaluateRequest,
    ) -> Result<SearchEvaluateResult, ViewEngineError> {
        let tz = resolve_time_zone(request.time_zone.as_deref())?;
        let now_ms = request.now_ms.unwrap_or_else(now_epoch_ms);

        let mut store = self
            .store
            .lock()
            .map_err(|_| ViewEngineError::storage("failed to lock checkpoint store"))?;
        let catalog = store
            .file_catalog()
            .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
        let group = self
            .property_read_context_preloaded(&store)
            .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
        let peer_roster =
            self.roster_from_people(group.people.as_ref(), group.local_npub.as_deref());
        let presence = Self::active_presence(&catalog, group.presence.values().cloned().collect());

        let view_definitions = request
            .view_path
            .as_deref()
            .map(|path| {
                capture_view_definitions(path, |definition| {
                    store.read_view_definition(&catalog, definition)
                })
            })
            .transpose()
            .map_err(|e| ViewEngineError::MissingView {
                path: request.view_path.clone().unwrap_or_default(),
                detail: format!("{e:#}"),
            })?
            .unwrap_or_default();

        let (active_view, restriction) = resolve_view_and_restriction(
            view_definitions
                .first()
                .map(|v| v.path.as_str())
                .or(request.view_path.as_deref()),
            request.view_json.as_ref(),
            &view_definitions,
            request.note_query.as_ref(),
        )?;

        let definition_paths: HashSet<&str> =
            view_definitions.iter().map(|v| v.path.as_str()).collect();

        // Candidate prefilter via SQLite WAL (when safe).
        let effective_filter = match &restriction {
            Some(r) => conjoin_filters(active_view.filter.clone(), r.clone()),
            None => active_view.filter.clone(),
        };
        let empty_live = HashSet::new();
        let candidate_rooms = if active_view.view_as == ViewPresentation::Notes
            && !request
                .extra_text
                .as_deref()
                .is_some_and(|t| !t.trim().is_empty())
        {
            planner::plan_candidate_rooms(store.connection(), &effective_filter, false, &empty_live)
        } else {
            None
        };

        // For Todos views, linked checklist targets must also be loaded so linked-note checked/properties work.
        let candidate_entries: Vec<(&str, &str)> = catalog
            .active()
            .filter_map(|entry| {
                let path = entry.path.as_str();
                if definition_paths.contains(path) {
                    return None;
                }
                if let Some(ref rooms) = candidate_rooms
                    && !rooms.contains(entry.room.as_str())
                {
                    return None;
                }
                Some((entry.room.as_str(), path))
            })
            .collect();

        let room_refs: Vec<&str> = candidate_entries.iter().map(|(r, _)| *r).collect();
        let mut indexed_by_room = store
            .read_notes_markdown_for_rooms(&room_refs)
            .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;

        let mut notes = Vec::with_capacity(candidate_entries.len());
        let mut payload_index: HashMap<
            String,
            (i64, i64, String, HashMap<String, PropertyObservation>),
        > = if request.include_note_payload {
            HashMap::with_capacity(candidate_entries.len())
        } else {
            HashMap::new()
        };

        for (room, path) in candidate_entries {
            let (markdown, properties, history) =
                if let Some(indexed) = indexed_by_room.remove(room) {
                    let (props, hist) = self
                        .project_indexed_note_properties(&store, &group, room, &indexed)
                        .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
                    (indexed.markdown, props, hist)
                } else {
                    let checkpoint = store
                        .load(room)
                        .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
                    let document = &checkpoint.document;
                    let md = document.get_text("content").to_string();
                    let (props, hist) = self
                        .project_note_properties(&store, &group, room, &md, document)
                        .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
                    (md, props, hist)
                };
            let created_opt = (history.created_at_ms > 0).then_some(history.created_at_ms);
            if request.include_note_payload {
                payload_index.insert(
                    path.to_owned(),
                    (
                        history.created_at_ms,
                        history.updated_at_ms,
                        markdown.clone(),
                        properties.values.clone(),
                    ),
                );
            }
            notes.push(EvalNoteInput {
                storage_path: path.to_owned(),
                markdown,
                created_at_ms: created_opt,
                updated_at_ms: history.updated_at_ms,
                resolved_properties: properties.values,
                is_archived: false,
            });
        }

        let roster = roster_members_from_peer(peer_roster.as_ref());
        let effective_member_raw = request
            .member_id_override
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .or_else(|| {
                peer_roster
                    .as_ref()
                    .and_then(|r| r.current_member_id.as_deref())
            });
        let current_member_uuid =
            effective_member_raw.and_then(|raw| query_member_uuid(raw.to_owned()));
        let current_member_names: HashSet<String> = roster
            .iter()
            .filter(|m| current_member_uuid.as_deref() == Some(m.canonical_uuid.as_str()))
            .map(|m| m.name.trim().to_lowercase())
            .filter(|s| !s.is_empty())
            .collect();

        let mappings: Vec<crate::logical_path::LogicalPathInfo> = catalog
            .active_paths()
            .map(|path| LogicalPathMapping::from_path(catalog.resolver(), path))
            .map(LogicalPathMapping::into_path_info)
            .collect::<anyhow::Result<Vec<_>>>()
            .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
        let resolver = PathResolver::from_resolved_paths(mappings);

        let config = EvalWorkspaceConfig {
            resolver,
            roster,
            current_member_uuid,
            current_member_names,
            property_types: parse_property_types_map(&group.property_types),
            unavailable_property_keys: self
                .plugin_registry()
                .unavailable_note_properties()
                .into_iter()
                .map(|k| normalize_property_key_str(&k))
                .collect(),
            presence_by_lower_path: presence_map_from_peer(&presence),
            live_properties: HashMap::new(),
            available_live_property_keys: HashSet::new(),
            unseen_paths_lower: HashSet::new(),
            hidden_path_prefixes: Vec::new(),
            include_hidden: true,
            include_view_notes: request
                .note_query
                .as_ref()
                .is_some_and(|q| q.include_view_notes),
            excluding_host_path_lower: None,
            candidate_path: None,
            sticky_retention: None,
            uses_sort: true,
            tz,
            now_ms,
        };

        let workspace = EvalWorkspace::build(notes, config);
        workspace.validate(&active_view, restriction.as_ref())?;
        let evaluation = workspace.evaluate(
            &active_view,
            request.extra_text.as_deref().unwrap_or(""),
            restriction.as_ref(),
        );
        if let Some(err) = &evaluation.execution_error {
            return Err(ViewEngineError::invalid(err.clone()));
        }

        let mut payloads = Vec::new();
        if request.include_note_payload {
            for entry in &evaluation.entries {
                if let Some((created_at_ms, updated_at_ms, markdown, props)) =
                    payload_index.remove(&entry.storage_path)
                {
                    let created_by = props
                        .get("created_by")
                        .and_then(|obs| parse_member_reference(&obs.raw).map(|(id, _)| id));
                    let properties: HashMap<String, Value> = props
                        .into_iter()
                        .map(|(k, obs)| (k, obs.json_scalar()))
                        .collect();
                    payloads.push(EvaluatedNotePayload {
                        path: entry.logical_path.clone(),
                        storage_path: entry.storage_path.clone(),
                        created_at_ms,
                        updated_at_ms,
                        created_by,
                        markdown,
                        properties,
                    });
                }
            }
        }

        Ok(SearchEvaluateResult {
            evaluation,
            payloads,
        })
    }

    pub(crate) fn load_workspace_for_view_eval(
        &self,
        store: &mut crate::checkpoint::CheckpointStore,
        options: &FfiViewEvalOptions,
        candidate_rooms: Option<&HashSet<String>>,
    ) -> Result<(EvalWorkspace, crate::checkpoint::FileCatalog), ViewEngineError> {
        let tz = resolve_time_zone(options.time_zone.as_deref())?;
        let now_ms = options.now_ms.unwrap_or_else(now_epoch_ms);
        let catalog = store
            .file_catalog()
            .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
        let group = self
            .property_read_context_preloaded(store)
            .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
        let peer_roster =
            self.roster_from_people(group.people.as_ref(), group.local_npub.as_deref());

        let presence_by_lower_path = if let Some(ref ov) = options.presence_override {
            let mut m = HashMap::with_capacity(ov.len());
            for p in ov {
                if p.last_seen_ms > 0 {
                    m.insert(
                        p.storage_path.to_lowercase(),
                        NotePresenceData {
                            active_count: p.active_count,
                            last_seen_ms: p.last_seen_ms,
                        },
                    );
                }
            }
            m
        } else {
            let active =
                Self::active_presence(&catalog, group.presence.values().cloned().collect());
            presence_map_from_peer(&active)
        };

        let candidate_entries: Vec<(&str, &str)> = catalog
            .active()
            .filter_map(|entry| {
                if let Some(rooms) = candidate_rooms
                    && !rooms.contains(entry.room.as_str())
                {
                    return None;
                }
                Some((entry.room.as_str(), entry.path.as_str()))
            })
            .collect();

        let room_refs: Vec<&str> = candidate_entries.iter().map(|(r, _)| *r).collect();
        let mut indexed_by_room = store
            .read_notes_markdown_for_rooms(&room_refs)
            .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;

        let mut notes = Vec::with_capacity(candidate_entries.len());
        for (room, path) in candidate_entries {
            let (markdown, properties, history) =
                if let Some(indexed) = indexed_by_room.remove(room) {
                    let (props, hist) = self
                        .project_indexed_note_properties(store, &group, room, &indexed)
                        .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
                    (indexed.markdown, props, hist)
                } else {
                    let checkpoint = store
                        .load(room)
                        .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
                    let document = &checkpoint.document;
                    let md = document.get_text("content").to_string();
                    let (props, hist) = self
                        .project_note_properties(store, &group, room, &md, document)
                        .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
                    (md, props, hist)
                };
            let created_opt = (history.created_at_ms > 0).then_some(history.created_at_ms);
            notes.push(EvalNoteInput {
                storage_path: path.to_owned(),
                markdown,
                created_at_ms: created_opt,
                updated_at_ms: history.updated_at_ms,
                resolved_properties: properties.values,
                is_archived: false,
            });
        }

        let roster = roster_members_from_peer(peer_roster.as_ref());
        let effective_member_raw = options
            .current_member_id_override
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .or_else(|| {
                peer_roster
                    .as_ref()
                    .and_then(|r| r.current_member_id.as_deref())
            });
        let current_member_uuid =
            effective_member_raw.and_then(|raw| query_member_uuid(raw.to_owned()));
        let mut current_member_names: HashSet<String> = options
            .current_member_names_override
            .iter()
            .map(|n| n.trim().to_lowercase())
            .filter(|s| !s.is_empty())
            .collect();
        if current_member_names.is_empty() {
            for m in &roster {
                if current_member_uuid.as_deref() == Some(m.canonical_uuid.as_str()) {
                    let n = m.name.trim().to_lowercase();
                    if !n.is_empty() {
                        current_member_names.insert(n);
                    }
                }
            }
        }

        let mut live_properties: HashMap<String, HashMap<String, PropertyObservation>> =
            HashMap::with_capacity(options.live_properties.len());
        for entry in &options.live_properties {
            let mut normalized = HashMap::with_capacity(entry.properties.len());
            for (k, v) in &entry.properties {
                normalized.insert(normalize_property_key_str(k), v.clone());
            }
            live_properties.insert(entry.storage_path.clone(), normalized);
        }

        let available_live_property_keys: HashSet<String> = options
            .available_live_property_keys
            .iter()
            .map(|k| normalize_property_key_str(k))
            .filter(|k| !k.is_empty())
            .collect();

        let mappings: Vec<crate::logical_path::LogicalPathInfo> = catalog
            .active_paths()
            .map(|path| LogicalPathMapping::from_path(catalog.resolver(), path))
            .map(LogicalPathMapping::into_path_info)
            .collect::<anyhow::Result<Vec<_>>>()
            .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
        let resolver = PathResolver::from_resolved_paths(mappings);

        let config = EvalWorkspaceConfig {
            resolver,
            roster,
            current_member_uuid,
            current_member_names,
            property_types: parse_property_types_map(&group.property_types),
            unavailable_property_keys: self
                .plugin_registry()
                .unavailable_note_properties()
                .into_iter()
                .map(|k| normalize_property_key_str(&k))
                .collect(),
            presence_by_lower_path,
            live_properties,
            available_live_property_keys,
            unseen_paths_lower: options
                .unseen_paths
                .iter()
                .map(|p| p.to_lowercase())
                .collect(),
            hidden_path_prefixes: options.hidden_path_prefixes.clone(),
            include_hidden: options.include_hidden,
            include_view_notes: options.include_view_notes,
            excluding_host_path_lower: options
                .excluding_host_path
                .as_deref()
                .map(str::to_lowercase),
            candidate_path: options.candidate_path.clone(),
            sticky_retention: options.sticky_retention.clone().map(Into::into),
            uses_sort: options.uses_sort,
            tz,
            now_ms,
        };

        let workspace = EvalWorkspace::build(notes, config);
        Ok((workspace, catalog))
    }

    pub(crate) fn list_view_documents_locked(
        &self,
        store: &mut crate::checkpoint::CheckpointStore,
    ) -> Result<Vec<ViewDocument>, ViewEngineError> {
        let catalog = store
            .file_catalog()
            .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
        let active_rooms: Vec<(&str, &str)> = catalog
            .active()
            .map(|e| (e.room.as_str(), e.path.as_str()))
            .collect();
        let room_refs: Vec<&str> = active_rooms.iter().map(|(r, _)| *r).collect();
        let mut indexed = store
            .read_notes_markdown_for_rooms(&room_refs)
            .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;

        let mut views = Vec::new();
        for (room, path) in active_rooms {
            let markdown = if let Some(row) = indexed.remove(room) {
                row.markdown
            } else {
                let cp = store
                    .load(room)
                    .map_err(|e| ViewEngineError::storage(format!("{e:#}")))?;
                cp.document.get_text("content").to_string()
            };
            let meta = crate::markdown::frontmatter_metadata(&markdown);
            if meta.kind == Some(DocumentKind::View)
                && let Ok(view) = schema::parse_view_document(path, &markdown, false)
            {
                views.push(view);
            }
        }
        views.sort_by(|a, b| a.id.to_lowercase().cmp(&b.id.to_lowercase()));
        Ok(views)
    }
}

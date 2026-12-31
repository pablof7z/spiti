//! In-process View evaluation wire types and CLI output projections for `spiti-host`.

use anyhow::{Result, ensure};
use notes_peer::{
    PeerRoster,
    view_engine::{
        EvaluatedNotePayload, KanbanBoardResult, SearchEvaluateResult, ViewEvaluationResult,
    },
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::{note_edit::sha256_hex, workspace_peer::NoteListItem};

/// A member record passed to hook evaluation for `"me"` / `@mention` / `assigned` rules.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct SearchMember {
    pub id: String,
    pub name: String,
    pub detail: Option<String>,
    pub active: bool,
    pub hidden: bool,
}

/// Roster and property schema context captured alongside hook events.
#[derive(Clone, Debug, Default)]
pub struct SearchRoster {
    pub current_member_id: Option<String>,
    pub(crate) members: Vec<SearchMember>,
    pub property_types: std::collections::HashMap<String, String>,
}

impl SearchRoster {
    pub(crate) fn from_parts(
        roster: Option<PeerRoster>,
        property_types: std::collections::HashMap<String, String>,
    ) -> Self {
        Self {
            current_member_id: roster.as_ref().and_then(|r| r.current_member_id.clone()),
            members: roster
                .map(|r| {
                    r.members
                        .into_iter()
                        .map(|member| SearchMember {
                            id: member.id,
                            name: member.name,
                            detail: member.detail,
                            active: member.active,
                            hidden: member.hidden,
                        })
                        .collect()
                })
                .unwrap_or_default(),
            property_types,
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchEvalEntry {
    pub path: String,
    pub title: String,
    pub kind: String,
    #[serde(default)]
    pub tags: Vec<String>,
    pub updated_at_ms: i64,
    pub is_archived: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchEvalTodoItem {
    pub id: String,
    pub text: String,
    pub level: i64,
    pub is_checked: bool,
    #[serde(default)]
    pub parent_id: Option<String>,
    #[serde(default)]
    pub link_target: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchEvalTodoGroup {
    pub path: String,
    pub title: String,
    #[serde(default)]
    pub items: Vec<SearchEvalTodoItem>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchEvalCalendarItem {
    pub id: String,
    pub path: String,
    pub title: String,
    pub property_key: String,
    pub property_type: String,
    pub start_ms: i64,
    pub end_ms: i64,
    pub is_all_day: bool,
}

/// Typed 6-field response emitted by `spiti search` and `ControlRequest::SearchEvaluate`.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchEvalResponse {
    #[serde(default)]
    pub matching_count: usize,
    #[serde(default)]
    pub matching_note_paths: Vec<String>,
    #[serde(default)]
    pub entries: Vec<SearchEvalEntry>,
    #[serde(default)]
    pub todo_groups: Vec<SearchEvalTodoGroup>,
    #[serde(default)]
    pub calendar_items: Vec<SearchEvalCalendarItem>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kanban_board: Option<Value>,
}

impl SearchEvalResponse {
    pub fn from_view_evaluation(result: ViewEvaluationResult) -> Self {
        let entries = result
            .entries
            .into_iter()
            .map(|e| SearchEvalEntry {
                path: e.storage_path,
                title: e.display_title,
                kind: e.document_kind.as_str().to_owned(),
                tags: e.tags,
                updated_at_ms: e.updated_at_ms,
                is_archived: e.is_archived,
            })
            .collect();

        let todo_groups = result
            .todo_groups
            .into_iter()
            .map(|g| {
                let mut all: Vec<_> = g.items.into_iter().chain(g.completed_items).collect();
                all.sort_by_key(|it| it.line_location);
                let items = all
                    .into_iter()
                    .map(|it| SearchEvalTodoItem {
                        id: it.id,
                        text: it.display_text,
                        level: i64::from(it.indent_level),
                        is_checked: it.is_checked,
                        parent_id: it.parent_id,
                        link_target: it.link_target,
                    })
                    .collect();
                SearchEvalTodoGroup {
                    path: g.page_path,
                    title: g.title,
                    items,
                }
            })
            .collect();

        let calendar_items = result
            .calendar_items
            .into_iter()
            .map(|c| SearchEvalCalendarItem {
                id: c.id,
                path: c.page_path,
                title: c.title,
                property_key: c.property_key,
                property_type: c.property_type.as_wire().to_owned(),
                start_ms: c.start_ms,
                end_ms: c.end_ms,
                is_all_day: c.is_all_day,
            })
            .collect();

        let kanban_board = result.kanban_board.map(kanban_board_to_json);

        Self {
            matching_count: result.matching_count as usize,
            matching_note_paths: result.matching_note_paths,
            entries,
            todo_groups,
            calendar_items,
            kanban_board,
        }
    }
}

fn kanban_board_to_json(board: KanbanBoardResult) -> Value {
    let columns: Vec<Value> = board
        .buckets
        .into_iter()
        .map(|bucket| {
            let cards: Vec<Value> = bucket
                .cards
                .into_iter()
                .map(|card| {
                    let children: Vec<Value> = card
                        .children
                        .into_iter()
                        .map(|ch| {
                            json!({
                                "path": ch.entry.logical_path,
                                "title": ch.entry.display_title,
                                "propertyValue": ch.property_value,
                            })
                        })
                        .collect();
                    json!({
                        "path": card.entry.logical_path,
                        "title": card.entry.display_title,
                        "children": children,
                    })
                })
                .collect();
            json!({
                "id": bucket.id,
                "title": bucket.title,
                "color": bucket.color.as_str(),
                "isCatchAll": bucket.is_catch_all,
                "startsFolded": bucket.starts_folded,
                "cards": cards,
            })
        })
        .collect();
    json!({
        "columns": columns,
        "totalVisibleCount": board.total_visible_count,
    })
}

/// Typed CLI output for `spiti search`.
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchCommandOutput {
    pub group: String,
    #[serde(flatten)]
    pub result: SearchEvalResponse,
}

pub enum QueryRead {
    Markdown(String),
    Json(Value),
}

/// Single in-process response returned by `ControlRequest::SearchEvaluate`.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchEvaluateResponse {
    pub group: String,
    pub result: SearchEvalResponse,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub payloads: Vec<EvaluatedNotePayload>,
}

impl SearchEvaluateResponse {
    pub fn from_engine(
        group: String,
        evaluated: SearchEvaluateResult,
        resolver: &notes_peer::logical_path::PathResolver,
    ) -> Self {
        let mut response = SearchEvalResponse::from_view_evaluation(evaluated.evaluation);
        crate::cli_path::sanitize_search_result(&mut response, resolver);
        Self {
            group,
            result: response,
            payloads: evaluated.payloads,
        }
    }

    pub fn into_search_result(self) -> SearchCommandOutput {
        SearchCommandOutput {
            group: self.group,
            result: self.result,
        }
    }

    pub fn list(&self) -> Vec<NoteListItem> {
        self.payloads
            .iter()
            .map(|p| NoteListItem {
                path: p.path.clone(),
                created_at_ms: p.created_at_ms,
                updated_at_ms: p.updated_at_ms,
                created_by: p.created_by.clone(),
            })
            .collect()
    }

    pub fn read(&self, structured: bool) -> Result<QueryRead> {
        ensure!(!self.payloads.is_empty(), "no notes match the query");
        ensure!(
            self.payloads.len() == 1,
            "query matches multiple notes; narrow it or use --limit 1"
        );
        let captured = &self.payloads[0];
        if !structured {
            return Ok(QueryRead::Markdown(captured.markdown.clone()));
        }
        let rendered = json!({
            "path": captured.path,
            "properties": captured.properties,
            "markdown": captured.markdown,
            "sha256": sha256_hex(&captured.markdown),
            "created_at_ms": captured.created_at_ms,
            "updated_at_ms": captured.updated_at_ms,
        });
        Ok(QueryRead::Json(rendered))
    }
}

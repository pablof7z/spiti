use std::{
    collections::{HashMap, HashSet},
    env,
    ffi::OsStr,
    path::{Path, PathBuf},
};

use anyhow::{Context, Result, bail, ensure};
use notes_peer::{
    LogicalPathMapping, PeerRoster, SearchNote, logical_path::PathResolver,
    workspace_path::WorkspacePath,
};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::{
    cli_path::sanitize_search_result,
    control_socket::NoteListItem,
    outline::{CapturedReadNote, DocumentOutline},
};

/// A member record passed to `spiti-search-engine` for `"me"` / `@mention` / `assigned` rules.
#[derive(Clone, Debug, Default, Serialize)]
pub(crate) struct SearchMember {
    pub id: String,
    pub name: String,
    pub detail: Option<String>,
    pub active: bool,
    pub hidden: bool,
}

/// Roster and property schema context passed to `spiti-search-engine`.
#[derive(Clone, Debug, Default)]
pub struct SearchRoster {
    pub current_member_id: Option<String>,
    pub(crate) members: Vec<SearchMember>,
    pub property_types: std::collections::HashMap<String, String>,
}

impl SearchRoster {
    pub(crate) fn from_parts(
        roster: Option<PeerRoster>,
        property_types: HashMap<String, String>,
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

/// Note content as consumed by the evaluator. Storage metadata stays in notes-peer.
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct SearchEngineNote {
    pub path: String,
    #[serde(rename = "text")]
    pub markdown: String,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    pub properties: HashMap<String, notes_peer::property_schema::PropertyObservation>,
}

impl From<SearchNote> for SearchEngineNote {
    fn from(note: SearchNote) -> Self {
        Self {
            path: note.path,
            markdown: note.markdown,
            created_at_ms: note.created_at_ms,
            updated_at_ms: note.updated_at_ms,
            properties: note.properties,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct NoteSelectionSnapshot {
    group: Value,
    notes: Vec<SearchEngineNote>,
    catalog_mappings: Vec<LogicalPathMapping>,
}

#[derive(Deserialize)]
struct SelectedPath {
    path: String,
}

pub enum QueryRead {
    Markdown(String),
    Json(Value),
}

pub struct EvaluatedSearch {
    pub group: Value,
    result: Value,
    resolver: PathResolver,
    active_paths: HashSet<String>,
    notes: HashMap<String, SearchEngineNote>,
}

impl EvaluatedSearch {
    pub fn from_snapshot(snapshot: &Value, result: Value) -> Result<Self> {
        let captured = NoteSelectionSnapshot::deserialize(snapshot)
            .context("invalid captured notes from the peer")?;
        let mappings = captured
            .catalog_mappings
            .into_iter()
            .map(LogicalPathMapping::into_path_info)
            .collect::<Result<Vec<_>>>()?;
        let active_paths = mappings
            .iter()
            .map(|mapping| mapping.storage_path.comparison_key())
            .collect();
        let notes = captured
            .notes
            .into_iter()
            .map(|note| (note.path.clone(), note))
            .collect();
        Ok(Self {
            group: captured.group,
            result,
            resolver: PathResolver::from_resolved_paths(mappings),
            active_paths,
            notes,
        })
    }

    pub fn into_search_result(self) -> Value {
        let mut result = self.result;
        sanitize_search_result(&mut result, &self.resolver);
        result["group"] = self.group;
        result
    }

    fn selected_notes(&self) -> Result<Vec<&SearchEngineNote>> {
        let paths = Vec::<SelectedPath>::deserialize(&self.result["entries"])
            .context("search evaluator did not return note entries")?;
        paths
            .iter()
            .map(|entry| {
                self.notes
                    .get(&entry.path)
                    .context("search result has no captured note")
            })
            .collect()
    }

    pub fn list(&self) -> Result<Vec<NoteListItem>> {
        self.selected_notes()?
            .into_iter()
            .map(|note| {
                let path = WorkspacePath::parse(&note.path)?;
                Ok(NoteListItem {
                    path: self.resolver.logical_for_storage(&path).as_str().to_owned(),
                    created_at_ms: note.created_at_ms,
                    updated_at_ms: note.updated_at_ms,
                    created_by: note.properties.get("created_by").and_then(|observation| {
                        notes_peer::property_schema::parse_member_reference(&observation.raw)
                            .map(|(id, _)| id)
                    }),
                })
            })
            .collect()
    }

    pub fn read(&self, structured: bool) -> Result<QueryRead> {
        let matches = self.selected_notes()?;
        ensure!(!matches.is_empty(), "no notes match the query");
        ensure!(
            matches.len() == 1,
            "query matches multiple notes; narrow it or use --limit 1"
        );
        let captured = matches[0];
        if !structured {
            return Ok(QueryRead::Markdown(captured.markdown.clone()));
        }
        let path = WorkspacePath::parse(&captured.path)?;
        let mut rendered = DocumentOutline::render_captured_note(
            &path,
            &captured.markdown,
            0,
            &self.resolver,
            &captured.properties,
            &|path| self.active_paths.contains(&path.comparison_key()),
            &|path| {
                Ok(self.notes.get(path.as_str()).map(|note| CapturedReadNote {
                    markdown: note.markdown.clone(),
                    properties: note.properties.clone(),
                }))
            },
        )?;
        rendered["created_at_ms"] = captured.created_at_ms.into();
        rendered["updated_at_ms"] = captured.updated_at_ms.into();
        Ok(QueryRead::Json(rendered))
    }
}

pub(crate) fn engine_presence(item: notes_peer::PeerNotePresence) -> Value {
    serde_json::json!({
        "path": item.path,
        "activeCount": item.active.len(),
        "lastSeenMs": item.last_seen_ms,
        "lastEndpoint": item.last_endpoint,
        "lastPresentity": item.last_presentity,
        "lastName": item.last_name,
        "active": item.active.into_iter().map(|peer| serde_json::json!({
            "endpoint": peer.endpoint,
            "presentity": peer.presentity,
            "name": peer.name,
            "editing": peer.editing,
            "activity": peer.activity,
        })).collect::<Vec<_>>(),
    })
}

/// Wire request shared by CLI search and hook evaluation.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct SearchEngineRequest<'a> {
    #[serde(rename = "group_id")]
    pub group_id: String,
    pub member_id: Option<String>,
    pub members: Vec<SearchMember>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub presence: Option<Vec<Value>>,
    pub property_types: HashMap<String, String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub unavailable_property_keys: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub match_only: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub match_path: Option<String>,
    pub notes: Vec<SearchEngineNote>,
    #[serde(skip_serializing_if = "<[notes_peer::view_definition::ViewDefinition]>::is_empty")]
    pub view_definitions: &'a [notes_peer::view_definition::ViewDefinition],
    pub catalog_mappings: &'a [notes_peer::LogicalPathMapping],
    #[serde(skip_serializing_if = "Option::is_none")]
    pub view: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub view_path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub time_zone: Option<&'a str>,
    pub now_ms: i64,
}

/// Resolves the `spiti-search-engine` executable path, checking `SPITI_SEARCH_ENGINE`
/// first, then a sibling binary beside the current executable, then `PATH`, and on
/// macOS/Catalyst standard local CLI install directories (including `~/.cargo/bin`).
pub fn resolve_search_engine_path() -> Result<PathBuf> {
    let override_path = env::var_os("SPITI_SEARCH_ENGINE");
    let current_exe = env::current_exe().context("resolve current executable path")?;
    let path_env = env::var_os("PATH");
    let home = env::var_os("HOME");
    resolve_search_engine_path_with(
        override_path.as_deref(),
        &current_exe,
        path_env.as_deref(),
        home.as_deref(),
    )
}

fn resolve_search_engine_path_with(
    override_path: Option<&OsStr>,
    current_exe: &Path,
    path_env: Option<&OsStr>,
    home: Option<&OsStr>,
) -> Result<PathBuf> {
    if let Some(override_path) = override_path.filter(|v| !v.is_empty()) {
        let path = PathBuf::from(override_path);
        ensure!(
            path.is_file(),
            "spiti-search-engine not found at {} (set SPITI_SEARCH_ENGINE or install beside spiti)",
            path.display()
        );
        return Ok(path);
    }

    let sibling = current_exe.with_file_name("spiti-search-engine");
    if sibling.is_file() {
        return Ok(sibling);
    }

    if let Some(path_env) = path_env.filter(|v| !v.is_empty()) {
        for dir in env::split_paths(path_env) {
            if dir.as_os_str().is_empty() {
                continue;
            }
            let candidate = dir.join("spiti-search-engine");
            if candidate.is_file() {
                return Ok(candidate);
            }
        }
    }

    #[cfg(any(target_os = "macos", target_abi = "macabi"))]
    {
        let mut candidates = Vec::new();
        if let Some(home) = home.filter(|v| !v.is_empty()) {
            let home_dir = PathBuf::from(home);
            candidates.push(home_dir.join(".local/bin/spiti-search-engine"));
            candidates.push(home_dir.join(".cargo/bin/spiti-search-engine"));
        }
        candidates.push(PathBuf::from("/opt/homebrew/bin/spiti-search-engine"));
        candidates.push(PathBuf::from("/usr/local/bin/spiti-search-engine"));
        for candidate in candidates {
            if candidate.is_file() {
                return Ok(candidate);
            }
        }
    }

    #[cfg(not(any(target_os = "macos", target_abi = "macabi")))]
    let _ = home;

    bail!(
        "spiti-search-engine not found at {} (set SPITI_SEARCH_ENGINE or install beside spiti)",
        sibling.display()
    );
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use tempfile::TempDir;

    #[test]
    fn resolves_from_path_when_not_beside_exe() {
        let tmp = TempDir::new().unwrap();
        let app_exe = tmp.path().join("Spiti+.app/Contents/MacOS/Spiti");
        let bin_dir = tmp.path().join("custom-bin");
        fs::create_dir_all(&bin_dir).unwrap();
        let engine = bin_dir.join("spiti-search-engine");
        fs::write(&engine, b"").unwrap();

        let path_env = env::join_paths([&bin_dir]).unwrap();
        let resolved =
            resolve_search_engine_path_with(None, &app_exe, Some(path_env.as_os_str()), None)
                .unwrap();
        assert_eq!(resolved, engine);
    }

    #[cfg(any(target_os = "macos", target_abi = "macabi"))]
    #[test]
    fn resolves_from_cargo_bin_when_running_from_mac_app() {
        let tmp = TempDir::new().unwrap();
        let app_exe = tmp.path().join("Spiti+.app/Contents/MacOS/Spiti");
        let cargo_bin = tmp.path().join(".cargo/bin");
        fs::create_dir_all(&cargo_bin).unwrap();
        let engine = cargo_bin.join("spiti-search-engine");
        fs::write(&engine, b"").unwrap();

        let resolved = resolve_search_engine_path_with(
            None,
            &app_exe,
            Some(OsStr::new("/usr/bin:/bin")),
            Some(tmp.path().as_os_str()),
        )
        .unwrap();
        assert_eq!(resolved, engine);
    }
}

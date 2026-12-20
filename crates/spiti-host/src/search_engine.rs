use std::{collections::HashMap, env, path::PathBuf};

use anyhow::{Context, Result, bail, ensure};
use notes_peer::{LocalNotes, PeerRoster, SearchNote};
use serde::Serialize;
use serde_json::Value;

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
    pub fn from_peer(peer: &LocalNotes) -> Self {
        Self::from_parts(
            peer.roster().ok().flatten(),
            peer.property_registry().unwrap_or_default(),
        )
    }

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
#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct SearchEngineNote {
    pub path: String,
    #[serde(rename = "text")]
    pub markdown: String,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    #[serde(default, skip_serializing_if = "HashMap::is_empty")]
    pub plugin_properties: HashMap<String, String>,
}

impl From<SearchNote> for SearchEngineNote {
    fn from(note: SearchNote) -> Self {
        Self {
            path: note.path,
            markdown: note.markdown,
            created_at_ms: note.created_at_ms,
            updated_at_ms: note.updated_at_ms,
            plugin_properties: note.plugin_properties,
        }
    }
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
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub plugin_owned_property_keys: Vec<String>,
    pub notes: Vec<SearchEngineNote>,
    pub catalog_paths: &'a [String],
    #[serde(skip_serializing_if = "Option::is_none")]
    pub view: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub view_path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub time_zone: Option<&'a str>,
}

/// Resolves the `spiti-search-engine` executable path, checking `SPITI_SEARCH_ENGINE`
/// first, then a sibling binary beside the current executable, and on macOS/Catalyst
/// standard local CLI install directories.
pub fn resolve_search_engine_path() -> Result<PathBuf> {
    if let Some(override_path) = env::var_os("SPITI_SEARCH_ENGINE").filter(|v| !v.is_empty()) {
        let path = PathBuf::from(override_path);
        ensure!(
            path.is_file(),
            "spiti-search-engine not found at {} (set SPITI_SEARCH_ENGINE or install beside spiti)",
            path.display()
        );
        return Ok(path);
    }

    let sibling = env::current_exe()
        .context("resolve current executable path")?
        .with_file_name("spiti-search-engine");
    if sibling.is_file() {
        return Ok(sibling);
    }

    #[cfg(any(target_os = "macos", target_abi = "macabi"))]
    {
        let mut candidates = Vec::new();
        if let Some(home) = env::var_os("HOME").filter(|v| !v.is_empty()) {
            candidates.push(PathBuf::from(home).join(".local/bin/spiti-search-engine"));
        }
        candidates.push(PathBuf::from("/opt/homebrew/bin/spiti-search-engine"));
        candidates.push(PathBuf::from("/usr/local/bin/spiti-search-engine"));
        for candidate in candidates {
            if candidate.is_file() {
                return Ok(candidate);
            }
        }
    }

    bail!(
        "spiti-search-engine not found at {} (set SPITI_SEARCH_ENGINE or install beside spiti)",
        sibling.display()
    );
}

use std::{
    collections::HashMap,
    env,
    ffi::OsStr,
    path::{Path, PathBuf},
};

use anyhow::{Context, Result, bail, ensure};
use notes_peer::{PeerRoster, SearchNote};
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
    pub(crate) fn resolve_member_operand(
        &self,
        acting_as: Option<&str>,
        operand: &str,
    ) -> Option<&str> {
        let operand = operand.trim();
        if operand.eq_ignore_ascii_case("me") || operand.eq_ignore_ascii_case("current_user") {
            let acting_id = acting_as.or(self.current_member_id.as_deref())?;
            return self
                .members
                .iter()
                .find(|member| member.id.eq_ignore_ascii_case(acting_id))
                .map(|member| member.id.as_str());
        }
        let mut matches = self.members.iter().filter(|member| {
            member.id.eq_ignore_ascii_case(operand)
                || member.name.eq_ignore_ascii_case(operand)
                || member.detail.as_ref().is_some_and(|detail| {
                    format!("{} ({detail})", member.name).eq_ignore_ascii_case(operand)
                })
        });
        let member = matches.next()?;
        matches.next().is_none().then_some(member.id.as_str())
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

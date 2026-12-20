use std::{
    fs,
    path::{Path, PathBuf},
    time::{SystemTime, UNIX_EPOCH},
};

use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

const REGISTRY_SCHEMA_VERSION: u32 = 1;
const SHORT_ID_ALPHABET: &[u8] = b"abcdefghijklmnopqrstuvwxyz0123456789";
const SHORT_ID_LEN: usize = 8;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, uniffi::Record)]
pub struct LocalWorkspaceRecord {
    /// Stable 8-character lowercase alphanumeric ID (`~/.spiti/workspaces/<id>/`).
    pub id: String,
    /// Canonical filesystem path to the user's directory (symlinks resolved).
    pub root_path: String,
    /// Display name (defaults to directory basename, editable).
    pub name: String,
    /// Optional synced group UUID once promoted via Turn on Sync / Share….
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group_id: Option<String>,
    /// Unix epoch milliseconds when first registered.
    pub created_at_ms: i64,
    /// Unix epoch milliseconds when last opened/focused.
    pub last_active_at_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LocalWorkspaceMatch {
    pub record: LocalWorkspaceRecord,
    pub state_dir: String,
    /// Relative logical path inside the matched workspace (e.g. `docs/guide.md`), or `None` if root.
    pub relative_path: Option<String>,
    /// `true` when this call created a new entry in `workspaces.json`.
    pub created: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct LocalWorkspaceRegistryFile {
    #[serde(default = "default_schema_version")]
    schema_version: u32,
    #[serde(default)]
    workspaces: Vec<LocalWorkspaceRecord>,
}

fn default_schema_version() -> u32 {
    REGISTRY_SCHEMA_VERSION
}

impl Default for LocalWorkspaceRegistryFile {
    fn default() -> Self {
        Self {
            schema_version: REGISTRY_SCHEMA_VERSION,
            workspaces: Vec::new(),
        }
    }
}

/// Resolves the base Spiti directory for local workspaces (`~/.spiti`, or `~/.spiti/dev`
/// when `SPITI_DEV_ISOLATION=1`, or `SPITI_WORKSPACES_BASE_DIR` if explicitly overridden).
pub fn default_workspaces_base_dir() -> Result<PathBuf> {
    if let Ok(override_dir) = std::env::var("SPITI_WORKSPACES_BASE_DIR") {
        let trimmed = override_dir.trim();
        if !trimmed.is_empty() {
            return Ok(PathBuf::from(trimmed));
        }
    }
    let home = std::env::var_os("HOME")
        .filter(|v| !v.is_empty())
        .context("HOME environment variable is not set")?;
    let base = PathBuf::from(home).join(".spiti");
    if std::env::var("SPITI_DEV_ISOLATION").as_deref() == Ok("1") {
        Ok(base.join("dev"))
    } else {
        Ok(base)
    }
}

pub fn registry_file_path(base_dir: &Path) -> PathBuf {
    base_dir.join("workspaces.json")
}

pub fn workspace_state_dir(base_dir: &Path, id: &str) -> PathBuf {
    base_dir.join("workspaces").join(id)
}

/// Computes a deterministic-length random short ID (8 lowercase alphanumeric chars)
/// unique within `existing`.
fn generate_short_id(existing: &[LocalWorkspaceRecord]) -> String {
    loop {
        let bytes = Uuid::new_v4();
        let raw = bytes.as_bytes();
        let mut id = String::with_capacity(SHORT_ID_LEN);
        for b in raw.iter().take(SHORT_ID_LEN) {
            let idx = (*b as usize) % SHORT_ID_ALPHABET.len();
            id.push(SHORT_ID_ALPHABET[idx] as char);
        }
        if !existing.iter().any(|entry| entry.id == id) {
            return id;
        }
    }
}

fn now_epoch_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn default_workspace_name(dir: &Path) -> String {
    dir.file_name()
        .and_then(|name| name.to_str())
        .map(str::trim)
        .filter(|name| !name.is_empty())
        .unwrap_or("Workspace")
        .to_owned()
}

pub fn load_registry(base_dir: &Path) -> Result<Vec<LocalWorkspaceRecord>> {
    let path = registry_file_path(base_dir);
    let data = match fs::read_to_string(&path) {
        Ok(data) => data,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(err) => return Err(err).with_context(|| format!("failed to read {}", path.display())),
    };
    let file: LocalWorkspaceRegistryFile = serde_json::from_str(&data)
        .with_context(|| format!("failed to parse {}", path.display()))?;
    Ok(file.workspaces)
}

fn save_registry(base_dir: &Path, workspaces: &[LocalWorkspaceRecord]) -> Result<()> {
    fs::create_dir_all(base_dir)
        .with_context(|| format!("failed to create {}", base_dir.display()))?;
    let path = registry_file_path(base_dir);
    let file = LocalWorkspaceRegistryFile {
        schema_version: REGISTRY_SCHEMA_VERSION,
        workspaces: workspaces.to_vec(),
    };
    let json = serde_json::to_string_pretty(&file)?;
    let tmp = base_dir.join(format!(".workspaces.json.tmp-{}", Uuid::new_v4()));
    fs::write(&tmp, json.as_bytes())
        .with_context(|| format!("failed to write {}", tmp.display()))?;
    fs::rename(&tmp, &path).with_context(|| format!("failed to replace {}", path.display()))?;
    Ok(())
}

/// Finds the existing local workspace whose canonical `root_path` is the longest
/// path-component prefix of `canonical_target`.
/// Uses `Path::strip_prefix` (component-level), so `/tmp/foo-bar` NEVER matches `/tmp/foo`.
pub fn find_enclosing_workspace<'a>(
    records: &'a [LocalWorkspaceRecord],
    canonical_target: &Path,
) -> Option<(&'a LocalWorkspaceRecord, PathBuf)> {
    let mut best: Option<(&'a LocalWorkspaceRecord, usize, PathBuf)> = None;
    for record in records {
        let root = Path::new(&record.root_path);
        let Ok(rel) = canonical_target.strip_prefix(root) else {
            continue;
        };
        let depth = root.components().count();
        let replace = match &best {
            None => true,
            Some((_, best_depth, _)) => depth > *best_depth,
        };
        if replace {
            best = Some((record, depth, rel.to_path_buf()));
        }
    }
    best.map(|(record, _, rel)| (record, rel))
}

/// Resolves `target_dir` (canonicalized, symlinks resolved) against `base_dir/workspaces.json`.
/// If `target_dir` matches or falls inside an already-registered local workspace root, reuses
/// that entry (updating `last_active_at_ms`). Otherwise allocates a new short ID and persists it.
pub fn register_or_resolve_in(base_dir: &Path, target_dir: &Path) -> Result<LocalWorkspaceMatch> {
    let canonical = fs::canonicalize(target_dir)
        .with_context(|| format!("could not resolve folder {}", target_dir.display()))?;
    ensure!(
        canonical.is_dir(),
        "path is not a directory: {}",
        canonical.display()
    );

    let mut records = load_registry(base_dir)?;
    let now = now_epoch_ms();

    if let Some((matched, rel)) = find_enclosing_workspace(&records, &canonical) {
        let matched_id = matched.id.clone();
        let relative_path = if rel.as_os_str().is_empty() {
            None
        } else {
            Some(
                rel.components()
                    .map(|c| c.as_os_str().to_string_lossy().into_owned())
                    .collect::<Vec<_>>()
                    .join("/"),
            )
        };
        if let Some(entry) = records.iter_mut().find(|r| r.id == matched_id) {
            entry.last_active_at_ms = now;
        }
        save_registry(base_dir, &records)?;
        let updated = records
            .into_iter()
            .find(|r| r.id == matched_id)
            .expect("matched entry present");
        let state_dir = workspace_state_dir(base_dir, &updated.id);
        fs::create_dir_all(&state_dir)?;
        return Ok(LocalWorkspaceMatch {
            record: updated,
            state_dir: state_dir.to_string_lossy().into_owned(),
            relative_path,
            created: false,
        });
    }

    let id = generate_short_id(&records);
    let record = LocalWorkspaceRecord {
        id: id.clone(),
        root_path: canonical.to_string_lossy().into_owned(),
        name: default_workspace_name(&canonical),
        group_id: None,
        created_at_ms: now,
        last_active_at_ms: now,
    };
    records.push(record.clone());
    save_registry(base_dir, &records)?;
    let state_dir = workspace_state_dir(base_dir, &id);
    fs::create_dir_all(&state_dir)?;

    Ok(LocalWorkspaceMatch {
        record,
        state_dir: state_dir.to_string_lossy().into_owned(),
        relative_path: None,
        created: true,
    })
}

pub fn update_workspace_group_in(
    base_dir: &Path,
    id: &str,
    group_id: Option<String>,
    name: Option<String>,
) -> Result<bool> {
    let mut records = load_registry(base_dir)?;
    let Some(entry) = records.iter_mut().find(|r| r.id == id) else {
        return Ok(false);
    };
    entry.group_id = group_id;
    if let Some(name) = name {
        let trimmed = name.trim();
        if !trimmed.is_empty() {
            entry.name = trimmed.to_owned();
        }
    }
    entry.last_active_at_ms = now_epoch_ms();
    save_registry(base_dir, &records)?;
    Ok(true)
}

pub fn remove_workspace_in(base_dir: &Path, id: &str) -> Result<bool> {
    let mut records = load_registry(base_dir)?;
    let before = records.len();
    records.retain(|r| r.id != id);
    if records.len() == before {
        return Ok(false);
    }
    save_registry(base_dir, &records)?;
    Ok(true)
}

// --- UniFFI exports for Spiti+ Mac Catalyst ---

#[derive(Debug, uniffi::Error)]
pub enum LocalWorkspaceError {
    OperationFailed { detail: String },
}

impl std::fmt::Display for LocalWorkspaceError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::OperationFailed { detail } => f.write_str(detail),
        }
    }
}

impl std::error::Error for LocalWorkspaceError {}

fn resolve_base(base_dir_override: Option<String>) -> Result<PathBuf, LocalWorkspaceError> {
    if let Some(dir) = base_dir_override.filter(|s| !s.trim().is_empty()) {
        return Ok(PathBuf::from(dir));
    }
    default_workspaces_base_dir().map_err(|err| LocalWorkspaceError::OperationFailed {
        detail: err.to_string(),
    })
}

#[uniffi::export]
pub fn local_workspace_register_or_resolve(
    folder_path: String,
    base_dir_override: Option<String>,
) -> Result<LocalWorkspaceMatch, LocalWorkspaceError> {
    let base = resolve_base(base_dir_override)?;
    register_or_resolve_in(&base, Path::new(&folder_path)).map_err(|err| {
        LocalWorkspaceError::OperationFailed {
            detail: err.to_string(),
        }
    })
}

#[uniffi::export]
pub fn local_workspace_list(
    base_dir_override: Option<String>,
) -> Result<Vec<LocalWorkspaceRecord>, LocalWorkspaceError> {
    let base = resolve_base(base_dir_override)?;
    load_registry(&base).map_err(|err| LocalWorkspaceError::OperationFailed {
        detail: err.to_string(),
    })
}

#[uniffi::export]
pub fn local_workspace_state_dir(
    id: String,
    base_dir_override: Option<String>,
) -> Result<String, LocalWorkspaceError> {
    let base = resolve_base(base_dir_override)?;
    Ok(workspace_state_dir(&base, &id)
        .to_string_lossy()
        .into_owned())
}

#[uniffi::export]
pub fn local_workspace_update_group(
    id: String,
    group_id: Option<String>,
    name: Option<String>,
    base_dir_override: Option<String>,
) -> Result<bool, LocalWorkspaceError> {
    let base = resolve_base(base_dir_override)?;
    update_workspace_group_in(&base, &id, group_id, name).map_err(|err| {
        LocalWorkspaceError::OperationFailed {
            detail: err.to_string(),
        }
    })
}

#[uniffi::export]
pub fn local_workspace_remove(
    id: String,
    base_dir_override: Option<String>,
) -> Result<bool, LocalWorkspaceError> {
    let base = resolve_base(base_dir_override)?;
    remove_workspace_in(&base, &id).map_err(|err| LocalWorkspaceError::OperationFailed {
        detail: err.to_string(),
    })
}

#[cfg(test)]
mod tests {
    use std::os::unix::fs::symlink;
    use tempfile::tempdir;

    use super::*;

    #[test]
    fn real_path_and_symlink_share_one_workspace_identity_while_siblings_stay_isolated() {
        let tmp = tempdir().unwrap();
        let base = tmp.path().join("spiti-base");
        let dir_a = tmp.path().join("foo");
        let dir_sibling = tmp.path().join("foo-bar");
        let nested = dir_a.join("docs");
        fs::create_dir_all(&nested).unwrap();
        fs::create_dir_all(&dir_sibling).unwrap();

        let alias = tmp.path().join("foo-link");
        symlink(&dir_a, &alias).unwrap();

        let first = register_or_resolve_in(&base, &dir_a).unwrap();
        assert!(first.created);
        assert_eq!(first.record.id.len(), SHORT_ID_LEN);
        assert_eq!(first.relative_path, None);

        // Opening via symlink reuses exact same workspace ID
        let via_link = register_or_resolve_in(&base, &alias).unwrap();
        assert!(!via_link.created);
        assert_eq!(via_link.record.id, first.record.id);
        assert_eq!(via_link.state_dir, first.state_dir);

        // Opening nested subdir reuses enclosing workspace with relative path
        let via_nested = register_or_resolve_in(&base, &nested).unwrap();
        assert!(!via_nested.created);
        assert_eq!(via_nested.record.id, first.record.id);
        assert_eq!(via_nested.relative_path.as_deref(), Some("docs"));

        // Sibling with shared name prefix gets its own distinct workspace ID
        let sibling = register_or_resolve_in(&base, &dir_sibling).unwrap();
        assert!(sibling.created);
        assert_ne!(sibling.record.id, first.record.id);
    }

    #[test]
    fn promotion_and_removal_persist_in_registry() {
        let tmp = tempdir().unwrap();
        let base = tmp.path().join("spiti-base");
        let dir = tmp.path().join("notes");
        fs::create_dir_all(&dir).unwrap();

        let created = register_or_resolve_in(&base, &dir).unwrap();
        let gid = Uuid::new_v4().to_string();
        assert!(
            update_workspace_group_in(
                &base,
                &created.record.id,
                Some(gid.clone()),
                Some("Team Notes".into())
            )
            .unwrap()
        );
        let list = load_registry(&base).unwrap();
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].group_id.as_deref(), Some(gid.as_str()));
        assert_eq!(list[0].name, "Team Notes");

        assert!(remove_workspace_in(&base, &created.record.id).unwrap());
        assert!(load_registry(&base).unwrap().is_empty());
    }
}

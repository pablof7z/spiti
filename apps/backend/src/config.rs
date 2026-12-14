use std::{
    collections::{BTreeMap, BTreeSet},
    env, fs,
    path::{Path, PathBuf},
    time::Duration,
};

use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

const DEFAULT_RECONCILE_INTERVAL_SECS: u64 = 2;

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct DaemonConfig {
    #[serde(default = "default_state_dir_str")]
    pub state_dir: String,
    #[serde(default = "default_socket_path_str")]
    pub socket_path: String,
    #[serde(default = "default_reconcile_interval_secs")]
    pub reconcile_interval_secs: u64,
}

fn default_state_dir_str() -> String {
    "~/spiti".to_owned()
}

fn default_socket_path_str() -> String {
    "~/.spiti/daemon/spiti.sock".to_owned()
}

fn default_reconcile_interval_secs() -> u64 {
    DEFAULT_RECONCILE_INTERVAL_SECS
}

impl Default for DaemonConfig {
    fn default() -> Self {
        Self {
            state_dir: default_state_dir_str(),
            socket_path: default_socket_path_str(),
            reconcile_interval_secs: DEFAULT_RECONCILE_INTERVAL_SECS,
        }
    }
}

#[derive(Clone, Debug)]
pub struct ResolvedConfig {
    pub config_path: PathBuf,
    pub state_dir: PathBuf,
    pub groups_dir: PathBuf,
    pub socket_path: PathBuf,
    pub lock_path: PathBuf,
    pub reconcile_interval: Duration,
}

pub fn home_dir() -> Result<PathBuf> {
    env::var_os("HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .context("HOME environment variable is not set")
}

pub fn expand_tilde(raw: &str) -> Result<PathBuf> {
    if raw == "~" {
        return home_dir();
    }
    if let Some(rest) = raw.strip_prefix("~/") {
        return Ok(home_dir()?.join(rest));
    }
    Ok(PathBuf::from(raw))
}

pub fn default_config_path() -> Result<PathBuf> {
    if let Some(override_path) = env::var_os("SPITI_DAEMON_CONFIG").filter(|v| !v.is_empty()) {
        return expand_tilde(&override_path.to_string_lossy());
    }
    Ok(home_dir()?.join(".spiti/daemon/config.json"))
}

impl ResolvedConfig {
    pub fn load(
        config_override: Option<&Path>,
        state_dir_override: Option<&Path>,
        socket_override: Option<&Path>,
    ) -> Result<Self> {
        let config_path_opt: Option<PathBuf> = match config_override {
            Some(p) => Some(expand_tilde(&p.to_string_lossy())?),
            None => default_config_path().ok(),
        };
        let raw_cfg: DaemonConfig = match &config_path_opt {
            Some(p) if p.exists() => {
                let text = fs::read_to_string(p)
                    .with_context(|| format!("read daemon config {}", p.display()))?;
                serde_json::from_str(&text)
                    .with_context(|| format!("parse daemon config {}", p.display()))?
            }
            _ => DaemonConfig::default(),
        };
        let config_path =
            config_path_opt.unwrap_or_else(|| PathBuf::from(".spiti/daemon/config.json"));

        let state_dir = if let Some(p) = state_dir_override {
            expand_tilde(&p.to_string_lossy())?
        } else if let Some(env_dir) = env::var_os("SPITI_STATE_DIR").filter(|v| !v.is_empty()) {
            expand_tilde(&env_dir.to_string_lossy())?
        } else {
            expand_tilde(&raw_cfg.state_dir)?
        };

        let socket_path = if let Some(p) = socket_override {
            expand_tilde(&p.to_string_lossy())?
        } else if let Some(env_sock) = env::var_os("SPITI_PEER_SOCKET").filter(|v| !v.is_empty()) {
            expand_tilde(&env_sock.to_string_lossy())?
        } else {
            expand_tilde(&raw_cfg.socket_path)?
        };

        let lock_path = state_dir.join("daemon.lock");

        let secs = raw_cfg.reconcile_interval_secs.max(1);
        let groups_dir = state_dir.join("groups");
        Ok(Self {
            config_path,
            state_dir,
            groups_dir,
            socket_path,
            lock_path,
            reconcile_interval: Duration::from_secs(secs),
        })
    }
}

/// Converts a group name into a lowercased ASCII slug suitable for symlink names.
pub fn slugify_group_name(name: &str) -> String {
    let mut out = String::new();
    let mut prev_dash = false;
    for ch in name.chars() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch.to_ascii_lowercase());
            prev_dash = false;
        } else if !out.is_empty() && !prev_dash {
            out.push('-');
            prev_dash = true;
        }
    }
    while out.ends_with('-') {
        out.pop();
    }
    out
}

/// Computes deterministic slug -> group_id symlink mappings.
/// Groups are ordered by UUID so slug collisions never swap across restarts.
pub fn compute_group_slugs(groups: &[(Uuid, Option<String>)]) -> BTreeMap<Uuid, Option<String>> {
    let mut sorted: Vec<(Uuid, Option<String>)> = groups.to_vec();
    sorted.sort_by_key(|(id, _)| *id);

    let canonical_ids: BTreeSet<String> = sorted.iter().map(|(id, _)| id.to_string()).collect();
    let mut claimed: BTreeSet<String> = BTreeSet::new();
    let mut result = BTreeMap::new();

    for (id, name) in sorted {
        let base = name.as_deref().map(slugify_group_name).unwrap_or_default();
        if base.is_empty() || canonical_ids.contains(&base) {
            result.insert(id, None);
            continue;
        }
        let candidate = if !claimed.contains(&base) {
            base
        } else {
            let short = &id.to_string()[..8];
            format!("{base}-{short}")
        };
        claimed.insert(candidate.clone());
        result.insert(id, Some(candidate));
    }
    result
}

/// Reconciles relative symlinks `<groups_dir>/<slug> -> <group-id>` without
/// touching real directories or clobbering unrelated files.
#[cfg(unix)]
pub fn sync_group_symlinks(
    groups_dir: &Path,
    groups: &[(Uuid, Option<String>)],
) -> Result<BTreeMap<Uuid, Option<String>>> {
    fs::create_dir_all(groups_dir)
        .with_context(|| format!("create groups dir {}", groups_dir.display()))?;
    let slugs = compute_group_slugs(groups);
    let desired: BTreeMap<String, String> = slugs
        .iter()
        .filter_map(|(id, slug)| slug.as_ref().map(|s| (s.clone(), id.to_string())))
        .collect();

    // Remove stale symlinks that point to a UUID target and are no longer desired.
    for entry in fs::read_dir(groups_dir)? {
        let entry = entry?;
        let meta = fs::symlink_metadata(entry.path())?;
        if !meta.file_type().is_symlink() {
            continue;
        }
        let Ok(target) = fs::read_link(entry.path()) else {
            continue;
        };
        let target_str = target.to_string_lossy();
        if Uuid::parse_str(&target_str).is_err() {
            continue;
        }
        let name = entry.file_name().to_string_lossy().into_owned();
        if desired.get(&name).map(String::as_str) != Some(target_str.as_ref()) {
            let _ = fs::remove_file(entry.path());
        }
    }

    // Create or update desired relative symlinks atomically via temp symlink + rename.
    for (slug, target) in &desired {
        let link_path = groups_dir.join(slug);
        if let Ok(meta) = fs::symlink_metadata(&link_path) {
            if meta.file_type().is_symlink() {
                if fs::read_link(&link_path).ok().as_deref() == Some(Path::new(target)) {
                    continue;
                }
            } else {
                // Never overwrite a real directory or file.
                continue;
            }
        }
        ensure!(
            !slug.contains('/') && slug != "." && slug != "..",
            "invalid group slug {slug}"
        );
        let tmp_link = groups_dir.join(format!(".slug-{}-{}.tmp", std::process::id(), slug));
        let _ = fs::remove_file(&tmp_link);
        std::os::unix::fs::symlink(target, &tmp_link)
            .with_context(|| format!("create temp symlink {} -> {}", tmp_link.display(), target))?;
        fs::rename(&tmp_link, &link_path).with_context(|| {
            let _ = fs::remove_file(&tmp_link);
            format!("install symlink {} -> {}", link_path.display(), target)
        })?;
    }

    Ok(slugs)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn slugify_lowercases_and_collapses_punctuation() {
        assert_eq!(slugify_group_name("Household"), "household");
        assert_eq!(
            slugify_group_name("Questions Together"),
            "questions-together"
        );
        assert_eq!(slugify_group_name("  Home / Cabin!  "), "home-cabin");
        assert_eq!(slugify_group_name("!!!"), "");
    }

    #[test]
    fn symlinks_handle_collisions_renames_and_empty_names() -> Result<()> {
        let dir = tempdir()?;
        let id_a = Uuid::parse_str("00000000-0000-0000-0000-000000000001")?;
        let id_b = Uuid::parse_str("00000000-0000-0000-0000-000000000002")?;
        let id_c = Uuid::parse_str("00000000-0000-0000-0000-000000000003")?;
        fs::create_dir_all(dir.path().join(id_a.to_string()))?;
        fs::create_dir_all(dir.path().join(id_b.to_string()))?;
        fs::create_dir_all(dir.path().join(id_c.to_string()))?;

        let slugs = sync_group_symlinks(
            dir.path(),
            &[
                (id_b, Some("Home!".into())),
                (id_a, Some("Home".into())),
                (id_c, Some("???".into())),
            ],
        )?;
        assert_eq!(slugs[&id_a].as_deref(), Some("home"));
        assert_eq!(slugs[&id_b].as_deref(), Some("home-00000000"));
        assert_eq!(slugs[&id_c], None);
        assert_eq!(
            fs::read_link(dir.path().join("home"))?,
            Path::new(&id_a.to_string())
        );
        assert_eq!(
            fs::read_link(dir.path().join("home-00000000"))?,
            Path::new(&id_b.to_string())
        );

        // Rename id_a -> "Family": old "home" updates to id_b, "family" points to id_a.
        sync_group_symlinks(
            dir.path(),
            &[(id_a, Some("Family".into())), (id_b, Some("Home!".into()))],
        )?;
        assert_eq!(
            fs::read_link(dir.path().join("family"))?,
            Path::new(&id_a.to_string())
        );
        assert_eq!(
            fs::read_link(dir.path().join("home"))?,
            Path::new(&id_b.to_string())
        );
        assert!(!dir.path().join("home-00000000").exists());
        Ok(())
    }
}

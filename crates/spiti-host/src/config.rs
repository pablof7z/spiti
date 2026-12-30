use std::{
    collections::{BTreeMap, BTreeSet},
    env, fs,
    path::{Path, PathBuf},
    time::Duration,
};

use anyhow::{Context, Result, ensure};
use notes_peer::workspace_path::AttachmentKind;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

const DEFAULT_RECONCILE_INTERVAL_SECS: u64 = 2;
const DEFAULT_HOOK_DEBOUNCE_SECS: u64 = 180;
const DEFAULT_HOOK_TIMEOUT_SECS: u64 = 30;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Deserialize, Serialize)]
pub enum HookEvent {
    /// Triggered when a new note is created
    #[serde(rename = "note.created")]
    NoteCreated,
    /// Triggered when a note's content or frontmatter changes
    #[serde(rename = "note.updated")]
    NoteUpdated,
    /// Triggered when a note is explicitly saved
    #[serde(rename = "note.saved")]
    NoteSaved,
    /// Triggered when a note is deleted
    #[serde(rename = "note.deleted")]
    NoteDeleted,
}

impl HookEvent {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::NoteCreated => "note.created",
            Self::NoteUpdated => "note.updated",
            Self::NoteSaved => "note.saved",
            Self::NoteDeleted => "note.deleted",
        }
    }

    pub fn parse(raw: &str) -> Result<Self> {
        match raw.trim() {
            "note.created" => Ok(Self::NoteCreated),
            "note.updated" => Ok(Self::NoteUpdated),
            "note.saved" => Ok(Self::NoteSaved),
            "note.deleted" => Ok(Self::NoteDeleted),
            other => anyhow::bail!(
                "unknown hook event '{other}' (expected note.created, note.updated, note.saved, or note.deleted)"
            ),
        }
    }
}

/// Event context field that a hook may opt into attaching to an app command invocation.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum HookContextField {
    Path,
    Event,
    Group,
    Author,
    Frontmatter,
    Diff,
    Body,
}

/// Command-palette / unified command registry execution target (`HookAction::AppCommand`).
///
/// Handles both headless compiled plugin commands (`plugin.<plugin_id>.<action_id>`)
/// and Mac UI palette commands (dispatched in-process via `MacUiCommandBridge`).
#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
pub struct HookAppCommand {
    pub command_id: String,
    #[serde(default)]
    pub arguments: BTreeMap<String, String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub context: Vec<HookContextField>,
    #[serde(default)]
    pub activate: bool,
}

/// Known optional/mutually-exclusive JSON keys owned by `HookConfig`.
/// Used by `hook_store::merge_hook_json_preserving_unknown` so cleared fields and
/// switched action variants (`command` <-> `app_command`) never leave stale keys on disk.
pub const HOOK_MUTABLE_JSON_KEYS: &[&str] = &[
    "group",
    "paths",
    "attachment_kinds",
    "frontmatter",
    "where",
    "view_path",
    "view_as",
    "time_zone",
    "as_member",
    "include_body",
    "include_diff",
    "command",
    "app_command",
    "plugin_action",
];

/// Execution target for a configured hook: either a shell-free executable + args
/// (`"command": [...]`) or a unified command-registry action (`"app_command": { ... }`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum HookAction {
    Command(Vec<String>),
    AppCommand(HookAppCommand),
}

impl Serialize for HookAction {
    fn serialize<S>(&self, serializer: S) -> std::result::Result<S::Ok, S::Error>
    where
        S: serde::Serializer,
    {
        use serde::ser::SerializeMap;
        let mut map = serializer.serialize_map(Some(1))?;
        match self {
            HookAction::Command(cmd) => map.serialize_entry("command", cmd)?,
            HookAction::AppCommand(action) => map.serialize_entry("app_command", action)?,
        }
        map.end()
    }
}

impl<'de> Deserialize<'de> for HookAction {
    fn deserialize<D>(deserializer: D) -> std::result::Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        #[derive(Deserialize)]
        struct RawHookAction {
            #[serde(default)]
            command: Option<Vec<String>>,
            #[serde(default)]
            app_command: Option<HookAppCommand>,
        }
        let raw = RawHookAction::deserialize(deserializer)?;
        match (raw.command, raw.app_command) {
            (Some(cmd), None) => Ok(HookAction::Command(cmd)),
            (None, Some(action)) => Ok(HookAction::AppCommand(action)),
            (Some(_), Some(_)) => Err(serde::de::Error::custom(
                "hook cannot specify both `command` and `app_command`",
            )),
            (None, None) => Err(serde::de::Error::custom(
                "hook must specify either `command` or `app_command`",
            )),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
pub struct HookConfig {
    pub id: String,
    #[serde(default = "default_true")]
    pub enabled: bool,
    #[serde(default)]
    pub group: Option<String>,
    #[serde(default = "default_hook_events")]
    pub events: Vec<HookEvent>,
    #[serde(default)]
    pub paths: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub attachment_kinds: Vec<AttachmentKind>,
    #[serde(default)]
    pub frontmatter: BTreeMap<String, String>,
    #[serde(rename = "where", default)]
    pub where_clause: Option<serde_json::Value>,
    #[serde(default)]
    pub view_as: Option<String>,
    #[serde(default)]
    pub view_path: Option<String>,
    #[serde(default)]
    pub time_zone: Option<String>,
    #[serde(default)]
    pub as_member: Option<String>,
    #[serde(default = "default_true")]
    pub ignore_local: bool,
    #[serde(default = "default_true")]
    pub ignore_agent_edits: bool,
    #[serde(default = "default_hook_debounce_secs")]
    pub debounce_secs: u64,
    #[serde(default = "default_hook_timeout_secs")]
    pub timeout_secs: u64,
    #[serde(flatten)]
    pub action: HookAction,
    #[serde(default)]
    pub include_body: bool,
    #[serde(default)]
    pub include_diff: bool,
}

impl HookConfig {
    pub fn has_search_query(&self) -> bool {
        self.where_clause.is_some() || self.view_path.is_some() || !self.frontmatter.is_empty()
    }

    pub fn needs_body(&self) -> bool {
        if self.include_body {
            return true;
        }
        match &self.action {
            HookAction::AppCommand(cmd) => {
                cmd.context.contains(&HookContextField::Body)
                    || cmd.arguments.values().any(|v| v.contains("{event.body}"))
            }
            HookAction::Command(_) => false,
        }
    }

    pub fn needs_diff(&self) -> bool {
        if self.include_diff {
            return true;
        }
        match &self.action {
            HookAction::AppCommand(cmd) => {
                cmd.context.contains(&HookContextField::Diff)
                    || cmd.arguments.values().any(|v| v.contains("{event.diff}"))
            }
            HookAction::Command(_) => false,
        }
    }
}

fn default_true() -> bool {
    true
}

fn default_hook_events() -> Vec<HookEvent> {
    vec![HookEvent::NoteUpdated]
}

fn default_hook_debounce_secs() -> u64 {
    DEFAULT_HOOK_DEBOUNCE_SECS
}

fn default_hook_timeout_secs() -> u64 {
    DEFAULT_HOOK_TIMEOUT_SECS
}

pub fn validate_hooks(hooks: &[HookConfig]) -> Result<()> {
    let mut seen_ids = BTreeSet::new();
    for hook in hooks {
        let id = hook.id.trim();
        ensure!(!id.is_empty(), "hook config has an empty id");
        ensure!(
            seen_ids.insert(id.to_owned()),
            "duplicate hook id '{id}' in daemon hook configuration"
        );
        match &hook.action {
            HookAction::Command(command) => {
                ensure!(
                    !command.is_empty() && !command[0].trim().is_empty(),
                    "hook '{id}' must specify a non-empty command array"
                );
            }
            HookAction::AppCommand(app_command) => {
                ensure!(
                    !app_command.command_id.trim().is_empty(),
                    "hook '{id}' app_command must specify a non-empty command_id"
                );
            }
        }
        ensure!(
            hook.timeout_secs > 0,
            "hook '{id}' timeout_secs must be at least 1"
        );
        ensure!(
            !(hook.where_clause.is_some() && hook.view_path.is_some()),
            "hook '{id}' cannot set both 'where' and 'view_path'"
        );
        ensure!(
            !(hook.view_as.is_some() && hook.view_path.is_some()),
            "hook '{id}' cannot set both 'view_as' and 'view_path'"
        );
        if let Some(where_clause) = &hook.where_clause {
            ensure!(
                where_clause.is_object() || where_clause.is_array(),
                "hook '{id}' 'where' must be a JSON object or array"
            );
        }
        if let Some(view_path) = &hook.view_path {
            ensure!(
                !view_path.trim().is_empty(),
                "hook '{id}' 'view_path' must not be empty"
            );
        }
        if let Some(view_as) = &hook.view_as {
            ensure!(
                matches!(
                    view_as.as_str(),
                    "notes" | "todos" | "calendar" | "contacts" | "kanban"
                ),
                "hook '{id}' view_as '{view_as}' must be one of notes, todos, calendar, contacts, or kanban"
            );
        }
        if let Some(as_member) = &hook.as_member {
            let trimmed = as_member.trim();
            let valid = notes_peer::nostr_identity::is_valid_npub(trimmed)
                || Uuid::parse_str(trimmed).is_ok();
            ensure!(
                valid,
                "hook '{id}' as_member '{as_member}' must be a valid npub or UUID"
            );
        }
    }
    Ok(())
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct DaemonConfig {
    #[serde(default = "default_state_dir_str")]
    pub state_dir: String,
    #[serde(default = "default_socket_path_str")]
    pub socket_path: String,
    #[serde(default = "default_reconcile_interval_secs")]
    pub reconcile_interval_secs: u64,
    #[serde(default = "default_true")]
    pub hooks_enabled: bool,
    #[serde(default)]
    pub hooks: Vec<HookConfig>,
}

fn is_dev_isolation() -> bool {
    env::var("SPITI_DEV_ISOLATION").is_ok_and(|v| v == "1")
}

fn default_state_dir_str() -> String {
    "~/spiti".to_owned()
}

fn default_socket_path_str() -> String {
    if is_dev_isolation() {
        "~/.spiti/dev/spiti.sock".to_owned()
    } else {
        "~/.spiti/daemon/spiti.sock".to_owned()
    }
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
            hooks_enabled: true,
            hooks: Vec::new(),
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
    pub hooks_enabled: bool,
    pub hooks: Vec<HookConfig>,
    pub hooks_log_path: PathBuf,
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
    if is_dev_isolation() {
        return Ok(home_dir()?.join(".spiti/dev/config.json"));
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
        let config_path = config_path_opt.unwrap_or_else(|| {
            if is_dev_isolation() {
                PathBuf::from(".spiti/dev/config.json")
            } else {
                PathBuf::from(".spiti/daemon/config.json")
            }
        });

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

        let config_dir = config_path
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new("."));
        let hooks_log_path = config_dir.join("hooks.log.jsonl");
        let mut hooks = raw_cfg.hooks;
        let companion_hooks_path = config_dir.join("hooks.json");
        if companion_hooks_path.exists() {
            let text = fs::read_to_string(&companion_hooks_path)
                .with_context(|| format!("read hooks config {}", companion_hooks_path.display()))?;
            let extra: Vec<HookConfig> = serde_json::from_str(&text).with_context(|| {
                format!("parse hooks config {}", companion_hooks_path.display())
            })?;
            hooks.extend(extra);
        }
        validate_hooks(&hooks)?;

        let secs = raw_cfg.reconcile_interval_secs.max(1);
        let groups_dir = state_dir.join("groups");
        Ok(Self {
            config_path,
            state_dir,
            groups_dir,
            socket_path,
            lock_path,
            reconcile_interval: Duration::from_secs(secs),
            hooks_enabled: raw_cfg.hooks_enabled,
            hooks,
            hooks_log_path,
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

    #[test]
    fn loads_and_merges_companion_hooks_json_and_validates() -> Result<()> {
        let dir = tempdir()?;
        let cfg_path = dir.path().join("config.json");
        let hooks_path = dir.path().join("hooks.json");
        fs::write(
            &cfg_path,
            serde_json::to_string_pretty(&serde_json::json!({
                "state_dir": dir.path().join("state").to_string_lossy(),
                "socket_path": dir.path().join("spiti.sock").to_string_lossy(),
                "hooks_enabled": true,
                "hooks": [
                    {
                        "id": "inline-hook",
                        "command": ["/usr/bin/true"]
                    }
                ]
            }))?,
        )?;
        fs::write(
            &hooks_path,
            serde_json::to_string_pretty(&serde_json::json!([
                {
                    "id": "companion-hook",
                    "group": "personal",
                    "events": ["note.updated", "note.created"],
                    "paths": ["projects/**/*.md"],
                    "frontmatter": { "mosaico": "*" },
                    "command": ["/bin/echo", "hi"]
                }
            ]))?,
        )?;

        let resolved = ResolvedConfig::load(Some(&cfg_path), None, None)?;
        assert!(resolved.hooks_enabled);
        assert_eq!(resolved.hooks.len(), 2);
        assert_eq!(resolved.hooks[0].id, "inline-hook");
        assert!(resolved.hooks[0].enabled);
        assert!(resolved.hooks[0].ignore_local);
        assert!(resolved.hooks[0].ignore_agent_edits);
        assert!(!resolved.hooks[0].include_body);
        assert!(!resolved.hooks[0].include_diff);
        assert_eq!(resolved.hooks[0].debounce_secs, 180);
        assert_eq!(resolved.hooks[0].timeout_secs, 30);
        assert_eq!(resolved.hooks[0].events, vec![HookEvent::NoteUpdated]);
        assert_eq!(HookEvent::parse("note.saved")?, HookEvent::NoteSaved);
        assert_eq!(HookEvent::NoteSaved.as_str(), "note.saved");
        assert_eq!(resolved.hooks[1].id, "companion-hook");
        assert_eq!(resolved.hooks_log_path, dir.path().join("hooks.log.jsonl"));

        // Duplicate ID fails validation.
        fs::write(
            &hooks_path,
            serde_json::to_string_pretty(&serde_json::json!([
                { "id": "inline-hook", "command": ["/usr/bin/true"] }
            ]))?,
        )?;
        assert!(ResolvedConfig::load(Some(&cfg_path), None, None).is_err());

        // Empty command fails validation.
        fs::write(
            &hooks_path,
            serde_json::to_string_pretty(&serde_json::json!([
                { "id": "bad-cmd", "command": [] }
            ]))?,
        )?;
        assert!(ResolvedConfig::load(Some(&cfg_path), None, None).is_err());

        // Empty ID fails validation.
        fs::write(
            &hooks_path,
            serde_json::to_string_pretty(&serde_json::json!([
                { "id": "  ", "command": ["/usr/bin/true"] }
            ]))?,
        )?;
        assert!(ResolvedConfig::load(Some(&cfg_path), None, None).is_err());

        Ok(())
    }

    #[test]
    fn validates_where_view_path_view_as_and_as_member() -> Result<()> {
        let member_uuid = "11111111-2222-3333-4444-555555555555";
        let valid_where: HookConfig = serde_json::from_value(serde_json::json!({
            "id": "with-where",
            "where": {
                "all": [
                    ["path", "under", "projects"],
                    ["property:mosaico", "exists"]
                ]
            },
            "view_as": "todos",
            "time_zone": "Europe/Athens",
            "as_member": member_uuid,
            "command": ["/usr/bin/true"]
        }))?;
        assert!(valid_where.has_search_query());
        assert_eq!(valid_where.view_as.as_deref(), Some("todos"));
        assert_eq!(valid_where.time_zone.as_deref(), Some("Europe/Athens"));
        assert_eq!(valid_where.as_member.as_deref(), Some(member_uuid));
        validate_hooks(&[valid_where])?;

        // Single-rule array `where` is also valid.
        let array_where: HookConfig = serde_json::from_value(serde_json::json!({
            "id": "array-where",
            "where": ["tags", "in", ["#urgent"]],
            "command": ["/usr/bin/true"]
        }))?;
        validate_hooks(&[array_where])?;

        // `view_path` without `where` or `view_as` is valid.
        let valid_view_path: HookConfig = serde_json::from_value(serde_json::json!({
            "id": "with-view-path",
            "view_path": "views/work-board.md",
            "command": ["/usr/bin/true"]
        }))?;
        assert!(valid_view_path.has_search_query());
        validate_hooks(&[valid_view_path])?;

        // `view_as` alongside `view_path` rejected.
        let view_as_and_path: HookConfig = serde_json::from_value(serde_json::json!({
            "id": "view-as-and-path-invalid",
            "view_path": "views/work-board.md",
            "view_as": "kanban",
            "command": ["/usr/bin/true"]
        }))?;
        assert!(validate_hooks(&[view_as_and_path]).is_err());

        // Both `where` and `view_path` rejected.
        let both: HookConfig = serde_json::from_value(serde_json::json!({
            "id": "both-invalid",
            "where": ["tags", "in", ["#a"]],
            "view_path": "views/work-board.md",
            "command": ["/usr/bin/true"]
        }))?;
        assert!(validate_hooks(&[both]).is_err());

        // Non-object/non-array `where` rejected.
        let scalar_where: HookConfig = serde_json::from_value(serde_json::json!({
            "id": "scalar-where",
            "where": "not-an-expr",
            "command": ["/usr/bin/true"]
        }))?;
        assert!(validate_hooks(&[scalar_where]).is_err());

        // Invalid `view_as` rejected.
        let bad_view_as: HookConfig = serde_json::from_value(serde_json::json!({
            "id": "bad-view-as",
            "view_as": "timeline",
            "command": ["/usr/bin/true"]
        }))?;
        assert!(validate_hooks(&[bad_view_as]).is_err());

        // Invalid `as_member` rejected.
        let bad_member: HookConfig = serde_json::from_value(serde_json::json!({
            "id": "bad-member",
            "as_member": "not-a-uuid",
            "command": ["/usr/bin/true"]
        }))?;
        assert!(validate_hooks(&[bad_member]).is_err());

        // Empty `view_path` rejected.
        let empty_view_path: HookConfig = serde_json::from_value(serde_json::json!({
            "id": "empty-view-path",
            "view_path": "   ",
            "command": ["/usr/bin/true"]
        }))?;
        assert!(validate_hooks(&[empty_view_path]).is_err());

        Ok(())
    }

    #[test]
    fn hook_action_sum_type_enforces_exact_boundary() -> Result<()> {
        // Command variant round-trips cleanly.
        let cmd_hook: HookConfig = serde_json::from_value(serde_json::json!({
            "id": "shell-cmd",
            "command": ["/usr/bin/true"]
        }))?;
        assert!(matches!(cmd_hook.action, HookAction::Command(_)));
        validate_hooks(&[cmd_hook.clone()])?;
        let cmd_json = serde_json::to_value(&cmd_hook)?;
        assert!(cmd_json.get("command").is_some());
        assert!(cmd_json.get("app_command").is_none());

        // AppCommand variant round-trips cleanly.
        let app_hook: HookConfig = serde_json::from_value(serde_json::json!({
            "id": "mosaico-expand",
            "app_command": {
                "command_id": "plugin.mosaico.send-action",
                "arguments": {
                    "action": "expand",
                    "agent": "{event.frontmatter.mosaico-agent}"
                },
                "context": ["path", "event", "diff"],
                "activate": false
            }
        }))?;
        assert!(matches!(app_hook.action, HookAction::AppCommand(_)));
        assert!(app_hook.needs_diff());
        assert!(!app_hook.needs_body());
        validate_hooks(&[app_hook.clone()])?;
        let app_json = serde_json::to_value(&app_hook)?;
        assert!(app_json.get("app_command").is_some());
        assert!(app_json.get("command").is_none());

        // Both `command` and `app_command` rejected at deserialization boundary.
        let both = serde_json::from_value::<HookConfig>(serde_json::json!({
            "id": "both-invalid",
            "command": ["/usr/bin/true"],
            "app_command": {
                "command_id": "plugin.mosaico.send-action"
            }
        }));
        assert!(both.is_err());

        // Neither `command` nor `app_command` rejected at deserialization boundary.
        let neither = serde_json::from_value::<HookConfig>(serde_json::json!({
            "id": "neither-invalid"
        }));
        assert!(neither.is_err());

        Ok(())
    }

    #[test]
    fn dev_isolation_selects_dev_config_and_socket_defaults() -> Result<()> {
        let prev_dev = env::var_os("SPITI_DEV_ISOLATION");
        let prev_cfg = env::var_os("SPITI_DAEMON_CONFIG");
        let prev_sock = env::var_os("SPITI_PEER_SOCKET");

        // SAFETY: Scoped test restoration of process env vars.
        unsafe {
            env::set_var("SPITI_DEV_ISOLATION", "1");
            env::remove_var("SPITI_DAEMON_CONFIG");
            env::remove_var("SPITI_PEER_SOCKET");
        }

        let missing_dir = tempdir()?;
        let missing_cfg = missing_dir.path().join("nonexistent-config.json");
        let dev_cfg_path = default_config_path()?;
        let dev_default_cfg = DaemonConfig::default();
        let dev_resolved = ResolvedConfig::load(Some(&missing_cfg), None, None)?;

        // SAFETY: Restore prior env vars before assertions so panics never leak state.
        unsafe {
            match prev_dev {
                Some(v) => env::set_var("SPITI_DEV_ISOLATION", v),
                None => env::remove_var("SPITI_DEV_ISOLATION"),
            }
            match prev_cfg {
                Some(v) => env::set_var("SPITI_DAEMON_CONFIG", v),
                None => env::remove_var("SPITI_DAEMON_CONFIG"),
            }
            match prev_sock {
                Some(v) => env::set_var("SPITI_PEER_SOCKET", v),
                None => env::remove_var("SPITI_PEER_SOCKET"),
            }
        }

        let home = home_dir()?;
        assert_eq!(dev_cfg_path, home.join(".spiti/dev/config.json"));
        assert_eq!(dev_default_cfg.socket_path, "~/.spiti/dev/spiti.sock");
        assert_eq!(dev_resolved.config_path, missing_cfg);
        assert_eq!(dev_resolved.socket_path, home.join(".spiti/dev/spiti.sock"));
        Ok(())
    }
}

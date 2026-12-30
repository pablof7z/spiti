use std::{
    collections::BTreeMap,
    fs::{self, File, OpenOptions},
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use notes_peer::LocalNotes;
use serde::Serialize;
use tokio::{
    sync::{RwLock, Semaphore, watch},
    task::JoinHandle,
    time::interval,
};
use uuid::Uuid;

use crate::{
    config::{HookConfig, compute_group_slugs, slugify_group_name, sync_group_symlinks},
    hook_store::HookConfigStore,
    hooks::{
        HookErrorStore, MAX_CONCURRENT_HOOKS, hook_errors_path_for_log,
        spawn_group_hook_watcher_live, spawn_group_hook_watcher_with_error_store,
    },
    workspace_peer::FolderWorkspace,
};

/// Returns the macOS QoS class of the calling thread (`QOS_CLASS_BACKGROUND = 0x09`,
/// `QOS_CLASS_UTILITY = 0x11`, `QOS_CLASS_DEFAULT = 0x15`, `QOS_CLASS_USER_INITIATED = 0x19`).
#[cfg(any(target_os = "macos", target_abi = "macabi"))]
pub fn macos_thread_qos_class() -> Option<u32> {
    unsafe extern "C" {
        fn pthread_self() -> *mut std::ffi::c_void;
        fn pthread_get_qos_class_np(
            pthread: *mut std::ffi::c_void,
            qos_class: *mut u32,
            relative_priority: *mut i32,
        ) -> i32;
    }
    let mut qos: u32 = 0;
    let mut rel: i32 = 0;
    let rc = unsafe { pthread_get_qos_class_np(pthread_self(), &mut qos, &mut rel) };
    (rc == 0).then_some(qos)
}

#[cfg(not(any(target_os = "macos", target_abi = "macabi")))]
pub fn macos_thread_qos_class() -> Option<u32> {
    None
}

/// Returns `true` when the macOS QoS class is below `QOS_CLASS_DEFAULT` (`0x15`),
/// which indicates `launchd` `ProcessType = Background` or `Standard` throttling.
pub fn is_throttled_macos_qos(qos: u32) -> bool {
    qos < 0x15
}

/// Exclusive singleton lock held by `spiti daemon` so two daemons never steal
/// the same socket or compete on SQLite / Iroh keys.
pub struct DaemonLock {
    _file: File,
}

impl DaemonLock {
    pub fn acquire(path: &Path) -> Result<Self> {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)
                .with_context(|| format!("create daemon lock directory {}", parent.display()))?;
        }
        let file = OpenOptions::new()
            .create(true)
            .read(true)
            .write(true)
            .truncate(false)
            .open(path)
            .with_context(|| format!("open daemon lock {}", path.display()))?;
        file.try_lock().with_context(|| {
            format!(
                "another spiti daemon is already running (lock held at {})",
                path.display()
            )
        })?;
        Ok(Self { _file: file })
    }
}

#[derive(Clone, Debug, Serialize)]
pub struct GroupSummary {
    pub id: String,
    pub name: Option<String>,
    pub slug: Option<String>,
    pub markdown_dir: String,
    pub endpoint_id: String,
}

pub struct RunningGroup {
    pub group_id: Uuid,
    pub markdown_dir: PathBuf,
    pub workspace: Arc<FolderWorkspace>,
    pub peer: Arc<LocalNotes>,
    pub edit_lock: Arc<tokio::sync::Mutex<()>>,
    pub name: Arc<RwLock<Option<String>>>,
    externally_owned: bool,
    stop_tx: watch::Sender<bool>,
    task: tokio::sync::Mutex<Option<JoinHandle<()>>>,
    hook_task: tokio::sync::Mutex<Option<JoinHandle<()>>>,
}

impl RunningGroup {
    pub fn subscribe_stop(&self) -> watch::Receiver<bool> {
        self.stop_tx.subscribe()
    }

    async fn stop(&self) {
        let _ = self.stop_tx.send(true);
        if let Some(handle) = self.task.lock().await.take() {
            let _ = handle.await;
        }
        if let Some(handle) = self.hook_task.lock().await.take() {
            let _ = handle.await;
        }
        if !self.externally_owned {
            self.peer.pause().await;
        }
    }
}

struct GroupDirectoryEntry {
    entry: Arc<RunningGroup>,
    name: Option<String>,
    slug: Option<String>,
}

impl GroupDirectoryEntry {
    fn label(self) -> String {
        self.slug.unwrap_or_else(|| self.entry.group_id.to_string())
    }
}

struct GroupNamesSnapshot {
    entries: Vec<Arc<RunningGroup>>,
    names: Vec<(Uuid, Option<String>)>,
}

impl GroupNamesSnapshot {
    fn with_slugs(self, mut slugs: BTreeMap<Uuid, Option<String>>) -> Vec<GroupDirectoryEntry> {
        self.entries
            .into_iter()
            .zip(self.names)
            .map(|(entry, (id, name))| GroupDirectoryEntry {
                entry,
                name,
                slug: slugs.remove(&id).flatten(),
            })
            .collect()
    }

    fn resolve(self) -> Vec<GroupDirectoryEntry> {
        let slugs = compute_group_slugs(&self.names);
        self.with_slugs(slugs)
    }
}

pub struct GroupManager {
    groups_dir: Option<PathBuf>,
    reconcile_interval: Duration,
    hooks_enabled: bool,
    hooks: Vec<HookConfig>,
    hooks_log_path: Option<PathBuf>,
    hook_error_store: Option<Arc<HookErrorStore>>,
    hook_store: Option<Arc<HookConfigStore>>,
    hook_semaphore: Arc<Semaphore>,
    ui_command_bridge: crate::mac_ipc::UiCommandBridgeSlot,
    groups: RwLock<BTreeMap<Uuid, Arc<RunningGroup>>>,
    lifecycle_lock: tokio::sync::Mutex<()>,
}

impl GroupManager {
    pub fn new(groups_dir: PathBuf, reconcile_interval: Duration) -> Self {
        Self {
            groups_dir: Some(groups_dir),
            reconcile_interval,
            hooks_enabled: true,
            hooks: Vec::new(),
            hooks_log_path: None,
            hook_error_store: None,
            hook_store: None,
            hook_semaphore: Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
            ui_command_bridge: crate::mac_ipc::new_ui_command_bridge_slot(),
            groups: RwLock::new(BTreeMap::new()),
            lifecycle_lock: tokio::sync::Mutex::new(()),
        }
    }

    /// Creates a `GroupManager` for an embedded host (such as `Spiti+.app` on Mac Catalyst)
    /// where the host UI owns group sessions and registers live `LocalNotes` peers dynamically.
    pub fn new_embedded() -> Self {
        Self {
            groups_dir: None,
            reconcile_interval: Duration::from_secs(2),
            hooks_enabled: true,
            hooks: Vec::new(),
            hooks_log_path: None,
            hook_error_store: None,
            hook_store: None,
            hook_semaphore: Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
            ui_command_bridge: crate::mac_ipc::new_ui_command_bridge_slot(),
            groups: RwLock::new(BTreeMap::new()),
            lifecycle_lock: tokio::sync::Mutex::new(()),
        }
    }

    pub fn with_ui_command_bridge_slot(
        mut self,
        slot: crate::mac_ipc::UiCommandBridgeSlot,
    ) -> Self {
        self.ui_command_bridge = slot;
        self
    }

    pub fn ui_command_bridge(&self) -> Option<Arc<dyn crate::mac_ipc::MacUiCommandBridge>> {
        self.ui_command_bridge
            .read()
            .ok()
            .and_then(|slot| slot.clone())
    }

    pub fn is_embedded(&self) -> bool {
        self.groups_dir.is_none()
    }

    /// Registers an already-open in-process group session (sharing its live `CheckpointStore`,
    /// `SyncHub`, `Presence`, and `LocalBlobStore`) with this embedded `GroupManager`.
    pub async fn register_live_group(
        self: &Arc<Self>,
        group_id: Uuid,
        state_path: PathBuf,
        markdown_dir: PathBuf,
    ) -> Result<()> {
        let _guard = self.lifecycle_lock.lock().await;
        if let Some(previous) = self.groups.write().await.remove(&group_id) {
            previous.stop().await;
        }
        fs::create_dir_all(&markdown_dir)
            .with_context(|| format!("create markdown dir {}", markdown_dir.display()))?;

        let (shared_store, live_peer) = LocalNotes::attach_live_peer(&state_path, None)
            .with_context(|| {
                format!("no live LocalNotes peer found for {}", state_path.display())
            })?;
        let workspace = Arc::new(FolderWorkspace::from_shared_store(
            shared_store,
            &state_path,
            &markdown_dir,
        )?);
        let peer = Arc::new(live_peer);

        let group_name = peer.group_name().ok().flatten();
        let name_lock = Arc::new(RwLock::new(group_name));
        let (stop_tx, _stop_rx) = watch::channel(false);

        let has_plugin_subscribers = !notes_peer::plugins::PluginRegistry::from_compiled()
            .hook_subscribers()
            .is_empty();
        let hook_handle = if let Some(ref store) = self.hook_store {
            Some(spawn_group_hook_watcher_live(
                group_id,
                name_lock.clone(),
                markdown_dir.clone(),
                workspace.clone(),
                peer.clone(),
                store.subscribe(),
                store.hooks_log_path().to_path_buf(),
                Arc::clone(store.error_store()),
                self.hook_semaphore.clone(),
                Arc::clone(&self.ui_command_bridge),
                stop_tx.subscribe(),
            ))
        } else if self.hooks_enabled && (!self.hooks.is_empty() || has_plugin_subscribers) {
            let log_path = self.hooks_log_path.clone().unwrap_or_else(|| {
                state_path
                    .parent()
                    .unwrap_or_else(|| Path::new("."))
                    .join("hooks.log.jsonl")
            });
            let error_store = self.hook_error_store.clone().unwrap_or_else(|| {
                Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_path)))
            });
            Some(spawn_group_hook_watcher_with_error_store(
                group_id,
                name_lock.clone(),
                markdown_dir.clone(),
                workspace.clone(),
                peer.clone(),
                self.hooks.clone(),
                log_path,
                error_store,
                self.hook_semaphore.clone(),
                stop_tx.subscribe(),
            ))
        } else {
            None
        };

        let entry = Arc::new(RunningGroup {
            group_id,
            markdown_dir,
            workspace,
            peer,
            edit_lock: Arc::new(tokio::sync::Mutex::new(())),
            name: name_lock,
            externally_owned: true,
            stop_tx,
            task: tokio::sync::Mutex::new(None),
            hook_task: tokio::sync::Mutex::new(hook_handle),
        });
        self.groups.write().await.insert(group_id, entry);
        Ok(())
    }

    pub async fn unregister_live_group(&self, group_id: Uuid) {
        let _guard = self.lifecycle_lock.lock().await;
        if let Some(entry) = self.groups.write().await.remove(&group_id) {
            entry.stop().await;
        }
    }

    pub fn with_hooks(
        mut self,
        enabled: bool,
        hooks: Vec<HookConfig>,
        hooks_log_path: PathBuf,
    ) -> Self {
        let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(
            &hooks_log_path,
        )));
        self.hooks_enabled = enabled;
        self.hooks = hooks;
        self.hook_error_store = Some(error_store);
        self.hooks_log_path = Some(hooks_log_path);
        self
    }

    pub fn with_hook_store(mut self, store: Arc<HookConfigStore>) -> Self {
        let active = store.active_snapshot();
        self.hooks_enabled = active.hooks_enabled;
        self.hooks = active.hooks.clone();
        self.hooks_log_path = Some(store.hooks_log_path().to_path_buf());
        self.hook_error_store = Some(Arc::clone(store.error_store()));
        self.hook_store = Some(store);
        self
    }

    pub fn hook_store(&self) -> Option<&Arc<HookConfigStore>> {
        self.hook_store.as_ref()
    }

    /// Wraps a single in-memory/test `(FolderWorkspace, LocalNotes)` for unit tests.
    pub fn from_single(
        workspace: Arc<FolderWorkspace>,
        peer: Arc<LocalNotes>,
        markdown_dir: PathBuf,
    ) -> Result<Self> {
        let group_id = peer
            .group_id()?
            .as_deref()
            .and_then(|raw| Uuid::parse_str(raw).ok())
            .unwrap_or_else(Uuid::nil);
        let group_name = peer.group_name().ok().flatten();
        let (stop_tx, _stop_rx) = watch::channel(false);
        let entry = Arc::new(RunningGroup {
            group_id,
            markdown_dir,
            workspace,
            peer,
            edit_lock: Arc::new(tokio::sync::Mutex::new(())),
            name: Arc::new(RwLock::new(group_name)),
            externally_owned: false,
            stop_tx,
            task: tokio::sync::Mutex::new(None),
            hook_task: tokio::sync::Mutex::new(None),
        });
        let mut map = BTreeMap::new();
        map.insert(group_id, entry);
        Ok(Self {
            groups_dir: None,
            reconcile_interval: Duration::from_secs(2),
            hooks_enabled: false,
            hooks: Vec::new(),
            hooks_log_path: None,
            hook_error_store: None,
            hook_store: None,
            hook_semaphore: Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
            ui_command_bridge: crate::mac_ipc::new_ui_command_bridge_slot(),
            groups: RwLock::new(map),
            lifecycle_lock: tokio::sync::Mutex::new(()),
        })
    }

    pub async fn load_all(self: &Arc<Self>) -> Result<()> {
        let Some(groups_dir) = &self.groups_dir else {
            return Ok(());
        };
        fs::create_dir_all(groups_dir)
            .with_context(|| format!("create groups dir {}", groups_dir.display()))?;
        let mut ids = Vec::new();
        for entry in fs::read_dir(groups_dir)? {
            let entry = entry?;
            let meta = fs::symlink_metadata(entry.path())?;
            if !meta.file_type().is_dir() {
                continue;
            }
            let Ok(group_id) = Uuid::parse_str(&entry.file_name().to_string_lossy()) else {
                continue;
            };
            if entry.path().join("workspace.sqlite").exists() {
                ids.push(group_id);
            }
        }
        ids.sort();
        for group_id in ids {
            if let Err(err) = self.load_group(group_id).await {
                eprintln!("Skipping group {group_id} on startup: {err:#}");
            }
        }
        self.refresh_symlinks().await?;
        Ok(())
    }

    pub async fn load_group(self: &Arc<Self>, group_id: Uuid) -> Result<GroupSummary> {
        let _guard = self.lifecycle_lock.lock().await;
        if self.groups.read().await.contains_key(&group_id) {
            return self.summary_for(group_id, self.group_directory().await);
        }
        let Some(groups_dir) = &self.groups_dir else {
            bail!("group manager has no groups directory");
        };
        let group_dir = groups_dir.join(group_id.to_string());
        let db_path = group_dir.join("workspace.sqlite");
        ensure!(
            db_path.exists(),
            "group {group_id} has no workspace.sqlite at {}",
            db_path.display()
        );
        let markdown_dir = group_dir.join("markdown");
        fs::create_dir_all(&markdown_dir)
            .with_context(|| format!("create markdown dir {}", markdown_dir.display()))?;

        let workspace = Arc::new(FolderWorkspace::open(&db_path, &markdown_dir)?);
        let peer = Arc::new(workspace.peer()?);
        let group_name = peer.group_name()?;
        ensure!(group_name.is_some(), "group {group_id} is not enrolled yet");

        if let Err(err) = peer.start_sync().await {
            eprintln!("Initial sync start deferred for {group_id}: {err}");
        }
        let _ = peer.start_presence().await;

        let name_lock = Arc::new(RwLock::new(group_name.clone()));
        let (stop_tx, mut stop_rx) = watch::channel(false);

        let manager_weak = Arc::downgrade(self);
        let ws_bg = workspace.clone();
        let peer_bg = peer.clone();
        let name_bg = name_lock.clone();
        let interval_dur = self.reconcile_interval;
        let handle = tokio::spawn(async move {
            let mut poll = interval(interval_dur);
            poll.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
            let mut ticks: u64 = 0;
            loop {
                tokio::select! {
                    _ = poll.tick() => {}
                    _ = stop_rx.changed() => {
                        if *stop_rx.borrow() {
                            break;
                        }
                    }
                }
                let workspace = ws_bg.clone();
                match tokio::task::spawn_blocking(move || workspace.reconcile_files()).await {
                    Ok(Ok(())) => {}
                    Ok(Err(err)) => {
                        eprintln!("Folder reconciliation deferred for {group_id}: {err:#}");
                    }
                    Err(err) => {
                        eprintln!("Folder reconciliation task failed for {group_id}: {err}");
                    }
                }
                if let Ok(latest_name) = peer_bg.group_name() {
                    let changed = {
                        let current = name_bg.read().await;
                        *current != latest_name
                    };
                    if changed {
                        *name_bg.write().await = latest_name;
                        if let Some(mgr) = manager_weak.upgrade() {
                            let _ = mgr.refresh_symlinks().await;
                        }
                    }
                }
                ticks = ticks.wrapping_add(1);
                if ticks.is_multiple_of(15) {
                    peer_bg.nudge_sync();
                }
            }
        });

        let has_plugin_subscribers = !notes_peer::plugins::PluginRegistry::from_compiled()
            .hook_subscribers()
            .is_empty();
        let hook_handle = if let Some(ref store) = self.hook_store {
            Some(spawn_group_hook_watcher_live(
                group_id,
                name_lock.clone(),
                markdown_dir.clone(),
                workspace.clone(),
                peer.clone(),
                store.subscribe(),
                store.hooks_log_path().to_path_buf(),
                Arc::clone(store.error_store()),
                self.hook_semaphore.clone(),
                Arc::clone(&self.ui_command_bridge),
                stop_tx.subscribe(),
            ))
        } else if self.hooks_enabled && (!self.hooks.is_empty() || has_plugin_subscribers) {
            let log_path = self
                .hooks_log_path
                .clone()
                .unwrap_or_else(|| group_dir.join("hooks.log.jsonl"));
            let error_store = self.hook_error_store.clone().unwrap_or_else(|| {
                Arc::new(HookErrorStore::new(hook_errors_path_for_log(&log_path)))
            });
            Some(spawn_group_hook_watcher_with_error_store(
                group_id,
                name_lock.clone(),
                markdown_dir.clone(),
                workspace.clone(),
                peer.clone(),
                self.hooks.clone(),
                log_path,
                error_store,
                self.hook_semaphore.clone(),
                stop_tx.subscribe(),
            ))
        } else {
            None
        };

        let entry = Arc::new(RunningGroup {
            group_id,
            markdown_dir,
            workspace,
            peer,
            edit_lock: Arc::new(tokio::sync::Mutex::new(())),
            name: name_lock,
            externally_owned: false,
            stop_tx,
            task: tokio::sync::Mutex::new(Some(handle)),
            hook_task: tokio::sync::Mutex::new(hook_handle),
        });
        self.groups.write().await.insert(group_id, entry);
        self.summary_for(group_id, self.sync_group_directory().await?)
    }

    pub async fn unload_group(&self, group_id: Uuid) -> Result<bool> {
        let _guard = self.lifecycle_lock.lock().await;
        let removed = self.groups.write().await.remove(&group_id);
        if let Some(entry) = removed {
            entry.stop().await;
            self.refresh_symlinks().await?;
            Ok(true)
        } else {
            Ok(false)
        }
    }

    pub async fn shutdown_all(&self) {
        let entries: Vec<Arc<RunningGroup>> = {
            let mut map = self.groups.write().await;
            let list = map.values().cloned().collect();
            map.clear();
            list
        };
        for entry in entries {
            entry.stop().await;
        }
    }

    async fn running_groups(&self) -> Vec<Arc<RunningGroup>> {
        self.groups.read().await.values().cloned().collect()
    }

    async fn capture_group_names(groups: &BTreeMap<Uuid, Arc<RunningGroup>>) -> GroupNamesSnapshot {
        let entries: Vec<_> = groups.values().cloned().collect();
        let mut names = Vec::with_capacity(entries.len());
        for entry in &entries {
            names.push((entry.group_id, entry.name.read().await.clone()));
        }
        GroupNamesSnapshot { entries, names }
    }

    async fn group_directory(&self) -> Vec<GroupDirectoryEntry> {
        let active = self.groups.read().await;
        Self::capture_group_names(&active).await.resolve()
    }

    async fn sync_group_directory(&self) -> Result<Vec<GroupDirectoryEntry>> {
        let active = self.groups.read().await;
        let groups = Self::capture_group_names(&active).await;
        #[cfg(unix)]
        if let Some(groups_dir) = &self.groups_dir {
            let slugs = sync_group_symlinks(groups_dir, &groups.names)?;
            return Ok(groups.with_slugs(slugs));
        }
        Ok(groups.resolve())
    }

    pub async fn refresh_symlinks(&self) -> Result<()> {
        if self.groups_dir.is_some() {
            self.sync_group_directory().await?;
        }
        Ok(())
    }

    pub async fn list_groups(&self) -> Vec<GroupSummary> {
        self.group_directory()
            .await
            .into_iter()
            .map(|group| self.group_summary(group))
            .collect()
    }

    pub async fn group_label(&self, target: &RunningGroup) -> String {
        if let Some(group) = self
            .group_directory()
            .await
            .into_iter()
            .find(|group| group.entry.group_id == target.group_id)
        {
            return group.label();
        }
        target.group_id.to_string()
    }

    fn group_summary(&self, group: GroupDirectoryEntry) -> GroupSummary {
        let markdown_dir = match (self.groups_dir.as_ref(), group.slug.as_deref()) {
            (Some(groups_dir), Some(slug)) => groups_dir.join(slug).join("markdown"),
            _ => group.entry.markdown_dir.clone(),
        };
        GroupSummary {
            id: group.entry.group_id.to_string(),
            name: group.name,
            slug: group.slug,
            markdown_dir: markdown_dir.to_string_lossy().into_owned(),
            endpoint_id: group.entry.peer.endpoint_id(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum GroupResolveError {
    NoGroupsJoined,
    Ambiguous {
        selector: Option<String>,
        available: Vec<String>,
    },
    NotFound {
        selector: String,
    },
}

impl GroupResolveError {
    pub fn wire_code(&self) -> &'static str {
        match self {
            Self::NoGroupsJoined => "no_groups_joined",
            Self::Ambiguous { .. } => "group_ambiguous",
            Self::NotFound { .. } => "group_not_found",
        }
    }
}

impl std::fmt::Display for GroupResolveError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NoGroupsJoined => {
                f.write_str("no groups are joined yet; run `spiti group join <invite>` first")
            }
            Self::Ambiguous {
                selector: None,
                available,
            } => write!(
                f,
                "multiple groups are active; pass --group <GROUP> or set SPITI_GROUP. Available: {}",
                available.join(", ")
            ),
            Self::Ambiguous {
                selector: Some(raw),
                available,
            } => write!(
                f,
                "ambiguous group '{raw}'; specify the disambiguated slug. Available: {}",
                available.join(", ")
            ),
            Self::NotFound { selector } => write!(f, "unknown group '{selector}'"),
        }
    }
}

impl std::error::Error for GroupResolveError {}

impl GroupManager {
    pub async fn resolve(
        &self,
        selector: Option<&str>,
    ) -> std::result::Result<Arc<RunningGroup>, GroupResolveError> {
        let selector = selector.map(str::trim).filter(|s| !s.is_empty());
        let target_id = selector.and_then(|raw| Uuid::parse_str(raw).ok());
        if let Some(id) = target_id
            && let Some(entry) = self.groups.read().await.get(&id).cloned()
        {
            return Ok(entry);
        }

        let groups = self.group_directory().await;
        if groups.is_empty() {
            return Err(GroupResolveError::NoGroupsJoined);
        }
        let Some(raw) = selector else {
            if let [only] = groups.as_slice() {
                return Ok(only.entry.clone());
            }
            let mut available: Vec<String> = groups
                .into_iter()
                .map(|group| {
                    group
                        .slug
                        .or(group.name)
                        .unwrap_or_else(|| group.entry.group_id.to_string())
                })
                .collect();
            available.sort();
            return Err(GroupResolveError::Ambiguous {
                selector: None,
                available,
            });
        };

        let needle = raw.to_ascii_lowercase();
        if let Some(group) = groups
            .iter()
            .find(|group| group.slug.as_deref() == Some(needle.as_str()))
        {
            return Ok(group.entry.clone());
        }

        let matches: Vec<GroupDirectoryEntry> = groups
            .into_iter()
            .filter(|group| {
                group.name.as_deref().is_some_and(|name| {
                    name.eq_ignore_ascii_case(raw) || slugify_group_name(name) == needle
                })
            })
            .collect();
        match matches.as_slice() {
            [] => Err(GroupResolveError::NotFound {
                selector: raw.to_owned(),
            }),
            [only] => Ok(only.entry.clone()),
            many => {
                let mut available: Vec<String> = many
                    .iter()
                    .map(|group| {
                        group
                            .slug
                            .clone()
                            .or_else(|| group.name.clone())
                            .unwrap_or_else(|| group.entry.group_id.to_string())
                    })
                    .collect();
                available.sort();
                Err(GroupResolveError::Ambiguous {
                    selector: Some(raw.to_owned()),
                    available,
                })
            }
        }
    }

    pub async fn verify_peer_any_group(
        &self,
        endpoint_id: &str,
    ) -> Result<Option<(String, Option<String>, Option<String>)>> {
        for entry in self.running_groups().await {
            if let Some(found) = entry.workspace.verify_enrolled_peer(endpoint_id)? {
                return Ok(Some(found));
            }
        }
        Ok(None)
    }
}

impl GroupManager {
    fn summary_for(
        &self,
        group_id: Uuid,
        groups: Vec<GroupDirectoryEntry>,
    ) -> Result<GroupSummary> {
        let group = groups
            .into_iter()
            .find(|group| group.entry.group_id == group_id)
            .with_context(|| format!("group {group_id} is no longer loaded"))?;
        Ok(self.group_summary(group))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn load_and_reload_report_the_same_disambiguated_group_as_listing() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let groups_dir = temp.path().join("groups");
        let mut ids = Vec::new();
        for index in 0..2 {
            let staging = groups_dir.join(format!("fixture-{index}"));
            fs::create_dir_all(&staging)?;
            let id = {
                let peer = LocalNotes::open(
                    staging
                        .join("workspace.sqlite")
                        .to_string_lossy()
                        .into_owned(),
                )?;
                peer.create_group("Home".into(), "Alex".into(), true)?;
                Uuid::parse_str(&peer.group_id()?.context("fixture group ID is missing")?)?
            };
            fs::rename(staging, groups_dir.join(id.to_string()))?;
            ids.push(id);
        }
        ids.sort_unstable();

        let manager = Arc::new(
            GroupManager::new(groups_dir.clone(), Duration::from_secs(60)).with_hooks(
                false,
                Vec::new(),
                temp.path().join("hooks.log"),
            ),
        );
        manager.load_group(ids[0]).await?;
        let loaded = manager.load_group(ids[1]).await?;
        let reloaded = manager.load_group(ids[1]).await?;
        let available = manager.list_groups().await;
        let secondary_id = ids[1];
        let secondary_id_string = secondary_id.to_string();
        let listed = available
            .iter()
            .find(|group| group.id == secondary_id_string)
            .context("second group missing from list")?;
        let listed_slug = listed.slug.as_deref().context("missing secondary slug")?;
        let by_slug = manager
            .resolve(Some(&listed_slug.to_ascii_uppercase()))
            .await?;
        let by_id = manager.resolve(Some(&secondary_id_string)).await?;
        let response_label = manager.group_label(&by_id).await;
        manager.shutdown_all().await;

        assert_ne!(listed_slug, "home");
        assert_eq!(loaded.slug, listed.slug);
        assert_eq!(reloaded.slug, listed.slug);
        assert_eq!(loaded.markdown_dir, listed.markdown_dir);
        assert_eq!(reloaded.markdown_dir, listed.markdown_dir);
        assert_eq!(by_slug.group_id, secondary_id);
        assert_eq!(by_id.group_id, secondary_id);
        assert_eq!(response_label, listed_slug);
        #[cfg(unix)]
        assert_eq!(
            fs::read_link(groups_dir.join(listed_slug))?,
            Path::new(&secondary_id_string)
        );
        Ok(())
    }
}

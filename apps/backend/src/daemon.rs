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
    config::{HookConfig, slugify_group_name, sync_group_symlinks},
    hooks::{
        HookErrorStore, MAX_CONCURRENT_HOOKS, hook_errors_path_for_log,
        spawn_group_hook_watcher_with_error_store,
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
        self.peer.pause().await;
    }
}

pub struct GroupManager {
    groups_dir: Option<PathBuf>,
    reconcile_interval: Duration,
    hooks_enabled: bool,
    hooks: Vec<HookConfig>,
    hooks_log_path: Option<PathBuf>,
    hook_error_store: Option<Arc<HookErrorStore>>,
    hook_semaphore: Arc<Semaphore>,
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
            hook_semaphore: Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
            groups: RwLock::new(BTreeMap::new()),
            lifecycle_lock: tokio::sync::Mutex::new(()),
        }
    }

    pub fn with_hooks(
        mut self,
        enabled: bool,
        hooks: Vec<HookConfig>,
        hooks_log_path: PathBuf,
    ) -> Self {
        self.hooks_enabled = enabled;
        self.hooks = hooks;
        self.hook_error_store = Some(Arc::new(HookErrorStore::new(hook_errors_path_for_log(
            &hooks_log_path,
        ))));
        self.hooks_log_path = Some(hooks_log_path);
        self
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
            hook_semaphore: Arc::new(Semaphore::new(MAX_CONCURRENT_HOOKS)),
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
        if let Some(existing) = self.groups.read().await.get(&group_id).cloned() {
            return Ok(self.summary_for(&existing).await);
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
        let hook_handle =
            if self.hooks_enabled && (!self.hooks.is_empty() || has_plugin_subscribers) {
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
            stop_tx,
            task: tokio::sync::Mutex::new(Some(handle)),
            hook_task: tokio::sync::Mutex::new(hook_handle),
        });
        self.groups.write().await.insert(group_id, entry.clone());
        self.refresh_symlinks().await?;
        Ok(self.summary_for(&entry).await)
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

    pub async fn refresh_symlinks(&self) -> Result<()> {
        let Some(groups_dir) = &self.groups_dir else {
            return Ok(());
        };
        let entries: Vec<(Uuid, Option<String>)> = {
            let map = self.groups.read().await;
            let mut out = Vec::with_capacity(map.len());
            for (id, entry) in map.iter() {
                out.push((*id, entry.name.read().await.clone()));
            }
            out
        };
        #[cfg(unix)]
        {
            sync_group_symlinks(groups_dir, &entries)?;
        }
        Ok(())
    }

    pub async fn list_groups(&self) -> Vec<GroupSummary> {
        let entries: Vec<Arc<RunningGroup>> = self.groups.read().await.values().cloned().collect();
        let mut pairs = Vec::with_capacity(entries.len());
        for entry in &entries {
            pairs.push((entry.group_id, entry.name.read().await.clone()));
        }
        let slugs = crate::config::compute_group_slugs(&pairs);
        let mut out = Vec::with_capacity(entries.len());
        for entry in entries {
            let name = entry.name.read().await.clone();
            let slug = slugs.get(&entry.group_id).cloned().flatten();
            let markdown_dir = self.display_markdown_dir(&entry, slug.as_deref());
            out.push(GroupSummary {
                id: entry.group_id.to_string(),
                name,
                slug,
                markdown_dir,
                endpoint_id: entry.peer.endpoint_id(),
            });
        }
        out
    }

    pub async fn group_label(&self, target: &RunningGroup) -> String {
        let entries: Vec<Arc<RunningGroup>> = self.groups.read().await.values().cloned().collect();
        let mut pairs = Vec::with_capacity(entries.len());
        for entry in &entries {
            pairs.push((entry.group_id, entry.name.read().await.clone()));
        }
        let slugs = crate::config::compute_group_slugs(&pairs);
        if let Some(Some(slug)) = slugs.get(&target.group_id) {
            return slug.clone();
        }
        if let Some(name) = target.name.read().await.as_deref() {
            let slug = slugify_group_name(name);
            if !slug.is_empty() {
                return slug;
            }
        }
        target.group_id.to_string()
    }

    fn display_markdown_dir(&self, entry: &RunningGroup, slug: Option<&str>) -> String {
        if let (Some(groups_dir), Some(slug)) = (self.groups_dir.as_ref(), slug)
            && !slug.is_empty()
        {
            return groups_dir
                .join(slug)
                .join("markdown")
                .to_string_lossy()
                .into_owned();
        }
        entry.markdown_dir.to_string_lossy().into_owned()
    }

    pub async fn resolve(&self, selector: Option<&str>) -> Result<Arc<RunningGroup>> {
        let map = self.groups.read().await;
        if map.is_empty() {
            bail!("no groups are joined yet; run `spiti group join <invite>` first");
        }
        let Some(raw) = selector.map(str::trim).filter(|s| !s.is_empty()) else {
            if map.len() == 1 {
                return Ok(map.values().next().unwrap().clone());
            }
            let mut pairs = Vec::with_capacity(map.len());
            for (id, entry) in map.iter() {
                pairs.push((*id, entry.name.read().await.clone()));
            }
            let slugs = crate::config::compute_group_slugs(&pairs);
            let mut available: Vec<String> = pairs
                .iter()
                .map(|(id, name)| {
                    slugs
                        .get(id)
                        .cloned()
                        .flatten()
                        .or_else(|| name.clone())
                        .unwrap_or_else(|| id.to_string())
                })
                .collect();
            available.sort();
            bail!(
                "multiple groups are active; pass --group <GROUP> or set SPITI_GROUP. Available: {}",
                available.join(", ")
            );
        };

        if let Ok(uuid) = Uuid::parse_str(raw)
            && let Some(entry) = map.get(&uuid)
        {
            return Ok(entry.clone());
        }

        let needle = raw.to_ascii_lowercase();
        let mut pairs = Vec::with_capacity(map.len());
        for (id, entry) in map.iter() {
            pairs.push((*id, entry.name.read().await.clone()));
        }
        let computed_slugs = crate::config::compute_group_slugs(&pairs);

        // 1. Exact match on disambiguated computed slug (e.g. "home" or "home-00000000").
        for (id, slug) in &computed_slugs {
            if slug.as_deref() == Some(needle.as_str())
                && let Some(entry) = map.get(id)
            {
                return Ok(entry.clone());
            }
        }

        // 2. Fallback to case-insensitive exact group name or raw slug.
        let mut matches = Vec::new();
        for entry in map.values() {
            if entry.group_id.to_string().eq_ignore_ascii_case(&needle) {
                return Ok(entry.clone());
            }
            if let Some(name) = entry.name.read().await.as_deref() {
                if name.eq_ignore_ascii_case(raw) || slugify_group_name(name) == needle {
                    matches.push(entry.clone());
                }
            }
        }
        match matches.as_slice() {
            [single] => Ok(single.clone()),
            [] => bail!("unknown group '{raw}'"),
            _ => bail!("ambiguous group '{raw}'; specify the disambiguated slug"),
        }
    }

    pub async fn verify_peer(
        &self,
        endpoint_id: &str,
        group_selector: Option<&str>,
    ) -> Result<Option<(String, Option<String>, Option<String>)>> {
        if let Some(sel) = group_selector {
            let entry = self.resolve(Some(sel)).await?;
            return entry.workspace.verify_enrolled_peer(endpoint_id);
        }
        let entries: Vec<Arc<RunningGroup>> = self.groups.read().await.values().cloned().collect();
        for entry in entries {
            if let Some(found) = entry.workspace.verify_enrolled_peer(endpoint_id)? {
                return Ok(Some(found));
            }
        }
        Ok(None)
    }

    async fn summary_for(&self, entry: &RunningGroup) -> GroupSummary {
        let name = entry.name.read().await.clone();
        let slug = name
            .as_deref()
            .map(slugify_group_name)
            .filter(|s| !s.is_empty());
        let markdown_dir = self.display_markdown_dir(entry, slug.as_deref());
        GroupSummary {
            id: entry.group_id.to_string(),
            name,
            slug,
            markdown_dir,
            endpoint_id: entry.peer.endpoint_id(),
        }
    }
}

use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use anyhow::{Context, Result, ensure};
use unicode_normalization::UnicodeNormalization;
use uuid::Uuid;

use crate::{
    checkpoint::CheckpointStore,
    folder::FolderProjection,
    group::{self, GroupInvite, PEOPLE_ROOM, People, PeopleFile},
    group_mobile::{
        GroupMobile, PeerSyncSnapshot, read_initial_sync_complete, read_note_download_locked,
        read_own_scope_locked,
    },
    history::{self, RESTORE_COMMIT_MESSAGE, USER_SAVE_COMMIT_MESSAGE},
    logical_path::{
        LogicalPath, PathResolver, WorkspaceLinkTarget,
        format_markdown_destination as core_format_markdown_destination,
        is_explicit_relative_path as core_is_explicit_relative_path,
        parse_standalone_attachment_line as core_parse_standalone_attachment_line,
    },
    markdown::MarkdownRoot,
    path_scope::PathScope,
    presence::{PeerPresence, PresenceActivity, Presentity},
    workspace::{
        ASSETS_ROOM, AssetsCatalog, CATALOG_ROOM, Catalog, CatalogEntry, SETTINGS_ROOM,
        SettingsCatalog, SettingsEntry,
    },
    workspace_ops,
    workspace_path::{AssetPath, AttachmentKind, SettingsPath, WorkspacePath},
};

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PeerNotePresence {
    pub path: String,
    pub active: Vec<PeerPresence>,
    pub properties: HashMap<String, crate::property_schema::PropertyObservation>,
    pub last_seen_ms: u64,
    pub last_endpoint: String,
    pub last_presentity: Presentity,
    pub last_name: String,
}

impl PeerNotePresence {
    fn from_summary(path: String, summary: &crate::presence::NotePresenceSummary) -> Self {
        Self {
            path,
            properties: summary.properties(),
            active: summary.active.clone(),
            last_seen_ms: summary.last_seen_ms,
            last_endpoint: summary.last_endpoint.clone(),
            last_presentity: summary.last_presentity.clone(),
            last_name: summary.last_name.clone(),
        }
    }
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum WorkspaceError {
    #[error("Could not open notes storage")]
    Open,
    #[error("Could not load notes")]
    Read,
    #[error("Could not save the note")]
    Save,
    #[error("The invite does not match this workspace")]
    InvalidInvite,
    #[error("Workspace approval is required")]
    ApprovalRequired,
    #[error("The workspace peer is unavailable")]
    Unavailable,
}

enum NoteWriteCondition<'a> {
    Missing,
    Unchanged(&'a str),
    EditorBase(&'a PeerNoteEditSnapshot),
    ExclusiveLink {
        source: &'a WorkspacePath,
        replacement: &'a str,
    },
}

enum NoteWriteOutcome {
    Rejected,
    Saved,
}

#[derive(uniffi::Record)]
pub struct PeerPublishedDraft {
    pub note: PeerNote,
    pub visibility: PeerFileVisibility,
    pub updated_backlinks: Vec<PeerNoteWrite>,
}

#[derive(uniffi::Record)]
pub struct PeerNote {
    pub path: String,
    pub markdown: String,
    pub pending: bool,
    pub is_draft: bool,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    pub created_by_id: Option<String>,
    pub created_by_name: Option<String>,
    pub updated_by_id: Option<String>,
    pub updated_by_name: Option<String>,
    pub note_id: String,
    pub remote_version: String,
    pub content_hash: String,
    pub edit_base: Arc<PeerNoteEditBase>,
    pub resolved_properties: HashMap<String, crate::property_schema::PropertyObservation>,
}

#[derive(uniffi::Record)]
pub struct PeerWorkspaceSnapshot {
    pub notes: Vec<PeerNote>,
    pub visibility: PeerFileVisibility,
    pub roster: Option<PeerRoster>,
    pub property_types: HashMap<String, String>,
    pub unavailable_property_keys: Vec<String>,
}

#[derive(uniffi::Record)]
pub struct PeerNoteRefresh {
    pub notes: Vec<PeerNote>,
    pub visibility: Option<PeerFileVisibility>,
}

#[derive(uniffi::Record)]
pub struct PeerFileVisibility {
    pub active_paths: Vec<String>,
    pub archive_ancestors: HashMap<String, String>,
}

impl PeerFileVisibility {
    fn from_catalog(files: &crate::checkpoint::FileCatalog, own_scope: &PathScope) -> Self {
        if own_scope.is_unrestricted() {
            return Self::from(files);
        }
        let resolver = files.resolver();
        Self {
            active_paths: files
                .active_paths()
                .filter(|path| own_scope.matches_workspace_path(path, resolver))
                .map(|path| path.as_str().to_owned())
                .collect(),
            archive_ancestors: files
                .archive_ancestors()
                .into_iter()
                .filter(|(path, _)| {
                    WorkspacePath::parse(path)
                        .is_ok_and(|wp| own_scope.matches_workspace_path(&wp, resolver))
                })
                .collect(),
        }
    }
}

impl From<&crate::checkpoint::FileCatalog> for PeerFileVisibility {
    fn from(files: &crate::checkpoint::FileCatalog) -> Self {
        Self {
            active_paths: files
                .active_paths()
                .map(|path| path.as_str().to_owned())
                .collect(),
            archive_ancestors: files.archive_ancestors(),
        }
    }
}

/// The snapshot an editor used to produce an edit. The note ID prevents a
/// draft for a deleted note from being applied to its replacement.
#[derive(uniffi::Object)]
pub struct PeerNoteEditBase {
    note_id: Uuid,
    version: loro::VersionVector,
}

#[derive(Clone, uniffi::Record)]
pub struct PeerNoteEditSnapshot {
    pub base: Arc<PeerNoteEditBase>,
    pub markdown: String,
}

pub struct PropertyReadContext {
    local_npub: Option<String>,
    presence: HashMap<String, crate::presence::NotePresenceSummary>,
    people: Option<People>,
    property_types: HashMap<String, String>,
    preloaded_plugin_props:
        Option<HashMap<String, Vec<crate::search_index::IndexedPluginProperty>>>,
}

impl PropertyReadContext {
    pub fn people(&self) -> Option<&People> {
        self.people.as_ref()
    }

    pub fn note_presence(&self, room: &str, path: &str) -> Option<PeerNotePresence> {
        self.presence
            .get(room)
            .map(|summary| PeerNotePresence::from_summary(path.to_owned(), summary))
    }
}

pub struct SearchNoteSnapshot {
    pub roster: Option<PeerRoster>,
    pub presence: Vec<PeerNotePresence>,
    pub property_types: HashMap<String, String>,
    pub unavailable_property_keys: Vec<String>,
    pub catalog_mappings: Vec<LogicalPathMapping>,
    pub view_definitions: Vec<crate::view_definition::ViewDefinition>,
    pub notes: Vec<SearchNote>,
}

#[derive(Clone, Debug)]
pub struct SearchNote {
    pub path: String,
    pub markdown: String,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    pub properties: HashMap<String, crate::property_schema::PropertyObservation>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PeerNoteWrite {
    pub path: String,
    pub markdown: String,
}

#[derive(uniffi::Record)]
pub struct PeerNoteEditResult {
    pub snapshot: PeerNoteEditSnapshot,
    pub updated_backlinks: Vec<PeerNoteWrite>,
}

#[derive(uniffi::Record)]
pub struct PeerConditionalSaveResult {
    pub saved: bool,
    pub updated_backlinks: Vec<PeerNoteWrite>,
}

#[uniffi::export]
pub fn read_checked_property(markdown: String) -> Option<bool> {
    crate::linked_checklist::read_checked_property(&markdown)
}

#[uniffi::export]
pub fn set_checked_property(markdown: String, checked: bool) -> String {
    crate::linked_checklist::set_checked_property(&markdown, checked)
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PeerNoteDownload {
    pub received: u64,
    pub total: u64,
}

#[derive(uniffi::Record)]
pub struct PeerNoteChange {
    pub id: String,
    pub timestamp_ms: i64,
    pub author_id: Option<String>,
    pub author_name: Option<String>,
    pub agent_session_id: Option<String>,
    pub agent_session_title: Option<String>,
    pub actor_system: Option<String>,
    pub actor_id: Option<String>,
    pub actor_handle: Option<String>,
    pub is_local_device: bool,
    pub is_folder_sync: bool,
    pub is_restore: bool,
    pub markdown: String,
    pub previous_markdown: Option<String>,
    pub added_lines: u32,
    pub removed_lines: u32,
    #[uniffi(default = [])]
    pub edit_targets: Vec<crate::presence::EditTarget>,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum PeerAttachmentKind {
    Image,
    Audio,
    File,
}

impl From<AttachmentKind> for PeerAttachmentKind {
    fn from(kind: AttachmentKind) -> Self {
        match kind {
            AttachmentKind::Image => Self::Image,
            AttachmentKind::Audio => Self::Audio,
            AttachmentKind::File => Self::File,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct PeerAssetMeta {
    pub path: String,
    pub blake3_hash: String,
    pub byte_len: u64,
    pub kind: PeerAttachmentKind,
    pub local_path: Option<String>,
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Enum)]
pub enum ResolvedWorkspaceLink {
    External {
        url: String,
    },
    Attachment {
        asset_path: String,
        kind: PeerAttachmentKind,
    },
    Note {
        storage_path: String,
    },
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct ParsedAttachmentLine {
    pub label: String,
    pub target: String,
}

#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct PeerWorkspaceMoveResult {
    pub primary_new_path: String,
    pub note_mapping: HashMap<String, String>,
    pub asset_mapping: HashMap<String, String>,
}

#[derive(uniffi::Record)]
pub struct PeerPerson {
    pub id: String,
    pub name: String,
    pub detail: Option<String>,
    pub active: bool,
    pub hidden: bool,
    pub avatar: Option<Vec<u8>>,
    pub endpoints: Vec<String>,
}

#[derive(uniffi::Record)]
pub struct PeerRoster {
    pub current_member_id: Option<String>,
    pub members: Vec<PeerPerson>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PeerDevice {
    pub endpoint: String,
    pub device_id: Option<String>,
    pub device_name: Option<String>,
    pub device_class: Option<String>,
    pub is_current_endpoint: bool,
}

#[derive(uniffi::Record)]
pub struct PeerInviteInfo {
    pub group_id: String,
    pub group_name: String,
}

static NEXT_LOCAL_NOTES_ORIGIN_ID: std::sync::atomic::AtomicU64 =
    std::sync::atomic::AtomicU64::new(1);

#[derive(uniffi::Object)]
pub struct LocalNotes {
    store: Arc<Mutex<CheckpointStore>>,
    reconcile_lock: Mutex<()>,
    pub(crate) peer: Arc<GroupMobile>,
    pub(crate) folder: Option<Arc<MarkdownRoot>>,
    plugins: Arc<crate::plugins::PluginRegistry>,
    local_settings: Arc<crate::local_settings::LocalSettingsIndex>,
    origin_id: u64,
    plugin_changes: Arc<crate::checkpoint::BoundedRing<crate::checkpoint::PluginChange>>,
    last_drained_plugin_seq: Mutex<u64>,
    pub(crate) note_observation: crate::plugins::note_observation::NoteObservation,
}

type LivePeerEntry = (
    std::sync::Weak<Mutex<CheckpointStore>>,
    std::sync::Weak<GroupMobile>,
    std::sync::Weak<crate::plugins::PluginRegistry>,
    std::sync::Weak<crate::local_settings::LocalSettingsIndex>,
);

static LIVE_PEERS: std::sync::LazyLock<Mutex<HashMap<PathBuf, LivePeerEntry>>> =
    std::sync::LazyLock::new(|| Mutex::new(HashMap::new()));

fn canonical_state_key(path: &Path) -> PathBuf {
    std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

fn register_live_peer(
    state_path: &Path,
    store: &Arc<Mutex<CheckpointStore>>,
    peer: &Arc<GroupMobile>,
    plugins: &Arc<crate::plugins::PluginRegistry>,
    local_settings: &Arc<crate::local_settings::LocalSettingsIndex>,
) {
    if let Ok(mut map) = LIVE_PEERS.lock() {
        map.retain(|_, (s, p, _, _)| s.strong_count() > 0 && p.strong_count() > 0);
        map.insert(
            canonical_state_key(state_path),
            (
                Arc::downgrade(store),
                Arc::downgrade(peer),
                Arc::downgrade(plugins),
                Arc::downgrade(local_settings),
            ),
        );
    }
}

impl LocalNotes {
    fn build_local_notes(
        store: Arc<Mutex<CheckpointStore>>,
        peer: Arc<GroupMobile>,
        folder: Option<Arc<MarkdownRoot>>,
        plugin_changes: Arc<crate::checkpoint::BoundedRing<crate::checkpoint::PluginChange>>,
        plugins: Arc<crate::plugins::PluginRegistry>,
        local_settings: Arc<crate::local_settings::LocalSettingsIndex>,
    ) -> Self {
        let initial_plugin_seq = plugin_changes.current_seq();
        let note_observation = crate::plugins::note_observation::NoteObservation::new(
            &store.lock().expect("checkpoint store lock poisoned"),
        );
        Self {
            store,
            note_observation,
            reconcile_lock: Mutex::new(()),
            peer,
            folder,
            plugins,
            local_settings,
            origin_id: NEXT_LOCAL_NOTES_ORIGIN_ID
                .fetch_add(1, std::sync::atomic::Ordering::Relaxed),
            plugin_changes,
            last_drained_plugin_seq: Mutex::new(initial_plugin_seq),
        }
    }

    /// Attaches to an already-open in-process `LocalNotes` for `state_path`, sharing
    /// the exact `CheckpointStore`, `SyncHub`, `Presence`, `PluginRegistry`, `LocalSettingsIndex`,
    /// and `LocalBlobStore`.
    pub fn attach_live_peer(
        state_path: &Path,
        folder: Option<Arc<MarkdownRoot>>,
    ) -> Option<(Arc<Mutex<CheckpointStore>>, Self)> {
        let key = canonical_state_key(state_path);
        let (store, peer, plugins, local_settings) = {
            let map = LIVE_PEERS.lock().ok()?;
            let (weak_store, weak_peer, weak_plugins, weak_settings) = map.get(&key)?;
            (
                weak_store.upgrade()?,
                weak_peer.upgrade()?,
                weak_plugins
                    .upgrade()
                    .unwrap_or_else(|| Arc::new(crate::plugins::PluginRegistry::from_compiled())),
                weak_settings
                    .upgrade()
                    .unwrap_or_else(|| Arc::new(crate::local_settings::LocalSettingsIndex::new())),
            )
        };
        let plugin_changes = store.lock().ok()?.plugin_change_log();
        let local = Self::build_local_notes(
            store.clone(),
            peer,
            folder,
            plugin_changes,
            plugins,
            local_settings,
        );
        Some((store, local))
    }

    pub(crate) fn origin_id(&self) -> u64 {
        self.origin_id
    }

    pub(crate) fn plugin_changes(
        &self,
    ) -> &crate::checkpoint::BoundedRing<crate::checkpoint::PluginChange> {
        self.plugin_changes.as_ref()
    }

    pub(crate) fn last_drained_plugin_seq(&self) -> &Mutex<u64> {
        &self.last_drained_plugin_seq
    }
    pub(crate) fn store_lock(
        &self,
    ) -> std::result::Result<std::sync::MutexGuard<'_, CheckpointStore>, String> {
        self.store
            .lock()
            .map_err(|_| "could not lock notes store".to_string())
    }

    pub(crate) fn store_mutex(&self) -> &Mutex<CheckpointStore> {
        self.store.as_ref()
    }

    pub(crate) fn store_arc(&self) -> Arc<Mutex<CheckpointStore>> {
        Arc::clone(&self.store)
    }

    pub(crate) fn peer_arc(&self) -> Arc<GroupMobile> {
        Arc::clone(&self.peer)
    }

    pub(crate) fn plugin_registry(&self) -> &crate::plugins::PluginRegistry {
        self.plugins.as_ref()
    }

    pub(crate) fn local_settings_index(&self) -> &crate::local_settings::LocalSettingsIndex {
        self.local_settings.as_ref()
    }

    #[cfg(test)]
    pub(crate) fn with_plugin_registry(mut self, plugins: crate::plugins::PluginRegistry) -> Self {
        let registry = Arc::new(plugins.clone());
        if let Ok(mut store) = self.store.lock() {
            store
                .set_plugin_registry(registry)
                .expect("rebuild search index for test plugin registry");
        }
        self.plugins = Arc::new(plugins);
        self
    }

    pub(crate) fn own_scope_locked(&self, store: &CheckpointStore) -> Result<PathScope> {
        read_own_scope_locked(store, Some(self.peer.endpoint_id()))
    }

    pub(crate) fn path_settings_locked(
        store: &CheckpointStore,
        scope: &PathScope,
    ) -> Result<
        std::collections::BTreeMap<String, serde_json::Map<String, serde_json::Value>>,
        WorkspaceError,
    > {
        if !store
            .contains(SETTINGS_ROOM)
            .map_err(|_| WorkspaceError::Read)?
        {
            return Ok(std::collections::BTreeMap::new());
        }
        let catalog_doc = store
            .load(SETTINGS_ROOM)
            .map_err(|_| WorkspaceError::Read)?;
        let catalog =
            SettingsCatalog::load(&catalog_doc.document).map_err(|_| WorkspaceError::Read)?;
        let mut out = std::collections::BTreeMap::new();
        for group in catalog.claims().into_values() {
            let Some(winner) = group.iter().min_by_key(|entry| entry.document) else {
                continue;
            };
            if winner.path.is_command_file() || !scope.matches_settings_path(&winner.path) {
                continue;
            }
            let merged = Self::read_settings_claims(store, &group, false)?;
            if merged.is_empty() {
                continue;
            }
            out.insert(winner.path.scope_path(), merged);
        }
        Ok(out)
    }

    pub(crate) fn group_id_locked(store: &CheckpointStore) -> String {
        GroupMobile::people(store)
            .ok()
            .flatten()
            .map(|p| p.group.id.to_string())
            .unwrap_or_default()
    }

    pub(crate) fn mutate_root_settings_map<E, F>(
        &self,
        map_store_err: impl Fn(WorkspaceError) -> E,
        mutate: F,
    ) -> Result<(), E>
    where
        F: FnOnce(&mut serde_json::Map<String, serde_json::Value>) -> Result<(), E>,
    {
        self.mutate_settings_map(map_store_err, |_| Ok("/".to_string()), mutate)
    }

    pub(crate) fn mutate_settings_map<E, F>(
        &self,
        map_store_err: impl Fn(WorkspaceError) -> E,
        resolve_scope: impl FnOnce(&mut CheckpointStore) -> Result<String, E>,
        mutate: F,
    ) -> Result<(), E>
    where
        F: FnOnce(&mut serde_json::Map<String, serde_json::Value>) -> Result<(), E>,
    {
        let mut store = self
            .store
            .lock()
            .map_err(|_| map_store_err(WorkspaceError::Save))?;
        let scope = resolve_scope(&mut store)?;
        let settings_path = SettingsPath::from_scope_path(&scope)
            .map_err(|_| map_store_err(WorkspaceError::Save))?;
        let mut mutation_err: Option<E> = None;
        let result =
            self.update_path_settings_locked(&mut store, settings_path, |store, entries, _| {
                let mut existing_map = Self::read_settings_claims(store, entries, true)?;
                match mutate(&mut existing_map) {
                    Ok(()) => Ok(if existing_map.is_empty() {
                        None
                    } else {
                        Some(existing_map)
                    }),
                    Err(err) => {
                        mutation_err = Some(err);
                        Err(WorkspaceError::Save)
                    }
                }
            });
        if let Some(err) = mutation_err {
            return Err(err);
        }
        result.map_err(map_store_err)?;
        drop(store);
        if scope == "/" {
            self.local_settings.invalidate();
        }
        self.peer.nudge_sync();
        Ok(())
    }
}

#[uniffi::export]
pub fn inspect_invite(token: String) -> Option<PeerInviteInfo> {
    GroupInvite::decode(&token)
        .ok()
        .map(|invite| PeerInviteInfo {
            group_id: invite.group.id.to_string(),
            group_name: invite.group.name,
        })
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize, uniffi::Record)]
#[serde(rename_all = "camelCase")]
pub struct LogicalPathMapping {
    pub storage_path: String,
    pub logical_path: String,
    pub companion_dir: String,
    #[serde(default)]
    pub logical_matches_storage_path: bool,
}

impl LogicalPathMapping {
    pub fn from_path(resolver: &PathResolver, storage: &WorkspacePath) -> Self {
        let info = resolver.info_for_storage(storage);
        Self {
            storage_path: info.storage_path.as_str().to_owned(),
            logical_path: info.logical_path.as_str().to_owned(),
            companion_dir: info.companion_dir,
            logical_matches_storage_path: info.logical_matches_storage_path,
        }
    }

    pub fn into_path_info(self) -> Result<crate::logical_path::LogicalPathInfo> {
        Ok(crate::logical_path::LogicalPathInfo {
            storage_path: WorkspacePath::parse_normalized(&self.storage_path)?,
            logical_path: LogicalPath::parse(&self.logical_path)?,
            companion_dir: self.companion_dir,
            logical_matches_storage_path: self.logical_matches_storage_path,
        })
    }
}

#[uniffi::export]
pub fn normalize_note_path(path: String) -> Option<String> {
    let path: String = path.trim_start_matches('/').nfc().collect();
    WorkspacePath::parse(&path)
        .ok()
        .map(|valid| valid.as_str().to_owned())
}

#[uniffi::export]
pub fn normalize_asset_path(path: String) -> Option<String> {
    let path: String = path.trim_start_matches('/').nfc().collect();
    AssetPath::parse(&path)
        .ok()
        .map(|valid| valid.as_str().to_owned())
}

#[uniffi::export]
pub fn classify_attachment_kind(path: String) -> PeerAttachmentKind {
    AttachmentKind::from_path(&path).into()
}

#[uniffi::export]
pub fn format_markdown_destination(relative_path: String) -> String {
    core_format_markdown_destination(&relative_path)
}

#[uniffi::export]
pub fn is_external_url(target: String) -> bool {
    crate::logical_path::is_external_url(&target)
}

#[uniffi::export]
pub fn parse_standalone_attachment_line(line: String) -> Option<ParsedAttachmentLine> {
    core_parse_standalone_attachment_line(&line)
        .map(|(label, target)| ParsedAttachmentLine { label, target })
}

#[uniffi::export]
pub fn propose_asset_path(
    companion_dir: String,
    original_filename: String,
    existing: Vec<PeerAssetMeta>,
    new_blake3_hash: String,
) -> Option<String> {
    let pairs: Vec<(String, String)> = existing
        .into_iter()
        .map(|e| (e.path, e.blake3_hash))
        .collect();
    AssetPath::propose_in_dir(&companion_dir, &original_filename, &pairs, &new_blake3_hash)
        .ok()
        .map(|p| p.as_str().to_owned())
}

#[uniffi::export]
pub fn hash_file_blake3(file_path: String) -> Result<String, WorkspaceError> {
    let (hash, _) =
        crate::blobs::hash_file_blake3(Path::new(&file_path)).map_err(|_| WorkspaceError::Read)?;
    Ok(blake3::Hash::from_bytes(hash).to_hex().to_string())
}

#[uniffi::export]
pub fn logical_parent_path(logical_path: String) -> Option<String> {
    let logical = LogicalPath::parse(&logical_path).ok()?;
    Some(
        logical
            .parent()
            .unwrap_or_else(LogicalPath::root)
            .as_str()
            .to_owned(),
    )
}

#[uniffi::export]
pub fn is_explicit_relative_path(reference: String) -> bool {
    core_is_explicit_relative_path(&reference)
}

#[uniffi::export]
pub fn bind_relative_logical_path(reference: String, base: String) -> Option<String> {
    let base = LogicalPath::parse(&base).ok()?;
    Some(base.resolve_relative(&reference)?.as_str().to_owned())
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum FfiWritePathResolution {
    Existing {
        storage_path: String,
    },
    Create {
        storage_path: String,
    },
    InvalidPath {
        detail: String,
    },
    StorageCollision {
        occupied_storage_path: String,
        owner_logical_path: String,
        detail: String,
    },
}

#[derive(uniffi::Record)]
pub struct WorkspaceScopeLocation {
    pub directory: String,
    pub leaf: String,
    pub owner_storage_path: Option<String>,
}

#[uniffi::export]
pub fn resolve_workspace_scope(
    logical_path: String,
    existing_storage_paths: Vec<String>,
) -> Option<WorkspaceScopeLocation> {
    LogicalPathResolver::new(existing_storage_paths, Vec::new()).resolve_scope(logical_path)
}

#[derive(uniffi::Object)]
pub struct LogicalPathResolver {
    inner: PathResolver,
    live_assets: HashMap<String, AssetPath>,
    mappings: Vec<LogicalPathMapping>,
}

#[uniffi::export]
impl LogicalPathResolver {
    #[uniffi::constructor]
    pub fn new(existing_storage_paths: Vec<String>, existing_asset_paths: Vec<String>) -> Self {
        let parsed: Vec<WorkspacePath> = existing_storage_paths
            .iter()
            .filter_map(|p| WorkspacePath::parse_normalized(p).ok())
            .collect();
        let inner = PathResolver::new(&parsed);
        let live_assets = existing_asset_paths
            .iter()
            .filter_map(|p| {
                let normalized: String = p.trim_start_matches('/').nfc().collect();
                AssetPath::parse(&normalized)
                    .ok()
                    .map(|ap| (ap.comparison_key(), ap))
            })
            .collect();
        let mappings = parsed
            .iter()
            .map(|storage| LogicalPathMapping::from_path(&inner, storage))
            .collect();
        Self {
            inner,
            live_assets,
            mappings,
        }
    }

    #[uniffi::constructor]
    pub fn from_mappings(mappings: Vec<LogicalPathMapping>) -> Result<Self, WorkspaceError> {
        let infos = mappings
            .iter()
            .cloned()
            .map(LogicalPathMapping::into_path_info)
            .collect::<Result<Vec<_>>>()
            .map_err(|_| WorkspaceError::Read)?;
        Ok(Self {
            inner: PathResolver::from_resolved_paths(infos),
            live_assets: HashMap::new(),
            mappings,
        })
    }

    pub fn mappings(&self) -> Vec<LogicalPathMapping> {
        self.mappings.clone()
    }

    pub fn logical_path_for_storage(&self, storage_path: String) -> Option<String> {
        let target = WorkspacePath::parse_normalized(&storage_path).ok()?;
        Some(self.inner.logical_for_storage(&target).as_str().to_owned())
    }

    pub fn resolve_logical_note_path(&self, logical_path: String) -> Option<String> {
        let logical = LogicalPath::parse(&logical_path).ok()?;
        self.inner
            .resolve_existing(&logical)
            .map(|p| p.as_str().to_owned())
    }

    pub fn resolve_for_write(&self, logical_path: String) -> FfiWritePathResolution {
        let logical = match LogicalPath::parse(&logical_path) {
            Ok(logical) => logical,
            Err(err) => {
                return FfiWritePathResolution::InvalidPath {
                    detail: err.to_string(),
                };
            }
        };
        match self.inner.resolve_for_write(&logical) {
            Ok(crate::logical_path::ResolvedWrite::Existing(path)) => {
                FfiWritePathResolution::Existing {
                    storage_path: path.as_str().to_owned(),
                }
            }
            Ok(crate::logical_path::ResolvedWrite::Create(path)) => {
                FfiWritePathResolution::Create {
                    storage_path: path.as_str().to_owned(),
                }
            }
            Err(crate::logical_path::ResolveWriteError::InvalidPath { detail }) => {
                FfiWritePathResolution::InvalidPath { detail }
            }
            Err(crate::logical_path::ResolveWriteError::StorageCollision {
                occupied_storage_path,
                owner_logical_path,
                detail,
            }) => FfiWritePathResolution::StorageCollision {
                occupied_storage_path,
                owner_logical_path,
                detail,
            },
        }
    }

    pub fn resolve_catalog_identity(&self, authored_path: String) -> Option<String> {
        let identity = LogicalPath::parse_identity(&authored_path).ok()?;
        self.inner
            .resolve_existing(&identity)
            .map(|path| path.as_str().to_owned())
    }

    pub fn has_existing_scope(&self, logical_path: String) -> bool {
        LogicalPath::parse_identity(&logical_path)
            .is_ok_and(|logical| self.inner.existing_scope(&logical).is_some())
    }

    pub fn resolve_scope(&self, logical_path: String) -> Option<WorkspaceScopeLocation> {
        let logical = LogicalPath::parse_identity(&logical_path).ok()?;
        let location = self.inner.resolve_scope(&logical);
        Some(WorkspaceScopeLocation {
            directory: location.directory,
            leaf: location.leaf,
            owner_storage_path: location.owner.map(|path| path.as_str().to_owned()),
        })
    }

    pub fn resolve_action_directory(&self, anchor: String, target: String) -> Option<String> {
        let anchor = LogicalPath::parse_identity(&anchor).ok()?;
        self.inner.resolve_action_directory(&anchor, &target)
    }

    pub fn existing_scope_folder(
        &self,
        logical_path: String,
        eligible_storage_paths: Option<Vec<String>>,
    ) -> Option<String> {
        let logical = LogicalPath::parse_identity(&logical_path).ok()?;
        let eligible: Option<HashSet<_>> = eligible_storage_paths.map(|paths| {
            paths
                .into_iter()
                .map(|path| crate::logical_path::path_comparison_key(&path))
                .collect()
        });
        self.inner.existing_scope_folder(&logical, |path| {
            eligible
                .as_ref()
                .is_none_or(|eligible| eligible.contains(&path.comparison_key()))
        })
    }

    pub fn resolve_workspace_link(
        &self,
        raw_target: String,
        from_storage_path: String,
    ) -> Option<ResolvedWorkspaceLink> {
        let from = WorkspacePath::parse_normalized(&from_storage_path).ok();
        self.inner
            .resolve_workspace_link(&raw_target, from.as_ref(), &self.live_assets)
            .map(convert_resolved_link)
    }

    pub fn resolve_embed_asset(
        &self,
        raw_target: String,
        from_storage_path: String,
    ) -> Option<String> {
        let from = WorkspacePath::parse_normalized(&from_storage_path).ok()?;
        self.inner
            .resolve_embed_asset(&raw_target, &from, &self.live_assets)
            .map(|p| p.as_str().to_owned())
    }
}

fn convert_resolved_link(target: WorkspaceLinkTarget) -> ResolvedWorkspaceLink {
    match target {
        WorkspaceLinkTarget::External(url) => ResolvedWorkspaceLink::External { url },
        WorkspaceLinkTarget::Attachment { path, kind } => ResolvedWorkspaceLink::Attachment {
            asset_path: path.as_str().to_owned(),
            kind: kind.into(),
        },
        WorkspaceLinkTarget::Note(path) => ResolvedWorkspaceLink::Note {
            storage_path: path.as_str().to_owned(),
        },
    }
}

use crate::markdown::SETTING_APPLY_IGNORE_RULES;

#[uniffi::export(async_runtime = "tokio")]
impl LocalNotes {
    #[uniffi::constructor]
    pub fn open(path: String) -> Result<Self, WorkspaceError> {
        let state_path = Path::new(&path);
        let store = CheckpointStore::open(state_path).map_err(|_| WorkspaceError::Open)?;
        let local =
            Self::from_store(Arc::new(Mutex::new(store))).map_err(|_| WorkspaceError::Open)?;
        register_live_peer(
            state_path,
            &local.store,
            &local.peer,
            &local.plugins,
            &local.local_settings,
        );
        Ok(local)
    }

    #[uniffi::constructor]
    pub fn open_with_folder(
        state_path: String,
        folder_path: String,
    ) -> Result<Self, WorkspaceError> {
        let state_ref = Path::new(&state_path);
        let mut store = CheckpointStore::open(state_ref).map_err(|_| WorkspaceError::Open)?;
        if !crate::folder::store_has_unrestricted_scope(&store).map_err(|_| WorkspaceError::Open)? {
            return Err(WorkspaceError::Save);
        }
        std::fs::create_dir_all(&folder_path).map_err(|_| WorkspaceError::Open)?;
        let folder = Arc::new(
            MarkdownRoot::open_for_store(Path::new(&folder_path), &store)
                .map_err(|_| WorkspaceError::Open)?,
        );
        FolderProjection::new(&mut store, &folder)
            .ensure_folder_identity()
            .map_err(|_| WorkspaceError::Open)?;
        let local = Self::from_store_with_folder(Arc::new(Mutex::new(store)), Some(folder))
            .map_err(|_| WorkspaceError::Open)?;
        local.reconcile_folder().map_err(|_| WorkspaceError::Open)?;
        register_live_peer(
            state_ref,
            &local.store,
            &local.peer,
            &local.plugins,
            &local.local_settings,
        );
        Ok(local)
    }

    /// Opens an arbitrary existing local directory as a workspace with layered
    /// `~/.spiti/ignore` and `.gitignore` filtering, direct on-disk asset reads,
    /// and zero unsolicited dotfiles or blob copies until promoted to sync.
    #[uniffi::constructor]
    pub fn open_with_local_directory(
        state_path: String,
        folder_path: String,
    ) -> Result<Self, WorkspaceError> {
        let folder_dir = Path::new(&folder_path);
        if !folder_dir.is_dir() {
            return Err(WorkspaceError::Open);
        }
        let state_ref = Path::new(&state_path);
        let mut store = CheckpointStore::open(state_ref).map_err(|_| WorkspaceError::Open)?;
        if !crate::folder::store_has_unrestricted_scope(&store).map_err(|_| WorkspaceError::Open)? {
            return Err(WorkspaceError::Save);
        }
        store
            .set_setting(SETTING_APPLY_IGNORE_RULES, b"1")
            .map_err(|_| WorkspaceError::Open)?;
        let folder = Arc::new(
            MarkdownRoot::open_local_directory(folder_dir).map_err(|_| WorkspaceError::Open)?,
        );
        FolderProjection::new(&mut store, &folder)
            .ensure_folder_identity()
            .map_err(|_| WorkspaceError::Open)?;
        let local = Self::from_store_with_folder(Arc::new(Mutex::new(store)), Some(folder))
            .map_err(|_| WorkspaceError::Open)?;
        local.reconcile_folder().map_err(|_| WorkspaceError::Open)?;
        register_live_peer(
            state_ref,
            &local.store,
            &local.peer,
            &local.plugins,
            &local.local_settings,
        );
        Ok(local)
    }

    pub fn reconcile_folder(&self) -> Result<bool, WorkspaceError> {
        let Some(folder) = &self.folder else {
            return Ok(false);
        };
        let _reconcile_guard = self
            .reconcile_lock
            .lock()
            .map_err(|_| WorkspaceError::Save)?;
        {
            let store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
            if !self
                .own_scope_locked(&store)
                .map_err(|_| WorkspaceError::Save)?
                .is_unrestricted()
            {
                return Err(WorkspaceError::Save);
            }
        }
        FolderProjection::reconcile_notes_chunked(&self.store, folder)
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn group_id(&self) -> Result<Option<String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        Ok(GroupMobile::people(&store)
            .map_err(|_| WorkspaceError::Read)?
            .map(|people| people.group.id.to_string()))
    }

    pub fn group_name(&self) -> Result<Option<String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        Ok(GroupMobile::people(&store)
            .map_err(|_| WorkspaceError::Read)?
            .map(|people| people.group.name))
    }

    pub fn rename_group(&self, name: String) -> Result<(), WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let people = GroupMobile::people(&store)
            .map_err(|_| WorkspaceError::Save)?
            .ok_or(WorkspaceError::ApprovalRequired)?;
        if !people.is_active_peer(&self.peer.endpoint_id()) {
            return Err(WorkspaceError::ApprovalRequired);
        }
        self.peer
            .rename_group(&mut store, &name)
            .map(|_| ())
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn path_scope(&self) -> Result<Vec<String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let scope = self
            .own_scope_locked(&store)
            .map_err(|_| WorkspaceError::Read)?;
        Ok(scope.as_strings())
    }

    pub fn set_path_scope(&self, prefixes: Vec<String>) -> Result<(), WorkspaceError> {
        let scope = PathScope::parse(prefixes).map_err(|_| WorkspaceError::Save)?;
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let people = GroupMobile::people(&store)
            .map_err(|_| WorkspaceError::Save)?
            .ok_or(WorkspaceError::ApprovalRequired)?;
        if !people.is_active_peer(&self.peer.endpoint_id()) {
            return Err(WorkspaceError::ApprovalRequired);
        }
        self.peer
            .set_path_scope(&mut store, scope)
            .map_err(|_| WorkspaceError::Save)?;
        drop(store);
        self.peer.sync.note_local_data(&self.store, true);
        self.peer.nudge_sync();
        Ok(())
    }

    pub fn auto_hide_properties(&self) -> Result<Vec<String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        Ok(GroupMobile::people(&store)
            .map_err(|_| WorkspaceError::Read)?
            .map(|people| people.auto_hide_properties)
            .unwrap_or_else(group::default_auto_hide_properties))
    }

    pub fn set_auto_hide_properties(&self, keys: Vec<String>) -> Result<(), WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let people = GroupMobile::people(&store)
            .map_err(|_| WorkspaceError::Save)?
            .ok_or(WorkspaceError::ApprovalRequired)?;
        if !people.is_active_peer(&self.peer.endpoint_id()) {
            return Err(WorkspaceError::ApprovalRequired);
        }
        self.peer
            .set_auto_hide_properties(&mut store, &keys)
            .map(|_| ())
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn path_settings(
        &self,
    ) -> Result<std::collections::HashMap<String, String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let scope = self
            .own_scope_locked(&store)
            .map_err(|_| WorkspaceError::Read)?;
        let parsed = Self::path_settings_locked(&store, &scope)?;
        let mut out = std::collections::HashMap::with_capacity(parsed.len());
        for (scope_path, map) in parsed {
            let json = serde_json::to_string(&serde_json::Value::Object(map))
                .map_err(|_| WorkspaceError::Read)?;
            out.insert(scope_path, json);
        }
        Ok(out)
    }

    /// Reads the synced workspace property type registry from `PROPERTY_SCHEMA_ROOM`
    /// as `<normalized_key> -> <wire_type>` (e.g. `"due" -> "date"`).
    pub fn property_registry(
        &self,
    ) -> Result<std::collections::HashMap<String, String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        Self::property_registry_locked(&store).map_err(|_| WorkspaceError::Read)
    }

    /// Sets or removes a property's registered type in `PROPERTY_SCHEMA_ROOM`.
    /// Rejects system/read-only property keys and invalid wire type strings.
    pub fn set_property_type(
        &self,
        key: String,
        value_type: Option<String>,
    ) -> Result<(), WorkspaceError> {
        let parsed_type = match value_type {
            None => None,
            Some(ref wire) => Some(
                crate::property_schema::FfiPropertyType::from_wire(wire)
                    .ok_or(WorkspaceError::Save)?,
            ),
        };
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        if let Some(people) = GroupMobile::people(&store).map_err(|_| WorkspaceError::Save)?
            && !people.is_active_peer(&self.peer.endpoint_id())
        {
            return Err(WorkspaceError::ApprovalRequired);
        }
        let checkpoint = store
            .load(crate::property_schema::PROPERTY_SCHEMA_ROOM)
            .map_err(|_| WorkspaceError::Save)?;
        crate::property_schema::set_property_type_in_doc(&checkpoint.document, &key, parsed_type)
            .map_err(|_| WorkspaceError::Save)?;
        store
            .save(crate::property_schema::PROPERTY_SCHEMA_ROOM, &checkpoint)
            .map_err(|_| WorkspaceError::Save)?;
        drop(store);
        self.peer.nudge_sync();
        Ok(())
    }

    pub fn set_path_settings(
        &self,
        path: String,
        settings_json: Option<String>,
    ) -> Result<(), WorkspaceError> {
        let requested_path =
            SettingsPath::from_scope_path(&path).map_err(|_| WorkspaceError::Save)?;
        let parsed_map = match settings_json {
            None => None,
            Some(raw) => {
                let value: serde_json::Value =
                    serde_json::from_str(&raw).map_err(|_| WorkspaceError::Save)?;
                let serde_json::Value::Object(map) = value else {
                    return Err(WorkspaceError::Save);
                };
                if map.is_empty() { None } else { Some(map) }
            }
        };

        self.update_path_settings(requested_path, |_, _, _| Ok(parsed_map))
    }

    pub fn set_path_settings_if_unchanged(
        &self,
        path: String,
        expected_json: Option<String>,
        settings_json: Option<String>,
    ) -> Result<bool, WorkspaceError> {
        let parse_map = |raw: Option<&str>| -> Result<serde_json::Map<String, serde_json::Value>, WorkspaceError> {
            match raw {
                None => Ok(serde_json::Map::new()),
                Some(s) => {
                    let value: serde_json::Value =
                        serde_json::from_str(s).map_err(|_| WorkspaceError::Save)?;
                    match value {
                        serde_json::Value::Object(map) => Ok(map),
                        _ => Err(WorkspaceError::Save),
                    }
                }
            }
        };
        let expected = parse_map(expected_json.as_deref())?;
        let next = parse_map(settings_json.as_deref())?;
        match self.mutate_settings_map(
            Some,
            |_| Ok(path),
            |current| {
                if *current != expected {
                    return Err(None);
                }
                *current = next;
                Ok(())
            },
        ) {
            Ok(()) => Ok(true),
            Err(None) => Ok(false),
            Err(Some(error)) => Err(error),
        }
    }

    /// Reads the current member's synced workspace layouts from root `.settings.json`.
    pub fn person_layouts(
        &self,
    ) -> Result<Vec<crate::layouts::WorkspaceLayoutRecord>, WorkspaceError> {
        let root_path = SettingsPath::from_scope_path("/").map_err(|_| WorkspaceError::Read)?;
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let people = GroupMobile::people(&store).map_err(|_| WorkspaceError::Read)?;
        let person_key = self.current_person_key(people.as_ref())?;
        let root = if store
            .contains(SETTINGS_ROOM)
            .map_err(|_| WorkspaceError::Read)?
        {
            let catalog_doc = store
                .load(SETTINGS_ROOM)
                .map_err(|_| WorkspaceError::Read)?;
            let catalog =
                SettingsCatalog::load(&catalog_doc.document).map_err(|_| WorkspaceError::Read)?;
            let key = root_path.comparison_key();
            let entries = catalog.claims().get(&key).cloned().unwrap_or_default();
            Self::read_settings_claims(&store, &entries, false)?
        } else {
            serde_json::Map::new()
        };
        Ok(crate::layouts::read_person_layouts(&root, &person_key))
    }

    /// Creates or updates one workspace layout for the current member inside root `.settings.json`.
    pub fn upsert_person_layout(
        &self,
        layout: crate::layouts::WorkspaceLayoutRecord,
    ) -> Result<(), WorkspaceError> {
        let root_path = SettingsPath::from_scope_path("/").map_err(|_| WorkspaceError::Save)?;
        self.update_path_settings(root_path, |store, entries, people| {
            let person_key = self.current_person_key(people)?;
            let mut root = Self::read_settings_claims(store, entries, true)?;
            crate::layouts::upsert_person_layout(&mut root, &person_key, layout)
                .map_err(|_| WorkspaceError::Save)?;
            Ok(Some(root))
        })?;
        self.notify_local_data_changed();
        self.peer.nudge_sync();
        Ok(())
    }

    /// Deletes one non-default workspace layout for the current member from root `.settings.json`.
    pub fn delete_person_layout(&self, layout_id: String) -> Result<(), WorkspaceError> {
        let root_path = SettingsPath::from_scope_path("/").map_err(|_| WorkspaceError::Save)?;
        self.update_path_settings(root_path, |store, entries, people| {
            let person_key = self.current_person_key(people)?;
            let mut root = Self::read_settings_claims(store, entries, true)?;
            crate::layouts::delete_person_layout(&mut root, &person_key, &layout_id)
                .map_err(|_| WorkspaceError::Save)?;
            Ok(Some(root))
        })?;
        self.notify_local_data_changed();
        self.peer.nudge_sync();
        Ok(())
    }

    /// Updates one pinned path inside the specified workspace layout for the current member.
    pub fn set_layout_note_pinned(
        &self,
        layout_id: String,
        path: String,
        pinned: bool,
    ) -> Result<(), WorkspaceError> {
        let path = WorkspacePath::parse_normalized(&path).map_err(|_| WorkspaceError::Save)?;
        let root_path = SettingsPath::from_scope_path("/").map_err(|_| WorkspaceError::Save)?;
        self.update_path_settings(root_path, |store, entries, people| {
            let person_key = self.current_person_key(people)?;
            let mut root = Self::read_settings_claims(store, entries, true)?;
            crate::layouts::set_layout_note_pinned(
                &mut root,
                &person_key,
                &layout_id,
                &path,
                pinned,
            )
            .map_err(|_| WorkspaceError::Save)?;
            Ok(Some(root))
        })?;
        self.notify_local_data_changed();
        self.peer.nudge_sync();
        Ok(())
    }

    /// Returns the group's configured start page logical path from root `.settings.json`
    /// (defaults to `"/home"` when unset or invalid).
    pub fn start_page(&self) -> Result<String, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        crate::start_page::read_start_page(&store)
            .map(|lp| lp.as_str().to_owned())
            .map_err(|_| WorkspaceError::Read)
    }

    /// Persists a non-root logical path (e.g. `"/home"`, `"/dashboard"`) as `start_page`
    /// in root `.settings.json`, notifies local observers, and nudges peer sync.
    pub fn set_start_page(&self, logical_path: String) -> Result<(), WorkspaceError> {
        let parsed = LogicalPath::parse(&logical_path).map_err(|_| WorkspaceError::Save)?;
        if parsed.is_root() {
            return Err(WorkspaceError::Save);
        }
        let root_path = SettingsPath::from_scope_path("/").map_err(|_| WorkspaceError::Save)?;
        self.update_path_settings(root_path, |store, entries, _people| {
            let mut root = Self::read_settings_claims(store, entries, true)?;
            crate::start_page::write_start_page_to_map(&mut root, &parsed)
                .map_err(|_| WorkspaceError::Save)?;
            Ok(Some(root))
        })?;
        self.notify_local_data_changed();
        self.peer.nudge_sync();
        Ok(())
    }

    /// Resolves the storage path of the group's start page (falling back to `/home`
    /// or the first available top-level note if the configured page does not exist).
    pub fn resolved_start_page_path(&self) -> Result<Option<String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        crate::start_page::resolve_store_start_page_storage_path(&store)
            .map(|opt| opt.map(|wp| wp.as_str().to_owned()))
            .map_err(|_| WorkspaceError::Read)
    }

    pub fn create_group(
        &self,
        name: String,
        display_name: String,
        local_fixture: bool,
    ) -> Result<(), WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        self.peer
            .create(&mut store, &name, &display_name, local_fixture)
            .map(|_| ())
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn endpoint_id(&self) -> String {
        self.peer.endpoint_id().to_string()
    }

    pub fn sign_agent_auth(&self, payload: Vec<u8>) -> Vec<u8> {
        self.peer.sign_agent_auth(&payload)
    }

    pub fn roster(&self) -> Result<Option<PeerRoster>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let roster = GroupMobile::people(&store).map_err(|_| WorkspaceError::Read)?;
        Ok(self.roster_from_people(
            roster.as_ref(),
            crate::group_mobile::load_store_nostr_keypair(&store)
                .map(|key| key.npub())
                .as_deref(),
        ))
    }

    pub fn issue_invite(&self, name: String) -> Result<String, WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        self.peer
            .issue(&mut store, Some(&name))
            .map_err(|_| WorkspaceError::ApprovalRequired)
    }

    pub fn set_display_name(&self, name: String) -> Result<(), WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        self.peer
            .set_display_name(&mut store, &name)
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn set_avatar(&self, bytes: Option<Vec<u8>>) -> Result<(), WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        self.peer
            .set_avatar(&mut store, bytes.as_deref())
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn remove_member(&self, person_id: String) -> Result<(), WorkspaceError> {
        if crate::nostr_identity::is_valid_npub(&person_id) {
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
            let caller_npub =
                crate::group_mobile::load_store_nostr_keypair(&store).map(|k| k.npub());
            return group::remove_member_npub(
                &mut store,
                Some(self.peer.endpoint_id()),
                caller_npub.as_deref(),
                &person_id,
            )
            .map_err(|_| WorkspaceError::Save);
        }
        let uuid = Uuid::parse_str(&person_id).map_err(|_| WorkspaceError::Save)?;
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        self.peer
            .remove_member(&mut store, uuid)
            .map_err(|_| WorkspaceError::Save)?;
        self.peer.nudge_sync();
        Ok(())
    }

    pub fn set_member_hidden(&self, person_id: String, hidden: bool) -> Result<(), WorkspaceError> {
        let uuid = Uuid::parse_str(&person_id).map_err(|_| WorkspaceError::Save)?;
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        self.peer
            .set_member_hidden(&mut store, uuid, hidden)
            .map_err(|_| WorkspaceError::Save)?;
        self.peer.nudge_sync();
        Ok(())
    }

    pub fn upsert_virtual_member(
        &self,
        stable_key: String,
        name: String,
        detail: Option<String>,
    ) -> Result<PeerPerson, WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let person = self
            .peer
            .upsert_virtual_member(&mut store, &stable_key, &name, detail.as_deref())
            .map_err(|_| WorkspaceError::Save)?;
        self.peer.nudge_sync();
        Ok(PeerPerson {
            id: person.id.to_string(),
            name: person.name,
            detail: person.detail,
            active: true,
            hidden: false,
            avatar: None,
            endpoints: Vec::new(),
        })
    }

    pub fn current_person_id(&self) -> Result<Option<String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        self.peer
            .current_person_id(&store)
            .map(|id| id.map(|uuid| uuid.to_string()))
            .map_err(|_| WorkspaceError::Read)
    }

    pub fn set_device_metadata(
        &self,
        device_id: String,
        device_name: String,
        device_class: Option<String>,
    ) -> Result<(), WorkspaceError> {
        let uuid = Uuid::parse_str(&device_id).map_err(|_| WorkspaceError::Save)?;
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let changed = self
            .peer
            .set_device_metadata(&mut store, uuid, &device_name, device_class.as_deref())
            .map_err(|_| WorkspaceError::Save)?;
        if changed {
            self.peer.nudge_sync();
        }
        Ok(())
    }

    pub fn linked_devices(&self) -> Result<Vec<PeerDevice>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        collect_linked_devices(&store, self.peer.endpoint_id()).map_err(|_| WorkspaceError::Read)
    }

    pub fn remove_device(
        &self,
        device_id: Option<String>,
        endpoint: Option<String>,
    ) -> Result<bool, WorkspaceError> {
        let parsed_id = device_id
            .as_deref()
            .map(Uuid::parse_str)
            .transpose()
            .map_err(|_| WorkspaceError::Save)?;
        let parsed_ep = endpoint
            .as_deref()
            .map(str::parse::<iroh::EndpointId>)
            .transpose()
            .map_err(|_| WorkspaceError::Save)?;
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let removed = self
            .peer
            .remove_device(&mut store, parsed_id, parsed_ep)
            .map_err(|_| WorkspaceError::Save)?;
        if removed {
            self.peer.nudge_sync();
        }
        Ok(removed)
    }

    pub fn enroll_paired(
        &self,
        secret_key: Vec<u8>,
        people_snapshot: Vec<u8>,
        device_id: String,
        device_name: String,
        device_class: Option<String>,
        local_fixture: bool,
    ) -> Result<(), WorkspaceError> {
        let key_bytes: [u8; 32] = secret_key
            .try_into()
            .map_err(|_| WorkspaceError::InvalidInvite)?;
        let parsed_id = Uuid::parse_str(&device_id).map_err(|_| WorkspaceError::Save)?;
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        self.peer
            .enroll_paired(
                &mut store,
                key_bytes,
                &people_snapshot,
                parsed_id,
                &device_name,
                device_class.as_deref(),
                local_fixture,
            )
            .map_err(|_| WorkspaceError::Save)
    }

    pub async fn enroll(&self, token: String, local_fixture: bool) -> Result<(), WorkspaceError> {
        self.peer.enroll(&self.store, &token, local_fixture).await
    }

    pub async fn synchronize(&self) -> Result<(), WorkspaceError> {
        self.peer.synchronize(self.store.clone()).await
    }

    pub async fn start_sync(&self) -> Result<(), WorkspaceError> {
        self.peer.start_sync(self.store.clone()).await
    }

    pub fn sync_snapshot(&self) -> PeerSyncSnapshot {
        let mut snapshot = self.peer.sync.snapshot();
        if let Ok(complete) = read_initial_sync_complete(&self.store, self.peer.endpoint_id()) {
            snapshot.is_initial_sync_complete = complete;
        }
        snapshot
    }

    pub async fn subscribe_sync_changes(
        &self,
        observer: Arc<dyn crate::subscription::RevisionObserver>,
    ) -> Arc<crate::subscription::StreamSubscription> {
        crate::subscription::spawn_watch_subscription(
            self.peer.sync.subscribe(),
            |snapshot| snapshot.revision,
            observer,
        )
    }

    pub fn nudge_sync(&self) {
        self.peer.nudge_sync();
    }

    pub fn note_download(&self) -> Result<Option<PeerNoteDownload>, WorkspaceError> {
        self.read_note_download().map_err(|_| WorkspaceError::Read)
    }

    pub async fn pause(&self) {
        self.peer.pause().await;
    }

    pub fn set_open_note(
        &self,
        note_id: Option<String>,
        name: String,
        editing: bool,
        selection_start: Option<u32>,
        selection_end: Option<u32>,
    ) {
        let room = note_id
            .as_deref()
            .and_then(|id| Uuid::parse_str(id).ok())
            .map(crate::workspace::note_room);
        self.peer
            .presence
            .edit(room, &name, editing, selection_start, selection_end);
    }

    pub fn update_presence_selection(&self, start: Option<u32>, end: Option<u32>) {
        self.peer.presence.select(start, end);
    }

    pub async fn start_presence(&self) -> Result<(), WorkspaceError> {
        self.peer.start_presence(self.store.clone()).await
    }

    pub async fn subscribe_presence_changes(
        &self,
        observer: Arc<dyn crate::subscription::RevisionObserver>,
    ) -> Arc<crate::subscription::StreamSubscription> {
        crate::subscription::spawn_watch_subscription(
            self.peer.presence.subscribe_visible(),
            |(revision, _)| *revision,
            observer,
        )
    }

    pub fn collaborators(&self) -> Vec<PeerPresence> {
        self.peer.presence.visible()
    }

    pub async fn subscribe_group_presence_changes(
        &self,
        observer: Arc<dyn crate::subscription::RevisionObserver>,
    ) -> Arc<crate::subscription::StreamSubscription> {
        crate::subscription::spawn_watch_subscription(
            self.peer.presence.subscribe_group_summary(),
            |(revision, _)| *revision,
            observer,
        )
    }

    pub fn group_presence(&self) -> Result<Vec<PeerNotePresence>, WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let own_scope = self
            .own_scope_locked(&store)
            .map_err(|_| WorkspaceError::Read)?;
        let catalog = store.file_catalog().map_err(|_| WorkspaceError::Read)?;
        let summaries = self.peer.presence.group_summaries();
        Ok(Self::active_presence(&catalog, &own_scope, summaries))
    }

    pub fn publish_external_presence(
        &self,
        path: String,
        system: String,
        id: String,
        name: String,
        activity: PresenceActivity,
        ttl_secs: u64,
    ) -> Result<(), WorkspaceError> {
        let room = self
            .note_room(&path)
            .map_err(|_| WorkspaceError::Read)?
            .ok_or(WorkspaceError::Read)?;
        self.peer
            .presence
            .publish_external(
                room,
                system,
                id,
                name,
                activity,
                Duration::from_secs(ttl_secs.max(1)),
            )
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn acknowledge_edit_preview(&self, note_id: String, markdown: String) {
        if let Ok(id) = Uuid::parse_str(&note_id) {
            let room = crate::workspace::note_room(id);
            self.peer.presence.acknowledge_previews(&room, &markdown);
        }
    }

    pub fn clear_external_presence(
        &self,
        path: String,
        system: String,
        id: String,
    ) -> Result<bool, WorkspaceError> {
        let Some(room) = self.note_room(&path).map_err(|_| WorkspaceError::Read)? else {
            return Ok(false);
        };
        Ok(self.peer.presence.clear_external(&room, &system, &id))
    }

    pub fn notes(&self) -> Result<Vec<PeerNote>, WorkspaceError> {
        (|| -> Result<_> {
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
            let own_scope = self.own_scope_locked(&store)?;
            let catalog = store.file_catalog()?;
            let context = self.property_read_context_preloaded(&store, false)?;
            self.read_notes_from_rooms(
                &store,
                &context,
                catalog
                    .active()
                    .filter(|note| {
                        own_scope.is_unrestricted()
                            || own_scope.matches_workspace_path(&note.path, catalog.resolver())
                    })
                    .map(|note| (note.room.as_str(), &note.path, false)),
            )
        })()
        .map_err(|_| WorkspaceError::Read)
    }

    /// Captures the editor's exact-open inventory and the admitted discovery paths together.
    pub fn local_editor_snapshot(&self) -> Result<PeerWorkspaceSnapshot, WorkspaceError> {
        (|| -> Result<_> {
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
            let own_scope = self.own_scope_locked(&store)?;
            let files = store.file_catalog()?;
            let context = self.property_read_context_preloaded(&store, true)?;
            let notes = self.read_notes_from_rooms(
                &store,
                &context,
                files
                    .editor_notes()
                    .filter(|note| {
                        own_scope.is_unrestricted()
                            || own_scope.matches_workspace_path(&note.path, files.resolver())
                    })
                    .map(|note| (note.room.as_str(), &note.path, note.is_draft)),
            )?;
            Ok(PeerWorkspaceSnapshot {
                notes,
                visibility: PeerFileVisibility::from_catalog(&files, &own_scope),
                roster: self
                    .roster_from_people(context.people.as_ref(), context.local_npub.as_deref()),
                property_types: context.property_types,
                unavailable_property_keys: self.plugin_registry().unavailable_note_properties(),
            })
        })()
        .map_err(|_| WorkspaceError::Read)
    }

    pub fn file_visibility(&self) -> Result<PeerFileVisibility, WorkspaceError> {
        (|| -> Result<_> {
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
            let own_scope = self.own_scope_locked(&store)?;
            let files = store.file_catalog()?;
            Ok(PeerFileVisibility::from_catalog(&files, &own_scope))
        })()
        .map_err(|_| WorkspaceError::Read)
    }

    /// Read the committed note revisions and any changed discovery scope after a local write.
    pub fn refresh_written_notes(
        &self,
        paths: Vec<String>,
        previous: HashMap<String, String>,
    ) -> Result<PeerNoteRefresh, WorkspaceError> {
        (|| -> Result<_> {
            let paths = paths
                .iter()
                .map(|path| WorkspacePath::parse(path))
                .collect::<Result<Vec<_>>>()?;
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
            let own_scope = self.own_scope_locked(&store)?;
            let context = self.property_read_context(&store)?;
            let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
            let rooms = paths
                .iter()
                .map(|path| {
                    let (entry, is_draft) =
                        editor_note_entry_in_catalog(&store, &catalog, path, &own_scope)?;
                    Ok((format!("note/{}", entry.document), path, is_draft))
                })
                .collect::<Result<Vec<_>>>()?;
            let notes = self.read_notes_from_rooms(
                &store,
                &context,
                rooms
                    .iter()
                    .map(|(room, path, is_draft)| (room.as_str(), *path, *is_draft)),
            )?;
            anyhow::ensure!(
                notes.len() == paths.len(),
                "a written note is no longer available"
            );
            let scope_changed = notes.iter().any(|note| {
                previous.get(&note.path).is_none_or(|old| {
                    crate::search_index::note_is_directly_archived(old)
                        != crate::search_index::note_is_directly_archived(&note.markdown)
                })
            });
            let visibility = if scope_changed {
                Some(PeerFileVisibility::from_catalog(
                    &store.file_catalog()?,
                    &own_scope,
                ))
            } else {
                None
            };
            Ok(PeerNoteRefresh { notes, visibility })
        })()
        .map_err(|_| WorkspaceError::Read)
    }

    pub fn pending_note_paths(&self) -> Result<Vec<String>, WorkspaceError> {
        self.read_pending_note_paths()
            .map_err(|_| WorkspaceError::Read)
    }

    pub fn save_note(
        &self,
        path: String,
        markdown: String,
    ) -> Result<Vec<PeerNoteWrite>, WorkspaceError> {
        self.save_notes(&[(path, markdown)])
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn note_edit_snapshot(&self, path: String) -> Result<PeerNoteEditSnapshot, WorkspaceError> {
        (|| -> Result<_> {
            let path = WorkspacePath::parse(&path)?;
            let store = self
                .store
                .lock()
                .map_err(|_| anyhow::anyhow!("store unavailable"))?;
            let own_scope = self.own_scope_locked(&store)?;
            let (entry, _) = editor_note_entry(&store, &path, &own_scope)?;
            let checkpoint = store.load(&format!("note/{}", entry.document))?;
            Ok(editor_note_snapshot(entry.document, &checkpoint.document))
        })()
        .map_err(|_| WorkspaceError::Read)
    }

    /// Apply the user's edit to the source they saw, then merge those operations
    /// into the latest note. A remote insert remains independent of a deletion
    /// of text that was visible to the editor.
    pub fn apply_note_edit(
        &self,
        path: String,
        snapshot: PeerNoteEditSnapshot,
        markdown: String,
    ) -> Result<PeerNoteEditResult, WorkspaceError> {
        self.apply_note_edit_inner(&path, snapshot, &markdown)
            .map_err(|_| WorkspaceError::Save)
    }

    /// Commits an editor draft only if the existing note still matches its base.
    pub fn save_note_if_unchanged(
        &self,
        path: String,
        expected_markdown: String,
        markdown: String,
    ) -> Result<PeerConditionalSaveResult, WorkspaceError> {
        let writes = [(path, markdown)];
        let (saved, updated_backlinks) = self
            .save_notes_inner(
                &writes,
                &[],
                None,
                &[(
                    &writes[0].0,
                    NoteWriteCondition::Unchanged(&expected_markdown),
                )],
            )
            .map_err(|_| WorkspaceError::Save)?;
        Ok(PeerConditionalSaveResult {
            saved,
            updated_backlinks,
        })
    }

    pub fn delete_note_if_unchanged(
        &self,
        path: String,
        expected_markdown: String,
    ) -> Result<bool, WorkspaceError> {
        let (deleted, _) = self
            .save_notes_inner(
                &[],
                std::slice::from_ref(&path),
                None,
                &[(&path, NoteWriteCondition::Unchanged(&expected_markdown))],
            )
            .map_err(|_| WorkspaceError::Save)?;
        if deleted {
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
            if self
                .own_scope_locked(&store)
                .is_ok_and(|scope| scope.is_unrestricted())
            {
                let _ = workspace_ops::reconcile_deleted_layout_paths(
                    &mut store,
                    self.folder.as_deref(),
                    std::slice::from_ref(&path),
                );
            }
        }
        Ok(deleted)
    }

    pub fn solely_linked_notes(&self, source: String) -> Result<Vec<String>, WorkspaceError> {
        let source = WorkspacePath::parse(&source).map_err(|_| WorkspaceError::Read)?;
        let mut reader = {
            let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
            let scope = self
                .own_scope_locked(&store)
                .map_err(|_| WorkspaceError::Read)?;
            if !scope.is_unrestricted() {
                return Ok(Vec::new());
            }
            store.open_reader().map_err(|_| WorkspaceError::Read)?
        };
        let paths = reader
            .with_read_transaction(|snapshot| {
                workspace_ops::solely_linked_notes(snapshot, &source, None)
            })
            .map_err(|_| WorkspaceError::Read)?;
        Ok(paths
            .into_iter()
            .map(|path| path.as_str().to_owned())
            .collect())
    }

    /// Save the source edit and tombstone its former destination in one checkpoint write.
    pub fn delete_linked_note(
        &self,
        source: String,
        source_base: PeerNoteEditSnapshot,
        updated_source: String,
        target: String,
        target_base: PeerNoteEditSnapshot,
    ) -> Result<bool, WorkspaceError> {
        let source_path = WorkspacePath::parse(&source).map_err(|_| WorkspaceError::Save)?;
        let writes = [(source, updated_source)];
        let (saved, _) = self
            .save_notes_inner(
                &writes,
                std::slice::from_ref(&target),
                None,
                &[
                    (&writes[0].0, NoteWriteCondition::EditorBase(&source_base)),
                    (&target, NoteWriteCondition::EditorBase(&target_base)),
                    (
                        &target,
                        NoteWriteCondition::ExclusiveLink {
                            source: &source_path,
                            replacement: &writes[0].1,
                        },
                    ),
                ],
            )
            .map_err(|_| WorkspaceError::Save)?;
        Ok(saved)
    }

    pub fn create_note_if_absent(
        &self,
        path: String,
        markdown: String,
    ) -> Result<PeerConditionalSaveResult, WorkspaceError> {
        let writes = [(path, markdown)];
        let (saved, updated_backlinks) = self
            .save_notes_inner(
                &writes,
                &[],
                None,
                &[(&writes[0].0, NoteWriteCondition::Missing)],
            )
            .map_err(|_| WorkspaceError::Save)?;
        Ok(PeerConditionalSaveResult {
            saved,
            updated_backlinks,
        })
    }

    /// Create a Loro-backed draft note hidden from discovery, disk projection, and hooks until published.
    pub fn create_draft(
        &self,
        directory: String,
        explicit_path: Option<String>,
        fallback_slug: String,
        initial_markdown: String,
    ) -> Result<PeerNote, WorkspaceError> {
        (|| -> Result<PeerNote> {
            let mut store = self
                .store
                .lock()
                .map_err(|_| anyhow::anyhow!("could not create draft"))?;
            let people = GroupMobile::people(&store)?;
            if let Some(people) = &people {
                ensure!(
                    people.is_active_peer(&self.peer.endpoint_id()),
                    "workspace approval is required"
                );
            }
            let own_scope = people
                .as_ref()
                .map(|roster| roster.peer_scope(&self.peer.endpoint_id()).clone())
                .unwrap_or_else(PathScope::unrestricted);
            let catalog_doc = store.load(CATALOG_ROOM)?;
            let catalog = Catalog::load(&catalog_doc.document)?;
            let existing: HashSet<String> = catalog
                .all_entries()
                .map(|entry| entry.path.comparison_key())
                .collect();
            let explicit = explicit_path
                .as_deref()
                .map(WorkspacePath::parse_normalized)
                .transpose()?;
            let dir = explicit
                .as_ref()
                .map(WorkspacePath::parent_dir)
                .unwrap_or(directory.trim_matches('/'));
            let slug = if fallback_slug.is_empty() {
                "note"
            } else {
                fallback_slug.as_str()
            };
            let path = match &explicit {
                Some(path) if !existing.contains(&path.comparison_key()) => path.clone(),
                _ => WorkspacePath::parse_normalized(
                    &crate::workspace_path::select_note_storage_path(dir, slug, &existing),
                )?,
            };
            if let Some(folder) = &self.folder {
                folder.validate_writable_note(&path, &initial_markdown)?;
            }
            if !own_scope.is_unrestricted() {
                let published_paths: Vec<WorkspacePath> =
                    catalog.entries().map(|entry| entry.path).collect();
                let resolver = PathResolver::new(&published_paths);
                ensure!(
                    own_scope.matches_workspace_path(&path, &resolver),
                    "draft path outside peer path scope"
                );
            }
            let id = Uuid::new_v4();
            catalog.insert_draft(&catalog_doc.document, id, &path, None)?;
            let room = format!("note/{id}");
            let checkpoint = store.load(&room)?;
            let now_ms = unix_timestamp_ms();
            let note_map = checkpoint.document.get_map("note");
            note_map.insert("created", true)?;
            note_map.insert("created_at_ms", now_ms)?;
            note_map.insert("updated_at_ms", now_ms)?;
            let creator_npub = crate::group_mobile::load_store_nostr_keypair(&store)
                .map(|k| k.npub())
                .or_else(|| {
                    people.as_ref().and_then(|p| {
                        p.npub_for_endpoint(&self.peer.endpoint_id())
                            .map(str::to_owned)
                    })
                });
            if let Some(npub) = creator_npub {
                note_map.insert("created_by", npub)?;
            }
            checkpoint
                .document
                .get_text("content")
                .update(&initial_markdown, Default::default())
                .context("write initial draft markdown")?;
            checkpoint.document.commit();
            store.save_all(&[(CATALOG_ROOM, &catalog_doc), (&room, &checkpoint)])?;
            let context = self.property_read_context(&store)?;
            let mut notes =
                self.read_notes_from_rooms(&store, &context, [(room.as_str(), &path, true)])?;
            notes.pop().context("created draft note unavailable")
        })()
        .map_err(|_| WorkspaceError::Save)
    }

    /// Publish an existing draft note, optionally renaming it to `preferred_slug` in the same transaction.
    pub fn publish_draft(
        &self,
        raw_path: String,
        preferred_slug: Option<String>,
    ) -> Result<PeerPublishedDraft, WorkspaceError> {
        (|| -> Result<PeerPublishedDraft> {
            let path = WorkspacePath::parse(&raw_path)?;
            let mut store = self
                .store
                .lock()
                .map_err(|_| anyhow::anyhow!("could not publish draft"))?;
            let people = GroupMobile::people(&store)?;
            if let Some(people) = &people {
                ensure!(
                    people.is_active_peer(&self.peer.endpoint_id()),
                    "workspace approval is required"
                );
            }
            let own_scope = people
                .as_ref()
                .map(|roster| roster.peer_scope(&self.peer.endpoint_id()).clone())
                .unwrap_or_else(PathScope::unrestricted);
            let catalog_doc = store.load(CATALOG_ROOM)?;
            let catalog = Catalog::load(&catalog_doc.document)?;
            let matching_drafts: Vec<CatalogEntry> = catalog
                .all_entries()
                .filter(|entry| {
                    catalog.is_draft(entry.document)
                        && entry.path.comparison_key() == path.comparison_key()
                })
                .collect();
            let entry = matching_drafts
                .first()
                .context("draft note no longer exists")?
                .clone();
            ensure!(
                entry.path == path && matching_drafts.len() == 1,
                "draft note path changed"
            );
            if !own_scope.is_unrestricted() {
                let published_paths: Vec<WorkspacePath> =
                    catalog.entries().map(|item| item.path).collect();
                let resolver = PathResolver::new(&published_paths);
                ensure!(
                    own_scope.matches_workspace_path(&entry.path, &resolver),
                    "draft path outside peer path scope"
                );
            }
            let room = format!("note/{}", entry.document);
            ensure!(store.contains(&room)?, "draft note room is missing");
            let checkpoint = store.load(&room)?;
            let markdown = crate::workspace::read_note_content(&checkpoint.document);
            let target_path = if let Some(slug) = preferred_slug
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
            {
                let other_keys: HashSet<String> = catalog
                    .all_entries()
                    .filter(|item| item.document != entry.document)
                    .map(|item| item.path.comparison_key())
                    .collect();
                let candidate = WorkspacePath::parse_normalized(
                    &crate::workspace_path::select_note_storage_path(
                        entry.path.parent_dir(),
                        slug,
                        &other_keys,
                    ),
                )?;
                if candidate != entry.path {
                    if !own_scope.is_unrestricted() {
                        let published_paths: Vec<WorkspacePath> =
                            catalog.entries().map(|item| item.path).collect();
                        let resolver = PathResolver::new(&published_paths);
                        ensure!(
                            own_scope.matches_workspace_path(&candidate, &resolver),
                            "published path outside peer path scope"
                        );
                    }
                    Some(candidate)
                } else {
                    None
                }
            } else {
                None
            };
            let final_path = target_path.clone().unwrap_or_else(|| entry.path.clone());
            if let Some(folder) = &self.folder {
                folder.validate_writable_note(&final_path, &markdown)?;
            }
            catalog.publish_and_optionally_move(
                &catalog_doc.document,
                entry.document,
                target_path.as_ref(),
                None,
            )?;
            let mut extra_reconciled: Vec<PeerNoteWrite> = Vec::new();
            let mut published_markdown = markdown.clone();
            if own_scope.is_unrestricted()
                && let Some(folder) = &self.folder
            {
                FolderProjection::new(&mut store, folder).commit_editor_note(
                    &room,
                    &final_path,
                    &checkpoint,
                    &[(CATALOG_ROOM, &catalog_doc), (&room, &checkpoint)],
                )?;
                if let Ok(projected) = store.load(&room) {
                    let after = crate::workspace::read_note_content(&projected.document);
                    if after != published_markdown {
                        published_markdown = after.clone();
                        extra_reconciled.push(PeerNoteWrite {
                            path: final_path.as_str().to_owned(),
                            markdown: after,
                        });
                    }
                }
            } else {
                store.save_all(&[(CATALOG_ROOM, &catalog_doc)])?;
            }
            let mut planned = crate::workspace_ops::plan_checked_sync_updates(
                &mut store,
                &[(final_path.clone(), None, published_markdown)],
                &std::collections::BTreeMap::new(),
            )?;
            if !own_scope.is_unrestricted() && !planned.is_empty() {
                let files = store.file_catalog()?;
                planned.retain(|(p, _)| own_scope.matches_workspace_path(p, files.resolver()));
            }
            let applied = crate::workspace_ops::apply_checked_sync_updates(
                &mut store,
                self.folder
                    .as_deref()
                    .filter(|_| own_scope.is_unrestricted()),
                &planned,
            )?;
            let mut updated_backlinks = extra_reconciled;
            for (p, md) in applied {
                updated_backlinks.push(PeerNoteWrite {
                    path: p.as_str().to_owned(),
                    markdown: md,
                });
            }
            let files = store.file_catalog()?;
            let visibility = PeerFileVisibility::from_catalog(&files, &own_scope);
            let context = self.property_read_context(&store)?;
            let mut notes = self.read_notes_from_rooms(
                &store,
                &context,
                [(room.as_str(), &final_path, false)],
            )?;
            let note = notes.pop().context("published note unavailable")?;
            Ok(PeerPublishedDraft {
                note,
                visibility,
                updated_backlinks,
            })
        })()
        .map_err(|_| WorkspaceError::Save)
    }

    /// Discard (tombstone) an unpublished draft at `raw_path` without touching any colliding
    /// published note or sibling folder assets.
    pub fn discard_draft(&self, raw_path: String) -> Result<(), WorkspaceError> {
        (|| -> Result<()> {
            let path = WorkspacePath::parse(&raw_path)?;
            let mut store = self
                .store
                .lock()
                .map_err(|_| anyhow::anyhow!("could not discard draft"))?;
            let people = GroupMobile::people(&store)?;
            if let Some(people) = &people {
                ensure!(
                    people.is_active_peer(&self.peer.endpoint_id()),
                    "workspace approval is required"
                );
            }
            let own_scope = people
                .as_ref()
                .map(|roster| roster.peer_scope(&self.peer.endpoint_id()).clone())
                .unwrap_or_else(PathScope::unrestricted);
            ensure!(store.contains(CATALOG_ROOM)?, "catalog not found");
            let catalog_doc = store.load(CATALOG_ROOM)?;
            let catalog = Catalog::load(&catalog_doc.document)?;
            let matching_drafts: Vec<CatalogEntry> = catalog
                .all_entries()
                .filter(|entry| {
                    catalog.is_draft(entry.document)
                        && entry.path.comparison_key() == path.comparison_key()
                })
                .collect();
            if matching_drafts.is_empty() {
                return Ok(());
            }
            if !own_scope.is_unrestricted() {
                let published_paths: Vec<WorkspacePath> =
                    catalog.entries().map(|item| item.path).collect();
                let resolver = PathResolver::new(&published_paths);
                for entry in &matching_drafts {
                    ensure!(
                        own_scope.matches_workspace_path(&entry.path, &resolver),
                        "draft path outside peer path scope"
                    );
                }
            }
            for entry in matching_drafts {
                catalog.delete(&catalog_doc.document, entry.document)?;
            }
            store.save(CATALOG_ROOM, &catalog_doc)?;
            Ok(())
        })()
        .map_err(|_| WorkspaceError::Save)
    }

    pub fn create_linked_note_if_unchanged(
        &self,
        parent: PeerNoteWrite,
        expected_parent: String,
        child: PeerNoteWrite,
    ) -> Result<PeerConditionalSaveResult, WorkspaceError> {
        let writes = [(parent.path, parent.markdown), (child.path, child.markdown)];
        let (saved, updated_backlinks) = self
            .save_notes_inner(
                &writes,
                &[],
                None,
                &[
                    (
                        &writes[0].0,
                        NoteWriteCondition::Unchanged(&expected_parent),
                    ),
                    (&writes[1].0, NoteWriteCondition::Missing),
                ],
            )
            .map_err(|_| WorkspaceError::Save)?;
        Ok(PeerConditionalSaveResult {
            saved,
            updated_backlinks,
        })
    }

    pub fn mark_note_saved(&self, path: String) -> Result<(), WorkspaceError> {
        self.mark_note_saved_inner(&path)
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn restore_note(
        &self,
        path: String,
        markdown: String,
    ) -> Result<Vec<PeerNoteWrite>, WorkspaceError> {
        self.save_notes_with_message(&[(path, markdown)], &[], Some(RESTORE_COMMIT_MESSAGE))
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn save_note_with_agent_session(
        &self,
        path: String,
        markdown: String,
        session_id: String,
        session_title: Option<String>,
    ) -> Result<Vec<PeerNoteWrite>, WorkspaceError> {
        let message = history::format_agent_session_message(&session_id, session_title.as_deref());
        self.save_notes_with_message(&[(path, markdown)], &[], Some(&message))
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn note_changes(&self, path: String) -> Result<Vec<PeerNoteChange>, WorkspaceError> {
        self.read_note_changes(&path)
            .map_err(|_| WorkspaceError::Read)
    }

    pub fn save_linked_note(
        &self,
        parent: String,
        parent_markdown: String,
        child: String,
        child_markdown: String,
    ) -> Result<Vec<PeerNoteWrite>, WorkspaceError> {
        self.save_notes(&[(child, child_markdown), (parent, parent_markdown)])
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn apply_workspace_changes(
        &self,
        writes: Vec<PeerNoteWrite>,
        deletes: Vec<String>,
    ) -> Result<Vec<PeerNoteWrite>, WorkspaceError> {
        let pairs: Vec<(String, String)> = writes
            .into_iter()
            .map(|entry| (entry.path, entry.markdown))
            .collect();
        let backlinks = self
            .save_and_delete_notes(&pairs, &deletes)
            .map_err(|_| WorkspaceError::Save)?;
        if !deletes.is_empty() {
            let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
            if self
                .own_scope_locked(&store)
                .is_ok_and(|scope| scope.is_unrestricted())
            {
                let _ = workspace_ops::reconcile_deleted_layout_paths(
                    &mut store,
                    self.folder.as_deref(),
                    &deletes,
                );
            }
        }
        Ok(backlinks)
    }

    pub fn list_assets(&self) -> Result<Vec<PeerAssetMeta>, WorkspaceError> {
        self.read_asset_metas().map_err(|_| WorkspaceError::Read)
    }

    pub fn local_asset_path(&self, path: String) -> Result<Option<String>, WorkspaceError> {
        self.resolve_local_asset_path(&path)
            .map_err(|_| WorkspaceError::Read)
    }

    pub fn import_asset_from_file(
        &self,
        src_file_path: String,
        target_asset_path: String,
    ) -> Result<PeerAssetMeta, WorkspaceError> {
        self.import_asset_file(&src_file_path, &target_asset_path)
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn move_note_tree(
        &self,
        source_note_path: String,
        source_dir: Option<String>,
        is_directory: bool,
        dest_dir: String,
    ) -> Result<PeerWorkspaceMoveResult, WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let own_scope = self
            .own_scope_locked(&store)
            .map_err(|_| WorkspaceError::Save)?;
        let outcome = workspace_ops::move_note_tree(
            &mut store,
            self.folder
                .as_deref()
                .filter(|_| own_scope.is_unrestricted()),
            &source_note_path,
            source_dir.as_deref(),
            is_directory,
            &dest_dir,
            &own_scope,
        )
        .map_err(|_| WorkspaceError::Save)?;
        Ok(PeerWorkspaceMoveResult {
            primary_new_path: outcome.primary_new_path,
            note_mapping: outcome.note_mapping.into_iter().collect(),
            asset_mapping: outcome.asset_mapping.into_iter().collect(),
        })
    }

    pub fn delete_notes_with_assets(&self, paths: Vec<String>) -> Result<(), WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let own_scope = self
            .own_scope_locked(&store)
            .map_err(|_| WorkspaceError::Save)?;
        workspace_ops::delete_notes_with_assets(
            &mut store,
            self.folder
                .as_deref()
                .filter(|_| own_scope.is_unrestricted()),
            &paths,
            &own_scope,
        )
        .map_err(|_| WorkspaceError::Save)
    }

    pub fn folder_icon_assets(&self) -> Result<HashMap<String, String>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let own_scope = self
            .own_scope_locked(&store)
            .map_err(|_| WorkspaceError::Read)?;
        workspace_ops::folder_icon_assets(&store, &own_scope)
            .map(|m| m.into_iter().collect())
            .map_err(|_| WorkspaceError::Read)
    }
}

impl LocalNotes {
    pub fn announce_edit(
        &self,
        room: String,
        system: String,
        id: String,
        name: String,
        targets: Vec<crate::presence::EditTarget>,
    ) -> Result<crate::presence::EditPreview> {
        self.peer.presence.publish_external_selection(
            room,
            system,
            id,
            name,
            PresenceActivity::Editing,
            Duration::from_secs(5),
            targets,
        )
    }

    pub fn finish_edit_preview(&self, preview: &crate::presence::EditPreview) {
        self.peer.presence.finish_preview(preview);
    }

    pub fn edit_preview_ready(
        &self,
        preview: &crate::presence::EditPreview,
        markdown: &str,
    ) -> bool {
        self.peer.presence.preview_ready(preview, markdown)
    }

    pub fn preview_ready_revision(&self) -> u64 {
        self.peer.presence.preview_ready_revision()
    }

    pub async fn wait_for_preview_ready_change(&self, after: u64) -> u64 {
        self.peer.presence.preview_ready_changed(after).await
    }

    /// Publishes a local control-socket write to `SyncHub.data_revision` so
    /// co-hosted UI observers (`subscribe_sync_changes`) reload immediately without a relay round trip.
    pub fn notify_local_data_changed(&self) {
        self.peer.sync.note_local_data(&self.store, false);
    }

    /// Publishes a local plugin sidecar write to `SyncHub.plugin_data_revision` so
    /// co-hosted UI observers drain scoped plugin changes without triggering a full workspace reload.
    pub fn notify_local_plugin_data_changed(&self) {
        self.peer.sync.note_local_plugin_data(&self.store);
    }

    fn current_person_key(&self, people: Option<&People>) -> Result<String, WorkspaceError> {
        match people {
            Some(people) => Ok(people
                .active_peer(&self.peer.endpoint_id())
                .and_then(|peer| peer.person)
                .ok_or(WorkspaceError::ApprovalRequired)?
                .to_string()
                .to_ascii_uppercase()),
            None => Ok("local".to_owned()),
        }
    }

    fn update_path_settings(
        &self,
        requested_path: SettingsPath,
        update: impl FnOnce(
            &CheckpointStore,
            &[SettingsEntry],
            Option<&People>,
        ) -> Result<
            Option<serde_json::Map<String, serde_json::Value>>,
            WorkspaceError,
        >,
    ) -> Result<(), WorkspaceError> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        self.update_path_settings_locked(&mut store, requested_path, update)
    }

    fn update_path_settings_locked(
        &self,
        store: &mut CheckpointStore,
        requested_path: SettingsPath,
        update: impl FnOnce(
            &CheckpointStore,
            &[SettingsEntry],
            Option<&People>,
        ) -> Result<
            Option<serde_json::Map<String, serde_json::Value>>,
            WorkspaceError,
        >,
    ) -> Result<(), WorkspaceError> {
        let people = GroupMobile::people(store).map_err(|_| WorkspaceError::Save)?;
        if let Some(people) = &people
            && !people.is_active_peer(&self.peer.endpoint_id())
        {
            return Err(WorkspaceError::ApprovalRequired);
        }
        let own_scope = people
            .as_ref()
            .map(|roster| roster.peer_scope(&self.peer.endpoint_id()).clone())
            .unwrap_or_else(PathScope::unrestricted);
        if !own_scope.matches_settings_path(&requested_path) {
            return Err(WorkspaceError::Save);
        }

        let key = requested_path.comparison_key();
        let catalog_doc = store
            .load(SETTINGS_ROOM)
            .map_err(|_| WorkspaceError::Save)?;
        let catalog =
            SettingsCatalog::load(&catalog_doc.document).map_err(|_| WorkspaceError::Save)?;
        let matching: Vec<_> = catalog
            .entries()
            .filter(|entry| entry.path.comparison_key() == key)
            .collect();

        let map = update(store, &matching, people.as_ref())?;
        crate::workspace_ops::write_settings_for_path(
            store,
            self.folder
                .as_deref()
                .filter(|_| own_scope.is_unrestricted()),
            people.is_some(),
            requested_path,
            map,
        )
        .map_err(|_| WorkspaceError::Save)
    }

    fn read_settings_claims(
        store: &CheckpointStore,
        entries: &[SettingsEntry],
        require_all: bool,
    ) -> Result<serde_json::Map<String, serde_json::Value>, WorkspaceError> {
        crate::workspace_ops::read_settings_claims(store, entries, require_all)
            .map_err(|_| WorkspaceError::Read)
    }

    fn read_note_download(&self) -> Result<Option<PeerNoteDownload>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not read note download"))?;
        let own_scope = self.own_scope_locked(&store)?;
        read_note_download_locked(&store, &own_scope)
    }

    /// Return the original invitation for a recipient label on retry.
    pub fn issue_named_invite_once(&self, name: &str) -> Result<String> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        group::issue_named_once(&mut store, self.peer.endpoint_id(), name)?.encode()
    }

    /// Configures this workspace store with a plain-text Nostr `nsec` and returns its `npub`.
    pub fn set_nostr_nsec(&self, nsec: &str) -> Result<String> {
        let kp = crate::nostr_identity::NostrKeypair::from_nsec(nsec)?;
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not lock store"))?;
        crate::group_mobile::save_store_nostr_nsec(&mut store, &kp.nsec())?;
        Ok(kp.npub())
    }

    /// Returns this store's configured `npub`, if any.
    pub fn nostr_npub(&self) -> Result<Option<String>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not lock store"))?;
        Ok(crate::group_mobile::load_store_nostr_keypair(&store).map(|k| k.npub()))
    }

    /// Creates a new Nostr-identity group owned by `nsec` (plain-text) with zero `FolderPeer`s.
    pub fn create_group_with_nostr(
        &self,
        name: &str,
        display_name: &str,
        nsec: &str,
        local_fixture: bool,
    ) -> Result<group::Group> {
        let kp = crate::nostr_identity::NostrKeypair::from_nsec(nsec)?;
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not lock store"))?;
        crate::group_mobile::save_store_nostr_nsec(&mut store, &kp.nsec())?;
        if local_fixture {
            store.set_setting(crate::group_mobile::LOCAL_FIXTURE, b"1")?;
        }
        group::create_with_nostr(
            &mut store,
            name,
            self.peer.endpoint_id(),
            &kp.npub(),
            display_name,
        )
    }

    /// Adds or re-admits a Nostr member (`npub`) to the group.
    pub fn add_nostr_member(
        &self,
        target_npub: &str,
        name: &str,
        detail: Option<&str>,
        is_agent: bool,
    ) -> Result<group::NostrMember> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not lock store"))?;
        let caller_npub = crate::group_mobile::load_store_nostr_keypair(&store).map(|k| k.npub());
        group::add_member_npub(
            &mut store,
            Some(self.peer.endpoint_id()),
            caller_npub.as_deref(),
            target_npub,
            name,
            detail,
            is_agent,
        )
    }

    /// Removes (deactivates) a Nostr member (`npub`) while preserving their profile for history.
    pub fn remove_nostr_member(&self, target_npub: &str) -> Result<()> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not lock store"))?;
        let caller_npub = crate::group_mobile::load_store_nostr_keypair(&store).map(|k| k.npub());
        group::remove_member_npub(
            &mut store,
            Some(self.peer.endpoint_id()),
            caller_npub.as_deref(),
            target_npub,
        )
    }

    /// Joins an existing Nostr-identity group over Iroh using `SignedJoinAuth` + 2-pass `PEOPLE_ROOM`.
    pub async fn join_group_with_nostr(
        &self,
        group_id: Uuid,
        nsec: &str,
        contact: iroh::EndpointAddr,
        local_fixture: bool,
    ) -> Result<()> {
        let kp = crate::nostr_identity::NostrKeypair::from_nsec(nsec)?;
        self.peer
            .join_with_nostr(&self.store, group_id, &kp, contact, local_fixture)
            .await
    }

    /// Safely backfills `created_by` on historical notes missing it, using a metadata-only
    /// commit message ignored alongside `USER_SAVE_COMMIT_MESSAGE` so `updated_by` and unseen
    /// indicators are never clobbered.
    pub fn backfill_created_by(&self, fallback_npub: &str) -> Result<u32> {
        let canonical = crate::nostr_identity::normalize_npub(fallback_npub)
            .ok_or_else(|| anyhow::anyhow!("invalid fallback npub"))?;
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not lock store"))?;
        if !store.contains(CATALOG_ROOM)? {
            return Ok(0);
        }
        let people = GroupMobile::people(&store)?;
        let local_author = store.author();
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let mut updated = 0u32;
        for entry in catalog.entries() {
            let room = format!("note/{}", entry.document);
            if !store.has_document(&room)? {
                continue;
            }
            let cp = store.load(&room)?;
            let existing = match cp.document.get_map("note").get("created_by") {
                Some(loro::ValueOrContainer::Value(loro::LoroValue::String(s)))
                    if !s.trim().is_empty() =>
                {
                    Some(s)
                }
                _ => None,
            };
            if existing.is_none() {
                // Only stamp `fallback_npub` when the note's original creator cannot already be
                // resolved to a known `npub` from history, so we never overwrite another member's
                // historical notes.
                let meta = crate::history::extract_note_metadata(
                    &cp.document,
                    local_author,
                    Some(self.peer.endpoint_id()),
                    people.as_ref(),
                );
                let creator_to_stamp = meta
                    .created_by_id
                    .as_deref()
                    .and_then(crate::nostr_identity::normalize_npub)
                    .unwrap_or_else(|| canonical.clone());
                cp.document
                    .get_map("note")
                    .insert("created_by", creator_to_stamp)?;
                cp.document
                    .set_next_commit_message(crate::history::METADATA_BACKFILL_COMMIT_MESSAGE);
                cp.document.commit();
                store.save(&room, &cp)?;
                updated += 1;
            }
        }
        Ok(updated)
    }

    /// Start accepting peer connections and wait for the public relay.
    pub async fn wait_for_relay(&self) -> Result<()> {
        self.peer.wait_for_relay(self.store.clone()).await
    }

    /// Returns the currently bound local Iroh `EndpointAddr` (for loopback fixtures & link QRs).
    pub async fn local_endpoint_addr(&self) -> Option<iroh::EndpointAddr> {
        self.peer.local_endpoint_addr().await
    }

    pub fn from_store(store: Arc<Mutex<CheckpointStore>>) -> Result<Self> {
        Self::from_store_with_folder(store, None)
    }

    pub fn from_store_with_folder(
        store: Arc<Mutex<CheckpointStore>>,
        folder: Option<Arc<MarkdownRoot>>,
    ) -> Result<Self> {
        let (peer, plugin_changes) = {
            let mut checkpoint = store
                .lock()
                .map_err(|_| anyhow::anyhow!("could not open notes"))?;
            checkpoint.ensure_search_index_populated()?;
            let blobs = checkpoint.blob_store().clone();
            let peer = GroupMobile::new(&checkpoint, blobs)?;
            let _ = group::register_peer_author(&mut checkpoint, peer.endpoint_id());
            let plugin_changes = checkpoint.plugin_change_log();
            (peer, plugin_changes)
        };
        Ok(Self::build_local_notes(
            store,
            Arc::new(peer),
            folder,
            plugin_changes,
            Arc::new(crate::plugins::PluginRegistry::from_compiled()),
            Arc::new(crate::local_settings::LocalSettingsIndex::new()),
        ))
    }

    pub fn issue_folder_invite(&self) -> Result<String> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open notes"))?;
        self.peer.issue(&mut store, None)
    }

    pub fn people_file(&self) -> Result<Option<PeopleFile>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open notes"))?;
        Ok(GroupMobile::people(&store)?.map(|people| people.file()))
    }

    pub fn replace_people_file(&self, file: PeopleFile) -> Result<()> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open notes"))?;
        let checkpoint = store.load(PEOPLE_ROOM)?;
        People::load(&checkpoint.document)?.replace_file(&checkpoint.document, file)?;
        store.save(PEOPLE_ROOM, &checkpoint)
    }

    fn note_room(&self, path: &str) -> Result<Option<String>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not read notes"))?;
        let own_scope = self.own_scope_locked(&store)?;
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let published_paths: Vec<WorkspacePath> =
            catalog.entries().map(|entry| entry.path).collect();
        let resolver = (!own_scope.is_unrestricted()).then(|| PathResolver::new(&published_paths));
        Ok(catalog
            .all_entries()
            .find(|entry| {
                entry.path.as_str() == path
                    && resolver
                        .as_ref()
                        .is_none_or(|r| own_scope.matches_workspace_path(&entry.path, r))
            })
            .map(|entry| format!("note/{}", entry.document)))
    }

    fn active_presence(
        catalog: &crate::checkpoint::FileCatalog,
        own_scope: &PathScope,
        summaries: Vec<crate::presence::NotePresenceSummary>,
    ) -> Vec<PeerNotePresence> {
        if summaries.is_empty() {
            return Vec::new();
        }
        let notes: HashMap<_, _> = catalog
            .active()
            .filter(|note| {
                own_scope.is_unrestricted()
                    || own_scope.matches_workspace_path(&note.path, catalog.resolver())
            })
            .map(|note| (note.room.as_str(), &note.path))
            .collect();
        summaries
            .into_iter()
            .filter_map(|summary| {
                let path = notes.get(summary.room.as_str())?.as_str().to_owned();
                Some(PeerNotePresence::from_summary(path, &summary))
            })
            .collect()
    }

    fn read_notes_from_rooms<'a>(
        &self,
        store: &CheckpointStore,
        context: &PropertyReadContext,
        rooms: impl IntoIterator<Item = (&'a str, &'a WorkspacePath, bool)>,
    ) -> Result<Vec<PeerNote>> {
        let local_author = store.author();
        let local_fork_authors = store.local_fork_authors()?;
        let people = context.people.as_ref();
        let current_member_id = people
            .and_then(|roster| roster.peers.get(&self.peer.endpoint_id()))
            .and_then(|peer| peer.person);
        let local_npub = &context.local_npub;
        let mut available = Vec::new();
        for (room, path, is_draft) in rooms {
            if store.has_document(room)? {
                let note_id =
                    Uuid::parse_str(room.strip_prefix("note/").context("invalid note room")?)?;
                let checkpoint = store.load(room)?;
                let markdown = checkpoint.document.get_text("content").to_string();
                let (properties, meta) = self.project_note_properties(
                    store,
                    context,
                    room,
                    &markdown,
                    &checkpoint.document,
                )?;
                let vv = crate::history::content_oplog_vv(&checkpoint.document);
                let remote_version = crate::workspace::remote_version_token_with_npub(
                    &vv,
                    local_author,
                    &local_fork_authors,
                    current_member_id,
                    local_npub.as_deref(),
                    people,
                );
                let content_hash = blake3::hash(markdown.as_bytes()).to_hex().to_string();
                available.push(PeerNote {
                    path: path.as_str().to_owned(),
                    markdown,
                    pending: checkpoint
                        .confirmed_coverage
                        .as_ref()
                        .is_none_or(|version| !version.includes_vv(&vv)),
                    is_draft,
                    created_at_ms: meta.created_at_ms,
                    updated_at_ms: meta.updated_at_ms,
                    created_by_id: meta.created_by_id,
                    created_by_name: meta.created_by_name,
                    updated_by_id: meta.updated_by_id,
                    updated_by_name: meta.updated_by_name,
                    note_id: note_id.to_string(),
                    remote_version,
                    content_hash,
                    edit_base: Arc::new(PeerNoteEditBase {
                        note_id,
                        version: vv,
                    }),
                    resolved_properties: properties.values,
                });
            }
        }
        Ok(available)
    }

    /// Captures active files, canonical identities, and their properties under one store lock.
    pub fn notes_for_search_request(&self, view_path: Option<&str>) -> Result<SearchNoteSnapshot> {
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let own_scope = self.own_scope_locked(&store)?;
        let catalog = store.file_catalog()?;
        let group = self.property_read_context_preloaded(&store, false)?;
        let roster = self.roster_from_people(group.people.as_ref(), group.local_npub.as_deref());
        let presence = Self::active_presence(
            &catalog,
            &own_scope,
            group.presence.values().cloned().collect(),
        );
        let view_definitions = view_path
            .map(|path| {
                crate::view_definition::capture_view_definitions(path, |definition| {
                    let Some(view) = store.read_view_definition(&catalog, definition)? else {
                        return Ok(None);
                    };
                    if !own_scope.is_unrestricted() {
                        let Ok(wp) = WorkspacePath::parse(&view.path) else {
                            return Ok(None);
                        };
                        if !own_scope.matches_workspace_path(&wp, catalog.resolver()) {
                            return Ok(None);
                        }
                    }
                    Ok(Some(view))
                })
            })
            .transpose()?
            .unwrap_or_default();
        let definition_paths: HashSet<_> = view_definitions
            .iter()
            .map(|view| view.path.as_str())
            .collect();
        let mut notes = Vec::new();
        for entry in catalog.active() {
            if !own_scope.is_unrestricted()
                && !own_scope.matches_workspace_path(&entry.path, catalog.resolver())
            {
                continue;
            }
            let room = &entry.room;
            let path = entry.path.as_str();
            if definition_paths.contains(path) {
                continue;
            }
            let checkpoint = store.load(room).map_err(|_| WorkspaceError::Read)?;
            let document = &checkpoint.document;
            let markdown = document.get_text("content").to_string();
            let (properties, history) =
                self.project_note_properties(&store, &group, room, &markdown, document)?;
            notes.push(SearchNote {
                path: path.to_owned(),
                markdown,
                created_at_ms: history.created_at_ms,
                updated_at_ms: history.updated_at_ms,
                properties: properties.values,
            });
        }
        Ok(SearchNoteSnapshot {
            roster,
            presence,
            property_types: group.property_types,
            unavailable_property_keys: self.plugin_registry().unavailable_note_properties(),
            catalog_mappings: catalog
                .active_paths()
                .filter(|path| {
                    own_scope.is_unrestricted()
                        || own_scope.matches_workspace_path(path, catalog.resolver())
                })
                .map(|path| LogicalPathMapping::from_path(catalog.resolver(), path))
                .collect(),
            view_definitions,
            notes,
        })
    }

    pub fn checkpoint_note_properties(
        &self,
        store: &impl crate::checkpoint::CheckpointRead,
        room: &str,
        markdown: &str,
        document: &loro::LoroDoc,
    ) -> Result<(
        crate::property_schema::ResolvedNoteProperties,
        Vec<String>,
        HashMap<String, String>,
    )> {
        let context = self.property_read_context(store)?;
        self.project_note_properties(store, &context, room, markdown, document)
            .map(|(properties, _)| {
                (
                    properties,
                    self.plugin_registry().unavailable_note_properties(),
                    context.property_types,
                )
            })
    }

    pub fn captured_query_context(
        &self,
        context: &PropertyReadContext,
    ) -> (Option<PeerRoster>, HashMap<String, String>, Vec<String>) {
        (
            self.roster_from_people(context.people(), context.local_npub.as_deref()),
            context.property_types.clone(),
            self.plugin_registry().unavailable_note_properties(),
        )
    }

    pub fn property_registry_locked(
        store: &impl crate::checkpoint::CheckpointRead,
    ) -> Result<HashMap<String, String>> {
        if !store.contains(crate::property_schema::PROPERTY_SCHEMA_ROOM)? {
            return Ok(HashMap::new());
        }
        let checkpoint = store.load(crate::property_schema::PROPERTY_SCHEMA_ROOM)?;
        Ok(crate::property_schema::read_property_registry_wire(
            &checkpoint.document,
        ))
    }

    fn roster_from_people(
        &self,
        roster: Option<&People>,
        local_npub: Option<&str>,
    ) -> Option<PeerRoster> {
        roster.map(|roster| {
            if roster.is_nostr_group() {
                let current_member_id = roster
                    .npub_for_endpoint(&self.peer.endpoint_id())
                    .map(str::to_owned)
                    .or_else(|| local_npub.map(str::to_owned));
                let mut endpoints_by_npub =
                    std::collections::BTreeMap::<String, Vec<String>>::new();
                for (endpoint, npub) in &roster.nostr_peers {
                    if roster.is_active_npub(npub) {
                        endpoints_by_npub
                            .entry(npub.clone())
                            .or_default()
                            .push(endpoint.to_string());
                    }
                }
                let active_map = &roster.nostr_member_active;
                let members = roster
                    .nostr_members
                    .values()
                    .map(|member| {
                        let active = active_map.get(&member.npub).copied().unwrap_or(false);
                        let endpoints = endpoints_by_npub.remove(&member.npub).unwrap_or_default();
                        PeerPerson {
                            id: member.npub.clone(),
                            name: member.name.clone(),
                            detail: member.detail.clone(),
                            active,
                            hidden: false,
                            avatar: None,
                            endpoints,
                        }
                    })
                    .collect();
                return PeerRoster {
                    current_member_id,
                    members,
                };
            }
            let current_member_id = roster
                .peers
                .get(&self.peer.endpoint_id())
                .and_then(|peer| peer.person)
                .map(|id| id.to_string());
            let mut endpoints_by_person = std::collections::BTreeMap::<Uuid, Vec<String>>::new();
            for peer in roster.peers.values() {
                if let Some(person_id) = peer.person
                    && roster.is_active_peer(&peer.endpoint)
                {
                    endpoints_by_person
                        .entry(person_id)
                        .or_default()
                        .push(peer.endpoint.to_string());
                }
            }
            let avatars = &roster.avatars;
            let revoked = &roster.revoked_people;
            let hidden = &roster.hidden_people;
            let members = roster
                .people
                .values()
                .map(|person| {
                    let active = !revoked.contains(&person.id);
                    let is_hidden = hidden.contains(&person.id);
                    let avatar = avatars.get(&person.id).cloned();
                    let endpoints = endpoints_by_person.remove(&person.id).unwrap_or_default();
                    PeerPerson {
                        id: person.id.to_string(),
                        name: person.name.clone(),
                        detail: person.detail.clone(),
                        active,
                        hidden: is_hidden,
                        avatar,
                        endpoints,
                    }
                })
                .collect();
            PeerRoster {
                current_member_id,
                members,
            }
        })
    }

    pub fn property_read_context(
        &self,
        store: &impl crate::checkpoint::CheckpointRead,
    ) -> Result<PropertyReadContext> {
        Ok(PropertyReadContext {
            local_npub: crate::group_mobile::load_store_nostr_keypair(store).map(|key| key.npub()),
            presence: self
                .peer
                .presence
                .group_summaries()
                .into_iter()
                .map(|summary| (summary.room.clone(), summary))
                .collect(),
            people: GroupMobile::people(store)?,
            property_types: Self::property_registry_locked(store)?,
            preloaded_plugin_props: None,
        })
    }

    pub fn property_read_context_preloaded(
        &self,
        store: &impl crate::checkpoint::CheckpointRead,
        include_drafts: bool,
    ) -> Result<PropertyReadContext> {
        let mut context = self.property_read_context(store)?;
        let mut by_room: HashMap<String, Vec<crate::search_index::IndexedPluginProperty>> =
            HashMap::new();
        for prop in store.read_all_indexed_plugin_properties(include_drafts)? {
            by_room.entry(prop.room.clone()).or_default().push(prop);
        }
        context.preloaded_plugin_props = Some(by_room);
        Ok(context)
    }

    pub fn project_note_properties(
        &self,
        store: &impl crate::checkpoint::CheckpointRead,
        context: &PropertyReadContext,
        room: &str,
        markdown: &str,
        document: &loro::LoroDoc,
    ) -> Result<(
        crate::property_schema::ResolvedNoteProperties,
        history::NoteMetadata,
    )> {
        let registry = self.plugin_registry();
        let mut plugin_properties = HashMap::new();
        if let Some(preloaded) = &context.preloaded_plugin_props {
            if let Some(props) = preloaded.get(room) {
                for property in props {
                    plugin_properties
                        .entry(property.key.clone())
                        .or_insert_with(|| property.value.clone());
                }
            }
        } else {
            for property in store.read_indexed_plugin_properties_for_rooms(&[room], false)? {
                plugin_properties
                    .entry(property.key)
                    .or_insert(property.value);
            }
        }
        let history = history::extract_note_metadata_with_local_npub(
            document,
            store.author(),
            Some(self.peer.endpoint_id()),
            context.local_npub.as_deref(),
            context.people.as_ref(),
        );
        let properties = crate::property_schema::resolve_note_properties(
            markdown,
            &plugin_properties,
            context
                .presence
                .get(room)
                .map(|summary| summary.properties())
                .unwrap_or_default(),
            &history,
            registry,
            &context.property_types,
        );
        Ok((properties, history))
    }

    fn read_pending_note_paths(&self) -> Result<Vec<String>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not read pending note paths"))?;
        if !store.contains(CATALOG_ROOM)? {
            return Ok(Vec::new());
        }
        let own_scope = self.own_scope_locked(&store)?;
        let checkpoint = store.load(CATALOG_ROOM)?;
        let catalog = Catalog::load(&checkpoint.document)?;
        let entries: Vec<CatalogEntry> = catalog.entries().collect();
        let resolver = (!own_scope.is_unrestricted())
            .then(|| PathResolver::new(entries.iter().map(|entry| &entry.path)));
        let mut pending = Vec::new();
        for entry in entries {
            if let Some(resolver) = &resolver
                && !own_scope.matches_workspace_path(&entry.path, resolver)
            {
                continue;
            }
            let room = format!("note/{}", entry.document);
            if store.room_is_pending(&room)?.unwrap_or(false) {
                pending.push(entry.path.as_str().to_owned());
            }
        }
        Ok(pending)
    }

    fn read_asset_metas(&self) -> Result<Vec<PeerAssetMeta>> {
        let (is_unlinked_local, metas) = {
            let store = self
                .store
                .lock()
                .map_err(|_| anyhow::anyhow!("could not read assets"))?;
            let is_unlinked_local = self
                .folder
                .as_ref()
                .is_some_and(|folder| folder.uses_ignore_rules())
                && !store.contains(PEOPLE_ROOM)?;
            if is_unlinked_local {
                (true, Vec::new())
            } else if !store.contains(ASSETS_ROOM)? {
                (false, Vec::new())
            } else {
                let own_scope = self.own_scope_locked(&store)?;
                let blobs = store.blob_store().clone();
                let checkpoint = store.load(ASSETS_ROOM)?;
                let catalog = AssetsCatalog::load(&checkpoint.document)?;
                let mut metas = Vec::new();
                for entry in catalog.entries() {
                    if !own_scope.matches_asset_path(&entry.path) {
                        continue;
                    }
                    // Keep list_assets() strictly O(1) metadata-only (no full-file hashing or
                    // eager materialization during workspace reload); callers obtain materialized
                    // OS-viewer paths lazily via local_asset_path().
                    let local_path = if blobs.has_blob(&entry.blake3_hash) {
                        Some(
                            blobs
                                .attachments_dir()
                                .join(entry.path.as_str())
                                .to_string_lossy()
                                .into_owned(),
                        )
                    } else {
                        None
                    };
                    metas.push(PeerAssetMeta {
                        path: entry.path.as_str().to_owned(),
                        blake3_hash: entry.blake3_hex(),
                        byte_len: entry.byte_len,
                        kind: entry.path.kind().into(),
                        local_path,
                    });
                }
                (false, metas)
            }
        };
        if is_unlinked_local && let Some(folder) = &self.folder {
            let direct = folder.list_direct_attachment_assets()?;
            return Ok(direct
                .into_iter()
                .map(|(asset, full_path, byte_len)| PeerAssetMeta {
                    path: asset.as_str().to_owned(),
                    blake3_hash: String::new(),
                    byte_len,
                    kind: asset.kind().into(),
                    local_path: Some(full_path.to_string_lossy().into_owned()),
                })
                .collect());
        }
        Ok(metas)
    }

    fn resolve_local_asset_path(&self, raw_path: &str) -> Result<Option<String>> {
        let path = AssetPath::parse(raw_path)?;
        let (resolved, allow_direct_disk) = {
            let store = self
                .store
                .lock()
                .map_err(|_| anyhow::anyhow!("could not read asset"))?;
            let own_scope = self.own_scope_locked(&store)?;
            if !own_scope.matches_asset_path(&path) {
                return Ok(None);
            }
            let allow_direct_disk = self
                .folder
                .as_ref()
                .is_some_and(|folder| folder.uses_ignore_rules());
            if !store.contains(ASSETS_ROOM)? {
                (None, allow_direct_disk)
            } else {
                let blobs = store.blob_store().clone();
                let catalog = AssetsCatalog::load(&store.load(ASSETS_ROOM)?.document)?;
                let resolved = match catalog
                    .entries()
                    .find(|entry| entry.path.comparison_key() == path.comparison_key())
                {
                    Some(entry) => blobs
                        .materialize_for_asset(&entry.path, &entry.blake3_hash)?
                        .map(|p| p.to_string_lossy().into_owned()),
                    None => None,
                };
                (resolved, allow_direct_disk)
            }
        };
        if resolved.is_some() {
            return Ok(resolved);
        }
        if allow_direct_disk && let Some(folder) = &self.folder {
            return Ok(folder
                .resolve_direct_asset_path(&path)?
                .map(|(p, _)| p.to_string_lossy().into_owned()));
        }
        Ok(None)
    }

    fn import_asset_file(
        &self,
        src_file_path: &str,
        raw_target_path: &str,
    ) -> Result<PeerAssetMeta> {
        let target = AssetPath::parse(raw_target_path)?;
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not save asset"))?;
        let own_scope = self.own_scope_locked(&store)?;
        ensure!(
            own_scope.matches_asset_path(&target),
            "asset path outside peer path scope"
        );
        if let Some(folder) = &self.folder
            && folder.uses_ignore_rules()
            && !store.contains(PEOPLE_ROOM)?
        {
            let mut hasher = blake3::Hasher::new();
            let mut src_file = std::fs::File::open(src_file_path)?;
            std::io::copy(&mut src_file, &mut hasher)?;
            let desired_hash = hasher.finalize();
            folder.project_asset_from_file(
                Uuid::new_v4(),
                &target,
                None,
                Path::new(src_file_path),
                desired_hash,
            )?;
            let full_path = folder.root_path().join(target.as_str());
            let byte_len = std::fs::metadata(&full_path)
                .map(|meta| meta.len())
                .unwrap_or(0);
            return Ok(PeerAssetMeta {
                path: target.as_str().to_owned(),
                blake3_hash: String::new(),
                byte_len,
                kind: target.kind().into(),
                local_path: Some(full_path.to_string_lossy().into_owned()),
            });
        }
        let (_, hash, byte_len) = workspace_ops::import_asset_from_file(
            &mut store,
            self.folder
                .as_deref()
                .filter(|_| own_scope.is_unrestricted()),
            Path::new(src_file_path),
            &target,
        )?;
        let local_path = store
            .blob_store()
            .materialize_for_asset(&target, &hash)?
            .map(|p| p.to_string_lossy().into_owned());
        Ok(PeerAssetMeta {
            path: target.as_str().to_owned(),
            blake3_hash: blake3::Hash::from_bytes(hash).to_hex().to_string(),
            byte_len,
            kind: target.kind().into(),
            local_path,
        })
    }

    fn read_note_changes(&self, raw_path: &str) -> Result<Vec<PeerNoteChange>> {
        let path = WorkspacePath::parse(raw_path)?;
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not read note changes"))?;
        if !store.contains(CATALOG_ROOM)? {
            return Ok(Vec::new());
        }
        let own_scope = self.own_scope_locked(&store)?;
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let Some(entry) = catalog
            .all_entries()
            .find(|entry| entry.path.comparison_key() == path.comparison_key())
        else {
            return Ok(Vec::new());
        };
        if !own_scope.is_unrestricted() {
            let published_paths: Vec<WorkspacePath> =
                catalog.entries().map(|item| item.path).collect();
            let resolver = PathResolver::new(&published_paths);
            if !own_scope.matches_workspace_path(&entry.path, &resolver) {
                return Ok(Vec::new());
            }
        }
        let room = format!("note/{}", entry.document);
        if !store.contains(&room)? {
            return Ok(Vec::new());
        }
        let checkpoint = store.load(&room)?;
        let people = GroupMobile::people(&store)?;
        let changes = history::extract_note_changes(
            &checkpoint.document,
            store.author(),
            self.peer.endpoint_id(),
            people.as_ref(),
        )?;
        Ok(changes
            .into_iter()
            .map(|change| PeerNoteChange {
                id: change.id,
                timestamp_ms: change.timestamp_ms,
                author_id: change.author_id,
                author_name: change.author_name,
                agent_session_id: change.agent_session_id,
                agent_session_title: change.agent_session_title,
                actor_system: change.actor_system,
                actor_id: change.actor_id,
                actor_handle: change.actor_handle,
                is_local_device: change.is_local_device,
                is_folder_sync: change.is_folder_sync,
                is_restore: change.is_restore,
                markdown: change.markdown,
                previous_markdown: change.previous_markdown,
                added_lines: change.added_lines,
                removed_lines: change.removed_lines,
                edit_targets: change.edit_targets,
            })
            .collect())
    }

    fn apply_note_edit_inner(
        &self,
        raw_path: &str,
        snapshot: PeerNoteEditSnapshot,
        markdown: &str,
    ) -> Result<PeerNoteEditResult> {
        let path = WorkspacePath::parse(raw_path)?;
        if let Some(folder) = &self.folder {
            folder.validate_writable_note(&path, markdown)?;
        }
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("store unavailable"))?;
        let people = GroupMobile::people(&store)?;
        if let Some(people) = &people {
            ensure!(
                people.is_active_peer(&self.peer.endpoint_id()),
                "workspace approval is required"
            );
        }
        let own_scope = people
            .as_ref()
            .map(|roster| roster.peer_scope(&self.peer.endpoint_id()).clone())
            .unwrap_or_else(PathScope::unrestricted);
        let (entry, is_draft) = editor_note_entry(&store, &path, &own_scope)?;
        ensure!(entry.document == snapshot.base.note_id, "note was replaced");
        let room = format!("note/{}", entry.document);
        if !is_draft
            && own_scope.is_unrestricted()
            && let Some(folder) = &self.folder
            && store.projection(&room)?.is_some_and(|job| job.pending)
        {
            let current = store.load(&room)?;
            let _ = FolderProjection::new(&mut store, folder)
                .project_or_reconcile_room_at_path_no_checked_sync(&room, &path, &current)?;
            ensure!(
                editor_note_entry(&store, &path, &own_scope)?.0.document == entry.document,
                "note was replaced"
            );
        }
        let checkpoint = store.load(&room)?;
        let before_markdown = checkpoint.document.get_text("content").to_string();
        crate::workspace::apply_note_edit_at_version(
            &mut store,
            &checkpoint.document,
            &snapshot.base.version,
            Some(&snapshot.markdown),
            markdown,
            unix_timestamp_ms(),
        )?;
        if snapshot.markdown == markdown {
            return Ok(PeerNoteEditResult {
                snapshot: editor_note_snapshot(entry.document, &checkpoint.document),
                updated_backlinks: Vec::new(),
            });
        }
        let final_snapshot = if !is_draft
            && own_scope.is_unrestricted()
            && let Some(folder) = &self.folder
        {
            folder.validate_writable_note(
                &path,
                &crate::workspace::read_note_content(&checkpoint.document),
            )?;
            FolderProjection::new(&mut store, folder).commit_editor_note(
                &room,
                &path,
                &checkpoint,
                &[(room.as_str(), &checkpoint)],
            )?;
            if let Ok(projected) = store.load(&room) {
                editor_note_snapshot(entry.document, &projected.document)
            } else {
                editor_note_snapshot(entry.document, &checkpoint.document)
            }
        } else {
            store.save_all(&[(&room, &checkpoint)])?;
            editor_note_snapshot(entry.document, &checkpoint.document)
        };
        if is_draft {
            return Ok(PeerNoteEditResult {
                snapshot: final_snapshot,
                updated_backlinks: Vec::new(),
            });
        }
        let after_markdown = final_snapshot.markdown.clone();
        let mut planned = crate::workspace_ops::plan_checked_sync_updates(
            &mut store,
            &[(path.clone(), Some(before_markdown), after_markdown)],
            &std::collections::BTreeMap::new(),
        )?;
        if !own_scope.is_unrestricted() && !planned.is_empty() {
            let catalog = store.file_catalog()?;
            planned.retain(|(p, _)| own_scope.matches_workspace_path(p, catalog.resolver()));
        }
        let applied = crate::workspace_ops::apply_checked_sync_updates(
            &mut store,
            self.folder
                .as_deref()
                .filter(|_| own_scope.is_unrestricted()),
            &planned,
        )?;
        let updated_backlinks = applied
            .into_iter()
            .map(|(p, md)| PeerNoteWrite {
                path: p.as_str().to_owned(),
                markdown: md,
            })
            .collect();
        Ok(PeerNoteEditResult {
            snapshot: final_snapshot,
            updated_backlinks,
        })
    }

    fn save_notes(&self, notes: &[(String, String)]) -> Result<Vec<PeerNoteWrite>> {
        self.save_and_delete_notes(notes, &[])
    }

    fn mark_note_saved_inner(&self, raw_path: &str) -> Result<()> {
        let path = WorkspacePath::parse(raw_path)?;
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not mark note saved"))?;
        let people = GroupMobile::people(&store)?;
        if let Some(people) = &people {
            ensure!(
                people.is_active_peer(&self.peer.endpoint_id()),
                "workspace approval is required"
            );
        }
        let own_scope = people
            .as_ref()
            .map(|roster| roster.peer_scope(&self.peer.endpoint_id()).clone())
            .unwrap_or_else(PathScope::unrestricted);
        ensure!(store.contains(CATALOG_ROOM)?, "note not found");
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let entry = catalog
            .all_entries()
            .find(|entry| entry.path.comparison_key() == path.comparison_key())
            .with_context(|| format!("note not found: {}", path.as_str()))?;
        if catalog.is_draft(entry.document) {
            return Ok(());
        }
        if !own_scope.is_unrestricted() {
            let published_paths: Vec<WorkspacePath> =
                catalog.entries().map(|item| item.path).collect();
            let resolver = PathResolver::new(&published_paths);
            ensure!(
                own_scope.matches_workspace_path(&entry.path, &resolver),
                "note path outside peer path scope"
            );
        }
        let room = format!("note/{}", entry.document);
        ensure!(store.contains(&room)?, "note room not found: {room}");
        let checkpoint = store.load(&room)?;
        let pre_save_version = checkpoint.document.oplog_vv().encode();
        let prev_saved = history::note_last_saved_ms(&checkpoint.document).unwrap_or(0);
        let now_ms = unix_timestamp_ms().max(prev_saved.saturating_add(1)).max(1);
        checkpoint
            .document
            .get_map("note")
            .insert("last_saved_ms", now_ms)?;
        checkpoint
            .document
            .set_next_commit_message(USER_SAVE_COMMIT_MESSAGE);
        checkpoint.document.commit();
        let updated_projection = store.projection(&room)?.and_then(|mut job| {
            if !job.pending && job.expected_version == pre_save_version {
                job.expected_version = checkpoint.document.oplog_vv().encode();
                Some(job)
            } else {
                None
            }
        });
        store.save_with_projection(&[(room.as_str(), &checkpoint)], updated_projection.as_ref())?;
        Ok(())
    }

    fn save_and_delete_notes(
        &self,
        notes: &[(String, String)],
        deletes: &[String],
    ) -> Result<Vec<PeerNoteWrite>> {
        self.save_notes_with_message(notes, deletes, None)
    }

    fn save_notes_with_message(
        &self,
        notes: &[(String, String)],
        deletes: &[String],
        commit_message: Option<&str>,
    ) -> Result<Vec<PeerNoteWrite>> {
        let (_, updated_backlinks) = self.save_notes_inner(notes, deletes, commit_message, &[])?;
        Ok(updated_backlinks)
    }

    fn save_notes_inner(
        &self,
        notes: &[(String, String)],
        deletes: &[String],
        commit_message: Option<&str>,
        conditions: &[(&str, NoteWriteCondition<'_>)],
    ) -> Result<(bool, Vec<PeerNoteWrite>)> {
        let (outcome, backlinks) =
            self.save_note_write_plan(notes, deletes, commit_message, conditions)?;
        Ok((!matches!(outcome, NoteWriteOutcome::Rejected), backlinks))
    }

    fn save_note_write_plan(
        &self,
        notes: &[(String, String)],
        deletes: &[String],
        commit_message: Option<&str>,
        conditions: &[(&str, NoteWriteCondition<'_>)],
    ) -> Result<(NoteWriteOutcome, Vec<PeerNoteWrite>)> {
        let parsed_deletes: Vec<WorkspacePath> = deletes
            .iter()
            .map(|raw_path| WorkspacePath::parse(raw_path))
            .collect::<Result<Vec<_>>>()?;
        let parsed_notes: Vec<(WorkspacePath, &str)> = notes
            .iter()
            .map(|(raw_path, markdown)| {
                let path = WorkspacePath::parse(raw_path)?;
                if let Some(folder) = &self.folder {
                    folder.validate_writable_note(&path, markdown)?;
                }
                Ok((path, markdown.as_str()))
            })
            .collect::<Result<Vec<_>>>()?;

        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not save notes"))?;
        let catalog_doc = store.load(CATALOG_ROOM)?;
        let mut catalog = Catalog::load(&catalog_doc.document)?;
        let people = GroupMobile::people(&store)?;
        if !conditions.is_empty()
            && let Some(people) = &people
        {
            ensure!(
                people.is_active_peer(&self.peer.endpoint_id()),
                "workspace approval is required"
            );
        }
        let outcome = NoteWriteOutcome::Saved;
        let own_scope = people
            .as_ref()
            .map(|roster| roster.peer_scope(&self.peer.endpoint_id()).clone())
            .unwrap_or_else(PathScope::unrestricted);
        if !own_scope.is_unrestricted() {
            let mut all_paths: Vec<WorkspacePath> =
                catalog.entries().map(|entry| entry.path).collect();
            for (path, _) in &parsed_notes {
                all_paths.push(path.clone());
            }
            let resolver = PathResolver::new(&all_paths);
            for (path, _) in &parsed_notes {
                ensure!(
                    own_scope.matches_workspace_path(path, &resolver),
                    "note path outside peer path scope"
                );
            }
            for path in &parsed_deletes {
                ensure!(
                    own_scope.matches_workspace_path(path, &resolver),
                    "note path outside peer path scope"
                );
            }
        }
        for (raw_path, condition) in conditions {
            let path = WorkspacePath::parse(raw_path)?;
            let key = path.comparison_key();
            let matching: Vec<CatalogEntry> = catalog
                .all_entries()
                .filter(|entry| entry.path.comparison_key() == key)
                .collect();
            let first = matching.first();
            let same_class_collision = first.is_some_and(|entry| {
                matching.iter().skip(1).any(|other| {
                    catalog.is_draft(other.document) == catalog.is_draft(entry.document)
                })
            });
            let allowed = match (condition, first) {
                (NoteWriteCondition::Missing, None) => true,
                (NoteWriteCondition::Unchanged(expected), Some(entry))
                    if entry.path == path && !same_class_collision =>
                {
                    let room = format!("note/{}", entry.document);
                    store.contains(&room)?
                        && store.load(&room)?.document.get_text("content").to_string() == *expected
                }
                (NoteWriteCondition::EditorBase(snapshot), Some(entry))
                    if entry.path == path
                        && entry.document == snapshot.base.note_id
                        && !same_class_collision =>
                {
                    let room = format!("note/{}", entry.document);
                    store.contains(&room)?
                        && store.load(&room)?.document.get_text("content").to_string()
                            == snapshot.markdown
                }
                (
                    NoteWriteCondition::ExclusiveLink {
                        source,
                        replacement,
                    },
                    _,
                ) => {
                    own_scope.is_unrestricted()
                        && workspace_ops::solely_linked_notes(&*store, source, Some(replacement))?
                            .contains(&path)
                }
                _ => false,
            };
            if !allowed {
                return Ok((NoteWriteOutcome::Rejected, Vec::new()));
            }
        }
        let linked_source = conditions
            .iter()
            .find_map(|(_, condition)| match condition {
                NoteWriteCondition::ExclusiveLink {
                    source,
                    replacement,
                } => Some((*source, *replacement)),
                _ => None,
            });
        let deleted_assets = if let Some((source, replacement)) = linked_source {
            workspace_ops::plan_linked_deletion_assets(
                &store,
                source,
                replacement,
                &parsed_deletes,
            )?
        } else {
            None
        };
        let _ = crate::folder::resolve_catalog_conflicts_in_doc(
            &mut store,
            &catalog_doc,
            &mut catalog,
        )?;
        let catalog_version = catalog_doc.document.oplog_vv();
        let mut claims = catalog.all_claims();
        let mut deleted_entries = Vec::new();
        let mut moved_disk_paths: Vec<(String, WorkspacePath)> = Vec::new();
        let mut pending_delete_primaries: Vec<CatalogEntry> = Vec::new();
        for path in &parsed_deletes {
            let key = path.comparison_key();
            if let Some(matches) = claims.remove(&key) {
                let mut iter = matches.into_iter();
                if let Some(primary) = iter.next() {
                    pending_delete_primaries.push(primary);
                }
                for extra in iter {
                    let old_room = format!("note/{}", extra.document);
                    catalog.delete(&catalog_doc.document, extra.document)?;
                    catalog.record_delete(extra.document);
                    deleted_entries.push((old_room, extra.path));
                }
            }
        }
        // Pair deleted primary notes with newly created writes in the same batch so
        // `Catalog::move_path` preserves UUID, prose history, `created_at_ms`, `created_by`,
        // and sibling `plugin/<note_uuid>` sidecar data atomically in place.
        let mut matched_moves: HashMap<String, workspace_ops::DeletedNoteMoveCandidate> =
            HashMap::new();
        if !pending_delete_primaries.is_empty() {
            let mut seen_new_keys = HashSet::new();
            let mut new_writes: Vec<(WorkspacePath, String)> = Vec::new();
            for (path, markdown) in &parsed_notes {
                let key = path.comparison_key();
                if !claims.contains_key(&key) && seen_new_keys.insert(key) {
                    let content_hash = blake3::hash(markdown.as_bytes()).to_hex().to_string();
                    new_writes.push((path.clone(), content_hash));
                }
            }
            if !new_writes.is_empty() {
                let candidates: Vec<workspace_ops::DeletedNoteMoveCandidate> =
                    pending_delete_primaries
                        .iter()
                        .map(|entry| {
                            let old_room = format!("note/{}", entry.document);
                            let content_hash = store
                                .load(&old_room)
                                .ok()
                                .map(|cp| {
                                    let text = cp.document.get_text("content").to_string();
                                    blake3::hash(text.as_bytes()).to_hex().to_string()
                                })
                                .unwrap_or_default();
                            workspace_ops::DeletedNoteMoveCandidate {
                                document: entry.document,
                                path: entry.path.clone(),
                                content_hash,
                            }
                        })
                        .collect();
                matched_moves = workspace_ops::match_implicit_note_moves(&candidates, &new_writes);
            }
        }
        let matched_doc_ids: HashSet<Uuid> =
            matched_moves.values().map(|cand| cand.document).collect();
        for entry in pending_delete_primaries {
            if !matched_doc_ids.contains(&entry.document) {
                let old_room = format!("note/{}", entry.document);
                catalog.delete(&catalog_doc.document, entry.document)?;
                catalog.record_delete(entry.document);
                deleted_entries.push((old_room, entry.path));
            }
        }
        for (path, _) in &parsed_notes {
            let key = path.comparison_key();
            if let Some(cand) = matched_moves.remove(&key) {
                if cand.path != *path {
                    catalog.move_path(
                        &catalog_doc.document,
                        cand.document,
                        path,
                        commit_message,
                    )?;
                    catalog.record_move(cand.document, path.clone());
                    moved_disk_paths.push((format!("note/{}", cand.document), cand.path));
                }
                claims.entry(key).or_default().push(CatalogEntry {
                    document: cand.document,
                    path: path.clone(),
                });
            }
        }
        let mut changed = Vec::with_capacity(parsed_notes.len());
        let mut edited_for_checked_sync: Vec<(WorkspacePath, Option<String>, String)> =
            Vec::with_capacity(parsed_notes.len());
        let now_ms = unix_timestamp_ms();
        for (path, markdown) in parsed_notes {
            let key = path.comparison_key();
            let existing = claims
                .get(&key)
                .and_then(|matches| matches.first())
                .cloned();
            let id = if let Some(entry) = existing {
                if entry.path == path {
                    entry.document
                } else {
                    // Case-only rename without an explicit delete entry: update path in place
                    // so UUID, history, `created_by`, and `plugin/<note_uuid>` survive.
                    catalog.move_path(
                        &catalog_doc.document,
                        entry.document,
                        &path,
                        commit_message,
                    )?;
                    catalog.record_move(entry.document, path.clone());
                    if let Some(group) = claims.get_mut(&key) {
                        for item in group.iter_mut() {
                            if item.document == entry.document {
                                item.path = path.clone();
                            }
                        }
                    }
                    moved_disk_paths.push((format!("note/{}", entry.document), entry.path));
                    entry.document
                }
            } else {
                let id = Uuid::new_v4();
                catalog.insert(&catalog_doc.document, id, &path)?;
                catalog.record_insert(id, path.clone());
                claims.entry(key).or_default().push(CatalogEntry {
                    document: id,
                    path: path.clone(),
                });
                id
            };
            let room = format!("note/{id}");
            let checkpoint = store.load(&room)?;
            let before_markdown = (!checkpoint.document.oplog_vv().is_empty())
                .then(|| checkpoint.document.get_text("content").to_string());
            if checkpoint.document.oplog_vv().is_empty() {
                // Even an empty note needs a CRDT operation to transfer its existence.
                let note_map = checkpoint.document.get_map("note");
                note_map.insert("created", true)?;
                note_map.insert("created_at_ms", now_ms)?;
                let creator_npub = crate::group_mobile::load_store_nostr_keypair(&store)
                    .map(|k| k.npub())
                    .or_else(|| {
                        GroupMobile::people(&store).ok().flatten().and_then(|p| {
                            p.npub_for_endpoint(&self.peer.endpoint_id())
                                .map(str::to_owned)
                        })
                    });
                if let Some(npub) = creator_npub {
                    note_map.insert("created_by", npub)?;
                }
            }
            checkpoint
                .document
                .get_map("note")
                .insert("updated_at_ms", now_ms)?;
            checkpoint
                .document
                .get_text("content")
                .update(markdown, Default::default())
                .context("update Markdown")?;
            if let Some(message) = commit_message {
                checkpoint.document.set_next_commit_message(message);
            }
            checkpoint.document.commit();
            let is_draft = catalog.is_draft(id);
            if !is_draft {
                edited_for_checked_sync.push((path.clone(), before_markdown, markdown.to_owned()));
            }
            changed.push((room, path, checkpoint, is_draft));
        }
        let mut writes: Vec<_> = changed
            .iter()
            .map(|(room, _, checkpoint, _)| (room.as_str(), checkpoint))
            .collect();
        if catalog_doc.document.oplog_vv() != catalog_version {
            writes.push((CATALOG_ROOM, &catalog_doc));
        }
        if let Some(assets) = &deleted_assets {
            writes.push((ASSETS_ROOM, &assets.checkpoint));
        }
        if writes.is_empty() {
            return Ok((outcome, Vec::new()));
        }
        let mut extra_reconciled: Vec<PeerNoteWrite> = Vec::new();
        if own_scope.is_unrestricted()
            && linked_source.is_some()
            && let Some(folder) = &self.folder
        {
            let (room, path, checkpoint, _) = changed.first().context("missing linked write")?;
            FolderProjection::new(&mut store, folder)
                .commit_editor_note(room, path, checkpoint, &writes)?;
        } else {
            store.save_all(&writes)?;
            if own_scope.is_unrestricted()
                && let Some(folder) = &self.folder
            {
                let mut projection = FolderProjection::new(&mut store, folder);
                if !deleted_entries.is_empty() {
                    for (room, entry_path) in &deleted_entries {
                        if !claims.contains_key(&entry_path.comparison_key()) {
                            projection.remove_deleted_note(room, entry_path)?;
                        }
                    }
                }
                for (room, old_path) in &moved_disk_paths {
                    projection.remove_deleted_note(room, old_path)?;
                }
                for (room, path, checkpoint, is_draft) in &changed {
                    if *is_draft {
                        continue;
                    }
                    let conflict_count = claims.get(&path.comparison_key()).map_or(0, |entries| {
                        entries
                            .iter()
                            .filter(|entry| !catalog.is_draft(entry.document))
                            .count()
                    });
                    ensure!(conflict_count == 1, "conflicting workspace paths");
                    if let Some(reconciled) = projection
                        .project_or_reconcile_room_at_path_no_checked_sync(room, path, checkpoint)?
                    {
                        if let Some(entry) = edited_for_checked_sync
                            .iter_mut()
                            .find(|(p, _, _)| p == path)
                        {
                            entry.2 = reconciled.clone();
                        }
                        extra_reconciled.push(PeerNoteWrite {
                            path: path.as_str().to_owned(),
                            markdown: reconciled,
                        });
                    }
                }
            }
        }
        if linked_source.is_some() {
            if let Some(assets) = deleted_assets {
                assets.remove_materialized(&store, self.folder.as_deref());
            }
            if let Some(folder) = &self.folder {
                let mut projection = FolderProjection::new(&mut store, folder);
                for (room, path) in deleted_entries {
                    let _ = projection.remove_deleted_note(&room, &path);
                }
            }
            let _ = workspace_ops::reconcile_deleted_layout_paths(
                &mut store,
                self.folder.as_deref(),
                deletes,
            );
            return Ok((outcome, Vec::new()));
        }
        let mut planned = crate::workspace_ops::plan_checked_sync_updates(
            &mut store,
            &edited_for_checked_sync,
            &std::collections::BTreeMap::new(),
        )?;
        if !own_scope.is_unrestricted() && !planned.is_empty() {
            let catalog = store.file_catalog()?;
            planned.retain(|(p, _)| own_scope.matches_workspace_path(p, catalog.resolver()));
        }
        let applied = crate::workspace_ops::apply_checked_sync_updates(
            &mut store,
            self.folder
                .as_deref()
                .filter(|_| own_scope.is_unrestricted()),
            &planned,
        )?;
        let mut updated_backlinks = extra_reconciled;
        for (p, md) in applied {
            updated_backlinks.push(PeerNoteWrite {
                path: p.as_str().to_owned(),
                markdown: md,
            });
        }
        Ok((outcome, updated_backlinks))
    }
    pub(crate) fn pairing_group_preview(&self) -> Result<Option<group::Group>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("store unavailable"))?;
        crate::pairing::read_pairing_group_preview(&store, self.peer.endpoint_id())
    }

    pub(crate) fn validate_pairing_commit_ready(&self) -> Result<()> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("store unavailable"))?;
        group::validate_linked_device_issuer(&store, self.peer.endpoint_id())
    }

    pub(crate) fn revoke_linked_device_endpoint(&self, endpoint: iroh::EndpointId) -> Result<bool> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("store unavailable"))?;
        let removed =
            group::revoke_device_peers(&mut store, self.peer.endpoint_id(), None, Some(endpoint))?;
        drop(store);
        if removed {
            self.peer.nudge_sync();
        }
        Ok(removed)
    }

    pub(crate) fn commit_linked_device_peer(
        &self,
        device_id: Uuid,
        device_name: &str,
        device_class: Option<&str>,
        path_scope: &PathScope,
        local_fixture: bool,
    ) -> Result<crate::pairing::PairedGroupBundle> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("store unavailable"))?;
        let local_route = if local_fixture {
            self.peer.local_route(&store)?
        } else {
            None
        };
        let (group, key, people_snapshot) = group::commit_linked_device_peer(
            &mut store,
            self.peer.endpoint_id(),
            device_id,
            device_name,
            device_class,
            path_scope,
        )?;
        drop(store);
        self.peer.nudge_sync();
        Ok(crate::pairing::PairedGroupBundle {
            group_id: group.id,
            group_name: group.name,
            secret_key: key.to_bytes(),
            people_snapshot,
            local_route,
            is_active: true,
        })
    }
}

fn editor_note_entry(
    store: &CheckpointStore,
    path: &WorkspacePath,
    own_scope: &PathScope,
) -> Result<(CatalogEntry, bool)> {
    let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
    editor_note_entry_in_catalog(store, &catalog, path, own_scope)
}

fn editor_note_entry_in_catalog(
    store: &CheckpointStore,
    catalog: &Catalog,
    path: &WorkspacePath,
    own_scope: &PathScope,
) -> Result<(CatalogEntry, bool)> {
    let all_entries: Vec<CatalogEntry> = catalog.all_entries().collect();
    let matching: Vec<&CatalogEntry> = all_entries
        .iter()
        .filter(|entry| entry.path.comparison_key() == path.comparison_key())
        .collect();
    let entry = (*matching.first().context("note no longer exists")?).clone();
    let is_draft = catalog.is_draft(entry.document);
    // Allow a published note to win cleanly even if a remote draft temporarily collides on path;
    // reject only when two entries of the same draft/published class collide or casing differs.
    let same_class_collision = matching
        .iter()
        .skip(1)
        .any(|other| catalog.is_draft(other.document) == is_draft);
    ensure!(
        entry.path == *path && !same_class_collision,
        "note path changed"
    );
    if !own_scope.is_unrestricted() {
        let published_paths: Vec<WorkspacePath> = catalog.entries().map(|item| item.path).collect();
        let resolver = PathResolver::new(&published_paths);
        ensure!(
            own_scope.matches_workspace_path(&entry.path, &resolver),
            "note path outside peer path scope"
        );
    }
    ensure!(
        store.contains(&format!("note/{}", entry.document))?,
        "note room is missing"
    );
    Ok((entry, is_draft))
}

fn editor_note_snapshot(note_id: Uuid, doc: &loro::LoroDoc) -> PeerNoteEditSnapshot {
    PeerNoteEditSnapshot {
        base: Arc::new(PeerNoteEditBase {
            note_id,
            version: doc.oplog_vv(),
        }),
        markdown: crate::workspace::read_note_content(doc),
    }
}

fn collect_linked_devices(
    store: &CheckpointStore,
    own_endpoint: iroh::EndpointId,
) -> Result<Vec<PeerDevice>> {
    let Some(roster) = GroupMobile::people(store)? else {
        return Ok(Vec::new());
    };
    let Some(current_person) = roster.peers.get(&own_endpoint).and_then(|peer| peer.person) else {
        return Ok(Vec::new());
    };
    let devices = roster
        .peers
        .values()
        .filter(|peer| peer.person == Some(current_person) && roster.is_active_peer(&peer.endpoint))
        .map(|peer| PeerDevice {
            endpoint: peer.endpoint.to_string(),
            device_id: peer.device_id.map(|id| id.to_string()),
            device_name: peer.device_name.clone(),
            device_class: peer.device_class.clone(),
            is_current_endpoint: peer.endpoint == own_endpoint,
        })
        .collect();
    Ok(devices)
}

fn endpoint_id_from_store(store: &CheckpointStore) -> Result<Option<iroh::EndpointId>> {
    let Some(bytes) = store.setting("endpoint_key")? else {
        return Ok(None);
    };
    let arr: [u8; 32] = bytes
        .try_into()
        .map_err(|_| anyhow::anyhow!("invalid endpoint key"))?;
    Ok(Some(iroh::SecretKey::from_bytes(&arr).public()))
}

#[uniffi::export]
pub fn linked_devices_at_state_path(state_path: String) -> Result<Vec<PeerDevice>, WorkspaceError> {
    let store = CheckpointStore::open(Path::new(&state_path)).map_err(|_| WorkspaceError::Open)?;
    let Some(own) = endpoint_id_from_store(&store).map_err(|_| WorkspaceError::Read)? else {
        return Ok(Vec::new());
    };
    collect_linked_devices(&store, own).map_err(|_| WorkspaceError::Read)
}

#[uniffi::export]
pub fn remove_device_at_state_path(
    state_path: String,
    device_id: Option<String>,
    endpoint: Option<String>,
) -> Result<bool, WorkspaceError> {
    let parsed_id = device_id
        .as_deref()
        .map(Uuid::parse_str)
        .transpose()
        .map_err(|_| WorkspaceError::Save)?;
    let parsed_ep = endpoint
        .as_deref()
        .map(str::parse::<iroh::EndpointId>)
        .transpose()
        .map_err(|_| WorkspaceError::Save)?;
    let mut store =
        CheckpointStore::open(Path::new(&state_path)).map_err(|_| WorkspaceError::Open)?;
    let Some(own) = endpoint_id_from_store(&store).map_err(|_| WorkspaceError::Read)? else {
        return Ok(false);
    };
    let removed = group::revoke_device_peers(&mut store, own, parsed_id, parsed_ep)
        .map_err(|_| WorkspaceError::Save)?;
    if removed {
        drop(store);
        crate::group_mobile::spawn_or_run_people_propagation(Path::new(&state_path).to_path_buf());
    }
    Ok(removed)
}

fn unix_timestamp_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
mod presence_lock_free_tests {
    use super::*;

    #[test]
    fn presence_open_note_and_preview_ack_never_lock_checkpoint_store() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let notes = Arc::new(LocalNotes::open(
            temp.path()
                .join("notes.sqlite")
                .to_string_lossy()
                .into_owned(),
        )?);
        notes.save_note("home.md".into(), "# Home\nHello world\n".into())?;
        let note = notes
            .notes()?
            .into_iter()
            .find(|n| n.path == "home.md")
            .context("missing home.md")?;
        let note_id = note.note_id;
        let room = crate::workspace::note_room(Uuid::parse_str(&note_id)?);

        // Hold the CheckpointStore mutex across all presence calls so any attempt
        // to acquire `self.store` from `set_open_note` or `acknowledge_edit_preview`
        // would block and fail the bounded timeout below.
        let _store_guard = notes.store.lock().unwrap();

        let (done_tx, done_rx) = std::sync::mpsc::channel();
        let notes_for_thread = Arc::clone(&notes);
        let note_id_for_thread = note_id.clone();
        let room_for_thread = room.clone();
        let handle = std::thread::spawn(move || {
            notes_for_thread.set_open_note(
                Some(note_id_for_thread.clone()),
                "Alex".into(),
                true,
                Some(1),
                Some(4),
            );
            let preview = notes_for_thread
                .peer
                .presence
                .publish_external_selection(
                    room_for_thread.clone(),
                    "mosaico".into(),
                    "agent-1".into(),
                    "Agent".into(),
                    PresenceActivity::Editing,
                    Duration::from_secs(30),
                    vec![crate::presence::EditTarget {
                        start: 0,
                        end: 5,
                        inserted: 2,
                    }],
                )
                .expect("publish external selection");
            assert!(preview.observed);

            notes_for_thread.acknowledge_edit_preview(
                note_id_for_thread.clone(),
                "# Home\nHello world\n".into(),
            );
            assert!(
                notes_for_thread
                    .peer
                    .presence
                    .preview_ready(&preview, "# Home\nHello world\n")
            );

            // Invalid note_ids are safe no-ops / clears without locking store.
            notes_for_thread.acknowledge_edit_preview("not-a-uuid".into(), "ignored".into());
            notes_for_thread.set_open_note(
                Some("not-a-uuid".into()),
                "Alex".into(),
                false,
                None,
                None,
            );
            let _ = done_tx.send(());
        });

        done_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("presence calls must not wait on CheckpointStore mutex");
        handle.join().expect("presence test thread panicked");
        Ok(())
    }
}

package io.f7z.spiti.state

import io.f7z.spiti.domain.markdown.ParsedPropertyValue
import io.f7z.spiti.domain.markdown.PropertySchema
import io.f7z.spiti.domain.markdown.PropertyRegistry
import io.f7z.spiti.domain.markdown.PropertyType
import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.domain.invites.ParsedSpitiLink
import io.f7z.spiti.domain.markdown.MarkdownBlocks
import io.f7z.spiti.domain.markdown.ChecklistSegment
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.PathPinnedCommands
import io.f7z.spiti.domain.views.PinnedCommandPathIdentity
import io.f7z.spiti.domain.views.ResolvedPinnedCommand
import io.f7z.spiti.domain.views.AppearanceSettings
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.views.LocalSettingsDocument
import io.f7z.spiti.domain.views.LocalSettingsStore
import io.f7z.spiti.domain.views.QuickOpenHistoryEntry
import io.f7z.spiti.domain.views.QuickOpenHistoryStore
import io.f7z.spiti.domain.views.QuickOpenItem
import io.f7z.spiti.domain.workspace.WorkspaceItemMetadata
import io.f7z.spiti.domain.workspace.NotePresenceSummary
import io.f7z.spiti.domain.views.QuickOpenRanker
import io.f7z.spiti.domain.views.RecentSearchEntry
import io.f7z.spiti.domain.views.RecentSearchesStore
import io.f7z.spiti.domain.views.WorkspaceLayoutDefaults
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.domain.views.ResolvedViewEvaluation
import io.f7z.spiti.domain.views.ViewDocument
import io.f7z.spiti.domain.views.ViewEvalOptions
import io.f7z.spiti.domain.views.ViewEvaluationResult
import io.f7z.spiti.domain.views.ViewResolution
import io.f7z.spiti.domain.views.ViewStickyRetention
import io.f7z.spiti.peer.ViewEngineBridge
import io.f7z.spiti.domain.views.ViewSidebarSummary
import io.f7z.spiti.domain.views.SettingsNode
import io.f7z.spiti.domain.views.SettingsPathTarget
import io.f7z.spiti.domain.views.SortSpec
import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.NoteChangeEntry
import io.f7z.spiti.domain.workspace.PathMetadataField
import io.f7z.spiti.domain.workspace.PathMetadataSource
import io.f7z.spiti.domain.workspace.PathMetadataStore
import io.f7z.spiti.domain.workspace.PathMetadataValue
import io.f7z.spiti.domain.workspace.PresenceInput
import io.f7z.spiti.domain.workspace.SeenChangeStore
import io.f7z.spiti.domain.workspace.SeenNoteFingerprint
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.domain.workspace.WorkspaceSidebarNode
import io.f7z.spiti.domain.workspace.WorkspaceSidebarTree
import io.f7z.spiti.ui.editor.PromotedSubNoteResult
import io.f7z.spiti.ui.editor.mapPeerNoteChanges
import io.f7z.spiti.peer.DeviceIdentity
import io.f7z.spiti.peer.DevicePairingClient
import io.f7z.spiti.peer.GroupRegistry
import io.f7z.spiti.peer.JoinedGroupEntry
import io.f7z.spiti.peer.LocalStorageLayout
import io.f7z.spiti.peer.UserProfile
import io.f7z.spiti.peer.WorkspaceSyncCoordinator
import io.f7z.spiti.peer.notesPeerRevisionFlow
import io.f7z.spiti.extensionpoints.PluginComputedPropertyKind
import io.f7z.spiti.extensionpoints.PluginGroupMember
import io.f7z.spiti.extensionpoints.PluginNoteMetadataField
import io.f7z.spiti.extensionpoints.SpitiLocalStore
import io.f7z.spiti.extensions.PluginHostStoreAdapter
import io.f7z.spiti.extensions.SpitiExtensionHost
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import uniffi.notes_peer.PropertyProvider
import uniffi.notes_peer.logicalParentPath
import uniffi.notes_peer.isExplicitRelativePath
import uniffi.notes_peer.bindRelativeLogicalPath
import uniffi.notes_peer.DevicePairingHost
import uniffi.notes_peer.FfiPluginNoteProperty
import uniffi.notes_peer.FfiPluginPropertyDescriptor
import uniffi.notes_peer.FfiPluginSyncDelta
import uniffi.notes_peer.LocalNotes
import uniffi.notes_peer.LogicalPathResolver
import uniffi.notes_peer.PeerAssetMeta
import uniffi.notes_peer.PeerAttachmentKind
import uniffi.notes_peer.PeerDevice
import uniffi.notes_peer.PeerNote
import uniffi.notes_peer.PeerFileVisibility
import uniffi.notes_peer.propertyTypeToWire
import io.f7z.spiti.domain.workspace.ObservedProperty
import uniffi.notes_peer.PeerNoteWrite
import uniffi.notes_peer.PeerPresence
import uniffi.notes_peer.PeerRoster
import uniffi.notes_peer.PeerSyncPhase
import uniffi.notes_peer.PeerSyncSnapshot
import uniffi.notes_peer.WorkspaceException
import uniffi.notes_peer.WorkspaceLayoutRecord
import uniffi.notes_peer.availableNoteStoragePath
import uniffi.notes_peer.classifyAttachmentKind
import uniffi.notes_peer.formatMarkdownDestination
import uniffi.notes_peer.hashFileBlake3
import uniffi.notes_peer.inspectInvite
import uniffi.notes_peer.logicalPathAncestors
import uniffi.notes_peer.normalizeAssetPath
import uniffi.notes_peer.normalizeNotePath
import uniffi.notes_peer.proposeAssetPath
import uniffi.notes_peer.suggestedNoteSlug
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

enum class SyncStatus(val label: String) {
    LOCAL_ONLY("Offline"),
    WAITING("Connecting"),
    SYNCING("Syncing"),
    SYNCED("Synced"),
    APPROVAL_REQUIRED("Removed"),
}

sealed interface WorkspaceDestination {
    data object Home : WorkspaceDestination
    data class Draft(
        val draft: NewNoteDraft,
        val persistedPath: String? = null,
        val acknowledgedSource: String? = null,
    ) : WorkspaceDestination
    data class Note(
        val path: String,
        val startInEditing: Boolean = false,
    ) : WorkspaceDestination
    data class PluginPath(
        val logicalPath: String,
    ) : WorkspaceDestination

    val activeNotePath: String?
        get() = when (this) {
            Home -> null
            is Note -> path
            is Draft -> persistedPath
            is PluginPath -> null
        }
}

sealed interface ExternalLinkPrompt {
    data class ConfirmJoin(val token: String, val groupName: String) : ExternalLinkPrompt
    data class ConfirmSwitch(val entry: JoinedGroupEntry) : ExternalLinkPrompt
}

data class LinkedDeviceSummary(
    val key: DeviceKey,
    val displayName: String,
    val deviceClass: String?,
    val isCurrentDevice: Boolean,
    val groupIds: List<String>,
) {
    sealed interface DeviceKey {
        data class DeviceId(val id: String) : DeviceKey
        data class LegacyEndpoint(val endpoint: String) : DeviceKey
    }

    val id: String
        get() = when (key) {
            is DeviceKey.DeviceId -> "id:${key.id}"
            is DeviceKey.LegacyEndpoint -> "ep:${key.endpoint}"
        }

    val groupCountLabel: String
        get() = if (groupIds.size == 1) "1 group" else "${groupIds.size} groups"
}

data class PairingHostSession(
    val host: DevicePairingHost,
    val pairingUrl: String,
)

data class EditorSaveIssue(val markdown: String, val message: String)

data class LivePluginProperties(
    val availableKeys: Set<String>,
    val rows: Map<String, Map<String, ObservedProperty>>,
)

data class WorkspaceUiState(
    val isInitialized: Boolean = false,
    val isBusy: Boolean = false,
    val joinedGroups: List<JoinedGroupEntry> = emptyList(),
    val groupMemberCounts: Map<String, Int> = emptyMap(),
    val activeGroupId: String? = null,
    val activeGroupName: String = "",
    val deviceIdentity: DeviceIdentity? = null,
    val displayName: String = "",
    val avatarBytes: ByteArray? = null,
    val roster: HouseholdRoster? = null,
    val syncStatus: SyncStatus = SyncStatus.WAITING,
    val syncSnapshot: PeerSyncSnapshot? = null,
    val collaborators: List<PresenceInput> = emptyList(),
    val groupPresenceByPath: Map<String, NotePresenceSummary> = emptyMap(),
    val notesMap: Map<String, String> = emptyMap(),
    val createdAtByPath: Map<String, Long> = emptyMap(),
    val updatedAtByPath: Map<String, Long> = emptyMap(),
    val pathMetadata: PathMetadataStore = PathMetadataStore(),
    val unseenPaths: Set<String> = emptySet(),
    val hasUnseenContacts: Boolean = false,
    val autoHidePropertyKeys: List<String> = WorkspaceStore.DEFAULT_AUTO_HIDE_KEYS,
    val sharedPathSettings: Map<String, SettingsNode> = emptyMap(),
    val localSettings: LocalSettingsDocument = LocalSettingsDocument(),
    val fileViews: Map<String, WorkspaceView> = emptyMap(),
    val pinnedPaths: List<String> = emptyList(),
    val index: WorkspaceIndex = WorkspaceIndex(emptyList(), emptyList(), emptyList()),
    val checkpointIndex: WorkspaceIndex? = null,
    val livePluginProperties: Map<String, LivePluginProperties> = emptyMap(),
    val pluginOwnedPropertyDescriptors: List<FfiPluginPropertyDescriptor> = emptyList(),
    val sidebarTree: List<WorkspaceSidebarNode> = emptyList(),
    val viewSummaries: List<ViewSidebarSummary> = emptyList(),
    val pinnedItems: List<WorkspaceEntrySummary> = emptyList(),
    val linkedDevices: List<LinkedDeviceSummary> = emptyList(),
    val destination: WorkspaceDestination = WorkspaceDestination.Home,
    val isEditingNote: Boolean = false,
    val editorSaveIssue: EditorSaveIssue? = null,
    val editorGeneration: Int = 0,
    val errorMessage: String? = null,
    val statusBanner: String? = null,
    val externalPrompt: ExternalLinkPrompt? = null,
    val assetRevision: Int = 0,
) {
    val needsOnboarding: Boolean
        get() = isInitialized && activeGroupId == null

    val resolvedDisplayName: String
        get() {
            val local = displayName.trim()
            if (local.isNotEmpty()) return local
            val rosterName = roster?.currentMember?.name?.trim().orEmpty()
            return rosterName.ifEmpty { "Household Member" }
        }

    val resolvedGroupTitle: String
        get() {
            val active = activeGroupName.trim()
            if (active.isNotEmpty()) return active
            val entryName = joinedGroups.firstOrNull { it.id == activeGroupId }?.name?.trim().orEmpty()
            return entryName.ifEmpty { "Spiti+" }
        }

    val canIssueInvite: Boolean
        get() = syncStatus != SyncStatus.APPROVAL_REQUIRED && roster?.currentMember != null

    val canMutateGroupSettings: Boolean
        get() = activeGroupId != null && syncStatus != SyncStatus.APPROVAL_REQUIRED

    val allViews: List<WorkspaceView>
        get() = fileViews.values.filter { index.entry(it.id)?.isDiscoveryAdmitted == true }

    fun isPinned(path: String): Boolean = pinnedPaths.any { it.equals(path, ignoreCase = true) }

    fun readOnlyMetadataFields(path: String): List<PathMetadataField> {
        val base = pathMetadata.readOnlyFields(path)
        val persistedDescriptors = pluginOwnedPropertyDescriptors.filter { !it.liveOnly }
        if (persistedDescriptors.isEmpty()) return base
        val row = index.resolvedPropertiesByPath[path] ?: return base
        val seenKeys = base.mapTo(HashSet()) { PropertySchema.canonicalPropertyKey(it.key) }
        val extras = ArrayList<PathMetadataField>()
        for (descriptor in persistedDescriptors) {
            val canonical = PropertySchema.canonicalPropertyKey(descriptor.key)
            if (canonical.isEmpty()) continue
            val obs = row[canonical]?.takeIf { it.isPlugin } ?: continue
            val trimmed = obs.raw.trim()
            if (trimmed.isEmpty() || !seenKeys.add(canonical)) continue
            extras.add(
                PathMetadataField(
                    key = descriptor.key,
                    label = descriptor.label.ifBlank { descriptor.key },
                    value = PathMetadataValue.Text(trimmed),
                    isReadOnly = true,
                    source = PathMetadataSource.Plugin(descriptor.pluginId),
                )
            )
        }
        return if (extras.isEmpty()) base else base + extras
    }

    fun viewDefinition(path: String, fromSourcePath: String = ""): WorkspaceView? =
        index.notePaths.existingDocumentReference(path, fromSourcePath)?.let(::viewDefinitionForStorage)

    fun viewDefinitionForStorage(storagePath: String): WorkspaceView? =
        fileViews[storagePath.lowercase(Locale.ROOT)]

    fun resolvedAppearance(forNotePath: String? = destination.activeNotePath): AppearanceSettings {
        val scope = forNotePath?.let { LayeredSettingsResolver.scopePath(it) } ?: "/"
        return LayeredSettingsResolver.resolveAppearance(
            path = scope,
            local = localSettings,
            shared = sharedPathSettings,
        ).effective
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is WorkspaceUiState) return false
        return isInitialized == other.isInitialized &&
            isBusy == other.isBusy &&
            joinedGroups == other.joinedGroups &&
            groupMemberCounts == other.groupMemberCounts &&
            activeGroupId == other.activeGroupId &&
            activeGroupName == other.activeGroupName &&
            deviceIdentity == other.deviceIdentity &&
            displayName == other.displayName &&
            (avatarBytes contentEquals other.avatarBytes) &&
            roster == other.roster &&
            syncStatus == other.syncStatus &&
            syncSnapshot == other.syncSnapshot &&
            collaborators == other.collaborators &&
            notesMap == other.notesMap &&
            createdAtByPath == other.createdAtByPath &&
            updatedAtByPath == other.updatedAtByPath &&
            pathMetadata == other.pathMetadata &&
            unseenPaths == other.unseenPaths &&
            hasUnseenContacts == other.hasUnseenContacts &&
            autoHidePropertyKeys == other.autoHidePropertyKeys &&
            sharedPathSettings == other.sharedPathSettings &&
            localSettings == other.localSettings &&
            fileViews == other.fileViews &&
            pinnedPaths == other.pinnedPaths &&
            index == other.index &&
            pluginOwnedPropertyDescriptors == other.pluginOwnedPropertyDescriptors &&
            sidebarTree == other.sidebarTree &&
            viewSummaries == other.viewSummaries &&
            pinnedItems == other.pinnedItems &&
            linkedDevices == other.linkedDevices &&
            destination == other.destination &&
            isEditingNote == other.isEditingNote &&
            editorSaveIssue == other.editorSaveIssue &&
            editorGeneration == other.editorGeneration &&
            errorMessage == other.errorMessage &&
            statusBanner == other.statusBanner &&
            externalPrompt == other.externalPrompt &&
            assetRevision == other.assetRevision
    }

    override fun hashCode(): Int {
        var result = isInitialized.hashCode()
        result = 31 * result + isBusy.hashCode()
        result = 31 * result + (activeGroupId?.hashCode() ?: 0)
        result = 31 * result + activeGroupName.hashCode()
        result = 31 * result + displayName.hashCode()
        result = 31 * result + (avatarBytes?.contentHashCode() ?: 0)
        result = 31 * result + syncStatus.hashCode()
        result = 31 * result + notesMap.hashCode()
        result = 31 * result + unseenPaths.hashCode()
        result = 31 * result + destination.hashCode()
        result = 31 * result + isEditingNote.hashCode()
        result = 31 * result + assetRevision
        return result
    }
}

class WorkspaceStore(
    private val context: Context,
    private val storageLayout: LocalStorageLayout,
    private val onGroupRemoved: suspend (String) -> Unit = {},
) : DefaultLifecycleObserver {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val storeMutex = Mutex()
    private var indexCache = WorkspaceIndex.PageCache()

    val localStore: SpitiLocalStore = SpitiLocalStore.forContext(context)
    val pluginHost: SpitiExtensionHost = SpitiExtensionHost(localStore = localStore, scope = scope)

    private val _uiState = MutableStateFlow(WorkspaceUiState())
    val uiState: StateFlow<WorkspaceUiState> = _uiState.asStateFlow()

    private data class EditorNote(val groupId: String, val identity: String)
    private data class EditorDraft(val note: EditorNote, val base: String, val markdown: String)
    private data class WarmGroup(
        val notes: LocalNotes,
        val coordinator: WorkspaceSyncCoordinator,
        val snapshot: WorkspaceUiState?,
        val indexCache: WorkspaceIndex.PageCache,
    )

    private val warmGroups = LinkedHashMap<String, WarmGroup>()
    private var prewarmJob: Job? = null
    private val navigationBack = ArrayDeque<WorkspaceDestination>()
    private val navigationForward = ArrayDeque<WorkspaceDestination>()
    private var editorDraft: EditorDraft? = null
    private var acknowledgedEditorDraft: EditorDraft? = null
    private var draftAutosave: Job? = null
    private var editedSinceSave: EditorNote? = null

    @Volatile
    var localFixture: Boolean = false
        private set

    @Volatile
    private var activeNotes: LocalNotes? = null
    private var activeCoordinator: WorkspaceSyncCoordinator? = null
    private var activeGroupDir: String? = null
    private var snapshotCollectJob: Job? = null
    private var collaboratorCollectJob: Job? = null
    private var commitObserverJob: Job? = null
    private var seenChangeStore: SeenChangeStore? = null
    private var recentSearchesStore: RecentSearchesStore? = null
    private var quickOpenHistoryStore: QuickOpenHistoryStore? = null
    private var localSettingsStore: LocalSettingsStore = LocalSettingsStore(storageLayout.rootDir)
    private var latestFingerprints: Map<String, SeenNoteFingerprint> = emptyMap()
    private var noteIdsByLowerPath: Map<String, String> = emptyMap()
    private val assetMetasByLowerPath = ConcurrentHashMap<String, PeerAssetMeta>()
    private val localAssetPathsByLower = ConcurrentHashMap<String, String>()
    private val folderIconsByDir = ConcurrentHashMap<String, String>()
    @Volatile
    private var cachedResolverKey: Pair<Set<String>, Int>? = null
    @Volatile
    private var cachedResolver: LogicalPathResolver? = null
    private var isForeground: Boolean = false
    private var openPathForPresence: String? = null
    private var editingForPresence: Boolean = false

    init {
        pluginHost.attach(
            object : PluginHostStoreAdapter {
                override val activePeer: LocalNotes? get() = activeNotes
                override val activeGroupId: String? get() = _uiState.value.activeGroupId
                override val selectedLogicalPath: String?
                    get() = when (val d = _uiState.value.destination) {
                        is WorkspaceDestination.PluginPath -> d.logicalPath
                        else -> d.activeNotePath?.let { storagePath ->
                            runCatching { currentPathResolver().logicalPathForStorage(storagePath) }.getOrNull()
                        }
                    }
                override val currentUserName: String
                    get() = _uiState.value.resolvedDisplayName
                override val groupMembers: List<PluginGroupMember>
                    get() = _uiState.value.roster?.members.orEmpty().map {
                        PluginGroupMember(
                            id = it.id.lowercase(Locale.ROOT),
                            name = it.name,
                            detail = it.detail,
                            active = it.active,
                            hidden = it.hidden,
                        )
                    }

                override fun pathExists(logicalPath: String): Boolean {
                    val normalized = if (logicalPath.startsWith("/")) logicalPath else "/$logicalPath"
                    val resolvedStorage = runCatching {
                        currentPathResolver().resolveLogicalNotePath(normalized)
                    }.getOrNull()
                    if (resolvedStorage != null && _uiState.value.notesMap.containsKey(resolvedStorage)) {
                        return true
                    }
                    val dirPrefix = normalized.removePrefix("/").lowercase(Locale.ROOT) + "/"
                    return _uiState.value.notesMap.keys.any {
                        it.lowercase(Locale.ROOT).startsWith(dirPrefix)
                    }
                }

                override fun noteProperties(logicalPath: String): Map<String, String> {
                    val storagePath = runCatching {
                        currentPathResolver().resolveLogicalNotePath(logicalPath)
                    }.getOrNull() ?: return emptyMap()
                    val state = _uiState.value
                    val rows = WorkspaceItemMetadata(state.groupPresenceByPath, state.index.resolvedPropertiesByPath)
                    return rows.resolvedProperties(storagePath).orEmpty().mapValues { (_, value) ->
                        displayObservedProperty(value)
                    }
                }

                override fun noteBindings(propertyKey: String): List<Pair<String, String>> {
                    val key = PropertySchema.canonicalPropertyKey(propertyKey)
                    if (key.isEmpty()) return emptyList()
                    val resolver = currentPathResolver()
                    val state = _uiState.value
                    val rows = WorkspaceItemMetadata(state.groupPresenceByPath, state.index.resolvedPropertiesByPath)
                    return state.index.activeEntries.mapNotNull { entry ->
                        val observation = rows.resolvedProperties(entry.path)?.get(key) ?: return@mapNotNull null
                        val value = displayObservedProperty(observation).takeIf { it.isNotBlank() }
                            ?: return@mapNotNull null
                        val logicalPath = runCatching { resolver.logicalPathForStorage(entry.path) }.getOrNull()
                            ?: return@mapNotNull null
                        logicalPath to value
                    }
                }

                override fun openPath(logicalPath: String) {
                    this@WorkspaceStore.openLogicalPath(logicalPath)
                }

                override fun upsertVirtualMember(
                    stableKey: String,
                    name: String,
                    detail: String?,
                ): PluginGroupMember {
                    val peer = activeNotes ?: return PluginGroupMember(stableKey, name, detail)
                    val person = peer.upsertVirtualMember(stableKey, name, detail)
                    peer.nudgeSync()
                    return PluginGroupMember(
                        id = person.id.lowercase(Locale.ROOT),
                        name = person.name,
                        detail = person.detail,
                        active = person.active,
                        hidden = person.hidden,
                    )
                }

                override fun removeGroupMember(id: String) {
                    val peer = activeNotes ?: return
                    peer.removeMember(id)
                    peer.nudgeSync()
                }

                override fun replacePluginMetadata(
                    groupId: String?,
                    peer: LocalNotes?,
                    pluginId: String,
                    byLogicalPath: Map<String, List<PluginNoteMetadataField>>,
                ) {
                    val snapshot = _uiState.value
                    if (snapshot.activeGroupId != groupId || activeNotes !== peer) return
                    val resolver = LogicalPathResolver(
                        existingStoragePaths = snapshot.notesMap.keys.sorted(), existingAssetPaths = emptyList(),
                    )
                    val byStorage = LinkedHashMap<String, List<PathMetadataField>>()
                    for ((lp, fields) in byLogicalPath) {
                        val storagePath = runCatching { resolver.resolveLogicalNotePath(lp) }.getOrNull() ?: continue
                        val mapped = fields.mapNotNull { field ->
                            val k = field.key.trim()
                            val v = field.value.trim()
                            if (k.isEmpty() || v.isEmpty()) null
                            else PathMetadataField(
                                key = k,
                                label = field.label.ifBlank { k },
                                value = PathMetadataValue.Text(v),
                                isReadOnly = true,
                                source = PathMetadataSource.Plugin(pluginId),
                            )
                        }
                        if (mapped.isNotEmpty()) byStorage[storagePath] = mapped
                    }
                    val descriptors = pluginHost.computedPropertyDescriptors(pluginId).associate { descriptor ->
                        val type = when (descriptor.kind) {
                            PluginComputedPropertyKind.BOOLEAN -> PropertyType.BOOLEAN
                            PluginComputedPropertyKind.TEXT -> PropertyType.STRING
                        }
                        PropertySchema.canonicalPropertyKey(descriptor.key) to type
                    }
                    _uiState.update { current ->
                        if (current.activeGroupId != groupId || activeNotes !== peer) return@update current
                        val live = if (descriptors.isEmpty()) {
                            current.livePluginProperties - pluginId
                        } else {
                            val rows = byStorage.mapValues { (_, fields) ->
                                fields.mapNotNull { field ->
                                    val key = PropertySchema.canonicalPropertyKey(field.key)
                                    val type = descriptors[key] ?: return@mapNotNull null
                                    key to ObservedProperty(field.value.displayText(), type, isPlugin = true)
                                }.toMap()
                            }
                            current.livePluginProperties + (pluginId to LivePluginProperties(descriptors.keys, rows))
                        }
                        val index = projectPluginProperties(current.checkpointIndex ?: current.index, live)
                        val updatedSummaries = activeNotes?.let { notes ->
                            val opts = buildViewEvalOptions(
                                liveProperties = live,
                                unseenPaths = current.unseenPaths,
                                groupPresenceByPath = current.groupPresenceByPath,
                            )
                            runCatching {
                                ViewEngineBridge.evaluateSidebarSummaries(notes, current.viewSummaries.map { it.view }, opts)
                            }.getOrNull()
                        } ?: current.viewSummaries
                        current.copy(
                            pathMetadata = current.pathMetadata.replaceSource(PathMetadataSource.Plugin(pluginId), byStorage),
                            livePluginProperties = live,
                            index = index,
                            viewSummaries = updatedSummaries,
                        )
                    }
                }

                override fun applyPersistedPluginPropertyDelta(
                    peer: LocalNotes,
                    logicalPath: String,
                    updatedProperties: List<FfiPluginNoteProperty>,
                ) {
                    if (activeNotes !== peer) return
                    val targets = LinkedHashSet<String>()
                    updatedProperties.mapTo(targets) { it.storagePath }
                    runCatching { currentPathResolver().resolveLogicalNotePath(logicalPath) }
                        .getOrNull()
                        ?.let(targets::add)
                    if (targets.isNotEmpty()) {
                        applyPersistedPluginPropertiesToState(targets, updatedProperties, fullRefresh = false)
                    }
                }

                override fun onPluginStateChanged() {
                    // PluginHost exposes its own StateFlow; no extra store mutation required.
                }
            },
        )
        Handler(Looper.getMainLooper()).post {
            ProcessLifecycleOwner.get().lifecycle.addObserver(this)
        }
        scope.launch {
            initializeFromDisk()
        }
    }

    override fun onStart(owner: LifecycleOwner) {
        isForeground = true
        scope.launch {
            storeMutex.withLock {
                startActiveCoordinatorLocked()
                for (group in warmGroups.values) {
                    runCatching { group.coordinator.setActive(true) }
                }
            }
        }
    }

    override fun onStop(owner: LifecycleOwner) {
        isForeground = false
        scope.launch {
            storeMutex.withLock {
                pauseActiveCoordinatorLocked()
                for (group in warmGroups.values) {
                    runCatching { group.coordinator.setActive(false) }
                }
            }
        }
    }

    suspend fun resetForTest(localFixture: Boolean) {
        storeMutex.withLock {
            prewarmJob?.cancel()
            draftAutosave?.cancel()
            editorDraft = null
            acknowledgedEditorDraft = null
            editedSinceSave = null
            this.localFixture = localFixture
            closeActiveSessionLocked()
            for (group in warmGroups.values) closePeer(group.notes, group.coordinator)
            warmGroups.clear()
            assetMetasByLowerPath.clear()
            localAssetPathsByLower.clear()
            folderIconsByDir.clear()
            latestFingerprints = emptyMap()
            noteIdsByLowerPath = emptyMap()
            _uiState.value = WorkspaceUiState(isInitialized = false)
        }
    }

    suspend fun reloadAfterTestReset() {
        initializeFromDisk()
    }

    private suspend fun initializeFromDisk() {
        storeMutex.withLock {
            val identity = withContext(Dispatchers.IO) {
                localSettingsStore = LocalSettingsStore(storageLayout.rootDir)
                storageLayout.loadOrCreateDeviceIdentity()
            }
            val profile = withContext(Dispatchers.IO) { storageLayout.loadProfile() }
            val avatar = withContext(Dispatchers.IO) { storageLayout.loadProfileAvatar() }
            val registry = withContext(Dispatchers.IO) { storageLayout.loadGroupRegistry() }
            val localSettings = withContext(Dispatchers.IO) { localSettingsStore.load() }

            _uiState.update {
                it.copy(
                    deviceIdentity = identity,
                    displayName = profile.displayName,
                    avatarBytes = avatar,
                    joinedGroups = registry.groups,
                    localSettings = localSettings,
                )
            }

            val targetEntry = registry.groups.firstOrNull { it.id == registry.activeGroupId }
                ?: registry.groups.firstOrNull()

            if (targetEntry != null) {
                runCatching {
                    openGroupLocked(targetEntry, identity)
                }.onFailure { err ->
                    _uiState.update {
                        it.copy(
                            activeGroupId = null,
                            errorMessage = err.message ?: "Couldn't open saved workspace.",
                        )
                    }
                }
            }
            _uiState.update { it.copy(isInitialized = true) }
            prewarmJoinedGroups(registry.groups.filterNot { it.id == targetEntry?.id }, identity)
        }
    }

    private fun prewarmJoinedGroups(entries: List<JoinedGroupEntry>, identity: DeviceIdentity) {
        prewarmJob?.cancel()
        if (entries.isEmpty()) return
        prewarmJob = scope.launch {
            delay(150)
            for (entry in entries.takeLast(MAX_INACTIVE_GROUPS).asReversed()) {
                storeMutex.withLock {
                    val state = _uiState.value
                    if (entry.id == state.activeGroupId || entry.id in warmGroups ||
                        warmGroups.size >= MAX_INACTIVE_GROUPS || entry !in state.joinedGroups
                    ) return@withLock
                    val exists = withContext(Dispatchers.IO) {
                        File(storageLayout.rootDir, "${entry.dir}/workspace.sqlite").isFile
                    }
                    if (!exists) return@withLock
                    val notes = try {
                        openConfiguredPeer(entry, identity)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        return@withLock
                    }
                    val coordinator = coordinatorFor(notes)
                    warmGroups[entry.id] = WarmGroup(notes, coordinator, null, WorkspaceIndex.PageCache())
                    if (isForeground) {
                        try {
                            coordinator.setActive(true)
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            // Opening the group will read its current sync status.
                        }
                    }
                }
            }
        }
    }

    private suspend fun openConfiguredPeer(entry: JoinedGroupEntry, identity: DeviceIdentity): LocalNotes =
        withContext(Dispatchers.IO) {
            LocalNotes.open(storageLayout.workspaceSqlitePath(entry.dir)).also { instance ->
                runCatching {
                    instance.setDeviceMetadata(
                        deviceId = identity.deviceId,
                        deviceName = identity.deviceName,
                        deviceClass = identity.deviceClass,
                    )
                }
            }
        }

    private suspend fun openGroupLocked(
        entry: JoinedGroupEntry,
        identity: DeviceIdentity,
        keepPreviousWarm: Boolean = false,
    ) {
        val warm = warmGroups.remove(entry.id)
        val notes = warm?.notes ?: openConfiguredPeer(entry, identity)

        if (keepPreviousWarm) parkActiveGroupLocked() else closeActiveSessionLocked()
        val groupDirFile = withContext(Dispatchers.IO) { storageLayout.groupDir(entry.dir) }
        activeNotes = notes
        activeGroupDir = entry.dir
        seenChangeStore = SeenChangeStore(groupDirFile)
        recentSearchesStore = RecentSearchesStore(groupDirFile)
        quickOpenHistoryStore = QuickOpenHistoryStore(groupDirFile)
        assetMetasByLowerPath.clear()
        localAssetPathsByLower.clear()
        folderIconsByDir.clear()
        latestFingerprints = emptyMap()
        noteIdsByLowerPath = emptyMap()
        indexCache = warm?.indexCache ?: WorkspaceIndex.PageCache()
        openPathForPresence = null
        editingForPresence = false

        if (warm?.snapshot != null) {
            _uiState.update { current ->
                warm.snapshot.copy(
                    index = warm.snapshot.checkpointIndex ?: warm.snapshot.index,
                    livePluginProperties = emptyMap(),
                    isBusy = current.isBusy,
                    localSettings = current.localSettings,
                    joinedGroups = current.joinedGroups,
                    groupMemberCounts = current.groupMemberCounts,
                    deviceIdentity = identity,
                    displayName = current.displayName,
                    avatarBytes = current.avatarBytes,
                    destination = WorkspaceDestination.Home,
                    isEditingNote = false,
                    collaborators = emptyList(),
                    errorMessage = null,
                    assetRevision = current.assetRevision + 1,
                )
            }
            attachActiveCoordinatorLocked(warm.coordinator, notes.commitSeq())
            scope.launch {
                storeMutex.withLock {
                    if (activeNotes !== notes) return@withLock
                    runCatching {
                        reloadActiveStateLocked(notes, entry.id, entry.name)
                    }.onFailure { setError("Couldn't refresh this workspace. Try again.") }
                }
            }
            return
        }

        reconcileProfileWithGroupRosterLocked(notes)
        val loadedSeq = reloadActiveStateLocked(notes, entry.id, entry.name)
        attachActiveCoordinatorLocked(warm?.coordinator ?: coordinatorFor(notes), loadedSeq)
    }

    private suspend fun reconcileProfileWithGroupRosterLocked(notes: LocalNotes) {
        val (profile, avatar, roster) = withContext(Dispatchers.IO) {
            val p = storageLayout.loadProfile()
            val a = storageLayout.loadProfileAvatar()
            val r = notes.roster()?.toDomainRoster()
            Triple(p, a, r)
        }
        val currentMember = roster?.currentMember
        val localName = profile.displayName.trim()
        if (localName.isNotEmpty() && currentMember != null) {
            withContext(Dispatchers.IO) {
                if (currentMember.name != localName) {
                    runCatching { notes.setDisplayName(localName) }
                }
                if (!(currentMember.avatarBytes contentEquals avatar)) {
                    runCatching { notes.setAvatar(avatar) }
                }
            }
        } else if (localName.isEmpty() && currentMember != null) {
            val memberName = currentMember.name.trim()
            if (memberName.isNotEmpty()) {
                withContext(Dispatchers.IO) {
                    storageLayout.saveProfile(UserProfile(displayName = memberName))
                }
            }
            if (avatar == null && currentMember.avatarBytes != null) {
                withContext(Dispatchers.IO) {
                    storageLayout.saveProfileAvatar(currentMember.avatarBytes)
                }
            }
        }
    }

    private fun coordinatorFor(notes: LocalNotes): WorkspaceSyncCoordinator =
        WorkspaceSyncCoordinator(
            notes = notes,
            onPluginDataChanged = { delta ->
                scope.launch {
                    applyPluginSyncDelta(notes, delta)
                }
            },
        )

    private fun startCommitObserverLocked(notes: LocalNotes, loadedSeq: ULong) {
        commitObserverJob?.cancel()
        commitObserverJob = scope.launch {
            notesPeerRevisionFlow { observer ->
                val sub = notes.subscribeCommitRevisions(observer)
                val attachedSeq = notes.commitSeq()
                if (attachedSeq > loadedSeq) {
                    observer.onRevision(attachedSeq)
                }
                sub
            }.collect {
                storeMutex.withLock {
                    val currentNotes = activeNotes ?: return@withLock
                    if (currentNotes === notes) {
                        val currentId = _uiState.value.activeGroupId ?: return@withLock
                        val currentName = _uiState.value.activeGroupName
                        reloadActiveStateLocked(currentNotes, currentId, currentName)
                    }
                }
            }
        }
    }

    private fun applyPersistedPluginPropertiesToState(
        storagePaths: Set<String>,
        updatedProperties: List<FfiPluginNoteProperty>,
        fullRefresh: Boolean,
    ) {
        val nextPluginPropsByPath = LinkedHashMap<String, MutableMap<String, ObservedProperty>>()
        for (prop in updatedProperties) {
            val key = PropertySchema.canonicalPropertyKey(prop.key)
            val value = prop.value.trim()
            if (key.isEmpty() || value.isEmpty()) continue
            val type = PropertyType.fromWireName(propertyTypeToWire(prop.propertyType))
                ?: PropertyType.STRING
            nextPluginPropsByPath.getOrPut(prop.storagePath) { LinkedHashMap() }[key] =
                ObservedProperty(value, type, isPlugin = true)
        }
        _uiState.update { current ->
            val baseCheckpoint = current.checkpointIndex ?: current.index
            val targetPaths = if (fullRefresh) {
                baseCheckpoint.resolvedPropertiesByPath.keys + nextPluginPropsByPath.keys
            } else {
                storagePaths + nextPluginPropsByPath.keys
            }
            val updatedResolved = LinkedHashMap(baseCheckpoint.resolvedPropertiesByPath)
            var changed = false
            for (path in targetPaths) {
                val existing = updatedResolved[path].orEmpty()
                val retained = existing.filterValues { !it.isPlugin }
                val nextRow = retained + nextPluginPropsByPath[path].orEmpty()
                if (nextRow != existing) {
                    updatedResolved[path] = nextRow
                    changed = true
                }
            }
            if (!changed) return@update current
            val updatedCheckpoint = baseCheckpoint.withResolvedPropertiesByPath(updatedResolved)
            val projectedIndex = projectPluginProperties(updatedCheckpoint, current.livePluginProperties)
            val updatedSummaries = activeNotes?.let { notes ->
                val opts = buildViewEvalOptions(
                    liveProperties = current.livePluginProperties,
                    unseenPaths = current.unseenPaths,
                    groupPresenceByPath = current.groupPresenceByPath,
                )
                runCatching {
                    ViewEngineBridge.evaluateSidebarSummaries(notes, current.viewSummaries.map { it.view }, opts)
                }.getOrNull()
            } ?: current.viewSummaries
            current.copy(
                checkpointIndex = updatedCheckpoint,
                index = projectedIndex,
                viewSummaries = updatedSummaries,
            )
        }
    }

    private suspend fun applyPluginSyncDelta(notes: LocalNotes, delta: FfiPluginSyncDelta) {
        storeMutex.withLock {
            if (activeNotes !== notes) return@withLock
            applyPersistedPluginPropertiesToState(
                storagePaths = delta.changedNotes.mapTo(LinkedHashSet()) { it.storagePath },
                updatedProperties = delta.updatedProperties,
                fullRefresh = delta.fullRefresh,
            )
            if (delta.fullRefresh) {
                pluginHost.emitWildcardNoteDataChange()
            } else {
                for (note in delta.changedNotes) {
                    pluginHost.notifyScopedNoteDataMutation(note.logicalPath, null)
                }
            }
        }
    }

    private suspend fun startCoordinatorForLocked(notes: LocalNotes, loadedSeq: ULong) {
        attachActiveCoordinatorLocked(coordinatorFor(notes), loadedSeq)
    }

    private suspend fun attachActiveCoordinatorLocked(
        coord: WorkspaceSyncCoordinator,
        loadedSeq: ULong,
    ) {
        activeCoordinator = coord
        activeNotes?.let { startCommitObserverLocked(it, loadedSeq) }

        snapshotCollectJob = scope.launch {
            coord.syncSnapshot.collect { snap ->
                if (snap != null) {
                    applySyncSnapshot(snap)
                }
            }
        }
        collaboratorCollectJob = scope.launch {
            launch {
                coord.collaborators.collect { raw ->
                    applyCollaborators(raw)
                }
            }
            launch {
                coord.groupPresence.collect { entries ->
                    val mapped = entries.associate { entry ->
                        val key = WorkspacePath.presenceKey(entry.path)
                        key to NotePresenceSummary(
                            activeCount = entry.active.size,
                            lastSeenMs = entry.lastSeenMs.toLong().takeIf { it > 0L },
                            activeNames = entry.active.mapNotNull { it.name.trim().takeIf(String::isNotEmpty) }.distinct(),
                            properties = entry.properties.mapValues { (_, property) ->
                                ObservedProperty(property.raw, checkNotNull(PropertyType.fromWireName(propertyTypeToWire(property.propertyType))), isPresence = true)
                            },
                        )
                    }
                    val fieldsByPath = entries.associate { entry ->
                        entry.path to entry.properties.map { (key, property) ->
                            PathMetadataField(
                                key = key,
                                label = "Active",
                                value = PathMetadataValue.Text(property.raw),
                                isReadOnly = true,
                                source = PathMetadataSource.Presence,
                            )
                        }
                    }
                    _uiState.update {
                        it.copy(
                            groupPresenceByPath = mapped,
                            pathMetadata = it.pathMetadata.replaceSource(PathMetadataSource.Presence, fieldsByPath),
                        )
                    }
                }
            }
        }

        if (isForeground) {
            startActiveCoordinatorLocked()
        }
    }

    private suspend fun startActiveCoordinatorLocked() {
        val coord = activeCoordinator ?: return
        val notes = activeNotes ?: return
        val canStart = withContext(Dispatchers.IO) {
            runCatching {
                val snap = notes.syncSnapshot()
                if (snap.phase == PeerSyncPhase.APPROVAL_REQUIRED) {
                    false
                } else {
                    notes.groupName() != null && notes.roster()?.currentMemberId != null
                }
            }.getOrDefault(false)
        }
        if (!canStart) {
            val snap = withContext(Dispatchers.IO) { runCatching { notes.syncSnapshot() }.getOrNull() }
            if (snap != null) applySyncSnapshot(snap)
            return
        }
        try {
            coord.setActive(true)
            updatePresenceLocked()
        } catch (_: WorkspaceException.ApprovalRequired) {
            _uiState.update { it.copy(syncStatus = SyncStatus.APPROVAL_REQUIRED) }
        } catch (_: Throwable) {
            _uiState.update { it.copy(syncStatus = SyncStatus.WAITING) }
        }
    }

    private suspend fun pauseActiveCoordinatorLocked() {
        val coord = activeCoordinator ?: return
        runCatching { coord.setActive(false) }
    }

    private suspend fun closeActiveSessionLocked() {
        val coord = activeCoordinator
        val notes = activeNotes
        detachActiveSession()
        closePeer(notes, coord)
    }

    private fun detachActiveSession() {
        commitObserverJob?.cancel()
        commitObserverJob = null
        snapshotCollectJob?.cancel()
        snapshotCollectJob = null
        collaboratorCollectJob?.cancel()
        collaboratorCollectJob = null
        activeCoordinator = null
        activeNotes = null
        activeGroupDir = null
        quickOpenHistoryStore = null
        navigationBack.clear()
        navigationForward.clear()
        pluginHost.refreshFromPeer()
    }

    private suspend fun closePeer(notes: LocalNotes?, coordinator: WorkspaceSyncCoordinator?) {
        withContext(Dispatchers.IO) {
            runCatching { coordinator?.close() }
            runCatching { notes?.close() }
        }
    }

    private suspend fun parkActiveGroupLocked() {
        val state = _uiState.value
        val groupId = state.activeGroupId
        val notes = activeNotes
        val coordinator = activeCoordinator
        if (groupId == null || notes == null || coordinator == null) {
            closeActiveSessionLocked()
            return
        }
        runCatching { coordinator.setOpenNote(null, state.resolvedDisplayName, false) }
        warmGroups[groupId] = WarmGroup(notes, coordinator, state, indexCache)
        detachActiveSession()
        if (warmGroups.size > MAX_INACTIVE_GROUPS) {
            val eldest = warmGroups.entries.first()
            warmGroups.remove(eldest.key)
            closePeer(eldest.value.notes, eldest.value.coordinator)
        }
    }

    private fun applySyncSnapshot(snap: PeerSyncSnapshot) {
        _uiState.update { current ->
            val nextStatus = syncStatus(snap)
            val nextBanner = if (nextStatus == SyncStatus.APPROVAL_REQUIRED) {
                "Sharing paused. This device was removed from the group."
            } else if (current.syncStatus == SyncStatus.APPROVAL_REQUIRED && nextStatus != SyncStatus.APPROVAL_REQUIRED) {
                null
            } else {
                current.statusBanner
            }
            current.copy(
                syncStatus = nextStatus,
                syncSnapshot = snap,
                statusBanner = nextBanner,
            )
        }
    }

    private fun syncStatus(snap: PeerSyncSnapshot): SyncStatus = when (snap.phase) {
        PeerSyncPhase.APPROVAL_REQUIRED -> SyncStatus.APPROVAL_REQUIRED
        PeerSyncPhase.SYNCED -> if (snap.hasPendingChanges) SyncStatus.WAITING else SyncStatus.SYNCED
        PeerSyncPhase.SYNCING -> SyncStatus.SYNCING
        PeerSyncPhase.WAITING -> SyncStatus.WAITING
    }

    private fun applyCollaborators(raw: List<PeerPresence>) {
        val roster = _uiState.value.roster
        val inputs = raw.map {
            PresenceInput(
                endpoint = it.endpoint,
                name = it.name,
                editing = it.editing,
                selectionStart = it.selectionStart?.toInt(),
                selectionEnd = it.selectionEnd?.toInt(),
            )
        }
        val deduped = roster?.deduplicatedPresence(inputs) ?: inputs
        _uiState.update { it.copy(collaborators = deduped) }
    }

    private suspend fun reloadActiveStateLocked(
        notes: LocalNotes,
        fallbackGroupId: String,
        fallbackGroupName: String,
    ): ULong {
        val loadedSeq = notes.commitSeq()
        val snapshotData = withContext(Dispatchers.IO) {
            val workspace = notes.localEditorSnapshot()
            val savedAssets = runCatching { notes.listAssets() }.getOrDefault(emptyList())
            val folderIcons = runCatching { notes.folderIconAssets() }.getOrDefault(emptyMap())
            val localAssetPaths = HashMap<String, String>(savedAssets.size)
            for (asset in savedAssets) {
                asset.localPath?.let { localPath ->
                    localAssetPaths[asset.path.lowercase(Locale.ROOT)] = localPath
                }
            }
            val roster = workspace.roster?.toDomainRoster()
            val groupId = notes.groupId() ?: fallbackGroupId
            val groupName = notes.groupName() ?: fallbackGroupName
            val autoHide = runCatching { notes.autoHideProperties() }
                .getOrDefault(DEFAULT_AUTO_HIDE_KEYS)
            val rawPathSettings = runCatching { notes.pathSettings() }.getOrDefault(emptyMap())
            val personLayouts = runCatching { notes.personLayouts() }.getOrDefault(emptyList())
            val propertyRegistry = PropertyRegistry.fromWireMap(workspace.propertyTypes)
            val pluginOwnedDescriptors = runCatching { notes.pluginOwnedPropertyDescriptors() }
                .getOrDefault(emptyList())
            val syncSnap = runCatching { notes.syncSnapshot() }.getOrNull()
            val profile = storageLayout.loadProfile()
            val avatar = storageLayout.loadProfileAvatar()
            val localSettings = localSettingsStore.load()
            val registry = storageLayout.loadGroupRegistry()
            LoadedWorkspaceSnapshot(
                savedNotes = workspace.notes,
                fileVisibility = workspace.visibility,
                unavailablePropertyKeys = workspace.unavailablePropertyKeys.toSet(),
                savedAssets = savedAssets,
                localAssetPaths = localAssetPaths,
                folderIcons = folderIcons,
                roster = roster,
                groupId = groupId,
                groupName = groupName,
                autoHide = autoHide,
                rawPathSettings = rawPathSettings,
                personLayouts = personLayouts,
                propertyRegistry = propertyRegistry,
                pluginOwnedPropertyDescriptors = pluginOwnedDescriptors,
                syncSnapshot = syncSnap,
                profile = profile,
                avatar = avatar,
                localSettings = localSettings,
                registry = registry,
            )
        }

        val notesMap = LinkedHashMap<String, String>(snapshotData.savedNotes.size)
        val createdAtMap = LinkedHashMap<String, Long>(snapshotData.savedNotes.size)
        val updatedAtMap = LinkedHashMap<String, Long>(snapshotData.savedNotes.size)
        val loroMetadataByPath = LinkedHashMap<String, List<PathMetadataField>>(snapshotData.savedNotes.size)
        val fingerprints = ArrayList<SeenNoteFingerprint>(snapshotData.savedNotes.size)
        for (n in snapshotData.savedNotes) {
            notesMap[n.path] = n.markdown
            createdAtMap[n.path] = n.createdAtMs
            updatedAtMap[n.path] = n.updatedAtMs
            loroMetadataByPath[n.path] = PathMetadataStore.loroFields(
                createdAtMs = n.createdAtMs.takeIf { it > 0L },
                createdById = n.createdById,
                createdByName = n.createdByName,
                updatedAtMs = n.updatedAtMs.takeIf { it > 0L },
                updatedById = n.updatedById,
                updatedByName = n.updatedByName,
            )
            if (!n.isDraft) {
                fingerprints.add(
                    SeenNoteFingerprint(
                        noteId = n.noteId,
                        path = n.path,
                        remoteVersion = n.remoteVersion,
                        contentHash = n.contentHash,
                    )
                )
            }
        }
        val draftPaths = snapshotData.savedNotes.asSequence().filter { it.isDraft }.map { it.path }.toSet()
        latestFingerprints = fingerprints.associateBy { it.path.lowercase(Locale.ROOT) }
        noteIdsByLowerPath = snapshotData.savedNotes.associate { it.path.lowercase(Locale.ROOT) to it.noteId }

        val assetChanged = withContext(Dispatchers.Default) {
            var changed = false
            val nextMetas = HashMap<String, PeerAssetMeta>(snapshotData.savedAssets.size)
            for (asset in snapshotData.savedAssets) {
                val lower = asset.path.lowercase(Locale.ROOT)
                nextMetas[lower] = asset
                val prev = assetMetasByLowerPath[lower]
                if (prev == null
                    || prev.blake3Hash != asset.blake3Hash
                    || prev.byteLen != asset.byteLen
                    || prev.localPath != asset.localPath
                    || prev.path != asset.path
                ) {
                    changed = true
                }
            }
            if (assetMetasByLowerPath.size != nextMetas.size) {
                changed = true
            }
            assetMetasByLowerPath.clear()
            assetMetasByLowerPath.putAll(nextMetas)
            localAssetPathsByLower.clear()
            localAssetPathsByLower.putAll(snapshotData.localAssetPaths)
            folderIconsByDir.clear()
            folderIconsByDir.putAll(snapshotData.folderIcons)
            changed
        }
        val (decodedPathSettings, builtIndex, tree) = withContext(Dispatchers.Default) {
            val settings = LinkedHashMap<String, SettingsNode>()
            for ((path, rawJson) in snapshotData.rawPathSettings) {
                val node = SettingsNode.fromJson(rawJson)
                if (node != null && !node.isEmpty) settings[path] = node
            }
            val index = indexCache.build(
                paths = notesMap.keys.sorted(),
                textForPath = { notesMap[it].orEmpty() },
                modifiedAtMsForPath = { updatedAtMap[it] ?: 0L },
                createdAtMsForPath = { createdAtMap[it] ?: 0L },
                propertyRegistry = snapshotData.propertyRegistry,
                resolvedPropertiesByPath = snapshotData.savedNotes.associate { note ->
                    note.path to note.resolvedProperties.mapValues { (_, property) ->
                        ObservedProperty(
                            property.raw,
                            checkNotNull(PropertyType.fromWireName(propertyTypeToWire(property.propertyType))),
                            isPresence = property.provider == PropertyProvider.PRESENCE,
                            isHistory = property.provider == PropertyProvider.HISTORY,
                            isPlugin = property.provider == PropertyProvider.PLUGIN,
                        )
                    }
                },
                archiveAncestors = snapshotData.fileVisibility.archiveAncestors,
                activePaths = snapshotData.fileVisibility.activePaths.toSet(),
                draftPaths = draftPaths,
                unavailablePropertyKeys = snapshotData.unavailablePropertyKeys,
            )
            val nodes = WorkspaceSidebarTree.build(
                entries = index.entries.filter { it.isDiscoveryAdmitted && !it.isView },
                textForPath = { notesMap[it].orEmpty() },
            )
            Triple(settings, index, nodes)
        }

        val isInitialSyncComplete = snapshotData.syncSnapshot?.isInitialSyncComplete == true
        var nextUnseen = withContext(Dispatchers.IO) {
            seenChangeStore?.reconcile(
                notes = fingerprints,
                isInitialSyncComplete = isInitialSyncComplete,
            ) ?: emptySet()
        }

        val visiblePath = _uiState.value.destination.activeNotePath
        if (isForeground && visiblePath != null) {
            val lower = visiblePath.lowercase(Locale.ROOT)
            val fp = latestFingerprints[lower]
            if (lower in nextUnseen && fp != null) {
                withContext(Dispatchers.IO) {
                    seenChangeStore?.markSeen(listOf(fp))
                }
                nextUnseen = nextUnseen - lower
            }
        }

        val hasUnseenContacts = nextUnseen.isNotEmpty() && builtIndex.entries.any {
            it.isContact && it.path.lowercase(Locale.ROOT) in nextUnseen
        }

        val root = LayeredSettingsResolver.rootSharedNode(decodedPathSettings).second
        val allFileViews = withContext(Dispatchers.Default) {
            runCatching { ViewEngineBridge.listViews(notes) }
                .getOrDefault(emptyList())
                .associateBy { it.id.lowercase(Locale.ROOT) }
        }
        fun lookupFileView(wanted: String, fromSourcePath: String = ""): WorkspaceView? {
            val resolved = builtIndex.notePaths.existingDocumentReference(wanted, fromSourcePath) ?: return null
            return allFileViews[resolved.lowercase(Locale.ROOT)]
        }
        val personalPins = snapshotData.personLayouts
            .firstOrNull { it.id == io.f7z.spiti.domain.views.WorkspaceLayoutDefaults.DEFAULT_ID }
            ?.pinnedPaths
            ?: builtIndex.entries.filter { it.isPinned && it.isDiscoveryAdmitted }.map { it.path }
        val previousState = _uiState.value
        val live = previousState.livePluginProperties.takeIf { previousState.activeGroupId == snapshotData.groupId }.orEmpty()
        val projectedIndex = projectPluginProperties(builtIndex, live)
        val initialEvalOpts = buildViewEvalOptions(
            liveProperties = live,
            unseenPaths = nextUnseen,
            groupPresenceByPath = _uiState.value.groupPresenceByPath,
        )
        val pinnedViews = withContext(Dispatchers.Default) {
            personalPins.mapNotNull { lookupFileView(it) }
                .filter { builtIndex.entry(it.id)?.isDiscoveryAdmitted == true }
                .mapNotNull { view ->
                    ViewEngineBridge.resolveViewAtPath(notes, view.id, initialEvalOpts)
                        .resolvedView?.copy(isPinned = true)
                }
                .distinctBy { it.id }
        }
        val viewSummaries = withContext(Dispatchers.Default) {
            runCatching { ViewEngineBridge.evaluateSidebarSummaries(notes, pinnedViews, initialEvalOpts) }
                .getOrDefault(emptyList())
        }

        val updatedRegistry = syncRegistryNameIfChanged(
            registry = snapshotData.registry,
            groupId = snapshotData.groupId,
            groupName = snapshotData.groupName,
        )
        val devices = loadLinkedDevicesInternal(
            activeNotes = notes,
            activeGroupId = snapshotData.groupId,
            joinedGroups = updatedRegistry.groups,
            identity = _uiState.value.deviceIdentity,
        )

        val latestState = _uiState.value
        val groupChanged = latestState.activeGroupId != snapshotData.groupId
        val previousNotesMap = latestState.notesMap
        val previousResolver = if (!groupChanged && previousNotesMap != notesMap) {
            LogicalPathResolver(
                existingStoragePaths = previousNotesMap.keys.sorted(),
                existingAssetPaths = emptyList(),
            )
        } else {
            null
        }
        _uiState.update { current ->
            val currentLive = current.livePluginProperties.takeIf { current.activeGroupId == snapshotData.groupId }.orEmpty()
            val index = if (currentLive == live) projectedIndex else projectPluginProperties(builtIndex, currentLive)
            val summaries = if (currentLive == live) viewSummaries else {
                val opts = buildViewEvalOptions(
                    liveProperties = currentLive,
                    unseenPaths = nextUnseen,
                    groupPresenceByPath = current.groupPresenceByPath,
                )
                runCatching { ViewEngineBridge.evaluateSidebarSummaries(notes, pinnedViews, opts) }
                    .getOrDefault(viewSummaries)
            }
            val nextStatus = snapshotData.syncSnapshot?.let { syncStatus(it) } ?: current.syncStatus
            val missingNote = current.destination is WorkspaceDestination.Note &&
                current.destination.path !in notesMap &&
                editorDraft?.note != EditorNote(snapshotData.groupId, current.destination.path)
            val safeDest = if (missingNote || current.activeGroupId != snapshotData.groupId) {
                WorkspaceDestination.Home
            } else {
                current.destination
            }
            current.copy(
                isInitialized = true,
                joinedGroups = updatedRegistry.groups,
                groupMemberCounts = snapshotData.roster?.let { roster ->
                    current.groupMemberCounts + (snapshotData.groupId to roster.choices.size)
                } ?: current.groupMemberCounts,
                activeGroupId = snapshotData.groupId,
                activeGroupName = snapshotData.groupName,
                displayName = snapshotData.profile.displayName,
                avatarBytes = snapshotData.avatar,
                roster = snapshotData.roster,
                collaborators = current.collaborators.filter { presence ->
                    val member = snapshotData.roster?.memberById(presence.endpoint)
                    member == null || (member.active && !member.hidden)
                },
                syncStatus = nextStatus,
                syncSnapshot = snapshotData.syncSnapshot,
                notesMap = notesMap,
                createdAtByPath = createdAtMap,
                updatedAtByPath = updatedAtMap,
                pathMetadata = (if (current.activeGroupId != snapshotData.groupId) PathMetadataStore() else current.pathMetadata)
                    .replaceSource(PathMetadataSource.Loro, loroMetadataByPath),
                unseenPaths = nextUnseen,
                hasUnseenContacts = hasUnseenContacts,
                autoHidePropertyKeys = snapshotData.autoHide,
                sharedPathSettings = decodedPathSettings,
                localSettings = snapshotData.localSettings,
                fileViews = allFileViews.mapValues { (_, view) ->
                    view.copy(isPinned = personalPins.any { it.equals(view.id, ignoreCase = true) })
                },
                pinnedPaths = personalPins,
                index = index,
                checkpointIndex = builtIndex,
                livePluginProperties = currentLive,
                pluginOwnedPropertyDescriptors = snapshotData.pluginOwnedPropertyDescriptors,
                sidebarTree = tree,
                viewSummaries = summaries,
                pinnedItems = personalPins.mapNotNull(builtIndex::entry)
                    .filter { it.isDiscoveryAdmitted && !it.isView },
                linkedDevices = devices,
                destination = safeDest,
                isEditingNote = current.isEditingNote && safeDest == current.destination,
                assetRevision = if (assetChanged) current.assetRevision + 1 else current.assetRevision,
            )
        }
        if (groupChanged) {
            pluginHost.recordWildcardNoteContentChange()
        } else if (previousNotesMap != notesMap) {
            val nextResolver = LogicalPathResolver(
                existingStoragePaths = notesMap.keys.sorted(),
                existingAssetPaths = emptyList(),
            )
            val changedLogicalPaths = ArrayList<String>()
            for ((path, markdown) in notesMap) {
                if (previousNotesMap[path] != markdown) {
                    runCatching { nextResolver.logicalPathForStorage(path) }.getOrNull()?.let(changedLogicalPaths::add)
                }
            }
            for (path in previousNotesMap.keys) {
                if (!notesMap.containsKey(path)) {
                    runCatching { previousResolver?.logicalPathForStorage(path) }.getOrNull()?.let(changedLogicalPaths::add)
                }
            }
            if (changedLogicalPaths.isNotEmpty()) {
                pluginHost.recordNoteContentChanges(changedLogicalPaths)
            }
        }
        pluginHost.refreshFromPeer()
        return loadedSeq
    }

    private suspend fun syncRegistryNameIfChanged(
        registry: GroupRegistry,
        groupId: String,
        groupName: String,
    ): GroupRegistry {
        val idx = registry.groups.indexOfFirst { it.id == groupId }
        if (idx >= 0 && registry.groups[idx].name != groupName && groupName.isNotBlank()) {
            val updatedList = registry.groups.toMutableList()
            updatedList[idx] = updatedList[idx].copy(name = groupName)
            val next = registry.copy(groups = updatedList, activeGroupId = groupId)
            withContext(Dispatchers.IO) {
                storageLayout.saveGroupRegistry(next)
            }
            return next
        }
        return registry
    }

    fun createGroup(name: String, displayName: String, onSuccess: () -> Unit = {}) {
        val trimmedGroup = name.trim()
        val trimmedDisplay = displayName.trim().ifEmpty { _uiState.value.displayName.trim() }
        if (trimmedGroup.isEmpty() || trimmedDisplay.isEmpty()) {
            setError("Enter a workspace name and your display name.")
            return
        }
        if (trimmedGroup.toByteArray(Charsets.UTF_8).size > MAX_NAME_UTF8_BYTES ||
            trimmedDisplay.toByteArray(Charsets.UTF_8).size > MAX_NAME_UTF8_BYTES
        ) {
            setError("Names must be 120 bytes or fewer.")
            return
        }

        scope.launch {
            _uiState.update { it.copy(isBusy = true, errorMessage = null) }
            try {
                storeMutex.withLock {
                    if (!flushEditorLocked(leaving = true)) return@launch
                    val identity = _uiState.value.deviceIdentity
                        ?: withContext(Dispatchers.IO) { storageLayout.loadOrCreateDeviceIdentity() }
                    val stagingId = UUID.randomUUID().toString().lowercase(Locale.ROOT)
                    val dir = withContext(Dispatchers.IO) { storageLayout.allocateGroupDir(stagingId) }
                    val sqlitePath = withContext(Dispatchers.IO) { storageLayout.workspaceSqlitePath(dir) }
                    val existingAvatar = withContext(Dispatchers.IO) { storageLayout.loadProfileAvatar() }

                    val createdNotes = withContext(Dispatchers.IO) {
                        val notes = LocalNotes.open(sqlitePath)
                        try {
                            notes.createGroup(trimmedGroup, trimmedDisplay, localFixture)
                            notes.setDeviceMetadata(
                                deviceId = identity.deviceId,
                                deviceName = identity.deviceName,
                                deviceClass = identity.deviceClass,
                            )
                            if (existingAvatar != null) {
                                runCatching { notes.setAvatar(existingAvatar) }
                            }
                            notes.applyWorkspaceChanges(
                                ViewDocument.starterViews.map { view ->
                                    PeerNoteWrite(view.id, ViewDocument.serialize(view))
                                },
                                emptyList(),
                            )
                            val rootNode = SettingsNode().withDefaultViewsSeeded(true)
                            notes.setPathSettings("/", rootNode.toJsonString())
                            for (view in ViewDocument.starterViews) {
                                notes.setLayoutNotePinned(
                                    WorkspaceLayoutDefaults.DEFAULT_ID, view.id, true,
                                )
                            }
                            storageLayout.saveProfile(UserProfile(displayName = trimmedDisplay))
                        } catch (t: Throwable) {
                            runCatching { notes.close() }
                            storageLayout.groupDir(dir).deleteRecursively()
                            throw t
                        }
                        notes
                    }

                    val realGroupId = withContext(Dispatchers.IO) { createdNotes.groupId() }
                        ?: throw IllegalStateException("Group ID missing after createGroup")
                    val entry = JoinedGroupEntry(id = realGroupId, name = trimmedGroup, dir = dir)
                    val nextRegistry = withContext(Dispatchers.IO) {
                        val current = storageLayout.loadGroupRegistry()
                        val updated = current.copy(
                            groups = current.groups.filterNot { it.id == realGroupId } + entry,
                            activeGroupId = realGroupId,
                        )
                        storageLayout.saveGroupRegistry(updated)
                        updated
                    }

                    closeActiveSessionLocked()
                    activeNotes = createdNotes
                    activeGroupDir = dir
                    val groupDirFile = withContext(Dispatchers.IO) { storageLayout.groupDir(dir) }
                    seenChangeStore = SeenChangeStore(groupDirFile)
                    recentSearchesStore = RecentSearchesStore(groupDirFile)
                    quickOpenHistoryStore = QuickOpenHistoryStore(groupDirFile)
                    assetMetasByLowerPath.clear()
                    localAssetPathsByLower.clear()
                    folderIconsByDir.clear()
                    latestFingerprints = emptyMap()
                    noteIdsByLowerPath = emptyMap()

                    _uiState.update {
                        it.copy(
                            joinedGroups = nextRegistry.groups,
                            destination = WorkspaceDestination.Home,
                            isEditingNote = false,
                        )
                    }
                    val loadedSeq = reloadActiveStateLocked(createdNotes, realGroupId, trimmedGroup)
                    startCoordinatorForLocked(createdNotes, loadedSeq)
                }
                onSuccess()
            } catch (t: Throwable) {
                android.util.Log.e("WorkspaceStore", "createGroup failed: ${t::class.java.name}", t)
                setError(t.message ?: "Couldn't create the workspace (${t::class.java.simpleName}). Try again.")
            } finally {
                _uiState.update { it.copy(isBusy = false) }
            }
        }
    }

    fun joinOrPairByInput(rawInput: String, onSuccess: () -> Unit = {}) {
        val extracted = NotesInviteLinkParser.extractInviteOrPairUrl(rawInput)
        val parsed = extracted?.let { NotesInviteLinkParser.parse(it) }
        if (parsed == null) {
            setError("That doesn't look like a valid Spiti+ invite or pairing link.")
            return
        }
        when (parsed) {
            is ParsedSpitiLink.GroupInvite -> joinGroupByToken(parsed.token, onSuccess)
            is ParsedSpitiLink.DevicePairing -> pairWithToken(parsed.token, onSuccess)
            is ParsedSpitiLink.NoteDeepLink -> setError("Open note links after joining a group.")
        }
    }

    fun handleIncomingLink(rawUrl: String) {
        val parsed = NotesInviteLinkParser.parse(rawUrl) ?: return
        scope.launch {
            uiState.first { it.isInitialized }
            when (parsed) {
                is ParsedSpitiLink.NoteDeepLink -> handleNoteDeepLink(parsed)
                is ParsedSpitiLink.DevicePairing -> pairWithToken(parsed.token)
                is ParsedSpitiLink.GroupInvite -> handleExternalInviteToken(parsed.token)
            }
        }
    }

    private fun handleExternalInviteToken(token: String) {
        val state = _uiState.value
        if (state.isBusy) return
        if (state.activeGroupId == null && state.joinedGroups.isEmpty()) {
            joinGroupByToken(token)
            return
        }
        val info = runCatching { inspectInvite(token) }.getOrNull()
        val targetGroupId = info?.groupId?.lowercase(Locale.ROOT)
        val existing = targetGroupId?.let { gid ->
            state.joinedGroups.firstOrNull { it.id.equals(gid, ignoreCase = true) }
        }
        if (existing != null) {
            if (existing.id.equals(state.activeGroupId, ignoreCase = true)) {
                setError("You're already in \"${existing.name}\".")
            } else {
                _uiState.update {
                    it.copy(externalPrompt = ExternalLinkPrompt.ConfirmSwitch(existing))
                }
            }
            return
        }
        _uiState.update {
            it.copy(
                externalPrompt = ExternalLinkPrompt.ConfirmJoin(
                    token = token,
                    groupName = info?.groupName?.ifBlank { "this workspace" } ?: "this workspace",
                )
            )
        }
    }

    fun dismissExternalPrompt() {
        _uiState.update { it.copy(externalPrompt = null) }
    }

    fun confirmExternalPrompt() {
        val prompt = _uiState.value.externalPrompt ?: return
        _uiState.update { it.copy(externalPrompt = null) }
        when (prompt) {
            is ExternalLinkPrompt.ConfirmJoin -> joinGroupByToken(prompt.token)
            is ExternalLinkPrompt.ConfirmSwitch -> switchGroup(prompt.entry.id)
        }
    }

    private fun handleNoteDeepLink(link: ParsedSpitiLink.NoteDeepLink) {
        scope.launch {
            if (link.workspaceAddress is io.f7z.spiti.domain.invites.SpitiWorkspaceAddress.DefaultLocal) {
                setError("This note belongs to a workspace on another device.")
                return@launch
            }
            val matchedEntry = _uiState.value.joinedGroups.firstOrNull {
                NotesInviteLinkParser.deepLinkCodec.workspaceAddressForName(it.name) == link.workspaceAddress
            }
            val targetGroupId = matchedEntry?.id
            if (targetGroupId == null) {
                setError("That household isn't linked on this device.")
                return@launch
            }
            val currentGroupId = _uiState.value.activeGroupId
            if (!targetGroupId.equals(currentGroupId, ignoreCase = true)) {
                switchGroupInternal(targetGroupId)
                if (_uiState.value.activeGroupId != targetGroupId) return@launch
            }
            val normalized = normalizeNotePath(link.path) ?: link.path
            storeMutex.withLock {
                val state = _uiState.value
                val groupId = state.activeGroupId ?: return@withLock
                if (targetGroupId != null && !targetGroupId.equals(groupId, ignoreCase = true)) return@withLock
                fun findPath() = _uiState.value.notesMap.keys.firstOrNull { it.equals(normalized, ignoreCase = true) }
                val peer = activeNotes ?: return@withLock
                if (findPath() == null) {
                    try {
                        reloadActiveStateLocked(peer, groupId, state.activeGroupName)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        setError("Couldn’t open that note. Try again.")
                        return@withLock
                    }
                }
                if (_uiState.value.syncStatus == SyncStatus.APPROVAL_REQUIRED) {
                    setError("You no longer have access to that household.")
                    return@withLock
                }
                findPath()?.let { openNote(it) } ?: setError("That note is no longer in this workspace.")
            }
        }
    }

    fun joinGroupByToken(token: String, onSuccess: () -> Unit = {}) {
        scope.launch {
            _uiState.update { it.copy(isBusy = true, errorMessage = null) }
            try {
                storeMutex.withLock {
                    if (!flushEditorLocked(leaving = true)) return@launch
                    val info = withContext(Dispatchers.IO) { runCatching { inspectInvite(token) }.getOrNull() }
                    val existing = info?.groupId?.let { gid ->
                        _uiState.value.joinedGroups.firstOrNull { it.id.equals(gid, ignoreCase = true) }
                    }
                    if (existing != null) {
                        if (existing.id.equals(_uiState.value.activeGroupId, ignoreCase = true)) {
                            throw IllegalStateException("You're already in \"${existing.name}\".")
                        }
                        val identity = _uiState.value.deviceIdentity
                            ?: withContext(Dispatchers.IO) { storageLayout.loadOrCreateDeviceIdentity() }
                        openGroupLocked(existing, identity, keepPreviousWarm = true)
                        withContext(Dispatchers.IO) {
                            val registry = storageLayout.loadGroupRegistry()
                            storageLayout.saveGroupRegistry(registry.copy(activeGroupId = existing.id))
                        }
                        return@withLock
                    }

                    val identity = _uiState.value.deviceIdentity
                        ?: withContext(Dispatchers.IO) { storageLayout.loadOrCreateDeviceIdentity() }
                    val stagingId = UUID.randomUUID().toString().lowercase(Locale.ROOT)
                    val dir = withContext(Dispatchers.IO) { storageLayout.allocateGroupDir(stagingId) }
                    val sqlitePath = withContext(Dispatchers.IO) { storageLayout.workspaceSqlitePath(dir) }

                    val enrolledNotes = withContext(Dispatchers.IO) {
                        val notes = LocalNotes.open(sqlitePath)
                        try {
                            notes
                        } catch (t: Throwable) {
                            runCatching { notes.close() }
                            storageLayout.groupDir(dir).deleteRecursively()
                            throw t
                        }
                    }

                    try {
                        enrolledNotes.enroll(token, localFixture)
                        withContext(Dispatchers.IO) {
                            enrolledNotes.setDeviceMetadata(
                                deviceId = identity.deviceId,
                                deviceName = identity.deviceName,
                                deviceClass = identity.deviceClass,
                            )
                        }
                    } catch (t: Throwable) {
                        withContext(Dispatchers.IO) {
                            runCatching { enrolledNotes.close() }
                            storageLayout.groupDir(dir).deleteRecursively()
                        }
                        throw t
                    }

                    val realGroupId = withContext(Dispatchers.IO) { enrolledNotes.groupId() ?: info?.groupId }
                        ?: throw IllegalStateException("Couldn't resolve group ID after enroll.")
                    val realGroupName = withContext(Dispatchers.IO) {
                        enrolledNotes.groupName() ?: info?.groupName ?: "Shared Group"
                    }
                    val entry = JoinedGroupEntry(id = realGroupId, name = realGroupName, dir = dir)

                    val nextRegistry = withContext(Dispatchers.IO) {
                        val current = storageLayout.loadGroupRegistry()
                        val updated = current.copy(
                            groups = current.groups.filterNot { it.id == realGroupId } + entry,
                            activeGroupId = realGroupId,
                        )
                        storageLayout.saveGroupRegistry(updated)
                        updated
                    }

                    closeActiveSessionLocked()
                    activeNotes = enrolledNotes
                    activeGroupDir = dir
                    val groupDirFile = withContext(Dispatchers.IO) { storageLayout.groupDir(dir) }
                    seenChangeStore = SeenChangeStore(groupDirFile)
                    recentSearchesStore = RecentSearchesStore(groupDirFile)
                    quickOpenHistoryStore = QuickOpenHistoryStore(groupDirFile)
                    assetMetasByLowerPath.clear()
                    localAssetPathsByLower.clear()
                    folderIconsByDir.clear()
                    latestFingerprints = emptyMap()
                    noteIdsByLowerPath = emptyMap()

                    reconcileProfileWithGroupRosterLocked(enrolledNotes)
                    _uiState.update {
                        it.copy(
                            joinedGroups = nextRegistry.groups,
                            destination = WorkspaceDestination.Home,
                            isEditingNote = false,
                        )
                    }
                    val loadedSeq = reloadActiveStateLocked(enrolledNotes, realGroupId, realGroupName)
                    startCoordinatorForLocked(enrolledNotes, loadedSeq)
                }
                onSuccess()
            } catch (e: WorkspaceException.InvalidInvite) {
                setError("This invite is invalid or for a different workspace.")
            } catch (e: WorkspaceException.ApprovalRequired) {
                setError("This invite may have been revoked. Ask a member for a fresh invite.")
            } catch (t: Throwable) {
                setError(t.message ?: "Couldn't reach a peer in this workspace. Try again when a member is online.")
            } finally {
                _uiState.update { it.copy(isBusy = false) }
            }
        }
    }

    fun pairWithToken(token: String, onSuccess: () -> Unit = {}) {
        scope.launch {
            _uiState.update { it.copy(isBusy = true, errorMessage = null) }
            try {
                var addedCount = 0
                storeMutex.withLock {
                    if (!flushEditorLocked(leaving = true)) return@launch
                    val identity = _uiState.value.deviceIdentity
                        ?: withContext(Dispatchers.IO) { storageLayout.loadOrCreateDeviceIdentity() }
                    val existingIds = _uiState.value.joinedGroups.map { it.id }
                    val result = DevicePairingClient.pair(
                        token = token,
                        identity = identity,
                        existingGroupIds = existingIds,
                        localFixture = localFixture,
                    )
                    if (result.groups.isEmpty()) {
                        addedCount = 0
                        return@withLock
                    }

                    val stagedDirs = mutableListOf<String>()
                    val stagedEntries = mutableListOf<Pair<JoinedGroupEntry, Boolean>>()
                    try {
                        withContext(Dispatchers.IO) {
                            for (bundle in result.groups) {
                                val stagingId = UUID.randomUUID().toString().lowercase(Locale.ROOT)
                                val dir = storageLayout.allocateGroupDir(stagingId)
                                stagedDirs.add(dir)
                                val sqlitePath = storageLayout.workspaceSqlitePath(dir)
                                val notes = LocalNotes.open(sqlitePath)
                                try {
                                    notes.enrollPaired(
                                        secretKey = bundle.secretKey,
                                        peopleSnapshot = bundle.peopleSnapshot,
                                        deviceId = identity.deviceId,
                                        deviceName = identity.deviceName,
                                        deviceClass = identity.deviceClass,
                                        localFixture = localFixture,
                                    )
                                    val resolvedName = notes.groupName() ?: bundle.groupName
                                    stagedEntries.add(
                                        JoinedGroupEntry(
                                            id = bundle.groupId,
                                            name = resolvedName,
                                            dir = dir,
                                        ) to bundle.isActive,
                                    )
                                } finally {
                                    notes.close()
                                }
                            }

                            val trimmedName = result.displayName.trim()
                            if (trimmedName.isNotEmpty()) {
                                storageLayout.saveProfile(UserProfile(displayName = trimmedName))
                            }
                            if (result.avatar != null) {
                                storageLayout.saveProfileAvatar(result.avatar)
                            }
                        }

                        val targetEntry = stagedEntries.firstOrNull { it.second }?.first
                            ?: stagedEntries.first().first

                        val nextRegistry = withContext(Dispatchers.IO) {
                            val current = storageLayout.loadGroupRegistry()
                            val addedIds = stagedEntries.map { it.first.id }.toSet()
                            val merged = current.groups.filterNot { it.id in addedIds } + stagedEntries.map { it.first }
                            val updated = current.copy(
                                groups = merged,
                                activeGroupId = targetEntry.id,
                            )
                            storageLayout.saveGroupRegistry(updated)
                            updated
                        }

                        _uiState.update {
                            it.copy(
                                joinedGroups = nextRegistry.groups,
                                destination = WorkspaceDestination.Home,
                                isEditingNote = false,
                            )
                        }
                        openGroupLocked(targetEntry, identity)
                        addedCount = stagedEntries.size
                    } catch (t: Throwable) {
                        withContext(Dispatchers.IO) {
                            for (dir in stagedDirs) {
                                storageLayout.groupDir(dir).deleteRecursively()
                            }
                        }
                        throw t
                    }
                }
                if (addedCount == 0) {
                    _uiState.update {
                        it.copy(statusBanner = "This device is already linked to all of those workspaces.")
                    }
                }
                onSuccess()
            } catch (t: Throwable) {
                setError("Couldn't link with that device. Keep Add a Device open on the other device and try again.")
            } finally {
                _uiState.update { it.copy(isBusy = false) }
            }
        }
    }

    fun switchGroup(groupId: String) {
        scope.launch {
            switchGroupInternal(groupId)
        }
    }

    private suspend fun switchGroupInternal(groupId: String) {
        storeMutex.withLock {
            if (groupId == _uiState.value.activeGroupId) return
            val entry = _uiState.value.joinedGroups.firstOrNull { it.id == groupId } ?: return
            if (!flushEditorLocked(leaving = true)) return
            _uiState.update { it.copy(isBusy = true, errorMessage = null) }
            val previous = _uiState.value.joinedGroups.firstOrNull { it.id == _uiState.value.activeGroupId }
            try {
                val identity = _uiState.value.deviceIdentity
                    ?: withContext(Dispatchers.IO) { storageLayout.loadOrCreateDeviceIdentity() }
                openGroupLocked(entry, identity, keepPreviousWarm = true)
                withContext(Dispatchers.IO) {
                    val registry = storageLayout.loadGroupRegistry()
                    storageLayout.saveGroupRegistry(registry.copy(activeGroupId = entry.id))
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                val identity = _uiState.value.deviceIdentity
                if (previous != null && previous.id in warmGroups && identity != null) {
                    runCatching { openGroupLocked(previous, identity) }
                }
                setError("Couldn't open this workspace. Try again.")
            } finally {
                _uiState.update { it.copy(isBusy = false) }
            }
        }
    }

    fun leaveGroup(groupId: String) {
        scope.launch {
            _uiState.update { it.copy(isBusy = true, errorMessage = null) }
            try {
                storeMutex.withLock {
                    val registry = withContext(Dispatchers.IO) { storageLayout.loadGroupRegistry() }
                    val target = registry.groups.firstOrNull { it.id == groupId } ?: return@withLock
                    val remaining = registry.groups.filterNot { it.id == groupId }
                    val wasActive = groupId == _uiState.value.activeGroupId
                    if (wasActive && !flushEditorLocked(leaving = true)) return@launch
                    val nextActive = if (wasActive) remaining.firstOrNull() else {
                        remaining.firstOrNull { it.id == _uiState.value.activeGroupId } ?: remaining.firstOrNull()
                    }
                    val nextRegistry = registry.copy(
                        groups = remaining,
                        activeGroupId = nextActive?.id,
                    )
                    if (wasActive) {
                        closeActiveSessionLocked()
                    }
                    warmGroups.remove(groupId)?.let { closePeer(it.notes, it.coordinator) }
                    withContext(Dispatchers.IO) {
                        storageLayout.saveGroupRegistry(nextRegistry)
                        storageLayout.groupDir(target.dir).deleteRecursively()
                    }

                    runCatching { onGroupRemoved(groupId) }
                    _uiState.update {
                        it.copy(
                            joinedGroups = nextRegistry.groups,
                            groupMemberCounts = it.groupMemberCounts - groupId,
                            destination = if (wasActive) WorkspaceDestination.Home else it.destination,
                            isEditingNote = !wasActive && it.isEditingNote,
                        )
                    }

                    if (wasActive) {
                        if (nextActive != null) {
                            val identity = _uiState.value.deviceIdentity
                                ?: withContext(Dispatchers.IO) { storageLayout.loadOrCreateDeviceIdentity() }
                            openGroupLocked(nextActive, identity)
                        } else {
                            assetMetasByLowerPath.clear()
                            localAssetPathsByLower.clear()
                            folderIconsByDir.clear()
                            latestFingerprints = emptyMap()
                            noteIdsByLowerPath = emptyMap()
                            _uiState.update {
                                it.copy(
                                    activeGroupId = null,
                                    activeGroupName = "",
                                    roster = null,
                                    notesMap = emptyMap(),
                                    createdAtByPath = emptyMap(),
                                    updatedAtByPath = emptyMap(),
                                    pathMetadata = PathMetadataStore(),
                                    unseenPaths = emptySet(),
                                    hasUnseenContacts = false,
                                    index = WorkspaceIndex(emptyList(), emptyList(), emptyList()),
                                    sidebarTree = emptyList(),
                                    viewSummaries = emptyList(),
                                    pinnedItems = emptyList(),
                                    fileViews = emptyMap(),
                                    pinnedPaths = emptyList(),
                                    linkedDevices = emptyList(),
                                    syncStatus = SyncStatus.LOCAL_ONLY,
                                    syncSnapshot = null,
                                    collaborators = emptyList(),
                                    statusBanner = null,
                                )
                            }
                        }
                    }
                }
            } catch (t: Throwable) {
                setError(t.message ?: "Couldn't leave group.")
            } finally {
                _uiState.update { it.copy(isBusy = false) }
            }
        }
    }

    fun renameGroup(newName: String, onResult: (Boolean) -> Unit = {}) {
        val trimmed = newName.trim()
        if (trimmed.isEmpty() || trimmed.toByteArray(Charsets.UTF_8).size > MAX_NAME_UTF8_BYTES) {
            setError("Enter a workspace name (1–120 bytes).")
            onResult(false)
            return
        }
        scope.launch {
            try {
                storeMutex.withLock {
                    val notes = activeNotes ?: return@withLock
                    val gid = _uiState.value.activeGroupId ?: return@withLock
                    withContext(Dispatchers.IO) {
                        notes.renameGroup(trimmed)
                        notes.nudgeSync()
                    }
                    reloadActiveStateLocked(notes, gid, trimmed)
                }
                onResult(true)
            } catch (t: Throwable) {
                setError("Couldn't rename group.")
                onResult(false)
            }
        }
    }

    fun updateProfile(displayName: String, avatarBytes: ByteArray?, onResult: (Boolean) -> Unit = {}) {
        val trimmed = displayName.trim()
        if (trimmed.isEmpty() || trimmed.toByteArray(Charsets.UTF_8).size > MAX_NAME_UTF8_BYTES) {
            setError("Enter a display name (1–120 bytes).")
            onResult(false)
            return
        }
        if (avatarBytes != null && (avatarBytes.isEmpty() || avatarBytes.size > MAX_AVATAR_HARD_BYTES)) {
            setError("Profile photo must be 128 KiB or smaller.")
            onResult(false)
            return
        }
        scope.launch {
            try {
                storeMutex.withLock {
                    val activeId = _uiState.value.activeGroupId
                    val groups = _uiState.value.joinedGroups
                    withContext(Dispatchers.IO) {
                        storageLayout.saveProfile(UserProfile(displayName = trimmed))
                        storageLayout.saveProfileAvatar(avatarBytes)

                        val notes = activeNotes
                        if (notes != null) {
                            notes.setDisplayName(trimmed)
                            notes.setAvatar(avatarBytes)
                            notes.nudgeSync()
                        }
                        // Propagate name & avatar across all other joined groups
                        for (entry in groups) {
                            if (entry.id == activeId) continue
                            val sqlitePath = storageLayout.workspaceSqlitePath(entry.dir)
                            if (File(sqlitePath).exists()) {
                                runCatching {
                                    LocalNotes.open(sqlitePath).use { otherNotes ->
                                        otherNotes.setDisplayName(trimmed)
                                        otherNotes.setAvatar(avatarBytes)
                                    }
                                }
                            }
                        }
                    }

                    val notes = activeNotes
                    if (notes != null && activeId != null) {
                        reloadActiveStateLocked(notes, activeId, _uiState.value.activeGroupName)
                        updatePresenceLocked()
                    } else {
                        _uiState.update {
                            it.copy(displayName = trimmed, avatarBytes = avatarBytes)
                        }
                    }
                }
                onResult(true)
            } catch (t: Throwable) {
                setError("Couldn't update your profile.")
                onResult(false)
            }
        }
    }

    fun updateProfileAvatarFromUri(uri: Uri, onResult: (Boolean) -> Unit = {}) {
        scope.launch {
            val bytes = withContext(Dispatchers.IO) {
                processAvatarFromUri(context, uri)
            }
            if (bytes == null) {
                setError("Couldn't process that photo. Try another image.")
                onResult(false)
                return@launch
            }
            val currentName = _uiState.value.resolvedDisplayName
            updateProfile(currentName, bytes, onResult)
        }
    }

    suspend fun issueInviteUrl(recipientName: String): Result<String> {
        val trimmed = recipientName.trim()
        if (trimmed.isEmpty() || trimmed.toByteArray(Charsets.UTF_8).size > MAX_NAME_UTF8_BYTES) {
            return Result.failure(IllegalArgumentException("Enter a valid recipient name."))
        }
        return runCatching {
            storeMutex.withLock {
                val notes = activeNotes ?: throw IllegalStateException("No active group")
                val token = withContext(Dispatchers.IO) {
                    notes.issueInvite(trimmed)
                }
                val gid = _uiState.value.activeGroupId
                if (gid != null) {
                    reloadActiveStateLocked(notes, gid, _uiState.value.activeGroupName)
                }
                NotesInviteLinkParser.buildInviteHttpsUrl(token)
            }
        }
    }

    fun removeMember(personId: String) {
        scope.launch {
            try {
                storeMutex.withLock {
                    val notes = activeNotes ?: return@withLock
                    val gid = _uiState.value.activeGroupId ?: return@withLock
                    withContext(Dispatchers.IO) {
                        notes.removeMember(personId)
                        notes.nudgeSync()
                    }
                    reloadActiveStateLocked(notes, gid, _uiState.value.activeGroupName)
                }
            } catch (_: Throwable) {
                setError("Couldn't remove member. Try again.")
            }
        }
    }

    fun setMemberHidden(personId: String, hidden: Boolean) {
        val groupId = _uiState.value.activeGroupId ?: return
        scope.launch {
            try {
                storeMutex.withLock {
                    val state = _uiState.value
                    if (state.activeGroupId != groupId || !state.canMutateGroupSettings) return@withLock
                    val roster = state.roster ?: return@withLock
                    val member = roster.memberById(personId) ?: return@withLock
                    if (!member.active || member.id == roster.currentMemberId || member.hidden == hidden) return@withLock
                    val notes = activeNotes ?: return@withLock
                    withContext(Dispatchers.IO) { notes.setMemberHidden(personId, hidden) }
                    reloadActiveStateLocked(notes, groupId, state.activeGroupName)
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                setError("Couldn't update member visibility. Try again.")
            }
        }
    }

    fun setAutoHidePropertyKeys(keys: List<String>) {
        val cleaned = keys.map { it.trim() }.filter { it.isNotEmpty() }.distinctBy { it.lowercase(Locale.ROOT) }
        scope.launch {
            try {
                storeMutex.withLock {
                    val notes = activeNotes ?: return@withLock
                    val gid = _uiState.value.activeGroupId ?: return@withLock
                    withContext(Dispatchers.IO) {
                        notes.setAutoHideProperties(cleaned)
                        notes.nudgeSync()
                    }
                    reloadActiveStateLocked(notes, gid, _uiState.value.activeGroupName)
                }
            } catch (_: Throwable) {
                setError("Couldn't update group properties.")
            }
        }
    }

    suspend fun startPairingHost(): Result<PairingHostSession> {
        return runCatching {
            storeMutex.withLock {
                val notes = activeNotes ?: throw IllegalStateException("No active group")
                val activeId = _uiState.value.activeGroupId
                val inactivePaths = withContext(Dispatchers.IO) {
                    _uiState.value.joinedGroups
                        .filter { it.id != activeId }
                        .map { storageLayout.workspaceSqlitePath(it.dir) }
                }
                val host = DevicePairingClient.startHost(
                    activeGroup = notes,
                    inactiveStatePaths = inactivePaths,
                    displayName = _uiState.value.resolvedDisplayName,
                    avatar = _uiState.value.avatarBytes,
                    localFixture = localFixture,
                )
                val url = NotesInviteLinkParser.buildPairHttpsUrl(host.pairingToken())
                PairingHostSession(host = host, pairingUrl = url)
            }
        }
    }

    fun refreshAfterPairingHost() {
        scope.launch {
            storeMutex.withLock {
                val notes = activeNotes ?: return@withLock
                val gid = _uiState.value.activeGroupId ?: return@withLock
                reloadActiveStateLocked(notes, gid, _uiState.value.activeGroupName)
            }
        }
    }

    fun refreshLinkedDevices() {
        scope.launch {
            storeMutex.withLock {
                val notes = activeNotes
                val gid = _uiState.value.activeGroupId
                val groups = _uiState.value.joinedGroups
                val devices = loadLinkedDevicesInternal(
                    activeNotes = notes,
                    activeGroupId = gid,
                    joinedGroups = groups,
                    identity = _uiState.value.deviceIdentity,
                )
                _uiState.update { it.copy(linkedDevices = devices) }
            }
        }
    }

    fun removeLinkedDevice(device: LinkedDeviceSummary) {
        if (device.isCurrentDevice) return
        scope.launch {
            try {
                storeMutex.withLock {
                    val activeId = _uiState.value.activeGroupId
                    val groups = _uiState.value.joinedGroups
                    val notes = activeNotes
                    val targetDeviceId: String?
                    val targetEndpoint: String?
                    when (device.key) {
                        is LinkedDeviceSummary.DeviceKey.DeviceId -> {
                            targetDeviceId = device.key.id
                            targetEndpoint = null
                        }
                        is LinkedDeviceSummary.DeviceKey.LegacyEndpoint -> {
                            targetDeviceId = null
                            targetEndpoint = device.key.endpoint
                        }
                    }

                    for (entry in groups) {
                        if (entry.id !in device.groupIds) continue
                        if (entry.id == activeId && notes != null) {
                            withContext(Dispatchers.IO) {
                                notes.removeDevice(targetDeviceId, targetEndpoint)
                                notes.nudgeSync()
                            }
                        } else {
                            val statePath = withContext(Dispatchers.IO) {
                                storageLayout.workspaceSqlitePath(entry.dir)
                            }
                            DevicePairingClient.removeDevice(
                                statePath = statePath,
                                deviceId = targetDeviceId,
                                endpoint = targetEndpoint,
                            )
                        }
                    }

                    if (notes != null && activeId != null) {
                        reloadActiveStateLocked(notes, activeId, _uiState.value.activeGroupName)
                    } else {
                        val updatedDevices = loadLinkedDevicesInternal(
                            activeNotes = notes,
                            activeGroupId = activeId,
                            joinedGroups = groups,
                            identity = _uiState.value.deviceIdentity,
                        )
                        _uiState.update { it.copy(linkedDevices = updatedDevices) }
                    }
                }
            } catch (_: Throwable) {
                setError("Couldn't remove that device. Try again.")
            }
        }
    }

    private suspend fun loadLinkedDevicesInternal(
        activeNotes: LocalNotes?,
        activeGroupId: String?,
        joinedGroups: List<JoinedGroupEntry>,
        identity: DeviceIdentity?,
    ): List<LinkedDeviceSummary> = withContext(Dispatchers.IO) {
        val perGroup = mutableListOf<Pair<String, List<PeerDevice>>>()
        for (entry in joinedGroups) {
            val devices = if (entry.id == activeGroupId && activeNotes != null) {
                runCatching { activeNotes.linkedDevices() }.getOrDefault(emptyList())
            } else {
                val path = storageLayout.workspaceSqlitePath(entry.dir)
                runCatching { DevicePairingClient.linkedDevices(path) }.getOrDefault(emptyList())
            }
            perGroup.add(entry.id to devices)
        }
        if (perGroup.isEmpty() && activeNotes != null && activeGroupId != null) {
            val devices = runCatching { activeNotes.linkedDevices() }.getOrDefault(emptyList())
            perGroup.add(activeGroupId to devices)
        }
        aggregateDevices(perGroup, identity)
    }

    fun selectDestination(dest: WorkspaceDestination) {
        val groupId = _uiState.value.activeGroupId
        scope.launch {
            storeMutex.withLock {
                if (_uiState.value.activeGroupId != groupId) return@withLock
                val previous = _uiState.value.destination
                if (previous != dest) {
                    navigateLocked(dest) { left ->
                        rememberNavigation(navigationBack, left)
                        navigationForward.clear()
                    }
                }
            }
        }
    }

    fun navigateBack() = traverseHistory(back = true)

    fun navigateForward() = traverseHistory(back = false)

    private fun traverseHistory(back: Boolean) {
        val groupId = _uiState.value.activeGroupId
        scope.launch {
            storeMutex.withLock {
                if (_uiState.value.activeGroupId != groupId) return@withLock
                val source = if (back) navigationBack else navigationForward
                val target = if (back) navigationForward else navigationBack
                val entry = source.lastOrNull() ?: if (back) WorkspaceDestination.Home else return@withLock
                val previous = _uiState.value.destination
                if (entry == previous) return@withLock
                navigateLocked(entry) { left ->
                    source.removeLastOrNull()
                    rememberNavigation(target, left)
                }
            }
        }
    }

    private fun rememberNavigation(history: ArrayDeque<WorkspaceDestination>, destination: WorkspaceDestination) {
        val entry = when (destination) {
            is WorkspaceDestination.Draft -> destination.persistedPath?.let { WorkspaceDestination.Note(it) } ?: return
            else -> destination
        }
        if (history.size >= 100) history.removeFirst()
        history.addLast(entry)
    }

    private suspend fun navigateLocked(
        dest: WorkspaceDestination,
        didLeave: (WorkspaceDestination) -> Unit,
    ): Boolean {
        if (!flushEditorLocked(leaving = true)) return false
        acknowledgedEditorDraft = null
        val previous = _uiState.value.destination
        val previousPath = previous.activeNotePath
        val path = dest.activeNotePath
        val editing = (dest as? WorkspaceDestination.Note)?.startInEditing == true
        editingForPresence = editing && path != null && _uiState.value.canMutateGroupSettings
        _uiState.update { it.copy(destination = dest, isEditingNote = dest is WorkspaceDestination.Draft || editingForPresence) }
        didLeave(previous)
        if (path != null) {
            if (path != previousPath) {
                withContext(Dispatchers.IO) {
                    runCatching { quickOpenHistoryStore?.recordOpen(path) }
                }
            }
            markNoteSeenLocked(path)
        }
        openPathForPresence = path
        updatePresenceLocked()
        return true
    }

    fun openLogicalPath(logicalPath: String, onResolved: (Boolean) -> Unit = {}) {
        val groupId = _uiState.value.activeGroupId
        if (logicalPath.isBlank() || groupId == null) {
            onResolved(false)
            return
        }
        scope.launch {
            val resolved = pluginHost.resolvePath(logicalPath)
            if (groupId != _uiState.value.activeGroupId) return@launch
            when (resolved) {
                is uniffi.notes_peer.FfiResolvedPath.Loro -> openNote(resolved.storagePath)
                is uniffi.notes_peer.FfiResolvedPath.Plugin ->
                    selectDestination(WorkspaceDestination.PluginPath(resolved.logicalPath))
                is uniffi.notes_peer.FfiResolvedPath.UnavailablePlugin ->
                    selectDestination(WorkspaceDestination.PluginPath(resolved.logicalPath))
                else -> {
                    onResolved(false)
                    return@launch
                }
            }
            onResolved(true)
        }
    }

    fun openNote(path: String, startInEditing: Boolean = false) {
        val normalized = normalizeNotePath(path) ?: WorkspacePath.normalize(path) ?: path
        selectDestination(WorkspaceDestination.Note(normalized, startInEditing = startInEditing))
    }

    fun setEditingMode(editing: Boolean, onFinished: () -> Unit = {}) {
        val note = activeEditorNote() ?: return
        scope.launch {
            storeMutex.withLock {
                if (activeEditorNote() != note) return@withLock
                if (!editing && !flushEditorLocked(leaving = true, explicit = true)) return@withLock
                setEditorModeLocked(editing)
                updatePresenceLocked()
                onFinished()
            }
        }
    }

    private fun setEditorModeLocked(editing: Boolean) {
        if (!editing) acknowledgedEditorDraft = null
        val path = _uiState.value.destination.activeNotePath
        openPathForPresence = path
        editingForPresence = editing && path != null && _uiState.value.canMutateGroupSettings
        _uiState.update { it.copy(isEditingNote = (editing && it.destination is WorkspaceDestination.Draft) || editingForPresence) }
    }

    private fun activeEditorNote(): EditorNote? {
        val state = _uiState.value
        val groupId = state.activeGroupId ?: return null
        val identity = (state.destination as? WorkspaceDestination.Draft)?.draft?.id
            ?: state.destination.activeNotePath ?: return null
        return EditorNote(groupId, identity)
    }

    fun stageEditorDraft(groupId: String?, identity: String, base: String, markdown: String) {
        val note = activeEditorNote() ?: return
        val state = _uiState.value
        if (note.groupId != groupId || note.identity != identity || state.isBusy || !state.canMutateGroupSettings) return
        val newNote = state.destination as? WorkspaceDestination.Draft
        val committedSource = newNote?.persistedPath?.let(state.notesMap::get)
        val previous = editorDraft?.takeIf { it.note == note }
        // An input callback may still carry the snapshot from before our own save.
        // Match that exact source and keep the peer’s compare-and-save check in force.
        val acknowledgedBase = acknowledgedEditorDraft
            ?.takeIf { it.note == note && it.base == base }
            ?.markdown
        val draft = EditorDraft(note, previous?.base ?: committedSource ?: acknowledgedBase ?: base, markdown)
        if (draft == previous) return
        editorDraft = draft
        draftAutosave?.cancel()
        draftAutosave = scope.launch {
            if (newNote == null || committedSource != null) delay(400)
            else if (!newNote.draft.shouldSaveImmediately(markdown)) delay(750)
            scope.launch {
                storeMutex.withLock {
                    if (editorDraft == draft) flushEditorLocked()
                }
            }
        }
    }

    private suspend fun flushEditorLocked(leaving: Boolean = false, explicit: Boolean = false): Boolean {
        val note = activeEditorNote() ?: return editorDraft == null
        val peer = activeNotes ?: return editorDraft == null
        try {
            while (true) {
                val state = _uiState.value
                val destination = state.destination as? WorkspaceDestination.Draft
                val path = state.destination.activeNotePath
                val draft = editorDraft
                if (draft != null) {
                    check(draft.note == note)
                    if (draft.markdown == draft.base) {
                        editorDraft = null
                        continue
                    }
                    if (!state.canMutateGroupSettings) {
                        showEditorSaveIssue(draft, "This note is read-only. You can copy your draft before leaving.")
                        return false
                    }
                    if (path == null && destination != null) {
                        if (!destination.draft.shouldCommit(draft.markdown, force = leaving || explicit)) {
                            if (leaving) editorDraft = null
                            return true
                        }
                        createDraftNoteLocked(peer, note, destination, draft, state)
                        continue
                    }
                    checkNotNull(path)
                    val markdown = draft.markdown
                    val saved = withContext(Dispatchers.IO) {
                        peer.saveNoteIfUnchanged(path, draft.base, markdown).saved
                    }
                    if (!saved) {
                        val stillExists = _uiState.value.notesMap.containsKey(path)
                        val message = if (stillExists) "This note changed on another device." else "This note was deleted."
                        showEditorSaveIssue(draft, "$message Copy your draft to keep your edits.")
                        return false
                    }
                    editedSinceSave = note
                    acknowledgeEditorSave(destination, draft, markdown)
                    withContext(Dispatchers.IO) { runCatching { peer.nudgeSync() } }
                    reloadActiveStateLocked(peer, note.groupId, state.activeGroupName)
                    continue
                }
                if (path != null && leaving && (explicit || editedSinceSave == note) &&
                    state.syncStatus != SyncStatus.APPROVAL_REQUIRED &&
                    state.notesMap.containsKey(path)
                ) {
                    withContext(Dispatchers.IO) {
                        peer.markNoteSaved(path)
                        runCatching { peer.nudgeSync() }
                    }
                    editedSinceSave = null
                    if (editorDraft != null) continue
                }
                return true
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            val draft = editorDraft
            if (draft != null) {
                showEditorSaveIssue(draft, "Couldn’t save the note. You can keep editing and try again, or copy your draft.")
            } else {
                setError("Couldn’t finish saving the note. Try again.")
            }
            return false
        }
    }

    private suspend fun createDraftNoteLocked(
        peer: LocalNotes,
        note: EditorNote,
        destination: WorkspaceDestination.Draft,
        pending: EditorDraft,
        state: WorkspaceUiState,
    ) {
        val draft = destination.draft
        val markdown = pending.markdown
        val path = withContext(Dispatchers.IO) {
            val created = peer.createDraft(draft.directory, draft.explicitPath, draft.slugFor(markdown), markdown)
            peer.publishDraft(created.path, null).note.path
        }
        val persisted = destination.copy(persistedPath = path)
        editedSinceSave = note
        openPathForPresence = path
        editingForPresence = _uiState.value.isEditingNote
        acknowledgeEditorSave(persisted, pending, markdown)
        withContext(Dispatchers.IO) {
            runCatching { quickOpenHistoryStore?.recordOpen(path) }
            runCatching { peer.nudgeSync() }
        }
        reloadActiveStateLocked(peer, note.groupId, state.activeGroupName)
        updatePresenceLocked()
    }

    private fun optimisticLoroMetadata(state: WorkspaceUiState, path: String): PathMetadataStore {
        val nowMs = System.currentTimeMillis()
        val isNewPath = !state.notesMap.containsKey(path)
        val existing = state.pathMetadata.fields(path).associateBy { it.key }
        val createdAtMs = (existing["created_at"]?.value as? PathMetadataValue.Date)?.epochMs
            ?: state.createdAtByPath[path]?.takeIf { it > 0L }
            ?: nowMs
        val existingCreator = existing["created_by"]?.value as? PathMetadataValue.Person
        val currentMember = state.roster?.currentMember
        val currentName = currentMember?.name?.trim()?.takeIf { it.isNotEmpty() }
        val (createdById, createdByName) = when {
            isNewPath -> currentMember?.id to currentName
            existingCreator != null -> existingCreator.id to existingCreator.name
            else -> null to null
        }
        val fields = PathMetadataStore.loroFields(
            createdAtMs = createdAtMs,
            createdById = createdById,
            createdByName = createdByName,
            updatedAtMs = nowMs,
            updatedById = currentMember?.id,
            updatedByName = currentName,
        )
        return state.pathMetadata.update(path, PathMetadataSource.Loro, fields)
    }

    private fun acknowledgeEditorSave(destination: WorkspaceDestination.Draft?, draft: EditorDraft, markdown: String) {
        acknowledgedEditorDraft = draft
        editorDraft = editorDraft?.takeUnless { it === draft }?.copy(base = markdown)
        _uiState.update { state ->
            val savedPath = destination?.persistedPath ?: state.destination.activeNotePath
            val nextMetadata = if (savedPath != null) optimisticLoroMetadata(state, savedPath) else state.pathMetadata
            if (destination == null) state.copy(editorSaveIssue = null, pathMetadata = nextMetadata) else state.copy(
                destination = destination.copy(acknowledgedSource = draft.markdown),
                notesMap = state.notesMap + (checkNotNull(destination.persistedPath) to markdown),
                pathMetadata = nextMetadata,
                editorSaveIssue = null,
            )
        }
    }

    private fun showEditorSaveIssue(draft: EditorDraft, message: String) {
        _uiState.update { it.copy(editorSaveIssue = EditorSaveIssue(draft.markdown, message)) }
    }

    fun dismissEditorSaveIssue() {
        _uiState.update { it.copy(editorSaveIssue = null) }
    }

    fun discardEditorDraft(issue: EditorSaveIssue) {
        scope.launch {
            storeMutex.withLock {
                val draft = editorDraft ?: return@withLock
                if (_uiState.value.editorSaveIssue != issue || draft.markdown != issue.markdown) return@withLock
                draftAutosave?.cancel()
                editorDraft = null
                editedSinceSave = null
                setEditorModeLocked(false)
                activeNotes?.let { notes ->
                    runCatching { reloadActiveStateLocked(notes, draft.note.groupId, _uiState.value.activeGroupName) }
                }
                val current = _uiState.value.destination
                val destination = if (current is WorkspaceDestination.Draft && current.persistedPath == null) {
                    navigationBack.removeLastOrNull() ?: WorkspaceDestination.Home
                } else current
                _uiState.update {
                    it.copy(editorSaveIssue = null, editorGeneration = it.editorGeneration + 1, destination = destination)
                }
                openPathForPresence = _uiState.value.destination.activeNotePath
                updatePresenceLocked()
            }
        }
    }

    private suspend fun updatePresenceLocked() {
        val coord = activeCoordinator ?: return
        val name = _uiState.value.resolvedDisplayName
        val openNoteId = openPathForPresence?.lowercase(Locale.ROOT)?.let { noteIdsByLowerPath[it] }
        runCatching {
            coord.setOpenNote(
                noteId = openNoteId,
                displayName = name,
                editing = editingForPresence,
            )
        }
    }

    private suspend fun markNoteSeenLocked(rawPath: String) {
        val lower = rawPath.lowercase(Locale.ROOT)
        val fp = latestFingerprints[lower] ?: return
        val store = seenChangeStore ?: return
        val changed = withContext(Dispatchers.IO) { store.markSeen(listOf(fp)) }
        if (changed || lower in _uiState.value.unseenPaths) {
            val nextUnseen = _uiState.value.unseenPaths - lower
            val hasUnseenContacts = nextUnseen.isNotEmpty() && _uiState.value.index.entries.any {
                it.isContact && it.path.lowercase(Locale.ROOT) in nextUnseen
            }
            _uiState.update { current ->
                current.copy(
                    unseenPaths = nextUnseen,
                    hasUnseenContacts = hasUnseenContacts,
                )
            }
        }
    }

    fun markNotesSeen(paths: List<String>) {
        if (paths.isEmpty()) return
        scope.launch {
            storeMutex.withLock {
                val matched = paths.mapNotNull { latestFingerprints[it.lowercase(Locale.ROOT)] }
                if (matched.isEmpty()) return@withLock
                withContext(Dispatchers.IO) {
                    seenChangeStore?.markSeen(matched)
                }
                val removedLower = matched.map { it.path.lowercase(Locale.ROOT) }.toSet()
                val nextUnseen = _uiState.value.unseenPaths - removedLower
                val hasUnseenContacts = nextUnseen.isNotEmpty() && _uiState.value.index.entries.any {
                    it.isContact && it.path.lowercase(Locale.ROOT) in nextUnseen
                }
                _uiState.update { current ->
                    current.copy(
                        unseenPaths = nextUnseen,
                        hasUnseenContacts = hasUnseenContacts,
                    )
                }
            }
        }
    }

    fun saveNote(rawPath: String, markdown: String) {
        val sourceGroupId = _uiState.value.activeGroupId ?: return
        val path = normalizeNotePath(rawPath) ?: WorkspacePath.normalize(rawPath) ?: return
        val existing = _uiState.value.notesMap[path]
        if (existing == markdown) return
        scope.launch {
            try {
                storeMutex.withLock {
                    if (_uiState.value.activeGroupId != sourceGroupId) return@withLock
                    val latestExisting = _uiState.value.notesMap[path]
                    if (latestExisting == markdown) return@withLock
                    val notes = activeNotes ?: return@withLock
                    val gid = _uiState.value.activeGroupId ?: return@withLock
                    _uiState.update { it.copy(pathMetadata = optimisticLoroMetadata(it, path)) }
                    withContext(Dispatchers.IO) {
                        notes.saveNote(path, markdown)
                        notes.nudgeSync()
                    }
                    reloadActiveStateLocked(notes, gid, _uiState.value.activeGroupName)
                }
            } catch (_: Throwable) {
                setError("Couldn't save note.")
            }
        }
    }

    fun createNote(inDirectory: String = "", exactPath: String? = null) {
        if (exactPath == null) {
            openNoteDraft(NewNoteDraft(directory = inDirectory.trim('/')))
            return
        }
        val normalized = WorkspacePath.normalize(exactPath)
        if (normalized == null) {
            setError("Invalid note path.")
            return
        }
        val existing = _uiState.value.notesMap.keys.firstOrNull { it.equals(normalized, ignoreCase = true) }
        if (existing != null) openNote(existing) else openNoteDraft(NewNoteDraft.forPath(normalized))
    }

    fun openNoteDraft(draft: NewNoteDraft) {
        if (!_uiState.value.canMutateGroupSettings) return
        selectDestination(WorkspaceDestination.Draft(draft))
    }

    /** Returns the new checkbox location only after the checked write succeeds. */
    suspend fun toggleWorkspaceChecklist(
        groupId: String?,
        rawPath: String,
        expectedSource: String,
        lineLocation: Int,
    ): Int? {
        val path = normalizeNotePath(rawPath) ?: WorkspacePath.normalize(rawPath) ?: return null
        return toggleChecklist(groupId, path, null, expectedSource, lineLocation)
    }

    suspend fun toggleEditorChecklist(groupId: String?, identity: String, expectedSource: String, lineLocation: Int): Int? =
        toggleChecklist(groupId, null, identity, expectedSource, lineLocation)

    private suspend fun toggleChecklist(
        groupId: String?,
        storagePath: String?,
        editorIdentity: String?,
        expectedSource: String,
        lineLocation: Int,
    ): Int? {
        return try {
            storeMutex.withLock {
                val state = _uiState.value
                if (groupId == null || groupId != state.activeGroupId || !state.canMutateGroupSettings) {
                    return@withLock null
                }
                val peer = activeNotes ?: return@withLock null
                val activePath = state.destination.activeNotePath
                val note = activeEditorNote()?.takeIf {
                    if (editorIdentity == null) storagePath == activePath else it.identity == editorIdentity
                }
                if (editorIdentity != null && note == null) return@withLock null
                val path = storagePath ?: activePath
                val persisted = path?.let(state.notesMap::get)
                    ?: (state.destination as? WorkspaceDestination.Draft)?.draft?.initialMarkdown?.takeIf { note != null }
                    ?: return@withLock null
                val draft = editorDraft?.takeIf { note != null && it.note == note }
                val current = draft?.markdown ?: persisted
                if (expectedSource != current && expectedSource != persisted && expectedSource != draft?.base) {
                    return@withLock null
                }
                val doc = NoteDocument(current)
                val targetBlock = MarkdownBlocks.parse(doc.body).firstOrNull { block ->
                    block.isChecklist && block.rawRange.start == lineLocation
                }
                val linkTarget = targetBlock?.linkTarget
                val linkedTargetPath = if (path != null && linkTarget != null) {
                    state.index.notePaths.existingLink(linkTarget, path)
                        ?.takeIf { !it.equals(path, ignoreCase = true) && state.notesMap.containsKey(it) }
                } else {
                    null
                }
                if (linkedTargetPath != null && targetBlock != null) {
                    if (note != null) {
                        draftAutosave?.cancel()
                        if (!flushEditorLocked()) return@withLock null
                    }
                    val latestTarget = _uiState.value.notesMap[linkedTargetPath] ?: return@withLock null
                    val currentChecked = uniffi.notes_peer.readCheckedProperty(latestTarget)
                        ?: targetBlock.isChecked
                    val updatedTarget = uniffi.notes_peer.setCheckedProperty(latestTarget, !currentChecked)
                    if (!saveCheckedNoteLocked(peer, groupId, linkedTargetPath, latestTarget, updatedTarget)) {
                        return@withLock null
                    }
                    return@withLock lineLocation
                }
                val mutation = MarkdownBlocks.checkedChecklistToggle(
                    expectedBody = if (current == expectedSource) doc.body else NoteDocument(expectedSource).body,
                    currentBody = doc.body,
                    lineLocation = lineLocation,
                ) ?: return@withLock null
                val updated = doc.replacingBody(mutation.body)
                if (note != null) {
                    draftAutosave?.cancel()
                    editorDraft = EditorDraft(note, draft?.base ?: persisted, updated)
                    if (!flushEditorLocked()) return@withLock null
                } else if (path == null || !saveCheckedNoteLocked(peer, groupId, path, persisted, updated)) {
                    return@withLock null
                }
                mutation.movedToLine
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            setError("Couldn’t update the checklist. Try again.")
            null
        }
    }

    fun togglePin(rawPath: String) {
        val path = normalizeNotePath(rawPath) ?: WorkspacePath.normalize(rawPath) ?: return
        val groupId = _uiState.value.activeGroupId ?: return
        scope.launch {
            try {
                storeMutex.withLock {
                    val state = _uiState.value
                    if (state.activeGroupId != groupId || path !in state.notesMap) return@withLock
                    val notes = activeNotes ?: return@withLock
                    withContext(Dispatchers.IO) {
                        notes.setLayoutNotePinned(io.f7z.spiti.domain.views.WorkspaceLayoutDefaults.DEFAULT_ID, path, !state.isPinned(path))
                    }
                    reloadActiveStateLocked(notes, groupId, state.activeGroupName)
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                setError("Couldn't update the pin. Try again.")
            }
        }
    }

    fun setArchived(path: String, archived: Boolean) {
        val groupId = _uiState.value.activeGroupId ?: return
        scope.launch {
            try {
                storeMutex.withLock {
                    val state = _uiState.value
                    if (state.activeGroupId != groupId || !state.canMutateGroupSettings) return@withLock
                    if (!flushEditorLocked(leaving = true)) return@withLock
                    val latest = _uiState.value
                    val source = latest.notesMap[path] ?: return@withLock
                    val doc = NoteDocument(source)
                    val updated = doc.settingArchived(archived)
                    if (updated == source) return@withLock
                    val notes = activeNotes ?: return@withLock
                    val saved = withContext(Dispatchers.IO) {
                        notes.saveNoteIfUnchanged(path, source, updated).saved
                    }
                    if (!saved) {
                        setError("This note changed. Open the latest copy and try again.")
                        return@withLock
                    }
                    _uiState.update { it.copy(pathMetadata = optimisticLoroMetadata(it, path)) }
                    withContext(Dispatchers.IO) { notes.nudgeSync() }
                    reloadActiveStateLocked(notes, groupId, latest.activeGroupName)
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                setError("Couldn't update the archive. Try again.")
            }
        }
    }

    fun canDeleteNote(path: String, state: WorkspaceUiState = _uiState.value): Boolean =
        state.canMutateGroupSettings && state.notesMap.containsKey(path)

    fun deleteNotes(rawPaths: List<String>) {
        val state = _uiState.value
        val gid = state.activeGroupId ?: return
        val initialDeletable = rawPaths.mapNotNull { normalizeNotePath(it) ?: WorkspacePath.normalize(it) }
            .distinct()
            .filter { canDeleteNote(it, state) }
        if (initialDeletable.isEmpty()) return

        scope.launch {
            try {
                storeMutex.withLock {
                    val current = _uiState.value
                    if (current.activeGroupId != gid) return@withLock
                    val deletable = initialDeletable.filter { canDeleteNote(it, current) }
                    if (deletable.isEmpty()) return@withLock
                    val notes = activeNotes ?: return@withLock
                    withContext(Dispatchers.IO) {
                        notes.deleteNotesWithAssets(paths = deletable)
                        notes.nudgeSync()
                    }
                    val activePath = _uiState.value.destination.activeNotePath
                    if (activePath != null && deletable.any { it.equals(activePath, ignoreCase = true) }) {
                        _uiState.update {
                            it.copy(destination = WorkspaceDestination.Home, isEditingNote = false)
                        }
                    }
                    reloadActiveStateLocked(notes, gid, _uiState.value.activeGroupName)
                }
            } catch (_: Throwable) {
                setError("Couldn't delete notes.")
            }
        }
    }

    fun moveNode(node: WorkspaceSidebarNode, toDirectory: String) {
        if (!WorkspaceSidebarTree.canMove(node, toDirectory)) return
        scope.launch {
            try {
                storeMutex.withLock {
                    val notes = activeNotes ?: return@withLock
                    val gid = _uiState.value.activeGroupId ?: return@withLock
                    val destDir = toDirectory.trim('/')
                    val sourceDir = if (node.isDirectory) node.childDirectory.trim('/') else null
                    val sourceNotePath = node.notePath
                    if (node.isDirectory && sourceDir.isNullOrEmpty()) return@withLock
                    if (!node.isDirectory && sourceNotePath.isEmpty()) return@withLock

                    val preMoveFingerprints = latestFingerprints
                    val preMoveUnseen = _uiState.value.unseenPaths

                    val (moveResult, afterNotes) = withContext(Dispatchers.IO) {
                        val moved = notes.moveNoteTree(
                            sourceNotePath = sourceNotePath,
                            sourceDir = sourceDir,
                            isDirectory = node.isDirectory,
                            destDir = destDir,
                        )
                        notes.nudgeSync()
                        moved to notes.localEditorSnapshot().notes
                    }
                    val pathMapping = moveResult.noteMapping
                    val byLowerAfter = afterNotes.associateBy { it.path.lowercase(Locale.ROOT) }
                    withContext(Dispatchers.IO) {
                        for ((oldPath, newPath) in pathMapping) {
                            val lowerOld = oldPath.lowercase(Locale.ROOT)
                            val newNote = byLowerAfter[newPath.lowercase(Locale.ROOT)] ?: continue
                            seenChangeStore?.recordLocalMove(
                                oldNoteId = preMoveFingerprints[lowerOld]?.noteId,
                                wasUnseen = lowerOld in preMoveUnseen,
                                newNote = SeenNoteFingerprint(
                                    noteId = newNote.noteId,
                                    path = newNote.path,
                                    remoteVersion = newNote.remoteVersion,
                                    contentHash = newNote.contentHash,
                                ),
                            )
                        }
                    }

                    val activePath = _uiState.value.destination.activeNotePath
                    val remappedDest = activePath?.let { pathMapping[it] }?.let { WorkspaceDestination.Note(it) }
                    if (remappedDest != null) {
                        _uiState.update { it.copy(destination = remappedDest) }
                    }
                    reloadActiveStateLocked(notes, gid, _uiState.value.activeGroupName)
                }
            } catch (_: Throwable) {
                setError("Couldn't move note.")
            }
        }
    }

    private fun projectPluginProperties(
        index: WorkspaceIndex,
        plugins: Map<String, LivePluginProperties>,
    ): WorkspaceIndex {
        val rows = mutableMapOf<String, MutableMap<String, ObservedProperty>>()
        for (plugin in plugins.toSortedMap().values) {
            for ((path, properties) in plugin.rows) {
                val row = rows.getOrPut(path) { mutableMapOf() }
                for ((key, value) in properties) row.putIfAbsent(key, value)
            }
        }
        val available = plugins.values.flatMap { it.availableKeys }.toSet()
        return index.withLiveProperties(rows, available)
    }

    private fun displayObservedProperty(observation: ObservedProperty): String {
        if (observation.isHistory && observation.type == PropertyType.ENTITY_MEMBER) {
            return (PropertySchema.parseValue(observation.raw, observation.type) as? ParsedPropertyValue.EntityMember)
                ?.fallbackName.orEmpty()
        }
        return observation.raw
    }

    private fun buildViewEvalOptions(
        liveProperties: Map<String, LivePluginProperties>,
        unseenPaths: Set<String>,
        groupPresenceByPath: Map<String, NotePresenceSummary>,
        extraSearch: String = "",
        stickyRetention: ViewStickyRetention.Input? = null,
        excludingHostPath: String? = null,
    ): ViewEvalOptions {
        val mergedLive = mutableMapOf<String, MutableMap<String, ObservedProperty>>()
        val availableKeys = linkedSetOf<String>()
        for (bundle in liveProperties.values) {
            availableKeys.addAll(bundle.availableKeys)
            for ((path, props) in bundle.rows) {
                mergedLive.getOrPut(path) { mutableMapOf() }.putAll(props)
            }
        }
        return ViewEvalOptions(
            extraSearchText = extraSearch,
            presenceOverride = groupPresenceByPath.takeIf { it.isNotEmpty() },
            liveProperties = mergedLive,
            availableLivePropertyKeys = availableKeys,
            unseenPaths = unseenPaths,
            excludingHostPath = excludingHostPath,
            stickyRetention = stickyRetention,
        )
    }

    fun evaluateView(
        view: WorkspaceView,
        extraSearch: String = "",
        stickyRetention: ViewStickyRetention.Input? = null,
    ): ViewEvaluationResult {
        val notes = activeNotes ?: return ViewEvaluationResult.EMPTY
        val state = _uiState.value
        val options = buildViewEvalOptions(
            liveProperties = state.livePluginProperties,
            unseenPaths = state.unseenPaths,
            groupPresenceByPath = state.groupPresenceByPath,
            extraSearch = extraSearch,
            stickyRetention = stickyRetention,
        )
        return ViewEngineBridge.evaluateView(notes, view, options)
    }

    fun resolveViewForExecution(view: WorkspaceView): ViewResolution {
        val notes = activeNotes ?: return ViewResolution.Resolved(view)
        val state = _uiState.value
        val options = buildViewEvalOptions(
            liveProperties = state.livePluginProperties,
            unseenPaths = state.unseenPaths,
            groupPresenceByPath = state.groupPresenceByPath,
        )
        val saved = state.viewDefinitionForStorage(view.id)
        val extendsTarget = view.extendsPath?.trim()?.takeIf(String::isNotEmpty)
        return if (saved != null && saved == view) {
            ViewEngineBridge.resolveViewAtPath(notes, view.id, options)
        } else if (extendsTarget != null) {
            val baseLimit = state.index.notePaths
                .existingDocumentReference(extendsTarget, view.id)
                ?.let(state::viewDefinitionForStorage)
                ?.sort?.limit
            ViewEngineBridge.resolveDraftView(notes, view, options, baseViewLimit = baseLimit)
        } else {
            val result = ViewEngineBridge.evaluateView(notes, view, options)
            val err = result.executionError
            if (err != null) ViewResolution.InvalidDefinition(err)
            else ViewResolution.Resolved(view)
        }
    }

    fun evaluateViewAtPath(viewPath: String): Result<ResolvedViewEvaluation> {
        val notes = activeNotes ?: return Result.failure(IllegalStateException("Workspace is not open."))
        val state = _uiState.value
        val options = buildViewEvalOptions(
            liveProperties = state.livePluginProperties,
            unseenPaths = state.unseenPaths,
            groupPresenceByPath = state.groupPresenceByPath,
        )
        return ViewEngineBridge.evaluateViewAtPath(notes, viewPath, options)
    }

    fun evaluateInlineView(hostPath: String, blockJson: String): Result<ResolvedViewEvaluation> {
        val notes = activeNotes ?: return Result.failure(IllegalStateException("Workspace is not open."))
        val state = _uiState.value
        val options = buildViewEvalOptions(
            liveProperties = state.livePluginProperties,
            unseenPaths = state.unseenPaths,
            groupPresenceByPath = state.groupPresenceByPath,
            excludingHostPath = hostPath,
        )
        return ViewEngineBridge.evaluateInlineView(notes, hostPath, blockJson, options)
    }

    fun quickSearch(query: String): List<QuickOpenItem> {
        val state = _uiState.value
        return QuickOpenRanker.rank(
            rawQuery = query,
            entries = state.index.entries,
            history = quickOpenHistory(),
        )
    }

    fun quickOpenHistory(): Map<String, QuickOpenHistoryEntry> =
        quickOpenHistoryStore?.entries.orEmpty()

    fun localAssetFile(rawPath: String): File? {
        val normalized = WorkspacePath.normalizeAsset(rawPath) ?: return null
        val lower = normalized.lowercase(Locale.ROOT)
        localAssetPathsByLower[lower]?.let { existing ->
            val file = File(existing)
            if (file.exists() && file.isFile) return file
        }
        val notes = activeNotes ?: return null
        val materialized = runCatching { notes.localAssetPath(normalized) }.getOrNull() ?: return null
        localAssetPathsByLower[lower] = materialized
        val file = File(materialized)
        return file.takeIf { it.exists() && it.isFile }
    }

    fun assetMeta(rawPath: String): PeerAssetMeta? {
        val normalized = WorkspacePath.normalizeAsset(rawPath) ?: return null
        return assetMetasByLowerPath[normalized.lowercase(Locale.ROOT)]
    }

    fun resolveWorkspacePinnedCommands(
        scopePath: String,
        inheritedOnly: Boolean = false,
    ): List<ResolvedPinnedCommand> {
        val state = _uiState.value
        if (state.activeGroupId == null) return emptyList()
        val ancestors = logicalPathAncestors(scopePath).map { PinnedCommandPathIdentity(it.authoredPath, it.comparisonKey) }
        val pins = PathPinnedCommands.resolve(ancestors, state.sharedPathSettings)
        if (!inheritedOnly) return pins
        val current = ancestors.lastOrNull() ?: return emptyList()
        return pins.filter { it.definedAt.comparisonKey != current.comparisonKey }
    }

    fun isPinnedCommandDirectoryValid(anchor: String, target: String): Boolean =
        currentPathResolver().resolveActionDirectory(anchor, target) != null

    fun resolvePinnedCommandDirectory(anchor: String, target: String): String? =
        currentPathResolver().resolveActionDirectory(anchor, target)

    private fun currentPathResolver(): LogicalPathResolver {
        val state = _uiState.value
        val key = state.notesMap.keys to state.assetRevision
        cachedResolver?.let { existing ->
            if (cachedResolverKey == key) return existing
        }
        val resolver = LogicalPathResolver(
            existingStoragePaths = state.notesMap.keys.sorted(),
            existingAssetPaths = assetMetasByLowerPath.values.map { it.path }.sorted(),
        )
        cachedResolverKey = key
        cachedResolver = resolver
        return resolver
    }

    fun resolveEmbedAsset(rawTarget: String, fromSourcePath: String): String? =
        currentPathResolver().resolveEmbedAsset(rawTarget = rawTarget, fromStoragePath = fromSourcePath)

    fun logicalPathForStorage(storagePath: String): String? =
        runCatching { currentPathResolver().logicalPathForStorage(storagePath) }.getOrNull()

    fun attachmentKind(rawPath: String): PeerAttachmentKind = classifyAttachmentKind(rawPath)

    fun readAssetBytes(rawPath: String): ByteArray? {
        val file = localAssetFile(rawPath) ?: return null
        return runCatching { file.readBytes() }.getOrNull()
    }

    fun activeLocalNotesOrNull(): LocalNotes? = activeNotes

    fun activeGroupDirOrNull(): File? = activeGroupDir?.let { storageLayout.groupDir(it) }

    suspend fun createLinkedCompanion(
        groupId: String?,
        parentPath: String,
        expectedParent: String,
        title: String,
        updateParent: (relativePath: String) -> String,
    ): Boolean = storeMutex.withLock {
        val note = activeEditorNote() ?: return@withLock false
        val state = _uiState.value
        if (note.groupId != groupId || _uiState.value.destination.activeNotePath != parentPath || !state.canMutateGroupSettings ||
            !flushEditorLocked()
        ) return@withLock false
        val latest = _uiState.value
        if (latest.notesMap[parentPath] != expectedParent) return@withLock false
        val peer = activeNotes ?: return@withLock false
        val childPath = availablePath(latest.index.notePaths.companionDirectory(parentPath), suggestedNoteSlug(title, "note"), latest.notesMap.keys)
        val relativePath = WorkspacePath.relativeLink(parentPath, childPath)
        val created = withContext(Dispatchers.IO) {
            peer.createLinkedNoteIfUnchanged(
                PeerNoteWrite(parentPath, updateParent(relativePath)),
                expectedParent,
                PeerNoteWrite(childPath, "# $title\n"),
            ).saved
        }
        if (created) {
            editedSinceSave = note
            withContext(Dispatchers.IO) { runCatching { peer.nudgeSync() } }
            reloadActiveStateLocked(peer, note.groupId, latest.activeGroupName)
        }
        created
    }

    fun saveLinkedNote(
        groupId: String?,
        result: PromotedSubNoteResult,
        onFinished: (Boolean) -> Unit = {},
    ) {
        val parentPath = normalizeNotePath(result.parentPath)
        val childPath = normalizeNotePath(result.childPath)
        if (groupId == null || parentPath == null || childPath == null) {
            onFinished(false)
            return
        }
        scope.launch {
            val saved = try {
                storeMutex.withLock {
                    val state = _uiState.value
                    val notes = activeNotes ?: return@withLock false
                    val expected = result.expectedParentMarkdown
                    if (state.activeGroupId != groupId || !state.canMutateGroupSettings ||
                        !flushEditorLocked()
                    ) return@withLock false
                    val created = withContext(Dispatchers.IO) {
                        notes.createLinkedNoteIfUnchanged(
                            PeerNoteWrite(parentPath, result.parentMarkdown),
                            expected,
                            PeerNoteWrite(childPath, result.childMarkdown),
                        ).saved
                    }
                    if (created) {
                        val editor = activeEditorNote()
                        if (editor == EditorNote(groupId, parentPath)) editedSinceSave = editor
                        withContext(Dispatchers.IO) { runCatching { notes.nudgeSync() } }
                        try {
                            reloadActiveStateLocked(notes, groupId, state.activeGroupName)
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            setError("The linked note was saved. Refresh the household to see it.")
                        }
                    }
                    created
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                false
            }
            if (!saved) setError("Couldn’t save the linked note. The parent or destination might have changed.")
            onFinished(saved)
        }
    }

    suspend fun importAttachmentFromFile(
        file: File,
        originalFilename: String,
        forNotePath: String,
    ): Pair<String, String>? {
        val normalizedNote = normalizeNotePath(forNotePath) ?: WorkspacePath.normalize(forNotePath) ?: return null
        return try {
            storeMutex.withLock {
                val notes = activeNotes ?: return@withLock null
                val result = withContext(Dispatchers.IO) {
                    val contentHash = hashFileBlake3(file.absolutePath)
                    val companionDir = currentPathResolver()
                        .mappings()
                        .firstOrNull { it.storagePath.equals(normalizedNote, ignoreCase = true) }
                        ?.companionDir
                        ?: ""
                    val proposedPath = proposeAssetPath(
                        companionDir = companionDir,
                        originalFilename = originalFilename,
                        existing = assetMetasByLowerPath.values.toList(),
                        newBlake3Hash = contentHash,
                    ) ?: return@withContext null
                    val meta = notes.importAssetFromFile(srcFilePath = file.absolutePath, targetAssetPath = proposedPath)
                    val localPath = meta.localPath ?: notes.localAssetPath(meta.path)
                    notes.nudgeSync()
                    Triple(meta, localPath, formatMarkdownDestination(WorkspacePath.relativeLink(normalizedNote, meta.path)))
                } ?: return@withLock null
                val (meta, localPath, dest) = result
                val lower = meta.path.lowercase(Locale.ROOT)
                assetMetasByLowerPath[lower] = meta
                if (localPath != null) {
                    localAssetPathsByLower[lower] = localPath
                }
                cachedResolver = null
                _uiState.update { it.copy(assetRevision = it.assetRevision + 1) }
                val label = if (classifyAttachmentKind(meta.path) == PeerAttachmentKind.IMAGE) {
                    "Photo"
                } else {
                    meta.path.substringAfterLast('/')
                }
                meta.path to "![$label]($dest)"
            }
        } catch (_: Throwable) {
            setError("Couldn't save attachment.")
            null
        }
    }

    fun updatePresenceSelection(start: Int?, end: Int?) {
        scope.launch {
            val notes = activeNotes ?: return@launch
            withContext(Dispatchers.IO) {
                runCatching {
                    notes.updatePresenceSelection(
                        start = start?.takeIf { it >= 0 }?.toUInt(),
                        end = end?.takeIf { it >= 0 }?.toUInt(),
                    )
                }
            }
        }
    }

    suspend fun loadNoteChanges(rawPath: String): List<NoteChangeEntry> {
        val path = normalizeNotePath(rawPath) ?: WorkspacePath.normalize(rawPath) ?: return emptyList()
        val notes = activeNotes ?: return emptyList()
        val state = _uiState.value
        return withContext(Dispatchers.IO) {
            val raw = runCatching { notes.noteChanges(path) }.getOrDefault(emptyList())
            mapPeerNoteChanges(
                rawChanges = raw,
                localDisplayName = state.resolvedDisplayName,
                roster = state.roster,
            )
        }
    }

    fun restoreNoteVersion(rawPath: String, markdown: String) {
        val path = normalizeNotePath(rawPath) ?: WorkspacePath.normalize(rawPath) ?: return
        scope.launch {
            try {
                storeMutex.withLock {
                    val notes = activeNotes ?: return@withLock
                    val gid = _uiState.value.activeGroupId ?: return@withLock
                    withContext(Dispatchers.IO) {
                        notes.restoreNote(path, markdown)
                        notes.nudgeSync()
                    }
                    reloadActiveStateLocked(notes, gid, _uiState.value.activeGroupName)
                }
            } catch (_: Throwable) {
                setError("Couldn't restore note version.")
            }
        }
    }

    fun upsertView(view: WorkspaceView) {
        val state = _uiState.value
        val groupId = state.activeGroupId ?: return
        val expected = state.allViews.firstOrNull { it.id == view.id }
        val expectedSource = expected?.let { state.notesMap[it.id] }
        scope.launch {
            saveView(groupId, view, expected, expectedSource)?.let(::setError)
        }
    }

    suspend fun saveView(
        groupId: String?,
        view: WorkspaceView,
        expected: WorkspaceView?,
        expectedSource: String?,
    ): String? = try {
        storeMutex.withLock {
            val state = _uiState.value
            val notes = activeNotes
            if (groupId == null || state.activeGroupId != groupId || notes == null || !state.canMutateGroupSettings) {
                return@withLock "This household is read-only."
            }
            val current = state.allViews.firstOrNull { it.id == view.id }
            if (current != expected || state.notesMap[view.id] != expectedSource) {
                return@withLock "This view changed. Your draft is still open."
            }
            val saved = withContext(Dispatchers.IO) {
                val path = if (expectedSource != null) view.id else availablePath(
                    "views", suggestedNoteSlug(view.title, "note"), state.notesMap.keys,
                )
                val markdown = ViewDocument.serialize(view.copy(id = path), expectedSource)
                val accepted = when {
                    expectedSource == null -> notes.createNoteIfAbsent(path, markdown).saved
                    expectedSource == markdown -> true
                    else -> notes.saveNoteIfUnchanged(path, expectedSource, markdown).saved
                }
                if (accepted) {
                    if (view.isPinned != state.isPinned(path)) notes.setLayoutNotePinned(io.f7z.spiti.domain.views.WorkspaceLayoutDefaults.DEFAULT_ID, path, view.isPinned)
                    runCatching { notes.nudgeSync() }
                }
                accepted
            }
            reloadActiveStateLocked(notes, groupId, state.activeGroupName)
            if (saved) null else "This view changed. Your draft is still open."
        }
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        "Couldn’t save the view. Your draft is still open."
    }

    fun deleteView(view: WorkspaceView) {
        val origin = _uiState.value
        val groupId = origin.activeGroupId ?: return
        val expectedSource = origin.notesMap[view.id] ?: return
        if (origin.allViews.none { it == view }) return
        scope.launch {
            try {
                storeMutex.withLock {
                    val state = _uiState.value
                    val notes = activeNotes ?: return@withLock
                    if (state.activeGroupId != groupId || !state.canMutateGroupSettings) return@withLock
                    val current = state.allViews.firstOrNull { it.id == view.id }
                    if (current != view || state.notesMap[view.id] != expectedSource) {
                        setError("This view changed. Open the latest copy and try again.")
                        return@withLock
                    }
                    val deleted = withContext(Dispatchers.IO) {
                        if (state.fileViews[view.id.lowercase(Locale.ROOT)]?.id != view.id ||
                            !notes.deleteNoteIfUnchanged(view.id, expectedSource)
                        ) return@withContext false
                        runCatching { notes.nudgeSync() }
                        true
                    }
                    if (!deleted) {
                        reloadActiveStateLocked(notes, groupId, state.activeGroupName)
                        setError("This view changed. Open the latest copy and try again.")
                        return@withLock
                    }
                    val activeDest = _uiState.value.destination
                    if (activeDest is WorkspaceDestination.Note && activeDest.path.equals(view.id, ignoreCase = true)) {
                        _uiState.update { it.copy(destination = WorkspaceDestination.Home, isEditingNote = false) }
                    }
                    reloadActiveStateLocked(notes, groupId, state.activeGroupName)
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                setError("Couldn't delete view.")
            }
        }
    }

    fun updateLocalSettings(next: LocalSettingsDocument) {
        scope.launch {
            try {
                storeMutex.withLock {
                    withContext(Dispatchers.IO) {
                        localSettingsStore.save(next)
                    }
                    _uiState.update { it.copy(localSettings = next) }
                    val notes = activeNotes
                    val gid = _uiState.value.activeGroupId
                    if (notes != null && gid != null) {
                        reloadActiveStateLocked(notes, gid, _uiState.value.activeGroupName)
                    }
                }
            } catch (_: Throwable) {
                setError("Couldn't save appearance settings.")
            }
        }
    }

    fun updateSharedPathSettings(
        updates: Map<String, SettingsNode?>,
        expectedGroupId: String? = _uiState.value.activeGroupId,
    ) {
        if (updates.isEmpty()) return
        updatePathSettings(expectedGroupId) { notes ->
            for ((scopePath, node) in updates) {
                notes.setPathSettings(scopePath, node?.takeUnless { it.isEmpty }?.toJsonString())
            }
            notes.nudgeSync()
            true
        }
    }

    fun updateFolderSort(target: SettingsPathTarget, sort: SortSpec, expectedGroupId: String?) =
        updatePathSettings(expectedGroupId) { notes ->
            val settings = notes.pathSettings()
            val updates = LayeredSettingsResolver.updatedSharedDirectoryNodes(
                value = sort,
                getter = SettingsNode::folderSort,
                setter = SettingsNode::withFolderSort,
                defaultValue = SortSpec.DEFAULT_FOLDER,
                target = target,
                shared = settings.mapValues { (_, json) -> checkNotNull(SettingsNode.fromJson(json)) },
            )
            updates.entries.all { (path, node) ->
                notes.setPathSettingsIfUnchanged(path, settings[path], node?.toJsonString())
            }
        }

    private fun updatePathSettings(
        expectedGroupId: String?,
        update: (LocalNotes) -> Boolean,
    ) {
        val groupId = expectedGroupId ?: return
        scope.launch {
            try {
                storeMutex.withLock {
                    val state = _uiState.value
                    if (state.activeGroupId != groupId || !state.canMutateGroupSettings) return@withLock
                    val notes = activeNotes ?: return@withLock
                    val saved = withContext(Dispatchers.IO) { update(notes) }
                    reloadActiveStateLocked(notes, groupId, state.activeGroupName)
                    if (!saved) setError("Folder settings changed. Open the latest settings and try again.")
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                setError("Couldn't update shared folder settings.")
            }
        }
    }

    fun recentSearchesStoreOrNull(): RecentSearchesStore? = recentSearchesStore

    fun recordRecentSearch(entry: RecentSearchEntry) {
        scope.launch {
            withContext(Dispatchers.IO) {
                runCatching { recentSearchesStore?.record(entry) }
            }
        }
    }

    fun deleteRecentSearch(id: String) {
        scope.launch {
            withContext(Dispatchers.IO) {
                runCatching { recentSearchesStore?.delete(id) }
            }
        }
    }

    fun clearRecentSearches() {
        scope.launch {
            withContext(Dispatchers.IO) {
                runCatching { recentSearchesStore?.clear() }
            }
        }
    }

    fun createNoteAtPath(path: String, markdown: String): String? {
        val normalized = normalizeNotePath(path) ?: WorkspacePath.normalize(path)
            ?: return "Invalid note path."
        val state = _uiState.value
        val groupId = state.activeGroupId ?: return "Open a group to create a note."
        if (state.notesMap.keys.any { it.equals(normalized, ignoreCase = true) }) {
            return "A note already exists at $normalized."
        }
        scope.launch {
            try {
                if (!createNoteIfAbsent(groupId, normalized, markdown)) setError("A note already exists at $normalized.")
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                setError("Couldn't create the note. Try again.")
            }
        }
        return null
    }

    suspend fun createNoteIfAbsent(groupId: String, path: String, markdown: String): Boolean =
        storeMutex.withLock {
            val state = _uiState.value
            check(state.activeGroupId == groupId && state.canMutateGroupSettings)
            val normalized = normalizeNotePath(path) ?: error("Invalid note path")
            val notes = checkNotNull(activeNotes)
            val created = withContext(Dispatchers.IO) { notes.createNoteIfAbsent(normalized, markdown).saved }
            if (created) {
                withContext(Dispatchers.IO) { runCatching { notes.nudgeSync() } }
                reloadActiveStateLocked(notes, groupId, state.activeGroupName)
            }
            created
        }

    suspend fun saveNoteIfUnchanged(groupId: String?, path: String, expected: String, markdown: String): Boolean {
        return try {
            storeMutex.withLock {
                val state = _uiState.value
                if (groupId == null || state.activeGroupId != groupId || !state.canMutateGroupSettings) return@withLock false
                val notes = activeNotes ?: return@withLock false
                if (state.destination.activeNotePath == path && editorDraft != null) return@withLock false
                if (expected == markdown) return@withLock state.notesMap[path] == expected
                saveCheckedNoteLocked(notes, groupId, path, expected, markdown)
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            false
        }
    }

    private suspend fun saveCheckedNoteLocked(
        notes: LocalNotes,
        groupId: String,
        path: String,
        expected: String,
        markdown: String,
    ): Boolean {
        val saved = withContext(Dispatchers.IO) { notes.saveNoteIfUnchanged(path, expected, markdown).saved }
        if (!saved) return false
        _uiState.update { it.copy(pathMetadata = optimisticLoroMetadata(it, path)) }
        withContext(Dispatchers.IO) { runCatching { notes.nudgeSync() } }
        reloadActiveStateLocked(notes, groupId, _uiState.value.activeGroupName)
        return true
    }

    fun clearError() {
        _uiState.update { it.copy(errorMessage = null) }
    }

    fun clearStatusBanner() {
        _uiState.update { it.copy(statusBanner = null) }
    }

    private fun setError(message: String) {
        _uiState.update { it.copy(errorMessage = message) }
    }

    companion object {
        private const val MAX_INACTIVE_GROUPS = 3
        const val MAX_NAME_UTF8_BYTES = 120
        const val AVATAR_MAX_DIMENSION = 256
        const val AVATAR_TARGET_MAX_BYTES = 120_000
        const val MAX_AVATAR_HARD_BYTES = 128 * 1024
        val DEFAULT_AUTO_HIDE_KEYS = listOf("short-description", "description")

        fun processAvatarFromUri(context: Context, uri: Uri): ByteArray? {
            return runCatching {
                val source = ImageDecoder.createSource(context.contentResolver, uri)
                val decoded = ImageDecoder.decodeBitmap(source) { decoder, _, _ ->
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                }
                prepareAvatarJpeg(decoded)
            }.getOrNull()
        }

        fun prepareAvatarJpeg(bitmap: Bitmap): ByteArray? {
            if (bitmap.width <= 0 || bitmap.height <= 0) return null
            val side = minOf(bitmap.width, bitmap.height)
            val x = (bitmap.width - side) / 2
            val y = (bitmap.height - side) / 2
            val square = Bitmap.createBitmap(bitmap, x, y, side, side)
            val targetSide = minOf(side, AVATAR_MAX_DIMENSION).coerceAtLeast(1)
            val scaled = if (square.width == targetSide && square.height == targetSide) {
                square
            } else {
                Bitmap.createScaledBitmap(square, targetSide, targetSide, true)
            }
            val qualities = intArrayOf(82, 72, 60, 48, 36)
            for (q in qualities) {
                val out = ByteArrayOutputStream()
                if (scaled.compress(Bitmap.CompressFormat.JPEG, q, out)) {
                    val bytes = out.toByteArray()
                    if (bytes.size <= AVATAR_TARGET_MAX_BYTES) return bytes
                }
            }
            val fallbackSide = minOf(160, targetSide)
            val smaller = Bitmap.createScaledBitmap(scaled, fallbackSide, fallbackSide, true)
            val out = ByteArrayOutputStream()
            smaller.compress(Bitmap.CompressFormat.JPEG, 45, out)
            val bytes = out.toByteArray()
            return bytes.takeIf { it.size <= MAX_AVATAR_HARD_BYTES }
        }

        private fun availablePath(directory: String, slug: String, existingPaths: Set<String>): String =
            availableNoteStoragePath(directory, slug, existingPaths.toList())

        private fun aggregateDevices(
            groups: List<Pair<String, List<PeerDevice>>>,
            identity: DeviceIdentity?,
        ): List<LinkedDeviceSummary> {
            data class Acc(
                var displayName: String? = null,
                var deviceClass: String? = null,
                var isCurrentDevice: Boolean = false,
                val groupIds: MutableList<String> = mutableListOf(),
            )
            val map = linkedMapOf<LinkedDeviceSummary.DeviceKey, Acc>()
            val localIdLower = identity?.deviceId?.lowercase(Locale.ROOT)

            for ((groupId, devices) in groups) {
                for (device in devices) {
                    val parsedId = device.deviceId?.trim()?.takeIf { it.isNotEmpty() }?.lowercase(Locale.ROOT)
                    val key = if (parsedId != null) {
                        LinkedDeviceSummary.DeviceKey.DeviceId(parsedId)
                    } else {
                        LinkedDeviceSummary.DeviceKey.LegacyEndpoint(device.endpoint)
                    }
                    val acc = map.getOrPut(key) { Acc() }
                    if (acc.displayName == null) {
                        val n = device.deviceName?.trim()
                        if (!n.isNullOrEmpty()) acc.displayName = n
                    }
                    if (acc.deviceClass == null) {
                        val c = device.deviceClass?.trim()
                        if (!c.isNullOrEmpty()) acc.deviceClass = c
                    }
                    if (device.isCurrentEndpoint || (parsedId != null && parsedId == localIdLower)) {
                        acc.isCurrentDevice = true
                    }
                    if (groupId !in acc.groupIds) {
                        acc.groupIds.add(groupId)
                    }
                }
            }

            return map.entries.map { (key, acc) ->
                val fallbackName = if (acc.isCurrentDevice && identity != null) {
                    identity.deviceName
                } else {
                    "Linked Device"
                }
                LinkedDeviceSummary(
                    key = key,
                    displayName = acc.displayName ?: fallbackName,
                    deviceClass = acc.deviceClass ?: if (acc.isCurrentDevice) identity?.deviceClass else null,
                    isCurrentDevice = acc.isCurrentDevice,
                    groupIds = acc.groupIds.toList(),
                )
            }.sortedWith { lhs, rhs ->
                if (lhs.isCurrentDevice != rhs.isCurrentDevice) {
                    if (lhs.isCurrentDevice) -1 else 1
                } else {
                    val nameCmp = lhs.displayName.compareTo(rhs.displayName, ignoreCase = true)
                    if (nameCmp != 0) nameCmp else lhs.id.compareTo(rhs.id)
                }
            }
        }
    }
}

private data class LoadedWorkspaceSnapshot(
    val savedNotes: List<PeerNote>,
    val fileVisibility: PeerFileVisibility,
    val unavailablePropertyKeys: Set<String>,
    val savedAssets: List<PeerAssetMeta>,
    val localAssetPaths: Map<String, String>,
    val folderIcons: Map<String, String>,
    val roster: HouseholdRoster?,
    val groupId: String,
    val groupName: String,
    val autoHide: List<String>,
    val rawPathSettings: Map<String, String>,
    val personLayouts: List<WorkspaceLayoutRecord>,
    val propertyRegistry: PropertyRegistry,
    val pluginOwnedPropertyDescriptors: List<FfiPluginPropertyDescriptor>,
    val syncSnapshot: PeerSyncSnapshot?,
    val profile: UserProfile,
    val avatar: ByteArray?,
    val localSettings: LocalSettingsDocument,
    val registry: GroupRegistry,
)

private fun PeerRoster.toDomainRoster(): HouseholdRoster = HouseholdRoster(
    currentMemberId = currentMemberId,
    members = members.map { p ->
        HouseholdMember(
            id = p.id,
            name = p.name,
            detail = p.detail,
            active = p.active,
            avatarBytes = p.avatar,
            endpoints = p.endpoints,
            hidden = p.hidden,
        )
    },
)

internal fun workspaceFilterDirectory(hostPath: String, logicalPathForStorage: (String) -> String?): String? =
    logicalPathForStorage(hostPath)?.let(::logicalParentPath)

internal fun bindWorkspaceFilterPath(operand: String, directory: String?): String? =
    when {
        !isExplicitRelativePath(operand) -> operand
        directory == null -> null
        else -> bindRelativeLogicalPath(operand, directory)
    }

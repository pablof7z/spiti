package io.f7z.spiti.state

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
import io.f7z.spiti.domain.markdown.ChecklistSegment
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.SegmentedDocument
import io.f7z.spiti.domain.markdown.SegmentedDocumentCodec
import io.f7z.spiti.domain.views.AppearanceSettings
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.views.LocalSettingsDocument
import io.f7z.spiti.domain.views.LocalSettingsStore
import io.f7z.spiti.domain.views.PersonalViewsStore
import io.f7z.spiti.domain.views.QuickOpenHistoryEntry
import io.f7z.spiti.domain.views.QuickOpenHistoryStore
import io.f7z.spiti.domain.views.QuickOpenItem
import io.f7z.spiti.domain.views.QuickOpenRanker
import io.f7z.spiti.domain.views.RecentSearchEntry
import io.f7z.spiti.domain.views.RecentSearchesStore
import io.f7z.spiti.domain.views.SavedView
import io.f7z.spiti.domain.views.AttachedViewSpec
import io.f7z.spiti.domain.views.SavedViewDocument
import io.f7z.spiti.domain.views.SavedViewEvaluationResult
import io.f7z.spiti.domain.views.SavedViewEvaluator
import io.f7z.spiti.domain.views.SavedViewScope
import io.f7z.spiti.domain.views.SavedViewSidebarSummary
import io.f7z.spiti.domain.views.SettingsNode
import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.NoteChangeEntry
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
import uniffi.notes_peer.DevicePairingHost
import uniffi.notes_peer.LocalNotes
import uniffi.notes_peer.PeerAsset
import uniffi.notes_peer.PeerDevice
import uniffi.notes_peer.PeerNote
import uniffi.notes_peer.PeerNoteWrite
import uniffi.notes_peer.PeerPresence
import uniffi.notes_peer.PeerRoster
import uniffi.notes_peer.PeerSyncPhase
import uniffi.notes_peer.PeerSyncSnapshot
import uniffi.notes_peer.WorkspaceException
import uniffi.notes_peer.inspectInvite
import uniffi.notes_peer.normalizeAssetPath
import uniffi.notes_peer.normalizeNotePath
import java.io.ByteArrayOutputStream
import java.io.File
import java.time.Instant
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
    data object Agent : WorkspaceDestination
    data class SavedViewDest(val viewId: String) : WorkspaceDestination
    data class Draft(
        val draft: NewNoteDraft,
        val persistedPath: String? = null,
        val acknowledgedSource: String? = null,
    ) : WorkspaceDestination
    data class Note(
        val path: String,
        val startInEditing: Boolean = false,
        val attachedViewId: String? = null,
    ) : WorkspaceDestination

    val activeNotePath: String?
        get() = when (this) {
            Home -> WorkspacePath.ROOT_README
            is Note -> path
            is Draft -> persistedPath
            Agent, is SavedViewDest -> null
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
    val notesMap: Map<String, String> = emptyMap(),
    val updatedAtByPath: Map<String, Long> = emptyMap(),
    val pendingPaths: Set<String> = emptySet(),
    val unseenPaths: Set<String> = emptySet(),
    val hasUnseenContacts: Boolean = false,
    val autoHidePropertyKeys: List<String> = WorkspaceStore.DEFAULT_AUTO_HIDE_KEYS,
    val sharedPathSettings: Map<String, SettingsNode> = emptyMap(),
    val localSettings: LocalSettingsDocument = LocalSettingsDocument(),
    val personalViews: List<SavedView> = emptyList(),
    val fileViews: Map<String, SavedView> = emptyMap(),
    val pinnedPaths: List<String> = emptyList(),
    val index: WorkspaceIndex = WorkspaceIndex(emptyList(), emptyList(), emptyList()),
    val sidebarTree: List<WorkspaceSidebarNode> = emptyList(),
    val savedViewSummaries: List<SavedViewSidebarSummary> = emptyList(),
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

    val householdSavedViews: List<SavedView>
        get() = fileViews.values.toList() + legacyHouseholdViewsForDisplay(sharedPathSettings, fileViews)

    val allSavedViews: List<SavedView>
        get() = (householdSavedViews + personalViews).distinctBy { it.id }

    fun isPinned(path: String): Boolean = pinnedPaths.any { it.equals(path, ignoreCase = true) }

    fun viewDefinition(path: String): SavedView? = fileViews[path.lowercase(Locale.ROOT)]

    fun resolvedAppearance(forNotePath: String? = destination.activeNotePath): AppearanceSettings {
        val scope = forNotePath?.let { LayeredSettingsResolver.scopePath(it) } ?: "/"
        val groupKey = activeGroupId ?: LocalSettingsDocument.LOCAL_GROUP_KEY
        return LayeredSettingsResolver.resolveAppearance(
            groupKey = groupKey,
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
            updatedAtByPath == other.updatedAtByPath &&
            pendingPaths == other.pendingPaths &&
            unseenPaths == other.unseenPaths &&
            hasUnseenContacts == other.hasUnseenContacts &&
            autoHidePropertyKeys == other.autoHidePropertyKeys &&
            sharedPathSettings == other.sharedPathSettings &&
            localSettings == other.localSettings &&
            personalViews == other.personalViews &&
            fileViews == other.fileViews &&
            pinnedPaths == other.pinnedPaths &&
            index == other.index &&
            sidebarTree == other.sidebarTree &&
            savedViewSummaries == other.savedViewSummaries &&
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
    private var draftAutosave: Job? = null
    private var editedSinceSave: EditorNote? = null

    @Volatile
    var localFixture: Boolean = false
        private set

    private var activeNotes: LocalNotes? = null
    private var activeCoordinator: WorkspaceSyncCoordinator? = null
    private var activeGroupDir: String? = null
    private var snapshotCollectJob: Job? = null
    private var collaboratorCollectJob: Job? = null
    private var seenChangeStore: SeenChangeStore? = null
    private var personalViewsStore: PersonalViewsStore? = null
    private var recentSearchesStore: RecentSearchesStore? = null
    private var quickOpenHistoryStore: QuickOpenHistoryStore? = null
    private var localSettingsStore: LocalSettingsStore = LocalSettingsStore(storageLayout.rootDir)
    private var latestFingerprints: Map<String, SeenNoteFingerprint> = emptyMap()
    private val cachedAssets = ConcurrentHashMap<String, ByteArray>()
    private val inFlightAssetFetches = ConcurrentHashMap.newKeySet<Pair<LocalNotes, String>>()
    private var isForeground: Boolean = false
    private var openPathForPresence: String? = WorkspacePath.ROOT_README
    private var editingForPresence: Boolean = false

    init {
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
            editedSinceSave = null
            this.localFixture = localFixture
            closeActiveSessionLocked()
            for (group in warmGroups.values) closePeer(group.notes, group.coordinator)
            warmGroups.clear()
            cachedAssets.clear()
            inFlightAssetFetches.clear()
            latestFingerprints = emptyMap()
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
        personalViewsStore = PersonalViewsStore(groupDirFile)
        recentSearchesStore = RecentSearchesStore(groupDirFile)
        quickOpenHistoryStore = QuickOpenHistoryStore(groupDirFile)
        cachedAssets.clear()
        inFlightAssetFetches.clear()
        latestFingerprints = emptyMap()
        indexCache = warm?.indexCache ?: WorkspaceIndex.PageCache()
        openPathForPresence = WorkspacePath.ROOT_README
        editingForPresence = false

        if (warm?.snapshot != null) {
            _uiState.update { current ->
                warm.snapshot.copy(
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
            attachActiveCoordinatorLocked(warm.coordinator)
            scope.launch {
                storeMutex.withLock {
                    if (activeNotes !== notes) return@withLock
                    runCatching {
                        reloadActiveStateLocked(notes, entry.id, entry.name)
                        markNoteSeenLocked(WorkspacePath.ROOT_README)
                    }.onFailure { setError("Couldn't refresh this group. Try again.") }
                }
            }
            return
        }

        reconcileProfileWithGroupRosterLocked(notes)
        reloadActiveStateLocked(notes, entry.id, entry.name)
        markNoteSeenLocked(WorkspacePath.ROOT_README)
        attachActiveCoordinatorLocked(warm?.coordinator ?: coordinatorFor(notes))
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
            onDataRevisionChanged = {
                scope.launch {
                    storeMutex.withLock {
                        val currentNotes = activeNotes ?: return@withLock
                        if (currentNotes === notes) {
                            val currentId = _uiState.value.activeGroupId ?: return@withLock
                            val currentName = _uiState.value.activeGroupName
                            reloadActiveStateLocked(currentNotes, currentId, currentName)
                        }
                    }
                }
            },
            onCoverageRevisionChanged = {
                scope.launch {
                    storeMutex.withLock {
                        if (activeNotes !== notes) return@withLock
                        val pending = withContext(Dispatchers.IO) {
                            runCatching { notes.pendingNotePaths().toSet() }.getOrNull()
                        } ?: return@withLock
                        val snapshot = _uiState.value.syncSnapshot ?: return@withLock
                        applySyncSnapshot(snapshot, pending)
                    }
                }
            },
        )

    private suspend fun startCoordinatorForLocked(notes: LocalNotes) {
        attachActiveCoordinatorLocked(coordinatorFor(notes))
    }

    private suspend fun attachActiveCoordinatorLocked(coord: WorkspaceSyncCoordinator) {
        activeCoordinator = coord

        snapshotCollectJob = scope.launch {
            coord.syncSnapshot.collect { snap ->
                if (snap != null) {
                    applySyncSnapshot(snap)
                }
            }
        }
        collaboratorCollectJob = scope.launch {
            coord.collaborators.collect { raw ->
                applyCollaborators(raw)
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

    private fun applySyncSnapshot(snap: PeerSyncSnapshot, pendingPaths: Set<String>? = null) {
        _uiState.update { current ->
            val pending = pendingPaths ?: current.pendingPaths
            val nextStatus = syncStatus(snap.phase, pending)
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
                pendingPaths = pending,
                statusBanner = nextBanner,
            )
        }
    }

    private fun syncStatus(phase: PeerSyncPhase, pendingPaths: Set<String>): SyncStatus = when (phase) {
        PeerSyncPhase.APPROVAL_REQUIRED -> SyncStatus.APPROVAL_REQUIRED
        PeerSyncPhase.SYNCED -> if (pendingPaths.isEmpty()) SyncStatus.SYNCED else SyncStatus.WAITING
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
    ) {
        val snapshotData = withContext(Dispatchers.IO) {
            val savedNotes = notes.notes()
            val savedAssets = runCatching { notes.assets() }.getOrDefault(emptyList())
            val roster = notes.roster()?.toDomainRoster()
            val groupId = notes.groupId() ?: fallbackGroupId
            val groupName = notes.groupName() ?: fallbackGroupName
            val autoHide = runCatching { notes.autoHideProperties() }
                .getOrDefault(DEFAULT_AUTO_HIDE_KEYS)
            val rawPathSettings = runCatching { notes.pathSettings() }.getOrDefault(emptyMap())
            val syncSnap = runCatching { notes.syncSnapshot() }.getOrNull()
            val profile = storageLayout.loadProfile()
            val avatar = storageLayout.loadProfileAvatar()
            val localSettings = localSettingsStore.load()
            val registry = storageLayout.loadGroupRegistry()
            LoadedWorkspaceSnapshot(
                savedNotes = savedNotes,
                savedAssets = savedAssets,
                roster = roster,
                groupId = groupId,
                groupName = groupName,
                autoHide = autoHide,
                rawPathSettings = rawPathSettings,
                syncSnapshot = syncSnap,
                profile = profile,
                avatar = avatar,
                localSettings = localSettings,
                registry = registry,
            )
        }

        val notesMap = LinkedHashMap<String, String>(snapshotData.savedNotes.size)
        val updatedAtMap = LinkedHashMap<String, Long>(snapshotData.savedNotes.size)
        val pending = HashSet<String>()
        val fingerprints = ArrayList<SeenNoteFingerprint>(snapshotData.savedNotes.size)
        for (n in snapshotData.savedNotes) {
            notesMap[n.path] = n.markdown
            updatedAtMap[n.path] = n.updatedAtMs
            if (n.pending) pending.add(n.path)
            fingerprints.add(
                SeenNoteFingerprint(
                    noteId = n.noteId,
                    path = n.path,
                    remoteVersion = n.remoteVersion,
                    contentHash = n.contentHash,
                )
            )
        }
        latestFingerprints = fingerprints.associateBy { it.path.lowercase(Locale.ROOT) }

        val assetChanged = withContext(Dispatchers.Default) {
            var changed = false
            val liveAssetPaths = snapshotData.savedAssets.mapTo(HashSet()) { it.path }
            for (key in cachedAssets.keys.filter { it !in liveAssetPaths }) {
                cachedAssets.remove(key)
                changed = true
            }
            for (asset in snapshotData.savedAssets) {
                val prev = cachedAssets[asset.path]
                if (prev == null || !(prev contentEquals asset.bytes)) {
                    cachedAssets[asset.path] = asset.bytes
                    changed = true
                }
            }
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
            )
            val nodes = WorkspaceSidebarTree.build(
                entries = index.entries.filterNot { it.isView || it.isArchived },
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

        val personalViews = (personalViewsStore?.views ?: emptyList()).distinctBy { it.id }
        val root = LayeredSettingsResolver.rootSharedNode(decodedPathSettings).second
        val allFileViews = withContext(Dispatchers.Default) {
            builtIndex.entries.asSequence()
                .filter { it.isView && !it.isArchived }
                .mapNotNull { entry -> SavedViewDocument.parse(entry.path, notesMap[entry.path].orEmpty()) }
                .associateBy { it.id.lowercase(Locale.ROOT) }
        }
        val legacyViews = legacyHouseholdViewsForDisplay(decodedPathSettings, allFileViews)
        val personKey = snapshotData.roster?.currentMemberId ?: LocalSettingsDocument.LOCAL_GROUP_KEY
        val personalPins = root.pinnedPathsForPerson(personKey)
            ?: (SavedViewDocument.defaultViewPaths.filter { it.lowercase(Locale.ROOT) in allFileViews } +
                builtIndex.entries.filter { it.isPinned && !it.isArchived && !it.isView }.map { it.path })
        val pinnedViews = (
            personalPins.mapNotNull { allFileViews[it.lowercase(Locale.ROOT)] }
                .mapNotNull { view ->
                    SavedViewDocument.resolve(view) { wanted -> allFileViews[wanted.lowercase(Locale.ROOT)] }
                        .resolvedView?.copy(isPinned = true)
                } + legacyViews.filter { it.isPinned } + personalViews.filter { it.isPinned }
            )
            .distinctBy { it.id }
        val evalCtx = SavedViewEvaluator.Context(
            index = builtIndex,
            textForPath = { notesMap[it] ?: "" },
            currentMemberId = snapshotData.roster?.currentMember?.id,
            unseenPaths = nextUnseen,
            roster = snapshotData.roster,
        )
        val viewSummaries = withContext(Dispatchers.Default) {
            pinnedViews.map { SavedViewEvaluator.sidebarSummary(it, evalCtx) }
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

        _uiState.update { current ->
            val nextStatus = snapshotData.syncSnapshot?.let { syncStatus(it.phase, pending) } ?: current.syncStatus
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
                updatedAtByPath = updatedAtMap,
                pendingPaths = pending,
                unseenPaths = nextUnseen,
                hasUnseenContacts = hasUnseenContacts,
                autoHidePropertyKeys = snapshotData.autoHide,
                sharedPathSettings = decodedPathSettings,
                localSettings = snapshotData.localSettings,
                personalViews = personalViews,
                fileViews = allFileViews.mapValues { (_, view) ->
                    view.copy(isPinned = personalPins.any { it.equals(view.id, ignoreCase = true) })
                },
                pinnedPaths = personalPins,
                index = builtIndex,
                sidebarTree = tree,
                savedViewSummaries = viewSummaries,
                pinnedItems = personalPins.mapNotNull(builtIndex::entry)
                    .filterNot { it.isView || it.isArchived },
                linkedDevices = devices,
                destination = safeDest,
                isEditingNote = current.isEditingNote && safeDest == current.destination,
                assetRevision = if (assetChanged) current.assetRevision + 1 else current.assetRevision,
            )
        }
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
            setError("Enter a group name and your display name.")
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
                            notes.saveNote(WorkspacePath.ROOT_README, "# $trimmedGroup\n")
                            notes.applyWorkspaceChanges(
                                SavedViewDocument.defaultViews.map { view ->
                                    PeerNoteWrite(view.id, SavedViewDocument.serialize(view))
                                },
                                emptyList(),
                            )
                            notes.setPathSettings("/", SettingsNode().withDefaultViewsSeeded(true).toJsonString())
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
                    personalViewsStore = PersonalViewsStore(groupDirFile)
                    recentSearchesStore = RecentSearchesStore(groupDirFile)
                    quickOpenHistoryStore = QuickOpenHistoryStore(groupDirFile)
                    cachedAssets.clear()
                    inFlightAssetFetches.clear()
                    latestFingerprints = emptyMap()

                    _uiState.update {
                        it.copy(
                            joinedGroups = nextRegistry.groups,
                            destination = WorkspaceDestination.Home,
                            isEditingNote = false,
                        )
                    }
                    reloadActiveStateLocked(createdNotes, realGroupId, trimmedGroup)
                    startCoordinatorForLocked(createdNotes)
                }
                onSuccess()
            } catch (t: Throwable) {
                android.util.Log.e("WorkspaceStore", "createGroup failed: ${t::class.java.name}", t)
                setError(t.message ?: "Couldn't create the group (${t::class.java.simpleName}). Try again.")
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
                    groupName = info?.groupName?.ifBlank { "this group" } ?: "this group",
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
            val targetGroupId = link.groupId
            if (targetGroupId.equals("local", ignoreCase = true)) {
                setError("This note belongs to a workspace on another device.")
                return@launch
            }
            val currentGroupId = _uiState.value.activeGroupId
            if (targetGroupId != null && !targetGroupId.equals(currentGroupId, ignoreCase = true)) {
                val entry = _uiState.value.joinedGroups.firstOrNull {
                    it.id.equals(targetGroupId, ignoreCase = true)
                }
                if (entry == null) {
                    setError("That household isn't linked on this device.")
                    return@launch
                }
                switchGroupInternal(entry.id)
                if (_uiState.value.activeGroupId != entry.id) return@launch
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
                    personalViewsStore = PersonalViewsStore(groupDirFile)
                    recentSearchesStore = RecentSearchesStore(groupDirFile)
                    quickOpenHistoryStore = QuickOpenHistoryStore(groupDirFile)
                    cachedAssets.clear()
                    inFlightAssetFetches.clear()
                    latestFingerprints = emptyMap()

                    reconcileProfileWithGroupRosterLocked(enrolledNotes)
                    _uiState.update {
                        it.copy(
                            joinedGroups = nextRegistry.groups,
                            destination = WorkspaceDestination.Home,
                            isEditingNote = false,
                        )
                    }
                    reloadActiveStateLocked(enrolledNotes, realGroupId, realGroupName)
                    startCoordinatorForLocked(enrolledNotes)
                }
                onSuccess()
            } catch (e: WorkspaceException.InvalidInvite) {
                setError("This invite is invalid or for a different workspace.")
            } catch (e: WorkspaceException.ApprovalRequired) {
                setError("This invite may have been revoked. Ask a member for a fresh invite.")
            } catch (t: Throwable) {
                setError(t.message ?: "Couldn't reach a peer in this group. Try again when a member is online.")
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
                        it.copy(statusBanner = "This device is already linked to all of those groups.")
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
                setError("Couldn't open this group. Try again.")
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
                        val localDoc = localSettingsStore.load()
                        if (localDoc.groupPaths.containsKey(groupId)) {
                            localSettingsStore.save(
                                localDoc.copy(groupPaths = localDoc.groupPaths - groupId)
                            )
                        }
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
                            cachedAssets.clear()
                            inFlightAssetFetches.clear()
                            latestFingerprints = emptyMap()
                            _uiState.update {
                                it.copy(
                                    activeGroupId = null,
                                    activeGroupName = "",
                                    roster = null,
                                    notesMap = emptyMap(),
                                    updatedAtByPath = emptyMap(),
                                    pendingPaths = emptySet(),
                                    unseenPaths = emptySet(),
                                    hasUnseenContacts = false,
                                    index = WorkspaceIndex(emptyList(), emptyList(), emptyList()),
                                    sidebarTree = emptyList(),
                                    savedViewSummaries = emptyList(),
                                    pinnedItems = emptyList(),
                                    fileViews = emptyMap(),
                                    pinnedPaths = emptyList(),
                                    personalViews = emptyList(),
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
            setError("Enter a group name (1–120 bytes).")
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
        val previous = _uiState.value.destination
        val previousPath = previous.activeNotePath
        val path = dest.activeNotePath
        val editing = (dest as? WorkspaceDestination.Note)?.startInEditing == true
        editingForPresence = editing && path != null && _uiState.value.canMutateGroupSettings &&
            !NoteDocument(_uiState.value.notesMap[path].orEmpty()).isLocked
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
        openPathForPresence = if ((dest as? WorkspaceDestination.Note)?.attachedViewId == null) path else null
        updatePresenceLocked()
        return true
    }

    fun selectAttachedView(hostPath: String, viewId: String?) {
        if (viewId == null && hostPath == WorkspacePath.ROOT_README) {
            selectDestination(WorkspaceDestination.Home)
        } else {
            selectDestination(WorkspaceDestination.Note(hostPath, attachedViewId = viewId))
        }
    }

    fun updateAttachedViews(
        hostPath: String,
        source: String,
        attachments: List<AttachedViewSpec>,
    ) {
        val next = SavedViewDocument.settingAttachedViews(source, attachments)
        saveNoteIfUnchanged(hostPath, source, next)
    }

    fun openNote(path: String, startInEditing: Boolean = false) {
        val normalized = normalizeNotePath(path) ?: WorkspacePath.normalize(path) ?: path
        val view = _uiState.value.fileViews[normalized.lowercase(Locale.ROOT)]
        val dest = when {
            view != null -> WorkspaceDestination.SavedViewDest(view.id)
            normalized.equals(WorkspacePath.ROOT_README, ignoreCase = true) -> WorkspaceDestination.Home
            else -> WorkspaceDestination.Note(normalized, startInEditing = startInEditing)
        }
        selectDestination(dest)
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
        val path = _uiState.value.destination.activeNotePath
        openPathForPresence = path
        editingForPresence = editing && path != null && _uiState.value.canMutateGroupSettings &&
            !NoteDocument(_uiState.value.notesMap[path].orEmpty()).isLocked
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
        val draft = EditorDraft(note, previous?.base ?: committedSource ?: base, markdown)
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
                    if (!state.canMutateGroupSettings || NoteDocument(draft.base).isLocked) {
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
                    val markdown = if (destination == null) draft.markdown else {
                        val base = NoteDocument(draft.base)
                        NewNoteDraft.withCreationMetadata(draft.markdown, base.createdAt, base.createdBy)
                    }
                    val saved = withContext(Dispatchers.IO) {
                        peer.saveNoteIfUnchanged(path, draft.base, markdown)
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
                    state.notesMap[path]?.let { !NoteDocument(it).isLocked } == true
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
        val creator = state.roster?.let { roster -> roster.currentMember?.reference(roster) }
        val markdown = NewNoteDraft.withCreationMetadata(pending.markdown, Instant.now(), creator)
        val knownPaths = state.notesMap.keys.toMutableSet()
        val requestedPath = draft.explicitPath
        val slug = draft.slugFor(markdown)
        val path = withContext(Dispatchers.IO) {
            repeat(32) {
                val candidate = requestedPath?.takeUnless { target -> knownPaths.any { it.equals(target, ignoreCase = true) } }
                    ?: availablePath(draft.directory, slug, knownPaths)
                val normalized = WorkspacePath.normalize(candidate) ?: error("Invalid note path")
                if (peer.createNoteIfAbsent(normalized, markdown)) return@withContext normalized
                knownPaths.add(normalized)
                knownPaths.addAll(peer.notes().map { it.path })
            }
            error("Couldn't find an unused name for the new note.")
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

    private fun acknowledgeEditorSave(destination: WorkspaceDestination.Draft?, draft: EditorDraft, markdown: String) {
        editorDraft = editorDraft?.takeUnless { it === draft }?.copy(base = markdown)
        _uiState.update { state ->
            if (destination == null) state.copy(editorSaveIssue = null) else state.copy(
                destination = destination.copy(acknowledgedSource = draft.markdown),
                notesMap = state.notesMap + (checkNotNull(destination.persistedPath) to markdown),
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
        runCatching {
            coord.setOpenNote(
                path = openPathForPresence,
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
        if (existing != null && NoteDocument(existing).isLocked) {
            setError("This note is locked. Unlock it before editing.")
            return
        }
        scope.launch {
            try {
                storeMutex.withLock {
                    if (_uiState.value.activeGroupId != sourceGroupId) return@withLock
                    val latestExisting = _uiState.value.notesMap[path]
                    if (latestExisting == markdown) return@withLock
                    if (latestExisting != null && NoteDocument(latestExisting).isLocked) {
                        setError("This note is locked. Unlock it before editing.")
                        return@withLock
                    }
                    val notes = activeNotes ?: return@withLock
                    val gid = _uiState.value.activeGroupId ?: return@withLock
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

    fun toggleChecklistItem(
        rawPath: String,
        itemId: String,
        persistedDocument: SegmentedDocument? = null,
    ) {
        val path = normalizeNotePath(rawPath) ?: WorkspacePath.normalize(rawPath) ?: return
        val currentText = _uiState.value.notesMap[path] ?: return
        val doc = NoteDocument(currentText)
        if (doc.isLocked) {
            setError("This note is locked.")
            return
        }
        val segmented = persistedDocument ?: SegmentedDocumentCodec.parse(doc.body)
        val updatedBody = SegmentedDocumentCodec.toggleAndSortChecklist(
            inBody = doc.body,
            persistedDocument = segmented,
            itemId = itemId,
        ) ?: return
        val updatedSource = doc.replacingBody(updatedBody)
        saveNote(path, updatedSource)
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
                        notes.setNotePinned(path, !state.isPinned(path), state.pinnedPaths)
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
        if (archived && path.equals(WorkspacePath.ROOT_README, ignoreCase = true)) return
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
                    if (doc.isLocked) return@withLock
                    val updated = doc.settingArchived(archived)
                    if (updated == source) return@withLock
                    val notes = activeNotes ?: return@withLock
                    val saved = withContext(Dispatchers.IO) {
                        notes.saveNoteIfUnchanged(path, source, updated)
                    }
                    if (!saved) {
                        setError("This note changed. Open the latest copy and try again.")
                        return@withLock
                    }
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

    fun toggleLock(rawPath: String) {
        val path = normalizeNotePath(rawPath) ?: WorkspacePath.normalize(rawPath) ?: return
        val currentText = _uiState.value.notesMap[path] ?: return
        val doc = NoteDocument(currentText)
        val roster = _uiState.value.roster
        val lookup = roster?.asRosterLookup()
        if (doc.isLocked && !doc.canBeUnlocked(lookup, _uiState.value.resolvedDisplayName)) {
            setError("Only the member who locked this note can unlock it.")
            return
        }
        val nextLocked = !doc.isLocked
        val byRef = if (nextLocked) {
            val currentMember = roster?.currentMember
            if (currentMember != null) currentMember.reference(roster) else _uiState.value.resolvedDisplayName
        } else {
            null
        }
        val updated = runCatching { doc.settingLocked(nextLocked, by = byRef) }.getOrNull() ?: return
        scope.launch {
            try {
                storeMutex.withLock {
                    val notes = activeNotes ?: return@withLock
                    val gid = _uiState.value.activeGroupId ?: return@withLock
                    withContext(Dispatchers.IO) {
                        notes.saveNote(path, updated)
                        notes.nudgeSync()
                    }
                    if (nextLocked) {
                        _uiState.update { it.copy(isEditingNote = false) }
                        editingForPresence = false
                        updatePresenceLocked()
                    }
                    reloadActiveStateLocked(notes, gid, _uiState.value.activeGroupName)
                }
            } catch (_: Throwable) {
                setError("Couldn't update lock state.")
            }
        }
    }

    fun deleteNotes(rawPaths: List<String>) {
        val normalizedPaths = rawPaths.mapNotNull { normalizeNotePath(it) ?: WorkspacePath.normalize(it) }
            .distinct()
        val initialDeletable = normalizedPaths.filter { path ->
            !path.equals(WorkspacePath.ROOT_README, ignoreCase = true) &&
                _uiState.value.notesMap[path]?.let { !NoteDocument(it).isLocked } == true
        }
        if (initialDeletable.isEmpty()) return

        scope.launch {
            try {
                storeMutex.withLock {
                    val currentNotesMap = _uiState.value.notesMap
                    val deletable = initialDeletable.filter { path ->
                        !path.equals(WorkspacePath.ROOT_README, ignoreCase = true) &&
                            currentNotesMap[path]?.let { !NoteDocument(it).isLocked } == true
                    }
                    if (deletable.isEmpty()) return@withLock
                    val notes = activeNotes ?: return@withLock
                    val gid = _uiState.value.activeGroupId ?: return@withLock
                    withContext(Dispatchers.IO) {
                        notes.applyWorkspaceChanges(writes = emptyList(), deletes = deletable)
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
                    val currentMap = _uiState.value.notesMap
                    val destDir = toDirectory.trim('/')
                    val lowerExisting = currentMap.keys.map { it.lowercase(Locale.ROOT) }.toSet()
                    val pathMapping = linkedMapOf<String, String>()

                    if (node.isDirectory) {
                        val sourceDir = node.childDirectory.trim('/')
                        if (sourceDir.isEmpty()) return@withLock
                        val baseName = sourceDir.substringAfterLast('/')
                        val targetDir = availableDirectory(destDir, baseName, lowerExisting)
                        val prefix = "${sourceDir.lowercase(Locale.ROOT)}/"
                        for (existingPath in currentMap.keys) {
                            if (existingPath.lowercase(Locale.ROOT).startsWith(prefix)) {
                                val suffix = existingPath.drop(sourceDir.length + 1)
                                pathMapping[existingPath] = "$targetDir/$suffix"
                            }
                        }
                    } else {
                        val sourcePath = node.notePath
                        if (sourcePath !in currentMap) return@withLock
                        val stem = WorkspacePath.fileStem(sourcePath)
                        val oldCompanion = WorkspacePath.companionDirectory(sourcePath)
                        val companionPrefix = "${oldCompanion.lowercase(Locale.ROOT)}/"
                        val children = currentMap.keys.filter { it.lowercase(Locale.ROOT).startsWith(companionPrefix) }
                        val newPath = availableNotePathForMove(destDir, stem, children.isNotEmpty(), lowerExisting)
                        pathMapping[sourcePath] = newPath
                        if (children.isNotEmpty()) {
                            val newCompanion = WorkspacePath.companionDirectory(newPath)
                            for (child in children) {
                                val suffix = child.drop(oldCompanion.length + 1)
                                pathMapping[child] = "$newCompanion/$suffix"
                            }
                        }
                    }
                    if (pathMapping.isEmpty()) return@withLock

                    val writes = mutableListOf<PeerNoteWrite>()
                    val deletes = pathMapping.keys.toList()
                    val movedOldLower = deletes.map { it.lowercase(Locale.ROOT) }.toSet()

                    for ((oldPath, newPath) in pathMapping) {
                        val original = currentMap[oldPath].orEmpty()
                        val rewritten = WorkspacePath.rewriteRelativeLinks(
                            source = original,
                            fromOldSourcePath = oldPath,
                            toNewSourcePath = newPath,
                            movedPaths = pathMapping,
                        )
                        writes.add(PeerNoteWrite(path = newPath, markdown = rewritten))
                    }
                    for ((otherPath, original) in currentMap) {
                        if (otherPath.lowercase(Locale.ROOT) in movedOldLower) continue
                        val rewritten = WorkspacePath.rewriteRelativeLinks(
                            source = original,
                            fromOldSourcePath = otherPath,
                            toNewSourcePath = otherPath,
                            movedPaths = pathMapping,
                        )
                        if (rewritten != original) {
                            writes.add(PeerNoteWrite(path = otherPath, markdown = rewritten))
                        }
                    }

                    val preMoveFingerprints = latestFingerprints
                    val preMoveUnseen = _uiState.value.unseenPaths

                    val afterNotes = withContext(Dispatchers.IO) {
                        notes.applyWorkspaceChanges(writes = writes, deletes = deletes)
                        notes.nudgeSync()
                        notes.notes()
                    }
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

    fun evaluateSavedView(view: SavedView, extraSearch: String = ""): SavedViewEvaluationResult {
        val state = _uiState.value
        val ctx = SavedViewEvaluator.Context(
            index = state.index,
            textForPath = { state.notesMap[it].orEmpty() },
            currentMemberId = state.roster?.currentMember?.id,
            unseenPaths = state.unseenPaths,
            roster = state.roster,
        )
        return SavedViewEvaluator.evaluate(view, extraSearchText = extraSearch, context = ctx)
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

    fun readAssetBytes(rawPath: String): ByteArray? {
        val normalized = WorkspacePath.normalizeAsset(rawPath) ?: return null
        cachedAssets[normalized]?.let { return it }
        val notes = activeNotes ?: return null
        val request = notes to normalized
        if (inFlightAssetFetches.add(request)) {
            scope.launch {
                try {
                    val loaded = withContext(Dispatchers.IO) {
                        val key = normalizeAssetPath(rawPath) ?: normalized
                        runCatching { notes.readAsset(key) }.getOrNull()
                    }
                    if (loaded != null && activeNotes === notes) {
                        cachedAssets[normalized] = loaded
                        _uiState.update { it.copy(assetRevision = it.assetRevision + 1) }
                    }
                } finally {
                    inFlightAssetFetches.remove(request)
                }
            }
        }
        return null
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
            NoteDocument(expectedParent).isLocked || !flushEditorLocked()
        ) return@withLock false
        val latest = _uiState.value
        if (latest.notesMap[parentPath] != expectedParent) return@withLock false
        val peer = activeNotes ?: return@withLock false
        val childPath = availablePath(latest.index.notePaths.companionDirectory(parentPath), WorkspacePath.slugify(title), latest.notesMap.keys)
        val relativePath = WorkspacePath.relativeLink(parentPath, childPath)
        val created = withContext(Dispatchers.IO) {
            peer.createLinkedNoteIfUnchanged(
                PeerNoteWrite(parentPath, updateParent(relativePath)),
                expectedParent,
                PeerNoteWrite(childPath, "# $title\n"),
            )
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
                        NoteDocument(expected).isLocked || !flushEditorLocked()
                    ) return@withLock false
                    val created = withContext(Dispatchers.IO) {
                        notes.createLinkedNoteIfUnchanged(
                            PeerNoteWrite(parentPath, result.parentMarkdown),
                            expected,
                            PeerNoteWrite(childPath, result.childMarkdown),
                        )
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

    suspend fun saveAsset(assetPath: String, bytes: ByteArray): Boolean {
        val normalized = normalizeAssetPath(assetPath) ?: WorkspacePath.normalizeAsset(assetPath) ?: return false
        return try {
            storeMutex.withLock {
                val notes = activeNotes ?: return@withLock false
                withContext(Dispatchers.IO) {
                    notes.saveAsset(normalized, bytes)
                    notes.nudgeSync()
                }
                cachedAssets[normalized] = bytes
                _uiState.update { it.copy(assetRevision = it.assetRevision + 1) }
                true
            }
        } catch (_: Throwable) {
            setError("Couldn't save attachment.")
            false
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
        val existing = _uiState.value.notesMap[path]
        if (existing != null && NoteDocument(existing).isLocked) {
            setError("This note is locked. Unlock it before restoring.")
            return
        }
        scope.launch {
            try {
                storeMutex.withLock {
                    val latestExisting = _uiState.value.notesMap[path]
                    if (latestExisting != null && NoteDocument(latestExisting).isLocked) {
                        setError("This note is locked. Unlock it before restoring.")
                        return@withLock
                    }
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

    fun upsertSavedView(view: SavedView) {
        val state = _uiState.value
        val groupId = state.activeGroupId ?: return
        val expected = state.allSavedViews.firstOrNull { it.id == view.id }
        val expectedSource = expected?.let { state.notesMap[it.id] }
        scope.launch {
            saveSavedView(groupId, view, expected, expectedSource)?.let(::setError)
        }
    }

    suspend fun saveSavedView(
        groupId: String?,
        view: SavedView,
        expected: SavedView?,
        expectedSource: String?,
    ): String? = try {
        storeMutex.withLock {
            val state = _uiState.value
            val notes = activeNotes
            if (groupId == null || state.activeGroupId != groupId || notes == null || !state.canMutateGroupSettings) {
                return@withLock "This household is read-only."
            }
            val current = state.allSavedViews.firstOrNull { it.id == view.id }
            if (current != expected || state.notesMap[view.id] != expectedSource) {
                return@withLock "This view changed. Your draft is still open."
            }
            val saved = withContext(Dispatchers.IO) {
                if (view.scope == SavedViewScope.PERSONAL) {
                    checkNotNull(personalViewsStore).upsert(view)
                    true
                } else {
                    val path = if (expectedSource != null) view.id else availablePath(
                        "views", WorkspacePath.slugify(view.title), state.notesMap.keys,
                    )
                    val markdown = SavedViewDocument.serialize(view.copy(id = path), expectedSource)
                    val accepted = when {
                        expectedSource == null -> notes.createNoteIfAbsent(path, markdown)
                        NoteDocument(expectedSource).isLocked -> false
                        expectedSource == markdown -> true
                        else -> notes.saveNoteIfUnchanged(path, expectedSource, markdown)
                    }
                    if (accepted) {
                        if (view.isPinned != state.isPinned(path)) notes.setNotePinned(path, view.isPinned, state.pinnedPaths)
                        runCatching { notes.nudgeSync() }
                    }
                    accepted
                }
            }
            reloadActiveStateLocked(notes, groupId, state.activeGroupName)
            if (saved) null else "This view changed. Your draft is still open."
        }
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        "Couldn’t save the view. Your draft is still open."
    }

    suspend fun saveAttachedViews(
        groupId: String?,
        hostPath: String,
        expectedSource: String?,
        attachments: List<AttachedViewSpec>,
    ): String? = try {
        storeMutex.withLock {
            val state = _uiState.value
            val notes = activeNotes
            if (groupId == null || state.activeGroupId != groupId || notes == null || !state.canMutateGroupSettings) {
                return@withLock "This household is read-only."
            }
            if (expectedSource == null || state.notesMap[hostPath] != expectedSource || NoteDocument(expectedSource).isLocked) {
                return@withLock "This page changed. Your view draft is still open."
            }
            val markdown = SavedViewDocument.settingAttachedViews(expectedSource, attachments)
            if (markdown == expectedSource) return@withLock null
            val saved = withContext(Dispatchers.IO) {
                notes.saveNoteIfUnchanged(hostPath, expectedSource, markdown).also { accepted ->
                    if (accepted) runCatching { notes.nudgeSync() }
                }
            }
            reloadActiveStateLocked(notes, groupId, state.activeGroupName)
            if (saved) null else "This page changed. Your view draft is still open."
        }
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        "Couldn’t save the view. Your draft is still open."
    }

    fun deleteSavedView(view: SavedView) {
        val origin = _uiState.value
        val groupId = origin.activeGroupId ?: return
        val expectedSource = origin.notesMap[view.id]
        if (origin.allSavedViews.none { it == view }) return
        scope.launch {
            try {
                storeMutex.withLock {
                    val state = _uiState.value
                    val notes = activeNotes ?: return@withLock
                    if (state.activeGroupId != groupId || !state.canMutateGroupSettings) return@withLock
                    val current = state.allSavedViews.firstOrNull { it.id == view.id }
                    if (current != view || state.notesMap[view.id] != expectedSource) {
                        setError("This view changed. Open the latest copy and try again.")
                        return@withLock
                    }
                    val currentShared = state.sharedPathSettings
                    val deleted = withContext(Dispatchers.IO) {
                        if (expectedSource != null) {
                            if (state.fileViews[view.id.lowercase(Locale.ROOT)]?.id != view.id ||
                                NoteDocument(expectedSource).isLocked ||
                                !notes.deleteNoteIfUnchanged(view.id, expectedSource)
                            ) return@withContext false
                            if (state.isPinned(view.id)) notes.setNotePinned(view.id, false, state.pinnedPaths)
                            runCatching { notes.nudgeSync() }
                        } else if (view.scope == SavedViewScope.HOUSEHOLD) {
                            val remaining = LayeredSettingsResolver.resolvedHouseholdSavedViews(currentShared)
                                .filterNot { it.id == view.id }
                            val (rootKey, rootNode) = LayeredSettingsResolver.updatedRootNodeForSavedViews(
                                views = remaining,
                                shared = currentShared,
                            )
                            notes.setPathSettings(rootKey, rootNode.toJsonString())
                            notes.nudgeSync()
                        } else {
                            checkNotNull(personalViewsStore).delete(view.id)
                        }
                        true
                    }
                    if (!deleted) {
                        reloadActiveStateLocked(notes, groupId, state.activeGroupName)
                        setError("This view changed. Open the latest copy and try again.")
                        return@withLock
                    }
                    val activeDest = _uiState.value.destination
                    if (activeDest is WorkspaceDestination.SavedViewDest && activeDest.viewId == view.id) {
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
        scopePath: String,
        node: SettingsNode?,
        expectedGroupId: String? = _uiState.value.activeGroupId,
    ) {
        val groupId = expectedGroupId ?: return
        scope.launch {
            try {
                storeMutex.withLock {
                    val state = _uiState.value
                    if (state.activeGroupId != groupId || !state.canMutateGroupSettings) return@withLock
                    val notes = activeNotes ?: return@withLock
                    val json = node?.takeUnless { it.isEmpty }?.toJsonString()
                    withContext(Dispatchers.IO) {
                        notes.setPathSettings(scopePath, json)
                        notes.nudgeSync()
                    }
                    reloadActiveStateLocked(notes, groupId, state.activeGroupName)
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
            val created = withContext(Dispatchers.IO) { notes.createNoteIfAbsent(normalized, markdown) }
            if (created) {
                withContext(Dispatchers.IO) { runCatching { notes.nudgeSync() } }
                reloadActiveStateLocked(notes, groupId, state.activeGroupName)
            }
            created
        }

    fun saveNoteIfUnchanged(path: String, expected: String, markdown: String) {
        val groupId = _uiState.value.activeGroupId ?: return
        if (NoteDocument(expected).isLocked || expected == markdown) return
        scope.launch {
            try {
                storeMutex.withLock {
                    if (_uiState.value.activeGroupId != groupId) return@withLock
                    val notes = activeNotes ?: return@withLock
                    val saved = withContext(Dispatchers.IO) {
                        notes.saveNoteIfUnchanged(path, expected, markdown)
                    }
                    if (!saved) {
                        setError("This note changed. Open the latest copy and try again.")
                        return@withLock
                    }
                    withContext(Dispatchers.IO) { notes.nudgeSync() }
                    reloadActiveStateLocked(notes, groupId, _uiState.value.activeGroupName)
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                setError("Couldn't save the note. Try again.")
            }
        }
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

        private fun availablePath(directory: String, slug: String, existingPaths: Set<String>): String {
            val prefix = if (directory.isEmpty()) "" else "$directory/"
            val lowerExisting = existingPaths.map { it.lowercase(Locale.ROOT) }.toSet()
            var candidate = "$prefix$slug.md"
            var suffix = 2
            while (candidate.lowercase(Locale.ROOT) in lowerExisting) {
                candidate = "$prefix$slug-$suffix.md"
                suffix++
            }
            return candidate
        }

        private fun availableDirectory(
            directory: String,
            name: String,
            existingLowerPaths: Set<String>,
        ): String {
            val prefix = if (directory.isEmpty()) "" else "$directory/"
            fun collides(dir: String): Boolean {
                val lower = dir.lowercase(Locale.ROOT)
                return "$lower.md" in existingLowerPaths || existingLowerPaths.any { it.startsWith("$lower/") }
            }
            var candidate = "$prefix$name"
            var suffix = 2
            while (collides(candidate)) {
                candidate = "$prefix$name-$suffix"
                suffix++
            }
            return candidate
        }

        private fun availableNotePathForMove(
            directory: String,
            stem: String,
            hasChildren: Boolean,
            existingLowerPaths: Set<String>,
        ): String {
            val prefix = if (directory.isEmpty()) "" else "$directory/"
            fun collides(candidateStem: String): Boolean {
                val file = "$prefix$candidateStem.md".lowercase(Locale.ROOT)
                if (file in existingLowerPaths) return true
                if (hasChildren) {
                    val dirPrefix = "$prefix$candidateStem/".lowercase(Locale.ROOT)
                    if (existingLowerPaths.any { it.startsWith(dirPrefix) }) return true
                }
                return false
            }
            var candidateStem = stem
            var suffix = 2
            while (collides(candidateStem)) {
                candidateStem = "$stem-$suffix"
                suffix++
            }
            return "$prefix$candidateStem.md"
        }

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
    val savedAssets: List<PeerAsset>,
    val roster: HouseholdRoster?,
    val groupId: String,
    val groupName: String,
    val autoHide: List<String>,
    val rawPathSettings: Map<String, String>,
    val syncSnapshot: PeerSyncSnapshot?,
    val profile: UserProfile,
    val avatar: ByteArray?,
    val localSettings: LocalSettingsDocument,
    val registry: GroupRegistry,
)

private fun legacyHouseholdViewsForDisplay(
    settings: Map<String, SettingsNode>,
    fileViews: Map<String, SavedView>,
): List<SavedView> {
    val root = LayeredSettingsResolver.rootSharedNode(settings).second
    if (root.savedViewsMap == null && (fileViews.isNotEmpty() || root.defaultViewsSeeded)) return emptyList()
    return LayeredSettingsResolver.resolvedHouseholdSavedViews(settings)
}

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

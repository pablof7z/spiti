package io.f7z.spiti.ui.shell

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.EditNote
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.LockOpen
import androidx.compose.material.icons.filled.Menu
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.PermanentDrawerSheet
import androidx.compose.material3.PermanentNavigationDrawer
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.rememberDrawerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.SavedView
import io.f7z.spiti.domain.workspace.NoteChangeEntry
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.state.AgentStore
import io.f7z.spiti.state.SyncStatus
import io.f7z.spiti.state.WorkspaceDestination
import io.f7z.spiti.state.WorkspaceStore
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.ui.agent.AgentSessionsScreen
import io.f7z.spiti.ui.editor.NoteChangesScreen
import io.f7z.spiti.ui.editor.NotePropertiesSheet
import io.f7z.spiti.ui.editor.PageSettingsSheet
import io.f7z.spiti.ui.editor.PendingSubNote
import io.f7z.spiti.ui.editor.PendingSubNoteEditorScreen
import io.f7z.spiti.ui.editor.SegmentedNoteEditorScreen
import io.f7z.spiti.ui.views.SavedViewScreen
import kotlinx.coroutines.launch

@Composable
fun WorkspaceShellScreen(
    store: WorkspaceStore,
    agentStore: AgentStore,
    state: WorkspaceUiState,
    onOpenSettings: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var showSearchDialog by rememberSaveable { mutableStateOf(false) }
    var searchInitialQuery by rememberSaveable { mutableStateOf("") }
    var searchInitialTags by remember { mutableStateOf<Set<String>>(emptySet()) }

    val openSearchWith: (query: String, tags: Set<String>) -> Unit = { query, tags ->
        searchInitialQuery = query
        searchInitialTags = tags
        showSearchDialog = true
    }

    BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
        val isExpandedLayout = maxWidth >= 600.dp

        if (isExpandedLayout) {
            PermanentNavigationDrawer(
                drawerContent = {
                    PermanentDrawerSheet(
                        modifier = Modifier.width(300.dp),
                    ) {
                        SidebarTreeContent(
                            state = state,
                            store = store,
                            onSelectDestination = { dest -> store.selectDestination(dest) },
                            onCreateNote = { dir -> store.createNote(inDirectory = dir) },
                            onOpenSettings = onOpenSettings,
                            onManageGroups = onOpenSettings,
                        )
                    }
                },
            ) {
                ShellMainContent(
                    store = store,
                    agentStore = agentStore,
                    state = state,
                    showMenuButton = false,
                    onOpenSidebar = {},
                    onOpenSearch = { openSearchWith("", emptySet()) },
                    onOpenSearchTag = { tag -> openSearchWith("", setOf(tag)) },
                    onOpenSettings = onOpenSettings,
                )
            }
        } else {
            val drawerState = rememberDrawerState(initialValue = DrawerValue.Closed)
            ModalNavigationDrawer(
                drawerState = drawerState,
                drawerContent = {
                    ModalDrawerSheet(
                        modifier = Modifier.width(310.dp),
                    ) {
                        SidebarTreeContent(
                            state = state,
                            store = store,
                            onSelectDestination = { dest ->
                                store.selectDestination(dest)
                                scope.launch { drawerState.close() }
                            },
                            onCreateNote = { dir ->
                                store.createNote(inDirectory = dir)
                                scope.launch { drawerState.close() }
                            },
                            onOpenSettings = {
                                scope.launch { drawerState.close() }
                                onOpenSettings()
                            },
                            onManageGroups = {
                                scope.launch { drawerState.close() }
                                onOpenSettings()
                            },
                        )
                    }
                },
            ) {
                ShellMainContent(
                    store = store,
                    agentStore = agentStore,
                    state = state,
                    showMenuButton = true,
                    onOpenSidebar = { scope.launch { drawerState.open() } },
                    onOpenSearch = { openSearchWith("", emptySet()) },
                    onOpenSearchTag = { tag -> openSearchWith("", setOf(tag)) },
                    onOpenSettings = onOpenSettings,
                )
            }
        }
    }

    if (showSearchDialog) {
        val activeFolder = state.destination.activeNotePath?.let { path ->
            if (path.equals(WorkspacePath.ROOT_README, ignoreCase = true)) {
                null
            } else {
                WorkspacePath.parentDirectory(path).ifEmpty { null }
            }
        }
        val initialRecents = remember(showSearchDialog, state.activeGroupId) {
            store.recentSearchesStoreOrNull()?.entries ?: emptyList()
        }
        val quickOpenHistory = remember(showSearchDialog, state.activeGroupId) {
            store.quickOpenHistory()
        }
        val readIconAsset = remember(store, state.activeGroupId, state.assetRevision) {
            { path: String -> store.readAssetBytes(path) }
        }
        Dialog(
            onDismissRequest = { showSearchDialog = false },
            properties = DialogProperties(usePlatformDefaultWidth = false),
        ) {
            Surface(modifier = Modifier.fillMaxSize()) {
                SearchAndQuickOpenScreen(
                    index = state.index,
                    notesMap = state.notesMap,
                    roster = state.roster,
                    unseenPaths = state.unseenPaths,
                    sidebarNodes = state.sidebarTree,
                    activeFolder = activeFolder,
                    recentSearchesStore = null,
                    recentSearches = initialRecents,
                    readIconAsset = readIconAsset,
                    quickOpenHistory = quickOpenHistory,
                    initialQuery = searchInitialQuery,
                    initialTags = searchInitialTags,
                    canMutateHouseholdViews = state.canMutateGroupSettings,
                    groupId = state.activeGroupId,
                    onOpenNote = { path ->
                        showSearchDialog = false
                        store.openNote(path)
                    },
                    onCreateNote = { path ->
                        showSearchDialog = false
                        store.createNote(title = WorkspacePath.displayName(path), exactPath = path)
                    },
                    onTogglePin = { path, _ -> store.togglePin(path) },
                    onRecordRecentSearch = { entry -> store.recordRecentSearch(entry) },
                    onDeleteRecentSearch = { id -> store.deleteRecentSearch(id) },
                    onClearRecentSearches = { store.clearRecentSearches() },
                    onSaveView = { view -> store.upsertSavedView(view) },
                    onSaveNote = { path, markdown -> store.saveNote(path, markdown) },
                    onCreateCalendarNote = { path, markdown -> store.createNoteAtPath(path, markdown) },
                    onDismiss = { showSearchDialog = false },
                )
            }
        }
    }

    val error = state.errorMessage
    if (error != null) {
        AlertDialog(
            onDismissRequest = { store.clearError() },
            title = { Text("Spiti+") },
            text = { Text(error) },
            confirmButton = {
                TextButton(onClick = { store.clearError() }) {
                    Text("OK")
                }
            },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ShellMainContent(
    store: WorkspaceStore,
    agentStore: AgentStore,
    state: WorkspaceUiState,
    showMenuButton: Boolean,
    onOpenSidebar: () -> Unit,
    onOpenSearch: () -> Unit,
    onOpenSearchTag: (String) -> Unit,
    onOpenSettings: () -> Unit,
) {
    val clipboard = LocalClipboardManager.current
    val activeNotePath = state.destination.activeNotePath
    val persistedMarkdown = activeNotePath?.let { state.notesMap[it] }.orEmpty()
    val parsedDoc = remember(persistedMarkdown) { NoteDocument(persistedMarkdown) }
    val activeView = remember(state.destination, state.allSavedViews) {
        val viewId = (state.destination as? WorkspaceDestination.SavedViewDest)?.viewId
        if (viewId != null) {
            state.allSavedViews.firstOrNull { it.id == viewId }
                ?: SavedView.defaultHouseholdViews.firstOrNull { it.id == viewId }
        } else {
            null
        }
    }

    var overflowExpanded by remember { mutableStateOf(false) }
    var showDeleteConfirm by remember { mutableStateOf(false) }
    var showPageSettings by remember { mutableStateOf(false) }
    var showPropertiesSheet by remember { mutableStateOf(false) }
    var showChangesScreen by remember { mutableStateOf(false) }
    var loadedChanges by remember { mutableStateOf<List<NoteChangeEntry>>(emptyList()) }
    var isLoadingChanges by remember { mutableStateOf(false) }
    var pendingSubNote by remember { mutableStateOf<PendingSubNote?>(null) }

    LaunchedEffect(activeNotePath) {
        pendingSubNote = null
        showPageSettings = false
        showPropertiesSheet = false
        showChangesScreen = false
        loadedChanges = emptyList()
    }

    LaunchedEffect(showChangesScreen, activeNotePath, persistedMarkdown) {
        if (showChangesScreen && activeNotePath != null) {
            isLoadingChanges = true
            loadedChanges = store.loadNoteChanges(activeNotePath)
            isLoadingChanges = false
        }
    }

    if (showChangesScreen && activeNotePath != null) {
        val noteTitle = parsedDoc.title?.takeIf { it.isNotBlank() }
            ?: WorkspacePath.displayName(activeNotePath)
        BackHandler { showChangesScreen = false }
        NoteChangesScreen(
            noteTitle = noteTitle,
            isLocked = parsedDoc.isLocked,
            changes = loadedChanges,
            roster = state.roster,
            localAvatarBytes = state.avatarBytes,
            isLoading = isLoadingChanges,
            onBack = { showChangesScreen = false },
            onRestoreVersion = { restoredMarkdown ->
                store.restoreNoteVersion(activeNotePath, restoredMarkdown)
                showChangesScreen = false
            },
        )
        return
    }

    val topTitle = remember(state.destination, state.resolvedGroupTitle, parsedDoc, activeView) {
        when (val dest = state.destination) {
            WorkspaceDestination.Home -> state.resolvedGroupTitle
            WorkspaceDestination.Agent -> "Agent"
            is WorkspaceDestination.SavedViewDest -> activeView?.title ?: "View"
            is WorkspaceDestination.Note -> {
                val title = parsedDoc.title?.takeIf { it.isNotBlank() }
                    ?: WorkspacePath.displayName(dest.path)
                if (parsedDoc.icon != null) "${parsedDoc.icon} $title" else title
            }
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = topTitle,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                navigationIcon = {
                    if (showMenuButton) {
                        IconButton(
                            onClick = onOpenSidebar,
                            modifier = Modifier.testTag("sidebar-open-button"),
                        ) {
                            Icon(Icons.Default.Menu, contentDescription = "Open sidebar")
                        }
                    }
                },
                actions = {
                    IconButton(
                        onClick = onOpenSearch,
                        modifier = Modifier.testTag("shell-search-button"),
                    ) {
                        Icon(Icons.Default.Search, contentDescription = "Search")
                    }

                    val targetDir = activeNotePath?.let { path ->
                        if (path.equals(WorkspacePath.ROOT_README, ignoreCase = true)) ""
                        else WorkspacePath.parentDirectory(path)
                    }.orEmpty()
                    IconButton(
                        onClick = { store.createNote(inDirectory = targetDir) },
                        modifier = Modifier.testTag("shell-new-note-button"),
                    ) {
                        Icon(Icons.Default.EditNote, contentDescription = "Create note")
                    }

                    if (activeNotePath != null && state.notesMap.containsKey(activeNotePath) && pendingSubNote == null) {
                        Box {
                            IconButton(
                                onClick = { overflowExpanded = true },
                                modifier = Modifier.testTag("note-more-menu"),
                            ) {
                                Icon(Icons.Default.MoreVert, contentDescription = "Note actions")
                            }
                            DropdownMenu(
                                expanded = overflowExpanded,
                                onDismissRequest = { overflowExpanded = false },
                            ) {
                                DropdownMenuItem(
                                    text = { Text("Page Settings") },
                                    leadingIcon = { Icon(Icons.Default.Tune, contentDescription = null) },
                                    onClick = {
                                        overflowExpanded = false
                                        showPageSettings = true
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text("Changes") },
                                    leadingIcon = { Icon(Icons.Default.History, contentDescription = null) },
                                    onClick = {
                                        overflowExpanded = false
                                        showChangesScreen = true
                                    },
                                )
                                if (!parsedDoc.isLocked) {
                                    DropdownMenuItem(
                                        text = { Text(if (state.isPinned(activeNotePath)) "Unpin" else "Pin") },
                                        leadingIcon = { Icon(Icons.Default.PushPin, contentDescription = null) },
                                        onClick = {
                                            overflowExpanded = false
                                            store.togglePin(activeNotePath)
                                        },
                                    )
                                    val entry = state.index.entry(activeNotePath)
                                    val archiveParent = entry?.archivedAncestorPath
                                    if (archiveParent != null) {
                                        DropdownMenuItem(
                                            text = { Text("Open archived parent") },
                                            onClick = {
                                                overflowExpanded = false
                                                store.openNote(archiveParent)
                                            },
                                        )
                                    } else if (activeNotePath != WorkspacePath.ROOT_README) {
                                        DropdownMenuItem(
                                            text = { Text(if (entry?.isDirectlyArchived == true) "Restore from Archive" else "Archive") },
                                            onClick = {
                                                overflowExpanded = false
                                                store.setArchived(activeNotePath, archived = entry?.isDirectlyArchived != true)
                                            },
                                        )
                                    }
                                }
                                val rosterLookup = remember(state.roster) {
                                    state.roster?.asRosterLookup()
                                }
                                if (!parsedDoc.isLocked || parsedDoc.canBeUnlocked(rosterLookup, state.resolvedDisplayName)) {
                                    DropdownMenuItem(
                                        text = { Text(if (parsedDoc.isLocked) "Unlock Note" else "Lock Note") },
                                        leadingIcon = {
                                            Icon(
                                                if (parsedDoc.isLocked) Icons.Default.LockOpen else Icons.Default.Lock,
                                                contentDescription = null,
                                            )
                                        },
                                        onClick = {
                                            overflowExpanded = false
                                            store.toggleLock(activeNotePath)
                                        },
                                    )
                                }
                                val noteDeepLink = state.activeGroupId?.let { gid ->
                                    NotesInviteLinkParser.buildNoteDeepLinkUrl(groupId = gid, path = activeNotePath)
                                }
                                if (noteDeepLink != null) {
                                    DropdownMenuItem(
                                        text = { Text("Copy Note Link") },
                                        leadingIcon = { Icon(Icons.Default.Share, contentDescription = null) },
                                        onClick = {
                                            overflowExpanded = false
                                            clipboard.setText(AnnotatedString(noteDeepLink))
                                        },
                                    )
                                }
                                if (!activeNotePath.equals(WorkspacePath.ROOT_README, ignoreCase = true) && !parsedDoc.isLocked) {
                                    DropdownMenuItem(
                                        text = { Text("Delete Note", color = MaterialTheme.colorScheme.error) },
                                        leadingIcon = {
                                            Icon(
                                                Icons.Default.Delete,
                                                contentDescription = null,
                                                tint = MaterialTheme.colorScheme.error,
                                            )
                                        },
                                        onClick = {
                                            overflowExpanded = false
                                            showDeleteConfirm = true
                                        },
                                    )
                                }
                            }
                        }
                    }
                },
            )
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            if (state.syncStatus == SyncStatus.APPROVAL_REQUIRED) {
                Surface(
                    color = MaterialTheme.colorScheme.errorContainer,
                    contentColor = MaterialTheme.colorScheme.onErrorContainer,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Icon(Icons.Default.Warning, contentDescription = null, modifier = Modifier.size(20.dp))
                        Text(
                            text = "This device was removed from the group and can't sync.",
                            style = MaterialTheme.typography.bodySmall,
                            modifier = Modifier.weight(1f),
                        )
                        TextButton(onClick = onOpenSettings) {
                            Text("Groups")
                        }
                    }
                }
            } else if (state.statusBanner != null) {
                Surface(
                    color = MaterialTheme.colorScheme.secondaryContainer,
                    contentColor = MaterialTheme.colorScheme.onSecondaryContainer,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = state.statusBanner,
                            style = MaterialTheme.typography.bodySmall,
                            modifier = Modifier.weight(1f),
                        )
                        IconButton(
                            onClick = { store.clearStatusBanner() },
                            modifier = Modifier.size(28.dp),
                        ) {
                            Icon(Icons.Default.Close, contentDescription = "Dismiss", modifier = Modifier.size(16.dp))
                        }
                    }
                }
            }

            when (val dest = state.destination) {
                WorkspaceDestination.Home, is WorkspaceDestination.Note -> {
                    val currentPath = dest.activeNotePath ?: WorkspacePath.ROOT_README
                    val activePending = pendingSubNote
                    if (activePending != null) {
                        BackHandler { pendingSubNote = null }
                        PendingSubNoteEditorScreen(
                            pending = activePending,
                            existingPaths = state.notesMap.keys,
                            parentMarkdown = state.notesMap[activePending.parentPath].orEmpty(),
                            roster = state.roster,
                            notesMap = state.notesMap,
                            onPromoteAndSave = { result -> store.saveLinkedNote(result) },
                            onSaveChildNote = { path, markdown -> store.saveNote(path, markdown) },
                            onCancel = { pendingSubNote = null },
                        )
                    } else {
                        SegmentedNoteEditorScreen(
                            notePath = currentPath,
                            state = state,
                            onSaveNote = { path, markdown -> store.saveNote(path, markdown) },
                            onSaveLinkedNote = { result -> store.saveLinkedNote(result) },
                            onSaveAsset = { assetPath, bytes -> store.saveAsset(assetPath, bytes) },
                            readAssetBytes = { assetPath -> store.readAssetBytes(assetPath) },
                            onEditingModeChange = { editing -> store.setEditingMode(editing) },
                            onOpenNote = { path -> store.openNote(path) },
                            onOpenTag = onOpenSearchTag,
                            onOpenPendingSubNote = { pending -> pendingSubNote = pending },
                            onDraftChange = { path, base, markdown ->
                                store.stageEditorDraft(state.activeGroupId, path, base, markdown)
                            },
                            onPresenceSelectionChange = { start, end ->
                                store.updatePresenceSelection(start, end)
                            },
                        )
                    }
                }
                WorkspaceDestination.Agent -> {
                    AgentSessionsScreen(
                        agentStore = agentStore,
                        groupName = state.resolvedGroupTitle,
                        onOpenNote = { store.openNote(it) },
                        onOpenSettings = onOpenSettings,
                    )
                }
                is WorkspaceDestination.SavedViewDest -> {
                    if (activeView != null) {
                        SavedViewScreen(
                            view = activeView,
                            index = state.index,
                            notesMap = state.notesMap,
                            roster = state.roster,
                            unseenPaths = state.unseenPaths,
                            sidebarNodes = state.sidebarTree,
                            groupId = state.activeGroupId,
                            canMutateHouseholdViews = state.canMutateGroupSettings,
                            isReadOnly = state.syncStatus == SyncStatus.APPROVAL_REQUIRED,
                            onSaveView = { store.upsertSavedView(it) },
                            onDeleteView = { store.deleteSavedView(it) },
                            onOpenPage = { store.openNote(it) },
                            onSaveNote = { path, markdown -> store.saveNote(path, markdown) },
                            onCreateContactNote = { path, markdown -> store.createNoteAtPath(path, markdown) },
                            onCreateCalendarNote = { path, markdown -> store.createNoteAtPath(path, markdown) },
                            onOpenTagSearch = onOpenSearchTag,
                        )
                    } else {
                        Box(
                            modifier = Modifier.fillMaxSize(),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text("View not found", style = MaterialTheme.typography.bodyLarge)
                        }
                    }
                }
            }
        }
    }

    if (showPageSettings && activeNotePath != null) {
        val noteTitle = parsedDoc.title?.takeIf { it.isNotBlank() }
            ?: WorkspacePath.displayName(activeNotePath)
        PageSettingsSheet(
            notePath = activeNotePath,
            noteTitle = noteTitle,
            document = parsedDoc,
            roster = state.roster,
            displayName = state.resolvedDisplayName,
            canViewChanges = true,
            onToggleLock = { store.toggleLock(activeNotePath) },
            onOpenProperties = { showPropertiesSheet = true },
            onOpenChanges = { showChangesScreen = true },
            onDismiss = { showPageSettings = false },
        )
    }

    if (showPropertiesSheet && activeNotePath != null) {
        NotePropertiesSheet(
            document = parsedDoc,
            roster = state.roster,
            isReadOnly = parsedDoc.isLocked,
            workspacePropertyKeys = state.index.allPropertyKeys,
            onPropertyChange = { change ->
                if (!parsedDoc.isLocked) {
                    val updated = change.applyTo(persistedMarkdown)
                    if (updated != persistedMarkdown) {
                        store.saveNote(activeNotePath, updated)
                    }
                }
            },
            onDismiss = { showPropertiesSheet = false },
        )
    }

    if (showDeleteConfirm && activeNotePath != null) {
        AlertDialog(
            onDismissRequest = { showDeleteConfirm = false },
            title = { Text("Delete \"${parsedDoc.title ?: WorkspacePath.displayName(activeNotePath)}\"?") },
            text = { Text("This deletes the note for everyone in this household.") },
            confirmButton = {
                TextButton(
                    onClick = {
                        showDeleteConfirm = false
                        store.deleteNotes(listOf(activeNotePath))
                    },
                ) {
                    Text("Delete", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { showDeleteConfirm = false }) {
                    Text("Cancel")
                }
            },
        )
    }
}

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
import androidx.compose.material.icons.filled.Bolt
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
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.filled.ViewList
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
import androidx.compose.runtime.CompositionLocalProvider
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
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.AttachedViewSpec
import io.f7z.spiti.domain.views.CommandSearchItem
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.QuickActionSurface
import io.f7z.spiti.domain.views.ResolvedQuickAction
import io.f7z.spiti.domain.views.SettingsPathTarget
import io.f7z.spiti.domain.views.SavedView
import io.f7z.spiti.domain.views.SavedViewDocument
import io.f7z.spiti.domain.views.SavedViewResolution
import io.f7z.spiti.domain.workspace.NoteChangeEntry
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.state.AgentStore
import io.f7z.spiti.state.SyncStatus
import io.f7z.spiti.state.WorkspaceDestination
import io.f7z.spiti.state.WorkspaceStore
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.ui.agent.AgentSessionsScreen
import io.f7z.spiti.ui.commands.LocalQuickActionPropertyChoices
import io.f7z.spiti.ui.commands.QuickActionsSettings
import io.f7z.spiti.ui.commands.WorkspaceCommand
import io.f7z.spiti.ui.commands.WorkspaceCommandPalette
import io.f7z.spiti.ui.commands.WorkspaceHotkeys
import io.f7z.spiti.ui.commands.createQuickActionNote
import io.f7z.spiti.ui.editor.NoteChangesScreen
import io.f7z.spiti.ui.editor.NotePropertiesSheet
import io.f7z.spiti.ui.editor.PageSettingsSheet
import io.f7z.spiti.ui.editor.PendingSubNote
import io.f7z.spiti.ui.editor.PendingSubNoteEditorScreen
import io.f7z.spiti.ui.editor.LocalLinkRowArchive
import io.f7z.spiti.ui.editor.SegmentedNoteEditorScreen
import io.f7z.spiti.ui.views.BrokenSavedViewContent
import io.f7z.spiti.ui.views.ContactDetailScreen
import io.f7z.spiti.ui.views.PageViewsSettingsSheet
import io.f7z.spiti.ui.views.SavedViewScreen
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable
fun WorkspaceShellScreen(
    store: WorkspaceStore,
    agentStore: AgentStore,
    state: WorkspaceUiState,
    onOpenSettings: () -> Unit,
    commandPaletteRequested: Boolean = false,
    onCommandPaletteHandled: () -> Unit = {},
) {
    val scope = rememberCoroutineScope()
    var showSearchDialog by rememberSaveable { mutableStateOf(false) }
    var searchInitialQuery by rememberSaveable { mutableStateOf("") }
    var searchInitialTags by remember { mutableStateOf<Set<String>>(emptySet()) }


    var configuredActions by remember(state.activeGroupId) { mutableStateOf<SettingsPathTarget?>(null) }
    var actionError by remember(state.activeGroupId) { mutableStateOf<String?>(null) }
    var actionInProgress by remember(state.activeGroupId) { mutableStateOf(false) }
    val runAction: (ResolvedQuickAction) -> Unit = run@{ action ->
        val groupId = state.activeGroupId ?: return@run
        if (actionInProgress || !state.canMutateGroupSettings) return@run
        actionInProgress = true
        scope.launch {
            try {
                val path = createQuickActionNote(store, groupId, action)
                if (store.uiState.value.activeGroupId == groupId) {
                    store.openNote(path, startInEditing = action.action.openInEditMode)
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                actionError = "Couldn't create the note for ${action.action.name}."
            } finally {
                actionInProgress = false
            }
        }
    }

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
                            onRunQuickAction = runAction,
                            onConfigureQuickActions = { configuredActions = it },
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
                    commandPaletteRequested = commandPaletteRequested,
                    onCommandPaletteHandled = onCommandPaletteHandled,
                    onRunQuickAction = runAction,
                    onConfigureQuickActions = { configuredActions = it },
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
                            onRunQuickAction = {
                                scope.launch { drawerState.close() }
                                runAction(it)
                            },
                            onConfigureQuickActions = {
                                scope.launch { drawerState.close() }
                                configuredActions = it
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
                    drawerOpen = drawerState.isOpen,
                    onOpenSidebar = { scope.launch { drawerState.open() } },
                    onOpenSearch = { openSearchWith("", emptySet()) },
                    onOpenSearchTag = { tag -> openSearchWith("", setOf(tag)) },
                    onOpenSettings = onOpenSettings,
                    commandPaletteRequested = commandPaletteRequested,
                    onCommandPaletteHandled = onCommandPaletteHandled,
                    onRunQuickAction = runAction,
                    onConfigureQuickActions = { configuredActions = it },
                )
            }
        }
    }

    val target = configuredActions
    val groupId = state.activeGroupId
    if (target != null && groupId != null) {
        QuickActionsSettings(
            path = target.scopePath,
            personalActions = PathQuickActions.definedPersonal(target.scopePath, groupId, state.localSettings),
            sharedActions = PathQuickActions.definedShared(target.scopePath, state.sharedPathSettings),
            canEditShared = state.canMutateGroupSettings,
            onSavePersonal = { actions ->
                val current = store.uiState.value
                if (groupId == current.activeGroupId) {
                    store.updateLocalSettings(PathQuickActions.updatedPersonal(actions, target.scopePath, groupId, current.localSettings))
                }
            },
            onSaveShared = { actions ->
                val current = store.uiState.value
                if (groupId == current.activeGroupId && current.canMutateGroupSettings) {
                    PathQuickActions.updatedShared(actions, target, current.sharedPathSettings).forEach { (path, node) ->
                        store.updateSharedPathSettings(path, node)
                    }
                }
            },
            onDismiss = { configuredActions = null },
        )
    }

    actionError?.let { message ->
        AlertDialog(
            onDismissRequest = { actionError = null },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = { actionError = null }) { Text("OK") } },
        )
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
                    onCreateCalendarNote = { path, markdown ->
                        store.createViewNote(state.activeGroupId, path, markdown)
                    },
                    onDismiss = { showSearchDialog = false },
                )
            }
        }
    }

    val saveIssue = state.editorSaveIssue
    if (saveIssue != null) {
        val clipboard = LocalClipboardManager.current
        AlertDialog(
            onDismissRequest = store::dismissEditorSaveIssue,
            title = { Text("Draft still open") },
            text = { Text(saveIssue.message) },
            confirmButton = {
                TextButton(onClick = { clipboard.setText(AnnotatedString(saveIssue.markdown)) }) {
                    Text("Copy draft")
                }
            },
            dismissButton = {
                TextButton(onClick = { store.discardEditorDraft(saveIssue) }) {
                    Text("Discard draft")
                }
            },
        )
    }

    val error = state.errorMessage
    if (error != null && saveIssue == null) {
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
    drawerOpen: Boolean = false,
    onOpenSidebar: () -> Unit,
    onOpenSearch: () -> Unit,
    onOpenSearchTag: (String) -> Unit,
    onOpenSettings: () -> Unit,
    commandPaletteRequested: Boolean,
    onCommandPaletteHandled: () -> Unit,
    onRunQuickAction: (ResolvedQuickAction) -> Unit,
    onConfigureQuickActions: (SettingsPathTarget) -> Unit,
) {
    val clipboard = LocalClipboardManager.current
    val isWide = LocalConfiguration.current.smallestScreenWidthDp >= 600
    val shortcutLabel = if (isWide) WorkspaceHotkeys.paletteLabel(LocalContext.current) else null
    val activeNotePath = state.destination.activeNotePath
    val persistedMarkdown = activeNotePath?.let { state.notesMap[it] }.orEmpty()
    val parsedDoc = remember(persistedMarkdown) { NoteDocument(persistedMarkdown) }
    val attachments = remember(persistedMarkdown) { SavedViewDocument.attachedViews(persistedMarkdown) }
    val selectedAttachmentId = (state.destination as? WorkspaceDestination.Note)?.attachedViewId
    val selectedAttachment = attachments.firstOrNull { it.id == selectedAttachmentId }

    val groupId = state.activeGroupId
    val scopePath = activeNotePath?.let(LayeredSettingsResolver::scopePath) ?: "/"
    val pageActions = remember(scopePath, groupId, state.localSettings, state.sharedPathSettings, state.canMutateGroupSettings) {
        if (groupId == null || !state.canMutateGroupSettings) emptyList() else PathQuickActions.resolve(
            scopePath, QuickActionSurface.PAGE, groupId, state.localSettings, state.sharedPathSettings,
        )
    }
    val propertyChoices = remember(activeNotePath, parsedDoc.noteType, groupId, state.localSettings, state.sharedPathSettings) {
        if (activeNotePath == null || groupId == null) emptyMap() else PathQuickActions.allowedPropertyValues(
            activeNotePath, parsedDoc.noteType, groupId, state.localSettings, state.sharedPathSettings,
        )
    }
    var actionsExpanded by remember(groupId, activeNotePath) { mutableStateOf(false) }
    var showCommandPalette by remember(groupId) { mutableStateOf(false) }
    LaunchedEffect(commandPaletteRequested) {
        if (commandPaletteRequested) {
            showCommandPalette = true
            onCommandPaletteHandled()
        }
    }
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
    var showAttachedViews by remember { mutableStateOf(false) }
    var viewPickerOpen by remember { mutableStateOf(false) }
    var showPropertiesSheet by remember { mutableStateOf(false) }
    var showChangesScreen by remember { mutableStateOf(false) }
    var loadedChanges by remember { mutableStateOf<List<NoteChangeEntry>>(emptyList()) }
    var isLoadingChanges by remember { mutableStateOf(false) }
    var pendingSubNote by remember { mutableStateOf<PendingSubNote?>(null) }
    var editingContact by remember(state.activeGroupId, activeNotePath) { mutableStateOf(false) }

    BackHandler(enabled = !drawerOpen && state.destination != WorkspaceDestination.Home) {
        store.navigateBack()
    }

    LaunchedEffect(state.activeGroupId, activeNotePath) {
        pendingSubNote = null
        showPageSettings = false
        showAttachedViews = false
        viewPickerOpen = false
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
            isLocked = parsedDoc.isLocked || !state.canMutateGroupSettings,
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

                    if (pageActions.isNotEmpty()) {
                        Box {
                            IconButton(onClick = { actionsExpanded = true }) {
                                Icon(Icons.Default.Bolt, contentDescription = "Quick Actions")
                            }
                            DropdownMenu(expanded = actionsExpanded, onDismissRequest = { actionsExpanded = false }) {
                                for (action in pageActions) {
                                    DropdownMenuItem(text = { Text(action.action.name) }, onClick = {
                                        actionsExpanded = false
                                        onRunQuickAction(action)
                                    })
                                }
                            }
                        }
                    }

                    if ((activeNotePath == null || activeNotePath !in state.notesMap || pendingSubNote != null) && groupId != null) {
                        IconButton(
                            onClick = { showCommandPalette = true },
                            modifier = Modifier.testTag("open-command-palette"),
                        ) {
                            Icon(Icons.Default.Terminal, contentDescription = "Command Palette")
                        }
                    }

                    if (activeNotePath != null && state.notesMap.containsKey(activeNotePath) && pendingSubNote == null) {
                        if (editingContact) {
                            TextButton(
                                onClick = { store.setEditingMode(false) { editingContact = false } },
                                modifier = Modifier.testTag("contact-editor-done"),
                            ) { Text("Done") }
                        }
                        if (attachments.isNotEmpty()) {
                            Box {
                                IconButton(onClick = { viewPickerOpen = true }, modifier = Modifier.testTag("page-view-switcher")) {
                                    Icon(Icons.Default.ViewList, contentDescription = "Switch page view")
                                }
                                DropdownMenu(expanded = viewPickerOpen, onDismissRequest = { viewPickerOpen = false }) {
                                    DropdownMenuItem(
                                        text = { Text("Page") },
                                        onClick = {
                                            viewPickerOpen = false
                                            store.selectAttachedView(activeNotePath, null)
                                        },
                                    )
                                    attachments.forEach { attachment ->
                                        val title = if (attachment is AttachedViewSpec.ViewNote) {
                                            state.viewDefinition(attachment.path)?.title ?: attachment.displayName
                                        } else {
                                            attachment.displayName
                                        }
                                        DropdownMenuItem(
                                            text = { Text(title) },
                                            onClick = {
                                                viewPickerOpen = false
                                                store.selectAttachedView(activeNotePath, attachment.id)
                                            },
                                        )
                                    }
                                }
                            }
                        }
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
                                    text = { Text("Command Palette") },
                                    modifier = Modifier.testTag("open-command-palette"),
                                    trailingIcon = shortcutLabel?.let { label -> { Text(label) } },
                                    onClick = {
                                        overflowExpanded = false
                                        showCommandPalette = true
                                    },
                                )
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
                                if (!parsedDoc.isLocked && state.canMutateGroupSettings) {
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
                                if (state.canMutateGroupSettings &&
                                    (!parsedDoc.isLocked || parsedDoc.canBeUnlocked(rosterLookup, state.resolvedDisplayName))
                                ) {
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
                                if (!activeNotePath.equals(WorkspacePath.ROOT_README, ignoreCase = true) &&
                                    !parsedDoc.isLocked && state.canMutateGroupSettings
                                ) {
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
                    if (selectedAttachmentId != null) {
                        val resolution = selectedAttachment?.let {
                            SavedViewDocument.resolve(it, currentPath, state::viewDefinition)
                        }
                        val resolved = resolution?.resolvedView
                        if (selectedAttachment == null) {
                            BrokenSavedViewContent(null, emptyList(), canRepair = false, onReplaceBase = {})
                        } else if (resolved == null) {
                            BrokenSavedViewContent(
                                resolution = resolution,
                                candidates = state.baseViewCandidates((selectedAttachment as? AttachedViewSpec.ViewNote)?.path),
                                canRepair = !parsedDoc.isLocked && state.canMutateGroupSettings,
                                onReplaceBase = { path ->
                                    val replacement = when (selectedAttachment) {
                                        is AttachedViewSpec.ViewNote -> path?.let { AttachedViewSpec.ViewNote(it) }
                                        is AttachedViewSpec.Overlay -> AttachedViewSpec.Overlay(
                                            selectedAttachment.overlay.copy(extendsPath = path),
                                        )
                                    }
                                    store.updateAttachedViews(
                                        currentPath,
                                        persistedMarkdown,
                                        attachments.mapNotNull { if (it.id == selectedAttachment.id) replacement else it },
                                    )
                                    if (replacement?.id != selectedAttachment.id) store.selectAttachedView(currentPath, null)
                                },
                            )
                        } else {
                            val overlay = (selectedAttachment as? AttachedViewSpec.Overlay)?.overlay
                            val definition = when (selectedAttachment) {
                                is AttachedViewSpec.ViewNote ->
                                    state.viewDefinition(SavedViewDocument.normalizedViewPath(selectedAttachment.path)) ?: resolved
                                is AttachedViewSpec.Overlay -> resolved.copy(filter = selectedAttachment.overlay.filter)
                            }
                            fun updateAttachment(draft: SavedView): AttachedViewSpec {
                                checkNotNull(overlay)
                                return AttachedViewSpec.Overlay(overlay.copy(
                                    name = draft.title,
                                    filter = draft.filter,
                                    icon = if (draft.icon == resolved.icon) overlay.icon else draft.icon,
                                    archived = if (draft.archived == resolved.archived) overlay.archived else draft.archived,
                                    sort = if (draft.sort == resolved.sort) overlay.sort else draft.sort,
                                    viewAs = if (draft.viewAs == resolved.viewAs) overlay.viewAs else draft.viewAs,
                                    notesLayout = if (draft.notesLayout == resolved.notesLayout) overlay.notesLayout else draft.notesLayout,
                                    todoLayout = if (draft.todoLayout == resolved.todoLayout) overlay.todoLayout else draft.todoLayout,
                                    calendarLayout = if (draft.calendarLayout == resolved.calendarLayout) overlay.calendarLayout else draft.calendarLayout,
                                    kanbanConfig = if (draft.kanbanConfig == resolved.kanbanConfig) overlay.kanbanConfig else draft.kanbanConfig,
                                    showMatchingCount = if (draft.showMatchingCount == resolved.showMatchingCount) overlay.showMatchingCount else draft.showMatchingCount,
                                    showUnreadIndicator = if (draft.showUnreadIndicator == resolved.showUnreadIndicator) overlay.showUnreadIndicator else draft.showUnreadIndicator,
                                ))
                            }
                            WorkspaceViewContent(
                                definition = definition,
                                state = state,
                                store = store,
                                readOnly = parsedDoc.isLocked,
                                canPin = overlay == null,
                                onOpenTag = onOpenSearchTag,
                                sourceMarkdown = if (overlay == null) state.notesMap[definition.id] else persistedMarkdown,
                                onSave = { draft, baseline, expectedSource ->
                                    if (overlay == null) {
                                        store.saveSavedView(state.activeGroupId, draft, baseline, expectedSource)
                                    } else if (baseline != definition) {
                                        "This view changed. Your draft is still open."
                                    } else {
                                        val updated = updateAttachment(draft)
                                        store.saveAttachedViews(
                                            state.activeGroupId,
                                            currentPath,
                                            expectedSource,
                                            attachments.map { if (it.id == updated.id) updated else it },
                                        )
                                    }
                                },
                                resolve = { draft ->
                                    if (overlay == null) {
                                        SavedViewDocument.resolve(draft, state::viewDefinition)
                                    } else {
                                        SavedViewDocument.resolve(updateAttachment(draft), currentPath, state::viewDefinition)
                                    }
                                },
                            )
                        }
                    } else if (activePending != null) {
                        BackHandler { pendingSubNote = null }
                        PendingSubNoteEditorScreen(
                            pending = activePending,
                            existingPaths = state.notesMap.keys,
                            parentMarkdown = state.notesMap[activePending.parentPath].orEmpty(),
                            roster = state.roster,
                            notesMap = state.notesMap,
                            onPromoteAndSave = { result, onFinished ->
                                store.saveLinkedNote(groupId, result, onFinished)
                            },
                            onSaveChildNote = { path, markdown ->
                                if (store.uiState.value.activeGroupId == groupId) store.saveNote(path, markdown)
                            },
                            onCancel = { pendingSubNote = null },
                        )
                    } else if (parsedDoc.isContact && (!editingContact || parsedDoc.isLocked || !state.canMutateGroupSettings)) {
                        ContactDetailScreen(
                            notePath = currentPath,
                            state = state,
                            readAssetBytes = store::readAssetBytes,
                            onOpenNote = { store.openNote(it) },
                            onOpenTag = onOpenSearchTag,
                            onEdit = { editingContact = true },
                        )
                    } else {
                        val archiveLinkedNote: ((String) -> Unit)? = if (state.canMutateGroupSettings) {
                            { path -> store.setArchived(path, archived = true) }
                        } else null
                        CompositionLocalProvider(
                            LocalQuickActionPropertyChoices provides propertyChoices,
                            LocalLinkRowArchive provides archiveLinkedNote,
                        ) {
                            SegmentedNoteEditorScreen(
                                notePath = currentPath,
                                state = state,
                                onSaveNote = { path, markdown -> store.saveNote(path, markdown) },
                                onSaveLinkedNote = { result -> store.saveLinkedNote(groupId, result) },
                                onCreateCompanion = { expectedParent, title, updateParent ->
                                    store.createLinkedCompanion(state.activeGroupId, currentPath, expectedParent, title, updateParent)
                                },
                                onSaveAsset = { assetPath, bytes -> store.saveAsset(assetPath, bytes) },
                                readAssetBytes = { assetPath -> store.readAssetBytes(assetPath) },
                                onEditingModeChange = { editing ->
                                    store.setEditingMode(editing) {
                                        if (!editing) editingContact = false
                                    }
                                },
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
                        WorkspaceViewContent(
                            definition = activeView,
                            state = state,
                            store = store,
                            readOnly = state.notesMap[activeView.id]?.let { NoteDocument(it).isLocked } == true,
                            onOpenTag = onOpenSearchTag,
                            onDelete = store::deleteSavedView,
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

    if (showCommandPalette && groupId != null) {
        val commands = buildList<WorkspaceCommand> {
            fun addCommand(id: String, title: String, category: String, subtitle: String? = null, perform: () -> Unit) {
                add(WorkspaceCommand(CommandSearchItem(id, title, category, subtitle), perform))
            }
            if (state.canMutateGroupSettings) {
                for (action in PathQuickActions.resolve(scopePath, QuickActionSurface.PALETTE, groupId, state.localSettings, state.sharedPathSettings)) {
                    addCommand("quick:${action.id}", action.action.name, "Quick Actions", action.targetDirectory.ifEmpty { "/" }) {
                        onRunQuickAction(action)
                    }
                }
                addCommand("new-note", "Create note", "Note") {
                    store.createNote(inDirectory = activeNotePath?.let(WorkspacePath::parentDirectory).orEmpty())
                }
            }
            if (activeNotePath != null && activeNotePath in state.notesMap) {
                if (state.canMutateGroupSettings && !parsedDoc.isLocked) {
                    addCommand("save-note", "Save note", "Note") { store.setEditingMode(false) }
                    addCommand("pin-note", if (state.isPinned(activeNotePath)) "Unpin note" else "Pin note", "Note") {
                        store.togglePin(activeNotePath)
                    }
                    if (activeNotePath != WorkspacePath.ROOT_README) {
                        addCommand("delete-note", "Delete note", "Note") { showDeleteConfirm = true }
                    }
                }
                if (state.canMutateGroupSettings && parsedDoc.canBeUnlocked(state.roster?.asRosterLookup(), state.resolvedDisplayName)) {
                    addCommand("lock-note", if (parsedDoc.isLocked) "Unlock note" else "Lock note", "Note") {
                        store.toggleLock(activeNotePath)
                    }
                }
                addCommand("note-settings", "Page Settings", "Note") { showPageSettings = true }
                addCommand("note-history", "Changes", "Note") { showChangesScreen = true }
                addCommand("copy-markdown", "Copy Markdown", "Clipboard") { clipboard.setText(AnnotatedString(persistedMarkdown)) }
                addCommand("copy-path", "Copy path", "Clipboard") { clipboard.setText(AnnotatedString(activeNotePath)) }
                addCommand("copy-wikilink", "Copy wikilink", "Clipboard") {
                    clipboard.setText(AnnotatedString("[[${activeNotePath.substringBeforeLast('.')}]]"))
                }
                NotesInviteLinkParser.buildNoteDeepLinkUrl(groupId, activeNotePath)?.let { link ->
                    addCommand("copy-note-link", "Copy Spiti link", "Clipboard") { clipboard.setText(AnnotatedString(link)) }
                }
            }
            addCommand("open-search", "Quick Open and Search", "Navigation", perform = onOpenSearch)
            addCommand("open-home", "Home", "Navigation") { store.selectDestination(WorkspaceDestination.Home) }
            addCommand("open-agent", "Agent", "Navigation") { store.selectDestination(WorkspaceDestination.Agent) }
            for (view in state.allSavedViews) {
                addCommand("view:${view.id}", view.title, "Views") { store.selectDestination(WorkspaceDestination.SavedViewDest(view.id)) }
            }
            for (group in state.joinedGroups) {
                addCommand("group:${group.id}", group.name, "Groups") { store.switchGroup(group.id) }
            }
            addCommand("open-settings", "Settings", "Settings", perform = onOpenSettings)
        }
        WorkspaceCommandPalette(commands, groupId, onDismiss = { showCommandPalette = false })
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
            onOpenQuickActions = {
                onConfigureQuickActions(LayeredSettingsResolver.target(activeNotePath, noteTitle))
            },
            onDismiss = { showPageSettings = false },
            onOpenViews = { showAttachedViews = true },
        )
    }

    if (showAttachedViews && activeNotePath != null) {
        PageViewsSettingsSheet(
            attachments = attachments,
            availableViews = state.fileViews.values.toList(),
            canEdit = !parsedDoc.isLocked && state.canMutateGroupSettings,
            onOpen = {
                showAttachedViews = false
                store.selectAttachedView(activeNotePath, it.id)
            },
            onChange = { next -> store.updateAttachedViews(activeNotePath, persistedMarkdown, next) },
            onDismiss = { showAttachedViews = false },
        )
    }

    if (showPropertiesSheet && activeNotePath != null) {
        CompositionLocalProvider(LocalQuickActionPropertyChoices provides propertyChoices) {
            NotePropertiesSheet(
                document = parsedDoc,
                roster = state.roster,
                isReadOnly = parsedDoc.isLocked || !state.canMutateGroupSettings,
                workspacePropertyKeys = state.index.allPropertyKeys,
                onPropertyChange = { change ->
                    if (!parsedDoc.isLocked && state.canMutateGroupSettings) {
                        val updated = change.applyTo(persistedMarkdown)
                        if (updated != persistedMarkdown) {
                            store.saveNote(activeNotePath, updated)
                        }
                    }
                },
                onDismiss = { showPropertiesSheet = false },
            )
        }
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

@Composable
private fun WorkspaceViewContent(
    definition: SavedView,
    state: WorkspaceUiState,
    store: WorkspaceStore,
    readOnly: Boolean,
    canPin: Boolean = true,
    onOpenTag: (String) -> Unit,
    onDelete: ((SavedView) -> Unit)? = null,
    sourceMarkdown: String? = state.notesMap[definition.id],
    onSave: suspend (SavedView, SavedView, String?) -> String? = { draft, baseline, expectedSource ->
        store.saveSavedView(state.activeGroupId, draft, baseline, expectedSource)
    },
    resolve: (SavedView) -> SavedViewResolution = { draft ->
        SavedViewDocument.resolve(draft, state::viewDefinition)
    },
) {
    SavedViewScreen(
        view = definition,
        index = state.index,
        notesMap = state.notesMap,
        roster = state.roster,
        unseenPaths = state.unseenPaths,
        sidebarNodes = state.sidebarTree,
        groupId = state.activeGroupId,
        canMutateHouseholdViews = !readOnly && state.canMutateGroupSettings,
        isReadOnly = readOnly || state.syncStatus == SyncStatus.APPROVAL_REQUIRED,
        onSaveView = onSave,
        sourceMarkdown = sourceMarkdown,
        onDeleteView = onDelete,
        onOpenPage = { store.openNote(it) },
        onSaveNote = store::saveNote,
        onCreateContactNote = { path, markdown -> store.createNoteAtPath(path, markdown) },
        onCreateCalendarNote = { path, markdown -> store.createViewNote(state.activeGroupId, path, markdown) },
        onOpenTagSearch = onOpenTag,
        onMoveKanbanNote = store::saveNoteIfUnchanged,
        resolveForEvaluation = resolve,
        baseViewCandidates = state.baseViewCandidates(definition.id),
        canPin = canPin,
    )
}

private fun WorkspaceUiState.baseViewCandidates(excluding: String?): List<SavedView> = fileViews.values
    .filter { it.extendsPath.isNullOrBlank() && !it.id.equals(excluding, ignoreCase = true) }
    .sortedBy { it.title.lowercase() }

private suspend fun WorkspaceStore.createViewNote(groupId: String?, path: String, markdown: String): String? {
    if (groupId == null) return "Open a group to create a note."
    return try {
        if (createNoteIfAbsent(groupId, path, markdown)) null else "A note already exists at $path. Try again."
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        "Couldn’t create the note. Try again."
    }
}

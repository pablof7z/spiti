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
import androidx.compose.material.icons.filled.Menu
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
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
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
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
import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.ItemSortContext
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.views.PathPinnedCommands
import io.f7z.spiti.domain.views.ResolvedPinnedCommand
import io.f7z.spiti.domain.views.SettingsPathTarget
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.domain.views.ViewResolution
import io.f7z.spiti.domain.workspace.NoteChangeEntry
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.domain.workspace.WorkspaceScope
import io.f7z.spiti.extensionpoints.PluginCommandOutcome
import io.f7z.spiti.extensionpoints.PluginEditorSelection
import io.f7z.spiti.extensions.WorkspacePluginContentView
import io.f7z.spiti.state.SyncStatus
import io.f7z.spiti.state.WorkspaceDestination
import io.f7z.spiti.state.WorkspaceStore
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.ui.commands.PinnedCommandsSettings
import io.f7z.spiti.ui.commands.WorkspaceCommandID
import io.f7z.spiti.ui.commands.CommandHistory
import io.f7z.spiti.ui.commands.LauncherMode
import io.f7z.spiti.ui.commands.LauncherShortcutRequest
import io.f7z.spiti.ui.commands.LauncherTarget
import io.f7z.spiti.ui.commands.WorkspaceHotkeys
import io.f7z.spiti.state.launchableInWorkspace
import io.f7z.spiti.ui.editor.InlineNoteActions
import io.f7z.spiti.ui.editor.NoteChangesScreen
import io.f7z.spiti.ui.editor.NotePropertiesSheet
import io.f7z.spiti.ui.editor.PageSettingsSheet
import io.f7z.spiti.ui.editor.PendingSubNote
import io.f7z.spiti.ui.editor.PendingSubNoteEditorScreen
import io.f7z.spiti.ui.editor.LocalLinkRowArchive
import io.f7z.spiti.ui.editor.SegmentedNoteEditorScreen
import io.f7z.spiti.ui.editor.LocalResolveEmbedAsset
import io.f7z.spiti.ui.views.ContactDetailScreen
import io.f7z.spiti.ui.views.ViewScreen
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable
fun WorkspaceShellScreen(
    store: WorkspaceStore,
    state: WorkspaceUiState,
    onOpenSettings: () -> Unit,
    hotkeys: WorkspaceHotkeys,
    shortcutRequest: LauncherShortcutRequest? = null,
    onShortcutHandled: () -> Unit = {},
) {
    val scope = rememberCoroutineScope()
    val clipboard = LocalClipboardManager.current
    val launcherContext = LocalContext.current
    val groupId = state.activeGroupId
    val launcher = remember(groupId) { WorkspaceLauncherSession() }
    val commandHistory = remember(launcherContext, groupId) {
        groupId?.let { CommandHistory(launcherContext, it) }
    }
    var launcherError by remember(groupId) { mutableStateOf<String?>(null) }
    var pageAction by remember(groupId) { mutableStateOf<LauncherPageAction?>(null) }

    fun commands(current: WorkspaceUiState) = workspaceLauncherCommands(
        state = current,
        store = store,
        onOpenLauncher = { launcher.open(it) },
        onOpenSettings = onOpenSettings,
        onPageAction = { pageAction = it },
        onCopy = { clipboard.setText(AnnotatedString(it)) },
    )

    var configuredPinnedCommands by remember(state.activeGroupId) { mutableStateOf<SettingsPathTarget?>(null) }
    val runPinnedCommand: (ResolvedPinnedCommand, String) -> Unit = { resolved, scopePath ->
        val current = store.uiState.value
        if (current.activeGroupId == state.activeGroupId) {
            val pin = resolved.pin
            val cmdId = pin.commandId?.takeIf { it.isNotBlank() }
            if (cmdId != null) {
                if (cmdId == WorkspaceCommandID.NEW_NOTE) {
                    if (current.canMutateGroupSettings) {
                        val dirArg = pin.arguments["directory"].orEmpty()
                        val dir = store.resolvePinnedCommandDirectory(scopePath, dirArg)
                        if (dir != null) store.createNote(inDirectory = dir)
                    }
                } else {
                    val perform = commands(current).firstOrNull {
                        it.target == LauncherTarget.Command(cmdId, pin.arguments) || it.target == LauncherTarget.Command(cmdId)
                    }?.perform
                    if (perform != null) {
                        runCatching { perform(null) }
                    }
                }
            }
        }
    }

    fun openSearchTag(tag: String) = launcher.open(LauncherMode.SEARCH, tags = setOf(tag))

    fun dispatchLauncher(target: LauncherTarget, input: String?) {
        val current = store.uiState.value
        if (groupId == null || groupId != current.activeGroupId) return
        when (target) {
            LauncherTarget.Open -> launcher.open(LauncherMode.COMMANDS)
            is LauncherTarget.Path -> {
                val revision = launcher.revision
                store.openLogicalPath(target.logicalPath) { exists ->
                    if (exists) commandHistory?.record(target.historyId)
                    if (launcher.revision == revision) {
                        if (exists) launcher.close()
                        else launcherError = "This path is unavailable in the active workspace."
                    }
                }
            }
            is LauncherTarget.Command -> {
                if (target.id == WorkspaceCommandID.LAUNCHER) {
                    val scopeArg = target.arguments["scope"]?.takeIf { it.isNotBlank() }
                    val queryArg = target.arguments["query"].orEmpty()
                    val tabArg = target.arguments["tab"]?.trim()?.lowercase()
                    val mode = when (tabArg) {
                        "commands" -> LauncherMode.COMMANDS
                        "search" -> LauncherMode.SEARCH
                        "paths", "recent", "pinned" -> LauncherMode.QUICK_OPEN
                        else -> if (scopeArg != null || queryArg.isNotEmpty()) LauncherMode.SEARCH else LauncherMode.COMMANDS
                    }
                    if (scopeArg != null && WorkspaceScope.fromLogicalPath(scopeArg, current.index.notePaths) == null) {
                        launcherError = "This scope is unavailable in the active workspace."
                    } else {
                        launcher.open(mode, queryArg, scopeArg)
                    }
                    return
                }
                val perform = commands(current).firstOrNull { it.target == target }?.perform
                if (perform == null) {
                    launcher.cancelPrompt()
                    launcherError = "This command is unavailable in the active workspace."
                    return
                }
                val revision = launcher.revision
                val result = try {
                    perform(input)
                } catch (_: Exception) {
                    launcherError = "Couldn’t run this command."
                    return
                }
                when (result) {
                    PluginCommandOutcome.Handled -> {
                        commandHistory?.record(target.historyId)
                        if (launcher.revision == revision) launcher.close()
                    }
                    is PluginCommandOutcome.PromptLauncher -> launcher.requestInput(target, result.prompt)
                }
            }
        }
    }

    LaunchedEffect(shortcutRequest) {
        if (shortcutRequest != null) {
            dispatchLauncher(shortcutRequest.target, null)
            onShortcutHandled()
        }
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
                            onRunPinnedCommand = runPinnedCommand,
                            onConfigurePinnedCommands = { configuredPinnedCommands = it },
                        )
                    }
                },
            ) {
                ShellMainContent(
                    store = store,
                    state = state,
                    showMenuButton = false,
                    onOpenSidebar = {},
                    onOpenSearch = { launcher.open(LauncherMode.QUICK_OPEN) },
                    onOpenSearchTag = ::openSearchTag,
                    onOpenSettings = onOpenSettings,
                    onOpenCommands = { launcher.open(LauncherMode.COMMANDS) },
                    shortcutLabel = hotkeys.keymap.openerLabel,
                    launcherPageAction = pageAction,
                    onLauncherPageActionHandled = { pageAction = null },
                    onRunPinnedCommand = runPinnedCommand,
                    onConfigurePinnedCommands = { configuredPinnedCommands = it },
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
                            onRunPinnedCommand = { resolved, scopePath ->
                                scope.launch { drawerState.close() }
                                runPinnedCommand(resolved, scopePath)
                            },
                            onConfigurePinnedCommands = {
                                scope.launch { drawerState.close() }
                                configuredPinnedCommands = it
                            },
                        )
                    }
                },
            ) {
                ShellMainContent(
                    store = store,
                    state = state,
                    showMenuButton = true,
                    drawerOpen = drawerState.isOpen,
                    onOpenSidebar = { scope.launch { drawerState.open() } },
                    onOpenSearch = { launcher.open(LauncherMode.QUICK_OPEN) },
                    onOpenSearchTag = ::openSearchTag,
                    onOpenSettings = onOpenSettings,
                    onOpenCommands = { launcher.open(LauncherMode.COMMANDS) },
                    shortcutLabel = hotkeys.keymap.openerLabel,
                    launcherPageAction = pageAction,
                    onLauncherPageActionHandled = { pageAction = null },
                    onRunPinnedCommand = runPinnedCommand,
                    onConfigurePinnedCommands = { configuredPinnedCommands = it },
                )
            }
        }
    }

    val target = configuredPinnedCommands
    if (target != null && groupId != null) {
        PinnedCommandsSettings(
            path = target.scopePath,
            isValidDestination = { store.isPinnedCommandDirectoryValid(target.scopePath, it) },
            sharedPins = PathPinnedCommands.definedShared(target.scopePath, state.sharedPathSettings),
            inheritedPins = store.resolveWorkspacePinnedCommands(target.scopePath, inheritedOnly = true),
            canEditShared = state.canMutateGroupSettings,
            onSaveShared = { pins ->
                val current = store.uiState.value
                if (groupId == current.activeGroupId && current.canMutateGroupSettings) {
                    store.updateSharedPathSettings(
                        PathPinnedCommands.updatedShared(pins, target, current.sharedPathSettings),
                        expectedGroupId = groupId,
                    )
                }
            },
            onDismiss = { configuredPinnedCommands = null },
        )
    }



    if (launcher.isOpen && groupId != null) {
        val launcherCommands = remember(
            state, launcher.mode, launcher.revision,
        ) {
            if (launcher.mode == LauncherMode.COMMANDS) commands(state) else emptyList()
        }
        WorkspaceLauncher(
            launcher = launcher,
            state = state,
            store = store,
            hotkeys = hotkeys,
            commands = launcherCommands,
            recentCommands = commandHistory?.read().orEmpty(),
            onDispatch = ::dispatchLauncher,
        )
    }

    launcherError?.let { message ->
        AlertDialog(
            onDismissRequest = { launcherError = null },
            title = { Text("Launcher") },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = { launcherError = null }) { Text("OK") } },
        )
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
    state: WorkspaceUiState,
    showMenuButton: Boolean,
    drawerOpen: Boolean = false,
    onOpenSidebar: () -> Unit,
    onOpenSearch: () -> Unit,
    onOpenSearchTag: (String) -> Unit,
    onOpenSettings: () -> Unit,
    onOpenCommands: () -> Unit,
    shortcutLabel: String,
    launcherPageAction: LauncherPageAction?,
    onLauncherPageActionHandled: () -> Unit,
    onRunPinnedCommand: (ResolvedPinnedCommand, String) -> Unit,
    onConfigurePinnedCommands: (SettingsPathTarget) -> Unit,
) {
    val clipboard = LocalClipboardManager.current
    val isWide = LocalConfiguration.current.smallestScreenWidthDp >= 600
    val draftDestination = state.destination as? WorkspaceDestination.Draft
    val activeNotePath = state.destination.activeNotePath
    val persistedMarkdown = activeNotePath?.let { state.notesMap[it] }
        ?: draftDestination?.draft?.initialMarkdown.orEmpty()
    val parsedDoc = remember(persistedMarkdown) { NoteDocument(persistedMarkdown) }

    val groupId = state.activeGroupId
    val scopePath = LayeredSettingsResolver.scopePath(activeNotePath.orEmpty())
    val pagePins = remember(scopePath, groupId, state.sharedPathSettings, state.notesMap.keys, state.canMutateGroupSettings) {
        if (groupId == null) emptyList() else store.resolveWorkspacePinnedCommands(scopePath).launchableInWorkspace().filter {
            state.canMutateGroupSettings || it.pin.commandId != WorkspaceCommandID.NEW_NOTE
        }
    }
    var pinsExpanded by remember(groupId, activeNotePath) { mutableStateOf(false) }
    val activeView = remember(draftDestination, activeNotePath, persistedMarkdown, state.fileViews) {
        if (draftDestination != null || activeNotePath == null || !parsedDoc.isView) {
            null
        } else {
            state.viewDefinitionForStorage(activeNotePath)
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
    var editingContact by remember(state.activeGroupId, activeNotePath) { mutableStateOf(false) }

    LaunchedEffect(launcherPageAction) {
        val action = launcherPageAction ?: return@LaunchedEffect
        when (action) {
            LauncherPageAction.DELETE -> showDeleteConfirm = true
            LauncherPageAction.SETTINGS -> showPageSettings = true
            LauncherPageAction.CHANGES -> showChangesScreen = true
        }
        onLauncherPageActionHandled()
    }

    BackHandler(enabled = !drawerOpen && state.destination != WorkspaceDestination.Home) {
        store.navigateBack()
    }

    LaunchedEffect(state.activeGroupId, activeNotePath) {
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
            isReadOnly = !state.canMutateGroupSettings,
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

    val pluginHostState by store.pluginHost.state.collectAsState()
    var lastSelectionRange by remember(activeNotePath) { mutableStateOf(0 to 0) }
    val activeLogicalPath = remember(activeNotePath, state.notesMap.keys) {
        activeNotePath?.let { store.logicalPathForStorage(it) }
    }
    LaunchedEffect(activeLogicalPath, lastSelectionRange, persistedMarkdown) {
        store.pluginHost.editorSelectionProvider = {
            val lp = activeLogicalPath
            if (lp == null) null
            else {
                val s = lastSelectionRange.first.coerceIn(0, persistedMarkdown.length)
                val e = lastSelectionRange.second.coerceIn(s, persistedMarkdown.length)
                PluginEditorSelection(
                    logicalPath = lp,
                    utf16Start = s,
                    utf16EndExclusive = e,
                    selectedText = persistedMarkdown.substring(s, e),
                )
            }
        }
    }

    val topTitle = remember(state.destination, state.resolvedGroupTitle, parsedDoc, activeView) {
        when (val dest = state.destination) {
            WorkspaceDestination.Home -> state.resolvedGroupTitle
            is WorkspaceDestination.Draft -> parsedDoc.title?.takeIf(String::isNotBlank) ?: dest.draft.displayTitle
            is WorkspaceDestination.PluginPath -> dest.logicalPath.trimEnd('/').substringAfterLast('/').ifBlank { dest.logicalPath }
            is WorkspaceDestination.Note -> {
                if (activeView != null) {
                    activeView.title
                } else {
                    val title = parsedDoc.title?.takeIf { it.isNotBlank() }
                        ?: WorkspacePath.displayName(dest.path)
                    if (parsedDoc.icon != null) "${parsedDoc.icon} $title" else title
                }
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

                    val targetDir = activeNotePath?.let(WorkspacePath::parentDirectory).orEmpty()
                    IconButton(
                        onClick = { store.createNote(inDirectory = targetDir) },
                        modifier = Modifier.testTag("shell-new-note-button"),
                    ) {
                        Icon(Icons.Default.EditNote, contentDescription = "Create note")
                    }

                    if (pagePins.isNotEmpty()) {
                        Box {
                            IconButton(onClick = { pinsExpanded = true }) {
                                Icon(Icons.Default.Bolt, contentDescription = "Pinned Commands")
                            }
                            DropdownMenu(expanded = pinsExpanded, onDismissRequest = { pinsExpanded = false }) {
                                for (resolved in pagePins) {
                                    DropdownMenuItem(text = { Text(resolved.pin.displayLabel) }, onClick = {
                                        pinsExpanded = false
                                        onRunPinnedCommand(resolved, scopePath)
                                    })
                                }
                            }
                        }
                    }

                    if ((activeNotePath == null || activeNotePath !in state.notesMap || pendingSubNote != null) && groupId != null) {
                        IconButton(
                            onClick = onOpenCommands,
                            modifier = Modifier.testTag("open-command-palette"),
                        ) {
                            Icon(Icons.Default.Terminal, contentDescription = "Commands")
                        }
                    }

                    if (activeNotePath != null && state.notesMap.containsKey(activeNotePath) && pendingSubNote == null) {
                        if (editingContact) {
                            TextButton(
                                onClick = { store.setEditingMode(false) { editingContact = false } },
                                modifier = Modifier.testTag("contact-editor-done"),
                            ) { Text("Done") }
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
                                    text = { Text("Commands") },
                                    modifier = Modifier.testTag("open-command-palette"),
                                    trailingIcon = if (isWide) ({ Text(shortcutLabel) }) else null,
                                    onClick = {
                                        overflowExpanded = false
                                        onOpenCommands()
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
                                if (state.canMutateGroupSettings) {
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
                                    } else {
                                        DropdownMenuItem(
                                            text = { Text(if (entry?.isDirectlyArchived == true) "Restore from Archive" else "Archive") },
                                            onClick = {
                                                overflowExpanded = false
                                                store.setArchived(activeNotePath, archived = entry?.isDirectlyArchived != true)
                                            },
                                        )
                                    }
                                }
                                val noteDeepLink = state.activeGroupName.takeIf { it.isNotBlank() }?.let { groupName ->
                                    NotesInviteLinkParser.buildNoteUrl(workspaceName = groupName, logicalPath = activeNotePath)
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
                                val currentLogicalPath = store.pluginHost.selectedLogicalPath
                                if (currentLogicalPath != null) {
                                    val resourceKind = if (activeView != null) "spiti.view" else "spiti.note"
                                    val pluginActions = store.pluginHost.pathOverflowActions(resourceKind, currentLogicalPath)
                                    for (pluginAction in pluginActions) {
                                        DropdownMenuItem(
                                            text = { Text(pluginAction.title) },
                                            leadingIcon = { Icon(pluginAction.icon, contentDescription = null) },
                                            onClick = {
                                                overflowExpanded = false
                                                pluginAction.perform()
                                            },
                                        )
                                    }
                                }
                                if (store.canDeleteNote(activeNotePath, state)) {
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
                WorkspaceDestination.Home -> {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(32.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            Text(
                                text = state.resolvedGroupTitle,
                                style = MaterialTheme.typography.headlineSmall,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                            Text(
                                text = "Select a note from the sidebar or create a new one.",
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            Button(onClick = { store.createNote(inDirectory = "") }) {
                                Text("New Note")
                            }
                        }
                    }
                }
                is WorkspaceDestination.Note, is WorkspaceDestination.Draft -> {
                    val currentPath = dest.activeNotePath ?: draftDestination?.draft?.previewPath ?: return@Column
                    val isUnwritten = draftDestination != null && draftDestination.persistedPath == null
                    val editorIdentity = draftDestination?.draft?.id ?: currentPath
                    val activePending = pendingSubNote
                    if (activeView != null) {
                        WorkspaceViewContent(
                            definition = activeView,
                            state = state,
                            store = store,
                            onOpenTag = onOpenSearchTag,
                            onDelete = store::deleteView,
                        )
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
                    } else if (!isUnwritten && draftDestination == null && parsedDoc.isContact && (!editingContact || !state.canMutateGroupSettings)) {
                        CompositionLocalProvider(LocalResolveEmbedAsset provides store::resolveEmbedAsset) {
                            ContactDetailScreen(
                                notePath = currentPath,
                                state = state,
                                readAssetBytes = store::readAssetBytes,
                                onOpenNote = { store.openNote(it) },
                                onOpenTag = onOpenSearchTag,
                                onEdit = { editingContact = true },
                            )
                        }
                    } else {
                        val archiveLinkedNote: ((String) -> Unit)? = if (state.canMutateGroupSettings) {
                            { path -> store.setArchived(path, archived = true) }
                        } else null
                        CompositionLocalProvider(
                            LocalLinkRowArchive provides archiveLinkedNote,
                            LocalResolveEmbedAsset provides store::resolveEmbedAsset,
                        ) {
                            SegmentedNoteEditorScreen(
                                notePath = currentPath,
                                state = state,
                                onSaveNote = { path, markdown -> store.saveNote(path, markdown) },
                                onSaveLinkedNote = { result -> store.saveLinkedNote(groupId, result) },
                                onCreateCompanion = if (isUnwritten) null else { expectedParent, title, updateParent ->
                                    store.createLinkedCompanion(state.activeGroupId, currentPath, expectedParent, title, updateParent)
                                },
                                readAssetBytes = { assetPath -> store.readAssetBytes(assetPath) },
                                onImportAttachment = { file, originalFilename, rawNotePath ->
                                    val committedPath = if (isUnwritten) {
                                        val draftMarkdown = draftDestination?.draft?.initialMarkdown ?: "# Attachment\n"
                                        store.saveNote(rawNotePath, draftMarkdown)
                                        rawNotePath
                                    } else {
                                        rawNotePath
                                    }
                                    store.importAttachmentFromFile(file, originalFilename, committedPath)?.second
                                },
                                localAssetFile = store::localAssetFile,
                                onEditingModeChange = { editing ->
                                    store.setEditingMode(editing) {
                                        if (!editing) editingContact = false
                                    }
                                },
                                onOpenNote = { storagePath -> store.openNote(storagePath) },
                                onOpenTag = onOpenSearchTag,
                                onOpenPendingSubNote = { pending -> pendingSubNote = pending },
                                editorIdentity = editorIdentity,
                                inlineActions = InlineNoteActions(
                                    logicalPathForStorage = store::logicalPathForStorage,
                                    toggle = { path, expected, line ->
                                        store.toggleWorkspaceChecklist(state.activeGroupId, path, expected, line)
                                    },
                                    toggleEditor = { expected, line ->
                                        store.toggleEditorChecklist(state.activeGroupId, editorIdentity, expected, line)
                                    },
                                    moveNote = { path, expected, markdown ->
                                        store.saveNoteIfUnchanged(state.activeGroupId, path, expected, markdown)
                                    },
                                    evaluateView = { view, query, retention ->
                                        store.evaluateView(view, query, retention)
                                    },
                                    evaluateViewAtPath = { viewPath ->
                                        store.evaluateViewAtPath(viewPath)
                                    },
                                    evaluateInlineView = { hostPath, blockJson ->
                                        store.evaluateInlineView(hostPath, blockJson)
                                    },
                                    resolveView = store::resolveViewForExecution,
                                ),
                                directorySort = LayeredSettingsResolver.resolveFolderSort(
                                    LayeredSettingsResolver.scopePath(currentPath),
                                    state.sharedPathSettings,
                                ),
                                directorySortContext = remember(state.groupPresenceByPath, state.index, state.roster) {
                                    ItemSortContext(
                                        state.groupPresenceByPath,
                                        roster = state.roster,
                                        resolvedPropertiesByPath = state.index.resolvedPropertiesByPath,
                                    )
                                },
                                initialMarkdown = if (isUnwritten) draftDestination?.draft?.initialMarkdown else null,
                                acknowledgedSource = draftDestination?.acknowledgedSource,
                                onDraftChange = { _, base, markdown ->
                                    store.stageEditorDraft(state.activeGroupId, editorIdentity, base, markdown)
                                },
                                onPresenceSelectionChange = { start, end ->
                                    lastSelectionRange = (start ?: 0) to (end ?: start ?: 0)
                                    store.updatePresenceSelection(start, end)
                                },
                            )
                        }
                    }
                }
                is WorkspaceDestination.PluginPath -> {
                    WorkspacePluginContentView(
                        logicalPath = dest.logicalPath,
                        host = store.pluginHost,
                        onRedirectToRealNote = { storagePath -> store.openNote(storagePath) },
                        onOpenSettings = onOpenSettings,
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            }
        }
    }

    val activeOverlay = pluginHostState.activeOverlay
    if (activeOverlay != null) {
        val overlayContent = store.pluginHost.editorOverlayView(activeOverlay) {
            store.pluginHost.clearEditorOverlay()
        }
        if (overlayContent != null) {
            ModalBottomSheet(
                onDismissRequest = { store.pluginHost.clearEditorOverlay() },
            ) {
                overlayContent()
            }
        }
    }

    val focusedDecoration = pluginHostState.focusedDecoration
    if (focusedDecoration != null) {
        val (scopedId, lp) = focusedDecoration
        val cardContent = store.pluginHost.editorAnnotationCard(
            pluginId = scopedId.pluginId,
            decorationId = scopedId.itemId,
            logicalPath = lp,
            isFocused = true,
            onDismiss = { store.pluginHost.clearFocusedDecoration() },
        )
        if (cardContent != null) {
            ModalBottomSheet(
                onDismissRequest = { store.pluginHost.clearFocusedDecoration() },
            ) {
                Box(modifier = Modifier.padding(16.dp)) {
                    cardContent()
                }
            }
        }
    }

    val presentedPluginSheet = pluginHostState.presentedSheet
    if (presentedPluginSheet != null) {
        ModalBottomSheet(
            onDismissRequest = { store.pluginHost.dismissSheet() },
        ) {
            presentedPluginSheet()
        }
    }

    if (showPageSettings && activeNotePath != null) {
        val noteTitle = parsedDoc.title?.takeIf { it.isNotBlank() }
            ?: WorkspacePath.displayName(activeNotePath)
        PageSettingsSheet(
            notePath = activeNotePath,
            noteTitle = noteTitle,
            canViewChanges = true,
            onOpenProperties = { showPropertiesSheet = true },
            onOpenChanges = { showChangesScreen = true },
            onOpenPinnedCommands = {
                onConfigurePinnedCommands(
                    LayeredSettingsResolver.target(
                        activeNotePath,
                        noteTitle,
                        isDirectory = WorkspacePath.Catalog(state.notesMap.keys).hasChildren(activeNotePath),
                    )
                )
            },
            onDismiss = { showPageSettings = false },
        )
    }

    if (showPropertiesSheet && activeNotePath != null) {
        NotePropertiesSheet(
            document = parsedDoc,
            roster = state.roster,
            isReadOnly = !state.canMutateGroupSettings,
            workspacePropertyKeys = state.index.allPropertyKeys,
            onPropertyChange = { change ->
                if (state.canMutateGroupSettings) {
                    val updated = change.applyTo(persistedMarkdown)
                    if (updated != persistedMarkdown) {
                        store.saveNote(activeNotePath, updated)
                    }
                }
            },
            onDismiss = { showPropertiesSheet = false },
            readOnlyMetadataFields = state.readOnlyMetadataFields(activeNotePath),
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

@Composable
private fun WorkspaceViewContent(
    definition: WorkspaceView,
    state: WorkspaceUiState,
    store: WorkspaceStore,
    canPin: Boolean = true,
    onOpenTag: (String) -> Unit,
    onDelete: ((WorkspaceView) -> Unit)? = null,
    sourceMarkdown: String? = state.notesMap[definition.id],
    onSave: suspend (WorkspaceView, WorkspaceView, String?) -> String? = { draft, baseline, expectedSource ->
        store.saveView(state.activeGroupId, draft, baseline, expectedSource)
    },
    resolve: (WorkspaceView) -> ViewResolution = { draft ->
        store.resolveViewForExecution(draft)
    },
) {
    ViewScreen(
        view = definition,
        index = state.index,
        notesMap = state.notesMap,
        roster = state.roster,
        unseenPaths = state.unseenPaths,
        groupPresenceByPath = state.groupPresenceByPath,
        persistedPluginProperties = state.pluginOwnedPropertyDescriptors,
        sortFields = io.f7z.spiti.ui.views.buildSortFields(
            state.index.allPropertyKeys,
            store.pluginHost.computedPropertyDescriptors,
            state.pluginOwnedPropertyDescriptors,
        ),
        sidebarNodes = state.sidebarTree,
        evaluateView = { view, query, retention -> store.evaluateView(view, query, retention) },
        groupId = state.activeGroupId,
        canMutateHouseholdViews = state.canMutateGroupSettings,
        isReadOnly = state.syncStatus == SyncStatus.APPROVAL_REQUIRED,
        onSaveView = onSave,
        sourceMarkdown = sourceMarkdown,
        onDeleteView = onDelete,
        onOpenPage = { store.openNote(it) },
        onSaveNote = store::saveNote,
        onToggleChecklist = { path, expected, line ->
            store.toggleWorkspaceChecklist(state.activeGroupId, path, expected, line)
        },
        onCreateContactNote = { path, markdown -> store.createNoteAtPath(path, markdown) },
        onCreateCalendarNote = { path, markdown -> store.createViewNote(state.activeGroupId, path, markdown) },
        onOpenTagSearch = onOpenTag,
        onMoveKanbanNote = { path, expected, markdown ->
            store.saveNoteIfUnchanged(state.activeGroupId, path, expected, markdown)
        },
        resolveForEvaluation = resolve,
        baseViewCandidates = state.baseViewCandidates(definition.id),
        canPin = canPin,
    )
}

private fun WorkspaceUiState.baseViewCandidates(excluding: String?): List<WorkspaceView> = allViews
    .filter { it.extendsPath.isNullOrBlank() && !it.id.equals(excluding, ignoreCase = true) }
    .sortedBy { it.title.lowercase() }

internal suspend fun WorkspaceStore.createViewNote(groupId: String?, path: String, markdown: String): String? {
    if (groupId == null) return "Open a group to create a note."
    return try {
        if (createNoteIfAbsent(groupId, path, markdown)) null else "A note already exists at $path. Try again."
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        "Couldn’t create the note. Try again."
    }
}

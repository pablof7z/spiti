package io.f7z.spiti.ui.shell

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.domain.workspace.WorkspaceScope
import io.f7z.spiti.pluginkit.PluginLauncherPrompt
import io.f7z.spiti.state.WorkspaceStore
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.ui.commands.LauncherMode
import io.f7z.spiti.ui.commands.LauncherPreset
import io.f7z.spiti.ui.commands.LauncherTarget
import io.f7z.spiti.ui.commands.ShortcutAssignment
import io.f7z.spiti.ui.commands.ShortcutRecorder
import io.f7z.spiti.ui.commands.WorkspaceCommand
import io.f7z.spiti.ui.commands.WorkspaceCommandPalette
import io.f7z.spiti.ui.commands.WorkspaceHotkeys
import java.util.UUID

class WorkspaceLauncherSession {
    var isOpen by mutableStateOf(false)
        private set
    var mode by mutableStateOf(LauncherMode.QUICK_OPEN)
    var searchField by mutableStateOf(TextFieldValue())
    var commandField by mutableStateOf(TextFieldValue())
    var scopePath by mutableStateOf<String?>(null)
    var prompt by mutableStateOf<LauncherCommandPrompt?>(null)
        private set
    internal var searchOptions by mutableStateOf(LauncherSearchOptions(emptySet()))
        private set
    var revision by mutableIntStateOf(0)
        private set

    fun open(
        mode: LauncherMode,
        query: String = "",
        scopePath: String? = null,
        tags: Set<String> = emptySet(),
    ) {
        this.mode = mode
        this.scopePath = scopePath
        searchOptions = LauncherSearchOptions(tags)
        searchField = if (mode == LauncherMode.COMMANDS) TextFieldValue() else launcherField(query)
        commandField = if (mode == LauncherMode.COMMANDS) launcherField(query) else TextFieldValue()
        prompt = null
        revision++
        isOpen = true
    }

    fun requestInput(command: LauncherTarget.Command, request: PluginLauncherPrompt) {
        if (!isOpen) mode = LauncherMode.COMMANDS
        prompt = LauncherCommandPrompt(command, request)
        isOpen = true
    }

    fun cancelPrompt() {
        prompt = null
    }

    fun close() {
        prompt = null
        isOpen = false
    }

    fun preset(name: String): LauncherPreset = LauncherPreset(
        id = UUID.randomUUID().toString(),
        name = name,
        mode = mode,
        query = if (mode == LauncherMode.COMMANDS) commandField.text else searchField.text,
        scopePath = if (mode == LauncherMode.COMMANDS) null else scopePath,
    )
}

data class LauncherCommandPrompt(val command: LauncherTarget.Command, val request: PluginLauncherPrompt)

private fun launcherField(text: String, select: Boolean = false): TextFieldValue =
    TextFieldValue(text, if (select) TextRange(0, text.length) else TextRange(text.length))

internal fun resolveLauncherScope(state: WorkspaceUiState, scopePath: String?): WorkspaceScope? {
    if (scopePath == null || scopePath == "/") return WorkspaceScope.home
    val storagePath = state.index.notePaths.resolveLogical(scopePath) ?: return null
    return WorkspaceScope.create(storagePath)
}

@Composable
internal fun WorkspaceLauncher(
    launcher: WorkspaceLauncherSession,
    state: WorkspaceUiState,
    store: WorkspaceStore,
    hotkeys: WorkspaceHotkeys,
    commands: List<WorkspaceCommand>,
    recentCommands: List<String>,
    onDispatch: (LauncherTarget, String?) -> Unit,
) {
    var savingPreset by remember { mutableStateOf(false) }
    var managingPresets by remember { mutableStateOf(false) }
    var assignment by remember { mutableStateOf<ShortcutAssignment?>(null) }
    var menuOpen by remember { mutableStateOf(false) }
    var scopeMenuOpen by remember { mutableStateOf(false) }

    val groupId = state.activeGroupId
    val recentSearches = remember(groupId) { store.recentSearchesStoreOrNull()?.entries.orEmpty() }
    val quickOpenHistory = remember(groupId) { store.quickOpenHistory() }
    val catalog = state.index.notePaths
    val currentStorage = state.destination.activeNotePath
    val currentPath = currentStorage?.takeIf(catalog::containsStorage)?.let(catalog::logicalPath)
        ?.takeUnless { it == "/" }
    val scope = resolveLauncherScope(state, launcher.scopePath)
    val readIconAsset = remember(store, groupId, state.assetRevision) {
        { path: String -> store.readAssetBytes(path) }
    }

    val dismiss: () -> Unit = {
        if (launcher.prompt != null) launcher.cancelPrompt() else launcher.close()
    }

    Dialog(
        onDismissRequest = dismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Box(Modifier.fillMaxSize().imePadding(), contentAlignment = Alignment.TopCenter) {
            Surface(
                modifier = Modifier.widthIn(max = 760.dp).fillMaxSize().onPreviewKeyEvent { event ->
                    launcher.prompt == null && hotkeys.handle(event.nativeKeyEvent) { onDispatch(it, null) }
                }.testTag("workspace-launcher"),
            ) {
                Column {
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        IconButton(onClick = dismiss, modifier = Modifier.testTag("search-close-button")) {
                            Icon(Icons.Default.Close, contentDescription = "Close launcher")
                        }
                        if (launcher.prompt == null) {
                            Box {
                                TextButton(
                                    onClick = { menuOpen = true },
                                    modifier = Modifier.testTag("launcher-mode-menu"),
                                ) {
                                    Text(launcher.mode.label)
                                    Icon(Icons.Default.KeyboardArrowDown, contentDescription = "Change launcher mode")
                                }
                                DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                                    LauncherMode.entries.forEach { mode ->
                                        DropdownMenuItem(
                                            text = { Text(mode.label) },
                                            onClick = { launcher.mode = mode; menuOpen = false },
                                        )
                                    }
                                    if (hotkeys.keymap.presets.isNotEmpty()) {
                                        HorizontalDivider()
                                        hotkeys.keymap.presets.forEach { preset ->
                                            DropdownMenuItem(
                                                text = { Text(preset.name) },
                                                onClick = {
                                                    menuOpen = false
                                                    onDispatch(LauncherTarget.Preset(preset.id), null)
                                                },
                                            )
                                        }
                                    }
                                }
                            }
                            if (launcher.mode != LauncherMode.COMMANDS) {
                                Box(Modifier.weight(1f)) {
                                    TextButton(
                                        onClick = { scopeMenuOpen = true },
                                        modifier = Modifier.testTag("launcher-scope-menu"),
                                    ) {
                                        val activeScopePath = launcher.scopePath
                                        val scopeTitle = scope?.takeUnless { it.isHome }?.let {
                                            state.index.entry(it.rootPath)?.title ?: activeScopePath
                                        }
                                        Text(scopeTitle ?: "Whole workspace", maxLines = 1)
                                    }
                                    DropdownMenu(expanded = scopeMenuOpen, onDismissRequest = { scopeMenuOpen = false }) {
                                        DropdownMenuItem(
                                            text = { Text("Whole workspace") },
                                            onClick = { launcher.scopePath = null; scopeMenuOpen = false },
                                        )
                                        currentPath?.let { path ->
                                            DropdownMenuItem(
                                                text = { Text("Current page and children") },
                                                onClick = { launcher.scopePath = path; scopeMenuOpen = false },
                                            )
                                        }
                                    }
                                }
                            }
                            Box {
                                var more by remember { mutableStateOf(false) }
                                IconButton(onClick = { more = true }, modifier = Modifier.testTag("launcher-more")) {
                                    Icon(Icons.Default.MoreVert, contentDescription = "Launcher options")
                                }
                                DropdownMenu(expanded = more, onDismissRequest = { more = false }) {
                                    DropdownMenuItem(
                                        text = { Text("Save launcher preset") },
                                        onClick = { more = false; savingPreset = true },
                                    )
                                    if (hotkeys.keymap.presets.isNotEmpty()) {
                                        DropdownMenuItem(
                                            text = { Text("Manage launcher presets") },
                                            onClick = { more = false; managingPresets = true },
                                        )
                                    }
                                }
                            }
                        }
                    }
                    val prompt = launcher.prompt
                    when {
                        prompt != null -> key(prompt) {
                            LauncherPromptBody(prompt) { onDispatch(prompt.command, it) }
                        }
                        launcher.mode == LauncherMode.COMMANDS -> WorkspaceCommandPalette(
                            commands = commands,
                            recent = recentCommands,
                            query = launcher.commandField,
                            onQueryChange = { launcher.commandField = it },
                            onRun = { onDispatch(it, null) },
                            onAssignShortcut = { assignment = it },
                            onDismiss = dismiss,
                        )
                        scope == null -> Text(
                            "This scope is unavailable in the active workspace.",
                            modifier = Modifier.padding(16.dp),
                        )
                        else -> key(launcher.revision) {
                            SearchAndQuickOpenScreen(
                                index = state.index,
                                notesMap = state.notesMap,
                                roster = state.roster,
                                unseenPaths = state.unseenPaths,
                                groupPresenceByPath = state.groupPresenceByPath,
                                pathMetadata = state.pathMetadata,
                                sortFields = io.f7z.spiti.ui.views.buildSortFields(
                                    state.index.allPropertyKeys, store.pluginHost.computedPropertyDescriptors,
                                ),
                                sidebarNodes = state.sidebarTree,
                                activeFolder = currentStorage?.let(WorkspacePath::parentDirectory)?.ifEmpty { null },
                                activeScope = scope,
                                recentSearches = recentSearches,
                                readIconAsset = readIconAsset,
                                quickOpenHistory = quickOpenHistory,
                                launcher = launcher,
                                canMutateHouseholdViews = state.canMutateGroupSettings,
                                groupId = groupId,
                                onOpenNote = { path -> onDispatch(LauncherTarget.Path(catalog.logicalPath(path)), null) },
                                onCreateNote = { path ->
                                    if (groupId == store.uiState.value.activeGroupId && store.uiState.value.canMutateGroupSettings) {
                                        launcher.close()
                                        store.createNote(exactPath = path)
                                    }
                                },
                                onAssignPathShortcut = { path, title ->
                                    assignment = ShortcutAssignment(LauncherTarget.Path(catalog.logicalPath(path)), title)
                                },
                                onTogglePin = { path, _ -> store.togglePin(path) },
                                onRecordRecentSearch = { entry -> store.recordRecentSearch(entry) },
                                onDeleteRecentSearch = { id -> store.deleteRecentSearch(id) },
                                onClearRecentSearches = { store.clearRecentSearches() },
                                onSaveView = { view -> store.upsertView(view) },
                                onSaveNote = { path, markdown -> store.saveNote(path, markdown) },
                                onToggleChecklist = { path, expected, line ->
                                    store.toggleWorkspaceChecklist(groupId, path, expected, line)
                                },
                                onCreateCalendarNote = { path, markdown -> store.createViewNote(groupId, path, markdown) },
                            )
                        }
                    }
                }
            }
        }
    }

    if (savingPreset) {
        var name by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { savingPreset = false },
            title = { Text("Save launcher preset") },
            text = {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    label = { Text("Name") },
                    singleLine = true,
                    modifier = Modifier.testTag("launcher-preset-name"),
                )
            },
            confirmButton = {
                TextButton(enabled = name.isNotBlank(), modifier = Modifier.testTag("launcher-save-preset"), onClick = {
                    val preset = launcher.preset(name.trim())
                    hotkeys.savePreset(preset)
                    savingPreset = false
                    assignment = ShortcutAssignment(LauncherTarget.Preset(preset.id), preset.name)
                }) { Text("Save") }
            },
            dismissButton = { TextButton(onClick = { savingPreset = false }) { Text("Cancel") } },
        )
    }

    if (managingPresets) {
        AlertDialog(
            onDismissRequest = { managingPresets = false },
            title = { Text("Launcher presets") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    hotkeys.keymap.presets.forEach { preset ->
                        val target = LauncherTarget.Preset(preset.id)
                        ListItem(
                            headlineContent = { Text(preset.name) },
                            supportingContent = {
                                TextButton(onClick = { assignment = ShortcutAssignment(target, preset.name) }) {
                                    Text(hotkeys.keymap.bindingFor(target)?.shortcut?.label ?: "Assign shortcut")
                                }
                            },
                            trailingContent = {
                                TextButton(
                                    onClick = { hotkeys.removePreset(preset.id) },
                                    modifier = Modifier.testTag("launcher-remove-preset-${preset.name}"),
                                ) { Text("Remove") }
                            },
                        )
                    }
                }
            },
            confirmButton = { TextButton(onClick = { managingPresets = false }) { Text("Done") } },
        )
    }
    assignment?.let { active -> ShortcutRecorder(active, hotkeys) { assignment = null } }
}

@Composable
private fun LauncherPromptBody(prompt: LauncherCommandPrompt, onSubmit: (String) -> Unit) {
    val request = prompt.request
    var input by remember { mutableStateOf(launcherField(request.query, request.selectQuery)) }
    val focus = remember { FocusRequester() }
    val submit = { input.text.trim().takeIf(String::isNotEmpty)?.let(onSubmit); Unit }
    Column(Modifier.fillMaxWidth().padding(16.dp)) {
        request.scopePath?.let { Text(it) }
        OutlinedTextField(
            value = input,
            onValueChange = { input = it },
            label = { Text(request.verb) },
            singleLine = true,
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go),
            keyboardActions = KeyboardActions(onGo = { submit() }),
            modifier = Modifier.fillMaxWidth().focusRequester(focus)
                .onPreviewKeyEvent { event ->
                    if (event.type == KeyEventType.KeyDown && (event.key == Key.Enter || event.key == Key.NumPadEnter)) {
                        if (event.nativeKeyEvent.repeatCount == 0) submit()
                        true
                    } else false
                }
                .testTag("launcher-plugin-input"),
        )
        Button(
            enabled = input.text.isNotBlank(),
            onClick = submit,
            modifier = Modifier.align(Alignment.End).padding(top = 8.dp).testTag("launcher-plugin-submit"),
        ) { Text(request.verb) }
    }
    LaunchedEffect(Unit) { focus.requestFocus() }
}

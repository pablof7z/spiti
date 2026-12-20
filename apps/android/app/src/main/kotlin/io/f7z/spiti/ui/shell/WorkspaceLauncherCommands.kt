package io.f7z.spiti.ui.shell

import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.domain.markdown.formatWikilink
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.QuickActionSurface
import io.f7z.spiti.domain.views.ResolvedQuickAction
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.pluginkit.PluginCommandOutcome
import io.f7z.spiti.state.WorkspaceDestination
import io.f7z.spiti.state.WorkspaceStore
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.ui.commands.LauncherMode
import io.f7z.spiti.ui.commands.LauncherTarget
import io.f7z.spiti.ui.commands.WorkspaceCommand
import io.f7z.spiti.ui.commands.WorkspaceCommandID
import io.f7z.spiti.ui.commands.launchableInWorkspace
import io.f7z.spiti.ui.commands.targetDirectory

internal enum class LauncherPageAction { DELETE, SETTINGS, CHANGES }

internal fun workspaceLauncherCommands(
    state: WorkspaceUiState,
    store: WorkspaceStore,
    onOpenLauncher: (LauncherMode) -> Unit,
    onOpenSettings: () -> Unit,
    onPageAction: (LauncherPageAction) -> Unit,
    onCopy: (String) -> Unit,
): List<WorkspaceCommand> {
    val groupId = state.activeGroupId ?: return emptyList()
    val activeNotePath = state.destination.activeNotePath
    val currentNote = activeNotePath?.let { state.notesMap[it] }
    val catalog = state.index.notePaths
    val logicalPath = activeNotePath?.let(catalog::logicalPath)
    return buildList {
        fun addCommand(id: String, title: String, category: String, subtitle: String? = null, perform: () -> Unit) {
            add(WorkspaceCommand(LauncherTarget.Command(id), title, category, subtitle) {
                perform()
                PluginCommandOutcome.Handled
            })
        }
        if (state.canMutateGroupSettings) {
            val scope = LayeredSettingsResolver.scopePath(activeNotePath.orEmpty())
            for (action in PathQuickActions.resolve(
                scope, QuickActionSurface.PALETTE, groupId, state.localSettings, state.sharedPathSettings,
            ).launchableInWorkspace()) {
                val directory = action.targetDirectory() ?: continue
                add(WorkspaceCommand(
                    LauncherTarget.QuickAction(action.reference),
                    action.action.name,
                    "Quick Actions",
                    WorkspacePath.logicalDirectoryPath(directory),
                ))
            }
            addCommand(WorkspaceCommandID.NEW_NOTE, "Create note", "Note") {
                store.createNote(inDirectory = activeNotePath?.let(WorkspacePath::parentDirectory).orEmpty())
            }
            addCommand(WorkspaceCommandID.NEW_NOTE_ROOT, "Create note at workspace root", "Note") {
                store.createNote()
            }
        }
        if (activeNotePath != null && currentNote != null && logicalPath != null) {
            if (state.canMutateGroupSettings) {
                addCommand(WorkspaceCommandID.SAVE_NOTE, "Save note", "Note") { store.setEditingMode(false) }
                addCommand(WorkspaceCommandID.TOGGLE_PIN, if (state.isPinned(activeNotePath)) "Unpin note" else "Pin note", "Note") {
                    store.togglePin(activeNotePath)
                }
                if (store.canDeleteNote(activeNotePath, state)) {
                    addCommand(WorkspaceCommandID.DELETE_NOTE, "Delete note", "Note") { onPageAction(LauncherPageAction.DELETE) }
                }
            }
            addCommand(WorkspaceCommandID.PAGE_SETTINGS, "Page Settings", "Note") { onPageAction(LauncherPageAction.SETTINGS) }
            addCommand(WorkspaceCommandID.NOTE_HISTORY, "Changes", "Note") { onPageAction(LauncherPageAction.CHANGES) }
            addCommand(WorkspaceCommandID.COPY_MARKDOWN, "Copy Markdown", "Clipboard") { onCopy(currentNote) }
            addCommand(WorkspaceCommandID.COPY_RELATIVE_PATH, "Copy relative file path", "Clipboard") { onCopy(activeNotePath) }
            addCommand(WorkspaceCommandID.COPY_WIKILINK, "Copy wikilink", "Clipboard") { onCopy(formatWikilink(logicalPath)) }
            NotesInviteLinkParser.buildNoteDeepLinkUrl(groupId, activeNotePath)?.let { link ->
                addCommand(WorkspaceCommandID.COPY_SPITI_LINK, "Copy Spiti link", "Clipboard") { onCopy(link) }
            }
        }
        addCommand(WorkspaceCommandID.LAUNCHER, "Quick Open", "Navigation") { onOpenLauncher(LauncherMode.QUICK_OPEN) }
        addCommand(WorkspaceCommandID.SEARCH, "Search workspace", "Navigation") { onOpenLauncher(LauncherMode.SEARCH) }
        addCommand(WorkspaceCommandID.HOME, "Home", "Navigation") { store.selectDestination(WorkspaceDestination.Home) }
        addCommand(WorkspaceCommandID.BACK, "Back", "Navigation") { store.navigateBack() }
        addCommand(WorkspaceCommandID.FORWARD, "Forward", "Navigation") { store.navigateForward() }
        for (view in state.allViews) {
            add(WorkspaceCommand(LauncherTarget.Path(catalog.logicalPath(view.id)), view.title, "Views"))
        }
        for (group in state.joinedGroups) {
            addCommand(WorkspaceCommandID.switchGroup(group.id), group.name, "Groups") { store.switchGroup(group.id) }
        }
        for (plugin in store.pluginHost.launcherCommands()) {
            val command = plugin.command
            add(WorkspaceCommand(
                LauncherTarget.Command(plugin.canonicalCommandId), command.title, "Plugins", command.subtitle,
                perform = command.perform,
            ))
        }
        addCommand(WorkspaceCommandID.SETTINGS, "Settings", "Settings", perform = onOpenSettings)
    }
}

internal fun resolveLauncherQuickAction(target: LauncherTarget.QuickAction, state: WorkspaceUiState): ResolvedQuickAction? {
    val groupId = state.activeGroupId ?: return null
    if (!state.canMutateGroupSettings || !state.index.notePaths.containsLogicalScope(target.reference.anchor)) return null
    return PathQuickActions.resolvePaletteReference(target.reference, groupId, state.localSettings, state.sharedPathSettings)
}

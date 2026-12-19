package io.f7z.spiti.ui.shell

import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.domain.views.CommandSearchItem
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
import io.f7z.spiti.ui.commands.WorkspaceCommand

internal enum class LauncherPageAction { DELETE, SETTINGS, CHANGES }

internal fun workspaceLauncherCommands(
    state: WorkspaceUiState,
    store: WorkspaceStore,
    onRunQuickAction: (ResolvedQuickAction) -> Unit,
    onOpenLauncher: (LauncherMode) -> Unit,
    onOpenSettings: () -> Unit,
    onPageAction: (LauncherPageAction) -> Unit,
    onCopy: (String) -> Unit,
): List<WorkspaceCommand> {
    val groupId = state.activeGroupId ?: return emptyList()
    val activeNotePath = state.destination.activeNotePath
    val currentNote = activeNotePath?.let { state.notesMap[it] }
    val logicalPath = activeNotePath?.let(state.index.notePaths::logicalPath)
    return buildList {
        fun addCommand(id: String, title: String, category: String, subtitle: String? = null, perform: () -> Unit) {
            add(WorkspaceCommand(CommandSearchItem(id, title, category, subtitle)) {
                perform()
                PluginCommandOutcome.Handled
            })
        }
        if (state.canMutateGroupSettings) {
            val scope = activeNotePath?.let(LayeredSettingsResolver::scopePath) ?: "/"
            for (action in PathQuickActions.resolve(
                scope, QuickActionSurface.PALETTE, groupId, state.localSettings, state.sharedPathSettings,
            )) {
                addCommand("quick:${action.id}", action.action.name, "Quick Actions", action.targetDirectory.ifEmpty { "/" }) {
                    onRunQuickAction(action)
                }
            }
            addCommand("workspace.new-note", "Create note", "Note") {
                store.createNote(inDirectory = activeNotePath?.let(WorkspacePath::parentDirectory).orEmpty())
            }
            addCommand("workspace.new-note-root", "Create note at workspace root", "Note") {
                store.createNote(inDirectory = "")
            }
        }
        if (activeNotePath != null && currentNote != null && logicalPath != null) {
            if (state.canMutateGroupSettings) {
                addCommand("note.save", "Save note", "Note") { store.setEditingMode(false) }
                addCommand("launcher.toggle-pin", if (state.isPinned(activeNotePath)) "Unpin note" else "Pin note", "Note") {
                    store.togglePin(activeNotePath)
                }
                if (!activeNotePath.equals(WorkspacePath.ROOT_README, ignoreCase = true)) {
                    addCommand("delete-note", "Delete note", "Note") { onPageAction(LauncherPageAction.DELETE) }
                }
            }
            addCommand("note-settings", "Page Settings", "Note") { onPageAction(LauncherPageAction.SETTINGS) }
            addCommand("note-history", "Changes", "Note") { onPageAction(LauncherPageAction.CHANGES) }
            addCommand("copy-markdown", "Copy Markdown", "Clipboard") { onCopy(currentNote) }
            addCommand("copy-path", "Copy path", "Clipboard") { onCopy(activeNotePath) }
            addCommand("copy-wikilink", "Copy wikilink", "Clipboard") { onCopy("[[$logicalPath]]") }
            NotesInviteLinkParser.buildNoteDeepLinkUrl(groupId, activeNotePath)?.let { link ->
                addCommand("copy-note-link", "Copy Spiti link", "Clipboard") { onCopy(link) }
            }
        }
        addCommand("launcher.open", "Quick Open", "Navigation") { onOpenLauncher(LauncherMode.QUICK_OPEN) }
        addCommand("workspace.search", "Search workspace", "Navigation") { onOpenLauncher(LauncherMode.SEARCH) }
        addCommand("navigation.home", "Home", "Navigation") { store.selectDestination(WorkspaceDestination.Home) }
        addCommand("navigation.back", "Back", "Navigation") { store.navigateBack() }
        addCommand("navigation.forward", "Forward", "Navigation") { store.navigateForward() }
        for (view in state.allViews) {
            val path = state.index.notePaths.logicalPath(view.id)
            addCommand("view:$path", view.title, "Views") { store.openLogicalPath(path) }
        }
        for (group in state.joinedGroups) {
            addCommand("group:${group.id}", group.name, "Groups") { store.switchGroup(group.id) }
        }
        for (plugin in store.pluginHost.launcherCommands()) {
            val command = plugin.command
            add(WorkspaceCommand(
                CommandSearchItem(plugin.canonicalCommandId, command.title, "Plugins", command.subtitle),
                command.perform,
            ))
        }
        addCommand("app.settings", "Settings", "Settings", perform = onOpenSettings)
    }
}

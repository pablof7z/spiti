package io.f7z.spiti.ui.shell

import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.extensionpoints.PluginCommandOutcome
import io.f7z.spiti.state.WorkspaceDestination
import io.f7z.spiti.state.WorkspaceStore
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.ui.commands.LauncherMode
import io.f7z.spiti.ui.commands.LauncherTarget
import io.f7z.spiti.ui.commands.WorkspaceCommand
import io.f7z.spiti.ui.commands.WorkspaceCommandID
import io.f7z.spiti.state.launchableInWorkspace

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
    val baseCommands = buildList {
        fun addCommand(id: String, title: String, category: String, subtitle: String? = null, perform: () -> Unit) {
            add(WorkspaceCommand(LauncherTarget.Command(id), title, category, subtitle) {
                perform()
                PluginCommandOutcome.Handled
            })
        }
        if (state.canMutateGroupSettings) {
            addCommand(WorkspaceCommandID.NEW_NOTE, "Create note", "Note") {
                store.createNote(inDirectory = activeNotePath?.let(WorkspacePath::parentDirectory).orEmpty())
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
            NotesInviteLinkParser.buildNoteUrl(state.activeGroupName, logicalPath)?.let { uri ->
                addCommand(WorkspaceCommandID.COPY_URI, "Copy URI", "Clipboard") { onCopy(uri) }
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
            add(WorkspaceCommand(
                WorkspaceCommandID.switchGroupTarget(group.id),
                group.name,
                "Groups",
            ) {
                store.switchGroup(group.id)
                PluginCommandOutcome.Handled
            })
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

    val baseByTarget = baseCommands.associateBy { it.target }
    val scope = LayeredSettingsResolver.scopePath(activeNotePath.orEmpty())
    val pinnedCommands = buildList {
        for (resolved in store.resolveWorkspacePinnedCommands(scope).launchableInWorkspace()) {
            val pin = resolved.pin
            val cmdId = pin.commandId.takeIf { it.isNotBlank() } ?: continue
            if (cmdId == WorkspaceCommandID.OPEN_URI) {
                val uri = pin.arguments["uri"]?.takeIf { it.isNotBlank() } ?: continue
                val target = LauncherTarget.Command(cmdId, pin.arguments)
                if (target !in baseByTarget) {
                    add(WorkspaceCommand(target, pin.displayLabel, "Pinned", resolved.definedAt.authoredPath) {
                        store.openLogicalPath(uri) {}
                        PluginCommandOutcome.Handled
                    })
                }
            } else if (cmdId == WorkspaceCommandID.NEW_NOTE) {
                if (!state.canMutateGroupSettings) continue
                val target = LauncherTarget.Command(cmdId, pin.arguments)
                add(WorkspaceCommand(target, pin.displayLabel, "Pinned", resolved.definedAt.authoredPath) {
                    val dirArg = pin.arguments["directory"].orEmpty()
                    val dir = store.resolvePinnedCommandDirectory(scope, dirArg)
                        ?: return@WorkspaceCommand PluginCommandOutcome.Handled
                    store.createNote(inDirectory = dir)
                    PluginCommandOutcome.Handled
                })
            } else {
                val base = baseByTarget[LauncherTarget.Command(cmdId)] ?: continue
                val target = LauncherTarget.Command(cmdId, pin.arguments)
                if (target !in baseByTarget) {
                    add(WorkspaceCommand(target, pin.displayLabel, "Pinned", resolved.definedAt.authoredPath, base.perform))
                }
            }
        }
    }
    return pinnedCommands + baseCommands
}

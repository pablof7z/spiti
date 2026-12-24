package io.f7z.spiti.state

import io.f7z.spiti.domain.views.ResolvedPinnedCommand
import io.f7z.spiti.ui.commands.WorkspaceCommandID

private fun ResolvedPinnedCommand.canLaunchInWorkspace(): Boolean {
    val cmd = pin.commandId
    if (cmd == WorkspaceCommandID.NEW_NOTE) {
        // Android does not yet parse `type: template` notes; preserve template pins without failing.
        return pin.arguments["template"].isNullOrBlank()
    }
    return !cmd.isNullOrBlank() || !pin.path.isNullOrBlank()
}

internal fun List<ResolvedPinnedCommand>.launchableInWorkspace(): List<ResolvedPinnedCommand> =
    filter { it.canLaunchInWorkspace() }

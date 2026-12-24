package io.f7z.spiti.ui.commands

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.views.PathPinnedCommand
import io.f7z.spiti.domain.views.PinnedOpenDisposition
import io.f7z.spiti.domain.views.ResolvedPinnedCommand

@Composable
fun PinnedCommandsSettings(
    path: String,
    isValidDestination: (String) -> Boolean,
    sharedPins: List<PathPinnedCommand>,
    inheritedPins: List<ResolvedPinnedCommand>,
    canEditShared: Boolean,
    onSaveShared: (List<PathPinnedCommand>) -> Unit,
    onDismiss: () -> Unit,
) {
    var editing by remember(path, canEditShared) { mutableStateOf<PathPinnedCommand?>(null) }

    val pin = editing
    if (pin != null) {
        PinnedCommandEditor(
            pin = pin,
            validDirectory = isValidDestination,
            onCancel = { editing = null },
            onSave = { updated ->
                val updatedPins = if (pin.id.isBlank()) {
                    sharedPins + updated
                } else {
                    sharedPins.map { if (it.id == pin.id) updated else it }
                }
                onSaveShared(updatedPins)
                editing = null
            },
            onRemove = pin.id.takeIf(String::isNotBlank)?.let { id ->
                {
                    onSaveShared(sharedPins.filterNot { it.id == id })
                    editing = null
                }
            },
        )
        return
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Pinned Commands") },
        text = {
            Column(Modifier.heightIn(max = 360.dp).verticalScroll(rememberScrollState()).testTag("pinned-commands-settings")) {
                if (sharedPins.isEmpty()) {
                    Text("No pinned commands on this path", style = MaterialTheme.typography.bodyMedium)
                }
                for (item in sharedPins) {
                    TextButton(
                        enabled = canEditShared,
                        onClick = { editing = item },
                        modifier = Modifier.fillMaxWidth(),
                    ) { Text(item.displayLabel) }
                }
                TextButton(
                    enabled = canEditShared,
                    onClick = { editing = PathPinnedCommand(commandId = WorkspaceCommandID.NEW_NOTE) },
                    modifier = Modifier.testTag("pinned-command-add"),
                ) { Text("Add Pinned Command") }
                if (inheritedPins.isNotEmpty()) {
                    Text("Inherited", style = MaterialTheme.typography.titleSmall)
                    for (inherited in inheritedPins) {
                        Text(inherited.pin.displayLabel, style = MaterialTheme.typography.bodyMedium)
                        Text(
                            "From ${inherited.definedAt.authoredPath}",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Done") } },
    )
}

@Composable
private fun PinnedCommandEditor(
    pin: PathPinnedCommand,
    validDirectory: (String) -> Boolean,
    onCancel: () -> Unit,
    onSave: (PathPinnedCommand) -> Unit,
    onRemove: (() -> Unit)?,
) {
    var label by remember(pin) { mutableStateOf(pin.label.orEmpty()) }
    var directory by remember(pin) { mutableStateOf(pin.arguments["directory"].orEmpty()) }
    var targetPath by remember(pin) { mutableStateOf(pin.path.orEmpty()) }
    var disposition by remember(pin) { mutableStateOf(pin.disposition) }
    var dispositionMenu by remember { mutableStateOf(false) }
    var remove by remember { mutableStateOf(false) }

    val isPathPin = pin.commandId.isNullOrBlank() && !pin.path.isNullOrBlank()
    val commandId = if (isPathPin) null else (pin.commandId ?: WorkspaceCommandID.NEW_NOTE)
    val valid = if (isPathPin) {
        targetPath.isNotBlank()
    } else {
        directory.isBlank() || validDirectory(directory)
    }

    if (remove && onRemove != null) {
        AlertDialog(
            onDismissRequest = { remove = false },
            title = { Text("Remove this pinned command?") },
            confirmButton = { TextButton(onClick = onRemove) { Text("Remove") } },
            dismissButton = { TextButton(onClick = { remove = false }) { Text("Cancel") } },
        )
        return
    }

    AlertDialog(
        onDismissRequest = onCancel,
        title = { Text(if (pin.id.isBlank()) "Add Pinned Command" else "Edit Pinned Command") },
        text = {
            Column(
                Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                OutlinedTextField(
                    value = label,
                    onValueChange = { label = it },
                    label = { Text("Label (optional)") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                if (isPathPin) {
                    OutlinedTextField(
                        value = targetPath,
                        onValueChange = { targetPath = it },
                        label = { Text("Path") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                } else if (commandId == WorkspaceCommandID.NEW_NOTE) {
                    OutlinedTextField(
                        value = directory,
                        onValueChange = { directory = it },
                        label = { Text("Folder (optional)") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
                androidx.compose.foundation.layout.Box {
                    TextButton(onClick = { dispositionMenu = true }) {
                        Text(disposition?.displayName ?: "Open in: Default")
                    }
                    DropdownMenu(expanded = dispositionMenu, onDismissRequest = { dispositionMenu = false }) {
                        DropdownMenuItem(text = { Text("Default") }, onClick = {
                            disposition = null
                            dispositionMenu = false
                        })
                        PinnedOpenDisposition.entries.forEach { option ->
                            DropdownMenuItem(text = { Text(option.displayName) }, onClick = {
                                disposition = option
                                dispositionMenu = false
                            })
                        }
                    }
                }
                if (onRemove != null) TextButton(onClick = { remove = true }) { Text("Remove pinned command") }
            }
        },
        confirmButton = {
            TextButton(
                enabled = valid,
                onClick = {
                    if (isPathPin) {
                        onSave(
                            pin.copy(
                                commandId = null,
                                arguments = emptyMap(),
                                path = targetPath.trim(),
                                disposition = disposition,
                                label = label.trim().takeIf { it.isNotEmpty() },
                            )
                        )
                    } else {
                        val nextArgs = pin.arguments.toMutableMap()
                        val trimmedDir = directory.trim()
                        if (commandId == WorkspaceCommandID.NEW_NOTE) {
                            if (trimmedDir.isEmpty()) nextArgs.remove("directory") else nextArgs["directory"] = trimmedDir
                        }
                        onSave(
                            pin.copy(
                                commandId = commandId,
                                arguments = nextArgs,
                                path = null,
                                disposition = disposition,
                                label = label.trim().takeIf { it.isNotEmpty() },
                            )
                        )
                    }
                },
            ) { Text("Save") }
        },
        dismissButton = {
            TextButton(onClick = onCancel, modifier = Modifier.testTag("pinned-command-editor-cancel")) { Text("Cancel") }
        },
    )
}

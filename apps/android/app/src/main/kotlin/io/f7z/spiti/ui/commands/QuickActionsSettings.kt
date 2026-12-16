package io.f7z.spiti.ui.commands

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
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
import androidx.compose.material3.Checkbox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.views.PathQuickAction
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.QuickActionProperty
import io.f7z.spiti.domain.views.QuickActionScope
import io.f7z.spiti.domain.views.ResolvedQuickAction

@Composable
fun QuickActionsSettings(
    path: String,
    sharedActions: List<PathQuickAction>,
    inheritedActions: List<ResolvedQuickAction>,
    canEditShared: Boolean,
    onSaveShared: (List<PathQuickAction>) -> Unit,
    onDismiss: () -> Unit,
) {
    var editing by remember(path, canEditShared) { mutableStateOf<PathQuickAction?>(null) }

    val action = editing
    if (action != null) {
        QuickActionEditor(
            action = action,
            anchor = path,
            onCancel = { editing = null },
            onSave = { updated ->
                val updatedActions = if (action.id.isBlank()) {
                    sharedActions + updated
                } else {
                    sharedActions.map { if (it.id == action.id) updated else it }
                }
                onSaveShared(updatedActions)
                editing = null
            },
            onRemove = action.id.takeIf(String::isNotBlank)?.let { id ->
                {
                    onSaveShared(sharedActions.filterNot { it.id == id })
                    editing = null
                }
            },
        )
        return
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Quick Actions") },
        text = {
            Column(Modifier.heightIn(max = 360.dp).verticalScroll(rememberScrollState()).testTag("quick-actions-settings")) {
                if (sharedActions.isEmpty()) {
                    Text("No Quick Actions on this path", style = MaterialTheme.typography.bodyMedium)
                }
                for (item in sharedActions) {
                    TextButton(
                        enabled = canEditShared,
                        onClick = { editing = item },
                        modifier = Modifier.fillMaxWidth(),
                    ) { Text(item.name) }
                }
                TextButton(
                    enabled = canEditShared,
                    onClick = { editing = PathQuickAction(name = "") },
                    modifier = Modifier.testTag("quick-action-add"),
                ) { Text("Add Quick Action") }
                if (inheritedActions.isNotEmpty()) {
                    Text("Inherited", style = MaterialTheme.typography.titleSmall)
                    for (inherited in inheritedActions) {
                        val destination = inherited.targetDirectory.ifEmpty { "/" }
                        Text(inherited.action.name, style = MaterialTheme.typography.bodyMedium)
                        Text(
                            "From ${inherited.definedAt} → $destination",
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
private fun QuickActionEditor(
    action: PathQuickAction,
    anchor: String,
    onCancel: () -> Unit,
    onSave: (PathQuickAction) -> Unit,
    onRemove: (() -> Unit)?,
) {
    var draft by remember(action) { mutableStateOf(action) }
    var scopeMenu by remember { mutableStateOf(false) }
    var remove by remember { mutableStateOf(false) }
    val valid = draft.name.isNotBlank() &&
        PathQuickActions.targetDirectory(draft.targetPath, anchor) != null &&
        (draft.templatePath.isNullOrBlank() ||
            PathQuickActions.templateCandidates(draft.templatePath.orEmpty(), anchor, anchor).isNotEmpty()) &&
        draft.properties.all { PathQuickActions.supportsProperty(it.key) } &&
        draft.properties.map { it.normalizedKey }.distinct().size == draft.properties.size

    if (remove && onRemove != null) {
        AlertDialog(
            onDismissRequest = { remove = false },
            title = { Text("Remove this Quick Action?") },
            confirmButton = { TextButton(onClick = onRemove) { Text("Remove") } },
            dismissButton = { TextButton(onClick = { remove = false }) { Text("Cancel") } },
        )
        return
    }

    AlertDialog(
        onDismissRequest = onCancel,
        title = { Text(if (action.id.isBlank()) "New Quick Action" else "Edit Quick Action") },
        text = {
            Column(
                Modifier.heightIn(max = 480.dp).verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                QuickActionField(draft.name, "Name") { draft = draft.copy(name = it) }
                androidx.compose.foundation.layout.Box {
                    TextButton(onClick = { scopeMenu = true }) { Text(draft.scope.label) }
                    DropdownMenu(expanded = scopeMenu, onDismissRequest = { scopeMenu = false }) {
                        QuickActionScope.entries.forEach { option ->
                            DropdownMenuItem(text = { Text(option.label) }, onClick = {
                                draft = draft.copy(scope = option)
                                scopeMenu = false
                            })
                        }
                    }
                }
                QuickActionField(draft.targetPath, "Destination folder") { draft = draft.copy(targetPath = it) }
                QuickActionField(draft.defaultTitle.orEmpty(), "Default title") { draft = draft.copy(defaultTitle = it) }
                QuickActionField(draft.templatePath.orEmpty(), "Template note path") { draft = draft.copy(templatePath = it) }
                QuickActionField(draft.bodyTemplate.orEmpty(), "Markdown template", singleLine = false) {
                    draft = draft.copy(bodyTemplate = it)
                }
                Row {
                    Checkbox(
                        checked = draft.openInEditMode,
                        onCheckedChange = { draft = draft.copy(openInEditMode = it) },
                    )
                    TextButton(onClick = { draft = draft.copy(openInEditMode = !draft.openInEditMode) }) { Text("Open for editing") }
                }
                draft.properties.forEachIndexed { index, property ->
                    fun update(value: QuickActionProperty) {
                        draft = draft.copy(properties = draft.properties.mapIndexed { i, other -> if (i == index) value else other })
                    }
                    QuickActionField(property.key, "Property") { update(property.copy(key = it)) }
                    QuickActionField(property.defaultValue.orEmpty(), "Default value") { update(property.copy(defaultValue = it)) }
                    QuickActionField(property.allowedValues.joinToString(","), "Allowed choices") {
                        update(property.copy(allowedValues = it.split(',')))
                    }
                    TextButton(onClick = {
                        draft = draft.copy(properties = draft.properties.filterIndexed { i, _ -> i != index })
                    }) { Text("Remove property") }
                }
                TextButton(onClick = { draft = draft.copy(properties = draft.properties + QuickActionProperty("")) }) {
                    Text("Add property")
                }
                if (onRemove != null) TextButton(onClick = { remove = true }) { Text("Remove action") }
            }
        },
        confirmButton = {
            TextButton(
                enabled = valid,
                onClick = {
                    onSave(draft.copy(
                        name = draft.name.trim(),
                        targetPath = draft.targetPath.trim(),
                        defaultTitle = draft.defaultTitle?.trim()?.takeIf(String::isNotEmpty),
                        templatePath = draft.templatePath?.trim()?.takeIf(String::isNotEmpty),
                        properties = draft.properties.map {
                            it.copy(
                                key = it.key.trim(),
                                defaultValue = it.defaultValue?.trim()?.takeIf(String::isNotEmpty),
                                allowedValues = PathQuickActions.choices(it.allowedValues),
                            )
                        },
                    ))
                },
            ) { Text("Save") }
        },
        dismissButton = { TextButton(onClick = onCancel) { Text("Cancel") } },
    )
}

@Composable
private fun QuickActionField(value: String, label: String, singleLine: Boolean = true, onChange: (String) -> Unit) {
    OutlinedTextField(
        value = value,
        onValueChange = onChange,
        label = { Text(label) },
        singleLine = singleLine,
        modifier = Modifier.fillMaxWidth(),
    )
}

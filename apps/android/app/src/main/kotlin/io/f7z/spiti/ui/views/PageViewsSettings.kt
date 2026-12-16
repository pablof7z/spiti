package io.f7z.spiti.ui.views

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.views.AttachedViewSpec
import io.f7z.spiti.domain.views.SavedView
import io.f7z.spiti.domain.views.SavedViewOverlay
import java.util.UUID

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PageViewsSettingsSheet(
    attachments: List<AttachedViewSpec>,
    availableViews: List<SavedView>,
    canEdit: Boolean,
    onOpen: (AttachedViewSpec) -> Unit,
    onChange: (List<AttachedViewSpec>) -> Unit,
    onDismiss: () -> Unit,
) {
    var adding by remember { mutableStateOf(false) }
    var editing by remember { mutableStateOf<SavedViewOverlay?>(null) }
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Text(
            text = "Views",
            style = MaterialTheme.typography.titleLarge,
            modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp),
        )
        LazyColumn(Modifier.fillMaxWidth().heightIn(max = 420.dp).testTag("page-views-list")) {
            items(attachments, key = { it.id }) { attachment ->
                val title = when (attachment) {
                    is AttachedViewSpec.ViewNote ->
                        availableViews.firstOrNull { it.id.equals(attachment.path, true) }?.title ?: attachment.displayName
                    is AttachedViewSpec.Overlay -> attachment.displayName
                }
                ListItem(
                    headlineContent = { Text(title) },
                    modifier = Modifier.clickable { onOpen(attachment) },
                    trailingContent = {
                        if (canEdit) {
                            if (attachment is AttachedViewSpec.Overlay) {
                                IconButton(onClick = { editing = attachment.overlay }) {
                                    Icon(Icons.Default.Edit, contentDescription = "Rename $title")
                                }
                            }
                            IconButton(onClick = { onChange(attachments.filterNot { it.id == attachment.id }) }) {
                                Icon(Icons.Default.Delete, contentDescription = "Remove $title")
                            }
                        }
                    },
                )
            }
            if (canEdit) {
                item {
                    TextButton(onClick = { adding = true }, modifier = Modifier.testTag("page-add-view")) {
                        Icon(Icons.Default.Add, contentDescription = null)
                        Text("Add view")
                    }
                }
            }
        }
    }

    if (adding) {
        var name by remember { mutableStateOf("") }
        var base by remember { mutableStateOf<SavedView?>(null) }
        val attachedPaths = attachments.filterIsInstance<AttachedViewSpec.ViewNote>().map { it.path }
        AlertDialog(
            onDismissRequest = { adding = false },
            title = { Text("Add view") },
            text = {
                Column {
                    OutlinedTextField(
                        value = name,
                        onValueChange = { name = it },
                        label = { Text("New view name") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth().testTag("page-new-view-name"),
                    )
                    if (availableViews.isNotEmpty()) {
                        HorizontalDivider(Modifier.padding(vertical = 8.dp))
                        LazyColumn(Modifier.heightIn(max = 200.dp)) {
                            items(availableViews, key = { it.id }) { view ->
                                val alreadyAttached = attachedPaths.any { it.equals(view.id, ignoreCase = true) }
                                ListItem(
                                    headlineContent = { Text(view.title) },
                                    supportingContent = {
                                        val action = when {
                                            name.isBlank() && alreadyAttached -> "Already attached"
                                            name.isBlank() -> "Attach existing view"
                                            base?.id == view.id -> "Selected base"
                                            view.extendsPath == null -> "Use as base"
                                            else -> "Already extends a view"
                                        }
                                        Text(action)
                                    },
                                    modifier = Modifier.clickable {
                                        if (name.isBlank()) {
                                            if (!alreadyAttached) {
                                                onChange(attachments + AttachedViewSpec.ViewNote(view.id))
                                                adding = false
                                            }
                                        } else if (view.extendsPath == null) {
                                            base = if (base?.id == view.id) null else view
                                        }
                                    },
                                )
                            }
                        }
                    }
                }
            },
            confirmButton = {
                Button(
                    enabled = name.isNotBlank(),
                    onClick = {
                        val overlay = SavedViewOverlay(
                            id = UUID.randomUUID().toString(),
                            name = name.trim(),
                            extendsPath = base?.id,
                        )
                        onChange(attachments + AttachedViewSpec.Overlay(overlay))
                        adding = false
                    },
                ) { Text("Create") }
            },
            dismissButton = { TextButton(onClick = { adding = false }) { Text("Cancel") } },
        )
    }

    editing?.let { overlay ->
        var name by remember(overlay.id) { mutableStateOf(overlay.name) }
        AlertDialog(
            onDismissRequest = { editing = null },
            title = { Text("Rename view") },
            text = {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    label = { Text("View name") },
                    singleLine = true,
                )
            },
            confirmButton = {
                Button(
                    enabled = name.isNotBlank(),
                    onClick = {
                        val updated = AttachedViewSpec.Overlay(overlay.copy(name = name.trim()))
                        onChange(attachments.map { if (it.id == updated.id) updated else it })
                        editing = null
                    },
                ) { Text("Save") }
            },
            dismissButton = { TextButton(onClick = { editing = null }) { Text("Cancel") } },
        )
    }
}

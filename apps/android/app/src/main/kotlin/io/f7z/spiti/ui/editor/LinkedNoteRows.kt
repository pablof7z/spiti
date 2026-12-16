package io.f7z.spiti.ui.editor

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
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
import androidx.compose.ui.text.style.TextOverflow
import io.f7z.spiti.domain.markdown.ItemLink
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.workspace.WorkspacePath

internal data class LinkedRow(val raw: String, val item: ItemLink)

@Composable
internal fun LinkedNoteRows(
    rows: List<LinkedRow>,
    newline: String,
    notesMap: Map<String, String>,
    resolveNote: (String) -> String?,
    onOpenNote: (String) -> Unit,
    onOpenExternalUrl: (String) -> Unit,
    onReplace: ((String) -> Unit)?,
) {
    var editIndex by remember { mutableStateOf<Int?>(null) }
    var draft by remember { mutableStateOf("") }

    fun editRows(edit: MutableList<String>.() -> Unit) {
        val lines = rows.map { it.raw }.toMutableList()
        lines.edit()
        onReplace?.invoke(lines.joinToString(newline))
    }

    Column(Modifier.fillMaxWidth().testTag("markdown-link-list")) {
        rows.forEachIndexed { index, row ->
            val linkedPath = row.item.target?.let(resolveNote)
            val linkedSource = linkedPath?.let(notesMap::get)
            val linked = remember(linkedSource) { linkedSource?.let(::NoteDocument) }
            if (linked?.propertyValue("archived")?.equals("true", ignoreCase = true) == true) {
                return@forEachIndexed
            }
            val title = if (row.item.label == WorkspacePath.displayName(row.item.target.orEmpty())) {
                linked?.title ?: row.item.label
            } else {
                row.item.label
            }
            val subtitle = linked?.propertyValue("short-description") ?: linked?.propertyValue("description")
            val activate: (() -> Unit)? = when {
                row.item.isExternal -> { { row.item.target?.let(onOpenExternalUrl) } }
                linkedPath != null -> { { onOpenNote(linkedPath) } }
                else -> null
            }
            val icon = linked?.icon?.takeUnless(WorkspacePath::isSupportedImagePath)
            ListItem(
                headlineContent = { Text(title) },
                supportingContent = if (subtitle != null) {
                    { Text(subtitle, maxLines = 2, overflow = TextOverflow.Ellipsis) }
                } else null,
                leadingContent = if (icon != null) { { Text(icon) } } else null,
                trailingContent = if (onReplace == null) null else {
                    {
                        LinkRowActions(
                            canMoveUp = index > 0,
                            canMoveDown = index < rows.lastIndex,
                            edit = {
                                draft = row.raw.trim().drop(2).trim()
                                editIndex = index
                            },
                            move = { delta -> editRows { add(index + delta, removeAt(index)) } },
                            remove = { editRows { removeAt(index) } },
                        )
                    }
                },
                modifier = (if (activate == null) Modifier else Modifier.clickable(onClick = activate))
                    .testTag("markdown-link-row-$index"),
            )
        }
        if (onReplace != null) {
            IconButton(onClick = {
                editIndex = rows.size
                draft = ""
            }, modifier = Modifier.testTag("markdown-add-linked-row")) {
                Icon(Icons.Default.Add, contentDescription = "Add link")
            }
        }
    }

    val index = editIndex
    if (index != null && onReplace != null) {
        AlertDialog(
            onDismissRequest = { editIndex = null },
            title = { Text(if (index < rows.size) "Edit link" else "Add link") },
            text = {
                OutlinedTextField(
                    value = draft,
                    onValueChange = { draft = it },
                    label = { Text("Link or text") },
                    singleLine = true,
                )
            },
            confirmButton = {
                TextButton(enabled = draft.isNotBlank(), onClick = {
                    val text = draft.trim().replace('\n', ' ').replace('\r', ' ')
                    val markdown = if (WorkspacePath.isExternalURL(text)) "[$text](<$text>)" else text
                    editRows {
                        if (index < size) this[index] = "- $markdown" else add("- $markdown")
                    }
                    editIndex = null
                }) { Text("Save") }
            },
            dismissButton = { TextButton(onClick = { editIndex = null }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun LinkRowActions(
    canMoveUp: Boolean,
    canMoveDown: Boolean,
    edit: () -> Unit,
    move: (Int) -> Unit,
    remove: () -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { expanded = true }) {
            Icon(Icons.Default.MoreVert, contentDescription = "Link options")
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            DropdownMenuItem(text = { Text("Edit link") }, onClick = { expanded = false; edit() })
            if (canMoveUp) {
                DropdownMenuItem(text = { Text("Move up") }, onClick = { expanded = false; move(-1) })
            }
            if (canMoveDown) {
                DropdownMenuItem(text = { Text("Move down") }, onClick = { expanded = false; move(1) })
            }
            DropdownMenuItem(text = { Text("Remove") }, onClick = { expanded = false; remove() })
        }
    }
}

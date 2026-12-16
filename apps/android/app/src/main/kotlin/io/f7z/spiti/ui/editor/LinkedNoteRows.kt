package io.f7z.spiti.ui.editor

import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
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
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextOverflow
import io.f7z.spiti.domain.markdown.ItemLink
import io.f7z.spiti.domain.markdown.MarkdownBlocks
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.workspace.WorkspacePath
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

internal data class LinkedRow(val raw: String, val item: ItemLink)

@Composable
internal fun LinkedNoteRows(
    rows: List<LinkedRow>,
    newline: String,
    notesMap: Map<String, String>,
    sourcePath: String,
    resolveNote: (String) -> String?,
    isArchivedNote: (String) -> Boolean,
    onOpenNote: (String) -> Unit,
    onOpenExternalUrl: (String) -> Unit,
    onReplace: ((String) -> Unit)?,
    onCreateCompanion: (suspend (String, (String) -> String) -> Boolean)?,
    focusDirection: Int? = null,
    onFocusConsumed: () -> Unit = {},
    onMoveOutside: ((Int) -> Boolean)? = null,
) {
    var editIndex by remember { mutableStateOf<Int?>(null) }
    var draft by remember { mutableStateOf("") }
    var saving by remember { mutableStateOf(false) }
    var creationError by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    fun editRows(edit: MutableList<String>.() -> Unit) {
        val lines = rows.map { it.raw }.toMutableList()
        lines.edit()
        onReplace?.invoke(lines.joinToString(newline))
    }

    val visibleRows = rows.mapIndexedNotNull { index, row ->
        val linkedPath = row.item.target?.let(resolveNote)
        if (linkedPath != null && isArchivedNote(linkedPath)) null else Triple(index, row, linkedPath)
    }
    val visibleIndices = visibleRows.map { it.first }
    val rowFocus = remember(visibleIndices) { visibleIndices.map { FocusRequester() } }
    LaunchedEffect(focusDirection) {
        if (focusDirection != null && onReplace != null) {
            onFocusConsumed()
            val target = if (focusDirection > 0) rowFocus.firstOrNull() else rowFocus.lastOrNull()
            if (target == null) onMoveOutside?.invoke(focusDirection) else target.requestFocus()
        }
    }

    Column(Modifier.fillMaxWidth().testTag("markdown-link-list")) {
        visibleRows.forEachIndexed { position, (index, row, linkedPath) ->
            val linkedSource = linkedPath?.let(notesMap::get)
            val linked = remember(linkedSource) { linkedSource?.let(::NoteDocument) }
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
            var focused by remember(index) { mutableStateOf(false) }
            val keyboardNavigation = if (onReplace == null) Modifier else Modifier
                .focusRequester(rowFocus[position])
                .onFocusChanged { focused = it.isFocused }
                .onPreviewKeyEvent { event ->
                    if (event.type != KeyEventType.KeyDown || event.isShiftPressed) return@onPreviewKeyEvent false
                    val direction = when (event.key) {
                        Key.DirectionUp -> -1
                        Key.DirectionDown -> 1
                        else -> return@onPreviewKeyEvent false
                    }
                    val target = rowFocus.getOrNull(position + direction)
                    if (target == null) {
                        onMoveOutside?.invoke(direction) == true
                    } else {
                        target.requestFocus()
                        true
                    }
                }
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
                colors = if (focused) ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.surfaceContainerHigh)
                    else ListItemDefaults.colors(),
                modifier = keyboardNavigation.then(when {
                    activate != null -> Modifier.clickable(onClick = activate)
                    onReplace != null -> Modifier.focusable()
                    else -> Modifier
                }).testTag("markdown-link-row-$index"),
            )
        }
        if (onReplace != null) {
            IconButton(onClick = {
                editIndex = rows.size
                draft = ""
                creationError = false
            }, modifier = Modifier.testTag("markdown-add-linked-row")) {
                Icon(Icons.Default.Add, contentDescription = "Add link")
            }
        }
    }

    val index = editIndex
    if (index != null && onReplace != null) {
        val adding = index >= rows.size
        val text = draft.trim().replace('\n', ' ').replace('\r', ' ')
        val isTypedTitle = adding && text.isNotEmpty() && !WorkspacePath.isExternalURL(text) &&
            MarkdownBlocks.parseItemLink(text).target == null
        val pages = remember(notesMap, sourcePath, adding) {
            if (adding) notesMap.entries.asSequence()
                .filter { it.key != sourcePath && !isArchivedNote(it.key) }
                .map { (path, markdown) -> path to (NoteDocument(markdown).title ?: WorkspacePath.displayName(path)) }
                .sortedBy { it.second.lowercase() }
                .toList()
            else emptyList()
        }
        val suggestions = if (isTypedTitle) pages.filter { it.second.contains(text, ignoreCase = true) }.take(5) else emptyList()
        val exact = if (isTypedTitle) pages.firstOrNull { it.second.equals(text, ignoreCase = true) } else null
        fun link(path: String) = "[[${WorkspacePath.relativeLink(sourcePath, path)}]]"
        fun saveLink(markdown: String) {
            editRows {
                if (index < size) this[index] = "- $markdown" else add("- $markdown")
            }
            editIndex = null
        }
        AlertDialog(
            onDismissRequest = { if (!saving) editIndex = null },
            title = { Text(if (adding) "Add link" else "Edit link") },
            text = {
                Column {
                    OutlinedTextField(
                        value = draft,
                        onValueChange = { draft = it; creationError = false },
                        enabled = !saving,
                        label = { Text(if (adding) "Page title or URL" else "Link") },
                        singleLine = true,
                        modifier = Modifier.testTag("markdown-link-draft"),
                        isError = creationError,
                        supportingText = if (creationError) {
                            { Text("Couldn’t create the linked page. Your title is still here.") }
                        } else null,
                    )
                    for ((path, title) in suggestions) {
                        TextButton(enabled = !saving, onClick = { saveLink(link(path)) }) { Text(title) }
                    }
                }
            },
            confirmButton = {
                TextButton(enabled = text.isNotEmpty() && !saving, onClick = {
                    when {
                        WorkspacePath.isExternalURL(text) -> saveLink("[$text](<$text>)")
                        exact != null -> saveLink(link(exact.first))
                        isTypedTitle && onCreateCompanion != null -> {
                            saving = true
                            scope.launch {
                                try {
                                    val created = onCreateCompanion(text) { relativePath ->
                                        (rows.map { it.raw } + "- [[$relativePath]]").joinToString(newline)
                                    }
                                    if (created) editIndex = null else creationError = true
                                } catch (cancelled: CancellationException) {
                                    throw cancelled
                                } catch (_: Exception) {
                                    creationError = true
                                } finally {
                                    saving = false
                                }
                            }
                        }
                        else -> saveLink(text)
                    }
                }) { Text(if (isTypedTitle && exact == null && onCreateCompanion != null) "Create page" else "Save") }
            },
            dismissButton = { TextButton(enabled = !saving, onClick = { editIndex = null }) { Text("Cancel") } },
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

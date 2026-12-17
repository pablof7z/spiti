package io.f7z.spiti.ui.editor

import android.content.ClipData
import android.net.Uri
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.draganddrop.dragAndDropSource
import androidx.compose.foundation.draganddrop.dragAndDropTarget
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.DragHandle
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draganddrop.DragAndDropEvent
import androidx.compose.ui.draganddrop.DragAndDropTarget
import androidx.compose.ui.draganddrop.DragAndDropTransferData
import androidx.compose.ui.draganddrop.toAndroidDragEvent
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.markdown.ItemLink
import io.f7z.spiti.domain.markdown.MarkdownBlocks
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.ui.editor.WorkspaceMedia
import io.f7z.spiti.domain.workspace.WorkspacePath
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

internal val LocalLinkRowArchive = staticCompositionLocalOf<((String) -> Unit)?> { null }

internal data class LinkedRow(val raw: String, val item: ItemLink) {
    private val source = raw.trim().drop(1).trimStart()
    private val wikilink = source.startsWith("[[")
    val target = when {
        wikilink -> source.removeSurrounding("[[", "]]").substringBefore('|')
        source.contains("](") -> source.substringAfter("](").removeSuffix(")").removeSurrounding("<", ">")
        else -> item.target.orEmpty()
    }

    fun displayTitle(linked: NoteDocument?): String = if (wikilink && '|' !in source) {
        linked?.title ?: item.label
    } else item.label

    fun editing(title: String, changedTarget: String, displayedTitle: String): String? {
        if (target == changedTarget && title == displayedTitle) return raw
        val bullet = raw.trimStart().first()
        val external = WorkspacePath.isExternalURL(changedTarget)
        val defaultTitle = if (external) Uri.parse(changedTarget).host ?: changedTarget else WorkspacePath.displayName(changedTarget)
        val label = title.ifBlank { defaultTitle }
        val code = if (wikilink && !external) {
            val alias = if (title.isBlank() || (target == changedTarget && title == displayedTitle)) "" else "|$label"
            "[[$changedTarget$alias]]"
        } else "[$label](<$changedTarget>)"
        return if (MarkdownBlocks.parseItemLink(code).target == null) null else "$bullet $code"
    }
}

private const val ADD_LINK = -1

private data class InlineLinkEdit(
    val index: Int,
    val primary: TextFieldValue,
    val target: String = "",
    val original: LinkedRow? = null,
    val displayedTitle: String = "",
    val lastStaged: String? = null,
    val lastObserved: String? = null,
)

private data class LinkDrag(val owner: Any, val source: Int)

@OptIn(ExperimentalFoundationApi::class, ExperimentalMaterial3Api::class)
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
    val canEdit = onReplace != null
    val archiveLink = LocalLinkRowArchive.current
    var editor by remember { mutableStateOf<InlineLinkEdit?>(null) }
    var targetFocused by remember { mutableStateOf(false) }
    var pendingFieldFocus by remember { mutableStateOf<Int?>(null) }
    var removing by remember { mutableStateOf<Pair<Int, LinkedRow>?>(null) }
    val dragOwner = remember { Any() }
    var draggedIndex by remember { mutableStateOf<Int?>(null) }
    var previewOrder by remember { mutableStateOf<List<Int>?>(null) }
    var dragSnapshot by remember { mutableStateOf<List<LinkedRow>?>(null) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val focusManager = LocalFocusManager.current

    fun editRows(edit: MutableList<String>.() -> Unit) {
        val lines = rows.map { it.raw }.toMutableList()
        lines.edit()
        onReplace?.invoke(lines.joinToString(newline))
    }

    val visibleRows = rows.mapIndexedNotNull { index, row ->
        val linkedPath = row.item.target?.let(resolveNote)
        if (linkedPath != null && isArchivedNote(linkedPath) && editor?.index != index) null else Triple(index, row, linkedPath)
    }
    val visibleIndices = visibleRows.map { it.first }
    fun moveRow(index: Int, neighbor: Int) = editRows {
        val held = this[index]
        this[index] = this[neighbor]
        this[neighbor] = held
    }

    fun previewMove(source: Int, target: Int) {
        if (source == target) return
        val order = previewOrder ?: visibleIndices
        val from = order.indexOf(source)
        val insertion = order.indexOf(target)
        if (from < 0 || insertion < 0) return
        previewOrder = order.toMutableList().apply { add(insertion, removeAt(from)) }
    }

    fun clearDrag() {
        previewOrder = null
        draggedIndex = null
        dragSnapshot = null
    }

    fun commitDrop(): Boolean {
        val order = previewOrder ?: return false
        if (dragSnapshot != rows || order.toSet() != visibleIndices.toSet()) {
            clearDrag()
            return false
        }
        if (order != visibleIndices) editRows {
            for ((position, index) in visibleIndices.withIndex()) this[index] = rows[order[position]].raw
        }
        clearDrag()
        return true
    }

    fun begin(index: Int, offset: Int? = null) {
        val row = rows.getOrNull(index)
        val path = row?.item?.target?.let(resolveNote)
        val linked = path?.let(notesMap::get)?.let(::NoteDocument)
        val title = row?.displayTitle(linked).orEmpty()
        if (editor?.index != index) pendingFieldFocus = index
        editor = InlineLinkEdit(
            index,
            TextFieldValue(title, TextRange(offset?.coerceIn(0, title.length) ?: title.length)),
            target = row?.target.orEmpty(),
            original = row,
            displayedTitle = title,
        )
        targetFocused = false
        error = null
    }

    fun stageExisting(change: InlineLinkEdit): Boolean {
        val row = change.original ?: return true
        val target = change.target.singleLineValue()
        val next = row.editing(change.primary.text.singleLineValue(), target, change.displayedTitle)
        val current = rows.getOrNull(change.index)?.raw
        if (current == null || (current != row.raw && current != change.lastStaged && current != change.lastObserved)) {
            editor = change
            error = "This link changed while you were editing. Your changes are still here."
            return false
        }
        if (target.isBlank() || next == null) {
            editor = change
            error = "Check the note path or URL. Your changes are still here."
            return false
        }
        editor = change.copy(lastStaged = next, lastObserved = current)
        error = null
        if (next != (change.lastStaged ?: current)) editRows { this[change.index] = next }
        return true
    }

    fun updateExisting(index: Int, update: (InlineLinkEdit) -> InlineLinkEdit) {
        val active = editor?.takeIf { it.index == index } ?: return
        stageExisting(update(active))
    }

    fun commitExisting(): Boolean {
        val change = editor ?: return true
        if (change.original == null) return true
        if (!stageExisting(change)) return false
        editor = null
        return true
    }

    val linkQuery = editor?.let { if (it.index == ADD_LINK) it.primary.text else it.target }?.singleLineValue().orEmpty()
    val pages = remember(notesMap, sourcePath, editor != null) {
        if (editor == null) emptyList() else notesMap.entries.asSequence()
            .filter { it.key != sourcePath && !isArchivedNote(it.key) }
            .map { (path, markdown) -> path to NoteDocument(markdown) }
            .filterNot { it.second.isView }
            .map { (path, doc) -> path to (doc.title ?: WorkspacePath.displayName(path)) }
            .toList()
    }
    val exact = remember(pages, linkQuery) {
        pages.firstOrNull { (_, title) -> title.equals(linkQuery, ignoreCase = true) }
            ?: pages.firstOrNull { (path, _) -> path.equals(linkQuery, ignoreCase = true) }
    }
    val suggestions = remember(pages, linkQuery, exact) {
        if (linkQuery.isBlank() || WorkspacePath.isExternalURL(linkQuery)) emptyList() else buildList {
            exact?.let(::add)
            pages.asSequence().filter { (path, title) ->
                path != exact?.first && (title.contains(linkQuery, ignoreCase = true) || path.contains(linkQuery, ignoreCase = true))
            }.take(8 - size).toCollection(this)
        }
    }
    fun link(path: String) = "[[${WorkspacePath.relativeLink(sourcePath, path)}]]"

    fun finishAdd(keepAdding: Boolean, after: () -> Unit = {}) {
        if (keepAdding) begin(ADD_LINK) else editor = null
        after()
    }

    fun addLink(markdown: String, keepAdding: Boolean, after: () -> Unit = {}) {
        if (saving || editor?.index != ADD_LINK) return
        // The button, keyboard and focus loss all use the same draft. Consume it before changing the note.
        editor = null
        editRows { add("- $markdown") }
        finishAdd(keepAdding, after)
    }

    fun commitAdd(keepAdding: Boolean, after: () -> Unit = {}) {
        if (saving) return
        val draft = editor?.takeIf { it.index == ADD_LINK } ?: return
        val text = draft.primary.text.singleLineValue()
        when {
            text.isBlank() -> finishAdd(false, after)
            WorkspacePath.isExternalURL(text) -> addLink("[${Uri.parse(text).host ?: text}](<$text>)", keepAdding, after)
            exact != null -> addLink(link(exact.first), keepAdding, after)
            MarkdownBlocks.parseItemLink(text).target != null -> addLink(text, keepAdding, after)
            onCreateCompanion != null -> {
                saving = true
                scope.launch {
                    try {
                        val created = onCreateCompanion(text) { relativePath ->
                            (rows.map { it.raw } + "- [[$relativePath]]").joinToString(newline)
                        }
                        if (created) finishAdd(keepAdding, after)
                        else error = "Couldn’t create the linked page. Your title is still here."
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        error = "Couldn’t create the linked page. Your title is still here."
                    } finally {
                        saving = false
                    }
                }
            }
        }
    }

    fun switchTo(index: Int, offset: Int? = null) {
        if (saving) return
        if (editor?.index == ADD_LINK) commitAdd(keepAdding = false) { begin(index, offset) }
        else if (commitExisting()) begin(index, offset)
    }

    fun openLink(open: () -> Unit) {
        if (saving) return
        if (editor?.index == ADD_LINK) commitAdd(keepAdding = false, after = open)
        else if (commitExisting()) open()
    }

    fun moveFromEdit(index: Int, delta: Int) {
        if (saving) return
        val position = visibleIndices.indexOf(index)
        val neighbor = visibleIndices.getOrNull(position + delta)
        if (neighbor != null) switchTo(neighbor)
        else if (delta > 0) switchTo(ADD_LINK)
        else if (commitExisting() && onMoveOutside?.invoke(-1) != true) focusManager.clearFocus()
    }

    fun moveFromAdd(delta: Int) {
        commitAdd(keepAdding = false) {
            val last = visibleIndices.lastOrNull()
            if (delta < 0 && last != null) begin(last)
            else if (onMoveOutside?.invoke(delta) != true) focusManager.clearFocus()
        }
    }

    LaunchedEffect(focusDirection, canEdit) {
        if (!canEdit) {
            editor = null
            pendingFieldFocus = null
        } else if (focusDirection != null) {
            onFocusConsumed()
            val index = if (focusDirection > 0) visibleIndices.firstOrNull() else visibleIndices.lastOrNull()
            begin(index ?: ADD_LINK)
        }
    }

    val latestBlur by rememberUpdatedState {
        if (editor?.index == ADD_LINK) commitAdd(keepAdding = false) else commitExisting()
        Unit
    }
    var hadFocus by remember { mutableStateOf(false) }
    Column(
        Modifier.fillMaxWidth().testTag("markdown-link-list")
            .onFocusChanged {
                if (hadFocus && !it.hasFocus && pendingFieldFocus == null) {
                    val blurred = editor
                    scope.launch {
                        withFrameNanos { }
                        if (!hadFocus && editor == blurred && pendingFieldFocus == null) latestBlur()
                    }
                }
                hadFocus = it.hasFocus
            }.focusGroup(),
    ) {
        val displayed = previewOrder?.mapNotNull { id -> visibleRows.firstOrNull { it.first == id } } ?: visibleRows
        displayed.forEach { (index, row, linkedPath) -> key(index) {
            val position = visibleIndices.indexOf(index)
            val linkedSource = linkedPath?.let(notesMap::get)
            val linked = remember(linkedSource) { linkedSource?.let(::NoteDocument) }
            val title = row.displayTitle(linked)
            val subtitle = linked?.propertyValue("short-description") ?: linked?.propertyValue("description")
            val activate: (() -> Unit)? = when {
                row.item.isExternal -> { { row.item.target?.let(onOpenExternalUrl) } }
                linkedPath != null -> { { onOpenNote(linkedPath) } }
                else -> null
            }
            val icon = linked?.icon?.takeUnless(WorkspaceMedia::isImagePath)
            val active = editor?.takeIf { it.index == index }
            if (active == null) {
                var titleLayout by remember { mutableStateOf<TextLayoutResult?>(null) }
                val beginEditing by rememberUpdatedState<(Int?) -> Unit> { switchTo(index, it) }
                val editTitle = if (!canEdit) Modifier else Modifier
                    .pointerInput(Unit) {
                        detectTapGestures { point -> beginEditing(titleLayout?.getOffsetForPosition(point)) }
                    }.semantics(mergeDescendants = true) {
                        onClick(label = "Edit link title") { beginEditing(null); true }
                    }.testTag("markdown-link-display-title-$index")
                val display: @Composable () -> Unit = { ListItem(
                    headlineContent = { Text(title, modifier = editTitle, onTextLayout = { titleLayout = it }) },
                    supportingContent = if (subtitle == null) null else {
                        { Text(subtitle, maxLines = 2, overflow = TextOverflow.Ellipsis) }
                    },
                    leadingContent = if (icon == null) null else { { Text(icon) } },
                    trailingContent = if (canEdit) {
                        {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                if (visibleRows.size > 1) Icon(
                                    Icons.Default.DragHandle, contentDescription = "Drag to reorder",
                                    modifier = Modifier.size(44.dp).dragAndDropSource {
                                        detectDragGesturesAfterLongPress(onDragStart = {
                                            draggedIndex = index
                                            previewOrder = visibleIndices
                                            dragSnapshot = rows
                                            startTransfer(DragAndDropTransferData(
                                                clipData = ClipData.newPlainText("Spiti link", ""),
                                                localState = LinkDrag(dragOwner, index),
                                            ))
                                        }) { change, _ -> change.consume() }
                                    }.padding(10.dp),
                                )
                                LinkRowActions(
                                    canMoveUp = position > 0,
                                    canMoveDown = position < visibleRows.lastIndex,
                                    edit = { switchTo(index) },
                                    move = { delta -> visibleIndices.getOrNull(position + delta)?.let { moveRow(index, it) } },
                                    archive = if (archiveLink != null && linkedPath != null && linked != null) {
                                        { archiveLink(linkedPath) }
                                    } else null,
                                    remove = { removing = index to row },
                                )
                            }
                        }
                    } else null,
                    colors = if (draggedIndex == index) ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.surfaceContainerHigh)
                        else ListItemDefaults.colors(),
                    modifier = (activate?.let { Modifier.clickable { openLink(it) } } ?: Modifier)
                        .testTag("markdown-link-row-$index"),
                ) }
                if (canEdit) {
                    val confirmSwipe by rememberUpdatedState<(SwipeToDismissBoxValue) -> Boolean> { value ->
                        when (value) {
                            SwipeToDismissBoxValue.StartToEnd -> switchTo(index)
                            SwipeToDismissBoxValue.EndToStart -> removing = index to row
                            SwipeToDismissBoxValue.Settled -> Unit
                        }
                        false
                    }
                    val swipe = rememberSwipeToDismissBoxState(confirmValueChange = { confirmSwipe(it) })
                    SwipeToDismissBox(
                        state = swipe,
                        gesturesEnabled = draggedIndex == null,
                        modifier = linkDropTarget(
                            owner = dragOwner,
                            onHover = { source -> previewMove(source, index) },
                            onDrop = ::commitDrop,
                            onEnd = ::clearDrag,
                        ),
                        backgroundContent = {
                            val remove = swipe.dismissDirection == SwipeToDismissBoxValue.EndToStart
                            Box(
                                Modifier.fillMaxSize().padding(horizontal = 16.dp),
                                contentAlignment = if (remove) Alignment.CenterEnd else Alignment.CenterStart,
                            ) {
                                Icon(if (remove) Icons.Default.DeleteOutline else Icons.Default.Edit, contentDescription = null)
                            }
                        },
                    ) { display() }
                } else display()
            } else {
                val titleFocus = remember { FocusRequester() }
                val targetFocus = remember { FocusRequester() }
                val keyboard = LocalSoftwareKeyboardController.current
                LaunchedEffect(Unit) {
                    titleFocus.requestFocus()
                    if (pendingFieldFocus == index) pendingFieldFocus = null
                    keyboard?.show()
                }
                ListItem(
                    headlineContent = {
                        LinkInput(
                            value = active.primary,
                            onValueChange = { value -> updateExisting(index) { it.copy(primary = value) } },
                            label = "Display title", tag = "markdown-link-edit-title-$index",
                            style = MaterialTheme.typography.bodyLarge,
                            modifier = Modifier.focusRequester(titleFocus),
                            onMove = { moveFromEdit(index, it) },
                            onEscape = { if (commitExisting()) focusManager.clearFocus() },
                            onTab = { backwards -> if (backwards) moveFromEdit(index, -1) else targetFocus.requestFocus() },
                        )
                    },
                    supportingContent = {
                        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            InlineLinkField(
                                label = "Note path or URL", tag = "markdown-link-target-$index",
                                style = MaterialTheme.typography.bodySmall,
                                modifier = Modifier.focusRequester(targetFocus).onFocusChanged { targetFocused = it.isFocused },
                                onMove = { delta -> if (delta < 0) titleFocus.requestFocus() else moveFromEdit(index, 1) },
                                onEscape = { if (commitExisting()) focusManager.clearFocus() },
                                onTab = { backwards -> if (backwards) titleFocus.requestFocus() else moveFromEdit(index, 1) },
                            ) { style, input, decoration ->
                                BasicTextField(
                                    value = active.target,
                                    onValueChange = { value -> updateExisting(index) { it.copy(target = value) } },
                                    modifier = input, textStyle = style, singleLine = true,
                                    cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Next),
                                    keyboardActions = KeyboardActions(onNext = { moveFromEdit(index, 1) }),
                                    decorationBox = { inner -> decoration(active.target.isBlank(), inner) },
                                )
                            }
                            error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                            if (targetFocused) LinkSuggestions(suggestions) { path ->
                                updateExisting(index) { it.copy(target = WorkspacePath.relativeLink(sourcePath, path)) }
                                titleFocus.requestFocus()
                            }
                        }
                    },
                    leadingContent = if (icon == null) null else { { Text(icon) } },
                    trailingContent = if (activate == null) null else {
                        { IconButton(onClick = { if (commitExisting()) activate() }) {
                            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = "Open link")
                        } }
                    },
                    modifier = Modifier.testTag("markdown-link-row-$index"),
                )
            }
        } }
        val add = editor?.takeIf { it.index == ADD_LINK }
        if (canEdit && add == null && (hadFocus || editor != null)) {
            IconButton(onClick = { switchTo(ADD_LINK) }, modifier = Modifier.testTag("markdown-add-linked-row")) {
                Icon(Icons.Default.Add, contentDescription = "Add link")
            }
        } else if (canEdit && add != null) {
            val addFocus = remember { FocusRequester() }
            val keyboard = LocalSoftwareKeyboardController.current
            LaunchedEffect(Unit) {
                addFocus.requestFocus()
                if (pendingFieldFocus == ADD_LINK) pendingFieldFocus = null
                keyboard?.show()
            }
            ListItem(
                headlineContent = {
                    LinkInput(
                        value = add.primary,
                        onValueChange = { value ->
                            editor?.takeIf { it.index == ADD_LINK }?.let { active ->
                                editor = active.copy(primary = value)
                                error = null
                            }
                        },
                        label = "New page, existing page, or URL", tag = "markdown-link-draft",
                        style = MaterialTheme.typography.bodyLarge,
                        enabled = !saving,
                        modifier = Modifier.focusRequester(addFocus),
                        onMove = { moveFromAdd(it) },
                        onSubmit = { commitAdd(keepAdding = true) },
                        onEscape = { if (!saving) { editor = null; focusManager.clearFocus() } },
                    )
                },
                supportingContent = {
                    Column {
                        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                        LinkSuggestions(suggestions) { addLink(link(it), keepAdding = true) }
                    }
                },
                trailingContent = if (add.primary.text.isNotBlank()) {
                    { IconButton(enabled = !saving, onClick = { commitAdd(keepAdding = false) }) {
                        Icon(Icons.Default.ArrowUpward, contentDescription = if (exact == null &&
                            !WorkspacePath.isExternalURL(linkQuery) && MarkdownBlocks.parseItemLink(linkQuery).target == null
                        ) "Create page" else "Add link")
                    } }
                } else null,
            )
        }
    }

    val candidate = removing
    if (candidate != null) AlertDialog(
        onDismissRequest = { removing = null },
        title = { Text("Remove link?") },
        confirmButton = {
            TextButton(onClick = {
                editRows { if (getOrNull(candidate.first) == candidate.second.raw) removeAt(candidate.first) }
                removing = null
            }) { Text("Remove") }
        },
        dismissButton = { TextButton(onClick = { removing = null }) { Text("Cancel") } },
    )
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun linkDropTarget(
    owner: Any,
    onHover: (Int) -> Unit,
    onDrop: () -> Boolean,
    onEnd: () -> Unit,
): Modifier {
    val hover by rememberUpdatedState(onHover)
    val drop by rememberUpdatedState(onDrop)
    val end by rememberUpdatedState(onEnd)
    val target = remember(owner) {
        object : DragAndDropTarget {
            override fun onEntered(event: DragAndDropEvent) {
                val payload = event.toAndroidDragEvent().localState as? LinkDrag ?: return
                hover(payload.source)
            }
            override fun onDrop(event: DragAndDropEvent): Boolean = drop()
            override fun onEnded(event: DragAndDropEvent) = end()
        }
    }
    return Modifier.dragAndDropTarget(
        shouldStartDragAndDrop = { (it.toAndroidDragEvent().localState as? LinkDrag)?.owner === owner },
        target = target,
    )
}

private fun String.singleLineValue(): String = trim().replace('\n', ' ').replace('\r', ' ')

@Composable
private fun LinkInput(
    value: TextFieldValue,
    onValueChange: (TextFieldValue) -> Unit,
    label: String,
    tag: String,
    style: TextStyle,
    onMove: (Int) -> Unit,
    onEscape: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    onSubmit: () -> Unit = { onMove(1) },
    onTab: (Boolean) -> Unit = {},
) = InlineLinkField(label, tag, style, onMove, onEscape, onTab, modifier, onSubmit) { display, input, decoration ->
    BasicTextField(
        value = value, onValueChange = onValueChange,
        singleLine = true, enabled = enabled, modifier = input, textStyle = display,
        cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Next),
        keyboardActions = KeyboardActions(onNext = { onSubmit() }),
        decorationBox = { inner -> decoration(value.text.isEmpty(), inner) },
    )
}

@Composable
private fun InlineLinkField(
    label: String,
    tag: String,
    style: TextStyle,
    onMove: (Int) -> Unit,
    onEscape: () -> Unit,
    onTab: (Boolean) -> Unit,
    modifier: Modifier,
    onSubmit: () -> Unit = { onMove(1) },
    content: @Composable (TextStyle, Modifier, @Composable (Boolean, @Composable () -> Unit) -> Unit) -> Unit,
) {
    val display = style.copy(color = MaterialTheme.colorScheme.onSurface)
    val input = modifier.fillMaxWidth().testTag(tag).semantics { contentDescription = label }
        .onPreviewKeyEvent { event ->
            if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
            if (event.key == Key.Tab) { onTab(event.isShiftPressed); return@onPreviewKeyEvent true }
            if (event.isShiftPressed) return@onPreviewKeyEvent false
            when (event.key) {
                Key.DirectionDown -> onMove(1)
                Key.DirectionUp -> onMove(-1)
                Key.Enter -> onSubmit()
                Key.Escape -> onEscape()
                else -> return@onPreviewKeyEvent false
            }
            true
        }
    content(display, input) { isEmpty, inner ->
        Box {
            if (isEmpty) Text(label, style = style, color = MaterialTheme.colorScheme.onSurfaceVariant)
            inner()
        }
    }
}

@Composable
private fun LinkSuggestions(suggestions: List<Pair<String, String>>, onSelect: (String) -> Unit) {
    if (suggestions.isEmpty()) return
    Row(Modifier.horizontalScroll(rememberScrollState())) {
        for ((path, title) in suggestions) {
            TextButton(onClick = { onSelect(path) }) { Text(title, maxLines = 1) }
        }
    }
}

@Composable
private fun LinkRowActions(
    canMoveUp: Boolean,
    canMoveDown: Boolean,
    edit: () -> Unit,
    move: (Int) -> Unit,
    archive: (() -> Unit)?,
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
            if (archive != null) {
                DropdownMenuItem(text = { Text("Archive") }, onClick = { expanded = false; archive() })
            }
            DropdownMenuItem(text = { Text("Remove") }, onClick = { expanded = false; remove() })
        }
    }
}

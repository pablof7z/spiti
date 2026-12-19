package io.f7z.spiti.ui.views

import android.content.ClipData
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.draganddrop.dragAndDropSource
import androidx.compose.foundation.draganddrop.dragAndDropTarget
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.DragHandle
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedCard
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draganddrop.DragAndDropEvent
import androidx.compose.ui.draganddrop.DragAndDropTarget
import androidx.compose.ui.draganddrop.DragAndDropTransferData
import androidx.compose.ui.draganddrop.toAndroidDragEvent
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.views.KanbanMove
import io.f7z.spiti.domain.views.KanbanIdentity
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.FilterField
import io.f7z.spiti.domain.views.FilterGroup
import io.f7z.spiti.domain.views.FilterMatchMode
import io.f7z.spiti.domain.views.FilterNode
import io.f7z.spiti.domain.views.FilterOperator
import io.f7z.spiti.domain.views.FilterRule
import io.f7z.spiti.domain.views.FilterValue
import io.f7z.spiti.domain.views.KanbanBoard
import io.f7z.spiti.domain.views.KanbanBoardConfig
import io.f7z.spiti.domain.views.KanbanBoardResult
import io.f7z.spiti.domain.views.KanbanBucket
import io.f7z.spiti.domain.views.KanbanCardItem
import io.f7z.spiti.domain.views.KanbanChildCard
import io.f7z.spiti.domain.views.KanbanChildNotesMode
import io.f7z.spiti.domain.views.KanbanColumn
import io.f7z.spiti.domain.views.KanbanColumnColor
import io.f7z.spiti.domain.views.ViewAssigneeToken
import io.f7z.spiti.ui.editor.WorkspaceMedia
import io.f7z.spiti.domain.workspace.WorkspacePath
import java.util.UUID
import kotlinx.coroutines.launch

private data class BoardDrag(val surface: Any, val path: String, val fromColumn: String)

@Composable
internal fun KanbanScreen(
    viewKey: String,
    board: KanbanBoardResult,
    notesMap: Map<String, String>,
    issues: Map<String, String>,
    readOnly: Boolean,
    onOpenPage: (String) -> Unit,
    onMove: (path: String, target: KanbanColumn) -> Unit,
    onSetFolded: (column: KanbanColumn, folded: Boolean) -> Unit,
    onCreate: suspend (column: KanbanColumn, title: String, description: String) -> String?,
    onEditColumns: () -> Unit,
    onEditFilters: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var composer by rememberSaveable(viewKey) { mutableStateOf<String?>(null) }
    var explanation by remember(viewKey) { mutableStateOf<String?>(null) }
    val dragSurface = remember(viewKey) { Any() }
    var expandedCards by rememberSaveable(viewKey) { mutableStateOf(emptyList<String>()) }
    fun toggleChildren(path: String) {
        expandedCards = if (path in expandedCards) expandedCards - path else expandedCards + path
    }
    val scope = rememberCoroutineScope()
    var creating by remember(viewKey) { mutableStateOf(false) }
    var createError by rememberSaveable(viewKey) { mutableStateOf<String?>(null) }

    fun setComposer(columnId: String?) {
        if (creating) return
        composer = columnId
        createError = null
    }

    fun create(column: KanbanColumn, title: String, description: String) {
        if (creating || readOnly) return
        creating = true
        createError = null
        scope.launch {
            try {
                val error = onCreate(column, title, description)
                if (error == null) composer = null else createError = error
            } finally {
                creating = false
            }
        }
    }

    if (board.buckets.isEmpty()) {
        Column(
            modifier.fillMaxWidth().padding(24.dp).testTag("kanban-empty-columns"),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text("No columns", style = MaterialTheme.typography.titleMedium)
            if (!readOnly) TextButton(onClick = onEditColumns) { Text("Edit columns") }
        }
        return
    }

    BoxWithConstraints(modifier.fillMaxSize().testTag("kanban-board")) {
        val moveTargets = board.buckets.map { it.column }
            .filter { !it.isFallback && it.id !in issues }
        val wide = maxWidth >= 700.dp
        if (wide) {
            LazyRow(
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(12.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                if (board.totalVisibleCount == 0) {
                    item("kanban-empty-results") {
                        TextButton(onClick = onEditFilters, modifier = Modifier.testTag("kanban-empty-filters")) {
                            Text("No matching cards · Edit filters")
                        }
                    }
                }
                items(board.buckets, key = { it.column.id }) { bucket ->
                    val column = bucket.column
                    val canDrop = !readOnly && column in moveTargets
                    val drop = if (canDrop) Modifier.boardDropTarget(dragSurface, column, onMove) else Modifier
                    Surface(
                        modifier = Modifier.width(280.dp).fillMaxHeight().then(drop),
                        color = MaterialTheme.colorScheme.surfaceContainerLow,
                        shape = MaterialTheme.shapes.medium,
                    ) {
                        LazyColumn(
                            modifier = Modifier.fillMaxSize(),
                            contentPadding = PaddingValues(8.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            bucketContent(
                                bucket, composer, notesMap, readOnly, moveTargets, issues[column.id], dragSurface,
                                onOpenPage, onMove, onSetFolded, ::create, ::setComposer, { explanation = it },
                                creating, createError, { createError = null }, expandedCards, ::toggleChildren,
                            )
                        }
                    }
                }
            }
        } else {
            LazyColumn(
                modifier = Modifier.fillMaxSize().testTag("kanban-column-list"),
                contentPadding = PaddingValues(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                for (bucket in board.buckets) {
                    bucketContent(
                        bucket, composer, notesMap, readOnly, moveTargets, issues[bucket.column.id], null,
                        onOpenPage, onMove, onSetFolded, ::create, ::setComposer, { explanation = it },
                        creating, createError, { createError = null }, expandedCards, ::toggleChildren,
                    )
                }
                if (board.totalVisibleCount == 0) {
                    item("kanban-empty-results") {
                        TextButton(onClick = onEditFilters, modifier = Modifier.testTag("kanban-empty-filters")) {
                            Text("No matching cards · Edit filters")
                        }
                    }
                }
            }
        }
    }

    explanation?.let { issue ->
        AlertDialog(
            onDismissRequest = { explanation = null },
            title = { Text("Column rules") },
            text = { Text(issue) },
            confirmButton = { TextButton(onClick = { explanation = null }) { Text("Done") } },
        )
    }
}

private fun LazyListScope.bucketContent(
    bucket: KanbanBucket,
    composer: String?,
    notesMap: Map<String, String>,
    readOnly: Boolean,
    moveTargets: List<KanbanColumn>,
    issue: String?,
    dragSurface: Any?,
    onOpenPage: (String) -> Unit,
    onMove: (String, KanbanColumn) -> Unit,
    onSetFolded: (KanbanColumn, Boolean) -> Unit,
    onCreate: (KanbanColumn, String, String) -> Unit,
    setComposer: (String?) -> Unit,
    onIssue: (String) -> Unit,
    creating: Boolean,
    createError: String?,
    onEditDraft: () -> Unit,
    expandedCards: List<String>,
    onToggleChildren: (String) -> Unit,
) {
    val column = bucket.column
    item("header:${column.id}") {
        KanbanColumnHeader(bucket, issue, !creating && !readOnly && !column.isFallback, onIssue, {
            if (creating && composer == column.id) return@KanbanColumnHeader
            if (composer == column.id) setComposer(null)
            onSetFolded(column, !column.startsFolded)
        }) {
            onSetFolded(column, false)
            setComposer(column.id)
        }
    }
    if (!column.startsFolded) {
        items(bucket.cards, key = { "card:${column.id}:${it.entry.path}" }) { card ->
            val path = card.entry.path
            KanbanCard(
                card, if (readOnly) emptyList() else moveTargets.filter { it.id != column.id },
                dragSurface?.let { BoardDrag(it, path, column.id) },
                path in expandedCards, { onToggleChildren(path) }, onOpenPage, onMove,
            )
        }
        if (composer == column.id && !column.isFallback) {
            item("compose:${column.id}") {
                KanbanComposer(
                    creating = creating,
                    canSubmit = !readOnly && issue == null,
                    error = createError ?: issue,
                    onEditDraft = onEditDraft,
                    onCancel = { setComposer(null) },
                ) { title, description -> onCreate(column, title, description) }
            }
        }
    }
}

@Composable
private fun KanbanColumnHeader(
    bucket: KanbanBucket,
    issue: String?,
    showAdd: Boolean,
    onIssue: (String) -> Unit,
    onToggle: () -> Unit,
    onAdd: () -> Unit,
) {
    val column = bucket.column
    Surface(color = MaterialTheme.colorScheme.surfaceContainerLow, shape = MaterialTheme.shapes.small) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(end = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier = Modifier.weight(1f)
                    .semantics { stateDescription = if (column.startsFolded) "Collapsed" else "Expanded" }
                    .clickable(onClick = onToggle)
                    .padding(start = 12.dp, top = 14.dp, bottom = 14.dp)
                    .testTag("kanban-column-${column.id}"),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Surface(color = column.color.indicator(), shape = CircleShape, modifier = Modifier.size(9.dp)) {}
                Text(column.title, modifier = Modifier.weight(1f), style = MaterialTheme.typography.titleSmall)
                Text(bucket.cards.size.toString(), style = MaterialTheme.typography.labelMedium)
                Icon(if (column.startsFolded) Icons.Default.ExpandMore else Icons.Default.ExpandLess, contentDescription = null)
            }
            if (issue != null) {
                IconButton(onClick = { onIssue(issue) }, modifier = Modifier.testTag("kanban-issue-${column.id}")) {
                    Icon(Icons.Default.Info, contentDescription = "Show column issue")
                }
            } else if (showAdd) {
                IconButton(onClick = onAdd, modifier = Modifier.testTag("kanban-add-${column.id}")) {
                    Icon(Icons.Default.Add, contentDescription = "Add card")
                }
            }
        }
    }
}

/** Shared board interaction. A column warning describes only a committed move. */
internal suspend fun applyKanbanCardMove(
    path: String,
    source: String?,
    target: KanbanColumn,
    config: KanbanBoardConfig,
    identity: KanbanIdentity,
    roster: HouseholdRoster?,
    save: suspend (String, String, String) -> Boolean,
): String? = when (val move = KanbanBoard.move(source, target, config, identity, path, roster)) {
    is KanbanMove.Rejected -> move.reason
    is KanbanMove.Edited -> {
        when {
            move.targetDirectory?.trim('/')?.let { !it.equals(WorkspacePath.parentDirectory(path), ignoreCase = true) } == true ->
                "Move the note to this column’s folder before changing its properties."
            source == null || !save(path, source, move.markdown) ->
                "The note changed or can’t be edited. Open the latest copy and try again."
            else -> move.earlierColumnTitle?.let { "The note’s properties were updated, but it matches “$it” first." }
        }
    }
}

/** Kanban cards inside a document use the same move menu and child preview as the board. */
@Composable
internal fun InlineKanbanCards(
    bucket: KanbanBucket,
    moveTargets: List<KanbanColumn>,
    onOpenPage: (String) -> Unit,
    onMove: (String, KanbanColumn) -> Unit,
) {
    var expandedCards by remember(bucket.column.id) { mutableStateOf(emptySet<String>()) }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (bucket.cards.isEmpty()) Text("No cards in this column.", style = MaterialTheme.typography.bodyMedium)
        bucket.cards.forEach { card ->
            val path = card.entry.path
            androidx.compose.runtime.key(path) {
                KanbanCard(
                    card = card,
                    moveTargets = moveTargets,
                    drag = null,
                    expanded = path in expandedCards,
                    onToggleChildren = {
                        expandedCards = if (path in expandedCards) expandedCards - path else expandedCards + path
                    },
                    onOpenPage = onOpenPage,
                    onMove = onMove,
                )
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun KanbanCard(
    card: KanbanCardItem,
    moveTargets: List<KanbanColumn>,
    drag: BoardDrag?,
    expanded: Boolean,
    onToggleChildren: () -> Unit,
    onOpenPage: (String) -> Unit,
    onMove: (String, KanbanColumn) -> Unit,
) {
    val entry = card.entry
    var menu by remember(entry.path) { mutableStateOf(false) }
    val openCard = { onOpenPage(entry.path) }
    val cardInteraction = when {
        moveTargets.isEmpty() -> Modifier.clickable(onClick = openCard)
        drag == null -> Modifier.combinedClickable(
            onClick = openCard,
            onLongClickLabel = "Move card",
            onLongClick = { menu = true },
        )
        else -> Modifier.clickable(onClick = openCard).semantics {
            onLongClick(label = "Move card") {
                menu = true
                true
            }
        }.kanbanDrag(drag) { menu = true }
    }
    OutlinedCard(modifier = Modifier.fillMaxWidth()) {
        Box {
            Row(
                modifier = Modifier.fillMaxWidth().then(cardInteraction).testTag("kanban-card-${entry.path}"),
                verticalAlignment = Alignment.Top,
            ) {
                Column(
                    modifier = Modifier.weight(1f).padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(entry.icon?.let { "$it ${entry.title}" } ?: entry.title, style = MaterialTheme.typography.titleSmall)
                    val description = entry.shortDescription ?: entry.description ?: entry.preview
                    description?.trim()?.takeUnless { it.equals(entry.title, ignoreCase = true) }?.let {
                        Text(it, style = MaterialTheme.typography.bodySmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                    KanbanBoard.assigneeLabel(entry)?.let {
                        Text(it, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                for (target in moveTargets) {
                    DropdownMenuItem(
                        text = { Text("Move to ${target.title}") },
                        onClick = {
                            menu = false
                            onMove(entry.path, target)
                        },
                        modifier = Modifier.testTag("kanban-move-to-${target.id}"),
                    )
                }
            }
        }
        if (card.children.isNotEmpty()) {
            HorizontalDivider()
            val visibleChildren = if (expanded) card.children else card.children.take(5)
            val childDrag = drag?.takeIf { moveTargets.isNotEmpty() }
            for (child in visibleChildren) {
                val openChild = Modifier.clickable { onOpenPage(child.entry.path) }
                val interaction = if (childDrag == null) openChild else openChild.kanbanDrag(childDrag)
                Column(
                    modifier = Modifier.fillMaxWidth().then(interaction)
                        .testTag("kanban-child-row-${child.entry.path}")
                        .heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 6.dp),
                    verticalArrangement = Arrangement.Center,
                ) {
                    if (LocalDensity.current.fontScale >= 1.3f) {
                        KanbanChildTitle(child)
                        child.propertyValue?.let { KanbanChildBadge(it) }
                    } else {
                        BoxWithConstraints(Modifier.fillMaxWidth()) {
                            val badgeWidth = maxWidth * 0.45f
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                                KanbanChildTitle(child, Modifier.weight(1f))
                                child.propertyValue?.let { KanbanChildBadge(it, Modifier.widthIn(max = badgeWidth)) }
                            }
                        }
                    }
                }
            }
            if (card.children.size > 5) {
                TextButton(onClick = onToggleChildren) {
                    Text(if (expanded) "Show less" else "Show ${card.children.size - 5} more")
                }
            }
        }
    }
}

@Composable
private fun KanbanChildTitle(child: KanbanChildCard, modifier: Modifier = Modifier) {
    val style = MaterialTheme.typography.bodySmall
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        child.entry.icon?.takeUnless(WorkspaceMedia::isImagePath)?.let {
            Text(it, Modifier.clearAndSetSemantics {}, style = style)
        }
        Text(child.entry.title, style = style, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun KanbanChildBadge(value: String, modifier: Modifier = Modifier) {
    Surface(modifier, color = MaterialTheme.colorScheme.surfaceContainerHighest, shape = MaterialTheme.shapes.small) {
        Text(
            value, Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
            style = MaterialTheme.typography.labelSmall, maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Modifier.kanbanDrag(drag: BoardDrag, onHold: () -> Unit = {}): Modifier {
    val touchSlop = LocalViewConfiguration.current.touchSlop
    return dragAndDropSource {
        var origin = Offset.Zero
        var transferred = false
        detectDragGesturesAfterLongPress(
            onDragStart = {
                origin = it
                transferred = false
            },
            onDragEnd = { if (!transferred) onHold() },
        ) { change, _ ->
            if (!transferred && (change.position - origin).getDistance() > touchSlop) {
                transferred = true
                startTransfer(DragAndDropTransferData(
                    clipData = ClipData.newPlainText("Spiti card", ""),
                    localState = drag,
                ))
            }
            change.consume()
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Modifier.boardDropTarget(
    surface: Any,
    column: KanbanColumn,
    onMove: (String, KanbanColumn) -> Unit,
): Modifier {
    val currentMove by rememberUpdatedState(onMove)
    val currentColumn by rememberUpdatedState(column)
    val target = remember(surface, column.id) {
        object : DragAndDropTarget {
            override fun onDrop(event: DragAndDropEvent): Boolean {
                val drag = event.toAndroidDragEvent().localState as? BoardDrag ?: return false
                if (drag.surface !== surface || drag.fromColumn == currentColumn.id) return false
                currentMove(drag.path, currentColumn)
                return true
            }
        }
    }
    return dragAndDropTarget(
        shouldStartDragAndDrop = { event ->
            val drag = event.toAndroidDragEvent().localState as? BoardDrag
            drag != null && drag.surface === surface && drag.fromColumn != column.id
        },
        target = target,
    )
}

@Composable
private fun KanbanComposer(
    creating: Boolean,
    canSubmit: Boolean,
    error: String?,
    onEditDraft: () -> Unit,
    onCancel: () -> Unit,
    onCreate: (title: String, description: String) -> Unit,
) {
    var title by rememberSaveable { mutableStateOf("") }
    var description by rememberSaveable { mutableStateOf("") }
    val requester = remember { FocusRequester() }
    LaunchedEffect(Unit) { requester.requestFocus() }
    OutlinedCard(modifier = Modifier.fillMaxWidth().testTag("kanban-composer")) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(
                value = title,
                onValueChange = { title = it; onEditDraft() },
                enabled = !creating,
                label = { Text("Title") },
                modifier = Modifier.fillMaxWidth().focusRequester(requester).testTag("kanban-composer-title"),
                singleLine = true,
            )
            OutlinedTextField(
                value = description,
                onValueChange = { description = it; onEditDraft() },
                enabled = !creating,
                label = { Text("Description") },
                modifier = Modifier.fillMaxWidth().testTag("kanban-composer-description"),
                minLines = 2,
            )
            error?.let { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.testTag("kanban-create-error")) }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                TextButton(onClick = onCancel, enabled = !creating) { Text("Cancel") }
                Button(
                    onClick = { onCreate(title, description) },
                    enabled = !creating && canSubmit && title.isNotBlank(),
                    modifier = Modifier.testTag("kanban-compose-submit"),
                ) { Text("Add card") }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun KanbanColumnsDialog(
    initial: KanbanBoardConfig,
    boardFilterCount: Int = 0,
    onEditBoardFilters: (() -> Unit)? = null,
    onSave: (KanbanBoardConfig) -> Unit,
    onDismiss: () -> Unit,
) {
    var draft by remember { mutableStateOf(initial) }
    var selectedId by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    val selected = draft.columns.firstOrNull { it.id == selectedId }

    fun replace(column: KanbanColumn) {
        draft = draft.copy(columns = draft.columns.map { if (it.id == column.id) column else it })
        error = null
    }

    fun moveColumn(fromId: String, toId: String) {
        val from = draft.columns.indexOfFirst { it.id == fromId }
        val to = draft.columns.indexOfFirst { it.id == toId }
        if (from < 0 || to < 0 || from == to) return
        draft = draft.copy(columns = draft.columns.moved(from, to))
        error = null
    }

    val editorScroll = rememberScrollState()
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (selected == null) "Kanban settings" else "Column filters") },
        text = {
            Column(
                Modifier.heightIn(max = 460.dp)
                    .then(if (selected == null) Modifier else Modifier.verticalScroll(editorScroll))
                    .testTag("kanban-columns-editor"),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (selected == null) {
                    if (onEditBoardFilters != null) {
                        Surface(
                            onClick = onEditBoardFilters,
                            shape = MaterialTheme.shapes.medium,
                            color = MaterialTheme.colorScheme.surfaceContainerLow,
                            modifier = Modifier
                                .fillMaxWidth()
                                .testTag("kanban-settings-board-filters"),
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween,
                            ) {
                                Column {
                                    Text("Board filters", style = MaterialTheme.typography.titleSmall)
                                    Text(
                                        text = if (boardFilterCount == 0) "Showing all notes" else "$boardFilterCount active filter${if (boardFilterCount == 1) "" else "s"}",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                                Text("Edit", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary)
                            }
                        }
                    }
                    Text("Nested notes", style = MaterialTheme.typography.titleSmall)
                    KanbanChildModePicker(draft.childNotes) { draft = draft.copy(childNotes = it) }
                    KanbanColumnOrderList(
                        columns = draft.columns,
                        onSelect = { selectedId = it; error = null },
                        onMove = ::moveColumn,
                        onAdd = {
                            val column = KanbanColumn(UUID.randomUUID().toString(), "", KanbanColumnColor.BLUE)
                            draft = draft.copy(columns = draft.columns + column)
                            selectedId = column.id
                            error = null
                        },
                        modifier = Modifier.weight(1f, fill = false),
                    )
                } else {
                    OutlinedTextField(
                        value = selected.title, onValueChange = { replace(selected.copy(title = it)) },
                        label = { Text("Column name") }, singleLine = true, modifier = Modifier.fillMaxWidth(),
                    )
                    OptionMenu("Color", selected.color, KanbanColumnColor.entries, { it.name.optionLabel() }) {
                        replace(selected.copy(color = it))
                    }
                    ListItem(
                        headlineContent = { Text("Start collapsed") },
                        trailingContent = {
                            Switch(selected.startsFolded, onCheckedChange = { replace(selected.copy(startsFolded = it)) })
                        },
                    )
                    ListItem(
                        headlineContent = { Text("Fallback for unmatched notes") },
                        trailingContent = {
                            Switch(
                                selected.isFallback,
                                onCheckedChange = { fallback ->
                                    replace(selected.copy(isFallback = fallback, filter = if (fallback) FilterGroup() else selected.filter))
                                },
                                enabled = selected.isFallback || draft.columns.none { it.isFallback },
                            )
                        },
                    )
                    KanbanChildPropertyPicker(selected.childPropertyKey) {
                        replace(selected.copy(childPropertyKey = it))
                    }
                    if (!selected.isFallback) {
                        val rules = selected.filter.children.mapNotNull { (it as? FilterNode.Rule)?.rule }
                        if (rules.size > 1) {
                            OptionMenu(
                                label = "Match",
                                value = selected.filter.match,
                                options = FilterMatchMode.entries,
                                name = { if (it == FilterMatchMode.ALL) "All filters" else "Any filter" },
                            ) { nextMatch ->
                                replace(selected.copy(filter = selected.filter.copy(match = nextMatch)))
                            }
                        }
                        for ((index, rule) in rules.withIndex()) {
                            HorizontalDivider()
                            KanbanFilterRuleEditor(
                                rule = rule,
                                onChange = { next ->
                                    val updated = selected.filter.children.mapIndexed { i, node ->
                                        if (i == index) FilterNode.Rule(next) else node
                                    }
                                    replace(selected.copy(filter = selected.filter.copy(children = updated)))
                                },
                                onRemove = {
                                    val updated = selected.filter.children.filterIndexed { i, _ -> i != index }
                                    replace(selected.copy(filter = selected.filter.copy(children = updated)))
                                },
                            )
                        }
                        TextButton(onClick = {
                            val rule = FilterRule(
                                id = UUID.randomUUID().toString(),
                                field = FilterField.Property("status"),
                                op = FilterOperator.EQUALS,
                                value = FilterValue.Str(""),
                            )
                            replace(selected.copy(filter = selected.filter.copy(children = selected.filter.children + FilterNode.Rule(rule))))
                        }) { Text("Add filter") }
                    }
                    TextButton(onClick = {
                        draft = draft.copy(columns = draft.columns.filterNot { it.id == selected.id })
                        selectedId = null
                        error = null
                    }) { Text("Delete column", color = MaterialTheme.colorScheme.error) }
                }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = {
            TextButton(
                onClick = {
                    error = if (selected == null) KanbanBoard.configIssue(draft) else KanbanBoard.columnIssue(selected)
                    if (error == null) {
                        if (selected == null) {
                            onSave(draft)
                        } else {
                            replace(selected.copy(childPropertyKey = selected.childPropertyKey?.trim()?.takeIf(String::isNotEmpty)))
                            selectedId = null
                        }
                    }
                },
                modifier = Modifier.testTag("kanban-save-columns"),
            ) { Text("Done") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

private data class ColumnDrag(val list: Any, val columnId: String)

@Composable
private fun KanbanChildModePicker(selected: KanbanChildNotesMode, onSelect: (KanbanChildNotesMode) -> Unit) {
    Row(Modifier.fillMaxWidth().selectableGroup(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        for (mode in KanbanChildNotesMode.entries) {
            val chosen = mode == selected
            val foreground = if (chosen) MaterialTheme.colorScheme.onSecondaryContainer else MaterialTheme.colorScheme.onSurfaceVariant
            val description = when (mode) {
                KanbanChildNotesMode.SEPARATE -> "Every matching note appears as its own card"
                KanbanChildNotesMode.GROUPED -> "Direct children appear under their parent card"
                KanbanChildNotesMode.HIDDEN -> "Only top-level matching cards appear"
            }
            Surface(
                modifier = Modifier.weight(1f)
                    .selectable(chosen, role = Role.RadioButton, onClick = { onSelect(mode) })
                    .semantics { stateDescription = description },
                color = if (chosen) MaterialTheme.colorScheme.secondaryContainer else MaterialTheme.colorScheme.surfaceContainerLow,
                shape = MaterialTheme.shapes.medium,
            ) {
                Column(Modifier.padding(6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Canvas(Modifier.fillMaxWidth().height(35.dp)) {
                        val column = size.width / 2f
                        val line = foreground.copy(alpha = 0.22f)
                        for (left in listOf(0f, column)) {
                            drawRoundRect(line, Offset(left + 2f, 0f), Size(column - 4f, size.height), CornerRadius(5f))
                        }
                        fun glyph(left: Float, y: Float, width: Float, height: Float, color: Color) {
                            drawRoundRect(color, Offset(left, y), Size(width, height), CornerRadius(2f))
                        }
                        val width = column - 12f
                        val top = size.height * 0.19f
                        glyph(6f, top, width, size.height * if (mode == KanbanChildNotesMode.GROUPED) 0.64f else 0.25f, foreground.copy(alpha = 0.68f))
                        when (mode) {
                            KanbanChildNotesMode.SEPARATE -> {
                                glyph(6f, size.height * 0.54f, width, size.height * 0.2f, foreground.copy(alpha = 0.48f))
                                glyph(column + 6f, top, width, size.height * 0.2f, foreground.copy(alpha = 0.48f))
                            }
                            KanbanChildNotesMode.GROUPED -> {
                                glyph(9f, size.height * 0.49f, width - 6f, size.height * 0.055f, line)
                                glyph(9f, size.height * 0.65f, width - 6f, size.height * 0.055f, line)
                            }
                            KanbanChildNotesMode.HIDDEN -> Unit
                        }
                    }
                    Text(mode.name.optionLabel(), style = MaterialTheme.typography.labelSmall, color = foreground)
                }
            }
        }
    }
}

@Composable
private fun KanbanChildPropertyPicker(key: String?, onChange: (String?) -> Unit) {
    OutlinedTextField(
        value = key.orEmpty(),
        onValueChange = { onChange(it) },
        label = { Text("Child row property") },
        singleLine = true,
        modifier = Modifier.fillMaxWidth().testTag("kanban-child-property"),
    )
    var showPresets by remember { mutableStateOf(false) }
    Box {
        TextButton(onClick = { showPresets = true }) { Text("Property presets") }
        DropdownMenu(expanded = showPresets, onDismissRequest = { showPresets = false }) {
            for (preset in listOf(null, "status", "phase", "assigned_to", "priority", "due")) {
                DropdownMenuItem(
                    text = { Text(preset ?: "None") },
                    onClick = { showPresets = false; onChange(preset) },
                )
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun KanbanColumnOrderList(
    columns: List<KanbanColumn>,
    onSelect: (String) -> Unit,
    onMove: (fromId: String, toId: String) -> Unit,
    onAdd: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val list = remember { Any() }
    val latestMove by rememberUpdatedState(onMove)
    LazyColumn(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        itemsIndexed(columns, key = { _, column -> "column:${column.id}" }) { index, column ->
            val columnId = column.id
            var dropHovered by remember { mutableStateOf(false) }
            var menuOpen by remember { mutableStateOf(false) }
            fun DragAndDropEvent.otherColumn(): ColumnDrag? = (toAndroidDragEvent().localState as? ColumnDrag)
                ?.takeIf { it.list === list && it.columnId != columnId }
            val target = remember(list, columnId) {
                object : DragAndDropTarget {
                    override fun onEntered(event: DragAndDropEvent) { dropHovered = true }
                    override fun onExited(event: DragAndDropEvent) { dropHovered = false }
                    override fun onEnded(event: DragAndDropEvent) { dropHovered = false }
                    override fun onDrop(event: DragAndDropEvent): Boolean {
                        val drag = event.otherColumn() ?: return false
                        latestMove(drag.columnId, columnId)
                        return true
                    }
                }
            }
            ListItem(
                headlineContent = { Text(column.title.ifBlank { "Untitled column" }) },
                modifier = Modifier.animateItem()
                    .dragAndDropTarget(
                        shouldStartDragAndDrop = { it.otherColumn() != null },
                        target = target,
                    )
                    .clickable { onSelect(columnId) }
                    .testTag("kanban-order-column-$columnId"),
                colors = if (dropHovered) {
                    ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.surfaceContainerHigh)
                } else ListItemDefaults.colors(),
                leadingContent = { Surface(color = column.color.indicator(), shape = CircleShape, modifier = Modifier.size(10.dp)) {} },
                supportingContent = if (column.isFallback) ({ Text("Fallback") }) else null,
                trailingContent = if (columns.size > 1) {
                    {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Box(
                                modifier = Modifier.size(48.dp).dragAndDropSource {
                                    detectDragGesturesAfterLongPress(onDragStart = {
                                        startTransfer(DragAndDropTransferData(
                                            clipData = ClipData.newPlainText("Spiti column", ""),
                                            localState = ColumnDrag(list, columnId),
                                        ))
                                    }) { change, _ -> change.consume() }
                                }.testTag("kanban-drag-column-$columnId"),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.Default.DragHandle, contentDescription = null)
                            }
                            Box {
                                IconButton(onClick = { menuOpen = true }, modifier = Modifier.testTag("kanban-order-actions-$columnId")) {
                                    Icon(Icons.Default.MoreVert, contentDescription = "Reorder ${column.title}")
                                }
                                DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                                    DropdownMenuItem(
                                        text = { Text("Move column up") },
                                        enabled = index > 0,
                                        onClick = {
                                            menuOpen = false
                                            onMove(columnId, columns[index - 1].id)
                                        },
                                    )
                                    DropdownMenuItem(
                                        text = { Text("Move column down") },
                                        enabled = index < columns.lastIndex,
                                        onClick = {
                                            menuOpen = false
                                            onMove(columnId, columns[index + 1].id)
                                        },
                                    )
                                }
                            }
                        }
                    }
                } else null,
            )
        }
        item("add-column") {
            TextButton(onClick = onAdd, modifier = Modifier.testTag("kanban-add-column")) {
                Icon(Icons.Default.Add, contentDescription = null)
                Text("Add column")
            }
        }
    }
}

@Composable
private fun KanbanFilterRuleEditor(
    rule: FilterRule,
    onChange: (FilterRule) -> Unit,
    onRemove: () -> Unit,
) {
    val fieldKinds = listOf("Property", "Assigned", "Tags", "Path")
    val currentKind = when (rule.field) {
        FilterField.Assigned -> "Assigned"
        FilterField.Tags -> "Tags"
        FilterField.Path -> "Path"
        else -> "Property"
    }
    Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
        OptionMenu("Field", currentKind, fieldKinds, { it }) { kind ->
            val nextField = when (kind) {
                "Assigned" -> FilterField.Assigned
                "Tags" -> FilterField.Tags
                "Path" -> FilterField.Path
                else -> FilterField.Property("status")
            }
            val nextOp = when (nextField) {
                FilterField.Path -> FilterOperator.STARTS_WITH
                else -> FilterOperator.EQUALS
            }
            onChange(rule.copy(field = nextField, op = nextOp, value = FilterValue.Str("")))
        }
        Spacer(Modifier.weight(1f))
        IconButton(onClick = onRemove) { Icon(Icons.Default.DeleteOutline, contentDescription = "Remove filter") }
    }
    if (rule.field is FilterField.Property) {
        val propField = rule.field as FilterField.Property
        OutlinedTextField(
            value = propField.key,
            onValueChange = { onChange(rule.copy(field = FilterField.Property(it))) },
            label = { Text("Property") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
    }
    val ops = listOf(FilterOperator.EQUALS, FilterOperator.NOT_EQUALS, FilterOperator.IS_EMPTY, FilterOperator.STARTS_WITH)
    OptionMenu("Matches", rule.op, ops, { it.label }) { op ->
        val nextVal = if (op == FilterOperator.IS_EMPTY) FilterValue.None else rule.value
        onChange(rule.copy(op = op, value = nextVal))
    }
    if (rule.op.requiresValue) {
        val currentText = rule.value.listValue.joinToString(", ")
        val placeholder = when (rule.field) {
            FilterField.Assigned -> "Member name or ${ViewAssigneeToken.CURRENT_USER}"
            FilterField.Tags -> "Tag name"
            FilterField.Path -> "Folder path (e.g. projects/spiti)"
            else -> "Value"
        }
        OutlinedTextField(
            value = currentText,
            onValueChange = { raw ->
                val parts = raw.split(",").map { it.trim() }.filter { it.isNotEmpty() }
                val nextValue = if (parts.size > 1) FilterValue.StringList(parts) else FilterValue.Str(raw)
                onChange(rule.copy(value = nextValue))
            },
            label = { Text(placeholder) },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

@Composable
private fun <T> OptionMenu(label: String, value: T, options: List<T>, name: (T) -> String, onSelect: (T) -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        TextButton(onClick = { expanded = true }) { Text("$label: ${name(value)}") }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            options.forEach { option ->
                DropdownMenuItem(
                    text = { Text(name(option)) },
                    onClick = { expanded = false; onSelect(option) },
                )
            }
        }
    }
}

private fun String.optionLabel(): String = lowercase().replace('_', ' ').replaceFirstChar(Char::uppercase)

private fun <T> List<T>.moved(from: Int, to: Int): List<T> = toMutableList().apply { add(to, removeAt(from)) }

private fun KanbanColumnColor.indicator(): Color = when (this) {
    KanbanColumnColor.BLUE -> Color(0xFF4272D9)
    KanbanColumnColor.INDIGO -> Color(0xFF655DC5)
    KanbanColumnColor.PURPLE -> Color(0xFF934AB1)
    KanbanColumnColor.PINK -> Color(0xFFB5477B)
    KanbanColumnColor.RED -> Color(0xFFC64F54)
    KanbanColumnColor.ORANGE -> Color(0xFFB7672D)
    KanbanColumnColor.YELLOW -> Color(0xFF9A7C28)
    KanbanColumnColor.GREEN -> Color(0xFF477E45)
    KanbanColumnColor.TEAL -> Color(0xFF2D8280)
    KanbanColumnColor.SLATE -> Color(0xFF697486)
}

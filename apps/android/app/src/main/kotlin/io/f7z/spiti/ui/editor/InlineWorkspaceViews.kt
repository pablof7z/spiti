package io.f7z.spiti.ui.editor

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedCard
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import io.f7z.spiti.domain.views.InlineKanbanColumn
import io.f7z.spiti.domain.views.KanbanBoard
import io.f7z.spiti.domain.views.KanbanIdentity
import io.f7z.spiti.domain.views.KanbanMove
import io.f7z.spiti.domain.views.TodoViewLayout
import io.f7z.spiti.domain.views.ViewDocument
import io.f7z.spiti.domain.views.ViewEvaluator
import io.f7z.spiti.domain.views.ViewPresentation
import io.f7z.spiti.domain.views.ViewResolution
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.domain.views.todoOutline
import io.f7z.spiti.domain.views.WorkspaceFilterState
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.ui.views.InlineKanbanCards
import io.f7z.spiti.ui.views.TodoItemSwipeRow
import io.f7z.spiti.ui.views.ViewScreen
import kotlinx.coroutines.launch

data class InlineNoteActions(
    val toggle: suspend (path: String, expectedSource: String, lineLocation: Int) -> Int?,
    val moveNote: (path: String, expectedSource: String, markdown: String) -> Unit,
)

@Composable
internal fun InlineWorkspaceViewCard(
    language: String,
    rawCode: String,
    hostPath: String,
    state: WorkspaceUiState,
    actions: InlineNoteActions,
    onOpenNote: (String) -> Unit,
    onEditSource: (() -> Unit)?,
) {
    val index = state.index
    val paths = index.notePaths
    val roster = state.roster
    val readOnly = !state.canMutateGroupSettings
    val memberNames = remember(roster, state.displayName) {
        setOfNotNull(roster?.currentMember?.name, state.displayName.takeIf(String::isNotBlank))
    }
    val memberId = roster?.currentMember?.id
    val context = remember(index, state.notesMap, memberId, memberNames, roster, state.groupPresenceByPath, state.pathMetadata) {
        ViewEvaluator.Context(
            index = index,
            textForPath = { state.notesMap[it].orEmpty() },
            currentMemberId = memberId,
            currentMemberNames = memberNames,
            roster = roster,
            groupPresenceByPath = state.groupPresenceByPath,
            pathMetadata = state.pathMetadata,
        )
    }
    val isKanban = language.equals(InlineKanbanColumn.LANGUAGE, ignoreCase = true)
    val column = remember(rawCode, isKanban) { if (isKanban) InlineKanbanColumn.parse(rawCode) else null }
    val payload = remember(rawCode, isKanban) { if (!isKanban) ViewDocument.parseBlock(rawCode) else null }
    val board = remember(column, hostPath, paths, state.fileViews) {
        column?.let { ViewDocument.resolvePath(it.path, hostPath, paths, state::viewDefinition) }
    }
    val resolution = remember(payload, board, hostPath, paths, state.fileViews) {
        when {
            board != null -> ViewDocument.resolve(board) {
                ViewDocument.resolvePath(it, board.id, paths, state::viewDefinition)
            }
            payload != null -> ViewDocument.resolveInline(payload, hostPath, paths, state::viewDefinition)
            else -> null
        }
    }
    val view = resolution?.resolvedView
    val evaluation = remember(view, context) {
        view?.let { ViewEvaluator.evaluate(it, context = context) }
    }
    val bucket = remember(column, evaluation) {
        column?.match(evaluation?.kanbanBoard?.buckets.orEmpty())
    }
    var expanded by remember(view?.id, rawCode) { mutableStateOf(false) }
    var fullView by remember(view?.id, rawCode) { mutableStateOf(false) }
    var actionMessage by remember(rawCode) { mutableStateOf<String?>(null) }

    val title = when {
        bucket != null -> bucket.column.title
        view != null -> view.title
        isKanban -> "Kanban column"
        else -> "Inline View"
    }
    val failure = when {
        isKanban && column == null -> "Specify both path and column to embed a Kanban column."
        isKanban && board == null -> "The Kanban board could not be found."
        resolution is ViewResolution.UnresolvedBase -> "The base View “${resolution.missingPath}” could not be found."
        resolution is ViewResolution.ChainedExtensionNotAllowed -> "A View that extends another View cannot be used as a base."
        !isKanban && payload == null -> "The View settings could not be read."
        isKanban && view?.viewAs != ViewPresentation.KANBAN -> "The linked View is not a Kanban board."
        isKanban && bucket == null -> "The Kanban column could not be found on this board."
        else -> null
    }
    OutlinedCard(Modifier.fillMaxWidth().testTag(if (isKanban) "inline-kanban-column" else "inline-workspace-view")) {
        Column(Modifier.fillMaxWidth().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium)
            if (failure != null) {
                Text(failure, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            } else if (bucket != null && view != null) {
                val config = view.effectiveKanbanConfig
                val identity = KanbanIdentity(memberId, memberNames)
                InlineKanbanCards(
                    bucket = bucket,
                    moveTargets = if (readOnly) emptyList() else config.columns.filter { it.id != bucket.column.id && !it.isFallback },
                    onOpenPage = onOpenNote,
                    onMove = { path, target ->
                        val source = state.notesMap[path]
                        when (val move = KanbanBoard.move(source, target, config, identity)) {
                            is KanbanMove.Edited -> {
                                if (source != null && source != move.markdown) actions.moveNote(path, source, move.markdown)
                                actionMessage = move.earlierColumnTitle?.let { "This card matches “$it” first." }
                            }
                            is KanbanMove.Rejected -> actionMessage = move.reason
                        }
                    },
                )
            } else if (view?.viewAs == ViewPresentation.TODOS && evaluation != null && payload != null) {
                EmbeddedTodos(
                    view = view,
                    context = context,
                    matchingItemIds = evaluation.todoGroups.flatMap { it.allItems }.mapTo(mutableSetOf()) { it.id },
                    limit = if (expanded) Int.MAX_VALUE else payload.effectiveLimit,
                    readOnly = readOnly,
                    onOpenNote = onOpenNote,
                    toggle = actions.toggle,
                    onActionError = { actionMessage = it },
                    onShowMore = { expanded = true },
                )
            } else if (view != null) {
                Text("Open the full View to use this layout.", style = MaterialTheme.typography.bodyMedium)
            }
            actionMessage?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                if (onEditSource != null) {
                    TextButton(onClick = onEditSource, modifier = Modifier.testTag("inline-view-edit-source")) {
                        Text("Edit source")
                    }
                }
                if (board != null || view != null) {
                    TextButton(
                        onClick = { if (board != null) onOpenNote(board.id) else fullView = true },
                        modifier = Modifier.testTag("inline-view-open-full"),
                    ) { Text(if (board != null) "Open board" else "Full View") }
                }
            }
        }
    }
    if (fullView && view != null) {
        InlineViewDialog(view, state, onOpenNote, onDismiss = { fullView = false })
    }
}

@Composable
private fun EmbeddedTodos(
    view: WorkspaceView,
    context: ViewEvaluator.Context,
    matchingItemIds: Set<String>,
    limit: Int,
    readOnly: Boolean,
    onOpenNote: (String) -> Unit,
    toggle: suspend (String, String, Int) -> Int?,
    onActionError: (String) -> Unit,
    onShowMore: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var recentlyCompleted by remember(view.filter, view.todoLayout) { mutableStateOf(emptySet<String>()) }
    var pending by remember { mutableStateOf(emptySet<String>()) }
    val outline = remember(context.index, view.sort, matchingItemIds, recentlyCompleted) {
        context.index.todoOutline(
            filter = WorkspaceFilterState(),
            sort = view.sort,
            allowedItemIds = matchingItemIds + recentlyCompleted,
            sessionCompletedIds = recentlyCompleted,
            includeMatchedCompletedInSections = true,
        )
    }
    val sections = outline.sections
    var remaining = limit
    var hidden = 0
    if (sections.isEmpty()) Text("No matching todos.", style = MaterialTheme.typography.bodyMedium)
    sections.forEach { section ->
        key(section.id) {
            val rows = section.rows + section.recentlyCompletedRows
            if (view.todoLayout == TodoViewLayout.LIST) {
                if (remaining > 0) {
                    ListItem(
                        headlineContent = { Text(section.page.title) },
                        trailingContent = { Text(section.openCount.toString()) },
                        modifier = Modifier.fillMaxWidth(),
                    )
                    TextButton(onClick = { onOpenNote(section.id) }) { Text("Open note") }
                    remaining--
                } else hidden++
            } else {
                val displayed = rows.take(remaining.coerceAtLeast(0))
                if (displayed.isNotEmpty()) {
                    TextButton(onClick = { onOpenNote(section.id) }) { Text(section.page.title) }
                    displayed.forEach { row ->
                        val item = row.item
                        key(item.id) {
                            TodoItemSwipeRow(
                                row = row,
                                indentDepth = if (view.todoLayout == TodoViewLayout.NESTED) row.depth else 0,
                                isNonMatching = false,
                                canEdit = !readOnly && item.id !in pending,
                                showReorderControls = false,
                                canMoveUp = false,
                                canMoveDown = false,
                                onToggle = {
                                    val source = context.textForPath(item.pagePath)
                                    pending = pending + item.id
                                    scope.launch {
                                        try {
                                            val line = toggle(item.pagePath, source, item.lineLocation)
                                            if (line == null) {
                                                onActionError("The todo changed. Review the note and try again.")
                                            } else {
                                                val moved = "${item.pagePath}#$line"
                                                recentlyCompleted = if (item.isChecked) recentlyCompleted - item.id - moved
                                                else recentlyCompleted + moved
                                            }
                                        } finally {
                                            pending = pending - item.id
                                        }
                                    }
                                },
                                onOpenLinkedOrPromote = { onOpenNote(row.linkedNote?.path ?: item.pagePath) },
                                onStartEdit = { onOpenNote(item.pagePath) },
                                onMoveUp = {},
                                onMoveDown = {},
                                onDelete = {},
                                showManagement = false,
                            )
                        }
                    }
                    remaining -= displayed.size
                }
                hidden += rows.size - displayed.size
            }
        }
    }
    if (hidden > 0) {
        TextButton(onClick = onShowMore, modifier = Modifier.testTag("inline-view-show-more")) {
            Text("Show $hidden more")
        }
    }
}

@Composable
private fun InlineViewDialog(
    view: WorkspaceView,
    state: WorkspaceUiState,
    onOpenNote: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) {
            Column {
                TextButton(onClick = onDismiss, modifier = Modifier.align(Alignment.End)) { Text("Done") }
                ViewScreen(
                    view = view,
                    index = state.index,
                    notesMap = state.notesMap,
                    roster = state.roster,
                    groupPresenceByPath = state.groupPresenceByPath,
                    pathMetadata = state.pathMetadata,
                    sidebarNodes = state.sidebarTree,
                    canMutateHouseholdViews = false,
                    isReadOnly = true,
                    onSaveView = { _, _, _ -> "Edit the View in its source note." },
                    onOpenPage = { path -> onDismiss(); onOpenNote(path) },
                    onSaveNote = { _, _ -> },
                    canPin = false,
                    modifier = Modifier.weight(1f),
                )
            }
        }
    }
}

@Composable
internal fun InsertInlineWorkspaceBlockDialog(
    state: WorkspaceUiState,
    onInsert: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    var board by remember { mutableStateOf<WorkspaceView?>(null) }
    val views = remember(state.fileViews) { state.allViews.sortedBy { it.title.lowercase() } }
    val chooseBoard = board
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(chooseBoard?.title ?: "Insert View or column") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                if (chooseBoard != null) {
                    val resolved = ViewDocument.resolve(chooseBoard, state::viewDefinition).resolvedView
                    resolved?.effectiveKanbanConfig?.columns.orEmpty().forEach { column ->
                        TextButton(onClick = {
                            val path = state.index.notePaths.logicalPath(chooseBoard.id)
                            onInsert(InlineKanbanColumn(path, column.id).format())
                        }) { Text(column.title) }
                    }
                } else {
                    TextButton(onClick = { onInsert(ViewDocument.formatInline()) }) { Text("New Todo View") }
                    views.forEach { view ->
                        if (view.viewAs == ViewPresentation.KANBAN) {
                            TextButton(onClick = { board = view }) { Text("${view.title} · Kanban columns") }
                        } else if (view.extendsPath.isNullOrBlank()) {
                            TextButton(onClick = {
                                onInsert(ViewDocument.formatInline(state.index.notePaths.logicalPath(view.id)))
                            }) { Text(view.title) }
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { if (chooseBoard == null) onDismiss() else board = null }) {
                Text(if (chooseBoard == null) "Cancel" else "Back")
            }
        },
    )
}

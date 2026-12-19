package io.f7z.spiti.ui.editor

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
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
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import io.f7z.spiti.domain.views.InlineKanbanColumn
import io.f7z.spiti.domain.views.InlineWorkspaceBlock
import io.f7z.spiti.domain.views.InlineWorkspaceContent
import io.f7z.spiti.domain.views.InlineWorkspaceIssue
import io.f7z.spiti.domain.views.KanbanIdentity
import io.f7z.spiti.domain.views.TodoViewLayout
import io.f7z.spiti.domain.views.ViewDocument
import io.f7z.spiti.domain.views.ViewEvaluator
import io.f7z.spiti.domain.views.ViewPresentation
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.domain.views.todoOutline
import io.f7z.spiti.domain.views.WorkspaceFilterState
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.ui.views.InlineKanbanCards
import io.f7z.spiti.ui.views.TodoItemSwipeRow
import io.f7z.spiti.ui.views.ViewScreen
import io.f7z.spiti.ui.views.applyKanbanCardMove
import kotlinx.coroutines.launch

data class InlineNoteActions(
    val toggle: suspend (path: String, expectedSource: String, lineLocation: Int) -> Int?,
    val moveNote: suspend (path: String, expectedSource: String, markdown: String) -> Boolean,
)

@Composable
internal fun InlineWorkspaceViewCard(
    block: InlineWorkspaceBlock,
    rawSource: String,
    hostPath: String,
    state: WorkspaceUiState,
    actions: InlineNoteActions,
    onOpenNote: (String) -> Unit,
    onEditSource: (() -> Unit)?,
) {
    val index = state.index
    val roster = state.roster
    val readOnly = !state.canMutateGroupSettings
    val identity = remember(roster) { KanbanIdentity.fromRoster(roster) }
    val context = remember(index, state.notesMap, identity, roster, state.groupPresenceByPath, state.pathMetadata) {
        ViewEvaluator.Context(
            index = index,
            textForPath = { state.notesMap[it].orEmpty() },
            currentMemberId = identity.memberId,
            currentMemberNames = identity.names,
            roster = roster,
            groupPresenceByPath = state.groupPresenceByPath,
            pathMetadata = state.pathMetadata,
        )
    }
    val content = remember(block, hostPath, context, state.fileViews) {
        block.resolve(hostPath, context, state::viewDefinitionForStorage)
    }
    val scope = rememberCoroutineScope()
    var expanded by remember(block) { mutableStateOf(false) }
    var fullView by remember(block) { mutableStateOf<WorkspaceView?>(null) }
    var showSource by remember(block) { mutableStateOf(false) }
    var actionMessage by remember(block) { mutableStateOf<String?>(null) }
    val isKanban = block is InlineWorkspaceBlock.Column

    val title = when (content) {
        is InlineWorkspaceContent.Column -> content.bucket.column.title
        is InlineWorkspaceContent.View -> content.view.title
        is InlineWorkspaceContent.Unavailable -> if (isKanban) "Kanban column" else "Inline View"
    }
    val fullViewPath = when (content) {
        is InlineWorkspaceContent.Column -> content.view.id
        is InlineWorkspaceContent.View -> content.fullViewPath
        is InlineWorkspaceContent.Unavailable -> content.boardPath
    }
    OutlinedCard(Modifier.fillMaxWidth().testTag(if (isKanban) "inline-kanban-column" else "inline-workspace-view")) {
        Column(Modifier.fillMaxWidth().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium)
            when (content) {
                is InlineWorkspaceContent.Unavailable -> {
                    Text(content.issue.message(), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                is InlineWorkspaceContent.Column -> {
                    val config = content.view.effectiveKanbanConfig
                    InlineKanbanCards(
                        bucket = content.bucket,
                        moveTargets = if (readOnly) emptyList() else config.columns.filter {
                            it.id != content.bucket.column.id && it.acceptsCardDrop
                        },
                        onOpenPage = onOpenNote,
                        onMove = { path, target ->
                            scope.launch {
                                actionMessage = applyKanbanCardMove(
                                    path, state.notesMap[path], target, config, identity, roster, actions.moveNote,
                                )
                            }
                        },
                    )
                }
                is InlineWorkspaceContent.View -> {
                    val evaluation = content.evaluation
                    if (evaluation == null) {
                        Text("Open the full View to use this layout.", style = MaterialTheme.typography.bodyMedium)
                    } else {
                        val matched = evaluation.todoGroups.flatMap { it.items }
                        EmbeddedTodos(
                            view = content.view,
                            context = context,
                            matchingItemIds = matched.mapTo(mutableSetOf()) { it.id },
                            showMatchedCompleted = matched.any { it.isChecked },
                            limit = if (expanded) Int.MAX_VALUE else content.limit,
                            readOnly = readOnly,
                            onOpenNote = onOpenNote,
                            toggle = actions.toggle,
                            onActionError = { actionMessage = it },
                            onShowMore = { expanded = true },
                        )
                    }
                }
            }
            actionMessage?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                if (onEditSource != null) {
                    TextButton(onClick = onEditSource, modifier = Modifier.testTag("inline-view-edit-source")) {
                        Text("Edit source")
                    }
                } else if (content is InlineWorkspaceContent.Unavailable) {
                    TextButton(onClick = { showSource = true }, modifier = Modifier.testTag("inline-view-show-source")) {
                        Text("Show source")
                    }
                }
                if (fullViewPath != null || content is InlineWorkspaceContent.View) {
                    TextButton(
                        onClick = {
                            if (fullViewPath != null) onOpenNote(fullViewPath)
                            else if (content is InlineWorkspaceContent.View) fullView = content.view
                        },
                        modifier = Modifier.testTag("inline-view-open-full"),
                    ) { Text(if (isKanban) "Open board" else "Full View") }
                }
            }
        }
    }
    fullView?.let { InlineViewDialog(it, state, onOpenNote, onDismiss = { fullView = null }) }
    if (showSource) {
        AlertDialog(
            onDismissRequest = { showSource = false },
            title = { Text("Block source") },
            text = {
                SelectionContainer(Modifier.verticalScroll(rememberScrollState())) {
                    Text(rawSource, fontFamily = FontFamily.Monospace)
                }
            },
            confirmButton = { TextButton(onClick = { showSource = false }) { Text("Done") } },
        )
    }
}

private fun InlineWorkspaceIssue.message(): String = when (this) {
    InlineWorkspaceIssue.InvalidView -> "The View settings could not be read."
    InlineWorkspaceIssue.InvalidColumn -> "Specify both path and column to embed a Kanban column."
    InlineWorkspaceIssue.MissingBoard -> "The Kanban board could not be found."
    is InlineWorkspaceIssue.MissingBase -> "The base View “$path” could not be found."
    InlineWorkspaceIssue.ChainedBase -> "A View that extends another View cannot be used as a base."
    InlineWorkspaceIssue.NotKanban -> "The linked View is not a Kanban board."
    InlineWorkspaceIssue.MissingColumn -> "The Kanban column could not be found on this board."
}

@Composable
private fun EmbeddedTodos(
    view: WorkspaceView,
    context: ViewEvaluator.Context,
    matchingItemIds: Set<String>,
    showMatchedCompleted: Boolean,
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
    val outline = remember(context, view.sort, matchingItemIds, showMatchedCompleted, recentlyCompleted) {
        context.index.todoOutline(
            filter = WorkspaceFilterState(),
            sort = view.sort,
            allowedItemIds = matchingItemIds + recentlyCompleted,
            sessionCompletedIds = recentlyCompleted,
            includeMatchedCompletedInSections = showMatchedCompleted,
            sortContext = context.itemSortContext,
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
                        modifier = Modifier.fillMaxWidth().clickable { onOpenNote(section.page.pagePath) },
                    )
                    remaining--
                } else hidden++
            } else {
                val displayed = rows.take(remaining.coerceAtLeast(0))
                if (displayed.isNotEmpty()) {
                    TextButton(onClick = { onOpenNote(section.page.pagePath) }) { Text(section.page.title) }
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
                                                recentlyCompleted = item.retainCompletion(recentlyCompleted, line)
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
                    val resolved = ViewDocument.resolve(chooseBoard) { state.viewDefinition(it, chooseBoard.id) }.resolvedView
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

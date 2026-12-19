package io.f7z.spiti.ui.views

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.NoteAdd
import androidx.compose.material.icons.automirrored.filled.Sort
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.FilterList
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.SwapVert
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.InputChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Surface
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.markdown.MarkdownBlocks
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.SegmentedDocumentCodec
import io.f7z.spiti.domain.views.ViewStickyRetention
import io.f7z.spiti.domain.views.TodoDueFilter
import io.f7z.spiti.domain.views.ItemSortContext
import io.f7z.spiti.domain.views.SortSpec
import io.f7z.spiti.domain.views.TodoViewLayout
import io.f7z.spiti.domain.views.WorkspaceFilterState
import io.f7z.spiti.domain.views.WorkspacePersonFilter
import io.f7z.spiti.domain.views.WorkspaceScopeFilter
import io.f7z.spiti.domain.views.WorkspaceTodoItem
import io.f7z.spiti.domain.views.WorkspaceTodoOutline
import io.f7z.spiti.domain.views.checklistPreview
import io.f7z.spiti.domain.views.todoOutline
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspaceScope
import io.f7z.spiti.ui.editor.ChecklistSubNotePromoter
import io.f7z.spiti.ui.editor.PendingSubNote
import io.f7z.spiti.ui.theme.SpitiColors
import kotlinx.coroutines.launch
import java.util.Locale

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun TodosScreen(
    index: WorkspaceIndex,
    notesMap: Map<String, String>,
    roster: HouseholdRoster? = null,
    scope: WorkspaceScope = WorkspaceScope.home,
    todoLayout: TodoViewLayout = TodoViewLayout.NESTED,
    allowedItemIds: Set<String>? = null,
    nonMatchingItemIds: Set<String> = emptySet(),
    nonMatchingGroupPaths: Set<String> = emptySet(),
    includeMatchedCompletedInSections: Boolean = false,
    sortOverride: SortSpec? = null,
    sortContext: ItemSortContext = ItemSortContext(),
    statusMessage: String? = null,
    isReadOnly: Boolean = false,
    embeddedInView: Boolean = false,
    searchQueryOverride: String? = null,
    onOpenPage: (String) -> Unit,
    onSaveNote: (path: String, markdown: String) -> Unit,
    onToggleChecklist: (suspend (path: String, source: String, line: Int) -> Int?)? = null,
    onJumpToNotes: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val coroutineScope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }

    var filterState by remember(scope.rootPath) { mutableStateOf(WorkspaceFilterState()) }
    var sortOption by remember { mutableStateOf(SortSpec.DEFAULT_RECENT) }
    val effectiveSort = sortOverride ?: sortOption
    var sessionCompletedIds by remember(scope.rootPath) { mutableStateOf(emptySet<String>()) }
    var showingHiddenCompleted by remember(scope.rootPath) { mutableStateOf(false) }
    var showFilterSheet by remember { mutableStateOf(false) }
    var showSortMenu by remember { mutableStateOf(false) }
    var reorderMode by remember { mutableStateOf(false) }

    var quickAddPagePath by remember { mutableStateOf<String?>(null) }
    var quickAddText by remember { mutableStateOf("") }
    var editingRow by remember { mutableStateOf<WorkspaceTodoOutline.Row?>(null) }
    var editingText by remember { mutableStateOf("") }

    val effectiveFilter = remember(filterState, searchQueryOverride) {
        if (searchQueryOverride != null) {
            filterState.copy(searchQuery = searchQueryOverride)
        } else {
            filterState
        }
    }

    LaunchedEffect(scope.rootPath) {
        quickAddPagePath = null
        quickAddText = ""
        editingRow = null
    }

    val outline = remember(
        index,
        effectiveFilter,
        effectiveSort,
        sortContext,
        scope,
        sessionCompletedIds,
        showingHiddenCompleted,
        allowedItemIds,
        nonMatchingItemIds,
        includeMatchedCompletedInSections,
    ) {
        index.todoOutline(
            filter = effectiveFilter,
            sort = effectiveSort,
            sortContext = sortContext,
            scope = scope,
            sessionCompletedIds = sessionCompletedIds,
            includeHiddenCompleted = showingHiddenCompleted,
            allowedItemIds = allowedItemIds,
            nonMatchingItemIds = nonMatchingItemIds,
            includeMatchedCompletedInSections = includeMatchedCompletedInSections,
        )
    }

    val showMessage: (String) -> Unit = { msg ->
        coroutineScope.launch {
            snackbarHostState.currentSnackbarData?.dismiss()
            snackbarHostState.showSnackbar(msg, duration = SnackbarDuration.Short)
        }
    }

    val toggleItem: (WorkspaceTodoItem) -> Unit = toggle@{ item ->
        if (isReadOnly) {
            showMessage("Workspace is read-only right now.")
            return@toggle
        }
        val source = notesMap[item.pagePath] ?: return@toggle
        coroutineScope.launch {
            val movedTo = if (onToggleChecklist != null) {
                onToggleChecklist(item.pagePath, source, item.lineLocation)
            } else {
                val doc = NoteDocument(source)
                MarkdownBlocks.checkedChecklistToggle(doc.body, doc.body, item.lineLocation)?.let { result ->
                    onSaveNote(item.pagePath, doc.replacingBody(result.body))
                    result.movedToLine
                }
            }
            if (movedTo == null) {
                showMessage("The todo changed. Review the note and try again.")
                return@launch
            }
            val newId = "${item.pagePath}#$movedTo"
            sessionCompletedIds = if (!item.isChecked) sessionCompletedIds + newId + item.id
            else sessionCompletedIds - item.id - newId
        }
    }

    val deleteBranch: (WorkspaceTodoItem) -> Unit = delete@{ item ->
        if (isReadOnly) {
            showMessage("Workspace is read-only right now.")
            return@delete
        }
        val source = notesMap[item.pagePath] ?: return@delete
        val doc = NoteDocument(source)
        val blocks = MarkdownBlocks.parse(doc.body)
        val fromIdx = blocks.indexOfFirst { it.rawRange.start == item.lineLocation && it.isChecklist }
        if (fromIdx < 0) {
            showMessage("Todo changed; please review checklist.")
            return@delete
        }
        val updatedBody = MarkdownBlocks.editChecklistBranch(
            inBody = doc.body,
            blocks = blocks,
            from = fromIdx,
            to = null,
        ) ?: return@delete
        onSaveNote(item.pagePath, doc.replacingBody(updatedBody))

        coroutineScope.launch {
            snackbarHostState.currentSnackbarData?.dismiss()
            val snackbarResult = snackbarHostState.showSnackbar(
                message = "Deleted \"${item.displayText}\"",
                actionLabel = "Undo",
                withDismissAction = true,
                duration = SnackbarDuration.Long,
            )
            if (snackbarResult == SnackbarResult.ActionPerformed) {
                onSaveNote(item.pagePath, source)
            }
        }
    }

    val moveBranch: (WorkspaceTodoItem, Int) -> Unit = move@{ item, delta ->
        if (isReadOnly || delta == 0) return@move
        val source = notesMap[item.pagePath] ?: return@move
        val doc = NoteDocument(source)
        val blocks = MarkdownBlocks.parse(doc.body)
        val fromIdx = blocks.indexOfFirst { it.rawRange.start == item.lineLocation && it.isChecklist }
        if (fromIdx < 0) return@move
        val structure = MarkdownBlocks.ListStructure(blocks)
        val targetIdx = if (delta < 0) {
            (fromIdx - 1 downTo 0).firstOrNull { structure.areSiblings(fromIdx, it) }
        } else {
            val subEnd = structure.end(fromIdx)
            (subEnd + 1 until blocks.size).firstOrNull { structure.areSiblings(fromIdx, it) }
        } ?: return@move
        val updatedBody = MarkdownBlocks.editChecklistBranch(
            inBody = doc.body,
            blocks = blocks,
            from = fromIdx,
            to = targetIdx,
        ) ?: return@move
        onSaveNote(item.pagePath, doc.replacingBody(updatedBody))
    }

    val submitQuickAdd: (String, String) -> Unit = quickAdd@{ pagePath, rawText ->
        val trimmed = rawText.trim()
        if (trimmed.isEmpty()) return@quickAdd
        val source = notesMap[pagePath] ?: return@quickAdd
        val doc = NoteDocument(source)
        val updatedBody = SegmentedDocumentCodec.appendChecklistItem(
            inBody = doc.body,
            title = trimmed,
        )
        onSaveNote(pagePath, doc.replacingBody(updatedBody))
        quickAddText = ""
    }

    val openOrPromoteRow: (WorkspaceTodoOutline.Row) -> Unit = open@{ row ->
        val linked = row.linkedNote
        if (linked != null) {
            onOpenPage(linked.path)
            return@open
        }
        val source = notesMap[row.item.pagePath]
        if (source != null) {
            val doc = NoteDocument(source)
            val block = MarkdownBlocks.parse(doc.body)
                .firstOrNull { it.rawRange.start == row.item.lineLocation && it.isChecklist }
            if (block != null) {
                val pending = PendingSubNote(parentPath = row.item.pagePath, block = block)
                val targetPath = ChecklistSubNotePromoter.proposedChildPath(pending, notesMap.keys)
                val promoted = ChecklistSubNotePromoter.promote(
                    parentSource = source,
                    pending = pending,
                    childPath = targetPath,
                    initialBody = pending.initialBody,
                    roster = roster,
                )
                if (promoted != null) {
                    onSaveNote(promoted.childPath, promoted.childMarkdown)
                    onSaveNote(promoted.parentPath, promoted.parentMarkdown)
                    onOpenPage(promoted.childPath)
                    return@open
                }
            }
        }
        onOpenPage(row.item.pagePath)
    }

    Scaffold(
        modifier = modifier,
        snackbarHost = {
            SnackbarHost(
                hostState = snackbarHostState,
                modifier = Modifier.testTag("todos-snackbar-host"),
            )
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            if (!statusMessage.isNullOrBlank()) {
                Surface(
                    color = MaterialTheme.colorScheme.surfaceContainerHigh,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Default.Warning,
                            contentDescription = null,
                            tint = SpitiColors.WarningLight,
                            modifier = Modifier.size(16.dp),
                        )
                        Text(text = statusMessage, style = MaterialTheme.typography.bodySmall)
                    }
                }
            }

            if (!embeddedInView) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        if (searchQueryOverride == null) {
                            OutlinedTextField(
                                value = filterState.searchQuery,
                                onValueChange = { filterState = filterState.copy(searchQuery = it) },
                                placeholder = { Text("Filter todos…") },
                                leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                                trailingIcon = if (filterState.searchQuery.isNotEmpty()) {
                                    {
                                        IconButton(onClick = { filterState = filterState.copy(searchQuery = "") }) {
                                            Icon(Icons.Default.Close, contentDescription = "Clear search")
                                        }
                                    }
                                } else {
                                    null
                                },
                                singleLine = true,
                                modifier = Modifier
                                    .weight(1f)
                                    .testTag("todos-search-field"),
                            )
                        } else {
                            Spacer(modifier = Modifier.weight(1f))
                        }

                        if (!isReadOnly && todoLayout != TodoViewLayout.LIST) {
                            IconButton(
                                onClick = { reorderMode = !reorderMode },
                                modifier = Modifier.testTag("todos-reorder-toggle"),
                            ) {
                                Icon(
                                    imageVector = Icons.Default.SwapVert,
                                    contentDescription = if (reorderMode) "Done reordering" else "Reorder todos",
                                    tint = if (reorderMode) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }

                        IconButton(
                            onClick = { showFilterSheet = true },
                            modifier = Modifier.testTag("todos-filter-button"),
                        ) {
                            Icon(
                                imageVector = Icons.Default.FilterList,
                                contentDescription = "Filters",
                                tint = if (filterState.hasFacetFilters) {
                                    MaterialTheme.colorScheme.primary
                                } else {
                                    MaterialTheme.colorScheme.onSurfaceVariant
                                },
                            )
                        }

                        Box {
                            IconButton(
                                onClick = { showSortMenu = true },
                                modifier = Modifier.testTag("todos-sort-button"),
                            ) {
                                Icon(
                                    imageVector = Icons.AutoMirrored.Filled.Sort,
                                    contentDescription = "Sort todos",
                                )
                            }
                            DropdownMenu(
                                expanded = showSortMenu,
                                onDismissRequest = { showSortMenu = false },
                            ) {
                                SortSpec.TODO_PRESETS.forEach { (option, label) ->
                                    DropdownMenuItem(
                                        text = { Text(label) },
                                        leadingIcon = {
                                            if (sortOption == option) {
                                                Icon(Icons.Default.Check, contentDescription = null)
                                            }
                                        },
                                        onClick = {
                                            sortOption = option
                                            showSortMenu = false
                                        },
                                    )
                                }
                            }
                        }
                    }

                    if (filterState.hasFacetFilters) {
                        TodosActiveFacetChips(
                            filter = filterState,
                            roster = roster,
                            onChange = { filterState = it },
                        )
                    }
                }
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
            } else if (!isReadOnly && todoLayout != TodoViewLayout.LIST && outline.sections.isNotEmpty()) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = "${outline.openCount} open",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    TextButton(
                        onClick = { reorderMode = !reorderMode },
                        modifier = Modifier.testTag("todos-reorder-toggle"),
                    ) {
                        Text(if (reorderMode) "Done Reordering" else "Reorder")
                    }
                }
            }

            if (outline.sections.isEmpty() && outline.hiddenCompletedCount == 0) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(32.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Default.CheckCircle,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(40.dp),
                        )
                        Text(
                            text = if (effectiveFilter.hasAnyFilter) "No matching todos" else "No open todos",
                            style = MaterialTheme.typography.titleMedium,
                            modifier = Modifier.testTag("todos-empty-label"),
                        )
                        if (effectiveFilter.hasAnyFilter) {
                            OutlinedButton(onClick = { filterState = WorkspaceFilterState() }) {
                                Text("Reset Filters")
                            }
                        } else if (onJumpToNotes != null) {
                            OutlinedButton(onClick = onJumpToNotes) {
                                Text("Open Notes")
                            }
                        }
                    }
                }
            } else {
                LazyColumn(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .testTag("todos-list"),
                    contentPadding = PaddingValues(16.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    if (todoLayout == TodoViewLayout.LIST) {
                        items(
                            items = outline.sections,
                            key = { "todo-page-${it.id}" },
                        ) { section ->
                            val isNonMatching = section.page.pagePath.lowercase(Locale.ROOT) in nonMatchingGroupPaths ||
                                (section.rows.isNotEmpty() && section.rows.all { it.id in nonMatchingItemIds })
                            val breadcrumb = scope.relativeBreadcrumb(section.page.pagePath, index)
                            val dueLabel = section.page.dueLabel()
                            Card(
                                onClick = { onOpenPage(section.page.pagePath) },
                                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .alpha(if (isNonMatching) ViewStickyRetention.NON_MATCHING_OPACITY.toFloat() else 1f)
                                    .testTag("todo-list-row-${section.page.pagePath}"),
                            ) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(14.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    if (section.page.icon != null) {
                                        Text(section.page.icon!!, style = MaterialTheme.typography.titleMedium)
                                    }
                                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                        Text(
                                            text = section.page.title,
                                            style = MaterialTheme.typography.titleSmall,
                                            fontWeight = FontWeight.SemiBold,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                        if (breadcrumb != null) {
                                            Text(
                                                text = breadcrumb,
                                                style = MaterialTheme.typography.labelSmall,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                        }
                                        if (dueLabel != null) {
                                            Text(
                                                text = dueLabel.text,
                                                style = MaterialTheme.typography.labelSmall,
                                                color = if (dueLabel.isOverdue) {
                                                    MaterialTheme.colorScheme.error
                                                } else if (dueLabel.isToday) {
                                                    MaterialTheme.colorScheme.primary
                                                } else {
                                                    MaterialTheme.colorScheme.onSurfaceVariant
                                                },
                                            )
                                        }
                                    }
                                    Surface(
                                        color = MaterialTheme.colorScheme.secondaryContainer,
                                        shape = RoundedCornerShape(999.dp),
                                    ) {
                                        Text(
                                            text = section.openCount.toString(),
                                            style = MaterialTheme.typography.labelMedium,
                                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
                                        )
                                    }
                                    Icon(
                                        imageVector = Icons.Default.ChevronRight,
                                        contentDescription = "Open page",
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                        }
                    } else {
                        items(
                            items = outline.sections,
                            key = { "todo-section-${it.id}" },
                        ) { section ->
                            val sectionEditable = !isReadOnly
                            val breadcrumb = scope.relativeBreadcrumb(section.page.pagePath, index)
                            val dueLabel = section.page.dueLabel()

                            Card(
                                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .testTag("todos-section-${section.page.pagePath}"),
                            ) {
                                Column(
                                    modifier = Modifier.padding(12.dp),
                                    verticalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .clip(RoundedCornerShape(8.dp))
                                            .clickable { onOpenPage(section.page.pagePath) }
                                            .padding(horizontal = 4.dp, vertical = 4.dp)
                                            .testTag("todos-section-header-${section.page.pagePath}"),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    ) {
                                        if (section.page.icon != null) {
                                            Text(section.page.icon!!, style = MaterialTheme.typography.titleMedium)
                                        }
                                        Column(modifier = Modifier.weight(1f)) {
                                            if (breadcrumb != null) {
                                                Text(
                                                    text = "$breadcrumb \u203A",
                                                    style = MaterialTheme.typography.labelSmall,
                                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis,
                                                )
                                            }
                                            Text(
                                                text = section.page.title,
                                                style = MaterialTheme.typography.titleMedium,
                                                fontWeight = FontWeight.SemiBold,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                            if (dueLabel != null) {
                                                Text(
                                                    text = dueLabel.text,
                                                    style = MaterialTheme.typography.labelSmall,
                                                    color = when {
                                                        dueLabel.isOverdue -> MaterialTheme.colorScheme.error
                                                        dueLabel.isToday -> MaterialTheme.colorScheme.primary
                                                        else -> MaterialTheme.colorScheme.onSurfaceVariant
                                                    },
                                                )
                                            }
                                        }
                                        Text(
                                            text = section.openCount.toString(),
                                            style = MaterialTheme.typography.labelMedium,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                        if (sectionEditable) {
                                            IconButton(
                                                onClick = {
                                                    quickAddPagePath = if (quickAddPagePath == section.page.pagePath) {
                                                        null
                                                    } else {
                                                        quickAddText = ""
                                                        section.page.pagePath
                                                    }
                                                },
                                                modifier = Modifier
                                                    .size(34.dp)
                                                    .testTag("todos-quick-add-${section.page.pagePath}"),
                                            ) {
                                                Icon(
                                                    imageVector = Icons.Default.Add,
                                                    contentDescription = "Quick add todo",
                                                    tint = MaterialTheme.colorScheme.primary,
                                                )
                                            }
                                        }
                                        Icon(
                                            imageVector = Icons.Default.ChevronRight,
                                            contentDescription = "Open ${section.page.title}",
                                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }

                                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

                                    val allSectionRows = section.rows + section.recentlyCompletedRows
                                    allSectionRows.forEach { row ->
                                        val isRowEditable = !isReadOnly
                                        val indent = if (todoLayout == TodoViewLayout.NESTED) row.depth else 0
                                        val blocksForFile = remember(notesMap[row.item.pagePath]) {
                                            val b = NoteDocument(notesMap[row.item.pagePath].orEmpty()).body
                                            MarkdownBlocks.parse(b)
                                        }
                                        val structure = remember(blocksForFile) { MarkdownBlocks.ListStructure(blocksForFile) }
                                        val blockIdx = remember(blocksForFile, row.item.lineLocation) {
                                            blocksForFile.indexOfFirst {
                                                it.rawRange.start == row.item.lineLocation && it.isChecklist
                                            }
                                        }
                                        val canMoveUp = isRowEditable && blockIdx >= 0 &&
                                            (blockIdx - 1 downTo 0).any { structure.areSiblings(blockIdx, it) }
                                        val canMoveDown = isRowEditable && blockIdx >= 0 &&
                                            (structure.end(blockIdx) + 1 until blocksForFile.size).any {
                                                structure.areSiblings(blockIdx, it)
                                            }

                                        TodoItemSwipeRow(
                                            row = row,
                                            indentDepth = indent,
                                            isNonMatching = row.id in nonMatchingItemIds,
                                            canEdit = isRowEditable,
                                            showReorderControls = reorderMode,
                                            canMoveUp = canMoveUp,
                                            canMoveDown = canMoveDown,
                                            onToggle = { toggleItem(row.item) },
                                            onOpenLinkedOrPromote = { openOrPromoteRow(row) },
                                            onStartEdit = {
                                                editingRow = row
                                                editingText = row.item.displayText
                                            },
                                            onMoveUp = { moveBranch(row.item, -1) },
                                            onMoveDown = { moveBranch(row.item, 1) },
                                            onDelete = { deleteBranch(row.item) },
                                        )
                                    }

                                    if (sectionEditable && quickAddPagePath == section.page.pagePath) {
                                        Row(
                                            modifier = Modifier
                                                .fillMaxWidth()
                                                .padding(top = 6.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                                        ) {
                                            OutlinedTextField(
                                                value = quickAddText,
                                                onValueChange = { quickAddText = it },
                                                placeholder = { Text("New todo item…") },
                                                singleLine = true,
                                                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                                                keyboardActions = KeyboardActions(
                                                    onDone = {
                                                        submitQuickAdd(section.page.pagePath, quickAddText)
                                                    },
                                                ),
                                                modifier = Modifier
                                                    .weight(1f)
                                                    .testTag("todos-quick-add-input-${section.page.pagePath}"),
                                            )
                                            TextButton(
                                                onClick = {
                                                    submitQuickAdd(section.page.pagePath, quickAddText)
                                                },
                                                enabled = quickAddText.trim().isNotEmpty(),
                                                modifier = Modifier.testTag("todos-quick-add-submit-${section.page.pagePath}"),
                                            ) {
                                                Text("Add")
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if (outline.hiddenCompletedCount > 0) {
                        item(key = "todos-completed-toggle") {
                            Surface(
                                color = MaterialTheme.colorScheme.surfaceContainerLow,
                                shape = RoundedCornerShape(12.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(12.dp))
                                    .clickable { showingHiddenCompleted = !showingHiddenCompleted }
                                    .testTag("todos-toggle-completed-button"),
                            ) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = 14.dp, vertical = 12.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Icon(
                                        imageVector = if (showingHiddenCompleted) {
                                            Icons.Default.ExpandLess
                                        } else {
                                            Icons.Default.ExpandMore
                                        },
                                        contentDescription = null,
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                    Text(
                                        text = if (showingHiddenCompleted) {
                                            "Hide completed"
                                        } else {
                                            "Show ${outline.hiddenCompletedCount} completed"
                                        },
                                        style = MaterialTheme.typography.titleSmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                        }

                        if (showingHiddenCompleted) {
                            items(
                                items = outline.hiddenCompletedRows,
                                key = { "hidden-completed-${it.id}" },
                            ) { row ->
                                val rowEditable = !isReadOnly
                                TodoItemSwipeRow(
                                    row = row,
                                    indentDepth = 0,
                                    isNonMatching = false,
                                    canEdit = rowEditable,
                                    showReorderControls = false,
                                    canMoveUp = false,
                                    canMoveDown = false,
                                    onToggle = { toggleItem(row.item) },
                                    onOpenLinkedOrPromote = { openOrPromoteRow(row) },
                                    onStartEdit = {
                                        editingRow = row
                                        editingText = row.item.displayText
                                    },
                                    onMoveUp = {},
                                    onMoveDown = {},
                                    onDelete = { deleteBranch(row.item) },
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    val targetEdit = editingRow
    if (targetEdit != null) {
        AlertDialog(
            onDismissRequest = { editingRow = null },
            title = { Text("Edit Todo") },
            text = {
                OutlinedTextField(
                    value = editingText,
                    onValueChange = { editingText = it },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("todos-rename-input"),
                )
            },
            confirmButton = {
                TextButton(
                    enabled = editingText.trim().isNotEmpty(),
                    onClick = {
                        val trimmed = editingText.trim()
                        val source = notesMap[targetEdit.item.pagePath]
                        if (source != null && trimmed.isNotEmpty() && trimmed != targetEdit.item.displayText) {
                            val doc = NoteDocument(source)
                            val block = MarkdownBlocks.parse(doc.body)
                                .firstOrNull { it.rawRange.start == targetEdit.item.lineLocation && it.isChecklist }
                            if (block != null) {
                                val updatedBody = MarkdownBlocks.updateBlockText(doc.body, block, trimmed)
                                onSaveNote(targetEdit.item.pagePath, doc.replacingBody(updatedBody))
                            }
                        }
                        editingRow = null
                    },
                ) {
                    Text("Save")
                }
            },
            dismissButton = {
                TextButton(onClick = { editingRow = null }) {
                    Text("Cancel")
                }
            },
        )
    }

    if (showFilterSheet) {
        TodosFilterBottomSheet(
            filter = filterState,
            facets = index.todos.facets,
            roster = roster,
            onUpdate = { filterState = it },
            onDismiss = { showFilterSheet = false },
        )
    }
}

@Composable
internal fun TodoItemSwipeRow(
    row: WorkspaceTodoOutline.Row,
    indentDepth: Int,
    isNonMatching: Boolean,
    canEdit: Boolean,
    showReorderControls: Boolean,
    canMoveUp: Boolean,
    canMoveDown: Boolean,
    onToggle: () -> Unit,
    onOpenLinkedOrPromote: () -> Unit,
    onStartEdit: () -> Unit,
    onMoveUp: () -> Unit,
    onMoveDown: () -> Unit,
    onDelete: () -> Unit,
    showManagement: Boolean = true,
) {
    val content: @Composable () -> Unit = {
        val item = row.item
        val linkedNote = row.linkedNote
        val linkedPreview = remember(linkedNote, item.displayText) {
            checklistPreview(linkedNote, item.displayText)
        }
        val dark = isSystemInDarkTheme()
        val styledText = remember(item.displayText, dark) {
            HashtagPalette.annotatedText(item.displayText, darkTheme = dark)
        }
        var menuExpanded by remember { mutableStateOf(false) }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(MaterialTheme.colorScheme.surfaceContainerLow)
                .padding(start = (indentDepth * 18).dp, top = 2.dp, bottom = 2.dp)
                .alpha(if (isNonMatching) ViewStickyRetention.NON_MATCHING_OPACITY.toFloat() else 1f)
                .testTag("todos-row-${item.id}"),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Checkbox(
                checked = item.isChecked,
                onCheckedChange = { if (canEdit) onToggle() },
                enabled = canEdit,
                modifier = Modifier.testTag("todos-checkbox-${item.id}"),
            )

            Column(
                modifier = Modifier
                    .weight(1f)
                    .clip(RoundedCornerShape(6.dp))
                    .clickable {
                        if (linkedNote != null) onOpenLinkedOrPromote()
                        else if (canEdit) onStartEdit()
                    }
                    .padding(vertical = 4.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                if (!row.parentTitle.isNullOrBlank() && indentDepth == 0) {
                    Text(
                        text = row.parentTitle!!,
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Text(
                    text = styledText,
                    style = MaterialTheme.typography.bodyMedium.copy(
                        textDecoration = if (item.isChecked) TextDecoration.LineThrough else TextDecoration.None,
                    ),
                    color = if (item.isChecked) {
                        MaterialTheme.colorScheme.onSurfaceVariant
                    } else if (linkedNote != null) {
                        MaterialTheme.colorScheme.primary
                    } else {
                        MaterialTheme.colorScheme.onSurface
                    },
                )
                if (!linkedPreview.isNullOrBlank()) {
                    Text(
                        text = linkedPreview,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.testTag("todos-linked-preview-${item.id}"),
                    )
                }
            }

            if (!showManagement) {
                Spacer(Modifier.width(8.dp))
            } else if (showReorderControls && canEdit) {
                IconButton(
                    onClick = onMoveUp,
                    enabled = canMoveUp,
                    modifier = Modifier
                        .size(34.dp)
                        .testTag("todos-move-up-${item.id}"),
                ) {
                    Icon(
                        imageVector = Icons.Default.ArrowUpward,
                        contentDescription = "Move up",
                    )
                }
                IconButton(
                    onClick = onMoveDown,
                    enabled = canMoveDown,
                    modifier = Modifier
                        .size(34.dp)
                        .testTag("todos-move-down-${item.id}"),
                ) {
                    Icon(
                        imageVector = Icons.Default.ArrowDownward,
                        contentDescription = "Move down",
                    )
                }
            } else {
                Box {
                    IconButton(
                        onClick = { menuExpanded = true },
                        modifier = Modifier
                            .size(34.dp)
                            .testTag("todos-more-${item.id}"),
                    ) {
                        Icon(
                            imageVector = Icons.Default.MoreVert,
                            contentDescription = "Todo options",
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    DropdownMenu(
                        expanded = menuExpanded,
                        onDismissRequest = { menuExpanded = false },
                    ) {
                        if (canEdit) {
                            DropdownMenuItem(
                                text = { Text("Rename") },
                                leadingIcon = { Icon(Icons.Default.Edit, contentDescription = null) },
                                onClick = {
                                    menuExpanded = false
                                    onStartEdit()
                                },
                            )
                        }
                        DropdownMenuItem(
                            text = { Text(if (linkedNote != null) "Open Linked Note" else "Create Sub-Note") },
                            leadingIcon = { Icon(Icons.AutoMirrored.Filled.NoteAdd, contentDescription = null) },
                            onClick = {
                                menuExpanded = false
                                onOpenLinkedOrPromote()
                            },
                        )
                        if (canMoveUp) {
                            DropdownMenuItem(
                                text = { Text("Move Up") },
                                leadingIcon = { Icon(Icons.Default.ArrowUpward, contentDescription = null) },
                                onClick = {
                                    menuExpanded = false
                                    onMoveUp()
                                },
                            )
                        }
                        if (canMoveDown) {
                            DropdownMenuItem(
                                text = { Text("Move Down") },
                                leadingIcon = { Icon(Icons.Default.ArrowDownward, contentDescription = null) },
                                onClick = {
                                    menuExpanded = false
                                    onMoveDown()
                                },
                            )
                        }
                        if (canEdit) {
                            DropdownMenuItem(
                                text = { Text("Delete", color = MaterialTheme.colorScheme.error) },
                                leadingIcon = {
                                    Icon(
                                        Icons.Default.Delete,
                                        contentDescription = null,
                                        tint = MaterialTheme.colorScheme.error,
                                    )
                                },
                                onClick = {
                                    menuExpanded = false
                                    onDelete()
                                },
                                modifier = Modifier.testTag("todos-delete-${item.id}"),
                            )
                        }
                    }
                }
            }
        }
    }
    if (!showManagement) {
        content()
        return
    }
    val dismissState = rememberSwipeToDismissBoxState(
        confirmValueChange = { value ->
            if (value == SwipeToDismissBoxValue.EndToStart && canEdit) {
                onDelete()
            }
            false
        },
    )

    SwipeToDismissBox(
        state = dismissState,
        enableDismissFromStartToEnd = false,
        enableDismissFromEndToStart = canEdit,
        backgroundContent = {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .clip(RoundedCornerShape(8.dp))
                    .background(MaterialTheme.colorScheme.errorContainer)
                    .padding(horizontal = 16.dp),
                contentAlignment = Alignment.CenterEnd,
            ) {
                Icon(
                    imageVector = Icons.Default.Delete,
                    contentDescription = "Delete todo",
                    tint = MaterialTheme.colorScheme.onErrorContainer,
                )
            }
        },
    ) {
        content()
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TodosActiveFacetChips(
    filter: WorkspaceFilterState,
    roster: HouseholdRoster?,
    onChange: (WorkspaceFilterState) -> Unit,
) {
    FlowRow(
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (filter.due != TodoDueFilter.ALL) {
            InputChip(
                selected = true,
                onClick = { onChange(filter.copy(due = TodoDueFilter.ALL)) },
                label = { Text(filter.due.chipLabel) },
                trailingIcon = { Icon(Icons.Default.Close, contentDescription = "Remove", modifier = Modifier.size(16.dp)) },
            )
        }
        filter.sortedSelectedTags.forEach { tag ->
            InputChip(
                selected = true,
                onClick = { onChange(filter.copy(selectedTags = filter.selectedTags - tag)) },
                label = { Text("#$tag") },
                trailingIcon = { Icon(Icons.Default.Close, contentDescription = "Remove", modifier = Modifier.size(16.dp)) },
            )
        }
        when (val person = filter.person) {
            WorkspacePersonFilter.All -> {}
            WorkspacePersonFilter.Unassigned -> InputChip(
                selected = true,
                onClick = { onChange(filter.copy(person = WorkspacePersonFilter.All)) },
                label = { Text("Unassigned") },
                trailingIcon = { Icon(Icons.Default.Close, contentDescription = "Remove", modifier = Modifier.size(16.dp)) },
            )
            is WorkspacePersonFilter.Member -> {
                val label = roster?.memberById(person.memberId)?.name ?: "Member"
                InputChip(
                    selected = true,
                    onClick = { onChange(filter.copy(person = WorkspacePersonFilter.All)) },
                    label = { Text(label) },
                    trailingIcon = { Icon(Icons.Default.Close, contentDescription = "Remove", modifier = Modifier.size(16.dp)) },
                )
            }
        }
        when (val scopeFilter = filter.scope) {
            WorkspaceScopeFilter.All -> {}
            WorkspaceScopeFilter.NotesOnly -> InputChip(
                selected = true,
                onClick = { onChange(filter.copy(scope = WorkspaceScopeFilter.All)) },
                label = { Text("Notes Only") },
                trailingIcon = { Icon(Icons.Default.Close, contentDescription = "Remove", modifier = Modifier.size(16.dp)) },
            )
            WorkspaceScopeFilter.ContactsOnly -> InputChip(
                selected = true,
                onClick = { onChange(filter.copy(scope = WorkspaceScopeFilter.All)) },
                label = { Text("Contacts Only") },
                trailingIcon = { Icon(Icons.Default.Close, contentDescription = "Remove", modifier = Modifier.size(16.dp)) },
            )
            is WorkspaceScopeFilter.Folder -> InputChip(
                selected = true,
                onClick = { onChange(filter.copy(scope = WorkspaceScopeFilter.All)) },
                label = { Text(scopeFilter.folder) },
                trailingIcon = { Icon(Icons.Default.Close, contentDescription = "Remove", modifier = Modifier.size(16.dp)) },
            )
            is WorkspaceScopeFilter.Page -> InputChip(
                selected = true,
                onClick = { onChange(filter.copy(scope = WorkspaceScopeFilter.All)) },
                label = { Text(scopeFilter.path) },
                trailingIcon = { Icon(Icons.Default.Close, contentDescription = "Remove", modifier = Modifier.size(16.dp)) },
            )
        }
        TextButton(onClick = { onChange(filter.resetFacets()) }) {
            Text("Clear")
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
private fun TodosFilterBottomSheet(
    filter: WorkspaceFilterState,
    facets: io.f7z.spiti.domain.views.WorkspaceFilterFacets,
    roster: HouseholdRoster?,
    onUpdate: (WorkspaceFilterState) -> Unit,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("Filter Todos", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                TextButton(onClick = { onUpdate(filter.resetFacets()) }) {
                    Text("Reset")
                }
            }

            Text("Due Date", style = MaterialTheme.typography.labelLarge)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TodoDueFilter.entries.forEach { dueOpt ->
                    FilterChip(
                        selected = filter.due == dueOpt,
                        onClick = { onUpdate(filter.copy(due = dueOpt)) },
                        label = { Text(dueOpt.label) },
                    )
                }
            }

            if (facets.tags.isNotEmpty()) {
                Text("Tags", style = MaterialTheme.typography.labelLarge)
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    facets.tags.forEach { tagSummary ->
                        val selected = tagSummary.tag in filter.selectedTags
                        FilterChip(
                            selected = selected,
                            onClick = {
                                val next = if (selected) {
                                    filter.selectedTags - tagSummary.tag
                                } else {
                                    filter.selectedTags + tagSummary.tag
                                }
                                onUpdate(filter.copy(selectedTags = next))
                            },
                            label = { Text("#${tagSummary.tag} (${tagSummary.count})") },
                        )
                    }
                }
            }

            val memberIds = (roster?.choices?.map { it.id } ?: emptyList()) + facets.mentionedMemberIds.toList()
            val distinctMembers = memberIds.distinctBy { it.lowercase(Locale.ROOT) }
            if (distinctMembers.isNotEmpty() || roster != null) {
                Text("Assigned", style = MaterialTheme.typography.labelLarge)
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    FilterChip(
                        selected = filter.person == WorkspacePersonFilter.All,
                        onClick = { onUpdate(filter.copy(person = WorkspacePersonFilter.All)) },
                        label = { Text("Anyone") },
                    )
                    FilterChip(
                        selected = filter.person == WorkspacePersonFilter.Unassigned,
                        onClick = { onUpdate(filter.copy(person = WorkspacePersonFilter.Unassigned)) },
                        label = { Text("Unassigned") },
                    )
                    distinctMembers.forEach { memberId ->
                        val name = roster?.memberById(memberId)?.name
                            ?: facets.fallbackNamesByMemberId[memberId]
                            ?: memberId.take(8)
                        val selected = (filter.person as? WorkspacePersonFilter.Member)
                            ?.memberId?.equals(memberId, ignoreCase = true) == true
                        FilterChip(
                            selected = selected,
                            onClick = {
                                onUpdate(filter.copy(person = WorkspacePersonFilter.Member(memberId)))
                            },
                            label = { Text(name) },
                        )
                    }
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth().padding(bottom = 12.dp),
                horizontalArrangement = Arrangement.End,
            ) {
                TextButton(onClick = onDismiss) {
                    Text("Done")
                }
            }
        }
    }
}

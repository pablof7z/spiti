package io.f7z.spiti.ui.shell

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AddCircleOutline
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.FilterAlt
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Keyboard
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import io.f7z.spiti.domain.views.CalendarViewLayout
import io.f7z.spiti.domain.views.FilterField
import io.f7z.spiti.domain.views.FilterGroup
import io.f7z.spiti.domain.views.FilterMatchMode
import io.f7z.spiti.domain.views.FilterNode
import io.f7z.spiti.domain.views.FilterOperator
import io.f7z.spiti.domain.views.FilterRule
import io.f7z.spiti.domain.views.FilterValue
import io.f7z.spiti.domain.views.NotePresenceSummary
import io.f7z.spiti.domain.views.NotesViewLayout
import io.f7z.spiti.domain.views.QuickOpenHistoryEntry
import io.f7z.spiti.domain.views.QuickOpenIcon
import io.f7z.spiti.domain.views.QuickOpenItem
import io.f7z.spiti.domain.views.QuickOpenPathFormatting
import io.f7z.spiti.domain.views.QuickOpenRanker
import io.f7z.spiti.domain.views.RecentSearchEntry
import io.f7z.spiti.domain.views.RecentSearchesStore
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.domain.views.ViewEvaluationResult
import io.f7z.spiti.domain.views.ViewEvaluator
import io.f7z.spiti.domain.views.ViewPresentation
import io.f7z.spiti.domain.views.ViewRuleFormatter
import io.f7z.spiti.domain.views.SortSpec
import io.f7z.spiti.domain.views.ViewStickyRetention
import io.f7z.spiti.domain.views.TodoViewLayout
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.PathMetadataStore
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.ui.commands.LauncherMode
import io.f7z.spiti.ui.editor.LocalResolveEmbedAsset
import io.f7z.spiti.ui.editor.WorkspaceMedia
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.domain.workspace.WorkspaceScope
import io.f7z.spiti.domain.workspace.WorkspaceSidebarNode
import io.f7z.spiti.ui.views.ActiveFilterPillsBar
import io.f7z.spiti.ui.views.CalendarScreen
import io.f7z.spiti.ui.views.ContactsScreen
import io.f7z.spiti.ui.views.NotesViewContent
import io.f7z.spiti.ui.views.SaveViewSheet
import io.f7z.spiti.ui.views.ViewFilterEditorSheet
import io.f7z.spiti.ui.views.TodosScreen
import io.f7z.spiti.ui.views.ViewDisplayOptionsMenu
import java.util.Locale

@Composable
fun SearchAndQuickOpenScreen(
    index: WorkspaceIndex,
    notesMap: Map<String, String>,
    roster: HouseholdRoster? = null,
    unseenPaths: Set<String> = emptySet(),
    groupPresenceByPath: Map<String, NotePresenceSummary> = emptyMap(),
    pathMetadata: PathMetadataStore = PathMetadataStore(),
    sidebarNodes: List<WorkspaceSidebarNode> = emptyList(),
    activeFolder: String? = null,
    activeScope: WorkspaceScope = WorkspaceScope.home,
    recentSearchesStore: RecentSearchesStore? = null,
    recentSearches: List<RecentSearchEntry> = recentSearchesStore?.entries ?: emptyList(),
    quickOpenHistory: Map<String, QuickOpenHistoryEntry> = emptyMap(),
    readIconAsset: (String) -> ByteArray? = { null },
    initialQuery: String = "",
    initialTags: Set<String> = emptySet(),
    launcher: WorkspaceLauncherSession? = null,
    canMutateHouseholdViews: Boolean = true,
    groupId: String? = null,
    onOpenNote: (String) -> Unit,
    onCreateNote: (path: String) -> Unit,
    onTogglePin: ((path: String, pinned: Boolean) -> Unit)? = null,
    onAssignPathShortcut: ((path: String, title: String) -> Unit)? = null,
    onRecordRecentSearch: (RecentSearchEntry) -> Unit = {},
    onDeleteRecentSearch: (String) -> Unit = {},
    onClearRecentSearches: () -> Unit = {},
    onSaveView: (WorkspaceView) -> Unit = {},
    onSaveNote: (path: String, markdown: String) -> Unit = { _, _ -> },
    onCreateCalendarNote: suspend (path: String, markdown: String) -> String? = { p, m -> onSaveNote(p, m); null },
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var localQuery by remember { mutableStateOf(TextFieldValue(initialQuery, TextRange(initialQuery.length))) }
    val queryField = launcher?.searchField ?: localQuery
    val query = queryField.text
    fun updateQuery(value: TextFieldValue) {
        if (launcher == null) localQuery = value else launcher.searchField = value
    }
    val options = launcher?.searchOptions ?: remember { LauncherSearchOptions(initialTags) }
    var filterGroup by options.filterGroup
    var sort by options.sort
    var viewAs by options.viewAs
    var notesLayout by options.notesLayout
    var todoLayout by options.todoLayout
    var calendarLayout by options.calendarLayout
    val queryFocus = remember { FocusRequester() }
    LaunchedEffect(launcher) {
        if (launcher != null) queryFocus.requestFocus()
    }
    var dummyShowCount by remember { mutableStateOf(true) }
    var dummyShowUnread by remember { mutableStateOf(false) }

    var storeEntries by remember(recentSearchesStore, recentSearches) {
        mutableStateOf(recentSearchesStore?.entries ?: recentSearches)
    }
    var showFilterSheet by remember { mutableStateOf(false) }
    var editingRule by remember { mutableStateOf<FilterRule?>(null) }
    var showSaveViewSheet by remember { mutableStateOf(false) }

    val recordSearchIfMeaningful: () -> Unit = {
        val summary = ViewRuleFormatter.englishSummary(filterGroup, query, roster).trim()
        if (summary.isNotEmpty()) {
            val entry = RecentSearchEntry(
                summary = summary,
                query = query,
                filter = filterGroup,
                sort = sort,
                viewAs = viewAs,
                notesLayout = notesLayout,
                todoLayout = todoLayout,
                calendarLayout = calendarLayout,
            )
            if (recentSearchesStore != null) {
                storeEntries = recentSearchesStore.record(entry)
            }
            onRecordRecentSearch(entry)
        }
    }

    val deleteRecent: (String) -> Unit = { id ->
        if (recentSearchesStore != null) {
            storeEntries = recentSearchesStore.delete(id)
        } else {
            storeEntries = storeEntries.filterNot { it.id == id }
        }
        onDeleteRecentSearch(id)
    }

    val clearRecent: () -> Unit = {
        if (recentSearchesStore != null) {
            storeEntries = recentSearchesStore.clear()
        } else {
            storeEntries = emptyList()
        }
        onClearRecentSearches()
    }

    val composedFilter = remember(filterGroup, activeScope) {
        composeScopedFilterGroup(filterGroup, activeScope, includingTextQuery = null)
    }

    val hasActiveSearch = query.isNotBlank() || (
        launcher?.mode != LauncherMode.QUICK_OPEN &&
            (!filterGroup.isEmpty || viewAs != ViewPresentation.NOTES ||
                notesLayout != NotesViewLayout.LIST || sort != SortSpec.DEFAULT_RECENT)
        )

    val isPureQuickOpenMode = launcher?.mode == LauncherMode.QUICK_OPEN ||
        (launcher == null && filterGroup.isEmpty && viewAs == ViewPresentation.NOTES &&
            sort == SortSpec.DEFAULT_RECENT && notesLayout == NotesViewLayout.LIST)

    val previewView = remember(
        composedFilter,
        sort,
        viewAs,
        notesLayout,
        todoLayout,
        calendarLayout,
    ) {
        WorkspaceView(
            id = "__search_preview__",
            title = "Search",
            filter = composedFilter,
            sort = sort,
            viewAs = viewAs,
            notesLayout = notesLayout,
            todoLayout = todoLayout,
            calendarLayout = calendarLayout,
        )
    }

    val evalContext = remember(index, notesMap, roster, unseenPaths, groupPresenceByPath, pathMetadata) {
        ViewEvaluator.Context(
            index = index,
            textForPath = { notesMap[it].orEmpty() },
            currentMemberId = roster?.currentMemberId,
            unseenPaths = unseenPaths,
            groupPresenceByPath = groupPresenceByPath,
            pathMetadata = pathMetadata,
        )
    }

    val evaluation = remember(hasActiveSearch, isPureQuickOpenMode, previewView, query, evalContext) {
        if (hasActiveSearch && !isPureQuickOpenMode) {
            ViewEvaluator.evaluate(previewView, extraSearchText = query, context = evalContext)
        } else {
            ViewEvaluationResult.EMPTY
        }
    }

    val stickyRetention = remember { ViewStickyRetention() }
    val retentionKey = remember(previewView.filter, viewAs, query) {
        ViewStickyRetention.ResetKey(
            viewId = "__search_preview__",
            filter = previewView.filter,
            viewAs = viewAs,
            searchQuery = query,
        )
    }
    LaunchedEffect(hasActiveSearch, evaluation, retentionKey, index) {
        if (hasActiveSearch) {
            stickyRetention.sync(evaluation, retentionKey, index)
        } else {
            stickyRetention.clear()
        }
    }
    DisposableEffect(Unit) {
        onDispose { stickyRetention.clear() }
    }
    val resolved = remember(evaluation, retentionKey, previewView, index, evalContext) {
        stickyRetention.resolved(evaluation, retentionKey, previewView, index, evalContext.itemSortContext)
    }

    val quickOpenItems = remember(query, index.entries, quickOpenHistory, activeFolder, activeScope, isPureQuickOpenMode, canMutateHouseholdViews) {
        if (isPureQuickOpenMode) {
            QuickOpenRanker.rank(
                rawQuery = query,
                entries = index.entries.filter { activeScope.contains(it.path) },
                history = quickOpenHistory,
                activeFolder = if (activeScope.isHome) activeFolder else activeScope.companionDirectory,
                limit = 25,
            ).filter { item ->
                val create = item.kind as? QuickOpenItem.Kind.Create
                create == null || (canMutateHouseholdViews && activeScope.contains(create.path))
            }
        } else {
            emptyList()
        }
    }

    val fullTextFallbackEntries = remember(query, index, activeScope, notesMap, quickOpenItems, isPureQuickOpenMode, launcher) {
        val trimmed = query.trim()
        if (launcher != null || !isPureQuickOpenMode || trimmed.isEmpty()) {
            emptyList()
        } else {
            val quickPaths = quickOpenItems.mapNotNull { it.notePath?.lowercase(Locale.ROOT) }.toSet()
            index.search(
                query = trimmed,
                selectedTags = emptySet(),
                contactsOnly = false,
                scope = activeScope,
                textForPath = { notesMap[it].orEmpty() },
            ).filter { it.path.lowercase(Locale.ROOT) !in quickPaths }
        }
    }

    val activateQuickOpenItem: (QuickOpenItem) -> Unit = { item ->
        recordSearchIfMeaningful()
        when (val k = item.kind) {
            is QuickOpenItem.Kind.Note -> onOpenNote(k.path)
            is QuickOpenItem.Kind.Folder -> {
                val dir = k.path.trimEnd('/')
                val readmePath = WorkspacePath.folderReadmePath(dir)
                val existing = index.entries.firstOrNull {
                    it.path.equals(readmePath, ignoreCase = true)
                }?.path
                if (existing != null) onOpenNote(existing) else if (canMutateHouseholdViews) onCreateNote(readmePath)
            }
            is QuickOpenItem.Kind.Create -> onCreateNote(k.path)
        }
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .imePadding()
            .testTag("search-quick-open-screen"),
    ) {
        // Search Header with icon-only Filter button, Sort/Layout menu, and Save action
        Surface(
            color = MaterialTheme.colorScheme.surface,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    if (launcher == null) {
                        IconButton(
                            onClick = onDismiss,
                            modifier = Modifier.testTag("search-close-button"),
                        ) {
                            Icon(Icons.Default.Close, contentDescription = "Close search")
                        }
                    }

                    OutlinedTextField(
                        value = queryField,
                        onValueChange = ::updateQuery,
                        placeholder = {
                            Text(when (launcher?.mode) {
                                LauncherMode.QUICK_OPEN -> "Find a title or path"
                                LauncherMode.SEARCH -> "Search note contents"
                                else -> "Jump to note, search text, or #tag…"
                            })
                        },
                        leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                        trailingIcon = if (query.isNotEmpty()) {
                            {
                                IconButton(
                                    onClick = { updateQuery(TextFieldValue()) },
                                    modifier = Modifier.testTag("search-clear-query"),
                                ) {
                                    Icon(Icons.Default.Close, contentDescription = "Clear search")
                                }
                            }
                        } else {
                            null
                        },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                        keyboardActions = KeyboardActions(
                            onSearch = {
                                recordSearchIfMeaningful()
                                if (isPureQuickOpenMode && quickOpenItems.isNotEmpty()) {
                                    activateQuickOpenItem(quickOpenItems.first())
                                }
                            },
                        ),
                        modifier = Modifier
                            .weight(1f)
                            .focusRequester(queryFocus)
                            .testTag("search-query-field"),
                    )

                    if (launcher?.mode != LauncherMode.QUICK_OPEN) {
                        IconButton(
                            onClick = {
                                editingRule = null
                                showFilterSheet = true
                            },
                            modifier = Modifier.testTag("search-filter-button"),
                        ) {
                            Icon(
                                imageVector = Icons.Default.FilterAlt,
                                contentDescription = "Filters",
                                tint = if (filterGroup.isEmpty) {
                                    MaterialTheme.colorScheme.onSurfaceVariant
                                } else {
                                    MaterialTheme.colorScheme.primary
                                },
                            )
                        }

                        ViewDisplayOptionsMenu(
                            sort = sort,
                            sortPropertyKeys = index.allPropertyKeys + pathMetadata.pluginPropertyKeys(),
                            onSortChange = { sort = it },
                            viewAs = viewAs,
                            onViewAsChange = { viewAs = it },
                            notesLayout = notesLayout,
                            onNotesLayoutChange = { notesLayout = it },
                            todoLayout = todoLayout,
                            onTodoLayoutChange = { todoLayout = it },
                            calendarLayout = calendarLayout,
                            onCalendarLayoutChange = { calendarLayout = it },
                            showMatchingCount = dummyShowCount,
                            onShowMatchingCountChange = { dummyShowCount = it },
                            showUnreadIndicator = dummyShowUnread,
                            onShowUnreadIndicatorChange = { dummyShowUnread = it },
                            showSidebarToggles = false,
                            modifier = Modifier.testTag("search-sort-layout-menu"),
                        )

                        if (hasActiveSearch && canMutateHouseholdViews) {
                            Button(
                                onClick = {
                                    recordSearchIfMeaningful()
                                    showSaveViewSheet = true
                                },
                                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                                modifier = Modifier.testTag("search-save-view-button"),
                            ) {
                                Text("Save")
                            }
                        }
                    }
                }

                if (launcher?.mode != LauncherMode.QUICK_OPEN && !filterGroup.isEmpty) {
                    ActiveFilterPillsBar(
                        filter = filterGroup,
                        roster = roster,
                        onFilterChange = { next ->
                            filterGroup = next
                            recordSearchIfMeaningful()
                        },
                        onTapRule = { rule ->
                            editingRule = rule
                            showFilterSheet = true
                        },
                    )
                }
            }
        }
        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

        // Body
        Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
            when {
                !hasActiveSearch -> {
                    QuickOpenIdleAndRecentBody(
                        recentSearches = storeEntries,
                        quickOpenItems = quickOpenItems,
                        onRestoreRecent = { entry ->
                            updateQuery(TextFieldValue(entry.query, TextRange(entry.query.length)))
                            if (launcher != null) launcher.mode = LauncherMode.SEARCH
                            filterGroup = entry.filter
                            sort = entry.sort
                            viewAs = entry.viewAs
                            notesLayout = entry.notesLayout
                            todoLayout = entry.todoLayout
                            calendarLayout = entry.calendarLayout
                        },
                        onDeleteRecent = deleteRecent,
                        onClearRecent = clearRecent,
                        onActivateQuickItem = activateQuickOpenItem,
                        readIconAsset = readIconAsset,
                        onTogglePin = onTogglePin,
                        onAssignPathShortcut = onAssignPathShortcut,
                    )
                }

                isPureQuickOpenMode -> {
                    QuickOpenAndTextResultsBody(
                        quickOpenItems = quickOpenItems,
                        fullTextMatches = fullTextFallbackEntries,
                        onActivateQuickItem = activateQuickOpenItem,
                        readIconAsset = readIconAsset,
                        onTogglePin = onTogglePin,
                        onAssignPathShortcut = onAssignPathShortcut,
                        onOpenFullTextEntry = { entry ->
                            recordSearchIfMeaningful()
                            onOpenNote(entry.path)
                        },
                    )
                }

                else -> {
                    when (viewAs) {
                        ViewPresentation.TODOS -> {
                            TodosScreen(
                                index = index,
                                notesMap = notesMap,
                                roster = roster,
                                scope = activeScope,
                                todoLayout = todoLayout,
                                sortOverride = sort,
                                sortContext = evalContext.itemSortContext,
                                allowedItemIds = resolved.allowedTodoItemIds,
                                nonMatchingItemIds = resolved.nonMatchingTodoItemIds,
                                nonMatchingGroupPaths = resolved.nonMatchingTodoGroupPaths,
                                embeddedInView = true,
                                searchQueryOverride = query,
                                onOpenPage = { path ->
                                    recordSearchIfMeaningful()
                                    onOpenNote(path)
                                },
                                onSaveNote = onSaveNote,
                            )
                        }

                        ViewPresentation.CALENDAR -> {
                            CalendarScreen(
                                items = resolved.calendarItems,
                                nonMatchingItemIds = resolved.nonMatchingCalendarItemIds,
                                hasFilters = true,
                                layout = calendarLayout,
                                onLayoutChange = { calendarLayout = it },
                                viewTitle = "Search Results",
                                groupId = groupId,
                                embeddedInView = true,
                                onOpenPage = { path ->
                                    recordSearchIfMeaningful()
                                    onOpenNote(path)
                                },
                            )
                        }

                        ViewPresentation.CONTACTS -> {
                            ContactsScreen(
                                index = index,
                                notesMap = notesMap,
                                roster = roster,
                                activeScope = activeScope,
                                overrideContacts = resolved.entries,
                                nonMatchingPaths = resolved.nonMatchingEntryPaths,
                                embeddedInView = true,
                                searchQueryOverride = query,
                                onOpenContact = { path ->
                                    recordSearchIfMeaningful()
                                    onOpenNote(path)
                                },
                                onCreateContactNote = onSaveNote,
                            )
                        }

                        ViewPresentation.NOTES, ViewPresentation.KANBAN -> {
                            NotesViewContent(
                                entries = resolved.entries,
                                nonMatchingPaths = resolved.nonMatchingEntryPaths,
                                layout = notesLayout,
                                onOpenPage = { path ->
                                    recordSearchIfMeaningful()
                                    onOpenNote(path)
                                },
                            )
                        }
                    }
                }
            }
        }
    }

    if (showFilterSheet) {
        ViewFilterEditorSheet(
            filter = filterGroup,
            index = index,
            roster = roster,
            sidebarNodes = sidebarNodes,
            initialEditingRule = editingRule,
            onFilterChange = { next ->
                filterGroup = next
                recordSearchIfMeaningful()
            },
            onDismiss = {
                editingRule = null
                showFilterSheet = false
            },
        )
    }

    if (showSaveViewSheet) {
        val defaultSummary = ViewRuleFormatter.englishSummary(filterGroup, query, roster)
            .ifBlank { viewAs.label }
        SaveViewSheet(
            initialTitle = defaultSummary,
            initialIcon = null,
            initialPinned = true,
            onConfirm = { title, icon, pinToSidebar, showCount, showUnread ->
                val finalFilter = composeScopedFilterGroup(
                    filterGroup = filterGroup,
                    activeScope = activeScope,
                    includingTextQuery = query,
                )
                val newView = WorkspaceView(
                    title = title,
                    icon = icon,
                    isPinned = pinToSidebar,
                    filter = finalFilter,
                    sort = sort,
                    viewAs = viewAs,
                    notesLayout = notesLayout,
                    todoLayout = todoLayout,
                    calendarLayout = calendarLayout,
                    showMatchingCount = showCount,
                    showUnreadIndicator = showUnread,
                )
                onSaveView(newView)
                showSaveViewSheet = false
            },
            onDismiss = { showSaveViewSheet = false },
        )
    }
}

@Composable
private fun QuickOpenIdleAndRecentBody(
    recentSearches: List<RecentSearchEntry>,
    quickOpenItems: List<QuickOpenItem>,
    onRestoreRecent: (RecentSearchEntry) -> Unit,
    onDeleteRecent: (String) -> Unit,
    onClearRecent: () -> Unit,
    onActivateQuickItem: (QuickOpenItem) -> Unit,
    readIconAsset: (String) -> ByteArray?,
    onTogglePin: ((path: String, pinned: Boolean) -> Unit)?,
    onAssignPathShortcut: ((path: String, title: String) -> Unit)?,
) {
    if (recentSearches.isEmpty() && quickOpenItems.isEmpty()) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(32.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = "Type a note title, path, #tag, or open Filters",
                style = MaterialTheme.typography.bodyLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        return
    }

    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .testTag("search-idle-list"),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (recentSearches.isNotEmpty()) {
            item(key = "recent-header") {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = "Recent Searches",
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    TextButton(
                        onClick = onClearRecent,
                        modifier = Modifier.testTag("recent-searches-clear"),
                    ) {
                        Text("Clear")
                    }
                }
            }
            items(
                items = recentSearches,
                key = { "recent-${it.id}" },
            ) { entry ->
                Card(
                    onClick = { onRestoreRecent(entry) },
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("recent-search-item-${entry.id}"),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Default.History,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.size(18.dp),
                        )
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = entry.summary,
                                style = MaterialTheme.typography.bodyMedium,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            if (entry.viewAs != ViewPresentation.NOTES) {
                                Text(
                                    text = entry.viewAs.label,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                        IconButton(
                            onClick = { onDeleteRecent(entry.id) },
                            modifier = Modifier
                                .size(32.dp)
                                .testTag("recent-search-delete-${entry.id}"),
                        ) {
                            Icon(
                                imageVector = Icons.Default.DeleteOutline,
                                contentDescription = "Remove recent search",
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
            }
            item(key = "recent-spacer") {
                Spacer(modifier = Modifier.height(6.dp))
            }
        }

        if (quickOpenItems.isNotEmpty()) {
            item(key = "quick-jump-header") {
                Text(
                    text = "Quick Open",
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            items(
                items = quickOpenItems,
                key = { "qo-idle-${it.id}" },
            ) { item ->
                QuickOpenResultRow(
                    item = item,
                    onClick = { onActivateQuickItem(item) },
                    onTogglePin = onTogglePin,
                    onAssignPathShortcut = onAssignPathShortcut,
                    readIconAsset = readIconAsset,
                )
            }
        }
    }
}

@Composable
private fun QuickOpenAndTextResultsBody(
    quickOpenItems: List<QuickOpenItem>,
    fullTextMatches: List<WorkspaceEntrySummary>,
    onActivateQuickItem: (QuickOpenItem) -> Unit,
    readIconAsset: (String) -> ByteArray?,
    onTogglePin: ((path: String, pinned: Boolean) -> Unit)?,
    onAssignPathShortcut: ((path: String, title: String) -> Unit)?,
    onOpenFullTextEntry: (WorkspaceEntrySummary) -> Unit,
) {
    if (quickOpenItems.isEmpty() && fullTextMatches.isEmpty()) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(32.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = "No matching notes",
                style = MaterialTheme.typography.titleMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.testTag("search-no-results"),
            )
        }
        return
    }

    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .testTag("search-results-list"),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (quickOpenItems.isNotEmpty()) {
            item(key = "qo-header") {
                Text(
                    text = "Quick Open",
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            items(
                items = quickOpenItems,
                key = { "qo-${it.id}" },
            ) { item ->
                QuickOpenResultRow(
                    item = item,
                    onClick = { onActivateQuickItem(item) },
                    onTogglePin = onTogglePin,
                    onAssignPathShortcut = onAssignPathShortcut,
                    readIconAsset = readIconAsset,
                )
            }
        }

        if (fullTextMatches.isNotEmpty()) {
            item(key = "fulltext-header") {
                Text(
                    text = "Content & Property Matches",
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(top = 6.dp),
                )
            }
            items(
                items = fullTextMatches,
                key = { "ft-${it.path}" },
            ) { entry ->
                Card(
                    onClick = { onOpenFullTextEntry(entry) },
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("search-fulltext-row-${entry.path}"),
                ) {
                    Column(
                        modifier = Modifier.padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        Text(
                            text = if (entry.icon != null) "${entry.icon} ${entry.title}" else entry.title,
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        val preview = entry.shortDescription ?: entry.preview
                        if (!preview.isNullOrBlank()) {
                            Text(
                                text = preview,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        Text(
                            text = QuickOpenPathFormatting.stripMarkdownExtension(entry.path),
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun QuickOpenResultRow(
    item: QuickOpenItem,
    onClick: () -> Unit,
    onTogglePin: ((path: String, pinned: Boolean) -> Unit)?,
    onAssignPathShortcut: ((path: String, title: String) -> Unit)?,
    readIconAsset: (String) -> ByteArray?,
) {
    val highlightColor = MaterialTheme.colorScheme.onSurface
    val secondaryColor = MaterialTheme.colorScheme.onSurfaceVariant

    val testTagStr = when (val k = item.kind) {
        is QuickOpenItem.Kind.Note -> "quick-open-note-${k.path}"
        is QuickOpenItem.Kind.Folder -> "quick-open-folder-${k.path}"
        is QuickOpenItem.Kind.Create -> "quick-open-create-row"
    }

    Surface(
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        shape = RoundedCornerShape(10.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .clickable(onClick = onClick)
            .testTag(testTagStr),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            val noteKind = item.kind as? QuickOpenItem.Kind.Note
            val showFolder = item.isFolder || noteKind?.path?.let(WorkspacePath::isReadme) == true
            val fallback = when {
                item.kind is QuickOpenItem.Kind.Create -> Icons.Default.AddCircleOutline
                showFolder -> Icons.Default.Folder
                else -> Icons.Default.Description
            }
            QuickOpenItemIcon(noteKind?.icon, readIconAsset, 20.dp, fallback)

            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                val title = if (item.kind is QuickOpenItem.Kind.Create) {
                    "Create \"${item.displayTitle}\""
                } else {
                    item.displayTitle
                }
                Text(
                    text = highlightedTitle(title, item.matchedTitleIndices),
                    style = MaterialTheme.typography.titleSmall,
                    color = highlightColor,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (item.breadcrumbs.isNotEmpty()) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        item.breadcrumbs.forEachIndexed { index, crumb ->
                            if (index > 0) {
                                Text(
                                    text = "›",
                                    color = secondaryColor,
                                    style = MaterialTheme.typography.labelSmall,
                                    modifier = Modifier.clearAndSetSemantics { },
                                )
                            }
                            QuickOpenItemIcon(crumb.icon, readIconAsset, 12.dp)
                            Text(
                                text = crumb.title,
                                color = secondaryColor,
                                style = MaterialTheme.typography.labelSmall,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f, fill = false),
                            )
                        }
                    }
                }
            }

            if (noteKind != null && onAssignPathShortcut != null) {
                IconButton(onClick = { onAssignPathShortcut(noteKind.path, item.displayTitle) }) {
                    Icon(Icons.Default.Keyboard, contentDescription = "Assign shortcut to ${item.displayTitle}")
                }
            }

            if (noteKind != null && onTogglePin != null) {
                IconButton(
                    onClick = { onTogglePin(noteKind.path, !noteKind.isPinned) },
                    modifier = Modifier.size(32.dp),
                ) {
                    Icon(
                        imageVector = Icons.Default.PushPin,
                        contentDescription = if (noteKind.isPinned) "Unpin" else "Pin",
                        tint = if (noteKind.isPinned) highlightColor else secondaryColor.copy(alpha = 0.5f),
                        modifier = Modifier.size(16.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun QuickOpenItemIcon(
    icon: QuickOpenIcon?,
    readIconAsset: (String) -> ByteArray?,
    size: Dp,
    fallback: ImageVector? = null,
) {
    val resolveEmbedAsset = LocalResolveEmbedAsset.current
    val isImage = icon?.value?.let(WorkspaceMedia::isImagePath) == true
    val assetPath = if (icon != null) WorkspaceMedia.resolveIconAsset(icon.value, icon.sourcePath, resolveEmbedAsset) else null
    val bytes = remember(assetPath, readIconAsset) { assetPath?.let(readIconAsset) }
    when {
        bytes != null -> AsyncImage(
            model = bytes,
            contentDescription = null,
            modifier = Modifier.size(size).clip(RoundedCornerShape(3.dp)),
        )
        icon != null && !isImage -> Text(
            text = icon.value,
            style = if (size >= 20.dp) MaterialTheme.typography.titleSmall else MaterialTheme.typography.labelSmall,
            modifier = Modifier.clearAndSetSemantics { },
        )
        fallback != null -> Icon(
            imageVector = fallback,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(size),
        )
    }
}

private fun highlightedTitle(title: String, matchedIndices: Set<Int>): AnnotatedString {
    val builder = AnnotatedString.Builder(title)
    var index = 0
    while (index < title.length) {
        val start = index
        val selected = index in matchedIndices
        do {
            index += Character.charCount(title.codePointAt(index))
        } while (index < title.length && (index in matchedIndices) == selected)
        if (selected) {
            builder.addStyle(SpanStyle(fontWeight = FontWeight.Bold), start, index)
        }
    }
    return builder.toAnnotatedString()
}

private fun composeScopedFilterGroup(
    filterGroup: FilterGroup,
    activeScope: WorkspaceScope,
    includingTextQuery: String?,
): FilterGroup {
    val extra = mutableListOf<FilterNode>()
    if (!activeScope.isHome) {
        extra.add(
            FilterNode.Rule(
                FilterRule(
                    id = "__active_scope__",
                    field = FilterField.Path,
                    op = FilterOperator.STARTS_WITH,
                    value = FilterValue.Str(activeScope.companionDirectory),
                )
            )
        )
    }
    val trimmed = includingTextQuery?.trim().orEmpty()
    if (trimmed.isNotEmpty()) {
        extra.add(
            FilterNode.Rule(
                FilterRule(
                    field = FilterField.Text,
                    op = FilterOperator.CONTAINS,
                    value = FilterValue.Str(trimmed),
                )
            )
        )
    }
    if (extra.isEmpty()) return filterGroup
    return if (filterGroup.match == FilterMatchMode.ALL) {
        filterGroup.copy(children = filterGroup.children + extra)
    } else {
        FilterGroup(
            id = "__wrapped_search__",
            match = FilterMatchMode.ALL,
            children = listOf(FilterNode.Group(filterGroup)) + extra,
        )
    }
}

internal class LauncherSearchOptions(initialTags: Set<String>) {
    val filterGroup = mutableStateOf(
        if (initialTags.isEmpty()) FilterGroup() else FilterGroup(children = listOf(
            FilterNode.Rule(FilterRule(
                field = FilterField.Tags,
                op = FilterOperator.IN_LIST,
                value = FilterValue.StringList(initialTags.sorted()),
            )),
        )),
    )
    val sort = mutableStateOf(SortSpec.DEFAULT_RECENT)
    val viewAs = mutableStateOf(ViewPresentation.NOTES)
    val notesLayout = mutableStateOf(NotesViewLayout.LIST)
    val todoLayout = mutableStateOf(TodoViewLayout.NESTED)
    val calendarLayout = mutableStateOf(CalendarViewLayout.MONTH)
}

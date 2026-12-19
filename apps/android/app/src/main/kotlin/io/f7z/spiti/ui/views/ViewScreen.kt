package io.f7z.spiti.ui.views

import androidx.compose.foundation.BorderStroke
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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items as gridItems
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.filled.ViewColumn
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Contacts
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.FilterAlt
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.Mood
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Numbers
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Tag
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import io.f7z.spiti.SpitiApplication
import io.f7z.spiti.calendar.CalendarMirrorKey
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.WorkspaceHashtags
import io.f7z.spiti.domain.views.ArchiveFilterMode
import io.f7z.spiti.domain.views.CalendarViewLayout
import io.f7z.spiti.domain.views.DateFilterPreset
import io.f7z.spiti.domain.views.DateWindowDirection
import io.f7z.spiti.domain.views.RelativeDateDirection
import io.f7z.spiti.domain.views.RelativeDateUnit
import io.f7z.spiti.domain.views.KanbanBoard
import io.f7z.spiti.domain.views.KanbanBoardConfig
import io.f7z.spiti.domain.views.KanbanBoardResult
import io.f7z.spiti.domain.views.KanbanCreation
import io.f7z.spiti.domain.views.KanbanIdentity
import io.f7z.spiti.domain.views.FilterDateValue
import io.f7z.spiti.domain.views.FilterField
import io.f7z.spiti.domain.views.FilterGroup
import io.f7z.spiti.domain.views.FilterMatchMode
import io.f7z.spiti.domain.views.FilterNode
import io.f7z.spiti.domain.views.FilterOperator
import io.f7z.spiti.domain.views.FilterRule
import io.f7z.spiti.domain.views.FilterValue
import io.f7z.spiti.domain.workspace.NotePresenceSummary
import io.f7z.spiti.domain.views.NotesViewLayout
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.domain.views.ViewAssigneeToken
import io.f7z.spiti.domain.views.ViewDocument
import io.f7z.spiti.domain.views.ViewEvaluator
import io.f7z.spiti.domain.views.ViewPresentation
import io.f7z.spiti.domain.views.ViewResolution
import io.f7z.spiti.domain.views.ViewRuleFormatter
import io.f7z.spiti.domain.views.SortDirection
import io.f7z.spiti.domain.views.SortKey
import io.f7z.spiti.domain.views.SortSpec
import io.f7z.spiti.domain.workspace.PathMetadataStore
import io.f7z.spiti.domain.views.ViewStickyRetention
import io.f7z.spiti.domain.views.TodoViewLayout
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.domain.workspace.WorkspaceScope
import io.f7z.spiti.domain.workspace.WorkspaceSidebarNode
import io.f7z.spiti.ui.editor.NoteEmojiIconPickerDialog
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.Locale
import java.util.UUID
import kotlin.math.abs
import kotlinx.coroutines.launch

/**
 * Deterministic 18-slot hashtag palette matching iOS `HashtagColor.swift` and Opensidian.
 */
object HashtagPalette {
    private data class Slot(
        val hue: Float,
        val lightSat: Float,
        val lightLum: Float,
        val darkSat: Float,
        val darkLum: Float,
        val solidSat: Float,
        val solidLum: Float,
    )

    private val slots = listOf(
        Slot(350f, 74f, 38f, 78f, 76f, 68f, 42f),
        Slot(10f, 74f, 36f, 78f, 74f, 68f, 41f),
        Slot(24f, 74f, 34f, 78f, 72f, 68f, 38f),
        Slot(36f, 74f, 31f, 78f, 70f, 68f, 35f),
        Slot(48f, 74f, 28f, 78f, 68f, 68f, 32f),
        Slot(78f, 74f, 25f, 78f, 68f, 68f, 29f),
        Slot(122f, 74f, 26f, 78f, 69f, 68f, 30f),
        Slot(150f, 74f, 27f, 78f, 68f, 68f, 30f),
        Slot(172f, 74f, 25f, 78f, 68f, 68f, 29f),
        Slot(192f, 74f, 28f, 78f, 70f, 68f, 32f),
        Slot(208f, 74f, 32f, 78f, 72f, 68f, 36f),
        Slot(224f, 74f, 38f, 78f, 75f, 68f, 44f),
        Slot(244f, 74f, 42f, 78f, 78f, 68f, 48f),
        Slot(264f, 74f, 42f, 78f, 78f, 68f, 47f),
        Slot(284f, 74f, 39f, 78f, 76f, 68f, 44f),
        Slot(308f, 74f, 36f, 78f, 75f, 68f, 41f),
        Slot(330f, 74f, 38f, 78f, 76f, 68f, 42f),
        Slot(214f, 28f, 33f, 32f, 74f, 28f, 38f),
    )

    fun normalize(raw: String): String = raw.trim().removePrefix("#").trim().lowercase(Locale.ROOT)

    fun slotIndex(raw: String): Int {
        val norm = normalize(raw)
        if (norm.isEmpty()) return 0
        var h = 0x811c9dc5u
        for (ch in norm) {
            h = (h xor ch.code.toUInt()) * 0x01000193u
        }
        h = h xor (h shr 16)
        h *= 0x85ebca6bu
        h = h xor (h shr 13)
        h *= 0xc2b2ae35u
        h = h xor (h shr 16)
        return (h % slots.size.toUInt()).toInt()
    }

    fun colorFor(tag: String, darkTheme: Boolean): Color {
        val spec = slots[slotIndex(tag)]
        return if (darkTheme) {
            hslToColor(spec.hue, spec.darkSat, spec.darkLum)
        } else {
            hslToColor(spec.hue, spec.lightSat, spec.lightLum)
        }
    }

    fun solidColor(tag: String): Color {
        val spec = slots[slotIndex(tag)]
        return hslToColor(spec.hue, spec.solidSat, spec.solidLum)
    }

    fun annotatedText(text: String, darkTheme: Boolean): AnnotatedString {
        val spans = WorkspaceHashtags.spans(text)
        if (spans.isEmpty()) return AnnotatedString(text)
        val builder = AnnotatedString.Builder(text)
        for (span in spans) {
            builder.addStyle(
                style = SpanStyle(
                    color = colorFor(span.tag, darkTheme),
                    fontWeight = FontWeight.Medium,
                ),
                start = span.range.start,
                end = span.range.endExclusive,
            )
        }
        return builder.toAnnotatedString()
    }

    private fun hslToColor(h: Float, sPct: Float, lPct: Float): Color {
        val s = sPct / 100f
        val l = lPct / 100f
        val c = (1f - abs(2f * l - 1f)) * s
        val hp = (h % 360f) / 60f
        val x = c * (1f - abs((hp % 2f) - 1f))
        val (r1, g1, b1) = when {
            hp < 1f -> Triple(c, x, 0f)
            hp < 2f -> Triple(x, c, 0f)
            hp < 3f -> Triple(0f, c, x)
            hp < 4f -> Triple(0f, x, c)
            hp < 5f -> Triple(x, 0f, c)
            else -> Triple(c, 0f, x)
        }
        val m = l - c / 2f
        return Color(
            red = (r1 + m).coerceIn(0f, 1f),
            green = (g1 + m).coerceIn(0f, 1f),
            blue = (b1 + m).coerceIn(0f, 1f),
            alpha = 1f,
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun BrokenViewContent(
    resolution: ViewResolution?,
    candidates: List<WorkspaceView>,
    canRepair: Boolean,
    onReplaceBase: (String?) -> Unit,
    modifier: Modifier = Modifier,
) {
    val title: String
    val description: String
    when (resolution) {
        is ViewResolution.UnresolvedBase -> {
            title = "Base View Not Found"
            description = "This view extends “${resolution.missingPath}”, which no longer exists."
        }
        is ViewResolution.ChainedExtensionNotAllowed -> {
            title = "Nested View Extension"
            description = "“${resolution.basePath}” already extends another view. Only one level of extension is supported."
        }
        else -> {
            title = "View Removed"
            description = "This view is no longer available."
        }
    }
    Column(
        modifier = modifier.fillMaxSize().padding(24.dp).testTag("view-unavailable"),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(title, style = MaterialTheme.typography.titleLarge)
        Text(description, modifier = Modifier.padding(vertical = 12.dp))
        if (canRepair && resolution != null) {
            if (candidates.isNotEmpty()) {
                var choosingBase by remember { mutableStateOf(false) }
                Box {
                    FilledTonalButton(onClick = { choosingBase = true }) { Text("Choose Base View") }
                    DropdownMenu(expanded = choosingBase, onDismissRequest = { choosingBase = false }) {
                        for (candidate in candidates) {
                            DropdownMenuItem(
                                text = { Text(candidate.title) },
                                onClick = {
                                    choosingBase = false
                                    onReplaceBase(candidate.id)
                                },
                            )
                        }
                    }
                }
            }
            TextButton(onClick = { onReplaceBase(null) }) { Text("Detach from Base View") }
        }
    }
}

@Composable
private fun ViewSaveStatus(conflict: Boolean, error: String?, reload: () -> Unit) {
    if (conflict) {
        Column {
            Text("This view changed. Your draft is still open.", color = MaterialTheme.colorScheme.error)
            TextButton(onClick = reload) { Text("Discard draft and reload") }
        }
    } else if (error != null) {
        Text(error, color = MaterialTheme.colorScheme.error)
    }
}

@Composable
internal fun ViewScreen(
    view: WorkspaceView,
    index: WorkspaceIndex,
    notesMap: Map<String, String>,
    roster: HouseholdRoster? = null,
    unseenPaths: Set<String> = emptySet(),
    groupPresenceByPath: Map<String, NotePresenceSummary> = emptyMap(),
    pathMetadata: PathMetadataStore = PathMetadataStore(),
    sidebarNodes: List<WorkspaceSidebarNode> = emptyList(),
    activeScope: WorkspaceScope = WorkspaceScope.home,
    groupId: String? = null,
    canMutateHouseholdViews: Boolean = true,
    isReadOnly: Boolean = false,
    onSaveView: suspend (draft: WorkspaceView, baseline: WorkspaceView, expectedSource: String?) -> String?,
    sourceMarkdown: String? = null,
    onDeleteView: ((WorkspaceView) -> Unit)? = null,
    onOpenPage: (String) -> Unit,
    onSaveNote: (path: String, markdown: String) -> Unit,
    onToggleChecklist: (suspend (path: String, source: String, line: Int) -> Int?)? = null,
    onCreateContactNote: (path: String, markdown: String) -> Unit = onSaveNote,
    onCreateCalendarNote: suspend (path: String, markdown: String) -> String? = { p, m -> onSaveNote(p, m); null },
    onOpenTagSearch: ((String) -> Unit)? = null,
    modifier: Modifier = Modifier,
    resolveForEvaluation: (WorkspaceView) -> ViewResolution = { ViewResolution.Resolved(it) },
    baseViewCandidates: List<WorkspaceView> = emptyList(),
    canPin: Boolean = true,
    onMoveKanbanNote: (suspend (path: String, previousMarkdown: String, markdown: String) -> Boolean)? = null,
    sortFields: Map<SortKey, String> = buildSortFields(index.allPropertyKeys, emptyList()),
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val calendarMirror = (context.applicationContext as? SpitiApplication)?.deviceCalendarMirror
    val calendarMirrorKey = groupId?.let { CalendarMirrorKey(it, view.id) }
    var showCalendarMirrorSettings by remember(calendarMirrorKey) { mutableStateOf(false) }

    var draftTitle by remember(groupId, view.id) { mutableStateOf(view.title) }
    var draftIcon by remember(groupId, view.id) { mutableStateOf(view.icon) }
    var draftFilter by remember(groupId, view.id) { mutableStateOf(view.filter) }
    var draftSort by remember(groupId, view.id) { mutableStateOf(view.sort) }
    var draftViewAs by remember(groupId, view.id) { mutableStateOf(view.viewAs) }
    var draftKanbanConfig by remember(groupId, view.id) { mutableStateOf(view.kanbanConfig) }
    var draftArchived by remember(groupId, view.id) { mutableStateOf(view.archived) }
    var draftExtendsPath by remember(groupId, view.id) { mutableStateOf(view.extendsPath) }
    var draftPinned by remember(groupId, view.id) { mutableStateOf(view.isPinned) }
    var baseline by remember(groupId, view.id) { mutableStateOf(view) }
    var baselineSource by remember(groupId, view.id) { mutableStateOf(sourceMarkdown) }
    var saving by remember(groupId, view.id) { mutableStateOf(false) }
    var saveError by remember(groupId, view.id) { mutableStateOf<String?>(null) }
    var showKanbanColumns by remember(groupId, view.id) { mutableStateOf(false) }
    var kanbanMessage by remember(groupId, view.id) { mutableStateOf<String?>(null) }
    var draftNotesLayout by remember(groupId, view.id) { mutableStateOf(view.notesLayout) }
    var draftTodoLayout by remember(groupId, view.id) { mutableStateOf(view.todoLayout) }
    var draftCalendarLayout by remember(groupId, view.id) { mutableStateOf(view.calendarLayout) }
    var draftShowCount by remember(groupId, view.id) { mutableStateOf(view.showMatchingCount) }
    var draftShowUnread by remember(groupId, view.id) { mutableStateOf(view.showUnreadIndicator) }

    var inlineSearchQuery by remember(groupId, view.id) { mutableStateOf("") }
    var showFilterSheet by remember { mutableStateOf(false) }
    var activeEditingRule by remember { mutableStateOf<FilterRule?>(null) }
    var showMetadataSheet by remember { mutableStateOf(false) }
    var showIconPicker by remember { mutableStateOf(false) }
    var showRenameDialog by remember { mutableStateOf(false) }
    var renameInput by remember(groupId, view.id) { mutableStateOf(view.title) }
    var showFilterPills by remember(groupId, view.id) { mutableStateOf(false) }

    var editedOptions by remember(groupId, view.id) { mutableStateOf(emptySet<ViewDocument.Option>()) }

    fun authoredOptions(): Set<ViewDocument.Option>? = baseline.authoredOptions?.plus(editedOptions)

    val stickyRetention = remember(groupId, view.id) { ViewStickyRetention() }

    val liveDraftView = remember(
        baseline,
        draftExtendsPath,
        draftPinned,
        draftTitle,
        draftIcon,
        draftFilter,
        draftArchived,
        draftSort,
        draftViewAs,
        draftKanbanConfig,
        draftNotesLayout,
        draftTodoLayout,
        draftCalendarLayout,
        draftShowCount,
        draftShowUnread,
        editedOptions,
    ) {
        baseline.copy(
            title = draftTitle.trim().ifEmpty { baseline.title },
            extendsPath = draftExtendsPath,
            isPinned = draftPinned,
            icon = draftIcon,
            filter = draftFilter,
            archived = draftArchived,
            sort = draftSort,
            viewAs = draftViewAs,
            kanbanConfig = draftKanbanConfig,
            notesLayout = draftNotesLayout,
            todoLayout = draftTodoLayout,
            calendarLayout = draftCalendarLayout,
            showMatchingCount = draftShowCount,
            showUnreadIndicator = draftShowUnread,
            authoredOptions = authoredOptions(),
        )
    }

    val isDirty = liveDraftView != baseline
    val hasConflict = isDirty && (view != baseline || sourceMarkdown != baselineSource)
    val canWrite = !isReadOnly && canMutateHouseholdViews

    fun loadLatest() {
        baseline = view
        baselineSource = sourceMarkdown
        draftTitle = view.title
        draftIcon = view.icon
        draftFilter = view.filter
        draftArchived = view.archived
        draftSort = view.sort
        draftViewAs = view.viewAs
        draftKanbanConfig = view.kanbanConfig
        draftNotesLayout = view.notesLayout
        draftTodoLayout = view.todoLayout
        draftCalendarLayout = view.calendarLayout
        draftShowCount = view.showMatchingCount
        draftShowUnread = view.showUnreadIndicator
        draftExtendsPath = view.extendsPath
        draftPinned = view.isPinned
        editedOptions = emptySet()
        saveError = null
    }

    val isEditingDetails = showRenameDialog || showIconPicker || showFilterSheet || showMetadataSheet || showKanbanColumns
    LaunchedEffect(view, sourceMarkdown, saving, isDirty, isEditingDetails) {
        if (!saving && !isDirty && !isEditingDetails && (view != baseline || sourceMarkdown != baselineSource)) {
            loadLatest()
        }
    }

    fun persist(draft: WorkspaceView) {
        if (!canWrite || saving || hasConflict) return
        val expected = baseline
        val expectedSource = baselineSource
        saving = true
        saveError = null
        scope.launch {
            try {
                saveError = onSaveView(draft, expected, expectedSource)
                if (saveError == null) baseline = draft
            } finally {
                saving = false
            }
        }
    }

    val resolution = resolveForEvaluation(liveDraftView)
    val effectiveView = resolution.resolvedView
    if (effectiveView == null) {
        Column(modifier.fillMaxSize()) {
            ViewSaveStatus(hasConflict && !saving, saveError, ::loadLatest)
            BrokenViewContent(
                resolution = resolution,
                candidates = baseViewCandidates,
                canRepair = canWrite && !saving && !hasConflict,
                onReplaceBase = { path ->
                    draftExtendsPath = path
                    persist(liveDraftView.copy(extendsPath = path))
                },
                modifier = Modifier.weight(1f),
            )
        }
        return
    }

    val kanbanIdentity = remember(roster) { KanbanIdentity.fromRoster(roster) }
    val boardConfig = effectiveView.effectiveKanbanConfig
    val kanbanIssues = remember(boardConfig, effectiveView.filter, kanbanIdentity) {
        boardConfig.columns.mapNotNull { column ->
            KanbanBoard.unreachableReason(column, effectiveView.filter, kanbanIdentity)?.let { column.id to it }
        }.toMap()
    }
    val updateBoardConfig: (KanbanBoardConfig) -> Unit = { config ->
        if (config != boardConfig) {
            draftKanbanConfig = config
            editedOptions = editedOptions + ViewDocument.Option.KANBAN_CONFIG
            if (!isDirty && effectiveView.viewAs == ViewPresentation.KANBAN) {
                persist(liveDraftView.copy(kanbanConfig = config, authoredOptions = authoredOptions()))
            }
        }
    }

    val evalContext = remember(index, notesMap, kanbanIdentity, unseenPaths, roster, groupPresenceByPath, pathMetadata) {
        ViewEvaluator.Context(
            index = index,
            textForPath = { notesMap[it].orEmpty() },
            currentMemberId = kanbanIdentity.memberId,
            unseenPaths = unseenPaths,
            currentMemberNames = kanbanIdentity.names,
            roster = roster,
            groupPresenceByPath = groupPresenceByPath,
            pathMetadata = pathMetadata,
        )
    }

    val evaluation = remember(effectiveView, inlineSearchQuery, evalContext) {
        ViewEvaluator.evaluate(
            view = effectiveView,
            extraSearchText = inlineSearchQuery,
            context = evalContext,
        )
    }

    val retentionKey = remember(view.id, effectiveView.filter, effectiveView.viewAs, inlineSearchQuery, boardConfig) {
        ViewStickyRetention.ResetKey(
            viewId = view.id,
            filter = effectiveView.filter,
            viewAs = effectiveView.viewAs,
            searchQuery = inlineSearchQuery,
            kanbanConfig = boardConfig.takeIf { liveDraftView.viewAs == ViewPresentation.KANBAN },
        )
    }

    LaunchedEffect(evaluation, retentionKey, index) {
        stickyRetention.sync(evaluation = evaluation, key = retentionKey, index = index)
    }
    DisposableEffect(view.id) {
        onDispose { stickyRetention.clear() }
    }

    val resolved = remember(evaluation, retentionKey, effectiveView, index, evalContext) {
        stickyRetention.resolved(
            evaluation = evaluation,
            key = retentionKey,
            view = effectiveView,
            index = index,
            sortContext = evalContext.itemSortContext,
        )
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .testTag("view-screen-${view.id}"),
    ) {
        // View header bar (title, icon, count/unread, filters, options, Save)
        Surface(
            color = MaterialTheme.colorScheme.surface,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    val emoji = liveDraftView.emojiIcon
                    Surface(
                        color = MaterialTheme.colorScheme.surfaceContainerLow,
                        shape = RoundedCornerShape(8.dp),
                        modifier = Modifier
                            .clip(RoundedCornerShape(8.dp))
                            .clickable(enabled = !isReadOnly) { showIconPicker = true }
                            .testTag("view-icon-button"),
                    ) {
                        Box(
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 6.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            if (emoji != null) {
                                Text(emoji, style = MaterialTheme.typography.titleMedium)
                            } else {
                                PresentationIcon(
                                    presentation = effectiveView.viewAs,
                                    tint = MaterialTheme.colorScheme.primary,
                                    modifier = Modifier.size(20.dp),
                                )
                            }
                        }
                    }

                    Column(
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(6.dp))
                            .clickable(enabled = !isReadOnly) {
                                renameInput = draftTitle
                                showRenameDialog = true
                            }
                            .testTag("view-title-button"),
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Text(
                                text = liveDraftView.title,
                                style = MaterialTheme.typography.titleLarge,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            if (effectiveView.showMatchingCount) {
                                Surface(
                                    color = MaterialTheme.colorScheme.secondaryContainer,
                                    shape = RoundedCornerShape(999.dp),
                                    modifier = Modifier.testTag("view-count-badge"),
                                ) {
                                    Text(
                                        text = evaluation.matchingCount.toString(),
                                        style = MaterialTheme.typography.labelMedium,
                                        color = MaterialTheme.colorScheme.onSecondaryContainer,
                                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
                                    )
                                }
                            }
                            if (effectiveView.showUnreadIndicator && evaluation.hasUnread) {
                                Box(
                                    modifier = Modifier
                                        .size(8.dp)
                                        .clip(CircleShape)
                                        .background(MaterialTheme.colorScheme.primary)
                                        .testTag("view-unread-dot"),
                                )
                            }
                        }
                        Text(
                            text = "Shared with group",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.testTag("view-scope-label"),
                        )
                    }

                    IconButton(
                        onClick = {
                            activeEditingRule = null
                            showFilterSheet = true
                        },
                        modifier = Modifier.testTag("view-filter-button"),
                    ) {
                        Icon(
                            imageVector = Icons.Default.FilterAlt,
                            contentDescription = "Filters",
                            tint = if (draftFilter.isEmpty) {
                                MaterialTheme.colorScheme.onSurfaceVariant
                            } else {
                                MaterialTheme.colorScheme.primary
                            },
                        )
                    }

                    ViewDisplayOptionsMenu(
                        sort = effectiveView.sort,
                        sortFields = sortFields,
                        onSortChange = {
                            draftSort = it
                            editedOptions = editedOptions + ViewDocument.Option.SORT
                        },
                        viewAs = effectiveView.viewAs,
                        onViewAsChange = {
                            draftViewAs = it
                            editedOptions = editedOptions + ViewDocument.Option.PRESENTATION
                        },
                        notesLayout = effectiveView.notesLayout,
                        onNotesLayoutChange = {
                            draftNotesLayout = it
                            editedOptions = editedOptions + ViewDocument.Option.NOTES_LAYOUT
                        },
                        todoLayout = effectiveView.todoLayout,
                        onTodoLayoutChange = {
                            draftTodoLayout = it
                            editedOptions = editedOptions + ViewDocument.Option.TODO_LAYOUT
                        },
                        calendarLayout = effectiveView.calendarLayout,
                        onCalendarLayoutChange = {
                            draftCalendarLayout = it
                            editedOptions = editedOptions + ViewDocument.Option.CALENDAR_LAYOUT
                        },
                        showMatchingCount = effectiveView.showMatchingCount,
                        onShowMatchingCountChange = {
                            draftShowCount = it
                            editedOptions = editedOptions + ViewDocument.Option.SHOW_COUNT
                        },
                        showUnreadIndicator = effectiveView.showUnreadIndicator,
                        onShowUnreadIndicatorChange = {
                            draftShowUnread = it
                            editedOptions = editedOptions + ViewDocument.Option.SHOW_UNREAD
                        },
                        showViewSettings = !isReadOnly,
                        kanbanAvailable = true,
                        onEditKanbanColumns = if (effectiveView.viewAs == ViewPresentation.KANBAN && canWrite) {
                            { showKanbanColumns = true }
                        } else null,
                        onOpenViewSettings = { showMetadataSheet = true },
                        onRename = {
                            renameInput = draftTitle
                            showRenameDialog = true
                        },
                        onEditIcon = { showIconPicker = true },
                        onManageCalendarMirror = if (effectiveView.viewAs == ViewPresentation.CALENDAR &&
                            calendarMirror != null && calendarMirrorKey != null
                        ) {
                            { showCalendarMirrorSettings = true }
                        } else null,
                        onExportIcs = if (effectiveView.viewAs == ViewPresentation.CALENDAR && resolved.calendarItems.isNotEmpty()) {
                            {
                                scope.launch {
                                    exportCalendarIcs(
                                        context = context,
                                        items = resolved.calendarItems,
                                        viewTitle = liveDraftView.title,
                                        groupId = groupId,
                                    )
                                }
                            }
                        } else {
                            null
                        },
                        onDeleteView = if (onDeleteView != null && !isReadOnly) {
                            { onDeleteView(view) }
                        } else {
                            null
                        },
                    )

                    if (isDirty && canWrite) {
                        Button(
                            onClick = { persist(liveDraftView) },
                            enabled = !saving && !hasConflict,
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                            modifier = Modifier.testTag("view-save-button"),
                        ) {
                            Text("Save")
                        }
                    }
                }

                ViewSaveStatus(hasConflict && !saving, saveError, ::loadLatest)

                // Inline filter search field
                OutlinedTextField(
                    value = inlineSearchQuery,
                    onValueChange = { inlineSearchQuery = it },
                    placeholder = { Text("Search ${liveDraftView.title.lowercase(Locale.ROOT)}…") },
                    leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                    trailingIcon = if (inlineSearchQuery.isNotEmpty()) {
                        {
                            IconButton(onClick = { inlineSearchQuery = "" }) {
                                Icon(Icons.Default.Close, contentDescription = "Clear search")
                            }
                        }
                    } else {
                        null
                    },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("view-search-field"),
                )

                if (!draftFilter.isEmpty && (showFilterPills || effectiveView.viewAs == ViewPresentation.NOTES)) {
                    ActiveFilterPillsBar(
                        filter = draftFilter,
                        roster = roster,
                        onFilterChange = { draftFilter = it },
                        onTapRule = { rule ->
                            activeEditingRule = rule
                            showFilterSheet = true
                        },
                    )
                }
            }
        }
        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

        Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
            when (effectiveView.viewAs) {
                ViewPresentation.TODOS -> {
                    val includeMatchedCompleted = remember(draftFilter) {
                        filterReferencesCompletedStatus(draftFilter)
                    }
                    TodosScreen(
                        index = index,
                        notesMap = notesMap,
                        roster = roster,
                        scope = activeScope,
                        todoLayout = effectiveView.todoLayout,
                        sortOverride = effectiveView.sort,
                        sortContext = evalContext.itemSortContext,
                        allowedItemIds = resolved.allowedTodoItemIds,
                        nonMatchingItemIds = resolved.nonMatchingTodoItemIds,
                        nonMatchingGroupPaths = resolved.nonMatchingTodoGroupPaths,
                        includeMatchedCompletedInSections = includeMatchedCompleted,
                        isReadOnly = isReadOnly,
                        embeddedInView = true,
                        searchQueryOverride = inlineSearchQuery,
                        onOpenPage = onOpenPage,
                        onSaveNote = onSaveNote,
                        onToggleChecklist = onToggleChecklist,
                    )
                }

                ViewPresentation.CALENDAR -> {
                    CalendarScreen(
                        items = resolved.calendarItems,
                        nonMatchingItemIds = resolved.nonMatchingCalendarItemIds,
                        hasFilters = !effectiveView.filter.isEmpty || inlineSearchQuery.isNotBlank(),
                        layout = effectiveView.calendarLayout,
                        onLayoutChange = {
                            draftCalendarLayout = it
                            editedOptions = editedOptions + ViewDocument.Option.CALENDAR_LAYOUT
                        },
                        viewTitle = liveDraftView.title,
                        groupId = groupId,
                        embeddedInView = true,
                        onOpenPage = onOpenPage,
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
                        isReadOnly = isReadOnly,
                        searchQueryOverride = inlineSearchQuery,
                        onOpenContact = onOpenPage,
                        onCreateContactNote = onCreateContactNote,
                    )
                }

                ViewPresentation.KANBAN -> {
                    KanbanScreen(
                        viewKey = "$groupId:${view.id}",
                        board = evaluation.kanbanBoard ?: KanbanBoardResult(emptyList()),
                        notesMap = notesMap,
                        issues = kanbanIssues,
                        readOnly = isReadOnly || onMoveKanbanNote == null,
                        onOpenPage = onOpenPage,
                        onMove = move@{ path, target ->
                            val save = onMoveKanbanNote ?: return@move
                            scope.launch {
                                kanbanMessage = applyKanbanCardMove(
                                    path, notesMap[path], target, boardConfig, kanbanIdentity, roster, save,
                                )
                            }
                        },
                        onSetFolded = { column, folded ->
                            updateBoardConfig(boardConfig.withColumnFolded(column.id, folded))
                        },
                        onCreate = { column, title, description ->
                            when (val card = KanbanBoard.create(
                                effectiveView, column, title, description, notesMap.keys, kanbanIdentity,
                            )) {
                                is KanbanCreation.Ready -> onCreateCalendarNote(card.path, card.markdown)
                                is KanbanCreation.Rejected -> card.reason
                            }
                        },
                        onEditColumns = { showKanbanColumns = true },
                        onEditFilters = { showFilterSheet = true },
                    )
                }

                ViewPresentation.NOTES -> {
                    NotesViewContent(
                        entries = resolved.entries,
                        nonMatchingPaths = resolved.nonMatchingEntryPaths,
                        layout = effectiveView.notesLayout,
                        onOpenPage = onOpenPage,
                        onOpenTag = onOpenTagSearch,
                    )
                }
            }
        }
    }

    if (showCalendarMirrorSettings && calendarMirror != null && calendarMirrorKey != null) {
        CalendarMirrorSettings(
            mirror = calendarMirror,
            key = calendarMirrorKey,
            onDismiss = { showCalendarMirrorSettings = false },
        )
    }
    if (showKanbanColumns && canWrite) {
        KanbanColumnsDialog(
            initial = boardConfig,
            boardFilterCount = draftFilter.children.size,
            onEditBoardFilters = {
                showKanbanColumns = false
                showFilterSheet = true
            },
            onSave = { config ->
                updateBoardConfig(config)
                showKanbanColumns = false
            },
            onDismiss = { showKanbanColumns = false },
        )
    }
    kanbanMessage?.let { message ->
        AlertDialog(
            onDismissRequest = { kanbanMessage = null },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = { kanbanMessage = null }) { Text("Done") } },
        )
    }

    if (showFilterSheet) {
        ViewFilterEditorSheet(
            filter = draftFilter,
            archived = effectiveView.archived,
            onArchivedChange = {
                draftArchived = it
                editedOptions = editedOptions + ViewDocument.Option.ARCHIVED
            },
            index = index,
            roster = roster,
            sidebarNodes = sidebarNodes,
            initialEditingRule = activeEditingRule,
            onFilterChange = { next ->
                draftFilter = next
                if (!next.isEmpty) showFilterPills = true
            },
            onDismiss = {
                activeEditingRule = null
                showFilterSheet = false
            },
        )
    }

    if (showMetadataSheet) {
        SaveViewSheet(
            initialTitle = liveDraftView.title,
            initialIcon = draftIcon,
            initialPinned = draftPinned,
            initialShowCount = effectiveView.showMatchingCount,
            initialShowUnread = effectiveView.showUnreadIndicator,
            showPin = canPin,
            canSave = canWrite && !saving && !hasConflict,
            confirmLabel = "Apply",
            onConfirm = { title, icon, pinToSidebar, showCount, showUnread ->
                draftTitle = title
                draftIcon = icon
                if (showCount != effectiveView.showMatchingCount) {
                    draftShowCount = showCount
                    editedOptions = editedOptions + ViewDocument.Option.SHOW_COUNT
                }
                if (showUnread != effectiveView.showUnreadIndicator) {
                    draftShowUnread = showUnread
                    editedOptions = editedOptions + ViewDocument.Option.SHOW_UNREAD
                }
                draftPinned = pinToSidebar
                persist(
                    liveDraftView.copy(
                        title = title,
                        icon = icon,
                        isPinned = pinToSidebar,
                        showMatchingCount = draftShowCount,
                        showUnreadIndicator = draftShowUnread,
                        authoredOptions = authoredOptions(),
                    )
                )
                showMetadataSheet = false
            },
            onDismiss = { showMetadataSheet = false },
        )
    }

    if (showIconPicker) {
        NoteEmojiIconPickerDialog(
            currentIcon = liveDraftView.emojiIcon,
            onSelectIcon = { chosen ->
                draftIcon = chosen
                showIconPicker = false
            },
            onDismiss = { showIconPicker = false },
        )
    }

    if (showRenameDialog) {
        AlertDialog(
            onDismissRequest = { showRenameDialog = false },
            title = { Text("Rename View") },
            text = {
                OutlinedTextField(
                    value = renameInput,
                    onValueChange = { renameInput = it },
                    label = { Text("View Name") },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("view-rename-input"),
                )
            },
            confirmButton = {
                TextButton(
                    enabled = renameInput.trim().isNotEmpty(),
                    onClick = {
                        draftTitle = renameInput.trim()
                        showRenameDialog = false
                    },
                ) {
                    Text("Done")
                }
            },
            dismissButton = {
                TextButton(onClick = { showRenameDialog = false }) {
                    Text("Cancel")
                }
            },
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun NotesViewContent(
    entries: List<WorkspaceEntrySummary>,
    nonMatchingPaths: Set<String> = emptySet(),
    layout: NotesViewLayout = NotesViewLayout.LIST,
    onOpenPage: (String) -> Unit,
    onOpenTag: ((String) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    if (entries.isEmpty()) {
        Box(
            modifier = modifier
                .fillMaxSize()
                .padding(32.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = "No matching notes",
                style = MaterialTheme.typography.titleMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.testTag("notes-view-empty"),
            )
        }
        return
    }

    if (layout == NotesViewLayout.CARDS) {
        LazyVerticalGrid(
            columns = GridCells.Adaptive(minSize = 240.dp),
            modifier = modifier
                .fillMaxSize()
                .testTag("notes-cards-grid"),
            contentPadding = PaddingValues(16.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            gridItems(items = entries, key = { "card-${it.path}" }) { entry ->
                val isNonMatching = entry.path.lowercase(Locale.ROOT) in nonMatchingPaths
                NoteViewCard(
                    entry = entry,
                    isNonMatching = isNonMatching,
                    onClick = { onOpenPage(entry.path) },
                    onOpenTag = onOpenTag,
                )
            }
        }
    } else {
        LazyColumn(
            modifier = modifier
                .fillMaxSize()
                .testTag("notes-list-view"),
            contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            items(items = entries, key = { "note-${it.path}" }) { entry ->
                val isNonMatching = entry.path.lowercase(Locale.ROOT) in nonMatchingPaths
                NoteViewCard(
                    entry = entry,
                    isNonMatching = isNonMatching,
                    onClick = { onOpenPage(entry.path) },
                    onOpenTag = onOpenTag,
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun NoteViewCard(
    entry: WorkspaceEntrySummary,
    isNonMatching: Boolean,
    onClick: () -> Unit,
    onOpenTag: ((String) -> Unit)?,
) {
    val dark = isSystemInDarkTheme()
    Card(
        onClick = onClick,
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        modifier = Modifier
            .fillMaxWidth()
            .alpha(if (isNonMatching) ViewStickyRetention.NON_MATCHING_OPACITY.toFloat() else 1f)
            .testTag("notes-entry-${entry.path}"),
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (entry.icon != null) {
                    Text(entry.icon!!, style = MaterialTheme.typography.titleMedium)
                }
                Text(
                    text = entry.title,
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (entry.isPinned) {
                    Icon(
                        imageVector = Icons.Default.PushPin,
                        contentDescription = "Pinned",
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size(14.dp),
                    )
                }
            }

            val preview = entry.shortDescription ?: entry.preview
            if (!preview.isNullOrBlank()) {
                Text(
                    text = preview,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            if (entry.tags.isNotEmpty()) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    entry.tags.take(4).forEach { tag ->
                        val color = HashtagPalette.colorFor(tag, dark)
                        Text(
                            text = "#$tag",
                            style = MaterialTheme.typography.labelSmall,
                            color = color,
                            fontWeight = FontWeight.Medium,
                            modifier = if (onOpenTag != null) {
                                Modifier.clickable { onOpenTag(tag) }
                            } else {
                                Modifier
                            },
                        )
                    }
                }
            }

            if (!entry.directoryLabel.isNullOrBlank()) {
                Text(
                    text = entry.directoryLabel!!,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@Composable
fun ViewDisplayOptionsMenu(
    sort: SortSpec,
    onSortChange: (SortSpec) -> Unit,
    viewAs: ViewPresentation,
    onViewAsChange: (ViewPresentation) -> Unit,
    notesLayout: NotesViewLayout,
    onNotesLayoutChange: (NotesViewLayout) -> Unit,
    todoLayout: TodoViewLayout,
    onTodoLayoutChange: (TodoViewLayout) -> Unit,
    calendarLayout: CalendarViewLayout,
    onCalendarLayoutChange: (CalendarViewLayout) -> Unit,
    showMatchingCount: Boolean,
    onShowMatchingCountChange: (Boolean) -> Unit,
    showUnreadIndicator: Boolean,
    onShowUnreadIndicatorChange: (Boolean) -> Unit,
    showSidebarToggles: Boolean = true,
    showViewSettings: Boolean = false,
    onOpenViewSettings: (() -> Unit)? = null,
    onRename: (() -> Unit)? = null,
    onEditIcon: (() -> Unit)? = null,
    onExportIcs: (() -> Unit)? = null,
    onDeleteView: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
    onEditKanbanColumns: (() -> Unit)? = null,
    kanbanAvailable: Boolean = false,
    onManageCalendarMirror: (() -> Unit)? = null,
    sortFields: Map<SortKey, String> = buildSortFields(emptyList(), emptyList()),
) {
    var expanded by remember { mutableStateOf(false) }
    var editingSort by remember { mutableStateOf(false) }
    if (editingSort) {
        SortDialog(
            sort = sort,
            fields = sortFields,
            onApply = { next -> onSortChange(next); editingSort = false },
            onDismiss = { editingSort = false },
        )
    }

    Box(modifier = modifier) {
        IconButton(
            onClick = { expanded = true },
            modifier = Modifier.testTag("view-options-menu-button"),
        ) {
            Icon(
                imageVector = Icons.Default.Tune,
                contentDescription = "View Options",
            )
        }

        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
        ) {
            Text(
                text = "View As",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
            )
            ViewPresentation.entries.filter { kanbanAvailable || it != ViewPresentation.KANBAN }.forEach { mode ->
                DropdownMenuItem(
                    text = { Text(mode.label) },
                    leadingIcon = { PresentationIcon(mode, modifier = Modifier.size(18.dp)) },
                    trailingIcon = {
                        if (viewAs == mode) Icon(Icons.Default.Check, contentDescription = null)
                    },
                    onClick = {
                        onViewAsChange(mode)
                        expanded = false
                    },
                )
            }

            if (onEditKanbanColumns != null) {
                DropdownMenuItem(
                    text = { Text("Edit columns") },
                    onClick = {
                        expanded = false
                        onEditKanbanColumns()
                    },
                    modifier = Modifier.testTag("kanban-edit-columns"),
                )
            }
            HorizontalDivider(modifier = Modifier.padding(vertical = 4.dp))
            Text(
                text = "Layout",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
            )
            when (viewAs) {
                ViewPresentation.NOTES -> NotesViewLayout.entries.forEach { opt ->
                    DropdownMenuItem(
                        text = { Text(opt.label) },
                        leadingIcon = {
                            Icon(
                                if (opt == NotesViewLayout.CARDS) Icons.Default.GridView else Icons.AutoMirrored.Filled.List,
                                contentDescription = null,
                            )
                        },
                        trailingIcon = {
                            if (notesLayout == opt) Icon(Icons.Default.Check, contentDescription = null)
                        },
                        onClick = {
                            onNotesLayoutChange(opt)
                            expanded = false
                        },
                    )
                }
                ViewPresentation.TODOS -> TodoViewLayout.entries.forEach { opt ->
                    DropdownMenuItem(
                        text = { Text(opt.label) },
                        trailingIcon = {
                            if (todoLayout == opt) Icon(Icons.Default.Check, contentDescription = null)
                        },
                        onClick = {
                            onTodoLayoutChange(opt)
                            expanded = false
                        },
                    )
                }
                ViewPresentation.CALENDAR -> CalendarViewLayout.entries.forEach { opt ->
                    DropdownMenuItem(
                        text = { Text(opt.label) },
                        trailingIcon = {
                            if (calendarLayout == opt) Icon(Icons.Default.Check, contentDescription = null)
                        },
                        onClick = {
                            onCalendarLayoutChange(opt)
                            expanded = false
                        },
                    )
                }
                ViewPresentation.CONTACTS, ViewPresentation.KANBAN -> {}
            }

            HorizontalDivider(modifier = Modifier.padding(vertical = 4.dp))
            Text(
                text = "Sort",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
            )
            SortSpec.STANDARD_KEYS.forEach { key ->
                val selected = sort.primary.key == key
                DropdownMenuItem(
                    text = { Text(key.label) },
                    trailingIcon = {
                        if (selected) {
                            Icon(
                                imageVector = if (sort.primary.direction == SortDirection.DESCENDING) {
                                    Icons.Default.ArrowDownward
                                } else {
                                    Icons.Default.ArrowUpward
                                },
                                contentDescription = sort.primary.direction.label,
                            )
                        }
                    },
                    onClick = {
                        onSortChange(sort.withPrimary(key))
                        expanded = false
                    },
                )
            }
            DropdownMenuItem(
                text = { Text("Custom Sort…") },
                onClick = {
                    expanded = false
                    editingSort = true
                },
                modifier = Modifier.testTag("custom-sort-menu-item"),
            )

            if (showSidebarToggles) {
                HorizontalDivider(modifier = Modifier.padding(vertical = 4.dp))
                DropdownMenuItem(
                    text = { Text("Show Count Badge") },
                    trailingIcon = {
                        Checkbox(checked = showMatchingCount, onCheckedChange = null)
                    },
                    onClick = {
                        onShowMatchingCountChange(!showMatchingCount)
                    },
                )
                DropdownMenuItem(
                    text = { Text("Show Unread Dot") },
                    trailingIcon = {
                        Checkbox(checked = showUnreadIndicator, onCheckedChange = null)
                    },
                    onClick = {
                        onShowUnreadIndicatorChange(!showUnreadIndicator)
                    },
                )
            }

            if (showViewSettings && onOpenViewSettings != null) {
                HorizontalDivider(modifier = Modifier.padding(vertical = 4.dp))
                DropdownMenuItem(
                    text = { Text("View Sharing & Options…") },
                    leadingIcon = { Icon(Icons.Default.Share, contentDescription = null) },
                    onClick = {
                        expanded = false
                        onOpenViewSettings()
                    },
                )
            }

            if (onRename != null) {
                DropdownMenuItem(
                    text = { Text("Rename View") },
                    leadingIcon = { Icon(Icons.Default.Edit, contentDescription = null) },
                    onClick = {
                        expanded = false
                        onRename()
                    },
                )
            }

            if (onEditIcon != null) {
                DropdownMenuItem(
                    text = { Text("Change View Icon") },
                    leadingIcon = { Icon(Icons.Default.Mood, contentDescription = null) },
                    onClick = {
                        expanded = false
                        onEditIcon()
                    },
                )
            }

            if (onManageCalendarMirror != null) {
                DropdownMenuItem(
                    text = { Text("Device calendar…") },
                    leadingIcon = { Icon(Icons.Default.CalendarMonth, contentDescription = null) },
                    modifier = Modifier.testTag("device-calendar-mirror-option"),
                    onClick = {
                        expanded = false
                        onManageCalendarMirror()
                    },
                )
            }

            if (onExportIcs != null) {
                DropdownMenuItem(
                    text = { Text("Export .ics…") },
                    leadingIcon = { Icon(Icons.Default.CalendarMonth, contentDescription = null) },
                    onClick = {
                        expanded = false
                        onExportIcs()
                    },
                )
            }

            if (onDeleteView != null) {
                HorizontalDivider(modifier = Modifier.padding(vertical = 4.dp))
                DropdownMenuItem(
                    text = { Text("Delete View", color = MaterialTheme.colorScheme.error) },
                    leadingIcon = {
                        Icon(Icons.Default.Delete, contentDescription = null, tint = MaterialTheme.colorScheme.error)
                    },
                    onClick = {
                        expanded = false
                        onDeleteView()
                    },
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ActiveFilterPillsBar(
    filter: FilterGroup,
    roster: HouseholdRoster?,
    onFilterChange: (FilterGroup) -> Unit,
    onTapRule: (FilterRule) -> Unit,
    modifier: Modifier = Modifier,
) {
    val rules = filter.children.mapNotNull { (it as? FilterNode.Rule)?.rule }
    if (rules.isEmpty()) return

    FlowRow(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        rules.forEachIndexed { idx, rule ->
            if (idx > 0) {
                TextButton(
                    onClick = {
                        val nextMatch = if (filter.match == FilterMatchMode.ALL) {
                            FilterMatchMode.ANY
                        } else {
                            FilterMatchMode.ALL
                        }
                        onFilterChange(filter.copy(match = nextMatch))
                    },
                    contentPadding = PaddingValues(horizontal = 6.dp, vertical = 2.dp),
                    modifier = Modifier.testTag("filter-connector-$idx"),
                ) {
                    Text(
                        text = if (filter.match == FilterMatchMode.ALL) "and" else "or",
                        style = MaterialTheme.typography.labelMedium,
                    )
                }
            }

            val phrase = ViewRuleFormatter.englishPhrase(rule, roster)
            val isNegated = rule.op == FilterOperator.NOT_EQUALS || rule.op == FilterOperator.NOT_IN_LIST

            Surface(
                color = if (isNegated) {
                    MaterialTheme.colorScheme.errorContainer
                } else {
                    MaterialTheme.colorScheme.secondaryContainer
                },
                shape = RoundedCornerShape(999.dp),
                modifier = Modifier
                    .clip(RoundedCornerShape(999.dp))
                    .clickable { onTapRule(rule) }
                    .testTag("filter-pill-${rule.id}"),
            ) {
                Row(
                    modifier = Modifier.padding(start = 10.dp, end = 6.dp, top = 5.dp, bottom = 5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(
                        text = phrase,
                        style = MaterialTheme.typography.labelMedium,
                        color = if (isNegated) {
                            MaterialTheme.colorScheme.onErrorContainer
                        } else {
                            MaterialTheme.colorScheme.onSecondaryContainer
                        },
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Icon(
                        imageVector = Icons.Default.Close,
                        contentDescription = "Remove $phrase",
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier
                            .size(16.dp)
                            .clickable {
                                val nextChildren = filter.children.filterNot {
                                    it is FilterNode.Rule && it.rule.id == rule.id
                                }
                                onFilterChange(filter.copy(children = nextChildren))
                            }
                            .testTag("filter-pill-remove-${rule.id}"),
                    )
                }
            }
        }
    }
}

private enum class FilterEditorCategory(
    val title: String,
    val field: FilterField,
) {
    TAGS("Tags", FilterField.Tags),
    ASSIGNED("Assigned to", FilterField.Assigned),
    MENTIONS("Mentions", FilterField.Mentions),
    STATUS("Todo status", FilterField.Status),
    TYPE("Type", FilterField.Type),
    PATH("Folder / Path", FilterField.Path),
    DUE("Due date", FilterField.Due),
    DATE("Calendar date", FilterField.Date),
    DATE_RANGE("Date range", FilterField.DateRange),
    CREATED("Created date", FilterField.CreatedAt),
    UPDATED("Updated date", FilterField.UpdatedAt),
    PRESENCE("Active presence", FilterField.Presence),
    LAST_PRESENCE("Last presence", FilterField.LastPresence),
    TEXT("Contains text", FilterField.Text),
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ViewFilterEditorSheet(
    filter: FilterGroup,
    archived: ArchiveFilterMode = ArchiveFilterMode.EXCLUDE,
    onArchivedChange: ((ArchiveFilterMode) -> Unit)? = null,
    index: WorkspaceIndex,
    roster: HouseholdRoster?,
    sidebarNodes: List<WorkspaceSidebarNode>,
    initialEditingRule: FilterRule? = null,
    onFilterChange: (FilterGroup) -> Unit,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var editingRule by remember { mutableStateOf(initialEditingRule) }
    var customPropKeyInput by remember { mutableStateOf("") }

    val updateOrInsertRule: (FilterRule) -> Unit = { updated ->
        val idx = filter.children.indexOfFirst { it is FilterNode.Rule && it.rule.id == updated.id }
        val nextChildren = if (idx >= 0) {
            filter.children.toMutableList().apply { set(idx, FilterNode.Rule(updated)) }
        } else {
            filter.children + FilterNode.Rule(updated)
        }
        onFilterChange(filter.copy(children = nextChildren))
        editingRule = updated
    }

    val removeRuleById: (String) -> Unit = { id ->
        val nextChildren = filter.children.filterNot { it is FilterNode.Rule && it.rule.id == id }
        onFilterChange(filter.copy(children = nextChildren))
        if (editingRule?.id == id) {
            editingRule = null
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
    ) {
        val currentRule = editingRule
        if (currentRule == null) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .imePadding()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 20.dp, vertical = 12.dp)
                    .testTag("view-filter-sheet"),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = "Filters",
                        style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.SemiBold,
                    )
                    if (!filter.isEmpty) {
                        TextButton(
                            onClick = { onFilterChange(filter.copy(children = emptyList())) },
                            modifier = Modifier.testTag("filter-clear-all-button"),
                        ) {
                            Text("Clear All")
                        }
                    }
                }

                if (onArchivedChange != null) {
                    Text("Archived", style = MaterialTheme.typography.labelLarge)
                    SingleChoiceSegmentedButtonRow(
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("filter-archived-mode-picker"),
                    ) {
                        ArchiveFilterMode.entries.forEachIndexed { idx, mode ->
                            SegmentedButton(
                                selected = archived == mode,
                                onClick = { onArchivedChange(mode) },
                                shape = SegmentedButtonDefaults.itemShape(idx, ArchiveFilterMode.entries.size),
                                modifier = Modifier.testTag("filter-archived-${mode.name.lowercase(Locale.ROOT)}"),
                            ) {
                                Text(
                                    when (mode) {
                                        ArchiveFilterMode.EXCLUDE -> "Hide"
                                        ArchiveFilterMode.INCLUDE -> "Include"
                                        ArchiveFilterMode.ONLY -> "Only"
                                    },
                                    maxLines = 1,
                                )
                            }
                        }
                    }
                }

                // ALL / ANY match mode toggle
                SingleChoiceSegmentedButtonRow(
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("filter-match-mode-picker"),
                ) {
                    FilterMatchMode.entries.forEachIndexed { i, mode ->
                        SegmentedButton(
                            selected = filter.match == mode,
                            onClick = { onFilterChange(filter.copy(match = mode)) },
                            shape = SegmentedButtonDefaults.itemShape(
                                index = i,
                                count = FilterMatchMode.entries.size,
                            ),
                            modifier = Modifier.testTag("filter-match-${mode.rawValue}"),
                        ) {
                            Text(if (mode == FilterMatchMode.ALL) "Match ALL (and)" else "Match ANY (or)")
                        }
                    }
                }

                val currentRules = filter.children.mapNotNull { (it as? FilterNode.Rule)?.rule }
                if (currentRules.isNotEmpty()) {
                    Text("Active Rules", style = MaterialTheme.typography.labelLarge)
                    currentRules.forEach { rule ->
                        val phrase = ViewRuleFormatter.englishPhrase(rule, roster)
                        Surface(
                            color = MaterialTheme.colorScheme.surfaceContainerLow,
                            shape = RoundedCornerShape(10.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(10.dp))
                                .clickable { editingRule = rule }
                                .testTag("filter-active-rule-${rule.id}"),
                        ) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 12.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Text(
                                    text = phrase,
                                    style = MaterialTheme.typography.bodyMedium,
                                    modifier = Modifier.weight(1f),
                                )
                                IconButton(
                                    onClick = { removeRuleById(rule.id) },
                                    modifier = Modifier.size(30.dp),
                                ) {
                                    Icon(Icons.Default.Close, contentDescription = "Remove rule")
                                }
                            }
                        }
                    }
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                }

                Text("Add Filter", style = MaterialTheme.typography.labelLarge)
                FilterEditorCategory.entries.forEach { cat ->
                    Surface(
                        color = MaterialTheme.colorScheme.surfaceContainerLow,
                        shape = RoundedCornerShape(10.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(10.dp))
                            .clickable {
                                val fresh = newDefaultRuleForField(cat.field)
                                editingRule = fresh
                            }
                            .testTag("filter-category-${cat.field.label.lowercase(Locale.ROOT)}"),
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 12.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Text(cat.title, style = MaterialTheme.typography.bodyMedium)
                            Icon(
                                imageVector = Icons.Default.ChevronRight,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }

                if (index.allPropertyKeys.isNotEmpty() || true) {
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    Text("Custom Properties", style = MaterialTheme.typography.labelLarge)
                    index.allPropertyKeys.forEach { propKey ->
                        Surface(
                            color = MaterialTheme.colorScheme.surfaceContainerLow,
                            shape = RoundedCornerShape(10.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(10.dp))
                                .clickable {
                                    editingRule = newDefaultRuleForField(FilterField.Property(propKey))
                                }
                                .testTag("filter-property-key-$propKey"),
                        ) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween,
                            ) {
                                Text(propKey, style = MaterialTheme.typography.bodyMedium)
                                Icon(
                                    imageVector = Icons.Default.ChevronRight,
                                    contentDescription = null,
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        OutlinedTextField(
                            value = customPropKeyInput,
                            onValueChange = { customPropKeyInput = it },
                            placeholder = { Text("Property key (e.g. status)") },
                            singleLine = true,
                            modifier = Modifier
                                .weight(1f)
                                .testTag("filter-custom-property-key-input"),
                        )
                        FilledTonalButton(
                            enabled = customPropKeyInput.trim().isNotEmpty(),
                            onClick = {
                                val key = customPropKeyInput.trim()
                                customPropKeyInput = ""
                                editingRule = newDefaultRuleForField(FilterField.Property(key))
                            },
                            modifier = Modifier.testTag("filter-custom-property-key-add"),
                        ) {
                            Text("Add")
                        }
                    }
                }

                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(top = 8.dp, bottom = 12.dp),
                    horizontalArrangement = Arrangement.End,
                ) {
                    Button(
                        onClick = onDismiss,
                        modifier = Modifier.testTag("filter-sheet-done"),
                    ) {
                        Text("Done")
                    }
                }
            }
        } else {
            FilterRuleCriterionEditor(
                rule = currentRule,
                index = index,
                roster = roster,
                sidebarNodes = sidebarNodes,
                isExisting = filter.children.any { it is FilterNode.Rule && it.rule.id == currentRule.id },
                onBack = { editingRule = null },
                onSaveRule = { updated ->
                    updateOrInsertRule(updated)
                },
                onDoneRule = { updated ->
                    updateOrInsertRule(updated)
                    editingRule = null
                },
                onRemoveRule = { removeRuleById(currentRule.id) },
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class, ExperimentalMaterial3Api::class)
@Composable
private fun FilterRuleCriterionEditor(
    rule: FilterRule,
    index: WorkspaceIndex,
    roster: HouseholdRoster?,
    sidebarNodes: List<WorkspaceSidebarNode>,
    isExisting: Boolean,
    onBack: () -> Unit,
    onSaveRule: (FilterRule) -> Unit,
    onDoneRule: (FilterRule) -> Unit,
    onRemoveRule: () -> Unit,
) {
    var draft by remember(rule.id) { mutableStateOf(rule) }
    var textInput by remember(rule.id) {
        mutableStateOf(
            when (val f = rule.field) {
                FilterField.Text, is FilterField.Property -> rule.value.stringValue
                else -> ""
            }
        )
    }
    var customDatePickerOpen by remember { mutableStateOf(false) }

    val applyChange: (FilterRule) -> Unit = { next ->
        draft = next
        if (isExisting) {
            onSaveRule(next)
        }
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .imePadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 12.dp)
            .testTag("filter-rule-editor"),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            IconButton(onClick = onBack) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back to filters")
            }
            Text(
                text = draft.field.label,
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f),
            )
            if (isExisting) {
                TextButton(onClick = onRemoveRule) {
                    Text("Remove", color = MaterialTheme.colorScheme.error)
                }
            }
        }

        // Operator selector
        Text("Condition", style = MaterialTheme.typography.labelLarge)
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            draft.field.allowedOperators.forEach { op ->
                FilterChip(
                    selected = draft.op == op,
                    onClick = {
                        val nextVal = if (!op.requiresValue) FilterValue.None else draft.value
                        applyChange(draft.copy(op = op, value = nextVal))
                    },
                    label = { Text(op.label) },
                    modifier = Modifier.testTag("filter-op-${op.rawValue}"),
                )
            }
        }

        if (draft.op.requiresValue) {
            when (val field = draft.field) {
                FilterField.Tags -> {
                    val selected = draft.value.listValue.map { HashtagPalette.normalize(it) }.toSet()
                    var customTag by remember { mutableStateOf("") }
                    Text("Select Tags", style = MaterialTheme.typography.labelLarge)
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        index.allTags.forEach { summary ->
                            val active = summary.tag in selected
                            FilterChip(
                                selected = active,
                                onClick = {
                                    val nextSet = if (active) selected - summary.tag else selected + summary.tag
                                    applyChange(draft.copy(value = FilterValue.StringList(nextSet.sorted())))
                                },
                                label = { Text("#${summary.tag} (${summary.count})") },
                                modifier = Modifier.testTag("filter-tag-option-${summary.tag}"),
                            )
                        }
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        OutlinedTextField(
                            value = customTag,
                            onValueChange = { customTag = it },
                            placeholder = { Text("Add custom #tag") },
                            singleLine = true,
                            modifier = Modifier.weight(1f),
                        )
                        FilledTonalButton(
                            enabled = HashtagPalette.normalize(customTag).isNotEmpty(),
                            onClick = {
                                val normalized = HashtagPalette.normalize(customTag)
                                customTag = ""
                                val nextSet = (selected + normalized).sorted()
                                applyChange(draft.copy(value = FilterValue.StringList(nextSet)))
                            },
                        ) {
                            Text("Add")
                        }
                    }
                }

                FilterField.Assigned, FilterField.Mentions -> {
                    val selectedTokens = draft.value.listValue.map { it.lowercase(Locale.ROOT) }.toSet()
                    val toggleToken: (String) -> Unit = { token ->
                        val lower = token.lowercase(Locale.ROOT)
                        val next = if (lower in selectedTokens) {
                            draft.value.listValue.filterNot { it.equals(token, ignoreCase = true) }
                        } else {
                            draft.value.listValue + token
                        }
                        applyChange(draft.copy(value = FilterValue.StringList(next)))
                    }
                    Text("Household Members", style = MaterialTheme.typography.labelLarge)
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        FilterChip(
                            selected = ViewAssigneeToken.CURRENT_USER in selectedTokens,
                            onClick = { toggleToken(ViewAssigneeToken.CURRENT_USER) },
                            label = { Text("Current user") },
                            modifier = Modifier.testTag("filter-assigned-current-user"),
                        )
                        if (draft.field == FilterField.Assigned) {
                            FilterChip(
                                selected = ViewAssigneeToken.UNASSIGNED in selectedTokens,
                                onClick = { toggleToken(ViewAssigneeToken.UNASSIGNED) },
                                label = { Text("Unassigned") },
                                modifier = Modifier.testTag("filter-assigned-unassigned"),
                            )
                        }
                        roster?.choices.orEmpty().forEach { member ->
                            val active = member.id.lowercase(Locale.ROOT) in selectedTokens
                            val isMe = member.id.equals(roster?.currentMemberId, ignoreCase = true)
                            FilterChip(
                                selected = active,
                                onClick = { toggleToken(member.id.lowercase(Locale.ROOT)) },
                                label = { Text(if (isMe) "${member.name} (Me)" else member.name) },
                                modifier = Modifier.testTag("filter-assigned-member-${member.id}"),
                            )
                        }
                    }
                }

                FilterField.Status -> {
                    val selected = draft.value.listValue.map { it.lowercase(Locale.ROOT) }.toSet()
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        listOf("open" to "Open", "done" to "Completed").forEach { (token, label) ->
                            FilterChip(
                                selected = token in selected,
                                onClick = {
                                    applyChange(
                                        draft.copy(
                                            op = if (draft.op == FilterOperator.NOT_EQUALS) FilterOperator.NOT_EQUALS else FilterOperator.EQUALS,
                                            value = FilterValue.Str(token),
                                        )
                                    )
                                },
                                label = { Text(label) },
                                modifier = Modifier.testTag("filter-status-$token"),
                            )
                        }
                    }
                }

                FilterField.Type -> {
                    val selected = draft.value.listValue.map { it.lowercase(Locale.ROOT) }.toSet()
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        listOf(
                            "note" to "Notes",
                            "todo" to "Todos",
                            "calendar" to "Calendar",
                            "contact" to "Contacts",
                        ).forEach { (token, label) ->
                            FilterChip(
                                selected = token in selected,
                                onClick = {
                                    val next = if (token in selected) {
                                        draft.value.listValue.filterNot { it.equals(token, ignoreCase = true) }
                                    } else {
                                        draft.value.listValue + token
                                    }
                                    applyChange(
                                        draft.copy(
                                            op = if (next.size > 1 && draft.op == FilterOperator.EQUALS) FilterOperator.IN_LIST else draft.op,
                                            value = FilterValue.StringList(next),
                                        )
                                    )
                                },
                                label = { Text(label) },
                                modifier = Modifier.testTag("filter-type-$token"),
                            )
                        }
                    }
                }

                FilterField.Path -> {
                    val selected = draft.value.listValue.toSet()
                    val depth = draft.value.maxPathDepth
                    fun applyPaths(paths: Collection<String>, maxDepth: Int? = depth) {
                        val sorted = paths.sorted()
                        val value = if (maxDepth == null || sorted.isEmpty()) FilterValue.StringList(sorted)
                        else FilterValue.BoundedPaths(sorted, maxDepth)
                        applyChange(draft.copy(value = value))
                    }
                    val folderPaths = remember(sidebarNodes) {
                        collectDirectoriesFromTree(sidebarNodes)
                    }
                    var pathPrefixInput by remember { mutableStateOf("") }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text("Folders", style = MaterialTheme.typography.labelLarge)
                        if (selected.isNotEmpty()) {
                            PathDepthOptions(depth) { applyPaths(selected, it) }
                        }
                    }
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        folderPaths.forEach { dir ->
                            val active = selected.any { it.equals(dir, ignoreCase = true) }
                            FilterChip(
                                selected = active,
                                onClick = {
                                    val next = if (active) {
                                        selected.filterNot { it.equals(dir, ignoreCase = true) }
                                    } else {
                                        (selected + dir).toList()
                                    }
                                    applyPaths(next)
                                },
                                label = { Text("/$dir") },
                            )
                        }
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        OutlinedTextField(
                            value = pathPrefixInput,
                            onValueChange = { pathPrefixInput = it },
                            placeholder = { Text("e.g. trips/2026") },
                            singleLine = true,
                            modifier = Modifier.weight(1f),
                        )
                        FilledTonalButton(
                            enabled = pathPrefixInput.trim('/').isNotEmpty(),
                            onClick = {
                                val cleaned = pathPrefixInput.trim('/')
                                pathPrefixInput = ""
                                applyPaths(selected + cleaned)
                            },
                        ) {
                            Text("Add")
                        }
                    }
                }

                FilterField.Presence -> {
                    Text(
                        text = if (draft.op == FilterOperator.IS_EMPTY) "Matches notes with no active viewers or agents." else "Matches notes with an active viewer or agent.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }

                FilterField.Due, FilterField.Date, FilterField.DateRange, FilterField.CreatedAt, FilterField.UpdatedAt, FilterField.LastPresence -> {
                    val currentDateVal = (draft.value as? FilterValue.DateVal)?.value
                    Text("Date Presets", style = MaterialTheme.typography.labelLarge)
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        DateFilterPreset.entries
                            .filterNot { it == DateFilterPreset.PAST_7_DAYS || it == DateFilterPreset.NEXT_7_DAYS }
                            .forEach { preset ->
                                val isSelected = (currentDateVal as? FilterDateValue.Preset)?.preset == preset
                                FilterChip(
                                    selected = isSelected,
                                    onClick = {
                                        applyChange(
                                            draft.copy(
                                                op = FilterOperator.EQUALS,
                                                value = FilterValue.DateVal(FilterDateValue.Preset(preset)),
                                            )
                                        )
                                    },
                                    label = { Text(preset.label) },
                                    modifier = Modifier.testTag("filter-date-preset-${preset.rawValue}"),
                                )
                            }
                    }

                    val currentWindow = currentDateVal as? FilterDateValue.Window
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        DateWindowDirection.entries.forEach { direction ->
                            FilterChip(
                                selected = currentWindow?.direction == direction,
                                onClick = {
                                    val window = FilterDateValue.Window(direction, currentWindow?.days ?: 7)
                                    applyChange(draft.copy(
                                        op = if (draft.op == FilterOperator.NOT_EQUALS) draft.op else FilterOperator.EQUALS,
                                        value = FilterValue.DateVal(window),
                                    ))
                                },
                                label = { Text(direction.label) },
                            )
                        }
                    }
                    if (currentWindow != null) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            OutlinedButton(
                                enabled = currentWindow.days > 1,
                                onClick = {
                                    applyChange(draft.copy(value = FilterValue.DateVal(currentWindow.copy(days = currentWindow.days - 1))))
                                },
                            ) { Text("−1d") }
                            Text(currentWindow.displayLabel, modifier = Modifier.weight(1f))
                            OutlinedButton(
                                enabled = currentWindow.days < Int.MAX_VALUE,
                                onClick = {
                                    applyChange(draft.copy(value = FilterValue.DateVal(currentWindow.copy(days = currentWindow.days + 1))))
                                },
                            ) { Text("+1d") }
                        }
                    }

                    Text("Relative Date", style = MaterialTheme.typography.labelLarge)
                    val currentRelAmount = when (currentDateVal) {
                        is FilterDateValue.Relative -> currentDateVal.amount
                        is FilterDateValue.RelativeDays -> abs(currentDateVal.days)
                        else -> 7
                    }
                    val currentRelUnit = when (currentDateVal) {
                        is FilterDateValue.Relative -> currentDateVal.unit
                        else -> RelativeDateUnit.DAYS
                    }
                    val currentRelDir = when (currentDateVal) {
                        is FilterDateValue.Relative -> currentDateVal.direction
                        is FilterDateValue.RelativeDays -> if (currentDateVal.days < 0) RelativeDateDirection.AGO else RelativeDateDirection.FROM_NOW
                        else -> RelativeDateDirection.AGO
                    }
                    fun buildRelative(amount: Int, unit: RelativeDateUnit, dir: RelativeDateDirection): FilterDateValue {
                        val clamped = amount.coerceAtLeast(0)
                        return if (unit == RelativeDateUnit.DAYS) {
                            FilterDateValue.RelativeDays(if (dir == RelativeDateDirection.AGO) -clamped else clamped)
                        } else {
                            FilterDateValue.Relative(clamped, unit, dir)
                        }
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        OutlinedButton(
                            enabled = currentRelAmount > 0,
                            onClick = {
                                applyChange(draft.copy(value = FilterValue.DateVal(buildRelative(currentRelAmount - 1, currentRelUnit, currentRelDir))))
                            },
                        ) { Text("−1") }
                        Text(
                            text = buildRelative(currentRelAmount, currentRelUnit, currentRelDir).displayLabel,
                            style = MaterialTheme.typography.bodyMedium,
                            modifier = Modifier.weight(1f),
                        )
                        OutlinedButton(
                            onClick = {
                                applyChange(draft.copy(value = FilterValue.DateVal(buildRelative(currentRelAmount + 1, currentRelUnit, currentRelDir))))
                            },
                        ) { Text("+1") }
                    }
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        RelativeDateUnit.entries.forEach { unit ->
                            FilterChip(
                                selected = currentRelUnit == unit && (currentDateVal is FilterDateValue.Relative || currentDateVal is FilterDateValue.RelativeDays),
                                onClick = {
                                    applyChange(draft.copy(value = FilterValue.DateVal(buildRelative(currentRelAmount.coerceAtLeast(1), unit, currentRelDir))))
                                },
                                label = { Text(unit.rawValue.replaceFirstChar { it.uppercase() }) },
                                modifier = Modifier.testTag("filter-date-unit-${unit.rawValue}"),
                            )
                        }
                        RelativeDateDirection.entries.forEach { dir ->
                            FilterChip(
                                selected = currentRelDir == dir && (currentDateVal is FilterDateValue.Relative || currentDateVal is FilterDateValue.RelativeDays),
                                onClick = {
                                    applyChange(draft.copy(value = FilterValue.DateVal(buildRelative(currentRelAmount.coerceAtLeast(1), currentRelUnit, dir))))
                                },
                                label = { Text(dir.wireValue.replaceFirstChar { it.uppercase() }) },
                                modifier = Modifier.testTag("filter-date-dir-${dir.name.lowercase(Locale.ROOT)}"),
                            )
                        }
                    }

                    OutlinedButton(
                        onClick = { customDatePickerOpen = true },
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        val absLabel = (currentDateVal as? FilterDateValue.Absolute)?.iso ?: "Pick Specific Date…"
                        Text(absLabel)
                    }
                }

                FilterField.Text -> {
                    OutlinedTextField(
                        value = textInput,
                        onValueChange = {
                            textInput = it
                            applyChange(draft.copy(value = FilterValue.Str(it)))
                        },
                        label = { Text("Search text") },
                        singleLine = true,
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("filter-text-input"),
                    )
                }

                is FilterField.Property -> {
                    val isDateMode = draft.value is FilterValue.DateVal ||
                        draft.op in setOf(
                            FilterOperator.LESS_THAN,
                            FilterOperator.LESS_THAN_OR_EQUAL,
                            FilterOperator.GREATER_THAN,
                            FilterOperator.GREATER_THAN_OR_EQUAL,
                        )
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        FilterChip(
                            selected = !isDateMode,
                            onClick = {
                                applyChange(draft.copy(op = FilterOperator.EQUALS, value = FilterValue.Str(textInput)))
                            },
                            label = { Text("Values") },
                            modifier = Modifier.testTag("filter-property-mode-values"),
                        )
                        FilterChip(
                            selected = isDateMode,
                            onClick = {
                                applyChange(
                                    draft.copy(
                                        op = FilterOperator.GREATER_THAN_OR_EQUAL,
                                        value = FilterValue.DateVal(FilterDateValue.RelativeDays(-7)),
                                    )
                                )
                            },
                            label = { Text("Date") },
                            modifier = Modifier.testTag("filter-property-mode-date"),
                        )
                    }
                    if (!isDateMode) {
                        OutlinedTextField(
                            value = textInput,
                            onValueChange = {
                                textInput = it
                                applyChange(draft.copy(value = FilterValue.Str(it)))
                            },
                            label = { Text("Value for ${field.key}") },
                            singleLine = true,
                            modifier = Modifier
                                .fillMaxWidth()
                                .testTag("filter-property-value-input"),
                        )
                    } else {
                        val currentPropDate = (draft.value as? FilterValue.DateVal)?.value
                        val amt = when (currentPropDate) {
                            is FilterDateValue.Relative -> currentPropDate.amount
                            is FilterDateValue.RelativeDays -> abs(currentPropDate.days)
                            else -> 7
                        }
                        val unit = (currentPropDate as? FilterDateValue.Relative)?.unit ?: RelativeDateUnit.DAYS
                        val dir = when (currentPropDate) {
                            is FilterDateValue.Relative -> currentPropDate.direction
                            is FilterDateValue.RelativeDays -> if (currentPropDate.days < 0) RelativeDateDirection.AGO else RelativeDateDirection.FROM_NOW
                            else -> RelativeDateDirection.AGO
                        }
                        fun buildPropRel(a: Int, u: RelativeDateUnit, d: RelativeDateDirection): FilterDateValue {
                            val clamped = a.coerceAtLeast(0)
                            return if (u == RelativeDateUnit.DAYS) {
                                FilterDateValue.RelativeDays(if (d == RelativeDateDirection.AGO) -clamped else clamped)
                            } else {
                                FilterDateValue.Relative(clamped, u, d)
                            }
                        }
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            OutlinedButton(
                                enabled = amt > 0,
                                onClick = { applyChange(draft.copy(value = FilterValue.DateVal(buildPropRel(amt - 1, unit, dir)))) },
                            ) { Text("−1") }
                            Text(
                                text = buildPropRel(amt, unit, dir).displayLabel,
                                style = MaterialTheme.typography.bodyMedium,
                                modifier = Modifier.weight(1f),
                            )
                            OutlinedButton(
                                onClick = { applyChange(draft.copy(value = FilterValue.DateVal(buildPropRel(amt + 1, unit, dir)))) },
                            ) { Text("+1") }
                        }
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            RelativeDateUnit.entries.forEach { u ->
                                FilterChip(
                                    selected = unit == u,
                                    onClick = { applyChange(draft.copy(value = FilterValue.DateVal(buildPropRel(amt.coerceAtLeast(1), u, dir)))) },
                                    label = { Text(u.rawValue.replaceFirstChar { it.uppercase() }) },
                                )
                            }
                            RelativeDateDirection.entries.forEach { d ->
                                FilterChip(
                                    selected = dir == d,
                                    onClick = { applyChange(draft.copy(value = FilterValue.DateVal(buildPropRel(amt.coerceAtLeast(1), unit, d)))) },
                                    label = { Text(d.wireValue.replaceFirstChar { it.uppercase() }) },
                                )
                            }
                        }
                        OutlinedButton(
                            onClick = { customDatePickerOpen = true },
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Text((currentPropDate as? FilterDateValue.Absolute)?.iso ?: "Pick Specific Date…")
                        }
                    }
                }
            }
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(top = 8.dp, bottom = 12.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            TextButton(onClick = onBack) {
                Text("Back")
            }
            Button(
                onClick = { onDoneRule(draft) },
                modifier = Modifier.testTag("filter-rule-apply-button"),
            ) {
                Text(if (isExisting) "Done" else "Add Filter")
            }
        }
    }

    if (customDatePickerOpen) {
        val currentIso = ((draft.value as? FilterValue.DateVal)?.value as? FilterDateValue.Absolute)?.iso
        val initialDate = currentIso?.let { NoteDocument.parseISODate(it) } ?: LocalDate.now()
        val initialUtcMs = remember(initialDate) {
            initialDate.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
        }
        val state = rememberDatePickerState(initialSelectedDateMillis = initialUtcMs)
        DatePickerDialog(
            onDismissRequest = { customDatePickerOpen = false },
            confirmButton = {
                TextButton(
                    onClick = {
                        val ms = state.selectedDateMillis ?: initialUtcMs
                        val picked = Instant.ofEpochMilli(ms).atZone(ZoneOffset.UTC).toLocalDate()
                        val iso = NoteDocument.formatISODate(picked)
                        applyChange(draft.copy(value = FilterValue.DateVal(FilterDateValue.Absolute(iso))))
                        customDatePickerOpen = false
                    },
                ) {
                    Text("OK")
                }
            },
            dismissButton = {
                TextButton(onClick = { customDatePickerOpen = false }) {
                    Text("Cancel")
                }
            },
        ) {
            DatePicker(state = state)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SaveViewSheet(
    initialTitle: String,
    initialIcon: String? = null,
    initialPinned: Boolean = true,
    initialShowCount: Boolean = true,
    initialShowUnread: Boolean = false,
    showPin: Boolean = true,
    canSave: Boolean = true,
    confirmLabel: String = "Save View",
    onConfirm: (
        title: String,
        icon: String?,
        pinToSidebar: Boolean,
        showCount: Boolean,
        showUnread: Boolean,
    ) -> Unit,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var title by remember { mutableStateOf(initialTitle) }
    var icon by remember { mutableStateOf(initialIcon?.takeIf { NoteDocument.isEmoji(it) }) }
    var pinToSidebar by remember { mutableStateOf(initialPinned) }
    var showCount by remember { mutableStateOf(initialShowCount) }
    var showUnread by remember { mutableStateOf(initialShowUnread) }
    var showEmojiDialog by remember { mutableStateOf(false) }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 12.dp)
                .testTag("save-view-sheet"),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                text = "Save View",
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.SemiBold,
            )

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Surface(
                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                    shape = RoundedCornerShape(10.dp),
                    modifier = Modifier
                        .size(48.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .clickable { showEmojiDialog = true }
                        .testTag("save-view-icon-picker"),
                ) {
                    Box(contentAlignment = Alignment.Center) {
                        if (icon != null) {
                            Text(icon!!, style = MaterialTheme.typography.titleLarge)
                        } else {
                            Icon(Icons.Default.Mood, contentDescription = "Choose emoji icon")
                        }
                    }
                }
                OutlinedTextField(
                    value = title,
                    onValueChange = { title = it },
                    label = { Text("View Name") },
                    singleLine = true,
                    modifier = Modifier
                        .weight(1f)
                        .testTag("save-view-title-input"),
                )
            }

            Surface(
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                shape = RoundedCornerShape(12.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp)) {
                    if (showPin) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text("Pin to my sidebar", style = MaterialTheme.typography.bodyLarge)
                                Text(
                                    text = "The view is available to this group.",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            Switch(
                                checked = pinToSidebar,
                                enabled = canSave,
                                onCheckedChange = { pinToSidebar = it },
                                modifier = Modifier.testTag("save-view-pin-switch"),
                            )
                        }
                    }

                    HorizontalDivider(modifier = Modifier.padding(vertical = 8.dp))

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text("Show item count badge", style = MaterialTheme.typography.bodyMedium)
                        Switch(
                            checked = showCount,
                            onCheckedChange = { showCount = it },
                            modifier = Modifier.testTag("save-view-count-switch"),
                        )
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text("Show unread indicator", style = MaterialTheme.typography.bodyMedium)
                        Switch(
                            checked = showUnread,
                            onCheckedChange = { showUnread = it },
                            modifier = Modifier.testTag("save-view-unread-switch"),
                        )
                    }
                }
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 4.dp, bottom = 12.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                TextButton(onClick = onDismiss) {
                    Text("Cancel")
                }
                Button(
                    enabled = canSave && title.trim().isNotEmpty(),
                    onClick = {
                        onConfirm(
                            title.trim(),
                            icon,
                            pinToSidebar,
                            showCount,
                            showUnread,
                        )
                    },
                    modifier = Modifier.testTag("save-view-confirm-button"),
                ) {
                    Text(confirmLabel)
                }
            }
        }
    }

    if (showEmojiDialog) {
        NoteEmojiIconPickerDialog(
            currentIcon = icon,
            onSelectIcon = { chosen ->
                icon = chosen
                showEmojiDialog = false
            },
            onDismiss = { showEmojiDialog = false },
        )
    }
}

@Composable
private fun PresentationIcon(
    presentation: ViewPresentation,
    modifier: Modifier = Modifier,
    tint: Color = MaterialTheme.colorScheme.onSurfaceVariant,
) {
    val vector = when (presentation) {
        ViewPresentation.NOTES -> Icons.Default.Description
        ViewPresentation.KANBAN -> Icons.Default.ViewColumn
        ViewPresentation.TODOS -> Icons.Default.CheckCircle
        ViewPresentation.CALENDAR -> Icons.Default.CalendarMonth
        ViewPresentation.CONTACTS -> Icons.Default.Contacts
    }
    Icon(imageVector = vector, contentDescription = null, tint = tint, modifier = modifier)
}

private fun newDefaultRuleForField(field: FilterField): FilterRule = when (field) {
    FilterField.Tags -> FilterRule(field = field, op = FilterOperator.IN_LIST, value = FilterValue.StringList(emptyList()))
    FilterField.Assigned, FilterField.Mentions -> FilterRule(field = field, op = FilterOperator.IN_LIST, value = FilterValue.StringList(emptyList()))
    FilterField.Status -> FilterRule(field = field, op = FilterOperator.EQUALS, value = FilterValue.Str("open"))
    FilterField.Type -> FilterRule(field = field, op = FilterOperator.IN_LIST, value = FilterValue.StringList(emptyList()))
    FilterField.Path -> FilterRule(field = field, op = FilterOperator.IN_LIST, value = FilterValue.StringList(emptyList()))
    FilterField.Text -> FilterRule(field = field, op = FilterOperator.CONTAINS, value = FilterValue.Str(""))
    FilterField.Presence -> FilterRule(field = field, op = FilterOperator.EXISTS, value = FilterValue.None)
    FilterField.Due, FilterField.Date, FilterField.DateRange, FilterField.CreatedAt, FilterField.UpdatedAt, FilterField.LastPresence ->
        FilterRule(field = field, op = FilterOperator.EXISTS, value = FilterValue.None)
    is FilterField.Property -> FilterRule(field = field, op = FilterOperator.EQUALS, value = FilterValue.Str(""))
}

private fun collectDirectoriesFromTree(nodes: List<WorkspaceSidebarNode>): List<String> {
    val result = linkedSetOf<String>()
    fun walk(list: List<WorkspaceSidebarNode>) {
        for (node in list) {
            val dir = node.childDirectory.trim('/')
            if (dir.isNotEmpty()) {
                result.add(dir)
            }
            node.children?.let(::walk)
        }
    }
    walk(nodes)
    return result.toList()
}

private fun filterReferencesCompletedStatus(group: FilterGroup): Boolean {
    for (node in group.children) {
        when (node) {
            is FilterNode.Group -> if (filterReferencesCompletedStatus(node.group)) return true
            is FilterNode.Rule -> {
                if (node.rule.field == FilterField.Status &&
                    node.rule.op != FilterOperator.NOT_EQUALS &&
                    node.rule.op != FilterOperator.NOT_IN_LIST
                ) {
                    val values = node.rule.value.listValue.map { it.trim().lowercase(Locale.ROOT) }
                    if ("done" in values || "completed" in values) return true
                }
            }
        }
    }
    return false
}


@Composable
private fun PathDepthOptions(depth: Int?, onDepthChange: (Int?) -> Unit) {
    var menuOpen by remember { mutableStateOf(false) }
    var customDepthOpen by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { menuOpen = true }) {
            Icon(Icons.Default.MoreVert, contentDescription = "Path options")
        }
        DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
            DropdownMenuItem(
                text = { Text("All levels") },
                onClick = {
                    menuOpen = false
                    onDepthChange(null)
                },
            )
            DropdownMenuItem(
                text = { Text("Immediate children") },
                onClick = {
                    menuOpen = false
                    onDepthChange(1)
                },
            )
            DropdownMenuItem(
                text = { Text("Set maximum depth…") },
                onClick = {
                    menuOpen = false
                    customDepthOpen = true
                },
            )
        }
    }
    if (customDepthOpen) {
        var input by remember { mutableStateOf((depth ?: 2).toString()) }
        val proposed = input.toIntOrNull()?.takeIf { it > 0 }
        AlertDialog(
            onDismissRequest = { customDepthOpen = false },
            title = { Text("Maximum depth") },
            text = {
                OutlinedTextField(
                    value = input,
                    onValueChange = { input = it },
                    label = { Text("Levels below the selected paths") },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    singleLine = true,
                )
            },
            confirmButton = {
                TextButton(
                    enabled = proposed != null,
                    onClick = {
                        proposed?.let(onDepthChange)
                        customDepthOpen = false
                    },
                ) { Text("Apply") }
            },
            dismissButton = {
                TextButton(onClick = { customDepthOpen = false }) { Text("Cancel") }
            },
        )
    }
}

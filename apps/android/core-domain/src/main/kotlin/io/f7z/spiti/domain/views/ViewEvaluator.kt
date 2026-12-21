package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.ParsedPropertyValue
import io.f7z.spiti.domain.markdown.PropertySchema
import io.f7z.spiti.domain.markdown.PropertyType
import io.f7z.spiti.domain.workspace.NotePresenceSummary
import io.f7z.spiti.domain.workspace.WorkspaceItemMetadata
import io.f7z.spiti.domain.workspace.TypoQuery
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspacePath
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.Locale

data class ViewEvaluationResult(
    val entries: List<WorkspaceEntrySummary>,
    val todoGroups: List<WorkspaceTodoPageGroup>,
    val calendarItems: List<WorkspaceCalendarItem>,
    val matchingNotePaths: Set<String>,
    val matchingCount: Int,
    val hasUnread: Boolean,
    val kanbanBoard: KanbanBoardResult? = null,
) {
    companion object {
        val EMPTY = ViewEvaluationResult(
            entries = emptyList(),
            todoGroups = emptyList(),
            calendarItems = emptyList(),
            matchingNotePaths = emptySet(),
            matchingCount = 0,
            hasUnread = false
        )
    }
}

object ViewEvaluator {
    fun validationError(view: WorkspaceView, index: WorkspaceIndex): String? {
        val unavailable = index.unavailablePropertyKeys
        fun firstInvalid(group: FilterGroup): String? = group.children.firstNotNullOfOrNull { node ->
            when (node) {
                is FilterNode.Group -> firstInvalid(node.group)
                is FilterNode.Rule -> {
                    val key = (node.rule.field as? FilterField.Property)?.key
                    if (key == null) null else validateProperty(key, node.rule, index)
                }
            }
        }
        val columnError = if (view.viewAs == ViewPresentation.KANBAN) {
            view.effectiveKanbanConfig.columns.filterNot { it.isFallback }.firstNotNullOfOrNull { firstInvalid(it.filter) }
        } else null
        return firstInvalid(view.filter) ?: columnError ?: view.sort.clauses.firstNotNullOfOrNull { clause ->
            (clause.key as? SortKey.Property)?.key?.takeIf { PropertySchema.canonicalPropertyKey(it) in unavailable }
                ?.let { "Property ‘$it’ is unavailable in this group." }
        }
    }

    private fun validateProperty(key: String, rule: FilterRule, index: WorkspaceIndex): String? {
        if (PropertySchema.canonicalPropertyKey(key) in index.unavailablePropertyKeys) {
            return "Property ‘$key’ is unavailable in this group."
        }
        val type = index.propertyRegistry.explicitType(key) ?: return null
        val op = rule.op
        if (op == FilterOperator.EXISTS || op == FilterOperator.IS_EMPTY) return null
        val equality = op in setOf(FilterOperator.EQUALS, FilterOperator.NOT_EQUALS, FilterOperator.IN_LIST, FilterOperator.NOT_IN_LIST)
        val ordered = op in setOf(FilterOperator.LESS_THAN, FilterOperator.LESS_THAN_OR_EQUAL, FilterOperator.GREATER_THAN, FilterOperator.GREATER_THAN_OR_EQUAL)
        val allowed = when (type) {
            PropertyType.NUMBER -> equality || ordered
            PropertyType.BOOLEAN, PropertyType.ENTITY_MEMBER -> equality
            PropertyType.DATE, PropertyType.DATETIME, PropertyType.DATE_RANGE -> ordered ||
                op == FilterOperator.EQUALS || op == FilterOperator.NOT_EQUALS
            PropertyType.PATH -> equality || op == FilterOperator.STARTS_WITH
            PropertyType.STRING -> equality || op == FilterOperator.CONTAINS || op == FilterOperator.STARTS_WITH
        }
        if (!allowed) return "This operator cannot be used with ‘$key’."
        if (type == PropertyType.NUMBER && (rule.value.listValue.isEmpty() ||
                rule.value.listValue.any { it.trim().toDoubleOrNull()?.isFinite() != true })) {
            return "Property ‘$key’ requires a finite numeric operand."
        }
        if (type in setOf(PropertyType.DATE, PropertyType.DATETIME, PropertyType.DATE_RANGE) &&
            rule.value is FilterValue.Str &&
            PropertySchema.parseValue(rule.value.value, PropertyType.DATE) is ParsedPropertyValue.Mismatch
        ) {
            return "Property ‘$key’ requires a date operand."
        }
        return null
    }

    class Context(
        val index: WorkspaceIndex,
        val textForPath: (String) -> String,
        val currentMemberId: String?,
        unseenPaths: Set<String> = emptySet(),
        val now: Instant = Instant.now(),
        val zoneId: ZoneId = ZoneId.systemDefault(),
        val currentMemberNames: Set<String> = emptySet(),
        val roster: HouseholdRoster? = null,
        groupPresenceByPath: Map<String, NotePresenceSummary>? = null,
    ) {
        val unseenPaths: Set<String> = unseenPaths.map { it.lowercase(Locale.ROOT) }.toSet()
        val metadata = WorkspaceItemMetadata(groupPresenceByPath, index.resolvedPropertiesByPath)
        val itemSortContext = ItemSortContext(metadata, zoneId, roster)

        val today: LocalDate get() = now.atZone(zoneId).toLocalDate()
    }

    fun evaluate(
        view: WorkspaceView,
        extraSearchText: String = "",
        context: Context
    ): ViewEvaluationResult {
        if (validationError(view, context.index) != null) {
            return ViewEvaluationResult.EMPTY
        }
        var effectiveGroup = view.filter
        val trimmedExtra = extraSearchText.trim()
        if (trimmedExtra.isNotEmpty()) {
            val textRule = FilterNode.Rule(
                FilterRule(
                    id = "__extra_search__",
                    field = FilterField.Text,
                    op = FilterOperator.CONTAINS,
                    value = FilterValue.Str(trimmedExtra)
                )
            )
            effectiveGroup = if (effectiveGroup.match == FilterMatchMode.ALL) {
                effectiveGroup.copy(children = effectiveGroup.children + textRule)
            } else {
                FilterGroup(
                    id = "__extra_wrapper__",
                    match = FilterMatchMode.ALL,
                    children = listOf(FilterNode.Group(effectiveGroup), textRule)
                )
            }
        }

        return when (view.viewAs) {
            ViewPresentation.TODOS -> evaluateTodos(effectiveGroup, view.sort, context)
            ViewPresentation.CALENDAR -> evaluateCalendar(effectiveGroup, view.sort, context)
            ViewPresentation.KANBAN -> {
                val base = evaluateEntries(effectiveGroup, view.sort, false, context)
                val board = KanbanBoard.bucket(
                    base.entries,
                    view.effectiveKanbanConfig,
                    KanbanIdentity(context.currentMemberId, context.currentMemberNames),
                    context.roster,
                    context = context,
                )
                val cards = board.buckets.flatMap { it.cards }
                val visible = cards.map { it.entry }
                val paths = buildSet {
                    for (card in cards) {
                        add(card.entry.path.lowercase(Locale.ROOT))
                        for (child in card.children) add(child.entry.path.lowercase(Locale.ROOT))
                    }
                }
                base.copy(
                    entries = visible,
                    matchingNotePaths = paths,
                    matchingCount = board.totalVisibleCount,
                    hasUnread = paths.any { it in context.unseenPaths },
                    kanbanBoard = board,
                )
            }
            ViewPresentation.CONTACTS, ViewPresentation.NOTES -> evaluateEntries(
                group = effectiveGroup,
                sort = view.sort,
                contactsOnlyDefault = view.viewAs == ViewPresentation.CONTACTS,
                context = context
            )
        }
    }

    private fun containsTextRule(group: FilterGroup): Boolean = group.children.any { node ->
        when (node) {
            is FilterNode.Rule -> node.rule.field == FilterField.Text
            is FilterNode.Group -> containsTextRule(node.group)
        }
    }

    private fun containsNegatedRule(group: FilterGroup): Boolean = group.children.any { node ->
        when (node) {
            is FilterNode.Rule -> node.rule.op == FilterOperator.NOT_EQUALS ||
                node.rule.op == FilterOperator.NOT_IN_LIST ||
                node.rule.op == FilterOperator.IS_EMPTY
            is FilterNode.Group -> containsNegatedRule(node.group)
        }
    }

    fun sidebarSummary(view: WorkspaceView, context: Context): ViewSidebarSummary {
        if (!view.showMatchingCount && !view.showUnreadIndicator) {
            return ViewSidebarSummary(view = view, matchingCount = 0, hasUnread = false)
        }
        val result = evaluate(view, context = context)
        return ViewSidebarSummary(
            view = view,
            matchingCount = result.matchingCount,
            hasUnread = result.hasUnread
        )
    }

    fun matchesPathPrefix(
        candidatePath: String,
        prefix: String,
        paths: WorkspacePath.Catalog? = null,
        maxDepth: Int? = null,
    ): Boolean {
        val cleanedPrefix = prefix.trim().trim('/').lowercase(Locale.ROOT)
        if (cleanedPrefix.isEmpty() && maxDepth == null) return true
        val candidate = (paths ?: WorkspacePath.Catalog(listOf(candidatePath)))
            .logicalPath(candidatePath).trim('/').lowercase(Locale.ROOT)
        if (candidate == cleanedPrefix) return maxDepth == null
        val descendantPrefix = if (cleanedPrefix.isEmpty()) "" else "$cleanedPrefix/"
        if (!candidate.startsWith(descendantPrefix)) return false
        if (maxDepth == null) return true
        val relativeDepth = candidate.substring(descendantPrefix.length).split('/').count { it.isNotEmpty() }
        return relativeDepth in 1..maxDepth
    }

    private fun evaluateTodos(
        group: FilterGroup,
        sort: SortSpec,
        context: Context,
        useLinkedProperties: Boolean = true,
    ): ViewEvaluationResult {
        val matchedGroups = mutableListOf<WorkspaceTodoPageGroup>()
        val matchingPaths = mutableSetOf<String>()
        var totalMatchingItems = 0

        val needsPageText = containsTextRule(group)
        val candidateGroupIds = context.index.searchIndex.planTodoGroupCandidates(group, context)
        val sourceGroups = context.index.todos.sourceGroups
        val typoCache = HashMap<String, TypoQuery?>()
        for (gid in candidateGroupIds) {
            val pageGroup = sourceGroups[gid]
            val entry = context.index.entry(pageGroup.pagePath)
            val createdAtDay = entry?.createdAt?.atZone(context.zoneId)?.toLocalDate()
            val updatedAtDay = Instant.ofEpochMilli(pageGroup.updatedAtMs).atZone(context.zoneId).toLocalDate()
            val calendarDate = entry?.calendarDate
            val dateRangeStartDay = entry?.dateRangeStartMs?.let {
                Instant.ofEpochMilli(it).atZone(context.zoneId).toLocalDate()
            }
            val pageText = if (needsPageText) context.textForPath(pageGroup.pagePath) else null

            val matchedOpen = mutableListOf<WorkspaceTodoItem>()
            val matchedCompleted = mutableListOf<WorkspaceTodoItem>()

            for (item in pageGroup.allItems) {
                val child = item.linkTarget?.let { context.index.notePaths.existingLink(it, pageGroup.pagePath) }
                    ?.let(context.index::entry)?.takeUnless { it.isArchived }
                val target = EvalTarget(
                    itemKind = "todo",
                    isContact = pageGroup.isContact,
                    hasTodo = true,
                    hasCalendarDate = pageGroup.dueDate != null || calendarDate != null || dateRangeStartDay != null,
                    status = if (item.isChecked) "done" else "open",
                    path = pageGroup.pagePath,
                    title = pageGroup.title,
                    searchableText = "${pageGroup.title}\n${item.displayText}\n${context.index.notePaths.logicalPath(pageGroup.pagePath)}",
                    tags = item.effectiveTags,
                    assignedMemberIds = setOfNotNull(pageGroup.assignedToMemberId) + child?.assignedMemberIds.orEmpty(),
                    mentionedMemberIds = item.effectiveMentionedMemberIds + child?.mentionedMemberIds.orEmpty(),
                    dueDate = pageGroup.dueDate,
                    calendarDate = calendarDate,
                    dateRangeStartDay = dateRangeStartDay,
                    createdAtDay = createdAtDay,
                    updatedAtDay = updatedAtDay,
                    properties = pageGroup.frontmatterProperties,
                    fallbackPageText = pageText,
                    linkedPropertyPath = child?.path?.takeIf { useLinkedProperties },
                )
                if (evaluateGroup(group, target, context, typoCache)) {
                    if (item.isChecked) matchedCompleted.add(item) else matchedOpen.add(item)
                }
            }

            val matchedCount = matchedOpen.size + matchedCompleted.size
            if (matchedCount > 0) {
                val visibleItems = if (matchedOpen.isEmpty()) matchedCompleted else matchedOpen
                val collapsedCompleted = if (matchedOpen.isEmpty()) emptyList() else matchedCompleted
                var filteredGroup = pageGroup.copy(
                    items = visibleItems,
                    completedItems = collapsedCompleted
                )
                if (matchedOpen.isNotEmpty() && matchedCompleted.isNotEmpty()) {
                    filteredGroup = pageGroup.copy(
                        items = (matchedOpen + matchedCompleted).sortedBy { it.lineLocation },
                        completedItems = emptyList()
                    )
                }
                matchedGroups.add(filteredGroup)
                matchingPaths.add(pageGroup.pagePath.lowercase(Locale.ROOT))
                totalMatchingItems += matchedCount
            }
        }

        val sortedGroups = sortTodoGroups(matchedGroups, sort, context.index, context.itemSortContext)
        val hasUnread = matchingPaths.any { it in context.unseenPaths }
        return ViewEvaluationResult(
            entries = sortedGroups.mapNotNull { context.index.entry(it.pagePath) },
            todoGroups = sortedGroups,
            calendarItems = emptyList(),
            matchingNotePaths = matchingPaths,
            matchingCount = totalMatchingItems,
            hasUnread = hasUnread
        )
    }

    private fun evaluateCalendar(
        group: FilterGroup,
        sort: SortSpec,
        context: Context
    ): ViewEvaluationResult {
        val matched = mutableListOf<WorkspaceCalendarItem>()
        val matchingPaths = mutableSetOf<String>()

        val candidateItemIds = context.index.searchIndex.planCalendarItemCandidates(group, context)
        val allCalendarItems = context.index.calendar.items
        val typoCache = HashMap<String, TypoQuery?>()
        for (cid in candidateItemIds) {
            val item = allCalendarItems[cid]
            val entry = context.index.entry(item.pagePath)
            val createdAtDay = entry?.createdAt?.atZone(context.zoneId)?.toLocalDate()
            val updatedAtDay = Instant.ofEpochMilli(item.updatedAtMs).atZone(context.zoneId).toLocalDate()
            val itemStartDay = Instant.ofEpochMilli(item.startEpochMs).atZone(context.zoneId).toLocalDate()
            val entryCalDate = entry?.calendarDate
            val entryRangeStartDay = entry?.dateRangeStartMs?.let {
                Instant.ofEpochMilli(it).atZone(context.zoneId).toLocalDate()
            }
            val target = EvalTarget(
                itemKind = "calendar",
                isContact = item.isContact,
                hasTodo = false,
                hasCalendarDate = true,
                status = null,
                path = item.pagePath,
                title = item.title,
                searchableText = "${item.title}\n${context.index.notePaths.logicalPath(item.pagePath)}",
                tags = item.effectiveTags,
                assignedMemberIds = entry?.assignedMemberIds.orEmpty(),
                mentionedMemberIds = entry?.mentionedMemberIds.orEmpty(),
                dueDate = item.dueDate,
                calendarDate = if (item.kind == WorkspaceCalendarItemKind.DATE) itemStartDay else entryCalDate,
                dateRangeStartDay = if (item.kind == WorkspaceCalendarItemKind.DATE_RANGE) itemStartDay else entryRangeStartDay,
                createdAtDay = createdAtDay,
                updatedAtDay = updatedAtDay,
                    properties = item.frontmatterProperties,
                fallbackPageText = null
            )
            if (evaluateGroup(group, target, context, typoCache)) {
                matched.add(item)
                matchingPaths.add(item.pagePath.lowercase(Locale.ROOT))
            }
        }

        val sorted = sortCalendarItems(matched, sort, context.index, context.itemSortContext)
        val hasUnread = matchingPaths.any { it in context.unseenPaths }
        return ViewEvaluationResult(
            entries = emptyList(),
            todoGroups = emptyList(),
            calendarItems = sorted,
            matchingNotePaths = matchingPaths,
            matchingCount = sorted.size,
            hasUnread = hasUnread
        )
    }

    private fun evaluateEntries(
        group: FilterGroup,
        sort: SortSpec,
        contactsOnlyDefault: Boolean,
        context: Context
    ): ViewEvaluationResult {
        val searchIndex = context.index.searchIndex
        val todoGroupsByPath = searchIndex.todoGroupByLowerPath
        val calendarPathsLower = searchIndex.calendarLowerPaths
        val shouldUnionTodos = !contactsOnlyDefault && !group.isEmpty && !containsNegatedRule(group)
        val todoMatchedPaths = if (shouldUnionTodos) {
            evaluateTodos(group, sort, context, useLinkedProperties = false).matchingNotePaths
        } else {
            emptySet()
        }

        val matched = mutableListOf<WorkspaceEntrySummary>()
        val matchingPaths = mutableSetOf<String>()

        val includeViews = explicitlyQueriesViews(group)
        var candidateIds = searchIndex.planEntryCandidates(
            group = group,
            contactsOnlyDefault = contactsOnlyDefault,
            includeViewNotes = includeViews,
            context = context,
        )
        if (todoMatchedPaths.isNotEmpty()) {
            val todoEntryIds = todoMatchedPaths.mapNotNull { searchIndex.entryIdByLowerPath[it] }.sorted().toIntArray()
            if (todoEntryIds.isNotEmpty()) {
                candidateIds = PostingList.union(candidateIds, todoEntryIds)
            }
        }
        val entries = context.index.entries
        val typoCache = HashMap<String, TypoQuery?>()
        for (docId in candidateIds) {
            val entry = entries[docId]
            if (entry.isView && !includeViews) continue
            if (contactsOnlyDefault && !entry.isContact) continue
            val lowerPath = entry.path.lowercase(Locale.ROOT)
            if (lowerPath in todoMatchedPaths) {
                matched.add(entry)
                matchingPaths.add(lowerPath)
                continue
            }
            val todoGroup = todoGroupsByPath[lowerPath]
            val hasTodo = todoGroup != null
            val hasOpenTodo = todoGroup?.allItems?.any { !it.isChecked } == true
            val derivedStatus = if (hasTodo) (if (hasOpenTodo) "open" else "done") else null
            val hasCalendar = lowerPath in calendarPathsLower
            val kind = when {
                entry.isView -> "view"
                entry.isContact -> "contact"
                else -> "note"
            }
            val logicalPath = context.index.notePaths.logicalPath(entry.path)
            val searchable = listOfNotNull(entry.title, logicalPath, entry.preview, entry.phone, entry.email, entry.role)
                .joinToString("\n")
            val createdAtDay = entry.createdAt?.atZone(context.zoneId)?.toLocalDate()
            val updatedAtDay = Instant.ofEpochMilli(entry.updatedAtMs).atZone(context.zoneId).toLocalDate()
            val rangeStartDay = entry.dateRangeStartMs?.let {
                Instant.ofEpochMilli(it).atZone(context.zoneId).toLocalDate()
            }

            val target = EvalTarget(
                itemKind = kind,
                isContact = entry.isContact,
                hasTodo = hasTodo,
                hasCalendarDate = hasCalendar,
                status = derivedStatus,
                path = entry.path,
                title = entry.title,
                searchableText = searchable,
                tags = entry.tags.mapTo(mutableSetOf()) { it.lowercase(Locale.ROOT) },
                assignedMemberIds = entry.assignedMemberIds,
                mentionedMemberIds = entry.mentionedMemberIds,
                dueDate = entry.dueDate,
                calendarDate = entry.calendarDate,
                dateRangeStartDay = rangeStartDay,
                createdAtDay = createdAtDay,
                updatedAtDay = updatedAtDay,
                properties = entry.frontmatterProperties,
                fallbackPageText = null
            )
            if (evaluateGroup(group, target, context, typoCache)) {
                matched.add(entry)
                matchingPaths.add(lowerPath)
            }
        }

        val sorted = sortEntries(matched, sort, context.itemSortContext)
        val hasUnread = matchingPaths.any { it in context.unseenPaths }
        return ViewEvaluationResult(
            entries = sorted,
            todoGroups = emptyList(),
            calendarItems = emptyList(),
            matchingNotePaths = matchingPaths,
            matchingCount = sorted.size,
            hasUnread = hasUnread
        )
    }

    private data class EvalTarget(
        val itemKind: String,
        val isContact: Boolean,
        val hasTodo: Boolean,
        val hasCalendarDate: Boolean,
        val status: String?,
        val path: String,
        val title: String,
        val searchableText: String,
        val tags: Set<String>,
        val assignedMemberIds: Set<String>,
        val mentionedMemberIds: Set<String>,
        val dueDate: LocalDate?,
        val calendarDate: LocalDate?,
        val dateRangeStartDay: LocalDate?,
        val createdAtDay: LocalDate?,
        val updatedAtDay: LocalDate,
        val properties: Map<String, String>,
        val fallbackPageText: String?,
        val linkedPropertyPath: String? = null,
    )

    internal fun matchesEntry(
        group: FilterGroup,
        entry: WorkspaceEntrySummary,
        context: Context,
        todoGroupsByPath: Map<String, WorkspaceTodoPageGroup> = emptyMap(),
        calendarPathsLower: Set<String> = emptySet(),
    ): Boolean {
        val typoCache = HashMap<String, TypoQuery?>()
        val lowerPath = entry.path.lowercase(Locale.ROOT)
        val todoGroup = todoGroupsByPath[lowerPath]
        val hasTodo = todoGroup != null
        val hasOpenTodo = todoGroup?.allItems?.any { !it.isChecked } == true
        val derivedStatus = if (hasTodo) (if (hasOpenTodo) "open" else "done") else null
        val hasCalendar = lowerPath in calendarPathsLower
        val kind = when {
            entry.isView -> "view"
            entry.isContact -> "contact"
            else -> "note"
        }
        val logicalPath = context.index.notePaths.logicalPath(entry.path)
        val searchable = listOfNotNull(entry.title, logicalPath, entry.preview, entry.phone, entry.email, entry.role)
            .joinToString("\n")
        val createdAtDay = entry.createdAt?.atZone(context.zoneId)?.toLocalDate()
        val updatedAtDay = Instant.ofEpochMilli(entry.updatedAtMs).atZone(context.zoneId).toLocalDate()
        val rangeStartDay = entry.dateRangeStartMs?.let {
            Instant.ofEpochMilli(it).atZone(context.zoneId).toLocalDate()
        }
        val target = EvalTarget(
            itemKind = kind,
            isContact = entry.isContact,
            hasTodo = hasTodo,
            hasCalendarDate = hasCalendar,
            status = derivedStatus,
            path = entry.path,
            title = entry.title,
            searchableText = searchable,
            tags = entry.tags.mapTo(mutableSetOf()) { it.lowercase(Locale.ROOT) },
            assignedMemberIds = entry.assignedMemberIds,
            mentionedMemberIds = entry.mentionedMemberIds,
            dueDate = entry.dueDate,
            calendarDate = entry.calendarDate,
            dateRangeStartDay = rangeStartDay,
            createdAtDay = createdAtDay,
            updatedAtDay = updatedAtDay,
            properties = entry.frontmatterProperties,
            fallbackPageText = null
        )
        return evaluateGroup(group, target, context, typoCache)
    }

    private fun evaluateGroup(
        group: FilterGroup,
        target: EvalTarget,
        context: Context,
        typoCache: MutableMap<String, TypoQuery?>
    ): Boolean {
        val nonEmptyChildren = group.children.filter { node ->
            when (node) {
                is FilterNode.Group -> node.group.children.isNotEmpty()
                is FilterNode.Rule -> true
            }
        }
        if (nonEmptyChildren.isEmpty()) return true
        return when (group.match) {
            FilterMatchMode.ALL -> nonEmptyChildren.all { evaluateNode(it, target, context, typoCache) }
            FilterMatchMode.ANY -> nonEmptyChildren.any { evaluateNode(it, target, context, typoCache) }
        }
    }

    private fun evaluateNode(
        node: FilterNode,
        target: EvalTarget,
        context: Context,
        typoCache: MutableMap<String, TypoQuery?>
    ): Boolean = when (node) {
        is FilterNode.Group -> evaluateGroup(node.group, target, context, typoCache)
        is FilterNode.Rule -> evaluateRule(node.rule, target, context, typoCache)
    }

    private fun evaluateRule(
        rule: FilterRule,
        target: EvalTarget,
        context: Context,
        typoCache: MutableMap<String, TypoQuery?>
    ): Boolean = when (rule.field) {
        FilterField.Type -> evaluateTypeRule(rule.op, rule.value, target)
        FilterField.Status -> evaluateStatusRule(rule.op, rule.value, target)
        FilterField.Assigned -> evaluateMemberRule(rule.op, rule.value, target.assignedMemberIds, context.currentMemberId, true)
        FilterField.Mentions -> evaluateMemberRule(rule.op, rule.value, target.mentionedMemberIds, context.currentMemberId, false)
        FilterField.Path -> evaluatePathRule(rule.op, rule.value, target.path, context.index.notePaths)
        FilterField.Tags -> evaluateTagsRule(rule.op, rule.value, target.tags)
        FilterField.Due -> evaluateDateRule(rule.op, rule.value, target.dueDate, context)
        FilterField.Date -> evaluateDateRule(rule.op, rule.value, target.calendarDate ?: target.dateRangeStartDay, context)
        FilterField.DateRange -> evaluateDateRule(rule.op, rule.value, target.dateRangeStartDay, context)
        FilterField.CreatedAt -> evaluateDateRule(rule.op, rule.value, target.createdAtDay, context)
        FilterField.UpdatedAt -> evaluateDateRule(rule.op, rule.value, target.updatedAtDay, context)
        FilterField.Presence -> {
            val active = (context.metadata.presenceFor(target.path)?.activeCount ?: 0) > 0
            when (rule.op) {
                FilterOperator.IS_EMPTY -> !active
                else -> active
            }
        }
        FilterField.LastPresence -> {
            val lastDay = context.metadata.presenceFor(target.path)?.lastSeenMs?.takeIf { it > 0L }?.let {
                Instant.ofEpochMilli(it).atZone(context.zoneId).toLocalDate()
            }
            evaluateDateRule(rule.op, rule.value, lastDay, context)
        }
        FilterField.Text -> evaluateTextRule(rule.op, rule.value, target, context, typoCache)
        is FilterField.Property -> context.metadata.resolvedProperties(target.path)?.let { properties ->
            val key = PropertySchema.canonicalPropertyKey(rule.field.key)
            val linked = target.linkedPropertyPath?.let(context.metadata::resolvedProperties)
            val observation = linked?.get(key) ?: properties[key]
            evaluatePropertyRule(rule.field.key, rule.op, rule.value, observation?.raw, observation?.type, context)
        } ?: false
    }

    private fun evaluateTypeRule(op: FilterOperator, value: FilterValue, target: EvalTarget): Boolean {
        val wanted = value.listValue.map { it.trim().lowercase(Locale.ROOT) }.filter { it.isNotEmpty() }
        if (wanted.isEmpty()) return true

        fun matchesSingle(raw: String): Boolean = when (raw) {
            "todo", "todos" -> target.itemKind == "todo" || target.hasTodo
            "contact", "contacts" -> target.isContact
            "calendar", "event", "events" -> target.itemKind == "calendar" || target.hasCalendarDate
            "note", "notes" -> !target.isContact && target.itemKind != "view"
            "view", "views" -> target.itemKind == "view"
            else -> target.properties["type"]?.lowercase(Locale.ROOT) == raw || target.itemKind == raw
        }

        return when (op) {
            FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST -> wanted.none(::matchesSingle)
            else -> wanted.any(::matchesSingle)
        }
    }

    private fun evaluateStatusRule(op: FilterOperator, value: FilterValue, target: EvalTarget): Boolean {
        val actual = (target.status ?: target.properties["status"] ?: "").lowercase(Locale.ROOT)
        val wanted = value.listValue.map { it.trim().lowercase(Locale.ROOT) }.filter { it.isNotEmpty() }
        return when (op) {
            FilterOperator.EXISTS -> actual.isNotEmpty()
            FilterOperator.IS_EMPTY -> actual.isEmpty()
            FilterOperator.EQUALS, FilterOperator.IN_LIST -> wanted.isNotEmpty() && actual in wanted
            FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST -> wanted.isEmpty() || actual !in wanted
            else -> true
        }
    }

    private fun explicitlyQueriesViews(group: FilterGroup): Boolean = group.children.any { node ->
        when (node) {
            is FilterNode.Group -> explicitlyQueriesViews(node.group)
            is FilterNode.Rule -> node.rule.field == FilterField.Type &&
                node.rule.op in setOf(FilterOperator.EQUALS, FilterOperator.IN_LIST) &&
                node.rule.value.listValue.any { it.trim().lowercase(Locale.ROOT) in setOf("view", "views") }
        }
    }

    private fun evaluateMemberRule(
        op: FilterOperator,
        value: FilterValue,
        memberIds: Set<String>,
        currentMemberId: String?,
        allowsUnassigned: Boolean
    ): Boolean {
        when (op) {
            FilterOperator.IS_EMPTY -> return memberIds.isEmpty()
            FilterOperator.EXISTS -> return memberIds.isNotEmpty()
            else -> {}
        }
        val tokens = value.listValue.map { it.trim() }.filter { it.isNotEmpty() }
        if (tokens.isEmpty()) return true

        fun matchesToken(token: String): Boolean {
            val lower = token.lowercase(Locale.ROOT)
            if (allowsUnassigned && lower == ViewAssigneeToken.UNASSIGNED) {
                return memberIds.isEmpty()
            }
            if (lower == ViewAssigneeToken.CURRENT_USER || lower == "me") {
                val me = currentMemberId ?: return false
                return memberIds.any { it.equals(me, ignoreCase = true) }
            }
            val uuid = MemberReference.parseUuid(token) ?: return false
            return memberIds.any { it.equals(uuid, ignoreCase = true) }
        }

        return when (op) {
            FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST -> tokens.none(::matchesToken)
            else -> tokens.any(::matchesToken)
        }
    }

    private fun evaluatePathRule(op: FilterOperator, value: FilterValue, path: String, paths: WorkspacePath.Catalog): Boolean {
        val prefixes = value.listValue.map { it.trim() }.filter { it.isNotEmpty() }
        if (prefixes.isEmpty()) return true
        val matched = prefixes.any { matchesPathPrefix(path, it, paths, value.maxPathDepth) }
        return when (op) {
            FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST -> !matched
            else -> matched
        }
    }

    private fun evaluateTagsRule(op: FilterOperator, value: FilterValue, tags: Set<String>): Boolean {
        when (op) {
            FilterOperator.IS_EMPTY -> return tags.isEmpty()
            FilterOperator.EXISTS -> return tags.isNotEmpty()
            else -> {}
        }
        val normalizedWanted = value.listValue
            .map { it.trim('#', ' ', '\t', '\n', '\r').lowercase(Locale.ROOT) }
            .filter { it.isNotEmpty() }
            .toSet()
        if (normalizedWanted.isEmpty()) return true

        val hasAny = normalizedWanted.any { it in tags }
        return when (op) {
            FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST -> !hasAny
            else -> hasAny
        }
    }

    private fun evaluateDateRule(
        op: FilterOperator,
        value: FilterValue,
        candidateDay: LocalDate?,
        context: Context
    ): Boolean {
        when (op) {
            FilterOperator.EXISTS -> return candidateDay != null
            FilterOperator.IS_EMPTY -> return candidateDay == null
            else -> {}
        }
        if (candidateDay == null) {
            return op == FilterOperator.NOT_EQUALS
        }
        val today = context.today
        val dateValue = when (value) {
            is FilterValue.DateVal -> value.value
            is FilterValue.Str -> {
                val preset = DateFilterPreset.fromRaw(value.value)
                if (preset != null) FilterDateValue.Preset(preset) else FilterDateValue.Absolute(value.value)
            }
            else -> return true
        }

        return when (dateValue) {
            is FilterDateValue.Preset -> {
                val matched = when (dateValue.preset) {
                    DateFilterPreset.HAS_DATE -> true
                    DateFilterPreset.OVERDUE -> candidateDay.isBefore(today)
                    DateFilterPreset.TODAY -> candidateDay == today
                    DateFilterPreset.NEXT_7_DAYS -> {
                        val cutoff = today.plusDays(7)
                        !candidateDay.isBefore(today) && !candidateDay.isAfter(cutoff)
                    }
                    DateFilterPreset.PAST_7_DAYS -> {
                        val cutoff = today.minusDays(7)
                        !candidateDay.isBefore(cutoff) && !candidateDay.isAfter(today)
                    }
                }
                if (op == FilterOperator.NOT_EQUALS) !matched else matched
            }
            is FilterDateValue.Window -> {
                val matches = !candidateDay.isBefore(today.plusDays(dateValue.bounds.first.toLong())) &&
                    !candidateDay.isAfter(today.plusDays(dateValue.bounds.last.toLong()))
                if (op == FilterOperator.NOT_EQUALS) !matches else matches
            }
            is FilterDateValue.RelativeDays -> {
                val threshold = today.plusDays(dateValue.days.toLong())
                compareDays(candidateDay, op, threshold)
            }
            is FilterDateValue.Relative -> {
                val clamped = dateValue.amount.coerceAtLeast(0).toLong()
                val signed = if (dateValue.direction == RelativeDateDirection.AGO) -clamped else clamped
                val threshold = when (dateValue.unit) {
                    RelativeDateUnit.MINUTES -> context.now.plusSeconds(signed * 60).atZone(context.zoneId).toLocalDate()
                    RelativeDateUnit.HOURS -> context.now.plusSeconds(signed * 3600).atZone(context.zoneId).toLocalDate()
                    RelativeDateUnit.DAYS -> today.plusDays(signed)
                    RelativeDateUnit.WEEKS -> today.plusWeeks(signed)
                    RelativeDateUnit.MONTHS -> today.plusMonths(signed)
                }
                compareDays(candidateDay, op, threshold)
            }
            is FilterDateValue.Absolute -> {
                val parsed = NoteDocument.parseCreatedAt(dateValue.iso, context.zoneId)
                    ?: return false
                val threshold = parsed.atZone(context.zoneId).toLocalDate()
                compareDays(candidateDay, op, threshold)
            }
        }
    }

    private fun compareDays(lhs: LocalDate, op: FilterOperator, threshold: LocalDate): Boolean = when (op) {
        FilterOperator.EQUALS -> lhs == threshold
        FilterOperator.NOT_EQUALS -> lhs != threshold
        FilterOperator.LESS_THAN -> lhs.isBefore(threshold)
        FilterOperator.LESS_THAN_OR_EQUAL -> !lhs.isAfter(threshold)
        FilterOperator.GREATER_THAN -> lhs.isAfter(threshold)
        FilterOperator.GREATER_THAN_OR_EQUAL -> !lhs.isBefore(threshold)
        else -> lhs == threshold
    }

    private fun evaluateTextRule(
        op: FilterOperator,
        value: FilterValue,
        target: EvalTarget,
        context: Context,
        typoCache: MutableMap<String, TypoQuery?>
    ): Boolean {
        val query = value.stringValue.trim()
        if (query.isEmpty()) return true
        val matches = if (query.startsWith("#")) {
            val tagQuery = query.drop(1).lowercase(Locale.ROOT)
            tagQuery.isNotEmpty() && target.tags.any { it.contains(tagQuery) }
        } else if (target.searchableText.contains(query, ignoreCase = true)) {
            true
        } else {
            val fullText = target.fallbackPageText ?: context.textForPath(target.path)
            if (fullText.contains(query, ignoreCase = true)) {
                true
            } else {
                val typo = typoCache.getOrPut(query) { TypoQuery.parse(query) }
                typo != null && (typo.matches(target.title) || typo.matches(fullText))
            }
        }
        return if (op == FilterOperator.NOT_EQUALS) !matches else matches
    }

    private fun evaluatePropertyRule(
        key: String,
        op: FilterOperator,
        value: FilterValue,
        actual: String?,
        resolvedType: PropertyType?,
        context: Context,
    ): Boolean {
        when (op) {
            FilterOperator.EXISTS -> return !actual.isNullOrEmpty()
            FilterOperator.IS_EMPTY -> return actual.isNullOrEmpty()
            else -> {}
        }
        val type = resolvedType ?: context.index.propertyRegistry.resolvedType(key, actual)
        val negated = op == FilterOperator.NOT_EQUALS || op == FilterOperator.NOT_IN_LIST
        if (type == PropertyType.NUMBER) {
            val number = (actual?.let { PropertySchema.parseValue(it, type, context.zoneId) } as? ParsedPropertyValue.Number)?.value
                ?: return negated
            val rawOperands = (value as? FilterValue.DateVal)?.let { it.value as? FilterDateValue.Absolute }
                ?.let { listOf(it.iso) } ?: value.listValue
            val operands = rawOperands.mapNotNull { it.trim().toDoubleOrNull()?.takeIf(Double::isFinite) }
            if (operands.isEmpty() || operands.size != rawOperands.size) return false
            return when (op) {
                FilterOperator.EQUALS, FilterOperator.IN_LIST -> number in operands
                FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST -> number !in operands
                FilterOperator.LESS_THAN -> number < operands.first()
                FilterOperator.LESS_THAN_OR_EQUAL -> number <= operands.first()
                FilterOperator.GREATER_THAN -> number > operands.first()
                FilterOperator.GREATER_THAN_OR_EQUAL -> number >= operands.first()
                else -> false
            }
        }
        if (type == PropertyType.BOOLEAN) {
            val candidate = (actual?.let { PropertySchema.parseValue(it, type, context.zoneId) } as? ParsedPropertyValue.Bool)?.value
                ?: return negated
            val operands = value.listValue.mapNotNull { raw ->
                (PropertySchema.parseValue(raw, type, context.zoneId) as? ParsedPropertyValue.Bool)?.value
            }
            if (operands.isEmpty() || operands.size != value.listValue.size) return false
            return (candidate in operands) != negated
        }
        if (type == PropertyType.ENTITY_MEMBER &&
            op in setOf(FilterOperator.EQUALS, FilterOperator.NOT_EQUALS, FilterOperator.IN_LIST, FilterOperator.NOT_IN_LIST)
        ) {
            if (actual.isNullOrBlank()) return negated
            fun boundMember(raw: String): String? {
                val parsed = PropertySchema.parseValue(raw, PropertyType.ENTITY_MEMBER, context.zoneId)
                    as? ParsedPropertyValue.EntityMember ?: return null
                parsed.memberId?.let { return it.toString() }
                val roster = context.roster ?: return null
                val name = parsed.fallbackName ?: return null
                return roster.members.singleOrNull {
                    it.name.equals(name, ignoreCase = true) || it.choiceLabel(roster).equals(name, ignoreCase = true)
                }?.id
            }
            val actualId = boundMember(actual.trim()) ?: return false
            val wanted = value.listValue
            val operands = wanted.mapNotNull { raw ->
                val token = raw.trim()
                if (token.equals("me", ignoreCase = true) || token.equals(ViewAssigneeToken.CURRENT_USER, ignoreCase = true)) {
                    context.currentMemberId
                } else {
                    boundMember(token)
                }
            }
            if (operands.isEmpty() || operands.size != wanted.size) return false
            return operands.any { actualId.equals(it, ignoreCase = true) } != negated
        }

        val typedDate = type == PropertyType.DATE || type == PropertyType.DATETIME || type == PropertyType.DATE_RANGE
        val temporalOperand = value is FilterValue.DateVal ||
            op == FilterOperator.LESS_THAN || op == FilterOperator.LESS_THAN_OR_EQUAL ||
            op == FilterOperator.GREATER_THAN || op == FilterOperator.GREATER_THAN_OR_EQUAL
        if (typedDate || temporalOperand) {
            fun day(epochMs: Long): LocalDate = Instant.ofEpochMilli(epochMs).atZone(context.zoneId).toLocalDate()
            val parsed = actual?.let { PropertySchema.parseValue(it, type, context.zoneId) }
            val candidateDay = when (parsed) {
                is ParsedPropertyValue.DateValue -> parsed.date
                is ParsedPropertyValue.DateTimeValue -> day(parsed.epochMs)
                is ParsedPropertyValue.DateRangeValue -> {
                    val start = day(parsed.startMs)
                    if (op == FilterOperator.EQUALS || op == FilterOperator.NOT_EQUALS) {
                        val target = value.listValue.singleOrNull()?.let { NoteDocument.parseCreatedAt(it, context.zoneId) }
                        if (target != null) {
                            val overlaps = day(target.toEpochMilli()) in start..day(parsed.endMs)
                            return overlaps != negated
                        }
                    }
                    start
                }
                else -> if (typedDate) null else actual?.let { NoteDocument.parseCreatedAt(it, context.zoneId) }
                    ?.atZone(context.zoneId)?.toLocalDate()
            }
            return evaluateDateRule(op, value, candidateDay, context)
        }
        if (actual == null) {
            return op == FilterOperator.NOT_EQUALS || op == FilterOperator.NOT_IN_LIST
        }
        val wanted = value.listValue.map { it.trim() }.filter { it.isNotEmpty() }
        if (wanted.isEmpty()) return true
        return when (op) {
            FilterOperator.EQUALS, FilterOperator.IN_LIST -> wanted.any { actual.equals(it, ignoreCase = true) }
            FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST -> wanted.none { actual.equals(it, ignoreCase = true) }
            FilterOperator.CONTAINS -> wanted.any { actual.contains(it, ignoreCase = true) }
            FilterOperator.STARTS_WITH -> wanted.any {
                actual.lowercase(Locale.ROOT).startsWith(it.lowercase(Locale.ROOT))
            }
            else -> true
        }
    }

    fun sortEntries(
        entries: List<WorkspaceEntrySummary>,
        sort: SortSpec,
        sortContext: ItemSortContext = ItemSortContext(),
    ): List<WorkspaceEntrySummary> = ItemSorter.sort(entries, sort, sortContext.zone, sortContext::forEntry)

    fun sortTodoGroups(
        groups: List<WorkspaceTodoPageGroup>,
        sort: SortSpec,
        index: WorkspaceIndex,
        sortContext: ItemSortContext = ItemSortContext(),
    ): List<WorkspaceTodoPageGroup> = ItemSorter.sort(groups, sort, sortContext.zone) { group ->
        group.sortableItem(group.items.size, sortContext, index.entry(group.pagePath))
    }

    fun sortCalendarItems(
        items: List<WorkspaceCalendarItem>,
        sort: SortSpec,
        index: WorkspaceIndex,
        sortContext: ItemSortContext = ItemSortContext(),
    ): List<WorkspaceCalendarItem> = ItemSorter.sort(items, sort, sortContext.zone) { item ->
        sortContext.forPath(
            title = item.title,
            path = item.pagePath,
            createdAt = index.entry(item.pagePath)?.createdAt,
            updatedAtMs = item.updatedAtMs,
        )
    }
}

class ViewStickyRetention {
    companion object {
        const val NON_MATCHING_OPACITY = 0.55
    }

    data class ResetKey(
        val viewId: String,
        val filter: FilterGroup,
        val viewAs: ViewPresentation,
        val searchQuery: String = "",
        val kanbanConfig: KanbanBoardConfig? = null,
    ) {
        val normalizedSearchQuery: String = searchQuery.trim()
        override fun equals(other: Any?): Boolean {
            if (this === other) return true
            if (other !is ResetKey) return false
            return viewId == other.viewId &&
                filter == other.filter &&
                viewAs == other.viewAs &&
                kanbanConfig == other.kanbanConfig &&
                normalizedSearchQuery == other.normalizedSearchQuery
        }

        override fun hashCode(): Int {
            var result = viewId.hashCode()
            result = 31 * result + filter.hashCode()
            result = 31 * result + viewAs.hashCode()
            result = 31 * result + kanbanConfig.hashCode()
            result = 31 * result + normalizedSearchQuery.hashCode()
            return result
        }
    }

    data class RetainedTodo(
        val id: String,
        val pagePath: String,
        val displayText: String,
        val lineLocation: Int
    )

    data class RetainedCalendarItem(
        val id: String,
        val pagePath: String
    )

    private data class PageTodoSignature(
        val id: String,
        val displayText: String
    )

    data class Resolved(
        val entries: List<WorkspaceEntrySummary>,
        val nonMatchingEntryPaths: Set<String>,
        val allowedTodoItemIds: Set<String>,
        val nonMatchingTodoItemIds: Set<String>,
        val todoGroups: List<WorkspaceTodoPageGroup>,
        val nonMatchingTodoGroupPaths: Set<String>,
        val calendarItems: List<WorkspaceCalendarItem>,
        val nonMatchingCalendarItemIds: Set<String>
    ) {
        fun isEmpty(forPresentation: ViewPresentation): Boolean = when (forPresentation) {
            ViewPresentation.TODOS -> allowedTodoItemIds.isEmpty()
            ViewPresentation.CALENDAR -> calendarItems.isEmpty()
            ViewPresentation.NOTES, ViewPresentation.CONTACTS, ViewPresentation.KANBAN -> entries.isEmpty()
        }
    }

    var resetKey: ResetKey? = null
        private set
    var seenTodos: List<RetainedTodo> = emptyList()
        private set
    var seenEntryPaths: Set<String> = emptySet()
        private set
    var seenCalendarItems: List<RetainedCalendarItem> = emptyList()
        private set
    private var lastPageTodoSignatures: Map<String, List<PageTodoSignature>> = emptyMap()

    fun sync(evaluation: ViewEvaluationResult, key: ResetKey, index: WorkspaceIndex) {
        val liveTodos = evaluation.todoGroups.flatMap { it.allItems }.map {
            RetainedTodo(
                id = it.id,
                pagePath = it.pagePath.lowercase(Locale.ROOT),
                displayText = it.displayText,
                lineLocation = it.lineLocation
            )
        }
        val liveEntryPaths = evaluation.entries.map { it.path.lowercase(Locale.ROOT) }.toSet()
        val liveCalendar = evaluation.calendarItems.map {
            RetainedCalendarItem(id = it.id, pagePath = it.pagePath.lowercase(Locale.ROOT))
        }
        val currentSignatures = pageTodoSignatures(index)

        if (resetKey != key) {
            resetKey = key
            seenTodos = liveTodos
            seenEntryPaths = liveEntryPaths
            seenCalendarItems = liveCalendar
            lastPageTodoSignatures = currentSignatures
            return
        }

        val reconciledTodos = reconcileTodos(index).toMutableList()
        val trackedTodoIds = reconciledTodos.mapTo(mutableSetOf()) { it.id }
        for (todo in liveTodos) {
            if (trackedTodoIds.add(todo.id)) {
                reconciledTodos.add(todo)
            }
        }
        seenTodos = reconciledTodos

        val existingEntryPaths = index.activeEntries.map { it.path.lowercase(Locale.ROOT) }.toSet()
        seenEntryPaths = seenEntryPaths.intersect(existingEntryPaths) + liveEntryPaths

        val reconciledCalendar = reconcileCalendarItems(index).toMutableList()
        val trackedCalendarIds = reconciledCalendar.mapTo(mutableSetOf()) { it.id }
        for (item in liveCalendar) {
            if (trackedCalendarIds.add(item.id)) {
                reconciledCalendar.add(item)
            }
        }
        seenCalendarItems = reconciledCalendar
        lastPageTodoSignatures = currentSignatures
    }

    fun clear() {
        resetKey = null
        seenTodos = emptyList()
        seenEntryPaths = emptySet()
        seenCalendarItems = emptyList()
        lastPageTodoSignatures = emptyMap()
    }

    fun resolved(
        evaluation: ViewEvaluationResult,
        key: ResetKey,
        view: WorkspaceView,
        index: WorkspaceIndex,
        sortContext: ItemSortContext = ItemSortContext(),
    ): Resolved {
        val sameSession = resetKey == key
        val activeSeenTodos = if (sameSession) reconcileTodos(index) else emptyList()
        val activeSeenEntryPaths = if (sameSession) seenEntryPaths else emptySet()
        val activeSeenCalendar = if (sameSession) reconcileCalendarItems(index) else emptyList()

        val liveTodoIds = evaluation.todoGroups.flatMap { it.allItems }.mapTo(mutableSetOf()) { it.id }
        val reconciledSeenTodoIds = activeSeenTodos.mapTo(mutableSetOf()) { it.id }
        val nonMatchingTodoIds = reconciledSeenTodoIds - liveTodoIds
        val allowedTodoIds = liveTodoIds + nonMatchingTodoIds

        val resolvedTodoGroups: List<WorkspaceTodoPageGroup>
        val nonMatchingTodoGroupPaths: Set<String>
        if (nonMatchingTodoIds.isEmpty()) {
            resolvedTodoGroups = evaluation.todoGroups
            nonMatchingTodoGroupPaths = emptySet()
        } else {
            val groups = mutableListOf<WorkspaceTodoPageGroup>()
            val staleGroupPaths = mutableSetOf<String>()
            for (pageGroup in index.activeTodoGroups) {
                val liveItems = pageGroup.allItems.filter { it.id in liveTodoIds }
                val staleItems = pageGroup.allItems.filter { it.id in nonMatchingTodoIds }
                if (liveItems.isEmpty() && staleItems.isEmpty()) continue
                val groupItems = if (liveItems.isNotEmpty()) {
                    liveItems
                } else {
                    staleGroupPaths.add(pageGroup.pagePath.lowercase(Locale.ROOT))
                    staleItems
                }
                groups.add(
                    WorkspaceTodoPageGroup(
                        pagePath = pageGroup.pagePath,
                        title = pageGroup.title,
                        icon = pageGroup.icon,
                        isContact = pageGroup.isContact,
                        directoryLabel = pageGroup.directoryLabel,
                        topLevelFolder = pageGroup.topLevelFolder,
                        updatedAtMs = pageGroup.updatedAtMs,
                        dueDate = pageGroup.dueDate,
                        pageTags = pageGroup.pageTags,
                        assignedToMemberId = pageGroup.assignedToMemberId,
                        assignedToFallbackName = pageGroup.assignedToFallbackName,
                        frontmatterProperties = pageGroup.frontmatterProperties,
                        items = groupItems,
                        completedItems = emptyList()
                    )
                )
            }
            resolvedTodoGroups = ViewEvaluator.sortTodoGroups(groups, view.sort, index, sortContext)
            nonMatchingTodoGroupPaths = staleGroupPaths
        }

        val liveEntryPaths = evaluation.entries.mapTo(mutableSetOf()) { it.path.lowercase(Locale.ROOT) }
        val candidateStaleEntryPaths = activeSeenEntryPaths - liveEntryPaths
        val resolvedEntries: List<WorkspaceEntrySummary>
        val nonMatchingEntryPaths: Set<String>
        if (candidateStaleEntryPaths.isEmpty()) {
            resolvedEntries = evaluation.entries
            nonMatchingEntryPaths = emptySet()
        } else {
            val surviving = index.activeEntries.filter { it.path.lowercase(Locale.ROOT) in candidateStaleEntryPaths }
            if (surviving.isEmpty()) {
                resolvedEntries = evaluation.entries
                nonMatchingEntryPaths = emptySet()
            } else {
                nonMatchingEntryPaths = surviving.mapTo(mutableSetOf()) { it.path.lowercase(Locale.ROOT) }
                resolvedEntries = ViewEvaluator.sortEntries(evaluation.entries + surviving, view.sort, sortContext)
            }
        }

        val liveCalendarIds = evaluation.calendarItems.mapTo(mutableSetOf()) { it.id }
        val reconciledSeenCalendarIds = activeSeenCalendar.mapTo(mutableSetOf()) { it.id }
        val candidateStaleCalendarIds = reconciledSeenCalendarIds - liveCalendarIds
        val resolvedCalendarItems: List<WorkspaceCalendarItem>
        val nonMatchingCalendarIds: Set<String>
        if (candidateStaleCalendarIds.isEmpty()) {
            resolvedCalendarItems = evaluation.calendarItems
            nonMatchingCalendarIds = emptySet()
        } else {
            val surviving = index.activeCalendarItems.filter { it.id in candidateStaleCalendarIds }
            if (surviving.isEmpty()) {
                resolvedCalendarItems = evaluation.calendarItems
                nonMatchingCalendarIds = emptySet()
            } else {
                nonMatchingCalendarIds = surviving.mapTo(mutableSetOf()) { it.id }
                resolvedCalendarItems = ViewEvaluator.sortCalendarItems(
                    evaluation.calendarItems + surviving,
                    view.sort,
                    index,
                    sortContext,
                )
            }
        }

        return Resolved(
            entries = resolvedEntries,
            nonMatchingEntryPaths = nonMatchingEntryPaths,
            allowedTodoItemIds = allowedTodoIds,
            nonMatchingTodoItemIds = nonMatchingTodoIds,
            todoGroups = resolvedTodoGroups,
            nonMatchingTodoGroupPaths = nonMatchingTodoGroupPaths,
            calendarItems = resolvedCalendarItems,
            nonMatchingCalendarItemIds = nonMatchingCalendarIds
        )
    }

    private fun pageTodoSignatures(index: WorkspaceIndex): Map<String, List<PageTodoSignature>> =
        index.activeTodoGroups.associate { group ->
            group.pagePath.lowercase(Locale.ROOT) to group.allItems.map {
                PageTodoSignature(id = it.id, displayText = it.displayText)
            }
        }

    private fun reconcileTodos(index: WorkspaceIndex): List<RetainedTodo> {
        if (seenTodos.isEmpty()) return emptyList()
        val currentByPage = index.activeTodoGroups.associate {
            it.pagePath.lowercase(Locale.ROOT) to it.allItems
        }
        val claimedIds = mutableSetOf<String>()
        val matched = mutableMapOf<Int, RetainedTodo>()

        // Pass 1: exact ID and exact displayText
        seenTodos.forEachIndexed { idx, retained ->
            val pageItems = currentByPage[retained.pagePath] ?: return@forEachIndexed
            val hit = pageItems.firstOrNull {
                it.id !in claimedIds && it.id == retained.id && it.displayText == retained.displayText
            } ?: return@forEachIndexed
            claimedIds.add(hit.id)
            matched[idx] = RetainedTodo(hit.id, retained.pagePath, hit.displayText, hit.lineLocation)
        }

        // Pass 2: same pagePath + exact displayText (nearest offset shift)
        seenTodos.forEachIndexed { idx, retained ->
            if (idx in matched) return@forEachIndexed
            val pageItems = currentByPage[retained.pagePath] ?: return@forEachIndexed
            val hit = pageItems
                .filter { it.id !in claimedIds && it.displayText == retained.displayText }
                .minByOrNull { kotlin.math.abs(it.lineLocation - retained.lineLocation) }
                ?: return@forEachIndexed
            claimedIds.add(hit.id)
            matched[idx] = RetainedTodo(hit.id, retained.pagePath, hit.displayText, hit.lineLocation)
        }

        // Pass 3: in-place text edit at exact same ID (rejecting unrelated items shifted onto same offset)
        seenTodos.forEachIndexed { idx, retained ->
            if (idx in matched) return@forEachIndexed
            val pageItems = currentByPage[retained.pagePath] ?: return@forEachIndexed
            val hit = pageItems.firstOrNull { it.id !in claimedIds && it.id == retained.id }
                ?: return@forEachIndexed
            val prevSigs = lastPageTodoSignatures[retained.pagePath].orEmpty()
            val existedAtDifferentOffset = prevSigs.any {
                it.displayText == hit.displayText && it.id != retained.id
            }
            if (existedAtDifferentOffset) return@forEachIndexed
            claimedIds.add(hit.id)
            matched[idx] = RetainedTodo(hit.id, retained.pagePath, hit.displayText, hit.lineLocation)
        }

        return seenTodos.indices.mapNotNull { matched[it] }
    }

    private fun reconcileCalendarItems(index: WorkspaceIndex): List<RetainedCalendarItem> {
        if (seenCalendarItems.isEmpty()) return emptyList()
        val currentItems = index.activeCalendarItems
        val claimedIds = mutableSetOf<String>()
        val matched = mutableMapOf<Int, RetainedCalendarItem>()

        seenCalendarItems.forEachIndexed { idx, retained ->
            val hit = currentItems.firstOrNull { it.id !in claimedIds && it.id == retained.id }
            if (hit != null) {
                claimedIds.add(hit.id)
                matched[idx] = RetainedCalendarItem(hit.id, hit.pagePath.lowercase(Locale.ROOT))
            }
        }

        seenCalendarItems.forEachIndexed { idx, retained ->
            if (idx in matched) return@forEachIndexed
            val hit = currentItems.firstOrNull {
                it.id !in claimedIds && it.pagePath.lowercase(Locale.ROOT) == retained.pagePath
            }
            if (hit != null) {
                claimedIds.add(hit.id)
                matched[idx] = RetainedCalendarItem(hit.id, hit.pagePath.lowercase(Locale.ROOT))
            }
        }

        return seenCalendarItems.indices.mapNotNull { matched[it] }
    }
}

package io.f7z.spiti.peer

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.PropertyType
import io.f7z.spiti.domain.views.CalendarViewLayout
import io.f7z.spiti.domain.views.DateFilterPreset
import io.f7z.spiti.domain.views.DateWindowDirection
import io.f7z.spiti.domain.views.DispositionKind
import io.f7z.spiti.domain.views.FilterDateValue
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
import io.f7z.spiti.domain.views.KanbanColumnWriteAction
import io.f7z.spiti.domain.views.KanbanOpenTargets
import io.f7z.spiti.domain.views.NotesViewLayout
import io.f7z.spiti.domain.views.RelativeDateDirection
import io.f7z.spiti.domain.views.RelativeDateUnit
import io.f7z.spiti.domain.views.ResolvedViewEvaluation
import io.f7z.spiti.domain.views.SortClause
import io.f7z.spiti.domain.views.SortDirection
import io.f7z.spiti.domain.views.SortKey
import io.f7z.spiti.domain.views.SortSpec
import io.f7z.spiti.domain.views.SortableItem
import io.f7z.spiti.domain.views.TodoViewLayout
import io.f7z.spiti.domain.views.ViewAssigneeToken
import io.f7z.spiti.domain.views.ViewEngineCodec
import io.f7z.spiti.domain.views.ViewEvalOptions
import io.f7z.spiti.domain.views.ViewEvaluationResult
import io.f7z.spiti.domain.views.ViewLiveDependency
import io.f7z.spiti.domain.views.ViewPresentation
import io.f7z.spiti.domain.views.ViewResolution
import io.f7z.spiti.domain.views.ViewSidebarSummary
import io.f7z.spiti.domain.views.ViewStickyRetention
import io.f7z.spiti.domain.views.WorkspaceCalendarItem
import io.f7z.spiti.domain.views.WorkspaceCalendarItemKind
import io.f7z.spiti.domain.views.WorkspaceTodoItem
import io.f7z.spiti.domain.views.WorkspaceTodoPageGroup
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.domain.workspace.ObservedProperty
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import uniffi.notes_peer.DocumentKind
import uniffi.notes_peer.FfiCalendarViewLayout
import uniffi.notes_peer.FfiDateFilterPreset
import uniffi.notes_peer.FfiFilterChildRef
import uniffi.notes_peer.FfiFilterDateValue
import uniffi.notes_peer.FfiFilterField
import uniffi.notes_peer.FfiFilterGroupNode
import uniffi.notes_peer.FfiFilterMatchMode
import uniffi.notes_peer.FfiFilterOperator
import uniffi.notes_peer.FfiFilterRuleNode
import uniffi.notes_peer.FfiFilterTree
import uniffi.notes_peer.FfiFilterValue
import uniffi.notes_peer.FfiKanbanBoardConfig
import uniffi.notes_peer.FfiKanbanChildNotesMode
import uniffi.notes_peer.FfiKanbanColumn
import uniffi.notes_peer.FfiKanbanColumnColor
import uniffi.notes_peer.FfiKanbanColumnWriteAction
import uniffi.notes_peer.FfiLiveNoteProperties
import uniffi.notes_peer.FfiNotePresence
import uniffi.notes_peer.FfiNotesViewLayout
import uniffi.notes_peer.FfiPageTodoSignature
import uniffi.notes_peer.FfiPropertyType
import uniffi.notes_peer.FfiRelativeDateDirection
import uniffi.notes_peer.FfiRelativeDateUnit
import uniffi.notes_peer.FfiRelativeWindowDirection
import uniffi.notes_peer.FfiRetainedCalendarItem
import uniffi.notes_peer.FfiRetainedTodo
import uniffi.notes_peer.FfiSortClause
import uniffi.notes_peer.FfiSortDirection
import uniffi.notes_peer.FfiSortKey
import uniffi.notes_peer.FfiSortSpec
import uniffi.notes_peer.FfiSortableItem
import uniffi.notes_peer.FfiStickyRetentionInput
import uniffi.notes_peer.FfiTodoViewLayout
import uniffi.notes_peer.FfiViewCalendarItem
import uniffi.notes_peer.FfiViewDocument
import uniffi.notes_peer.FfiViewEntry
import uniffi.notes_peer.FfiViewEvalOptions
import uniffi.notes_peer.FfiViewEvaluationResult
import uniffi.notes_peer.FfiViewPresentation
import uniffi.notes_peer.FfiViewTodoItem
import uniffi.notes_peer.FfiViewTodoPageGroup
import uniffi.notes_peer.LocalNotes
import uniffi.notes_peer.PropertyObservation
import uniffi.notes_peer.PropertyProvider
import uniffi.notes_peer.ViewEngineException
import uniffi.notes_peer.extractKanbanWriteActions as ffiExtractKanbanWriteActions
import uniffi.notes_peer.extractViewLiveDependencies as ffiExtractViewLiveDependencies
import uniffi.notes_peer.parseInlineViewBlock as ffiParseInlineViewBlock
import uniffi.notes_peer.parseSortSpec as ffiParseSortSpec
import uniffi.notes_peer.parseViewDocument as ffiParseViewDocument
import uniffi.notes_peer.serializeInlineViewBlock as ffiSerializeInlineViewBlock
import uniffi.notes_peer.serializeViewDocument as ffiSerializeViewDocument
import uniffi.notes_peer.sortItems as ffiSortItems
import uniffi.notes_peer.validateKanbanColumns as ffiValidateKanbanColumns
import java.time.Instant
import java.util.Locale

/**
 * Thin typed UniFFI bridge in `:core-peer` connecting Android UI/domain models to canonical
 * Rust `crates/notes-peer/src/view_engine/` via `libnotes_peer.so`.
 */
object ViewEngineBridge : ViewEngineCodec {

    // MARK: - ViewEngineCodec (Free Functions)

    override fun sortItems(items: List<SortableItem>, spec: SortSpec): List<Int> {
        if (items.size < 2) return items.indices.toList()
        val ffiItems = items.map { item ->
            val memberNames = item.roster?.members.orEmpty()
                .associate { it.id.lowercase(Locale.ROOT) to it.name }
            FfiSortableItem(
                title = item.title,
                canonicalPath = item.path,
                createdAtMs = item.createdAt?.toEpochMilli(),
                updatedAtMs = item.updatedAt?.toEpochMilli(),
                lastPresenceMs = item.lastPresence?.toEpochMilli(),
                matchingCount = item.matchingCount?.coerceAtLeast(0)?.toUInt(),
                resolvedProperties = item.resolvedProperties.orEmpty().mapValues { (_, obs) -> obs.toFfi() },
                memberDisplayNames = memberNames,
            )
        }
        return ffiSortItems(ffiItems, spec.toFfi()).map { it.toInt() }
    }

    override fun parseViewDocument(path: String, markdown: String, strict: Boolean): WorkspaceView? =
        runCatching { ffiParseViewDocument(path, markdown, strict).toDomain() }.getOrNull()

    override fun serializeViewDocument(view: WorkspaceView, existingMarkdown: String?): String =
        ffiSerializeViewDocument(view.toFfi(), existingMarkdown)

    override fun parseInlineViewBlock(json: String, strict: Boolean): WorkspaceView? =
        runCatching { ffiParseInlineViewBlock(json, strict).toDomain() }.getOrNull()

    override fun serializeInlineViewBlock(view: WorkspaceView): String =
        ffiSerializeInlineViewBlock(view.toFfi())

    override fun extractViewLiveDependencies(view: WorkspaceView): ViewLiveDependency {
        val dep = ffiExtractViewLiveDependencies(view.toFfi())
        return ViewLiveDependency(
            referencedPropertyKeys = dep.referencedPropertyKeys,
            dependsOnPresenceInfo = dep.dependsOnPresenceInfo,
            pathScopePrefixes = dep.pathScopePrefixes,
        )
    }

    override fun validateKanbanColumns(columns: List<KanbanColumn>, viewFilter: FilterGroup): Map<String, String> =
        runCatching {
            ffiValidateKanbanColumns(columns.map { it.toFfi() }, viewFilter.toFfi())
        }.getOrDefault(emptyMap())

    override fun extractKanbanWriteActions(column: KanbanColumn): List<KanbanColumnWriteAction> =
        runCatching {
            ffiExtractKanbanWriteActions(column.toFfi()).map { it.toDomain() }
        }.getOrDefault(emptyList())

    override fun parseSortSpec(raw: String, strict: Boolean): SortSpec? =
        runCatching { ffiParseSortSpec(raw, strict).toDomain() }.getOrNull()

    // MARK: - LocalNotes Workspace Evaluation

    fun evaluateView(
        notes: LocalNotes,
        view: WorkspaceView,
        options: ViewEvalOptions = ViewEvalOptions(),
    ): ViewEvaluationResult =
        try {
            notes.evaluateView(view.toFfi(), options.toFfi()).toDomain()
        } catch (err: ViewEngineException) {
            ViewEvaluationResult(executionError = err.message ?: err.toString())
        }

    fun evaluateViewAtPath(
        notes: LocalNotes,
        viewPath: String,
        options: ViewEvalOptions = ViewEvalOptions(),
    ): Result<ResolvedViewEvaluation> = runCatching {
        val resolved = notes.evaluateViewAtPath(viewPath, options.toFfi())
        ResolvedViewEvaluation(
            resolvedView = resolved.resolvedView.toDomain(),
            baseViewPath = resolved.baseViewPath,
            hasInlineOverrides = resolved.hasInlineOverrides,
            result = resolved.result.toDomain(),
        )
    }

    fun resolveViewAtPath(
        notes: LocalNotes,
        viewPath: String,
        options: ViewEvalOptions = ViewEvalOptions(),
    ): ViewResolution = try {
        val resolved = notes.evaluateViewAtPath(viewPath, options.toFfi())
        val execErr = resolved.result.executionError
        if (execErr != null) {
            ViewResolution.InvalidDefinition(execErr)
        } else {
            ViewResolution.Resolved(resolved.resolvedView.toDomain(), resolved.baseViewPath)
        }
    } catch (err: ViewEngineException.MissingBase) {
        ViewResolution.UnresolvedBase(err.missingPath)
    } catch (err: ViewEngineException.ChainedBase) {
        ViewResolution.ChainedExtensionNotAllowed(err.basePath)
    } catch (err: ViewEngineException) {
        ViewResolution.InvalidDefinition(err.message ?: err.toString())
    }

    fun evaluateInlineView(
        notes: LocalNotes,
        hostPath: String,
        blockJson: String,
        options: ViewEvalOptions = ViewEvalOptions(),
    ): Result<ResolvedViewEvaluation> = runCatching {
        val resolved = notes.evaluateInlineView(hostPath, blockJson, options.toFfi())
        ResolvedViewEvaluation(
            resolvedView = resolved.resolvedView.toDomain(),
            baseViewPath = resolved.baseViewPath,
            hasInlineOverrides = resolved.hasInlineOverrides,
            result = resolved.result.toDomain(),
        )
    }

    fun resolveDraftView(
        notes: LocalNotes,
        draft: WorkspaceView,
        options: ViewEvalOptions = ViewEvalOptions(),
        baseViewLimit: Long? = null,
    ): ViewResolution = try {
        val blockJson = serializeInlineViewBlock(draft)
        val resolved = notes.evaluateInlineView(draft.id, blockJson, options.toFfi())
        val execErr = resolved.result.executionError
        if (execErr != null) {
            ViewResolution.InvalidDefinition(execErr)
        } else {
            val merged = resolved.resolvedView.toDomain()
            // `evaluateInlineView` applies an inline-card default limit of 10 when neither draft
            // nor base specifies one; restore unbounded sort for full-page Views.
            val restoredSort = if (draft.sort.limit == null && baseViewLimit == null && merged.sort.limit == 10L) {
                merged.sort.copy(limit = null)
            } else {
                merged.sort
            }
            ViewResolution.Resolved(
                view = merged.copy(
                    id = draft.id,
                    title = draft.title,
                    icon = draft.icon,
                    isPinned = draft.isPinned,
                    order = draft.order,
                    sort = restoredSort,
                    authoredOptions = draft.authoredOptions,
                ),
                basePath = resolved.baseViewPath,
            )
        }
    } catch (err: ViewEngineException.MissingBase) {
        ViewResolution.UnresolvedBase(err.missingPath)
    } catch (err: ViewEngineException.ChainedBase) {
        ViewResolution.ChainedExtensionNotAllowed(err.basePath)
    } catch (err: ViewEngineException) {
        ViewResolution.InvalidDefinition(err.message ?: err.toString())
    }

    fun evaluateSidebarSummaries(
        notes: LocalNotes,
        views: List<WorkspaceView>,
        options: ViewEvalOptions = ViewEvalOptions(),
    ): List<ViewSidebarSummary> {
        if (views.isEmpty()) return emptyList()
        val summaries = notes.evaluateSidebarSummaries(views.map { it.toFfi() }, options.toFfi())
        val byId = summaries.associateBy { it.viewId }
        return views.map { view ->
            val summary = byId[view.id]
            ViewSidebarSummary(
                view = view,
                matchingCount = summary?.matchingCount?.toInt() ?: 0,
                hasUnread = summary?.hasUnread ?: false,
            )
        }
    }

    fun listViews(notes: LocalNotes): List<WorkspaceView> =
        notes.listViews().map { it.toDomain() }

    // MARK: - Domain -> FFI Mappers

    private fun ObservedProperty.toFfi(): PropertyObservation = PropertyObservation(
        raw = raw,
        propertyType = when (type) {
            PropertyType.STRING -> FfiPropertyType.STRING
            PropertyType.NUMBER -> FfiPropertyType.NUMBER
            PropertyType.BOOLEAN -> FfiPropertyType.BOOLEAN
            PropertyType.DATE -> FfiPropertyType.DATE
            PropertyType.DATETIME -> FfiPropertyType.DATETIME
            PropertyType.DATE_RANGE -> FfiPropertyType.DATE_RANGE
            PropertyType.PATH -> FfiPropertyType.PATH
            PropertyType.ENTITY_MEMBER -> FfiPropertyType.ENTITY_MEMBER
        },
        provider = when {
            isPresence -> PropertyProvider.PRESENCE
            isPlugin -> PropertyProvider.PLUGIN
            isHistory -> PropertyProvider.HISTORY
            else -> PropertyProvider.AUTHORED
        },
    )

    private fun ViewEvalOptions.toFfi(): FfiViewEvalOptions = FfiViewEvalOptions(
        extraSearchText = extraSearchText,
        restriction = restriction?.toFfi(),
        currentMemberIdOverride = currentMemberIdOverride,
        currentMemberNamesOverride = currentMemberNamesOverride,
        presenceOverride = presenceOverride?.map { (path, summary) ->
            FfiNotePresence(
                storagePath = path,
                activeCount = summary.activeCount.coerceAtLeast(0).toUInt(),
                lastSeenMs = summary.lastSeenMs ?: 0L,
            )
        },
        liveProperties = liveProperties.map { (path, props) ->
            FfiLiveNoteProperties(
                storagePath = path,
                properties = props.mapValues { (_, obs) -> obs.toFfi() },
            )
        },
        availableLivePropertyKeys = availableLivePropertyKeys.toList(),
        unseenPaths = unseenPaths.toList(),
        hiddenPathPrefixes = hiddenPathPrefixes,
        includeHidden = includeHidden,
        includeViewNotes = includeViewNotes,
        excludingHostPath = excludingHostPath,
        candidatePath = candidatePath,
        stickyRetention = stickyRetention?.toFfi(),
        usesSort = usesSort,
        timeZone = timeZone,
        nowMs = nowMs,
    )

    private fun ViewStickyRetention.Input.toFfi(): FfiStickyRetentionInput = FfiStickyRetentionInput(
        retainedEntryPaths = retainedEntryPaths,
        retainedTodos = retainedTodos.map { t ->
            FfiRetainedTodo(
                id = t.id,
                pagePath = t.pagePath,
                displayText = t.displayText,
                lineLocation = t.lineLocation.coerceAtLeast(0).toUInt(),
            )
        },
        lastPageTodoSignatures = lastPageTodoSignatures.mapValues { (_, list) ->
            list.map { sig -> FfiPageTodoSignature(id = sig.id, displayText = sig.displayText) }
        },
        retainedCalendarItems = retainedCalendarItems.map { c ->
            FfiRetainedCalendarItem(id = c.id, pagePath = c.pagePath)
        },
    )

    private fun WorkspaceView.toFfi(): FfiViewDocument = FfiViewDocument(
        id = id,
        title = title,
        icon = icon,
        extendsPath = extendsPath,
        filter = filter.toFfi(),
        sort = sort.toFfi(),
        viewAs = when (viewAs) {
            ViewPresentation.NOTES -> FfiViewPresentation.NOTES
            ViewPresentation.TODOS -> FfiViewPresentation.TODOS
            ViewPresentation.CALENDAR -> FfiViewPresentation.CALENDAR
            ViewPresentation.CONTACTS -> FfiViewPresentation.CONTACTS
            ViewPresentation.KANBAN -> FfiViewPresentation.KANBAN
        },
        notesLayout = when (notesLayout) {
            NotesViewLayout.LIST -> FfiNotesViewLayout.LIST
            NotesViewLayout.CARDS -> FfiNotesViewLayout.CARDS
        },
        todoLayout = when (todoLayout) {
            TodoViewLayout.NESTED -> FfiTodoViewLayout.NESTED
            TodoViewLayout.GROUPED -> FfiTodoViewLayout.GROUPED
            TodoViewLayout.LIST -> FfiTodoViewLayout.LIST
        },
        calendarLayout = when (calendarLayout) {
            CalendarViewLayout.MONTH -> FfiCalendarViewLayout.MONTH
            CalendarViewLayout.AGENDA -> FfiCalendarViewLayout.AGENDA
        },
        kanbanConfig = kanbanConfig?.let { kc ->
            FfiKanbanBoardConfig(
                columns = kc.columns.map { it.toFfi() },
                childNotes = when (kc.childNotes) {
                    KanbanChildNotesMode.SEPARATE -> FfiKanbanChildNotesMode.SEPARATE
                    KanbanChildNotesMode.GROUPED -> FfiKanbanChildNotesMode.GROUPED
                    KanbanChildNotesMode.HIDDEN -> FfiKanbanChildNotesMode.HIDDEN
                },
                openTarget = kc.openTarget.wireValue,
            )
        },
        showMatchingCount = showMatchingCount,
        showUnreadIndicator = showUnreadIndicator,
        rowProperties = rowProperties,
    )

    private fun KanbanColumn.toFfi(): FfiKanbanColumn = FfiKanbanColumn(
        id = id,
        title = title,
        color = when (color) {
            KanbanColumnColor.BLUE -> FfiKanbanColumnColor.BLUE
            KanbanColumnColor.INDIGO -> FfiKanbanColumnColor.INDIGO
            KanbanColumnColor.PURPLE -> FfiKanbanColumnColor.PURPLE
            KanbanColumnColor.PINK -> FfiKanbanColumnColor.PINK
            KanbanColumnColor.RED -> FfiKanbanColumnColor.RED
            KanbanColumnColor.ORANGE -> FfiKanbanColumnColor.ORANGE
            KanbanColumnColor.YELLOW -> FfiKanbanColumnColor.YELLOW
            KanbanColumnColor.GREEN -> FfiKanbanColumnColor.GREEN
            KanbanColumnColor.TEAL -> FfiKanbanColumnColor.TEAL
            KanbanColumnColor.SLATE -> FfiKanbanColumnColor.SLATE
        },
        startsFolded = startsFolded,
        isFallback = isFallback,
        filter = filter.toFfi(),
        childPropertyKey = childPropertyKey,
    )

    private fun SortSpec.toFfi(): FfiSortSpec = FfiSortSpec(
        clauses = clauses.map { c ->
            FfiSortClause(
                key = when (val k = c.key) {
                    SortKey.Title -> FfiSortKey.Title
                    SortKey.CreatedAt -> FfiSortKey.CreatedAt
                    SortKey.UpdatedAt -> FfiSortKey.UpdatedAt
                    SortKey.LastPresence -> FfiSortKey.LastPresence
                    SortKey.MatchingCount -> FfiSortKey.MatchingCount
                    is SortKey.Property -> FfiSortKey.Property(k.key)
                },
                direction = when (c.direction) {
                    SortDirection.ASCENDING -> FfiSortDirection.ASC
                    SortDirection.DESCENDING -> FfiSortDirection.DESC
                },
            )
        },
        limit = limit?.takeIf { it > 0L }?.coerceAtMost(UInt.MAX_VALUE.toLong())?.toUInt(),
    )

    private fun FilterGroup.toFfi(): FfiFilterTree {
        val groups = mutableListOf<FfiFilterGroupNode>()
        val rules = mutableListOf<FfiFilterRuleNode>()

        fun visit(g: FilterGroup): UInt {
            val myIdx = groups.size
            groups.add(
                FfiFilterGroupNode(
                    id = g.id,
                    matchMode = when (g.match) {
                        FilterMatchMode.ALL -> FfiFilterMatchMode.ALL
                        FilterMatchMode.ANY -> FfiFilterMatchMode.ANY
                    },
                    children = emptyList(),
                )
            )
            val refs = g.children.map { child ->
                when (child) {
                    is FilterNode.Group -> FfiFilterChildRef.Group(visit(child.group))
                    is FilterNode.Rule -> {
                        val rIdx = rules.size.toUInt()
                        rules.add(child.rule.toFfi())
                        FfiFilterChildRef.Rule(rIdx)
                    }
                }
            }
            groups[myIdx] = groups[myIdx].copy(children = refs)
            return myIdx.toUInt()
        }

        val rootIdx = visit(this)
        return FfiFilterTree(rootGroupIndex = rootIdx, groups = groups, rules = rules)
    }

    private fun FilterRule.toFfi(): FfiFilterRuleNode = FfiFilterRuleNode(
        id = id,
        field = when (val f = field) {
            FilterField.Type -> FfiFilterField.Type
            FilterField.Status -> FfiFilterField.Status
            FilterField.Assigned -> FfiFilterField.Property("assigned to")
            FilterField.Mentions -> FfiFilterField.Mentions
            FilterField.Path -> FfiFilterField.Path
            FilterField.Tags -> FfiFilterField.Tags
            FilterField.Due -> FfiFilterField.Property("due")
            FilterField.Date -> FfiFilterField.Property("date")
            FilterField.DateRange -> FfiFilterField.Property("date-range")
            FilterField.CreatedAt -> FfiFilterField.CreatedAt
            FilterField.UpdatedAt -> FfiFilterField.UpdatedAt
            FilterField.Presence -> FfiFilterField.Presence
            FilterField.LastPresence -> FfiFilterField.LastPresence
            FilterField.Text -> FfiFilterField.Text
            is FilterField.Property -> FfiFilterField.Property(f.key)
        },
        op = when (op) {
            FilterOperator.EQUALS -> FfiFilterOperator.EQUALS
            FilterOperator.NOT_EQUALS -> FfiFilterOperator.NOT_EQUALS
            FilterOperator.IN_LIST -> FfiFilterOperator.IN_LIST
            FilterOperator.NOT_IN_LIST -> FfiFilterOperator.NOT_IN_LIST
            FilterOperator.STARTS_WITH -> FfiFilterOperator.STARTS_WITH
            FilterOperator.CONTAINS -> FfiFilterOperator.CONTAINS
            FilterOperator.LESS_THAN -> FfiFilterOperator.LESS_THAN
            FilterOperator.LESS_THAN_OR_EQUAL -> FfiFilterOperator.LESS_THAN_OR_EQUAL
            FilterOperator.GREATER_THAN -> FfiFilterOperator.GREATER_THAN
            FilterOperator.GREATER_THAN_OR_EQUAL -> FfiFilterOperator.GREATER_THAN_OR_EQUAL
            FilterOperator.EXISTS -> FfiFilterOperator.EXISTS
            FilterOperator.IS_EMPTY -> FfiFilterOperator.IS_EMPTY
        },
        value = when (val v = value) {
            FilterValue.None -> FfiFilterValue.None
            is FilterValue.Str -> FfiFilterValue.Str(v.value)
            is FilterValue.StringList -> FfiFilterValue.StringList(v.values)
            is FilterValue.BoundedPaths -> FfiFilterValue.BoundedPaths(v.paths, v.maxDepth)
            is FilterValue.DateVal -> FfiFilterValue.Date(
                when (val d = v.value) {
                    is FilterDateValue.Absolute -> FfiFilterDateValue.Absolute(d.iso)
                    is FilterDateValue.RelativeDays -> FfiFilterDateValue.RelativeDays(d.days)
                    is FilterDateValue.Relative -> FfiFilterDateValue.Relative(
                        amount = d.amount.coerceAtLeast(0).toUInt(),
                        unit = when (d.unit) {
                            RelativeDateUnit.MINUTES -> FfiRelativeDateUnit.MINUTES
                            RelativeDateUnit.HOURS -> FfiRelativeDateUnit.HOURS
                            RelativeDateUnit.DAYS -> FfiRelativeDateUnit.DAYS
                            RelativeDateUnit.WEEKS -> FfiRelativeDateUnit.WEEKS
                            RelativeDateUnit.MONTHS -> FfiRelativeDateUnit.MONTHS
                        },
                        direction = when (d.direction) {
                            RelativeDateDirection.AGO -> FfiRelativeDateDirection.AGO
                            RelativeDateDirection.FROM_NOW -> FfiRelativeDateDirection.FROM_NOW
                        },
                    )
                    is FilterDateValue.Window -> FfiFilterDateValue.Window(
                        direction = when (d.direction) {
                            DateWindowDirection.PAST -> FfiRelativeWindowDirection.PAST
                            DateWindowDirection.NEXT -> FfiRelativeWindowDirection.NEXT
                        },
                        days = d.days.coerceAtLeast(1).toUInt(),
                    )
                    is FilterDateValue.Preset -> FfiFilterDateValue.Preset(
                        when (d.preset) {
                            DateFilterPreset.OVERDUE -> FfiDateFilterPreset.OVERDUE
                            DateFilterPreset.TODAY -> FfiDateFilterPreset.TODAY
                            DateFilterPreset.NEXT_7_DAYS -> FfiDateFilterPreset.NEXT7_DAYS
                            DateFilterPreset.PAST_7_DAYS -> FfiDateFilterPreset.PAST7_DAYS
                            DateFilterPreset.HAS_DATE -> FfiDateFilterPreset.HAS_DATE
                        }
                    )
                }
            )
        },
    )

    // MARK: - FFI -> Domain Mappers

    private fun FfiViewDocument.toDomain(): WorkspaceView = WorkspaceView(
        id = id,
        title = title,
        icon = icon,
        isPinned = false,
        filter = filter.toDomain(),
        sort = sort.toDomain(),
        viewAs = when (viewAs) {
            FfiViewPresentation.NOTES -> ViewPresentation.NOTES
            FfiViewPresentation.TODOS -> ViewPresentation.TODOS
            FfiViewPresentation.CALENDAR -> ViewPresentation.CALENDAR
            FfiViewPresentation.CONTACTS -> ViewPresentation.CONTACTS
            FfiViewPresentation.KANBAN -> ViewPresentation.KANBAN
        },
        notesLayout = when (notesLayout) {
            FfiNotesViewLayout.LIST -> NotesViewLayout.LIST
            FfiNotesViewLayout.CARDS -> NotesViewLayout.CARDS
        },
        todoLayout = when (todoLayout) {
            FfiTodoViewLayout.NESTED -> TodoViewLayout.NESTED
            FfiTodoViewLayout.GROUPED -> TodoViewLayout.GROUPED
            FfiTodoViewLayout.LIST -> TodoViewLayout.LIST
        },
        calendarLayout = when (calendarLayout) {
            FfiCalendarViewLayout.MONTH -> CalendarViewLayout.MONTH
            FfiCalendarViewLayout.AGENDA -> CalendarViewLayout.AGENDA
        },
        showMatchingCount = showMatchingCount,
        showUnreadIndicator = showUnreadIndicator,
        extendsPath = extendsPath,
        kanbanConfig = kanbanConfig?.let { kc ->
            KanbanBoardConfig(
                columns = kc.columns.map { it.toDomain() },
                childNotes = when (kc.childNotes) {
                    FfiKanbanChildNotesMode.SEPARATE -> KanbanChildNotesMode.SEPARATE
                    FfiKanbanChildNotesMode.GROUPED -> KanbanChildNotesMode.GROUPED
                    FfiKanbanChildNotesMode.HIDDEN -> KanbanChildNotesMode.HIDDEN
                },
                openTarget = DispositionKind.parseWire(kc.openTarget)
                    ?.takeIf(KanbanOpenTargets::isAllowed)
                    ?: KanbanOpenTargets.defaultDisposition,
            )
        },
        rowProperties = rowProperties,
    )

    private fun FfiKanbanColumn.toDomain(): KanbanColumn = KanbanColumn(
        id = id,
        title = title,
        color = color.toDomain(),
        startsFolded = startsFolded,
        isFallback = isFallback,
        filter = filter.toDomain(),
        childPropertyKey = childPropertyKey,
    )

    private fun FfiKanbanColumnColor.toDomain(): KanbanColumnColor = when (this) {
        FfiKanbanColumnColor.BLUE -> KanbanColumnColor.BLUE
        FfiKanbanColumnColor.INDIGO -> KanbanColumnColor.INDIGO
        FfiKanbanColumnColor.PURPLE -> KanbanColumnColor.PURPLE
        FfiKanbanColumnColor.PINK -> KanbanColumnColor.PINK
        FfiKanbanColumnColor.RED -> KanbanColumnColor.RED
        FfiKanbanColumnColor.ORANGE -> KanbanColumnColor.ORANGE
        FfiKanbanColumnColor.YELLOW -> KanbanColumnColor.YELLOW
        FfiKanbanColumnColor.GREEN -> KanbanColumnColor.GREEN
        FfiKanbanColumnColor.TEAL -> KanbanColumnColor.TEAL
        FfiKanbanColumnColor.SLATE -> KanbanColumnColor.SLATE
    }

    private fun FfiKanbanColumnWriteAction.toDomain(): KanbanColumnWriteAction = when (this) {
        is FfiKanbanColumnWriteAction.SetProperty ->
            if (KanbanBoard.isAssignee(key)) KanbanColumnWriteAction.SetAssignee(value)
            else KanbanColumnWriteAction.SetProperty(key, value)
        is FfiKanbanColumnWriteAction.RemoveProperty ->
            if (KanbanBoard.isAssignee(key)) KanbanColumnWriteAction.ClearAssignee
            else KanbanColumnWriteAction.RemoveProperty(key)
        is FfiKanbanColumnWriteAction.SetPropertyToCurrentUser ->
            if (KanbanBoard.isAssignee(key)) KanbanColumnWriteAction.SetAssignee(ViewAssigneeToken.CURRENT_USER)
            else KanbanColumnWriteAction.SetPropertyToCurrentUser(key)
        is FfiKanbanColumnWriteAction.AddTags -> KanbanColumnWriteAction.AddTags(tags)
        is FfiKanbanColumnWriteAction.MoveToDirectory -> KanbanColumnWriteAction.MoveToDirectory(directory)
    }

    private fun FfiSortSpec.toDomain(): SortSpec {
        val mapped = clauses.map { c ->
            SortClause(
                key = when (val k = c.key) {
                    FfiSortKey.Title -> SortKey.Title
                    FfiSortKey.CreatedAt -> SortKey.CreatedAt
                    FfiSortKey.UpdatedAt -> SortKey.UpdatedAt
                    FfiSortKey.LastPresence -> SortKey.LastPresence
                    FfiSortKey.MatchingCount -> SortKey.MatchingCount
                    is FfiSortKey.Property -> SortKey.Property(k.key)
                },
                direction = when (c.direction) {
                    FfiSortDirection.ASC -> SortDirection.ASCENDING
                    FfiSortDirection.DESC -> SortDirection.DESCENDING
                },
            )
        }.ifEmpty { SortSpec.DEFAULT_RECENT.clauses }
        return SortSpec(clauses = mapped, limit = limit?.toLong()?.takeIf { it > 0L })
    }

    private fun FfiFilterTree.toDomain(): FilterGroup {
        if (groups.isEmpty()) return FilterGroup()
        fun build(idx: UInt): FilterGroup {
            val node = groups.getOrNull(idx.toInt()) ?: return FilterGroup()
            val children = node.children.mapNotNull { ref ->
                when (ref) {
                    is FfiFilterChildRef.Group -> FilterNode.Group(build(ref.index))
                    is FfiFilterChildRef.Rule -> rules.getOrNull(ref.index.toInt())?.let {
                        FilterNode.Rule(it.toDomain())
                    }
                }
            }
            return FilterGroup(
                id = node.id,
                match = when (node.matchMode) {
                    FfiFilterMatchMode.ALL -> FilterMatchMode.ALL
                    FfiFilterMatchMode.ANY -> FilterMatchMode.ANY
                },
                children = children,
            )
        }
        return build(rootGroupIndex)
    }

    private fun FfiFilterRuleNode.toDomain(): FilterRule = FilterRule(
        id = id,
        field = when (val f = field) {
            FfiFilterField.Type -> FilterField.Type
            FfiFilterField.Status -> FilterField.Status
            FfiFilterField.Mentions -> FilterField.Mentions
            FfiFilterField.Path -> FilterField.Path
            FfiFilterField.Tags -> FilterField.Tags
            FfiFilterField.CreatedAt -> FilterField.CreatedAt
            FfiFilterField.UpdatedAt -> FilterField.UpdatedAt
            FfiFilterField.Presence -> FilterField.Presence
            FfiFilterField.LastPresence -> FilterField.LastPresence
            FfiFilterField.Text -> FilterField.Text
            is FfiFilterField.Property -> when (f.key.trim().lowercase(Locale.ROOT).replace('_', ' ').replace('-', ' ')) {
                "assigned to" -> FilterField.Assigned
                "due" -> FilterField.Due
                "date" -> FilterField.Date
                "date range" -> FilterField.DateRange
                else -> FilterField.Property(f.key)
            }
        },
        op = when (op) {
            FfiFilterOperator.EQUALS -> FilterOperator.EQUALS
            FfiFilterOperator.NOT_EQUALS -> FilterOperator.NOT_EQUALS
            FfiFilterOperator.IN_LIST -> FilterOperator.IN_LIST
            FfiFilterOperator.NOT_IN_LIST -> FilterOperator.NOT_IN_LIST
            FfiFilterOperator.STARTS_WITH -> FilterOperator.STARTS_WITH
            FfiFilterOperator.CONTAINS -> FilterOperator.CONTAINS
            FfiFilterOperator.LESS_THAN -> FilterOperator.LESS_THAN
            FfiFilterOperator.LESS_THAN_OR_EQUAL -> FilterOperator.LESS_THAN_OR_EQUAL
            FfiFilterOperator.GREATER_THAN -> FilterOperator.GREATER_THAN
            FfiFilterOperator.GREATER_THAN_OR_EQUAL -> FilterOperator.GREATER_THAN_OR_EQUAL
            FfiFilterOperator.EXISTS -> FilterOperator.EXISTS
            FfiFilterOperator.IS_EMPTY -> FilterOperator.IS_EMPTY
        },
        value = when (val v = value) {
            FfiFilterValue.None -> FilterValue.None
            is FfiFilterValue.Str -> FilterValue.Str(v.value)
            is FfiFilterValue.StringList -> FilterValue.StringList(v.values)
            is FfiFilterValue.BoundedPaths ->
                if (v.maxDepth > 0) FilterValue.BoundedPaths(v.paths, v.maxDepth)
                else FilterValue.StringList(v.paths)
            is FfiFilterValue.Date -> FilterValue.DateVal(
                when (val d = v.value) {
                    is FfiFilterDateValue.Absolute -> FilterDateValue.Absolute(d.iso)
                    is FfiFilterDateValue.RelativeDays -> FilterDateValue.RelativeDays(d.days)
                    is FfiFilterDateValue.Relative -> FilterDateValue.Relative(
                        amount = d.amount.toInt(),
                        unit = when (d.unit) {
                            FfiRelativeDateUnit.MINUTES -> RelativeDateUnit.MINUTES
                            FfiRelativeDateUnit.HOURS -> RelativeDateUnit.HOURS
                            FfiRelativeDateUnit.DAYS -> RelativeDateUnit.DAYS
                            FfiRelativeDateUnit.WEEKS -> RelativeDateUnit.WEEKS
                            FfiRelativeDateUnit.MONTHS -> RelativeDateUnit.MONTHS
                        },
                        direction = when (d.direction) {
                            FfiRelativeDateDirection.AGO -> RelativeDateDirection.AGO
                            FfiRelativeDateDirection.FROM_NOW -> RelativeDateDirection.FROM_NOW
                        },
                    )
                    is FfiFilterDateValue.Window -> FilterDateValue.Window(
                        direction = when (d.direction) {
                            FfiRelativeWindowDirection.PAST -> DateWindowDirection.PAST
                            FfiRelativeWindowDirection.NEXT -> DateWindowDirection.NEXT
                        },
                        days = d.days.toInt().coerceAtLeast(1),
                    )
                    is FfiFilterDateValue.Preset -> FilterDateValue.Preset(
                        when (d.preset) {
                            FfiDateFilterPreset.OVERDUE -> DateFilterPreset.OVERDUE
                            FfiDateFilterPreset.TODAY -> DateFilterPreset.TODAY
                            FfiDateFilterPreset.NEXT7_DAYS -> DateFilterPreset.NEXT_7_DAYS
                            FfiDateFilterPreset.PAST7_DAYS -> DateFilterPreset.PAST_7_DAYS
                            FfiDateFilterPreset.HAS_DATE -> DateFilterPreset.HAS_DATE
                        }
                    )
                }
            )
        },
    )

    private fun FfiViewEvaluationResult.toDomain(): ViewEvaluationResult = ViewEvaluationResult(
        entries = entries.map { it.toDomain() },
        todoGroups = todoGroups.map { it.toDomain() },
        calendarItems = calendarItems.map { it.toDomain() },
        kanbanBoard = kanbanBoard?.let { board ->
            KanbanBoardResult(
                buckets = board.buckets.map { bucket ->
                    val col = bucket.column?.toDomain() ?: KanbanColumn(
                        id = bucket.id,
                        title = bucket.title,
                        color = bucket.color.toDomain(),
                        startsFolded = bucket.startsFolded,
                        isFallback = bucket.isCatchAll,
                    )
                    KanbanBucket(
                        column = col,
                        cards = bucket.cards.map { card ->
                            KanbanCardItem(
                                entry = card.entry.toDomain(),
                                children = card.children.map { child ->
                                    KanbanChildCard(
                                        entry = child.entry.toDomain(),
                                        propertyValue = child.propertyValue,
                                    )
                                },
                            )
                        },
                    )
                }
            )
        },
        matchingNotePaths = matchingNotePaths.toSet(),
        matchingCount = matchingCount.toInt(),
        hasUnread = hasUnread,
        nonMatchingEntryPaths = nonMatchingEntryPaths.toSet(),
        nonMatchingTodoIds = nonMatchingTodoIds.toSet(),
        nonMatchingTodoGroupPaths = nonMatchingTodoGroupPaths.toSet(),
        nonMatchingCalendarIds = nonMatchingCalendarIds.toSet(),
        pageTodoSignatures = pageTodoSignatures.mapValues { (_, list) ->
            list.map { sig -> ViewStickyRetention.PageTodoSignature(id = sig.id, displayText = sig.displayText) }
        },
        executionError = executionError,
    )

    private fun FfiViewEntry.toDomain(): WorkspaceEntrySummary {
        val props = frontmatterProperties
        val dueRaw = props["due"]
        val dueDate = dueRaw?.let(NoteDocument::parseISODate)
        return WorkspaceEntrySummary(
            path = storagePath,
            title = displayTitle.ifEmpty { title },
            preview = preview,
            updatedAtMs = updatedAtMs,
            dueDateString = dueRaw,
            dueDate = dueDate,
            tags = tags,
            isContact = documentKind == DocumentKind.CONTACT,
            phone = props["phone"],
            email = props["email"],
            role = props["role"],
            directoryLabel = directoryLabel,
            icon = icon,
            isPinned = isPinned,
            shortDescription = shortDescription,
            description = description,
            createdAt = createdAtMs?.takeIf { it > 0L }?.let(Instant::ofEpochMilli),
            frontmatterProperties = props,
            isView = documentKind == DocumentKind.VIEW,
            isDirectlyArchived = isArchived,
        )
    }

    private fun FfiViewTodoPageGroup.toDomain(): WorkspaceTodoPageGroup = WorkspaceTodoPageGroup(
        pagePath = pagePath,
        title = title,
        icon = icon,
        isContact = documentKind == DocumentKind.CONTACT,
        directoryLabel = directoryLabel,
        updatedAtMs = updatedAtMs,
        items = items.map { it.toDomain() },
        completedItems = completedItems.map { it.toDomain() },
    )

    private fun FfiViewTodoItem.toDomain(): WorkspaceTodoItem = WorkspaceTodoItem(
        id = id,
        pagePath = pagePath,
        lineLocation = lineLocation.toInt(),
        occurrenceIndex = occurrenceIndex.toInt(),
        indentLevel = indentLevel.toInt(),
        rawLineText = rawLineText,
        displayText = displayText,
        isChecked = isChecked,
        parentId = parentId,
        siblingGroup = siblingGroup,
        linkTarget = linkTarget,
        linkedNoteTitle = linkedNoteTitle,
        linkedNotePath = linkedNotePath,
    )

    private fun FfiViewCalendarItem.toDomain(): WorkspaceCalendarItem {
        val kind = when {
            propertyKey.equals("due", ignoreCase = true) -> WorkspaceCalendarItemKind.DUE
            propertyType == FfiPropertyType.DATE_RANGE || propertyKey.equals("date-range", ignoreCase = true) ->
                WorkspaceCalendarItemKind.DATE_RANGE
            else -> WorkspaceCalendarItemKind.DATE
        }
        return WorkspaceCalendarItem(
            id = id,
            pagePath = pagePath,
            title = title,
            icon = icon,
            isContact = documentKind == DocumentKind.CONTACT,
            directoryLabel = directoryLabel,
            topLevelFolder = null,
            updatedAtMs = updatedAtMs,
            dueDate = null,
            kind = kind,
            startEpochMs = startMs,
            endEpochMs = endMs,
            isAllDay = isAllDay,
            effectiveTags = emptySet(),
            effectiveMemberIds = emptySet(),
            mentionedFallbackNames = emptyList(),
            frontmatterProperties = emptyMap(),
        )
    }
}

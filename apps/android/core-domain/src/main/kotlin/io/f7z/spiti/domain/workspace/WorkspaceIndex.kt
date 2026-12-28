package io.f7z.spiti.domain.workspace

import io.f7z.spiti.domain.markdown.PropertyRegistry
import io.f7z.spiti.domain.markdown.PropertySchema
import io.f7z.spiti.domain.markdown.MarkdownBlockKind
import io.f7z.spiti.domain.markdown.MarkdownBlocks
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.WorkspaceHashtags
import io.f7z.spiti.domain.views.WorkspaceCalendarItem
import io.f7z.spiti.domain.views.ItemSortContext
import io.f7z.spiti.domain.views.ItemSorter
import io.f7z.spiti.domain.views.SortSpec
import io.f7z.spiti.domain.views.WorkspaceCalendarExtractor
import io.f7z.spiti.domain.views.WorkspaceCalendarSnapshot
import io.f7z.spiti.domain.views.WorkspacePageFilterMetadata
import io.f7z.spiti.domain.views.WorkspaceSearchIndex
import io.f7z.spiti.domain.views.WorkspaceTodoExtractor
import io.f7z.spiti.domain.views.WorkspaceTodoPageGroup
import io.f7z.spiti.domain.views.WorkspaceTodoSnapshot
import java.text.Normalizer
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.util.Locale

data class WorkspaceTagSummary(
    val tag: String,
    val count: Int
) {
    val id: String get() = tag
    val display: String get() = "#$tag"
}

data class DueLabel(
    val text: String,
    val isOverdue: Boolean,
    val isToday: Boolean
)

data class WorkspaceEntrySummary(
    val path: String,
    val title: String,
    val preview: String?,
    val updatedAtMs: Long,
    val dueDateString: String?,
    val dueDate: LocalDate?,
    val tags: List<String>,
    val isContact: Boolean,
    val phone: String?,
    val email: String?,
    val role: String?,
    val directoryLabel: String?,
    val icon: String?,
    val isPinned: Boolean,
    val checklistPreview: String? = null,
    val shortDescription: String? = null,
    val description: String? = null,
    val createdAt: Instant? = null,
    val calendarDate: LocalDate? = null,
    val dateRangeStartMs: Long? = null,
    val dateRangeEndMs: Long? = null,
    val dateRangeHasTime: Boolean = false,
    val dateRangeRaw: String? = null,
    val effectiveMemberIds: Set<String> = emptySet(),
    val frontmatterProperties: Map<String, String> = emptyMap(),
    val assignedMemberIds: Set<String> = emptySet(),
    val mentionedMemberIds: Set<String> = emptySet(),
    val isView: Boolean = false,
    val isDirectlyArchived: Boolean = false,
    val archivedAncestorPath: String? = null,
    val isDraft: Boolean = false,
    val isDiscoveryAdmitted: Boolean = true,
) {
    val id: String get() = path
    val isArchived: Boolean get() = isDirectlyArchived || archivedAncestorPath != null

    fun dueLabel(today: LocalDate = LocalDate.now()): DueLabel? {
        val due = dueDate ?: return null
        val days = ChronoUnit.DAYS.between(today, due)
        return when {
            days < 0 -> {
                val overdueDays = -days
                DueLabel(
                    text = if (overdueDays == 1L) "1 day overdue" else "$overdueDays days overdue",
                    isOverdue = true,
                    isToday = false
                )
            }
            days == 0L -> DueLabel("Due today", isOverdue = false, isToday = true)
            days == 1L -> DueLabel("Due tomorrow", isOverdue = false, isToday = false)
            else -> DueLabel("Due ${due.format(dueFormatter)}", isOverdue = false, isToday = false)
        }
    }

    companion object {
        private val dueFormatter = DateTimeFormatter.ofPattern("EEE MMM d", Locale.ENGLISH)
    }
}

class WorkspaceIndex(
    val entries: List<WorkspaceEntrySummary>,
    val allTags: List<WorkspaceTagSummary>,
    val contactTags: List<WorkspaceTagSummary>,
    val todos: WorkspaceTodoSnapshot = WorkspaceTodoSnapshot.EMPTY,
    val calendar: WorkspaceCalendarSnapshot = WorkspaceCalendarSnapshot.EMPTY,
    val allPropertyKeys: List<String> = emptyList(),
    val summaryPropertyKeys: List<String> = emptyList(),
    val propertyRegistry: PropertyRegistry = PropertyRegistry.EMPTY,
    val resolvedPropertiesByPath: Map<String, Map<String, ObservedProperty>> = emptyMap(),
    val unavailablePropertyKeys: Set<String> = emptySet(),
    private val sourceSearchIndex: WorkspaceSearchIndex? = null,
) {
    fun withLiveProperties(
        byPath: Map<String, Map<String, ObservedProperty>>,
        availableKeys: Set<String>,
    ): WorkspaceIndex {
        if (byPath.isEmpty() && availableKeys.isEmpty()) return this
        return WorkspaceIndex(
            entries = entries, allTags = allTags, contactTags = contactTags,
            todos = todos, calendar = calendar, allPropertyKeys = allPropertyKeys,
            summaryPropertyKeys = summaryPropertyKeys, propertyRegistry = propertyRegistry,
            resolvedPropertiesByPath = resolvedPropertiesByPath.mapValues { (path, captured) ->
                captured + byPath[path].orEmpty()
            },
            unavailablePropertyKeys = unavailablePropertyKeys - availableKeys,
            sourceSearchIndex = searchIndex,
        )
    }

    fun withResolvedPropertiesByPath(
        updated: Map<String, Map<String, ObservedProperty>>,
    ): WorkspaceIndex {
        val pluginKeys = linkedMapOf<String, String>()
        for (entry in entries) {
            if (!entry.isDiscoveryAdmitted || entry.excludesFromContentViews) continue
            val row = updated[entry.path] ?: continue
            for ((key, obs) in row) {
                if (!obs.isPlugin || obs.raw.isBlank()) continue
                val id = PropertySchema.normalizeKey(key)
                if (id.isNotEmpty() && id !in pluginKeys) pluginKeys[id] = key
            }
        }
        val nextAllPropertyKeys = (allPropertyKeys + pluginKeys.values)
            .distinctBy(PropertySchema::normalizeKey)
            .sortedWith(DomainCollator::compareCaseInsensitive)
        val nextSummaryPropertyKeys = (summaryPropertyKeys + pluginKeys.values)
            .distinctBy(PropertySchema::normalizeKey)
            .sortedWith(DomainCollator::compareCaseInsensitive)
        return WorkspaceIndex(
            entries = entries,
            allTags = allTags,
            contactTags = contactTags,
            todos = todos,
            calendar = calendar,
            allPropertyKeys = nextAllPropertyKeys,
            summaryPropertyKeys = nextSummaryPropertyKeys,
            propertyRegistry = propertyRegistry,
            resolvedPropertiesByPath = updated,
            unavailablePropertyKeys = unavailablePropertyKeys,
            sourceSearchIndex = searchIndex,
        )
    }

    val iconsByPath: Map<String, String> = buildMap {
        for (summary in this@WorkspaceIndex.entries) {
            val ic = summary.icon ?: continue
            val key = summary.path.lowercase(Locale.ROOT)
            if (!containsKey(key)) put(key, ic)
        }
    }

    private val entriesByLowerPath: Map<String, WorkspaceEntrySummary> = buildMap {
        for (summary in this@WorkspaceIndex.entries) {
            val key = summary.path.lowercase(Locale.ROOT)
            if (!containsKey(key)) put(key, summary)
        }
    }

    val notePaths: WorkspacePath.Catalog by lazy {
        WorkspacePath.Catalog(entries.asSequence().filterNot { it.isDraft }.map { it.path }.asIterable())
    }

    val searchIndex: WorkspaceSearchIndex = sourceSearchIndex ?: WorkspaceSearchIndex.build(
        entries = entries,
        entriesByLowerPath = entriesByLowerPath,
        todos = todos,
        calendar = calendar,
        notePaths = notePaths,
    )

    fun entry(forPath: String): WorkspaceEntrySummary? =
        entriesByLowerPath[forPath.lowercase(Locale.ROOT)]

    val activeEntries: List<WorkspaceEntrySummary> by lazy { entries.filter { it.isDiscoveryAdmitted } }

    val activeTodoGroups: List<WorkspaceTodoPageGroup> by lazy {
        todos.sourceGroups.filter { entry(it.pagePath)?.isDiscoveryAdmitted == true }
    }

    val activeCalendarItems: List<WorkspaceCalendarItem> by lazy {
        calendar.items.filter { entry(it.pagePath)?.isDiscoveryAdmitted == true }
    }

    fun isContact(path: String): Boolean =
        entry(path)?.isContact == true

    fun upcomingDueItems(
        withinDays: Int = 7,
        today: LocalDate = LocalDate.now()
    ): List<WorkspaceEntrySummary> {
        val cutoff = today.plusDays(withinDays.toLong())
        return activeEntries
            .filter { entry ->
                val due = entry.dueDate ?: return@filter false
                !due.isAfter(cutoff)
            }
            .sortedWith { lhs, rhs ->
                val ld = lhs.dueDate ?: LocalDate.MAX
                val rd = rhs.dueDate ?: LocalDate.MAX
                val cmp = ld.compareTo(rd)
                if (cmp != 0) cmp else DomainCollator.compareCaseInsensitive(lhs.title, rhs.title)
            }
    }

    val pinnedItems: List<WorkspaceEntrySummary>
        get() = activeEntries
            .filter { it.isPinned }
            .sortedWith { lhs, rhs ->
                val cmp = DomainCollator.compareStandard(lhs.title, rhs.title)
                if (cmp != 0) cmp else lhs.path.compareTo(rhs.path)
            }

    fun recentItems(
        limit: Int = 30,
        excludingPinned: Boolean = false,
        excludingContacts: Boolean = false,
        scope: WorkspaceScope = WorkspaceScope.home
    ): List<WorkspaceEntrySummary> = activeEntries
        .filter { entry ->
            scope.contains(entry.path) &&
                (!excludingPinned || !entry.isPinned) &&
                (!excludingContacts || !entry.isContact)
        }
        .sortedWith { lhs, rhs ->
            if (lhs.updatedAtMs != rhs.updatedAtMs) {
                rhs.updatedAtMs.compareTo(lhs.updatedAtMs)
            } else {
                DomainCollator.compareCaseInsensitive(lhs.path, rhs.path)
            }
        }
        .take(limit)

    val contacts: List<WorkspaceEntrySummary>
        get() = contacts(WorkspaceScope.home)

    fun contacts(scope: WorkspaceScope): List<WorkspaceEntrySummary> = activeEntries
        .filter { it.isContact && scope.contains(it.path) }
        .sortedWith { lhs, rhs -> DomainCollator.compareCaseInsensitive(lhs.title, rhs.title) }

    fun tags(scope: WorkspaceScope): List<WorkspaceTagSummary> {
        if (scope.isHome) return allTags
        val counts = mutableMapOf<String, Int>()
        for (entry in activeEntries) {
            if (!scope.contains(entry.path)) continue
            for (tag in entry.tags) {
                counts[tag] = (counts[tag] ?: 0) + 1
            }
        }
        return sortedTagSummaries(counts)
    }

    fun contactTags(scope: WorkspaceScope): List<WorkspaceTagSummary> {
        if (scope.isHome) return contactTags
        val counts = mutableMapOf<String, Int>()
        for (entry in activeEntries) {
            if (entry.isContact && scope.contains(entry.path)) {
                for (tag in entry.tags) {
                    counts[tag] = (counts[tag] ?: 0) + 1
                }
            }
        }
        return sortedTagSummaries(counts)
    }

    fun directoryCards(
        documentPath: String,
        excludingLinkedInBody: String? = null,
        sort: SortSpec = SortSpec.DEFAULT_RECENT,
        sortContext: ItemSortContext = ItemSortContext(resolvedPropertiesByPath = resolvedPropertiesByPath),
    ): List<WorkspaceEntrySummary> {
        if (isContact(documentPath)) return emptyList()
        val dir = WorkspacePath.companionDirectory(documentPath)
        val linkedLowerPaths = if (excludingLinkedInBody != null) {
            MarkdownBlocks.extractLinkedWorkspacePaths(excludingLinkedInBody, documentPath)
                .mapTo(mutableSetOf()) { it.lowercase(Locale.ROOT) }
        } else {
            emptySet()
        }
        val children = activeEntries.filter { entry ->
            if (entry.path.equals(documentPath, ignoreCase = true)) return@filter false
            if (entry.isContact) return@filter false
            if (entry.path.lowercase(Locale.ROOT) in linkedLowerPaths) return@filter false
            val parent = WorkspacePath.parentDirectory(entry.path)
            if (parent.equals(dir, ignoreCase = true)) return@filter true
            notePaths.isFolderReadme(entry.path) && WorkspacePath.parentDirectory(parent).equals(dir, ignoreCase = true)
        }
        return ItemSorter.sort(children, sort, sortContext.zone, sortContext::forEntry)
    }

    fun directoryCardsForReadme(readmePath: String): List<WorkspaceEntrySummary> {
        if (!WorkspacePath.isReadme(readmePath)) return emptyList()
        return directoryCards(readmePath)
    }

    fun search(
        query: String,
        selectedTag: String? = null,
        contactsOnly: Boolean = false,
        scope: WorkspaceScope = WorkspaceScope.home,
        textForPath: (String) -> String
    ): List<WorkspaceEntrySummary> {
        val tags = if (selectedTag != null) setOf(selectedTag) else emptySet()
        return search(
            query = query,
            selectedTags = tags,
            contactsOnly = contactsOnly,
            scope = scope,
            textForPath = textForPath
        )
    }

    fun search(
        query: String,
        selectedTags: Set<String>,
        contactsOnly: Boolean = false,
        scope: WorkspaceScope = WorkspaceScope.home,
        textForPath: (String) -> String
    ): List<WorkspaceEntrySummary> {
        val trimmed = query.trim()
        val normalizedTags = selectedTags
            .map { it.trim('#', ' ', '\t', '\n', '\r').lowercase(Locale.ROOT) }
            .filter { it.isNotEmpty() }
            .toSet()
        val queryTag = if (trimmed.startsWith("#")) trimmed.drop(1).lowercase(Locale.ROOT) else null
        val typoQuery = TypoQuery.parse(trimmed)

        return activeEntries
            .mapNotNull { entry ->
                if (!scope.contains(entry.path)) return@mapNotNull null
                if (contactsOnly && !entry.isContact) return@mapNotNull null
                if (normalizedTags.isNotEmpty() && entry.tags.none { it in normalizedTags }) {
                    return@mapNotNull null
                }
                if (trimmed.isEmpty()) {
                    return@mapNotNull if (normalizedTags.isNotEmpty() || contactsOnly) entry to true else null
                }
                if (!queryTag.isNullOrEmpty() && entry.tags.any { it.contains(queryTag) }) {
                    return@mapNotNull entry to true
                }
                val summaryFields = listOfNotNull(entry.title, entry.path, entry.role, entry.phone, entry.email) + entry.tags
                if (summaryFields.any { it.contains(trimmed, ignoreCase = true) }) {
                    return@mapNotNull entry to true
                }
                val doc = NoteDocument(textForPath(entry.path))
                if (doc.customProperties.any {
                        it.key.contains(trimmed, ignoreCase = true) ||
                            it.value.contains(trimmed, ignoreCase = true)
                    }
                ) {
                    return@mapNotNull entry to true
                }
                val bodyPlain = DomainPlainSummary.plainText(doc.body)
                if (bodyPlain.contains(trimmed, ignoreCase = true)) {
                    return@mapNotNull entry to true
                }
                if (typoQuery != null) {
                    val textFields = listOfNotNull(entry.title, entry.path, bodyPlain, entry.role)
                    if (textFields.any { typoQuery.matches(it) }) {
                        return@mapNotNull entry to false
                    }
                }
                null
            }
            .sortedWith { lhs, rhs ->
                if (lhs.second != rhs.second) {
                    if (lhs.second) -1 else 1
                } else if (!contactsOnly && lhs.first.updatedAtMs != rhs.first.updatedAtMs) {
                    rhs.first.updatedAtMs.compareTo(lhs.first.updatedAtMs)
                } else {
                    DomainCollator.compareCaseInsensitive(lhs.first.title, rhs.first.title)
                }
            }
            .map { it.first }
    }

    private data class Page(
        val source: String,
        val summary: WorkspaceEntrySummary,
        val customPropertyKeys: List<Pair<String, String>>,
        val builtInSummaryPropertyKeys: List<String>,
        val todo: Pair<WorkspaceTodoPageGroup, Map<String, String>>?,
        val calendar: Pair<List<io.f7z.spiti.domain.views.WorkspaceCalendarItem>, Map<String, String>>
    )

    class PageCache {
        private val pages = mutableMapOf<String, Page>()
        private var cachedZone: ZoneId? = null

        fun build(
            paths: List<String>,
            textForPath: (String) -> String,
            modifiedAtMsForPath: (String) -> Long,
            createdAtMsForPath: (String) -> Long = { 0L },
            zoneId: ZoneId = ZoneId.systemDefault(),
            propertyRegistry: PropertyRegistry = PropertyRegistry.EMPTY,
            resolvedPropertiesByPath: Map<String, Map<String, ObservedProperty>> = emptyMap(),
            archiveAncestors: Map<String, String> = emptyMap(),
            activePaths: Set<String> = paths.toSet(),
            draftPaths: Set<String> = emptySet(),
            unavailablePropertyKeys: Set<String> = emptySet(),
        ): WorkspaceIndex {
            if (cachedZone != zoneId) {
                pages.clear()
                cachedZone = zoneId
            }
            val livePages = mutableMapOf<String, Page>()
            val ordered = paths.map { path ->
                val source = textForPath(path)
                val updatedAtMs = modifiedAtMsForPath(path)
                val createdAtMs = createdAtMsForPath(path)
                val createdAt = if (createdAtMs > 0L) Instant.ofEpochMilli(createdAtMs) else null
                val cached = pages[path]
                val page = if (
                    cached != null &&
                    cached.source == source &&
                    cached.summary.updatedAtMs == updatedAtMs &&
                    cached.summary.createdAt == createdAt
                ) {
                    cached
                } else {
                    buildPage(path, source, updatedAtMs, createdAt, zoneId)
                }
                livePages[path] = page
                page
            }
            pages.clear()
            pages.putAll(livePages)
            return assemble(ordered, propertyRegistry, resolvedPropertiesByPath, archiveAncestors, activePaths, draftPaths, unavailablePropertyKeys)
        }
    }

    companion object {
        fun build(
            paths: List<String>,
            textForPath: (String) -> String,
            modifiedAtMsForPath: (String) -> Long = { 0L },
            createdAtMsForPath: (String) -> Long = { 0L },
            zoneId: ZoneId = ZoneId.systemDefault(),
            propertyRegistry: PropertyRegistry = PropertyRegistry.EMPTY,
        ): WorkspaceIndex {
            val pages = paths.map { path -> buildPage(
                path, textForPath(path), modifiedAtMsForPath(path),
                createdAtMsForPath(path).takeIf { it > 0L }?.let(Instant::ofEpochMilli), zoneId,
            ) }
            val observations = pages.associate { page ->
                page.summary.path to ObservedProperty.draft(page.summary.frontmatterProperties, propertyRegistry)
            }
            return assemble(pages, propertyRegistry, observations, emptyMap(), paths.toSet(), emptySet(), emptySet())
        }

        private fun buildPage(
            path: String,
            source: String,
            updatedAtMs: Long,
            createdAt: Instant?,
            zoneId: ZoneId
        ): Page {
            val document = NoteDocument(source)
            val customPropertyKeys = document.customProperties.map { it.id to it.key }
            val builtInKeys = document.builtInSummaryPropertyKeys
            val body = document.body
            val noteSummary = DomainPlainSummary.summarize(body)
            val fallbackTitle = WorkspacePath.displayName(path)
            val title = if (noteSummary.isUntitled) fallbackTitle else noteSummary.title
            val preview = twoLinePreview(body, omittingTitle = if (noteSummary.isUntitled) null else noteSummary.title)
            val tags = WorkspaceHashtags.extract(body)
            val isContact = document.isContact
            val dir = WorkspacePath.parentDirectory(path)
            val dateRange = document.dateRange
            val descriptions = document.linkedDescriptions

            var summary = WorkspaceEntrySummary(
                path = path,
                title = title,
                preview = preview,
                updatedAtMs = updatedAtMs,
                dueDateString = document.dueDateString,
                dueDate = document.dueDate,
                tags = tags,
                isContact = isContact,
                phone = document.propertyValue("phone"),
                email = document.propertyValue("email"),
                role = document.propertyValue("role") ?: document.propertyValue("company"),
                directoryLabel = dir.ifEmpty { null },
                icon = document.icon,
                isPinned = document.isPinned,
                shortDescription = descriptions.short,
                description = descriptions.long,
                createdAt = createdAt,
                calendarDate = document.calendarDate,
                dateRangeStartMs = dateRange?.toStartInstant(zoneId)?.toEpochMilli(),
                dateRangeEndMs = dateRange?.toEndInstant(zoneId)?.toEpochMilli(),
                dateRangeHasTime = dateRange?.hasTime == true,
                dateRangeRaw = dateRange?.rawValue
            )

            val pageMetadata = WorkspacePageFilterMetadata.extract(summary, document)
            val previewBody = pageMetadata.blocks.filter { !it.isChecklist }.joinToString("\n") { it.rawText }
            val firstNonEmpty = pageMetadata.blocks.firstOrNull { it.rawText.trim { ch -> ch == ' ' || ch == '\t' }.isNotEmpty() }
            val explicitTitle = if (firstNonEmpty != null &&
                firstNonEmpty.kind is MarkdownBlockKind.Heading &&
                !firstNonEmpty.kind.isImplicitTitle
            ) {
                noteSummary.title
            } else {
                null
            }
            summary = summary.copy(
                effectiveMemberIds = pageMetadata.effectiveMemberIds,
                frontmatterProperties = pageMetadata.frontmatterProperties,
                assignedMemberIds = setOfNotNull(pageMetadata.assignedToMemberId),
                mentionedMemberIds = pageMetadata.bodyMentionedMemberIds,
                isView = document.isView,
                isDirectlyArchived = document.isArchived && !path.equals(WorkspacePath.ROOT_README, ignoreCase = true),
                checklistPreview = twoLinePreview(previewBody, omittingTitle = explicitTitle)
            )

            val todo = WorkspaceTodoExtractor.extractPageGroup(summary, document, pageMetadata)
            val calendar = WorkspaceCalendarExtractor.extractItems(summary, document, pageMetadata, zoneId)
            return Page(
                source = source,
                summary = summary,
                customPropertyKeys = customPropertyKeys,
                builtInSummaryPropertyKeys = builtInKeys,
                todo = todo,
                calendar = calendar
            )
        }

        private fun assemble(
            pages: List<Page>,
            propertyRegistry: PropertyRegistry,
            resolvedPropertiesByPath: Map<String, Map<String, ObservedProperty>>,
            archiveAncestors: Map<String, String>,
            activePaths: Set<String>,
            draftPaths: Set<String>,
            unavailablePropertyKeys: Set<String>,
        ): WorkspaceIndex {
            val propertyRows = resolvedPropertiesByPath.mapValues { (_, properties) ->
                properties.mapKeys { (key, _) -> PropertySchema.canonicalPropertyKey(key) }
            }
            val globalTagCounts = mutableMapOf<String, Int>()
            val contactTagCounts = mutableMapOf<String, Int>()
            val todoGroups = mutableListOf<WorkspaceTodoPageGroup>()
            val todoFallbackNames = mutableMapOf<String, String>()
            val calendarItems = mutableListOf<io.f7z.spiti.domain.views.WorkspaceCalendarItem>()
            val calendarFallbackNames = mutableMapOf<String, String>()
            val propertyKeysById = linkedMapOf<String, String>()
            val builtInKeysById = linkedMapOf<String, String>()

            val entries = pages.map { page ->
                val summary = page.summary
                val isDraft = summary.path in draftPaths
                val archivedAncestor = archiveAncestors[summary.path]
                val isArchived = summary.isDirectlyArchived || archivedAncestor != null
                summary.copy(
                    archivedAncestorPath = archivedAncestor,
                    isDraft = isDraft,
                    isDiscoveryAdmitted = !isDraft && !isArchived && summary.path in activePaths,
                )
            }

            for ((position, page) in pages.withIndex()) {
                val entry = entries[position]
                if (!entry.isDiscoveryAdmitted) continue
                for ((id, key) in page.customPropertyKeys) {
                    if (id !in propertyKeysById) propertyKeysById[id] = key
                }
                if (!entry.excludesFromContentViews) {
                    propertyRows[entry.path]?.forEach { (key, obs) ->
                        if (obs.isPlugin && obs.raw.isNotBlank()) {
                            val id = PropertySchema.normalizeKey(key)
                            if (id.isNotEmpty() && id !in propertyKeysById) propertyKeysById[id] = key
                        }
                    }
                }
                for (key in page.builtInSummaryPropertyKeys) {
                    val id = NoteDocument.normalizedKey(key)
                    if (id !in builtInKeysById) builtInKeysById[id] = key
                }
                for (tag in page.summary.tags) {
                    globalTagCounts[tag] = (globalTagCounts[tag] ?: 0) + 1
                    if (page.summary.isContact) {
                        contactTagCounts[tag] = (contactTagCounts[tag] ?: 0) + 1
                    }
                }
                page.todo?.let { (group, names) ->
                    todoGroups.add(group)
                    for ((id, name) in names) {
                        todoFallbackNames.putIfAbsent(id, name)
                    }
                }
                if (page.calendar.first.isNotEmpty()) {
                    calendarItems.addAll(page.calendar.first)
                    for ((id, name) in page.calendar.second) {
                        calendarFallbackNames.putIfAbsent(id, name)
                    }
                }
            }

            val allTags = sortedTagSummaries(globalTagCounts)
            val contactTags = sortedTagSummaries(contactTagCounts)
            val todos = WorkspaceTodoExtractor.buildSnapshot(todoGroups, todoFallbackNames, propertyRows)
            val calendar = WorkspaceCalendarExtractor.buildSnapshot(calendarItems, calendarFallbackNames)
            val allPropertyKeys = (propertyKeysById.values + propertyRegistry.allRegisteredKeys)
                .distinctBy(PropertySchema::normalizeKey).sortedWith(DomainCollator::compareCaseInsensitive)
            val summaryPropertyKeys = (allPropertyKeys + builtInKeysById.values)
                .sortedWith(DomainCollator::compareCaseInsensitive)

            return WorkspaceIndex(
                entries = entries,
                allTags = allTags,
                contactTags = contactTags,
                todos = todos,
                calendar = calendar,
                allPropertyKeys = allPropertyKeys,
                summaryPropertyKeys = summaryPropertyKeys,
                propertyRegistry = propertyRegistry,
                resolvedPropertiesByPath = propertyRows,
                unavailablePropertyKeys = unavailablePropertyKeys,
            )
        }

        private fun sortedTagSummaries(counts: Map<String, Int>): List<WorkspaceTagSummary> =
            counts.entries
                .map { WorkspaceTagSummary(it.key, it.value) }
                .sortedWith { lhs, rhs ->
                    if (lhs.count != rhs.count) rhs.count.compareTo(lhs.count) else lhs.tag.compareTo(rhs.tag)
                }

        fun twoLinePreview(fromBody: String, omittingTitle: String?): String? {
            val collected = mutableListOf<String>()
            var skippedTitle = false
            for (clean in DomainPlainSummary.plainLines(fromBody)) {
                if (!skippedTitle && omittingTitle != null && clean == omittingTitle) {
                    skippedTitle = true
                    continue
                }
                if (isTagOnlyLine(clean)) continue
                collected.add(clean)
                if (collected.size == 2) break
            }
            return if (collected.isEmpty()) null else collected.joinToString("\n")
        }

        private fun isTagOnlyLine(text: String): Boolean {
            val spans = WorkspaceHashtags.spans(text)
            if (spans.isEmpty()) return false
            val sb = StringBuilder(text)
            for (span in spans.asReversed()) {
                sb.delete(span.range.start, span.range.endExclusive)
            }
            val remainder = sb.toString().trim { ch ->
                ch.isWhitespace() || Character.isSpaceChar(ch) || isPunctuationChar(ch)
            }
            return remainder.isEmpty()
        }

        private fun isPunctuationChar(ch: Char): Boolean {
            return when (Character.getType(ch)) {
                Character.CONNECTOR_PUNCTUATION.toInt(),
                Character.DASH_PUNCTUATION.toInt(),
                Character.START_PUNCTUATION.toInt(),
                Character.END_PUNCTUATION.toInt(),
                Character.INITIAL_QUOTE_PUNCTUATION.toInt(),
                Character.FINAL_QUOTE_PUNCTUATION.toInt(),
                Character.OTHER_PUNCTUATION.toInt() -> true
                else -> false
            }
        }
    }
}

class TypoQuery private constructor(
    private val words: List<CharArray>,
    private val allowsTypo: List<Boolean>
) {
    fun matches(text: String): Boolean {
        val candidates = fold(text).splitToWords()
        if (candidates.size < words.size) return false
        for (start in 0..(candidates.size - words.size)) {
            if (matchesSlice(candidates.subList(start, start + words.size))) return true
        }
        return false
    }

    private fun matchesSlice(candidates: List<String>): Boolean {
        var usedTypo = false
        for ((index, candidate) in candidates.withIndex()) {
            val word = words[index]
            if (candidate.length == word.size && candidate.toCharArray().contentEquals(word)) continue
            if (usedTypo ||
                !allowsTypo[index] ||
                kotlin.math.abs(candidate.length - word.size) > 1 ||
                !candidate.all { it.isLetter() } ||
                !isOneEditApart(word, candidate.toCharArray())
            ) {
                return false
            }
            usedTypo = true
        }
        return true
    }

    companion object {
        private val diacriticMarkRegex = Regex("""\p{Mn}+""")

        fun parse(query: String): TypoQuery? {
            val folded = fold(query)
            val rawWords = folded.split(Regex("""\s+""")).filter { it.isNotEmpty() }
            if (rawWords.isEmpty()) return null
            if (!rawWords.all { w -> w.all { isWordChar(it) } }) return null
            val allows = rawWords.map { w -> w.length >= 4 && w.all { it.isLetter() } }
            if (!allows.contains(true)) return null
            return TypoQuery(rawWords.map { it.toCharArray() }, allows)
        }

        private fun isWordChar(ch: Char): Boolean = ch.isLetterOrDigit()

        private fun fold(text: String): String {
            val nfd = Normalizer.normalize(text, Normalizer.Form.NFD)
            return diacriticMarkRegex.replace(nfd, "").lowercase(Locale.ROOT)
        }

        private fun String.splitToWords(): List<String> {
            val words = mutableListOf<String>()
            val sb = StringBuilder()
            for (ch in this) {
                if (isWordChar(ch)) {
                    sb.append(ch)
                } else if (sb.isNotEmpty()) {
                    words.add(sb.toString())
                    sb.clear()
                }
            }
            if (sb.isNotEmpty()) words.add(sb.toString())
            return words
        }

        private fun isOneEditApart(word: CharArray, candidate: CharArray): Boolean {
            val (shorter, longer) = if (word.size <= candidate.size) word to candidate else candidate to word
            var prefix = 0
            while (prefix < shorter.size && shorter[prefix] == longer[prefix]) {
                prefix++
            }
            if (shorter.size < longer.size) {
                if (shorter.size - prefix != longer.size - (prefix + 1)) return false
                for (i in prefix until shorter.size) {
                    if (shorter[i] != longer[i + 1]) return false
                }
                return true
            }
            // Substitution
            var subMatch = true
            for (i in (prefix + 1) until shorter.size) {
                if (shorter[i] != longer[i]) {
                    subMatch = false
                    break
                }
            }
            if (subMatch) return true
            // Adjacent transposition
            if (prefix + 1 < shorter.size &&
                shorter[prefix] == longer[prefix + 1] &&
                shorter[prefix + 1] == longer[prefix]
            ) {
                for (i in (prefix + 2) until shorter.size) {
                    if (shorter[i] != longer[i]) return false
                }
                return true
            }
            return false
        }
    }
}

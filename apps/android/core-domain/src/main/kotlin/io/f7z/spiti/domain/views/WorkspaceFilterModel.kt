package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.MarkdownBlock
import io.f7z.spiti.domain.markdown.MarkdownBlockKind
import io.f7z.spiti.domain.markdown.MarkdownBlocks
import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.WorkspaceHashtags
import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.domain.workspace.TypoQuery
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.domain.workspace.WorkspaceTagSummary
import java.time.LocalDate
import java.util.Locale

@ConsistentCopyVisibility
data class WorkspacePropertyFilter private constructor(
    val key: String,
    val normalizedKey: String,
    val value: String
) {
    val id: String get() = "$normalizedKey=${value.lowercase(Locale.ROOT)}"
    val chipLabel: String get() = "$key: $value"

    companion object {
        fun create(key: String, value: String): WorkspacePropertyFilter? {
            val trimmedKey = key.trim()
            val trimmedValue = value.trim()
            if (trimmedKey.isEmpty() || trimmedValue.isEmpty()) return null
            return WorkspacePropertyFilter(
                key = trimmedKey,
                normalizedKey = trimmedKey.lowercase(Locale.ROOT),
                value = trimmedValue
            )
        }
    }
}

class WorkspacePathPatternFilter private constructor(
    val rawPattern: String,
    val normalizedPattern: String,
    val usesFallbackPrefix: Boolean,
    private val regex: Regex?,
    private val fallbackPrefix: String
) {
    val chipLabel: String
        get() {
            val clean = if (rawPattern.startsWith("^")) rawPattern.drop(1) else rawPattern
            return if (clean.startsWith("/")) clean else "/$clean"
        }

    fun matches(workspacePath: String): Boolean {
        val relative = workspacePath.trim('/')
        val rooted = "/$relative"
        if (regex != null) {
            return regex.containsMatchIn(rooted) || regex.containsMatchIn(relative)
        }
        if (fallbackPrefix.isEmpty()) return true
        return relative.lowercase(Locale.ROOT).startsWith(fallbackPrefix)
    }

    override fun equals(other: Any?): Boolean =
        this === other || (other is WorkspacePathPatternFilter && rawPattern == other.rawPattern)

    override fun hashCode(): Int = rawPattern.hashCode()

    companion object {
        fun create(raw: String): WorkspacePathPatternFilter? {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return null
            val strippedCaret = if (trimmed.startsWith("^")) trimmed.drop(1) else trimmed
            val cleanedPrefix = strippedCaret.trim('/').lowercase(Locale.ROOT)
            val normalizedPattern = if (trimmed.startsWith("^/")) "^/?" + trimmed.drop(2) else trimmed
            val compiled = runCatching { Regex(trimmed, RegexOption.IGNORE_CASE) }.getOrNull()
            return WorkspacePathPatternFilter(
                rawPattern = trimmed,
                normalizedPattern = normalizedPattern,
                usesFallbackPrefix = compiled == null,
                regex = compiled,
                fallbackPrefix = cleanedPrefix
            )
        }
    }
}

data class WorkspaceFilterPageOption(
    val path: String,
    val title: String,
    val count: Int
) {
    val id: String get() = path
}

typealias WorkspaceTodoPageOption = WorkspaceFilterPageOption
typealias TodoPropertyFilter = WorkspacePropertyFilter
typealias TodoPathPatternFilter = WorkspacePathPatternFilter
typealias TodoDueFilter = WorkspaceDueFilter
typealias TodoPersonFilter = WorkspacePersonFilter
typealias TodoScopeFilter = WorkspaceScopeFilter
typealias TodoFilterState = WorkspaceFilterState

enum class WorkspaceDueFilter(val id: String, val label: String, val chipLabel: String) {
    ALL("all", "Any Due Date", "Any Due"),
    OVERDUE("overdue", "Overdue", "Overdue"),
    DUE_THIS_WEEK("dueThisWeek", "Due This Week", "Due Soon"),
    HAS_DUE_DATE("hasDueDate", "Has Due Date", "Has Due Date")
}

sealed class WorkspacePersonFilter {
    data object All : WorkspacePersonFilter()
    data class Member(val memberId: String) : WorkspacePersonFilter()
    data object Unassigned : WorkspacePersonFilter()
}

sealed class WorkspaceScopeFilter {
    data object All : WorkspaceScopeFilter()
    data object NotesOnly : WorkspaceScopeFilter()
    data object ContactsOnly : WorkspaceScopeFilter()
    data class Folder(val folder: String) : WorkspaceScopeFilter()
    data class Page(val path: String) : WorkspaceScopeFilter()
}

data class WorkspaceFilterState(
    val searchQuery: String = "",
    val due: WorkspaceDueFilter = WorkspaceDueFilter.ALL,
    val selectedTags: Set<String> = emptySet(),
    val person: WorkspacePersonFilter = WorkspacePersonFilter.All,
    val scope: WorkspaceScopeFilter = WorkspaceScopeFilter.All,
    val pathPattern: WorkspacePathPatternFilter? = null,
    val propertyFilters: List<WorkspacePropertyFilter> = emptyList()
) {
    val selectedTag: String? get() = selectedTags.sorted().firstOrNull()
    val sortedSelectedTags: List<String> get() = selectedTags.sorted()
    val trimmedQuery: String get() = searchQuery.trim()

    val activeFacetCount: Int
        get() {
            var count = 0
            if (due != WorkspaceDueFilter.ALL) count++
            count += selectedTags.size
            if (person != WorkspacePersonFilter.All) count++
            if (scope != WorkspaceScopeFilter.All) count++
            if (pathPattern != null) count++
            count += propertyFilters.size
            return count
        }

    val hasFacetFilters: Boolean get() = activeFacetCount > 0
    val hasAnyFilter: Boolean get() = hasFacetFilters || trimmedQuery.isNotEmpty()

    fun withSelectedTag(tag: String?): WorkspaceFilterState {
        val cleaned = tag?.trim('#', ' ', '\t', '\n', '\r')?.lowercase(Locale.ROOT)
        return copy(selectedTags = if (!cleaned.isNullOrEmpty()) setOf(cleaned) else emptySet())
    }

    fun resetFacets(): WorkspaceFilterState = copy(
        due = WorkspaceDueFilter.ALL,
        selectedTags = emptySet(),
        person = WorkspacePersonFilter.All,
        scope = WorkspaceScopeFilter.All,
        pathPattern = null,
        propertyFilters = emptyList()
    )

    fun reset(): WorkspaceFilterState = WorkspaceFilterState()
}

data class WorkspaceFilterFacets(
    val tags: List<WorkspaceTagSummary>,
    val folders: List<String>,
    val pages: List<WorkspaceFilterPageOption>,
    val mentionedMemberIds: Set<String>,
    val fallbackNamesByMemberId: Map<String, String>
) {
    companion object {
        val EMPTY = WorkspaceFilterFacets(
            tags = emptyList(),
            folders = emptyList(),
            pages = emptyList(),
            mentionedMemberIds = emptySet(),
            fallbackNamesByMemberId = emptyMap()
        )
    }
}

internal data class WorkspacePageFilterMetadata(
    val blocks: List<MarkdownBlock>,
    val nonChecklistTags: List<String>,
    val nonChecklistTagSet: Set<String>,
    val allPageTags: List<String>,
    val allPageTagSet: Set<String>,
    val assignedToMemberId: String?,
    val assignedToFallbackName: String?,
    val bodyMentionedMemberIds: Set<String>,
    val nonChecklistMentionedMemberIds: Set<String>,
    val bodyMentionedFallbackNames: List<String>,
    val effectiveMemberIds: Set<String>,
    val fallbackNames: Map<String, String>,
    val topLevelFolder: String?,
    val frontmatterProperties: Map<String, String>
) {
    companion object {
        fun extract(
            summary: WorkspaceEntrySummary,
            document: NoteDocument
        ): WorkspacePageFilterMetadata {
            val blocks = MarkdownBlocks.parse(document.body)
            val assignedRef = document.assignedTo
            val assignedId = assignedRef?.let { HouseholdMember.idForReference(it) ?: MemberReference.parseUuid(it) }
            val assignedFallback = assignedRef?.let(HouseholdMember::fallbackName)

            val nonChecklistOrdered = mutableListOf<String>()
            val nonChecklistSet = mutableSetOf<String>()
            val allTagsOrdered = mutableListOf<String>()
            val allTagsSet = mutableSetOf<String>()
            val fallbackNames = mutableMapOf<String, String>()

            if (assignedId != null && !assignedFallback.isNullOrEmpty()) {
                fallbackNames[assignedId] = assignedFallback
            }

            val bodyMentionedIds = mutableSetOf<String>()
            val nonChecklistMentionedIds = mutableSetOf<String>()
            val bodyMentionedNames = mutableListOf<String>()

            for (block in blocks) {
                if (block.kind == MarkdownBlockKind.CodeBlock) continue
                for (tag in WorkspaceHashtags.extract(block.rawText)) {
                    if (allTagsSet.add(tag)) {
                        allTagsOrdered.add(tag)
                    }
                    if (!block.isChecklist && nonChecklistSet.add(tag)) {
                        nonChecklistOrdered.add(tag)
                    }
                }
                for ((id, name) in MemberReference.extractMentions(block.rawText)) {
                    bodyMentionedIds.add(id)
                    if (!block.isChecklist) nonChecklistMentionedIds.add(id)
                    bodyMentionedNames.add(name)
                    fallbackNames.putIfAbsent(id, name)
                }
            }

            val effectiveIds = bodyMentionedIds.toMutableSet()
            if (assignedId != null) effectiveIds.add(assignedId)

            val frontmatterProperties = mutableMapOf<String, String>()
            for (prop in document.customProperties) {
                val key = prop.key.trim().lowercase(Locale.ROOT)
                val value = prop.value.trim()
                if (key.isNotEmpty() && value.isNotEmpty()) {
                    frontmatterProperties[key] = value
                }
            }
            document.assignedTo?.let { frontmatterProperties["assigned to"] = it }
            document.dueDateString?.let { frontmatterProperties["due"] = it }
            document.calendarDateString?.let { frontmatterProperties["date"] = it }
            document.dateRangeString?.let { frontmatterProperties["date-range"] = it }
            if (document.isPinned) frontmatterProperties["pinned"] = "true"
        if (document.isArchived) frontmatterProperties["archived"] = "true"
            document.icon?.let { frontmatterProperties["icon"] = it }

            return WorkspacePageFilterMetadata(
                blocks = blocks,
                nonChecklistTags = nonChecklistOrdered,
                nonChecklistTagSet = nonChecklistSet,
                allPageTags = allTagsOrdered,
                allPageTagSet = allTagsSet,
                assignedToMemberId = assignedId,
                assignedToFallbackName = assignedFallback,
                bodyMentionedMemberIds = bodyMentionedIds,
                nonChecklistMentionedMemberIds = nonChecklistMentionedIds,
                bodyMentionedFallbackNames = bodyMentionedNames,
                effectiveMemberIds = effectiveIds,
                fallbackNames = fallbackNames,
                topLevelFolder = topLevelFolder(summary.path),
                frontmatterProperties = frontmatterProperties
            )
        }

        fun topLevelFolder(path: String): String? {
            val parts = path.split('/').filter { it.isNotEmpty() }
            return if (parts.size >= 2) parts.first() else null
        }
    }
}

object WorkspaceFilterMatcher {
    class PreparedQuery(filter: WorkspaceFilterState, today: LocalDate) {
        val query: String = filter.trimmedQuery
        val queryTag: String? = if (query.startsWith("#")) query.drop(1).lowercase(Locale.ROOT) else null
        val typoQuery: TypoQuery? = if (query.isEmpty()) null else TypoQuery.parse(query)
        val normalizedTags: Set<String> = filter.selectedTags
            .map { it.trim('#', ' ', '\t', '\n', '\r').lowercase(Locale.ROOT) }
            .filter { it.isNotEmpty() }
            .toSet()
        val startOfToday: LocalDate = today
        val weekCutoff: LocalDate = today.plusDays(7)
    }

    fun matchesScope(
        isContact: Boolean,
        topLevelFolder: String?,
        pagePath: String,
        scope: WorkspaceScopeFilter
    ): Boolean = when (scope) {
        WorkspaceScopeFilter.All -> true
        WorkspaceScopeFilter.NotesOnly -> !isContact
        WorkspaceScopeFilter.ContactsOnly -> isContact
        is WorkspaceScopeFilter.Folder -> topLevelFolder?.equals(scope.folder, ignoreCase = true) == true
        is WorkspaceScopeFilter.Page -> pagePath.equals(scope.path, ignoreCase = true)
    }

    fun matchesDue(
        dueDate: LocalDate?,
        due: WorkspaceDueFilter,
        prepared: PreparedQuery
    ): Boolean = when (due) {
        WorkspaceDueFilter.ALL -> true
        WorkspaceDueFilter.HAS_DUE_DATE -> dueDate != null
        WorkspaceDueFilter.OVERDUE -> dueDate != null && dueDate.isBefore(prepared.startOfToday)
        WorkspaceDueFilter.DUE_THIS_WEEK -> dueDate != null && !dueDate.isAfter(prepared.weekCutoff)
    }

    fun matchesPathPattern(
        pagePath: String,
        pathPattern: WorkspacePathPatternFilter?
    ): Boolean = pathPattern?.matches(pagePath) ?: true

    fun matchesPropertyFilters(
        frontmatterProperties: Map<String, String>,
        propertyFilters: List<WorkspacePropertyFilter>
    ): Boolean {
        if (propertyFilters.isEmpty()) return true
        return propertyFilters.all { prop ->
            val actual = frontmatterProperties[prop.normalizedKey] ?: return@all false
            actual.equals(prop.value, ignoreCase = true)
        }
    }

    fun matchesTags(
        effectiveTags: Set<String>,
        prepared: PreparedQuery
    ): Boolean = prepared.normalizedTags.isEmpty() || prepared.normalizedTags.any { it in effectiveTags }

    fun matchesPerson(
        effectiveMemberIds: Set<String>,
        person: WorkspacePersonFilter
    ): Boolean = when (person) {
        WorkspacePersonFilter.All -> true
        is WorkspacePersonFilter.Member -> effectiveMemberIds.any { it.equals(person.memberId, ignoreCase = true) }
        WorkspacePersonFilter.Unassigned -> effectiveMemberIds.isEmpty()
    }

    fun matchesSearchFields(
        prepared: PreparedQuery,
        tags: Collection<String>,
        exactFields: List<String>,
        typoFields: List<String>
    ): Boolean {
        if (prepared.query.isEmpty()) return true
        val qTag = prepared.queryTag
        if (!qTag.isNullOrEmpty() && tags.any { it.contains(qTag) }) return true
        if (exactFields.any { it.contains(prepared.query, ignoreCase = true) }) return true
        val typo = prepared.typoQuery
        if (typo != null && typoFields.any { typo.matches(it) }) return true
        return false
    }
}

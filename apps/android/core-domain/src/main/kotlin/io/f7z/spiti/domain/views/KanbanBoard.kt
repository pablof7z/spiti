package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.WorkspaceDateRange
import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspacePath
import java.time.Instant
import java.time.ZoneId
import java.util.Locale

data class KanbanIdentity(
    val memberId: String? = null,
    val names: Set<String> = emptySet(),
    val reference: String? = null,
) {
    fun matches(raw: String): Boolean {
        if (raw.isBlank()) return false
        val id = HouseholdMember.idForReference(raw) ?: MemberReference.parseUuid(raw)
        if (id != null && id.equals(memberId, ignoreCase = true)) return true
        val name = HouseholdMember.fallbackName(raw).trim()
        return names.any { it.equals(raw, ignoreCase = true) || it.equals(name, ignoreCase = true) }
    }
}

data class KanbanChildCard(val entry: WorkspaceEntrySummary, val propertyValue: String?)

data class KanbanCardItem(val entry: WorkspaceEntrySummary, val children: List<KanbanChildCard> = emptyList())

data class KanbanBucket(val column: KanbanColumn, val cards: List<KanbanCardItem>)

data class KanbanBoardResult(val buckets: List<KanbanBucket>) {
    val totalVisibleCount: Int get() = buckets.sumOf { it.cards.size }
}

sealed interface KanbanMove {
    data class Edited(val markdown: String, val earlierColumnTitle: String? = null) : KanbanMove
    data class Rejected(val reason: String) : KanbanMove
}

sealed interface KanbanCreation {
    data class Ready(val path: String, val markdown: String) : KanbanCreation
    data class Rejected(val reason: String) : KanbanCreation
}

object KanbanBoard {
    private const val BRANCH_LIMIT = 64
    private val reservedKeys = setOf("lock", "locked by", "created at", "created by", "pinned", "icon", "views")

    fun bucket(
        entries: List<WorkspaceEntrySummary>,
        config: KanbanBoardConfig,
        identity: KanbanIdentity,
        roster: HouseholdRoster? = null,
    ): KanbanBoardResult {
        val columns = config.columns.distinctBy { it.id }
        val fallback = columns.firstOrNull { it.isFallback }
        val uniqueConfig = config.copy(columns = columns)
        val placements = entries.mapNotNull { entry ->
            val column = firstMatchingColumn(entry.frontmatterProperties, uniqueConfig, identity) ?: fallback
            column?.let { entry to it }
        }
        val parents = if (config.childNotes == KanbanChildNotesMode.SEPARATE) emptyMap()
            else nearestParents(placements.map { it.first })
        val directChildren = if (config.childNotes == KanbanChildNotesMode.GROUPED) {
            placements.map { it.first }.filter { entry ->
                val parent = parents[pathKey(entry.path)]
                parent != null && parent !in parents
            }.groupBy { parents.getValue(pathKey(it.path)) }
        } else emptyMap()
        val cards = placements.filter { (entry, _) -> pathKey(entry.path) !in parents }
            .groupBy({ (_, column) -> column.id }) { (entry, column) ->
                val children = directChildren[pathKey(entry.path)].orEmpty().map { child ->
                    KanbanChildCard(child, childPropertyValue(column.childPropertyKey, child, roster))
                }
                KanbanCardItem(entry, children)
            }
        return KanbanBoardResult(columns.map { KanbanBucket(it, cards[it.id].orEmpty()) })
    }

    private fun pathKey(path: String): String =
        (WorkspacePath.normalize(path) ?: path).trim('/').lowercase(Locale.ROOT)

    private fun nearestParents(entries: List<WorkspaceEntrySummary>): Map<String, String> {
        val directories = entries.associate { pathKey(it.path) to pathKey(WorkspacePath.companionDirectory(it.path)) }
        val owners = mutableMapOf<String, String>()
        for ((path, directory) in directories) {
            if (directory.isEmpty()) continue
            val owner = owners[directory]
            if (owner == null || (WorkspacePath.isReadme(owner) && !WorkspacePath.isReadme(path))) {
                owners[directory] = path
            }
        }
        return buildMap {
            for ((path, directory) in directories) {
                var ancestor = directory
                while (ancestor.isNotEmpty()) {
                    val owner = owners[ancestor]
                    if (owner != null && owner != path) {
                        put(path, owner)
                        break
                    }
                    ancestor = WorkspacePath.parentDirectory(ancestor)
                }
            }
        }
    }

    private fun childPropertyValue(key: String?, entry: WorkspaceEntrySummary, roster: HouseholdRoster?): String? {
        val property = key?.trim()?.takeIf(String::isNotEmpty) ?: return null
        val properties = entry.frontmatterProperties
        if (isAssignee(property)) {
            val raw = (properties["assigned to"] ?: properties.toSortedMap().entries.firstOrNull { isAssignee(it.key) }?.value)
                ?.trim()?.takeIf(String::isNotEmpty) ?: return null
            return roster?.memberForReference(raw)?.name ?: HouseholdMember.fallbackName(raw).trim().ifEmpty { raw }
        }
        return (properties[property] ?: properties.entries.firstOrNull { it.key.equals(property, ignoreCase = true) }?.value)
            ?.trim()?.takeIf(String::isNotEmpty)
    }

    fun firstMatchingColumn(
        properties: Map<String, String>,
        config: KanbanBoardConfig,
        identity: KanbanIdentity,
    ): KanbanColumn? = config.columns.firstOrNull { column ->
        !column.isFallback && column.rules.isNotEmpty() && column.rules.all { matchesRule(it, properties, identity) }
    }

    fun assigneeLabel(entry: WorkspaceEntrySummary): String? =
        assigneeValues(entry.frontmatterProperties).firstOrNull()?.let(HouseholdMember::fallbackName)

    private fun assigneeValues(properties: Map<String, String>): List<String> =
        properties.entries.filter { isAssignee(it.key) }.map { it.value.trim() }.filter { it.isNotEmpty() }

    private fun matchesRule(rule: KanbanPropertyRule, properties: Map<String, String>, identity: KanbanIdentity): Boolean {
        val key = rule.key.trim()
        if (key.isEmpty()) return false
        val assignee = isAssignee(key)
        val values = if (assignee) assigneeValues(properties) else properties.entries
            .firstOrNull { it.key.trim().equals(key, ignoreCase = true) }?.value?.trim()?.takeUnless(String::isEmpty)
            ?.let(::listOf).orEmpty()

        return when (rule.target.kind) {
            KanbanRuleKind.EMPTY -> values.isEmpty()
            KanbanRuleKind.CURRENT_USER -> values.any(identity::matches)
            KanbanRuleKind.VALUE -> {
                val expected = rule.target.value?.trim()?.takeUnless(String::isEmpty) ?: return false
                values.any { raw ->
                    raw.equals(expected, ignoreCase = true) ||
                        (assignee && HouseholdMember.fallbackName(raw).equals(expected, ignoreCase = true))
                }
            }
        }
    }

    fun configIssue(config: KanbanBoardConfig): String? {
        if (config.columns.count { it.isFallback } > 1) return "Choose at most one fallback column."
        if (config.columns.map { it.id }.distinct().size != config.columns.size) return "Column identifiers must be unique."
        return config.columns.firstNotNullOfOrNull(::columnIssue)
    }

    fun columnIssue(column: KanbanColumn): String? {
        if (column.id.isBlank()) return "This column has no identifier."
        if (column.title.isBlank()) return "Enter a column name."
        if (column.isFallback) return if (column.rules.isEmpty()) null else "The fallback column cannot have rules."
        if (column.rules.isEmpty()) return "Add at least one property rule."
        val values = mutableMapOf<String, KanbanRuleTarget>()
        for (rule in column.rules) {
            val key = rule.key.trim()
            if (!writableKey(key)) return "Choose an editable property for the rule."
            if (rule.target.kind == KanbanRuleKind.VALUE && rule.target.value.isNullOrBlank()) {
                return "Enter a value for $key."
            }
            val rawValue = rule.target.value?.trim()
            if (rule.target.kind == KanbanRuleKind.CURRENT_USER &&
                (NoteDocument.BuiltInField.isDueKey(key) || NoteDocument.BuiltInField.isDateKey(key) || NoteDocument.BuiltInField.isDateRangeKey(key))
            ) return "Choose a date value for $key."
            if (rule.target.kind == KanbanRuleKind.VALUE && rawValue != null) {
                val valid = when {
                    NoteDocument.BuiltInField.isDueKey(key) -> NoteDocument.isValidISODate(rawValue)
                    NoteDocument.BuiltInField.isDateKey(key) -> NoteDocument.extractCalendarISODate(rawValue) != null
                    NoteDocument.BuiltInField.isDateRangeKey(key) -> WorkspaceDateRange.parse(rawValue) != null
                    else -> true
                }
                if (!valid) return "Enter a valid date for $key."
            }
            val normalized = canonicalKey(key)
            val target = rule.target.copy(value = if (rule.target.kind == KanbanRuleKind.VALUE) {
                rule.target.value?.trim()?.lowercase(Locale.ROOT)
            } else null)
            val previous = values.put(normalized, target)
            if (previous != null && previous != target) return "Column has conflicting rules for $key."
        }
        return null
    }

    private fun canonicalKey(key: String): String =
        if (isAssignee(key)) "assigned to" else key.trim().lowercase(Locale.ROOT)

    fun isAssignee(key: String): Boolean = reservedForm(key) == "assigned to"

    private fun reservedForm(key: String): String =
        key.trim().lowercase(Locale.ROOT).replace('_', ' ').replace('-', ' ')

    private fun writableKey(key: String): Boolean =
        key.isNotBlank() && key.none { it == ':' || it.isISOControl() || it == '\u2028' || it == '\u2029' } &&
            reservedForm(key) !in reservedKeys

    fun move(
        markdown: String?,
        target: KanbanColumn,
        config: KanbanBoardConfig,
        identity: KanbanIdentity,
    ): KanbanMove {
        if (markdown == null) return KanbanMove.Rejected("This note could not be found.")
        if (target.isFallback || config.columns.none { it == target }) {
            return KanbanMove.Rejected("Choose a column with property rules.")
        }
        columnIssue(target)?.let { return KanbanMove.Rejected(it) }
        val original = NoteDocument(markdown)
        if (original.isLocked) return KanbanMove.Rejected("Unlock this note before moving it.")
        if (target.rules.any { it.target.kind == KanbanRuleKind.CURRENT_USER } && identity.reference.isNullOrBlank()) {
            return KanbanMove.Rejected("Set your profile name to use a current-user rule.")
        }
        return try {
            val edited = target.rules.fold(markdown) { source, rule -> applyColumnRule(source, rule, identity) }
            val document = NoteDocument(edited)
            val properties = document.properties.associate { it.key to it.value }
            val earlier = firstMatchingColumn(properties, config, identity)?.takeIf { it.id != target.id }
            KanbanMove.Edited(edited, earlier?.title)
        } catch (error: NoteDocument.EditException) {
            KanbanMove.Rejected(error.message ?: "Couldn't update this note's properties.")
        }
    }

    private fun applyColumnRule(markdown: String, rule: KanbanPropertyRule, identity: KanbanIdentity): String {
        var doc = NoteDocument(markdown)
        val key = rule.key.trim()
        val value = when (rule.target.kind) {
            KanbanRuleKind.EMPTY -> null
            KanbanRuleKind.VALUE -> rule.target.value?.trim()
            KanbanRuleKind.CURRENT_USER -> identity.reference
        }
        if (isAssignee(key)) {
            var next = doc.settingPerson(NoteDocument.PersonField.ASSIGNED_TO, value)
            doc = NoteDocument(next)
            for (alias in doc.customProperties.filter { isAssignee(it.key) }) {
                next = doc.removingProperty(alias.key)
                doc = NoteDocument(next)
            }
            return next
        }
        return setProperty(doc, key, value)
    }

    private fun setProperty(document: NoteDocument, key: String, value: String?): String {
        if (NoteDocument.BuiltInField.isDueKey(key)) return document.settingDueDate(value)
        if (NoteDocument.BuiltInField.isDateKey(key)) {
            val date = value?.let { NoteDocument.extractCalendarISODate(it) ?: throw NoteDocument.EditException(NoteDocument.EditError.UNSUPPORTED_PROPERTY) }
            return document.settingCalendarDate(date)
        }
        if (NoteDocument.BuiltInField.isDateRangeKey(key)) {
            val range = value?.let { WorkspaceDateRange.parse(it) ?: throw NoteDocument.EditException(NoteDocument.EditError.UNSUPPORTED_PROPERTY) }
            return document.settingDateRange(range)
        }
        val existing = document.properties.firstOrNull { it.key.equals(key, ignoreCase = true) }?.key
        if (value == null) return existing?.let(document::removingProperty) ?: document.source
        return document.settingProperty(existing ?: key, value, renaming = existing)
    }

    fun unreachableReason(column: KanbanColumn, filter: FilterGroup, identity: KanbanIdentity): String? {
        if (column.isFallback) return null
        columnIssue(column)?.let { return it }
        val options = expand(filter) ?: return null
        if (options.any { branchAllows(it, column, identity) }) return null
        return "This column’s rules conflict with the view filters."
    }

    fun create(
        view: SavedView,
        column: KanbanColumn,
        title: String,
        description: String,
        existingPaths: Set<String>,
        identity: KanbanIdentity,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault(),
    ): KanbanCreation {
        if (column.isFallback) return KanbanCreation.Rejected("Choose a column with property rules.")
        if (column !in view.effectiveKanbanConfig.columns) return KanbanCreation.Rejected("This column changed.")
        columnIssue(column)?.let { return KanbanCreation.Rejected(it) }
        if (column.rules.any { it.target.kind == KanbanRuleKind.CURRENT_USER } && identity.reference.isNullOrBlank()) {
            return KanbanCreation.Rejected("Set your profile name to use a current-user rule.")
        }
        val options = expand(view.filter) ?: return KanbanCreation.Rejected("This view has too many filter combinations.")
        val branches = options.filter { branchAllows(it, column, identity) }.sortedWith(
            compareBy<List<FilterRule>>({ branch -> branch.count(::isPositivePath) }, { it.size })
        )
        if (branches.isEmpty()) return KanbanCreation.Rejected("This column’s rules conflict with the view filters.")
        val cleanTitle = title.lineSequence().joinToString(" ").trim().ifEmpty { "Untitled Card" }
        val occupied = existingPaths.mapTo(hashSetOf()) { it.lowercase(Locale.ROOT) }
        var earlierColumn: String? = null
        for (branch in branches) {
            val draft = runCatching { draftMarkdown(view, branch, column, cleanTitle, description.trim(), identity, now) }
                .getOrNull() ?: continue
            for (folder in candidateFolders(branch)) {
                val path = nextPath(folder, cleanTitle, occupied) ?: continue
                val index = WorkspaceIndex.build(listOf(path), { draft }, zoneId = zone)
                val entry = index.entry(path) ?: continue
                val first = firstMatchingColumn(entry.frontmatterProperties, view.effectiveKanbanConfig, identity)
                if (first?.id != column.id) {
                    if (first != null) earlierColumn = first.title
                    continue
                }
                val context = SavedViewEvaluator.Context(
                    index, { draft }, identity.memberId, now = now, zoneId = zone, currentMemberNames = identity.names,
                )
                if (SavedViewEvaluator.evaluate(view.copy(viewAs = SavedViewPresentation.NOTES), context = context).matchingCount > 0) {
                    return KanbanCreation.Ready(path, draft)
                }
            }
        }
        return KanbanCreation.Rejected(
            earlierColumn?.let { "This card matches the earlier column “$it” first." }
                ?: "The card does not match the view filters. Check its title, description, and column rules.",
        )
    }

    private fun draftMarkdown(
        view: SavedView,
        branch: List<FilterRule>,
        column: KanbanColumn,
        title: String,
        description: String,
        identity: KanbanIdentity,
        now: Instant,
    ): String {
        val tags = branch.filter { it.field == FilterField.Tags && it.op in positiveValues }
            .flatMap { it.value.listValue }.map { it.trim().trimStart('#') }
            .filter { it.isNotEmpty() }.distinct()
        val body = listOf("# $title", description, tags.joinToString(" ") { "#$it" })
            .filter { it.isNotBlank() }.joinToString("\n\n", postfix = "\n")
        var markdown = NoteDocument(body).settingCreatedAt(now)
        if (view.archived == ArchiveFilterMode.ONLY) markdown = NoteDocument(markdown).settingArchived(true)
        for (rule in branch) {
            val document = NoteDocument(markdown)
            val value = rule.value.listValue.singleOrNull()?.trim()?.takeUnless(String::isEmpty)
            if (value == null || rule.op !in positiveValues) continue
            markdown = when (val field = rule.field) {
                FilterField.Type -> if (value.lowercase(Locale.ROOT) in setOf("note", "notes", "todo", "todos", "calendar")) markdown
                    else document.settingType(value)
                FilterField.Assigned -> when (value.lowercase(Locale.ROOT)) {
                    SavedViewAssigneeToken.CURRENT_USER, "me" ->
                        document.settingPerson(NoteDocument.PersonField.ASSIGNED_TO, identity.reference)
                    SavedViewAssigneeToken.UNASSIGNED -> markdown
                    else -> document.settingPerson(NoteDocument.PersonField.ASSIGNED_TO, value)
                }
                FilterField.Status -> setProperty(document, "status", value)
                is FilterField.Property -> if (writableKey(field.key)) setProperty(document, field.key, value) else markdown
                else -> markdown
            }
        }
        return column.rules.fold(markdown) { source, rule -> applyColumnRule(source, rule, identity) }
    }

    private fun nextPath(folder: String, title: String, occupied: Set<String>): String? {
        val slug = WorkspacePath.slugify(title).ifEmpty { "card" }
        val prefix = if (folder.isBlank()) "" else "${folder.trim('/')}/"
        var path = "$prefix$slug.md"
        var suffix = 2
        while (path.lowercase(Locale.ROOT) in occupied) path = "$prefix$slug-${suffix++}.md"
        return WorkspacePath.normalize(path)
    }

    private val positiveValues = setOf(FilterOperator.EQUALS, FilterOperator.IN_LIST)

    private fun isPositivePath(rule: FilterRule): Boolean =
        rule.field == FilterField.Path && (rule.op in positiveValues || rule.op == FilterOperator.STARTS_WITH)

    private fun candidateFolders(branch: List<FilterRule>): List<String> {
        val paths = branch.filter(::isPositivePath).map { rule ->
            rule.value.listValue.map { it.trim().trim('/') }.filter { it.isNotEmpty() }
        }.filter { it.isNotEmpty() }
        if (paths.isEmpty()) return listOf("")
        return paths.flatten().distinct().sortedByDescending(String::length)
            .filter { candidate ->
                paths.all { options -> options.any { SavedViewEvaluator.matchesPathPrefix("$candidate/probe.md", it) } }
            }
            .map { if (it.endsWith(".md", ignoreCase = true)) WorkspacePath.parentDirectory(it) else it }
            .distinct()
    }

    private fun branchAllows(branch: List<FilterRule>, column: KanbanColumn, identity: KanbanIdentity): Boolean {
        val folders = candidateFolders(branch)
        val excluded = branch.filter { it.field == FilterField.Path && it.op in setOf(FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST) }
        if (folders.none { folder ->
                excluded.none { rule ->
                    rule.value.listValue.any { SavedViewEvaluator.matchesPathPrefix("$folder/probe.md".trimStart('/'), it) }
                }
            }) return false
        val constraints = column.rules.associateBy { canonicalKey(it.key) }
        return branch.all { rule ->
            val key = when (val field = rule.field) {
                is FilterField.Property -> canonicalKey(field.key)
                FilterField.Assigned -> "assigned to"
                FilterField.Status -> "status"
                FilterField.Type -> "type"
                else -> return@all true
            }
            val target = constraints[key]?.target ?: return@all true
            val wanted = rule.value.listValue.map { it.trim().lowercase(Locale.ROOT) }.filter { it.isNotEmpty() }
            val actual = target.value?.trim()?.lowercase(Locale.ROOT)
            val empty = target.kind == KanbanRuleKind.EMPTY
            val matchesUser = target.kind == KanbanRuleKind.CURRENT_USER || (actual != null && identity.matches(actual))
            val found = if (rule.field == FilterField.Assigned) {
                wanted.any { token -> when (token) {
                    SavedViewAssigneeToken.UNASSIGNED -> empty
                    SavedViewAssigneeToken.CURRENT_USER, "me" -> matchesUser
                    else -> actual?.let { (HouseholdMember.idForReference(it) ?: it) == token } == true
                } }
            } else actual in wanted || (target.kind == KanbanRuleKind.CURRENT_USER && wanted.any(identity::matches))
            when (rule.op) {
                FilterOperator.IS_EMPTY -> empty
                FilterOperator.EXISTS -> !empty
                FilterOperator.EQUALS, FilterOperator.IN_LIST -> wanted.isEmpty() || found
                FilterOperator.NOT_EQUALS, FilterOperator.NOT_IN_LIST -> !found
                FilterOperator.CONTAINS -> wanted.isEmpty() || actual?.contains(wanted.first()) == true
                FilterOperator.STARTS_WITH -> wanted.isEmpty() || actual?.startsWith(wanted.first()) == true
                else -> true
            }
        }
    }

    private fun expand(group: FilterGroup): List<List<FilterRule>>? {
        if (group.children.isEmpty()) return listOf(emptyList())
        var branches: List<List<FilterRule>> = if (group.match == FilterMatchMode.ALL) listOf(emptyList()) else emptyList()
        for (child in group.children) {
            val next = when (child) {
                is FilterNode.Rule -> listOf(listOf(child.rule))
                is FilterNode.Group -> expand(child.group) ?: return null
            }
            if (group.match == FilterMatchMode.ANY) {
                if (branches.size + next.size > BRANCH_LIMIT) return null
                branches = branches + next
            } else {
                if (branches.size * next.size > BRANCH_LIMIT) return null
                branches = branches.flatMap { prefix -> next.map { prefix + it } }
            }
        }
        return branches
    }
}

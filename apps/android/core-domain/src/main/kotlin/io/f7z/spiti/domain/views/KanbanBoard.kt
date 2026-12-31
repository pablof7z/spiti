package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.WorkspaceDateRange
import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspacePath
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

    companion object {
        fun fromRoster(roster: HouseholdRoster?): KanbanIdentity {
            if (roster == null) return KanbanIdentity()
            val member = roster.currentMember
            return KanbanIdentity(
                memberId = roster.currentMemberId,
                names = setOfNotNull(member?.name, member?.choiceLabel(roster)),
                reference = member?.reference(roster),
            )
        }
    }
}

data class KanbanChildCard(val entry: WorkspaceEntrySummary, val propertyValue: String?)

data class KanbanCardItem(val entry: WorkspaceEntrySummary, val children: List<KanbanChildCard> = emptyList())

data class KanbanBucket(val column: KanbanColumn, val cards: List<KanbanCardItem>)

data class KanbanBoardResult(val buckets: List<KanbanBucket>) {
    val totalVisibleCount: Int get() = buckets.sumOf { it.cards.size }
}

sealed interface KanbanMove {
    data class Edited(
        val markdown: String,
        val earlierColumnTitle: String? = null,
    ) : KanbanMove
    data class Relocate(val path: String, val markdown: String, val earlierColumnTitle: String?) : KanbanMove
    data class Rejected(val reason: String) : KanbanMove
}

sealed interface KanbanCreation {
    data class Ready(val path: String, val markdown: String) : KanbanCreation
    data class Rejected(val reason: String) : KanbanCreation
}

/**
 * UI-side Kanban card mutation & validation helpers.
 * All board bucketing, hierarchy folding, write-action extraction, and DNF column validation
 * are owned by canonical Rust `ViewEngine`.
 */
object KanbanBoard {
    private val reservedKeys = setOf("created at", "created by", "pinned", "icon", "views")
    private val positiveValues = setOf(FilterOperator.EQUALS, FilterOperator.IN_LIST)

    fun assigneeLabel(entry: WorkspaceEntrySummary): String? =
        entry.frontmatterProperties.entries
            .filter { isAssignee(it.key) }
            .map { it.value.trim() }
            .firstOrNull { it.isNotEmpty() }
            ?.let(HouseholdMember::fallbackName)

    fun configIssue(config: KanbanBoardConfig): String? {
        if (config.columns.count { it.isFallback } > 1) return "Choose at most one fallback column."
        if (config.columns.map { it.id }.distinct().size != config.columns.size) return "Column identifiers must be unique."
        return config.columns.firstNotNullOfOrNull(::columnIssue)
    }

    fun columnIssue(column: KanbanColumn): String? {
        if (column.id.isBlank()) return "This column has no identifier."
        if (column.title.isBlank()) return "Enter a column name."
        if (column.isFallback) return if (column.filter.children.isEmpty()) null else "The fallback column cannot have filters."
        if (column.filter.children.isEmpty()) return "Add at least one filter."
        return null
    }

    fun validateColumns(columns: List<KanbanColumn>, viewFilter: FilterGroup): Map<String, String> =
        ViewEngineRuntime.validateKanbanColumns(columns, viewFilter)

    fun isAssignee(key: String): Boolean = reservedForm(key) == "assigned to"

    private fun reservedForm(key: String): String =
        key.trim().lowercase(Locale.ROOT).replace('_', ' ').replace('-', ' ')

    fun writableKey(key: String): Boolean =
        key.isNotBlank() && key.none { it == ':' || it.isISOControl() || it == '\u2028' || it == '\u2029' } &&
            reservedForm(key) !in reservedKeys

    fun move(
        markdown: String?,
        target: KanbanColumn,
        config: KanbanBoardConfig,
        identity: KanbanIdentity,
        notePath: String = "note.md",
        roster: HouseholdRoster? = null,
    ): KanbanMove {
        val sourceMarkdown = markdown ?: return KanbanMove.Rejected("This note could not be found.")
        if (target.isFallback || config.columns.none { it.id == target.id }) {
            return KanbanMove.Rejected("Choose a column with filters.")
        }
        columnIssue(target)?.let { return KanbanMove.Rejected(it) }
        val actions = target.extractWriteActions()
        if (actions.isEmpty()) {
            return KanbanMove.Rejected("This column uses read-only filters and cannot accept moved cards.")
        }
        val targetDirectory = actions.filterIsInstance<KanbanColumnWriteAction.MoveToDirectory>().lastOrNull()?.directory
        val destination = targetDirectory?.let { folder ->
            val relocated = WorkspacePath.relocateNotePath(notePath, folder)
                ?: return KanbanMove.Rejected("This column uses an invalid folder path.")
            relocated.takeUnless { it.equals(notePath, ignoreCase = true) }
        }
        val needsCurrentUser = actions.any {
            it is KanbanColumnWriteAction.SetPropertyToCurrentUser ||
                (it is KanbanColumnWriteAction.SetAssignee &&
                    (it.token.equals(ViewAssigneeToken.CURRENT_USER, ignoreCase = true) ||
                        it.token.equals("me", ignoreCase = true)))
        }
        if (needsCurrentUser && identity.reference.isNullOrBlank()) {
            return KanbanMove.Rejected("Set your profile name to use a current-user rule.")
        }
        return try {
            var edited: String = sourceMarkdown
            for (action in actions) {
                if (action !is KanbanColumnWriteAction.MoveToDirectory) {
                    edited = applyWriteAction(edited, action, identity, roster)
                }
            }
            if (destination == null) KanbanMove.Edited(edited, earlierColumnTitle = null)
            else KanbanMove.Relocate(destination, edited, earlierColumnTitle = null)
        } catch (error: NoteDocument.EditException) {
            KanbanMove.Rejected(error.message ?: "Couldn't update this note's properties.")
        }
    }

    fun create(
        view: WorkspaceView,
        column: KanbanColumn,
        title: String,
        description: String,
        existingPaths: Set<String>,
        identity: KanbanIdentity,
        roster: HouseholdRoster? = null,
    ): KanbanCreation {
        if (column.isFallback) return KanbanCreation.Rejected("Choose a column with filters.")
        if (view.effectiveKanbanConfig.columns.none { it.id == column.id }) {
            return KanbanCreation.Rejected("This column changed.")
        }
        columnIssue(column)?.let { return KanbanCreation.Rejected(it) }
        val validationIssues = runCatching { validateColumns(listOf(column), view.filter) }.getOrDefault(emptyMap())
        validationIssues[column.id]?.let { return KanbanCreation.Rejected(it) }

        val actions = column.extractWriteActions()
        val needsCurrentUser = actions.any {
            it is KanbanColumnWriteAction.SetPropertyToCurrentUser ||
                (it is KanbanColumnWriteAction.SetAssignee &&
                    (it.token.equals(ViewAssigneeToken.CURRENT_USER, ignoreCase = true) ||
                        it.token.equals("me", ignoreCase = true)))
        }
        if (needsCurrentUser && identity.reference.isNullOrBlank()) {
            return KanbanCreation.Rejected("Set your profile name to use a current-user rule.")
        }
        val cleanTitle = title.lineSequence().joinToString(" ").trim().ifEmpty { "Untitled Card" }
        val occupied = existingPaths.mapTo(hashSetOf()) { it.lowercase(Locale.ROOT) }
        val moveDir = actions.filterIsInstance<KanbanColumnWriteAction.MoveToDirectory>().lastOrNull()?.directory
        val viewRules = collectFirstBranchRules(view.filter)
        val viewFolder = viewRules.firstOrNull {
            it.field == FilterField.Path && (it.op in positiveValues || it.op == FilterOperator.STARTS_WITH)
        }?.value?.listValue?.firstOrNull()?.trim('/')?.let {
            if (it.endsWith(".md", ignoreCase = true)) WorkspacePath.parentDirectory(it) else it
        }
        val folder = moveDir ?: viewFolder.orEmpty()
        val path = nextPath(folder, cleanTitle, occupied)
            ?: return KanbanCreation.Rejected("Could not determine a valid path for this card.")
        val draft = try {
            draftMarkdown(viewRules, actions, cleanTitle, description.trim(), identity, roster)
        } catch (error: NoteDocument.EditException) {
            return KanbanCreation.Rejected(error.message ?: "Couldn't create this card.")
        }
        return KanbanCreation.Ready(path, draft)
    }

    private fun collectFirstBranchRules(group: FilterGroup): List<FilterRule> {
        if (group.children.isEmpty()) return emptyList()
        if (group.match == FilterMatchMode.ANY) {
            val first = group.children.first()
            return when (first) {
                is FilterNode.Rule -> listOf(first.rule)
                is FilterNode.Group -> collectFirstBranchRules(first.group)
            }
        }
        return group.children.flatMap { node ->
            when (node) {
                is FilterNode.Rule -> listOf(node.rule)
                is FilterNode.Group -> collectFirstBranchRules(node.group)
            }
        }
    }

    private fun draftMarkdown(
        branch: List<FilterRule>,
        actions: List<KanbanColumnWriteAction>,
        title: String,
        description: String,
        identity: KanbanIdentity,
        roster: HouseholdRoster?,
    ): String {
        val tags = branch.filter { it.field == FilterField.Tags && it.op in positiveValues }
            .flatMap { it.value.listValue }.map { it.trim().trimStart('#') }
            .filter { it.isNotEmpty() }.distinct()
        val body = listOf("# $title", description, tags.joinToString(" ") { "#$it" })
            .filter { it.isNotBlank() }.joinToString("\n\n", postfix = "\n")
        var markdown = body
        for (rule in branch) {
            val document = NoteDocument(markdown)
            val value = rule.value.listValue.singleOrNull()?.trim()?.takeUnless(String::isEmpty)
            if (value == null || rule.op !in positiveValues) continue
            markdown = when (val field = rule.field) {
                FilterField.Type -> if (value.lowercase(Locale.ROOT) in setOf("note", "notes", "todo", "todos", "calendar")) markdown
                else document.settingType(value)
                FilterField.Assigned -> when (value.lowercase(Locale.ROOT)) {
                    ViewAssigneeToken.CURRENT_USER, "me" ->
                        document.settingPerson(NoteDocument.PersonField.ASSIGNED_TO, identity.reference)
                    ViewAssigneeToken.UNASSIGNED -> markdown
                    else -> document.settingPerson(NoteDocument.PersonField.ASSIGNED_TO, value)
                }
                FilterField.Status -> setProperty(document, "status", value)
                is FilterField.Property -> if (writableKey(field.key)) setProperty(document, field.key, value) else markdown
                else -> markdown
            }
        }
        return actions.fold(markdown) { source, action -> applyWriteAction(source, action, identity, roster) }
    }

    private fun nextPath(folder: String, title: String, occupied: Set<String>): String? {
        val slug = WorkspacePath.slugify(title).ifEmpty { "card" }
        val prefix = if (folder.isBlank()) "" else "${folder.trim('/')}/"
        var path = "$prefix$slug.md"
        var suffix = 2
        while (path.lowercase(Locale.ROOT) in occupied) path = "$prefix$slug-${suffix++}.md"
        return WorkspacePath.normalize(path)
    }

    private fun applyWriteAction(
        markdown: String,
        action: KanbanColumnWriteAction,
        identity: KanbanIdentity,
        roster: HouseholdRoster?,
    ): String {
        var doc = NoteDocument(markdown)
        return when (action) {
            is KanbanColumnWriteAction.SetProperty -> setProperty(doc, action.key, action.value)
            is KanbanColumnWriteAction.RemoveProperty -> setProperty(doc, action.key, null)
            is KanbanColumnWriteAction.SetPropertyToCurrentUser -> setProperty(doc, action.key, identity.reference)
            is KanbanColumnWriteAction.ClearAssignee -> {
                var next = doc.settingPerson(NoteDocument.PersonField.ASSIGNED_TO, null)
                doc = NoteDocument(next)
                for (alias in doc.customProperties.filter { isAssignee(it.key) }) {
                    next = doc.removingProperty(alias.key)
                    doc = NoteDocument(next)
                }
                next
            }
            is KanbanColumnWriteAction.SetAssignee -> {
                val resolved = when {
                    action.token.equals(ViewAssigneeToken.CURRENT_USER, ignoreCase = true) ||
                        action.token.equals("me", ignoreCase = true) -> identity.reference
                    else -> roster?.members?.firstOrNull {
                        it.id.equals(action.token, ignoreCase = true) ||
                            it.name.equals(action.token, ignoreCase = true)
                    }?.reference(roster) ?: action.token
                }
                var next = doc.settingPerson(NoteDocument.PersonField.ASSIGNED_TO, resolved)
                doc = NoteDocument(next)
                for (alias in doc.customProperties.filter { isAssignee(it.key) }) {
                    next = doc.removingProperty(alias.key)
                    doc = NoteDocument(next)
                }
                next
            }
            is KanbanColumnWriteAction.AddTags -> {
                val existingLower = doc.body.lowercase(Locale.ROOT)
                val missing = action.tags.filter { tag ->
                    val marker = "#${tag.lowercase(Locale.ROOT)}"
                    !existingLower.contains(marker)
                }
                if (missing.isEmpty()) markdown
                else {
                    val suffix = missing.joinToString(" ") { "#$it" }
                    val trimmedBody = doc.body.trimEnd()
                    val nextBody = if (trimmedBody.isEmpty()) "$suffix\n" else "$trimmedBody\n\n$suffix\n"
                    doc.replacingBody(nextBody)
                }
            }
            is KanbanColumnWriteAction.MoveToDirectory -> markdown
        }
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
}

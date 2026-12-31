package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.workspace.HouseholdRoster
import kotlinx.serialization.Serializable
import java.util.Locale
import java.util.UUID

@Serializable
enum class ViewPresentation(val rawValue: String, val label: String, val defaultIcon: String) {
    NOTES("notes", "Notes", "doc.text.magnifyingglass"),
    TODOS("todos", "Todos", "checklist"),
    CALENDAR("calendar", "Calendar", "calendar"),
    CONTACTS("contacts", "Contacts", "person.crop.circle"),
    KANBAN("kanban", "Kanban", "rectangle.split.3x1"),
}

@Serializable
enum class NotesViewLayout(val rawValue: String, val label: String) {
    LIST("list", "List"),
    CARDS("cards", "Cards"),
}

@Serializable
enum class TodoViewLayout(val rawValue: String, val label: String) {
    NESTED("nested", "Nested"),
    GROUPED("grouped", "Grouped"),
    LIST("list", "List"),
}

@Serializable
enum class CalendarViewLayout(val rawValue: String, val label: String) {
    MONTH("month", "Month"),
    AGENDA("agenda", "Agenda"),
}

@Serializable
enum class FilterMatchMode(val rawValue: String, val label: String) {
    ALL("all", "All"),
    ANY("any", "Any"),
}

@Serializable
sealed class FilterField {
    @Serializable data object Type : FilterField()
    @Serializable data object Status : FilterField()
    @Serializable data object Assigned : FilterField()
    @Serializable data object Mentions : FilterField()
    @Serializable data object Path : FilterField()
    @Serializable data object Tags : FilterField()
    @Serializable data object Due : FilterField()
    @Serializable data object Date : FilterField()
    @Serializable data object DateRange : FilterField()
    @Serializable data object CreatedAt : FilterField()
    @Serializable data object UpdatedAt : FilterField()
    @Serializable data object Presence : FilterField()
    @Serializable data object LastPresence : FilterField()
    @Serializable data object Text : FilterField()
    @Serializable data class Property(val key: String) : FilterField()

    val label: String
        get() = when (this) {
            Type -> "Type"
            Status -> "Status"
            Assigned -> "Assigned"
            Mentions -> "Mentions"
            Path -> "Path"
            Tags -> "Tags"
            Due -> "Due Date"
            Date -> "Date"
            DateRange -> "Date Range"
            CreatedAt -> "Created"
            UpdatedAt -> "Updated"
            Presence -> "Active Presence"
            LastPresence -> "Last Presence"
            Text -> "Text"
            is Property -> key
        }

    val isDateField: Boolean
        get() = when (this) {
            Due, Date, DateRange, CreatedAt, UpdatedAt, LastPresence -> true
            else -> false
        }

    val defaultOperator: FilterOperator
        get() = when (this) {
            Type, Status -> FilterOperator.EQUALS
            Assigned, Mentions, Tags, Path -> FilterOperator.IN_LIST
            Text -> FilterOperator.CONTAINS
            Due, Date, DateRange, CreatedAt, UpdatedAt -> FilterOperator.LESS_THAN_OR_EQUAL
            Presence -> FilterOperator.EXISTS
            LastPresence -> FilterOperator.GREATER_THAN_OR_EQUAL
            is Property -> FilterOperator.EQUALS
        }

    val allowedOperators: List<FilterOperator>
        get() = when (this) {
            Type, Status -> listOf(FilterOperator.EQUALS, FilterOperator.NOT_EQUALS)
            Assigned, Tags -> listOf(
                FilterOperator.IN_LIST,
                FilterOperator.NOT_IN_LIST,
                FilterOperator.IS_EMPTY,
                FilterOperator.EXISTS,
            )
            Mentions -> listOf(
                FilterOperator.IN_LIST,
                FilterOperator.NOT_IN_LIST,
                FilterOperator.EQUALS,
                FilterOperator.NOT_EQUALS,
                FilterOperator.IS_EMPTY,
                FilterOperator.EXISTS,
            )
            Path -> listOf(
                FilterOperator.IN_LIST,
                FilterOperator.NOT_IN_LIST,
                FilterOperator.STARTS_WITH,
                FilterOperator.NOT_EQUALS,
            )
            Text -> listOf(FilterOperator.CONTAINS, FilterOperator.NOT_EQUALS)
            Presence -> listOf(FilterOperator.EXISTS, FilterOperator.IS_EMPTY)
            Due, Date, DateRange, CreatedAt, UpdatedAt, LastPresence -> listOf(
                FilterOperator.LESS_THAN_OR_EQUAL,
                FilterOperator.LESS_THAN,
                FilterOperator.GREATER_THAN_OR_EQUAL,
                FilterOperator.GREATER_THAN,
                FilterOperator.EQUALS,
                FilterOperator.EXISTS,
                FilterOperator.IS_EMPTY,
            )
            is Property -> listOf(
                FilterOperator.EQUALS,
                FilterOperator.NOT_EQUALS,
                FilterOperator.CONTAINS,
                FilterOperator.EXISTS,
                FilterOperator.IS_EMPTY,
            )
        }

    companion object {
        val standardFields: List<FilterField>
            get() = listOf(
                Type, Status, Assigned, Mentions, Path, Tags, Due, Date, CreatedAt, UpdatedAt, Presence, LastPresence, Text,
            )
    }
}

@Serializable
enum class FilterOperator(val rawValue: String, val label: String) {
    EQUALS("equals", "is"),
    NOT_EQUALS("notEquals", "is not"),
    IN_LIST("inList", "is any of"),
    NOT_IN_LIST("notInList", "is none of"),
    STARTS_WITH("startsWith", "starts with"),
    CONTAINS("contains", "contains"),
    LESS_THAN("lessThan", "before"),
    LESS_THAN_OR_EQUAL("lessThanOrEqual", "on or before"),
    GREATER_THAN("greaterThan", "after"),
    GREATER_THAN_OR_EQUAL("greaterThanOrEqual", "on or after"),
    EXISTS("exists", "is set"),
    IS_EMPTY("isEmpty", "is empty");

    val requiresValue: Boolean
        get() = this != EXISTS && this != IS_EMPTY
}

@Serializable
enum class DateFilterPreset(val rawValue: String, val label: String) {
    OVERDUE("overdue", "Overdue"),
    TODAY("today", "Today"),
    NEXT_7_DAYS("next7Days", "Next 7 Days"),
    PAST_7_DAYS("past7Days", "Past 7 Days"),
    HAS_DATE("hasDate", "Has Date"),
}

@Serializable
enum class RelativeDateUnit(val rawValue: String, val singularLabel: String) {
    MINUTES("minutes", "minute"),
    HOURS("hours", "hour"),
    DAYS("days", "day"),
    WEEKS("weeks", "week"),
    MONTHS("months", "month");

    val isSubDay: Boolean get() = this == MINUTES || this == HOURS

    fun label(amount: Int): String = if (kotlin.math.abs(amount) == 1) singularLabel else rawValue
}

@Serializable
enum class RelativeDateDirection(val wireValue: String, val label: String) {
    AGO("ago", "ago"),
    FROM_NOW("in the future", "from now"),
}

@Serializable
enum class DateWindowDirection(val label: String) {
    PAST("Past"),
    NEXT("Next"),
}

@Serializable
sealed class FilterDateValue {
    @Serializable data class Absolute(val iso: String) : FilterDateValue()
    @Serializable data class RelativeDays(val days: Int) : FilterDateValue()
    @Serializable data class Relative(
        val amount: Int,
        val unit: RelativeDateUnit,
        val direction: RelativeDateDirection,
    ) : FilterDateValue()
    @Serializable data class Preset(val preset: DateFilterPreset) : FilterDateValue()
    @Serializable data class Window(val direction: DateWindowDirection, val days: Int) : FilterDateValue() {
        init { require(days > 0) }
    }

    val displayLabel: String
        get() = when (this) {
            is Absolute -> iso
            is RelativeDays -> when {
                days == 0 -> "Today"
                days == 1 -> "Tomorrow"
                days == -1 -> "Yesterday"
                days > 0 -> "$days days from now"
                else -> "${kotlin.math.abs(days.toLong())} days ago"
            }
            is Relative -> {
                val clamped = amount.coerceAtLeast(0)
                if (clamped == 0) {
                    if (unit.isSubDay) "now" else "today"
                } else {
                    "$clamped ${unit.label(clamped)} ${direction.label}"
                }
            }
            is Preset -> preset.label
            is Window -> "${direction.label} $days ${if (days == 1) "day" else "days"}"
        }
}

@Serializable
sealed class FilterValue {
    @Serializable data class Str(val value: String) : FilterValue()
    @Serializable data class StringList(val values: List<String>) : FilterValue()
    @Serializable data class BoundedPaths(val paths: List<String>, val maxDepth: Int) : FilterValue() {
        init { require(maxDepth > 0) }

        val depthLabel: String
            get() = if (maxDepth == 1) "Immediate Children" else "Up to $maxDepth Levels"
    }
    @Serializable data class DateVal(val value: FilterDateValue) : FilterValue()
    @Serializable data object None : FilterValue()

    val stringValue: String
        get() = when (this) {
            is Str -> value
            is StringList, is BoundedPaths -> listValue.joinToString(", ")
            is DateVal -> value.displayLabel
            None -> ""
        }

    val maxPathDepth: Int? get() = (this as? BoundedPaths)?.maxDepth

    val listValue: List<String>
        get() = when (this) {
            is StringList -> values
            is BoundedPaths -> paths
            is Str -> if (value.isEmpty()) emptyList() else listOf(value)
            else -> emptyList()
        }
}

@Serializable
data class FilterRule(
    val id: String = UUID.randomUUID().toString(),
    val field: FilterField,
    val op: FilterOperator,
    val value: FilterValue = FilterValue.None,
)

@Serializable
data class FilterGroup(
    val id: String = UUID.randomUUID().toString(),
    val match: FilterMatchMode = FilterMatchMode.ALL,
    val children: List<FilterNode> = emptyList(),
) {
    val isEmpty: Boolean get() = children.isEmpty()

    val hasNestedGroups: Boolean
        get() = match == FilterMatchMode.ANY || children.any { it is FilterNode.Group }

    val ruleCount: Int
        get() = children.sumOf { node ->
            when (node) {
                is FilterNode.Rule -> 1
                is FilterNode.Group -> node.group.ruleCount
            }
        }
}

@Serializable
sealed class FilterNode {
    @Serializable data class Rule(val rule: FilterRule) : FilterNode()
    @Serializable data class Group(val group: FilterGroup) : FilterNode()

    val id: String
        get() = when (this) {
            is Rule -> rule.id
            is Group -> group.id
        }
}

object ViewAssigneeToken {
    const val CURRENT_USER = "current_user"
    const val UNASSIGNED = "unassigned"
}

data class WorkspaceView(
    val id: String = UUID.randomUUID().toString(),
    val title: String,
    val icon: String? = null,
    val isPinned: Boolean = true,
    val filter: FilterGroup = FilterGroup(),
    val sort: SortSpec = SortSpec.DEFAULT_RECENT,
    val viewAs: ViewPresentation = ViewPresentation.NOTES,
    val notesLayout: NotesViewLayout = NotesViewLayout.LIST,
    val todoLayout: TodoViewLayout = TodoViewLayout.NESTED,
    val calendarLayout: CalendarViewLayout = CalendarViewLayout.MONTH,
    val showMatchingCount: Boolean = true,
    val showUnreadIndicator: Boolean = false,
    val order: Int = 0,
    val extendsPath: String? = null,
    val kanbanConfig: KanbanBoardConfig? = null,
    val rowProperties: List<String>? = null,
    val authoredOptions: Set<ViewDocument.Option>? = null,
) {
    val effectiveKanbanConfig: KanbanBoardConfig get() = kanbanConfig ?: KanbanBoardConfig.defaults

    val emojiIcon: String?
        get() = icon?.takeIf { NoteDocument.isEmoji(it) }

    val systemIcon: String
        get() {
            val trimmed = icon?.trim()
            if (trimmed.isNullOrEmpty() || emojiIcon != null) return viewAs.defaultIcon
            return trimmed
        }
}

data class ViewSidebarSummary(
    val view: WorkspaceView,
    val matchingCount: Int,
    val hasUnread: Boolean,
) {
    val id: String get() = view.id
}

object ViewRuleFormatter {
    fun englishPhrase(rule: FilterRule, roster: HouseholdRoster?): String {
        val isNegated = rule.op == FilterOperator.NOT_EQUALS || rule.op == FilterOperator.NOT_IN_LIST

        return when (rule.field) {
            FilterField.Tags -> when (rule.op) {
                FilterOperator.IS_EMPTY -> "Untagged"
                FilterOperator.EXISTS -> "Any tag"
                else -> {
                    val tags = rule.value.listValue.map { "#${it.trim('#', ' ')}" }
                    if (tags.isEmpty()) {
                        if (isNegated) "Not tagged" else "Any tag"
                    } else {
                        val joined = joinWithOr(tags)
                        if (isNegated) "Not tagged $joined" else "Tagged $joined"
                    }
                }
            }

            FilterField.Assigned -> when (rule.op) {
                FilterOperator.IS_EMPTY -> "Unassigned"
                FilterOperator.EXISTS -> "Assigned"
                else -> {
                    val tokens = rule.value.listValue
                    val hasUnassigned = tokens.any { it.equals(ViewAssigneeToken.UNASSIGNED, ignoreCase = true) }
                    val people = tokens
                        .filterNot { it.equals(ViewAssigneeToken.UNASSIGNED, ignoreCase = true) }
                        .map { displayAssigneeName(it, roster) }
                    if (isNegated) {
                        when {
                            hasUnassigned && people.isEmpty() -> "Assigned to someone"
                            !hasUnassigned && people.isNotEmpty() -> "Not assigned to ${joinWithOr(people)}"
                            hasUnassigned && people.isNotEmpty() -> "Assigned to someone other than ${joinWithOr(people)}"
                            else -> "Anyone"
                        }
                    } else {
                        when {
                            hasUnassigned && people.isEmpty() -> "Unassigned"
                            !hasUnassigned && people.isNotEmpty() -> "Assigned to ${joinWithOr(people)}"
                            hasUnassigned && people.isNotEmpty() -> "Unassigned or assigned to ${joinWithOr(people)}"
                            else -> "Anyone"
                        }
                    }
                }
            }

            FilterField.Mentions -> when (rule.op) {
                FilterOperator.IS_EMPTY -> "No mentions"
                FilterOperator.EXISTS -> "Has mentions"
                else -> {
                    val people = joinWithOr(rule.value.listValue.map { displayAssigneeName(it, roster) })
                    if (people.isEmpty()) "Any mention"
                    else if (isNegated) "Doesn't mention $people" else "Mentions $people"
                }
            }

            FilterField.Type -> {
                val labels = rule.value.listValue.map(::displayTypeName)
                if (labels.isEmpty()) "All types"
                else {
                    val joined = joinWithOr(labels)
                    if (isNegated) "Not $joined" else joined.replaceFirstChar { it.uppercaseChar() }
                }
            }

            FilterField.Status -> {
                val statuses = rule.value.listValue.map(::displayStatusName)
                if (rule.op == FilterOperator.NOT_EQUALS &&
                    rule.value.listValue.map { it.lowercase(Locale.ROOT) } == listOf("done")
                ) {
                    "Open"
                } else if (statuses.isEmpty()) {
                    "Any status"
                } else {
                    val joined = joinWithOr(statuses)
                    if (isNegated) "Not $joined" else joined.replaceFirstChar { it.uppercaseChar() }
                }
            }

            FilterField.Path -> {
                val paths = rule.value.listValue
                if (paths.isEmpty()) "Anywhere"
                else {
                    val joined = joinWithOr(paths)
                    val prefix = if (isNegated) "Not in $joined" else "In $joined"
                    val boundedPaths = rule.value as? FilterValue.BoundedPaths
                    if (boundedPaths == null) prefix else "$prefix · ${boundedPaths.depthLabel}"
                }
            }

            FilterField.Text -> {
                val query = rule.value.stringValue.trim()
                if (query.isEmpty()) {
                    if (isNegated) "Doesn't contain text" else "Contains text"
                } else {
                    if (isNegated) "Doesn't contain \"$query\"" else "Contains \"$query\""
                }
            }

            FilterField.Presence -> when (rule.op) {
                FilterOperator.IS_EMPTY -> "No active presence"
                else -> "Has active presence"
            }

            FilterField.Due, FilterField.Date, FilterField.DateRange,
            FilterField.CreatedAt, FilterField.UpdatedAt, FilterField.LastPresence,
            -> {
                val fieldName = when (rule.field) {
                    FilterField.Due -> "Due"
                    FilterField.Date, FilterField.DateRange -> "Date"
                    FilterField.CreatedAt -> "Created"
                    FilterField.UpdatedAt -> "Updated"
                    FilterField.LastPresence -> "Last presence"
                    else -> rule.field.label
                }
                formatDateRule(rule, fieldName, isNegated)
            }

            is FilterField.Property -> {
                val key = rule.field.key
                when (rule.op) {
                    FilterOperator.EXISTS -> "$key is set"
                    FilterOperator.IS_EMPTY -> "$key is empty"
                    else -> if (rule.value is FilterValue.DateVal) {
                        formatDateRule(rule, key, isNegated)
                    } else {
                        "$key ${rule.op.label} ${rule.value.stringValue}"
                    }
                }
            }
        }
    }

    fun englishSummary(group: FilterGroup, query: String = "", roster: HouseholdRoster?): String {
        val parts = mutableListOf<String>()
        val trimmed = query.trim()
        if (trimmed.isNotEmpty()) parts.add("\"$trimmed\"")
        val connector = if (group.match == FilterMatchMode.ALL) " and " else " or "
        val groupPhrases = group.children.mapNotNull { node ->
            when (node) {
                is FilterNode.Rule -> englishPhrase(node.rule, roster)
                is FilterNode.Group -> {
                    val inner = englishSummary(node.group, roster = roster)
                    if (inner.isEmpty()) null else "($inner)"
                }
            }
        }
        if (groupPhrases.isNotEmpty()) parts.add(groupPhrases.joinToString(connector))
        return parts.joinToString(" and ")
    }

    private fun formatDateRule(rule: FilterRule, fieldName: String, isNegated: Boolean): String = when (rule.op) {
        FilterOperator.EXISTS -> "Has ${fieldName.lowercase(Locale.ROOT)} date"
        FilterOperator.IS_EMPTY -> "No ${fieldName.lowercase(Locale.ROOT)} date"
        else -> when (val dateVal = (rule.value as? FilterValue.DateVal)?.value) {
            is FilterDateValue.Preset -> datePresetPhrase(rule.field, fieldName, dateVal.preset, isNegated)
            is FilterDateValue.Window -> "$fieldName ${if (isNegated) "outside" else "in"} ${dateVal.displayLabel.lowercase(Locale.ROOT)}"
            is FilterDateValue.RelativeDays, is FilterDateValue.Relative ->
                "$fieldName ${humanDateOperator(rule.op)} ${dateVal.displayLabel.lowercase(Locale.ROOT)}"
            is FilterDateValue.Absolute -> "$fieldName ${humanDateOperator(rule.op)} ${dateVal.iso}"
            null -> "$fieldName ${humanDateOperator(rule.op)} ${rule.value.stringValue}"
        }
    }

    private fun datePresetPhrase(
        field: FilterField,
        fieldName: String,
        preset: DateFilterPreset,
        isNegated: Boolean,
    ): String {
        val lowerField = fieldName.lowercase(Locale.ROOT)
        return when (preset) {
            DateFilterPreset.OVERDUE -> if (isNegated) "Not overdue" else "Overdue"
            DateFilterPreset.TODAY -> if (isNegated) "Not $lowerField today" else "$fieldName today"
            DateFilterPreset.NEXT_7_DAYS -> if (isNegated) "Not $lowerField in next 7 days" else "$fieldName in next 7 days"
            DateFilterPreset.PAST_7_DAYS -> if (isNegated) "Not $lowerField in past 7 days" else "$fieldName in past 7 days"
            DateFilterPreset.HAS_DATE -> {
                val noun = if (field == FilterField.Due) "due date" else "date"
                if (isNegated) "No $noun" else "Has a $noun"
            }
        }
    }

    private fun humanDateOperator(op: FilterOperator): String = when (op) {
        FilterOperator.LESS_THAN_OR_EQUAL -> "on or before"
        FilterOperator.LESS_THAN -> "before"
        FilterOperator.GREATER_THAN_OR_EQUAL -> "on or after"
        FilterOperator.GREATER_THAN -> "after"
        FilterOperator.EQUALS -> "on"
        FilterOperator.NOT_EQUALS -> "not on"
        else -> op.label
    }

    private fun joinWithOr(items: List<String>): String = when (items.size) {
        0 -> ""
        1 -> items[0]
        2 -> "${items[0]} or ${items[1]}"
        else -> "${items.dropLast(1).joinToString(", ")}, or ${items.last()}"
    }

    private fun displayAssigneeName(token: String, roster: HouseholdRoster?): String {
        val lower = token.lowercase(Locale.ROOT)
        if (lower == ViewAssigneeToken.CURRENT_USER || lower == "me") return "current user"
        if (lower == ViewAssigneeToken.UNASSIGNED) return "unassigned"
        val uuid = MemberReference.parseUuid(token)
        if (uuid != null) roster?.memberById(uuid)?.let { return it.name }
        return token
    }

    private fun displayTypeName(token: String): String = when (token.lowercase(Locale.ROOT)) {
        "todo", "todos" -> "todos"
        "note", "notes" -> "notes"
        "calendar", "event", "events" -> "calendar"
        "contact", "contacts" -> "contacts"
        else -> token
    }

    private fun displayStatusName(token: String): String = when (token.lowercase(Locale.ROOT)) {
        "open" -> "open"
        "done", "completed" -> "completed"
        else -> token.lowercase(Locale.ROOT)
    }
}

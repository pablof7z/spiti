package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.workspace.HouseholdRoster
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonEncoder
import java.util.Locale
import java.util.UUID

@Serializable
enum class ViewPresentation(val rawValue: String, val label: String, val defaultIcon: String) {
    @SerialName("notes")
    NOTES("notes", "Notes", "doc.text.magnifyingglass"),

    @SerialName("todos")
    TODOS("todos", "Todos", "checklist"),

    @SerialName("calendar")
    CALENDAR("calendar", "Calendar", "calendar"),

    @SerialName("contacts")
    CONTACTS("contacts", "Contacts", "person.crop.circle"),

    @SerialName("kanban")
    KANBAN("kanban", "Kanban", "rectangle.split.3x1")
}

@Serializable
enum class NotesViewLayout(val rawValue: String, val label: String) {
    @SerialName("list")
    LIST("list", "List"),

    @SerialName("cards")
    CARDS("cards", "Cards")
}

@Serializable(with = TodoViewLayoutSerializer::class)
enum class TodoViewLayout(val rawValue: String, val label: String) {
    NESTED("nested", "Nested"),
    GROUPED("grouped", "Grouped"),
    LIST("list", "List")
}

object TodoViewLayoutSerializer : KSerializer<TodoViewLayout> {
    override val descriptor: SerialDescriptor =
        PrimitiveSerialDescriptor("TodoViewLayout", PrimitiveKind.STRING)

    override fun deserialize(decoder: Decoder): TodoViewLayout {
        val raw = decoder.decodeString().trim().lowercase(Locale.ROOT)
        return when (raw) {
            "nested" -> TodoViewLayout.NESTED
            "grouped" -> TodoViewLayout.GROUPED
            "list" -> TodoViewLayout.LIST
            else -> throw SerializationException("Unknown TodoViewLayout: $raw")
        }
    }

    override fun serialize(encoder: Encoder, value: TodoViewLayout) {
        encoder.encodeString(value.rawValue)
    }
}

@Serializable
enum class CalendarViewLayout(val rawValue: String, val label: String) {
    @SerialName("month")
    MONTH("month", "Month"),

    @SerialName("agenda")
    AGENDA("agenda", "Agenda")
}

@Serializable
enum class ViewSortField(val rawValue: String, val label: String) {
    @SerialName("updatedAt")
    UPDATED_AT("updatedAt", "Updated Date"),

    @SerialName("createdAt")
    CREATED_AT("createdAt", "Created Date"),

    @SerialName("due")
    DUE("due", "Due Date"),

    @SerialName("title")
    TITLE("title", "Name"),

    @SerialName("matchingCount")
    MATCHING_COUNT("matchingCount", "Item Count")
}

@Serializable
enum class ViewSortDirection(val rawValue: String, val label: String) {
    @SerialName("ascending")
    ASCENDING("ascending", "Ascending"),

    @SerialName("descending")
    DESCENDING("descending", "Descending")
}

@Serializable
data class ViewSort(
    val field: ViewSortField,
    val direction: ViewSortDirection
) {
    companion object {
        val DEFAULT_RECENT = ViewSort(ViewSortField.UPDATED_AT, ViewSortDirection.DESCENDING)
        val DEFAULT_DUE_ASCENDING = ViewSort(ViewSortField.DUE, ViewSortDirection.ASCENDING)
        val DEFAULT_TITLE = ViewSort(ViewSortField.TITLE, ViewSortDirection.ASCENDING)
    }
}

@Serializable
enum class FilterMatchMode(val rawValue: String, val label: String) {
    @SerialName("all")
    ALL("all", "All"),

    @SerialName("any")
    ANY("any", "Any")
}

sealed class FilterField {
    data object Type : FilterField()
    data object Status : FilterField()
    data object Assigned : FilterField()
    data object Mentions : FilterField()
    data object Path : FilterField()
    data object Tags : FilterField()
    data object Due : FilterField()
    data object Date : FilterField()
    data object DateRange : FilterField()
    data object CreatedAt : FilterField()
    data object UpdatedAt : FilterField()
    data object Presence : FilterField()
    data object LastPresence : FilterField()
    data object Text : FilterField()
    data class Property(val key: String) : FilterField()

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
                FilterOperator.EXISTS
            )
            Mentions -> listOf(
                FilterOperator.IN_LIST,
                FilterOperator.NOT_IN_LIST,
                FilterOperator.EQUALS,
                FilterOperator.NOT_EQUALS,
                FilterOperator.IS_EMPTY,
                FilterOperator.EXISTS
            )
            Path -> listOf(
                FilterOperator.IN_LIST,
                FilterOperator.NOT_IN_LIST,
                FilterOperator.STARTS_WITH,
                FilterOperator.NOT_EQUALS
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
                FilterOperator.IS_EMPTY
            )
            is Property -> listOf(
                FilterOperator.EQUALS,
                FilterOperator.NOT_EQUALS,
                FilterOperator.CONTAINS,
                FilterOperator.EXISTS,
                FilterOperator.IS_EMPTY
            )
        }

    companion object {
        val standardFields: List<FilterField>
            get() = listOf(
            Type, Status, Assigned, Mentions, Path, Tags, Due, Date, CreatedAt, UpdatedAt, Presence, LastPresence, Text
        )

        fun fromRawString(raw: String): FilterField = when (raw.lowercase(Locale.ROOT)) {
            "type" -> Type
            "status" -> Status
            "assigned" -> Assigned
            "mentions" -> Mentions
            "path" -> Path
            "tags" -> Tags
            "due" -> Due
            "date" -> Date
            "date_range", "daterange", "date-range" -> DateRange
            "created_at", "createdat" -> CreatedAt
            "updated_at", "updatedat" -> UpdatedAt
            "presence" -> Presence
            "last_presence", "lastpresence" -> LastPresence
            "text" -> Text
            else -> if (raw.lowercase(Locale.ROOT).startsWith("property:")) {
                Property(raw.drop("property:".length))
            } else {
                Property(raw)
            }
        }
    }
}

internal val FilterField.wireName: String
    get() = when (this) {
        FilterField.Type -> "type"
        FilterField.Status -> "status"
        FilterField.Assigned -> "assigned"
        FilterField.Mentions -> "mentions"
        FilterField.Path -> "path"
        FilterField.Tags -> "tags"
        FilterField.Due -> "due"
        FilterField.Date -> "date"
        FilterField.DateRange -> "date_range"
        FilterField.CreatedAt -> "created_at"
        FilterField.UpdatedAt -> "updated_at"
        FilterField.Presence -> "presence"
        FilterField.LastPresence -> "last_presence"
        FilterField.Text -> "text"
        is FilterField.Property -> "property:$key"
    }

@Serializable
enum class FilterOperator(val rawValue: String, val label: String) {
    @SerialName("equals")
    EQUALS("equals", "is"),

    @SerialName("notEquals")
    NOT_EQUALS("notEquals", "is not"),

    @SerialName("inList")
    IN_LIST("inList", "is any of"),

    @SerialName("notInList")
    NOT_IN_LIST("notInList", "is none of"),

    @SerialName("startsWith")
    STARTS_WITH("startsWith", "starts with"),

    @SerialName("contains")
    CONTAINS("contains", "contains"),

    @SerialName("lessThan")
    LESS_THAN("lessThan", "before"),

    @SerialName("lessThanOrEqual")
    LESS_THAN_OR_EQUAL("lessThanOrEqual", "on or before"),

    @SerialName("greaterThan")
    GREATER_THAN("greaterThan", "after"),

    @SerialName("greaterThanOrEqual")
    GREATER_THAN_OR_EQUAL("greaterThanOrEqual", "on or after"),

    @SerialName("exists")
    EXISTS("exists", "is set"),

    @SerialName("isEmpty")
    IS_EMPTY("isEmpty", "is empty");

    val requiresValue: Boolean
        get() = this != EXISTS && this != IS_EMPTY
}

@Serializable
enum class DateFilterPreset(val rawValue: String, val label: String) {
    @SerialName("overdue")
    OVERDUE("overdue", "Overdue"),

    @SerialName("today")
    TODAY("today", "Today"),

    @SerialName("next7Days")
    NEXT_7_DAYS("next7Days", "Next 7 Days"),

    @SerialName("past7Days")
    PAST_7_DAYS("past7Days", "Past 7 Days"),

    @SerialName("hasDate")
    HAS_DATE("hasDate", "Has Date");

    companion object {
        fun fromRaw(raw: String): DateFilterPreset? =
            entries.firstOrNull { it.rawValue == raw }
    }
}

@Serializable
enum class RelativeDateUnit(val rawValue: String, val singularLabel: String) {
    @SerialName("minutes") MINUTES("minutes", "minute"),
    @SerialName("hours") HOURS("hours", "hour"),
    @SerialName("days") DAYS("days", "day"),
    @SerialName("weeks") WEEKS("weeks", "week"),
    @SerialName("months") MONTHS("months", "month");

    val isSubDay: Boolean get() = this == MINUTES || this == HOURS

    fun label(amount: Int): String = if (kotlin.math.abs(amount) == 1) singularLabel else rawValue

    companion object {
        fun fromRaw(raw: String): RelativeDateUnit? =
            entries.firstOrNull { it.rawValue.equals(raw.trim(), ignoreCase = true) }
    }
}

@Serializable
enum class RelativeDateDirection(val wireValue: String, val label: String) {
    @SerialName("ago") AGO("ago", "ago"),
    @SerialName("in the future") FROM_NOW("in the future", "from now");

    companion object {
        fun fromWire(raw: String): RelativeDateDirection? = when (raw.trim().lowercase(Locale.ROOT)) {
            "ago" -> AGO
            "in the future", "from now" -> FROM_NOW
            else -> null
        }
    }
}

sealed class FilterDateValue {
    data class Absolute(val iso: String) : FilterDateValue()
    data class RelativeDays(val days: Int) : FilterDateValue()
    data class Relative(
        val amount: Int,
        val unit: RelativeDateUnit,
        val direction: RelativeDateDirection,
    ) : FilterDateValue()
    data class Preset(val preset: DateFilterPreset) : FilterDateValue()
    data class Window(val direction: DateWindowDirection, val days: Int) : FilterDateValue() {
        init { require(days > 0) }

        val bounds: IntRange get() = if (direction == DateWindowDirection.PAST) -days..0 else 0..days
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
enum class DateWindowDirection(val label: String) {
    @SerialName("past") PAST("Past"),
    @SerialName("next") NEXT("Next"),
}

sealed class FilterValue {
    data class Str(val value: String) : FilterValue()
    data class StringList(val values: List<String>) : FilterValue()
    data class BoundedPaths(val paths: List<String>, val maxDepth: Int) : FilterValue() {
        init { require(maxDepth > 0) }

        val depthLabel: String
            get() = if (maxDepth == 1) "Immediate Children" else "Up to $maxDepth Levels"
    }
    data class DateVal(val value: FilterDateValue) : FilterValue()
    data object None : FilterValue()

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

data class FilterRule(
    val id: String = UUID.randomUUID().toString(),
    val field: FilterField,
    val op: FilterOperator,
    val value: FilterValue = FilterValue.None
)

@Serializable(with = FilterGroupWireSerializer::class)
data class FilterGroup(
    val id: String = UUID.randomUUID().toString(),
    val match: FilterMatchMode = FilterMatchMode.ALL,
    val children: List<FilterNode> = emptyList()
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

object FilterGroupWireSerializer : KSerializer<FilterGroup> {
    override val descriptor: SerialDescriptor = JsonElement.serializer().descriptor

    override fun deserialize(decoder: Decoder): FilterGroup {
        val jsonDecoder = decoder as? JsonDecoder
            ?: throw SerializationException("FilterGroup requires JSON")
        return ViewQueryWire.decodeFilter(jsonDecoder.decodeJsonElement())
    }

    override fun serialize(encoder: Encoder, value: FilterGroup) {
        val jsonEncoder = encoder as? JsonEncoder
            ?: throw SerializationException("FilterGroup requires JSON")
        jsonEncoder.encodeJsonElement(ViewQueryWire.encodeFilter(value))
    }
}

sealed class FilterNode {
    data class Rule(val rule: FilterRule) : FilterNode()
    data class Group(val group: FilterGroup) : FilterNode()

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

@Serializable
data class WorkspaceView(
    val id: String = UUID.randomUUID().toString(),
    val title: String,
    val icon: String? = null,
    val isPinned: Boolean = true,
    val filter: FilterGroup = FilterGroup(),
    val sort: ViewSort = ViewSort.DEFAULT_RECENT,
    val viewAs: ViewPresentation = ViewPresentation.NOTES,
    val notesLayout: NotesViewLayout = NotesViewLayout.LIST,
    val todoLayout: TodoViewLayout = TodoViewLayout.NESTED,
    val calendarLayout: CalendarViewLayout = CalendarViewLayout.MONTH,
    val showMatchingCount: Boolean = true,
    val showUnreadIndicator: Boolean = false,
    val order: Int = 0,
    val extendsPath: String? = null,
    val archived: ArchiveFilterMode = ArchiveFilterMode.EXCLUDE,
    val kanbanConfig: KanbanBoardConfig? = null
) {
    val effectiveKanbanConfig: KanbanBoardConfig get() = kanbanConfig ?: KanbanBoardConfig.defaults

    val emojiIcon: String?
        get() = icon?.takeIf { NoteDocument.isEmoji(it) }

    val systemIcon: String
        get() {
            val trimmed = icon?.trim()
            if (trimmed.isNullOrEmpty() || emojiIcon != null) {
                return viewAs.defaultIcon
            }
            return trimmed
        }
}

data class ViewSidebarSummary(
    val view: WorkspaceView,
    val matchingCount: Int,
    val hasUnread: Boolean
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
                            hasUnassigned && people.isNotEmpty() ->
                                "Assigned to someone other than ${joinWithOr(people)}"
                            else -> "Anyone"
                        }
                    } else {
                        when {
                            hasUnassigned && people.isEmpty() -> "Unassigned"
                            !hasUnassigned && people.isNotEmpty() -> "Assigned to ${joinWithOr(people)}"
                            hasUnassigned && people.isNotEmpty() ->
                                "Unassigned or assigned to ${joinWithOr(people)}"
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
                if (labels.isEmpty()) {
                    "All types"
                } else {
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
                if (paths.isEmpty()) {
                    "Anywhere"
                } else {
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

            FilterField.Due, FilterField.Date, FilterField.DateRange, FilterField.CreatedAt, FilterField.UpdatedAt, FilterField.LastPresence -> {
                val fieldName = when (rule.field) {
                    FilterField.Due -> "Due"
                    FilterField.Date, FilterField.DateRange -> "Date"
                    FilterField.CreatedAt -> "Created"
                    FilterField.UpdatedAt -> "Updated"
                    FilterField.LastPresence -> "Last presence"
                    else -> rule.field.label
                }
                when (rule.op) {
                    FilterOperator.EXISTS -> "Has ${fieldName.lowercase(Locale.ROOT)} date"
                    FilterOperator.IS_EMPTY -> "No ${fieldName.lowercase(Locale.ROOT)} date"
                    else -> {
                        val dateVal = (rule.value as? FilterValue.DateVal)?.value
                        when (dateVal) {
                            is FilterDateValue.Preset -> datePresetPhrase(rule.field, fieldName, dateVal.preset, isNegated)
                            is FilterDateValue.Window -> "$fieldName ${if (isNegated) "outside" else "in"} ${dateVal.displayLabel.lowercase(Locale.ROOT)}"
                            is FilterDateValue.RelativeDays, is FilterDateValue.Relative ->
                                "$fieldName ${humanDateOperator(rule.op)} ${dateVal.displayLabel.lowercase(Locale.ROOT)}"
                            is FilterDateValue.Absolute ->
                                "$fieldName ${humanDateOperator(rule.op)} ${dateVal.iso}"
                            null -> "$fieldName ${humanDateOperator(rule.op)} ${rule.value.stringValue}"
                        }
                    }
                }
            }

            is FilterField.Property -> {
                val key = rule.field.key
                when (rule.op) {
                    FilterOperator.EXISTS -> "$key is set"
                    FilterOperator.IS_EMPTY -> "$key is empty"
                    else -> {
                        val dateVal = (rule.value as? FilterValue.DateVal)?.value
                        if (dateVal != null) {
                            when (dateVal) {
                                is FilterDateValue.Preset -> datePresetPhrase(rule.field, key, dateVal.preset, isNegated)
                                is FilterDateValue.Window -> "$key ${if (isNegated) "outside" else "in"} ${dateVal.displayLabel.lowercase(Locale.ROOT)}"
                                is FilterDateValue.RelativeDays, is FilterDateValue.Relative ->
                                    "$key ${humanDateOperator(rule.op)} ${dateVal.displayLabel.lowercase(Locale.ROOT)}"
                                is FilterDateValue.Absolute ->
                                    "$key ${humanDateOperator(rule.op)} ${dateVal.iso}"
                            }
                        } else {
                            "$key ${rule.op.label} ${rule.value.stringValue}"
                        }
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
        if (groupPhrases.isNotEmpty()) {
            parts.add(groupPhrases.joinToString(connector))
        }
        return parts.joinToString(" and ")
    }

    private fun datePresetPhrase(
        field: FilterField,
        fieldName: String,
        preset: DateFilterPreset,
        isNegated: Boolean
    ): String {
        val lowerField = fieldName.lowercase(Locale.ROOT)
        return when (preset) {
            DateFilterPreset.OVERDUE -> if (isNegated) "Not overdue" else "Overdue"
            DateFilterPreset.TODAY -> if (isNegated) "Not $lowerField today" else "$fieldName today"
            DateFilterPreset.NEXT_7_DAYS ->
                if (isNegated) "Not $lowerField in next 7 days" else "$fieldName in next 7 days"
            DateFilterPreset.PAST_7_DAYS ->
                if (isNegated) "Not $lowerField in past 7 days" else "$fieldName in past 7 days"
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
        if (uuid != null) {
            roster?.memberById(uuid)?.let { return it.name }
        }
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

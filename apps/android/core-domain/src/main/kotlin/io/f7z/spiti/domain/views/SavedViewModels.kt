package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.descriptors.buildClassSerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonEncoder
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.util.Locale
import java.util.UUID

@Serializable
enum class SavedViewScope {
    @SerialName("household")
    HOUSEHOLD,

    @SerialName("personal")
    PERSONAL;

    val label: String
        get() = when (this) {
            HOUSEHOLD -> "Household"
            PERSONAL -> "Personal"
        }
}

@Serializable
enum class SavedViewPresentation(val rawValue: String, val label: String, val defaultIcon: String) {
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

    @SerialName("week")
    WEEK("week", "Week"),

    @SerialName("agenda")
    AGENDA("agenda", "Agenda")
}

@Serializable
enum class SavedViewSortField(val rawValue: String, val label: String) {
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
enum class SavedViewSortDirection(val rawValue: String, val label: String) {
    @SerialName("ascending")
    ASCENDING("ascending", "Ascending"),

    @SerialName("descending")
    DESCENDING("descending", "Descending")
}

@Serializable
data class SavedViewSort(
    val field: SavedViewSortField,
    val direction: SavedViewSortDirection
) {
    companion object {
        val DEFAULT_RECENT = SavedViewSort(SavedViewSortField.UPDATED_AT, SavedViewSortDirection.DESCENDING)
        val DEFAULT_DUE_ASCENDING = SavedViewSort(SavedViewSortField.DUE, SavedViewSortDirection.ASCENDING)
        val DEFAULT_TITLE = SavedViewSort(SavedViewSortField.TITLE, SavedViewSortDirection.ASCENDING)
    }
}

@Serializable
enum class FilterMatchMode(val rawValue: String, val label: String) {
    @SerialName("all")
    ALL("all", "All"),

    @SerialName("any")
    ANY("any", "Any")
}

@Serializable(with = FilterFieldSerializer::class)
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
            Text -> "Text"
            is Property -> key
        }

    val isDateField: Boolean
        get() = when (this) {
            Due, Date, DateRange, CreatedAt, UpdatedAt -> true
            else -> false
        }

    val defaultOperator: FilterOperator
        get() = when (this) {
            Type, Status -> FilterOperator.EQUALS
            Assigned, Mentions, Tags, Path -> FilterOperator.IN_LIST
            Text -> FilterOperator.CONTAINS
            Due, Date, DateRange, CreatedAt, UpdatedAt -> FilterOperator.LESS_THAN_OR_EQUAL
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
            Due, Date, DateRange, CreatedAt, UpdatedAt -> listOf(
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
            Type, Status, Assigned, Mentions, Path, Tags, Due, Date, CreatedAt, UpdatedAt, Text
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
            "text" -> Text
            else -> if (raw.lowercase(Locale.ROOT).startsWith("property:")) {
                Property(raw.drop("property:".length))
            } else {
                Property(raw)
            }
        }
    }
}

object FilterFieldSerializer : KSerializer<FilterField> {
    override val descriptor: SerialDescriptor = buildClassSerialDescriptor("FilterField")

    override fun deserialize(decoder: Decoder): FilterField {
        val jsonDecoder = decoder as? JsonDecoder
            ?: return FilterField.fromRawString(decoder.decodeString())
        return when (val element = jsonDecoder.decodeJsonElement()) {
            is JsonPrimitive -> FilterField.fromRawString(element.content)
            is JsonObject -> {
                val kind = element["kind"]?.jsonPrimitive?.content
                    ?: throw SerializationException("Expected kind in FilterField object")
                if (kind == "property") {
                    val key = element["key"]?.jsonPrimitive?.content
                        ?: throw SerializationException("Expected key for property FilterField")
                    FilterField.Property(key)
                } else {
                    FilterField.fromRawString(kind)
                }
            }
            else -> throw SerializationException("Unexpected JSON for FilterField")
        }
    }

    override fun serialize(encoder: Encoder, value: FilterField) {
        val jsonEncoder = encoder as? JsonEncoder
        if (value is FilterField.Property) {
            val obj = buildJsonObject {
                put("kind", JsonPrimitive("property"))
                put("key", JsonPrimitive(value.key))
            }
            if (jsonEncoder != null) {
                jsonEncoder.encodeJsonElement(obj)
            } else {
                encoder.encodeString("property:${value.key}")
            }
            return
        }
        encoder.encodeString(value.wireName)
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

@Serializable(with = FilterDateValueSerializer::class)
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

object FilterDateValueSerializer : KSerializer<FilterDateValue> {
    override val descriptor: SerialDescriptor = buildClassSerialDescriptor("FilterDateValue")

    override fun deserialize(decoder: Decoder): FilterDateValue {
        val jsonDecoder = decoder as? JsonDecoder
            ?: throw SerializationException("FilterDateValue requires JSON")
        val obj = jsonDecoder.decodeJsonElement().jsonObject
        val json = jsonDecoder.json
        return when {
            "absolute" in obj -> {
                val iso = obj["absolute"]!!.jsonObject["_0"]!!.jsonPrimitive.content
                FilterDateValue.Absolute(iso)
            }
            "relativeDays" in obj -> {
                val days = json.decodeFromJsonElement<Int>(obj["relativeDays"]!!.jsonObject["_0"]!!)
                FilterDateValue.RelativeDays(days)
            }
            "relative" in obj -> {
                val rel = obj.getValue("relative").jsonObject
                FilterDateValue.Relative(
                    amount = json.decodeFromJsonElement<Int>(rel.getValue("amount")),
                    unit = json.decodeFromJsonElement<RelativeDateUnit>(rel.getValue("unit")),
                    direction = json.decodeFromJsonElement<RelativeDateDirection>(rel.getValue("direction")),
                )
            }
            "window" in obj -> {
                val window = obj.getValue("window").jsonObject.getValue("_0").jsonObject
                FilterDateValue.Window(
                    json.decodeFromJsonElement<DateWindowDirection>(window.getValue("direction")),
                    json.decodeFromJsonElement<Int>(window.getValue("days")),
                )
            }
            "preset" in obj -> {
                val preset = json.decodeFromJsonElement<DateFilterPreset>(obj["preset"]!!.jsonObject["_0"]!!)
                FilterDateValue.Preset(preset)
            }
            else -> throw SerializationException("Unknown FilterDateValue case: ${obj.keys}")
        }
    }

    override fun serialize(encoder: Encoder, value: FilterDateValue) {
        val jsonEncoder = encoder as? JsonEncoder
            ?: throw SerializationException("FilterDateValue requires JSON")
        val json = jsonEncoder.json
        val obj = when (value) {
            is FilterDateValue.Absolute -> buildJsonObject {
                put("absolute", buildJsonObject { put("_0", JsonPrimitive(value.iso)) })
            }
            is FilterDateValue.RelativeDays -> buildJsonObject {
                put("relativeDays", buildJsonObject { put("_0", JsonPrimitive(value.days)) })
            }
            is FilterDateValue.Relative -> buildJsonObject {
                put("relative", buildJsonObject {
                    put("amount", JsonPrimitive(value.amount))
                    put("unit", json.encodeToJsonElement(value.unit))
                    put("direction", json.encodeToJsonElement(value.direction))
                })
            }
            is FilterDateValue.Window -> buildJsonObject {
                put("window", buildJsonObject {
                    put("_0", buildJsonObject {
                        put("direction", json.encodeToJsonElement(value.direction))
                        put("days", JsonPrimitive(value.days))
                    })
                })
            }
            is FilterDateValue.Preset -> buildJsonObject {
                put("preset", buildJsonObject { put("_0", json.encodeToJsonElement(value.preset)) })
            }
        }
        jsonEncoder.encodeJsonElement(obj)
    }
}

@Serializable(with = FilterValueSerializer::class)
sealed class FilterValue {
    data class Str(val value: String) : FilterValue()
    data class StringList(val values: List<String>) : FilterValue()
    data class DateVal(val value: FilterDateValue) : FilterValue()
    data object None : FilterValue()

    val stringValue: String
        get() = when (this) {
            is Str -> value
            is StringList -> values.joinToString(", ")
            is DateVal -> value.displayLabel
            None -> ""
        }

    val listValue: List<String>
        get() = when (this) {
            is StringList -> values
            is Str -> if (value.isEmpty()) emptyList() else listOf(value)
            else -> emptyList()
        }
}

object FilterValueSerializer : KSerializer<FilterValue> {
    override val descriptor: SerialDescriptor = buildClassSerialDescriptor("FilterValue")

    override fun deserialize(decoder: Decoder): FilterValue {
        val jsonDecoder = decoder as? JsonDecoder
            ?: throw SerializationException("FilterValue requires JSON")
        val obj = jsonDecoder.decodeJsonElement().jsonObject
        val json = jsonDecoder.json
        return when {
            "string" in obj -> {
                val s = obj["string"]!!.jsonObject["_0"]!!.jsonPrimitive.content
                FilterValue.Str(s)
            }
            "stringList" in obj -> {
                val list = json.decodeFromJsonElement<List<String>>(obj["stringList"]!!.jsonObject["_0"]!!)
                FilterValue.StringList(list)
            }
            "date" in obj -> {
                val d = json.decodeFromJsonElement<FilterDateValue>(obj["date"]!!.jsonObject["_0"]!!)
                FilterValue.DateVal(d)
            }
            "none" in obj -> FilterValue.None
            else -> throw SerializationException("Unknown FilterValue case: ${obj.keys}")
        }
    }

    override fun serialize(encoder: Encoder, value: FilterValue) {
        val jsonEncoder = encoder as? JsonEncoder
            ?: throw SerializationException("FilterValue requires JSON")
        val json = jsonEncoder.json
        val obj = when (value) {
            is FilterValue.Str -> buildJsonObject {
                put("string", buildJsonObject { put("_0", JsonPrimitive(value.value)) })
            }
            is FilterValue.StringList -> buildJsonObject {
                put("stringList", buildJsonObject { put("_0", json.encodeToJsonElement(value.values)) })
            }
            is FilterValue.DateVal -> buildJsonObject {
                put("date", buildJsonObject { put("_0", json.encodeToJsonElement(value.value)) })
            }
            FilterValue.None -> buildJsonObject {
                put("none", buildJsonObject {})
            }
        }
        jsonEncoder.encodeJsonElement(obj)
    }
}

@Serializable
data class FilterRule(
    val id: String = UUID.randomUUID().toString(),
    val field: FilterField,
    val op: FilterOperator,
    val value: FilterValue = FilterValue.None
)

@Serializable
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

@Serializable(with = FilterNodeSerializer::class)
sealed class FilterNode {
    data class Rule(val rule: FilterRule) : FilterNode()
    data class Group(val group: FilterGroup) : FilterNode()

    val id: String
        get() = when (this) {
            is Rule -> rule.id
            is Group -> group.id
        }
}

object FilterNodeSerializer : KSerializer<FilterNode> {
    override val descriptor: SerialDescriptor = buildClassSerialDescriptor("FilterNode")

    override fun deserialize(decoder: Decoder): FilterNode {
        val jsonDecoder = decoder as? JsonDecoder
            ?: throw SerializationException("FilterNode requires JSON")
        val obj = jsonDecoder.decodeJsonElement().jsonObject
        val json = jsonDecoder.json
        return when {
            "rule" in obj -> {
                val r = json.decodeFromJsonElement<FilterRule>(obj["rule"]!!.jsonObject["_0"]!!)
                FilterNode.Rule(r)
            }
            "group" in obj -> {
                val g = json.decodeFromJsonElement<FilterGroup>(obj["group"]!!.jsonObject["_0"]!!)
                FilterNode.Group(g)
            }
            else -> throw SerializationException("Unknown FilterNode case: ${obj.keys}")
        }
    }

    override fun serialize(encoder: Encoder, value: FilterNode) {
        val jsonEncoder = encoder as? JsonEncoder
            ?: throw SerializationException("FilterNode requires JSON")
        val json = jsonEncoder.json
        val obj = when (value) {
            is FilterNode.Rule -> buildJsonObject {
                put("rule", buildJsonObject { put("_0", json.encodeToJsonElement(value.rule)) })
            }
            is FilterNode.Group -> buildJsonObject {
                put("group", buildJsonObject { put("_0", json.encodeToJsonElement(value.group)) })
            }
        }
        jsonEncoder.encodeJsonElement(obj)
    }
}

object SavedViewAssigneeToken {
    const val CURRENT_USER = "current_user"
    const val UNASSIGNED = "unassigned"
}

@Serializable
data class SavedView(
    val id: String = UUID.randomUUID().toString(),
    val title: String,
    val icon: String? = null,
    val scope: SavedViewScope = SavedViewScope.HOUSEHOLD,
    val isPinned: Boolean = true,
    val filter: FilterGroup = FilterGroup(),
    val sort: SavedViewSort = SavedViewSort.DEFAULT_RECENT,
    val viewAs: SavedViewPresentation = SavedViewPresentation.NOTES,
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

    companion object {
        const val DEFAULT_TODOS_ID = "default-todos"
        const val DEFAULT_CALENDAR_ID = "default-calendar"
        const val DEFAULT_CONTACTS_ID = "default-contacts"

        val defaultHouseholdViews: List<SavedView> = listOf(
            SavedView(
                id = DEFAULT_TODOS_ID,
                title = "Todos",
                icon = "checklist",
                scope = SavedViewScope.HOUSEHOLD,
                isPinned = true,
                filter = FilterGroup(
                    id = "default-todos-root",
                    match = FilterMatchMode.ALL,
                    children = listOf(
                        FilterNode.Rule(
                            FilterRule(
                                id = "default-todos-type",
                                field = FilterField.Type,
                                op = FilterOperator.EQUALS,
                                value = FilterValue.Str("todo")
                            )
                        ),
                        FilterNode.Rule(
                            FilterRule(
                                id = "default-todos-status",
                                field = FilterField.Status,
                                op = FilterOperator.NOT_EQUALS,
                                value = FilterValue.Str("done")
                            )
                        )
                    )
                ),
                sort = SavedViewSort.DEFAULT_RECENT,
                viewAs = SavedViewPresentation.TODOS,
                notesLayout = NotesViewLayout.LIST,
                todoLayout = TodoViewLayout.NESTED,
                calendarLayout = CalendarViewLayout.MONTH,
                showMatchingCount = true,
                showUnreadIndicator = false,
                order = 0
            ),
            SavedView(
                id = DEFAULT_CALENDAR_ID,
                title = "Calendar",
                icon = "calendar",
                scope = SavedViewScope.HOUSEHOLD,
                isPinned = true,
                filter = FilterGroup(
                    id = "default-calendar-root",
                    match = FilterMatchMode.ALL,
                    children = listOf(
                        FilterNode.Rule(
                            FilterRule(
                                id = "default-calendar-type",
                                field = FilterField.Type,
                                op = FilterOperator.EQUALS,
                                value = FilterValue.Str("calendar")
                            )
                        )
                    )
                ),
                sort = SavedViewSort.DEFAULT_DUE_ASCENDING,
                viewAs = SavedViewPresentation.CALENDAR,
                notesLayout = NotesViewLayout.LIST,
                todoLayout = TodoViewLayout.NESTED,
                calendarLayout = CalendarViewLayout.MONTH,
                showMatchingCount = false,
                showUnreadIndicator = false,
                order = 1
            ),
            SavedView(
                id = DEFAULT_CONTACTS_ID,
                title = "Contacts",
                icon = "person.crop.circle",
                scope = SavedViewScope.HOUSEHOLD,
                isPinned = true,
                filter = FilterGroup(
                    id = "default-contacts-root",
                    match = FilterMatchMode.ALL,
                    children = listOf(
                        FilterNode.Rule(
                            FilterRule(
                                id = "default-contacts-type",
                                field = FilterField.Type,
                                op = FilterOperator.EQUALS,
                                value = FilterValue.Str("contact")
                            )
                        )
                    )
                ),
                sort = SavedViewSort.DEFAULT_TITLE,
                viewAs = SavedViewPresentation.CONTACTS,
                notesLayout = NotesViewLayout.LIST,
                todoLayout = TodoViewLayout.NESTED,
                calendarLayout = CalendarViewLayout.MONTH,
                showMatchingCount = false,
                showUnreadIndicator = true,
                order = 2
            )
        )
    }
}

data class SavedViewSidebarSummary(
    val view: SavedView,
    val matchingCount: Int,
    val hasUnread: Boolean
) {
    val id: String get() = view.id
}

object SavedViewRuleFormatter {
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
                    val hasUnassigned = tokens.any { it.equals(SavedViewAssigneeToken.UNASSIGNED, ignoreCase = true) }
                    val people = tokens
                        .filterNot { it.equals(SavedViewAssigneeToken.UNASSIGNED, ignoreCase = true) }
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
                    if (isNegated) "Not in $joined" else "In $joined"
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

            FilterField.Due, FilterField.Date, FilterField.DateRange, FilterField.CreatedAt, FilterField.UpdatedAt -> {
                val fieldName = when (rule.field) {
                    FilterField.Due -> "Due"
                    FilterField.Date, FilterField.DateRange -> "Date"
                    FilterField.CreatedAt -> "Created"
                    FilterField.UpdatedAt -> "Updated"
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
        if (lower == SavedViewAssigneeToken.CURRENT_USER || lower == "me") return "current user"
        if (lower == SavedViewAssigneeToken.UNASSIGNED) return "unassigned"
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

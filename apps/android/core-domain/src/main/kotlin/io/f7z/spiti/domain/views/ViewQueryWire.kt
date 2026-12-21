package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.NoteDocument
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import kotlin.math.abs

/** Spiti's shared compact query grammar. */
object ViewQueryWire {
    private val operators = mapOf(
        "=" to FilterOperator.EQUALS,
        "!=" to FilterOperator.NOT_EQUALS,
        "in" to FilterOperator.IN_LIST,
        "not in" to FilterOperator.NOT_IN_LIST,
        "under" to FilterOperator.STARTS_WITH,
        "empty" to FilterOperator.IS_EMPTY,
        "<" to FilterOperator.LESS_THAN,
        "<=" to FilterOperator.LESS_THAN_OR_EQUAL,
        ">" to FilterOperator.GREATER_THAN,
        ">=" to FilterOperator.GREATER_THAN_OR_EQUAL,
    )

    fun encodeSort(sort: SortSpec): JsonElement = sort.toJsonElement()

    fun decodeSort(wire: JsonElement): SortSpec = SortSpec.decodeStrict(wire)

    fun decodeFilter(wire: JsonElement?, strict: Boolean = false): FilterGroup {
        if (wire == null || wire == JsonNull) return FilterGroup(id = "where")
        return when (val node = decodeNode(wire, "where", strict, collapseWindow = false)) {
            is FilterNode.Group -> node.group
            is FilterNode.Rule -> FilterGroup(id = "where", children = listOf(node))
        }
    }

    fun encodeFilter(filter: FilterGroup): JsonObject =
        JsonObject(mapOf(filter.match.rawValue to JsonArray(filter.children.map(::encodeNode))))

    private fun decodeNode(wire: JsonElement, id: String, strict: Boolean, collapseWindow: Boolean = true): FilterNode {
        if (wire is JsonObject) {
            val (key, value) = wire.entries.singleOrNull()
                ?: throw SerializationException("Expected one all or any group")
            val match = FilterMatchMode.entries.firstOrNull { it.rawValue == key }
            if (match == null || value !is JsonArray) throw SerializationException("Expected one all or any group")
            val children = value.mapIndexed { index, child -> decodeNode(child, "$id/$key/$index", strict) }
            val group = FilterGroup(id = id, match = match, children = children)
            if (collapseWindow) editableWindow(group)?.let { return FilterNode.Rule(it) }
            return FilterNode.Group(group)
        }
        val tuple = wire as? JsonArray ?: throw SerializationException("Expected a query rule")
        if (tuple.size !in 2..3) throw SerializationException("Expected [field, operator, value?]")
        val rawField = tuple[0].requiredString("field")
        val field = FilterField.fromRawString(rawField)
        if (field is FilterField.Property && (!rawField.startsWith("property:", ignoreCase = true) || field.key.isEmpty())) {
            throw SerializationException("Unknown field: $rawField")
        }
        val rawOperator = tuple[1].requiredString("operator")
        val op = operators[rawOperator] ?: FilterOperator.entries.firstOrNull { it.rawValue == rawOperator }
            ?: throw SerializationException("Unknown operator: $rawOperator")
        val membership = op == FilterOperator.IN_LIST || op == FilterOperator.NOT_IN_LIST
        val comparison = op == FilterOperator.LESS_THAN || op == FilterOperator.LESS_THAN_OR_EQUAL ||
            op == FilterOperator.GREATER_THAN || op == FilterOperator.GREATER_THAN_OR_EQUAL
        val allowed = op in field.allowedOperators ||
            (membership && (field == FilterField.Type || field == FilterField.Status || field is FilterField.Property)) ||
            (comparison && field is FilterField.Property) || (field.isDateField && op == FilterOperator.NOT_EQUALS)
        if (!allowed) throw SerializationException("Operator $rawOperator does not apply to $rawField")
        if (op.requiresValue != (tuple.size == 3)) {
            throw SerializationException("Invalid operand for $rawField $rawOperator")
        }
        val value = tuple.getOrNull(2)?.let { decodeValue(field, op, it, strict) } ?: FilterValue.None
        when (value) {
            is FilterValue.StringList -> if (!membership || value.values.isEmpty() || value.values.any(String::isBlank)) {
                throw SerializationException("Expected a non-empty list for $rawField $rawOperator")
            }
            is FilterValue.Str -> if (membership || value.value.isBlank()) {
                throw SerializationException("Expected a non-empty value for $rawField $rawOperator")
            }
            else -> Unit
        }
        return FilterNode.Rule(FilterRule(id, field, op, value))
    }

    private fun decodeRelativeDateTuple(wire: JsonArray): FilterDateValue {
        val magnitude = (wire.getOrNull(0) as? JsonPrimitive)?.takeUnless { it.isString }?.longOrNull
        val unit = wire.getOrNull(1)?.let { runCatching { RelativeDateUnit.fromRaw(it.requiredString("unit")) }.getOrNull() }
        val direction = wire.getOrNull(2)?.let { runCatching { RelativeDateDirection.fromWire(it.requiredString("direction")) }.getOrNull() }
        if (wire.size != 3 || magnitude == null || magnitude < 0 || unit == null || direction == null) {
            throw SerializationException("Expected [number, unit, direction]")
        }
        if (unit == RelativeDateUnit.DAYS) {
            val days = if (direction == RelativeDateDirection.AGO) -magnitude else magnitude
            if (days !in Int.MIN_VALUE.toLong()..Int.MAX_VALUE.toLong()) {
                throw SerializationException("Relative date is out of range")
            }
            return FilterDateValue.RelativeDays(days.toInt())
        }
        if (magnitude > Int.MAX_VALUE.toLong()) {
            throw SerializationException("Relative date is out of range")
        }
        return FilterDateValue.Relative(magnitude.toInt(), unit, direction)
    }

    private fun decodeValue(field: FilterField, op: FilterOperator, wire: JsonElement, strict: Boolean): FilterValue {
        if (field == FilterField.Path && wire is JsonObject) {
            val paths = (wire["paths"] as? JsonArray)?.map { it.requiredString("path") }
            val depth = (wire["maxDepth"] as? JsonPrimitive)?.takeUnless { it.isString }?.intOrNull
            if (op !in field.allowedOperators || paths.isNullOrEmpty() || paths.any { it.isBlank() } ||
                depth == null || depth < 1
            ) {
                throw SerializationException("Expected non-empty paths and a positive maxDepth")
            }
            return FilterValue.BoundedPaths(paths, depth)
        }
        val isPropertyDateComparison = field is FilterField.Property && (
            op == FilterOperator.LESS_THAN || op == FilterOperator.LESS_THAN_OR_EQUAL ||
                op == FilterOperator.GREATER_THAN || op == FilterOperator.GREATER_THAN_OR_EQUAL
        )
        if (!field.isDateField && !isPropertyDateComparison) {
            if (field is FilterField.Property && wire is JsonArray && wire.size == 3) {
                val rel = runCatching { decodeRelativeDateTuple(wire) }.getOrNull()
                if (rel != null) return FilterValue.DateVal(rel)
            }
            return if (wire is JsonArray) FilterValue.StringList(wire.map { it.requiredString("value") })
            else FilterValue.Str(wire.requiredString("value"))
        }

        val date = if (wire is JsonArray) {
            decodeRelativeDateTuple(wire)
        } else {
            val raw = wire.requiredString("date")
            if (strict) {
                if (NoteDocument.extractCalendarISODate(raw) != null) {
                    return FilterValue.DateVal(FilterDateValue.Absolute(raw))
                }
                if (isPropertyDateComparison && raw.trim().toDoubleOrNull()?.isFinite() == true) {
                    return FilterValue.Str(raw)
                }
                throw SerializationException("Expected an ISO date or a relative date tuple")
            }
            val days = raw.removePrefix("today").toIntOrNull()?.takeIf {
                raw.startsWith("today+") || raw.startsWith("today-")
            }
            when {
                days != null -> FilterDateValue.RelativeDays(days)
                raw == "today" && op != FilterOperator.EQUALS && op != FilterOperator.NOT_EQUALS ->
                    FilterDateValue.RelativeDays(0)
                else -> DateFilterPreset.fromRaw(raw)?.let { FilterDateValue.Preset(it) } ?: FilterDateValue.Absolute(raw)
            }
        }
        return FilterValue.DateVal(date)
    }

    private fun encodeNode(node: FilterNode): JsonElement = when (node) {
        is FilterNode.Group -> encodeFilter(node.group)
        is FilterNode.Rule -> {
            val rule = node.rule
            val expanded = expandDateRule(rule)
            if (expanded == null) encodeRule(rule) else encodeNode(expanded)
        }
    }

    private fun encodeRule(rule: FilterRule): JsonArray {
        val field = rule.field.wireName
        val op = operators.entries.firstOrNull { it.value == rule.op }?.key ?: rule.op.rawValue
        val value = when (val wire = rule.value) {
            FilterValue.None -> null
            is FilterValue.Str -> JsonPrimitive(wire.value)
            is FilterValue.StringList -> JsonArray(wire.values.map(::JsonPrimitive))
            is FilterValue.BoundedPaths -> JsonObject(mapOf(
                "paths" to JsonArray(wire.paths.map(::JsonPrimitive)),
                "maxDepth" to JsonPrimitive(wire.maxDepth),
            ))
            is FilterValue.DateVal -> when (val date = wire.value) {
                is FilterDateValue.Absolute -> JsonPrimitive(date.iso)
                is FilterDateValue.RelativeDays -> JsonArray(listOf(
                    JsonPrimitive(abs(date.days.toLong())),
                    JsonPrimitive("days"),
                    JsonPrimitive(if (date.days < 0) "ago" else "in the future"),
                ))
                is FilterDateValue.Relative -> JsonArray(listOf(
                    JsonPrimitive(date.amount.coerceAtLeast(0)),
                    JsonPrimitive(date.unit.rawValue),
                    JsonPrimitive(date.direction.wireValue),
                ))
                else -> throw SerializationException("Date windows and presets require a date field")
            }
        }
        return JsonArray(listOfNotNull(JsonPrimitive(field), JsonPrimitive(op), value))
    }

    private fun expandDateRule(rule: FilterRule): FilterNode? {
        if (!rule.field.isDateField || rule.value == FilterValue.None) return null
        val date = (rule.value as? FilterValue.DateVal)?.value
        val preset = when (date) {
            is FilterDateValue.Preset -> date.preset
            else -> (rule.value as? FilterValue.Str)?.value?.let(DateFilterPreset::fromRaw)
        }
        if (preset == null && date !is FilterDateValue.Window) return null
        if (!rule.op.requiresValue) return FilterNode.Rule(rule.copy(value = FilterValue.None))

        fun bound(op: FilterOperator, days: Int) =
            FilterNode.Rule(rule.copy(op = op, value = FilterValue.DateVal(FilterDateValue.RelativeDays(days))))
        val missing = FilterNode.Rule(rule.copy(op = FilterOperator.IS_EMPTY, value = FilterValue.None))
        val negated = rule.op == FilterOperator.NOT_EQUALS
        val bounds = when (preset) {
            DateFilterPreset.HAS_DATE ->
                return if (negated) missing else FilterNode.Rule(rule.copy(op = FilterOperator.EXISTS, value = FilterValue.None))
            DateFilterPreset.TODAY -> return bound(if (negated) FilterOperator.NOT_EQUALS else FilterOperator.EQUALS, 0)
            DateFilterPreset.OVERDUE -> return if (negated) {
                FilterNode.Group(FilterGroup(match = FilterMatchMode.ANY, children = listOf(missing, bound(FilterOperator.GREATER_THAN_OR_EQUAL, 0))))
            } else bound(FilterOperator.LESS_THAN, 0)
            DateFilterPreset.PAST_7_DAYS -> -7..0
            DateFilterPreset.NEXT_7_DAYS -> 0..7
            null -> (date as FilterDateValue.Window).bounds
        }
        val children = if (negated) listOf(missing, bound(FilterOperator.LESS_THAN, bounds.first), bound(FilterOperator.GREATER_THAN, bounds.last))
            else listOf(bound(FilterOperator.GREATER_THAN_OR_EQUAL, bounds.first), bound(FilterOperator.LESS_THAN_OR_EQUAL, bounds.last))
        return FilterNode.Group(FilterGroup(match = if (negated) FilterMatchMode.ANY else FilterMatchMode.ALL, children = children))
    }

    private fun editableWindow(group: FilterGroup): FilterRule? {
        val negated = group.match == FilterMatchMode.ANY
        val offset = if (negated) 1 else 0
        if (group.children.size != offset + 2) return null
        val lower = (group.children[offset] as? FilterNode.Rule)?.rule ?: return null
        val upper = (group.children[offset + 1] as? FilterNode.Rule)?.rule ?: return null
        val lowerOp = if (negated) FilterOperator.LESS_THAN else FilterOperator.GREATER_THAN_OR_EQUAL
        if (!lower.field.isDateField || lower.field != upper.field || lower.op != lowerOp) return null
        if (upper.op != (if (negated) FilterOperator.GREATER_THAN else FilterOperator.LESS_THAN_OR_EQUAL)) return null
        if (negated) {
            val missing = (group.children[0] as? FilterNode.Rule)?.rule ?: return null
            if (missing.field != lower.field || missing.op != FilterOperator.IS_EMPTY) return null
        }
        fun day(rule: FilterRule) = ((rule.value as? FilterValue.DateVal)?.value as? FilterDateValue.RelativeDays)?.days
        val start = day(lower) ?: return null
        val end = day(upper) ?: return null
        val window = when {
            start == 0 && end > 0 -> FilterDateValue.Window(DateWindowDirection.NEXT, end)
            end == 0 && start in -Int.MAX_VALUE..-1 -> FilterDateValue.Window(DateWindowDirection.PAST, -start)
            else -> return null
        }
        return FilterRule(group.id, lower.field, if (negated) FilterOperator.NOT_EQUALS else FilterOperator.EQUALS, FilterValue.DateVal(window))
    }

    internal fun JsonElement.requiredString(label: String): String =
        (this as? JsonPrimitive)?.takeIf { it.isString }?.content
            ?: throw SerializationException("Expected a string for $label")
}

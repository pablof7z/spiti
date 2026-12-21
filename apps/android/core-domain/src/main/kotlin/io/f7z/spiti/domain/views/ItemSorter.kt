package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.ParsedPropertyValue
import io.f7z.spiti.domain.markdown.PropertyRegistry
import io.f7z.spiti.domain.markdown.PropertySchema
import io.f7z.spiti.domain.markdown.PropertyType
import io.f7z.spiti.domain.workspace.DomainCollator
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.NotePresenceSummary
import io.f7z.spiti.domain.workspace.ObservedProperty
import io.f7z.spiti.domain.workspace.PathMetadataStore
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspaceItemMetadata
import java.time.Instant
import java.time.ZoneId

/** Values needed to order a note or one row derived from it. */
data class SortableItem(
    val title: String,
    val path: String,
    val createdAt: Instant? = null,
    val updatedAt: Instant? = null,
    val lastPresence: Instant? = null,
    val matchingCount: Int? = null,
    val properties: Map<String, String> = emptyMap(),
    val pluginProperties: Map<String, String> = emptyMap(),
    val propertyRegistry: PropertyRegistry = PropertyRegistry.EMPTY,
    val roster: HouseholdRoster? = null,
    val resolvedProperties: Map<String, ObservedProperty>? = null,
)

class ItemSortContext(
    private val metadata: WorkspaceItemMetadata,
    val zone: ZoneId = ZoneId.systemDefault(),
    private val propertyRegistry: PropertyRegistry = PropertyRegistry.EMPTY,
    private val roster: HouseholdRoster? = null,
) {
    constructor(
        presenceByPath: Map<String, NotePresenceSummary> = emptyMap(),
        metadata: PathMetadataStore = PathMetadataStore(),
        zone: ZoneId = ZoneId.systemDefault(),
        propertyRegistry: PropertyRegistry = PropertyRegistry.EMPTY,
        roster: HouseholdRoster? = null,
        resolvedPropertiesByPath: Map<String, Map<String, ObservedProperty>> = emptyMap(),
    ) : this(WorkspaceItemMetadata(presenceByPath, metadata, resolvedPropertiesByPath), zone, propertyRegistry, roster)

    fun forEntry(entry: WorkspaceEntrySummary): SortableItem = forPath(
        title = entry.title,
        path = entry.path,
        createdAt = entry.createdAt,
        updatedAtMs = entry.updatedAtMs,
        properties = entry.frontmatterProperties,
    )

    fun forPath(
        title: String,
        path: String,
        createdAt: Instant? = null,
        updatedAtMs: Long = 0L,
        matchingCount: Int? = null,
        properties: Map<String, String> = emptyMap(),
    ): SortableItem {
        return SortableItem(
            title = title,
            path = path,
            createdAt = createdAt,
            updatedAt = updatedAtMs.takeIf { it > 0L }?.let(Instant::ofEpochMilli),
            lastPresence = metadata.presenceFor(path)?.lastSeenMs?.takeIf { it > 0L }?.let(Instant::ofEpochMilli),
            matchingCount = matchingCount,
            properties = properties,
            pluginProperties = metadata.computedProperties(path),
            propertyRegistry = propertyRegistry,
            roster = roster,
            resolvedProperties = metadata.resolvedProperties(path),
        )
    }
}

object ItemSorter {
    private sealed interface Value {
        data class Date(val value: Instant) : Value
        data class Number(val value: Double) : Value
        data class Truth(val value: Boolean) : Value
        data class Text(val value: String) : Value

        val rank: Int
            get() = when (this) {
                is Date -> 0
                is Number -> 1
                is Truth -> 2
                is Text -> 3
            }
    }

    private data class Ranked<T>(val item: T, val source: SortableItem, val values: List<Value?>)

    fun <T> sort(
        items: List<T>,
        spec: SortSpec,
        zone: ZoneId = ZoneId.systemDefault(),
        project: (T) -> SortableItem,
    ): List<T> {
        if (items.size < 2) return items
        val ordered = items.map { item ->
            val source = project(item)
            Ranked(item, source, spec.clauses.map { value(source, it.key, zone) })
        }.sortedWith { left, right ->
            for ((index, clause) in spec.clauses.withIndex()) {
                val order = compare(left.values[index], right.values[index], clause.direction)
                if (order != 0) return@sortedWith order
            }
            DomainCollator.compareStandard(left.source.title, right.source.title).takeIf { it != 0 }
                ?: DomainCollator.compareCaseInsensitive(left.source.path, right.source.path).takeIf { it != 0 }
                ?: left.source.path.compareTo(right.source.path)
        }
        val limit = spec.limit
        val result = if (limit != null && limit < ordered.size) ordered.take(limit.toInt()) else ordered
        return result.map { it.item }
    }

    private fun value(item: SortableItem, key: SortKey, zone: ZoneId): Value? = when (key) {
        SortKey.Title -> item.title.trim().takeIf { it.isNotEmpty() }?.let { Value.Text(it) }
        SortKey.CreatedAt -> item.createdAt?.let { Value.Date(it) }
        SortKey.UpdatedAt -> item.updatedAt?.let { Value.Date(it) }
        SortKey.LastPresence -> item.lastPresence?.let { Value.Date(it) }
        SortKey.MatchingCount -> item.matchingCount?.toDouble()?.let { Value.Number(it) }
        is SortKey.Property -> {
            val resolved = item.resolvedProperties
            val observation = resolved?.get(PropertySchema.normalizeKey(key.key))
            val raw = if (resolved != null) observation?.raw
                else PropertySchema.valueFromFields(key.key, item.properties) { item.pluginProperties }
            raw?.trim()?.takeIf { it.isNotEmpty() }?.let {
                parse(it, observation?.type ?: item.propertyRegistry.resolvedType(key.key, raw), item, zone)
            }
        }
    }

    private fun parse(raw: String, type: PropertyType, item: SortableItem, zone: ZoneId): Value {
        return when (val parsed = PropertySchema.parseValue(raw, type, zone)) {
            is ParsedPropertyValue.DateValue -> Value.Date(parsed.date.atStartOfDay(zone).toInstant())
            is ParsedPropertyValue.DateTimeValue -> Value.Date(Instant.ofEpochMilli(parsed.epochMs))
            is ParsedPropertyValue.DateRangeValue -> Value.Date(Instant.ofEpochMilli(parsed.startMs))
            is ParsedPropertyValue.Number -> Value.Number(parsed.value)
            is ParsedPropertyValue.Bool -> Value.Truth(parsed.value)
            is ParsedPropertyValue.EntityMember -> Value.Text(
                item.roster?.members?.firstOrNull { it.id.equals(parsed.memberId?.toString(), ignoreCase = true) }?.name
                    ?: parsed.fallbackName ?: parsed.raw,
            )
            is ParsedPropertyValue.PathValue -> Value.Text(parsed.logicalPath)
            is ParsedPropertyValue.Text -> Value.Text(parsed.value)
            is ParsedPropertyValue.Mismatch -> Value.Text(parsed.raw)
        }
    }

    private fun compare(left: Value?, right: Value?, direction: SortDirection): Int {
        if (left == null) return if (right == null) 0 else 1
        if (right == null) return -1
        if (left.rank != right.rank) return left.rank.compareTo(right.rank)

        val ascending = direction == SortDirection.ASCENDING
        val first = if (ascending) left else right
        val second = if (ascending) right else left
        return when (first) {
            is Value.Date -> first.value.compareTo((second as Value.Date).value)
            is Value.Number -> {
                val other = (second as Value.Number).value
                if (first.value == other) 0 else first.value.compareTo(other)
            }
            is Value.Truth -> first.value.compareTo((second as Value.Truth).value)
            is Value.Text -> DomainCollator.compareStandard(first.value, (second as Value.Text).value)
        }
    }
}

internal fun WorkspaceTodoPageGroup.sortableItem(
    matchingCount: Int,
    context: ItemSortContext = ItemSortContext(),
    entry: WorkspaceEntrySummary? = null,
): SortableItem = context.forPath(
    title = title,
    path = pagePath,
    createdAt = entry?.createdAt,
    updatedAtMs = updatedAtMs,
    matchingCount = matchingCount,
    properties = frontmatterProperties,
)

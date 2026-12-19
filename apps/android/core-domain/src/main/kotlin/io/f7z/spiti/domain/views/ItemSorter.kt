package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.workspace.DomainCollator
import io.f7z.spiti.domain.workspace.PathMetadataSource
import io.f7z.spiti.domain.workspace.PathMetadataStore
import io.f7z.spiti.domain.workspace.PathMetadataValue
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspacePath
import java.time.Instant
import java.time.ZoneId
import java.util.Locale

/** Values needed to order a note or one row derived from it. */
data class SortableItem(
    val title: String,
    val path: String,
    val createdAt: Instant? = null,
    val updatedAt: Instant? = null,
    val due: Instant? = null,
    val lastPresence: Instant? = null,
    val matchingCount: Int? = null,
    val properties: Map<String, String> = emptyMap(),
    val pluginProperties: Map<String, String> = emptyMap(),
)

class ItemSortContext(
    private val presenceByPath: Map<String, NotePresenceSummary> = emptyMap(),
    private val metadata: PathMetadataStore = PathMetadataStore(),
    val zone: ZoneId = ZoneId.systemDefault(),
) {
    fun forEntry(entry: WorkspaceEntrySummary): SortableItem = forPath(
        title = entry.title,
        path = entry.path,
        createdAt = entry.createdAt,
        updatedAtMs = entry.updatedAtMs,
        due = entry.dueDate?.atStartOfDay(zone)?.toInstant(),
        properties = entry.frontmatterProperties,
    )

    fun forPath(
        title: String,
        path: String,
        createdAt: Instant? = null,
        updatedAtMs: Long = 0L,
        due: Instant? = null,
        matchingCount: Int? = null,
        properties: Map<String, String> = emptyMap(),
    ): SortableItem {
        val lookupPath = (WorkspacePath.normalize(path) ?: path).trim('/').lowercase(Locale.ROOT)
        val pluginProperties = metadata.fields(path).mapNotNull { field ->
            if (field.source !is PathMetadataSource.Plugin) return@mapNotNull null
            val value = (field.value as? PathMetadataValue.Text)?.value ?: return@mapNotNull null
            SortKey.canonicalPropertyKey(field.key) to value
        }
        return SortableItem(
            title = title,
            path = path,
            createdAt = createdAt,
            updatedAt = updatedAtMs.takeIf { it > 0L }?.let(Instant::ofEpochMilli),
            due = due,
            lastPresence = presenceByPath[lookupPath]?.lastSeenMs?.takeIf { it > 0L }?.let(Instant::ofEpochMilli),
            matchingCount = matchingCount,
            properties = properties,
            pluginProperties = pluginProperties.toMap(),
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
        return items.map { item ->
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
        }.map { it.item }
    }

    private fun value(item: SortableItem, key: SortKey, zone: ZoneId): Value? = when (key) {
        SortKey.Title -> item.title.trim().takeIf { it.isNotEmpty() }?.let { Value.Text(it) }
        SortKey.CreatedAt -> item.createdAt?.let { Value.Date(it) }
        SortKey.UpdatedAt -> item.updatedAt?.let { Value.Date(it) }
        SortKey.Due -> item.due?.let { Value.Date(it) }
        SortKey.LastPresence -> item.lastPresence?.let { Value.Date(it) }
        SortKey.MatchingCount -> item.matchingCount?.toDouble()?.let { Value.Number(it) }
        is SortKey.Property -> {
            val properties = if (':' in key.key) item.pluginProperties else item.properties
            val raw = properties[SortKey.canonicalPropertyKey(key.key)] ?: properties[key.key]
            raw?.trim()?.takeIf { it.isNotEmpty() }?.let { parse(it, zone) }
        }
    }

    private fun parse(raw: String, zone: ZoneId): Value {
        if (raw.equals("true", ignoreCase = true)) return Value.Truth(true)
        if (raw.equals("false", ignoreCase = true)) return Value.Truth(false)
        raw.toDoubleOrNull()?.takeIf(Double::isFinite)?.let { return Value.Number(it) }
        NoteDocument.parseCreatedAt(raw, zone)?.let { return Value.Date(it) }
        return Value.Text(raw)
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
    due = dueDate?.atStartOfDay(context.zone)?.toInstant(),
    matchingCount = matchingCount,
    properties = frontmatterProperties,
)

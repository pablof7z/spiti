package io.f7z.spiti.domain.workspace

import io.f7z.spiti.domain.markdown.PropertySchema
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale

/**
 * Source of a metadata field attached to a workspace note path.
 * Precedence order is fixed: `Loro > Presence > Plugin > Frontmatter`, so lower-precedence
 * sources (such as stale YAML frontmatter keys) can never override authoritative CRDT metadata.
 */
sealed interface PathMetadataSource : Comparable<PathMetadataSource> {
    val precedence: Int
    val idPrefix: String

    data object Loro : PathMetadataSource {
        override val precedence: Int = 0
        override val idPrefix: String = "loro"
    }

    data object Presence : PathMetadataSource {
        override val precedence: Int = 1
        override val idPrefix: String = "presence"
    }

    data class Plugin(val name: String) : PathMetadataSource {
        override val precedence: Int = 2
        override val idPrefix: String get() = "plugin-$name"
    }

    data object Frontmatter : PathMetadataSource {
        override val precedence: Int = 3
        override val idPrefix: String = "frontmatter"
    }

    override fun compareTo(other: PathMetadataSource): Int {
        val precCmp = precedence.compareTo(other.precedence)
        if (precCmp != 0) return precCmp
        if (this is Plugin && other is Plugin) {
            return name.compareTo(other.name)
        }
        return 0
    }
}

sealed interface PathMetadataValue {
    data class Date(val epochMs: Long) : PathMetadataValue
    data class Person(val id: String?, val name: String) : PathMetadataValue
    data class Text(val value: String) : PathMetadataValue

    fun displayText(roster: HouseholdRoster? = null): String = when (this) {
        is Date -> {
            val formatter = DateTimeFormatter
                .ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT)
                .withLocale(Locale.getDefault())
            Instant.ofEpochMilli(epochMs).atZone(ZoneId.systemDefault()).format(formatter)
        }
        is Person -> {
            val member = id?.let { roster?.memberById(it) }
            if (member != null && roster != null) {
                member.choiceLabel(roster)
            } else {
                name
            }
        }
        is Text -> value
    }
}

data class PathMetadataField(
    val key: String,
    val label: String,
    val value: PathMetadataValue,
    val isReadOnly: Boolean,
    val source: PathMetadataSource,
) {
    val id: String
        get() = "${source.idPrefix}-$key"
}

/**
 * Push-based per-path metadata store. Each subsystem (Loro, Presence, Plugins, Frontmatter)
 * pushes only its own slice for changed paths without triggering re-reads of other sources.
 */
data class PathMetadataStore(
    private val slicesByPath: Map<String, Map<PathMetadataSource, List<PathMetadataField>>> = emptyMap(),
) {
    fun update(
        path: String,
        source: PathMetadataSource,
        fields: List<PathMetadataField>,
    ): PathMetadataStore {
        val next = slicesByPath.toMutableMap()
        if (fields.isEmpty()) {
            val existing = next[path]?.toMutableMap() ?: return this
            existing.remove(source)
            if (existing.isEmpty()) {
                next.remove(path)
            } else {
                next[path] = existing
            }
        } else {
            val existing = next[path]?.toMutableMap() ?: LinkedHashMap()
            existing[source] = fields
            next[path] = existing
        }
        return PathMetadataStore(next)
    }

    fun replaceSource(
        source: PathMetadataSource,
        byPath: Map<String, List<PathMetadataField>>,
    ): PathMetadataStore {
        val next = LinkedHashMap<String, MutableMap<PathMetadataSource, List<PathMetadataField>>>(
            slicesByPath.size + byPath.size
        )
        for ((path, sources) in slicesByPath) {
            val copy = sources.toMutableMap()
            if (path !in byPath) {
                copy.remove(source)
            }
            if (copy.isNotEmpty()) {
                next[path] = copy
            }
        }
        for ((path, fields) in byPath) {
            if (fields.isEmpty()) {
                val existing = next[path] ?: continue
                existing.remove(source)
                if (existing.isEmpty()) {
                    next.remove(path)
                }
            } else {
                val existing = next.getOrPut(path) { LinkedHashMap() }
                existing[source] = fields
            }
        }
        return PathMetadataStore(next)
    }

    fun removePath(path: String): PathMetadataStore {
        if (path !in slicesByPath) return this
        return PathMetadataStore(slicesByPath - path)
    }

    /**
     * Returns merged metadata fields for [path] ordered by source precedence, deduplicated by key
     * so higher-precedence sources (e.g. Loro) always win over lower-precedence ones.
     */
    fun fields(path: String): List<PathMetadataField> {
        val bySource = slicesByPath[path] ?: return emptyList()
        if (bySource.isEmpty()) return emptyList()
        val seenKeys = HashSet<String>()
        val result = ArrayList<PathMetadataField>()
        for (source in bySource.keys.sorted()) {
            val sourceFields = bySource[source] ?: continue
            for (field in sourceFields) {
                val normalizedKey = field.key.trim().lowercase(Locale.ROOT)
                if (seenKeys.add(normalizedKey)) {
                    result.add(field)
                }
            }
        }
        return result
    }

    fun computedProperties(path: String): Map<String, String> =
        fields(path).filter { it.source != PathMetadataSource.Frontmatter }.mapNotNull { field ->
            val value = when (val value = field.value) {
                is PathMetadataValue.Date -> DateTimeFormatter.ISO_OFFSET_DATE_TIME.format(
                    Instant.ofEpochMilli(value.epochMs).truncatedTo(java.time.temporal.ChronoUnit.SECONDS)
                        .atOffset(java.time.ZoneOffset.UTC),
                )
                is PathMetadataValue.Person -> value.id?.let { "household-member:$it" }
                is PathMetadataValue.Text -> value.value
            } ?: return@mapNotNull null
            PropertySchema.indexKey(field.key) to value
        }.toMap()

    fun readOnlyFields(path: String): List<PathMetadataField> =
        fields(path).filter { it.isReadOnly }

    companion object {
        fun loroFields(
            createdAtMs: Long?,
            createdById: String?,
            createdByName: String?,
            updatedAtMs: Long?,
            updatedById: String?,
            updatedByName: String?,
        ): List<PathMetadataField> {
            val fields = ArrayList<PathMetadataField>(4)
            if (createdAtMs != null && createdAtMs > 0L) {
                fields.add(
                    PathMetadataField(
                        key = "created_at",
                        label = "Created",
                        value = PathMetadataValue.Date(createdAtMs),
                        isReadOnly = true,
                        source = PathMetadataSource.Loro,
                    )
                )
            }
            val trimmedCreatedBy = createdByName?.trim()
            if (!trimmedCreatedBy.isNullOrEmpty()) {
                fields.add(
                    PathMetadataField(
                        key = "created_by",
                        label = "Created by",
                        value = PathMetadataValue.Person(id = createdById, name = trimmedCreatedBy),
                        isReadOnly = true,
                        source = PathMetadataSource.Loro,
                    )
                )
            }
            if (updatedAtMs != null && updatedAtMs > 0L) {
                fields.add(
                    PathMetadataField(
                        key = "updated_at",
                        label = "Updated",
                        value = PathMetadataValue.Date(updatedAtMs),
                        isReadOnly = true,
                        source = PathMetadataSource.Loro,
                    )
                )
            }
            val trimmedUpdatedBy = updatedByName?.trim()
            if (!trimmedUpdatedBy.isNullOrEmpty()) {
                fields.add(
                    PathMetadataField(
                        key = "updated_by",
                        label = "Updated by",
                        value = PathMetadataValue.Person(id = updatedById, name = trimmedUpdatedBy),
                        isReadOnly = true,
                        source = PathMetadataSource.Loro,
                    )
                )
            }
            return fields
        }
    }
}

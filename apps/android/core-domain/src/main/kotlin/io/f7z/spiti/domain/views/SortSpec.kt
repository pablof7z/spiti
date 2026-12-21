package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.PropertySchema
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonEncoder
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.util.Locale

/**
 * Standalone, serializable ordering primitive matching iOS `SortSpec`.
 * A string or array defines the ordering. An object with `by` and `limit`
 * bounds the sorted result.
 */
enum class SortDirection(val rawValue: String) {
    ASCENDING("asc"),
    DESCENDING("desc");

    val label: String get() = if (this == ASCENDING) "Ascending" else "Descending"

    val toggled: SortDirection
        get() = if (this == ASCENDING) DESCENDING else ASCENDING
}

sealed class SortKey {
    data object Title : SortKey()
    data object CreatedAt : SortKey()
    data object UpdatedAt : SortKey()
    data object LastPresence : SortKey()
    data object MatchingCount : SortKey()
    data class Property(val key: String) : SortKey()

    val label: String
        get() = when (this) {
            Title -> "Name"
            CreatedAt -> "Created Date"
            UpdatedAt -> "Updated Date"
            LastPresence -> "Last Presence"
            MatchingCount -> "Item Count"
            is Property -> key
        }

    val defaultDirection: SortDirection
        get() = when (this) {
            Title -> SortDirection.ASCENDING
            else -> SortDirection.DESCENDING
        }

    val wireKey: String
        get() = when (this) {
            Title -> "title"
            CreatedAt -> "createdAt"
            UpdatedAt -> "updatedAt"
            LastPresence -> "lastPresence"
            MatchingCount -> "matchingCount"
            is Property -> "property:${canonicalPropertyKey(key)}"
        }

    companion object {
        fun canonicalPropertyKey(raw: String): String =
            PropertySchema.normalizeKey(raw)

        fun parseWireKey(raw: String, strict: Boolean = false): SortKey? {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return null
            if (trimmed == "due") return Property("due")
            val lower = trimmed.lowercase(Locale.ROOT)
            if (lower.startsWith("property:")) {
                val prop = trimmed.drop("property:".length).trim()
                if (prop.isEmpty()) return null
                return Property(canonicalPropertyKey(prop))
            }
            if (strict) {
                return when (trimmed) {
                    "title" -> Title
                    "createdAt" -> CreatedAt
                    "updatedAt" -> UpdatedAt
                    "lastPresence" -> LastPresence
                    "matchingCount" -> MatchingCount
                    else -> null
                }
            }
            return when (lower) {
                "alphabetical", "title", "name" -> Title
                "created_at", "createdat", "created" -> CreatedAt
                "updated_at", "updatedat", "updated", "modified", "changed" -> UpdatedAt
                "last_presence", "lastpresence", "presence_at" -> LastPresence
                "matching_count", "matchingcount" -> MatchingCount
                else -> null
            }
        }
    }
}

data class SortClause(
    val key: SortKey,
    val direction: SortDirection
) {
    val wireToken: String
        get() = (if (direction == SortDirection.DESCENDING) "-" else "") + key.wireKey

    companion object {
        fun parse(wireToken: String, strict: Boolean = false): SortClause? {
            val trimmed = wireToken.trim()
            if (trimmed.isEmpty()) return null
            val descending = trimmed.startsWith("-")
            val keyPart = if (descending) trimmed.drop(1) else trimmed
            val parsedKey = SortKey.parseWireKey(keyPart, strict = strict) ?: return null
            return SortClause(parsedKey, if (descending) SortDirection.DESCENDING else SortDirection.ASCENDING)
        }
    }
}

@Serializable(with = SortSpecSerializer::class)
data class SortSpec(
    val clauses: List<SortClause>,
    val limit: Long? = null,
) {
    init {
        require(clauses.isNotEmpty()) { "SortSpec must contain at least one clause." }
        validatedLimit(limit)
    }

    constructor(key: SortKey, direction: SortDirection) : this(listOf(SortClause(key, direction)))

    val primary: SortClause get() = clauses.first()

    fun withPrimary(key: SortKey): SortSpec {
        val direction = if (primary.key == key) primary.direction.toggled else key.defaultDirection
        return copy(clauses = listOf(SortClause(key, direction)) + clauses.drop(1).filterNot { it.key == key })
    }

    fun toJsonElement(): JsonElement {
        val ordering = if (clauses.size == 1) {
            JsonPrimitive(clauses.first().wireToken)
        } else {
            JsonArray(clauses.map { JsonPrimitive(it.wireToken) })
        }
        return limit?.let { JsonObject(mapOf("by" to ordering, "limit" to JsonPrimitive(it))) } ?: ordering
    }

    companion object {
        internal fun validatedLimit(limit: Long?): Long? {
            require(limit == null || limit > 0) { "Sort limit must be greater than zero." }
            return limit
        }

        val DEFAULT_TITLE = SortSpec(SortKey.Title, SortDirection.ASCENDING)
        val DEFAULT_FOLDER = DEFAULT_TITLE
        val DEFAULT_RECENT = SortSpec(SortKey.UpdatedAt, SortDirection.DESCENDING)
        val TODO_OLDEST_FIRST = SortSpec(SortKey.UpdatedAt, SortDirection.ASCENDING)
        val TODO_DUE = SortSpec(listOf(SortClause(SortKey.Property("due"), SortDirection.ASCENDING)) + DEFAULT_RECENT.clauses)
        val TODO_MOST_ITEMS = SortSpec(
            listOf(SortClause(SortKey.MatchingCount, SortDirection.DESCENDING)) + DEFAULT_RECENT.clauses
        )
        val STANDARD_KEYS = listOf(SortKey.UpdatedAt, SortKey.CreatedAt, SortKey.Title, SortKey.MatchingCount)
        val TODO_PRESETS = listOf(
            DEFAULT_RECENT to "Most Recent",
            TODO_OLDEST_FIRST to "Oldest First",
            TODO_DUE to "Due Date",
            DEFAULT_TITLE to "Page Name",
            TODO_MOST_ITEMS to "Most Todos",
        )

        private fun decodeClauses(wire: JsonElement?, strict: Boolean): List<SortClause>? = when (wire) {
            is JsonPrimitive -> wire.takeIf { it.isString }
                ?.let { SortClause.parse(it.content, strict = strict) }?.let(::listOf)
            is JsonArray -> {
                val parsed = wire.mapNotNull { elem ->
                    (elem as? JsonPrimitive)?.takeIf { it.isString }?.let { SortClause.parse(it.content, strict = strict) }
                }
                parsed.takeIf { it.size == wire.size && it.isNotEmpty() }
            }
            else -> null
        }

        fun decode(wire: JsonElement, strict: Boolean = false): SortSpec? {
            if (wire !is JsonObject) return decodeClauses(wire, strict)?.let { SortSpec(it) }
            if ("by" in wire) {
                val clauses = decodeClauses(wire["by"], strict) ?: return null
                val encodedLimit = wire["limit"]
                val limit = if (encodedLimit != null && encodedLimit != JsonNull) {
                    val number = (encodedLimit as? JsonPrimitive)?.takeUnless { it.isString }
                        ?.content?.toBigDecimalOrNull() ?: return null
                    runCatching { number.longValueExact() }.getOrNull()?.takeIf { it > 0 } ?: return null
                } else null
                return SortSpec(clauses, limit)
            }
            val key = (wire["field"] as? JsonPrimitive)?.takeIf { it.isString }
                ?.content?.let { SortKey.parseWireKey(it, strict = strict) }
            val direction = when ((wire["direction"] as? JsonPrimitive)?.content) {
                "ascending", "asc" -> SortDirection.ASCENDING
                "descending", "desc" -> SortDirection.DESCENDING
                else -> null
            }
            return if (key != null && direction != null) SortSpec(key, direction) else null
        }

        fun decodeStrict(wire: JsonElement): SortSpec =
            decode(wire, strict = true)
                ?: throw SerializationException("Unknown sort: $wire")
    }
}

object SortSpecSerializer : KSerializer<SortSpec> {
    override val descriptor: SerialDescriptor = JsonElement.serializer().descriptor

    override fun deserialize(decoder: Decoder): SortSpec =
        SortSpec.decodeStrict((decoder as JsonDecoder).decodeJsonElement())

    override fun serialize(encoder: Encoder, value: SortSpec) {
        (encoder as JsonEncoder).encodeJsonElement(value.toJsonElement())
    }
}

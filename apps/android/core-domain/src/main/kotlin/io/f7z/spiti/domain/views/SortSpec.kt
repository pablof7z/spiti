package io.f7z.spiti.domain.views

import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive
import java.util.Locale

/**
 * Standalone, serializable ordering primitive matching iOS `SortSpec`.
 * Supports single-clause strings (`"-updatedAt"`, `"-property:priority"`) and
 * compound lexicographic clause arrays (`["-property:mosaico:unanswered-questions", "-updatedAt"]`).
 */
enum class SortDirection(val rawValue: String) {
    ASCENDING("asc"),
    DESCENDING("desc");

    val toggled: SortDirection
        get() = if (this == ASCENDING) DESCENDING else ASCENDING
}

sealed class SortKey {
    data object Title : SortKey()
    data object CreatedAt : SortKey()
    data object UpdatedAt : SortKey()
    data object Due : SortKey()
    data object LastPresence : SortKey()
    data object MatchingCount : SortKey()
    data class Property(val key: String) : SortKey()

    val wireKey: String
        get() = when (this) {
            Title -> "title"
            CreatedAt -> "createdAt"
            UpdatedAt -> "updatedAt"
            Due -> "due"
            LastPresence -> "lastPresence"
            MatchingCount -> "matchingCount"
            is Property -> "property:${canonicalPropertyKey(key)}"
        }

    companion object {
        fun canonicalPropertyKey(raw: String): String =
            raw.trim().lowercase(Locale.ROOT)

        fun parseWireKey(raw: String, strict: Boolean = false): SortKey? {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return null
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
                    "due" -> Due
                    "lastPresence" -> LastPresence
                    "matchingCount" -> MatchingCount
                    else -> null
                }
            }
            return when (lower) {
                "alphabetical", "title", "name" -> Title
                "created_at", "createdat", "created" -> CreatedAt
                "updated_at", "updatedat", "updated", "modified", "changed" -> UpdatedAt
                "due" -> Due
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

data class SortSpec(
    val clauses: List<SortClause>
) {
    init {
        require(clauses.isNotEmpty()) { "SortSpec must contain at least one clause." }
    }

    val primary: SortClause get() = clauses.first()

    fun toJsonElement(): JsonElement =
        if (clauses.size == 1) {
            JsonPrimitive(clauses.first().wireToken)
        } else {
            JsonArray(clauses.map { JsonPrimitive(it.wireToken) })
        }

    companion object {
        val DEFAULT_FOLDER = SortSpec(listOf(SortClause(SortKey.Title, SortDirection.ASCENDING)))
        val DEFAULT_RECENT = SortSpec(listOf(SortClause(SortKey.UpdatedAt, SortDirection.DESCENDING)))

        fun decode(wire: JsonElement, strict: Boolean = false): SortSpec? = when (wire) {
            is JsonPrimitive -> {
                if (!wire.isString) null
                else SortClause.parse(wire.content, strict = strict)?.let { SortSpec(listOf(it)) }
            }
            is JsonArray -> {
                val parsed = wire.mapNotNull { elem ->
                    (elem as? JsonPrimitive)?.takeIf { it.isString }?.let { SortClause.parse(it.content, strict = strict) }
                }
                if (parsed.size == wire.size && parsed.isNotEmpty()) SortSpec(parsed) else null
            }
            else -> null
        }

        fun decodeStrict(wire: JsonElement): SortSpec =
            decode(wire, strict = true)
                ?: throw SerializationException("Unknown sort: $wire")
    }
}

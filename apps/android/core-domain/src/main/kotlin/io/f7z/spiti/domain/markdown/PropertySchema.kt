package io.f7z.spiti.domain.markdown

import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.UUID

/**
 * Canonical frontmatter property types, mirrored 1-to-1 from Rust
 * `crates/notes-peer/src/property_schema.rs` (`FfiPropertyType`).
 */
enum class PropertyType(val wireName: String, val displayName: String) {
    STRING("string", "Text"),
    NUMBER("number", "Number"),
    BOOLEAN("boolean", "Checkbox"),
    DATE("date", "Date"),
    DATETIME("datetime", "Date & Time"),
    DATE_RANGE("date-range", "Date Range"),
    ENTITY_MEMBER("entity:member", "Person"),
    PATH("path", "Path");

    companion object {
        fun fromWireName(raw: String): PropertyType? = when (raw.trim().lowercase(Locale.ROOT)) {
            "string" -> STRING
            "number" -> NUMBER
            "boolean" -> BOOLEAN
            "date" -> DATE
            "datetime" -> DATETIME
            "date-range" -> DATE_RANGE
            "entity:member" -> ENTITY_MEMBER
            "path" -> PATH
            else -> null
        }
    }
}

sealed interface ParsedPropertyValue {
    data class Text(val value: String) : ParsedPropertyValue
    data class Number(val value: Double) : ParsedPropertyValue
    data class Bool(val value: Boolean) : ParsedPropertyValue
    data class DateValue(val isoDate: String, val date: LocalDate) : ParsedPropertyValue
    data class DateTimeValue(val isoDatetime: String, val epochMs: Long, val hasOffset: Boolean) : ParsedPropertyValue
    data class DateRangeValue(
        val startMs: Long,
        val endMs: Long,
        val hasTime: Boolean,
        val formatted: String
    ) : ParsedPropertyValue
    data class EntityMember(val memberId: String?, val fallbackName: String?, val raw: String) : ParsedPropertyValue
    data class PathValue(val logicalPath: String) : ParsedPropertyValue
    data class Mismatch(val raw: String, val expected: PropertyType) : ParsedPropertyValue

    val isMismatch: Boolean get() = this is Mismatch
}

/**
 * Group-scoped frontmatter property type registry loaded from CRDT room `property_schema`.
 */
data class PropertyRegistry(
    val typesByNormalizedKey: Map<String, PropertyType> = emptyMap()
) {
    fun explicitType(key: String): PropertyType? =
        typesByNormalizedKey[PropertySchema.canonicalPropertyKey(key)]

    fun resolvedType(key: String, sampleRawValue: String?): PropertyType {
        explicitType(key)?.let { return it }
        if (!sampleRawValue.isNullOrBlank()) {
            return PropertySchema.inferType(sampleRawValue)
        }
        return PropertyType.STRING
    }

    val allRegisteredKeys: List<String>
        get() = typesByNormalizedKey.keys.sorted()

    companion object {
        val EMPTY = PropertyRegistry()

        fun fromWireMap(wireMap: Map<String, String>): PropertyRegistry {
            val resolved = LinkedHashMap<String, PropertyType>(wireMap.size)
            for ((key, rawType) in wireMap) {
                val normalized = PropertySchema.canonicalPropertyKey(key)
                if (normalized.isEmpty()) continue
                val type = PropertyType.fromWireName(rawType) ?: continue
                resolved[normalized] = type
            }
            return PropertyRegistry(resolved)
        }
    }
}

object PropertySchema {
    private val HISTORY_KEYS = setOf("created at", "created by", "updated at", "updated by")
    private val SYSTEM_KEYS = HISTORY_KEYS + setOf("icon", "pinned", "archived", "views")

    private val MEMBER_MARKDOWN_REGEX = Regex(
        """^\[\s*@?([^\]]*)\s*\]\(\s*(?:household-member|member):([0-9a-fA-F-]{36}|npub1[0-9a-z]{58})\s*\)$"""
    )
    private val MEMBER_PREFIX_REGEX = Regex(
        """^(?:household-member|member):([0-9a-fA-F-]{36}|npub1[0-9a-z]{58})$""",
        RegexOption.IGNORE_CASE
    )
    private val ISO_DATE_REGEX = Regex("""^\d{4}-\d{2}-\d{2}$""")
    private val ISO_DATETIME_REGEX = Regex("""^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d{1,9})?)?(?:Z|[+-]\d{2}:\d{2})?$""")

    fun canonicalPropertyKey(key: String): String {
        fun Char.isKeySpace() = isWhitespace() || this == '\uFEFF' || this == '\u0085'
        val normalized = java.text.Normalizer.normalize(key.trim { it.isKeySpace() }, java.text.Normalizer.Form.NFC)
        val collapsed = buildString(normalized.length) {
            for (character in normalized) {
                if (!character.isKeySpace()) append(character)
                else if (isNotEmpty() && last() != ' ') append(' ')
            }
        }.lowercase(Locale.ROOT)
        return when (collapsed) {
            "created at", "created-at" -> "created_at"
            "created by", "created-by" -> "created_by"
            "updated at", "updated-at" -> "updated_at"
            "updated by", "updated-by" -> "updated_by"
            else -> collapsed
        }
    }

    fun normalizeKey(key: String): String {
        val trimmed = key.trim().lowercase(Locale.ROOT)
        val out = StringBuilder(trimmed.length)
        var lastWasSpace = false
        for (ch in trimmed) {
            if (ch == '_' || ch == '-' || ch.isWhitespace()) {
                if (out.isNotEmpty() && !lastWasSpace) {
                    out.append(' ')
                    lastWasSpace = true
                }
            } else {
                out.append(ch)
                lastWasSpace = false
            }
        }
        return out.toString().trim()
    }

    fun isPluginComputedKey(key: String): Boolean {
        val trimmed = key.trim()
        val colon = trimmed.indexOf(':')
        return colon > 0 && colon < trimmed.length - 1
    }

    fun indexKey(rawKey: String): String = when (val key = normalizeKey(rawKey)) {
        "created at" -> "created_at"
        "date range" -> "date-range"
        else -> key
    }

    fun valueFromFields(key: String, frontmatter: Map<String, String>, computed: () -> Map<String, String>): String? {
        val canonical = indexKey(key)
        val rawKey = key.trim().lowercase(Locale.ROOT)
        fun find(fields: Map<String, String>) = fields[canonical] ?: fields[rawKey]
            ?: fields.entries.firstOrNull { indexKey(it.key) == canonical }?.value
        return find(computed())
            ?: if (isPluginComputedKey(key) || normalizeKey(key) in HISTORY_KEYS) null else find(frontmatter)
    }

    fun isSystemKey(key: String): Boolean {
        if (isPluginComputedKey(key)) return true
        val norm = normalizeKey(key)
        return norm in SYSTEM_KEYS || key.trim().lowercase(Locale.ROOT) in SYSTEM_KEYS
    }

    fun inferType(rawValue: String): PropertyType {
        val trimmed = rawValue.trim()
        if (trimmed.isEmpty()) return PropertyType.STRING
        val lower = trimmed.lowercase(Locale.ROOT)
        if (lower == "true" || lower == "false") return PropertyType.BOOLEAN
        if (MEMBER_MARKDOWN_REGEX.matches(trimmed) || MEMBER_PREFIX_REGEX.matches(trimmed)) {
            return PropertyType.ENTITY_MEMBER
        }
        if (ISO_DATE_REGEX.matches(trimmed) && runCatching { LocalDate.parse(trimmed) }.isSuccess) {
            return PropertyType.DATE
        }
        if (ISO_DATETIME_REGEX.matches(trimmed)) {
            return PropertyType.DATETIME
        }
        if (trimmed.contains(" to ") || trimmed.contains("..") || trimmed.contains(" / ")) {
            if (parseDateRangeBounds(trimmed) != null) {
                return PropertyType.DATE_RANGE
            }
        }
        if (trimmed.startsWith("/") && trimmed.length > 1 && !trimmed.contains('\n')) {
            return PropertyType.PATH
        }
        if (trimmed.toDoubleOrNull() != null && !trimmed.startsWith("+") && !trimmed.contains(' ')) {
            return PropertyType.NUMBER
        }
        return PropertyType.STRING
    }

    private fun canonicalMemberIdentity(raw: String): String? {
        val normalized = raw.lowercase(Locale.ROOT)
        if (normalized.length == 63 && normalized.startsWith("npub1") &&
            normalized.drop(5).all { it in "qpzry9x8gf2tvdw0s3jn54khce6mua7l" }
        ) return normalized
        return runCatching { UUID.fromString(raw).toString() }.getOrNull()
    }

    fun parseValue(
        rawValue: String,
        type: PropertyType,
        zoneId: ZoneId = ZoneId.systemDefault()
    ): ParsedPropertyValue {
        val trimmed = rawValue.trim()
        return when (type) {
            PropertyType.STRING -> ParsedPropertyValue.Text(rawValue)
            PropertyType.NUMBER -> {
                val n = trimmed.toDoubleOrNull()
                if (n != null && n.isFinite()) ParsedPropertyValue.Number(n)
                else ParsedPropertyValue.Mismatch(rawValue, type)
            }
            PropertyType.BOOLEAN -> when (trimmed.lowercase(Locale.ROOT)) {
                "true", "yes" -> ParsedPropertyValue.Bool(true)
                "false", "no" -> ParsedPropertyValue.Bool(false)
                else -> ParsedPropertyValue.Mismatch(rawValue, type)
            }
            PropertyType.DATE -> {
                val parsed = runCatching { LocalDate.parse(trimmed) }.getOrNull()
                if (parsed != null && ISO_DATE_REGEX.matches(trimmed)) {
                    ParsedPropertyValue.DateValue(trimmed, parsed)
                } else {
                    ParsedPropertyValue.Mismatch(rawValue, type)
                }
            }
            PropertyType.DATETIME -> {
                val offsetParsed = runCatching { OffsetDateTime.parse(trimmed) }.getOrNull()
                if (offsetParsed != null) {
                    ParsedPropertyValue.DateTimeValue(
                        trimmed,
                        offsetParsed.toInstant().toEpochMilli(),
                        hasOffset = true
                    )
                } else {
                    val normalized = trimmed.replace(' ', 'T')
                    val localParsed = runCatching { LocalDateTime.parse(normalized) }.getOrNull()
                    if (localParsed != null) {
                        val ms = localParsed.atZone(zoneId).toInstant().toEpochMilli()
                        ParsedPropertyValue.DateTimeValue(trimmed, ms, hasOffset = false)
                    } else {
                        ParsedPropertyValue.Mismatch(rawValue, type)
                    }
                }
            }
            PropertyType.DATE_RANGE -> {
                val bounds = parseDateRangeBounds(trimmed, zoneId)
                if (bounds != null) bounds else ParsedPropertyValue.Mismatch(rawValue, type)
            }
            PropertyType.ENTITY_MEMBER -> {
                val md = MEMBER_MARKDOWN_REGEX.matchEntire(trimmed)
                if (md != null) {
                    val label = md.groupValues[1].trim().ifEmpty { null }
                    val uuid = canonicalMemberIdentity(md.groupValues[2])
                    return ParsedPropertyValue.EntityMember(uuid, label, rawValue)
                }
                val prefix = MEMBER_PREFIX_REGEX.matchEntire(trimmed)
                if (prefix != null) {
                    val uuid = canonicalMemberIdentity(prefix.groupValues[1])
                    return ParsedPropertyValue.EntityMember(uuid, null, rawValue)
                }
                val plainUuid = canonicalMemberIdentity(trimmed)
                if (plainUuid != null) {
                    return ParsedPropertyValue.EntityMember(plainUuid, null, rawValue)
                }
                if (trimmed.isNotEmpty()) {
                    ParsedPropertyValue.EntityMember(null, trimmed, rawValue)
                } else {
                    ParsedPropertyValue.Mismatch(rawValue, type)
                }
            }
            PropertyType.PATH -> {
                if (trimmed.isNotEmpty() && !trimmed.contains('\n')) {
                    val logical = if (trimmed.startsWith("/")) trimmed else "/$trimmed"
                    ParsedPropertyValue.PathValue(logical)
                } else {
                    ParsedPropertyValue.Mismatch(rawValue, type)
                }
            }
        }
    }

    private fun parseDateRangeBounds(
        raw: String,
        zoneId: ZoneId = ZoneId.systemDefault()
    ): ParsedPropertyValue.DateRangeValue? {
        val cleaned = raw.trim().removePrefix("[").removeSuffix("]").trim()
        val parts = when {
            cleaned.contains(" to ") -> cleaned.split(" to ", limit = 2)
            cleaned.contains("..") -> cleaned.split("..", limit = 2)
            cleaned.contains("/") -> cleaned.split("/", limit = 2)
            cleaned.contains(",") -> cleaned.split(",", limit = 2)
            else -> return null
        }.map { it.trim().trim('"', '\'') }
        if (parts.size != 2) return null

        val startDate = runCatching { LocalDate.parse(parts[0]) }.getOrNull()
        val endDate = runCatching { LocalDate.parse(parts[1]) }.getOrNull()
        if (startDate != null && endDate != null && !endDate.isBefore(startDate)) {
            val startMs = startDate.atStartOfDay(zoneId).toInstant().toEpochMilli()
            val endMs = endDate.atStartOfDay(zoneId).toInstant().toEpochMilli()
            return ParsedPropertyValue.DateRangeValue(startMs, endMs, hasTime = false, formatted = "${parts[0]} to ${parts[1]}")
        }
        val startDt = runCatching { LocalDateTime.parse(parts[0].replace(' ', 'T')) }.getOrNull()
        val endDt = runCatching { LocalDateTime.parse(parts[1].replace(' ', 'T')) }.getOrNull()
        if (startDt != null && endDt != null && !endDt.isBefore(startDt)) {
            val startMs = startDt.atZone(zoneId).toInstant().toEpochMilli()
            val endMs = endDt.atZone(zoneId).toInstant().toEpochMilli()
            return ParsedPropertyValue.DateRangeValue(startMs, endMs, hasTime = true, formatted = "${parts[0]} to ${parts[1]}")
        }
        return null
    }
}

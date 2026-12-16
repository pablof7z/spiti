package io.f7z.spiti.domain.markdown

import java.text.DateFormat
import java.text.Normalizer
import java.time.DateTimeException
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeFormatterBuilder
import java.time.temporal.ChronoUnit
import java.util.Locale
import java.util.regex.Pattern

private val UUID_PATTERN: Pattern = Pattern.compile(
    "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"
)

internal fun normalizeUuidOrNull(raw: String?): String? {
    val trimmed = raw?.trim() ?: return null
    if (!UUID_PATTERN.matcher(trimmed).matches()) return null
    return trimmed.lowercase(Locale.ROOT)
}

internal fun isKeycapBase(cp: Int): Boolean =
    cp in '0'.code..'9'.code || cp == '#'.code || cp == '*'.code

internal fun isEmojiPresentationCodePoint(cp: Int): Boolean =
    cp in 0x1F300..0x1FAFF ||
        cp in 0x1F1E6..0x1F1FF ||
        cp == 0x1F004 ||
        cp == 0x1F0CF ||
        cp == 0x1F18E ||
        cp in 0x1F191..0x1F19A ||
        cp in 0x1F201..0x1F251 ||
        cp in 0x231A..0x231B ||
        cp in 0x23E9..0x23EC ||
        cp == 0x23F0 ||
        cp == 0x23F3 ||
        cp in 0x25FD..0x25FE ||
        cp in 0x2614..0x2615 ||
        cp in 0x2648..0x2653 ||
        cp in setOf(
            0x267F, 0x2693, 0x26A1, 0x26AA, 0x26AB, 0x26BD, 0x26BE,
            0x26C4, 0x26C5, 0x26CE, 0x26D4, 0x26EA, 0x26F2, 0x26F3,
            0x26F5, 0x26FA, 0x26FD, 0x2705, 0x270A, 0x270B, 0x2728,
            0x274C, 0x274E, 0x2757, 0x27B0, 0x27BF, 0x2B1B, 0x2B1C,
            0x2B50, 0x2B55,
        ) ||
        cp in 0x2753..0x2755 ||
        cp in 0x2795..0x2797

internal fun isEmojiLikeCodePoint(cp: Int): Boolean =
    isEmojiPresentationCodePoint(cp) ||
        cp == 0x00A9 ||
        cp == 0x00AE ||
        cp == 0x203C ||
        cp == 0x2049 ||
        cp == 0x2122 ||
        cp == 0x2139 ||
        cp in 0x2194..0x2199 ||
        cp in 0x21A9..0x21AA ||
        cp == 0x2328 ||
        cp == 0x23CF ||
        cp in 0x23ED..0x23EF ||
        cp in 0x23F1..0x23F2 ||
        cp in 0x23F8..0x23FA ||
        cp == 0x24C2 ||
        cp in 0x25AA..0x25AB ||
        cp == 0x25B6 ||
        cp == 0x25C0 ||
        cp in 0x25FB..0x25FC ||
        cp in 0x2600..0x26FF ||
        cp in 0x2700..0x27BF ||
        cp in 0x2934..0x2935 ||
        cp in 0x2B05..0x2B07 ||
        cp == 0x3030 ||
        cp == 0x303D ||
        cp == 0x3297 ||
        cp == 0x3299

data class RosterMember(
    val id: String,
    val name: String,
    val detail: String? = null,
    val active: Boolean = true,
    val hidden: Boolean = false,
) {
    val reference: String get() = MemberReference.format(id = id, name = name)

    fun reference(roster: RosterLookup): String =
        MemberReference.format(id = id, name = choiceLabel(roster))

    fun choiceLabel(roster: RosterLookup): String {
        val matching = roster.members.filter { it.name.equals(name, ignoreCase = true) }
        if (matching.size <= 1) return name
        if (!detail.isNullOrEmpty() && matching.count { it.detail == detail } == 1) {
            return "$name ($detail)"
        }
        val normalizedId = normalizeUuidOrNull(id) ?: id.lowercase(Locale.ROOT)
        val suffix = normalizedId.takeLast(8)
        val uniqueSuffix = matching.count {
            (normalizeUuidOrNull(it.id) ?: it.id.lowercase(Locale.ROOT)).endsWith(suffix)
        } == 1
        val label = if (uniqueSuffix) suffix else normalizedId
        return "$name ($label)"
    }
}

data class RosterLookup(
    val currentMemberId: String? = null,
    val members: List<RosterMember> = emptyList(),
) {
    val normalizedCurrentMemberId: String? = normalizeUuidOrNull(currentMemberId)

    val choices: List<RosterMember>
        get() = members
            .filter { it.active && !it.hidden }
            .sortedWith(
                compareBy<RosterMember> { it.name.lowercase(Locale.ROOT) }
                    .thenBy { normalizeUuidOrNull(it.id) ?: it.id.lowercase(Locale.ROOT) }
            )

    val currentMember: RosterMember?
        get() {
            val targetId = normalizedCurrentMemberId ?: return null
            return members.firstOrNull { normalizeUuidOrNull(it.id) == targetId && it.active }
        }

    fun member(reference: String): RosterMember? {
        val id = MemberReference.id(reference) ?: return null
        return memberById(id)
    }

    fun memberById(id: String): RosterMember? {
        val target = normalizeUuidOrNull(id) ?: return null
        return members.firstOrNull { normalizeUuidOrNull(it.id) == target }
    }
}

object MemberReference {
    private const val MARKER = "](household-member:"
    private val MENTION_PATTERN: Pattern = Pattern.compile(
        """\[@([^\[\]\r\n]+)\]\(household-member:([0-9a-fA-F-]{36})\)"""
    )

    fun parseUuid(raw: String?): String? = normalizeUuidOrNull(raw)

    fun extractMentions(text: String): List<Pair<String, String>> {
        if (!text.contains("household-member:")) return emptyList()
        val matcher = MENTION_PATTERN.matcher(text)
        val out = mutableListOf<Pair<String, String>>()
        while (matcher.find()) {
            val name = matcher.group(1) ?: continue
            val id = normalizeUuidOrNull(matcher.group(2)) ?: continue
            out.add(id to name)
        }
        return out
    }

    fun format(id: String, name: String): String {
        val normalizedId = normalizeUuidOrNull(id) ?: id.trim().lowercase(Locale.ROOT)
        val label = name
            .replace("[", "\uFF3B")
            .replace("]", "\uFF3D")
            .replace(Regex("\r\n|[\r\n\u0085\u2028\u2029]"), " ")
        return "[@$label](household-member:$normalizedId)"
    }

    fun id(reference: String): String? {
        if (!reference.startsWith("[@") || !reference.endsWith(")")) return null
        val sep = reference.lastIndexOf(MARKER)
        if (sep < 0) return null
        val rawId = reference.substring(sep + MARKER.length, reference.length - 1)
        return normalizeUuidOrNull(rawId)
    }

    fun fallbackName(reference: String): String {
        if (id(reference) == null) return reference
        val sep = reference.lastIndexOf(MARKER)
        if (sep < 2) return reference
        return reference.substring(2, sep)
    }
}

data class WorkspaceDateRange(
    val startDate: LocalDate,
    val startTime: LocalTime? = null,
    val endDate: LocalDate? = null,
    val endTime: LocalTime? = null,
    val rawValue: String = formatYaml(startDate, startTime, endDate, endTime),
) {
    val hasTime: Boolean get() = startTime != null || endTime != null
    val effectiveEndDate: LocalDate get() = endDate ?: startDate

    val startDateTime: LocalDateTime
        get() = LocalDateTime.of(startDate, startTime ?: LocalTime.MIDNIGHT)

    val endDateTime: LocalDateTime
        get() = LocalDateTime.of(
            effectiveEndDate,
            endTime ?: if (hasTime) LocalTime.of(23, 59) else LocalTime.MIDNIGHT,
        )

    fun toStartInstant(zoneId: ZoneId = ZoneId.systemDefault()): Instant =
        startDateTime.atZone(zoneId).toInstant()

    fun toEndInstant(zoneId: ZoneId = ZoneId.systemDefault()): Instant =
        endDateTime.atZone(zoneId).toInstant()

    fun formattedYaml(): String = formatYaml(startDate, startTime, endDate, endTime)

    private data class ParsedEndpoint(
        val date: LocalDate,
        val time: LocalTime?,
    ) {
        val hasTime: Boolean get() = time != null
    }

    companion object {
        private val WORD_TO_REGEX = Regex("""\s+to\s+""", RegexOption.IGNORE_CASE)
        private val DOTS_REGEX = Regex("""\s*\.\.\s*""")
        private val SLASH_REGEX = Regex("""\s*/\s*""")
        private val SPACED_DASH_REGEX = Regex("""\s+[–—-]\s+""")
        private val DATE_TIME_ENDPOINT_REGEX = Regex(
            """^(\d{4}-\d{2}-\d{2})(?:[Tt ](\d{1,2}):(\d{2})(?::(\d{2}))?)?(?:[Zz]|[+-]\d{2}:?\d{2})?$"""
        )
        private val TIME_ONLY_ENDPOINT_REGEX = Regex("""^(\d{1,2}):(\d{2})(?::(\d{2}))?$""")

        fun formatYaml(
            startDate: LocalDate,
            startTime: LocalTime?,
            endDate: LocalDate?,
            endTime: LocalTime?,
        ): String {
            val end = endDate ?: startDate
            val hasTime = startTime != null || endTime != null
            return if (hasTime) {
                val st = startTime ?: LocalTime.MIDNIGHT
                val et = endTime ?: LocalTime.of(23, 59)
                "${NoteDocument.formatISODateTime(startDate, st)} to ${NoteDocument.formatISODateTime(end, et)}"
            } else {
                "${NoteDocument.formatISODate(startDate)} to ${NoteDocument.formatISODate(end)}"
            }
        }

        fun parse(raw: String): WorkspaceDateRange? {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return null
            val unquoted = stripOuterQuotes(trimmed)
            val (lhsRaw, rhsRaw) = splitEndpoints(unquoted) ?: return null
            val lhs = stripOuterQuotes(lhsRaw)
            val rhs = stripOuterQuotes(rhsRaw)

            val startParsed = parseDateTimeEndpoint(lhs, isEnd = false) ?: return null
            val endParsed = parseDateTimeEndpoint(rhs, isEnd = true)
                ?: if (startParsed.hasTime) {
                    parseTimeOnlyEndpoint(rhs, baseDate = startParsed.date)
                } else {
                    null
                }
                ?: return null

            val hasTime = startParsed.hasTime || endParsed.hasTime
            val finalStartTime: LocalTime?
            val finalEndTime: LocalTime?
            if (hasTime) {
                finalStartTime = startParsed.time ?: LocalTime.MIDNIGHT
                finalEndTime = endParsed.time ?: LocalTime.of(23, 59)
            } else {
                finalStartTime = null
                finalEndTime = null
            }

            val startDt = LocalDateTime.of(startParsed.date, finalStartTime ?: LocalTime.MIDNIGHT)
            val endDt = LocalDateTime.of(endParsed.date, finalEndTime ?: LocalTime.MIDNIGHT)
            if (endDt < startDt) return null

            return WorkspaceDateRange(
                startDate = startParsed.date,
                startTime = finalStartTime,
                endDate = endParsed.date,
                endTime = finalEndTime,
                rawValue = unquoted,
            )
        }

        private fun stripOuterQuotes(text: String): String {
            val trimmed = text.trim()
            if (trimmed.length >= 2 &&
                ((trimmed.first() == '"' && trimmed.last() == '"') ||
                    (trimmed.first() == '\'' && trimmed.last() == '\''))
            ) {
                return trimmed.substring(1, trimmed.length - 1).trim()
            }
            return trimmed
        }

        private fun splitEndpoints(text: String): Pair<String, String>? {
            if (text.startsWith("[") && text.endsWith("]")) {
                val inner = text.substring(1, text.length - 1)
                val parts = inner.split(",").map { it.trim() }
                if (parts.size != 2 || parts[0].isEmpty() || parts[1].isEmpty()) return null
                return parts[0] to parts[1]
            }
            for (regex in listOf(WORD_TO_REGEX, DOTS_REGEX, SLASH_REGEX, SPACED_DASH_REGEX)) {
                val matches = regex.findAll(text).toList()
                if (matches.size == 1) {
                    val m = matches.first()
                    val lhs = text.substring(0, m.range.first).trim()
                    val rhs = text.substring(m.range.last + 1).trim()
                    if (lhs.isNotEmpty() && rhs.isNotEmpty()) {
                        return lhs to rhs
                    }
                }
            }
            return null
        }

        private fun parseDateTimeEndpoint(text: String, isEnd: Boolean): ParsedEndpoint? {
            val match = DATE_TIME_ENDPOINT_REGEX.matchEntire(text) ?: return null
            val dateStr = match.groupValues[1]
            val date = NoteDocument.parseISODate(dateStr) ?: return null
            val hourStr = match.groupValues[2]
            val minStr = match.groupValues[3]
            if (hourStr.isEmpty() || minStr.isEmpty()) {
                return ParsedEndpoint(date = date, time = null)
            }
            val hour = hourStr.toIntOrNull() ?: return null
            val minute = minStr.toIntOrNull() ?: return null
            val secStr = match.groupValues[4]
            val second = if (secStr.isEmpty()) 0 else (secStr.toIntOrNull() ?: return null)
            if (minute !in 0..59 || second !in 0..59) return null

            if (hour == 24 && minute == 0 && second == 0 && isEnd) {
                return ParsedEndpoint(date = date.plusDays(1), time = LocalTime.MIDNIGHT)
            }
            if (hour !in 0..23) return null
            return ParsedEndpoint(date = date, time = LocalTime.of(hour, minute, second))
        }

        private fun parseTimeOnlyEndpoint(text: String, baseDate: LocalDate): ParsedEndpoint? {
            val match = TIME_ONLY_ENDPOINT_REGEX.matchEntire(text) ?: return null
            val hour = match.groupValues[1].toIntOrNull() ?: return null
            val minute = match.groupValues[2].toIntOrNull() ?: return null
            val secStr = match.groupValues[3]
            val second = if (secStr.isEmpty()) 0 else (secStr.toIntOrNull() ?: return null)
            if (minute !in 0..59 || second !in 0..59) return null

            if (hour == 24 && minute == 0 && second == 0) {
                return ParsedEndpoint(date = baseDate.plusDays(1), time = LocalTime.MIDNIGHT)
            }
            if (hour !in 0..23) return null
            return ParsedEndpoint(date = baseDate, time = LocalTime.of(hour, minute, second))
        }
    }
}

data class FrontmatterProperty(
    val key: String,
    val value: String,
) {
    val id: String get() = NoteDocument.normalizedKey(key)
}

data class LinkedDescriptions(
    val short: String?,
    val long: String?,
)

data class InlinePropertyPromotionResult(
    val source: String,
    val key: String,
)

class NoteDocument(val source: String) {
    enum class PersonField(val rawValue: String) {
        CREATED_BY("Created by"),
        ASSIGNED_TO("Assigned to");

        companion object {
            fun contains(key: String): Boolean {
                val normalized = normalizedKey(key)
                return normalized == normalizedKey(CREATED_BY.rawValue) ||
                    normalized == normalizedKey(ASSIGNED_TO.rawValue)
            }
        }
    }

    object BuiltInField {
        private val RESERVED_IDS = setOf(
            "due",
            "date",
            "date-range",
            "created_at",
            "icon",
            "pinned",
            "lock",
            "locked_by",
            "locked by",
        )

        fun isDueKey(key: String): Boolean = normalizedKey(key) == "due"
        fun isDateKey(key: String): Boolean = normalizedKey(key) == "date"
        fun isDateRangeKey(key: String): Boolean = normalizedKey(key) == "date-range"

        fun isReserved(key: String): Boolean =
            PersonField.contains(key) || normalizedKey(key) in RESERVED_IDS
    }

    enum class EditError(val description: String) {
        UNAVAILABLE("This note’s properties can’t be edited."),
        INVALID_KEY("Enter a property name on one line."),
        RESERVED_KEY("Choose another name. This one is reserved."),
        DUPLICATE_KEY("A property with that name already exists."),
        MISSING_PROPERTY("This property changed. Reopen it to try again."),
        UNSUPPORTED_PROPERTY("This property’s value can’t be edited here."),
        INVALID_ICON("Enter a single emoji."),
    }

    class EditException(val error: EditError) : RuntimeException(error.description)

    private data class Line(
        val text: String,
        val ending: String,
    ) {
        val source: String get() = text + ending

        companion object {
            fun take(text: String, offset: Int): Pair<Line, Int>? {
                if (offset >= text.length) return null
                val nl = text.indexOf('\n', offset)
                if (nl < 0) {
                    return Line(text.substring(offset), "") to text.length
                }
                val hasCr = nl > offset && text[nl - 1] == '\r'
                val contentEnd = if (hasCr) nl - 1 else nl
                val ending = if (hasCr) "\r\n" else "\n"
                return Line(text.substring(offset, contentEnd), ending) to (nl + 1)
            }
        }
    }

    private data class Row(
        val line: Line,
        val key: String?,
        val value: String?,
    ) {
        val id: String? get() = key?.let { normalizedKey(it) }
    }

    private data class Frontmatter(
        val opening: Line,
        val rows: MutableList<Row>,
        val closing: Line,
        val trailingBlankLines: String,
    ) {
        val prefix: String
            get() = buildString {
                append(opening.source)
                for (row in rows) append(row.line.source)
                append(closing.source)
                append(trailingBlankLines)
            }

        fun document(withBody: String): String {
            val separator =
                if (closing.ending.isEmpty() && trailingBlankLines.isEmpty() && withBody.isNotEmpty()) {
                    opening.ending
                } else {
                    ""
                }
            return prefix + separator + withBody
        }
    }

    private sealed interface Header {
        data object Absent : Header
        data object Opaque : Header
        data class Editable(val frontmatter: Frontmatter) : Header
    }

    val body: String
    private val header: Header

    init {
        var parsedBody = source
        var parsedHeader: Header = Header.Absent

        if (startsWithFence(source)) {
            val openingPair = Line.take(source, 0)
            if (openingPair != null) {
                val opening = openingPair.first
                var cursor = openingPair.second
                val rows = mutableListOf<Row>()
                val keys = HashSet<String>()
                var completed = false

                while (true) {
                    val linePair = Line.take(source, cursor) ?: break
                    val line = linePair.first
                    cursor = linePair.second

                    if (line.text == "---") {
                        val trailing = StringBuilder()
                        while (true) {
                            val nextPair = Line.take(source, cursor) ?: break
                            val nextLine = nextPair.first
                            if (trimHorizontalWhitespace(nextLine.text).isEmpty() && nextLine.ending.isNotEmpty()) {
                                trailing.append(nextLine.source)
                                cursor = nextPair.second
                            } else {
                                break
                            }
                        }
                        parsedBody = source.substring(cursor)
                        parsedHeader = Header.Editable(
                            Frontmatter(
                                opening = opening,
                                rows = rows,
                                closing = line,
                                trailingBlankLines = trailing.toString(),
                            )
                        )
                        completed = true
                        break
                    }

                    var row = parseRow(line) ?: break
                    val rowId = row.id
                    if (rowId != null && !keys.add(rowId)) break
                    if (rowId == "views") {
                        val (continuation, end) = takeViewsContinuation(source, cursor)
                        if (continuation.isNotEmpty()) {
                            row = row.copy(line = Line(line.source + continuation, ""))
                            cursor = end
                        }
                    }
                    rows.add(row)
                }

                if (!completed) {
                    parsedBody = source
                    parsedHeader = Header.Opaque
                }
            }
        }

        body = parsedBody
        header = parsedHeader
    }

    private val rows: List<Row>
        get() = when (val h = header) {
            is Header.Editable -> h.frontmatter.rows
            else -> emptyList()
        }

    val frontmatterLines: List<String>
        get() = when (val h = header) {
            is Header.Editable -> h.frontmatter.rows.map { it.line.text }
            else -> emptyList()
        }

    val propertiesSource: String
        get() = when (val h = header) {
            is Header.Absent -> ""
            is Header.Editable -> h.frontmatter.prefix
            is Header.Opaque -> body
        }

    val bodyOffset: Int
        get() = when (val h = header) {
            is Header.Editable -> h.frontmatter.prefix.length
            else -> 0
        }

    val canEditProperties: Boolean
        get() = header !is Header.Opaque

    /**
     * Leading `# Title` heading text if present at the top of [body], or `null` when absent.
     * Matches `SegmentedDocumentCodec.parse` / `data-model.md`.
     */
    val title: String?
        get() {
            val rawLines = body.split('\n')
            for (line in rawLines) {
                val trimmed = line.trim()
                if (trimmed.isEmpty()) continue
                val leadingSpaces = line.takeWhile { it == ' ' }.length
                val isIndentedCode = line.startsWith("\t") || leadingSpaces >= 4
                if (!isIndentedCode && (trimmed == "#" || trimmed.startsWith("# "))) {
                    return if (trimmed == "#") "" else trimmed.substring(2).trim()
                }
                return null
            }
            return null
        }

    val properties: List<FrontmatterProperty>
        get() = rows.mapNotNull { row ->
            val key = row.key ?: return@mapNotNull null
            val resolved = when (row.id) {
                "due" -> dueDateString ?: row.value ?: extractRawValue(row.line.text) ?: ""
                "date" -> calendarDateString ?: row.value ?: extractRawValue(row.line.text) ?: ""
                "date-range" -> dateRangeString ?: row.value ?: extractRawValue(row.line.text) ?: ""
                "locked_by", "locked by" -> lockedBy ?: ""
                "created_at" -> createdAtString ?: ""
                "pinned", "lock" -> row.value ?: extractRawValue(row.line.text) ?: ""
                else -> row.value ?: extractRawValue(row.line.text) ?: ""
            }
            FrontmatterProperty(key = key, value = resolved)
        }

    val customProperties: List<FrontmatterProperty>
        get() = rows.mapNotNull { row ->
            val key = row.key ?: return@mapNotNull null
            val value = row.value ?: return@mapNotNull null
            if (BuiltInField.isReserved(key)) return@mapNotNull null
            FrontmatterProperty(key = key, value = value)
        }

    val builtInSummaryPropertyKeys: List<String>
        get() = listOfNotNull(
            personRow(PersonField.CREATED_BY)?.key,
            personRow(PersonField.ASSIGNED_TO)?.key,
            dateRow?.key,
            dueRow?.key,
            dateRangeRow?.key,
        )

    val hasUnsupportedProperties: Boolean
        get() = rows.any { row ->
            if (row.key == null || row.value != null) return@any false
            when (row.id) {
                "due", "pinned", "lock" -> false
                "locked_by", "locked by" -> lockedBy == null
                "date" -> calendarDateString == null
                "date-range" -> dateRange == null
                else -> true
            }
        }

    val createdBy: String? get() = personValue(PersonField.CREATED_BY)
    val assignedTo: String? get() = personValue(PersonField.ASSIGNED_TO)

    val icon: String?
        get() {
            val value = propertyValue("icon") ?: return null
            return value.takeIf { isEmoji(it) }
        }

    val isPinned: Boolean
        get() {
            val row = rows.firstOrNull { it.id == "pinned" } ?: return false
            val raw = row.value ?: extractRawValue(row.line.text)
            return raw?.lowercase(Locale.ROOT) == "true"
        }

    val isArchived: Boolean
        get() {
            val row = rows.firstOrNull { it.id == "archived" } ?: return false
            return (row.value ?: extractRawValue(row.line.text)).equals("true", ignoreCase = true)
        }

    fun settingArchived(archived: Boolean): String {
        val previous = rows.firstOrNull { it.id == "archived" }?.key
        return changingRawScalarProperty(
            key = previous ?: "archived",
            rawValue = if (archived) "true" else null,
            replacingKey = previous,
        )
    }

    val isLocked: Boolean
        get() {
            val row = rows.firstOrNull { it.id == "lock" } ?: return false
            val raw = row.value ?: extractRawValue(row.line.text)
            return raw?.lowercase(Locale.ROOT) == "true"
        }

    val lockedBy: String?
        get() {
            val row = rows.firstOrNull { it.id == "locked_by" || it.id == "locked by" } ?: return null
            if (row.value != null) {
                return row.value.trim().ifEmpty { null }
            }
            val raw = extractRawValue(row.line.text) ?: return null
            return stripSingleOrDoubleQuotes(raw).trim().ifEmpty { null }
        }

    fun canBeUnlocked(roster: RosterLookup?, displayName: String? = null): Boolean {
        if (!isLocked) return true
        val owner = lockedBy ?: return true
        val trimmedDisplayName = displayName?.trim() ?: ""
        val lockerId = MemberReference.id(owner)
        if (lockerId != null) {
            val currentId = roster?.normalizedCurrentMemberId
            if (currentId != null) {
                return lockerId == currentId
            }
            if (trimmedDisplayName.isEmpty()) return false
            return MemberReference.fallbackName(owner).equals(trimmedDisplayName, ignoreCase = true)
        }
        val currentName = roster?.currentMember?.name?.trim()
        if (!currentName.isNullOrEmpty() && owner.equals(currentName, ignoreCase = true)) {
            return true
        }
        if (trimmedDisplayName.isNotEmpty() && owner.equals(trimmedDisplayName, ignoreCase = true)) {
            return true
        }
        return false
    }

    val noteType: String?
        get() {
            val row = rows.firstOrNull { it.id == "type" } ?: return null
            if (row.value != null) {
                return row.value.trim().ifEmpty { null }
            }
            val raw = extractRawValue(row.line.text) ?: return null
            return stripSingleOrDoubleQuotes(raw).trim().ifEmpty { null }
        }

    val isContact: Boolean
        get() = noteType?.lowercase(Locale.ROOT) == "contact"

    val createdAtString: String?
        get() {
            val row = rows.firstOrNull { it.id == "created_at" } ?: return null
            val v = row.value?.trim()
            if (!v.isNullOrEmpty()) return v
            val raw = extractRawValue(row.line.text)?.trim()
            if (!raw.isNullOrEmpty()) return raw
            return null
        }

    val createdAt: Instant?
        get() = createdAt(ZoneId.systemDefault())

    fun createdAt(zoneId: ZoneId): Instant? =
        createdAtString?.let { parseCreatedAt(it, zoneId) }

    val dueDateString: String?
        get() {
            val row = dueRow ?: return null
            if (row.value != null && isValidISODate(row.value)) return row.value
            val raw = extractRawValue(row.line.text)
            if (raw != null && isValidISODate(raw)) return raw
            return null
        }

    val dueDate: LocalDate?
        get() = dueDateString?.let { parseISODate(it) }

    val canEditDueDate: Boolean
        get() {
            val row = dueRow ?: return canEditProperties
            return dueDateString != null || row.value != null
        }

    val calendarDateString: String?
        get() {
            val row = dateRow ?: return null
            row.value?.let { extractCalendarISODate(it) }?.let { return it }
            extractRawValue(row.line.text)?.let { extractCalendarISODate(it) }?.let { return it }
            return null
        }

    val calendarDate: LocalDate?
        get() = calendarDateString?.let { parseISODate(it) }

    val canEditCalendarDate: Boolean
        get() {
            val row = dateRow ?: return canEditProperties
            return calendarDateString != null || row.value != null
        }

    val dateRange: WorkspaceDateRange?
        get() {
            val row = dateRangeRow ?: return null
            row.value?.let { WorkspaceDateRange.parse(it) }?.let { return it }
            extractRawValue(row.line.text)?.let { WorkspaceDateRange.parse(it) }?.let { return it }
            return null
        }

    val dateRangeString: String?
        get() = dateRange?.rawValue

    val canEditDateRange: Boolean
        get() {
            val row = dateRangeRow ?: return canEditProperties
            return dateRange != null || row.value != null
        }

    val hasDisplayableProperties: Boolean
        get() = dueDate != null || !canEditDueDate ||
            calendarDate != null || !canEditCalendarDate ||
            dateRange != null || !canEditDateRange ||
            assignedTo != null || !canEditPerson(PersonField.ASSIGNED_TO) ||
            createdBy != null || !canEditPerson(PersonField.CREATED_BY) ||
            customProperties.isNotEmpty()

    val linkedDescriptions: LinkedDescriptions
        get() {
            val src = propertiesSource
            if (!startsWithFence(src)) return LinkedDescriptions(null, null)
            val firstLine = Line.take(src, 0) ?: return LinkedDescriptions(null, null)
            var cursor = firstLine.second
            val start = cursor
            while (cursor < src.length) {
                val end = cursor
                val pair = Line.take(src, cursor) ?: break
                cursor = pair.second
                val line = pair.first
                if (line.text == "---" || line.text == "...") {
                    val yaml = src.substring(start, end)
                    if (!yaml.contains("description")) return LinkedDescriptions(null, null)
                    return parseTopLevelDescriptions(yaml)
                }
            }
            return LinkedDescriptions(null, null)
        }

    fun canEditPerson(field: PersonField): Boolean {
        val row = personRow(field) ?: return canEditProperties
        return row.value != null
    }

    fun propertyValue(key: String): String? {
        val target = normalizedKey(key)
        return rows.firstOrNull { it.id == target }?.value
    }

    fun replacingBody(withBody: String): String {
        val h = header
        return if (h is Header.Editable) h.frontmatter.document(withBody) else withBody
    }

    fun settingType(type: String?): String {
        val trimmed = type?.trim()
        val rawValue = if (!trimmed.isNullOrEmpty()) trimmed else null
        val previous = rows.firstOrNull { it.id == "type" }?.key
        if (rawValue != null && parseValue(rawValue) == rawValue) {
            return changingRawScalarProperty(key = previous ?: "type", rawValue = rawValue, replacingKey = previous)
        }
        return changingProperty(key = previous ?: "type", value = rawValue, replacingKey = previous)
    }

    val isView: Boolean get() = propertyValue("type").equals("view", ignoreCase = true)

    fun settingIcon(icon: String?): String {
        if (icon != null && !isEmoji(icon)) throw EditException(EditError.INVALID_ICON)
        return settingRawIconProperty(icon)
    }

    internal fun settingRawIconProperty(icon: String?): String {
        val previous = rows.firstOrNull { it.id == "icon" }?.key
        return changingProperty(key = previous ?: "icon", value = icon, replacingKey = previous)
    }

    internal fun attachedViewsYaml(): String? = rows.firstOrNull { it.id == "views" }?.line?.source

    internal fun settingAttachedViewsYamlInline(json: String?): String {
        val frontmatter = editableFrontmatterOrCreate()
        val index = frontmatter.rows.indexOfFirst { it.id == "views" }
        if (json == null) {
            if (index < 0) return source
            frontmatter.rows.removeAt(index)
            if (frontmatter.rows.isEmpty() && !startsWithFence(body)) return body
        } else {
            val row = Row(Line("views: $json", frontmatter.opening.ending), "views", null)
            if (index < 0) frontmatter.rows.add(row) else frontmatter.rows[index] = row
        }
        return frontmatter.document(body)
    }

    fun settingPinned(pinned: Boolean): String {
        val previous = rows.firstOrNull { it.id == "pinned" }?.key
        return changingRawScalarProperty(
            key = previous ?: "pinned",
            rawValue = if (pinned) "true" else null,
            replacingKey = previous,
        )
    }

    fun settingLocked(locked: Boolean, by: String? = null): String {
        val previousLockKey = rows.firstOrNull { it.id == "lock" }?.key
        val afterLock = changingRawScalarProperty(
            key = previousLockKey ?: "lock",
            rawValue = if (locked) "true" else "false",
            replacingKey = previousLockKey,
        )
        val doc = NoteDocument(afterLock)
        val previousLockedBy = doc.rows.firstOrNull { it.id == "locked_by" || it.id == "locked by" }
        val previousLockedByKey = previousLockedBy?.key
        if (!locked) {
            if (previousLockedByKey == null) return afterLock
            return doc.changingRawScalarProperty(
                key = previousLockedByKey,
                rawValue = null,
                replacingKey = previousLockedByKey,
            )
        }
        val trimmedRef = by?.trim()
        if (trimmedRef.isNullOrEmpty()) return afterLock
        val targetKey = if (previousLockedBy?.id == "locked_by" && previousLockedBy.key != null) {
            previousLockedBy.key
        } else {
            "locked_by"
        }
        if (parseValue(trimmedRef) == trimmedRef) {
            return doc.changingRawScalarProperty(
                key = targetKey,
                rawValue = trimmedRef,
                replacingKey = previousLockedByKey,
            )
        }
        if (previousLockedBy != null && previousLockedBy.value == null) {
            val cleared = doc.changingRawScalarProperty(
                key = targetKey,
                rawValue = null,
                replacingKey = previousLockedByKey,
            )
            return NoteDocument(cleared).changingProperty(key = targetKey, value = trimmedRef, replacingKey = null)
        }
        return doc.changingProperty(key = targetKey, value = trimmedRef, replacingKey = previousLockedByKey)
    }

    fun settingCreatedAt(instant: Instant?): String {
        val existingKey = rows.firstOrNull { it.id == "created_at" }?.key
        val formatted = instant?.let { formatCreatedAtISO(it) }
        return changingRawScalarProperty(
            key = existingKey ?: "created_at",
            rawValue = formatted,
            replacingKey = existingKey,
        )
    }

    fun settingDueDate(isoDate: String?): String {
        if (isoDate != null && !isValidISODate(isoDate)) {
            throw EditException(EditError.UNSUPPORTED_PROPERTY)
        }
        return changingRawScalarProperty(
            key = dueRow?.key ?: "due",
            rawValue = isoDate?.trim(),
            replacingKey = dueRow?.key,
        )
    }

    fun settingCalendarDate(isoDate: String?): String {
        if (isoDate != null && !isValidISODate(isoDate)) {
            throw EditException(EditError.UNSUPPORTED_PROPERTY)
        }
        return changingRawScalarProperty(
            key = dateRow?.key ?: "date",
            rawValue = isoDate?.trim(),
            replacingKey = dateRow?.key,
        )
    }

    fun settingDateRange(range: WorkspaceDateRange?): String {
        val formatted = range?.formattedYaml()
        return changingRawScalarProperty(
            key = dateRangeRow?.key ?: "date-range",
            rawValue = formatted,
            replacingKey = dateRangeRow?.key,
        )
    }

    fun settingProperty(key: String, value: String, renaming: String? = null): String {
        if (!isValidKey(key)) throw EditException(EditError.INVALID_KEY)
        if (BuiltInField.isDueKey(key) && renaming == null && isValidISODate(value)) {
            return settingDueDate(value)
        }
        if (BuiltInField.isDateKey(key) && renaming == null) {
            extractCalendarISODate(value)?.let { return settingCalendarDate(it) }
        }
        if (BuiltInField.isDateRangeKey(key) && renaming == null) {
            WorkspaceDateRange.parse(value)?.let { return settingDateRange(it) }
        }
        if (BuiltInField.isReserved(key) || (renaming != null && BuiltInField.isReserved(renaming))) {
            throw EditException(EditError.RESERVED_KEY)
        }
        return changingProperty(key = key, value = value, replacingKey = renaming)
    }

    fun removingProperty(key: String): String {
        if (BuiltInField.isReserved(key)) throw EditException(EditError.RESERVED_KEY)
        return changingProperty(key = key, value = null, replacingKey = key)
    }

    fun settingPerson(field: PersonField, reference: String?): String =
        changingProperty(key = field.rawValue, value = reference, replacingKey = personRow(field)?.key)

    /**
     * Detects a completed `Key: value` line typed in the top property zone immediately below
     * `# Title` (or a plain leading title line) and promotes it into YAML frontmatter.
     */
    fun promotingLeadingInlineProperty(
        newBody: String,
        previousBody: String,
        isContact: Boolean,
        roster: RosterLookup? = null,
        preferDayFirst: Boolean = defaultPreferDayFirst(),
    ): InlinePropertyPromotionResult? {
        if (!canEditProperties) return null
        val newNewlines = newBody.count { it == '\n' }
        val oldNewlines = previousBody.count { it == '\n' }
        if (newNewlines <= oldNewlines) return null

        var offset = 0
        var lineIndex = 0
        var seenTitle = false

        while (offset < newBody.length) {
            val nl = newBody.indexOf('\n', offset)
            val hasLineBreak = nl >= 0
            val lineEnd = if (nl >= 0) nl + 1 else newBody.length
            val contentsEnd = if (nl > offset && newBody[nl - 1] == '\r') nl - 1 else if (nl >= 0) nl else newBody.length
            val lineText = newBody.substring(offset, contentsEnd)
            val trimmed = trimHorizontalWhitespace(lineText)

            if (lineIndex == 0 && (trimmed.startsWith("#") || isPlainLeadingTitleLine(lineText))) {
                seenTitle = true
                offset = lineEnd
                lineIndex += 1
                continue
            }

            if (trimmed.isEmpty()) {
                offset = lineEnd
                lineIndex += 1
                continue
            }

            if (!hasLineBreak) return null
            val parsed = parseInlinePropertyCandidate(
                line = lineText,
                isContact = isContact,
                allowOnlyAfterTitle = !seenTitle,
            ) ?: return null

            val strippedBody = newBody.substring(0, offset) + newBody.substring(lineEnd)
            val updatedDoc = NoteDocument(replacingBody(strippedBody))
            val normalized = normalizedKey(parsed.first)
            val candidateValue = parsed.second

            if (BuiltInField.isDueKey(parsed.first)) {
                val iso = parseFlexibleISODate(candidateValue, preferDayFirst) ?: return null
                val result = runCatching { updatedDoc.settingDueDate(iso) }.getOrNull() ?: return null
                return InlinePropertyPromotionResult(source = result, key = "due")
            }
            if (BuiltInField.isDateKey(parsed.first)) {
                val iso = parseFlexibleISODate(candidateValue, preferDayFirst) ?: return null
                val result = runCatching { updatedDoc.settingCalendarDate(iso) }.getOrNull() ?: return null
                return InlinePropertyPromotionResult(source = result, key = "date")
            }
            if (BuiltInField.isDateRangeKey(parsed.first)) {
                val range = WorkspaceDateRange.parse(candidateValue) ?: return null
                val result = runCatching { updatedDoc.settingDateRange(range) }.getOrNull() ?: return null
                return InlinePropertyPromotionResult(source = result, key = "date-range")
            }
            if (PersonField.contains(parsed.first)) {
                val field = if (normalized == normalizedKey(PersonField.CREATED_BY.rawValue)) {
                    PersonField.CREATED_BY
                } else {
                    PersonField.ASSIGNED_TO
                }
                val reference = resolvePersonReference(candidateValue, roster) ?: return null
                val result = runCatching { updatedDoc.settingPerson(field, reference) }.getOrNull() ?: return null
                return InlinePropertyPromotionResult(source = result, key = field.rawValue)
            }
            if (BuiltInField.isReserved(parsed.first)) return null
            val existingKey = updatedDoc.customProperties.firstOrNull { it.id == normalized }?.key
            val targetKey = existingKey ?: parsed.first
            val result = runCatching {
                updatedDoc.settingProperty(key = targetKey, value = candidateValue, renaming = existingKey)
            }.getOrNull() ?: return null
            return InlinePropertyPromotionResult(source = result, key = targetKey)
        }

        return null
    }

    private fun personValue(field: PersonField): String? = personRow(field)?.value

    private fun personRow(field: PersonField): Row? =
        rows.firstOrNull { it.id == normalizedKey(field.rawValue) }

    private val dueRow: Row? get() = rows.firstOrNull { it.id == "due" }
    private val dateRow: Row? get() = rows.firstOrNull { it.id == "date" }
    private val dateRangeRow: Row? get() = rows.firstOrNull { it.id == "date-range" }

    private fun editableFrontmatterOrCreate(): Frontmatter {
        return when (val h = header) {
            is Header.Opaque -> throw EditException(EditError.UNAVAILABLE)
            is Header.Editable -> Frontmatter(
                opening = h.frontmatter.opening,
                rows = h.frontmatter.rows.toMutableList(),
                closing = h.frontmatter.closing,
                trailingBlankLines = h.frontmatter.trailingBlankLines,
            )
            is Header.Absent -> {
                val fence = Line("---", "\n")
                Frontmatter(opening = fence, rows = mutableListOf(), closing = fence, trailingBlankLines = "")
            }
        }
    }

    private fun changingRawScalarProperty(key: String, rawValue: String?, replacingKey: String?): String {
        val frontmatter = editableFrontmatterOrCreate()
        val previousId = replacingKey?.let { normalizedKey(it) }
        val index = previousId?.let { prev -> frontmatter.rows.indexOfFirst { it.id == prev } }?.takeIf { it >= 0 }
        if (index != null) {
            val existing = frontmatter.rows[index].key
            val rowValueNull = frontmatter.rows[index].value == null
            if (existing != null && rowValueNull) {
                if (BuiltInField.isDueKey(existing) && dueDateString == null) {
                    throw EditException(EditError.UNSUPPORTED_PROPERTY)
                }
                if (BuiltInField.isDateKey(existing) && calendarDateString == null) {
                    throw EditException(EditError.UNSUPPORTED_PROPERTY)
                }
                if (BuiltInField.isDateRangeKey(existing) && dateRange == null) {
                    throw EditException(EditError.UNSUPPORTED_PROPERTY)
                }
            }
        }

        if (rawValue != null) {
            val old = index?.let { frontmatter.rows[it] }
            val text = "$key: $rawValue"
            val row = Row(
                line = Line(text = text, ending = old?.line?.ending ?: frontmatter.opening.ending),
                key = key,
                value = null,
            )
            if (index != null) frontmatter.rows[index] = row else frontmatter.rows.add(row)
        } else {
            if (index == null) return replacingBody(body)
            frontmatter.rows.removeAt(index)
        }

        if (frontmatter.rows.isEmpty() && !startsWithFence(body)) return body
        return frontmatter.document(body)
    }

    private fun changingProperty(key: String, value: String?, replacingKey: String?): String {
        val frontmatter = editableFrontmatterOrCreate()
        val id = normalizedKey(key)
        val previousId = replacingKey?.let { normalizedKey(it) }
        val index = previousId?.let { prev -> frontmatter.rows.indexOfFirst { it.id == prev } }?.takeIf { it >= 0 }
        if (previousId != null && index == null) throw EditException(EditError.MISSING_PROPERTY)
        if (index != null && frontmatter.rows[index].value == null) {
            throw EditException(EditError.UNSUPPORTED_PROPERTY)
        }
        if (id != previousId && frontmatter.rows.any { it.id == id }) {
            throw EditException(EditError.DUPLICATE_KEY)
        }

        if (value != null) {
            val old = index?.let { frontmatter.rows[it] }
            if (old?.key == key && old.value == value) return frontmatter.document(body)
            val text = quoteJsonString(key) + ": " + quoteJsonString(value)
            val row = Row(
                line = Line(text = text, ending = old?.line?.ending ?: frontmatter.opening.ending),
                key = key,
                value = value,
            )
            if (index != null) frontmatter.rows[index] = row else frontmatter.rows.add(row)
        } else {
            if (index == null) return replacingBody(body)
            frontmatter.rows.removeAt(index)
        }

        if (frontmatter.rows.isEmpty() && !startsWithFence(body)) return body
        return frontmatter.document(body)
    }

    companion object {
        private val ROW_PATTERN: Pattern = Pattern.compile(
            """\A("(?:[^"\\\u0000-\u001f]|\\.)*"[ \t]*|[\p{L}\p{M}\p{N}_][\p{L}\p{M}\p{N}_ .-]*):(?:[ \t]+([^\r\n]*))?\z"""
        )
        private val QUOTED_VALUE_PATTERN: Pattern = Pattern.compile(
            """\A("(?:[^"\\]|\\.)*")(?:[ \t]+#[^\r\n]*)?\z"""
        )
        private val SINGLE_QUOTED_VALUE_PATTERN: Pattern = Pattern.compile(
            """\A'(?:[^']|'')*'(?:[ \t]+#[^\r\n]*)?\z"""
        )
        private val TYPED_VALUE_PATTERN: Pattern = Pattern.compile(
            """\A(?:null|~|true|false|yes|no|on|off|[-+]?(?:[0-9][0-9_]*(?:\.[0-9_]*)?|\.[0-9_]+)(?:e[-+]?[0-9_]+)?|[-+]?0[xob][a-f0-9_]+|[-+]?\.(?:inf|nan)|\d{4}-\d\d?-\d\d?(?:[Tt ].*)?)\z""",
            Pattern.CASE_INSENSITIVE,
        )
        private val INLINE_COMMENT_PATTERN = Regex("""[ \t]+#""")
        private val INVALID_SCALAR_MIDDLE_COLON = Regex("""^[-?:](?:[ \t]|$)|:(?:[ \t]|$)""")
        private val PROSE_INLINE_PREFIXES = setOf("note", "fyi", "nb", "ps", "todo")
        private val INLINE_PROPERTY_LINE_PATTERN: Pattern = Pattern.compile(
            """^[ \t]*([\p{L}][\p{L}\p{N}_ -]{0,28})[ \t]*:[ \t]+(.+?)[ \t]*$"""
        )
        private val BLOCK_SCALAR_HEADER_REGEX = Regex("""^([|>])([-+]?)(\d*)(?:[ \t]+#.*)?$""")
        private val KEY_WHITESPACE_EXTRA = charArrayOf('\uFEFF')

        private fun startsWithFence(text: String): Boolean =
            text == "---" || text.startsWith("---\n") || text.startsWith("---\r\n")

        private fun trimHorizontalWhitespace(text: String): String =
            text.trim { it == ' ' || it == '\t' }

        private fun stripSingleOrDoubleQuotes(raw: String): String {
            if (raw.length >= 2 &&
                ((raw.first() == '"' && raw.last() == '"') ||
                    (raw.first() == '\'' && raw.last() == '\''))
            ) {
                return raw.substring(1, raw.length - 1)
            }
            return raw
        }

        private fun isKeyTrimChar(ch: Char): Boolean {
            if (ch == '\u0085' || ch == '\u200B') return false
            if (ch in KEY_WHITESPACE_EXTRA) return true
            return Character.isWhitespace(ch) || Character.isSpaceChar(ch) || ch in "\n\r\u000B\u000C\u2028\u2029"
        }

        fun normalizedKey(key: String): String {
            val nfc = Normalizer.normalize(key, Normalizer.Form.NFC)
            return nfc.trim { isKeyTrimChar(it) }.lowercase(Locale.ROOT)
        }

        private fun isValidKey(key: String): Boolean {
            if (normalizedKey(key).isEmpty()) return false
            return key.none { ch ->
                ch == '\n' || ch == '\r' || ch == '\u0000' ||
                    ch == '\u000B' || ch == '\u000C' || ch == '\u0085' ||
                    ch == '\u2028' || ch == '\u2029'
            }
        }

        private fun takeViewsContinuation(source: String, start: Int): Pair<String, Int> {
            var offset = start
            var end = start
            while (true) {
                val (line, next) = Line.take(source, offset) ?: break
                val raw = line.text
                val trimmed = trimHorizontalWhitespace(raw)
                if (trimmed == "---") break
                if (trimmed.isEmpty() || trimmed.startsWith("#")) {
                    offset = next
                    continue
                }
                if (raw.startsWith(" ") || raw.startsWith("\t") || raw.startsWith("- ") || raw == "-") {
                    end = next
                    offset = next
                } else {
                    break
                }
            }
            return source.substring(start, end) to end
        }

        private fun parseRow(line: Line): Row? {
            if (line.text.contains('\u0000') || line.text.contains('\r')) return null
            val content = trimHorizontalWhitespace(line.text)
            if (content.isEmpty() || content.startsWith("#")) {
                return Row(line = line, key = null, value = null)
            }
            val matcher = ROW_PATTERN.matcher(line.text)
            if (!matcher.matches()) return null
            val rawKey = trimHorizontalWhitespace(matcher.group(1) ?: "")
            val key = if (rawKey.startsWith("\"")) decodeJsonString(rawKey) else rawKey
            if (key == null || !isValidKey(key)) return null
            val rawValue = matcher.group(2) ?: ""
            val value = trimHorizontalWhitespace(rawValue)
            if (!isCompleteValue(value)) return null
            return Row(line = line, key = key, value = parseValue(value))
        }

        private fun isCompleteValue(value: String): Boolean = when (value.firstOrNull()) {
            '"' -> QUOTED_VALUE_PATTERN.matcher(value).matches()
            '\'' -> SINGLE_QUOTED_VALUE_PATTERN.matcher(value).matches()
            '[', '{' -> isCompleteCollection(value)
            else -> true
        }

        private fun isCompleteCollection(value: String): Boolean {
            val bytes = value.toByteArray(Charsets.UTF_8)
            val expectedClosings = ArrayDeque<Byte>()
            var quote: Byte? = null
            var escaped = false
            var previous: Byte? = null

            for (i in bytes.indices) {
                val byte = bytes[i]
                val prev = previous
                previous = byte
                val q = quote
                if (q != null) {
                    if (escaped) {
                        escaped = false
                    } else if (q == '"'.code.toByte() && byte == '\\'.code.toByte()) {
                        escaped = true
                    } else if (byte == q) {
                        quote = null
                    }
                    continue
                }
                when (byte) {
                    '['.code.toByte() -> expectedClosings.addLast(']'.code.toByte())
                    '{'.code.toByte() -> expectedClosings.addLast('}'.code.toByte())
                    ']'.code.toByte(), '}'.code.toByte() -> {
                        if (expectedClosings.isEmpty() || expectedClosings.removeLast() != byte) return false
                        if (expectedClosings.isEmpty()) {
                            val remainder = String(bytes, i + 1, bytes.size - (i + 1), Charsets.UTF_8)
                            val suffix = trimHorizontalWhitespace(remainder)
                            return suffix.isEmpty() || (suffix.startsWith("#") && remainder != suffix)
                        }
                    }
                    '"'.code.toByte(), '\''.code.toByte() -> quote = byte
                    '#'.code.toByte() -> {
                        if (prev != null && prev in byteArrayOf(
                                ' '.code.toByte(),
                                '\t'.code.toByte(),
                                ','.code.toByte(),
                                '['.code.toByte(),
                                '{'.code.toByte(),
                            )
                        ) {
                            return false
                        }
                    }
                }
            }
            return false
        }

        private fun parseValue(value: String): String? {
            if (value.startsWith("\"")) {
                val matcher = QUOTED_VALUE_PATTERN.matcher(value)
                if (!matcher.matches()) return null
                return decodeJsonString(matcher.group(1) ?: return null)
            }
            val commentMatch = INLINE_COMMENT_PATTERN.find(value)
            val plain = trimHorizontalWhitespace(
                if (commentMatch != null) value.substring(0, commentMatch.range.first) else value
            )
            val first = plain.firstOrNull() ?: return null
            if (first in "!&*#|>'\"%@`[]{},") return null
            if (INVALID_SCALAR_MIDDLE_COLON.containsMatchIn(plain)) return null
            if (TYPED_VALUE_PATTERN.matcher(plain).matches()) return null
            return plain
        }

        private fun extractRawValue(lineText: String): String? {
            val colon = lineText.indexOf(':')
            if (colon < 0) return null
            val tail = trimHorizontalWhitespace(lineText.substring(colon + 1))
            val commentMatch = INLINE_COMMENT_PATTERN.find(tail)
            val raw = trimHorizontalWhitespace(
                if (commentMatch != null) tail.substring(0, commentMatch.range.first) else tail
            )
            return raw.ifEmpty { null }
        }

        private fun decodeJsonString(text: String): String? {
            if (text.length < 2 || text.first() != '"' || text.last() != '"') return null
            val sb = StringBuilder(text.length - 2)
            var i = 1
            val end = text.length - 1
            while (i < end) {
                val ch = text[i]
                if (ch.code < 0x20) return null
                if (ch == '"') return null
                if (ch != '\\') {
                    sb.append(ch)
                    i += 1
                    continue
                }
                i += 1
                if (i >= end) return null
                when (val esc = text[i]) {
                    '"' -> sb.append('"')
                    '\\' -> sb.append('\\')
                    '/' -> sb.append('/')
                    'b' -> sb.append('\b')
                    'f' -> sb.append('\u000C')
                    'n' -> sb.append('\n')
                    'r' -> sb.append('\r')
                    't' -> sb.append('\t')
                    'u' -> {
                        if (i + 4 >= end) return null
                        val hex = text.substring(i + 1, i + 5)
                        val code = hex.toIntOrNull(16) ?: return null
                        sb.append(code.toChar())
                        i += 4
                    }
                    else -> return null
                }
                i += 1
            }
            return sb.toString()
        }

        private fun quoteJsonString(text: String): String = buildString(text.length + 2) {
            append('"')
            for (ch in text) {
                when (ch) {
                    '"' -> append("\\\"")
                    '\\' -> append("\\\\")
                    '\b' -> append("\\b")
                    '\u000C' -> append("\\f")
                    '\n' -> append("\\n")
                    '\r' -> append("\\r")
                    '\t' -> append("\\t")
                    else -> {
                        if (ch.code < 0x20) {
                            append("\\u")
                            append(ch.code.toString(16).padStart(4, '0'))
                        } else {
                            append(ch)
                        }
                    }
                }
            }
            append('"')
        }

        fun isEmoji(value: String): Boolean {
            if (value.isEmpty()) return false
            var i = 0
            val firstCp = value.codePointAt(0)
            if (!isEmojiLikeCodePoint(firstCp) && !isKeycapBase(firstCp)) return false

            var sawPresentation = isEmojiPresentationCodePoint(firstCp)
            var sawVariationOrKeycap = false
            i += Character.charCount(firstCp)

            if (firstCp in 0x1F1E6..0x1F1FF) {
                if (i >= value.length) return false
                val secondCp = value.codePointAt(i)
                if (secondCp !in 0x1F1E6..0x1F1FF) return false
                return i + Character.charCount(secondCp) == value.length
            }

            while (i < value.length) {
                val cp = value.codePointAt(i)
                val step = Character.charCount(cp)
                when {
                    cp == 0xFE0F -> {
                        sawVariationOrKeycap = true
                        i += step
                    }
                    cp == 0x20E3 -> {
                        if (!isKeycapBase(firstCp)) return false
                        sawVariationOrKeycap = true
                        i += step
                    }
                    cp in 0x1F3FB..0x1F3FF || cp in 0xE0020..0xE007F -> {
                        sawPresentation = true
                        i += step
                    }
                    cp == 0x200D -> {
                        val nextIdx = i + step
                        if (nextIdx >= value.length) return false
                        val nextCp = value.codePointAt(nextIdx)
                        if (!isEmojiLikeCodePoint(nextCp) && !isKeycapBase(nextCp)) return false
                        sawPresentation = true
                        i = nextIdx + Character.charCount(nextCp)
                    }
                    else -> return false
                }
            }

            return sawPresentation || sawVariationOrKeycap
        }

        fun formatISODate(date: LocalDate): String =
            String.format(Locale.ROOT, "%04d-%02d-%02d", date.year, date.monthValue, date.dayOfMonth)

        fun formatISODateTime(date: LocalDate, time: LocalTime): String =
            String.format(
                Locale.ROOT,
                "%04d-%02d-%02d %02d:%02d",
                date.year,
                date.monthValue,
                date.dayOfMonth,
                time.hour,
                time.minute,
            )

        fun isValidISODate(string: String): Boolean {
            val trimmed = string.trim { it == ' ' }
            if (trimmed.length != 10) return false
            if (trimmed[4] != '-' || trimmed[7] != '-') return false
            val y = trimmed.substring(0, 4).toIntOrNull() ?: return false
            val m = trimmed.substring(5, 7).toIntOrNull() ?: return false
            val d = trimmed.substring(8, 10).toIntOrNull() ?: return false
            if (y !in 1900..2200 || m !in 1..12 || d !in 1..31) return false
            return try {
                LocalDate.of(y, m, d)
                true
            } catch (_: DateTimeException) {
                false
            }
        }

        fun parseISODate(string: String): LocalDate? {
            if (!isValidISODate(string)) return null
            val trimmed = string.trim { it == ' ' }
            val y = trimmed.substring(0, 4).toInt()
            val m = trimmed.substring(5, 7).toInt()
            val d = trimmed.substring(8, 10).toInt()
            return LocalDate.of(y, m, d)
        }

        fun extractCalendarISODate(raw: String): String? {
            val unquoted = stripSingleOrDoubleQuotes(raw.trim()).trim()
            if (isValidISODate(unquoted)) return unquoted
            if (unquoted.length <= 10) return null
            val prefix = unquoted.substring(0, 10)
            val sep = unquoted[10]
            if ((sep == 'T' || sep == 't' || sep == ' ') && isValidISODate(prefix)) {
                return prefix
            }
            return null
        }

        private val ISO_OFFSET_FLEXIBLE_FORMATTER: DateTimeFormatter = DateTimeFormatterBuilder()
            .parseCaseInsensitive()
            .append(DateTimeFormatter.ISO_LOCAL_DATE)
            .appendLiteral('T')
            .append(DateTimeFormatter.ISO_LOCAL_TIME)
            .appendPattern("[XXX][XX][X]")
            .toFormatter(Locale.ROOT)

        @JvmOverloads
        fun parseCreatedAt(raw: String, zoneId: ZoneId = ZoneId.systemDefault()): Instant? {
            val trimmed = raw.trim().trim('"', '\'')
            if (trimmed.isEmpty()) return null
            runCatching { return Instant.parse(trimmed) }
            runCatching { return OffsetDateTime.parse(trimmed, ISO_OFFSET_FLEXIBLE_FORMATTER).toInstant() }
            val isoDate = extractCalendarISODate(trimmed) ?: return null
            return parseISODate(isoDate)?.atStartOfDay(zoneId)?.toInstant()
        }

        fun formatCreatedAtISO(instant: Instant): String =
            DateTimeFormatter.ISO_INSTANT.format(instant.truncatedTo(ChronoUnit.SECONDS))

        private fun isPlainLeadingTitleLine(line: String): Boolean {
            val trimmed = trimHorizontalWhitespace(line)
            if (trimmed.isEmpty()) return false
            if (trimmed.startsWith("-") || trimmed.startsWith("*") || trimmed.startsWith("+") ||
                trimmed.startsWith(">") || trimmed.startsWith("```") || trimmed.startsWith("~~~")
            ) {
                return false
            }
            if (INLINE_PROPERTY_LINE_PATTERN.matcher(line).matches()) return false
            return true
        }

        private fun defaultPreferDayFirst(): Boolean {
            val pattern = (DateFormat.getDateInstance(DateFormat.SHORT, Locale.getDefault()) as? java.text.SimpleDateFormat)
                ?.toPattern()
                ?: "dd/MM/yyyy"
            val mIdx = pattern.indexOf('M')
            val dIdx = pattern.indexOf('d')
            return if (mIdx >= 0 && dIdx >= 0) dIdx <= mIdx else true
        }

        private fun parseFlexibleISODate(raw: String, preferDayFirst: Boolean): String? {
            extractCalendarISODate(raw)?.let { return it }
            val trimmed = raw.trim()
            val parts = trimmed.split('/', '.')
            if (parts.size == 3) {
                val first = parts[0].toIntOrNull()
                val second = parts[1].toIntOrNull()
                val third = parts[2].toIntOrNull()
                if (first != null && second != null && third != null && third in 1900..2200) {
                    val day: Int
                    val month: Int
                    when {
                        first > 12 -> {
                            day = first
                            month = second
                        }
                        second > 12 -> {
                            month = first
                            day = second
                        }
                        preferDayFirst -> {
                            day = first
                            month = second
                        }
                        else -> {
                            month = first
                            day = second
                        }
                    }
                    val candidate = String.format(Locale.ROOT, "%04d-%02d-%02d", third, month, day)
                    if (isValidISODate(candidate)) return candidate
                }
            }
            return null
        }

        private fun parseInlinePropertyCandidate(
            line: String,
            isContact: Boolean,
            allowOnlyAfterTitle: Boolean,
        ): Pair<String, String>? {
            if (allowOnlyAfterTitle && !isContact) return null
            val matcher = INLINE_PROPERTY_LINE_PATTERN.matcher(line)
            if (!matcher.matches()) return null
            val rawKey = trimHorizontalWhitespace(matcher.group(1) ?: "")
            val rawValue = trimHorizontalWhitespace(matcher.group(2) ?: "")
            if (rawKey.isEmpty() || rawValue.isEmpty()) return null
            val wordCount = rawKey.split(Regex("\\s+")).count { it.isNotEmpty() }
            if (wordCount > 3) return null
            val normalized = normalizedKey(rawKey)
            if (normalized in PROSE_INLINE_PREFIXES) return null
            val canonicalKey = when (normalized) {
                "phone", "email", "role", "address", "company", "website", "url", "due", "date", "date-range" -> normalized
                "assigned to" -> PersonField.ASSIGNED_TO.rawValue
                "created by" -> PersonField.CREATED_BY.rawValue
                else -> rawKey
            }
            return canonicalKey to rawValue
        }

        private fun resolvePersonReference(raw: String, roster: RosterLookup?): String? {
            roster ?: return null
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return null
            roster.member(trimmed)?.let { return it.reference(roster) }
            val lower = trimmed.lowercase(Locale.ROOT)
            val matched = roster.choices.firstOrNull {
                it.name.lowercase(Locale.ROOT) == lower ||
                    it.choiceLabel(roster).lowercase(Locale.ROOT) == lower
            }
            return matched?.reference(roster)
        }

        /**
         * Minimal YAML top-level string extractor for `short-description` and `description`,
         * supporting single-line strings (plain/quoted) and top-level block scalars (`|`, `|-`, `>`, `>-`),
         * while ignoring nested keys, invalid YAML syntax, booleans, numbers, arrays, and blank values.
         */
        private fun parseTopLevelDescriptions(yaml: String): LinkedDescriptions {
            val lines = yaml.replace("\r\n", "\n").split('\n')
            var shortDesc: String? = null
            var longDesc: String? = null
            var idx = 0

            while (idx < lines.size) {
                val line = lines[idx]
                if (line.trim().isEmpty() || line.trimStart().startsWith("#")) {
                    idx += 1
                    continue
                }
                // Only inspect top-level (unindented) mappings
                if (line.startsWith(" ") || line.startsWith("\t")) {
                    idx += 1
                    continue
                }
                val colon = line.indexOf(':')
                if (colon <= 0) {
                    // Invalid mapping line
                    return LinkedDescriptions(null, null)
                }
                val rawKey = line.substring(0, colon).trim()
                val key = if (rawKey.startsWith("\"")) decodeJsonString(rawKey) ?: return LinkedDescriptions(null, null) else rawKey.trim('\'')
                val rest = trimHorizontalWhitespace(line.substring(colon + 1))

                if (rest.isEmpty()) {
                    // Nested mapping or null value: skip indented child lines
                    idx += 1
                    while (idx < lines.size && (lines[idx].startsWith(" ") || lines[idx].startsWith("\t") || lines[idx].trim().isEmpty())) {
                        idx += 1
                    }
                    continue
                }

                val blockHeader = BLOCK_SCALAR_HEADER_REGEX.matchEntire(rest)
                val parsedText: String?
                if (blockHeader != null) {
                    val style = blockHeader.groupValues[1] // "|" or ">"
                    val chomp = blockHeader.groupValues[2] // "", "-", "+"
                    val indentHint = blockHeader.groupValues[3].toIntOrNull()
                    idx += 1
                    val rawBlock = mutableListOf<String>()
                    var blockIndent: Int? = indentHint
                    while (idx < lines.size) {
                        val bLine = lines[idx]
                        if (bLine.trim().isEmpty()) {
                            rawBlock.add("")
                            idx += 1
                            continue
                        }
                        val leading = bLine.takeWhile { it == ' ' }.length
                        if (leading == 0) break
                        if (blockIndent == null) blockIndent = leading
                        if (leading < blockIndent) break
                        rawBlock.add(bLine.substring(minOf(blockIndent, bLine.length)))
                        idx += 1
                    }
                    while (rawBlock.isNotEmpty() && rawBlock.last().isEmpty() && chomp != "+") {
                        rawBlock.removeAt(rawBlock.lastIndex)
                    }
                    val joined = if (style == "|") {
                        rawBlock.joinToString("\n")
                    } else {
                        rawBlock.joinToString(" ") { it.ifEmpty { "\n" } }
                    }
                    val withChomp = when (chomp) {
                        "-" -> joined
                        "+" -> joined
                        else -> if (joined.isNotEmpty()) "$joined\n" else ""
                    }
                    parsedText = withChomp.trim().ifEmpty { null }
                } else {
                    if (!isCompleteValue(rest)) return LinkedDescriptions(null, null)
                    parsedText = when {
                        rest.startsWith("\"") -> parseValue(rest)?.trim()?.ifEmpty { null }
                        rest.startsWith("'") -> {
                            val matcher = SINGLE_QUOTED_VALUE_PATTERN.matcher(rest)
                            if (!matcher.matches()) return LinkedDescriptions(null, null)
                            val closeIdx = findClosingSingleQuote(rest) ?: return LinkedDescriptions(null, null)
                            rest.substring(1, closeIdx).replace("''", "'").trim().ifEmpty { null }
                        }
                        else -> parseValue(rest)?.trim()?.ifEmpty { null }
                    }
                    idx += 1
                }

                when (key) {
                    "short-description" -> if (shortDesc == null) shortDesc = parsedText
                    "description" -> if (longDesc == null) longDesc = parsedText
                }
            }

            return LinkedDescriptions(shortDesc, longDesc)
        }

        private fun findClosingSingleQuote(text: String): Int? {
            var i = 1
            while (i < text.length) {
                if (text[i] == '\'') {
                    if (i + 1 < text.length && text[i + 1] == '\'') {
                        i += 2
                        continue
                    }
                    return i
                }
                i += 1
            }
            return null
        }
    }
}

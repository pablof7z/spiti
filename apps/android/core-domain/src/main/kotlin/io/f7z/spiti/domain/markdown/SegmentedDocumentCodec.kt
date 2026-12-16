package io.f7z.spiti.domain.markdown

import java.util.Locale
import java.util.UUID
import java.util.regex.Pattern

private fun newSegmentId(): String = UUID.randomUUID().toString().lowercase(Locale.ROOT)

private fun indentColumns(indent: String): Int {
    var cols = 0
    for (ch in indent) cols += if (ch == '\t') 2 else 1
    return cols
}

internal object Utf16Lines {
    data class Bounds(
        val lineStart: Int,
        val contentsEnd: Int,
        val lineEnd: Int,
    ) {
        val rawRange: Utf16Range get() = Utf16Range(lineStart, contentsEnd)
        val lineRange: Utf16Range get() = Utf16Range(lineStart, lineEnd)
    }

    fun boundsAt(text: String, offset: Int): Bounds {
        val clamped = offset.coerceIn(0, text.length)
        var start = clamped
        // If pointing directly at '\n' of a "\r\n" pair or any line, scan backwards for previous line break.
        if (start > 0 && start == text.length && isNewlineChar(text[start - 1])) {
            return Bounds(text.length, text.length, text.length)
        }
        while (start > 0) {
            val prev = text[start - 1]
            if (prev == '\n' || prev == '\r' || prev == '\u2028' || prev == '\u2029') {
                // Only treat '\r' as boundary if not between '\r' and '\n' when clamped landed on '\n'.
                if (prev == '\r' && start < text.length && text[start] == '\n' && clamped == start) {
                    start -= 1
                    continue
                }
                break
            }
            start -= 1
        }

        var contentsEnd = start
        while (contentsEnd < text.length) {
            val ch = text[contentsEnd]
            if (ch == '\n' || ch == '\r' || ch == '\u2028' || ch == '\u2029') break
            contentsEnd += 1
        }

        val lineEnd = when {
            contentsEnd >= text.length -> text.length
            text[contentsEnd] == '\r' && contentsEnd + 1 < text.length && text[contentsEnd + 1] == '\n' ->
                contentsEnd + 2
            else -> contentsEnd + 1
        }
        return Bounds(lineStart = start, contentsEnd = contentsEnd, lineEnd = lineEnd)
    }

    fun lineRangeFor(text: String, range: Utf16Range): Utf16Range {
        val startBounds = boundsAt(text, range.start)
        if (range.length == 0) return startBounds.lineRange
        val endProbe = (range.endExclusive - 1).coerceAtLeast(range.start)
        val endBounds = boundsAt(text, endProbe)
        return Utf16Range(startBounds.lineStart, endBounds.lineEnd)
    }

    private fun isNewlineChar(ch: Char): Boolean =
        ch == '\n' || ch == '\r' || ch == '\u2028' || ch == '\u2029'
}

internal object MarkdownPathUtil {
    private val EXTERNAL_SCHEMES = setOf(
        "http", "https", "mailto", "tel", "sms", "household-member", "spiti",
    )
    private val LEADING_ISO_DATE_PATTERN = Regex("""^(\d{4}-\d{2}(?:-\d{2})?)(?:[-_]+(.*))?$""")

    fun isExternalUrl(target: String): Boolean {
        val trimmed = target.trim()
        val colon = trimmed.indexOf(':')
        if (colon <= 0) return false
        val scheme = trimmed.substring(0, colon).lowercase(Locale.ROOT)
        return scheme in EXTERNAL_SCHEMES
    }

    fun isReadme(path: String): Boolean {
        val last = path.substringAfterLast('/')
        return last.equals("README.md", ignoreCase = true)
    }

    fun parentDirectory(path: String): String {
        val slash = path.lastIndexOf('/')
        return if (slash < 0) "" else path.substring(0, slash)
    }

    fun displayName(path: String): String {
        if (path.equals("README.md", ignoreCase = true)) return "Notes"
        val parts = path.split('/').filter { it.isNotEmpty() }
        val stem = if (isReadme(path) && parts.size >= 2) {
            parts[parts.size - 2]
        } else {
            val last = parts.lastOrNull() ?: path
            if (last.lowercase(Locale.ROOT).endsWith(".md")) last.dropLast(3) else last
        }
        val match = LEADING_ISO_DATE_PATTERN.matchEntire(stem)
        if (match != null) {
            val datePart = match.groupValues[1]
            val restRaw = match.groupValues[2]
            if (restRaw.isEmpty()) return datePart
            val rest = restRaw.replace('-', ' ').replace('_', ' ').trim()
            return if (rest.isEmpty()) datePart else "$datePart $rest"
        }
        val spaced = stem.replace('-', ' ').replace('_', ' ')
        if (spaced.isEmpty()) return "Untitled"
        return spaced.first().uppercaseChar() + spaced.substring(1)
    }

    fun resolveLink(rawTarget: String, fromSourcePath: String): String? {
        var target = rawTarget.trim()
        if (target.isEmpty() || isExternalUrl(target)) return null
        if (target.startsWith("<") && target.endsWith(">") && target.length >= 2) {
            target = target.substring(1, target.length - 1)
        }
        val hashIdx = target.indexOf('#')
        if (hashIdx >= 0) target = target.substring(0, hashIdx)
        val queryIdx = target.indexOf('?')
        if (queryIdx >= 0) target = target.substring(0, queryIdx)
        target = percentDecode(target)
        if (target.isEmpty() || target.contains('\\') || target.contains('\u0000')) return null

        val isRootRelative = target.startsWith("/")
        val stack = if (isRootRelative) {
            mutableListOf()
        } else {
            parentDirectory(fromSourcePath).split('/').filter { it.isNotEmpty() }.toMutableList()
        }

        val trailingSlash = target.endsWith("/")
        val parts = target.split('/').filter { it.isNotEmpty() }
        for (part in parts) {
            if (part == ".") continue
            if (part == "..") {
                if (stack.isEmpty()) return null
                stack.removeAt(stack.lastIndex)
            } else {
                if (part.startsWith(".") || part.contains(':')) return null
                stack.add(part)
            }
        }

        if (stack.isEmpty()) return "README.md"
        val last = stack.removeAt(stack.lastIndex)
        if (trailingSlash) {
            stack.add(last)
            stack.add("README.md")
        } else if (!last.lowercase(Locale.ROOT).endsWith(".md")) {
            stack.add("$last.md")
        } else {
            stack.add(last)
        }
        return normalizeNotePath(stack.joinToString("/"))
    }

    private fun normalizeNotePath(raw: String): String? {
        val trimmed = raw.trim().trimStart('/')
        if (trimmed.isEmpty() || trimmed.contains('\\') || trimmed.contains('\u0000')) return null
        val parts = trimmed.split('/')
        if (parts.any { it.isEmpty() || it == "." || it == ".." || it.startsWith(".") }) return null
        val joined = parts.joinToString("/")
        return if (joined.lowercase(Locale.ROOT).endsWith(".md")) joined else null
    }

    private fun percentDecode(input: String): String {
        if (!input.contains('%')) return input
        val out = ArrayList<Byte>(input.length)
        var i = 0
        while (i < input.length) {
            val ch = input[i]
            if (ch == '%' && i + 2 < input.length) {
                val hi = input[i + 1].digitToIntOrNull(16)
                val lo = input[i + 2].digitToIntOrNull(16)
                if (hi != null && lo != null) {
                    out.add(((hi shl 4) or lo).toByte())
                    i += 3
                    continue
                }
            }
            val utf8 = ch.toString().toByteArray(Charsets.UTF_8)
            for (b in utf8) out.add(b)
            i += 1
        }
        return String(out.toByteArray(), Charsets.UTF_8)
    }
}

enum class EditorMode {
    Reading,
    Editing,
}

enum class EditorInteractionMode(
    val allowsDocumentEditing: Boolean,
    val allowsChecklistEditing: Boolean,
    val allowsMetadataEditing: Boolean,
) {
    Locked(allowsDocumentEditing = false, allowsChecklistEditing = false, allowsMetadataEditing = false),
    Reading(allowsDocumentEditing = false, allowsChecklistEditing = true, allowsMetadataEditing = false),
    Editing(allowsDocumentEditing = true, allowsChecklistEditing = true, allowsMetadataEditing = true),
}

data class ChecklistItem(
    val id: String = newSegmentId(),
    val isChecked: Boolean,
    val title: String,
    val linkTarget: String? = null,
    val wikilinkAlias: String? = null,
    val usesWikilink: Boolean = true,
    val indentLevel: Int = 0,
) {
    fun toMarkdownLine(): String {
        val indent = "  ".repeat(maxOf(0, indentLevel))
        val box = if (isChecked) "- [x] " else "- [ ] "
        val core = if (!linkTarget.isNullOrEmpty()) {
            if (usesWikilink) {
                if (!wikilinkAlias.isNullOrEmpty()) {
                    "[[$linkTarget|$wikilinkAlias]]"
                } else {
                    "[[$linkTarget]]"
                }
            } else {
                val safeTitle = title.ifEmpty { MarkdownPathUtil.displayName(linkTarget) }
                "[$safeTitle]($linkTarget)"
            }
        } else {
            title
        }
        return "$indent$box$core"
    }
}

sealed interface NoteSegment {
    val id: String
}

data class ProseSegment(
    override val id: String = newSegmentId(),
    val markdown: String,
) : NoteSegment

data class ChecklistSegment(
    override val id: String = newSegmentId(),
    val items: List<ChecklistItem>,
) : NoteSegment

data class StandaloneImageSegment(
    override val id: String = newSegmentId(),
    val altText: String,
    val relativePath: String,
) : NoteSegment

data class EditableProse(val id: String, val range: Utf16Range) {
    fun replacing(source: String, markdown: String): Pair<String, EditableProse> =
        source.replaceRange(range.start, range.endExclusive, markdown) to
            copy(range = Utf16Range.ofLength(range.start, markdown.length))
}

data class SegmentedDocument(
    val title: String,
    val hasLeadingTitle: Boolean,
    val segments: List<NoteSegment>,
    val segmentRanges: List<Utf16Range> = emptyList(),
)

data class SegmentedEditorState(
    val document: SegmentedDocument,
    val mode: EditorMode = EditorMode.Reading,
    val isLocked: Boolean = false,
) {
    val interactionMode: EditorInteractionMode
        get() = when {
            isLocked -> EditorInteractionMode.Locked
            mode == EditorMode.Editing -> EditorInteractionMode.Editing
            else -> EditorInteractionMode.Reading
        }
}

data class WikilinkParts(
    val target: String,
    val label: String?,
)

data class MarkdownLinkParts(
    val title: String,
    val href: String,
)

data class ExtractedMemberMention(
    val cleanedText: String,
    val member: RosterMember,
)

sealed interface LeadNoteEdit {
    data object Unchanged : LeadNoteEdit
    data object Conflicting : LeadNoteEdit
    data class Replace(val source: String) : LeadNoteEdit
}

object SegmentedDocumentCodec {
    private val STANDALONE_IMAGE_REGEX = Regex("""^!\[([^\[\]\r\n]*)\]\(([^)\r\n]+)\)$""")
    private val MENTION_REGEX = Pattern.compile("""(?:^|\s)@([^\s@#]+)""")

    private data class Fence(val marker: Char, val count: Int)
    private data class OpenFenceSpan(val marker: Char, val count: Int, val startOffset: Int)

    fun parse(
        markdown: String,
        preservingIdsFrom: List<NoteSegment> = emptyList(),
        editableProse: EditableProse? = null,
    ): SegmentedDocument {
        val rawLines = markdown.split('\n')
        var title = ""
        var hasLeadingTitle = false
        var startIndex = 0

        var titleScanOffset = 0
        for ((idx, line) in rawLines.withIndex()) {
            if (editableProse?.range?.start == titleScanOffset) break
            titleScanOffset += line.length + 1
            val trimmed = line.trim()
            if (trimmed.isEmpty()) continue
            val leadingSpaces = line.takeWhile { it == ' ' }.length
            val isIndentedCode = line.startsWith("\t") || leadingSpaces >= 4
            if (!isIndentedCode && (trimmed == "#" || trimmed.startsWith("# "))) {
                title = if (trimmed == "#") "" else trimmed.substring(2).trim { it == ' ' || it == '\t' }
                hasLeadingTitle = true
                startIndex = idx + 1
                while (startIndex < rawLines.size && rawLines[startIndex].trim().isEmpty()) {
                    if (editableProse?.range?.start == titleScanOffset) break
                    titleScanOffset += rawLines[startIndex].length + 1
                    startIndex += 1
                }
            }
            break
        }

        val bodyStart = minOf(
            rawLines.take(startIndex).sumOf { it.length + 1 },
            markdown.length,
        )

        val segments = mutableListOf<NoteSegment>()
        val segmentRanges = mutableListOf<Utf16Range>()

        if (bodyStart < markdown.length) {
            val segmentText = markdown.substring(bodyStart)
            val lines = segmentText.split('\n')
            var lineOffset = bodyStart
            val proseBuffer = mutableListOf<Pair<String, Utf16Range>>()
            val checklistRanges = mutableListOf<Utf16Range>()
            val checklistBuffer = mutableListOf<ChecklistItem>()

            fun flushProse() {
                while (proseBuffer.firstOrNull()?.first?.trim { it == ' ' || it == '\t' || it == '\r' }?.isEmpty() == true) {
                    proseBuffer.removeAt(0)
                }
                while (proseBuffer.lastOrNull()?.first?.trim { it == ' ' || it == '\t' || it == '\r' }?.isEmpty() == true) {
                    proseBuffer.removeAt(proseBuffer.lastIndex)
                }
                val first = proseBuffer.firstOrNull()
                val last = proseBuffer.lastOrNull()
                if (first != null && last != null) {
                    segments.add(ProseSegment(markdown = proseBuffer.joinToString("\n") { it.first }))
                    segmentRanges.add(first.second.union(last.second))
                    proseBuffer.clear()
                }
            }

            fun flushChecklist() {
                val first = checklistRanges.firstOrNull()
                val last = checklistRanges.lastOrNull()
                if (first != null && last != null) {
                    segments.add(ChecklistSegment(items = checklistBuffer.toList()))
                    segmentRanges.add(first.union(last))
                    checklistRanges.clear()
                    checklistBuffer.clear()
                }
            }

            var activeFence: Fence? = null
            var previousLineWasBlank = true

            for ((lineIndex, line) in lines.withIndex()) {
                val range = Utf16Range.ofLength(lineOffset, line.length)
                lineOffset += range.length + 1
                val trimmed = line.trim()

                if (editableProse != null && range.start in editableProse.range.start..editableProse.range.endExclusive) {
                    if (range.start == editableProse.range.start) {
                        flushChecklist()
                        flushProse()
                        segments.add(ProseSegment(editableProse.id, editableProse.range.substring(markdown)))
                        segmentRanges.add(editableProse.range)
                    }
                    if (!editableProse.range.isEmpty) {
                        previousLineWasBlank = false
                        continue
                    }
                }

                val fence = activeFence
                if (fence != null) {
                    proseBuffer.add(line to range)
                    if (isClosingFence(trimmed, fence.marker, fence.count)) {
                        activeFence = null
                    }
                    previousLineWasBlank = false
                    continue
                }

                val opened = openingFence(trimmed)
                if (opened != null && hasMatchingClosingFence(lines, lineIndex, opened.marker, opened.count)) {
                    flushChecklist()
                    activeFence = opened
                    proseBuffer.add(line to range)
                    previousLineWasBlank = false
                    continue
                }

                val leadingSpaces = line.takeWhile { it == ' ' }.length
                val isIndentedCodeCandidate = checklistBuffer.isEmpty() &&
                    (line.startsWith("\t") || leadingSpaces >= 4) &&
                    (previousLineWasBlank || proseBuffer.isNotEmpty())

                val item = if (!isIndentedCodeCandidate) parseChecklistLine(line) else null
                val img = if (!isIndentedCodeCandidate && item == null) parseStandaloneImageLine(line) else null

                if (item != null) {
                    flushProse()
                    checklistBuffer.add(item)
                    checklistRanges.add(range)
                    previousLineWasBlank = false
                } else if (img != null) {
                    flushChecklist()
                    flushProse()
                    segments.add(StandaloneImageSegment(altText = img.first, relativePath = img.second))
                    segmentRanges.add(range)
                    previousLineWasBlank = false
                } else {
                    flushChecklist()
                    proseBuffer.add(line to range)
                    previousLineWasBlank = trimmed.isEmpty()
                }
            }

            flushChecklist()
            flushProse()
        }

        // An empty field at the end of the document has no line for the parser to visit.
        if (editableProse != null && editableProse.range.start == markdown.length &&
            segments.none { it.id == editableProse.id }
        ) {
            segments.add(ProseSegment(editableProse.id, ""))
            segmentRanges.add(editableProse.range)
        }
        val focusedId = editableProse?.id
        val reconciled = if (preservingIdsFrom.isEmpty()) {
            segments
        } else {
            val others = reconcileIds(
                from = preservingIdsFrom.filterNot { it.id == focusedId },
                into = segments.filterNot { it.id == focusedId },
            ).iterator()
            segments.map { if (it.id == focusedId) it else others.next() }
        }
        return SegmentedDocument(
            title = title,
            hasLeadingTitle = hasLeadingTitle,
            segments = reconciled,
            segmentRanges = segmentRanges,
        )
    }

    fun serialize(document: SegmentedDocument): String {
        val sections = mutableListOf<String>()
        val trimmedTitle = document.title.trim()
        if (trimmedTitle.isNotEmpty() || document.hasLeadingTitle) {
            sections.add("# $trimmedTitle")
        }
        for (segment in document.segments) {
            when (segment) {
                is ProseSegment -> {
                    val trimmed = segment.markdown.trim('\n', '\r')
                    if (trimmed.isNotEmpty()) {
                        sections.add(trimmed)
                    }
                }
                is ChecklistSegment -> {
                    if (segment.items.isNotEmpty()) {
                        sections.add(segment.items.joinToString("\n") { it.toMarkdownLine() })
                    }
                }
                is StandaloneImageSegment -> {
                    sections.add("![${segment.altText}](${segment.relativePath})")
                }
            }
        }
        if (sections.isEmpty()) return ""
        return sections.joinToString("\n\n") + "\n"
    }

    fun applyingChanges(
        from: SegmentedDocument,
        to: SegmentedDocument,
        inBody: String,
    ): String {
        val projection = parse(inBody, preservingIdsFrom = from.segments)
        val old = projection.segments
        val new = to.segments.filter { markdown(forSegment = it).isNotEmpty() }
        val ranges = projection.segmentRanges
        val newIds = new.map { it.id }.toHashSet()
        val removed = old.map { it.id }.filter { it !in newIds }.toHashSet()
        val oldById = old.indices.associateBy { old[it].id }
        val result = StringBuilder(inBody)

        fun render(segment: NoteSegment): String {
            val index = oldById[segment.id] ?: return markdown(segment)
            val raw = ranges[index].substring(inBody)
            if (old[index] == segment) return raw
            if (old[index] is ChecklistSegment && segment is ChecklistSegment) {
                val oldItems = (old[index] as ChecklistSegment).items
                val lines = raw.split('\n')
                val oldLines = HashMap<String, Pair<ChecklistItem, String>>(oldItems.size)
                for (i in oldItems.indices) {
                    if (i < lines.size) {
                        oldLines[oldItems[i].id] = oldItems[i] to lines[i]
                    }
                }
                return segment.items.joinToString("\n") { item ->
                    val beforePair = oldLines[item.id]
                    if (beforePair == null) {
                        item.toMarkdownLine()
                    } else {
                        updatingChecklistLine(beforePair.second, from = beforePair.first, to = item)
                    }
                }
            }
            return markdown(segment)
        }

        val anchors = new.mapIndexedNotNull { newIndex, segment ->
            if (segment.id in removed) return@mapIndexedNotNull null
            val oldIndex = oldById[segment.id] ?: return@mapIndexedNotNull null
            oldIndex to newIndex
        }
        val boundaries = buildList {
            add(-1 to -1)
            addAll(anchors)
            add(old.size to new.size)
        }

        for (i in boundaries.lastIndex downTo 1) {
            val (leftOld, leftNew) = boundaries[i - 1]
            val (rightOld, rightNew) = boundaries[i]
            val inserted = new.subList(leftNew + 1, rightNew).joinToString("\n\n") { render(it) }

            if (leftOld + 1 < rightOld) {
                val first = ranges[leftOld + 1]
                val last = ranges[rightOld - 1]
                var spanStart = first.start
                var spanEnd = last.endExclusive
                if (inserted.isEmpty() && rightOld < old.size) {
                    spanEnd = ranges[rightOld].start
                }
                result.replace(spanStart, spanEnd, inserted)
            } else if (inserted.isNotEmpty()) {
                when {
                    rightOld < old.size -> result.insert(ranges[rightOld].start, inserted + "\n\n")
                    leftOld >= 0 -> result.insert(ranges[leftOld].endExclusive, "\n\n" + inserted)
                    else -> {
                        val separator = when {
                            inBody.isEmpty() || inBody.endsWith("\n\n") -> ""
                            inBody.endsWith("\n") -> "\n"
                            else -> "\n\n"
                        }
                        result.append(separator + inserted + "\n")
                    }
                }
            }

            if (leftOld >= 0 && old[leftOld] != new[leftNew]) {
                val oldRange = ranges[leftOld]
                result.replace(oldRange.start, oldRange.endExclusive, render(new[leftNew]))
            }
        }

        val updated = result.toString()
        if (to.title == from.title && to.hasLeadingTitle == from.hasLeadingTitle) {
            return updated
        }
        return updatingLeadingTitleInBody(updated, to.title)
    }

    fun isChecklistSelection(selection: Utf16Range, inBody: String): Boolean {
        val doc = parse(inBody)
        return doc.segmentRanges.indices.any { index ->
            val range = doc.segmentRanges[index]
            selection.start in range.start..range.endExclusive && doc.segments[index] is ChecklistSegment
        }
    }

    fun removingProseLines(
        fromBody: String,
        blockRange: Utf16Range,
        expectedSource: String,
        lines: IntRange,
    ): String? {
        if (blockRange.endExclusive > fromBody.length) return null
        if (blockRange.substring(fromBody) != expectedSource) return null
        val sourceLines = expectedSource.split('\n')
        if (lines.isEmpty() || lines.first < 0 || lines.last >= sourceLines.size) return null
        val start = blockRange.start + sourceLines.take(lines.first).sumOf { it.length + 1 }
        val length = sourceLines.subList(lines.first, lines.last + 1).sumOf { it.length + 1 } - 1
        val removal = Utf16Lines.lineRangeFor(fromBody, Utf16Range.ofLength(start, length))
        return fromBody.substring(0, removal.start) + fromBody.substring(removal.endExclusive)
    }

    fun parseChecklistLine(line: String): ChecklistItem? {
        val leadingSpaces = line.takeWhile { it == ' ' || it == '\t' }
        val indentCount = indentColumns(leadingSpaces) / 2
        // Source ranges retain the original line ending; editable titles don't include its CR.
        val trimmed = line.substring(leadingSpaces.length).removeSuffix("\r")

        val isChecked: Boolean
        val remainder: String
        when {
            trimmed.startsWith("- [ ] ") || trimmed.startsWith("* [ ] ") || trimmed.startsWith("+ [ ] ") -> {
                isChecked = false
                remainder = trimmed.substring(6)
            }
            trimmed == "- [ ]" || trimmed == "* [ ]" || trimmed == "+ [ ]" -> {
                isChecked = false
                remainder = ""
            }
            trimmed.startsWith("- [x] ") || trimmed.startsWith("- [X] ") ||
                trimmed.startsWith("* [x] ") || trimmed.startsWith("* [X] ") ||
                trimmed.startsWith("+ [x] ") || trimmed.startsWith("+ [X] ") -> {
                isChecked = true
                remainder = trimmed.substring(6)
            }
            trimmed == "- [x]" || trimmed == "- [X]" ||
                trimmed == "* [x]" || trimmed == "* [X]" ||
                trimmed == "+ [x]" || trimmed == "+ [X]" -> {
                isChecked = true
                remainder = ""
            }
            else -> return null
        }

        parseExactWikilink(remainder)?.let { wiki ->
            return ChecklistItem(
                isChecked = isChecked,
                title = wiki.label ?: MarkdownPathUtil.displayName(wiki.target),
                linkTarget = wiki.target,
                wikilinkAlias = wiki.label,
                usesWikilink = true,
                indentLevel = maxOf(0, indentCount),
            )
        }

        parseExactMarkdownLink(remainder)?.let { mdLink ->
            return ChecklistItem(
                isChecked = isChecked,
                title = mdLink.title,
                linkTarget = mdLink.href,
                usesWikilink = false,
                indentLevel = maxOf(0, indentCount),
            )
        }

        return ChecklistItem(
            isChecked = isChecked,
            title = remainder,
            linkTarget = null,
            usesWikilink = true,
            indentLevel = maxOf(0, indentCount),
        )
    }

    fun parseExactWikilink(text: String): WikilinkParts? {
        val trimmed = text.trim { it == ' ' || it == '\t' }
        if (!trimmed.startsWith("[[") || !trimmed.endsWith("]]") || trimmed.length < 4) return null
        val inner = trimmed.substring(2, trimmed.length - 2)
        if (inner.isEmpty() || inner.contains("[[")) return null
        val bar = inner.indexOf('|')
        if (bar >= 0) {
            val target = inner.substring(0, bar).trim { it == ' ' || it == '\t' }
            val label = inner.substring(bar + 1).trim { it == ' ' || it == '\t' }
            if (target.isEmpty()) return null
            return WikilinkParts(target = target, label = label.ifEmpty { null })
        }
        return WikilinkParts(target = inner.trim { it == ' ' || it == '\t' }, label = null)
    }

    fun parseExactMarkdownLink(text: String): MarkdownLinkParts? {
        val trimmed = text.trim { it == ' ' || it == '\t' }
        if (!trimmed.startsWith("[") || !trimmed.endsWith(")")) return null
        val mid = trimmed.indexOf("](")
        if (mid < 0) return null
        val title = trimmed.substring(1, mid)
        val href = trimmed.substring(mid + 2, trimmed.length - 1)
        if (title.isEmpty() || href.isEmpty() || title.contains(']')) return null
        return MarkdownLinkParts(title = title, href = href)
    }

    fun updatingLeadingTitle(inSource: String, toTitle: String): String {
        val doc = NoteDocument(inSource)
        return doc.replacingBody(updatingLeadingTitleInBody(doc.body, toTitle))
    }

    fun updatingLeadingTitleInBody(body: String, toTitle: String): String {
        val title = "# ${toTitle.trim()}"
        val newline = if (body.contains("\r\n")) "\r\n" else "\n"
        var offset = 0
        while (offset < body.length) {
            val bounds = Utf16Lines.boundsAt(body, offset)
            val line = body.substring(bounds.lineStart, bounds.contentsEnd).trim { it == ' ' || it == '\t' }
            if (line == "#" || line.startsWith("# ")) {
                val suffix = if (bounds.lineEnd == body.length && bounds.lineEnd == bounds.contentsEnd) newline else ""
                return body.substring(0, bounds.lineStart) + title + suffix + body.substring(bounds.contentsEnd)
            }
            if (line.isNotEmpty()) {
                return body.substring(0, bounds.lineStart) + title + newline + newline + body.substring(bounds.lineStart)
            }
            if (bounds.lineEnd <= offset) break
            offset = bounds.lineEnd
        }
        val separator = if (body.isEmpty() || body.endsWith(newline)) "" else newline
        return body + separator + title + newline
    }

    fun extractLeadNoteText(fromSource: String): String {
        val body = NoteDocument(fromSource).body
        val range = leadNoteRange(parse(body)) ?: return ""
        return range.substring(body).trim()
    }

    fun leadNoteEdit(
        inSource: String,
        baseline: String,
        draft: String,
        titleFallback: String,
    ): LeadNoteEdit {
        val proposed = draft.trim()
        if (proposed == baseline) return LeadNoteEdit.Unchanged
        val current = extractLeadNoteText(inSource)
        if (proposed == current) return LeadNoteEdit.Unchanged
        if (current != baseline) return LeadNoteEdit.Conflicting
        return LeadNoteEdit.Replace(updatingLeadNoteText(inSource, titleFallback, proposed))
    }

    fun updatingLeadNoteText(inSource: String, titleFallback: String, noteText: String): String {
        val doc = NoteDocument(inSource)
        val trimmed = noteText.trim()
        val original = parse(doc.body)
        val body = if (original.hasLeadingTitle || trimmed.isEmpty()) {
            doc.body
        } else {
            updatingLeadingTitleInBody(doc.body, titleFallback)
        }
        val projection = parse(body)
        val range = leadNoteRange(projection)
        if (range != null) {
            val replacementRange = if (trimmed.isEmpty()) Utf16Lines.lineRangeFor(body, range) else range
            return doc.replacingBody(
                body.substring(0, replacementRange.start) + trimmed + body.substring(replacementRange.endExclusive)
            )
        }
        if (trimmed.isEmpty()) return inSource
        val firstLoc = projection.segmentRanges.firstOrNull()?.start
        if (firstLoc != null) {
            return doc.replacingBody(body.substring(0, firstLoc) + trimmed + "\n\n" + body.substring(firstLoc))
        }
        val separator = when {
            body.isEmpty() || body.endsWith("\n\n") -> ""
            body.endsWith("\n") -> "\n"
            else -> "\n\n"
        }
        return doc.replacingBody(body + separator + trimmed + "\n")
    }

    fun fencedCodeRanges(inText: String): List<Utf16Range> {
        if (inText.isEmpty()) return emptyList()
        val lines = inText.split('\n')
        val ranges = mutableListOf<Utf16Range>()
        var activeFence: OpenFenceSpan? = null
        var offset = 0

        for ((idx, line) in lines.withIndex()) {
            val lineEnd = offset + line.length + if (idx < lines.lastIndex) 1 else 0
            val trimmed = line.trim { it == ' ' || it == '\t' || it == '\r' }
            val fence = activeFence
            if (fence != null) {
                if (isClosingFence(trimmed, fence.marker, fence.count)) {
                    ranges.add(Utf16Range(fence.startOffset, lineEnd))
                    activeFence = null
                }
            } else {
                val opened = openingFence(trimmed)
                if (opened != null) {
                    activeFence = OpenFenceSpan(opened.marker, opened.count, offset)
                }
            }
            offset = lineEnd
        }

        activeFence?.let { fence ->
            ranges.add(Utf16Range(fence.startOffset, offset))
        }
        return ranges
    }

    fun sourceChecklistBlock(
        inBody: String,
        persistedDocument: SegmentedDocument,
        itemId: String,
    ): MarkdownBlock? {
        val projection = parse(inBody, preservingIdsFrom = persistedDocument.segments)
        for ((index, segment) in projection.segments.withIndex()) {
            if (segment !is ChecklistSegment) continue
            val row = segment.items.indexOfFirst { it.id == itemId }
            if (row < 0) continue
            val range = projection.segmentRanges[index]
            val lines = range.substring(inBody).split('\n')
            val offset = range.start + lines.take(row).sumOf { it.length + 1 }
            return MarkdownBlocks.parse(inBody).firstOrNull { it.rawRange.start == offset && it.isChecklist }
        }
        return null
    }

    fun applyingChecklistBranchEdit(
        inBody: String,
        from: MarkdownBlock,
        to: MarkdownBlock?,
    ): String? {
        val blocks = MarkdownBlocks.parse(inBody)
        val fromIdx = blocks.indexOf(from).takeIf { it >= 0 } ?: return null
        val toIdx = if (to == null) null else blocks.indexOf(to).takeIf { it >= 0 } ?: return null
        return MarkdownBlocks.editChecklistBranch(inBody, blocks, from = fromIdx, to = toIdx)
    }

    fun toggleAndSortChecklist(
        inBody: String,
        persistedDocument: SegmentedDocument,
        itemId: String,
    ): String? {
        val source = sourceChecklistBlock(inBody, persistedDocument, itemId) ?: return null
        return MarkdownBlocks.toggleAndSortChecklist(inBody, source.rawRange.start)?.body
    }

    // --- Interactive Checklist Mutations (parity with SegmentedEditorSession + MarkdownBlocks) ---

    fun updateChecklistItemTitle(
        inBody: String,
        persistedDocument: SegmentedDocument,
        itemId: String,
        newTitle: String,
    ): String? {
        val doc = parse(inBody, preservingIdsFrom = persistedDocument.segments)
        val segmentIndex = doc.segments.indexOfFirst { seg ->
            seg is ChecklistSegment && seg.items.any { it.id == itemId }
        }
        if (segmentIndex < 0) return null
        val segment = doc.segments[segmentIndex] as ChecklistSegment
        val updatedItems = segment.items.map { item ->
            if (item.id == itemId) {
                val sanitized = newTitle.replace("\r\n", " ").replace('\n', ' ')
                item.copy(title = sanitized)
            } else {
                item
            }
        }
        val edited = doc.copy(
            segments = doc.segments.toMutableList().apply {
                set(segmentIndex, segment.copy(items = updatedItems))
            }
        )
        return applyingChanges(from = doc, to = edited, inBody = inBody)
    }

    fun appendChecklistItem(
        inBody: String,
        persistedDocument: SegmentedDocument = parse(inBody),
        segmentIndex: Int? = null,
        title: String = "",
        indentLevel: Int = 0,
    ): String {
        val doc = parse(inBody, preservingIdsFrom = persistedDocument.segments)
        val targetSegmentIndex = segmentIndex ?: doc.segments.indexOfLast { it is ChecklistSegment }
        val newItem = parseChecklistLine("- [ ] $title")?.copy(indentLevel = maxOf(0, indentLevel))
            ?: ChecklistItem(isChecked = false, title = title, indentLevel = maxOf(0, indentLevel))

        val updatedSegments = doc.segments.toMutableList()
        if (targetSegmentIndex in updatedSegments.indices && updatedSegments[targetSegmentIndex] is ChecklistSegment) {
            val existing = updatedSegments[targetSegmentIndex] as ChecklistSegment
            val last = existing.items.lastOrNull()
            if (title.isEmpty() && last != null && last.linkTarget == null && last.title.trim().isEmpty()) {
                return inBody
            }
            updatedSegments[targetSegmentIndex] = existing.copy(items = existing.items + newItem)
        } else {
            updatedSegments.add(ChecklistSegment(items = listOf(newItem)))
        }
        val edited = doc.copy(segments = updatedSegments)
        return applyingChanges(from = doc, to = edited, inBody = inBody)
    }

    fun insertChecklistItemAfter(
        inBody: String,
        persistedDocument: SegmentedDocument,
        afterItemId: String,
        title: String = "",
        allowBreakoutToProse: Boolean = true,
    ): String? {
        val doc = parse(inBody, preservingIdsFrom = persistedDocument.segments)
        val segIndex = doc.segments.indexOfFirst { seg ->
            seg is ChecklistSegment && seg.items.any { it.id == afterItemId }
        }
        if (segIndex < 0) return null
        val segment = doc.segments[segIndex] as ChecklistSegment
        val idx = segment.items.indexOfFirst { it.id == afterItemId }
        val current = segment.items[idx]

        if (current.linkTarget == null && current.title.trim().isEmpty()) {
            val updatedSegments = doc.segments.toMutableList()
            val before = segment.items.subList(0, idx)
            val after = segment.items.subList(idx + 1, segment.items.size)
            val replacement = mutableListOf<NoteSegment>()
            if (before.isNotEmpty()) replacement.add(ChecklistSegment(id = segment.id, items = before))
            if (allowBreakoutToProse) {
                replacement.add(ProseSegment(markdown = current.title))
            }
            if (after.isNotEmpty()) replacement.add(ChecklistSegment(items = after))
            updatedSegments.removeAt(segIndex)
            updatedSegments.addAll(segIndex, replacement)
            return applyingChanges(from = doc, to = doc.copy(segments = updatedSegments), inBody = inBody)
        }

        val nextItem = parseChecklistLine("- [ ] $title")?.copy(indentLevel = current.indentLevel)
            ?: ChecklistItem(isChecked = false, title = title, indentLevel = current.indentLevel)
        val updatedItems = segment.items.toMutableList().apply { add(idx + 1, nextItem) }
        val updatedSegments = doc.segments.toMutableList().apply {
            set(segIndex, segment.copy(items = updatedItems))
        }
        return applyingChanges(from = doc, to = doc.copy(segments = updatedSegments), inBody = inBody)
    }

    fun deleteChecklistItem(
        inBody: String,
        persistedDocument: SegmentedDocument,
        itemId: String,
    ): String? {
        val source = sourceChecklistBlock(inBody, persistedDocument, itemId) ?: return null
        return applyingChecklistBranchEdit(inBody, from = source, to = null)
    }

    fun indentChecklistItem(
        inBody: String,
        persistedDocument: SegmentedDocument,
        itemId: String,
        delta: Int,
    ): String? {
        val doc = parse(inBody, preservingIdsFrom = persistedDocument.segments)
        val segIndex = doc.segments.indexOfFirst { seg ->
            seg is ChecklistSegment && seg.items.any { it.id == itemId }
        }
        if (segIndex < 0) return null
        val segment = doc.segments[segIndex] as ChecklistSegment
        val updatedItems = segment.items.map { item ->
            if (item.id == itemId) {
                val maxIndent = maxOf(2, item.indentLevel)
                val nextIndent = (item.indentLevel + delta).coerceIn(0, maxIndent)
                item.copy(indentLevel = nextIndent)
            } else {
                item
            }
        }
        val edited = doc.copy(
            segments = doc.segments.toMutableList().apply {
                set(segIndex, segment.copy(items = updatedItems))
            }
        )
        return applyingChanges(from = doc, to = edited, inBody = inBody)
    }

    fun reorderChecklistItem(
        inBody: String,
        persistedDocument: SegmentedDocument,
        draggedItemId: String,
        targetItemId: String,
    ): String? {
        if (draggedItemId == targetItemId) return null
        val source = sourceChecklistBlock(inBody, persistedDocument, draggedItemId) ?: return null
        val target = sourceChecklistBlock(inBody, persistedDocument, targetItemId) ?: return null
        return applyingChecklistBranchEdit(inBody, from = source, to = target)
    }

    fun extractingMemberMention(
        fromText: String,
        roster: RosterLookup?,
    ): ExtractedMemberMention? {
        if (roster == null || roster.members.isEmpty() || !fromText.contains('@')) return null
        val matcher = MENTION_REGEX.matcher(fromText)
        val matches = mutableListOf<Pair<Utf16Range, String>>()
        while (matcher.find()) {
            matches.add(Utf16Range(matcher.start(), matcher.end()) to matcher.group(1))
        }
        for ((fullRange, rawToken) in matches.asReversed()) {
            val token = rawToken.trim { it in ".,;:!?)]}" }
            if (token.isEmpty()) continue
            val member = roster.members.firstOrNull { m ->
                m.name.equals(token, ignoreCase = true) ||
                    (m.name.split(' ').firstOrNull()?.equals(token, ignoreCase = true) == true)
            }
            if (member != null) {
                val stripped = (fromText.substring(0, fullRange.start) + fromText.substring(fullRange.endExclusive))
                    .replace(Regex("""\s{2,}"""), " ")
                    .trim()
                return ExtractedMemberMention(cleanedText = stripped, member = member)
            }
        }
        return null
    }

    // --- Internal helpers ---

    private fun markdown(forSegment: NoteSegment): String = when (forSegment) {
        is ProseSegment -> forSegment.markdown
        is ChecklistSegment -> forSegment.items.joinToString("\n") { it.toMarkdownLine() }
        is StandaloneImageSegment -> "![${forSegment.altText}](${forSegment.relativePath})"
    }

    private fun updatingChecklistLine(
        line: String,
        from: ChecklistItem,
        to: ChecklistItem,
    ): String {
        if (from == to) return line
        var result = line
        if (from.title != to.title ||
            from.linkTarget != to.linkTarget ||
            from.usesWikilink != to.usesWikilink ||
            from.wikilinkAlias != to.wikilinkAlias
        ) {
            val oldIndent = result.takeWhile { it == ' ' || it == '\t' }
            val prefix = result.substring(oldIndent.length, minOf(result.length, oldIndent.length + 5))
            val renderedTo = to.toMarkdownLine()
            val dropLen = minOf(renderedTo.length, to.indentLevel * 2 + 6)
            val newContent = renderedTo.substring(dropLen)
            val cr = if (line.endsWith('\r')) "\r" else ""
            result = "$oldIndent$prefix $newContent$cr"
        }
        if (from.isChecked != to.isChecked) {
            val indentLen = result.takeWhile { it == ' ' || it == '\t' }.length
            val markIdx = indentLen + 3
            if (markIdx < result.length) {
                result = result.substring(0, markIdx) +
                    (if (to.isChecked) "x" else " ") +
                    result.substring(markIdx + 1)
            }
        }
        if (from.indentLevel != to.indentLevel) {
            val content = result.dropWhile { it == ' ' || it == '\t' }
            result = "  ".repeat(maxOf(0, to.indentLevel)) + content
        }
        return result
    }

    private fun parseStandaloneImageLine(line: String): Pair<String, String>? {
        val trimmed = line.trim()
        val match = STANDALONE_IMAGE_REGEX.matchEntire(trimmed) ?: return null
        return match.groupValues[1] to match.groupValues[2]
    }

    private fun openingFence(trimmed: String): Fence? {
        val first = trimmed.firstOrNull() ?: return null
        if (first != '`' && first != '~') return null
        val count = trimmed.takeWhile { it == first }.length
        if (count < 3) return null
        if (first == '`' && trimmed.substring(count).contains('`')) return null
        return Fence(first, count)
    }

    private fun isClosingFence(trimmed: String, marker: Char, minCount: Int): Boolean {
        if (trimmed.firstOrNull() != marker) return false
        val count = trimmed.takeWhile { it == marker }.length
        if (count < minCount) return false
        return trimmed.substring(count).trim { it == ' ' || it == '\t' }.isEmpty()
    }

    private fun hasMatchingClosingFence(
        lines: List<String>,
        afterIndex: Int,
        marker: Char,
        minCount: Int,
    ): Boolean {
        if (afterIndex + 1 >= lines.size) return false
        for (i in (afterIndex + 1) until lines.size) {
            if (isClosingFence(lines[i].trim(), marker, minCount)) return true
        }
        return false
    }

    private fun leadNoteRange(document: SegmentedDocument): Utf16Range? {
        val firstSeg = document.segments.firstOrNull() as? ProseSegment ?: return null
        val span = document.segmentRanges.firstOrNull() ?: return null
        val lines = firstSeg.markdown.split('\n')
        var offset = span.start
        for ((idx, line) in lines.withIndex()) {
            val trimmed = line.trim()
            if (openingFence(trimmed) != null) return null
            if (trimmed.isNotEmpty()) {
                if (trimmed.startsWith("#") || trimmed.startsWith("|")) return null
                if (trimmed.contains('|') && idx + 1 < lines.size && isTableDelimiterRow(lines[idx + 1])) {
                    return null
                }
                return Utf16Range.ofLength(offset, line.length)
            }
            offset += line.length + 1
        }
        return null
    }

    private fun isTableDelimiterRow(line: String): Boolean {
        val trimmed = line.trim { it == ' ' || it == '\t' }
        if (!trimmed.contains('-')) return false
        return trimmed.all { it == '|' || it == ':' || it == '-' || it == ' ' }
    }

    private fun reconcileIds(from: List<NoteSegment>, into: List<NoteSegment>): List<NoteSegment> {
        fun kindOf(seg: NoteSegment): Int = when (seg) {
            is ProseSegment -> 0
            is ChecklistSegment -> 1
            is StandaloneImageSegment -> 2
        }

        fun sameContent(a: NoteSegment, b: NoteSegment): Boolean = when {
            a is ProseSegment && b is ProseSegment -> a.markdown == b.markdown
            a is StandaloneImageSegment && b is StandaloneImageSegment ->
                a.altText == b.altText && a.relativePath == b.relativePath
            a is ChecklistSegment && b is ChecklistSegment ->
                a.items.map { it.title } == b.items.map { it.title } &&
                    a.items.map { it.linkTarget } == b.items.map { it.linkTarget }
            else -> false
        }

        fun reconcileChecklistItems(
            oldItems: List<ChecklistItem>,
            newItems: List<ChecklistItem>,
        ): List<ChecklistItem> {
            val usedOld = HashSet<Int>()
            val result = newItems.toMutableList()
            for ((newIdx, item) in newItems.withIndex()) {
                val matchIdx = oldItems.indices.firstOrNull { idx ->
                    idx !in usedOld && (
                        (item.linkTarget != null && oldItems[idx].linkTarget == item.linkTarget) ||
                            (item.linkTarget == null && oldItems[idx].linkTarget == null && oldItems[idx].title == item.title)
                        )
                }
                if (matchIdx != null) {
                    usedOld.add(matchIdx)
                    result[newIdx] = result[newIdx].copy(id = oldItems[matchIdx].id)
                }
            }
            val oldIds = oldItems.map { it.id }.toHashSet()
            for (newIdx in result.indices) {
                if (result[newIdx].id in oldIds) continue
                val matchIdx = oldItems.indices.firstOrNull { it !in usedOld }
                if (matchIdx != null) {
                    usedOld.add(matchIdx)
                    result[newIdx] = result[newIdx].copy(id = oldItems[matchIdx].id)
                }
            }
            return result
        }

        fun applyId(oldSeg: NoteSegment, newSeg: NoteSegment): NoteSegment = when {
            oldSeg is ProseSegment && newSeg is ProseSegment -> newSeg.copy(id = oldSeg.id)
            oldSeg is ChecklistSegment && newSeg is ChecklistSegment ->
                newSeg.copy(id = oldSeg.id, items = reconcileChecklistItems(oldSeg.items, newSeg.items))
            oldSeg is StandaloneImageSegment && newSeg is StandaloneImageSegment -> newSeg.copy(id = oldSeg.id)
            else -> newSeg
        }

        val usedOld = HashSet<Int>()
        val matched = arrayOfNulls<Int>(into.size)

        for ((newIdx, newSeg) in into.withIndex()) {
            val oldIdx = from.indices.firstOrNull { it !in usedOld && sameContent(from[it], newSeg) }
            if (oldIdx != null) {
                usedOld.add(oldIdx)
                matched[newIdx] = oldIdx
            }
        }
        for ((newIdx, newSeg) in into.withIndex()) {
            if (matched[newIdx] != null) continue
            val k = kindOf(newSeg)
            val oldIdx = from.indices.firstOrNull { it !in usedOld && kindOf(from[it]) == k }
            if (oldIdx != null) {
                usedOld.add(oldIdx)
                matched[newIdx] = oldIdx
            }
        }

        return into.mapIndexed { newIdx, newSeg ->
            val oldIdx = matched[newIdx]
            if (oldIdx != null) applyId(from[oldIdx], newSeg) else newSeg
        }
    }
}

sealed interface MarkdownBlockKind {
    data class Heading(val level: Int, val isImplicitTitle: Boolean) : MarkdownBlockKind
    data object Paragraph : MarkdownBlockKind
    data class Bullet(val indentLevel: Int, val marker: String) : MarkdownBlockKind
    data class Checklist(val checked: Boolean, val indentLevel: Int) : MarkdownBlockKind
    data class Ordered(val number: Int, val indentLevel: Int) : MarkdownBlockKind
    data object CodeBlock : MarkdownBlockKind
}

data class MarkdownBlock(
    val id: String,
    val kind: MarkdownBlockKind,
    val rawRange: Utf16Range,
    val lineRange: Utf16Range,
    val prefixRange: Utf16Range,
    val contentRange: Utf16Range,
    val rawText: String,
    val displayText: String,
    val linkTarget: String?,
    val isExternalLink: Boolean,
) {
    val isListItem: Boolean
        get() = kind is MarkdownBlockKind.Bullet ||
            kind is MarkdownBlockKind.Checklist ||
            kind is MarkdownBlockKind.Ordered

    val isChecklist: Boolean get() = kind is MarkdownBlockKind.Checklist
    val isChecked: Boolean get() = (kind as? MarkdownBlockKind.Checklist)?.checked == true

    val indentLevel: Int
        get() = when (kind) {
            is MarkdownBlockKind.Bullet -> kind.indentLevel
            is MarkdownBlockKind.Checklist -> kind.indentLevel
            is MarkdownBlockKind.Ordered -> kind.indentLevel
            else -> 0
        }
}

data class ItemLink(
    val label: String,
    val target: String?,
    val isExternal: Boolean,
)

data class ChecklistSortResult(
    val body: String,
    val movedFromLine: Int,
    val movedToLine: Int,
    val didReorder: Boolean,
)

object MarkdownBlocks {
    private val FENCE_REGEX = Pattern.compile("""^[ \t]{0,3}(`{3,}|~{3,})""")
    private val HEADING_REGEX = Pattern.compile("""^([ \t]{0,3})(#{1,3})([ \t]+)(.*)$""")
    private val CHECKLIST_REGEX = Pattern.compile("""^([ \t]*)([-+*])([ \t]+)\[([ xX])\](?:([ \t]+)(.*)|())$""")
    private val BULLET_REGEX = Pattern.compile("""^([ \t]*)([-+*])([ \t]+)(.*)$""")
    private val ORDERED_REGEX = Pattern.compile("""^([ \t]*)(\d+)([.)])([ \t]+)(.*)$""")
    private val MARKDOWN_LINK_FULL_REGEX = Pattern.compile("""^\[([^\[\]\r\n]+)\]\(([^)\r\n]+)\)$""")
    private val BARE_FILE_LINK_FULL_REGEX = Pattern.compile("""^\[([^\[\]\r\n]+\.md)\]$""", Pattern.CASE_INSENSITIVE)
    private val WIKILINK_FULL_REGEX = Pattern.compile("""^\\?\[\\?\[([^\[\]\r\n]+?)\\?\]\\?\]$""")
    private val ANY_MARKDOWN_LINK_REGEX = Pattern.compile("""\[([^\[\]\r\n]+)\]\(([^)\r\n]+)\)""")
    private val ANY_BARE_FILE_LINK_REGEX = Pattern.compile("""(?<!\])\[([^\[\]\r\n]+\.md)\](?!\()""", Pattern.CASE_INSENSITIVE)

    fun parse(body: String): List<MarkdownBlock> {
        if (body.isEmpty()) {
            val zero = Utf16Range(0, 0)
            return listOf(
                MarkdownBlock(
                    id = "block-0",
                    kind = MarkdownBlockKind.Heading(level = 1, isImplicitTitle = true),
                    rawRange = zero,
                    lineRange = zero,
                    prefixRange = zero,
                    contentRange = zero,
                    rawText = "",
                    displayText = "",
                    linkTarget = null,
                    isExternalLink = false,
                )
            )
        }

        val blocks = mutableListOf<MarkdownBlock>()
        var offset = 0

        while (offset < body.length) {
            val bounds = Utf16Lines.boundsAt(body, offset)
            val lineText = bounds.rawRange.substring(body)

            // Fenced code block
            val fenceMatcher = FENCE_REGEX.matcher(lineText)
            if (fenceMatcher.find()) {
                val marker = fenceMatcher.group(1)
                val blockStart = offset
                var cursor = bounds.lineEnd
                var blockContentsEnd = bounds.contentsEnd
                var blockLineEnd = bounds.lineEnd
                while (cursor < body.length) {
                    val nextBounds = Utf16Lines.boundsAt(body, cursor)
                    val sub = nextBounds.rawRange.substring(body)
                    blockContentsEnd = nextBounds.contentsEnd
                    blockLineEnd = nextBounds.lineEnd
                    cursor = nextBounds.lineEnd
                    val closeMatcher = FENCE_REGEX.matcher(sub)
                    if (closeMatcher.find()) {
                        val closeMarker = closeMatcher.group(1)
                        val rem = sub.substring(closeMatcher.end())
                        if (closeMarker.first() == marker.first() &&
                            closeMarker.length >= marker.length &&
                            rem.trim { it == ' ' || it == '\t' }.isEmpty()
                        ) {
                            break
                        }
                    }
                    if (nextBounds.lineEnd <= cursor && cursor >= body.length) break
                }
                val codeRawRange = Utf16Range(blockStart, blockContentsEnd)
                val codeLineRange = Utf16Range(blockStart, blockLineEnd)
                val raw = codeRawRange.substring(body)
                blocks.add(
                    MarkdownBlock(
                        id = "block-${blocks.size}",
                        kind = MarkdownBlockKind.CodeBlock,
                        rawRange = codeRawRange,
                        lineRange = codeLineRange,
                        prefixRange = Utf16Range(blockStart, blockStart),
                        contentRange = codeRawRange,
                        rawText = raw,
                        displayText = raw,
                        linkTarget = null,
                        isExternalLink = false,
                    )
                )
                offset = blockLineEnd
                continue
            }

            // Checklist item
            val checklistMatcher = CHECKLIST_REGEX.matcher(lineText)
            if (checklistMatcher.matches()) {
                val indentText = checklistMatcher.group(1)
                val stateChar = checklistMatcher.group(4)
                val checked = stateChar != " "
                val contentStartLocal = if (checklistMatcher.start(6) >= 0) checklistMatcher.start(6) else lineText.length
                val contentEndLocal = if (checklistMatcher.end(6) >= 0) checklistMatcher.end(6) else lineText.length
                val prefixRange = Utf16Range(offset, offset + contentStartLocal)
                val contentRange = Utf16Range(offset + contentStartLocal, offset + contentEndLocal)
                val contentText = lineText.substring(contentStartLocal, contentEndLocal)
                val link = parseItemLink(contentText)
                blocks.add(
                    MarkdownBlock(
                        id = "block-${blocks.size}",
                        kind = MarkdownBlockKind.Checklist(checked = checked, indentLevel = indentLevel(indentText)),
                        rawRange = bounds.rawRange,
                        lineRange = bounds.lineRange,
                        prefixRange = prefixRange,
                        contentRange = contentRange,
                        rawText = lineText,
                        displayText = link.label,
                        linkTarget = link.target,
                        isExternalLink = link.isExternal,
                    )
                )
                offset = bounds.lineEnd
                continue
            }

            // Bullet item
            val bulletMatcher = BULLET_REGEX.matcher(lineText)
            if (bulletMatcher.matches()) {
                val indentText = bulletMatcher.group(1)
                val marker = bulletMatcher.group(2)
                val contentStartLocal = bulletMatcher.start(4)
                val contentEndLocal = bulletMatcher.end(4)
                val prefixRange = Utf16Range(offset, offset + contentStartLocal)
                val contentRange = Utf16Range(offset + contentStartLocal, offset + contentEndLocal)
                val contentText = lineText.substring(contentStartLocal, contentEndLocal)
                val link = parseItemLink(contentText)
                blocks.add(
                    MarkdownBlock(
                        id = "block-${blocks.size}",
                        kind = MarkdownBlockKind.Bullet(indentLevel = indentLevel(indentText), marker = marker),
                        rawRange = bounds.rawRange,
                        lineRange = bounds.lineRange,
                        prefixRange = prefixRange,
                        contentRange = contentRange,
                        rawText = lineText,
                        displayText = link.label,
                        linkTarget = link.target,
                        isExternalLink = link.isExternal,
                    )
                )
                offset = bounds.lineEnd
                continue
            }

            // Ordered item
            val orderedMatcher = ORDERED_REGEX.matcher(lineText)
            if (orderedMatcher.matches()) {
                val indentText = orderedMatcher.group(1)
                val number = orderedMatcher.group(2).toIntOrNull() ?: 1
                val contentStartLocal = orderedMatcher.start(5)
                val contentEndLocal = orderedMatcher.end(5)
                val prefixRange = Utf16Range(offset, offset + contentStartLocal)
                val contentRange = Utf16Range(offset + contentStartLocal, offset + contentEndLocal)
                val contentText = lineText.substring(contentStartLocal, contentEndLocal)
                val link = parseItemLink(contentText)
                blocks.add(
                    MarkdownBlock(
                        id = "block-${blocks.size}",
                        kind = MarkdownBlockKind.Ordered(number = number, indentLevel = indentLevel(indentText)),
                        rawRange = bounds.rawRange,
                        lineRange = bounds.lineRange,
                        prefixRange = prefixRange,
                        contentRange = contentRange,
                        rawText = lineText,
                        displayText = link.label,
                        linkTarget = link.target,
                        isExternalLink = link.isExternal,
                    )
                )
                offset = bounds.lineEnd
                continue
            }

            // Explicit Markdown heading
            val headingMatcher = HEADING_REGEX.matcher(lineText)
            if (headingMatcher.matches()) {
                val hashesLen = headingMatcher.end(2) - headingMatcher.start(2)
                val contentStartLocal = headingMatcher.start(4)
                val contentEndLocal = headingMatcher.end(4)
                val prefixRange = Utf16Range(offset, offset + contentStartLocal)
                val contentRange = Utf16Range(offset + contentStartLocal, offset + contentEndLocal)
                val contentText = lineText.substring(contentStartLocal, contentEndLocal)
                blocks.add(
                    MarkdownBlock(
                        id = "block-${blocks.size}",
                        kind = MarkdownBlockKind.Heading(level = hashesLen, isImplicitTitle = false),
                        rawRange = bounds.rawRange,
                        lineRange = bounds.lineRange,
                        prefixRange = prefixRange,
                        contentRange = contentRange,
                        rawText = lineText,
                        displayText = contentText,
                        linkTarget = null,
                        isExternalLink = false,
                    )
                )
                offset = bounds.lineEnd
                continue
            }

            blocks.add(
                MarkdownBlock(
                    id = "block-${blocks.size}",
                    kind = MarkdownBlockKind.Paragraph,
                    rawRange = bounds.rawRange,
                    lineRange = bounds.lineRange,
                    prefixRange = Utf16Range(offset, offset),
                    contentRange = bounds.rawRange,
                    rawText = lineText,
                    displayText = lineText,
                    linkTarget = null,
                    isExternalLink = false,
                )
            )
            if (bounds.lineEnd <= offset) break
            offset = bounds.lineEnd
        }

        if (body.endsWith("\n")) {
            val endLoc = body.length
            val endRange = Utf16Range(endLoc, endLoc)
            blocks.add(
                MarkdownBlock(
                    id = "block-${blocks.size}",
                    kind = MarkdownBlockKind.Paragraph,
                    rawRange = endRange,
                    lineRange = endRange,
                    prefixRange = endRange,
                    contentRange = endRange,
                    rawText = "",
                    displayText = "",
                    linkTarget = null,
                    isExternalLink = false,
                )
            )
        }

        return blocks
    }

    fun parseItemLink(content: String): ItemLink {
        val trimmed = content.trim { it == ' ' || it == '\t' }

        val mdMatch = MARKDOWN_LINK_FULL_REGEX.matcher(trimmed)
        if (mdMatch.matches()) {
            val label = mdMatch.group(1)
            val target = mdMatch.group(2).removeSurrounding("<", ">")
            if (target.lowercase(Locale.ROOT).startsWith("household-member:")) {
                return ItemLink(label = content, target = null, isExternal = false)
            }
            return ItemLink(label = label, target = target, isExternal = MarkdownPathUtil.isExternalUrl(target))
        }

        val bareMatch = BARE_FILE_LINK_FULL_REGEX.matcher(trimmed)
        if (bareMatch.matches()) {
            val target = bareMatch.group(1)
            return ItemLink(label = MarkdownPathUtil.displayName(target), target = target, isExternal = false)
        }

        val wikiMatch = WIKILINK_FULL_REGEX.matcher(trimmed)
        if (wikiMatch.matches()) {
            val inner = wikiMatch.group(1)
            val parts = inner.split('|', limit = 2)
            val rawTarget = parts[0].substringBefore('#').trim { it == ' ' || it == '\t' }
            if (rawTarget.isEmpty() || rawTarget.contains(':')) {
                return ItemLink(label = content, target = null, isExternal = false)
            }
            val target = if (rawTarget.lowercase(Locale.ROOT).endsWith(".md")) rawTarget else "$rawTarget.md"
            val label = if (parts.size == 2) {
                val explicit = parts[1].trim { it == ' ' || it == '\t' }
                explicit.ifEmpty { MarkdownPathUtil.displayName(target) }
            } else {
                MarkdownPathUtil.displayName(target)
            }
            return ItemLink(label = label, target = target, isExternal = false)
        }

        return ItemLink(label = content, target = null, isExternal = false)
    }

    fun extractLinkedWorkspacePaths(fromBody: String, sourcePath: String): Set<String> {
        val linked = LinkedHashSet<String>()
        val mdMatcher = ANY_MARKDOWN_LINK_REGEX.matcher(fromBody)
        while (mdMatcher.find()) {
            val target = mdMatcher.group(2)
            MarkdownPathUtil.resolveLink(target, sourcePath)?.let { linked.add(it) }
        }
        val bareMatcher = ANY_BARE_FILE_LINK_REGEX.matcher(fromBody)
        while (bareMatcher.find()) {
            val target = bareMatcher.group(1)
            MarkdownPathUtil.resolveLink(target, sourcePath)?.let { linked.add(it) }
        }
        return linked
    }

    fun toggleChecklist(inBody: String, block: MarkdownBlock): String {
        val kind = block.kind as? MarkdownBlockKind.Checklist ?: return inBody
        val prefix = block.prefixRange.substring(inBody)
        val updated = if (kind.checked) {
            prefix.replace("[x]", "[ ]", ignoreCase = true)
        } else {
            prefix.replace("[ ]", "[x]")
        }
        return inBody.substring(0, block.prefixRange.start) + updated + inBody.substring(block.prefixRange.endExclusive)
    }

    fun promoteItemToLink(inBody: String, block: MarkdownBlock, relativeLink: String): String {
        if (!block.isListItem) return inBody
        val label = block.displayText.trim()
        val safeLabel = label.ifEmpty { MarkdownPathUtil.displayName(relativeLink) }
        val escapedLabel = safeLabel.replace("[", "\\[").replace("]", "\\]")
        val replacement = "[$escapedLabel]($relativeLink)"
        return inBody.substring(0, block.contentRange.start) + replacement + inBody.substring(block.contentRange.endExclusive)
    }

    fun updateBlockText(inBody: String, block: MarkdownBlock, newDisplayText: String): String {
        val sanitized = newDisplayText.replace("\r\n", " ").replace('\n', ' ')
        val replacement = if (block.linkTarget != null && block.isListItem) {
            if (sanitized.trim { it == ' ' || it == '\t' }.isEmpty()) "" else "[$sanitized](${block.linkTarget})"
        } else {
            sanitized
        }
        return inBody.substring(0, block.contentRange.start) + replacement + inBody.substring(block.contentRange.endExclusive)
    }

    fun replaceLinePrefix(inBody: String, block: MarkdownBlock, withPrefix: String): String =
        inBody.substring(0, block.prefixRange.start) + withPrefix + inBody.substring(block.prefixRange.endExclusive)

    fun handleReturn(inBody: String, blockIndex: Int, splitOffsetInContent: Int): Pair<String, Int> {
        val blocks = parse(inBody)
        if (blockIndex !in blocks.indices) return inBody to blockIndex
        val block = blocks[blockIndex]

        if (block.isListItem &&
            block.displayText.trim { it == ' ' || it == '\t' }.isEmpty() &&
            block.linkTarget == null
        ) {
            val updated = inBody.substring(0, block.prefixRange.start) + inBody.substring(block.prefixRange.endExclusive)
            return updated to blockIndex
        }

        val clampedOffset = splitOffsetInContent.coerceIn(0, block.contentRange.length)
        val splitPoint = block.contentRange.start + clampedOffset
        val indent = "  ".repeat(block.indentLevel)
        val nextPrefix = when (val k = block.kind) {
            is MarkdownBlockKind.Bullet -> "$indent${k.marker} "
            is MarkdownBlockKind.Checklist -> "$indent- [ ] "
            is MarkdownBlockKind.Ordered -> "$indent${k.number + 1}. "
            else -> ""
        }
        val updated = inBody.substring(0, splitPoint) + "\n" + nextPrefix + inBody.substring(splitPoint)
        return updated to (blockIndex + 1)
    }

    fun handleBackspaceAtStart(inBody: String, blockIndex: Int): Pair<String, Int> {
        val blocks = parse(inBody)
        if (blockIndex !in blocks.indices) return inBody to blockIndex
        val block = blocks[blockIndex]
        if (block.prefixRange.length > 0) {
            val updated = inBody.substring(0, block.prefixRange.start) + inBody.substring(block.prefixRange.endExclusive)
            return updated to blockIndex
        }
        if (blockIndex <= 0) return inBody to 0
        val prev = blocks[blockIndex - 1]
        if (block.rawRange.start <= prev.rawRange.endExclusive) return inBody to (blockIndex - 1)
        val updated = inBody.substring(0, prev.rawRange.endExclusive) + inBody.substring(block.rawRange.start)
        return updated to (blockIndex - 1)
    }

    fun indentBlock(outdent: Boolean, inBody: String, blockIndex: Int): String {
        val blocks = parse(inBody)
        if (blockIndex !in blocks.indices) return inBody
        val block = blocks[blockIndex]
        if (!block.isListItem) return inBody
        val lineStart = block.rawRange.start
        if (outdent) {
            val lineText = block.rawText
            val removeLen = when {
                lineText.startsWith("\t") -> 1
                lineText.startsWith("  ") -> 2
                lineText.startsWith(" ") -> 1
                else -> 0
            }
            if (removeLen == 0) return inBody
            return inBody.substring(0, lineStart) + inBody.substring(lineStart + removeLen)
        }
        return inBody.substring(0, lineStart) + "  " + inBody.substring(lineStart)
    }

    fun subtreeRange(atIndex: Int, blocks: List<MarkdownBlock>): IntRange {
        if (atIndex !in blocks.indices) return IntRange.EMPTY
        if (!blocks[atIndex].isListItem) return atIndex..atIndex
        val baseIndent = blocks[atIndex].indentLevel
        var end = atIndex + 1
        while (end < blocks.size && blocks[end].isListItem && blocks[end].indentLevel > baseIndent) {
            end += 1
        }
        return atIndex until end
    }

    fun moveSubtree(fromSourceIndex: Int, toDestinationIndex: Int, inBody: String): String? {
        val blocks = parse(inBody)
        if (fromSourceIndex !in blocks.indices || !blocks[fromSourceIndex].isListItem) return null
        val sub = subtreeRange(fromSourceIndex, blocks)
        val hasSyntheticTrailing = inBody.endsWith("\n") &&
            blocks.lastOrNull()?.kind == MarkdownBlockKind.Paragraph &&
            blocks.lastOrNull()?.rawText.isNullOrEmpty()
        val contentCount = if (hasSyntheticTrailing) blocks.size - 1 else blocks.size
        if (toDestinationIndex !in 0 until contentCount) return null
        if (toDestinationIndex in sub) return null

        val insertBefore = if (toDestinationIndex > sub.first) {
            if (blocks[toDestinationIndex].isListItem) {
                minOf(contentCount, subtreeRange(toDestinationIndex, blocks).last + 1)
            } else {
                toDestinationIndex + 1
            }
        } else {
            toDestinationIndex
        }

        if (insertBefore == sub.first || insertBefore == sub.last + 1) return null

        val rawBlocks = blocks.take(contentCount).map { it.rawText }.toMutableList()
        val moved = rawBlocks.subList(sub.first, sub.last + 1).toList()
        val subCount = sub.last - sub.first + 1
        rawBlocks.subList(sub.first, sub.last + 1).clear()
        val adjustedInsert = if (insertBefore > sub.first) insertBefore - subCount else insertBefore
        rawBlocks.addAll(adjustedInsert, moved)
        var result = rawBlocks.joinToString("\n")
        if (hasSyntheticTrailing) result += "\n"
        return if (result == inBody) null else result
    }

    fun moveSubtreeByStep(atSourceIndex: Int, delta: Int, inBody: String): Pair<String, Int>? {
        if (delta == 0) return null
        val blocks = parse(inBody)
        if (atSourceIndex !in blocks.indices || !blocks[atSourceIndex].isListItem) return null
        val sub = subtreeRange(atSourceIndex, blocks)
        val hasSyntheticTrailing = inBody.endsWith("\n") &&
            blocks.lastOrNull()?.kind == MarkdownBlockKind.Paragraph &&
            blocks.lastOrNull()?.rawText.isNullOrEmpty()
        val contentCount = if (hasSyntheticTrailing) blocks.size - 1 else blocks.size

        if (delta < 0) {
            if (atSourceIndex <= 0) return null
            val baseIndent = blocks[atSourceIndex].indentLevel
            var target = atSourceIndex - 1
            while (target > 0 && blocks[target].isListItem && blocks[target].indentLevel > baseIndent) {
                target -= 1
            }
            if (!blocks[target].isListItem) return null
            val updated = moveSubtree(atSourceIndex, target, inBody) ?: return null
            return updated to target
        }

        val nextIndex = sub.last + 1
        if (nextIndex >= contentCount || !blocks[nextIndex].isListItem) return null
        val nextSub = subtreeRange(nextIndex, blocks)
        val nextSubCount = nextSub.last - nextSub.first + 1
        val updated = moveSubtree(atSourceIndex, nextIndex, inBody) ?: return null
        return updated to (atSourceIndex + nextSubCount)
    }

    fun toggleAndSortChecklist(inBody: String, atLineLocation: Int): ChecklistSortResult? {
        val blocks = parse(inBody)
        val hasSyntheticTrailing = inBody.endsWith("\n") &&
            blocks.lastOrNull()?.kind == MarkdownBlockKind.Paragraph &&
            blocks.lastOrNull()?.rawText.isNullOrEmpty()
        val contentCount = if (hasSyntheticTrailing) blocks.size - 1 else blocks.size
        val toggledIndex = (0 until contentCount).firstOrNull { blocks[it].rawRange.start == atLineLocation }
            ?: return null
        val toggledKind = blocks[toggledIndex].kind as? MarkdownBlockKind.Checklist ?: return null

        val wasChecked = toggledKind.checked
        val targetIndent = toggledKind.indentLevel
        val newChecked = !wasChecked
        val rawLines = blocks.take(contentCount).map { it.rawText }.toMutableList()
        val originalLine = rawLines[toggledIndex]
        val bracketToken = if (wasChecked) "[x]" else "[ ]"
        val bracketIdx = originalLine.indexOf(bracketToken, ignoreCase = true)
        if (bracketIdx < 0) return null
        rawLines[toggledIndex] = originalLine.substring(0, bracketIdx) +
            (if (newChecked) "[x]" else "[ ]") +
            originalLine.substring(bracketIdx + 3)

        var runStart = toggledIndex
        while (runStart > 0) {
            val prev = blocks[runStart - 1]
            if (prev.isListItem && prev.indentLevel > targetIndent) {
                runStart -= 1
            } else if (prev.kind is MarkdownBlockKind.Checklist && prev.kind.indentLevel == targetIndent) {
                runStart -= 1
            } else {
                break
            }
        }
        while (runStart < toggledIndex) {
            val k = blocks[runStart].kind
            if (k is MarkdownBlockKind.Checklist && k.indentLevel == targetIndent) break
            runStart += 1
        }

        var runEnd = toggledIndex
        while (runEnd < contentCount) {
            val cur = blocks[runEnd]
            if (cur.kind is MarkdownBlockKind.Checklist && cur.kind.indentLevel == targetIndent) {
                runEnd = minOf(contentCount, subtreeRange(runEnd, blocks).last + 1)
            } else {
                break
            }
        }

        data class Group(
            val startIndex: Int,
            val lines: List<String>,
            val isChecked: Boolean,
            val isToggled: Boolean,
        )

        val groups = mutableListOf<Group>()
        var cursor = runStart
        while (cursor < runEnd) {
            val sub = subtreeRange(cursor, blocks)
            val clampedEnd = minOf(sub.last + 1, runEnd)
            val isToggled = cursor == toggledIndex
            val checked = when {
                isToggled -> newChecked
                blocks[cursor].kind is MarkdownBlockKind.Checklist ->
                    (blocks[cursor].kind as MarkdownBlockKind.Checklist).checked
                else -> false
            }
            groups.add(
                Group(
                    startIndex = cursor,
                    lines = rawLines.subList(cursor, clampedEnd).toList(),
                    isChecked = checked,
                    isToggled = isToggled,
                )
            )
            cursor = clampedEnd
        }

        val unchecked = groups.filter { !it.isChecked && !it.isToggled }.toMutableList()
        val checked = groups.filter { it.isChecked && !it.isToggled }.toMutableList()
        groups.firstOrNull { it.isToggled }?.let { toggledGroup ->
            if (newChecked) checked.add(toggledGroup) else unchecked.add(toggledGroup)
        }
        val ordered = unchecked + checked
        val didReorder = ordered.map { it.startIndex } != groups.map { it.startIndex }

        val reorderedLines = ordered.flatMap { it.lines }
        rawLines.subList(runStart, runEnd).clear()
        rawLines.addAll(runStart, reorderedLines)

        var newToggledBlockIndex = runStart
        for (g in ordered) {
            if (g.isToggled) break
            newToggledBlockIndex += g.lines.size
        }

        var result = rawLines.joinToString("\n")
        if (hasSyntheticTrailing) result += "\n"

        var newLineLocation = 0
        for (idx in 0 until newToggledBlockIndex) {
            newLineLocation += rawLines[idx].length + 1
        }
        return ChecklistSortResult(
            body = result,
            movedFromLine = atLineLocation,
            movedToLine = newLineLocation,
            didReorder = didReorder,
        )
    }

    class ListStructure(blocks: List<MarkdownBlock>) {
        val parents = HashMap<Int, Int?>()
        private val runs = HashMap<Int, Int>()
        private val ends = HashMap<Int, Int>()
        private val columns = HashMap<Int, Int>()

        init {
            val stack = mutableListOf<Int>()
            var run = 0
            for ((index, block) in blocks.withIndex()) {
                val indent = block.rawText.takeWhile { it == ' ' || it == '\t' }
                val column = indentColumns(indent)
                if (indent.length == block.rawText.length) continue

                while (stack.isNotEmpty() && column <= (columns[stack.last()] ?: 0)) {
                    stack.removeAt(stack.lastIndex)
                }
                if (!block.isListItem && stack.isEmpty()) run += 1
                for (ancestor in stack) ends[ancestor] = index
                if (block.isListItem) {
                    parents[index] = stack.lastOrNull()
                    runs[index] = run
                    columns[index] = column
                    ends[index] = index
                    stack.add(index)
                }
            }
        }

        fun areSiblings(lhs: Int, rhs: Int): Boolean =
            lhs != rhs &&
                parents[lhs] == parents[rhs] &&
                runs[lhs] == runs[rhs] &&
                columns[lhs] == columns[rhs]

        fun end(of: Int): Int = ends[of] ?: of

        fun siblingGroup(index: Int): String =
            "${runs[index] ?: 0}:${parents[index] ?: -1}:${columns[index] ?: 0}"
    }

    fun editChecklistBranch(
        inBody: String,
        blocks: List<MarkdownBlock>,
        from: Int,
        to: Int?,
    ): String? {
        if (from !in blocks.indices) return null
        val structure = ListStructure(blocks)
        val start = blocks[from].rawRange.start
        val end = blocks[structure.end(from)].rawRange.endExclusive
        val after = blocks[structure.end(from)].lineRange.endExclusive
        if (to != null) {
            if (to !in blocks.indices || !structure.areSiblings(from, to)) return null
            val branch = inBody.substring(start, end)
            if (from < to) {
                val separator = inBody.substring(end, after)
                val targetEnd = blocks[structure.end(to)].rawRange.endExclusive
                val crossedText = inBody.substring(after, targetEnd)
                return inBody.substring(0, start) + crossedText + separator + branch + inBody.substring(targetEnd)
            }
            val targetStart = blocks[to].rawRange.start
            val previousEnd = blocks[from - 1].rawRange.endExclusive
            val separator = inBody.substring(previousEnd, start)
            val crossedText = inBody.substring(targetStart, previousEnd)
            return inBody.substring(0, targetStart) + branch + separator + crossedText + inBody.substring(end)
        }
        return inBody.substring(0, start) + inBody.substring(after)
    }

    private fun indentLevel(indent: String): Int = indentColumns(indent) / 2
}

data class MarkdownEdit(
    val range: Utf16Range,
    val replacement: String,
    val selection: Utf16Range,
) {
    fun applyTo(text: String): String =
        text.substring(0, range.start) + replacement + text.substring(range.endExclusive)
}

sealed interface AutocompleteTrigger {
    val range: Utf16Range
    val query: String

    data class Mention(override val query: String, override val range: Utf16Range) : AutocompleteTrigger
    data class Hashtag(override val query: String, override val range: Utf16Range) : AutocompleteTrigger
    data class Wikilink(override val query: String, override val range: Utf16Range) : AutocompleteTrigger

    companion object {
        fun detect(text: String, caretLocation: Int): AutocompleteTrigger? {
            if (caretLocation <= 0 || caretLocation > text.length) return null
            val lastNl = text.lastIndexOf('\n', caretLocation - 1)
            val lineStart = if (lastNl >= 0) lastNl + 1 else 0
            val currentLine = text.substring(lineStart, caretLocation)
            if (currentLine.isEmpty()) return null

            // Check for open `[[...` wikilink before caret on current line
            val wikiOpen = currentLine.lastIndexOf("[[")
            if (wikiOpen >= 0) {
                val afterOpen = currentLine.substring(wikiOpen + 2)
                if (!afterOpen.contains("]]") && !afterOpen.contains('\n')) {
                    return Wikilink(
                        query = afterOpen,
                        range = Utf16Range(lineStart + wikiOpen, caretLocation),
                    )
                }
            }

            var tokenStart = currentLine.length
            while (tokenStart > 0) {
                val ch = currentLine[tokenStart - 1]
                if (ch == ' ' || ch == '\t' || ch == '\u2028' || ch == '\uFFFC') break
                tokenStart -= 1
            }
            val tokenLen = currentLine.length - tokenStart
            if (tokenLen < 1) return null
            val token = currentLine.substring(tokenStart)
            val fullRange = Utf16Range(lineStart + tokenStart, caretLocation)

            if (token.startsWith("@")) {
                val query = token.substring(1)
                if (query.contains('@')) return null
                return Mention(query = query, range = fullRange)
            }
            if (token.startsWith("#")) {
                val query = token.substring(1)
                if (query.startsWith("#")) return null
                return Hashtag(query = query, range = fullRange)
            }
            return null
        }
    }
}

class NoteMarkdown(val source: String) {
    sealed interface ListKind {
        data object Bullet : ListKind {
            override val prefix: String = "- "
            override val nextPrefix: String = "- "
        }

        data class Checklist(val checked: Boolean) : ListKind {
            override val prefix: String get() = if (checked) "- [x] " else "- [ ] "
            override val nextPrefix: String get() = "- [ ] "
        }

        data class Ordered(val number: Int) : ListKind {
            override val prefix: String get() = "$number. "
            override val nextPrefix: String get() = "${number + 1}. "
        }

        val prefix: String
        val nextPrefix: String

        fun matches(other: ListKind): Boolean = when (this) {
            is Bullet -> other is Bullet
            is Checklist -> other is Checklist
            is Ordered -> other is Ordered
        }
    }

    data class ListItem(
        val indent: Utf16Range,
        val indentLevel: Int,
        val marker: Utf16Range,
        val prefix: Utf16Range,
        val state: Utf16Range?,
        val kind: ListKind,
        val line: Utf16Range,
        val content: Utf16Range,
        val label: String,
    )

    data class Heading(
        val level: Int,
        val marker: Utf16Range,
        val content: Utf16Range,
        val line: Utf16Range,
    )

    data class ImageSpan(
        val fullRange: Utf16Range,
        val lineRange: Utf16Range,
        val alt: String,
        val target: String,
        val isStandaloneLine: Boolean,
    )

    data class LinkSpan(
        val fullRange: Utf16Range,
        val labelRange: Utf16Range,
        val target: String,
        val isExternal: Boolean,
        val isBareFileLink: Boolean,
        val lineLocation: Int,
    )

    data class StyledSpan(
        val fullRange: Utf16Range,
        val contentRange: Utf16Range,
    )

    data class MentionSpan(
        val fullRange: Utf16Range,
        val labelRange: Utf16Range,
    )

    data class MentionQuery(
        val range: Utf16Range,
        val text: String,
    )

    data class ActiveFormats(
        val headingLevel: Int?,
        val isBold: Boolean,
        val isBullet: Boolean,
        val isChecklist: Boolean,
        val isOrdered: Boolean,
    )

    data class ListAppendResult(
        val markdown: String,
        val selection: Utf16Range,
    )

    val listItems: List<ListItem>
    val headings: List<Heading>
    val boldSpans: List<StyledSpan>
    val italicSpans: List<StyledSpan>
    val codeSpans: List<Utf16Range>
    val mentionSpans: List<MentionSpan>
    val imageSpans: List<ImageSpan>
    val linkSpans: List<LinkSpan>
    internal val literalRanges: List<Utf16Range>

    init {
        val (foundLiterals, foundCodeSpans) = findLiteralRanges(source)
        literalRanges = foundLiterals
        codeSpans = foundCodeSpans

        fun isLit(range: Utf16Range): Boolean = literalRanges.any { it.intersects(range) }

        val items = mutableListOf<ListItem>()
        val uMatcher = UNORDERED_LIST_PATTERN.matcher(source)
        while (uMatcher.find()) {
            val full = Utf16Range(uMatcher.start(), uMatcher.end())
            if (isLit(full)) continue
            val indent = Utf16Range(uMatcher.start(1), uMatcher.end(1))
            val indentLevel = computeIndentLevel(indent.substring(source))
            val bullet = Utf16Range(uMatcher.start(2), uMatcher.end(2))
            val prefix = Utf16Range(bullet.start, full.endExclusive)
            val stateStart = uMatcher.start(4)
            val state = if (stateStart >= 0) Utf16Range(stateStart, uMatcher.end(4)) else null
            val marker = if (state != null) Utf16Range(bullet.start, state.endExclusive + 1) else bullet
            val kind = if (state != null) {
                ListKind.Checklist(state.substring(source) != " ")
            } else {
                ListKind.Bullet
            }
            val bounds = Utf16Lines.boundsAt(source, full.start)
            val line = Utf16Range(full.start, bounds.lineEnd)
            val content = Utf16Range(full.endExclusive, maxOf(full.endExclusive, bounds.contentsEnd))
            items.add(
                ListItem(
                    indent = indent,
                    indentLevel = indentLevel,
                    marker = marker,
                    prefix = prefix,
                    state = state,
                    kind = kind,
                    line = line,
                    content = content,
                    label = content.substring(source),
                )
            )
        }

        val oMatcher = ORDERED_LIST_PATTERN.matcher(source)
        while (oMatcher.find()) {
            val full = Utf16Range(oMatcher.start(), oMatcher.end())
            if (isLit(full)) continue
            val indent = Utf16Range(oMatcher.start(1), oMatcher.end(1))
            val indentLevel = computeIndentLevel(indent.substring(source))
            val digits = Utf16Range(oMatcher.start(2), oMatcher.end(2))
            val number = digits.substring(source).toIntOrNull() ?: 1
            val marker = Utf16Range(digits.start, oMatcher.end(3))
            val prefix = Utf16Range(digits.start, full.endExclusive)
            val bounds = Utf16Lines.boundsAt(source, full.start)
            val line = Utf16Range(full.start, bounds.lineEnd)
            val content = Utf16Range(full.endExclusive, maxOf(full.endExclusive, bounds.contentsEnd))
            items.add(
                ListItem(
                    indent = indent,
                    indentLevel = indentLevel,
                    marker = marker,
                    prefix = prefix,
                    state = null,
                    kind = ListKind.Ordered(number),
                    line = line,
                    content = content,
                    label = content.substring(source),
                )
            )
        }
        items.sortBy { it.line.start }
        listItems = items

        val foundHeadings = mutableListOf<Heading>()
        val hMatcher = HEADING_PATTERN.matcher(source)
        while (hMatcher.find()) {
            val full = Utf16Range(hMatcher.start(), hMatcher.end())
            if (isLit(full)) continue
            val hashes = Utf16Range(hMatcher.start(2), hMatcher.end(2))
            val spaceEnd = hMatcher.end(3)
            val content = Utf16Range(hMatcher.start(4), hMatcher.end(4))
            val marker = Utf16Range(hashes.start, spaceEnd)
            val bounds = Utf16Lines.boundsAt(source, full.start)
            val line = Utf16Range(full.start, bounds.lineEnd)
            foundHeadings.add(Heading(level = hashes.length, marker = marker, content = content, line = line))
        }
        headings = foundHeadings

        val foundMentions = mutableListOf<MentionSpan>()
        val mMatcher = MENTION_PATTERN.matcher(source)
        while (mMatcher.find()) {
            val full = Utf16Range(mMatcher.start(), mMatcher.end())
            if (!isLit(full)) {
                foundMentions.add(MentionSpan(full, Utf16Range(mMatcher.start(1), mMatcher.end(1))))
            }
        }
        mentionSpans = foundMentions
        fun overlapsMention(range: Utf16Range) = mentionSpans.any { it.fullRange.intersects(range) }

        val detectedImages = mutableListOf<ImageSpan>()
        val imgMatcher = MARKDOWN_IMAGE_PATTERN.matcher(source)
        while (imgMatcher.find()) {
            val full = Utf16Range(imgMatcher.start(), imgMatcher.end())
            if (isLit(full) || overlapsMention(full)) continue
            val alt = if (imgMatcher.start(1) >= 0) imgMatcher.group(1) else "Photo"
            val target = imgMatcher.group(2).trim { it == ' ' || it == '\t' }
            val lineRange = Utf16Lines.lineRangeFor(source, Utf16Range(full.start, full.start))
            val trimmedLine = lineRange.substring(source).trim()
            val rawImage = full.substring(source)
            detectedImages.add(
                ImageSpan(
                    fullRange = full,
                    lineRange = lineRange,
                    alt = alt.ifEmpty { "Photo" },
                    target = target,
                    isStandaloneLine = trimmedLine == rawImage,
                )
            )
        }
        imageSpans = detectedImages
        fun overlapsImage(range: Utf16Range) = imageSpans.any { it.fullRange.intersects(range) }

        val detectedLinks = mutableListOf<LinkSpan>()
        val linkMatcher = MARKDOWN_LINK_PATTERN.matcher(source)
        while (linkMatcher.find()) {
            val full = Utf16Range(linkMatcher.start(), linkMatcher.end())
            if (isLit(full) || overlapsMention(full) || overlapsImage(full)) continue
            val target = linkMatcher.group(2).trim { it == ' ' || it == '\t' }
            if (target.startsWith("household-member:")) continue
            val lower = target.lowercase(Locale.ROOT)
            val isExternal = lower.startsWith("http://") || lower.startsWith("https://") || lower.startsWith("mailto:")
            val lineRange = Utf16Lines.lineRangeFor(source, Utf16Range(full.start, full.start))
            detectedLinks.add(
                LinkSpan(
                    fullRange = full,
                    labelRange = Utf16Range(linkMatcher.start(1), linkMatcher.end(1)),
                    target = target,
                    isExternal = isExternal,
                    isBareFileLink = false,
                    lineLocation = lineRange.start,
                )
            )
        }

        val bareMatcher = BARE_FILE_LINK_PATTERN.matcher(source)
        while (bareMatcher.find()) {
            val full = Utf16Range(bareMatcher.start(), bareMatcher.end())
            if (isLit(full) || overlapsMention(full) || overlapsImage(full)) continue
            if (detectedLinks.any { it.fullRange.intersects(full) }) continue
            val targetRange = Utf16Range(bareMatcher.start(1), bareMatcher.end(1))
            val target = targetRange.substring(source).trim { it == ' ' || it == '\t' }
            val lineRange = Utf16Lines.lineRangeFor(source, Utf16Range(full.start, full.start))
            detectedLinks.add(
                LinkSpan(
                    fullRange = full,
                    labelRange = targetRange,
                    target = target,
                    isExternal = false,
                    isBareFileLink = true,
                    lineLocation = lineRange.start,
                )
            )
        }

        for (item in listItems) {
            if (isLit(item.content) || overlapsMention(item.content)) continue
            if (!item.label.startsWith("[[")) continue
            val wMatcher = WIKI_LIST_LINK_PATTERN.matcher(item.label)
            if (!wMatcher.matches()) continue
            val target = MarkdownBlocks.parseItemLink(item.label).target ?: continue
            val hasAlias = wMatcher.start(2) >= 0
            val localLabelStart = if (hasAlias) wMatcher.start(2) else wMatcher.start(1)
            val localLabelEnd = if (hasAlias) wMatcher.end(2) else wMatcher.end(1)
            val labelRange = Utf16Range(item.content.start + localLabelStart, item.content.start + localLabelEnd)
            val trimmedLen = item.label.trim { it == ' ' || it == '\t' }.length
            detectedLinks.add(
                LinkSpan(
                    fullRange = Utf16Range.ofLength(item.content.start, trimmedLen),
                    labelRange = labelRange,
                    target = target,
                    isExternal = false,
                    isBareFileLink = false,
                    lineLocation = item.line.start,
                )
            )
        }
        detectedLinks.sortBy { it.fullRange.start }
        linkSpans = detectedLinks

        val linkSyntaxRanges = linkSpans.flatMap { link ->
            if (link.isBareFileLink) {
                listOf(link.fullRange)
            } else {
                buildList {
                    if (link.labelRange.start > link.fullRange.start) {
                        add(Utf16Range(link.fullRange.start, link.labelRange.start))
                    }
                    if (link.labelRange.endExclusive < link.fullRange.endExclusive) {
                        add(Utf16Range(link.labelRange.endExclusive, link.fullRange.endExclusive))
                    }
                }
            }
        }
        fun overlapsNonStyledSyntax(range: Utf16Range) =
            overlapsMention(range) || overlapsImage(range) || linkSyntaxRanges.any { it.intersects(range) }

        val foundBold = mutableListOf<StyledSpan>()
        val bMatcher = BOLD_PATTERN.matcher(source)
        while (bMatcher.find()) {
            val full = Utf16Range(bMatcher.start(), bMatcher.end())
            if (!isLit(full) && !overlapsNonStyledSyntax(full)) {
                foundBold.add(StyledSpan(full, Utf16Range(bMatcher.start(1), bMatcher.end(1))))
            }
        }
        boldSpans = foundBold

        val foundItalic = mutableListOf<StyledSpan>()
        val iMatcher = ITALIC_PATTERN.matcher(source)
        while (iMatcher.find()) {
            val full = Utf16Range(iMatcher.start(), iMatcher.end())
            if (!isLit(full) && !overlapsNonStyledSyntax(full) &&
                boldSpans.none { it.fullRange.intersects(full) }
            ) {
                foundItalic.add(StyledSpan(full, Utf16Range(iMatcher.start(1), iMatcher.end(1))))
            }
        }
        italicSpans = foundItalic
    }

    val leadingTitleRange: Utf16Range?
        get() {
            val firstHeading = headings.firstOrNull() ?: return null
            if (firstHeading.level == 1 && source.substring(0, firstHeading.line.start).trim().isEmpty()) {
                return firstHeading.line
            }
            return null
        }

    val leadingTitleAnchorLocation: Int?
        get() {
            val firstHeading = headings.firstOrNull() ?: return null
            if (firstHeading.level == 1 && source.substring(0, firstHeading.line.start).trim().isEmpty()) {
                return firstHeading.content.start
            }
            return null
        }

    internal fun contains(range: Utf16Range): Boolean =
        range.start >= 0 && range.start <= source.length && range.endExclusive <= source.length

    internal fun isProtectedForSmartURLPaste(range: Utf16Range): Boolean {
        if (!contains(range)) return true

        for (literal in literalRanges) {
            if (range.length == 0) {
                val isInline = literal in codeSpans
                if (isInline) {
                    if (range.start > literal.start && range.start < literal.endExclusive) return true
                } else {
                    if (range.start >= literal.start && range.start < literal.endExclusive) return true
                    if (range.start == literal.endExclusive && literal.endExclusive == source.length && range.start > literal.start) {
                        val text = literal.substring(source)
                        if (!text.endsWith("\n") && !text.endsWith("\r")) return true
                        val lines = text.split('\n')
                        val lastNonEmpty = lines.lastOrNull { it.trim().isNotEmpty() } ?: ""
                        val isClosingFence = lines.size > 1 && FENCE_PATTERN.matcher(lastNonEmpty).find()
                        if (!isClosingFence) return true
                    }
                }
            } else if (literal.intersects(range)) {
                return true
            }
        }

        val protectedSpans = linkSpans.map { it.fullRange } +
            imageSpans.map { it.fullRange } +
            mentionSpans.map { it.fullRange }
        for (span in protectedSpans) {
            if (range.length == 0) {
                if (range.start > span.start && range.start < span.endExclusive) return true
            } else if (span.intersects(range)) {
                return true
            }
        }

        val line = Utf16Lines.lineRangeFor(source, Utf16Range(minOf(range.start, source.length), minOf(range.start, source.length)))
        val beforeLen = range.start - line.start
        if (beforeLen >= 2) {
            val before = source.substring(line.start, line.start + beforeLen)
            if (isInsideMarkdownLinkDestination(before)) return true
        }
        return false
    }

    fun mentionQuery(atSelection: Utf16Range): MentionQuery? {
        if (!contains(atSelection) || atSelection.length != 0) return null
        val line = Utf16Lines.lineRangeFor(source, atSelection)
        val prefix = Utf16Range(line.start, atSelection.start)
        val text = prefix.substring(source)
        val matcher = QUERY_PATTERN.matcher(text)
        if (!matcher.find()) return null
        val tokenRange = Utf16Range(matcher.start(1), matcher.end(1))
        val docRange = Utf16Range(prefix.start + tokenRange.start, prefix.start + tokenRange.endExclusive)
        if (isLiteral(docRange) || mentionSpans.any { it.fullRange.intersects(docRange) }) return null
        return MentionQuery(range = docRange, text = matcher.group(2))
    }

    fun activeFormats(atSelection: Utf16Range): ActiveFormats {
        if (!contains(atSelection)) {
            return ActiveFormats(null, isBold = false, isBullet = false, isChecklist = false, isOrdered = false)
        }
        val isBold = boldSpans.any { span ->
            atSelection == span.fullRange || atSelection == span.contentRange ||
                (atSelection.length == 0 &&
                    atSelection.start >= span.contentRange.start &&
                    atSelection.start <= span.contentRange.endExclusive)
        }
        val line = Utf16Lines.lineRangeFor(source, Utf16Range(minOf(atSelection.start, source.length), minOf(atSelection.start, source.length)))
        val headingLevel = headings.firstOrNull { it.line.start == line.start }?.level
        val item = listItems.firstOrNull { it.line.start == line.start }
        return when (item?.kind) {
            is ListKind.Bullet -> ActiveFormats(headingLevel, isBold, isBullet = true, isChecklist = false, isOrdered = false)
            is ListKind.Checklist -> ActiveFormats(headingLevel, isBold, isBullet = false, isChecklist = true, isOrdered = false)
            is ListKind.Ordered -> ActiveFormats(headingLevel, isBold, isBullet = false, isChecklist = false, isOrdered = true)
            null -> ActiveFormats(headingLevel, isBold, isBullet = false, isChecklist = false, isOrdered = false)
        }
    }

    private fun isLiteral(range: Utf16Range): Boolean = literalRanges.any {
        if (range.length == 0) it.contains(range.start) else it.intersects(range)
    }

    companion object {
        private val UNORDERED_LIST_PATTERN: Pattern = Pattern.compile(
            """(?m)^([ \t]*)([-+*])([ \t]+)(?:\[([ xX])\]([ \t]+|$))?"""
        )
        private val ORDERED_LIST_PATTERN: Pattern = Pattern.compile(
            """(?m)^([ \t]*)(\d+)([.)])([ \t]+)"""
        )
        private val HEADING_PATTERN: Pattern = Pattern.compile(
            """(?m)^([ \t]{0,3})(#{1,3})([ \t]+)([^\r\n]*)"""
        )
        private val BOLD_PATTERN: Pattern = Pattern.compile(
            """(?<![\\*])\*\*(?![\s*])((?:[^*\r\n]|\*(?!\*))+?)(?<!\s)\*\*(?!\*)"""
        )
        private val ITALIC_PATTERN: Pattern = Pattern.compile(
            """(?<![\\*])\*(?![\s*])([^*\r\n]+?)(?<!\s)\*(?!\*)"""
        )
        private val MENTION_PATTERN: Pattern = Pattern.compile(
            """\[(@[^\[\]\r\n]+)\]\(household-member:[0-9a-fA-F-]{36}\)"""
        )
        private val MARKDOWN_IMAGE_PATTERN: Pattern = Pattern.compile(
            """!\[([^\[\]\r\n]*)\]\(([^)\r\n]+)\)"""
        )
        private val MARKDOWN_LINK_PATTERN: Pattern = Pattern.compile(
            """(?<!\!)\[([^\[\]\r\n]+)\]\(([^)\r\n]+)\)"""
        )
        private val WIKI_LIST_LINK_PATTERN: Pattern = Pattern.compile(
            """\A\[\[([^\]#|]+)(?:#[^\]|]*)?(?:\|([^\]]+))?\]\][ \t]*\z"""
        )
        private val BARE_FILE_LINK_PATTERN: Pattern = Pattern.compile(
            """(?<!\])\[([^\[\]\r\n]+\.md)\](?!\()""",
            Pattern.CASE_INSENSITIVE,
        )
        private val QUERY_PATTERN: Pattern = Pattern.compile(
            """(?:^|[\s\p{Z}(\[{])(@([\p{L}\p{M}\p{N}_.’'\-]*))$""",
        )
        private val INLINE_CODE_PATTERN: Pattern = Pattern.compile("""(`+)([^`\r\n]+)\1""")
        private val FENCE_PATTERN: Pattern = Pattern.compile("""^[ \t]{0,3}(`{3,}|~{3,})""")

        private fun computeIndentLevel(indentText: String): Int = indentColumns(indentText) / 2

        private fun isInsideMarkdownLinkDestination(prefixOnLine: String): Boolean {
            val destOpen = prefixOnLine.lastIndexOf("](")
            if (destOpen < 0) return false
            if (!prefixOnLine.substring(0, destOpen).contains('[')) return false
            var depth = 0
            for (i in (destOpen + 2) until prefixOnLine.length) {
                when (prefixOnLine[i]) {
                    '(' -> depth += 1
                    ')' -> {
                        depth -= 1
                        if (depth < 0) return false
                    }
                }
            }
            return true
        }

        private fun findLiteralRanges(document: String): Pair<List<Utf16Range>, List<Utf16Range>> {
            val ranges = mutableListOf<Utf16Range>()
            val inlineMatches = mutableListOf<Utf16Range>()
            var openStart: Int? = null
            var openMarker: String? = null
            var offset = 0

            while (offset < document.length) {
                val line = Utf16Lines.boundsAt(document, offset).lineRange
                val text = line.substring(document)
                val fenceMatcher = FENCE_PATTERN.matcher(text)
                if (fenceMatcher.find()) {
                    val run = fenceMatcher.group(1)
                    val curStart = openStart
                    val curMarker = openMarker
                    if (curStart != null && curMarker != null) {
                        val rem = text.substring(fenceMatcher.end())
                        if (run.first() == curMarker.first() && run.length >= curMarker.length && rem.trim().isEmpty()) {
                            ranges.add(Utf16Range(curStart, line.endExclusive))
                            openStart = null
                            openMarker = null
                        }
                    } else {
                        openStart = offset
                        openMarker = run
                    }
                } else if (openStart == null) {
                    val codeMatcher = INLINE_CODE_PATTERN.matcher(document)
                    codeMatcher.region(line.start, line.endExclusive)
                    while (codeMatcher.find()) {
                        val r = Utf16Range(codeMatcher.start(), codeMatcher.end())
                        inlineMatches.add(r)
                        ranges.add(r)
                    }
                }
                if (line.endExclusive <= offset) break
                offset = line.endExclusive
            }
            openStart?.let { start ->
                ranges.add(Utf16Range(start, document.length))
            }
            return ranges to inlineMatches
        }

        fun autoTitleEditForEmptyDocument(replacingRange: Utf16Range, withText: String): MarkdownEdit? {
            if (replacingRange.start != 0 || replacingRange.length != 0) return null
            if (withText.isEmpty() || withText.contains('\n') || withText.contains('\r')) return null
            val trimmed = withText.trim { it == ' ' || it == '\t' }
            val first = trimmed.firstOrNull() ?: return null
            if (first in listOf('#', '-', '*', '+', '>', '`')) return null
            val prefixed = "# $withText"
            return MarkdownEdit(
                range = replacingRange,
                replacement = prefixed,
                selection = Utf16Range(prefixed.length, prefixed.length),
            )
        }

        fun appendItems(
            items: List<String>,
            toLastListInBody: String,
            defaultKind: ListKind = ListKind.Bullet,
        ): ListAppendResult {
            val doc = NoteMarkdown(toLastListInBody)
            val lastItem = doc.listItems.lastOrNull {
                it.kind is ListKind.Bullet || it.kind is ListKind.Checklist
            }
            if (lastItem != null) {
                if (items == listOf("") && lastItem.content.length == 0 && lastItem.indentLevel == 0) {
                    val isUncheckedOrBullet = when (lastItem.kind) {
                        is ListKind.Bullet -> true
                        is ListKind.Checklist -> !lastItem.kind.checked
                        is ListKind.Ordered -> false
                    }
                    if (isUncheckedOrBullet) {
                        val caret = lastItem.prefix.endExclusive
                        return ListAppendResult(toLastListInBody, Utf16Range(caret, caret))
                    }
                }
                val prefix = when (lastItem.kind) {
                    is ListKind.Checklist -> "- [ ] "
                    else -> "- "
                }
                val insertLoc = lastItem.content.endExclusive
                if (items.isEmpty()) {
                    return ListAppendResult(toLastListInBody, Utf16Range(insertLoc, insertLoc))
                }
                val insertion = items.joinToString("") { "\n$prefix$it" }
                val updated = toLastListInBody.substring(0, insertLoc) + insertion + toLastListInBody.substring(insertLoc)
                val caret = insertLoc + insertion.length
                return ListAppendResult(updated, Utf16Range(caret, caret))
            }

            val defaultPrefix = when (defaultKind) {
                is ListKind.Checklist -> "- [ ] "
                else -> "- "
            }
            if (items.isEmpty()) {
                return ListAppendResult(toLastListInBody, Utf16Range(toLastListInBody.length, toLastListInBody.length))
            }
            val block = items.joinToString("\n") { "$defaultPrefix$it" }
            if (toLastListInBody.trim().isEmpty()) {
                return ListAppendResult(block, Utf16Range(block.length, block.length))
            }
            val separator = when {
                toLastListInBody.endsWith("\n\n") || toLastListInBody.endsWith("\r\n\r\n") -> ""
                toLastListInBody.endsWith("\n") || toLastListInBody.endsWith("\r") -> "\n"
                else -> "\n\n"
            }
            val updated = toLastListInBody + separator + block
            return ListAppendResult(updated, Utf16Range(updated.length, updated.length))
        }
    }
}

object SmartURLPaste {
    sealed interface PasteDecision {
        data class WrapSelection(val edit: MarkdownEdit) : PasteDecision
        data class InsertBareURL(val edit: MarkdownEdit, val urlRange: Utf16Range, val url: String) : PasteDecision
        data object Passthrough : PasteDecision
    }

    private val TITLE_PATTERN = Pattern.compile(
        """<title\b[^>]*>(.*?)</title>""",
        Pattern.CASE_INSENSITIVE or Pattern.DOTALL,
    )
    private val META_TAG_PATTERN = Pattern.compile(
        """<meta\b[^>]*>""",
        Pattern.CASE_INSENSITIVE or Pattern.DOTALL,
    )
    private val META_ATTR_PATTERN = Pattern.compile(
        """([a-zA-Z0-9_:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))""",
        Pattern.DOTALL,
    )
    private val HTML_ENTITY_PATTERN = Pattern.compile("""&(#x[0-9a-fA-F]+|#\d+|[a-zA-Z]+);""")
    private val WHITESPACE_RUN = Regex("""\s+""")
    private val URL_SCHEME_HOST_REGEX = Regex("""^(https?)://([^/?#]+)(.*)$""", RegexOption.IGNORE_CASE)
    private val IPV4_REGEX = Regex("""^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$""")

    fun normalizedHttpUrl(raw: String): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty() || trimmed.any { it.isWhitespace() }) return null
        val match = URL_SCHEME_HOST_REGEX.matchEntire(trimmed) ?: return null
        val authority = match.groupValues[2]
        val host = extractHostFromAuthority(authority) ?: return null
        if (host.isEmpty()) return null
        return trimmed
    }

    fun isPublicFetchableUrl(rawUrl: String): Boolean {
        val match = URL_SCHEME_HOST_REGEX.matchEntire(rawUrl.trim()) ?: return false
        val scheme = match.groupValues[1].lowercase(Locale.ROOT)
        if (scheme != "http" && scheme != "https") return false
        var host = extractHostFromAuthority(match.groupValues[2])?.lowercase(Locale.ROOT) ?: return false
        while (host.endsWith('.')) host = host.dropLast(1)
        if (host.isEmpty()) return false

        if (host.startsWith('[') && host.endsWith(']') && host.length >= 2) {
            host = host.substring(1, host.length - 1)
        }
        if (host.isEmpty() || host.contains('%')) return false

        if (host == "localhost" || host.endsWith(".localhost") || host == "local" || host.endsWith(".local")) {
            return false
        }

        parseIpv4Octets(host)?.let { octets ->
            return isPublicIpv4(octets[0], octets[1], octets[2], octets[3])
        }

        if (host.contains(':')) {
            val bytes = parseIpv6Bytes(host) ?: return false
            return isPublicIpv6(bytes)
        }

        if (!host.contains('.')) return false
        val tld = host.substringAfterLast('.')
        if (tld.isEmpty() || tld.all { it in '0'..'9' }) return false
        return true
    }

    fun formatMarkdownLink(label: String, url: String): String {
        val collapsed = collapseWhitespace(label)
        val escapedLabel = collapsed.replace("[", "\\[").replace("]", "\\]")
        val encodedUrl = encodeMarkdownDestinationUrl(url)
        return "[$escapedLabel]($encodedUrl)"
    }

    fun decidePaste(document: NoteMarkdown, selection: Utf16Range, pastedText: String): PasteDecision {
        if (!document.contains(selection)) return PasteDecision.Passthrough
        val url = normalizedHttpUrl(pastedText) ?: return PasteDecision.Passthrough
        if (document.isProtectedForSmartURLPaste(selection)) return PasteDecision.Passthrough

        if (selection.length > 0) {
            val selected = selection.substring(document.source)
            if (selected.contains('\n') || selected.contains('\r')) return PasteDecision.Passthrough

            val leadingWs = selected.takeWhile { it == ' ' || it == '\t' }
            val withoutLeading = selected.substring(leadingWs.length)
            val trailingWs = withoutLeading.takeLastWhile { it == ' ' || it == '\t' }
            val core = withoutLeading.substring(0, withoutLeading.length - trailingWs.length)

            if (core.isEmpty() || normalizedHttpUrl(core) != null) return PasteDecision.Passthrough

            val link = formatMarkdownLink(label = core, url = url)
            val replacement = leadingWs + link + trailingWs
            val caretLocation = selection.start + leadingWs.length + link.length
            return PasteDecision.WrapSelection(
                MarkdownEdit(
                    range = selection,
                    replacement = replacement,
                    selection = Utf16Range(caretLocation, caretLocation),
                )
            )
        }

        val urlRange = Utf16Range.ofLength(selection.start, url.length)
        val edit = MarkdownEdit(
            range = selection,
            replacement = url,
            selection = Utf16Range(selection.start + url.length, selection.start + url.length),
        )
        return PasteDecision.InsertBareURL(edit = edit, urlRange = urlRange, url = url)
    }

    fun extractHtmlTitle(html: String): String? {
        val titleMatcher = TITLE_PATTERN.matcher(html)
        if (titleMatcher.find()) {
            val raw = titleMatcher.group(1)
            val cleaned = collapseWhitespace(decodeHtmlEntities(raw))
            if (cleaned.isNotEmpty()) return cleaned
        }
        extractMetaContent(html, setOf("og:title"))?.let { return it }
        extractMetaContent(html, setOf("twitter:title"))?.let { return it }
        return null
    }

    fun upgradeBareUrlEdit(
        currentText: String,
        originalUrl: String,
        preferredRange: Utf16Range,
        title: String,
        currentSelection: Utf16Range,
    ): MarkdownEdit? {
        val cleanedTitle = collapseWhitespace(title)
        if (cleanedTitle.isEmpty() || originalUrl.isEmpty()) return null
        val document = NoteMarkdown(currentText)

        fun isUnmodifiedBareUrl(range: Utf16Range): Boolean {
            if (range.start < 0 || range.endExclusive > currentText.length) return false
            if (range.substring(currentText) != originalUrl) return false
            if (range.start >= 2 && currentText.substring(range.start - 2, range.start) == "](") return false
            if (document.isProtectedForSmartURLPaste(range)) return false
            if (range.start > 0 && isUrlContinuationChar(currentText[range.start - 1])) return false
            if (range.endExclusive < currentText.length && isUrlContinuationChar(currentText[range.endExclusive])) return false
            return true
        }

        var targetRange: Utf16Range? = null
        if (isUnmodifiedBareUrl(preferredRange)) {
            targetRange = preferredRange
        } else {
            var searchStart = 0
            while (searchStart < currentText.length) {
                val foundIdx = currentText.indexOf(originalUrl, startIndex = searchStart)
                if (foundIdx < 0) break
                val candidate = Utf16Range.ofLength(foundIdx, originalUrl.length)
                if (isUnmodifiedBareUrl(candidate)) {
                    targetRange = candidate
                    break
                }
                searchStart = candidate.endExclusive
            }
        }

        targetRange ?: return null
        val replacement = formatMarkdownLink(label = cleanedTitle, url = originalUrl)
        val delta = replacement.length - targetRange.length

        val updatedSelection = when {
            currentSelection.start >= targetRange.endExclusive ->
                Utf16Range.ofLength(currentSelection.start + delta, currentSelection.length)
            currentSelection.endExclusive <= targetRange.start ->
                currentSelection
            else ->
                Utf16Range(targetRange.start + replacement.length, targetRange.start + replacement.length)
        }
        return MarkdownEdit(range = targetRange, replacement = replacement, selection = updatedSelection)
    }

    private fun extractHostFromAuthority(authority: String): String? {
        val withoutUserInfo = authority.substringAfterLast('@')
        if (withoutUserInfo.isEmpty()) return null
        if (withoutUserInfo.startsWith('[')) {
            val closeBracket = withoutUserInfo.indexOf(']')
            if (closeBracket <= 1) return null
            val rest = withoutUserInfo.substring(closeBracket + 1)
            if (rest.isNotEmpty() && !rest.startsWith(':')) return null
            return withoutUserInfo.substring(0, closeBracket + 1)
        }
        val colon = withoutUserInfo.indexOf(':')
        return if (colon >= 0) withoutUserInfo.substring(0, colon) else withoutUserInfo
    }

    private fun parseIpv4Octets(host: String): IntArray? {
        val match = IPV4_REGEX.matchEntire(host) ?: return null
        val octets = IntArray(4)
        for (i in 0..3) {
            val part = match.groupValues[i + 1]
            if (part.length > 1 && part.startsWith('0')) return null
            val value = part.toIntOrNull() ?: return null
            if (value !in 0..255) return null
            octets[i] = value
        }
        return octets
    }

    private fun isPublicIpv4(a: Int, b: Int, c: Int, d: Int): Boolean {
        if (a == 0) return false
        if (a == 10) return false
        if (a == 100 && b in 64..127) return false
        if (a == 127) return false
        if (a == 169 && b == 254) return false
        if (a == 172 && b in 16..31) return false
        if (a == 192 && b == 168) return false
        if (a >= 224) return false
        return c >= 0 && d >= 0
    }

    private fun parseIpv6Bytes(host: String): ByteArray? {
        val bytes = ByteArray(16)
        val doubleColon = host.indexOf("::")
        if (doubleColon >= 0 && host.indexOf("::", doubleColon + 2) >= 0) return null

        val headParts: List<String>
        val tailParts: List<String>
        if (doubleColon >= 0) {
            val headStr = host.substring(0, doubleColon)
            val tailStr = host.substring(doubleColon + 2)
            headParts = if (headStr.isEmpty()) emptyList() else headStr.split(':')
            tailParts = if (tailStr.isEmpty()) emptyList() else tailStr.split(':')
        } else {
            headParts = host.split(':')
            tailParts = emptyList()
        }

        val hasTrailingIpv4 = (tailParts.lastOrNull() ?: headParts.lastOrNull())?.contains('.') == true
        val headGroups = headParts.size
        val tailGroups = tailParts.size + (if (hasTrailingIpv4) 1 else 0)
        if (doubleColon >= 0) {
            if (headGroups + tailGroups > 7) return null
        } else {
            val totalGroups = headParts.size + (if (hasTrailingIpv4) 1 else 0)
            if (totalGroups != 8) return null
        }

        fun writeGroup(groupIdx: Int, hex: String): Boolean {
            if (hex.isEmpty() || hex.length > 4) return false
            val v = hex.toIntOrNull(16) ?: return false
            bytes[groupIdx * 2] = ((v ushr 8) and 0xFF).toByte()
            bytes[groupIdx * 2 + 1] = (v and 0xFF).toByte()
            return true
        }

        var idx = 0
        for (i in headParts.indices) {
            val part = headParts[i]
            if (part.contains('.')) {
                if (doubleColon >= 0 || i != headParts.lastIndex) return null
                val octets = parseIpv4Octets(part) ?: return null
                for (o in 0..3) bytes[idx * 2 + o] = octets[o].toByte()
                idx += 2
            } else {
                if (!writeGroup(idx, part)) return null
                idx += 1
            }
        }

        if (doubleColon >= 0) {
            idx = 8 - tailGroups
        }
        for (i in tailParts.indices) {
            val part = tailParts[i]
            if (part.contains('.')) {
                if (i != tailParts.lastIndex) return null
                val octets = parseIpv4Octets(part) ?: return null
                for (o in 0..3) bytes[idx * 2 + o] = octets[o].toByte()
                idx += 2
            } else {
                if (!writeGroup(idx, part)) return null
                idx += 1
            }
        }
        return bytes
    }

    private fun isPublicIpv6(bytes: ByteArray): Boolean {
        if (bytes.size != 16) return false
        if (bytes.all { it == 0.toByte() }) return false
        if ((0 until 15).all { bytes[it] == 0.toByte() } && bytes[15] == 1.toByte()) return false
        val b0 = bytes[0].toInt() and 0xFF
        val b1 = bytes[1].toInt() and 0xFF
        if ((b0 and 0xFE) == 0xFC) return false
        if (b0 == 0xFE && (b1 and 0xC0) == 0x80) return false
        if (b0 == 0xFF) return false
        if ((0 until 10).all { bytes[it] == 0.toByte() } && b10IsFF(bytes)) {
            return isPublicIpv4(
                bytes[12].toInt() and 0xFF,
                bytes[13].toInt() and 0xFF,
                bytes[14].toInt() and 0xFF,
                bytes[15].toInt() and 0xFF,
            )
        }
        return true
    }

    private fun b10IsFF(bytes: ByteArray): Boolean =
        (bytes[10].toInt() and 0xFF) == 0xFF && (bytes[11].toInt() and 0xFF) == 0xFF

    private fun isUrlContinuationChar(ch: Char): Boolean {
        if (ch.isLetterOrDigit()) return true
        return ch in charArrayOf('/', '?', '#', '&', '=', '%', '-', '_', '~', '+')
    }

    private fun encodeMarkdownDestinationUrl(url: String): String {
        val openStack = ArrayDeque<Int>()
        val unbalanced = HashSet<Int>()
        for (i in url.indices) {
            when (url[i]) {
                '(' -> openStack.addLast(i)
                ')' -> {
                    if (openStack.isEmpty()) unbalanced.add(i) else openStack.removeLast()
                }
            }
        }
        unbalanced.addAll(openStack)

        return buildString(url.length + unbalanced.size * 2) {
            for (i in url.indices) {
                val ch = url[i]
                when {
                    ch == '(' && i in unbalanced -> append("%28")
                    ch == ')' && i in unbalanced -> append("%29")
                    ch == '<' -> append("%3C")
                    ch == '>' -> append("%3E")
                    else -> append(ch)
                }
            }
        }
    }

    private fun extractMetaContent(html: String, keys: Set<String>): String? {
        val tagMatcher = META_TAG_PATTERN.matcher(html)
        while (tagMatcher.find()) {
            val tag = tagMatcher.group()
            val attrs = HashMap<String, String>()
            val attrMatcher = META_ATTR_PATTERN.matcher(tag)
            while (attrMatcher.find()) {
                val key = attrMatcher.group(1).lowercase(Locale.ROOT)
                val value = attrMatcher.group(2) ?: attrMatcher.group(3) ?: attrMatcher.group(4) ?: continue
                attrs[key] = value
            }
            val identifier = (attrs["property"] ?: attrs["name"])?.lowercase(Locale.ROOT)
            if (identifier != null && identifier in keys) {
                val content = attrs["content"] ?: continue
                val cleaned = collapseWhitespace(decodeHtmlEntities(content))
                if (cleaned.isNotEmpty()) return cleaned
            }
        }
        return null
    }

    private fun decodeHtmlEntities(raw: String): String {
        val matcher = HTML_ENTITY_PATTERN.matcher(raw)
        val sb = StringBuilder(raw.length)
        var cursor = 0
        while (matcher.find()) {
            if (matcher.start() > cursor) {
                sb.append(raw, cursor, matcher.start())
            }
            val token = matcher.group(1)
            val decoded = decodeSingleHtmlEntity(token)
            if (decoded != null) {
                sb.append(decoded)
            } else {
                sb.append(matcher.group())
            }
            cursor = matcher.end()
        }
        if (cursor == 0) return raw
        if (cursor < raw.length) sb.append(raw, cursor, raw.length)
        return sb.toString()
    }

    private fun decodeSingleHtmlEntity(token: String): String? {
        if (token.startsWith("#x", ignoreCase = true)) {
            val cp = token.substring(2).toIntOrNull(16) ?: return null
            if (!Character.isValidCodePoint(cp) || cp in 0xD800..0xDFFF) return null
            return String(Character.toChars(cp))
        }
        if (token.startsWith("#")) {
            val cp = token.substring(1).toIntOrNull(10) ?: return null
            if (!Character.isValidCodePoint(cp) || cp in 0xD800..0xDFFF) return null
            return String(Character.toChars(cp))
        }
        return when (token.lowercase(Locale.ROOT)) {
            "amp" -> "&"
            "lt" -> "<"
            "gt" -> ">"
            "quot" -> "\""
            "apos" -> "'"
            "nbsp" -> " "
            "mdash" -> "—"
            "ndash" -> "–"
            "hellip" -> "…"
            "rsquo" -> "’"
            "lsquo" -> "‘"
            "rdquo" -> "”"
            "ldquo" -> "“"
            else -> null
        }
    }

    private fun collapseWhitespace(text: String): String =
        WHITESPACE_RUN.replace(text, " ").trim()
}

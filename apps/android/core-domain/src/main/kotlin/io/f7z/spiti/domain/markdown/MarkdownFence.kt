package io.f7z.spiti.domain.markdown

/** The lexical and source-range authority for a fenced Markdown block. */
data class MarkdownFence(
    val language: String?,
    val body: Utf16Range,
    val range: Utf16Range,
    val lineRange: Utf16Range,
    val isClosed: Boolean,
) {
    companion object {
        private val opener = Regex("""^ {0,3}(`{3,}|~{3,})(.*)$""")

        fun read(source: String, start: Int): MarkdownFence? {
            val openingLine = Utf16Lines.boundsAt(source, start)
            if (openingLine.lineStart != start) return null
            val opening = opener.matchEntire(openingLine.rawRange.substring(source)) ?: return null
            val marker = opening.groupValues[1]
            val info = opening.groupValues[2].trim()
            if (marker.first() == '`' && '`' in info) return null
            val bodyStart = openingLine.lineEnd
            var end = openingLine
            var bodyEnd = bodyStart
            var closed = false
            while (end.lineEnd < source.length) {
                val line = Utf16Lines.boundsAt(source, end.lineEnd)
                end = line
                val candidate = line.rawRange.substring(source)
                if (isClosing(candidate, marker)) {
                    closed = true
                    break
                }
                bodyEnd = line.contentsEnd
            }
            return MarkdownFence(
                language = info.ifEmpty { null },
                body = Utf16Range(bodyStart, bodyEnd),
                range = Utf16Range(start, end.contentsEnd),
                lineRange = Utf16Range(start, end.lineEnd),
                isClosed = closed,
            )
        }

        fun scan(source: String): Sequence<MarkdownFence> = sequence {
            var offset = 0
            while (offset < source.length) {
                val fence = read(source, offset)
                if (fence == null) {
                    offset = Utf16Lines.boundsAt(source, offset).lineEnd
                } else {
                    yield(fence)
                    offset = fence.lineRange.endExclusive
                }
            }
        }

        fun find(source: String, language: String): MarkdownFence? =
            scan(source).firstOrNull { it.isClosed && it.language.equals(language, ignoreCase = true) }

        private fun isClosing(line: String, marker: String): Boolean {
            val prefix = line.takeWhile { it == ' ' }.length
            if (prefix > 3) return false
            val candidate = line.substring(prefix).trimEnd(' ', '\t')
            return candidate.length >= marker.length && candidate.all { it == marker.first() }
        }
    }
}

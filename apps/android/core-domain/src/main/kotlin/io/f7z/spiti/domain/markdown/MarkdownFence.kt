package io.f7z.spiti.domain.markdown

/** Source ranges for a Markdown fence. An unfinished fence remains readable,
 * but only closed fences can become interactive document blocks. */
data class MarkdownFence(
    val language: String?,
    val body: Utf16Range,
    val range: Utf16Range,
    val isClosed: Boolean,
    val nextLine: Int,
) {
    companion object {
        private val opener = Regex("""^[ \t]{0,3}(`{3,}|~{3,})(.*)$""")

        fun read(lines: List<String>, offsets: IntArray, start: Int): MarkdownFence? {
            val opening = opener.matchEntire(lines[start]) ?: return null
            val marker = opening.groupValues[1]
            val language = opening.groupValues[2].trim().ifEmpty { null }
            val close = ((start + 1) until lines.size).firstOrNull { index ->
                val candidate = lines[index].trim()
                candidate.length >= marker.length && candidate.all { it == marker.first() }
            }
            val endLine = close ?: lines.lastIndex
            val sourceEnd = offsets[endLine] + lines[endLine].length
            val firstBodyLine = start + 1
            val lastBodyLine = (close ?: lines.size) - 1
            val bodyStart = offsets.getOrElse(firstBodyLine) { sourceEnd }
            val bodyEnd = if (lastBodyLine >= firstBodyLine) {
                offsets[lastBodyLine] + lines[lastBodyLine].length
            } else {
                bodyStart
            }
            return MarkdownFence(
                language,
                Utf16Range(bodyStart, bodyEnd),
                Utf16Range(offsets[start], sourceEnd),
                isClosed = close != null,
                nextLine = endLine + 1,
            )
        }

        fun find(source: String, language: String): MarkdownFence? {
            val rawLines = source.split('\n')
            val lines = rawLines.map { it.removeSuffix("\r") }
            var offset = 0
            val offsets = IntArray(rawLines.size) { index ->
                val start = offset
                offset += rawLines[index].length + 1
                start
            }
            var line = 0
            while (line < lines.size) {
                val fence = read(lines, offsets, line)
                if (fence == null) {
                    line++
                } else {
                    if (fence.isClosed && fence.language.equals(language, ignoreCase = true)) return fence
                    line = fence.nextLine
                }
            }
            return null
        }
    }
}

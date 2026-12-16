package io.f7z.spiti.domain.markdown

enum class MarkdownEmphasis { STRONG, EMPHASIS, STRONG_EMPHASIS, STRIKE, CODE }

data class EditableInlineSpan(
    val style: MarkdownEmphasis,
    val raw: Utf16Range,
    val content: Utf16Range,
)

class MarkdownEditingProjection private constructor(
    val text: String,
    val inlineSpans: List<EditableInlineSpan>,
    val codeRanges: List<Utf16Range>,
    private val sourceOffsets: IntArray?,
    private val displayOffsets: IntArray?,
) {
    fun sourceToDisplay(offset: Int): Int = sourceOffsets?.get(offset) ?: offset

    fun displayToSource(offset: Int): Int = displayOffsets?.get(offset) ?: offset

    companion object {
        private val formats = Regex(
            """(\*\*\*[^*\r\n]+\*\*\*|\*\*[^*\r\n]+\*\*|__[^_\r\n]+__|\*[^*\r\n]+\*|_[^_\r\n]+_|~~[^~\r\n]+~~|`[^`\r\n]+`)""",
        )

        fun build(source: String, selection: Utf16Range): MarkdownEditingProjection {
            val code = if ("```" in source || "~~~" in source) {
                MarkdownBlocks.parse(source).filter { it.kind == MarkdownBlockKind.CodeBlock }.map { it.rawRange }
            } else {
                emptyList()
            }
            val spans = formats.findAll(source).mapNotNull { match ->
                val start = match.range.first
                val end = match.range.last + 1
                val raw = Utf16Range(start, end)
                if (code.any { it.intersects(raw) } || isEscaped(source, start)) return@mapNotNull null
                val token = match.value
                val (style, delimiters) = when {
                    token.startsWith("***") -> MarkdownEmphasis.STRONG_EMPHASIS to 3
                    token.startsWith("**") || token.startsWith("__") -> MarkdownEmphasis.STRONG to 2
                    token.startsWith("~~") -> MarkdownEmphasis.STRIKE to 2
                    token.startsWith('`') -> MarkdownEmphasis.CODE to 1
                    else -> MarkdownEmphasis.EMPHASIS to 1
                }
                EditableInlineSpan(style, raw, Utf16Range(start + delimiters, end - delimiters))
            }.toList()

            val collapsed = spans.filterNot { span ->
                selection.start <= span.raw.endExclusive && selection.endExclusive >= span.raw.start
            }
            if (collapsed.isEmpty()) return MarkdownEditingProjection(source, spans, code, null, null)

            val sourceOffsets = IntArray(source.length + 1)
            val displayOffsets = IntArray(source.length + 1)
            val omitted = BooleanArray(source.length)
            for (span in collapsed) {
                omitted.fill(true, span.raw.start, span.content.start)
                omitted.fill(true, span.content.endExclusive, span.raw.endExclusive)
            }
            val display = buildString {
                source.forEachIndexed { index, character ->
                    sourceOffsets[index] = length
                    if (!omitted[index]) {
                        displayOffsets[length] = index
                        append(character)
                    }
                }
                sourceOffsets[source.length] = length
                displayOffsets[length] = source.length
            }
            return MarkdownEditingProjection(display, spans, code, sourceOffsets, displayOffsets)
        }

        private fun isEscaped(source: String, offset: Int): Boolean {
            var previous = offset - 1
            while (previous >= 0 && source[previous] == '\\') previous--
            return (offset - previous - 1) % 2 == 1
        }
    }
}

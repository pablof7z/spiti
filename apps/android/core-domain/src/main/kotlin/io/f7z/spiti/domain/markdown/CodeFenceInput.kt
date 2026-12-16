package io.f7z.spiti.domain.markdown

object CodeFenceInput {
    private const val INDENT = "    "
    private val fenceLine = Regex("""^( {0,3})(`{3,}|~{3,})(.*)$""")

    fun typed(source: String, selection: Utf16Range, character: Char): MarkdownEdit? {
        val bounds = Utf16Lines.boundsAt(source, selection.start)
        val before = source.substring(bounds.lineStart, selection.start)
        val eol = if ("\r\n" in source) "\r\n" else "\n"
        val fence = openFenceBefore(source, bounds.lineStart)
        if ((character == '`' || character == '~') && fence == null &&
            selection.isEmpty && selection.start == bounds.contentsEnd
        ) {
            val indentation = before.takeWhile { it == ' ' }
            if (indentation.length <= 3 && before.drop(indentation.length) == "$character$character") {
                val closer = character.toString().repeat(3)
                return edit(selection, "$character$eol$indentation$closer", caret = selection.start + 1)
            }
        }
        if (fence == null || character != '\n' || isClosingLine(fence, bounds.rawRange.substring(source))) {
            return null
        }
        val indentation = before.takeWhile { it == ' ' || it == '\t' }
        val suffix = source.substring(selection.endExclusive.coerceAtMost(bounds.contentsEnd), bounds.contentsEnd)
        val delimiter = before.trimEnd().lastOrNull()
        val close = when (delimiter) {
            '{' -> '}'
            '[' -> ']'
            '(' -> ')'
            else -> null
        }
        return when {
            close != null && suffix.trimStart().startsWith(close) -> {
                val inner = eol + indentation + INDENT
                edit(selection, inner + eol + indentation, selection.start + inner.length)
            }
            close != null || delimiter == ':' -> edit(selection, eol + indentation + INDENT)
            else -> edit(selection, eol + indentation)
        }
    }

    fun tab(source: String, selection: Utf16Range, outdent: Boolean): MarkdownEdit? {
        val bounds = Utf16Lines.boundsAt(source, selection.start)
        val fence = openFenceBefore(source, bounds.lineStart) ?: return null
        if (isClosingLine(fence, bounds.rawRange.substring(source))) return null
        if (!outdent) return edit(selection, INDENT)
        val before = source.substring(bounds.lineStart, selection.start)
        if (before.isEmpty() || before.any { it != ' ' && it != '\t' }) return null
        val removable = if (before.endsWith('\t')) 1 else before.takeLastWhile { it == ' ' }.length.coerceAtMost(4)
        return edit(Utf16Range(selection.start - removable, selection.endExclusive), "")
    }

    private fun edit(range: Utf16Range, replacement: String, caret: Int = range.start + replacement.length) =
        MarkdownEdit(range, replacement, Utf16Range.ofLength(caret, 0))

    private fun openFenceBefore(source: String, lineStart: Int): String? {
        var openFence: String? = null
        var offset = 0
        while (offset < lineStart) {
            val line = Utf16Lines.boundsAt(source, offset)
            val text = line.rawRange.substring(source)
            val active = openFence
            if (active == null) {
                openFence = fenceLine.matchEntire(text)?.groupValues?.get(2)
            } else if (isClosingLine(active, text)) {
                openFence = null
            }
            offset = line.lineEnd
        }
        return openFence
    }

    private fun isClosingLine(fence: String, line: String): Boolean {
        val matched = fenceLine.matchEntire(line) ?: return false
        val marker = matched.groupValues[2]
        return marker.first() == fence.first() && marker.length >= fence.length && matched.groupValues[3].isBlank()
    }
}

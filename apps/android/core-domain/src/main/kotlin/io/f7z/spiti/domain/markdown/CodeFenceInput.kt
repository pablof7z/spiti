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

    fun isInside(source: String, offset: Int): Boolean {
        val line = Utf16Lines.boundsAt(source, offset)
        val fence = openFenceBefore(source, line.lineStart) ?: return false
        return !isClosingLine(fence, line.rawRange.substring(source))
    }

    fun tab(source: String, selection: Utf16Range, outdent: Boolean): MarkdownEdit? {
        val bounds = Utf16Lines.boundsAt(source, selection.start)
        val fence = openFenceBefore(source, bounds.lineStart) ?: return null
        if (isClosingLine(fence, bounds.rawRange.substring(source))) return null
        if (!outdent && selection.isEmpty) return edit(selection, INDENT)

        val transformed = StringBuilder()
        val lastAnchor = (selection.endExclusive - 1).coerceAtLeast(selection.start)
        var line = bounds
        var spanEnd: Int
        var firstDelta = 0
        var totalDelta = 0
        while (true) {
            val text = line.rawRange.substring(source)
            val removed = when {
                !outdent -> 0
                text.startsWith('\t') -> 1
                else -> text.takeWhile { it == ' ' }.length.coerceAtMost(INDENT.length)
            }
            val prefix = if (outdent) "" else INDENT
            transformed.append(prefix).append(text.drop(removed))
            val delta = prefix.length - removed
            if (line.lineStart == bounds.lineStart) firstDelta = delta
            totalDelta += delta
            spanEnd = line.contentsEnd
            if (line.lineEnd > lastAnchor || line.lineEnd >= source.length) break
            val next = Utf16Lines.boundsAt(source, line.lineEnd)
            if (isClosingLine(fence, next.rawRange.substring(source))) break
            transformed.append(source.substring(line.contentsEnd, line.lineEnd))
            line = next
        }
        val span = Utf16Range(bounds.lineStart, spanEnd)
        val replacement = transformed.toString()
        if (span.substring(source) == replacement) return null
        val transformedEnd = bounds.lineStart + replacement.length
        val selectionStart = (selection.start + firstDelta).coerceIn(bounds.lineStart, transformedEnd)
        val selectionEnd = if (selection.isEmpty) selectionStart else {
            (selection.endExclusive + totalDelta).coerceIn(selectionStart, transformedEnd)
        }
        return MarkdownEdit(span, replacement, Utf16Range(selectionStart, selectionEnd))
    }

    fun exitBottom(source: String, selection: Utf16Range): MarkdownEdit? {
        if (!selection.isEmpty) return null
        val line = Utf16Lines.boundsAt(source, selection.start)
        if (line.contentsEnd != source.length) return null
        val fence = openFenceBefore(source, line.lineStart) ?: return null
        if (!isClosingLine(fence, line.rawRange.substring(source))) return null
        val eol = if ("\r\n" in source) "\r\n" else "\n"
        return edit(Utf16Range.ofLength(source.length, 0), eol)
    }

    fun eraseSoftIndent(source: String, selection: Utf16Range): MarkdownEdit? {
        if (!selection.isEmpty) return null
        val line = Utf16Lines.boundsAt(source, selection.start)
        val fence = openFenceBefore(source, line.lineStart) ?: return null
        if (isClosingLine(fence, line.rawRange.substring(source))) return null
        val before = source.substring(line.lineStart, selection.start)
        if (before.length < 2 || before.any { it != ' ' }) return null
        val removed = (before.length % INDENT.length).takeIf { it > 0 } ?: INDENT.length
        return edit(Utf16Range(selection.start - removed, selection.start), "")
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

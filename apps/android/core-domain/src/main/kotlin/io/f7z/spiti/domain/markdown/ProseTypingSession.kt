package io.f7z.spiti.domain.markdown

/** Keeps editor-inserted closers for the current uninterrupted typing sequence. */
class ProseTypingSession {
    private val closers = mutableListOf<Int>()

    fun reset() = closers.clear()

    fun edit(
        source: String,
        selection: Utf16Range,
        next: String,
        nextSelection: Utf16Range,
        allowFormatting: Boolean = true,
    ): MarkdownEdit? {
        if (!allowFormatting) {
            trackSplice(source, next)
            return null
        }
        val offset = selection.start
        val insertedLength = next.length - (source.length - selection.length)
        if (insertedLength > 0 && nextSelection == caret(offset + insertedLength) &&
            next.regionMatches(0, source, 0, offset) &&
            next.regionMatches(offset + insertedLength, source, selection.endExclusive, source.length - selection.endExclusive)
        ) {
            if (insertedLength > 1) {
                shiftClosers(selection, insertedLength)
                return null
            }
            val typed = next[offset]
            if (typed == '`' || typed == '~' || typed == '\n') {
                CodeFenceInput.typed(source, selection, typed)?.let {
                    reset()
                    return it
                }
            }
            return type(source, selection, typed)
        }

        if (selection.isEmpty && offset > 0 && nextSelection == caret(offset - 1) &&
            next.length == source.length - 1 && next.regionMatches(0, source, 0, offset - 1) &&
            next.regionMatches(offset - 1, source, offset, source.length - offset)
        ) {
            val closer = autoClose[source[offset - 1]]
            if (closer != null && source.getOrNull(offset) == closer) {
                val range = Utf16Range(offset - 1, offset + 1)
                shiftClosers(range, 0)
                return MarkdownEdit(range, "", caret(offset - 1))
            }
            shiftClosers(Utf16Range(offset - 1, offset), 0)
        } else {
            trackSplice(source, next)
        }
        return null
    }

    private fun trackSplice(source: String, next: String) {
        if (closers.isEmpty()) return
        val splice = TextSplice.diff(source, next) ?: return
        shiftClosers(Utf16Range.ofLength(splice.start, splice.removed), splice.inserted)
    }

    private fun type(source: String, selection: Utf16Range, char: Char): MarkdownEdit? {
        if (!selection.isEmpty) {
            reset()
            return surround(source, selection, char)
        }
        val offset = selection.start
        val next = source.getOrNull(offset)
        val previous = source.getOrNull(offset - 1)
        if (next == char && closers.lastOrNull() == offset) {
            closers.removeAt(closers.lastIndex)
            return MarkdownEdit(selection, "", caret(offset + 1))
        }

        val closer = autoClose[char]
        val insideWord = char in symmetric && (char == previous || previous?.isLetterOrDigit() == true)
        val closePair = closer != null &&
            (next == null || next.isWhitespace() || next in closeBefore) &&
            previous != '\\' &&
            !(char == '(' && previous == ']' && !CodeFenceInput.isInside(source, offset)) &&
            !insideWord

        if (closePair) {
            shiftClosers(selection, 2)
            closers.add(offset + 1)
            return MarkdownEdit(selection, "$char$closer", caret(offset + 1))
        }
        shiftClosers(selection, 1)
        return null
    }

    private fun surround(source: String, selection: Utf16Range, char: Char): MarkdownEdit? {
        val closer = when (char) {
            '<' -> '>'
            '*', '_', '~' -> char.takeUnless { CodeFenceInput.isInside(source, selection.start) }
            else -> autoClose[char]
        } ?: return null

        val selected = selection.substring(source)
        val start = selection.start
        val end = selection.endExclusive
        if (char == '`' && '`' !in selected && !CodeFenceInput.isInside(source, start) &&
            source.getOrNull(start - 1) == '`' && source.getOrNull(end) == '`' &&
            source.getOrNull(start - 2) != '`' && source.getOrNull(end + 1) != '`'
        ) {
            return MarkdownEdit(
                Utf16Range(start - 1, end + 1), selected, Utf16Range.ofLength(start - 1, selection.length),
            )
        }
        return MarkdownEdit(selection, "$char$selected$closer", Utf16Range(start + 1, end + 1))
    }

    private fun shiftClosers(range: Utf16Range, length: Int) {
        closers.removeAll { it >= range.start && it < range.endExclusive }
        for (index in closers.indices) {
            if (closers[index] >= range.endExclusive) closers[index] += length - range.length
        }
    }

    private fun caret(offset: Int) = Utf16Range.ofLength(offset, 0)

    private companion object {
        val autoClose = mapOf('(' to ')', '[' to ']', '{' to '}', '"' to '"', '\'' to '\'', '`' to '`')
        const val symmetric = "\"'`"
        const val closeBefore = ")]},.;:!?\"'`"
    }
}

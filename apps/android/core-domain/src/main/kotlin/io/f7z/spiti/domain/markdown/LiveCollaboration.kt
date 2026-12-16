package io.f7z.spiti.domain.markdown

import java.text.BreakIterator

/**
 * Half-open UTF-16 code-unit range `[start, endExclusive)` matching Swift `NSRange` / `Range<Int>`
 * offsets so live presence, highlights, hashtags, and editor projections align across iOS and Android.
 */
data class Utf16Range(
    val start: Int,
    val endExclusive: Int,
) {
    init {
        require(start >= 0) { "Utf16Range.start must be >= 0, was $start" }
        require(endExclusive >= start) {
            "Utf16Range.endExclusive ($endExclusive) must be >= start ($start)"
        }
    }

    val length: Int get() = endExclusive - start
    val isEmpty: Boolean get() = endExclusive <= start

    fun contains(offset: Int): Boolean = offset in start until endExclusive

    fun intersects(other: Utf16Range): Boolean =
        minOf(endExclusive, other.endExclusive) > maxOf(start, other.start)

    fun union(other: Utf16Range): Utf16Range =
        Utf16Range(minOf(start, other.start), maxOf(endExclusive, other.endExclusive))

    fun substring(text: String): String = text.substring(start, endExclusive)

    companion object {
        fun ofLength(start: Int, length: Int): Utf16Range {
            require(length >= 0) { "length must be >= 0, was $length" }
            return Utf16Range(start, start + length)
        }
    }
}

data class AuthoredRange(
    val author: String,
    val range: Utf16Range,
) {
    constructor(author: String, start: Int, endExclusive: Int) : this(
        author = author,
        range = Utf16Range(start, endExclusive),
    )
}

data class TextSplice(
    val start: Int,
    val removed: Int,
    val inserted: Int,
) {
    companion object {
        /**
         * Computes the minimal single-splice UTF-16 edit transforming [old] into [new],
         * or `null` if the strings are identical.
         */
        fun diff(old: String, new: String): TextSplice? {
            if (old == new) return null
            var prefix = 0
            val minCount = minOf(old.length, new.length)
            while (prefix < minCount && old[prefix] == new[prefix]) {
                prefix += 1
            }
            var oldEnd = old.length
            var newEnd = new.length
            while (oldEnd > prefix && newEnd > prefix && old[oldEnd - 1] == new[newEnd - 1]) {
                oldEnd -= 1
                newEnd -= 1
            }
            return TextSplice(
                start = prefix,
                removed = oldEnd - prefix,
                inserted = newEnd - prefix,
            )
        }
    }
}

/**
 * Maintains per-author highlighted UTF-16 spans across incremental [TextSplice] edits,
 * coalescing adjacent spans by the same author and capping stored spans at 256.
 */
class LiveEditHighlights(
    initialRanges: List<AuthoredRange> = emptyList(),
) {
    private var _ranges: MutableList<AuthoredRange> = initialRanges.toMutableList()
    val ranges: List<AuthoredRange> get() = _ranges.toList()

    fun clear() {
        _ranges.clear()
    }

    fun apply(splice: TextSplice, author: String?) {
        val start = splice.start
        val end = start + splice.removed
        val delta = splice.inserted - splice.removed

        val projected = mutableListOf<AuthoredRange>()
        for (highlight in _ranges) {
            val prefixEnd = minOf(start, highlight.range.endExclusive)
            if (highlight.range.start < prefixEnd) {
                projected.add(AuthoredRange(highlight.author, highlight.range.start, prefixEnd))
            }
            val suffixStart = maxOf(end, highlight.range.start)
            if (suffixStart < highlight.range.endExclusive) {
                projected.add(
                    AuthoredRange(
                        highlight.author,
                        suffixStart + delta,
                        highlight.range.endExclusive + delta,
                    )
                )
            }
        }

        if (splice.inserted > 0 && !author.isNullOrEmpty()) {
            projected.add(AuthoredRange(author, start, start + splice.inserted))
        }

        projected.sortBy { it.range.start }

        val merged = mutableListOf<AuthoredRange>()
        for (highlight in projected) {
            val last = merged.lastOrNull()
            if (last != null &&
                last.author == highlight.author &&
                last.range.endExclusive == highlight.range.start
            ) {
                merged[merged.lastIndex] = AuthoredRange(
                    author = last.author,
                    start = last.range.start,
                    endExclusive = highlight.range.endExclusive,
                )
            } else {
                merged.add(highlight)
            }
        }

        if (merged.size > MAX_HIGHLIGHTS) {
            _ranges = merged.subList(merged.size - MAX_HIGHLIGHTS, merged.size).toMutableList()
        } else {
            _ranges = merged
        }
    }

    override fun equals(other: Any?): Boolean =
        other is LiveEditHighlights && _ranges == other._ranges

    override fun hashCode(): Int = _ranges.hashCode()

    override fun toString(): String = "LiveEditHighlights(ranges=$_ranges)"

    companion object {
        const val MAX_HIGHLIGHTS = 256
    }
}

object LiveCursor {
    /**
     * Clamps [offset] to [text] UTF-16 bounds and snaps backwards to the start of any
     * multi-unit surrogate pair or composed character sequence (grapheme cluster).
     */
    fun boundaryAtOrBefore(offset: Int, text: String): Int {
        val clamped = offset.coerceIn(0, text.length)
        if (clamped >= text.length) return text.length
        if (clamped == 0) return 0

        // Avoid splitting a UTF-16 surrogate pair even if BreakIterator splits elsewhere.
        var candidate = if (Character.isLowSurrogate(text[clamped]) &&
            Character.isHighSurrogate(text[clamped - 1])
        ) {
            clamped - 1
        } else {
            clamped
        }

        // Check ZWJ emoji cluster boundary first (JDK 17 BreakIterator may split ZWJ sequences).
        val emojiCluster = enclosingEmojiCluster(text, candidate)
        if (emojiCluster != null) {
            return emojiCluster.start
        }

        val iterator = BreakIterator.getCharacterInstance()
        iterator.setText(text)
        if (!iterator.isBoundary(candidate)) {
            val prev = iterator.preceding(candidate)
            if (prev != BreakIterator.DONE) {
                candidate = prev
            }
        }
        return candidate
    }

    /**
     * Projects [selection] from [old] to [new] across the minimal UTF-16 [TextSplice].
     */
    fun project(selection: Utf16Range, old: String, new: String): Utf16Range {
        val splice = TextSplice.diff(old, new) ?: return selection
        val delta = splice.inserted - splice.removed
        val lower = projectOffset(selection.start, splice, delta)
        val upper = projectOffset(selection.endExclusive, splice, delta)
        val safeLower = boundaryAtOrBefore(lower, new)
        val safeUpper = maxOf(safeLower, boundaryAtOrBefore(upper, new))
        return Utf16Range(safeLower, safeUpper)
    }

    private fun projectOffset(offset: Int, splice: TextSplice, delta: Int): Int {
        if (offset <= splice.start) return offset
        if (offset >= splice.start + splice.removed) return offset + delta
        return splice.start + splice.inserted
    }

    private fun enclosingEmojiCluster(text: String, utf16Index: Int): Utf16Range? {
        // Walk code points forward and detect if utf16Index lies inside a ZWJ/variation/flag cluster.
        var i = 0
        while (i < text.length) {
            val clusterStart = i
            val cp = text.codePointAt(i)
            val charCount = Character.charCount(cp)
            i += charCount

            val isFlagStart = cp in 0x1F1E6..0x1F1FF
            if (isFlagStart && i < text.length) {
                val nextCp = text.codePointAt(i)
                if (nextCp in 0x1F1E6..0x1F1FF) {
                    i += Character.charCount(nextCp)
                    if (utf16Index in clusterStart until i) {
                        return Utf16Range(clusterStart, i)
                    }
                    continue
                }
            }

            if (isEmojiLikeCodePoint(cp) || isKeycapBase(cp)) {
                var validKeycap = false
                var sawZwj = false
                while (i < text.length) {
                    val next = text.codePointAt(i)
                    when {
                        next == 0xFE0F || next in 0x1F3FB..0x1F3FF || next in 0xE0020..0xE007F -> {
                            i += Character.charCount(next)
                        }
                        next == 0x20E3 -> {
                            validKeycap = isKeycapBase(cp)
                            i += Character.charCount(next)
                        }
                        next == 0x200D -> {
                            val afterZwj = i + Character.charCount(next)
                            if (afterZwj < text.length && isEmojiLikeCodePoint(text.codePointAt(afterZwj))) {
                                sawZwj = true
                                i = afterZwj + Character.charCount(text.codePointAt(afterZwj))
                            } else {
                                break
                            }
                        }
                        else -> break
                    }
                }
                if ((sawZwj || validKeycap || i > clusterStart + charCount) && utf16Index in clusterStart until i) {
                    return Utf16Range(clusterStart, i)
                }
            }
        }
        return null
    }
}

package io.f7z.spiti.domain.markdown

import java.util.Locale
import java.util.regex.Pattern

data class HashtagSpan(
    val range: Utf16Range,
    val tag: String,
)

data class PageHashtagMetadata(
    val allPageTags: List<String>,
    val nonChecklistTags: List<String>,
)

/**
 * Single authoritative hashtag parser matching iOS `WorkspaceHashtags.spans(in:)`.
 *
 * Notice that `spans(text)` and `extract(text)` intentionally match iOS `WorkspaceIndex`
 * (excluding inline code spans, link destinations, and `http(s)://` URLs, while NOT excluding
 * fenced code blocks). Use [extractBlockFiltered] / [extractExcludingCodeBlocks] when filtering
 * blocks per `MarkdownBlocks` / `WorkspacePageFilterMetadata` (Todos, Calendar, prose).
 */
object WorkspaceHashtags {
    // Combine \s with \p{Z} so Unicode spaces (\u00A0, \u2009, \u3000) work on both JVM and Android ART.
    private val hashtagPattern: Pattern = Pattern.compile(
        "(^|[\\s\\p{Z}(\\[{,:;])(#([\\p{L}\\p{N}][^\\s\\p{Z}]*))",
    )
    private val letterPattern: Pattern = Pattern.compile("\\p{L}")
    private val enclosingDelimiters = mapOf("(" to ")", "[" to "]", "{" to "}")
    private val trailingPunctuation = setOf('.', ',', ';', ':', '!', '?')
    private val codeSpanPattern: Pattern = Pattern.compile("`[^`\\r\\n]+`")
    private val linkUrlPattern: Pattern = Pattern.compile("\\]\\([^)\\r\\n]+\\)")
    private val bareUrlPattern: Pattern = Pattern.compile("https?://\\S+", Pattern.CASE_INSENSITIVE)

    fun spans(text: String): List<HashtagSpan> {
        if (text.isEmpty()) return emptyList()

        val excluded = buildList {
            addAllMatches(codeSpanPattern, text)
            addAllMatches(linkUrlPattern, text)
            addAllMatches(bareUrlPattern, text)
        }

        val results = mutableListOf<HashtagSpan>()
        val matcher = hashtagPattern.matcher(text)
        while (matcher.find()) {
            val opening = matcher.group(1) ?: ""
            var hashStart = matcher.start(2)
            var hashEnd = matcher.end(2)
            val nameStart = matcher.start(3)
            var nameEnd = matcher.end(3)

            while (nameEnd > nameStart && text[nameEnd - 1] in trailingPunctuation) {
                hashEnd -= 1
                nameEnd -= 1
            }

            val closing = enclosingDelimiters[opening]
            if (closing != null && nameEnd > nameStart && text.substring(nameStart, nameEnd).endsWith(closing)) {
                hashEnd -= 1
                nameEnd -= 1
                while (nameEnd > nameStart && text[nameEnd - 1] in trailingPunctuation) {
                    hashEnd -= 1
                    nameEnd -= 1
                }
            }

            if (hashEnd <= hashStart || nameEnd <= nameStart) continue
            val candidate = text.substring(nameStart, nameEnd)
            if (!letterPattern.matcher(candidate).find()) continue

            val hashRange = Utf16Range(hashStart, hashEnd)
            if (excluded.any { it.intersects(hashRange) }) {
                continue
            }

            val rawTag = candidate.lowercase(Locale.ROOT)
            results.add(HashtagSpan(range = hashRange, tag = rawTag))
        }
        return results
    }

    fun extract(text: String): List<String> {
        val seen = HashSet<String>()
        val ordered = mutableListOf<String>()
        for (span in spans(text)) {
            if (seen.add(span.tag)) {
                ordered.add(span.tag)
            }
        }
        return ordered
    }

    /**
     * Extracts page hashtags excluding fenced code blocks (matching iOS `WorkspacePageFilterMetadata`),
     * returning both all non-code tags and non-checklist tags.
     */
    fun extractBlockFiltered(body: String): PageHashtagMetadata {
        val blocks = MarkdownBlocks.parse(body)
        val allOrdered = mutableListOf<String>()
        val allSeen = HashSet<String>()
        val nonChecklistOrdered = mutableListOf<String>()
        val nonChecklistSeen = HashSet<String>()

        for (block in blocks) {
            if (block.kind == MarkdownBlockKind.CodeBlock) continue
            for (tag in extract(block.rawText)) {
                if (allSeen.add(tag)) {
                    allOrdered.add(tag)
                }
                if (!block.isChecklist && nonChecklistSeen.add(tag)) {
                    nonChecklistOrdered.add(tag)
                }
            }
        }
        return PageHashtagMetadata(
            allPageTags = allOrdered,
            nonChecklistTags = nonChecklistOrdered,
        )
    }

    fun extractExcludingCodeBlocks(body: String): List<String> =
        extractBlockFiltered(body).allPageTags

    fun spansExcludingCodeBlocks(body: String): List<HashtagSpan> {
        if (body.isEmpty()) return emptyList()
        val codeRanges = MarkdownBlocks.parse(body)
            .filter { it.kind == MarkdownBlockKind.CodeBlock }
            .map { it.lineRange }
        if (codeRanges.isEmpty()) return spans(body)
        return spans(body).filter { span ->
            codeRanges.none { it.intersects(span.range) }
        }
    }

    private fun MutableList<Utf16Range>.addAllMatches(pattern: Pattern, text: String) {
        val matcher = pattern.matcher(text)
        while (matcher.find()) {
            add(Utf16Range(matcher.start(), matcher.end()))
        }
    }
}

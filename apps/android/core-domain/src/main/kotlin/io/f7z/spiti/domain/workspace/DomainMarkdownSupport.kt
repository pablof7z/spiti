package io.f7z.spiti.domain.workspace

import java.text.Collator
import java.util.Locale

internal object DomainCollator {
    private val secondaryCache = ThreadLocal<Pair<Locale, Collator>>()
    private val tertiaryCache = ThreadLocal<Pair<Locale, Collator>>()

    private fun collator(cache: ThreadLocal<Pair<Locale, Collator>>, strength: Int): Collator {
        val locale = Locale.getDefault()
        val existing = cache.get()
        if (existing != null && existing.first == locale) {
            return existing.second
        }
        val created = Collator.getInstance(locale).apply {
            this.strength = strength
            this.decomposition = Collator.CANONICAL_DECOMPOSITION
        }
        cache.set(locale to created)
        return created
    }

    fun compareCaseInsensitive(a: String, b: String): Int =
        collator(secondaryCache, Collator.SECONDARY).compare(a, b)

    fun compareStandard(a: String, b: String): Int {
        val sec = collator(secondaryCache, Collator.SECONDARY)
        var ia = 0
        var ib = 0
        while (ia < a.length && ib < b.length) {
            val ca = a[ia]
            val cb = b[ib]
            if (ca in '0'..'9' && cb in '0'..'9') {
                var ea = ia
                while (ea < a.length && a[ea] in '0'..'9') ea++
                var eb = ib
                while (eb < b.length && b[eb] in '0'..'9') eb++
                val sa = a.substring(ia, ea).trimStart('0')
                val sb = b.substring(ib, eb).trimStart('0')
                if (sa.length != sb.length) return sa.length.compareTo(sb.length)
                val numCmp = sa.compareTo(sb)
                if (numCmp != 0) return numCmp
                val lenCmp = (ea - ia).compareTo(eb - ib)
                if (lenCmp != 0) return lenCmp
                ia = ea
                ib = eb
            } else {
                var ea = ia
                val aIsDigit = ca in '0'..'9'
                while (ea < a.length && (a[ea] in '0'..'9') == aIsDigit) ea++
                var eb = ib
                val bIsDigit = cb in '0'..'9'
                while (eb < b.length && (b[eb] in '0'..'9') == bIsDigit) eb++
                val cmp = sec.compare(a.substring(ia, ea), b.substring(ib, eb))
                if (cmp != 0) return cmp
                ia = ea
                ib = eb
            }
        }
        if (ia < a.length || ib < b.length) {
            return (a.length - ia).compareTo(b.length - ib)
        }
        return collator(tertiaryCache, Collator.TERTIARY).compare(a, b)
    }
}

internal object DomainPlainSummary {
    private val backtickFencePattern = Regex("""^[ \t]{0,3}(`{3,})([^`\r\n]*)$""")
    private val tildeFencePattern = Regex("""^[ \t]{0,3}(~{3,})([^~\r\n]*)$""")
    private val horizontalRulePattern = Regex("""^(?:[-*_][ \t]*){3,}$|^={3,}$""")
    private val tableSeparatorPattern = Regex("""^\|?[ \t]*:?-{3,}:?(?:[ \t]*\|[ \t]*:?-{3,}:?)*[ \t]*\|?$""")
    private val referenceDefPattern = Regex("""^\[(?:\\.|[^\[\]\r\n])+\]:[ \t]+\S.*$""")
    private val htmlCommentPattern = Regex("""<!--.*?-->""")
    private val htmlBreakPattern = Regex("""<br\s*/?>""", RegexOption.IGNORE_CASE)
    private val leadingHeadingPattern = Regex("""^[ \t]*#{1,6}(?:[ \t]+|$)""")
    private val leadingH1Pattern = Regex("""^[ \t]{0,3}#(?:[ \t]+|$)""")
    private val trailingHeadingHashesPattern = Regex("""[ \t]+#+[ \t]*$""")
    private val leadingBlockPattern = Regex(
        """^[ \t]*(?:[-+*][ \t]+\[[ xX]\](?:[ \t]+|$)|[-+*](?:[ \t]+|$)|\d+[.)][ \t]+|>[ \t]*)"""
    )
    private val inlineCodePattern = Regex("""(?<!`)(`+)(?!`)([^\r\n]+?)(?<!`)\1(?!`)""")
    private val inlineImagePattern = Regex("""!\[(?:\\.|[^\[\]\r\n])*\]\((?:[^()\r\n]|\([^()\r\n]*\))*\)""")
    private val referenceImagePattern = Regex("""!\[(?:\\.|[^\[\]\r\n])*\]\[[^\[\]\r\n]*\]""")
    private val inlineLinkPattern = Regex("""\[((?:\\.|[^\[\]\r\n])*)\]\((?:[^()\r\n]|\([^()\r\n]*\))*\)""")
    private val referenceLinkPattern = Regex("""\[((?:\\.|[^\[\]\r\n])+)\]\[[^\[\]\r\n]*\]""")
    private val wikilinkPattern = Regex("""\\?\[\\?\[([^\[\]\r\n]+?)\\?\]\\?\]""")
    private val bareFileLinkPattern = Regex("""(?<!\])\[([^\[\]\r\n]+\.md)\](?!\()""", RegexOption.IGNORE_CASE)
    private val autolinkUrlPattern = Regex("""<(https?://[^>\s]+)>""", RegexOption.IGNORE_CASE)
    private val autolinkMailtoPattern = Regex("""<mailto:([^>\s]+)>""", RegexOption.IGNORE_CASE)
    private val boldItalicStarPattern = Regex("""\*\*\*(?![\s*])((?:[^*\r\n]|\*(?!\*\*))+?)(?<!\s)\*\*\*""")
    private val boldItalicUnderscorePattern = Regex(
        """(?<![\p{L}\p{N}_])___(?![\s_])((?:[^_\r\n]|_(?!__))+?)(?<!\s)___(?![\p{L}\p{N}_])"""
    )
    private val boldPattern = Regex("""\*\*(?![\s*])((?:[^*\r\n]|\*(?!\*))+?)(?<!\s)\*\*""")
    private val boldUnderscorePattern = Regex(
        """(?<![\p{L}\p{N}_])__(?![\s_])((?:[^_\r\n]|_(?!_))+?)(?<!\s)__(?![\p{L}\p{N}_])"""
    )
    private val italicPattern = Regex("""(?<!\*)\*(?![\s*])([^*\r\n]+?)(?<!\s)\*(?!\*)""")
    private val italicUnderscorePattern = Regex(
        """(?<![\p{L}\p{N}_])_(?![\s_])([^_\r\n]+?)(?<!\s)_(?![\p{L}\p{N}_])"""
    )
    private val strikePattern = Regex("""~~(?![\s~])([^~\r\n]+?)(?<!\s)~~""")
    private val escapePattern = Regex("""\\([\\`*_{}\[\]()#+\-.!~|])""")
    private val whitespaceCollapsePattern = Regex("""[ \t]{2,}""")

    data class Summary(val title: String, val preview: String?, val isUntitled: Boolean)

    fun summarize(text: String): Summary {
        val nonEmptyLines = plainLines(text)
        val explicit = explicitTitle(text)
        return if (explicit != null) {
            Summary(
                title = explicit,
                preview = nonEmptyLines.getOrNull(1),
                isUntitled = false
            )
        } else {
            Summary(
                title = "Untitled",
                preview = nonEmptyLines.firstOrNull(),
                isUntitled = true
            )
        }
    }

    fun codeFenceDelimiter(line: String): Triple<Char, Int, String>? {
        backtickFencePattern.matchEntire(line)?.let { m ->
            return Triple('`', m.groupValues[1].length, m.groupValues[2].trim())
        }
        tildeFencePattern.matchEntire(line)?.let { m ->
            return Triple('~', m.groupValues[1].length, m.groupValues[2].trim())
        }
        return null
    }

    fun explicitTitle(markdown: String): String? {
        for (rawLine in markdown.split('\n')) {
            val line = rawLine.removeSuffix("\r")
            val trimmed = line.trim()
            if (trimmed.isEmpty()) continue
            if (codeFenceDelimiter(line) != null) return null
            if (!leadingH1Pattern.containsMatchIn(trimmed)) return null
            val cleaned = plainLine(line)
            return cleaned.takeIf { it.isNotEmpty() }
        }
        return null
    }

    fun plainLine(line: String): String {
        var result = line.trim()
        if (result.isEmpty()) return ""
        if (codeFenceDelimiter(result) != null) return ""
        if (horizontalRulePattern.matches(result) ||
            tableSeparatorPattern.matches(result) ||
            referenceDefPattern.matches(result)
        ) {
            return ""
        }

        result = htmlCommentPattern.replace(result, "")
        result = htmlBreakPattern.replace(result, " ").trim()
        if (result.isEmpty()) return ""

        while (true) {
            val headingMatch = leadingHeadingPattern.find(result)
            if (headingMatch != null) {
                result = result.substring(headingMatch.range.last + 1)
                result = trailingHeadingHashesPattern.replace(result, "")
                continue
            }
            val blockMatch = leadingBlockPattern.find(result)
            if (blockMatch != null) {
                result = result.substring(blockMatch.range.last + 1)
                continue
            }
            break
        }
        result = result.trim()
        if (result.isEmpty()) return ""

        val codeSpans = mutableListOf<String>()
        result = inlineCodePattern.replace(result) { m ->
            val idx = codeSpans.size
            codeSpans.add(m.groupValues[2])
            "\uFFFC$idx\uFFFC"
        }

        result = inlineImagePattern.replace(result, "")
        result = referenceImagePattern.replace(result, "")
        result = inlineLinkPattern.replace(result) { m -> m.groupValues[1] }
        result = referenceLinkPattern.replace(result) { m -> m.groupValues[1] }
        result = wikilinkPattern.replace(result) { m ->
            val inner = m.groupValues[1]
            val pipe = inner.indexOf('|')
            if (pipe >= 0) {
                inner.substring(pipe + 1).trim()
            } else {
                val target = inner.substringBefore('#').trim()
                if (target.lowercase().endsWith(".md")) {
                    WorkspacePath.displayName(target)
                } else {
                    target.split('/').lastOrNull() ?: target
                }
            }
        }
        result = bareFileLinkPattern.replace(result) { m ->
            WorkspacePath.displayName(m.groupValues[1])
        }
        result = autolinkUrlPattern.replace(result) { it.groupValues[1] }
        result = autolinkMailtoPattern.replace(result) { it.groupValues[1] }

        result = boldItalicStarPattern.replace(result) { it.groupValues[1] }
        result = boldItalicUnderscorePattern.replace(result) { it.groupValues[1] }
        result = boldPattern.replace(result) { it.groupValues[1] }
        result = boldUnderscorePattern.replace(result) { it.groupValues[1] }
        result = italicPattern.replace(result) { it.groupValues[1] }
        result = italicUnderscorePattern.replace(result) { it.groupValues[1] }
        result = strikePattern.replace(result) { it.groupValues[1] }

        if (result.startsWith("|") && result.endsWith("|") && result.length >= 2) {
            val cells = result.substring(1, result.length - 1)
                .split('|')
                .map { it.trim() }
                .filter { it.isNotEmpty() }
            result = cells.joinToString(" · ")
        }

        result = escapePattern.replace(result) { it.groupValues[1] }
        for ((idx, content) in codeSpans.withIndex()) {
            result = result.replace("\uFFFC$idx\uFFFC", content)
        }
        result = whitespaceCollapsePattern.replace(result, " ")
        return result.trim()
    }

    fun plainLines(markdown: String): List<String> {
        val lines = mutableListOf<String>()
        var openFence: Pair<Char, Int>? = null
        for (raw in markdown.split('\n')) {
            val line = raw.removeSuffix("\r")
            val fence = codeFenceDelimiter(line)
            if (fence != null) {
                val current = openFence
                if (current != null) {
                    if (fence.first == current.first && fence.second >= current.second && fence.third.isEmpty()) {
                        openFence = null
                    }
                } else {
                    openFence = fence.first to fence.second
                }
                continue
            }
            val cleaned = if (openFence != null) line.trim() else plainLine(line)
            if (cleaned.isNotEmpty()) lines.add(cleaned)
        }
        return lines
    }

    fun plainText(markdown: String): String = plainLines(markdown).joinToString("\n")
}

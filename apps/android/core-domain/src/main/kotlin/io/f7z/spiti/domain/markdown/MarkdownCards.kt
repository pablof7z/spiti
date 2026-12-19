package io.f7z.spiti.domain.markdown

fun formatWikilink(target: String, alias: String? = null): String {
    val separatorAndAlias = alias?.takeIf { it.isNotBlank() }?.let { "|$it" }.orEmpty()
    return "[[$target$separatorAndAlias]]"
}

data class MarkdownCard(
    val target: String,
    val label: String?,
    val subtitle: String?,
    val lineIndex: Int = -1,
    val usesWikilink: Boolean = true,
) {
    fun markdownLine(): String {
        val link = if (usesWikilink && !target.startsWith("https://") && !target.startsWith("http://")) {
            formatWikilink(target, label)
        } else {
            "[${label?.takeIf { it.isNotBlank() } ?: target}]($target)"
        }
        val description = subtitle?.takeIf { it.isNotBlank() }?.let { " — $it" }.orEmpty()
        return "- $link$description"
    }
}

data class MarkdownCards(val items: List<MarkdownCard>, val colors: List<MarkdownCardColor>) {
    fun colorAt(index: Int): MarkdownCardColor? = if (colors.isEmpty()) null else colors[index % colors.size]

    fun replacingItems(source: String, updated: List<MarkdownCard>): String {
        val originalByLine = items.associateBy { it.lineIndex }
        val updatedByLine = updated.filter { it.lineIndex >= 0 }.associateBy { it.lineIndex }
        val newline = if ("\r\n" in source) "\r\n" else "\n"
        val lines = source.split(newline).mapIndexedNotNull { index, line ->
            val original = originalByLine[index] ?: return@mapIndexedNotNull line
            val replacement = updatedByLine[index] ?: return@mapIndexedNotNull null
            if (replacement == original) line else replacement.markdownLine()
        }
        val additions = updated.filter { it.lineIndex < 0 }.map { it.markdownLine() }
        return (lines + additions).joinToString(newline)
    }

    companion object {
        fun parse(source: String): MarkdownCards? {
            val items = mutableListOf<MarkdownCard>()
            val colors = mutableListOf<MarkdownCardColor>()
            var paletteIndent: Int? = null
            for ((lineIndex, line) in source.lineSequence().withIndex()) {
                val trimmed = line.trim()
                if (trimmed.isEmpty()) continue
                val indent = line.takeWhile { it == ' ' || it == '\t' }.fold(0) { count, char -> count + if (char == '\t') 4 else 1 }
                val bulleted = trimmed.length > 1 && trimmed[0] in "-*+" && trimmed[1] == ' '
                val value = if (bulleted) trimmed.drop(2).trim() else trimmed
                if (value.startsWith("colors:", ignoreCase = true)) {
                    val inline = value.substringAfter(':').trim().removeSurrounding("[", "]")
                    paletteIndent = if (inline.isEmpty()) indent else null
                    for (token in splitPalette(inline)) MarkdownCardColor.parse(token)?.let(colors::add)
                    continue
                }
                val activeIndent = paletteIndent
                if (activeIndent != null && indent >= activeIndent) {
                    val color = MarkdownCardColor.parse(value)
                    if (color != null && (indent > activeIndent || bulleted)) {
                        colors.add(color)
                        continue
                    }
                    if (indent > activeIndent) continue
                }
                paletteIndent = null
                parseLink(value)?.let { items.add(it.copy(lineIndex = lineIndex)) }
            }
            return if (items.isEmpty()) null else MarkdownCards(items, colors)
        }

        private fun parseLink(value: String): MarkdownCard? {
            if (value.startsWith("[[")) {
                val end = value.indexOf("]]")
                if (end < 0) return null
                val inner = value.substring(2, end)
                val target = inner.substringBefore('|').trim()
                val alias = inner.substringAfter('|', "").trim().ifEmpty { null }
                return target.takeIf { it.isNotEmpty() }?.let {
                    MarkdownCard(it, alias, subtitle(value.substring(end + 2)))
                }
            }
            if (!value.startsWith("[")) return null
            val labelEnd = matchingDelimiter(value, 0, '[', ']') ?: return null
            val destinationStart = labelEnd + 1
            if (value.getOrNull(destinationStart) != '(') return null
            val destinationEnd = matchingDelimiter(value, destinationStart, '(', ')') ?: return null
            val label = value.substring(1, labelEnd).trim().ifEmpty { null }
            if (label?.startsWith("![") == true) return null
            val destination = value.substring(destinationStart + 1, destinationEnd).trim()
            val target = if (destination.startsWith("<")) {
                destination.substringAfter('<').substringBefore('>')
            } else {
                destination.takeWhile { !it.isWhitespace() }
            }
            return target.takeIf { it.isNotEmpty() }?.let {
                MarkdownCard(it, label, subtitle(value.substring(destinationEnd + 1)), usesWikilink = false)
            }
        }

        private fun matchingDelimiter(text: String, start: Int, opening: Char, closing: Char): Int? {
            var depth = 0
            var escaped = false
            for (index in start until text.length) {
                val character = text[index]
                if (!escaped) {
                    if (character == opening) depth++
                    if (character == closing && --depth == 0) return index
                }
                escaped = !escaped && character == '\\'
            }
            return null
        }

        private fun subtitle(raw: String): String? =
            raw.trim().trimStart('—', '–', ':', '-').trim().ifEmpty { null }

        private fun splitPalette(inline: String): List<String> {
            val tokens = mutableListOf<String>()
            var depth = 0
            var start = 0
            for ((index, character) in inline.withIndex()) {
                when (character) {
                    '(' -> depth++
                    ')' -> depth = (depth - 1).coerceAtLeast(0)
                    ',' -> if (depth == 0) {
                        tokens.add(inline.substring(start, index))
                        start = index + 1
                    }
                }
            }
            tokens.add(inline.substring(start))
            return tokens
        }
    }
}

data class MarkdownCardColor(val red: Float, val green: Float, val blue: Float, val alpha: Float = 1f) {
    companion object {
        private val named = mapOf(
            "red" to MarkdownCardColor(0.90f, 0.28f, 0.26f),
            "orange" to MarkdownCardColor(0.95f, 0.55f, 0.18f),
            "yellow" to MarkdownCardColor(0.92f, 0.74f, 0.16f),
            "green" to MarkdownCardColor(0.24f, 0.72f, 0.36f),
            "mint" to MarkdownCardColor(0.18f, 0.76f, 0.64f),
            "teal" to MarkdownCardColor(0.18f, 0.66f, 0.76f),
            "cyan" to MarkdownCardColor(0.20f, 0.68f, 0.90f),
            "blue" to MarkdownCardColor(0.22f, 0.52f, 0.95f),
            "indigo" to MarkdownCardColor(0.36f, 0.38f, 0.88f),
            "purple" to MarkdownCardColor(0.62f, 0.36f, 0.88f),
            "pink" to MarkdownCardColor(0.92f, 0.32f, 0.56f),
            "brown" to MarkdownCardColor(0.64f, 0.46f, 0.32f),
            "gray" to MarkdownCardColor(0.55f, 0.56f, 0.60f),
            "grey" to MarkdownCardColor(0.55f, 0.56f, 0.60f),
        )

        fun parse(raw: String, allowNamed: Boolean = true): MarkdownCardColor? {
            val input = raw.trim().trim('"', '\'').trim().lowercase()
            if (allowNamed) named[input]?.let { return it }
            val value = input
            if (value.startsWith('#')) return hex(value.drop(1))
            val mode = value.substringBefore('(')
            if (mode !in setOf("hsl", "hsla", "rgb", "rgba") || !value.endsWith(')')) return null
            val tokens = value.substringAfter('(').dropLast(1).split(',', '/', ' ', '\t').filter { it.isNotEmpty() }
            if (tokens.size !in 3..4) return null
            val alpha = if (tokens.size == 4) fraction(tokens[3], 1f) ?: return null else 1f
            if (mode.startsWith("rgb")) {
                val channels = tokens.take(3).map {
                    val full = if (it.endsWith('%')) 100f else 255f
                    val value = it.removeSuffix("%").toFloatOrNull() ?: return null
                    if (value !in 0f..full) return null
                    value / full
                }
                return MarkdownCardColor(channels[0], channels[1], channels[2], alpha)
            }
            val degrees = tokens[0].removeSuffix("deg").toFloatOrNull()?.takeIf(Float::isFinite) ?: return null
            val saturation = hslChannel(tokens[1]) ?: return null
            val lightness = hslChannel(tokens[2]) ?: return null
            val hue = ((degrees % 360f) + 360f) % 360f
            fun channel(rotation: Float): Float {
                val k = (rotation + hue / 30f) % 12f
                val a = saturation * minOf(lightness, 1f - lightness)
                return (lightness - a * maxOf(-1f, minOf(k - 3f, 9f - k, 1f))).coerceIn(0f, 1f)
            }
            return MarkdownCardColor(channel(0f), channel(8f), channel(4f), alpha)
        }

        private fun hslChannel(text: String): Float? {
            val value = text.removeSuffix("%").toFloatOrNull()?.takeIf(Float::isFinite) ?: return null
            return (if (text.endsWith('%') || value > 1f) value / 100f else value).coerceIn(0f, 1f)
        }

        private fun fraction(text: String, full: Float): Float? {
            val percent = text.endsWith('%')
            val number = text.removeSuffix("%").toFloatOrNull()?.takeIf(Float::isFinite) ?: return null
            return (number / if (percent) 100f else full).coerceIn(0f, 1f)
        }

        private fun hex(value: String): MarkdownCardColor? {
            if (value.length !in listOf(3, 4, 6, 8) || value.any { it !in '0'..'9' && it !in 'a'..'f' }) return null
            val width = if (value.length <= 4) 1 else 2
            val components = value.chunked(width).map { (it.toIntOrNull(16) ?: return null) / if (width == 1) 15f else 255f }
            return MarkdownCardColor(components[0], components[1], components[2], components.getOrElse(3) { 1f })
        }
    }
}

package io.f7z.spiti.domain.views

data class CommandSearchItem(
    val id: String,
    val title: String,
    val category: String,
    val subtitle: String? = null,
    val keywords: List<String> = emptyList(),
)

data class CommandMatch(
    val item: CommandSearchItem,
    val score: Int,
    val titleIndices: List<Int>,
)

object CommandPalette {
    fun filter(
        items: List<CommandSearchItem>,
        query: String,
        recentIds: List<String>,
    ): List<CommandMatch> {
        val recentRanks = recentIds.withIndex().associate { it.value to it.index }
        val text = query.trim()
        if (text.isEmpty()) return items.sortedBy { recentRanks[it.id] ?: Int.MAX_VALUE }
            .map { CommandMatch(it, 0, emptyList()) }

        val tokens = text.split(Regex("\\s+"))
        return items.mapNotNull { item ->
            val title = QuickOpenFuzzyMatcher.match(text, item.title)
            val fields = listOfNotNull(item.category, item.subtitle) + item.keywords
            val direct = (
                listOfNotNull(title?.let { it.score + 200 }) +
                    fields.mapNotNull { QuickOpenFuzzyMatcher.match(text, it)?.let { match -> match.score + 60 } }
                ).maxOrNull()
            val tokenTitles = tokens.map { QuickOpenFuzzyMatcher.match(it, item.title) }
            val combined = tokens.mapIndexed { index, token ->
                (listOfNotNull(tokenTitles[index]?.let { it.score + 100 }) +
                    fields.mapNotNull { QuickOpenFuzzyMatcher.match(token, it)?.let { match -> match.score + 50 } })
                    .maxOrNull()
            }
            val score = direct ?: combined.takeIf { tokens.size > 1 && it.none { part -> part == null } }
                ?.filterNotNull()?.sum() ?: return@mapNotNull null
            val recency = recentRanks[item.id]?.let { (16 - it).coerceAtLeast(1) } ?: 0
            CommandMatch(
                item,
                score + recency,
                title?.matchedIndices ?: tokenTitles.filterNotNull().flatMap { it.matchedIndices }.distinct(),
            )
        }.sortedByDescending { it.score }
    }

    fun move(currentId: String?, by: Int, matches: List<CommandMatch>): String? {
        if (matches.isEmpty()) return null
        val index = matches.indexOfFirst { it.item.id == currentId }
        val next = if (index < 0) {
            if (by < 0) matches.lastIndex else 0
        } else {
            Math.floorMod(index + by, matches.size)
        }
        return matches[next].item.id
    }
}

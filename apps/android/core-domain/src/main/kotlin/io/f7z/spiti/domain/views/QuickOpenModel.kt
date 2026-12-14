package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.workspace.DomainCollator
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspacePath
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.util.Locale
import java.util.UUID

@Serializable
data class QuickOpenHistoryEntry(
    val openCount: Int,
    val lastOpenedAtMs: Long
)

data class QuickOpenFuzzyMatch(
    val score: Int,
    val matchedIndices: List<Int>
)

object QuickOpenFuzzyMatcher {
    fun match(rawQuery: String, rawCandidate: String): QuickOpenFuzzyMatch? {
        val query = rawQuery.lowercase(Locale.ROOT)
        val folded = rawCandidate.lowercase(Locale.ROOT)
        if (query.isEmpty() || folded.isEmpty() || query.length > folded.length) return null

        val positions = IntArray(query.length)
        var cIndex = 0
        for (qi in query.indices) {
            val qChar = query[qi]
            var found = false
            while (cIndex < folded.length) {
                if (charactersMatch(qChar, folded[cIndex])) {
                    positions[qi] = cIndex
                    cIndex++
                    found = true
                    break
                }
                cIndex++
            }
            if (!found) return null
        }

        var bestPositions = positions.toList()
        var bestScore = scoreMatch(positions, rawCandidate, folded)

        if (positions.size > 1) {
            val lastPos = positions.last()
            val tightened = IntArray(query.length)
            tightened[query.lastIndex] = lastPos
            var searchEnd = lastPos - 1
            var valid = true
            for (qi in query.size - 2 downTo 0) {
                var found = false
                var idx = searchEnd
                while (idx >= 0) {
                    if (charactersMatch(query[qi], folded[idx])) {
                        tightened[qi] = idx
                        searchEnd = idx - 1
                        found = true
                        break
                    }
                    idx--
                }
                if (!found) {
                    valid = false
                    break
                }
            }
            if (valid) {
                val tightScore = scoreMatch(tightened, rawCandidate, folded)
                if (tightScore > bestScore) {
                    bestScore = tightScore
                    bestPositions = tightened.toList()
                }
            }
        }

        for (start in rawCandidate.indices) {
            if (start == 0 || rawCandidate[start - 1] != '/') continue
            val segPositions = IntArray(query.length)
            var idx = start
            var ok = true
            for (qi in query.indices) {
                var found = false
                while (idx < folded.length) {
                    if (charactersMatch(query[qi], folded[idx])) {
                        segPositions[qi] = idx
                        idx++
                        found = true
                        break
                    }
                    idx++
                }
                if (!found) {
                    ok = false
                    break
                }
            }
            if (ok) {
                val segScore = scoreMatch(segPositions, rawCandidate, folded)
                if (segScore > bestScore) {
                    bestScore = segScore
                    bestPositions = segPositions.toList()
                }
            }
        }

        return QuickOpenFuzzyMatch(bestScore, bestPositions)
    }

    private val String.size: Int get() = length

    private fun charactersMatch(q: Char, c: Char): Boolean {
        if (q == c) return true
        if ((q == ' ' || q == '-') && (c == ' ' || c == '-' || c == '_')) return true
        return false
    }

    private fun scoreMatch(positions: IntArray, candidate: String, folded: String): Int {
        if (positions.isEmpty()) return 0
        val first = positions.first()
        val last = positions.last()
        var score = 0
        var consecutive = 0

        for (i in positions.indices) {
            val pos = positions[i]
            score += 10
            if (i > 0 && pos == positions[i - 1] + 1) {
                consecutive++
                score += 16 + consecutive * 4
            } else {
                consecutive = 0
                if (i > 0) {
                    val gap = pos - positions[i - 1] - 1
                    score -= minOf(gap * 2, 16)
                }
            }

            if (pos == 0) {
                score += 24
            } else {
                val prev = candidate[pos - 1]
                when {
                    prev == '/' -> score += 28
                    prev == '-' || prev == '_' || prev == ' ' || prev == '.' -> score += 18
                    candidate[pos].isUpperCase() && prev.isLowerCase() -> score += 14
                }
            }
        }

        val span = last - first + 1
        val extraSpan = maxOf(0, span - positions.size)
        score -= extraSpan * 3
        score -= minOf(first, 20)
        score -= minOf(folded.length / 4, 15)
        return score
    }
}

object QuickOpenPathFormatting {
    data class SplitPath(
        val parentPrefix: String,
        val leafFolder: String,
        val filename: String
    )

    private val arrowSeparatorRegex = Regex(""" *-*> *""")
    private val slashWhitespaceRegex = Regex(""" */ *""")
    private val whitespaceRunsRegex = Regex("""\s+""")
    private const val ILLEGAL_CHARS = "\\:*?\"<>|\u0000"

    fun stripMarkdownExtension(path: String): String =
        if (path.lowercase(Locale.ROOT).endsWith(".md")) path.dropLast(3) else path

    fun splitNotePath(notePath: String): SplitPath {
        val stripped = stripMarkdownExtension(notePath)
        val lastSlash = stripped.lastIndexOf('/')
        if (lastSlash < 0) {
            return SplitPath(parentPrefix = "/", leafFolder = "", filename = stripped)
        }
        val folderWithSlash = stripped.substring(0, lastSlash + 1)
        val filename = stripped.substring(lastSlash + 1)
        val folderNoTrailing = folderWithSlash.dropLast(1)
        val prevSlash = folderNoTrailing.lastIndexOf('/')
        if (prevSlash >= 0) {
            val parentPrefix = folderNoTrailing.substring(0, prevSlash + 1)
            val leafFolder = folderNoTrailing.substring(prevSlash + 1) + "/"
            return SplitPath(parentPrefix, leafFolder, filename)
        }
        return SplitPath(parentPrefix = "", leafFolder = folderWithSlash, filename = filename)
    }

    fun splitFolderPath(folderPath: String): SplitPath {
        val normalized = if (folderPath.endsWith("/")) folderPath else "$folderPath/"
        val noTrailing = normalized.dropLast(1)
        val prevSlash = noTrailing.lastIndexOf('/')
        if (prevSlash >= 0) {
            val parentPrefix = noTrailing.substring(0, prevSlash + 1)
            val leafFolder = noTrailing.substring(prevSlash + 1) + "/"
            return SplitPath(parentPrefix, leafFolder, "")
        }
        return SplitPath(parentPrefix = "", leafFolder = normalized, filename = "")
    }

    fun normalizedCreatePath(rawInput: String): String? {
        var text = rawInput.trim()
        if (text.isEmpty()) return null
        text = arrowSeparatorRegex.replace(text, "/")
        text = slashWhitespaceRegex.replace(text, "/")
        text = text.trimStart('/')
        if (text.isEmpty()) return null

        val endsWithSlash = text.endsWith("/")
        val parts = text.split('/').toMutableList()
        if (endsWithSlash) {
            parts.removeAt(parts.lastIndex)
            parts.add("README")
        }

        val cleaned = mutableListOf<String>()
        for (part in parts) {
            val trimmed = part.trim()
            if (trimmed.isEmpty() || trimmed == "." || trimmed == "..") return null
            if (trimmed.any { it in ILLEGAL_CHARS }) return null
            val hyphenated = whitespaceRunsRegex.replace(trimmed, "-")
            if (hyphenated.isEmpty() || hyphenated.startsWith(".")) return null
            cleaned.add(hyphenated)
        }
        if (cleaned.isEmpty()) return null
        var joined = cleaned.joinToString("/")
        if (!joined.lowercase(Locale.ROOT).endsWith(".md")) {
            joined += ".md"
        }
        return joined
    }

    fun initialTitle(notePath: String): String {
        val split = splitNotePath(notePath)
        val rawName = if (split.filename.equals("README", ignoreCase = true) && split.leafFolder.isNotEmpty()) {
            split.leafFolder.dropLast(1)
        } else {
            split.filename
        }
        return rawName.replace('-', ' ').replace('_', ' ').trim()
    }
}

data class QuickOpenItem(
    val kind: Kind,
    val splitPath: QuickOpenPathFormatting.SplitPath,
    val matchedPathIndices: Set<Int>
) {
    sealed class Kind {
        data class Note(
            val path: String,
            val title: String,
            val isPinned: Boolean,
            val openCount: Int
        ) : Kind()

        data class Folder(val path: String) : Kind()
        data class Create(val path: String) : Kind()
    }

    val id: String
        get() = when (kind) {
            is Kind.Note -> "note:${kind.path}"
            is Kind.Folder -> "folder:${kind.path}"
            is Kind.Create -> "create:${kind.path}"
        }

    val notePath: String? get() = (kind as? Kind.Note)?.path
    val isPinned: Boolean get() = (kind as? Kind.Note)?.isPinned == true
    val isCreate: Boolean get() = kind is Kind.Create
    val isFolder: Boolean get() = kind is Kind.Folder

    val completionText: String
        get() = when (kind) {
            is Kind.Note -> QuickOpenPathFormatting.stripMarkdownExtension(kind.path)
            is Kind.Folder -> if (kind.path.endsWith("/")) kind.path else "${kind.path}/"
            is Kind.Create -> QuickOpenPathFormatting.stripMarkdownExtension(kind.path)
        }

    val footerTargetPath: String
        get() = when (kind) {
            is Kind.Note -> QuickOpenPathFormatting.stripMarkdownExtension(kind.path)
            is Kind.Folder -> "${if (kind.path.endsWith("/")) kind.path else "${kind.path}/"}README"
            is Kind.Create -> QuickOpenPathFormatting.stripMarkdownExtension(kind.path)
        }

    val footerVerb: String get() = if (isCreate) "create" else "open"
}

object QuickOpenRanker {
    fun rank(
        rawQuery: String,
        entries: List<WorkspaceEntrySummary>,
        history: Map<String, QuickOpenHistoryEntry>,
        activeFolder: String? = null,
        limit: Int = 50
    ): List<QuickOpenItem> {
        val query = rawQuery.trim()
        val normalizedActiveFolder = activeFolder?.trim('/')?.lowercase(Locale.ROOT).orEmpty()

        if (query.isEmpty()) {
            return rankEmptyQuery(entries, history, normalizedActiveFolder, limit)
        }

        val foldedQuery = query.lowercase(Locale.ROOT)
        val strippedQuery = QuickOpenPathFormatting.stripMarkdownExtension(query)
        val foldedStrippedQuery = strippedQuery.lowercase(Locale.ROOT)
        val existingLowerPaths = entries.mapTo(mutableSetOf()) { it.path.lowercase(Locale.ROOT) }

        data class ScoredCandidate(
            val item: QuickOpenItem,
            val tier: Int,
            val fuzzyScore: Int,
            val isPinned: Boolean,
            val openCount: Int,
            val lastOpenedAtMs: Long,
            val isInActiveFolder: Boolean,
            val updatedAtMs: Long,
            val sortPath: String
        )

        val scored = ArrayList<ScoredCandidate>(entries.size + 8)

        for (entry in entries) {
            val displayPath = QuickOpenPathFormatting.stripMarkdownExtension(entry.path)
            val foldedPath = displayPath.lowercase(Locale.ROOT)
            val split = QuickOpenPathFormatting.splitNotePath(entry.path)
            val foldedFilename = split.filename.lowercase(Locale.ROOT)
            val foldedTitle = entry.title.lowercase(Locale.ROOT)
            val isReadme = WorkspacePath.isReadme(entry.path)
            val leafFolderName = if (split.leafFolder.endsWith("/")) split.leafFolder.dropLast(1) else split.leafFolder
            val foldedLeafFolder = leafFolderName.lowercase(Locale.ROOT)
            val segments = foldedPath.split('/').filter { it.isNotEmpty() }

            val pathMatch = QuickOpenFuzzyMatcher.match(strippedQuery, displayPath)
            val filenameMatch = QuickOpenFuzzyMatcher.match(strippedQuery, split.filename)
            val titleMatch = if (entry.title.isEmpty()) null else QuickOpenFuzzyMatcher.match(query, entry.title)
            if (pathMatch == null && filenameMatch == null && titleMatch == null) continue

            val tier: Int
            val fuzzyScore: Int
            val matchedIndices: Set<Int>

            when {
                entry.path == query || displayPath == strippedQuery -> {
                    tier = 0
                    fuzzyScore = 10_000
                    matchedIndices = (displayPath.indices).toSet()
                }
                entry.path.lowercase(Locale.ROOT) == foldedQuery || foldedPath == foldedStrippedQuery -> {
                    tier = 1
                    fuzzyScore = 9_500
                    matchedIndices = (displayPath.indices).toSet()
                }
                foldedFilename == foldedStrippedQuery ||
                    (isReadme && foldedLeafFolder.isNotEmpty() && foldedLeafFolder == foldedStrippedQuery) ||
                    (foldedTitle.isNotEmpty() && foldedTitle == foldedQuery) -> {
                    tier = 2
                    val filenameExact = foldedFilename == foldedStrippedQuery
                    val readmeFolderExact = isReadme && foldedLeafFolder.isNotEmpty() && foldedLeafFolder == foldedStrippedQuery
                    fuzzyScore = when {
                        filenameExact -> 9_200
                        readmeFolderExact -> 9_100
                        else -> 9_000
                    }
                    matchedIndices = when {
                        filenameExact -> {
                            val offset = displayPath.length - split.filename.length
                            (offset until displayPath.length).toSet()
                        }
                        pathMatch != null -> pathMatch.matchedIndices.toSet()
                        else -> emptySet()
                    }
                }
                foldedFilename.startsWith(foldedStrippedQuery) ||
                    (isReadme && foldedLeafFolder.isNotEmpty() && foldedLeafFolder.startsWith(foldedStrippedQuery)) ||
                    (foldedTitle.isNotEmpty() && foldedTitle.startsWith(foldedQuery)) -> {
                    tier = 3
                    when {
                        foldedFilename.startsWith(foldedStrippedQuery) -> {
                            fuzzyScore = 8_200 - (split.filename.length - strippedQuery.length)
                            val offset = displayPath.length - split.filename.length
                            matchedIndices = (offset until (offset + strippedQuery.length)).toSet()
                        }
                        isReadme && foldedLeafFolder.isNotEmpty() && foldedLeafFolder.startsWith(foldedStrippedQuery) -> {
                            fuzzyScore = 8_100 - (leafFolderName.length - strippedQuery.length)
                            matchedIndices = pathMatch?.matchedIndices?.toSet() ?: emptySet()
                        }
                        else -> {
                            fuzzyScore = 8_000 - (entry.title.length - query.length)
                            matchedIndices = pathMatch?.matchedIndices?.toSet() ?: emptySet()
                        }
                    }
                }
                foldedStrippedQuery in segments || foldedPath.startsWith(foldedStrippedQuery) -> {
                    tier = 4
                    val exactSegment = foldedStrippedQuery in segments
                    fuzzyScore = (if (exactSegment) 7_600 else 7_400) - minOf(displayPath.length, 100)
                    val idx = foldedPath.indexOf(foldedStrippedQuery)
                    matchedIndices = if (idx >= 0) {
                        (idx until (idx + foldedStrippedQuery.length)).toSet()
                    } else {
                        pathMatch?.matchedIndices?.toSet() ?: emptySet()
                    }
                }
                segments.any { it.startsWith(foldedStrippedQuery) } ||
                    foldedFilename.contains(foldedStrippedQuery) ||
                    (foldedTitle.isNotEmpty() && foldedTitle.contains(foldedQuery)) ||
                    foldedPath.contains(foldedStrippedQuery) -> {
                    tier = 5
                    val inFilename = foldedFilename.contains(foldedStrippedQuery)
                    val inTitle = foldedTitle.isNotEmpty() && foldedTitle.contains(foldedQuery)
                    val segmentPrefix = segments.any { it.startsWith(foldedStrippedQuery) }
                    fuzzyScore = when {
                        inFilename -> 6_300
                        inTitle -> 6_200
                        segmentPrefix -> 6_100
                        else -> 6_000
                    } - minOf(displayPath.length, 100)
                    val idx = foldedPath.indexOf(foldedStrippedQuery)
                    matchedIndices = if (idx >= 0) {
                        (idx until (idx + foldedStrippedQuery.length)).toSet()
                    } else {
                        pathMatch?.matchedIndices?.toSet() ?: emptySet()
                    }
                }
                else -> {
                    tier = 6
                    val bestFilename = filenameMatch?.let { it.score + 20 } ?: Int.MIN_VALUE
                    val bestPath = pathMatch?.score ?: Int.MIN_VALUE
                    val bestTitle = titleMatch?.let { it.score + 10 } ?: Int.MIN_VALUE
                    fuzzyScore = maxOf(bestFilename, maxOf(bestPath, bestTitle))
                    matchedIndices = when {
                        filenameMatch != null && bestFilename >= bestPath && bestFilename >= bestTitle -> {
                            val offset = displayPath.length - split.filename.length
                            filenameMatch.matchedIndices.mapTo(mutableSetOf()) { it + offset }
                        }
                        pathMatch != null -> pathMatch.matchedIndices.toSet()
                        else -> emptySet()
                    }
                }
            }

            val hist = history[entry.path.lowercase(Locale.ROOT)]
            val entryFolder = WorkspacePath.parentDirectory(entry.path).lowercase(Locale.ROOT)
            val inActive = normalizedActiveFolder.isNotEmpty() && entryFolder == normalizedActiveFolder
            val item = QuickOpenItem(
                kind = QuickOpenItem.Kind.Note(
                    path = entry.path,
                    title = entry.title,
                    isPinned = entry.isPinned,
                    openCount = hist?.openCount ?: 0
                ),
                splitPath = split,
                matchedPathIndices = matchedIndices
            )
            scored.add(
                ScoredCandidate(
                    item = item,
                    tier = tier,
                    fuzzyScore = fuzzyScore,
                    isPinned = entry.isPinned,
                    openCount = hist?.openCount ?: 0,
                    lastOpenedAtMs = hist?.lastOpenedAtMs ?: Long.MIN_VALUE,
                    isInActiveFolder = inActive,
                    updatedAtMs = entry.updatedAtMs,
                    sortPath = entry.path
                )
            )
        }

        val folders = mutableSetOf<String>()
        for (entry in entries) {
            var dir = WorkspacePath.parentDirectory(entry.path)
            while (dir.isNotEmpty()) {
                folders.add("$dir/")
                dir = WorkspacePath.parentDirectory(dir)
            }
        }
        for (folder in folders) {
            if (foldedQuery.endsWith("/") && folder.lowercase(Locale.ROOT) == foldedQuery) continue
            val match = QuickOpenFuzzyMatcher.match(query, folder) ?: continue
            val split = QuickOpenPathFormatting.splitFolderPath(folder)
            val leafName = if (split.leafFolder.endsWith("/")) split.leafFolder.dropLast(1) else split.leafFolder
            val foldedLeaf = leafName.lowercase(Locale.ROOT)
            val foldedFolder = folder.lowercase(Locale.ROOT)

            val tier: Int
            val score: Int
            val matchedIndices: Set<Int>
            when {
                foldedFolder == "$foldedQuery/" || foldedLeaf == foldedStrippedQuery -> {
                    tier = 2
                    score = 9_050 - minOf(folder.length, 100)
                    val idx = foldedFolder.indexOf(foldedStrippedQuery)
                    matchedIndices = if (idx >= 0) {
                        (idx until (idx + foldedStrippedQuery.length)).toSet()
                    } else {
                        match.matchedIndices.toSet()
                    }
                }
                foldedLeaf.startsWith(foldedStrippedQuery) || foldedFolder.startsWith(foldedQuery) -> {
                    tier = 3
                    score = (if (foldedLeaf.startsWith(foldedStrippedQuery)) 8_050 else 7_950) - minOf(folder.length, 100)
                    val idx = foldedFolder.indexOf(foldedStrippedQuery)
                    matchedIndices = if (idx >= 0) {
                        (idx until (idx + foldedStrippedQuery.length)).toSet()
                    } else {
                        match.matchedIndices.toSet()
                    }
                }
                foldedLeaf.contains(foldedStrippedQuery) -> {
                    tier = 5
                    score = 6_250 - minOf(folder.length, 100)
                    val idx = foldedFolder.indexOf(foldedStrippedQuery)
                    matchedIndices = if (idx >= 0) {
                        (idx until (idx + foldedStrippedQuery.length)).toSet()
                    } else {
                        match.matchedIndices.toSet()
                    }
                }
                else -> {
                    tier = 6
                    score = match.score - 20
                    matchedIndices = match.matchedIndices.toSet()
                }
            }

            scored.add(
                ScoredCandidate(
                    item = QuickOpenItem(
                        kind = QuickOpenItem.Kind.Folder(folder),
                        splitPath = split,
                        matchedPathIndices = matchedIndices
                    ),
                    tier = tier,
                    fuzzyScore = score,
                    isPinned = false,
                    openCount = 0,
                    lastOpenedAtMs = Long.MIN_VALUE,
                    isInActiveFolder = false,
                    updatedAtMs = Long.MIN_VALUE,
                    sortPath = folder
                )
            )
        }

        scored.sortWith { lhs, rhs ->
            when {
                lhs.tier != rhs.tier -> lhs.tier.compareTo(rhs.tier)
                lhs.fuzzyScore != rhs.fuzzyScore -> rhs.fuzzyScore.compareTo(lhs.fuzzyScore)
                lhs.isPinned != rhs.isPinned -> if (lhs.isPinned) -1 else 1
                lhs.openCount != rhs.openCount -> rhs.openCount.compareTo(lhs.openCount)
                lhs.lastOpenedAtMs != rhs.lastOpenedAtMs -> rhs.lastOpenedAtMs.compareTo(lhs.lastOpenedAtMs)
                lhs.isInActiveFolder != rhs.isInActiveFolder -> if (lhs.isInActiveFolder) -1 else 1
                lhs.updatedAtMs != rhs.updatedAtMs -> rhs.updatedAtMs.compareTo(lhs.updatedAtMs)
                else -> DomainCollator.compareCaseInsensitive(lhs.sortPath, rhs.sortPath)
            }
        }

        val results = scored.take(limit).map { it.item }.toMutableList()
        val createPath = QuickOpenPathFormatting.normalizedCreatePath(query)
        if (createPath != null && createPath.lowercase(Locale.ROOT) !in existingLowerPaths) {
            val createItem = QuickOpenItem(
                kind = QuickOpenItem.Kind.Create(createPath),
                splitPath = QuickOpenPathFormatting.splitNotePath(createPath),
                matchedPathIndices = emptySet()
            )
            val hasNoteMatch = results.any { !it.isFolder }
            if (!hasNoteMatch) {
                results.add(0, createItem)
            } else {
                if (results.size >= limit && results.isNotEmpty()) {
                    results.removeAt(results.lastIndex)
                }
                results.add(createItem)
            }
        }
        return results.take(limit)
    }

    private fun rankEmptyQuery(
        entries: List<WorkspaceEntrySummary>,
        history: Map<String, QuickOpenHistoryEntry>,
        activeFolder: String,
        limit: Int
    ): List<QuickOpenItem> {
        val sorted = entries.sortedWith { lhs, rhs ->
            if (lhs.isPinned != rhs.isPinned) return@sortedWith if (lhs.isPinned) -1 else 1
            val lh = history[lhs.path.lowercase(Locale.ROOT)]
            val rh = history[rhs.path.lowercase(Locale.ROOT)]
            val lCount = lh?.openCount ?: 0
            val rCount = rh?.openCount ?: 0
            if (lCount != rCount) return@sortedWith rCount.compareTo(lCount)
            val lOpened = lh?.lastOpenedAtMs ?: Long.MIN_VALUE
            val rOpened = rh?.lastOpenedAtMs ?: Long.MIN_VALUE
            if (lOpened != rOpened) return@sortedWith rOpened.compareTo(lOpened)
            if (activeFolder.isNotEmpty()) {
                val lActive = WorkspacePath.parentDirectory(lhs.path).lowercase(Locale.ROOT) == activeFolder
                val rActive = WorkspacePath.parentDirectory(rhs.path).lowercase(Locale.ROOT) == activeFolder
                if (lActive != rActive) return@sortedWith if (lActive) -1 else 1
            }
            if (lhs.updatedAtMs != rhs.updatedAtMs) return@sortedWith rhs.updatedAtMs.compareTo(lhs.updatedAtMs)
            DomainCollator.compareCaseInsensitive(lhs.path, rhs.path)
        }
        return sorted.take(limit).map { entry ->
            QuickOpenItem(
                kind = QuickOpenItem.Kind.Note(
                    path = entry.path,
                    title = entry.title,
                    isPinned = entry.isPinned,
                    openCount = history[entry.path.lowercase(Locale.ROOT)]?.openCount ?: 0
                ),
                splitPath = QuickOpenPathFormatting.splitNotePath(entry.path),
                matchedPathIndices = emptySet()
            )
        }
    }
}

@Serializable
data class RecentSearchEntry(
    val id: String = UUID.randomUUID().toString(),
    val summary: String,
    val query: String,
    val filter: FilterGroup,
    val sort: SavedViewSort = SavedViewSort.DEFAULT_RECENT,
    val viewAs: SavedViewPresentation = SavedViewPresentation.NOTES,
    val notesLayout: NotesViewLayout = NotesViewLayout.LIST,
    val todoLayout: TodoViewLayout = TodoViewLayout.NESTED,
    val calendarLayout: CalendarViewLayout = CalendarViewLayout.MONTH,
    val usedAtMs: Long = System.currentTimeMillis()
) {
    val semanticKey: String
        get() = "${summary.trim().lowercase(Locale.ROOT)}|${query.trim().lowercase(Locale.ROOT)}|${viewAs.rawValue}"
}

@Serializable
data class RecentSearchesSnapshot(
    val version: Int = CURRENT_VERSION,
    val items: List<RecentSearchEntry> = emptyList()
) {
    companion object {
        const val CURRENT_VERSION = 1
    }
}

class RecentSearchesStore(rootDirectory: File? = null) {
    private val file: File? = rootDirectory?.let { File(it, "recent-searches.json") }
    private val json = Json {
        ignoreUnknownKeys = true
        prettyPrint = true
        encodeDefaults = true
        explicitNulls = false
        coerceInputValues = true
    }

    var snapshot: RecentSearchesSnapshot = load()
        private set

    val entries: List<RecentSearchEntry> get() = snapshot.items

    fun record(entry: RecentSearchEntry): List<RecentSearchEntry> {
        if (entry.summary.trim().isEmpty()) return entries
        val key = entry.semanticKey
        val updatedItems = (listOf(entry) + snapshot.items.filterNot { it.semanticKey == key })
            .take(MAX_ENTRIES)
        persistIfChanged(snapshot.copy(items = updatedItems))
        return entries
    }

    fun delete(id: String): List<RecentSearchEntry> {
        persistIfChanged(snapshot.copy(items = snapshot.items.filterNot { it.id == id }))
        return entries
    }

    fun clear(): List<RecentSearchEntry> {
        persistIfChanged(snapshot.copy(items = emptyList()))
        return entries
    }

    private fun persistIfChanged(updated: RecentSearchesSnapshot) {
        if (updated == snapshot) return
        snapshot = updated
        val target = file ?: return
        runCatching {
            target.parentFile?.mkdirs()
            val tmp = File(target.parentFile, "${target.name}.tmp")
            tmp.writeText(json.encodeToString(updated), Charsets.UTF_8)
            if (!tmp.renameTo(target)) {
                target.writeText(json.encodeToString(updated), Charsets.UTF_8)
                tmp.delete()
            }
        }
    }

    private fun load(): RecentSearchesSnapshot {
        val target = file ?: return RecentSearchesSnapshot()
        if (!target.exists()) return RecentSearchesSnapshot()
        return runCatching {
            json.decodeFromString<RecentSearchesSnapshot>(target.readText(Charsets.UTF_8))
        }.getOrDefault(RecentSearchesSnapshot())
    }

    companion object {
        const val MAX_ENTRIES = 12
    }
}

@Serializable
data class PersonalViewsSnapshot(
    val version: Int = CURRENT_VERSION,
    val views: List<SavedView> = emptyList()
) {
    companion object {
        const val CURRENT_VERSION = 1
    }
}

class PersonalViewsStore(rootDirectory: File? = null) {
    private val file: File? = rootDirectory?.let { File(it, "personal-views.json") }
    private val json = Json {
        ignoreUnknownKeys = true
        prettyPrint = true
        encodeDefaults = true
        explicitNulls = false
        coerceInputValues = true
    }

    var snapshot: PersonalViewsSnapshot = load()
        private set

    val views: List<SavedView>
        get() = snapshot.views.sortedWith { lhs, rhs ->
            if (lhs.order != rhs.order) {
                lhs.order.compareTo(rhs.order)
            } else {
                DomainCollator.compareCaseInsensitive(lhs.title, rhs.title)
            }
        }

    fun upsert(view: SavedView): List<SavedView> {
        var personal = view.copy(scope = SavedViewScope.PERSONAL)
        val mutable = snapshot.views.toMutableList()
        val existingIdx = mutable.indexOfFirst { it.id == personal.id }
        if (existingIdx >= 0) {
            mutable[existingIdx] = personal
        } else {
            if (personal.order == 0 && mutable.isNotEmpty()) {
                val maxOrder = mutable.maxOfOrNull { it.order } ?: -1
                personal = personal.copy(order = maxOrder + 1)
            }
            mutable.add(personal)
        }
        persistIfChanged(snapshot.copy(views = mutable))
        return views
    }

    fun delete(id: String): List<SavedView> {
        persistIfChanged(snapshot.copy(views = snapshot.views.filterNot { it.id == id }))
        return views
    }

    fun setViews(newViews: List<SavedView>): List<SavedView> {
        val updated = newViews.mapIndexed { idx, v -> v.copy(scope = SavedViewScope.PERSONAL, order = idx) }
        persistIfChanged(snapshot.copy(views = updated))
        return views
    }

    private fun persistIfChanged(updated: PersonalViewsSnapshot) {
        if (updated == snapshot) return
        snapshot = updated
        val target = file ?: return
        runCatching {
            target.parentFile?.mkdirs()
            val tmp = File(target.parentFile, "${target.name}.tmp")
            tmp.writeText(json.encodeToString(updated), Charsets.UTF_8)
            if (!tmp.renameTo(target)) {
                target.writeText(json.encodeToString(updated), Charsets.UTF_8)
                tmp.delete()
            }
        }
    }

    private fun load(): PersonalViewsSnapshot {
        val target = file ?: return PersonalViewsSnapshot()
        if (!target.exists()) return PersonalViewsSnapshot()
        return runCatching {
            json.decodeFromString<PersonalViewsSnapshot>(target.readText(Charsets.UTF_8))
        }.getOrDefault(PersonalViewsSnapshot())
    }
}

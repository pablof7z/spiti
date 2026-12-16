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

class QuickOpenHistoryStore(directory: File) {
    private val file = File(directory, "quick-open-history.json")

    var entries: Map<String, QuickOpenHistoryEntry> = runCatching {
        Json.decodeFromString<Map<String, QuickOpenHistoryEntry>>(file.readText())
    }.getOrDefault(emptyMap())
        private set

    fun recordOpen(path: String, atMs: Long = System.currentTimeMillis()) {
        val key = WorkspacePath.normalize(path)?.lowercase(Locale.ROOT) ?: return
        val previous = entries[key]
        val entry = QuickOpenHistoryEntry(
            openCount = (previous?.openCount ?: 0) + 1,
            lastOpenedAtMs = maxOf(previous?.lastOpenedAtMs ?: atMs, atMs),
        )
        entries = entries + (key to entry)

        val temporary = File(file.parentFile, "${file.name}.tmp")
        try {
            temporary.writeText(Json.encodeToString(entries))
            check(temporary.renameTo(file)) { "Could not save Quick Open history" }
        } finally {
            temporary.delete()
        }
    }
}

data class QuickOpenFuzzyMatch(
    val score: Int,
    val matchedIndices: List<Int>
)

object QuickOpenFuzzyMatcher {
    fun match(rawQuery: String, rawCandidate: String): QuickOpenFuzzyMatch? {
        val query = CharArray(rawQuery.length) { rawQuery[it].lowercaseChar() }
        val folded = CharArray(rawCandidate.length) { rawCandidate[it].lowercaseChar() }
        if (query.isEmpty() || folded.isEmpty() || query.size > folded.size) return null

        val positions = IntArray(query.size)
        var cIndex = 0
        for (qi in query.indices) {
            val qChar = query[qi]
            var found = false
            while (cIndex < folded.size) {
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
        var bestScore = scoreMatch(positions, rawCandidate)

        if (positions.size > 1) {
            val lastPos = positions.last()
            val tightened = IntArray(query.size)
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
                val tightScore = scoreMatch(tightened, rawCandidate)
                if (tightScore > bestScore) {
                    bestScore = tightScore
                    bestPositions = tightened.toList()
                }
            }
        }

        for (start in rawCandidate.indices) {
            if (start == 0 || rawCandidate[start - 1] != '/') continue
            val segPositions = IntArray(query.size)
            var idx = start
            var ok = true
            for (qi in query.indices) {
                var found = false
                while (idx < folded.size) {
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
                val segScore = scoreMatch(segPositions, rawCandidate)
                if (segScore > bestScore) {
                    bestScore = segScore
                    bestPositions = segPositions.toList()
                }
            }
        }

        return QuickOpenFuzzyMatch(bestScore, bestPositions)
    }

    private fun charactersMatch(q: Char, c: Char): Boolean {
        if (q == c) return true
        if ((q == ' ' || q == '-') && (c == ' ' || c == '-' || c == '_')) return true
        return false
    }

    private fun scoreMatch(positions: IntArray, candidate: String): Int {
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
        score -= minOf(candidate.length / 4, 15)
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

data class QuickOpenBreadcrumb(val title: String, val icon: QuickOpenIcon?)

data class QuickOpenIcon(val value: String, val sourcePath: String)

data class QuickOpenItem(
    val kind: Kind,
    val breadcrumbs: List<QuickOpenBreadcrumb>,
    val matchedTitleIndices: Set<Int> = emptySet()
) {
    sealed class Kind {
        data class Note(
            val path: String,
            val title: String,
            val isPinned: Boolean,
            val openCount: Int,
            val icon: QuickOpenIcon?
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
    val isFolder: Boolean get() = kind is Kind.Folder

    val displayTitle: String
        get() = when (kind) {
            is Kind.Note -> kind.title
            is Kind.Folder -> folderTitle(kind.path)
            is Kind.Create -> QuickOpenPathFormatting.initialTitle(kind.path)
        }
}

private fun folderTitle(path: String): String =
    WorkspacePath.displayName(readmePath(path.trimEnd('/')))

private fun readmePath(directory: String): String =
    if (directory.isEmpty()) WorkspacePath.ROOT_README else "$directory/${WorkspacePath.ROOT_README}"

private fun WorkspaceEntrySummary.quickOpenTitle(): String =
    title.trim().ifEmpty { WorkspacePath.displayName(path) }

private fun WorkspaceEntrySummary.quickOpenIcon(): QuickOpenIcon? =
    icon?.trim()?.takeIf(String::isNotEmpty)?.let { QuickOpenIcon(it, path) }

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

        val readmes = entries.filter { WorkspacePath.isReadme(it.path) }
            .associateBy { WorkspacePath.parentDirectory(it.path).lowercase(Locale.ROOT) }
        if (query.isEmpty()) {
            return rankEmptyQuery(entries, history, normalizedActiveFolder, limit, readmes)
        }

        val foldedQuery = query.lowercase(Locale.ROOT)
        val strippedQuery = QuickOpenPathFormatting.stripMarkdownExtension(query.trim('/'))
            .ifEmpty { query }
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
            val parent = WorkspacePath.parentDirectory(entry.path)
            val isReadme = WorkspacePath.isReadme(entry.path)
            val displayPath = if (isReadme) parent.ifEmpty { "/" }
                else QuickOpenPathFormatting.stripMarkdownExtension(entry.path)
            val foldedPath = displayPath.lowercase(Locale.ROOT)
            val filename = displayPath.substringAfterLast('/')
            val foldedFilename = filename.lowercase(Locale.ROOT)
            val title = entry.quickOpenTitle()
            val foldedTitle = title.lowercase(Locale.ROOT)
            val segments = foldedPath.split('/')

            val pathMatch = QuickOpenFuzzyMatcher.match(strippedQuery, displayPath)
            val filenameMatch = QuickOpenFuzzyMatcher.match(strippedQuery, filename)
            val titleMatch = QuickOpenFuzzyMatcher.match(query, title)
            val storagePath = QuickOpenPathFormatting.stripMarkdownExtension(entry.path)
            val exactStoragePath = storagePath.equals(strippedQuery, ignoreCase = true)
            if (pathMatch == null && filenameMatch == null && titleMatch == null && !exactStoragePath) continue

            val tier: Int
            val fuzzyScore: Int
            when {
                entry.path == query || displayPath == strippedQuery -> {
                    tier = 0
                    fuzzyScore = 10_000
                }
                exactStoragePath || foldedPath == foldedStrippedQuery -> {
                    tier = 1
                    fuzzyScore = 9_500
                }
                foldedFilename == foldedStrippedQuery || foldedTitle == foldedQuery -> {
                    tier = 2
                    fuzzyScore = when {
                        foldedFilename != foldedStrippedQuery -> 9_000
                        isReadme -> 9_100
                        else -> 9_200
                    }
                }
                foldedFilename.startsWith(foldedStrippedQuery) || foldedTitle.startsWith(foldedQuery) -> {
                    tier = 3
                    fuzzyScore = when {
                        !foldedFilename.startsWith(foldedStrippedQuery) -> 8_000 - (title.length - query.length)
                        isReadme -> 8_100 - (filename.length - strippedQuery.length)
                        else -> 8_200 - (filename.length - strippedQuery.length)
                    }
                }
                foldedStrippedQuery in segments || foldedPath.startsWith(foldedStrippedQuery) -> {
                    tier = 4
                    val exactSegment = foldedStrippedQuery in segments
                    fuzzyScore = (if (exactSegment) 7_600 else 7_400) - minOf(displayPath.length, 100)
                }
                foldedPath.contains(foldedStrippedQuery) || foldedTitle.contains(foldedQuery) -> {
                    tier = 5
                    fuzzyScore = when {
                        foldedFilename.contains(foldedStrippedQuery) -> 6_300
                        foldedTitle.contains(foldedQuery) -> 6_200
                        segments.any { it.startsWith(foldedStrippedQuery) } -> 6_100
                        else -> 6_000
                    } - minOf(displayPath.length, 100)
                }
                else -> {
                    tier = 6
                    fuzzyScore = maxOf(
                        filenameMatch?.let { it.score + 20 } ?: Int.MIN_VALUE,
                        pathMatch?.score ?: Int.MIN_VALUE,
                        titleMatch?.let { it.score + 10 } ?: Int.MIN_VALUE
                    )
                }
            }

            val hist = history[entry.path.lowercase(Locale.ROOT)]
            val entryFolder = WorkspacePath.parentDirectory(entry.path).lowercase(Locale.ROOT)
            val inActive = normalizedActiveFolder.isNotEmpty() && entryFolder == normalizedActiveFolder
            val item = QuickOpenItem(
                kind = QuickOpenItem.Kind.Note(
                    path = entry.path,
                    title = title,
                    isPinned = entry.isPinned,
                    openCount = hist?.openCount ?: 0,
                    icon = entry.quickOpenIcon()
                ),
                breadcrumbs = breadcrumbs(if (isReadme) WorkspacePath.parentDirectory(parent) else parent, readmes),
                matchedTitleIndices = matchingTitleIndices(query, title, titleMatch)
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
            val directory = folder.trimEnd('/')
            if (directory.lowercase(Locale.ROOT) in readmes) continue
            if (foldedQuery.endsWith("/") && folder.lowercase(Locale.ROOT) == foldedQuery) continue
            val match = QuickOpenFuzzyMatcher.match(strippedQuery, directory) ?: continue
            val title = folderTitle(directory)
            val foldedLeaf = directory.substringAfterLast('/').lowercase(Locale.ROOT)
            val foldedFolder = directory.lowercase(Locale.ROOT)

            val tier: Int
            val score: Int
            when {
                foldedFolder == foldedStrippedQuery || foldedLeaf == foldedStrippedQuery -> {
                    tier = 2
                    score = 9_050 - minOf(folder.length, 100)
                }
                foldedLeaf.startsWith(foldedStrippedQuery) || foldedFolder.startsWith(foldedStrippedQuery) -> {
                    tier = 3
                    score = (if (foldedLeaf.startsWith(foldedStrippedQuery)) 8_050 else 7_950) - minOf(folder.length, 100)
                }
                foldedLeaf.contains(foldedStrippedQuery) -> {
                    tier = 5
                    score = 6_250 - minOf(folder.length, 100)
                }
                else -> {
                    tier = 6
                    score = match.score - 20
                }
            }
            scored.add(
                ScoredCandidate(
                    item = QuickOpenItem(
                        kind = QuickOpenItem.Kind.Folder(folder),
                        breadcrumbs = breadcrumbs(WorkspacePath.parentDirectory(directory), readmes),
                        matchedTitleIndices = matchingTitleIndices(strippedQuery, title)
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
                breadcrumbs = breadcrumbs(WorkspacePath.parentDirectory(createPath), readmes)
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
        limit: Int,
        readmes: Map<String, WorkspaceEntrySummary>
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
            val parent = WorkspacePath.parentDirectory(entry.path)
            val directory = if (WorkspacePath.isReadme(entry.path)) WorkspacePath.parentDirectory(parent) else parent
            QuickOpenItem(
                kind = QuickOpenItem.Kind.Note(
                    path = entry.path,
                    title = entry.quickOpenTitle(),
                    isPinned = entry.isPinned,
                    openCount = history[entry.path.lowercase(Locale.ROOT)]?.openCount ?: 0,
                    icon = entry.quickOpenIcon()
                ),
                breadcrumbs = breadcrumbs(directory, readmes)
            )
        }
    }

    private fun breadcrumbs(
        directory: String,
        readmes: Map<String, WorkspaceEntrySummary>
    ): List<QuickOpenBreadcrumb> {
        if (directory.isEmpty()) return emptyList()
        var path = ""
        return directory.split('/').map { component ->
            path = if (path.isEmpty()) component else "$path/$component"
            val readme = readmes[path.lowercase(Locale.ROOT)]
            QuickOpenBreadcrumb(readme?.quickOpenTitle() ?: folderTitle(path), readme?.quickOpenIcon())
        }
    }

    private fun matchingTitleIndices(
        query: String,
        title: String,
        fuzzy: QuickOpenFuzzyMatch? = QuickOpenFuzzyMatcher.match(query, title)
    ): Set<Int> {
        val start = title.indexOf(query, ignoreCase = true)
        return if (start >= 0) (start until start + query.length).toSet()
        else fuzzy?.matchedIndices?.toSet().orEmpty()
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

package io.f7z.spiti.domain.workspace

import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.markdown.NoteDocument
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

data class NoteChangeInput(
    val id: String,
    val timestampMs: Long,
    val authorId: String? = null,
    val authorName: String? = null,
    val agentSessionId: String? = null,
    val agentSessionTitle: String? = null,
    val actorSystem: String? = null,
    val actorId: String? = null,
    val actorHandle: String? = null,
    val isLocalDevice: Boolean = false,
    val isFolderSync: Boolean = false,
    val isRestore: Boolean = false,
    val markdown: String,
    val previousMarkdown: String? = null,
    val addedLines: Int = 0,
    val removedLines: Int = 0
)

data class NoteChangeEntry(
    val id: String,
    val timestamp: Instant?,
    val authorId: String?,
    val authorName: String,
    val agentSessionId: String? = null,
    val agentSessionTitle: String? = null,
    val actorSystem: String? = null,
    val actorId: String? = null,
    val actorHandle: String? = null,
    val isLocalDevice: Boolean,
    val isFolderSync: Boolean,
    val isRestore: Boolean,
    val isCurrent: Boolean,
    val markdown: String,
    val previousMarkdown: String?,
    val addedLines: Int,
    val removedLines: Int
) {
    val isAgentEdit: Boolean
        get() = !agentSessionId.isNullOrBlank() || !actorHandle.isNullOrBlank()

    val displayAuthorLabel: String
        get() {
            val handle = actorHandle?.trim()
            if (!handle.isNullOrEmpty()) {
                return handle
            }
            val title = agentSessionTitle?.trim()
            if (!title.isNullOrEmpty()) {
                return "Agent \u00B7 $title"
            }
            if (isAgentEdit) {
                return "Agent"
            }
            return authorName
        }

    val isInitialCreation: Boolean
        get() = previousMarkdown == null

    val changeSummaryText: String
        get() {
            if (isRestore) return "Restored earlier version"
            if (isInitialCreation) return "Created note"
            return when {
                addedLines == 0 && removedLines == 0 -> "No text changes"
                addedLines > 0 && removedLines == 0 -> if (addedLines == 1) "+1 line" else "+$addedLines lines"
                addedLines == 0 && removedLines > 0 -> if (removedLines == 1) "\u22121 line" else "\u2212$removedLines lines"
                else -> "+$addedLines \u2212$removedLines lines"
            }
        }

    val previewSnippet: String?
        get() {
            if (isInitialCreation) {
                val bodyLines = NoteLineDiff.lines(NoteDocument(markdown).body)
                for (line in bodyLines) {
                    val cleaned = cleanSnippet(line)
                    if (cleaned.isNotEmpty()) return cleaned
                }
                return null
            }
            val hunks = NoteLineDiff.hunks(previous = previousMarkdown, current = markdown, contextLines = 0)
            for (hunk in hunks) {
                for (line in hunk.lines) {
                    if (line.kind == NoteDiffLineKind.ADDED) {
                        val cleaned = cleanSnippet(line.text)
                        if (cleaned.isNotEmpty()) return cleaned
                    }
                }
            }
            for (hunk in hunks) {
                for (line in hunk.lines) {
                    if (line.kind == NoteDiffLineKind.REMOVED) {
                        val cleaned = cleanSnippet(line.text)
                        if (cleaned.isNotEmpty()) return cleaned
                    }
                }
            }
            return null
        }

    companion object {
        private fun cleanSnippet(raw: String): String {
            var text = raw.trim()
            if (text == "---") return ""
            text = text.trimStart('#').trim()
            when {
                text.startsWith("- [ ] ") || text.startsWith("- [x] ") || text.startsWith("- [X] ") ->
                    text = text.drop(6)
                text.startsWith("- ") || text.startsWith("* ") ->
                    text = text.drop(2)
            }
            return text.trim()
        }

        fun from(
            change: NoteChangeInput,
            isCurrent: Boolean,
            localDisplayName: String,
            roster: HouseholdRoster?
        ): NoteChangeEntry {
            val authorId = change.authorId?.let(MemberReference::parseUuid)
            val resolvedAuthor = run {
                if (authorId != null) {
                    val memberName = roster?.memberById(authorId)?.name?.trim()
                    if (!memberName.isNullOrEmpty()) return@run memberName
                }
                val peerName = change.authorName?.trim()
                if (!peerName.isNullOrEmpty()) return@run peerName
                if (change.isLocalDevice) {
                    val local = localDisplayName.trim()
                    if (local.isNotEmpty()) return@run local
                    val current = roster?.currentMember?.name?.trim()
                    if (!current.isNullOrEmpty()) return@run current
                    return@run "You"
                }
                "Household device"
            }

            val timestamp = if (change.timestampMs > 0L) Instant.ofEpochMilli(change.timestampMs) else null
            return NoteChangeEntry(
                id = change.id,
                timestamp = timestamp,
                authorId = authorId,
                authorName = resolvedAuthor,
                agentSessionId = change.agentSessionId,
                agentSessionTitle = change.agentSessionTitle,
                actorSystem = change.actorSystem,
                actorId = change.actorId,
                actorHandle = change.actorHandle,
                isLocalDevice = change.isLocalDevice,
                isFolderSync = change.isFolderSync,
                isRestore = change.isRestore,
                isCurrent = isCurrent,
                markdown = change.markdown,
                previousMarkdown = change.previousMarkdown,
                addedLines = change.addedLines,
                removedLines = change.removedLines
            )
        }
    }
}

data class NoteChangeDayGroup(
    val id: String,
    val title: String,
    val changes: List<NoteChangeEntry>
) {
    companion object {
        private val sameYearFormatter = DateTimeFormatter.ofPattern("MMM d", Locale.ENGLISH)
        private val otherYearFormatter = DateTimeFormatter.ofPattern("MMM d, yyyy", Locale.ENGLISH)

        fun group(
            changes: List<NoteChangeEntry>,
            now: Instant = Instant.now(),
            zoneId: ZoneId = ZoneId.systemDefault()
        ): List<NoteChangeDayGroup> {
            val groups = mutableListOf<NoteChangeDayGroup>()
            val today = now.atZone(zoneId).toLocalDate()
            val yesterday = today.minusDays(1)
            val currentYear = today.year

            for (change in changes) {
                val (key, title) = if (change.timestamp != null) {
                    val localDate = change.timestamp.atZone(zoneId).toLocalDate()
                    val dayEpoch = localDate.atStartOfDay(zoneId).toEpochSecond()
                    val label = when {
                        localDate == today -> "Today"
                        localDate == yesterday -> "Yesterday"
                        localDate.year == currentYear -> localDate.format(sameYearFormatter)
                        else -> localDate.format(otherYearFormatter)
                    }
                    dayEpoch.toString() to label
                } else {
                    "earlier" to "Earlier"
                }

                val last = groups.lastOrNull()
                if (last != null && last.id == key) {
                    groups[groups.lastIndex] = last.copy(changes = last.changes + change)
                } else {
                    groups.add(NoteChangeDayGroup(id = key, title = title, changes = listOf(change)))
                }
            }
            return groups
        }
    }
}

enum class NoteDiffLineKind {
    CONTEXT,
    ADDED,
    REMOVED
}

data class NoteDiffLine(
    val id: Int,
    val kind: NoteDiffLineKind,
    val text: String
)

data class NoteDiffHunk(
    val id: Int,
    val skippedBeforeCount: Int,
    val lines: List<NoteDiffLine>
)

object NoteLineDiff {
    fun lines(text: String): List<String> =
        if (text.isEmpty()) emptyList() else text.split('\n')

    fun diffLines(previous: String?, current: String): List<NoteDiffLine> {
        val newLines = lines(current)
        if (previous == null) {
            return newLines.mapIndexed { idx, line ->
                NoteDiffLine(id = idx, kind = NoteDiffLineKind.ADDED, text = line)
            }
        }
        val oldLines = lines(previous)

        var prefix = 0
        while (prefix < oldLines.size && prefix < newLines.size && oldLines[prefix] == newLines[prefix]) {
            prefix++
        }
        var suffix = 0
        while (suffix + prefix < oldLines.size &&
            suffix + prefix < newLines.size &&
            oldLines[oldLines.size - 1 - suffix] == newLines[newLines.size - 1 - suffix]
        ) {
            suffix++
        }

        val oldMid = oldLines.subList(prefix, oldLines.size - suffix)
        val newMid = newLines.subList(prefix, newLines.size - suffix)

        val result = ArrayList<Pair<NoteDiffLineKind, String>>(oldLines.size + newLines.size)
        for (i in 0 until prefix) {
            result.add(NoteDiffLineKind.CONTEXT to oldLines[i])
        }

        if (oldMid.isEmpty()) {
            for (line in newMid) result.add(NoteDiffLineKind.ADDED to line)
        } else if (newMid.isEmpty()) {
            for (line in oldMid) result.add(NoteDiffLineKind.REMOVED to line)
        } else if (oldMid.size.toLong() * newMid.size.toLong() <= 160_000L) {
            val m = oldMid.size
            val n = newMid.size
            val dp = Array(m + 1) { IntArray(n + 1) }
            for (i in m - 1 downTo 0) {
                for (j in n - 1 downTo 0) {
                    dp[i][j] = if (oldMid[i] == newMid[j]) {
                        dp[i + 1][j + 1] + 1
                    } else {
                        maxOf(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
            var i = 0
            var j = 0
            while (i < m && j < n) {
                when {
                    oldMid[i] == newMid[j] -> {
                        result.add(NoteDiffLineKind.CONTEXT to oldMid[i])
                        i++
                        j++
                    }
                    dp[i + 1][j] >= dp[i][j + 1] -> {
                        result.add(NoteDiffLineKind.REMOVED to oldMid[i])
                        i++
                    }
                    else -> {
                        result.add(NoteDiffLineKind.ADDED to newMid[j])
                        j++
                    }
                }
            }
            while (i < m) {
                result.add(NoteDiffLineKind.REMOVED to oldMid[i])
                i++
            }
            while (j < n) {
                result.add(NoteDiffLineKind.ADDED to newMid[j])
                j++
            }
        } else {
            for (line in oldMid) result.add(NoteDiffLineKind.REMOVED to line)
            for (line in newMid) result.add(NoteDiffLineKind.ADDED to line)
        }

        for (i in (oldLines.size - suffix) until oldLines.size) {
            result.add(NoteDiffLineKind.CONTEXT to oldLines[i])
        }

        return result.mapIndexed { idx, (kind, text) ->
            NoteDiffLine(id = idx, kind = kind, text = text)
        }
    }

    fun hunks(previous: String?, current: String, contextLines: Int = 2): List<NoteDiffHunk> {
        val all = diffLines(previous, current)
        if (all.isEmpty()) return emptyList()

        val changedIndices = all.indices.filter { all[it].kind != NoteDiffLineKind.CONTEXT }
        if (changedIndices.isEmpty()) return emptyList()

        val ranges = mutableListOf<IntRange>()
        for (idx in changedIndices) {
            val lower = maxOf(0, idx - contextLines)
            val upper = minOf(all.lastIndex, idx + contextLines)
            val last = ranges.lastOrNull()
            if (last != null && lower <= last.last + 1) {
                ranges[ranges.lastIndex] = last.first..maxOf(last.last, upper)
            } else {
                ranges.add(lower..upper)
            }
        }

        val hunks = mutableListOf<NoteDiffHunk>()
        var cursor = 0
        for ((hunkIdx, range) in ranges.withIndex()) {
            val skipped = maxOf(0, range.first - cursor)
            hunks.add(
                NoteDiffHunk(
                    id = hunkIdx,
                    skippedBeforeCount = skipped,
                    lines = all.subList(range.first, range.last + 1)
                )
            )
            cursor = range.last + 1
        }
        return hunks
    }
}

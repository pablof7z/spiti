package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.WorkspaceDateRange
import io.f7z.spiti.domain.workspace.DomainCollator
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.domain.workspace.WorkspaceScope
import io.f7z.spiti.domain.workspace.WorkspaceSidebarNode
import io.f7z.spiti.domain.workspace.WorkspaceTagSummary
import java.nio.charset.StandardCharsets
import java.time.DayOfWeek
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.TextStyle
import java.time.temporal.ChronoUnit
import java.util.Locale
import java.util.UUID
import kotlin.math.roundToInt

enum class WorkspaceCalendarItemKind(
    val rawValue: String,
    val sortPriority: Int,
    val badgeLabel: String
) {
    DATE("date", 1, "All day"),
    DUE("due", 2, "Due"),
    DATE_RANGE("date-range", 0, "Range")
}

data class WorkspaceCalendarItem(
    val id: String,
    val pagePath: String,
    val title: String,
    val icon: String?,
    val isContact: Boolean,
    val directoryLabel: String?,
    val topLevelFolder: String?,
    val updatedAtMs: Long,
    val dueDate: LocalDate?,
    val kind: WorkspaceCalendarItemKind,
    val startEpochMs: Long,
    val endEpochMs: Long,
    val isAllDay: Boolean,
    val effectiveTags: Set<String>,
    val effectiveMemberIds: Set<String>,
    val mentionedFallbackNames: List<String>,
    val frontmatterProperties: Map<String, String>
) {
    fun spansDay(day: LocalDate, zoneId: ZoneId = ZoneId.systemDefault()): Boolean {
        if (isAllDay) {
            val startDay = Instant.ofEpochMilli(startEpochMs).atZone(zoneId).toLocalDate()
            val endDay = Instant.ofEpochMilli(endEpochMs).atZone(zoneId).toLocalDate()
            return !day.isBefore(startDay) && !day.isAfter(endDay)
        }
        val dayStartMs = day.atStartOfDay(zoneId).toInstant().toEpochMilli()
        val nextDayStartMs = day.plusDays(1).atStartOfDay(zoneId).toInstant().toEpochMilli()
        if (endEpochMs == startEpochMs) {
            return startEpochMs in dayStartMs until nextDayStartMs
        }
        return startEpochMs < nextDayStartMs && endEpochMs > dayStartMs
    }

    fun overlaps(
        rangeStartMs: Long,
        rangeEndExclusiveMs: Long,
        zoneId: ZoneId = ZoneId.systemDefault()
    ): Boolean {
        if (isAllDay) {
            val startDay = Instant.ofEpochMilli(startEpochMs).atZone(zoneId).toLocalDate()
            val endDay = Instant.ofEpochMilli(endEpochMs).atZone(zoneId).toLocalDate()
            val sMs = startDay.atStartOfDay(zoneId).toInstant().toEpochMilli()
            val eMs = endDay.plusDays(1).atStartOfDay(zoneId).toInstant().toEpochMilli()
            return sMs < rangeEndExclusiveMs && eMs > rangeStartMs
        }
        if (endEpochMs == startEpochMs) {
            return startEpochMs in rangeStartMs until rangeEndExclusiveMs
        }
        return startEpochMs < rangeEndExclusiveMs && endEpochMs > rangeStartMs
    }

    fun isMultiDay(zoneId: ZoneId = ZoneId.systemDefault()): Boolean {
        val startDay = Instant.ofEpochMilli(startEpochMs).atZone(zoneId).toLocalDate()
        if (isAllDay) {
            val endDay = Instant.ofEpochMilli(endEpochMs).atZone(zoneId).toLocalDate()
            return startDay != endDay
        }
        val effectiveEndMs = if (endEpochMs > startEpochMs) endEpochMs - 1000L else endEpochMs
        val effectiveEndDay = Instant.ofEpochMilli(effectiveEndMs).atZone(zoneId).toLocalDate()
        return startDay != effectiveEndDay
    }

    fun timedSegment(day: LocalDate, zoneId: ZoneId = ZoneId.systemDefault()): Pair<Int, Int>? {
        if (isAllDay || !spansDay(day, zoneId)) return null
        val dayStartMs = day.atStartOfDay(zoneId).toInstant().toEpochMilli()
        val nextDayStartMs = day.plusDays(1).atStartOfDay(zoneId).toInstant().toEpochMilli()
        val clampedStart = maxOf(startEpochMs, dayStartMs)
        val clampedEnd = minOf(endEpochMs, nextDayStartMs)
        val startTime = Instant.ofEpochMilli(clampedStart).atZone(zoneId).toLocalTime()
        val startMin = startTime.toSecondOfDay() / 60
        var endMin = if (clampedEnd == nextDayStartMs) {
            1440
        } else {
            val endTime = Instant.ofEpochMilli(clampedEnd).atZone(zoneId).toLocalTime()
            maxOf(startMin, endTime.toSecondOfDay() / 60)
        }
        if (endMin == startMin) {
            endMin = minOf(1440, startMin + 30)
        }
        return startMin to endMin
    }

    fun isOverdue(today: LocalDate = LocalDate.now(), zoneId: ZoneId = ZoneId.systemDefault()): Boolean =
        kind == WorkspaceCalendarItemKind.DUE &&
            Instant.ofEpochMilli(startEpochMs).atZone(zoneId).toLocalDate().isBefore(today)

    fun isDueToday(today: LocalDate = LocalDate.now(), zoneId: ZoneId = ZoneId.systemDefault()): Boolean =
        kind == WorkspaceCalendarItemKind.DUE &&
            Instant.ofEpochMilli(startEpochMs).atZone(zoneId).toLocalDate() == today

    fun shortTimeLabel(
        day: LocalDate,
        zoneId: ZoneId = ZoneId.systemDefault(),
        locale: Locale = Locale.US
    ): String? {
        if (isAllDay) return null
        val seg = timedSegment(day, zoneId) ?: return null
        if (seg.first == 0 && seg.second == 1440) return "All day"
        val segStart = LocalTime.ofSecondOfDay(seg.first * 60L)
        return segStart.format(DateTimeFormatter.ofPattern("h:mm a", locale))
    }

    fun timeSubtitle(
        day: LocalDate,
        today: LocalDate = LocalDate.now(),
        zoneId: ZoneId = ZoneId.systemDefault(),
        locale: Locale = Locale.US
    ): String = when (kind) {
        WorkspaceCalendarItemKind.DATE -> "All day"
        WorkspaceCalendarItemKind.DUE -> when {
            isOverdue(today, zoneId) -> "Due · Overdue"
            isDueToday(today, zoneId) -> "Due today"
            else -> "Due"
        }
        WorkspaceCalendarItemKind.DATE_RANGE -> {
            val startZdt = Instant.ofEpochMilli(startEpochMs).atZone(zoneId)
            val endZdt = Instant.ofEpochMilli(endEpochMs).atZone(zoneId)
            val shortMonthDay = DateTimeFormatter.ofPattern("MMM d", locale)
            val shortTime = DateTimeFormatter.ofPattern("h:mm a", locale)
            val shortDateTime = DateTimeFormatter.ofPattern("MMM d, h:mm a", locale)
            if (isAllDay) {
                if (isMultiDay(zoneId)) {
                    "${startZdt.format(shortMonthDay)} – ${endZdt.format(shortMonthDay)}"
                } else {
                    "All day"
                }
            } else {
                val seg = timedSegment(day, zoneId)
                if (seg == null) {
                    "${startZdt.format(shortDateTime)} – ${endZdt.format(shortDateTime)}"
                } else if (seg.first == 0 && seg.second == 1440) {
                    "All day · ${startZdt.format(shortMonthDay)} – ${endZdt.format(shortMonthDay)}"
                } else {
                    val segStart = day.atStartOfDay().plusMinutes(seg.first.toLong())
                    val segEnd = day.atStartOfDay().plusMinutes(minOf(seg.second, 1439).toLong())
                    val startText = segStart.format(shortTime)
                    val endText = if (seg.second >= 1440) "12:00 AM" else segEnd.format(shortTime)
                    if (isMultiDay(zoneId)) {
                        "$startText – $endText · ${startZdt.format(shortMonthDay)} – ${endZdt.format(shortMonthDay)}"
                    } else {
                        "$startText – $endText"
                    }
                }
            }
        }
    }

    val sourceLabel: String
        get() = if (isContact) "Contact" else (directoryLabel ?: "Home")

    fun accessibilityDescription(
        day: LocalDate,
        today: LocalDate = LocalDate.now(),
        zoneId: ZoneId = ZoneId.systemDefault()
    ): String {
        val parts = mutableListOf(title, timeSubtitle(day, today, zoneId))
        if (directoryLabel != null) {
            parts.add(if (isContact) "Contact" else directoryLabel)
        } else if (isContact) {
            parts.add("Contact")
        }
        return parts.joinToString(", ")
    }
}

data class CalendarTimedBlockLayout(
    val item: WorkspaceCalendarItem,
    val startMinute: Int,
    val endMinute: Int,
    val column: Int,
    val columnCount: Int
) {
    val id: String get() = item.id
}

data class CalendarAgendaSection(
    val day: LocalDate,
    val items: List<WorkspaceCalendarItem>
) {
    val id: LocalDate get() = day
}

data class WorkspaceCalendarSnapshot(
    val items: List<WorkspaceCalendarItem>,
    val facets: WorkspaceFilterFacets
) {
    val totalItemCount: Int get() = items.size

    fun filtered(
        filter: WorkspaceFilterState,
        scope: WorkspaceScope = WorkspaceScope.home,
        today: LocalDate = LocalDate.now()
    ): List<WorkspaceCalendarItem> {
        val prepared = WorkspaceFilterMatcher.PreparedQuery(filter, today)
        return items.filter { item ->
            if (!scope.contains(item.pagePath)) return@filter false
            if (!WorkspaceFilterMatcher.matchesScope(
                    isContact = item.isContact,
                    topLevelFolder = item.topLevelFolder,
                    pagePath = item.pagePath,
                    scope = filter.scope
                )
            ) return@filter false
            if (!WorkspaceFilterMatcher.matchesDue(item.dueDate, filter.due, prepared)) return@filter false
            if (!WorkspaceFilterMatcher.matchesPathPattern(item.pagePath, filter.pathPattern)) return@filter false
            if (!WorkspaceFilterMatcher.matchesPropertyFilters(item.frontmatterProperties, filter.propertyFilters)) return@filter false
            if (!WorkspaceFilterMatcher.matchesTags(item.effectiveTags, prepared)) return@filter false
            if (!WorkspaceFilterMatcher.matchesPerson(item.effectiveMemberIds, filter.person)) return@filter false

            if (prepared.query.isNotEmpty()) {
                val exactFields = listOfNotNull(item.title, item.pagePath, item.kind.badgeLabel, item.directoryLabel) +
                    item.mentionedFallbackNames + item.effectiveTags
                val typoFields = listOfNotNull(item.title, item.pagePath, item.directoryLabel) +
                    item.mentionedFallbackNames
                if (!WorkspaceFilterMatcher.matchesSearchFields(
                        prepared = prepared,
                        tags = item.effectiveTags,
                        exactFields = exactFields,
                        typoFields = typoFields
                    )
                ) return@filter false
            }
            true
        }
    }

    companion object {
        val EMPTY = WorkspaceCalendarSnapshot(emptyList(), WorkspaceFilterFacets.EMPTY)

        fun itemsOverlapping(
            rangeStartMs: Long,
            rangeEndExclusiveMs: Long,
            items: List<WorkspaceCalendarItem>,
            zoneId: ZoneId = ZoneId.systemDefault()
        ): List<WorkspaceCalendarItem> =
            items.filter { it.overlaps(rangeStartMs, rangeEndExclusiveMs, zoneId) }

        fun dayBuckets(
            days: List<LocalDate>,
            items: List<WorkspaceCalendarItem>,
            zoneId: ZoneId = ZoneId.systemDefault()
        ): Map<LocalDate, List<WorkspaceCalendarItem>> {
            val result = linkedMapOf<LocalDate, List<WorkspaceCalendarItem>>()
            for (day in days) {
                result[day] = ordered(items.filter { it.spansDay(day, zoneId) }, on = day, zoneId = zoneId)
            }
            return result
        }

        fun agendaSections(
            items: List<WorkspaceCalendarItem>,
            zoneId: ZoneId = ZoneId.systemDefault()
        ): List<CalendarAgendaSection> {
            val groups = items.groupBy { Instant.ofEpochMilli(it.startEpochMs).atZone(zoneId).toLocalDate() }
            return groups.entries
                .map { (day, dayItems) ->
                    CalendarAgendaSection(day = day, items = ordered(dayItems, on = day, zoneId = zoneId))
                }
                .sortedBy { it.day }
        }

        private fun ordered(
            items: List<WorkspaceCalendarItem>,
            on: LocalDate,
            zoneId: ZoneId
        ): List<WorkspaceCalendarItem> = items.sortedWith { lhs, rhs ->
            if (lhs.isAllDay != rhs.isAllDay) {
                if (lhs.isAllDay) -1 else 1
            } else {
                if (!lhs.isAllDay) {
                    val ls = lhs.timedSegment(on, zoneId)?.first ?: 0
                    val rs = rhs.timedSegment(on, zoneId)?.first ?: 0
                    if (ls != rs) return@sortedWith ls.compareTo(rs)
                }
                if (lhs.kind.sortPriority != rhs.kind.sortPriority) {
                    return@sortedWith lhs.kind.sortPriority.compareTo(rhs.kind.sortPriority)
                }
                val titleOrder = DomainCollator.compareCaseInsensitive(lhs.title, rhs.title)
                if (titleOrder != 0) titleOrder else lhs.id.compareTo(rhs.id)
            }
        }

        fun nearestItemDate(
            referenceDate: LocalDate,
            items: List<WorkspaceCalendarItem>,
            zoneId: ZoneId = ZoneId.systemDefault()
        ): LocalDate? {
            if (items.isEmpty()) return null
            val days = items.map { Instant.ofEpochMilli(it.startEpochMs).atZone(zoneId).toLocalDate() }
            return days.filter { !it.isBefore(referenceDate) }.minOrNull() ?: days.maxOrNull()
        }

        fun overlapLayout(
            timedItems: List<WorkspaceCalendarItem>,
            on: LocalDate,
            zoneId: ZoneId = ZoneId.systemDefault()
        ): List<CalendarTimedBlockLayout> {
            data class SegmentEntry(val item: WorkspaceCalendarItem, val startMin: Int, val endMin: Int)

            val entries = timedItems.mapNotNull { item ->
                val seg = item.timedSegment(on, zoneId) ?: return@mapNotNull null
                SegmentEntry(item, seg.first, seg.second)
            }.sortedWith { lhs, rhs ->
                when {
                    lhs.startMin != rhs.startMin -> lhs.startMin.compareTo(rhs.startMin)
                    lhs.endMin != rhs.endMin -> rhs.endMin.compareTo(lhs.endMin)
                    else -> lhs.item.id.compareTo(rhs.item.id)
                }
            }

            if (entries.isEmpty()) return emptyList()

            val clusters = mutableListOf<List<SegmentEntry>>()
            var currentCluster = mutableListOf<SegmentEntry>()
            var clusterMaxEnd = -1

            for (entry in entries) {
                if (currentCluster.isEmpty() || entry.startMin < clusterMaxEnd) {
                    currentCluster.add(entry)
                    clusterMaxEnd = maxOf(clusterMaxEnd, entry.endMin)
                } else {
                    clusters.add(currentCluster)
                    currentCluster = mutableListOf(entry)
                    clusterMaxEnd = entry.endMin
                }
            }
            if (currentCluster.isNotEmpty()) clusters.add(currentCluster)

            val layouts = ArrayList<CalendarTimedBlockLayout>(entries.size)
            for (cluster in clusters) {
                val columnEndMinutes = mutableListOf<Int>()
                val assignments = mutableListOf<Pair<SegmentEntry, Int>>()

                for (entry in cluster) {
                    val colIndex = columnEndMinutes.indexOfFirst { it <= entry.startMin }
                    if (colIndex >= 0) {
                        columnEndMinutes[colIndex] = entry.endMin
                        assignments.add(entry to colIndex)
                    } else {
                        val nextCol = columnEndMinutes.size
                        columnEndMinutes.add(entry.endMin)
                        assignments.add(entry to nextCol)
                    }
                }

                val totalColumns = maxOf(1, columnEndMinutes.size)
                for ((entry, col) in assignments) {
                    layouts.add(
                        CalendarTimedBlockLayout(
                            item = entry.item,
                            startMinute = entry.startMin,
                            endMinute = entry.endMin,
                            column = col,
                            columnCount = totalColumns
                        )
                    )
                }
            }
            return layouts
        }
    }
}

internal object WorkspaceCalendarExtractor {
    fun extractItems(
        summary: WorkspaceEntrySummary,
        document: NoteDocument,
        pageMetadata: WorkspacePageFilterMetadata? = null,
        zoneId: ZoneId = ZoneId.systemDefault()
    ): Pair<List<WorkspaceCalendarItem>, Map<String, String>> {
        val calDate = document.calendarDate
        val dueDate = document.dueDate
        val dateRange = document.dateRange
        if (calDate == null && dueDate == null && dateRange == null) {
            return emptyList<WorkspaceCalendarItem>() to emptyMap()
        }

        val metadata = pageMetadata ?: WorkspacePageFilterMetadata.extract(summary, document)
        val fallbackNames = metadata.fallbackNames.toMutableMap()
        val mentionedFallbackNames = metadata.bodyMentionedFallbackNames.toMutableList()
        if (!metadata.assignedToFallbackName.isNullOrEmpty()) {
            mentionedFallbackNames.add(metadata.assignedToFallbackName)
        }

        fun makeItem(
            kind: WorkspaceCalendarItemKind,
            startMs: Long,
            endMs: Long,
            isAllDay: Boolean
        ): WorkspaceCalendarItem = WorkspaceCalendarItem(
            id = "${summary.path}#${kind.rawValue}",
            pagePath = summary.path,
            title = summary.title,
            icon = summary.icon,
            isContact = summary.isContact,
            directoryLabel = summary.directoryLabel,
            topLevelFolder = metadata.topLevelFolder,
            updatedAtMs = summary.updatedAtMs,
            dueDate = summary.dueDate,
            kind = kind,
            startEpochMs = startMs,
            endEpochMs = endMs,
            isAllDay = isAllDay,
            effectiveTags = metadata.allPageTagSet,
            effectiveMemberIds = metadata.effectiveMemberIds,
            mentionedFallbackNames = mentionedFallbackNames,
            frontmatterProperties = metadata.frontmatterProperties
        )

        val extracted = mutableListOf<WorkspaceCalendarItem>()
        if (calDate != null) {
            val dayMs = calDate.atStartOfDay(zoneId).toInstant().toEpochMilli()
            extracted.add(makeItem(WorkspaceCalendarItemKind.DATE, dayMs, dayMs, isAllDay = true))
        }
        if (dueDate != null) {
            val dayMs = dueDate.atStartOfDay(zoneId).toInstant().toEpochMilli()
            extracted.add(makeItem(WorkspaceCalendarItemKind.DUE, dayMs, dayMs, isAllDay = true))
        }
        if (dateRange != null) {
            extracted.add(
                makeItem(
                    kind = WorkspaceCalendarItemKind.DATE_RANGE,
                    startMs = dateRange.toStartInstant(zoneId).toEpochMilli(),
                    endMs = dateRange.toEndInstant(zoneId).toEpochMilli(),
                    isAllDay = !dateRange.hasTime
                )
            )
        }

        val assignedId = metadata.assignedToMemberId
        val assignedName = metadata.assignedToFallbackName
        if (assignedId != null && assignedName != null && assignedId !in fallbackNames) {
            fallbackNames[assignedId] = assignedName
        }

        return extracted to fallbackNames
    }

    fun buildSnapshot(
        items: List<WorkspaceCalendarItem>,
        fallbackNames: Map<String, String>
    ): WorkspaceCalendarSnapshot {
        val sortedItems = items.sortedWith { lhs, rhs ->
            when {
                lhs.startEpochMs != rhs.startEpochMs -> lhs.startEpochMs.compareTo(rhs.startEpochMs)
                lhs.isAllDay != rhs.isAllDay -> if (lhs.isAllDay) -1 else 1
                lhs.kind.sortPriority != rhs.kind.sortPriority -> lhs.kind.sortPriority.compareTo(rhs.kind.sortPriority)
                else -> {
                    val titleCmp = DomainCollator.compareCaseInsensitive(lhs.title, rhs.title)
                    if (titleCmp != 0) titleCmp else lhs.id.compareTo(rhs.id)
                }
            }
        }

        val tagCounts = mutableMapOf<String, Int>()
        val folderSet = mutableSetOf<String>()
        val memberIds = mutableSetOf<String>()
        val pageCounts = linkedMapOf<String, Pair<String, Int>>()

        for (item in sortedItems) {
            val existing = pageCounts[item.pagePath]
            pageCounts[item.pagePath] = item.title to ((existing?.second ?: 0) + 1)
            if (!item.isContact && item.topLevelFolder != null) {
                folderSet.add(item.topLevelFolder)
            }
            for (tag in item.effectiveTags) {
                tagCounts[tag] = (tagCounts[tag] ?: 0) + 1
            }
            memberIds.addAll(item.effectiveMemberIds)
        }

        val tags = tagCounts.entries
            .map { WorkspaceTagSummary(it.key, it.value) }
            .sortedWith { lhs, rhs ->
                if (lhs.count != rhs.count) rhs.count.compareTo(lhs.count) else lhs.tag.compareTo(rhs.tag)
            }
        val folders = folderSet.sortedWith(DomainCollator::compareCaseInsensitive)
        val pages = pageCounts.entries
            .map { WorkspaceFilterPageOption(it.key, it.value.first, it.value.second) }
            .sortedWith { lhs, rhs ->
                val cmp = DomainCollator.compareCaseInsensitive(lhs.title, rhs.title)
                if (cmp != 0) cmp else DomainCollator.compareCaseInsensitive(lhs.path, rhs.path)
            }

        return WorkspaceCalendarSnapshot(
            items = sortedItems,
            facets = WorkspaceFilterFacets(
                tags = tags,
                folders = folders,
                pages = pages,
                mentionedMemberIds = memberIds,
                fallbackNamesByMemberId = fallbackNames
            )
        )
    }
}

object CalendarDateGrid {
    fun startOfWeek(date: LocalDate, firstDayOfWeek: DayOfWeek = DayOfWeek.SUNDAY): LocalDate {
        val delta = (date.dayOfWeek.value - firstDayOfWeek.value + 7) % 7
        return date.minusDays(delta.toLong())
    }

    fun weekDays(date: LocalDate, firstDayOfWeek: DayOfWeek = DayOfWeek.SUNDAY): List<LocalDate> {
        val start = startOfWeek(date, firstDayOfWeek)
        return (0 until 7).map { start.plusDays(it.toLong()) }
    }

    fun startOfMonth(date: LocalDate): LocalDate = date.withDayOfMonth(1)

    fun monthGridDays(date: LocalDate, firstDayOfWeek: DayOfWeek = DayOfWeek.SUNDAY): List<LocalDate> {
        val monthStart = startOfMonth(date)
        val lastDay = monthStart.withDayOfMonth(monthStart.lengthOfMonth())
        val gridStart = startOfWeek(monthStart, firstDayOfWeek)
        val lastWeekStart = startOfWeek(lastDay, firstDayOfWeek)
        val totalDays = ChronoUnit.DAYS.between(gridStart, lastWeekStart).toInt() + 7
        return (0 until totalDays).map { gridStart.plusDays(it.toLong()) }
    }

    fun weekdaySymbols(
        firstDayOfWeek: DayOfWeek = DayOfWeek.SUNDAY,
        locale: Locale = Locale.getDefault()
    ): List<String> = (0 until 7).map { offset ->
        firstDayOfWeek.plus(offset.toLong()).getDisplayName(TextStyle.SHORT, locale)
    }

    fun shifted(date: LocalDate, mode: CalendarViewLayout, delta: Int): LocalDate = when (mode) {
        CalendarViewLayout.WEEK -> date.plusWeeks(delta.toLong())
        CalendarViewLayout.AGENDA -> date.plusDays(delta.toLong())
        CalendarViewLayout.MONTH -> startOfMonth(date).plusMonths(delta.toLong())
    }

    fun periodTitle(
        date: LocalDate,
        mode: CalendarViewLayout,
        firstDayOfWeek: DayOfWeek = DayOfWeek.SUNDAY,
        locale: Locale = Locale.US
    ): String = when (mode) {
        CalendarViewLayout.MONTH -> date.format(DateTimeFormatter.ofPattern("MMMM yyyy", locale))
        CalendarViewLayout.AGENDA -> date.format(DateTimeFormatter.ofPattern("EEEE, MMM d, yyyy", locale))
        CalendarViewLayout.WEEK -> {
            val days = weekDays(date, firstDayOfWeek)
            val first = days.firstOrNull() ?: date
            val last = days.lastOrNull() ?: date
            if (first.month == last.month && first.year == last.year) {
                val monthAndFirstDay = first.format(DateTimeFormatter.ofPattern("MMM d", locale))
                "$monthAndFirstDay – ${last.dayOfMonth}, ${last.year}"
            } else if (first.year == last.year) {
                val firstStr = first.format(DateTimeFormatter.ofPattern("MMM d", locale))
                val lastStr = last.format(DateTimeFormatter.ofPattern("MMM d", locale))
                "$firstStr – $lastStr, ${last.year}"
            } else {
                val firstStr = first.format(DateTimeFormatter.ofPattern("MMM d, yyyy", locale))
                val lastStr = last.format(DateTimeFormatter.ofPattern("MMM d, yyyy", locale))
                "$firstStr – $lastStr"
            }
        }
    }
}

enum class CalendarEventCreationKind(val rawValue: String, val label: String) {
    EVENT("event", "Event"),
    DUE("due", "Due")
}

data class DragPoint(val x: Double, val y: Double)

data class DayCellRect(val left: Double, val top: Double, val width: Double, val height: Double) {
    val right: Double get() = left + width
    val bottom: Double get() = top + height

    fun contains(point: DragPoint): Boolean =
        point.x >= left && point.x <= right && point.y >= top && point.y <= bottom
}

data class NormalizedTimedRange(
    val start: LocalDateTime,
    val end: LocalDateTime,
    val startMinute: Int,
    val endMinute: Int
)

object CalendarEventDragMath {
    const val DEFAULT_SNAP_MINUTES = 15
    const val MINIMUM_TIMED_DURATION_MINUTES = 15

    fun snappedMinute(
        y: Double,
        hourHeight: Double,
        stepMinutes: Int = DEFAULT_SNAP_MINUTES
    ): Int {
        if (hourHeight <= 0.0 || stepMinutes <= 0) return 0
        val rawMinutes = (y / hourHeight) * 60.0
        val snapped = (rawMinutes / stepMinutes).roundToInt() * stepMinutes
        return snapped.coerceIn(0, 1440)
    }

    fun wallClockDateTime(day: LocalDate, minutes: Int): LocalDateTime {
        val clamped = minutes.coerceIn(0, 1440)
        if (clamped >= 1440) {
            return day.plusDays(1).atStartOfDay()
        }
        return day.atTime(clamped / 60, clamped % 60)
    }

    fun normalizedTimedRange(
        day: LocalDate,
        anchorMinute: Int,
        currentMinute: Int,
        minimumMinutes: Int = MINIMUM_TIMED_DURATION_MINUTES
    ): NormalizedTimedRange {
        val clampedMin = minimumMinutes.coerceIn(1, 1440)
        val a = anchorMinute.coerceIn(0, 1440)
        val b = currentMinute.coerceIn(0, 1440)
        var startMin = minOf(a, b)
        var endMin = maxOf(a, b)

        if (startMin > 1440 - clampedMin) {
            startMin = 1440 - clampedMin
            endMin = 1440
        } else if (endMin - startMin < clampedMin) {
            endMin = minOf(1440, startMin + clampedMin)
        }

        val startDt = wallClockDateTime(day, startMin)
        val rawEndDt = wallClockDateTime(day, endMin)
        val minEndDt = startDt.plusMinutes(clampedMin.toLong())
        val endDt = if (rawEndDt.isAfter(minEndDt)) rawEndDt else minEndDt
        return NormalizedTimedRange(startDt, endDt, startMin, endMin)
    }

    fun normalizedDayRange(anchorDay: LocalDate, currentDay: LocalDate): Pair<LocalDate, LocalDate> =
        if (!anchorDay.isAfter(currentDay)) anchorDay to currentDay else currentDay to anchorDay

    fun dayContaining(point: DragPoint, frames: Map<LocalDate, DayCellRect>): LocalDate? {
        if (frames.isEmpty()) return null
        frames.entries.firstOrNull { it.value.contains(point) }?.let { return it.key }
        var bestDay: LocalDate? = null
        var bestDistSq = Double.MAX_VALUE
        for ((day, rect) in frames) {
            val clampedX = point.x.coerceIn(rect.left, rect.right)
            val clampedY = point.y.coerceIn(rect.top, rect.bottom)
            val dx = point.x - clampedX
            val dy = point.y - clampedY
            val distSq = dx * dx + dy * dy
            if (distSq < bestDistSq) {
                bestDistSq = distSq
                bestDay = day
            }
        }
        return bestDay
    }

    fun formattedMinuteRange(
        day: LocalDate,
        startMinute: Int,
        endMinute: Int,
        locale: Locale = Locale.US
    ): String {
        val timeFmt = DateTimeFormatter.ofPattern("h:mm a", locale)
        val startDt = wallClockDateTime(day, startMinute.coerceIn(0, 1439))
        val startText = startDt.format(timeFmt)
        val endText = if (endMinute >= 1440) {
            "12:00 AM"
        } else {
            wallClockDateTime(day, endMinute.coerceIn(0, 1439)).format(timeFmt)
        }
        return "$startText – $endText"
    }
}

data class CalendarEventDraft(
    val id: String = UUID.randomUUID().toString(),
    val kind: CalendarEventCreationKind = CalendarEventCreationKind.EVENT,
    val title: String = "",
    val start: LocalDateTime,
    val end: LocalDateTime,
    val isAllDay: Boolean,
    val destinationDirectory: String = "",
    val notes: String = ""
) {
    val trimmedTitle: String get() = title.trim()
    val canSave: Boolean get() = trimmedTitle.isNotEmpty()

    fun withKind(newKind: CalendarEventCreationKind): CalendarEventDraft {
        if (newKind == CalendarEventCreationKind.DUE) {
            val dayStart = start.toLocalDate().atStartOfDay()
            return copy(kind = newKind, isAllDay = true, start = dayStart, end = dayStart)
        }
        return copy(kind = newKind)
    }

    fun withAllDay(allDay: Boolean): CalendarEventDraft {
        if (allDay) {
            val startDay = start.toLocalDate()
            val adjustedEnd = if (end.isAfter(start) && end.toLocalTime() == LocalTime.MIDNIGHT) {
                end.minusSeconds(1)
            } else {
                end
            }
            val endDay = maxOfDay(startDay, adjustedEnd.toLocalDate())
            return copy(start = startDay.atStartOfDay(), end = endDay.atStartOfDay(), isAllDay = true)
        }
        val startDay = start.toLocalDate()
        val endDay = maxOfDay(startDay, end.toLocalDate())
        val startWithTime = startDay.atTime(9, 0)
        val endWithTime = if (startDay == endDay) endDay.atTime(10, 0) else endDay.atTime(17, 0)
        val minEnd = startWithTime.plusMinutes(15)
        return copy(
            start = startWithTime,
            end = if (endWithTime.isAfter(minEnd)) endWithTime else minEnd,
            isAllDay = false
        )
    }

    fun withStart(newStart: LocalDateTime): CalendarEventDraft {
        if (isAllDay || kind == CalendarEventCreationKind.DUE) {
            val newDay = newStart.toLocalDate()
            val oldStartDay = start.toLocalDate()
            val oldEndDay = end.toLocalDate()
            val spanDays = ChronoUnit.DAYS.between(oldStartDay, oldEndDay).coerceAtLeast(0L)
            val nextEndDay = when {
                kind == CalendarEventCreationKind.DUE -> newDay
                newDay.isAfter(oldEndDay) -> newDay.plusDays(spanDays)
                else -> oldEndDay
            }
            return copy(start = newDay.atStartOfDay(), end = nextEndDay.atStartOfDay())
        }
        val minDurSec = CalendarEventDragMath.MINIMUM_TIMED_DURATION_MINUTES * 60L
        val prevDurSec = maxOf(minDurSec, ChronoUnit.SECONDS.between(start, end))
        val minEnd = newStart.plusSeconds(minDurSec)
        val nextEnd = if (end.isBefore(minEnd)) newStart.plusSeconds(prevDurSec) else end
        return copy(start = newStart, end = nextEnd)
    }

    fun withEnd(newEnd: LocalDateTime): CalendarEventDraft {
        if (isAllDay || kind == CalendarEventCreationKind.DUE) {
            val startDay = start.toLocalDate()
            val endDay = maxOfDay(startDay, newEnd.toLocalDate())
            return copy(end = endDay.atStartOfDay())
        }
        val minEnd = start.plusMinutes(CalendarEventDragMath.MINIMUM_TIMED_DURATION_MINUTES.toLong())
        return copy(end = if (newEnd.isAfter(minEnd)) newEnd else minEnd)
    }

    fun summaryDateText(locale: Locale = Locale.US): String {
        val fullDate = DateTimeFormatter.ofPattern("MMM d, yyyy", locale)
        val monthDay = DateTimeFormatter.ofPattern("MMM d", locale)
        val shortTime = DateTimeFormatter.ofPattern("h:mm a", locale)
        val dateTime = DateTimeFormatter.ofPattern("MMM d, yyyy, h:mm a", locale)
        if (kind == CalendarEventCreationKind.DUE) {
            return "Due ${start.format(fullDate)}"
        }
        if (isAllDay) {
            val startDay = start.toLocalDate()
            val endDay = maxOfDay(startDay, end.toLocalDate())
            if (startDay == endDay) {
                return "${startDay.format(fullDate)} · All day"
            }
            if (startDay.year == endDay.year) {
                return "${startDay.format(monthDay)} – ${endDay.format(fullDate)} · All day"
            }
            return "${startDay.format(fullDate)} – ${endDay.format(fullDate)} · All day"
        }
        val effectiveEnd = if (end.isAfter(start)) end.minusSeconds(1) else end
        if (start.toLocalDate() == effectiveEnd.toLocalDate()) {
            val startTime = start.format(shortTime)
            val endTime = if (end.toLocalTime() == LocalTime.MIDNIGHT && end.isAfter(start)) {
                "12:00 AM"
            } else {
                end.format(shortTime)
            }
            return "${start.format(fullDate)}  $startTime – $endTime"
        }
        return "${start.format(dateTime)} – ${end.format(dateTime)}"
    }

    fun safeFileSlug(): String {
        val base = WorkspacePath.slugify(trimmedTitle.ifEmpty { "event" })
        return if (WorkspacePath.normalize("$base.md") != null) base else "$base-event"
    }

    fun previewRelativePath(): String {
        val slug = safeFileSlug()
        val dir = destinationDirectory.trim('/', ' ')
        return if (dir.isEmpty()) "$slug.md" else "$dir/$slug.md"
    }

    fun buildMarkdown(): String {
        val cleanTitle = trimmedTitle.ifEmpty { "Untitled Event" }
        val cleanNotes = notes.trim()
        val body = if (cleanNotes.isEmpty()) "# $cleanTitle\n" else "# $cleanTitle\n\n$cleanNotes\n"
        val doc = NoteDocument(body)
        return when (kind) {
            CalendarEventCreationKind.DUE -> {
                val iso = NoteDocument.formatISODate(start.toLocalDate())
                doc.settingDueDate(iso)
            }
            CalendarEventCreationKind.EVENT -> {
                if (isAllDay) {
                    val startDay = start.toLocalDate()
                    val endDay = maxOfDay(startDay, end.toLocalDate())
                    if (startDay == endDay) {
                        val iso = NoteDocument.formatISODate(startDay)
                        doc.settingCalendarDate(iso)
                    } else {
                        val range = WorkspaceDateRange(
                            startDate = startDay,
                            endDate = endDay,
                            rawValue = "",
                        )
                        doc.settingDateRange(range)
                    }
                } else {
                    val minEnd = start.plusMinutes(CalendarEventDragMath.MINIMUM_TIMED_DURATION_MINUTES.toLong())
                    val effectiveEnd = if (end.isAfter(minEnd)) end else minEnd
                    val range = WorkspaceDateRange(
                        startDate = start.toLocalDate(),
                        startTime = start.toLocalTime(),
                        endDate = effectiveEnd.toLocalDate(),
                        endTime = effectiveEnd.toLocalTime(),
                        rawValue = "",
                    )
                    doc.settingDateRange(range)
                }
            }
        }
    }

    companion object {
        private fun maxOfDay(a: LocalDate, b: LocalDate): LocalDate = if (a.isAfter(b)) a else b

        fun defaultNewEvent(
            day: LocalDate,
            mode: CalendarViewLayout,
            destinationDirectory: String,
            now: LocalDateTime = LocalDateTime.now()
        ): CalendarEventDraft = when (mode) {
            CalendarViewLayout.MONTH -> CalendarEventDraft(
                kind = CalendarEventCreationKind.EVENT,
                start = day.atStartOfDay(),
                end = day.atStartOfDay(),
                isAllDay = true,
                destinationDirectory = destinationDirectory
            )
            CalendarViewLayout.WEEK, CalendarViewLayout.AGENDA -> {
                val nextHour = if (day == now.toLocalDate()) minOf(23, now.hour + 1) else 9
                val startDt = CalendarEventDragMath.wallClockDateTime(day, nextHour * 60)
                val endDt = CalendarEventDragMath.wallClockDateTime(day, (nextHour + 1) * 60)
                val minEnd = startDt.plusMinutes(CalendarEventDragMath.MINIMUM_TIMED_DURATION_MINUTES.toLong())
                CalendarEventDraft(
                    kind = CalendarEventCreationKind.EVENT,
                    start = startDt,
                    end = if (endDt.isAfter(minEnd)) endDt else minEnd,
                    isAllDay = false,
                    destinationDirectory = destinationDirectory
                )
            }
        }
    }
}

data class CalendarDestinationOption(
    val id: String,
    val directory: String,
    val title: String,
    val breadcrumb: String?,
    val depth: Int,
    val icon: String?,
    val isDirectory: Boolean,
    val isNewPath: Boolean
) {
    val displaySummary: String
        get() = when {
            directory.isEmpty() -> "Home"
            !breadcrumb.isNullOrEmpty() -> "$breadcrumb / $title"
            else -> title
        }

    companion object {
        val HOME = CalendarDestinationOption(
            id = "dir:",
            directory = "",
            title = "Home",
            breadcrumb = null,
            depth = 0,
            icon = null,
            isDirectory = true,
            isNewPath = false
        )
    }
}

object CalendarDestinationPickerModel {
    fun defaultDirectory(filter: FilterGroup): String {
        if (filter.match != FilterMatchMode.ALL) return ""
        val rule = filter.children.filterIsInstance<FilterNode.Rule>().map { it.rule }.singleOrNull {
            it.field == FilterField.Path && when (it.op) {
                FilterOperator.EQUALS, FilterOperator.IN_LIST, FilterOperator.STARTS_WITH -> true
                else -> false
            }
        } ?: return ""
        val path = rule.value.listValue.map { it.trim() }.filter { it.isNotEmpty() }.singleOrNull()
            ?: return ""
        return normalizeDestinationDirectory(path.trim('/')) ?: ""
    }

    fun buildTreeOptions(nodes: List<WorkspaceSidebarNode>): List<CalendarDestinationOption> {
        val result = mutableListOf(CalendarDestinationOption.HOME)
        val seen = mutableSetOf("")

        fun appendNodes(list: List<WorkspaceSidebarNode>, depth: Int) {
            for (node in list) {
                val dir = node.childDirectory.trim('/')
                val key = dir.lowercase(Locale.ROOT)
                if (seen.add(key)) {
                    val parent = WorkspacePath.parentDirectory(dir)
                    result.add(
                        CalendarDestinationOption(
                            id = "dir:$key",
                            directory = dir,
                            title = node.title,
                            breadcrumb = parent.ifEmpty { null },
                            depth = depth,
                            icon = node.icon,
                            isDirectory = node.isDirectory,
                            isNewPath = false
                        )
                    )
                }
                if (!node.children.isNullOrEmpty()) {
                    appendNodes(node.children, depth + 1)
                }
            }
        }

        appendNodes(nodes, 1)
        return result
    }

    fun normalizeDestinationDirectory(
        raw: String,
        existingDirectories: List<String> = emptyList()
    ): String? {
        val replaced = raw.replace('>', '/').replace('\\', '/')
        val rawSegments = replaced.split('/')
            .map { seg ->
                val trimmed = seg.trim()
                if (trimmed.lowercase(Locale.ROOT).endsWith(".md")) trimmed.dropLast(3) else trimmed
            }
            .filter { it.isNotEmpty() }
        if (rawSegments.isEmpty()) return null

        val existingLowerMap = mutableMapOf<String, String>()
        for (dir in existingDirectories) {
            existingLowerMap.putIfAbsent(dir.lowercase(Locale.ROOT), dir)
        }
        var resolvedSegments = mutableListOf<String>()
        for (segment in rawSegments) {
            val candidatePrefix = (resolvedSegments + segment).joinToString("/")
            val existing = existingLowerMap[candidatePrefix.lowercase(Locale.ROOT)]
            if (existing != null) {
                resolvedSegments = existing.split('/').filter { it.isNotEmpty() }.toMutableList()
            } else {
                resolvedSegments.add(segment)
            }
        }

        val joined = resolvedSegments.joinToString("/")
        return if (WorkspacePath.normalize("$joined/note.md") != null) joined else null
    }

    fun filterOptions(
        options: List<CalendarDestinationOption>,
        query: String
    ): List<CalendarDestinationOption> {
        val trimmed = query.trim()
        if (trimmed.isEmpty()) return options
        val tokens = trimmed.split(Regex("""\s+""")).filter { it.isNotEmpty() }

        data class Ranked(val option: CalendarDestinationOption, val tier: Int, val score: Int)

        val ranked = mutableListOf<Ranked>()
        for (option in options) {
            val spaceNormalizedDir = option.directory.replace('/', ' ')
            val combined = if (option.directory.isEmpty()) option.title else "${option.title} $spaceNormalizedDir"
            val candidates = listOf(option.title, option.directory, spaceNormalizedDir, combined)

            val fullMatchScore = candidates
                .mapNotNull { QuickOpenFuzzyMatcher.match(trimmed, it)?.score }
                .maxOrNull()

            val multiTokenScore = if (tokens.size > 1) {
                var sum = 0
                var allMatched = true
                for (token in tokens) {
                    val best = candidates.mapNotNull { QuickOpenFuzzyMatcher.match(token, it)?.score }.maxOrNull()
                    if (best == null) {
                        allMatched = false
                        break
                    }
                    sum += best
                }
                if (allMatched) sum else null
            } else {
                null
            }

            val bestScore = listOfNotNull(fullMatchScore, multiTokenScore).maxOrNull() ?: continue
            val lowerQuery = trimmed.lowercase(Locale.ROOT)
            val lowerTitle = option.title.lowercase(Locale.ROOT)
            val lowerDir = option.directory.lowercase(Locale.ROOT)
            val tier = when {
                lowerDir == lowerQuery || lowerTitle == lowerQuery -> 0
                lowerTitle.startsWith(lowerQuery) || lowerDir.startsWith(lowerQuery) -> 1
                lowerTitle.contains(lowerQuery) || lowerDir.contains(lowerQuery) ||
                    spaceNormalizedDir.lowercase(Locale.ROOT).contains(lowerQuery) -> 2
                fullMatchScore != null -> 3
                else -> 4
            }
            ranked.add(Ranked(option, tier, bestScore))
        }

        ranked.sortWith { lhs, rhs ->
            when {
                lhs.tier != rhs.tier -> lhs.tier.compareTo(rhs.tier)
                lhs.score != rhs.score -> rhs.score.compareTo(lhs.score)
                lhs.option.depth != rhs.option.depth -> lhs.option.depth.compareTo(rhs.option.depth)
                else -> DomainCollator.compareCaseInsensitive(lhs.option.directory, rhs.option.directory)
            }
        }

        val output = ranked.map { it.option }.toMutableList()
        val existingDirs = options.map { it.directory }.filter { it.isNotEmpty() }
        val normalizedNew = normalizeDestinationDirectory(trimmed, existingDirs)
        if (normalizedNew != null && options.none { it.directory.equals(normalizedNew, ignoreCase = true) }) {
            val parts = normalizedNew.split('/').filter { it.isNotEmpty() }
            val leaf = parts.lastOrNull() ?: normalizedNew
            val parent = parts.dropLast(1).joinToString("/")
            output.add(
                CalendarDestinationOption(
                    id = "new:${normalizedNew.lowercase(Locale.ROOT)}",
                    directory = normalizedNew,
                    title = leaf,
                    breadcrumb = parent.ifEmpty { null },
                    depth = parts.size,
                    icon = null,
                    isDirectory = true,
                    isNewPath = true
                )
            )
        }
        return output
    }
}

/**
 * RFC 5545 `.ics` exporter for workspace events.
 */
object IcsExporter {
    private val utcDateTimeFmt = DateTimeFormatter.ofPattern("yyyyMMdd'T'HHmmss'Z'", Locale.ROOT)
    private val localDateFmt = DateTimeFormatter.ofPattern("yyyyMMdd", Locale.ROOT)

    fun export(
        items: List<WorkspaceCalendarItem>,
        viewTitle: String,
        groupId: String?,
        now: Instant = Instant.now(),
        zoneId: ZoneId = ZoneId.systemDefault()
    ): ByteArray? {
        if (items.isEmpty()) return null
        val lines = mutableListOf(
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//Spiti+//Calendar View//EN",
            "CALSCALE:GREGORIAN",
            "X-WR-CALNAME:${escapeText(viewTitle)}"
        )

        val dtStamp = utcDateTimeString(now)
        val groupToken = groupId?.lowercase(Locale.ROOT) ?: "local"

        for (item in items) {
            val summary = if (item.kind == WorkspaceCalendarItemKind.DUE &&
                !item.title.lowercase(Locale.ROOT).startsWith("due")
            ) {
                "Due: ${item.title}"
            } else {
                item.title
            }
            val uid = "$groupToken-${item.id}".replace(" ", "_") + "@spiti.app"
            val deepLink = NotesInviteLinkParser.buildNoteDeepLinkUrl(
                groupId = groupId,
                path = item.pagePath,
                itemId = item.id
            )

            lines.add("BEGIN:VEVENT")
            lines.add("UID:$uid")
            lines.add("DTSTAMP:$dtStamp")
            if (item.isAllDay) {
                val startDay = Instant.ofEpochMilli(item.startEpochMs).atZone(zoneId).toLocalDate()
                val endDay = Instant.ofEpochMilli(item.endEpochMs).atZone(zoneId).toLocalDate()
                val exclusiveEnd = endDay.plusDays(1)
                lines.add("DTSTART;VALUE=DATE:${startDay.format(localDateFmt)}")
                lines.add("DTEND;VALUE=DATE:${exclusiveEnd.format(localDateFmt)}")
            } else {
                val startInst = Instant.ofEpochMilli(item.startEpochMs)
                val effectiveEndMs = if (item.endEpochMs > item.startEpochMs) {
                    item.endEpochMs
                } else {
                    item.startEpochMs + 1_800_000L
                }
                lines.add("DTSTART:${utcDateTimeString(startInst)}")
                lines.add("DTEND:${utcDateTimeString(Instant.ofEpochMilli(effectiveEndMs))}")
            }
            lines.add("SUMMARY:${escapeText(summary)}")
            if (deepLink != null) {
                lines.add("URL:$deepLink")
            }
            lines.add("DESCRIPTION:${escapeText("Exported from Spiti+ ($viewTitle). Edit in Spiti+.")}")
            lines.add("END:VEVENT")
        }

        lines.add("END:VCALENDAR")
        val payload = lines.joinToString("\r\n", postfix = "\r\n", transform = ::foldLine)
        return payload.toByteArray(StandardCharsets.UTF_8)
    }

    private fun foldLine(line: String): String {
        val maxLineBytes = 75
        val bytes = line.toByteArray(StandardCharsets.UTF_8)
        if (bytes.size <= maxLineBytes) return line
        return buildString {
            var start = 0
            while (start < bytes.size) {
                val spaceBytes = if (start == 0) 0 else 1
                var end = minOf(start + maxLineBytes - spaceBytes, bytes.size)
                // Back up over UTF-8 continuation bytes before inserting the fold.
                while (end < bytes.size && (bytes[end].toInt() and 0xC0) == 0x80) end--
                if (start != 0) append("\r\n ")
                append(String(bytes, start, end - start, StandardCharsets.UTF_8))
                start = end
            }
        }
    }

    fun suggestedFilename(viewTitle: String): String {
        val slug = WorkspacePath.slugify(viewTitle.ifEmpty { "calendar" })
        return "${slug.ifEmpty { "calendar" }}.ics"
    }

    private fun escapeText(raw: String): String = raw
        .replace("\r\n", "\n")
        .replace("\r", "\n")
        .replace("\\", "\\\\")
        .replace(";", "\\;")
        .replace(",", "\\,")
        .replace("\n", "\\n")

    private fun utcDateTimeString(instant: Instant): String =
        instant.atOffset(ZoneOffset.UTC).format(utcDateTimeFmt)
}

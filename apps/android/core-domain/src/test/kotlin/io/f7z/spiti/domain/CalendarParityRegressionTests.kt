package io.f7z.spiti.domain

import io.f7z.spiti.domain.views.CalendarDestinationPickerModel
import io.f7z.spiti.domain.views.FilterField
import io.f7z.spiti.domain.views.FilterGroup
import io.f7z.spiti.domain.views.FilterMatchMode
import io.f7z.spiti.domain.views.FilterNode
import io.f7z.spiti.domain.views.FilterOperator
import io.f7z.spiti.domain.views.FilterRule
import io.f7z.spiti.domain.views.FilterValue
import io.f7z.spiti.domain.views.IcsExporter
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZoneOffset

class CalendarParityRegressionTests {
    @Test
    fun `timed events retain wall clock coordinates and the end of day across DST`() {
        val zone = ZoneId.of("America/New_York")
        val notes = mapOf(
            "spring.md" to "---\ndate-range: 2026-03-08 09:00 to 2026-03-08 10:30\n---\n# Breakfast\n",
            "fall.md" to "---\ndate-range: 2026-11-01 09:00 to 2026-11-02 00:00\n---\n# Workshop\n",
        )
        val items = WorkspaceIndex.build(notes.keys.toList(), notes::getValue, zoneId = zone).calendar.items
        val spring = items.single { it.pagePath == "spring.md" }
        val fall = items.single { it.pagePath == "fall.md" }
        val springDay = LocalDate.of(2026, 3, 8)
        val fallDay = LocalDate.of(2026, 11, 1)

        assertEquals(540 to 630, spring.timedSegment(springDay, zone))
        assertEquals("9:00 AM", spring.shortTimeLabel(springDay, zone))
        assertEquals(540 to 1440, fall.timedSegment(fallDay, zone))
        assertFalse(fall.spansDay(fallDay.plusDays(1), zone))
    }

    @Test
    fun `calendar export folds UTF-8 lines without changing their unfolded text`() {
        val title = "A".repeat(66) + "📅".repeat(40) + " Αθήνα"
        val items = WorkspaceIndex.build(
            paths = listOf("event.md"),
            textForPath = { "---\ndate: 2026-03-08\n---\n# $title\n" },
            zoneId = ZoneOffset.UTC,
        ).calendar.items
        val result = checkNotNull(IcsExporter.export(
            items = items,
            viewTitle = "Calendar",
            groupId = null,
            now = Instant.parse("2026-03-08T12:00:00Z"),
            zoneId = ZoneOffset.UTC,
        )).decodeToString(throwOnInvalidSequence = true)

        assertTrue(result.endsWith("END:VCALENDAR\r\n"))
        assertTrue(result.split("\r\n").all { it.encodeToByteArray().size <= 75 })
        assertTrue(result.contains("SUMMARY:" + "A".repeat(66) + "\r\n 📅"))
        assertTrue(result.replace("\r\n ", "").contains("SUMMARY:$title\r\n"))
    }

    @Test
    fun `calendar destination requires one valid positive path in an all group`() {
        fun path(op: FilterOperator, value: FilterValue) = FilterNode.Rule(
            FilterRule(field = FilterField.Path, op = op, value = value)
        )
        val scoped = path(FilterOperator.STARTS_WITH, FilterValue.Str(" /Projects/Events/ "))
        val excluded = path(FilterOperator.NOT_EQUALS, FilterValue.Str("Projects/Events/archive"))
        val filter = FilterGroup(children = listOf(scoped, excluded))
        assertEquals("Projects/Events", CalendarDestinationPickerModel.defaultDirectory(filter))
        assertEquals("", CalendarDestinationPickerModel.defaultDirectory(filter.copy(match = FilterMatchMode.ANY)))
        assertEquals("", CalendarDestinationPickerModel.defaultDirectory(FilterGroup(children = listOf(excluded))))

        val multiPath = path(FilterOperator.IN_LIST, FilterValue.StringList(listOf("Events", "Trips")))
        val rootAndPath = path(FilterOperator.IN_LIST, FilterValue.StringList(listOf("/", "Events")))
        val invalid = path(FilterOperator.EQUALS, FilterValue.Str("../Events"))
        for (rule in listOf(multiPath, rootAndPath, invalid)) {
            assertEquals("", CalendarDestinationPickerModel.defaultDirectory(FilterGroup(children = listOf(rule))))
        }
        val otherScope = path(FilterOperator.STARTS_WITH, FilterValue.Str("Other"))
        assertEquals("", CalendarDestinationPickerModel.defaultDirectory(filter.copy(children = listOf(scoped, otherScope))))
    }
}

package io.f7z.spiti.domain

import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.domain.views.toCalendarMirrorEvent
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class CalendarMirrorProjectionTests {
    private val group = "3b18e7db-576e-4144-8058-6ab88afc61cb"
    private val zone = ZoneId.of("America/New_York")

    @Test
    fun `all day ranges keep date boundaries across DST`() {
        val item = project("---\ndate-range: 2026-03-07 to 2026-03-09\n---\n# Trip\n")
        assertTrue(item.allDay)
        assertEquals("UTC", item.timeZone)
        assertEquals(Instant.parse("2026-03-07T00:00:00Z").toEpochMilli(), item.startMs)
        assertEquals(Instant.parse("2026-03-10T00:00:00Z").toEpochMilli(), item.endMs)
    }

    @Test
    fun `timed events retain the instant and use a stable source key after edits`() {
        val date = "---\ndate-range: 2026-03-08 09:00 to 2026-03-08 10:30\n---\n"
        val original = project(date + "# Breakfast\n")
        val revised = project(date + "# Coffee\n\nPrivate body.\n")
        assertFalse(original.allDay)
        assertEquals(zone.id, original.timeZone)
        assertEquals(Instant.parse("2026-03-08T13:00:00Z").toEpochMilli(), original.startMs)
        assertEquals(Instant.parse("2026-03-08T14:30:00Z").toEpochMilli(), original.endMs)
        assertEquals(original.key, revised.key)
        assertEquals("Coffee", revised.title)
        val link = revised.description.substringAfterLast("\n\n")
        val decoded = NotesInviteLinkParser.parseNoteDeepLink(link)
        assertEquals(group, decoded?.groupId)
        assertEquals("/event.md", decoded?.path)
        assertFalse(revised.description.contains("Private body"))
    }

    private fun project(markdown: String) = WorkspaceIndex.build(
        paths = listOf("event.md"),
        textForPath = { markdown },
        zoneId = zone,
    ).calendar.items.single().toCalendarMirrorEvent(group, zone)
}

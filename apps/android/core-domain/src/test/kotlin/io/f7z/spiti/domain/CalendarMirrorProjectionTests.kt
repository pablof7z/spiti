package io.f7z.spiti.domain

import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.domain.invites.ParsedSpitiLink
import io.f7z.spiti.domain.invites.SpitiDeepLinkCodec
import io.f7z.spiti.domain.invites.SpitiWorkspaceAddress
import io.f7z.spiti.domain.views.OpenDisposition
import io.f7z.spiti.domain.views.SplitPaneSize
import io.f7z.spiti.domain.views.toCalendarMirrorEvent
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class CalendarMirrorProjectionTests {
    private val group = "3b18e7db-576e-4144-8058-6ab88afc61cb"
    private val zone = ZoneId.of("America/New_York")
    private lateinit var previousCodec: SpitiDeepLinkCodec

    @Before
    fun installStubCodec() {
        previousCodec = NotesInviteLinkParser.deepLinkCodec
        NotesInviteLinkParser.deepLinkCodec = StubCalendarCodec
    }

    @After
    fun restoreCodec() {
        NotesInviteLinkParser.deepLinkCodec = previousCodec
    }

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
        assertEquals(StubCalendarCodec.workspaceAddressForGroupId(group), decoded?.workspaceAddress)
        assertEquals("/event.md", decoded?.path)
        assertFalse(revised.description.contains("Private body"))
    }

    private fun project(markdown: String) = WorkspaceIndex.build(
        paths = listOf("event.md"),
        textForPath = { markdown },
        zoneId = zone,
    ).calendar.items.single().toCalendarMirrorEvent(group, zone)

    private object StubCalendarCodec : SpitiDeepLinkCodec {
        override fun workspaceAddressForGroupId(groupId: String?): SpitiWorkspaceAddress =
            if (groupId == null) SpitiWorkspaceAddress.DefaultLocal
            else SpitiWorkspaceAddress.Opaque("g-${groupId.replace("-", "")}")

        override fun groupIdForWorkspaceAddress(address: SpitiWorkspaceAddress): String? = null
        override fun formatWorkspaceAddressWireHost(address: SpitiWorkspaceAddress): String =
            when (address) {
                is SpitiWorkspaceAddress.DefaultLocal -> "stub-local"
                is SpitiWorkspaceAddress.Opaque -> address.host
            }

        override fun formatNoteUrl(
            workspaceAddress: SpitiWorkspaceAddress,
            path: String,
            itemId: String?,
            disposition: OpenDisposition?,
            splitSize: SplitPaneSize?,
        ): String {
            val host = formatWorkspaceAddressWireHost(workspaceAddress)
            val norm = if (path.startsWith("/")) path else "/$path"
            return "stub://$host$norm"
        }

        override fun parseSpitiUrl(rawUrl: String): ParsedSpitiLink? {
            if (!rawUrl.startsWith("stub://")) return null
            val rest = rawUrl.removePrefix("stub://")
            val slash = rest.indexOf('/')
            if (slash <= 0) return null
            val host = rest.substring(0, slash)
            val path = rest.substring(slash)
            return ParsedSpitiLink.NoteDeepLink(
                workspaceAddress = SpitiWorkspaceAddress.Opaque(host),
                path = path,
                canonicalUrl = rawUrl,
            )
        }

        override fun formatInviteHttpsUrl(token: String): String? = null
        override fun formatInviteAppUrl(token: String): String? = null
        override fun formatPairHttpsUrl(token: String): String? = null
        override fun formatPairAppUrl(token: String): String? = null
        override fun extractCapabilityUrl(rawText: String): String? = null
    }
}

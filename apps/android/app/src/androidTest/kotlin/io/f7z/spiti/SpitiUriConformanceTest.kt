package io.f7z.spiti

import androidx.test.ext.junit.runners.AndroidJUnit4
import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.domain.invites.ParsedSpitiLink
import io.f7z.spiti.peer.SpitiDeepLinkNativeCodec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class SpitiUriConformanceTest {
    @Before
    fun wireNativeCodec() {
        NotesInviteLinkParser.deepLinkCodec = SpitiDeepLinkNativeCodec
    }

    @Test
    fun nativeCodecRoundTripsCanonicalNotesInvitesAndPairing() {
        val groupId = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        val noteUrl = NotesInviteLinkParser.buildNoteUrl(
            groupId = groupId,
            logicalPath = "/trips/crete summer+fun.md",
            itemId = "due:trips/crete summer+fun.md",
        )
        assertEquals(
            "spiti://g-aaaaaaaabbbb4ccc8dddeeeeeeeeeeee/trips/crete%20summer+fun.md?item=due%3Atrips%2Fcrete+summer%2Bfun.md",
            noteUrl,
        )
        val parsedNote = NotesInviteLinkParser.parseNoteDeepLink(noteUrl!!)
        assertNotNull(parsedNote)
        assertEquals(
            groupId,
            NotesInviteLinkParser.deepLinkCodec.groupIdForWorkspaceAddress(parsedNote!!.workspaceAddress),
        )
        assertEquals("/trips/crete summer+fun.md", parsedNote.path)
        assertEquals("due:trips/crete summer+fun.md", parsedNote.itemId)

        assertNull(NotesInviteLinkParser.parseNoteDeepLink("spiti://personal/projects/spiti"))
        assertNull(NotesInviteLinkParser.parse("https://notes.f7z.io/invite?extra=1#peer.abc123"))

        val invite = NotesInviteLinkParser.parseGroupInvite("https://notes.f7z.io/invite#peer.abc123_XYZ-9")
        assertEquals(
            ParsedSpitiLink.GroupInvite(
                token = "abc123_XYZ-9",
                canonicalHttpsUrl = "https://notes.f7z.io/invite#peer.abc123_XYZ-9",
                deepLinkUrl = "spiti://invite#peer.abc123_XYZ-9",
            ),
            invite,
        )

        val pair = NotesInviteLinkParser.parseDevicePairing("spiti://pair#pair.pairToken_01")
        assertEquals(
            ParsedSpitiLink.DevicePairing(
                token = "pairToken_01",
                canonicalHttpsUrl = "https://notes.f7z.io/pair#pair.pairToken_01",
                deepLinkUrl = "spiti://pair#pair.pairToken_01",
            ),
            pair,
        )

        assertEquals(
            "https://notes.f7z.io/invite#peer.tok_99",
            NotesInviteLinkParser.extractInviteOrPairUrl("Join: (https://notes.f7z.io/invite#peer.tok_99), thanks!"),
        )
    }
}

package io.f7z.spiti.domain.views

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PathPinnedCommandsTest {
    @Test
    fun roundTripsPinnedCommandsAndDropsQuickActions() {
        val pin = PathPinnedCommand(
            id = "bug-report",
            commandId = "workspace.new-note",
            arguments = mapOf("template" to "/templates/bug", "directory" to "work"),
            disposition = PinnedOpenDisposition.SPLIT_RIGHT,
            label = "Bug Report",
            icon = "ant",
            order = 0,
        )
        val node = PathPinnedCommands.withPinnedCommands(SettingsNode(), listOf(pin))
        val encoded = node.toJsonString()!!
        assertTrue(encoded.contains("\"pinned_commands\""))
        assertTrue(encoded.contains("\"command_id\""))
        assertTrue(encoded.contains("\"split_right\""))
        assertFalse(encoded.contains("\"quick_actions\""))

        val decoded = SettingsNode.fromJson(encoded)!!
        val pins = PathPinnedCommands.fromNode(decoded)!!
        assertEquals(1, pins.size)
        assertEquals("bug-report", pins[0].id)
        assertEquals("workspace.new-note", pins[0].commandId)
        assertEquals("/templates/bug", pins[0].arguments["template"])
        assertEquals("work", pins[0].arguments["directory"])
        assertEquals(PinnedOpenDisposition.SPLIT_RIGHT, pins[0].disposition)
    }

    @Test
    fun resolvesAncestorMergeDeepestWins() {
        val rootNode = PathPinnedCommands.withPinnedCommands(
            SettingsNode(),
            listOf(
                PathPinnedCommand(id = "new-bug", commandId = "workspace.new-note", label = "Root Bug"),
                PathPinnedCommand(id = "inbox", path = "/inbox", label = "Inbox"),
            ),
        )
        val spitiNode = PathPinnedCommands.withPinnedCommands(
            SettingsNode(),
            listOf(
                PathPinnedCommand(id = "new-bug", commandId = "workspace.new-note", label = "Spiti Bug"),
            ),
        )
        val shared = mapOf("/" to rootNode, "/projects/spiti" to spitiNode)
        val chain = listOf(
            PinnedCommandPathIdentity("/", "/"),
            PinnedCommandPathIdentity("/projects", "/projects"),
            PinnedCommandPathIdentity("/projects/spiti", "/projects/spiti"),
            PinnedCommandPathIdentity("/projects/spiti/editor", "/projects/spiti/editor"),
        )
        val resolved = PathPinnedCommands.resolve(chain, shared)
        assertEquals(listOf("new-bug", "inbox"), resolved.map { it.pin.id })
        assertEquals("Spiti Bug", resolved[0].pin.label)
        assertEquals("/projects/spiti", resolved[0].definedAt.authoredPath)
        assertEquals("/", resolved[1].definedAt.authoredPath)
    }
}

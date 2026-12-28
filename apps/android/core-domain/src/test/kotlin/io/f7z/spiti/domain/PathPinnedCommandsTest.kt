package io.f7z.spiti.domain.views

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PathPinnedCommandsTest {
    @Test
    fun roundTripsPinnedCommandsWithCanonicalArguments() {
        val pin = PathPinnedCommand(
            id = "bug-report",
            commandId = "workspace.new-note",
            arguments = mapOf(
                "template" to "/templates/bug",
                "directory" to "work",
                CommandParameterID.DISPOSITION to OpenDisposition.SPLIT_RIGHT.wireValue,
                CommandParameterID.SPLIT_SIZE to SplitPaneSize.ONE_THIRD.wireValue,
            ),
            label = "Bug Report",
            icon = "ant",
            order = 0,
        )
        val node = PathPinnedCommands.withPinnedCommands(SettingsNode(), listOf(pin))
        val encoded = node.toJsonString()!!
        assertTrue(encoded.contains("\"pinned_commands\""))
        assertTrue(encoded.contains("\"command_id\""))
        assertTrue(encoded.contains("\"split-right\""))
        assertTrue(encoded.contains("\"33%\""))
        assertFalse(encoded.contains("\"quick_actions\""))
        assertFalse(encoded.contains("\"split_right\""))

        val decoded = SettingsNode.fromJson(encoded)!!
        val pins = PathPinnedCommands.fromNode(decoded)!!
        assertEquals(1, pins.size)
        assertEquals("bug-report", pins[0].id)
        assertEquals("workspace.new-note", pins[0].commandId)
        assertEquals("/templates/bug", pins[0].arguments["template"])
        assertEquals("work", pins[0].arguments["directory"])
        assertEquals(OpenDisposition.SPLIT_RIGHT.wireValue, pins[0].arguments[CommandParameterID.DISPOSITION])
        assertEquals(SplitPaneSize.ONE_THIRD.wireValue, pins[0].arguments[CommandParameterID.SPLIT_SIZE])
    }

    @Test
    fun resolvesAncestorMergeDeepestWins() {
        val rootNode = PathPinnedCommands.withPinnedCommands(
            SettingsNode(),
            listOf(
                PathPinnedCommand(id = "new-bug", commandId = "workspace.new-note", label = "Root Bug"),
                PathPinnedCommand(
                    id = "inbox",
                    commandId = "workspace.open-uri",
                    arguments = mapOf("uri" to "/inbox"),
                    label = "Inbox",
                ),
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

package io.f7z.spiti.domain

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.ArchiveFilterMode
import io.f7z.spiti.domain.views.KanbanBoard
import io.f7z.spiti.domain.views.KanbanBoardConfig
import io.f7z.spiti.domain.views.KanbanChildNotesMode
import io.f7z.spiti.domain.views.KanbanColumn
import io.f7z.spiti.domain.views.KanbanColumnColor
import io.f7z.spiti.domain.views.KanbanCreation
import io.f7z.spiti.domain.views.KanbanIdentity
import io.f7z.spiti.domain.views.KanbanMove
import io.f7z.spiti.domain.views.KanbanPropertyRule
import io.f7z.spiti.domain.views.KanbanRuleKind
import io.f7z.spiti.domain.views.KanbanRuleTarget
import io.f7z.spiti.domain.views.SavedView
import io.f7z.spiti.domain.views.SavedViewDocument
import io.f7z.spiti.domain.views.SavedViewEvaluator
import io.f7z.spiti.domain.views.SavedViewPresentation
import io.f7z.spiti.domain.views.SavedViewQueryWire
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.ZoneOffset

class KanbanParityTests {
    private val now = Instant.parse("2026-12-16T12:00:00Z")
    private val memberId = "11111111-1111-4111-8111-111111111111"
    private val alice = KanbanIdentity(memberId, setOf("Alice"), "[@Alice](household-member:$memberId)")

    @Test
    fun `first matching column wins even after fallback and unmatched cards disappear without fallback`() {
        val notes = mapOf(
            "done.md" to "---\nstatus: done\npriority: High\n---\n# Done",
            "loose.md" to "# Loose",
            "priority.md" to "---\npriority: high\n---\n# Priority",
        )
        val priority = column("priority", rule("priority", "HIGH"))
        val done = column("done", rule("status", "done"), startsFolded = true)
        val config = KanbanBoardConfig(listOf(priority, KanbanBoardConfig.fallback(), done))
        val view = SavedView(title = "Board", viewAs = SavedViewPresentation.KANBAN, kanbanConfig = config)
        val context = SavedViewEvaluator.Context(
            WorkspaceIndex.build(notes.keys.toList(), notes::getValue),
            notes::getValue, memberId, unseenPaths = setOf("loose.md"),
        )
        val result = SavedViewEvaluator.evaluate(view, context = context)
        val buckets = checkNotNull(result.kanbanBoard).buckets
        assertEquals(listOf("done.md", "priority.md"), buckets[0].cards.map { it.entry.path }.sorted())
        assertEquals(listOf("loose.md"), buckets[1].cards.map { it.entry.path })
        assertEquals(emptyList<String>(), buckets[2].cards.map { it.entry.path })
        assertTrue(buckets[2].column.startsFolded)
        assertTrue(result.hasUnread)
        val inputWithoutFallback = view.copy(kanbanConfig = KanbanBoardConfig(listOf(priority, done)))
        assertEquals(
            setOf("done.md", "priority.md"),
            SavedViewEvaluator.evaluate(inputWithoutFallback, context = context).matchingNotePaths,
        )
    }

    @Test
    fun `nested Kanban uses matching on-board ancestors and the parent column badge`() {
        val notes = mapOf(
            "README.md" to "---\nstatus: todo\n---\n# Home",
            "foo.md" to "---\nstatus: todo\n---\n# Foo owner",
            "foo/README.md" to "---\nstatus: done\n---\n# Foo folder",
            "foo/bar.md" to "---\nstatus: done\n---\n# Bar task",
            "foo/bar/deep.md" to "---\nstatus: done\n---\n# Deep note",
            "invisible.md" to "# Invisible",
            "invisible/child.md" to "---\nstatus: done\n---\n# Orphan",
        )
        val todo = column("todo", rule("status", "todo")).copy(childPropertyKey = " Status ")
        val done = column("done", rule("status", "done"))
        val view = SavedView(id = "views/board.md", title = "Board", viewAs = SavedViewPresentation.KANBAN,
            kanbanConfig = KanbanBoardConfig(listOf(todo, done), KanbanChildNotesMode.GROUPED))
        val context = SavedViewEvaluator.Context(WorkspaceIndex.build(notes.keys.toList(), notes::getValue),
            notes::getValue, memberId, unseenPaths = setOf("foo/bar.md"))
        val result = SavedViewEvaluator.evaluate(view, context = context)
        assertEquals(3, result.matchingCount)
        assertTrue(result.hasUnread)
        val roots = checkNotNull(result.kanbanBoard).buckets.flatMap { it.cards }
        val owner = roots.single { it.entry.path == "foo.md" }
        assertEquals(setOf("foo/README.md", "foo/bar.md"), owner.children.map { it.entry.path }.toSet())
        assertEquals(listOf("done", "done"), owner.children.map { it.propertyValue })
        assertEquals(setOf("readme.md", "foo.md", "invisible/child.md", "foo/readme.md", "foo/bar.md"), result.matchingNotePaths)
        val hidden = view.copy(kanbanConfig = view.effectiveKanbanConfig.copy(childNotes = KanbanChildNotesMode.HIDDEN))
        assertEquals(setOf("readme.md", "foo.md", "invisible/child.md"),
            SavedViewEvaluator.evaluate(hidden, context = context).matchingNotePaths)
        assertEquals(setOf("foo/bar.md"), SavedViewEvaluator.evaluate(view, "Bar task", context).matchingNotePaths)
        val archivedNotes = notes + ("foo/bar.md" to NoteDocument(notes.getValue("foo/bar.md")).settingArchived(true))
        val archiveIndex = WorkspaceIndex.build(archivedNotes.keys.toList(), archivedNotes::getValue)
        val archiveView = view.copy(
            archived = ArchiveFilterMode.INCLUDE,
            kanbanConfig = view.effectiveKanbanConfig.copy(columns = listOf(todo.copy(childPropertyKey = "archived"), done)),
        )
        val archivedBoard = checkNotNull(SavedViewEvaluator.evaluate(archiveView,
            context = SavedViewEvaluator.Context(archiveIndex, archivedNotes::getValue, memberId),
        ).kanbanBoard)
        assertEquals("true", archivedBoard.buckets.flatMap { it.cards }.single { it.entry.path == "foo.md" }
            .children.single { it.entry.path == "foo/bar.md" }.propertyValue)
        val saved = checkNotNull(SavedViewDocument.parse(view.id, SavedViewDocument.serialize(view)))
        assertEquals(KanbanChildNotesMode.GROUPED, saved.effectiveKanbanConfig.childNotes)
        assertEquals("Status", saved.effectiveKanbanConfig.columns.first().childPropertyKey)
        val legacy = view.copy(kanbanConfig = KanbanBoardConfig(listOf(done)))
        val legacyMarkdown = SavedViewDocument.serialize(legacy)
        assertTrue(!legacyMarkdown.contains("childNotes") && !legacyMarkdown.contains("childPropertyKey"))
        assertEquals(KanbanChildNotesMode.SEPARATE,
            SavedViewDocument.parse(view.id, legacyMarkdown)?.effectiveKanbanConfig?.childNotes)
    }

    @Test
    fun `moves change explicit properties and report earlier matches`() {
        val original = "---\nstatus: backlog\nPriority: High\ndue: 2026-12-15\nextra: keep\n---\n# Task\n\nBody"
        val earlier = column("priority", rule("priority", "high"))
        val target = column("done", rule("status", "done"), clear("due"))
        val config = KanbanBoardConfig(listOf(earlier, target))
        val outcome = KanbanBoard.move(original, target, config, alice) as KanbanMove.Edited
        val updated = NoteDocument(outcome.markdown)
        assertEquals("priority", outcome.earlierColumnTitle)
        assertEquals("done", updated.propertyValue("status"))
        assertEquals("keep", updated.propertyValue("extra"))
        assertEquals("High", updated.propertyValue("Priority"))
        assertNull(updated.dueDate)
        assertEquals("# Task\n\nBody", updated.body)
        assertTrue(KanbanBoard.move(null, target, config, alice) is KanbanMove.Rejected)
        assertNotNull(KanbanBoard.columnIssue(column("reserved", rule("created_by", "me"))))
        assertNotNull(KanbanBoard.columnIssue(column("conflict", rule("status", "done"), clear("STATUS"))))
    }

    @Test
    fun `assignee rules use the assignment and preserve independent mentions`() {
        val reference = checkNotNull(alice.reference)
        val note = "---\nassigned_to: Old\n---\n# Task\n\nAsk $reference."
        val owner = column("mine", currentUser("assigned-to"))
        val maybe = KanbanBoardConfig.fallback()
        val config = KanbanBoardConfig(listOf(owner, maybe))
        val index = WorkspaceIndex.build(listOf("task.md"), { note })
        assertEquals(0, KanbanBoard.bucket(index.entries, config, alice).buckets[0].cards.size)
        val moved = KanbanBoard.move(note, owner, config, alice) as KanbanMove.Edited
        val doc = NoteDocument(moved.markdown)
        assertEquals(reference, doc.assignedTo)
        assertNull(doc.propertyValue("assigned_to"))
        assertTrue(doc.body.contains(reference))
        assertTrue(KanbanBoard.move(note, owner, config, KanbanIdentity()) is KanbanMove.Rejected)
    }

    @Test
    fun `creation uses a satisfiable branch and avoids rewriting an existing path`() {
        val inbox = column("inbox", clear("status"))
        val planning = column("planning", rule("status", "planning"))
        val config = KanbanBoardConfig(listOf(inbox, planning))
        val global = """{"all":[["path","not in",["/archive"]],{"any":[["path","under","/inbox"],["property:status","exists"]]}]}"""
        val view = SavedView(
            title = "Work",
            viewAs = SavedViewPresentation.KANBAN,
            kanbanConfig = config,
            filter = SavedViewQueryWire.decodeFilter(Json.parseToJsonElement(global)),
        )
        val inInbox = create(view, inbox) as KanbanCreation.Ready
        assertEquals("inbox/field-notes.md", inInbox.path)
        assertNull(NoteDocument(inInbox.markdown).propertyValue("status"))
        assertNull(NoteDocument(inInbox.markdown).propertyValue("created_at"))
        assertNull(NoteDocument(inInbox.markdown).propertyValue("Created by"))
        val createsAtRoot = create(view, planning, setOf("FIELD-NOTES.md")) as KanbanCreation.Ready
        assertEquals("field-notes-2.md", createsAtRoot.path)
        assertEquals("planning", NoteDocument(createsAtRoot.markdown).propertyValue("status"))

        val narrower = view.copy(filter = SavedViewQueryWire.decodeFilter(
            Json.parseToJsonElement("""{"all":[$global,["path","under","projects/spiti"]]}"""),
        ))
        assertNotNull(KanbanBoard.unreachableReason(inbox, narrower.filter, alice))
        assertTrue(create(narrower, inbox) is KanbanCreation.Rejected)
        assertNull(KanbanBoard.unreachableReason(planning, narrower.filter, alice))
        val inProject = create(narrower, planning) as KanbanCreation.Ready
        assertEquals("projects/spiti/field-notes.md", inProject.path)
        assertTrue(NoteDocument(inProject.markdown).body.endsWith("An observation\n"))
    }

    private fun create(view: SavedView, column: KanbanColumn, occupied: Set<String> = emptySet()) =
        KanbanBoard.create(view, column, "Field notes", "An observation", occupied, alice, now, ZoneOffset.UTC)

    private fun column(id: String, vararg rules: KanbanPropertyRule, startsFolded: Boolean = false) =
        KanbanColumn(id, id, KanbanColumnColor.BLUE, startsFolded = startsFolded, rules = rules.toList())

    private fun rule(key: String, value: String) = KanbanPropertyRule(key, key, KanbanRuleTarget(KanbanRuleKind.VALUE, value))
    private fun clear(key: String) = KanbanPropertyRule(key, key, KanbanRuleTarget(KanbanRuleKind.EMPTY))
    private fun currentUser(key: String) = KanbanPropertyRule(key, key, KanbanRuleTarget(KanbanRuleKind.CURRENT_USER))
}

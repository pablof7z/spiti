package io.f7z.spiti.domain

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.ArchiveFilterMode
import io.f7z.spiti.domain.views.FilterField
import io.f7z.spiti.domain.views.FilterGroup
import io.f7z.spiti.domain.views.FilterNode
import io.f7z.spiti.domain.views.FilterOperator
import io.f7z.spiti.domain.views.FilterRule
import io.f7z.spiti.domain.views.FilterValue
import io.f7z.spiti.domain.views.KanbanBoard
import io.f7z.spiti.domain.views.KanbanBoardConfig
import io.f7z.spiti.domain.views.KanbanChildNotesMode
import io.f7z.spiti.domain.views.KanbanColumn
import io.f7z.spiti.domain.views.KanbanColumnColor
import io.f7z.spiti.domain.views.KanbanColumnWriteAction
import io.f7z.spiti.domain.views.KanbanCreation
import io.f7z.spiti.domain.views.KanbanIdentity
import io.f7z.spiti.domain.views.KanbanMove
import io.f7z.spiti.domain.views.ViewAssigneeToken
import io.f7z.spiti.domain.views.ViewDocument
import io.f7z.spiti.domain.views.ViewEvaluator
import io.f7z.spiti.domain.views.ViewPresentation
import io.f7z.spiti.domain.views.ViewQueryWire
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
        val view = WorkspaceView(title = "Board", viewAs = ViewPresentation.KANBAN, kanbanConfig = config)
        val context = ViewEvaluator.Context(
            WorkspaceIndex.build(notes.keys.toList(), notes::getValue),
            notes::getValue, memberId, unseenPaths = setOf("loose.md"),
        )
        val result = ViewEvaluator.evaluate(view, context = context)
        val buckets = checkNotNull(result.kanbanBoard).buckets
        assertEquals(listOf("done.md", "priority.md"), buckets[0].cards.map { it.entry.path }.sorted())
        assertEquals(listOf("loose.md"), buckets[1].cards.map { it.entry.path })
        assertEquals(emptyList<String>(), buckets[2].cards.map { it.entry.path })
        assertTrue(buckets[2].column.startsFolded)
        assertTrue(result.hasUnread)
        val inputWithoutFallback = view.copy(kanbanConfig = KanbanBoardConfig(listOf(priority, done)))
        assertEquals(
            setOf("done.md", "priority.md"),
            ViewEvaluator.evaluate(inputWithoutFallback, context = context).matchingNotePaths,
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
        val view = WorkspaceView(id = "views/board.md", title = "Board", viewAs = ViewPresentation.KANBAN,
            kanbanConfig = KanbanBoardConfig(listOf(todo, done), KanbanChildNotesMode.GROUPED))
        val context = ViewEvaluator.Context(WorkspaceIndex.build(notes.keys.toList(), notes::getValue),
            notes::getValue, memberId, unseenPaths = setOf("foo/bar.md"))
        val result = ViewEvaluator.evaluate(view, context = context)
        assertEquals(3, result.matchingCount)
        assertTrue(result.hasUnread)
        val roots = checkNotNull(result.kanbanBoard).buckets.flatMap { it.cards }
        val owner = roots.single { it.entry.path == "foo.md" }
        assertEquals(setOf("foo/README.md", "foo/bar.md"), owner.children.map { it.entry.path }.toSet())
        assertEquals(listOf("done", "done"), owner.children.map { it.propertyValue })
        assertEquals(setOf("readme.md", "foo.md", "invisible/child.md", "foo/readme.md", "foo/bar.md"), result.matchingNotePaths)
        val hidden = view.copy(kanbanConfig = view.effectiveKanbanConfig.copy(childNotes = KanbanChildNotesMode.HIDDEN))
        assertEquals(setOf("readme.md", "foo.md", "invisible/child.md"),
            ViewEvaluator.evaluate(hidden, context = context).matchingNotePaths)
        assertEquals(setOf("foo/bar.md"), ViewEvaluator.evaluate(view, "Bar task", context).matchingNotePaths)
        val archivedNotes = notes + ("foo/bar.md" to NoteDocument(notes.getValue("foo/bar.md")).settingArchived(true))
        val archiveIndex = WorkspaceIndex.PageCache().build(
            archivedNotes.keys.toList(), archivedNotes::getValue, { 0L },
            resolvedPropertiesByPath = context.index.resolvedPropertiesByPath,
            activePaths = archivedNotes.keys - setOf("foo/bar.md", "foo/bar/deep.md"),
        )
        val archiveView = view.copy(
            archived = ArchiveFilterMode.INCLUDE,
            kanbanConfig = view.effectiveKanbanConfig.copy(columns = listOf(todo.copy(childPropertyKey = "archived"), done)),
        )
        val archivedBoard = checkNotNull(ViewEvaluator.evaluate(archiveView,
            context = ViewEvaluator.Context(archiveIndex, archivedNotes::getValue, memberId),
        ).kanbanBoard)
        assertFalse(archivedBoard.buckets.flatMap { it.cards }.any { card ->
            card.entry.path == "foo/bar.md" || card.children.any { it.entry.path == "foo/bar.md" }
        })
        val serialized = ViewDocument.serialize(view)
        assertTrue("Expected FilterGroup wire key 'filter'", serialized.contains("\"filter\""))
        assertFalse("Must not emit removed 'rules' key", serialized.contains("\"rules\""))
        val saved = checkNotNull(ViewDocument.parse(view.id, serialized))
        assertEquals(KanbanChildNotesMode.GROUPED, saved.effectiveKanbanConfig.childNotes)
        assertEquals("Status", saved.effectiveKanbanConfig.columns.first().childPropertyKey)
        assertEquals(1, saved.effectiveKanbanConfig.columns.first().filter.children.size)
        val minimal = view.copy(kanbanConfig = KanbanBoardConfig(listOf(done)))
        val minimalMarkdown = ViewDocument.serialize(minimal)
        assertTrue(!minimalMarkdown.contains("childNotes") && !minimalMarkdown.contains("childPropertyKey"))
        assertEquals(KanbanChildNotesMode.SEPARATE,
            ViewDocument.parse(view.id, minimalMarkdown)?.effectiveKanbanConfig?.childNotes)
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
        val readOnlyCol = column("ro", FilterRule("ro", FilterField.Property("created_by"), FilterOperator.EQUALS, FilterValue.Str("me")))
        assertFalse(readOnlyCol.acceptsCardDrop)
        assertTrue(KanbanBoard.move(original, readOnlyCol, KanbanBoardConfig(listOf(readOnlyCol)), alice) is KanbanMove.Rejected)
    }

    @Test
    fun `assignee rules use the assignment and preserve independent mentions`() {
        val reference = checkNotNull(alice.reference)
        val note = "---\nassigned_to: Old\n---\n# Task\n\nAsk $reference."
        val owner = column("mine", currentUserAssigned())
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
    fun `extractWriteActions derives path, tag, assignee, and property actions`() {
        val col = column(
            "sprint",
            FilterRule("p", FilterField.Path, FilterOperator.STARTS_WITH, FilterValue.Str("projects/spiti")),
            FilterRule("t", FilterField.Tags, FilterOperator.IN_LIST, FilterValue.StringList(listOf("#urgent"))),
            rule("status", "in-progress"),
        )
        assertEquals(
            listOf(
                KanbanColumnWriteAction.MoveToDirectory("projects/spiti"),
                KanbanColumnWriteAction.AddTags(listOf("urgent")),
                KanbanColumnWriteAction.SetProperty("status", "in-progress"),
            ),
            col.extractWriteActions(),
        )
    }

    @Test
    fun `creation uses a satisfiable branch and avoids rewriting an existing path`() {
        val inbox = column("inbox", clear("status"))
        val planning = column("planning", rule("status", "planning"))
        val config = KanbanBoardConfig(listOf(inbox, planning))
        val global = """{"all":[["path","not in",["/archive"]],{"any":[["path","under","/inbox"],["property:status","exists"]]}]}"""
        val view = WorkspaceView(
            title = "Work",
            viewAs = ViewPresentation.KANBAN,
            kanbanConfig = config,
            filter = ViewQueryWire.decodeFilter(Json.parseToJsonElement(global)),
        )
        val inInbox = create(view, inbox) as KanbanCreation.Ready
        assertEquals("inbox/field-notes.md", inInbox.path)
        assertNull(NoteDocument(inInbox.markdown).propertyValue("status"))
        assertNull(NoteDocument(inInbox.markdown).propertyValue("created_at"))
        assertNull(NoteDocument(inInbox.markdown).propertyValue("Created by"))
        val createsAtRoot = create(view, planning, setOf("FIELD-NOTES.md")) as KanbanCreation.Ready
        assertEquals("field-notes-2.md", createsAtRoot.path)
        assertEquals("planning", NoteDocument(createsAtRoot.markdown).propertyValue("status"))

        val narrower = view.copy(filter = ViewQueryWire.decodeFilter(
            Json.parseToJsonElement("""{"all":[$global,["path","under","projects/spiti"]]}"""),
        ))
        assertNotNull(KanbanBoard.unreachableReason(inbox, narrower.filter, alice))
        assertTrue(create(narrower, inbox) is KanbanCreation.Rejected)
        assertNull(KanbanBoard.unreachableReason(planning, narrower.filter, alice))
        val inProject = create(narrower, planning) as KanbanCreation.Ready
        assertEquals("projects/spiti/field-notes.md", inProject.path)
        assertTrue(NoteDocument(inProject.markdown).body.endsWith("An observation\n"))
    }

    private fun create(view: WorkspaceView, column: KanbanColumn, occupied: Set<String> = emptySet()) =
        KanbanBoard.create(view, column, "Field notes", "An observation", occupied, alice, now, ZoneOffset.UTC)

    private fun column(id: String, vararg rules: FilterRule, startsFolded: Boolean = false) =
        KanbanColumn(
            id = id,
            title = id,
            color = KanbanColumnColor.BLUE,
            startsFolded = startsFolded,
            filter = FilterGroup(id = id, children = rules.map { FilterNode.Rule(it) }),
        )

    private fun rule(key: String, value: String) =
        FilterRule(key, FilterField.Property(key), FilterOperator.EQUALS, FilterValue.Str(value))

    private fun clear(key: String) =
        FilterRule(key, FilterField.Property(key), FilterOperator.IS_EMPTY, FilterValue.None)

    private fun currentUserAssigned() =
        FilterRule("assigned", FilterField.Assigned, FilterOperator.IN_LIST, FilterValue.StringList(listOf(ViewAssigneeToken.CURRENT_USER)))
}

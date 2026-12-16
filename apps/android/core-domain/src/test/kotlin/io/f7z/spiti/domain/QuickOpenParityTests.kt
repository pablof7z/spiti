package io.f7z.spiti.domain

import io.f7z.spiti.domain.views.QuickOpenHistoryEntry
import io.f7z.spiti.domain.views.QuickOpenHistoryStore
import io.f7z.spiti.domain.views.QuickOpenItem
import io.f7z.spiti.domain.views.QuickOpenPathFormatting
import io.f7z.spiti.domain.views.QuickOpenRanker
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspacePath
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.file.Files
import java.time.ZoneOffset

class QuickOpenParityTests {
    private val notes = mapOf(
        "projects/README.md" to "---\nicon: 🗂️\n---\n# Projects and Plans\n",
        "projects/former/readme.MD" to "---\nicon: 📦\n---\n# Former Contacts\n",
        "projects/former/alex.md" to "---\nicon: 🧭\n---\n# Alex Expedition Log\n",
        "projects/child-notes/trip.md" to "# Packing List\n",
        "notes/unicode.md" to "# İstanbul Map\n",
    )
    private val index = WorkspaceIndex.build(
        paths = notes.keys.toList(),
        textForPath = { notes[it].orEmpty() },
        modifiedAtMsForPath = { 0L },
        zoneId = ZoneOffset.UTC,
    )

    @Test
    fun titlesAndAncestorsCarryIconsAndTitleHighlights() {
        val result = rank("expedition").first()
        assertEquals("Alex Expedition Log", result.displayTitle)
        assertEquals((5..14).toSet(), result.matchedTitleIndices)
        assertEquals("🧭", (result.kind as QuickOpenItem.Kind.Note).icon?.value)
        assertEquals(listOf("Projects and Plans", "Former Contacts"), result.breadcrumbs.map { it.title })
        assertEquals(listOf("🗂️", "📦"), result.breadcrumbs.map { it.icon?.value })
        assertEquals(notes.keys.first(), result.breadcrumbs.first().icon?.sourcePath)
    }

    @Test
    fun readmeIsTheOnlyOpenerForTheFolderAndKeepsItsHistory() {
        val result = rank("/Projects/Former/").first()
        assertEquals("projects/former/readme.MD", result.notePath)
        assertEquals("Former Contacts", result.displayTitle)
        assertEquals(listOf("Projects and Plans"), result.breadcrumbs.map { it.title })
        assertFalse(rank("former").any { it.kind == QuickOpenItem.Kind.Folder("projects/former/") })
        assertFalse(rank("/Projects/Former/").any { it.kind is QuickOpenItem.Kind.Create })
        val recent = QuickOpenRanker.rank(
            rawQuery = "",
            entries = index.entries,
            history = mapOf("projects/former/readme.md" to QuickOpenHistoryEntry(3, 10)),
        )
        assertEquals("projects/former/readme.MD", recent.first().notePath)
        assertEquals(3, (recent.first().kind as QuickOpenItem.Kind.Note).openCount)
    }

    @Test
    fun logicalNoteLinksResolveSoloAndShadowedReadmesWithoutBreakingStorageLinks() {
        val existing = WorkspacePath.Catalog(listOf(
            "README.md", "projects/README.md", "today.md", "today/README.md", "workout.md.md",
        ))
        assertEquals("README.md", existing.existingLink("/", "today/README.md"))
        assertEquals("projects/README.md", existing.existingLink("/Projects", "today/README.md"))
        assertEquals("today.md", existing.existingLink("today/", "README.md"))
        assertEquals("today/README.md", existing.existingLink("/today/README", "README.md"))
        assertEquals("today/README.md", existing.existingLink("/today/README.md", "README.md"))
        assertEquals("workout.md.md", existing.existingLink("/workout.md", "README.md"))
        assertEquals("today/README", existing.companionDirectory("today/README.md"))
        assertEquals("projects/workout.md.md", QuickOpenPathFormatting.normalizedCreatePath("projects/workout.md"))
    }

    @Test
    fun foldersWithoutReadmeKeepTheirTargetAndUseReadableLabels() {
        val result = rank("child-notes").first { it.isFolder }
        assertEquals(QuickOpenItem.Kind.Folder("projects/child-notes/"), result.kind)
        assertEquals("Child notes", result.displayTitle)
        assertEquals(listOf("Projects and Plans"), result.breadcrumbs.map { it.title })
        assertEquals(listOf("Projects and Plans", "Child notes"), rank("packing").first().breadcrumbs.map { it.title })
    }

    @Test
    fun unicodeFuzzyHighlightsReferenceTheOriginalTitle() {
        val result = rank("imap").first()
        assertEquals("İstanbul Map", result.displayTitle)
        assertTrue(result.matchedTitleIndices.all { it in result.displayTitle.indices })
        assertEquals("İMap", result.matchedTitleIndices.sorted().map(result.displayTitle::get).joinToString(""))
    }

    @Test
    fun historyPersistsOneEntryForCaseVariantsAndStaysInsideItsGroup() {
        val root = Files.createTempDirectory("spiti-quick-open-history").toFile()
        try {
            val first = root.resolve("first").apply { mkdir() }
            val second = root.resolve("second").apply { mkdir() }
            val history = QuickOpenHistoryStore(first)
            history.recordOpen("Projects/Former/README.md", 20)
            history.recordOpen("projects/former/readme.MD", 10)
            assertEquals(
                mapOf("projects/former/readme.md" to QuickOpenHistoryEntry(2, 20)),
                QuickOpenHistoryStore(first).entries,
            )
            assertTrue(QuickOpenHistoryStore(second).entries.isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }

    private fun rank(query: String): List<QuickOpenItem> =
        QuickOpenRanker.rank(query, index.entries, emptyMap())
}

package io.f7z.spiti.domain

import io.f7z.spiti.domain.views.FilterDateValue
import io.f7z.spiti.domain.views.FilterField
import io.f7z.spiti.domain.views.FilterGroup
import io.f7z.spiti.domain.views.FilterNode
import io.f7z.spiti.domain.views.FilterOperator
import io.f7z.spiti.domain.views.FilterRule
import io.f7z.spiti.domain.views.FilterValue
import io.f7z.spiti.domain.views.FolderCollapseWindow
import io.f7z.spiti.domain.views.FolderSortDirection
import io.f7z.spiti.domain.views.FolderSortField
import io.f7z.spiti.domain.views.FolderSortSetting
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.views.NotePresenceSummary
import io.f7z.spiti.domain.views.SettingsNode
import io.f7z.spiti.domain.views.ViewEvaluator
import io.f7z.spiti.domain.views.ViewPresentation
import io.f7z.spiti.domain.views.ViewQueryWire
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.Instant
import java.time.ZoneOffset

class AndroidParityWaveTests {

    @Test
    fun `folder sort and collapse window settings round-trip and inherit matching iOS`() {
        val node = SettingsNode()
            .withFolderSort(FolderSortSetting(FolderSortField.UPDATED_AT, FolderSortDirection.DESCENDING))
            .withFolderCollapseWindow(FolderCollapseWindow.ONE_DAY)
        val json = checkNotNull(node.toJsonString())
        val decoded = checkNotNull(SettingsNode.fromJson(json))
        assertEquals(FolderSortSetting(FolderSortField.UPDATED_AT, FolderSortDirection.DESCENDING), decoded.folderSort)
        assertEquals(FolderCollapseWindow.ONE_DAY, decoded.folderCollapseWindow)

        val shared = mapOf("/projects" to decoded)
        assertEquals(
            FolderSortSetting(FolderSortField.UPDATED_AT, FolderSortDirection.DESCENDING),
            LayeredSettingsResolver.resolveFolderSort("/projects/spiti", "personal", shared),
        )
        assertEquals(
            FolderCollapseWindow.ONE_DAY,
            LayeredSettingsResolver.resolveFolderCollapseWindow("/projects/spiti", "personal", shared),
        )
        assertEquals(
            FolderCollapseWindow.ONE_HOUR,
            LayeredSettingsResolver.resolveFolderCollapseWindow("/inbox", "personal", shared),
        )
    }

    @Test
    fun `presence and last_presence filters round-trip via ViewQueryWire and evaluate group presence`() {
        val now = Instant.parse("2026-12-18T12:00:00Z")
        val notes = mapOf(
            "active.md" to "# Active",
            "recent.md" to "# Recent",
            "stale.md" to "# Stale",
        )
        val index = WorkspaceIndex.build(notes.keys.toList(), notes::getValue)
        val presence = mapOf(
            "active.md" to NotePresenceSummary(activeCount = 1, lastSeenMs = now.toEpochMilli(), activeNames = listOf("Pablo")),
            "recent.md" to NotePresenceSummary(activeCount = 0, lastSeenMs = now.minusSeconds(3600).toEpochMilli()),
            "stale.md" to NotePresenceSummary(activeCount = 0, lastSeenMs = Instant.parse("2026-11-01T00:00:00Z").toEpochMilli()),
        )
        val ctx = ViewEvaluator.Context(
            index = index,
            textForPath = notes::getValue,
            currentMemberId = null,
            now = now,
            zoneId = ZoneOffset.UTC,
            groupPresenceByPath = presence,
        )

        val activeFilter = FilterGroup(children = listOf(
            FilterNode.Rule(FilterRule("p1", FilterField.Presence, FilterOperator.EXISTS, FilterValue.None))
        ))
        val encodedActive = ViewQueryWire.encodeFilter(activeFilter)
        val decodedActive = ViewQueryWire.decodeFilter(encodedActive)
        val activeRes = ViewEvaluator.evaluate(
            WorkspaceView(title = "Active", viewAs = ViewPresentation.NOTES, filter = decodedActive),
            context = ctx,
        )
        assertEquals(listOf("active.md"), activeRes.entries.map { it.path })

        val recentFilter = FilterGroup(children = listOf(
            FilterNode.Rule(
                FilterRule(
                    "p2",
                    FilterField.LastPresence,
                    FilterOperator.GREATER_THAN_OR_EQUAL,
                    FilterValue.DateVal(FilterDateValue.RelativeDays(-7)),
                )
            )
        ))
        val decodedRecent = ViewQueryWire.decodeFilter(ViewQueryWire.encodeFilter(recentFilter))
        val recentRes = ViewEvaluator.evaluate(
            WorkspaceView(title = "Recent", viewAs = ViewPresentation.NOTES, filter = decodedRecent),
            context = ctx,
        )
        assertEquals(setOf("active.md", "recent.md"), recentRes.entries.map { it.path }.toSet())
    }
}

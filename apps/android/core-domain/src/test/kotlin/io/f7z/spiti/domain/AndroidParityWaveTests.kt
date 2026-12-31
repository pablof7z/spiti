package io.f7z.spiti.domain

import io.f7z.spiti.domain.views.FolderCollapseWindow
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.views.SettingsNode
import io.f7z.spiti.domain.views.SortDirection
import io.f7z.spiti.domain.views.SortKey
import io.f7z.spiti.domain.views.SortSpec
import org.junit.Assert.assertEquals
import org.junit.Test

class AndroidParityWaveTests {

    @Test
    fun `folder sort and collapse window settings round-trip and inherit matching iOS`() {
        val node = SettingsNode()
            .withFolderSort(SortSpec(SortKey.UpdatedAt, SortDirection.DESCENDING))
            .withFolderCollapseWindow(FolderCollapseWindow.ONE_DAY)
        val json = checkNotNull(node.toJsonString())
        val decoded = checkNotNull(SettingsNode.fromJson(json))
        assertEquals(SortSpec(SortKey.UpdatedAt, SortDirection.DESCENDING), decoded.folderSort)
        assertEquals(FolderCollapseWindow.ONE_DAY, decoded.folderCollapseWindow)

        val shared = mapOf("/projects" to decoded)
        assertEquals(
            SortSpec(SortKey.UpdatedAt, SortDirection.DESCENDING),
            LayeredSettingsResolver.resolveFolderSort("/projects/spiti", shared),
        )
        assertEquals(
            FolderCollapseWindow.ONE_DAY,
            LayeredSettingsResolver.resolveFolderCollapseWindow("/projects/spiti", shared),
        )
        assertEquals(
            FolderCollapseWindow.ONE_HOUR,
            LayeredSettingsResolver.resolveFolderCollapseWindow("/inbox", shared),
        )
    }
}

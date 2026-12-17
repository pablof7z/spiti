package io.f7z.spiti.domain

import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.PathMetadataField
import io.f7z.spiti.domain.workspace.PathMetadataSource
import io.f7z.spiti.domain.workspace.PathMetadataStore
import io.f7z.spiti.domain.workspace.PathMetadataValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PathMetadataTest {
    @Test
    fun `precedence puts Loro over Frontmatter and isolates per-source pushes`() {
        val loroEpochMs = 1_700_000_000_000L
        val staleEpochMs = 1_600_000_000_000L

        var store = PathMetadataStore()
        store = store.update(
            path = "notes/plan.md",
            source = PathMetadataSource.Frontmatter,
            fields = listOf(
                PathMetadataField(
                    key = "created_at",
                    label = "Created",
                    value = PathMetadataValue.Date(staleEpochMs),
                    isReadOnly = false,
                    source = PathMetadataSource.Frontmatter,
                ),
                PathMetadataField(
                    key = "status",
                    label = "Status",
                    value = PathMetadataValue.Text("done"),
                    isReadOnly = false,
                    source = PathMetadataSource.Frontmatter,
                ),
            ),
        )
        store = store.update(
            path = "notes/plan.md",
            source = PathMetadataSource.Loro,
            fields = PathMetadataStore.loroFields(
                createdAtMs = loroEpochMs,
                createdById = null,
                createdByName = "Pablo",
                updatedAtMs = loroEpochMs,
                updatedById = null,
                updatedByName = "Eleni",
            ),
        )
        store = store.replaceSource(
            source = PathMetadataSource.Presence,
            byPath = mapOf(
                "notes/plan.md" to listOf(
                    PathMetadataField(
                        key = "active_presence",
                        label = "Active",
                        value = PathMetadataValue.Text("Eleni"),
                        isReadOnly = true,
                        source = PathMetadataSource.Presence,
                    )
                )
            ),
        )

        val merged = store.fields("notes/plan.md")
        val created = merged.first { it.key == "created_at" }
        assertEquals(PathMetadataSource.Loro, created.source)
        assertEquals(PathMetadataValue.Date(loroEpochMs), created.value)
        assertTrue(created.isReadOnly)

        // Updating presence slice to empty leaves Loro and Frontmatter untouched.
        store = store.replaceSource(PathMetadataSource.Presence, emptyMap())
        val afterPresenceClear = store.readOnlyFields("notes/plan.md")
        assertEquals(
            listOf("created_at", "created_by", "updated_at", "updated_by"),
            afterPresenceClear.map { it.key },
        )
        assertTrue(store.fields("notes/plan.md").any { it.key == "status" })
    }

    @Test
    fun `source ordering respects Loro, Presence, Plugin alphabetical, then Frontmatter`() {
        val sources = listOf(
            PathMetadataSource.Frontmatter,
            PathMetadataSource.Plugin("zeta"),
            PathMetadataSource.Presence,
            PathMetadataSource.Plugin("alpha"),
            PathMetadataSource.Loro,
        )
        assertEquals(
            listOf(
                PathMetadataSource.Loro,
                PathMetadataSource.Presence,
                PathMetadataSource.Plugin("alpha"),
                PathMetadataSource.Plugin("zeta"),
                PathMetadataSource.Frontmatter,
            ),
            sources.sorted(),
        )
    }

    @Test
    fun `removePath and loroFields handle empty values and roster lookup`() {
        val memberId = "11111111-1111-4111-8111-111111111111"
        val roster = HouseholdRoster(
            currentMemberId = memberId,
            members = listOf(
                HouseholdMember(id = memberId, name = "Pablo F", detail = null, active = true),
            ),
        )

        val fields = PathMetadataStore.loroFields(
            createdAtMs = 0L,
            createdById = memberId,
            createdByName = "Old Name",
            updatedAtMs = 1_700_000_000_000L,
            updatedById = null,
            updatedByName = "   ",
        )
        assertEquals(listOf("created_by", "updated_at"), fields.map { it.key })
        assertEquals("Pablo F", fields.first { it.key == "created_by" }.value.displayText(roster))

        var store = PathMetadataStore()
            .update("a.md", PathMetadataSource.Loro, fields)
            .update("b.md", PathMetadataSource.Loro, fields)
        store = store.removePath("a.md")
        assertTrue(store.fields("a.md").isEmpty())
        assertFalse(store.fields("b.md").isEmpty())
    }
}

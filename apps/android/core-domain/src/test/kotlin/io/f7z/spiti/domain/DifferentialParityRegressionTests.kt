package io.f7z.spiti.domain

import io.f7z.spiti.domain.agent.AgentActivityItem
import io.f7z.spiti.domain.agent.AgentAuthSigning
import io.f7z.spiti.domain.agent.AgentSessionStatus
import io.f7z.spiti.domain.agent.AgentSessionSummary
import io.f7z.spiti.domain.agent.AgentTranscriptItem
import io.f7z.spiti.domain.agent.AgentTurnStatus
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.SmartURLPaste
import io.f7z.spiti.domain.views.CalendarDateGrid
import io.f7z.spiti.domain.views.CalendarViewLayout
import io.f7z.spiti.domain.views.ContactRecordMapper
import io.f7z.spiti.domain.views.FilterField
import io.f7z.spiti.domain.views.FilterGroup
import io.f7z.spiti.domain.views.FilterNode
import io.f7z.spiti.domain.views.FilterOperator
import io.f7z.spiti.domain.views.FilterRule
import io.f7z.spiti.domain.views.FilterValue
import io.f7z.spiti.domain.views.SavedView
import io.f7z.spiti.domain.views.SavedViewEvaluator
import io.f7z.spiti.domain.views.SavedViewPresentation
import io.f7z.spiti.domain.views.SavedViewSort
import io.f7z.spiti.domain.views.SavedViewSortDirection
import io.f7z.spiti.domain.views.SavedViewSortField
import io.f7z.spiti.domain.views.SettingsNode
import io.f7z.spiti.domain.workspace.DomainPlainSummary
import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.domain.workspace.WorkspaceSidebarNode
import io.f7z.spiti.domain.workspace.WorkspaceSidebarTree
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZoneOffset
import java.util.Locale
import java.util.TimeZone

class DifferentialParityRegressionTests {

    @Test
    fun `emoji validation across WorkspaceIndex, WorkspaceSidebarTree, and SavedView uses NoteDocument isEmoji`() {
        val accepted = listOf("👨‍👩‍👧", "🇬🇷", "👩🏽‍🤝‍👩🏻", "❤️", "©️")
        val rejected = listOf("©", "®", "™", "☀", "❤", "plain")

        val notes = buildMap {
            accepted.forEachIndexed { idx, icon ->
                put("accepted-$idx.md", "---\nicon: \"$icon\"\n---\n# Accepted $idx\n")
            }
            rejected.forEachIndexed { idx, icon ->
                put("rejected-$idx.md", "---\nicon: \"$icon\"\n---\n# Rejected $idx\n")
            }
        }

        val index = WorkspaceIndex.build(
            paths = notes.keys.toList(),
            textForPath = { notes[it].orEmpty() },
            zoneId = ZoneOffset.UTC,
        )

        accepted.forEachIndexed { idx, icon ->
            val path = "accepted-$idx.md"
            assertEquals("WorkspaceIndex should accept $icon", icon, index.entry(path)?.icon)
            assertEquals("WorkspaceSidebarTree should accept $icon", icon, WorkspaceSidebarTree.sidebarSignature(path, notes[path]).icon)
            assertEquals("SavedView should accept $icon", icon, SavedView(id = "v-$idx", title = "V", icon = icon).emojiIcon)
        }

        rejected.forEachIndexed { idx, symbol ->
            val path = "rejected-$idx.md"
            assertNull("WorkspaceIndex should reject $symbol", index.entry(path)?.icon)
            assertNull("WorkspaceSidebarTree should reject $symbol", WorkspaceSidebarTree.sidebarSignature(path, notes[path]).icon)
            assertNull("SavedView should reject $symbol", SavedView(id = "r-$idx", title = "R", icon = symbol).emojiIcon)
        }
    }

    @Test
    fun `workspace sidebar tree respects SegmentedDocumentCodec unclosed fence rules for checklist leaf visibility`() {
        val notes = mapOf(
            "README.md" to "# Home\n",
            "parent.md" to """
                # Parent

                ```markdown
                unclosed fence before checklist link
                - [ ] [Hidden Leaf](parent/hidden-leaf.md)
                - [ ] [Visible Own Checklist](parent/visible-leaf.md)
            """.trimIndent(),
            "parent/hidden-leaf.md" to "# Hidden Leaf\nJust prose.\n",
            "parent/visible-leaf.md" to """
                # Visible Own Checklist

                ```kotlin
                // unclosed fence inside child before its own checklist
                val x = 1
                - [ ] Subtask inside child
            """.trimIndent(),
        )

        val index = WorkspaceIndex.build(
            paths = notes.keys.toList(),
            textForPath = { notes[it].orEmpty() },
            zoneId = ZoneOffset.UTC,
        )
        val tree = WorkspaceSidebarTree.build(
            entries = index.entries,
            textForPath = { notes[it].orEmpty() },
        )

        fun flatten(nodes: List<WorkspaceSidebarNode>): List<WorkspaceSidebarNode> =
            nodes + nodes.flatMap { flatten(it.children.orEmpty()) }
        val flatPaths = flatten(tree).map { it.notePath }.toSet()

        assertFalse("Checklist link after unclosed fence should still hide plain leaf", "parent/hidden-leaf.md" in flatPaths)
        assertTrue("Own checklist after unclosed fence should keep leaf visible", "parent/visible-leaf.md" in flatPaths)

        val parentSig = WorkspaceSidebarTree.sidebarSignature("parent.md", notes["parent.md"])
        assertTrue("parent/hidden-leaf.md" in parentSig.checklistLinkedTargets)
        assertTrue("parent/visible-leaf.md" in parentSig.checklistLinkedTargets)
    }

    @Test
    fun `workspace index, filter metadata, and contacts handle single-quoted and block YAML and Unicode whitespace hashtags`() {
        val notes = mapOf(
            "single-quote.md" to """
                ---
                short-description: 'Calm & quiet'
                pinned: true
                ---
                # Single Quoted
                Note with${'\u00A0'}#nbsp-tag and${'\u2009'}#thin-tag and${'\u3000'}#ideographic-tag
            """.trimIndent(),
            "block-scalar.md" to """
                ---
                description: |-
                  First **line**.
                  Second line.
                ---
                # Block Description
                Plain body #visible
            """.trimIndent(),
            "contacts/elena.md" to """
                ---
                type: 'contact'
                phone: "555-0199"
                ---
                # Elena

                Call${'\u00A0'}#electrician and${'\u2009'}#athens and${'\u3000'}#emergency
            """.trimIndent(),
        )

        val index = WorkspaceIndex.build(
            paths = notes.keys.toList(),
            textForPath = { notes[it].orEmpty() },
            zoneId = ZoneOffset.UTC,
        )

        val single = index.entry("single-quote.md")!!
        assertEquals("Calm & quiet", single.shortDescription)
        assertTrue(single.isPinned)
        assertEquals(listOf("nbsp-tag", "thin-tag", "ideographic-tag"), single.tags)

        val block = index.entry("block-scalar.md")!!
        assertEquals("First **line**.\nSecond line.", block.description)

        val contactEntry = index.entry("contacts/elena.md")!!
        assertTrue(contactEntry.isContact)
        assertEquals(listOf("electrician", "athens", "emergency"), contactEntry.tags)

        val contactRecord = ContactRecordMapper.fromNoteDocument("contacts/elena.md", notes["contacts/elena.md"]!!)!!
        assertEquals(listOf("electrician", "athens", "emergency"), contactRecord.tags)

        val view = SavedView(
            id = "thin-space-tag",
            title = "Thin Tag",
            viewAs = SavedViewPresentation.NOTES,
            filter = FilterGroup(
                id = "g",
                children = listOf(
                    FilterNode.Rule(
                        FilterRule(
                            id = "r",
                            field = FilterField.Tags,
                            op = FilterOperator.IN_LIST,
                            value = FilterValue.StringList(listOf("thin-tag")),
                        )
                    )
                ),
            ),
        )
        val eval = SavedViewEvaluator.evaluate(
            view = view,
            context = SavedViewEvaluator.Context(
                index = index,
                textForPath = { notes[it].orEmpty() },
                currentMemberId = null,
                zoneId = ZoneOffset.UTC,
            ),
        )
        assertEquals(listOf("single-quote.md"), eval.entries.map { it.path })
    }

    @Test
    fun `DomainPlainSummary plainLine does not double backslashes in inline link labels`() {
        assertEquals("[draft]", DomainPlainSummary.plainLine("[\\[draft\\]](https://example.com)"))
        assertEquals("a\\b", DomainPlainSummary.plainLine("[a\\\\b](https://example.com)"))
        assertEquals("plain [x] label", DomainPlainSummary.plainLine("See [plain \\[x\\] label](https://example.com)").removePrefix("See "))
    }

    @Test
    fun `NoteDocument and WorkspaceIndex honor explicit zoneId, offsets without colon, default timezone, single-quoted due rejection, and Unicode key trimming`() {
        // 1. Offset without colon (+0200, -0530) in created_at
        assertEquals(
            Instant.parse("2026-12-10T12:30:00Z"),
            NoteDocument.parseCreatedAt("2026-12-10T14:30:00+0200"),
        )
        assertEquals(
            Instant.parse("2026-12-10T20:00:00.456Z"),
            NoteDocument.parseCreatedAt("2026-12-10T14:30:00.456-0530"),
        )

        // 2. Date-only ISO strings align with ZoneId.systemDefault() (matching iOS Calendar.current)
        val previousTz = TimeZone.getDefault()
        try {
            TimeZone.setDefault(TimeZone.getTimeZone("Europe/Athens"))
            assertEquals(Instant.parse("2026-12-04T22:00:00Z"), NoteDocument.parseCreatedAt("2026-12-05"))
        } finally {
            TimeZone.setDefault(previousTz)
        }

        // 3. WorkspaceIndex.build honors explicit zoneId (and PageCache rebuilds on zoneId change)
        //    and takes createdAt from Loro createdAtMsForPath rather than YAML frontmatter.
        val cache = WorkspaceIndex.PageCache()
        val notes = mapOf("old.md" to "---\ncreated_at: 2026-12-05\ndate-range: 2026-12-05 to 2026-12-06\n---\n# Old Note\n")
        val loroCreatedAtMs = Instant.parse("2026-12-01T10:00:00Z").toEpochMilli()
        val athensIndex = cache.build(
            paths = listOf("old.md"),
            textForPath = { notes[it].orEmpty() },
            modifiedAtMsForPath = { 0L },
            createdAtMsForPath = { loroCreatedAtMs },
            zoneId = ZoneId.of("Europe/Athens"),
        )
        val nyIndex = cache.build(
            paths = listOf("old.md"),
            textForPath = { notes[it].orEmpty() },
            modifiedAtMsForPath = { 0L },
            createdAtMsForPath = { 0L },
            zoneId = ZoneId.of("America/New_York"),
        )
        assertEquals(Instant.ofEpochMilli(loroCreatedAtMs), athensIndex.entry("old.md")?.createdAt)
        assertNull(nyIndex.entry("old.md")?.createdAt)
        assertEquals(Instant.parse("2026-12-04T22:00:00Z").toEpochMilli(), athensIndex.entry("old.md")?.dateRangeStartMs)
        assertEquals(Instant.parse("2026-12-05T05:00:00Z").toEpochMilli(), nyIndex.entry("old.md")?.dateRangeStartMs)

        // 4. Reject single-quoted due: '2026-12-10' (matching Swift NoteDocument)
        val singleQuotedDue = NoteDocument("---\ndue: '2026-12-10'\n---\n# Task\n")
        assertNull(singleQuotedDue.dueDateString)
        assertNull(singleQuotedDue.dueDate)
        assertFalse(singleQuotedDue.hasUnsupportedProperties)
        val editErr = runCatching { singleQuotedDue.settingDueDate("2026-12-15") }.exceptionOrNull() as? NoteDocument.EditException
        assertEquals(NoteDocument.EditError.UNSUPPORTED_PROPERTY, editErr?.error)

        // 5. Trim Unicode whitespace including \u00A0 in NoteDocument.normalizedKey
        assertEquals("status", NoteDocument.normalizedKey("\u00A0\u2009Status\u3000\uFEFF"))
        val dupDoc = NoteDocument("---\n\"Status\": \"Open\"\n---\nBody")
        val dupErr = runCatching { dupDoc.settingProperty("\u00A0status\u00A0", "Closed") }.exceptionOrNull() as? NoteDocument.EditException
        assertEquals(NoteDocument.EditError.DUPLICATE_KEY, dupErr?.error)
        val blankErr = runCatching { dupDoc.settingProperty(" \u00A0 ", "x") }.exceptionOrNull() as? NoteDocument.EditException
        assertEquals(NoteDocument.EditError.INVALID_KEY, blankErr?.error)
        // Confirm U+0085 and U+200B remain untrimmed, matching Swift CharacterSet subtraction
        assertEquals("\u0085key\u200b", NoteDocument.normalizedKey("\u0085Key\u200B"))
    }

    @Test
    fun `layered settings decodes explicit null SavedView fields, rejects flat todoLayout, and SavedViewEvaluator treats empty hashtag query as no match`() {
        val rawNodeJson = """
            {
              "saved_views": {
                "with-nulls": {
                  "id": "with-nulls",
                  "title": "Explicit Nulls",
                  "icon": null,
                  "scope": null,
                  "isPinned": null,
                  "filter": null,
                  "sort": null,
                  "viewAs": null,
                  "notesLayout": null,
                  "todoLayout": null,
                  "calendarLayout": null,
                  "showMatchingCount": null,
                  "showUnreadIndicator": null,
                  "order": null
                },
                "bad-flat": {
                  "id": "bad-flat",
                  "title": "Unsupported Flat",
                  "todoLayout": "flat"
                }
              }
            }
        """.trimIndent()

        val node = SettingsNode.fromJson(rawNodeJson)!!
        val views = node.savedViewsMap!!
        assertEquals(setOf("with-nulls"), views.keys)
        val decoded = views["with-nulls"]!!
        assertEquals("Explicit Nulls", decoded.title)
        assertNull(decoded.icon)
        assertEquals(SavedViewPresentation.NOTES, decoded.viewAs)

        // SavedViewEvaluator query "#" must return empty results
        val notes = mapOf(
            "a.md" to "# Tagged Note\n- [ ] Task #urgent\n",
            "b.md" to "# Untagged Note\nPlain text.\n",
        )
        val index = WorkspaceIndex.build(
            paths = notes.keys.toList(),
            textForPath = { notes[it].orEmpty() },
            zoneId = ZoneOffset.UTC,
        )
        val hashQueryView = SavedView(
            id = "hash-only",
            title = "Hash Only",
            viewAs = SavedViewPresentation.NOTES,
            filter = FilterGroup(
                id = "g",
                children = listOf(
                    FilterNode.Rule(
                        FilterRule(
                            id = "r",
                            field = FilterField.Text,
                            op = FilterOperator.CONTAINS,
                            value = FilterValue.Str("#"),
                        )
                    )
                ),
            ),
        )
        val res = SavedViewEvaluator.evaluate(
            view = hashQueryView,
            context = SavedViewEvaluator.Context(
                index = index,
                textForPath = { notes[it].orEmpty() },
                currentMemberId = null,
                zoneId = ZoneOffset.UTC,
            ),
        )
        assertTrue("Query '#' should match nothing", res.entries.isEmpty())
    }

    @Test
    fun `Collator sorting places Eclair and eclair with E before item and Zoo and sorts numbers naturally`() {
        val prevLocale = Locale.getDefault()
        try {
            Locale.setDefault(Locale.US)
            val notes = mapOf(
                "z.md" to "---\npinned: true\ntype: contact\n---\n# Zoo\n",
                "i.md" to "---\npinned: true\ntype: contact\n---\n# item\n",
                "e-cap.md" to "---\npinned: true\ntype: contact\n---\n# Éclair\n",
                "e-low.md" to "---\npinned: true\ntype: contact\n---\n# éclair\n",
                "num-10.md" to "---\npinned: true\n---\n# Item 10\n",
                "num-2.md" to "---\npinned: true\n---\n# Item 2\n",
                "a.md" to "---\npinned: true\ntype: contact\n---\n# apple\n",
            )
            val index = WorkspaceIndex.build(
                paths = notes.keys.toList(),
                textForPath = { notes[it].orEmpty() },
                zoneId = ZoneOffset.UTC,
            )

            // Pinned items use standard numeric-aware Collator
            assertEquals(
                listOf("apple", "éclair", "Éclair", "item", "Item 2", "Item 10", "Zoo"),
                index.pinnedItems.map { it.title },
            )

            // Contacts use case-insensitive Collator (Éclair/éclair before item/Zoo)
            val contactTitles = index.contacts.map { it.title }
            assertEquals("apple", contactTitles.first())
            assertTrue(contactTitles.indexOf("item") > contactTitles.indexOf("Éclair"))
            assertTrue(contactTitles.indexOf("Zoo") > contactTitles.indexOf("item"))

            // Sidebar tree uses standard numeric-aware Collator
            val treeTitles = WorkspaceSidebarTree.build(index.entries).map { it.title }
            assertEquals(listOf("Item 2", "Item 10"), treeTitles)

            // HouseholdRoster choices use standard Collator
            val roster = HouseholdRoster(
                currentMemberId = null,
                members = listOf(
                    HouseholdMember("11111111-1111-4111-8111-111111111111", "Zoo", null, true),
                    HouseholdMember("22222222-2222-4222-8222-222222222222", "éclair", null, true),
                    HouseholdMember("33333333-3333-4333-8333-333333333333", "item", null, true),
                    HouseholdMember("44444444-4444-4444-8444-444444444444", "Éclair", null, true),
                ),
            )
            assertEquals(
                listOf("éclair", "Éclair", "item", "Zoo"),
                roster.choices.map { it.name },
            )

            // SavedViewEvaluator title sort uses case-insensitive Collator
            val titleSorted = SavedViewEvaluator.sortEntries(
                entries = index.entries,
                sort = SavedViewSort(SavedViewSortField.TITLE, SavedViewSortDirection.ASCENDING),
            ).map { it.title }
            assertTrue(titleSorted.indexOf("Éclair") < titleSorted.indexOf("item"))
            assertTrue(titleSorted.indexOf("item") < titleSorted.indexOf("Zoo"))
        } finally {
            Locale.setDefault(prevLocale)
        }
    }

    @Test
    fun `CalendarDateGrid periodTitle formats week and agenda with day numbers matching iOS`() {
        assertEquals("Dec 13 – 19, 2026", CalendarDateGrid.periodTitle(LocalDate.of(2026, 12, 16), CalendarViewLayout.WEEK))
        assertEquals("Nov 29 – Dec 5, 2026", CalendarDateGrid.periodTitle(LocalDate.of(2026, 12, 1), CalendarViewLayout.WEEK))
        assertEquals("Dec 27, 2026 – Jan 2, 2027", CalendarDateGrid.periodTitle(LocalDate.of(2026, 12, 30), CalendarViewLayout.WEEK))
        assertEquals("Wednesday, Dec 16, 2026", CalendarDateGrid.periodTitle(LocalDate.of(2026, 12, 16), CalendarViewLayout.AGENDA))
        assertEquals("December 2026", CalendarDateGrid.periodTitle(LocalDate.of(2026, 12, 16), CalendarViewLayout.MONTH))
    }

    @Test
    fun `WorkspacePath slugify truncates by Unicode codepoints without splitting surrogate pairs and SmartURLPaste rejects surrogate HTML entities`() {
        // U+10437 DESERET SMALL LETTER YEE: isLetterOrDigit == true, takes 2 UTF-16 chars per codepoint
        val deseret = "\uD801\uDC37"
        val slug70 = WorkspacePath.slugify(deseret.repeat(70))
        assertEquals(64, slug70.codePointCount(0, slug70.length))
        assertEquals(128, slug70.length)
        assertTrue(slug70.indices.none { Character.isHighSurrogate(slug70[it]) && (it + 1 >= slug70.length || !Character.isLowSurrogate(slug70[it + 1])) })

        val mixedBoundary = WorkspacePath.slugify("a".repeat(63) + deseret + "z")
        assertEquals("a".repeat(63) + deseret, mixedBoundary)
        assertEquals(64, mixedBoundary.codePointCount(0, mixedBoundary.length))

        val htmlWithSurrogates = "<title>Before &#xD800; &#55296; &#xDFFF; After &#x2605;</title>"
        assertEquals(
            "Before &#xD800; &#55296; &#xDFFF; After ★",
            SmartURLPaste.extractHtmlTitle(htmlWithSurrogates),
        )
    }

    @Test
    fun `AgentAuthSigning preserves trailing question mark and AgentModels tolerates unknown enums and null arrays`() {
        val groupId = "11111111-2222-3333-4444-555555555555"
        assertEquals(
            "/v1/groups/$groupId/sessions?",
            AgentAuthSigning.canonicalRoutePathAndQuery("/v1/groups/$groupId/sessions?"),
        )
        assertEquals(
            "/v1/groups/$groupId/sessions?",
            AgentAuthSigning.canonicalRoutePathAndQuery(
                "https://notes.f7z.io/agent/v1/groups/$groupId/sessions?#frag",
                baseUrl = "https://notes.f7z.io/agent",
            ),
        )
        val payload = String(
            AgentAuthSigning.canonicalPayload(
                method = "GET",
                pathAndQuery = "/v1/groups/$groupId/sessions?",
                groupId = groupId,
                timestampSeconds = 1765280000L,
            ),
            Charsets.UTF_8,
        )
        assertTrue(payload.contains("\n/v1/groups/$groupId/sessions?\n"))

        val strictJson = Json { ignoreUnknownKeys = true }
        val sessionJson = """
            {
              "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
              "group_id": "$groupId",
              "title": "Test Session",
              "status": "unknown_future_status",
              "last_message_preview": null,
              "source_channels": null,
              "created_at_ms": 1765280000000,
              "updated_at_ms": 1765280001000
            }
        """.trimIndent()
        val session = strictJson.decodeFromString<AgentSessionSummary>(sessionJson)
        assertEquals(AgentSessionStatus.IDLE, session.status)
        assertEquals(emptyList<String>(), session.sourceChannels)

        val transcriptJson = """
            {
              "id": "item-1",
              "turn_id": "turn-1",
              "role": "assistant",
              "text": "Done",
              "activities": null,
              "edited_paths": null,
              "status": "unknown_turn_status",
              "timestamp_ms": null
            }
        """.trimIndent()
        val transcript = strictJson.decodeFromString<AgentTranscriptItem>(transcriptJson)
        assertEquals(AgentTurnStatus.COMPLETED, transcript.status)
        assertEquals(emptyList<AgentActivityItem>(), transcript.activities)
        assertEquals(emptyList<String>(), transcript.editedPaths)
        assertTrue(transcript.timestampMs > 0L)

        val activityJson = """{"id":"a1","kind":"futureTool","label":"Working","state":"futureState"}"""
        val activity = strictJson.decodeFromString<AgentActivityItem>(activityJson)
        assertEquals(AgentActivityItem.Kind.TOOL, activity.kind)
        assertEquals(AgentActivityItem.State.RUNNING, activity.state)
    }
}

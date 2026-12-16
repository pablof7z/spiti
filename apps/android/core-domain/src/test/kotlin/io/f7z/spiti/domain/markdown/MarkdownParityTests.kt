package io.f7z.spiti.domain.markdown

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId

class MarkdownParityTests {
    @Test
    fun focusedProseRetainsItsRangeUntilNewSyntaxBecomesAWidget() {
        val note = "# H\n\nProse 🧺\n\n- [ ] Existing\n\n![Photo](assets/photo.jpg)\n"
        val original = SegmentedDocumentCodec.parse(note)
        val active = EditableProse(original.segments.first().id, original.segmentRanges.first())
        val typed = "- [ ] New 🧺"
        val (draft, focus) = active.replacing(note, typed)
        val whileTyping = SegmentedDocumentCodec.parse(draft, original.segments, focus)

        assertEquals(typed, (whileTyping.segments[0] as ProseSegment).markdown)
        assertEquals(active.id, whileTyping.segments[0].id)
        assertEquals(original.segments[1].id, whileTyping.segments[1].id)
        assertEquals(original.segments[2].id, whileTyping.segments[2].id)
        assertEquals("![Photo](assets/photo.jpg)", whileTyping.segmentRanges[2].substring(draft))

        val finished = SegmentedDocumentCodec.parse(draft, whileTyping.segments)
        assertEquals(
            listOf("New 🧺", "Existing"),
            finished.segments.filterIsInstance<ChecklistSegment>().flatMap { segment -> segment.items.map { it.title } },
        )
        assertEquals(note.replace("Prose 🧺", typed), draft)
    }

    @Test
    fun emptyDraftHasAProseFieldBeforeAnyMarkdownExists() {
        val note = "# New note\n\n"
        val focus = EditableProse("empty", Utf16Range.ofLength(note.length, 0))

        val empty = SegmentedDocumentCodec.parse(note, editableProse = focus)
        assertEquals(ProseSegment("empty", ""), empty.segments.single())

        val (draft, next) = focus.replacing(note, "# Text being typed")
        val edited = SegmentedDocumentCodec.parse(draft, empty.segments, next)
        assertEquals("New note", edited.title)
        assertEquals(ProseSegment("empty", "# Text being typed"), edited.segments.single())
    }

    @Test
    fun zeroLengthProseBeforeAWidgetKeepsTheWidgetMounted() {
        val note = "# Plan\r\n\r\n- [ ] Keep this\r\n"
        val widgetStart = note.indexOf("- [ ]")
        val focus = EditableProse("gap", Utf16Range.ofLength(widgetStart, 0))
        val document = SegmentedDocumentCodec.parse(note, editableProse = focus)
        assertEquals(ProseSegment("gap", ""), document.segments.first())
        assertEquals("Keep this", (document.segments.last() as ChecklistSegment).items.single().title)
        assertEquals("- [ ] Keep this\r", document.segmentRanges.last().substring(note))
        val checklist = document.segments.last() as ChecklistSegment
        val edited = SegmentedDocumentCodec.updateChecklistItemTitle(note, document, checklist.items.single().id, "Changed")
        assertEquals(note.replace("Keep this", "Changed"), edited)
        assertEquals("linked.md", SegmentedDocumentCodec.parseChecklistLine("- [ ] [[linked.md]]\r")?.linkTarget)
    }

    @Test
    fun tableCellUpdatesRetainEscapesAlignmentAndOtherLines() {
        val raw = "| Name | Meaning |\r\n| :--- | ---: |\r\n| A \\| B | one |"
        val table = requireNotNull(MarkdownTable.parse(raw))
        assertEquals("A | B", table.cell(0, 0))
        assertEquals(MarkdownTableAlignment.END, table.alignment(1))

        val changed = table.replacingCell(0, 1, "two | three")
        assertEquals(raw.replace("one", "two \\| three"), changed)
        assertEquals("two | three", requireNotNull(MarkdownTable.parse(changed)).cell(0, 1))

        val expanded = requireNotNull(MarkdownTable.parse(table.insertingColumn(0)))
        assertEquals(3, expanded.columnCount)
        assertEquals("one", expanded.cell(0, 2))
        assertEquals(MarkdownTableAlignment.END, expanded.alignment(2))
        assertEquals(2, requireNotNull(MarkdownTable.parse(table.insertingRow(0))).rowCount)
    }

    @Test
    fun fencedCodeAutoClosesAndKeepsCaretForLanguageAndIndentation() {
        val opener = "``"
        val openEdit = requireNotNull(CodeFenceInput.typed(opener, Utf16Range.ofLength(2, 0), '`'))
        assertEquals("```\n```", openEdit.applyTo(opener))
        assertEquals(Utf16Range.ofLength(3, 0), openEdit.selection)

        val source = "```kotlin\n    if (ok) {}\n```"
        val offset = source.indexOf('}')
        val newline = requireNotNull(CodeFenceInput.typed(source, Utf16Range.ofLength(offset, 0), '\n'))
        assertEquals("```kotlin\n    if (ok) {\n        \n    }\n```", newline.applyTo(source))
        val inside = source.indexOf("if")
        val tab = requireNotNull(CodeFenceInput.tab(source, Utf16Range.ofLength(inside, 0), outdent = false))
        assertTrue(tab.applyTo(source).contains("        if (ok)"))
        assertNull(CodeFenceInput.tab(source, Utf16Range.ofLength(source.length, 0), outdent = false))
    }

    @Test
    fun cardsResolveWikiNamesAndCycleTheSharedPalette() {
        val code = """
            colors: [hsl(0 100% 50%), rgba(0, 0, 255, 0.5)]
            - [[projects/spiti/README|Spiti+]]
            - [[projects/pod0/README]] — Podcast player
            - [Plan [Q4]](plans/plan.md)
        """.trimIndent()
        val cards = requireNotNull(MarkdownCards.parse(code))
        assertEquals(3, cards.items.size)
        assertEquals("Spiti+", cards.items[0].label)
        assertEquals("projects/pod0/README", cards.items[1].target)
        assertEquals("Podcast player", cards.items[1].subtitle)
        assertEquals("Plan [Q4]", cards.items[2].label)
        assertEquals(MarkdownCardColor(1f, 0f, 0f), cards.colorAt(0))
        assertEquals(MarkdownCardColor(0f, 0f, 1f, 0.5f), cards.colorAt(1))
        assertEquals(cards.colorAt(0), cards.colorAt(2))
        assertNull(MarkdownCardColor.parse("rgb(300 0 0)"))
    }

    @Test
    fun editingACardKeepsPaletteAndUnknownSourceLines() {
        val raw = "colors: [teal, purple]\r\n- [[plans.md|Plans]]\r\nFuture option: keep\r\n- [Site](https://example.com)"
        val cards = requireNotNull(MarkdownCards.parse(raw))
        val changed = cards.items.toMutableList().apply { set(0, first().copy(label = "Project plans")) }
        assertEquals(raw.replace("|Plans", "|Project plans"), cards.replacingItems(raw, changed))
        assertEquals(
            raw.replace("- [[plans.md|Plans]]\r\n", ""),
            cards.replacingItems(raw, changed.drop(1)),
        )
    }

    @Test
    fun codeTabPreservesSelectedTextAndDownEscapesTheTrailingFence() {
        val source = "```text\nalpha\nbeta\n```"
        val selection = Utf16Range(source.indexOf("alpha"), source.indexOf("beta") + 4)
        val indent = requireNotNull(CodeFenceInput.tab(source, selection, outdent = false))
        val indented = "```text\n    alpha\n    beta\n```"
        assertEquals(indented, indent.applyTo(source))
        val undoIndent = requireNotNull(CodeFenceInput.tab(indented, indent.selection, outdent = true))
        assertEquals(source, undoIndent.applyTo(indented))
        val exit = requireNotNull(CodeFenceInput.exitBottom(source, Utf16Range.ofLength(source.length, 0)))
        assertEquals(source + "\n", exit.applyTo(source))
    }

    @Test
    fun editableEmphasisPreservesUtf16OffsetsWhenSyntaxIsHidden() {
        val source = "Before **milk 🥛** after"
        val projection = MarkdownEditingProjection.build(source, Utf16Range.ofLength(0, 0))
        assertEquals("Before milk 🥛 after", projection.text)
        val milkSource = source.indexOf("milk")
        val milkDisplay = projection.text.indexOf("milk")
        assertEquals(milkDisplay, projection.sourceToDisplay(milkSource))
        assertEquals(milkSource, projection.displayToSource(milkDisplay))
        assertEquals(source.length, projection.displayToSource(projection.text.length))

        val focused = MarkdownEditingProjection.build(source, Utf16Range.ofLength(milkSource, 0))
        assertEquals(source, focused.text)
        assertEquals(milkSource, focused.sourceToDisplay(milkSource))
    }

    private val json = Json { ignoreUnknownKeys = true }

    private fun fixturesRoot(): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").canonicalFile
        repeat(8) {
            val current = dir ?: return@repeat
            val candidate = File(current, "tests/fixtures")
            if (candidate.isDirectory) return candidate
            dir = current.parentFile
        }
        fail("Could not locate tests/fixtures from ${System.getProperty("user.dir")}")
        error("unreachable")
    }

    private inline fun <reified T> loadFixture(relativePath: String): T {
        val file = File(fixturesRoot(), relativePath)
        assertTrue("Missing golden fixture: ${file.absolutePath}", file.isFile)
        return json.decodeFromString(file.readText(Charsets.UTF_8))
    }

    // --- Frontmatter Golden Fixtures ---

    @Serializable
    private data class YamlRoundtripFixture(
        val roundTripEdits: List<RoundTripEditCase>,
        val validationErrors: List<ValidationErrorCase>,
        val opaqueHeaders: List<String>,
        val emojiValidation: List<EmojiValidationCase>,
        val linkedDescriptions: List<LinkedDescriptionCase>,
    )

    @Serializable
    private data class RoundTripEditCase(
        val name: String,
        val input: String,
        val setPinned: Boolean? = null,
        val setIcon: String? = null,
        val removeKey: String? = null,
        val replaceBody: String? = null,
        val setKey: String? = null,
        val setValue: String? = null,
        val renameFromKey: String? = null,
        val renameToKey: String? = null,
        val renameToValue: String? = null,
        val expectedBody: String? = null,
        val expectedOutput: String? = null,
        val expectedReplacedOutput: String? = null,
        val expectedDueDate: String? = null,
        val expectedIcon: String? = null,
        val expectedPinned: Boolean? = null,
        val expectedHasUnsupported: Boolean? = null,
        val expectedCustomPropertyCount: Int? = null,
        val expectedRenamedKey: String? = null,
        val expectedRenamedValue: String? = null,
        val expectedIsContact: Boolean? = null,
        val expectedNoteType: String? = null,
    )

    @Serializable
    private data class ValidationErrorCase(
        val name: String,
        val input: String,
        val action: String,
        val key: String? = null,
        val value: String? = null,
        val expectedError: String,
    )

    @Serializable
    private data class EmojiValidationCase(
        val value: String,
        val expectedValid: Boolean,
    )

    @Serializable
    private data class LinkedDescriptionCase(
        val name: String,
        val input: String,
        val expectedShort: String? = null,
        val expectedLong: String? = null,
    )

    @Test
    fun `frontmatter yaml roundtrip and validation fixtures match iOS parity`() {
        val fixture = loadFixture<YamlRoundtripFixture>("frontmatter/yaml-roundtrip.json")

        for (case in fixture.roundTripEdits) {
            var current = case.input
            if (case.setPinned != null) {
                current = NoteDocument(current).settingPinned(case.setPinned)
            }
            if (case.setIcon != null) {
                current = NoteDocument(current).settingIcon(case.setIcon)
            }
            if (case.removeKey != null) {
                current = NoteDocument(current).removingProperty(case.removeKey)
            }
            if (case.setKey != null && case.setValue != null) {
                current = NoteDocument(current).settingProperty(
                    key = case.setKey,
                    value = case.setValue,
                    renaming = case.renameFromKey,
                )
                if (case.renameToKey != null && case.renameToValue != null) {
                    val intermediate = NoteDocument(current)
                    assertEquals(
                        case.name,
                        listOf(FrontmatterProperty(case.setKey, case.setValue)),
                        intermediate.customProperties,
                    )
                    current = intermediate.settingProperty(
                        key = case.renameToKey,
                        value = case.renameToValue,
                        renaming = case.setKey,
                    )
                }
            }
            if (case.replaceBody != null) {
                val replaced = NoteDocument(current).replacingBody(case.replaceBody)
                assertEquals(case.name, case.expectedReplacedOutput, replaced)
            }

            val doc = NoteDocument(current)
            case.expectedBody?.let { assertEquals(case.name, it, doc.body) }
            case.expectedOutput?.let { assertEquals(case.name, it, current) }
            case.expectedDueDate?.let { assertEquals(case.name, it, doc.dueDateString) }
            case.expectedIcon?.let { assertEquals(case.name, it, doc.icon) }
            case.expectedPinned?.let { assertEquals(case.name, it, doc.isPinned) }
            case.expectedHasUnsupported?.let { assertEquals(case.name, it, doc.hasUnsupportedProperties) }
            case.expectedCustomPropertyCount?.let { assertEquals(case.name, it, doc.customProperties.size) }
            case.expectedRenamedKey?.let { expectedKey ->
                assertEquals(
                    case.name,
                    listOf(FrontmatterProperty(expectedKey, case.expectedRenamedValue ?: "")),
                    doc.customProperties,
                )
            }
            case.expectedIsContact?.let { assertEquals(case.name, it, doc.isContact) }
            case.expectedNoteType?.let { assertEquals(case.name, it, doc.noteType) }
        }

        for (case in fixture.validationErrors) {
            val doc = NoteDocument(case.input)
            val err = try {
                when (case.action) {
                    "set" -> doc.settingProperty(case.key!!, case.value!!)
                    "remove" -> doc.removingProperty(case.key!!)
                    "setIcon" -> doc.settingIcon(case.value)
                    else -> fail("Unknown action ${case.action}")
                }
                null
            } catch (e: NoteDocument.EditException) {
                e.error
            }
            assertNotNull("${case.name}: expected EditException", err)
            assertEquals(case.name, NoteDocument.EditError.valueOf(case.expectedError), err)
        }

        for (opaque in fixture.opaqueHeaders) {
            val doc = NoteDocument(opaque)
            assertFalse("Expected opaque header to disallow editing: $opaque", doc.canEditProperties)
            assertEquals(opaque, doc.body)
            assertEquals(0, doc.bodyOffset)
            val err = try {
                doc.settingProperty("Location", "Athens")
                null
            } catch (e: NoteDocument.EditException) {
                e.error
            }
            assertEquals(NoteDocument.EditError.UNAVAILABLE, err)
        }

        for (emoji in fixture.emojiValidation) {
            assertEquals("Emoji check for '${emoji.value}'", emoji.expectedValid, NoteDocument.isEmoji(emoji.value))
        }

        for (desc in fixture.linkedDescriptions) {
            val parsed = NoteDocument(desc.input).linkedDescriptions
            assertEquals(desc.name, desc.expectedShort, parsed.short)
            assertEquals(desc.name, desc.expectedLong, parsed.long)
        }
    }

    @Serializable
    private data class DatesAndRangesFixture(
        val dueDateCases: List<DueDateCase>,
        val calendarDateCases: List<CalendarDateCase>,
        val dateRangeCases: List<DateRangeCase>,
        val createdAtCases: List<CreatedAtCase>,
    )

    @Serializable
    private data class DueDateCase(
        val name: String,
        val input: String,
        val expectedDueDateString: String? = null,
        val expectedHasUnsupported: Boolean,
    )

    @Serializable
    private data class CalendarDateCase(
        val name: String,
        val input: String,
        val expectedCalendarDateString: String? = null,
    )

    @Serializable
    private data class DateRangeCase(
        val name: String,
        val raw: String,
        val expectedValid: Boolean,
        val expectedHasTime: Boolean? = null,
        val expectedStartDate: String? = null,
        val expectedStartTime: String? = null,
        val expectedEndDate: String? = null,
        val expectedEndTime: String? = null,
        val expectedFormattedYaml: String? = null,
    )

    @Serializable
    private data class CreatedAtCase(
        val name: String,
        val input: String,
        val zoneId: String? = null,
        val expectedIsoInstant: String,
    )

    @Test
    fun `frontmatter dates and WorkspaceDateRange fixtures match iOS parity`() {
        val fixture = loadFixture<DatesAndRangesFixture>("frontmatter/dates-and-ranges.json")

        for (case in fixture.dueDateCases) {
            val doc = NoteDocument(case.input)
            assertEquals(case.name, case.expectedDueDateString, doc.dueDateString)
            assertEquals(case.name, case.expectedHasUnsupported, doc.hasUnsupportedProperties)
            if (case.expectedDueDateString != null) {
                assertNotNull(case.name, doc.dueDate)
            } else {
                assertNull(case.name, doc.dueDate)
            }
        }

        for (case in fixture.calendarDateCases) {
            val doc = NoteDocument(case.input)
            assertEquals(case.name, case.expectedCalendarDateString, doc.calendarDateString)
            if (case.expectedCalendarDateString != null) {
                assertEquals(case.name, LocalDate.parse(case.expectedCalendarDateString), doc.calendarDate)
            }
        }

        for (case in fixture.dateRangeCases) {
            val parsed = WorkspaceDateRange.parse(case.raw)
            if (!case.expectedValid) {
                assertNull(case.name, parsed)
                continue
            }
            assertNotNull(case.name, parsed)
            val range = parsed!!
            assertEquals(case.name, case.expectedHasTime, range.hasTime)
            assertEquals(case.name, LocalDate.parse(case.expectedStartDate!!), range.startDate)
            assertEquals(case.name, case.expectedStartTime?.let { LocalTime.parse(it) }, range.startTime)
            assertEquals(case.name, case.expectedEndDate?.let { LocalDate.parse(it) }, range.endDate)
            assertEquals(case.name, case.expectedEndTime?.let { LocalTime.parse(it) }, range.endTime)
            assertEquals(case.name, case.expectedFormattedYaml, range.formattedYaml())
        }

        for (case in fixture.createdAtCases) {
            val doc = NoteDocument(case.input)
            val zone = case.zoneId?.let { ZoneId.of(it) } ?: ZoneId.systemDefault()
            assertEquals(case.name, Instant.parse(case.expectedIsoInstant), doc.createdAt(zone))
        }
    }

    @Serializable
    private data class RosterMemberDto(
        val id: String,
        val name: String,
        val detail: String? = null,
        val active: Boolean = true,
    )

    @Serializable
    private data class RosterDto(
        val currentMemberId: String? = null,
        val members: List<RosterMemberDto>,
    ) {
        fun toLookup(overrideCurrentId: String? = currentMemberId): RosterLookup = RosterLookup(
            currentMemberId = overrideCurrentId,
            members = members.map { RosterMember(it.id, it.name, it.detail, it.active) },
        )
    }

    @Serializable
    private data class LockAndRosterFixture(
        val roster: RosterDto,
        val referenceFormattingCases: List<RefFormatCase>,
        val lockCases: List<LockCase>,
        val unlockAuthCases: List<UnlockAuthCase>,
    )

    @Serializable
    private data class RefFormatCase(
        val memberId: String,
        val expectedReference: String,
    )

    @Serializable
    private data class LockCase(
        val name: String,
        val initialSource: String,
        val lock: Boolean,
        val by: String? = null,
        val expectedOutput: String,
        val expectedLocked: Boolean,
        val expectedLockedBy: String? = null,
        val expectedHasUnsupported: Boolean,
    )

    @Serializable
    private data class UnlockAuthCase(
        val name: String,
        val source: String,
        val currentMemberId: String? = null,
        val displayName: String? = null,
        val expectedCanUnlock: Boolean,
    )

    @Test
    fun `lock, locked_by, and household-member roster fixtures match iOS parity`() {
        val fixture = loadFixture<LockAndRosterFixture>("frontmatter/lock-and-roster.json")
        val roster = fixture.roster.toLookup()

        for (case in fixture.referenceFormattingCases) {
            val member = roster.memberById(case.memberId)!!
            val formatted = member.reference(roster)
            assertEquals(case.expectedReference, formatted)
            assertEquals(case.memberId.lowercase(), MemberReference.id(formatted))
        }

        for (case in fixture.lockCases) {
            val updated = NoteDocument(case.initialSource).settingLocked(case.lock, by = case.by)
            assertEquals(case.name, case.expectedOutput, updated)
            val doc = NoteDocument(updated)
            assertEquals(case.name, case.expectedLocked, doc.isLocked)
            assertEquals(case.name, case.expectedLockedBy, doc.lockedBy)
            assertEquals(case.name, case.expectedHasUnsupported, doc.hasUnsupportedProperties)
        }

        for (case in fixture.unlockAuthCases) {
            val doc = NoteDocument(case.source)
            val caseRoster = if (case.currentMemberId != null) {
                fixture.roster.toLookup(overrideCurrentId = case.currentMemberId)
            } else {
                null
            }
            assertEquals(case.name, case.expectedCanUnlock, doc.canBeUnlocked(caseRoster, case.displayName))
        }
    }

    @Serializable
    private data class InlinePromotionFixture(
        val roster: RosterDto,
        val cases: List<InlinePromotionCase>,
    )

    @Serializable
    private data class InlinePromotionCase(
        val name: String,
        val initialSource: String,
        val previousBody: String,
        val newBody: String,
        val isContact: Boolean,
        val preferDayFirst: Boolean,
        val expectedPromotedKey: String? = null,
        val expectedBody: String? = null,
        val expectedPropertyKey: String? = null,
        val expectedPropertyValue: String? = null,
        val expectedDueDateString: String? = null,
        val expectedAssignedTo: String? = null,
    )

    @Test
    fun `inline key-value promotion fixtures match iOS parity`() {
        val fixture = loadFixture<InlinePromotionFixture>("frontmatter/inline-promotion.json")
        val roster = fixture.roster.toLookup()

        for (case in fixture.cases) {
            val result = NoteDocument(case.initialSource).promotingLeadingInlineProperty(
                newBody = case.newBody,
                previousBody = case.previousBody,
                isContact = case.isContact,
                roster = roster,
                preferDayFirst = case.preferDayFirst,
            )
            if (case.expectedPromotedKey == null) {
                assertNull(case.name, result)
                continue
            }
            assertNotNull(case.name, result)
            assertEquals(case.name, case.expectedPromotedKey, result!!.key)
            val updatedDoc = NoteDocument(result.source)
            case.expectedBody?.let { assertEquals(case.name, it, updatedDoc.body) }
            case.expectedPropertyKey?.let { key ->
                assertEquals(case.name, case.expectedPropertyValue, updatedDoc.propertyValue(key))
            }
            case.expectedDueDateString?.let { assertEquals(case.name, it, updatedDoc.dueDateString) }
            case.expectedAssignedTo?.let { assertEquals(case.name, it, updatedDoc.assignedTo) }
        }
    }

    // --- Markdown Golden Fixtures ---

    @Serializable
    private data class HashtagsFixture(
        val spanCases: List<HashtagSpanCase>,
        val fencedCodeComparisonCases: List<FencedCodeComparisonCase>,
    )

    @Serializable
    private data class ExpectedSpan(
        val matchedText: String,
        val tag: String,
        val start: Int? = null,
        val endExclusive: Int? = null,
    )

    @Serializable
    private data class HashtagSpanCase(
        val name: String,
        val text: String,
        val expectedExtracted: List<String>,
        val expectedSpans: List<ExpectedSpan>,
    )

    @Serializable
    private data class FencedCodeComparisonCase(
        val name: String,
        val body: String,
        val expectedWorkspaceHashtags: List<String>,
        val expectedAllPageTagsExcludingCode: List<String>,
        val expectedNonChecklistTagsExcludingCode: List<String>,
    )

    @Test
    fun `hashtag spans and fenced-code-aware block filtering fixtures match iOS parity`() {
        val fixture = loadFixture<HashtagsFixture>("markdown/hashtags.json")

        for (case in fixture.spanCases) {
            assertEquals(case.name, case.expectedExtracted, WorkspaceHashtags.extract(case.text))
            val spans = WorkspaceHashtags.spans(case.text)
            assertEquals(case.name, case.expectedSpans.size, spans.size)
            spans.zip(case.expectedSpans).forEach { (actual, expected) ->
                assertEquals(case.name, expected.matchedText, actual.range.substring(case.text))
                assertEquals(case.name, expected.tag, actual.tag)
                expected.start?.let { assertEquals(case.name, it, actual.range.start) }
                expected.endExclusive?.let { assertEquals(case.name, it, actual.range.endExclusive) }
            }
        }

        for (case in fixture.fencedCodeComparisonCases) {
            assertEquals(case.name, case.expectedWorkspaceHashtags, WorkspaceHashtags.extract(case.body))
            val filtered = WorkspaceHashtags.extractBlockFiltered(case.body)
            assertEquals(case.name, case.expectedAllPageTagsExcludingCode, filtered.allPageTags)
            assertEquals(case.name, case.expectedNonChecklistTagsExcludingCode, filtered.nonChecklistTags)
        }
    }

    @Serializable
    private data class SegmentedCodecFixture(
        val roundTripCases: List<SegmentedRoundTripCase>,
        val applyingChangesCases: List<ApplyingChangesCase>,
        val removingProseLinesCases: List<RemovingProseLinesCase>,
        val leadNoteCases: List<LeadNoteCase>,
        val reconcileIdsCases: List<ReconcileIdsCase>,
    )

    @Serializable
    private data class SegmentedRoundTripCase(
        val name: String,
        val input: String,
        val expectedTitle: String,
        val expectedHasLeadingTitle: Boolean,
        val expectedSegmentKinds: List<String>,
        val expectedProseTexts: List<String>? = null,
        val expectedSerialized: String,
    )

    @Serializable
    private data class ApplyingChangesCase(
        val name: String,
        val body: String,
        val newTitle: String? = null,
        val toggleFirstChecklistItem: Boolean = false,
        val expectedBody: String,
    )

    @Serializable
    private data class RemovingProseLinesCase(
        val name: String,
        val body: String,
        val blockIndex: Int,
        val linesStart: Int,
        val linesEndInclusive: Int,
        val expectedBody: String,
    )

    @Serializable
    private data class LeadNoteCase(
        val name: String,
        val source: String,
        val expectedExtracted: String,
        val updateNoteText: String? = null,
        val unchangedBaseline: String? = null,
        val unchangedDraft: String? = null,
        val conflictingBaseline: String? = null,
        val conflictingDraft: String? = null,
        val replaceBaseline: String? = null,
        val replaceDraft: String? = null,
        val titleFallback: String,
        val expectedUpdatedSource: String? = null,
        val expectedReplacedSource: String? = null,
    )

    @Serializable
    private data class ReconcileIdsCase(
        val name: String,
        val initialBody: String,
        val updatedBody: String,
    )

    @Test
    fun `segmented document codec roundtrip, applyingChanges, and lead note fixtures match iOS parity`() {
        val fixture = loadFixture<SegmentedCodecFixture>("markdown/segmented-codec.json")

        for (case in fixture.roundTripCases) {
            val doc = SegmentedDocumentCodec.parse(case.input)
            assertEquals(case.name, case.expectedTitle, doc.title)
            assertEquals(case.name, case.expectedHasLeadingTitle, doc.hasLeadingTitle)
            val kinds = doc.segments.map {
                when (it) {
                    is ProseSegment -> "prose"
                    is ChecklistSegment -> "checklist"
                    is StandaloneImageSegment -> "image"
                }
            }
            assertEquals(case.name, case.expectedSegmentKinds, kinds)
            case.expectedProseTexts?.let { expectedProse ->
                assertEquals(
                    case.name,
                    expectedProse,
                    doc.segments.filterIsInstance<ProseSegment>().map { it.markdown },
                )
            }
            assertEquals(case.name, case.expectedSerialized, SegmentedDocumentCodec.serialize(doc))
        }

        for (case in fixture.applyingChangesCases) {
            val original = SegmentedDocumentCodec.parse(case.body)
            var edited = original
            if (case.newTitle != null) {
                edited = edited.copy(title = case.newTitle)
            }
            if (case.toggleFirstChecklistItem) {
                val firstChecklistIdx = edited.segments.indexOfFirst { it is ChecklistSegment }
                val seg = edited.segments[firstChecklistIdx] as ChecklistSegment
                val toggledItems = seg.items.toMutableList()
                toggledItems[0] = toggledItems[0].copy(isChecked = !toggledItems[0].isChecked)
                val updatedSegments = edited.segments.toMutableList()
                updatedSegments[firstChecklistIdx] = seg.copy(items = toggledItems)
                edited = edited.copy(segments = updatedSegments)
            }
            val result = SegmentedDocumentCodec.applyingChanges(original, edited, case.body)
            assertEquals(case.name, case.expectedBody, result)
        }

        for (case in fixture.removingProseLinesCases) {
            val doc = SegmentedDocumentCodec.parse(case.body)
            val prose = doc.segments[case.blockIndex] as ProseSegment
            val range = doc.segmentRanges[case.blockIndex]
            val result = SegmentedDocumentCodec.removingProseLines(
                fromBody = case.body,
                blockRange = range,
                expectedSource = prose.markdown,
                lines = case.linesStart..case.linesEndInclusive,
            )
            assertEquals(case.name, case.expectedBody, result)
            assertNull(
                SegmentedDocumentCodec.removingProseLines(
                    fromBody = case.body,
                    blockRange = range,
                    expectedSource = prose.markdown + " changed",
                    lines = case.linesStart..case.linesEndInclusive,
                )
            )
        }

        for (case in fixture.leadNoteCases) {
            assertEquals(case.name, case.expectedExtracted, SegmentedDocumentCodec.extractLeadNoteText(case.source))
            if (case.updateNoteText != null && case.expectedUpdatedSource != null) {
                val updated = SegmentedDocumentCodec.updatingLeadNoteText(
                    inSource = case.source,
                    titleFallback = case.titleFallback,
                    noteText = case.updateNoteText,
                )
                assertEquals(case.name, case.expectedUpdatedSource, updated)
                assertEquals(case.name, case.updateNoteText, SegmentedDocumentCodec.extractLeadNoteText(updated))
            }
            if (case.unchangedBaseline != null && case.unchangedDraft != null) {
                assertEquals(
                    case.name,
                    LeadNoteEdit.Unchanged,
                    SegmentedDocumentCodec.leadNoteEdit(
                        case.source,
                        case.unchangedBaseline,
                        case.unchangedDraft,
                        case.titleFallback,
                    ),
                )
            }
            if (case.conflictingBaseline != null && case.conflictingDraft != null) {
                assertEquals(
                    case.name,
                    LeadNoteEdit.Conflicting,
                    SegmentedDocumentCodec.leadNoteEdit(
                        case.source,
                        case.conflictingBaseline,
                        case.conflictingDraft,
                        case.titleFallback,
                    ),
                )
            }
            if (case.replaceBaseline != null && case.replaceDraft != null && case.expectedReplacedSource != null) {
                assertEquals(
                    case.name,
                    LeadNoteEdit.Replace(case.expectedReplacedSource),
                    SegmentedDocumentCodec.leadNoteEdit(
                        case.source,
                        case.replaceBaseline,
                        case.replaceDraft,
                        case.titleFallback,
                    ),
                )
            }
        }

        for (case in fixture.reconcileIdsCases) {
            val initial = SegmentedDocumentCodec.parse(case.initialBody)
            val updated = SegmentedDocumentCodec.parse(case.updatedBody, preservingIdsFrom = initial.segments)
            assertEquals(case.name, initial.segments.size, updated.segments.size)
            for (i in initial.segments.indices) {
                assertEquals(case.name, initial.segments[i].id, updated.segments[i].id)
            }
        }
    }

    @Serializable
    private data class ChecklistMutationsFixture(
        val toggleAndSortCases: List<ToggleAndSortCase>,
        val interactiveMutationCases: List<InteractiveMutationCase>,
        val memberMentionExtractionCases: List<MemberMentionExtractionCase>,
    )

    @Serializable
    private data class ToggleAndSortCase(
        val name: String,
        val body: String,
        val lineSubstring: String,
        val expectedDidReorder: Boolean,
        val expectedBody: String,
    )

    @Serializable
    private data class InteractiveMutationCase(
        val name: String,
        val body: String,
        val action: String,
        val itemIndex: Int? = null,
        val targetIndex: Int? = null,
        val newTitle: String? = null,
        val delta: Int? = null,
        val expectedBody: String,
    )

    @Serializable
    private data class SimpleMemberDto(
        val id: String,
        val name: String,
    )

    @Serializable
    private data class MemberMentionExtractionCase(
        val name: String,
        val text: String,
        val members: List<SimpleMemberDto>,
        val expectedCleanedText: String,
        val expectedMemberId: String,
    )

    @Test
    fun `checklist toggle-and-sort subtree sinking and interactive mutation fixtures match iOS parity`() {
        val fixture = loadFixture<ChecklistMutationsFixture>("markdown/checklist-mutations.json")

        for (case in fixture.toggleAndSortCases) {
            val lineLoc = case.body.indexOf(case.lineSubstring)
            assertTrue("${case.name}: lineSubstring not found", lineLoc >= 0)
            val result = MarkdownBlocks.toggleAndSortChecklist(case.body, lineLoc)
            assertNotNull(case.name, result)
            assertEquals(case.name, case.expectedDidReorder, result!!.didReorder)
            assertEquals(case.name, case.expectedBody, result.body)

            // Also verify via SegmentedDocumentCodec.toggleAndSortChecklist using item ID
            val doc = SegmentedDocumentCodec.parse(case.body)
            val targetId = doc.segments
                .filterIsInstance<ChecklistSegment>()
                .flatMap { it.items }
                .first { item ->
                    val block = SegmentedDocumentCodec.sourceChecklistBlock(case.body, doc, item.id)
                    block?.rawRange?.start == lineLoc
                }
                .id
            val viaCodec = SegmentedDocumentCodec.toggleAndSortChecklist(case.body, doc, targetId)
            assertEquals(case.name, case.expectedBody, viaCodec)
        }

        for (case in fixture.interactiveMutationCases) {
            val doc = SegmentedDocumentCodec.parse(case.body)
            val checklist = doc.segments.filterIsInstance<ChecklistSegment>().first()
            val itemId = case.itemIndex?.let { checklist.items[it].id }
            val targetId = case.targetIndex?.let { checklist.items[it].id }

            val actual = when (case.action) {
                "append" -> SegmentedDocumentCodec.appendChecklistItem(
                    inBody = case.body,
                    persistedDocument = doc,
                    title = case.newTitle ?: "",
                )
                "editTitle" -> SegmentedDocumentCodec.updateChecklistItemTitle(
                    inBody = case.body,
                    persistedDocument = doc,
                    itemId = itemId!!,
                    newTitle = case.newTitle!!,
                )
                "indent" -> SegmentedDocumentCodec.indentChecklistItem(
                    inBody = case.body,
                    persistedDocument = doc,
                    itemId = itemId!!,
                    delta = case.delta!!,
                )
                "reorder" -> SegmentedDocumentCodec.reorderChecklistItem(
                    inBody = case.body,
                    persistedDocument = doc,
                    draggedItemId = itemId!!,
                    targetItemId = targetId!!,
                )
                "delete" -> SegmentedDocumentCodec.deleteChecklistItem(
                    inBody = case.body,
                    persistedDocument = doc,
                    itemId = itemId!!,
                )
                "insertAfter" -> SegmentedDocumentCodec.insertChecklistItemAfter(
                    inBody = case.body,
                    persistedDocument = doc,
                    afterItemId = itemId!!,
                    title = case.newTitle ?: "",
                    allowBreakoutToProse = true,
                )
                "insertAfterNoBreakout" -> SegmentedDocumentCodec.insertChecklistItemAfter(
                    inBody = case.body,
                    persistedDocument = doc,
                    afterItemId = itemId!!,
                    title = case.newTitle ?: "",
                    allowBreakoutToProse = false,
                )
                else -> fail("Unknown checklist action ${case.action}")
            }
            assertEquals(case.name, case.expectedBody, actual)
        }

        for (case in fixture.memberMentionExtractionCases) {
            val roster = RosterLookup(
                currentMemberId = null,
                members = case.members.map { RosterMember(id = it.id, name = it.name) },
            )
            val extracted = SegmentedDocumentCodec.extractingMemberMention(case.text, roster)
            assertNotNull(case.name, extracted)
            assertEquals(case.name, case.expectedCleanedText, extracted!!.cleanedText)
            assertEquals(case.name, case.expectedMemberId, extracted.member.id)
        }
    }

    @Serializable
    private data class SmartUrlPasteAndLinksFixture(
        val wikilinkCases: List<WikilinkCase>,
        val itemLinkCases: List<ItemLinkCase>,
        val linkedWorkspacePathCases: List<LinkedWorkspacePathCase>,
        val formatLinkCases: List<FormatLinkCase>,
        val smartPasteCases: List<SmartPasteCase>,
        val publicUrlCases: List<PublicUrlCase>,
        val htmlTitleCases: List<HtmlTitleCase>,
        val upgradeBareUrlCases: List<UpgradeBareUrlCase>,
    )

    @Serializable
    private data class WikilinkCase(
        val input: String,
        val expectedTarget: String? = null,
        val expectedLabel: String? = null,
    )

    @Serializable
    private data class ItemLinkCase(
        val input: String,
        val expectedLabel: String,
        val expectedTarget: String? = null,
        val expectedExternal: Boolean,
    )

    @Serializable
    private data class LinkedWorkspacePathCase(
        val sourcePath: String,
        val body: String,
        val expectedPaths: List<String>,
    )

    @Serializable
    private data class FormatLinkCase(
        val label: String,
        val url: String,
        val expected: String,
    )

    @Serializable
    private data class SmartPasteCase(
        val name: String,
        val source: String,
        val selectionStart: Int,
        val selectionEnd: Int,
        val pastedText: String,
        val expectedKind: String,
        val expectedResultText: String? = null,
        val expectedSelectionStart: Int? = null,
        val expectedSelectionEnd: Int? = null,
        val expectedUrl: String? = null,
    )

    @Serializable
    private data class PublicUrlCase(
        val url: String,
        val expectedPublic: Boolean,
    )

    @Serializable
    private data class HtmlTitleCase(
        val name: String,
        val html: String,
        val expectedTitle: String? = null,
    )

    @Serializable
    private data class UpgradeBareUrlCase(
        val name: String,
        val currentText: String,
        val originalUrl: String,
        val preferredStart: Int,
        val preferredEnd: Int,
        val title: String,
        val selectionStart: Int,
        val selectionEnd: Int,
        val expectedResultText: String? = null,
        val expectedSelectionStart: Int? = null,
        val expectedSelectionEnd: Int? = null,
    )

    @Test
    fun `wikilink, item link, and SmartURLPaste fixtures match iOS parity`() {
        val fixture = loadFixture<SmartUrlPasteAndLinksFixture>("markdown/smart-url-paste-and-links.json")

        for (case in fixture.wikilinkCases) {
            val parsed = SegmentedDocumentCodec.parseExactWikilink(case.input)
            if (case.expectedTarget == null) {
                assertNull(case.input, parsed)
            } else {
                assertNotNull(case.input, parsed)
                assertEquals(case.expectedTarget, parsed!!.target)
                assertEquals(case.expectedLabel, parsed.label)
            }
        }

        for (case in fixture.itemLinkCases) {
            val parsed = MarkdownBlocks.parseItemLink(case.input)
            assertEquals(case.input, case.expectedLabel, parsed.label)
            assertEquals(case.input, case.expectedTarget, parsed.target)
            assertEquals(case.input, case.expectedExternal, parsed.isExternal)
        }

        for (case in fixture.linkedWorkspacePathCases) {
            val actual = MarkdownBlocks.extractLinkedWorkspacePaths(case.body, case.sourcePath)
            assertEquals(case.expectedPaths.toSet(), actual)
        }

        for (case in fixture.formatLinkCases) {
            assertEquals(case.expected, SmartURLPaste.formatMarkdownLink(case.label, case.url))
        }

        for (case in fixture.smartPasteCases) {
            val decision = SmartURLPaste.decidePaste(
                document = NoteMarkdown(case.source),
                selection = Utf16Range(case.selectionStart, case.selectionEnd),
                pastedText = case.pastedText,
            )
            when (case.expectedKind) {
                "passthrough" -> assertEquals(case.name, SmartURLPaste.PasteDecision.Passthrough, decision)
                "wrapSelection" -> {
                    assertTrue(case.name, decision is SmartURLPaste.PasteDecision.WrapSelection)
                    val edit = (decision as SmartURLPaste.PasteDecision.WrapSelection).edit
                    assertEquals(case.name, case.expectedResultText, edit.applyTo(case.source))
                    assertEquals(
                        case.name,
                        Utf16Range(case.expectedSelectionStart!!, case.expectedSelectionEnd!!),
                        edit.selection,
                    )
                }
                "insertBareURL" -> {
                    assertTrue(case.name, decision is SmartURLPaste.PasteDecision.InsertBareURL)
                    val d = decision as SmartURLPaste.PasteDecision.InsertBareURL
                    assertEquals(case.name, case.expectedResultText, d.edit.applyTo(case.source))
                    assertEquals(
                        case.name,
                        Utf16Range(case.expectedSelectionStart!!, case.expectedSelectionEnd!!),
                        d.edit.selection,
                    )
                    assertEquals(case.name, case.expectedUrl, d.url)
                }
                else -> fail("Unknown paste kind ${case.expectedKind}")
            }
        }

        for (case in fixture.publicUrlCases) {
            assertEquals(case.url, case.expectedPublic, SmartURLPaste.isPublicFetchableUrl(case.url))
        }

        for (case in fixture.htmlTitleCases) {
            assertEquals(case.name, case.expectedTitle, SmartURLPaste.extractHtmlTitle(case.html))
        }

        for (case in fixture.upgradeBareUrlCases) {
            val edit = SmartURLPaste.upgradeBareUrlEdit(
                currentText = case.currentText,
                originalUrl = case.originalUrl,
                preferredRange = Utf16Range(case.preferredStart, case.preferredEnd),
                title = case.title,
                currentSelection = Utf16Range(case.selectionStart, case.selectionEnd),
            )
            if (case.expectedResultText == null) {
                assertNull(case.name, edit)
            } else {
                assertNotNull(case.name, edit)
                assertEquals(case.name, case.expectedResultText, edit!!.applyTo(case.currentText))
                assertEquals(
                    case.name,
                    Utf16Range(case.expectedSelectionStart!!, case.expectedSelectionEnd!!),
                    edit.selection,
                )
            }
        }
    }

    @Serializable
    private data class LiveCollaborationFixture(
        val textSpliceCases: List<TextSpliceCase>,
        val highlightsCases: List<HighlightsCase>,
        val cursorProjectionCases: List<CursorProjectionCase>,
    )

    @Serializable
    private data class TextSpliceCase(
        val name: String,
        val old: String,
        val new: String,
        val expectedIsNull: Boolean,
        val expectedStart: Int? = null,
        val expectedRemoved: Int? = null,
        val expectedInserted: Int? = null,
    )

    @Serializable
    private data class HighlightStepDto(
        val old: String,
        val new: String,
        val author: String? = null,
    )

    @Serializable
    private data class AuthoredRangeDto(
        val author: String,
        val start: Int,
        val endExclusive: Int,
    )

    @Serializable
    private data class HighlightsCase(
        val name: String,
        val steps: List<HighlightStepDto>,
        val expectedRanges: List<AuthoredRangeDto>,
    )

    @Serializable
    private data class CursorProjectionCase(
        val name: String,
        val old: String,
        val new: String,
        val selectionStart: Int,
        val selectionEnd: Int,
        val expectedStart: Int,
        val expectedEnd: Int,
    )

    @Test
    fun `live collaboration TextSplice, LiveEditHighlights, and LiveCursor fixtures match iOS parity`() {
        val fixture = loadFixture<LiveCollaborationFixture>("markdown/live-collaboration.json")

        for (case in fixture.textSpliceCases) {
            val splice = TextSplice.diff(case.old, case.new)
            if (case.expectedIsNull) {
                assertNull(case.name, splice)
            } else {
                assertNotNull(case.name, splice)
                assertEquals(
                    case.name,
                    TextSplice(case.expectedStart!!, case.expectedRemoved!!, case.expectedInserted!!),
                    splice,
                )
            }
        }

        for (case in fixture.highlightsCases) {
            val highlights = LiveEditHighlights()
            for (step in case.steps) {
                val splice = TextSplice.diff(step.old, step.new)
                if (splice != null) {
                    highlights.apply(splice, step.author)
                }
            }
            assertEquals(
                case.name,
                case.expectedRanges.map { AuthoredRange(it.author, it.start, it.endExclusive) },
                highlights.ranges,
            )
        }

        for (case in fixture.cursorProjectionCases) {
            val projected = LiveCursor.project(
                Utf16Range(case.selectionStart, case.selectionEnd),
                case.old,
                case.new,
            )
            assertEquals(case.name, Utf16Range(case.expectedStart, case.expectedEnd), projected)
        }
    }

    // --- Additional Structural Invariants ---

    @Test
    fun `live edit highlights cap at 256 spans keeping newest`() {
        val highlights = LiveEditHighlights()
        var current = ""
        for (i in 0 until 300) {
            val next = "$current$i "
            val splice = TextSplice.diff(current, next)!!
            // Alternate authors so adjacent ranges never coalesce.
            val author = if (i % 2 == 0) "Marina" else "Pablo"
            highlights.apply(splice, author)
            current = next
        }
        assertEquals(256, highlights.ranges.size)
        // Oldest 44 ranges (0..43) dropped; first surviving starts after "0 1 ... 43 "
        val droppedPrefixLength = (0 until 44).sumOf { "$it ".length }
        assertEquals(droppedPrefixLength, highlights.ranges.first().range.start)
    }

    @Test
    fun `autocomplete trigger detects mentions and hashtags while ignoring headings and emails`() {
        assertEquals(
            AutocompleteTrigger.Mention("pa", Utf16Range(4, 7)),
            AutocompleteTrigger.detect("Ask @pa", 7),
        )
        assertEquals(
            AutocompleteTrigger.Mention("", Utf16Range(0, 1)),
            AutocompleteTrigger.detect("@", 1),
        )
        assertEquals(
            AutocompleteTrigger.Hashtag("res", Utf16Range(6, 10)),
            AutocompleteTrigger.detect("Check #res", 10),
        )
        assertEquals(
            AutocompleteTrigger.Hashtag("", Utf16Range(0, 1)),
            AutocompleteTrigger.detect("#", 1),
        )
        assertEquals(
            AutocompleteTrigger.Wikilink("plans/", Utf16Range(4, 12)),
            AutocompleteTrigger.detect("See [[plans/", 12),
        )
        assertNull(AutocompleteTrigger.detect("##", 2))
        assertNull(AutocompleteTrigger.detect("test@example.com", 16))
    }

    @Test
    fun `member reference escapes brackets and newlines safely`() {
        val member = RosterMember(
            id = "24DE3D5D-8019-4CCA-9E7A-863F99E6D758",
            name = "Alex [Dev]\nLead",
        )
        val formatted = member.reference
        assertEquals("[@Alex ［Dev］ Lead](household-member:24de3d5d-8019-4cca-9e7a-863f99e6d758)", formatted)
        assertEquals("24de3d5d-8019-4cca-9e7a-863f99e6d758", MemberReference.id(formatted))
        assertEquals("Alex ［Dev］ Lead", MemberReference.fallbackName(formatted))
    }

    @Test
    fun `note document exposes title, frontmatterLines, and properties cleanly`() {
        val source = "---\ndue: 2026-12-20\nStatus: active\n---\n# Kitchen\n\nBody\n"
        val doc = NoteDocument(source)
        assertEquals("Kitchen", doc.title)
        assertEquals(listOf("due: 2026-12-20", "Status: active"), doc.frontmatterLines)
        assertEquals(
            listOf(
                FrontmatterProperty("due", "2026-12-20"),
                FrontmatterProperty("Status", "active"),
            ),
            doc.properties,
        )
        assertEquals(listOf(FrontmatterProperty("Status", "active")), doc.customProperties)
        assertNotEquals("", doc.propertiesSource)
    }
}

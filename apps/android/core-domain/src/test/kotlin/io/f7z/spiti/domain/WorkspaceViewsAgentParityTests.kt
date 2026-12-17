package io.f7z.spiti.domain

import io.f7z.spiti.domain.agent.AgentActivityItem
import io.f7z.spiti.domain.agent.AgentAuthSigner
import io.f7z.spiti.domain.agent.AgentAuthSigning
import io.f7z.spiti.domain.agent.AgentSseParser
import io.f7z.spiti.domain.agent.AgentStreamEvent
import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.domain.invites.ParsedSpitiLink
import io.f7z.spiti.domain.views.CalendarDateGrid
import io.f7z.spiti.domain.views.CalendarEventCreationKind
import io.f7z.spiti.domain.views.CalendarEventDraft
import io.f7z.spiti.domain.views.CalendarEventDragMath
import io.f7z.spiti.domain.views.CalendarViewLayout
import io.f7z.spiti.domain.views.ContactImportInput
import io.f7z.spiti.domain.views.ContactRecordMapper
import io.f7z.spiti.domain.views.FilterField
import io.f7z.spiti.domain.views.FilterGroup
import io.f7z.spiti.domain.views.FilterNode
import io.f7z.spiti.domain.views.FilterOperator
import io.f7z.spiti.domain.views.FilterRule
import io.f7z.spiti.domain.views.FilterValue
import io.f7z.spiti.domain.views.FontSetting
import io.f7z.spiti.domain.views.FontSettingSource
import io.f7z.spiti.domain.views.FontSizeSetting
import io.f7z.spiti.domain.views.HeadingFontSetting
import io.f7z.spiti.domain.views.IcsExporter
import io.f7z.spiti.domain.views.LabeledContactValue
import io.f7z.spiti.domain.views.LabeledPostalAddress
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.views.LocalSettingsDocument
import io.f7z.spiti.domain.views.LocalSettingsStore
import io.f7z.spiti.domain.views.NotesViewLayout
import io.f7z.spiti.domain.views.QuickOpenHistoryEntry
import io.f7z.spiti.domain.views.QuickOpenItem
import io.f7z.spiti.domain.views.QuickOpenRanker
import io.f7z.spiti.domain.views.RecentSearchEntry
import io.f7z.spiti.domain.views.RecentSearchesStore
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.domain.views.ViewEvaluator
import io.f7z.spiti.domain.views.ViewPresentation
import io.f7z.spiti.domain.views.ViewRuleFormatter
import io.f7z.spiti.domain.views.ViewSort
import io.f7z.spiti.domain.views.ViewSortDirection
import io.f7z.spiti.domain.views.ViewSortField
import io.f7z.spiti.domain.views.ViewStickyRetention
import io.f7z.spiti.domain.views.SettingsNode
import io.f7z.spiti.domain.views.SettingsPathTarget
import io.f7z.spiti.domain.views.TodoSortOption
import io.f7z.spiti.domain.views.TodoViewLayout
import io.f7z.spiti.domain.views.WorkspaceCalendarSnapshot
import io.f7z.spiti.domain.views.WorkspaceFilterState
import io.f7z.spiti.domain.views.todoOutline
import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.NoteChangeDayGroup
import io.f7z.spiti.domain.workspace.NoteChangeEntry
import io.f7z.spiti.domain.workspace.NoteChangeInput
import io.f7z.spiti.domain.workspace.NoteDiffLineKind
import io.f7z.spiti.domain.workspace.NoteLineDiff
import io.f7z.spiti.domain.workspace.PresenceInput
import io.f7z.spiti.domain.workspace.SeenChangeStore
import io.f7z.spiti.domain.workspace.SeenNoteFingerprint
import io.f7z.spiti.domain.workspace.SidebarUnseenKind
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.domain.workspace.WorkspaceScope
import io.f7z.spiti.domain.workspace.WorkspaceSidebarNode
import io.f7z.spiti.domain.workspace.WorkspaceSidebarTree
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.security.KeyFactory
import java.security.Signature
import java.security.spec.PKCS8EncodedKeySpec
import java.security.spec.X509EncodedKeySpec
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.Base64
import java.util.Locale

class WorkspaceViewsAgentParityTests {

    private val json = Json { ignoreUnknownKeys = true }

    @Test
    fun `indexed path filters distinguish literal suffixes and shadowed readmes`() {
        val notes = mapOf(
            "workout.md" to "# Workout",
            "workout.md.md" to "# Literal workout.md",
            "projects.md" to "# Projects",
            "projects/README.md" to "# Projects README",
        )
        val index = WorkspaceIndex.build(notes.keys.toList(), textForPath = notes::getValue)
        val context = ViewEvaluator.Context(index, notes::getValue, currentMemberId = null)
        fun matches(prefix: String, op: FilterOperator): Set<String> {
            val filter = FilterGroup(children = listOf(FilterNode.Rule(
                FilterRule(field = FilterField.Path, op = op, value = FilterValue.Str(prefix)),
            )))
            return ViewEvaluator.evaluate(WorkspaceView(title = "Path filter", filter = filter), context = context)
                .matchingNotePaths
        }

        assertEquals(setOf("workout.md.md"), matches("/workout.md", FilterOperator.EQUALS))
        assertEquals(setOf("projects/README.md".lowercase(Locale.ROOT)), matches("/projects/README", FilterOperator.EQUALS))
        assertEquals(notes.keys.minus("workout.md.md").map { it.lowercase(Locale.ROOT) }.toSet(),
            matches("/workout.md", FilterOperator.NOT_EQUALS))
    }

    private fun fixturesRoot(): File {
        var cursor: File? = File(".").canonicalFile
        while (cursor != null) {
            val candidate = File(cursor, "tests/fixtures")
            if (candidate.isDirectory) return candidate
            cursor = cursor.parentFile
        }
        error("Could not locate tests/fixtures walking up from ${File(".").canonicalPath}")
    }

    private fun readFixtureText(relativePath: String): String =
        File(fixturesRoot(), relativePath).readText(StandardCharsets.UTF_8)

    private fun readFixtureJson(relativePath: String): JsonObject =
        json.parseToJsonElement(readFixtureText(relativePath)).jsonObject

    private fun createTempDir(prefix: String): File =
        Files.createTempDirectory(prefix).toFile()

    private fun hexToBytes(hex: String): ByteArray {
        require(hex.length % 2 == 0) { "Odd hex length" }
        return ByteArray(hex.length / 2) { i ->
            hex.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
    }

    // MARK: - Pure JVM guardrail check

    @Test
    fun `core-domain contains zero Android framework imports`() {
        var cursor: File? = File(".").canonicalFile
        var coreDomainMain: File? = null
        while (cursor != null) {
            val candidate = File(cursor, "apps/android/core-domain/src/main/kotlin")
            if (candidate.isDirectory) {
                coreDomainMain = candidate
                break
            }
            cursor = cursor.parentFile
        }
        assertNotNull("Expected apps/android/core-domain/src/main/kotlin", coreDomainMain)
        val ktFiles = coreDomainMain!!.walkTopDown().filter { it.isFile && it.extension == "kt" }.toList()
        assertTrue(ktFiles.isNotEmpty())
        for (file in ktFiles) {
            for (line in file.readLines()) {
                val trimmed = line.trim()
                if (trimmed.startsWith("import ")) {
                    assertFalse(
                        "Found prohibited Android import in ${file.name}: $trimmed",
                        trimmed.startsWith("import android.") || trimmed.startsWith("import androidx.")
                    )
                }
            }
        }
    }

    // MARK: - T017 Settings & Views JSON parity

    @Test
    fun `settings round-trip fixture preserves unknown keys and exact WorkspaceView Codable AST`() {
        val fixture = readFixtureJson("settings/settings-roundtrip.json")
        val rootObj = fixture["rootSettingsJson"]!!.jsonObject
        val rootJsonText = rootObj.toString()

        val parsed = SettingsNode.fromJson(rootJsonText)
        assertNotNull(parsed)
        assertEquals(FontSetting.Serif, parsed!!.appearanceFont)
        assertEquals(FontSizeSetting.LARGE, parsed.appearanceFontSize)
        assertEquals(HeadingFontSetting.Font(FontSetting.Custom("Georgia")), parsed.appearanceHeadingFont)

        val athensChild = parsed.child("Athens")
        assertNotNull(athensChild)
        assertEquals(
            FontSetting.parse(fixture["expectedChildAthensFont"]!!.jsonPrimitive.content),
            athensChild!!.appearanceFont
        )
        assertEquals(
            fixture["expectedChildAthensCustomFlag"]!!.jsonPrimitive.boolean,
            athensChild.raw["custom_child_flag"]!!.jsonPrimitive.boolean
        )

        // Reject unsupported `"todoLayout": "flat"` matching Swift TodoViewLayout
        val flatJson = """{"id":"v-flat","title":"Flat","todoLayout":"flat"}"""
        val flatFailure = runCatching {
            SettingsNode.settingsJson.decodeFromString<WorkspaceView>(flatJson)
        }
        assertTrue(flatFailure.isFailure)

        // Update root settings and verify unknown keys + children survive intact
        val updatedRoot = parsed.withDefaultViewsSeeded(true)
        val updatedReparsed = SettingsNode.fromJson(updatedRoot.toJsonString()!!)!!
        for (keyElem in fixture["expectedPreservedKeys"]!!.jsonArray) {
            val k = keyElem.jsonPrimitive.content
            assertTrue("Expected key '$k' preserved", k in updatedReparsed.raw)
        }
        assertEquals(rootObj["custom_meta"], updatedReparsed.raw["custom_meta"])
        assertEquals(rootObj["members"], updatedReparsed.raw["members"])
        assertEquals(FontSetting.Mono, updatedReparsed.child("athens")!!.appearanceFont)
    }

    @Test
    fun `layered settings precedence, children cascade, and auto-pruning fixtures`() {
        val fixture = readFixtureJson("settings/layered-settings-cases.json")
        val groupKey = fixture["groupKey"]!!.jsonPrimitive.content

        for (caseElem in fixture["precedenceCases"]!!.jsonArray) {
            val c = caseElem.jsonObject
            val name = c["name"]!!.jsonPrimitive.content
            val queryPath = c["path"]!!.jsonPrimitive.content
            val appFont = c["appFont"]?.takeIf { it !is JsonNull }?.jsonPrimitive?.contentOrNull?.let(FontSetting::parse)

            val shared = c["shared"]!!.jsonObject.mapValues { (_, v) ->
                SettingsNode.fromJson(v.toString())!!
            }
            val personalMap = c["personal"]!!.jsonObject.mapValues { (_, v) ->
                SettingsNode.fromJson(v.toString())!!
            }
            val local = LocalSettingsDocument(
                app = SettingsNode().withAppearanceFont(appFont),
                groupPaths = if (personalMap.isEmpty()) emptyMap() else mapOf(groupKey to personalMap)
            )

            val resolved = LayeredSettingsResolver.resolveFont(groupKey, queryPath, local, shared)
            val expectedFont = FontSetting.parse(c["expectedFont"]!!.jsonPrimitive.content)!!
            assertEquals("Failed font on case $name", expectedFont, resolved.value)

            when (c["expectedSourceType"]!!.jsonPrimitive.content) {
                "sharedPath" -> assertEquals(
                    FontSettingSource.SharedPath(c["expectedSourcePath"]!!.jsonPrimitive.content),
                    resolved.source
                )
                "personalPath" -> assertEquals(
                    FontSettingSource.PersonalPath(c["expectedSourcePath"]!!.jsonPrimitive.content),
                    resolved.source
                )
                "appPersonal" -> assertEquals(FontSettingSource.AppPersonal, resolved.source)
                else -> error("Unexpected source type")
            }
        }

        // Named page targets containing directory children & cascades to descendants only
        val cascade = fixture["namedPageCascade"]!!.jsonObject
        val athensTarget = LayeredSettingsResolver.target(
            forNotePath = cascade["notePath"]!!.jsonPrimitive.content,
            title = cascade["noteTitle"]!!.jsonPrimitive.content
        )
        assertFalse(athensTarget.isDirectory)
        val (writeDir, writeNode) = LayeredSettingsResolver.updatedSharedDirectoryNodeForFont(
            font = FontSetting.parse(cascade["font"]!!.jsonPrimitive.content)!!,
            target = athensTarget,
            shared = emptyMap()
        )
        assertEquals(cascade["expectedWriteDirectory"]!!.jsonPrimitive.content, writeDir)
        assertEquals(
            FontSetting.Serif,
            writeNode?.child(cascade["expectedChildKey"]!!.jsonPrimitive.content)?.appearanceFont
        )
        val sharedAfterWrite = mapOf(writeDir to writeNode!!)
        for ((scopePath, expectedRaw) in cascade["expectedScopeFonts"]!!.jsonObject) {
            assertEquals(
                FontSetting.parse(expectedRaw.jsonPrimitive.content),
                LayeredSettingsResolver.resolveFont(groupKey, scopePath, LocalSettingsDocument(), sharedAfterWrite).value
            )
        }

        // Heading font + font size layered inheritance + LocalSettingsStore persistence + auto-pruning
        val hCase = fixture["headingAndSizeInheritance"]!!.jsonObject
        val hShared = hCase["shared"]!!.jsonObject.mapValues { (_, v) -> SettingsNode.fromJson(v.toString())!! }
        val resolvedApp = LayeredSettingsResolver.resolveAppearance(
            groupKey = groupKey,
            path = hCase["queryPath"]!!.jsonPrimitive.content,
            local = LocalSettingsDocument(),
            shared = hShared
        )
        assertEquals(FontSetting.Serif, resolvedApp.bodyFont.value)
        assertEquals(HeadingFontSetting.Font(FontSetting.Custom("Georgia")), resolvedApp.headingFont.value)
        assertEquals(FontSizeSetting.LARGE, resolvedApp.fontSize.value)

        val tmpDir = createTempDir("spiti-local-settings-")
        try {
            val store = LocalSettingsStore(tmpDir)
            var doc = store.load()
            doc = LayeredSettingsResolver.setAppFont(FontSetting.Custom("PT Mono"), doc)
            store.save(doc)
            assertEquals(FontSetting.Custom("PT Mono"), store.load().app.appearanceFont)

            val sharedBase = mapOf("/path1" to SettingsNode().withAppearanceFont(FontSetting.Mono))
            doc = LayeredSettingsResolver.setPersonalPathFont(FontSetting.Serif, groupKey, "/path1/path2", doc, sharedBase)
            assertEquals(FontSetting.Serif, doc.groupPaths[groupKey]?.get("/path1/path2")?.appearanceFont)

            doc = LayeredSettingsResolver.setPersonalPathFont(FontSetting.Mono, groupKey, "/path1/path2", doc, sharedBase)
            assertNull(doc.groupPaths[groupKey])

            val sharedSerifBase = mapOf("/path1" to SettingsNode().withAppearanceFont(FontSetting.Serif))
            val dirTarget = SettingsPathTarget("/path1/path2", isDirectory = true, displayTitle = "/path1/path2")
            val nodeWithUnknown = SettingsNode(mapOf("members" to JsonArray(listOf(JsonPrimitive("pablo")))))
                .withAppearanceFont(FontSetting.Mono)
            val (_, prunedUnknown) = LayeredSettingsResolver.updatedSharedDirectoryNodeForFont(
                FontSetting.Serif,
                dirTarget,
                sharedSerifBase + ("/path1/path2" to nodeWithUnknown)
            )
            assertNull(prunedUnknown?.appearanceFont)
            assertNotNull(prunedUnknown?.raw?.get("members"))

            val (_, prunedEmpty) = LayeredSettingsResolver.updatedSharedDirectoryNodeForFont(
                FontSetting.Serif,
                dirTarget,
                sharedSerifBase + ("/path1/path2" to SettingsNode().withAppearanceFont(FontSetting.Mono))
            )
            assertNull(prunedEmpty)
        } finally {
            tmpDir.deleteRecursively()
        }
    }

    @Test
    fun `saved view evaluation corpus fixture validates dynamic current_user, relative dates, custom props, and unread`() {
        val fixture = readFixtureJson("settings/saved-view-eval-corpus.json")
        val nowDate = LocalDate.parse(fixture["nowDate"]!!.jsonPrimitive.content)
        val nowInstant = nowDate.atTime(12, 0).toInstant(ZoneOffset.UTC)
        val unseenPaths = fixture["unseenPaths"]!!.jsonArray.mapTo(mutableSetOf()) { it.jsonPrimitive.content.lowercase(Locale.ROOT) }

        val paths = mutableListOf<String>()
        val textByPath = linkedMapOf<String, String>()
        val createdByPath = linkedMapOf<String, Long>()
        val modifiedByPath = linkedMapOf<String, Long>()
        for (n in fixture["notes"]!!.jsonArray) {
            val obj = n.jsonObject
            val path = obj["path"]!!.jsonPrimitive.content
            val createdAtMs = obj["createdAtMs"]?.jsonPrimitive?.long ?: 0L
            val updatedAtMs = obj["updatedAtMs"]!!.jsonPrimitive.long
            val content = obj["content"]!!.jsonPrimitive.content
            paths.add(path)
            textByPath[path] = content
            createdByPath[path] = createdAtMs
            modifiedByPath[path] = updatedAtMs
        }
        val index = WorkspaceIndex.build(
            paths = paths,
            textForPath = { p -> textByPath[p].orEmpty() },
            modifiedAtMsForPath = { p -> modifiedByPath[p] ?: 0L },
            createdAtMsForPath = { p -> createdByPath[p] ?: 0L },
            zoneId = ZoneOffset.UTC
        )

        for (p in fixture["prefixCases"]!!.jsonArray) {
            val po = p.jsonObject
            val path = po["path"]!!.jsonPrimitive.content
            val prefix = po["prefix"]!!.jsonPrimitive.content
            val expected = po["expected"]!!.jsonPrimitive.boolean
            assertEquals("Prefix check failed for $path vs $prefix", expected, ViewEvaluator.matchesPathPrefix(path, prefix))
        }

        val viewsByName = mutableMapOf<String, WorkspaceView>()
        for (evalElem in fixture["evaluations"]!!.jsonArray) {
            val eo = evalElem.jsonObject
            val name = eo["name"]!!.jsonPrimitive.content
            val view = eo["view"]?.jsonObject?.let(::decodeCorpusView)
                ?: viewsByName[eo["useSameViewAs"]!!.jsonPrimitive.content]!!
            viewsByName[name] = view

            val memberId = eo["currentMemberId"]!!.jsonPrimitive.content
            val ctx = ViewEvaluator.Context(
                index = index,
                textForPath = { p -> textByPath[p].orEmpty() },
                currentMemberId = memberId,
                unseenPaths = unseenPaths,
                now = nowInstant,
                zoneId = ZoneOffset.UTC
            )
            val result = ViewEvaluator.evaluate(view, context = ctx)
            assertEquals("matchingCount mismatch on $name", eo["expectedMatchingCount"]!!.jsonPrimitive.int, result.matchingCount)
            eo["expectedHasUnread"]?.jsonPrimitive?.boolean?.let { expectedUnread ->
                assertEquals("hasUnread mismatch on $name", expectedUnread, result.hasUnread)
            }
            eo["expectedTodoGroupPaths"]?.jsonArray?.let { expectedArr ->
                assertEquals(
                    expectedArr.map { it.jsonPrimitive.content },
                    result.todoGroups.map { it.pagePath }
                )
            }
            eo["expectedTodoGroupPathsSet"]?.jsonArray?.let { expectedSetArr ->
                assertEquals(
                    expectedSetArr.map { it.jsonPrimitive.content }.toSet(),
                    result.todoGroups.map { it.pagePath }.toSet()
                )
            }
            eo["expectedMoversTodoTexts"]?.jsonArray?.let { expectedItems ->
                val moversGroup = result.todoGroups.first { it.pagePath == "projects/move-to-platy-gialos/movers.md" }
                assertEquals(
                    expectedItems.map { it.jsonPrimitive.content },
                    moversGroup.items.map { it.displayText }
                )
            }
            eo["expectedEntryPaths"]?.jsonArray?.let { expectedEntries ->
                assertEquals(
                    expectedEntries.map { it.jsonPrimitive.content },
                    result.entries.map { it.path }
                )
            }
        }

        // ViewStickyRetention verification
        val openView = viewsByName["notes_view_inherits_todo_type_predicate"]!!
        val retention = ViewStickyRetention()
        val moversPath = "projects/move-to-platy-gialos/movers.md"
        val aliceCtx = ViewEvaluator.Context(
            index = index,
            textForPath = { p -> textByPath[p].orEmpty() },
            currentMemberId = fixture["members"]!!.jsonObject["aliceId"]!!.jsonPrimitive.content,
            now = nowInstant,
            zoneId = ZoneOffset.UTC
        )
        val initialEval = ViewEvaluator.evaluate(openView, context = aliceCtx)
        val key = ViewStickyRetention.ResetKey(openView.id, openView.filter, openView.viewAs)
        retention.sync(initialEval, key, index)

        val bobId = fixture["members"]!!.jsonObject["bobId"]!!.jsonPrimitive.content
        val mutatedText = textByPath.toMutableMap()
        mutatedText[moversPath] = mutatedText[moversPath]!!.replace(
            fixture["members"]!!.jsonObject["aliceId"]!!.jsonPrimitive.content,
            bobId
        )
        val mutatedIndex = WorkspaceIndex.build(
            paths = paths,
            textForPath = { p -> mutatedText[p].orEmpty() },
            modifiedAtMsForPath = { p -> modifiedByPath[p] ?: 0L },
            createdAtMsForPath = { p -> createdByPath[p] ?: 0L },
            zoneId = ZoneOffset.UTC
        )
        val mutatedEval = ViewEvaluator.evaluate(
            openView,
            context = ViewEvaluator.Context(
                index = mutatedIndex,
                textForPath = { p -> mutatedText[p].orEmpty() },
                currentMemberId = aliceCtx.currentMemberId,
                now = nowInstant,
                zoneId = ZoneOffset.UTC
            )
        )
        assertEquals(0, mutatedEval.matchingCount)
        val resolvedStale = retention.resolved(mutatedEval, key, openView, mutatedIndex)
        assertEquals(listOf(moversPath), resolvedStale.entries.map { it.path })
        assertEquals(setOf(moversPath), resolvedStale.nonMatchingEntryPaths)
    }

    // MARK: - T016 SeenChangeStore fixture tests

    @Test
    fun `seen change store fixture covers bootstrap gate, BLAKE3 move transfer, empty hash exclusion, and local move`() {
        val fixture = readFixtureJson("views/seen-changes-cases.json")

        fun parseNotes(arr: JsonArray): List<SeenNoteFingerprint> = arr.map { elem ->
            val o = elem.jsonObject
            SeenNoteFingerprint(
                noteId = o["noteId"]!!.jsonPrimitive.content,
                path = o["path"]!!.jsonPrimitive.content,
                remoteVersion = o["remoteVersion"]!!.jsonPrimitive.content,
                contentHash = o["contentHash"]!!.jsonPrimitive.content
            )
        }

        for (scenElem in fixture["scenarios"]!!.jsonArray) {
            val scenario = scenElem.jsonObject
            val scenName = scenario["name"]!!.jsonPrimitive.content
            val dir = createTempDir("spiti-seen-$scenName-")
            try {
                var store = SeenChangeStore(dir)
                for (stepElem in scenario["steps"]!!.jsonArray) {
                    val step = stepElem.jsonObject
                    when (val action = step["action"]!!.jsonPrimitive.content) {
                        "reconcile" -> {
                            val notes = parseNotes(step["notes"]!!.jsonArray)
                            val initialComplete = step["isInitialSyncComplete"]!!.jsonPrimitive.boolean
                            val unseen = store.reconcile(notes, isInitialSyncComplete = initialComplete)
                            val expected = step["expectedUnseenPaths"]!!.jsonArray.mapTo(mutableSetOf()) { it.jsonPrimitive.content }
                            assertEquals("Reconcile unseen mismatch in $scenName", expected, unseen)
                            assertEquals(step["expectedBootstrapped"]!!.jsonPrimitive.boolean, store.snapshot.bootstrapped)
                            store = SeenChangeStore(dir)
                            assertEquals(expected, store.unseenPaths(notes))
                        }
                        "recordLocalMove" -> {
                            val newNoteObj = step["newNote"]!!.jsonObject
                            val newNote = SeenNoteFingerprint(
                                noteId = newNoteObj["noteId"]!!.jsonPrimitive.content,
                                path = newNoteObj["path"]!!.jsonPrimitive.content,
                                remoteVersion = newNoteObj["remoteVersion"]!!.jsonPrimitive.content,
                                contentHash = newNoteObj["contentHash"]!!.jsonPrimitive.content
                            )
                            store.recordLocalMove(
                                oldNoteId = step["oldNoteId"]!!.jsonPrimitive.content,
                                wasUnseen = step["wasUnseen"]!!.jsonPrimitive.boolean,
                                newNote = newNote
                            )
                            val active = parseNotes(step["activeNotesAfterMove"]!!.jsonArray)
                            val expected = step["expectedUnseenPaths"]!!.jsonArray.mapTo(mutableSetOf()) { it.jsonPrimitive.content }
                            assertEquals("Local move unseen mismatch in $scenName", expected, store.unseenPaths(active))
                        }
                        "markSeen" -> {
                            val notesToMark = parseNotes(step["notesToMark"]!!.jsonArray)
                            val changed = store.markSeen(notesToMark)
                            assertEquals("markSeen changed mismatch in $scenName", step["expectedChanged"]!!.jsonPrimitive.boolean, changed)
                            val active = parseNotes(step["activeNotesAfterMark"]!!.jsonArray)
                            val expected = step["expectedUnseenPaths"]!!.jsonArray.mapTo(mutableSetOf()) { it.jsonPrimitive.content }
                            assertEquals(expected, store.unseenPaths(active))
                        }
                        else -> error("Unknown action $action")
                    }
                }

                File(dir, "seen-versions.json").writeText("{corrupt-json", StandardCharsets.UTF_8)
                val recovered = SeenChangeStore(dir)
                assertFalse(recovered.snapshot.bootstrapped)
                assertTrue(
                    recovered.reconcile(
                        listOf(SeenNoteFingerprint("a1", "a.md", "2:9", "ha")),
                        isInitialSyncComplete = true
                    ).isEmpty()
                )
                assertTrue(recovered.snapshot.bootstrapped)
            } finally {
                dir.deleteRecursively()
            }
        }
    }

    // MARK: - T017 Todos fixture tests

    @Test
    fun `todos extraction, sorting, outline nesting, and session completion fixture parity`() {
        val fixture = readFixtureJson("views/todos-views-cases.json")
        val today = LocalDate.parse(fixture["todayDate"]!!.jsonPrimitive.content)

        val paths = mutableListOf<String>()
        val texts = linkedMapOf<String, String>()
        val modified = linkedMapOf<String, Long>()
        for (n in fixture["notes"]!!.jsonArray) {
            val obj = n.jsonObject
            val path = obj["path"]!!.jsonPrimitive.content
            paths.add(path)
            texts[path] = obj["content"]!!.jsonPrimitive.content
            modified[path] = obj["updatedAtMs"]!!.jsonPrimitive.long
        }
        val index = WorkspaceIndex.build(
            paths = paths,
            textForPath = { p -> texts[p].orEmpty() },
            modifiedAtMsForPath = { p -> modified[p] ?: 0L },
            zoneId = ZoneOffset.UTC
        )
        assertEquals(fixture["expectedTotalOpenCount"]!!.jsonPrimitive.int, index.todos.totalOpenCount)

        val kitchenGroup = index.todos.groups.first { it.pagePath == "projects/kitchen.md" }
        assertEquals(
            fixture["expectedKitchenOpenTexts"]!!.jsonArray.map { it.jsonPrimitive.content },
            kitchenGroup.items.map { it.displayText }
        )

        val firstOrder = kitchenGroup.items[0]
        assertEquals(
            fixture["expectedFirstOrderEffectiveTags"]!!.jsonArray.mapTo(mutableSetOf()) { it.jsonPrimitive.content },
            firstOrder.effectiveTags
        )
        val nestedMeasure = kitchenGroup.items[1]
        assertEquals(
            fixture["expectedNestedMeasureEffectiveTags"]!!.jsonArray.mapTo(mutableSetOf()) { it.jsonPrimitive.content },
            nestedMeasure.effectiveTags
        )
        assertEquals(
            fixture["expectedNestedMeasureEffectiveMembers"]!!.jsonArray.mapTo(mutableSetOf()) { it.jsonPrimitive.content },
            nestedMeasure.effectiveMemberIds
        )

        val sortMap = fixture["expectedSortOrders"]!!.jsonObject
        val sortCases = mapOf(
            "mostRecent" to TodoSortOption.MOST_RECENT,
            "oldestFirst" to TodoSortOption.OLDEST_FIRST,
            "dueDate" to TodoSortOption.DUE_DATE,
            "pageName" to TodoSortOption.PAGE_NAME,
            "mostTodos" to TodoSortOption.MOST_TODOS
        )
        for ((key, option) in sortCases) {
            val sorted = index.todos.filteredAndSorted(WorkspaceFilterState(), option, today = today)
            assertEquals("Sort order mismatch for $key", sortMap[key]!!.jsonArray.map { it.jsonPrimitive.content }, sorted.map { it.pagePath })
        }

        val outline = index.todoOutline(WorkspaceFilterState(), TodoSortOption.MOST_RECENT, today = today)
        val kitchenSection = outline.sections.first { it.page.pagePath == "projects/kitchen.md" }
        assertTrue(kitchenSection.rows.any { it.item.pagePath == "projects/kitchen/painter-quotes.md" && it.depth > 0 })
        assertTrue(outline.sections.none { it.page.pagePath == "projects/kitchen/painter-quotes.md" })

        val painterItem = kitchenGroup.items.last()
        val withSessionCompleted = index.todos.filteredAndSorted(
            filter = WorkspaceFilterState(),
            sort = TodoSortOption.MOST_RECENT,
            includeCompleted = true,
            today = today
        )
        assertTrue(
            withSessionCompleted.first { it.pagePath == "projects/kitchen.md" }.allItems.any { it.id == painterItem.id }
        )
    }

    // MARK: - T017 Calendar & ICS fixture tests

    @Test
    fun `calendar extraction, overlap layout, drag math, and RFC 5545 ICS exporter fixture parity`() {
        val fixture = readFixtureJson("views/calendar-ics-cases.json")
        val groupId = fixture["groupId"]!!.jsonPrimitive.content
        val nowInstant = Instant.parse(fixture["nowIsoUtc"]!!.jsonPrimitive.content)
        val zoneId = ZoneOffset.UTC

        val paths = mutableListOf<String>()
        val texts = linkedMapOf<String, String>()
        val modified = linkedMapOf<String, Long>()
        for (n in fixture["notes"]!!.jsonArray) {
            val obj = n.jsonObject
            val path = obj["path"]!!.jsonPrimitive.content
            paths.add(path)
            texts[path] = obj["content"]!!.jsonPrimitive.content
            modified[path] = obj["updatedAtMs"]!!.jsonPrimitive.long
        }
        val index = WorkspaceIndex.build(
            paths = paths,
            textForPath = { p -> texts[p].orEmpty() },
            modifiedAtMsForPath = { p -> modified[p] ?: 0L },
            zoneId = zoneId
        )

        val expectedIds = fixture["expectedItemIds"]!!.jsonArray.map { it.jsonPrimitive.content }
        assertEquals(expectedIds.toSet(), index.calendar.items.map { it.id }.toSet())
        assertTrue(index.calendar.items.none { it.pagePath == "tasks/invalid-timed-due.md" })

        val overlapDay = LocalDate.parse(fixture["overlapTestDay"]!!.jsonPrimitive.content)
        val timedOnDay = index.calendar.items.filter { !it.isAllDay && it.spansDay(overlapDay, zoneId) }
        val layouts = WorkspaceCalendarSnapshot.overlapLayout(timedOnDay, overlapDay, zoneId)
        val expectedLayouts = fixture["expectedOverlapLayouts"]!!.jsonArray
        assertEquals(expectedLayouts.size, layouts.size)
        for (expElem in expectedLayouts) {
            val e = expElem.jsonObject
            val actual = layouts.first { it.id == e["id"]!!.jsonPrimitive.content }
            assertEquals(e["startMinute"]!!.jsonPrimitive.int, actual.startMinute)
            assertEquals(e["endMinute"]!!.jsonPrimitive.int, actual.endMinute)
            assertEquals(e["column"]!!.jsonPrimitive.int, actual.column)
            assertEquals(e["columnCount"]!!.jsonPrimitive.int, actual.columnCount)
        }

        for (dc in fixture["dragMathCases"]!!.jsonArray) {
            val d = dc.jsonObject
            if ("expectedSnappedMinute" in d) {
                assertEquals(
                    d["expectedSnappedMinute"]!!.jsonPrimitive.int,
                    CalendarEventDragMath.snappedMinute(d["y"]!!.jsonPrimitive.double, d["hourHeight"]!!.jsonPrimitive.double)
                )
            } else {
                val range = CalendarEventDragMath.normalizedTimedRange(
                    day = LocalDate.parse(d["day"]!!.jsonPrimitive.content),
                    anchorMinute = d["anchorMinute"]!!.jsonPrimitive.int,
                    currentMinute = d["currentMinute"]!!.jsonPrimitive.int
                )
                assertEquals(d["expectedStartMin"]!!.jsonPrimitive.int, range.startMinute)
                assertEquals(d["expectedEndMin"]!!.jsonPrimitive.int, range.endMinute)
            }
        }

        val monthDays = CalendarDateGrid.monthGridDays(overlapDay)
        assertEquals(35, monthDays.size)
        assertEquals("December 2026", CalendarDateGrid.periodTitle(overlapDay, CalendarViewLayout.MONTH))

        val timedDraft = CalendarEventDraft.defaultNewEvent(
            day = overlapDay,
            mode = CalendarViewLayout.WEEK,
            destinationDirectory = "trips/crete",
            now = LocalDate.of(2026, 12, 19).atTime(10, 15)
        ).copy(title = "Ferry Boarding")
        assertTrue(timedDraft.canSave)
        assertEquals("trips/crete/ferry-boarding.md", timedDraft.previewRelativePath())
        val md = timedDraft.buildMarkdown()
        assertTrue(md.contains("date-range: 2026-12-19 11:00 to 2026-12-19 12:00"))
        assertTrue(timedDraft.withKind(CalendarEventCreationKind.DUE).buildMarkdown().contains("due: 2026-12-19"))

        assertEquals(
            fixture["expectedSuggestedFilename"]!!.jsonPrimitive.content,
            IcsExporter.suggestedFilename(fixture["viewTitle"]!!.jsonPrimitive.content)
        )
        val subsetIds = fixture["icsSubsetItemIds"]!!.jsonArray.map { it.jsonPrimitive.content }
        val subsetItems = subsetIds.map { id -> index.calendar.items.first { it.id == id } }
        val exportedBytes = IcsExporter.export(
            items = subsetItems,
            viewTitle = fixture["viewTitle"]!!.jsonPrimitive.content,
            groupId = groupId,
            now = nowInstant,
            zoneId = zoneId
        )!!
        assertEquals(
            fixture["expectedIcsOutput"]!!.jsonPrimitive.content,
            String(exportedBytes, StandardCharsets.UTF_8)
        )
    }

    // MARK: - T017 Contacts fixture tests

    @Test
    fun `contacts mapper fixture validates import markdown generation and record extraction`() {
        val fixture = readFixtureJson("views/contacts-cases.json")

        for (caseElem in fixture["importCases"]!!.jsonArray) {
            val c = caseElem.jsonObject
            val inpObj = c["input"]!!.jsonObject
            val input = ContactImportInput(
                displayName = inpObj["displayName"]?.takeIf { it !is JsonNull }?.jsonPrimitive?.contentOrNull,
                givenName = inpObj["givenName"]?.takeIf { it !is JsonNull }?.jsonPrimitive?.contentOrNull,
                familyName = inpObj["familyName"]?.takeIf { it !is JsonNull }?.jsonPrimitive?.contentOrNull,
                organizationName = inpObj["organizationName"]?.takeIf { it !is JsonNull }?.jsonPrimitive?.contentOrNull,
                jobTitle = inpObj["jobTitle"]?.takeIf { it !is JsonNull }?.jsonPrimitive?.contentOrNull,
                phones = inpObj["phones"]?.jsonArray?.map { p ->
                    val po = p.jsonObject
                    LabeledContactValue(po["label"]?.jsonPrimitive?.contentOrNull, po["value"]!!.jsonPrimitive.content)
                } ?: emptyList(),
                emails = inpObj["emails"]?.jsonArray?.map { e ->
                    val eo = e.jsonObject
                    LabeledContactValue(eo["label"]?.jsonPrimitive?.contentOrNull, eo["value"]!!.jsonPrimitive.content)
                } ?: emptyList(),
                addresses = inpObj["addresses"]?.jsonArray?.map { a ->
                    val ao = a.jsonObject
                    LabeledPostalAddress(ao["label"]?.jsonPrimitive?.contentOrNull, ao["formattedAddress"]!!.jsonPrimitive.content)
                } ?: emptyList(),
                urls = inpObj["urls"]?.jsonArray?.map { u ->
                    val uo = u.jsonObject
                    LabeledContactValue(uo["label"]?.jsonPrimitive?.contentOrNull, uo["value"]!!.jsonPrimitive.content)
                } ?: emptyList()
            )

            val imported = ContactRecordMapper.extract(input)
            assertEquals(c["expectedName"]!!.jsonPrimitive.content, imported.name)
            assertEquals(c["expectedRole"]!!.jsonPrimitive.content, imported.role)
            assertEquals(c["expectedPhone"]!!.jsonPrimitive.content, imported.phone)
            assertEquals(c["expectedEmail"]!!.jsonPrimitive.content, imported.email)
            assertEquals(c["expectedAddress"]!!.jsonPrimitive.content, imported.address)
            assertEquals(c["expectedNotes"]!!.jsonPrimitive.content, imported.notes)
            assertEquals(c["expectedMarkdown"]!!.jsonPrimitive.content, ContactRecordMapper.toContactMarkdown(imported))
        }

        val recCase = fixture["extractRecordNote"]!!.jsonObject
        val record = ContactRecordMapper.fromNoteDocument(
            notePath = recCase["path"]!!.jsonPrimitive.content,
            markdown = recCase["content"]!!.jsonPrimitive.content
        )
        assertNotNull(record)
        val expRec = recCase["expected"]!!.jsonObject
        assertEquals(expRec["name"]!!.jsonPrimitive.content, record!!.name)
        assertEquals(expRec["phone"]!!.jsonPrimitive.content, record.phone)
        assertEquals(expRec["email"]!!.jsonPrimitive.content, record.email)
        assertEquals(expRec["address"]!!.jsonPrimitive.content, record.address)
        assertEquals(expRec["role"]!!.jsonPrimitive.content, record.role)
        assertEquals(expRec["tags"]!!.jsonArray.map { it.jsonPrimitive.content }, record.tags)
        assertEquals(expRec["extraDetailsMarkdown"]!!.jsonPrimitive.content, record.extraDetailsMarkdown)
    }

    // MARK: - T016 WorkspacePath, SidebarTree, NoteChangesModel, HouseholdRoster, WorkspaceIndex

    @Test
    fun `workspace path, companion directory, relative asset links, and sidebar tree fixture parity`() {
        val fixture = readFixtureJson("views/workspace-path-and-tree-cases.json")

        for (n in fixture["normalizeCases"]!!.jsonArray) {
            val o = n.jsonObject
            val expected = o["expected"]?.takeIf { it !is JsonNull }?.jsonPrimitive?.contentOrNull
            assertEquals("Normalize failed for ${o["input"]}", expected, WorkspacePath.normalize(o["input"]!!.jsonPrimitive.content))
        }

        for (c in fixture["companionDirectoryCases"]!!.jsonArray) {
            val o = c.jsonObject
            assertEquals(o["expected"]!!.jsonPrimitive.content, WorkspacePath.companionDirectory(o["path"]!!.jsonPrimitive.content))
        }

        for (s in fixture["slugifyCases"]!!.jsonArray) {
            val o = s.jsonObject
            val actual = WorkspacePath.slugify(o["input"]!!.jsonPrimitive.content)
            o["expected"]?.jsonPrimitive?.contentOrNull?.let { assertEquals(it, actual) }
            o["expectedMaxLength"]?.jsonPrimitive?.int?.let { assertTrue(actual.length <= it) }
        }

        for (a in fixture["assetLinkCases"]!!.jsonArray) {
            val o = a.jsonObject
            val from = o["from"]!!.jsonPrimitive.content
            if ("asset" in o) {
                val asset = o["asset"]!!.jsonPrimitive.content
                val rel = WorkspacePath.relativeAssetLink(asset, from)
                assertEquals(o["expectedRelative"]!!.jsonPrimitive.content, rel)
                assertEquals(o["expectedResolved"]!!.jsonPrimitive.content, WorkspacePath.resolveAssetLink(rel, from))
            } else {
                val rawTarget = o["rawTarget"]!!.jsonPrimitive.content
                assertNull("Expected null for $from -> $rawTarget", WorkspacePath.resolveAssetLink(rawTarget, from))
            }
        }

        val rewritten = WorkspacePath.rewriteRelativeLinks(
            source = "See [Athens](athens.md) and ![photo](../assets/pic.png)",
            fromOldSourcePath = "trips/plan.md",
            toNewSourcePath = "README.md",
            movedPaths = mapOf("trips/athens.md" to "archive/athens.md")
        )
        assertEquals("See [Athens](archive/athens.md) and ![photo](assets/pic.png)", rewritten)

        // Sidebar tree absorption, hidden checklist leaf, unseen dots
        val treeCase = fixture["sidebarTreeCase"]!!.jsonObject
        val notesMap = treeCase["notes"]!!.jsonObject.mapValues { it.value.jsonPrimitive.content }
        val index = WorkspaceIndex.build(
            paths = notesMap.keys.toList(),
            textForPath = { p -> notesMap[p].orEmpty() },
            zoneId = ZoneOffset.UTC
        )
        val tree = WorkspaceSidebarTree.build(
            entries = index.entries,
            textForPath = { p -> notesMap[p].orEmpty() }
        )

        fun flatten(nodes: List<WorkspaceSidebarNode>): List<WorkspaceSidebarNode> =
            nodes + nodes.flatMap { flatten(it.children.orEmpty()) }
        val flat = flatten(tree)
        val hiddenPath = treeCase["expectedHiddenChecklistLeafPath"]!!.jsonPrimitive.content
        val visiblePath = treeCase["expectedVisiblePath"]!!.jsonPrimitive.content
        assertTrue(flat.none { it.notePath == hiddenPath })
        assertTrue(flat.any { it.notePath == visiblePath })

        val unseenKinds = WorkspaceSidebarTree.unseenKindByNodeId(
            nodes = tree,
            unseenPaths = treeCase["unseenPaths"]!!.jsonArray.mapTo(mutableSetOf()) { it.jsonPrimitive.content.lowercase(Locale.ROOT) },
            expandedNodeIds = emptySet()
        )
        for ((nodeId, expectedKindStr) in treeCase["expectedUnseenKinds"]!!.jsonObject) {
            val expected = when (expectedKindStr.jsonPrimitive.content) {
                "direct" -> SidebarUnseenKind.DIRECT
                "descendant" -> SidebarUnseenKind.DESCENDANT
                else -> error("Unknown unseen kind $expectedKindStr")
            }
            assertEquals("Mismatch for $nodeId (present: $unseenKinds)", expected, unseenKinds[nodeId])
        }

        // WorkspaceScope tests
        val tripsScope = WorkspaceScope("trips/README.md")
        assertTrue(tripsScope.contains("trips/athens.md"))
        assertFalse(tripsScope.contains("trips-old/x.md"))
        assertEquals("Athens", tripsScope.relativeBreadcrumb("trips/athens/hotels.md", index))
        assertEquals("Trips \u203A Athens", WorkspaceScope.home.relativeBreadcrumb("trips/athens/hotels.md", index))
    }

    @Test
    fun `household roster formatting, disambiguation, presence deduplication, and note changes line diff`() {
        val m1 = HouseholdMember(
            id = "11111111-1111-4111-8111-111111111111",
            name = "Pablo",
            detail = "Phone",
            active = true,
            endpoints = listOf("ep-pablo")
        )
        val m2 = HouseholdMember(
            id = "22222222-2222-4222-8222-222222222222",
            name = "Elena",
            detail = "iPhone",
            active = true,
            endpoints = listOf("ep-elena-1")
        )
        val m3 = HouseholdMember(
            id = "33333333-3333-4333-8333-333333333333",
            name = "Elena",
            detail = "iPad",
            active = true,
            endpoints = listOf("ep-elena-2")
        )
        val roster = HouseholdRoster(currentMemberId = m1.id, members = listOf(m1, m2, m3))

        assertEquals("[@Pablo](household-member:11111111-1111-4111-8111-111111111111)", m1.reference)
        assertEquals("Pablo", m1.choiceLabel(roster))
        assertEquals("Elena (iPhone)", m2.choiceLabel(roster))
        assertEquals("Elena (iPad)", m3.choiceLabel(roster))

        val deduplicated = roster.deduplicatedPresence(
            rawPeers = listOf(
                PresenceInput(endpoint = "ep-pablo", name = "Pablo", editing = true, selectionStart = 0, selectionEnd = 0),
                PresenceInput(endpoint = "ep-elena-1", name = "Elena", editing = false, selectionStart = 1, selectionEnd = 4),
                PresenceInput(endpoint = "ep-elena-1", name = "Elena", editing = true, selectionStart = 2, selectionEnd = 2)
            )
        )
        assertEquals(1, deduplicated.size)
        assertEquals(m2.id, deduplicated[0].endpoint)
        assertTrue(deduplicated[0].editing)

        val hunks = NoteLineDiff.hunks(
            previous = "# Kitchen\n- [ ] Milk\n- [ ] Eggs\nDone",
            current = "# Kitchen\n- [x] Milk\n- [ ] Eggs\n- [ ] Bread\nDone"
        )
        assertTrue(hunks.isNotEmpty())
        assertTrue(hunks.first().lines.any { it.kind == NoteDiffLineKind.ADDED && it.text == "- [ ] Bread" })

        val today = LocalDate.of(2026, 12, 14)
        val todayMs = today.atTime(10, 0).toInstant(ZoneOffset.UTC).toEpochMilli()
        val entries = listOf(
            NoteChangeEntry.from(
                change = NoteChangeInput(
                    id = "c1",
                    timestampMs = todayMs,
                    agentSessionId = "sess-1",
                    agentSessionTitle = "Grocery Helper",
                    markdown = "Oat milk",
                    previousMarkdown = "Milk"
                ),
                isCurrent = true,
                localDisplayName = "Pablo",
                roster = roster
            ),
            NoteChangeEntry.from(
                change = NoteChangeInput(
                    id = "c2",
                    timestampMs = today.minusDays(1).atTime(9, 0).toInstant(ZoneOffset.UTC).toEpochMilli(),
                    authorId = m2.id,
                    markdown = "B",
                    previousMarkdown = "A"
                ),
                isCurrent = false,
                localDisplayName = "Pablo",
                roster = roster
            )
        )
        assertEquals("Agent \u00B7 Grocery Helper", entries[0].displayAuthorLabel)
        assertEquals("Elena", entries[1].displayAuthorLabel)

        val groups = NoteChangeDayGroup.group(entries, now = Instant.ofEpochMilli(todayMs), zoneId = ZoneOffset.UTC)
        assertEquals(listOf("Today", "Yesterday"), groups.map { it.title })
    }

    @Test
    fun `quick open ranking, two-line tag-skipping preview, and stores work cleanly`() {
        val texts = mapOf(
            "README.md" to "# Home\n#tag-only\nActual welcome preview.",
            "trips/athens.md" to "# Athens Plan\nBook ferry tickets.",
            "trips/crete.md" to "# Crete Summer\nChania harbor stay."
        )
        val modified = mapOf(
            "README.md" to 100L,
            "trips/athens.md" to 200L,
            "trips/crete.md" to 150L
        )
        val index = WorkspaceIndex.build(
            paths = texts.keys.toList(),
            textForPath = { p -> texts[p].orEmpty() },
            modifiedAtMsForPath = { p -> modified[p] ?: 0L },
            zoneId = ZoneOffset.UTC
        )
        val readme = index.entry("README.md")!!
        val readmePreview = readme.preview.orEmpty()
        assertFalse(readmePreview.contains("#tag-only"))
        assertTrue(readmePreview.contains("Actual welcome preview."))

        val ranked = QuickOpenRanker.rank(
            rawQuery = "ath",
            entries = index.entries,
            history = mapOf("trips/athens.md" to QuickOpenHistoryEntry(openCount = 3, lastOpenedAtMs = 250L))
        )
        assertTrue(ranked.first().kind is QuickOpenItem.Kind.Note)
        assertEquals("trips/athens.md", ranked.first().notePath)

        val tmpDir = createTempDir("spiti-quickopen-")
        try {
            val recent = RecentSearchesStore(tmpDir)
            recent.record(
                RecentSearchEntry(
                    summary = "ath",
                    query = "ath",
                    filter = io.f7z.spiti.domain.views.FilterGroup()
                )
            )
            assertEquals(1, RecentSearchesStore(tmpDir).entries.size)
        } finally {
            tmpDir.deleteRecursively()
        }
    }

    private fun decodeCorpusView(obj: JsonObject): WorkspaceView {
        val filterObj = obj["where"] ?: obj["filter"]
        val filter = if (filterObj is JsonObject && "match" in filterObj) {
            decodeCorpusFilterGroup(filterObj)
        } else {
            io.f7z.spiti.domain.views.ViewQueryWire.decodeFilter(filterObj)
        }
        val withoutFilter = JsonObject(obj - "filter" - "where")
        return SettingsNode.settingsJson.decodeFromJsonElement(WorkspaceView.serializer(), withoutFilter)
            .copy(filter = filter)
    }

    private fun decodeCorpusFilterGroup(obj: JsonObject): io.f7z.spiti.domain.views.FilterGroup {
        val match = SettingsNode.settingsJson.decodeFromJsonElement(
            io.f7z.spiti.domain.views.FilterMatchMode.serializer(),
            obj.getValue("match"),
        )
        val children = obj["children"]?.jsonArray.orEmpty().map { childElem ->
            val childObj = childElem.jsonObject
            when {
                "rule" in childObj -> {
                    val ruleObj = childObj.getValue("rule").jsonObject.getValue("_0").jsonObject
                    val fieldElem = ruleObj.getValue("field")
                    val field = when (fieldElem) {
                        is JsonPrimitive -> io.f7z.spiti.domain.views.FilterField.fromRawString(fieldElem.content)
                        is JsonObject -> io.f7z.spiti.domain.views.FilterField.Property(fieldElem.getValue("key").jsonPrimitive.content)
                        else -> error("Unexpected field: $fieldElem")
                    }
                    val op = SettingsNode.settingsJson.decodeFromJsonElement(
                        io.f7z.spiti.domain.views.FilterOperator.serializer(),
                        ruleObj.getValue("op"),
                    )
                    val valueObj = ruleObj.getValue("value").jsonObject
                    val value = when {
                        "string" in valueObj -> io.f7z.spiti.domain.views.FilterValue.Str(
                            valueObj.getValue("string").jsonObject.getValue("_0").jsonPrimitive.content
                        )
                        "stringList" in valueObj -> io.f7z.spiti.domain.views.FilterValue.StringList(
                            valueObj.getValue("stringList").jsonObject.getValue("_0").jsonArray.map { it.jsonPrimitive.content }
                        )
                        "date" in valueObj -> {
                            val dateObj = valueObj.getValue("date").jsonObject.getValue("_0").jsonObject
                            val dateVal = when {
                                "relativeDays" in dateObj -> io.f7z.spiti.domain.views.FilterDateValue.RelativeDays(
                                    dateObj.getValue("relativeDays").jsonObject.getValue("_0").jsonPrimitive.int
                                )
                                "absolute" in dateObj -> io.f7z.spiti.domain.views.FilterDateValue.Absolute(
                                    dateObj.getValue("absolute").jsonObject.getValue("_0").jsonPrimitive.content
                                )
                                else -> error("Unexpected date value: $dateObj")
                            }
                            io.f7z.spiti.domain.views.FilterValue.DateVal(dateVal)
                        }
                        else -> io.f7z.spiti.domain.views.FilterValue.None
                    }
                    io.f7z.spiti.domain.views.FilterNode.Rule(
                        io.f7z.spiti.domain.views.FilterRule(
                            id = ruleObj.getValue("id").jsonPrimitive.content,
                            field = field,
                            op = op,
                            value = value,
                        )
                    )
                }
                "group" in childObj -> io.f7z.spiti.domain.views.FilterNode.Group(
                    decodeCorpusFilterGroup(childObj.getValue("group").jsonObject.getValue("_0").jsonObject)
                )
                else -> error("Unexpected filter child: $childObj")
            }
        }
        return io.f7z.spiti.domain.views.FilterGroup(
            id = obj["id"]?.jsonPrimitive?.content ?: "where",
            match = match,
            children = children,
        )
    }

    // MARK: - T017 Invites & deep links fixture tests

    @Test
    fun `invites and note deep links fixture validates invite, pair, clipboard extraction, and spiti note URLs`() {
        val fixture = readFixtureJson("views/invites-links-cases.json")

        for (cElem in fixture["inviteAndPairCases"]!!.jsonArray) {
            val c = cElem.jsonObject
            val raw = c["raw"]!!.jsonPrimitive.content
            val expectedKind = c["expectedKind"]?.takeIf { it !is JsonNull }?.jsonPrimitive?.contentOrNull
            val parsed = NotesInviteLinkParser.parse(raw)
            when (expectedKind) {
                null -> assertNull("Expected null for $raw", parsed)
                "groupInvite" -> {
                    val inv = parsed as ParsedSpitiLink.GroupInvite
                    assertEquals(c["expectedToken"]!!.jsonPrimitive.content, inv.token)
                    assertEquals(c["expectedHttps"]!!.jsonPrimitive.content, inv.canonicalHttpsUrl)
                    assertEquals(c["expectedDeepLink"]!!.jsonPrimitive.content, inv.deepLinkUrl)
                }
                "devicePairing" -> {
                    val pair = parsed as ParsedSpitiLink.DevicePairing
                    assertEquals(c["expectedToken"]!!.jsonPrimitive.content, pair.token)
                    assertEquals(c["expectedHttps"]!!.jsonPrimitive.content, pair.canonicalHttpsUrl)
                    assertEquals(c["expectedDeepLink"]!!.jsonPrimitive.content, pair.deepLinkUrl)
                }
                else -> error("Unexpected kind $expectedKind")
            }
        }

        for (clipElem in fixture["clipboardExtractCases"]!!.jsonArray) {
            val c = clipElem.jsonObject
            val expected = c["expectedUrl"]?.takeIf { it !is JsonNull }?.jsonPrimitive?.contentOrNull
            assertEquals(expected, NotesInviteLinkParser.extractInviteOrPairUrl(c["text"]!!.jsonPrimitive.content))
        }

        for (noteElem in fixture["noteDeepLinkCases"]!!.jsonArray) {
            val c = noteElem.jsonObject
            if ("rawUrl" in c) {
                assertNull(NotesInviteLinkParser.parseNoteDeepLink(c["rawUrl"]!!.jsonPrimitive.content))
            } else {
                val groupId = c["groupId"]?.takeIf { it !is JsonNull }?.jsonPrimitive?.contentOrNull
                val path = c["path"]!!.jsonPrimitive.content
                val itemId = c["itemId"]?.takeIf { it !is JsonNull }?.jsonPrimitive?.contentOrNull
                val built = NotesInviteLinkParser.buildNoteDeepLinkUrl(groupId, path, itemId)
                assertEquals(c["expectedUrl"]!!.jsonPrimitive.content, built)
                val parsed = NotesInviteLinkParser.parseNoteDeepLink(built!!)
                assertNotNull(parsed)
                assertEquals(groupId, parsed!!.groupId)
                assertEquals(path, parsed.path)
                assertEquals(itemId, parsed.itemId)
            }
        }
    }

    // MARK: - T018 Household Agent signing & SSE fixture tests

    @Test
    fun `agent Ed25519 signing fixture matches household-agent canonical payload and JVM crypto verify`() {
        val fixture = readFixtureJson("agent/signing-cases.json")
        val testKeyObj = fixture["testKey"]!!.jsonObject
        val pkcs8Bytes = hexToBytes(testKeyObj["pkcs8DerHex"]!!.jsonPrimitive.content)
        val endpointId = testKeyObj["endpointId"]!!.jsonPrimitive.content

        val keyFactory = KeyFactory.getInstance("Ed25519")
        val privateKey = keyFactory.generatePrivate(PKCS8EncodedKeySpec(pkcs8Bytes))
        val spkiPrefix = hexToBytes("302a300506032b6570032100")
        val publicKey = keyFactory.generatePublic(X509EncodedKeySpec(spkiPrefix + hexToBytes(endpointId)))

        val signer = object : AgentAuthSigner {
            override val endpointId: String = endpointId
            override fun sign(payload: ByteArray): ByteArray {
                val sig = Signature.getInstance("Ed25519")
                sig.initSign(privateKey)
                sig.update(payload)
                return sig.sign()
            }
        }

        for (caseElem in fixture["cases"]!!.jsonArray) {
            val c = caseElem.jsonObject
            val name = c["name"]!!.jsonPrimitive.content
            val method = c["method"]!!.jsonPrimitive.content
            val baseUrl = c["baseUrl"]?.takeIf { it !is JsonNull }?.jsonPrimitive?.contentOrNull
            val rawPathOrUrl = c["rawPathOrUrl"]!!.jsonPrimitive.content
            val groupId = c["groupId"]!!.jsonPrimitive.content
            val ts = c["timestampSeconds"]!!.jsonPrimitive.long
            val bodyBytes = c["body"]!!.jsonPrimitive.content.toByteArray(StandardCharsets.UTF_8)

            assertEquals(
                "Route path mismatch in $name",
                c["expectedRoutePathAndQuery"]!!.jsonPrimitive.content,
                AgentAuthSigning.canonicalRoutePathAndQuery(rawPathOrUrl, baseUrl)
            )
            assertEquals(
                "SHA-256 mismatch in $name",
                c["expectedBodySha256Hex"]!!.jsonPrimitive.content,
                AgentAuthSigning.sha256Hex(bodyBytes)
            )
            val payloadBytes = AgentAuthSigning.canonicalPayload(method, rawPathOrUrl, groupId, ts, bodyBytes, baseUrl)
            assertEquals(
                "Canonical payload mismatch in $name",
                c["expectedCanonicalPayload"]!!.jsonPrimitive.content,
                String(payloadBytes, StandardCharsets.UTF_8)
            )

            val headers = AgentAuthSigning.buildAuthHeaders(method, rawPathOrUrl, groupId, bodyBytes, signer, ts, baseUrl)
            assertEquals(groupId.lowercase(Locale.ROOT), headers[AgentAuthSigning.HEADER_GROUP])
            assertEquals(endpointId, headers[AgentAuthSigning.HEADER_ENDPOINT])
            assertEquals(ts.toString(), headers[AgentAuthSigning.HEADER_TIMESTAMP])
            assertEquals(
                "Signature mismatch in $name",
                c["expectedSignatureBase64Url"]!!.jsonPrimitive.content,
                headers[AgentAuthSigning.HEADER_SIGNATURE]
            )

            val sigRaw = Base64.getUrlDecoder().decode(headers[AgentAuthSigning.HEADER_SIGNATURE]!!)
            val verifier = Signature.getInstance("Ed25519")
            verifier.initVerify(publicKey)
            verifier.update(payloadBytes)
            assertTrue("Ed25519 verify failed in $name", verifier.verify(sigRaw))
        }
    }

    @Test
    fun `agent SSE parser fixture handles keepalive, multi-byte UTF-8 chunks, lastEventSeq, and all 7 events`() {
        val rawText = readFixtureText("agent/sse-stream-sample.txt")
        val rawBytes = rawText.toByteArray(StandardCharsets.UTF_8)
        val expectedObj = readFixtureJson("agent/sse-expected.json")

        val parser = AgentSseParser()
        val actual = mutableListOf<AgentStreamEvent>()
        for (b in rawBytes) {
            parser.feedByte(b)?.let { actual.add(it) }
        }
        parser.finish()?.let { actual.add(it) }

        assertEquals(expectedObj["expectedLastEventSeq"]!!.jsonPrimitive.int, parser.lastEventSeq)
        val expectedArr = expectedObj["expectedEvents"]!!.jsonArray
        assertEquals(expectedArr.size, actual.size)

        expectedArr.forEachIndexed { idx, elem ->
            val e = elem.jsonObject
            val evt = actual[idx]
            when (val type = e["type"]!!.jsonPrimitive.content) {
                "turn_started" -> assertEquals(
                    AgentStreamEvent.TurnStarted(e["seq"]!!.jsonPrimitive.int, e["turnId"]!!.jsonPrimitive.content),
                    evt
                )
                "text_delta" -> assertEquals(
                    AgentStreamEvent.TextDelta(
                        e["seq"]!!.jsonPrimitive.int,
                        e["turnId"]!!.jsonPrimitive.content,
                        e["delta"]!!.jsonPrimitive.content
                    ),
                    evt
                )
                "activity" -> assertEquals(
                    AgentStreamEvent.Activity(
                        seq = e["seq"]!!.jsonPrimitive.int,
                        turnId = e["turnId"]!!.jsonPrimitive.content,
                        item = AgentActivityItem(
                            id = e["activityId"]!!.jsonPrimitive.content,
                            kind = AgentActivityItem.Kind.fromRaw(e["kind"]!!.jsonPrimitive.content),
                            label = e["label"]!!.jsonPrimitive.content,
                            notePath = e["notePath"]?.jsonPrimitive?.contentOrNull,
                            state = AgentActivityItem.State.fromRaw(e["state"]!!.jsonPrimitive.content)
                        )
                    ),
                    evt
                )
                "note_link" -> assertEquals(
                    AgentStreamEvent.NoteLink(
                        seq = e["seq"]!!.jsonPrimitive.int,
                        turnId = e["turnId"]!!.jsonPrimitive.content,
                        path = e["path"]!!.jsonPrimitive.content,
                        action = e["action"]!!.jsonPrimitive.content
                    ),
                    evt
                )
                "turn_completed" -> assertEquals(
                    AgentStreamEvent.TurnCompleted(
                        seq = e["seq"]!!.jsonPrimitive.int,
                        turnId = e["turnId"]!!.jsonPrimitive.content,
                        title = e["title"]?.jsonPrimitive?.contentOrNull,
                        editedPaths = e["editedPaths"]!!.jsonArray.map { it.jsonPrimitive.content }
                    ),
                    evt
                )
                "turn_stopped" -> assertEquals(
                    AgentStreamEvent.TurnStopped(e["seq"]!!.jsonPrimitive.int, e["turnId"]!!.jsonPrimitive.content),
                    evt
                )
                "turn_failed" -> assertEquals(
                    AgentStreamEvent.TurnFailed(
                        seq = e["seq"]!!.jsonPrimitive.int,
                        turnId = e["turnId"]!!.jsonPrimitive.content,
                        errorCode = e["errorCode"]!!.jsonPrimitive.content,
                        message = e["message"]!!.jsonPrimitive.content
                    ),
                    evt
                )
                else -> error("Unknown expected SSE type $type")
            }
        }
    }
}

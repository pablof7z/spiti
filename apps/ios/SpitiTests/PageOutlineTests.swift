import NotesPeer
import XCTest
@testable import Spiti

final class PageOutlineTests: XCTestCase {

    // MARK: - User Story 1: Canonical Bulk Descendant Creation

    func testCanonicalPath1ReadmeBulkCreation() {
        let rootPath = "path1/README.md"
        let initialFiles: [String: String] = [
            rootPath: "# Path 1\n",
        ]
        let snapshot = PageOutlineEngine.hydrate(
            rootPath: rootPath,
            existingPaths: Set(initialFiles.keys),
            textForPath: { initialFiles[$0] ?? "" }
        )

        let outline = """
        # Path 1

        This is a list of things

        * item 1
        * item 2
          * child 1
            Some content on child 1

            * child 1.1
            * child 1.2

            Some more content that goes on child 1
          * child 2
        * item 3

        This is the last line of /path1/README.md
        """

        let plan = PageOutlineEngine.planCommit(
            buffer: outline,
            snapshot: snapshot,
            existingPaths: Set(initialFiles.keys),
            textForPath: { initialFiles[$0] ?? "" }
        )

        XCTAssertTrue(plan.rootChanged)
        XCTAssertEqual(Set(plan.createdPaths), ["path1/item-2.md", "path1/item-2/child-1.md"])
        XCTAssertTrue(plan.updatedPaths.isEmpty)
        XCTAssertEqual(Set(plan.writes.keys), ["path1/README.md", "path1/item-2.md", "path1/item-2/child-1.md"])

        XCTAssertEqual(
            plan.writes["path1/README.md"],
            """
            # Path 1

            This is a list of things

            * item 1
            * [item 2](item-2.md)
            * item 3

            This is the last line of /path1/README.md
            """
        )

        XCTAssertEqual(
            plan.writes["path1/item-2.md"],
            """
            # item 2

            * [child 1](item-2/child-1.md)
            * child 2

            """
        )

        XCTAssertEqual(
            plan.writes["path1/item-2/child-1.md"],
            """
            # child 1

            Some content on child 1

            * child 1.1
            * child 1.2

            Some more content that goes on child 1

            """
        )
    }

    func testLeafParentUsesOptionACompanionDirectory() {
        let rootPath = "trips/greece.md"
        let files = [rootPath: "# Greece\n"]
        let snapshot = PageOutlineEngine.hydrate(
            rootPath: rootPath,
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )

        let outline = """
        # Greece

        * Athens
          * Acropolis
          * Plaka
        * Santorini
        """

        let plan = PageOutlineEngine.planCommit(
            buffer: outline,
            snapshot: snapshot,
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )

        XCTAssertEqual(plan.createdPaths, ["trips/greece/athens.md"])
        XCTAssertEqual(
            plan.writes[rootPath],
            """
            # Greece

            * [Athens](greece/athens.md)
            * Santorini
            """
        )
        XCTAssertEqual(
            plan.writes["trips/greece/athens.md"],
            """
            # Athens

            * Acropolis
            * Plaka

            """
        )
    }

    func testChecklistsOrderedListsAndDashBulletsPreserveMarkers() {
        let rootPath = "README.md"
        let files = [rootPath: "# Plan\n"]
        let snapshot = PageOutlineEngine.hydrate(
            rootPath: rootPath,
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )

        let outline = """
        # Plan

        - [ ] Book flights
          Compare airlines
        - [x] Pick dates
          June 10 to June 20
        1. Phase one
          - Prep list
        - Dash parent
          Details here
        """

        let plan = PageOutlineEngine.planCommit(
            buffer: outline,
            snapshot: snapshot,
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )

        XCTAssertEqual(
            Set(plan.createdPaths),
            ["book-flights.md", "pick-dates.md", "phase-one.md", "dash-parent.md"]
        )
        XCTAssertEqual(
            plan.writes[rootPath],
            """
            # Plan

            - [ ] [Book flights](book-flights.md)
            - [x] [Pick dates](pick-dates.md)
            1. [Phase one](phase-one.md)
            - [Dash parent](dash-parent.md)
            """
        )
    }

    func testFourSpaceTabIndentAndFencedCodeBlockPreservation() {
        let rootPath = "README.md"
        let files = [rootPath: "# Dev\n"]
        let snapshot = PageOutlineEngine.hydrate(
            rootPath: rootPath,
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )

        let outline = """
        # Dev

        * Setup
            ```bash
            * not a bullet inside code
              echo "indented"
            ```
            Done.
        * Tabbed
        \t* Nested via tab
        \t\tParagraph under tab
        """

        let plan = PageOutlineEngine.planCommit(
            buffer: outline,
            snapshot: snapshot,
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )

        XCTAssertEqual(Set(plan.createdPaths), ["setup.md", "tabbed.md", "tabbed/nested-via-tab.md"])
        XCTAssertEqual(
            plan.writes["setup.md"],
            """
            # Setup

            ```bash
            * not a bullet inside code
              echo "indented"
            ```
            Done.

            """
        )
        XCTAssertEqual(
            plan.writes["tabbed/nested-via-tab.md"],
            """
            # Nested via tab

            Paragraph under tab

            """
        )
    }

    func testDuplicateSiblingTitlesAllocateUniquePathsAndSkipInvalidTargets() {
        let rootPath = "README.md"
        let files: [String: String] = [
            rootPath: "# Home\n\n* [Alex](people/alex.md)\n* [CRM Note](crm/plan.md)\n",
            "people/alex.md": "---\ntype: contact\n---\n# Alex\nContact body stays untouched\n",
            "crm/plan.md": "# CRM Note\nNon-contact under crm/ hydrates normally\n",
        ]
        let snapshot = PageOutlineEngine.hydrate(
            rootPath: rootPath,
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )

        XCTAssertFalse(snapshot.initialBuffer.contains("Contact body stays untouched"))
        XCTAssertTrue(snapshot.initialBuffer.contains("Non-contact under crm/ hydrates normally"))

        let outline = """
        # Home

        * Notes
          First notes body
        * Notes
          Second notes body
        * [Apple](https://apple.com)
          External link child stays inline
        * [Alex](people/alex.md)
          Contact link child stays inline
        * [CRM Note](crm/plan.md)
          Updated non-contact CRM folder body
        * 
          Empty bullet child stays inline
        """

        let plan = PageOutlineEngine.planCommit(
            buffer: outline,
            snapshot: snapshot,
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )

        XCTAssertEqual(plan.createdPaths, ["notes.md", "notes-2.md"])
        XCTAssertTrue(plan.writes[rootPath]?.contains("* [Notes](notes.md)") == true)
        XCTAssertTrue(plan.writes[rootPath]?.contains("* [Notes](notes-2.md)") == true)
        XCTAssertTrue(plan.writes[rootPath]?.contains("* [Apple](https://apple.com)\n  External link child stays inline") == true)
        XCTAssertTrue(plan.writes[rootPath]?.contains("* [Alex](people/alex.md)\n  Contact link child stays inline") == true)
        XCTAssertNil(plan.writes["people/alex.md"])
        XCTAssertTrue(plan.writes["crm/plan.md"]?.contains("Updated non-contact CRM folder body") == true)
    }

    // MARK: - User Story 2: Round-Trip Hydration, Frontmatter, Renames, Cycles

    func testHydrateRoundTripIsNoOpWhenUnchangedAndPreservesFrontmatter() {
        let files: [String: String] = [
            "path1/README.md": """
            ---
            pinned: true
            ---
            # Path 1

            * item 1
            * [item 2](item-2.md)
            * item 3
            """,
            "path1/item-2.md": """
            ---
            icon: 🏠
            due: 2027-01-15
            ---
            # item 2

            * [child 1](item-2/child-1.md)
            * child 2
            """,
            "path1/item-2/child-1.md": """
            # child 1

            Some content on child 1

            * child 1.1
            * child 1.2

            Some more content that goes on child 1
            """,
        ]

        let snapshot = PageOutlineEngine.hydrate(
            rootPath: "path1/README.md",
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )

        // Leading # item 2 and # child 1 are omitted from the indented outline; frontmatter is not leaked.
        XCTAssertFalse(snapshot.initialBuffer.contains("icon: 🏠"))
        XCTAssertFalse(snapshot.initialBuffer.contains("pinned: true"))
        XCTAssertFalse(snapshot.initialBuffer.contains("# item 2"))
        XCTAssertFalse(snapshot.initialBuffer.contains("# child 1"))
        XCTAssertTrue(snapshot.initialBuffer.contains("    Some content on child 1"))
        XCTAssertTrue(snapshot.initialBuffer.contains("    * child 1.1"))
        XCTAssertTrue(snapshot.initialBuffer.contains("  * child 2"))

        // Closing without edits produces zero writes.
        let noop = PageOutlineEngine.planCommit(
            buffer: snapshot.initialBuffer,
            snapshot: snapshot,
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )
        XCTAssertTrue(noop.isEmpty)

        // Editing child 1, renaming item 2, and expanding child 2 into a new page preserves frontmatter & canonical paths.
        var edited = snapshot.initialBuffer
        edited = edited.replacingOccurrences(of: "[item 2](item-2.md)", with: "[Kitchen](item-2.md)")
        edited = edited.replacingOccurrences(of: "Some content on child 1", with: "Updated child 1 prose")
        edited = edited.replacingOccurrences(of: "  * child 2", with: "  * child 2\n    Child 2 body")

        let commit = PageOutlineEngine.planCommit(
            buffer: edited,
            snapshot: snapshot,
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )

        XCTAssertEqual(commit.createdPaths, ["path1/item-2/child-2.md"])
        XCTAssertEqual(Set(commit.updatedPaths), ["path1/item-2.md", "path1/item-2/child-1.md"])
        XCTAssertTrue(commit.writes["path1/README.md"]?.hasPrefix("---\npinned: true\n---\n") == true)
        XCTAssertTrue(commit.writes["path1/README.md"]?.contains("* [Kitchen](item-2.md)") == true)
        XCTAssertTrue(commit.writes["path1/item-2.md"]?.contains("icon: 🏠") == true)
        XCTAssertTrue(commit.writes["path1/item-2.md"]?.contains("due: 2027-01-15") == true)
        XCTAssertTrue(commit.writes["path1/item-2.md"]?.contains("# Kitchen") == true)
        XCTAssertTrue(commit.writes["path1/item-2.md"]?.contains("* [child 2](item-2/child-2.md)") == true)
        XCTAssertTrue(commit.writes["path1/item-2/child-1.md"]?.contains("Updated child 1 prose") == true)
        XCTAssertEqual(commit.writes["path1/item-2/child-2.md"], "# child 2\n\nChild 2 body\n")
    }

    func testHydrateStripsMatchingImplicitPlainTitleAndRestoresOnCommit() {
        let files: [String: String] = [
            "README.md": "Household Home\n\n* [Linked note](linked-note.md)\n",
            "linked-note.md": "Linked note\nOpens directly from README.\n",
        ]
        let snapshot = PageOutlineEngine.hydrate(
            rootPath: "README.md",
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )
        XCTAssertEqual(
            snapshot.initialBuffer,
            "Household Home\n\n* [Linked note](linked-note.md)\n  Opens directly from README.\n"
        )
        let noop = PageOutlineEngine.planCommit(
            buffer: snapshot.initialBuffer,
            snapshot: snapshot,
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )
        XCTAssertTrue(noop.isEmpty)
    }

    func testClearingHydratedChildBodyIsNonDestructive() {
        let files: [String: String] = [
            "README.md": "# Root\n\n* [Alpha](alpha.md)\n",
            "alpha.md": "---\nicon: ⭐\n---\n# Alpha\n\nBody text\n",
        ]
        let snapshot = PageOutlineEngine.hydrate(
            rootPath: "README.md",
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )
        let cleared = "# Root\n\n* [Alpha](alpha.md)\n"
        let plan = PageOutlineEngine.planCommit(
            buffer: cleared,
            snapshot: snapshot,
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )
        XCTAssertEqual(plan.updatedPaths, ["alpha.md"])
        XCTAssertEqual(plan.writes["alpha.md"], "---\nicon: ⭐\n---\n# Alpha\n")
    }

    func testHydrateHandlesCyclesAndDuplicateLinksSafely() {
        let files: [String: String] = [
            "a.md": "# A\n\n* [B](b.md)\n* [B again](b.md)\n",
            "b.md": "# B\n\n* [Back to A](a.md)\n* Leaf\n",
        ]
        let snapshot = PageOutlineEngine.hydrate(
            rootPath: "a.md",
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )
        // First occurrence of b.md expands once; cycle to a.md and second occurrence stay collapsed.
        XCTAssertTrue(snapshot.initialBuffer.contains("  * [Back to A](a.md)"))
        XCTAssertTrue(snapshot.initialBuffer.contains("  * Leaf"))
        XCTAssertTrue(snapshot.initialBuffer.contains("* [B again](b.md)"))

        let noop = PageOutlineEngine.planCommit(
            buffer: snapshot.initialBuffer,
            snapshot: snapshot,
            existingPaths: Set(files.keys),
            textForPath: { files[$0] ?? "" }
        )
        XCTAssertTrue(noop.isEmpty)
    }

    // MARK: - User Story 3: NoteMarkdown Continuation Prose Indent & Return

    func testIndentAndReturnPreserveContinuationProseInOutlineMode() {
        let initial = "* child 1\nSome content"
        let doc = NoteMarkdown(initial)
        let line2Pos = ("* child 1\n" as NSString).length

        // Indent non-list line
        let indented = doc.indentEdit(outdent: false, at: NSRange(location: line2Pos, length: 0), includeNonListLines: true)
        XCTAssertNotNil(indented)
        let afterIndent = (initial as NSString).replacingCharacters(in: indented!.range, with: indented!.replacement)
        XCTAssertEqual(afterIndent, "* child 1\n  Some content")

        // Return on indented continuation prose preserves leading spaces
        let doc2 = NoteMarkdown(afterIndent)
        let endLoc = (afterIndent as NSString).length
        let ret = doc2.returnEdit(at: NSRange(location: endLoc, length: 0), preserveParagraphIndent: true)
        XCTAssertNotNil(ret)
        let afterReturn = (afterIndent as NSString).replacingCharacters(in: ret!.range, with: ret!.replacement)
        XCTAssertEqual(afterReturn, "* child 1\n  Some content\n  ")

        // Return on whitespace-only indented line steps outdent cleanly
        let doc3 = NoteMarkdown(afterReturn)
        let retEmpty = doc3.returnEdit(at: NSRange(location: (afterReturn as NSString).length, length: 0), preserveParagraphIndent: true)
        XCTAssertNotNil(retEmpty)
        let afterStepOut = (afterReturn as NSString).replacingCharacters(in: retEmpty!.range, with: retEmpty!.replacement)
        XCTAssertEqual(afterStepOut, "* child 1\n  Some content\n")

        // Outdent non-list line
        let out = doc2.indentEdit(outdent: true, at: NSRange(location: endLoc, length: 0), includeNonListLines: true)
        XCTAssertNotNil(out)
        let afterOutdent = (afterIndent as NSString).replacingCharacters(in: out!.range, with: out!.replacement)
        XCTAssertEqual(afterOutdent, "* child 1\nSome content")
    }

    // MARK: - User Story 4: WorkspaceStore Atomic Commit, Conflicts & Save Failure Recovery

    @MainActor
    func testWorkspaceStoreAtomicOutlineCommitConflictAndFailureRecovery() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        var shouldFail = false
        let store = try WorkspaceStore(rootDirectory: dir) { _ in
            if shouldFail { throw WorkspaceError.Save }
        }
        let memberID = UUID()
        store.setReviewRoster(HouseholdRoster(
            currentMemberID: memberID,
            members: [HouseholdMember(id: memberID, name: "Pablo", detail: "", active: true)]
        ))
        store.edit("path1/README.md", text: "# Path 1\n")

        let snapshot = PageOutlineEngine.hydrate(
            rootPath: "path1/README.md",
            existingPaths: Set(store.paths),
            textForPath: { store.text(for: $0) }
        )
        let outline = """
        # Path 1

        * item 1
        * item 2
          * child 1
            Details on child 1
          * child 2
        """
        let plan = PageOutlineEngine.planCommit(
            buffer: outline,
            snapshot: snapshot,
            existingPaths: Set(store.paths),
            textForPath: { store.text(for: $0) },
            creatorReference: store.roster?.currentMember?.reference
        )

        // 1. Injected save failure preserves existing store cleanly without partial writes
        shouldFail = true
        let failed = store.applyOutlineCommit(writes: plan.writes, expectedSources: snapshot.originalSources)
        if case .failed = failed {} else { XCTFail("Expected .failed, got \(failed)") }
        XCTAssertFalse(store.exists("path1/item-2.md"))
        XCTAssertFalse(store.exists("path1/item-2/child-1.md"))

        // 2. Retry succeeds atomically and stamps Created by on new files
        shouldFail = false
        let committed = store.applyOutlineCommit(writes: plan.writes, expectedSources: snapshot.originalSources)
        XCTAssertEqual(committed, OutlineCommitResult.committed(createdCount: 2, updatedCount: 1))
        XCTAssertTrue(store.exists("path1/item-2.md"))
        XCTAssertTrue(store.exists("path1/item-2/child-1.md"))
        XCTAssertEqual(NoteDocument(store.text(for: "path1/item-2.md")).createdBy, store.roster?.currentMember?.reference)

        // Survives store reopen from SQLite
        let reopened = try WorkspaceStore(rootDirectory: dir)
        XCTAssertTrue(reopened.exists("path1/item-2.md"))
        XCTAssertTrue(reopened.exists("path1/item-2/child-1.md"))
        XCTAssertTrue(reopened.text(for: "path1/README.md").contains("* [item 2](item-2.md)"))

        // 3. External modification conflict detection & forced overwrite
        let snap2 = PageOutlineEngine.hydrate(
            rootPath: "path1/README.md",
            existingPaths: Set(store.paths),
            textForPath: { store.text(for: $0) }
        )
        let editedOutline = snap2.initialBuffer.replacingOccurrences(of: "Details on child 1", with: "Outline edit")
        // Simulate external edit while outline was open
        store.edit("path1/item-2/child-1.md", text: "# child 1\n\nExternal edit\n")

        let plan2 = PageOutlineEngine.planCommit(
            buffer: editedOutline,
            snapshot: snap2,
            existingPaths: Set(store.paths),
            textForPath: { store.text(for: $0) }
        )
        let conflict = store.applyOutlineCommit(writes: plan2.writes, expectedSources: snap2.originalSources)
        XCTAssertEqual(conflict, OutlineCommitResult.conflict(OutlineConflict(changedPaths: ["path1/item-2/child-1.md"])))
        XCTAssertTrue(store.text(for: "path1/item-2/child-1.md").contains("External edit"))

        let forced = store.applyOutlineCommit(
            writes: plan2.writes,
            expectedSources: snap2.originalSources,
            forceOverwriteConflicts: true
        )
        XCTAssertEqual(forced, OutlineCommitResult.committed(createdCount: 0, updatedCount: 1))
        XCTAssertTrue(store.text(for: "path1/item-2/child-1.md").contains("Outline edit"))
    }
}

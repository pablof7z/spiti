import Foundation
import XCTest
@testable import Spiti

final class WorkspaceScopeTests: XCTestCase {
    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    private func makeDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var comps = DateComponents(year: year, month: month, day: day, hour: 12)
        comps.calendar = calendar
        return calendar.date(from: comps)!
    }

    @MainActor
    private func makeTempStore() throws -> WorkspaceStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpitiScopeTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return try WorkspaceStore(rootDirectory: dir)
    }

    func testScopeNormalizationAndContainsBoundary() {
        XCTAssertTrue(WorkspaceScope.home.isHome)
        XCTAssertTrue(WorkspaceScope(rootPath: "").isHome)
        XCTAssertTrue(WorkspaceScope(rootPath: "/").isHome)
        XCTAssertTrue(WorkspaceScope(rootPath: "readme.md").isHome)
        XCTAssertTrue(WorkspaceScope.home.contains(path: "projects/house/electrical.md"))

        let projectsReadme = WorkspaceScope(rootPath: "projects/README.md")
        XCTAssertFalse(projectsReadme.isHome)
        XCTAssertEqual(projectsReadme.companionDirectory, "projects")
        XCTAssertTrue(projectsReadme.contains(path: "projects/README.md"))
        XCTAssertTrue(projectsReadme.contains(path: "PROJECTS/house.md"))
        XCTAssertTrue(projectsReadme.contains(path: "projects/house/electrical.md"))
        XCTAssertFalse(projectsReadme.contains(path: "projects-other/file.md"))
        XCTAssertFalse(projectsReadme.contains(path: "README.md"))

        let houseNote = WorkspaceScope(rootPath: "projects/house-construction.md")
        XCTAssertEqual(houseNote.companionDirectory, "projects/house-construction")
        XCTAssertTrue(houseNote.contains(path: "projects/house-construction.md"))
        XCTAssertTrue(houseNote.contains(path: "projects/house-construction/electrical.md"))
        XCTAssertFalse(houseNote.contains(path: "projects/house-construction-2.md"))
        XCTAssertFalse(houseNote.contains(path: "projects/kitchen.md"))
    }

    func testHeaderTitleUsesHeadingOrFilenameFallback() {
        let files: [String: String] = [
            "README.md": "# Casa Fernandez\nWelcome",
            "projects/house.md": "---\nicon: \"🏠\"\n---\n# House Construction\nDetails",
            "projects/scratch-pad.md": "---\ntags: [draft]\n---\n\n   ",
            "Archive/Journal/2026-12-09.md": "Last night I had my call with Stephen.\n\n- [ ] Need to book tickets for Nosara",
        ]
        let now = makeDate(2026, 12, 10)
        let index = WorkspaceIndex.build(
            paths: files.keys.sorted(),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { _ in now }
        )

        let homeTitle = WorkspaceScope.home.headerTitle(in: index, textForPath: { files[$0] ?? "" })
        XCTAssertEqual(homeTitle.title, "Casa Fernandez")
        XCTAssertFalse(homeTitle.isFilenameFallback)

        let untitledHome = WorkspaceScope.home.headerTitle(in: index, textForPath: { _ in "" })
        XCTAssertEqual(untitledHome.title, "Home")
        XCTAssertFalse(untitledHome.isFilenameFallback)

        let noteTitle = WorkspaceScope(rootPath: "projects/house.md")
            .headerTitle(in: index, textForPath: { files[$0] ?? "" })
        XCTAssertEqual(noteTitle.title, "House Construction")
        XCTAssertFalse(noteTitle.isFilenameFallback)

        let fallbackTitle = WorkspaceScope(rootPath: "projects/scratch-pad.md")
            .headerTitle(in: index, textForPath: { files[$0] ?? "" })
        XCTAssertEqual(fallbackTitle.title, "scratch-pad.md")
        XCTAssertTrue(fallbackTitle.isFilenameFallback)

        let untitledJournalHeader = WorkspaceScope(rootPath: "Archive/Journal/2026-12-09.md")
            .headerTitle(in: index, textForPath: { files[$0] ?? "" })
        XCTAssertEqual(untitledJournalHeader.title, "2026-12-09.md")
        XCTAssertTrue(untitledJournalHeader.isFilenameFallback)
        XCTAssertEqual(index.entry(forPath: "Archive/Journal/2026-12-09.md")?.title, "2026-12-09")
        XCTAssertEqual(
            index.todos.groups.first(where: { $0.pagePath == "Archive/Journal/2026-12-09.md" })?.title,
            "2026-12-09"
        )
    }

    func testRelativeBreadcrumbResolvesTitlesAndStripsActiveScopePrefix() {
        let files: [String: String] = [
            "README.md": "# Home",
            "projects/README.md": "# Projects",
            "projects/house-construction.md": "# House Construction",
            "projects/house-construction/electrical.md": "# Electrical",
            "projects/house-construction/electrical/panel.md": "# Main Panel",
            "trips/athens/README.md": "# Athens",
            "groceries.md": "# Groceries",
        ]
        let now = makeDate(2026, 12, 10)
        let index = WorkspaceIndex.build(
            paths: files.keys.sorted(),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { _ in now }
        )

        XCTAssertNil(WorkspaceScope.home.relativeBreadcrumb(for: "README.md", in: index))
        XCTAssertNil(WorkspaceScope.home.relativeBreadcrumb(for: "groceries.md", in: index))
        XCTAssertNil(WorkspaceScope.home.relativeBreadcrumb(for: "projects/README.md", in: index))
        XCTAssertEqual(
            WorkspaceScope.home.relativeBreadcrumb(for: "projects/house-construction.md", in: index),
            "Projects"
        )
        XCTAssertEqual(
            WorkspaceScope.home.relativeBreadcrumb(for: "projects/house-construction/electrical.md", in: index),
            "Projects › House Construction"
        )
        XCTAssertEqual(
            WorkspaceScope.home.relativeBreadcrumb(for: "trips/athens/README.md", in: index),
            "Trips"
        )

        let projectsScope = WorkspaceScope(rootPath: "projects/README.md")
        XCTAssertNil(projectsScope.relativeBreadcrumb(for: "projects/README.md", in: index))
        XCTAssertNil(projectsScope.relativeBreadcrumb(for: "projects/house-construction.md", in: index))
        XCTAssertEqual(
            projectsScope.relativeBreadcrumb(for: "projects/house-construction/electrical.md", in: index),
            "House Construction"
        )

        let houseScope = WorkspaceScope(rootPath: "projects/house-construction.md")
        XCTAssertNil(houseScope.relativeBreadcrumb(for: "projects/house-construction.md", in: index))
        XCTAssertNil(houseScope.relativeBreadcrumb(for: "projects/house-construction/electrical.md", in: index))
        XCTAssertEqual(
            houseScope.relativeBreadcrumb(for: "projects/house-construction/electrical/panel.md", in: index),
            "Electrical"
        )
    }

    func testScopedCalendarSearchContactsAndRecentsFilterStrictlyToSubtree() {
        let now = makeDate(2026, 12, 10)
        let files: [String: String] = [
            "projects/house.md": """
            ---
            date: 2026-12-12
            ---
            # House Construction
            Order cement #build
            """,
            "projects/house/plumber.md": """
            ---
            type: contact
            phone: "+30 6900000001"
            ---
            # Nikos Plumber
            Handles house pipes #build
            """,
            "trips/ferry.md": """
            ---
            date: 2026-12-14
            ---
            # Ferry Tickets
            Order cement? No, order tickets #travel
            """,
            "contacts/maria.md": """
            ---
            type: contact
            phone: "+30 6900000002"
            ---
            # Maria Dentist
            #health
            """,
        ]
        let index = WorkspaceIndex.build(
            paths: files.keys.sorted(),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { _ in now }
        )

        let houseScope = WorkspaceScope(rootPath: "projects/house.md")

        let allCal = index.calendar.filtered(by: .init(), now: now, calendar: calendar)
        XCTAssertEqual(allCal.map(\.pagePath), ["projects/house.md", "trips/ferry.md"])
        let scopedCal = index.calendar.filtered(by: .init(), scope: houseScope, now: now, calendar: calendar)
        XCTAssertEqual(scopedCal.map(\.pagePath), ["projects/house.md"])

        let allSearch = index.search(query: "Order", textForPath: { files[$0] ?? "" })
        XCTAssertEqual(Set(allSearch.map(\.path)), Set(["projects/house.md", "trips/ferry.md"]))
        let scopedSearch = index.search(query: "Order", scope: houseScope, textForPath: { files[$0] ?? "" })
        XCTAssertEqual(scopedSearch.map(\.path), ["projects/house.md"])

        XCTAssertEqual(index.contacts.map(\.path), ["contacts/maria.md", "projects/house/plumber.md"])
        XCTAssertEqual(index.contacts(in: houseScope).map(\.path), ["projects/house/plumber.md"])

        let scopedRecents = index.recentItems(scope: houseScope)
        XCTAssertEqual(Set(scopedRecents.map(\.path)), Set(["projects/house.md", "projects/house/plumber.md"]))
    }

    @MainActor
    func testAppendChecklistItemPreservesFrontmatterAndRespectsLocks() throws {
        let store = try makeTempStore()
        store.edit("errands.md", text: """
        ---
        due: 2026-12-15
        ---
        # Errands
        - [ ] Buy milk
        - [x] Send form

        Footer notes.
        """)
        XCTAssertTrue(store.appendChecklistItem(toPage: "errands.md", text: "  Call bank  "))
        XCTAssertEqual(
            store.text(for: "errands.md"),
            """
            ---
            due: 2026-12-15
            ---
            # Errands
            - [ ] Buy milk
            - [x] Send form
            - [ ] Call bank

            Footer notes.
            """
        )

        XCTAssertFalse(store.appendChecklistItem(toPage: "errands.md", text: "   "))
        XCTAssertFalse(store.appendChecklistItem(toPage: "missing.md", text: "Nope"))

        store.edit("locked.md", text: "---\nlock: true\n---\n# Locked\n- [ ] Frozen")
        XCTAssertFalse(store.appendChecklistItem(toPage: "locked.md", text: "Should fail"))
        XCTAssertEqual(store.text(for: "locked.md"), "---\nlock: true\n---\n# Locked\n- [ ] Frozen")

        store.edit("plain.md", text: "# Plain Note\nJust prose")
        XCTAssertTrue(store.appendChecklistItem(toPage: "plain.md", text: "First task"))
        XCTAssertEqual(store.text(for: "plain.md"), "# Plain Note\nJust prose\n- [ ] First task")
    }

    @MainActor
    func testPendingSubNoteIsLazyUntilPromoted() throws {
        let store = try makeTempStore()
        let initial = "# House\n- [ ] Get roof quote\n- [ ] [Existing](house/existing.md)"
        store.edit("house.md", text: initial)
        store.edit("house/existing.md", text: "# Existing")

        let items = try XCTUnwrap(store.index.todos.groups.first(where: { $0.pagePath == "house.md" })?.items)
        let unlinked = try XCTUnwrap(items.first(where: { $0.displayText == "Get roof quote" }))
        let linked = try XCTUnwrap(items.first(where: { $0.displayText == "Existing" }))

        let draft = try XCTUnwrap(store.pendingSubNote(for: unlinked))
        XCTAssertEqual(draft.parentPath, "house.md")
        XCTAssertEqual(draft.title, "Get roof quote")
        XCTAssertEqual(store.paths, ["house.md", "house/existing.md"])
        XCTAssertEqual(store.text(for: "house.md"), initial)

        XCTAssertNil(store.pendingSubNote(for: linked))

        let proposed = store.proposedSubNotePath(for: draft)
        XCTAssertEqual(proposed, "house/get-roof-quote.md")
        store.promotePendingSubNote(
            parentPath: draft.parentPath,
            block: draft.block,
            targetPath: proposed,
            initialText: "# Get roof quote\nCall Kostas on Monday"
        )
        XCTAssertTrue(store.exists(proposed))
        XCTAssertTrue(store.text(for: "house.md").contains("- [ ] [Get roof quote](house/get-roof-quote.md)"))

        store.edit("locked.md", text: "---\nlock: true\n---\n# Locked\n- [ ] Cannot branch")
        let lockedItem = try XCTUnwrap(store.index.todos.groups.first(where: { $0.pagePath == "locked.md" })?.items.first)
        XCTAssertNil(store.pendingSubNote(for: lockedItem))
    }
}

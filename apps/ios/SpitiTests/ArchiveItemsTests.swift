import SwiftUI
import UIKit
import XCTest
@testable import Spiti

final class ArchiveItemsTests: XCTestCase {

    // MARK: - Frontmatter (NoteDocument)

    func testNoteDocumentArchivedParsingAndSetting() throws {
        let plain = "# Gym Space\n\nNotes here.\n"
        let doc = NoteDocument(plain)
        XCTAssertFalse(doc.isArchived)

        let archived = try doc.settingArchived(true)
        XCTAssertTrue(archived.contains("archived: true"))
        XCTAssertTrue(NoteDocument(archived).isArchived)

        let unarchived = try NoteDocument(archived).settingArchived(false)
        XCTAssertFalse(NoteDocument(unarchived).isArchived)
        XCTAssertFalse(unarchived.contains("archived:"))
    }

    func testNoteDocumentArchivedCaseInsensitiveAndFalse() {
        XCTAssertTrue(NoteDocument("---\nArchived: TRUE\n---\n# Title\n").isArchived)
        XCTAssertFalse(NoteDocument("---\narchived: false\n---\n# Title\n").isArchived)
        XCTAssertFalse(NoteDocument("---\narchived:\n---\n# Title\n").isArchived)
    }

    // MARK: - Recursive Inheritance & Edge Cases (WorkspaceIndex)

    private func makeIndex(_ files: [String: String]) -> WorkspaceIndex {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        return WorkspaceIndex.build(
            paths: files.keys.sorted(),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { _ in now }
        )
    }

    func testRecursiveArchiveForFolderReadmeAndCompanionDirectory() {
        let index = makeIndex([
            "README.md": "---\narchived: true\n---\n# Home\n",
            "projects/gym/README.md": "---\narchived: true\n---\n# Gym\n",
            "projects/gym/budget.md": "# Budget\n\n- [ ] Buy rack #fitness\n",
            "projects/gym/sub/equipment.md": "---\narchived: false\n---\n# Equipment\n",
            "projects/gym-2.md": "# Gym 2\n\nSibling prefix test.\n",
            "projects/gym-equipment/README.md": "# Gym Equipment\n",
            "trips/athens.md": "---\narchived: true\n---\n# Athens\n",
            "trips/athens/flights.md": "# Flights\n",
            "trips/athens-2.md": "# Athens 2\n"
        ])

        // Root README.md is never archivable even if manually edited
        XCTAssertFalse(index.entry(forPath: "README.md")!.isDirectlyArchived)
        XCTAssertFalse(index.entry(forPath: "README.md")!.isArchived)

        // Folder README.md recursive inheritance + ancestor always wins over child archived: false
        let gym = index.entry(forPath: "projects/gym/README.md")!
        XCTAssertTrue(gym.isDirectlyArchived)
        XCTAssertNil(gym.archivedAncestorPath)
        XCTAssertTrue(gym.isArchived)
        XCTAssertEqual(gym.displayTitle, "Gym (Archived)")

        let budget = index.entry(forPath: "projects/gym/budget.md")!
        XCTAssertFalse(budget.isDirectlyArchived)
        XCTAssertEqual(budget.archivedAncestorPath, "projects/gym/README.md")
        XCTAssertTrue(budget.isArchived)
        XCTAssertEqual(budget.displayTitle, "Budget (Archived)")

        let equipment = index.entry(forPath: "projects/gym/sub/equipment.md")!
        XCTAssertFalse(equipment.isDirectlyArchived)
        XCTAssertEqual(equipment.archivedAncestorPath, "projects/gym/README.md")
        XCTAssertTrue(equipment.isArchived)

        // Sibling prefix safety
        XCTAssertFalse(index.entry(forPath: "projects/gym-2.md")!.isArchived)
        XCTAssertFalse(index.entry(forPath: "projects/gym-equipment/README.md")!.isArchived)

        // Standalone note companion directory inheritance
        let athens = index.entry(forPath: "trips/athens.md")!
        XCTAssertTrue(athens.isArchived)
        let flights = index.entry(forPath: "trips/athens/flights.md")!
        XCTAssertTrue(flights.isArchived)
        XCTAssertEqual(flights.archivedAncestorPath, "trips/athens.md")
        XCTAssertFalse(index.entry(forPath: "trips/athens-2.md")!.isArchived)
    }

    func testOutermostArchivedAncestorWins() {
        let index = makeIndex([
            "a/README.md": "---\narchived: true\n---\n# Outer\n",
            "a/b/README.md": "---\narchived: true\n---\n# Inner\n",
            "a/b/c.md": "# Leaf\n"
        ])

        let leaf = index.entry(forPath: "a/b/c.md")!
        XCTAssertTrue(leaf.isArchived)
        XCTAssertEqual(leaf.archivedAncestorPath, "a/README.md")
    }

    // MARK: - Default Exclusions Across All Surfaces

    func testDefaultExclusionsAcrossIndexSidebarAndSavedViewEvaluator() {
        let todayISO = NoteDocument.formatISODate(Date())
        let files: [String: String] = [
            "README.md": "# Home\n",
            "active/note.md": "---\npinned: true\ndue: \(todayISO)\ndate: \(todayISO)\nstatus: planning\n---\n# Active Note\n\n- [ ] Active task #active\n",
            "active/contact.md": "---\ntype: contact\n---\n# Active Person\n\n#friend\n",
            "projects/old/README.md": "---\narchived: true\npinned: true\n---\n# Old Project\n",
            "projects/old/task.md": "---\ndue: \(todayISO)\ndate: \(todayISO)\nstatus: planning\n---\n# Old Task\n\n- [ ] Archived task #retired\n",
            "projects/old/contact.md": "---\ntype: contact\n---\n# Old Contact\n\n#retiredcontact\n"
        ]
        let index = makeIndex(files)

        // WorkspaceIndex default collections
        XCTAssertEqual(index.pinnedItems.map(\.path), ["active/note.md"])
        XCTAssertEqual(index.recentItems().map(\.path).contains("projects/old/README.md"), false)
        XCTAssertEqual(index.recentItems().map(\.path).contains("projects/old/task.md"), false)
        XCTAssertEqual(index.upcomingDueItems(withinDays: 7).map(\.path), ["active/note.md"])
        XCTAssertEqual(index.contacts.map(\.path), ["active/contact.md"])
        XCTAssertFalse(index.allTags.contains(where: { $0.tag == "retired" }))
        XCTAssertFalse(index.contactTags.contains(where: { $0.tag == "retiredcontact" }))
        XCTAssertTrue(index.directoryCards(forDocumentPath: "README.md").allSatisfy { !$0.isArchived })
        XCTAssertTrue(index.search(query: "Old", textForPath: { files[$0] ?? "" }).isEmpty)

        // Sidebar tree & unseen indicators
        let tree = WorkspaceSidebarTree.build(from: index.entries, textForPath: { files[$0] ?? "" })
        XCTAssertFalse(tree.contains(where: { $0.notePath.contains("projects/old") }))
        let sigActive = WorkspaceSidebarTree.sidebarSignature(forPath: "projects/old/README.md", markdown: "# Old Project\n")
        let sigArchived = WorkspaceSidebarTree.sidebarSignature(forPath: "projects/old/README.md", markdown: "---\narchived: true\n---\n# Old Project\n")
        XCTAssertNotEqual(sigActive, sigArchived)

        let unseen = WorkspaceSidebarTree.unseenKindByNodeID(
            in: tree,
            unseenPaths: ["projects/old/task.md"],
            expandedNodeIDs: [],
            archivedPaths: ["projects/old/task.md"]
        )
        XCTAssertTrue(unseen.isEmpty)

        // SavedViewEvaluator: default (.exclude) across all 5 presentations
        let context = SavedViewEvaluator.Context(
            index: index,
            textForPath: { files[$0] ?? "" },
            currentMemberID: nil
        )

        let notesExclude = SavedViewEvaluator.evaluate(view: SavedView(title: "Notes", viewAs: .notes), context: context)
        XCTAssertTrue(notesExclude.entries.allSatisfy { !$0.isArchived })

        let todosExclude = SavedViewEvaluator.evaluate(view: SavedView(title: "Todos", viewAs: .todos), context: context)
        XCTAssertEqual(todosExclude.todoGroups.map(\.pagePath), ["active/note.md"])

        let calExclude = SavedViewEvaluator.evaluate(view: SavedView(title: "Cal", viewAs: .calendar), context: context)
        XCTAssertEqual(calExclude.calendarItems.map(\.pagePath), ["active/note.md", "active/note.md"])

        let contactsExclude = SavedViewEvaluator.evaluate(view: SavedView(title: "Contacts", viewAs: .contacts), context: context)
        XCTAssertEqual(contactsExclude.entries.map(\.path), ["active/contact.md"])

        let kanbanExclude = SavedViewEvaluator.evaluate(view: SavedView(title: "Board", viewAs: .kanban), context: context)
        XCTAssertTrue(kanbanExclude.entries.allSatisfy { !$0.isArchived })

        // SavedViewEvaluator: .include and .only
        let notesInclude = SavedViewEvaluator.evaluate(view: SavedView(title: "All", archived: .include, viewAs: .notes), context: context)
        XCTAssertTrue(notesInclude.entries.contains(where: { $0.path == "projects/old/task.md" }))
        XCTAssertTrue(notesInclude.entries.contains(where: { $0.path == "active/note.md" }))

        let notesOnly = SavedViewEvaluator.evaluate(view: SavedView(title: "Archived", archived: .only, viewAs: .notes), context: context)
        XCTAssertFalse(notesOnly.entries.isEmpty)
        XCTAssertTrue(notesOnly.entries.allSatisfy(\.isArchived))

        let todosOnly = SavedViewEvaluator.evaluate(view: SavedView(title: "Archived Todos", archived: .only, viewAs: .todos), context: context)
        XCTAssertEqual(todosOnly.todoGroups.map(\.pagePath), ["projects/old/task.md"])

        // Explicit property:archived rule opts in even when archived == .exclude
        let propQuery = SavedView(
            title: "Prop",
            filter: FilterGroup(children: [.rule(FilterRule(field: .property("archived"), op: .equals, value: .string("true")))]),
            archived: .exclude,
            viewAs: .notes
        )
        let propResult = SavedViewEvaluator.evaluate(view: propQuery, context: context)
        XCTAssertEqual(propResult.entries.map(\.path), ["projects/old/README.md"])
    }

    // MARK: - SavedView JSON Backwards Compatibility & ArchiveFilterMode

    func testSavedViewArchivedJSONRoundTripAndValidation() throws {
        let defaultView = SavedView(title: "Default")
        let defaultData = try JSONEncoder().encode(defaultView)
        let defaultJSON = String(data: defaultData, encoding: .utf8)!
        XCTAssertFalse(defaultJSON.contains("\"archived\""))

        let onlyView = SavedView(title: "Archived", archived: .only)
        let onlyData = try JSONEncoder().encode(onlyView)
        let decoded = try JSONDecoder().decode(SavedView.self, from: onlyData)
        XCTAssertEqual(decoded.archived, .only)

        let invalidData = Data("{\"archived\":\"bogus\"}".utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(SavedView.self, from: invalidData))
    }

    // MARK: - Note Archive Menu State Derivation

    func testNoteArchiveMenuActionResolution() {
        XCTAssertEqual(
            NoteArchiveMenuAction.resolve(path: "README.md", hasSavedDocument: true, isLocked: false, isDirectlyArchived: false, archivedAncestorPath: nil),
            .none
        )
        XCTAssertEqual(
            NoteArchiveMenuAction.resolve(path: "projects/gym.md", hasSavedDocument: false, isLocked: false, isDirectlyArchived: false, archivedAncestorPath: nil),
            .none
        )
        XCTAssertEqual(
            NoteArchiveMenuAction.resolve(path: "projects/gym.md", hasSavedDocument: true, isLocked: true, isDirectlyArchived: false, archivedAncestorPath: nil),
            .none
        )
        XCTAssertEqual(
            NoteArchiveMenuAction.resolve(path: "projects/gym.md", hasSavedDocument: true, isLocked: false, isDirectlyArchived: false, archivedAncestorPath: nil),
            .archive
        )
        XCTAssertEqual(
            NoteArchiveMenuAction.resolve(path: "projects/gym.md", hasSavedDocument: true, isLocked: false, isDirectlyArchived: true, archivedAncestorPath: nil),
            .unarchive
        )
        XCTAssertEqual(
            NoteArchiveMenuAction.resolve(path: "projects/gym/budget.md", hasSavedDocument: true, isLocked: false, isDirectlyArchived: false, archivedAncestorPath: "projects/gym/README.md"),
            .openArchivedParent("projects/gym/README.md")
        )
    }

    // MARK: - Read-View Link List Hiding

    func testMarkdownReadViewHidesArchivedLinksWhileKeepingSource() {
        let index = makeIndex([
            "projects/README.md": "# Projects\n\n- [Move](move.md)\n- [Gym](gym/README.md)\n- [House](house.md)\n",
            "projects/move.md": "# Move\n",
            "projects/gym/README.md": "---\narchived: true\n---\n# Gym\n",
            "projects/house.md": "# House\n"
        ])
        let blocks = MarkdownProseParser.parseReadBlocks("- [Move](move.md)\n- [Gym](gym/README.md)\n- [House](house.md)")
        guard case .unorderedList(_, let items) = blocks.first else {
            return XCTFail("Expected unordered list")
        }
        let runs = MarkdownReadView.partitionUnorderedList(items, resolveLinkedEntry: { target in
            index.checklistLinkedNote(target, from: "projects/README.md")
        })
        guard case .linkList(let linkItems) = runs.first else {
            return XCTFail("Expected linkList run")
        }
        XCTAssertEqual(linkItems.map(\.title), ["Move", "House"])
        XCTAssertEqual(linkItems.map(\.resolvedPath), ["projects/move.md", "projects/house.md"])
    }

    // MARK: - Positive Runtime UIKit Hierarchy Tests (native-ui-audit)

    @MainActor
    private func mountInWindow<V: View>(_ view: V) -> (UIWindow, UIHostingController<V>) {
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        return (window, host)
    }

    @MainActor
    private func allDescendants(of view: UIView) -> [UIView] {
        var result: [UIView] = [view]
        for sub in view.subviews {
            result.append(contentsOf: allDescendants(of: sub))
        }
        return result
    }

    @MainActor
    func testNativeMarkdownLinkListHierarchyAndTrailingSwipeActions() {
        var archivedPath: String?
        let items = [
            MarkdownReadView.LinkListItem(
                id: 0, target: "gym/README.md", title: "Gym Space", subtitle: nil,
                emojiIcon: nil, iconImage: nil, isExternal: false, sourceLines: 0..<1,
                resolvedPath: "projects/gym/README.md"
            ),
            MarkdownReadView.LinkListItem(
                id: 1, target: "https://example.com", title: "Example", subtitle: nil,
                emojiIcon: nil, iconImage: nil, isExternal: true, sourceLines: 1..<2,
                resolvedPath: nil
            ),
            MarkdownReadView.LinkListItem(
                id: 2, target: "/README.md", title: "Home", subtitle: nil,
                emojiIcon: nil, iconImage: nil, isExternal: false, sourceLines: 2..<3,
                resolvedPath: "README.md"
            )
        ]

        let view = MarkdownLinkListContainer(
            items: items,
            appearance: .default,
            onOpenLink: { _ in },
            onRemove: { _ in },
            onArchive: { archivedPath = $0 },
            canArchive: { $0 != "README.md" }
        )
        let (window, host) = mountInWindow(view)
        defer { window.isHidden = true }

        let views = allDescendants(of: host.view)
        guard let collectionView = views.compactMap({ $0 as? UICollectionView }).first else {
            return XCTFail("Expected real UICollectionView in MarkdownLinkListContainer hierarchy")
        }
        collectionView.layoutIfNeeded()
        XCTAssertTrue(views.contains(where: { $0 is UICollectionViewListCell }), "Expected real UICollectionViewListCell")

        guard let coordinator = collectionView.delegate as? NativeMarkdownLinkListView.Coordinator else {
            return XCTFail("Expected NativeMarkdownLinkListView.Coordinator as UICollectionViewDelegate")
        }

        // Row 0 (archivable workspace note): Remove + Archive
        let row0 = coordinator.swipeActions(at: IndexPath(item: 0, section: 0), edge: .trailing)
        XCTAssertEqual(row0?.actions.map(\.title), ["Remove", "Archive"])
        row0?.actions.last?.handler(row0!.actions.last!, collectionView, { _ in })
        XCTAssertEqual(archivedPath, "projects/gym/README.md")

        // Row 1 (external URL): Remove only, no Archive
        let row1 = coordinator.swipeActions(at: IndexPath(item: 1, section: 0), edge: .trailing)
        XCTAssertEqual(row1?.actions.map(\.title), ["Remove"])

        // Row 2 (root README.md): Remove only, no Archive
        let row2 = coordinator.swipeActions(at: IndexPath(item: 2, section: 0), edge: .trailing)
        XCTAssertEqual(row2?.actions.map(\.title), ["Remove"])
    }

    @MainActor
    func testArchivedNoteStatusBarRuntimeUIKitHierarchy() {
        let directView = ArchivedNoteStatusBar(
            isDirectlyArchived: true,
            ancestorTitle: nil,
            canUnarchive: true,
            onUnarchive: {},
            onOpenAncestor: nil
        )
        let (w1, h1) = mountInWindow(directView)
        defer { w1.isHidden = true }
        let directSize = h1.sizeThatFits(in: CGSize(width: 390, height: 200))
        XCTAssertGreaterThan(directSize.height, 30, "ArchivedNoteStatusBar should lay out at non-zero height")
        XCTAssertNotNil(h1.view.window, "ArchivedNoteStatusBar should mount in a live UIWindow")
        XCTAssertFalse(h1.view.layer.sublayers?.isEmpty ?? true, "ArchivedNoteStatusBar should render live CoreAnimation layers")

        let inheritedView = ArchivedNoteStatusBar(
            isDirectlyArchived: false,
            ancestorTitle: "Gym Space",
            canUnarchive: true,
            onUnarchive: {},
            onOpenAncestor: {}
        )
        let (w2, h2) = mountInWindow(inheritedView)
        defer { w2.isHidden = true }
        let inheritedSize = h2.sizeThatFits(in: CGSize(width: 390, height: 200))
        XCTAssertGreaterThan(inheritedSize.height, 30)
        XCTAssertNotNil(h2.view.window)
        XCTAssertFalse(h2.view.layer.sublayers?.isEmpty ?? true)
    }

    @MainActor
    func testInlinePropertiesPanelArchivedToggleRuntimeUIKitHierarchy() {
        let archivedSource = "---\narchived: true\n---\n# Gym\n"
        let editablePanel = InlinePropertiesPanel(
            source: archivedSource,
            roster: nil,
            isContact: false,
            isReadOnly: false,
            allowsArchiving: true,
            onChange: { _ in },
            onHide: {}
        )
        let (w1, h1) = mountInWindow(editablePanel)
        defer { w1.isHidden = true }
        XCTAssertTrue(
            allDescendants(of: h1.view).contains(where: { $0 is UISwitch }),
            "Expected real UISwitch backing Archived Toggle in InlinePropertiesPanel"
        )

        let rootPanel = InlinePropertiesPanel(
            source: archivedSource,
            roster: nil,
            isContact: false,
            isReadOnly: false,
            allowsArchiving: false,
            onChange: { _ in },
            onHide: {}
        )
        let (w2, h2) = mountInWindow(rootPanel)
        defer { w2.isHidden = true }
        XCTAssertFalse(
            allDescendants(of: h2.view).contains(where: { $0 is UISwitch }),
            "Archived Toggle must not appear on root README.md"
        )
    }

    @MainActor
    func testFilterBuilderPopoverArchivedPickerRuntimeUIKitHierarchy() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("archive-filter-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = try WorkspaceStore(rootDirectory: tmp)
        var filter = FilterGroup()
        var archived: ArchiveFilterMode = .exclude
        let popover = FilterBuilderPopover(
            store: store,
            filter: Binding(get: { filter }, set: { filter = $0 }),
            archived: Binding(get: { archived }, set: { archived = $0 })
        )
        let (window, host) = mountInWindow(popover)
        defer { window.isHidden = true }

        let views = allDescendants(of: host.view)
        XCTAssertTrue(
            views.contains(where: { $0 is UICollectionView || $0 is UITableView }),
            "Expected real UICollectionView/UITableView backing FilterBuilderPopover List"
        )
        XCTAssertFalse(
            views.contains(where: { $0 is UISegmentedControl }),
            "Archived should be a regular filter item in FilterBuilderPopover, not a separate top segmented control"
        )

        let archivedEditor = NavigationStack {
            ArchivedFilterCriterionView(
                archived: Binding(get: { archived }, set: { archived = $0 }),
                isStandalone: true
            )
        }
        let (archivedWindow, archivedHost) = mountInWindow(archivedEditor)
        defer { archivedWindow.isHidden = true }
        let archivedViews = allDescendants(of: archivedHost.view)
        XCTAssertTrue(
            archivedViews.contains(where: { $0 is UICollectionView || $0 is UITableView }),
            "Expected real UICollectionView/UITableView backing ArchivedFilterCriterionView List"
        )
    }

    // MARK: - Interrogate Regression Tests

    func testStickyRetentionResetKeyChangesWhenArchiveModeChanges() {
        let excludeKey = SavedViewStickyRetention.ResetKey(viewID: "v", filter: FilterGroup(), archived: .exclude, viewAs: .notes)
        let onlyKey = SavedViewStickyRetention.ResetKey(viewID: "v", filter: FilterGroup(), archived: .only, viewAs: .notes)
        let includeKey = SavedViewStickyRetention.ResetKey(viewID: "v", filter: FilterGroup(), archived: .include, viewAs: .notes)
        XCTAssertNotEqual(excludeKey, onlyKey)
        XCTAssertNotEqual(excludeKey, includeKey)
        XCTAssertNotEqual(onlyKey, includeKey)
    }

    func testAttachedViewOverlayRoundTripsArchivedMode() throws {
        let base = "# Host\n\nBody\n"
        let overlay = SavedViewOverlay(id: "ov1", name: "Archived View", archived: .only, viewAs: .notes)
        let updated = try NoteDocument(base).settingAttachedViews([.overlay(overlay)])
        let parsed = NoteDocument(updated).attachedViews
        guard case .overlay(let roundTripped)? = parsed.first else {
            return XCTFail("Expected parsed overlay")
        }
        XCTAssertEqual(roundTripped.archived, .only)
    }

    func testTodoOutlineDoesNotLeakArchivedParentAndCalendarAppendsArchivedLabel() {
        let todayISO = NoteDocument.formatISODate(Date())
        let files: [String: String] = [
            "old.md": "---\narchived: true\ndate: \(todayISO)\n---\n# Old Parent\n\n- [ ] [Active Child](active.md)\n",
            "active.md": "# Active Child\n\n- [ ] Active leaf task\n"
        ]
        let index = makeIndex(files)
        let ctx = SavedViewEvaluator.Context(index: index, textForPath: { files[$0] ?? "" }, currentMemberID: nil)
        let todosResult = SavedViewEvaluator.evaluate(view: SavedView(title: "Todos", viewAs: .todos), context: ctx)
        let allowedIDs = Set(todosResult.todoGroups.flatMap(\.allItems).map(\.id))
        let outline = index.todoOutline(sort: .mostRecent, allowedItemIDs: allowedIDs)
        XCTAssertFalse(outline.sections.contains(where: { $0.page.pagePath == "old.md" }), "Archived parent checklist must not leak into default Todos outline")

        let calOnly = SavedViewEvaluator.evaluate(view: SavedView(title: "Cal", archived: .only, viewAs: .calendar), context: ctx)
        XCTAssertEqual(calOnly.calendarItems.first?.title, "Old Parent (Archived)")
    }
}

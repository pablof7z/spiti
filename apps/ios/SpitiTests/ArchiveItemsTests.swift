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
    func testNotePropertiesInspectorViewRendersSidebarAndSheetWithIconAndProperties() {
        let source = "---\ndue: 2026-12-20\nstatus: planning\nicon: 🏠\n---\n# Kitchen\n"

        let sidebar = NotePropertiesInspectorView(
            source: source,
            roster: nil,
            isContact: false,
            isReadOnly: false,
            allowsArchiving: true,
            pageIcon: "🏠",
            isSheetPresentation: false,
            onSaveIcon: { _ in },
            onChange: { _ in },
            onDismiss: {}
        )
        let (w1, h1) = mountInWindow(sidebar)
        defer { w1.isHidden = true }
        let sidebarSize = h1.sizeThatFits(in: CGSize(width: 310, height: 700))
        XCTAssertGreaterThan(sidebarSize.height, 80)
        XCTAssertTrue(
            allDescendants(of: h1.view).contains(where: { $0 is UITextField }),
            "Expected editable UITextField controls inside NotePropertiesInspectorView sidebar"
        )

        let sheet = NotePropertiesInspectorView(
            source: source,
            roster: nil,
            isContact: false,
            isReadOnly: false,
            allowsArchiving: true,
            pageIcon: "🏠",
            isSheetPresentation: true,
            onSaveIcon: { _ in },
            onChange: { _ in },
            onDismiss: {}
        )
        let (w2, h2) = mountInWindow(sheet)
        defer { w2.isHidden = true }
        let sheetSize = h2.sizeThatFits(in: CGSize(width: 390, height: 500))
        XCTAssertGreaterThan(sheetSize.height, 80)
        XCTAssertNotNil(h2.view.window)
    }

    @MainActor
    func testWorkspacePropertiesInspectorControllerTokenGuardedClearAndPersistence() {
        let controller = WorkspacePropertiesInspectorController()
        var persistedValues: [Bool] = []
        controller.configurePersistence(initialValue: true, onPersist: { persistedValues.append($0) })
        XCTAssertTrue(controller.isPresented)
        XCTAssertFalse(controller.canPresent)

        let firstToken = UUID()
        let secondToken = UUID()
        controller.update(target: .init(
            token: firstToken,
            path: "a.md",
            source: "---\nstatus: planning\n---\n# A\n",
            isContact: false,
            isReadOnly: false,
            allowsArchiving: true,
            pageIcon: nil,
            pageIconImage: nil,
            noteType: nil,
            onSaveIcon: { _ in },
            onChange: { _ in }
        ))
        XCTAssertTrue(controller.canPresent)
        XCTAssertEqual(controller.activeTarget?.path, "a.md")

        controller.update(target: .init(
            token: secondToken,
            path: "b.md",
            source: "---\nstatus: done\n---\n# B\n",
            isContact: false,
            isReadOnly: false,
            allowsArchiving: true,
            pageIcon: nil,
            pageIconImage: nil,
            noteType: nil,
            onSaveIcon: { _ in },
            onChange: { _ in }
        ))
        // Stale token from previous note must not clear the newly active target.
        controller.clear(token: firstToken)
        XCTAssertEqual(controller.activeTarget?.path, "b.md")

        controller.setPresented(false)
        XCTAssertFalse(controller.isPresented)
        XCTAssertEqual(persistedValues, [false])

        controller.clear(token: secondToken)
        XCTAssertFalse(controller.canPresent)
    }

    @MainActor
    func testSegmentedNoteEditorOmitsInlinePropertiesForRegularNotes() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("editor-no-inline-props-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = try WorkspaceStore(rootDirectory: tmp)
        let source = "---\ndue: 2026-12-20\nstatus: planning\n---\n# Kitchen\n\nBody text\n"
        let doc = NoteDocument(source)

        let editor = SegmentedNoteEditor(
            store: store,
            path: "kitchen.md",
            bodyText: doc.body,
            allowsEditing: true,
            autoFocus: false,
            focusTitleTrigger: 0,
            focusEditorTrigger: 0,
            liveMarkers: [],
            liveHighlights: [],
            pendingInsertToken: 0,
            pendingInsertText: nil,
            showsProperties: true,
            canShowProperties: true,
            propertiesSource: doc.propertiesSource,
            workspacePropertyKeys: ["status"],
            roster: nil,
            isContact: false,
            pageIcon: nil,
            onTapIcon: {},
            onShowProperties: {},
            onHideProperties: {},
            onPropertyChange: { _ in },
            imageProvider: { _ in nil },
            onEdit: { _, _ in true },
            onOpenLinkedTarget: { _, _ in },
            onOpenCreatedPage: { _ in },
            onOpenPendingSubNote: { _ in },
            onOpenTag: { _ in },
            onTapImage: { _, _ in },
            onInsertPhoto: {},
            onDismissKeyboard: {},
            onFocusChange: { _ in },
            onSelectionChange: { _ in }
        )
        let (window, host) = mountInWindow(editor)
        defer { window.isHidden = true }
        let allViews = allDescendants(of: host.view)
        XCTAssertFalse(
            allViews.contains(where: { $0.accessibilityIdentifier == "property-key" }),
            "Regular note SegmentedNoteEditor must not render inline property-key field under the title"
        )
        XCTAssertFalse(
            allViews.contains(where: { $0.accessibilityIdentifier == "inline-properties-summary" }),
            "Regular note SegmentedNoteEditor must not render inline-properties-summary under the title"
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

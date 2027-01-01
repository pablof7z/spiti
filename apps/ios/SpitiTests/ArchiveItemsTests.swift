import SwiftUI
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import UIKit
import XCTest
import NotesPeer
@testable import Spiti
@testable import SpitiCore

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

    private func makeIndex(_ files: [String: String]) throws -> WorkspaceIndex {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let notes = try LocalNotes.open(path: directory.appendingPathComponent("workspace.sqlite").path)
        for (path, markdown) in files {
            try notes.saveNote(path: path, markdown: markdown)
        }
        let visibility = try notes.fileVisibility()
        return WorkspaceIndex.build(
            paths: files.keys.sorted(),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { _ in now },
            archiveAncestors: visibility.archiveAncestors,
            activePaths: Set(visibility.activePaths)
        )
    }

    func testRecursiveArchiveForFolderOwnerAndCompanionDirectory() throws {
        let index = try makeIndex([
            "home.md": "---\narchived: true\n---\n# Home\n",
            "projects/gym.md": "---\narchived: true\n---\n# Gym\n",
            "projects/gym/budget.md": "# Budget\n\n- [ ] Buy rack #fitness\n",
            "projects/gym/sub/equipment.md": "---\narchived: false\n---\n# Equipment\n",
            "projects/gym-2.md": "# Gym 2\n\nSibling prefix test.\n",
            "projects/gym-equipment.md": "# Gym Equipment\n",
            "trips/athens.md": "---\narchived: true\n---\n# Athens\n",
            "trips/athens/flights.md": "# Flights\n",
            "trips/athens-2.md": "# Athens 2\n"
        ])

        // Top-level notes like home.md are ordinary notes and are archivable.
        XCTAssertTrue(index.entry(forPath: "home.md")!.isDirectlyArchived)
        XCTAssertTrue(index.entry(forPath: "home.md")!.isArchived)

        // Folder owner recursive inheritance + ancestor always wins over child archived: false
        let gym = index.entry(forPath: "projects/gym.md")!
        XCTAssertTrue(gym.isDirectlyArchived)
        XCTAssertNil(gym.archivedAncestorPath)
        XCTAssertTrue(gym.isArchived)
        XCTAssertEqual(gym.displayTitle, "Gym (Archived)")

        let budget = index.entry(forPath: "projects/gym/budget.md")!
        XCTAssertFalse(budget.isDirectlyArchived)
        XCTAssertEqual(budget.archivedAncestorPath, "projects/gym.md")
        XCTAssertTrue(budget.isArchived)
        XCTAssertEqual(budget.displayTitle, "Budget (Archived)")

        let equipment = index.entry(forPath: "projects/gym/sub/equipment.md")!
        XCTAssertFalse(equipment.isDirectlyArchived)
        XCTAssertEqual(equipment.archivedAncestorPath, "projects/gym.md")
        XCTAssertTrue(equipment.isArchived)

        // Sibling prefix safety
        XCTAssertFalse(index.entry(forPath: "projects/gym-2.md")!.isArchived)
        XCTAssertFalse(index.entry(forPath: "projects/gym-equipment.md")!.isArchived)

        // Standalone note companion directory inheritance
        let athens = index.entry(forPath: "trips/athens.md")!
        XCTAssertTrue(athens.isArchived)
        let flights = index.entry(forPath: "trips/athens/flights.md")!
        XCTAssertTrue(flights.isArchived)
        XCTAssertEqual(flights.archivedAncestorPath, "trips/athens.md")
        XCTAssertFalse(index.entry(forPath: "trips/athens-2.md")!.isArchived)
    }

    func testOutermostArchivedAncestorWins() throws {
        let index = try makeIndex([
            "a.md": "---\narchived: true\n---\n# Outer\n",
            "a/b.md": "---\narchived: true\n---\n# Inner\n",
            "a/b/c.md": "# Leaf\n"
        ])

        let leaf = index.entry(forPath: "a/b/c.md")!
        XCTAssertTrue(leaf.isArchived)
        XCTAssertEqual(leaf.archivedAncestorPath, "a.md")
    }

    // MARK: - Default Exclusions Across All Surfaces

    func testDefaultExclusionsAcrossIndexSidebarAndViewEvaluator() throws {
        let todayISO = NoteDocument.formatISODate(Date())
        let files: [String: String] = [
            "home.md": "# Home\n",
            "active/note.md": "---\npinned: true\ndue: \(todayISO)\ndate: \(todayISO)\nstatus: planning\n---\n# Active Note\n\n- [ ] Active task #active\n",
            "active/contact.md": "---\ntype: contact\n---\n# Active Person\n\n#friend\n",
            "projects/old.md": "---\narchived: true\npinned: true\n---\n# Old Project\n",
            "projects/old/task.md": "---\ndue: \(todayISO)\ndate: \(todayISO)\nstatus: planning\n---\n# Old Task\n\n- [ ] Archived task #retired\n",
            "projects/old/contact.md": "---\ntype: contact\n---\n# Old Contact\n\n#retiredcontact\n"
        ]
        let index = try makeIndex(files)

        // WorkspaceIndex default collections
        XCTAssertEqual(index.pinnedItems.map(\.path), ["active/note.md"])
        XCTAssertEqual(index.recentItems().map(\.path).contains("projects/old.md"), false)
        XCTAssertEqual(index.recentItems().map(\.path).contains("projects/old/task.md"), false)
        XCTAssertEqual(index.calendar.items.map(\.pagePath).filter { $0 == "active/note.md" }.isEmpty, false)
        XCTAssertFalse(index.calendar.items.contains(where: { $0.pagePath == "projects/old/task.md" }))
        XCTAssertEqual(index.contacts.map(\.path), ["active/contact.md"])
        XCTAssertFalse(index.allTags.contains(where: { $0.tag == "retired" }))
        XCTAssertFalse(index.contactTags.contains(where: { $0.tag == "retiredcontact" }))
        XCTAssertTrue(index.directoryCards(forDocumentPath: "home.md").allSatisfy { !$0.isArchived })
        XCTAssertTrue(index.search(query: "Old", textForPath: { files[$0] ?? "" }).isEmpty)

        // Sidebar tree & unseen indicators
        let tree = WorkspaceSidebarTree.build(from: index.entries, textForPath: { files[$0] ?? "" })
        XCTAssertFalse(tree.contains(where: { $0.notePath.contains("projects/old") }))
        let sigActive = WorkspaceSidebarTree.sidebarSignature(forPath: "projects/old.md", markdown: "# Old Project\n")
        let sigArchived = WorkspaceSidebarTree.sidebarSignature(forPath: "projects/old.md", markdown: "---\narchived: true\n---\n# Old Project\n")
        XCTAssertNotEqual(sigActive, sigArchived)

        let unseen = WorkspaceSidebarTree.unseenKindByNodeID(
            in: tree,
            unseenPaths: ["projects/old/task.md"],
            expandedNodeIDs: [],
            archivedPaths: ["projects/old/task.md"]
        )
        XCTAssertTrue(unseen.isEmpty)

        // Every View presentation consumes the active Rust ViewEngine index.
        try ViewEngineTestHelper.withNotes(files: files) { notes in
            let notesExclude = ViewEngineBridge.evaluateView(notes: notes, view: WorkspaceView(title: "Notes", viewAs: .notes))
            XCTAssertTrue(notesExclude.entries.allSatisfy { !$0.isArchived })

            let todosExclude = ViewEngineBridge.evaluateView(notes: notes, view: WorkspaceView(title: "Todos", viewAs: .todos))
            XCTAssertEqual(todosExclude.todoGroups.map(\.pagePath), ["active/note.md"])

            let calExclude = ViewEngineBridge.evaluateView(notes: notes, view: WorkspaceView(title: "Cal", viewAs: .calendar))
            XCTAssertEqual(calExclude.calendarItems.map(\.pagePath), ["active/note.md", "active/note.md"])

            let contactsExclude = ViewEngineBridge.evaluateView(notes: notes, view: WorkspaceView(title: "Contacts", viewAs: .contacts))
            XCTAssertEqual(contactsExclude.entries.map(\.path), ["active/contact.md"])

            let kanbanExclude = ViewEngineBridge.evaluateView(notes: notes, view: WorkspaceView(title: "Board", viewAs: .kanban))
            XCTAssertTrue(kanbanExclude.entries.allSatisfy { !$0.isArchived })

            // Property filters only operate over eligible files.
            let propQuery = WorkspaceView(
                title: "Prop",
                filter: FilterGroup(children: [.rule(FilterRule(field: .property("archived"), op: .equals, value: .string("true")))]),
                viewAs: .notes
            )
            let propResult = ViewEngineBridge.evaluateView(notes: notes, view: propQuery)
            XCTAssertTrue(propResult.entries.isEmpty)
        }
    }

    func testStoredViewRetiresArchiveModesAtDecode() throws {
        let include = try ViewDocument.decodeExecutionPayload(Data(#"{"viewAs":"notes","archived":"include"}"#.utf8))
        let encoded = try JSONEncoder().encode(include)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(#""archived""#))
        XCTAssertThrowsError(try ViewDocument.decodeExecutionPayload(Data(#"{"archived":"only"}"#.utf8)))
    }

    // MARK: - Note Archive Menu State Derivation

    func testNoteArchiveMenuActionResolution() {
        XCTAssertEqual(
            NoteArchiveMenuAction.resolve(path: "home.md", hasSavedDocument: true, isDirectlyArchived: false, archivedAncestorPath: nil),
            .archive
        )
        XCTAssertEqual(
            NoteArchiveMenuAction.resolve(path: "projects/gym.md", hasSavedDocument: false, isDirectlyArchived: false, archivedAncestorPath: nil),
            .none
        )
        XCTAssertEqual(
            NoteArchiveMenuAction.resolve(path: "projects/gym.md", hasSavedDocument: true, isDirectlyArchived: false, archivedAncestorPath: nil),
            .archive
        )
        XCTAssertEqual(
            NoteArchiveMenuAction.resolve(path: "projects/gym.md", hasSavedDocument: true, isDirectlyArchived: true, archivedAncestorPath: nil),
            .unarchive
        )
        XCTAssertEqual(
            NoteArchiveMenuAction.resolve(path: "projects/gym/budget.md", hasSavedDocument: true, isDirectlyArchived: false, archivedAncestorPath: "projects/gym.md"),
            .openArchivedParent("projects/gym.md")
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
        #if !targetEnvironment(macCatalyst)
        XCTAssertTrue(
            allDescendants(of: h1.view).contains(where: { $0 is UISwitch }),
            "Expected real UISwitch backing Archived Toggle in InlinePropertiesPanel"
        )
        #endif

        let disallowPanel = InlinePropertiesPanel(
            source: archivedSource,
            roster: nil,
            isContact: false,
            isReadOnly: false,
            allowsArchiving: false,
            onChange: { _ in },
            onHide: {}
        )
        let (w2, h2) = mountInWindow(disallowPanel)
        defer { w2.isHidden = true }
        XCTAssertFalse(
            allDescendants(of: h2.view).contains(where: { $0 is UISwitch }),
            "Archived Toggle must not appear when archiving is disallowed"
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
            onChange: { _ in .updated },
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
            onChange: { _ in .updated },
            onDismiss: {}
        )
        let (w2, h2) = mountInWindow(sheet)
        defer { w2.isHidden = true }
        let sheetSize = h2.sizeThatFits(in: CGSize(width: 390, height: 500))
        XCTAssertGreaterThan(sheetSize.height, 80)
        XCTAssertNotNil(h2.view.window)
    }

    @MainActor
    func testWorkspacePropertiesInspectorControllerResetsOnFileSwitchAndClear() {
        let controller = WorkspacePropertiesInspectorController()
        XCTAssertFalse(controller.isPresented)
        XCTAssertFalse(controller.canPresent)

        // Cannot open when there is no active note target.
        controller.setPresented(true)
        XCTAssertFalse(controller.isPresented)

        let firstToken = UUID()
        let secondToken = UUID()
        controller.update(target: .init(
            token: firstToken,
            path: "a.md",
            source: "---\nstatus: planning\n---\n# A\n",
            isContact: false,
            allowsArchiving: true,
            pageIcon: nil,
            pageIconImage: nil,
            onSaveIcon: { _ in },
            onChange: { _ in .updated }
        ))
        XCTAssertTrue(controller.canPresent)
        XCTAssertFalse(controller.isPresented)
        XCTAssertEqual(controller.activeTarget?.path, "a.md")

        controller.setPresented(true)
        XCTAssertTrue(controller.isPresented)

        // Editing the same file keeps the inspector open.
        controller.update(target: .init(
            token: firstToken,
            path: "a.md",
            source: "---\nstatus: in-progress\n---\n# A\n",
            isContact: false,
            allowsArchiving: true,
            pageIcon: nil,
            pageIconImage: nil,
            onSaveIcon: { _ in },
            onChange: { _ in .updated }
        ))
        XCTAssertTrue(controller.isPresented)

        // Switching to a different file closes the inspector.
        controller.update(target: .init(
            token: secondToken,
            path: "b.md",
            source: "---\nstatus: done\n---\n# B\n",
            isContact: false,
            allowsArchiving: true,
            pageIcon: nil,
            pageIconImage: nil,
            onSaveIcon: { _ in },
            onChange: { _ in .updated }
        ))
        XCTAssertFalse(controller.isPresented)
        XCTAssertEqual(controller.activeTarget?.path, "b.md")

        // Stale token from previous note must not clear the newly active target or close its inspector.
        controller.setPresented(true)
        controller.clear(token: firstToken)
        XCTAssertEqual(controller.activeTarget?.path, "b.md")
        XCTAssertTrue(controller.isPresented)

        // Clearing the active target closes the inspector.
        controller.clear(token: secondToken)
        XCTAssertFalse(controller.canPresent)
        XCTAssertFalse(controller.isPresented)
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
            onEdit: { _, _, _ in true },
            onOpenLinkedTarget: { _, _ in },
            onOpenCreatedPage: { _ in },
            onOpenPendingSubNote: { _ in },
            onOpenTag: { _ in },
            onOpenLightbox: { _ in },
            onTapAttachmentFile: { _ in },
            onAttach: { _ in },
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
    func testFilterBuilderKeepsNativeListWithoutArchiveOptions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = try WorkspaceStore(rootDirectory: directory)
        let popover = FilterBuilderPopover(store: store, filter: .constant(FilterGroup()))
        let (window, host) = mountInWindow(popover)
        defer { window.isHidden = true }

        let views = allDescendants(of: host.view)
        XCTAssertTrue(views.contains { $0 is UICollectionView || $0 is UITableView })
        XCTAssertFalse(views.contains { $0.accessibilityIdentifier == "filter-category-archived" })
    }

    // MARK: - Interrogate Regression Tests

    func testTodoOutlineAndCalendarExcludeArchivedParents() throws {
        let todayISO = NoteDocument.formatISODate(Date())
        let files: [String: String] = [
            "old.md": "---\narchived: true\npriority: high\ndate: \(todayISO)\n---\n# Old Parent\n\n- [ ] [Active Child](active.md)\n",
            "active.md": "# Active Child\n\n- [ ] Active leaf task\n- [ ] [Old note](old.md)\n"
        ]
        let index = try makeIndex(files)
        try ViewEngineTestHelper.withNotes(files: files) { notes in
            let todosResult = ViewEngineBridge.evaluateView(notes: notes, view: WorkspaceView(title: "Todos", viewAs: .todos))
            let allowedIDs = Set(todosResult.todoGroups.flatMap(\.allItems).map(\.id))
            let outline = index.todoOutline(sort: .todoMostRecent, allowedItemIDs: allowedIDs)
            XCTAssertFalse(outline.sections.contains(where: { $0.page.pagePath == "old.md" }), "Archived parent checklist must not leak into default Todos outline")

            let highPriority = WorkspaceView(
                title: "High Priority",
                filter: FilterGroup(children: [.rule(FilterRule(
                    field: .property("priority"), op: .equals, value: .string("high")
                ))]),
                viewAs: .todos
            )
            XCTAssertTrue(ViewEngineBridge.evaluateView(notes: notes, view: highPriority).matchingNotePaths.isEmpty)

            let calendar = ViewEngineBridge.evaluateView(notes: notes, view: WorkspaceView(title: "Cal", viewAs: .calendar))
            XCTAssertTrue(calendar.calendarItems.isEmpty)
        }
    }
}

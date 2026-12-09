import Foundation
import XCTest
@testable import Spiti

final class WorkspaceSidebarTreeTests: XCTestCase {
    func testPinsAndIconsIncludeDirectoryNotesAndContacts() throws {
        let fixtures = [
            "README.md": "---\npinned: true\n---\n# Household",
            "build/README.md": "---\nicon: 🏗️\npinned: true\n---\n# House Construction",
            "people/casey.md": "---\ntype: contact\nicon: 👤\npinned: true\n---\n# Casey",
            "build/permits.md": "---\nicon: 📦\n---\n# Permits",
        ]
        let index = WorkspaceIndex.build(paths: Array(fixtures.keys), textForPath: { fixtures[$0] ?? "" },
                                         modifiedAtForPath: { _ in .distantPast })
        XCTAssertEqual(Set(index.pinnedItems.map(\.path)), ["README.md", "build/README.md", "people/casey.md"])
        XCTAssertEqual(index.recentItems(excludingPinned: true).map(\.path), ["build/permits.md"])
        XCTAssertEqual(index.contacts.first?.icon, "👤")
        let directory = try XCTUnwrap(WorkspaceSidebarTree.build(from: index.entries).first)
        XCTAssertEqual(directory.icon, "🏗️")
        XCTAssertEqual(directory.children?.first?.icon, "📦")
        XCTAssertEqual(index.iconsByPath["build/readme.md"], "🏗️")
    }

    private func makeEntry(path: String, title: String, isContact: Bool = false) -> WorkspaceEntrySummary {
        WorkspaceEntrySummary(
            path: path,
            title: title,
            preview: nil,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            dueDateString: nil,
            dueDate: nil,
            tags: [],
            isContact: isContact,
            phone: nil,
            email: nil,
            role: nil,
            directoryLabel: nil,
            icon: nil,
            isPinned: false
        )
    }

    func testBuildsNestedFoldersAndCompanionNoteHierarchyAndExcludesRootAndContacts() {
        let entries = [
            makeEntry(path: "README.md", title: "Household Home"),
            makeEntry(path: "contacts/maria-garcia.md", title: "Maria Garcia", isContact: true),
            makeEntry(path: "projects/plumber.md", title: "Local Plumber", isContact: true),
            makeEntry(path: "crm/README.md", title: "CRM Notes"),
            makeEntry(path: "projects/README.md", title: "Projects"),
            makeEntry(path: "projects/project-1.md", title: "Project 1"),
            makeEntry(path: "something-else.md", title: "Something else"),
            makeEntry(path: "something-else/child-1.md", title: "Child 1"),
            makeEntry(path: "something-else/child-1/child-1-1.md", title: "Child 1.1"),
        ]

        let tree = WorkspaceSidebarTree.build(from: entries)

        XCTAssertEqual(tree.map(\.title), ["CRM Notes", "Projects", "Something else"])

        let crmFolder = tree[0]
        XCTAssertTrue(crmFolder.isDirectory)
        XCTAssertEqual(crmFolder.notePath, "crm/README.md")

        let projects = tree[1]
        XCTAssertTrue(projects.isDirectory)
        XCTAssertEqual(projects.notePath, "projects/README.md")
        XCTAssertEqual(projects.childDirectory, "projects")
        XCTAssertEqual(projects.children?.map(\.title), ["Project 1"])
        XCTAssertEqual(projects.children?.first?.notePath, "projects/project-1.md")
        XCTAssertNil(projects.children?.first?.children)

        let somethingElse = tree[2]
        XCTAssertFalse(somethingElse.isDirectory)
        XCTAssertEqual(somethingElse.notePath, "something-else.md")
        XCTAssertEqual(somethingElse.childDirectory, "something-else")
        XCTAssertEqual(somethingElse.children?.map(\.title), ["Child 1"])

        let child1 = try! XCTUnwrap(somethingElse.children?.first)
        XCTAssertEqual(child1.notePath, "something-else/child-1.md")
        XCTAssertEqual(child1.childDirectory, "something-else/child-1")
        XCTAssertEqual(child1.children?.map(\.title), ["Child 1.1"])
        XCTAssertEqual(child1.children?.first?.notePath, "something-else/child-1/child-1-1.md")
        XCTAssertNil(child1.children?.first?.children)
    }

    func testBuildsVirtualFolderWhenReadmeMissing() {
        let entries = [
            makeEntry(path: "trips/athens.md", title: "Athens"),
            makeEntry(path: "trips/rome.md", title: "Rome"),
        ]

        let tree = WorkspaceSidebarTree.build(from: entries)

        XCTAssertEqual(tree.count, 1)
        let trips = tree[0]
        XCTAssertEqual(trips.title, "Trips")
        XCTAssertTrue(trips.isDirectory)
        XCTAssertEqual(trips.notePath, "trips/README.md")
        XCTAssertEqual(trips.childDirectory, "trips")
        XCTAssertEqual(trips.children?.map(\.title), ["Athens", "Rome"])
    }

    func testAncestorIDsFindsFullPathToNestedNote() {
        let entries = [
            makeEntry(path: "something-else.md", title: "Something else"),
            makeEntry(path: "something-else/child-1.md", title: "Child 1"),
            makeEntry(path: "something-else/child-1/child-1-1.md", title: "Child 1.1"),
        ]
        let tree = WorkspaceSidebarTree.build(from: entries)

        let ancestors = WorkspaceSidebarTree.ancestorIDs(
            forNotePath: "something-else/child-1/child-1-1.md",
            in: tree
        )

        XCTAssertEqual(ancestors, ["something-else.md", "something-else/child-1.md"])
    }

    func testNavigationHierarchyReturnsParentsAndSiblingsForNestedNote() {
        let entries = [
            makeEntry(path: "README.md", title: "Household Home"),
            makeEntry(path: "house-construction.md", title: "House construction"),
            makeEntry(path: "house-construction/budget.md", title: "Budget"),
            makeEntry(path: "house-construction/excavation-calls.md", title: "Excavation calls"),
            makeEntry(path: "house-construction/permits.md", title: "Permits"),
            makeEntry(path: "trips/README.md", title: "Trips"),
            makeEntry(path: "contacts/maria-garcia.md", title: "Maria Garcia", isContact: true),
        ]
        let index = WorkspaceIndex(entries: entries, allTags: [], contactTags: [])

        let hierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: "house-construction/excavation-calls.md",
            draftDirectory: nil,
            in: index
        )

        XCTAssertEqual(
            hierarchy.parents.map { ($0.target, $0.title) }.map(\.1),
            ["Household Home", "House construction"]
        )
        XCTAssertEqual(
            hierarchy.parents.map(\.target),
            [.note(path: "README.md"), .note(path: "house-construction.md")]
        )
        XCTAssertEqual(
            hierarchy.siblings.map(\.title),
            ["Budget", "Excavation calls", "Permits"]
        )
        XCTAssertEqual(
            hierarchy.siblings.filter(\.isCurrent).map(\.target),
            [.note(path: "house-construction/excavation-calls.md")]
        )
        XCTAssertTrue(hierarchy.showsSiblings)
        XCTAssertFalse(hierarchy.isEmpty)
    }

    func testNavigationHierarchyHandlesRootTopLevelDraftAndContacts() {
        let entries = [
            makeEntry(path: "README.md", title: "Household Home"),
            makeEntry(path: "3.md", title: "Kitchen renovation"),
            makeEntry(path: "house-construction.md", title: "House construction"),
            makeEntry(path: "house-construction/excavation-calls.md", title: "Excavation calls"),
            makeEntry(path: "people/dr-patel.md", title: "Dr. Patel", isContact: true),
            makeEntry(path: "projects/maria-garcia.md", title: "Maria Garcia", isContact: true),
        ]
        let index = WorkspaceIndex(entries: entries, allTags: [], contactTags: [])

        // Root README has neither parents nor siblings
        let rootHierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: "README.md",
            draftDirectory: nil,
            in: index
        )
        XCTAssertTrue(rootHierarchy.isEmpty)

        // Top-level note has root as parent and other top-level notes as siblings
        let topHierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: "3.md",
            draftDirectory: nil,
            in: index
        )
        XCTAssertEqual(topHierarchy.parents.map(\.target), [.note(path: "README.md")])
        XCTAssertEqual(topHierarchy.siblings.map(\.title), ["House construction", "Kitchen renovation"])
        XCTAssertEqual(topHierarchy.siblings.filter(\.isCurrent).map(\.target), [.note(path: "3.md")])

        // Only child suppresses siblings section while keeping parents
        let onlyChildHierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: "house-construction/excavation-calls.md",
            draftDirectory: nil,
            in: index
        )
        XCTAssertEqual(
            onlyChildHierarchy.parents.map(\.target),
            [.note(path: "README.md"), .note(path: "house-construction.md")]
        )
        XCTAssertFalse(onlyChildHierarchy.showsSiblings)
        XCTAssertFalse(onlyChildHierarchy.isEmpty)

        // Draft in companion directory lists parents and existing siblings
        let draftHierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: nil,
            draftDirectory: "house-construction",
            in: index
        )
        XCTAssertEqual(
            draftHierarchy.parents.map(\.target),
            [.note(path: "README.md"), .note(path: "house-construction.md")]
        )
        XCTAssertEqual(draftHierarchy.siblings.map(\.title), ["Excavation calls"])
        XCTAssertTrue(draftHierarchy.showsSiblings)

        // Contact lists Contacts root as parent and other contacts as siblings regardless of path
        let contactHierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: "projects/maria-garcia.md",
            draftDirectory: nil,
            in: index
        )
        XCTAssertEqual(contactHierarchy.parents.map(\.target), [.contactsRoot])
        XCTAssertEqual(contactHierarchy.siblings.map(\.title), ["Dr. Patel", "Maria Garcia"])
        XCTAssertEqual(contactHierarchy.siblings.filter(\.isCurrent).map(\.target), [.note(path: "projects/maria-garcia.md")])
    }

    func testClassifiesIconsByNoteContent() {
        let contents: [String: String] = [
            "deliveries.md": """
            # Deliveries and errands
            - [ ] Pick up package
            - [ ] Check ACS delivery
            - [x] Buy goat milk
            #errands
            """,
            "move.md": """
            # Move to Platy Gialos
            Move date: January 15, 2027. #move
            - [Moving day](move/moving-day.md)
            - [Buy before the move](move/buy.md)
            - [Storage options](move/storage.md)
            """,
            "move/moving-day.md": """
            # Moving day
            - [ ] Call movers
            - [ ] Pack boxes
            """,
            "move/buy.md": """
            # Buy before the move
            - [ ] Mattress
            """,
            "move/storage.md": """
            # Storage options
            Compare shed vs garden box.
            """,
            "house.md": """
            # House construction
            - [ ] Call engineer
            - [Excavation calls](house/excavation.md)
            1. Permits
            2. Excavation
            3. Cement
            4. Plastering
            """,
            "house/excavation.md": """
            # Excavation calls
            - [ ] Ask for quote
            - [ ] Ask about disposal
            """,
            "photos.md": """
            # Site photos
            ![Plot](assets/plot.jpg)
            ![Road](assets/road.jpg)
            """,
            "manual-test.md": """
            # Manual test
            Just testing bullets:
            * item 1
            - item 2
            """,
            "contacts-list.md": """
            # Handy people
            - [Alex](people/alex.md)
            - [Maria](maria.md)
            """,
            "people/alex.md": "---\ntype: contact\n---\n# Alex\n",
            "maria.md": "---\ntype: contact\n---\n# Maria\n",
        ]
        let entries = contents.keys.sorted().map { path in
            makeEntry(
                path: path,
                title: WorkspacePath.displayName(for: path),
                isContact: NoteDocument(contents[path] ?? "").isContact
            )
        }

        let tree = WorkspaceSidebarTree.build(from: entries, textForPath: { contents[$0] ?? "" })

        XCTAssertEqual(WorkspaceSidebarTree.node(forNotePath: "deliveries.md", in: tree)?.iconKind, .checklist)
        XCTAssertEqual(WorkspaceSidebarTree.node(forNotePath: "move.md", in: tree)?.iconKind, .folder)
        XCTAssertEqual(WorkspaceSidebarTree.node(forNotePath: "move/moving-day.md", in: tree)?.iconKind, .checklist)
        XCTAssertEqual(WorkspaceSidebarTree.node(forNotePath: "move/storage.md", in: tree)?.iconKind, .document)
        XCTAssertEqual(WorkspaceSidebarTree.node(forNotePath: "house.md", in: tree)?.iconKind, .document)
        XCTAssertEqual(WorkspaceSidebarTree.node(forNotePath: "house/excavation.md", in: tree)?.iconKind, .checklist)
        XCTAssertEqual(WorkspaceSidebarTree.node(forNotePath: "photos.md", in: tree)?.iconKind, .photo)
        XCTAssertEqual(WorkspaceSidebarTree.node(forNotePath: "manual-test.md", in: tree)?.iconKind, .document)
        // Links to contacts (anywhere in the tree) do not turn a note into a folder hub icon
        XCTAssertEqual(WorkspaceSidebarTree.node(forNotePath: "contacts-list.md", in: tree)?.iconKind, .document)
    }

    func testCanMoveValidationRejectsSelfDescendantsAndNoOps() {
        let entries = [
            makeEntry(path: "manual-test.md", title: "Manual test"),
            makeEntry(path: "family.md", title: "Family"),
            makeEntry(path: "move.md", title: "Move"),
            makeEntry(path: "move/day.md", title: "Day"),
        ]
        let tree = WorkspaceSidebarTree.build(from: entries)
        let manual = try! XCTUnwrap(WorkspaceSidebarTree.node(forNotePath: "manual-test.md", in: tree))
        let move = try! XCTUnwrap(WorkspaceSidebarTree.node(forNotePath: "move.md", in: tree))
        let day = try! XCTUnwrap(WorkspaceSidebarTree.node(forNotePath: "move/day.md", in: tree))

        XCTAssertTrue(WorkspaceSidebarTree.canMove(node: manual, toDirectory: "family"))
        XCTAssertTrue(WorkspaceSidebarTree.canMove(node: manual, toDirectory: "move"))
        XCTAssertTrue(WorkspaceSidebarTree.canMove(node: manual, toDirectory: "crm"))
        XCTAssertFalse(WorkspaceSidebarTree.canMove(node: manual, toDirectory: ""))
        XCTAssertFalse(WorkspaceSidebarTree.canMove(node: manual, toDirectory: "manual-test"))

        XCTAssertFalse(WorkspaceSidebarTree.canMove(node: move, toDirectory: "move"))
        XCTAssertFalse(WorkspaceSidebarTree.canMove(node: move, toDirectory: "move/day"))
        XCTAssertTrue(WorkspaceSidebarTree.canMove(node: move, toDirectory: "family"))

        XCTAssertTrue(WorkspaceSidebarTree.canMove(node: day, toDirectory: ""))
        XCTAssertTrue(WorkspaceSidebarTree.canMove(node: day, toDirectory: "family"))
        XCTAssertFalse(WorkspaceSidebarTree.canMove(node: day, toDirectory: "move"))
    }

    @MainActor
    func testMoveNotePersistsAcrossReloadAndRewritesRelativeLinks() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpitiMoveNoteTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try WorkspaceStore(rootDirectory: tempDir)
        store.edit("README.md", text: "# Home\n- [Manual test](manual-test.md)\n")
        store.edit("family.md", text: "# Family\n- [ ] Buy dress\n")
        store.edit("crm/pantelis.md", text: "# Pantelis\n")
        store.edit("manual-test.md", text: """
        # Manual test
        Call [Pantelis](crm/pantelis.md)
        ![Photo](assets/sample.jpg)
        """)
        store.edit("manual-test/sub.md", text: "# Sub\nBack to [Manual](../manual-test.md)\n")

        let tree = WorkspaceSidebarTree.build(from: store.index.entries, textForPath: { store.text(for: $0) })
        let manualNode = try XCTUnwrap(WorkspaceSidebarTree.node(forNotePath: "manual-test.md", in: tree))

        let result = try XCTUnwrap(store.moveNode(manualNode, toDirectory: "family"))
        XCTAssertEqual(result.primaryNewPath, "family/manual-test.md")
        XCTAssertFalse(store.exists("manual-test.md"))
        XCTAssertFalse(store.exists("manual-test/sub.md"))
        XCTAssertTrue(store.exists("family/manual-test.md"))
        XCTAssertTrue(store.exists("family/manual-test/sub.md"))

        // Links inside moved notes and linking notes stay valid
        XCTAssertTrue(store.text(for: "family/manual-test.md").contains("[Pantelis](../crm/pantelis.md)"))
        XCTAssertTrue(store.text(for: "family/manual-test.md").contains("![Photo](../assets/sample.jpg)"))
        XCTAssertTrue(store.text(for: "README.md").contains("[Manual test](family/manual-test.md)"))

        // Survives reload from SQLite/Loro checkpoint store
        try store.reload()
        XCTAssertFalse(store.exists("manual-test.md"))
        XCTAssertTrue(store.exists("family/manual-test.md"))
        XCTAssertTrue(store.exists("family/manual-test/sub.md"))
    }

    func testSidebarDropLogicPinsUnpinsAndPreservesMoves() throws {
        let entries = [
            makeEntry(path: "groceries.md", title: "Groceries"),
            makeEntry(path: "family.md", title: "Family"),
            makeEntry(path: "move.md", title: "Move"),
            makeEntry(path: "move/day.md", title: "Day"),
        ]
        let tree = WorkspaceSidebarTree.build(from: entries)
        let groceries = try XCTUnwrap(WorkspaceSidebarTree.node(forNotePath: "groceries.md", in: tree))
        let family = try XCTUnwrap(WorkspaceSidebarTree.node(forNotePath: "family.md", in: tree))
        let day = try XCTUnwrap(WorkspaceSidebarTree.node(forNotePath: "move/day.md", in: tree))

        // Dragging an unpinned note onto Pinned pins it
        XCTAssertEqual(
            WorkspaceSidebarDropLogic.decide(
                payload: .notes([groceries]),
                target: .pinnedSection,
                pinnedPathsLower: []
            ),
            .pin(paths: ["groceries.md"])
        )

        // Dragging an already-pinned note onto Pinned is a no-op (case-insensitive)
        XCTAssertNil(
            WorkspaceSidebarDropLogic.decide(
                payload: .notes([groceries]),
                target: .pinnedSection,
                pinnedPathsLower: ["GROCERIES.MD".lowercased()]
            )
        )

        // Multi-selected drag onto Pinned pins only unpinned notes
        XCTAssertEqual(
            WorkspaceSidebarDropLogic.decide(
                payload: .notes([groceries, family, day]),
                target: .pinnedSection,
                pinnedPathsLower: ["family.md"]
            ),
            .pin(paths: ["groceries.md", "move/day.md"])
        )

        // Dragging a pinned item onto Notes (row or empty area) unpins it
        XCTAssertEqual(
            WorkspaceSidebarDropLogic.decide(
                payload: .pinned(["groceries.md"]),
                target: .note(family),
                pinnedPathsLower: ["groceries.md"]
            ),
            .unpin(paths: ["groceries.md"])
        )
        XCTAssertEqual(
            WorkspaceSidebarDropLogic.decide(
                payload: .pinned(["groceries.md"]),
                target: .notesEmptyArea,
                pinnedPathsLower: ["groceries.md"]
            ),
            .unpin(paths: ["groceries.md"])
        )

        // Dragging a pinned item back onto Pinned or top-level nav cancels
        XCTAssertNil(
            WorkspaceSidebarDropLogic.decide(
                payload: .pinned(["groceries.md"]),
                target: .pinnedSection,
                pinnedPathsLower: ["groceries.md"]
            )
        )
        XCTAssertNil(
            WorkspaceSidebarDropLogic.decide(
                payload: .pinned(["groceries.md"]),
                target: .home,
                pinnedPathsLower: ["groceries.md"]
            )
        )

        // Existing folder move and move-to-top-level behavior stay intact
        XCTAssertEqual(
            WorkspaceSidebarDropLogic.decide(
                payload: .notes([groceries]),
                target: .note(family),
                pinnedPathsLower: []
            ),
            .move(node: groceries, toDirectory: "family", targetNodeID: family.id)
        )
        XCTAssertEqual(
            WorkspaceSidebarDropLogic.decide(
                payload: .notes([day]),
                target: .home,
                pinnedPathsLower: []
            ),
            .move(node: day, toDirectory: "", targetNodeID: nil)
        )
        XCTAssertEqual(
            WorkspaceSidebarDropLogic.decide(
                payload: .notes([day]),
                target: .notesEmptyArea,
                pinnedPathsLower: []
            ),
            .move(node: day, toDirectory: "", targetNodeID: nil)
        )
        XCTAssertNil(
            WorkspaceSidebarDropLogic.decide(
                payload: .notes([groceries]),
                target: .topNonHome,
                pinnedPathsLower: []
            )
        )
        XCTAssertNil(
            WorkspaceSidebarDropLogic.decide(
                payload: .notes([groceries, family]),
                target: .note(day),
                pinnedPathsLower: []
            )
        )
    }

    @MainActor
    func testSidebarOutlineControllerUpdatesPinnedSectionWithoutDroppingNotes() throws {
        let entries = [
            makeEntry(path: "groceries.md", title: "Groceries"),
            makeEntry(path: "family.md", title: "Family"),
        ]
        let pinnedEntry = WorkspaceEntrySummary(
            path: "groceries.md",
            title: "Groceries",
            preview: "",
            updatedAt: Date(),
            dueDateString: nil,
            dueDate: nil,
            tags: [],
            isContact: false,
            phone: nil,
            email: nil,
            role: nil,
            directoryLabel: nil,
            icon: nil,
            isPinned: true
        )
        let tree = WorkspaceSidebarTree.build(from: entries)

        let controller = WorkspaceSidebarOutlineController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 260, height: 700)
        controller.update(tree: tree, pinnedItems: [], rootIcon: nil, selection: .home, expandedNodeIDs: [])
        controller.view.layoutIfNeeded()

        let collectionView = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)
        XCTAssertEqual(collectionView.numberOfSections, 2)
        XCTAssertEqual(collectionView.numberOfItems(inSection: 1), 2)

        controller.update(tree: tree, pinnedItems: [pinnedEntry], rootIcon: nil, selection: .home, expandedNodeIDs: [])
        controller.view.layoutIfNeeded()
        XCTAssertEqual(collectionView.numberOfSections, 3)
        XCTAssertEqual(collectionView.numberOfItems(inSection: 1), 1)
        XCTAssertEqual(collectionView.numberOfItems(inSection: 2), 2)

        controller.update(tree: tree, pinnedItems: [], rootIcon: nil, selection: .home, expandedNodeIDs: [])
        controller.view.layoutIfNeeded()
        XCTAssertEqual(collectionView.numberOfSections, 2)
        XCTAssertEqual(collectionView.numberOfItems(inSection: 1), 2)
    }

    func testWorkspaceTabMatchesMacSidebarOrderAndMapping() {
        XCTAssertEqual(WorkspaceTab.allCases, [.home, .calendar, .todos, .contacts, .search])
        XCTAssertEqual(WorkspaceTab.allCases.map(\.title), ["Home", "Calendar", "Todos", "Contacts", "Search"])
        XCTAssertEqual(
            WorkspaceTab.allCases.map(\.systemImage),
            ["house", "calendar", "checklist", "person.crop.circle", "magnifyingglass"]
        )

        XCTAssertEqual(WorkspaceTab.tab(for: .home), .home)
        XCTAssertEqual(WorkspaceTab.tab(for: .calendar), .calendar)
        XCTAssertEqual(WorkspaceTab.tab(for: .todos), .todos)
        XCTAssertEqual(WorkspaceTab.tab(for: .contacts), .contacts)
        XCTAssertEqual(WorkspaceTab.tab(for: .search), .search)
        XCTAssertEqual(WorkspaceTab.tab(for: .note(path: "projects/budget.md")), .home)
        XCTAssertEqual(WorkspaceTab.tab(for: .newDraft(directory: "projects")), .home)

        XCTAssertEqual(WorkspaceTab.home.defaultSidebarSelection, .home)
        XCTAssertEqual(WorkspaceTab.calendar.defaultSidebarSelection, .calendar)
        XCTAssertEqual(WorkspaceTab.todos.defaultSidebarSelection, .todos)
        XCTAssertEqual(WorkspaceTab.contacts.defaultSidebarSelection, .contacts)
        XCTAssertEqual(WorkspaceTab.search.defaultSidebarSelection, .search)
    }
}

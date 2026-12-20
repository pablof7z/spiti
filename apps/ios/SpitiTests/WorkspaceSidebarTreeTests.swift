import Foundation
import SpitiPluginKit
import SwiftUI
import UIKit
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
            tags: [],
            isContact: isContact,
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
        XCTAssertEqual(trips.notePath, "trips.md")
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
            ["House construction"]
        )
        XCTAssertEqual(
            hierarchy.parents.map(\.target),
            [.note(path: "house-construction.md")]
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

        // Top-level note omits the group root from parents and lists other top-level notes as siblings
        let topHierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: "3.md",
            draftDirectory: nil,
            in: index
        )
        XCTAssertTrue(topHierarchy.parents.isEmpty)
        XCTAssertEqual(topHierarchy.siblings.map(\.title), ["House construction", "Kitchen renovation"])
        XCTAssertEqual(topHierarchy.siblings.filter(\.isCurrent).map(\.target), [.note(path: "3.md")])

        // Only child suppresses siblings section while keeping non-root parents
        let onlyChildHierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: "house-construction/excavation-calls.md",
            draftDirectory: nil,
            in: index
        )
        XCTAssertEqual(
            onlyChildHierarchy.parents.map(\.target),
            [.note(path: "house-construction.md")]
        )
        XCTAssertFalse(onlyChildHierarchy.showsSiblings)
        XCTAssertFalse(onlyChildHierarchy.isEmpty)

        // Draft in companion directory lists non-root parents and existing siblings
        let draftHierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: nil,
            draftDirectory: "house-construction",
            in: index
        )
        XCTAssertEqual(
            draftHierarchy.parents.map(\.target),
            [.note(path: "house-construction.md")]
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
            tags: [],
            isContact: false,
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

    func testChecklistChildrenOmitDefaultSidebarIconsUnlessExplicitIconIsSet() throws {
        let fixtures: [String: String] = [
            "projects/README.md": """
            ---
            icon: 🏠
            ---
            # Projects
            - [Spiti+](spiti/README.md)
            """,
            "projects/spiti/README.md": """
            # Spiti+
            - [Work items](work-items/README.md)
            """,
            "projects/spiti/work-items/README.md": """
            # Work items
            - [Property editor](property-editor.md)
            """,
            "projects/spiti/work-items/property-editor.md": """
            # Property editor
            - [ ] This is a test
            - [ ] Explicit icon task
            """,
            "projects/spiti/work-items/property-editor/this-is-a-test.md": """
            # This is a test
            Notes about the task.
            """,
            "projects/spiti/work-items/property-editor/this-is-a-test/detail.md": """
            # Detail
            Nested under a checklist item.
            """,
            "projects/spiti/work-items/property-editor/explicit-icon.md": """
            ---
            icon: 🎨
            ---
            # Explicit icon task
            Has its own icon.
            """,
            "projects/spiti/notes.md": """
            # Notes
            Regular sibling outside the checklist.
            """,
        ]

        let index = WorkspaceIndex.build(
            paths: Array(fixtures.keys),
            textForPath: { fixtures[$0] ?? "" },
            modifiedAtForPath: { _ in .distantPast }
        )
        let tree = WorkspaceSidebarTree.build(from: index.entries, textForPath: { fixtures[$0] ?? "" })

        let propertyEditor = try XCTUnwrap(
            WorkspaceSidebarTree.node(forNotePath: "projects/spiti/work-items/property-editor.md", in: tree)
        )
        XCTAssertEqual(propertyEditor.iconKind, .checklist)
        XCTAssertFalse(propertyEditor.isInsideChecklist)
        XCTAssertEqual(propertyEditor.sidebarSystemImage, "checkmark.circle")

        let checklistChild = try XCTUnwrap(
            WorkspaceSidebarTree.node(forNotePath: "projects/spiti/work-items/property-editor/this-is-a-test.md", in: tree)
        )
        XCTAssertEqual(checklistChild.iconKind, .document)
        XCTAssertTrue(checklistChild.isInsideChecklist)
        XCTAssertNil(checklistChild.icon)
        XCTAssertNil(checklistChild.sidebarSystemImage)

        let nestedUnderChecklist = try XCTUnwrap(
            WorkspaceSidebarTree.node(forNotePath: "projects/spiti/work-items/property-editor/this-is-a-test/detail.md", in: tree)
        )
        XCTAssertTrue(nestedUnderChecklist.isInsideChecklist)
        XCTAssertNil(nestedUnderChecklist.sidebarSystemImage)

        let explicitIconChild = try XCTUnwrap(
            WorkspaceSidebarTree.node(forNotePath: "projects/spiti/work-items/property-editor/explicit-icon.md", in: tree)
        )
        XCTAssertTrue(explicitIconChild.isInsideChecklist)
        XCTAssertEqual(explicitIconChild.icon, "🎨")
        XCTAssertNil(explicitIconChild.sidebarSystemImage)

        let regularNote = try XCTUnwrap(
            WorkspaceSidebarTree.node(forNotePath: "projects/spiti/notes.md", in: tree)
        )
        XCTAssertFalse(regularNote.isInsideChecklist)
        XCTAssertEqual(regularNote.sidebarSystemImage, "doc.text")
    }

    @MainActor
    func testSidebarOutlineUsesContinuousVerticalGuidesTrailingCaretsAndHidesChecklistChildDefaultIcons() throws {
        let fixtures: [String: String] = [
            "projects/README.md": "# Projects\n- [Checklist](checklist.md)\n",
            "projects/checklist.md": "# Checklist\n- [ ] Plain child\n- [ ] Icon child\n",
            "projects/checklist/plain-child.md": "# Plain child\nDetails.\n",
            "projects/checklist/icon-child.md": "---\nicon: 🎨\n---\n# Icon child\nDetails.\n",
        ]
        let index = WorkspaceIndex.build(
            paths: Array(fixtures.keys),
            textForPath: { fixtures[$0] ?? "" },
            modifiedAtForPath: { _ in .distantPast }
        )
        let tree = WorkspaceSidebarTree.build(from: index.entries, textForPath: { fixtures[$0] ?? "" })

        let controller = WorkspaceSidebarOutlineController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 260, height: 700)
        var expanded: Set<String> = ["projects/README.md", "projects/checklist.md"]
        controller.onExpandedChange = { expanded = $0 }
        controller.update(tree: tree, pinnedItems: [], rootIcon: nil, selection: .home, expandedNodeIDs: expanded)
        controller.view.layoutIfNeeded()

        let collectionView = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)
        XCTAssertEqual(collectionView.numberOfItems(inSection: 1), 4)

        let projectsCell = try XCTUnwrap(
            collectionView.cellForItem(at: IndexPath(item: 0, section: 1)) as? WorkspaceSidebarTreeCell
        )
        let checklistCell = try XCTUnwrap(
            collectionView.cellForItem(at: IndexPath(item: 1, section: 1)) as? WorkspaceSidebarTreeCell
        )
        let iconChildCell = try XCTUnwrap(
            collectionView.cellForItem(at: IndexPath(item: 2, section: 1)) as? WorkspaceSidebarTreeCell
        )
        let plainChildCell = try XCTUnwrap(
            collectionView.cellForItem(at: IndexPath(item: 3, section: 1)) as? WorkspaceSidebarTreeCell
        )

        // Trailing carets appear only on items that have children
        XCTAssertTrue(projectsCell.hasTrailingDisclosureCaret)
        XCTAssertEqual(projectsCell.accessories.count, 1)
        XCTAssertTrue(checklistCell.hasTrailingDisclosureCaret)
        XCTAssertEqual(checklistCell.accessories.count, 1)
        XCTAssertFalse(iconChildCell.hasTrailingDisclosureCaret)
        XCTAssertTrue(iconChildCell.accessories.isEmpty)
        XCTAssertFalse(plainChildCell.hasTrailingDisclosureCaret)
        XCTAssertTrue(plainChildCell.accessories.isEmpty)

        // Tapping the trailing caret toggles expand/collapse directly
        let checklistCaret = try XCTUnwrap(checklistCell.disclosureButtonForTesting)
        XCTAssertEqual(checklistCaret.accessibilityIdentifier, "sidebar-disclosure-projects/checklist.md")
        checklistCaret.sendActions(for: .touchUpInside)
        controller.view.layoutIfNeeded()
        XCTAssertFalse(expanded.contains("projects/checklist.md"))
        XCTAssertEqual(collectionView.numberOfItems(inSection: 1), 2)

        checklistCaret.sendActions(for: .touchUpInside)
        controller.view.layoutIfNeeded()
        XCTAssertTrue(expanded.contains("projects/checklist.md"))
        XCTAssertEqual(collectionView.numberOfItems(inSection: 1), 4)

        // Re-fetch cells after collapse/re-expand (UICollectionView may recycle cells in any order)
        let refreshedProjectsCell = try XCTUnwrap(
            collectionView.cellForItem(at: IndexPath(item: 0, section: 1)) as? WorkspaceSidebarTreeCell
        )
        let refreshedChecklistCell = try XCTUnwrap(
            collectionView.cellForItem(at: IndexPath(item: 1, section: 1)) as? WorkspaceSidebarTreeCell
        )
        let refreshedIconChildCell = try XCTUnwrap(
            collectionView.cellForItem(at: IndexPath(item: 2, section: 1)) as? WorkspaceSidebarTreeCell
        )
        let refreshedPlainChildCell = try XCTUnwrap(
            collectionView.cellForItem(at: IndexPath(item: 3, section: 1)) as? WorkspaceSidebarTreeCell
        )

        // Vertical guide depth matches tree depth
        XCTAssertEqual(refreshedProjectsCell.treeGuideDepth, 0)
        XCTAssertEqual(refreshedChecklistCell.treeGuideDepth, 1)
        XCTAssertEqual(refreshedIconChildCell.treeGuideDepth, 2)
        XCTAssertEqual(refreshedPlainChildCell.treeGuideDepth, 2)

        // Checklist child without explicit icon renders no image; explicit icon still renders
        let checklistConfig = try XCTUnwrap(refreshedChecklistCell.contentConfiguration as? UIListContentConfiguration)
        let iconChildConfig = try XCTUnwrap(refreshedIconChildCell.contentConfiguration as? UIListContentConfiguration)
        let plainChildConfig = try XCTUnwrap(refreshedPlainChildCell.contentConfiguration as? UIListContentConfiguration)
        XCTAssertNotNil(checklistConfig.image)
        XCTAssertEqual(checklistConfig.imageProperties.tintColor, .secondaryLabel)
        XCTAssertNotNil(iconChildConfig.image)
        XCTAssertNil(plainChildConfig.image)

        let homeCell = try XCTUnwrap(
            collectionView.cellForItem(at: IndexPath(item: 0, section: 0)) as? WorkspaceSidebarTreeCell
        )
        let homeConfig = try XCTUnwrap(homeCell.contentConfiguration as? UIListContentConfiguration)
        XCTAssertEqual(homeConfig.imageProperties.tintColor, homeConfig.textProperties.color)
        XCTAssertNotEqual(homeConfig.imageProperties.tintColor, UIColor.spitiAccent)

        // Tapping a collapsed parent expands it; tapping an already-selected parent collapses it
        controller.update(tree: tree, pinnedItems: [], rootIcon: nil, selection: .home, expandedNodeIDs: [])
        controller.view.layoutIfNeeded()
        XCTAssertEqual(collectionView.numberOfItems(inSection: 1), 1)

        controller.collectionView(collectionView, didSelectItemAt: IndexPath(item: 0, section: 1))
        controller.view.layoutIfNeeded()
        XCTAssertTrue(expanded.contains("projects/README.md"))
        XCTAssertEqual(collectionView.numberOfItems(inSection: 1), 2)

        let shouldDeselect = controller.collectionView(collectionView, shouldDeselectItemAt: IndexPath(item: 0, section: 1))
        XCTAssertFalse(shouldDeselect)
        controller.handleTapOnAlreadySelectedNoteForTesting(nodeID: "projects/README.md")
        controller.view.layoutIfNeeded()
        XCTAssertFalse(expanded.contains("projects/README.md"))
        XCTAssertEqual(collectionView.numberOfItems(inSection: 1), 1)
    }

    func testSidebarTreeGuideGeometryMergesConsecutiveChildrenIntoContinuousBars() {
        // Matches Projects -> [Digdig -> [Research thing 1], Highlighter, Mosaico, Spiti+]
        // with 1pt interGroupSpacing between rows
        let rows: [SidebarTreeGuideRow] = [
            SidebarTreeGuideRow(itemIndex: 0, depth: 0, frame: CGRect(x: 8, y: 10, width: 200, height: 24), isSelected: false),
            SidebarTreeGuideRow(itemIndex: 1, depth: 1, frame: CGRect(x: 8, y: 35, width: 200, height: 24), isSelected: false),
            SidebarTreeGuideRow(itemIndex: 2, depth: 2, frame: CGRect(x: 8, y: 60, width: 200, height: 24), isSelected: false),
            SidebarTreeGuideRow(itemIndex: 3, depth: 1, frame: CGRect(x: 8, y: 85, width: 200, height: 24), isSelected: false),
            SidebarTreeGuideRow(itemIndex: 4, depth: 1, frame: CGRect(x: 8, y: 110, width: 200, height: 24), isSelected: false),
            SidebarTreeGuideRow(itemIndex: 5, depth: 1, frame: CGRect(x: 8, y: 135, width: 200, height: 24), isSelected: false),
        ]

        let segments = SidebarTreeGuideGeometry.computeSegments(
            visibleRows: rows,
            previousRowDepth: 0,
            nextRowDepth: 0,
            viewportMinY: 0,
            viewportMaxY: 300,
            capInset: 2
        )

        // Level 0 is ONE continuous segment bridging all 1pt row gaps from Digdig through Spiti+
        // Level 1 is ONE segment covering Research thing 1
        XCTAssertEqual(
            segments,
            [
                SidebarTreeGuideSegment(level: 0, minY: 37, maxY: 157),
                SidebarTreeGuideSegment(level: 1, minY: 62, maxY: 82),
            ]
        )

        // When scrolled mid-subtree, guides extend cleanly to viewport edges without cap insets
        let scrolledSegments = SidebarTreeGuideGeometry.computeSegments(
            visibleRows: Array(rows[2...4]),
            previousRowDepth: 1,
            nextRowDepth: 1,
            viewportMinY: 50,
            viewportMaxY: 140,
            capInset: 2
        )
        XCTAssertEqual(
            scrolledSegments,
            [
                SidebarTreeGuideSegment(level: 0, minY: 50, maxY: 140),
                SidebarTreeGuideSegment(level: 1, minY: 62, maxY: 82),
            ]
        )

        // Verify comfortable horizontal breathing room between guide line and child item
        let standardMetrics = WorkspaceSidebarOutlineController.treeGuideMetrics(isAccessibility: false)
        let gapToChild = standardMetrics.indentStep - standardMetrics.firstGuideOffsetFromLeading - 1.0
        XCTAssertGreaterThanOrEqual(gapToChild, 7.5)
    }

    @MainActor
    func testCompactDrawerModeShowsHomeViewsAndDisablesMultiSelection() {
        let child = WorkspaceSidebarNode(
            id: "note:projects/kitchen.md",
            title: "Kitchen",
            notePath: "projects/kitchen.md",
            logicalPath: "/projects/kitchen",
            childDirectory: "projects/kitchen",
            isDirectory: false,
            iconKind: .document,
            icon: nil,
            children: nil
        )
        let parent = WorkspaceSidebarNode(
            id: "dir:projects",
            title: "Projects",
            notePath: "projects/README.md",
            logicalPath: "/projects",
            childDirectory: "projects",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            children: [child]
        )

        let defaultSummaries = WorkspaceView.defaultHouseholdViews.map {
            ViewSidebarSummary(view: $0, matchingCount: 2, hasUnread: false)
        }

        let pinnedEntries = WorkspaceView.defaultHouseholdViews.map { view in
            WorkspaceEntrySummary(
                path: view.id,
                title: view.title,
                preview: nil,
                updatedAt: Date(),
                tags: [],
                isContact: false,
                isView: true,
                directoryLabel: "views",
                icon: nil,
                isPinned: false
            )
        }
        let summariesByPath = Dictionary(uniqueKeysWithValues: defaultSummaries.map { ($0.view.id.lowercased(), $0) })

        let controller = WorkspaceSidebarOutlineController()
        controller.loadViewIfNeeded()
        controller.update(
            mode: .compactDrawer,
            tree: [parent],
            pinnedViewSummariesByPath: summariesByPath,
            pinnedItems: pinnedEntries,
            rootIcon: nil,
            selection: .home,
            expandedNodeIDs: []
        )

        let collectionView = controller.view.subviews.compactMap { $0 as? UICollectionView }.first
        XCTAssertNotNil(collectionView)
        XCTAssertEqual(collectionView?.allowsMultipleSelection, false)
        // Sections: top (Home), views (Todos, Calendar, Contacts), notes (Projects)
        XCTAssertEqual(collectionView?.numberOfSections, 3)
        XCTAssertEqual(collectionView?.numberOfItems(inSection: 0), 1)
        XCTAssertEqual(collectionView?.numberOfItems(inSection: 1), 3)
        XCTAssertEqual(collectionView?.numberOfItems(inSection: 2), 1)
    }

    func testFilteredMatchesFolderAbbreviationsWithQuickOpenFuzzyMatcher() {
        let entries = [
            makeEntry(path: "projects/kitchen/README.md", title: "Kitchen"),
            makeEntry(path: "projects/kitchen/tiles.md", title: "Tiles"),
            makeEntry(path: "projects/garden/README.md", title: "Garden"),
            makeEntry(path: "errands/groceries.md", title: "Groceries"),
        ]
        let tree = WorkspaceSidebarTree.build(from: entries)

        let abbr = WorkspaceSidebarTree.filtered(tree, matching: "projkit")
        XCTAssertEqual(abbr.nodes.map(\.title), ["Projects"])
        XCTAssertEqual(abbr.nodes.first?.children?.map(\.title), ["Kitchen"])
        XCTAssertFalse(abbr.expandedIDs.isEmpty)

        let leadingSlash = WorkspaceSidebarTree.filtered(tree, matching: "/projkit")
        XCTAssertEqual(leadingSlash.nodes.map(\.title), ["Projects"])
        XCTAssertEqual(leadingSlash.nodes.first?.children?.map(\.title), ["Kitchen"])

        XCTAssertEqual(
            QuickOpenPathFormatting.normalizedFilterPath("/Projects/Kitchen/"),
            "/projects/kitchen"
        )
    }

    @MainActor
    func testSelectedSidebarCellUsesMutedNeutralFillAndLabelTint() throws {
        let controller = WorkspaceSidebarOutlineController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 280, height: 600))
        window.rootViewController = controller
        window.makeKeyAndVisible()

        let defaultSummaries = WorkspaceView.defaultHouseholdViews.map {
            ViewSidebarSummary(view: $0, matchingCount: 5, hasUnread: false)
        }
        let pinnedEntries = WorkspaceView.defaultHouseholdViews.map { view in
            WorkspaceEntrySummary(
                path: view.id,
                title: view.title,
                preview: nil,
                updatedAt: Date(),
                tags: [],
                isContact: false,
                isView: true,
                directoryLabel: "views",
                icon: nil,
                isPinned: false
            )
        }
        let firstViewPath = try XCTUnwrap(defaultSummaries.first?.view.id)
        let summariesByPath = Dictionary(uniqueKeysWithValues: defaultSummaries.map { ($0.view.id.lowercased(), $0) })

        controller.update(
            mode: .fullSidebar,
            tree: [],
            pinnedViewSummariesByPath: summariesByPath,
            pinnedItems: pinnedEntries,
            rootIcon: nil,
            selection: .note(path: firstViewPath),
            expandedNodeIDs: []
        )
        controller.view.layoutIfNeeded()

        let collectionView = try XCTUnwrap(
            controller.view.subviews.compactMap { $0 as? UICollectionView }.first
        )
        collectionView.layoutIfNeeded()

        let selectedIndexPath = try XCTUnwrap(collectionView.indexPathsForSelectedItems?.first)
        let cell = try XCTUnwrap(
            collectionView.cellForItem(at: selectedIndexPath) as? UICollectionViewListCell
        )
        cell.setNeedsUpdateConfiguration()
        cell.updateConfiguration(using: cell.configurationState)

        let bg = try XCTUnwrap(cell.backgroundConfiguration)
        XCTAssertEqual(bg.backgroundColor, .secondarySystemFill)
        XCTAssertNil(bg.visualEffect)

        let content = try XCTUnwrap(cell.contentConfiguration as? UIListContentConfiguration)
        XCTAssertEqual(content.textProperties.color, .label)
        XCTAssertEqual(content.imageProperties.tintColor, .label)
    }

    func testFolderSortSettingRoundTripAndComparator() {
        XCTAssertEqual(SortSpec(rawValue: "alphabetical"), SortSpec(key: .title, direction: .ascending))
        XCTAssertEqual(SortSpec(rawValue: "-alphabetical"), SortSpec(key: .title, direction: .descending))
        XCTAssertEqual(SortSpec(rawValue: "created_at"), SortSpec(key: .createdAt, direction: .ascending))
        XCTAssertEqual(SortSpec(rawValue: "-created_at"), SortSpec(key: .createdAt, direction: .descending))
        XCTAssertEqual(SortSpec(rawValue: "updated_at"), SortSpec(key: .updatedAt, direction: .ascending))
        XCTAssertEqual(SortSpec(rawValue: "-updated_at"), SortSpec(key: .updatedAt, direction: .descending))

        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_001_000)
        let t3 = Date(timeIntervalSince1970: 1_700_002_000)
        let keys = [
            SortableItem(title: "Bravo", canonicalPath: "work/bravo.md", createdAt: t3, updatedAt: t1),
            SortableItem(title: "Alpha", canonicalPath: "work/alpha.md", createdAt: t1, updatedAt: t3),
            SortableItem(title: "Charlie", canonicalPath: "work/charlie.md", createdAt: t2, updatedAt: t2),
        ]

        let alphaAsc = SortSpec(key: .title, direction: .ascending)
        XCTAssertEqual(ItemSorter.sort(keys, by: alphaAsc) { $0 }.map(\.title), ["Alpha", "Bravo", "Charlie"])

        let alphaDesc = SortSpec(key: .title, direction: .descending)
        XCTAssertEqual(ItemSorter.sort(keys, by: alphaDesc) { $0 }.map(\.title), ["Charlie", "Bravo", "Alpha"])

        let createdDesc = SortSpec(key: .createdAt, direction: .descending)
        XCTAssertEqual(ItemSorter.sort(keys, by: createdDesc) { $0 }.map(\.title), ["Bravo", "Charlie", "Alpha"])

        let updatedAsc = SortSpec(key: .updatedAt, direction: .ascending)
        XCTAssertEqual(ItemSorter.sort(keys, by: updatedAsc) { $0 }.map(\.title), ["Bravo", "Charlie", "Alpha"])
    }

    func testFolderSortSettingDoesNotInheritAndPrunesDefault() {
        let target = SettingsPathTarget(scopePath: "/projects/spiti/work", isDirectory: true, displayTitle: "Work")
        let customSort = SortSpec(key: .updatedAt, direction: .descending)
        let updated = LayeredSettingsResolver.updatedSharedDirectoryNodeForFolderSort(customSort, target: target, shared: [:])
        XCTAssertEqual(updated.directoryPath, "/projects/spiti/work")
        let shared = [updated.directoryPath: updated.node!]

        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderSort(groupKey: "g", path: "/projects/spiti/work", local: LocalSettingsDocument(), shared: shared),
            customSort
        )
        // Subfolder does not inherit parent's custom sort
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderSort(groupKey: "g", path: "/projects/spiti/work/sub", local: LocalSettingsDocument(), shared: shared),
            .defaultFolder
        )

        // Resetting back to default prunes the settings node
        let reset = LayeredSettingsResolver.updatedSharedDirectoryNodeForFolderSort(.defaultFolder, target: target, shared: shared)
        XCTAssertNil(reset.node)
    }

    func testSidebarAndDirectoryCardsStayInSyncForSortAndArchived() throws {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_001_000)
        let t3 = Date(timeIntervalSince1970: 1_700_002_000)
        let files: [String: String] = [
            "work/README.md": "# Work\n",
            "work/zeta.md": "# Zeta\n",
            "work/alpha.md": "# Alpha\n",
            "work/old.md": "---\narchived: true\n---\n# Old\n",
        ]
        let createdDates: [String: Date] = [
            "work/README.md": t1,
            "work/zeta.md": t3,
            "work/alpha.md": t1,
            "work/old.md": t2,
        ]
        let updatedDates: [String: Date] = [
            "work/README.md": t1,
            "work/zeta.md": t1,
            "work/alpha.md": t3,
            "work/old.md": t2,
        ]
        let index = WorkspaceIndex.build(
            paths: Array(files.keys),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { updatedDates[$0] ?? t1 },
            createdAtForPath: { createdDates[$0] }
        )

        let createdDesc = SortSpec(key: .createdAt, direction: .descending)
        let sidebarWithoutArchived = WorkspaceSidebarTree.build(
            from: index.entries,
            pathCatalog: index.pathCatalog,
            textForPath: { files[$0] ?? "" },
            sortForDirectory: { dir in dir.lowercased() == "work" ? createdDesc : .defaultFolder },
            showArchivedDirectories: []
        )
        let workChildrenNoArch = try XCTUnwrap(sidebarWithoutArchived.first?.children)
        XCTAssertEqual(workChildrenNoArch.map(\.title), ["Zeta", "Alpha"])

        let cardsWithoutArchived = index.directoryCards(
            forDocumentPath: "work/README.md",
            excludingLinkedInBody: nil,
            includeArchived: false,
            sort: createdDesc
        )
        XCTAssertEqual(cardsWithoutArchived.map(\.title), workChildrenNoArch.map(\.title))

        let sidebarWithArchived = WorkspaceSidebarTree.build(
            from: index.entries,
            pathCatalog: index.pathCatalog,
            textForPath: { files[$0] ?? "" },
            sortForDirectory: { dir in dir.lowercased() == "work" ? createdDesc : .defaultFolder },
            showArchivedDirectories: ["/work"]
        )
        let workChildrenWithArch = try XCTUnwrap(sidebarWithArchived.first?.children)
        XCTAssertEqual(workChildrenWithArch.map(\.title), ["Zeta", "Old", "Alpha"])
        XCTAssertEqual(workChildrenWithArch.map(\.isArchived), [false, true, false])

        let cardsWithArchived = index.directoryCards(
            forDocumentPath: "work/README.md",
            excludingLinkedInBody: nil,
            includeArchived: true,
            sort: createdDesc
        )
        XCTAssertEqual(cardsWithArchived.map(\.title), workChildrenWithArch.map(\.title))
    }

    func testSidebarCollapsesInactiveSiblingsWhenMoreThanFiveSiblings() {
        let now = Date(timeIntervalSince1970: 1_700_500_000)
        let old = now.addingTimeInterval(-12 * 3600) // 12h ago (outside 1h default, inside 24h)
        let recent = now.addingTimeInterval(-1800) // 30m ago (inside 1h default)

        func makeLeaf(_ name: String, updatedAt: Date) -> WorkspaceSidebarNode {
            WorkspaceSidebarNode(
                id: "work/\(name).md",
                title: name,
                notePath: "work/\(name).md",
                logicalPath: "/work/\(name)",
                childDirectory: "work/\(name)",
                isDirectory: false,
                iconKind: .document,
                icon: nil,
                updatedAt: updatedAt,
                children: nil
            )
        }

        let staleFolder = WorkspaceSidebarNode(
            id: "work/stale-sub/README.md",
            title: "StaleSubfolder",
            notePath: "work/stale-sub/README.md",
            logicalPath: "/work/stale-sub",
            childDirectory: "work/stale-sub",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            updatedAt: old,
            children: [makeLeaf("nested-old", updatedAt: old)]
        )

        let activeChildFolder = WorkspaceSidebarNode(
            id: "work/active-sub/README.md",
            title: "ActiveSubfolder",
            notePath: "work/active-sub/README.md",
            logicalPath: "/work/active-sub",
            childDirectory: "work/active-sub",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            updatedAt: old,
            children: [makeLeaf("nested-recent", updatedAt: recent)]
        )

        let nodes: [WorkspaceSidebarNode] = [
            staleFolder,
            activeChildFolder,
            makeLeaf("open", updatedAt: old),
            makeLeaf("recent-open", updatedAt: old),
            makeLeaf("recent-mod", updatedAt: recent),
            makeLeaf("unread", updatedAt: old),
            makeLeaf("stale-1", updatedAt: old),
            makeLeaf("stale-2", updatedAt: old),
        ]

        // Default 1h window: 12h-old items collapse, 30m-old / open / recent-open / unread stay visible
        let collapsed1h = WorkspaceSidebarTree.partitionSiblingsForDisplay(
            nodes,
            isExpanded: false,
            collapseWindow: .oneHour,
            activeNotePaths: ["work/open.md"],
            recentlyOpenedAtByPath: ["work/recent-open.md": recent],
            unseenPaths: ["work/unread.md"],
            now: now
        )
        XCTAssertEqual(collapsed1h.visibleNodes.map(\.title), ["ActiveSubfolder", "open", "recent-open", "recent-mod", "unread"])
        XCTAssertEqual(collapsed1h.collapsedCount, 3)

        // 24h window: 12h-old items stay visible
        let collapsed24h = WorkspaceSidebarTree.partitionSiblingsForDisplay(
            nodes,
            isExpanded: false,
            collapseWindow: .oneDay,
            activeNotePaths: [],
            recentlyOpenedAtByPath: [:],
            unseenPaths: [],
            now: now
        )
        XCTAssertEqual(collapsed24h.visibleNodes.count, nodes.count)
        XCTAssertEqual(collapsed24h.collapsedCount, 0)

        // Never window: nothing collapses
        let neverCollapsed = WorkspaceSidebarTree.partitionSiblingsForDisplay(
            nodes,
            isExpanded: false,
            collapseWindow: .never,
            activeNotePaths: [],
            recentlyOpenedAtByPath: [:],
            unseenPaths: [],
            now: now
        )
        XCTAssertEqual(neverCollapsed.visibleNodes.count, nodes.count)
        XCTAssertEqual(neverCollapsed.collapsedCount, 0)

        // Expanded reveals everything
        let expanded = WorkspaceSidebarTree.partitionSiblingsForDisplay(
            nodes,
            isExpanded: true,
            collapseWindow: .oneHour,
            activeNotePaths: ["work/open.md"],
            recentlyOpenedAtByPath: ["work/recent-open.md": recent],
            unseenPaths: ["work/unread.md"],
            now: now
        )
        XCTAssertEqual(expanded.visibleNodes.count, nodes.count)
        XCTAssertEqual(expanded.collapsedCount, 0)

        // 5 or fewer siblings never collapse
        let fiveNodes = Array(nodes.prefix(5))
        let underThreshold = WorkspaceSidebarTree.partitionSiblingsForDisplay(
            fiveNodes,
            isExpanded: false,
            collapseWindow: .oneHour,
            activeNotePaths: [],
            recentlyOpenedAtByPath: [:],
            unseenPaths: [],
            now: now
        )
        XCTAssertEqual(underThreshold.visibleNodes.count, 5)
        XCTAssertEqual(underThreshold.collapsedCount, 0)
    }

    func testFolderCollapseWindowSettingRoundTripAndPruning() {
        let target = SettingsPathTarget(scopePath: "/projects/spiti/work", isDirectory: true, displayTitle: "Work")
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderCollapseWindow(groupKey: "g", path: "/projects/spiti/work", local: LocalSettingsDocument(), shared: [:]),
            .oneHour
        )
        let updated = LayeredSettingsResolver.updatedSharedDirectoryNodeForFolderCollapseWindow(.never, target: target, shared: [:])
        let shared = [updated.directoryPath: updated.node!]
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderCollapseWindow(groupKey: "g", path: "/projects/spiti/work", local: LocalSettingsDocument(), shared: shared),
            .never
        )
        // Subfolder does not inherit
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderCollapseWindow(groupKey: "g", path: "/projects/spiti/work/sub", local: LocalSettingsDocument(), shared: shared),
            .oneHour
        )
        // Resetting back to default (.oneHour) prunes
        let reset = LayeredSettingsResolver.updatedSharedDirectoryNodeForFolderCollapseWindow(.oneHour, target: target, shared: shared)
        XCTAssertNil(reset.node)
    }

    func testFocusedSubtreeResolvesRootNestedLeafCompanionAndPluginPaths() {
        let entries = [
            makeEntry(path: "projects/README.md", title: "Projects"),
            makeEntry(path: "projects/spiti/README.md", title: "Spiti+"),
            makeEntry(path: "projects/spiti/child-1/README.md", title: "Child 1"),
            makeEntry(path: "projects/spiti/child-1/grandchild.md", title: "Grandchild"),
            makeEntry(path: "projects/spiti/child-2.md", title: "Child 2"),
            makeEntry(path: "projects/other.md", title: "Other"),
        ]
        let catalog = LogicalPathCatalog(storagePaths: entries.map(\.path))
        var tree = WorkspaceSidebarTree.build(from: entries, pathCatalog: catalog)
        tree = WorkspaceSidebarTree.insertingPluginMounts(
            [
                PluginMountPoint(
                    mountID: "mosaico-mount",
                    logicalPath: "/mosaico",
                    parentLogicalPath: "/",
                    title: "Mosaico",
                    pluginID: "mosaico",
                    available: true
                ),
            ],
            virtualChildrenByPath: [
                "/mosaico": [
                    PluginVirtualNode(
                        logicalPath: "/mosaico/household",
                        relPath: "household",
                        title: "#household",
                        resourceKind: "channel",
                        isContainer: false
                    ),
                ],
            ],
            into: tree
        )

        // Root returns top-level tree
        let rootSubtree = WorkspaceSidebarTree.focusedSubtree(
            forNotePath: WorkspacePath.rootStoragePath,
            in: tree,
            pathCatalog: catalog
        )
        XCTAssertNil(rootSubtree.focusNode)
        XCTAssertEqual(rootSubtree.children.map(\.title), ["Projects", "Mosaico"])
        XCTAssertEqual(rootSubtree.childDirectory, "")

        // Nested folder returns only its direct children (with grandchildren preserved inside them)
        let spitiSubtree = WorkspaceSidebarTree.focusedSubtree(
            forNotePath: "projects/spiti/README.md",
            in: tree,
            pathCatalog: catalog
        )
        XCTAssertEqual(spitiSubtree.focusNode?.title, "Spiti+")
        XCTAssertEqual(spitiSubtree.children.map(\.title), ["Child 1", "Child 2"])
        XCTAssertEqual(spitiSubtree.children.first?.children?.map(\.title), ["Grandchild"])
        XCTAssertEqual(spitiSubtree.childDirectory, "projects/spiti")

        // Logical path lookup also resolves the same folder
        let logicalSubtree = WorkspaceSidebarTree.focusedSubtree(
            forNotePath: "/projects/spiti",
            in: tree,
            pathCatalog: catalog
        )
        XCTAssertEqual(logicalSubtree.children.map(\.title), ["Child 1", "Child 2"])

        // Leaf note returns empty children with its companion directory
        let leafSubtree = WorkspaceSidebarTree.focusedSubtree(
            forNotePath: "projects/spiti/child-2.md",
            in: tree,
            pathCatalog: catalog
        )
        XCTAssertEqual(leafSubtree.focusNode?.title, "Child 2")
        XCTAssertTrue(leafSubtree.children.isEmpty)
        XCTAssertEqual(leafSubtree.childDirectory, "projects/spiti/child-2")

        // Virtual plugin mount resolves by logical path
        let pluginSubtree = WorkspaceSidebarTree.focusedSubtree(
            forNotePath: "/mosaico",
            in: tree,
            pathCatalog: catalog
        )
        XCTAssertEqual(pluginSubtree.focusNode?.title, "Mosaico")
        XCTAssertEqual(pluginSubtree.children.map(\.title), ["#household"])

        // Draft (nil) returns empty children
        let draftSubtree = WorkspaceSidebarTree.focusedSubtree(
            forNotePath: nil,
            in: tree,
            pathCatalog: catalog
        )
        XCTAssertTrue(draftSubtree.children.isEmpty)
    }

    @MainActor
    func testFocusedSubtreeModeRendersOnlyChildrenCollapsedExpandableAndWithoutLeafHiding() throws {
        let oldDate = Date(timeIntervalSinceNow: -86_400 * 30)
        let grandchild = WorkspaceSidebarNode(
            id: "projects/spiti/child-1/grandchild.md",
            title: "Grandchild",
            notePath: "projects/spiti/child-1/grandchild.md",
            logicalPath: "/projects/spiti/child-1/grandchild",
            childDirectory: "projects/spiti/child-1/grandchild",
            isDirectory: false,
            iconKind: .document,
            icon: nil,
            updatedAt: oldDate,
            children: nil
        )
        let child1 = WorkspaceSidebarNode(
            id: "projects/spiti/child-1/README.md",
            title: "Child 1",
            notePath: "projects/spiti/child-1/README.md",
            logicalPath: "/projects/spiti/child-1",
            childDirectory: "projects/spiti/child-1",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            updatedAt: oldDate,
            children: [grandchild]
        )
        let extraChildren = (2...7).map { index in
            WorkspaceSidebarNode(
                id: "projects/spiti/child-\(index).md",
                title: "Child \(index)",
                notePath: "projects/spiti/child-\(index).md",
                logicalPath: "/projects/spiti/child-\(index)",
                childDirectory: "projects/spiti/child-\(index)",
                isDirectory: false,
                iconKind: .document,
                icon: nil,
                updatedAt: oldDate,
                children: nil
            )
        }
        let focusedChildren = [child1] + extraChildren

        let controller = WorkspaceSidebarOutlineController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        var selectedPaths: [String] = []
        var expandedUpdates: [Set<String>] = []
        controller.onSelect = { selection in
            if case .note(let path) = selection {
                selectedPaths.append(path)
            }
        }
        controller.onExpandedChange = { expandedUpdates.append($0) }

        controller.update(
            mode: .focusedSubtree,
            tree: focusedChildren,
            pinnedItems: [makeEntry(path: "views/todos.md", title: "Todos")],
            rootIcon: nil,
            selection: nil,
            expandedNodeIDs: []
        )
        controller.view.layoutIfNeeded()

        let collectionView = try XCTUnwrap(
            controller.view.subviews.compactMap { $0 as? UICollectionView }.first
        )
        collectionView.layoutIfNeeded()

        // Only the single `.notes` section is rendered (no Home/Search, no Pinned)
        XCTAssertEqual(collectionView.numberOfSections, 1)
        // All 7 direct children are shown (no collapsed-leaves hiding), and Grandchild stays collapsed
        XCTAssertEqual(collectionView.numberOfItems(inSection: 0), 7)

        // Expanding Child 1 reveals Grandchild in place
        controller.update(
            mode: .focusedSubtree,
            tree: focusedChildren,
            pinnedItems: [],
            rootIcon: nil,
            selection: nil,
            expandedNodeIDs: [child1.id]
        )
        collectionView.layoutIfNeeded()
        XCTAssertEqual(collectionView.numberOfItems(inSection: 0), 8)

        // Selecting Child 1 invokes onSelect directly without mutating expansion state
        expandedUpdates.removeAll()
        controller.collectionView(collectionView, didSelectItemAt: IndexPath(item: 0, section: 0))
        XCTAssertEqual(selectedPaths, [child1.notePath])
        XCTAssertTrue(expandedUpdates.isEmpty)
    }

    private func makeHoistEntry(path: String, title: String, isPinned: Bool = false) -> WorkspaceEntrySummary {
        WorkspaceEntrySummary(
            path: path,
            title: title,
            preview: nil,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            tags: [],
            isContact: false,
            directoryLabel: nil,
            icon: nil,
            isPinned: isPinned
        )
    }

    private func makeNestedHoistFixtureTree() -> [WorkspaceSidebarNode] {
        let entries = [
            makeHoistEntry(path: "README.md", title: "Home"),
            makeHoistEntry(path: "1/README.md", title: "One", isPinned: true),
            makeHoistEntry(path: "1/sibling.md", title: "Sibling In One"),
            makeHoistEntry(path: "1/2/README.md", title: "Two", isPinned: true),
            makeHoistEntry(path: "1/2/3.md", title: "Three"),
            makeHoistEntry(path: "1/2/3/4.md", title: "Four"),
            makeHoistEntry(path: "1/2/other.md", title: "Other In Two"),
            makeHoistEntry(path: "other/README.md", title: "Other Project"),
            makeHoistEntry(path: "other/doc.md", title: "Other Doc"),
            makeHoistEntry(path: "solo-leaf.md", title: "Solo Pinned Leaf", isPinned: true),
        ]
        return WorkspaceSidebarTree.build(from: entries)
    }

    private func collectButtons(in root: UIView) -> [UIButton] {
        var result: [UIButton] = []
        if let button = root as? UIButton {
            result.append(button)
        }
        for subview in root.subviews {
            result.append(contentsOf: collectButtons(in: subview))
        }
        return result
    }

    func testLongestPrefixPinnedContainerMatchesDeepestPinnedAncestorAndExcludesLeaves() throws {
        let tree = makeNestedHoistFixtureTree()
        let pinned: Set<String> = [
            "1/readme.md",
            "1/2/readme.md",
            "solo-leaf.md",
            "1/2/other.md",
        ]

        let matchDeep = WorkspaceSidebarTree.longestPrefixPinnedContainer(
            forNotePath: "1/2/3.md",
            in: tree,
            pinnedPathsLower: pinned
        )
        XCTAssertEqual(matchDeep?.notePath, "1/2/README.md")

        let matchDeeper = WorkspaceSidebarTree.longestPrefixPinnedContainer(
            forNotePath: "1/2/3/4.md",
            in: tree,
            pinnedPathsLower: pinned
        )
        XCTAssertEqual(matchDeeper?.notePath, "1/2/README.md")

        let matchPinnedLeafInContainer = WorkspaceSidebarTree.longestPrefixPinnedContainer(
            forNotePath: "1/2/other.md",
            in: tree,
            pinnedPathsLower: pinned
        )
        XCTAssertEqual(matchPinnedLeafInContainer?.notePath, "1/2/README.md")

        let matchOuter = WorkspaceSidebarTree.longestPrefixPinnedContainer(
            forNotePath: "1/sibling.md",
            in: tree,
            pinnedPathsLower: pinned
        )
        XCTAssertEqual(matchOuter?.notePath, "1/README.md")

        XCTAssertNil(
            WorkspaceSidebarTree.longestPrefixPinnedContainer(
                forNotePath: "solo-leaf.md",
                in: tree,
                pinnedPathsLower: pinned
            )
        )

        XCTAssertNil(
            WorkspaceSidebarTree.longestPrefixPinnedContainer(
                forNotePath: "other/doc.md",
                in: tree,
                pinnedPathsLower: pinned
            )
        )

        let context = try XCTUnwrap(WorkspaceSidebarTree.hoistContext(forRootNotePath: "1/2/README.md", in: tree))
        XCTAssertEqual(context.breadcrumbs.map(\.title), ["Home", "One", "Two"])
        XCTAssertEqual(context.breadcrumbs.map(\.notePath), [nil, "1/README.md", "1/2/README.md"])
        XCTAssertEqual(context.children.map(\.notePath), ["1/2/other.md", "1/2/3.md"])
    }

    func testHoistStateMachineHandlesBreadcrumbDeHoistHysteresisAndUnpinFallback() {
        let tree = makeNestedHoistFixtureTree()
        let pinned: Set<String> = ["1/readme.md", "1/2/readme.md", "solo-leaf.md"]
        var state = WorkspaceSidebarHoistState()

        state.applyNavigation(selection: .note(path: "1/2/3.md"), origin: .sidebar, tree: tree, pinnedPathsLower: pinned)
        XCTAssertEqual(state.hoistRootPath, "1/2/README.md")

        state.applyNavigation(selection: .note(path: "other/doc.md"), origin: .paneFocusSwitch, tree: tree, pinnedPathsLower: pinned)
        XCTAssertEqual(state.hoistRootPath, "1/2/README.md")

        state.applyNavigation(selection: .note(path: "other/doc.md"), origin: .detailNavigation, tree: tree, pinnedPathsLower: pinned)
        XCTAssertEqual(state.hoistRootPath, "1/2/README.md")

        state.applyNavigation(selection: .note(path: "solo-leaf.md"), origin: .sidebar, tree: tree, pinnedPathsLower: pinned)
        XCTAssertEqual(state.hoistRootPath, "1/2/README.md")

        state.applyNavigation(selection: .note(path: "1/2/3.md"), origin: .breadcrumbOverride("1/README.md"), tree: tree, pinnedPathsLower: pinned)
        XCTAssertEqual(state.hoistRootPath, "1/README.md")

        state.applyNavigation(selection: .note(path: "1/2/3.md"), origin: .detailNavigation, tree: tree, pinnedPathsLower: pinned)
        XCTAssertEqual(state.hoistRootPath, "1/2/README.md")

        state.applyNavigation(selection: .note(path: "1/2/3.md"), origin: .breadcrumbOverride(nil), tree: tree, pinnedPathsLower: pinned)
        XCTAssertNil(state.hoistRootPath)
        state.applyNavigation(selection: .note(path: "1/2/3/4.md"), origin: .detailNavigation, tree: tree, pinnedPathsLower: pinned)
        XCTAssertNil(state.hoistRootPath)

        state.applyNavigation(selection: .note(path: "1/2/3.md"), origin: .sidebar, tree: tree, pinnedPathsLower: pinned)
        XCTAssertEqual(state.hoistRootPath, "1/2/README.md")

        state.reconcile(tree: tree, pinnedPathsLower: ["1/readme.md"], currentSelectionNotePath: "1/2/3.md")
        XCTAssertEqual(state.hoistRootPath, "1/README.md")

        state.reconcile(tree: tree, pinnedPathsLower: [], currentSelectionNotePath: "1/2/3.md")
        XCTAssertNil(state.hoistRootPath)
    }

    func testDropOntoNotesEmptyAreaRoutesIntoHoistedRootWhileHomeMovesToVaultRoot() throws {
        let tree = makeNestedHoistFixtureTree()
        let deepNode = try XCTUnwrap(WorkspaceSidebarTree.node(forNotePath: "1/2/3/4.md", in: tree))

        let emptyAreaDecision = WorkspaceSidebarDropLogic.decide(
            payload: .notes([deepNode]),
            target: .notesEmptyArea,
            pinnedPathsLower: ["1/2/readme.md"],
            notesRootDirectory: "1/2",
            notesRootNodeID: "1/2/README.md"
        )
        XCTAssertEqual(
            emptyAreaDecision,
            .move(node: deepNode, toDirectory: "1/2", targetNodeID: "1/2/README.md")
        )

        let homeDecision = WorkspaceSidebarDropLogic.decide(
            payload: .notes([deepNode]),
            target: .home,
            pinnedPathsLower: ["1/2/readme.md"],
            notesRootDirectory: "1/2",
            notesRootNodeID: "1/2/README.md"
        )
        XCTAssertEqual(
            homeDecision,
            .move(node: deepNode, toDirectory: "", targetNodeID: nil)
        )
    }

    @MainActor
    func testSidebarOutlineHoistsSubtreeRebasesDepthsAndWiresBreadcrumbButtons() throws {
        let tree = makeNestedHoistFixtureTree()
        let pinnedEntries = [
            makeHoistEntry(path: "1/README.md", title: "One", isPinned: true),
            makeHoistEntry(path: "1/2/README.md", title: "Two", isPinned: true),
        ]

        let controller = WorkspaceSidebarOutlineController()
        var selectedHoistRoots: [String?] = []
        var openedSelections: [WorkspaceSidebarSelection] = []
        controller.onSelectHoistRoot = { selectedHoistRoots.append($0) }
        controller.onSelect = { openedSelections.append($0) }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 280, height: 520))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        controller.update(
            tree: tree,
            pinnedItems: pinnedEntries,
            rootIcon: nil,
            selection: .note(path: "1/2/3/4.md"),
            expandedNodeIDs: ["1/2/3.md"],
            hoistRootPath: "1/2/README.md"
        )
        controller.view.layoutIfNeeded()

        let collectionView = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)
        collectionView.layoutIfNeeded()

        XCTAssertEqual(controller.visibleNoteRowPathsForTesting, ["1/2/other.md", "1/2/3.md", "1/2/3/4.md"])

        let notesSection = 2
        let threeCell = try XCTUnwrap(
            collectionView.cellForItem(at: IndexPath(item: 1, section: notesSection)) as? WorkspaceSidebarTreeCell
        )
        let fourCell = try XCTUnwrap(
            collectionView.cellForItem(at: IndexPath(item: 2, section: notesSection)) as? WorkspaceSidebarTreeCell
        )
        XCTAssertEqual(threeCell.treeGuideDepth, 0)
        XCTAssertEqual(fourCell.treeGuideDepth, 1)

        let headerCell = try XCTUnwrap(controller.notesSectionHeaderCellForTesting)
        let buttons = collectButtons(in: headerCell)
        let buttonByID = Dictionary(
            buttons.compactMap { btn -> (String, UIButton)? in
                guard let id = btn.accessibilityIdentifier else { return nil }
                return (id, btn)
            },
            uniquingKeysWith: { first, _ in first }
        )

        let homeButton = try XCTUnwrap(buttonByID["sidebar-hoist-crumb-home"])
        let oneButton = try XCTUnwrap(buttonByID["sidebar-hoist-crumb-1/README.md"])
        let twoButton = try XCTUnwrap(buttonByID["sidebar-hoist-crumb-1/2/README.md"])

        homeButton.sendActions(for: .touchUpInside)
        oneButton.sendActions(for: .touchUpInside)
        twoButton.sendActions(for: .touchUpInside)

        XCTAssertEqual(selectedHoistRoots.count, 2)
        XCTAssertNil(selectedHoistRoots[0])
        XCTAssertEqual(selectedHoistRoots[1], "1/README.md")
        XCTAssertEqual(openedSelections, [.note(path: "1/2/README.md")])

        controller.update(
            tree: tree,
            pinnedItems: pinnedEntries,
            rootIcon: nil,
            selection: .note(path: "1/2/README.md"),
            expandedNodeIDs: [],
            hoistRootPath: "1/2/README.md"
        )
        collectionView.layoutIfNeeded()
        XCTAssertEqual(collectionView.indexPathsForSelectedItems, [IndexPath(item: 1, section: 1)])
    }
}

@MainActor
final class FolderSortRegressionTests: XCTestCase {
    private func hostView<V: View>(_ view: V, size: CGSize = CGSize(width: 760, height: 900)) throws -> (UIWindow, UIHostingController<V>) {
        let host = UIHostingController(rootView: view)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        for _ in 0..<5 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
        }
        return (window, host)
    }

    private func collectSubviews<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        var result: [T] = []
        if let typed = root as? T {
            result.append(typed)
        }
        for child in root.subviews {
            result.append(contentsOf: collectSubviews(of: type, in: child))
        }
        return result
    }

    private func collectAccessibilityIdentifiers(in object: AnyObject) -> [String] {
        var ids: [String] = []
        if let identifiable = object as? UIAccessibilityIdentification,
           let id = identifiable.accessibilityIdentifier, !id.isEmpty {
            ids.append(id)
        }
        if let container = object as? NSObject {
            if let elements = container.accessibilityElements as? [AnyObject] {
                for element in elements {
                    ids.append(contentsOf: collectAccessibilityIdentifiers(in: element))
                }
            } else {
                let count = container.accessibilityElementCount()
                if count != NSNotFound && count > 0 {
                    for i in 0..<count {
                        if let element = container.accessibilityElement(at: i) as AnyObject? {
                            ids.append(contentsOf: collectAccessibilityIdentifiers(in: element))
                        }
                    }
                }
            }
        }
        if let view = object as? UIView {
            for child in view.subviews {
                ids.append(contentsOf: collectAccessibilityIdentifiers(in: child))
            }
        }
        return ids
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    func testLinkListKeepsFolderVisibleWhenDescendantIsRecentlyModified() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("reg-descendant-collapse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let now = Date()
        let stale = now.addingTimeInterval(-12 * 3600)
        let recent = now.addingTimeInterval(-300)

        for i in 1...6 {
            store.edit("f\(i)/README.md", text: "# Folder \(i)\n")
            store.setReviewModifiedAt(stale, for: "f\(i)/README.md")
        }
        store.edit("f1/task.md", text: "# Active Task\n")
        store.setReviewModifiedAt(recent, for: "f1/task.md")
        store.edit("README.md", text: """
        # Home

        - [[f1/README|Folder 1]]
        - [[f2/README|Folder 2]]
        - [[f3/README|Folder 3]]
        - [[f4/README|Folder 4]]
        - [[f5/README|Folder 5]]
        - [[f6/README|Folder 6]]
        """)
        store.toggleShowHiddenPaths()
        store.toggleShowHiddenPaths()

        let screen = NavigationStack {
            WorkspaceDocumentScreen(
                path: "README.md",
                isRoot: true,
                autoFocus: false,
                store: store,
                sync: sync,
                onNavigate: { _ in },
                onNavigateBack: {},
                onJumpToHierarchy: { _ in },
                onOpenTagSearch: { _ in }
            )
        }
        let (window, host) = try hostView(screen)
        defer { window.isHidden = true }

        let cv = try XCTUnwrap(collectSubviews(of: SelfSizingLinkListCollectionView.self, in: host.view).first)
        let itemCount = cv.numberOfSections > 0 ? cv.numberOfItems(inSection: 0) : 0
        XCTAssertEqual(itemCount, 1)
    }

    #endif

    func testLocalProseEditUpdatesLastChangedSortOrder() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("reg-local-edit-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("work/README.md", text: "# Work\n")
        store.edit("work/alpha.md", text: "# Alpha\nInitial.\n")
        Thread.sleep(forTimeInterval: 0.03)
        store.edit("work/beta.md", text: "# Beta\nInitial.\n")
        try store.setPersonalPathFolderSort(
            SortSpec(key: .updatedAt, direction: .descending),
            forScopePath: "/work"
        )

        _ = store.sidebarTree
        _ = store.directoryCards(forDocumentPath: "work/README.md", sort: store.folderSort(forScopePath: "/work"))

        Thread.sleep(forTimeInterval: 0.03)
        store.edit("work/alpha.md", text: "# Alpha\nEdited body prose locally.\n")

        let workNode = WorkspaceSidebarTree.node(forNotePath: "work/README.md", in: store.sidebarTree)
        let sidebarTitles = workNode?.children?.map(\.title) ?? []
        let cardTitles = store.directoryCards(
            forDocumentPath: "work/README.md",
            sort: store.folderSort(forScopePath: "/work")
        ).map(\.title)

        XCTAssertEqual(sidebarTitles, ["Alpha", "Beta"])
        XCTAssertEqual(cardTitles, ["Alpha", "Beta"])
    }

    func testImplicitDirectoryCreationTimeAndArchivedParityBetweenSidebarAndDirectoryCards() throws {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_001_000)
        let t3 = Date(timeIntervalSince1970: 1_700_002_000)

        let files: [String: String] = [
            "README.md": "# Home\n",
            "alpha.md": "# Alpha\n",
            "misc/child.md": "# Child\n",
            "only-archived/old.md": "---\narchived: true\n---\n# Old\n",
        ]
        let createdDates: [String: Date] = [
            "README.md": t1,
            "alpha.md": t2,
            "misc/child.md": t1,
            "only-archived/old.md": t1,
        ]
        let updatedDates: [String: Date] = [
            "README.md": t1,
            "alpha.md": t2,
            "misc/child.md": t3,
            "only-archived/old.md": t1,
        ]
        let index = WorkspaceIndex.build(
            paths: Array(files.keys),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { updatedDates[$0] ?? t1 },
            createdAtForPath: { createdDates[$0] }
        )

        let createdAsc = SortSpec(key: .createdAt, direction: .ascending)
        let sidebar = WorkspaceSidebarTree.build(
            from: index.entries,
            pathCatalog: index.pathCatalog,
            textForPath: { files[$0] ?? "" },
            sortForDirectory: { dir in dir.isEmpty ? createdAsc : .defaultFolder },
            showArchivedDirectories: ["/"]
        )
        let cards = index.directoryCards(
            forDocumentPath: "README.md",
            excludingLinkedInBody: nil,
            includeArchived: true,
            sort: createdAsc
        )

        XCTAssertEqual(sidebar.map(\.title), ["Misc", "Alpha"])
        XCTAssertEqual(cards.map(\.title), ["Misc", "Alpha"])
    }

    func testPersonalAndSharedResetToDefaultOverrides() {
        let folderTarget = SettingsPathTarget(scopePath: "/work", isDirectory: false, displayTitle: "Work")
        let childTarget = SettingsPathTarget(scopePath: "/work/task", isDirectory: false, displayTitle: "Task")
        var shared: [String: SettingsNode] = [:]

        // 1. Set non-default sort & collapse window on /work (stored under shared["/"].children["work"])
        for u in LayeredSettingsResolver.updatedSharedDirectoryNodesForFolderSort(
            SortSpec(key: .updatedAt, direction: .descending),
            target: folderTarget,
            shared: shared
        ) {
            if let n = u.node { shared[u.directoryPath] = n } else { shared.removeValue(forKey: u.directoryPath) }
        }
        for u in LayeredSettingsResolver.updatedSharedDirectoryNodesForFolderCollapseWindow(
            .never,
            target: folderTarget,
            shared: shared
        ) {
            if let n = u.node { shared[u.directoryPath] = n } else { shared.removeValue(forKey: u.directoryPath) }
        }

        // 2. Personal override can reset non-default shared setting back to default
        var local = LocalSettingsDocument()
        LayeredSettingsResolver.setPersonalPathFolderSort(.defaultFolder, groupKey: "g", path: "/work", local: &local, shared: shared)
        LayeredSettingsResolver.setPersonalPathFolderCollapseWindow(.oneHour, groupKey: "g", path: "/work", local: &local, shared: shared)
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderSort(groupKey: "g", path: "/work", local: local, shared: shared),
            .defaultFolder
        )
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderCollapseWindow(groupKey: "g", path: "/work", local: local, shared: shared),
            .oneHour
        )

        // 3. Any child setting under /work creates shared["/work"]; resetting shared /work to default clears stale parent child too
        if let u3 = LayeredSettingsResolver.updatedSharedDirectoryNodeForHidden(true, target: childTarget, shared: shared) {
            shared[u3.directoryPath] = u3.node
        }
        for u in LayeredSettingsResolver.updatedSharedDirectoryNodesForFolderSort(.defaultFolder, target: folderTarget, shared: shared) {
            if let n = u.node { shared[u.directoryPath] = n } else { shared.removeValue(forKey: u.directoryPath) }
        }
        for u in LayeredSettingsResolver.updatedSharedDirectoryNodesForFolderCollapseWindow(.default, target: folderTarget, shared: shared) {
            if let n = u.node { shared[u.directoryPath] = n } else { shared.removeValue(forKey: u.directoryPath) }
        }
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderSort(groupKey: "g", path: "/work", local: LocalSettingsDocument(), shared: shared),
            .defaultFolder
        )
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderCollapseWindow(groupKey: "g", path: "/work", local: LocalSettingsDocument(), shared: shared),
            .default
        )
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    func testUnlinkedChildrenFooterCollapsesAndKeepsSortMenuForArchivedOnlyFolder() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("reg-footer-collapse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let stale = Date().addingTimeInterval(-12 * 3600)

        store.edit("work/README.md", text: "# Work\n")
        for i in 1...7 {
            store.edit("work/item-\(i).md", text: "# Item \(i)\n")
            store.setReviewModifiedAt(stale, for: "work/item-\(i).md")
        }
        store.edit("archived-only/README.md", text: "# Archived Only\n")
        store.edit("archived-only/old.md", text: "---\narchived: true\n---\n# Old\n")
        store.toggleShowHiddenPaths()
        store.toggleShowHiddenPaths()

        let workState = UnlinkedChildrenFooterView.resolveFooterState(
            store: store,
            path: "work/README.md",
            isContact: false,
            isDraft: false,
            bodyLinkedTargets: [],
            showHiddenPaths: false,
            showArchived: false,
            folderSort: .defaultFolder,
            collapseWindow: .oneHour,
            isExpandedForCollapsedItems: false
        )
        XCTAssertTrue(workState.displayedChildren.isEmpty)
        XCTAssertEqual(workState.collapsedCount, 7)
        XCTAssertTrue(workState.shouldRender)

        let workScreen = NavigationStack {
            WorkspaceDocumentScreen(
                path: "work/README.md",
                isRoot: false,
                autoFocus: false,
                store: store,
                sync: sync,
                onNavigate: { _ in },
                onNavigateBack: {},
                onJumpToHierarchy: { _ in },
                onOpenTagSearch: { _ in }
            )
        }
        let (window1, host1) = try hostView(workScreen)
        defer { window1.isHidden = true }
        XCTAssertTrue(collectSubviews(of: LinkListDisplayCell.self, in: host1.view).isEmpty)

        let archivedOnlyState = UnlinkedChildrenFooterView.resolveFooterState(
            store: store,
            path: "archived-only/README.md",
            isContact: false,
            isDraft: false,
            bodyLinkedTargets: [],
            showHiddenPaths: false,
            showArchived: false,
            folderSort: .defaultFolder,
            collapseWindow: .oneHour,
            isExpandedForCollapsedItems: false
        )
        XCTAssertTrue(archivedOnlyState.displayedChildren.isEmpty)
        XCTAssertEqual(archivedOnlyState.collapsedCount, 0)
        XCTAssertTrue(archivedOnlyState.hasHiddenArchivedChildren)
        XCTAssertTrue(archivedOnlyState.shouldRender)

        let archivedRevealedState = UnlinkedChildrenFooterView.resolveFooterState(
            store: store,
            path: "archived-only/README.md",
            isContact: false,
            isDraft: false,
            bodyLinkedTargets: [],
            showHiddenPaths: false,
            showArchived: true,
            folderSort: .defaultFolder,
            collapseWindow: .oneHour,
            isExpandedForCollapsedItems: false
        )
        XCTAssertEqual(archivedRevealedState.displayedChildren.map(\.title), ["Old"])
    }

    #endif

    func testSynthesizedDirectoryIncludesArchivedItemsInUnifiedLinkList() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("reg-synth-archived-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)

        store.edit("work/sub/active.md", text: "# Active Note\n")
        store.edit("work/sub/archived-note.md", text: "---\narchived: true\n---\n# Archived Note\n")
        store.setShowArchived(true, forScopePath: "/work/sub")

        let screen = NavigationStack {
            WorkspaceDocumentScreen(
                path: "work/sub.md",
                isRoot: false,
                autoFocus: false,
                store: store,
                sync: sync,
                onNavigate: { _ in },
                onNavigateBack: {},
                onJumpToHierarchy: { _ in },
                onOpenTagSearch: { _ in }
            )
        }
        let (window, host) = try hostView(screen)
        defer { window.isHidden = true }

        let cells = collectSubviews(of: LinkListDisplayCell.self, in: host.view)
        let ids = cells.compactMap(\.accessibilityIdentifier)
        XCTAssertFalse(ids.contains("unlinked-child-row-work/sub/archived-note.md"))
        XCTAssertEqual(collectSubviews(of: SelfSizingLinkListCollectionView.self, in: host.view).count, 1)
    }

    func testSidebarOutlineDrawsTreeGuidesForCollapsedMoreRow() throws {
        let now = Date()
        let stale = now.addingTimeInterval(-12 * 3600)
        var children: [WorkspaceSidebarNode] = []
        for i in 1...6 {
            children.append(
                WorkspaceSidebarNode(
                    id: "projects/leaf-\(i).md",
                    title: "Leaf \(i)",
                    notePath: "projects/leaf-\(i).md",
                    logicalPath: "/projects/leaf-\(i)",
                    childDirectory: "projects/leaf-\(i)",
                    isDirectory: false,
                    iconKind: .document,
                    icon: nil,
                    updatedAt: stale,
                    children: nil
                )
            )
        }
        let parent = WorkspaceSidebarNode(
            id: "projects/README.md",
            title: "Projects",
            notePath: "projects/README.md",
            logicalPath: "/projects",
            childDirectory: "projects",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            updatedAt: now,
            children: children
        )

        let controller = WorkspaceSidebarOutlineController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 280, height: 600))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        controller.update(
            tree: [parent],
            pinnedItems: [],
            rootIcon: nil,
            selection: .home,
            expandedNodeIDs: ["projects/README.md"]
        )
        controller.view.layoutIfNeeded()

        let collectionView = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)
        collectionView.layoutIfNeeded()
        XCTAssertEqual(collectionView.numberOfItems(inSection: 1), 2)

        let moreCell = try XCTUnwrap(
            collectionView.cellForItem(at: IndexPath(item: 1, section: 1)) as? WorkspaceSidebarTreeCell
        )
        XCTAssertEqual(moreCell.treeGuideDepth, 1)

        let overlay = try XCTUnwrap(
            collectionView.subviews.first { String(describing: type(of: $0)).contains("TreeGuidesOverlay") }
        )
        XCTAssertFalse(overlay.isHidden)
    }
}

import Foundation
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SpitiExtensionPoints
import SwiftUI
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

final class WorkspaceSidebarTreeTests: XCTestCase {
    func testPinsAndIconsIncludeDirectoryNotesAndContacts() throws {
        let fixtures = [
            "home.md": "---\npinned: true\n---\n# Household",
            "build.md": "---\nicon: 🏗️\npinned: true\n---\n# House Construction",
            "people/casey.md": "---\ntype: contact\nicon: 👤\npinned: true\n---\n# Casey",
            "build/permits.md": "---\nicon: 📦\n---\n# Permits",
        ]
        let index = WorkspaceIndex.build(paths: Array(fixtures.keys), textForPath: { fixtures[$0] ?? "" },
                                         modifiedAtForPath: { _ in .distantPast })
        XCTAssertEqual(Set(index.pinnedItems.map(\.path)), ["home.md", "build.md", "people/casey.md"])
        XCTAssertEqual(index.recentItems(excludingPinned: true).map(\.path), ["build/permits.md"])
        XCTAssertEqual(index.contacts.first?.icon, "👤")
        let directory = try XCTUnwrap(WorkspaceSidebarTree.build(from: index.entries).first)
        XCTAssertEqual(directory.icon, "🏗️")
        XCTAssertEqual(directory.children?.first?.icon, "📦")
        XCTAssertEqual(index.iconsByPath["build.md"], "🏗️")
    }

    private func makeEntry(path: String, title: String, isContact: Bool = false) -> WorkspaceEntrySummary {
        WorkspaceEntrySummary(
            path: path,
            title: title,
            preview: nil,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            tags: [],
            documentKind: isContact ? .contact : .note,
            directoryLabel: nil,
            icon: nil,
            isPinned: false
        )
    }

    private func activityEntry(
        _ path: String,
        updatedAt: Date,
        kind: NoteDocument.DocumentKind = .note,
        admitted: Bool = true,
        hidden: Bool = false
    ) -> WorkspaceEntrySummary {
        var entry = WorkspaceEntrySummary(
            path: path,
            title: path,
            preview: nil,
            updatedAt: updatedAt,
            tags: [],
            documentKind: kind,
            directoryLabel: nil,
            icon: nil,
            isPinned: false
        )
        entry.isDiscoveryAdmitted = admitted
        entry.isHidden = hidden
        return entry
    }

    func testLinkListActivitySnapshotPreservesEveryDirectActivityReasonAtCutoff() {
        let cutoff = Date(timeIntervalSince1970: 1_800_000_000)
        let stale = activityEntry("Projects/App.md", updatedAt: cutoff.addingTimeInterval(-1))
        let modifiedAtCutoff = activityEntry("Projects/Modified.md", updatedAt: cutoff)

        XCTAssertTrue(LinkListActivitySnapshot.isDirectlyActive(
            stale,
            recentCutoff: cutoff,
            activeLowerPath: "projects/app.md",
            recentOpens: [:],
            unseenLower: []
        ))
        XCTAssertTrue(LinkListActivitySnapshot.isDirectlyActive(
            stale,
            recentCutoff: cutoff,
            activeLowerPath: nil,
            recentOpens: ["projects/app.md": cutoff],
            unseenLower: []
        ))
        XCTAssertTrue(LinkListActivitySnapshot.isDirectlyActive(
            stale,
            recentCutoff: cutoff,
            activeLowerPath: nil,
            recentOpens: [:],
            unseenLower: ["projects/app.md"]
        ))
        XCTAssertTrue(LinkListActivitySnapshot.isDirectlyActive(
            modifiedAtCutoff,
            recentCutoff: cutoff,
            activeLowerPath: nil,
            recentOpens: [:],
            unseenLower: []
        ))
        XCTAssertFalse(LinkListActivitySnapshot.isDirectlyActive(
            stale,
            recentCutoff: cutoff,
            activeLowerPath: nil,
            recentOpens: ["projects/app.md": cutoff.addingTimeInterval(-1)],
            unseenLower: []
        ))
    }

    func testLinkListActivitySnapshotIndexesOnlyEligibleDescendants() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = now.addingTimeInterval(-7_200)
        let recent = now.addingTimeInterval(-60)
        let root = activityEntry("home.md", updatedAt: old)
        let projects = activityEntry("projects.md", updatedAt: old)
        let app = activityEntry("projects/app.md", updatedAt: old)
        let app2 = activityEntry("projects/app2.md", updatedAt: old)
        let hidden = activityEntry("hidden.md", updatedAt: old)
        let rejected = activityEntry("rejected.md", updatedAt: old)
        let people = activityEntry("people.md", updatedAt: old)
        let entries = [
            root,
            projects,
            app,
            app2,
            hidden,
            rejected,
            people,
            activityEntry("projects/app/nested/log.md", updatedAt: recent),
            activityEntry("projects/app2/stale.md", updatedAt: old),
            activityEntry("hidden/recent.md", updatedAt: recent, hidden: true),
            activityEntry("rejected/recent.md", updatedAt: recent, admitted: false),
            activityEntry("people/alex.md", updatedAt: recent, kind: .contact),
        ]
        let pathCatalog = LogicalPathCatalog(storagePaths: entries.map(\.path))
        let snapshot = LinkListActivitySnapshot(
            entries: entries,
            pathCatalog: pathCatalog,
            showHiddenPaths: false,
            recentCutoff: now.addingTimeInterval(-3_600),
            activeLowerPath: nil,
            recentOpens: [:],
            unseenLower: []
        )

        let rootDirectory = try XCTUnwrap(LinkListActivitySnapshot.companionDirectory(of: root, pathCatalog: pathCatalog))
        let projectsDirectory = try XCTUnwrap(LinkListActivitySnapshot.companionDirectory(of: projects, pathCatalog: pathCatalog))
        let appDirectory = try XCTUnwrap(LinkListActivitySnapshot.companionDirectory(of: app, pathCatalog: pathCatalog))
        let app2Directory = try XCTUnwrap(LinkListActivitySnapshot.companionDirectory(of: app2, pathCatalog: pathCatalog))
        let hiddenDirectory = try XCTUnwrap(LinkListActivitySnapshot.companionDirectory(of: hidden, pathCatalog: pathCatalog))
        let rejectedDirectory = try XCTUnwrap(LinkListActivitySnapshot.companionDirectory(of: rejected, pathCatalog: pathCatalog))
        let peopleDirectory = try XCTUnwrap(LinkListActivitySnapshot.companionDirectory(of: people, pathCatalog: pathCatalog))

        XCTAssertFalse(
            snapshot.containsActiveDescendant(in: rootDirectory),
            "A root link without an eligible descendant must remain inactive"
        )
        XCTAssertTrue(snapshot.containsActiveDescendant(in: projectsDirectory))
        XCTAssertTrue(snapshot.containsActiveDescendant(in: appDirectory))
        XCTAssertFalse(
            snapshot.containsActiveDescendant(in: app2Directory),
            "Sibling prefix app2 must not be rescued by activity under app"
        )
        XCTAssertFalse(snapshot.containsActiveDescendant(in: hiddenDirectory))
        XCTAssertFalse(snapshot.containsActiveDescendant(in: rejectedDirectory))
        XCTAssertFalse(snapshot.containsActiveDescendant(in: peopleDirectory))

        let showingHidden = LinkListActivitySnapshot(
            entries: entries,
            pathCatalog: pathCatalog,
            showHiddenPaths: true,
            recentCutoff: now.addingTimeInterval(-3_600),
            activeLowerPath: nil,
            recentOpens: [:],
            unseenLower: []
        )
        XCTAssertTrue(showingHidden.containsActiveDescendant(in: hiddenDirectory))
    }

    @MainActor
    func testLinkListProjectionPreservesResultsBypassesAndNavigationCoherence() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-link-list-projection-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let now = Date()
        let old = now.addingTimeInterval(-7_200)
        let recent = now.addingTimeInterval(-60)
        let totalFolders = LinkListDisplayProjection.siblingCollapseTriggerCount + 2
        let keepCount = LinkListDisplayProjection.siblingCollapseKeepCount
        for index in 1...totalFolders {
            let name = String(format: "f%02d", index)
            store.edit("\(name).md", text: "# Folder \(name)\n")
            store.setReviewModifiedAt(old, for: "\(name).md")
        }
        store.edit("f10/task.md", text: "# Task\n")
        store.setReviewModifiedAt(old, for: "f10/task.md")
        store.edit("home.md", text: "# Home\n")

        let folderItems = (1...totalFolders).map { index -> SegmentedLinkListItem in
            let name = String(format: "f%02d", index)
            return SegmentedLinkListItem(target: "\(name).md", label: "Folder \(name)", alias: nil, usesWikilink: false)
        }
        let items = folderItems + [SegmentedLinkListItem(target: "missing.md", label: "Missing", alias: nil, usesWikilink: false)]
        let keptTargets = (1...keepCount).map { String(format: "f%02d.md", $0) }
        let displayOptions = LinkListDisplayOptions(
            folderSort: .defaultFolder,
            collapseWindow: .oneHour,
            appliesFolderOrdering: true
        )

        func project(
            _ projectedItems: [SegmentedLinkListItem]? = nil,
            expanded: Bool = false,
            options projectedOptions: LinkListDisplayOptions? = nil
        ) -> LinkListProjection {
            LinkListDisplayProjection.project(
                items: projectedItems ?? items,
                store: store,
                parentPath: "home.md",
                options: projectedOptions ?? displayOptions,
                isExpanded: expanded,
                now: now
            )
        }

        var projection = project()
        XCTAssertEqual(projection.displayed.map(\.target), keptTargets + ["missing.md"])
        XCTAssertEqual(projection.collapsedCount, totalFolders - keepCount)
        XCTAssertTrue(projection.appliesFolderOrdering)

        store.setReviewModifiedAt(recent, for: "f10/task.md")
        projection = project()
        XCTAssertEqual(projection.displayed.map(\.target), keptTargets + ["f10.md", "missing.md"])
        XCTAssertEqual(projection.collapsedCount, totalFolders - keepCount - 1)

        let token = UUID()
        store.beginViewing(token: token, path: "f11.md")
        projection = project()
        XCTAssertEqual(projection.displayed.map(\.target), keptTargets + ["f10.md", "f11.md", "missing.md"])
        XCTAssertEqual(projection.collapsedCount, totalFolders - keepCount - 2)

        XCTAssertEqual(project(expanded: true).displayed.map(\.target), items.map(\.target))
        XCTAssertEqual(project(expanded: true).collapsedCount, 0)
        var never = displayOptions
        never.collapseWindow = .never
        XCTAssertEqual(project(options: never).displayed.map(\.target), items.map(\.target))
        let atTrigger = Array(items.prefix(LinkListDisplayProjection.siblingCollapseTriggerCount))
        XCTAssertEqual(project(atTrigger).displayed.map(\.target), atTrigger.map(\.target))

        let session = SegmentedEditorSession()
        session.store = store
        session.path = "home.md"
        session.loadFromBody(items.map { "- [\($0.label)](\($0.target))" }.joined(separator: "\n"))
        session.syncLinkListDisplayOptions(displayOptions)
        guard case .linkList(let blockID, _) = session.parsed.blocks.first else {
            return XCTFail("Expected link-list block")
        }
        let sessionProjection = session.linkListProjection(for: blockID, now: now)
        XCTAssertEqual(sessionProjection.displayed.map(\.target), projection.displayed.map(\.target))
        XCTAssertEqual(session.displayedLinkItemIDs(for: blockID), sessionProjection.displayed.map(\.id))
        XCTAssertTrue(session.isGapBoundary(at: 0))
        XCTAssertTrue(session.isGapBoundary(at: 1))
    }

    func testBuildsNestedFoldersAndCompanionNoteHierarchyAndExcludesRootAndContacts() {
        let entries = [
            makeEntry(path: "home.md", title: "Household Home"),
            makeEntry(path: "contacts/maria-garcia.md", title: "Maria Garcia", isContact: true),
            makeEntry(path: "projects/plumber.md", title: "Local Plumber", isContact: true),
            makeEntry(path: "crm.md", title: "CRM Notes"),
            makeEntry(path: "projects.md", title: "Projects"),
            makeEntry(path: "projects/project-1.md", title: "Project 1"),
            makeEntry(path: "something-else.md", title: "Something else"),
            makeEntry(path: "something-else/child-1.md", title: "Child 1"),
            makeEntry(path: "something-else/child-1/child-1-1.md", title: "Child 1.1"),
        ]

        let tree = WorkspaceSidebarTree.build(from: entries)

        XCTAssertEqual(tree.map(\.title), ["CRM Notes", "Household Home", "Projects", "Something else"])

        let crmFolder = tree[0]
        XCTAssertFalse(crmFolder.isDirectory)
        XCTAssertEqual(crmFolder.notePath, "crm.md")

        let homeNote = tree[1]
        XCTAssertFalse(homeNote.isDirectory)
        XCTAssertEqual(homeNote.notePath, "home.md")

        let projects = tree[2]
        XCTAssertFalse(projects.isDirectory)
        XCTAssertEqual(projects.notePath, "projects.md")
        XCTAssertEqual(projects.childDirectory, "projects")
        XCTAssertEqual(projects.children?.map(\.title), ["Project 1"])
        XCTAssertEqual(projects.children?.first?.notePath, "projects/project-1.md")
        XCTAssertNil(projects.children?.first?.children)

        let somethingElse = tree[3]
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
            makeEntry(path: "home.md", title: "Household Home"),
            makeEntry(path: "house-construction.md", title: "House construction"),
            makeEntry(path: "house-construction/budget.md", title: "Budget"),
            makeEntry(path: "house-construction/excavation-calls.md", title: "Excavation calls"),
            makeEntry(path: "house-construction/permits.md", title: "Permits"),
            makeEntry(path: "trips.md", title: "Trips"),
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
            makeEntry(path: "home.md", title: "Household Home"),
            makeEntry(path: "3.md", title: "Kitchen renovation"),
            makeEntry(path: "house-construction.md", title: "House construction"),
            makeEntry(path: "house-construction/excavation-calls.md", title: "Excavation calls"),
            makeEntry(path: "people/dr-patel.md", title: "Dr. Patel", isContact: true),
            makeEntry(path: "projects/maria-garcia.md", title: "Maria Garcia", isContact: true),
        ]
        let index = WorkspaceIndex(entries: entries, allTags: [], contactTags: [])

        // Top-level peer notes have no parent and list other top-level notes as siblings
        let homeHierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: "home.md",
            draftDirectory: nil,
            in: index
        )
        XCTAssertTrue(homeHierarchy.parents.isEmpty)
        XCTAssertEqual(homeHierarchy.siblings.map(\.title), ["House construction", "Household Home", "Kitchen renovation"])

        // Top-level note has no parent and lists all peer top-level notes as siblings
        let topHierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: "3.md",
            draftDirectory: nil,
            in: index
        )
        XCTAssertTrue(topHierarchy.parents.isEmpty)
        XCTAssertEqual(topHierarchy.siblings.map(\.title), ["House construction", "Household Home", "Kitchen renovation"])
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
        store.edit("home.md", text: "# Home\n- [Manual test](manual-test.md)\n")
        store.edit("family.md", text: "# Family\n- [ ] Buy dress\n")
        store.edit("crm/pantelis.md", text: "# Pantelis\n")
        store.edit("manual-test.md", text: """
        # Manual test
        Call [Pantelis](crm/pantelis.md)
        ![Photo](assets/sample.jpg)
        """)
        store.edit("manual-test/sub.md", text: "# Sub\nBack to [Manual](../manual-test.md)\n")

        let tree = WorkspaceSidebarTree.build(from: store.index.entries)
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
        XCTAssertTrue(store.text(for: "home.md").contains("[Manual test](family/manual-test.md)"))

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
            documentKind: .note,
            directoryLabel: nil,
            icon: nil,
            isPinned: true
        )
        let tree = WorkspaceSidebarTree.build(from: entries)

        let controller = WorkspaceSidebarOutlineController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 260, height: 700)
        controller.update(tree: tree, pinnedItems: [], selection: .note(path: "home.md"), expandedNodeIDs: [])
        controller.view.layoutIfNeeded()

        let collectionView = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)
        XCTAssertEqual(collectionView.numberOfSections, 1)
        XCTAssertEqual(collectionView.numberOfItems(inSection: 0), 2)

        controller.update(tree: tree, pinnedItems: [pinnedEntry], selection: .note(path: "home.md"), expandedNodeIDs: [])
        controller.view.layoutIfNeeded()
        XCTAssertEqual(collectionView.numberOfSections, 2)
        XCTAssertEqual(collectionView.numberOfItems(inSection: 0), 1)
        XCTAssertEqual(collectionView.numberOfItems(inSection: 1), 2)

        controller.update(tree: tree, pinnedItems: [], selection: .note(path: "home.md"), expandedNodeIDs: [])
        controller.view.layoutIfNeeded()
        XCTAssertEqual(collectionView.numberOfSections, 1)
        XCTAssertEqual(collectionView.numberOfItems(inSection: 0), 2)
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
            notePath: "projects.md",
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
                documentKind: .view,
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
            selection: .note(path: "home.md"),
            expandedNodeIDs: []
        )

        let collectionView = controller.view.subviews.compactMap { $0 as? UICollectionView }.first
        XCTAssertNotNil(collectionView)
        XCTAssertEqual(collectionView?.allowsMultipleSelection, false)
        // Sections: Pinned (Todos, Calendar, Contacts), Notes (Projects)
        XCTAssertEqual(collectionView?.numberOfSections, 2)
        XCTAssertEqual(collectionView?.numberOfItems(inSection: 0), 3)
        XCTAssertEqual(collectionView?.numberOfItems(inSection: 1), 1)
    }

    func testFilteredMatchesFolderAbbreviationsWithQuickOpenFuzzyMatcher() {
        let entries = [
            makeEntry(path: "projects/kitchen.md", title: "Kitchen"),
            makeEntry(path: "projects/kitchen/tiles.md", title: "Tiles"),
            makeEntry(path: "projects/garden.md", title: "Garden"),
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
                documentKind: .view,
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
        let updated = LayeredSettingsResolver.updatedSharedDirectoryNodesForFolderSort(customSort, target: target, shared: [:])[0]
        XCTAssertEqual(updated.directoryPath, "/projects/spiti/work")
        let shared = [updated.directoryPath: updated.node!]

        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderSort(path: "/projects/spiti/work", shared: shared),
            customSort
        )
        // Subfolder does not inherit parent's custom sort
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderSort(path: "/projects/spiti/work/sub", shared: shared),
            .defaultFolder
        )

        // Resetting back to default prunes the settings node
        let reset = LayeredSettingsResolver.updatedSharedDirectoryNodesForFolderSort(.defaultFolder, target: target, shared: shared)[0]
        XCTAssertNil(reset.node)
    }

    func testSidebarAndDirectoryCardsStayInSyncForSortAndArchived() throws {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_001_000)
        let t3 = Date(timeIntervalSince1970: 1_700_002_000)
        let files: [String: String] = [
            "work.md": "# Work\n",
            "work/zeta.md": "# Zeta\n",
            "work/alpha.md": "# Alpha\n",
            "work/old.md": "---\narchived: true\n---\n# Old\n",
        ]
        let createdDates: [String: Date] = [
            "work.md": t1,
            "work/zeta.md": t3,
            "work/alpha.md": t1,
            "work/old.md": t2,
        ]
        let updatedDates: [String: Date] = [
            "work.md": t1,
            "work/zeta.md": t1,
            "work/alpha.md": t3,
            "work/old.md": t2,
        ]
        let index = WorkspaceIndex.build(
            paths: Array(files.keys),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { updatedDates[$0] ?? t1 },
            createdAtForPath: { createdDates[$0] },
            activePaths: Set(files.keys).subtracting(["work/old.md"])
        )

        let createdDesc = SortSpec(key: .createdAt, direction: .descending)
        let sidebarWithoutArchived = WorkspaceSidebarTree.build(
            from: index.entries,
            pathCatalog: index.pathCatalog,
            sortForDirectory: { dir in dir.lowercased() == "work" ? createdDesc : .defaultFolder }
        )
        let workChildrenNoArch = try XCTUnwrap(sidebarWithoutArchived.first?.children)
        XCTAssertEqual(workChildrenNoArch.map(\.title), ["Zeta", "Alpha"])

        let cardsWithoutArchived = index.directoryCards(
            forDocumentPath: "work.md",
            excludingLinkedInBody: nil,
            sort: createdDesc
        )
        XCTAssertEqual(cardsWithoutArchived.map(\.title), workChildrenNoArch.map(\.title))

    }

    func testFolderCollapseWindowSettingRoundTripAndPruning() {
        let target = SettingsPathTarget(scopePath: "/projects/spiti/work", isDirectory: true, displayTitle: "Work")
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderCollapseWindow(path: "/projects/spiti/work", shared: [:]),
            .oneHour
        )
        let updated = LayeredSettingsResolver.updatedSharedDirectoryNodesForFolderCollapseWindow(.never, target: target, shared: [:])[0]
        let shared = [updated.directoryPath: updated.node!]
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderCollapseWindow(path: "/projects/spiti/work", shared: shared),
            .never
        )
        // Subfolder does not inherit
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderCollapseWindow(path: "/projects/spiti/work/sub", shared: shared),
            .oneHour
        )
        // Resetting back to default (.oneHour) prunes
        let reset = LayeredSettingsResolver.updatedSharedDirectoryNodesForFolderCollapseWindow(.oneHour, target: target, shared: shared)[0]
        XCTAssertNil(reset.node)
    }

    @MainActor
    func testCompactDrawerSelectsScrollsToDeepNoteAndClearsSelectionForUnlistedPage() throws {
        let now = Date()
        var fillerNodes: [WorkspaceSidebarNode] = (1...25).map { index in
            WorkspaceSidebarNode(
                id: "filler-\(index).md",
                title: "Filler \(index)",
                notePath: "filler-\(index).md",
                logicalPath: "/filler-\(index)",
                childDirectory: "filler-\(index)",
                isDirectory: false,
                iconKind: .document,
                icon: nil,
                updatedAt: now,
                children: nil
            )
        }
        let targetLeaf = WorkspaceSidebarNode(
            id: "projects/spiti/child-1/target.md",
            title: "Target Leaf",
            notePath: "projects/spiti/child-1/target.md",
            logicalPath: "/projects/spiti/child-1/target",
            childDirectory: "projects/spiti/child-1/target",
            isDirectory: false,
            iconKind: .document,
            icon: "🎨",
            updatedAt: now,
            children: nil
        )
        let child1 = WorkspaceSidebarNode(
            id: "projects/spiti/child-1.md",
            title: "Child 1",
            notePath: "projects/spiti/child-1.md",
            logicalPath: "/projects/spiti/child-1",
            childDirectory: "projects/spiti/child-1",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            updatedAt: now,
            children: [targetLeaf]
        )
        let projects = WorkspaceSidebarNode(
            id: "projects.md",
            title: "Projects",
            notePath: "projects.md",
            logicalPath: "/projects",
            childDirectory: "projects",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            updatedAt: now,
            children: fillerNodes + [child1]
        )
        let rootNodes = [projects]

        let controller = WorkspaceSidebarOutlineController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 300))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let ancestors = WorkspaceSidebarTree.ancestorIDs(
            forNotePath: targetLeaf.notePath,
            in: rootNodes
        )
        XCTAssertEqual(ancestors, [projects.id, child1.id])

        controller.update(
            mode: .compactDrawer,
            tree: rootNodes,
            pinnedItems: [],
            selection: .note(path: targetLeaf.notePath),
            expandedNodeIDs: ancestors,
            scrollToSelectionToken: 1
        )
        controller.view.layoutIfNeeded()

        let collectionView = try XCTUnwrap(
            controller.view.subviews.compactMap { $0 as? UICollectionView }.first
        )
        collectionView.layoutIfNeeded()

        let selectedIndexPaths = collectionView.indexPathsForSelectedItems ?? []
        XCTAssertEqual(selectedIndexPaths.count, 1)
        let selectedPath = try XCTUnwrap(selectedIndexPaths.first)
        XCTAssertEqual(
            selectedPath.item,
            collectionView.numberOfItems(inSection: selectedPath.section) - 1
        )
        XCTAssertGreaterThan(collectionView.contentOffset.y, 0)

        // A page without a sidebar row must leave no misleading row selected.
        controller.update(
            mode: .compactDrawer,
            tree: fillerNodes,
            pinnedItems: [],
            selection: .note(path: "virtual/unlisted-page.md"),
            expandedNodeIDs: ancestors,
            scrollToSelectionToken: 2
        )
        collectionView.layoutIfNeeded()
        XCTAssertTrue((collectionView.indexPathsForSelectedItems ?? []).isEmpty)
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

        var linkLines: [String] = []
        for i in 1...52 {
            let padded = String(format: "%02d", i)
            store.edit("f\(padded).md", text: "# Folder \(padded)\n")
            store.setReviewModifiedAt(stale, for: "f\(padded).md")
            linkLines.append("- [[f\(padded)|Folder \(padded)]]")
        }
        store.edit("f30/task.md", text: "# Active Task\n")
        store.setReviewModifiedAt(recent, for: "f30/task.md")
        store.edit("home.md", text: "# Home\n\n" + linkLines.joined(separator: "\n") + "\n")
        store.toggleShowHiddenPaths()
        store.toggleShowHiddenPaths()

        let screen = NavigationStack {
            WorkspaceDocumentScreen(
                path: "home.md",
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
        XCTAssertEqual(itemCount, 6)
    }

    #endif

    func testLocalProseEditUpdatesLastChangedSortOrder() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("reg-local-edit-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("work.md", text: "# Work\n")
        store.edit("work/alpha.md", text: "# Alpha\nInitial.\n")
        Thread.sleep(forTimeInterval: 0.03)
        store.edit("work/beta.md", text: "# Beta\nInitial.\n")
        try WorkspaceSyncCoordinator(store: store, sharingEnabled: false).setSharedPathFolderSort(
            SortSpec(key: .updatedAt, direction: .descending),
            for: SettingsPathTarget(scopePath: "/work", isDirectory: true, displayTitle: "Work")
        )

        _ = store.sidebarTree
        _ = store.directoryCards(forDocumentPath: "work.md", sort: store.folderSort(forScopePath: "/work"))

        Thread.sleep(forTimeInterval: 0.03)
        store.edit("work/alpha.md", text: "# Alpha\nEdited body prose locally.\n")

        let workNode = WorkspaceSidebarTree.node(forNotePath: "work.md", in: store.sidebarTree)
        let sidebarTitles = workNode?.children?.map(\.title) ?? []
        let cardTitles = store.directoryCards(
            forDocumentPath: "work.md",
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
            "alpha.md": "# Alpha\n",
            "misc/child.md": "# Child\n",
            "only-archived/old.md": "---\narchived: true\n---\n# Old\n",
        ]
        let createdDates: [String: Date] = [
            "alpha.md": t2,
            "misc/child.md": t1,
            "only-archived/old.md": t1,
        ]
        let updatedDates: [String: Date] = [
            "alpha.md": t2,
            "misc/child.md": t3,
            "only-archived/old.md": t1,
        ]
        let index = WorkspaceIndex.build(
            paths: Array(files.keys),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { updatedDates[$0] ?? t1 },
            createdAtForPath: { createdDates[$0] },
            activePaths: Set(files.keys).subtracting(["only-archived/old.md"])
        )

        let createdAsc = SortSpec(key: .createdAt, direction: .ascending)
        let sidebar = WorkspaceSidebarTree.build(
            from: index.entries,
            pathCatalog: index.pathCatalog,
            sortForDirectory: { dir in dir.isEmpty ? createdAsc : .defaultFolder }
        )
        let cards = index.directoryCards(
            forDocumentPath: "",
            excludingLinkedInBody: nil,
            sort: createdAsc
        )

        XCTAssertEqual(sidebar.map(\.title), ["Misc", "Alpha"])
        XCTAssertEqual(cards.map(\.title), ["Misc", "Alpha"])
    }

    func testSharedResetToDefaultOverridesClearsStaleParentChild() {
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

        // 2. Any child setting under /work creates shared["/work"]; resetting shared /work to default clears stale parent child too
        for u3 in LayeredSettingsResolver.updatedSharedDirectoryNodesForHidden(true, target: childTarget, shared: shared) {
            if let n = u3.node { shared[u3.directoryPath] = n } else { shared.removeValue(forKey: u3.directoryPath) }
        }
        for u in LayeredSettingsResolver.updatedSharedDirectoryNodesForFolderSort(.defaultFolder, target: folderTarget, shared: shared) {
            if let n = u.node { shared[u.directoryPath] = n } else { shared.removeValue(forKey: u.directoryPath) }
        }
        for u in LayeredSettingsResolver.updatedSharedDirectoryNodesForFolderCollapseWindow(.default, target: folderTarget, shared: shared) {
            if let n = u.node { shared[u.directoryPath] = n } else { shared.removeValue(forKey: u.directoryPath) }
        }
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderSort(path: "/work", shared: shared),
            .defaultFolder
        )
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFolderCollapseWindow(path: "/work", shared: shared),
            .default
        )
    }

    func testSynthesizedDirectoryOmitsArchivedItemsFromUnifiedLinkList() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("reg-synth-archived-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)

        store.edit("work/sub/active.md", text: "# Active Note\n")
        store.edit("work/sub/archived-note.md", text: "---\narchived: true\n---\n# Archived Note\n")

        let screen = NavigationStack {
            WorkspaceDocumentScreen(
                path: "work/sub.md",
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

}

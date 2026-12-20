import XCTest
import UIKit
import NotesPeer
@testable import Spiti

@MainActor
final class UnseenIndicatorsIntegrationTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDownWithError() throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
    }

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    func testNestedFolderAndHiddenChecklistLeafBubbling() {
        let texts: [String: String] = [
            "README.md": "# Home\n",
            "path1/path2/path3.md": "# Path 3\nBody",
            "path1/list.md": "# List\n- [ ] [Item 1](list/item1.md)\n",
            "path1/list/item1.md": "# Item 1\nDetails",
        ]
        let index = WorkspaceIndex.build(
            paths: Array(texts.keys).sorted(),
            textForPath: { texts[$0] ?? "" },
            modifiedAtForPath: { _ in .distantPast }
        )
        let tree = WorkspaceSidebarTree.build(from: index.entries, textForPath: { texts[$0] ?? "" })

        // Collapsed /path1 bubbles .descendant for /path1/path2/path3.md
        let collapsed = WorkspaceSidebarTree.unseenKindByNodeID(
            in: tree,
            unseenPaths: ["path1/path2/path3.md"],
            expandedNodeIDs: []
        )
        XCTAssertEqual(collapsed["dir:path1"], .descendant)
        XCTAssertEqual(collapsed["dir:path1/path2"], .descendant)
        XCTAssertEqual(collapsed["path1/path2/path3.md"], .direct)

        // Expanded /path1 clears /path1, leaves collapsed /path1/path2 as .descendant
        let partiallyExpanded = WorkspaceSidebarTree.unseenKindByNodeID(
            in: tree,
            unseenPaths: ["path1/path2/path3.md"],
            expandedNodeIDs: ["dir:path1"]
        )
        XCTAssertNil(partiallyExpanded["dir:path1"])
        XCTAssertEqual(partiallyExpanded["dir:path1/path2"], .descendant)
        XCTAssertEqual(partiallyExpanded["path1/path2/path3.md"], .direct)

        // Both expanded -> only path3.md shows .direct
        let fullyExpanded = WorkspaceSidebarTree.unseenKindByNodeID(
            in: tree,
            unseenPaths: ["path1/path2/path3.md"],
            expandedNodeIDs: ["dir:path1", "dir:path1/path2"]
        )
        XCTAssertNil(fullyExpanded["dir:path1"])
        XCTAssertNil(fullyExpanded["dir:path1/path2"])
        XCTAssertEqual(fullyExpanded["path1/path2/path3.md"], .direct)

        // Hidden checklist leaf sub-note path1/list/item1.md bubbles .descendant onto path1/list.md
        // even when dir:path1 is expanded, and onto collapsed dir:path1.
        let hiddenLeafCollapsed = WorkspaceSidebarTree.unseenKindByNodeID(
            in: tree,
            unseenPaths: ["path1/list/item1.md"],
            expandedNodeIDs: []
        )
        XCTAssertEqual(hiddenLeafCollapsed["dir:path1"], .descendant)
        XCTAssertEqual(hiddenLeafCollapsed["path1/list.md"], .descendant)

        let hiddenLeafExpandedParent = WorkspaceSidebarTree.unseenKindByNodeID(
            in: tree,
            unseenPaths: ["path1/list/item1.md"],
            expandedNodeIDs: ["dir:path1"]
        )
        XCTAssertNil(hiddenLeafExpandedParent["dir:path1"])
        XCTAssertEqual(hiddenLeafExpandedParent["path1/list.md"], .descendant)

        // Mark All as Seen subtree collection includes hidden checklist leaves.
        let listNode = try! XCTUnwrap(WorkspaceSidebarTree.node(forNotePath: "path1/list.md", in: tree))
        XCTAssertEqual(
            WorkspaceSidebarTree.unseenSubtreePaths(for: listNode, in: ["path1/list/item1.md"]),
            ["path1/list/item1.md"]
        )
    }

    func testSidebarOutlineControllerRendersLeadingUnreadDotsAndAccessibilityValues() throws {
        let child = WorkspaceSidebarNode(
            id: "path1/path2/path3.md",
            title: "Path 3",
            notePath: "path1/path2/path3.md",
            logicalPath: "/path1/path2/path3",
            childDirectory: "path1/path2/path3",
            isDirectory: false,
            iconKind: .document,
            icon: nil,
            children: nil
        )
        let siblingChild = WorkspaceSidebarNode(
            id: "path1/other.md",
            title: "Other",
            notePath: "path1/other.md",
            logicalPath: "/path1/other",
            childDirectory: "path1/other",
            isDirectory: false,
            iconKind: .document,
            icon: nil,
            children: nil
        )
        let folder = WorkspaceSidebarNode(
            id: "dir:path1",
            title: "Path 1",
            notePath: "path1/README.md",
            logicalPath: "/path1",
            childDirectory: "path1",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            children: [child, siblingChild]
        )

        let contactsView = WorkspaceView.defaultHouseholdViews.first { $0.viewAs == .contacts }!
        let pinnedSummary = ViewSidebarSummary(view: contactsView, matchingCount: 3, hasUnread: true)
        let contactsEntry = WorkspaceEntrySummary(
            path: contactsView.id,
            title: contactsView.title,
            preview: nil,
            updatedAt: Date(),
            tags: [],
            isContact: false,
            isView: true,
            directoryLabel: "views",
            icon: nil,
            isPinned: false
        )

        let controller = WorkspaceSidebarOutlineController()
        controller.loadViewIfNeeded()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 900))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
        controller.update(
            mode: .fullSidebar,
            tree: [folder],
            pinnedViewSummariesByPath: [contactsView.id.lowercased(): pinnedSummary],
            pinnedItems: [contactsEntry],
            rootIcon: nil,
            unseenPaths: ["path1/path2/path3.md", "path1/other.md", "README.md"],
            selection: nil,
            expandedNodeIDs: []
        )
        controller.view.layoutIfNeeded()

        let collectionView = controller.view.subviews.compactMap { $0 as? UICollectionView }.first!
        collectionView.layoutIfNeeded()
        let cells = collectionView.visibleCells.compactMap { $0 as? WorkspaceSidebarTreeCell }

        let metrics = WorkspaceSidebarOutlineController.treeGuideMetrics(
            isAccessibility: controller.traitCollection.preferredContentSizeCategory.isAccessibilityCategory,
            fallbackBaseLeading: UIListContentConfiguration.sidebarCell().directionalLayoutMargins.leading,
            showsUnreadColumn: true
        )

        let homeCell = cells.first { $0.accessibilityIdentifier == "sidebar-home" }
        XCTAssertEqual(homeCell?.accessories.count, 0)
        XCTAssertEqual(homeCell?.accessibilityValue, "Unread changes")
        func hasUnreadBadge(_ view: UIView) -> Bool {
            view is WorkspaceUnreadBadgeView || view.subviews.contains(where: hasUnreadBadge)
        }
        XCTAssertTrue(hasUnreadBadge(try XCTUnwrap(homeCell)))
        let homeDot = try XCTUnwrap(homeCell?.unreadDotFrameForTesting)
        XCTAssertLessThan(homeDot.midX, try XCTUnwrap(homeCell).bounds.midX)

        let contactsCell = cells.first { $0.accessibilityIdentifier == "sidebar-pinned-\(contactsView.id)" }
        XCTAssertEqual(contactsCell?.accessories.count, 0)
        XCTAssertEqual(contactsCell?.accessibilityValue, "Contains unread changes")
        let contactsDot = try XCTUnwrap(contactsCell?.unreadDotFrameForTesting)
        XCTAssertEqual(contactsDot.minX, homeDot.minX)
        XCTAssertEqual(contactsDot.size, homeDot.size)

        let folderCell = cells.first { $0.accessibilityIdentifier == "sidebar-note-path1/README.md" }
        XCTAssertEqual(folderCell?.accessories.count, 1)
        XCTAssertTrue(folderCell?.hasTrailingDisclosureCaret == true)
        XCTAssertTrue(folderCell?.accessibilityValue?.contains("Contains unread changes") == true)
        let folderDot = try XCTUnwrap(folderCell?.unreadDotFrameForTesting)
        XCTAssertEqual(folderDot.minX, homeDot.minX)
        XCTAssertEqual(folderDot.size, homeDot.size)

        // Expanding the folder moves the unread indication to the visible children,
        // aligned within their nested level (to the right of the parent guide line and left of the child icon).
        controller.update(
            mode: .fullSidebar,
            tree: [folder],
            pinnedViewSummariesByPath: [contactsView.id.lowercased(): pinnedSummary],
            pinnedItems: [contactsEntry],
            rootIcon: nil,
            unseenPaths: ["path1/path2/path3.md", "path1/other.md", "README.md"],
            selection: nil,
            expandedNodeIDs: ["dir:path1"]
        )
        collectionView.layoutIfNeeded()
        let expandedCells = collectionView.visibleCells.compactMap { $0 as? WorkspaceSidebarTreeCell }
        let expandedFolderCell = expandedCells.first { $0.accessibilityIdentifier == "sidebar-note-path1/README.md" }
        XCTAssertEqual(expandedFolderCell?.accessories.count, 1)
        XCTAssertNil(expandedFolderCell?.unreadDotFrameForTesting)
        XCTAssertFalse(expandedFolderCell?.accessibilityValue?.contains("unread") == true)

        let leafCell = expandedCells.first { $0.accessibilityIdentifier == "sidebar-note-path1/path2/path3.md" }
        XCTAssertEqual(leafCell?.accessories.count, 0)
        XCTAssertTrue(leafCell?.accessibilityValue?.contains("Unread changes") == true)
        let leafDot = try XCTUnwrap(leafCell?.unreadDotFrameForTesting)
        XCTAssertEqual(leafDot.minX, homeDot.minX + metrics.indentStep, accuracy: 0.5)
        XCTAssertGreaterThan(leafDot.minX, metrics.firstGuideX + 1.0)
        XCTAssertLessThan(leafDot.maxX, metrics.baseLeading + metrics.indentStep)
        XCTAssertEqual(leafDot.size, homeDot.size)

        let siblingCell = expandedCells.first { $0.accessibilityIdentifier == "sidebar-note-path1/other.md" }
        let siblingDot = try XCTUnwrap(siblingCell?.unreadDotFrameForTesting)
        XCTAssertEqual(siblingDot.minX, leafDot.minX, accuracy: 0.5)
        XCTAssertEqual(siblingDot.size, leafDot.size)
    }

    func testTwoPeerSyncUnseenLifecycleRefreshFolderRaceAndOccludedStack() async throws {
        let dirA = try makeTempDir("unseen-peer-a")
        let dirB = try makeTempDir("unseen-peer-b")

        let storeA = try WorkspaceStore(rootDirectory: dirA)
        try storeA.notes.createGroup(name: "Household", displayName: "Alex", localFixture: true)
        try await storeA.notes.synchronize()
        storeA.edit("README.md", text: "# Home\nWelcome")
        storeA.edit("path1/path2/path3.md", text: "# Nested\nInitial")
        try storeA.reload()
        XCTAssertTrue(storeA.unseenPaths.isEmpty)

        // Peer B joins an existing group: must NOT flood with false unseen dots.
        let inviteToken = try storeA.notes.issueInvite(name: "Casey")
        let storeB = try WorkspaceStore(rootDirectory: dirB)
        try await storeB.notes.enroll(token: inviteToken, localFixture: true)
        try storeB.reload()
        XCTAssertTrue(storeB.unseenPaths.isEmpty, "Pre-sync enroll must not bootstrap prematurely")

        try await storeB.notes.synchronize()
        try storeB.reload()
        XCTAssertTrue(storeB.unseenPaths.isEmpty, "Fresh join baseline must produce 0 unseen indicators")

        // Peer A has README.md at bottom of NavigationStack and pushes path1/path2/path3.md on top.
        let rootToken = UUID()
        let childToken = UUID()
        storeA.beginViewing(token: rootToken, path: "README.md")
        storeA.beginViewing(token: childToken, path: "path1/path2/path3.md")
        XCTAssertEqual(storeA.activeVisiblePath, "path1/path2/path3.md")

        // Peer B edits README.md (occluded on Peer A) and syncs.
        storeB.edit("README.md", text: "# Home\nEdited by Casey")
        try await storeB.notes.synchronize()
        try await storeA.notes.synchronize()

        // Reconcile while README.md is occluded on Peer A.
        await storeA.reconcileFolderAsync()
        XCTAssertTrue(storeA.unseenPaths.contains("readme.md"))

        // Popping back to README.md immediately marks README.md seen.
        storeA.endViewing(token: childToken)
        XCTAssertEqual(storeA.activeVisiblePath, "README.md")
        XCTAssertFalse(storeA.unseenPaths.contains("readme.md"))

        await storeA.notes.pause()
        await storeB.notes.pause()
    }

    func testIncrementalUnseenUpdateMatchesFullTreeRebuildAcrossAllTransitions() {
        let texts: [String: String] = [
            "README.md": "# Home\n",
            "path1/path2/path3.md": "# Path 3\nBody",
            "path1/other.md": "# Other\nBody",
            "path1/list.md": "# List\n- [ ] [Item 1](list/item1.md)\n",
            "path1/list/item1.md": "# Item 1\nDetails",
            "second/alpha.md": "# Alpha\nBody",
        ]
        let index = WorkspaceIndex.build(
            paths: Array(texts.keys).sorted(),
            textForPath: { texts[$0] ?? "" },
            modifiedAtForPath: { _ in .distantPast }
        )
        let tree = WorkspaceSidebarTree.build(from: index.entries, textForPath: { texts[$0] ?? "" })

        let controller = WorkspaceSidebarOutlineController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 600)

        let expanded: Set<String> = ["dir:path1"]
        let steps: [Set<String>] = [
            ["path1/path2/path3.md", "path1/other.md", "path1/list/item1.md", "second/alpha.md"],
            ["path1/path2/path3.md", "path1/list/item1.md", "second/alpha.md"],       // clear direct leaf
            ["path1/list/item1.md", "second/alpha.md"],                              // clear nested collapsed leaf
            ["second/alpha.md"],                                                     // clear hidden checklist leaf
            ["second/alpha.md", "path1/list/item1.md"],                              // re-add hidden checklist leaf
            [],                                                                      // clear all
            ["path1/path2/path3.md"],                                                // re-add from empty
        ]

        for (idx, unseen) in steps.enumerated() {
            controller.update(
                mode: .fullSidebar,
                tree: tree,
                pinnedItems: [],
                rootIcon: nil,
                unseenPaths: unseen,
                selection: nil,
                expandedNodeIDs: expanded
            )
            let expected = WorkspaceSidebarTree.unseenKindByNodeID(
                in: tree,
                unseenPaths: unseen,
                expandedNodeIDs: expanded
            )
            XCTAssertEqual(
                controller.unseenKindByNodeIDForTesting,
                expected,
                "Incremental unseenKindByNodeID mismatch at step \(idx) with unseen=\(unseen)"
            )
        }
    }
}

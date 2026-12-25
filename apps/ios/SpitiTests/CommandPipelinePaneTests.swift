import XCTest
@testable import Spiti

@MainActor
final class CommandPipelinePaneTests: XCTestCase {
    func testPendingPaneDoesNotRestoreItsReservedName() {
        var pending = WorkspacePaneState(selection: .pendingURI(title: "Waiting"))
        pending.targetName = "Reference"
        let snapshot = PersistedSplitNode(from: .leaf(pending))
        let restored = snapshot.toSplitNode().allLeaves.first
        XCTAssertEqual(restored?.selection, .empty)
        XCTAssertNil(restored?.targetName)
    }

    func testClosingOnlyPaneInvalidatesItsCommandTarget() throws {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "a.md"))
        let target = try XCTUnwrap(controller.openOrReuseTargetPane(
            selection: .web(url: "https://example.com"), explicitTargetName: "Example",
            disposition: .currentPane, widthSpec: nil, rootContainerWidth: 1200
        ))
        XCTAssertNotNil(controller.findPane(matchingTarget: target))
        XCTAssertTrue(controller.closeActivePaneOrTab())
        XCTAssertNil(controller.findPane(matchingTarget: target))
        XCTAssertTrue(controller.reopenClosedTab())
        XCTAssertNil(controller.findPane(matchingTarget: target))
    }

    func testNestedVerticalSplitWidthAndNamedPaneReuse() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "a.md"))
        let paneTarget = controller.openOrReuseTargetPane(
            selection: .pendingURI(title: "Waiting…"),
            explicitTargetName: "mosaico-side",
            disposition: .split(.right),
            widthSpec: .pixels(360),
            rootContainerWidth: 1200
        )
        XCTAssertEqual(paneTarget, "mosaico-side")
        XCTAssertEqual(controller.activeTab.paneCount, 2)

        // Running again with the same explicit target name reuses the pane instead of splitting again.
        let reusedTarget = controller.openOrReuseTargetPane(
            selection: .web(url: "https://example.com"),
            explicitTargetName: "mosaico-side",
            disposition: .split(.right),
            widthSpec: nil,
            rootContainerWidth: 1200
        )
        XCTAssertEqual(reusedTarget, "mosaico-side")
        XCTAssertEqual(controller.activeTab.paneCount, 2)
        XCTAssertEqual(controller.activePane.selection, .web(url: "https://example.com"))
    }

    func testSplitUsesTheCapturedPaneAfterSwitchingTabs() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "source.md"))
        let sourceTab = controller.activeTabID
        let sourcePane = controller.activePaneID
        let otherTab = controller.createTab(opening: .note(path: "other.md"))
        let target = WorkspaceSidebarSelection.note(path: "target.md")

        XCTAssertNotNil(controller.openOrReuseTargetPane(
            selection: target, explicitTargetName: nil, disposition: .split(.right),
            widthSpec: nil, rootContainerWidth: 1200, sourcePaneID: sourcePane
        ))
        XCTAssertEqual(controller.activeTabID, sourceTab)
        XCTAssertEqual(controller.activePane.selection, target)
        XCTAssertEqual(controller.tabs.first { $0.id == sourceTab }?.paneCount, 2)
        XCTAssertEqual(controller.tabs.first { $0.id == otherTab }?.paneCount, 1)
    }

    func testNamedBackgroundPaneWidthUpdatesItsOwnTab() throws {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "left.md"))
        let owner = controller.activeTabID
        let target = try XCTUnwrap(controller.openOrReuseTargetPane(
            selection: .note(path: "right.md"), explicitTargetName: "reference",
            disposition: .split(.right), widthSpec: nil, rootContainerWidth: 1200
        ))
        let foreground = controller.createTab(opening: .note(path: "foreground.md"))
        let selection = WorkspaceSidebarSelection.web(url: "https://example.com")
        XCTAssertEqual(controller.openOrReuseTargetPane(
            selection: selection, explicitTargetName: target, disposition: .backgroundTab,
            widthSpec: .fraction(0.35), rootContainerWidth: 1200
        ), target)

        XCTAssertEqual(controller.activeTabID, foreground)
        let tab = try XCTUnwrap(controller.tabs.first { $0.id == owner })
        guard case .split(_, _, let ratio, _, let right) = tab.root else {
            return XCTFail("Expected the target's split in its owning tab")
        }
        XCTAssertEqual(ratio, 0.65, accuracy: 0.0001)
        XCTAssertEqual(right.allLeaves.first?.selection, selection)
    }

    func testNestedTargetWidthUsesTheRenderedAncestorWidth() throws {
        let target = WorkspacePaneState(selection: .empty)
        let sibling = WorkspacePaneState(selection: .empty)
        let nested = SplitNode.split(id: UUID(), axis: .vertical, ratio: 0.5, first: .leaf(target), second: .leaf(sibling))
        let root = SplitNode.split(
            id: UUID(), axis: .vertical, ratio: 0.2, first: nested,
            second: .leaf(WorkspacePaneState(selection: .empty))
        )
        let frames = root.layoutFrames(in: CGRect(x: 0, y: 0, width: 1000, height: 600))
        let measuredWidth = try XCTUnwrap(frames[target.id]).width
            + (try XCTUnwrap(frames[sibling.id])).width + SplitNode.dividerThickness
        let ancestor = try XCTUnwrap(root.nearestSplitAncestor(
            forPaneID: target.id,
            axis: .vertical,
            rootContainerSize: CGSize(width: 1000, height: 600)
        ))
        XCTAssertEqual(ancestor.splitID, nested.id)
        XCTAssertEqual(ancestor.ancestorPixelLength, measuredWidth)
    }

    func testAnonymousPipelineTargetDoesNotExposePaneIdentity() throws {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "a.md"))
        let paneID = controller.activePaneID
        let target = try XCTUnwrap(controller.openOrReuseTargetPane(
            selection: .pendingURI(title: "Working"),
            explicitTargetName: nil, disposition: .currentPane, widthSpec: nil, rootContainerWidth: 1200
        ))
        XCTAssertNotEqual(target, paneID.uuidString)
        XCTAssertNil(controller.findPane(matchingTarget: paneID.uuidString))
        XCTAssertEqual(controller.findPane(matchingTarget: target)?.paneID, paneID)
        XCTAssertEqual(controller.activePane.selection, .note(path: "a.md"))
    }

    func testClosedCommandPaneHandleCannotBecomeATargetName() throws {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "a.md"))
        let handle = try XCTUnwrap(controller.openOrReuseTargetPane(
            selection: .pendingURI(title: "Working"), explicitTargetName: nil,
            disposition: .split(.right), widthSpec: nil, rootContainerWidth: 1200
        ))
        controller.closePendingPane(id: controller.activePaneID)
        let stale = controller.openOrReuseTargetPane(
            selection: .web(url: "https://example.com"), explicitTargetName: handle,
            disposition: .currentPane, widthSpec: nil, rootContainerWidth: 1200
        )
        XCTAssertNil(stale)
        XCTAssertEqual(controller.activePane.selection, .note(path: "a.md"))
        XCTAssertNil(controller.activePane.targetName)
    }

    func testDispositionSplitSizeAppliesToVerticalAndHorizontalSplits() throws {
        // Vertical split right with explicit pixel width
        let rightController = WorkspaceLayoutController(initialSelection: .note(path: "a.md"))
        _ = rightController.placeInWorkspace(
            .note(path: "b.md"),
            disposition: .split(.right, size: .pixels(360)),
            sourcePaneID: nil,
            availableSize: CGSize(width: 1200, height: 800)
        )
        guard case .split(_, let rightAxis, let rightRatio, _, _) = rightController.activeTab.root else {
            return XCTFail("Expected vertical split root")
        }
        XCTAssertEqual(rightAxis, .vertical)
        XCTAssertEqual(rightRatio, 1.0 - 360.0 / (1200.0 - Double(SplitNode.dividerThickness)), accuracy: 0.01)

        // Horizontal split below with fractional height
        let downController = WorkspaceLayoutController(initialSelection: .note(path: "a.md"))
        _ = downController.placeInWorkspace(
            .note(path: "b.md"),
            disposition: .split(.down, size: .fraction(0.30)),
            sourcePaneID: nil,
            availableSize: CGSize(width: 1200, height: 800)
        )
        guard case .split(_, let downAxis, let downRatio, _, _) = downController.activeTab.root else {
            return XCTFail("Expected horizontal split root")
        }
        XCTAssertEqual(downAxis, .horizontal)
        XCTAssertEqual(downRatio, 0.70, accuracy: 0.01)

        // Horizontal split above with pixel height
        let upController = WorkspaceLayoutController(initialSelection: .note(path: "a.md"))
        _ = upController.placeInWorkspace(
            .note(path: "b.md"),
            disposition: .split(.up, size: .pixels(240)),
            sourcePaneID: nil,
            availableSize: CGSize(width: 1200, height: 800)
        )
        guard case .split(_, let upAxis, let upRatio, _, _) = upController.activeTab.root else {
            return XCTFail("Expected horizontal split root")
        }
        XCTAssertEqual(upAxis, .horizontal)
        XCTAssertEqual(upRatio, 240.0 / (800.0 - Double(SplitNode.dividerThickness)), accuracy: 0.01)
    }
}

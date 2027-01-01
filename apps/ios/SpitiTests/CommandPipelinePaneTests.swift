import SpitiBrowserPlugin
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SpitiExtensionPoints
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
final class CommandPipelinePaneTests: XCTestCase {
    private static let exampleBrowserSelection: WorkspaceSidebarSelection = .pluginPane(
        BrowserURLUtils.makeDescriptor(url: URL(string: "https://example.com")!)
    )
    func testPendingPanePersistsAsEmpty() {
        let pending = WorkspacePaneState(selection: .pendingURI(title: "Waiting"))
        let snapshot = PersistedSplitNode(from: .leaf(pending))
        let restored = snapshot.toSplitNode().allLeaves.first
        XCTAssertEqual(restored?.selection, .empty)
    }

    func testClosingOnlyPaneInvalidatesItsLiveHandle() throws {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "a.md"))
        let target = try XCTUnwrap(controller.openOrReuseTargetPane(
            selection: Self.exampleBrowserSelection,
            target: .disposition(.currentPane),
            availableSize: CGSize(width: 1200, height: 800)
        ))
        let handle = try XCTUnwrap(LiveTargetHandle(target))
        XCTAssertNotNil(controller.findTarget(handle))
        XCTAssertTrue(controller.closeActivePaneOrTab())
        XCTAssertNil(controller.findTarget(handle))
        XCTAssertTrue(controller.reopenClosedTab())
        XCTAssertNil(controller.findTarget(handle))
    }

    func testNestedVerticalSplitWidthAndLiveHandleReuse() throws {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "a.md"))
        let rawHandle = try XCTUnwrap(controller.openOrReuseTargetPane(
            selection: .pendingURI(title: "Waiting…"),
            target: .disposition(.splitRight(.pixels(360))),
            availableSize: CGSize(width: 1200, height: 800)
        ))
        let liveHandle = try XCTUnwrap(LiveTargetHandle(rawHandle))
        XCTAssertEqual(controller.activeTab.paneCount, 2)

        // Running again with the same live pane handle reuses the pane instead of splitting again.
        let reusedTarget = controller.openOrReuseTargetPane(
            selection: Self.exampleBrowserSelection,
            target: .liveHandle(liveHandle),
            availableSize: CGSize(width: 1200, height: 800)
        )
        XCTAssertEqual(reusedTarget, rawHandle)
        XCTAssertEqual(controller.activeTab.paneCount, 2)
        XCTAssertEqual(controller.activePane.selection, Self.exampleBrowserSelection)
    }

    func testTabLiveHandleFocusesOwningTabAndUpdatesActivePane() throws {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "first.md"))
        let firstTabID = controller.activeTabID
        let rawTabHandle = try XCTUnwrap(controller.tabHandle(for: firstTabID))
        let tabHandle = try XCTUnwrap(LiveTargetHandle(rawTabHandle))
        _ = controller.createTab(opening: .note(path: "second.md"))
        XCTAssertNotEqual(controller.activeTabID, firstTabID)

        let resolved = controller.openOrReuseTargetPane(
            selection: Self.exampleBrowserSelection,
            target: .liveHandle(tabHandle),
            availableSize: CGSize(width: 1200, height: 800)
        )
        XCTAssertNotNil(resolved)
        XCTAssertEqual(controller.activeTabID, firstTabID)
        XCTAssertEqual(controller.activePane.selection, Self.exampleBrowserSelection)
    }

    func testSplitUsesTheCapturedPaneAfterSwitchingTabs() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "source.md"))
        let sourceTab = controller.activeTabID
        let sourcePane = controller.activePaneID
        let otherTab = controller.createTab(opening: .note(path: "other.md"))
        let target = WorkspaceSidebarSelection.note(path: "target.md")

        XCTAssertNotNil(controller.openOrReuseTargetPane(
            selection: target,
            target: .disposition(.splitRight),
            availableSize: CGSize(width: 1200, height: 800),
            sourcePaneID: sourcePane
        ))
        XCTAssertEqual(controller.activeTabID, sourceTab)
        XCTAssertEqual(controller.activePane.selection, target)
        XCTAssertEqual(controller.tabs.first { $0.id == sourceTab }?.paneCount, 2)
        XCTAssertEqual(controller.tabs.first { $0.id == otherTab }?.paneCount, 1)
    }

    func testLiveHandleInBackgroundTabNavigatesItsOwningTabAndDispositionRejectsNonSplitSize() throws {
        // Non-split wire tokens with a size suffix are invalid by construction.
        XCTAssertNil(Disposition(wireValue: "background-tab:35%"))
        XCTAssertNil(Disposition(wireValue: "new-tab:320px"))
        XCTAssertNil(Disposition(wireValue: "split-right:"))

        let controller = WorkspaceLayoutController(initialSelection: .note(path: "left.md"))
        let owner = controller.activeTabID
        let rawHandle = try XCTUnwrap(controller.openOrReuseTargetPane(
            selection: .note(path: "right.md"),
            target: .disposition(.splitRight(.fraction(0.35))),
            availableSize: CGSize(width: 1200, height: 800)
        ))
        let liveHandle = try XCTUnwrap(LiveTargetHandle(rawHandle))
        let foreground = controller.createTab(opening: .note(path: "foreground.md"))
        let selection = Self.exampleBrowserSelection

        XCTAssertEqual(controller.openOrReuseTargetPane(
            selection: selection,
            target: .liveHandle(liveHandle),
            availableSize: CGSize(width: 1200, height: 800)
        ), rawHandle)

        XCTAssertEqual(controller.activeTabID, owner)
        XCTAssertNotEqual(owner, foreground)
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
            target: .disposition(.currentPane),
            availableSize: CGSize(width: 1200, height: 800)
        ))
        XCTAssertNotEqual(target, paneID.uuidString)
        XCTAssertNil(controller.findPane(matchingHandle: paneID.uuidString))
        XCTAssertEqual(controller.findPane(matchingHandle: target)?.paneID, paneID)
        XCTAssertEqual(controller.activePane.selection, .note(path: "a.md"))
    }

    func testClosedCommandPaneHandleBecomesStale() throws {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "a.md"))
        let rawHandle = try XCTUnwrap(controller.openOrReuseTargetPane(
            selection: .pendingURI(title: "Working"),
            target: .disposition(.splitRight),
            availableSize: CGSize(width: 1200, height: 800)
        ))
        let liveHandle = try XCTUnwrap(LiveTargetHandle(rawHandle))
        controller.closePendingPane(id: controller.activePaneID)
        let stale = controller.openOrReuseTargetPane(
            selection: Self.exampleBrowserSelection,
            target: .liveHandle(liveHandle),
            availableSize: CGSize(width: 1200, height: 800)
        )
        XCTAssertNil(stale)
        XCTAssertEqual(controller.activePane.selection, .note(path: "a.md"))
    }

    func testDispositionSplitSizeAppliesToVerticalAndHorizontalSplits() throws {
        // Vertical split right with explicit pixel width
        let rightController = WorkspaceLayoutController(initialSelection: .note(path: "a.md"))
        _ = rightController.placeInWorkspace(
            .note(path: "b.md"),
            disposition: .splitRight(.pixels(360)),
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
            disposition: .splitDown(.fraction(0.30)),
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
            disposition: .splitUp(.pixels(240)),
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

import CoreGraphics
import Foundation
import SpitiPluginKit
import SwiftUI
import XCTest
@testable import Spiti

@MainActor
final class WorkspaceNavigatorTests: XCTestCase {

    func testTTS29LinkOpensThroughSystemURLHandler() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WorkspaceStore(rootDirectory: directory)
        let target = "tts29://transport-first"
        var openedURL: URL?

        XCTAssertTrue(WorkspacePath.isExternalURL(target))
        XCTAssertNil(WorkspacePath.webURL(from: target))
        WorkspaceNavigator.openWorkspaceLink(
            target,
            from: WorkspacePath.rootStoragePath,
            store: store,
            openURL: OpenURLAction { url in
                openedURL = url
                return .handled
            },
            openWebLink: { _, _ in XCTFail("Expected an app handoff") },
            onOpenNote: { _ in XCTFail("Expected an app handoff") }
        )

        XCTAssertEqual(openedURL?.absoluteString, target)
    }

    func testTTS29LinkRoutesToDocumentPaneWhenPluginEnabledAndMounted() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WorkspaceStore(rootDirectory: directory)
        try store.pluginHost.setPluginEnabled("tts29", enabled: true)
        try store.pluginHost.upsertMount(
            PluginMountBinding(
                id: "tts29-mount",
                pluginID: "tts29",
                mountPath: "/tts29",
                optionsJSON: "{\"group_id\":\"personal\"}"
            )
        )

        var openedNotes: [String] = []
        var openedExternalURLs: [URL] = []

        // First walkthrough link from root note.
        WorkspaceNavigator.openWorkspaceLink(
            "tts29://transport-first",
            from: WorkspacePath.rootStoragePath,
            store: store,
            openURL: OpenURLAction { url in
                openedExternalURLs.append(url)
                return .handled
            },
            openWebLink: { _, _ in XCTFail("Expected in-app plugin pane, not web pane") },
            onOpenNote: { path in openedNotes.append(path) }
        )

        // Same-family case: second distinct item ID opened from a nested spec note.
        WorkspaceNavigator.openWorkspaceLink(
            "tts29://walkthrough-second-spec",
            from: "projects/spiti/spec.md",
            store: store,
            openURL: OpenURLAction { url in
                openedExternalURLs.append(url)
                return .handled
            },
            openWebLink: { _, _ in XCTFail("Expected in-app plugin pane, not web pane") },
            onOpenNote: { path in openedNotes.append(path) }
        )

        XCTAssertEqual(
            openedNotes,
            ["/tts29/items/transport-first", "/tts29/items/walkthrough-second-spec"]
        )
        XCTAssertTrue(openedExternalURLs.isEmpty, "Enabled TTS29 plugin must not fall back to system URL handoff")

        // Ordinary external links keep their existing behavior.
        WorkspaceNavigator.openWorkspaceLink(
            "https://example.com/spec",
            from: "projects/spiti/spec.md",
            store: store,
            openURL: OpenURLAction { url in
                openedExternalURLs.append(url)
                return .handled
            },
            onOpenNote: { _ in XCTFail("Expected external URL handling for https://") }
        )
        XCTAssertEqual(openedExternalURLs.map(\.absoluteString), ["https://example.com/spec"])

        // Disabling TTS29 in the group restores system URL handoff (group boundary).
        try store.pluginHost.setPluginEnabled("tts29", enabled: false)
        openedNotes.removeAll()
        openedExternalURLs.removeAll()
        WorkspaceNavigator.openWorkspaceLink(
            "tts29://transport-first",
            from: WorkspacePath.rootStoragePath,
            store: store,
            openURL: OpenURLAction { url in
                openedExternalURLs.append(url)
                return .handled
            },
            onOpenNote: { _ in XCTFail("Disabled group must not route into plugin pane") }
        )
        XCTAssertEqual(openedExternalURLs.map(\.absoluteString), ["tts29://transport-first"])
    }

    // MARK: - Split Placement (Cross-Platform)

    func testSplitNodeSupportsFourWayPlacement() {
        let original = WorkspacePaneState(selection: .note(path: "notes/a.md"))
        let added = WorkspacePaneState(selection: .note(path: "notes/b.md"))
        let root = SplitNode.leaf(original)

        let splitLeft = root.splittingPane(
            id: original.id,
            axis: SplitDirection.left.splitAxis,
            placement: SplitDirection.left.splitPlacement,
            newPane: added
        )
        if case .split(_, let axis, _, let first, let second) = splitLeft {
            XCTAssertEqual(axis, .vertical)
            XCTAssertEqual(first.firstLeafID, added.id)
            XCTAssertEqual(second.firstLeafID, original.id)
        } else {
            XCTFail("Expected vertical split for .left")
        }

        let splitRight = root.splittingPane(
            id: original.id,
            axis: SplitDirection.right.splitAxis,
            placement: SplitDirection.right.splitPlacement,
            newPane: added
        )
        if case .split(_, let axis, _, let first, let second) = splitRight {
            XCTAssertEqual(axis, .vertical)
            XCTAssertEqual(first.firstLeafID, original.id)
            XCTAssertEqual(second.firstLeafID, added.id)
        } else {
            XCTFail("Expected vertical split for .right")
        }

        let splitUp = root.splittingPane(
            id: original.id,
            axis: SplitDirection.up.splitAxis,
            placement: SplitDirection.up.splitPlacement,
            newPane: added
        )
        if case .split(_, let axis, _, let first, let second) = splitUp {
            XCTAssertEqual(axis, .horizontal)
            XCTAssertEqual(first.firstLeafID, added.id)
            XCTAssertEqual(second.firstLeafID, original.id)
        } else {
            XCTFail("Expected horizontal split for .up")
        }

        let splitDown = root.splittingPane(
            id: original.id,
            axis: SplitDirection.down.splitAxis,
            placement: SplitDirection.down.splitPlacement,
            newPane: added
        )
        if case .split(_, let axis, _, let first, let second) = splitDown {
            XCTAssertEqual(axis, .horizontal)
            XCTAssertEqual(first.firstLeafID, original.id)
            XCTAssertEqual(second.firstLeafID, added.id)
        } else {
            XCTFail("Expected horizontal split for .down")
        }
    }

    func testQuickActionOpenModeMapsToOpenDisposition() {
        XCTAssertEqual(QuickActionOpenMode.splitRight.openDisposition, .split(.right))
        XCTAssertEqual(QuickActionOpenMode.splitBelow.openDisposition, .split(.down))
        XCTAssertEqual(QuickActionOpenMode.currentPane.openDisposition, .currentPane)
        XCTAssertEqual(QuickActionOpenMode.newTab.openDisposition, .newTab)
        XCTAssertEqual(QuickActionOpenMode.newWindow.openDisposition, .newWindow)
    }

    #if targetEnvironment(macCatalyst)
    // MARK: - Mac Catalyst Policy & Execution

    func testNavigationPolicyPrecedenceAndModifierGrammar() {
        let note = WorkspaceSidebarSelection.note(path: "notes/plan.md")
        let url = URL(string: "https://example.com/docs")!
        let web = WorkspaceSidebarSelection.web(url: url.absoluteString)
        let blankWeb = WorkspaceSidebarSelection.web(url: WorkspacePath.blankBrowserURLString)

        // Plain-click defaults
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: note, surface: .note), .currentPane)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .note), .externalApp)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .webPane), .currentPane)
        // about:blank is an in-app browser tab, not an external web link
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: blankWeb, surface: .note), .currentPane)

        // Global modifier grammar (identical across note and web targets)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: note, surface: .note, modifiers: .command), .backgroundTab)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .note, modifiers: .command), .backgroundTab)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: note, surface: .note, modifiers: .shift), .split(.right))
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .note, modifiers: .shift), .split(.right))
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: note, surface: .note, modifiers: [.command, .shift]), .newTab)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .webPane, modifiers: [.command, .shift]), .newTab)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: note, surface: .note, modifiers: [.command, .option]), .newWindow)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .note, modifiers: [.command, .option]), .newWindow)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .webPane, modifiers: [.command, .option]), .newWindow)

        // Option flips external <-> in-app for web URLs only
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .webPane, modifiers: .option), .externalApp)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .note, modifiers: .option), .currentPane)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: note, surface: .note, modifiers: .option), .currentPane)

        // Explicit disposition wins over modifiers and defaults
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(
                selection: note,
                surface: .note,
                modifiers: .command,
                explicitDisposition: .split(.left)
            ),
            .split(.left)
        )
    }

    func testNavigatorSplitOverflowFallsBackToNewTab() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = WorkspaceLayoutController(layoutStore: WorkspaceLayoutStore(rootDirectory: dir))
        controller.navigateActivePane(to: .note(path: "notes/current.md"))
        XCTAssertEqual(controller.tabs.count, 1)

        // Narrow window (< 561pt): split cannot fit -> canonical fallback opens a new tab and preserves current pane.
        let handled = WorkspaceNavigator.execute(
            selection: .note(path: "notes/overflow.md"),
            disposition: .split(.right),
            sourcePaneID: controller.activePaneID,
            controller: controller,
            availableSize: CGSize(width: 480, height: 600),
            openExternalURL: { _ in XCTFail("Should not open external URL") }
        )
        XCTAssertTrue(handled)
        XCTAssertEqual(controller.tabs.count, 2)
        XCTAssertEqual(controller.tabs[0].root.pane(id: controller.tabs[0].root.firstLeafID)?.selection, .note(path: "notes/current.md"))
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/overflow.md"))
    }

    func testNavigatorSplitLeftPlacesNewPaneFirst() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = WorkspaceLayoutController(layoutStore: WorkspaceLayoutStore(rootDirectory: dir))
        controller.navigateActivePane(to: .note(path: "notes/original.md"))
        let originalPaneID = controller.activePaneID

        WorkspaceNavigator.execute(
            selection: .note(path: "notes/left.md"),
            disposition: .split(.left),
            sourcePaneID: originalPaneID,
            controller: controller,
            availableSize: CGSize(width: 1000, height: 600),
            openExternalURL: { _ in XCTFail("Should not open external URL") }
        )

        XCTAssertEqual(controller.tabs.count, 1)
        if case .split(_, let axis, _, let first, let second) = controller.activeTab.root {
            XCTAssertEqual(axis, .vertical)
            XCTAssertEqual(first.pane(id: first.firstLeafID)?.selection, .note(path: "notes/left.md"))
            XCTAssertEqual(second.pane(id: second.firstLeafID)?.selection, .note(path: "notes/original.md"))
        } else {
            XCTFail("Expected split node")
        }
    }

    func testNavigatorNewWindowInvokesHandlerWithoutMutatingOriginController() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "notes/origin.md"))
        var openedTargets: [(WorkspaceSidebarSelection, Bool)] = []

        let handled = WorkspaceNavigator.execute(
            selection: .note(path: "notes/detached.md"),
            autoFocus: true,
            disposition: .newWindow,
            sourcePaneID: controller.activePaneID,
            controller: controller,
            availableSize: CGSize(width: 1000, height: 700),
            openExternalURL: { _ in XCTFail("Should not open external URL") },
            openInNewWindow: { openedTargets.append(($0, $1)) }
        )

        XCTAssertTrue(handled)
        XCTAssertEqual(openedTargets.count, 1)
        XCTAssertEqual(openedTargets.first?.0, .note(path: "notes/detached.md"))
        XCTAssertEqual(openedTargets.first?.1, true)
        XCTAssertEqual(controller.tabs.count, 1)
        XCTAssertEqual(controller.activeTab.paneCount, 1)
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/origin.md"))

        // Without a new-window handler, falls back cleanly to opening a new tab.
        let fallbackHandled = WorkspaceNavigator.execute(
            selection: .note(path: "notes/fallback.md"),
            disposition: .newWindow,
            sourcePaneID: controller.activePaneID,
            controller: controller,
            availableSize: CGSize(width: 1000, height: 700),
            openExternalURL: { _ in XCTFail("Should not open external URL") }
        )
        XCTAssertTrue(fallbackHandled)
        XCTAssertEqual(controller.tabs.count, 2)
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/fallback.md"))
    }

    func testMacKeyModifiersTracksAllFourAndConsumesOnce() {
        MacKeyModifiers.clear()
        MacKeyModifiers.record(flags: [.command, .shift, .alternate, .control])
        XCTAssertTrue(MacKeyModifiers.isCommandPressed)
        XCTAssertTrue(MacKeyModifiers.isShiftPressed)
        XCTAssertTrue(MacKeyModifiers.isOptionPressed)
        XCTAssertTrue(MacKeyModifiers.isControlPressed)

        let consumed = MacKeyModifiers.consumeCurrent()
        XCTAssertEqual(consumed, [.command, .shift, .option, .control])
        XCTAssertTrue(MacKeyModifiers.current.isEmpty)
    }
    #endif
}

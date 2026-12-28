import CoreGraphics
import Foundation
import SpitiPluginKit
import SwiftUI
import XCTest
@testable import Spiti

@MainActor
final class WorkspaceNavigatorTests: XCTestCase {

    func testAbsoluteNoteURLUsesSystemHandlerEvenWithoutAValidSource() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WorkspaceStore(rootDirectory: directory)
        let target = "unclaimed-test://sample"
        var openedURL: URL?

        XCTAssertTrue(WorkspacePath.isExternalURL(target))
        XCTAssertNil(WorkspacePath.webURL(from: target))
        WorkspaceNavigator.openWorkspaceLink(
            target,
            from: "invalid:source",
            store: store,
            openURL: OpenURLAction { url in
                openedURL = url
                return .handled
            },
            openWebLink: { _, _ in XCTFail("Expected an app handoff") },
            onOpenNote: { _, _ in XCTFail("Expected an app handoff") }
        )

        XCTAssertEqual(openedURL?.absoluteString, target)

        let noteURI = "spiti://local/projects/spiti"
        WorkspaceNavigator.openWorkspaceLink(
            noteURI,
            from: "invalid:source",
            store: store,
            openURL: OpenURLAction { url in
                openedURL = url
                return .handled
            },
            onOpenNote: { _, _ in XCTFail("Expected handoff to the workspace URL handler") }
        )
        XCTAssertEqual(openedURL?.absoluteString, noteURI)
    }

    func testOpenResolvedURLUsesThePluginPaneAndOriginalURLForExternalOpen() throws {
        let url = try XCTUnwrap(URL(string: "app-item://synthetic-updates/one"))
        let pane = PluginURLPane(
            descriptor: PluginPaneDescriptor(pluginID: "test", paneKind: "update", payloadJSON: "{}", title: "Update", systemImage: "link"),
            actionTitle: "Open Update",
            capabilities: .allPaneTargets(default: .newTab)
        )
        let resolved = try XCTUnwrap(WorkspaceNavigator.resolveURL(url.absoluteString) { _ in .pane(pane) })
        var dispatched: [URL] = []
        var opened: [PluginURLPane] = []
        let system = OpenURLAction { dispatched.append($0); return .handled }

        WorkspaceNavigator.openResolvedURL(resolved, openURL: system, openPluginPane: { opened.append($0) })
        XCTAssertEqual(opened, [pane])
        XCTAssertTrue(dispatched.isEmpty)

        WorkspaceNavigator.openResolvedURL(resolved, externally: true, openURL: system, openPluginPane: { opened.append($0) })
        XCTAssertEqual(opened, [pane])
        XCTAssertEqual(dispatched, [url])
    }

    func testLauncherModifierDispositionOnlyOverridesAnExplicitChoice() {
        let capabilities = OpenTargetCapabilities(from: BuiltInExecutableCommands.openURI.parameters)
        XCTAssertNil(WorkspaceNavigationPolicy.modifierDisposition(for: capabilities, surface: .launcher, modifiers: []))
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(
            WorkspaceNavigationPolicy.modifierDisposition(for: capabilities, surface: .launcher, modifiers: .shift),
            .splitRight
        )
        #endif
        XCTAssertNil(
            WorkspaceNavigationPolicy.modifierDisposition(for: .windowOnly, surface: .launcher, modifiers: .shift)
        )
    }

    func testDeclinedSystemURLReportsFailure() async throws {
        let target = try XCTUnwrap(WorkspaceNavigator.resolveURL("unclaimed-test://sample"))
        let accepted: Bool = await withCheckedContinuation { continuation in
            WorkspaceNavigator.openResolvedURL(
                target,
                openURL: OpenURLAction { _ in .discarded }
            ) { continuation.resume(returning: $0) }
        }
        XCTAssertFalse(accepted)
    }

    func testOpenURIRoutesRegisteredSchemesOnlyWithExplicitHandler() async throws {
        let uri = "spiti://folder"
        let unhandled = try XCTUnwrap(WorkspaceNavigator.resolveURL(uri))
        let explicit = try XCTUnwrap(WorkspaceNavigator.resolveURL(uri) { _ in .system })
        let declined = await WorkspaceNavigator.openSystemTarget(unhandled) { _ in
            XCTFail("Unclaimed Spiti URLs must not re-enter the application.")
            return true
        }
        guard case .failed = declined else { return XCTFail("Expected an unsupported URI error.") }

        let accepted = await WorkspaceNavigator.openSystemTarget(explicit) { url in
            XCTAssertEqual(url.absoluteString, uri)
            return true
        }
        guard case .opened(let url) = accepted else { return XCTFail("Expected an explicit system handoff.") }
        XCTAssertEqual(url.absoluteString, uri)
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

    // MARK: - NavigationModifierMap, OpenTargetCapabilities & Feedforward (Cross-Platform)

    func testNavigationModifierMapDefaultsUniquenessAndCodableRoundTrip() throws {
        var map = NavigationModifierMap.defaults
        XCTAssertEqual(map.modifiers(for: .backgroundTab), [.command])
        XCTAssertEqual(map.modifiers(for: .newTab), [.command, .shift])
        XCTAssertEqual(map.modifiers(for: .splitRight), [.shift])
        XCTAssertNil(map.modifiers(for: .splitDown))
        XCTAssertEqual(map.modifiers(for: .newWindow), [.command, .option])
        XCTAssertNil(map.disposition(for: []))
        XCTAssertEqual(map.disposition(for: [.command, .option]), .newWindow)

        // Assigning an existing chord steals it to preserve 1:1 uniqueness
        map.set([.command], for: .newWindow)
        XCTAssertEqual(map.modifiers(for: .newWindow), [.command])
        XCTAssertNil(map.modifiers(for: .backgroundTab))
        XCTAssertEqual(map.disposition(for: [.command]), .newWindow)

        // Assigning empty modifiers clears the disposition
        map.set([], for: .splitRight)
        XCTAssertNil(map.modifiers(for: .splitRight))

        // Assigning a new chord to splitDown and verifying Codable round-trip
        map.set([.option], for: .splitDown)
        let data = try JSONEncoder().encode(map)
        let decoded = try JSONDecoder().decode(NavigationModifierMap.self, from: data)
        XCTAssertEqual(decoded, map)
        XCTAssertEqual(decoded.disposition(for: [.option]), .splitDown)
        XCTAssertEqual(decoded.disposition(for: [.command]), .newWindow)
        XCTAssertNil(decoded.modifiers(for: .backgroundTab))
    }

    func testWorkspaceNavigationPolicyWithRemappedModifiersAndCapabilitiesClamping() {
        var customMap = NavigationModifierMap.defaults
        customMap.set([.shift], for: .newWindow)
        customMap.set([.option], for: .backgroundTab)

        let note = WorkspaceSidebarSelection.note(path: "notes/plan.md")
        let web = WorkspaceSidebarSelection.web(url: "https://example.com/docs")

        // Custom remapped chords apply uniformly
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(selection: note, surface: .note, modifiers: [.shift], modifierMap: customMap).disposition,
            .newWindow
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(selection: note, surface: .note, modifiers: [.option], modifierMap: customMap).disposition,
            .backgroundTab
        )
        // Explicit `.option` binding in modifierMap takes precedence over web-link Option flip
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(selection: web, surface: .webPane, modifiers: [.option], modifierMap: customMap).disposition,
            .backgroundTab
        )

        // `.windowOnly` clamps unsupported `.splitRight` back to `.currentPane` while honoring `.newWindow`
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(
                capabilities: .windowOnly,
                surface: .launcher,
                modifiers: [.shift],
                modifierMap: .defaults
            ).disposition,
            .currentPane
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(
                capabilities: .windowOnly,
                surface: .launcher,
                modifiers: [.command, .option],
                modifierMap: .defaults
            ).disposition,
            .newWindow
        )

        // `nil` capabilities ignore all modifiers
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(
                capabilities: nil,
                surface: .launcher,
                modifiers: [.command, .option],
                modifierMap: .defaults
            ).disposition,
            .currentPane
        )
    }

    func testWorkspaceNavigationPolicyFeedforwardSuffixRespectsCapabilitiesAndCustomMap() {
        let allPane = OpenTargetCapabilities.allPaneTargets(default: .currentPane)
        let terminalDefaultTab = OpenTargetCapabilities.allPaneTargets(default: .newTab)
        let webLauncher = OpenTargetCapabilities.webLink(surface: .launcher)

        XCTAssertNil(WorkspaceNavigationPolicy.feedforwardSuffix(for: allPane, modifiers: [], modifierMap: .defaults))
        XCTAssertNil(WorkspaceNavigationPolicy.feedforwardSuffix(for: nil, modifiers: [.command, .option], modifierMap: .defaults))

        XCTAssertEqual(
            WorkspaceNavigationPolicy.feedforwardSuffix(for: allPane, modifiers: [.command], modifierMap: .defaults),
            "in Background Tab"
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.feedforwardSuffix(for: allPane, modifiers: [.shift], modifierMap: .defaults),
            "in Split Right"
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.feedforwardSuffix(for: terminalDefaultTab, modifiers: [.command, .shift], modifierMap: .defaults),
            "in New Tab"
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.feedforwardSuffix(for: .windowOnly, modifiers: [.command, .option], modifierMap: .defaults),
            "in New Window"
        )
        XCTAssertNil(
            WorkspaceNavigationPolicy.feedforwardSuffix(for: .windowOnly, modifiers: [.shift], modifierMap: .defaults)
        )

        XCTAssertEqual(
            WorkspaceNavigationPolicy.feedforwardSuffix(for: webLauncher, surface: .launcher, modifiers: [.option], modifierMap: .defaults),
            "in App"
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.feedforwardSuffix(
                for: .webLink(surface: .webPane),
                surface: .webPane,
                modifiers: [.option],
                modifierMap: .defaults
            ),
            "in Browser"
        )

        var remapped = NavigationModifierMap.defaults
        remapped.set([.option], for: .splitDown)
        XCTAssertEqual(
            WorkspaceNavigationPolicy.feedforwardSuffix(for: webLauncher, surface: .launcher, modifiers: [.option], modifierMap: remapped),
            "in Split Below"
        )
    }

    #if targetEnvironment(macCatalyst)
    // MARK: - Mac Catalyst Policy & Execution

    func testNavigationPolicyPrecedenceAndModifierGrammar() {
        let note = WorkspaceSidebarSelection.note(path: "notes/plan.md")
        let url = URL(string: "https://example.com/docs")!
        let web = WorkspaceSidebarSelection.web(url: url.absoluteString)
        let blankWeb = WorkspaceSidebarSelection.web(url: WorkspacePath.blankBrowserURLString)

        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: note, surface: .note).disposition, .currentPane)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .note).disposition, .externalApp)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .webPane).disposition, .currentPane)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: blankWeb, surface: .note).disposition, .currentPane)

        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: note, surface: .note, modifiers: .command).disposition, .backgroundTab)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .note, modifiers: .command).disposition, .backgroundTab)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: note, surface: .note, modifiers: .shift).disposition, .splitRight)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .note, modifiers: .shift).disposition, .splitRight)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: note, surface: .note, modifiers: [.command, .shift]).disposition, .newTab)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .webPane, modifiers: [.command, .shift]).disposition, .newTab)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: note, surface: .note, modifiers: [.command, .option]).disposition, .newWindow)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .note, modifiers: [.command, .option]).disposition, .newWindow)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .webPane, modifiers: [.command, .option]).disposition, .newWindow)

        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .webPane, modifiers: .option).disposition, .externalApp)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: web, surface: .note, modifiers: .option).disposition, .currentPane)
        XCTAssertEqual(WorkspaceNavigationPolicy.resolve(selection: note, surface: .note, modifiers: .option).disposition, .currentPane)

        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(
                selection: note,
                surface: .note,
                modifiers: .command,
                explicitPlacement: PanePlacement(disposition: .splitLeft)
            ).disposition,
            .splitLeft
        )
    }

    func testNavigatorSplitOverflowFallsBackToNewTab() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = WorkspaceLayoutController(layoutStore: WorkspaceLayoutStore(rootDirectory: dir))
        controller.navigateActivePane(to: .note(path: "notes/current.md"))
        XCTAssertEqual(controller.tabs.count, 1)

        let handled = WorkspaceNavigator.execute(
            selection: .note(path: "notes/overflow.md"),
            placement: PanePlacement(disposition: .splitRight),
            sourcePaneID: controller.activePaneID,
            controller: controller,
            availableSize: CGSize(width: 480, height: 600),
            openExternalURL: { _ in XCTFail("Should not open external URL") }
        )
        XCTAssertTrue(handled.didOpen)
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
            placement: PanePlacement(disposition: .splitLeft),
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
            placement: PanePlacement(disposition: .newWindow),
            sourcePaneID: controller.activePaneID,
            controller: controller,
            availableSize: CGSize(width: 1000, height: 700),
            openExternalURL: { _ in XCTFail("Should not open external URL") },
            openInNewWindow: { openedTargets.append(($0, $1)) }
        )

        XCTAssertTrue(handled.didOpen)
        XCTAssertEqual(openedTargets.count, 1)
        XCTAssertEqual(openedTargets.first?.0, .note(path: "notes/detached.md"))
        XCTAssertEqual(openedTargets.first?.1, true)
        XCTAssertEqual(controller.tabs.count, 1)
        XCTAssertEqual(controller.activeTab.paneCount, 1)
        XCTAssertEqual(controller.activeSelection, .note(path: "notes/origin.md"))

        let fallbackHandled = WorkspaceNavigator.execute(
            selection: .note(path: "notes/fallback.md"),
            placement: PanePlacement(disposition: .newWindow),
            sourcePaneID: controller.activePaneID,
            controller: controller,
            availableSize: CGSize(width: 1000, height: 700),
            openExternalURL: { _ in XCTFail("Should not open external URL") }
        )
        XCTAssertTrue(fallbackHandled.didOpen)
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

    func testMacKeyModifiersClearSuppressesHeldHardwareModifierUntilChanged() {
        let originalProvider = MacKeyModifiers.hardwareModifierProvider
        defer {
            MacKeyModifiers.hardwareModifierProvider = originalProvider
            MacKeyModifiers.clear()
        }
        var held: NavigationModifiers = [.shift]
        MacKeyModifiers.hardwareModifierProvider = { held }
        MacKeyModifiers.clear()
        // Clearing suppresses the currently held hardware modifier.
        XCTAssertTrue(MacKeyModifiers.current.isEmpty)
        // Releasing and pressing again re-arms.
        held = []
        XCTAssertTrue(MacKeyModifiers.current.isEmpty)
        held = [.shift]
        XCTAssertEqual(MacKeyModifiers.current, [.shift])
        XCTAssertEqual(MacKeyModifiers.consumeCurrent(), [.shift])
        // Still held after consumeCurrent() remains suppressed (true consume-once).
        XCTAssertTrue(MacKeyModifiers.current.isEmpty)
    }

    func testShiftClickOnPluginURLOpensSplitRightInsteadOfHardcodedNewTab() throws {
        let originalProvider = MacKeyModifiers.hardwareModifierProvider
        defer {
            MacKeyModifiers.hardwareModifierProvider = originalProvider
            MacKeyModifiers.clear()
        }
        MacKeyModifiers.hardwareModifierProvider = { [] }
        MacKeyModifiers.clear()

        let pane = PluginURLPane(
            descriptor: PluginPaneDescriptor(
                pluginID: "fixture",
                paneKind: "player",
                payloadJSON: "{\"itemID\":\"abc\"}",
                title: "Fixture Item",
                systemImage: "waveform"
            ),
            actionTitle: "Open Fixture",
            capabilities: .allPaneTargets(default: .newTab)
        )
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "notes/origin.md"))

        // Plain click uses the plugin target's default disposition (.newTab).
        WorkspaceNavigator.openPluginTarget(
            pane.navigationTarget,
            placement: nil,
            revealIfOpen: false,
            surface: .note,
            sourcePaneID: controller.activePaneID,
            controller: controller,
            availableSize: CGSize(width: 1200, height: 800),
            openExternalURL: { _ in XCTFail("Should not open external URL") }
        )
        XCTAssertEqual(controller.tabs.count, 2)
        XCTAssertEqual(controller.activeTab.paneCount, 1)

        // Shift+click overrides .newTab and opens in a right split pane.
        controller.selectTab(id: controller.tabs[0].id)
        MacKeyModifiers.record(flags: [.shift])
        WorkspaceNavigator.openPluginTarget(
            pane.navigationTarget,
            placement: nil,
            revealIfOpen: false,
            surface: .note,
            sourcePaneID: controller.activePaneID,
            controller: controller,
            availableSize: CGSize(width: 1200, height: 800),
            openExternalURL: { _ in XCTFail("Should not open external URL") }
        )
        XCTAssertEqual(controller.activeTab.paneCount, 2)
        XCTAssertEqual(controller.activeSelection, .pluginPane(pane.descriptor))
    }
    #endif
}

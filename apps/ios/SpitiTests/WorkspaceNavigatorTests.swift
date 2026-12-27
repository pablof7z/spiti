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
            dispositionSupport: .allPaneTargets(default: .newTab)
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
        let support = BuiltInExecutableCommands.openURI.dispositionSupport ?? .none
        XCTAssertNil(WorkspaceNavigationPolicy.modifierDisposition(for: support, surface: .launcher, modifiers: []))
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(
            WorkspaceNavigationPolicy.modifierDisposition(for: support, surface: .launcher, modifiers: .shift),
            .split(.right)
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

    func testPinnedOpenDispositionMapsToOpenDisposition() {
        XCTAssertEqual(PinnedOpenDisposition.splitRight.openDisposition, .split(.right))
        XCTAssertEqual(PinnedOpenDisposition.splitBelow.openDisposition, .split(.down))
        XCTAssertEqual(PinnedOpenDisposition.currentPane.openDisposition, .currentPane)
        XCTAssertEqual(PinnedOpenDisposition.newTab.openDisposition, .newTab)
        XCTAssertEqual(PinnedOpenDisposition.backgroundTab.openDisposition, .backgroundTab)
        XCTAssertEqual(PinnedOpenDisposition.newWindow.openDisposition, .newWindow)
        XCTAssertNil(PinnedOpenDisposition(openDisposition: .externalApp))
        XCTAssertNil(PinnedOpenDisposition(openDisposition: .split(.left)))
        XCTAssertNil(PinnedOpenDisposition(openDisposition: .split(.up)))
    }

    // MARK: - NavigationModifierMap, DispositionSupport & Feedforward (Cross-Platform)

    func testNavigationModifierMapDefaultsUniquenessAndCodableRoundTrip() throws {
        var map = NavigationModifierMap.defaults
        XCTAssertEqual(map.modifiers(for: .backgroundTab), [.command])
        XCTAssertEqual(map.modifiers(for: .newTab), [.command, .shift])
        XCTAssertEqual(map.modifiers(for: .splitRight), [.shift])
        XCTAssertNil(map.modifiers(for: .splitBelow))
        XCTAssertEqual(map.modifiers(for: .newWindow), [.command, .option])
        XCTAssertNil(map.action(for: []))
        XCTAssertEqual(map.disposition(for: [.command, .option]), .newWindow)

        // Assigning an existing chord steals it to preserve 1:1 uniqueness
        map.set([.command], for: .newWindow)
        XCTAssertEqual(map.modifiers(for: .newWindow), [.command])
        XCTAssertNil(map.modifiers(for: .backgroundTab))
        XCTAssertEqual(map.action(for: [.command]), .newWindow)

        // Assigning empty modifiers clears the action
        map.set([], for: .splitRight)
        XCTAssertNil(map.modifiers(for: .splitRight))

        // Assigning a new chord to splitBelow and verifying Codable round-trip
        map.set([.option], for: .splitBelow)
        let data = try JSONEncoder().encode(map)
        let decoded = try JSONDecoder().decode(NavigationModifierMap.self, from: data)
        XCTAssertEqual(decoded, map)
        XCTAssertEqual(decoded.disposition(for: [.option]), .split(.down))
        XCTAssertEqual(decoded.disposition(for: [.command]), .newWindow)
        XCTAssertNil(decoded.modifiers(for: .backgroundTab))
    }

    func testWorkspaceNavigationPolicyWithRemappedModifiersAndDispositionSupportClamping() {
        var customMap = NavigationModifierMap.defaults
        customMap.set([.shift], for: .newWindow)
        customMap.set([.option], for: .backgroundTab)

        let note = WorkspaceSidebarSelection.note(path: "notes/plan.md")
        let web = WorkspaceSidebarSelection.web(url: "https://example.com/docs")

        // Custom remapped chords apply uniformly
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(selection: note, surface: .note, modifiers: [.shift], modifierMap: customMap),
            .newWindow
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(selection: note, surface: .note, modifiers: [.option], modifierMap: customMap),
            .backgroundTab
        )
        // Explicit `.option` binding in modifierMap takes precedence over web-link Option flip
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(selection: web, surface: .webPane, modifiers: [.option], modifierMap: customMap),
            .backgroundTab
        )

        // `.windowOnly` clamps unsupported `.split(.right)` back to `.currentPane` while honoring `.newWindow`
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(
                support: .windowOnly,
                surface: .launcher,
                modifiers: [.shift],
                modifierMap: .defaults
            ),
            .currentPane
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(
                support: .windowOnly,
                surface: .launcher,
                modifiers: [.command, .option],
                modifierMap: .defaults
            ),
            .newWindow
        )

        // `.none` ignores all modifiers
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(
                support: .none,
                surface: .launcher,
                modifiers: [.command, .option],
                modifierMap: .defaults
            ),
            .currentPane
        )
    }

    func testWorkspaceNavigationPolicyFeedforwardSuffixRespectsSupportAndCustomMap() {
        let allPane = DispositionSupport.allPaneTargets(default: .currentPane)
        let terminalDefaultTab = DispositionSupport.allPaneTargets(default: .newTab)
        let webLauncher = DispositionSupport.webLink(surface: .launcher)

        XCTAssertNil(WorkspaceNavigationPolicy.feedforwardSuffix(for: allPane, modifiers: [], modifierMap: .defaults))
        XCTAssertNil(WorkspaceNavigationPolicy.feedforwardSuffix(for: .none, modifiers: [.command, .option], modifierMap: .defaults))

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
        // Unsupported modifier for `.windowOnly` emits nil
        XCTAssertNil(
            WorkspaceNavigationPolicy.feedforwardSuffix(for: .windowOnly, modifiers: [.shift], modifierMap: .defaults)
        )

        // Option on web link flips external <-> in-app when Option is unbound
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

        // Custom remapped Option chord shows the remapped action suffix
        var remapped = NavigationModifierMap.defaults
        remapped.set([.option], for: .splitBelow)
        XCTAssertEqual(
            WorkspaceNavigationPolicy.feedforwardSuffix(for: webLauncher, surface: .launcher, modifiers: [.option], modifierMap: remapped),
            "in Split Below"
        )
    }

    func testPluginDispositionSupportAlwaysIncludesDefaultAndMapsToHostSupport() {
        let custom = PluginDispositionSupport(defaultDisposition: .newTab, supported: [.splitRight])
        XCTAssertTrue(custom.supported.contains(.newTab))
        XCTAssertTrue(custom.supported.contains(.splitRight))

        let mapped = custom.dispositionSupport
        XCTAssertEqual(
            mapped,
            .navigable(default: .newTab, supported: [.newTab, .split(.right)])
        )
        XCTAssertEqual(
            PluginDispositionSupport.windowOnly.dispositionSupport,
            .windowOnly
        )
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

        XCTAssertTrue(handled.didOpen)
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
            dispositionSupport: .allPaneTargets(default: .newTab)
        )
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "notes/origin.md"))

        // Plain click uses the plugin target's default disposition (.newTab).
        WorkspaceNavigator.openPluginTarget(
            pane.navigationTarget,
            disposition: nil,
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
            disposition: nil,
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

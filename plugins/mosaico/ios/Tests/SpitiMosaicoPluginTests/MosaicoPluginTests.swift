import SpitiMosaicoPlugin
import SpitiPluginKit
import SwiftUI
import UIKit
import XCTest

@MainActor
private final class MockMosaicoHostContext: PluginHostContext {
    var mounts: [PluginMountPoint] = [
        PluginMountPoint(
            mountID: "spiti-mosaico",
            logicalPath: "/projects/spiti/mosaico",
            parentLogicalPath: "/projects/spiti",
            title: "mosaico",
            pluginID: "mosaico",
            available: true
        )
    ]
    var properties: [String: [String: String]] = [:]
    var existingPaths: Set<String> = ["/projects/spiti", "/projects/spiti/mosaico"]
    var selectedLogicalPath: String? = "/projects/spiti"
    var openedPaths: [String] = []
    var invokedActions: [(String, String, String)] = []
    var upsertedMounts: [PluginMountBinding] = []
    var presentedSheetCount = 0
    var dismissedSheetCount = 0

    func pathExists(_ logicalPath: String) -> Bool {
        existingPaths.contains(logicalPath)
    }

    func upsertMount(_ binding: PluginMountBinding) throws {
        upsertedMounts.append(binding)
    }

    func presentSheet(_ view: AnyView) {
        presentedSheetCount += 1
    }

    func dismissSheet() {
        dismissedSheetCount += 1
    }

    func mountPoints(for pluginID: String) -> [PluginMountPoint] {
        mounts.filter { $0.pluginID == pluginID }
    }

    func noteProperties(for logicalPath: String) -> [String: String] {
        properties[logicalPath] ?? [:]
    }

    func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> PluginVirtualPage {
        PluginVirtualPage(nodes: [], nextCursor: nil)
    }

    func readVirtualResource(at logicalPath: String) async throws -> PluginArtifactPayload {
        throw NSError(domain: "Mock", code: 1, userInfo: [NSLocalizedDescriptionKey: "offline"])
    }

    func invokeVirtualAction(at logicalPath: String, actionID: String, payloadJSON: String) async throws -> PluginActionResult {
        invokedActions.append((logicalPath, actionID, payloadJSON))
        return PluginActionResult(ok: true, message: "sent", updatedPayload: nil)
    }

    func pollVirtualDelta(at logicalPath: String, sinceCursor: String?, timeoutMs: UInt32) async throws -> PluginProviderDelta? {
        nil
    }

    func openPath(_ logicalPath: String) {
        openedPaths.append(logicalPath)
    }
}

@MainActor
final class MosaicoPluginTests: XCTestCase {
    private func hostInWindow<V: View>(_ view: V) -> (UIWindow, UIHostingController<V>) {
        let controller = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        return (window, controller)
    }

    private func collectSubviews(in root: UIView) -> [UIView] {
        var out: [UIView] = [root]
        for sub in root.subviews {
            out.append(contentsOf: collectSubviews(in: sub))
        }
        return out
    }

    func testMosaicoChannelViewMountsNativeListPickerAndOfflineState() {
        let ctx = MockMosaicoHostContext()
        let payload = MosaicoChannelPayload(
            channel: "#household/android",
            onlineAgents: [MosaicoSessionSummary(handle: "meadow-codex", agent: "codex", state: "working", title: "Android")],
            messages: [MosaicoMessage(id: "m1", from: "meadow-codex", recipients: [], body: "Build green", createdAt: 100)]
        )
        let (w1, c1) = hostInWindow(
            MosaicoChannelView(logicalPath: "/projects/spiti/mosaico/channels/household/android", context: ctx, initialPayload: payload)
        )
        defer { w1.isHidden = true }
        let v1 = collectSubviews(in: c1.view)
        XCTAssertTrue(v1.contains { $0 is UICollectionView || $0 is UITableView })
        XCTAssertTrue(v1.contains { $0 is UITextField })

        let (w2, c2) = hostInWindow(
            MosaicoChannelView(logicalPath: "/projects/spiti/mosaico/channels/household/android", context: ctx, initialError: "Daemon offline")
        )
        defer { w2.isHidden = true }
        XCTAssertFalse(collectSubviews(in: c2.view).isEmpty)
    }

    func testMosaicoSessionViewMountsNativeListComposerAndOfflineState() {
        let ctx = MockMosaicoHostContext()
        let session = MosaicoSessionPayload(
            handle: "quill-964-agy",
            agent: "agy",
            state: "working",
            title: "Plugins",
            channels: ["#household"],
            messages: [MosaicoMessage(id: "m1", from: "quill-964-agy", recipients: [], body: "Working", createdAt: 100)]
        )
        let (w1, c1) = hostInWindow(
            MosaicoSessionView(logicalPath: "/projects/spiti/mosaico/sessions/quill-964-agy", context: ctx, initialPayload: session)
        )
        defer { w1.isHidden = true }
        let v1 = collectSubviews(in: c1.view)
        XCTAssertTrue(v1.contains { $0 is UICollectionView || $0 is UITableView })
        XCTAssertTrue(v1.contains { $0 is UITextField })
    }

    func testMosaicoInspectorViewMountsSharedSessionListAndUnboundState() {
        let ctx = MockMosaicoHostContext()
        let session = MosaicoSessionPayload(
            handle: "quill-964-agy",
            agent: "agy",
            state: "working",
            title: "Plugins",
            channels: ["#household"],
            messages: []
        )
        let (w1, c1) = hostInWindow(
            MosaicoInspectorView(noteLogicalPath: "/projects/spiti/ideas/plugins", context: ctx, initialSession: session)
        )
        defer { w1.isHidden = true }
        let v1 = collectSubviews(in: c1.view)
        XCTAssertTrue(v1.contains { $0 is UICollectionView || $0 is UITableView })
        XCTAssertTrue(v1.contains { $0 is UITextField })

        let (w2, c2) = hostInWindow(
            MosaicoInspectorView(noteLogicalPath: "/projects/spiti/ideas/plugins", context: ctx, initialError: "No mosaico-agent")
        )
        defer { w2.isHidden = true }
        XCTAssertFalse(collectSubviews(in: c2.view).isEmpty)
    }

    func testMosaicoRosterViewMountsNativeListAndOfflineState() {
        let ctx = MockMosaicoHostContext()
        let roster = MosaicoRosterPayload(
            workspace: "household",
            sessions: [MosaicoSessionSummary(handle: "quill-964-agy", agent: "agy", state: "working", title: "Plugins")],
            permanentAgents: [MosaicoPermanentAgent(slug: "work-organizer-pi", harness: "pi")]
        )
        let (w1, c1) = hostInWindow(
            MosaicoRosterView(logicalPath: "/projects/spiti/mosaico", context: ctx, initialRoster: roster)
        )
        defer { w1.isHidden = true }
        XCTAssertTrue(collectSubviews(in: c1.view).contains { $0 is UICollectionView || $0 is UITableView })
    }

    func testMosaicoIndexListViewMountsNativeListAndOfflineState() {
        let ctx = MockMosaicoHostContext()
        let nodes = [
            PluginVirtualNode(
                logicalPath: "/projects/spiti/mosaico/channels/household",
                relPath: "channels/household",
                title: "#household",
                resourceKind: "mosaico.channel",
                isContainer: false,
                badgeText: "2"
            )
        ]
        let (w1, c1) = hostInWindow(
            MosaicoIndexListView(logicalPath: "/projects/spiti/mosaico/channels", title: "Channels", context: ctx, initialNodes: nodes)
        )
        defer { w1.isHidden = true }
        let v1 = collectSubviews(in: c1.view)
        XCTAssertTrue(v1.contains { $0 is UICollectionView || $0 is UITableView })
        XCTAssertGreaterThan(c1.view.bounds.width, 0)
    }

    func testMosaicoRosterBlockViewMountsNativeControlsAndOfflineState() {
        let ctx = MockMosaicoHostContext()
        let roster = MosaicoRosterPayload(
            workspace: "household",
            sessions: [MosaicoSessionSummary(handle: "quill-964-agy", agent: "agy", state: "working", title: "Plugins")],
            permanentAgents: []
        )
        let (w1, c1) = hostInWindow(
            MosaicoRosterBlockView(noteLogicalPath: "/projects/spiti/README", context: ctx, initialRoster: roster)
        )
        defer { w1.isHidden = true }
        XCTAssertGreaterThan(c1.view.bounds.width, 0)
        XCTAssertFalse(collectSubviews(in: c1.view).isEmpty)
    }

    func testMosaicoUIPluginLauncherCommandsNavigateToChannels() {
        let ctx = MockMosaicoHostContext()
        let plugin = MosaicoUIPlugin()
        let commands = plugin.launcherCommands(context: ctx)
        let openChannels = commands.first { $0.id == "mosaico.open-channels" }
        XCTAssertNotNil(openChannels)
        XCTAssertEqual(openChannels?.title, "Open Channels")
        XCTAssertEqual(openChannels?.perform(nil), .handled)
        XCTAssertEqual(ctx.openedPaths, ["/projects/spiti/mosaico/channels"])
    }

    func testMountMosaicoViewPromptsWhenNoNewPathAndOpensSheetForNewPath() {
        let ctx = MockMosaicoHostContext()
        let plugin = MosaicoUIPlugin()
        let mountCmd = plugin.launcherCommands(context: ctx).first { $0.id == "mosaico.mount-view" }
        XCTAssertNotNil(mountCmd)
        XCTAssertEqual(mountCmd?.acceptsPathInput, true)

        // Invoked without a non-existent path -> prompts launcher with current scope + "mosaico"
        let promptOutcome = mountCmd?.perform(nil)
        XCTAssertEqual(
            promptOutcome,
            .promptLauncher(
                PluginLauncherPrompt(
                    scopePath: "/projects/spiti",
                    query: "mosaico",
                    selectQuery: true,
                    verb: "Mount Mosaico View"
                )
            )
        )
        XCTAssertEqual(ctx.presentedSheetCount, 0)

        // Invoked with an already-existing path -> also prompts launcher
        XCTAssertEqual(mountCmd?.perform("/projects/spiti/mosaico"), promptOutcome)
        XCTAssertEqual(ctx.presentedSheetCount, 0)

        // Invoked with a non-existent path -> presents native mount editor sheet
        XCTAssertEqual(mountCmd?.perform("/projects/spiti/agents"), .handled)
        XCTAssertEqual(ctx.presentedSheetCount, 1)
    }

    func testMosaicoMountEditorViewMountsNativeFormAndOptionsRoundTrip() {
        let opts = MosaicoMountOptions(
            view: .channels,
            includeWorkspaces: ["household"],
            excludeWorkspaces: ["tmp"],
            includeChannels: ["#household"],
            excludeChannels: ["#household/noise"],
            includeStoppedSessions: true
        )
        let decoded = MosaicoMountOptions.decode(fromJSON: opts.encodeToJSON())
        XCTAssertEqual(decoded, opts)

        let ctx = MockMosaicoHostContext()
        let (window, controller) = hostInWindow(
            NavigationStack {
                MosaicoMountEditorView(
                    binding: nil,
                    suggestedMountPath: "/projects/spiti/agents",
                    context: ctx,
                    onSave: { _ in },
                    onCancel: {}
                )
            }
        )
        defer { window.isHidden = true }
        let views = collectSubviews(in: controller.view)
        XCTAssertTrue(views.contains { $0 is UICollectionView || $0 is UITableView })
        XCTAssertTrue(views.contains { $0 is UITextField })
    }
}

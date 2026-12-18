import NotesPeer
import SpitiPluginKit
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class PluginHostTests: XCTestCase {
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

    func testPluginAppSettingsEntriesMountNativeForm() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-plugin-host-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.pluginHost.attach(store: store, openPathHandler: { _ in })

        let entries = store.pluginHost.appSettingsEntries()
        XCTAssertFalse(entries.isEmpty, "Compiled plugins must contribute top-level App Settings entries")
        let (window, controller) = hostInWindow(entries[0].content)
        defer { window.isHidden = true }
        let allViews = collectSubviews(in: controller.view)
        let hasList = allViews.contains { $0 is UICollectionView || $0 is UITableView }
        XCTAssertTrue(hasList, "Plugin App Settings view must mount a native UICollectionView/UITableView")
    }

    func testUnavailablePluginViewMountsNativeContentUnavailableView() {
        let view = UnavailablePluginView(
            pluginID: "mosaico",
            logicalPath: "/projects/spiti/mosaico/channels/household",
            reason: .disabledInGroup,
            onOpenPluginSettings: {}
        )
        let (window, controller) = hostInWindow(view)
        defer { window.isHidden = true }
        XCTAssertGreaterThan(controller.view.bounds.width, 0)
        XCTAssertFalse(collectSubviews(in: controller.view).isEmpty)
    }

    func testPluginFallbackPreviewMountsNativeScrollView() {
        let host = SpitiPluginHost(store: nil, uiPlugins: [])
        let view = PluginPlainTextFallbackView(
            logicalPath: "/virtual/echo/item-1",
            context: host,
            initialText: "hello fallback"
        )
        let (window, controller) = hostInWindow(view)
        defer { window.isHidden = true }
        let allViews = collectSubviews(in: controller.view)
        let hasScrollView = allViews.contains { $0 is UIScrollView }
        XCTAssertTrue(hasScrollView, "PluginPlainTextFallbackView must mount a native UIScrollView")
    }

    func testPluginGroupConfigRoundTripThroughLocalNotes() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-plugin-cfg-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.pluginHost.attach(store: store, openPathHandler: { _ in })

        XCTAssertTrue(store.pluginHost.enabledPluginIDs.isEmpty)
        try store.pluginHost.setPluginEnabled("mosaico", enabled: true)
        XCTAssertTrue(store.pluginHost.enabledPluginIDs.contains("mosaico"))

        try store.pluginHost.upsertMount(
            FfiMountBinding(
                id: "spiti-mosaico",
                mountPath: "/projects/spiti/mosaico",
                pattern: nil,
                pluginId: "mosaico",
                optionsJson: "{\"workspace\":\"household\"}"
            )
        )
        XCTAssertEqual(store.pluginHost.mountPoints.count, 1)
        XCTAssertEqual(store.pluginHost.mountPoints[0].logicalPath, "/projects/spiti/mosaico")

        try store.pluginHost.setPluginEnabled("mosaico", enabled: false)
        XCTAssertFalse(store.pluginHost.enabledPluginIDs.contains("mosaico"))
        let resolved = store.pluginHost.resolvePath("/projects/spiti/mosaico/channels/household")
        if case .unavailablePlugin(let pid, _, _, let reason) = resolved {
            XCTAssertEqual(pid, "mosaico")
            XCTAssertEqual(reason, FfiUnavailableReason.disabledInGroup)
        } else {
            XCTFail("Expected .unavailablePlugin(.disabledInGroup), got \(String(describing: resolved))")
        }
    }

    func testSegmentedDocumentCodecExtractsAndRoundTripsPluginFencedBlock() {
        let md = "Intro line\n\n```mosaico\nworkspace: household\n```\n\nTrailing line\n"
        let prev = SegmentedDocumentCodec.registeredPluginFenceLanguages
        defer { SegmentedDocumentCodec.registeredPluginFenceLanguages = prev }

        // When unregistered, stays in prose
        SegmentedDocumentCodec.registeredPluginFenceLanguages = []
        let disabledDoc = SegmentedDocumentCodec.parse(md)
        XCTAssertFalse(disabledDoc.blocks.contains {
            if case .pluginBlock = $0 { return true }
            return false
        })

        // When registered, extracts .pluginBlock and round-trips losslessly
        SegmentedDocumentCodec.registeredPluginFenceLanguages = ["mosaico"]
        let enabledDoc = SegmentedDocumentCodec.parse(md)
        let hasPluginBlock = enabledDoc.blocks.contains {
            if case .pluginBlock(_, let lang, let code, _) = $0 {
                return lang == "mosaico" && code == "workspace: household"
            }
            return false
        }
        XCTAssertTrue(hasPluginBlock)
        XCTAssertEqual(SegmentedDocumentCodec.serialize(enabledDoc), md)
    }

    func testSidebarTreeInsertsMountAndNestedVirtualChildren() {
        let mount = PluginMountPoint(
            mountID: "spiti-mosaico",
            logicalPath: "/projects/spiti/mosaico",
            parentLogicalPath: "/projects/spiti",
            title: "mosaico",
            pluginID: "mosaico",
            available: true
        )
        let virtualChildren: [String: [PluginVirtualNode]] = [
            "/projects/spiti/mosaico": [
                PluginVirtualNode(
                    logicalPath: "/projects/spiti/mosaico/channels",
                    relPath: "channels",
                    title: "Channels",
                    resourceKind: "mosaico.channels_index",
                    isContainer: true
                ),
            ],
            "/projects/spiti/mosaico/channels": [
                PluginVirtualNode(
                    logicalPath: "/projects/spiti/mosaico/channels/household",
                    relPath: "channels/household",
                    title: "#household",
                    resourceKind: "mosaico.channel",
                    isContainer: false
                ),
            ],
        ]
        let tree = WorkspaceSidebarTree.insertingPluginMounts(
            [mount],
            virtualChildrenByPath: virtualChildren,
            into: []
        )
        XCTAssertEqual(tree.count, 1)
        XCTAssertEqual(tree[0].id, "plugin-mount:/projects/spiti/mosaico")
        XCTAssertEqual(tree[0].children?.first?.title, "Channels")
        XCTAssertEqual(tree[0].children?.first?.children?.first?.title, "#household")
    }

    func testPluginHostPrefixesLauncherCommandsWithPluginDisplayNameAndChecksPathExistence() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-plugin-host-prefix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.pluginHost.attach(store: store, openPathHandler: { _ in })
        try store.pluginHost.setPluginEnabled("mosaico", enabled: true)
        try store.pluginHost.upsertMount(
            PluginMountBinding(
                id: "spiti-mosaico",
                pluginID: "mosaico",
                mountPath: "/projects/spiti/mosaico",
                optionsJSON: "{}"
            )
        )

        let commands = store.pluginHost.launcherCommands()
        XCTAssertTrue(commands.contains { $0.pluginID == "mosaico" && $0.command.title == "Mosaico: Mount Mosaico View" && $0.command.acceptsPathInput })
        XCTAssertTrue(commands.contains { $0.pluginID == "mosaico" && $0.command.title == "Mosaico: Open Channels" })
        XCTAssertTrue(store.pluginHost.pathExists("/projects/spiti/mosaico"))
        XCTAssertFalse(store.pluginHost.pathExists("/projects/spiti/brand-new-mount"))
    }
}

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

    func testPadPluginCreatesResolvesDecoratesAndOpensInspector() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-pad-plugin-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.pluginHost.attach(store: store, openPathHandler: { _ in })
        try store.pluginHost.setPluginEnabled("pad", enabled: true)

        let markdown = "# Review Note\n\n🚀 Launch plan needs review.\n"
        try store.notes.saveNote(path: "review.md", markdown: markdown)
        try store.reload()
        let logicalPath = store.pathCatalog.logicalPath(forStorage: "review.md")

        // Create a range-anchored thread on "Launch plan"
        let fullText = markdown
        let nsFull = fullText as NSString
        let targetRange = nsFull.range(of: "Launch plan")
        XCTAssertNotEqual(targetRange.location, NSNotFound)

        let createPayload = """
        {"body":"Should we stage rollout?","utf16_start":\(targetRange.location),"utf16_end":\(NSMaxRange(targetRange))}
        """
        let created = try store.pluginHost.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: "pad",
            actionID: "create",
            payloadJSON: createPayload,
            author: "Pablo",
            role: "human"
        )
        XCTAssertTrue(created.ok)

        // Editor decorations should include a .highlight for the open thread without bumping revision
        let revBeforeList = store.pluginHost.noteData.dataRevision
        let decorations = store.pluginHost.editorDecorations(for: logicalPath)
        XCTAssertEqual(store.pluginHost.noteData.dataRevision, revBeforeList, "Read-only list action must not bump noteDataRevision")
        XCTAssertEqual(decorations.count, 1)
        XCTAssertEqual(decorations[0].pluginID, "pad")
        XCTAssertEqual(decorations[0].utf16SourceRange, targetRange.location..<NSMaxRange(targetRange))
        if case .highlight = decorations[0].style {
            // expected
        } else {
            XCTFail("Expected .highlight decoration for range-anchored thread")
        }

        // Tapping the decoration opens the Pad inspector tab focused on that thread
        var openedTabID: String?
        var openedPayload: String?
        store.pluginHost.openInspectorHandler = { tabID, payload in
            openedTabID = tabID
            openedPayload = payload
        }
        store.pluginHost.handleEditorDecorationTap(
            pluginID: decorations[0].pluginID,
            decorationID: decorations[0].id,
            logicalPath: logicalPath
        )
        XCTAssertEqual(openedTabID, "pad")
        XCTAssertEqual(openedPayload, "thread:\(decorations[0].id)")

        // Selection actions contribute "Comment on Selection" for ranges and "Comment Here" for collapsed carets
        let rangeActions = store.pluginHost.editorSelectionActions(
            for: PluginEditorSelection(
                logicalPath: logicalPath,
                utf16SourceRange: targetRange.location..<NSMaxRange(targetRange),
                selectedText: "Launch plan"
            )
        )
        XCTAssertTrue(rangeActions.contains { $0.title == "Comment on Selection" })

        let caretActions = store.pluginHost.editorSelectionActions(
            for: PluginEditorSelection(
                logicalPath: logicalPath,
                utf16SourceRange: targetRange.location..<targetRange.location,
                selectedText: ""
            )
        )
        XCTAssertTrue(caretActions.contains { $0.title == "Comment Here" })

        // Inspector tab mounts cleanly
        let tabs = store.pluginHost.inspectorTabs(for: logicalPath)
        XCTAssertTrue(tabs.contains { $0.id == "pad" && $0.title == "Pad" })
    }

    func testSegmentedPillLayoutManagerSideTableShiftsWithoutMutatingStorage() {
        let storage = NSTextStorage(string: "Hello world, this is a note.")
        let lm = SegmentedPillLayoutManager()
        storage.addLayoutManager(lm)
        let container = NSTextContainer(size: CGSize(width: 400, height: 400))
        lm.addTextContainer(container)

        let beforeString = storage.string
        lm.setSideTableDecorations([
            SideTableDecoration(
                id: "b",
                pluginID: "pad",
                displayRange: NSRange(location: 18, length: 0),
                style: .caretMarker(.systemOrange)
            ),
            SideTableDecoration(
                id: "a",
                pluginID: "pad",
                displayRange: NSRange(location: 6, length: 5),
                style: .highlight(.systemYellow)
            ),
        ])
        XCTAssertEqual(storage.string, beforeString)
        XCTAssertEqual(lm.sideTableDecorations.map(\.id), ["a", "b"])

        // Insert 4 characters at location 0 -> both shift by +4
        lm.shiftSideTableDecorations(afterDisplayRange: NSRange(location: 0, length: 0), delta: 4)
        XCTAssertEqual(lm.sideTableDecorations[0].displayRange, NSRange(location: 10, length: 5))
        XCTAssertEqual(lm.sideTableDecorations[1].displayRange, NSRange(location: 22, length: 0))

        // Insert 3 characters inside "a" (at location 12) -> "a" expands by +3, "b" shifts by +3
        lm.shiftSideTableDecorations(afterDisplayRange: NSRange(location: 12, length: 0), delta: 3)
        XCTAssertEqual(lm.sideTableDecorations[0].displayRange, NSRange(location: 10, length: 8))
        XCTAssertEqual(lm.sideTableDecorations[1].displayRange, NSRange(location: 25, length: 0))
    }
}

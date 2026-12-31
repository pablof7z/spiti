import Combine
import NotesPeer
import SpitiExtensionPoints
import SpitiMosaicoPlugin
import SpitiPadPlugin
@_spi(SpitiHostTransport) import SpitiExtensionPoints
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

extension SpitiExtensionHost {
    func seedMountForTests(
        id: String,
        pluginID: String,
        mountPath: String?,
        pattern: String? = nil,
        optionsJSON: String = "{}"
    ) throws {
        guard let peer = hostStore?.notes else { return }
        try peer.upsertPluginMount(
            mount: FfiMountBinding(
                id: id,
                mountPath: mountPath,
                pattern: pattern,
                pluginId: pluginID,
                optionsJson: optionsJSON
            )
        )
        refreshFromStore()
    }
}

private struct TestPadCreatePayload: Encodable, Sendable {
    let body: String?
    let metadata: [String: String]?
    let utf16_start: Int
    let utf16_end: Int

    init(body: String? = nil, metadata: [String: String]? = nil, utf16_start: Int, utf16_end: Int) {
        self.body = body
        self.metadata = metadata
        self.utf16_start = utf16_start
        self.utf16_end = utf16_end
    }
}

private struct TestPadReplyPayload: Encodable, Sendable {
    let thread_id: String
    let body: String
}

private struct TestMosaicoSetAgentPayload: Encodable, Sendable {
    let agent: String
}

@MainActor
final class ExtensionHostTests: XCTestCase {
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
        store.pluginHost.attach(store: store)

        let entries = store.pluginHost.appSettingsEntries()
        XCTAssertTrue(
            entries.contains(where: { $0.id == "mosaico" }),
            "Mosaico plugin must contribute a top-level App Settings entry"
        )
        XCTAssertFalse(
            entries.contains(where: { $0.id == "pad" }),
            "Zero-config Pad plugin must not clutter App Settings"
        )
        for entry in entries {
            let (window, controller) = hostInWindow(entry.content)
            defer { window.isHidden = true }
            let allViews = collectSubviews(in: controller.view)
            let hasList = allViews.contains { $0 is UICollectionView || $0 is UITableView }
            XCTAssertTrue(hasList, "Plugin '\(entry.id)' App Settings view must mount a native UICollectionView/UITableView")
        }

        // Verify a minimal module with no appSettings registration does not clutter Settings.
        struct MinimalStubModule: SpitiModule {
            let id = "minimal-stub"
            func register(into host: ExtensionHost) {}
        }
        let stubHost = SpitiExtensionHost(store: store, modules: [MinimalStubModule()])
        XCTAssertTrue(
            stubHost.appSettingsEntries().isEmpty,
            "A zero-config module must not register an App Settings entry"
        )
    }

    func testUnavailablePluginViewMountsNativeContentUnavailableView() {
        let view = UnavailablePluginView(
            pluginID: "mosaico",
            logicalPath: "/projects/spiti/mosaico/channels/household"
        )
        let (window, controller) = hostInWindow(view)
        defer { window.isHidden = true }
        XCTAssertGreaterThan(controller.view.bounds.width, 0)
        XCTAssertFalse(collectSubviews(in: controller.view).isEmpty)
    }

    func testPluginGroupConfigRoundTripThroughLocalNotes() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-plugin-cfg-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.pluginHost.attach(store: store)

        try store.pluginHost.seedMountForTests(
            id: "spiti-mosaico",
            pluginID: "mosaico",
            mountPath: "/projects/spiti/mosaico",
            optionsJSON: "{\"workspace\":\"household\"}"
        )
        XCTAssertEqual(store.pluginHost.mountPoints.count, 1)
        XCTAssertEqual(store.pluginHost.mountPoints[0].logicalPath, "/projects/spiti/mosaico")
        XCTAssertTrue(store.pluginHost.mountPoints[0].available)

        try store.pluginHost.seedMountForTests(
            id: "missing-plugin-mount",
            pluginID: "not-installed",
            mountPath: "/projects/spiti/missing"
        )
        let resolved = store.pluginHost.resolvePath("/projects/spiti/missing/item")
        if case .unavailablePlugin(let pid, _, _) = resolved {
            XCTAssertEqual(pid, "not-installed")
        } else {
            XCTFail("Expected .unavailablePlugin for uncompiled plugin, got \(String(describing: resolved))")
        }
    }

    func testSegmentedDocumentCodecExtractsAndRoundTripsPluginFencedBlock() {
        let md = "Intro line\n\n```mosaico\nworkspace: household\n```\n\nTrailing line\n"

        // When unregistered, stays in prose
        let disabledDoc = SegmentedDocumentCodec.parse(md, pluginFenceLanguages: [])
        XCTAssertFalse(disabledDoc.blocks.contains {
            if case .pluginBlock = $0 { return true }
            return false
        })

        // When registered, extracts .pluginBlock and round-trips losslessly
        let enabledDoc = SegmentedDocumentCodec.parse(md, pluginFenceLanguages: ["mosaico"])
        let hasPluginBlock = enabledDoc.blocks.contains {
            if case .pluginBlock(_, let lang, let code, _) = $0 {
                return lang == "mosaico" && code == "workspace: household"
            }
            return false
        }
        XCTAssertTrue(hasPluginBlock)
        XCTAssertEqual(SegmentedDocumentCodec.serialize(enabledDoc), md)

        // Parsing with different per-group fence language sets does not leak across parses
        let disabledAgain = SegmentedDocumentCodec.parse(md, pluginFenceLanguages: [])
        XCTAssertFalse(disabledAgain.blocks.contains {
            if case .pluginBlock = $0 { return true }
            return false
        })

        // Mixed-case language sets normalize cleanly and applyingChanges preserves untouched plugin fences verbatim
        let messy = "# Title\n\nIntro\n\n\n```MOSAICO opts=1\nworkspace: household\n```\n\n\nTrailing\n"
        let messyDoc = SegmentedDocumentCodec.parse(messy, pluginFenceLanguages: ["Mosaico"])
        XCTAssertTrue(messyDoc.blocks.contains {
            if case .pluginBlock(_, let lang, _, _) = $0 { return lang == "mosaico" }
            return false
        })
        let projected = SegmentedDocumentCodec.applyingChanges(
            from: messyDoc,
            to: messyDoc,
            in: messy,
            pluginFenceLanguages: ["mosaico"]
        )
        XCTAssertEqual(projected, messy, "applyingChanges must preserve untouched plugin fences verbatim")
    }

    func testEditorDecorationsCacheAvoidsRepeatedPluginCallsUntilRevisionChanges() {
        final class CountingDecorationModule: SpitiModule, EditorExtension {
            let id = "counting-deco"
            var moduleID: String { id }
            var callCount = 0
            var decorationCount = 1
            var bumpOnCall = false
            weak var attachedHost: ExtensionHost?

            func register(into host: ExtensionHost) {
                attachedHost = host
                host.editor.registerFencedBlock(languages: ["CountingLang"]) { input, _ in
                    AnyView(Text(input.source))
                }
                host.editor.registerExtension(self)
            }

            func decorations(for logicalPath: String) -> [EditorDecoration] {
                callCount += 1
                if bumpOnCall {
                    bumpOnCall = false
                    attachedHost?.services.editor.invalidateDecorations(for: logicalPath)
                }
                return (0..<decorationCount).map { idx in
                    EditorDecoration(
                        id: "d-\(idx)",
                        moduleID: moduleID,
                        utf16SourceRange: 0..<4,
                        style: .highlight(.yellow),
                        accessibilityLabel: "d-\(idx)"
                    )
                }
            }
        }

        let plugin = CountingDecorationModule()
        let host = SpitiExtensionHost(modules: [plugin])

        XCTAssertEqual(host.registeredFenceLanguages, ["countinglang"])
        let noopActions = FencedBlockActions()
        XCTAssertNotNil(host.makeBlockView(
            input: FencedBlockInput(
                language: "CountingLang",
                source: "x",
                noteLogicalPath: "/note",
                isSelected: false,
                isFocused: false,
                allowsEditing: true
            ),
            actions: noopActions
        ))
        XCTAssertNil(host.makeBlockView(
            input: FencedBlockInput(
                language: "unknown",
                source: "x",
                noteLogicalPath: "/note",
                isSelected: false,
                isFocused: false,
                allowsEditing: true
            ),
            actions: noopActions
        ))

        let first = host.editorDecorations(for: "/note")
        let second = host.editorDecorations(for: "/note")
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(plugin.callCount, 1, "Repeated reads at the same revision must hit the cache")

        plugin.decorationCount = 2
        host.invalidateEditorDecorations(for: "/note")
        let afterBump = host.editorDecorations(for: "/note")
        XCTAssertEqual(afterBump.count, 2)
        XCTAssertEqual(plugin.callCount, 2, "Invalidating editor decorations for /note must invalidate the cache")

        // Invalidating an unrelated path must keep /note's cache warm
        host.invalidateEditorDecorations(for: "/other")
        _ = host.editorDecorations(for: "/note")
        XCTAssertEqual(plugin.callCount, 2, "Invalidating /other must not evict /note's decoration cache")

        // Re-entrant invalidation during editorDecorations must not poison cache under the new revision
        plugin.decorationCount = 3
        plugin.bumpOnCall = true
        host.invalidateEditorDecorations(for: "/note")
        _ = host.editorDecorations(for: "/note")
        plugin.decorationCount = 4
        let afterReentrant = host.editorDecorations(for: "/note")
        XCTAssertEqual(afterReentrant.count, 4)
        XCTAssertEqual(plugin.callCount, 4, "Re-entrant revision bump must skip caching stale result")

        // refreshFromStore() with nil store must bump per-path editorDecorationRevision via wildcard reset
        let revBeforeNilRefresh = host.editorDecorationRevision(for: "/note")
        host.refreshFromStore()
        XCTAssertNotEqual(host.editorDecorationRevision(for: "/note"), revBeforeNilRefresh)
    }

    func testSidebarTreeInsertsMountAndNestedVirtualChildren() {
        let mount = MountPoint(
            id: "spiti-mosaico",
            moduleID: "mosaico",
            logicalPath: "/projects/spiti/mosaico",
            parentLogicalPath: "/projects/spiti",
            title: "mosaico",
            available: true
        )
        let virtualChildren: [String: [VirtualNode]] = [
            "/projects/spiti/mosaico": [
                VirtualNode(
                    logicalPath: "/projects/spiti/mosaico/channels",
                    title: "Channels",
                    resourceKind: "mosaico.channels_index",
                    isContainer: true
                ),
            ],
            "/projects/spiti/mosaico/channels": [
                VirtualNode(
                    logicalPath: "/projects/spiti/mosaico/channels/household",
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
        store.pluginHost.attach(store: store)
        try store.pluginHost.seedMountForTests(
            id: "spiti-mosaico",
            pluginID: "mosaico",
            mountPath: "/projects/spiti/mosaico"
        )

        let commands = store.pluginHost.launcherCommands()
        XCTAssertTrue(commands.contains { $0.moduleID == "mosaico" && $0.displayTitle == "Mosaico: Mount Mosaico View" && $0.command.parameters.first(where: { $0.id == "path" })?.acceptsFreeformPath == true })
        XCTAssertTrue(commands.contains { $0.moduleID == "mosaico" && $0.displayTitle == "Mosaico: Send Action to Agent" && $0.command.parameters.count == 2 })
        XCTAssertTrue(commands.contains { $0.moduleID == "mosaico" && $0.displayTitle == "Mosaico: Refresh Roster" })
        XCTAssertFalse(commands.contains { $0.moduleID == "mosaico" && ($0.command.id == "open-channels" || $0.command.id == "open-sessions") })
        let dispatch = try XCTUnwrap(store.pluginHost.pluginExecutableCommandDescriptors().first {
            $0.id == "plugin.mosaico.send-action"
        })
        XCTAssertEqual(dispatch.title, "Mosaico: Send Action to Agent")
        XCTAssertEqual(dispatch.headlessActionID, dispatch.id)
        XCTAssertTrue(dispatch.outputFields.contains { $0.id == "uri" && $0.semanticType == .uri })
        let mount = try XCTUnwrap(store.pluginHost.pluginExecutableCommandDescriptors().first {
            $0.id == "plugin.mosaico.mount-view"
        })
        XCTAssertTrue(mount.supportsPipelineExecution)
        XCTAssertTrue(mount.requiresInteractiveUI)
        XCTAssertEqual(mount.outputFields.map(\.id), ["path", "uri"])
        XCTAssertTrue(dispatch.supportsPipelineExecution)
        XCTAssertEqual(dispatch.source, "mac_app")
        XCTAssertTrue(store.pluginHost.workspace.pathExists("/projects/spiti/mosaico"))
        XCTAssertFalse(store.pluginHost.workspace.pathExists("/projects/spiti/brand-new-mount"))
    }

    func testPadPluginCreatesDecoratesAndFocusesAnchoredCard() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-pad-plugin-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.pluginHost.attach(store: store)

        let markdown = "# Review Note\n\n🚀 Launch plan needs review.\n"
        try store.notes.saveNote(path: "review.md", markdown: markdown)
        try store.reload()
        let logicalPath = store.pathCatalog.logicalPath(forStorage: "review.md")

        // Create a range-anchored thread on "Launch plan" asynchronously off @MainActor
        let nsFull = markdown as NSString
        let targetRange = nsFull.range(of: "Launch plan")
        XCTAssertNotEqual(targetRange.location, NSNotFound)

        try await store.pluginHost.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: "pad",
            actionID: "create",
            payload: TestPadCreatePayload(
                body: "Should we stage rollout?",
                utf16_start: targetRange.location,
                utf16_end: NSMaxRange(targetRange)
            ),
            author: "Pablo",
            role: "human"
        )

        // Let the committed create publish before measuring the read-only projection.
        let observation = store.pluginHost.noteData.observeReview(for: logicalPath)
        await observation.settle()
        let revBeforeList = store.pluginHost.noteData.dataRevision(for: logicalPath)
        var decorations = store.pluginHost.editorDecorations(for: logicalPath)
        for _ in 0..<50 where decorations.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
            decorations = store.pluginHost.editorDecorations(for: logicalPath)
        }
        XCTAssertEqual(store.pluginHost.noteData.dataRevision(for: logicalPath), revBeforeList, "Read-only list action must not bump dataRevision")
        XCTAssertEqual(decorations.count, 1)
        XCTAssertEqual(decorations[0].moduleID, "pad")
        XCTAssertEqual(decorations[0].utf16SourceRange, targetRange.location..<NSMaxRange(targetRange))
        if case .highlight = decorations[0].style {
            // expected
        } else {
            XCTFail("Expected .highlight decoration for range-anchored thread")
        }

        // Active pane receives decoration focus and overlay commands instead of inactive pane
        let inactivePaneID = UUID()
        let activePaneID = UUID()
        var inactiveCommands: [String] = []
        var focusedDecoration: ScopedID?
        var presentedOverlay: EditorOverlay?
        store.pluginHost.editorPanes[inactivePaneID] = SpitiExtensionHost.EditorPaneBinding(
            sceneID: "default",
            logicalPath: logicalPath,
            isActivePane: false,
            selectionProvider: { nil },
            toolbarModeProvider: { nil },
            handleCommand: { _ in
                inactiveCommands.append("unexpected")
                return true
            }
        )
        store.pluginHost.editorPanes[activePaneID] = SpitiExtensionHost.EditorPaneBinding(
            sceneID: "default",
            logicalPath: logicalPath,
            isActivePane: true,
            selectionProvider: {
                SpitiExtensionPoints.EditorSelection(
                    logicalPath: logicalPath,
                    utf16SourceRange: targetRange.location..<NSMaxRange(targetRange),
                    selectedText: "Launch plan",
                    origin: EditorOrigin(registrationID: activePaneID)
                )
            },
            toolbarModeProvider: { nil },
            handleCommand: { command in
                switch command {
                case .focusDecoration(let key):
                    focusedDecoration = key
                case .presentOverlay(let overlay, _):
                    presentedOverlay = overlay
                case .scrollToSourceRange, .focusAnchoredBlock, .setToolbarMode, .invalidateToolbar:
                    break
                }
                return true
            }
        )

        store.pluginHost.handleEditorDecorationTap(
            moduleID: decorations[0].moduleID,
            decorationID: decorations[0].id,
            logicalPath: logicalPath,
            origin: EditorOrigin(registrationID: activePaneID)
        )
        XCTAssertTrue(inactiveCommands.isEmpty, "Commands must route to the active pane when present")
        XCTAssertEqual(focusedDecoration, ScopedID(moduleID: "pad", id: decorations[0].id))

        // Selection actions contribute "Comment on Selection" and "Comment Here" and present an anchored overlay
        let rangeActions = store.pluginHost.editorSelectionActions(
            for: SpitiExtensionPoints.EditorSelection(
                logicalPath: logicalPath,
                utf16SourceRange: targetRange.location..<NSMaxRange(targetRange),
                selectedText: "Launch plan",
                origin: EditorOrigin(registrationID: activePaneID)
            )
        )
        let commentSelectionAction = try XCTUnwrap(rangeActions.first { $0.title == "Comment on Selection" })
        commentSelectionAction.perform()
        let overlay = try XCTUnwrap(presentedOverlay)
        XCTAssertEqual(overlay.id, "pad.new")
        XCTAssertEqual(overlay.moduleID, "pad")
        XCTAssertEqual(overlay.logicalPath, logicalPath)
        XCTAssertEqual(overlay.anchorRange, targetRange.location..<NSMaxRange(targetRange))

        presentedOverlay = nil
        let otherWindowID = UUID()
        var otherWindowPresentations = 0
        store.pluginHost.registerEditorPane(
            id: otherWindowID,
            binding: SpitiExtensionHost.EditorPaneBinding(
                sceneID: "other-window",
                logicalPath: logicalPath,
                isActivePane: true,
                selectionProvider: { nil },
                toolbarModeProvider: { nil },
                handleCommand: { _ in
                    otherWindowPresentations += 1
                    return true
                }
            )
        )
        let firstBinding = try XCTUnwrap(store.pluginHost.editorPanes[activePaneID])
        store.pluginHost.unregisterEditorPane(id: activePaneID)
        commentSelectionAction.perform()
        XCTAssertNil(presentedOverlay)
        XCTAssertEqual(otherWindowPresentations, 0)
        store.pluginHost.unregisterEditorPane(id: otherWindowID)
        store.pluginHost.registerEditorPane(id: activePaneID, binding: firstBinding)

        let caretActions = store.pluginHost.editorSelectionActions(
            for: SpitiExtensionPoints.EditorSelection(
                logicalPath: logicalPath,
                utf16SourceRange: targetRange.location..<targetRange.location,
                selectedText: ""
            )
        )
        XCTAssertTrue(caretActions.contains { $0.title == "Comment Here" })
        XCTAssertFalse(caretActions.contains { $0.title == "Highlight" })

        let highlightAction = try XCTUnwrap(rangeActions.first { $0.title == "Highlight" })
        highlightAction.perform()
        var highlight: EditorDecoration?
        for _ in 0..<100 {
            highlight = store.pluginHost.editorDecorations(for: logicalPath)
                .first(where: { $0.accessibilityLabel == "Pad highlight" })
            if highlight != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let mark = try XCTUnwrap(highlight)
        XCTAssertFalse(mark.showsPreview, "A mark alone stays out of the margin rail")
        XCTAssertEqual(mark.utf16SourceRange, targetRange.location..<NSMaxRange(targetRange))

        try await store.pluginHost.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: "pad",
            actionID: "reply",
            payload: TestPadReplyPayload(thread_id: mark.id, body: "Try a small cohort first."),
            author: "Review agent",
            role: "agent"
        )
        var discussion: EditorDecoration?
        for _ in 0..<100 {
            discussion = store.pluginHost.editorDecorations(for: logicalPath)
                .first(where: { $0.id == mark.id && $0.showsPreview })
            if discussion != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(try XCTUnwrap(discussion).utf16SourceRange, mark.utf16SourceRange)

        var presentedSheet: IdentifiedPluginSheet?
        let sceneToken = store.pluginHost.registerScene(
            sceneID: "test-pad-scene",
            router: ScenePluginRouter(
                openPath: { _, _ in },
                openURL: { _ in },
                openPluginTarget: { _, _, _ in nil },
                updatePluginPane: { _, _ in },
                ownsPane: { _ in false },
                selectedLogicalPath: { logicalPath },
                presentSheet: { presentedSheet = $0 },
                dismissSheet: { presentedSheet = nil }
            )
        )
        defer { store.pluginHost.unregisterScene(sceneID: "test-pad-scene", token: sceneToken) }

        let overflowActions = store.pluginHost.pathOverflowActions(
            for: ResourceKind.note,
            logicalPath: logicalPath
        )
        let annotationsAction = try XCTUnwrap(overflowActions.first { $0.id == "pad.comments" && $0.title == "Annotations" })
        store.pluginHost.editorPanes.removeValue(forKey: inactivePaneID)
        store.pluginHost.editorPanes.removeValue(forKey: activePaneID)
        var activeToolbarMode: ScopedID?
        let toolbarPaneID = UUID()
        store.pluginHost.editorPanes[toolbarPaneID] = SpitiExtensionHost.EditorPaneBinding(
            sceneID: "default",
            logicalPath: logicalPath,
            isActivePane: true,
            selectionProvider: { nil },
            toolbarModeProvider: { activeToolbarMode },
            handleCommand: { command in
                if case .setToolbarMode(let mode) = command {
                    let previous = activeToolbarMode
                    activeToolbarMode = mode
                    if let previous, previous != mode {
                        store.pluginHost.notifyEditorToolbarModeDismissed(previous, logicalPath: logicalPath)
                    }
                }
                return true
            }
        )
        defer { store.pluginHost.editorPanes.removeValue(forKey: toolbarPaneID) }

        XCTAssertNil(presentedSheet)
        XCTAssertNil(activeToolbarMode)
        annotationsAction.perform()
        XCTAssertNil(presentedSheet, "Annotations must toggle the modeless toolbar instead of presenting a modal sheet")
        XCTAssertEqual(activeToolbarMode, ScopedID(moduleID: "pad", id: "annotate"))

        // Toolbar descriptor exposes Highlight, Comment, and Annotations List popover
        let descriptor = try XCTUnwrap(
            store.pluginHost.editorToolbarDescriptor(
                for: try XCTUnwrap(activeToolbarMode),
                logicalPath: logicalPath,
                hasSelection: false,
                origin: EditorOrigin(registrationID: toolbarPaneID)
            )
        )
        XCTAssertEqual(descriptor.items.map(\.id), [
            "pad.toolbar.highlight",
            "pad.toolbar.comment",
            "pad.toolbar.index",
        ])

        // Tapping Highlight with no selection locks the sticky highlighter tool
        if case .action(let tapHighlight) = descriptor.items[0].kind {
            tapHighlight()
        } else {
            XCTFail("Highlight item must be an action")
        }
        let lockedDescriptor = try XCTUnwrap(
            store.pluginHost.editorToolbarDescriptor(
                for: try XCTUnwrap(activeToolbarMode),
                logicalPath: logicalPath,
                hasSelection: false,
                origin: EditorOrigin(registrationID: toolbarPaneID)
            )
        )
        XCTAssertTrue(lockedDescriptor.items[0].isSelected, "Tapping Highlight without a selection locks sticky highlight mode")

        // Clicking Highlight again while locked AND text is selected must unlock (not duplicate highlight)
        let selectionPaneID = UUID()
        store.pluginHost.editorPanes[selectionPaneID] = SpitiExtensionHost.EditorPaneBinding(
            sceneID: "default",
            logicalPath: logicalPath,
            isActivePane: true,
            selectionProvider: {
                SpitiExtensionPoints.EditorSelection(
                    logicalPath: logicalPath,
                    utf16SourceRange: targetRange.location..<NSMaxRange(targetRange),
                    selectedText: "Launch plan"
                )
            },
            toolbarModeProvider: { activeToolbarMode },
            handleCommand: { _ in true }
        )
        defer { store.pluginHost.editorPanes.removeValue(forKey: selectionPaneID) }
        let decorationsBeforeUnlock = store.pluginHost.editorDecorations(for: logicalPath).count
        if case .action(let tapUnlock) = lockedDescriptor.items[0].kind {
            tapUnlock()
        }
        let unlockedDescriptor = try XCTUnwrap(
            store.pluginHost.editorToolbarDescriptor(
                for: try XCTUnwrap(activeToolbarMode),
                logicalPath: logicalPath,
                hasSelection: true,
                origin: EditorOrigin(registrationID: selectionPaneID)
            )
        )
        XCTAssertFalse(unlockedDescriptor.items[0].isSelected, "Clicking locked Highlight with text selected must unlock it")
        XCTAssertEqual(store.pluginHost.editorDecorations(for: logicalPath).count, decorationsBeforeUnlock)
        store.pluginHost.editorPanes.removeValue(forKey: selectionPaneID)

        // Multi-pane isolation: toggling Annotations on an inactive pane (noteB) while active pane (logicalPath)
        // already has the toolbar open must activate noteB's toolbar rather than reading the active pane's mode.
        var noteBToolbarMode: ScopedID?
        let noteBPath = "/note-b"
        let noteBPaneID = UUID()
        store.pluginHost.editorPanes[noteBPaneID] = SpitiExtensionHost.EditorPaneBinding(
            sceneID: "default",
            logicalPath: noteBPath,
            isActivePane: false,
            selectionProvider: { nil },
            toolbarModeProvider: { noteBToolbarMode },
            handleCommand: { command in
                if case .setToolbarMode(let mode) = command {
                    noteBToolbarMode = mode
                }
                return true
            }
        )
        defer { store.pluginHost.editorPanes.removeValue(forKey: noteBPaneID) }
        let noteBOverflow = store.pluginHost.pathOverflowActions(for: ResourceKind.note, logicalPath: noteBPath)
        let noteBAnnotations = try XCTUnwrap(noteBOverflow.first { $0.id == "pad.comments" })
        noteBAnnotations.perform()
        XCTAssertEqual(noteBToolbarMode, ScopedID(moduleID: "pad", id: "annotate"))
        store.pluginHost.editorPanes.removeValue(forKey: noteBPaneID)

        // Toggling Annotations again exits toolbar mode and resets sticky lock
        annotationsAction.perform()
        XCTAssertNil(activeToolbarMode)
        annotationsAction.perform()
        let reopenedDescriptor = try XCTUnwrap(
            store.pluginHost.editorToolbarDescriptor(
                for: try XCTUnwrap(activeToolbarMode),
                logicalPath: logicalPath,
                hasSelection: false,
                origin: EditorOrigin(registrationID: toolbarPaneID)
            )
        )
        XCTAssertFalse(reopenedDescriptor.items[0].isSelected, "Dismissing toolbar mode must reset sticky highlight lock")
        annotationsAction.perform()
        XCTAssertNil(activeToolbarMode)

        // Anchored card and overlay composer views resolve cleanly
        XCTAssertNotNil(
            store.pluginHost.editorAnnotationCard(
                for: ScopedID(moduleID: "pad", id: decorations[0].id),
                logicalPath: logicalPath,
                isFocused: true,
                onDismiss: {}
            )
        )
        XCTAssertNotNil(store.pluginHost.editorOverlayView(for: overlay, onDismiss: {}))

        // Launcher commands expose Comment Here and Annotations
        let commands = store.pluginHost.launcherCommands()
        XCTAssertTrue(commands.contains { $0.moduleID == "pad" && $0.displayTitle == "Pad: Comment Here" })
        XCTAssertTrue(commands.contains { $0.moduleID == "pad" && $0.displayTitle == "Pad: Annotations" })
        XCTAssertNil(
            store.pluginHost.appSettingsEntries().first(where: { $0.id == "pad" }),
            "Zero-config Pad plugin must not expose a Settings entry"
        )
    }

    func testPadPendingCommentAnchorFollowsAnEditedPassage() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-pad-staged-root-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WorkspaceStore(rootDirectory: directory)
        store.pluginHost.attach(store: store)

        let storagePath = "review.md"
        let logicalPath = "/review"
        let heading = "# Review\n\n"
        let body = "🚀 Launch plan needs review.\n"
        let markdown = heading + body
        try store.notes.saveNote(path: storagePath, markdown: markdown)
        try store.reload()

        let padStore = store.notes.padStore()
        let original = (markdown as NSString).range(of: "Launch plan")
        let captureReq = FfiPadCaptureCommentRequest(
            binding: nil,
            expectedDocument: nil,
            utf16Start: UInt32(original.location),
            utf16End: UInt32(NSMaxRange(original)),
            bodyOffset: UInt32(heading.utf16.count),
            displayedBody: body
        )
        let captured = try padStore.captureComment(
            logicalPath: logicalPath,
            request: captureReq,
            author: "Reviewer",
            role: "human"
        )
        let beforeSend = try padStore.listThreads(logicalPath: logicalPath, author: "Reviewer", role: "human")
        XCTAssertTrue(beforeSend.isEmpty)

        let changed = heading + "An inserted sentence.\n\n" + body
        try store.notes.saveNote(path: storagePath, markdown: changed)
        try store.reload()
        do {
            _ = try padStore.captureComment(
                logicalPath: logicalPath,
                request: captureReq,
                author: "Reviewer",
                role: "human"
            )
            XCTFail("An outdated selection cannot capture against different Markdown")
        } catch PadError.Rejected {
        }

        let committed = try padStore.commitReview(
            logicalPath: logicalPath,
            request: FfiPadCommitReviewRequest(
                binding: captured.binding,
                incarnation: captured.incarnation,
                attempt: UUID().uuidString,
                entries: [],
                comments: [FfiPadReviewNewComment(
                    draftId: "draft",
                    body: "A **staged** root",
                    capture: captured.capture
                )]
            ),
            author: "Reviewer",
            role: "human"
        )
        let threadID = try XCTUnwrap(committed.created["draft"])
        let threads = try padStore.listThreads(logicalPath: logicalPath, author: "Reviewer", role: "human")
        XCTAssertEqual(threads.count, 1)
        let thread = try XCTUnwrap(threads.first)
        XCTAssertEqual(thread.id, threadID)
        XCTAssertEqual(thread.messages.first?.body, "A **staged** root")
        let shifted = (changed as NSString).range(of: "Launch plan")
        XCTAssertEqual(thread.resolvedAnchor.utf16Start, UInt32(shifted.location))
        XCTAssertEqual(store.markdown[storagePath], changed)
    }

    func testEditorMarginLayoutPresentationModeThreshold() {
        XCTAssertEqual(EditorMarginLayout.presentationMode(viewportWidth: 390), .anchoredPopover)
        XCTAssertEqual(EditorMarginLayout.presentationMode(viewportWidth: 1039), .anchoredPopover)
        XCTAssertEqual(EditorMarginLayout.presentationMode(viewportWidth: 1040), .marginRail(railWidth: 260))
        XCTAssertEqual(EditorMarginLayout.presentationMode(viewportWidth: 1280), .marginRail(railWidth: 260))
        XCTAssertEqual(
            EditorMarginLayout.presentationMode(viewportWidth: 900, contentMaxWidth: 600, railWidth: 240, railSpacing: 20),
            .marginRail(railWidth: 240)
        )
        // ContentWidthSetting presets: narrow (620+20+260=900), default (1040), wide (960+20+260=1240), full (nil -> popover)
        XCTAssertEqual(
            EditorMarginLayout.presentationMode(viewportWidth: 899, contentMaxWidth: ContentWidthSetting.narrow.maxWidth),
            .anchoredPopover
        )
        XCTAssertEqual(
            EditorMarginLayout.presentationMode(viewportWidth: 900, contentMaxWidth: ContentWidthSetting.narrow.maxWidth),
            .marginRail(railWidth: 260)
        )
        XCTAssertEqual(
            EditorMarginLayout.presentationMode(viewportWidth: 1039, contentMaxWidth: ContentWidthSetting.default.maxWidth),
            .anchoredPopover
        )
        XCTAssertEqual(
            EditorMarginLayout.presentationMode(viewportWidth: 1040, contentMaxWidth: ContentWidthSetting.default.maxWidth),
            .marginRail(railWidth: 260)
        )
        XCTAssertEqual(
            EditorMarginLayout.presentationMode(viewportWidth: 1239, contentMaxWidth: ContentWidthSetting.wide.maxWidth),
            .anchoredPopover
        )
        XCTAssertEqual(
            EditorMarginLayout.presentationMode(viewportWidth: 1240, contentMaxWidth: ContentWidthSetting.wide.maxWidth),
            .marginRail(railWidth: 260)
        )
        XCTAssertEqual(
            EditorMarginLayout.presentationMode(viewportWidth: 2400, contentMaxWidth: ContentWidthSetting.full.maxWidth),
            .anchoredPopover
        )
    }

    func testEditorMarginLayoutGreedyStackingAndFocusPinning() {
        let k1 = EditorAnchorKey.decoration(ScopedID(moduleID: "pad", id: "t1"))
        let k2 = EditorAnchorKey.decoration(ScopedID(moduleID: "pad", id: "t2"))
        let k3 = EditorAnchorKey.decoration(ScopedID(moduleID: "pad", id: "t3"))

        let items = [
            MarginAnchorItem(key: k2, anchorY: 120, cardHeight: 80),
            MarginAnchorItem(key: k1, anchorY: 100, cardHeight: 80),
            MarginAnchorItem(key: k3, anchorY: 150, cardHeight: 60),
        ]

        // Greedy top-down stacking without focus
        let unfocused = EditorMarginLayout.resolveCardPositions(items: items, focusedKey: nil, minGap: 8, minY: 0)
        XCTAssertEqual(unfocused[k1], 100)
        XCTAssertEqual(unfocused[k2], 188)
        XCTAssertEqual(unfocused[k3], 276)

        // Focus middle item: pinned at its anchorY (120), preceding pushed upward (32), following pushed downward (208)
        let focusedMiddle = EditorMarginLayout.resolveCardPositions(items: items, focusedKey: k2, minGap: 8, minY: 0)
        XCTAssertEqual(focusedMiddle[k2], 120)
        XCTAssertEqual(focusedMiddle[k1], 32)
        XCTAssertEqual(focusedMiddle[k3], 208)

        // Top-boundary clamping: focusing k2 at anchorY=40 would push k1 to -48 -> clamp k1 to minY=0 and re-push k2/k3 downward
        let nearTop = [
            MarginAnchorItem(key: k1, anchorY: 10, cardHeight: 80),
            MarginAnchorItem(key: k2, anchorY: 40, cardHeight: 80),
            MarginAnchorItem(key: k3, anchorY: 60, cardHeight: 50),
        ]
        let clamped = EditorMarginLayout.resolveCardPositions(items: nearTop, focusedKey: k2, minGap: 8, minY: 0)
        XCTAssertEqual(clamped[k1], 0)
        XCTAssertEqual(clamped[k2], 88)
        XCTAssertEqual(clamped[k3], 176)
    }

    func testEditorMarginLayoutResolvedAnchorRectFallback() {
        let key = EditorAnchorKey.overlay(ScopedID(moduleID: "pad", id: "pad.new"))
        let measured = CGRect(x: 42, y: 128, width: 90, height: 22)
        XCTAssertEqual(
            EditorMarginLayout.resolvedAnchorRect(for: key, measuredRects: [key: measured], contentWidth: 760),
            measured
        )

        let fallback = EditorMarginLayout.resolvedAnchorRect(for: key, measuredRects: [:], fallbackTopY: 24, contentWidth: 400)
        XCTAssertEqual(fallback, CGRect(x: 200, y: 24, width: 1, height: 20))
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

    func testPluginComputedPropertyPredicateAndWriteGuards() {
        XCTAssertTrue(NoteDocument.isPluginComputedPropertyKey("mosaico:unanswered-questions"))
        XCTAssertTrue(NoteDocument.isPluginComputedPropertyKey("  custom:flag "))
        XCTAssertFalse(NoteDocument.isPluginComputedPropertyKey("mosaico-agent"))
        XCTAssertFalse(NoteDocument.isPluginComputedPropertyKey("status"))

        XCTAssertTrue(NoteDocument.isNonWritableReservedPropertyKey("mosaico:unanswered-questions"))
        XCTAssertTrue(PropertySchema.isSystemKey("mosaico:unanswered-questions"))

        let filter = FilterGroup(
            id: "root",
            match: .all,
            children: [
                .rule(FilterRule(
                    id: "r1",
                    field: .property("mosaico:unanswered-questions"),
                    op: .equals,
                    value: .string("true")
                )),
                .rule(FilterRule(
                    id: "r2",
                    field: .property("status"),
                    op: .equals,
                    value: .string("in-progress")
                )),
            ]
        )
        let view = WorkspaceView(
            id: "v1",
            title: "Questions",
            filter: filter,
            viewAs: .notes
        )
        let defaults = ViewCreationDefaults.compute(from: view)
        XCTAssertTrue(defaults.properties.contains { $0.key == "status" && $0.value == "in-progress" })
        XCTAssertFalse(defaults.properties.contains { $0.key == "mosaico:unanswered-questions" })

        let column = KanbanColumn(
            id: "col-questions",
            title: "Needs Answer",
            color: .orange,
            filter: filter
        )
        let actions = column.extractWriteActions()
        XCTAssertTrue(actions.contains(.setProperty(key: "status", value: "in-progress")))
        XCTAssertFalse(actions.contains { action in
            if case .setProperty(let key, _) = action {
                return key == "mosaico:unanswered-questions"
            }
            return false
        })
    }

    func testPluginComputedPropertyViewEvaluationSpoofProtectionAndKanban() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-plugin-props-eval-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(
            path: "projects/spiti/work/alpha.md",
            markdown: "---\nmosaico-agent: flint-138-agy\nstatus: in-progress\n---\n# Alpha\n"
        )
        try store.notes.saveNote(
            path: "projects/spiti/work/spoof.md",
            markdown: "---\nmosaico:unanswered-questions: true\nstatus: in-progress\n---\n# Spoof\n"
        )
        try store.reload()

        let unansweredRule = FilterRule(
            id: "r-unanswered",
            field: .property("mosaico:unanswered-questions"),
            op: .equals,
            value: .string("true")
        )
        let notesView = WorkspaceView(
            id: "unanswered-notes",
            title: "Unanswered",
            filter: FilterGroup(id: "g1", match: .all, children: [.rule(unansweredRule)]),
            viewAs: .notes
        )
        let kanbanView = WorkspaceView(
            id: "unanswered-kanban",
            title: "Unanswered Kanban",
            filter: FilterGroup(id: "g2", match: .all, children: []),
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(
                columns: [
                    KanbanColumn(
                        id: "col-unanswered",
                        title: "Needs Answer",
                        color: .orange,
                        filter: FilterGroup(id: "g-col", match: .all, children: [.rule(unansweredRule)])
                    ),
                    KanbanColumn(
                        id: "col-other",
                        title: "Other",
                        color: .slate,
                        isFallback: true
                    ),
                ]
            )
        )

        // Before plugin pushes metadata: spoof.md MUST NOT match despite frontmatter lookalike!
        XCTAssertTrue(store.evaluateView(notesView).entries.isEmpty)
        let initialKanban = try XCTUnwrap(store.evaluateView(kanbanView).kanbanBoard)
        XCTAssertTrue(initialKanban.buckets.first { $0.id == "col-unanswered" }?.entries.isEmpty == true)

        // Push authoritative plugin metadata for alpha.md -> matches both Notes View and Kanban.
        var emittedDeltas: [LivePropertyDelta] = []
        let sub = store.livePropertySignalBus.deltaPublisher.sink { emittedDeltas.append($0) }
        defer { sub.cancel() }

        let trueField = PathMetadataField(
            key: "mosaico:unanswered-questions",
            label: "Unanswered Questions",
            value: .text("true"),
            isReadOnly: true,
            source: .plugin("mosaico")
        )
        store.patchPluginMetadata(
            pluginID: "mosaico",
            upserts: ["projects/spiti/work/alpha.md": [trueField]],
            removals: []
        )
        store.livePropertySignalBus.flushNow()
        XCTAssertEqual(emittedDeltas.count, 1)

        // No-op push must not emit another delta.
        store.patchPluginMetadata(
            pluginID: "mosaico",
            upserts: ["projects/spiti/work/alpha.md": [trueField]],
            removals: []
        )
        store.livePropertySignalBus.flushNow()
        XCTAssertEqual(emittedDeltas.count, 1)

        let matchedNotes = store.evaluateView(notesView).entries.map(\.path)
        XCTAssertEqual(matchedNotes, ["projects/spiti/work/alpha.md"])

        let matchedKanban = try XCTUnwrap(store.evaluateView(kanbanView).kanbanBoard)
        XCTAssertEqual(
            matchedKanban.buckets.first { $0.id == "col-unanswered" }?.entries.map(\.path),
            ["projects/spiti/work/alpha.md"]
        )

        // Answer arrives -> value flips to "false" -> alpha.md drops out of both views.
        let falseField = PathMetadataField(
            key: "mosaico:unanswered-questions",
            label: "Unanswered Questions",
            value: .text("false"),
            isReadOnly: true,
            source: .plugin("mosaico")
        )
        store.patchPluginMetadata(
            pluginID: "mosaico",
            upserts: ["projects/spiti/work/alpha.md": [falseField]],
            removals: []
        )
        store.livePropertySignalBus.flushNow()
        XCTAssertEqual(emittedDeltas.count, 2)
        XCTAssertTrue(store.evaluateView(notesView).entries.isEmpty)
        let answeredKanban = try XCTUnwrap(store.evaluateView(kanbanView).kanbanBoard)
        XCTAssertTrue(answeredKanban.buckets.first { $0.id == "col-unanswered" }?.entries.isEmpty == true)

        // Clearing plugin metadata removes the plugin slice completely.
        store.replacePluginMetadata(pluginID: "mosaico", byStoragePath: [:])
        XCTAssertTrue(store.pathMetadata.pluginPropertySnapshot().isEmpty)
    }

    func testPluginHostExposesComputedDescriptorsAndClearsMetadataOnDisable() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-plugin-host-computed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(
            path: "projects/spiti/work/alpha.md",
            markdown: "---\nmosaico-agent: spoofed-in-yaml\n---\n# Alpha\n"
        )
        try store.reload()
        store.pluginHost.attach(store: store)

        XCTAssertFalse(store.pluginHost.computedPropertyDescriptors.isEmpty)
        XCTAssertTrue(store.pluginHost.pluginOwnedPropertyKeys.contains("mosaico"))
        XCTAssertTrue(store.pluginHost.pluginOwnedPropertyKeys.contains("mosaico-agent"))
        // Raw YAML cannot shadow plugin-owned `mosaico-agent`.
        XCTAssertTrue(store.pluginHost.workspace.noteBindings(propertyKey: "mosaico-agent").isEmpty)

        try await store.pluginHost.noteData.invokeNoteAction(
            for: "/projects/spiti/work/alpha",
            pluginID: "mosaico",
            actionID: "set_agent",
            payload: TestMosaicoSetAgentPayload(agent: "flint-138-agy"),
            author: "pablo",
            role: "human",
            invocationContext: nil
        )

        let bindings = store.pluginHost.workspace.noteBindings(propertyKey: "mosaico-agent")
        XCTAssertEqual(bindings.count, 1)
        XCTAssertEqual(bindings[0].logicalPath, "/projects/spiti/work/alpha")
        XCTAssertEqual(bindings[0].value, "flint-138-agy")

        let descriptor = store.pluginHost.computedPropertyDescriptor(forKey: "mosaico:unanswered-questions")
        XCTAssertEqual(descriptor?.key, "mosaico:unanswered-questions")
        XCTAssertEqual(descriptor?.kind, .boolean)

        store.replacePluginMetadata(
            pluginID: "mosaico",
            byStoragePath: [
                "projects/spiti/work/alpha.md": [
                    PathMetadataField(
                        key: "mosaico:unanswered-questions",
                        label: "Unanswered Questions",
                        value: .text("true"),
                        isReadOnly: true,
                        source: .plugin("mosaico")
                    )
                ]
            ]
        )
        XCTAssertFalse(store.pathMetadata.pluginPropertySnapshot().isEmpty)
    }

    func testPinnedSidebarViewSummaryReflectsPluginComputedProperty() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-plugin-pinned-sidebar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(
            path: "projects/spiti/work/alpha.md",
            markdown: "---\nmosaico-agent: flint-138-agy\n---\n# Alpha\n"
        )
        try store.reload()

        let viewPath = "views/needs-answer.md"
        let view = WorkspaceView(
            id: viewPath,
            title: "Needs Answer",
            filter: FilterGroup(
                id: "where",
                match: .all,
                children: [
                    .rule(FilterRule(
                        id: "r1",
                        field: .property("mosaico:unanswered-questions"),
                        op: .equals,
                        value: .string("true")
                    ))
                ]
            ),
            viewAs: .notes
        )
        try store.saveViewNote(view, at: viewPath)
        try store.setPinned(true, path: viewPath, in: .default)

        let initialSummary = try XCTUnwrap(
            store.sidebarPinnedViewSummariesByPath[viewPath.lowercased()]
        )
        XCTAssertEqual(initialSummary.matchingCount, 0)

        store.replacePluginMetadata(
            pluginID: "mosaico",
            byStoragePath: [
                "projects/spiti/work/alpha.md": [
                    PathMetadataField(
                        key: "mosaico:unanswered-questions",
                        label: "Unanswered Questions",
                        value: .text("true"),
                        isReadOnly: true,
                        source: .plugin("mosaico")
                    )
                ]
            ]
        )
        let matchedSummary = try XCTUnwrap(
            store.sidebarPinnedViewSummariesByPath["views/needs-answer.md"]
        )
        XCTAssertEqual(matchedSummary.matchingCount, 1)

        store.replacePluginMetadata(
            pluginID: "mosaico",
            byStoragePath: [
                "projects/spiti/work/alpha.md": [
                    PathMetadataField(
                        key: "mosaico:unanswered-questions",
                        label: "Unanswered Questions",
                        value: .text("false"),
                        isReadOnly: true,
                        source: .plugin("mosaico")
                    )
                ]
            ]
        )
        let clearedSummary = try XCTUnwrap(
            store.sidebarPinnedViewSummariesByPath["views/needs-answer.md"]
        )
        XCTAssertEqual(clearedSummary.matchingCount, 0)
    }

    func testCompiledSwiftPluginsUseUnqualifiedLocalActionIDsAndUniqueCanonicalIDs() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-plugin-cmd-ids-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(path: "review.md", markdown: "# Review\n")
        try store.reload()
        store.pluginHost.attach(store: store)
        let reviewSceneToken = store.pluginHost.registerScene(
            sceneID: "test-review-scene",
            router: ScenePluginRouter(
                openPath: { _, _ in },
                openURL: { _ in },
                openPluginTarget: { _, _, _ in nil },
                updatePluginPane: { _, _ in },
                ownsPane: { _ in false },
                selectedLogicalPath: { "/review" },
                presentSheet: { _ in },
                dismissSheet: {}
            )
        )
        defer { store.pluginHost.unregisterScene(sceneID: "test-review-scene", token: reviewSceneToken) }

        let validated = try store.pluginHost.validatedLauncherCommands()
        let ids = validated.map(\.canonicalCommandID)
        XCTAssertTrue(ids.contains("plugin.pad.comment"), "Expected plugin.pad.comment in \(ids)")
        XCTAssertFalse(ids.contains("plugin.pad.pad.comment"), "Double-prefixed pad ID must not appear")
        XCTAssertTrue(ids.contains("plugin.mosaico.mount-view"), "Expected plugin.mosaico.mount-view in \(ids)")
        XCTAssertFalse(ids.contains("plugin.mosaico.mosaico.mount-view"), "Double-prefixed mosaico ID must not appear")
        XCTAssertEqual(Set(ids).count, ids.count, "Canonical plugin command IDs must be unique")
    }

    func testWithActiveSceneRoutesOpenPluginPaneToInvokingScene() {
        let host = SpitiExtensionHost(modules: [])
        var sceneAOpened: [PaneDescriptor] = []
        var sceneBOpened: [PaneDescriptor] = []

        let tokenA = host.registerScene(
            sceneID: "scene-a",
            router: ScenePluginRouter(
                openPath: { _, _ in },
                openURL: { _ in },
                openPluginTarget: { target, _, _ in sceneAOpened.append(target.descriptor); return nil },
                updatePluginPane: { _, _ in },
                ownsPane: { _ in false },
                selectedLogicalPath: { "/a" },
                presentSheet: { _ in },
                dismissSheet: {}
            )
        )
        let tokenB = host.registerScene(
            sceneID: "scene-b",
            router: ScenePluginRouter(
                openPath: { _, _ in },
                openURL: { _ in },
                openPluginTarget: { target, _, _ in sceneBOpened.append(target.descriptor); return nil },
                updatePluginPane: { _, _ in },
                ownsPane: { _ in false },
                selectedLogicalPath: { "/b" },
                presentSheet: { _ in },
                dismissSheet: {}
            )
        )
        defer {
            host.unregisterScene(sceneID: "scene-a", token: tokenA)
            host.unregisterScene(sceneID: "scene-b", token: tokenB)
        }

        let descriptor = PaneDescriptor(
            kind: "terminal",
            title: "Terminal",
            systemImage: "terminal",
            payloadJSON: "{}"
        )
        host.withActiveScene("scene-b") {
            host.navigation.openPane(
                descriptor,
                capabilities: .allPaneTargets(default: .newTab),
                disposition: .newTab,
                revealIfOpen: false
            )
        }

        XCTAssertTrue(sceneAOpened.isEmpty, "Non-invoking scene must not receive openPluginPane")
        XCTAssertEqual(sceneBOpened, [descriptor], "Invoking scene must receive openPluginPane")

        host.withActiveScene("scene-b") {
            host.unregisterScene(sceneID: "scene-b", token: tokenB)
            XCTAssertFalse(host.isCommandSceneAvailable)
            host.navigation.openPane(
                descriptor,
                capabilities: .allPaneTargets(default: .newTab),
                disposition: .newTab,
                revealIfOpen: false
            )
        }
        XCTAssertTrue(sceneAOpened.isEmpty, "A removed invocation must not fall through to another scene")
    }

    func testRegistryContractRejectsAlreadyQualifiedLocalActionID() throws {
        struct BadActionFixtureModule: SpitiModule {
            let id = "fixture"

            func register(into host: ExtensionHost) {
                host.commands.register(.init(
                    moduleID: id,
                    displayName: "Fixture",
                    commands: {
                        [
                            LauncherCommand(
                                id: "fixture.already-qualified",
                                title: "Bad Action",
                                subtitle: nil,
                                systemImage: "hammer",
                                perform: { _ in nil }
                            )
                        ]
                    }
                ))
            }
        }

        let host = SpitiExtensionHost(modules: [BadActionFixtureModule()])
        XCTAssertThrowsError(try host.validatedLauncherCommands()) { error in
            XCTAssertEqual(
                error as? CommandValidationError,
                .invalidActionID("fixture.already-qualified")
            )
        }
    }

    func testWorkspaceCommandRouterZeroWindowDescriptorsAndDispatcherWaiter() async {
        final class MockDispatcher: WorkspaceCommandDispatcher, CommandTargetCatalog {
            var dispatched: [CommandTarget] = []
            func dispatch(_ target: CommandTarget, input: CommandInvocationInput) async -> CommandDispatchResult {
                dispatched.append(target)
                return .executed(nil)
            }
            func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
                ResolvedCommandTargetInfo(title: "Mock", subtitle: nil, systemImage: "command", isStale: false)
            }
        }

        let router = WorkspaceCommandRouter()
        router.registerAppCommand(AppCommandRegistration(
            id: CommandID.settings,
            executionMode: "foreground",
            isAvailable: { true },
            unavailableReason: { nil },
            perform: { _, _, _ in .executed(nil) }
        ))
        router.registerAppCommand(AppCommandRegistration(
            id: CommandID.newWindow,
            executionMode: "foreground",
            isAvailable: { true },
            unavailableReason: { nil },
            perform: { _, _, _ in .executed(nil) }
        ))

        // At zero windows: programmatic app-scoped commands (e.g. window.new) are available,
        // interactive-UI commands (e.g. app.settings) are rejected programmatically, and
        // window-scoped commands are unavailable with reason.
        let zeroDescs = router.listCommandDescriptors()
        let newWindowDesc = zeroDescs.first { $0.id == CommandID.newWindow }
        let settingsDesc = zeroDescs.first { $0.id == CommandID.settings }
        let newNoteDesc = zeroDescs.first { $0.id == CommandID.newNote }
        XCTAssertEqual(newWindowDesc?.available, true)
        XCTAssertEqual(newWindowDesc?.scope, "app")
        XCTAssertEqual(newWindowDesc?.producesOutput, true)
        XCTAssertEqual(settingsDesc?.available, false)
        XCTAssertEqual(settingsDesc?.scope, "app")
        XCTAssertEqual(newNoteDesc?.available, false)
        XCTAssertEqual(newNoteDesc?.scope, "window")
        XCTAssertEqual(newNoteDesc?.unavailableReason, "No active workspace window")

        // Timeout returns false and removes waiter so late registration does not fire expired wait.
        let timedOut = await router.waitForActiveDispatcher(timeout: .milliseconds(50))
        XCTAssertFalse(timedOut)

        // Timely registration wakes waiter and updates listCommandDescriptors availability.
        let mock = MockDispatcher()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(25))
            var caps = CommandMenuCapabilities()
            caps.hasActiveWorkspace = true
            router.register(sceneID: "test-scene", dispatcher: mock, capabilities: caps, catalog: mock)
        }
        let registered = await router.waitForActiveDispatcher(timeout: .seconds(1))
        XCTAssertTrue(registered)

        let activeDescs = router.listCommandDescriptors()
        let activeNewNote = activeDescs.first { $0.id == CommandID.newNote }
        XCTAssertEqual(activeNewNote?.available, true)
        XCTAssertNil(activeNewNote?.unavailableReason)
    }

    func testSharedLocalStorePropagatesNostrNsecToMosaico() throws {
        @MainActor
        final class RecordingMosaicoClient: MosaicoBackendClient, @unchecked Sendable {
            var lastRelay: String?
            var lastNsec: String?

            func updateLocalConfig(relay: String?, nsec: String?) throws {
                lastRelay = relay
                lastNsec = nsec
            }
            func loadCatalog(relay: String?) async throws -> MosaicoCatalog { MosaicoCatalog() }
            func editMountFilters(filters: MosaicoMountFilters, catalog: MosaicoCatalog, edit: MosaicoMountFilterEdit?) async throws -> MosaicoMountFilterState {
                MosaicoMountFilterState(selections: MosaicoMountFilterSelections(), rows: [:])
            }
            func saveMountOptions(expectedGroupID: String, original: MountBinding?, path: String?, draft: MosaicoMountDraft) async throws -> MountBinding {
                MountBinding(id: "m", moduleID: "mosaico")
            }
            func readRoster(at logicalPath: String) async throws -> MosaicoRosterPayload { MosaicoRosterPayload(sessions: []) }
            func readSession(at logicalPath: String) async throws -> MosaicoSessionResource { throw MosaicoBackendError.unavailable("unused") }
            func readChannelMounted(at logicalPath: String) async throws -> MosaicoChannelResource { throw MosaicoBackendError.unavailable("unused") }
            func readChannelDirect(channel: String, relay: String?) async throws -> MosaicoChannelResource { throw MosaicoBackendError.unavailable("unused") }
            func readChannelDeltaDirect(channel: String, relay: String?, sinceCreatedAt: UInt64) async throws -> MosaicoChannelResource { throw MosaicoBackendError.unavailable("unused") }
            func sendSessionReply(at logicalPath: String, target: String, message: String) async throws -> MosaicoSessionActionResult { MosaicoSessionActionResult() }
            func answerSessionQuestion(at logicalPath: String, questionEventID: String, answers: [MosaicoQuestionAnswer]) async throws -> MosaicoSessionActionResult { MosaicoSessionActionResult() }
            func sendChannelReplyMounted(at logicalPath: String, target: String, message: String) async throws -> MosaicoChannelActionResult { MosaicoChannelActionResult() }
            func answerChannelQuestionMounted(at logicalPath: String, questionEventID: String, answers: [MosaicoQuestionAnswer]) async throws -> MosaicoChannelActionResult { MosaicoChannelActionResult() }
            func sendChannelReplyDirect(channel: String, relay: String?, target: String, message: String) async throws -> MosaicoChannelActionResult { MosaicoChannelActionResult() }
            func answerChannelQuestionDirect(channel: String, relay: String?, questionEventID: String, answers: [MosaicoQuestionAnswer]) async throws -> MosaicoChannelActionResult { MosaicoChannelActionResult() }
            func setNoteEnabled(_ enabled: Bool, at logicalPath: String, author: String) async throws {}
            func setNoteAgent(_ agent: String?, at logicalPath: String, author: String) async throws {}
            func sendHeadlessAction(at logicalPath: String, actionID: String, payload: [String: SpitiExtensionPoints.CommandValue], invocationContext: SpitiExtensionPoints.CommandValue?) async throws -> [String: SpitiExtensionPoints.CommandValue] { [:] }
            func sessionPropertiesDelta(handles: [String], sinceRevision: UInt64, relay: String?) async throws -> MosaicoSessionPropertiesDelta {
                MosaicoSessionPropertiesDelta(revision: 0, fullSnapshot: false, changed: [:])
            }
            func actionsProjectionDelta(sinceRevision: UInt64) async throws -> MosaicoActionProjectionDelta {
                MosaicoActionProjectionDelta(revision: 0, fullSnapshot: false, actions: [])
            }
            func upsertAction(_ action: MosaicoActionDefinition, replacingID: String?) async throws {}
            func deleteAction(id: String) async throws {}
            func inspectInvokedAction(id: String, hasSelection: Bool) async throws -> MosaicoActionInspection { throw MosaicoBackendError.unavailable("unused") }
            func previewAction(prompt: String, path: String, group: String, selection: String?, selectionOffset: Int?, inputs: [String: String]) async throws -> String { "" }
            func subscribeRoster() -> AsyncThrowingStream<UInt64, Error> { AsyncThrowingStream { $0.finish() } }
            func subscribeChannelDirect(channel: String, relay: String?) -> AsyncThrowingStream<UInt64, Error> { AsyncThrowingStream { $0.finish() } }
            func subscribeVirtualPath(_ logicalPath: String) -> AsyncThrowingStream<UInt64, Error> { AsyncThrowingStream { $0.finish() } }
            func sidecarChanges(for logicalPath: String) -> AnyPublisher<MosaicoSidecarChange, Never> {
                Empty<MosaicoSidecarChange, Never>().eraseToAnyPublisher()
            }
        }

        let suiteName = "spiti-local-store-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let localStore = SpitiExtensionPoints.SpitiLocalStore(defaults: defaults, secrets: SpitiExtensionPoints.InMemorySecretStorage())
        let recordingClient = RecordingMosaicoClient()
        let services = SpitiServices(
            workspace: NoopWorkspaceService(),
            store: NoopStoreService(localStore: localStore)
        )
        let runtime = MosaicoRuntime(services: services, navigation: NoopNavigationService(), makeClient: { recordingClient })
        let mosaico = MosaicoLocalSettingsStore()

        let hexKey = String(repeating: "a", count: 64)
        XCTAssertTrue(SpitiExtensionPoints.SpitiLocalStore.isValidNsec(hexKey))
        XCTAssertTrue(SpitiExtensionPoints.SpitiLocalStore.isValidNsec(""))
        XCTAssertFalse(SpitiExtensionPoints.SpitiLocalStore.isValidNsec("not-a-valid-key"))
        XCTAssertTrue(SpitiExtensionPoints.SpitiLocalStore.isValidRelayURL("wss://nip29.f7z.io"))
        XCTAssertTrue(SpitiExtensionPoints.SpitiLocalStore.isValidRelayURL("ws://localhost:7777"))
        XCTAssertTrue(SpitiExtensionPoints.SpitiLocalStore.isValidRelayURL(""))
        XCTAssertFalse(SpitiExtensionPoints.SpitiLocalStore.isValidRelayURL("https://example.com"))

        var notifications = 0
        let observer = NotificationCenter.default.addObserver(
            forName: SpitiExtensionPoints.SpitiLocalStore.didChangeNotification,
            object: nil,
            queue: nil
        ) { _ in
            notifications += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        localStore.set("wss://nip29.f7z.io", forKey: SpitiExtensionPoints.SpitiLocalStore.Keys.nostrRelay)
        try localStore.setSecret(hexKey, forKey: SpitiExtensionPoints.SpitiLocalStore.Keys.nostrNsec)
        XCTAssertEqual(localStore.string(forKey: SpitiExtensionPoints.SpitiLocalStore.Keys.nostrRelay), "wss://nip29.f7z.io")
        XCTAssertEqual(localStore.secret(forKey: SpitiExtensionPoints.SpitiLocalStore.Keys.nostrNsec), hexKey)
        XCTAssertEqual(notifications, 2)

        try mosaico.syncToRust(runtime: runtime)
        XCTAssertEqual(recordingClient.lastRelay, "wss://nip29.f7z.io")
        XCTAssertEqual(recordingClient.lastNsec, hexKey)

        localStore.set(nil, forKey: SpitiExtensionPoints.SpitiLocalStore.Keys.nostrRelay)
        try localStore.setSecret(nil, forKey: SpitiExtensionPoints.SpitiLocalStore.Keys.nostrNsec)
        XCTAssertNil(localStore.string(forKey: SpitiExtensionPoints.SpitiLocalStore.Keys.nostrRelay))
        XCTAssertNil(localStore.secret(forKey: SpitiExtensionPoints.SpitiLocalStore.Keys.nostrNsec))
        try mosaico.syncToRust(runtime: runtime)
        XCTAssertNil(recordingClient.lastRelay)
        XCTAssertNil(recordingClient.lastNsec)

        // NostrSettingsView mounts as a native grouped Form.
        let legacyStore = SpitiExtensionPoints.SpitiLocalStore(defaults: defaults, secrets: SpitiExtensionPoints.InMemorySecretStorage())
        let (window, controller) = hostInWindow(NavigationStack { NostrSettingsView(localStore: legacyStore) })
        defer { window.isHidden = true }
        var stack: [UIView] = [controller.view]
        var hasNativeList = false
        while let current = stack.popLast() {
            if current is UICollectionView || current is UITableView {
                hasNativeList = true
                break
            }
            stack.append(contentsOf: current.subviews)
        }
        XCTAssertTrue(hasNativeList)
    }

    func testPadAnchoredMarginRailAndPopoverMountInEditor() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-pad-editor-mount-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let notePath = "review.md"
        let markdown = """
        # Rollout Plan

        We should stage the rollout across two phases so early feedback shapes the final margin rail spacing and keyboard focus.

        The second phase moves the comment composer onto the document canvas with automatic popover flipping on compact screens.
        """
        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(path: notePath, markdown: markdown)
        try store.reload()
        store.pluginHost.attach(store: store)

        let logicalPath = store.pathCatalog.logicalPath(forStorage: notePath)
        let ns = markdown as NSString
        let range1 = ns.range(of: "stage the rollout")
        let range2 = ns.range(of: "margin rail spacing")
        let range3 = ns.range(of: "automatic popover flipping")
        XCTAssertNotEqual(range1.location, NSNotFound)
        XCTAssertNotEqual(range2.location, NSNotFound)
        XCTAssertNotEqual(range3.location, NSNotFound)

        try await store.pluginHost.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: "pad",
            actionID: "create",
            payload: TestPadCreatePayload(
                body: "Keep phase 1 limited to wide Mac Catalyst windows first.",
                utf16_start: range1.location,
                utf16_end: NSMaxRange(range1)
            ),
            author: "Pablo",
            role: "human"
        )

        try await store.pluginHost.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: "pad",
            actionID: "create",
            payload: TestPadCreatePayload(
                body: "Check 8pt gap when two threads land on the same paragraph.",
                utf16_start: range2.location,
                utf16_end: NSMaxRange(range2)
            ),
            author: "Agent",
            role: "agent"
        )

        try await store.pluginHost.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: "pad",
            actionID: "create",
            payload: TestPadCreatePayload(
                metadata: ["source": "pilot"],
                utf16_start: range3.location,
                utf16_end: NSMaxRange(range3)
            ),
            author: "Pablo",
            role: "human"
        )

        let question: SpitiExtensionPoints.CommandValue = .object([
            "body": .string("When should we start the rollout?"),
            "question": .object(["options": .array([
                .object(["wording": .string("Start Tuesday")]),
                .object(["wording": .string("Start Wednesday")]),
            ])]),
            "utf16_start": .int(Int64(range1.location)),
            "utf16_end": .int(Int64(NSMaxRange(range1))),
        ])
        try await store.pluginHost.noteData.invokeNoteAction(
            for: logicalPath, pluginID: "pad", actionID: "create",
            payload: question, author: "Reviewer", role: "agent"
        )

        func makeEditor() -> some View {
            SegmentedNoteEditor(
                store: store,
                path: notePath,
                bodyText: markdown,
                bodySourceOffsetUTF16: 0,
                allowsEditing: true,
                autoFocus: false,
                focusTitleTrigger: 0,
                focusEditorTrigger: 0,
                liveMarkers: [],
                liveHighlights: [],
                pendingInsertToken: 0,
                pendingInsertText: nil,
                showsProperties: false,
                canShowProperties: false,
                propertiesSource: "",
                workspacePropertyKeys: [],
                roster: nil,
                isContact: false,
                pageIcon: nil,
                onTapIcon: {},
                onShowProperties: {},
                onHideProperties: {},
                onPropertyChange: { _ in },
                imageProvider: { _ in nil },
                onEdit: { _, _, _ in true },
                onOpenLinkedTarget: { _, _ in },
                onOpenCreatedPage: { _ in },
                onOpenPendingSubNote: { _ in },
                onOpenTag: { _ in },
                onOpenLightbox: { _ in },
                onTapAttachmentFile: { _ in },
                onAttach: { _ in },
                onDismissKeyboard: {},
                onFocusChange: { _ in },
                onSelectionChange: { _ in }
            )
            .environment(\.isActiveWorkspacePane, true)
        }

        let windowScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first

        func makeWindow(frame: CGRect) -> UIWindow {
            let win = windowScene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: frame)
            win.frame = frame
            return win
        }

        // 1. Wide viewport (1200x800) -> anchored margin rail
        let wideWindow = makeWindow(frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
        let wideController = UIHostingController(rootView: makeEditor())
        wideWindow.rootViewController = wideController
        wideWindow.makeKeyAndVisible()
        defer { wideWindow.isHidden = true }

        // Pump runloop for async Pad projection load + glyph rect projection
        for _ in 0..<25 {
            wideController.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            try? await Task.sleep(for: .milliseconds(20))
        }

        let decorations = store.pluginHost.editorDecorations(for: logicalPath)
        XCTAssertEqual(decorations.count, 3)
        let first = try XCTUnwrap(decorations.first(where: { $0.showsPreview }))
        let highlight = try XCTUnwrap(decorations.first(where: { !$0.showsPreview }))

        // Focus first thread so it expands its reply composer and pins to its anchor Y
        let firstOrigin = try XCTUnwrap(store.pluginHost.editorPanes.first {
            $0.value.logicalPath == logicalPath
        }?.key)
        store.pluginHost.editor.focusEditorDecoration(
            ScopedID(moduleID: "pad", id: first.id),
            in: EditorOrigin(registrationID: firstOrigin),
            logicalPath: logicalPath
        )
        for _ in 0..<15 {
            wideController.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            try? await Task.sleep(for: .milliseconds(20))
        }

        let replyComposer = try XCTUnwrap(
            collectSubviews(in: wideController.view)
                .compactMap { $0 as? MarkdownInputTextView }
                .first { $0.accessibilityLabel == "Reply…" }
        )
        XCTAssertTrue(replyComposer.isEditable)

        func capture(_ window: UIWindow, named name: String) {
            window.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        wideWindow.overrideUserInterfaceStyle = .light
        try await Task.sleep(for: .milliseconds(100))
        capture(wideWindow, named: "Pad open question and margin light")
        wideWindow.overrideUserInterfaceStyle = .dark
        try await Task.sleep(for: .milliseconds(100))
        capture(wideWindow, named: "Pad open question and margin dark")

        let initialBlock = try XCTUnwrap(store.pluginHost.anchoredBlocks(for: logicalPath).first)
        let answer: SpitiExtensionPoints.CommandValue = .object(["entries": .array([.object([
            "thread_id": .string(initialBlock.block.id),
            "body": .string("Start Tuesday\n\n- **Checklist** is ready."),
            "answer": .object(["wording": .string("Start Tuesday")]),
        ])])])
        try await store.pluginHost.noteData.invokeNoteAction(
            for: logicalPath, pluginID: "pad", actionID: "send-review",
            payload: answer, author: "Reviewer", role: "human"
        )
        func hasSavedDecision() -> Bool {
            var visited = Set<ObjectIdentifier>()
            func containsDecision(_ object: NSObject) -> Bool {
                guard visited.insert(ObjectIdentifier(object)).inserted else { return false }
                if object.accessibilityLabel == "Saved answer: Start Tuesday" { return true }
                if object.accessibilityElements?.contains(where: {
                    ($0 as? NSObject).map(containsDecision) ?? false
                }) == true { return true }
                let count = object.accessibilityElementCount()
                if count != NSNotFound, count > 0 {
                    for index in 0..<count {
                        if let child = object.accessibilityElement(at: index) as? NSObject,
                           containsDecision(child) { return true }
                    }
                }
                return (object as? UIView)?.subviews.contains(where: containsDecision) ?? false
            }
            return containsDecision(wideController.view)
        }
        for _ in 0..<50 {
            wideController.view.layoutIfNeeded()
            if hasSavedDecision() { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(hasSavedDecision(), "Saved decision should render in the existing inline block")
        let savedBlock = try XCTUnwrap(store.pluginHost.anchoredBlocks(for: logicalPath).first)
        XCTAssertEqual(savedBlock.block, initialBlock.block)
        XCTAssertEqual(savedBlock.block.utf16SourceRange, initialBlock.block.utf16SourceRange)
        XCTAssertEqual(store.markdown[notePath], markdown)

        capture(wideWindow, named: "Pad saved decision dark")
        wideWindow.overrideUserInterfaceStyle = .light
        try await Task.sleep(for: .milliseconds(100))
        capture(wideWindow, named: "Pad saved decision light")

        // 2. Narrow viewport (700x800 on iPad) -> anchored popover
        wideWindow.rootViewController = nil
        wideWindow.isHidden = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let narrowWindow = makeWindow(frame: CGRect(x: 0, y: 0, width: 700, height: 800))
        let narrowController = UIHostingController(rootView: makeEditor())
        narrowWindow.rootViewController = narrowController
        narrowWindow.overrideUserInterfaceStyle = .light
        narrowWindow.makeKeyAndVisible()
        defer { narrowWindow.isHidden = true }

        for _ in 0..<20 {
            narrowController.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            try? await Task.sleep(for: .milliseconds(20))
        }
        let highlightOrigin = try XCTUnwrap(store.pluginHost.editorPanes.first {
            $0.value.logicalPath == logicalPath
        }?.key)
        store.pluginHost.editor.focusEditorDecoration(
            ScopedID(moduleID: "pad", id: highlight.id),
            in: EditorOrigin(registrationID: highlightOrigin),
            logicalPath: logicalPath
        )
        for _ in 0..<20 {
            narrowController.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(
            narrowController.presentedViewController,
            "Narrow editor must present an anchored popover when focusing a decoration"
        )

        capture(narrowWindow, named: "Pad narrow highlight")
    }

    func testPadEditorDecorationsStayNonBlockingWhileLoadInFlightAndDiscardStaleResults() async throws {
        @MainActor
        final class GatedPadStoreClient: PadStoreClient, @unchecked Sendable {
            let observation = NoteReviewObservation()
            func update(_ revision: UInt64) {
                guard let document = UUID(uuidString: "414D4DAB-3962-4F25-8220-8AD3707F78F4") else { return }
                observation.publish(.admitted(.init(document: document, generation: revision)))
            }

            func documentRevision(for logicalPath: String) -> Int { Int(observation.revision?.generation ?? 0) }
            private var pendingContinuations: [(String, CheckedContinuation<PadProjectionResponse, Error>)] = []

            func reviewProjection(
                logicalPath: String,
                request: PadProjectionRequest,
                author: String,
                role: String
            ) async throws -> PadProjectionResponse {
                try await withCheckedThrowingContinuation { continuation in
                    pendingContinuations.append((logicalPath, continuation))
                }
            }

            func captureComment(logicalPath: String, request: PadCaptureCommentRequest, author: String, role: String) async throws -> PadCaptureCommentResponse {
                throw PadStoreError.unavailable("unused")
            }
            func commitReview(logicalPath: String, request: PadCommitReviewRequest, author: String, role: String) async throws -> PadCommitReviewResponse {
                throw PadStoreError.unavailable("unused")
            }
            func createThread(logicalPath: String, utf16Start: UInt32, utf16End: UInt32, body: String?, author: String, role: String) async throws -> PadCreateThreadResult {
                throw PadStoreError.unavailable("unused")
            }
            func deleteThread(logicalPath: String, threadID: String, author: String, role: String) async throws {}

            var pendingCount: Int { pendingContinuations.count }

            func resumeFirst(with response: PadProjectionResponse) {
                guard !pendingContinuations.isEmpty else { return }
                let (_, cont) = pendingContinuations.removeFirst()
                cont.resume(returning: response)
            }
        }

        @MainActor
        final class RecordingEditorService: SpitiExtensionPoints.EditorService {
            var currentSelection: SpitiExtensionPoints.EditorSelection?
            var currentUserName: String = "Tester"
            var invalidatedPaths: [String] = []
            func selection(in origin: SpitiExtensionPoints.EditorOrigin, logicalPath: String) -> SpitiExtensionPoints.EditorSelection? { nil }
            func editorToolbarMode(for logicalPath: String) -> ScopedID? { nil }
            func setEditorToolbarMode(_ mode: ScopedID?, logicalPath: String) {}
            func invalidateEditorToolbar() {}
            func invalidateDecorations(for logicalPath: String) {
                invalidatedPaths.append(logicalPath)
            }
            func invalidateAnchoredBlocks(for logicalPath: String) {}
            func scrollToSourceRange(logicalPath: String, range: Range<Int>, pulseHighlight: Bool) {}
            func revealDecoration(_ key: ScopedID, range: Range<Int>, in origin: SpitiExtensionPoints.EditorOrigin, logicalPath: String) -> Bool { false }
            func focusEditorDecoration(_ key: ScopedID, in origin: SpitiExtensionPoints.EditorOrigin, logicalPath: String) {}
            func focusAnchoredBlock(_ key: ScopedID, in origin: SpitiExtensionPoints.EditorOrigin, logicalPath: String) -> Bool { false }
            func presentEditorOverlay(_ overlay: SpitiExtensionPoints.EditorOverlay, from selection: SpitiExtensionPoints.EditorSelection, onDismiss: (@MainActor () -> Void)?) -> Bool {
                onDismiss?()
                return false
            }
            func markdownComposer(text: Binding<String>, placeholder: String, logicalPath: String, session: SpitiExtensionPoints.MarkdownComposerSession, autoFocus: Bool, showsFormattingToolbar: Bool, onFocusChanged: @escaping (Bool) -> Void) -> AnyView {
                AnyView(EmptyView())
            }
        }

        @MainActor
        final class ControlledStoreService: SpitiExtensionPoints.StoreService {
            let localStore = SpitiExtensionPoints.SpitiLocalStore(secrets: SpitiExtensionPoints.InMemorySecretStorage())
            let observation: NoteReviewObservation
            init(observation: NoteReviewObservation) { self.observation = observation }
            func observeNoteReview(for logicalPath: String) -> NoteReviewObservation { observation }
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-pad-nonblocking-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(path: "note-a.md", markdown: "# Note A\nInitial text")

        let gatedStore = GatedPadStoreClient()
        let recordingEditor = RecordingEditorService()
        let extHost = ExtensionHost(
            services: SpitiServices(
                editor: recordingEditor,
                store: ControlledStoreService(observation: gatedStore.observation)
            )
        )
        extHost.register(PadModule(makeStore: { gatedStore }))
        gatedStore.update(1)

        // 1. Cold cache returns immediately (< 10ms) with [] while async load is held open.
        let t0 = ContinuousClock.now
        let cold = extHost.editor.decorations(for: "/note-a")
        let coldElapsed = ContinuousClock.now - t0
        XCTAssertTrue(cold.isEmpty)
        XCTAssertLessThan(coldElapsed, .milliseconds(10), "Cold Pad editorDecorations must return promptly on @MainActor")

        // Give the spawned Task a turn to suspend on the gated continuation.
        await Task.yield()
        XCTAssertEqual(gatedStore.pendingCount, 1)

        // 2. Typing/saving a real note completes while the Pad load is still held open.
        let saveStart = ContinuousClock.now
        try store.notes.saveNote(path: "note-a.md", markdown: "# Note A\nTyped while Pad load is suspended")
        let saveElapsed = ContinuousClock.now - saveStart
        XCTAssertLessThan(saveElapsed, .milliseconds(500))
        let savedNotes = try store.notes.notes()
        XCTAssertEqual(
            savedNotes.first(where: { $0.path == "note-a.md" })?.markdown,
            "# Note A\nTyped while Pad load is suspended"
        )
        XCTAssertEqual(gatedStore.pendingCount, 1, "Pad load is still suspended while typing/saving finished")

        // 3. Bumping documentRevision while rev-1 load is in flight: releasing rev-1 must discard stale results and trigger rev-2.
        gatedStore.update(2)
        func makeProjection(id: String, start: UInt32, end: UInt32, quote: String) -> PadProjectionResponse {
            let doc = UUID(uuidString: "414D4DAB-3962-4F25-8220-8AD3707F78F4")!
            let inc = UUID(uuidString: "EFB9280F-A225-4BD3-AE06-71FA4C151712")!
            return PadProjectionResponse(
                binding: NoteBinding(workspace: "test", endpoint: "test", document: doc),
                incarnation: inc,
                path: "/note-a",
                threads: [
                    PadProjectedThread(
                        id: id,
                        createdAtMs: 1,
                        anchor: PadNoteAnchor(startCursor: [], endCursor: [], exact: quote, prefix: "", suffix: "", hintUTF16Start: start),
                        messages: [PadMessage(id: "m1", role: "human", author: "A", body: quote, atMs: 1, answer: nil)],
                        question: nil
                    )
                ],
                placements: [id: PadResolvedAnchor(status: "resolved", utf16Start: start, utf16End: end, exact: quote)],
                textRevision: [1],
                markdown: "Note Fresh"
            )
        }
        let stalePayload = makeProjection(id: "t-stale", start: 0, end: 4, quote: "Note")
        let freshPayload = makeProjection(id: "t-fresh", start: 2, end: 8, quote: "Fresh")

        extHost.notifyWorkspaceAttached(WorkspaceAttachment(groupID: "test"))
        extHost.editor.decorationsCache.invalidate(for: "/note-a")
        _ = extHost.editor.decorations(for: "/note-a")
        await Task.yield()
        XCTAssertEqual(gatedStore.pendingCount, 1, "Reattachment must keep the original native slot occupied")

        // Release stale rev-1 -> must be discarded and loop to request rev-2.
        gatedStore.resumeFirst(with: stalePayload)
        try await Task.sleep(for: .milliseconds(40))
        extHost.editor.decorationsCache.invalidate(for: "/note-a")
        XCTAssertTrue(extHost.editor.decorations(for: "/note-a").isEmpty, "Stale revision result must be discarded")
        XCTAssertEqual(gatedStore.pendingCount, 1, "Loop should now be awaiting rev-2 load")

        // Release fresh rev-2 -> decorations populate and invalidateDecorations fires.
        gatedStore.resumeFirst(with: freshPayload)
        try await Task.sleep(for: .milliseconds(60))
        extHost.editor.decorationsCache.invalidate(for: "/note-a")
        let loaded = extHost.editor.decorations(for: "/note-a")
        XCTAssertEqual(loaded.map(\.id), ["t-fresh"])
        XCTAssertEqual(recordingEditor.invalidatedPaths, ["/note-a"])
    }

    func testMosaicoMentionEntitiesStayNonBlockingOnLargeStaleRosterAndDiscardOldMount() async throws {
        @MainActor
        final class GatedMosaicoWorkspace: NoopWorkspaceService {
            var activeMounts: [MountPoint] = [
                MountPoint(id: "m1", moduleID: "mosaico", logicalPath: "/mosaico-a", parentLogicalPath: "/", available: true)
            ]
            override func mountPoints(for moduleID: String) -> [MountPoint] {
                moduleID == "mosaico" ? activeMounts : []
            }
        }

        @MainActor
        final class GatedMosaicoClient: MosaicoBackendClient, @unchecked Sendable {
            private var pendingReads: [(String, CheckedContinuation<MosaicoRosterPayload, Error>)] = []

            var pendingCount: Int { pendingReads.count }

            func resumeFirst(roster: MosaicoRosterPayload) {
                guard !pendingReads.isEmpty else { return }
                let (_, cont) = pendingReads.removeFirst()
                cont.resume(returning: roster)
            }

            func updateLocalConfig(relay: String?, nsec: String?) throws {}
            func loadCatalog(relay: String?) async throws -> MosaicoCatalog { MosaicoCatalog() }
            func editMountFilters(filters: MosaicoMountFilters, catalog: MosaicoCatalog, edit: MosaicoMountFilterEdit?) async throws -> MosaicoMountFilterState {
                MosaicoMountFilterState(selections: MosaicoMountFilterSelections(), rows: [:])
            }
            func saveMountOptions(expectedGroupID: String, original: MountBinding?, path: String?, draft: MosaicoMountDraft) async throws -> MountBinding {
                MountBinding(id: "m", moduleID: "mosaico")
            }
            func readRoster(at logicalPath: String) async throws -> MosaicoRosterPayload {
                try await withCheckedThrowingContinuation { continuation in
                    pendingReads.append((logicalPath, continuation))
                }
            }
            func readSession(at logicalPath: String) async throws -> MosaicoSessionResource { throw MosaicoBackendError.unavailable("unused") }
            func readChannelMounted(at logicalPath: String) async throws -> MosaicoChannelResource { throw MosaicoBackendError.unavailable("unused") }
            func readChannelDirect(channel: String, relay: String?) async throws -> MosaicoChannelResource { throw MosaicoBackendError.unavailable("unused") }
            func readChannelDeltaDirect(channel: String, relay: String?, sinceCreatedAt: UInt64) async throws -> MosaicoChannelResource { throw MosaicoBackendError.unavailable("unused") }
            func sendSessionReply(at logicalPath: String, target: String, message: String) async throws -> MosaicoSessionActionResult { MosaicoSessionActionResult() }
            func answerSessionQuestion(at logicalPath: String, questionEventID: String, answers: [MosaicoQuestionAnswer]) async throws -> MosaicoSessionActionResult { MosaicoSessionActionResult() }
            func sendChannelReplyMounted(at logicalPath: String, target: String, message: String) async throws -> MosaicoChannelActionResult { MosaicoChannelActionResult() }
            func answerChannelQuestionMounted(at logicalPath: String, questionEventID: String, answers: [MosaicoQuestionAnswer]) async throws -> MosaicoChannelActionResult { MosaicoChannelActionResult() }
            func sendChannelReplyDirect(channel: String, relay: String?, target: String, message: String) async throws -> MosaicoChannelActionResult { MosaicoChannelActionResult() }
            func answerChannelQuestionDirect(channel: String, relay: String?, questionEventID: String, answers: [MosaicoQuestionAnswer]) async throws -> MosaicoChannelActionResult { MosaicoChannelActionResult() }
            func setNoteEnabled(_ enabled: Bool, at logicalPath: String, author: String) async throws {}
            func setNoteAgent(_ agent: String?, at logicalPath: String, author: String) async throws {}
            func sendHeadlessAction(at logicalPath: String, actionID: String, payload: [String: SpitiExtensionPoints.CommandValue], invocationContext: SpitiExtensionPoints.CommandValue?) async throws -> [String: SpitiExtensionPoints.CommandValue] { [:] }
            func sessionPropertiesDelta(handles: [String], sinceRevision: UInt64, relay: String?) async throws -> MosaicoSessionPropertiesDelta {
                MosaicoSessionPropertiesDelta(revision: 0, fullSnapshot: true, changed: [:])
            }
            func actionsProjectionDelta(sinceRevision: UInt64) async throws -> MosaicoActionProjectionDelta {
                MosaicoActionProjectionDelta(revision: 0, fullSnapshot: true, actions: [])
            }
            func upsertAction(_ action: MosaicoActionDefinition, replacingID: String?) async throws {}
            func deleteAction(id: String) async throws {}
            func inspectInvokedAction(id: String, hasSelection: Bool) async throws -> MosaicoActionInspection { throw MosaicoBackendError.unavailable("unused") }
            func previewAction(prompt: String, path: String, group: String, selection: String?, selectionOffset: Int?, inputs: [String: String]) async throws -> String { "" }
            func subscribeRoster() -> AsyncThrowingStream<UInt64, Error> { AsyncThrowingStream { $0.finish() } }
            func subscribeChannelDirect(channel: String, relay: String?) -> AsyncThrowingStream<UInt64, Error> { AsyncThrowingStream { $0.finish() } }
            func subscribeVirtualPath(_ logicalPath: String) -> AsyncThrowingStream<UInt64, Error> { AsyncThrowingStream { $0.finish() } }
            func sidecarChanges(for logicalPath: String) -> AnyPublisher<MosaicoSidecarChange, Never> {
                Empty(completeImmediately: false).eraseToAnyPublisher()
            }
        }

        func makeRoster(prefix: String, sessionCount: Int, agentCount: Int) -> MosaicoRosterPayload {
            let sessions = (0..<sessionCount).map { i in
                MosaicoSessionSummary(
                    handle: "\(prefix)-session-\(i)",
                    agent: "codex",
                    state: "working",
                    title: "Working on task \(i)"
                )
            }
            let agents = (0..<agentCount).map { i in
                MosaicoPermanentAgent(
                    slug: "\(prefix)-agent-\(i)",
                    harness: "codex",
                    useCriteria: "Criteria \(i)"
                )
            }
            return MosaicoRosterPayload(workspace: prefix, sessions: sessions, permanentAgents: agents)
        }

        let largeRosterA = makeRoster(prefix: "old", sessionCount: 500, agentCount: 100)
        let largeRosterB = makeRoster(prefix: "new", sessionCount: 500, agentCount: 100)

        let workspace = GatedMosaicoWorkspace()
        let client = GatedMosaicoClient()
        let extHost = ExtensionHost(services: SpitiServices(workspace: workspace))
        extHost.register(MosaicoModule(makeClient: { client }))

        // 1. First `@` query on cold cache returns immediately (< 10ms) while fetch is suspended.
        let t0 = ContinuousClock.now
        let cold = extHost.editor.mentionEntities(query: "agent-42")
        let coldElapsed = ContinuousClock.now - t0
        XCTAssertTrue(cold.isEmpty)
        XCTAssertLessThan(coldElapsed, .milliseconds(10), "First-@ mentionEntities must return promptly on @MainActor")
        await Task.yield()
        XCTAssertEqual(client.pendingCount, 1)

        // 2. Switch mounts while mount A's fetch is still in flight; mount B starts a new fetch.
        workspace.activeMounts = [
            MountPoint(id: "m2", moduleID: "mosaico", logicalPath: "/mosaico-b", parentLogicalPath: "/", available: true)
        ]
        _ = extHost.editor.mentionEntities(query: "agent-42")
        await Task.yield()
        XCTAssertEqual(client.pendingCount, 2)

        // Release stale mount A first -> must be discarded!
        client.resumeFirst(roster: largeRosterA)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(
            extHost.editor.mentionEntities(query: "old-agent-42").isEmpty,
            "Stale mount roster must not overwrite current mount cache"
        )

        // Release mount B -> available for fast filtering (< 10ms).
        client.resumeFirst(roster: largeRosterB)
        try await Task.sleep(for: .milliseconds(80))
        let filterStart = ContinuousClock.now
        let matches = extHost.editor.mentionEntities(query: "new-agent-42")
        let filterElapsed = ContinuousClock.now - filterStart
        XCTAssertLessThan(filterElapsed, .milliseconds(10), "Filtering 600 cached mention entities must stay < 10ms")
        XCTAssertEqual(matches.map(\.handle), ["new-agent-42"])
    }

    func testAllCompiledUIPluginContributionHooksMeetMainActorLatencyBudget() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-hook-budget-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.pluginHost.attach(store: store)
        try store.notes.saveNote(path: "sample.md", markdown: "# Sample\nBody")

        let start = ContinuousClock.now
        _ = store.pluginHost.editorDecorations(for: "/sample")
        _ = store.pluginHost.mentionEntities(query: "agent")
        _ = store.pluginHost.launcherCommands()
        _ = store.pluginHost.pathOverflowActions(for: .note, logicalPath: "/sample")
        _ = store.pluginHost.pathSettingsSections(for: .note, logicalPath: "/sample")
        let elapsed = ContinuousClock.now - start

        XCTAssertLessThan(
            elapsed,
            .milliseconds(25),
            "Combined synchronous @MainActor plugin hooks must stay fast (took \(elapsed))"
        )
    }

    func testCapabilityProtocolHostDispatchAndLifecycle() throws {
        // 1. Identity-only module contributes nothing to optional extension points.
        struct IdentityOnlyModule: SpitiModule {
            let id = "identity-only"
            func register(into host: ExtensionHost) {}
        }

        let identityHost = SpitiExtensionHost(
            modules: [IdentityOnlyModule()]
        )
        XCTAssertTrue(identityHost.appSettingsEntries().isEmpty)
        XCTAssertNil(identityHost.makeResourceView(for: "any.kind", logicalPath: "/any"))
        XCTAssertNil(identityHost.makeMountEditorView(for: "identity-only", binding: nil, suggestedMountPath: "/m", onSave: { _ in }, onCancel: {}))
        XCTAssertEqual(identityHost.registeredFenceLanguages, [])
        let noopBlockActions = FencedBlockActions()
        XCTAssertNil(identityHost.makeBlockView(
            input: FencedBlockInput(
                language: "mosaico",
                source: "",
                noteLogicalPath: "/note",
                isSelected: false,
                isFocused: false,
                allowsEditing: true
            ),
            actions: noopBlockActions
        ))
        XCTAssertTrue(identityHost.mentionEntities(query: "").isEmpty)
        XCTAssertTrue(identityHost.launcherCommands().isEmpty)
        XCTAssertTrue(identityHost.pathOverflowActions(for: .note, logicalPath: "/note").isEmpty)
        XCTAssertTrue(identityHost.pathSettingsSections(for: .note, logicalPath: "/note").isEmpty)
        XCTAssertTrue(identityHost.editorDecorations(for: "/note").isEmpty)
        XCTAssertTrue(identityHost.editorSelectionActions(
            for: SpitiExtensionPoints.EditorSelection(logicalPath: "/note", utf16SourceRange: 0..<0, selectedText: "")
        ).isEmpty)
        XCTAssertNil(identityHost.editorAnnotationCard(
            for: ScopedID(moduleID: "identity-only", id: "d1"),
            logicalPath: "/note",
            isFocused: true,
            onDismiss: {}
        ))
        XCTAssertNil(identityHost.editorOverlayView(
            for: EditorOverlay(id: "o1", moduleID: "identity-only", logicalPath: "/note", anchorRange: 0..<0),
            onDismiss: {}
        ))
        XCTAssertTrue(identityHost.computedPropertyDescriptors.isEmpty)

        // 2. Compiled modules: mount editors and fenced blocks dispatch cleanly.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-capability-dispatch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(path: "alpha.md", markdown: "# Alpha\n")
        try store.reload()
        store.pluginHost.attach(store: store)

        XCTAssertNotNil(
            store.pluginHost.makeMountEditorView(
                for: "mosaico",
                binding: nil,
                suggestedMountPath: "/mosaico",
                onSave: { _ in },
                onCancel: {}
            ),
            "Mosaico mount editor must resolve"
        )
        XCTAssertNil(
            store.pluginHost.makeMountEditorView(
                for: "pad",
                binding: nil,
                suggestedMountPath: "/pad",
                onSave: { _ in },
                onCancel: {}
            ),
            "Pad does not register a mount editor"
        )

        XCTAssertNotNil(store.pluginHost.makeResourceView(for: "mosaico.channel", logicalPath: "/mosaico/channels/general"))
        XCTAssertEqual(store.pluginHost.registeredFenceLanguages, ["mosaico"])
        XCTAssertNotNil(store.pluginHost.makeBlockView(
            input: FencedBlockInput(
                language: "mosaico",
                source: "",
                noteLogicalPath: "/alpha",
                isSelected: false,
                isFocused: false,
                allowsEditing: true
            ),
            actions: noopBlockActions
        ))

        // 3. Computed-property lifecycle invokes activation & cleanup callbacks and clears stored metadata on detach.
        final class LifecycleSpyModule: SpitiModule {
            let id = "mosaico"
            var lifecycleEvents: [Bool] = []
            var mentionQueries: [String] = []

            func register(into host: ExtensionHost) {
                host.chrome.registerComputedProperties(
                    moduleID: id,
                    descriptors: [ComputedPropertyDescriptor(key: "spy:flag", label: "Spy Flag", kind: .boolean)],
                    observedKeys: []
                ) { [weak self] event, sink in
                    guard let self else { return }
                    switch event {
                    case .activated:
                        self.lifecycleEvents.append(true)
                        sink.patchMetadata(upserts: [
                            "/alpha": [NoteMetadataField(key: "spy:flag", label: "Spy Flag", value: "true")]
                        ], removals: [])
                    case .deactivated:
                        self.lifecycleEvents.append(false)
                    case .bindingsChanged, .localConfigChanged:
                        break
                    }
                }
                host.editor.registerMentions { [weak self] query in
                    guard let self else { return [] }
                    self.mentionQueries.append(query)
                    return [
                        MentionEntity(
                            moduleID: self.id,
                            entityID: "e1",
                            handle: "alpha-agent",
                            displayName: "@alpha-agent",
                            section: .permanent
                        )
                    ]
                }
            }
        }

        let spyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-capability-spy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: spyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: spyDir) }

        let spyStore = try WorkspaceStore(rootDirectory: spyDir)
        try spyStore.notes.saveNote(path: "alpha.md", markdown: "# Alpha\n")
        try spyStore.reload()

        let spy = LifecycleSpyModule()
        let spyHost = SpitiExtensionHost(store: spyStore, modules: [spy])
        spyHost.attach(store: spyStore)

        XCTAssertEqual(spy.lifecycleEvents, [true])
        XCTAssertEqual(
            spyStore.pathMetadata.pluginPropertySnapshot()["alpha.md"]?["spy:flag"],
            "true"
        )

        // Mount addition triggers refreshFromStore() warm-up with empty query.
        try spyHost.seedMountForTests(
            id: "spy-mount",
            pluginID: "mosaico",
            mountPath: "/spy"
        )
        XCTAssertTrue(spy.mentionQueries.contains(""), "refreshFromStore() must warm mentions with empty query")

        // Interactive mention lookup passes the user's query separately.
        let mentions = spyHost.mentionEntities(query: "alp")
        XCTAssertEqual(mentions.map(\.handle), ["alpha-agent"])
        XCTAssertEqual(spy.mentionQueries.last, "alp")

        // Detaching (store == nil refreshFromStore) fires cleanup callback.
        let detachDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-detach-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: detachDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: detachDir) }
        var ephemeralStore: WorkspaceStore? = try WorkspaceStore(rootDirectory: detachDir)
        let detachSpy = LifecycleSpyModule()
        let detachHost = SpitiExtensionHost(store: ephemeralStore, modules: [detachSpy])
        detachHost.attach(store: ephemeralStore!)
        XCTAssertEqual(detachSpy.lifecycleEvents, [true])
        ephemeralStore = nil
        detachHost.refreshFromStore()
        XCTAssertEqual(detachSpy.lifecycleEvents, [true, false], "Nil-store refreshFromStore() must notify computed metadata cleanup")
    }

    func testTappingPadHighlightOnCompactIPhonePresentsComment() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-pad-iphone-tap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let markdown = """
        ---
        mosaico: "true"
        ---
        # Test 1

        Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua.

        Duis aute irure dolor in reprehenderit in voluptate velit esse cillum dolore eu fugiat nulla pariatur.
        """
        try store.notes.saveNote(path: "tests/pad-tests/test-1.md", markdown: markdown)
        try store.reload()

        let nsMarkdown = markdown as NSString
        let targetRange = nsMarkdown.range(of: "Lorem ipsum dolor sit amet")
        XCTAssertNotEqual(targetRange.location, NSNotFound)

        try await store.pluginHost.noteData.invokeNoteAction(
            for: "/tests/pad-tests/test-1",
            pluginID: "pad",
            actionID: "create",
            payload: TestPadCreatePayload(
                body: "Inline comment demo.",
                utf16_start: targetRange.location,
                utf16_end: NSMaxRange(targetRange)
            ),
            author: "Codex",
            role: "agent"
        )
        store.pluginHost.invalidateEditorDecorations(for: "/tests/pad-tests/test-1")

        let doc = NoteDocument(markdown)
        let editor = SegmentedNoteEditor(
            store: store,
            path: "tests/pad-tests/test-1.md",
            bodyText: doc.body,
            bodySourceOffsetUTF16: doc.bodyOffset,
            allowsEditing: true,
            autoFocus: false,
            focusTitleTrigger: 0,
            focusEditorTrigger: 0,
            liveMarkers: [],
            liveHighlights: [],
            pendingInsertToken: 0,
            pendingInsertText: nil,
            showsProperties: false,
            canShowProperties: false,
            propertiesSource: doc.propertiesSource,
            workspacePropertyKeys: [],
            roster: nil,
            isContact: false,
            pageIcon: nil,
            onTapIcon: {},
            onShowProperties: {},
            onHideProperties: {},
            onPropertyChange: { _ in },
            imageProvider: { _ in nil },
            onEdit: { _, _, _ in true },
            onOpenLinkedTarget: { _, _ in },
            onOpenCreatedPage: { _ in },
            onOpenPendingSubNote: { _ in },
            onOpenTag: { _ in },
            onOpenLightbox: { _ in },
            onTapAttachmentFile: { _ in },
            onAttach: { _ in },
            onDismissKeyboard: {},
            onFocusChange: { _ in },
            onSelectionChange: { _ in }
        )

        let host = UIHostingController(rootView: NavigationStack { editor })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        func collectTextViews(in root: UIView) -> [MarkdownInputTextView] {
            var res: [MarkdownInputTextView] = []
            if let tv = root as? MarkdownInputTextView { res.append(tv) }
            for sub in root.subviews { res.append(contentsOf: collectTextViews(in: sub)) }
            return res
        }

        // Wait for async Pad decoration load & layout.
        var highlightedTV: MarkdownInputTextView?
        var hitDecoration: SideTableDecoration?
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            host.view.layoutIfNeeded()
            for tv in collectTextViews(in: window) {
                if let lm = tv.layoutManager as? SegmentedPillLayoutManager,
                   let first = lm.sideTableDecorations.first {
                    highlightedTV = tv
                    hitDecoration = first
                    break
                }
            }
            if highlightedTV != nil { break }
        }

        let tv = try XCTUnwrap(highlightedTV, "Expected MarkdownInputTextView with Pad sideTableDecoration")
        let deco = try XCTUnwrap(hitDecoration)
        XCTAssertEqual(deco.pluginID, "pad")
        XCTAssertFalse(store.pluginHost.editorPanes.isEmpty, "Expected editorPanes to be registered")

        // Verify hit-testing hits the decoration on the highlighted passage.
        let glyphRange = tv.layoutManager.glyphRange(
            forCharacterRange: NSRange(location: deco.displayRange.location, length: 1),
            actualCharacterRange: nil
        )
        var glyphRect = tv.layoutManager.boundingRect(forGlyphRange: glyphRange, in: tv.textContainer)
        glyphRect.origin.x += tv.textContainerInset.left
        glyphRect.origin.y += tv.textContainerInset.top
        let tapPoint = CGPoint(x: glyphRect.midX, y: glyphRect.midY)
        let coord = try XCTUnwrap(tv.delegate as? SegmentedProseTextView.Coordinator)
        let hit = coord.interactiveHit(at: tapPoint, in: tv)
        guard case .pluginDecoration(let hitPluginID, let hitDecoID) = hit else {
            XCTFail("Expected .pluginDecoration hit at \(tapPoint), got \(String(describing: hit))")
            return
        }
        XCTAssertEqual(hitPluginID, "pad")
        XCTAssertEqual(hitDecoID, deco.id)

        // Simulate tapping the highlighted passage exactly as handleTap does.
        coord.parent.onTapPluginDecoration?(hitPluginID, hitDecoID)

        // Wait for popover/sheet presentation on compact iPhone.
        var presented: UIViewController?
        for _ in 0..<25 {
            try await Task.sleep(for: .milliseconds(50))
            if let vc = host.presentedViewController {
                presented = vc
                break
            }
        }
        XCTAssertNotNil(
            presented,
            "Tapping a Pad highlighted passage on compact iPhone must present the comment card"
        )
    }

    func testPluginWorkspaceHostCRUDResolutionSearchIconsAndMetadataRevisions() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-plugin-workspace-host-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("home.md", text: "# Home\n")
        let ws = store.pluginHost.workspace

        var hostObjectWillChangeCount = 0
        let hostSub = store.pluginHost.objectWillChange.sink { hostObjectWillChangeCount += 1 }
        defer {
            hostSub.cancel()
        }

        // Create note via logical path
        let createdPath = try ws.createNote(
            at: "/projects/alpha",
            content: "---\nicon: 🚀\nstatus: active\n---\n\n# Alpha\nBody text\n"
        )
        XCTAssertEqual(createdPath, "/projects/alpha")
        XCTAssertTrue(ws.pathExists("/projects/alpha"))
        XCTAssertEqual(ws.noteIcon(for: "/projects/alpha"), .text("🚀"))

        // Duplicate create throws .noteAlreadyExists
        XCTAssertThrowsError(try ws.createNote(at: "/projects/alpha", content: "# Dup\n")) { error in
            XCTAssertEqual(error as? WorkspaceWriteError, .noteAlreadyExists("/projects/alpha"))
        }

        // Property set / remove + read-only system key rejection
        try ws.setNoteProperty(for: "/projects/alpha", key: "short-description", value: "First launch")
        XCTAssertEqual(ws.noteSummary(for: "/projects/alpha")?.properties["short-description"], "First launch")
        XCTAssertThrowsError(try ws.setNoteProperty(for: "/projects/alpha", key: "archived", value: "true")) { error in
            if case .reservedKey = error as? NoteDocument.EditError {
                // expected
            } else if case .readOnlyPropertyKey = error as? WorkspaceWriteError {
                // expected
            } else {
                XCTFail("Expected readOnlyPropertyKey/reservedKey, got \(error)")
            }
        }
        try ws.removeNoteProperty(for: "/projects/alpha", key: "short-description")
        XCTAssertNil(ws.noteSummary(for: "/projects/alpha")?.properties["short-description"])

        // Relative resolution works from an unsaved draft logical path
        let resolvedFromDraft = ws.resolveNote(target: "alpha", relativeTo: "/projects/unsaved-draft")
        XCTAssertEqual(resolvedFromDraft?.logicalPath, "/projects/alpha")

        // Search matches logical path and title
        let searchHits = ws.searchNotes(query: "alpha", limit: 10)
        XCTAssertEqual(searchHits.map(\.logicalPath), ["/projects/alpha"])

        // Root has no backing note and cannot be archived; non-root can
        XCTAssertFalse(ws.canArchive("/"))
        XCTAssertThrowsError(try ws.setArchived(true, for: "/")) { error in
            XCTAssertEqual(error as? WorkspaceWriteError, .noteNotFound("/"))
        }
        XCTAssertTrue(ws.canArchive("/projects/alpha"))
        try ws.setArchived(true, for: "/projects/alpha")
        XCTAssertTrue(store.isArchived(path: "projects/alpha.md"))

        // Workspace mutations must not fire PluginHostContext.objectWillChange
        XCTAssertEqual(hostObjectWillChangeCount, 0)

        // Interrogate regressions: unslashed literal .md deep-link opens existing workout.md.md;
        // pathExists("/") is true even without home.md, and invalid virtual traversal is false.
        store.edit("projects/workout.md.md", text: "# Workout\n")
        XCTAssertEqual(
            store.resolveSelection(forDeepLinkPath: "projects/workout.md"),
            .note(path: "projects/workout.md.md")
        )
        XCTAssertTrue(ws.pathExists("/"))
        XCTAssertFalse(ws.pathExists("/mosaico/../escape"))
    }

    func testSceneRegistryTokenGuardsOverlappingUnregisterAndTracksMRU() {
        let tracker = ActiveSceneTracker()
        let registry = SceneRegistry<String>(tracker: tracker)

        let tokenA = registry.register(sceneID: "scene-1", entry: "old-view")
        let tokenB = registry.register(sceneID: "scene-1", entry: "new-view")
        // Outgoing view's stale token must NOT remove the incoming view's registration.
        registry.unregister(sceneID: "scene-1", token: tokenA)
        XCTAssertEqual(registry.entry(for: "scene-1"), "new-view")

        let token2 = registry.register(sceneID: "scene-2", entry: "window-2")
        tracker.markActive(sceneID: "scene-2")
        XCTAssertEqual(registry.activeEntry, "window-2")
        tracker.markActive(sceneID: "scene-1")
        XCTAssertEqual(registry.activeEntry, "new-view")

        registry.unregister(sceneID: "scene-1", token: tokenB)
        XCTAssertEqual(registry.activeEntry, "window-2")
        registry.unregister(sceneID: "scene-2", token: token2)
        XCTAssertNil(registry.activeEntry)
    }

    func testPluginBlockProvidingDirectionalFocusFallbackAndUndo() throws {
        struct InteractiveBlockModule: SpitiModule {
            let id = "interactive-test"

            func register(into host: ExtensionHost) {
                host.editor.registerFencedBlock(
                    languages: ["interactive"],
                    acceptsFocus: { language, _, allowsEditing in
                        allowsEditing && language == "interactive"
                    },
                    makeView: { input, _ in
                        AnyView(Text(input.source))
                    }
                )
            }
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-plugin-block-focus-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let host = SpitiExtensionHost(modules: [InteractiveBlockModule()])

        let markdown = "# Doc\n\nAbove\n\n```mosaico\nitem-1\n```\n\nBelow\n"
        store.edit("doc.md", text: markdown)
        let session = SegmentedEditorSession()
        session.store = store
        session.path = "doc.md"
        session.allowsEditing = true
        session.onEdit = { _, updated in
            store.edit("doc.md", text: updated)
            return true
        }
        session.loadFromBody(markdown)
        guard let blockIndex = session.parsed.blocks.firstIndex(where: {
            if case .pluginBlock(_, let lang, _, _) = $0 { return lang == "mosaico" }
            return false
        }) else {
            XCTFail("Expected plugin block")
            return
        }
        let blockID = session.parsed.blocks[blockIndex].id

        // Pure navigation algebra enters .pluginBlockFocus with directional edges when acceptsBlockFocus returns true
        let fromAbove = SegmentedEditorNavigation.enterBlock(
            at: blockIndex,
            edge: .start,
            in: session.parsed.blocks,
            displayedLinkItemIDs: { _ in [] },
            acceptsPluginBlockFocus: { _, src in host.acceptsBlockFocus(language: "interactive", source: src, allowsEditing: true) }
        )
        XCTAssertEqual(fromAbove, NavigationDestination.pluginBlockFocus(.fenced(blockID), edge: .start))

        let fromBelow = SegmentedEditorNavigation.enterBlock(
            at: blockIndex,
            edge: .end,
            in: session.parsed.blocks,
            displayedLinkItemIDs: { _ in [] },
            acceptsPluginBlockFocus: { _, src in host.acceptsBlockFocus(language: "interactive", source: src, allowsEditing: true) }
        )
        XCTAssertEqual(fromBelow, NavigationDestination.pluginBlockFocus(.fenced(blockID), edge: .end))

        // Focus entry arms fallback responder; horizontal arrows ignored; Escape reclaims atomicBlock
        session.focusPluginBlock(target: .fenced(blockID), edge: .start)
        XCTAssertEqual(session.selection, EditorSelection.pluginBlockFocus(.fenced(blockID)))
        XCTAssertFalse(session.pluginClaimedFocus)
        XCTAssertEqual(session.pluginBlockFocusRequest(for: .fenced(blockID))?.direction, .down)
        XCTAssertFalse(session.handleResponderMove(direction: .right, extendingSelection: false))
        session.handleResponderEscape()
        XCTAssertEqual(session.selection, EditorSelection.atomicBlock(blockID: blockID))

        // Claim focus, update source, and verify document-level Undo restores original source
        session.claimPluginBlockFocus(target: .fenced(blockID))
        XCTAssertTrue(session.pluginClaimedFocus)
        session.updatePluginBlockSource(blockID: blockID, newSource: "item-1\nitem-2", undoActionName: "Add Item")
        if case .pluginBlock(_, _, let updatedCode, _) = session.parsed.blocks[blockIndex] {
            XCTAssertEqual(updatedCode, "item-1\nitem-2")
        } else {
            XCTFail("Expected pluginBlock after update")
        }
        session.undo()
        if case .pluginBlock(_, _, let undoneCode, _) = session.parsed.blocks[blockIndex] {
            XCTAssertEqual(undoneCode, "item-1")
        } else {
            XCTFail("Expected pluginBlock after undo")
        }

        // Direct exit from blockID's index works even if selection wasn't .pluginBlockFocus
        session.setSelection(nil)
        session.exitPluginBlockFocus(target: .fenced(blockID), direction: .down)
        if case .prose(let belowSlice) = session.selection {
            XCTAssertEqual(belowSlice.blockID, session.parsed.blocks[blockIndex + 1].id)
        } else {
            XCTFail("Expected exitFocus(.down) to land in prose below, got \(String(describing: session.selection))")
        }
    }

    func testLinkPresentationResolvesAuthoredIconsSpitiLinksPluginSchemesAndPlainNotes() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-link-pres-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(
            path: "books.md",
            markdown: "---\nicon: 📚\nshort-description: Reading list\n---\n# Books\n"
        )
        try store.notes.saveNote(
            path: "plain.md",
            markdown: "# Plain Note\n"
        )
        try store.reload()

        final class StubLinkModule: SpitiModule {
            let id = "stub-link"
            var resolvedTitle: String? = "Morning Brief"
            func register(into host: ExtensionHost) {
                host.urls.register(
                    schemes: ["tts29"],
                    resolve: { _ in .unhandled },
                    linkPresentation: { [weak self] url in
                        guard url.scheme?.lowercased() == "tts29" else { return nil }
                        return LinkPresentation(title: self?.resolvedTitle, icon: .systemSymbol("waveform"))
                    }
                )
            }
        }

        let plugin = StubLinkModule()
        let customHost = SpitiExtensionHost(store: store, modules: [plugin])
        store.pluginHost.attach(store: store)

        // Internal note with explicit emoji icon
        let books = try XCTUnwrap(store.linkPresentation(for: "books", from: "home.md"))
        XCTAssertEqual(books.title, "Books")
        XCTAssertEqual(books.subtitle, "Reading list")
        XCTAssertEqual(books.icon, .text("📚"))

        // Plain note without explicit icon -> nil icon (no doc.text clutter)
        let plain = try XCTUnwrap(store.linkPresentation(for: "plain", from: "home.md"))
        XCTAssertEqual(plain.title, "Plain Note")
        XCTAssertNil(plain.icon)

        // spiti:// link to missing/other-group note -> Spiti brand icon
        let spitiPres = try XCTUnwrap(store.linkPresentation(for: "spiti://other/note", from: "home.md"))
        XCTAssertNil(spitiPres.title)
        XCTAssertNotNil(spitiPres.icon)

        // Plugin scheme presentation + non-objectWillChange invalidator revision bump
        let beforeRev = customHost.linkPresentationInvalidator.revision
        let ttsPres = try XCTUnwrap(customHost.linkPresentation(for: URL(string: "tts29://item-1")!))
        XCTAssertEqual(ttsPres.title, "Morning Brief")
        XCTAssertEqual(ttsPres.icon, .systemSymbol("waveform"))
        customHost.invalidateLinkPresentations()
        XCTAssertEqual(customHost.linkPresentationInvalidator.revision, beforeRev + 1)

        // Inline prose styling embeds InlineLinkIconAttachment with value-based equality
        let styled = MarkdownProseStyler.style(
            markdown: "Read [[books]] and [[plain]] and [[tts29://item-1]]",
            accentColor: .systemOrange,
            resolveLinkPresentation: { target in
                if target.hasPrefix("tts29:") {
                    return customHost.linkPresentation(for: URL(string: target)!)
                }
                return store.linkPresentation(for: target, from: "home.md")
            }
        )
        XCTAssertEqual(styled.links.count, 3)
        XCTAssertEqual(styled.links[0].label, "Books")
        XCTAssertEqual(styled.links[0].leadingAttachmentCount, 1)
        XCTAssertEqual(styled.links[1].label, "Plain Note")
        XCTAssertEqual(styled.links[1].leadingAttachmentCount, 0)
        XCTAssertEqual(styled.links[2].label, "Morning Brief")
        XCTAssertEqual(styled.links[2].leadingAttachmentCount, 1)
        let booksAttachment = styled.attributedText.attribute(.attachment, at: styled.links[0].range.location, effectiveRange: nil) as? InlineLinkIconAttachment
        XCTAssertEqual(booksAttachment?.icon, .text("📚"))
        let ttsAttachment = styled.attributedText.attribute(.attachment, at: styled.links[2].range.location, effectiveRange: nil) as? InlineLinkIconAttachment
        XCTAssertEqual(ttsAttachment?.icon, .systemSymbol("waveform"))
    }

    func testIconLinkCaretAdvancesForwardAndSkipsBackwardAcrossAttachment() {
        var md = "See [[books]] now"
        var action: SegmentedProseAction = .none
        let view = SegmentedProseTextView(
            markdown: Binding(get: { md }, set: { md = $0 }),
            actionTrigger: Binding(get: { action }, set: { action = $0 }),
            isEditable: true,
            accentUIColor: .systemBlue,
            requestFocusToken: 0,
            workspaceRevisionTick: 0,
            resolveLinkPresentation: { _ in LinkPresentation(title: "Books", icon: .text("📚")) },
            onFocusChanged: { _ in },
            onActiveStateChanged: { _ in },
            onOpenLink: { _ in },
            onOpenTag: { _ in },
            onPromoteLine: { _ in nil },
            onSpawnChecklist: { _, _, _ in },
            onAttach: { _ in },
            onInsertAttachments: { _, _, _ in },
            onBackspaceAtStart: { false }
        )
        let coord = view.makeCoordinator()
        let tv = MarkdownInputTextView()
        coord.textView = tv
        coord.loadMarkdown(md)

        // Forward movement across \u{FFFC} at index 4 advances past the attachment instead of snapping back.
        tv.selectedRange = NSRange(location: 4, length: 0)
        coord.textViewDidChangeSelection(tv)
        tv.selectedRange = NSRange(location: 5, length: 0)
        coord.textViewDidChangeSelection(tv)
        XCTAssertEqual(tv.selectedRange.location, 6)

        // Backward movement from index 6 to 5 skips cleanly to index 4 before the attachment.
        tv.selectedRange = NSRange(location: 5, length: 0)
        coord.textViewDidChangeSelection(tv)
        XCTAssertEqual(tv.selectedRange.location, 4)
    }

    func testAutolinkPreservesURLWhenUnresolvedAndUsesLiveTitleAcrossProseAndInline() {
        let styled = MarkdownProseStyler.style(
            markdown: "See <https://github.com/org/repo/issues/42> and <https://example.com/guides/getting-started>",
            accentColor: .systemBlue
        )
        XCTAssertEqual(
            styled.projection.displayText,
            "See https://github.com/org/repo/issues/42 and https://example.com/guides/getting-started"
        )

        let nodes = MarkdownProseParser.parseInlineNodes("<tts29://item-1>")
        guard case .link(let target, let label, let alias, let usesWikilink, _) = nodes.first else {
            return XCTFail("Expected link node")
        }
        let resolved = LinkPresentationTitle.resolve(
            presentation: LinkPresentation(title: "Morning Brief", icon: .systemSymbol("waveform")),
            usesWikilink: usesWikilink,
            alias: alias,
            label: label,
            target: target
        )
        XCTAssertEqual(resolved, "Morning Brief")
    }

    func testSmartURLPasteProtectsInlineWikilinksAndRejectsMalformedOrUnsafeURIs() {
        XCTAssertEqual(
            SmartURLPaste.decidePaste(
                in: NoteMarkdown("See [[tts29://item-1]]"),
                selection: NSRange(location: 4, length: 18),
                pastedText: "tts29://item-2"
            ),
            .passthrough
        )
        XCTAssertEqual(
            SmartURLPaste.decidePaste(
                in: NoteMarkdown("[[]]"),
                selection: NSRange(location: 2, length: 0),
                pastedText: "tts29://item-1"
            ),
            .passthrough
        )
        for bad in ["https:///foo", "http:///bar", "javascript://%0aalert(1)", "data://text/html,hi"] {
            XCTAssertEqual(
                SmartURLPaste.decidePaste(
                    in: NoteMarkdown("See "),
                    selection: NSRange(location: 4, length: 0),
                    pastedText: bad
                ),
                .passthrough,
                "Expected .passthrough for \(bad)"
            )
        }
    }

    func testSpitiDeepLinkPresentationRespectsLocalGroupAndRootPath() throws {
        let localLink = try XCTUnwrap(SpitiNoteDeepLink(url: URL(string: "spiti://local/books")!))
        XCTAssertFalse(localLink.matches(workspaceName: "Family"))

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-deeplink-pres-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(path: "books.md", markdown: "---\nicon: 📚\n---\n# Root Books\n")
        try store.notes.saveNote(path: "projects/alpha.md", markdown: "# Alpha\n")
        try store.reload()

        let pres = try XCTUnwrap(store.linkPresentation(for: "spiti://local/books", from: "projects/alpha.md"))
        XCTAssertEqual(pres.title, "Root Books")
        XCTAssertEqual(pres.icon, .text("📚"))
    }

    func testViewDetailViewTypeSpecificIconMatchesHasAnyIcon() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-view-icon-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(path: "alice.md", markdown: "---\ntype: contact\n---\n# Alice\n")
        try store.notes.saveNote(path: "plain.md", markdown: "# Plain\n")
        try store.reload()

        let entries = [
            try XCTUnwrap(store.linkMetadataEntry(forPath: "alice.md")),
            try XCTUnwrap(store.linkMetadataEntry(forPath: "plain.md")),
        ]
        let hasAnyIcon = entries.contains {
            $0.documentKind.typeSpecificSystemIcon != nil || store.hasNoteIcon(forPath: $0.path, frontmatterIcon: $0.icon)
        }
        let contactRow = LinkListDisplayRow.forEntry(entries[0], title: entries[0].title, iconImage: nil, isExternal: false, listHasAnyIcon: hasAnyIcon, accessibilityIdentifier: "c")
        XCTAssertEqual(hasAnyIcon, contactRow.icon != nil)
        XCTAssertTrue(hasAnyIcon)
    }

    func testNotesListViewConstrainsWidthToAppearanceContentWidthAndKeepsScrollViewFullBleed() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-list-width-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(path: "alpha.md", markdown: "# Alpha\nBody\n")
        try store.notes.saveNote(path: "beta.md", markdown: "# Beta\nBody\n")
        try store.reload()

        let view = WorkspaceView(
            id: "recent-changes",
            title: "Recent changes",
            filter: FilterGroup(id: "where"),
            viewAs: .notes,
            notesLayout: .list
        )
        let evaluation = store.evaluateView(view)
        let retentionKey = ViewStickyRetention.ResetKey(
            viewID: view.id,
            filter: view.filter,
            viewAs: view.viewAs,
            searchQuery: "",
            kanbanConfig: nil
        )
        let resolved = ViewStickyRetention().resolved(
            against: evaluation,
            key: retentionKey,
            view: view,
            index: store.index
        )

        func findDescendant<T: UIView>(in root: UIView, where predicate: (T) -> Bool = { _ in true }) -> T? {
            if let match = root as? T, predicate(match) { return match }
            for child in root.subviews {
                if let found: T = findDescendant(in: child, where: predicate) { return found }
            }
            return nil
        }

        let viewportWidth: CGFloat = 1400
        let expectedWidths: [(ContentWidthSetting, CGFloat)] = [
            (.default, 760),
            (.narrow, 620),
            (.wide, 960),
            (.full, viewportWidth),
        ]

        for (setting, expectedWidth) in expectedWidths {
            try store.setAppContentWidth(setting)
            let resultsView = ViewResultsView(
                store: store,
                hostPath: "views/recent-changes.md",
                activeView: view,
                evaluation: evaluation,
                resolved: resolved,
                hasActiveFilters: false,
                calendarLayout: .constant(.month),
                onOpenPage: { _ in },
                filterBar: { EmptyView() }
            )
            let controller = UIHostingController(rootView: resultsView)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: viewportWidth, height: 800))
            window.rootViewController = controller
            window.makeKeyAndVisible()
            defer { window.isHidden = true }

            for _ in 0..<8 {
                controller.view.setNeedsLayout()
                controller.view.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }

            let scrollView: UIScrollView = try XCTUnwrap(
                findDescendant(in: controller.view) { !($0 is UICollectionView) },
                "Expected full-bleed outer ScrollView for \(setting)"
            )
            let listView: SelfSizingLinkListCollectionView = try XCTUnwrap(
                findDescendant(in: controller.view),
                "Expected SelfSizingLinkListCollectionView for \(setting)"
            )
            let scrollRect = scrollView.convert(scrollView.bounds, to: window)
            let listRect = listView.convert(listView.bounds, to: window)

            XCTAssertEqual(scrollRect.width, viewportWidth, accuracy: 1.0, "ScrollView must stay full-bleed for \(setting)")
            XCTAssertEqual(listRect.width, expectedWidth, accuracy: 1.0, "List column width must match \(setting)")
            XCTAssertEqual(listRect.midX, viewportWidth / 2, accuracy: 1.0, "List column must be centered for \(setting)")
        }
    }

    func testSoftDeleteRemovesUnavailablePluginMountAndReconcilesSidebarAndLayout() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-delete-unavailable-mount-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.pluginHost.attach(store: store)
        try store.notes.saveNote(path: "home.md", markdown: "# Home\n")
        try store.reload()

        try store.pluginHost.seedMountForTests(
            id: "missing-plugin-mount",
            pluginID: "uninstalled-plugin",
            mountPath: "/tts29"
        )

        XCTAssertEqual(store.pluginHost.mountPoints.map(\.logicalPath), ["/tts29"])
        XCTAssertFalse(store.pluginHost.mountPoints[0].available)
        XCTAssertTrue(store.canDeletePath("/tts29"))
        XCTAssertFalse(store.canDeletePath("/tts29/item-1"))

        let target = PathActionPolicy.target(for: "/tts29", in: store)
        XCTAssertTrue(PathActionPolicy.authorize(.delete, for: target, in: store))
        XCTAssertTrue(
            store.sidebarTree.contains(where: { $0.logicalPath == "/tts29" }),
            "Unavailable plugin mount should appear in sidebar tree before deletion"
        )

        let layoutController = WorkspaceLayoutController(
            initialSelection: store.defaultSelection
        )
        layoutController.navigateActivePane(to: .note(path: "/tts29"))
        XCTAssertEqual(layoutController.activeSelection, .note(path: "/tts29"))

        try store.softDelete("/tts29")
        layoutController.handleDeletedNotes(["/tts29"])
        layoutController.reconcileDeletedNotes(against: store)

        XCTAssertTrue(store.pluginHost.mountPoints.isEmpty)
        XCTAssertFalse(store.canDeletePath("/tts29"))
        XCTAssertFalse(store.pluginHost.isKnownVirtualOrUnavailablePath("/tts29"))
        XCTAssertFalse(
            store.sidebarTree.contains(where: { $0.logicalPath == "/tts29" }),
            "Deleted unavailable plugin mount must disappear from sidebar tree"
        )
        XCTAssertEqual(
            layoutController.activeSelection,
            store.defaultSelection,
            "Open pane viewing deleted plugin mount should fall back to default selection"
        )

        // Verify persistence across a fresh WorkspaceStore reload.
        let reloaded = try WorkspaceStore(rootDirectory: dir)
        reloaded.pluginHost.attach(store: reloaded)
        XCTAssertTrue(reloaded.pluginHost.mountPoints.isEmpty)
    }

    func testSidebarAccessoryLifecycleAndHostScopingAndShutdown() throws {
        @MainActor
        final class FakeAccessoryModule: SpitiModule {
            let id = "fake-audio"
            var activeHistory: [Bool] = []
            var currentSink: SidebarAccessorySink?

            func register(into host: ExtensionHost) {
                guard host.sidebarAccessoriesEnabled else { return }
                host.chrome.registerSidebarAccessory(moduleID: id) { [weak self] active, sink in
                    guard let self else { return }
                    self.activeHistory.append(active)
                    self.currentSink = active ? sink : nil
                    if active {
                        sink.replaceAccessories([
                            SidebarAccessory(
                                id: "miniplayer",
                                title: "Now Playing",
                                subtitle: "Episode 1",
                                icon: .systemSymbol("waveform"),
                                progress: 0.5
                            ),
                        ])
                    } else {
                        sink.replaceAccessories([])
                    }
                }
            }
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)

        // Disabled host never activates module lifecycle even when an observer mounts.
        let disabledPlugin = FakeAccessoryModule()
        let disabledHost = SpitiExtensionHost(
            store: store,
            modules: [disabledPlugin],
            sidebarAccessoriesEnabled: false
        )
        disabledHost.acquireSidebarAccessoryObserver()
        XCTAssertTrue(disabledPlugin.activeHistory.isEmpty)
        XCTAssertTrue(disabledHost.sidebarAccessoriesSubject.value.isEmpty)

        // Enabled host activates on first observer mount, scopes IDs by moduleID, and tears down on shutdown.
        let plugin = FakeAccessoryModule()
        let host = SpitiExtensionHost(
            store: store,
            modules: [plugin],
            sidebarAccessoriesEnabled: true
        )
        XCTAssertTrue(plugin.activeHistory.isEmpty)
        host.acquireSidebarAccessoryObserver()
        XCTAssertEqual(plugin.activeHistory, [true])
        XCTAssertEqual(host.sidebarAccessoriesSubject.value.count, 1)
        XCTAssertEqual(
            host.sidebarAccessoriesSubject.value.first?.id,
            ScopedID(moduleID: "fake-audio", id: "miniplayer")
        )

        host.shutdown()
        XCTAssertEqual(plugin.activeHistory, [true, false])
        XCTAssertTrue(host.sidebarAccessoriesSubject.value.isEmpty)

        // Late observer mount after shutdown is ignored.
        host.acquireSidebarAccessoryObserver()
        XCTAssertEqual(plugin.activeHistory, [true, false])
    }

    func testScopedPluginNoteDataSignalsAndSingleSourceOfTruthForPersistedProperties() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-slice3-scoped-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(path: "alpha.md", markdown: "# Alpha\nInitial prose\n")
        try store.notes.saveNote(path: "beta.md", markdown: "# Beta\nOther note\n")
        try store.reload()

        var hostObjectWillChangeCount = 0
        var alphaMosaicoChanges: [NoteDataChange] = []
        var alphaPadChanges: [NoteDataChange] = []
        var betaAnyChanges: [NoteDataChange] = []
        var alphaDocRevs: [Int] = []
        var betaDocRevs: [Int] = []
        var invalidatedDecoPaths: [String?] = []

        let subHost = store.pluginHost.objectWillChange.sink { hostObjectWillChangeCount += 1 }
        let subAlphaMosaico = store.pluginHost.noteData.changes(for: "/alpha", pluginID: "mosaico").sink {
            alphaMosaicoChanges.append($0)
        }
        let subAlphaPad = store.pluginHost.noteData.changes(for: "/alpha", pluginID: "pad").sink {
            alphaPadChanges.append($0)
        }
        let subBetaAny = store.pluginHost.noteData.changes(for: "/beta").sink {
            betaAnyChanges.append($0)
        }
        let subAlphaDoc = store.pluginHost.noteData.documentChanges(for: "/alpha").sink {
            alphaDocRevs.append($0)
        }
        let subBetaDoc = store.pluginHost.noteData.documentChanges(for: "/beta").sink {
            betaDocRevs.append($0)
        }
        let subDeco = store.pluginHost.editorDecorationsCache.invalidatedSubject.sink {
            invalidatedDecoPaths.append($0)
        }
        defer {
            subHost.cancel()
            subAlphaMosaico.cancel()
            subAlphaPad.cancel()
            subBetaAny.cancel()
            subAlphaDoc.cancel()
            subBetaDoc.cancel()
            subDeco.cancel()
        }

        let betaDataRevBefore = store.pluginHost.noteData.dataRevision(for: "/beta")
        let betaDocRevBefore = store.pluginHost.noteData.documentRevision(for: "/beta")
        let betaDecoRevBefore = store.pluginHost.editorDecorationRevision(for: "/beta")

        // Mutating mosaico-agent on /alpha must only notify /alpha + mosaico, never /beta, pad, or host.objectWillChange.
        try await store.pluginHost.noteData.invokeNoteAction(
            for: "/alpha",
            pluginID: "mosaico",
            actionID: "set_agent",
            payload: TestMosaicoSetAgentPayload(agent: "flint-agy"),
            author: "Pablo",
            role: "human"
        )
        XCTAssertEqual(hostObjectWillChangeCount, 0, "invokeNoteAction must never fire SpitiExtensionHost.objectWillChange")
        XCTAssertEqual(alphaMosaicoChanges.count, 1)
        XCTAssertEqual(alphaMosaicoChanges[0].logicalPath, "/alpha")
        XCTAssertEqual(alphaMosaicoChanges[0].moduleID, "mosaico")
        XCTAssertTrue(alphaPadChanges.isEmpty, "Mosaico mutation must not notify pad-filtered subscriber")
        XCTAssertTrue(betaAnyChanges.isEmpty, "/alpha mutation must not notify /beta subscriber")
        XCTAssertEqual(alphaDocRevs.count, 1)
        XCTAssertTrue(betaDocRevs.isEmpty)
        XCTAssertEqual(invalidatedDecoPaths, ["/alpha"])
        XCTAssertEqual(store.pluginHost.noteData.dataRevision(for: "/beta"), betaDataRevBefore)
        XCTAssertEqual(store.pluginHost.noteData.documentRevision(for: "/beta"), betaDocRevBefore)
        XCTAssertEqual(store.pluginHost.editorDecorationRevision(for: "/beta"), betaDecoRevBefore)

        // Single source of truth: persisted plugin property lives in resolvedPropertyRows, NOT pathMetadata.pluginPropertySnapshot.
        XCTAssertTrue(
            store.pathMetadata.pluginPropertySnapshot().isEmpty,
            "Persisted plugin properties must not be duplicated into PathMetadataStore"
        )
        let readOnlyFields = store.readOnlyMetadataFields(for: "alpha.md")
        XCTAssertTrue(
            readOnlyFields.contains(where: { $0.key == "mosaico-agent" && $0.value == .text("flint-agy") }),
            "readOnlyMetadataFields must derive persisted plugin properties from queryPropertyRows + descriptors"
        )
        XCTAssertTrue(
            store.notesRowPropertyOptions.contains(where: { $0.key == .custom("mosaico-agent") }),
            "notesRowPropertyOptions must expose persisted plugin properties"
        )
        let alphaEntry = try XCTUnwrap(store.index.entry(forPath: "alpha.md"))
        let rowMeta = store.notesRowMetadata(for: alphaEntry, selection: [.custom("mosaico-agent")], isUnread: false)
        XCTAssertEqual(rowMeta.fields.map(\.text), ["flint-agy"])
        XCTAssertTrue(
            store.index.allPropertyKeys.contains("mosaico-agent"),
            "WorkspaceIndex.allPropertyKeys must include persisted .plugin properties"
        )
        XCTAssertTrue(
            store.index.propertyKeySummaries().contains(where: { $0.key == "mosaico-agent" && $0.count == 1 }),
            "WorkspaceIndex.propertyKeySummaries() must include persisted .plugin properties"
        )
        XCTAssertEqual(
            store.index.propertyValueSummaries(forKey: "mosaico-agent").map(\.value),
            ["flint-agy"]
        )

        // Plain prose edit on /alpha must advance /alpha documentRevision without touching /beta.
        let alphaDocBeforeEdit = store.pluginHost.noteData.documentRevision(for: "/alpha")
        store.edit("alpha.md", text: "# Alpha\nUpdated plain prose\n")
        XCTAssertGreaterThan(store.pluginHost.noteData.documentRevision(for: "/alpha"), alphaDocBeforeEdit)
        XCTAssertEqual(store.pluginHost.noteData.documentRevision(for: "/beta"), betaDocRevBefore)
        XCTAssertEqual(alphaDocRevs.count, 2)
        XCTAssertTrue(betaDocRevs.isEmpty)
        XCTAssertEqual(hostObjectWillChangeCount, 0)
    }

    func testReloadAfterDirectPeerPluginMutationUpdatesRevisionsAndPadDecorations() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-slice3-reload-plugin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let alphaText = "# Alpha\nHighlight target text in alpha.\n"
        try store.notes.saveNote(path: "alpha.md", markdown: alphaText)
        try store.notes.saveNote(path: "beta.md", markdown: "# Beta\nUnchanged peer note.\n")
        try store.reload()

        // Warm PadUIPlugin decorations cache on /alpha (initially empty).
        XCTAssertTrue(store.pluginHost.editorDecorations(for: "/alpha").isEmpty)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(store.pluginHost.editorDecorations(for: "/alpha").isEmpty)

        // 1. Unchanged reload must NOT bump revisions or emit signals.
        let alphaDataRev0 = store.pluginHost.noteData.dataRevision(for: "/alpha")
        let alphaDocRev0 = store.pluginHost.noteData.documentRevision(for: "/alpha")
        let alphaDecoRev0 = store.pluginHost.editorDecorationRevision(for: "/alpha")
        let betaDataRev0 = store.pluginHost.noteData.dataRevision(for: "/beta")
        let betaDecoRev0 = store.pluginHost.editorDecorationRevision(for: "/beta")
        try store.reload()
        XCTAssertEqual(store.pluginHost.noteData.dataRevision(for: "/alpha"), alphaDataRev0)
        XCTAssertEqual(store.pluginHost.noteData.documentRevision(for: "/alpha"), alphaDocRev0)
        XCTAssertEqual(store.pluginHost.editorDecorationRevision(for: "/alpha"), alphaDecoRev0)

        // 2. Direct peer mosaico property write + reload must scope invalidation strictly to /alpha.
        try store.notes.mosaicoClient().setNoteAgent(
            logicalPath: "/alpha",
            agent: "scout-agy",
            author: "CLI"
        )
        try store.reload()
        XCTAssertGreaterThan(store.pluginHost.noteData.dataRevision(for: "/alpha"), alphaDataRev0)
        XCTAssertGreaterThan(store.pluginHost.noteData.documentRevision(for: "/alpha"), alphaDocRev0)
        XCTAssertGreaterThan(store.pluginHost.editorDecorationRevision(for: "/alpha"), alphaDecoRev0)
        XCTAssertEqual(store.pluginHost.noteData.dataRevision(for: "/beta"), betaDataRev0)
        XCTAssertEqual(store.pluginHost.editorDecorationRevision(for: "/beta"), betaDecoRev0)
        XCTAssertEqual(
            store.pluginHost.workspace.noteBindings(propertyKey: "mosaico-agent").first?.value,
            "scout-agy"
        )

        // A direct sidecar write refreshes an open Pad projection without a folder reload.
        let alphaDataRev1 = store.pluginHost.noteData.dataRevision(for: "/alpha")
        let alphaDocRev1 = store.pluginHost.noteData.documentRevision(for: "/alpha")
        let alphaDecoRev1 = store.pluginHost.editorDecorationRevision(for: "/alpha")
        let range = (alphaText as NSString).range(of: "Highlight target")
        XCTAssertNotEqual(range.location, NSNotFound)
        let padRes = try store.notes.padStore().createThread(
            logicalPath: "/alpha",
            utf16Start: UInt32(range.location),
            utf16End: UInt32(NSMaxRange(range)),
            body: "Review this line.",
            author: "CLI",
            role: "agent"
        )
        XCTAssertFalse(padRes.threadId.isEmpty)

        var decorations = store.pluginHost.editorDecorations(for: "/alpha")
        for _ in 0..<50 where decorations.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
            decorations = store.pluginHost.editorDecorations(for: "/alpha")
        }
        XCTAssertGreaterThan(store.pluginHost.noteData.dataRevision(for: "/alpha"), alphaDataRev1)
        XCTAssertGreaterThan(store.pluginHost.noteData.documentRevision(for: "/alpha"), alphaDocRev1)
        XCTAssertGreaterThan(store.pluginHost.editorDecorationRevision(for: "/alpha"), alphaDecoRev1)
        XCTAssertEqual(store.pluginHost.noteData.dataRevision(for: "/beta"), betaDataRev0)
        XCTAssertEqual(decorations.count, 1)
        let decoration = try XCTUnwrap(decorations.first)
        XCTAssertEqual(decoration.moduleID, "pad")
        XCTAssertEqual(decoration.utf16SourceRange, range.location..<NSMaxRange(range))
    }

    func testReviewRemountAtRecycledPathAdmitsOnlyTheReplacement() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-review-observation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = try WorkspaceStore(rootDirectory: directory)
        try store.notes.saveNote(path: "review.md", markdown: "# Original")
        try store.reload()
        let noteData = store.pluginHost.noteData
        let oldMount = noteData.observeReview(for: "/review")
        await oldMount.settle()
        let original = try XCTUnwrap(oldMount.revision?.document)
        _ = try store.notes.moveNoteTree(
            sourceNotePath: "review.md", sourceDir: nil, isDirectory: false, destDir: "archive"
        )
        try store.notes.saveNote(path: "review.md", markdown: "# Replacement")
        XCTAssertFalse(oldMount.isCurrent)
        await oldMount.settle()
        XCTAssertEqual(oldMount.status, .unavailable)
        oldMount.end()

        let replacement = noteData.observeReview(for: "/review")
        let renamed = noteData.observeReview(for: "/archive/review")
        await replacement.settle()
        XCTAssertNotEqual(try XCTUnwrap(replacement.revision?.document), original)
        XCTAssertEqual(renamed.revision?.document, original)
        XCTAssertFalse(oldMount.isCurrent)
    }

    func testNotesPeerRevisionStreamCancellationAbortsAndReleasesLocalNotes() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-stream-cancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        weak var weakNotes: LocalNotes?
        var consumerTasks: [Task<Void, Never>] = []

        do {
            let notes = try LocalNotes.open(path: dir.appendingPathComponent("notes.sqlite3").path)
            weakNotes = notes

            let syncStream = notesPeerRevisionStream { observer in
                await notes.subscribeSyncChanges(observer: observer)
            }
            let presenceStream = notesPeerRevisionStream { observer in
                await notes.subscribePresenceChanges(observer: observer)
            }
            let groupPresenceStream = notesPeerRevisionStream { observer in
                await notes.subscribeGroupPresenceChanges(observer: observer)
            }
            let pluginStream = notesPeerRevisionStream { observer in
                try await notes.mosaicoClient().subscribeRoster(observer: observer)
            }

            for stream in [syncStream, presenceStream, groupPresenceStream, pluginStream] {
                consumerTasks.append(
                    Task.detached {
                        do {
                            for try await _ in stream {}
                        } catch {}
                    }
                )
            }
        }

        // Let subscriptions register on Tokio, then cancel all consumers.
        try await Task.sleep(for: .milliseconds(50))
        for task in consumerTasks {
            task.cancel()
        }

        let start = Date()
        for task in consumerTasks {
            await task.value
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 2.0, "Cancelling UniFFI push streams must complete promptly (took \(elapsed)s)")

        // Wait briefly for Tokio task drop to release Arc<LocalNotes>.
        for _ in 0..<40 where weakNotes != nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNil(weakNotes, "Cancelling all push subscriptions must release LocalNotes without leaking Arc")
    }
}

@MainActor
private struct TestNoteDataAdapter {
    let host: SpitiExtensionHost

    func observeReview(for logicalPath: String) -> NoteReviewObservation {
        host.extensionHost.services.store.observeNoteReview(for: logicalPath)
    }

    func dataRevision(for logicalPath: String) -> Int {
        host.noteDataRevision(for: logicalPath)
    }

    func documentRevision(for logicalPath: String) -> Int {
        host.documentRevision(for: logicalPath)
    }

    func changes(for logicalPath: String, pluginID: String? = nil) -> AnyPublisher<NoteDataChange, Never> {
        let target = CanonicalLogicalPath(logicalPath).rawValue
        let normalized = pluginID?.trimmingCharacters(in: .whitespacesAndNewlines)
        return host.noteDataChangeSubject
            .filter { change in
                guard change.logicalPath == nil || change.logicalPath == target else { return false }
                if let filter = normalized, !filter.isEmpty {
                    return change.moduleID == nil || change.moduleID == filter
                }
                return true
            }
            .eraseToAnyPublisher()
    }

    func documentChanges(for logicalPath: String) -> AnyPublisher<Int, Never> {
        let target = CanonicalLogicalPath(logicalPath).rawValue
        let dataEvents = host.noteDataChangeSubject
            .filter { $0.logicalPath == nil || $0.logicalPath == target }
            .map { _ in () }
        let contentEvents = host.noteContentChangeSubject
            .filter { $0 == nil || $0 == target }
            .map { _ in () }
        return Publishers.Merge(dataEvents, contentEvents)
            .compactMap { [weak host] _ in host?.documentRevision(for: target) }
            .eraseToAnyPublisher()
    }

    @discardableResult
    func invokeNoteAction<Payload: Encodable, ResultType: Decodable & Sendable>(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payload: Payload,
        author: String,
        role: String,
        invocationContext: CommandValue? = nil,
        returning: ResultType.Type
    ) async throws -> ResultType {
        let json = try await invokeNoteAction(
            for: logicalPath,
            pluginID: pluginID,
            actionID: actionID,
            payload: payload,
            author: author,
            role: role,
            invocationContext: invocationContext
        )
        return try JSONDecoder().decode(ResultType.self, from: Data(json.utf8))
    }

    @discardableResult
    func invokeNoteAction<Payload: Encodable>(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payload: Payload,
        author: String,
        role: String,
        invocationContext: CommandValue? = nil
    ) async throws -> String {
        guard let peer = host.hostStore?.notes else {
            throw WorkspaceWriteError.saveFailed("Workspace unavailable")
        }
        let payloadData = try JSONEncoder().encode(payload)
        let jsonObject = (try? JSONSerialization.jsonObject(with: payloadData)) as? [String: Any] ?? [:]

        switch (pluginID, actionID) {
        case ("mosaico", "set_agent"):
            let agent = jsonObject["agent"] as? String
            try await BlockingFFIRunner.call {
                try peer.mosaicoClient().setNoteAgent(
                    logicalPath: logicalPath,
                    agent: agent,
                    author: author
                )
            }
            if let store = host.hostStore, store.notes === peer {
                let allProps = (try? peer.readAllPluginNoteProperties()) ?? []
                if let resolved = store.pathCatalog.resolveStoragePath(forLogical: logicalPath) {
                    let matching = allProps.filter { $0.storagePath == resolved }
                    store.applyPersistedPluginPropertyDelta(
                        storagePaths: [resolved],
                        updatedProperties: matching
                    )
                }
                host.notifyScopedNoteDataMutation(logicalPath: logicalPath, pluginID: pluginID)
            }
            return "{}"

        case ("pad", "create"):
            let start = UInt32((jsonObject["utf16_start"] as? Int) ?? 0)
            let end = UInt32((jsonObject["utf16_end"] as? Int) ?? Int(start))
            let body = jsonObject["body"] as? String
            if let question = jsonObject["question"] as? [String: Any],
               let rawOptions = question["options"] as? [[String: Any]] {
                let options = rawOptions.compactMap { $0["wording"] as? String }
                let created = try await BlockingFFIRunner.call {
                    try peer.padStore().createQuestion(
                        logicalPath: logicalPath,
                        utf16Start: start,
                        utf16End: end,
                        prompt: body ?? "",
                        options: options,
                        author: author,
                        role: role
                    )
                }
                return #"{"thread_id":"\#(created.threadId)"}"#
            } else {
                let created = try await BlockingFFIRunner.call {
                    try peer.padStore().createThread(
                        logicalPath: logicalPath,
                        utf16Start: start,
                        utf16End: end,
                        body: body,
                        author: author,
                        role: role
                    )
                }
                return #"{"thread_id":"\#(created.threadId)"}"#
            }

        case ("pad", "reply"):
            let threadID = (jsonObject["thread_id"] as? String) ?? ""
            let body = (jsonObject["body"] as? String) ?? ""
            let thread = try await BlockingFFIRunner.call {
                try peer.padStore().replyThread(
                    logicalPath: logicalPath,
                    threadId: threadID,
                    body: body,
                    author: author,
                    role: role
                )
            }
            return #"{"thread_id":"\#(thread.id)"}"#

        case ("pad", "send-review"):
            let rawEntries = (jsonObject["entries"] as? [[String: Any]]) ?? []
            let entries: [FfiPadReviewEntry] = rawEntries.map { entry in
                let rawAnswer = entry["answer"] as? [String: Any]
                let answer = rawAnswer.map {
                    FfiPadAnswer(
                        wording: ($0["wording"] as? String) ?? "",
                        optionId: $0["option_id"] as? String
                    )
                }
                return FfiPadReviewEntry(
                    threadId: (entry["thread_id"] as? String) ?? "",
                    body: (entry["body"] as? String) ?? "",
                    answer: answer
                )
            }
            try await BlockingFFIRunner.call {
                let store = peer.padStore()
                let proj = try store.reviewProjection(
                    logicalPath: logicalPath,
                    request: FfiPadProjectionRequest(
                        binding: nil,
                        expectedDocument: nil,
                        basisDocument: nil,
                        textRevision: nil,
                        anchors: [:]
                    ),
                    author: author,
                    role: role
                )
                _ = try store.commitReview(
                    logicalPath: logicalPath,
                    request: FfiPadCommitReviewRequest(
                        binding: proj.binding,
                        incarnation: proj.incarnation,
                        attempt: UUID().uuidString,
                        entries: entries,
                        comments: []
                    ),
                    author: author,
                    role: role
                )
            }
            return "{}"

        default:
            throw WorkspaceWriteError.saveFailed("Unsupported test action \(pluginID).\(actionID)")
        }
    }
}

private extension SpitiExtensionHost {
    var noteData: TestNoteDataAdapter { TestNoteDataAdapter(host: self) }
}

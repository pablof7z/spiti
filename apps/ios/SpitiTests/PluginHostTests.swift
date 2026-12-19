import NotesPeer
import SpitiMosaicoPlugin
import SpitiPluginKit
import SpitiTTS29Plugin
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

        let compiledIDs = GeneratedPluginRegistry.compiledUIPlugins().map(\.pluginID)
        let entries = store.pluginHost.appSettingsEntries()
        XCTAssertFalse(compiledIDs.isEmpty, "Expected at least one compiled UI plugin")
        for pluginID in compiledIDs {
            let entry = try XCTUnwrap(
                entries.first(where: { $0.id == pluginID }),
                "Every compiled UI plugin must contribute a top-level App Settings entry (missing: \(pluginID))"
            )
            let (window, controller) = hostInWindow(entry.content)
            defer { window.isHidden = true }
            let allViews = collectSubviews(in: controller.view)
            let hasList = allViews.contains { $0 is UICollectionView || $0 is UITableView }
            XCTAssertTrue(hasList, "Plugin '\(pluginID)' App Settings view must mount a native UICollectionView/UITableView")
        }

        // Verify a minimal plugin with no custom appSettingsEntry override still gets a native Settings entry.
        final class MinimalStubUIPlugin: SpitiUIPlugin {
            let pluginID = "minimal-stub"
            let displayName = "Minimal Stub"
        }
        let stubHost = SpitiPluginHost(store: store, uiPlugins: [MinimalStubUIPlugin()])
        let stubEntry = try XCTUnwrap(
            stubHost.appSettingsEntries().first(where: { $0.id == "minimal-stub" }),
            "SpitiUIPlugin default appSettingsEntry must provide a Settings entry automatically"
        )
        let (stubWindow, stubController) = hostInWindow(stubEntry.content)
        defer { stubWindow.isHidden = true }
        let stubHasList = collectSubviews(in: stubController.view).contains { $0 is UICollectionView || $0 is UITableView }
        XCTAssertTrue(stubHasList, "Default plugin Settings view must mount a native Form/List")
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
        final class CountingDecorationPlugin: SpitiUIPlugin {
            let pluginID = "counting-deco"
            let displayName = "Counting"
            let registeredFenceLanguages: Set<String> = ["CountingLang"]
            var callCount = 0
            var decorationCount = 1
            var bumpOnCall = false

            func editorDecorations(
                for logicalPath: String,
                context: any PluginHostContext
            ) -> [PluginEditorDecoration] {
                callCount += 1
                if bumpOnCall {
                    bumpOnCall = false
                    context.editor.invalidateDecorations(for: logicalPath)
                }
                return (0..<decorationCount).map { idx in
                    PluginEditorDecoration(
                        id: "d-\(idx)",
                        pluginID: pluginID,
                        utf16SourceRange: 0..<4,
                        style: .highlight(.orange),
                        accessibilityLabel: "d-\(idx)"
                    )
                }
            }
        }

        let plugin = CountingDecorationPlugin()
        let host = SpitiPluginHost(uiPlugins: [plugin], enabledPluginIDs: [plugin.pluginID])

        XCTAssertEqual(host.registeredFenceLanguages(for: []), [])
        XCTAssertEqual(host.registeredFenceLanguages(for: [plugin.pluginID]), ["countinglang"])

        let first = host.editorDecorations(for: "/note")
        let second = host.editorDecorations(for: "/note")
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(plugin.callCount, 1, "Repeated reads at the same revision must hit the cache")

        plugin.decorationCount = 2
        host.bumpEditorDecorationsRevision()
        let afterBump = host.editorDecorations(for: "/note")
        XCTAssertEqual(afterBump.count, 2)
        XCTAssertEqual(plugin.callCount, 2, "Bumping editorDecorationsRevision must invalidate the cache")

        // Re-entrant invalidation during editorDecorations must not poison cache under the new revision
        plugin.decorationCount = 3
        plugin.bumpOnCall = true
        host.bumpEditorDecorationsRevision()
        _ = host.editorDecorations(for: "/note")
        plugin.decorationCount = 4
        let afterReentrant = host.editorDecorations(for: "/note")
        XCTAssertEqual(afterReentrant.count, 4)
        XCTAssertEqual(plugin.callCount, 4, "Re-entrant revision bump must skip caching stale result")

        // refreshFromStore() with nil store must bump editorDecorationsRevision
        let revBeforeNilRefresh = host.editorDecorationsRevision
        host.refreshFromStore()
        XCTAssertNotEqual(host.editorDecorationsRevision, revBeforeNilRefresh)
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

        // Inspector tab and App Settings entry mount cleanly
        let tabs = store.pluginHost.inspectorTabs(for: logicalPath)
        XCTAssertTrue(tabs.contains { $0.id == "pad" && $0.title == "Pad" })

        let padSettings = try XCTUnwrap(
            store.pluginHost.appSettingsEntries().first(where: { $0.id == "pad" && $0.title == "Pad" }),
            "Pad plugin must expose a Settings entry so users can enable it"
        )
        let (window, controller) = hostInWindow(padSettings.content)
        defer { window.isHidden = true }
        let hasList = collectSubviews(in: controller.view).contains { $0 is UICollectionView || $0 is UITableView }
        XCTAssertTrue(hasList, "Pad Settings view must mount a native Form/List")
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
        XCTAssertTrue(NoteDocument.BuiltInField.isReserved("mosaico:unanswered-questions"))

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
        let tick0 = store.pathMetadataTick
        let trueField = PathMetadataField(
            key: "mosaico:unanswered-questions",
            label: "Unanswered Questions",
            value: .text("true"),
            isReadOnly: true,
            source: .plugin("mosaico")
        )
        store.replacePluginMetadata(
            pluginID: "mosaico",
            byStoragePath: ["projects/spiti/work/alpha.md": [trueField]]
        )
        XCTAssertEqual(store.pathMetadataTick, tick0 + 1)

        // No-op push must not bump pathMetadataTick.
        store.replacePluginMetadata(
            pluginID: "mosaico",
            byStoragePath: ["projects/spiti/work/alpha.md": [trueField]]
        )
        XCTAssertEqual(store.pathMetadataTick, tick0 + 1)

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
        store.replacePluginMetadata(
            pluginID: "mosaico",
            byStoragePath: ["projects/spiti/work/alpha.md": [falseField]]
        )
        XCTAssertEqual(store.pathMetadataTick, tick0 + 2)
        XCTAssertTrue(store.evaluateView(notesView).entries.isEmpty)
        let answeredKanban = try XCTUnwrap(store.evaluateView(kanbanView).kanbanBoard)
        XCTAssertTrue(answeredKanban.buckets.first { $0.id == "col-unanswered" }?.entries.isEmpty == true)

        // Clearing plugin metadata removes the plugin slice completely.
        store.replacePluginMetadata(pluginID: "mosaico", byStoragePath: [:])
        XCTAssertTrue(store.pathMetadata.pluginPropertySnapshot().isEmpty)
    }

    func testPluginHostExposesComputedDescriptorsAndClearsMetadataOnDisable() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-plugin-host-computed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(
            path: "projects/spiti/work/alpha.md",
            markdown: "---\nmosaico-agent: flint-138-agy\n---\n# Alpha\n"
        )
        try store.reload()
        store.pluginHost.attach(store: store, openPathHandler: { _ in })

        XCTAssertTrue(store.pluginHost.computedPropertyDescriptors.isEmpty)
        let bindings = store.pluginHost.noteBindings(propertyKey: "mosaico-agent")
        XCTAssertEqual(bindings.count, 1)
        XCTAssertEqual(bindings[0].logicalPath, "/projects/spiti/work/alpha")
        XCTAssertEqual(bindings[0].value, "flint-138-agy")

        try store.pluginHost.setPluginEnabled("mosaico", enabled: true)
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

        // Disabling plugin clears its descriptors and auto-clears its metadata slice.
        try store.pluginHost.setPluginEnabled("mosaico", enabled: false)
        XCTAssertTrue(store.pluginHost.computedPropertyDescriptors.isEmpty)
        XCTAssertTrue(store.pathMetadata.pluginPropertySnapshot().isEmpty)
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
        try store.setPinned(true, path: viewPath)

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

    func testDisabledPluginMetadataSinkCannotWriteBack() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-plugin-disabled-sink-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(
            path: "projects/spiti/work/alpha.md",
            markdown: "---\nmosaico-agent: flint-138-agy\n---\n# Alpha\n"
        )
        try store.reload()
        store.pluginHost.attach(store: store, openPathHandler: { _ in })

        try store.pluginHost.setPluginEnabled("mosaico", enabled: true)
        let capturedSink = store.pluginHost.makeMetadataSink(for: "mosaico")
        let field = PluginNoteMetadataField(
            key: "mosaico:unanswered-questions",
            label: "Unanswered Questions",
            value: "true"
        )
        capturedSink.replaceMetadata(byLogicalPath: ["/projects/spiti/work/alpha": [field]])
        XCTAssertEqual(
            store.pathMetadata.pluginPropertySnapshot()["projects/spiti/work/alpha.md"]?["mosaico:unanswered-questions"],
            "true"
        )

        // Disable plugin -> clears metadata, and late completion through capturedSink MUST be ignored.
        try store.pluginHost.setPluginEnabled("mosaico", enabled: false)
        XCTAssertTrue(store.pathMetadata.pluginPropertySnapshot().isEmpty)

        capturedSink.replaceMetadata(byLogicalPath: ["/projects/spiti/work/alpha": [field]])
        XCTAssertTrue(store.pathMetadata.pluginPropertySnapshot().isEmpty)
    }

    func testCompiledSwiftPluginsUseUnqualifiedLocalActionIDsAndUniqueCanonicalIDs() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-plugin-cmd-ids-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.saveNote(path: "review.md", markdown: "# Review\n")
        try store.reload()
        store.pluginHost.attach(store: store, openPathHandler: { _ in })
        store.pluginHost.selectedLogicalPathProvider = { "/review" }
        try store.pluginHost.setPluginEnabled("pad", enabled: true)
        try store.pluginHost.setPluginEnabled("mosaico", enabled: true)

        let validated = try store.pluginHost.validatedLauncherCommands()
        let ids = validated.map(\.canonicalCommandID)
        XCTAssertTrue(ids.contains("plugin.pad.comment"), "Expected plugin.pad.comment in \(ids)")
        XCTAssertFalse(ids.contains("plugin.pad.pad.comment"), "Double-prefixed pad ID must not appear")
        XCTAssertTrue(ids.contains("plugin.mosaico.mount-view"), "Expected plugin.mosaico.mount-view in \(ids)")
        XCTAssertFalse(ids.contains("plugin.mosaico.mosaico.mount-view"), "Double-prefixed mosaico ID must not appear")
        XCTAssertEqual(Set(ids).count, ids.count, "Canonical plugin command IDs must be unique")
    }

    func testRegistryContractRejectsAlreadyQualifiedLocalActionID() throws {
        final class BadActionFixturePlugin: SpitiUIPlugin {
            let pluginID = "fixture"
            let displayName = "Fixture"
            let systemImage = "hammer"

            func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand] {
                [
                    PluginLauncherCommand(
                        id: "fixture.already-qualified",
                        title: "Bad Action",
                        subtitle: nil,
                        systemImage: "hammer",
                        perform: { _ in .handled }
                    )
                ]
            }
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-plugin-bad-id-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.pluginHost.attach(store: store, openPathHandler: { _ in })

        XCTAssertThrowsError(
            try SpitiPluginHost.validatedLauncherCommands(
                for: [BadActionFixturePlugin()],
                context: store.pluginHost
            )
        ) { error in
            XCTAssertEqual(
                error as? CommandID.PluginCommandValidationError,
                .invalidLocalActionID(pluginID: "fixture", actionID: "fixture.already-qualified")
            )
        }
    }

    func testWorkspaceCommandRouterZeroWindowDescriptorsAndDispatcherWaiter() async {
        final class MockDispatcher: WorkspaceCommandDispatcher, CommandTargetCatalog {
            var dispatched: [CommandTarget] = []
            func dispatch(_ target: CommandTarget, input: String?) -> CommandDispatchResult {
                dispatched.append(target)
                return .executed
            }
            func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
                ResolvedCommandTargetInfo(title: "Mock", subtitle: nil, systemImage: "command", isStale: false)
            }
        }

        let router = WorkspaceCommandRouter()
        router.setAppHandler(AppCommandHandler(
            canOpenSettings: { true },
            openSettings: {},
            openNewWindow: {}
        ))

        // At zero windows: app-scoped commands available; window-scoped commands unavailable with reason.
        let zeroDescs = router.listCommandDescriptors()
        let settingsDesc = zeroDescs.first { $0.id == CommandID.settings }
        let newNoteDesc = zeroDescs.first { $0.id == CommandID.newNote }
        XCTAssertEqual(settingsDesc?.available, true)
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

    func testSharedLocalStorePropagatesNostrNsecToMosaicoAndTTS29() throws {
        final class RecordingContext: PluginHostContext {
            let localStore: SpitiLocalStore
            var localConfigByPlugin: [String: String] = [:]

            init(localStore: SpitiLocalStore) {
                self.localStore = localStore
            }

            func setPluginLocalConfig(pluginID: String, configJSON: String) throws {
                localConfigByPlugin[pluginID] = configJSON
            }
            func mountPoints(for pluginID: String) -> [PluginMountPoint] { [] }
            func noteProperties(for logicalPath: String) -> [String: String] { [:] }
            func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> PluginVirtualPage {
                PluginVirtualPage(nodes: [])
            }
            func readVirtualResource(at logicalPath: String) async throws -> PluginArtifactPayload {
                PluginArtifactPayload(resourceKind: "", contentType: "", bytes: Data())
            }
            func invokeVirtualAction(at logicalPath: String, actionID: String, payloadJSON: String) async throws -> PluginActionResult {
                PluginActionResult(ok: true)
            }
            func pollVirtualDelta(at logicalPath: String, sinceCursor: String?, timeoutMs: UInt32) async throws -> PluginProviderDelta? {
                nil
            }
            func openPath(_ logicalPath: String) {}
        }

        let suiteName = "spiti-local-store-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let localStore = SpitiLocalStore(defaults: defaults, secrets: InMemorySecretStorage())
        let ctx = RecordingContext(localStore: localStore)
        let mosaico = MosaicoLocalSettingsStore()
        let tts29 = TTS29LocalSettingsStore(defaults: defaults)

        let hexKey = String(repeating: "a", count: 64)
        XCTAssertTrue(SpitiLocalStore.isValidNsec(hexKey))
        XCTAssertTrue(SpitiLocalStore.isValidNsec(""))
        XCTAssertFalse(SpitiLocalStore.isValidNsec("not-a-valid-key"))
        XCTAssertTrue(SpitiLocalStore.isValidRelayURL("wss://nip29.f7z.io"))
        XCTAssertTrue(SpitiLocalStore.isValidRelayURL("ws://localhost:7777"))
        XCTAssertTrue(SpitiLocalStore.isValidRelayURL(""))
        XCTAssertFalse(SpitiLocalStore.isValidRelayURL("https://example.com"))

        var notifications = 0
        let observer = NotificationCenter.default.addObserver(
            forName: SpitiLocalStore.didChangeNotification,
            object: nil,
            queue: nil
        ) { _ in
            notifications += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        localStore.set("wss://nip29.f7z.io", forKey: SpitiLocalStore.Keys.nostrRelay)
        try localStore.setSecret(hexKey, forKey: SpitiLocalStore.Keys.nostrNsec)
        XCTAssertEqual(localStore.string(forKey: SpitiLocalStore.Keys.nostrRelay), "wss://nip29.f7z.io")
        XCTAssertEqual(localStore.secret(forKey: SpitiLocalStore.Keys.nostrNsec), hexKey)
        XCTAssertTrue(localStore.hasSecret(forKey: SpitiLocalStore.Keys.nostrNsec))
        XCTAssertEqual(notifications, 2)

        try mosaico.syncToRust(context: ctx)
        try tts29.syncToRust(context: ctx)
        XCTAssertTrue(ctx.localConfigByPlugin["mosaico"]?.contains("wss://nip29.f7z.io") == true)
        XCTAssertTrue(ctx.localConfigByPlugin["mosaico"]?.contains(hexKey) == true)
        XCTAssertTrue(ctx.localConfigByPlugin["tts29"]?.contains("wss://nip29.f7z.io") == true)
        XCTAssertTrue(ctx.localConfigByPlugin["tts29"]?.contains(hexKey) == true)

        localStore.set(nil, forKey: SpitiLocalStore.Keys.nostrRelay)
        try localStore.setSecret(nil, forKey: SpitiLocalStore.Keys.nostrNsec)
        XCTAssertNil(localStore.string(forKey: SpitiLocalStore.Keys.nostrRelay))
        XCTAssertFalse(localStore.hasSecret(forKey: SpitiLocalStore.Keys.nostrNsec))
        try mosaico.syncToRust(context: ctx)
        try tts29.syncToRust(context: ctx)
        XCTAssertFalse(ctx.localConfigByPlugin["mosaico"]?.contains("wss://nip29.f7z.io") == true)
        XCTAssertFalse(ctx.localConfigByPlugin["mosaico"]?.contains(hexKey) == true)
        XCTAssertFalse(ctx.localConfigByPlugin["tts29"]?.contains("wss://nip29.f7z.io") == true)
        XCTAssertFalse(ctx.localConfigByPlugin["tts29"]?.contains(hexKey) == true)

        // NostrSettingsView mounts as a native grouped Form.
        let (window, controller) = hostInWindow(NavigationStack { NostrSettingsView(localStore: localStore) })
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
}

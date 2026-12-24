import SpitiPluginKit
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class CommandPipelineTests: XCTestCase {
    func testCommandValueLosslessJSONRoundTrip() throws {
        let original: CommandValue = .object([
            "agent": .string("delta-123-agy"),
            "channel": .string("infrastructure"),
            "uri": .string("mosaico://infrastructure/?agent=delta-123-agy"),
            "count": .int(42),
            "unsigned": .unsignedInt(9_223_372_036_854_775_809),
            "maximum": .unsignedInt(UInt64.max),
            "ratio": .double(0.35),
            "active": .bool(true),
            "tags": .array([.string("a"), .null]),
        ])
        let json = try XCTUnwrap(original.encodedJSONString(sortedKeys: true))
        let decoded = try CommandValue.decodeJSONString(json)
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.field("uri")?.stringValue, "mosaico://infrastructure/?agent=delta-123-agy")
        XCTAssertNil(decoded.field("count")?.stringValue, "stringValue must not silently coerce Int64")
        XCTAssertEqual(decoded.field("count")?.intValue, 42)
    }

    func testThreeStepInstantPanePipelineSnapshotsContextAndBindsOutputs() async {
        var executedSteps: [(Int, String, [String: CommandValue], String?)] = []
        let steps: [CommandPipelineStep] = [
            // Step 0: Open empty right split immediately -> returns pane handle
            CommandPipelineStep(
                commandID: CommandID.openURI,
                arguments: [
                    "disposition": .literal(.string("split-right")),
                    "width": .literal(.string("420")),
                ]
            ),
            // Step 1: Dispatch Mosaico action with runtime-provided action & fixed agent
            CommandPipelineStep(
                commandID: "plugin.mosaico.send-action",
                arguments: [
                    "action": .ask,
                    "agent": .literal(.string("agy")),
                ]
            ),
            // Step 2: Navigate the already-open pane from Step 0 to the URI from Step 1
            CommandPipelineStep(
                commandID: CommandID.openURI,
                arguments: [
                    "target": .output(stepIndex: 0, field: "pane"),
                    "uri": .output(stepIndex: 1, field: "uri"),
                ]
            ),
        ]

        let snapshot = CommandPipelineRunner.SnapshotContext(
            mode: .interactive,
            logicalPath: "/projects/spiti/distributed-locks",
            selection: nil,
            invocationContext: nil,
            disposition: nil
        )
        let runtimeInputs: [String: CommandValue] = [
            CommandPipelineRunner.runtimeInputKey(stepIndex: 1, parameterID: "action"): .string("review")
        ]

        let result = await CommandPipelineRunner.run(
            steps: steps,
            snapshot: snapshot,
            runtimeInputs: runtimeInputs,
            executeStep: { idx, cmdID, args, snap in
                executedSteps.append((idx, cmdID, args, snap.logicalPath))
                switch idx {
                case 0:
                    return .executed(.object(["pane": .string("pane-uuid-1"), "uri": .null]))
                case 1:
                    return .executed(.object([
                        "agent": .string("delta-123-agy"),
                        "channel": .string("infrastructure"),
                        "uri": .string("mosaico://infrastructure/?agent=delta-123-agy"),
                    ]))
                case 2:
                    return .executed(.object([
                        "pane": .string("pane-uuid-1"),
                        "uri": .string("mosaico://infrastructure/?agent=delta-123-agy"),
                    ]))
                default:
                    return .failed(reason: "Unexpected step")
                }
            }
        )

        XCTAssertEqual(executedSteps.count, 3)
        // Step 1 must still receive the snapshotted note path even after Step 0 opened a split pane
        XCTAssertEqual(executedSteps[1].3, "/projects/spiti/distributed-locks")
        XCTAssertEqual(executedSteps[1].2["action"], .string("review"))
        XCTAssertEqual(executedSteps[2].2["target"], .string("pane-uuid-1"))
        XCTAssertEqual(executedSteps[2].2["uri"], .string("mosaico://infrastructure/?agent=delta-123-agy"))
        XCTAssertEqual(
            result.returnedValue?.field("uri")?.stringValue,
            "mosaico://infrastructure/?agent=delta-123-agy"
        )
    }

    func testCompositeRenameAndDeletionPersistWithItsShortcut() throws {
        let suite = "CommandPipelineTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let preferences = CommandPreferencesFile(defaults: defaults)
        let keymap = KeymapStore(defaults: defaults, commandPreferences: preferences)
        let initial = CommandPipeline(title: "Open reference", steps: [
            CommandPipelineStep(commandID: CommandID.openURI)
        ])
        preferences.compositeCommands.save(initial)
        let target = CommandTarget.pipeline(id: initial.id)
        let shortcut = HotkeyBinding(key: .character("8"), modifiers: [.command, .shift])
        keymap.setBinding(shortcut, for: target, title: initial.title)

        let renamed = CommandPipeline(id: initial.id, title: "Open guide", steps: initial.steps)
        preferences.compositeCommands.save(renamed)
        let reloaded = KeymapStore(defaults: defaults)
        XCTAssertEqual(reloaded.compositeCommands.pipeline(id: initial.id)?.commandID, initial.commandID)
        XCTAssertEqual(reloaded.overrides[target]?.lastKnownTitle, renamed.title)
        XCTAssertEqual(reloaded.binding(for: target), shortcut)

        reloaded.compositeCommands.delete(id: initial.id)
        let afterDeletion = KeymapStore(defaults: defaults)
        XCTAssertNil(afterDeletion.compositeCommands.pipeline(id: initial.id))
        XCTAssertNil(afterDeletion.overrides[target])
    }

    func testNewViewDiscoveryUsesTheRegisteredWorkspaceCapability() throws {
        func discoverNewView(canCreate: Bool) throws -> AppCommandDescriptor {
            try XCTUnwrap(CommandDiscovery.live(
                appCommands: [:], windowAvailable: true,
                capabilities: CommandMenuCapabilities(hasActiveWorkspace: true, hasNewView: canCreate),
                plugins: [], pipelines: [], excluding: []
            ).first { $0.id == CommandID.newView })
        }
        let unavailable = try discoverNewView(canCreate: false)
        XCTAssertFalse(unavailable.available)
        XCTAssertEqual(unavailable.unavailableReason, "Views unavailable in current workspace")
        let available = try discoverNewView(canCreate: true)
        XCTAssertTrue(available.available)
        XCTAssertNil(available.unavailableReason)
    }

    func testDiscoveryReflectsCompositeStepEligibility() throws {
        let eligible = CommandPipeline(title: "Open", steps: [.init(commandID: CommandID.openURI)])
        let standalone = CommandPipeline(title: "Save", steps: [.init(commandID: CommandID.saveNote)])
        let stale = CommandPipeline(title: "Stale", steps: [.init(commandID: "plugin.example.removed")])
        let descriptors = CommandDiscovery.live(
            appCommands: [:], windowAvailable: true,
            capabilities: CommandMenuCapabilities(hasActiveWorkspace: true, canEditActiveNote: true),
            plugins: [], pipelines: [eligible, standalone, stale], excluding: []
        )
        let byID = Dictionary(uniqueKeysWithValues: descriptors.map { ($0.id, $0) })
        XCTAssertEqual(byID[eligible.commandID]?.available, true)
        XCTAssertEqual(byID[eligible.commandID]?.producesOutput, true)
        XCTAssertEqual(byID[CommandID.saveNote]?.available, true)
        XCTAssertEqual(byID[standalone.commandID]?.available, false)
        XCTAssertEqual(byID[stale.commandID]?.available, false)
    }

    func testCompositeUsesExactOutputFieldID() async {
        let result = await CommandPipelineRunner.run(
            steps: [
                .init(commandID: "fixture.source"),
                .init(commandID: "fixture.destination", arguments: ["input": .output(stepIndex: 0, field: "item.uri")]),
            ],
            snapshot: .init(),
            executeStep: { index, _, arguments, _ in
                if index == 0 {
                    return .executed(.object([
                        "item.uri": .string("exact"),
                        "item": .object(["uri": .string("nested")]),
                    ]))
                }
                return .executed(arguments["input"])
            }
        )
        XCTAssertEqual(result, .executed(.string("exact")))
    }

    func testOpenURIValidatesTypedArgumentsBeforePlacement() throws {
        XCTAssertThrowsError(try OpenURIArguments(["uri": .int(42)]))
        XCTAssertThrowsError(try OpenURIArguments(["width": .string("wide")]))
        XCTAssertEqual(try OpenURIArguments(["width": .int(320)]).width, .pixels(320))
        XCTAssertEqual(try OpenURIArguments(["width": .double(0.25)]).width, .fraction(0.25))
        XCTAssertNil(try OpenURIArguments(["uri": .null]).uri)
        XCTAssertEqual(try OpenURIArguments(["width": .string("0.5px")]).width, .pixels(0.5))
    }

    func testReusableOpenURIKeepsPaneAndAddressArguments() {
        let arguments: [String: CommandValue] = [
            "uri": .string("https://example.com"),
            "target": .string("Reference"),
            "width": .double(0.4)
        ]
        let command = BuiltInExecutableCommands.openURI
        let composition = LauncherPipelineComposition(
            canonicalCommandID: command.id,
            title: command.title,
            parameterSummary: command.parameterSummary,
            baseParameters: command.parameters,
            boundArguments: arguments
        )
        XCTAssertEqual(composition.reusableTarget, .command(id: command.id, boundArguments: arguments))
    }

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

    func testCompositeRejectsCommandsThatCannotUseItsCapturedContext() async throws {
        let store = try makeWorkspaceStore()
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            switchGroup: { _ in },
            openSettings: {}
        )
        let catalog = WorkspaceCommandRouter.shared.commandPipelineCatalog(pluginHost: store.pluginHost)
        XCTAssertFalse(catalog.contains { $0.id == CommandID.saveNote || $0.id == CommandID.newView })
        let draft = LauncherPipelineComposition(
            canonicalCommandID: CommandID.saveNote, title: "Save Note", baseParameters: []
        )
        XCTAssertFalse(draft.canPipeNextStep(eligibleCommandIDs: Set(catalog.map(\.id))))
        let result = await workspace.executePipelineSteps(
            [
                CommandPipelineStep(commandID: CommandID.openURI),
                CommandPipelineStep(commandID: CommandID.saveNote),
            ],
            snapshot: .init(mode: .programmatic)
        )
        XCTAssertEqual(result, .unavailable(reason: "Step 2 uses a command that is unavailable for composition: \(CommandID.saveNote)."))
    }

    func testCommandPathOverridesBelongToTheirWorkspaceHosts() async throws {
        let first = try makeWorkspaceStore()
        let second = try makeWorkspaceStore()
        let originalSecondPath = second.pluginHost.selectedLogicalPath
        await first.pluginHost.withCommandContext(path: "/notes/first", selection: nil) {
            XCTAssertEqual(first.pluginHost.selectedLogicalPath, "/notes/first")
            XCTAssertEqual(second.pluginHost.selectedLogicalPath, originalSecondPath)
            await second.pluginHost.withCommandContext(path: "/notes/second", selection: nil) {
                XCTAssertEqual(first.pluginHost.selectedLogicalPath, "/notes/first")
                XCTAssertEqual(second.pluginHost.selectedLogicalPath, "/notes/second")
            }
            XCTAssertEqual(second.pluginHost.selectedLogicalPath, originalSecondPath)
        }
    }

    func testPipelineCannotContinueAfterItsSceneSwitchesWorkspace() async {
        let router = WorkspaceCommandRouter()
        let original = WorkspaceSceneCommandBridge()
        let replacement = WorkspaceSceneCommandBridge()
        let groupA = UUID()
        let groupB = UUID()
        let token = router.register(
            sceneID: "scene", dispatcher: original, capabilities: CommandMenuCapabilities(),
            catalog: original, workspaceGroupID: { groupA }
        )
        XCTAssertEqual(router.sceneID(forWorkspaceGroup: groupA), "scene")
        router.register(
            sceneID: "scene", dispatcher: replacement, capabilities: CommandMenuCapabilities(),
            catalog: replacement, workspaceGroupID: { groupB }
        )
        XCTAssertNil(router.sceneID(forWorkspaceGroup: groupA))
        XCTAssertEqual(router.sceneID(forWorkspaceGroup: groupB), "scene")

        var didRun = false
        replacement.dispatchHandler = { _, _ in
            didRun = true
            return .executed(nil)
        }
        var input = CommandInvocationInput.programmatic()
        input.pipelineExecution = CommandPipelineExecution(
            snapshot: .init(mode: .programmatic), workspaceToken: token, workspaceGroupID: groupA
        )
        let result = await router.dispatch(.command(id: CommandID.saveNote), input: input, sceneID: "scene")
        XCTAssertEqual(result, .unavailable(reason: "The workspace changed while the composite command was running."))
        XCTAssertFalse(didRun)
    }

    func testPipelineFailureRollsBackPendingPane() async {
        let snapshot = CommandPipelineRunner.SnapshotContext(
            mode: .interactive, logicalPath: "/note", selection: nil, invocationContext: nil, disposition: nil
        )
        let execution = CommandPipelineExecution(snapshot: snapshot)
        let controller = WorkspaceLayoutController(initialSelection: .empty)
        let originalTab = controller.activeTabID
        let existingPane = controller.activePaneID
        let steps: [CommandPipelineStep] = [
            CommandPipelineStep(
                commandID: CommandID.openURI,
                arguments: ["disposition": .literal(.string("background-tab"))]
            ),
            CommandPipelineStep(
                commandID: "plugin.mosaico.send-action",
                arguments: ["action": .literal(.string("review")), "agent": .literal(.string("agy"))]
            ),
        ]

        let result = await CommandPipelineRunner.run(
            steps: steps,
            snapshot: snapshot,
            executeStep: { idx, _, _, _ in
                if idx == 0 {
                    _ = controller.openOrReuseTargetPane(
                        selection: .pendingURI(title: "Waiting"), explicitTargetName: nil,
                        disposition: .backgroundTab, widthSpec: nil, rootContainerWidth: 1200
                    ) { pane in
                        execution.onFailure { controller.closePendingPane(id: pane) }
                    }
                    XCTAssertEqual(controller.tabs.count, 2)
                    return .executed(nil)
                }
                return .failed(reason: "Daemon offline")
            },
            rollback: execution.rollback
        )

        XCTAssertEqual(result, .failed(reason: "Daemon offline"))
        XCTAssertEqual(controller.tabs.count, 1)
        XCTAssertEqual(controller.activeTabID, originalTab)
        XCTAssertEqual(controller.activePaneID, existingPane)
        XCTAssertEqual(controller.activePane.selection, .empty)
    }

    func testEmptyWorkspaceSplitCreatesARollbackTargetWithoutReplacingTheOriginalPane() throws {
        let controller = WorkspaceLayoutController(initialSelection: .empty)
        let originalPaneID = controller.activePaneID
        var openedPane: UUID?
        _ = controller.openOrReuseTargetPane(
            selection: .pendingURI(title: "Waiting"), explicitTargetName: nil,
            disposition: .split(.right), widthSpec: nil, rootContainerWidth: 1200
        ) { openedPane = $0 }
        let pendingPaneID = try XCTUnwrap(openedPane)
        XCTAssertNotEqual(pendingPaneID, originalPaneID)
        XCTAssertEqual(controller.activePane.selection, .pendingURI(title: "Waiting"))
        controller.closePendingPane(id: pendingPaneID)
        XCTAssertEqual(controller.activePaneID, originalPaneID)
        XCTAssertEqual(controller.activePane.selection, .empty)
    }

    func testPipeAutoBindingSkipsUntypedStringAndRanksMatchesFirst() {
        let mosaicoDesc = ExecutableCommandDescriptor(
            id: "plugin.mosaico.send-action",
            title: "Mosaico: Send Action",
            subtitle: nil,
            systemImage: "paperplane",
            parameterSummary: "Send {action} to {agent}",
            parameters: [
                PluginCommandParameter(id: "action", placeholder: "action", kind: .entity),
                PluginCommandParameter(id: "agent", placeholder: "agent", kind: .entity),
            ],
            outputFields: [
                PluginCommandOutputField(id: "uri", label: "Channel URI", semanticType: .uri),
                PluginCommandOutputField(id: "agent", label: "Agent", semanticType: .string),
            ],
            dispositionSupport: nil,
            scope: "path",
            executionMode: "ui",
            source: "mac_app"
        )
        let upstream = mosaicoDesc.outputFields.map {
            PipelineUpstreamField(stepIndex: 0, commandTitle: mosaicoDesc.title, field: $0)
        }
        let openURIBindings = BuiltInExecutableCommands.openURI.matchingAutoBindings(from: upstream)
        XCTAssertEqual(openURIBindings["uri"], .output(stepIndex: 0, field: "uri"))
        XCTAssertNil(openURIBindings["disposition"], "Untyped .string parameters must never auto-bind")
        XCTAssertNil(openURIBindings["width"], "Untyped .string parameters must never auto-bind")
        let conditionalFields = BuiltInExecutableCommands.openURI.outputFields.map {
            PipelineUpstreamField(stepIndex: 0, commandTitle: "Open URI", field: $0)
        }
        XCTAssertTrue(BuiltInExecutableCommands.openURI.matchingAutoBindings(from: conditionalFields).isEmpty)

        let ranked = PipelineCommandChooser.rankPipeCandidates(
            [mosaicoDesc, BuiltInExecutableCommands.openURI],
            upstreamFields: upstream,
            query: ""
        )
        XCTAssertEqual(ranked.first?.descriptor.id, CommandID.openURI)
        XCTAssertEqual(ranked.count, 2, "Pipe ranking must not filter out non-matching commands")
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
        let ancestor = try XCTUnwrap(root.nearestVerticalSplitAncestor(forPaneID: target.id, rootContainerWidth: 1000))
        XCTAssertEqual(ancestor.splitID, nested.id)
        XCTAssertEqual(ancestor.ancestorPixelWidth, measuredWidth)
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

    func testCommandPipelineSettingsViewMountsNativeUIKitList() throws {
        let store = try makeWorkspaceStore()
        let suite = "CommandPipelineTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keymap = KeymapStore(defaults: defaults)
        keymap.compositeCommands.save(CommandPipeline(title: "Open reference", steps: [
            CommandPipelineStep(commandID: CommandID.openURI)
        ]))

        withMountedViews(NavigationStack {
            CommandPipelineSettingsView(store: store, keymap: keymap)
        }) { views in
            XCTAssertTrue(views.contains { $0 is UICollectionView })
            XCTAssertFalse(views.compactMap { $0 as? UICollectionViewListCell }.isEmpty)
            #if !targetEnvironment(macCatalyst)
            XCTAssertTrue(hasNativeListRow("pipeline-edit-row", views: views))
            XCTAssertTrue(hasNativeToolbarItem("pipeline-new-button", title: "New Composite Command", views: views))
            XCTAssertTrue(hasNativeControl("pipeline-edit-row", views: views))
            #endif
        }
    }

    #if !targetEnvironment(macCatalyst)
    func testEmptyCompactWorkspaceMountsItsNativeSidebarButton() throws {
        let store = try makeWorkspaceStore()
        let root = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            switchGroup: { _ in },
            openSettings: {}
        )
        withMountedViews(root.environment(\.horizontalSizeClass, .compact)) { views in
            XCTAssertTrue(views.contains { $0 is UIContentUnavailableView })
            XCTAssertTrue(hasNativeToolbarItem("scope-title-button", title: "Open sidebar", views: views))
        }
    }

    func testSettingsMountsTheCompositeCommandsNavigationRow() throws {
        let store = try makeWorkspaceStore()
        let settings = SettingsView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: nil,
            changeFolder: { _ in },
            switchGroup: { _ in },
            createGroup: { _, _ in },
            joinGroup: { _ in },
            leaveGroup: { _ in },
            pairingCoordinator: DevicePairingCoordinator(storageDirectory: store.markdownFolderURL),
            acceptPairingLink: { _ in 0 }
        )
        for size in [UserInterfaceSizeClass.compact, .regular] {
            withMountedViews(settings.environment(\.horizontalSizeClass, size), height: 900) { views in
                XCTAssertTrue(hasNativeListRow("settings-composite-commands-row", views: views))
            }
        }
    }

    #endif

    func testOpeningCompositeCommandPresentsNativeEditorSheet() throws {
        let store = try makeWorkspaceStore()
        let pipeline = CommandPipeline(title: "Open reference", steps: [
            CommandPipelineStep(commandID: CommandID.openURI)
        ])
        let host = UIHostingController(rootView: NavigationStack {
            CommandPipelineSettingsView(store: store, editing: pipeline)
        })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 680, height: 900))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        let editor = try XCTUnwrap(host.presentedViewController)
        XCTAssertNotNil(editor.presentationController)
        #if !targetEnvironment(macCatalyst)
        XCTAssertNotNil(editor.sheetPresentationController)
        editor.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        let views = descendants(of: editor.view)
        XCTAssertTrue(views.contains { $0 is UICollectionView })
        XCTAssertTrue(views.contains { $0 is UINavigationBar })
        #endif
    }

    func testEmptyCompositeCommandsUsesNativeUnavailableView() throws {
        let store = try makeWorkspaceStore()
        let suite = "CommandPipelineTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        withMountedViews(NavigationStack {
            CommandPipelineSettingsView(store: store, keymap: KeymapStore(defaults: defaults))
        }) { views in
            XCTAssertTrue(views.contains { $0 is UIContentUnavailableView })
        }
    }

    func testPipelineEditorMountsNativeFormWithSeparateParameterRows() throws {
        let store = try makeWorkspaceStore()
        let command = BuiltInExecutableCommands.openURI
        let pipeline = CommandPipeline(title: "Open reference", steps: [
            CommandPipelineStep(commandID: command.id),
            CommandPipelineStep(commandID: command.id)
        ])
        withMountedViews(NavigationStack {
            CommandPipelineEditorSheet(
                initialPipeline: pipeline,
                isNew: false,
                commands: [command],
                commandCatalog: store.commandCatalog,
                onSave: { _ in },
                onDelete: {},
                onCancel: {}
            )
        }, height: 900) { views in
            XCTAssertTrue(views.contains { $0 is UICollectionView })
            XCTAssertGreaterThanOrEqual(views.filter { $0 is UICollectionViewListCell }.count, 4)
            let fields = views.compactMap { $0 as? UITextField }
            XCTAssertTrue(fields.contains { containsAccessibilityIdentifier("pipeline-value-uri", in: $0) || $0.placeholder == "uri" })
            XCTAssertTrue(fields.contains { containsAccessibilityIdentifier("pipeline-name-field", in: $0) || $0.placeholder == "Name" })
            #if !targetEnvironment(macCatalyst)
            XCTAssertTrue(hasNativeToolbarItem("pipeline-cancel-button", title: "Cancel", views: views))
            XCTAssertTrue(hasNativeToolbarItem("pipeline-save-button", title: "Save", views: views))
            XCTAssertTrue(hasNativeMenu("pipeline-command-picker", action: "Open URI", views: views))
            XCTAssertTrue(hasNativeMenu("pipeline-source-uri", action: "Ask when run", views: views))
            XCTAssertTrue(hasNativeMenu("pipeline-value-disposition", action: "Open", views: views))
            XCTAssertTrue(hasNativeControl("pipeline-remove-step-0", views: views))
            guard let form = views.compactMap({ $0 as? UICollectionView }).first,
                  form.numberOfSections > 0 else {
                return XCTFail("Expected a native form containing the editor actions")
            }
            let finalSection = form.numberOfSections - 1
            guard form.numberOfItems(inSection: finalSection) > 0 else {
                return XCTFail("Expected a native Delete row at the end of the editor")
            }
            form.scrollToItem(at: IndexPath(item: 0, section: finalSection), at: .bottom, animated: false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            let actionViews = descendants(of: form)
            XCTAssertTrue(hasNativeListRow("pipeline-add-step", views: actionViews))
            XCTAssertTrue(hasNativeListRow("pipeline-delete", views: actionViews))
            #endif
            let menuButtons = views.compactMap { $0 as? UIButton }.filter { $0.menu != nil }
            XCTAssertTrue(menuButtons.contains { $0.menu?.children.contains(where: { $0.title == "Open URI" }) == true })
            #if targetEnvironment(macCatalyst)
            let dispositionAction = "Open in New Tab"
            #else
            let dispositionAction = "Open"
            #endif
            XCTAssertTrue(menuButtons.contains { $0.menu?.children.contains(where: { $0.title == dispositionAction }) == true })
        }
    }

    func testPipelineOmnibarMountsNativePickerListAndScrollableHeader() throws {
        let store = try makeWorkspaceStore()
        let command = BuiltInExecutableCommands.openURI
        let composition = LauncherPipelineComposition(
            canonicalCommandID: command.id,
            title: command.title,
            parameterSummary: command.parameterSummary,
            baseParameters: command.parameters,
            outputFields: command.outputFields,
            boundArguments: ["uri": .string("https://example.com")],
            activeParameterIndex: command.parameters.count
        )
        withMountedViews(VStack {
            LauncherPipelineHeaderView(
                composition: composition,
                commandCatalog: store.commandCatalog,
                canPipeNextStep: composition.canPipeNextStep(eligibleCommandIDs: [command.id]),
                onFocusSlot: { _, _ in },
                onTapPipe: {}
            )
            PipeSelectionExample(command: command)
        }) { views in
            XCTAssertTrue(views.contains { $0 is UICollectionView })
            XCTAssertFalse(views.compactMap { $0 as? UICollectionViewListCell }.isEmpty)
            XCTAssertTrue(views.contains { $0 is UIScrollView && !($0 is UICollectionView) })
            XCTAssertTrue(hasSingleSelectedNativeListRow(views))
            #if !targetEnvironment(macCatalyst)
            XCTAssertTrue(hasNativeListRow("launcher-pipe-candidate-\(command.id)", views: views))
            XCTAssertTrue(hasNativeControl("launcher-composition-pipe-button", views: views))
            XCTAssertTrue(hasNativeControl("launcher-composition-pill-uri", views: views))
            XCTAssertTrue(hasNativeMenu("launcher-composition-options-0", action: "pane target", views: views))
            #endif
        }
    }

    func testEntityCompletionUsesNativeListSelection() throws {
        let store = try makeWorkspaceStore()
        let command = BuiltInExecutableCommands.openURI
        let composition = LauncherPipelineComposition(
            canonicalCommandID: command.id,
            title: command.title,
            parameterSummary: command.parameterSummary,
            baseParameters: command.parameters,
            outputFields: command.outputFields,
            boundArguments: ["uri": .string("https://example.com")],
            activeParameterIndex: 1
        )
        let presentation = LauncherPresentationState(
            spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: "current"),
            composition: composition
        )
        withMountedViews(LauncherView(
            store: store,
            pinStore: store.launcherPins,
            historyStore: store.launcherHistory,
            activeFolder: nil,
            presentation: .constant(presentation),
            onOpenNote: { _, _ in },
            onCreateNote: { _ in },
            onOpenURLAction: { _, _, _ in },
            globalCommandsProvider: { [] },
            scopedCommandsProvider: { _ in [] },
            resolveCommandForTarget: { _ in nil },
            onRunCommand: { _, _, _ in },
            onRunComposedCommand: { _, _ in },
            onDismiss: {}
        )) { views in
            XCTAssertTrue(hasSingleSelectedNativeListRow(views))
            #if !targetEnvironment(macCatalyst)
            XCTAssertTrue(hasNativeListRow("launcher-completion-current", views: views))
            #endif
        }
    }

    func testReadyPipelineMountsNativeListRows() throws {
        let store = try makeWorkspaceStore()
        let command = BuiltInExecutableCommands.openURI
        let steps = (0..<2).map { _ in
            LauncherCompositionStep(
                canonicalCommandID: command.id,
                title: command.title,
                baseParameters: command.parameters,
                boundArguments: ["uri": .literal(.string("https://example.com"))],
                activeParameterIndex: command.parameters.count
            )
        }
        let presentation = LauncherPresentationState(
            spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: ""),
            composition: LauncherPipelineComposition(steps: steps)
        )
        withMountedViews(LauncherView(
            store: store,
            pinStore: store.launcherPins,
            historyStore: store.launcherHistory,
            activeFolder: nil,
            presentation: .constant(presentation),
            onOpenNote: { _, _ in },
            onCreateNote: { _ in },
            onOpenURLAction: { _, _, _ in },
            globalCommandsProvider: { [] },
            scopedCommandsProvider: { _ in [] },
            resolveCommandForTarget: { _ in nil },
            onRunCommand: { _, _, _ in },
            onRunComposedCommand: { _, _ in },
            onDismiss: {}
        )) { views in
            XCTAssertGreaterThanOrEqual(views.filter { $0 is UICollectionViewListCell }.count, 2)
            #if !targetEnvironment(macCatalyst)
            XCTAssertTrue(hasNativeListRow("launcher-composition-save-pipeline-row", views: views))
            #endif
        }
    }

    func testOnlySavedCompositesHaveAReusableTarget() {
        let steps = [
            LauncherCompositionStep(canonicalCommandID: CommandID.openURI, title: "Open URI", baseParameters: []),
            LauncherCompositionStep(canonicalCommandID: CommandID.saveNote, title: "Save Note", baseParameters: []),
        ]
        let draft = LauncherPipelineComposition(steps: steps)
        XCTAssertNil(draft.reusableTarget)

        let saved = draft.makeSavedPipeline()
        let reopened = LauncherPipelineComposition(steps: steps, savedPipelineID: saved.id)
        XCTAssertEqual(reopened.reusableTarget, .pipeline(id: saved.id))
        XCTAssertNotEqual(reopened.makeSavedPipeline().id, saved.id)
    }

    func testRemovingEarlierStepReindexesSurvivingOutputBindings() {
        var pipeline = CommandPipeline(title: "Example", steps: [
            CommandPipelineStep(commandID: "first"),
            CommandPipelineStep(commandID: "second"),
            CommandPipelineStep(commandID: "last", arguments: [
                "removed": .output(stepIndex: 0, field: "old"),
                "kept": .output(stepIndex: 1, field: "uri"),
            ]),
        ])
        pipeline.removeStep(at: 0)
        XCTAssertEqual(pipeline.steps[1].arguments, ["kept": .output(stepIndex: 0, field: "uri")])
    }

    func testPipelineCreationDirectoryResolvesTheInvokingPath() throws {
        let store = try makeWorkspaceStore()
        store.edit("projects/spiti/README.md", text: "# Spiti")
        store.edit("projects/spiti/plan.md", text: "# Plan")
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            switchGroup: { _ in },
            openSettings: {}
        )
        XCTAssertEqual(workspace.commandCreationDirectory(for: "/projects/spiti"), "projects/spiti")
        XCTAssertEqual(workspace.commandCreationDirectory(for: "/"), "")
        XCTAssertNil(workspace.commandCreationDirectory(for: "/projects/missing"))
    }

    func testExistingOnlyURIPathResolutionDoesNotCreateDrafts() throws {
        let store = try makeWorkspaceStore()
        store.edit("projects/notes.md", text: "# Notes")
        XCTAssertEqual(store.resolveSelection(forDeepLinkPath: "/projects/notes", existingOnly: true), .note(path: "projects/notes.md"))
        XCTAssertNil(store.resolveSelection(forDeepLinkPath: "/projects/missing", existingOnly: true))
        guard case .newDraft = store.resolveSelection(forDeepLinkPath: "/projects/missing") else {
            return XCTFail("Expected normal deep-link navigation to allow a draft")
        }
    }

    func testSuppliedRuntimeInputsSurviveOpeningTheRemainingPrompt() {
        let steps = [
            CommandPipelineStep(commandID: CommandID.openURI, arguments: ["uri": .ask]),
            CommandPipelineStep(commandID: CommandID.openURI, arguments: ["uri": .ask, "width": .ask]),
        ]
        let prepared = CommandPipelineRunner.bindRuntimeInputs(
            ["0.uri": .string("/first"), "width": .int(320)],
            to: steps
        )
        XCTAssertEqual(prepared[0].arguments["uri"], .literal(.string("/first")))
        XCTAssertEqual(prepared[1].arguments["width"], .literal(.int(320)))
        XCTAssertEqual(CommandPipeline.askSlots(in: prepared).map(\.stepIndex), [1])
    }

    func testChangingAnActionKeepsSavedBindingsAndPromptsSelectable() {
        let action = PluginCommandParameter(id: "action", placeholder: "Action", kind: .entity)
        let prompt = PluginCommandParameter(id: "ask_0", placeholder: "Question", kind: .text)
        var step = LauncherCompositionStep(
            canonicalCommandID: "test.action",
            title: "Test Action",
            baseParameters: [action],
            dynamicParameters: [prompt],
            boundArguments: ["action": .ask, "ask_0": .ask, "prior": .output(stepIndex: 0, field: "context")],
            savedBindingIDs: ["action", "ask_0", "prior"]
        )

        step.setArgument(.string("example"), for: "action")
        step.updateDynamicParameters([])

        XCTAssertEqual(step.boundArguments["ask_0"], .ask)
        XCTAssertEqual(step.boundArguments["prior"], .output(stepIndex: 0, field: "context"))
        XCTAssertEqual(step.allParameters[step.firstUnboundParameterIndex ?? 0], prompt)
    }

    func testMissingLaterPromptStopsPipelineBeforeSideEffects() async {
        let steps = [
            CommandPipelineStep(commandID: "first"),
            CommandPipelineStep(commandID: "second", arguments: ["message": .ask]),
        ]
        let result = await CommandPipelineRunner.run(
            steps: steps,
            snapshot: .init(mode: .programmatic, logicalPath: nil, selection: nil, invocationContext: nil, disposition: nil),
            executeStep: { _, _, _, _ in
                XCTFail("No step should execute when a required input is missing")
                return .executed(nil)
            }
        )
        guard case .failed(let reason) = result else { return XCTFail("Expected failure") }
        XCTAssertTrue(reason.contains("1.message"))
    }

    func testSavedPromptSelectionAdvancesAcrossSteps() {
        let prompt = PluginCommandParameter(id: "name", placeholder: "Name", kind: .text, isOptional: true)
        let steps = ["first", "second"].map { id in
            LauncherCompositionStep(
                canonicalCommandID: id, title: id, baseParameters: [prompt],
                boundArguments: ["name": .ask]
            )
        }
        var composition = LauncherPipelineComposition(steps: steps)
        composition.selectNextUnboundParameter()
        XCTAssertEqual(composition.activeStepIndex, 0)
        composition.activeStep.boundArguments["name"] = .literal(.string("first"))
        composition.selectNextUnboundParameter()
        XCTAssertEqual(composition.activeStepIndex, 1)
        XCTAssertEqual(composition.activeParameter?.id, "name")
        composition.activeStep.boundArguments["name"] = .literal(.string("second"))
        composition.selectNextUnboundParameter()
        XCTAssertTrue(composition.isFullyBound)
        XCTAssertNil(composition.activeParameter)
    }

    func testPendingCommandViewMountsANativeActivityIndicator() {
        withMountedViews(PendingCommandPane(title: "Running command")) { views in
            XCTAssertTrue(views.contains { ($0 as? UIActivityIndicatorView)?.isAnimating == true })
        }
    }

    #if targetEnvironment(macCatalyst)
    func testHookAndCLICommandsDoNotInheritAnEditorSelection() async throws {
        let store = try makeWorkspaceStore()
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            switchGroup: { _ in },
            openSettings: {}
        )
        let path = "/notes/private"
        let selection = PluginEditorSelection(logicalPath: path, utf16SourceRange: 0..<7, selectedText: "private")
        store.pluginHost.editorPanes[UUID()] = SpitiPluginHost.EditorPaneBinding(
            logicalPath: path, isActivePane: true, selectionProvider: { selection },
            toolbarModeProvider: { nil }, handleCommand: { _ in }
        )
        XCTAssertEqual(store.pluginHost.editor.currentSelection, selection)

        let interactive = workspace.capturePipelineContext(.interactive(logicalPath: path))
        XCTAssertEqual(interactive.selection, selection)

        let event: CommandValue = .object(["kind": .string("hook_event"), "event": .string("note.saved")])
        let hook = workspace.capturePipelineContext(.programmatic(logicalPath: path, invocationContext: event))
        XCTAssertEqual(hook.logicalPath, path)
        XCTAssertEqual(hook.invocationContext, event)
        XCTAssertNil(hook.selection)
        store.pluginHost.withCommandContext(path: hook.logicalPath, selection: hook.selection) {
            XCTAssertNil(store.pluginHost.editor.currentSelection)
        }

        let cli = store.pluginHost.withCommandContext(path: path, selection: selection) {
            workspace.capturePipelineContext(.programmatic())
        }
        XCTAssertNil(cli.logicalPath)
        XCTAssertNil(cli.selection)

        for id in [CommandID.saveNote, CommandID.editorToggleBold] {
            let result = await workspace.dispatchCommandTargetAsync(
                .command(id: id),
                input: .programmatic(logicalPath: "/notes/another-note", invocationContext: event)
            )
            XCTAssertEqual(result, .unavailable(reason: "The note active when this command started is no longer selected."))
        }
        let template = await workspace.dispatchCommandTargetAsync(
            .command(id: CommandID.newTemplate),
            input: .programmatic(logicalPath: "/missing-directory")
        )
        XCTAssertEqual(template, .unavailable(reason: "The original note location is unavailable."))
    }

    func testOpenURIKeepsEmbeddedDispositionUnlessAnOverrideWasSupplied() async throws {
        let store = try makeWorkspaceStore()
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            switchGroup: { _ in },
            openSettings: {}
        )
        let router = WorkspaceCommandRouter.shared
        let previous = router.openOwnedURI
        defer { router.openOwnedURI = previous }
        var overrides: [OpenDisposition?] = []
        router.openOwnedURI = { route, disposition, _ in
            guard case .note(let note) = route else {
                return .failed(reason: "Expected a note deep link")
            }
            XCTAssertEqual(note.disposition, .split(.left))
            overrides.append(disposition)
            return .executed(nil)
        }

        let uri = CommandValue.string("spiti://another-workspace/projects/spiti?disposition=split-left")
        let inherited = await workspace.executeOpenURICommand(input: .programmatic(arguments: ["uri": uri]))
        let overridden = await workspace.executeOpenURICommand(input: .programmatic(arguments: [
            "uri": uri, "disposition": .string("new-tab"),
        ]))
        XCTAssertEqual(overrides, [nil, .newTab])
        XCTAssertEqual(inherited.returnedValue?.field("uri"), uri)
        XCTAssertEqual(overridden.returnedValue?.field("uri"), uri)
    }

    func testWorkspaceMountsNativeProgressUntilPendingCommandPaneResolves() throws {
        let store = try makeWorkspaceStore()
        store.edit("destination.md", text: "# Command destination\n\nResolved command output.")
        let controller = WorkspaceLayoutController(initialSelection: .empty)
        func workspace() -> WorkspaceSplitView {
            WorkspaceSplitView(
                store: store,
                sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
                joinedGroups: [],
                activeGroupLocation: .legacyRoot,
                onSwitchGroup: { _ in },
                selection: Binding(
                    get: { controller.activeSelection },
                    set: { if let selection = $0 { controller.navigateActivePane(to: selection) } }
                ),
                detailNavPath: .constant([]),
                pendingAutoFocusPath: .constant(nil),
                searchQuery: .constant(""),
                searchSelectedTags: .constant([]),
                pendingSearchFocus: .constant(false),
                onShowSettings: {},
                onShowSearch: { _, _ in },
                onOpenEntry: { _ in },
                onCreateNote: { _ in },
                onSelectHistoryTarget: { _ in },
                canGoBack: false,
                canGoForward: false,
                onGoBack: {},
                onGoForward: {},
                layoutController: controller,
                showsSidebar: false
            )
        }
        let host = UIHostingController(rootView: workspace())
        let frame = CGRect(x: 0, y: 0, width: 900, height: 640)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = frame
        } else {
            window = UIWindow(frame: frame)
        }
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.frame = window.bounds

        func renderIndicator() -> UIActivityIndicatorView? {
            host.rootView = workspace()
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            return descendants(of: window).compactMap { $0 as? UIActivityIndicatorView }.first {
                $0.accessibilityIdentifier == "pending-command-activity-indicator"
            }
        }

        XCTAssertNil(renderIndicator())
        let target = try XCTUnwrap(controller.openOrReuseTargetPane(
            selection: .pendingURI(title: "Waiting for command"),
            explicitTargetName: nil,
            disposition: .split(.right),
            widthSpec: nil,
            rootContainerWidth: 900,
            availableSize: window.bounds.size
        ))
        let indicator = try XCTUnwrap(renderIndicator())
        XCTAssertTrue(indicator.isAnimating)

        let selection = WorkspaceSidebarSelection.note(path: "destination.md")
        let resolved = controller.openOrReuseTargetPane(
            selection: selection, explicitTargetName: target, disposition: .currentPane,
            widthSpec: nil, rootContainerWidth: 900
        )
        XCTAssertEqual(resolved, target)
        XCTAssertEqual(controller.activePane.selection, selection)
        XCTAssertFalse(controller.activePane.canGoBack)
        XCTAssertNil(renderIndicator())
        XCTAssertFalse(indicator.isAnimating)
    }
    #endif

    private func makeWorkspaceStore() throws -> WorkspaceStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-command-pipeline-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return try WorkspaceStore(rootDirectory: directory)
    }

    private func withMountedViews<Content: View>(_ content: Content, height: CGFloat = 640, inspect: ([UIView]) -> Void) {
        let host = UIHostingController(rootView: content)
        let frame = CGRect(x: 0, y: 0, width: 760, height: height)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = frame
        } else {
            window = UIWindow(frame: frame)
        }
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        inspect(descendants(of: window))
    }

    private func descendants(of view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private func containsAccessibilityIdentifier(_ identifier: String, in root: NSObject) -> Bool {
        var visited = Set<ObjectIdentifier>()
        func contains(_ object: NSObject) -> Bool {
            guard visited.insert(ObjectIdentifier(object)).inserted else { return false }
            if (object as? UIAccessibilityIdentification)?.accessibilityIdentifier == identifier {
                return true
            }
            let count = object.accessibilityElementCount()
            if count != NSNotFound, count > 0 {
                for index in 0..<count {
                    if let element = object.accessibilityElement(at: index) as? NSObject, contains(element) {
                        return true
                    }
                }
            }
            return (object.accessibilityElements ?? []).compactMap { $0 as? NSObject }.contains(where: contains)
                || ((object as? UIView)?.subviews.contains(where: contains) ?? false)
        }
        return contains(root)
    }

    private func hasSingleSelectedNativeListRow(_ views: [UIView]) -> Bool {
        let first = IndexPath(item: 0, section: 0)
        return views.compactMap { $0 as? UICollectionView }.contains { collection in
            collection.numberOfSections == 1 && collection.numberOfItems(inSection: 0) == 1
                && collection.indexPathsForSelectedItems == [first]
                && collection.cellForItem(at: first) is UICollectionViewListCell
        }
    }

    private struct PipeSelectionExample: View {
        let command: ExecutableCommandDescriptor
        @State private var selection: String?

        var body: some View {
            LauncherPipePickerListView(
                ranked: [(command, 0)],
                selection: $selection,
                onSelectCommand: { _ in }
            )
            .task { selection = command.id }
        }
    }

    #if !targetEnvironment(macCatalyst)
    private func hasNativeListRow(_ id: String, views: [UIView]) -> Bool {
        views.compactMap { $0 as? UICollectionViewListCell }.contains {
            containsAccessibilityIdentifier(id, in: $0)
        }
    }

    private func hasNativeControl(_ id: String, views: [UIView]) -> Bool {
        views.compactMap { $0 as? UIControl }.contains {
            containsAccessibilityIdentifier(id, in: $0)
        }
    }

    private func hasNativeMenu(_ id: String, action: String, views: [UIView]) -> Bool {
        func containsAction(_ menu: UIMenu) -> Bool {
            menu.children.contains { element in
                element.title == action || (element as? UIMenu).map(containsAction) == true
            }
        }
        return views.compactMap { $0 as? UIButton }.contains { button in
            guard let menu = button.menu else { return false }
            return containsAccessibilityIdentifier(id, in: button) && containsAction(menu)
        }
    }

    private func hasNativeToolbarItem(_ id: String, title: String, views: [UIView]) -> Bool {
        views.compactMap { $0 as? UINavigationBar }.contains { bar in
            (bar.items ?? []).contains { item in
                ((item.leftBarButtonItems ?? []) + (item.rightBarButtonItems ?? [])).contains { button in
                    button.accessibilityIdentifier == id || button.accessibilityLabel == title
                        || button.title == title || button.customView.map { containsAccessibilityIdentifier(id, in: $0) } == true
                }
            }
        }
    }
    #endif
}

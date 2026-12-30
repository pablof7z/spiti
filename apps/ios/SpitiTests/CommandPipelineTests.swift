import Combine
import NotesPeer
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
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(original)
        let decoded = try JSONDecoder().decode(CommandValue.self, from: data)
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.field("uri")?.stringValue, "mosaico://infrastructure/?agent=delta-123-agy")
        XCTAssertNil(decoded.field("count")?.stringValue, "stringValue must not silently coerce Int64")
        XCTAssertEqual(decoded.field("count")?.intValue, 42)
    }

    func testCommandPipelineIconCodableRoundTripAndMissingIconDecoding() throws {
        let step = CommandPipelineStep(
            commandID: CommandID.openURI,
            arguments: ["uri": .literal(.string("https://example.com"))]
        )

        let emojiPipeline = CommandPipeline(title: "Launch Docs", icon: " 🚀 ", steps: [step])
        XCTAssertEqual(emojiPipeline.icon, "🚀")
        XCTAssertEqual(emojiPipeline.emojiIcon, "🚀")
        XCTAssertNil(emojiPipeline.systemIcon)

        let emojiData = try JSONEncoder().encode(emojiPipeline)
        let decodedEmoji = try JSONDecoder().decode(CommandPipeline.self, from: emojiData)
        XCTAssertEqual(decodedEmoji, emojiPipeline)
        XCTAssertEqual(decodedEmoji.icon, "🚀")
        XCTAssertEqual(decodedEmoji.emojiIcon, "🚀")
        XCTAssertNil(decodedEmoji.systemIcon)

        let symbolPipeline = CommandPipeline(title: "Quick Bolt", icon: "bolt.fill", steps: [step])
        XCTAssertEqual(symbolPipeline.icon, "bolt.fill")
        XCTAssertNil(symbolPipeline.emojiIcon)
        XCTAssertEqual(symbolPipeline.systemIcon, "bolt.fill")

        let symbolData = try JSONEncoder().encode(symbolPipeline)
        let decodedSymbol = try JSONDecoder().decode(CommandPipeline.self, from: symbolData)
        XCTAssertEqual(decodedSymbol, symbolPipeline)
        XCTAssertEqual(decodedSymbol.systemIcon, "bolt.fill")

        let blankIconPipeline = CommandPipeline(title: "Default Icon", icon: "   ", steps: [step])
        XCTAssertNil(blankIconPipeline.icon)
        XCTAssertNil(blankIconPipeline.emojiIcon)
        XCTAssertNil(blankIconPipeline.systemIcon)

        let pipelineID = UUID()
        let stepID = UUID()
        let jsonWithoutIcon = """
        {
          "id": "\(pipelineID.uuidString)",
          "commandID": "pipeline.\(pipelineID.uuidString.lowercased())",
          "title": "Existing Command",
          "steps": [
            {
              "id": "\(stepID.uuidString)",
              "commandID": "workspace.open-uri",
              "arguments": {}
            }
          ]
        }
        """
        let decodedWithoutIcon = try JSONDecoder().decode(
            CommandPipeline.self,
            from: Data(jsonWithoutIcon.utf8)
        )
        XCTAssertEqual(decodedWithoutIcon.id, pipelineID)
        XCTAssertEqual(decodedWithoutIcon.title, "Existing Command")
        XCTAssertNil(decodedWithoutIcon.icon)
        XCTAssertNil(decodedWithoutIcon.emojiIcon)
        XCTAssertNil(decodedWithoutIcon.systemIcon)
    }

    func testThreeStepInstantPanePipelineSnapshotsContextAndBindsOutputs() async throws {
        var executedSteps: [(Int, String, [String: CommandValue], String?)] = []
        let steps: [CommandPipelineStep] = [
            // Step 0: Open empty right split immediately -> returns pane handle
            CommandPipelineStep(
                commandID: CommandID.openURI,
                arguments: [
                    CommandParameterID.disposition: .literal(.string(Disposition.splitRight(.pixels(420)).wireValue)),
                ]
            ),
            // Step 1: Dispatch Mosaico action with runtime-provided action & fixed agent
            CommandPipelineStep(
                commandID: "plugin.mosaico.send-action",
                arguments: [
                    "agent": .literal(.string("agy")),
                ]
            ),
            // Step 2: Navigate the already-open pane from Step 0 to the URI from Step 1
            CommandPipelineStep(
                commandID: CommandID.openURI,
                arguments: [
                    CommandParameterID.disposition: .output(stepIndex: 0, field: "pane"),
                    "uri": .output(stepIndex: 1, field: "uri"),
                ]
            ),
        ]

        let snapshot = CommandPipelineRunner.SnapshotContext(
            mode: .interactive,
            logicalPath: "/projects/spiti/distributed-locks",
            selection: nil,
            invocationContext: nil
        )
        let runtimeInputs: [String: CommandValue] = [
            "1.action": .string("review")
        ]

        let result = await CommandPipelineRunner.run(
            steps: try CommandPipelineRunner.bindRuntimeInputs(runtimeInputs, to: steps),
            snapshot: snapshot,
            readOutput: { _, field, value in value.field(field) },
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
        XCTAssertEqual(executedSteps[2].2[CommandParameterID.disposition], .string("pane-uuid-1"))
        XCTAssertEqual(executedSteps[2].2["uri"], .string("mosaico://infrastructure/?agent=delta-123-agy"))
        XCTAssertEqual(
            result.returnedValue?.field("uri")?.stringValue,
            "mosaico://infrastructure/?agent=delta-123-agy"
        )
    }

    func testNewViewDiscoveryUsesTheRegisteredWorkspaceCapability() throws {
        func discoverNewView(canCreate: Bool, mode: CommandInvocationMode) throws -> AppCommandDescriptor {
            try XCTUnwrap(CommandDiscovery.live(
                appCommands: [:], windowAvailable: true,
                capabilities: CommandMenuCapabilities(hasActiveWorkspace: true, hasNewView: canCreate),
                plugins: [], pipelines: [], excluding: [], mode: mode
            ).first { $0.id == CommandID.newView })
        }
        let unavailable = try discoverNewView(canCreate: false, mode: .interactive)
        XCTAssertFalse(unavailable.available)
        XCTAssertEqual(unavailable.unavailableReason, "Views unavailable in current workspace")
        let availableInteractive = try discoverNewView(canCreate: true, mode: .interactive)
        XCTAssertTrue(availableInteractive.available)
        XCTAssertNil(availableInteractive.unavailableReason)
        let programmaticUnavailable = try discoverNewView(canCreate: true, mode: .programmatic)
        XCTAssertFalse(programmaticUnavailable.available)
        XCTAssertEqual(
            programmaticUnavailable.unavailableReason,
            "New View requires interactive UI and cannot run programmatically"
        )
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
        XCTAssertEqual(byID[eligible.commandID]?.outputFields, BuiltInExecutableCommands.openURI.outputFields)
        let wire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(try XCTUnwrap(byID[eligible.commandID])))
        let fields = (wire as? [String: Any])?["output_fields"] as? [[String: Any]]
        XCTAssertEqual(fields?.first { $0["id"] as? String == "uri" }?["semantic_type"] as? String, "uri")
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
            readOutput: { _, field, value in value.field(field) },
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
        XCTAssertThrowsError(try OpenURIArguments([:]))
        XCTAssertThrowsError(try OpenURIArguments(["uri": .null]))
        XCTAssertThrowsError(try OpenURIArguments(["uri": .int(42)]))
        XCTAssertThrowsError(try OpenURIArguments([
            "uri": .string("/doc"),
            CommandParameterID.disposition: .string("new-tab:33%"),
        ]))
        XCTAssertEqual(
            try OpenURIArguments(["uri": .string("/doc"), CommandParameterID.disposition: .string("new-tab")]).explicitDisposition,
            .newTab
        )
        XCTAssertEqual(
            try OpenURIArguments([
                "uri": .string("/doc"),
                CommandParameterID.disposition: .string("split-right:320px"),
            ]).explicitDisposition,
            .splitRight(.pixels(320))
        )
        XCTAssertEqual(
            try OpenURIArguments([
                "uri": .string("/doc"),
                CommandParameterID.disposition: .string("split-right:25%"),
            ]).explicitDisposition,
            .splitRight(.fraction(0.25))
        )
        let paneID = UUID()
        XCTAssertEqual(
            try OpenURIArguments([
                "uri": .string("/doc"),
                CommandParameterID.disposition: .string("pane:\(paneID.uuidString.lowercased())"),
            ]).liveHandle,
            .pane(paneID)
        )
    }

    func testUnsavedOpenURICompositionIsNotReusableUntilSaved() {
        let arguments: [String: CommandValue] = [
            "uri": .string("https://example.com"),
            CommandParameterID.disposition: .string("split-right:40%"),
        ]
        let command = BuiltInExecutableCommands.openURI
        let session = LauncherCommandSession(
            commandID: command.id,
            title: command.title,
            parameterSummary: command.parameterSummary,
            parameters: command.parameters,
            boundArguments: arguments
        )
        XCTAssertNil(session.reusableTarget)
        XCTAssertEqual(session.makeSavedPipeline(title: "Open Ref").steps.first?.literalArguments, arguments)
    }

    func testResolveNewNoteWithNilFallbackAcceptsAbsoluteDirectoryAndRejectsRelativeOrEmpty() throws {
        let store = try makeCommandPipelineTestStore()
        let absResult = store.commandCatalog.resolveNewNote(
            boundArguments: [NewNoteCommandArgs.directory: .string("/project/bugs")],
            anchorScope: nil,
            fallbackDirectory: nil
        )
        if case .blank(let dir, _) = absResult {
            XCTAssertEqual(dir, "project/bugs")
        } else {
            XCTFail("Expected .blank for absolute directory, got \(absResult)")
        }

        let relResult = store.commandCatalog.resolveNewNote(
            boundArguments: [NewNoteCommandArgs.directory: .string("bugs")],
            anchorScope: nil,
            fallbackDirectory: nil
        )
        if case .unavailable = relResult {
            // Expected
        } else {
            XCTFail("Expected .unavailable for relative directory without anchor, got \(relResult)")
        }

        let emptyResult = store.commandCatalog.resolveNewNote(
            boundArguments: [:],
            anchorScope: nil,
            fallbackDirectory: nil
        )
        if case .unavailable = emptyResult {
            // Expected
        } else {
            XCTFail("Expected .unavailable when both directory and fallbackDirectory are nil, got \(emptyResult)")
        }
    }

    func testCompositeRejectsCommandsThatCannotUseItsCapturedContext() async throws {
        let store = try makeCommandPipelineTestStore()
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            switchGroup: { _ in },
            openSettings: {}
        )
        let catalog = WorkspaceCommandRouter.shared.commandPipelineCatalog(pluginHost: store.pluginHost)
        XCTAssertFalse(catalog.contains { $0.id == CommandID.saveNote })
        let newViewDescriptor = try XCTUnwrap(catalog.first { $0.id == CommandID.newView })
        XCTAssertTrue(newViewDescriptor.requiresInteractiveUI)
        XCTAssertEqual(newViewDescriptor.outputFields.map(\.id), ["path", "uri", "pane"])
        let draft = LauncherCommandSession(
            commandID: CommandID.saveNote, title: "Save Note", parameters: []
        )
        XCTAssertFalse(draft.canPipeNextStep(eligibleCommandIDs: Set(catalog.map(\.id))))
        let result = await workspace.executePipelineSteps(
            [
                CommandPipelineStep(commandID: CommandID.openURI),
                CommandPipelineStep(commandID: CommandID.saveNote),
            ],
            snapshot: .init(mode: .programmatic)
        )
        XCTAssertEqual(result, .unavailable(reason: "Step 2 uses a command that is unavailable for composition."))
        let interactiveInProgrammatic = await workspace.executePipelineSteps(
            [CommandPipelineStep(commandID: CommandID.newView)],
            snapshot: .init(mode: .programmatic)
        )
        XCTAssertEqual(
            interactiveInProgrammatic,
            .unavailable(reason: "New View requires interactive UI and cannot run programmatically")
        )
    }

    func testCommandPathOverridesBelongToTheirWorkspaceHosts() async throws {
        let first = try makeCommandPipelineTestStore()
        let second = try makeCommandPipelineTestStore()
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

    func testPipelineCannotContinueAfterItsSceneSwitchesWorkspace() async throws {
        let store = try makeCommandPipelineTestStore()
        let router = WorkspaceCommandRouter()
        let original = WorkspaceSceneCommandBridge()
        let replacement = WorkspaceSceneCommandBridge()
        let groupA = UUID()
        let groupB = UUID()
        original.commandPluginHost = store.pluginHost
        router.register(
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
            snapshot: .init(mode: .programmatic), workspaceSession: ObjectIdentifier(store.pluginHost), workspaceGroupID: groupA
        )
        let result = await router.dispatch(.command(id: CommandID.saveNote), input: input, sceneID: "scene")
        XCTAssertEqual(result, .unavailable(reason: "The workspace changed while the saved command was running."))
        XCTAssertFalse(didRun)
    }

    func testPipelineContinuesInItsWorkspaceAfterInvokingSceneCloses() async throws {
        let store = try makeCommandPipelineTestStore()
        let otherStore = try makeCommandPipelineTestStore()
        let router = WorkspaceCommandRouter()
        let original = WorkspaceSceneCommandBridge()
        let remaining = WorkspaceSceneCommandBridge()
        let unrelated = WorkspaceSceneCommandBridge()
        original.commandPluginHost = store.pluginHost
        remaining.commandPluginHost = store.pluginHost
        unrelated.commandPluginHost = otherStore.pluginHost
        let group = UUID()
        let token = router.register(
            sceneID: "original", dispatcher: original, capabilities: .init(),
            catalog: original, workspaceGroupID: { group }
        )
        router.register(
            sceneID: "remaining", dispatcher: remaining, capabilities: .init(),
            catalog: remaining, workspaceGroupID: { group }
        )
        router.register(
            sceneID: "unrelated", dispatcher: unrelated, capabilities: .init(),
            catalog: unrelated, workspaceGroupID: { group }
        )
        unrelated.dispatchHandler = { _, _ in
            XCTFail("An unrelated workspace received the continuation")
            return .failed(reason: "Wrong workspace")
        }
        let output = CommandValue.object(["path": .string("/renamed"), "annotation": .string("root")])
        var delivered = 0
        remaining.dispatchHandler = { target, input in
            XCTAssertEqual(target, .command(id: CommandID.saveNote))
            XCTAssertEqual(input.arguments["comment"], output)
            delivered += 1
            return .executed(output)
        }
        var continuation = CommandInvocationInput.programmatic(arguments: ["comment": output])
        continuation.pipelineExecution = CommandPipelineExecution(
            snapshot: .init(mode: .programmatic),
            workspaceSession: ObjectIdentifier(store.pluginHost),
            workspaceGroupID: group
        )
        continuation.pipelineStepIndex = 1
        router.unregister(sceneID: "original", token: token)
        let result = await router.dispatch(.command(id: CommandID.saveNote), input: continuation, sceneID: "original")
        XCTAssertEqual(result, .executed(output))
        XCTAssertEqual(delivered, 1)
    }

    func testPipelineFailureRollsBackPendingPane() async {
        let snapshot = CommandPipelineRunner.SnapshotContext(
            mode: .interactive, logicalPath: "/note", selection: nil, invocationContext: nil
        )
        let execution = CommandPipelineExecution(snapshot: snapshot)
        let controller = WorkspaceLayoutController(initialSelection: .empty)
        let originalTab = controller.activeTabID
        let existingPane = controller.activePaneID
        let steps: [CommandPipelineStep] = [
            CommandPipelineStep(
                commandID: CommandID.openURI,
                arguments: [CommandParameterID.disposition: .literal(.string(Disposition.backgroundTab.wireValue))]
            ),
            CommandPipelineStep(
                commandID: "plugin.mosaico.send-action",
                arguments: ["action": .literal(.string("review")), "agent": .literal(.string("agy"))]
            ),
        ]

        let result = await CommandPipelineRunner.run(
            steps: steps,
            snapshot: snapshot,
            readOutput: { _, _, _ in nil },
            executeStep: { idx, _, _, _ in
                if idx == 0 {
                    _ = controller.openOrReuseTargetPane(
                        selection: .pendingURI(title: "Waiting"),
                        target: .disposition(.backgroundTab),
                        availableSize: CGSize(width: 1200, height: 800)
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
            selection: .pendingURI(title: "Waiting"),
            target: .disposition(.splitRight),
            availableSize: CGSize(width: 1200, height: 800)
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
                CommandParameter(id: "action", placeholder: "action", kind: .entity),
                CommandParameter(id: "agent", placeholder: "agent", kind: .entity),
            ],
            outputFields: [
                PluginCommandOutputField(id: "uri", label: "Channel URI", semanticType: .uri),
                PluginCommandOutputField(id: "agent", label: "Agent", semanticType: .string),
            ],
            scope: "path",
            executionMode: "ui",
            source: "mac_app"
        )
        let upstream = mosaicoDesc.outputFields.map {
            PipelineUpstreamField(stepIndex: 0, commandTitle: mosaicoDesc.title, field: $0)
        }
        let openURIBindings = BuiltInExecutableCommands.openURI.matchingAutoBindings(from: upstream)
        XCTAssertEqual(openURIBindings["uri"], .output(stepIndex: 0, field: "uri"))
        XCTAssertNil(openURIBindings["width"], "Untyped .string parameters must never auto-bind")
        let conditionalFields = BuiltInExecutableCommands.openURI.outputFields.map {
            PipelineUpstreamField(stepIndex: 0, commandTitle: "Open", field: $0)
        }
        let conditionalBindings = BuiltInExecutableCommands.openURI.matchingAutoBindings(from: conditionalFields)
        XCTAssertEqual(conditionalBindings["uri"], .output(stepIndex: 0, field: "uri"))
        XCTAssertEqual(conditionalBindings[CommandParameterID.disposition], .output(stepIndex: 0, field: "pane"))

        let ranked = PipelineCommandChooser.rankPipeCandidates(
            [mosaicoDesc, BuiltInExecutableCommands.openURI],
            upstreamFields: upstream,
            query: ""
        )
        XCTAssertEqual(ranked.first?.descriptor.id, CommandID.openURI)
        XCTAssertEqual(ranked.count, 2, "Pipe ranking must not filter out non-matching commands")
    }

    func testOnlySavedCompositesHaveAReusableTarget() {
        let steps = [
            CommandBindingStep(commandID: CommandID.openURI, title: "Open", baseParameters: []),
            CommandBindingStep(commandID: CommandID.saveNote, title: "Save Note", baseParameters: []),
        ]
        let draft = LauncherCommandSession(steps: steps)
        XCTAssertNil(draft.reusableTarget)

        let saved = draft.makeSavedPipeline()
        let reopened = LauncherCommandSession(steps: steps, savedPipelineID: saved.id)
        XCTAssertEqual(reopened.reusableTarget, .pipeline(id: saved.id))
        XCTAssertNotEqual(reopened.makeSavedPipeline().id, saved.id)
    }

    func testPipelineCreationDirectoryResolvesTheInvokingPath() throws {
        let store = try makeCommandPipelineTestStore()
        store.edit("projects/spiti.md", text: "# Spiti")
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
        let store = try makeCommandPipelineTestStore()
        store.edit("projects/notes.md", text: "# Notes")
        XCTAssertEqual(store.resolveSelection(forDeepLinkPath: "/projects/notes", existingOnly: true), .note(path: "projects/notes.md"))
        XCTAssertNil(store.resolveSelection(forDeepLinkPath: "/projects/missing", existingOnly: true))
        guard case .newDraft = store.resolveSelection(forDeepLinkPath: "/projects/missing") else {
            return XCTFail("Expected normal deep-link navigation to allow a draft")
        }
    }

    func testSuppliedRuntimeInputsSurviveOpeningTheRemainingPrompt() throws {
        let command = BuiltInExecutableCommands.openURI
        let steps = [
            CommandPipelineStep(commandID: CommandID.openURI, arguments: [:]),
            CommandPipelineStep(commandID: CommandID.openURI, arguments: [:]),
        ]
        let prepared = try CommandPipelineRunner.bindRuntimeInputs(
            ["0.uri": .string("/first"), "1.disposition": .string("split-right")],
            to: steps
        )
        XCTAssertEqual(prepared[0].arguments["uri"], .literal(.string("/first")))
        XCTAssertEqual(prepared[1].arguments["disposition"], .literal(.string("split-right")))
        XCTAssertEqual(
            CommandPipeline.unboundRequiredSlots(in: prepared, descriptor: { _ in command }).map(\.stepIndex),
            [1]
        )
    }

    func testSavedPromptKeysSurvivePersistenceAndRegistryRename() throws {
        let command = BuiltInExecutableCommands.openURI
        let step0 = CommandPipelineStep(commandID: command.id, arguments: [:])
        let step1 = CommandPipelineStep(commandID: command.id, arguments: [:])
        let pipeline = CommandPipeline(title: "Open references", steps: [step0, step1])
        XCTAssertEqual(Set(pipeline.promptInputSchema { _ in command }.keys), ["0.uri", "1.uri"])

        let saved = pipeline.preparedForSaving(previous: nil)
        let data = try JSONEncoder().encode(saved)
        let reloaded = try JSONDecoder().decode(CommandPipeline.self, from: data)
        XCTAssertEqual(reloaded.commandID, saved.commandID)
        XCTAssertEqual(Set(reloaded.promptInputSchema { _ in command }.keys), ["0.uri", "1.uri"])
    }

    func testChangingAnActionPrunesDisappearedDynamicBindingWhilePreservingUpstreamOutputs() {
        let action = CommandParameter(id: "action", placeholder: "Action", kind: .entity, definesDynamicParameters: true)
        let prompt = CommandParameter(id: "ask_0", placeholder: "Question", kind: .text)
        var step = CommandBindingStep(
            commandID: "test.action",
            title: "Test Action",
            baseParameters: [action],
            pluginDynamicGroups: [DynamicParameterGroup(parentParameterID: "action", parameters: [prompt])],
            arguments: ["ask_0": .literal(.string("old")), "prior": .output(stepIndex: 0, field: "context")]
        )

        step.setLiteral(.string("example"), for: "action")
        step.applyDynamicGroup(nil, forSelectorID: "action")

        XCTAssertNil(step.arguments["ask_0"])
        XCTAssertEqual(step.arguments["prior"], .output(stepIndex: 0, field: "context"))
        XCTAssertTrue(step.isFullyBound)
    }

    func testChangingAStepInputDropsItsStaleAnswerAndValidatesOutputReferences() {
        let command = BuiltInExecutableCommands.openURI
        let prompt = CommandParameter(id: "ask_0", placeholder: "What should open?", kind: .text)
        var step = CommandPipelineStep(
            commandID: command.id,
            arguments: ["uri": .literal(.string("/first")), prompt.id: .literal(.string("Old answer"))]
        )
        CommandPipelineStep.setBinding(
            .literal(.string("/second")), for: "uri", in: &step.arguments,
            baseParameters: [
                CommandParameter(id: "uri", placeholder: "URI", kind: .text, definesDynamicParameters: true)
            ],
            pluginDynamic: [DynamicParameterGroup(parentParameterID: "uri", parameters: [prompt])]
        )
        XCTAssertEqual(
            CommandPipeline.validateBindings(in: [step], descriptor: { _ in command }),
            nil
        )
    }

    func testLiveCommandDiscoveryDoesNotInspectSavedStepSchemas() async throws {
        final class SchemaCountingPlugin: SpitiUIPlugin, PluginLauncherCommandProviding {
            let pluginID = "schema-counter"
            let displayName = "Schema Counter"
            var inspections = 0

            func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand] {
                [PluginLauncherCommand(
                    id: "run", title: "Count", systemImage: "command",
                    parameters: [CommandParameter(
                        id: "action", placeholder: "Action", kind: .entity, definesDynamicParameters: true
                    )],
                    perform: { _ in nil }
                )]
            }

            func dynamicParameters(
                for commandID: String, selectorParameterID: String, selectorValue: CommandValue,
                context: any PluginHostContext
            ) async -> DynamicParameterGroup {
                inspections += 1
                return DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: [
                    CommandParameter(id: "message", placeholder: "Message", kind: .text),
                ])
            }
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let plugin = SchemaCountingPlugin()
        let store = try WorkspaceStore(rootDirectory: directory, uiPlugins: [plugin])
        let bridge = WorkspaceSceneCommandBridge()
        bridge.commandPluginHost = store.pluginHost
        let router = WorkspaceCommandRouter()
        let scene = UUID().uuidString
        let token = router.register(
            sceneID: scene, dispatcher: bridge,
            capabilities: CommandMenuCapabilities(hasActiveWorkspace: true), catalog: bridge
        )
        defer { router.unregister(sceneID: scene, token: token) }

        let id = CommandID.plugin(pluginID: plugin.pluginID, commandID: "run")
        let inspectionsBeforeDiscovery = plugin.inspections
        let listed = router.listCommandDescriptors()
        XCTAssertTrue(listed.contains { $0.id == id })
        XCTAssertEqual(plugin.inspections, inspectionsBeforeDiscovery)
    }

    func testSavedCaptureAndOpenUsesTheCreatedNotesURIWithoutPrompting() async throws {
        let store = try makeCommandPipelineTestStore()
        #if targetEnvironment(macCatalyst)
        let pool = WorkspacePool(storageDirectory: store.markdownFolderURL.deletingLastPathComponent(), sharingEnabled: false)
        pool.registerPoolAppCommands()
        defer { withExtendedLifetime(pool) {} }
        #endif
        store.edit("projects/seed.md", text: "# Seed\n")
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            switchGroup: { _ in },
            openSettings: {}
        )
        let scene = UUID().uuidString
        var openedURI: CommandValue?
        workspace.commandBridge.dispatchHandler = { target, input in
            if target == .command(id: CommandID.openURI) {
                openedURI = input.arguments["uri"]
                XCTAssertTrue(store.paths.contains("projects/field-notes.md"))
            }
            return await workspace.dispatchCommandTargetAsync(target, input: input)
        }
        workspace.syncSceneRegistrations(sceneID: scene, capabilities: CommandMenuCapabilities(hasActiveWorkspace: true))
        defer {
            WorkspaceCommandRouter.shared.unregister(sceneID: scene, token: workspace.commandBridge.commandToken)
            store.pluginHost.unregisterScene(sceneID: scene, token: workspace.commandBridge.pluginToken)
        }

        let pipeline = CommandPipeline(title: "Capture and Open", steps: [
            CommandPipelineStep(commandID: CommandID.newNote),
            CommandPipelineStep(commandID: CommandID.openURI, arguments: ["uri": .output(stepIndex: 0, field: "uri")]),
        ])
        let savedPath = try WorkspaceCommandFileBridge.create(
            pipeline, descriptor: BuiltInExecutableCommands.descriptor(for:), in: store.notes
        )
        let before = Set(store.paths)

        let result = await workspace.dispatchCommandTargetAsync(
            .command(id: savedPath),
            input: .interactive(arguments: ["0.directory": .string("/projects"), "0.title": .string("Field notes")])
        )
        XCTAssertTrue(result.isExecuted, "\(result)")
        XCTAssertEqual(Set(store.paths).subtracting(before), ["projects/field-notes.md"])
        XCTAssertNotNil(openedURI)
        XCTAssertEqual(openedURI, result.returnedValue?.field("uri"))
        XCTAssertEqual(result.returnedValue?.field("path"), .string("/projects/field-notes"))
        XCTAssertFalse(workspace.launcherSession.isOpen)
    }

    func testSavedOpenUsesTheAnchoredNoteAfterItsPathIsReused() throws {
        let store = try makeCommandPipelineTestStore()
        store.edit("projects/trip.md", text: "# Original Trip")
        let pipeline = CommandPipeline(title: "Open Trip", steps: [
            CommandPipelineStep(commandID: CommandID.openURI, arguments: ["uri": .literal(.string("/projects/trip#summary"))]),
            CommandPipelineStep(commandID: CommandID.newNote, arguments: ["title": .literal(.string("/projects/trip"))]),
        ])
        let id = try WorkspaceCommandFileBridge.create(
            pipeline, descriptor: BuiltInExecutableCommands.descriptor(for:), in: store.notes
        )
        let before = try WorkspaceCommandFileBridge.read(id, from: store.notes, resolveBindings: true)
        XCTAssertEqual(before.steps.first?.arguments["uri"], .literal(.string("spiti://local/projects/trip?item=summary")))
        _ = try store.notes.moveNoteTree(
            sourceNotePath: "projects/trip.md", sourceDir: nil, isDirectory: false, destDir: "moved"
        )
        store.edit("projects/trip.md", text: "# Different Trip")
        let after = try WorkspaceCommandFileBridge.read(id, from: store.notes, resolveBindings: true)
        XCTAssertEqual(after.revision.revision, before.revision.revision)
        XCTAssertFalse(before.revision.matches(store.notes))
        XCTAssertEqual(after.steps.first?.arguments["uri"], .literal(.string("spiti://local/moved/trip?item=summary")))
        XCTAssertEqual(after.steps.last?.arguments["title"], .literal(.string("/projects/trip")))
    }

    func testLocalCommandFilePinPromptsAndRejectsAnEditedDefinition() async throws {
        let store = try makeCommandPipelineTestStore()
        store.edit("projects/trip.md", text: "# Trip\n")
        let focus = WorkspaceLayoutID(rawValue: "focus")
        try store.upsertLayout(
            WorkspaceLayoutDefinition(id: focus, order: 1, name: "Focus", icon: "🎯", rootPaths: ["/projects"], pinnedPaths: [])
        )
        let file = try store.notes.createCommandFile(
            operation: UUID().uuidString,
            body: #"{"title":"Focus Layout","steps":[{"number":4,"command":"layout.switch","bindings":{"disposition":{"kind":"literal","value":"new-window"}}}],"next_input_number":5}"#
        )
        let projectsTarget = SettingsPathTarget(scopePath: "/projects", isDirectory: true, displayTitle: "Projects")
        try store.setSharedPathPinnedCommands([file.path], for: projectsTarget)
        let pins = store.resolvedPinnedCommands(in: CanonicalLogicalPath("/projects/trip"))
        XCTAssertEqual(pins.map(\.commandID), [file.path])
        let pin = try XCTUnwrap(pins.first)
        XCTAssertEqual(store.commandCatalog.displayTitle(for: pin), "Focus Layout")

        var switched: [WorkspaceLayoutID] = []
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            switchGroup: { _ in },
            openSettings: {},
            openLayoutInNewWindow: { switched.append($0) }
        )
        let scene = UUID().uuidString
        workspace.commandBridge.dispatchHandler = { target, input in
            await workspace.dispatchCommandTargetAsync(target, input: input)
        }
        workspace.syncSceneRegistrations(sceneID: scene, capabilities: CommandMenuCapabilities(hasActiveWorkspace: true))
        defer {
            WorkspaceCommandRouter.shared.unregister(sceneID: scene, token: workspace.commandBridge.commandToken)
            store.pluginHost.unregisterScene(sceneID: scene, token: workspace.commandBridge.pluginToken)
        }

        let missing = await workspace.dispatchCommandTargetAsync(pin.target, input: .programmatic())
        XCTAssertEqual(missing, .failed(reason: "Missing required command inputs: 4.layout."))
        let prompt = await workspace.dispatchCommandTargetAsync(pin.target, input: .interactive())
        XCTAssertTrue(prompt.isExecuted, "\(prompt)")
        let session = try XCTUnwrap(workspace.launcherSession.presentation.commandSession)
        XCTAssertEqual(session.activeParameter?.id, LayoutSwitchArgs.layout)
        XCTAssertTrue(switched.isEmpty)
        var checkedPaths: [String] = []
        let subscription = store.settings.commandFileChangePublisher.sink { path in
            workspace.launcherSession.invalidateSavedCommand(at: path) { revision in
                checkedPaths.append(revision.path)
                return revision.matches(store.notes)
            }
        }
        defer { subscription.cancel() }

        store.edit("projects/other.md", text: "# Unrelated\n")
        store.settings.commandFileDidChange(at: "/.commands/another-command")
        XCTAssertTrue(workspace.launcherSession.isOpen)
        XCTAssertTrue(checkedPaths.isEmpty)

        let original = try WorkspaceCommandFileBridge.read(file.path, from: store.notes)
        store.settings.commandFileDidChange(at: file.path)
        XCTAssertTrue(workspace.launcherSession.isOpen, "A notice for the accepted revision must leave its prompt open")
        try WorkspaceCommandFileBridge.rename(original, to: "Deep Focus", in: store.notes)
        store.settings.commandFileDidChange(at: file.path)
        XCTAssertFalse(workspace.launcherSession.isOpen)
        XCTAssertEqual(checkedPaths, [file.path, file.path])
        XCTAssertThrowsError(try WorkspaceCommandFileBridge.rename(original, to: "Stale Title", in: store.notes))
        let updated = try WorkspaceCommandFileBridge.read(file.path, from: store.notes)
        XCTAssertEqual(updated.id, original.id)
        XCTAssertEqual(updated.steps.map(\.commandID), original.steps.map(\.commandID))
        XCTAssertEqual(updated.steps.map(\.inputNumber), original.steps.map(\.inputNumber))
        XCTAssertEqual(updated.steps.map(\.arguments), original.steps.map(\.arguments))
        XCTAssertEqual(store.commandCatalog.displayTitle(for: pin), "Deep Focus")
        var accepted = session.toPipelineSteps()
        accepted[0].arguments[LayoutSwitchArgs.layout] = .literal(.string(focus.rawValue))
        let stale = await workspace.executePipelineSteps(accepted, snapshot: try XCTUnwrap(session.snapshot))
        XCTAssertEqual(stale, .unavailable(reason: "The saved command changed. Run it again."))
        XCTAssertTrue(switched.isEmpty)
        let ready = await workspace.dispatchCommandTargetAsync(
            pin.target, input: .interactive(arguments: ["4.layout": .string(focus.rawValue)])
        )
        XCTAssertTrue(ready.isExecuted, "\(ready)")
        XCTAssertEqual(switched, [focus])
        try store.notes.deleteCommandFile(path: file.path, revision: updated.revision.revision)
        XCTAssertEqual(store.commandCatalog.displayTitle(for: pin), "Unavailable Saved Command")
        let deleted = await workspace.dispatchCommandTargetAsync(pin.target, input: .interactive())
        XCTAssertEqual(deleted, .staleTarget(label: "Saved command"))
        XCTAssertEqual(switched, [focus])
    }

    func testPipelineReadinessRejectsMissingAndUnknownInputsBeforeDispatch() async throws {
        let store = try makeCommandPipelineTestStore()
        #if targetEnvironment(macCatalyst)
        let pool = WorkspacePool(storageDirectory: store.markdownFolderURL.deletingLastPathComponent(), sharingEnabled: false)
        pool.registerPoolAppCommands()
        defer { withExtendedLifetime(pool) {} }
        #endif
        store.edit("projects/first.md", text: "# First\n")
        store.edit("projects/second.md", text: "# Second\n")
        let focus = WorkspaceLayoutID(rawValue: "focus")
        try store.upsertLayout(
            WorkspaceLayoutDefinition(id: focus, order: 1, name: "Focus", icon: "🎯", rootPaths: ["/projects"], pinnedPaths: [])
        )
        var openedLayouts: [WorkspaceLayoutID] = []
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            switchGroup: { _ in },
            openSettings: {},
            openLayoutInNewWindow: { openedLayouts.append($0) }
        )
        let scene = UUID().uuidString
        workspace.commandBridge.dispatchHandler = { target, input in
            await workspace.dispatchCommandTargetAsync(target, input: input)
        }
        workspace.syncSceneRegistrations(sceneID: scene, capabilities: CommandMenuCapabilities(hasActiveWorkspace: true))
        defer {
            WorkspaceCommandRouter.shared.unregister(sceneID: scene, token: workspace.commandBridge.commandToken)
            store.pluginHost.unregisterScene(sceneID: scene, token: workspace.commandBridge.pluginToken)
        }

        let pipeline = CommandPipeline(title: "Readiness test", steps: [
            CommandPipelineStep(commandID: CommandID.layoutSwitch, arguments: [
                LayoutSwitchArgs.layout: .literal(.string(focus.rawValue)),
                CommandParameterID.disposition: .literal(.string(Disposition.newWindow.wireValue)),
            ]),
            CommandPipelineStep(commandID: CommandID.openURI),
            CommandPipelineStep(commandID: CommandID.openURI),
        ])
        let savedPath = try WorkspaceCommandFileBridge.create(
            pipeline, descriptor: BuiltInExecutableCommands.descriptor(for:), in: store.notes
        )
        let projectsTarget = SettingsPathTarget(scopePath: "/projects", isDirectory: true, displayTitle: "Projects")
        try store.setSharedPathPinnedCommands([savedPath], for: projectsTarget)
        let pin = try XCTUnwrap(store.resolvedPinnedCommands(in: CanonicalLogicalPath("/projects/first")).first)
        let target = CommandTarget.command(id: savedPath)
        XCTAssertEqual(pin.target, target)
        let missing = await workspace.dispatchCommandTargetAsync(target, input: .programmatic())
        XCTAssertEqual(missing, .failed(reason: "Missing required command inputs: 1.uri, 2.uri."))
        let unknown = await workspace.dispatchCommandTargetAsync(
            target,
            input: .programmatic(arguments: [
                "1.uri": .string("/projects/first"),
                "2.uri": .string("/projects/second"),
                "2.unknown": .string("unrecognized"),
            ])
        )
        XCTAssertEqual(unknown, .failed(reason: "Unknown command input '2.unknown'."))
        XCTAssertTrue(openedLayouts.isEmpty)
        XCTAssertFalse(workspace.launcherSession.isOpen)

        let pinned = await workspace.dispatchCommandTargetAsync(pin.target, input: .interactive())
        XCTAssertTrue(pinned.isExecuted)
        var cancelled = try XCTUnwrap(workspace.launcherSession.presentation.commandSession)
        XCTAssertEqual(cancelled.activeStepIndex, 1)
        XCTAssertEqual(cancelled.activeParameter?.id, "uri")
        XCTAssertEqual(cancelled.commitTextParameter(value: ""), .noop)
        XCTAssertEqual(cancelled.activeStepIndex, 1)
        XCTAssertEqual(cancelled.commitTextParameter(value: "/projects/first"), .drilled)
        XCTAssertEqual(cancelled.activeStepIndex, 2)
        XCTAssertTrue(cancelled.isCollectingSavedCommandInput)
        workspace.launcherSession.presentation.commandSession = cancelled
        workspace.launcherSession.dismiss()
        XCTAssertFalse(workspace.launcherSession.isOpen)
        XCTAssertTrue(openedLayouts.isEmpty)

        var allowPrompt = CommandInvocationInput.programmatic()
        allowPrompt.allowPrompt = true
        let prompted = await workspace.dispatchCommandTargetAsync(target, input: allowPrompt)
        XCTAssertTrue(prompted.isExecuted)
        XCTAssertTrue(openedLayouts.isEmpty)
        var session = try XCTUnwrap(workspace.launcherSession.presentation.commandSession)
        XCTAssertEqual(session.snapshot?.mode, .programmatic)
        XCTAssertNil(session.snapshot?.logicalPath)
        XCTAssertNil(session.snapshot?.selection)
        XCTAssertEqual(session.activeStepIndex, 1)
        XCTAssertEqual(session.activeParameter?.id, "uri")
        XCTAssertNil(session.steps[1].literalArguments["uri"])
        XCTAssertEqual(session.commitTextParameter(value: ""), .noop)
        XCTAssertEqual(session.activeStepIndex, 1)
        XCTAssertEqual(session.commitTextParameter(value: "/projects/first"), .drilled)
        XCTAssertEqual(session.activeStepIndex, 2)
        XCTAssertEqual(session.steps[1].literalArguments["uri"], .string("/projects/first"))
        XCTAssertTrue(openedLayouts.isEmpty)
        XCTAssertEqual(session.commitTextParameter(value: "/projects/second"), .execute(refreshSelectorID: nil))
        let completed = await workspace.handleLauncherDispatch(.pipeline(
            steps: session.toPipelineSteps(), snapshot: session.snapshot, validate: true
        ))
        XCTAssertEqual(completed, .dismissed)
        XCTAssertEqual(openedLayouts, [focus])
    }

    func testOutputBindingCannotSelectADynamicSchema() {
        let selector = CommandParameter(id: "action", placeholder: "Action", kind: .entity, definesDynamicParameters: true)
        let action = ExecutableCommandDescriptor(
            id: "fixture.send", title: "Send", subtitle: nil, systemImage: "command",
            parameterSummary: nil, parameters: [selector], outputFields: [],
            scope: "window", executionMode: "ui", source: "mac_app"
        )
        let pipeline = CommandPipeline(title: "Output selector", steps: [
            CommandPipelineStep(commandID: CommandID.newNote),
            CommandPipelineStep(commandID: action.id, arguments: ["action": .output(stepIndex: 0, field: "uri")]),
        ])
        let error = pipeline.authoringError { id in
            id == action.id ? action : BuiltInExecutableCommands.descriptor(for: id)
        }
        XCTAssertEqual(error, "Step 2 requires an explicit value for 'Action' to determine its inputs.")
    }

    func testReorderedInputsKeepTheirNumbersAndReplacedOccurrencesRetireKeys() throws {
        let open = CommandPipelineStep(commandID: CommandID.openURI)
        let otherOpen = CommandPipelineStep(commandID: CommandID.openURI)
        let original = CommandPipeline(title: "Open", steps: [open, otherOpen]).preparedForSaving(previous: nil)
        let reordered = CommandPipeline(id: original.id, title: original.title, steps: [otherOpen, open])
            .preparedForSaving(previous: original)
        let bound = try CommandPipelineRunner.bindRuntimeInputs(
            ["0.uri": .string("/first"), "1.uri": .string("/second")], to: reordered.steps
        )
        XCTAssertEqual(bound.map { $0.arguments["uri"] }, [.literal(.string("/second")), .literal(.string("/first"))])

        let replacement = CommandPipelineStep(id: open.id, commandID: CommandID.layoutSwitch)
        let replaced = CommandPipeline(id: original.id, title: original.title, steps: [otherOpen, replacement])
            .preparedForSaving(previous: reordered)
        XCTAssertEqual(replaced.steps[1].runtimeInputKey(parameterID: "layout", stepIndex: 1), "2.layout")
        XCTAssertThrowsError(try CommandPipelineRunner.bindRuntimeInputs(["0.uri": .string("/stale")], to: replaced.steps)) {
            XCTAssertEqual($0.localizedDescription, "Unknown command input '0.uri'.")
        }
    }

    func testOptionalOutputBindingOmitsNullValueWithoutRollback() async {
        var rolledBack = false
        var receivedArgs: [String: CommandValue] = [:]
        let steps = [
            CommandPipelineStep(commandID: "step.source"),
            CommandPipelineStep(commandID: CommandID.openURI, arguments: [
                "uri": .output(stepIndex: 0, field: "uri"),
                CommandParameterID.disposition: .output(stepIndex: 0, field: "pane"),
            ]),
        ]
        let result = await CommandPipelineRunner.run(
            steps: steps,
            snapshot: .init(),
            readOutput: { _, field, value in value.field(field) },
            isOptionalParameter: { _, paramID in paramID == CommandParameterID.disposition },
            executeStep: { index, _, arguments, _ in
                if index == 0 {
                    return .executed(CommandOutputSchemas.workspaceObjectValue(path: "/a", uri: "spiti://local/a", pane: nil))
                }
                receivedArgs = arguments
                return .executed(arguments["uri"])
            },
            rollback: { rolledBack = true }
        )
        XCTAssertFalse(rolledBack)
        XCTAssertEqual(receivedArgs, ["uri": .string("spiti://local/a")])
        XCTAssertEqual(result, .executed(.string("spiti://local/a")))
    }

    func testRequiredOutputBindingFailsAndRollsBackOnNullValue() async {
        var rolledBack = false
        let steps = [
            CommandPipelineStep(commandID: "step.source"),
            CommandPipelineStep(commandID: "step.sink", arguments: [
                "pane": .output(stepIndex: 0, field: "pane"),
            ]),
        ]
        let result = await CommandPipelineRunner.run(
            steps: steps,
            snapshot: .init(),
            readOutput: { _, field, value in value.field(field) },
            isOptionalParameter: { _, _ in false },
            executeStep: { index, _, _, _ in
                if index == 0 {
                    return .executed(CommandOutputSchemas.workspaceObjectValue(path: "/a", uri: "spiti://local/a", pane: nil))
                }
                XCTFail("Sink must not run when required upstream output is null")
                return .executed(nil)
            },
            rollback: { rolledBack = true }
        )
        XCTAssertTrue(rolledBack)
        guard case .failed = result else { return XCTFail("Expected failure") }
    }

    func testPipelineCancellationReportsALateCompletionAndStopsLaterSteps() async {
        var rollbackCount = 0
        let started = expectation(description: "First handler started")
        var finish: CheckedContinuation<CommandDispatchResult, Never>?
        let execution = Task { @MainActor in
            await CommandPipelineRunner.run(
                steps: [CommandPipelineStep(commandID: "step.first"), CommandPipelineStep(commandID: "step.second")],
                snapshot: .init(),
                readOutput: { _, _, _ in nil },
                executeStep: { index, _, _, _ in
                    guard index == 0 else {
                        XCTFail("The second handler must not start after cancellation")
                        return .executed(nil)
                    }
                    return await withCheckedContinuation { continuation in
                        finish = continuation
                        started.fulfill()
                    }
                },
                rollback: { rollbackCount += 1 }
            )
        }
        await fulfillment(of: [started], timeout: 2)
        execution.cancel()
        guard let finish else { return XCTFail("The first handler did not start") }
        finish.resume(returning: .executed(.string("sent")))
        let result = await execution.value
        XCTAssertEqual(result, .failed(reason: "Pipeline cancelled after completing Step 1. Some changes may remain."))
        XCTAssertEqual(rollbackCount, 1)
    }

    func testTypedOutputFieldsCoverObjectCommandsAndKeepTogglesVoid() {
        let objectCommands: [(String, [String])] = [
            (CommandID.openURI, ["path", "uri", "pane"]),
            (CommandID.newNote, ["path", "uri", "pane"]),
            (CommandID.newTemplate, ["path", "uri", "pane"]),
            (CommandID.newContact, ["path", "uri", "pane"]),
            (CommandID.newView, ["path", "uri", "pane"]),
            (CommandID.back, ["path", "uri", "pane"]),
            (CommandID.forward, ["path", "uri", "pane"]),
            (CommandID.goHome, ["path", "uri", "pane"]),
            (CommandID.editorCreatePage, ["path", "uri", "pane"]),
            (CommandID.splitVertically, ["pane", "path", "uri"]),
            (CommandID.splitHorizontally, ["pane", "path", "uri"]),
            (CommandID.focusPaneLeft, ["pane", "path", "uri"]),
            (CommandID.newTab, ["tab", "pane"]),
            (CommandID.reopenClosedTab, ["tab", "pane", "path", "uri"]),
            (CommandID.previousTab, ["tab", "pane", "path", "uri"]),
            (CommandID.nextTab, ["tab", "pane", "path", "uri"]),
            (CommandID.selectTab1, ["tab", "pane", "path", "uri"]),
            (CommandID.newWindow, ["window"]),
            (CommandID.openFolder, ["window", "uri", "folder"]),
            (CommandID.layoutSwitch, ["layout", "name"]),
            (CommandID.layoutNew, ["layout", "name"]),
            (CommandID.layoutEditCurrent, ["layout", "name"]),
            (CommandID.editorAttachPhoto, ["attachment", "attachments", "path", "uri"]),
            (CommandID.editorTakePhoto, ["attachment", "attachments", "path", "uri"]),
            (CommandID.editorRecordVoiceNote, ["attachment", "attachments", "path", "uri"]),
            (CommandID.editorChooseFile, ["attachment", "attachments", "path", "uri"]),
            (CommandID.addDevice, ["uri"]),
        ]
        for (id, expectedFieldIDs) in objectCommands {
            let def = CommandRegistry.builtInsByID[id]
            XCTAssertNotNil(def, "Missing built-in definition for \(id)")
            XCTAssertEqual(def?.outputFields.map(\.id), expectedFieldIDs, "Unexpected outputFields for \(id)")
        }

        let voidCommands: [String] = [
            CommandID.editorToggleBold,
            CommandID.editorToggleBullet,
            CommandID.editorToggleChecklist,
            CommandID.editorHeading1,
            CommandID.editorHeading2,
            CommandID.editorHeading3,
            CommandID.editorBody,
            CommandID.editorToggleToolbar,
            CommandID.toggleSidebar,
            CommandID.toggleProperties,
            CommandID.toggleHiddenPaths,
            CommandID.focusLocationBar,
            CommandID.settings,
            CommandID.resetAllHotkeys,
            CommandID.launcher,
            CommandID.searchWorkspace,
            CommandID.close,
            CommandID.saveNote,
            CommandID.calendarToday,
            CommandID.layoutDeleteCurrent,
            CommandID.insertInlineView,
            CommandID.insertKanbanColumn,
        ]
        for id in voidCommands {
            let def = CommandRegistry.builtInsByID[id]
            XCTAssertNotNil(def, "Missing built-in definition for \(id)")
            XCTAssertEqual(def?.outputFields, [], "Toggle/UI command \(id) must remain Void")
        }
    }

    func testProgrammaticAdmissionRejectsInteractiveUICommands() async {
        let router = WorkspaceCommandRouter()
        let interactiveReason = CommandAdmission.modeUnavailableReason(
            forCommandID: CommandID.openFolder, mode: .programmatic, pluginHost: nil
        )
        XCTAssertNotNil(interactiveReason)
        XCTAssertNil(CommandAdmission.modeUnavailableReason(
            forCommandID: CommandID.openFolder, mode: .interactive, pluginHost: nil
        ))
        XCTAssertNotNil(router.preflightProgrammaticAdmission(for: .command(id: CommandID.newContact)))
        XCTAssertNil(router.preflightProgrammaticAdmission(for: .command(id: CommandID.newNote)))

        let interactivePipeline = CommandPipeline(title: "Interactive", steps: [
            CommandPipelineStep(commandID: CommandID.newNote),
            CommandPipelineStep(commandID: CommandID.newContact),
        ])
        let live = CommandDiscovery.live(
            appCommands: [:], windowAvailable: true,
            capabilities: CommandMenuCapabilities(hasActiveWorkspace: true, hasNewContact: true),
            plugins: [], pipelines: [interactivePipeline], excluding: [],
            mode: .programmatic
        )
        let byID = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
        XCTAssertEqual(byID[CommandID.newContact]?.available, false)
        XCTAssertEqual(byID[interactivePipeline.commandID]?.available, false)
        XCTAssertEqual(byID[CommandID.newNote]?.available, true)
    }

    func testOpaqueHandleTablePrunesOnLayoutControllerClose() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "a.md"))
        let firstPaneID = controller.activePaneID
        let firstHandle = controller.paneHandle(for: firstPaneID)
        XCTAssertNotNil(firstHandle)
        XCTAssertEqual(controller.paneHandle(for: firstPaneID), firstHandle)
        XCTAssertEqual(controller.findPane(matchingHandle: firstHandle!)?.paneID, firstPaneID)

        let secondTabID = controller.createTab(opening: .note(path: "b.md"))
        let secondTabHandle = controller.tabHandle(for: secondTabID)
        let secondPaneID = controller.activePaneID
        let secondPaneHandle = controller.paneHandle(for: secondPaneID)
        XCTAssertNotNil(secondTabHandle)
        XCTAssertNotNil(secondPaneHandle)

        XCTAssertTrue(controller.closeTab(id: secondTabID))
        XCTAssertNil(controller.tabHandles.key(forHandle: secondTabHandle!))
        XCTAssertNil(controller.paneHandles.key(forHandle: secondPaneHandle!))
    }

    func testPipelineCompositionStepBackUnwindsPipePickerAndTrailingAdHocStep() {
        let openURI = BuiltInExecutableCommands.openURI
        let newNote = BuiltInExecutableCommands.newNote
        guard var session = LauncherCommandSession.startingPipe(
            from: newNote,
            literalArguments: [:],
            snapshot: nil
        ) else {
            return XCTFail("Expected New Note to start piping")
        }
        XCTAssertTrue(session.isPickingNextPipeCommand)
        XCTAssertEqual(
            session.drillOut(),
            .stayedInSession(restoredSelection: session.defaultParameterListSelection())
        )
        XCTAssertFalse(session.isPickingNextPipeCommand)
        XCTAssertEqual(session.steps.count, 1)

        session.mode = .pipeCommandPicker
        session.appendPipedCommand(openURI)
        XCTAssertEqual(session.steps.count, 2)
        XCTAssertEqual(session.activeStepIndex, 1)
        XCTAssertEqual(session.steps[1].arguments["uri"], .output(stepIndex: 0, field: "uri"))
        XCTAssertEqual(session.steps[1].arguments[CommandParameterID.disposition], .output(stepIndex: 0, field: "pane"))

        session.mode = .parameterList
        let expectedStep0Row = LauncherCommandSession.parameterRowID(stepCount: 1, stepIndex: 0, parameterID: NewNoteCommandArgs.template)
        XCTAssertEqual(session.drillOut(), .stayedInSession(restoredSelection: expectedStep0Row))
        XCTAssertEqual(session.steps.count, 1, "Stepping back at step 1 parameterList removes trailing ad-hoc piped step")
        XCTAssertEqual(session.activeStepIndex, 0)
    }

    func testSavedPromptSelectionAdvancesAcrossSteps() {
        let prompt = CommandParameter(id: "name", placeholder: "Name", kind: .text, isOptional: false)
        let steps = ["first", "second"].map { id in
            CommandBindingStep(commandID: id, title: id, baseParameters: [prompt], arguments: [:])
        }
        var session = LauncherCommandSession(steps: steps, mode: .parameterValue(parameterID: "name", executeWhenReady: true))
        XCTAssertEqual(session.activeStepIndex, 0)
        XCTAssertEqual(session.commitTextParameter(value: "first"), .drilled)
        XCTAssertEqual(session.activeStepIndex, 1)
        XCTAssertEqual(session.activeParameter?.id, "name")
        XCTAssertEqual(session.commitTextParameter(value: "second"), .execute(refreshSelectorID: nil))
        XCTAssertTrue(session.isFullyBound)
        XCTAssertNil(session.activeParameter)
    }

    #if targetEnvironment(macCatalyst)
    func testHookAndCLICommandsDoNotInheritAnEditorSelection() async throws {
        let store = try makeCommandPipelineTestStore()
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
            sceneID: "default", paneID: workspace.layoutController.activePaneID,
            logicalPath: path, isActivePane: true, selectionProvider: { selection },
            toolbarModeProvider: { nil }, handleCommand: { _ in true }
        )
        XCTAssertEqual(store.pluginHost.editor.currentSelection, selection)

        let interactive = workspace.capturePipelineContext(.interactive(logicalPath: path))
        XCTAssertEqual(interactive.selection, selection)
        XCTAssertNotNil(interactive.sourcePaneID)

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

    func testOpenResolvesBareWebHostsBlankBrowserAndPromptsGenerically() async throws {
        let store = try makeCommandPipelineTestStore()
        store.edit("projects/folder/child.md", text: "# Child")
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            switchGroup: { _ in },
            openSettings: {}
        )

        // Bare web hosts & about:blank resolve to in-app browser
        let bareHost = await workspace.executeOpenURICommand(input: .interactive(arguments: ["uri": CommandValue.string("example.com")]))
        XCTAssertEqual(bareHost.returnedValue?.field("uri"), .string("https://example.com"))

        let localhost = await workspace.executeOpenURICommand(input: .interactive(arguments: ["uri": CommandValue.string("localhost:3000")]))
        XCTAssertEqual(localhost.returnedValue?.field("uri"), .string("http://localhost:3000"))

        let blank = await workspace.executeOpenURICommand(input: .interactive(arguments: ["uri": CommandValue.string("about:blank")]))
        XCTAssertEqual(blank.returnedValue?.field("uri"), .string("about:blank"))

        // Relative paths and dotted folder paths are never hijacked as https:// web URLs
        XCTAssertNil(OpenableWorkspaceAddress.bareWebAddress(from: "./sibling"))
        XCTAssertNil(OpenableWorkspaceAddress.bareWebAddress(from: "../parent"))
        XCTAssertNil(OpenableWorkspaceAddress.bareWebAddress(from: "workout.md/notes"))

        // Open declares disposition as an ordinary optional CommandParameter with semanticType .disposition
        let dispParam = try XCTUnwrap(BuiltInExecutableCommands.openURI.parameters.first { $0.id == CommandParameterID.disposition })
        XCTAssertEqual(dispParam.semanticType, .disposition)
        XCTAssertTrue(dispParam.isOptional)

        // Open is oblivious to whether a local path already exists or is new (on Mac and iOS)
        let newPath = await workspace.executeOpenURICommand(input: .interactive(arguments: ["uri": CommandValue.string("/path1/some-non-existent-path")]))
        XCTAssertTrue(newPath.isExecuted)
        XCTAssertEqual(newPath.returnedValue?.field("uri"), .string("/path1/some-non-existent-path"))

        let ownerlessFolder = await workspace.executeOpenURICommand(input: .interactive(arguments: ["uri": CommandValue.string("/projects/folder")]))
        XCTAssertTrue(ownerlessFolder.isExecuted)

        // Missing required URI fails directly (even with split disposition or new-window) — no orphan pendingURI pane
        let emptyNewTab = await workspace.executeOpenURICommand(input: .interactive(arguments: [CommandParameterID.disposition: .string("new-tab")]))
        XCTAssertFalse(emptyNewTab.isExecuted)
        let emptyWithSplit = await workspace.executeOpenURICommand(input: .interactive(arguments: [CommandParameterID.disposition: .string("split-right:33%")]))
        XCTAssertFalse(emptyWithSplit.isExecuted)
        let emptyNewWindow = await workspace.executeOpenURICommand(input: .interactive(arguments: [CommandParameterID.disposition: .string("new-window")]))
        XCTAssertFalse(emptyNewWindow.isExecuted)

        // Interactive dispatch without required URI jumps directly to single missing URI parameter and stores disposition
        let dispatcher = workspace.makeCommandDispatcher()
        let promptNewTab = await dispatcher.dispatchOpenURICommand(.interactive(arguments: [CommandParameterID.disposition: .string("new-tab")]), canPrompt: true)
        XCTAssertTrue(promptNewTab.isExecuted)
        XCTAssertTrue(workspace.launcherSession.isOpen)
        XCTAssertEqual(workspace.launcherSession.presentation.commandSession?.activeStep.arguments[CommandParameterID.disposition], .literal(.string("new-tab")))
        XCTAssertEqual(workspace.launcherSession.presentation.commandSession?.mode, .parameterValue(parameterID: OpenURIArguments.Parameter.uri.rawValue, executeWhenReady: true))
        XCTAssertEqual(workspace.launcherSession.presentation.commandSession?.activeParameter?.id, OpenURIArguments.Parameter.uri.rawValue)
        workspace.launcherSession.dismiss()

        // spiti run decodes disposition inside arguments (zero top-level disposition field)
        let runJSON = #"{"command":"run","params":{"id":"workspace.open-uri","arguments":{"uri":"/path1/new","disposition":"split-right"}}}"#
        let decodedRun = try JSONDecoder().decode(MacAppCommand.self, from: Data(runJSON.utf8))
        if case .run(let runCmd) = decodedRun {
            XCTAssertEqual(runCmd.arguments[CommandParameterID.disposition], .string("split-right"))
        } else {
            XCTFail("Expected .run command")
        }
    }

    func testRemovedBuiltInOverridesAreMarkedStaleAndExcludedFromShortcutsAndConflicts() throws {
        let store = try makeCommandPipelineTestStore()
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            switchGroup: { _ in },
            openSettings: {}
        )
        let suiteName = "spiti-removed-builtins-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let keymap = KeymapStore(defaults: defaults, isMac: true)
        let binding = HotkeyBinding(key: .character("t"), modifiers: [.command, .option])
        keymap.setBinding(binding, for: .command(id: "tabs.new-browser"), title: "New Browser Tab")
        keymap.setBinding(HotkeyBinding(key: .character("o"), modifiers: [.command, .option]), for: .command(id: "window.open-in-new"), title: "Open in New Window")

        XCTAssertTrue(keymap.customShortcutEntries.isEmpty)
        XCTAssertNil(keymap.conflict(for: binding, assigningTo: .command(id: CommandID.openURI)))

        let catalog = WorkspaceCommandCatalog(dispatcher: workspace.makeCommandDispatcher())
        XCTAssertTrue(catalog.resolveCatalogInfo(for: .command(id: "tabs.new-browser")).isStale)
        XCTAssertTrue(catalog.resolveCatalogInfo(for: .command(id: "window.open-in-new")).isStale)
    }

    func testBuiltInObjectCommandsEmitTypedOutputFieldsAndPureTogglesStayVoid() throws {
        let expectedObjectCommandFields: [String: [String]] = [
            CommandID.newNote: ["path", "uri", "pane"],
            CommandID.newTemplate: ["path", "uri", "pane"],
            CommandID.newContact: ["path", "uri", "pane"],
            CommandID.newView: ["path", "uri", "pane"],
            CommandID.openURI: ["path", "uri", "pane"],
            CommandID.goHome: ["path", "uri", "pane"],
            CommandID.back: ["path", "uri", "pane"],
            CommandID.forward: ["path", "uri", "pane"],
            CommandID.splitVertically: ["pane", "path", "uri"],
            CommandID.splitHorizontally: ["pane", "path", "uri"],
            CommandID.focusPaneLeft: ["pane", "path", "uri"],
            CommandID.focusPaneRight: ["pane", "path", "uri"],
            CommandID.focusPaneUp: ["pane", "path", "uri"],
            CommandID.focusPaneDown: ["pane", "path", "uri"],
            CommandID.newTab: ["tab", "pane"],
            CommandID.reopenClosedTab: ["tab", "pane", "path", "uri"],
            CommandID.previousTab: ["tab", "pane", "path", "uri"],
            CommandID.nextTab: ["tab", "pane", "path", "uri"],
            CommandID.newWindow: ["window"],
            CommandID.openFolder: ["window", "uri", "folder"],
            CommandID.addDevice: ["uri"],
            CommandID.layoutNew: ["layout", "name"],
            CommandID.layoutEditCurrent: ["layout", "name"],
            CommandID.layoutSwitch: ["layout", "name"],
            CommandID.editorCreatePage: ["path", "uri", "pane"],
            CommandID.editorAttachPhoto: ["attachment", "attachments", "path", "uri"],
            CommandID.editorTakePhoto: ["attachment", "attachments", "path", "uri"],
            CommandID.editorRecordVoiceNote: ["attachment", "attachments", "path", "uri"],
            CommandID.editorChooseFile: ["attachment", "attachments", "path", "uri"],
        ]
        for (commandID, fieldIDs) in expectedObjectCommandFields {
            let def = try XCTUnwrap(CommandRegistry.builtInsByID[commandID], "Missing built-in \(commandID)")
            let desc = def.executableDescriptor()
            XCTAssertTrue(desc.producesOutput, "\(commandID) must declare typed outputFields")
            XCTAssertEqual(desc.outputFields.map(\.id), fieldIDs, "Unexpected outputFields for \(commandID)")
        }
        for tabCommandID in CommandID.numberedTabIDs {
            let desc = try XCTUnwrap(CommandRegistry.builtInsByID[tabCommandID]?.executableDescriptor())
            XCTAssertEqual(desc.outputFields.map(\.id), ["tab", "pane", "path", "uri"], "Unexpected outputFields for \(tabCommandID)")
        }

        let expectedVoidCommands: [String] = [
            CommandID.saveNote,
            CommandID.settings,
            CommandID.resetAllHotkeys,
            CommandID.close,
            CommandID.launcher,
            CommandID.focusLocationBar,
            CommandID.toggleSidebar,
            CommandID.toggleProperties,
            CommandID.toggleHiddenPaths,
            CommandID.calendarToday,
            CommandID.layoutDeleteCurrent,
            CommandID.editorToggleBold,
            CommandID.editorToggleBullet,
            CommandID.editorToggleChecklist,
            CommandID.editorHeading1,
            CommandID.editorHeading2,
            CommandID.editorHeading3,
            CommandID.editorBody,
            CommandID.editorToggleToolbar,
        ]
        for commandID in expectedVoidCommands {
            let def = try XCTUnwrap(CommandRegistry.builtInsByID[commandID], "Missing built-in \(commandID)")
            let desc = def.executableDescriptor()
            XCTAssertFalse(desc.producesOutput, "\(commandID) is a pure UI/format toggle and must remain Void")
            XCTAssertTrue(desc.outputFields.isEmpty)
        }
    }

    func testBuiltInObjectCommandsReturnPopulatedTypedOutputsAndPruneClosedHandles() async throws {
        let store = try makeCommandPipelineTestStore()
        store.edit("home.md", text: "# Home\n")
        store.edit("notes/first.md", text: "# First\n")
        try store.setStartPage(logicalPath: "/home")
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            switchGroup: { _ in },
            openSettings: {}
        )

        let goHome = await workspace.dispatchCommandTargetAsync(.command(id: CommandID.goHome), input: .interactive())
        XCTAssertTrue(goHome.isExecuted)
        XCTAssertEqual(goHome.returnedValue?.field("path"), .string("/home"))
        XCTAssertNotNil(goHome.returnedValue?.field("uri")?.stringValue)
        XCTAssertNotNil(goHome.returnedValue?.field("pane")?.stringValue)

        let newTab = await workspace.dispatchCommandTargetAsync(.command(id: CommandID.newTab), input: .programmatic())
        XCTAssertTrue(newTab.isExecuted)
        let tabHandle = try XCTUnwrap(newTab.returnedValue?.field("tab")?.stringValue)
        let tabPaneHandle = try XCTUnwrap(newTab.returnedValue?.field("pane")?.stringValue)
        XCTAssertTrue(tabHandle.hasPrefix("tab:"))
        XCTAssertTrue(tabPaneHandle.hasPrefix("pane:"))

        // Verify opaque tab/pane handle allocation and pruning when tabs close
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "home.md"))
        let createdTabID = controller.createTab(opening: .note(path: "notes/first.md"))
        let createdPaneID = controller.activePaneID
        let liveTabHandle = try XCTUnwrap(controller.tabHandle(for: createdTabID))
        let livePaneHandle = try XCTUnwrap(controller.paneHandle(for: createdPaneID))
        XCTAssertEqual(controller.tabHandles.key(forHandle: liveTabHandle), createdTabID)
        XCTAssertEqual(controller.findPane(matchingHandle: livePaneHandle)?.paneID, createdPaneID)

        controller.closeTab(id: createdTabID)
        XCTAssertNil(controller.tabHandles.key(forHandle: liveTabHandle))
        XCTAssertNil(controller.findPane(matchingHandle: livePaneHandle))

        let layoutSwitch = await workspace.dispatchCommandTargetAsync(
            .command(id: CommandID.layoutSwitch),
            input: .interactive(arguments: [LayoutSwitchArgs.layout: .string(WorkspaceLayoutID.default.rawValue)])
        )
        XCTAssertTrue(layoutSwitch.isExecuted)
        XCTAssertEqual(layoutSwitch.returnedValue?.field("layout"), .string(WorkspaceLayoutID.default.rawValue))

        // layout.switch with disposition=new-window launches a new window for the requested layout
        let workID = WorkspaceLayoutID(rawValue: "work")
        try store.upsertLayout(
            WorkspaceLayoutDefinition(id: workID, order: 1, name: "Work", icon: "💼", rootPaths: ["/notes"], pinnedPaths: [])
        )
        var openedLayoutInWindow: WorkspaceLayoutID?
        let windowWorkspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .workspace(UUID()),
            switchGroup: { _ in },
            openSettings: {},
            openLayoutInNewWindow: { openedLayoutInWindow = $0 }
        )
        let layoutNewWin = await windowWorkspace.dispatchCommandTargetAsync(
            .command(id: CommandID.layoutSwitch),
            input: .interactive(arguments: [
                LayoutSwitchArgs.layout: .string(workID.rawValue),
                CommandParameterID.disposition: .string(Disposition.newWindow.wireValue),
            ])
        )
        XCTAssertTrue(layoutNewWin.isExecuted)
        XCTAssertEqual(openedLayoutInWindow, workID)

        // Full Disposition with split size threads cleanly through goHome and newNote
        let homeSplit = await workspace.dispatchCommandTargetAsync(
            .command(id: CommandID.goHome),
            input: .interactive(arguments: [
                CommandParameterID.disposition: .string(Disposition.splitRight(.fraction(0.30)).wireValue),
            ])
        )
        XCTAssertTrue(homeSplit.isExecuted)
        let noteSplit = await workspace.dispatchCommandTargetAsync(
            .command(id: CommandID.newNote),
            input: .interactive(arguments: [
                NewNoteCommandArgs.directory: .string("/notes"),
                CommandParameterID.disposition: .string(Disposition.splitRight(.pixels(360)).wireValue),
            ])
        )
        XCTAssertTrue(noteSplit.isExecuted)

        let toggleSidebar = await workspace.dispatchCommandTargetAsync(.command(id: CommandID.toggleSidebar), input: .interactive())
        XCTAssertTrue(toggleSidebar.isExecuted)
        XCTAssertNil(toggleSidebar.returnedValue)
    }

    func testLauncherPipeCompositionChainsAutoBindingsAndUnwindsCleanly() async throws {
        let newNoteDesc = BuiltInExecutableCommands.newNote
        let openDesc = BuiltInExecutableCommands.openURI
        var session = try XCTUnwrap(
            LauncherCommandSession.startingPipe(
                from: newNoteDesc,
                literalArguments: [
                    NewNoteCommandArgs.directory: .string("/notes"),
                    CommandParameterID.disposition: .string(Disposition.splitRight.wireValue),
                ],
                snapshot: nil
            )
        )
        XCTAssertEqual(session.steps.count, 1)
        XCTAssertTrue(session.isPickingNextPipeCommand)
        XCTAssertEqual(session.steps[0].arguments[CommandParameterID.disposition], .literal(.string("split-right")))

        let upstream = session.upstreamFields(before: 1)
        let bindings = openDesc.matchingAutoBindings(from: upstream)
        XCTAssertEqual(bindings[OpenURIArguments.Parameter.uri.rawValue], CommandStepArgument.output(stepIndex: 0, field: "uri"))

        // Unwinding from pipe step picker returns cleanly to Step 0
        XCTAssertEqual(
            session.drillOut(),
            .stayedInSession(restoredSelection: session.defaultParameterListSelection())
        )
        XCTAssertEqual(session.steps.count, 1)
        XCTAssertEqual(session.activeStepIndex, 0)
        XCTAssertFalse(session.isPickingNextPipeCommand)

        // SingleShotAction resolves once and ignores subsequent resolve/cancel calls
        let action = SingleShotAction<String>()
        action.resolve("first")
        action.resolve("second")
        action.cancel()
        let value = await action.value()
        XCTAssertEqual(value, "first")

        let cancelled = SingleShotAction<String>()
        cancelled.cancel()
        cancelled.resolve("late")
        let cancelledValue = await cancelled.value()
        XCTAssertNil(cancelledValue)
    }

    func testInterrogateRegressionsSceneRegistrationAdmissionAndEditorBarrier() async throws {
        // 1. waitForNewRegisteredScene finds a newly registered scene even when it has not been marked foreground-active
        let router = WorkspaceCommandRouter()
        final class DummyDispatcher: WorkspaceCommandDispatcher, CommandTargetCatalog {
            func dispatch(_ target: CommandTarget, input: CommandInvocationInput) async -> CommandDispatchResult {
                .executed(nil)
            }
            func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
                ResolvedCommandTargetInfo(title: "Dummy", subtitle: nil, systemImage: "command", isStale: false)
            }
        }
        let d1 = DummyDispatcher()
        let d2 = DummyDispatcher()
        let scene1 = "test-scene-1-\(UUID().uuidString)"
        let scene2 = "test-scene-2-\(UUID().uuidString)"
        let t1 = router.register(sceneID: scene1, dispatcher: d1, capabilities: CommandMenuCapabilities(hasActiveWorkspace: true), catalog: d1)
        defer { router.unregister(sceneID: scene1, token: t1) }
        let reqID = UUID()
        let waiter = Task { @MainActor in
            await router.waitForNewWindowRequest(reqID, timeout: .milliseconds(500))
        }
        try? await Task.sleep(for: .milliseconds(25))
        let t2 = router.register(sceneID: scene2, dispatcher: d2, capabilities: CommandMenuCapabilities(hasActiveWorkspace: true), catalog: d2, newWindowRequestID: reqID)
        defer { router.unregister(sceneID: scene2, token: t2) }
        let discovered = await waiter.value
        XCTAssertEqual(discovered, scene2)

        // 2. Modal sheet insertion commands require interactive UI and are rejected programmatically
        XCTAssertNotNil(CommandAdmission.modeUnavailableReason(forCommandID: CommandID.insertInlineView, mode: .programmatic, pluginHost: nil))
        XCTAssertNotNil(CommandAdmission.modeUnavailableReason(forCommandID: CommandID.insertKanbanColumn, mode: .programmatic, pluginHost: nil))

        // 3. ActiveEditorTarget.waitUntilReady(logicalPath:) does not match outgoing note A when waiting for note B
        let editorTarget = ActiveEditorTarget()
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        editorTarget.register(session: session, logicalPath: "/note-a")
        let wrongNoteReady = await editorTarget.waitUntilReady(logicalPath: "/note-b", timeout: .milliseconds(50))
        XCTAssertFalse(wrongNoteReady)
        editorTarget.updateLogicalPath("/note-b", for: session)
        let rightNoteReady = await editorTarget.waitUntilReady(logicalPath: "/note-b", timeout: .milliseconds(200))
        XCTAssertTrue(rightNoteReady)

        // 4. performCreatePage resolves nil promptly when no prose/checklist creation occurs (no hang)
        let createdPage = await editorTarget.performCreatePage()
        XCTAssertNil(createdPage)
    }

    #endif

    func testOpenResolvesMissingAndExistingPathsCrossPlatform() async throws {
        let store = try makeCommandPipelineTestStore()
        store.edit("projects/folder/child.md", text: "# Child")
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .legacyRoot,
            switchGroup: { _ in },
            openSettings: {}
        )
        let missing = await workspace.executeOpenURICommand(input: .interactive(arguments: ["uri": CommandValue.string("/path1/some-non-existent-path")]))
        XCTAssertTrue(missing.isExecuted, "Expected missing local path to open: \(missing)")
        let spitiMissing = await workspace.executeOpenURICommand(input: .interactive(arguments: ["uri": CommandValue.string("spiti://local/path1/some-non-existent-path")]))
        XCTAssertTrue(spitiMissing.isExecuted, "Expected missing spiti:// path to open: \(spitiMissing)")
        let folder = await workspace.executeOpenURICommand(input: .interactive(arguments: ["uri": CommandValue.string("/projects/folder")]))
        XCTAssertTrue(folder.isExecuted, "Expected folder path to open: \(folder)")
    }

    // MARK: - Spec 066: Uniform Primitives, CommandParameterBindingEngine, URI Relocation & O(1) Routing

    func testParameterTypeRegistryPrecedencePruningAndDisplayTitles() {
        let registry = ParameterTypeRegistry.shared
        let baseParams: [CommandParameter] = [
            .disposition(capabilities: .allPaneTargets(default: .currentPane)),
            CommandParameter(id: "action", placeholder: "Action", kind: .entity, definesDynamicParameters: true),
            CommandParameter(id: "shared_id", placeholder: "Base Shared", kind: .text),
        ]
        let pluginGroups: [DynamicParameterGroup] = [
            DynamicParameterGroup(
                parentParameterID: "action",
                parameters: [
                    // Collides with base `shared_id` — `.base` must win over `.pluginDynamic`.
                    CommandParameter(id: "shared_id", placeholder: "Plugin Shared", kind: .text),
                    CommandParameter(id: "ask_0", placeholder: "Prompt", kind: .text),
                ]
            ),
        ]

        let initialSchema = registry.resolveSchema(base: baseParams, pluginDynamic: pluginGroups)
        XCTAssertEqual(initialSchema.provenance(for: "shared_id"), .base)
        XCTAssertEqual(initialSchema.provenance(for: "ask_0"), .pluginDynamic(parentID: "action"))

        // Mutating `action` when its plugin group disappears prunes `ask_0` while preserving base `shared_id`.
        let nextSchema = registry.resolveSchema(base: baseParams, pluginDynamic: [])
        let initialBindings: [String: CommandValue] = [
            CommandParameterID.disposition: .string(Disposition.splitRight(.fraction(0.33)).wireValue),
            "action": .string("check"),
            "shared_id": .string("keep-me"),
            "ask_0": .string("Is this valid?"),
        ]
        let mutated = registry.mutateBinding(
            bindings: initialBindings,
            set: .string("ping"),
            for: "action",
            previousSchema: initialSchema,
            nextSchema: nextSchema
        )
        XCTAssertNil(mutated["ask_0"])
        XCTAssertEqual(mutated["shared_id"], .string("keep-me"))
        XCTAssertEqual(
            registry.displayTitle(for: .disposition, value: .string(Disposition.newTab.wireValue)),
            "New Tab"
        )
        XCTAssertEqual(
            registry.displayTitle(for: .disposition, value: .string("split-right:33%")),
            "Split Right · 33%"
        )
    }

    func testCommandParameterBindingEngineTypeOwnedEditsSkipPluginProvidersAndCoalesce() async {
        let baseParams: [CommandParameter] = [
            .disposition(capabilities: .allPaneTargets(default: .currentPane)),
            CommandParameter(id: "action", placeholder: "Action", kind: .entity, definesDynamicParameters: true),
        ]
        var pluginSchemaCalls = 0
        var pluginCompletionCalls = 0
        let coalescer = ParameterRefreshCoalescer()
        let sessionID = UUID()
        let editor = CommandParameterBindingEngine(
            editorSessionID: sessionID,
            step: CommandBindingStep(
                commandID: "plugin.test.action",
                title: "Action",
                baseParameters: baseParams
            ),
            workspaceID: "test-ws",
            coalescer: coalescer,
            dynamicSchemaProvider: { _, _, _, _ in
                pluginSchemaCalls += 1
                return DynamicParameterGroup(parentParameterID: "action", parameters: [])
            },
            completionProvider: { _, _, _, _, _ in
                pluginCompletionCalls += 1
                return []
            }
        )

        // Editing `.disposition` and loading its completions invokes zero plugin provider calls.
        editor.setLiteral(.string(Disposition.splitRight(.fraction(0.33)).wireValue), for: CommandParameterID.disposition)
        editor.loadCompletions(for: CommandParameterID.disposition, query: "")
        XCTAssertEqual(pluginSchemaCalls, 0)
        XCTAssertEqual(pluginCompletionCalls, 0)
        XCTAssertEqual(editor.literalArguments[CommandParameterID.disposition], .string("split-right:33%"))
        XCTAssertFalse((editor.completionsByParameterID[CommandParameterID.disposition] ?? []).isEmpty)

        // Switching disposition to new-tab replaces the single token without touching plugins.
        editor.setLiteral(.string(Disposition.newTab.wireValue), for: CommandParameterID.disposition)
        XCTAssertEqual(editor.literalArguments[CommandParameterID.disposition], .string("new-tab"))
        XCTAssertEqual(pluginSchemaCalls, 0)

        // Coalescer cancels cleanly on session retirement and CancellationFlag updates.
        let flag = CancellationFlag()
        XCTAssertFalse(flag.isCancelled)
        flag.cancel()
        XCTAssertTrue(flag.isCancelled)
        coalescer.retire(editorSessionID: sessionID)
    }

    func testSavedLauncherOpenCommandUpdatesLauncherInPlaceAndBareLauncherToggles() async throws {
        let store = try makeCommandPipelineTestStore()
        store.edit("projects/spiti.md", text: "# Spiti+\n")
        try store.reload()
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .workspace(UUID()),
            switchGroup: { _ in },
            openSettings: {}
        )
        let sceneID = "test-launcher-open-\(UUID().uuidString)"
        workspace.commandBridge.dispatchHandler = { target, input in
            await workspace.dispatchCommandTargetAsync(target, input: input)
        }
        workspace.syncSceneRegistrations(
            sceneID: sceneID,
            capabilities: CommandMenuCapabilities(hasActiveWorkspace: true)
        )
        defer {
            WorkspaceCommandRouter.shared.unregister(sceneID: sceneID, token: workspace.commandBridge.commandToken)
            store.pluginHost.unregisterScene(sceneID: sceneID, token: workspace.commandBridge.pluginToken)
        }

        // Bare launcher.open toggles open then dismissed.
        XCTAssertFalse(workspace.launcherSession.isOpen)
        let firstOpen = await workspace.dispatchCommandTargetAsync(.command(id: CommandID.launcher), input: .interactive())
        XCTAssertTrue(firstOpen.isExecuted)
        XCTAssertTrue(workspace.launcherSession.isOpen)
        let secondToggle = await workspace.dispatchCommandTargetAsync(.command(id: CommandID.launcher), input: .interactive())
        XCTAssertTrue(secondToggle.isExecuted)
        XCTAssertFalse(workspace.launcherSession.isOpen)

        // Parameterized saved launcher.open command keeps launcher open and updates in place.
        let savedLauncher = CommandPipeline(
            title: "Spiti Notes",
            steps: [
                CommandPipelineStep(
                    commandID: CommandID.launcher,
                    arguments: [
                        LauncherCommandArgs.tab: .literal(.string(LauncherTab.paths.wireValue)),
                        LauncherCommandArgs.scope: .literal(.string("/projects/spiti")),
                        LauncherCommandArgs.query: .literal(.string("spec")),
                    ]
                )
            ]
        )
        let savedPath = try WorkspaceCommandFileBridge.create(
            savedLauncher, descriptor: BuiltInExecutableCommands.descriptor(for:), in: store.notes
        )

        // Open launcher first, then invoke the saved launcher.open command in place.
        workspace.launcherSession.open(LauncherPresentationState(tab: .recent, pathScope: nil, query: ""))
        let tokenBefore = workspace.launcherSession.presentation.selectionToken
        let runSaved = await workspace.dispatchCommandTargetAsync(.command(id: savedPath), input: .interactive())
        XCTAssertTrue(runSaved.isExecuted)
        XCTAssertTrue(workspace.launcherSession.isOpen)
        XCTAssertNotEqual(workspace.launcherSession.presentation.selectionToken, tokenBefore)
        XCTAssertEqual(workspace.launcherSession.presentation.tab, .paths)
        XCTAssertEqual(workspace.launcherSession.presentation.pathScope, CanonicalLogicalPath("/projects/spiti"))
        XCTAssertEqual(workspace.launcherSession.presentation.query, "spec")

        // launcher.open is standalone and cannot be chained into a multi-step pipeline.
        XCTAssertNotNil(
            CommandPipeline.unavailableStepReason(
                in: [
                    CommandPipelineStep(commandID: CommandID.openURI, arguments: ["uri": .literal(.string("/projects/spiti"))]),
                    CommandPipelineStep(commandID: CommandID.launcher, arguments: [:]),
                ],
                descriptor: BuiltInExecutableCommands.descriptor(for:)
            )
        )
    }

    #if targetEnvironment(macCatalyst)
    func testCommandRouterActiveEligibleScenePrefersFocusedKeyWindowScene() async {
        final class RecordingDispatcher: WorkspaceCommandDispatcher, CommandTargetCatalog {
            var dispatchedTargets: [CommandTarget] = []
            func dispatch(_ target: CommandTarget, input: CommandInvocationInput) async -> CommandDispatchResult {
                dispatchedTargets.append(target)
                return .executed(nil)
            }
            func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
                ResolvedCommandTargetInfo(title: "Rec", subtitle: nil, systemImage: "command", isStale: false)
            }
        }

        let tracker = ActiveSceneTracker()
        var currentKeyScene: String? = "scene-b"
        let router = WorkspaceCommandRouter(tracker: tracker, keySceneIDProvider: { currentKeyScene })
        let dispA = RecordingDispatcher()
        let dispB = RecordingDispatcher()

        let tokenA = router.register(sceneID: "scene-a", dispatcher: dispA, capabilities: CommandMenuCapabilities(hasActiveWorkspace: true), catalog: dispA)
        let tokenB = router.register(sceneID: "scene-b", dispatcher: dispB, capabilities: CommandMenuCapabilities(hasActiveWorkspace: true), catalog: dispB)
        defer {
            router.unregister(sceneID: "scene-a", token: tokenA)
            router.unregister(sceneID: "scene-b", token: tokenB)
        }
        // Mark scene-a as most recently foreground in tracker while scene-b actually owns the key window.
        tracker.markActive(sceneID: "scene-a")

        let result = await router.dispatch(.command(id: CommandID.launcher), input: .interactive())
        XCTAssertTrue(result.isExecuted)
        XCTAssertEqual(dispB.dispatchedTargets, [.command(id: CommandID.launcher)])
        XCTAssertTrue(dispA.dispatchedTargets.isEmpty)

        // When an unregistered window (e.g. Settings) is key, fall back to eligibleForegroundScenes.first (scene-a).
        currentKeyScene = "settings-window-scene"
        let fallbackResult = await router.dispatch(.command(id: CommandID.launcher), input: .interactive())
        XCTAssertTrue(fallbackResult.isExecuted)
        XCTAssertEqual(dispA.dispatchedTargets, [.command(id: CommandID.launcher)])
    }
    #endif

    func testActiveCommandDispositionTaskLocalPropagation() async {
        XCTAssertNil(ActiveCommandDisposition.current)
        let expected = Disposition.splitRight(.fraction(0.33))
        let observed = await ActiveCommandDisposition.$current.withValue(expected) {
            ActiveCommandDisposition.current
        }
        XCTAssertEqual(observed, expected)
        XCTAssertNil(ActiveCommandDisposition.current)
    }

    func testWorkspaceURINavigationTypedRelocationAndPruning() throws {
        let currentAddress = SpitiWorkspaceAddress.forWorkspaceName("Personal")
        let otherAddress = SpitiWorkspaceAddress.forWorkspaceName("Spitimas")
        let relocation = try XCTUnwrap(CanonicalLogicalPath.Relocation([
            CanonicalLogicalPath("/projects/old"): CanonicalLogicalPath("/projects/new"),
        ]))

        // Same-workspace logical path relocates.
        let relocatedLogical = WorkspaceURINavigation.relocateCommandURIArgument(
            .string("/projects/old/spec"),
            workspaceAddress: currentAddress,
            relocation: relocation
        )
        XCTAssertEqual(relocatedLogical, .string("/projects/new/spec"))

        // Same-workspace spiti:// URI relocates while preserving disposition query params.
        let sameLink = try XCTUnwrap(SpitiNoteDeepLink(
            workspaceAddress: currentAddress,
            path: "/projects/old/spec",
            disposition: .splitRight(.fraction(0.33))
        ))
        let relocatedSpiti = WorkspaceURINavigation.relocateCommandURIArgument(
            .string(sameLink.uri.absoluteString),
            workspaceAddress: currentAddress,
            relocation: relocation
        )
        let reparsed = relocatedSpiti.stringValue.flatMap { URL(string: $0) }.flatMap { SpitiNoteDeepLink(url: $0) }
        XCTAssertEqual(reparsed?.path, "/projects/new/spec")
        XCTAssertEqual(reparsed?.disposition, sameLink.disposition)

        // Other-workspace spiti:// URI is never relocated or pruned.
        let otherLink = try XCTUnwrap(SpitiNoteDeepLink(workspaceAddress: otherAddress, path: "/projects/old/spec"))
        XCTAssertEqual(
            WorkspaceURINavigation.relocateCommandURIArgument(
                .string(otherLink.uri.absoluteString),
                workspaceAddress: currentAddress,
                relocation: relocation
            ),
            .string(otherLink.uri.absoluteString)
        )
        let existing: Set<CanonicalLogicalPath> = [CanonicalLogicalPath("/projects/new/spec")]
        XCTAssertTrue(WorkspaceURINavigation.isMissingWorkspaceURIArgument(
            .string("/projects/old/spec"),
            workspaceAddress: currentAddress,
            existingPaths: existing
        ))
        XCTAssertFalse(WorkspaceURINavigation.isMissingWorkspaceURIArgument(
            .string(otherLink.uri.absoluteString),
            workspaceAddress: currentAddress,
            existingPaths: existing
        ))
        XCTAssertFalse(WorkspaceURINavigation.isMissingWorkspaceURIArgument(
            .string("https://example.com"),
            workspaceAddress: currentAddress,
            existingPaths: existing
        ))
    }

    func testOrderedRecencyIndexAndCommandRouterGroupRekey() {
        var index = OrderedRecencyIndex<String>()
        index.moveToFront("a")
        index.moveToFront("b")
        index.moveToFront("c")
        XCTAssertEqual(index.first, "c")
        XCTAssertEqual(index.orderedElements, ["c", "b", "a"])
        index.moveToFront("a")
        XCTAssertEqual(index.first, "a")
        XCTAssertEqual(index.orderedElements, ["a", "c", "b"])
        index.remove("a")
        XCTAssertEqual(index.first, "c")
        XCTAssertEqual(index.orderedElements, ["c", "b"])

        #if targetEnvironment(macCatalyst)
        let router = WorkspaceCommandRouter()
        final class RekeyDispatcher: WorkspaceCommandDispatcher, CommandTargetCatalog {
            func dispatch(_ target: CommandTarget, input: CommandInvocationInput) async -> CommandDispatchResult {
                .executed(nil)
            }
            func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
                ResolvedCommandTargetInfo(title: "Rekey", subtitle: nil, systemImage: "command", isStale: false)
            }
        }
        let d = RekeyDispatcher()
        let sessionID = UUID()
        let groupA = UUID()
        let groupB = UUID()
        let sceneID = "rekey-scene-\(UUID().uuidString)"
        let token = router.register(
            sceneID: sceneID,
            dispatcher: d,
            capabilities: CommandMenuCapabilities(hasActiveWorkspace: true),
            catalog: d,
            sessionID: sessionID,
            workspaceGroupID: { groupA }
        )
        defer { router.unregister(sceneID: sceneID, token: token) }
        XCTAssertEqual(router.sceneID(forWorkspaceGroup: groupA), sceneID)
        router.updateWorkspaceGroup(forSession: sessionID, to: groupB)
        XCTAssertNil(router.sceneID(forWorkspaceGroup: groupA))
        XCTAssertEqual(router.sceneID(forWorkspaceGroup: groupB), sceneID)
        #endif
    }

    func testParameterRefreshTimeoutAndCancellationAlwaysClearRefreshingState() async throws {
        let baseParams: [CommandParameter] = [
            CommandParameter(id: "action", placeholder: "Action", kind: .entity, definesDynamicParameters: true),
            CommandParameter(id: "item", placeholder: "Item", kind: .entity),
        ]
        let coalescer = ParameterRefreshCoalescer()

        // 1. Timeout on dynamic schema + completion providers always clears isRefreshing / loading sets.
        let timeoutEngine = CommandParameterBindingEngine(
            step: CommandBindingStep(commandID: "plugin.hang.run", title: "Hang", baseParameters: baseParams),
            workspaceID: "ws-timeout",
            coalescer: coalescer,
            refreshTimeout: .milliseconds(60),
            dynamicSchemaProvider: { _, selectorID, _, _ in
                try? await Task.sleep(for: .seconds(5))
                return DynamicParameterGroup(parentParameterID: selectorID, parameters: [])
            },
            completionProvider: { _, _, _, _, _ in
                try? await Task.sleep(for: .seconds(5))
                return []
            }
        )

        timeoutEngine.setLiteral(.string("review"), for: "action")
        timeoutEngine.loadCompletions(for: "item", query: "a")
        XCTAssertTrue(timeoutEngine.isRefreshing)
        XCTAssertFalse(timeoutEngine.loadingSelectors.isEmpty)
        XCTAssertFalse(timeoutEngine.loadingCompletions.isEmpty)

        let timeoutDeadline = Date().addingTimeInterval(1.5)
        while Date() < timeoutDeadline && (timeoutEngine.isRefreshing || !timeoutEngine.loadingCompletions.isEmpty) {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertFalse(timeoutEngine.isRefreshing, "Timed-out dynamic schema refresh must clear isRefreshing")
        XCTAssertTrue(timeoutEngine.loadingSelectors.isEmpty)
        XCTAssertTrue(timeoutEngine.loadingCompletions.isEmpty)

        // 2. Explicit cancellation via coalescer clears loading state; superseding preserves newer work's loading state.
        let cancelEngine = CommandParameterBindingEngine(
            step: CommandBindingStep(commandID: "plugin.cancel.run", title: "Cancel", baseParameters: baseParams),
            workspaceID: "ws-cancel",
            coalescer: coalescer,
            refreshTimeout: .seconds(5),
            dynamicSchemaProvider: { _, selectorID, value, _ in
                if value.stringValue == "slow" {
                    try? await Task.sleep(for: .seconds(5))
                    return DynamicParameterGroup(parentParameterID: selectorID, parameters: [])
                }
                try? await Task.sleep(for: .milliseconds(40))
                return DynamicParameterGroup(
                    parentParameterID: selectorID,
                    parameters: [CommandParameter(id: "detail", placeholder: "detail", kind: .text)]
                )
            }
        )
        cancelEngine.setLiteral(.string("slow"), for: "action")
        XCTAssertTrue(cancelEngine.isRefreshing)
        cancelEngine.setLiteral(.string("fast"), for: "action")
        XCTAssertTrue(cancelEngine.isRefreshing, "Superseding an in-flight refresh must keep isRefreshing true for the newer request")

        let fastDeadline = Date().addingTimeInterval(1.5)
        while Date() < fastDeadline && cancelEngine.isRefreshing {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertFalse(cancelEngine.isRefreshing)
        XCTAssertTrue(cancelEngine.parameters.contains(where: { $0.id == "detail" }))

        cancelEngine.setLiteral(.string("slow"), for: "action")
        XCTAssertTrue(cancelEngine.isRefreshing)
        coalescer.cancelAll()
        XCTAssertFalse(cancelEngine.isRefreshing, "Cancelling work in coalescer must immediately clear isRefreshing")
        XCTAssertTrue(cancelEngine.loadingSelectors.isEmpty)
    }

    func testSplitPaneSizeWireValueRoundTripsExtremeValidSizes() throws {
        for raw in [
            "33%", "1%", "99%", "99.999%", "0.001%", "0.4px", "0.999px", "360px", "360.5px",
            "0.00004", "0.999999", "1e-12",
        ] {
            let parsed = try XCTUnwrap(SplitPaneSize.parse(raw), "Expected \(raw) to parse")
            let wire = parsed.wireValue
            XCTAssertFalse(
                ["0%", "100%", "0px", "0"].contains(wire),
                "SplitPaneSize(\(raw)).wireValue produced invalid wire token '\(wire)'"
            )
            let reparsed = try XCTUnwrap(SplitPaneSize.parse(wire), "Expected wireValue '\(wire)' from '\(raw)' to re-parse")
            XCTAssertEqual(parsed, reparsed, "Round-trip mismatch for '\(raw)' via '\(wire)'")

            let disposition = Disposition.splitRight(parsed)
            XCTAssertEqual(Disposition(wireValue: disposition.wireValue), disposition)
        }
    }

    func testToSavedPipelineStepStripsEphemeralLiveTargetHandles() {
        let paneHandle = LiveTargetHandle.pane(UUID()).wireValue
        let tabHandle = LiveTargetHandle.tab(UUID()).wireValue

        let paneStep = CommandBindingStep(
            commandID: CommandID.openURI,
            title: "Open",
            baseParameters: BuiltInExecutableCommands.openURI.parameters,
            arguments: [
                "uri": .literal(.string("https://example.com")),
                CommandParameterID.disposition: .literal(.string(paneHandle)),
            ]
        )
        let savedPane = paneStep.toSavedPipelineStep()
        XCTAssertEqual(savedPane.arguments["uri"], .literal(.string("https://example.com")))
        XCTAssertNil(savedPane.arguments[CommandParameterID.disposition], "Saved pipeline must strip ephemeral pane:<uuid> handles")

        let tabStep = CommandBindingStep(
            commandID: CommandID.openURI,
            title: "Open",
            baseParameters: BuiltInExecutableCommands.openURI.parameters,
            arguments: [
                "uri": .literal(.string("https://example.com")),
                CommandParameterID.disposition: .literal(.string(tabHandle)),
            ]
        )
        XCTAssertNil(tabStep.toSavedPipelineStep().arguments[CommandParameterID.disposition], "Saved pipeline must strip ephemeral tab:<uuid> handles")

        let portableStep = CommandBindingStep(
            commandID: CommandID.openURI,
            title: "Open",
            baseParameters: BuiltInExecutableCommands.openURI.parameters,
            arguments: [
                "uri": .literal(.string("https://example.com")),
                CommandParameterID.disposition: .literal(.string("split-right:33%")),
            ]
        )
        XCTAssertEqual(
            portableStep.toSavedPipelineStep().arguments[CommandParameterID.disposition],
            .literal(.string("split-right:33%")),
            "Portable disposition literals must be preserved when saving"
        )

        let pipedStep = CommandBindingStep(
            commandID: CommandID.openURI,
            title: "Open",
            baseParameters: BuiltInExecutableCommands.openURI.parameters,
            arguments: [
                "uri": .literal(.string("https://example.com")),
                CommandParameterID.disposition: .output(stepIndex: 0, field: "pane"),
            ]
        )
        XCTAssertEqual(
            pipedStep.toSavedPipelineStep().arguments[CommandParameterID.disposition],
            .output(stepIndex: 0, field: "pane"),
            "Dynamic piped pane output bindings must be preserved when saving"
        )
    }

    func testAppRegisteredCommandExecutedFromCommandSessionDismissesOmnibar() async throws {
        let store = try makeCommandPipelineTestStore()
        let workspace = WorkspaceRootView(
            store: store,
            sync: WorkspaceSyncCoordinator(store: store, sharingEnabled: false),
            joinedGroups: [],
            activeGroupLocation: .workspace(UUID()),
            switchGroup: { _ in },
            openSettings: {}
        )
        let sceneID = "test-app-cmd-dismiss-\(UUID().uuidString)"
        workspace.commandBridge.dispatchHandler = { target, input in
            await workspace.dispatchCommandTargetAsync(target, input: input)
        }
        workspace.syncSceneRegistrations(
            sceneID: sceneID,
            capabilities: CommandMenuCapabilities(hasActiveWorkspace: true)
        )
        defer {
            WorkspaceCommandRouter.shared.unregister(sceneID: sceneID, token: workspace.commandBridge.commandToken)
            store.pluginHost.unregisterScene(sceneID: sceneID, token: workspace.commandBridge.pluginToken)
        }

        let appCommandID = "app.test.dismiss-\(UUID().uuidString.lowercased())"
        var performCount = 0
        WorkspaceCommandRouter.shared.registerAppCommand(AppCommandRegistration(
            id: appCommandID,
            executionMode: "ui",
            isAvailable: { true },
            unavailableReason: { nil },
            perform: { _, _, _ in
                performCount += 1
                return .executed(nil)
            }
        ))

        let session = LauncherCommandSession(
            commandID: appCommandID,
            title: "Test App Command",
            systemImage: "command",
            footerVerb: "run",
            baseTarget: .command(id: appCommandID),
            parameters: [CommandParameter(id: "arg", placeholder: "arg", kind: .text, isOptional: true)]
        )
        workspace.launcherSession.open(LauncherPresentationState(
            tab: .commands,
            commandSession: session
        ))
        XCTAssertTrue(workspace.launcherSession.isOpen)
        XCTAssertNotNil(workspace.launcherSession.presentation.commandSession)

        // Executing via .pipeline (single-step commandSession execution) must return .dismissed, not .prompt.
        let pipelineOutcome = await workspace.handleLauncherDispatch(.pipeline(
            steps: session.toPipelineSteps(),
            snapshot: workspace.capturePipelineContext(.interactive()),
            validate: false
        ))
        XCTAssertEqual(pipelineOutcome, .dismissed, "App command executed from commandSession must dismiss the Omnibar")
        XCTAssertEqual(performCount, 1)

        // Executing via .command when launcherSession stays open with an old commandSession must also return .dismissed.
        workspace.launcherSession.open(LauncherPresentationState(
            tab: .commands,
            commandSession: session
        ))
        let directOutcome = await workspace.handleLauncherDispatch(.command(
            target: .command(id: appCommandID),
            arguments: [:],
            snapshot: workspace.capturePipelineContext(.interactive())
        ))
        XCTAssertEqual(directOutcome, .dismissed)
        XCTAssertEqual(performCount, 2)
    }

    #if targetEnvironment(macCatalyst)
    func testCommandRouterDispatchDestinationUsesKeySceneIDProviderForUnmanagedWindows() {
        final class DummyDispatcher: WorkspaceCommandDispatcher, CommandTargetCatalog {
            func dispatch(_ target: CommandTarget, input: CommandInvocationInput) async -> CommandDispatchResult {
                .executed(nil)
            }
            func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
                ResolvedCommandTargetInfo(title: "Dummy", subtitle: nil, systemImage: "command", isStale: false)
            }
        }
        let tracker = ActiveSceneTracker()
        let managedSceneID = "managed-\(UUID().uuidString)"
        let unmanagedSceneID = "unmanaged-\(UUID().uuidString)"
        tracker.markActive(sceneID: managedSceneID)

        var currentKeySceneID: String? = unmanagedSceneID
        let router = WorkspaceCommandRouter(tracker: tracker, keySceneIDProvider: { currentKeySceneID })
        let dummy = DummyDispatcher()
        let token = router.register(
            sceneID: managedSceneID,
            dispatcher: dummy,
            capabilities: CommandMenuCapabilities(hasActiveWorkspace: true),
            catalog: dummy
        )
        defer { router.unregister(sceneID: managedSceneID, token: token) }

        // Even though tracker still reports managedSceneID as active, live keySceneIDProvider reports unmanagedSceneID.
        let dest = router.dispatchDestination(for: .command(id: CommandID.close), allowUnmanagedWindow: true)
        if case .unmanagedWindow(let action, let sceneID) = dest {
            XCTAssertEqual(action, .close)
            XCTAssertEqual(sceneID, unmanagedSceneID)
        } else {
            XCTFail("Expected .unmanagedWindow for live key scene \(unmanagedSceneID)")
        }

        // When keySceneIDProvider points to the registered workspace scene, routes to .workspace.
        currentKeySceneID = managedSceneID
        let managedDest = router.dispatchDestination(for: .command(id: CommandID.close), allowUnmanagedWindow: true)
        if case .workspace = managedDest {
            // expected
        } else {
            XCTFail("Expected .workspace when keySceneIDProvider returns a registered scene")
        }
    }

    @MainActor
    func testMacCatalystLiveMultiWindowInteractiveHotkeysRouteToFocusedScene() async throws {
        final class SceneRecordingDispatcher: WorkspaceCommandDispatcher, CommandTargetCatalog {
            var dispatchedTargets: [CommandTarget] = []
            func dispatch(_ target: CommandTarget, input: CommandInvocationInput) async -> CommandDispatchResult {
                dispatchedTargets.append(target)
                return .executed(nil)
            }
            func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
                ResolvedCommandTargetInfo(title: "LiveScene", subtitle: nil, systemImage: "command", isStale: false)
            }
        }

        func connectedWindowScenes() -> [UIWindowScene] {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        }

        let initialScenes = connectedWindowScenes()
        guard let sceneA = initialScenes.first else {
            XCTFail("Expected at least one connected UIWindowScene in Mac Catalyst test host")
            return
        }
        let initialIDs = Set(initialScenes.map { $0.session.persistentIdentifier })

        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil, errorHandler: nil)

        var createdScene: UIWindowScene?
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let found = connectedWindowScenes().first(where: { !initialIDs.contains($0.session.persistentIdentifier) }),
               found.keyWindow != nil {
                createdScene = found
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let sceneB = try XCTUnwrap(createdScene, "Expected second UIWindowScene to open in Mac Catalyst test host")
        defer {
            UIApplication.shared.requestSceneSessionDestruction(sceneB.session, options: nil, errorHandler: nil)
        }

        let sceneAID = sceneA.session.persistentIdentifier
        let sceneBID = sceneB.session.persistentIdentifier

        let tracker = ActiveSceneTracker()
        let router = WorkspaceCommandRouter(tracker: tracker)
        let dispA = SceneRecordingDispatcher()
        let dispB = SceneRecordingDispatcher()
        let tokenA = router.register(
            sceneID: sceneAID,
            dispatcher: dispA,
            capabilities: CommandMenuCapabilities(hasActiveWorkspace: true, hasToggleSidebar: true, isLauncherOpen: true),
            catalog: dispA
        )
        let tokenB = router.register(
            sceneID: sceneBID,
            dispatcher: dispB,
            capabilities: CommandMenuCapabilities(hasActiveWorkspace: true, hasToggleSidebar: true, isLauncherOpen: false),
            catalog: dispB
        )
        defer {
            router.unregister(sceneID: sceneAID, token: tokenA)
            router.unregister(sceneID: sceneBID, token: tokenB)
        }

        // Focus sceneB
        MacMenuBarBridge.shared.activateApp()
        UIApplication.shared.requestSceneSessionActivation(sceneB.session, userActivity: nil, options: nil, errorHandler: nil)
        sceneB.keyWindow?.makeKeyAndVisible()
        try await Task.sleep(nanoseconds: 300_000_000)

        let diagB = "after-focus-B: sceneAID=\(sceneAID) sceneBID=\(sceneBID) bridgeKey=\(String(describing: SpitiMacBridgeLoader.shared.currentKeySceneID()))"
        _ = await router.dispatch(.command(id: CommandID.launcher), input: .interactive())
        _ = await router.dispatch(.command(id: CommandID.toggleSidebar), input: .interactive())

        XCTAssertEqual(dispB.dispatchedTargets, [.command(id: CommandID.launcher), .command(id: CommandID.toggleSidebar)], "Expected sceneB to receive hotkeys while focused (\(diagB))")
        XCTAssertTrue(dispA.dispatchedTargets.isEmpty, "Expected sceneA not to receive hotkeys while sceneB is focused (\(diagB))")
        XCTAssertEqual(ActiveSceneTracker.shared.mostRecentForegroundSceneID, sceneBID, "Expected key-window monitor to mark sceneB active (\(diagB))")

        // Now focus sceneA
        dispA.dispatchedTargets.removeAll()
        dispB.dispatchedTargets.removeAll()
        UIApplication.shared.requestSceneSessionActivation(sceneA.session, userActivity: nil, options: nil, errorHandler: nil)
        sceneA.keyWindow?.makeKeyAndVisible()
        try await Task.sleep(nanoseconds: 300_000_000)

        let diagA = "after-focus-A: sceneAID=\(sceneAID) sceneBID=\(sceneBID) bridgeKey=\(String(describing: SpitiMacBridgeLoader.shared.currentKeySceneID()))"
        _ = await router.dispatch(.command(id: CommandID.launcher), input: .interactive())
        _ = await router.dispatch(.command(id: CommandID.toggleSidebar), input: .interactive())

        XCTAssertEqual(dispA.dispatchedTargets, [.command(id: CommandID.launcher), .command(id: CommandID.toggleSidebar)], "Expected sceneA to receive hotkeys while focused (\(diagA))")
        XCTAssertTrue(dispB.dispatchedTargets.isEmpty, "Expected sceneB not to receive hotkeys while sceneA is focused (\(diagA))")
        XCTAssertEqual(ActiveSceneTracker.shared.mostRecentForegroundSceneID, sceneAID, "Expected key-window monitor to mark sceneA active (\(diagA))")

        // Focus sceneB a second time to prove repeated switching keeps tracking the focused window.
        dispA.dispatchedTargets.removeAll()
        dispB.dispatchedTargets.removeAll()
        UIApplication.shared.requestSceneSessionActivation(sceneB.session, userActivity: nil, options: nil, errorHandler: nil)
        sceneB.keyWindow?.makeKeyAndVisible()
        try await Task.sleep(nanoseconds: 300_000_000)

        let diagB2 = "after-focus-B-again: sceneAID=\(sceneAID) sceneBID=\(sceneBID) bridgeKey=\(String(describing: SpitiMacBridgeLoader.shared.currentKeySceneID()))"
        _ = await router.dispatch(.command(id: CommandID.launcher), input: .interactive())
        _ = await router.dispatch(.command(id: CommandID.toggleSidebar), input: .interactive())

        XCTAssertEqual(dispB.dispatchedTargets, [.command(id: CommandID.launcher), .command(id: CommandID.toggleSidebar)], "Expected sceneB to receive hotkeys after switching back (\(diagB2))")
        XCTAssertTrue(dispA.dispatchedTargets.isEmpty, "Expected sceneA not to receive hotkeys after switching back to sceneB (\(diagB2))")
        XCTAssertEqual(ActiveSceneTracker.shared.mostRecentForegroundSceneID, sceneBID, "Expected key-window monitor to mark sceneB active again (\(diagB2))")
    }
    #endif
}

@MainActor
extension XCTestCase {
    func makeCommandPipelineTestStore() throws -> WorkspaceStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-command-pipeline-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return try WorkspaceStore(rootDirectory: directory)
    }
}

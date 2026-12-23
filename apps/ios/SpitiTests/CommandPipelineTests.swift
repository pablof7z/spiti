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

    func testPipelineFailureRollsBackPendingPane() async {
        var rolledBackTargets: [String] = []
        let steps: [CommandPipelineStep] = [
            CommandPipelineStep(
                commandID: CommandID.openURI,
                arguments: ["disposition": .literal(.string("split-right"))]
            ),
            CommandPipelineStep(
                commandID: "plugin.mosaico.send-action",
                arguments: ["action": .literal(.string("review")), "agent": .literal(.string("agy"))]
            ),
        ]

        let result = await CommandPipelineRunner.run(
            steps: steps,
            snapshot: .init(mode: .interactive, logicalPath: "/note", selection: nil, invocationContext: nil, disposition: nil),
            executeStep: { idx, _, _, _ in
                if idx == 0 {
                    return .executed(.object(["pane": .string("pending-pane-42"), "uri": .null]))
                }
                return .failed(reason: "Daemon offline")
            },
            rollbackPendingPanes: { targets in
                rolledBackTargets.append(contentsOf: targets)
            }
        )

        XCTAssertEqual(result, .failed(reason: "Daemon offline"))
        XCTAssertEqual(rolledBackTargets, ["pending-pane-42"])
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

        let ranked = LauncherPipelineComposition.rankPipeCandidates(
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

    func testCommandPipelineSettingsViewMountsNativeUIKitList() throws {
        let store = try WorkspaceStore.makeInMemoryForTests()
        let host = UIHostingController(
            rootView: NavigationStack {
                CommandPipelineSettingsView(store: store)
            }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func findCollectionView(in view: UIView) -> UICollectionView? {
            if let cv = view as? UICollectionView { return cv }
            for sub in view.subviews {
                if let found = findCollectionView(in: sub) { return found }
            }
            return nil
        }

        XCTAssertNotNil(
            findCollectionView(in: host.view),
            "CommandPipelineSettingsView must render a native SwiftUI List backed by UICollectionView"
        )
    }
}

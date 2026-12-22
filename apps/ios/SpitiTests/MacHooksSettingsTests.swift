#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

private final class StubHooksTransport: MacHooksHostTransport, @unchecked Sendable {
    var handler: (([String: Any]) throws -> Data)
    private(set) var recordedRequests: [[String: Any]] = []

    init(handler: @escaping ([String: Any]) throws -> Data) {
        self.handler = handler
    }

    func sendRequest(_ requestJSON: Data) async throws -> Data {
        let obj = (try JSONSerialization.jsonObject(with: requestJSON) as? [String: Any]) ?? [:]
        recordedRequests.append(obj)
        return try handler(obj)
    }
}

@MainActor
final class MacHooksSettingsTests: XCTestCase {
    private func sampleStatusJSON(
        revision: String = "rev-11112222",
        savedRevision: String? = nil,
        hooksEnabled: Bool = true,
        ruleEnabled: Bool = true,
        diskChanged: Bool = false
    ) -> [String: Any] {
        [
            "ok": true,
            "host_kind": "embedded_mac_app",
            "socket_path": "/tmp/spiti.sock",
            "config_path": "/tmp/config.json",
            "companion_hooks_path": "/tmp/hooks.json",
            "hooks_log_path": "/tmp/hooks.log.jsonl",
            "active_revision": revision,
            "saved_revision": savedRevision ?? revision,
            "disk_revision": savedRevision ?? revision,
            "disk_changed": diskChanged,
            "hooks_enabled": hooksEnabled,
            "hooks": [
                [
                    "config": [
                        "id": "demo-hook",
                        "enabled": ruleEnabled,
                        "group": "personal",
                        "events": ["note.saved"],
                        "paths": ["notes/**"],
                        "frontmatter": [:],
                        "ignore_local": true,
                        "ignore_agent_edits": true,
                        "debounce_secs": 5,
                        "timeout_secs": 30,
                        "command": ["/bin/echo", "arg with spaces"],
                        "include_body": false,
                        "include_diff": false,
                    ],
                    "source": "hooks_json",
                    "effective_enabled": hooksEnabled && ruleEnabled,
                ]
            ],
            "recent_logs": [],
        ]
    }

    func testRefreshAndReconnectAfterHostUnavailable() async throws {
        var available = false
        let transport = StubHooksTransport { _ in
            if !available {
                throw MacHooksClientError.hostUnavailable("Hook host is unavailable.")
            }
            return try JSONSerialization.data(withJSONObject: self.sampleStatusJSON(revision: "rev-live99"))
        }
        let vm = MacHooksSettingsViewModel(transport: transport)

        await vm.refresh()
        XCTAssertNil(vm.status)
        XCTAssertEqual(vm.errorMessage, "Hook host is unavailable.")

        available = true
        await vm.refresh()
        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(vm.status?.activeRevision, "rev-live99")
        XCTAssertEqual(vm.status?.hooks.first?.config.command, ["/bin/echo", "arg with spaces"])
    }

    func testConflictAndValidationRejectionPreserveDraftAndSurfaceError() async throws {
        let transport = StubHooksTransport { req in
            let op = req["op"] as? String
            if op == "hooks_status" {
                return try JSONSerialization.data(withJSONObject: self.sampleStatusJSON(revision: "rev-1"))
            }
            let outcome: [String: Any] = [
                "ok": true,
                "saved": false,
                "activated": false,
                "conflict": true,
                "error": "hooks configuration changed externally",
                "status": self.sampleStatusJSON(revision: "rev-1", savedRevision: "rev-2", diskChanged: true),
            ]
            return try JSONSerialization.data(withJSONObject: outcome)
        }

        let vm = MacHooksSettingsViewModel(transport: transport)
        await vm.refresh()

        var draft = try XCTUnwrap(vm.status?.hooks.first?.config)
        draft.command = ["/bin/echo", "stays one single arg"]
        let applied = await vm.saveHook(originalID: "demo-hook", draft: draft)
        XCTAssertFalse(applied)
        XCTAssertTrue(vm.conflictDetected)
        XCTAssertEqual(vm.errorMessage, "hooks configuration changed externally")

        // Verify the request preserved the argument with spaces as a single array element.
        let saveReq = try XCTUnwrap(transport.recordedRequests.last)
        let sentHook = try XCTUnwrap(saveReq["hook"] as? [String: Any])
        XCTAssertEqual(sentHook["command"] as? [String], ["/bin/echo", "stays one single arg"])
    }

    func testPerRuleResumeUnderGlobalPauseShowsEffectivelyPaused() async throws {
        let transport = StubHooksTransport { req in
            let op = req["op"] as? String
            if op == "hooks_status" {
                return try JSONSerialization.data(
                    withJSONObject: self.sampleStatusJSON(revision: "rev-1", hooksEnabled: false, ruleEnabled: false)
                )
            }
            let outcome: [String: Any] = [
                "ok": true,
                "saved": true,
                "activated": true,
                "conflict": false,
                "status": self.sampleStatusJSON(revision: "rev-2", hooksEnabled: false, ruleEnabled: true),
            ]
            return try JSONSerialization.data(withJSONObject: outcome)
        }
        let vm = MacHooksSettingsViewModel(transport: transport)
        await vm.refresh()
        await vm.setRuleEnabled(hookID: "demo-hook", enabled: true)

        XCTAssertEqual(vm.status?.hooksEnabled, false)
        XCTAssertEqual(vm.status?.hooks.first?.config.enabled, true)
        XCTAssertEqual(vm.status?.hooks.first?.effectiveEnabled, false)
        XCTAssertTrue(vm.statusBanner?.contains("paused globally") == true)
    }

    func testMatchSendsUnsavedDraftWithChosenEventAndOrigin() async throws {
        let transport = StubHooksTransport { req in
            XCTAssertEqual(req["op"] as? String, "hook_test_match")
            XCTAssertEqual(req["path"] as? String, "/notes/sample")
            XCTAssertEqual(req["event"] as? String, "note.created")
            XCTAssertEqual(req["origin"] as? String, "hook_loopback")
            return try JSONSerialization.data(withJSONObject: [
                "ok": true,
                "matched": false,
                "reason": "hook loopback edit ignored",
            ])
        }
        let vm = MacHooksSettingsViewModel(transport: transport)
        let draft = HookConfigModel(id: "unsaved-draft", command: ["/bin/true"])
        await vm.testMatch(
            draft: draft,
            group: "personal",
            path: "/notes/sample",
            event: .noteCreated,
            origin: .hookLoopback
        )

        XCTAssertEqual(vm.lastTestResult?.matched, false)
        XCTAssertEqual(vm.lastTestResult?.reason, "hook loopback edit ignored")
    }

    func testHookConfigPluginActionRoundTripAndNativeControls() throws {
        let pluginHook = HookConfigModel(
            id: "research-inbox-expand",
            group: "personal",
            events: [.noteCreated],
            paths: ["/things-to-research/**"],
            command: [],
            pluginAction: HookPluginActionModel(
                pluginId: "mosaico",
                actionId: "send-action",
                arguments: ["action": "expand", "agent": "pi-dev"]
            )
        )
        let encoded = try JSONEncoder().encode(pluginHook)
        let rawObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(rawObj["command"], "Plugin-action hooks must not serialize a competing shell command key")
        XCTAssertNotNil(rawObj["plugin_action"])

        let decoded = try JSONDecoder().decode(HookConfigModel.self, from: encoded)
        XCTAssertEqual(decoded.executionMode, .pluginAction)
        XCTAssertEqual(decoded.pluginAction?.pluginId, "mosaico")
        XCTAssertEqual(decoded.pluginAction?.actionId, "send-action")
        XCTAssertEqual(decoded.pluginAction?.arguments["action"], "expand")
        XCTAssertEqual(decoded.pluginAction?.arguments["agent"], "pi-dev")

        let vm = MacHooksSettingsViewModel(
            transport: StubHooksTransport { _ in
                try JSONSerialization.data(withJSONObject: self.sampleStatusJSON())
            }
        )
        let item = ManagedHookRecord(
            config: pluginHook,
            source: .hooksJson,
            effectiveEnabled: true,
            lastRun: nil,
            lastError: nil
        )
        let editor = NavigationStack {
            MacHookRuleEditorView(
                viewModel: vm,
                item: item,
                globalEnabled: true,
                defaultGroup: "personal"
            )
        }
        let host = UIHostingController(rootView: editor)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 1800))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func contains(_ view: UIView, where predicate: (UIView) -> Bool) -> Bool {
            if predicate(view) { return true }
            return view.subviews.contains { contains($0, where: predicate) }
        }
        XCTAssertTrue(contains(host.view) { $0 is UISegmentedControl }, "Hook editor must mount native UISegmentedControl for Run mode")
        XCTAssertTrue(contains(host.view) { $0 is UITextField }, "Hook editor must mount native UITextField for plugin action arguments")
        window.isHidden = true
    }
}
#endif

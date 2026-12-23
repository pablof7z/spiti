#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

private final class StubHooksService: MacHooksService, @unchecked Sendable {
    var statusHandler: (() throws -> HooksStatusModel)?
    var reloadHandler: (() throws -> HookApplyOutcomeModel)?
    var setEnabledHandler: ((String, String?, Bool) throws -> HookApplyOutcomeModel)?
    var saveHookHandler: ((String, String?, HookConfigModel) throws -> HookApplyOutcomeModel)?
    var testMatchHandler: ((HookConfigModel, String?, String, HookEventKind, HookTestOrigin) throws -> HookTestMatchOutcome)?

    private(set) var savedDrafts: [HookConfigModel] = []

    func status() async throws -> HooksStatusModel {
        guard let handler = statusHandler else {
            throw MacHooksClientError.hostUnavailable("No stub status handler")
        }
        return try handler()
    }

    func reloadFromDisk() async throws -> HookApplyOutcomeModel {
        guard let handler = reloadHandler else {
            throw MacHooksClientError.hostUnavailable("No stub reload handler")
        }
        return try handler()
    }

    func setEnabled(
        expectedRevision: String,
        hookID: String?,
        enabled: Bool
    ) async throws -> HookApplyOutcomeModel {
        guard let handler = setEnabledHandler else {
            throw MacHooksClientError.hostUnavailable("No stub setEnabled handler")
        }
        return try handler(expectedRevision, hookID, enabled)
    }

    func saveHook(
        expectedRevision: String,
        originalID: String?,
        draft: HookConfigModel
    ) async throws -> HookApplyOutcomeModel {
        savedDrafts.append(draft)
        guard let handler = saveHookHandler else {
            throw MacHooksClientError.hostUnavailable("No stub saveHook handler")
        }
        return try handler(expectedRevision, originalID, draft)
    }

    func testMatch(
        draft: HookConfigModel,
        group: String?,
        path: String,
        event: HookEventKind,
        origin: HookTestOrigin
    ) async throws -> HookTestMatchOutcome {
        guard let handler = testMatchHandler else {
            throw MacHooksClientError.hostUnavailable("No stub testMatch handler")
        }
        return try handler(draft, group, path, event, origin)
    }
}

@MainActor
final class MacHooksSettingsTests: XCTestCase {
    private func sampleStatus(
        revision: String = "rev-11112222",
        savedRevision: String? = nil,
        hooksEnabled: Bool = true,
        ruleEnabled: Bool = true,
        diskChanged: Bool = false
    ) throws -> HooksStatusModel {
        let json: [String: Any] = [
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
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(HooksStatusModel.self, from: data)
    }

    func testRefreshRecoversAfterHostUnavailable() async throws {
        var available = false
        let service = StubHooksService()
        service.statusHandler = {
            if !available {
                throw MacHooksClientError.hostUnavailable("Spiti+ local host is not running.")
            }
            return try self.sampleStatus(revision: "rev-live99")
        }
        let vm = MacHooksSettingsViewModel(service: service)

        await vm.refresh()
        XCTAssertNil(vm.status)
        XCTAssertEqual(vm.errorMessage, "Spiti+ local host is not running.")

        available = true
        await vm.refresh()
        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(vm.status?.activeRevision, "rev-live99")
        XCTAssertEqual(vm.status?.hooks.first?.config.command, ["/bin/echo", "arg with spaces"])
    }

    func testConflictAndValidationRejectionPreserveDraftAndSurfaceError() async throws {
        let service = StubHooksService()
        service.statusHandler = { try self.sampleStatus(revision: "rev-1") }
        service.saveHookHandler = { _, _, _ in
            HookApplyOutcomeModel(
                saved: false,
                activated: false,
                conflict: true,
                error: "hooks configuration changed externally",
                status: try self.sampleStatus(revision: "rev-1", savedRevision: "rev-2", diskChanged: true)
            )
        }

        let vm = MacHooksSettingsViewModel(service: service)
        await vm.refresh()

        var draft = try XCTUnwrap(vm.status?.hooks.first?.config)
        draft.command = ["/bin/echo", "stays one single arg"]
        let applied = await vm.saveHook(originalID: "demo-hook", draft: draft)
        XCTAssertFalse(applied)
        XCTAssertTrue(vm.conflictDetected)
        XCTAssertEqual(vm.errorMessage, "hooks configuration changed externally")

        // Verify the draft preserved the argument with spaces as a single array element.
        let sentDraft = try XCTUnwrap(service.savedDrafts.last)
        XCTAssertEqual(sentDraft.command, ["/bin/echo", "stays one single arg"])
    }

    func testPerRuleResumeUnderGlobalPauseShowsEffectivelyPaused() async throws {
        let service = StubHooksService()
        service.statusHandler = {
            try self.sampleStatus(revision: "rev-1", hooksEnabled: false, ruleEnabled: false)
        }
        service.setEnabledHandler = { expectedRev, hookID, enabled in
            XCTAssertEqual(expectedRev, "rev-1")
            XCTAssertEqual(hookID, "demo-hook")
            XCTAssertEqual(enabled, true)
            return HookApplyOutcomeModel(
                saved: true,
                activated: true,
                conflict: false,
                error: nil,
                status: try self.sampleStatus(revision: "rev-2", hooksEnabled: false, ruleEnabled: true)
            )
        }
        let vm = MacHooksSettingsViewModel(service: service)
        await vm.refresh()
        await vm.setRuleEnabled(hookID: "demo-hook", enabled: true)

        XCTAssertEqual(vm.status?.hooksEnabled, false)
        XCTAssertEqual(vm.status?.hooks.first?.config.enabled, true)
        XCTAssertEqual(vm.status?.hooks.first?.effectiveEnabled, false)
        XCTAssertTrue(vm.statusBanner?.contains("paused globally") == true)
    }

    func testMatchEvaluatesUnsavedDraftWithChosenEventAndOrigin() async throws {
        let service = StubHooksService()
        service.testMatchHandler = { draft, group, path, event, origin in
            XCTAssertEqual(draft.id, "unsaved-draft")
            XCTAssertEqual(group, "personal")
            XCTAssertEqual(path, "/notes/sample")
            XCTAssertEqual(event, .noteCreated)
            XCTAssertEqual(origin, .hookLoopback)
            return HookTestMatchOutcome(
                matched: false,
                reason: "hook loopback edit ignored"
            )
        }
        let vm = MacHooksSettingsViewModel(service: service)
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

        let service = StubHooksService()
        service.statusHandler = { try self.sampleStatus() }
        let vm = MacHooksSettingsViewModel(service: service)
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

    func testInProcessBridgeRoundTripAndStoppedHostErrorMapping() async throws {
        // Keep socket path well below macOS's 104-byte sun_path limit.
        let dir = URL(
            fileURLWithPath: "/tmp/sh-\(UUID().uuidString.prefix(8))",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let socketPath = dir.appendingPathComponent("spiti.sock").path
        let configPath = dir.appendingPathComponent("config.json").path
        let hooksPath = dir.appendingPathComponent("hooks.json")

        let initialHooks: [[String: Any]] = [[
            "id": "bridge-hook",
            "enabled": true,
            "group": "personal",
            "events": ["note.saved"],
            "paths": ["notes/**"],
            "ignore_local": true,
            "ignore_agent_edits": true,
            "debounce_secs": 5,
            "timeout_secs": 30,
            "command": ["/bin/echo", "hello world"],
        ]]
        try JSONSerialization.data(withJSONObject: initialHooks).write(to: hooksPath)

        let bridge = MacControlHostBridge()
        let service = InProcessMacHooksService(bridge: bridge)

        // Stopped bridge reports hostUnavailable via UniFFI MacHooksError.HostNotRunning.
        do {
            _ = try await service.reloadFromDisk()
            XCTFail("Expected hostUnavailable when bridge is stopped")
        } catch let err as MacHooksClientError {
            guard case .hostUnavailable = err else {
                return XCTFail("Expected hostUnavailable, got \(err)")
            }
        }

        XCTAssertTrue(bridge.start(socketPath: socketPath, configPath: configPath))
        defer { bridge.stop() }

        let status = try await service.status()
        XCTAssertEqual(status.hooks.map(\.id), ["bridge-hook"])
        XCTAssertEqual(status.hooks.first?.config.command, ["/bin/echo", "hello world"])

        let toggled = try await service.setEnabled(
            expectedRevision: status.activeRevision,
            hookID: "bridge-hook",
            enabled: false
        )
        XCTAssertTrue(toggled.activated)
        XCTAssertEqual(toggled.status.hooks.first?.effectiveEnabled, false)

        var draft = try XCTUnwrap(toggled.status.hooks.first?.config)
        draft.debounceSecs = 17
        let saved = try await service.saveHook(
            expectedRevision: toggled.status.activeRevision,
            originalID: "bridge-hook",
            draft: draft
        )
        XCTAssertTrue(saved.saved)
        XCTAssertTrue(saved.activated)
        XCTAssertEqual(saved.status.hooks.first?.config.debounceSecs, 17)
    }
}
#endif

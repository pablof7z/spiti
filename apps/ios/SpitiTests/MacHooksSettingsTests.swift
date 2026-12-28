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
    var listCommandsHandler: (() throws -> [AppCommandDescriptor])?
    var mergeCommandCatalogsHandler: (([AppCommandDescriptor]) throws -> [AppCommandDescriptor])?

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

    func listCommands() async throws -> [AppCommandDescriptor] {
        if let handler = listCommandsHandler {
            return try handler()
        }
        return []
    }

    func mergeCommandCatalogs(_ commands: [AppCommandDescriptor]) async throws -> [AppCommandDescriptor] {
        if let handler = mergeCommandCatalogsHandler {
            return try handler(commands)
        }
        return commands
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

    func testHookEditorAppCommandNativeControlsHierarchy() throws {
        let appHook = HookConfigModel(
            id: "research-inbox-expand",
            group: "personal",
            events: [.noteCreated, .noteUpdated],
            paths: ["/things-to-research/**"],
            command: [],
            appCommand: HookAppCommandModel(
                commandId: "plugin.mosaico.send-action",
                arguments: [
                    "action": "expand",
                    "agent": "{event.frontmatter.mosaico-agent}",
                ],
                context: [.path, .event, .diff],
                activate: false
            )
        )
        let encoded = try JSONEncoder().encode(appHook)
        let rawObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(rawObj["command"], "App-command hooks must not serialize a competing shell command key")
        XCTAssertNotNil(rawObj["app_command"])

        let decoded = try JSONDecoder().decode(HookConfigModel.self, from: encoded)
        XCTAssertEqual(decoded.executionMode, .appCommand)
        XCTAssertEqual(decoded.appCommand?.commandId, "plugin.mosaico.send-action")
        XCTAssertEqual(decoded.appCommand?.arguments["action"], "expand")
        XCTAssertEqual(decoded.appCommand?.arguments["agent"], "{event.frontmatter.mosaico-agent}")
        XCTAssertEqual(decoded.appCommand?.context, [.path, .event, .diff])

        let service = StubHooksService()
        service.statusHandler = { try self.sampleStatus() }
        let vm = MacHooksSettingsViewModel(service: service)
        let item = ManagedHookRecord(
            config: appHook,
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
        XCTAssertTrue(contains(host.view) { $0 is UITextField }, "Hook editor must mount native UITextField for command ID & arguments")
        XCTAssertTrue(
            contains(host.view) { $0 is UISwitch || $0 is UIControl },
            "Hook editor must mount native UIKit controls for Event Context toggles"
        )
        XCTAssertTrue(contains(host.view) { $0 is UICollectionView }, "Hook editor Form must mount native UICollectionView")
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
        let service: MacHooksService = bridge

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

    func testHookCommandPickerSheetNativeListHierarchy() {
        let commands = [
            AppCommandDescriptor(
                id: "plugin.mosaico.send-action",
                title: "Send Mosaico Action",
                description: "Render and dispatch a Mosaico Action.",
                scope: "path",
                executionMode: "headless",
                inputSchema: [:],
                producesOutput: true,
                available: true,
                unavailableReason: nil,
                source: "daemon"
            ),
            AppCommandDescriptor(
                id: "workspace.new-note",
                title: "New Note",
                description: "Create a new note.",
                scope: "window",
                executionMode: "ui",
                inputSchema: [:],
                producesOutput: false,
                available: true,
                unavailableReason: nil,
                source: "mac-app"
            ),
        ]
        let sheet = MacHookCommandPickerSheet(
            commands: commands,
            selectedCommandID: "plugin.mosaico.send-action",
            onSelect: { _ in }
        )
        let host = UIHostingController(rootView: sheet)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 520, height: 700))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func contains(_ view: UIView, where predicate: (UIView) -> Bool) -> Bool {
            if predicate(view) { return true }
            return view.subviews.contains { contains($0, where: predicate) }
        }
        XCTAssertTrue(contains(host.view) { $0 is UICollectionView }, "Command picker sheet must mount native SwiftUI.List (UICollectionView)")
        let hasSearchController = host.children.contains { child in
            (child as? UINavigationController)?.topViewController?.navigationItem.searchController != nil
        }
        XCTAssertTrue(
            hasSearchController || contains(host.view) { $0 is UISearchBar },
            "Command picker sheet must mount native .searchable (UISearchController / UISearchBar)"
        )
        window.isHidden = true
    }

    func testRefreshAvailableCommandsDecodesNestedDaemonInputSchema() async throws {
        let stub = StubHooksService()
        stub.listCommandsHandler = {
            let response: [String: Any] = [
                "commands": [
                    [
                        "id": "plugin.mosaico.send-action",
                        "title": "Send Mosaico Action",
                        "description": "Render and dispatch a Mosaico Action.",
                        "scope": "path",
                        "execution_mode": "headless",
                        "input_schema": [
                            "type": "object",
                            "required": ["action", "agent"],
                            "properties": [
                                "action": ["type": "string"],
                                "agent": ["type": "string"],
                            ],
                        ],
                        "produces_output": true,
                        "available": true,
                    ]
                ],
            ]
            struct Wrapper: Decodable { let commands: [AppCommandDescriptor] }
            let data = try JSONSerialization.data(withJSONObject: response)
            return try JSONDecoder().decode(Wrapper.self, from: data).commands
        }
        let vm = MacHooksSettingsViewModel(service: stub)
        await vm.refreshAvailableCommands()
        let sendAction = vm.availableCommands.first { $0.id == "plugin.mosaico.send-action" }
        XCTAssertNotNil(sendAction, "In-process list_commands with nested JSON schema must decode cleanly")
        XCTAssertEqual(sendAction?.executionMode, "headless")
    }

    func testHookWhereClauseCodecAndDraftValidationClearsStaleState() async throws {
        let parsed = try HookWhereClauseCodec.parse(#"{"op":"eq","value":42}"#)
        XCTAssertEqual(HookWhereClauseCodec.format(parsed), #"{"op":"eq","value":42}"#)
        XCTAssertNil(try HookWhereClauseCodec.parse("   \n "))
        XCTAssertThrowsError(try HookWhereClauseCodec.parse(#""scalar""#))
        XCTAssertThrowsError(try HookWhereClauseCodec.parse("{not-json"))

        let service = StubHooksService()
        service.statusHandler = { try self.sampleStatus(revision: "rev-1") }
        service.reloadHandler = {
            HookApplyOutcomeModel(
                saved: true,
                activated: true,
                conflict: false,
                error: nil,
                status: try self.sampleStatus(revision: "rev-2")
            )
        }
        service.testMatchHandler = { _, _, _, _, _ in
            HookTestMatchOutcome(matched: true, reason: "ok")
        }
        let vm = MacHooksSettingsViewModel(service: service)
        await vm.refresh()
        await vm.reloadFromDisk()
        await vm.testMatch(
            draft: HookConfigModel(id: "demo-hook", command: ["/bin/true"]),
            group: "personal",
            path: "/notes/a",
            event: .noteSaved,
            origin: .humanUI
        )
        XCTAssertNotNil(vm.statusBanner)
        XCTAssertNotNil(vm.lastTestResult)

        let invalidDraft = HookRuleEditorDraft(
            config: HookConfigModel(id: "demo-hook", command: ["/bin/true"]),
            pathsText: "notes/**",
            frontmatterText: "",
            whereClauseText: "{invalid"
        )
        let saved = await vm.saveDraft(originalID: "demo-hook", draft: invalidDraft)
        XCTAssertFalse(saved)
        XCTAssertNil(vm.statusBanner)
        XCTAssertNil(vm.lastTestResult)
        XCTAssertNotNil(vm.errorMessage)
    }
}
#endif

import XCTest
@testable import Spiti

@MainActor
final class MacHookFailureBannerTests: XCTestCase {
    func testMonitorLoadsDismissesReappearsOnNewFailureAndClearsOnRecovery() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-hook-errors-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("hook-errors.json")
        let monitor = MacHookErrorMonitor(fileURL: fileURL, defaults: nil)

        // Missing file = healthy state.
        monitor.refresh()
        XCTAssertTrue(monitor.visibleErrors.isEmpty)

        // First failure appears.
        let failure1 = """
        {
          "mosaico-dispatch": {
            "hook": "mosaico-dispatch",
            "path": "/projects/spiti/work/just-directories",
            "exit_code": 1,
            "error": "KeyError: 'group_id'",
            "timestamp_ms": 1000
          }
        }
        """
        try failure1.write(to: fileURL, atomically: true, encoding: .utf8)
        monitor.refresh()
        XCTAssertEqual(monitor.visibleErrors.count, 1)
        XCTAssertEqual(monitor.visibleErrors[0].hook, "mosaico-dispatch")
        XCTAssertEqual(monitor.visibleErrors[0].exitCode, 1)
        XCTAssertEqual(
            monitor.visibleErrors[0].detailLine,
            "/projects/spiti/work/just-directories (exit 1): KeyError: 'group_id'"
        )

        // Dismissal survives refresh while the same failure remains.
        monitor.dismissAll()
        XCTAssertTrue(monitor.visibleErrors.isEmpty)
        monitor.refresh()
        XCTAssertTrue(monitor.visibleErrors.isEmpty)

        // A newer failure for the same hook reappears.
        let failure2 = """
        {
          "mosaico-dispatch": {
            "hook": "mosaico-dispatch",
            "path": "/projects/spiti/work/header",
            "exit_code": null,
            "error": "hook timed out after 30s",
            "timestamp_ms": 2000
          }
        }
        """
        try failure2.write(to: fileURL, atomically: true, encoding: .utf8)
        monitor.refresh()
        XCTAssertEqual(monitor.visibleErrors.count, 1)
        XCTAssertNil(monitor.visibleErrors[0].exitCode)
        XCTAssertEqual(monitor.visibleErrors[0].timestampMs, 2000)

        // Removing the file clears the banner automatically.
        try FileManager.default.removeItem(at: fileURL)
        monitor.refresh()
        XCTAssertTrue(monitor.visibleErrors.isEmpty)
    }

    func testMonitorReactsToDirectoryEventsWithoutPolling() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-hook-errors-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("hook-errors.json")
        let monitor = MacHookErrorMonitor(fileURL: fileURL, defaults: nil)
        monitor.start()
        defer { monitor.stop() }
        XCTAssertTrue(monitor.visibleErrors.isEmpty)

        let payload = """
        {
          "mosaico-dispatch": {
            "hook": "mosaico-dispatch",
            "path": "/projects/spiti/work/watched",
            "exit_code": 2,
            "error": "boom",
            "timestamp_ms": 3000
          }
        }
        """
        try payload.write(to: fileURL, atomically: true, encoding: .utf8)

        let deadline = Date().addingTimeInterval(2.0)
        while monitor.visibleErrors.isEmpty && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(monitor.visibleErrors.count, 1)
        XCTAssertEqual(monitor.visibleErrors.first?.timestampMs, 3000)
    }

    func testMonitorRecoversFromMissingRecreatedDirAndInPlaceOverwrites() async throws {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-hook-errors-lifecycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }

        let dir = parent.appendingPathComponent("daemon", isDirectory: true)
        let fileURL = dir.appendingPathComponent("hook-errors.json")

        // 1. Missing directory at start() must watch ancestor and re-arm once created.
        let monitor = MacHookErrorMonitor(fileURL: fileURL, defaults: nil)
        monitor.start()
        defer { monitor.stop() }
        XCTAssertTrue(monitor.visibleErrors.isEmpty)

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let payload1 = """
        {"h": {"hook": "h", "path": "/a", "exit_code": 1, "error": "e1", "timestamp_ms": 1000}}
        """
        try payload1.write(to: fileURL, atomically: true, encoding: .utf8)

        let d1 = Date().addingTimeInterval(2.0)
        while monitor.visibleErrors.first?.timestampMs != 1000 && Date() < d1 {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(monitor.visibleErrors.first?.timestampMs, 1000)

        // 2. In-place (non-atomic) overwrite must fire immediately.
        let payload2 = """
        {"h": {"hook": "h", "path": "/a", "exit_code": 1, "error": "e2", "timestamp_ms": 2000}}
        """
        try payload2.write(to: fileURL, atomically: false, encoding: .utf8)
        let d2 = Date().addingTimeInterval(2.0)
        while monitor.visibleErrors.first?.timestampMs != 2000 && Date() < d2 {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(monitor.visibleErrors.first?.timestampMs, 2000)

        // 3. Deleting and recreating the directory must re-arm onto the new inode.
        try FileManager.default.removeItem(at: dir)
        try await Task.sleep(for: .milliseconds(80))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let payload3 = """
        {"h": {"hook": "h", "path": "/a", "exit_code": 1, "error": "e3", "timestamp_ms": 3000}}
        """
        try payload3.write(to: fileURL, atomically: true, encoding: .utf8)
        let d3 = Date().addingTimeInterval(2.0)
        while monitor.visibleErrors.first?.timestampMs != 3000 && Date() < d3 {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(monitor.visibleErrors.first?.timestampMs, 3000)
    }

    func testMonitorHidesErrorsWhenHooksDisabledGloballyOrPerRule() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-hook-errors-disabled-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let errorsURL = dir.appendingPathComponent("hook-errors.json")
        let configURL = dir.appendingPathComponent("config.json")
        let hooksURL = dir.appendingPathComponent("hooks.json")

        let errorsPayload = """
        {
          "mosaico-dispatch": {
            "hook": "mosaico-dispatch",
            "path": "/inbox/test",
            "exit_code": 1,
            "error": "boom",
            "timestamp_ms": 1000
          },
          "inbox-capture": {
            "hook": "inbox-capture",
            "path": "/inbox/test",
            "exit_code": 1,
            "error": "boom2",
            "timestamp_ms": 2000
          }
        }
        """
        try errorsPayload.write(to: errorsURL, atomically: true, encoding: .utf8)

        // Global pause hides all hook errors even when hook-errors.json is populated.
        try #"{"hooks_enabled": false}"#.write(to: configURL, atomically: true, encoding: .utf8)

        let monitor = MacHookErrorMonitor(fileURL: errorsURL, defaults: nil)
        monitor.start()
        defer { monitor.stop() }
        XCTAssertTrue(monitor.visibleErrors.isEmpty)

        // Re-enabling globally while disabling a single rule in hooks.json surfaces only the enabled hook.
        try #"[{"id": "mosaico-dispatch", "enabled": false}, {"id": "inbox-capture", "enabled": true}]"#
            .write(to: hooksURL, atomically: true, encoding: .utf8)
        try #"{"hooks_enabled": true}"#.write(to: configURL, atomically: true, encoding: .utf8)

        let d1 = Date().addingTimeInterval(2.0)
        while monitor.visibleErrors.map(\.hook) != ["inbox-capture"] && Date() < d1 {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(monitor.visibleErrors.map(\.hook), ["inbox-capture"])

        // Pausing globally again via in-place write immediately clears the banner.
        try #"{"hooks_enabled": false}"#.write(to: configURL, atomically: false, encoding: .utf8)
        let d2 = Date().addingTimeInterval(2.0)
        while !monitor.visibleErrors.isEmpty && Date() < d2 {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(monitor.visibleErrors.isEmpty)
    }

    func testDismissalPersistsAcrossMonitorInstancesAndReappearsOnNewerFailure() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-hook-errors-persist-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "spiti.test.hookErrors.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Expected isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let errorsURL = dir.appendingPathComponent("hook-errors.json")
        let failure1 = """
        {"mosaico-dispatch": {"hook": "mosaico-dispatch", "path": "/a", "exit_code": 1, "error": "e1", "timestamp_ms": 1000}}
        """
        try failure1.write(to: errorsURL, atomically: true, encoding: .utf8)

        let monitor1 = MacHookErrorMonitor(fileURL: errorsURL, defaults: defaults)
        monitor1.refresh()
        XCTAssertEqual(monitor1.visibleErrors.count, 1)
        monitor1.dismissAll()
        XCTAssertTrue(monitor1.visibleErrors.isEmpty)

        // New monitor (simulating relaunch / new window) stays dismissed for the same failure.
        let monitor2 = MacHookErrorMonitor(fileURL: errorsURL, defaults: defaults)
        monitor2.refresh()
        XCTAssertTrue(monitor2.visibleErrors.isEmpty)

        // A newer failure for the same hook reappears.
        let failure2 = """
        {"mosaico-dispatch": {"hook": "mosaico-dispatch", "path": "/a", "exit_code": 1, "error": "e2", "timestamp_ms": 2000}}
        """
        try failure2.write(to: errorsURL, atomically: true, encoding: .utf8)
        monitor2.refresh()
        XCTAssertEqual(monitor2.visibleErrors.count, 1)
        XCTAssertEqual(monitor2.visibleErrors.first?.timestampMs, 2000)
    }
}

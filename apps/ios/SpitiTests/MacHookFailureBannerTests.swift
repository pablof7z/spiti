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
        let monitor = MacHookErrorMonitor(fileURL: fileURL)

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
        let monitor = MacHookErrorMonitor(fileURL: fileURL)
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
        let monitor = MacHookErrorMonitor(fileURL: fileURL)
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
}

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
}

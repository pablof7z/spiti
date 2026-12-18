import Foundation
import XCTest
@testable import Spiti

final class MainThreadHitchWatchdogTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var tempDir: URL!

    override func setUpWithError() throws {
        suiteName = "MainThreadHitchWatchdogTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        tempDir = URL.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testDisabledByDefault() {
        let watchdog = MainThreadHitchWatchdog(
            preferences: defaults,
            reportsDirectoryProvider: { self.tempDir }
        )
        watchdog.configure(preferences: defaults)
        XCTAssertFalse(watchdog.isEnabled)
        XCTAssertFalse(defaults.bool(forKey: MainThreadHitchWatchdog.enabledDefaultsKey))
    }

    func testTogglePersistsPreference() {
        let watchdog = MainThreadHitchWatchdog(
            preferences: defaults,
            reportsDirectoryProvider: { self.tempDir }
        )
        watchdog.setEnabled(true)
        XCTAssertTrue(watchdog.isEnabled)
        XCTAssertTrue(defaults.bool(forKey: MainThreadHitchWatchdog.enabledDefaultsKey))

        watchdog.setEnabled(false)
        XCTAssertFalse(watchdog.isEnabled)
        XCTAssertFalse(defaults.bool(forKey: MainThreadHitchWatchdog.enabledDefaultsKey))
    }

    func testCapturesSyntheticMainThreadHitch() throws {
        let watchdog = MainThreadHitchWatchdog(
            preferences: defaults,
            thresholdMs: 60,
            pollIntervalMs: 20,
            cooldownSeconds: 1.0,
            maxReports: 5,
            reportsDirectoryProvider: { self.tempDir }
        )
        watchdog.setEnabled(true)
        defer { watchdog.setEnabled(false) }

        // Allow one initial tick so main-thread metadata is recorded and first ping is sent.
        let warmup = expectation(description: "warmup")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            warmup.fulfill()
        }
        wait(for: [warmup], timeout: 1.0)

        // Intentionally block the main thread longer than thresholdMs (60ms).
        Thread.sleep(forTimeInterval: 0.22)

        // Wait briefly for the background queue to finish writing the JSON report.
        let deadline = Date().addingTimeInterval(1.5)
        var files: [URL] = []
        while Date() < deadline {
            files = watchdog.reportFiles()
            if !files.isEmpty { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }

        XCTAssertEqual(files.count, 1, "Expected one hitch report to be written")
        let data = try Data(contentsOf: files[0])
        let report = try JSONDecoder().decode(MainThreadHitchWatchdog.HitchReport.self, from: data)
        XCTAssertGreaterThanOrEqual(report.durationMs, 60)
        XCTAssertEqual(report.thresholdMs, 60)
        #if arch(arm64)
        XCTAssertFalse(report.frames.isEmpty, "Expected captured ARM64 stack frames")
        #endif

        watchdog.clearReports()
        XCTAssertTrue(watchdog.reportFiles().isEmpty)
    }
}

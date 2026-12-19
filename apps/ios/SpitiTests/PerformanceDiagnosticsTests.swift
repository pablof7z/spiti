import Foundation
import XCTest
@testable import Spiti

final class PerformanceDiagnosticsTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var tempDir: URL!

    override func setUpWithError() throws {
        suiteName = "PerformanceDiagnosticsTests.\(UUID().uuidString)"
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

    // MARK: - Percentiles, Hitch Time Ratio, Health Bands

    func testPercentilesAndHealthBandThresholds() {
        let durations = (1...20).map { $0 * 100 } // 100..2000 ms, sum = 21_000 ms
        let reports = durations.enumerated().map { idx, ms in
            makeReport(
                timestamp: String(format: "2026-12-19T12:00:%02d.000Z", idx),
                durationMs: ms,
                buildNumber: "26"
            )
        }

        // Under 10s monitored -> ratio and healthBand are nil
        let shortSummary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: reports,
            activeMonitoredSeconds: 9.9
        )
        XCTAssertEqual(shortSummary.totalHitches, 20)
        XCTAssertEqual(shortSummary.totalHitchDurationMs, 21_000)
        XCTAssertEqual(shortSummary.p50DurationMs, 1000)
        XCTAssertEqual(shortSummary.p95DurationMs, 1900)
        XCTAssertEqual(shortSummary.maxDurationMs, 2000)
        XCTAssertNil(shortSummary.hitchTimeRatioMsPerSec)
        XCTAssertNil(shortSummary.healthBand)

        // Exactly 10.0 ms/s -> .good (21_000 ms / 2_100 s)
        let goodSummary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: reports,
            activeMonitoredSeconds: 2_100
        )
        XCTAssertEqual(goodSummary.hitchTimeRatioMsPerSec ?? -1, 10.0, accuracy: 0.001)
        XCTAssertEqual(goodSummary.healthBand, .good)

        // Exactly 25.0 ms/s -> .fair (21_000 ms / 840 s)
        let fairSummary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: reports,
            activeMonitoredSeconds: 840
        )
        XCTAssertEqual(fairSummary.hitchTimeRatioMsPerSec ?? -1, 25.0, accuracy: 0.001)
        XCTAssertEqual(fairSummary.healthBand, .fair)

        // Above 25.0 ms/s -> .needsAttention (21_000 ms / 800 s = 26.25 ms/s)
        let badSummary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: reports,
            activeMonitoredSeconds: 800
        )
        XCTAssertEqual(badSummary.hitchTimeRatioMsPerSec ?? -1, 26.25, accuracy: 0.001)
        XCTAssertEqual(badSummary.healthBand, .needsAttention)
    }

    // MARK: - Stack Parsing & Signature Grouping

    func testBlameFrameSkipsPlumbingAndGroupsIdenticalSignatures() {
        let appStackA = [
            " 0 libsystem_kernel.dylib       0x00018a000010 __psynch_mutexwait + 8",
            " 1 libobjc.A.dylib              0x00018a000020 objc_msgSend + 32",
            " 2 libswiftCore.dylib           0x00018a000030 swift_bridgeObjectRetain + 16",
            " 3 Spiti                        0x000104a1b2c0 -[SegmentedProseTextView layoutSubviews] + 84",
            " 4 UIKitCore                    0x00018c000100 -[UIView layoutIfNeeded] + 44",
        ]
        let appStackB = [
            " 0 libsystem_malloc.dylib       0x00018a000040 malloc + 12",
            " 1 CoreFoundation               0x00018a000050 __CFRunLoopDoObservers + 200",
            " 2 Spiti                        0x000104a1b2f0 -[SegmentedProseTextView layoutSubviews] + 128",
        ]
        let frameworkStack = [
            " 0 libsystem_kernel.dylib       0x00018a000010 mach_msg2_trap + 8",
            " 1 CoreFoundation               0x00018a000050 CFRunLoopRunSpecific + 312",
            " 2 AppKit                       0x00018a000060 -[NSApplication run] + 100",
            " 3 QuartzCore                   0x00018b000070 _ZN2CA11Transaction6commitEv + 188",
        ]

        let reports = [
            makeReport(timestamp: "2026-12-19T12:01:00.000Z", durationMs: 300, frames: appStackA),
            makeReport(timestamp: "2026-12-19T12:02:00.000Z", durationMs: 500, frames: appStackB),
            makeReport(timestamp: "2026-12-19T12:03:00.000Z", durationMs: 600, frames: frameworkStack),
        ]

        let summary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: reports,
            activeMonitoredSeconds: 120
        )

        XCTAssertEqual(summary.signatureGroups.count, 2)

        // First group by totalDurationMs: Spiti (800ms total, 2x) > QuartzCore (600ms total, 1x)
        let first = summary.signatureGroups[0]
        XCTAssertEqual(first.module, "Spiti")
        XCTAssertEqual(first.symbol, "-[SegmentedProseTextView layoutSubviews]")
        XCTAssertTrue(first.isAppFrame)
        XCTAssertEqual(first.count, 2)
        XCTAssertEqual(first.totalDurationMs, 800)
        XCTAssertEqual(first.maxDurationMs, 500)

        let second = summary.signatureGroups[1]
        XCTAssertEqual(second.module, "QuartzCore")
        XCTAssertEqual(second.symbol, "_ZN2CA11Transaction6commitEv")
        XCTAssertFalse(second.isAppFrame)
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(second.totalDurationMs, 600)
    }

    // MARK: - Build-over-Build Grouping

    func testBuildGroupingOrdersNewestBuildFirst() {
        let reports = [
            makeReport(timestamp: "2026-12-18T10:00:00.000Z", durationMs: 250, appVersion: "1.0", buildNumber: "9"),
            makeReport(timestamp: "2026-12-19T10:00:00.000Z", durationMs: 400, appVersion: "1.0", buildNumber: "100"),
            makeReport(timestamp: "2026-12-19T09:00:00.000Z", durationMs: 180, appVersion: "1.0", buildNumber: "26"),
            makeReport(timestamp: "2026-12-19T09:30:00.000Z", durationMs: 320, appVersion: "1.0", buildNumber: "26"),
        ]

        let summary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: reports,
            activeMonitoredSeconds: 60
        )

        XCTAssertEqual(summary.buildSummaries.map(\.buildNumber), ["100", "26", "9"])
        XCTAssertEqual(summary.buildSummaries[1].count, 2)
        XCTAssertEqual(summary.buildSummaries[1].maxDurationMs, 320)
        XCTAssertEqual(summary.buildSummaries[1].totalDurationMs, 500)
    }

    // MARK: - Decoding Reports Without Breadcrumbs & Corrupt File Tolerance

    func testLoadReportsDecodesOlderSchemaWithoutBreadcrumbsAndSkipsCorruptFiles() throws {
        let reportWithoutBreadcrumbsJSON = """
        {
          "appVersion": "1.0",
          "buildNumber": "25",
          "durationMs": 240,
          "frames": [
            " 0 Spiti                        0x000104a1b2c0 save_note + 12"
          ],
          "platform": "macCatalyst",
          "thresholdMs": 150,
          "timestamp": "2026-12-18T15:00:00.000Z"
        }
        """
        let newerReportJSON = """
        {
          "appVersion": "1.0",
          "breadcrumbs": [
            {
              "category": "navigation",
              "detail": "Opened README.md",
              "timestamp": "2026-12-19T15:00:00.000Z"
            }
          ],
          "buildNumber": "26",
          "durationMs": 310,
          "frames": [
            " 0 QuartzCore                   0x00018a000010 commit + 4"
          ],
          "platform": "iOS",
          "thresholdMs": 150,
          "timestamp": "2026-12-19T15:00:01.000Z"
        }
        """

        try reportWithoutBreadcrumbsJSON.write(
            to: tempDir.appendingPathComponent("hitch-older.json"),
            atomically: true,
            encoding: .utf8
        )
        try newerReportJSON.write(
            to: tempDir.appendingPathComponent("hitch-newer.json"),
            atomically: true,
            encoding: .utf8
        )
        try "{ not valid json".write(
            to: tempDir.appendingPathComponent("hitch-corrupt.json"),
            atomically: true,
            encoding: .utf8
        )

        let watchdog = MainThreadHitchWatchdog(
            preferences: defaults,
            reportsDirectoryProvider: { self.tempDir }
        )

        let loaded = watchdog.loadReports()
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded[0].buildNumber, "26")
        XCTAssertEqual(loaded[0].breadcrumbs?.count, 1)
        XCTAssertEqual(loaded[0].breadcrumbs?.first?.detail, "Opened README.md")
        XCTAssertEqual(loaded[1].buildNumber, "25")
        XCTAssertNil(loaded[1].breadcrumbs)
    }

    // MARK: - Breadcrumb Ring Buffer & Watchdog Capture

    func testBreadcrumbsNoOpWhenDisabledAndCappedAt16WhenEnabled() {
        let watchdog = MainThreadHitchWatchdog(
            preferences: defaults,
            reportsDirectoryProvider: { self.tempDir }
        )

        var evaluatedWhileDisabled = false
        watchdog.recordBreadcrumb(category: "navigation", detail: {
            evaluatedWhileDisabled = true
            return "Should not run"
        }())
        XCTAssertFalse(evaluatedWhileDisabled, "Detail autoclosure must not evaluate when watchdog is off")
        XCTAssertTrue(watchdog.recentBreadcrumbs.isEmpty)

        watchdog.setEnabled(true)
        defer { watchdog.setEnabled(false) }

        for i in 1...20 {
            watchdog.recordBreadcrumb(category: "navigation", detail: "Note \(i)")
        }

        let crumbs = watchdog.recentBreadcrumbs
        XCTAssertEqual(crumbs.count, MainThreadHitchWatchdog.maxBreadcrumbs)
        XCTAssertEqual(crumbs.first?.detail, "Note 5")
        XCTAssertEqual(crumbs.last?.detail, "Note 20")
    }

    func testCapturedSyntheticHitchIncludesBreadcrumbsAndClearsMonitoredSeconds() throws {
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

        watchdog.recordBreadcrumb(category: "navigation", detail: "Opened plan.md")
        watchdog.recordBreadcrumb(category: "save", detail: "Saved plan.md")

        let warmup = expectation(description: "warmup")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            warmup.fulfill()
        }
        wait(for: [warmup], timeout: 1.0)

        Thread.sleep(forTimeInterval: 0.22)

        let deadline = Date().addingTimeInterval(1.5)
        var reports: [MainThreadHitchWatchdog.HitchReport] = []
        while Date() < deadline {
            reports = watchdog.loadReports()
            if !reports.isEmpty { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }

        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports[0].breadcrumbs?.map(\.detail), ["Opened plan.md", "Saved plan.md"])
        XCTAssertGreaterThan(watchdog.activeMonitoredSeconds, 0)

        watchdog.clearReports()
        XCTAssertTrue(watchdog.loadReports().isEmpty)
        XCTAssertEqual(watchdog.activeMonitoredSeconds, 0)
        XCTAssertEqual(
            defaults.double(forKey: MainThreadHitchWatchdog.monitoredSecondsDefaultsKey()),
            0
        )
    }

    // MARK: - Markdown Formatting & Process Vitals

    func testMarkdownSummaryAndReportIncludeKeyMetricsAndFrames() {
        let report = makeReport(
            timestamp: "2026-12-19T12:34:56.000Z",
            durationMs: 420,
            appVersion: "1.0",
            buildNumber: "26",
            frames: [
                " 0 libsystem_kernel.dylib       0x00018a000010 mach_msg2_trap + 8",
                " 1 Spiti                        0x000104a1b2c0 $s5Spiti14WorkspaceStoreC4edit + 44",
            ],
            breadcrumbs: [
                MainThreadHitchWatchdog.HitchBreadcrumb(
                    timestamp: "2026-12-19T12:34:55.500Z",
                    category: "save",
                    detail: "Saved notes.md"
                ),
            ]
        )

        let summary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: [report],
            activeMonitoredSeconds: 100
        )
        let vitals = ProcessVitals(
            memoryFootprintBytes: 128 * 1024 * 1024,
            processUptimeSeconds: 615
        )

        let summaryMarkdown = PerformanceDiagnosticsAnalyzer.markdownSummary(for: summary, vitals: vitals)
        XCTAssertTrue(summaryMarkdown.contains("Good"))
        XCTAssertTrue(summaryMarkdown.contains("4.2 ms/s"))
        XCTAssertTrue(summaryMarkdown.contains("v1.0 (26)"))
        XCTAssertTrue(summaryMarkdown.contains("$s5Spiti14WorkspaceStoreC4edit"))

        let reportMarkdown = PerformanceDiagnosticsAnalyzer.markdownReport(for: report)
        XCTAssertTrue(reportMarkdown.contains("420 ms"))
        XCTAssertTrue(reportMarkdown.contains("Saved notes.md"))
        XCTAssertTrue(reportMarkdown.contains("* 1 Spiti $s5Spiti14WorkspaceStoreC4edit"))
    }

    func testCaptureCurrentProcessVitalsReturnsPlausibleMetrics() {
        let vitals = ProcessVitals.captureCurrent()
        XCTAssertNotNil(vitals.memoryFootprintBytes)
        XCTAssertGreaterThan(vitals.memoryFootprintBytes ?? 0, 0)
        XCTAssertGreaterThanOrEqual(vitals.processUptimeSeconds, 0)
    }

    func testHitchTimeRatioScopesToCurrentBuildWhenProvided() {
        let reports = [
            makeReport(timestamp: "2026-12-18T10:00:00.000Z", durationMs: 5000, buildNumber: "25"),
            makeReport(timestamp: "2026-12-19T10:00:00.000Z", durationMs: 200, buildNumber: "26"),
        ]
        let summary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: reports,
            activeMonitoredSeconds: 100,
            currentBuildNumber: "26"
        )
        XCTAssertEqual(summary.totalHitches, 2)
        XCTAssertEqual(summary.hitchTimeRatioMsPerSec ?? -1, 2.0, accuracy: 0.001)
        XCTAssertEqual(summary.healthBand, .good)
    }

    // MARK: - Helpers

    private func makeReport(
        timestamp: String,
        durationMs: Int,
        appVersion: String = "1.0",
        buildNumber: String = "26",
        platform: String = "macCatalyst",
        frames: [String] = [" 0 Spiti                        0x000104a1b2c0 work + 16"],
        breadcrumbs: [MainThreadHitchWatchdog.HitchBreadcrumb]? = nil
    ) -> MainThreadHitchWatchdog.HitchReport {
        MainThreadHitchWatchdog.HitchReport(
            timestamp: timestamp,
            durationMs: durationMs,
            thresholdMs: 150,
            appVersion: appVersion,
            buildNumber: buildNumber,
            platform: platform,
            frames: frames,
            breadcrumbs: breadcrumbs
        )
    }
}

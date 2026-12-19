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
        XCTAssertGreaterThan(watchdog.activeMonitoredSeconds, 0)

        watchdog.clearHistory()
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

    // MARK: - Accumulated History & Trends

    func testHistoryAccumulatesAcrossClearReportsAndResetsOnClearHistory() throws {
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
        watchdog.setEnabled(false)

        let historyBeforeClear = watchdog.loadHistory()
        XCTAssertEqual(historyBeforeClear.daily.count, 1)
        XCTAssertEqual(historyBeforeClear.daily[0].hitchCount, 1)
        XCTAssertGreaterThanOrEqual(historyBeforeClear.daily[0].totalHitchMs, 60)
        XCTAssertGreaterThan(historyBeforeClear.daily[0].monitoredSeconds, 0)
        XCTAssertEqual(historyBeforeClear.daily[0].histogramBins.reduce(0, +), 1)
        XCTAssertEqual(historyBeforeClear.builds.count, 1)
        XCTAssertEqual(historyBeforeClear.builds[0].hitchCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: watchdog.historyFileURL.path))
        XCTAssertFalse(watchdog.reportFiles().contains(watchdog.historyFileURL))

        // Clearing raw stack reports preserves accumulated trend history.
        watchdog.clearReports()
        XCTAssertTrue(watchdog.loadReports().isEmpty)
        let historyAfterClearReports = watchdog.loadHistory()
        XCTAssertEqual(historyAfterClearReports.daily.count, 1)
        XCTAssertEqual(historyAfterClearReports.daily[0].hitchCount, 1)
        XCTAssertEqual(historyAfterClearReports.builds.count, 1)
        XCTAssertEqual(historyAfterClearReports.builds[0].hitchCount, 1)

        // A fresh watchdog instance reads the persisted history from disk.
        let reloadedWatchdog = MainThreadHitchWatchdog(
            preferences: defaults,
            reportsDirectoryProvider: { self.tempDir }
        )
        XCTAssertEqual(reloadedWatchdog.loadHistory().daily.first?.hitchCount, 1)
        XCTAssertEqual(reloadedWatchdog.loadHistory().builds.first?.hitchCount, 1)

        // Explicit clearHistory resets history and active monitored seconds.
        watchdog.clearHistory()
        XCTAssertEqual(watchdog.loadHistory(), .empty)
        XCTAssertEqual(watchdog.activeMonitoredSeconds, 0)
        XCTAssertEqual(
            defaults.double(forKey: MainThreadHitchWatchdog.monitoredSecondsDefaultsKey()),
            0
        )
        let afterResetWatchdog = MainThreadHitchWatchdog(
            preferences: defaults,
            reportsDirectoryProvider: { self.tempDir }
        )
        XCTAssertEqual(afterResetWatchdog.loadHistory(), .empty)
    }

    func testTrendDetectionIdentifiesImprovingSteadyAndRegressing() throws {
        let refDate = try XCTUnwrap(PerformanceRollupBucket.date(fromDayKey: "2026-12-19"))

        // Weighted 7-day baseline: (1200 + 800) ms / (120 + 80) s = 10.0 ms/s
        let priorDays = [
            PerformanceRollupBucket(
                id: "2026-12-18",
                label: "2026-12-18",
                monitoredSeconds: 120,
                hitchCount: 4,
                totalHitchMs: 1200,
                maxHitchMs: 400
            ),
            PerformanceRollupBucket(
                id: "2026-12-17",
                label: "2026-12-17",
                monitoredSeconds: 80,
                hitchCount: 2,
                totalHitchMs: 800,
                maxHitchMs: 450
            ),
            // Older than 7-day window; must be ignored in baseline
            PerformanceRollupBucket(
                id: "2026-12-01",
                label: "2026-12-01",
                monitoredSeconds: 100,
                hitchCount: 50,
                totalHitchMs: 50_000,
                maxHitchMs: 2000
            ),
        ]

        // Improving: 5.2 ms/s vs 10.0 ms/s (-48%)
        let improvingHistory = PerformanceHistorySnapshot(
            daily: [
                PerformanceRollupBucket(
                    id: "2026-12-19",
                    label: "2026-12-19",
                    monitoredSeconds: 100,
                    hitchCount: 2,
                    totalHitchMs: 520,
                    maxHitchMs: 300
                ),
            ] + priorDays,
            builds: []
        )
        let improvingSummary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: [],
            activeMonitoredSeconds: 100,
            history: improvingHistory,
            referenceDate: refDate
        )
        XCTAssertEqual(improvingSummary.trend?.direction, .improving)
        XCTAssertEqual(improvingSummary.trend?.percentDelta, -48)
        XCTAssertEqual(improvingSummary.trend?.comparisonLabel, "vs 7-day avg")
        XCTAssertEqual(improvingSummary.trend?.summaryText, "Improving · -48% vs 7-day avg")
        XCTAssertEqual(improvingSummary.trend?.compactBadgeText, "↓ -48%")

        // Regressing: 16.5 ms/s vs 10.0 ms/s (+65%)
        let regressingHistory = PerformanceHistorySnapshot(
            daily: [
                PerformanceRollupBucket(
                    id: "2026-12-19",
                    label: "2026-12-19",
                    monitoredSeconds: 100,
                    hitchCount: 5,
                    totalHitchMs: 1650,
                    maxHitchMs: 500
                ),
            ] + priorDays,
            builds: []
        )
        let regressingSummary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: [],
            activeMonitoredSeconds: 100,
            history: regressingHistory,
            referenceDate: refDate
        )
        XCTAssertEqual(regressingSummary.trend?.direction, .regressing)
        XCTAssertEqual(regressingSummary.trend?.percentDelta, 65)
        XCTAssertEqual(regressingSummary.trend?.summaryText, "Regression · +65% vs 7-day avg")
        XCTAssertEqual(regressingSummary.trend?.compactBadgeText, "↑ +65%")

        // Steady: 11.0 ms/s vs 10.0 ms/s (+10%)
        let steadyHistory = PerformanceHistorySnapshot(
            daily: [
                PerformanceRollupBucket(
                    id: "2026-12-19",
                    label: "2026-12-19",
                    monitoredSeconds: 100,
                    hitchCount: 3,
                    totalHitchMs: 1100,
                    maxHitchMs: 420
                ),
            ] + priorDays,
            builds: []
        )
        let steadySummary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: [],
            activeMonitoredSeconds: 100,
            history: steadyHistory,
            referenceDate: refDate
        )
        XCTAssertEqual(steadySummary.trend?.direction, .steady)
        XCTAssertEqual(steadySummary.trend?.summaryText, "Steady · vs 7-day avg")
        XCTAssertNil(steadySummary.trend?.compactBadgeText)

        // Zero-baseline edge cases: > 5.0 ms/s -> regressing; <= 5.0 ms/s -> steady
        let zeroBaselinePrior = [
            PerformanceRollupBucket(
                id: "2026-12-18",
                label: "2026-12-18",
                monitoredSeconds: 120,
                hitchCount: 0,
                totalHitchMs: 0,
                maxHitchMs: 0
            ),
        ]
        let zeroRegressing = PerformanceDiagnosticsAnalyzer.analyze(
            reports: [],
            activeMonitoredSeconds: 100,
            history: PerformanceHistorySnapshot(
                daily: [
                    PerformanceRollupBucket(
                        id: "2026-12-19",
                        label: "2026-12-19",
                        monitoredSeconds: 100,
                        hitchCount: 2,
                        totalHitchMs: 600,
                        maxHitchMs: 350
                    ),
                ] + zeroBaselinePrior,
                builds: []
            ),
            referenceDate: refDate
        )
        XCTAssertEqual(zeroRegressing.trend?.direction, .regressing)

        let zeroSteady = PerformanceDiagnosticsAnalyzer.analyze(
            reports: [],
            activeMonitoredSeconds: 100,
            history: PerformanceHistorySnapshot(
                daily: [
                    PerformanceRollupBucket(
                        id: "2026-12-19",
                        label: "2026-12-19",
                        monitoredSeconds: 100,
                        hitchCount: 1,
                        totalHitchMs: 400,
                        maxHitchMs: 400
                    ),
                ] + zeroBaselinePrior,
                builds: []
            ),
            referenceDate: refDate
        )
        XCTAssertEqual(zeroSteady.trend?.direction, .steady)

        // Fallback to build-over-build comparison when no daily baseline exists
        let buildFallbackHistory = PerformanceHistorySnapshot(
            daily: [
                PerformanceRollupBucket(
                    id: "2026-12-19",
                    label: "2026-12-19",
                    monitoredSeconds: 60,
                    hitchCount: 1,
                    totalHitchMs: 300,
                    maxHitchMs: 300
                ),
            ],
            builds: [
                PerformanceRollupBucket(
                    id: "1.0 (26)",
                    label: "v1.0 (26)",
                    monitoredSeconds: 100,
                    hitchCount: 1,
                    totalHitchMs: 400,
                    maxHitchMs: 400
                ),
                PerformanceRollupBucket(
                    id: "1.0 (25)",
                    label: "v1.0 (25)",
                    monitoredSeconds: 100,
                    hitchCount: 4,
                    totalHitchMs: 1000,
                    maxHitchMs: 350
                ),
            ]
        )
        let fallbackSummary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: [],
            activeMonitoredSeconds: 100,
            history: buildFallbackHistory,
            referenceDate: refDate
        )
        XCTAssertEqual(fallbackSummary.trend?.direction, .improving)
        XCTAssertEqual(fallbackSummary.trend?.percentDelta, -60)
        XCTAssertEqual(fallbackSummary.trend?.comparisonLabel, "vs previous build")
        XCTAssertEqual(fallbackSummary.trend?.summaryText, "Improving · -60% vs previous build")

        // Markdown summary surfaces trend and daily history
        let md = PerformanceDiagnosticsAnalyzer.markdownSummary(
            for: fallbackSummary,
            vitals: ProcessVitals(memoryFootprintBytes: 64 * 1024 * 1024, processUptimeSeconds: 120)
        )
        XCTAssertTrue(md.contains("Improving · -60% vs previous build"))
        XCTAssertTrue(md.contains("## Daily History"))
        XCTAssertTrue(md.contains("v1.0 (26)"))
        XCTAssertTrue(md.contains("v1.0 (25)"))
    }

    func testSeedHistoryFromLegacyReportsDoesNotDoubleCount() throws {
        let reportA = """
        {
          "appVersion": "1.0",
          "buildNumber": "25",
          "durationMs": 240,
          "frames": [" 0 Spiti 0x000104a1b2c0 work + 12"],
          "platform": "macCatalyst",
          "thresholdMs": 150,
          "timestamp": "2026-12-18T15:00:00.000Z"
        }
        """
        let reportB = """
        {
          "appVersion": "1.0",
          "buildNumber": "26",
          "durationMs": 420,
          "frames": [" 0 Spiti 0x000104a1b2c0 work + 16"],
          "platform": "macCatalyst",
          "thresholdMs": 150,
          "timestamp": "2026-12-19T15:00:00.000Z"
        }
        """
        try reportA.write(
            to: tempDir.appendingPathComponent("hitch-20261218-150000-000-240ms.json"),
            atomically: true,
            encoding: .utf8
        )
        try reportB.write(
            to: tempDir.appendingPathComponent("hitch-20261219-150000-000-420ms.json"),
            atomically: true,
            encoding: .utf8
        )
        defaults.set(200.0, forKey: MainThreadHitchWatchdog.monitoredSecondsDefaultsKey(buildNumber: "26"))

        let watchdog = MainThreadHitchWatchdog(
            preferences: defaults,
            reportsDirectoryProvider: { self.tempDir }
        )

        let first = watchdog.loadHistory()
        let second = watchdog.loadHistory()
        XCTAssertEqual(first, second)

        // Fresh instance against the same directory also reads performance-history.json without re-seeding
        let secondInstance = MainThreadHitchWatchdog(
            preferences: defaults,
            reportsDirectoryProvider: { self.tempDir }
        )
        let third = secondInstance.loadHistory()
        XCTAssertEqual(first, third)

        XCTAssertEqual(first.builds.count, 2)
        XCTAssertEqual(first.builds[0].id, "1.0 (26)")
        XCTAssertEqual(first.builds[0].hitchCount, 1)
        XCTAssertEqual(first.builds[0].totalHitchMs, 420)
        XCTAssertEqual(first.builds[0].monitoredSeconds, 200.0, accuracy: 0.001)
        XCTAssertEqual(first.builds[1].id, "1.0 (25)")
        XCTAssertEqual(first.builds[1].hitchCount, 1)
        XCTAssertEqual(first.builds[1].totalHitchMs, 240)

        // performance-history.json exists and is never returned by reportFiles()
        XCTAssertTrue(FileManager.default.fileExists(atPath: watchdog.historyFileURL.path))
        let reportURLs = watchdog.reportFiles()
        XCTAssertEqual(reportURLs.count, 2)
        XCTAssertFalse(reportURLs.contains { $0.lastPathComponent == MainThreadHitchWatchdog.historyFileName })
    }

    func testRollupBucketEstimatedP95AndHistogramBins() {
        var bucket = PerformanceRollupBucket(id: "2026-12-19", label: "2026-12-19")
        XCTAssertNil(bucket.estimatedP95DurationMs)
        XCTAssertNil(bucket.hitchTimeRatioMsPerSec)
        XCTAssertNil(bucket.healthBand)

        // Place one sample in each of the 6 bins: [150..<200, 200..<300, 300..<500, 500..<1000, 1000..<2000, 2000+]
        let samples = [160, 250, 420, 750, 1500, 2400]
        for ms in samples {
            bucket.recordHitch(durationMs: ms)
        }
        XCTAssertEqual(bucket.hitchCount, 6)
        XCTAssertEqual(bucket.totalHitchMs, samples.reduce(0, +))
        XCTAssertEqual(bucket.maxHitchMs, 2400)
        XCTAssertEqual(bucket.histogramBins, [1, 1, 1, 1, 1, 1])
        // 6 samples -> p95 rank = ceil(5.7) = 6 -> bin 5 -> maxHitchMs (2400)
        XCTAssertEqual(bucket.estimatedP95DurationMs, 2400)

        // Heavy low-latency bucket: 19 hitches in [150..<200) and 1 in [300..<500)
        var fastBucket = PerformanceRollupBucket(
            id: "1.0 (26)",
            label: "v1.0 (26)",
            monitoredSeconds: 500
        )
        for _ in 0..<19 {
            fastBucket.recordHitch(durationMs: 175)
        }
        fastBucket.recordHitch(durationMs: 420)
        XCTAssertEqual(fastBucket.histogramBins, [19, 0, 1, 0, 0, 0])
        // 20 samples -> p95 rank = 19 -> bin 0 upper bound (200 ms)
        XCTAssertEqual(fastBucket.estimatedP95DurationMs, 200)
        // (19*175 + 420) / 500 = 3745 / 500 = 7.49 ms/s -> .good
        XCTAssertEqual(fastBucket.hitchTimeRatioMsPerSec ?? -1, 7.49, accuracy: 0.001)
        XCTAssertEqual(fastBucket.healthBand, .good)

        // Single 165 ms sample clamps bin 0 upper bound to maxHitchMs (165 ms)
        var singleBucket = PerformanceRollupBucket(id: "2026-12-18", label: "2026-12-18")
        singleBucket.recordHitch(durationMs: 165)
        XCTAssertEqual(singleBucket.histogramBins, [1, 0, 0, 0, 0, 0])
        XCTAssertEqual(singleBucket.estimatedP95DurationMs, 165)
    }

    // MARK: - Hourly Rollups & History Schema Decoding

    func testHourlyRollupCapAndDecodingWithoutHourlyField() throws {
        // Decoding an existing performance-history.json without "hourly" defaults cleanly to []
        let jsonWithoutHourly = """
        {
          "builds": [
            {
              "hitchCount": 2,
              "histogramBins": [1, 1, 0, 0, 0, 0],
              "id": "1.0 (26)",
              "label": "v1.0 (26)",
              "maxHitchMs": 260,
              "monitoredSeconds": 120,
              "totalHitchMs": 430
            }
          ],
          "daily": [
            {
              "hitchCount": 2,
              "histogramBins": [1, 1, 0, 0, 0, 0],
              "id": "2026-12-19",
              "label": "2026-12-19",
              "maxHitchMs": 260,
              "monitoredSeconds": 120,
              "totalHitchMs": 430
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(
            PerformanceHistorySnapshot.self,
            from: Data(jsonWithoutHourly.utf8)
        )
        XCTAssertTrue(decoded.hourly.isEmpty)
        XCTAssertEqual(decoded.daily.count, 1)
        XCTAssertEqual(decoded.builds.count, 1)

        // Hourly buckets cap at 48 newest hours after normalize()
        let utc = TimeZone(secondsFromGMT: 0)!
        let start = try XCTUnwrap(PerformanceRollupBucket.date(fromHourKey: "2026-12-17 00", timeZone: utc))
        var snapshot = PerformanceHistorySnapshot.empty
        for offset in 0..<60 {
            let date = start.addingTimeInterval(TimeInterval(offset * 3600))
            let key = PerformanceRollupBucket.hourKey(for: date, timeZone: utc)
            snapshot.hourly.append(
                PerformanceRollupBucket(
                    id: key,
                    label: key,
                    monitoredSeconds: 60,
                    hitchCount: 1,
                    totalHitchMs: 200,
                    maxHitchMs: 200
                )
            )
        }
        snapshot.normalize()
        XCTAssertEqual(snapshot.hourly.count, PerformanceHistorySnapshot.maxHourlyBuckets)
        // Newest hour is index 59 (2026-12-19 11), oldest retained is index 12 (2026-12-17 12)
        XCTAssertEqual(snapshot.hourly.first?.id, "2026-12-19 11")
        XCTAssertEqual(snapshot.hourly.last?.id, "2026-12-17 12")
    }

    func testWatchdogSeedsAndAccumulatesHourlyRollups() throws {
        let reportJSON = """
        {
          "appVersion": "1.0",
          "buildNumber": "26",
          "durationMs": 320,
          "frames": [" 0 Spiti 0x000104a1b2c0 work + 16"],
          "platform": "macCatalyst",
          "thresholdMs": 150,
          "timestamp": "2026-12-19T14:25:00.000Z"
        }
        """
        try reportJSON.write(
            to: tempDir.appendingPathComponent("hitch-20261219-142500-000-320ms.json"),
            atomically: true,
            encoding: .utf8
        )

        let watchdog = MainThreadHitchWatchdog(
            preferences: defaults,
            reportsDirectoryProvider: { self.tempDir }
        )
        let history = watchdog.loadHistory()
        XCTAssertEqual(history.hourly.count, 1)
        XCTAssertEqual(history.hourly[0].hitchCount, 1)
        XCTAssertEqual(history.hourly[0].totalHitchMs, 320)
        XCTAssertEqual(history.hourly[0].maxHitchMs, 320)
        XCTAssertNotNil(PerformanceRollupBucket.date(fromHourKey: history.hourly[0].id))
    }

    // MARK: - Direct CPU Sample Reader

    func testLoadCpuSamplesParsesSortsAndHandlesCorruptOrMissingFiles() throws {
        let samplesDir = tempDir.appendingPathComponent("cpu-samples", isDirectory: true)
        try FileManager.default.createDirectory(at: samplesDir, withIntermediateDirectories: true)

        let txtNewer = samplesDir.appendingPathComponent("sample-20261218-152811-pid20837-cpu184.txt")
        let sampleLines = (1...100).map { "line \($0) Thread_1 main" }.joined(separator: "\n")
        try sampleLines.write(to: txtNewer, atomically: true, encoding: .utf8)

        let metaOlder = """
        {
          "pid": 50989,
          "sampleDurationSeconds": 5,
          "sampleFile": "\(samplesDir.path)/sample-20261218-130727-pid50989-cpu77.txt",
          "sampleIntervalMs": 2,
          "sustainedSeconds": 6.0,
          "timestamp": "2026-12-18T13:07:27.120000+00:00",
          "triggerCpuPercent": 77.4
        }
        """
        let metaNewer = """
        {
          "pid": 20837,
          "sampleDurationSeconds": 5,
          "sampleFile": "\(txtNewer.path)",
          "sampleIntervalMs": 2,
          "sustainedSeconds": 6.0,
          "timestamp": "2026-12-18T15:28:11.745086+00:00",
          "triggerCpuPercent": 184.2
        }
        """

        try metaOlder.write(
            to: samplesDir.appendingPathComponent("sample-20261218-130727-pid50989-cpu77.meta.json"),
            atomically: true,
            encoding: .utf8
        )
        try metaNewer.write(
            to: samplesDir.appendingPathComponent("sample-20261218-152811-pid20837-cpu184.meta.json"),
            atomically: true,
            encoding: .utf8
        )
        try "{ broken json".write(
            to: samplesDir.appendingPathComponent("sample-20261218-160000-pid99-cpu50.meta.json"),
            atomically: true,
            encoding: .utf8
        )
        try "ignored".write(
            to: samplesDir.appendingPathComponent("unrelated.json"),
            atomically: true,
            encoding: .utf8
        )

        let loaded = PerformanceDiagnosticsAnalyzer.loadCpuSamples(from: samplesDir, limit: 10)
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded[0].pid, 20837)
        XCTAssertEqual(loaded[0].triggerCpuPercent, 184.2, accuracy: 0.01)
        XCTAssertEqual(loaded[0].sampleDurationSeconds, 5)
        XCTAssertEqual(loaded[0].sampleFilePath, txtNewer.path)
        XCTAssertEqual(loaded[1].pid, 50989)
        XCTAssertEqual(loaded[1].triggerCpuPercent, 77.4, accuracy: 0.01)

        // Limit caps output
        let limited = PerformanceDiagnosticsAnalyzer.loadCpuSamples(from: samplesDir, limit: 1)
        XCTAssertEqual(limited.count, 1)
        XCTAssertEqual(limited[0].pid, 20837)

        // Preview reads bounded line count and returns nil for missing path
        let preview = PerformanceDiagnosticsAnalyzer.loadCpuSamplePreview(at: txtNewer.path, maxLines: 15)
        XCTAssertEqual(preview?.components(separatedBy: .newlines).count, 15)
        XCTAssertTrue(preview?.hasPrefix("line 1 ") == true)
        XCTAssertNil(PerformanceDiagnosticsAnalyzer.loadCpuSamplePreview(at: samplesDir.appendingPathComponent("missing.txt").path))

        // Non-existent directory returns [] cleanly
        let missingDir = tempDir.appendingPathComponent("does-not-exist", isDirectory: true)
        XCTAssertTrue(PerformanceDiagnosticsAnalyzer.loadCpuSamples(from: missingDir).isEmpty)
    }

    // MARK: - Latency Histogram & Cross-Filtering

    func testLatencyHistogramCountsMatchFilteredReportsAndCrossFilter() {
        let stackA = [" 0 Spiti                        0x000104a1b2c0 editor_layout + 12"]
        let stackB = [" 0 Spiti                        0x000104a1b2d0 sidebar_diff + 24"]
        let reports = [
            makeReport(timestamp: "2026-12-19T12:00:00.000Z", durationMs: 175, frames: stackA),
            makeReport(timestamp: "2026-12-19T12:01:00.000Z", durationMs: 240, frames: stackA),
            makeReport(timestamp: "2026-12-19T12:02:00.000Z", durationMs: 380, frames: stackB),
            makeReport(timestamp: "2026-12-19T12:03:00.000Z", durationMs: 720, frames: stackA),
            makeReport(timestamp: "2026-12-19T12:04:00.000Z", durationMs: 1450, frames: stackB),
        ]

        let allBins = PerformanceDiagnosticsAnalyzer.latencyHistogram(from: reports)
        XCTAssertEqual(allBins.map(\.label), ["150–200", "200–300", "300–500", "500–1s", "1s+"])
        XCTAssertEqual(allBins.map(\.count), [1, 1, 1, 1, 1])
        XCTAssertEqual(allBins.map(\.severity), [.good, .good, .fair, .fair, .needsAttention])

        // Cross-filter to stackA culprit
        let keyA = PerformanceDiagnosticsAnalyzer.signatureKey(for: reports[0])
        let filteredA = reports.filter { PerformanceDiagnosticsAnalyzer.signatureKey(for: $0) == keyA }
        let binsA = PerformanceDiagnosticsAnalyzer.latencyHistogram(from: filteredA)
        XCTAssertEqual(binsA.map(\.count), [1, 1, 0, 1, 0])
    }

    // MARK: - Build Annotation Markers & Timeline Exemplars

    func testBuildAnnotationsCaptureBuildTransitionsInTimeRange() throws {
        let refDate = try XCTUnwrap(PerformanceDiagnosticsAnalyzer.parseISODate("2026-12-19T18:00:00.000Z"))
        let reports = [
            // Outside 24H window (3 days old) -> excluded from 24H, included in 7D
            makeReport(timestamp: "2026-12-16T10:00:00.000Z", durationMs: 250, buildNumber: "24"),
            // Inside 24H window: build 25 appears twice, earliest is 08:00Z
            makeReport(timestamp: "2026-12-19T10:00:00.000Z", durationMs: 220, buildNumber: "25"),
            makeReport(timestamp: "2026-12-19T08:00:00.000Z", durationMs: 310, buildNumber: "25"),
            // Build 26 appears at 15:00Z and 16:00Z
            makeReport(timestamp: "2026-12-19T16:00:00.000Z", durationMs: 190, buildNumber: "26"),
            makeReport(timestamp: "2026-12-19T15:00:00.000Z", durationMs: 410, buildNumber: "26"),
        ]

        let markers24H = PerformanceDiagnosticsAnalyzer.buildAnnotations(
            from: reports,
            in: .hours24,
            referenceDate: refDate
        )
        XCTAssertEqual(markers24H.map(\.label), ["b25", "b26"])
        XCTAssertEqual(
            markers24H[0].date,
            PerformanceDiagnosticsAnalyzer.parseISODate("2026-12-19T08:00:00.000Z")
        )
        XCTAssertEqual(
            markers24H[1].date,
            PerformanceDiagnosticsAnalyzer.parseISODate("2026-12-19T15:00:00.000Z")
        )

        let markers7D = PerformanceDiagnosticsAnalyzer.buildAnnotations(
            from: reports,
            in: .days7,
            referenceDate: refDate
        )
        XCTAssertEqual(markers7D.map(\.label), ["b24", "b25", "b26"])
    }

    func testTimelinePointsAttachWorstExemplarPerHourlyBucket() throws {
        let utc = TimeZone(secondsFromGMT: 0)!
        let refDate = try XCTUnwrap(PerformanceDiagnosticsAnalyzer.parseISODate("2026-12-19T16:30:00.000Z"))
        let history = PerformanceHistorySnapshot(
            hourly: [
                PerformanceRollupBucket(
                    id: "2026-12-19 15",
                    label: "2026-12-19 15",
                    monitoredSeconds: 100,
                    hitchCount: 2,
                    totalHitchMs: 700,
                    maxHitchMs: 500
                ),
            ],
            daily: [],
            builds: []
        )
        let reports = [
            makeReport(timestamp: "2026-12-19T15:10:00.000Z", durationMs: 200, buildNumber: "26"),
            makeReport(timestamp: "2026-12-19T15:45:00.000Z", durationMs: 500, buildNumber: "26"),
        ]
        let summary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: reports,
            activeMonitoredSeconds: 100,
            history: history,
            referenceDate: refDate
        )
        let points = PerformanceDiagnosticsAnalyzer.timelinePoints(
            from: summary,
            reports: reports,
            range: .hours24,
            referenceDate: refDate,
            timeZone: utc
        )
        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(points[0].ratio, 7.0, accuracy: 0.001)
        XCTAssertEqual(points[0].worstExemplar?.durationMs, 500)
    }

    func testParseISODateHandlesZOffsetAndZonelessUTCTimestamps() {
        let withZ = PerformanceDiagnosticsAnalyzer.parseISODate("2026-12-19T14:45:51.627Z")
        let withOffset = PerformanceDiagnosticsAnalyzer.parseISODate("2026-12-19T14:45:51.627000+00:00")
        let withoutZone = PerformanceDiagnosticsAnalyzer.parseISODate("2026-12-19T14:45:51.627")
        XCTAssertNotNil(withZ)
        XCTAssertNotNil(withOffset)
        XCTAssertNotNil(withoutZone)
        if let withZ, let withOffset, let withoutZone {
            XCTAssertEqual(withZ.timeIntervalSince1970, withOffset.timeIntervalSince1970, accuracy: 0.001)
            XCTAssertEqual(withZ.timeIntervalSince1970, withoutZone.timeIntervalSince1970, accuracy: 0.001)
        }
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

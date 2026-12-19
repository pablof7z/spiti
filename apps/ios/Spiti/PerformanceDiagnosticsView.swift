import SwiftUI
import UIKit

struct PerformanceDiagnosticsView: View {
    @State private var summary: PerformanceDiagnosticsSummary
    @State private var vitals: ProcessVitals
    @State private var watchdogEnabled: Bool
    @State private var copiedSummary = false

    init() {
        let watchdog = MainThreadHitchWatchdog.shared
        let reports = watchdog.loadReports()
        _summary = State(initialValue: PerformanceDiagnosticsAnalyzer.analyze(
            reports: reports,
            activeMonitoredSeconds: watchdog.activeMonitoredSeconds,
            currentBuildNumber: MainThreadHitchWatchdog.currentBuildNumber
        ))
        _vitals = State(initialValue: ProcessVitals.captureCurrent())
        _watchdogEnabled = State(initialValue: watchdog.isEnabled)
    }

    var body: some View {
        Form {
            overviewSection

            if summary.totalHitches == 0 {
                emptyStateSection
            } else {
                if !summary.buildSummaries.isEmpty {
                    byBuildSection
                }
                if !summary.signatureGroups.isEmpty {
                    topCulpritsSection
                }
                if !summary.recentReports.isEmpty {
                    recentHitchesSection
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Performance Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    reload()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .accessibilityIdentifier("perf-diagnostics-refresh")

                Button {
                    copySummary()
                } label: {
                    Label(
                        copiedSummary ? "Copied Summary" : "Copy Summary",
                        systemImage: copiedSummary ? "checkmark" : "doc.on.doc"
                    )
                }
                .accessibilityIdentifier("perf-diagnostics-copy-summary")
            }
        }
        .onAppear {
            reload()
        }
    }

    // MARK: - Sections

    private var overviewSection: some View {
        Section("Overview") {
            LabeledContent("Health") {
                healthBadge
            }
            .accessibilityIdentifier("perf-diagnostics-health")

            LabeledContent(
                "Hitch Time Ratio",
                value: summary.hitchTimeRatioMsPerSec.map {
                    PerformanceDiagnosticsAnalyzer.formattedHitchRatio($0)
                } ?? "Needs 10s"
            )
            .accessibilityIdentifier("perf-diagnostics-htr")

            LabeledContent("Captured Hitches", value: "\(summary.totalHitches)")
                .accessibilityIdentifier("perf-diagnostics-count")

            if let p50 = summary.p50DurationMs,
               let p95 = summary.p95DurationMs,
               let maxMs = summary.maxDurationMs {
                LabeledContent("p50 / p95 / Max", value: "\(p50) / \(p95) / \(maxMs) ms")
                    .accessibilityIdentifier("perf-diagnostics-percentiles")
            }

            LabeledContent(
                "Memory Footprint",
                value: PerformanceDiagnosticsAnalyzer.formattedMemory(vitals.memoryFootprintBytes)
            )
            .accessibilityIdentifier("perf-diagnostics-memory")

            LabeledContent(
                "Monitored Time",
                value: PerformanceDiagnosticsAnalyzer.formattedDuration(summary.activeMonitoredSeconds)
            )
            .accessibilityIdentifier("perf-diagnostics-monitored-time")
        }
    }

    private var emptyStateSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("No Hitches Recorded")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(
                    watchdogEnabled
                        ? "No main-thread stalls longer than \(MainThreadHitchWatchdog.defaultThresholdMs) ms have been captured while monitoring."
                        : "No main-thread stalls longer than \(MainThreadHitchWatchdog.defaultThresholdMs) ms are stored. Enable Main-Thread Hitch Watchdog in Advanced Settings to monitor responsiveness."
                )
                .font(.footnote)
                .foregroundStyle(HighContrastTint.secondaryText)
            }
            .padding(.vertical, 4)
            .accessibilityIdentifier("perf-diagnostics-empty")
        }
    }

    private var byBuildSection: some View {
        Section("By Build") {
            ForEach(summary.buildSummaries) { build in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("v\(build.appVersion) (\(build.buildNumber))")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text(hitchCountLabel(build.count))
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                    Text("p95 \(build.p95DurationMs) ms · max \(build.maxDurationMs) ms")
                        .font(.caption)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var topCulpritsSection: some View {
        Section("Top Culprits") {
            ForEach(summary.signatureGroups) { group in
                NavigationLink {
                    HitchSignatureDetailView(group: group)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.symbol)
                            .font(.system(.subheadline, design: .monospaced).weight(group.isAppFrame ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        HStack(spacing: 6) {
                            Text(group.module)
                                .font(.caption)
                                .foregroundStyle(group.isAppFrame ? .primary : HighContrastTint.secondaryText)
                            Text("·")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                            Text("\(group.count)× · p95 \(group.p95DurationMs) ms · max \(group.maxDurationMs) ms")
                                .font(.caption)
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var recentHitchesSection: some View {
        Section("Recent Hitches") {
            ForEach(Array(summary.recentReports.prefix(20))) { report in
                NavigationLink {
                    HitchReportDetailView(report: report)
                } label: {
                    HitchReportRow(report: report)
                }
            }
        }
    }

    @ViewBuilder
    private var healthBadge: some View {
        if let band = summary.healthBand {
            HStack(spacing: 6) {
                Image(systemName: healthSymbol(for: band))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(healthColor(for: band))
                Text(band.label)
                    .foregroundStyle(.primary)
            }
        } else {
            Text(watchdogEnabled ? "Collecting" : "Watchdog Off")
                .foregroundStyle(HighContrastTint.secondaryText)
        }
    }

    private func healthSymbol(for band: PerformanceHealthBand) -> String {
        switch band {
        case .good: "checkmark.circle.fill"
        case .fair: "exclamationmark.triangle.fill"
        case .needsAttention: "exclamationmark.octagon.fill"
        }
    }

    private func healthColor(for band: PerformanceHealthBand) -> Color {
        switch band {
        case .good: .green
        case .fair: .orange
        case .needsAttention: .red
        }
    }

    private func hitchCountLabel(_ count: Int) -> String {
        count == 1 ? "1 hitch" : "\(count) hitches"
    }

    private func reload() {
        let watchdog = MainThreadHitchWatchdog.shared
        summary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: watchdog.loadReports(),
            activeMonitoredSeconds: watchdog.activeMonitoredSeconds,
            currentBuildNumber: MainThreadHitchWatchdog.currentBuildNumber
        )
        vitals = ProcessVitals.captureCurrent()
        watchdogEnabled = watchdog.isEnabled
        copiedSummary = false
    }

    private func copySummary() {
        UIPasteboard.general.string = PerformanceDiagnosticsAnalyzer.markdownSummary(
            for: summary,
            vitals: vitals
        )
        copiedSummary = true
    }
}

private struct HitchReportRow: View {
    let report: MainThreadHitchWatchdog.HitchReport

    private var blame: ParsedStackFrame? {
        PerformanceDiagnosticsAnalyzer.blameFrame(for: report)
    }

    private var breadcrumbCount: Int {
        report.breadcrumbs?.count ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("\(report.durationMs) ms")
                    .font(.body.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if breadcrumbCount > 0 {
                    Image(systemName: "list.bullet.indent")
                        .font(.caption)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .accessibilityLabel("\(breadcrumbCount) breadcrumbs")
                }
                Text(PerformanceDiagnosticsAnalyzer.shortTimestamp(report.timestamp))
                    .font(.caption)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
            if let blame {
                Text("\(blame.module) · \(blame.symbol)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 2)
    }
}

struct HitchSignatureDetailView: View {
    let group: HitchSignatureGroup

    var body: some View {
        Form {
            Section("Signature") {
                LabeledContent("Module", value: group.module)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Symbol")
                        .font(.caption)
                        .foregroundStyle(HighContrastTint.secondaryText)
                    Text(group.symbol)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 2)
                LabeledContent("Occurrences", value: "\(group.count)")
                LabeledContent("Total Blocked", value: "\(group.totalDurationMs) ms")
                LabeledContent("p95 / Max", value: "\(group.p95DurationMs) / \(group.maxDurationMs) ms")
            }

            Section("Captured Hitches") {
                ForEach(group.reports) { report in
                    NavigationLink {
                        HitchReportDetailView(report: report)
                    } label: {
                        HitchReportRow(report: report)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(group.module)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct HitchReportDetailView: View {
    let report: MainThreadHitchWatchdog.HitchReport
    @State private var copiedReport = false

    private var parsedFrames: [ParsedStackFrame] {
        PerformanceDiagnosticsAnalyzer.parseFrames(report.frames)
    }

    var body: some View {
        Form {
            Section("Details") {
                LabeledContent("Duration", value: "\(report.durationMs) ms")
                LabeledContent("Threshold", value: "\(report.thresholdMs) ms")
                LabeledContent("Captured", value: PerformanceDiagnosticsAnalyzer.shortTimestamp(report.timestamp))
                LabeledContent("Build", value: "v\(report.appVersion) (\(report.buildNumber))")
                LabeledContent("Platform", value: report.platform)
            }

            if let breadcrumbs = report.breadcrumbs, !breadcrumbs.isEmpty {
                Section("Breadcrumbs") {
                    ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { _, crumb in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(crumb.category)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Text(PerformanceDiagnosticsAnalyzer.shortTimestamp(crumb.timestamp))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                            Text(crumb.detail)
                                .font(.footnote)
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Section("Call Stack") {
                if parsedFrames.isEmpty {
                    Text("No stack frames captured.")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                } else {
                    ForEach(Array(parsedFrames.enumerated()), id: \.offset) { _, frame in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("#\(frame.index)")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                Text(frame.module)
                                    .font(.system(.caption, design: .monospaced).weight(frame.isAppFrame ? .semibold : .regular))
                                    .foregroundStyle(frame.isAppFrame ? .primary : HighContrastTint.secondaryText)
                            }
                            Text(frame.symbol)
                                .font(.system(.caption, design: .monospaced).weight(frame.isAppFrame ? .semibold : .regular))
                                .foregroundStyle(frame.isAppFrame ? .primary : HighContrastTint.secondaryText)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("\(report.durationMs) ms Hitch")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = PerformanceDiagnosticsAnalyzer.markdownReport(for: report)
                    copiedReport = true
                } label: {
                    Label(
                        copiedReport ? "Copied Report" : "Copy Report",
                        systemImage: copiedReport ? "checkmark" : "doc.on.doc"
                    )
                }
                .accessibilityIdentifier("perf-diagnostics-copy-report")
            }
        }
    }
}

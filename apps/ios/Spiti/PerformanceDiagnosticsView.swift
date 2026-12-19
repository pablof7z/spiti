import Charts
import SwiftUI
import UIKit

struct PerformanceDiagnosticsView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var summary: PerformanceDiagnosticsSummary
    @State private var vitals: ProcessVitals
    @State private var cpuSamples: [CpuSampleSummary]
    @State private var watchdogEnabled: Bool
    @State private var selectedRange: PerformanceTimeRange = .hours24
    @State private var selectedCulpritID: String?
    @State private var selectedTimelineDate: Date?
    @State private var inspectedReport: MainThreadHitchWatchdog.HitchReport?
    @State private var inspectedCpuSample: CpuSampleSummary?
    @State private var copiedSummary = false
    @State private var copiedLogsPath = false
    @State private var canvasWidth: CGFloat = 0

    init() {
        let watchdog = MainThreadHitchWatchdog.shared
        let reports = watchdog.loadReports()
        let history = watchdog.loadHistory()
        _summary = State(initialValue: PerformanceDiagnosticsAnalyzer.analyze(
            reports: reports,
            activeMonitoredSeconds: watchdog.activeMonitoredSeconds,
            currentBuildNumber: MainThreadHitchWatchdog.currentBuildNumber,
            history: history
        ))
        _vitals = State(initialValue: ProcessVitals.captureCurrent())
        #if targetEnvironment(macCatalyst)
        _cpuSamples = State(initialValue: PerformanceDiagnosticsAnalyzer.loadCpuSamples())
        #else
        _cpuSamples = State(initialValue: [])
        #endif
        _watchdogEnabled = State(initialValue: watchdog.isEnabled)
    }

    // MARK: - Derived Window State

    private var isWideLayout: Bool {
        if canvasWidth > 0 {
            return canvasWidth >= 720
        }
        return horizontalSizeClass == .regular
    }

    private var kpiColumns: [GridItem] {
        let count = isWideLayout ? 4 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: count)
    }

    private var chartCalendarUnit: Calendar.Component {
        selectedRange == .hours24 ? .hour : .day
    }

    private var rangeReports: [MainThreadHitchWatchdog.HitchReport] {
        PerformanceDiagnosticsAnalyzer.filteredReports(summary.recentReports, in: selectedRange)
    }

    private var rangeSignatureGroups: [HitchSignatureGroup] {
        PerformanceDiagnosticsAnalyzer.signatureGroups(from: rangeReports)
    }

    private var selectedCulpritGroup: HitchSignatureGroup? {
        guard let selectedCulpritID else { return nil }
        return rangeSignatureGroups.first { $0.id == selectedCulpritID }
    }

    private var activeFilteredReports: [MainThreadHitchWatchdog.HitchReport] {
        guard let selectedCulpritID else { return rangeReports }
        return rangeReports.filter {
            PerformanceDiagnosticsAnalyzer.signatureKey(for: $0) == selectedCulpritID
        }
    }

    private var timelinePoints: [TimelineBucketPoint] {
        PerformanceDiagnosticsAnalyzer.timelinePoints(
            from: summary,
            reports: activeFilteredReports,
            range: selectedRange
        )
    }

    private var buildAnnotations: [BuildAnnotationMarker] {
        PerformanceDiagnosticsAnalyzer.buildAnnotations(from: rangeReports, in: selectedRange)
    }

    private var rangeBuckets: [PerformanceRollupBucket] {
        switch selectedRange {
        case .hours24:
            let cutoff = Date().addingTimeInterval(-selectedRange.windowSeconds - 3600)
            return summary.hourlyHistory.filter { bucket in
                guard let date = PerformanceRollupBucket.date(fromHourKey: bucket.id) else { return false }
                return date >= cutoff
            }
        case .days7:
            return Array(summary.dailyHistory.suffix(7))
        case .days30:
            return Array(summary.dailyHistory.suffix(30))
        }
    }

    private var histogramBins: [LatencyHistogramBin] {
        if !activeFilteredReports.isEmpty || selectedCulpritID != nil {
            return PerformanceDiagnosticsAnalyzer.latencyHistogram(from: activeFilteredReports)
        }
        return PerformanceDiagnosticsAnalyzer.latencyHistogram(from: rangeBuckets)
    }

    private var totalHistogramCount: Int {
        histogramBins.reduce(0) { $0 + $1.count }
    }

    private var windowMonitoredSeconds: TimeInterval {
        let bucketSeconds = rangeBuckets.reduce(0.0) { $0 + $1.monitoredSeconds }
        if bucketSeconds > 0 {
            return bucketSeconds
        }
        return summary.activeMonitoredSeconds
    }

    private var windowHitchCount: Int {
        let bucketHitches = rangeBuckets.reduce(0) { $0 + $1.hitchCount }
        return max(bucketHitches, rangeReports.count)
    }

    private var windowTotalHitchMs: Int {
        let bucketMs = rangeBuckets.reduce(0) { $0 + $1.totalHitchMs }
        let reportMs = rangeReports.reduce(0) { $0 + $1.durationMs }
        return max(bucketMs, reportMs)
    }

    private var activeHitchTimeRatio: Double? {
        if windowMonitoredSeconds >= 10.0 {
            return Double(windowTotalHitchMs) / windowMonitoredSeconds
        }
        return summary.hitchTimeRatioMsPerSec
    }

    private var activeHealthBand: PerformanceHealthBand? {
        activeHitchTimeRatio.map(PerformanceHealthBand.from(hitchTimeRatioMsPerSec:))
    }

    private var activeP95Ms: Int? {
        let durations = activeFilteredReports.map(\.durationMs).sorted()
        if let exact = PerformanceDiagnosticsAnalyzer.percentile(0.95, of: durations) {
            return exact
        }
        let maxEstimate = rangeBuckets.compactMap(\.estimatedP95DurationMs).max()
        return maxEstimate
    }

    private var activeP50Ms: Int? {
        let durations = activeFilteredReports.map(\.durationMs).sorted()
        return PerformanceDiagnosticsAnalyzer.percentile(0.50, of: durations)
    }

    private var activeMaxMs: Int? {
        if let maxReport = activeFilteredReports.map(\.durationMs).max() {
            return maxReport
        }
        let maxBucket = rangeBuckets.map(\.maxHitchMs).max() ?? 0
        return maxBucket > 0 ? maxBucket : nil
    }

    private var hitchesPerActiveHour: Double? {
        guard windowMonitoredSeconds >= 10.0 else { return nil }
        return Double(windowHitchCount) / (windowMonitoredSeconds / 3600.0)
    }

    private var p95SparklineSeries: [(index: Int, value: Double)] {
        let values = rangeBuckets.compactMap { bucket -> Double? in
            if let p95 = bucket.estimatedP95DurationMs {
                return Double(p95)
            }
            return bucket.maxHitchMs > 0 ? Double(bucket.maxHitchMs) : nil
        }
        return values.enumerated().map { (index: $0.offset, value: $0.element) }
    }

    private var rateSparklineSeries: [(index: Int, value: Double)] {
        let values = rangeBuckets.compactMap { bucket -> Double? in
            guard bucket.monitoredSeconds >= 10.0 else { return nil }
            return Double(bucket.hitchCount) / (bucket.monitoredSeconds / 3600.0)
        }
        return values.enumerated().map { (index: $0.offset, value: $0.element) }
    }

    private var totalRangeCulpritMs: Int {
        rangeSignatureGroups.reduce(0) { $0 + $1.totalDurationMs }
    }

    private var hasCpuSpikesCard: Bool {
        #if targetEnvironment(macCatalyst)
        !cpuSamples.isEmpty
        #else
        false
        #endif
    }

    private var logsPath: String {
        MainThreadHitchWatchdog.shared.reportsDirectoryURL.path
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerStrip

                kpiGridRow

                chartsRow

                if !rangeSignatureGroups.isEmpty || hasCpuSpikesCard {
                    culpritsAndCpuRow
                }

                if !activeFilteredReports.isEmpty {
                    recentExemplarsCard
                } else if summary.totalHitches == 0 && !hasCpuSpikesCard {
                    emptyCanvasCard
                }
            }
            .padding(isWideLayout ? 20 : 14)
            .frame(maxWidth: 1320, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            canvasWidth = newWidth
        }
        .navigationTitle("Performance Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    copySummary()
                } label: {
                    Label(
                        copiedSummary ? "Copied Summary" : "Copy Summary",
                        systemImage: copiedSummary ? "checkmark" : "doc.on.doc"
                    )
                }
                .accessibilityIdentifier("perf-diagnostics-copy-summary")

                Button {
                    reload()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .accessibilityIdentifier("perf-diagnostics-refresh")

                Menu {
                    if DevicePlatform.isMac {
                        Button {
                            UIPasteboard.general.string = logsPath
                            copiedLogsPath = true
                        } label: {
                            Label(
                                copiedLogsPath ? "Copied Logs Path" : "Copy Logs Path",
                                systemImage: copiedLogsPath ? "checkmark" : "folder"
                            )
                        }
                        .accessibilityIdentifier("perf-diagnostics-copy-logs-path")
                    }

                    Button(role: .destructive) {
                        MainThreadHitchWatchdog.shared.clearReports()
                        selectedCulpritID = nil
                        reload()
                    } label: {
                        Label("Clear Raw Hitch Logs", systemImage: "trash")
                    }
                    .accessibilityIdentifier("perf-diagnostics-clear-logs")

                    Button(role: .destructive) {
                        MainThreadHitchWatchdog.shared.clearHistory()
                        selectedCulpritID = nil
                        reload()
                    } label: {
                        Label("Reset Trend History", systemImage: "arrow.counterclockwise")
                    }
                    .accessibilityIdentifier("perf-diagnostics-reset-history")
                } label: {
                    Label("More Actions", systemImage: "ellipsis.circle")
                }
                .accessibilityIdentifier("perf-diagnostics-more-menu")
            }
        }
        .sheet(item: $inspectedReport) { report in
            ExemplarInspectorView(report: report)
        }
        .sheet(item: $inspectedCpuSample) { sample in
            CpuSampleInspectorView(sample: sample)
        }
        .onChange(of: selectedRange) { _, _ in
            if let id = selectedCulpritID,
               !rangeSignatureGroups.contains(where: { $0.id == id }) {
                selectedCulpritID = nil
            }
        }
        .onChange(of: selectedTimelineDate) { _, newDate in
            guard let newDate else { return }
            handleTimelineSelection(at: newDate)
        }
        .onAppear {
            reload()
        }
    }

    // MARK: - Header Strip

    private var headerStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(watchdogEnabled ? healthColor(for: activeHealthBand ?? .good) : Color(.tertiaryLabel))
                        .frame(width: 8, height: 8)
                    Text(watchdogEnabled ? "Watchdog Active" : "Watchdog Off")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text("v\(MainThreadHitchWatchdog.currentAppVersion) (b\(MainThreadHitchWatchdog.currentBuildNumber))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(HighContrastTint.secondaryText)
                }

                Spacer(minLength: 8)

                Picker("Time Range", selection: $selectedRange) {
                    ForEach(PerformanceTimeRange.allCases) { range in
                        Text(range.rawValue).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: isWideLayout ? 210 : 180)
                .accessibilityIdentifier("perf-diagnostics-time-range")
            }

            if let culprit = selectedCulpritGroup {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Color.spitiAccent)
                    Text("Filtered: \(culprit.symbol)")
                        .font(.system(.caption, design: .monospaced).weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button {
                        selectedCulpritID = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear culprit filter")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Color(.secondarySystemGroupedBackground),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.spitiAccent.opacity(0.45), lineWidth: 1)
                )
                .accessibilityIdentifier("perf-diagnostics-active-filter")
            }
        }
    }

    // MARK: - Row 1: Small-Multiple KPI Cards

    private var kpiGridRow: some View {
        LazyVGrid(columns: kpiColumns, spacing: 12) {
            htrKpiCard
            p95KpiCard
            hitchRateKpiCard
            vitalsKpiCard
        }
    }

    private var htrKpiCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("HITCH TIME RATIO")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .tracking(0.4)

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(
                        activeHitchTimeRatio.map { PerformanceDiagnosticsAnalyzer.formattedHitchRatio($0) }
                            ?? (watchdogEnabled ? "Needs 10s" : "—")
                    )
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                    Spacer(minLength: 4)

                    if let band = activeHealthBand {
                        Text(band.label)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(healthColor(for: band))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(healthColor(for: band).opacity(0.14), in: Capsule())
                    }
                }

                BulletGraphView(
                    value: activeHitchTimeRatio ?? 0,
                    baseline: summary.trend?.baselineRatioMsPerSec,
                    accentColor: healthColor(for: activeHealthBand ?? .good)
                )
                .frame(height: 14)

                Text(htrTrendCaption)
                    .font(.caption)
                    .foregroundStyle(htrTrendCaptionColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .accessibilityIdentifier("perf-diagnostics-htr")
    }

    private var htrTrendCaption: String {
        if let trend = summary.trend {
            if let compact = trend.compactBadgeText {
                return "\(compact) \(trend.comparisonLabel)"
            }
            return "Steady \(trend.comparisonLabel)"
        }
        if let band = activeHealthBand {
            switch band {
            case .good: return "Within 10 ms/s budget"
            case .fair: return "Elevated (10–25 ms/s)"
            case .needsAttention: return "Above 25 ms/s budget"
            }
        }
        return watchdogEnabled ? "Collecting active time…" : "Enable watchdog in Settings"
    }

    private var htrTrendCaptionColor: Color {
        if let trend = summary.trend {
            switch trend.direction {
            case .improving: return .green
            case .regressing: return .red
            case .steady: return HighContrastTint.secondaryText
            }
        }
        return HighContrastTint.secondaryText
    }

    private var p95KpiCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("P95 HITCH LATENCY")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .tracking(0.4)

                Text(activeP95Ms.map { "\($0) ms" } ?? "—")
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                SparklineView(
                    points: p95SparklineSeries,
                    strokeColor: p95SparklineColor
                )
                .frame(height: 24)

                Text(p95Subtitle)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .lineLimit(1)
            }
        }
        .accessibilityIdentifier("perf-diagnostics-p95")
    }

    private var p95SparklineColor: Color {
        guard let p95 = activeP95Ms else { return HighContrastTint.secondaryText }
        if p95 >= 1000 { return .red }
        if p95 >= 300 { return .orange }
        return .green
    }

    private var p95Subtitle: String {
        var parts: [String] = []
        if let maxMs = activeMaxMs {
            parts.append("Max \(maxMs) ms")
        }
        if let p50 = activeP50Ms {
            parts.append("p50 \(p50) ms")
        }
        return parts.isEmpty ? "No hitches in window" : parts.joined(separator: " · ")
    }

    private var hitchRateKpiCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("HITCHES / ACTIVE HR")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .tracking(0.4)

                Text(hitchesPerActiveHour.map { String(format: "%.1f/hr", $0) } ?? "—")
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                SparklineView(
                    points: rateSparklineSeries,
                    strokeColor: Color.spitiAccent
                )
                .frame(height: 24)

                Text("\(windowHitchCount) hitches · \(PerformanceDiagnosticsAnalyzer.formattedDuration(windowMonitoredSeconds))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .lineLimit(1)
            }
        }
        .accessibilityIdentifier("perf-diagnostics-rate")
    }

    private var vitalsKpiCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(DevicePlatform.isMac ? "MEMORY & CPU SPIKES" : "MEMORY & UPTIME")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .tracking(0.4)

                Text(PerformanceDiagnosticsAnalyzer.formattedMemory(vitals.memoryFootprintBytes))
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if DevicePlatform.isMac {
                        let spikeCount = cpuSamples.count
                        Circle()
                            .fill(spikeCount > 0 ? Color.orange : Color.green)
                            .frame(width: 7, height: 7)
                        Text(spikeCount == 1 ? "1 CPU spike (≥40%)" : "\(spikeCount) CPU spikes (≥40%)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(spikeCount > 0 ? .primary : HighContrastTint.secondaryText)
                            .lineLimit(1)
                    } else {
                        Circle()
                            .fill(watchdogEnabled ? Color.green : Color(.tertiaryLabel))
                            .frame(width: 7, height: 7)
                        Text(watchdogEnabled ? "Monitoring active" : "Watchdog off")
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                }
                .frame(height: 24, alignment: .leading)

                Text("Uptime \(PerformanceDiagnosticsAnalyzer.formattedDuration(vitals.processUptimeSeconds))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .lineLimit(1)
            }
        }
        .accessibilityIdentifier("perf-diagnostics-vitals")
    }

    // MARK: - Row 2: Timeline & Latency Distribution

    @ViewBuilder
    private var chartsRow: some View {
        if isWideLayout {
            HStack(alignment: .top, spacing: 12) {
                timelineCard
                    .frame(maxWidth: .infinity)
                distributionCard
                    .frame(width: min(max(canvasWidth * 0.34, 260), 360))
            }
        } else {
            VStack(spacing: 12) {
                timelineCard
                distributionCard
            }
        }
    }

    private var timelineCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hitch Time Ratio Timeline")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(selectedRange == .hours24 ? "Hourly rollups (ms/s)" : "Daily rollups (ms/s)")
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 10) {
                        legendItem(color: .green, label: "10 ms/s budget")
                        if timelinePoints.contains(where: { $0.worstExemplar != nil }) {
                            legendDot(color: .red, label: "Tap exemplar")
                        }
                    }
                }

                if timelinePoints.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "chart.bar.xaxis")
                            .font(.title3)
                            .foregroundStyle(.tertiary)
                        Text("Collecting active monitoring buckets")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Text("Bars appear after 10s of active monitoring in a \(selectedRange == .hours24 ? "1-hour" : "1-day") bucket.")
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 196)
                } else {
                    Chart {
                        ForEach(timelinePoints) { point in
                            BarMark(
                                x: .value("Time", point.date, unit: chartCalendarUnit),
                                y: .value("ms/s", point.ratio)
                            )
                            .foregroundStyle(healthColor(for: point.bucket.healthBand ?? .good).opacity(0.85))
                            .cornerRadius(4)

                            if point.worstExemplar != nil {
                                PointMark(
                                    x: .value("Time", point.date, unit: chartCalendarUnit),
                                    y: .value("ms/s", point.ratio)
                                )
                                .foregroundStyle(Color.red)
                                .symbolSize(34)
                            }
                        }

                        RuleMark(y: .value("Good Budget", 10.0))
                            .foregroundStyle(Color.green.opacity(0.75))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 4]))

                        ForEach(buildAnnotations) { marker in
                            RuleMark(x: .value("Build", marker.date))
                                .foregroundStyle(Color.indigo.opacity(0.7))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                .annotation(position: .top, alignment: .leading, spacing: 2) {
                                    Text(marker.label)
                                        .font(.system(.caption2, design: .monospaced).weight(.semibold))
                                        .foregroundStyle(Color.indigo)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 4))
                                }
                        }
                    }
                    .chartYAxisLabel("ms/s")
                    .chartXSelection(value: $selectedTimelineDate)
                    .frame(height: 196)
                }
            }
        }
        .accessibilityIdentifier("perf-diagnostics-timeline-chart")
    }

    private var distributionCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Latency Distribution")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(selectedCulpritID != nil ? "Filtered by culprit" : "All stalls in \(selectedRange.rawValue)")
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                    Spacer(minLength: 8)
                    Text("\(totalHistogramCount)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(HighContrastTint.secondaryText)
                }

                if totalHistogramCount == 0 {
                    VStack(spacing: 6) {
                        Image(systemName: "checkmark.seal")
                            .font(.title3)
                            .foregroundStyle(.green)
                        Text("No stalls in \(selectedRange.rawValue)")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Text("Stalls over \(MainThreadHitchWatchdog.defaultThresholdMs) ms populate immediately.")
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 196)
                } else {
                    Chart(histogramBins) { bin in
                        BarMark(
                            x: .value("Latency", bin.label),
                            y: .value("Count", bin.count)
                        )
                        .foregroundStyle(healthColor(for: bin.severity).opacity(0.85))
                        .cornerRadius(4)
                        .annotation(position: .top, spacing: 2) {
                            if bin.count > 0 {
                                Text("\(bin.count)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        }
                    }
                    .chartYAxis {
                        AxisMarks(position: .leading)
                    }
                    .frame(height: 196)
                }
            }
        }
        .accessibilityIdentifier("perf-diagnostics-distribution-chart")
    }

    // MARK: - Row 3: Top Culprits Pareto & CPU Spikes

    @ViewBuilder
    private var culpritsAndCpuRow: some View {
        if isWideLayout && hasCpuSpikesCard && !rangeSignatureGroups.isEmpty {
            HStack(alignment: .top, spacing: 12) {
                topCulpritsCard
                    .frame(maxWidth: .infinity)
                cpuSpikesCard
                    .frame(width: min(max(canvasWidth * 0.34, 260), 360))
            }
        } else {
            VStack(spacing: 12) {
                if !rangeSignatureGroups.isEmpty {
                    topCulpritsCard
                }
                if hasCpuSpikesCard {
                    cpuSpikesCard
                }
            }
        }
    }

    private var topCulpritsCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Top Culprits")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Pareto by total blocked time · Tap row to cross-filter")
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                    Spacer(minLength: 8)
                    if selectedCulpritID != nil {
                        Button("Clear Filter") {
                            selectedCulpritID = nil
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.spitiAccent)
                    }
                }

                VStack(spacing: 8) {
                    let topGroups = Array(rangeSignatureGroups.prefix(8))
                    let maxTotalMs = max(1, topGroups.first?.totalDurationMs ?? 1)
                    ForEach(topGroups) { group in
                        let isSelected = selectedCulpritID == group.id
                        let sharePercent = totalRangeCulpritMs > 0
                            ? Int((Double(group.totalDurationMs) / Double(totalRangeCulpritMs) * 100.0).rounded())
                            : 0
                        let barFraction = min(1.0, max(0.04, Double(group.totalDurationMs) / Double(maxTotalMs)))
                        let worstReport = group.reports.max(by: { $0.durationMs < $1.durationMs }) ?? group.reports.first

                        HStack(spacing: 8) {
                            Button {
                                selectedCulpritID = isSelected ? nil : group.id
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(group.symbol)
                                            .font(.system(.caption, design: .monospaced).weight(group.isAppFrame ? .semibold : .regular))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 6)
                                        Text("\(group.totalDurationMs) ms (\(sharePercent)%)")
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(.primary)
                                    }

                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule()
                                                .fill(Color(.tertiarySystemFill))
                                                .frame(height: 6)
                                            Capsule()
                                                .fill(
                                                    isSelected
                                                        ? Color.spitiAccent
                                                        : (group.isAppFrame ? Color.spitiAccent.opacity(0.75) : Color(.secondaryLabel).opacity(0.45))
                                                )
                                                .frame(width: max(8, geo.size.width * barFraction), height: 6)
                                        }
                                    }
                                    .frame(height: 6)

                                    HStack(spacing: 6) {
                                        Text(group.module)
                                            .font(.caption2.weight(group.isAppFrame ? .medium : .regular))
                                            .foregroundStyle(group.isAppFrame ? .primary : HighContrastTint.secondaryText)
                                        Text("·")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                        Text("\(group.count)× · p95 \(group.p95DurationMs) ms · max \(group.maxDurationMs) ms")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(HighContrastTint.secondaryText)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    isSelected
                                        ? Color.spitiAccent.opacity(0.10)
                                        : Color(.tertiarySystemGroupedBackground).opacity(0.65),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(
                                            isSelected ? Color.spitiAccent.opacity(0.55) : Color.clear,
                                            lineWidth: 1
                                        )
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if let worstReport {
                                Button {
                                    inspectedReport = worstReport
                                } label: {
                                    Image(systemName: "info.circle")
                                        .font(.body)
                                        .foregroundStyle(HighContrastTint.secondaryText)
                                        .frame(width: 30, height: 30)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Inspect worst hitch for \(group.symbol)")
                            }
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("perf-diagnostics-culprits")
    }

    private var cpuSpikesCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("CPU Spikes")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("LaunchAgent captures (≥40%)")
                        .font(.caption)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }

                VStack(spacing: 6) {
                    ForEach(Array(cpuSamples.prefix(8))) { sample in
                        Button {
                            inspectedCpuSample = sample
                        } label: {
                            HStack(spacing: 10) {
                                Text("\(Int(sample.triggerCpuPercent.rounded()))%")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(sample.triggerCpuPercent >= 75 ? Color.red : Color.orange)
                                    .frame(width: 48, alignment: .center)
                                    .padding(.vertical, 4)
                                    .background(
                                        (sample.triggerCpuPercent >= 75 ? Color.red : Color.orange).opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(PerformanceDiagnosticsAnalyzer.shortTimestamp(sample.timestamp))
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text("pid \(sample.pid) · \(sample.sampleDurationSeconds)s sample")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(HighContrastTint.secondaryText)
                                }

                                Spacer(minLength: 4)

                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                Color(.tertiarySystemGroupedBackground).opacity(0.65),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .accessibilityIdentifier("perf-diagnostics-cpu-spikes")
    }

    // MARK: - Row 4: Recent Exemplars

    private var recentExemplarsCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Recent Exemplars")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(selectedCulpritID != nil ? "Matching selected culprit" : "Tap any stall to open breadcrumbs and call stack")
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                    Spacer(minLength: 8)
                    Text("\(activeFilteredReports.count)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(HighContrastTint.secondaryText)
                }

                VStack(spacing: 6) {
                    ForEach(Array(activeFilteredReports.prefix(12))) { report in
                        let blame = PerformanceDiagnosticsAnalyzer.blameFrame(for: report)
                        let severity = severityForDuration(report.durationMs)
                        Button {
                            inspectedReport = report
                        } label: {
                            HStack(spacing: 10) {
                                Text("\(report.durationMs) ms")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(healthColor(for: severity))
                                    .frame(width: 64, alignment: .trailing)

                                VStack(alignment: .leading, spacing: 2) {
                                    if let blame {
                                        Text("\(blame.module) · \(blame.symbol)")
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    } else {
                                        Text("Main-thread stall")
                                            .font(.caption)
                                            .foregroundStyle(.primary)
                                    }
                                    HStack(spacing: 6) {
                                        Text(PerformanceDiagnosticsAnalyzer.shortTimestamp(report.timestamp))
                                        Text("·")
                                        Text("b\(report.buildNumber)")
                                        if let crumbs = report.breadcrumbs, !crumbs.isEmpty {
                                            Text("·")
                                            Text("\(crumbs.count) breadcrumbs")
                                        }
                                    }
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                }

                                Spacer(minLength: 4)

                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                Color(.tertiarySystemGroupedBackground).opacity(0.65),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .accessibilityIdentifier("perf-diagnostics-recent-exemplars")
    }

    private var emptyCanvasCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("No Hitches Recorded")
                        .font(.headline)
                        .foregroundStyle(.primary)
                }
                Text(
                    watchdogEnabled
                        ? "No main-thread stalls longer than \(MainThreadHitchWatchdog.defaultThresholdMs) ms have been captured while monitoring."
                        : "No main-thread stalls longer than \(MainThreadHitchWatchdog.defaultThresholdMs) ms are stored. Enable Main-Thread Hitch Watchdog in Advanced Settings to start collecting telemetry."
                )
                .font(.footnote)
                .foregroundStyle(HighContrastTint.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("perf-diagnostics-empty")
    }

    // MARK: - Helpers & Actions

    private func legendItem(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Rectangle()
                .fill(color.opacity(0.75))
                .frame(width: 10, height: 2)
            Text(label)
                .font(.caption2)
                .foregroundStyle(HighContrastTint.secondaryText)
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.caption2)
                .foregroundStyle(HighContrastTint.secondaryText)
        }
    }

    private func handleTimelineSelection(at date: Date) {
        defer { selectedTimelineDate = nil }
        guard let nearest = timelinePoints.min(by: {
            abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
        }) else {
            return
        }
        if let exemplar = nearest.worstExemplar {
            inspectedReport = exemplar
        }
    }

    private func healthColor(for band: PerformanceHealthBand) -> Color {
        switch band {
        case .good: .green
        case .fair: .orange
        case .needsAttention: .red
        }
    }

    private func severityForDuration(_ durationMs: Int) -> PerformanceHealthBand {
        if durationMs >= 1000 { return .needsAttention }
        if durationMs >= 300 { return .fair }
        return .good
    }

    private func reload() {
        let watchdog = MainThreadHitchWatchdog.shared
        summary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: watchdog.loadReports(),
            activeMonitoredSeconds: watchdog.activeMonitoredSeconds,
            currentBuildNumber: MainThreadHitchWatchdog.currentBuildNumber,
            history: watchdog.loadHistory()
        )
        vitals = ProcessVitals.captureCurrent()
        #if targetEnvironment(macCatalyst)
        cpuSamples = PerformanceDiagnosticsAnalyzer.loadCpuSamples()
        #else
        cpuSamples = []
        #endif
        watchdogEnabled = watchdog.isEnabled
        copiedSummary = false
        copiedLogsPath = false
    }

    private func copySummary() {
        UIPasteboard.general.string = PerformanceDiagnosticsAnalyzer.markdownSummary(
            for: summary,
            vitals: vitals
        )
        copiedSummary = true
    }
}

// MARK: - Dashboard Primitives

private struct DashboardCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5)
            )
    }
}

private struct BulletGraphView: View {
    let value: Double
    let baseline: Double?
    let accentColor: Color

    var body: some View {
        let scaleMax = max(40.0, value * 1.1, (baseline ?? 0) * 1.1)
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let goodWidth = w * min(1.0, 10.0 / scaleMax)
            let fairWidth = w * min(1.0, 15.0 / scaleMax)
            let criticalWidth = max(0, w - goodWidth - fairWidth)
            let valueWidth = w * min(1.0, max(0, value / scaleMax))

            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.green.opacity(0.18))
                        .frame(width: goodWidth)
                    Rectangle()
                        .fill(Color.orange.opacity(0.16))
                        .frame(width: fairWidth)
                    Rectangle()
                        .fill(Color.red.opacity(0.16))
                        .frame(width: criticalWidth)
                }
                .frame(height: 10)
                .clipShape(Capsule())

                if value > 0 {
                    Capsule()
                        .fill(accentColor)
                        .frame(width: max(4, valueWidth), height: 6)
                }

                if let baseline, baseline > 0 {
                    let tickX = min(w - 2, max(0, w * (baseline / scaleMax)))
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.primary)
                        .frame(width: 2, height: 14)
                        .offset(x: tickX)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
    }
}

private struct SparklineView: View {
    let points: [(index: Int, value: Double)]
    let strokeColor: Color

    var body: some View {
        if points.count >= 2 {
            Chart(points, id: \.index) { pt in
                AreaMark(
                    x: .value("Index", pt.index),
                    y: .value("Value", pt.value)
                )
                .foregroundStyle(strokeColor.opacity(0.14))
                .interpolationMethod(.catmullRom)

                LineMark(
                    x: .value("Index", pt.index),
                    y: .value("Value", pt.value)
                )
                .foregroundStyle(strokeColor)
                .lineStyle(StrokeStyle(lineWidth: 1.75))
                .interpolationMethod(.catmullRom)
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartLegend(.hidden)
        } else {
            HStack(spacing: 4) {
                Capsule()
                    .fill(Color(.tertiarySystemFill))
                    .frame(height: 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }
}

// MARK: - Shared Drilldown Sheets

struct ExemplarInspectorView: View {
    let report: MainThreadHitchWatchdog.HitchReport
    @Environment(\.dismiss) private var dismiss
    @State private var copiedReport = false

    private var parsedFrames: [ParsedStackFrame] {
        PerformanceDiagnosticsAnalyzer.parseFrames(report.frames)
    }

    private var blame: ParsedStackFrame? {
        PerformanceDiagnosticsAnalyzer.blameFrame(for: parsedFrames)
    }

    private var thresholdMultipleText: String {
        let ratio = Double(report.durationMs) / Double(max(1, report.thresholdMs))
        return String(format: "%.1f× threshold", ratio)
    }

    private var severityColor: Color {
        if report.durationMs >= 1000 { return .red }
        if report.durationMs >= 300 { return .orange }
        return .green
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    stallHeaderCard

                    if let breadcrumbs = report.breadcrumbs, !breadcrumbs.isEmpty {
                        breadcrumbsCard(breadcrumbs)
                    }

                    callStackCard
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Exemplar Inspector")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = PerformanceDiagnosticsAnalyzer.markdownReport(for: report)
                        copiedReport = true
                    } label: {
                        Label(
                            copiedReport ? "Copied for @spiti-perf" : "Copy for @spiti-perf",
                            systemImage: copiedReport ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .accessibilityIdentifier("perf-diagnostics-copy-report")
                }
            }
        }
        .frame(minWidth: DevicePlatform.isMac ? 620 : 320, minHeight: DevicePlatform.isMac ? 540 : 420)
    }

    private var stallHeaderCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text("\(report.durationMs) ms Main-Thread Stall")
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Text(thresholdMultipleText)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(severityColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(severityColor.opacity(0.14), in: Capsule())
                }

                HStack(spacing: 12) {
                    Label(PerformanceDiagnosticsAnalyzer.shortTimestamp(report.timestamp), systemImage: "clock")
                    Label("v\(report.appVersion) (b\(report.buildNumber))", systemImage: "hammer")
                    Label(report.platform, systemImage: "desktopcomputer")
                }
                .font(.caption)
                .foregroundStyle(HighContrastTint.secondaryText)

                if let blame {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("BLAME FRAME")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(HighContrastTint.secondaryText)
                        Text("\(blame.module) · \(blame.symbol)")
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Color.spitiAccent.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                }
            }
        }
    }

    private func breadcrumbsCard(_ breadcrumbs: [MainThreadHitchWatchdog.HitchBreadcrumb]) -> some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Breadcrumbs Leading to Stall")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { _, crumb in
                        HStack(alignment: .top, spacing: 10) {
                            Text(PerformanceDiagnosticsAnalyzer.relativeOffsetText(
                                from: crumb.timestamp,
                                to: report.timestamp
                            ))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .frame(width: 56, alignment: .trailing)

                            Circle()
                                .fill(Color(.secondaryLabel))
                                .frame(width: 6, height: 6)
                                .padding(.top, 4)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(crumb.category)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(crumb.detail)
                                    .font(.caption)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        }
                    }

                    HStack(alignment: .top, spacing: 10) {
                        Text("0.0s")
                            .font(.system(.caption2, design: .monospaced).weight(.semibold))
                            .foregroundStyle(severityColor)
                            .frame(width: 56, alignment: .trailing)

                        Circle()
                            .fill(severityColor)
                            .frame(width: 7, height: 7)
                            .padding(.top, 4)

                        Text("Main-thread stalled (\(report.durationMs) ms)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(severityColor)
                    }
                }
            }
        }
    }

    private var callStackCard: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Call Stack (Blame Highlighted)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("\(parsedFrames.count) frames")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(HighContrastTint.secondaryText)
                }

                if parsedFrames.isEmpty {
                    Text("No stack frames captured.")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(parsedFrames.enumerated()), id: \.offset) { _, frame in
                            let isBlame = blame == frame
                            let emphasized = frame.isAppFrame || isBlame
                            HStack(alignment: .top, spacing: 8) {
                                Text(String(format: "%2d", frame.index))
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 22, alignment: .trailing)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(frame.module)
                                        .font(.system(.caption2, design: .monospaced).weight(emphasized ? .semibold : .regular))
                                        .foregroundStyle(emphasized ? .primary : HighContrastTint.secondaryText)
                                    Text(frame.symbol)
                                        .font(.system(.caption, design: .monospaced).weight(emphasized ? .semibold : .regular))
                                        .foregroundStyle(emphasized ? .primary : HighContrastTint.secondaryText)
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                isBlame
                                    ? Color.spitiAccent.opacity(0.14)
                                    : (frame.isAppFrame ? Color(.tertiarySystemGroupedBackground) : Color.clear),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                        }
                    }
                }
            }
        }
    }
}

struct CpuSampleInspectorView: View {
    let sample: CpuSampleSummary
    @Environment(\.dismiss) private var dismiss
    @State private var previewText: String?
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    DashboardCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .center) {
                                Text("\(String(format: "%.1f", sample.triggerCpuPercent))% CPU Spike")
                                    .font(.title3.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("pid \(sample.pid)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                            Text("\(PerformanceDiagnosticsAnalyzer.shortTimestamp(sample.timestamp)) · \(sample.sampleDurationSeconds)s sample")
                                .font(.caption)
                                .foregroundStyle(HighContrastTint.secondaryText)
                            Text(sample.sampleFilePath)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(HighContrastTint.secondaryText)
                                .textSelection(.enabled)
                        }
                    }

                    DashboardCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Sample Preview (Top 80 Lines)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)

                            if let previewText, !previewText.isEmpty {
                                ScrollView(.horizontal) {
                                    Text(previewText)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.primary)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            } else {
                                Text("Sample file is no longer available on disk.")
                                    .font(.footnote)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("CPU Spike Sample")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = PerformanceDiagnosticsAnalyzer.markdownCpuSample(
                            for: sample,
                            preview: previewText
                        )
                        copied = true
                    } label: {
                        Label(
                            copied ? "Copied for @spiti-perf" : "Copy for @spiti-perf",
                            systemImage: copied ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .accessibilityIdentifier("perf-diagnostics-copy-cpu-sample")
                }
            }
        }
        .frame(minWidth: DevicePlatform.isMac ? 660 : 320, minHeight: DevicePlatform.isMac ? 540 : 420)
        .onAppear {
            previewText = PerformanceDiagnosticsAnalyzer.loadCpuSamplePreview(at: sample.sampleFilePath)
        }
    }
}

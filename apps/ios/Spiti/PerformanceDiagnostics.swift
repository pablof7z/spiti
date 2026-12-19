import Darwin
import Foundation

enum PerformanceHealthBand: String, Equatable, Sendable {
    case good
    case fair
    case needsAttention

    var label: String {
        switch self {
        case .good: "Good"
        case .fair: "Fair"
        case .needsAttention: "Needs Attention"
        }
    }

    static func from(hitchTimeRatioMsPerSec ratio: Double) -> PerformanceHealthBand {
        if ratio <= 10.0 { return .good }
        if ratio <= 25.0 { return .fair }
        return .needsAttention
    }
}

struct ProcessVitals: Equatable, Sendable {
    private static let fallbackLaunchUptime = ProcessInfo.processInfo.systemUptime

    let memoryFootprintBytes: UInt64?
    let processUptimeSeconds: TimeInterval

    static func captureCurrent() -> ProcessVitals {
        ProcessVitals(
            memoryFootprintBytes: currentMemoryFootprintBytes(),
            processUptimeSeconds: currentProcessUptimeSeconds()
        )
    }

    private static func currentMemoryFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        return info.phys_footprint
    }

    private static func currentProcessUptimeSeconds() -> TimeInterval {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        if sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 {
            let start = info.kp_proc.p_starttime
            let startEpoch = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000.0
            if startEpoch > 0 {
                return max(0, Date().timeIntervalSince1970 - startEpoch)
            }
        }
        return max(0, ProcessInfo.processInfo.systemUptime - fallbackLaunchUptime)
    }
}

struct ParsedStackFrame: Equatable, Hashable, Sendable {
    static let appModules: Set<String> = [
        "Spiti",
        "NotesPeer",
        "SpitiPluginKit",
        "SpitiMosaicoPlugin",
        "SpitiPadPlugin",
        "SpitiTTS29Plugin",
        "TTS29PlaybackUI",
    ]

    let index: Int
    let module: String
    let symbol: String
    let isAppFrame: Bool
    let raw: String

    static func parse(_ line: String, fallbackIndex: Int = 0) -> ParsedStackFrame {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ParsedStackFrame(
                index: fallbackIndex,
                module: "???",
                symbol: "<unsymbolicated>",
                isAppFrame: false,
                raw: line
            )
        }

        // Parse "<index> <module> <0xaddr> [<symbol> [+ <offset>]]" preserving spaces inside ObjC/C++ symbols.
        var cursor = trimmed.startIndex
        func nextToken() -> Substring? {
            while cursor < trimmed.endIndex, trimmed[cursor].isWhitespace {
                cursor = trimmed.index(after: cursor)
            }
            guard cursor < trimmed.endIndex else { return nil }
            let start = cursor
            while cursor < trimmed.endIndex, !trimmed[cursor].isWhitespace {
                cursor = trimmed.index(after: cursor)
            }
            return trimmed[start..<cursor]
        }

        if let indexTok = nextToken(),
           let parsedIndex = Int(indexTok),
           let moduleTok = nextToken(),
           let addrTok = nextToken(),
           addrTok.hasPrefix("0x") || addrTok.hasPrefix("0X") {
            let module = String(moduleTok)
            let remainder = trimmed[cursor...].trimmingCharacters(in: .whitespaces)
            let symbol = stripOffset(from: remainder)
            return ParsedStackFrame(
                index: parsedIndex,
                module: module,
                symbol: symbol.isEmpty ? "<unsymbolicated>" : symbol,
                isAppFrame: appModules.contains(module),
                raw: line
            )
        }

        return ParsedStackFrame(
            index: fallbackIndex,
            module: "???",
            symbol: trimmed,
            isAppFrame: false,
            raw: line
        )
    }

    private static func stripOffset(from text: String) -> String {
        guard let range = text.range(of: " + ", options: .backwards) else {
            return text
        }
        let suffix = text[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !suffix.isEmpty, suffix.allSatisfy(\.isNumber) else {
            return text
        }
        return text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
    }
}

struct HitchSignatureGroup: Identifiable, Equatable, Sendable {
    let id: String
    let module: String
    let symbol: String
    let isAppFrame: Bool
    let reports: [MainThreadHitchWatchdog.HitchReport]
    let totalDurationMs: Int
    let p95DurationMs: Int
    let maxDurationMs: Int
    let latestTimestamp: String

    var count: Int { reports.count }
}

struct BuildHitchSummary: Identifiable, Equatable, Sendable {
    let id: String
    let appVersion: String
    let buildNumber: String
    let count: Int
    let p95DurationMs: Int
    let maxDurationMs: Int
    let totalDurationMs: Int
}

struct PerformanceRollupBucket: Codable, Equatable, Identifiable, Sendable {
    static let histogramBinCount = 6
    static let histogramBinUpperBoundsMs = [200, 300, 500, 1000, 2000]

    let id: String
    let label: String
    var monitoredSeconds: TimeInterval
    var hitchCount: Int
    var totalHitchMs: Int
    var maxHitchMs: Int
    var histogramBins: [Int]

    init(
        id: String,
        label: String,
        monitoredSeconds: TimeInterval = 0,
        hitchCount: Int = 0,
        totalHitchMs: Int = 0,
        maxHitchMs: Int = 0,
        histogramBins: [Int] = Array(repeating: 0, count: PerformanceRollupBucket.histogramBinCount)
    ) {
        self.id = id
        self.label = label
        self.monitoredSeconds = monitoredSeconds
        self.hitchCount = hitchCount
        self.totalHitchMs = totalHitchMs
        self.maxHitchMs = maxHitchMs
        self.histogramBins = Self.normalizedHistogramBins(histogramBins)
    }

    var hitchTimeRatioMsPerSec: Double? {
        monitoredSeconds >= 10.0 ? Double(totalHitchMs) / monitoredSeconds : nil
    }

    var healthBand: PerformanceHealthBand? {
        hitchTimeRatioMsPerSec.map(PerformanceHealthBand.from(hitchTimeRatioMsPerSec:))
    }

    var estimatedP95DurationMs: Int? {
        guard hitchCount > 0 else { return nil }
        let bins = Self.normalizedHistogramBins(histogramBins)
        let total = bins.reduce(0, +)
        guard total > 0 else { return maxHitchMs > 0 ? maxHitchMs : nil }
        let targetRank = max(1, Int(ceil(0.95 * Double(total))))
        var cumulative = 0
        for (index, count) in bins.enumerated() {
            cumulative += max(0, count)
            if cumulative >= targetRank {
                if index < Self.histogramBinUpperBoundsMs.count {
                    let upper = Self.histogramBinUpperBoundsMs[index]
                    return maxHitchMs > 0 ? min(upper, maxHitchMs) : upper
                }
                return max(2000, maxHitchMs)
            }
        }
        return maxHitchMs > 0 ? maxHitchMs : nil
    }

    static func histogramBinIndex(forDurationMs durationMs: Int) -> Int {
        if durationMs < 200 { return 0 }
        if durationMs < 300 { return 1 }
        if durationMs < 500 { return 2 }
        if durationMs < 1000 { return 3 }
        if durationMs < 2000 { return 4 }
        return 5
    }

    mutating func recordHitch(durationMs: Int) {
        let clamped = max(0, durationMs)
        histogramBins = Self.normalizedHistogramBins(histogramBins)
        hitchCount += 1
        totalHitchMs += clamped
        maxHitchMs = max(maxHitchMs, clamped)
        histogramBins[Self.histogramBinIndex(forDurationMs: clamped)] += 1
    }

    static func dayKey(for date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    static func date(fromDayKey dayKey: String, timeZone: TimeZone = .current) -> Date? {
        let parts = dayKey.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
    }

    static func hourKey(for date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        return String(
            format: "%04d-%02d-%02d %02d",
            comps.year ?? 0,
            comps.month ?? 0,
            comps.day ?? 0,
            comps.hour ?? 0
        )
    }

    static func date(fromHourKey hourKey: String, timeZone: TimeZone = .current) -> Date? {
        let sections = hourKey.split(separator: " ")
        guard sections.count == 2,
              let hour = Int(sections[1]),
              (0...23).contains(hour) else {
            return nil
        }
        let dateParts = sections[0].split(separator: "-")
        guard dateParts.count == 3,
              let year = Int(dateParts[0]),
              let month = Int(dateParts[1]),
              let day = Int(dateParts[2]) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: 0))
    }

    static func buildID(appVersion: String, buildNumber: String) -> String {
        "\(appVersion) (\(buildNumber))"
    }

    static func buildLabel(appVersion: String, buildNumber: String) -> String {
        "v\(appVersion) (\(buildNumber))"
    }

    var parsedBuildComponents: (appVersion: String, buildNumber: String)? {
        guard let open = id.range(of: " (", options: .backwards),
              id.hasSuffix(")") else {
            return nil
        }
        let appVersion = String(id[..<open.lowerBound])
        let buildNumber = String(id[open.upperBound..<id.index(before: id.endIndex)])
        return (appVersion: appVersion, buildNumber: buildNumber)
    }

    static func isNewerBuild(_ lhs: PerformanceRollupBucket, than rhs: PerformanceRollupBucket) -> Bool {
        let lc = lhs.parsedBuildComponents
        let rc = rhs.parsedBuildComponents
        let lBuild = lc?.buildNumber ?? lhs.id
        let rBuild = rc?.buildNumber ?? rhs.id
        if lBuild != rBuild {
            if let lb = Int(lBuild), let rb = Int(rBuild), lb != rb {
                return lb > rb
            }
            return lBuild.localizedStandardCompare(rBuild) == .orderedDescending
        }
        let lVer = lc?.appVersion ?? ""
        let rVer = rc?.appVersion ?? ""
        if lVer != rVer {
            return lVer.localizedStandardCompare(rVer) == .orderedDescending
        }
        return lhs.id > rhs.id
    }

    private static func normalizedHistogramBins(_ raw: [Int]) -> [Int] {
        guard raw.count != histogramBinCount else { return raw }
        var normalized = Array(repeating: 0, count: histogramBinCount)
        for i in 0..<min(raw.count, histogramBinCount) {
            normalized[i] = max(0, raw[i])
        }
        return normalized
    }
}

struct PerformanceHistorySnapshot: Codable, Equatable, Sendable {
    static let maxHourlyBuckets = 48
    static let maxDailyBuckets = 90
    static let maxBuildBuckets = 20

    var hourly: [PerformanceRollupBucket]
    var daily: [PerformanceRollupBucket]
    var builds: [PerformanceRollupBucket]

    static let empty = PerformanceHistorySnapshot(hourly: [], daily: [], builds: [])

    enum CodingKeys: String, CodingKey {
        case hourly
        case daily
        case builds
    }

    init(
        hourly: [PerformanceRollupBucket] = [],
        daily: [PerformanceRollupBucket] = [],
        builds: [PerformanceRollupBucket] = []
    ) {
        self.hourly = hourly
        self.daily = daily
        self.builds = builds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.hourly = try container.decodeIfPresent([PerformanceRollupBucket].self, forKey: .hourly) ?? []
        self.daily = try container.decodeIfPresent([PerformanceRollupBucket].self, forKey: .daily) ?? []
        self.builds = try container.decodeIfPresent([PerformanceRollupBucket].self, forKey: .builds) ?? []
    }

    mutating func normalize() {
        hourly.sort { $0.id > $1.id }
        if hourly.count > Self.maxHourlyBuckets {
            hourly = Array(hourly.prefix(Self.maxHourlyBuckets))
        }
        daily.sort { $0.id > $1.id }
        if daily.count > Self.maxDailyBuckets {
            daily = Array(daily.prefix(Self.maxDailyBuckets))
        }
        builds.sort(by: PerformanceRollupBucket.isNewerBuild(_:than:))
        if builds.count > Self.maxBuildBuckets {
            builds = Array(builds.prefix(Self.maxBuildBuckets))
        }
    }
}

enum PerformanceTimeRange: String, CaseIterable, Identifiable, Sendable {
    case hours24 = "24H"
    case days7 = "7D"
    case days30 = "30D"

    var id: String { rawValue }

    var windowSeconds: TimeInterval {
        switch self {
        case .hours24: 24 * 3600
        case .days7: 7 * 86400
        case .days30: 30 * 86400
        }
    }
}

struct CpuSampleSummary: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let timestamp: String
    let triggerCpuPercent: Double
    let pid: Int
    let sampleDurationSeconds: Int
    let sampleFilePath: String
}

struct LatencyHistogramBin: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let count: Int
    let severity: PerformanceHealthBand
}

struct BuildAnnotationMarker: Identifiable, Equatable, Sendable {
    let id: String
    let date: Date
    let buildNumber: String
    let label: String
}

struct TimelineBucketPoint: Identifiable, Equatable, Sendable {
    let id: String
    let date: Date
    let bucket: PerformanceRollupBucket
    let ratio: Double
    let worstExemplar: MainThreadHitchWatchdog.HitchReport?
}

enum PerformanceTrendDirection: String, Equatable, Sendable {
    case improving
    case steady
    case regressing
}

struct PerformanceTrend: Equatable, Sendable {
    let direction: PerformanceTrendDirection
    let comparisonLabel: String
    let currentRatioMsPerSec: Double
    let baselineRatioMsPerSec: Double
    let percentDelta: Int

    var summaryText: String {
        switch direction {
        case .improving:
            return "Improving · \(percentDelta)% \(comparisonLabel)"
        case .regressing:
            if baselineRatioMsPerSec > 0 {
                return "Regression · +\(percentDelta)% \(comparisonLabel)"
            }
            return "Regression · \(comparisonLabel)"
        case .steady:
            return "Steady · \(comparisonLabel)"
        }
    }

    var compactBadgeText: String? {
        switch direction {
        case .improving:
            return "↓ \(percentDelta)%"
        case .regressing:
            if baselineRatioMsPerSec > 0 {
                return "↑ +\(percentDelta)%"
            }
            return "↑ Regression"
        case .steady:
            return nil
        }
    }
}

struct PerformanceDiagnosticsSummary: Equatable, Sendable {
    let totalHitches: Int
    let totalHitchDurationMs: Int
    let p50DurationMs: Int?
    let p95DurationMs: Int?
    let maxDurationMs: Int?
    let activeMonitoredSeconds: TimeInterval
    let hitchTimeRatioMsPerSec: Double?
    let healthBand: PerformanceHealthBand?
    let buildSummaries: [BuildHitchSummary]
    let signatureGroups: [HitchSignatureGroup]
    let recentReports: [MainThreadHitchWatchdog.HitchReport]
    let hourlyHistory: [PerformanceRollupBucket]
    let dailyHistory: [PerformanceRollupBucket]
    let buildHistory: [PerformanceRollupBucket]
    let trend: PerformanceTrend?
}

enum PerformanceDiagnosticsAnalyzer {
    private static let plumbingPrefixes: [String] = [
        "libsystem_",
        "libobjc",
        "libswiftCore",
        "libdispatch",
        "libdyld",
    ]

    private static let plumbingModules: Set<String> = [
        "dyld",
        "CoreFoundation",
        "HIToolbox",
        "AppKit",
        "UIKitMacHelper",
        "UpdateCycle",
        "???",
    ]

    static func parseFrames(_ rawFrames: [String]) -> [ParsedStackFrame] {
        rawFrames.enumerated().map { index, line in
            ParsedStackFrame.parse(line, fallbackIndex: index)
        }
    }

    static func blameFrame(for frames: [ParsedStackFrame]) -> ParsedStackFrame? {
        if let appFrame = frames.first(where: { $0.isAppFrame }) {
            return appFrame
        }
        if let frameworkFrame = frames.first(where: { !isPlumbingModule($0.module) }) {
            return frameworkFrame
        }
        return frames.first
    }

    static func blameFrame(for report: MainThreadHitchWatchdog.HitchReport) -> ParsedStackFrame? {
        blameFrame(for: parseFrames(report.frames))
    }

    static func analyze(
        reports: [MainThreadHitchWatchdog.HitchReport],
        activeMonitoredSeconds: TimeInterval,
        currentBuildNumber: String? = nil,
        history: PerformanceHistorySnapshot = .empty,
        referenceDate: Date = Date()
    ) -> PerformanceDiagnosticsSummary {
        let sortedReports = reports.sorted { $0.timestamp > $1.timestamp }
        let durations = sortedReports.map(\.durationMs).sorted()
        let totalDurationMs = durations.reduce(0, +)
        let currentBuildBucket: PerformanceRollupBucket? = currentBuildNumber.flatMap { targetBuild in
            history.builds.first { $0.parsedBuildComponents?.buildNumber == targetBuild }
        }
        let ratioDurationMs: Int = if let currentBuildNumber {
            max(
                sortedReports.filter { $0.buildNumber == currentBuildNumber }.reduce(0) { $0 + $1.durationMs },
                currentBuildBucket?.totalHitchMs ?? 0
            )
        } else {
            totalDurationMs
        }
        let monitored = max(0, max(activeMonitoredSeconds, currentBuildBucket?.monitoredSeconds ?? 0))
        let ratio: Double? = monitored >= 10.0 ? Double(ratioDurationMs) / monitored : nil
        let healthBand = ratio.map(PerformanceHealthBand.from(hitchTimeRatioMsPerSec:))

        // Group by build
        var reportsByBuild: [String: [MainThreadHitchWatchdog.HitchReport]] = [:]
        for report in sortedReports {
            let key = PerformanceRollupBucket.buildID(appVersion: report.appVersion, buildNumber: report.buildNumber)
            reportsByBuild[key, default: []].append(report)
        }
        let buildSummaries: [BuildHitchSummary] = reportsByBuild.compactMap { id, items in
            guard let first = items.first else { return nil }
            let d = items.map(\.durationMs).sorted()
            return BuildHitchSummary(
                id: id,
                appVersion: first.appVersion,
                buildNumber: first.buildNumber,
                count: items.count,
                p95DurationMs: percentile(0.95, of: d) ?? 0,
                maxDurationMs: d.last ?? 0,
                totalDurationMs: d.reduce(0, +)
            )
        }.sorted { lhs, rhs in
            if lhs.buildNumber != rhs.buildNumber {
                if let lb = Int(lhs.buildNumber), let rb = Int(rhs.buildNumber), lb != rb {
                    return lb > rb
                }
                return lhs.buildNumber.localizedStandardCompare(rhs.buildNumber) == .orderedDescending
            }
            if lhs.appVersion != rhs.appVersion {
                return lhs.appVersion.localizedStandardCompare(rhs.appVersion) == .orderedDescending
            }
            return lhs.id > rhs.id
        }

        // Merge accumulated build rollups with any unrecorded reports not yet in history
        var mergedBuildsByID: [String: PerformanceRollupBucket] = Dictionary(
            uniqueKeysWithValues: history.builds.map { ($0.id, $0) }
        )
        for (id, items) in reportsByBuild where mergedBuildsByID[id] == nil {
            guard let first = items.first else { continue }
            var bucket = PerformanceRollupBucket(
                id: id,
                label: PerformanceRollupBucket.buildLabel(
                    appVersion: first.appVersion,
                    buildNumber: first.buildNumber
                )
            )
            for item in items {
                bucket.recordHitch(durationMs: item.durationMs)
            }
            mergedBuildsByID[id] = bucket
        }
        let buildHistory = mergedBuildsByID.values.sorted(by: PerformanceRollupBucket.isNewerBuild(_:than:))

        // Hourly history: up to 48 hours sorted chronologically (oldest -> newest)
        let hourlyHistory = Array(
            history.hourly
                .sorted { $0.id > $1.id }
                .prefix(PerformanceHistorySnapshot.maxHourlyBuckets)
                .reversed()
        )

        // Daily history: last 30 days sorted chronologically (oldest -> newest) for chart rendering
        let dailyHistory = Array(
            history.daily
                .sorted { $0.id > $1.id }
                .prefix(30)
                .reversed()
        )

        let trend = computeTrend(history: history, referenceDate: referenceDate)
        let signatureGroups = signatureGroups(from: sortedReports)

        return PerformanceDiagnosticsSummary(
            totalHitches: sortedReports.count,
            totalHitchDurationMs: totalDurationMs,
            p50DurationMs: percentile(0.50, of: durations),
            p95DurationMs: percentile(0.95, of: durations),
            maxDurationMs: durations.last,
            activeMonitoredSeconds: monitored,
            hitchTimeRatioMsPerSec: ratio,
            healthBand: healthBand,
            buildSummaries: buildSummaries,
            signatureGroups: signatureGroups,
            recentReports: sortedReports,
            hourlyHistory: hourlyHistory,
            dailyHistory: dailyHistory,
            buildHistory: buildHistory,
            trend: trend
        )
    }

    static func signatureKey(for report: MainThreadHitchWatchdog.HitchReport) -> String {
        let frame = blameFrame(for: report) ?? ParsedStackFrame(
            index: 0,
            module: "Unknown",
            symbol: "<no stack>",
            isAppFrame: false,
            raw: ""
        )
        return "\(frame.module)::\(frame.symbol)"
    }

    static func signatureGroups(from reports: [MainThreadHitchWatchdog.HitchReport]) -> [HitchSignatureGroup] {
        var reportsBySignature: [String: (frame: ParsedStackFrame, reports: [MainThreadHitchWatchdog.HitchReport])] = [:]
        for report in reports {
            let frame = blameFrame(for: report) ?? ParsedStackFrame(
                index: 0,
                module: "Unknown",
                symbol: "<no stack>",
                isAppFrame: false,
                raw: ""
            )
            let key = "\(frame.module)::\(frame.symbol)"
            if var existing = reportsBySignature[key] {
                existing.reports.append(report)
                reportsBySignature[key] = existing
            } else {
                reportsBySignature[key] = (frame: frame, reports: [report])
            }
        }

        return reportsBySignature.map { key, entry in
            let ordered = entry.reports.sorted { $0.timestamp > $1.timestamp }
            let d = ordered.map(\.durationMs).sorted()
            return HitchSignatureGroup(
                id: key,
                module: entry.frame.module,
                symbol: entry.frame.symbol,
                isAppFrame: entry.frame.isAppFrame,
                reports: ordered,
                totalDurationMs: d.reduce(0, +),
                p95DurationMs: percentile(0.95, of: d) ?? 0,
                maxDurationMs: d.last ?? 0,
                latestTimestamp: ordered.first?.timestamp ?? ""
            )
        }.sorted { lhs, rhs in
            if lhs.totalDurationMs != rhs.totalDurationMs {
                return lhs.totalDurationMs > rhs.totalDurationMs
            }
            if lhs.count != rhs.count {
                return lhs.count > rhs.count
            }
            return lhs.id < rhs.id
        }
    }

    static func filteredReports(
        _ reports: [MainThreadHitchWatchdog.HitchReport],
        in range: PerformanceTimeRange,
        referenceDate: Date = Date()
    ) -> [MainThreadHitchWatchdog.HitchReport] {
        let cutoff = referenceDate.addingTimeInterval(-range.windowSeconds)
        return reports.filter { report in
            guard let date = parseISODate(report.timestamp) else { return false }
            return date >= cutoff && date <= referenceDate.addingTimeInterval(60)
        }
    }

    static func latencyHistogram(
        from reports: [MainThreadHitchWatchdog.HitchReport]
    ) -> [LatencyHistogramBin] {
        var counts = [0, 0, 0, 0, 0]
        for report in reports {
            let ms = max(0, report.durationMs)
            if ms < 200 {
                counts[0] += 1
            } else if ms < 300 {
                counts[1] += 1
            } else if ms < 500 {
                counts[2] += 1
            } else if ms < 1000 {
                counts[3] += 1
            } else {
                counts[4] += 1
            }
        }
        return makeHistogramBins(from: counts)
    }

    static func latencyHistogram(
        from buckets: [PerformanceRollupBucket]
    ) -> [LatencyHistogramBin] {
        var counts = [0, 0, 0, 0, 0]
        for bucket in buckets {
            let bins = bucket.histogramBins
            if bins.count >= 1 { counts[0] += max(0, bins[0]) }
            if bins.count >= 2 { counts[1] += max(0, bins[1]) }
            if bins.count >= 3 { counts[2] += max(0, bins[2]) }
            if bins.count >= 4 { counts[3] += max(0, bins[3]) }
            if bins.count >= 5 { counts[4] += max(0, bins[4]) }
            if bins.count >= 6 { counts[4] += max(0, bins[5]) }
        }
        return makeHistogramBins(from: counts)
    }

    private static func makeHistogramBins(from counts: [Int]) -> [LatencyHistogramBin] {
        let spec: [(id: String, label: String, severity: PerformanceHealthBand)] = [
            ("150-200", "150–200", .good),
            ("200-300", "200–300", .good),
            ("300-500", "300–500", .fair),
            ("500-1s", "500–1s", .fair),
            ("1s+", "1s+", .needsAttention),
        ]
        return spec.enumerated().map { index, item in
            LatencyHistogramBin(
                id: item.id,
                label: item.label,
                count: index < counts.count ? counts[index] : 0,
                severity: item.severity
            )
        }
    }

    static func buildAnnotations(
        from reports: [MainThreadHitchWatchdog.HitchReport],
        in range: PerformanceTimeRange,
        referenceDate: Date = Date()
    ) -> [BuildAnnotationMarker] {
        let cutoff = referenceDate.addingTimeInterval(-range.windowSeconds)
        var earliestByBuild: [String: Date] = [:]
        for report in reports {
            guard !report.buildNumber.isEmpty,
                  let date = parseISODate(report.timestamp),
                  date >= cutoff else {
                continue
            }
            if let existing = earliestByBuild[report.buildNumber] {
                if date < existing {
                    earliestByBuild[report.buildNumber] = date
                }
            } else {
                earliestByBuild[report.buildNumber] = date
            }
        }
        return earliestByBuild
            .map { buildNumber, date in
                BuildAnnotationMarker(
                    id: buildNumber,
                    date: date,
                    buildNumber: buildNumber,
                    label: "b\(buildNumber)"
                )
            }
            .sorted { lhs, rhs in
                if lhs.date != rhs.date {
                    return lhs.date < rhs.date
                }
                return lhs.buildNumber < rhs.buildNumber
            }
    }

    static func timelinePoints(
        from summary: PerformanceDiagnosticsSummary,
        reports: [MainThreadHitchWatchdog.HitchReport],
        range: PerformanceTimeRange,
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current
    ) -> [TimelineBucketPoint] {
        let cutoff = referenceDate.addingTimeInterval(-range.windowSeconds)
        var worstByBucketKey: [String: MainThreadHitchWatchdog.HitchReport] = [:]
        for report in reports {
            guard let date = parseISODate(report.timestamp), date >= cutoff else { continue }
            let key: String = switch range {
            case .hours24: PerformanceRollupBucket.hourKey(for: date, timeZone: timeZone)
            case .days7, .days30: PerformanceRollupBucket.dayKey(for: date, timeZone: timeZone)
            }
            if let existing = worstByBucketKey[key] {
                if report.durationMs > existing.durationMs {
                    worstByBucketKey[key] = report
                }
            } else {
                worstByBucketKey[key] = report
            }
        }

        switch range {
        case .hours24:
            return summary.hourlyHistory.compactMap { bucket -> TimelineBucketPoint? in
                guard let date = PerformanceRollupBucket.date(fromHourKey: bucket.id, timeZone: timeZone),
                      date >= cutoff.addingTimeInterval(-3600),
                      let ratio = bucket.hitchTimeRatioMsPerSec else {
                    return nil
                }
                return TimelineBucketPoint(
                    id: bucket.id,
                    date: date,
                    bucket: bucket,
                    ratio: ratio,
                    worstExemplar: worstByBucketKey[bucket.id]
                )
            }
        case .days7, .days30:
            let dayLimit = range == .days7 ? 7 : 30
            let recentDays = Array(summary.dailyHistory.suffix(dayLimit))
            return recentDays.compactMap { bucket -> TimelineBucketPoint? in
                guard let date = PerformanceRollupBucket.date(fromDayKey: bucket.id, timeZone: timeZone),
                      date >= cutoff.addingTimeInterval(-86400),
                      let ratio = bucket.hitchTimeRatioMsPerSec else {
                    return nil
                }
                return TimelineBucketPoint(
                    id: bucket.id,
                    date: date,
                    bucket: bucket,
                    ratio: ratio,
                    worstExemplar: worstByBucketKey[bucket.id]
                )
            }
        }
    }

    // MARK: - Direct CPU Sample Reader (Mac Catalyst)

    static var defaultCpuSamplesDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(".spiti", isDirectory: true)
            .appendingPathComponent("diagnostics", isDirectory: true)
            .appendingPathComponent("cpu-samples", isDirectory: true)
    }

    private struct CpuSampleMetaPayload: Decodable {
        let timestamp: String
        let triggerCpuPercent: Double
        let pid: Int
        let sampleDurationSeconds: Int
        let sampleFile: String?
    }

    static func loadCpuSamples(
        from directory: URL = defaultCpuSamplesDirectory,
        limit: Int = 20
    ) -> [CpuSampleSummary] {
        guard limit > 0,
              let urls = try? FileManager.default.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        let decoder = JSONDecoder()
        let decoded: [CpuSampleSummary] = urls.compactMap { url -> CpuSampleSummary? in
            let name = url.lastPathComponent
            guard name.hasPrefix("sample-"), name.hasSuffix(".meta.json") else {
                return nil
            }
            guard let data = try? Data(contentsOf: url),
                  let meta = try? decoder.decode(CpuSampleMetaPayload.self, from: data) else {
                return nil
            }
            let samplePath: String
            if let rawPath = meta.sampleFile, !rawPath.isEmpty {
                samplePath = rawPath
            } else {
                let stem = String(name.dropLast(".meta.json".count))
                samplePath = directory.appendingPathComponent("\(stem).txt").path
            }
            return CpuSampleSummary(
                id: name,
                timestamp: meta.timestamp,
                triggerCpuPercent: meta.triggerCpuPercent,
                pid: meta.pid,
                sampleDurationSeconds: meta.sampleDurationSeconds,
                sampleFilePath: samplePath
            )
        }

        let sorted = decoded.sorted { lhs, rhs in
            if let ld = parseISODate(lhs.timestamp), let rd = parseISODate(rhs.timestamp), ld != rd {
                return ld > rd
            }
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp > rhs.timestamp
            }
            return lhs.id > rhs.id
        }
        return Array(sorted.prefix(limit))
    }

    static func loadCpuSamplePreview(at path: String, maxLines: Int = 80) -> String? {
        guard !path.isEmpty, maxLines > 0 else { return nil }
        let url = URL(fileURLWithPath: path)
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        let lines = content.components(separatedBy: .newlines)
        return lines.prefix(maxLines).joined(separator: "\n")
    }

    static func markdownCpuSample(for sample: CpuSampleSummary, preview: String?) -> String {
        var lines: [String] = []
        lines.append("# Spiti+ CPU Spike Sample (\(String(format: "%.1f", sample.triggerCpuPercent))% CPU)")
        lines.append("")
        lines.append("- **Timestamp:** `\(sample.timestamp)`")
        lines.append("- **PID:** \(sample.pid)")
        lines.append("- **Sample Duration:** \(sample.sampleDurationSeconds)s")
        lines.append("- **File:** `\(sample.sampleFilePath)`")
        if let preview, !preview.isEmpty {
            lines.append("")
            lines.append("## Sample Preview")
            lines.append("```")
            lines.append(preview)
            lines.append("```")
        }
        return lines.joined(separator: "\n")
    }

    static func relativeOffsetText(from eventISO: String, to referenceISO: String) -> String {
        guard let eventDate = parseISODate(eventISO),
              let refDate = parseISODate(referenceISO) else {
            return shortTimestamp(eventISO)
        }
        let delta = eventDate.timeIntervalSince(refDate)
        if abs(delta) < 0.05 {
            return "0.0s"
        }
        return String(format: "%+.1fs", delta)
    }

    private static func computeTrend(
        history: PerformanceHistorySnapshot,
        referenceDate: Date
    ) -> PerformanceTrend? {
        let minimumMonitoredSeconds: TimeInterval = 30.0
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current

        let todayKey = PerformanceRollupBucket.dayKey(for: referenceDate)
        if let todayBucket = history.daily.first(where: { $0.id == todayKey }),
           todayBucket.monitoredSeconds >= minimumMonitoredSeconds {
            let priorWindowKeys: Set<String> = Set(
                (1...7).compactMap { offset in
                    calendar.date(byAdding: .day, value: -offset, to: referenceDate)
                        .map { PerformanceRollupBucket.dayKey(for: $0) }
                }
            )
            let baselineBuckets = history.daily.filter {
                priorWindowKeys.contains($0.id) && $0.monitoredSeconds >= minimumMonitoredSeconds
            }
            let baselineMonitored = baselineBuckets.reduce(0.0) { $0 + $1.monitoredSeconds }
            if !baselineBuckets.isEmpty, baselineMonitored > 0 {
                let baselineTotalMs = baselineBuckets.reduce(0) { $0 + $1.totalHitchMs }
                let currentRatio = Double(todayBucket.totalHitchMs) / todayBucket.monitoredSeconds
                let baselineRatio = Double(baselineTotalMs) / baselineMonitored
                return classifyTrend(
                    currentRatio: currentRatio,
                    baselineRatio: baselineRatio,
                    comparisonLabel: "vs 7-day avg"
                )
            }
        }

        let sortedBuilds = history.builds.sorted(by: PerformanceRollupBucket.isNewerBuild(_:than:))
        if sortedBuilds.count >= 2,
           sortedBuilds[0].monitoredSeconds >= minimumMonitoredSeconds,
           sortedBuilds[1].monitoredSeconds >= minimumMonitoredSeconds {
            let currentRatio = Double(sortedBuilds[0].totalHitchMs) / sortedBuilds[0].monitoredSeconds
            let baselineRatio = Double(sortedBuilds[1].totalHitchMs) / sortedBuilds[1].monitoredSeconds
            return classifyTrend(
                currentRatio: currentRatio,
                baselineRatio: baselineRatio,
                comparisonLabel: "vs previous build"
            )
        }

        return nil
    }

    private static func classifyTrend(
        currentRatio: Double,
        baselineRatio: Double,
        comparisonLabel: String
    ) -> PerformanceTrend {
        let direction: PerformanceTrendDirection
        let percentDelta: Int
        if baselineRatio > 0 {
            let delta = (currentRatio - baselineRatio) / baselineRatio
            percentDelta = Int((delta * 100.0).rounded())
            if delta <= -0.20 {
                direction = .improving
            } else if delta >= 0.25 {
                direction = .regressing
            } else {
                direction = .steady
            }
        } else {
            if currentRatio > 5.0 {
                direction = .regressing
                percentDelta = 100
            } else {
                direction = .steady
                percentDelta = 0
            }
        }
        return PerformanceTrend(
            direction: direction,
            comparisonLabel: comparisonLabel,
            currentRatioMsPerSec: currentRatio,
            baselineRatioMsPerSec: baselineRatio,
            percentDelta: percentDelta
        )
    }

    static func markdownSummary(
        for summary: PerformanceDiagnosticsSummary,
        vitals: ProcessVitals
    ) -> String {
        var lines: [String] = []
        lines.append("# Spiti+ Performance Diagnostics")
        lines.append("")
        lines.append("- **Health:** \(summary.healthBand?.label ?? "Collecting (<10s)")")
        lines.append("- **Hitch Time Ratio:** \(formattedHitchRatio(summary.hitchTimeRatioMsPerSec))")
        if let trend = summary.trend {
            lines.append("- **Trend:** \(trend.summaryText) (now \(formattedHitchRatio(trend.currentRatioMsPerSec)) vs \(formattedHitchRatio(trend.baselineRatioMsPerSec)))")
        }
        lines.append("- **Captured Hitches:** \(summary.totalHitches) (total \(summary.totalHitchDurationMs) ms)")
        if let p50 = summary.p50DurationMs, let p95 = summary.p95DurationMs, let maxMs = summary.maxDurationMs {
            lines.append("- **Latency (p50 / p95 / max):** \(p50) ms / \(p95) ms / \(maxMs) ms")
        }
        lines.append("- **Monitored Time:** \(formattedDuration(summary.activeMonitoredSeconds))")
        lines.append("- **Memory Footprint:** \(formattedMemory(vitals.memoryFootprintBytes))")
        lines.append("- **Process Uptime:** \(formattedDuration(vitals.processUptimeSeconds))")

        if !summary.dailyHistory.isEmpty {
            lines.append("")
            lines.append("## Daily History")
            for day in summary.dailyHistory.reversed() {
                let ratioText = formattedHitchRatio(day.hitchTimeRatioMsPerSec)
                lines.append("- `\(day.label)`: \(ratioText), \(day.hitchCount) hitches, \(formattedDuration(day.monitoredSeconds)) monitored")
            }
        }

        if !summary.buildHistory.isEmpty {
            lines.append("")
            lines.append("## By Build")
            for build in summary.buildHistory {
                var details: [String] = []
                if let ratio = build.hitchTimeRatioMsPerSec {
                    details.append(formattedHitchRatio(ratio))
                }
                details.append("\(build.hitchCount) hitches")
                if let p95 = build.estimatedP95DurationMs {
                    details.append("p95 \(p95) ms")
                }
                if build.maxHitchMs > 0 {
                    details.append("max \(build.maxHitchMs) ms")
                }
                lines.append("- `\(build.label)`: \(details.joined(separator: ", "))")
            }
        }

        if !summary.signatureGroups.isEmpty {
            lines.append("")
            lines.append("## Top Culprits")
            for group in summary.signatureGroups.prefix(10) {
                lines.append("- `\(group.module)` · `\(group.symbol)` — \(group.count)×, total \(group.totalDurationMs) ms, p95 \(group.p95DurationMs) ms, max \(group.maxDurationMs) ms")
            }
        }

        return lines.joined(separator: "\n")
    }

    static func markdownReport(for report: MainThreadHitchWatchdog.HitchReport) -> String {
        let frames = parseFrames(report.frames)
        let blame = blameFrame(for: frames)
        var lines: [String] = []
        lines.append("# Spiti+ Hitch Report (\(report.durationMs) ms)")
        lines.append("")
        lines.append("- **Timestamp:** `\(report.timestamp)`")
        lines.append("- **Duration:** \(report.durationMs) ms (threshold \(report.thresholdMs) ms)")
        lines.append("- **Build:** v\(report.appVersion) (\(report.buildNumber)) · \(report.platform)")
        if let blame {
            lines.append("- **Blame Frame:** `\(blame.module)` · `\(blame.symbol)`")
        }

        if let breadcrumbs = report.breadcrumbs, !breadcrumbs.isEmpty {
            lines.append("")
            lines.append("## Breadcrumbs")
            for crumb in breadcrumbs {
                lines.append("- `\(shortTimestamp(crumb.timestamp))` [\(crumb.category)] \(crumb.detail)")
            }
        }

        lines.append("")
        lines.append("## Call Stack")
        lines.append("```")
        for frame in frames {
            let marker = frame.isAppFrame ? "*" : " "
            lines.append("\(marker) \(frame.index) \(frame.module) \(frame.symbol)")
        }
        lines.append("```")
        return lines.joined(separator: "\n")
    }

    // MARK: - Formatting & Math

    static func percentile(_ p: Double, of sortedValues: [Int]) -> Int? {
        guard !sortedValues.isEmpty else { return nil }
        let rank = Int(ceil(p * Double(sortedValues.count))) - 1
        let clamped = max(0, min(sortedValues.count - 1, rank))
        return sortedValues[clamped]
    }

    static func formattedHitchRatio(_ ratio: Double?) -> String {
        guard let ratio else { return "—" }
        return String(format: "%.1f ms/s", ratio)
    }

    static func formattedDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        if minutes > 0 {
            return "\(minutes)m \(secs)s"
        }
        return "\(secs)s"
    }

    static func formattedMemory(_ bytes: UInt64?) -> String {
        guard let bytes else { return "Unavailable" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        formatter.allowedUnits = [.useMB, .useGB]
        return formatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))))
    }

    static func parseISODate(_ iso: String) -> Date? {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = parser.date(from: iso) {
            return date
        }
        let fallback = ISO8601DateFormatter()
        fallback.formatOptions = [.withInternetDateTime]
        if let date = fallback.date(from: iso) {
            return date
        }
        let utcNoZoneFractional = ISO8601DateFormatter()
        utcNoZoneFractional.timeZone = TimeZone(secondsFromGMT: 0)
        utcNoZoneFractional.formatOptions = [
            .withFullDate,
            .withTime,
            .withColonSeparatorInTime,
            .withFractionalSeconds,
        ]
        if let date = utcNoZoneFractional.date(from: iso) {
            return date
        }
        let utcNoZone = ISO8601DateFormatter()
        utcNoZone.timeZone = TimeZone(secondsFromGMT: 0)
        utcNoZone.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime]
        return utcNoZone.date(from: iso)
    }

    static func shortTimestamp(_ iso: String) -> String {
        guard let date = parseISODate(iso) else { return iso }
        return date.formatted(date: .abbreviated, time: .standard)
    }

    private static func isPlumbingModule(_ module: String) -> Bool {
        if plumbingModules.contains(module) { return true }
        return plumbingPrefixes.contains { module.hasPrefix($0) }
    }
}

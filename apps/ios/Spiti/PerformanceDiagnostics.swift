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
        currentBuildNumber: String? = nil
    ) -> PerformanceDiagnosticsSummary {
        let sortedReports = reports.sorted { $0.timestamp > $1.timestamp }
        let durations = sortedReports.map(\.durationMs).sorted()
        let totalDurationMs = durations.reduce(0, +)
        let ratioDurationMs: Int = if let currentBuildNumber {
            sortedReports.filter { $0.buildNumber == currentBuildNumber }.reduce(0) { $0 + $1.durationMs }
        } else {
            totalDurationMs
        }
        let monitored = max(0, activeMonitoredSeconds)
        let ratio: Double? = monitored >= 10.0 ? Double(ratioDurationMs) / monitored : nil
        let healthBand = ratio.map(PerformanceHealthBand.from(hitchTimeRatioMsPerSec:))

        // Group by build
        var reportsByBuild: [String: [MainThreadHitchWatchdog.HitchReport]] = [:]
        for report in sortedReports {
            let key = "\(report.appVersion) (\(report.buildNumber))"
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

        // Group by blame stack signature
        var reportsBySignature: [String: (frame: ParsedStackFrame, reports: [MainThreadHitchWatchdog.HitchReport])] = [:]
        for report in sortedReports {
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

        let signatureGroups: [HitchSignatureGroup] = reportsBySignature.map { key, entry in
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
            recentReports: sortedReports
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
        lines.append("- **Captured Hitches:** \(summary.totalHitches) (total \(summary.totalHitchDurationMs) ms)")
        if let p50 = summary.p50DurationMs, let p95 = summary.p95DurationMs, let maxMs = summary.maxDurationMs {
            lines.append("- **Latency (p50 / p95 / max):** \(p50) ms / \(p95) ms / \(maxMs) ms")
        }
        lines.append("- **Monitored Time:** \(formattedDuration(summary.activeMonitoredSeconds))")
        lines.append("- **Memory Footprint:** \(formattedMemory(vitals.memoryFootprintBytes))")
        lines.append("- **Process Uptime:** \(formattedDuration(vitals.processUptimeSeconds))")

        if !summary.buildSummaries.isEmpty {
            lines.append("")
            lines.append("## By Build")
            for build in summary.buildSummaries {
                lines.append("- `v\(build.appVersion) (\(build.buildNumber))`: \(build.count) hitches, p95 \(build.p95DurationMs) ms, max \(build.maxDurationMs) ms")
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

    static func shortTimestamp(_ iso: String) -> String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = parser.date(from: iso) ?? {
            let fallback = ISO8601DateFormatter()
            fallback.formatOptions = [.withInternetDateTime]
            return fallback.date(from: iso)
        }()
        guard let date else { return iso }
        return date.formatted(date: .abbreviated, time: .standard)
    }

    private static func isPlumbingModule(_ module: String) -> Bool {
        if plumbingModules.contains(module) { return true }
        return plumbingPrefixes.contains { module.hasPrefix($0) }
    }
}

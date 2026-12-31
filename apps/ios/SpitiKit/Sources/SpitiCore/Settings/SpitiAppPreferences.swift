import Foundation

public extension ProcessInfo {
    /// Reads a UI-review launch option from environment first, falling back to `--<flag> <value>`
    /// arguments (macOS `XCUIApplication(url:)` launches via LaunchServices, which drops environment
    /// overrides on sandboxed Catalyst apps while preserving `launchArguments`).
    static func uiReviewOption(env key: String, flag: String) -> String? {
        let info = ProcessInfo.processInfo
        if let value = info.environment[key], !value.isEmpty {
            return value
        }
        let args = info.arguments
        if let idx = args.firstIndex(of: flag), idx + 1 < args.count {
            let value = args[idx + 1]
            return value.isEmpty ? nil : value
        }
        return nil
    }

    static var uiReviewID: String? {
        uiReviewOption(env: "SPITI_UI_REVIEW_ID", flag: "--ui-review-id")
    }

    static var uiReviewScenario: String? {
        uiReviewOption(env: "SPITI_UI_REVIEW_SCENARIO", flag: "--ui-review-scenario")
    }

    /// True when running with `SPITI_DEV_ISOLATION=1` to keep dev state/sockets separate from release.
    static let isDevIsolated: Bool = {
        processInfo.environment["SPITI_DEV_ISOLATION"] == "1"
    }()

    /// True when launched silently by the `spiti` CLI or relauncher in background menu-bar mode.
    static let isHeadlessCliLaunch: Bool = {
        if processInfo.environment["SPITI_HEADLESS_LAUNCH"] == "1" {
            return true
        }
        return processInfo.arguments.contains("--headless-launch")
    }()

    /// Strict isolated benchmark mode: requires `SPITI_BENCHMARK_ISOLATED=1` AND a storage
    /// directory inside `/tmp/` or `NSTemporaryDirectory()`. Disables all P2P sync, presence,
    /// hooks, Apple Calendar mirrors, restart coordinator, and command-server sockets so
    /// performance profiling against a read-only snapshot of a real group has zero side effects.
    static let benchmarkStorageDirectory: URL? = {
        let env = processInfo.environment
        guard env["SPITI_BENCHMARK_ISOLATED"] == "1",
              let rawDir = env["SPITI_BENCHMARK_STORAGE_DIR"],
              !rawDir.isEmpty else {
            return nil
        }
        let resolved = URL(fileURLWithPath: rawDir, isDirectory: true).standardizedFileURL
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).standardizedFileURL.path
        let path = resolved.path
        guard path.hasPrefix("/tmp/") || path.hasPrefix("/private/tmp/") || path.hasPrefix(tempRoot) else {
            return nil
        }
        return resolved
    }()

    static let isBenchmarkIsolated: Bool = (benchmarkStorageDirectory != nil)

    static let benchmarkSuiteID: String = {
        processInfo.environment["SPITI_BENCHMARK_SUITE_ID"] ?? UUID().uuidString
    }()

    static let benchmarkOpenPath: String? = {
        guard isBenchmarkIsolated else { return nil }
        let raw = processInfo.environment["SPITI_BENCHMARK_OPEN_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }()

    static let benchmarkAutotypeSeconds: Double? = {
        guard isBenchmarkIsolated,
              let raw = processInfo.environment["SPITI_BENCHMARK_AUTOTYPE_SECONDS"],
              let seconds = Double(raw),
              seconds > 0 else {
            return nil
        }
        return seconds
    }()
}

@MainActor
public enum SpitiAppPreferences {
    /// Optional app-layer hook for UI review fixture preferences so `SpitiAppPreferences`
    /// stays decoupled from debug review fixtures.
    public static var reviewPreferencesProvider: (() -> UserDefaults?)?

    public static var isRunningUnitTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    public static func resolve() -> UserDefaults {
        if isRunningUnitTestHost,
           let defaults = UserDefaults(suiteName: "SpitiUnitTestHost.\(ProcessInfo.processInfo.processIdentifier)") {
            return defaults
        }
        if ProcessInfo.isBenchmarkIsolated,
           let defaults = UserDefaults(suiteName: "SpitiBenchmark.\(ProcessInfo.benchmarkSuiteID)") {
            return defaults
        }
        if ProcessInfo.isDevIsolated,
           let defaults = UserDefaults(suiteName: "app.pfer.spiti.dev") {
            return defaults
        }
        if let defaults = reviewPreferencesProvider?() {
            return defaults
        }
        return .standard
    }
}

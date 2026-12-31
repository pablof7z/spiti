import Foundation

extension ProcessInfo {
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
}

@MainActor
enum SpitiAppPreferences {
    /// Optional app-layer hook for UI review fixture preferences so `SpitiAppPreferences`
    /// stays decoupled from debug review fixtures.
    static var reviewPreferencesProvider: (() -> UserDefaults?)?

    static var isRunningUnitTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    static func resolve() -> UserDefaults {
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

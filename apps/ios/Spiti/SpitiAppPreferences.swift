import Foundation

@MainActor
enum SpitiAppPreferences {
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
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if let defaults = SpitiReviewFixtures.reviewPreferences() {
            return defaults
        }
        #endif
        return .standard
    }
}

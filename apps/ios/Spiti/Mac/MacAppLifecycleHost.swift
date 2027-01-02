import Foundation
import SpitiDesignSystem
import SpitiExtensionPoints
import SpitiCore
#if targetEnvironment(macCatalyst)
import SpitiMacHost
#endif

extension Notification.Name {
    static let spitiFlushBeforeRestart = Notification.Name("app.pfer.spiti.flushBeforeRestart")
}

/// Internal Mac app lifecycle & cross-group note routing seam for `MacRelauncherCoordinator`.
@MainActor
protocol MacAppLifecycleControlling: AnyObject {
    var isLiveAppSession: Bool { get }
    var isHeadlessBackground: Bool { get }
    func requestGracefulExit()
    func openNote(inGroup groupIdentifier: String, logicalPath: String, disposition: Disposition?)
}

@MainActor
final class NoopMacAppLifecycleHost: MacAppLifecycleControlling {
    var isLiveAppSession: Bool { false }
    var isHeadlessBackground: Bool { false }
    func requestGracefulExit() {}
    func openNote(inGroup groupIdentifier: String, logicalPath: String, disposition: Disposition?) {}
}

/// Process-wide registry binding the live `MacAppLifecycleControlling` once the app shell boots.
/// Defaults to `NoopMacAppLifecycleHost` in unit tests, benchmarks, and UI reviews.
@MainActor
final class SpitiAppLifecycleRegistry {
    static let shared = SpitiAppLifecycleRegistry()
    var current: any MacAppLifecycleControlling = NoopMacAppLifecycleHost()
    private init() {}
}

#if targetEnvironment(macCatalyst)
@MainActor
final class MacAppLifecycleHost: MacAppLifecycleControlling {
    private struct RestartMarker: Encodable {
        let pid: Int32
        let startedAtMs: Int64
        let headless: Bool
        let socketPath: String
        let controlSocketPath: String
    }

    private weak var pool: WorkspacePool?
    private let onTearDown: () -> Void

    init(pool: WorkspacePool, onTearDown: @escaping () -> Void = {}) {
        self.pool = pool
        self.onTearDown = onTearDown
    }

    var isLiveAppSession: Bool { true }

    var isHeadlessBackground: Bool {
        guard let pool else { return true }
        return !pool.hasOpenWindow
    }

    func requestGracefulExit() {
        Self.writeRestartMarker(headless: isHeadlessBackground)
        NotificationCenter.default.post(name: .spitiFlushBeforeRestart, object: nil)
        MacControlHostBridge.shared.stop()
        MacAppCommandServer.shared.stop()
        onTearDown()
        UserDefaults.standard.synchronize()
        exit(0)
    }

    func openNote(inGroup groupIdentifier: String, logicalPath: String, disposition: Disposition?) {
        guard let pool else { return }
        let normalizedTarget = groupIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let entry = pool.groupRegistry.groups.first { candidate in
            let loweredName = candidate.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if loweredName == normalizedTarget {
                return true
            }
            let slug = loweredName
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
                .joined(separator: "-")
            if slug == normalizedTarget {
                return true
            }
            if let uuid = candidate.groupID, uuid.uuidString.lowercased() == normalizedTarget {
                return true
            }
            return false
        }
        let resolvedDisposition = disposition ?? .newTab
        let deepLink: SpitiNoteDeepLink?
        if let entry {
            deepLink = SpitiNoteDeepLink(workspaceName: entry.isLocalOnly ? nil : entry.name, path: logicalPath, disposition: resolvedDisposition)
        } else {
            deepLink = SpitiNoteDeepLink(workspaceAddress: .defaultLocal, path: logicalPath, disposition: resolvedDisposition)
        }
        guard let deepLink else { return }
        Task { @MainActor [weak pool] in
            guard let pool else { return }
            _ = await pool.routeNoteDeepLink(deepLink, activate: true)
        }
    }

    private static func restartStateDirectory() -> URL {
        let env = ProcessInfo.processInfo.environment
        if let override = env["SPITI_MAC_RESTART_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        if env["SPITI_DEV_ISOLATION"] == "1" {
            return home.appendingPathComponent(".spiti/dev/mac-restart", isDirectory: true)
        }
        return home.appendingPathComponent(".spiti/mac-restart", isDirectory: true)
    }

    private static func writeRestartMarker(headless: Bool) {
        let dir = restartStateDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let markerURL = dir.appendingPathComponent("restarting.json")
        let payload = RestartMarker(
            pid: ProcessInfo.processInfo.processIdentifier,
            startedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            headless: headless,
            socketPath: MacControlHostBridge.defaultSocketPath,
            controlSocketPath: MacControlHostBridge.defaultSocketPath
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(payload) {
            try? data.write(to: markerURL, options: .atomic)
        }
    }
}
#endif

import Combine
import Foundation
import SpitiPluginKit
import SwiftUI

extension Notification.Name {
    static let spitiFlushBeforeRestart = Notification.Name("app.pfer.spiti.flushBeforeRestart")
}

/// Host-scoped window toolbar item wrapper ensuring globally unique IDs across plugins.
struct HostWindowToolbarItem: Identifiable {
    let id: PluginScopedID
    let pluginID: String
    let item: PluginWindowToolbarItem
}

/// Process-wide registry binding the live `PluginAppLifecycleHost` once the app shell boots.
/// Defaults to `NoopPluginAppLifecycleHost` in unit tests, benchmarks, and UI reviews.
@MainActor
final class SpitiAppLifecycleRegistry {
    static let shared = SpitiAppLifecycleRegistry()
    var current: any PluginAppLifecycleHost = NoopPluginAppLifecycleHost()
    private init() {}
}

#if targetEnvironment(macCatalyst)
@MainActor
final class MacAppLifecycleHost: PluginAppLifecycleHost {
    private weak var pool: WorkspacePool?

    init(pool: WorkspacePool) {
        self.pool = pool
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
        MacMenuBarBridge.shared.tearDown()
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
        let payload: [String: Any] = [
            "pid": ProcessInfo.processInfo.processIdentifier,
            "startedAtMs": Int64(Date().timeIntervalSince1970 * 1000),
            "headless": headless,
            "socketPath": MacAppCommandServer.defaultSocketPath,
            "controlSocketPath": MacControlHostBridge.defaultSocketPath
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) {
            try? data.write(to: markerURL, options: .atomic)
        }
    }
}

/// Isolated leaf modifier subscribing to `SpitiPluginHost.windowToolbarItemsSubject` (non-`@Published`)
/// so plugin toolbar updates never re-render `WorkspaceSplitView` or editors.
struct MacPluginWindowToolbarModifier: ViewModifier {
    let pluginHost: SpitiPluginHost?

    @State private var items: [HostWindowToolbarItem] = []

    func body(content: Content) -> some View {
        content
            .toolbar {
                ForEach(items) { hostItem in
                    ToolbarItem(placement: .topBarTrailing) {
                        hostItem.item.content
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            }
            .onReceive(publisher) { next in
                items = next
            }
            .task(id: pluginHost.map(ObjectIdentifier.init)) {
                guard let pluginHost else {
                    items = []
                    return
                }
                pluginHost.acquireWindowToolbarObserver()
                defer { pluginHost.releaseWindowToolbarObserver() }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3600))
                }
            }
    }

    private var publisher: AnyPublisher<[HostWindowToolbarItem], Never> {
        if let pluginHost {
            return pluginHost.windowToolbarItemsSubject.eraseToAnyPublisher()
        }
        return Just([]).eraseToAnyPublisher()
    }
}
#endif

extension SpitiPluginHost {
    func acquireWindowToolbarObserver() {
        guard !isHostShutDown else { return }
        mountedWindowToolbarObserverCount += 1
        syncWindowToolbarLifecycle()
    }

    func releaseWindowToolbarObserver() {
        mountedWindowToolbarObserverCount = max(0, mountedWindowToolbarObserverCount - 1)
        syncWindowToolbarLifecycle()
    }

    func makeWindowToolbarSink(for pluginID: String) -> PluginWindowToolbarSink {
        PluginWindowToolbarSink { [weak self] items in
            guard let self, !self.isHostShutDown else { return }
            let scoped = items.map { item in
                HostWindowToolbarItem(
                    id: PluginScopedID(pluginID: pluginID, id: item.id),
                    pluginID: pluginID,
                    item: item
                )
            }
            if scoped.isEmpty {
                self.windowToolbarItemsByPlugin.removeValue(forKey: pluginID)
            } else {
                self.windowToolbarItemsByPlugin[pluginID] = scoped
            }
            self.publishMergedWindowToolbarItems()
        }
    }

    func publishMergedWindowToolbarItems() {
        var merged: [HostWindowToolbarItem] = []
        for plugin in registeredUIPlugins {
            if let slice = windowToolbarItemsByPlugin[plugin.pluginID] {
                merged.append(contentsOf: slice)
            }
        }
        windowToolbarItemsSubject.send(merged)
    }

    func syncWindowToolbarLifecycle() {
        let shouldBeActive = isWindowToolbarEnabled && !isHostShutDown && hasAttachedStore && mountedWindowToolbarObserverCount > 0
        for plugin in registeredUIPlugins {
            guard let provider = plugin as? any PluginWindowToolbarProviding else { continue }
            let pluginID = plugin.pluginID
            let wasActive = activeWindowToolbarPluginIDs.contains(pluginID)
            let sink = makeWindowToolbarSink(for: pluginID)
            if shouldBeActive, !wasActive {
                activeWindowToolbarPluginIDs.insert(pluginID)
                provider.onWindowToolbarLifecycleChanged(active: true, context: self, sink: sink)
            } else if !shouldBeActive, wasActive {
                activeWindowToolbarPluginIDs.remove(pluginID)
                provider.onWindowToolbarLifecycleChanged(active: false, context: self, sink: sink)
                windowToolbarItemsByPlugin.removeValue(forKey: pluginID)
            }
        }
        if !shouldBeActive, !windowToolbarItemsSubject.value.isEmpty {
            windowToolbarItemsSubject.send([])
        }
    }
}

import Foundation
import SwiftUI

/// Declarative item contributed by a compiled plugin into the host-owned Mac window top-right toolbar.
/// `id` is plugin-local; the host scopes it with `pluginID` into `PluginScopedID`.
public struct PluginWindowToolbarItem: Identifiable {
    public let id: String
    public let content: AnyView

    public init(id: String, content: AnyView) {
        self.id = id
        self.content = content
    }
}

/// Host-scoped write sink bound to one plugin ID so a plugin can only update its own window toolbar items.
public struct PluginWindowToolbarSink: @unchecked Sendable {
    private let replaceHandler: @MainActor ([PluginWindowToolbarItem]) -> Void

    public init(replaceHandler: @escaping @MainActor ([PluginWindowToolbarItem]) -> Void) {
        self.replaceHandler = replaceHandler
    }

    @MainActor
    public func replaceItems(_ items: [PluginWindowToolbarItem]) {
        replaceHandler(items)
    }
}

/// Opt-in capability for plugins that contribute status/action controls to the host-owned
/// Mac window trailing toolbar (for example, a staged-update restart indicator).
/// The host activates the lifecycle only while a window toolbar observer is mounted.
@MainActor
public protocol PluginWindowToolbarProviding: SpitiUIPlugin {
    func onWindowToolbarLifecycleChanged(
        active: Bool,
        context: any PluginHostContext,
        sink: PluginWindowToolbarSink
    )
}

/// Focused sub-protocol for host-owned app lifecycle and cross-group note routing.
@MainActor
public protocol PluginAppLifecycleHost: AnyObject {
    /// `true` in a live interactive app session; `false` in unit tests, UI reviews, and benchmarks.
    var isLiveAppSession: Bool { get }
    /// `true` when the app is running headlessly with no visible workspace windows.
    var isHeadlessBackground: Bool { get }
    /// Flushes workspace state, tears down app bridges, writes any restart marker, and exits cleanly.
    func requestGracefulExit()
    /// Opens `logicalPath` in the group matching `groupIdentifier` (slug, name, or UUID),
    /// falling back to the active group when unmatched.
    func openNote(inGroup groupIdentifier: String, logicalPath: String, placement: PanePlacement?)
}

@MainActor
public final class NoopPluginAppLifecycleHost: PluginAppLifecycleHost {
    nonisolated public init() {}
    public var isLiveAppSession: Bool { false }
    public var isHeadlessBackground: Bool { false }
    public func requestGracefulExit() {}
    public func openNote(inGroup groupIdentifier: String, logicalPath: String, placement: PanePlacement?) {}
}

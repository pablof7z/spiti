import Combine
import SpitiDesignSystem
import Foundation
import Observation
import SpitiCore

/// Deep `@Observable` domain module owning workspace-scoped settings, layouts,
/// hidden-path visibility, start-page resolution, and their coupled resolver caches.
///
/// Extracted from `WorkspaceStore` so settings mutations invalidate only SwiftUI views
/// that actually read a changed settings property rather than broadcasting across all
/// `WorkspaceStore` observers.
@MainActor
@Observable
final class WorkspaceSettingsStore {
    var autoHidePropertyKeys: [String] = WorkspaceStore.defaultAutoHidePropertyKeys

    var sharedPathSettings: [String: SettingsNode] = [:] {
        didSet {
            invalidateCaches()
        }
    }

    var layouts: [WorkspaceLayoutDefinition] = [.makeDefault()]
    var startPageLogicalPath: String = ""
    var resolvedStartPageStoragePath: String?

    var localSettings: LocalSettingsDocument = LocalSettingsDocument() {
        didSet {
            invalidateCaches()
        }
    }

    var pinnedCommandsRevisionTick: Int = 0

    var showHiddenPaths: Bool = false
    private(set) var settingsCacheRevision: Int = 0

    @ObservationIgnored private var cachedHiddenSettingsSignature: LayeredSettingsResolver.HiddenSettingsSignature?

    func invalidateCaches() {
        cachedHiddenSettingsSignature = nil
        settingsCacheRevision &+= 1
    }

    func hiddenSettingsSignature() -> LayeredSettingsResolver.HiddenSettingsSignature {
        _ = settingsCacheRevision
        if let cachedHiddenSettingsSignature {
            return cachedHiddenSettingsSignature
        }
        let signature = LayeredSettingsResolver.HiddenSettingsSignature(
            shared: sharedPathSettings
        )
        cachedHiddenSettingsSignature = signature
        return signature
    }
}

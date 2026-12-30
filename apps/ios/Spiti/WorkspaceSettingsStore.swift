import Combine
import Foundation
import Observation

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

    var pinnedCommandsRevisionTick: Int = 0 {
        didSet {
            cachedResolvedPinnedCommands.removeAll()
        }
    }

    @ObservationIgnored private let commandFileChanges = PassthroughSubject<String, Never>()

    var commandFileChangePublisher: AnyPublisher<String, Never> {
        commandFileChanges.eraseToAnyPublisher()
    }

    func commandFileDidChange(at path: String) {
        pinnedCommandsRevisionTick += 1
        commandFileChanges.send(path)
    }

    var showHiddenPaths: Bool = false
    private(set) var settingsCacheRevision: Int = 0

    @ObservationIgnored private var cachedHiddenSettingsSignature: LayeredSettingsResolver.HiddenSettingsSignature?
    @ObservationIgnored private var cachedHiddenSettingsGroupKey: String?
    @ObservationIgnored private var cachedPinnedCommandsTopology: Int = -1
    @ObservationIgnored private var cachedResolvedPinnedCommands: [CanonicalLogicalPath: [ResolvedPinnedCommand]] = [:]

    func invalidateCaches() {
        cachedResolvedPinnedCommands.removeAll()
        cachedHiddenSettingsSignature = nil
        cachedHiddenSettingsGroupKey = nil
        settingsCacheRevision &+= 1
    }

    func hiddenSettingsSignature(groupKey: String) -> LayeredSettingsResolver.HiddenSettingsSignature {
        _ = settingsCacheRevision
        if let cachedHiddenSettingsSignature, cachedHiddenSettingsGroupKey == groupKey {
            return cachedHiddenSettingsSignature
        }
        let signature = LayeredSettingsResolver.HiddenSettingsSignature(
            groupKey: groupKey,
            local: localSettings,
            shared: sharedPathSettings
        )
        cachedHiddenSettingsSignature = signature
        cachedHiddenSettingsGroupKey = groupKey
        return signature
    }

    func resolvedPinnedCommands(
        in scope: CanonicalLogicalPath,
        topologyRevision: Int,
        resolve: () -> [ResolvedPinnedCommand]
    ) -> [ResolvedPinnedCommand] {
        _ = settingsCacheRevision
        _ = pinnedCommandsRevisionTick
        if cachedPinnedCommandsTopology != topologyRevision {
            cachedResolvedPinnedCommands.removeAll()
            cachedPinnedCommandsTopology = topologyRevision
        }
        if let cached = cachedResolvedPinnedCommands[scope] {
            return cached
        }
        let resolved = resolve()
        cachedResolvedPinnedCommands[scope] = resolved
        return resolved
    }
}

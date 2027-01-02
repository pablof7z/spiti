import Foundation
import os
import NotesPeer
import SpitiExtensionPoints

/// Scoped per-path note-data change event emitted when sidecar/observation state updates.
struct NoteDataChange: Equatable, Sendable {
    let logicalPath: String?
    let moduleID: String?
    let revision: Int
}

/// Narrow, closure-based seam through which `WorkspaceStore` talks to the workspace extension host
/// without depending on `Spiti/Extensions` or `Spiti/Bridges`.
@MainActor
struct WorkspaceExtensionRuntime {
    typealias Factory = @MainActor (
        _ modules: [any SpitiModule]?,
        _ sidebarAccessoriesEnabled: Bool
    ) -> (host: AnyObject, runtime: WorkspaceExtensionRuntime, attach: @MainActor (WorkspaceStore) -> Void)

    static var defaultFactory: Factory?

    private nonisolated static let fetchHostSnapshotLock = OSAllocatedUnfairLock<(@Sendable (LocalNotes) -> (any Sendable)?)?>(initialState: nil)

    nonisolated static var fetchHostSnapshot: (@Sendable (LocalNotes) -> (any Sendable)?)? {
        get { fetchHostSnapshotLock.withLock { $0 } }
        set { fetchHostSnapshotLock.withLock { $0 = newValue } }
    }

    var applyHostSnapshot: @MainActor (any Sendable, LocalNotes) -> Void = { _, _ in }
    var computedPropertyDescriptors: @MainActor () -> [ComputedPropertyDescriptor] = { [] }
    var computedPropertyDescriptor: @MainActor (String) -> ComputedPropertyDescriptor? = { _ in nil }
    var persistedPluginPropertyDescriptors: @MainActor () -> [FfiPluginPropertyDescriptor] = { [] }
    var persistedPluginPropertyDescriptor: @MainActor (String) -> FfiPluginPropertyDescriptor? = { _ in nil }
    var pluginOwnedPropertyKeys: @MainActor () -> Set<String> = { [] }
    var mountPoints: @MainActor () -> [MountPoint] = { [] }
    var virtualChildrenByPath: @MainActor () -> [String: [VirtualNode]] = { [:] }
    var hasVirtualPath: @MainActor (String) -> Bool = { _ in false }
    var mountPoint: @MainActor (String) -> MountPoint? = { _ in nil }
    var removeMount: @MainActor (String) throws -> Void = { _ in }
    var linkPresentation: @MainActor (URL) -> LinkPresentation? = { _ in nil }
    var recordNoteContentChanges: @MainActor ([String], Bool) -> Void = { _, _ in }
    var recordWildcardNoteContentChange: @MainActor (Bool) -> Void = { _ in }
    var emitWildcardNoteDataChange: @MainActor () -> Void = {}
    var notifyScopedNoteDataMutation: @MainActor (String, String?) -> Void = { _, _ in }

    static let noop = WorkspaceExtensionRuntime()
}

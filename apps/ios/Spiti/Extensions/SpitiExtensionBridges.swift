import Combine
import Foundation
import NotesPeer
import SpitiExtensionPoints
import SwiftUI
import SpitiCore

/// Task-local command disposition propagated transparently into module navigation calls
/// when a module passes `disposition: nil` (e.g. `TerminalModule`).
enum ActiveCommandDisposition {
    @TaskLocal static var current: Disposition?
}

@MainActor
final class SpitiExtensionEditorBridge: EditorService {
    private weak var host: SpitiExtensionHost?

    init(host: SpitiExtensionHost) {
        self.host = host
    }

    var currentSelection: SpitiExtensionPoints.EditorSelection? {
        host?.currentEditorSelection
    }

    var currentUserName: String {
        if let memberName = host?.hostStore?.roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines),
           !memberName.isEmpty {
            return memberName
        }
        if let displayName = host?.hostStore?.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
           !displayName.isEmpty {
            return displayName
        }
        return "You"
    }

    func selection(in origin: EditorOrigin, logicalPath: String) -> SpitiExtensionPoints.EditorSelection? {
        host?.editorBinding(in: origin, logicalPath: logicalPath)?.selectionProvider()
    }

    func editorToolbarMode(for logicalPath: String) -> ScopedID? {
        host?.editorToolbarMode(for: logicalPath)
    }

    func setEditorToolbarMode(_ mode: ScopedID?, logicalPath: String) {
        host?.dispatchEditorCommand(.setToolbarMode(mode), forLogicalPath: logicalPath)
    }

    func invalidateEditorToolbar() {
        host?.invalidateActiveEditorToolbars()
    }

    func invalidateDecorations(for logicalPath: String) {
        host?.invalidateEditorDecorations(for: logicalPath)
    }

    func invalidateAnchoredBlocks(for logicalPath: String) {
        host?.invalidateAnchoredBlocks(for: logicalPath)
    }

    func scrollToSourceRange(logicalPath: String, range: Range<Int>, pulseHighlight: Bool) {
        host?.dispatchEditorCommand(
            .scrollToSourceRange(range, pulseHighlight: pulseHighlight),
            forLogicalPath: logicalPath
        )
    }

    func revealDecoration(
        _ key: ScopedID,
        range: Range<Int>,
        in origin: EditorOrigin,
        logicalPath: String
    ) -> Bool {
        guard let binding = host?.editorBinding(in: origin, logicalPath: logicalPath),
              binding.canUseSourceOffsets(), binding.canFocusDecoration(key) else { return false }
        guard binding.handleCommand(.scrollToSourceRange(range, pulseHighlight: false)) else { return false }
        return binding.handleCommand(.focusDecoration(key))
    }

    func focusEditorDecoration(_ key: ScopedID, in origin: EditorOrigin, logicalPath: String) {
        guard let binding = host?.editorBinding(in: origin, logicalPath: logicalPath),
              binding.canUseSourceOffsets(), binding.canFocusDecoration(key) else { return }
        _ = binding.handleCommand(.focusDecoration(key))
    }

    func focusAnchoredBlock(_ key: ScopedID, in origin: EditorOrigin, logicalPath: String) -> Bool {
        guard let host,
              !host.isHostShutDown,
              let binding = host.editorBinding(in: origin, logicalPath: logicalPath),
              binding.canUseSourceOffsets() else {
            return false
        }
        return binding.handleCommand(.focusAnchoredBlock(key))
    }

    @discardableResult
    func presentEditorOverlay(
        _ overlay: EditorOverlay,
        from selection: SpitiExtensionPoints.EditorSelection,
        onDismiss: (@MainActor () -> Void)?
    ) -> Bool {
        guard let binding = host?.editorBinding(in: selection.origin, logicalPath: overlay.logicalPath),
              binding.selectionProvider() == selection,
              selection.utf16SourceRange == overlay.anchorRange,
              binding.canUseSourceOffsets() else {
            onDismiss?()
            return false
        }
        let accepted = binding.handleCommand(.presentOverlay(overlay, onDismiss: onDismiss))
        if !accepted { onDismiss?() }
        return accepted
    }

    static var markdownComposerFactory: (
        (
            _ store: WorkspaceStore,
            _ storagePath: String,
            _ text: Binding<String>,
            _ placeholder: String,
            _ session: MarkdownComposerSession,
            _ autoFocus: Bool,
            _ showsFormattingToolbar: Bool,
            _ onFocusChanged: @escaping (Bool) -> Void
        ) -> AnyView
    )?

    func markdownComposer(
        text: Binding<String>,
        placeholder: String,
        logicalPath: String,
        session: MarkdownComposerSession,
        autoFocus: Bool,
        showsFormattingToolbar: Bool,
        onFocusChanged: @escaping (Bool) -> Void
    ) -> AnyView {
        guard let host, let store = host.hostStore,
              let path = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              let factory = Self.markdownComposerFactory else {
            return AnyView(EmptyView())
        }
        return factory(
            store,
            path,
            text,
            placeholder,
            session,
            autoFocus,
            showsFormattingToolbar,
            onFocusChanged
        )
    }
}

@MainActor
final class SpitiExtensionWorkspaceBridge: WorkspaceService {
    private weak var host: SpitiExtensionHost?

    init(host: SpitiExtensionHost) {
        self.host = host
    }

    var activeGroupID: String? { host?.activeGroupID }
    var selectedLogicalPath: String? { host?.selectedLogicalPath }
    var groupMembers: [GroupMember] { host?.groupMembers ?? [] }

    func workspaceURI(forLogicalPath logicalPath: String) -> String? {
        let canonical = CanonicalLogicalPath(logicalPath).rawValue
        let workspaceName = host?.hostStore?.groupName
        let address = SpitiWorkspaceAddress.forWorkspaceName(workspaceName)
        return SpitiNoteDeepLink(workspaceAddress: address, path: canonical)?.uri.absoluteString
    }

    func pathExists(_ logicalPath: String) -> Bool {
        guard let store = host?.hostStore else {
            let trimmed = logicalPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            let normalized = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
            return host?.isKnownVirtualOrUnavailablePath(normalized) == true
        }
        switch store.resolveTarget(forLogicalPath: logicalPath) {
        case .root, .virtualPlugin, .note, .folder, .storageCollision:
            return true
        case .missing, .invalidPath:
            return false
        }
    }

    func noteSummary(for logicalPath: String) -> SpitiExtensionPoints.NoteSummary? {
        guard let store = host?.hostStore,
              let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath) else {
            return nil
        }
        return summary(forStoragePath: storagePath, in: store)
    }

    func noteBody(for logicalPath: String) -> String? {
        guard let store = host?.hostStore,
              let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              store.exists(storagePath) else {
            return nil
        }
        return store.text(for: storagePath)
    }

    func noteBindings(propertyKey: String) -> [(logicalPath: String, value: String)] {
        guard let host, let store = host.hostStore else { return [] }
        let key = PropertySchema.normalizeKey(propertyKey)
        guard !key.isEmpty else { return [] }
        let observations = store.queryPropertyRows
        return store.linkMetadata.entries.compactMap { entry in
            guard entry.isDiscoveryAdmitted else { return nil }
            if let observation = observations.observation(for: key, path: entry.path),
               let value = host.propertyValue(observation), !value.isEmpty {
                return (store.pathCatalog.logicalPath(forStorage: entry.path), value)
            }
            return nil
        }
    }

    func resolveNote(target: String, relativeTo sourceLogicalPath: String) -> SpitiExtensionPoints.NoteSummary? {
        guard let store = host?.hostStore else { return nil }
        let sourceStoragePath: String
        if let existing = store.pathCatalog.resolveStoragePath(forLogical: sourceLogicalPath) {
            sourceStoragePath = existing
        } else {
            switch store.pathCatalog.resolveForWrite(logicalPath: sourceLogicalPath) {
            case .existing(let path), .create(let path):
                sourceStoragePath = path
            case .invalidPath, .storageCollision:
                return nil
            }
        }
        guard let targetStoragePath = store.pathCatalog.resolveNoteLink(target, from: sourceStoragePath) else {
            return nil
        }
        return summary(forStoragePath: targetStoragePath, in: store)
    }

    func noteIcon(for logicalPath: String) -> ExtensionIcon? {
        guard let store = host?.hostStore,
              let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath) else {
            return nil
        }
        let entry = store.linkMetadataEntry(forPath: storagePath)
        return store.pluginNoteIcon(forPath: storagePath, frontmatterIcon: entry?.icon)
    }

    func searchNotes(query: String, limit: Int) -> [SpitiExtensionPoints.NoteSummary] {
        guard let store = host?.hostStore, limit > 0 else { return [] }
        let matches = store.searchNoteSummaries(
            query: query,
            limit: limit,
            excludingPath: nil,
            includeViews: false,
            allowEmptyQuery: true
        )
        return matches.compactMap { summary(for: $0, in: store) }
    }

    func setNoteProperty(for logicalPath: String, key: String, value: String) throws {
        guard let store = host?.hostStore else {
            throw WorkspaceWriteError.saveFailed("Workspace unavailable")
        }
        guard let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              store.exists(storagePath) else {
            throw WorkspaceWriteError.noteNotFound(logicalPath)
        }
        try store.setNoteProperty(atStoragePath: storagePath, key: key, value: value, nudgeSync: true)
    }

    func removeNoteProperty(for logicalPath: String, key: String) throws {
        guard let store = host?.hostStore else {
            throw WorkspaceWriteError.saveFailed("Workspace unavailable")
        }
        guard let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              store.exists(storagePath) else {
            throw WorkspaceWriteError.noteNotFound(logicalPath)
        }
        try store.removeNoteProperty(atStoragePath: storagePath, key: key, nudgeSync: true)
    }

    @discardableResult
    func createNote(at logicalPath: String, content: String) throws -> String {
        guard let store = host?.hostStore else {
            throw WorkspaceWriteError.saveFailed("Workspace unavailable")
        }
        return try store.createNote(atLogicalPath: logicalPath, content: content)
    }

    func canArchive(_ logicalPath: String) -> Bool {
        guard let store = host?.hostStore,
              let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              store.exists(storagePath) else {
            return false
        }
        return store.canArchive(path: storagePath)
    }

    func setArchived(_ archived: Bool, for logicalPath: String) throws {
        guard let store = host?.hostStore else {
            throw WorkspaceWriteError.saveFailed("Workspace unavailable")
        }
        guard let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              store.exists(storagePath) else {
            throw WorkspaceWriteError.noteNotFound(logicalPath)
        }
        try store.setArchived(archived, path: storagePath)
    }

    func upsertGroupMember(stableKey: String, name: String, detail: String?) throws -> GroupMember {
        guard let host else {
            return GroupMember(id: stableKey, name: name, detail: detail)
        }
        return try host.upsertGroupMember(stableKey: stableKey, name: name, detail: detail)
    }

    func removeGroupMember(id: String) throws {
        try host?.removeGroupMember(id: id)
    }

    func readGroupModuleSettings<T: Decodable>(_ type: T.Type, moduleID: String) -> T? {
        guard let notes = host?.hostStore?.notes else { return nil }
        return ModuleSettingsBridge.read(type, moduleID: moduleID, from: notes)
    }

    func mutateGroupModuleSettings<T: Codable>(
        _ type: T.Type,
        moduleID: String,
        defaultValue: @autoclosure () -> T,
        mutate: (inout T) -> Void
    ) throws {
        guard let notes = host?.hostStore?.notes else {
            var value = defaultValue()
            mutate(&value)
            return
        }
        try ModuleSettingsBridge.mutate(
            type,
            moduleID: moduleID,
            defaultValue: defaultValue,
            mutate: mutate,
            in: notes
        )
    }

    func mountPoints(for moduleID: String) -> [MountPoint] {
        host?.mountPoints(for: moduleID) ?? []
    }

    func mountBindings(for moduleID: String) -> [MountBinding] {
        host?.mountBindings(for: moduleID) ?? []
    }

    func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> VirtualPage {
        guard let host else { return VirtualPage() }
        return try await host.listVirtualChildren(at: logicalPath, cursor: cursor, limit: limit)
    }

    func canonicalMountPath(_ path: String, relativeTo: String?) throws -> String {
        guard let host else { return path }
        return try host.canonicalMountPath(path, relativeTo: relativeTo)
    }

    func saveMountBinding(_ binding: MountBinding, expectedGroupID: String) async throws -> MountBinding {
        guard let host else { return binding }
        return try await host.saveMountBinding(binding, expectedGroupID: expectedGroupID)
    }

    func removeMount(id: String) throws {
        try host?.removeMount(id: id)
    }

    func invalidateVirtualMounts(for moduleID: String) {
        host?.bumpBlockHostRevision()
    }

    private func summary(forStoragePath storagePath: String, in store: WorkspaceStore) -> SpitiExtensionPoints.NoteSummary? {
        guard let entry = store.linkMetadataEntry(forPath: storagePath) else { return nil }
        return summary(for: entry, in: store)
    }

    private func summary(for entry: WorkspaceEntrySummary, in store: WorkspaceStore) -> SpitiExtensionPoints.NoteSummary {
        var properties: [String: String] = [:]
        if let row = store.queryPropertyRows.row(for: entry.path), let host {
            for (key, observation) in row {
                if let value = host.propertyValue(observation) {
                    properties[key] = value
                }
            }
        }
        return SpitiExtensionPoints.NoteSummary(
            logicalPath: store.pathCatalog.logicalPath(forStorage: entry.path),
            title: entry.title,
            properties: properties
        )
    }
}

@MainActor
final class SpitiExtensionStoreBridge: StoreService {
    private weak var host: SpitiExtensionHost?
    let localStore: SpitiLocalStore

    init(host: SpitiExtensionHost, localStore: SpitiLocalStore = .shared) {
        self.host = host
        self.localStore = localStore
    }

    func observeNoteReview(for logicalPath: String) -> NoteReviewObservation {
        host?.noteObservationBridge.observeReview(for: logicalPath) ?? NoteReviewObservation()
    }
}

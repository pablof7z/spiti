import Combine
import Foundation
import NotesPeer
import SpitiPluginKit
import SwiftUI

@MainActor
final class SpitiPluginEditorBridge: PluginEditorHost {
    private weak var host: SpitiPluginHost?

    init(host: SpitiPluginHost) {
        self.host = host
    }

    var currentSelection: PluginEditorSelection? {
        host?.currentEditorSelection
    }

    func markdownComposer(
        text: Binding<String>,
        placeholder: String,
        logicalPath: String,
        session: PluginMarkdownComposerSession,
        autoFocus: Bool,
        showsFormattingToolbar: Bool,
        onFocusChanged: @escaping (Bool) -> Void
    ) -> AnyView {
        guard let host, let store = host.hostStore,
              let path = store.pathCatalog.resolveStoragePath(forLogical: logicalPath) else {
            return AnyView(EmptyView())
        }
        return AnyView(PluginMarkdownComposerView(
            store: store,
            storagePath: path,
            text: text,
            placeholder: placeholder,
            session: session,
            autoFocus: autoFocus,
            showsFormattingToolbar: showsFormattingToolbar,
            onFocusChanged: onFocusChanged
        ))
    }

    func editorToolbarMode(for logicalPath: String) -> PluginScopedID? {
        host?.editorToolbarMode(for: logicalPath)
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

    func scrollToSourceRange(logicalPath: String, range: Range<Int>, pulseHighlight: Bool) {
        host?.dispatchEditorCommand(
            .scrollToSourceRange(range, pulseHighlight: pulseHighlight),
            forLogicalPath: logicalPath
        )
    }

    func invalidateDecorations(for logicalPath: String) {
        host?.invalidateEditorDecorations(for: logicalPath)
    }

    func selection(in origin: PluginEditorOrigin, logicalPath: String) -> PluginEditorSelection? {
        host?.editorBinding(in: origin, logicalPath: logicalPath)?.selectionProvider()
    }

    @discardableResult
    func presentEditorOverlay(
        _ overlay: PluginEditorOverlay,
        from selection: PluginEditorSelection,
        onDismiss: (@MainActor () -> Void)?
    ) -> Bool {
        guard let origin = selection.origin,
              let binding = host?.editorBinding(in: origin, logicalPath: overlay.logicalPath),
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

    func revealDecoration(
        _ key: PluginScopedID,
        range: Range<Int>,
        in origin: PluginEditorOrigin,
        logicalPath: String
    ) -> Bool {
        guard let binding = host?.editorBinding(in: origin, logicalPath: logicalPath),
              binding.canUseSourceOffsets(), binding.canFocusDecoration(key) else { return false }
        guard binding.handleCommand(.scrollToSourceRange(range, pulseHighlight: false)) else { return false }
        return binding.handleCommand(.focusDecoration(key))
    }

    func focusEditorDecoration(_ key: PluginScopedID, in origin: PluginEditorOrigin, logicalPath: String) {
        guard let binding = host?.editorBinding(in: origin, logicalPath: logicalPath),
              binding.canUseSourceOffsets(), binding.canFocusDecoration(key) else { return }
        _ = binding.handleCommand(.focusDecoration(key))
    }

    func setEditorToolbarMode(_ mode: PluginScopedID?, logicalPath: String) {
        host?.dispatchEditorCommand(.setToolbarMode(mode), forLogicalPath: logicalPath)
    }

    func invalidateEditorToolbar() {
        host?.invalidateActiveEditorToolbars()
    }
}

@MainActor
final class SpitiPluginWorkspaceBridge: PluginWorkspaceHost {
    private weak var host: SpitiPluginHost?

    init(host: SpitiPluginHost) {
        self.host = host
    }

    func workspaceURI(forLogicalPath logicalPath: String) -> String? {
        guard let store = host?.hostStore else {
            let canonical = CanonicalLogicalPath(logicalPath).rawValue
            return CommandPalettePathFormatter.uri(for: canonical, in: .empty, workspaceName: nil)
        }
        return CommandOutputSchemas.workspaceURI(forLogicalPath: logicalPath, store: store)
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

    func noteSummary(for logicalPath: String) -> PluginNoteSummary? {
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

    func resolveNote(target: String, relativeTo sourceLogicalPath: String) -> PluginNoteSummary? {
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

    func noteIcon(for logicalPath: String) -> PluginIcon? {
        guard let store = host?.hostStore,
              let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath) else {
            return nil
        }
        let entry = store.linkMetadataEntry(forPath: storagePath)
        return store.pluginNoteIcon(forPath: storagePath, frontmatterIcon: entry?.icon)
    }

    func searchNotes(query: String, limit: Int) -> [PluginNoteSummary] {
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
            throw PluginWorkspaceError.saveFailed("Workspace unavailable")
        }
        guard let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              store.exists(storagePath) else {
            throw PluginWorkspaceError.noteNotFound(logicalPath)
        }
        do {
            try store.setNoteProperty(atStoragePath: storagePath, key: key, value: value, nudgeSync: true)
        } catch {
            throw Self.translateWriteError(error, logicalPath: logicalPath, key: key)
        }
    }

    func removeNoteProperty(for logicalPath: String, key: String) throws {
        guard let store = host?.hostStore else {
            throw PluginWorkspaceError.saveFailed("Workspace unavailable")
        }
        guard let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              store.exists(storagePath) else {
            throw PluginWorkspaceError.noteNotFound(logicalPath)
        }
        do {
            try store.removeNoteProperty(atStoragePath: storagePath, key: key, nudgeSync: true)
        } catch {
            throw Self.translateWriteError(error, logicalPath: logicalPath, key: key)
        }
    }

    @discardableResult
    func createNote(at logicalPath: String, content: String) throws -> String {
        guard let store = host?.hostStore else {
            throw PluginWorkspaceError.saveFailed("Workspace unavailable")
        }
        do {
            return try store.createNote(atLogicalPath: logicalPath, content: content)
        } catch {
            throw Self.translateWriteError(error, logicalPath: logicalPath)
        }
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
            throw PluginWorkspaceError.saveFailed("Workspace unavailable")
        }
        guard let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              store.exists(storagePath) else {
            throw PluginWorkspaceError.noteNotFound(logicalPath)
        }
        do {
            try store.setArchived(archived, path: storagePath)
        } catch {
            throw Self.translateWriteError(error, logicalPath: logicalPath)
        }
    }

    private func summary(forStoragePath storagePath: String, in store: WorkspaceStore) -> PluginNoteSummary? {
        guard let entry = store.linkMetadataEntry(forPath: storagePath) else { return nil }
        return summary(for: entry, in: store)
    }

    private func summary(for entry: WorkspaceEntrySummary, in store: WorkspaceStore) -> PluginNoteSummary {
        var properties: [String: String] = [:]
        if let row = store.queryPropertyRows.row(for: entry.path), let host {
            for (key, observation) in row {
                if let value = host.propertyValue(observation) {
                    properties[key] = value
                }
            }
        }
        return PluginNoteSummary(
            logicalPath: store.pathCatalog.logicalPath(forStorage: entry.path),
            title: entry.title,
            properties: properties,
            isArchived: entry.isArchived,
            createdAt: entry.createdAt,
            updatedAt: entry.updatedAt > .distantPast ? entry.updatedAt : nil
        )
    }

    private static func translateWriteError(
        _ error: Error,
        logicalPath: String,
        key: String? = nil
    ) -> PluginWorkspaceError {
        if let writeError = error as? WorkspaceWriteError {
            switch writeError {
            case .noteNotFound:
                return .noteNotFound(logicalPath)
            case .noteAlreadyExists(let existing):
                return .noteAlreadyExists(existing)
            case .invalidPath(let detail):
                return .invalidLogicalPath(detail)
            case .readOnlyPropertyKey(let rejectedKey):
                return .readOnlyPropertyKey(rejectedKey)
            case .propertiesNotEditable:
                return .propertiesNotEditable(logicalPath)
            case .cannotArchiveRoot:
                return .cannotArchive(logicalPath)
            case .saveFailed(let detail):
                return .saveFailed(detail)
            }
        }
        if let editError = error as? NoteDocument.EditError {
            switch editError {
            case .reservedKey:
                return .readOnlyPropertyKey(key ?? editError.localizedDescription)
            case .unavailable, .unsupportedProperty:
                return .propertiesNotEditable(logicalPath)
            case .invalidKey, .duplicateKey, .missingProperty, .invalidIcon, .templateVariablesChanged:
                return .saveFailed(editError.localizedDescription)
            }
        }
        return .saveFailed(error.localizedDescription)
    }
}

/// Task-local command disposition propagated transparently into plugin navigation calls
/// when a plugin passes `disposition: nil` (e.g. `TerminalUIPlugin`).
enum ActiveCommandDisposition {
    @TaskLocal static var current: Disposition?
}

@MainActor
final class SpitiPluginSceneNavigationBridge: PluginNavigationHost {
    private weak var host: SpitiPluginHost?

    init(host: SpitiPluginHost) {
        self.host = host
    }

    func openPath(_ logicalPath: String, disposition: Disposition?) {
        host?.activeSceneRouter?.openPath(logicalPath, disposition ?? ActiveCommandDisposition.current)
    }

    func openURL(_ url: URL) {
        host?.activeSceneRouter?.openURL(url)
    }

    @discardableResult
    func openPluginTarget(
        _ target: PluginNavigationTarget,
        disposition: Disposition?,
        revealIfOpen: Bool
    ) -> String? {
        host?.activeSceneRouter?.openPluginTarget(
            target,
            disposition ?? ActiveCommandDisposition.current,
            revealIfOpen
        )
    }
}

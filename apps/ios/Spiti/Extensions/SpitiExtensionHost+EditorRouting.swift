import Foundation
import SpitiExtensionPoints
import SpitiCore

extension SpitiExtensionHost {
    var currentEditorSelection: SpitiExtensionPoints.EditorSelection? {
        if hasCommandEditorContext { return commandEditorSelection }
        return liveEditorSelection
    }

    var liveEditorSelection: SpitiExtensionPoints.EditorSelection? {
        if let activePath = activeSceneRouter?.selectedLogicalPath(),
           let binding = editorPanes.values.first(where: { $0.isActivePane && $0.logicalPath == activePath }) {
            return binding.selectionProvider()
        }
        if let active = editorPanes.values.first(where: { $0.isActivePane }) {
            return active.selectionProvider()
        }
        return nil
    }

    func editorBinding(in origin: EditorOrigin, logicalPath: String) -> EditorPaneBinding? {
        guard let binding = editorPanes.first(where: {
            EditorOrigin(registrationID: $0.key) == origin
        })?.value, CanonicalLogicalPath(binding.logicalPath) == CanonicalLogicalPath(logicalPath) else {
            return nil
        }
        return binding
    }

    func editorSelection(sceneID: String, paneID: UUID?) -> SpitiExtensionPoints.EditorSelection? {
        let bindings = editorPanes.values.filter { binding in
            guard binding.sceneID == sceneID else { return false }
            return paneID.map { binding.paneID == $0 } ?? binding.isActivePane
        }
        guard bindings.count == 1 else { return nil }
        return bindings.first?.selectionProvider()
    }

    func editorToolbarMode(for logicalPath: String) -> ScopedID? {
        var fallback: EditorPaneBinding?
        for binding in editorPanes.values where binding.logicalPath == logicalPath {
            if binding.isActivePane { return binding.toolbarModeProvider() }
            if fallback == nil { fallback = binding }
        }
        return fallback?.toolbarModeProvider()
    }

    func editorToolbarDescriptor(
        for mode: ScopedID,
        logicalPath: String,
        hasSelection: Bool,
        origin: EditorOrigin
    ) -> EditorToolbarDescriptor? {
        extensionHost.editor.editorToolbar(
            for: mode,
            logicalPath: logicalPath,
            hasSelection: hasSelection,
            origin: origin
        )
    }

    func notifyEditorSelectionSettled(_ selection: SpitiExtensionPoints.EditorSelection, mode: ScopedID) {
        extensionHost.editor.onSelectionSettled(selection, mode: mode)
    }

    func notifyEditorToolbarModeDismissed(_ mode: ScopedID, logicalPath: String) {
        extensionHost.editor.onToolbarDismissed(mode: mode, logicalPath: logicalPath)
    }

    func invalidateActiveEditorToolbars() {
        for binding in editorPanes.values where binding.toolbarModeProvider() != nil {
            _ = binding.handleCommand(.invalidateToolbar)
        }
    }

    func invalidateEditorToolbar(for canonicalPath: CanonicalLogicalPath) {
        for binding in editorPanes.values
        where binding.toolbarModeProvider() != nil
            && CanonicalLogicalPath(binding.logicalPath) == canonicalPath {
            _ = binding.handleCommand(.invalidateToolbar)
        }
    }

    func dismissInvalidEditorToolbarModes(clearAll: Bool) {
        guard clearAll else { return }
        for binding in editorPanes.values {
            guard binding.toolbarModeProvider() != nil else { continue }
            _ = binding.handleCommand(.setToolbarMode(nil))
        }
    }

    func registerEditorPane(id: UUID, binding: EditorPaneBinding) {
        editorPanes[id] = binding
        editorPaneWaiter.notify()
    }

    func unregisterEditorPane(id: UUID) {
        editorPanes.removeValue(forKey: id)
        editorPaneWaiter.notify()
    }

    func waitForMountedEditor(
        logicalPath: String?,
        sceneID: String?,
        timeout: Duration = .milliseconds(1500)
    ) async -> Bool {
        await editorPaneWaiter.waitUntil(timeout: timeout) { [weak self] in
            guard let self else { return false }
            let targetScene = sceneID ?? self.commandEditorSceneID
            return self.editorPanes.values.contains { pane in
                if let targetScene, pane.sceneID != targetScene { return false }
                if let logicalPath, !logicalPath.isEmpty { return pane.logicalPath == logicalPath }
                return pane.isActivePane && !pane.logicalPath.isEmpty
            }
        }
    }

    @discardableResult
    func dispatchEditorCommand(_ command: EditorPaneCommand, forLogicalPath logicalPath: String) -> Bool {
        let sceneFilter = commandEditorSceneID
        let candidates = sceneFilter.map { id in editorPanes.values.filter { $0.sceneID == id } } ?? Array(editorPanes.values)
        if let active = candidates.first(where: { $0.isActivePane && $0.logicalPath == logicalPath }) {
            return active.handleCommand(command)
        }
        if let fallback = candidates.first(where: { $0.logicalPath == logicalPath }) {
            return fallback.handleCommand(command)
        }
        return false
    }
}

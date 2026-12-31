import Foundation
import SpitiExtensionPoints
import SwiftUI
import SpitiCore

extension SpitiExtensionHost {
    func editorAccessories(
        logicalPath: String,
        origin: EditorOrigin,
        surface: EditorAccessorySurface
    ) -> [AnyView] {
        extensionHost.editor.editorAccessories(
            logicalPath: logicalPath,
            origin: origin,
            surface: surface
        )
    }

    func anchoredBlockRevision(for logicalPath: String) -> Int {
        extensionHost.editor.anchoredBlocksCache.revision(for: CanonicalLogicalPath(logicalPath).rawValue)
    }

    func anchoredBlocks(for logicalPath: String) -> [ScopedAnchoredBlock] {
        let canonical = CanonicalLogicalPath(logicalPath).rawValue
        return extensionHost.editor.anchoredBlocks(for: canonical) {
            self.blockHostRevision
        }
    }

    func makeAnchoredBlockView(
        moduleID: String,
        input: AnchoredBlockInput,
        actions: BlockFocusActions
    ) -> AnyView? {
        extensionHost.editor.makeAnchoredBlockView(
            moduleID: moduleID,
            input: input,
            actions: actions
        )
    }

    func invalidateAnchoredBlocks(for logicalPath: String?) {
        let canonical = logicalPath.map { CanonicalLogicalPath($0).rawValue }
        extensionHost.editor.anchoredBlocksCache.invalidate(for: canonical)
    }
}

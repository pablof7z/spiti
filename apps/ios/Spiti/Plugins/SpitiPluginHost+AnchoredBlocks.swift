import Foundation
import SpitiPluginKit
import SwiftUI

/// Host-scoped wrapper pairing a plugin-provided anchored virtual block with a
/// host-assigned `PluginScopedID(pluginID: plugin.pluginID, id: block.id)`.
struct HostAnchoredBlock: Identifiable, Equatable, Hashable, Sendable {
    let id: PluginScopedID
    let block: PluginAnchoredBlock

    var pluginID: String { id.pluginID }
}

extension SpitiPluginHost {
    func notifyAnchoredBlockHostsAttached() {
        for plugin in registeredUIPlugins {
            guard let provider = plugin as? any PluginAnchoredBlockProviding else { continue }
            provider.onAnchoredBlockHostAttached(makeAnchoredBlockHost(for: plugin.pluginID), context: self)
        }
    }

    func makeAnchoredBlockHost(for pluginID: String) -> PluginAnchoredBlockHost {
        PluginAnchoredBlockHost(
            invalidateHandler: { [weak self] logicalPath in
                guard let self, !self.isHostShutDown else { return }
                self.invalidateAnchoredBlocks(for: logicalPath)
            },
            focusHandler: { [weak self] blockID, logicalPath in
                guard let self, !self.isHostShutDown else { return }
                let scopedID = PluginScopedID(pluginID: pluginID, id: blockID)
                self.dispatchEditorCommand(.focusAnchoredBlock(scopedID), forLogicalPath: logicalPath)
            }
        )
    }

    func anchoredBlockRevision(for logicalPath: String) -> Int {
        anchoredBlocksCache.revision(for: logicalPath)
    }

    func anchoredBlocks(for logicalPath: String) -> [HostAnchoredBlock] {
        anchoredBlocksCache.getOrCompute(
            for: logicalPath,
            documentRevision: { self.documentRevision(for: logicalPath) },
            blockHostRevision: { self.blockHostRevision },
            storeID: { self.hostStore.map(ObjectIdentifier.init) },
            compute: {
                var result: [HostAnchoredBlock] = []
                for plugin in self.registeredUIPlugins {
                    guard let provider = plugin as? any PluginAnchoredBlockProviding else { continue }
                    for block in provider.anchoredBlocks(for: logicalPath, context: self) {
                        result.append(HostAnchoredBlock(
                            id: PluginScopedID(pluginID: plugin.pluginID, id: block.id),
                            block: block
                        ))
                    }
                }
                return result
            }
        )
    }

    func makeAnchoredBlockView(
        pluginID: String,
        input: PluginAnchoredBlockInput,
        actions: PluginBlockFocusActions
    ) -> AnyView? {
        guard let plugin = registeredUIPlugins.first(where: { $0.pluginID == pluginID }),
              let provider = plugin as? any PluginAnchoredBlockProviding else {
            return nil
        }
        return provider.makeAnchoredBlockView(input: input, actions: actions, context: self)
    }

    func invalidateAnchoredBlocks(for logicalPath: String?) {
        anchoredBlocksCache.invalidate(for: logicalPath) { self.allocateRevision() }
    }
}

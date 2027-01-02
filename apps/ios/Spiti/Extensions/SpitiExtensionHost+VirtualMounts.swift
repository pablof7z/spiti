import Foundation
import NotesPeer
import SpitiExtensionPoints
import SpitiCore

extension SpitiExtensionHost {
    func syncCompiledHeadlessActions(from peer: LocalNotes?) {
        guard let peer else { return }
        for desc in peer.compiledPlugins() {
            for actionID in ["send-action", "list", "create", "reply", "send-review", "metadata", "delete"] {
                if let action = try? peer.compiledHeadlessAction(pluginId: desc.id, actionId: actionID) {
                    let fields = action.outputFields.map {
                        CommandOutputField(
                            id: $0.id,
                            label: $0.label,
                            semanticType: CommandSemanticType(rawValue: $0.semanticType),
                            mayBeMissing: $0.mayBeMissing
                        )
                    }
                    extensionHost.commands.registerHeadlessAction(
                        HeadlessCommandDescriptor(
                            moduleID: desc.id,
                            actionID: action.actionId,
                            canonicalID: action.canonicalId,
                            outputFields: fields
                        )
                    )
                }
            }
        }
    }

    func listVirtualChildren(
        at logicalPath: String,
        cursor: String?,
        limit: UInt32
    ) async throws -> VirtualPage {
        guard let peer = hostStore?.notes else {
            return VirtualPage(nodes: [], nextCursor: nil)
        }
        return try await VirtualMountBridgeMapper.listVirtualChildren(
            from: peer,
            at: logicalPath,
            cursor: cursor,
            limit: limit
        )
    }

    func saveMountBinding(
        _ binding: MountBinding,
        expectedGroupID: String,
        original: MountBinding? = nil
    ) async throws -> MountBinding {
        guard activeGroupID == expectedGroupID else {
            throw VirtualMountTransportError.providerFailure("The active group changed. Reopen the mount editor.")
        }
        guard let peer = hostStore?.notes else {
            throw VirtualMountTransportError.unavailable("Open the group before editing a mount.")
        }
        do {
            let saved = try await VirtualMountBridgeMapper.saveMountBinding(
                binding,
                to: peer,
                expectedGroupID: expectedGroupID,
                original: original
            )
            await refreshHostSnapshotOffMainActor(for: peer)
            return saved
        } catch {
            await refreshHostSnapshotOffMainActor(for: peer)
            throw error
        }
    }

    private func refreshHostSnapshotOffMainActor(for peer: LocalNotes) async {
        guard !isHostShutDown, hostStore?.notes === peer else { return }
        guard let snapshot = try? await BlockingFFIRunner.call({
            PluginHostSnapshot.fetch(from: peer)
        }) else {
            return
        }
        guard !isHostShutDown, hostStore?.notes === peer else { return }
        applyHostSnapshot(snapshot, peer: peer)
    }
}

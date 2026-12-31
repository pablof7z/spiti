import Foundation
import NotesPeer
import SpitiExtensionPoints
import SpitiCore

/// Off-`@MainActor` snapshot of host-level plugin metadata fetched alongside `ReloadSnapshot`.
struct PluginHostSnapshot: Sendable {
    let compiledDescriptors: [FfiPluginDescriptor]
    let ownedPropertyDescriptors: [FfiPluginPropertyDescriptor]
    let mounts: [MountBinding]
    let mountPoints: [MountPoint]

    nonisolated static func fetch(from peer: LocalNotes) -> PluginHostSnapshot {
        let compiled = peer.compiledPlugins()
        let ownedProps = peer.pluginOwnedPropertyDescriptors()
        let mounts = ((try? peer.pluginMounts()) ?? []).map(SpitiExtensionHost.mapBinding)
        let mountPoints = ((try? peer.workspaceMountPoints()) ?? []).map {
            MountPoint(
                id: $0.mountId,
                moduleID: $0.pluginId,
                logicalPath: $0.logicalPath,
                parentLogicalPath: $0.parentLogicalPath,
                title: $0.title,
                available: $0.available
            )
        }
        return PluginHostSnapshot(
            compiledDescriptors: compiled,
            ownedPropertyDescriptors: ownedProps,
            mounts: mounts,
            mountPoints: mountPoints
        )
    }
}

enum VirtualMountTransportError: LocalizedError, Sendable {
    case unavailable(String)
    case providerFailure(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let detail), .providerFailure(let detail):
            return detail
        }
    }

    nonisolated static func translate(_ error: Error) -> Error {
        if error is VirtualMountTransportError {
            return error
        }
        if let ffiError = error as? FfiPluginError {
            switch ffiError {
            case .NotFound(let detail):
                return VirtualMountTransportError.unavailable(detail)
            case .Conflict(let detail),
                 .CapabilityDenied(let detail),
                 .InvalidConfig(let detail),
                 .InvalidAction(let detail),
                 .ProviderFailure(let detail):
                return VirtualMountTransportError.providerFailure(detail)
            }
        }
        if error is WorkspaceError {
            return VirtualMountTransportError.unavailable(error.localizedDescription)
        }
        return error
    }
}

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
        let page = try await BlockingFFIRunner.call {
            do {
                return try peer.listVirtualChildren(logicalPath: logicalPath, cursor: cursor, limit: limit)
            } catch {
                throw VirtualMountTransportError.translate(error)
            }
        }
        return VirtualPage(
            nodes: page.nodes.map(Self.mapNode),
            nextCursor: page.nextCursor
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
        let ffiOriginal = original.map(Self.ffiBinding)
        do {
            let saved = try await BlockingFFIRunner.call {
                do {
                    return try peer.savePluginMountOptions(
                        expectedGroupId: expectedGroupID,
                        pluginId: binding.moduleID,
                        original: ffiOriginal,
                        path: binding.mountPath,
                        editsJson: binding.optionsJSON
                    )
                } catch {
                    throw VirtualMountTransportError.translate(error)
                }
            }
            await refreshHostSnapshotOffMainActor(for: peer)
            return Self.mapBinding(saved)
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

    nonisolated static func mapBinding(_ b: FfiMountBinding) -> MountBinding {
        MountBinding(
            id: b.id,
            moduleID: b.pluginId,
            mountPath: b.mountPath,
            pattern: b.pattern,
            optionsJSON: b.optionsJson,
            sourceToken: b.sourceToken
        )
    }

    nonisolated static func ffiBinding(_ binding: MountBinding) -> FfiMountBinding {
        FfiMountBinding(
            id: binding.id,
            mountPath: binding.mountPath,
            pattern: binding.pattern,
            pluginId: binding.moduleID,
            optionsJson: binding.optionsJSON,
            sourceToken: binding.sourceToken
        )
    }

    nonisolated static func mapNode(_ n: FfiVirtualNode) -> VirtualNode {
        VirtualNode(
            logicalPath: n.logicalPath,
            title: n.title,
            resourceKind: n.resourceKind,
            isContainer: n.isContainer,
            icon: n.icon,
            badgeText: n.badgeText,
            statusTone: n.statusTone.map(mapTone)
        )
    }

    nonisolated static func mapTone(_ t: FfiStatusTone) -> VirtualStatusTone {
        switch t {
        case .neutral: return .neutral
        case .active: return .active
        case .warning: return .warning
        case .error: return .error
        }
    }
}

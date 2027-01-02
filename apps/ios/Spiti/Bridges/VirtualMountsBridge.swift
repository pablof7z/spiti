import Foundation
import NotesPeer
import SpitiExtensionPoints
import SpitiCore

enum VirtualMountBridgeMapper {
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

    static func listVirtualChildren(
        from peer: LocalNotes,
        at logicalPath: String,
        cursor: String?,
        limit: UInt32
    ) async throws -> VirtualPage {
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

    static func saveMountBinding(
        _ binding: MountBinding,
        to peer: LocalNotes,
        expectedGroupID: String,
        original: MountBinding? = nil
    ) async throws -> MountBinding {
        let ffiOriginal = original.map(Self.ffiBinding)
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
        return Self.mapBinding(saved)
    }
}

/// Off-`@MainActor` snapshot of host-level plugin metadata fetched alongside `ReloadSnapshot`.
struct PluginHostSnapshot: Sendable {
    let compiledDescriptors: [FfiPluginDescriptor]
    let ownedPropertyDescriptors: [FfiPluginPropertyDescriptor]
    let mounts: [MountBinding]
    let mountPoints: [MountPoint]

    nonisolated static func fetch(from peer: LocalNotes) -> PluginHostSnapshot {
        let compiled = peer.compiledPlugins()
        let ownedProps = peer.pluginOwnedPropertyDescriptors()
        let mounts = ((try? peer.pluginMounts()) ?? []).map(VirtualMountBridgeMapper.mapBinding)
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

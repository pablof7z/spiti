import Foundation
import NotesPeer
import os
@_spi(SpitiHostTransport) import SpitiPluginKit

/// Plain-text fallback payload returned directly from `SpitiPluginHost` without exposing raw artifact bytes to plugins.
struct PluginPlainTextResource: Sendable {
    let text: String
    let contentType: String
}

/// Off-`@MainActor` snapshot of host-level plugin metadata fetched alongside `ReloadSnapshot`.
struct PluginHostSnapshot: Sendable {
    let compiledDescriptors: [FfiPluginDescriptor]
    let ownedPropertyDescriptors: [FfiPluginPropertyDescriptor]
    let mounts: [PluginMountBinding]
    let mountPoints: [PluginMountPoint]
    let groupSettingsByPlugin: [String: String]

    nonisolated static func fetch(from peer: LocalNotes) -> PluginHostSnapshot {
        let compiled = peer.compiledPlugins()
        let ownedProps = peer.pluginOwnedPropertyDescriptors()
        let mounts = ((try? peer.pluginMounts()) ?? []).map(SpitiPluginHost.mapBinding)
        let mountPoints = ((try? peer.workspaceMountPoints()) ?? []).map {
            PluginMountPoint(
                mountID: $0.mountId,
                logicalPath: $0.logicalPath,
                parentLogicalPath: $0.parentLogicalPath,
                title: $0.title,
                pluginID: $0.pluginId,
                available: $0.available
            )
        }
        let groupSettings = (try? peer.pluginGroupSettings()) ?? [:]
        return PluginHostSnapshot(
            compiledDescriptors: compiled,
            ownedPropertyDescriptors: ownedProps,
            mounts: mounts,
            mountPoints: mountPoints,
            groupSettingsByPlugin: groupSettings
        )
    }
}

/// Per-host non-SwiftUI transport state for cached plugin group settings decoding.
@MainActor
final class PluginHostTransportState {
    private static let logger = Logger(subsystem: "app.pfer.spiti", category: "PluginHostTransport")
    private var groupSettingsByPlugin: [String: String] = [:]
    private let settingsDecodeCache = OpaqueJSONDecodeCache()
    private var loggedCorruptSettingsKeys: Set<String> = []

    func replaceGroupSettings(_ updated: [String: String]) {
        guard groupSettingsByPlugin != updated else { return }
        groupSettingsByPlugin = updated
        settingsDecodeCache.clear()
        loggedCorruptSettingsKeys.removeAll()
    }

    func clear() {
        groupSettingsByPlugin.removeAll()
        settingsDecodeCache.clear()
        loggedCorruptSettingsKeys.removeAll()
    }

    func decodeGroupSettings<T: Sendable>(
        for pluginID: String,
        decode: @Sendable (String) throws -> T
    ) -> T? {
        guard let raw = groupSettingsByPlugin[pluginID] else { return nil }
        do {
            return try settingsDecodeCache.decode(T.self, rawJSON: raw) {
                try decode(raw)
            }
        } catch {
            let logKey = "\(pluginID)::\(raw)"
            if loggedCorruptSettingsKeys.insert(logKey).inserted {
                Self.logger.error(
                    "Failed to decode plugin group settings for \(pluginID, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
            }
            return nil
        }
    }
}

enum PluginTransportErrorTranslator {
    nonisolated static func translate(_ error: Error) -> Error {
        if error is PluginTransportError {
            return error
        }
        if let ffiError = error as? FfiPluginError {
            switch ffiError {
            case .NotFound(let detail):
                return PluginTransportError.unavailable(detail)
            case .Conflict(let detail),
                 .CapabilityDenied(let detail),
                 .InvalidConfig(let detail),
                 .InvalidAction(let detail),
                 .ProviderFailure(let detail):
                return PluginTransportError.providerFailure(detail)
            }
        }
        if error is WorkspaceError {
            return PluginTransportError.unavailable(error.localizedDescription)
        }
        return error
    }
}

extension SpitiPluginHost: PluginHostRawTransport {
    func compiledHeadlessAction(pluginID: String, actionID: String) -> PluginHeadlessAction? {
        guard let peer = hostStore?.notes,
              let action = try? peer.compiledHeadlessAction(pluginId: pluginID, actionId: actionID) else {
            return nil
        }
        let fields = action.outputFields.map { field in
            PluginCommandOutputField(
                id: field.id,
                label: field.label,
                semanticType: CommandSemanticType(rawValue: field.semanticType),
                mayBeMissing: field.mayBeMissing
            )
        }
        return PluginHeadlessAction(
            pluginID: pluginID,
            actionID: action.actionId,
            canonicalID: action.canonicalId,
            outputFields: fields
        )
    }

    func subscribePluginStreamRaw(
        pluginID: String,
        streamID: String,
        encode: @escaping @Sendable () throws -> String
    ) -> AsyncThrowingStream<UInt64, Error> {
        guard let peer = hostStore?.notes else {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: PluginTransportError.unavailable(pluginID))
            }
        }
        return notesPeerRevisionStream(mapError: PluginTransportErrorTranslator.translate) { observer in
            let paramsJSON = try encode()
            return try await peer.subscribePluginStream(
                pluginId: pluginID,
                streamId: streamID,
                paramsJson: paramsJSON,
                observer: observer
            )
        }
    }

    func listVirtualChildren(
        at logicalPath: String,
        cursor: String?,
        limit: UInt32
    ) async throws -> PluginVirtualPage {
        guard let peer = hostStore?.notes else {
            return PluginVirtualPage(nodes: [], nextCursor: nil)
        }
        let page = try await BlockingFFIRunner.call {
            do {
                return try peer.listVirtualChildren(logicalPath: logicalPath, cursor: cursor, limit: limit)
            } catch {
                throw PluginTransportErrorTranslator.translate(error)
            }
        }
        return PluginVirtualPage(
            nodes: page.nodes.map(Self.mapNode),
            nextCursor: page.nextCursor
        )
    }

    func readPlainTextResource(at logicalPath: String) async throws -> PluginPlainTextResource {
        guard let peer = hostStore?.notes else {
            throw PluginTransportError.unavailable(logicalPath)
        }
        return try await BlockingFFIRunner.call {
            let payload: FfiArtifactPayload
            do {
                payload = try peer.readVirtualResource(logicalPath: logicalPath)
            } catch {
                throw PluginTransportErrorTranslator.translate(error)
            }
            let data = Data(payload.bytes)
            let text = String(data: data, encoding: .utf8)
                ?? "<\(data.count) bytes of \(payload.contentType)>"
            return PluginPlainTextResource(text: text, contentType: payload.contentType)
        }
    }

    func readVirtualResourceRaw<T: Sendable>(
        at logicalPath: String,
        decode: @escaping @Sendable (Data) throws -> T
    ) async throws -> TypedVirtualResource<T> {
        guard let peer = hostStore?.notes else {
            throw PluginTransportError.unavailable(logicalPath)
        }
        return try await BlockingFFIRunner.call {
            let payload: FfiArtifactPayload
            do {
                payload = try peer.readVirtualResource(logicalPath: logicalPath)
            } catch {
                throw PluginTransportErrorTranslator.translate(error)
            }
            let decoded = try decode(Data(payload.bytes))
            return TypedVirtualResource(payload: decoded, cursor: payload.cursor)
        }
    }

    func pollVirtualDeltaRaw<T: Sendable>(
        at logicalPath: String,
        sinceCursor: String?,
        timeoutMs: UInt32,
        decode: @escaping @Sendable (Data) throws -> T
    ) async throws -> TypedVirtualDelta<T>? {
        guard let peer = hostStore?.notes else { return nil }
        return try await BlockingFFIRunner.call(qos: .utility) {
            let delta: FfiProviderDelta?
            do {
                delta = try peer.pollVirtualDelta(
                    logicalPath: logicalPath,
                    sinceCursor: sinceCursor,
                    timeoutMs: timeoutMs
                )
            } catch {
                throw PluginTransportErrorTranslator.translate(error)
            }
            guard let delta, let payload = delta.payload else { return nil }
            let decoded = try decode(Data(payload.bytes))
            return TypedVirtualDelta(payload: decoded, cursor: delta.cursor)
        }
    }

    func queryPluginRaw<T: Sendable>(
        pluginID: String,
        queryID: String,
        encode: @escaping @Sendable () throws -> String,
        decode: @escaping @Sendable (Data) throws -> T
    ) async throws -> T {
        guard let peer = hostStore?.notes else {
            throw PluginTransportError.unavailable(pluginID)
        }
        return try await BlockingFFIRunner.call {
            let paramsJSON = try encode()
            let data: Data
            do {
                data = try peer.queryPlugin(pluginId: pluginID, queryId: queryID, paramsJson: paramsJSON)
            } catch {
                throw PluginTransportErrorTranslator.translate(error)
            }
            return try decode(data)
        }
    }

    func invokeVirtualActionRaw<T: Sendable>(
        at logicalPath: String,
        actionID: String,
        encode: @escaping @Sendable () throws -> String,
        decode: @escaping @Sendable (Data) throws -> T
    ) async throws -> TypedPluginActionResult<T> {
        guard let peer = hostStore?.notes else {
            throw PluginTransportError.unavailable(logicalPath)
        }
        return try await BlockingFFIRunner.call {
            let payloadJSON = try encode()
            let result: FfiProviderActionResult
            do {
                result = try peer.invokeVirtualAction(
                    logicalPath: logicalPath,
                    actionId: actionID,
                    payloadJson: payloadJSON
                )
            } catch {
                throw PluginTransportErrorTranslator.translate(error)
            }
            let updated = try result.updatedPayload.map { try decode(Data($0.bytes)) }
            return TypedPluginActionResult(
                message: result.message,
                updated: updated,
                cursor: result.updatedPayload?.cursor
            )
        }
    }

    func invokePluginActionRaw<T: Sendable>(
        pluginID: String,
        actionID: String,
        encode: @escaping @Sendable () throws -> String,
        decode: @escaping @Sendable (Data) throws -> T
    ) async throws -> TypedPluginActionResult<T> {
        guard let peer = hostStore?.notes else {
            throw PluginTransportError.unavailable(pluginID)
        }
        return try await BlockingFFIRunner.call {
            let paramsJSON = try encode()
            let result: FfiProviderActionResult
            do {
                result = try peer.invokePluginAction(
                    pluginId: pluginID,
                    actionId: actionID,
                    paramsJson: paramsJSON
                )
            } catch {
                throw PluginTransportErrorTranslator.translate(error)
            }
            let updated = try result.updatedPayload.map { try decode(Data($0.bytes)) }
            return TypedPluginActionResult(
                message: result.message,
                updated: updated,
                cursor: result.updatedPayload?.cursor
            )
        }
    }

    func pluginGroupSettingsRaw<T: Sendable>(
        for pluginID: String,
        decode: @Sendable (String) throws -> T
    ) -> T? {
        transportState.decodeGroupSettings(for: pluginID, decode: decode)
    }

    func setPluginGroupSettingsRaw(
        for pluginID: String,
        encode: @escaping @Sendable () throws -> String
    ) async throws {
        guard let peer = hostStore?.notes else {
            throw PluginTransportError.unavailable("Open a group before saving plugin settings.")
        }
        let snapshot = try await BlockingFFIRunner.call {
            let json = try encode()
            do {
                try peer.setPluginGroupSettingsJson(pluginId: pluginID, settingsJson: json)
            } catch {
                throw PluginTransportErrorTranslator.translate(error)
            }
            return PluginHostSnapshot.fetch(from: peer)
        }
        guard !isHostShutDown, hostStore?.notes === peer else { return }
        applyHostSnapshot(snapshot, peer: peer)
    }

    func setPluginLocalConfigRaw(pluginID: String, configJSON: String) throws {
        guard let peer = hostStore?.notes else { return }
        do {
            try peer.setPluginLocalConfig(pluginId: pluginID, configJson: configJSON)
        } catch {
            throw PluginTransportErrorTranslator.translate(error)
        }
        let previouslyLoadedPaths = Array(virtualChildrenByPath.keys)
        clearVirtualChildrenCache()
        hostStore?.bumpSidebarRevisionForPluginUpdate()
        for path in previouslyLoadedPaths {
            loadVirtualChildrenIfNeeded(for: path)
        }
        bumpBlockHostRevision()
    }

    func saveMountOptionsRaw(
        expectedGroupID: String,
        pluginID: String,
        original: PluginMountBinding?,
        path: String?,
        encode: @escaping @Sendable () throws -> String
    ) async throws -> PluginMountBinding {
        guard activeGroupID == expectedGroupID else {
            throw PluginTransportError.providerFailure("The active group changed. Reopen the mount editor.")
        }
        guard let peer = hostStore?.notes else {
            throw PluginTransportError.unavailable("Open the group before editing a mount.")
        }
        let ffiOriginal = original.map(Self.ffiBinding)
        do {
            let saved = try await BlockingFFIRunner.call {
                let editsJSON = try encode()
                do {
                    return try peer.savePluginMountOptions(
                        expectedGroupId: expectedGroupID,
                        pluginId: pluginID,
                        original: ffiOriginal,
                        path: path,
                        editsJson: editsJSON
                    )
                } catch {
                    throw PluginTransportErrorTranslator.translate(error)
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

    nonisolated static func mapBinding(_ b: FfiMountBinding) -> PluginMountBinding {
        PluginMountBinding(
            id: b.id,
            pluginID: b.pluginId,
            mountPath: b.mountPath,
            pattern: b.pattern,
            optionsJSON: b.optionsJson,
            sourceToken: b.sourceToken
        )
    }

    nonisolated static func ffiBinding(_ binding: PluginMountBinding) -> FfiMountBinding {
        FfiMountBinding(
            id: binding.id,
            mountPath: binding.mountPath,
            pattern: binding.pattern,
            pluginId: binding.pluginID,
            optionsJson: binding.rawOptionsJSON,
            sourceToken: binding.sourceToken
        )
    }

    nonisolated static func mapNode(_ n: FfiVirtualNode) -> PluginVirtualNode {
        PluginVirtualNode(
            logicalPath: n.logicalPath,
            relPath: n.relPath,
            title: n.title,
            resourceKind: n.resourceKind,
            isContainer: n.isContainer,
            icon: n.icon,
            badgeText: n.badgeText,
            statusTone: n.statusTone.map(mapTone)
        )
    }

    nonisolated static func mapTone(_ t: FfiStatusTone) -> PluginStatusTone {
        switch t {
        case .neutral: return .neutral
        case .active: return .active
        case .warning: return .warning
        case .error: return .error
        }
    }
}

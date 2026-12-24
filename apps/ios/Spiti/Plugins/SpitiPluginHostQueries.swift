import Foundation
import NotesPeer
import SpitiPluginKit

extension SpitiPluginHost {
    func compiledHeadlessAction(pluginID: String, actionID: String) -> PluginHeadlessAction? {
        guard let peer = hostStore?.notes else { return nil }
        return PluginProviderFFI.compiledHeadlessAction(peer: peer, pluginID: pluginID, actionID: actionID)
    }

    func queryPlugin(pluginID: String, queryID: String, paramsJSON: String) async throws -> Data {
        guard let peer = hostStore?.notes else {
            throw FfiPluginError.NotFound(detail: pluginID)
        }
        return try await PluginProviderFFI.call {
            try peer.queryPlugin(pluginId: pluginID, queryId: queryID, paramsJson: paramsJSON)
        }
    }

    func waitPluginStreamChange(pluginID: String, streamID: String, afterRev: UInt64) async throws -> UInt64 {
        guard let peer = hostStore?.notes else {
            throw FfiPluginError.NotFound(detail: pluginID)
        }
        return try await peer.waitPluginStreamChange(
            pluginId: pluginID,
            streamId: streamID,
            afterRev: afterRev
        )
    }

    func invokePluginAction(
        pluginID: String,
        actionID: String,
        paramsJSON: String
    ) async throws -> PluginActionResult {
        guard let peer = hostStore?.notes else {
            throw FfiPluginError.NotFound(detail: pluginID)
        }
        let result = try await PluginProviderFFI.call {
            try peer.invokePluginAction(pluginId: pluginID, actionId: actionID, paramsJson: paramsJSON)
        }
        return Self.mapActionResult(result)
    }
}

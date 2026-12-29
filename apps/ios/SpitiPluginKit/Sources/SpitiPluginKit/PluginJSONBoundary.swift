import Foundation

fileprivate enum SpitiPluginJSON {
    static func encodeToData<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func encodeToString<T: Encodable>(_ value: T) throws -> String {
        let data = try encodeToData(value)
        guard let string = String(data: data, encoding: .utf8) else {
            throw EncodingError.invalidValue(
                value,
                .init(codingPath: [], debugDescription: "Encoded JSON was not valid UTF-8")
            )
        }
        return string
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }

    static func decode<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
        guard let data = json.data(using: .utf8) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: [], debugDescription: "Invalid UTF-8 JSON string")
            )
        }
        return try decode(type, from: data)
    }
}

/// Thread-safe bounded cache for decoding immutable opaque JSON strings into typed `Sendable` values.
/// Caches both decoded values and decode errors without logging side effects.
@_spi(SpitiHostTransport)
public final class OpaqueJSONDecodeCache: @unchecked Sendable {
    private struct CacheKey: Hashable {
        let typeID: ObjectIdentifier
        let rawJSON: String
    }

    private let lock = NSLock()
    private let maxEntries: Int
    private var entries: [CacheKey: Result<any Sendable, Error>] = [:]
    private var insertionOrder: [CacheKey] = []

    fileprivate static let sharedValueWrapperCache = OpaqueJSONDecodeCache()

    public init(maxEntries: Int = 256) {
        self.maxEntries = max(1, maxEntries)
    }

    public func decode<T: Sendable>(
        _ type: T.Type,
        rawJSON: String,
        decode: () throws -> T
    ) throws -> T {
        let key = CacheKey(typeID: ObjectIdentifier(type), rawJSON: rawJSON)

        lock.lock()
        let cached = entries[key]
        lock.unlock()

        if let cached {
            return try unwrap(cached, as: type)
        }

        let result: Result<any Sendable, Error>
        do {
            result = .success(try decode())
        } catch {
            result = .failure(error)
        }

        lock.lock()
        if entries[key] == nil {
            if entries.count >= maxEntries, !insertionOrder.isEmpty {
                let evicted = insertionOrder.removeFirst()
                entries.removeValue(forKey: evicted)
            }
            entries[key] = result
            insertionOrder.append(key)
        }
        lock.unlock()

        return try unwrap(result, as: type)
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        insertionOrder.removeAll()
        lock.unlock()
    }

    private func unwrap<T: Sendable>(_ result: Result<any Sendable, Error>, as type: T.Type) throws -> T {
        let value = try result.get()
        guard let typed = value as? T else {
            throw DecodingError.typeMismatch(
                type,
                .init(codingPath: [], debugDescription: "Cached JSON value had unexpected type")
            )
        }
        return typed
    }
}

/// Host-to-plugin transport errors preserving Rust `FfiPluginError` detail messages across the boundary.
public enum PluginTransportError: Error, LocalizedError, Sendable {
    case unsupported
    case unavailable(String)
    case providerFailure(String)

    public var errorDescription: String? {
        switch self {
        case .unsupported:
            return "Plugin operation is not supported."
        case .unavailable(let detail):
            return detail
        case .providerFailure(let detail):
            return detail
        }
    }
}

public extension CommandValue {
    /// Deterministic canonical JSON representation for storage keys and composite display strings.
    var canonicalStorageKey: String {
        (try? SpitiPluginJSON.encodeToString(self)) ?? ""
    }
}

/// Typed virtual resource read result returned by `PluginHostContext.readVirtualResource`.
public struct TypedVirtualResource<Payload: Sendable>: Sendable {
    public let payload: Payload
    public let cursor: String?

    public init(payload: Payload, cursor: String? = nil) {
        self.payload = payload
        self.cursor = cursor
    }
}

extension TypedVirtualResource: Equatable where Payload: Equatable {}

/// Typed virtual delta returned by `PluginHostContext.pollVirtualDelta`.
public struct TypedVirtualDelta<Payload: Sendable>: Sendable {
    public let payload: Payload
    public let cursor: String

    public init(payload: Payload, cursor: String) {
        self.payload = payload
        self.cursor = cursor
    }
}

extension TypedVirtualDelta: Equatable where Payload: Equatable {}

/// Typed result of a virtual or plugin action. Errors throw rather than returning `ok: false`.
public struct TypedPluginActionResult<Payload: Sendable>: Sendable {
    public let message: String?
    public let updated: Payload?
    public let cursor: String?

    public init(message: String? = nil, updated: Payload? = nil, cursor: String? = nil) {
        self.message = message
        self.updated = updated
        self.cursor = cursor
    }
}

extension TypedPluginActionResult: Equatable where Payload: Equatable {}

/// Marker response type used by void `PluginNoteDataHost.invokeNoteAction` convenience overloads.
public struct IgnoredNoteActionResponse: Decodable, Equatable, Sendable {
    public init() {}
}

/// Marker payload/response type for parameterless or ignored-body plugin calls.
public struct EmptyPluginPayload: Codable, Hashable, Sendable {
    public init() {}
}

/// Serializable descriptor for a plugin-owned workspace pane (tab or split leaf).
public struct PluginPaneDescriptor: Codable, Equatable, Hashable, Sendable {
    public let pluginID: String
    public let paneKind: String
    private let payloadJSON: String
    public let title: String
    public let systemImage: String

    private enum CodingKeys: String, CodingKey {
        case pluginID
        case paneKind
        case payloadJSON
        case title
        case systemImage
    }

    public init(
        pluginID: String,
        paneKind: String,
        title: String,
        systemImage: String = "puzzlepiece.extension"
    ) {
        self.pluginID = pluginID
        self.paneKind = paneKind
        self.payloadJSON = "{}"
        self.title = title
        self.systemImage = systemImage
    }

    public init<Payload: Encodable>(
        pluginID: String,
        paneKind: String,
        payload: Payload,
        title: String,
        systemImage: String = "puzzlepiece.extension"
    ) {
        self.pluginID = pluginID
        self.paneKind = paneKind
        do {
            self.payloadJSON = try SpitiPluginJSON.encodeToString(payload)
        } catch {
            preconditionFailure("PluginPaneDescriptor payload encoding failed for \(pluginID)/\(paneKind): \(error)")
        }
        self.title = title
        self.systemImage = systemImage
    }

    private init(
        pluginID: String,
        paneKind: String,
        rawPayloadJSON: String,
        title: String,
        systemImage: String
    ) {
        self.pluginID = pluginID
        self.paneKind = paneKind
        self.payloadJSON = rawPayloadJSON
        self.title = title
        self.systemImage = systemImage
    }

    public func decodePayload<Payload: Decodable & Sendable>(_ type: Payload.Type) -> Payload? {
        try? OpaqueJSONDecodeCache.sharedValueWrapperCache.decode(type, rawJSON: payloadJSON) {
            try SpitiPluginJSON.decode(type, from: payloadJSON)
        }
    }

    public func matchesTarget(of other: PluginPaneDescriptor) -> Bool {
        pluginID == other.pluginID && paneKind == other.paneKind && payloadJSON == other.payloadJSON
    }

    public func updatingTitle(_ title: String) -> PluginPaneDescriptor {
        PluginPaneDescriptor(
            pluginID: pluginID,
            paneKind: paneKind,
            rawPayloadJSON: payloadJSON,
            title: title,
            systemImage: systemImage
        )
    }
}

/// Synced mount binding owned by `.settings.json` (`plugins.mounts`).
public struct PluginMountBinding: Identifiable, Hashable, Sendable {
    public let id: String
    public let pluginID: String
    public let mountPath: String?
    public let pattern: String?
    private let optionsJSON: String
    public let sourceToken: String?

    @_spi(SpitiHostTransport)
    public init(
        id: String,
        pluginID: String,
        mountPath: String?,
        pattern: String? = nil,
        optionsJSON: String,
        sourceToken: String? = nil
    ) {
        self.id = id
        self.pluginID = pluginID
        self.mountPath = mountPath
        self.pattern = pattern
        self.optionsJSON = optionsJSON
        self.sourceToken = sourceToken
    }

    @_spi(SpitiHostTransport)
    public var rawOptionsJSON: String { optionsJSON }

    public init(
        id: String,
        pluginID: String,
        mountPath: String?,
        pattern: String? = nil,
        sourceToken: String? = nil
    ) {
        self.id = id
        self.pluginID = pluginID
        self.mountPath = mountPath
        self.pattern = pattern
        self.optionsJSON = "{}"
        self.sourceToken = sourceToken
    }

    public init<Options: Encodable>(
        id: String,
        pluginID: String,
        mountPath: String?,
        pattern: String? = nil,
        options: Options,
        sourceToken: String? = nil
    ) {
        self.id = id
        self.pluginID = pluginID
        self.mountPath = mountPath
        self.pattern = pattern
        do {
            self.optionsJSON = try SpitiPluginJSON.encodeToString(options)
        } catch {
            preconditionFailure("PluginMountBinding options encoding failed for \(pluginID)/\(id): \(error)")
        }
        self.sourceToken = sourceToken
    }

    public func decodeOptions<T: Decodable & Sendable>(_ type: T.Type) throws -> T {
        try OpaqueJSONDecodeCache.sharedValueWrapperCache.decode(type, rawJSON: optionsJSON) {
            try SpitiPluginJSON.decode(type, from: optionsJSON)
        }
    }
}

/// Host-internal raw transport protocol bridging opaque JSON/bytes off `@MainActor`.
/// Imported strictly by `apps/ios/Spiti/Bridges/` and `SpitiTests`.
@MainActor
@_spi(SpitiHostTransport)
public protocol PluginHostRawTransport: PluginHostContext {
    func readVirtualResourceRaw<T: Sendable>(
        at logicalPath: String,
        decode: @escaping @Sendable (Data) throws -> T
    ) async throws -> TypedVirtualResource<T>

    func pollVirtualDeltaRaw<T: Sendable>(
        at logicalPath: String,
        sinceCursor: String?,
        timeoutMs: UInt32,
        decode: @escaping @Sendable (Data) throws -> T
    ) async throws -> TypedVirtualDelta<T>?

    func queryPluginRaw<T: Sendable>(
        pluginID: String,
        queryID: String,
        encode: @escaping @Sendable () throws -> String,
        decode: @escaping @Sendable (Data) throws -> T
    ) async throws -> T

    func subscribePluginStreamRaw(
        pluginID: String,
        streamID: String,
        encode: @escaping @Sendable () throws -> String
    ) -> AsyncThrowingStream<UInt64, Error>

    func invokeVirtualActionRaw<T: Sendable>(
        at logicalPath: String,
        actionID: String,
        encode: @escaping @Sendable () throws -> String,
        decode: @escaping @Sendable (Data) throws -> T
    ) async throws -> TypedPluginActionResult<T>

    func invokePluginActionRaw<T: Sendable>(
        pluginID: String,
        actionID: String,
        encode: @escaping @Sendable () throws -> String,
        decode: @escaping @Sendable (Data) throws -> T
    ) async throws -> TypedPluginActionResult<T>

    func pluginGroupSettingsRaw<T: Sendable>(
        for pluginID: String,
        decode: @Sendable (String) throws -> T
    ) -> T?

    func setPluginGroupSettingsRaw(
        for pluginID: String,
        encode: @escaping @Sendable () throws -> String
    ) async throws

    func setPluginLocalConfigRaw(pluginID: String, configJSON: String) throws

    func saveMountOptionsRaw(
        expectedGroupID: String,
        pluginID: String,
        original: PluginMountBinding?,
        path: String?,
        encode: @escaping @Sendable () throws -> String
    ) async throws -> PluginMountBinding
}

@_spi(SpitiHostTransport)
public extension PluginHostRawTransport {
    func readVirtualResource<T: Decodable & Sendable>(
        _ type: T.Type,
        at logicalPath: String
    ) async throws -> TypedVirtualResource<T> {
        try await readVirtualResourceRaw(at: logicalPath) { data in
            try SpitiPluginJSON.decode(type, from: data)
        }
    }

    func pollVirtualDelta<T: Decodable & Sendable>(
        _ type: T.Type,
        at logicalPath: String,
        sinceCursor: String?,
        timeoutMs: UInt32
    ) async throws -> TypedVirtualDelta<T>? {
        try await pollVirtualDeltaRaw(
            at: logicalPath,
            sinceCursor: sinceCursor,
            timeoutMs: timeoutMs
        ) { data in
            try SpitiPluginJSON.decode(type, from: data)
        }
    }

    func queryPlugin<Request: Encodable & Sendable, Response: Decodable & Sendable>(
        pluginID: String,
        queryID: String,
        params: Request,
        as responseType: Response.Type
    ) async throws -> Response {
        try await queryPluginRaw(
            pluginID: pluginID,
            queryID: queryID,
            encode: { try SpitiPluginJSON.encodeToString(params) },
            decode: { data in try SpitiPluginJSON.decode(responseType, from: data) }
        )
    }

    func subscribePluginStream<Request: Encodable & Sendable>(
        pluginID: String,
        streamID: String,
        params: Request
    ) -> AsyncThrowingStream<UInt64, Error> {
        subscribePluginStreamRaw(
            pluginID: pluginID,
            streamID: streamID,
            encode: { try SpitiPluginJSON.encodeToString(params) }
        )
    }

    func invokeVirtualAction<Request: Encodable & Sendable, Response: Decodable & Sendable>(
        at logicalPath: String,
        actionID: String,
        payload: Request,
        returning responseType: Response.Type
    ) async throws -> TypedPluginActionResult<Response> {
        try await invokeVirtualActionRaw(
            at: logicalPath,
            actionID: actionID,
            encode: { try SpitiPluginJSON.encodeToString(payload) },
            decode: { data in try SpitiPluginJSON.decode(responseType, from: data) }
        )
    }

    func invokePluginAction<Request: Encodable & Sendable, Response: Decodable & Sendable>(
        pluginID: String,
        actionID: String,
        params: Request,
        returning responseType: Response.Type
    ) async throws -> TypedPluginActionResult<Response> {
        try await invokePluginActionRaw(
            pluginID: pluginID,
            actionID: actionID,
            encode: { try SpitiPluginJSON.encodeToString(params) },
            decode: { data in try SpitiPluginJSON.decode(responseType, from: data) }
        )
    }

    func pluginGroupSettings<T: Decodable & Sendable>(
        _ type: T.Type,
        for pluginID: String
    ) -> T? {
        pluginGroupSettingsRaw(for: pluginID) { raw in
            try SpitiPluginJSON.decode(type, from: raw)
        }
    }

    func setPluginGroupSettings<T: Encodable & Sendable>(
        _ value: T,
        for pluginID: String
    ) async throws {
        try await setPluginGroupSettingsRaw(for: pluginID) {
            try SpitiPluginJSON.encodeToString(value)
        }
    }

    func setPluginLocalConfig<T: Encodable>(
        _ value: T,
        for pluginID: String
    ) throws {
        let json = try SpitiPluginJSON.encodeToString(value)
        try setPluginLocalConfigRaw(pluginID: pluginID, configJSON: json)
    }

    func saveMountOptions<Edits: Encodable & Sendable>(
        expectedGroupID: String,
        pluginID: String,
        original: PluginMountBinding?,
        path: String?,
        edits: Edits
    ) async throws -> PluginMountBinding {
        try await saveMountOptionsRaw(
            expectedGroupID: expectedGroupID,
            pluginID: pluginID,
            original: original,
            path: path
        ) {
            try SpitiPluginJSON.encodeToString(edits)
        }
    }
}

/// Host-internal raw transport protocol for per-note plugin actions off `@MainActor`.
/// Imported strictly by `apps/ios/Spiti/Bridges/` and `SpitiTests`.
@MainActor
@_spi(SpitiHostTransport)
public protocol PluginNoteDataRawTransport: PluginNoteDataHost {
    func invokeNoteActionRaw<T: Sendable>(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        author: String,
        role: String,
        encode: @escaping @Sendable () throws -> (payloadJSON: String, invocationContextJSON: String?),
        decode: @escaping @Sendable (String) throws -> T
    ) async throws -> T
}

@_spi(SpitiHostTransport)
public extension PluginNoteDataRawTransport {
    func invokeNoteAction<Request: Encodable & Sendable, Response: Decodable & Sendable>(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payload: Request,
        author: String,
        role: String,
        invocationContext: CommandValue?,
        returning responseType: Response.Type
    ) async throws -> Response {
        try await invokeNoteActionRaw(
            for: logicalPath,
            pluginID: pluginID,
            actionID: actionID,
            author: author,
            role: role,
            encode: {
                let payloadJSON = try SpitiPluginJSON.encodeToString(payload)
                let contextJSON = try invocationContext.map { try SpitiPluginJSON.encodeToString($0) }
                return (payloadJSON, contextJSON)
            },
            decode: { raw in
                try SpitiPluginJSON.decode(responseType, from: raw)
            }
        )
    }
}

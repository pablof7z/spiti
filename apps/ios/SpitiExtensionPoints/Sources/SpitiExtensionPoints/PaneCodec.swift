import Foundation

/// Typed, persistable payload for a custom workspace pane registered with `PaneRegistry`.
public protocol PanePayload: Codable, Hashable, Sendable {
    /// Stable globally unique kind identifier (e.g. `"terminal"`, `"tts29.player"`, `"mosaico.channel"`).
    static var paneKind: String { get }
}

/// Persisted descriptor for a module-owned workspace pane tab.
public struct PaneDescriptor: Codable, Hashable, Sendable {
    public let kind: String
    public let title: String
    public let systemImage: String
    /// Deterministic `.sortedKeys` UTF-8 JSON encoding of the pane's `PanePayload`.
    public let payloadJSON: String

    public init<P: PanePayload>(payload: P, title: String, systemImage: String) throws {
        self.kind = P.paneKind
        self.title = title
        self.systemImage = systemImage
        self.payloadJSON = try PaneCodec.encode(payload)
    }

    public init(kind: String, title: String, systemImage: String, payloadJSON: String) {
        self.kind = kind
        self.title = title
        self.systemImage = systemImage
        self.payloadJSON = payloadJSON
    }

    /// Identity match ignoring mutable `title` (used by `revealIfOpen` dedup after live title updates).
    public func matchesTarget(of other: PaneDescriptor) -> Bool {
        kind == other.kind && payloadJSON == other.payloadJSON
    }

    public func updatingTitle(_ nextTitle: String) -> PaneDescriptor {
        PaneDescriptor(kind: kind, title: nextTitle, systemImage: systemImage, payloadJSON: payloadJSON)
    }

    public func withUpdatedPayload<P: PanePayload>(_ payload: P) throws -> PaneDescriptor {
        try PaneDescriptor(payload: payload, title: title, systemImage: systemImage)
    }

    public func decodePayload<P: PanePayload>(_ type: P.Type) throws -> P {
        try PaneCodec.decode(type, from: payloadJSON)
    }
}

/// Pure-Foundation JSON codec for `PanePayload`, kept strictly out of SwiftUI files.
public enum PaneCodec {
    private static let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return enc
    }()

    public static func decode<P: PanePayload>(_ type: P.Type, from json: String) throws -> P {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    public static func encode<P: PanePayload>(_ payload: P) throws -> String {
        let data = try encoder.encode(payload)
        return String(decoding: data, as: UTF8.self)
    }

    public static func decodeJSON<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = trimmed.isEmpty ? "{}" : trimmed
        return try JSONDecoder().decode(type, from: Data(source.utf8))
    }
}

public extension MountBinding {
    func decodeOptions<T: Decodable>(_ type: T.Type) throws -> T {
        try PaneCodec.decodeJSON(type, from: optionsJSON)
    }
}

import Foundation
import NotesPeer

public struct NotesInvite: Equatable, Hashable, Sendable {
    public static let maxNameUTF8Bytes = 120
    public let token: String

    public init(token: String) throws {
        guard formatSpitiCapabilityHttpsUrl(link: .groupInvite(token: token)) != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.token = token
    }

    public init(validatedToken token: String) {
        self.token = token
    }

    public var link: URL {
        guard let formatted = formatSpitiCapabilityHttpsUrl(link: .groupInvite(token: token)),
              let url = URL(string: formatted) else {
            preconditionFailure("notes_peer::formatSpitiCapabilityHttpsUrl failed for validated invite token")
        }
        return url
    }

    public var deepLink: URL {
        guard let formatted = formatSpitiUrl(link: .capability(link: .groupInvite(token: token))),
              let url = URL(string: formatted) else {
            preconditionFailure("notes_peer::formatSpitiUrl failed for validated invite token")
        }
        return url
    }

    public init?(url: URL) {
        guard case .valid(url: .capability(link: .groupInvite(token: let token))) =
            parseSpitiUrl(raw: url.absoluteString) else {
            return nil
        }
        self.token = token
    }

    public static func extract(from rawText: String) -> URL? {
        extractSpitiCapabilityUrl(rawText: rawText).flatMap(URL.init(string:))
    }
}

public struct DevicePairingLink: Equatable, Hashable, Sendable {
    public let token: String

    public init(token: String) throws {
        guard formatSpitiCapabilityHttpsUrl(link: .devicePairing(token: token)) != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.token = token
    }

    public init(validatedToken token: String) {
        self.token = token
    }

    public var link: URL {
        guard let formatted = formatSpitiCapabilityHttpsUrl(link: .devicePairing(token: token)),
              let url = URL(string: formatted) else {
            preconditionFailure("notes_peer::formatSpitiCapabilityHttpsUrl failed for validated pairing token")
        }
        return url
    }

    public var deepLink: URL {
        guard let formatted = formatSpitiUrl(link: .capability(link: .devicePairing(token: token))),
              let url = URL(string: formatted) else {
            preconditionFailure("notes_peer::formatSpitiUrl failed for validated pairing token")
        }
        return url
    }

    public init?(url: URL) {
        guard case .valid(url: .capability(link: .devicePairing(token: let token))) =
            parseSpitiUrl(raw: url.absoluteString) else {
            return nil
        }
        self.token = token
    }
}

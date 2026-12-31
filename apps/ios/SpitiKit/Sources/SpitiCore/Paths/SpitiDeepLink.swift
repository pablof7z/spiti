import Foundation
import NotesPeer
import SpitiExtensionPoints

/// Canonical workspace host address decoded from a `spiti://<slug>/<logical-path>` deep link.
public enum SpitiWorkspaceAddress: Equatable, Hashable, Sendable {
    case slug(String)
    case defaultLocal

    public static func forWorkspaceName(_ name: String?) -> SpitiWorkspaceAddress {
        guard let name, let slug = workspaceSlugForName(name: name) else {
            return .defaultLocal
        }
        return .slug(slug)
    }

    public var ffiValue: FfiWorkspaceAddress {
        switch self {
        case .slug(let slug):
            return .slug(slug: slug)
        case .defaultLocal:
            return .defaultLocal
        }
    }

    public init(ffi: FfiWorkspaceAddress) {
        switch ffi {
        case .slug(let slug):
            self = .slug(slug)
        case .defaultLocal:
            self = .defaultLocal
        }
    }

    public init?(wireHost: String) {
        guard let ffi = parseWorkspaceAddressWireHost(raw: wireHost) else {
            return nil
        }
        self.init(ffi: ffi)
    }

    public var hostString: String {
        formatWorkspaceAddressWireHost(address: ffiValue)
    }
}

/// Canonical `spiti://<workspace-slug>/<logical-path>[?item=...][&disposition=...]` note link.
/// Delegates all parsing and formatting to the shared `notes-peer` UniFFI codec.
public struct SpitiNoteDeepLink: Equatable, Hashable, Sendable {
    public let workspaceAddress: SpitiWorkspaceAddress
    public let path: String
    public let itemID: String?
    public let disposition: Disposition?

    public init(ffi: FfiSpitiNoteDeepLink) {
        self.workspaceAddress = SpitiWorkspaceAddress(ffi: ffi.workspaceAddress)
        self.path = ffi.path
        self.itemID = ffi.itemId
        self.disposition = ffi.disposition.flatMap(Disposition.init(wireValue:))
    }

    public init?(
        workspaceAddress: SpitiWorkspaceAddress,
        path: String,
        itemID: String? = nil,
        disposition: Disposition? = nil
    ) {
        let normalizedItem = (itemID?.isEmpty == false) ? itemID : nil
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let inner = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let normalizedPath = inner.isEmpty ? "/" : "/\(inner)"
        let record = FfiSpitiNoteDeepLink(
            workspaceAddress: workspaceAddress.ffiValue,
            path: normalizedPath,
            itemId: normalizedItem,
            disposition: disposition?.wireValue
        )
        guard formatSpitiUrl(link: .note(link: record)) != nil else {
            return nil
        }
        self.workspaceAddress = workspaceAddress
        self.path = normalizedPath
        self.itemID = normalizedItem
        self.disposition = disposition
    }

    public init?(
        workspaceName: String?,
        path: String,
        itemID: String? = nil,
        disposition: Disposition? = nil
    ) {
        let address = SpitiWorkspaceAddress.forWorkspaceName(workspaceName)
        self.init(workspaceAddress: address, path: path, itemID: itemID, disposition: disposition)
    }

    public init?(url: URL) {
        guard case .valid(url: .note(link: let parsed)) = parseSpitiUrl(raw: url.absoluteString) else {
            return nil
        }
        self.init(ffi: parsed)
    }

    public func withDisposition(_ disposition: Disposition?) -> SpitiNoteDeepLink {
        SpitiNoteDeepLink(
            workspaceAddress: workspaceAddress,
            path: path,
            itemID: itemID,
            disposition: disposition
        ) ?? self
    }

    public func matches(workspaceAddress target: SpitiWorkspaceAddress) -> Bool {
        workspaceAddress == target
    }

    public func matches(workspaceName: String?) -> Bool {
        workspaceAddress == SpitiWorkspaceAddress.forWorkspaceName(workspaceName)
    }

    public var uri: URL {
        let record = FfiSpitiNoteDeepLink(
            workspaceAddress: workspaceAddress.ffiValue,
            path: path,
            itemId: itemID,
            disposition: disposition?.wireValue
        )
        guard let formatted = formatSpitiUrl(link: .note(link: record)), let url = URL(string: formatted) else {
            preconditionFailure("notes_peer::formatSpitiUrl failed for validated SpitiNoteDeepLink \(path)")
        }
        return url
    }

    /// Canonical `spiti://` URL.
    public var url: URL { uri }

    public static func isSpitiNoteURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        if case .valid(url: .note) = parseSpitiUrl(raw: url.absoluteString) {
            return true
        }
        return false
    }
}

/// Canonical `spiti://folder?path=<abs-path>[&file=<rel-path>][&create=1][&disposition=...]` link.
public struct SpitiFolderDeepLink: Equatable, Hashable, Sendable {
    public let folderPath: String
    public let relativePath: String?
    public let createIfMissing: Bool
    public let disposition: Disposition?

    public init(ffi: FfiSpitiFolderDeepLink) {
        self.folderPath = ffi.folderPath
        self.relativePath = ffi.relativePath
        self.createIfMissing = ffi.createIfMissing
        self.disposition = ffi.disposition.flatMap(Disposition.init(wireValue:))
    }

    public init(
        folderPath: String,
        relativePath: String? = nil,
        createIfMissing: Bool = false,
        disposition: Disposition? = nil
    ) {
        self.folderPath = folderPath
        self.relativePath = (relativePath?.isEmpty == false) ? relativePath : nil
        self.createIfMissing = createIfMissing
        self.disposition = disposition
    }

    public init?(url: URL) {
        guard case .valid(url: .folder(link: let parsed)) = parseSpitiUrl(raw: url.absoluteString) else {
            return nil
        }
        self.init(ffi: parsed)
    }

    public var url: URL? {
        let record = FfiSpitiFolderDeepLink(
            folderPath: folderPath,
            relativePath: relativePath,
            createIfMissing: createIfMissing,
            disposition: disposition?.wireValue
        )
        guard let formatted = formatSpitiUrl(link: .folder(link: record)) else { return nil }
        return URL(string: formatted)
    }

    public static func isSpitiFolderURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        if case .valid(url: .folder) = parseSpitiUrl(raw: url.absoluteString) {
            return true
        }
        return false
    }
}

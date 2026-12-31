import Foundation
import NotesPeer
import SpitiExtensionPoints

/// Canonical workspace host address decoded from a `spiti://<slug>/<logical-path>` deep link.
enum SpitiWorkspaceAddress: Equatable, Hashable, Sendable {
    case slug(String)
    case defaultLocal

    static func forWorkspaceName(_ name: String?) -> SpitiWorkspaceAddress {
        guard let name, let slug = workspaceSlugForName(name: name) else {
            return .defaultLocal
        }
        return .slug(slug)
    }

    var ffiValue: FfiWorkspaceAddress {
        switch self {
        case .slug(let slug):
            return .slug(slug: slug)
        case .defaultLocal:
            return .defaultLocal
        }
    }

    init(ffi: FfiWorkspaceAddress) {
        switch ffi {
        case .slug(let slug):
            self = .slug(slug)
        case .defaultLocal:
            self = .defaultLocal
        }
    }

    init?(wireHost: String) {
        guard let ffi = parseWorkspaceAddressWireHost(raw: wireHost) else {
            return nil
        }
        self.init(ffi: ffi)
    }

    var hostString: String {
        formatWorkspaceAddressWireHost(address: ffiValue)
    }
}

/// Canonical `spiti://<workspace-slug>/<logical-path>[?item=...][&disposition=...]` note link.
/// Delegates all parsing and formatting to the shared `notes-peer` UniFFI codec.
struct SpitiNoteDeepLink: Equatable, Hashable, Sendable {
    let workspaceAddress: SpitiWorkspaceAddress
    let path: String
    let itemID: String?
    let disposition: Disposition?

    init(ffi: FfiSpitiNoteDeepLink) {
        self.workspaceAddress = SpitiWorkspaceAddress(ffi: ffi.workspaceAddress)
        self.path = ffi.path
        self.itemID = ffi.itemId
        self.disposition = ffi.disposition.flatMap(Disposition.init(wireValue:))
    }

    init?(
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

    init?(
        workspaceName: String?,
        path: String,
        itemID: String? = nil,
        disposition: Disposition? = nil
    ) {
        let address = SpitiWorkspaceAddress.forWorkspaceName(workspaceName)
        self.init(workspaceAddress: address, path: path, itemID: itemID, disposition: disposition)
    }

    init?(url: URL) {
        guard case .valid(url: .note(link: let parsed)) = parseSpitiUrl(raw: url.absoluteString) else {
            return nil
        }
        self.init(ffi: parsed)
    }

    func withDisposition(_ disposition: Disposition?) -> SpitiNoteDeepLink {
        SpitiNoteDeepLink(
            workspaceAddress: workspaceAddress,
            path: path,
            itemID: itemID,
            disposition: disposition
        ) ?? self
    }

    func matches(workspaceAddress target: SpitiWorkspaceAddress) -> Bool {
        workspaceAddress == target
    }

    func matches(workspaceName: String?) -> Bool {
        workspaceAddress == SpitiWorkspaceAddress.forWorkspaceName(workspaceName)
    }

    var uri: URL {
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
    var url: URL { uri }

    static func isSpitiNoteURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        if case .valid(url: .note) = parseSpitiUrl(raw: url.absoluteString) {
            return true
        }
        return false
    }
}

/// Canonical `spiti://folder?path=<abs-path>[&file=<rel-path>][&create=1][&disposition=...]` link.
struct SpitiFolderDeepLink: Equatable, Hashable, Sendable {
    let folderPath: String
    let relativePath: String?
    let createIfMissing: Bool
    let disposition: Disposition?

    init(ffi: FfiSpitiFolderDeepLink) {
        self.folderPath = ffi.folderPath
        self.relativePath = ffi.relativePath
        self.createIfMissing = ffi.createIfMissing
        self.disposition = ffi.disposition.flatMap(Disposition.init(wireValue:))
    }

    init(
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

    init?(url: URL) {
        guard case .valid(url: .folder(link: let parsed)) = parseSpitiUrl(raw: url.absoluteString) else {
            return nil
        }
        self.init(ffi: parsed)
    }

    var url: URL? {
        let record = FfiSpitiFolderDeepLink(
            folderPath: folderPath,
            relativePath: relativePath,
            createIfMissing: createIfMissing,
            disposition: disposition?.wireValue
        )
        guard let formatted = formatSpitiUrl(link: .folder(link: record)) else { return nil }
        return URL(string: formatted)
    }

    static func isSpitiFolderURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        if case .valid(url: .folder) = parseSpitiUrl(raw: url.absoluteString) {
            return true
        }
        return false
    }
}

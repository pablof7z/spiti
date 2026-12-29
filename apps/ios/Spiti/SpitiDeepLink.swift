import Foundation
import NotesPeer
import SpitiPluginKit

/// Opaque workspace address decoded from a canonical `spiti://` deep link.
/// Raw group UUID representation stays behind the codec / `GroupRegistry` boundary.
enum SpitiWorkspaceAddress: Equatable, Hashable, Sendable {
    case opaque(String)
    case defaultLocal

    static func forGroupID(_ groupID: UUID) -> SpitiWorkspaceAddress {
        guard let host = workspaceAddressForGroupId(groupId: groupID.uuidString.lowercased()) else {
            preconditionFailure("notes_peer::workspaceAddressForGroupId rejected valid UUID \(groupID.uuidString)")
        }
        return .opaque(host)
    }

    var ffiValue: FfiWorkspaceAddress {
        switch self {
        case .opaque(let host):
            return .opaque(host: host)
        case .defaultLocal:
            return .defaultLocal
        }
    }

    init(ffi: FfiWorkspaceAddress) {
        switch ffi {
        case .opaque(let host):
            self = .opaque(host)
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

    /// Resolves back to a group UUID strictly inside the workspace-owner (`GroupRegistry`) boundary.
    func resolveGroupID() -> UUID? {
        guard case .opaque(let host) = self,
              let raw = groupIdForWorkspaceAddress(host: host) else {
            return nil
        }
        return UUID(uuidString: raw)
    }

    var hostString: String {
        formatWorkspaceAddressWireHost(address: ffiValue)
    }
}

/// Canonical `spiti://<opaque-workspace-host>/<logical-path>[?item=...][&disposition=...]` note link.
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
        groupID: UUID?,
        path: String,
        itemID: String? = nil,
        disposition: Disposition? = nil
    ) {
        let address: SpitiWorkspaceAddress = groupID.map(SpitiWorkspaceAddress.forGroupID) ?? .defaultLocal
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

    func matches(groupID: UUID?) -> Bool {
        let target: SpitiWorkspaceAddress = groupID.map(SpitiWorkspaceAddress.forGroupID) ?? .defaultLocal
        return workspaceAddress == target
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

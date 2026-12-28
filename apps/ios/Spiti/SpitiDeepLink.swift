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

/// Canonical `spiti://<opaque-workspace-host>/<logical-path>[?item=...][&disposition=...][&split-size=...]` note link.
/// Delegates all parsing and formatting to the shared `notes-peer` UniFFI codec.
struct SpitiNoteDeepLink: Equatable, Hashable, Sendable {
    let workspaceAddress: SpitiWorkspaceAddress
    let path: String
    let itemID: String?
    let placement: PanePlacement?

    var disposition: OpenDisposition? { placement?.disposition }
    var splitSize: SplitPaneSize? { placement?.splitSize }

    init(ffi: FfiSpitiNoteDeepLink) {
        let parsedPlacement: PanePlacement?
        if let rawDisp = ffi.disposition, let disp = OpenDisposition(wireValue: rawDisp) {
            parsedPlacement = PanePlacement(
                disposition: disp,
                splitSize: disp.isSplit ? SplitPaneSize.parse(ffi.splitSize) : nil
            )
        } else {
            parsedPlacement = nil
        }
        self.workspaceAddress = SpitiWorkspaceAddress(ffi: ffi.workspaceAddress)
        self.path = ffi.path
        self.itemID = ffi.itemId
        self.placement = parsedPlacement
    }

    init?(
        workspaceAddress: SpitiWorkspaceAddress,
        path: String,
        itemID: String? = nil,
        placement: PanePlacement? = nil
    ) {
        let normalizedItem = (itemID?.isEmpty == false) ? itemID : nil
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPath: String
        let inner = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        normalizedPath = inner.isEmpty ? "/" : "/\(inner)"
        let record = FfiSpitiNoteDeepLink(
            workspaceAddress: workspaceAddress.ffiValue,
            path: normalizedPath,
            itemId: normalizedItem,
            disposition: placement?.disposition.wireValue,
            splitSize: placement?.splitSize?.wireValue
        )
        guard formatSpitiUrl(link: .note(link: record)) != nil else {
            return nil
        }
        self.workspaceAddress = workspaceAddress
        self.path = normalizedPath
        self.itemID = normalizedItem
        self.placement = placement
    }

    init?(
        groupID: UUID?,
        path: String,
        itemID: String? = nil,
        placement: PanePlacement? = nil
    ) {
        let address: SpitiWorkspaceAddress = groupID.map(SpitiWorkspaceAddress.forGroupID) ?? .defaultLocal
        self.init(workspaceAddress: address, path: path, itemID: itemID, placement: placement)
    }

    init?(url: URL) {
        guard case .valid(url: .note(link: let parsed)) = parseSpitiUrl(raw: url.absoluteString) else {
            return nil
        }
        self.init(ffi: parsed)
    }

    func withPlacement(_ placement: PanePlacement?) -> SpitiNoteDeepLink {
        SpitiNoteDeepLink(
            workspaceAddress: workspaceAddress,
            path: path,
            itemID: itemID,
            placement: placement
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
            disposition: placement?.disposition.wireValue,
            splitSize: placement?.splitSize?.wireValue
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

/// Canonical `spiti://folder?path=<abs-path>[&file=<rel-path>][&create=1][&disposition=...][&split-size=...]` link.
struct SpitiFolderDeepLink: Equatable, Hashable, Sendable {
    let folderPath: String
    let relativePath: String?
    let createIfMissing: Bool
    let placement: PanePlacement?

    var disposition: OpenDisposition? { placement?.disposition }
    var splitSize: SplitPaneSize? { placement?.splitSize }

    init(ffi: FfiSpitiFolderDeepLink) {
        let parsedPlacement: PanePlacement?
        if let rawDisp = ffi.disposition, let disp = OpenDisposition(wireValue: rawDisp) {
            parsedPlacement = PanePlacement(
                disposition: disp,
                splitSize: disp.isSplit ? SplitPaneSize.parse(ffi.splitSize) : nil
            )
        } else {
            parsedPlacement = nil
        }
        self.folderPath = ffi.folderPath
        self.relativePath = ffi.relativePath
        self.createIfMissing = ffi.createIfMissing
        self.placement = parsedPlacement
    }

    init(
        folderPath: String,
        relativePath: String? = nil,
        createIfMissing: Bool = false,
        placement: PanePlacement? = nil
    ) {
        self.folderPath = folderPath
        self.relativePath = (relativePath?.isEmpty == false) ? relativePath : nil
        self.createIfMissing = createIfMissing
        self.placement = placement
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
            disposition: placement?.disposition.wireValue,
            splitSize: placement?.splitSize?.wireValue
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

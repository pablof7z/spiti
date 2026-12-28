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
        let trimmed = wireHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if trimmed == SpitiNoteDeepLink.localGroupToken {
            self = .defaultLocal
            return
        }
        guard groupIdForWorkspaceAddress(host: trimmed) != nil else {
            return nil
        }
        self = .opaque(trimmed)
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
        switch self {
        case .opaque(let host): return host
        case .defaultLocal: return "local"
        }
    }
}

/// Canonical `spiti://<opaque-workspace-host>/<logical-path>[?item=...][&disposition=...][&split-size=...]` note link.
/// Delegates all parsing and formatting to the shared `notes-peer` UniFFI codec.
struct SpitiNoteDeepLink: Equatable, Hashable, Sendable {
    static let localGroupToken = "local"

    let workspaceAddress: SpitiWorkspaceAddress
    let path: String
    let itemID: String?
    let placement: PanePlacement?

    var disposition: OpenDisposition? { placement?.disposition }
    var splitSize: SplitPaneSize? { placement?.splitSize }

    init?(
        workspaceAddress: SpitiWorkspaceAddress,
        path: String,
        itemID: String? = nil,
        placement: PanePlacement? = nil
    ) {
        let normalizedItem = (itemID?.isEmpty == false) ? itemID : nil
        let record = FfiSpitiNoteDeepLink(
            workspaceAddress: workspaceAddress.ffiValue,
            path: path,
            itemId: normalizedItem,
            disposition: placement?.disposition.wireValue,
            splitSize: placement?.splitSize?.wireValue
        )
        guard let formatted = formatSpitiNoteUrl(link: record),
              let parsed = parseSpitiNoteUrl(raw: formatted) else {
            return nil
        }
        self.workspaceAddress = SpitiWorkspaceAddress(ffi: parsed.workspaceAddress)
        self.path = parsed.path
        self.itemID = parsed.itemId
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
        guard let parsed = parseSpitiNoteUrl(raw: url.absoluteString) else {
            return nil
        }
        let parsedPlacement: PanePlacement?
        if let rawDisp = parsed.disposition, let disp = OpenDisposition(wireValue: rawDisp) {
            parsedPlacement = PanePlacement(
                disposition: disp,
                splitSize: disp.isSplit ? SplitPaneSize.parse(parsed.splitSize) : nil
            )
        } else {
            parsedPlacement = nil
        }
        self.workspaceAddress = SpitiWorkspaceAddress(ffi: parsed.workspaceAddress)
        self.path = parsed.path
        self.itemID = parsed.itemId
        self.placement = parsedPlacement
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
        guard let formatted = formatSpitiNoteUrl(link: record), let url = URL(string: formatted) else {
            preconditionFailure("notes_peer::formatSpitiNoteUrl failed for validated SpitiNoteDeepLink \(path)")
        }
        return url
    }

    /// Canonical `spiti://` URL.
    var url: URL { uri }

    static func isSpitiNoteURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        return parseSpitiNoteUrl(raw: url.absoluteString) != nil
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
        guard let parsed = parseSpitiFolderUrl(raw: url.absoluteString) else {
            return nil
        }
        let parsedPlacement: PanePlacement?
        if let rawDisp = parsed.disposition, let disp = OpenDisposition(wireValue: rawDisp) {
            parsedPlacement = PanePlacement(
                disposition: disp,
                splitSize: disp.isSplit ? SplitPaneSize.parse(parsed.splitSize) : nil
            )
        } else {
            parsedPlacement = nil
        }
        self.folderPath = parsed.folderPath
        self.relativePath = parsed.relativePath
        self.createIfMissing = parsed.createIfMissing
        self.placement = parsedPlacement
    }

    var url: URL? {
        let record = FfiSpitiFolderDeepLink(
            folderPath: folderPath,
            relativePath: relativePath,
            createIfMissing: createIfMissing,
            disposition: placement?.disposition.wireValue,
            splitSize: placement?.splitSize?.wireValue
        )
        guard let formatted = formatSpitiFolderUrl(link: record) else { return nil }
        return URL(string: formatted)
    }

    static func isSpitiFolderURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        return parseSpitiFolderUrl(raw: url.absoluteString) != nil
    }
}

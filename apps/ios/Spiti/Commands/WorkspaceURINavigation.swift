import Foundation
import NotesPeer
import SpitiExtensionPoints
import SpitiCore

/// URLs owned by the workspace lifecycle, independent of the way they were invoked.
enum WorkspaceOwnedURI: Equatable, Hashable, Sendable {
    case folder(SpitiFolderDeepLink)
    case note(SpitiNoteDeepLink)
    case groupInvite(NotesInvite)
    case devicePairing(DevicePairingLink)

    init?(url: URL) {
        guard case .valid(url: let parsed) = parseSpitiUrl(raw: url.absoluteString) else {
            return nil
        }
        switch parsed {
        case .folder(link: let folder):
            self = .folder(SpitiFolderDeepLink(ffi: folder))
        case .note(link: let note):
            self = .note(SpitiNoteDeepLink(ffi: note))
        case .capability(link: .groupInvite(token: let token)):
            self = .groupInvite(NotesInvite(validatedToken: token))
        case .capability(link: .devicePairing(token: let token)):
            self = .devicePairing(DevicePairingLink(validatedToken: token))
        }
    }
}

struct WorkspaceURIAddress {
    enum Destination {
        case workspace(WorkspaceOwnedURI)
        case url(OpenableWorkspaceAddress)
        case logicalPath
    }

    let rawValue: String
    let destination: Destination

    init(_ rawValue: String) {
        self.rawValue = rawValue
        if let uri = URL(string: rawValue).flatMap(WorkspaceOwnedURI.init(url:)) {
            destination = .workspace(uri)
        } else if WorkspacePath.isBlankBrowserURLString(rawValue) {
            destination = .url(.web(.blank))
        } else if let bare = OpenableWorkspaceAddress.bareWebAddress(from: rawValue),
                  OpenableWorkspaceAddress.isLocalWebHost(bare.url.host?.lowercased() ?? "") || rawValue.contains(":") {
            destination = .url(.web(bare))
        } else if let url = OpenableWorkspaceAddress.parse(rawValue) {
            destination = .url(url)
        } else if !rawValue.hasPrefix("/"),
                  !rawValue.lowercased().hasSuffix(".md"),
                  let bare = OpenableWorkspaceAddress.bareWebAddress(from: rawValue) {
            destination = .url(.web(bare))
        } else {
            destination = .logicalPath
        }
    }
}

/// Workspace-aware `.uri` argument relocation and missing-path pruning helpers used by `KeymapStore`.
enum WorkspaceURINavigation {
    /// Rewrites a `.uri` command argument when `relocation` renames or moves a note/folder in `workspaceAddress`.
    /// - Bare local logical paths (e.g. `/projects/foo`) are relocated directly.
    /// - Same-workspace `spiti://` note deep links are relocated and reformatted preserving placement & itemID.
    /// - Other-workspace `spiti://` links, folder links, and external URLs are returned unchanged.
    static func relocateCommandURIArgument(
        _ argument: CommandValue,
        workspaceAddress: SpitiWorkspaceAddress,
        relocation: CanonicalLogicalPath.Relocation
    ) -> CommandValue {
        guard let raw = argument.nonEmptyTrimmedString else { return argument }
        let address = WorkspaceURIAddress(raw)
        switch address.destination {
        case .logicalPath:
            guard let current = CanonicalLogicalPath(absoluteReference: raw) else { return argument }
            let mapped = relocation.resolve(current)
            return mapped == current ? argument : .string(mapped.authoredPath)
        case .workspace(.note(let link)):
            guard link.workspaceAddress == workspaceAddress else { return argument }
            let current = CanonicalLogicalPath(link.path)
            let mapped = relocation.resolve(current)
            guard mapped != current else { return argument }
            guard let updated = SpitiNoteDeepLink(
                workspaceAddress: link.workspaceAddress,
                path: mapped.authoredPath,
                itemID: link.itemID,
                disposition: link.disposition
            ) else { return argument }
            return .string(updated.uri.absoluteString)
        case .workspace(.folder), .workspace(.groupInvite), .workspace(.devicePairing), .url:
            return argument
        }
    }

    /// Returns `true` iff `argument` references a path in `workspaceAddress` that is not in `existingPaths`.
    /// Other-workspace `spiti://` links, folder links, and external URLs always return `false`.
    static func isMissingWorkspaceURIArgument(
        _ argument: CommandValue,
        workspaceAddress: SpitiWorkspaceAddress,
        existingPaths: Set<CanonicalLogicalPath>
    ) -> Bool {
        guard let raw = argument.nonEmptyTrimmedString else { return false }
        let address = WorkspaceURIAddress(raw)
        switch address.destination {
        case .logicalPath:
            guard let current = CanonicalLogicalPath(absoluteReference: raw) else { return false }
            return !existingPaths.contains(current)
        case .workspace(.note(let link)):
            guard link.workspaceAddress == workspaceAddress else { return false }
            let current = CanonicalLogicalPath(link.path)
            return !existingPaths.contains(current)
        case .workspace(.folder), .workspace(.groupInvite), .workspace(.devicePairing), .url:
            return false
        }
    }
}

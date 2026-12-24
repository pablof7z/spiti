import Foundation

/// URLs owned by the workspace lifecycle, independent of the way they were invoked.
enum WorkspaceOwnedURI {
    case folder(SpitiFolderDeepLink)
    case note(SpitiNoteDeepLink)
    case invitation(URL)

    init?(url: URL) {
        if let folder = SpitiFolderDeepLink(url: url) {
            self = .folder(folder)
        } else if let note = SpitiNoteDeepLink(url: url) {
            self = .note(note)
        } else if NotesInvite(url: url) != nil || DevicePairingLink(url: url) != nil {
            self = .invitation(url)
        } else {
            return nil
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
        } else if let url = OpenableWorkspaceAddress.parse(rawValue) {
            destination = .url(url)
        } else {
            destination = .logicalPath
        }
    }
}

extension WorkspaceNavigator {
    enum OwnedURIDestination {
        case existingNote(SpitiNoteDeepLink)
        case workspace(WorkspaceOwnedURI)
        case unavailable(String)
    }

    static func ownedURIDestination(
        _ route: WorkspaceOwnedURI,
        groupID: UUID?, groupName: String?,
        disposition: OpenDisposition?,
        allowsWorkspaceChange: Bool
    ) -> OwnedURIDestination {
        if case .note(let link) = route {
            let effective = disposition ?? link.disposition
            #if !targetEnvironment(macCatalyst)
            if let effective, effective != .currentPane {
                return .unavailable("This device opens links in the current workspace.")
            }
            #endif
            if (link.groupID != nil || link.groupName != nil || groupID == nil),
               link.matches(groupID: groupID, groupName: groupName, matchesLocalWhenUnspecified: true),
               effective != .newWindow && effective != .externalApp {
                return .existingNote(link.withDisposition(effective))
            }
        }
        guard allowsWorkspaceChange else {
            return .unavailable("This link changes workspace or window and must be opened on its own.")
        }
        #if !targetEnvironment(macCatalyst)
        if case .folder = route {
            return .unavailable("Opening a local folder is available on Mac.")
        }
        #endif
        return .workspace(route)
    }

    static func openSystemTarget(
        _ target: ResolvedWorkspaceURL,
        disposition: OpenDisposition? = nil,
        hasPaneOptions: Bool = false,
        using open: (URL) async -> Bool
    ) async -> CommandDispatchResult {
        guard !hasPaneOptions, disposition == nil || disposition == .externalApp else {
            return .unavailable(reason: "This link opens in an external app and cannot be placed in a pane.")
        }
        if let scheme = target.url.scheme, OpenableWorkspaceAddress.isRegisteredAppScheme(scheme) {
            return .failed(reason: "Unsupported \(scheme):// URI: \(target.url.absoluteString)")
        }
        guard await open(target.url) else {
            return .failed(reason: "No handler available for URI: \(target.url.absoluteString)")
        }
        return OpenURIArguments.opened(uri: .string(target.url.absoluteString))
    }

    #if targetEnvironment(macCatalyst)
    static func openURIFromMacApp(
        _ address: WorkspaceURIAddress,
        disposition: OpenDisposition?,
        hasWindow: Bool,
        windowlessPluginHost: () async -> SpitiPluginHost?,
        openOwnedURI: (WorkspaceOwnedURI) async -> CommandDispatchResult,
        openSystemURL: (URL) async -> Bool,
        openInWorkspace: (WorkspaceURIAddress) async -> CommandDispatchResult
    ) async -> CommandDispatchResult {
        switch address.destination {
        case .workspace(let route):
            return OpenURIArguments.workspaceResult(uri: address.rawValue, outcome: await openOwnedURI(route))
        case .url(let addressType):
            // A windowless external link can use the system without creating a workspace window.
            // A plugin pane is always resolved in the host of the receiving window.
            if !hasWindow, case .external = addressType {
                guard let resolved = resolveURIURL(address, pluginHost: await windowlessPluginHost()) else {
                    return .failed(reason: "Invalid URI: \(address.rawValue)")
                }
                if resolved.destination == .system {
                    return await WorkspaceNavigator.openSystemTarget(resolved, disposition: disposition, using: openSystemURL)
                }
            }
            return await openInWorkspace(address)
        case .logicalPath:
            return .failed(reason: "Invalid URI: \(address.rawValue)")
        }
    }
    #endif
}

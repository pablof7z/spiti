import Foundation
import SpitiExtensionPoints
import SpitiCore

extension WorkspaceURIAddress {
    @MainActor var defaultExternalDisposition: DispositionKind? {
        if case .url(.web) = destination { return WorkspaceNavigator.browserDefaultDisposition }
        return nil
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
        currentWorkspaceAddress: SpitiWorkspaceAddress,
        disposition: Disposition?,
        allowsWorkspaceChange: Bool
    ) -> OwnedURIDestination {
        if case .note(let link) = route {
            let effective = disposition ?? link.disposition ?? .currentPane
            #if !targetEnvironment(macCatalyst)
            if effective != .currentPane {
                return .unavailable("This device opens links in the current workspace.")
            }
            #endif
            if link.workspaceAddress == currentWorkspaceAddress,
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

    enum SystemURIOpenOutcome {
        case opened(URL)
        case unavailable(String)
        case failed(String)
    }

    static func canOpenInSystem(_ target: ResolvedWorkspaceURL) -> Bool {
        guard target.destination == .system, !target.hasExplicitSystemHandler,
              let scheme = target.url.scheme else {
            return true
        }
        return !OpenableWorkspaceAddress.isRegisteredAppScheme(scheme)
            || WorkspaceOwnedURI(url: target.url) != nil
    }

    static func openSystemTarget(
        _ target: ResolvedWorkspaceURL,
        disposition: Disposition? = nil,
        hasPaneOptions: Bool = false,
        using open: (URL) async -> Bool
    ) async -> SystemURIOpenOutcome {
        guard !hasPaneOptions,
              disposition == nil || disposition == .externalApp || disposition == .currentPane else {
            return .unavailable("This link opens in an external app and cannot be placed in a pane.")
        }
        guard canOpenInSystem(target) else {
            return .failed("Unsupported URI: \(target.url.absoluteString)")
        }
        guard await open(target.url) else {
            return .failed("No handler available for URI: \(target.url.absoluteString)")
        }
        return .opened(target.url)
    }

    #if targetEnvironment(macCatalyst)
    enum MacAppURIDestination {
        case owned(WorkspaceOwnedURI)
        case system(ResolvedWorkspaceURL)
        case workspace
        case invalid
    }

    static func macAppURIDestination(
        _ address: WorkspaceURIAddress,
        hasWindow: Bool,
        windowlessPluginHost: () async -> SpitiExtensionHost?
    ) async -> MacAppURIDestination {
        switch address.destination {
        case .workspace(let route):
            return .owned(route)
        case .url(let addressType):
            if !hasWindow, case .external = addressType {
                guard let resolved = resolveURIURL(address, pluginHost: await windowlessPluginHost()) else {
                    return .invalid
                }
                if resolved.destination == .system { return .system(resolved) }
            }
            return .workspace
        case .logicalPath:
            return .invalid
        }
    }
    #endif
}

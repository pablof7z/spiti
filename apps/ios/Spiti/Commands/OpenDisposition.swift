import Foundation
import SpitiExtensionPoints

/// Shared pure presentation metadata for a `DispositionKind` / `Disposition`.
/// Single source of truth for hover previews, Launcher/switcher feedforward, and context menus.
struct OpenDispositionPresentation: Equatable, Hashable, Sendable {
    let actionTitle: String
    let feedforwardSuffix: String?
    let systemImage: String
}

extension DispositionKind {
    func shortLabel(capabilities: OpenTargetCapabilities? = nil) -> String {
        defaultShortLabel(supportsExternal: capabilities?.supports(.externalApp) == true)
    }

    func presentation(
        surface: NavigationSurface,
        capabilities: OpenTargetCapabilities? = nil
    ) -> OpenDispositionPresentation {
        if self == .currentPane {
            if capabilities?.supports(.externalApp) == true, surface != .webPane {
                return OpenDispositionPresentation(
                    actionTitle: "Open in App",
                    feedforwardSuffix: "in App",
                    systemImage: "macwindow"
                )
            }
            return OpenDispositionPresentation(
                actionTitle: "Open",
                feedforwardSuffix: nil,
                systemImage: defaultSystemImage
            )
        }
        let targetLabel = self == .externalApp ? "Browser" : defaultShortLabel()
        return OpenDispositionPresentation(
            actionTitle: "Open in \(targetLabel)",
            feedforwardSuffix: "in \(targetLabel)",
            systemImage: defaultSystemImage
        )
    }
}

extension Disposition {
    init(splitDirection: SplitDirection, size: SplitPaneSize? = nil) {
        self = .split(splitDirection, size)
    }

    func shortLabel(capabilities: OpenTargetCapabilities? = nil) -> String {
        defaultShortLabel(supportsExternal: capabilities?.supports(.externalApp) == true)
    }

    func presentation(
        surface: NavigationSurface,
        capabilities: OpenTargetCapabilities? = nil
    ) -> OpenDispositionPresentation {
        kind.presentation(surface: surface, capabilities: capabilities)
    }
}

extension SplitAxis {
    var splitSizeTitle: String {
        self == .vertical ? "Split Width" : "Split Height"
    }

    var splitSizeSubtitle: String {
        self == .vertical ? "New pane width" : "New pane height"
    }
}

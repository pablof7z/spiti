import Foundation
import SpitiPluginKit

/// Shared pure presentation metadata for an `OpenDisposition`.
/// Single source of truth for hover previews, Launcher/switcher feedforward, and context menus.
struct OpenDispositionPresentation: Equatable, Hashable, Sendable {
    let actionTitle: String
    let feedforwardSuffix: String?
    let systemImage: String
}

extension OpenDisposition {
    var splitDirection: SplitDirection? {
        switch self {
        case .splitRight: return .right
        case .splitLeft: return .left
        case .splitDown: return .down
        case .splitUp: return .up
        default: return nil
        }
    }

    init(splitDirection: SplitDirection) {
        switch splitDirection {
        case .right: self = .splitRight
        case .left: self = .splitLeft
        case .down: self = .splitDown
        case .up: self = .splitUp
        }
    }

    func shortLabel(capabilities: OpenTargetCapabilities? = nil, splitSize: SplitPaneSize? = nil) -> String {
        let base = defaultShortLabel(supportsExternal: capabilities?.supports(.externalApp) == true)
        if isSplit, let splitSize {
            return "\(base) · \(splitSize.shortLabel)"
        }
        return base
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
        let targetName = self == .externalApp ? "Browser" : defaultShortLabel()
        return OpenDispositionPresentation(
            actionTitle: "Open in \(targetName)",
            feedforwardSuffix: "in \(targetName)",
            systemImage: defaultSystemImage
        )
    }
}

extension PanePlacement {
    var splitDirection: SplitDirection? {
        disposition.splitDirection
    }

    func shortLabel(capabilities: OpenTargetCapabilities? = nil) -> String {
        disposition.shortLabel(capabilities: capabilities, splitSize: splitSize)
    }

    func presentation(
        surface: NavigationSurface,
        capabilities: OpenTargetCapabilities? = nil
    ) -> OpenDispositionPresentation {
        disposition.presentation(surface: surface, capabilities: capabilities)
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

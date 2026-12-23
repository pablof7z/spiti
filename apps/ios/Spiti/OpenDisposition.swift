import Foundation

/// Shared pure presentation metadata for an `OpenDisposition`.
/// Single source of truth for hover previews, Launcher/switcher feedforward, and context menus.
struct OpenDispositionPresentation: Equatable, Hashable, Sendable {
    let actionTitle: String
    let feedforwardSuffix: String?
    let systemImage: String
}

/// Canonical disposition for opening any navigation target across Spiti+.
/// On iOS/iPadOS, callers degrade to native navigation (no splits, tabs, or modifiers).
enum OpenDisposition: Equatable, Hashable, Sendable {
    case currentPane
    case split(SplitDirection)
    case newTab
    case backgroundTab
    case newWindow
    case externalApp

    init?(wireValue raw: String?) {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "current", "current-pane":
            self = .currentPane
        case "new-tab", "tab":
            self = .newTab
        case "background-tab", "background":
            self = .backgroundTab
        case "new-window", "window":
            self = .newWindow
        case "split", "split-right", "right":
            self = .split(.right)
        case "split-left":
            self = .split(.left)
        case "split-down", "split-below", "below", "down":
            self = .split(.down)
        case "split-up":
            self = .split(.up)
        default:
            return nil
        }
    }

    var wireValue: String? {
        switch self {
        case .currentPane:
            return "current"
        case .newTab:
            return "new-tab"
        case .backgroundTab:
            return "background-tab"
        case .newWindow:
            return "new-window"
        case .split(.right):
            return "split-right"
        case .split(.left):
            return "split-left"
        case .split(.down):
            return "split-down"
        case .split(.up):
            return "split-up"
        case .externalApp:
            return nil
        }
    }

    func presentation(surface: NavigationSurface, support: DispositionSupport) -> OpenDispositionPresentation {
        switch self {
        case .currentPane:
            if case .navigable(_, let supported) = support,
               supported.contains(.externalApp),
               surface != .webPane {
                return OpenDispositionPresentation(
                    actionTitle: "Open in App",
                    feedforwardSuffix: "in App",
                    systemImage: "macwindow"
                )
            }
            return OpenDispositionPresentation(
                actionTitle: "Open",
                feedforwardSuffix: nil,
                systemImage: "arrow.right.circle"
            )
        case .split(.right):
            return OpenDispositionPresentation(
                actionTitle: "Open in Split Right",
                feedforwardSuffix: "in Split Right",
                systemImage: "rectangle.split.2x1"
            )
        case .split(.left):
            return OpenDispositionPresentation(
                actionTitle: "Open in Split Left",
                feedforwardSuffix: "in Split Left",
                systemImage: "rectangle.split.2x1"
            )
        case .split(.down):
            return OpenDispositionPresentation(
                actionTitle: "Open in Split Below",
                feedforwardSuffix: "in Split Below",
                systemImage: "rectangle.split.1x2"
            )
        case .split(.up):
            return OpenDispositionPresentation(
                actionTitle: "Open in Split Above",
                feedforwardSuffix: "in Split Above",
                systemImage: "rectangle.split.1x2"
            )
        case .newTab:
            return OpenDispositionPresentation(
                actionTitle: "Open in New Tab",
                feedforwardSuffix: "in New Tab",
                systemImage: "plus.rectangle.on.rectangle"
            )
        case .backgroundTab:
            return OpenDispositionPresentation(
                actionTitle: "Open in Background Tab",
                feedforwardSuffix: "in Background Tab",
                systemImage: "rectangle.stack.badge.plus"
            )
        case .newWindow:
            return OpenDispositionPresentation(
                actionTitle: "Open in New Window",
                feedforwardSuffix: "in New Window",
                systemImage: "macwindow.badge.plus"
            )
        case .externalApp:
            return OpenDispositionPresentation(
                actionTitle: "Open in Browser",
                feedforwardSuffix: "in Browser",
                systemImage: "safari"
            )
        }
    }
}

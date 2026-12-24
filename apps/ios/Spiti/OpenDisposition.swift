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

    private static let wireOptions: [(value: OpenDisposition, name: String, aliases: [String])] = [
        (.currentPane, "current", ["current-pane"]),
        (.split(.right), "split-right", ["split", "right"]),
        (.split(.left), "split-left", []),
        (.split(.down), "split-down", ["split-below", "below", "down"]),
        (.split(.up), "split-up", []),
        (.newTab, "new-tab", ["tab"]),
        (.backgroundTab, "background-tab", ["background"]),
        (.newWindow, "new-window", ["window"]),
    ]

    static var wireDispositions: [OpenDisposition] { wireOptions.map(\.value) }

    init?(wireValue raw: String?) {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let option = Self.wireOptions.first(where: { $0.name == normalized || $0.aliases.contains(normalized) }) else { return nil }
        self = option.value
    }

    var wireValue: String? {
        Self.wireOptions.first { $0.value == self }?.name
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

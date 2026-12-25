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

    private static let catalog: [(value: OpenDisposition, id: String, aliases: [String], isWire: Bool)] = [
        (.currentPane, "current", ["current-pane"], true),
        (.newTab, "new-tab", ["tab"], true),
        (.backgroundTab, "background-tab", ["background"], true),
        (.split(.right), "split-right", ["split", "right"], true),
        (.split(.left), "split-left", [], true),
        (.split(.down), "split-down", ["split-below", "below", "down"], true),
        (.split(.up), "split-up", [], true),
        (.newWindow, "new-window", ["window"], true),
        (.externalApp, "external", [], false),
    ]

    static var wireDispositions: [OpenDisposition] {
        catalog.filter(\.isWire).map(\.value)
    }

    /// Single authoritative display order for the flat Target picker across the Omnibar.
    static var pickerOrder: [OpenDisposition] {
        catalog.map(\.value)
    }

    var stableID: String {
        Self.catalog.first { $0.value == self }?.id ?? "current"
    }

    init?(wireValue raw: String?) {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let option = Self.catalog.first(where: { $0.isWire && ($0.id == normalized || $0.aliases.contains(normalized)) }) else { return nil }
        self = option.value
    }

    var wireValue: String? {
        Self.catalog.first { $0.isWire && $0.value == self }?.id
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

import Foundation

/// Explicit size for a newly created split pane along the split's axis
/// (width for left/right splits, height for up/down splits).
enum SplitPaneSize: Equatable, Hashable, Codable, Sendable {
    case fraction(Double)
    case pixels(Double)

    static let presets: [(label: String, size: SplitPaneSize)] = [
        ("Compact (25%)", .fraction(0.25)),
        ("Third (33%)", .fraction(1.0 / 3.0)),
        ("Half (50%)", .fraction(0.5)),
        ("Two-Thirds (67%)", .fraction(2.0 / 3.0)),
        ("Wide (75%)", .fraction(0.75)),
    ]

    static func parse(_ raw: String?) -> SplitPaneSize? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasSuffix("%") {
            guard let number = Double(trimmed.dropLast()), number > 0, number < 100, number.isFinite else {
                return nil
            }
            return .fraction(number / 100.0)
        }
        let isExplicitPixels = trimmed.hasSuffix("px")
        let cleaned = isExplicitPixels ? String(trimmed.dropLast(2)) : trimmed
        guard let number = Double(cleaned), number > 0, number.isFinite else {
            return nil
        }
        if !isExplicitPixels && number < 1.0 {
            return .fraction(number)
        }
        return .pixels(number)
    }

    var shortLabel: String {
        switch self {
        case .fraction(let value):
            return "\(Int((value * 100).rounded()))%"
        case .pixels(let px):
            return "\(Int(px.rounded()))px"
        }
    }

    var wireValue: String {
        switch self {
        case .fraction(let value):
            let pct = value * 100
            if abs(pct.rounded() - pct) < 0.01 {
                return "\(Int(pct.rounded()))%"
            }
            return String(format: "%.4g", value)
        case .pixels(let px):
            return "\(Int(px.rounded()))px"
        }
    }
}

/// Shared pure presentation metadata for an `OpenDisposition`.
/// Single source of truth for hover previews, Launcher/switcher feedforward, and context menus.
struct OpenDispositionPresentation: Equatable, Hashable, Sendable {
    let actionTitle: String
    let feedforwardSuffix: String?
    let systemImage: String
}

/// Canonical disposition for opening any navigation target across Spiti+.
/// On iOS/iPadOS, callers degrade to native navigation (no splits, tabs, or modifiers).
enum OpenDisposition: Equatable, Hashable, Codable, Sendable {
    case currentPane
    case split(SplitDirection, size: SplitPaneSize? = nil)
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

    /// Strips any optional split size so capability membership checks stay dimension-agnostic.
    var baseDisposition: OpenDisposition {
        switch self {
        case .split(let direction, _): return .split(direction)
        default: return self
        }
    }

    var splitDirection: SplitDirection? {
        if case .split(let direction, _) = self { return direction }
        return nil
    }

    var splitSize: SplitPaneSize? {
        if case .split(_, let size) = self { return size }
        return nil
    }

    func withSplitSize(_ size: SplitPaneSize?) -> OpenDisposition {
        guard case .split(let direction, _) = self else { return self }
        return .split(direction, size: size)
    }

    var stableID: String {
        let base = baseDisposition
        return Self.catalog.first { $0.value == base }?.id ?? "current"
    }

    private enum CodingKeys: String, CodingKey {
        case base
        case size
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self) {
            if let parsed = Self(wireValue: raw) {
                self = parsed
                return
            }
            if let exact = Self.catalog.first(where: { $0.id == raw })?.value {
                self = exact
                return
            }
            throw DecodingError.dataCorruptedError(in: single, debugDescription: "Unknown OpenDisposition '\(raw)'")
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let baseID = try container.decode(String.self, forKey: .base)
        guard let option = Self.catalog.first(where: { $0.id == baseID }) else {
            throw DecodingError.dataCorruptedError(
                forKey: .base, in: container, debugDescription: "Unknown OpenDisposition base '\(baseID)'"
            )
        }
        let size = try container.decodeIfPresent(SplitPaneSize.self, forKey: .size)
        if case .split(let direction, _) = option.value {
            self = .split(direction, size: size)
        } else {
            self = option.value
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(stableID, forKey: .base)
        if let size = splitSize {
            try container.encode(size, forKey: .size)
        }
    }

    func shortLabel(support: DispositionSupport) -> String {
        switch self {
        case .currentPane:
            if case .navigable(_, let supported) = support, supported.contains(.externalApp) {
                return "In App"
            }
            return "Current Pane"
        case .newTab: return "New Tab"
        case .backgroundTab: return "Background Tab"
        case .split(.right, let size):
            return size.map { "Split Right · \($0.shortLabel)" } ?? "Split Right"
        case .split(.left, let size):
            return size.map { "Split Left · \($0.shortLabel)" } ?? "Split Left"
        case .split(.down, let size):
            return size.map { "Split Below · \($0.shortLabel)" } ?? "Split Below"
        case .split(.up, let size):
            return size.map { "Split Above · \($0.shortLabel)" } ?? "Split Above"
        case .newWindow: return "New Window"
        case .externalApp: return "External Browser"
        }
    }

    init?(wireValue raw: String?) {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else { return nil }
        let parts = normalized.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let baseToken = String(parts[0])
        guard let option = Self.catalog.first(where: { $0.isWire && ($0.id == baseToken || $0.aliases.contains(baseToken)) }) else {
            return nil
        }
        if parts.count == 2 {
            guard case .split(let direction, _) = option.value,
                  let parsedSize = SplitPaneSize.parse(String(parts[1])) else {
                return nil
            }
            self = .split(direction, size: parsedSize)
            return
        }
        self = option.value
    }

    var wireValue: String? {
        let base = baseDisposition
        guard let id = Self.catalog.first(where: { $0.isWire && $0.value == base })?.id else { return nil }
        if case .split(_, let size?) = self {
            return "\(id):\(size.wireValue)"
        }
        return id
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
        case .split(.right, _):
            return OpenDispositionPresentation(
                actionTitle: "Open in Split Right",
                feedforwardSuffix: "in Split Right",
                systemImage: "rectangle.split.2x1"
            )
        case .split(.left, _):
            return OpenDispositionPresentation(
                actionTitle: "Open in Split Left",
                feedforwardSuffix: "in Split Left",
                systemImage: "rectangle.split.2x1"
            )
        case .split(.down, _):
            return OpenDispositionPresentation(
                actionTitle: "Open in Split Below",
                feedforwardSuffix: "in Split Below",
                systemImage: "rectangle.split.1x2"
            )
        case .split(.up, _):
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

extension DispositionSupport {
    func supports(_ disposition: OpenDisposition) -> Bool {
        guard case .navigable(_, let supported) = self else { return false }
        return supported.contains(disposition.baseDisposition)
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

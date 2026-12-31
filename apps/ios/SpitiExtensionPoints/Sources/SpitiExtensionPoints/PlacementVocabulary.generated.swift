// GENERATED FILE — DO NOT EDIT.
// Source: schema/placement_vocabulary.json
// Generator: tools/gen_placement_vocabulary.py

import Foundation

/// Canonical wire parameter IDs for pane placement across Spiti+.
public enum CommandParameterID {
    public static let disposition = "disposition"
}

public enum SplitAxis: String, Codable, Equatable, Hashable, Sendable {
    /// Side-by-side panes separated by a vertical divider.
    case vertical
    /// Stacked top-and-bottom panes separated by a horizontal divider.
    case horizontal
}

public enum SplitDirection: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case right
    case left
    case down
    case up

    public var splitAxis: SplitAxis {
        switch self {
        case .right: return .vertical
        case .left: return .vertical
        case .down: return .horizontal
        case .up: return .horizontal
        }
    }

    public var dispositionKind: DispositionKind {
        switch self {
        case .right: return .splitRight
        case .left: return .splitLeft
        case .down: return .splitDown
        case .up: return .splitUp
        }
    }
}

/// Finite kebab-case disposition kind for capabilities, modifier maps, and pickers.
public enum DispositionKind: String, CaseIterable, Equatable, Hashable, Codable, Identifiable, Sendable {
    case currentPane = "current"
    case newTab = "new-tab"
    case backgroundTab = "background-tab"
    case splitRight = "split-right"
    case splitLeft = "split-left"
    case splitDown = "split-down"
    case splitUp = "split-up"
    case newWindow = "new-window"
    case externalApp = "external"

    public var id: String { rawValue }

    /// Canonical wire string (identical to `rawValue`).
    public var wireValue: String { rawValue }

    /// Disposition kinds accepted on wire/CLI/URL surfaces.
    public static let wireKinds: [DispositionKind] = [.currentPane, .newTab, .backgroundTab, .splitRight, .splitLeft, .splitDown, .splitUp, .newWindow]

    /// Canonical display order for target pickers.
    public static let pickerOrder: [DispositionKind] = allCases

    public var splitDirection: SplitDirection? {
        switch self {
        case .splitRight: return .right
        case .splitLeft: return .left
        case .splitDown: return .down
        case .splitUp: return .up
        default: return nil
        }
    }

    public var defaultDisposition: Disposition {
        switch self {
        case .currentPane: return .currentPane
        case .newTab: return .newTab
        case .backgroundTab: return .backgroundTab
        case .splitRight: return .split(.right, nil)
        case .splitLeft: return .split(.left, nil)
        case .splitDown: return .split(.down, nil)
        case .splitUp: return .split(.up, nil)
        case .newWindow: return .newWindow
        case .externalApp: return .externalApp
        }
    }

    /// Strict canonical kebab-case parser.
    public init?(wireValue raw: String?) {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let parsed = DispositionKind(rawValue: trimmed) else {
            return nil
        }
        self = parsed
    }
}

/// Explicit size for a newly created split pane along the split's axis
/// (width for left/right splits, height for up/down splits).
public enum SplitPaneSize: Equatable, Hashable, Codable, Sendable {
    case fraction(Double)
    case pixels(Double)

    public static let presets: [(label: String, size: SplitPaneSize)] = [
        ("Compact (25%)", .fraction(0.25)),
        ("Third (33%)", .fraction(0.3333333333333333)),
        ("Half (50%)", .fraction(0.5)),
        ("Two-Thirds (67%)", .fraction(0.6666666666666666)),
        ("Wide (75%)", .fraction(0.75)),
    ]

    public static func parse(_ raw: String?) -> SplitPaneSize? {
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

    public var shortLabel: String {
        switch self {
        case .fraction(let value):
            return "\(Int((value * 100).rounded()))%"
        case .pixels(let px):
            return "\(Int(px.rounded()))px"
        }
    }

    public var wireValue: String {
        switch self {
        case .fraction(let value):
            let pct = value * 100
            let rounded = pct.rounded()
            if rounded >= 1, rounded <= 99, abs(rounded - pct) < 0.01 {
                return "\(Int(rounded))%"
            }
            return String(value)
        case .pixels(let px):
            let rounded = px.rounded()
            if px >= 1, rounded <= 1e15, abs(rounded - px) < 0.01 {
                return "\(Int(rounded))px"
            }
            return "\(px)px"
        }
    }
}

/// Tagged-union open disposition where only split variants carry an optional `SplitPaneSize`.
/// Serializes as a single wire token (`current`, `new-tab`, `split-right`, `split-right:33%`, `split-right:360px`).
public enum Disposition: Equatable, Hashable, Sendable {
    case currentPane
    case newTab
    case backgroundTab
    case newWindow
    case externalApp
    case split(SplitDirection, SplitPaneSize? = nil)

    public static let splitRight: Disposition = .split(.right, nil)
    public static let splitLeft: Disposition = .split(.left, nil)
    public static let splitDown: Disposition = .split(.down, nil)
    public static let splitUp: Disposition = .split(.up, nil)

    public static func splitRight(_ size: SplitPaneSize?) -> Disposition { .split(.right, size) }
    public static func splitLeft(_ size: SplitPaneSize?) -> Disposition { .split(.left, size) }
    public static func splitDown(_ size: SplitPaneSize?) -> Disposition { .split(.down, size) }
    public static func splitUp(_ size: SplitPaneSize?) -> Disposition { .split(.up, size) }

    public var kind: DispositionKind {
        switch self {
        case .currentPane: return .currentPane
        case .newTab: return .newTab
        case .backgroundTab: return .backgroundTab
        case .newWindow: return .newWindow
        case .externalApp: return .externalApp
        case .split(let direction, _): return direction.dispositionKind
        }
    }

    public var splitDirection: SplitDirection? {
        if case .split(let direction, _) = self { return direction }
        return nil
    }

    public var splitSize: SplitPaneSize? {
        if case .split(_, let size) = self { return size }
        return nil
    }

    public var wireValue: String {
        switch self {
        case .split(_, let size?):
            return "\(kind.wireValue):\(size.wireValue)"
        default:
            return kind.wireValue
        }
    }

    /// Strict single-token wire parser (`current`, `split-right`, `split-right:33%`, `split-right:360px`).
    public init?(wireValue raw: String?) {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        if let colon = trimmed.firstIndex(of: ":") {
            let kindToken = String(trimmed[..<colon])
            let sizeToken = String(trimmed[trimmed.index(after: colon)...])
            guard let kind = DispositionKind(wireValue: kindToken),
                  let direction = kind.splitDirection,
                  let size = SplitPaneSize.parse(sizeToken) else {
                return nil
            }
            self = .split(direction, size)
            return
        }
        guard let kind = DispositionKind(wireValue: trimmed) else {
            return nil
        }
        self = kind.defaultDisposition
    }
}

extension Disposition: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = Disposition(wireValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid canonical Disposition '\(raw)'"
            )
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wireValue)
    }
}

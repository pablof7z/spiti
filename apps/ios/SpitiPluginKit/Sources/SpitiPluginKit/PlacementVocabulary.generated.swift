// GENERATED FILE — DO NOT EDIT.
// Source: schema/placement_vocabulary.json
// Generator: tools/gen_placement_vocabulary.py

import Foundation

/// Canonical wire parameter IDs for pane placement across Spiti+.
public enum CommandParameterID {
    public static let disposition = "disposition"
    public static let splitSize = "split-size"
}

/// Canonical kebab-case disposition for opening any navigation target across Spiti+.
public enum OpenDisposition: String, CaseIterable, Equatable, Hashable, Codable, Identifiable, Sendable {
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

    /// Dispositions accepted on wire/CLI/URL surfaces.
    public static let wireDispositions: [OpenDisposition] = [.currentPane, .newTab, .backgroundTab, .splitRight, .splitLeft, .splitDown, .splitUp, .newWindow]

    /// Canonical display order for target pickers.
    public static let pickerOrder: [OpenDisposition] = allCases

    public var isSplit: Bool {
        switch self {
        case .splitRight, .splitLeft, .splitDown, .splitUp: return true
        default: return false
        }
    }

    public var isVerticalSplit: Bool {
        switch self {
        case .splitRight, .splitLeft: return true
        default: return false
        }
    }

    public var isHorizontalSplit: Bool {
        switch self {
        case .splitDown, .splitUp: return true
        default: return false
        }
    }

    /// Strict canonical kebab-case parser.
    public init?(wireValue raw: String?) {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let parsed = OpenDisposition(rawValue: trimmed) else {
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
            if abs(pct.rounded() - pct) < 0.01 {
                return "\(Int(pct.rounded()))%"
            }
            return String(format: "%.4g", value)
        case .pixels(let px):
            return "\(Int(px.rounded()))px"
        }
    }
}

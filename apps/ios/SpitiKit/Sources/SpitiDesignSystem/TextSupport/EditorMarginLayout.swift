import CoreGraphics
import Foundation
import SpitiExtensionPoints
import SpitiCore

/// Unified key identifying either a persisted inline decoration or an ephemeral anchored overlay.
public enum EditorAnchorKey: Hashable, Sendable {
    case decoration(ScopedID)
    case overlay(ScopedID)

    public var sortTuple: (Int, String, String) {
        switch self {
        case .decoration(let scoped):
            return (0, scoped.moduleID, scoped.id)
        case .overlay(let scoped):
            return (1, scoped.moduleID, scoped.id)
        }
    }
}

/// Input card geometry for collision-free vertical stacking in the editor margin rail.
public struct MarginAnchorItem: Equatable, Sendable {
    public let key: EditorAnchorKey
    public let anchorY: CGFloat
    public let anchorX: CGFloat
    public let cardHeight: CGFloat

    public init(key: EditorAnchorKey, anchorY: CGFloat, anchorX: CGFloat = 0, cardHeight: CGFloat) {
        self.key = key
        self.anchorY = anchorY
        self.anchorX = anchorX
        self.cardHeight = cardHeight
    }
}

/// Presentation mode chosen from the editor viewport width.
public enum EditorAnnotationPresentationMode: Equatable {
    case marginRail(railWidth: CGFloat)
    case anchoredPopover
}

/// Pure geometry layout engine shared by the margin rail and anchored popover host.
public enum EditorMarginLayout {
    public static let defaultContentMaxWidth: CGFloat = ContentWidthSetting.default.maxWidth ?? 760
    public static let defaultRailWidth: CGFloat = 260
    public static let defaultRailSpacing: CGFloat = 20

    public static func presentationMode(
        viewportWidth: CGFloat,
        contentMaxWidth: CGFloat? = EditorMarginLayout.defaultContentMaxWidth,
        railWidth: CGFloat = 260,
        railSpacing: CGFloat = 20
    ) -> EditorAnnotationPresentationMode {
        guard let contentMaxWidth,
              viewportWidth.isFinite,
              viewportWidth >= contentMaxWidth + railSpacing + railWidth else {
            return .anchoredPopover
        }
        return .marginRail(railWidth: railWidth)
    }

    public static func resolveCardPositions(
        items: [MarginAnchorItem],
        focusedKey: EditorAnchorKey?,
        minGap: CGFloat = 8,
        minY: CGFloat = 0
    ) -> [EditorAnchorKey: CGFloat] {
        guard !items.isEmpty else { return [:] }

        let sorted = items.sorted { lhs, rhs in
            if lhs.anchorY != rhs.anchorY {
                return lhs.anchorY < rhs.anchorY
            }
            if lhs.anchorX != rhs.anchorX {
                return lhs.anchorX < rhs.anchorX
            }
            return lhs.key.sortTuple < rhs.key.sortTuple
        }

        var ys = Array(repeating: CGFloat(0), count: sorted.count)

        if let focusedKey, let focusIndex = sorted.firstIndex(where: { $0.key == focusedKey }) {
            ys[focusIndex] = max(minY, sorted[focusIndex].anchorY)

            if focusIndex + 1 < sorted.count {
                for i in (focusIndex + 1)..<sorted.count {
                    let prevBottom = ys[i - 1] + max(0, sorted[i - 1].cardHeight)
                    ys[i] = max(sorted[i].anchorY, prevBottom + minGap)
                }
            }

            if focusIndex > 0 {
                for i in stride(from: focusIndex - 1, through: 0, by: -1) {
                    let maxTop = ys[i + 1] - minGap - max(0, sorted[i].cardHeight)
                    ys[i] = min(sorted[i].anchorY, maxTop)
                }
            }

            if ys[0] < minY {
                ys[0] = minY
                for i in 1..<sorted.count {
                    let prevBottom = ys[i - 1] + max(0, sorted[i - 1].cardHeight)
                    if ys[i] < prevBottom + minGap {
                        ys[i] = prevBottom + minGap
                    }
                }
            }
        } else {
            for i in sorted.indices {
                if i == 0 {
                    ys[0] = max(minY, sorted[0].anchorY)
                } else {
                    let prevBottom = ys[i - 1] + max(0, sorted[i - 1].cardHeight)
                    ys[i] = max(sorted[i].anchorY, prevBottom + minGap)
                }
            }
        }

        var result: [EditorAnchorKey: CGFloat] = [:]
        result.reserveCapacity(sorted.count)
        for i in sorted.indices {
            result[sorted[i].key] = ys[i]
        }
        return result
    }

    public static func resolvedAnchorRect(
        for key: EditorAnchorKey,
        measuredRects: [EditorAnchorKey: CGRect],
        fallbackTopY: CGFloat = 24,
        contentWidth: CGFloat
    ) -> CGRect {
        if let rect = measuredRects[key],
           rect.origin.x.isFinite,
           rect.origin.y.isFinite,
           rect.width.isFinite,
           rect.height.isFinite {
            return CGRect(
                x: max(0, rect.minX),
                y: max(0, rect.minY),
                width: max(1, rect.width),
                height: max(1, rect.height)
            )
        }
        let safeWidth = contentWidth.isFinite ? max(40, contentWidth) : 320
        return CGRect(
            x: max(20, safeWidth / 2),
            y: max(0, fallbackTopY),
            width: 1,
            height: 20
        )
    }
}

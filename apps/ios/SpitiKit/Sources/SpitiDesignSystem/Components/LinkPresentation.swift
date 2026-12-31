import SpitiExtensionPoints
import SwiftUI
import UIKit
import SpitiCore

// MARK: - Link Display Title Precedence

public enum LinkPresentationTitle {
    public static func resolve(
        presentation: LinkPresentation?,
        usesWikilink: Bool,
        alias: String?,
        label: String,
        target: String
    ) -> String {
        if usesWikilink {
            if let alias = alias?.trimmingCharacters(in: .whitespacesAndNewlines), !alias.isEmpty {
                return alias
            }
            if let resolved = presentation?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !resolved.isEmpty {
                return resolved
            }
            if !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return label
            }
            return WorkspacePath.displayName(for: target)
        }

        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSelfLabeled = !trimmedLabel.isEmpty && trimmedLabel == target.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLabel.isEmpty && !isSelfLabeled {
            return label
        }
        if let resolved = presentation?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !resolved.isEmpty {
            return resolved
        }
        if !trimmedLabel.isEmpty {
            return label
        }
        return WorkspacePath.displayName(for: target)
    }
}

// MARK: - Shared Spiti Brand Icon

public enum SpitiBrandIcon {
    public static var linkIcon: ExtensionIcon? {
        guard let image = UIImage(named: "AppLogo") else { return nil }
        return .image(cacheKey: "spiti-app-logo", image: image)
    }
}

// MARK: - Inline Pill Metrics & Surface

public struct InlinePillMetrics: Equatable {
    public let fontPointSize: CGFloat
    public let lineHeight: CGFloat
    public let capHeight: CGFloat
    public let hasLeadingIcon: Bool

    public init(
        fontPointSize: CGFloat,
        lineHeight: CGFloat,
        capHeight: CGFloat,
        hasLeadingIcon: Bool
    ) {
        self.fontPointSize = fontPointSize
        self.lineHeight = lineHeight
        self.capHeight = capHeight
        self.hasLeadingIcon = hasLeadingIcon
    }

    public init(font: UIFont, hasLeadingIcon: Bool) {
        self.init(
            fontPointSize: font.pointSize,
            lineHeight: font.lineHeight,
            capHeight: font.capHeight,
            hasLeadingIcon: hasLeadingIcon
        )
    }

    public var scale: CGFloat {
        max(0.75, min(fontPointSize / 17.0, 2.0))
    }

    public var iconSide: CGFloat {
        max(12, round(fontPointSize * 0.92))
    }

    public var iconCornerRadius: CGFloat {
        max(2.5, round(iconSide * 0.22))
    }

    public var iconTrailingGap: CGFloat {
        round(5.0 * scale)
    }

    public var leadingPadding: CGFloat {
        hasLeadingIcon ? round(4.0 * scale) : round(3.2 * scale)
    }

    public var trailingPadding: CGFloat {
        hasLeadingIcon ? round(6.0 * scale) : round(5.0 * scale)
    }

    public var cornerRadius: CGFloat {
        hasLeadingIcon ? (iconCornerRadius + leadingPadding) : round(6.5 * scale)
    }

    public func pillHeight(lineSpacing: CGFloat) -> CGFloat {
        min(ceil(lineHeight + 2.5 * scale), floor(lineHeight + max(1.0, lineSpacing - 1.5)))
    }

    public func fragmentRect(
        glyphRect: CGRect,
        baselineY: CGFloat,
        lineOriginX: CGFloat,
        lineSpacing: CGFloat,
        isFirstFragment: Bool,
        isLastFragment: Bool,
        precededByWhitespace: Bool
    ) -> CGRect {
        let height = pillHeight(lineSpacing: lineSpacing)
        let midY = baselineY - capHeight / 2
        let minY = midY - height / 2

        let minX: CGFloat
        if hasLeadingIcon && isFirstFragment {
            minX = glyphRect.minX
        } else if !hasLeadingIcon && isFirstFragment && precededByWhitespace {
            let outset = min(leadingPadding, max(0, glyphRect.minX - lineOriginX))
            minX = glyphRect.minX - outset
        } else {
            minX = glyphRect.minX
        }

        let maxX = glyphRect.maxX
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: height)
    }

    public func fillPath(in rect: CGRect, isFirstFragment: Bool, isLastFragment: Bool) -> UIBezierPath {
        let corners: UIRectCorner
        if isFirstFragment && isLastFragment {
            corners = .allCorners
        } else if isFirstFragment {
            corners = [.topLeft, .bottomLeft]
        } else if isLastFragment {
            corners = [.topRight, .bottomRight]
        } else {
            corners = []
        }
        let radius = max(0, min(cornerRadius, rect.width / 2, rect.height / 2))
        return UIBezierPath(
            roundedRect: rect,
            byRoundingCorners: corners,
            cornerRadii: CGSize(width: radius, height: radius)
        )
    }

    public func strokePath(
        in rect: CGRect,
        strokeWidth: CGFloat,
        isFirstFragment: Bool,
        isLastFragment: Bool
    ) -> UIBezierPath {
        let insetRect = rect.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)
        guard insetRect.width > 0, insetRect.height > 0 else {
            return UIBezierPath()
        }
        let radius = max(0, min(cornerRadius - strokeWidth / 2, insetRect.width / 2, insetRect.height / 2))

        let path: UIBezierPath
        if isFirstFragment && isLastFragment {
            path = UIBezierPath(roundedRect: insetRect, cornerRadius: radius)
        } else if isFirstFragment {
            path = UIBezierPath()
            path.move(to: CGPoint(x: insetRect.maxX, y: insetRect.minY))
            path.addLine(to: CGPoint(x: insetRect.minX + radius, y: insetRect.minY))
            if radius > 0 {
                path.addArc(
                    withCenter: CGPoint(x: insetRect.minX + radius, y: insetRect.minY + radius),
                    radius: radius,
                    startAngle: -.pi / 2,
                    endAngle: .pi,
                    clockwise: false
                )
            }
            path.addLine(to: CGPoint(x: insetRect.minX, y: insetRect.maxY - radius))
            if radius > 0 {
                path.addArc(
                    withCenter: CGPoint(x: insetRect.minX + radius, y: insetRect.maxY - radius),
                    radius: radius,
                    startAngle: .pi,
                    endAngle: .pi / 2,
                    clockwise: false
                )
            }
            path.addLine(to: CGPoint(x: insetRect.maxX, y: insetRect.maxY))
        } else if isLastFragment {
            path = UIBezierPath()
            path.move(to: CGPoint(x: insetRect.minX, y: insetRect.minY))
            path.addLine(to: CGPoint(x: insetRect.maxX - radius, y: insetRect.minY))
            if radius > 0 {
                path.addArc(
                    withCenter: CGPoint(x: insetRect.maxX - radius, y: insetRect.minY + radius),
                    radius: radius,
                    startAngle: -.pi / 2,
                    endAngle: 0,
                    clockwise: true
                )
            }
            path.addLine(to: CGPoint(x: insetRect.maxX, y: insetRect.maxY - radius))
            if radius > 0 {
                path.addArc(
                    withCenter: CGPoint(x: insetRect.maxX - radius, y: insetRect.maxY - radius),
                    radius: radius,
                    startAngle: 0,
                    endAngle: .pi / 2,
                    clockwise: true
                )
            }
            path.addLine(to: CGPoint(x: insetRect.minX, y: insetRect.maxY))
        } else {
            path = UIBezierPath()
            path.move(to: CGPoint(x: insetRect.minX, y: insetRect.minY))
            path.addLine(to: CGPoint(x: insetRect.maxX, y: insetRect.minY))
            path.move(to: CGPoint(x: insetRect.minX, y: insetRect.maxY))
            path.addLine(to: CGPoint(x: insetRect.maxX, y: insetRect.maxY))
        }

        path.lineWidth = strokeWidth
        return path
    }

    public static func applyTrailingKern(
        toRanges displayRanges: [NSRange],
        in output: NSMutableAttributedString,
        fallbackFont: UIFont
    ) {
        let displayNS = output.string as NSString
        for displayRange in displayRanges {
            guard displayRange.length > 0,
                  displayRange.location >= 0,
                  NSMaxRange(displayRange) <= output.length else { continue }
            let runFont = (output.attribute(.font, at: displayRange.location, effectiveRange: nil) as? UIFont)
                ?? fallbackFont
            let hasLeadingIcon = output.attribute(.attachment, at: displayRange.location, effectiveRange: nil) is InlineLinkIconAttachment
            let metrics = InlinePillMetrics(font: runFont, hasLeadingIcon: hasLeadingIcon)
            let lastCharRange = displayNS.rangeOfComposedCharacterSequence(at: NSMaxRange(displayRange) - 1)
            let clamped = NSIntersectionRange(lastCharRange, displayRange)
            guard clamped.length > 0 else { continue }
            output.addAttribute(.kern, value: metrics.trailingPadding, range: clamped)
        }
    }
}

public struct InlinePillSurface: Equatable {
    public let fillColor: UIColor
    public let strokeColor: UIColor
    public let strokeWidth: CGFloat

    public static func resolve(
        accentColor: UIColor,
        traitCollection: UITraitCollection,
        isHovered: Bool
    ) -> InlinePillSurface {
        let resolved = accentColor.resolvedColor(with: traitCollection)
        let isDark = traitCollection.userInterfaceStyle == .dark
        let fillAlpha: CGFloat
        let strokeAlpha: CGFloat
        if isHovered {
            fillAlpha = isDark ? 0.18 : 0.15
            strokeAlpha = isDark ? 0.40 : 0.34
        } else {
            fillAlpha = isDark ? 0.11 : 0.09
            strokeAlpha = isDark ? 0.24 : 0.20
        }
        return InlinePillSurface(
            fillColor: resolved.withAlphaComponent(fillAlpha),
            strokeColor: resolved.withAlphaComponent(strokeAlpha),
            strokeWidth: 1.0 / max(traitCollection.displayScale, 2.0)
        )
    }

    public init(
        fillColor: UIColor,
        strokeColor: UIColor,
        strokeWidth: CGFloat
    ) {
        self.fillColor = fillColor
        self.strokeColor = strokeColor
        self.strokeWidth = strokeWidth
    }
}

// MARK: - Inline Link Icon Attachment (UIKit Prose Editor)

public final class InlineLinkIconAttachment: NSTextAttachment {
    public let icon: ExtensionIcon
    public let metrics: InlinePillMetrics
    public let tintColor: UIColor
    public let interfaceStyle: UIUserInterfaceStyle

    public var fontPointSize: CGFloat { metrics.fontPointSize }
    public var capHeight: CGFloat { metrics.capHeight }

    private let resolvedTintRGBA: (CGFloat, CGFloat, CGFloat, CGFloat)

    public init(
        icon: ExtensionIcon,
        font: UIFont,
        tintColor: UIColor,
        traitCollection: UITraitCollection = .current
    ) {
        let pillMetrics = InlinePillMetrics(font: font, hasLeadingIcon: true)
        self.icon = icon
        self.metrics = pillMetrics
        self.tintColor = tintColor
        self.interfaceStyle = traitCollection.userInterfaceStyle
        let resolved = tintColor.resolvedColor(with: traitCollection)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        self.resolvedTintRGBA = (r, g, b, a)
        super.init(data: nil, ofType: nil)
        self.accessibilityLabel = ""
        self.image = Self.renderImage(
            icon: icon,
            metrics: pillMetrics,
            tintColor: resolved,
            traitCollection: traitCollection
        )
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func attachmentBounds(
        for textContainer: NSTextContainer?,
        proposedLineFragment lineFrag: CGRect,
        glyphPosition position: CGPoint,
        characterIndex charIndex: Int
    ) -> CGRect {
        let yOffset = round((metrics.capHeight - metrics.iconSide) / 2)
        return CGRect(
            x: 0,
            y: yOffset,
            width: metrics.leadingPadding + metrics.iconSide + metrics.iconTrailingGap,
            height: metrics.iconSide
        )
    }

    public override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? InlineLinkIconAttachment else { return false }
        return icon == other.icon
            && abs(metrics.fontPointSize - other.metrics.fontPointSize) < 0.01
            && abs(metrics.capHeight - other.metrics.capHeight) < 0.01
            && interfaceStyle == other.interfaceStyle
            && abs(resolvedTintRGBA.0 - other.resolvedTintRGBA.0) < 0.005
            && abs(resolvedTintRGBA.1 - other.resolvedTintRGBA.1) < 0.005
            && abs(resolvedTintRGBA.2 - other.resolvedTintRGBA.2) < 0.005
            && abs(resolvedTintRGBA.3 - other.resolvedTintRGBA.3) < 0.005
    }

    public override var hash: Int {
        var hasher = Hasher()
        hasher.combine(icon)
        hasher.combine(Int((metrics.fontPointSize * 100).rounded()))
        hasher.combine(Int((metrics.capHeight * 100).rounded()))
        hasher.combine(interfaceStyle.rawValue)
        hasher.combine(Int((resolvedTintRGBA.0 * 255).rounded()))
        hasher.combine(Int((resolvedTintRGBA.1 * 255).rounded()))
        hasher.combine(Int((resolvedTintRGBA.2 * 255).rounded()))
        hasher.combine(Int((resolvedTintRGBA.3 * 255).rounded()))
        return hasher.finalize()
    }

    public static func iconSideLength(forPointSize pointSize: CGFloat) -> CGFloat {
        max(12, round(pointSize * 0.92))
    }

    private static func renderImage(
        icon: ExtensionIcon,
        metrics: InlinePillMetrics,
        tintColor: UIColor,
        traitCollection: UITraitCollection
    ) -> UIImage? {
        let side = metrics.iconSide
        let totalSize = CGSize(
            width: metrics.leadingPadding + side + metrics.iconTrailingGap,
            height: side
        )
        let iconRect = CGRect(x: metrics.leadingPadding, y: 0, width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = max(traitCollection.displayScale, 2)

        return UIGraphicsImageRenderer(size: totalSize, format: format).image { _ in
            switch icon {
            case .text(let emoji):
                let emojiFont = UIFont.systemFont(ofSize: max(11, side * 0.85))
                let attrs: [NSAttributedString.Key: Any] = [.font: emojiFont]
                let ns = emoji as NSString
                let measured = ns.size(withAttributes: attrs)
                let drawRect = CGRect(
                    x: iconRect.midX - measured.width / 2,
                    y: iconRect.midY - measured.height / 2,
                    width: measured.width,
                    height: measured.height
                )
                ns.draw(in: drawRect, withAttributes: attrs)

            case .systemSymbol(let name):
                let cfg = UIImage.SymbolConfiguration(pointSize: max(11, side * 0.78), weight: .medium)
                if let symbol = UIImage(systemName: name, withConfiguration: cfg)?
                    .withTintColor(tintColor, renderingMode: .alwaysOriginal) {
                    let symSize = symbol.size
                    let scale = min(iconRect.width / max(symSize.width, 1), iconRect.height / max(symSize.height, 1), 1)
                    let w = symSize.width * scale
                    let h = symSize.height * scale
                    symbol.draw(in: CGRect(
                        x: iconRect.midX - w / 2,
                        y: iconRect.midY - h / 2,
                        width: w,
                        height: h
                    ))
                }

            case .image(_, let rawImage):
                let resolvedImage = rawImage.imageAsset?.image(with: traitCollection) ?? rawImage
                UIBezierPath(roundedRect: iconRect, cornerRadius: metrics.iconCornerRadius).addClip()
                let imgSize = resolvedImage.size
                if imgSize.width > 0, imgSize.height > 0 {
                    let scale = max(iconRect.width / imgSize.width, iconRect.height / imgSize.height)
                    let w = imgSize.width * scale
                    let h = imgSize.height * scale
                    resolvedImage.draw(in: CGRect(
                        x: iconRect.midX - w / 2,
                        y: iconRect.midY - h / 2,
                        width: w,
                        height: h
                    ))
                } else {
                    resolvedImage.draw(in: iconRect)
                }
            }
        }
    }
}

// MARK: - SwiftUI Icon Rendering Helper

public extension ExtensionIcon {
    @ViewBuilder
    func swiftUIIconView(size: CGFloat, cornerRadius: CGFloat = 4) -> some View {
        switch self {
        case .image(_, let uiImage):
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        case .text(let emoji):
            Text(emoji)
                .font(.system(size: max(11, size * 0.85)))
                .frame(width: size, height: size)
        case .systemSymbol(let name):
            Image(systemName: name)
                .font(.system(size: max(11, size * 0.78), weight: .medium))
                .frame(width: size, height: size)
        }
    }
}

// MARK: - Shared Hover Cursor Helper (Mac Catalyst)

public enum MacCursorKind: UInt {
    case arrow = 0
    case iBeam = 1
    case pointingHand = 2
    case resizeLeftRight = 3
    case resizeUpDown = 4
}

@MainActor
public enum MacLinkHoverCursor {
    private static var activeOwner: AnyHashable?
    public static var cursorHandler: (@MainActor (MacCursorKind) -> Void)?

    public static func enter(owner: AnyHashable) {
        activeOwner = owner
        set(.pointingHand)
    }

    public static func exit(owner: AnyHashable, restore: MacCursorKind = .arrow) {
        guard activeOwner == owner else { return }
        activeOwner = nil
        set(restore)
    }

    public static func set(_ kind: MacCursorKind) {
        cursorHandler?(kind)
    }
}

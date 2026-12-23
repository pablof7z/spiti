import SpitiPluginKit
import SwiftUI
import UIKit

// MARK: - Link Display Title Precedence

enum LinkPresentationTitle {
    static func resolve(
        presentation: PluginLinkPresentation?,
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

enum SpitiBrandIcon {
    static var linkIcon: PluginIcon? {
        guard let image = UIImage(named: "AppLogo") else { return nil }
        return .image(cacheKey: "spiti-app-logo", image: image)
    }
}

// MARK: - Inline Link Icon Attachment (UIKit Prose Editor)

final class InlineLinkIconAttachment: NSTextAttachment {
    static let trailingGap: CGFloat = 4

    let icon: PluginIcon
    let fontPointSize: CGFloat
    let tintColor: UIColor
    let interfaceStyle: UIUserInterfaceStyle

    private let resolvedTintRGBA: (CGFloat, CGFloat, CGFloat, CGFloat)

    init(
        icon: PluginIcon,
        font: UIFont,
        tintColor: UIColor,
        traitCollection: UITraitCollection = .current
    ) {
        self.icon = icon
        self.fontPointSize = font.pointSize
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
            font: font,
            tintColor: resolved,
            traitCollection: traitCollection
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func attachmentBounds(
        for textContainer: NSTextContainer?,
        proposedLineFragment lineFrag: CGRect,
        glyphPosition position: CGPoint,
        characterIndex charIndex: Int
    ) -> CGRect {
        let iconSide = Self.iconSideLength(forPointSize: fontPointSize)
        let capHeight = UIFont.systemFont(ofSize: fontPointSize).capHeight
        let yOffset = round((capHeight - iconSide) / 2)
        return CGRect(
            x: 0,
            y: yOffset,
            width: iconSide + Self.trailingGap,
            height: iconSide
        )
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? InlineLinkIconAttachment else { return false }
        return icon == other.icon
            && abs(fontPointSize - other.fontPointSize) < 0.01
            && interfaceStyle == other.interfaceStyle
            && abs(resolvedTintRGBA.0 - other.resolvedTintRGBA.0) < 0.005
            && abs(resolvedTintRGBA.1 - other.resolvedTintRGBA.1) < 0.005
            && abs(resolvedTintRGBA.2 - other.resolvedTintRGBA.2) < 0.005
            && abs(resolvedTintRGBA.3 - other.resolvedTintRGBA.3) < 0.005
    }

    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(icon)
        hasher.combine(Int((fontPointSize * 100).rounded()))
        hasher.combine(interfaceStyle.rawValue)
        hasher.combine(Int((resolvedTintRGBA.0 * 255).rounded()))
        hasher.combine(Int((resolvedTintRGBA.1 * 255).rounded()))
        hasher.combine(Int((resolvedTintRGBA.2 * 255).rounded()))
        hasher.combine(Int((resolvedTintRGBA.3 * 255).rounded()))
        return hasher.finalize()
    }

    static func iconSideLength(forPointSize pointSize: CGFloat) -> CGFloat {
        max(12, round(pointSize * 0.92))
    }

    private static func renderImage(
        icon: PluginIcon,
        font: UIFont,
        tintColor: UIColor,
        traitCollection: UITraitCollection
    ) -> UIImage? {
        let side = iconSideLength(forPointSize: font.pointSize)
        let totalSize = CGSize(width: side + trailingGap, height: side)
        let iconRect = CGRect(x: 0, y: 0, width: side, height: side)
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
                let cornerRadius = max(2.5, round(side * 0.22))
                UIBezierPath(roundedRect: iconRect, cornerRadius: cornerRadius).addClip()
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

extension PluginIcon {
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

enum MacCursorKind: UInt {
    case arrow = 0
    case iBeam = 1
    case pointingHand = 2
    case resizeLeftRight = 3
    case resizeUpDown = 4
}

@MainActor
enum MacLinkHoverCursor {
    private static var activeOwner: AnyHashable?

    static func enter(owner: AnyHashable) {
        activeOwner = owner
        set(.pointingHand)
    }

    static func exit(owner: AnyHashable, restore: MacCursorKind = .arrow) {
        guard activeOwner == owner else { return }
        activeOwner = nil
        set(restore)
    }

    static func set(_ kind: MacCursorKind) {
        #if targetEnvironment(macCatalyst)
        SpitiMacBridgeLoader.shared.setCursorKind(kind)
        #endif
    }
}

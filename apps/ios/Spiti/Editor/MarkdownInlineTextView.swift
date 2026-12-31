import SpitiExtensionPoints
import SpitiMarkdown
import SpitiDesignSystem
import SwiftUI
import UIKit
import SpitiCore

enum MarkdownInlineRun {
    case text(AttributedString)
    case link(icon: ExtensionIcon?, text: AttributedString, fontPointSize: CGFloat, isStrikethrough: Bool)
}

@MainActor
enum MarkdownInlineTextCache {
    struct Key: Hashable {
        let markdown: String
        let textStyleRaw: String
        let weightRaw: CGFloat
        let isStrikethrough: Bool
        let bodyFont: String
        let fontSize: String
        let accentRGBA: UInt32
        let rosterMembers: [String]
        let linkMetadataTick: Int
        var linkPresentationRevision: Int = 0
        let storeID: ObjectIdentifier?
        let sourcePath: String
        let hasTagHandler: Bool
    }

    static func rgbaKey(for color: Color) -> UInt32 {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        let ri = UInt32(max(0, min(255, Int((r * 255).rounded()))))
        let gi = UInt32(max(0, min(255, Int((g * 255).rounded()))))
        let bi = UInt32(max(0, min(255, Int((b * 255).rounded()))))
        let ai = UInt32(max(0, min(255, Int((a * 255).rounded()))))
        return (ri << 24) | (gi << 16) | (bi << 8) | ai
    }

    private static var entries: [Key: [MarkdownInlineRun]] = [:]
    private static let maxEntries = 512

    static func runs(for key: Key, build: () -> [MarkdownInlineRun]) -> [MarkdownInlineRun] {
        if let cached = entries[key] {
            return cached
        }
        if entries.count >= maxEntries {
            entries.removeAll(keepingCapacity: true)
        }
        let built = build()
        entries[key] = built
        return built
    }
}

/// Lightweight inline Markdown text renderer shared by unfocused table cells and checklist rows.
/// Uses `MarkdownProseParser.parseInlineNodes` directly so links, inline code, hashtags, and mentions
/// wrap naturally and match prose styling without per-row `UITextView` overhead.
struct MarkdownInlineTextView: View {
    let markdown: String
    var textStyle: UIFont.TextStyle = .body
    var weight: UIFont.Weight = .regular
    var alignment: TextAlignment = .leading
    var isStrikethrough: Bool = false
    var contentInsets: EdgeInsets = EdgeInsets()
    var fillsContainerHeight: Bool = false
    let appearance: AppearanceSettings
    let accentColor: Color
    let roster: HouseholdRoster?
    var storeID: ObjectIdentifier? = nil
    let sourcePath: String
    let linkMetadataTick: Int
    var linkPresentationRevision: Int = 0
    let resolveLinkPresentation: (String) -> LinkPresentation?
    let onOpenLink: (String) -> Void
    var onOpenTag: ((String) -> Void)? = nil
    var onTapNonLink: (() -> Void)? = nil

    @State private var didHandleLinkTap = false

    private static let linkScheme = "spiti-inline-link"
    private static let tagScheme = "spiti-inline-tag"

    private var resolvedFrameAlignment: Alignment {
        if fillsContainerHeight {
            switch alignment {
            case .leading: return .topLeading
            case .center: return .top
            case .trailing: return .topTrailing
            }
        }
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var body: some View {
        let _ = linkMetadataTick
        let _ = linkPresentationRevision
        composedText
            .multilineTextAlignment(alignment)
            .fixedSize(horizontal: false, vertical: true)
            .padding(contentInsets)
            .frame(
                maxWidth: .infinity,
                maxHeight: fillsContainerHeight ? .infinity : nil,
                alignment: resolvedFrameAlignment
            )
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture(count: 1).onEnded {
                    DispatchQueue.main.async {
                        if didHandleLinkTap {
                            didHandleLinkTap = false
                            return
                        }
                        onTapNonLink?()
                    }
                },
                isEnabled: onTapNonLink != nil
            )
            .environment(\.openURL, OpenURLAction { url in
                didHandleLinkTap = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    didHandleLinkTap = false
                }
                if url.scheme == Self.linkScheme, let target = Self.decodePayload(from: url) {
                    onOpenLink(target)
                    return .handled
                }
                if url.scheme == Self.tagScheme, let tag = Self.decodePayload(from: url), let onOpenTag {
                    onOpenTag(tag)
                    return .handled
                }
                onOpenLink(url.absoluteString)
                return .handled
            })
    }

    private var inlineRuns: [MarkdownInlineRun] {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [.text(AttributedString(" "))] }
        let cacheKey = MarkdownInlineTextCache.Key(
            markdown: markdown,
            textStyleRaw: textStyle.rawValue,
            weightRaw: weight.rawValue,
            isStrikethrough: isStrikethrough,
            bodyFont: appearance.bodyFont.rawValue,
            fontSize: appearance.fontSize.rawValue,
            accentRGBA: MarkdownInlineTextCache.rgbaKey(for: accentColor),
            rosterMembers: roster?.choices.map { "\($0.id.uuidString)|\($0.name)" } ?? [],
            linkMetadataTick: linkMetadataTick,
            linkPresentationRevision: linkPresentationRevision,
            storeID: storeID,
            sourcePath: sourcePath,
            hasTagHandler: onOpenTag != nil
        )
        return MarkdownInlineTextCache.runs(for: cacheKey) {
            buildInlineRuns()
        }
    }

    private var composedText: Text {
        var combined = Text("")
        for run in inlineRuns {
            switch run {
            case .text(let attr):
                combined = combined + Text(attr)
            case .link(let icon, let attr, let fontPointSize, let struck):
                if let iconText = inlineIconText(for: icon, fontPointSize: fontPointSize, isStrikethrough: struck) {
                    combined = combined + iconText + Text(attr)
                } else {
                    combined = combined + Text(attr)
                }
            }
        }
        return combined
    }

    private func inlineIconText(
        for icon: ExtensionIcon?,
        fontPointSize: CGFloat,
        isStrikethrough: Bool
    ) -> Text? {
        guard let icon else { return nil }
        let side = InlineLinkIconAttachment.iconSideLength(forPointSize: fontPointSize)
        switch icon {
        case .text:
            // Emoji icons are embedded directly inside the `.link` AttributedString run.
            return nil
        case .systemSymbol(let name):
            let img = Image(systemName: name)
            return Text(img)
                .font(.system(size: max(11, side * 0.78), weight: .medium))
                .foregroundColor(isStrikethrough ? .secondary : accentColor)
                + Text("\u{2009}")
        case .image(_, let rawImage):
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
            let rounded = renderer.image { _ in
                let rect = CGRect(x: 0, y: 0, width: side, height: side)
                let radius = max(2.5, round(side * 0.22))
                UIBezierPath(roundedRect: rect, cornerRadius: radius).addClip()
                let imgSize = rawImage.size
                if imgSize.width > 0, imgSize.height > 0 {
                    let scale = max(side / imgSize.width, side / imgSize.height)
                    let w = imgSize.width * scale
                    let h = imgSize.height * scale
                    rawImage.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
                } else {
                    rawImage.draw(in: rect)
                }
            }
            return Text(Image(uiImage: rounded))
                .baselineOffset(-2)
                + Text("\u{2009}")
        }
    }

    private func buildInlineRuns() -> [MarkdownInlineRun] {
        let baseFont = AppearanceTypography.uiFont(
            for: appearance.bodyFont,
            textStyle: textStyle,
            weight: weight,
            fontSize: appearance.fontSize
        )
        let monoFont = AppearanceTypography.uiFont(
            for: .mono,
            textStyle: textStyle,
            fontSize: appearance.fontSize
        )
        let inlines = MarkdownProseParser.parseInlineNodes(markdown, roster: roster)

        guard !inlines.isEmpty else {
            var attrs: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .foregroundColor: isStrikethrough ? UIColor.secondaryLabel : UIColor.label
            ]
            if isStrikethrough {
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attrs[.strikethroughColor] = UIColor.secondaryLabel
            }
            return [.text(AttributedString(NSAttributedString(string: markdown, attributes: attrs)))]
        }

        var runs: [MarkdownInlineRun] = []
        let buffer = NSMutableAttributedString()

        func flushBuffer() {
            guard buffer.length > 0 else { return }
            runs.append(.text(AttributedString(buffer)))
            buffer.setAttributedString(NSAttributedString())
        }

        for inline in inlines {
            switch inline {
            case .text(let s, let traits):
                let struck = isStrikethrough || traits.contains(.strikethrough)
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: fontWithTraits(baseFont, traits: traits),
                    .foregroundColor: struck ? UIColor.secondaryLabel : UIColor.label
                ]
                if struck {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attrs[.strikethroughColor] = UIColor.secondaryLabel
                }
                buffer.append(NSAttributedString(string: s, attributes: attrs))
            case .code(let code):
                if isStrikethrough {
                    buffer.append(NSAttributedString(string: code, attributes: [
                        .font: monoFont,
                        .foregroundColor: UIColor.secondaryLabel,
                        .backgroundColor: UIColor.secondarySystemFill,
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .strikethroughColor: UIColor.secondaryLabel
                    ]))
                } else if let parsedColor = CardColorSpec.parseInlineCodeColor(code) {
                    buffer.append(NSAttributedString(string: code, attributes: [
                        .font: monoFont,
                        .foregroundColor: parsedColor.contrastingTextUIColor,
                        .backgroundColor: parsedColor.uiColor
                    ]))
                } else {
                    buffer.append(NSAttributedString(string: code, attributes: [
                        .font: monoFont,
                        .foregroundColor: UIColor.label,
                        .backgroundColor: UIColor.secondarySystemFill
                    ]))
                }
            case .link(let target, let label, let alias, let usesWikilink, let traits):
                let presentation = resolveLinkPresentation(target)
                let display = LinkPresentationTitle.resolve(
                    presentation: presentation,
                    usesWikilink: usesWikilink,
                    alias: alias,
                    label: label,
                    target: target
                )
                let struck = isStrikethrough || traits.contains(.strikethrough)
                let runFont = fontWithTraits(baseFont, traits: traits)
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: runFont,
                    .foregroundColor: struck ? UIColor.secondaryLabel : UIColor(accentColor)
                ]
                if struck {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attrs[.strikethroughColor] = UIColor.secondaryLabel
                }
                if let url = Self.encodeURL(scheme: Self.linkScheme, payload: target) {
                    attrs[.link] = url
                }
                switch presentation?.icon {
                case .text(let emoji):
                    buffer.append(NSAttributedString(string: "\(emoji)\u{2009}\(display)", attributes: attrs))
                case .systemSymbol, .image:
                    flushBuffer()
                    runs.append(.link(
                        icon: presentation?.icon,
                        text: AttributedString(NSAttributedString(string: display, attributes: attrs)),
                        fontPointSize: runFont.pointSize,
                        isStrikethrough: struck
                    ))
                case nil:
                    buffer.append(NSAttributedString(string: display, attributes: attrs))
                }
            case .mention(let displayText, let traits):
                let struck = isStrikethrough || traits.contains(.strikethrough)
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: fontWithTraits(baseFont, traits: traits),
                    .foregroundColor: struck ? UIColor.secondaryLabel : UIColor(accentColor)
                ]
                if struck {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attrs[.strikethroughColor] = UIColor.secondaryLabel
                }
                buffer.append(NSAttributedString(string: displayText, attributes: attrs))
            case .hashtag(let tag, let displayText, let traits):
                let struck = isStrikethrough || traits.contains(.strikethrough)
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: fontWithTraits(baseFont, traits: traits),
                    .foregroundColor: struck ? UIColor.secondaryLabel : HashtagColor.foreground(for: tag)
                ]
                if struck {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attrs[.strikethroughColor] = UIColor.secondaryLabel
                }
                if onOpenTag != nil, let url = Self.encodeURL(scheme: Self.tagScheme, payload: tag) {
                    attrs[.link] = url
                }
                buffer.append(NSAttributedString(string: displayText, attributes: attrs))
            case .softBreak:
                var attrs: [NSAttributedString.Key: Any] = [.font: baseFont]
                if isStrikethrough {
                    attrs[.foregroundColor] = UIColor.secondaryLabel
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attrs[.strikethroughColor] = UIColor.secondaryLabel
                }
                buffer.append(NSAttributedString(string: " ", attributes: attrs))
            case .lineBreak:
                var attrs: [NSAttributedString.Key: Any] = [.font: baseFont]
                if isStrikethrough {
                    attrs[.foregroundColor] = UIColor.secondaryLabel
                }
                buffer.append(NSAttributedString(string: "\n", attributes: attrs))
            }
        }
        flushBuffer()
        return runs
    }

    private func fontWithTraits(_ base: UIFont, traits: MarkdownInlineTraits) -> UIFont {
        var symbolic: UIFontDescriptor.SymbolicTraits = base.fontDescriptor.symbolicTraits
        if traits.contains(.bold) { symbolic.insert(.traitBold) }
        if traits.contains(.italic) { symbolic.insert(.traitItalic) }
        guard let desc = base.fontDescriptor.withSymbolicTraits(symbolic) else { return base }
        return UIFont(descriptor: desc, size: base.pointSize)
    }

    private static func encodeURL(scheme: String, payload: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "v", value: payload)]
        return components.url
    }

    private static func decodePayload(from url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "v" })?
            .value
    }
}

/// Shared unfocused text renderer for checklist rows across editable notes, Todo views, and inline Todo views.
struct ChecklistRowTextView: View {
    let content: ChecklistRowContent
    var isStrikethrough: Bool = false
    let appearance: AppearanceSettings
    let accentColor: Color
    let roster: HouseholdRoster?
    var storeID: ObjectIdentifier? = nil
    let sourcePath: String
    let linkMetadataTick: Int
    var linkPresentationRevision: Int = 0
    let resolveLinkPresentation: (String) -> LinkPresentation?
    let onOpenLink: (String) -> Void
    var onOpenTag: ((String) -> Void)? = nil
    var onTapNonLink: (() -> Void)? = nil

    var body: some View {
        switch content {
        case .linkedNoteTitle(let title):
            let text = Text(title)
                .font(AppearanceTypography.swiftUIFont(
                    for: appearance.bodyFont,
                    textStyle: .body,
                    fontSize: appearance.fontSize
                ))
                .foregroundStyle(isStrikethrough ? .secondary : .primary)
                .strikethrough(isStrikethrough)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            if let onTapNonLink {
                text.onTapGesture(perform: onTapNonLink)
            } else {
                text
            }
        case .inlineMarkdown(let markdown):
            MarkdownInlineTextView(
                markdown: markdown,
                textStyle: .body,
                weight: .regular,
                alignment: .leading,
                isStrikethrough: isStrikethrough,
                appearance: appearance,
                accentColor: accentColor,
                roster: roster,
                storeID: storeID,
                sourcePath: sourcePath,
                linkMetadataTick: linkMetadataTick,
                linkPresentationRevision: linkPresentationRevision,
                resolveLinkPresentation: resolveLinkPresentation,
                onOpenLink: onOpenLink,
                onOpenTag: onOpenTag,
                onTapNonLink: onTapNonLink
            )
        }
    }
}

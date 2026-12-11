import SwiftUI
import UIKit

/// Deterministic 18-slot hashtag palette matching Opensidian's `colored-hashtags` plugin
/// so identical hashtags share the same WCAG AA (>= 4.5:1) color across both apps.
enum HashtagColor {
    static let paletteSize = 18

    private struct SlotSpec {
        let hue: Double
        let lightSat: Double
        let lightLum: Double
        let darkSat: Double
        let darkLum: Double
        let solidSat: Double
        let solidLum: Double
    }

    // Exact HSL palette from plugins-opensidian/colored-hashtags/styles.css.
    private static let palette: [SlotSpec] = [
        SlotSpec(hue: 350, lightSat: 74, lightLum: 38, darkSat: 78, darkLum: 76, solidSat: 68, solidLum: 42),
        SlotSpec(hue:  10, lightSat: 74, lightLum: 36, darkSat: 78, darkLum: 74, solidSat: 68, solidLum: 41),
        SlotSpec(hue:  24, lightSat: 74, lightLum: 34, darkSat: 78, darkLum: 72, solidSat: 68, solidLum: 38),
        SlotSpec(hue:  36, lightSat: 74, lightLum: 31, darkSat: 78, darkLum: 70, solidSat: 68, solidLum: 35),
        SlotSpec(hue:  48, lightSat: 74, lightLum: 28, darkSat: 78, darkLum: 68, solidSat: 68, solidLum: 32),
        SlotSpec(hue:  78, lightSat: 74, lightLum: 25, darkSat: 78, darkLum: 68, solidSat: 68, solidLum: 29),
        SlotSpec(hue: 122, lightSat: 74, lightLum: 26, darkSat: 78, darkLum: 69, solidSat: 68, solidLum: 30),
        SlotSpec(hue: 150, lightSat: 74, lightLum: 27, darkSat: 78, darkLum: 68, solidSat: 68, solidLum: 30),
        SlotSpec(hue: 172, lightSat: 74, lightLum: 25, darkSat: 78, darkLum: 68, solidSat: 68, solidLum: 29),
        SlotSpec(hue: 192, lightSat: 74, lightLum: 28, darkSat: 78, darkLum: 70, solidSat: 68, solidLum: 32),
        SlotSpec(hue: 208, lightSat: 74, lightLum: 32, darkSat: 78, darkLum: 72, solidSat: 68, solidLum: 36),
        SlotSpec(hue: 224, lightSat: 74, lightLum: 38, darkSat: 78, darkLum: 75, solidSat: 68, solidLum: 44),
        SlotSpec(hue: 244, lightSat: 74, lightLum: 42, darkSat: 78, darkLum: 78, solidSat: 68, solidLum: 48),
        SlotSpec(hue: 264, lightSat: 74, lightLum: 42, darkSat: 78, darkLum: 78, solidSat: 68, solidLum: 47),
        SlotSpec(hue: 284, lightSat: 74, lightLum: 39, darkSat: 78, darkLum: 76, solidSat: 68, solidLum: 44),
        SlotSpec(hue: 308, lightSat: 74, lightLum: 36, darkSat: 78, darkLum: 75, solidSat: 68, solidLum: 41),
        SlotSpec(hue: 330, lightSat: 74, lightLum: 38, darkSat: 78, darkLum: 76, solidSat: 68, solidLum: 42),
        SlotSpec(hue: 214, lightSat: 28, lightLum: 33, darkSat: 32, darkLum: 74, solidSat: 28, solidLum: 38),
    ]

    private static let foregroundColors: [UIColor] = palette.map { spec in
        let light = hslToUIColor(h: spec.hue, s: spec.lightSat, l: spec.lightLum)
        let dark = hslToUIColor(h: spec.hue, s: spec.darkSat, l: spec.darkLum)
        return UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        }
    }

    private static let solidUIColors: [UIColor] = palette.map { spec in
        hslToUIColor(h: spec.hue, s: spec.solidSat, l: spec.solidLum)
    }

    static func normalize(_ raw: String) -> String {
        var tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if tag.hasPrefix("#") {
            tag.removeFirst()
        }
        tag = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !tag.isEmpty else { return "" }
        return tag
    }

    static func hash(_ normalized: String) -> UInt32 {
        var h: UInt32 = 0x811c9dc5
        for unit in normalized.utf16 {
            h ^= UInt32(unit)
            h &*= 0x01000193
        }
        h ^= h >> 16
        h &*= 0x85ebca6b
        h ^= h >> 13
        h &*= 0xc2b2ae35
        h ^= h >> 16
        return h
    }

    static func slot(for rawTag: String) -> Int {
        let normalized = normalize(rawTag)
        guard !normalized.isEmpty else { return 0 }
        return Int(hash(normalized) % UInt32(paletteSize))
    }

    static func foreground(forSlot slot: Int) -> UIColor {
        let clamped = ((slot % paletteSize) + paletteSize) % paletteSize
        return foregroundColors[clamped]
    }

    static func solidUIColor(forSlot slot: Int) -> UIColor {
        let clamped = ((slot % paletteSize) + paletteSize) % paletteSize
        return solidUIColors[clamped]
    }

    static func foreground(for tag: String) -> UIColor {
        foreground(forSlot: slot(for: tag))
    }

    static func color(for tag: String) -> Color {
        Color(foreground(for: tag))
    }

    static func solidColor(for tag: String) -> Color {
        Color(solidUIColor(forSlot: slot(for: tag)))
    }

    static func attributedList(_ tags: [String]) -> AttributedString {
        var result = AttributedString()
        for (index, tag) in tags.enumerated() {
            if index > 0 {
                result.append(AttributedString(" "))
            }
            let display = tag.hasPrefix("#") ? tag : "#\(tag)"
            var segment = AttributedString(display)
            segment.foregroundColor = color(for: tag)
            result.append(segment)
        }
        return result
    }

    /// Converts CSS HSL (h in 0..<360, s/l in 0...100) to sRGB UIColor.
    private static func hslToUIColor(h: Double, s: Double, l: Double) -> UIColor {
        let sat = s / 100.0
        let lum = l / 100.0
        let c = (1.0 - abs(2.0 * lum - 1.0)) * sat
        let hp = h.truncatingRemainder(dividingBy: 360.0) / 60.0
        let x = c * (1.0 - abs(hp.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let (r1, g1, b1): (Double, Double, Double)
        switch hp {
        case ..<1: (r1, g1, b1) = (c, x, 0)
        case ..<2: (r1, g1, b1) = (x, c, 0)
        case ..<3: (r1, g1, b1) = (0, c, x)
        case ..<4: (r1, g1, b1) = (0, x, c)
        case ..<5: (r1, g1, b1) = (x, 0, c)
        default:   (r1, g1, b1) = (c, 0, x)
        }
        let m = lum - c / 2.0
        return UIColor(red: r1 + m, green: g1 + m, blue: b1 + m, alpha: 1.0)
    }
}

private final class InlinePhotoButton: UIButton {}

@MainActor
final class MarkdownTextView: UITextView {
    var boldCommand: (() -> Void)?
    var bulletCommand: (() -> Void)?
    var checklistCommand: (() -> Void)?
    var indentCommand: (() -> Void)?
    var outdentCommand: (() -> Void)?
    var onSmartPaste: ((String) -> Bool)?
    var isOutlineMode = false
    var interactiveOverlayViews: [UIView] = []
    var shouldBlockTextViewTapAt: ((CGPoint) -> Bool)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        for overlay in interactiveOverlayViews.reversed() where !overlay.isHidden && overlay.alpha > 0.01 && overlay.isDescendant(of: self) {
            let converted = convert(point, to: overlay)
            if let hit = overlay.hitTest(converted, with: event) {
                return hit
            }
        }
        return super.hitTest(point, with: event)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UITapGestureRecognizer || gestureRecognizer is UILongPressGestureRecognizer {
            let locationInSelf = gestureRecognizer.location(in: self)
            if hitTest(locationInSelf, with: nil) is InlinePhotoButton {
                return false
            }
            for overlay in interactiveOverlayViews where !overlay.isHidden && overlay.superview != nil {
                let point = gestureRecognizer.location(in: overlay)
                if overlay.bounds.contains(point) {
                    return false
                }
            }
            if gestureRecognizer is UITapGestureRecognizer,
               gestureRecognizer.view === self,
               gestureRecognizer.name != "spiti-mac-link-tap",
               shouldBlockTextViewTapAt?(locationInSelf) == true {
                return false
            }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    override func touchesShouldCancel(in view: UIView) -> Bool {
        view is InlinePhotoButton || super.touchesShouldCancel(in: view)
    }

    override func caretRect(for position: UITextPosition) -> CGRect {
        var rect = super.caretRect(for: position)
        guard !rect.isNull, !rect.isInfinite else { return rect }

        let fallbackFont = (typingAttributes[.font] as? UIFont)
            ?? font
            ?? UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)

        let length = textStorage.length
        let rawOffset = offset(from: beginningOfDocument, to: position)
        guard rawOffset >= 0, rawOffset <= length else {
            rect.size.height = ceil(fallbackFont.lineHeight)
            return rect
        }

        if length == 0 {
            rect.origin.y = textContainerInset.top
            rect.size.height = ceil(fallbackFont.lineHeight)
            return rect
        }

        let nsText = textStorage.string as NSString
        let isAtTrailingEmptyLine = rawOffset == length
            && (nsText.character(at: length - 1) == 0x0A || nsText.character(at: length - 1) == 0x0D)
        if isAtTrailingEmptyLine {
            let extra = layoutManager.extraLineFragmentRect
            if !extra.isEmpty {
                rect.origin.y = extra.minY + textContainerInset.top
            }
            rect.size.height = ceil(fallbackFont.lineHeight)
            return rect
        }

        // Measure the visible character on the same line (not trailing '\n' on a non-empty line)
        // so caret height & baseline match the line's font without extending into line/paragraph spacing.
        let charIndex: Int
        if rawOffset == length {
            charIndex = max(0, length - 1)
        } else {
            let ch = nsText.character(at: rawOffset)
            let isNewline = (ch == 0x0A || ch == 0x0D)
            if isNewline && rawOffset > 0 {
                let prev = nsText.character(at: rawOffset - 1)
                let prevIsNewline = (prev == 0x0A || prev == 0x0D)
                charIndex = prevIsNewline ? rawOffset : (rawOffset - 1)
            } else {
                charIndex = rawOffset
            }
        }

        let resolvedFont = (textStorage.attribute(.font, at: charIndex, effectiveRange: nil) as? UIFont)
            ?? fallbackFont

        let glyphCount = layoutManager.numberOfGlyphs
        if glyphCount > 0 {
            let glyphIndex = min(layoutManager.glyphIndexForCharacter(at: charIndex), glyphCount - 1)
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            if !fragment.isEmpty {
                let ch = nsText.character(at: charIndex)
                let isNewlineGlyph = (ch == 0x0A || ch == 0x0D)
                let lineTop: CGFloat
                if !isNewlineGlyph {
                    let glyphLocation = layoutManager.location(forGlyphAt: glyphIndex)
                    if glyphLocation.y > 0 {
                        lineTop = max(
                            fragment.minY + textContainerInset.top,
                            fragment.minY + glyphLocation.y - resolvedFont.ascender + textContainerInset.top
                        )
                    } else {
                        lineTop = fragment.minY + textContainerInset.top
                    }
                } else {
                    lineTop = fragment.minY + textContainerInset.top
                }
                rect.origin.y = lineTop
                rect.size.height = ceil(resolvedFont.lineHeight)
                return rect
            }
        }

        rect.size.height = ceil(resolvedFont.lineHeight)
        return rect
    }

    override var keyCommands: [UIKeyCommand]? {
        guard isEditable else { return super.keyCommands }
        var commands = (super.keyCommands ?? []) + [
            UIKeyCommand(title: "Bold", action: #selector(formatBold), input: "b", modifierFlags: .command),
            UIKeyCommand(title: "Bulleted List", action: #selector(formatBullets), input: "8", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Checklist", action: #selector(formatChecklist), input: "7", modifierFlags: [.command, .shift]),
        ]
        if isOutlineMode {
            let tab = UIKeyCommand(title: "Indent", action: #selector(formatIndent), input: "\t", modifierFlags: [])
            tab.wantsPriorityOverSystemBehavior = true
            let shiftTab = UIKeyCommand(title: "Outdent", action: #selector(formatOutdent), input: "\t", modifierFlags: .shift)
            shiftTab.wantsPriorityOverSystemBehavior = true
            commands.append(contentsOf: [
                tab,
                shiftTab,
                UIKeyCommand(title: "Indent", action: #selector(formatIndent), input: "]", modifierFlags: .command),
                UIKeyCommand(title: "Outdent", action: #selector(formatOutdent), input: "[", modifierFlags: .command),
            ])
        }
        return commands
    }

    override func paste(_ sender: Any?) {
        if isEditable,
           let text = UIPasteboard.general.string ?? UIPasteboard.general.url?.absoluteString,
           onSmartPaste?(text) == true {
            return
        }
        super.paste(sender)
    }

    @objc private func formatBold() { boldCommand?() }
    @objc private func formatBullets() { bulletCommand?() }
    @objc private func formatChecklist() { checklistCommand?() }
    @objc private func formatIndent() { indentCommand?() }
    @objc private func formatOutdent() { outdentCommand?() }
}

// MARK: - Background HTML Title Fetcher for Smart URL Paste

enum URLTitleFetcher {
    private static let maxBytes = 65_536

    private final class RedirectGuardDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            if let nextURL = request.url, SmartURLPaste.isPublicFetchableURL(nextURL) {
                completionHandler(request)
            } else {
                completionHandler(nil)
            }
        }
    }

    static func fetchTitle(for url: URL) async -> String? {
        guard SmartURLPaste.isPublicFetchableURL(url) else { return nil }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 4
        config.waitsForConnectivity = false
        config.httpAdditionalHeaders = [
            "Accept": "text/html,application/xhtml+xml",
        ]

        let delegate = RedirectGuardDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 4
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")

        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                return nil
            }
            if let finalURL = http.url, !SmartURLPaste.isPublicFetchableURL(finalURL) {
                return nil
            }

            let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
            let isExplicitHTML = contentType.contains("text/html") || contentType.contains("application/xhtml+xml")
            if !contentType.isEmpty && !isExplicitHTML {
                let isDefinitelyNonHTML = contentType.hasPrefix("image/")
                    || contentType.hasPrefix("video/")
                    || contentType.hasPrefix("audio/")
                    || contentType.contains("application/pdf")
                    || contentType.contains("application/json")
                    || contentType.contains("application/octet-stream")
                    || contentType.contains("application/zip")
                if isDefinitelyNonHTML {
                    return nil
                }
            }

            var data = Data()
            data.reserveCapacity(16_384)
            for try await byte in bytes {
                data.append(byte)
                if data.count >= maxBytes {
                    break
                }
            }

            guard !data.isEmpty else { return nil }
            let html = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
            guard let html else { return nil }

            if !isExplicitHTML {
                let lowered = html.lowercased()
                guard lowered.contains("<title") || lowered.contains("og:title") || lowered.contains("twitter:title") else {
                    return nil
                }
            }

            return SmartURLPaste.extractHTMLTitle(from: html)
        } catch {
            return nil
        }
    }
}

// MARK: - Single-File Markdown Presentation (TextKit 1 NSLayoutManager)

@MainActor
final class MarkdownPresentation: NSObject, @preconcurrency NSLayoutManagerDelegate {
    struct LinkSpan: Equatable {
        let fullRange: NSRange
        let labelRange: NSRange
        let target: String
        let isExternal: Bool
        let lineLocation: Int
    }

    struct ImageSpan: Equatable {
        let fullRange: NSRange
        let lineRange: NSRange
        let alt: String
        let target: String
        let resolvedAssetPath: String?
        let displayHeight: CGFloat
    }

    struct WidgetSpan: Equatable {
        let block: EmbeddedWidgetBlock
        let displayHeight: CGFloat
    }

    enum ParsedLink {
        case noteOrExternal(sourcePath: String, target: String, isExternal: Bool)
        case tag(String)
        case todo(TodoViewLaunch)
        case calendar(CalendarViewLaunch)
    }

    struct ViewLinkBadge {
        let symbolName: String
        let label: String?
        let isBare: Bool
    }

    struct LinkedPreview: Equatable {
        let short: String?
        let description: String?
        let checklistFallback: String?
    }

    struct LinkedPreviewLabel {
        enum Kind: String {
            case short = "linked-short-description"
            case description = "linked-description"
            case checklistFallback = "checklist-linked-preview"

            var textStyle: UIFont.TextStyle { self == .short ? .footnote : .subheadline }
        }

        let kind: Kind
        let text: String
        let frame: CGRect
        var inline = false
    }

    private(set) var linkedPreviewLabels: [LinkedPreviewLabel] = []
    private var lastLinkedPreviews: [Int: LinkedPreview] = [:]
    private struct PreviewSpacing: Equatable {
        let lastCharacter: Int
        let height: CGFloat
    }

    private var linkedPreviewSpacing: [Int: PreviewSpacing] = [:]

    private(set) var document = NoteMarkdown("")
    private(set) var linkSpans: [LinkSpan] = []
    private(set) var todoLinkSpans: [TodoLinkSpan] = []
    private(set) var calendarLinkSpans: [CalendarLinkSpan] = []
    private(set) var linkIcons: [Int: String] = [:]
    private(set) var todoLinkIcons: [Int: ViewLinkBadge] = [:]
    private(set) var imageSpans: [ImageSpan] = []
    private(set) var widgetSpans: [WidgetSpan] = []
    private var hidden = IndexSet()
    private var hiddenProseIndentSpans: [NSRange] = []
    private var lastFont: UIFont?
    private var lastFocusedListLine: Int?
    private var lastSourcePath: String = ""
    private var lastAssetTick: Int = -1
    private var lastLayoutWidth: CGFloat = 0
    private var lastIconsByPath: [String: String] = [:]
    private var lastIsOutlineMode = false
    private var lastEditingWidgetLocation: Int?
    private var lastEditingTodoLinkLocation: Int?
    private var lastWidgetHeights: [Int: CGFloat] = [:]
    private var lastTitleLeadingIndent: CGFloat = 0
    private var lastTitleBottomSpacing: CGFloat = 10

    static let linkColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.48, green: 0.68, blue: 1.0, alpha: 1)
            : UIColor(red: 0.16, green: 0.25, blue: 0.72, alpha: 1)
    }

    static let secondaryTextColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.72, alpha: 1) : UIColor(white: 0.36, alpha: 1)
    }

    static func bulletPointSize(for font: UIFont) -> CGFloat {
        min(18, max(8, round(font.pointSize * 0.46)))
    }

    static func gutterWidth(for kind: NoteMarkdown.ListKind, font: UIFont) -> CGFloat {
        switch kind {
        case .bullet:
            return max(24, round(bulletPointSize(for: font) * 2.1))
        case .checklist:
            #if targetEnvironment(macCatalyst)
            return max(22, ceil(font.pointSize * 1.55))
            #else
            return max(34, ceil(font.pointSize * 1.85))
            #endif
        case .ordered:
            return max(26, ceil(font.pointSize * 1.6))
        }
    }

    static func indentWidth(for level: Int) -> CGFloat {
        CGFloat(min(max(0, level), 6)) * 22
    }

    static func makeLinkURL(sourcePath: String, target: String, isExternal: Bool) -> URL? {
        if isExternal, let url = URL(string: target) {
            return url
        }
        var components = URLComponents()
        components.scheme = "spiti-note-link"
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "source", value: sourcePath),
            URLQueryItem(name: "target", value: target),
        ]
        return components.url
    }

    static func parseLinkURL(_ url: URL) -> (sourcePath: String, target: String, isExternal: Bool)? {
        if url.scheme == "spiti-note-link" {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let items = components.queryItems,
                  let source = items.first(where: { $0.name == "source" })?.value,
                  let target = items.first(where: { $0.name == "target" })?.value else {
                return nil
            }
            return (source, target, false)
        }
        return ("", url.absoluteString, true)
    }

    static func makeTagURL(_ tag: String) -> URL? {
        var components = URLComponents()
        components.scheme = "spiti-note-tag"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "tag", value: tag)]
        return components.url
    }

    static func parseURL(_ url: URL) -> ParsedLink? {
        if let todoLaunch = TodoLinkParser.parseURL(url) {
            return .todo(todoLaunch)
        }
        if let calendarLaunch = CalendarLinkParser.parseURL(url) {
            return .calendar(calendarLaunch)
        }
        if url.scheme == "spiti-note-tag" {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let tag = components.queryItems?.first(where: { $0.name == "tag" })?.value,
                  !tag.isEmpty else { return nil }
            return .tag(tag)
        }
        if let link = parseLinkURL(url) {
            return .noteOrExternal(sourcePath: link.sourcePath, target: link.target, isExternal: link.isExternal)
        }
        return nil
    }

    static func imageLayoutWidth(in textView: UITextView) -> CGFloat {
        let inset = textView.textContainerInset
        return max(0, textView.bounds.width - inset.left - inset.right)
    }

    func needsImageLayout(in textView: UITextView) -> Bool {
        !imageSpans.isEmpty && Self.imageLayoutWidth(in: textView) != lastLayoutWidth
    }

    func needsLinkedPreviewLayout(in textView: UITextView) -> Bool {
        !lastLinkedPreviews.isEmpty && Self.imageLayoutWidth(in: textView) != lastLayoutWidth
    }

    func update(
        _ textView: UITextView,
        sourcePath: String,
        focusedListLine: Int?,
        iconsByPath: [String: String] = [:],
        linkedPreviews: [Int: LinkedPreview] = [:],
        assetTick: Int = 0,
        imageProvider: ((String) -> UIImage?)? = nil,
        isOutlineMode: Bool = false,
        focusedSelection: NSRange? = nil,
        widgetHeights: [Int: CGFloat] = [:],
        titleLeadingIndent: CGFloat = 0,
        titleBottomSpacing: CGFloat = 10,
        blocks: [MarkdownBlock]? = nil,
        widgets: [EmbeddedWidgetBlock]? = nil
    ) {
        guard textView.markedTextRange == nil else { return }
        let text = textView.text ?? ""
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: textView.traitCollection)
        let titleFont = Self.boldFont(for: .title1, compatibleWith: textView.traitCollection)
        let availableWidth = Self.imageLayoutWidth(in: textView)
        let changed = !document.source.utf16Equals(text)

        let allWidgets = isOutlineMode ? [] : (widgets ?? EmbeddedWidgetParser.parse(text))
        let editingWidgetLocation: Int? = {
            guard let sel = focusedSelection else { return nil }
            return allWidgets.first(where: {
                sel.location >= $0.fullRange.location && sel.location <= NSMaxRange($0.fullRange)
            })?.fullRange.location
        }()

        let fencedCodeRanges = (blocks ?? MarkdownBlocks.parse(text))
            .filter { $0.kind == .codeBlock }
            .map(\.rawRange)
        if changed { document = NoteMarkdown(text) }
        let excludedForLinks = document.mentionSpans.map(\.range) + document.codeSpans.map(\.range)
            + fencedCodeRanges + allWidgets.map(\.fullRange)
        let rawTodoLinks = isOutlineMode ? [] : TodoLinkParser.spans(in: text, excluding: excludedForLinks)
        let rawCalendarLinks = isOutlineMode ? [] : CalendarLinkParser.spans(in: text, excluding: excludedForLinks)
        let editingTodoLinkLocation: Int? = {
            guard let sel = focusedSelection else { return nil }
            if let loc = rawTodoLinks.first(where: {
                sel.location > $0.fullRange.location && sel.location < NSMaxRange($0.fullRange)
            })?.fullRange.location {
                return loc
            }
            return rawCalendarLinks.first(where: {
                sel.location > $0.fullRange.location && sel.location < NSMaxRange($0.fullRange)
            })?.fullRange.location
        }()

        let fontChanged = lastFont != font
        let widgetHeightsChanged = lastWidgetHeights != widgetHeights
        let titleLayoutChanged = abs(lastTitleLeadingIndent - titleLeadingIndent) > 0.5
            || abs(lastTitleBottomSpacing - titleBottomSpacing) > 0.5
        let previewsChanged = lastLinkedPreviews != linkedPreviews
            || (!linkedPreviews.isEmpty && lastLayoutWidth != availableWidth)
        guard changed || fontChanged || previewsChanged || lastFocusedListLine != focusedListLine || lastSourcePath != sourcePath || lastAssetTick != assetTick || lastIconsByPath != iconsByPath || lastIsOutlineMode != isOutlineMode || lastEditingWidgetLocation != editingWidgetLocation || lastEditingTodoLinkLocation != editingTodoLinkLocation || widgetHeightsChanged || titleLayoutChanged || needsImageLayout(in: textView) else {
            updateTypingAttributes(in: textView, bodyFont: font, titleFont: titleFont)
            return
        }
        lastFont = font
        lastLinkedPreviews = linkedPreviews
        linkedPreviewLabels = []
        lastFocusedListLine = focusedListLine
        lastSourcePath = sourcePath
        lastAssetTick = assetTick
        lastLayoutWidth = availableWidth
        lastIconsByPath = iconsByPath
        lastIsOutlineMode = isOutlineMode
        lastEditingWidgetLocation = editingWidgetLocation
        lastEditingTodoLinkLocation = editingTodoLinkLocation
        lastWidgetHeights = widgetHeights
        lastTitleLeadingIndent = titleLeadingIndent
        lastTitleBottomSpacing = titleBottomSpacing

        let nsText = text as NSString
        var renderedWidgets: [WidgetSpan] = []
        var editingWidgets: [EmbeddedWidgetBlock] = []
        for block in allWidgets {
            if editingWidgetLocation == block.fullRange.location {
                editingWidgets.append(block)
            } else {
                let height = widgetHeights[block.fullRange.location] ?? 108
                renderedWidgets.append(WidgetSpan(block: block, displayHeight: height))
            }
        }
        widgetSpans = renderedWidgets

        let detectedTodoLinks = rawTodoLinks
        todoLinkSpans = detectedTodoLinks
        let detectedCalendarLinks = rawCalendarLinks
        calendarLinkSpans = detectedCalendarLinks

        let detectedImages: [ImageSpan] = document.imageSpans.map { img in
            let resolved = WorkspacePath.resolveAssetLink(img.target, from: sourcePath)
            let displayHeight: CGFloat
            if let resolved, let image = imageProvider?(resolved), image.size.width > 0, image.size.height > 0 {
                let ratio = image.size.height / image.size.width
                displayHeight = max(44, ceil(availableWidth * ratio))
            } else {
                displayHeight = 140
            }
            return ImageSpan(
                fullRange: img.fullRange,
                lineRange: img.lineRange,
                alt: img.alt,
                target: img.target,
                resolvedAssetPath: resolved,
                displayHeight: displayHeight
            )
        }
        imageSpans = detectedImages

        let detectedLinks: [LinkSpan] = document.linkSpans.map { link in
            LinkSpan(
                fullRange: link.fullRange,
                labelRange: link.labelRange,
                target: link.target,
                isExternal: link.isExternal,
                lineLocation: link.lineLocation
            )
        }
        linkSpans = detectedLinks
        linkIcons = isOutlineMode ? [:] : Dictionary(detectedLinks.compactMap { link -> (Int, String)? in
            guard let path = WorkspacePath.resolveLink(link.target, from: sourcePath),
                  let emoji = iconsByPath[path.lowercased()] else { return nil }
            return (link.fullRange.location, emoji)
        }, uniquingKeysWith: { first, _ in first })

        var suppressed = IndexSet()
        for span in document.boldSpans + document.italicSpans + document.mentionSpans {
            let label = span.range(at: 1)
            suppressed.insert(integersIn: span.range.location..<label.location)
            suppressed.insert(integersIn: NSMaxRange(label)..<NSMaxRange(span.range))
        }
        for image in imageSpans {
            // Keep 1 leading character (`!`) as invisible anchor so layoutManager keeps a line fragment for the image card.
            if image.fullRange.length > 1 {
                suppressed.insert(integersIn: (image.fullRange.location + 1)..<NSMaxRange(image.fullRange))
            }
        }
        for widget in widgetSpans {
            // Keep 1 leading character (opening fence) as invisible anchor so layoutManager reserves a line fragment for the hosted widget card.
            if widget.block.fullRange.length > 1 {
                suppressed.insert(integersIn: (widget.block.fullRange.location + 1)..<NSMaxRange(widget.block.fullRange))
            }
        }
        var activeTodoIcons: [Int: ViewLinkBadge] = [:]
        for todoLink in todoLinkSpans {
            if editingTodoLinkLocation == todoLink.fullRange.location {
                continue
            }
            if let labelRange = todoLink.labelRange {
                // Keep first `[` as checklist icon anchor; suppress `[[todo:<query>|` remainder and trailing `]]`.
                activeTodoIcons[todoLink.fullRange.location] = ViewLinkBadge(symbolName: "checklist", label: nil, isBare: false)
                if labelRange.location > todoLink.fullRange.location + 1 {
                    suppressed.insert(integersIn: (todoLink.fullRange.location + 1)..<labelRange.location)
                }
                if NSMaxRange(labelRange) < NSMaxRange(todoLink.fullRange) {
                    suppressed.insert(integersIn: NSMaxRange(labelRange)..<NSMaxRange(todoLink.fullRange))
                }
            } else {
                // Bare [[todo:]] — keep first `[` as anchor for icon + "Todos" drawn in gutter, suppress rest.
                activeTodoIcons[todoLink.fullRange.location] = ViewLinkBadge(symbolName: "checklist", label: todoLink.displayLabel, isBare: true)
                if todoLink.fullRange.length > 1 {
                    suppressed.insert(integersIn: (todoLink.fullRange.location + 1)..<NSMaxRange(todoLink.fullRange))
                }
            }
        }
        for calLink in calendarLinkSpans {
            if editingTodoLinkLocation == calLink.fullRange.location {
                continue
            }
            if let labelRange = calLink.labelRange {
                activeTodoIcons[calLink.fullRange.location] = ViewLinkBadge(symbolName: "calendar", label: nil, isBare: false)
                if labelRange.location > calLink.fullRange.location + 1 {
                    suppressed.insert(integersIn: (calLink.fullRange.location + 1)..<labelRange.location)
                }
                if NSMaxRange(labelRange) < NSMaxRange(calLink.fullRange) {
                    suppressed.insert(integersIn: NSMaxRange(labelRange)..<NSMaxRange(calLink.fullRange))
                }
            } else {
                activeTodoIcons[calLink.fullRange.location] = ViewLinkBadge(symbolName: "calendar", label: calLink.displayLabel, isBare: true)
                if calLink.fullRange.length > 1 {
                    suppressed.insert(integersIn: (calLink.fullRange.location + 1)..<NSMaxRange(calLink.fullRange))
                }
            }
        }
        todoLinkIcons = activeTodoIcons
        for link in linkSpans {
            if link.labelRange.location > link.fullRange.location {
                // An icon uses the existing opening bracket as its layout anchor.
                let start = link.fullRange.location + (linkIcons[link.fullRange.location] == nil ? 0 : 1)
                suppressed.insert(integersIn: start..<link.labelRange.location)
            }
            if NSMaxRange(link.labelRange) < NSMaxRange(link.fullRange) {
                suppressed.insert(integersIn: NSMaxRange(link.labelRange)..<NSMaxRange(link.fullRange))
            }
        }
        for heading in document.headings {
            suppressed.insert(integersIn: heading.marker.location..<NSMaxRange(heading.marker))
        }
        for item in document.listItems {
            switch item.kind {
            case .bullet, .checklist:
                suppressed.insert(integersIn: item.line.location..<NSMaxRange(item.prefix))
                if item.content.length == 0 {
                    suppressed.remove(item.marker.location)
                }
            case .ordered:
                if item.indent.length > 0 {
                    suppressed.insert(integersIn: item.indent.location..<NSMaxRange(item.indent))
                }
            }
        }

        // In Outline Mode, visually indent continuation prose lines beneath bullets and hide their raw leading spaces.
        var proseIndents: [(lineRange: NSRange, indentRange: NSRange, level: Int)] = []
        if isOutlineMode && nsText.length > 0 {
            let listLineLocations = Set(document.listItems.map(\.line.location))
            let headingLineLocations = Set(document.headings.map(\.line.location))
            var offset = 0
            while offset < nsText.length {
                var lineEnd = 0
                var contentsEnd = 0
                nsText.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
                let lineRange = NSRange(location: offset, length: max(0, lineEnd - offset))
                if !listLineLocations.contains(offset), !headingLineLocations.contains(offset) {
                    let rawLine = nsText.substring(with: NSRange(location: offset, length: max(0, contentsEnd - offset)))
                    let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty {
                        let cols = PageOutlineEngine.leadingColumns(of: rawLine)
                        if cols >= 2 {
                            var wsUTF16 = 0
                            for unit in rawLine.utf16 {
                                if unit == 0x20 || unit == 0x09 { wsUTF16 += 1 } else { break }
                            }
                            if wsUTF16 > 0 {
                                let indentRange = NSRange(location: offset, length: wsUTF16)
                                suppressed.insert(integersIn: indentRange.location..<NSMaxRange(indentRange))
                                proseIndents.append((lineRange: lineRange, indentRange: indentRange, level: cols / 2))
                            }
                        }
                    }
                }
                if lineEnd <= offset { break }
                offset = lineEnd
            }
        }
        hiddenProseIndentSpans = proseIndents.map(\.indentRange)

        let hiddenChanged = hidden != suppressed
        hidden = suppressed

        let storage = textView.textStorage
        let full = NSRange(location: 0, length: storage.length)
        if storage.length > 0 {
            let monoBody = UIFont.monospacedSystemFont(ofSize: max(13, font.pointSize * 0.92), weight: .regular)
            let bodyParagraph = NSMutableParagraphStyle()
            bodyParagraph.lineSpacing = 4
            bodyParagraph.paragraphSpacing = 6

            storage.beginEditing()
            storage.addAttributes([
                .font: font,
                .foregroundColor: UIColor.label,
                .paragraphStyle: bodyParagraph,
            ], range: full)
            storage.removeAttribute(.kern, range: full)
            storage.removeAttribute(.strikethroughStyle, range: full)
            storage.removeAttribute(.strikethroughColor, range: full)
            storage.removeAttribute(.backgroundColor, range: full)
            storage.removeAttribute(.underlineStyle, range: full)
            storage.removeAttribute(.link, range: full)

            for heading in document.headings where NSMaxRange(heading.line) <= storage.length {
                let headingStyle: UIFont.TextStyle
                switch heading.level {
                case 1: headingStyle = .title1
                case 2: headingStyle = .title2
                default: headingStyle = .title3
                }
                let headingFont = Self.boldFont(for: headingStyle, compatibleWith: textView.traitCollection)
                let headingParagraph = NSMutableParagraphStyle()
                headingParagraph.lineSpacing = 3
                headingParagraph.paragraphSpacing = 8
                storage.addAttributes([
                    .font: headingFont,
                    .paragraphStyle: headingParagraph,
                ], range: heading.line)
            }

            if let titleRange = document.leadingTitleRange, NSMaxRange(titleRange) <= storage.length {
                let titleParagraph = NSMutableParagraphStyle()
                titleParagraph.lineSpacing = 3
                titleParagraph.paragraphSpacing = titleBottomSpacing
                titleParagraph.firstLineHeadIndent = titleLeadingIndent
                titleParagraph.headIndent = titleLeadingIndent
                storage.addAttributes([
                    .font: titleFont,
                    .paragraphStyle: titleParagraph,
                ], range: titleRange)
            }

            for span in document.boldSpans where NSMaxRange(span.range) <= storage.length {
                let target = span.range(at: 1)
                let base = storage.attribute(.font, at: target.location, effectiveRange: nil) as? UIFont ?? font
                storage.addAttribute(.font, value: Self.fontWithTraits(.traitBold, base: base), range: target)
            }
            for span in document.italicSpans where NSMaxRange(span.range) <= storage.length {
                let target = span.range(at: 1)
                let base = storage.attribute(.font, at: target.location, effectiveRange: nil) as? UIFont ?? font
                storage.addAttribute(.font, value: Self.fontWithTraits(.traitItalic, base: base), range: target)
            }
            for span in document.codeSpans where NSMaxRange(span.range) <= storage.length {
                storage.addAttributes([
                    .font: monoBody,
                    .backgroundColor: UIColor.tertiarySystemFill,
                ], range: span.range)
            }
            for span in document.mentionSpans where NSMaxRange(span.range) <= storage.length {
                storage.addAttribute(.foregroundColor, value: UIColor.spitiAccent, range: span.range(at: 1))
            }

            for item in document.listItems where NSMaxRange(item.line) <= storage.length {
                let indent = Self.indentWidth(for: item.indentLevel)
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 4
                paragraph.paragraphSpacing = 8
                paragraph.firstLineHeadIndent = indent
                // Reserve space on the far right when the cursor is on this list item so text never overlaps the right caret.
                if focusedListLine == item.line.location {
                    paragraph.tailIndent = -36
                }

                switch item.kind {
                case .bullet, .checklist:
                    let gutter = Self.gutterWidth(for: item.kind, font: font)
                    paragraph.headIndent = indent + gutter
                    if item.content.length > 0 {
                        paragraph.firstLineHeadIndent = paragraph.headIndent
                    }
                    storage.addAttribute(.paragraphStyle, value: paragraph, range: item.line)
                    if item.content.length == 0 {
                        let anchor = NSRange(location: item.marker.location, length: 1)
                        let marker = document.source.substring(with: anchor) as NSString
                        let width = marker.size(withAttributes: [.font: font]).width
                        storage.addAttributes([.foregroundColor: UIColor.clear, .kern: gutter - width], range: anchor)
                    }

                    if case .checklist(true) = item.kind, item.content.length > 0 {
                        storage.addAttributes([
                            .foregroundColor: Self.secondaryTextColor,
                            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                            .strikethroughColor: UIColor.tertiaryLabel,
                        ], range: item.content)
                    }

                case .ordered:
                    let prefixString = document.source.substring(with: item.prefix) as NSString
                    let prefixWidth = max(Self.gutterWidth(for: item.kind, font: font),
                                          ceil(prefixString.size(withAttributes: [.font: font]).width))
                    paragraph.headIndent = indent + prefixWidth
                    storage.addAttribute(.paragraphStyle, value: paragraph, range: item.line)
                    storage.addAttribute(.foregroundColor, value: Self.secondaryTextColor, range: item.marker)
                }
            }

            for prose in proseIndents where NSMaxRange(prose.lineRange) <= storage.length {
                let visualIndent = Self.indentWidth(for: max(0, prose.level - 1)) + Self.gutterWidth(for: .bullet, font: font)
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 4
                paragraph.paragraphSpacing = 6
                paragraph.firstLineHeadIndent = visualIndent
                paragraph.headIndent = visualIndent
                storage.addAttribute(.paragraphStyle, value: paragraph, range: prose.lineRange)
            }

            if !isOutlineMode {
                for link in linkSpans where NSMaxRange(link.labelRange) <= storage.length {
                    if let emoji = linkIcons[link.fullRange.location] {
                        let location = link.fullRange.location
                        let face = storage.attribute(.font, at: location, effectiveRange: nil) as? UIFont ?? font
                        let width = ((emoji + " ") as NSString).size(withAttributes: [.font: face]).width
                        let bracketWidth = ("[" as NSString).size(withAttributes: [.font: face]).width
                        storage.addAttributes([.foregroundColor: UIColor.clear, .kern: width - bracketWidth],
                                              range: NSRange(location: location, length: 1))
                    }
                    let isCheckedItem: Bool = {
                        guard let item = document.listItems.first(where: { $0.line.location == link.lineLocation }),
                              case .checklist(true) = item.kind else { return false }
                        return true
                    }()
                    if let url = Self.makeLinkURL(sourcePath: sourcePath, target: link.target, isExternal: link.isExternal) {
                        storage.addAttribute(.link, value: url, range: link.labelRange)
                    }
                    if !isCheckedItem {
                        storage.addAttributes([
                            .foregroundColor: Self.linkColor,
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                        ], range: link.labelRange)
                    }
                }

                for todoLink in todoLinkSpans where NSMaxRange(todoLink.fullRange) <= storage.length {
                    if editingTodoLinkLocation == todoLink.fullRange.location {
                        storage.addAttributes([
                            .font: monoBody,
                            .foregroundColor: Self.linkColor,
                            .backgroundColor: UIColor.tertiarySystemFill,
                        ], range: todoLink.fullRange)
                        continue
                    }
                    let url = TodoLinkParser.makeURL(rawQuery: todoLink.rawQuery, label: todoLink.labelRange != nil ? todoLink.displayLabel : nil)
                    let anchorLoc = todoLink.fullRange.location
                    let face = storage.attribute(.font, at: anchorLoc, effectiveRange: nil) as? UIFont ?? font
                    let bracketWidth = ("[" as NSString).size(withAttributes: [.font: face]).width
                    let iconLeadWidth = ceil(face.pointSize * 1.25)

                    if let labelRange = todoLink.labelRange, NSMaxRange(labelRange) <= storage.length {
                        storage.addAttributes([
                            .foregroundColor: UIColor.clear,
                            .kern: max(0, iconLeadWidth - bracketWidth),
                        ], range: NSRange(location: anchorLoc, length: 1))
                        if let url {
                            storage.addAttribute(.link, value: url, range: labelRange)
                        }
                        storage.addAttributes([
                            .foregroundColor: Self.linkColor,
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                        ], range: labelRange)
                    } else {
                        let labelWidth = (todoLink.displayLabel as NSString).size(withAttributes: [.font: face]).width
                        let totalWidth = iconLeadWidth + labelWidth
                        storage.addAttributes([
                            .foregroundColor: UIColor.clear,
                            .kern: max(0, totalWidth - bracketWidth),
                        ], range: NSRange(location: anchorLoc, length: 1))
                        if let url {
                            storage.addAttribute(.link, value: url, range: NSRange(location: anchorLoc, length: 1))
                        }
                    }
                }

                for calLink in calendarLinkSpans where NSMaxRange(calLink.fullRange) <= storage.length {
                    if editingTodoLinkLocation == calLink.fullRange.location {
                        storage.addAttributes([
                            .font: monoBody,
                            .foregroundColor: Self.linkColor,
                            .backgroundColor: UIColor.tertiarySystemFill,
                        ], range: calLink.fullRange)
                        continue
                    }
                    let url = CalendarLinkParser.makeURL(rawQuery: calLink.rawQuery, label: calLink.labelRange != nil ? calLink.displayLabel : nil)
                    let anchorLoc = calLink.fullRange.location
                    let face = storage.attribute(.font, at: anchorLoc, effectiveRange: nil) as? UIFont ?? font
                    let bracketWidth = ("[" as NSString).size(withAttributes: [.font: face]).width
                    let iconLeadWidth = ceil(face.pointSize * 1.25)

                    if let labelRange = calLink.labelRange, NSMaxRange(labelRange) <= storage.length {
                        storage.addAttributes([
                            .foregroundColor: UIColor.clear,
                            .kern: max(0, iconLeadWidth - bracketWidth),
                        ], range: NSRange(location: anchorLoc, length: 1))
                        if let url {
                            storage.addAttribute(.link, value: url, range: labelRange)
                        }
                        storage.addAttributes([
                            .foregroundColor: Self.linkColor,
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                        ], range: labelRange)
                    } else {
                        let labelWidth = (calLink.displayLabel as NSString).size(withAttributes: [.font: face]).width
                        let totalWidth = iconLeadWidth + labelWidth
                        storage.addAttributes([
                            .foregroundColor: UIColor.clear,
                            .kern: max(0, totalWidth - bracketWidth),
                        ], range: NSRange(location: anchorLoc, length: 1))
                        if let url {
                            storage.addAttribute(.link, value: url, range: NSRange(location: anchorLoc, length: 1))
                        }
                    }
                }
            }

            // Style inline #hashtags across the note body and make them tappable to filter/search.
            for (tagRange, tag) in WorkspaceHashtags.spans(in: text) where NSMaxRange(tagRange) <= storage.length {
                let overlapsLink = linkSpans.contains { NSIntersectionRange($0.fullRange, tagRange).length > 0 }
                let overlapsTodo = todoLinkSpans.contains { NSIntersectionRange($0.fullRange, tagRange).length > 0 }
                    || calendarLinkSpans.contains { NSIntersectionRange($0.fullRange, tagRange).length > 0 }
                let overlapsImg = imageSpans.contains { NSIntersectionRange($0.fullRange, tagRange).length > 0 }
                let overlapsWidget = allWidgets.contains { NSIntersectionRange($0.fullRange, tagRange).length > 0 }
                let overlapsFenced = fencedCodeRanges.contains { NSIntersectionRange($0, tagRange).length > 0 }
                guard !overlapsLink, !overlapsTodo, !overlapsImg, !overlapsWidget, !overlapsFenced else { continue }
                if !isOutlineMode, let url = Self.makeTagURL(tag) {
                    storage.addAttribute(.link, value: url, range: tagRange)
                }
                let base = storage.attribute(.font, at: tagRange.location, effectiveRange: nil) as? UIFont ?? font
                storage.addAttributes([
                    .foregroundColor: HashtagColor.foreground(for: tag),
                    .font: Self.fontWithTraits(.traitBold, base: base),
                ], range: tagRange)
            }

            // Style source-mode embedded widgets cleanly as editable monospace code blocks.
            for block in editingWidgets where NSMaxRange(block.fullRange) <= storage.length {
                storage.addAttributes([
                    .font: monoBody,
                    .foregroundColor: UIColor.label,
                    .backgroundColor: UIColor.tertiarySystemFill,
                ], range: block.fullRange)
            }

            // Reserve vertical layout space for rendered embedded widgets without mutating UTF-16 text.
            // Apply spacing only on the anchor first line; collapse any subsequent suppressed lines so multi-line fences reserve exact 1x height.
            for widget in widgetSpans where NSMaxRange(widget.block.lineRange) <= storage.length {
                let firstLineRange = nsText.lineRange(for: NSRange(location: widget.block.fullRange.location, length: 0))
                let anchorRange = NSIntersectionRange(firstLineRange, widget.block.lineRange)
                let firstParagraph = NSMutableParagraphStyle()
                firstParagraph.paragraphSpacingBefore = 4
                firstParagraph.paragraphSpacing = max(4, widget.displayHeight - font.lineHeight + 8)
                storage.addAttributes([
                    .foregroundColor: UIColor.clear,
                    .paragraphStyle: firstParagraph,
                ], range: anchorRange)

                let tailStart = NSMaxRange(anchorRange)
                let tailEnd = NSMaxRange(widget.block.lineRange)
                if tailStart < tailEnd {
                    let collapsedParagraph = NSMutableParagraphStyle()
                    collapsedParagraph.lineSpacing = 0
                    collapsedParagraph.paragraphSpacing = 0
                    collapsedParagraph.paragraphSpacingBefore = 0
                    collapsedParagraph.minimumLineHeight = 0.01
                    collapsedParagraph.maximumLineHeight = 0.01
                    storage.addAttributes([
                        .foregroundColor: UIColor.clear,
                        .paragraphStyle: collapsedParagraph,
                    ], range: NSRange(location: tailStart, length: tailEnd - tailStart))
                }
            }

            // Reserve vertical layout space for inline Markdown images without mutating UTF-16 text.
            for img in imageSpans where NSMaxRange(img.lineRange) <= storage.length {
                let paragraph = NSMutableParagraphStyle()
                paragraph.paragraphSpacingBefore = 6
                paragraph.paragraphSpacing = max(8, img.displayHeight - font.lineHeight + 14)
                storage.addAttributes([
                    .foregroundColor: UIColor.clear,
                    .paragraphStyle: paragraph,
                ], range: img.fullRange)
                storage.addAttribute(.paragraphStyle, value: paragraph, range: img.lineRange)
            }

            storage.endEditing()
            if hiddenChanged {
                textView.layoutManager.invalidateGlyphs(forCharacterRange: full, changeInLength: 0, actualCharacterRange: nil)
                textView.layoutManager.invalidateLayout(forCharacterRange: full, actualCharacterRange: nil)
            } else if fontChanged || widgetHeightsChanged {
                textView.layoutManager.invalidateLayout(forCharacterRange: full, actualCharacterRange: nil)
            }
        }

        // Preserve the explicit link styles applied to each range, including the per-tag color.
        textView.linkTextAttributes = [:]
        layoutLinkedPreviews(linkedPreviews, in: textView)
        updateTypingAttributes(in: textView, bodyFont: font, titleFont: titleFont)
    }

    private func layoutLinkedPreviews(_ previews: [Int: LinkedPreview], in textView: UITextView) {
        let layout = textView.layoutManager
        let container = textView.textContainer
        let storage = textView.textStorage
        let insets = textView.textContainerInset
        let padding = container.lineFragmentPadding
        let right = textView.bounds.width - insets.right - padding
        let traits = textView.traitCollection
        let full = NSRange(location: 0, length: storage.length)
        guard !previews.isEmpty, textView.bounds.width > 0 else {
            if !linkedPreviewSpacing.isEmpty {
                linkedPreviewSpacing.removeAll()
                layout.invalidateLayout(forCharacterRange: full, actualCharacterRange: nil)
            }
            return
        }

        struct Row {
            let item: NoteMarkdown.ListItem
            let glyph: Int
            let labels: [LinkedPreviewLabel]
            let extraSpacing: CGFloat
        }

        layout.ensureLayout(for: container)
        var rows: [Row] = []
        for item in document.listItems {
            guard let preview = previews[item.line.location], item.content.length > 0,
                  NSMaxRange(item.line) <= storage.length,
                  let paragraph = storage.attribute(.paragraphStyle, at: item.line.location, effectiveRange: nil) as? NSParagraphStyle else { continue }
            let glyphs = layout.glyphRange(forCharacterRange: item.content, actualCharacterRange: nil)
            guard let lastGlyph = (glyphs.location..<NSMaxRange(glyphs)).reversed().first(where: {
                !layout.propertyForGlyph(at: $0).contains(.null)
            }) else { continue }
            let leading = min(insets.left + padding + paragraph.headIndent, max(insets.left + padding, right - 64))
            var below: CGFloat = 3
            var labels: [LinkedPreviewLabel] = []

            func add(_ text: String, kind: LinkedPreviewLabel.Kind) {
                let font = UIFont.preferredFont(forTextStyle: kind.textStyle, compatibleWith: traits)
                let metrics: [NSAttributedString.Key: Any] = [.font: font]
                let bodyWidth = max(1, right - leading)
                if kind == .short, !text.contains(where: \.isNewline),
                   !traits.preferredContentSizeCategory.isAccessibilityCategory {
                    let end = layout.lineFragmentUsedRect(forGlyphAt: lastGlyph, effectiveRange: nil).maxX
                    let x = insets.left + end + 8
                    let width = ceil((text as NSString).size(withAttributes: metrics).width)
                    if x + width <= right + min(0, paragraph.tailIndent) {
                        labels.append(.init(kind: kind, text: text,
                                            frame: CGRect(x: x, y: -font.ascender, width: width, height: ceil(font.lineHeight)), inline: true))
                        return
                    }
                }
                let measured = (text as NSString).boundingRect(
                    with: CGSize(width: bodyWidth, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: metrics, context: nil
                )
                let maxHeight = kind == .checklistFallback ? font.lineHeight * 2 : CGFloat.greatestFiniteMagnitude
                let height = ceil(min(maxHeight, max(font.lineHeight, measured.height)))
                labels.append(.init(kind: kind, text: text,
                                    frame: CGRect(x: leading, y: below, width: bodyWidth, height: height)))
                below += height + 2
            }

            if let short = preview.short { add(short, kind: .short) }
            if let description = preview.description { add(description, kind: .description) }
            if let fallback = preview.checklistFallback { add(fallback, kind: .checklistFallback) }
            rows.append(Row(item: item, glyph: lastGlyph, labels: labels, extraSpacing: below == 3 ? 0 : below))
        }

        let spacing = Dictionary(uniqueKeysWithValues: rows.compactMap { row -> (Int, PreviewSpacing)? in
            guard row.extraSpacing > 0 else { return nil }
            let character = layout.characterIndexForGlyph(at: row.glyph)
            return (row.item.line.location, PreviewSpacing(lastCharacter: character, height: row.extraSpacing))
        })
        if linkedPreviewSpacing != spacing {
            linkedPreviewSpacing = spacing
            layout.invalidateLayout(forCharacterRange: full, actualCharacterRange: nil)
            layout.ensureLayout(for: container)
        }

        let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        linkedPreviewLabels = rows.flatMap { row in
            let line = layout.lineFragmentRect(forGlyphAt: row.glyph, effectiveRange: nil)
            let baseline = line.minY + layout.location(forGlyphAt: row.glyph).y
            return row.labels.map { label in
                let frame = label.frame.offsetBy(dx: 0, dy: ceil(baseline - (label.inline ? 0 : body.descender)))
                return LinkedPreviewLabel(kind: label.kind, text: label.text, frame: frame)
            }
        }
    }

    func isSynchronized(with text: String) -> Bool {
        document.source.utf16Equals(text)
    }

    func normalizedSelection(_ selection: NSRange) -> NSRange {
        guard selection.length == 0 else { return selection }
        let base = document.normalizedSelection(selection)
        guard base.length == 0 else { return base }
        let loc = base.location
        if let indent = hiddenProseIndentSpans.first(where: { loc >= $0.location && loc < NSMaxRange($0) }) {
            return NSRange(location: NSMaxRange(indent), length: 0)
        }
        return base
    }

    var deletionContext: NoteMarkdown.DeletionContext {
        let renderedWidgets = widgetSpans.map {
            NoteMarkdown.DeletionContext.WidgetRange(fullRange: $0.block.fullRange, lineRange: $0.block.lineRange)
        }
        let renderedTodos = (todoLinkSpans
            .filter { lastEditingTodoLinkLocation != $0.fullRange.location }
            .map(\.fullRange))
            + (calendarLinkSpans
                .filter { lastEditingTodoLinkLocation != $0.fullRange.location }
                .map(\.fullRange))
        return NoteMarkdown.DeletionContext(
            renderedWidgetRanges: renderedWidgets,
            renderedTodoLinkRanges: renderedTodos,
            hiddenProseIndentRanges: hiddenProseIndentSpans
        )
    }

    func editForChange(in range: NSRange, replacementText text: String, currentSelection: NSRange) -> MarkdownEdit? {
        document.editForChange(
            in: range,
            replacementText: text,
            currentSelection: currentSelection,
            context: deletionContext
        )
    }

    func updateTypingAttributes(in textView: UITextView, bodyFont: UIFont? = nil, titleFont: UIFont? = nil) {
        let font = bodyFont ?? UIFont.preferredFont(forTextStyle: .body, compatibleWith: textView.traitCollection)
        let title = titleFont ?? Self.boldFont(for: .title1, compatibleWith: textView.traitCollection)
        let selection = textView.selectedRange
        let isEmpty = (textView.text ?? "").isEmpty

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.paragraphSpacing = 6

        if isEmpty {
            let titleParagraph = NSMutableParagraphStyle()
            titleParagraph.lineSpacing = 3
            titleParagraph.paragraphSpacing = lastTitleBottomSpacing
            titleParagraph.firstLineHeadIndent = lastTitleLeadingIndent
            titleParagraph.headIndent = lastTitleLeadingIndent
            textView.typingAttributes = [
                .font: title,
                .foregroundColor: UIColor.label,
                .paragraphStyle: titleParagraph,
            ]
            return
        }

        if let titleRange = document.leadingTitleRange,
           selection.location >= titleRange.location && selection.location <= NSMaxRange(titleRange) {
            let titleParagraph = NSMutableParagraphStyle()
            titleParagraph.lineSpacing = 3
            titleParagraph.paragraphSpacing = lastTitleBottomSpacing
            titleParagraph.firstLineHeadIndent = lastTitleLeadingIndent
            titleParagraph.headIndent = lastTitleLeadingIndent
            textView.typingAttributes = [
                .font: title,
                .foregroundColor: UIColor.label,
                .paragraphStyle: titleParagraph,
            ]
            return
        }

        let formats = document.activeFormats(at: selection)
        let activeFont = formats.isBold ? Self.fontWithTraits(.traitBold, base: font) : font
        textView.typingAttributes = [
            .font: activeFont,
            .foregroundColor: UIColor.label,
            .paragraphStyle: paragraph,
        ]
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<CGRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<CGRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphRange: NSRange
    ) -> Bool {
        guard !linkedPreviewSpacing.isEmpty, glyphRange.length > 0 else { return false }
        let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        guard characters.location < document.source.length else { return false }
        let line = document.source.lineRange(for: NSRange(location: characters.location, length: 0))
        guard let spacing = linkedPreviewSpacing[line.location],
              NSLocationInRange(spacing.lastCharacter, characters) else { return false }
        // Extend only the last wrapped fragment and keep the link's glyphs on their original baseline.
        lineFragmentRect.pointee.size.height += spacing.height
        lineFragmentUsedRect.pointee.size.height += spacing.height
        return true
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes: UnsafePointer<Int>, font: UIFont, forGlyphRange range: NSRange) -> Int {
        guard !hidden.isEmpty else { return 0 }
        var modified = Array(UnsafeBufferPointer(start: properties, count: range.length))
        var changed = false
        for offset in 0..<range.length where hidden.contains(characterIndexes[offset]) {
            modified[offset].insert(.null)
            changed = true
        }
        guard changed else { return 0 }
        modified.withUnsafeBufferPointer {
            if let properties = $0.baseAddress {
                layoutManager.setGlyphs(glyphs, properties: properties, characterIndexes: characterIndexes,
                                        font: font, forGlyphRange: range)
            }
        }
        return range.length
    }

    private static func boldFont(for style: UIFont.TextStyle, compatibleWith traits: UITraitCollection) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        return fontWithTraits(.traitBold, base: base)
    }

    private static func fontWithTraits(_ traits: UIFontDescriptor.SymbolicTraits, base: UIFont) -> UIFont {
        let combined = base.fontDescriptor.symbolicTraits.union(traits)
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(combined) else { return base }
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }
}

// MARK: - Single-TextView Gutter Overlay (Bullets, Checkboxes, Focused Right Caret, Drop Line)

@MainActor
final class MarkdownGutter: UIView {
    struct ListLineHit {
        let lineLocation: Int
        let blockIndex: Int
        let displayText: String
        let markerRect: CGRect
        let lineRect: CGRect
        let textStartX: CGFloat
    }

    var onToggleChecklist: ((Int) -> Void)?
    var onTapFocusedCaret: ((Int) -> Void)?
    var onTapImage: ((String, String) -> Void)?

    private var checkboxButtons: [Int: UIButton] = [:]
    private var imageCardButtons: [Int: UIButton] = [:]
    private var imageCardPaths: [Int: (path: String, alt: String)] = [:]
    private let trailingCaretButton = UIButton(type: .custom)
    private var activeCaretLineLocation: Int?
    private var bulletMarkers: [(center: CGPoint, isLinked: Bool)] = []
    private(set) var visibleListHits: [ListLineHit] = []

    private var cachedBulletSize: CGFloat = 0
    private var cachedBulletImage: UIImage?
    private var cachedCheckSize: CGFloat = 0
    private var cachedCheckedImage: UIImage?
    private var cachedUncheckedImage: UIImage?
    private var cachedCaretSize: CGFloat = 0
    private var cachedCaretImage: UIImage?
    private let haptic = UISelectionFeedbackGenerator()
    private let dropIndicator = UIView()

    private static let uncheckedTint = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.65, alpha: 1) : UIColor(white: 0.42, alpha: 1)
    }

    init() {
        super.init(frame: .zero)
        isOpaque = false
        clipsToBounds = true
        isAccessibilityElement = false

        trailingCaretButton.tintColor = MarkdownPresentation.secondaryTextColor
        trailingCaretButton.isHidden = true
        trailingCaretButton.accessibilityIdentifier = "list-item-caret"
        trailingCaretButton.addAction(UIAction { [weak self] _ in
            guard let self, let lineLoc = self.activeCaretLineLocation else { return }
            self.haptic.selectionChanged()
            self.onTapFocusedCaret?(lineLoc)
        }, for: .touchUpInside)
        addSubview(trailingCaretButton)

        dropIndicator.backgroundColor = .spitiAccent
        dropIndicator.layer.cornerRadius = 1.5
        dropIndicator.isHidden = true
        dropIndicator.isUserInteractionEnabled = false
        addSubview(dropIndicator)
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    func showDropIndicator(atY y: CGFloat, leadingX: CGFloat) {
        let width = max(40, bounds.width - leadingX - 20)
        dropIndicator.frame = CGRect(x: leadingX, y: y - 1.5, width: width, height: 3)
        dropIndicator.isHidden = false
        bringSubviewToFront(dropIndicator)
    }

    func hideDropIndicator() {
        dropIndicator.isHidden = true
    }

    func hitTestListGutter(at pointInSelf: CGPoint) -> ListLineHit? {
        visibleListHits.first { hit in
            pointInSelf.y >= hit.lineRect.minY - 6
                && pointInSelf.y <= hit.lineRect.maxY + 6
                && pointInSelf.x < hit.textStartX
        }
    }

    private var visibleLinkIcons: [(emoji: String, origin: CGPoint, font: UIFont)] = []
    private var visibleTodoBadges: [(origin: CGPoint, font: UIFont, symbolName: String, bareLabel: String?)] = []

    func update(
        document: NoteMarkdown,
        blocks: [MarkdownBlock],
        linkIcons: [Int: String],
        todoLinkIcons: [Int: MarkdownPresentation.ViewLinkBadge] = [:],
        imageSpans: [MarkdownPresentation.ImageSpan] = [],
        imageProvider: ((String) -> UIImage?)? = nil,
        focusedListLine: Int?,
        in textView: UITextView,
        isOutlineMode: Bool = false,
        isReadOnly: Bool = false
    ) {
        var visibleCheckboxes: Set<Int> = []
        var visibleImages: Set<Int> = []
        bulletMarkers.removeAll()
        visibleListHits.removeAll()
        visibleLinkIcons.removeAll()
        visibleTodoBadges.removeAll()
        var foundCaretTarget = false

        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: textView.traitCollection)
        ensureSymbolImages(for: font)

        let blockByLineLoc: [Int: (index: Int, block: MarkdownBlock)] = Dictionary(
            blocks.enumerated().map { ($0.element.rawRange.location, ($0.offset, $0.element)) },
            uniquingKeysWith: { first, _ in first }
        )

        if (!document.listItems.isEmpty || !linkIcons.isEmpty || !todoLinkIcons.isEmpty) && !textView.bounds.isEmpty {
            let layout = textView.layoutManager
            let container = textView.textContainer
            let inset = textView.textContainerInset
            layout.ensureLayout(for: container)

            let visibleBounds = textView.bounds.offsetBy(dx: -inset.left, dy: -inset.top)
            let glyphs = layout.glyphRange(forBoundingRect: visibleBounds, in: container)
            let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)

            for (location, emoji) in linkIcons where NSLocationInRange(location, characters) {
                let glyph = layout.glyphIndexForCharacter(at: location)
                guard glyph < layout.numberOfGlyphs else { continue }
                let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let glyphOrigin = layout.location(forGlyphAt: glyph)
                let face = textView.textStorage.attribute(.font, at: location, effectiveRange: nil) as? UIFont ?? font
                let origin = CGPoint(x: fragment.minX + glyphOrigin.x + inset.left,
                                     y: fragment.minY + glyphOrigin.y + inset.top - face.ascender)
                visibleLinkIcons.append((emoji, textView.convert(origin, to: self), face))
            }

            for (location, badge) in todoLinkIcons where NSLocationInRange(location, characters) {
                let glyph = layout.glyphIndexForCharacter(at: location)
                guard glyph < layout.numberOfGlyphs else { continue }
                let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let glyphOrigin = layout.location(forGlyphAt: glyph)
                let face = textView.textStorage.attribute(.font, at: location, effectiveRange: nil) as? UIFont ?? font
                let origin = CGPoint(x: fragment.minX + glyphOrigin.x + inset.left,
                                     y: fragment.minY + glyphOrigin.y + inset.top - face.ascender)
                visibleTodoBadges.append((textView.convert(origin, to: self), face, badge.symbolName, badge.isBare ? badge.label : nil))
            }

            for item in document.listItems where NSIntersectionRange(item.line, characters).length > 0 {
                let glyphIndex: Int
                if item.content.length == 0 {
                    glyphIndex = layout.glyphIndexForCharacter(at: item.marker.location)
                } else {
                    let content = layout.glyphRange(forCharacterRange: item.content, actualCharacterRange: nil)
                    guard let firstVisibleGlyph = (content.location..<NSMaxRange(content)).first(where: {
                        !layout.propertyForGlyph(at: $0).contains(.null)
                    }) else { continue }
                    glyphIndex = firstVisibleGlyph
                }
                guard glyphIndex < layout.numberOfGlyphs else { continue }
                let lineRect = layout.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
                let indent = MarkdownPresentation.indentWidth(for: item.indentLevel)
                let markerStartX = inset.left + container.lineFragmentPadding + indent
                let gutterWidth = MarkdownPresentation.gutterWidth(for: item.kind, font: font)
                let textStartX = markerStartX + gutterWidth

                let opticalCenterY = lineRect.minY + font.ascender - font.capHeight * 0.46
                let lineOriginInSelf = textView.convert(CGPoint(x: 0, y: lineRect.minY + inset.top), to: self)
                let overlayLineRect = CGRect(x: 0, y: lineOriginInSelf.y, width: bounds.width, height: lineRect.height)

                let matchedBlock = blockByLineLoc[item.line.location]
                let displayLabel = matchedBlock?.block.displayText ?? item.label
                let isLinked = !isOutlineMode && (matchedBlock?.block.linkTarget != nil)

                if let matchedBlock {
                    visibleListHits.append(ListLineHit(
                        lineLocation: item.line.location,
                        blockIndex: matchedBlock.index,
                        displayText: displayLabel,
                        markerRect: CGRect(x: markerStartX, y: lineOriginInSelf.y, width: gutterWidth, height: lineRect.height),
                        lineRect: overlayLineRect,
                        textStartX: textStartX
                    ))
                }

                // Far-right `>` caret on the focused bullet or checkbox item when it has text (hidden in Outline Mode).
                let isBulletOrChecklist: Bool = {
                    switch item.kind {
                    case .bullet, .checklist: return true
                    case .ordered: return false
                    }
                }()
                if !isOutlineMode,
                   !isReadOnly,
                   isBulletOrChecklist,
                   focusedListLine == item.line.location,
                   !displayLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let centerY = textView.convert(CGPoint(x: 0, y: opticalCenterY + inset.top), to: self).y
                    let hitSize: CGFloat = 44
                    let caretFrame = CGRect(
                        x: bounds.width - hitSize - 4,
                        y: centerY - hitSize / 2,
                        width: hitSize,
                        height: hitSize
                    )
                    if caretFrame.intersects(bounds) {
                        foundCaretTarget = true
                        activeCaretLineLocation = item.line.location
                        if trailingCaretButton.image(for: .normal) !== cachedCaretImage {
                            trailingCaretButton.setImage(cachedCaretImage, for: .normal)
                        }
                        let a11yLabel = "Open \(displayLabel)"
                        if trailingCaretButton.accessibilityLabel != a11yLabel {
                            trailingCaretButton.accessibilityLabel = a11yLabel
                        }
                        if trailingCaretButton.frame != caretFrame {
                            trailingCaretButton.frame = caretFrame
                        }
                        trailingCaretButton.isHidden = false
                    }
                }

                switch item.kind {
                case .bullet:
                    let centerInText = CGPoint(x: markerStartX + gutterWidth * 0.45, y: opticalCenterY + inset.top)
                    let center = textView.convert(centerInText, to: self)
                    if bounds.insetBy(dx: -16, dy: -16).contains(center) {
                        bulletMarkers.append((center: center, isLinked: isLinked))
                    }

                case .checklist(let checked):
                    #if targetEnvironment(macCatalyst)
                    let iconVisualWidth = min(gutterWidth - 4, font.pointSize * 1.15)
                    let hitSize: CGFloat = 28
                    #else
                    let iconVisualWidth = min(gutterWidth - 6, font.pointSize * 1.15)
                    let hitSize: CGFloat = 44
                    #endif
                    let circleCenterX = markerStartX + iconVisualWidth * 0.5
                    let center = textView.convert(CGPoint(x: circleCenterX, y: opticalCenterY + inset.top), to: self)
                    let frame = CGRect(x: center.x - hitSize / 2, y: center.y - hitSize / 2, width: hitSize, height: hitSize)
                    guard frame.intersects(bounds) else { continue }
                    let location = item.marker.location
                    visibleCheckboxes.insert(location)
                    updateCheckboxButton(at: location, in: frame, checked: checked, label: displayLabel, isReadOnly: isReadOnly)

                case .ordered:
                    break
                }
            }
        }

        if !imageSpans.isEmpty && !textView.bounds.isEmpty {
            let layout = textView.layoutManager
            let container = textView.textContainer
            let inset = textView.textContainerInset
            layout.ensureLayout(for: container)
            let cardWidth = MarkdownPresentation.imageLayoutWidth(in: textView)
            for span in imageSpans {
                guard span.fullRange.location < (textView.text as NSString).length else { continue }
                let glyphIndex = layout.glyphIndexForCharacter(at: span.fullRange.location)
                guard glyphIndex < layout.numberOfGlyphs else { continue }
                let lineRect = layout.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
                let frame = CGRect(x: inset.left, y: lineRect.minY + inset.top, width: cardWidth, height: span.displayHeight)
                guard frame.intersects(textView.bounds.insetBy(dx: 0, dy: -40)) else { continue }
                let key = span.fullRange.location
                visibleImages.insert(key)
                let loadedImage = span.resolvedAssetPath.flatMap { imageProvider?($0) }
                updateImageCardButton(
                    at: key,
                    in: frame,
                    textView: textView,
                    image: loadedImage,
                    assetPath: span.resolvedAssetPath ?? span.target,
                    alt: span.alt
                )
            }
        }

        if !foundCaretTarget {
            activeCaretLineLocation = nil
            trailingCaretButton.isHidden = true
        }

        for location in Set(checkboxButtons.keys).subtracting(visibleCheckboxes) {
            checkboxButtons.removeValue(forKey: location)?.removeFromSuperview()
        }
        for location in Set(imageCardButtons.keys).subtracting(visibleImages) {
            imageCardButtons.removeValue(forKey: location)?.removeFromSuperview()
            imageCardPaths.removeValue(forKey: location)
        }

        var elements: [Any] = checkboxButtons.keys.sorted().compactMap { checkboxButtons[$0] }
        if !trailingCaretButton.isHidden {
            elements.append(trailingCaretButton)
        }
        accessibilityElements = elements
        setNeedsDisplay()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if !trailingCaretButton.isHidden && trailingCaretButton.frame.contains(point) {
            return true
        }
        return checkboxButtons.values.contains { $0.isUserInteractionEnabled && $0.frame.contains(point) }
    }

    override func draw(_ rect: CGRect) {
        for icon in visibleLinkIcons {
            (icon.emoji as NSString).draw(at: icon.origin, withAttributes: [.font: icon.font])
        }
        for badge in visibleTodoBadges {
            let symSize = max(12, round(badge.font.pointSize * 0.85))
            if let symbol = UIImage(
                systemName: badge.symbolName,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: symSize, weight: .semibold)
            )?.withTintColor(.spitiAccent, renderingMode: .alwaysOriginal) {
                let yOffset = max(0, (badge.font.lineHeight - symbol.size.height) * 0.45)
                symbol.draw(at: CGPoint(x: badge.origin.x, y: badge.origin.y + yOffset))
            }
            if let bareLabel = badge.bareLabel {
                let leadWidth = ceil(badge.font.pointSize * 1.25)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: badge.font,
                    .foregroundColor: MarkdownPresentation.linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                ]
                (bareLabel as NSString).draw(at: CGPoint(x: badge.origin.x + leadWidth, y: badge.origin.y), withAttributes: attrs)
            }
        }
        if let bulletImage = cachedBulletImage {
            let size = bulletImage.size
            for marker in bulletMarkers {
                let tinted = bulletImage.withTintColor(
                    marker.isLinked ? MarkdownPresentation.linkColor : UIColor.label,
                    renderingMode: .alwaysOriginal
                )
                let origin = CGPoint(x: marker.center.x - size.width / 2, y: marker.center.y - size.height / 2)
                tinted.draw(at: origin)
            }
        }
    }

    private func ensureSymbolImages(for font: UIFont) {
        let bulletSize = MarkdownPresentation.bulletPointSize(for: font)
        if cachedBulletSize != bulletSize || cachedBulletImage == nil {
            cachedBulletSize = bulletSize
            cachedBulletImage = UIImage(systemName: "circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: bulletSize, weight: .regular))
        }
        let checkSize = min(32, round(font.pointSize * 1.12))
        if cachedCheckSize != checkSize || cachedCheckedImage == nil || cachedUncheckedImage == nil {
            cachedCheckSize = checkSize
            cachedUncheckedImage = UIImage(systemName: "circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: checkSize, weight: .regular))?.withRenderingMode(.alwaysTemplate)
            cachedCheckedImage = UIImage(systemName: "checkmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: checkSize, weight: .medium))?.withRenderingMode(.alwaysTemplate)
        }
        let caretSize = min(20, max(13, round(font.pointSize * 0.78)))
        if cachedCaretSize != caretSize || cachedCaretImage == nil {
            cachedCaretSize = caretSize
            cachedCaretImage = UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: caretSize, weight: .semibold))?.withRenderingMode(.alwaysTemplate)
        }
    }

    private func updateCheckboxButton(at location: Int, in rect: CGRect, checked: Bool, label: String, isReadOnly: Bool) {
        let button: UIButton
        if let existing = checkboxButtons[location] {
            button = existing
        } else {
            button = UIButton(type: .custom)
            button.backgroundColor = .clear
            button.addAction(UIAction { [weak self] _ in
                self?.haptic.selectionChanged()
                self?.onToggleChecklist?(location)
            }, for: .touchUpInside)
            addSubview(button)
            checkboxButtons[location] = button
        }
        button.isUserInteractionEnabled = !isReadOnly
        let image = checked ? cachedCheckedImage : cachedUncheckedImage
        if button.image(for: .normal) !== image {
            button.setImage(image, for: .normal)
        }
        button.tintColor = checked ? .spitiAccent : Self.uncheckedTint
        let targetLabel = label.isEmpty ? "Checklist item" : label
        if button.accessibilityLabel != targetLabel { button.accessibilityLabel = targetLabel }
        let targetValue = checked ? "Completed" : "Incomplete"
        if button.accessibilityValue != targetValue { button.accessibilityValue = targetValue }
        let targetHint: String? = isReadOnly ? nil : (checked ? "Marks this item incomplete" : "Marks this item complete")
        if button.accessibilityHint != targetHint { button.accessibilityHint = targetHint }
        button.accessibilityIdentifier = "Checklist item"
        if button.frame != rect { button.frame = rect }
    }

    private func updateImageCardButton(at location: Int, in rect: CGRect, textView: UITextView, image: UIImage?, assetPath: String, alt: String) {
        let button: UIButton
        if let existing = imageCardButtons[location] {
            button = existing
        } else {
            button = InlinePhotoButton(type: .custom)
            button.clipsToBounds = true
            button.layer.borderWidth = 0.5
            button.accessibilityIdentifier = "inline-photo-card"
            button.addAction(UIAction { [weak self] _ in
                guard let self, let info = self.imageCardPaths[location] else { return }
                self.onTapImage?(info.path, info.alt)
            }, for: .touchUpInside)
            // The editor's scroll gesture must receive swipes that begin on a photo.
            textView.addSubview(button)
            imageCardButtons[location] = button
        }
        imageCardPaths[location] = (assetPath, alt)
        button.layer.borderColor = UIColor.separator.cgColor
        button.backgroundColor = .secondarySystemBackground
        if let image {
            button.layer.cornerRadius = 0
            if button.image(for: .normal) !== image {
                button.setImage(image, for: .normal)
            }
            button.imageView?.contentMode = .scaleAspectFit
            button.contentHorizontalAlignment = .fill
            button.contentVerticalAlignment = .fill
        } else {
            button.layer.cornerRadius = 12
            let placeholder = UIImage(systemName: "photo", withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .regular))
            button.setImage(placeholder, for: .normal)
            button.tintColor = MarkdownPresentation.secondaryTextColor
            button.imageView?.contentMode = .center
            button.contentHorizontalAlignment = .center
            button.contentVerticalAlignment = .center
        }
        button.accessibilityLabel = alt.isEmpty ? "Photo" : alt
        button.accessibilityHint = "Opens photo full screen"
        if button.frame != rect {
            button.frame = rect
        }
    }
}

// MARK: - Minimal Keyboard Formatting Bar (Bold, Bullets, Checklist, Photo, Dismiss)

@MainActor
final class MarkdownKeyboard: UIInputView {
    var onBold: (() -> Void)?
    var onBullet: (() -> Void)?
    var onChecklist: (() -> Void)?
    var onOutdent: (() -> Void)?
    var onIndent: (() -> Void)?
    var onInsertPhoto: (() -> Void)?
    var onDismissKeyboard: (() -> Void)?

    private let stack = UIStackView()
    private var lastActiveFormats: NoteMarkdown.ActiveFormats?

    private lazy var boldButton = makeActionButton(symbol: "bold", label: "Bold") { [weak self] in self?.onBold?() }
    private lazy var bulletsButton = makeActionButton(symbol: "list.bullet", label: "Bulleted List") { [weak self] in self?.onBullet?() }
    private lazy var checklistButton = makeActionButton(symbol: "checklist", label: "Checklist") { [weak self] in self?.onChecklist?() }
    private lazy var outdentButton: UIButton = {
        let btn = makeActionButton(symbol: "decrease.indent", label: "Outdent") { [weak self] in self?.onOutdent?() }
        btn.accessibilityIdentifier = "keyboard-outdent"
        btn.accessibilityHint = "Moves line left one level"
        btn.isHidden = true
        return btn
    }()
    private lazy var indentButton: UIButton = {
        let btn = makeActionButton(symbol: "increase.indent", label: "Indent") { [weak self] in self?.onIndent?() }
        btn.accessibilityIdentifier = "keyboard-indent"
        btn.accessibilityHint = "Moves line right one level"
        btn.isHidden = true
        return btn
    }()
    private lazy var photoButton: UIButton = {
        let btn = makeActionButton(symbol: "photo.badge.plus", label: "Insert photo") { [weak self] in self?.onInsertPhoto?() }
        btn.accessibilityIdentifier = "keyboard-insert-photo"
        return btn
    }()
    private lazy var dismissButton = makeActionButton(symbol: "keyboard.chevron.compact.down", label: "Dismiss keyboard") { [weak self] in self?.onDismissKeyboard?() }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 48), inputViewStyle: .keyboard)
        translatesAutoresizingMaskIntoConstraints = true
        autoresizingMask = [.flexibleWidth]

        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 4

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        for view in [boldButton, bulletsButton, checklistButton, outdentButton, indentButton, photoButton, spacer, dismissButton] {
            stack.addArrangedSubview(view)
        }
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    func setOutlineMode(_ enabled: Bool) {
        outdentButton.isHidden = !enabled
        indentButton.isHidden = !enabled
        photoButton.isHidden = enabled
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    private func makeActionButton(symbol: String, label: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
        config.baseForegroundColor = .label
        config.contentInsets = .zero
        let button = UIButton(configuration: config)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = label
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
        ])
        return button
    }

    private func applySelectionStyle(_ button: UIButton, selected: Bool) {
        button.isSelected = selected
        var config = button.configuration ?? UIButton.Configuration.plain()
        config.baseForegroundColor = selected ? .tintColor : .label
        config.background.backgroundColor = selected ? UIColor.tintColor.withAlphaComponent(0.14) : .clear
        config.background.cornerRadius = 8
        button.configuration = config
    }

    func updateActiveFormats(_ formats: NoteMarkdown.ActiveFormats) {
        guard lastActiveFormats != formats else { return }
        lastActiveFormats = formats
        applySelectionStyle(boldButton, selected: formats.isBold)
        applySelectionStyle(bulletsButton, selected: formats.isBullet)
        applySelectionStyle(checklistButton, selected: formats.isChecklist)
    }
}

private extension NSString {
    func utf16Equals(_ text: String) -> Bool { (self as String).utf16.elementsEqual(text.utf16) }
}

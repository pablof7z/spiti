import SpitiExtensionPoints
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Parsed block-level Markdown elements for Mosaico chat messages.
public enum MosaicoMarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case codeBlock(language: String?, code: String)
    case blockquote(String)
    case bulletItem(String)
    case numberedItem(number: String, text: String)
    case divider
}

/// Lightweight, deterministic block-level Markdown parser for chat messages.
public enum MosaicoMarkdownParser {
    public static func parse(_ source: String) -> [MosaicoMarkdownBlock] {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var blocks: [MosaicoMarkdownBlock] = []
        var paragraphBuffer: [String] = []
        var quoteBuffer: [String] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let joined = paragraphBuffer.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.paragraph(joined))
            }
            paragraphBuffer.removeAll()
        }

        func flushQuote() {
            guard !quoteBuffer.isEmpty else { return }
            let joined = quoteBuffer.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.blockquote(joined))
            }
            quoteBuffer.removeAll()
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code block (``` or ~~~)
            if let fence = openingFence(trimmed) {
                flushParagraph()
                flushQuote()
                var codeLines: [String] = []
                index += 1
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(fence.marker) &&
                        candidate.dropFirst(fence.marker.count).allSatisfy({ $0 == fence.char || $0 == " " }) {
                        index += 1
                        break
                    }
                    codeLines.append(lines[index])
                    index += 1
                }
                blocks.append(.codeBlock(language: fence.language, code: codeLines.joined(separator: "\n")))
                continue
            }

            // Blank line separates paragraphs and quotes
            if trimmed.isEmpty {
                flushParagraph()
                flushQuote()
                index += 1
                continue
            }

            // Thematic break
            if isThematicBreak(trimmed) {
                flushParagraph()
                flushQuote()
                blocks.append(.divider)
                index += 1
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                flushParagraph()
                var content = String(trimmed.dropFirst())
                if content.hasPrefix(" ") {
                    content.removeFirst()
                }
                quoteBuffer.append(content)
                index += 1
                continue
            } else {
                flushQuote()
            }

            // ATX Heading (# to ####)
            if let (level, text) = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(.heading(level: level, text: text))
                index += 1
                continue
            }

            // Unordered list item (- , * , + )
            if let itemText = parseBulletItem(trimmed) {
                flushParagraph()
                blocks.append(.bulletItem(itemText))
                index += 1
                continue
            }

            // Ordered list item (1. , 2) )
            if let (num, itemText) = parseNumberedItem(trimmed) {
                flushParagraph()
                blocks.append(.numberedItem(number: num, text: itemText))
                index += 1
                continue
            }

            paragraphBuffer.append(line)
            index += 1
        }

        flushParagraph()
        flushQuote()
        return blocks
    }

    private static func openingFence(_ trimmed: String) -> (marker: String, char: Character, language: String?)? {
        for char: Character in ["`", "~"] {
            let prefix = String(repeating: char, count: 3)
            guard trimmed.hasPrefix(prefix) else { continue }
            var count = 0
            for c in trimmed where c == char {
                count += 1
            }
            let marker = String(trimmed.prefix(while: { $0 == char }))
            let rest = trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
            // Inline triple-backtick on a single line (e.g. ```foo```) is not a fenced block.
            if char == "`" && rest.contains("`") {
                continue
            }
            _ = count
            let lang = rest.isEmpty ? nil : rest.components(separatedBy: .whitespaces).first
            return (marker, char, lang)
        }
        return nil
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        let stripped = trimmed.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3, let first = stripped.first else { return false }
        guard first == "-" || first == "*" || first == "_" else { return false }
        return stripped.allSatisfy { $0 == first }
    }

    private static func parseHeading(_ trimmed: String) -> (Int, String)? {
        let hashes = trimmed.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.first == " " else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (hashes.count, text)
    }

    private static func parseBulletItem(_ trimmed: String) -> String? {
        guard trimmed.count >= 2 else { return nil }
        let first = trimmed.first
        let second = trimmed[trimmed.index(after: trimmed.startIndex)]
        guard (first == "-" || first == "*" || first == "+") && second == " " else { return nil }
        return String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
    }

    private static func parseNumberedItem(_ trimmed: String) -> (String, String)? {
        let digits = trimmed.prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.count <= 4 else { return nil }
        let afterDigits = trimmed.dropFirst(digits.count)
        guard let punct = afterDigits.first, (punct == "." || punct == ")") else { return nil }
        let afterPunct = afterDigits.dropFirst()
        guard afterPunct.first == " " else { return nil }
        let text = afterPunct.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return ("\(digits).", text)
    }
}

/// Inline Markdown + `@mention` / `#channel` styling using Foundation `AttributedString`.
public enum MosaicoMarkdownInline {
    private static let mentionChannelRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_/.])(@[A-Za-z0-9][A-Za-z0-9._-]*|#[A-Za-z][A-Za-z0-9/_-]*)"#,
        options: []
    )

    public static func attributedString(from raw: String, isOnTint: Bool) -> AttributedString {
        var result: AttributedString
        if let parsed = try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            result = parsed
        } else {
            result = AttributedString(raw)
        }

        let codeBg: Color = isOnTint ? Color.white.opacity(0.18) : Color(.tertiarySystemFill)
        let linkColor: Color = isOnTint ? .white : ExtensionTheme.primaryActionTint

        for run in result.runs {
            if let intent = run.inlinePresentationIntent, intent.contains(.code) {
                result[run.range].font = .system(.callout, design: .monospaced)
                result[run.range].backgroundColor = codeBg
            }
            if run.link != nil {
                result[run.range].foregroundColor = linkColor
                result[run.range].underlineStyle = .single
            }
        }

        highlightMentionsAndChannels(in: &result, isOnTint: isOnTint)
        return result
    }

    private static func highlightMentionsAndChannels(in attributed: inout AttributedString, isOnTint: Bool) {
        guard let regex = mentionChannelRegex else { return }
        let plain = String(attributed.characters)
        let nsRange = NSRange(plain.startIndex..<plain.endIndex, in: plain)
        let matches = regex.matches(in: plain, options: [], range: nsRange)
        guard !matches.isEmpty else { return }

        let mentionColor: Color = isOnTint ? .white : ExtensionTheme.primaryActionTint
        for match in matches {
            guard let swiftRange = Range(match.range, in: plain) else { continue }
            guard let lower = AttributedString.Index(swiftRange.lowerBound, within: attributed),
                  let upper = AttributedString.Index(swiftRange.upperBound, within: attributed) else {
                continue
            }
            let attrRange = lower..<upper
            // Skip runs already styled as inline code or links.
            let isCodeOrLink = attributed[attrRange].runs.contains { run in
                run.link != nil || (run.inlinePresentationIntent?.contains(.code) == true)
            }
            guard !isCodeOrLink else { continue }
            attributed[attrRange].foregroundColor = mentionColor
            attributed[attrRange].font = .body.weight(.medium)
        }
    }
}

/// Renders Markdown blocks cleanly inside Mosaico chat bubbles.
public struct MosaicoMarkdownView: View {
    public let markdown: String
    public let isOnTint: Bool

    public init(markdown: String, isOnTint: Bool = false) {
        self.markdown = markdown
        self.isOnTint = isOnTint
    }

    public var body: some View {
        let blocks = MosaicoMarkdownParser.parse(markdown)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: MosaicoMarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(MosaicoMarkdownInline.attributedString(from: text, isOnTint: isOnTint))
                .font(headingFont(for: level))
                .fixedSize(horizontal: false, vertical: true)

        case .paragraph(let text):
            Text(MosaicoMarkdownInline.attributedString(from: text, isOnTint: isOnTint))
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)

        case .blockquote(let text):
            HStack(alignment: .top, spacing: 8) {
                Capsule()
                    .fill(isOnTint ? Color.white.opacity(0.45) : Color.secondary.opacity(0.45))
                    .frame(width: 2.5)
                Text(MosaicoMarkdownInline.attributedString(from: text, isOnTint: isOnTint))
                    .font(.callout)
                    .foregroundStyle(isOnTint ? Color.white.opacity(0.9) : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 1)

        case .bulletItem(let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(isOnTint ? Color.white.opacity(0.8) : Color.secondary)
                Text(MosaicoMarkdownInline.attributedString(from: text, isOnTint: isOnTint))
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 2)

        case .numberedItem(let number, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(number)
                    .font(.callout.monospacedDigit().weight(.medium))
                    .foregroundStyle(isOnTint ? Color.white.opacity(0.8) : Color.secondary)
                Text(MosaicoMarkdownInline.attributedString(from: text, isOnTint: isOnTint))
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 2)

        case .codeBlock(let language, let code):
            MosaicoCodeBlockView(language: language, code: code, isOnTint: isOnTint)

        case .divider:
            Divider()
                .overlay(isOnTint ? Color.white.opacity(0.25) : Color.clear)
                .padding(.vertical, 2)
        }
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: return .headline
        case 2: return .subheadline.weight(.bold)
        default: return .subheadline.weight(.semibold)
        }
    }
}

private struct MosaicoCodeBlockView: View {
    let language: String?
    let code: String
    let isOnTint: Bool
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(.caption2.monospaced().weight(.medium))
                        .foregroundStyle(isOnTint ? Color.white.opacity(0.75) : Color.secondary)
                }
                Spacer()
                Button {
                    #if canImport(UIKit)
                    UIPasteboard.general.string = code
                    #endif
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .labelStyle(.iconOnly)
                        .font(.caption2)
                        .foregroundStyle(isOnTint ? Color.white.opacity(0.8) : Color.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy code")
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.footnote.monospaced())
                    .foregroundStyle(isOnTint ? .white : .primary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isOnTint ? Color.black.opacity(0.22) : Color(.tertiarySystemFill))
        )
    }
}

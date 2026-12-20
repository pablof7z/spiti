import Foundation
import NotesPeer

#if canImport(UIKit)
import SwiftUI
import UIKit

enum HighContrastTint {
    static let accent = Color.spitiAccent

    static let secondaryText = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(white: 0.78, alpha: 1)
        }
        return UIColor(white: 0.30, alpha: 1)
    })

    static let linkText = Color.spitiAccent

    static let overdueText = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 1.0, green: 0.48, blue: 0.46, alpha: 1)
        }
        return UIColor(red: 0.74, green: 0.12, blue: 0.12, alpha: 1)
    })

    static let todayText = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 1.0, green: 0.72, blue: 0.30, alpha: 1)
        }
        return UIColor(red: 0.64, green: 0.34, blue: 0.0, alpha: 1)
    })
}
#endif

enum NoteSyncIndicator: Equatable {
    case none
    case waiting
    case needsAttention

    var label: String? {
        switch self {
        case .none: return nil
        case .waiting: return "Waiting to sync"
        case .needsAttention: return "Needs attention"
        }
    }

    var systemImage: String? {
        switch self {
        case .none: return nil
        case .waiting: return "arrow.up.circle"
        case .needsAttention: return "exclamationmark.triangle.fill"
        }
    }
}

struct NoteSummary: Equatable {
    let title: String
    let preview: String?
    let isUntitled: Bool
    let syncIndicator: NoteSyncIndicator

    private static let backtickFencePattern = try! NSRegularExpression(
        pattern: #"^[ \t]{0,3}(`{3,})([^`\r\n]*)$"#
    )
    private static let tildeFencePattern = try! NSRegularExpression(
        pattern: #"^[ \t]{0,3}(~{3,})([^~\r\n]*)$"#
    )
    private static let horizontalRulePattern = try! NSRegularExpression(
        pattern: #"^(?:[-*_][ \t]*){3,}$|^={3,}$"#
    )
    private static let tableSeparatorPattern = try! NSRegularExpression(
        pattern: #"^\|?[ \t]*:?-{3,}:?(?:[ \t]*\|[ \t]*:?-{3,}:?)*[ \t]*\|?$"#
    )
    private static let referenceDefPattern = try! NSRegularExpression(
        pattern: #"^\[(?:\\.|[^\[\]\r\n])+\]:[ \t]+\S.*$"#
    )
    private static let htmlCommentPattern = try! NSRegularExpression(
        pattern: #"<!--.*?-->"#
    )
    private static let htmlBreakPattern = try! NSRegularExpression(
        pattern: #"<br\s*/?>"#,
        options: .caseInsensitive
    )
    private static let leadingHeadingPattern = try! NSRegularExpression(
        pattern: #"^[ \t]*#{1,6}(?:[ \t]+|$)"#
    )
    private static let trailingHeadingHashesPattern = try! NSRegularExpression(
        pattern: #"[ \t]+#+[ \t]*$"#
    )
    private static let leadingBlockPattern = try! NSRegularExpression(
        pattern: #"^[ \t]*(?:[-+*][ \t]+\[[ xX]\](?:[ \t]+|$)|[-+*](?:[ \t]+|$)|\d+[.)][ \t]+|>[ \t]*)"#
    )
    private static let inlineCodePattern = try! NSRegularExpression(
        pattern: #"(?<!`)(`+)(?!`)([^\r\n]+?)(?<!`)\1(?!`)"#
    )
    private static let inlineImagePattern = try! NSRegularExpression(
        pattern: #"!\[(?:\\.|[^\[\]\r\n])*\]\((?:[^()\r\n]|\([^()\r\n]*\))*\)"#
    )
    private static let referenceImagePattern = try! NSRegularExpression(
        pattern: #"!\[(?:\\.|[^\[\]\r\n])*\]\[[^\[\]\r\n]*\]"#
    )
    private static let inlineLinkPattern = try! NSRegularExpression(
        pattern: #"\[((?:\\.|[^\[\]\r\n])*)\]\((?:[^()\r\n]|\([^()\r\n]*\))*\)"#
    )
    private static let referenceLinkPattern = try! NSRegularExpression(
        pattern: #"\[((?:\\.|[^\[\]\r\n])+)\]\[[^\[\]\r\n]*\]"#
    )
    private static let wikilinkPattern = try! NSRegularExpression(
        pattern: #"\\?\[\\?\[([^\[\]\r\n]+?)\\?\]\\?\]"#
    )
    private static let bareFileLinkPattern = try! NSRegularExpression(
        pattern: #"(?<!\])\[([^\[\]\r\n]+\.md)\](?!\()"#,
        options: .caseInsensitive
    )
    private static let autolinkURLPattern = try! NSRegularExpression(
        pattern: #"<(https?://[^>\s]+)>"#,
        options: .caseInsensitive
    )
    private static let autolinkMailtoPattern = try! NSRegularExpression(
        pattern: #"<mailto:([^>\s]+)>"#,
        options: .caseInsensitive
    )
    private static let boldItalicStarPattern = try! NSRegularExpression(
        pattern: #"\*\*\*(?![\s*])((?:[^*\r\n]|\*(?!\*\*))+?)(?<!\s)\*\*\*"#
    )
    private static let boldItalicUnderscorePattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}_])___(?![\s_])((?:[^_\r\n]|_(?!__))+?)(?<!\s)___(?![\p{L}\p{N}_])"#
    )
    private static let boldPattern = try! NSRegularExpression(
        pattern: #"\*\*(?![\s*])((?:[^*\r\n]|\*(?!\*))+?)(?<!\s)\*\*"#
    )
    private static let boldUnderscorePattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}_])__(?![\s_])((?:[^_\r\n]|_(?!_))+?)(?<!\s)__(?![\p{L}\p{N}_])"#
    )
    private static let italicPattern = try! NSRegularExpression(
        pattern: #"(?<!\*)\*(?![\s*])([^*\r\n]+?)(?<!\s)\*(?!\*)"#
    )
    private static let italicUnderscorePattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}_])_(?![\s_])([^_\r\n]+?)(?<!\s)_(?![\p{L}\p{N}_])"#
    )
    private static let strikePattern = try! NSRegularExpression(
        pattern: #"~~(?![\s~])([^~\r\n]+?)(?<!\s)~~"#
    )
    private static let escapePattern = try! NSRegularExpression(
        pattern: #"\\([\\`*_{}\[\]()#+\-.!~|])"#
    )
    private static let whitespaceCollapsePattern = try! NSRegularExpression(
        pattern: #"[ \t]{2,}"#
    )

    static func codeFenceDelimiter(in line: Substring) -> (char: Character, count: Int, info: String)? {
        let string = String(line)
        let full = NSRange(string.startIndex..., in: string)
        let ns = string as NSString
        if let match = backtickFencePattern.firstMatch(in: string, range: full) {
            let run = ns.substring(with: match.range(at: 1))
            let info = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
            return ("`", run.count, info)
        }
        if let match = tildeFencePattern.firstMatch(in: string, range: full) {
            let run = ns.substring(with: match.range(at: 1))
            let info = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
            return ("~", run.count, info)
        }
        return nil
    }

    static func plainLine(from line: Substring, strippingBlockSyntax: Bool = true) -> String {
        var result = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }

        if strippingBlockSyntax {
            if codeFenceDelimiter(in: Substring(result)) != nil
                || matchesEntire(horizontalRulePattern, in: result)
                || matchesEntire(tableSeparatorPattern, in: result)
                || matchesEntire(referenceDefPattern, in: result) {
                return ""
            }
        }

        let replace: (NSRegularExpression, String) -> Void = { regex, template in
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }

        replace(htmlCommentPattern, "")
        replace(htmlBreakPattern, " ")
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }

        // Strip nested leading block markers (e.g. `> - [ ] item`, `## Heading ##`).
        while strippingBlockSyntax {
            let full = NSRange(result.startIndex..., in: result)
            if let headingMatch = leadingHeadingPattern.firstMatch(in: result, range: full) {
                result = (result as NSString).replacingCharacters(in: headingMatch.range, with: "")
                replace(trailingHeadingHashesPattern, "")
                continue
            }
            if let blockMatch = leadingBlockPattern.firstMatch(in: result, range: full) {
                result = (result as NSString).replacingCharacters(in: blockMatch.range, with: "")
                continue
            }
            break
        }
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }

        // Protect inline code spans so literal punctuation inside backticks is preserved.
        var codeSpans: [String] = []
        result = replacingMatches(of: inlineCodePattern, in: result) { match, ns in
            let content = ns.substring(with: match.range(at: 2))
            let index = codeSpans.count
            codeSpans.append(content)
            return "\u{FFFC}\(index)\u{FFFC}"
        }

        // Strip Markdown images before links so linked images (`[![alt](img)](url)`) leave no brackets.
        replace(inlineImagePattern, "")
        replace(referenceImagePattern, "")

        // Unwrap links, mentions, wikilinks, bare .md file links, and autolinks to readable labels.
        replace(inlineLinkPattern, "$1")
        replace(referenceLinkPattern, "$1")
        result = replacingMatches(of: wikilinkPattern, in: result) { match, ns in
            let inner = ns.substring(with: match.range(at: 1))
            if let pipe = inner.firstIndex(of: "|") {
                return String(inner[inner.index(after: pipe)...]).trimmingCharacters(in: .whitespaces)
            }
            let target = inner.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? inner
            let trimmedTarget = target.trimmingCharacters(in: .whitespaces)
            if trimmedTarget.lowercased().hasSuffix(".md") {
                return WorkspacePath.displayName(for: trimmedTarget)
            }
            return trimmedTarget.split(separator: "/").last.map(String.init) ?? trimmedTarget
        }
        result = replacingMatches(of: bareFileLinkPattern, in: result) { match, ns in
            let target = ns.substring(with: match.range(at: 1))
            return WorkspacePath.displayName(for: target)
        }
        replace(autolinkURLPattern, "$1")
        replace(autolinkMailtoPattern, "$1")

        // Strip inline emphasis and strikethrough.
        replace(boldItalicStarPattern, "$1")
        replace(boldItalicUnderscorePattern, "$1")
        replace(boldPattern, "$1")
        replace(boldUnderscorePattern, "$1")
        replace(italicPattern, "$1")
        replace(italicUnderscorePattern, "$1")
        replace(strikePattern, "$1")

        // Format Markdown table rows (`| A | B |` -> `A · B`).
        if result.hasPrefix("|") && result.hasSuffix("|") && result.count >= 2 {
            let inner = result.dropFirst().dropLast()
            let cells = inner
                .split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            result = cells.joined(separator: " · ")
        }

        replace(escapePattern, "$1")

        for (index, content) in codeSpans.enumerated() {
            result = result.replacingOccurrences(of: "\u{FFFC}\(index)\u{FFFC}", with: content)
        }

        replace(whitespaceCollapsePattern, " ")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func forEachLine(in text: String, _ body: (Substring) -> Bool) {
        var index = text.startIndex
        let end = text.endIndex
        while index < end {
            if let newline = text[index..<end].firstIndex(where: \.isNewline) {
                if !body(text[index..<newline]) { return }
                index = text.index(after: newline)
            } else {
                _ = body(text[index..<end])
                return
            }
        }
    }

    static func plainLines(from markdown: String, limit: Int? = nil) -> [String] {
        if let limit, limit <= 0 { return [] }
        var lines: [String] = []
        if let limit {
            lines.reserveCapacity(limit)
        }
        var openFence: (char: Character, count: Int)?
        forEachLine(in: markdown) { rawLine in
            if let fence = codeFenceDelimiter(in: rawLine) {
                if let current = openFence {
                    if fence.char == current.char && fence.count >= current.count && fence.info.isEmpty {
                        openFence = nil
                    }
                } else {
                    openFence = (fence.char, fence.count)
                }
                return true
            }
            let cleaned = openFence != nil
                ? String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
                : plainLine(from: rawLine)
            if !cleaned.isEmpty {
                lines.append(cleaned)
                if let limit, lines.count >= limit {
                    return false
                }
            }
            return true
        }
        return lines
    }

    static func plainText(from markdown: String) -> String {
        plainLines(from: markdown).joined(separator: "\n")
    }

    private static func matchesEntire(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    private static func replacingMatches(
        of regex: NSRegularExpression,
        in text: String,
        transform: (NSTextCheckingResult, NSString) -> String
    ) -> String {
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            let replacement = transform(match, ns)
            mutable.replaceCharacters(in: match.range, with: replacement)
        }
        return mutable as String
    }

    /// Identify the first nonempty Markdown line as an H1 and preserve its source and body boundary.
    static func leadingTitle(in markdown: String) -> (source: String, rest: Substring, rawLine: Substring)? {
        guard let heading = leadingMarkdownH1(markdown: markdown) else { return nil }
        let start = String.Index(utf16Offset: Int(heading.startUtf16), in: markdown)
        let end = String.Index(utf16Offset: Int(heading.endUtf16), in: markdown)
        let bodyStart = String.Index(utf16Offset: Int(heading.bodyStartUtf16), in: markdown)
        return (heading.text, markdown[bodyStart...], markdown[start..<end])
    }

    /// Replace the leading title or insert one before the first block, preserving existing line endings.
    static func updatingLeadingTitle(
        in markdown: String, to newTitle: String, replacingExistingTitle: Bool = true
    ) -> String {
        let title = "# \(newTitle.trimmingCharacters(in: .whitespacesAndNewlines))"
        let newline = markdown.contains("\r\n") ? "\r\n" : "\n"
        if replacingExistingTitle, let previous = leadingTitle(in: markdown) {
            let suffix = previous.rawLine.endIndex == markdown.endIndex ? newline : ""
            return markdown.replacingCharacters(
                in: previous.rawLine.startIndex..<previous.rawLine.endIndex, with: title + suffix
            )
        }
        var body = markdown
        if !replacingExistingTitle {
            body = String(body.drop(while: \.isNewline))
            if body.allSatisfy(\.isWhitespace) { return title + newline }
            if !body.hasSuffix("\n") && !body.hasSuffix("\r\n") { body += newline }
        }
        var firstContentIndex: String.Index?
        forEachLine(in: body) { line in
            guard !line.allSatisfy(\.isWhitespace) else { return true }
            firstContentIndex = line.startIndex
            return false
        }
        if let firstContentIndex {
            return body.replacingCharacters(in: firstContentIndex..<firstContentIndex, with: title + newline + newline)
        }
        let separator = body.isEmpty || body.hasSuffix(newline) ? "" : newline
        return body + separator + title + newline
    }

    /// Returns the cleaned text of the note's authored H1.
    static func explicitTitle(from markdown: String) -> String? {
        guard let title = leadingTitle(in: markdown) else { return nil }
        let cleaned = plainLine(from: Substring(title.source), strippingBlockSyntax: false)
        return cleaned.isEmpty ? nil : cleaned
    }

    init(text: String, pending: Bool, blocked: Bool, showsApproval: Bool) {
        if let explicit = Self.explicitTitle(from: text) {
            let nonEmptyLines = Self.plainLines(from: text, limit: 2)
            self.isUntitled = false
            self.title = explicit
            self.preview = nonEmptyLines.count > 1 ? nonEmptyLines[1] : nil
        } else {
            let nonEmptyLines = Self.plainLines(from: text, limit: 1)
            self.isUntitled = true
            self.title = "Untitled"
            self.preview = nonEmptyLines.first
        }

        if !showsApproval || !pending {
            self.syncIndicator = .none
        } else if blocked {
            self.syncIndicator = .needsAttention
        } else {
            self.syncIndicator = .waiting
        }
    }
}

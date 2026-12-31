import UIKit
import SpitiCore

public enum CodeTokenKind: Equatable, Hashable {
    case keyword
    case string
    case propertyKey
    case number
    case constant
    case type
    case comment
    case tag
    case attribute
    case punctuation
    case diffAdded
    case diffRemoved

    public var color: UIColor {
        switch self {
        case .keyword: return .systemPink
        case .string: return .systemGreen
        case .propertyKey: return .systemBlue
        case .number: return .systemOrange
        case .constant: return .systemPurple
        case .type: return .systemTeal
        case .comment: return .secondaryLabel
        case .tag: return .systemBlue
        case .attribute: return .systemOrange
        case .punctuation: return .secondaryLabel
        case .diffAdded: return .systemGreen
        case .diffRemoved: return .systemRed
        }
    }
}

public struct CodeSyntaxToken: Equatable {
    public let range: NSRange
    public let kind: CodeTokenKind

    public init(
        range: NSRange,
        kind: CodeTokenKind
    ) {
        self.range = range
        self.kind = kind
    }
}

/// Pure-Swift, synchronous, single-pass stateful lexical syntax highlighter.
/// Scans UTF-16 code units left-to-right so keywords inside strings or comments
/// are never mis-highlighted and returned `NSRange`s are always exact UTF-16 spans.
public enum CodeSyntaxHighlighter {
    private enum LanguageFamily {
        case json
        case yaml
        case toml
        case diff
        case html
        case css
        case markdown
        case clike(LanguageSpec)
    }

    private struct LanguageSpec {
        let keywords: Set<String>
        let constants: Set<String>
        let lineComments: [[UInt16]]
        let blockCommentStart: [UInt16]?
        let blockCommentEnd: [UInt16]?
        let supportsSingleQuoteString: Bool
        let supportsBacktickString: Bool
        let supportsTripleQuotes: Bool
        let supportsAtAttribute: Bool
        let supportsHashAttribute: Bool
        let caseInsensitiveKeywords: Bool
        let highlightCapitalizedTypes: Bool

        init(
            keywords: Set<String>,
            constants: Set<String>,
            lineComments: [String],
            blockCommentStart: String?,
            blockCommentEnd: String?,
            supportsSingleQuoteString: Bool,
            supportsBacktickString: Bool,
            supportsTripleQuotes: Bool,
            supportsAtAttribute: Bool,
            supportsHashAttribute: Bool,
            caseInsensitiveKeywords: Bool,
            highlightCapitalizedTypes: Bool
        ) {
            self.keywords = keywords
            self.constants = constants
            self.lineComments = lineComments.map { Array($0.utf16) }
            self.blockCommentStart = blockCommentStart.map { Array($0.utf16) }
            self.blockCommentEnd = blockCommentEnd.map { Array($0.utf16) }
            self.supportsSingleQuoteString = supportsSingleQuoteString
            self.supportsBacktickString = supportsBacktickString
            self.supportsTripleQuotes = supportsTripleQuotes
            self.supportsAtAttribute = supportsAtAttribute
            self.supportsHashAttribute = supportsHashAttribute
            self.caseInsensitiveKeywords = caseInsensitiveKeywords
            self.highlightCapitalizedTypes = highlightCapitalizedTypes
        }
    }

    private final class CacheBox: NSObject {
        let tokens: [CodeSyntaxToken]
        init(_ tokens: [CodeSyntaxToken]) { self.tokens = tokens }
    }

    private static let cache: NSCache<NSString, CacheBox> = {
        let c = NSCache<NSString, CacheBox>()
        c.countLimit = 128
        return c
    }()

    /// Clears the syntax token cache (primarily for deterministic benchmarks and tests).
    public static func clearCache() {
        cache.removeAllObjects()
    }

    /// Normalizes a fenced code block info string to its lowercase first token (e.g. `"Swift title=Demo"` -> `"swift"`).
    public static func normalizedLanguage(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let first = trimmed.prefix { !$0.isWhitespace }
        guard !first.isEmpty else { return nil }
        return first.lowercased()
    }

    public static func tokens(in code: String, language: String?) -> [CodeSyntaxToken] {
        guard !code.isEmpty, let lang = normalizedLanguage(language),
              let family = resolveFamily(for: lang) else { return [] }

        let utf16Count = code.utf16.count
        let isExactKey = utf16Count <= 4096
        let lookupKey: NSString = isExactKey
            ? ("\(lang)\u{0}\(code)" as NSString)
            : ("\(lang):\(utf16Count):\(code.hashValue)" as NSString)

        if let cached = cache.object(forKey: lookupKey),
           isExactKey || (cached.tokens.last.map({ NSMaxRange($0.range) <= utf16Count }) ?? true) {
            return cached.tokens
        }

        let units = Array(code.utf16)
        let result: [CodeSyntaxToken]
        switch family {
        case .json:
            result = scanJSON(units)
        case .yaml:
            result = scanYAML(units)
        case .toml:
            result = scanTOML(units)
        case .diff:
            result = scanDiff(units)
        case .html:
            result = scanHTML(units)
        case .css:
            result = scanCSS(units)
        case .markdown:
            result = scanMarkdown(units)
        case .clike(let spec):
            result = scanCLike(units, spec: spec)
        }

        cache.setObject(CacheBox(result), forKey: lookupKey)
        return result
    }

    public static func attributedString(
        for code: String,
        language: String?,
        font: UIFont,
        baseColor: UIColor = .label
    ) -> NSAttributedString {
        let output = NSMutableAttributedString(
            string: code,
            attributes: [.font: font, .foregroundColor: baseColor]
        )
        let maxLen = output.length
        for token in tokens(in: code, language: language) {
            guard token.range.location >= 0, NSMaxRange(token.range) <= maxLen else { continue }
            output.addAttribute(.foregroundColor, value: token.kind.color, range: token.range)
        }
        return output
    }

    // MARK: - Language Registry

    private static let swiftSpec = LanguageSpec(
        keywords: [
            "actor", "as", "associatedtype", "async", "await", "break", "case", "catch",
            "class", "continue", "default", "defer", "deinit", "do", "else", "enum",
            "extension", "fallthrough", "fileprivate", "for", "func", "guard", "if",
            "import", "in", "init", "inout", "internal", "is", "let", "mutating",
            "nonisolated", "open", "operator", "override", "private", "protocol",
            "public", "repeat", "rethrows", "return", "self", "Self", "some", "any",
            "static", "struct", "subscript", "super", "switch", "throw", "throws",
            "try", "typealias", "var", "weak", "where", "while"
        ],
        constants: ["true", "false", "nil"],
        lineComments: ["//"],
        blockCommentStart: "/*",
        blockCommentEnd: "*/",
        supportsSingleQuoteString: false,
        supportsBacktickString: false,
        supportsTripleQuotes: true,
        supportsAtAttribute: true,
        supportsHashAttribute: true,
        caseInsensitiveKeywords: false,
        highlightCapitalizedTypes: true
    )

    private static let bashSpec = LanguageSpec(
        keywords: [
            "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while",
            "until", "case", "esac", "function", "return", "local", "export", "readonly",
            "unset", "set", "shift", "break", "continue", "exit", "source", "echo",
            "printf", "cd", "pwd", "eval", "exec", "trap"
        ],
        constants: ["true", "false"],
        lineComments: ["#"],
        blockCommentStart: nil,
        blockCommentEnd: nil,
        supportsSingleQuoteString: true,
        supportsBacktickString: true,
        supportsTripleQuotes: false,
        supportsAtAttribute: false,
        supportsHashAttribute: false,
        caseInsensitiveKeywords: false,
        highlightCapitalizedTypes: false
    )

    private static let pythonSpec = LanguageSpec(
        keywords: [
            "and", "as", "assert", "async", "await", "break", "class", "continue",
            "def", "del", "elif", "else", "except", "finally", "for", "from", "global",
            "if", "import", "in", "is", "lambda", "match", "case", "nonlocal", "not",
            "or", "pass", "raise", "return", "try", "while", "with", "yield", "self"
        ],
        constants: ["True", "False", "None"],
        lineComments: ["#"],
        blockCommentStart: nil,
        blockCommentEnd: nil,
        supportsSingleQuoteString: true,
        supportsBacktickString: false,
        supportsTripleQuotes: true,
        supportsAtAttribute: true,
        supportsHashAttribute: false,
        caseInsensitiveKeywords: false,
        highlightCapitalizedTypes: true
    )

    private static let jsTsSpec = LanguageSpec(
        keywords: [
            "as", "async", "await", "break", "case", "catch", "class", "const",
            "continue", "debugger", "default", "delete", "do", "else", "enum", "export",
            "extends", "finally", "for", "from", "function", "get", "if", "implements",
            "import", "in", "instanceof", "interface", "keyof", "let", "new", "of",
            "private", "protected", "public", "readonly", "return", "set", "static",
            "super", "switch", "this", "throw", "try", "type", "typeof", "var", "void",
            "while", "with", "yield"
        ],
        constants: ["true", "false", "null", "undefined", "NaN", "Infinity"],
        lineComments: ["//"],
        blockCommentStart: "/*",
        blockCommentEnd: "*/",
        supportsSingleQuoteString: true,
        supportsBacktickString: true,
        supportsTripleQuotes: false,
        supportsAtAttribute: true,
        supportsHashAttribute: false,
        caseInsensitiveKeywords: false,
        highlightCapitalizedTypes: true
    )

    private static let rustSpec = LanguageSpec(
        keywords: [
            "as", "async", "await", "break", "const", "continue", "crate", "dyn",
            "else", "enum", "extern", "fn", "for", "if", "impl", "in", "let", "loop",
            "match", "mod", "move", "mut", "pub", "ref", "return", "self", "Self",
            "static", "struct", "super", "trait", "type", "unsafe", "use", "where", "while"
        ],
        constants: ["true", "false", "Some", "None", "Ok", "Err"],
        lineComments: ["//"],
        blockCommentStart: "/*",
        blockCommentEnd: "*/",
        supportsSingleQuoteString: false,
        supportsBacktickString: false,
        supportsTripleQuotes: false,
        supportsAtAttribute: false,
        supportsHashAttribute: true,
        caseInsensitiveKeywords: false,
        highlightCapitalizedTypes: true
    )

    private static let sqlSpec = LanguageSpec(
        keywords: [
            "select", "from", "where", "insert", "into", "values", "update", "set",
            "delete", "create", "table", "index", "view", "drop", "alter", "add",
            "join", "inner", "left", "right", "outer", "full", "on", "group", "by",
            "order", "asc", "desc", "having", "limit", "offset", "as", "and", "or",
            "not", "in", "is", "like", "between", "case", "when", "then", "else",
            "end", "distinct", "union", "all", "exists", "primary", "key", "foreign",
            "references", "default", "constraint", "begin", "commit", "rollback", "with"
        ],
        constants: ["true", "false", "null"],
        lineComments: ["--"],
        blockCommentStart: "/*",
        blockCommentEnd: "*/",
        supportsSingleQuoteString: true,
        supportsBacktickString: false,
        supportsTripleQuotes: false,
        supportsAtAttribute: false,
        supportsHashAttribute: false,
        caseInsensitiveKeywords: true,
        highlightCapitalizedTypes: false
    )

    private static let cLikeCommonKeywords: Set<String> = [
        "auto", "break", "case", "catch", "class", "const", "continue", "default",
        "defer", "do", "else", "enum", "extends", "final", "finally", "for", "fun",
        "func", "go", "goto", "if", "implements", "import", "in", "inline", "interface",
        "let", "map", "namespace", "new", "object", "override", "package", "private",
        "protected", "public", "range", "return", "select", "sizeof", "static",
        "struct", "super", "switch", "template", "this", "throw", "throws", "try",
        "type", "typedef", "typename", "using", "val", "var", "virtual", "void",
        "volatile", "when", "while"
    ]

    private static let cLikeCommonConstants: Set<String> = [
        "true", "false", "null", "nil", "nullptr", "NULL"
    ]

    private static let rubySpec = LanguageSpec(
        keywords: [
            "def", "end", "class", "module", "if", "elsif", "else", "unless", "case",
            "when", "while", "until", "for", "in", "do", "begin", "rescue", "ensure",
            "return", "yield", "break", "next", "self", "super", "require", "include", "attr_accessor"
        ],
        constants: cLikeCommonConstants,
        lineComments: ["#"],
        blockCommentStart: nil,
        blockCommentEnd: nil,
        supportsSingleQuoteString: true,
        supportsBacktickString: false,
        supportsTripleQuotes: false,
        supportsAtAttribute: false,
        supportsHashAttribute: false,
        caseInsensitiveKeywords: false,
        highlightCapitalizedTypes: true
    )

    private static let goSpec = LanguageSpec(
        keywords: cLikeCommonKeywords,
        constants: cLikeCommonConstants,
        lineComments: ["//"],
        blockCommentStart: "/*",
        blockCommentEnd: "*/",
        supportsSingleQuoteString: true,
        supportsBacktickString: true,
        supportsTripleQuotes: false,
        supportsAtAttribute: false,
        supportsHashAttribute: false,
        caseInsensitiveKeywords: false,
        highlightCapitalizedTypes: true
    )

    private static let javaSpec = LanguageSpec(
        keywords: cLikeCommonKeywords,
        constants: cLikeCommonConstants,
        lineComments: ["//"],
        blockCommentStart: "/*",
        blockCommentEnd: "*/",
        supportsSingleQuoteString: true,
        supportsBacktickString: false,
        supportsTripleQuotes: false,
        supportsAtAttribute: true,
        supportsHashAttribute: false,
        caseInsensitiveKeywords: false,
        highlightCapitalizedTypes: true
    )

    private static let kotlinSpec = LanguageSpec(
        keywords: cLikeCommonKeywords,
        constants: cLikeCommonConstants,
        lineComments: ["//"],
        blockCommentStart: "/*",
        blockCommentEnd: "*/",
        supportsSingleQuoteString: true,
        supportsBacktickString: false,
        supportsTripleQuotes: true,
        supportsAtAttribute: true,
        supportsHashAttribute: false,
        caseInsensitiveKeywords: false,
        highlightCapitalizedTypes: true
    )

    private static let cCppSpec = LanguageSpec(
        keywords: cLikeCommonKeywords,
        constants: cLikeCommonConstants,
        lineComments: ["//"],
        blockCommentStart: "/*",
        blockCommentEnd: "*/",
        supportsSingleQuoteString: true,
        supportsBacktickString: false,
        supportsTripleQuotes: false,
        supportsAtAttribute: false,
        supportsHashAttribute: true,
        caseInsensitiveKeywords: false,
        highlightCapitalizedTypes: true
    )

    private static func resolveFamily(for lang: String) -> LanguageFamily? {
        switch lang {
        case "json", "jsonc":
            return .json
        case "yaml", "yml":
            return .yaml
        case "toml", "ini":
            return .toml
        case "diff", "patch":
            return .diff
        case "html", "xml", "svg":
            return .html
        case "css", "scss":
            return .css
        case "markdown", "md":
            return .markdown
        case "swift":
            return .clike(swiftSpec)
        case "bash", "sh", "zsh", "shell":
            return .clike(bashSpec)
        case "python", "py":
            return .clike(pythonSpec)
        case "javascript", "js", "jsx", "typescript", "ts", "tsx":
            return .clike(jsTsSpec)
        case "rust", "rs":
            return .clike(rustSpec)
        case "sql":
            return .clike(sqlSpec)
        case "ruby", "rb":
            return .clike(rubySpec)
        case "go", "golang":
            return .clike(goSpec)
        case "java":
            return .clike(javaSpec)
        case "kotlin", "kt":
            return .clike(kotlinSpec)
        case "c", "cpp", "c++", "h":
            return .clike(cCppSpec)
        default:
            return nil
        }
    }

    // MARK: - ASCII Helpers

    private static let quote: UInt16 = 34       // "
    private static let squote: UInt16 = 39      // '
    private static let backtick: UInt16 = 96    // `
    private static let backslash: UInt16 = 92   // \
    private static let slash: UInt16 = 47       // /
    private static let star: UInt16 = 42        // *
    private static let hash: UInt16 = 35        // #
    private static let colon: UInt16 = 58       // :
    private static let lf: UInt16 = 10          // \n
    private static let space: UInt16 = 32       // ' '
    private static let tab: UInt16 = 9          // '\t'
    private static let minus: UInt16 = 45       // -
    private static let plus: UInt16 = 43        // +
    private static let dot: UInt16 = 46         // .
    private static let at: UInt16 = 64          // @
    private static let lt: UInt16 = 60          // <
    private static let gt: UInt16 = 62          // >
    private static let eq: UInt16 = 61          // =

    private static func isDigit(_ u: UInt16) -> Bool { u >= 48 && u <= 57 }
    private static func isHexDigit(_ u: UInt16) -> Bool {
        isDigit(u) || (u >= 65 && u <= 70) || (u >= 97 && u <= 102)
    }
    private static func isIdentStart(_ u: UInt16) -> Bool {
        (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || u == 95
    }
    private static func isIdentPart(_ u: UInt16) -> Bool {
        isIdentStart(u) || isDigit(u)
    }
    private static func isWhitespace(_ u: UInt16) -> Bool {
        u == space || u == tab || u == lf || u == 13
    }
    private static func isLineWhitespace(_ u: UInt16) -> Bool {
        u == space || u == tab
    }
    private static func substring(_ units: [UInt16], _ start: Int, _ end: Int) -> String {
        guard end > start else { return "" }
        return units.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return "" }
            return String(utf16CodeUnits: base + start, count: end - start)
        }
    }

    private static func scanQuotedString(_ units: [UInt16], from start: Int, delimiter: UInt16, allowMultiline: Bool) -> Int {
        var i = start + 1
        let n = units.count
        while i < n {
            let u = units[i]
            if u == backslash {
                i += 2
                continue
            }
            if u == delimiter {
                return i + 1
            }
            if u == lf && !allowMultiline {
                return i
            }
            i += 1
        }
        return n
    }

    private static func scanNumber(_ units: [UInt16], from start: Int) -> Int {
        var i = start
        let n = units.count
        if i < n && units[i] == minus { i += 1 }
        if i + 1 < n && units[i] == 48 && (units[i + 1] == 120 || units[i + 1] == 88) { // 0x
            i += 2
            while i < n && (isHexDigit(units[i]) || units[i] == 95) { i += 1 }
            return i
        }
        while i < n && (isDigit(units[i]) || units[i] == 95) { i += 1 }
        if i + 1 < n && units[i] == dot && isDigit(units[i + 1]) {
            i += 1
            while i < n && (isDigit(units[i]) || units[i] == 95) { i += 1 }
        }
        if i < n && (units[i] == 101 || units[i] == 69) { // e/E
            let expStart = i
            i += 1
            if i < n && (units[i] == plus || units[i] == minus) { i += 1 }
            if i < n && isDigit(units[i]) {
                while i < n && isDigit(units[i]) { i += 1 }
            } else {
                i = expStart
            }
        }
        return i
    }

    // MARK: - JSON / JSONC Scanner

    private static func scanJSON(_ units: [UInt16]) -> [CodeSyntaxToken] {
        var tokens: [CodeSyntaxToken] = []
        var i = 0
        let n = units.count

        while i < n {
            let u = units[i]
            if isWhitespace(u) { i += 1; continue }

            // JSONC comments
            if u == slash && i + 1 < n && units[i + 1] == slash {
                let start = i
                i += 2
                while i < n && units[i] != lf { i += 1 }
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
                continue
            }
            if u == slash && i + 1 < n && units[i + 1] == star {
                let start = i
                i += 2
                while i + 1 < n && !(units[i] == star && units[i + 1] == slash) { i += 1 }
                i = min(n, i + 2)
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
                continue
            }

            if u == quote {
                let start = i
                i = scanQuotedString(units, from: start, delimiter: quote, allowMultiline: false)
                // Lookahead for `:` to classify JSON object keys
                var look = i
                while look < n && isLineWhitespace(units[look]) { look += 1 }
                let kind: CodeTokenKind = (look < n && units[look] == colon) ? .propertyKey : .string
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: kind))
                continue
            }

            if isDigit(u) || (u == minus && i + 1 < n && isDigit(units[i + 1])) {
                let start = i
                i = scanNumber(units, from: start)
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .number))
                continue
            }

            if isIdentStart(u) {
                let start = i
                while i < n && isIdentPart(units[i]) { i += 1 }
                let word = substring(units, start, i)
                if word == "true" || word == "false" || word == "null" {
                    tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .constant))
                }
                continue
            }

            // Structural punctuation
            if u == 123 || u == 125 || u == 91 || u == 93 || u == colon || u == 44 {
                tokens.append(CodeSyntaxToken(range: NSRange(location: i, length: 1), kind: .punctuation))
            }
            i += 1
        }
        return tokens
    }

    // MARK: - YAML Scanner

    private static func scanYAML(_ units: [UInt16]) -> [CodeSyntaxToken] {
        var tokens: [CodeSyntaxToken] = []
        var i = 0
        let n = units.count

        while i < n {
            var rawLineEnd = i
            while rawLineEnd < n && units[rawLineEnd] != lf { rawLineEnd += 1 }
            let lineEnd = (rawLineEnd > i && units[rawLineEnd - 1] == 13) ? rawLineEnd - 1 : rawLineEnd
            var pos = i
            while pos < lineEnd && isLineWhitespace(units[pos]) { pos += 1 }

            if pos < lineEnd {
                if units[pos] == hash {
                    tokens.append(CodeSyntaxToken(range: NSRange(location: pos, length: lineEnd - pos), kind: .comment))
                } else {
                    // Optional list marker `- `
                    if units[pos] == minus && (pos + 1 == lineEnd || units[pos + 1] == space) {
                        tokens.append(CodeSyntaxToken(range: NSRange(location: pos, length: 1), kind: .punctuation))
                        pos += 1
                        while pos < lineEnd && isLineWhitespace(units[pos]) { pos += 1 }
                    }
                    // Look for `key:` on this line (outside quotes)
                    var keyColon: Int? = nil
                    var scan = pos
                    while scan < lineEnd {
                        let ch = units[scan]
                        if ch == quote || ch == squote { break }
                        if ch == hash && (scan == pos || isLineWhitespace(units[scan - 1])) { break }
                        if ch == colon && (scan + 1 == lineEnd || isLineWhitespace(units[scan + 1])) {
                            keyColon = scan
                            break
                        }
                        scan += 1
                    }
                    if let kc = keyColon, kc > pos {
                        tokens.append(CodeSyntaxToken(range: NSRange(location: pos, length: kc - pos), kind: .propertyKey))
                        tokens.append(CodeSyntaxToken(range: NSRange(location: kc, length: 1), kind: .punctuation))
                        pos = kc + 1
                    }
                    // Value portion on remainder of line
                    while pos < lineEnd {
                        let ch = units[pos]
                        if isLineWhitespace(ch) { pos += 1; continue }
                        if ch == hash && (pos == i || isLineWhitespace(units[pos - 1])) {
                            tokens.append(CodeSyntaxToken(range: NSRange(location: pos, length: lineEnd - pos), kind: .comment))
                            break
                        }
                        if ch == quote || ch == squote {
                            let sStart = pos
                            pos = min(lineEnd, scanQuotedString(units, from: sStart, delimiter: ch, allowMultiline: false))
                            tokens.append(CodeSyntaxToken(range: NSRange(location: sStart, length: pos - sStart), kind: .string))
                            continue
                        }
                        if isDigit(ch) || (ch == minus && pos + 1 < lineEnd && isDigit(units[pos + 1])) {
                            let nStart = pos
                            let nEnd = min(lineEnd, scanNumber(units, from: nStart))
                            if nEnd == lineEnd || isLineWhitespace(units[nEnd]) || units[nEnd] == 44 || units[nEnd] == 93 || units[nEnd] == 125 {
                                tokens.append(CodeSyntaxToken(range: NSRange(location: nStart, length: nEnd - nStart), kind: .number))
                                pos = nEnd
                                continue
                            }
                        }
                        if isIdentStart(ch) {
                            let wStart = pos
                            while pos < lineEnd && isIdentPart(units[pos]) { pos += 1 }
                            let word = substring(units, wStart, pos).lowercased()
                            if word == "true" || word == "false" || word == "null" || word == "yes" || word == "no" {
                                tokens.append(CodeSyntaxToken(range: NSRange(location: wStart, length: pos - wStart), kind: .constant))
                            }
                            continue
                        }
                        pos += 1
                    }
                }
            }
            i = rawLineEnd < n ? rawLineEnd + 1 : n
        }
        return tokens
    }

    // MARK: - TOML / INI Scanner

    private static func scanTOML(_ units: [UInt16]) -> [CodeSyntaxToken] {
        var tokens: [CodeSyntaxToken] = []
        var i = 0
        let n = units.count

        while i < n {
            var rawLineEnd = i
            while rawLineEnd < n && units[rawLineEnd] != lf { rawLineEnd += 1 }
            let lineEnd = (rawLineEnd > i && units[rawLineEnd - 1] == 13) ? rawLineEnd - 1 : rawLineEnd
            var pos = i
            while pos < lineEnd && isLineWhitespace(units[pos]) { pos += 1 }

            if pos < lineEnd {
                if units[pos] == hash || units[pos] == 59 { // # or ;
                    tokens.append(CodeSyntaxToken(range: NSRange(location: pos, length: lineEnd - pos), kind: .comment))
                } else if units[pos] == 91 { // [section]
                    tokens.append(CodeSyntaxToken(range: NSRange(location: pos, length: lineEnd - pos), kind: .tag))
                } else {
                    var eqPos: Int? = nil
                    var scan = pos
                    while scan < lineEnd {
                        if units[scan] == eq { eqPos = scan; break }
                        if units[scan] == hash { break }
                        scan += 1
                    }
                    if let ep = eqPos, ep > pos {
                        var keyEnd = ep
                        while keyEnd > pos && isLineWhitespace(units[keyEnd - 1]) { keyEnd -= 1 }
                        if keyEnd > pos {
                            tokens.append(CodeSyntaxToken(range: NSRange(location: pos, length: keyEnd - pos), kind: .propertyKey))
                        }
                        pos = ep + 1
                    }
                    while pos < lineEnd {
                        let ch = units[pos]
                        if isLineWhitespace(ch) { pos += 1; continue }
                        if ch == hash {
                            tokens.append(CodeSyntaxToken(range: NSRange(location: pos, length: lineEnd - pos), kind: .comment))
                            break
                        }
                        if ch == quote || ch == squote {
                            let sStart = pos
                            pos = min(lineEnd, scanQuotedString(units, from: sStart, delimiter: ch, allowMultiline: false))
                            tokens.append(CodeSyntaxToken(range: NSRange(location: sStart, length: pos - sStart), kind: .string))
                            continue
                        }
                        if isDigit(ch) || (ch == minus && pos + 1 < lineEnd && isDigit(units[pos + 1])) {
                            let nStart = pos
                            pos = min(lineEnd, scanNumber(units, from: nStart))
                            tokens.append(CodeSyntaxToken(range: NSRange(location: nStart, length: pos - nStart), kind: .number))
                            continue
                        }
                        if isIdentStart(ch) {
                            let wStart = pos
                            while pos < lineEnd && isIdentPart(units[pos]) { pos += 1 }
                            let word = substring(units, wStart, pos)
                            if word == "true" || word == "false" {
                                tokens.append(CodeSyntaxToken(range: NSRange(location: wStart, length: pos - wStart), kind: .constant))
                            }
                            continue
                        }
                        pos += 1
                    }
                }
            }
            i = lineEnd < n ? lineEnd + 1 : n
        }
        return tokens
    }

    // MARK: - Diff Scanner

    private static func scanDiff(_ units: [UInt16]) -> [CodeSyntaxToken] {
        var tokens: [CodeSyntaxToken] = []
        var i = 0
        let n = units.count
        while i < n {
            var lineEnd = i
            while lineEnd < n && units[lineEnd] != lf { lineEnd += 1 }
            if lineEnd > i {
                let first = units[i]
                let range = NSRange(location: i, length: lineEnd - i)
                if first == plus && !(lineEnd - i >= 3 && units[i + 1] == plus && units[i + 2] == plus) {
                    tokens.append(CodeSyntaxToken(range: range, kind: .diffAdded))
                } else if first == minus && !(lineEnd - i >= 3 && units[i + 1] == minus && units[i + 2] == minus) {
                    tokens.append(CodeSyntaxToken(range: range, kind: .diffRemoved))
                } else if first == at && i + 1 < lineEnd && units[i + 1] == at {
                    tokens.append(CodeSyntaxToken(range: range, kind: .tag))
                }
            }
            i = lineEnd < n ? lineEnd + 1 : n
        }
        return tokens
    }

    // MARK: - HTML / XML Scanner

    private static func scanHTML(_ units: [UInt16]) -> [CodeSyntaxToken] {
        var tokens: [CodeSyntaxToken] = []
        var i = 0
        let n = units.count
        while i < n {
            if units[i] == lt {
                // HTML comment <!-- ... -->
                if i + 3 < n && units[i + 1] == 33 && units[i + 2] == minus && units[i + 3] == minus {
                    let start = i
                    i += 4
                    while i + 2 < n && !(units[i] == minus && units[i + 1] == minus && units[i + 2] == gt) { i += 1 }
                    i = min(n, i + 3)
                    tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
                    continue
                }
                let tagStart = i
                i += 1
                if i < n && (units[i] == slash || units[i] == 33 || units[i] == 63) { i += 1 }
                while i < n && (isIdentPart(units[i]) || units[i] == minus || units[i] == colon) { i += 1 }
                tokens.append(CodeSyntaxToken(range: NSRange(location: tagStart, length: i - tagStart), kind: .tag))
                while i < n && units[i] != gt {
                    let ch = units[i]
                    if isWhitespace(ch) { i += 1; continue }
                    if ch == quote || ch == squote {
                        let sStart = i
                        i = scanQuotedString(units, from: sStart, delimiter: ch, allowMultiline: true)
                        tokens.append(CodeSyntaxToken(range: NSRange(location: sStart, length: i - sStart), kind: .string))
                        continue
                    }
                    if isIdentStart(ch) {
                        let aStart = i
                        while i < n && (isIdentPart(units[i]) || units[i] == minus || units[i] == colon) { i += 1 }
                        tokens.append(CodeSyntaxToken(range: NSRange(location: aStart, length: i - aStart), kind: .attribute))
                        continue
                    }
                    i += 1
                }
                if i < n && units[i] == gt {
                    tokens.append(CodeSyntaxToken(range: NSRange(location: i, length: 1), kind: .tag))
                    i += 1
                }
                continue
            }
            i += 1
        }
        return tokens
    }

    // MARK: - CSS Scanner

    private static func scanCSS(_ units: [UInt16]) -> [CodeSyntaxToken] {
        var tokens: [CodeSyntaxToken] = []
        var i = 0
        let n = units.count
        var inBlock = false

        while i < n {
            let u = units[i]
            if isWhitespace(u) { i += 1; continue }
            if u == slash && i + 1 < n && units[i + 1] == star {
                let start = i
                i += 2
                while i + 1 < n && !(units[i] == star && units[i + 1] == slash) { i += 1 }
                i = min(n, i + 2)
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
                continue
            }
            if u == 123 { inBlock = true; i += 1; continue }
            if u == 125 { inBlock = false; i += 1; continue }
            if u == quote || u == squote {
                let start = i
                i = scanQuotedString(units, from: start, delimiter: u, allowMultiline: false)
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .string))
                continue
            }
            if u == at {
                let start = i
                i += 1
                while i < n && (isIdentPart(units[i]) || units[i] == minus) { i += 1 }
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .keyword))
                continue
            }
            if u == hash && inBlock {
                let start = i
                i += 1
                while i < n && isHexDigit(units[i]) { i += 1 }
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .number))
                continue
            }
            if isDigit(u) && inBlock {
                let start = i
                i = scanNumber(units, from: start)
                while i < n && ((units[i] >= 97 && units[i] <= 122) || units[i] == 37) { i += 1 }
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .number))
                continue
            }
            if isIdentStart(u) || u == minus || u == dot || (u == hash && !inBlock) {
                let start = i
                i += 1
                while i < n && (isIdentPart(units[i]) || units[i] == minus) { i += 1 }
                if !inBlock {
                    tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .tag))
                } else {
                    var look = i
                    while look < n && isLineWhitespace(units[look]) { look += 1 }
                    if look < n && units[look] == colon {
                        tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .propertyKey))
                    }
                }
                continue
            }
            i += 1
        }
        return tokens
    }

    // MARK: - Markdown Scanner

    private static func scanMarkdown(_ units: [UInt16]) -> [CodeSyntaxToken] {
        var tokens: [CodeSyntaxToken] = []
        var i = 0
        let n = units.count
        while i < n {
            var rawLineEnd = i
            while rawLineEnd < n && units[rawLineEnd] != lf { rawLineEnd += 1 }
            let lineEnd = (rawLineEnd > i && units[rawLineEnd - 1] == 13) ? rawLineEnd - 1 : rawLineEnd
            var pos = i
            while pos < lineEnd && isLineWhitespace(units[pos]) { pos += 1 }
            if pos < lineEnd {
                if units[pos] == hash {
                    tokens.append(CodeSyntaxToken(range: NSRange(location: pos, length: lineEnd - pos), kind: .tag))
                } else if units[pos] == gt {
                    tokens.append(CodeSyntaxToken(range: NSRange(location: pos, length: lineEnd - pos), kind: .comment))
                } else {
                    while pos < lineEnd {
                        if units[pos] == backtick {
                            let start = pos
                            pos += 1
                            while pos < lineEnd && units[pos] != backtick { pos += 1 }
                            if pos < lineEnd { pos += 1 }
                            tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: pos - start), kind: .string))
                            continue
                        }
                        pos += 1
                    }
                }
            }
            i = lineEnd < n ? lineEnd + 1 : n
        }
        return tokens
    }

    // MARK: - Generic C-Like / Scripting Single-Pass Scanner

    private static func scanCLike(_ units: [UInt16], spec: LanguageSpec) -> [CodeSyntaxToken] {
        var tokens: [CodeSyntaxToken] = []
        var i = 0
        let n = units.count

        func matches(_ prefix: [UInt16], at idx: Int) -> Bool {
            guard idx + prefix.count <= n else { return false }
            for k in 0..<prefix.count where units[idx + k] != prefix[k] { return false }
            return true
        }

        while i < n {
            let u = units[i]
            if isWhitespace(u) { i += 1; continue }

            // 1. Line comments
            var matchedComment = false
            for lc in spec.lineComments where matches(lc, at: i) {
                let start = i
                i += lc.count
                while i < n && units[i] != lf { i += 1 }
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
                matchedComment = true
                break
            }
            if matchedComment { continue }

            // 2. Block comments
            if let bs = spec.blockCommentStart, let be = spec.blockCommentEnd, matches(bs, at: i) {
                let start = i
                i += bs.count
                while i < n && !matches(be, at: i) { i += 1 }
                if i < n { i += be.count }
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
                continue
            }

            // 3. Strings (triple quotes first)
            if spec.supportsTripleQuotes && (u == quote || (spec.supportsSingleQuoteString && u == squote)),
               i + 2 < n && units[i + 1] == u && units[i + 2] == u {
                let start = i
                i += 3
                while i + 2 < n && !(units[i] == u && units[i + 1] == u && units[i + 2] == u) {
                    if units[i] == backslash { i += 2 } else { i += 1 }
                }
                i = min(n, i + 3)
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .string))
                continue
            }
            if u == quote || (spec.supportsSingleQuoteString && u == squote) || (spec.supportsBacktickString && u == backtick) {
                let start = i
                i = scanQuotedString(units, from: start, delimiter: u, allowMultiline: u == backtick)
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .string))
                continue
            }
            // Single-character literals in Rust/Swift/etc. (e.g., `'"'`, `'\''`, `'a'`)
            if !spec.supportsSingleQuoteString && u == squote {
                if i + 2 < n && units[i + 1] != backslash && units[i + 1] != lf && units[i + 2] == squote {
                    tokens.append(CodeSyntaxToken(range: NSRange(location: i, length: 3), kind: .string))
                    i += 3
                    continue
                }
                if i + 3 < n && units[i + 1] == backslash && units[i + 3] == squote {
                    tokens.append(CodeSyntaxToken(range: NSRange(location: i, length: 4), kind: .string))
                    i += 4
                    continue
                }
            }

            // 4. Attributes / directives (`@State`, `#include`, `#[derive]`)
            if spec.supportsAtAttribute && u == at && i + 1 < n && isIdentStart(units[i + 1]) {
                let start = i
                i += 1
                while i < n && isIdentPart(units[i]) { i += 1 }
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .attribute))
                continue
            }
            if spec.supportsHashAttribute && u == hash {
                let start = i
                if i + 1 < n && isIdentStart(units[i + 1]) {
                    i += 1
                    while i < n && isIdentPart(units[i]) { i += 1 }
                    tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .attribute))
                    continue
                } else if i + 1 < n && units[i + 1] == 91 { // #[...]
                    i += 2
                    while i < n && units[i] != 93 && units[i] != lf { i += 1 }
                    if i < n && units[i] == 93 { i += 1 }
                    tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .attribute))
                    continue
                }
            }

            // 5. Numbers
            if isDigit(u) {
                let start = i
                i = scanNumber(units, from: start)
                tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .number))
                continue
            }

            // 6. Identifiers, keywords, constants, types
            if isIdentStart(u) {
                let start = i
                while i < n && isIdentPart(units[i]) { i += 1 }
                let word = substring(units, start, i)
                let lookup = spec.caseInsensitiveKeywords ? word.lowercased() : word
                if spec.keywords.contains(lookup) {
                    tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .keyword))
                } else if spec.constants.contains(lookup) {
                    tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .constant))
                } else if spec.highlightCapitalizedTypes, let first = word.first, first.isUppercase, word.count > 1 {
                    tokens.append(CodeSyntaxToken(range: NSRange(location: start, length: i - start), kind: .type))
                }
                continue
            }

            i += 1
        }
        return tokens
    }
}

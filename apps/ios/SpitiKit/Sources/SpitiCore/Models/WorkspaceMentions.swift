import Foundation

/// A single resolved household-member mention within Markdown text.
public struct WorkspaceMentionSpan: Equatable, Hashable, Sendable {
    /// UTF-16 range in the source string (full `[@Label](household-member:...)` for structured mentions,
    /// or `@handle` without trailing punctuation for plain-text mentions).
    public let range: NSRange
    public let memberID: UUID
    public let displayName: String
    public let isStructured: Bool

    public init(
        range: NSRange,
        memberID: UUID,
        displayName: String,
        isStructured: Bool
    ) {
        self.range = range
        self.memberID = memberID
        self.displayName = displayName
        self.isStructured = isStructured
    }
}

/// Single canonical parser for household-member mentions across indexing, filtering,
/// editor styling, read-mode rendering, and CLI search.
public enum WorkspaceMentions {
    private static let structuredRegex = try! NSRegularExpression(
        pattern: #"\[@([^\[\]\r\n]+)\]\(household-member:([0-9a-fA-F-]{36}|npub1[0-9a-z]{58})\)"#
    )
    /// Matches a plain `@handle` token preceded by start-of-string or a non-word delimiter
    /// (preventing email addresses like `alice@example.com`).
    private static let plainRegex = try! NSRegularExpression(
        pattern: #"(^|[\s(\[{,:;—–\-*_~"'“‘/])(@([\p{L}\p{N}][\p{L}\p{N}_.-]*))"#
    )
    private static let markdownLinkRegex = try! NSRegularExpression(pattern: #"(?<!\!)\[[^\[\]\r\n]+\]\([^)\r\n]+\)"#)
    private static let wikilinkRegex = try! NSRegularExpression(pattern: #"\[\[[^\]\r\n]+\]\]"#)
    private static let bareURLRegex = try! NSRegularExpression(pattern: #"https?://\S+"#, options: .caseInsensitive)

    private static let trailingPunctuation: Set<Character> = [".", ",", ":", ";", "?", "!", ")", "]", "}", "-", "_", "*", "~", "\"", "'", "”", "’"]

    /// Scans CommonMark inline code spans (single or multi-backtick, e.g. `` ``foo ` @Pablo `` ``).
    private static func inlineCodeSpanRanges(in ns: NSString) -> [NSRange] {
        let len = ns.length
        var ranges: [NSRange] = []
        var i = 0
        while i < len {
            guard ns.character(at: i) == 96 else { // '`'
                i += 1
                continue
            }
            let openStart = i
            while i < len && ns.character(at: i) == 96 {
                i += 1
            }
            let tickCount = i - openStart
            // Find matching closing run of exact length `tickCount` without crossing a blank line.
            var j = i
            var matchedCloseEnd: Int? = nil
            while j < len {
                let ch = ns.character(at: j)
                if ch == 10 && j + 1 < len && ns.character(at: j + 1) == 10 {
                    break
                }
                if ch == 96 {
                    let closeStart = j
                    while j < len && ns.character(at: j) == 96 {
                        j += 1
                    }
                    if j - closeStart == tickCount {
                        matchedCloseEnd = j
                        break
                    }
                } else {
                    j += 1
                }
            }
            if let closeEnd = matchedCloseEnd {
                ranges.append(NSRange(location: openStart, length: closeEnd - openStart))
                i = closeEnd
            }
        }
        return ranges
    }

    /// Lightweight roster signature used to invalidate `WorkspaceIndex.PageCache`
    /// whenever active, non-hidden member identities or names change.
    public struct RosterSignature: Equatable {
        public struct Entry: Equatable {
            public let id: UUID
            public let name: String
            public let active: Bool
            public let hidden: Bool

            public init(
                id: UUID,
                name: String,
                active: Bool,
                hidden: Bool
            ) {
                self.id = id
                self.name = name
                self.active = active
                self.hidden = hidden
            }
        }

        public let entries: [Entry]

        public init(roster: HouseholdRoster?) {
            guard let roster else {
                self.entries = []
                return
            }
            self.entries = roster.choices.map {
                Entry(id: $0.id, name: $0.name, active: $0.active, hidden: $0.hidden)
            }
        }
    }

    /// Precomputed handle lookup table for active, non-hidden household members.
    public struct HandleLookup: Sendable {
        private let exactByLower: [String: HouseholdMember]
        private let normalizedByKey: [String: HouseholdMember]
        private let uniqueFirstWord: [String: HouseholdMember]

        private static let cache = LookupCache()

        public static func cached(for roster: HouseholdRoster?) -> HandleLookup {
            guard let roster, !roster.choices.isEmpty else {
                return HandleLookup(roster: nil)
            }
            return cache.lookup(for: roster)
        }

        private final class LookupCache: @unchecked Sendable {
            private let lock = NSLock()
            private var entry: (signature: RosterSignature, lookup: HandleLookup)?

            func lookup(for roster: HouseholdRoster) -> HandleLookup {
                let signature = RosterSignature(roster: roster)
                if let hit = lock.withLock({ entry?.signature == signature ? entry?.lookup : nil }) {
                    return hit
                }
                let lookup = HandleLookup(roster: roster)
                lock.withLock { entry = (signature, lookup) }
                return lookup
            }
        }

        public init(roster: HouseholdRoster?) {
            guard let roster else {
                self.exactByLower = [:]
                self.normalizedByKey = [:]
                self.uniqueFirstWord = [:]
                return
            }
            let choices = roster.choices
            var exactBuckets: [String: [HouseholdMember]] = [:]
            var normalizedBuckets: [String: [HouseholdMember]] = [:]
            var firstWordBuckets: [String: [HouseholdMember]] = [:]

            for member in choices {
                let trimmed = member.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let lower = Self.fold(trimmed)
                exactBuckets[lower, default: []].append(member)

                for key in Self.normalizedHandles(for: trimmed) {
                    normalizedBuckets[key, default: []].append(member)
                }

                let parts = trimmed.split(whereSeparator: \.isWhitespace)
                if parts.count > 1, let first = parts.first {
                    let firstKey = Self.fold(String(first))
                    if !firstKey.isEmpty {
                        firstWordBuckets[firstKey, default: []].append(member)
                    }
                }
            }

            self.exactByLower = exactBuckets.compactMapValues { $0.count == 1 ? $0[0] : nil }
            self.normalizedByKey = normalizedBuckets.compactMapValues { $0.count == 1 ? $0[0] : nil }
            self.uniqueFirstWord = firstWordBuckets.compactMapValues { $0.count == 1 ? $0[0] : nil }
        }

        public func match(handle rawHandle: String) -> HouseholdMember? {
            let folded = Self.fold(rawHandle)
            guard !folded.isEmpty else { return nil }
            if let exact = exactByLower[folded] {
                return exact
            }
            if let normalized = normalizedByKey[folded] {
                return normalized
            }
            if let firstWord = uniqueFirstWord[folded] {
                return firstWord
            }
            return nil
        }

        public static func normalizedHandles(for name: String) -> [String] {
            let folded = fold(name)
            let words = folded.split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.count > 1 else { return [folded] }
            return [
                words.joined(separator: "-"),
                words.joined(separator: "_"),
                words.joined(separator: "."),
                words.joined()
            ]
        }

        private static func fold(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .lowercased()
        }
    }

    /// Returns all valid household-member mention spans in `text` (structured and plain-text),
    /// ordered by UTF-16 location, excluding inline code spans, Markdown link URLs, and bare URLs.
    /// Callers scanning a full document should skip fenced code blocks or pass `excludedRanges`.
    public static func spans(
        in text: String,
        roster: HouseholdRoster?,
        excludedRanges: [NSRange] = []
    ) -> [WorkspaceMentionSpan] {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard full.length > 0 else { return [] }

        let baseExcluded = excludedRanges
            + inlineCodeSpanRanges(in: ns)
            + bareURLRegex.matches(in: text, range: full).map(\.range)

        func isExcluded(_ range: NSRange, against ranges: [NSRange]) -> Bool {
            ranges.contains { NSIntersectionRange($0, range).length > 0 }
        }

        var results: [WorkspaceMentionSpan] = []
        var structuredRanges: [NSRange] = []

        // 1. Structured member mentions use a workspace identity.
        for match in structuredRegex.matches(in: text, range: full) {
            guard !isExcluded(match.range, against: baseExcluded) else { continue }
            let name = ns.substring(with: match.range(at: 1))
            let reference = ns.substring(with: match.range(at: 2))
            guard let id = PropertySchema.memberID(reference) else { continue }
            structuredRanges.append(match.range)
            results.append(WorkspaceMentionSpan(
                range: match.range,
                memberID: id,
                displayName: name,
                isStructured: true
            ))
        }

        // 2. Plain-text member @handles (only when a roster with active members is available)
        if let roster, !roster.choices.isEmpty {
            let lookup = HandleLookup.cached(for: roster)
            let plainExcluded = baseExcluded
                + structuredRanges
                + markdownLinkRegex.matches(in: text, range: full).map(\.range)
                + wikilinkRegex.matches(in: text, range: full).map(\.range)

            for match in plainRegex.matches(in: text, range: full) {
                var atRange = match.range(at: 2)
                var handleRange = match.range(at: 3)
                var rawHandle = ns.substring(with: handleRange)

                // Truncate at double-hyphen (e.g. `@Pablo--he knows`) which is punctuation, not part of a handle.
                if let doubleHyphen = rawHandle.range(of: "--") {
                    let prefix = String(rawHandle[..<doubleHyphen.lowerBound])
                    let dropUTF16 = rawHandle.utf16.count - prefix.utf16.count
                    rawHandle = prefix
                    atRange.length -= dropUTF16
                    handleRange.length -= dropUTF16
                }

                // Strip trailing punctuation (e.g. `@Pablo.`, `@Pablo,`, `(@Pablo)`, `_@Pablo_`, `@Pablo-`)
                while let last = rawHandle.last, trailingPunctuation.contains(last) {
                    let utf16Len = String(last).utf16.count
                    rawHandle.removeLast()
                    atRange.length -= utf16Len
                    handleRange.length -= utf16Len
                }
                guard !rawHandle.isEmpty, atRange.length > 1 else { continue }
                guard !isExcluded(atRange, against: plainExcluded) else { continue }

                // Guard against email-like continuation immediately after the handle (e.g. `@foo@bar`)
                let afterIndex = NSMaxRange(atRange)
                if afterIndex < ns.length {
                    let nextScalar = ns.character(at: afterIndex)
                    if nextScalar == 64 { // '@'
                        continue
                    }
                }

                guard let member = lookup.match(handle: rawHandle) else { continue }
                results.append(WorkspaceMentionSpan(
                    range: atRange,
                    memberID: member.id,
                    displayName: member.name,
                    isStructured: false
                ))
            }
        }

        return results.sorted { lhs, rhs in
            if lhs.range.location != rhs.range.location {
                return lhs.range.location < rhs.range.location
            }
            return lhs.range.length > rhs.range.length
        }
    }

    /// Convenience helper returning deduplicated `(id, name)` pairs in appearance order.
    public static func extract(
        from text: String,
        roster: HouseholdRoster?,
        excludedRanges: [NSRange] = []
    ) -> [(id: UUID, name: String)] {
        var seen = Set<UUID>()
        var ordered: [(id: UUID, name: String)] = []
        for span in spans(in: text, roster: roster, excludedRanges: excludedRanges) {
            if seen.insert(span.memberID).inserted {
                ordered.append((span.memberID, span.displayName))
            }
        }
        return ordered
    }
}

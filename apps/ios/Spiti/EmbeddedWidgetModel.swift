import Foundation

enum EmbeddedWidgetKind: String, CaseIterable, Hashable {
    case pinned
    case recent
    case due

    var title: String {
        switch self {
        case .pinned: return "Pinned"
        case .recent: return "Recently Modified"
        case .due: return "Due Soon"
        }
    }

    var systemImage: String {
        switch self {
        case .pinned: return "pin.fill"
        case .recent: return "clock"
        case .due: return "calendar"
        }
    }

    var emptyMessage: String {
        switch self {
        case .pinned: return "No pinned notes yet."
        case .recent: return "No recently modified notes yet."
        case .due: return "Nothing due soon."
        }
    }

    var defaultSnippet: String {
        switch self {
        case .pinned:
            return "```pinned\n```"
        case .recent:
            return "```recent\nlimit: 10\n```"
        case .due:
            return "```due\ndays: 7\n```"
        }
    }
}

struct EmbeddedWidgetConfig: Equatable, Hashable {
    var limit: Int?
    var pathPattern: String?
    var excludePinned: Bool?
    var includeContacts: Bool?
    var days: Int?
    var hasInvalidPattern: Bool = false

    static func parse(_ rawBody: String) -> EmbeddedWidgetConfig {
        var config = EmbeddedWidgetConfig()
        let lines = rawBody.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !value.isEmpty else { continue }

            switch key {
            case "limit", "max":
                if let n = Int(value), n >= 1 {
                    config.limit = n
                }
            case "path", "folder":
                config.pathPattern = value
                if let filter = TodoPathPatternFilter(value) {
                    config.hasInvalidPattern = filter.usesFallbackPrefix
                }
            case "excludepinned", "exclude_pinned", "exclude-pinned":
                if let flag = parseBool(value) {
                    config.excludePinned = flag
                }
            case "includecontacts", "include_contacts", "include-contacts":
                if let flag = parseBool(value) {
                    config.includeContacts = flag
                }
            case "days", "within":
                if let n = Int(value), n >= 0 {
                    config.days = n
                }
            default:
                break
            }
        }
        return config
    }

    private static func parseBool(_ raw: String) -> Bool? {
        switch raw.lowercased() {
        case "true", "yes", "1", "on": return true
        case "false", "no", "0", "off": return false
        default: return nil
        }
    }
}

struct EmbeddedWidgetBlock: Equatable, Hashable, Identifiable {
    let id: String
    let kind: EmbeddedWidgetKind
    let fullRange: NSRange
    let lineRange: NSRange
    let config: EmbeddedWidgetConfig
    let rawBody: String
}

enum EmbeddedWidgetParser {
    private static let fenceRegex = try! NSRegularExpression(pattern: #"^[ \t]{0,3}(`{3,}|~{3,})([^\r\n]*)$"#)

    static func parse(_ body: String) -> [EmbeddedWidgetBlock] {
        let ns = body as NSString
        guard ns.length > 0 else { return [] }

        var blocks: [EmbeddedWidgetBlock] = []
        var offset = 0

        while offset < ns.length {
            var lineEnd = 0
            var contentsEnd = 0
            ns.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            let rawLine = ns.substring(with: NSRange(location: offset, length: max(0, contentsEnd - offset)))
            let localRange = NSRange(location: 0, length: (rawLine as NSString).length)

            if let openMatch = fenceRegex.firstMatch(in: rawLine, range: localRange) {
                let marker = (rawLine as NSString).substring(with: openMatch.range(at: 1))
                let info = (rawLine as NSString).substring(with: openMatch.range(at: 2))
                    .trimmingCharacters(in: .whitespaces)
                let fenceChar = marker.first

                let blockStart = offset
                let bodyStart = lineEnd
                var cursor = lineEnd
                var closingContentsEnd: Int?
                var closingLineEnd: Int?
                var innerEnd = bodyStart

                while cursor < ns.length {
                    var nextEnd = 0
                    var nextContentsEnd = 0
                    ns.getLineStart(nil, end: &nextEnd, contentsEnd: &nextContentsEnd, for: NSRange(location: cursor, length: 0))
                    let sub = ns.substring(with: NSRange(location: cursor, length: max(0, nextContentsEnd - cursor)))
                    let subRange = NSRange(location: 0, length: (sub as NSString).length)
                    if let closeMatch = fenceRegex.firstMatch(in: sub, range: subRange) {
                        let closeMarker = (sub as NSString).substring(with: closeMatch.range(at: 1))
                        let trailing = (sub as NSString).substring(with: closeMatch.range(at: 2))
                            .trimmingCharacters(in: .whitespaces)
                        if closeMarker.first == fenceChar && closeMarker.count >= marker.count && trailing.isEmpty {
                            innerEnd = cursor
                            closingContentsEnd = nextContentsEnd
                            closingLineEnd = nextEnd
                            cursor = nextEnd
                            break
                        }
                    }
                    if nextEnd <= cursor { break }
                    cursor = nextEnd
                }

                if let closingContentsEnd, let closingLineEnd {
                    if let kind = EmbeddedWidgetKind(rawValue: info.lowercased()) {
                        let rawBody: String
                        if innerEnd > bodyStart {
                            rawBody = ns.substring(with: NSRange(location: bodyStart, length: innerEnd - bodyStart))
                        } else {
                            rawBody = ""
                        }
                        let fullRange = NSRange(location: blockStart, length: max(0, closingContentsEnd - blockStart))
                        let lineRange = NSRange(location: blockStart, length: max(0, closingLineEnd - blockStart))
                        blocks.append(EmbeddedWidgetBlock(
                            id: "\(kind.rawValue)-\(blockStart)",
                            kind: kind,
                            fullRange: fullRange,
                            lineRange: lineRange,
                            config: EmbeddedWidgetConfig.parse(rawBody),
                            rawBody: rawBody
                        ))
                    }
                    offset = closingLineEnd
                    continue
                } else {
                    // Unclosed fence extends to EOF as ordinary plain text.
                    break
                }
            }

            if lineEnd <= offset { break }
            offset = lineEnd
        }

        return blocks
    }

    static func containsRecentWidget(in body: String) -> Bool {
        parse(body).contains { $0.kind == .recent }
    }
}

enum EmbeddedWidgetEvaluator {
    static func entries(
        for block: EmbeddedWidgetBlock,
        in index: WorkspaceIndex,
        hostingPath: String?,
        documentHasPinnedWidget: Bool,
        now: Date = Date()
    ) -> [WorkspaceEntrySummary] {
        let pathFilter = block.config.pathPattern.flatMap(TodoPathPatternFilter.init)
        var results: [WorkspaceEntrySummary]

        switch block.kind {
        case .pinned:
            let includeContacts = block.config.includeContacts ?? true
            results = index.pinnedItems.filter { entry in
                if !includeContacts && isContactEntry(entry) { return false }
                return true
            }
            if let pathFilter {
                results = results.filter { pathFilter.matches($0.path) }
            }
            if let limit = block.config.limit {
                results = Array(results.prefix(limit))
            }

        case .recent:
            let excludePinned = block.config.excludePinned ?? documentHasPinnedWidget
            let includeContacts = block.config.includeContacts ?? false
            let limit = block.config.limit ?? 10
            results = index.recentItems(
                limit: max(index.entries.count, limit + 5),
                excludingPinned: excludePinned,
                excludingCRM: !includeContacts
            )
            if let hostingPath, !hostingPath.isEmpty {
                results = results.filter { $0.path.caseInsensitiveCompare(hostingPath) != .orderedSame }
            }
            if let pathFilter {
                results = results.filter { pathFilter.matches($0.path) }
            }
            results = Array(results.prefix(limit))

        case .due:
            let days = block.config.days ?? 7
            let includeContacts = block.config.includeContacts ?? true
            let excludePinned = block.config.excludePinned ?? false
            let limit = block.config.limit ?? 10
            results = index.upcomingDueItems(withinDays: days, now: now).filter { entry in
                if excludePinned && entry.isPinned { return false }
                if !includeContacts && isContactEntry(entry) { return false }
                return true
            }
            if let pathFilter {
                results = results.filter { pathFilter.matches($0.path) }
            }
            results = Array(results.prefix(limit))
        }

        return results
    }

    private static func isContactEntry(_ entry: WorkspaceEntrySummary) -> Bool {
        entry.isContact || entry.path.lowercased().hasPrefix("\(WorkspacePath.crmDirectory)/")
    }
}

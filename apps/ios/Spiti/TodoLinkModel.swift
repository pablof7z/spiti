import Foundation

struct TodoPropertyFilter: Equatable, Hashable, Identifiable {
    let key: String
    let normalizedKey: String
    let value: String

    var id: String { "\(normalizedKey)=\(value.lowercased())" }

    var chipLabel: String {
        "\(key): \(value)"
    }

    init?(key: String, value: String) {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, !trimmedValue.isEmpty else { return nil }
        self.key = trimmedKey
        self.normalizedKey = trimmedKey.lowercased()
        self.value = trimmedValue
    }
}

struct TodoPathPatternFilter: Equatable, Hashable {
    let rawPattern: String
    let normalizedPattern: String
    let usesFallbackPrefix: Bool
    private let regex: NSRegularExpression?
    private let fallbackPrefix: String

    init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        self.rawPattern = trimmed

        let strippedCaret = trimmed.hasPrefix("^") ? String(trimmed.dropFirst()) : trimmed
        let cleanedPrefix = strippedCaret.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        self.fallbackPrefix = cleanedPrefix
        self.normalizedPattern = trimmed.hasPrefix("^/")
            ? "^/?" + String(trimmed.dropFirst(2))
            : trimmed

        if let compiled = try? NSRegularExpression(pattern: trimmed, options: [.caseInsensitive]) {
            self.regex = compiled
            self.usesFallbackPrefix = false
        } else {
            self.regex = nil
            self.usesFallbackPrefix = true
        }
    }

    var chipLabel: String {
        let clean = rawPattern.hasPrefix("^") ? String(rawPattern.dropFirst()) : rawPattern
        return clean.hasPrefix("/") ? clean : "/\(clean)"
    }

    func matches(_ workspacePath: String) -> Bool {
        let relative = workspacePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let rooted = "/\(relative)"

        if let regex {
            let rootedRange = NSRange(location: 0, length: (rooted as NSString).length)
            if regex.firstMatch(in: rooted, range: rootedRange) != nil {
                return true
            }
            let relRange = NSRange(location: 0, length: (relative as NSString).length)
            if regex.firstMatch(in: relative, range: relRange) != nil {
                return true
            }
            return false
        }

        guard !fallbackPrefix.isEmpty else { return true }
        return relative.lowercased().hasPrefix(fallbackPrefix)
    }

    static func == (lhs: TodoPathPatternFilter, rhs: TodoPathPatternFilter) -> Bool {
        lhs.rawPattern == rhs.rawPattern
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(rawPattern)
    }
}

struct TodoViewLaunch: Equatable, Hashable {
    let title: String?
    let initialFilter: TodoFilterState
    let initialSort: TodoSortOption?
    let pendingPersonQuery: String?

    static let unfiltered = TodoViewLaunch(
        title: nil,
        initialFilter: TodoFilterState(),
        initialSort: nil,
        pendingPersonQuery: nil
    )

    var resolvedTitle: String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Todos" : trimmed
    }
}

struct TodoLinkSpan: Equatable {
    let fullRange: NSRange
    let labelRange: NSRange?
    let displayLabel: String
    let rawQuery: String
    let launch: TodoViewLaunch
    let lineLocation: Int
}

enum TodoLinkParser {
    static let urlScheme = "spiti-todo-link"
    static let defaultSnippet = "[[todo:|Open Todos]]"

    private static let linkRegex = try! NSRegularExpression(
        pattern: #"\[\[todo:([^\]|\r\n]*)(?:\|([^\]\r\n]+))?\]\]"#,
        options: .caseInsensitive
    )

    static func spans(in body: String, excluding excludedRanges: [NSRange] = []) -> [TodoLinkSpan] {
        let ns = body as NSString
        let all = NSRange(location: 0, length: ns.length)
        guard all.length > 0 else { return [] }

        var results: [TodoLinkSpan] = []
        for match in linkRegex.matches(in: body, range: all) {
            if excludedRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                continue
            }
            let queryRange = match.range(at: 1)
            let labelRangeRaw = match.range(at: 2)
            let rawQuery = queryRange.location != NSNotFound
                ? ns.substring(with: queryRange).trimmingCharacters(in: .whitespaces)
                : ""
            let labelRange: NSRange? = labelRangeRaw.location != NSNotFound ? labelRangeRaw : nil
            let explicitLabel = labelRange.map { ns.substring(with: $0).trimmingCharacters(in: .whitespaces) }
            let displayLabel = (explicitLabel?.isEmpty == false) ? explicitLabel! : "Todos"
            let lineRange = ns.lineRange(for: NSRange(location: match.range.location, length: 0))
            let launch = parseLaunch(rawQuery: rawQuery, label: explicitLabel)
            results.append(TodoLinkSpan(
                fullRange: match.range,
                labelRange: labelRange,
                displayLabel: displayLabel,
                rawQuery: rawQuery,
                launch: launch,
                lineLocation: lineRange.location
            ))
        }
        return results
    }

    static func parseLaunch(rawQuery: String, label: String?) -> TodoViewLaunch {
        let trimmedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle = (trimmedLabel?.isEmpty == false) ? trimmedLabel : nil
        let trimmedQuery = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        var filter = TodoFilterState()
        var initialSort: TodoSortOption?
        var pendingPersonQuery: String?

        guard !trimmedQuery.isEmpty else {
            return TodoViewLaunch(
                title: effectiveTitle,
                initialFilter: filter,
                initialSort: nil,
                pendingPersonQuery: nil
            )
        }

        let segments = trimmedQuery.split { $0 == "," || $0 == "&" }
        for segment in segments {
            guard let eq = segment.firstIndex(of: "=") else { continue }
            let rawKey = String(segment[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawValue = String(segment[segment.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawKey.isEmpty, !rawValue.isEmpty else { continue }

            let key = rawKey.lowercased()
            switch key {
            case "path":
                filter.pathPattern = TodoPathPatternFilter(rawValue)
            case "tag", "hashtag":
                let tag = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased()
                if !tag.isEmpty { filter.selectedTags.insert(tag) }
            case "due":
                switch rawValue.lowercased() {
                case "overdue":
                    filter.due = .overdue
                case "week", "duethisweek", "soon", "7d":
                    filter.due = .dueThisWeek
                case "any", "hasduedate", "yes", "true":
                    filter.due = .hasDueDate
                case "all":
                    filter.due = .all
                default:
                    break
                }
            case "person", "assignee", "assigned":
                let lower = rawValue.lowercased()
                if lower == "unassigned" || lower == "none" {
                    filter.person = .unassigned
                    pendingPersonQuery = nil
                } else {
                    pendingPersonQuery = rawValue
                }
            case "scope":
                switch rawValue.lowercased() {
                case "notes", "notesonly":
                    filter.scope = .notesOnly
                case "contacts", "contactsonly", "crm":
                    filter.scope = .contactsOnly
                case "all":
                    filter.scope = .all
                default:
                    let cleaned = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    if !cleaned.isEmpty { filter.scope = .folder(cleaned) }
                }
            case "folder":
                let cleaned = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !cleaned.isEmpty { filter.scope = .folder(cleaned) }
            case "page":
                let cleaned = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !cleaned.isEmpty { filter.scope = .page(cleaned) }
            case "q", "query", "search":
                filter.searchQuery = rawValue
            case "sort":
                switch rawValue.lowercased() {
                case "recent", "mostrecent":
                    initialSort = .mostRecent
                case "oldest", "oldestfirst":
                    initialSort = .oldestFirst
                case "due", "duedate":
                    initialSort = .dueDate
                case "name", "pagename", "title":
                    initialSort = .pageName
                case "count", "mosttodos":
                    initialSort = .mostTodos
                default:
                    break
                }
            default:
                if let prop = TodoPropertyFilter(key: rawKey, value: rawValue) {
                    filter.propertyFilters.removeAll { $0.normalizedKey == prop.normalizedKey }
                    filter.propertyFilters.append(prop)
                }
            }
        }

        return TodoViewLaunch(
            title: effectiveTitle,
            initialFilter: filter,
            initialSort: initialSort,
            pendingPersonQuery: pendingPersonQuery
        )
    }

    static func makeURL(rawQuery: String, label: String?) -> URL? {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = "open"
        var items = [URLQueryItem(name: "query", value: rawQuery)]
        if let label, !label.isEmpty {
            items.append(URLQueryItem(name: "label", value: label))
        }
        components.queryItems = items
        return components.url
    }

    static func parseURL(_ url: URL) -> TodoViewLaunch? {
        guard url.scheme == urlScheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let query = components.queryItems?.first(where: { $0.name == "query" })?.value ?? ""
        let label = components.queryItems?.first(where: { $0.name == "label" })?.value
        return parseLaunch(rawQuery: query, label: label)
    }
}

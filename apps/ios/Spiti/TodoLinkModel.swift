import Foundation

struct TodoViewLaunch: Equatable, Hashable {
    let title: String?
    let initialFilter: WorkspaceFilterState
    let initialSort: TodoSortOption?
    let pendingPersonQuery: String?

    static let unfiltered = TodoViewLaunch(
        title: nil,
        initialFilter: WorkspaceFilterState(),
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
        let parsed = WorkspaceFilterQueryParser.parse(rawQuery: rawQuery, reservedExtraKeys: ["sort"])

        var initialSort: TodoSortOption?
        if let rawSort = parsed.extraParams["sort"]?.lowercased() {
            switch rawSort {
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
        }

        return TodoViewLaunch(
            title: effectiveTitle,
            initialFilter: parsed.filter,
            initialSort: initialSort,
            pendingPersonQuery: parsed.pendingPersonQuery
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

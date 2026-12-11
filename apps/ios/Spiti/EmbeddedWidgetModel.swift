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

enum EmbeddedWidgetItemType: String, CaseIterable, Identifiable, Hashable {
    case notes
    case todos
    case contacts
    case all

    var id: String { rawValue }

    var label: String {
        switch self {
        case .notes: return "Notes"
        case .todos: return "Checkboxes"
        case .contacts: return "Contacts"
        case .all: return "All Pages"
        }
    }

    var defaultTitle: String {
        switch self {
        case .notes: return "Recently Modified"
        case .todos: return "Recent Checkboxes"
        case .contacts: return "Recent Contacts"
        case .all: return "Recently Modified"
        }
    }

    var systemImage: String {
        switch self {
        case .notes: return "clock"
        case .todos: return "checklist"
        case .contacts: return "person.crop.circle"
        case .all: return "clock"
        }
    }

    var emptyMessage: String {
        switch self {
        case .notes: return "No recently modified notes yet."
        case .todos: return "No matching checkboxes."
        case .contacts: return "No matching contacts."
        case .all: return "No recently modified items yet."
        }
    }

    static func parse(_ raw: String) -> EmbeddedWidgetItemType? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "note", "notes", "page", "pages":
            return .notes
        case "todo", "todos", "checkbox", "checkboxes", "task", "tasks", "checklist":
            return .todos
        case "contact", "contacts", "people":
            return .contacts
        case "all", "any":
            return .all
        default:
            return nil
        }
    }
}

enum EmbeddedWidgetGroupBy: String, CaseIterable, Identifiable, Hashable {
    case none
    case page
    case person
    case folder

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "None"
        case .page: return "Page"
        case .person: return "Person"
        case .folder: return "Folder"
        }
    }

    static func parse(_ raw: String) -> EmbeddedWidgetGroupBy? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "none", "flat", "off", "false":
            return EmbeddedWidgetGroupBy.none
        case "page", "note", "file", "source":
            return .page
        case "person", "assignee", "assigned", "assignedto", "assigned_to", "assigned-to", "member", "people":
            return .person
        case "folder", "directory", "dir", "path":
            return .folder
        default:
            return nil
        }
    }
}

struct EmbeddedWidgetConfig: Equatable, Hashable {
    var title: String?
    var itemType: EmbeddedWidgetItemType?
    var groupBy: EmbeddedWidgetGroupBy?
    var limit: Int?
    var pathPattern: String?
    var tags: [String] = []
    var person: String?
    var excludePinned: Bool?
    var includeContacts: Bool?
    var days: Int?
    var hasInvalidPattern: Bool = false

    var resolvedItemType: EmbeddedWidgetItemType {
        itemType ?? .notes
    }

    var resolvedGroupBy: EmbeddedWidgetGroupBy {
        groupBy ?? .none
    }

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
            case "title", "heading", "name":
                config.title = value
            case "type", "itemtype", "item_type", "item-type", "items", "kind":
                if let parsed = EmbeddedWidgetItemType.parse(value) {
                    config.itemType = parsed
                }
            case "groupby", "group_by", "group-by", "group":
                if let parsed = EmbeddedWidgetGroupBy.parse(value) {
                    config.groupBy = parsed
                }
            case "limit", "max":
                if let n = Int(value), n >= 1 {
                    config.limit = n
                }
            case "path", "folder":
                config.pathPattern = value
                if let filter = TodoPathPatternFilter(value) {
                    config.hasInvalidPattern = filter.usesFallbackPrefix
                }
            case "tag", "tags", "hashtag", "hashtags":
                let parsedTags = value
                    .split { $0 == "," || $0 == " " }
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased() }
                    .filter { !$0.isEmpty }
                for tag in parsedTags where !config.tags.contains(tag) {
                    config.tags.append(tag)
                }
            case "person", "assignee", "assigned", "assignedto", "assigned_to", "assigned-to":
                config.person = value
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

    func serializedMarkdown(kind: EmbeddedWidgetKind) -> String {
        var lines: [String] = []
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            lines.append("title: \(title)")
        }
        if kind == .recent, let itemType, itemType != .notes {
            lines.append("type: \(itemType.rawValue)")
        }
        if kind == .recent, let groupBy, groupBy != .none {
            lines.append("groupBy: \(groupBy.rawValue)")
        }
        if let pathPattern = pathPattern?.trimmingCharacters(in: .whitespacesAndNewlines), !pathPattern.isEmpty {
            lines.append("path: \(pathPattern)")
        }
        if !tags.isEmpty {
            lines.append("tags: \(tags.joined(separator: ", "))")
        }
        if let person = person?.trimmingCharacters(in: .whitespacesAndNewlines), !person.isEmpty {
            lines.append("person: \(person)")
        }
        if let limit {
            lines.append("limit: \(limit)")
        }
        if let excludePinned {
            lines.append("excludePinned: \(excludePinned ? "true" : "false")")
        }
        if let includeContacts {
            lines.append("includeContacts: \(includeContacts ? "true" : "false")")
        }
        if let days {
            lines.append("days: \(days)")
        }
        if lines.isEmpty {
            return "```\(kind.rawValue)\n```"
        }
        return "```\(kind.rawValue)\n\(lines.joined(separator: "\n"))\n```"
    }

    private static func parseBool(_ raw: String) -> Bool? {
        switch raw.lowercased() {
        case "true", "yes", "1", "on": return true
        case "false", "no", "0", "off": return false
        default: return nil
        }
    }
}

struct EmbeddedWidgetTodoRow: Equatable, Identifiable, Hashable {
    let id: String
    let pagePath: String
    let pageTitle: String
    let pageIcon: String?
    let isContact: Bool
    let updatedAt: Date
    let item: WorkspaceTodoItem
    let assigneeLabels: [String]
}

struct EmbeddedWidgetTodoGroup: Equatable, Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String?
    let systemImage: String
    let icon: String?
    let targetPath: String?
    let items: [EmbeddedWidgetTodoRow]
}

struct EmbeddedWidgetEntryGroup: Equatable, Identifiable, Hashable {
    let id: String
    let title: String
    let systemImage: String
    let entries: [WorkspaceEntrySummary]
}

enum EmbeddedWidgetContent: Equatable {
    case entries([WorkspaceEntrySummary])
    case groupedEntries([EmbeddedWidgetEntryGroup])
    case todos([EmbeddedWidgetTodoRow])
    case groupedTodos([EmbeddedWidgetTodoGroup])

    var isEmpty: Bool {
        switch self {
        case .entries(let list): return list.isEmpty
        case .groupedEntries(let groups): return groups.allSatisfy(\.entries.isEmpty)
        case .todos(let list): return list.isEmpty
        case .groupedTodos(let groups): return groups.allSatisfy(\.items.isEmpty)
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

struct EmbeddedWidgetEditTarget: Identifiable {
    let block: EmbeddedWidgetBlock
    private let originalBody: String
    private let originalFence: String

    var id: String { block.id }

    init?(block: EmbeddedWidgetBlock, body: String) {
        guard EmbeddedWidgetParser.parse(body).contains(block) else { return nil }
        self.block = block
        originalBody = body
        originalFence = (body as NSString).substring(with: block.fullRange)
    }

    func updating(_ body: String, replacement: String) -> String? {
        let source = body as NSString
        let range: NSRange
        if originalBody.utf16.elementsEqual(body.utf16) {
            range = block.fullRange
        } else {
            let original = originalBody as NSString
            let originalMatches = EmbeddedWidgetParser.parse(originalBody).filter {
                $0.kind == block.kind && original.substring(with: $0.fullRange).utf16.elementsEqual(originalFence.utf16)
            }
            guard originalMatches.count == 1 else { return nil }
            let matches = EmbeddedWidgetParser.parse(body).filter {
                $0.kind == block.kind && source.substring(with: $0.fullRange).utf16.elementsEqual(originalFence.utf16)
            }
            guard matches.count == 1 else { return nil }
            range = matches[0].fullRange
        }
        return source.replacingCharacters(in: range, with: replacement)
    }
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
        parse(body).contains {
            $0.kind == .recent && ($0.config.resolvedItemType == .notes || $0.config.resolvedItemType == .all)
        }
    }
}

enum EmbeddedWidgetEvaluator {
    static func content(
        for block: EmbeddedWidgetBlock,
        in index: WorkspaceIndex,
        roster: HouseholdRoster? = nil,
        hostingPath: String?,
        documentHasPinnedWidget: Bool,
        now: Date = Date()
    ) -> EmbeddedWidgetContent {
        if block.kind == .recent && block.config.resolvedItemType == .todos {
            return evaluateRecentTodos(for: block, in: index, roster: roster)
        }

        let matchedEntries = entries(
            for: block,
            in: index,
            hostingPath: hostingPath,
            documentHasPinnedWidget: documentHasPinnedWidget,
            now: now
        )

        if block.kind == .recent {
            switch block.config.resolvedGroupBy {
            case .folder:
                return .groupedEntries(groupEntriesByFolder(matchedEntries))
            case .person:
                return .groupedEntries(groupEntriesByPerson(matchedEntries, todos: index.todos, roster: roster))
            case .none, .page:
                return .entries(matchedEntries)
            }
        }
        return .entries(matchedEntries)
    }

    static func entries(
        for block: EmbeddedWidgetBlock,
        in index: WorkspaceIndex,
        hostingPath: String?,
        documentHasPinnedWidget: Bool,
        now: Date = Date()
    ) -> [WorkspaceEntrySummary] {
        let pathFilter = block.config.pathPattern.flatMap(TodoPathPatternFilter.init)
        let tagFilter = Set(block.config.tags.map { $0.lowercased() })
        var results: [WorkspaceEntrySummary]

        switch block.kind {
        case .pinned:
            let includeContacts = block.config.includeContacts ?? true
            results = index.pinnedItems.filter { entry in
                if !includeContacts && entry.isContact { return false }
                return true
            }
            if let pathFilter {
                results = results.filter { pathFilter.matches($0.path) }
            }
            if !tagFilter.isEmpty {
                results = results.filter { !tagFilter.isDisjoint(with: $0.tags) }
            }
            if let limit = block.config.limit {
                results = Array(results.prefix(limit))
            }

        case .recent:
            let itemType = block.config.resolvedItemType
            let excludePinned = block.config.excludePinned ?? documentHasPinnedWidget
            let includeContacts: Bool
            switch itemType {
            case .notes:
                includeContacts = block.config.includeContacts ?? false
            case .contacts, .all, .todos:
                includeContacts = true
            }
            let limit = block.config.limit ?? 10
            results = index.recentItems(
                limit: max(index.entries.count, limit + 5),
                excludingPinned: excludePinned,
                excludingContacts: !includeContacts
            )
            if itemType == .contacts {
                results = results.filter(\.isContact)
            }
            if let hostingPath, !hostingPath.isEmpty {
                results = results.filter { $0.path.caseInsensitiveCompare(hostingPath) != .orderedSame }
            }
            if let pathFilter {
                results = results.filter { pathFilter.matches($0.path) }
            }
            if !tagFilter.isEmpty {
                results = results.filter { !tagFilter.isDisjoint(with: $0.tags) }
            }
            results = Array(results.prefix(limit))

        case .due:
            let days = block.config.days ?? 7
            let includeContacts = block.config.includeContacts ?? true
            let excludePinned = block.config.excludePinned ?? false
            let limit = block.config.limit ?? 10
            results = index.upcomingDueItems(withinDays: days, now: now).filter { entry in
                if excludePinned && entry.isPinned { return false }
                if !includeContacts && entry.isContact { return false }
                return true
            }
            if let pathFilter {
                results = results.filter { pathFilter.matches($0.path) }
            }
            if !tagFilter.isEmpty {
                results = results.filter { !tagFilter.isDisjoint(with: $0.tags) }
            }
            results = Array(results.prefix(limit))
        }

        return results
    }

    private static func evaluateRecentTodos(
        for block: EmbeddedWidgetBlock,
        in index: WorkspaceIndex,
        roster: HouseholdRoster?
    ) -> EmbeddedWidgetContent {
        let snapshot = index.todos
        var filter = TodoFilterState()
        filter.pathPattern = block.config.pathPattern.flatMap(TodoPathPatternFilter.init)
        filter.selectedTags = Set(block.config.tags.map { $0.lowercased() })
        if block.config.includeContacts == false {
            filter.scope = .notesOnly
        }
        if let personQuery = block.config.person?.trimmingCharacters(in: .whitespacesAndNewlines), !personQuery.isEmpty {
            filter.person = resolvePersonFilter(personQuery, roster: roster, snapshot: snapshot)
        }

        let groups = snapshot.filteredAndSorted(filter: filter, sort: .mostRecent)
        let limit = block.config.limit ?? 10
        var rows: [EmbeddedWidgetTodoRow] = []
        rows.reserveCapacity(min(limit, 32))

        for group in groups {
            for item in group.items {
                let assignees = assigneeLabels(for: item, group: group, roster: roster, snapshot: snapshot)
                rows.append(EmbeddedWidgetTodoRow(
                    id: item.id,
                    pagePath: group.pagePath,
                    pageTitle: group.title,
                    pageIcon: group.icon,
                    isContact: group.isContact,
                    updatedAt: group.updatedAt,
                    item: item,
                    assigneeLabels: assignees
                ))
                if rows.count >= limit { break }
            }
            if rows.count >= limit { break }
        }

        switch block.config.resolvedGroupBy {
        case .none:
            return .todos(rows)

        case .page:
            var orderedPagePaths: [String] = []
            var byPage: [String: [EmbeddedWidgetTodoRow]] = [:]
            for row in rows {
                if byPage[row.pagePath] == nil { orderedPagePaths.append(row.pagePath) }
                byPage[row.pagePath, default: []].append(row)
            }
            let grouped = orderedPagePaths.compactMap { path -> EmbeddedWidgetTodoGroup? in
                guard let pageRows = byPage[path], let first = pageRows.first else { return nil }
                return EmbeddedWidgetTodoGroup(
                    id: "page::\(path)",
                    title: first.pageTitle,
                    subtitle: WorkspaceEntryRow.relativeTimestamp(for: first.updatedAt),
                    systemImage: first.isContact ? "person.crop.circle" : "doc.text",
                    icon: first.pageIcon,
                    targetPath: path,
                    items: pageRows
                )
            }
            return .groupedTodos(grouped)

        case .person:
            var orderedBuckets: [String] = []
            var byPerson: [String: [EmbeddedWidgetTodoRow]] = [:]
            var unassigned: [EmbeddedWidgetTodoRow] = []
            for row in rows {
                if row.assigneeLabels.isEmpty {
                    unassigned.append(row)
                } else {
                    for name in row.assigneeLabels {
                        if byPerson[name] == nil { orderedBuckets.append(name) }
                        byPerson[name, default: []].append(row)
                    }
                }
            }
            var grouped = orderedBuckets.compactMap { name -> EmbeddedWidgetTodoGroup? in
                guard let personRows = byPerson[name] else { return nil }
                return EmbeddedWidgetTodoGroup(
                    id: "person::\(name)",
                    title: name,
                    subtitle: nil,
                    systemImage: "person.fill",
                    icon: nil,
                    targetPath: nil,
                    items: personRows
                )
            }
            if !unassigned.isEmpty {
                grouped.append(EmbeddedWidgetTodoGroup(
                    id: "person::__unassigned__",
                    title: "Unassigned",
                    subtitle: nil,
                    systemImage: "person.slash",
                    icon: nil,
                    targetPath: nil,
                    items: unassigned
                ))
            }
            return .groupedTodos(grouped)

        case .folder:
            var orderedFolders: [String] = []
            var byFolder: [String: [EmbeddedWidgetTodoRow]] = [:]
            for row in rows {
                let folder = folderDisplayName(for: row.pagePath, isContact: row.isContact)
                if byFolder[folder] == nil { orderedFolders.append(folder) }
                byFolder[folder, default: []].append(row)
            }
            let grouped = orderedFolders.compactMap { folder -> EmbeddedWidgetTodoGroup? in
                guard let folderRows = byFolder[folder] else { return nil }
                return EmbeddedWidgetTodoGroup(
                    id: "folder::\(folder)",
                    title: folder,
                    subtitle: nil,
                    systemImage: folder == "Contacts" ? "person.crop.circle" : "folder",
                    icon: nil,
                    targetPath: nil,
                    items: folderRows
                )
            }
            return .groupedTodos(grouped)
        }
    }

    private static func groupEntriesByFolder(_ entries: [WorkspaceEntrySummary]) -> [EmbeddedWidgetEntryGroup] {
        var order: [String] = []
        var buckets: [String: [WorkspaceEntrySummary]] = [:]
        for entry in entries {
            let folder = folderDisplayName(for: entry.path, isContact: entry.isContact)
            if buckets[folder] == nil { order.append(folder) }
            buckets[folder, default: []].append(entry)
        }
        return order.compactMap { folder in
            guard let items = buckets[folder] else { return nil }
            return EmbeddedWidgetEntryGroup(
                id: "folder::\(folder)",
                title: folder,
                systemImage: folder == "Contacts" ? "person.crop.circle" : "folder",
                entries: items
            )
        }
    }

    private static func groupEntriesByPerson(
        _ entries: [WorkspaceEntrySummary],
        todos: WorkspaceTodoSnapshot,
        roster: HouseholdRoster?
    ) -> [EmbeddedWidgetEntryGroup] {
        let groupByPath = Dictionary(uniqueKeysWithValues: todos.groups.map { ($0.pagePath.lowercased(), $0) })
        var order: [String] = []
        var buckets: [String: [WorkspaceEntrySummary]] = [:]
        var unassigned: [WorkspaceEntrySummary] = []

        for entry in entries {
            if let todoGroup = groupByPath[entry.path.lowercased()],
               let memberID = todoGroup.assignedToMemberID {
                let name = displayName(for: memberID, fallback: todoGroup.assignedToFallbackName, roster: roster, snapshot: todos)
                if buckets[name] == nil { order.append(name) }
                buckets[name, default: []].append(entry)
            } else {
                unassigned.append(entry)
            }
        }
        var result = order.compactMap { name -> EmbeddedWidgetEntryGroup? in
            guard let items = buckets[name] else { return nil }
            return EmbeddedWidgetEntryGroup(
                id: "person::\(name)",
                title: name,
                systemImage: "person.fill",
                entries: items
            )
        }
        if !unassigned.isEmpty {
            result.append(EmbeddedWidgetEntryGroup(
                id: "person::__unassigned__",
                title: "Unassigned",
                systemImage: "person.slash",
                entries: unassigned
            ))
        }
        return result
    }

    private static func resolvePersonFilter(
        _ rawQuery: String,
        roster: HouseholdRoster?,
        snapshot: WorkspaceTodoSnapshot
    ) -> TodoPersonFilter {
        let lower = rawQuery.lowercased()
        if lower == "unassigned" || lower == "none" {
            return .unassigned
        }
        if lower == "me" || lower == "mine" {
            if let me = roster?.currentMember {
                return .member(me.id)
            }
            return .all
        }
        if let member = roster?.members.first(where: { $0.name.lowercased() == lower }) {
            return .member(member.id)
        }
        if let match = snapshot.fallbackNamesByMemberID.first(where: { $0.value.lowercased() == lower }) {
            return .member(match.key)
        }
        return .unassigned
    }

    private static func assigneeLabels(
        for item: WorkspaceTodoItem,
        group: WorkspaceTodoPageGroup,
        roster: HouseholdRoster?,
        snapshot: WorkspaceTodoSnapshot
    ) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        for id in item.effectiveMemberIDs {
            let label = displayName(for: id, fallback: group.assignedToFallbackName, roster: roster, snapshot: snapshot)
            if seen.insert(label.lowercased()).inserted {
                names.append(label)
            }
        }
        for fallback in item.mentionedFallbackNames where !fallback.isEmpty {
            if seen.insert(fallback.lowercased()).inserted {
                names.append(fallback)
            }
        }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private static func displayName(
        for memberID: UUID,
        fallback: String?,
        roster: HouseholdRoster?,
        snapshot: WorkspaceTodoSnapshot
    ) -> String {
        if let roster, let member = roster.members.first(where: { $0.id == memberID }) {
            return member.choiceLabel(in: roster)
        }
        if let cached = snapshot.fallbackNamesByMemberID[memberID], !cached.isEmpty {
            return cached
        }
        if let fallback, !fallback.isEmpty {
            return fallback
        }
        return "Member"
    }

    private static func folderDisplayName(for path: String, isContact: Bool) -> String {
        if isContact {
            return "Contacts"
        }
        let dir = WorkspacePath.parentDirectory(of: path)
        if dir.isEmpty { return "Home" }
        return dir
    }
}

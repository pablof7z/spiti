import Foundation

struct WorkspacePropertyFilter: Equatable, Hashable, Identifiable {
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

struct WorkspacePathPatternFilter: Equatable, Hashable {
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

    static func == (lhs: WorkspacePathPatternFilter, rhs: WorkspacePathPatternFilter) -> Bool {
        lhs.rawPattern == rhs.rawPattern
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(rawPattern)
    }
}

struct WorkspaceFilterPageOption: Equatable, Identifiable, Hashable {
    let path: String
    let title: String
    let count: Int

    var id: String { path }
}

enum WorkspaceDueFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case overdue
    case dueThisWeek
    case hasDueDate

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "Any Due Date"
        case .overdue: return "Overdue"
        case .dueThisWeek: return "Due This Week"
        case .hasDueDate: return "Has Due Date"
        }
    }

    var chipLabel: String {
        switch self {
        case .all: return "Any Due"
        case .overdue: return "Overdue"
        case .dueThisWeek: return "Due Soon"
        case .hasDueDate: return "Has Due Date"
        }
    }
}

enum WorkspacePersonFilter: Equatable, Hashable {
    case all
    case member(UUID)
    case unassigned
}

enum WorkspaceScopeFilter: Equatable, Hashable {
    case all
    case notesOnly
    case contactsOnly
    case folder(String)
    case page(String)
}

struct WorkspaceFilterState: Equatable, Hashable {
    var searchQuery: String = ""
    var due: WorkspaceDueFilter = .all
    var selectedTags: Set<String> = []
    var person: WorkspacePersonFilter = .all
    var scope: WorkspaceScopeFilter = .all
    var pathPattern: WorkspacePathPatternFilter? = nil
    var propertyFilters: [WorkspacePropertyFilter] = []

    init(
        searchQuery: String = "",
        due: WorkspaceDueFilter = .all,
        selectedTags: Set<String> = [],
        person: WorkspacePersonFilter = .all,
        scope: WorkspaceScopeFilter = .all,
        pathPattern: WorkspacePathPatternFilter? = nil,
        propertyFilters: [WorkspacePropertyFilter] = []
    ) {
        self.searchQuery = searchQuery
        self.due = due
        self.selectedTags = selectedTags
        self.person = person
        self.scope = scope
        self.pathPattern = pathPattern
        self.propertyFilters = propertyFilters
    }

    init(
        searchQuery: String = "",
        due: WorkspaceDueFilter = .all,
        selectedTag: String?,
        person: WorkspacePersonFilter = .all,
        scope: WorkspaceScopeFilter = .all,
        pathPattern: WorkspacePathPatternFilter? = nil,
        propertyFilters: [WorkspacePropertyFilter] = []
    ) {
        self.init(
            searchQuery: searchQuery,
            due: due,
            selectedTags: selectedTag.map { [$0] } ?? [],
            person: person,
            scope: scope,
            pathPattern: pathPattern,
            propertyFilters: propertyFilters
        )
    }

    var selectedTag: String? {
        get { selectedTags.sorted().first }
        set {
            if let value = newValue?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased(),
               !value.isEmpty {
                selectedTags = [value]
            } else {
                selectedTags = []
            }
        }
    }

    var sortedSelectedTags: [String] {
        selectedTags.sorted()
    }

    var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var activeFacetCount: Int {
        var count = 0
        if due != .all { count += 1 }
        count += selectedTags.count
        if person != .all { count += 1 }
        if scope != .all { count += 1 }
        if pathPattern != nil { count += 1 }
        count += propertyFilters.count
        return count
    }

    var hasFacetFilters: Bool {
        activeFacetCount > 0
    }

    var hasAnyFilter: Bool {
        hasFacetFilters || !trimmedQuery.isEmpty
    }

    mutating func resetFacets() {
        due = .all
        selectedTags = []
        person = .all
        scope = .all
        pathPattern = nil
        propertyFilters = []
    }

    mutating func reset() {
        searchQuery = ""
        resetFacets()
    }
}

struct WorkspaceFilterFacets: Equatable {
    static let empty = WorkspaceFilterFacets(
        tags: [],
        folders: [],
        pages: [],
        mentionedMemberIDs: [],
        fallbackNamesByMemberID: [:]
    )

    let tags: [WorkspaceTagSummary]
    let folders: [String]
    let pages: [WorkspaceFilterPageOption]
    let mentionedMemberIDs: Set<UUID>
    let fallbackNamesByMemberID: [UUID: String]
}

struct WorkspacePageFilterMetadata {
    let blocks: [MarkdownBlock]
    let nonChecklistTags: [String]
    let nonChecklistTagSet: Set<String>
    let allPageTags: [String]
    let allPageTagSet: Set<String>
    let assignedToMemberID: UUID?
    let assignedToFallbackName: String?
    let bodyMentionedMemberIDs: Set<UUID>
    let bodyMentionedFallbackNames: [String]
    let effectiveMemberIDs: Set<UUID>
    let fallbackNames: [UUID: String]
    let topLevelFolder: String?
    let frontmatterProperties: [String: String]

    private static let mentionRegex = try! NSRegularExpression(
        pattern: #"\[@([^\[\]\r\n]+)\]\(household-member:([0-9a-fA-F-]{36})\)"#
    )

    static func extract(summary: WorkspaceEntrySummary, document: NoteDocument) -> WorkspacePageFilterMetadata {
        let blocks = MarkdownBlocks.parse(document.body)
        let assignedRef = document.assignedTo
        let assignedID = assignedRef.flatMap(HouseholdMember.id(for:))
        let assignedFallback = assignedRef.map(HouseholdMember.fallbackName(for:))

        var nonChecklistOrdered: [String] = []
        var nonChecklistSet = Set<String>()
        var allTagsOrdered: [String] = []
        var allTagsSet = Set<String>()

        var fallbackNames: [UUID: String] = [:]
        if let assignedID, let assignedFallback, !assignedFallback.isEmpty {
            fallbackNames[assignedID] = assignedFallback
        }

        var bodyMentionedIDs = Set<UUID>()
        var bodyMentionedNames: [String] = []

        for block in blocks where block.kind != .codeBlock {
            for tag in WorkspaceHashtags.extract(from: block.rawText) {
                if allTagsSet.insert(tag).inserted {
                    allTagsOrdered.append(tag)
                }
                if !block.isChecklist && nonChecklistSet.insert(tag).inserted {
                    nonChecklistOrdered.append(tag)
                }
            }
            for mention in extractMentions(from: block.rawText) {
                bodyMentionedIDs.insert(mention.id)
                bodyMentionedNames.append(mention.name)
                if fallbackNames[mention.id] == nil {
                    fallbackNames[mention.id] = mention.name
                }
            }
        }

        var effectiveMemberIDs = bodyMentionedIDs
        if let assignedID {
            effectiveMemberIDs.insert(assignedID)
        }

        var frontmatterProperties: [String: String] = [:]
        for prop in document.customProperties {
            let key = prop.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let val = prop.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && !val.isEmpty {
                frontmatterProperties[key] = val
            }
        }
        if let dueStr = document.dueDateString {
            frontmatterProperties["due"] = dueStr
        }
        if let dateStr = document.calendarDateString {
            frontmatterProperties["date"] = dateStr
        }
        if let rangeStr = document.dateRangeString {
            frontmatterProperties["date-range"] = rangeStr
        }
        if document.isPinned {
            frontmatterProperties["pinned"] = "true"
        }
        if let icon = document.icon {
            frontmatterProperties["icon"] = icon
        }

        return WorkspacePageFilterMetadata(
            blocks: blocks,
            nonChecklistTags: nonChecklistOrdered,
            nonChecklistTagSet: nonChecklistSet,
            allPageTags: allTagsOrdered,
            allPageTagSet: allTagsSet,
            assignedToMemberID: assignedID,
            assignedToFallbackName: assignedFallback,
            bodyMentionedMemberIDs: bodyMentionedIDs,
            bodyMentionedFallbackNames: bodyMentionedNames,
            effectiveMemberIDs: effectiveMemberIDs,
            fallbackNames: fallbackNames,
            topLevelFolder: topLevelFolder(for: summary.path),
            frontmatterProperties: frontmatterProperties
        )
    }

    static func extractMentions(from text: String) -> [(id: UUID, name: String)] {
        let ns = text as NSString
        let matches = mentionRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.compactMap { match in
            let name = ns.substring(with: match.range(at: 1))
            let uuidString = ns.substring(with: match.range(at: 2))
            guard let id = UUID(uuidString: uuidString) else { return nil }
            return (id, name)
        }
    }

    static func topLevelFolder(for path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        return parts.first
    }
}

enum WorkspaceFilterMatcher {
    struct PreparedQuery {
        let query: String
        let queryTag: String?
        let typoQuery: TypoQuery?
        let normalizedTags: Set<String>
        let startOfToday: Date
        let weekCutoff: Date

        init(filter: WorkspaceFilterState, now: Date, calendar: Calendar) {
            let trimmed = filter.trimmedQuery
            self.query = trimmed
            self.queryTag = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()).lowercased() : nil
            self.typoQuery = trimmed.isEmpty ? nil : TypoQuery(trimmed)
            self.normalizedTags = Set(
                filter.selectedTags
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased() }
                    .filter { !$0.isEmpty }
            )
            let startOfToday = calendar.startOfDay(for: now)
            self.startOfToday = startOfToday
            self.weekCutoff = calendar.date(byAdding: .day, value: 7, to: startOfToday) ?? startOfToday
        }
    }

    static func matchesScope(
        isContact: Bool,
        topLevelFolder: String?,
        pagePath: String,
        scope: WorkspaceScopeFilter
    ) -> Bool {
        switch scope {
        case .all:
            return true
        case .notesOnly:
            return !isContact
        case .contactsOnly:
            return isContact
        case .folder(let folder):
            return topLevelFolder?.caseInsensitiveCompare(folder) == .orderedSame
        case .page(let path):
            return pagePath.caseInsensitiveCompare(path) == .orderedSame
        }
    }

    static func matchesDue(
        dueDate: Date?,
        due: WorkspaceDueFilter,
        prepared: PreparedQuery,
        calendar: Calendar
    ) -> Bool {
        switch due {
        case .all:
            return true
        case .hasDueDate:
            return dueDate != nil
        case .overdue:
            guard let dueDate else { return false }
            return calendar.startOfDay(for: dueDate) < prepared.startOfToday
        case .dueThisWeek:
            guard let dueDate else { return false }
            return calendar.startOfDay(for: dueDate) <= prepared.weekCutoff
        }
    }

    static func matchesPathPattern(
        pagePath: String,
        pathPattern: WorkspacePathPatternFilter?
    ) -> Bool {
        guard let pathPattern else { return true }
        return pathPattern.matches(pagePath)
    }

    static func matchesPropertyFilters(
        frontmatterProperties: [String: String],
        propertyFilters: [WorkspacePropertyFilter]
    ) -> Bool {
        guard !propertyFilters.isEmpty else { return true }
        return propertyFilters.allSatisfy { prop in
            guard let value = frontmatterProperties[prop.normalizedKey] else { return false }
            return value.caseInsensitiveCompare(prop.value) == .orderedSame
        }
    }

    static func matchesTags(
        effectiveTags: Set<String>,
        prepared: PreparedQuery
    ) -> Bool {
        prepared.normalizedTags.isEmpty || !prepared.normalizedTags.isDisjoint(with: effectiveTags)
    }

    static func matchesPerson(
        effectiveMemberIDs: Set<UUID>,
        person: WorkspacePersonFilter
    ) -> Bool {
        switch person {
        case .all:
            return true
        case .member(let id):
            return effectiveMemberIDs.contains(id)
        case .unassigned:
            return effectiveMemberIDs.isEmpty
        }
    }

    static func matchesSearchFields(
        prepared: PreparedQuery,
        tags: some Collection<String>,
        exactFields: [String],
        typoFields: [String]
    ) -> Bool {
        guard !prepared.query.isEmpty else { return true }
        if let queryTag = prepared.queryTag, !queryTag.isEmpty,
           tags.contains(where: { $0.contains(queryTag) }) {
            return true
        }
        if exactFields.contains(where: { $0.localizedCaseInsensitiveContains(prepared.query) }) {
            return true
        }
        if let typoQuery = prepared.typoQuery,
           typoFields.contains(where: typoQuery.matches) {
            return true
        }
        return false
    }
}

enum WorkspaceFilterQueryParser {
    struct ParsedResult {
        var filter: WorkspaceFilterState
        var pendingPersonQuery: String?
        var extraParams: [String: String]
    }

    static func parse(rawQuery: String, reservedExtraKeys: Set<String> = []) -> ParsedResult {
        let trimmedQuery = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var filter = WorkspaceFilterState()
        var pendingPersonQuery: String?
        var extraParams: [String: String] = [:]

        guard !trimmedQuery.isEmpty else {
            return ParsedResult(filter: filter, pendingPersonQuery: nil, extraParams: [:])
        }

        let segments = trimmedQuery.split { $0 == "," || $0 == "&" }
        for segment in segments {
            guard let eq = segment.firstIndex(of: "=") else { continue }
            let rawKey = String(segment[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawValue = String(segment[segment.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawKey.isEmpty, !rawValue.isEmpty else { continue }

            let key = rawKey.lowercased()
            if reservedExtraKeys.contains(key) {
                extraParams[key] = rawValue
                continue
            }

            switch key {
            case "path":
                filter.pathPattern = WorkspacePathPatternFilter(rawValue)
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
            default:
                if let prop = WorkspacePropertyFilter(key: rawKey, value: rawValue) {
                    filter.propertyFilters.removeAll { $0.normalizedKey == prop.normalizedKey }
                    filter.propertyFilters.append(prop)
                }
            }
        }

        return ParsedResult(
            filter: filter,
            pendingPersonQuery: pendingPersonQuery,
            extraParams: extraParams
        )
    }
}

// Backwards-compatible aliases so Todos call sites and tests remain source-compatible.
typealias TodoPropertyFilter = WorkspacePropertyFilter
typealias TodoPathPatternFilter = WorkspacePathPatternFilter
typealias WorkspaceTodoPageOption = WorkspaceFilterPageOption
typealias TodoDueFilter = WorkspaceDueFilter
typealias TodoPersonFilter = WorkspacePersonFilter
typealias TodoScopeFilter = WorkspaceScopeFilter
typealias TodoFilterState = WorkspaceFilterState

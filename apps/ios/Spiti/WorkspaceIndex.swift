import Foundation

struct WorkspaceTagSummary: Equatable, Identifiable, Hashable {
    let tag: String
    let count: Int

    var id: String { tag }
    var display: String { "#\(tag)" }
}

enum WorkspaceArchiveDisplay {
    static func titled(_ title: String, isArchived: Bool) -> String {
        guard isArchived else { return title }
        if title.hasSuffix(" (Archived)") { return title }
        return "\(title) (Archived)"
    }
}

struct WorkspaceEntrySummary: Equatable, Identifiable, Hashable {
    let path: String
    let title: String
    let preview: String?
    let updatedAt: Date
    let dueDateString: String?
    let dueDate: Date?
    let tags: [String]
    let isContact: Bool
    var isView: Bool = false
    let phone: String?
    let email: String?
    let role: String?
    let directoryLabel: String?
    let icon: String?
    let isPinned: Bool
    var checklistPreview: String?
    var shortDescription: String?
    var description: String?
    var createdAt: Date? = nil
    var calendarDate: Date? = nil
    var dateRange: WorkspaceDateRange? = nil
    var assignedMemberIDs: Set<UUID> = []
    var mentionedMemberIDs: Set<UUID> = []
    var frontmatterProperties: [String: String] = [:]
    var isDirectlyArchived: Bool = false
    var archivedAncestorPath: String? = nil
    var isHidden: Bool = false

    var id: String { path }

    var isArchived: Bool {
        isDirectlyArchived || archivedAncestorPath != nil
    }

    var displayTitle: String {
        WorkspaceArchiveDisplay.titled(title, isArchived: isArchived)
    }

    var statusProperty: String? {
        guard let raw = frontmatterProperties["status"]
            ?? frontmatterProperties.first(where: { $0.key.caseInsensitiveCompare("status") == .orderedSame })?.value
        else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func dueLabel(relativeTo now: Date = Date(), calendar: Calendar = .current) -> (text: String, isOverdue: Bool, isToday: Bool)? {
        guard let dueDate else { return nil }
        let today = calendar.startOfDay(for: now)
        let target = calendar.startOfDay(for: dueDate)
        let days = calendar.dateComponents([.day], from: today, to: target).day ?? 0
        if days < 0 {
            let overdueDays = abs(days)
            return (overdueDays == 1 ? "1 day overdue" : "\(overdueDays) days overdue", true, false)
        } else if days == 0 {
            return ("Due today", false, true)
        } else if days == 1 {
            return ("Due tomorrow", false, false)
        } else {
            return ("Due \(Self.dueDateFormatter.string(from: target))", false, false)
        }
    }

    private static let dueDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEE MMM d")
        return formatter
    }()
}

enum WorkspaceHashtags {
    private static let regex = try! NSRegularExpression(
        pattern: #"(^|[\s(\[{,:;])(#([\p{L}\p{N}][^\s]*))"#
    )
    private static let letterRegex = try! NSRegularExpression(pattern: #"\p{L}"#)
    private static let enclosingDelimiters: [String: String] = ["(": ")", "[": "]", "{": "}"]
    private static let trailingPunctuation: Set<unichar> = [0x2E, 0x2C, 0x3B, 0x3A, 0x21, 0x3F] // . , ; : ! ?
    private static let codeSpanRegex = try! NSRegularExpression(pattern: #"`[^`\r\n]+`"#)
    private static let linkURLRegex = try! NSRegularExpression(pattern: #"\]\([^)\r\n]+\)"#)
    private static let bareURLRegex = try! NSRegularExpression(pattern: #"https?://\S+"#, options: .caseInsensitive)

    private static func trimTrailingPunctuation(
        in ns: NSString,
        hashRange: inout NSRange,
        nameRange: inout NSRange
    ) {
        while nameRange.length > 0,
              trailingPunctuation.contains(ns.character(at: nameRange.location + nameRange.length - 1)) {
            hashRange.length -= 1
            nameRange.length -= 1
        }
    }

    static func spans(in body: String) -> [(range: NSRange, tag: String)] {
        let ns = body as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard full.length > 0 else { return [] }

        let excluded = codeSpanRegex.matches(in: body, range: full).map(\.range)
            + linkURLRegex.matches(in: body, range: full).map(\.range)
            + bareURLRegex.matches(in: body, range: full).map(\.range)

        var results: [(NSRange, String)] = []
        for match in regex.matches(in: body, range: full) {
            var hashRange = match.range(at: 2)
            var nameRange = match.range(at: 3)
            let opening = ns.substring(with: match.range(at: 1))
            trimTrailingPunctuation(in: ns, hashRange: &hashRange, nameRange: &nameRange)
            if let closing = enclosingDelimiters[opening],
               nameRange.length > 0,
               ns.substring(with: nameRange).hasSuffix(closing) {
                hashRange.length -= 1
                nameRange.length -= 1
                trimTrailingPunctuation(in: ns, hashRange: &hashRange, nameRange: &nameRange)
            }
            guard nameRange.length > 0 else { continue }
            guard letterRegex.firstMatch(in: body, range: nameRange) != nil else { continue }
            if excluded.contains(where: { NSIntersectionRange($0, hashRange).length > 0 }) {
                continue
            }
            let rawTag = ns.substring(with: nameRange).lowercased()
            results.append((hashRange, rawTag))
        }
        return results
    }

    static func extract(from body: String) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for (_, tag) in spans(in: body) {
            if seen.insert(tag).inserted {
                ordered.append(tag)
            }
        }
        return ordered
    }
}

struct WorkspacePropertyKeySummary: Equatable, Hashable, Identifiable {
    let key: String
    let count: Int
    var id: String { key.lowercased() }
}

struct WorkspacePropertyValueSummary: Equatable, Hashable, Identifiable {
    let value: String
    let count: Int
    var id: String { value.lowercased() }
}

struct WorkspaceIndex {
    let entries: [WorkspaceEntrySummary]
    let allTags: [WorkspaceTagSummary]
    let contactTags: [WorkspaceTagSummary]
    let todos: WorkspaceTodoSnapshot
    let calendar: WorkspaceCalendarSnapshot
    let allPropertyKeys: [String]
    let summaryPropertyKeys: [String]
    let iconsByPath: [String: String]
    let pathCatalog: LogicalPathCatalog
    private let searchIndexBox: LazySearchIndexBox
    private let entriesByLowerPath: [String: WorkspaceEntrySummary]

    var searchIndex: WorkspaceSearchIndex {
        searchIndexBox.get()
    }

    private final class LazySearchIndexBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cached: WorkspaceSearchIndex?
        private var builder: (() -> WorkspaceSearchIndex)?

        init(_ builder: @escaping () -> WorkspaceSearchIndex) {
            self.builder = builder
        }

        func get() -> WorkspaceSearchIndex {
            lock.lock()
            defer { lock.unlock() }
            if let cached { return cached }
            let built = builder!()
            cached = built
            builder = nil
            return built
        }
    }

    init(
        entries: [WorkspaceEntrySummary],
        allTags: [WorkspaceTagSummary],
        contactTags: [WorkspaceTagSummary],
        todos: WorkspaceTodoSnapshot = .empty,
        calendar: WorkspaceCalendarSnapshot = .empty,
        allPropertyKeys: [String] = [],
        summaryPropertyKeys: [String] = [],
        pathCatalog existingPathCatalog: LogicalPathCatalog? = nil
    ) {
        self.entries = entries
        self.allTags = allTags
        self.contactTags = contactTags
        self.todos = todos
        self.calendar = calendar
        self.allPropertyKeys = allPropertyKeys
        self.summaryPropertyKeys = summaryPropertyKeys
        self.iconsByPath = Dictionary(entries.compactMap { entry in
            entry.icon.map { (entry.path.lowercased(), $0) }
        }, uniquingKeysWith: { first, _ in first })
        let catalog = existingPathCatalog ?? LogicalPathCatalog(storagePaths: entries.map(\.path))
        self.pathCatalog = catalog
        let byLowerPath = Dictionary(
            entries.map { ($0.path.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.entriesByLowerPath = byLowerPath
        self.searchIndexBox = LazySearchIndexBox {
            WorkspaceSearchIndex.build(
                entries: entries,
                entriesByLowerPath: byLowerPath,
                pathCatalog: catalog,
                todos: todos,
                calendar: calendar
            )
        }
    }

    func entry(forPath path: String) -> WorkspaceEntrySummary? {
        entriesByLowerPath[path.lowercased()]
    }

    func isContact(path: String) -> Bool {
        entry(forPath: path)?.isContact ?? false
    }

    func isView(path: String) -> Bool {
        entry(forPath: path)?.isView ?? false
    }

    /// Distinct frontmatter property keys used across non-view notes in this group,
    /// ordered by frequency descending then alphabetically.
    func propertyKeySummaries() -> [WorkspacePropertyKeySummary] {
        var displayKeyByCanonical: [String: String] = [:]
        for key in summaryPropertyKeys {
            let canonical = WorkspaceSearchIndex.canonicalPropertyKey(key)
            if !canonical.isEmpty, displayKeyByCanonical[canonical] == nil {
                displayKeyByCanonical[canonical] = key
            }
        }
        var counts: [String: Int] = [:]
        for entry in entries where !entry.isView {
            for (rawKey, rawValue) in entry.frontmatterProperties {
                guard !rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let canonical = WorkspaceSearchIndex.canonicalPropertyKey(rawKey)
                guard !canonical.isEmpty else { continue }
                counts[canonical, default: 0] += 1
                if displayKeyByCanonical[canonical] == nil {
                    displayKeyByCanonical[canonical] = rawKey
                }
            }
        }
        return counts.compactMap { canonical, count -> WorkspacePropertyKeySummary? in
            guard let displayKey = displayKeyByCanonical[canonical] else { return nil }
            return WorkspacePropertyKeySummary(key: displayKey, count: count)
        }
        .sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.key.localizedCaseInsensitiveCompare(rhs.key) == .orderedAscending
        }
    }

    /// Distinct non-empty values used for `key` across non-view notes in this group,
    /// grouped case-insensitively and ordered by frequency descending then alphabetically.
    func propertyValueSummaries(forKey key: String) -> [WorkspacePropertyValueSummary] {
        let canonical = WorkspaceSearchIndex.canonicalPropertyKey(key)
        let lower = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !canonical.isEmpty || !lower.isEmpty else { return [] }

        var counts: [String: Int] = [:]
        var displayValueByLower: [String: String] = [:]
        for entry in entries where !entry.isView {
            guard let raw = entry.frontmatterProperties[canonical] ?? entry.frontmatterProperties[lower] else {
                continue
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let valueKey = trimmed.lowercased()
            counts[valueKey, default: 0] += 1
            if displayValueByLower[valueKey] == nil {
                displayValueByLower[valueKey] = trimmed
            }
        }
        return counts.compactMap { valueKey, count -> WorkspacePropertyValueSummary? in
            guard let displayValue = displayValueByLower[valueKey] else { return nil }
            return WorkspacePropertyValueSummary(value: displayValue, count: count)
        }
        .sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.value.localizedCaseInsensitiveCompare(rhs.value) == .orderedAscending
        }
    }

    static func build(
        paths: [String],
        textForPath: (String) -> String,
        modifiedAtForPath: (String) -> Date,
        createdAtForPath: (String) -> Date? = { _ in nil },
        roster: HouseholdRoster? = nil,
        isHiddenScope: ((String) -> Bool)? = nil
    ) -> WorkspaceIndex {
        var cache = PageCache()
        return cache.build(
            paths: paths,
            textForPath: textForPath,
            modifiedAtForPath: modifiedAtForPath,
            createdAtForPath: createdAtForPath,
            roster: roster,
            isHiddenScope: isHiddenScope
        )
    }

    struct PageCache {
        private(set) static var buildCount: Int = 0
        private var pages: [String: Page] = [:]
        private var calendar: Calendar?
        private var rosterSignature: WorkspaceMentions.RosterSignature?
        private(set) var pageBuildCount = 0

        mutating func build(
            paths: [String],
            textForPath: (String) -> String,
            modifiedAtForPath: (String) -> Date,
            createdAtForPath: (String) -> Date? = { _ in nil },
            roster: HouseholdRoster? = nil,
            isHiddenScope: ((String) -> Bool)? = nil,
            pathCatalog: LogicalPathCatalog? = nil
        ) -> WorkspaceIndex {
            Self.buildCount &+= 1
            let currentCalendar = Calendar.current
            let currentRosterSignature = WorkspaceMentions.RosterSignature(roster: roster)
            if calendar != currentCalendar || rosterSignature != currentRosterSignature {
                pages.removeAll()
                calendar = currentCalendar
                rosterSignature = currentRosterSignature
            }
            var livePages: [String: Page] = [:]
            livePages.reserveCapacity(paths.count)
            let ordered = paths.map { path in
                let source = textForPath(path)
                let date = modifiedAtForPath(path)
                let createdAt = createdAtForPath(path)
                let page: Page
                if let cached = pages[path],
                   cached.source == source,
                   cached.summary.updatedAt == date,
                   cached.summary.createdAt == createdAt {
                    page = cached
                } else {
                    pageBuildCount += 1
                    page = Page(
                        path: path,
                        source: source,
                        createdAt: createdAt,
                        updatedAt: date,
                        calendar: currentCalendar,
                        roster: roster
                    )
                }
                livePages[path] = page
                return page
            }
            pages = livePages
            return WorkspaceIndex.assemble(ordered, isHiddenScope: isHiddenScope, pathCatalog: pathCatalog)
        }
    }

    private struct Page {
        let source: String
        let summary: WorkspaceEntrySummary
        let customPropertyKeys: [(id: String, key: String)]
        let builtInSummaryPropertyKeys: [String]
        let todo: (group: WorkspaceTodoPageGroup, fallbackNames: [UUID: String])?
        let calendar: (items: [WorkspaceCalendarItem], fallbackNames: [UUID: String])

        init(path: String, source: String, createdAt: Date?, updatedAt: Date, calendar: Calendar, roster: HouseholdRoster?) {
            self.source = source
            let document = NoteDocument(source)
            self.customPropertyKeys = document.customProperties.map { (id: $0.id, key: $0.key) }
            self.builtInSummaryPropertyKeys = document.builtInSummaryPropertyKeys
            let body = document.body
            let noteSummary = NoteSummary(text: body, pending: false, blocked: false, showsApproval: false)
            let fallbackTitle = WorkspacePath.displayName(for: path)
            let title = noteSummary.isUntitled ? fallbackTitle : noteSummary.title
            let preview = WorkspaceIndex.twoLinePreview(from: body, omittingTitle: noteSummary.isUntitled ? nil : noteSummary.title)
            let tags = WorkspaceHashtags.extract(from: body)
            let isContact = document.isContact
            let isView = document.isView
            let dir = WorkspacePath.parentDirectory(of: path)

            var summary = WorkspaceEntrySummary(
                path: path,
                title: title,
                preview: isView ? nil : preview,
                updatedAt: updatedAt,
                dueDateString: document.dueDateString,
                dueDate: document.dueDate,
                tags: isView ? [] : tags,
                isContact: isContact,
                isView: isView,
                phone: document.propertyValue(forKey: "phone"),
                email: document.propertyValue(forKey: "email"),
                role: document.propertyValue(forKey: "role") ?? document.propertyValue(forKey: "company"),
                directoryLabel: dir.isEmpty ? nil : dir,
                icon: document.icon,
                isPinned: document.isPinned
            )
            let descriptions = document.linkedDescriptions
            summary.shortDescription = descriptions.short
            summary.description = descriptions.long
            summary.createdAt = createdAt
            summary.calendarDate = document.calendarDate
            summary.dateRange = document.dateRange
            let pageMetadata = WorkspacePageFilterMetadata.extract(summary: summary, document: document, roster: roster)
            summary.assignedMemberIDs = pageMetadata.assignedMemberIDs
            summary.mentionedMemberIDs = pageMetadata.allMentionedMemberIDs
            summary.frontmatterProperties = pageMetadata.frontmatterProperties
            summary.isDirectlyArchived = document.isArchived
                && !WorkspacePath.isRoot(path)
            let previewBody = pageMetadata.blocks.filter { !$0.isChecklist }.map(\.rawText).joined(separator: "\n")
            let explicitTitle: String?
            if let first = pageMetadata.blocks.first(where: { !$0.rawText.trimmingCharacters(in: .whitespaces).isEmpty }),
               case .heading(_, let isImplicit) = first.kind, !isImplicit {
                explicitTitle = noteSummary.title
            } else {
                explicitTitle = nil
            }
            summary.checklistPreview = WorkspaceIndex.twoLinePreview(from: previewBody, omittingTitle: explicitTitle)
            self.summary = summary
            todo = isView ? nil : WorkspaceTodoExtractor.extractPageGroup(
                summary: summary, document: document, pageMetadata: pageMetadata, roster: roster
            )
            self.calendar = isView ? ([], [:]) : WorkspaceCalendarExtractor.extractItems(
                summary: summary, document: document, pageMetadata: pageMetadata, roster: roster, calendar: calendar
            )
        }
    }

    static func archivedCompanionDirs(
        fromDirectlyArchivedPaths paths: [String],
        pathCatalog: LogicalPathCatalog
    ) -> [String: String] {
        var archivedDirsByLowerPrefix: [String: String] = [:]
        for path in paths {
            let companionDir = pathCatalog.companionDirectory(forStorage: path)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !companionDir.isEmpty else { continue }
            let key = companionDir.lowercased()
            if archivedDirsByLowerPrefix[key] == nil {
                archivedDirsByLowerPrefix[key] = path
            }
        }
        return archivedDirsByLowerPrefix
    }

    static func archivedAncestorPath(
        for path: String,
        archivedDirsByLowerPrefix: [String: String]
    ) -> String? {
        guard !archivedDirsByLowerPrefix.isEmpty else { return nil }
        let parentDir = WorkspacePath.parentDirectory(of: path)
        guard !parentDir.isEmpty else { return nil }
        let segments = parentDir.split(separator: "/").map(String.init)
        var running = ""
        for segment in segments {
            running = running.isEmpty ? segment : "\(running)/\(segment)"
            if let ancestorPath = archivedDirsByLowerPrefix[running.lowercased()],
               ancestorPath.caseInsensitiveCompare(path) != .orderedSame {
                return ancestorPath
            }
        }
        return nil
    }

    private static func assemble(
        _ pages: [Page],
        isHiddenScope: ((String) -> Bool)? = nil,
        pathCatalog existingPathCatalog: LogicalPathCatalog? = nil
    ) -> WorkspaceIndex {
        let pathCatalog = existingPathCatalog ?? LogicalPathCatalog(storagePaths: pages.map(\.summary.path))
        // Pass 1: collect companion directories of all directly archived non-root notes.
        let archivedDirsByLowerPrefix = archivedCompanionDirs(
            fromDirectlyArchivedPaths: pages.compactMap { $0.summary.isDirectlyArchived ? $0.summary.path : nil },
            pathCatalog: pathCatalog
        )

        // Pass 2: resolve outermost archived ancestor per entry and build derived aggregates.
        var resolvedEntries: [WorkspaceEntrySummary] = []
        resolvedEntries.reserveCapacity(pages.count)
        var globalTagCounts: [String: Int] = [:]
        var contactTagCounts: [String: Int] = [:]
        var todoGroups: [WorkspaceTodoPageGroup] = []
        var todoFallbackNames: [UUID: String] = [:]
        var calendarItems: [WorkspaceCalendarItem] = []
        var calendarFallbackNames: [UUID: String] = [:]
        var propertyKeysByID: [String: String] = [:]
        var builtInKeysByID: [String: String] = [:]

        for page in pages {
            var summary = page.summary
            summary.archivedAncestorPath = archivedAncestorPath(
                for: summary.path,
                archivedDirsByLowerPrefix: archivedDirsByLowerPrefix
            )
            if let isHiddenScope {
                let scopePath = LayeredSettingsResolver.scopePath(forNotePath: summary.path, in: pathCatalog)
                summary.isHidden = isHiddenScope(scopePath)
            }
            resolvedEntries.append(summary)

            for prop in page.customPropertyKeys where propertyKeysByID[prop.id] == nil {
                propertyKeysByID[prop.id] = prop.key
            }
            for key in page.builtInSummaryPropertyKeys {
                let id = NoteDocument.normalizedKey(key)
                if builtInKeysByID[id] == nil { builtInKeysByID[id] = key }
            }
            if !summary.isArchived && !summary.isHidden {
                for tag in summary.tags {
                    globalTagCounts[tag, default: 0] += 1
                    if summary.isContact {
                        contactTagCounts[tag, default: 0] += 1
                    }
                }
            }

            if let todo = page.todo {
                todoGroups.append(todo.group)
                todoFallbackNames.merge(todo.fallbackNames) { first, _ in first }
            }
            if !page.calendar.items.isEmpty {
                calendarItems.append(contentsOf: page.calendar.items)
                calendarFallbackNames.merge(page.calendar.fallbackNames) { first, _ in first }
            }
        }

        let allTags = globalTagCounts
            .map { WorkspaceTagSummary(tag: $0.key, count: $0.value) }
            .sorted { ($0.count, $1.tag) > ($1.count, $0.tag) }
        let contactTags = contactTagCounts
            .map { WorkspaceTagSummary(tag: $0.key, count: $0.value) }
            .sorted { ($0.count, $1.tag) > ($1.count, $0.tag) }
        let todos = WorkspaceTodoExtractor.buildSnapshot(groups: todoGroups, fallbackNames: todoFallbackNames)
        let calendar = WorkspaceCalendarExtractor.buildSnapshot(items: calendarItems, fallbackNames: calendarFallbackNames)
        let allPropertyKeys = propertyKeysByID.values.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        let summaryPropertyKeys = (allPropertyKeys + builtInKeysByID.values).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }

        return WorkspaceIndex(
            entries: resolvedEntries,
            allTags: allTags,
            contactTags: contactTags,
            todos: todos,
            calendar: calendar,
            allPropertyKeys: allPropertyKeys,
            summaryPropertyKeys: summaryPropertyKeys,
            pathCatalog: pathCatalog
        )
    }

    func upcomingDueItems(
        withinDays days: Int = 7,
        now: Date = Date(),
        calendar: Calendar = .current,
        includeHidden: Bool = false
    ) -> [WorkspaceEntrySummary] {
        let startOfToday = calendar.startOfDay(for: now)
        guard let cutoff = calendar.date(byAdding: .day, value: days, to: startOfToday) else { return [] }
        return entries
            .filter { entry in
                guard !entry.isArchived else { return false }
                guard includeHidden || !entry.isHidden else { return false }
                guard let due = entry.dueDate else { return false }
                let dueDay = calendar.startOfDay(for: due)
                return dueDay <= cutoff
            }
            .sorted { lhs, rhs in
                let ld = lhs.dueDate ?? .distantFuture
                let rd = rhs.dueDate ?? .distantFuture
                if ld != rd { return ld < rd }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
    }

    var pinnedItems: [WorkspaceEntrySummary] {
        entries.filter { $0.isPinned && !$0.isArchived }.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
    }

    func recentItems(
        limit: Int = 30,
        excludingPinned: Bool = false,
        excludingContacts: Bool = false,
        scope: WorkspaceScope = .home,
        includeHidden: Bool = false
    ) -> [WorkspaceEntrySummary] {
        entries
            .filter { entry in
                if entry.isArchived { return false }
                if !includeHidden && entry.isHidden { return false }
                if !scope.contains(path: entry.path, in: pathCatalog) { return false }
                if excludingPinned && entry.isPinned { return false }
                if excludingContacts && entry.isContact { return false }
                return true
            }
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.path.localizedCaseInsensitiveCompare(rhs.path) == .orderedAscending
            }
            .prefix(limit)
            .map { $0 }
    }

    var contacts: [WorkspaceEntrySummary] {
        contacts(in: .home)
    }

    func contacts(in scope: WorkspaceScope, includeHidden: Bool = false) -> [WorkspaceEntrySummary] {
        entries
            .filter { $0.isContact && !$0.isArchived && (includeHidden || !$0.isHidden) && scope.contains(path: $0.path, in: pathCatalog) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func tags(in scope: WorkspaceScope, includeHidden: Bool = false) -> [WorkspaceTagSummary] {
        if scope.isHome && !includeHidden { return allTags }
        var counts: [String: Int] = [:]
        for entry in entries where !entry.isArchived && (includeHidden || !entry.isHidden) && scope.contains(path: entry.path, in: pathCatalog) {
            for tag in entry.tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .map { WorkspaceTagSummary(tag: $0.key, count: $0.value) }
            .sorted { ($0.count, $1.tag) > ($1.count, $0.tag) }
    }

    func contactTags(in scope: WorkspaceScope, includeHidden: Bool = false) -> [WorkspaceTagSummary] {
        if scope.isHome && !includeHidden { return contactTags }
        var counts: [String: Int] = [:]
        for entry in entries where entry.isContact && !entry.isArchived && (includeHidden || !entry.isHidden) && scope.contains(path: entry.path, in: pathCatalog) {
            for tag in entry.tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .map { WorkspaceTagSummary(tag: $0.key, count: $0.value) }
            .sorted { ($0.count, $1.tag) > ($1.count, $0.tag) }
    }

    /// Direct children in the companion directory of a note (sorted by most recent activity),
    /// including implicit child directories that exist only because deeper notes share their prefix,
    /// omitting any child already linked inside `body`.
    /// - For root (`/`) -> direct files in `/`, materialized child folder notes, and implicit child folders (excluding contacts).
    /// - For `/trips` -> direct files in `trips/` and direct child folders under `trips/`.
    /// - For `something.md` -> direct files in `something/` and direct child folders under `something/`.
    func directoryCards(
        forDocumentPath documentPath: String,
        excludingLinkedInBody body: String? = nil,
        includeHidden: Bool = false,
        includeArchived: Bool = false,
        sort: FolderSortSetting? = nil
    ) -> [WorkspaceEntrySummary] {
        let linkedPaths: Set<String> = body.map {
            MarkdownBlocks.extractLinkedWorkspacePaths(from: $0, sourcePath: documentPath, catalog: pathCatalog)
        } ?? []
        return Self.directoryCards(
            entries: entries,
            isDocumentContact: isContact(path: documentPath),
            pathCatalog: pathCatalog,
            forDocumentPath: documentPath,
            excludingLinkedStoragePaths: linkedPaths,
            includeHidden: includeHidden,
            includeArchived: includeArchived,
            sort: sort
        )
    }

    static func linkedNote(
        _ target: String?,
        from path: String,
        pathCatalog: LogicalPathCatalog,
        entryForLowerPath: (String) -> WorkspaceEntrySummary?
    ) -> WorkspaceEntrySummary? {
        guard let target,
              let resolved = pathCatalog.resolveNoteLink(target, from: path),
              let note = entryForLowerPath(resolved.lowercased()),
              note.path != path else {
            return nil
        }
        return note
    }

    static func directoryCards(
        entries: [WorkspaceEntrySummary],
        isDocumentContact: Bool,
        pathCatalog: LogicalPathCatalog,
        forDocumentPath documentPath: String,
        excludingLinkedStoragePaths linkedPaths: Set<String> = [],
        includeHidden: Bool = false,
        includeArchived: Bool = false,
        sort: FolderSortSetting? = nil
    ) -> [WorkspaceEntrySummary] {
        guard !isDocumentContact else { return [] }
        let dir = pathCatalog.companionDirectory(forStorage: documentPath)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let dirParts = dir.isEmpty ? [] : dir.split(separator: "/").map(String.init)
        let linkedLowerStoragePaths = Set(linkedPaths.map { $0.lowercased() })
        let linkedLowerLogicalPaths = Set(linkedPaths.map { pathCatalog.logicalPath(forStorage: $0).lowercased() })

        var results: [WorkspaceEntrySummary] = []
        var implicitSubdirs: [String: (segment: String, createdAt: Date?, updatedAt: Date, allHidden: Bool)] = [:]

        for entry in entries {
            guard includeArchived || !entry.isArchived else { continue }
            guard includeHidden || !entry.isHidden else { continue }
            guard entry.path.caseInsensitiveCompare(documentPath) != .orderedSame else { continue }
            guard !entry.isContact else { continue }

            let entryLogical = pathCatalog.logicalPath(forStorage: entry.path)
            guard entryLogical != "/" else { continue }
            let logicalParts = entryLogical.split(separator: "/").map(String.init)
            guard logicalParts.count > dirParts.count else { continue }
            if !dirParts.isEmpty {
                let matchesPrefix = zip(logicalParts, dirParts).allSatisfy {
                    $0.caseInsensitiveCompare($1) == .orderedSame
                }
                guard matchesPrefix else { continue }
            }

            if logicalParts.count == dirParts.count + 1 {
                guard !linkedLowerStoragePaths.contains(entry.path.lowercased()),
                      !linkedLowerLogicalPaths.contains(entryLogical.lowercased()) else {
                    continue
                }
                results.append(entry)
            } else {
                // Archived descendants inside an implicit subdirectory belong to that subdirectory,
                // matching WorkspaceSidebarTree.build (which only reveals direct archived children).
                guard !entry.isArchived else { continue }
                let segment = logicalParts[dirParts.count]
                let lowerSegment = segment.lowercased()
                if let existing = implicitSubdirs[lowerSegment] {
                    let earliestCreated: Date? = switch (existing.createdAt, entry.createdAt) {
                    case let (a?, b?): min(a, b)
                    case let (a?, nil): a
                    case let (nil, b?): b
                    case (nil, nil): nil
                    }
                    implicitSubdirs[lowerSegment] = (
                        segment: existing.segment,
                        createdAt: earliestCreated,
                        updatedAt: max(existing.updatedAt, entry.updatedAt),
                        allHidden: existing.allHidden && entry.isHidden
                    )
                } else {
                    implicitSubdirs[lowerSegment] = (
                        segment: segment,
                        createdAt: entry.createdAt,
                        updatedAt: entry.updatedAt,
                        allHidden: entry.isHidden
                    )
                }
            }
        }

        for (_, info) in implicitSubdirs {
            let candidateLogical = dir.isEmpty ? "/\(info.segment)" : "/\(dir)/\(info.segment)"
            // Suppress synthetic directory cards whenever any materialized note already owns this logical path.
            guard pathCatalog.resolveStoragePath(forLogical: candidateLogical) == nil else { continue }
            let childNotePath = dir.isEmpty ? "\(info.segment).md" : "\(dir)/\(info.segment).md"
            guard !linkedLowerStoragePaths.contains(childNotePath.lowercased()),
                  !linkedLowerLogicalPaths.contains(candidateLogical.lowercased()) else {
                continue
            }
            results.append(
                WorkspaceEntrySummary(
                    path: childNotePath,
                    title: WorkspacePath.displayName(forDirectory: info.segment),
                    preview: nil,
                    updatedAt: info.updatedAt,
                    dueDateString: nil,
                    dueDate: nil,
                    tags: [],
                    isContact: false,
                    phone: nil,
                    email: nil,
                    role: nil,
                    directoryLabel: dir.isEmpty ? nil : dir,
                    icon: nil,
                    isPinned: false,
                    createdAt: info.createdAt,
                    isHidden: info.allHidden
                )
            )
        }

        return sortDirectoryCards(results, sort: sort)
    }

    static func sortDirectoryCards(
        _ cards: [WorkspaceEntrySummary],
        sort: FolderSortSetting?
    ) -> [WorkspaceEntrySummary] {
        if let sort {
            return cards.sorted { lhs, rhs in
                sort.isOrderedBefore(
                    FolderSortKey(title: lhs.title, createdAt: lhs.createdAt, updatedAt: lhs.updatedAt, tieBreaker: lhs.path),
                    FolderSortKey(title: rhs.title, createdAt: rhs.createdAt, updatedAt: rhs.updatedAt, tieBreaker: rhs.path)
                )
            }
        }
        return cards.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    static func filterDirectoryCards(
        _ unfilteredCards: [WorkspaceEntrySummary],
        excludingLinkedStoragePaths linkedPaths: Set<String>,
        pathCatalog: LogicalPathCatalog
    ) -> [WorkspaceEntrySummary] {
        guard !linkedPaths.isEmpty, !unfilteredCards.isEmpty else { return unfilteredCards }
        let linkedLowerStoragePaths = Set(linkedPaths.map { $0.lowercased() })
        let linkedLowerLogicalPaths = Set(linkedPaths.map { pathCatalog.logicalPath(forStorage: $0).lowercased() })
        return unfilteredCards.filter { entry in
            let entryLogical = pathCatalog.logicalPath(forStorage: entry.path).lowercased()
            return !linkedLowerStoragePaths.contains(entry.path.lowercased())
                && !linkedLowerLogicalPaths.contains(entryLogical)
        }
    }

    func search(
        query: String,
        selectedTag: String? = nil,
        contactsOnly: Bool = false,
        scope: WorkspaceScope = .home,
        includeHidden: Bool = false,
        textForPath: (String) -> String
    ) -> [WorkspaceEntrySummary] {
        let tags: Set<String> = selectedTag.map { [$0] } ?? []
        return search(
            query: query,
            selectedTags: tags,
            contactsOnly: contactsOnly,
            scope: scope,
            includeHidden: includeHidden,
            textForPath: textForPath
        )
    }

    func search(
        query: String,
        selectedTags: Set<String>,
        contactsOnly: Bool = false,
        scope: WorkspaceScope = .home,
        includeHidden: Bool = false,
        textForPath: (String) -> String
    ) -> [WorkspaceEntrySummary] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTags = Set(
            selectedTags
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased() }
                .filter { !$0.isEmpty }
        )
        let queryTag = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()).lowercased() : nil
        let typoQuery = TypoQuery(trimmed)

        return entries
            .compactMap { entry -> (entry: WorkspaceEntrySummary, literal: Bool)? in
                if entry.isArchived { return nil }
                if !includeHidden && entry.isHidden { return nil }
                if !scope.contains(path: entry.path, in: pathCatalog) { return nil }
                if contactsOnly && !entry.isContact { return nil }
                if !normalizedTags.isEmpty && normalizedTags.isDisjoint(with: entry.tags) {
                    return nil
                }
                if trimmed.isEmpty {
                    return !normalizedTags.isEmpty || contactsOnly ? (entry, true) : nil
                }
                if let queryTag, !queryTag.isEmpty, entry.tags.contains(where: { $0.contains(queryTag) }) {
                    return (entry, true)
                }
                let summaryFields = [entry.title, entry.path] + [entry.role, entry.phone, entry.email].compactMap { $0 } + entry.tags
                if summaryFields.contains(where: { $0.localizedCaseInsensitiveContains(trimmed) }) {
                    return (entry, true)
                }
                let doc = NoteDocument(textForPath(entry.path))
                if doc.customProperties.contains(where: {
                    $0.key.localizedCaseInsensitiveContains(trimmed) || $0.value.localizedCaseInsensitiveContains(trimmed)
                }) {
                    return (entry, true)
                }
                let body = NoteSummary.plainText(from: doc.body)
                if body.localizedCaseInsensitiveContains(trimmed) {
                    return (entry, true)
                }
                if let typoQuery {
                    let textFields = [entry.title, entry.path, body] + [entry.role].compactMap { $0 }
                    if textFields.contains(where: typoQuery.matches) {
                        return (entry, false)
                    }
                }
                return nil
            }
            .sorted { lhs, rhs in
                if lhs.literal != rhs.literal { return lhs.literal }
                if !contactsOnly && lhs.entry.updatedAt != rhs.entry.updatedAt {
                    return lhs.entry.updatedAt > rhs.entry.updatedAt
                }
                return lhs.entry.title.localizedCaseInsensitiveCompare(rhs.entry.title) == .orderedAscending
            }
            .map(\.entry)
    }

    static func twoLinePreview(from body: String, omittingTitle title: String?) -> String? {
        let initialLimit = 8
        let initialLines = NoteSummary.plainLines(from: body, limit: initialLimit)
        let initial = collectTwoLinePreview(from: initialLines, omittingTitle: title)
        if initialLines.count < initialLimit || initial.count == 2 {
            return initial.isEmpty ? nil : initial.joined(separator: "\n")
        }
        let all = collectTwoLinePreview(from: NoteSummary.plainLines(from: body), omittingTitle: title)
        return all.isEmpty ? nil : all.joined(separator: "\n")
    }

    private static func collectTwoLinePreview(from lines: [String], omittingTitle title: String?) -> [String] {
        var collected: [String] = []
        collected.reserveCapacity(2)
        var skippedTitle = false
        for clean in lines {
            if !skippedTitle, let title, clean == title {
                skippedTitle = true
                continue
            }
            if isTagOnlyLine(clean) {
                continue
            }
            collected.append(clean)
            if collected.count == 2 { break }
        }
        return collected
    }

    private static func isTagOnlyLine(_ text: String) -> Bool {
        let spans = WorkspaceHashtags.spans(in: text)
        guard !spans.isEmpty else { return false }
        let mutable = NSMutableString(string: text)
        for (range, _) in spans.reversed() {
            mutable.replaceCharacters(in: range, with: "")
        }
        let remainder = (mutable as String).trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        )
        return remainder.isEmpty
    }
}

struct TypoQuery {
    private let words: [[Character]]
    private let allowsTypo: [Bool]

    init?(_ query: String) {
        let words = Self.fold(query).split(whereSeparator: \.isWhitespace)
        guard words.allSatisfy({ $0.allSatisfy(Self.isWordCharacter) }) else { return nil }
        let allowsTypo = words.map { $0.count >= 4 && $0.allSatisfy(\.isLetter) }
        guard allowsTypo.contains(true) else { return nil }
        self.words = words.map(Array.init)
        self.allowsTypo = allowsTypo
    }

    func matches(_ text: String) -> Bool {
        let candidates = Self.fold(text).split { !Self.isWordCharacter($0) }
        guard candidates.count >= words.count else { return false }
        for start in 0...(candidates.count - words.count) {
            if matches(candidates[start..<(start + words.count)]) { return true }
        }
        return false
    }

    private func matches(_ candidates: ArraySlice<Substring>) -> Bool {
        var usedTypo = false
        for (index, candidate) in candidates.enumerated() {
            let word = words[index]
            if candidate.elementsEqual(word) { continue }
            guard !usedTypo, allowsTypo[index], abs(candidate.count - word.count) <= 1,
                  candidate.allSatisfy(\.isLetter), Self.isOneEditApart(word, Array(candidate))
            else { return false }
            usedTypo = true
        }
        return true
    }

    private static func isOneEditApart(_ word: [Character], _ candidate: [Character]) -> Bool {
        let (shorter, longer) = word.count <= candidate.count ? (word, candidate) : (candidate, word)
        let prefix = zip(shorter, longer).prefix { $0.0 == $0.1 }.count
        if shorter.count < longer.count {
            return shorter.dropFirst(prefix).elementsEqual(longer.dropFirst(prefix + 1))
        }
        if shorter.dropFirst(prefix + 1).elementsEqual(longer.dropFirst(prefix + 1)) {
            return true
        }
        return prefix + 1 < shorter.count
            && shorter[prefix] == longer[prefix + 1]
            && shorter[prefix + 1] == longer[prefix]
            && shorter.dropFirst(prefix + 2).elementsEqual(longer.dropFirst(prefix + 2))
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}

/// Lightweight metadata index for link lists, inline links, breadcrumbs, tabs, and the
/// unlinked-children footer. Keyed on `linkMetadataTick` and `directoryTopologyRevision`
/// (never invalidated by plain-prose `revisionTick`), and never runs `NoteSummary`'s
/// 26-regex preview pass or todo/calendar extractors.
struct WorkspaceLinkMetadataIndex {
    let entries: [WorkspaceEntrySummary]
    let entriesByLowerPath: [String: WorkspaceEntrySummary]
    let allPropertyKeys: [String]
    let pathCatalog: LogicalPathCatalog

    static let empty = WorkspaceLinkMetadataIndex(
        entries: [],
        entriesByLowerPath: [:],
        allPropertyKeys: [],
        pathCatalog: .empty
    )

    func entry(forPath path: String) -> WorkspaceEntrySummary? {
        entriesByLowerPath[path.lowercased()]
    }

    func isContact(path: String) -> Bool {
        entry(forPath: path)?.isContact ?? false
    }

    func linkedNote(_ target: String?, from path: String) -> WorkspaceEntrySummary? {
        WorkspaceIndex.linkedNote(
            target,
            from: path,
            pathCatalog: pathCatalog,
            entryForLowerPath: { entriesByLowerPath[$0] }
        )
    }

    var contacts: [WorkspaceEntrySummary] {
        entries
            .filter { $0.isContact && !$0.isArchived && !$0.isHidden }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    struct Cache {
        private struct CachedMetadata {
            let source: String
            let title: String
            let icon: String?
            let isContact: Bool
            let isView: Bool
            let isPinned: Bool
            let isDirectlyArchived: Bool
            let shortDescription: String?
            let description: String?
            let statusProperty: String?
            let customPropertyKeys: [(id: String, key: String)]
        }

        private var cachedByPath: [String: CachedMetadata] = [:]

        mutating func build(
            paths: [String],
            textForPath: (String) -> String,
            modifiedAtForPath: (String) -> Date,
            createdAtForPath: (String) -> Date?,
            isHiddenScope: ((String) -> Bool)?,
            pathCatalog: LogicalPathCatalog
        ) -> WorkspaceLinkMetadataIndex {
            var nextCache: [String: CachedMetadata] = [:]
            nextCache.reserveCapacity(paths.count)

            var rawSummaries: [WorkspaceEntrySummary] = []
            rawSummaries.reserveCapacity(paths.count)
            var directlyArchivedPaths: [String] = []
            var propertyKeysByID: [String: String] = [:]

            for path in paths {
                let source = textForPath(path)
                let meta: CachedMetadata
                if let cached = cachedByPath[path], cached.source == source {
                    meta = cached
                } else {
                    let document = NoteDocument(source)
                    let title = NoteSummary.explicitTitle(from: document.body) ?? WorkspacePath.displayName(for: path)
                    let descriptions = document.linkedDescriptions
                    meta = CachedMetadata(
                        source: source,
                        title: title,
                        icon: document.icon,
                        isContact: document.isContact,
                        isView: document.isView,
                        isPinned: document.isPinned,
                        isDirectlyArchived: document.isArchived && !WorkspacePath.isRoot(path),
                        shortDescription: descriptions.short,
                        description: descriptions.long,
                        statusProperty: document.propertyValue(forKey: "status"),
                        customPropertyKeys: document.customProperties.map { (id: $0.id, key: $0.key) }
                    )
                }
                nextCache[path] = meta

                if meta.isDirectlyArchived {
                    directlyArchivedPaths.append(path)
                }
                for prop in meta.customPropertyKeys where propertyKeysByID[prop.id] == nil {
                    propertyKeysByID[prop.id] = prop.key
                }

                let dir = WorkspacePath.parentDirectory(of: path)
                var summary = WorkspaceEntrySummary(
                    path: path,
                    title: meta.title,
                    preview: nil,
                    updatedAt: modifiedAtForPath(path),
                    dueDateString: nil,
                    dueDate: nil,
                    tags: [],
                    isContact: meta.isContact,
                    isView: meta.isView,
                    phone: nil,
                    email: nil,
                    role: nil,
                    directoryLabel: dir.isEmpty ? nil : dir,
                    icon: meta.icon,
                    isPinned: meta.isPinned
                )
                summary.shortDescription = meta.shortDescription
                summary.description = meta.description
                summary.createdAt = createdAtForPath(path)
                if let status = meta.statusProperty {
                    summary.frontmatterProperties = ["status": status]
                }
                summary.isDirectlyArchived = meta.isDirectlyArchived
                rawSummaries.append(summary)
            }

            cachedByPath = nextCache

            let archivedDirsByLowerPrefix = WorkspaceIndex.archivedCompanionDirs(
                fromDirectlyArchivedPaths: directlyArchivedPaths,
                pathCatalog: pathCatalog
            )

            var resolvedEntries: [WorkspaceEntrySummary] = []
            resolvedEntries.reserveCapacity(rawSummaries.count)
            for var summary in rawSummaries {
                summary.archivedAncestorPath = WorkspaceIndex.archivedAncestorPath(
                    for: summary.path,
                    archivedDirsByLowerPrefix: archivedDirsByLowerPrefix
                )
                if let isHiddenScope {
                    let scopePath = LayeredSettingsResolver.scopePath(forNotePath: summary.path, in: pathCatalog)
                    summary.isHidden = isHiddenScope(scopePath)
                }
                resolvedEntries.append(summary)
            }

            let byLowerPath = Dictionary(
                resolvedEntries.map { ($0.path.lowercased(), $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let allPropertyKeys = propertyKeysByID.values.sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
            return WorkspaceLinkMetadataIndex(
                entries: resolvedEntries,
                entriesByLowerPath: byLowerPath,
                allPropertyKeys: allPropertyKeys,
                pathCatalog: pathCatalog
            )
        }
    }
}

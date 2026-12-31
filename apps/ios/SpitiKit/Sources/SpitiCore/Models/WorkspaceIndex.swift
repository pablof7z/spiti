import Foundation
import NotesPeer

public struct WorkspaceTagSummary: Equatable, Identifiable, Hashable {
    public let tag: String
    public let count: Int

    public var id: String { tag }
    public var display: String { "#\(tag)" }

    public init(
        tag: String,
        count: Int
    ) {
        self.tag = tag
        self.count = count
    }
}

public enum WorkspaceArchiveDisplay {
    public static func titled(_ title: String, isArchived: Bool) -> String {
        guard isArchived else { return title }
        if title.hasSuffix(" (Archived)") { return title }
        return "\(title) (Archived)"
    }
}

public struct WorkspaceEntrySummary: Equatable, Identifiable, Hashable {
    public let path: String
    public let title: String
    public let preview: String?
    public let updatedAt: Date
    public let tags: [String]
    public let documentKind: NoteDocument.DocumentKind
    public let directoryLabel: String?
    public let icon: String?
    public let isPinned: Bool
    public var checklistPreview: String? = nil
    public var shortDescription: String? = nil
    public var description: String? = nil
    public var createdAt: Date? = nil
    public var memberEntityIDs: Set<UUID> = []
    public var mentionedMemberIDs: Set<UUID> = []
    public var frontmatterProperties: [String: String] = [:]
    public var isDirectlyArchived: Bool = false
    public var archivedAncestorPath: String? = nil
    public var isDraft: Bool = false
    public var isDiscoveryAdmitted: Bool = true
    public var isHidden: Bool = false

    public var id: String { path }

    public var isContact: Bool { documentKind == .contact }
    public var isView: Bool { documentKind == .view }
    public var isTemplate: Bool { documentKind == .template }
    public var excludesFromContentViews: Bool { documentKind.excludesFromContentViews }

    public var isArchived: Bool {
        isDirectlyArchived || archivedAncestorPath != nil
    }

    public var displayTitle: String {
        WorkspaceArchiveDisplay.titled(title, isArchived: isArchived)
    }

    public var checkedProperty: Bool? {
        guard let raw = frontmatterProperties["checked"] else { return nil }
        if case .boolean(let value) = parsePropertyValue(rawValue: raw, propertyType: .boolean) {
            return value
        }
        return nil
    }

    /// Value-based contact phone extraction (looks for a phone-like scalar value on contact notes,
    /// without hardcoding property key names).
    public var contactPhoneValue: String? {
        guard isContact else { return nil }
        for (_, raw) in frontmatterProperties.sorted(by: { $0.key < $1.key }) {
            if Self.looksLikePhoneNumber(raw) { return raw }
        }
        return nil
    }

    /// Value-based contact email extraction (looks for an email-like scalar value on contact notes).
    public var contactEmailValue: String? {
        guard isContact else { return nil }
        for (_, raw) in frontmatterProperties.sorted(by: { $0.key < $1.key }) {
            if Self.looksLikeEmail(raw) { return raw }
        }
        return nil
    }

    public static func looksLikeEmail(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" "), !trimmed.hasPrefix("http") else { return false }
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !parts[1].hasPrefix(".") && !parts[1].hasSuffix(".")
    }

    public static func looksLikePhoneNumber(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("@"), !trimmed.lowercased().hasPrefix("http") else { return false }
        // Exclude ISO dates (YYYY-MM-DD) and date ranges
        if NoteDocument.isValidISODate(trimmed) || trimmed.contains("..") { return false }
        let allowed = CharacterSet(charactersIn: "+0123456789 ()-.")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        let digitCount = trimmed.filter(\.isNumber).count
        return digitCount >= 7 && digitCount <= 15 && (trimmed.hasPrefix("+") || trimmed.contains("-") || trimmed.contains(" ") || trimmed.contains("("))
    }

    public init(
        path: String,
        title: String,
        preview: String?,
        updatedAt: Date,
        tags: [String],
        documentKind: NoteDocument.DocumentKind,
        directoryLabel: String?,
        icon: String?,
        isPinned: Bool,
        checklistPreview: String? = nil,
        shortDescription: String? = nil,
        description: String? = nil,
        createdAt: Date? = nil,
        memberEntityIDs: Set<UUID> = [],
        mentionedMemberIDs: Set<UUID> = [],
        frontmatterProperties: [String: String] = [:],
        isDirectlyArchived: Bool = false,
        archivedAncestorPath: String? = nil,
        isDraft: Bool = false,
        isDiscoveryAdmitted: Bool = true,
        isHidden: Bool = false
    ) {
        self.path = path
        self.title = title
        self.preview = preview
        self.updatedAt = updatedAt
        self.tags = tags
        self.documentKind = documentKind
        self.directoryLabel = directoryLabel
        self.icon = icon
        self.isPinned = isPinned
        self.checklistPreview = checklistPreview
        self.shortDescription = shortDescription
        self.description = description
        self.createdAt = createdAt
        self.memberEntityIDs = memberEntityIDs
        self.mentionedMemberIDs = mentionedMemberIDs
        self.frontmatterProperties = frontmatterProperties
        self.isDirectlyArchived = isDirectlyArchived
        self.archivedAncestorPath = archivedAncestorPath
        self.isDraft = isDraft
        self.isDiscoveryAdmitted = isDiscoveryAdmitted
        self.isHidden = isHidden
    }
}

public enum WorkspaceHashtags {
    public static func spans(in body: String) -> [(range: NSRange, tag: String)] {
        noteHashtagSpans(body: body).map { span in
            (NSRange(location: Int(span.utf16Start), length: Int(span.utf16Length)), span.tag)
        }
    }

    public static func extract(from body: String) -> [String] {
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

public func collectContentPropertyKeys(
    _ keys: [(id: String, key: String)],
    kind: NoteDocument.DocumentKind,
    into result: inout [String: String]
) {
    guard !kind.excludesFromContentViews else { return }
    for property in keys where result[property.id] == nil {
        result[property.id] = property.key
    }
}

public struct WorkspacePropertyKeySummary: Equatable, Hashable, Identifiable {
    public let key: String
    public let count: Int
    public var id: String { key.lowercased() }

    public init(
        key: String,
        count: Int
    ) {
        self.key = key
        self.count = count
    }
}

public struct WorkspacePropertyValueSummary: Equatable, Hashable, Identifiable {
    public let value: String
    public let count: Int
    public var id: String { value.lowercased() }

    public init(
        value: String,
        count: Int
    ) {
        self.value = value
        self.count = count
    }
}

public struct WorkspaceIndex {
    public let entries: [WorkspaceEntrySummary]
    public let allTags: [WorkspaceTagSummary]
    public let contactTags: [WorkspaceTagSummary]
    public let todos: WorkspaceTodoSnapshot
    public let calendar: WorkspaceCalendarSnapshot
    public let allPropertyKeys: [String]
    public let summaryPropertyKeys: [String]
    public let iconsByPath: [String: String]
    public let pathCatalog: LogicalPathCatalog
    public let resolvedPropertiesByPath: [String: [String: PropertyObservation]]
    private let entriesByLowerPath: [String: WorkspaceEntrySummary]

    public init(
        entries: [WorkspaceEntrySummary],
        allTags: [WorkspaceTagSummary],
        contactTags: [WorkspaceTagSummary],
        todos: WorkspaceTodoSnapshot = .empty,
        calendar: WorkspaceCalendarSnapshot = .empty,
        allPropertyKeys: [String] = [],
        summaryPropertyKeys: [String] = [],
        pathCatalog existingPathCatalog: LogicalPathCatalog? = nil,
        resolvedPropertiesByPath: [String: [String: PropertyObservation]] = [:]
    ) {
        self.entries = entries
        self.resolvedPropertiesByPath = resolvedPropertiesByPath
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
        self.entriesByLowerPath = Dictionary(
            entries.map { ($0.path.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    public var activeEntries: [WorkspaceEntrySummary] {
        entries.filter(\.isDiscoveryAdmitted)
    }

    public var activeTodoGroups: [WorkspaceTodoPageGroup] {
        todos.sourceGroups.filter { entriesByLowerPath[$0.pagePath.lowercased()]?.isDiscoveryAdmitted ?? true }
    }

    public var activeCalendarItems: [WorkspaceCalendarItem] {
        calendar.items.filter { entriesByLowerPath[$0.pagePath.lowercased()]?.isDiscoveryAdmitted ?? true }
    }

    public func entry(forPath path: String) -> WorkspaceEntrySummary? {
        entriesByLowerPath[path.lowercased()]
    }

    public func isContact(path: String) -> Bool {
        entry(forPath: path)?.isContact ?? false
    }

    public func isView(path: String) -> Bool {
        entry(forPath: path)?.isView ?? false
    }

    public func isTemplate(path: String) -> Bool {
        entry(forPath: path)?.isTemplate ?? false
    }

    /// Distinct frontmatter property keys used across content notes in this group,
    /// ordered by frequency descending then alphabetically.
    public func propertyKeySummaries() -> [WorkspacePropertyKeySummary] {
        var displayKeyByCanonical: [String: String] = [:]
        for key in summaryPropertyKeys {
            let canonical = PropertySchema.normalizeKey(key)
            if !canonical.isEmpty, displayKeyByCanonical[canonical] == nil {
                displayKeyByCanonical[canonical] = key
            }
        }
        var counts: [String: Int] = [:]
        for entry in activeEntries where !entry.excludesFromContentViews {
            var seenForEntry = Set<String>()
            if let resolvedRow = resolvedPropertiesByPath[entry.path] {
                for (rawKey, obs) in resolvedRow where obs.provider == .plugin {
                    guard !obs.raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    let canonical = PropertySchema.normalizeKey(rawKey)
                    guard !canonical.isEmpty, seenForEntry.insert(canonical).inserted else { continue }
                    counts[canonical, default: 0] += 1
                    if displayKeyByCanonical[canonical] == nil {
                        displayKeyByCanonical[canonical] = rawKey
                    }
                }
            }
            for (rawKey, rawValue) in entry.frontmatterProperties {
                guard !rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let canonical = PropertySchema.normalizeKey(rawKey)
                guard !canonical.isEmpty, seenForEntry.insert(canonical).inserted else { continue }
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

    /// Distinct non-empty values used for `key` across content notes in this group,
    /// grouped case-insensitively and ordered by frequency descending then alphabetically.
    public func propertyValueSummaries(forKey key: String) -> [WorkspacePropertyValueSummary] {
        let canonical = PropertySchema.normalizeKey(key)
        guard !canonical.isEmpty else { return [] }

        var counts: [String: Int] = [:]
        var displayValueByLower: [String: String] = [:]
        for entry in activeEntries where !entry.excludesFromContentViews {
            let pluginRaw: String? = {
                guard let obs = resolvedPropertiesByPath[entry.path]?[canonical],
                      obs.provider == .plugin else { return nil }
                let trimmed = obs.raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }()
            guard let raw = pluginRaw ?? entry.frontmatterProperties[canonical] else {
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

    public static func build(
        paths: [String],
        textForPath: (String) -> String,
        modifiedAtForPath: (String) -> Date,
        createdAtForPath: (String) -> Date? = { _ in nil },
        roster: HouseholdRoster? = nil,
        propertyRegistry: PropertyRegistry = .empty,
        isHiddenScope: ((String) -> Bool)? = nil,
        pathCatalog: LogicalPathCatalog? = nil,
        archiveAncestors: [String: String] = [:],
        activePaths: Set<String>? = nil,
        draftPaths: Set<String> = [],
        resolvedPropertiesByPath: [String: [String: PropertyObservation]] = [:]
    ) -> WorkspaceIndex {
        var cache = PageCache()
        return cache.build(
            paths: paths,
            textForPath: textForPath,
            modifiedAtForPath: modifiedAtForPath,
            createdAtForPath: createdAtForPath,
            roster: roster,
            propertyRegistry: propertyRegistry,
            isHiddenScope: isHiddenScope,
            pathCatalog: pathCatalog,
            archiveAncestors: archiveAncestors,
            activePaths: activePaths,
            draftPaths: draftPaths,
            resolvedPropertiesByPath: resolvedPropertiesByPath
        )
    }

    public struct PageCache {
        private(set) static var buildCount: Int = 0
        private var pages: [String: Page] = [:]
        private var calendar: Calendar?
        private var rosterSignature: WorkspaceMentions.RosterSignature?
        private var propertyRegistry: PropertyRegistry?
        public private(set) var pageBuildCount = 0

        public mutating func build(
            paths: [String],
            textForPath: (String) -> String,
            modifiedAtForPath: (String) -> Date,
            createdAtForPath: (String) -> Date? = { _ in nil },
            roster: HouseholdRoster? = nil,
            propertyRegistry: PropertyRegistry = .empty,
            isHiddenScope: ((String) -> Bool)? = nil,
            pathCatalog: LogicalPathCatalog? = nil,
            archiveAncestors: [String: String] = [:],
            activePaths: Set<String>? = nil,
            draftPaths: Set<String> = [],
            resolvedPropertiesByPath: [String: [String: PropertyObservation]] = [:]
        ) -> WorkspaceIndex {
            Self.buildCount &+= 1
            let currentCalendar = Calendar.current
            let currentRosterSignature = WorkspaceMentions.RosterSignature(roster: roster)
            if calendar != currentCalendar
                || rosterSignature != currentRosterSignature
                || self.propertyRegistry != propertyRegistry {
                pages.removeAll()
                calendar = currentCalendar
                rosterSignature = currentRosterSignature
                self.propertyRegistry = propertyRegistry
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
                        roster: roster,
                        propertyRegistry: propertyRegistry
                    )
                }
                livePages[path] = page
                return page
            }
            pages = livePages
            return WorkspaceIndex.assemble(ordered, isHiddenScope: isHiddenScope, pathCatalog: pathCatalog, archiveAncestors: archiveAncestors, activePaths: activePaths, draftPaths: draftPaths, resolvedPropertiesByPath: resolvedPropertiesByPath)
        }

        public init() {}
    }

    private struct Page {
        let source: String
        let summary: WorkspaceEntrySummary
        let userPropertyKeys: [(id: String, key: String)]
        let todo: (group: WorkspaceTodoPageGroup, fallbackNames: [UUID: String])?
        let calendar: (items: [WorkspaceCalendarItem], fallbackNames: [UUID: String])

        init(
            path: String,
            source: String,
            createdAt: Date?,
            updatedAt: Date,
            calendar: Calendar,
            roster: HouseholdRoster?,
            propertyRegistry: PropertyRegistry
        ) {
            self.source = source
            let document = NoteDocument(source)
            self.userPropertyKeys = document.userProperties.map { (id: $0.id, key: $0.key) }
            let body = document.body
            let noteSummary = NoteSummary(text: body)
            let fallbackTitle = WorkspacePath.displayName(for: path)
            let title = noteSummary.isUntitled ? fallbackTitle : noteSummary.title
            let preview = WorkspaceIndex.twoLinePreview(from: body, omittingTitle: noteSummary.isUntitled ? nil : noteSummary.title)
            let tags = WorkspaceHashtags.extract(from: body)
            let documentKind = document.documentKind
            let excludesFromContent = documentKind.excludesFromContentViews
            let dir = WorkspacePath.parentDirectory(of: path)

            var summary = WorkspaceEntrySummary(
                path: path,
                title: title,
                preview: excludesFromContent ? nil : preview,
                updatedAt: updatedAt,
                tags: tags,
                documentKind: documentKind,
                directoryLabel: dir.isEmpty ? nil : dir,
                icon: document.icon,
                isPinned: document.isPinned
            )
            let descriptions = document.linkedDescriptions
            summary.shortDescription = descriptions.short
            summary.description = descriptions.long
            summary.createdAt = createdAt
            let pageMetadata = WorkspacePageFilterMetadata.extract(
                summary: summary,
                document: document,
                roster: roster,
                propertyRegistry: propertyRegistry
            )
            summary.memberEntityIDs = pageMetadata.memberEntityIDs
            summary.mentionedMemberIDs = pageMetadata.allMentionedMemberIDs
            summary.frontmatterProperties = pageMetadata.frontmatterProperties
            if summary.frontmatterProperties["checked"] == nil,
               let rustChecked = readCheckedProperty(markdown: source) {
                summary.frontmatterProperties["checked"] = rustChecked ? "true" : "false"
            }
            summary.isDirectlyArchived = document.isArchived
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
            todo = excludesFromContent ? nil : WorkspaceTodoExtractor.extractPageGroup(
                summary: summary, document: document, pageMetadata: pageMetadata, roster: roster
            )
            self.calendar = excludesFromContent ? ([], [:]) : WorkspaceCalendarExtractor.extractItems(
                summary: summary,
                document: document,
                pageMetadata: pageMetadata,
                roster: roster,
                propertyRegistry: propertyRegistry,
                calendar: calendar
            )
        }
    }

    private static func assemble(
        _ pages: [Page],
        isHiddenScope: ((String) -> Bool)? = nil,
        pathCatalog existingPathCatalog: LogicalPathCatalog? = nil,
        archiveAncestors: [String: String],
        activePaths: Set<String>?,
        draftPaths: Set<String>,
        resolvedPropertiesByPath: [String: [String: PropertyObservation]]
    ) -> WorkspaceIndex {
        let pathCatalog = existingPathCatalog ?? LogicalPathCatalog(
            storagePaths: pages.compactMap { draftPaths.contains($0.summary.path) ? nil : $0.summary.path }
        )
        var resolvedEntries: [WorkspaceEntrySummary] = []
        resolvedEntries.reserveCapacity(pages.count)
        var globalTagCounts: [String: Int] = [:]
        var contactTagCounts: [String: Int] = [:]
        var todoGroups: [WorkspaceTodoPageGroup] = []
        var todoFallbackNames: [UUID: String] = [:]
        var calendarItems: [WorkspaceCalendarItem] = []
        var calendarFallbackNames: [UUID: String] = [:]
        var propertyKeysByID: [String: String] = [:]

        for page in pages {
            var summary = page.summary
            summary.isDraft = draftPaths.contains(summary.path)
            summary.archivedAncestorPath = archiveAncestors[summary.path]
            summary.isDiscoveryAdmitted = !summary.isDraft && (activePaths?.contains(summary.path) ?? !summary.isArchived)
            if let isHiddenScope {
                let scopePath = LayeredSettingsResolver.scopePath(forNotePath: summary.path, in: pathCatalog)
                summary.isHidden = isHiddenScope(scopePath)
            }
            resolvedEntries.append(summary)
            guard summary.isDiscoveryAdmitted else { continue }

            collectContentPropertyKeys(page.userPropertyKeys, kind: summary.documentKind, into: &propertyKeysByID)
            if !summary.excludesFromContentViews, let resolvedRow = resolvedPropertiesByPath[summary.path] {
                for (rawKey, obs) in resolvedRow where obs.provider == .plugin {
                    guard !obs.raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    let id = PropertySchema.normalizeKey(rawKey)
                    if !id.isEmpty, propertyKeysByID[id] == nil {
                        propertyKeysByID[id] = rawKey
                    }
                }
            }
            if !summary.excludesFromContentViews && !summary.isHidden {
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
        let entriesByLowerPath = Dictionary(
            resolvedEntries.map { ($0.path.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let resolvedTodoGroups = WorkspaceTodoExtractor.resolvingLinkedChecked(
            groups: todoGroups,
            pathCatalog: pathCatalog,
            entryForLowerPath: { entriesByLowerPath[$0] }
        )
        let todos = WorkspaceTodoExtractor.buildSnapshot(groups: resolvedTodoGroups, fallbackNames: todoFallbackNames)
        let calendar = WorkspaceCalendarExtractor.buildSnapshot(items: calendarItems, fallbackNames: calendarFallbackNames)
        let allPropertyKeys = propertyKeysByID.values.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }

        return WorkspaceIndex(
            entries: resolvedEntries,
            allTags: allTags,
            contactTags: contactTags,
            todos: todos,
            calendar: calendar,
            allPropertyKeys: allPropertyKeys,
            summaryPropertyKeys: allPropertyKeys,
            pathCatalog: pathCatalog,
            resolvedPropertiesByPath: resolvedPropertiesByPath
        )
    }

    public var pinnedItems: [WorkspaceEntrySummary] {
        entries.filter { $0.isPinned && $0.isDiscoveryAdmitted }.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
    }

    public func recentItems(
        limit: Int = 30,
        excludingPinned: Bool = false,
        excludingContacts: Bool = false,
        scope: WorkspaceScope = .home,
        includeHidden: Bool = false
    ) -> [WorkspaceEntrySummary] {
        entries
            .filter { entry in
                if !entry.isDiscoveryAdmitted { return false }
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

    public var contacts: [WorkspaceEntrySummary] {
        contacts(in: .home)
    }

    public func contacts(in scope: WorkspaceScope, includeHidden: Bool = false) -> [WorkspaceEntrySummary] {
        entries
            .filter { $0.isContact && $0.isDiscoveryAdmitted && (includeHidden || !$0.isHidden) && scope.contains(path: $0.path, in: pathCatalog) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    public func tags(in scope: WorkspaceScope, includeHidden: Bool = false) -> [WorkspaceTagSummary] {
        if scope.isHome && !includeHidden { return allTags }
        var counts: [String: Int] = [:]
        for entry in entries where !entry.excludesFromContentViews && entry.isDiscoveryAdmitted && (includeHidden || !entry.isHidden) && scope.contains(path: entry.path, in: pathCatalog) {
            for tag in entry.tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .map { WorkspaceTagSummary(tag: $0.key, count: $0.value) }
            .sorted { ($0.count, $1.tag) > ($1.count, $0.tag) }
    }

    public func contactTags(in scope: WorkspaceScope, includeHidden: Bool = false) -> [WorkspaceTagSummary] {
        if scope.isHome && !includeHidden { return contactTags }
        var counts: [String: Int] = [:]
        for entry in entries where entry.isContact && entry.isDiscoveryAdmitted && (includeHidden || !entry.isHidden) && scope.contains(path: entry.path, in: pathCatalog) {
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
    public func directoryCards(
        forDocumentPath documentPath: String,
        excludingLinkedInBody body: String? = nil,
        includeHidden: Bool = false,
        sort: SortSpec? = nil,
        sortContext: ItemSortContext = .empty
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
            sort: sort,
            sortContext: sortContext
        )
    }

    public static func linkedNote(
        _ target: String?,
        from path: String,
        pathCatalog: LogicalPathCatalog,
        entryForLowerPath: (String) -> WorkspaceEntrySummary?
    ) -> WorkspaceEntrySummary? {
        guard let note = linkedEntry(target, from: path, pathCatalog: pathCatalog, entryForLowerPath: entryForLowerPath),
              note.path != path else {
            return nil
        }
        return note
    }

    public static func linkedEntry(
        _ target: String?,
        from path: String,
        pathCatalog: LogicalPathCatalog,
        entryForLowerPath: (String) -> WorkspaceEntrySummary?
    ) -> WorkspaceEntrySummary? {
        guard let target,
              let resolved = pathCatalog.resolveNoteLink(target, from: path),
              let entry = entryForLowerPath(resolved.lowercased()), entry.isDiscoveryAdmitted else { return nil }
        return entry
    }

    public static func directoryCards(
        entries: [WorkspaceEntrySummary],
        isDocumentContact: Bool,
        pathCatalog: LogicalPathCatalog,
        forDocumentPath documentPath: String,
        excludingLinkedStoragePaths linkedPaths: Set<String> = [],
        includeHidden: Bool = false,
        sort: SortSpec? = nil,
        sortContext: ItemSortContext = .empty
    ) -> [WorkspaceEntrySummary] {
        guard !isDocumentContact else { return [] }
        let dir = pathCatalog.companionDirectory(forStorage: documentPath)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let dirParts = dir.isEmpty ? [] : dir.split(separator: "/").map(String.init)
        let linkedLowerStoragePaths = Set(linkedPaths.map { $0.lowercased() })
        let linkedLowerLogicalPaths = Set(linkedPaths.map { pathCatalog.logicalPath(forStorage: $0).lowercased() })

        var results: [WorkspaceEntrySummary] = []
        var implicitSubdirs: [String: (segment: String, createdAt: Date?, updatedAt: Date, allHidden: Bool)] = [:]

        for entry in entries where entry.isDiscoveryAdmitted {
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
                    tags: [],
                    documentKind: .note,
                    directoryLabel: dir.isEmpty ? nil : dir,
                    icon: nil,
                    isPinned: false,
                    createdAt: info.createdAt,
                    isHidden: info.allHidden
                )
            )
        }

        return sortDirectoryCards(results, sort: sort, sortContext: sortContext)
    }

    public static func sortDirectoryCards(
        _ cards: [WorkspaceEntrySummary],
        sort: SortSpec?,
        sortContext: ItemSortContext = .empty
    ) -> [WorkspaceEntrySummary] {
        let effectiveSort = sort ?? .defaultRecent
        return ItemSorter.sort(cards, by: effectiveSort) { entry in
            sortContext.sortableItem(for: entry)
        }
    }

    public static func filterDirectoryCards(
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

    public func search(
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

    public func search(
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
                if !entry.isDiscoveryAdmitted { return nil }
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
                let summaryFields = [entry.title, entry.path] + entry.frontmatterProperties.values + entry.tags
                if summaryFields.contains(where: { $0.localizedCaseInsensitiveContains(trimmed) }) {
                    return (entry, true)
                }
                let doc = NoteDocument(textForPath(entry.path))
                if doc.userProperties.contains(where: {
                    $0.key.localizedCaseInsensitiveContains(trimmed) || $0.value.localizedCaseInsensitiveContains(trimmed)
                }) {
                    return (entry, true)
                }
                let body = NoteSummary.plainText(from: doc.body)
                if body.localizedCaseInsensitiveContains(trimmed) {
                    return (entry, true)
                }
                if let typoQuery {
                    let textFields = [entry.title, entry.path, body] + Array(entry.frontmatterProperties.values)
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

    public static func twoLinePreview(from body: String, omittingTitle title: String?) -> String? {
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

public struct TypoQuery {
    private let words: [[Character]]
    private let allowsTypo: [Bool]

    public init?(_ query: String) {
        let words = Self.fold(query).split(whereSeparator: \.isWhitespace)
        guard words.allSatisfy({ $0.allSatisfy(Self.isWordCharacter) }) else { return nil }
        let allowsTypo = words.map { $0.count >= 4 && $0.allSatisfy(\.isLetter) }
        guard allowsTypo.contains(true) else { return nil }
        self.words = words.map(Array.init)
        self.allowsTypo = allowsTypo
    }

    public func matches(_ text: String) -> Bool {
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

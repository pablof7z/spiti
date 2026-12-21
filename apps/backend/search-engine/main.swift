import Foundation
import NotesPeer

private struct Note: Decodable {
    let path: String
    let text: String
    let createdAtMs: Int64?
    let updatedAtMs: Int64
    let properties: [String: WireProperty]
}

private struct WireProperty: Decodable {
    enum Provider: String, Decodable {
        case authored, history, plugin, presence
    }

    let raw: String
    let propertyType: PropertyType
    let provider: Provider

    var observation: PropertyObservation {
        let owner: PropertyProvider
        switch provider {
        case .authored: owner = .authored
        case .history: owner = .history
        case .plugin: owner = .plugin
        case .presence: owner = .presence
        }
        return PropertyObservation(raw: raw, propertyType: propertyType.ffi, provider: owner)
    }
}

private struct MemberInput: Decodable {
    let id: String
    let name: String
    let detail: String?
    let active: Bool?
    let hidden: Bool?
}

private struct PresenceInput: Decodable {
    let path: String
    let activeCount: Int
    let lastSeenMs: Int64
}

private struct NoteQueryOverlay: Decodable {
    let includeViewNotes: Bool?
    let filter: FilterGroup
    let sort: [SortClause]
    let limit: Int?
}

private struct ViewDefinition: Decodable {
    let path: String
    let requestedPath: String
    let directory: CanonicalLogicalPath
    let text: String
}

private struct Request: Decodable {
    let noteQuery: NoteQueryOverlay?
    let view: ViewDocument.BlockPayload?
    let viewPath: String?
    let extraText: String?
    let notes: [Note]
    let catalogMappings: [CatalogMapping]
    let viewDefinitions: [ViewDefinition]?
    let memberId: String?
    let members: [MemberInput]?
    let presence: [PresenceInput]?
    let propertyTypes: [String: String]?
    let unavailablePropertyKeys: [String]?
    let matchOnly: Bool?
    let matchPath: String?
    let timeZone: String?
    let nowMs: Int64?
}

private struct CatalogMapping: Decodable {
    let storagePath: String
    let logicalPath: String
    let companionDir: String
    let isFolderReadme: Bool
    let logicalMatchesStoragePath: Bool?

    var peerMapping: LogicalPathMapping {
        LogicalPathMapping(
            storagePath: storagePath,
            logicalPath: logicalPath,
            companionDir: companionDir,
            isFolderReadme: isFolderReadme,
            logicalMatchesStoragePath: logicalMatchesStoragePath ?? false
        )
    }
}

private struct Entry: Encodable {
    let path: String
    let title: String
    let kind: String
    let tags: [String]
    let updatedAtMs: Int64
    let isArchived: Bool

    init(_ entry: WorkspaceEntrySummary) {
        path = entry.path
        title = entry.displayTitle
        kind = entry.isContact ? "contact" : "note"
        tags = entry.tags
        updatedAtMs = milliseconds(entry.updatedAt)
        isArchived = entry.isArchived
    }
}

private struct Todo: Encodable {
    let id: String
    let text: String
    let level: Int
    let isChecked: Bool
    let parentId: String?
    let linkTarget: String?

    init(_ item: WorkspaceTodoItem) {
        id = item.id
        text = item.displayText
        level = item.indentLevel
        isChecked = item.isChecked
        parentId = item.parentID
        linkTarget = item.linkTarget
    }
}

private struct TodoPage: Encodable {
    let path: String
    let title: String
    let items: [Todo]

    init(_ page: WorkspaceTodoPageGroup) {
        path = page.pagePath
        title = page.title
        items = page.allItems.map(Todo.init)
    }
}

private struct CalendarMatch: Encodable {
    let id: String
    let path: String
    let title: String
    let propertyKey: String
    let propertyType: String
    let startMs: Int64
    let endMs: Int64
    let isAllDay: Bool

    init(_ item: WorkspaceCalendarItem) {
        id = item.id
        path = item.pagePath
        title = item.title
        propertyKey = item.propertyKey
        propertyType = item.propertyType.rawValue
        startMs = milliseconds(item.startDate)
        endMs = milliseconds(item.endDate)
        isAllDay = item.isAllDay
    }
}

private struct KanbanBoard: Encodable {
    struct Column: Encodable {
        let id: String
        let title: String
        let color: KanbanColumnColor
        let isCatchAll: Bool
        let startsFolded: Bool
        let cards: [Card]
    }

    struct Card: Encodable {
        let path: String
        let title: String
        let children: [Child]
    }

    struct Child: Encodable {
        let path: String
        let title: String
        let propertyValue: String?
    }

    let columns: [Column]
    let totalVisibleCount: Int

    init(_ board: KanbanBoardResult, paths: LogicalPathCatalog) {
        columns = board.buckets.map { bucket in
            Column(
                id: bucket.id,
                title: bucket.title,
                color: bucket.color,
                isCatchAll: bucket.isCatchAll,
                startsFolded: bucket.startsFolded,
                cards: bucket.cards.map { card in
                    Card(
                        path: paths.logicalPath(forStorage: card.entry.path),
                        title: card.entry.displayTitle,
                        children: card.children.map { child in
                            Child(
                                path: paths.logicalPath(forStorage: child.entry.path),
                                title: child.entry.displayTitle,
                                propertyValue: child.propertyValue
                            )
                        }
                    )
                }
            )
        }
        totalVisibleCount = board.totalVisibleCount
    }
}

private struct Response: Encodable {
    let matchingCount: Int
    let matchingNotePaths: [String]
    let entries: [Entry]
    let todoGroups: [TodoPage]
    let calendarItems: [CalendarMatch]
    let kanbanBoard: KanbanBoard?

    init(_ result: ViewEvaluationResult, paths: LogicalPathCatalog) {
        matchingCount = result.matchingCount
        matchingNotePaths = result.matchingNotePaths.sorted()
        entries = result.entries.map(Entry.init)
        todoGroups = result.todoGroups.map(TodoPage.init)
        calendarItems = result.calendarItems.map(CalendarMatch.init)
        kanbanBoard = result.kanbanBoard.map { KanbanBoard($0, paths: paths) }
    }
}

private enum RequestError: LocalizedError {
    case unknownTimeZone(String)
    case duplicatePath(String)
    case missingViewNote(String)
    case invalidViewResolution(String)

    var errorDescription: String? {
        switch self {
        case .unknownTimeZone(let value): return "Unknown time zone '\(value)'"
        case .duplicatePath(let path): return "Duplicate note path '\(path)'"
        case .missingViewNote(let path): return "View note not found at '\(path)'"
        case .invalidViewResolution(let reason): return reason
        }
    }
}

private func date(milliseconds value: Int64) -> Date {
    Date(timeIntervalSince1970: Double(value) / 1000)
}

private func milliseconds(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1000).rounded())
}

private func evaluate(_ request: Request) throws -> Response {
    if let identifier = request.timeZone {
        guard let zone = TimeZone(identifier: identifier) else {
            throw RequestError.unknownTimeZone(identifier)
        }
        // WorkspaceIndex uses Calendar.current to extract note and due dates.
        NSTimeZone.default = zone
    }

    var byPath: [String: Note] = [:]
    for note in request.notes {
        guard byPath.updateValue(note, forKey: note.path) == nil else {
            throw RequestError.duplicatePath(note.path)
        }
    }
    let textForPath: (String) -> String = { byPath[$0]?.text ?? "" }
    let currentMemberID = request.memberId.flatMap(PropertySchema.memberID)
    let roster: HouseholdRoster? = request.members.map { inputs in
        HouseholdRoster(
            currentMemberID: currentMemberID,
            members: inputs.compactMap {
                guard let id = PropertySchema.memberID($0.id) else { return nil }
                return HouseholdMember(
                    id: id,
                    name: $0.name,
                    detail: $0.detail,
                    active: $0.active ?? true,
                    hidden: $0.hidden ?? false
                )
            }
        )
    }
    let propertyRegistry = PropertyRegistry(wireMap: request.propertyTypes ?? [:])
    let catalog = try LogicalPathCatalog(snapshotMappings: request.catalogMappings.map(\.peerMapping))
    let index = WorkspaceIndex.build(
        paths: request.notes.map(\.path),
        textForPath: textForPath,
        modifiedAtForPath: { byPath[$0].map { date(milliseconds: $0.updatedAtMs) } ?? .distantPast },
        createdAtForPath: { byPath[$0].flatMap { note in
            guard let ms = note.createdAtMs, ms > 0 else { return nil }
            return date(milliseconds: ms)
        } },
        roster: roster,
        propertyRegistry: propertyRegistry,
        pathCatalog: catalog,
        activePaths: Set(request.notes.map(\.path)),
        resolvedPropertiesByPath: byPath.mapValues { $0.properties.mapValues(\.observation) }
    )
    var presenceByPath: [String: NotePresenceInfo] = [:]
    if let presence = request.presence {
        for item in presence where item.lastSeenMs > 0 {
            presenceByPath[item.path] = NotePresenceInfo(
                activeCount: item.activeCount,
                lastSeenAt: date(milliseconds: item.lastSeenMs)
            )
        }
    }
    let context = ViewEvaluator.Context(
        index: index,
        textForPath: textForPath,
        currentMemberID: currentMemberID,
        roster: roster,
        presenceByPath: presenceByPath,
        propertyRegistry: propertyRegistry,
        now: request.nowMs.map(date(milliseconds:)) ?? Date(),
        candidatePath: request.matchPath,
        includeViewNotes: request.noteQuery?.includeViewNotes == true
    )
    var activeView: WorkspaceView
    if let rawViewPath = request.viewPath?.trimmingCharacters(in: .whitespacesAndNewlines),
       !rawViewPath.isEmpty {
        let lookup: (String) -> (path: String, markdown: String, directory: CanonicalLogicalPath?)? = { target in
            guard let definition = request.viewDefinitions?.first(where: {
                $0.path.caseInsensitiveCompare(target) == .orderedSame
                    || $0.requestedPath.caseInsensitiveCompare(target) == .orderedSame
            }) else { return nil }
            return (definition.path, definition.text, definition.directory)
        }
        guard let definition = lookup(rawViewPath) else {
            throw RequestError.missingViewNote(rawViewPath)
        }
        activeView = try ViewDocument.executionView(
            path: definition.path,
            markdown: definition.markdown,
            directory: definition.directory,
            lookup: lookup
        )
    } else {
        activeView = try ViewDocument.executionQuery(request.view ?? ViewDocument.BlockPayload())
    }
    var restriction: FilterGroup?
    if request.viewPath != nil, let inline = request.view {
        restriction = try ViewDocument.executionQuery(inline).filter
    }
    if let overlay = request.noteQuery {
        guard activeView.viewAs == .notes else {
            throw RequestError.invalidViewResolution("Path listing and query reads require a Notes View.")
        }
        let filter = try ViewEvaluator.prepare(overlay.filter, directory: nil)
        restriction = restriction.map { ViewDocument.conjoin($0, filter) } ?? filter
        let clauses = overlay.sort.isEmpty ? activeView.sort.clauses : overlay.sort
        activeView.sort = SortSpec(clauses: clauses, limit: overlay.limit ?? activeView.sort.limit)
    }
    try ViewEvaluator.validate(activeView, restricting: restriction, registry: propertyRegistry,
                               unavailable: Set(request.unavailablePropertyKeys ?? []), usesSort: request.matchOnly != true)
    if request.matchOnly == true {
        activeView.sort = SortSpec(clauses: [])
    }
    return Response(ViewEvaluator.evaluate(
        view: activeView,
        extraSearchText: request.extraText ?? "",
        restricting: restriction,
        context: context
    ), paths: index.pathCatalog)
}

do {
    let decoder = JSONDecoder()
    decoder.userInfo[.requireCanonicalViewQuery] = true
    let request = try decoder.decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile())
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    try FileHandle.standardOutput.write(contentsOf: encoder.encode(evaluate(request)))
    try FileHandle.standardOutput.write(contentsOf: Data([0x0A]))
} catch {
    let detail: String
    switch error {
    case DecodingError.dataCorrupted(let context),
         DecodingError.keyNotFound(_, let context),
         DecodingError.typeMismatch(_, let context),
         DecodingError.valueNotFound(_, let context):
        let path = context.codingPath.map(\.stringValue).joined(separator: ".")
        detail = path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
    default:
        detail = error.localizedDescription
    }
    FileHandle.standardError.write(Data("spiti search: \(detail)\n".utf8))
    exit(1)
}

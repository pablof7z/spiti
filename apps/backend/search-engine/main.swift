import Foundation

private struct Note: Decodable {
    let path: String
    let text: String
    let updatedAtMs: Int64
}

private struct MemberInput: Decodable {
    let id: UUID
    let name: String
    let detail: String?
    let active: Bool?
    let hidden: Bool?
}

private struct Request: Decodable {
    let view: SavedView?
    let extraText: String?
    let notes: [Note]
    let memberId: UUID?
    let members: [MemberInput]?
    let timeZone: String?
    let nowMs: Int64?
}

private struct Entry: Encodable {
    let path: String
    let title: String
    let kind: String
    let tags: [String]
    let updatedAtMs: Int64

    init(_ entry: WorkspaceEntrySummary) {
        path = entry.path
        title = entry.title
        kind = entry.isContact ? "contact" : "note"
        tags = entry.tags
        updatedAtMs = milliseconds(entry.updatedAt)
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
    let kind: String
    let startMs: Int64
    let endMs: Int64
    let isAllDay: Bool

    init(_ item: WorkspaceCalendarItem) {
        id = item.id
        path = item.pagePath
        title = item.title
        kind = item.kind.rawValue
        startMs = milliseconds(item.startDate)
        endMs = milliseconds(item.endDate)
        isAllDay = item.isAllDay
    }
}

private struct Response: Encodable {
    let matchingCount: Int
    let matchingNotePaths: [String]
    let entries: [Entry]
    let todoGroups: [TodoPage]
    let calendarItems: [CalendarMatch]

    init(_ result: SavedViewEvaluationResult) {
        matchingCount = result.matchingCount
        matchingNotePaths = result.matchingNotePaths.sorted()
        entries = result.entries.map(Entry.init)
        todoGroups = result.todoGroups.map(TodoPage.init)
        calendarItems = result.calendarItems.map(CalendarMatch.init)
    }
}

private enum RequestError: LocalizedError {
    case unknownTimeZone(String)
    case duplicatePath(String)

    var errorDescription: String? {
        switch self {
        case .unknownTimeZone(let value): return "Unknown time zone '\(value)'"
        case .duplicatePath(let path): return "Duplicate note path '\(path)'"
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
    let roster: HouseholdRoster? = request.members.map { inputs in
        HouseholdRoster(
            currentMemberID: request.memberId,
            members: inputs.map {
                HouseholdMember(
                    id: $0.id,
                    name: $0.name,
                    detail: $0.detail,
                    active: $0.active ?? true,
                    hidden: $0.hidden ?? false
                )
            }
        )
    }
    let index = WorkspaceIndex.build(
        paths: request.notes.map(\.path),
        textForPath: textForPath,
        modifiedAtForPath: { byPath[$0].map { date(milliseconds: $0.updatedAtMs) } ?? .distantPast },
        roster: roster
    )
    let context = SavedViewEvaluator.Context(
        index: index,
        textForPath: textForPath,
        currentMemberID: request.memberId,
        roster: roster,
        now: request.nowMs.map(date(milliseconds:)) ?? Date()
    )
    return Response(SavedViewEvaluator.evaluate(
        view: request.view ?? SavedView(id: "__cli_search__", title: "Search"),
        extraSearchText: request.extraText ?? "",
        context: context
    ))
}

do {
    let decoder = JSONDecoder()
    decoder.userInfo[.requireCanonicalSavedQuery] = true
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

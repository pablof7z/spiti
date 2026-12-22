import CoreTransferable
import EventKit
import Foundation
import Observation
import UniformTypeIdentifiers

// MARK: - Spiti Note Deep Link (spiti://<group><path> and spiti://note)

struct SpitiNoteDeepLink: Equatable, Hashable, Sendable {
    static let localGroupToken = "local"
    private static let reservedHosts: Set<String> = ["invite", "pair", "folder"]

    let groupID: UUID?
    let groupName: String?
    let path: String
    let itemID: String?
    let disposition: OpenDisposition?

    /// Converts a group name into a lowercased ASCII slug matching `spiti_host::config::slugify_group_name`.
    static func slugifyGroupName(_ name: String) -> String {
        var out = ""
        var prevDash = false
        for scalar in name.unicodeScalars {
            let v = scalar.value
            let isAsciiAlphaNum = (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
            if isAsciiAlphaNum {
                out.append(Character(scalar).lowercased())
                prevDash = false
            } else if !out.isEmpty && !prevDash {
                out.append("-")
                prevDash = true
            }
        }
        while out.hasSuffix("-") {
            out.removeLast()
        }
        return out
    }

    func matches(groupID: UUID?, groupName: String?, matchesLocalWhenUnspecified: Bool) -> Bool {
        if let targetGroupID = self.groupID {
            return targetGroupID == groupID
        }
        if let targetGroupName = self.groupName {
            guard let groupName else { return false }
            if groupName.localizedCaseInsensitiveCompare(targetGroupName) == .orderedSame {
                return true
            }
            let targetSlug = Self.slugifyGroupName(targetGroupName)
            return !targetSlug.isEmpty && Self.slugifyGroupName(groupName) == targetSlug
        }
        return matchesLocalWhenUnspecified
    }

    func withDisposition(_ disposition: OpenDisposition?) -> SpitiNoteDeepLink {
        SpitiNoteDeepLink(
            resolvedGroupID: groupID,
            resolvedGroupName: groupName,
            normalizedPath: path,
            itemID: itemID,
            disposition: disposition
        )
    }

    private init(
        resolvedGroupID: UUID?,
        resolvedGroupName: String?,
        normalizedPath: String,
        itemID: String?,
        disposition: OpenDisposition?
    ) {
        self.groupID = resolvedGroupID
        self.groupName = resolvedGroupName
        self.path = normalizedPath
        self.itemID = itemID
        self.disposition = disposition
    }

    init?(
        groupID: UUID?,
        path: String,
        itemID: String? = nil,
        disposition: OpenDisposition? = nil
    ) {
        guard let normalized = Self.normalizePath(path) else { return nil }
        self.groupID = groupID
        self.groupName = nil
        self.path = normalized
        if let itemID, !itemID.isEmpty {
            self.itemID = itemID
        } else {
            self.itemID = nil
        }
        self.disposition = disposition
    }

    init?(
        groupName: String?,
        path: String,
        itemID: String? = nil,
        disposition: OpenDisposition? = nil
    ) {
        guard let normalized = Self.normalizePath(path) else { return nil }
        let slug = groupName.map(Self.slugifyGroupName) ?? ""
        self.groupID = nil
        self.groupName = (slug.isEmpty || slug == Self.localGroupToken) ? nil : slug
        self.path = normalized.hasPrefix("/") ? normalized : "/\(normalized)"
        if let itemID, !itemID.isEmpty {
            self.itemID = itemID
        } else {
            self.itemID = nil
        }
        self.disposition = disposition
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == "spiti",
              let rawHost = url.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHost.isEmpty,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else {
            return nil
        }

        let host = rawHost.lowercased()
        guard !Self.reservedHosts.contains(host) else { return nil }

        let items = components.queryItems ?? []

        // Query-parameter form: spiti://note?group=<uuid|local>&path=<path>
        if host == "note", items.contains(where: { $0.name == "path" }) {
            let rawPath = items.first(where: { $0.name == "path" })?.value ?? ""
            guard let normalized = Self.normalizePath(rawPath) else { return nil }

            let rawGroup = items.first(where: { $0.name == "group" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedGroupID: UUID?
            let parsedGroupName: String?
            if let rawGroup, !rawGroup.isEmpty, rawGroup.lowercased() != Self.localGroupToken {
                guard let uuid = UUID(uuidString: rawGroup) else { return nil }
                parsedGroupID = uuid
                parsedGroupName = nil
            } else {
                parsedGroupID = nil
                parsedGroupName = nil
            }

            let rawItem = items.first(where: { $0.name == "item" })?.value
            let rawDisposition = items.first(where: { $0.name == "disposition" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let parsedDisposition: OpenDisposition?
            if let rawDisposition, !rawDisposition.isEmpty {
                guard let mapped = Self.parseDisposition(rawDisposition) else { return nil }
                parsedDisposition = mapped
            } else {
                parsedDisposition = nil
            }

            self.groupID = parsedGroupID
            self.groupName = parsedGroupName
            self.path = normalized
            self.itemID = (rawItem?.isEmpty == false) ? rawItem : nil
            self.disposition = parsedDisposition
            return
        }

        // Reject bare `spiti://note` without a path query or path component.
        let rawPath = components.path
        if host == "note", rawPath.isEmpty {
            return nil
        }

        // Canonical URI format: spiti://<group-name><logical-path>
        let normalizedPathInput = rawPath.isEmpty ? "/" : rawPath
        guard let normalized = Self.normalizePath(normalizedPathInput) else { return nil }

        let rawItem = items.first(where: { $0.name == "item" })?.value
        let rawDisposition = items.first(where: { $0.name == "disposition" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let parsedDisposition: OpenDisposition?
        if let rawDisposition, !rawDisposition.isEmpty {
            guard let mapped = Self.parseDisposition(rawDisposition) else { return nil }
            parsedDisposition = mapped
        } else {
            parsedDisposition = nil
        }

        self.groupID = nil
        self.groupName = (host == Self.localGroupToken) ? nil : host
        self.path = normalized
        self.itemID = (rawItem?.isEmpty == false) ? rawItem : nil
        self.disposition = parsedDisposition
    }

    var uri: URL {
        var components = URLComponents()
        components.scheme = "spiti"
        components.host = groupName ?? Self.localGroupToken
        components.path = path.hasPrefix("/") ? path : "/\(path)"
        var queryItems: [URLQueryItem] = []
        if let itemID {
            queryItems.append(URLQueryItem(name: "item", value: itemID))
        }
        if let disposition, let value = Self.dispositionQueryValue(disposition) {
            queryItems.append(URLQueryItem(name: "disposition", value: value))
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        return components.url!
    }

    var url: URL {
        if groupName != nil {
            return uri
        }
        var components = URLComponents()
        components.scheme = "spiti"
        components.host = "note"
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "group", value: groupID?.uuidString.lowercased() ?? Self.localGroupToken),
            URLQueryItem(name: "path", value: path),
        ]
        if let itemID {
            queryItems.append(URLQueryItem(name: "item", value: itemID))
        }
        if let disposition, let value = Self.dispositionQueryValue(disposition) {
            queryItems.append(URLQueryItem(name: "disposition", value: value))
        }
        components.queryItems = queryItems
        return components.url!
    }

    static func isSpitiNoteURL(_ url: URL?) -> Bool {
        guard let url,
              url.scheme?.lowercased() == "spiti",
              let host = url.host?.lowercased(),
              !host.isEmpty,
              !reservedHosts.contains(host)
        else {
            return false
        }
        return true
    }
}

struct SpitiFolderDeepLink: Equatable, Hashable, Sendable {
    let folderPath: String
    let relativePath: String?
    let createIfMissing: Bool
    let disposition: OpenDisposition?

    init?(url: URL) {
        guard url.scheme?.lowercased() == "spiti",
              url.host?.lowercased() == "folder",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems
        else {
            return nil
        }
        guard let rawPath = items.first(where: { $0.name == "path" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPath.isEmpty
        else {
            return nil
        }
        let rawFile = items.first(where: { $0.name == "file" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let create = items.first(where: { $0.name == "create" })?.value == "1"
        let rawDisposition = items.first(where: { $0.name == "disposition" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let parsedDisposition = rawDisposition.flatMap { $0.isEmpty ? nil : SpitiNoteDeepLink.parseDisposition($0) }

        self.folderPath = rawPath
        self.relativePath = (rawFile?.isEmpty == false) ? rawFile : nil
        self.createIfMissing = create
        self.disposition = parsedDisposition
    }

    static func isSpitiFolderURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme?.lowercased() == "spiti" && url.host?.lowercased() == "folder"
    }
}

extension SpitiNoteDeepLink {

    /// Accepts either canonical opaque logical paths (`"/"`, `"/views/todos"`, `"/projects/spiti"`)
    /// or legacy storage paths (root note, `"views/todos.md"`), rejecting traversal and control chars.
    static func normalizePath(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.allSatisfy({ $0 == "/" }) {
            return "/"
        }
        if trimmed.hasPrefix("/") {
            let inner = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !inner.isEmpty, WorkspacePath.normalize("\(inner).md") != nil else { return nil }
            return "/\(inner)"
        }
        if let normalizedStorage = WorkspacePath.normalize(trimmed) {
            return normalizedStorage
        }
        let inner = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !inner.isEmpty, WorkspacePath.normalize("\(inner).md") != nil else { return nil }
        return "/\(inner)"
    }

    static func parseDisposition(_ raw: String) -> OpenDisposition? {
        switch raw {
        case "current", "current-pane":
            return .currentPane
        case "new-tab":
            return .newTab
        case "background-tab":
            return .backgroundTab
        case "new-window":
            return .newWindow
        case "split", "split-right":
            return .split(.right)
        case "split-left":
            return .split(.left)
        case "split-down":
            return .split(.down)
        case "split-up":
            return .split(.up)
        default:
            return nil
        }
    }

    private static func dispositionQueryValue(_ disposition: OpenDisposition) -> String? {
        switch disposition {
        case .currentPane:
            return "current"
        case .newTab:
            return "new-tab"
        case .backgroundTab:
            return "background-tab"
        case .newWindow:
            return "new-window"
        case .split(.right):
            return "split-right"
        case .split(.left):
            return "split-left"
        case .split(.down):
            return "split-down"
        case .split(.up):
            return "split-up"
        case .externalApp:
            return nil
        }
    }
}

// MARK: - Mirror Configuration & Persistence

struct AppleCalendarMirrorConfig: Codable, Equatable, Identifiable, Sendable {
    var viewID: String
    var isEnabled: Bool
    var calendarIdentifier: String?
    var calendarTitle: String
    var lastSyncedAt: Date?
    var lastError: String?
    var minSyncedDate: Date? = nil
    var maxSyncedDate: Date? = nil

    var id: String { viewID }
}

struct AppleCalendarMirrorSnapshot: Codable, Equatable {
    static let currentVersion = 1

    var version: Int = Self.currentVersion
    var mirrorsByViewID: [String: AppleCalendarMirrorConfig] = [:]
}

/// Persists per-device, per-group Apple Calendar mirror opt-ins atomically in
/// `<rootDirectory>/apple-calendar-mirrors.json`. Never synced to other household members.
final class AppleCalendarMirrorStore {
    private let fileURL: URL
    private(set) var snapshot: AppleCalendarMirrorSnapshot

    init(rootDirectory: URL) {
        self.fileURL = rootDirectory.appendingPathComponent("apple-calendar-mirrors.json", isDirectory: false)
        self.snapshot = Self.load(from: fileURL)
    }

    var allConfigs: [String: AppleCalendarMirrorConfig] {
        snapshot.mirrorsByViewID
    }

    func config(for viewID: String) -> AppleCalendarMirrorConfig? {
        snapshot.mirrorsByViewID[viewID]
    }

    @discardableResult
    func upsert(_ config: AppleCalendarMirrorConfig) -> [String: AppleCalendarMirrorConfig] {
        var updated = snapshot
        updated.mirrorsByViewID[config.viewID] = config
        persistIfChanged(updated)
        return snapshot.mirrorsByViewID
    }

    @discardableResult
    func remove(viewID: String) -> [String: AppleCalendarMirrorConfig] {
        var updated = snapshot
        updated.mirrorsByViewID.removeValue(forKey: viewID)
        persistIfChanged(updated)
        return snapshot.mirrorsByViewID
    }

    @discardableResult
    func remapViewIDs(_ pathMapping: [String: String]) -> [String: AppleCalendarMirrorConfig] {
        guard !pathMapping.isEmpty else { return snapshot.mirrorsByViewID }
        let lowerMap = Dictionary(
            pathMapping.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
        var updated = snapshot
        var remapped: [String: AppleCalendarMirrorConfig] = [:]
        for (oldKey, config) in snapshot.mirrorsByViewID {
            if let newPath = lowerMap[oldKey.lowercased()], newPath != oldKey {
                var moved = config
                moved.viewID = newPath
                remapped[newPath] = moved
            } else {
                remapped[oldKey] = config
            }
        }
        updated.mirrorsByViewID = remapped
        persistIfChanged(updated)
        return snapshot.mirrorsByViewID
    }

    @discardableResult
    private func persistIfChanged(_ updated: AppleCalendarMirrorSnapshot) -> Bool {
        guard updated != snapshot else { return false }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(updated)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete]
            )
            try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
            snapshot = updated
            return true
        } catch {
            return false
        }
    }

    private static func load(from url: URL) -> AppleCalendarMirrorSnapshot {
        guard let data = try? Data(contentsOf: url) else {
            return AppleCalendarMirrorSnapshot()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(AppleCalendarMirrorSnapshot.self, from: data))
            ?? AppleCalendarMirrorSnapshot()
    }
}

// MARK: - EventKit Abstraction

enum AppleCalendarAuthState: Equatable, Sendable {
    case notDetermined
    case fullAccess
    case denied
    case restricted
}

struct ManagedCalendarRecord: Equatable, Sendable {
    let identifier: String
    var title: String
}

struct ManagedCalendarEventRecord: Equatable, Sendable {
    let eventIdentifier: String?
    var title: String
    var startDate: Date
    var endDate: Date
    var isAllDay: Bool
    var url: URL?
    var notes: String?
}

enum AppleCalendarMirrorError: LocalizedError, Equatable {
    case permissionDenied
    case permissionRestricted
    case noWritableCalendarSource
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Calendar access is turned off. Allow full access in Settings to show this view in Apple Calendar."
        case .permissionRestricted:
            return "Calendar access is restricted on this device."
        case .noWritableCalendarSource:
            return "No writable calendar account is available in Apple Calendar."
        case .saveFailed(let detail):
            return "Couldn’t update Apple Calendar (\(detail))."
        }
    }
}

protocol EventKitCalendarClient: AnyObject, Sendable {
    func authorizationState() -> AppleCalendarAuthState
    func requestFullAccess() async throws -> Bool
    func findCalendar(identifier: String?, fallbackTitle: String, excludingIdentifiers: Set<String>) -> ManagedCalendarRecord?
    func createCalendar(title: String) throws -> ManagedCalendarRecord
    func renameCalendar(identifier: String, title: String) throws
    func removeCalendar(identifier: String) throws
    func fetchEvents(inCalendar identifier: String, from start: Date, to end: Date) -> [ManagedCalendarEventRecord]
    func saveEvent(_ event: ManagedCalendarEventRecord, inCalendar identifier: String, commit: Bool) throws
    func deleteEvent(identifier: String, commit: Bool) throws
    func commit() throws
}

extension EventKitCalendarClient {
    func saveEvent(_ event: ManagedCalendarEventRecord, inCalendar identifier: String) throws {
        try saveEvent(event, inCalendar: identifier, commit: true)
    }

    func deleteEvent(identifier: String) throws {
        try deleteEvent(identifier: identifier, commit: true)
    }
}

final class EKEventStoreCalendarClient: EventKitCalendarClient, @unchecked Sendable {
    private let eventStore: EKEventStore

    init(eventStore: EKEventStore = EKEventStore()) {
        self.eventStore = eventStore
    }

    func authorizationState() -> AppleCalendarAuthState {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            return .fullAccess
        case .notDetermined:
            return .notDetermined
        case .restricted:
            return .restricted
        case .denied, .writeOnly:
            return .denied
        @unknown default:
            return .denied
        }
    }

    func requestFullAccess() async throws -> Bool {
        try await eventStore.requestFullAccessToEvents()
    }

    func findCalendar(
        identifier: String?,
        fallbackTitle: String,
        excludingIdentifiers: Set<String>
    ) -> ManagedCalendarRecord? {
        if let identifier,
           !excludingIdentifiers.contains(identifier),
           let cal = eventStore.calendar(withIdentifier: identifier) {
            return ManagedCalendarRecord(identifier: cal.calendarIdentifier, title: cal.title)
        }
        let targetSourceID = preferredWritableSource()?.sourceIdentifier
        let calendars = eventStore.calendars(for: .event)
            .filter { !excludingIdentifiers.contains($0.calendarIdentifier) }
        if let match = calendars.first(where: {
            $0.allowsContentModifications
                && $0.title == fallbackTitle
                && (targetSourceID == nil || $0.source.sourceIdentifier == targetSourceID)
        }) {
            return ManagedCalendarRecord(identifier: match.calendarIdentifier, title: match.title)
        }
        if let anyMatch = calendars.first(where: {
            $0.allowsContentModifications && $0.title == fallbackTitle
        }) {
            return ManagedCalendarRecord(identifier: anyMatch.calendarIdentifier, title: anyMatch.title)
        }
        return nil
    }

    func createCalendar(title: String) throws -> ManagedCalendarRecord {
        guard let source = preferredWritableSource() else {
            throw AppleCalendarMirrorError.noWritableCalendarSource
        }
        let calendar = EKCalendar(for: .event, eventStore: eventStore)
        calendar.title = title
        calendar.source = source
        do {
            try eventStore.saveCalendar(calendar, commit: true)
            return ManagedCalendarRecord(identifier: calendar.calendarIdentifier, title: calendar.title)
        } catch {
            throw AppleCalendarMirrorError.saveFailed(error.localizedDescription)
        }
    }

    func renameCalendar(identifier: String, title: String) throws {
        guard let calendar = eventStore.calendar(withIdentifier: identifier),
              calendar.title != title else {
            return
        }
        calendar.title = title
        do {
            try eventStore.saveCalendar(calendar, commit: true)
        } catch {
            throw AppleCalendarMirrorError.saveFailed(error.localizedDescription)
        }
    }

    func removeCalendar(identifier: String) throws {
        guard let calendar = eventStore.calendar(withIdentifier: identifier) else { return }
        do {
            try eventStore.removeCalendar(calendar, commit: true)
        } catch {
            throw AppleCalendarMirrorError.saveFailed(error.localizedDescription)
        }
    }

    func fetchEvents(inCalendar identifier: String, from start: Date, to end: Date) -> [ManagedCalendarEventRecord] {
        guard let calendar = eventStore.calendar(withIdentifier: identifier), start < end else { return [] }
        // EventKit's predicateForEvents silently caps spans at 4 years; chunk into 3-year slices.
        let maxChunkSeconds: TimeInterval = 3 * 365 * 86_400
        var results: [ManagedCalendarEventRecord] = []
        var seenEventIDs: Set<String> = []
        var cursor = start
        while cursor < end {
            let sliceEnd = min(end, cursor.addingTimeInterval(maxChunkSeconds))
            let predicate = eventStore.predicateForEvents(withStart: cursor, end: sliceEnd, calendars: [calendar])
            for event in eventStore.events(matching: predicate) {
                if let eventID = event.eventIdentifier {
                    guard seenEventIDs.insert(eventID).inserted else { continue }
                }
                results.append(
                    ManagedCalendarEventRecord(
                        eventIdentifier: event.eventIdentifier,
                        title: event.title ?? "",
                        startDate: event.startDate,
                        endDate: event.endDate,
                        isAllDay: event.isAllDay,
                        url: event.url,
                        notes: event.notes
                    )
                )
            }
            cursor = sliceEnd
        }
        return results
    }

    func saveEvent(_ record: ManagedCalendarEventRecord, inCalendar identifier: String, commit: Bool) throws {
        guard let calendar = eventStore.calendar(withIdentifier: identifier) else {
            throw AppleCalendarMirrorError.noWritableCalendarSource
        }
        let event: EKEvent
        if let existingID = record.eventIdentifier,
           let existing = eventStore.event(withIdentifier: existingID) {
            event = existing
        } else {
            event = EKEvent(eventStore: eventStore)
            event.calendar = calendar
        }
        event.title = record.title
        event.isAllDay = record.isAllDay
        event.startDate = record.startDate
        event.endDate = record.endDate
        event.url = record.url
        event.notes = record.notes
        do {
            try eventStore.save(event, span: .thisEvent, commit: commit)
        } catch {
            throw AppleCalendarMirrorError.saveFailed(error.localizedDescription)
        }
    }

    func deleteEvent(identifier: String, commit: Bool) throws {
        guard let event = eventStore.event(withIdentifier: identifier) else { return }
        do {
            try eventStore.remove(event, span: .thisEvent, commit: commit)
        } catch {
            throw AppleCalendarMirrorError.saveFailed(error.localizedDescription)
        }
    }

    func commit() throws {
        do {
            try eventStore.commit()
        } catch {
            throw AppleCalendarMirrorError.saveFailed(error.localizedDescription)
        }
    }

    /// Resolves a writable `EKSource` without assuming `.local` is enabled (on iOS with
    /// iCloud Calendar active, Apple disables `.local` sources).
    private func preferredWritableSource() -> EKSource? {
        if let defaultSource = eventStore.defaultCalendarForNewEvents?.source {
            return defaultSource
        }
        let preferredOrder: [EKSourceType] = [.calDAV, .exchange, .local]
        for type in preferredOrder {
            if let source = eventStore.sources.first(where: { $0.sourceType == type }) {
                return source
            }
        }
        return eventStore.sources.first(where: {
            $0.sourceType != .subscribed && $0.sourceType != .birthdays
        })
    }
}

// MARK: - Mirror Coordinator

struct AppleCalendarReconcileStats: Equatable, Sendable {
    var inserted: Int = 0
    var updated: Int = 0
    var deleted: Int = 0
    var unchanged: Int = 0
}

private struct AppleCalendarReconcileOutcome: Sendable {
    let calendarIdentifier: String
    let calendarTitle: String
    let stats: AppleCalendarReconcileStats
    let minSyncedDate: Date?
    let maxSyncedDate: Date?
}

/// Serializes all EventKit IPC off `@MainActor`.
private actor EventKitMirrorWorker {
    private let client: EventKitCalendarClient

    init(client: EventKitCalendarClient) {
        self.client = client
    }

    func removeCalendar(identifier: String) {
        try? client.removeCalendar(identifier: identifier)
    }

    func reconcileCalendar(
        existingCalendarIdentifier: String?,
        existingCalendarTitle: String,
        previousMinSyncedDate: Date?,
        previousMaxSyncedDate: Date?,
        desiredTitle: String,
        claimedCalendarIDs: Set<String>,
        viewTitle: String,
        items: [WorkspaceCalendarItem],
        groupID: UUID?,
        now: Date,
        calendar: Calendar
    ) throws -> AppleCalendarReconcileOutcome {
        let managedCalendar: ManagedCalendarRecord
        if let found = client.findCalendar(
            identifier: existingCalendarIdentifier,
            fallbackTitle: existingCalendarTitle,
            excludingIdentifiers: claimedCalendarIDs
        ) ?? client.findCalendar(
            identifier: nil,
            fallbackTitle: desiredTitle,
            excludingIdentifiers: claimedCalendarIDs
        ) {
            if found.title != desiredTitle {
                try client.renameCalendar(identifier: found.identifier, title: desiredTitle)
            }
            managedCalendar = ManagedCalendarRecord(identifier: found.identifier, title: desiredTitle)
        } else {
            managedCalendar = try client.createCalendar(title: desiredTitle)
        }

        var windowStart = calendar.date(byAdding: .year, value: -2, to: now) ?? now.addingTimeInterval(-63_072_000)
        var windowEnd = calendar.date(byAdding: .year, value: 5, to: now) ?? now.addingTimeInterval(157_680_000)
        if let prevMin = previousMinSyncedDate, prevMin < windowStart {
            windowStart = prevMin
        }
        if let prevMax = previousMaxSyncedDate, prevMax > windowEnd {
            windowEnd = prevMax
        }
        var nextMinSynced: Date?
        var nextMaxSynced: Date?
        for item in items {
            let itemFloor = item.startDate.addingTimeInterval(-86_400)
            let itemCeil = item.endDate.addingTimeInterval(86_400)
            if itemFloor < windowStart { windowStart = itemFloor }
            if itemCeil > windowEnd { windowEnd = itemCeil }
            if let currentMin = nextMinSynced {
                if itemFloor < currentMin { nextMinSynced = itemFloor }
            } else {
                nextMinSynced = itemFloor
            }
            if let currentMax = nextMaxSynced {
                if itemCeil > currentMax { nextMaxSynced = itemCeil }
            } else {
                nextMaxSynced = itemCeil
            }
        }

        let existingEvents = client.fetchEvents(
            inCalendar: managedCalendar.identifier,
            from: windowStart,
            to: windowEnd
        )

        var existingByURL: [String: ManagedCalendarEventRecord] = [:]
        var duplicateEventIDsToDelete: [String] = []
        for event in existingEvents where SpitiNoteDeepLink.isSpitiNoteURL(event.url) {
            guard let key = event.url?.absoluteString else { continue }
            if existingByURL[key] == nil {
                existingByURL[key] = event
            } else if let dupID = event.eventIdentifier {
                duplicateEventIDsToDelete.append(dupID)
            }
        }

        var desiredByURL: [String: ManagedCalendarEventRecord] = [:]
        for item in items {
            let record = AppleCalendarMirrorCoordinator.desiredEventRecord(
                for: item,
                viewTitle: viewTitle,
                groupID: groupID
            )
            if let key = record.url?.absoluteString {
                desiredByURL[key] = record
            }
        }

        var stats = AppleCalendarReconcileStats()

        for dupID in duplicateEventIDsToDelete {
            try client.deleteEvent(identifier: dupID, commit: false)
            stats.deleted += 1
        }

        for (urlKey, existing) in existingByURL where desiredByURL[urlKey] == nil {
            if let eventID = existing.eventIdentifier {
                try client.deleteEvent(identifier: eventID, commit: false)
                stats.deleted += 1
            }
        }

        for (urlKey, desired) in desiredByURL {
            if let existing = existingByURL[urlKey] {
                if Self.eventsEqual(existing, desired, calendar: calendar) {
                    stats.unchanged += 1
                } else {
                    let updated = ManagedCalendarEventRecord(
                        eventIdentifier: existing.eventIdentifier,
                        title: desired.title,
                        startDate: desired.startDate,
                        endDate: desired.endDate,
                        isAllDay: desired.isAllDay,
                        url: desired.url,
                        notes: desired.notes
                    )
                    try client.saveEvent(updated, inCalendar: managedCalendar.identifier, commit: false)
                    stats.updated += 1
                }
            } else {
                try client.saveEvent(desired, inCalendar: managedCalendar.identifier, commit: false)
                stats.inserted += 1
            }
        }

        if stats.deleted > 0 || stats.updated > 0 || stats.inserted > 0 {
            try client.commit()
        }

        return AppleCalendarReconcileOutcome(
            calendarIdentifier: managedCalendar.identifier,
            calendarTitle: managedCalendar.title,
            stats: stats,
            minSyncedDate: nextMinSynced,
            maxSyncedDate: nextMaxSynced
        )
    }

    private static func eventsEqual(
        _ lhs: ManagedCalendarEventRecord,
        _ rhs: ManagedCalendarEventRecord,
        calendar: Calendar
    ) -> Bool {
        guard lhs.title == rhs.title,
              lhs.isAllDay == rhs.isAllDay,
              lhs.url == rhs.url,
              lhs.notes == rhs.notes
        else {
            return false
        }
        if lhs.isAllDay {
            return calendar.isDate(lhs.startDate, inSameDayAs: rhs.startDate)
                && calendar.isDate(lhs.endDate, inSameDayAs: rhs.endDate)
        }
        return abs(lhs.startDate.timeIntervalSince(rhs.startDate)) < 1.0
            && abs(lhs.endDate.timeIntervalSince(rhs.endDate)) < 1.0
    }
}

@MainActor
@Observable
final class AppleCalendarMirrorCoordinator {
    private(set) var configsByViewID: [String: AppleCalendarMirrorConfig]
    private(set) var syncingViewIDs: Set<String> = []

    @ObservationIgnored private let store: AppleCalendarMirrorStore
    @ObservationIgnored private let client: EventKitCalendarClient
    @ObservationIgnored private let worker: EventKitMirrorWorker
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var pendingBackgroundTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var syncingCountsByViewID: [String: Int] = [:]
    @ObservationIgnored private var pendingRemovalViewIDs: Set<String> = []

    init(
        rootDirectory: URL,
        client: EventKitCalendarClient = EKEventStoreCalendarClient(),
        calendar: Calendar = .current
    ) {
        let mirrorStore = AppleCalendarMirrorStore(rootDirectory: rootDirectory)
        self.store = mirrorStore
        self.client = client
        self.worker = EventKitMirrorWorker(client: client)
        self.calendar = calendar
        self.configsByViewID = mirrorStore.allConfigs
    }

    var hasAnyEnabledMirror: Bool {
        configsByViewID.values.contains(where: \.isEnabled)
    }

    func config(for viewID: String) -> AppleCalendarMirrorConfig? {
        configsByViewID[viewID]
    }

    func isEnabled(for viewID: String) -> Bool {
        configsByViewID[viewID]?.isEnabled == true
    }

    func statusSubtitle(for viewID: String) -> String? {
        guard let config = configsByViewID[viewID], config.isEnabled else { return nil }
        if syncingViewIDs.contains(viewID) {
            return "Syncing…"
        }
        if let error = config.lastError, !error.isEmpty {
            return error
        }
        guard config.lastSyncedAt != nil else {
            return "Not synced yet"
        }
        return "Synced to \(config.calendarTitle)"
    }

    static func managedCalendarTitle(viewTitle: String, groupName: String?) -> String {
        let trimmedView = viewTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeView = trimmedView.isEmpty ? "Calendar" : trimmedView
        if let groupName {
            let trimmedGroup = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedGroup.isEmpty {
                return "Spiti+ · \(trimmedGroup) · \(safeView)"
            }
        }
        return "Spiti+ · \(safeView)"
    }

    nonisolated static func desiredEventRecord(
        for item: WorkspaceCalendarItem,
        viewTitle: String,
        groupID: UUID?
    ) -> ManagedCalendarEventRecord {
        let formattedTitle = item.title
        let deepLinkURL = SpitiNoteDeepLink(
            groupID: groupID,
            path: item.pagePath,
            itemID: item.id
        )?.url
        let notesFooter = "Synced from Spiti+ (\(viewTitle)). Edit in Spiti+."
        return ManagedCalendarEventRecord(
            eventIdentifier: nil,
            title: formattedTitle,
            startDate: item.startDate,
            endDate: item.endDate,
            isAllDay: item.isAllDay,
            url: deepLinkURL,
            notes: notesFooter
        )
    }

    @discardableResult
    func enable(
        view: WorkspaceView,
        items: [WorkspaceCalendarItem],
        groupID: UUID?,
        groupName: String?,
        now: Date = Date()
    ) async throws -> AppleCalendarReconcileStats {
        let auth = client.authorizationState()
        switch auth {
        case .notDetermined:
            let granted = try await client.requestFullAccess()
            if !granted {
                recordFailure(view: view, groupName: groupName, error: .permissionDenied)
                throw AppleCalendarMirrorError.permissionDenied
            }
        case .fullAccess:
            break
        case .denied:
            recordFailure(view: view, groupName: groupName, error: .permissionDenied)
            throw AppleCalendarMirrorError.permissionDenied
        case .restricted:
            recordFailure(view: view, groupName: groupName, error: .permissionRestricted)
            throw AppleCalendarMirrorError.permissionRestricted
        }

        let baseTitle = Self.managedCalendarTitle(viewTitle: view.title, groupName: groupName)
        let title = uniqueCalendarTitle(baseTitle: baseTitle, forViewID: view.id)
        let existingConfig = configsByViewID[view.id]
        let wasPreviouslySynced = (existingConfig?.lastSyncedAt != nil)
        var config = existingConfig ?? AppleCalendarMirrorConfig(
            viewID: view.id,
            isEnabled: true,
            calendarIdentifier: nil,
            calendarTitle: title,
            lastSyncedAt: nil,
            lastError: nil
        )
        config.isEnabled = true
        config.calendarTitle = title
        config.lastError = nil
        pendingRemovalViewIDs.remove(view.id)
        configsByViewID = store.upsert(config)

        do {
            return try await reconcile(
                view: view,
                items: items,
                groupID: groupID,
                groupName: groupName,
                now: now
            )
        } catch {
            if !wasPreviouslySynced, var rolledBack = configsByViewID[view.id] {
                rolledBack.isEnabled = false
                rolledBack.lastError = error.localizedDescription
                configsByViewID = store.upsert(rolledBack)
            }
            throw error
        }
    }

    func disable(viewID: String, removeCalendar: Bool) {
        let identifier = removeCalendar ? configsByViewID[viewID]?.calendarIdentifier : nil
        if removeCalendar && identifier == nil && (syncingCountsByViewID[viewID] ?? 0) > 0 {
            pendingRemovalViewIDs.insert(viewID)
        } else if !removeCalendar {
            pendingRemovalViewIDs.remove(viewID)
        }
        configsByViewID = store.remove(viewID: viewID)
        if let identifier {
            let worker = self.worker
            let task = Task.detached(priority: .utility) {
                await worker.removeCalendar(identifier: identifier)
            }
            pendingBackgroundTasks.append(task)
        }
    }

    func disableAsync(viewID: String, removeCalendar: Bool) async {
        let identifier = removeCalendar ? configsByViewID[viewID]?.calendarIdentifier : nil
        if removeCalendar && identifier == nil && (syncingCountsByViewID[viewID] ?? 0) > 0 {
            pendingRemovalViewIDs.insert(viewID)
        } else if !removeCalendar {
            pendingRemovalViewIDs.remove(viewID)
        }
        configsByViewID = store.remove(viewID: viewID)
        if let identifier {
            await worker.removeCalendar(identifier: identifier)
        }
    }

    func waitForPendingBackgroundWork() async {
        let tasks = pendingBackgroundTasks
        pendingBackgroundTasks.removeAll()
        for task in tasks {
            await task.value
        }
    }

    func disableAll(removeCalendars: Bool) {
        let viewIDs = Array(configsByViewID.keys)
        for viewID in viewIDs {
            disable(viewID: viewID, removeCalendar: removeCalendars)
        }
    }

    func remapMovedPaths(_ pathMapping: [String: String]) {
        guard !pathMapping.isEmpty else { return }
        let lowerMap = Dictionary(
            pathMapping.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
        configsByViewID = store.remapViewIDs(pathMapping)
        syncingViewIDs = Set(syncingViewIDs.map { lowerMap[$0.lowercased()] ?? $0 })
        pendingRemovalViewIDs = Set(pendingRemovalViewIDs.map { lowerMap[$0.lowercased()] ?? $0 })
        var remappedCounts: [String: Int] = [:]
        for (id, count) in syncingCountsByViewID {
            remappedCounts[lowerMap[id.lowercased()] ?? id, default: 0] += count
        }
        syncingCountsByViewID = remappedCounts
    }

    @discardableResult
    func reconcile(
        view: WorkspaceView,
        items: [WorkspaceCalendarItem],
        groupID: UUID?,
        groupName: String?,
        now: Date = Date()
    ) async throws -> AppleCalendarReconcileStats {
        guard var config = configsByViewID[view.id], config.isEnabled else {
            return AppleCalendarReconcileStats()
        }

        syncingCountsByViewID[view.id, default: 0] += 1
        syncingViewIDs.insert(view.id)
        defer {
            let remaining = (syncingCountsByViewID[view.id] ?? 1) - 1
            if remaining <= 0 {
                syncingCountsByViewID.removeValue(forKey: view.id)
                syncingViewIDs.remove(view.id)
            } else {
                syncingCountsByViewID[view.id] = remaining
            }
        }

        let auth = client.authorizationState()
        guard auth == .fullAccess else {
            let error: AppleCalendarMirrorError = (auth == .restricted) ? .permissionRestricted : .permissionDenied
            config.lastError = error.errorDescription
            configsByViewID = store.upsert(config)
            throw error
        }

        let claimedCalendarIDs = Set(
            configsByViewID.values
                .filter { $0.viewID != view.id }
                .compactMap(\.calendarIdentifier)
        )
        let baseTitle = Self.managedCalendarTitle(viewTitle: view.title, groupName: groupName)
        let desiredTitle = uniqueCalendarTitle(baseTitle: baseTitle, forViewID: view.id)

        do {
            let outcome = try await worker.reconcileCalendar(
                existingCalendarIdentifier: config.calendarIdentifier,
                existingCalendarTitle: config.calendarTitle,
                previousMinSyncedDate: config.minSyncedDate,
                previousMaxSyncedDate: config.maxSyncedDate,
                desiredTitle: desiredTitle,
                claimedCalendarIDs: claimedCalendarIDs,
                viewTitle: view.title,
                items: items,
                groupID: groupID,
                now: now,
                calendar: calendar
            )

            // Re-read config in case the view was disabled while EventKit IPC was in flight.
            guard var latest = configsByViewID[view.id], latest.isEnabled else {
                if pendingRemovalViewIDs.remove(view.id) != nil {
                    let calID = outcome.calendarIdentifier
                    let worker = self.worker
                    let task = Task.detached(priority: .utility) {
                        await worker.removeCalendar(identifier: calID)
                    }
                    pendingBackgroundTasks.append(task)
                }
                return outcome.stats
            }
            latest.calendarIdentifier = outcome.calendarIdentifier
            latest.calendarTitle = outcome.calendarTitle
            latest.lastSyncedAt = now
            latest.lastError = nil
            latest.minSyncedDate = outcome.minSyncedDate
            latest.maxSyncedDate = outcome.maxSyncedDate
            configsByViewID = store.upsert(latest)
            return outcome.stats
        } catch {
            if var latest = configsByViewID[view.id] {
                latest.lastError = error.localizedDescription
                configsByViewID = store.upsert(latest)
            }
            throw error
        }
    }

    func reconcileAllEnabled(
        views: [WorkspaceView],
        evaluate: (WorkspaceView) -> [WorkspaceCalendarItem],
        groupID: UUID?,
        groupName: String?,
        now: Date = Date()
    ) async {
        let viewsByID = Dictionary(uniqueKeysWithValues: views.map { ($0.id, $0) })
        let enabledIDs = configsByViewID.values.filter(\.isEnabled).map(\.viewID)
        for viewID in enabledIDs {
            guard let view = viewsByID[viewID], view.viewAs == .calendar else {
                await disableAsync(viewID: viewID, removeCalendar: true)
                continue
            }
            let items = evaluate(view)
            _ = try? await reconcile(
                view: view,
                items: items,
                groupID: groupID,
                groupName: groupName,
                now: now
            )
        }
    }

    private func recordFailure(view: WorkspaceView, groupName: String?, error: AppleCalendarMirrorError) {
        let title = Self.managedCalendarTitle(viewTitle: view.title, groupName: groupName)
        var config = configsByViewID[view.id] ?? AppleCalendarMirrorConfig(
            viewID: view.id,
            isEnabled: false,
            calendarIdentifier: nil,
            calendarTitle: title,
            lastSyncedAt: nil,
            lastError: nil
        )
        config.lastError = error.errorDescription
        configsByViewID = store.upsert(config)
    }

    private func uniqueCalendarTitle(baseTitle: String, forViewID viewID: String) -> String {
        let otherTitles = Set(
            configsByViewID.values
                .filter { $0.viewID != viewID && $0.isEnabled }
                .map(\.calendarTitle)
        )
        if !otherTitles.contains(baseTitle) {
            return baseTitle
        }
        var suffix = 2
        while otherTitles.contains("\(baseTitle) (\(suffix))") {
            suffix += 1
        }
        return "\(baseTitle) (\(suffix))"
    }
}

/// Owns the per-workspace EventKit calendar mirror lifecycle, debounced reconciliation,
/// and observation of `WorkspaceStore` mutations so `WorkspaceStore` stays unaware of
/// Apple Calendar / EventKit.
@MainActor
@Observable
final class AppleCalendarMirrorController {
    let coordinator: AppleCalendarMirrorCoordinator
    @ObservationIgnored private weak var store: WorkspaceStore?
    @ObservationIgnored private var storeObserverID: UUID?
    @ObservationIgnored private var pendingReconcileTask: Task<Void, Never>?
    @ObservationIgnored var debounceMilliseconds: Int = 350

    init(
        store: WorkspaceStore,
        rootDirectory: URL,
        client: EventKitCalendarClient = EKEventStoreCalendarClient(),
        calendar: Calendar = .current
    ) {
        self.store = store
        self.coordinator = AppleCalendarMirrorCoordinator(
            rootDirectory: rootDirectory,
            client: client,
            calendar: calendar
        )
        self.storeObserverID = store.addChangeObserver { [weak self] event in
            self?.handleWorkspaceChange(event)
        }
        reconcileIfNeeded()
    }

    deinit {
        pendingReconcileTask?.cancel()
    }

    var configsByViewID: [String: AppleCalendarMirrorConfig] {
        coordinator.configsByViewID
    }

    var syncingViewIDs: Set<String> {
        coordinator.syncingViewIDs
    }

    var hasAnyEnabledMirror: Bool {
        coordinator.hasAnyEnabledMirror
    }

    func config(for viewID: String) -> AppleCalendarMirrorConfig? {
        coordinator.config(for: viewID)
    }

    func isEnabled(for viewID: String) -> Bool {
        coordinator.isEnabled(for: viewID)
    }

    func statusSubtitle(for viewID: String) -> String? {
        coordinator.statusSubtitle(for: viewID)
    }

    @discardableResult
    func enable(
        view: WorkspaceView,
        items: [WorkspaceCalendarItem]? = nil,
        now: Date = Date()
    ) async throws -> AppleCalendarReconcileStats {
        let resolvedItems = items ?? store?.evaluateView(view).calendarItems ?? []
        return try await coordinator.enable(
            view: view,
            items: resolvedItems,
            groupID: store?.groupID,
            groupName: store?.groupName,
            now: now
        )
    }

    func disable(viewID: String, removeCalendar: Bool) {
        coordinator.disable(viewID: viewID, removeCalendar: removeCalendar)
    }

    func disableAsync(viewID: String, removeCalendar: Bool) async {
        await coordinator.disableAsync(viewID: viewID, removeCalendar: removeCalendar)
    }

    func disableAll(removeCalendars: Bool) {
        coordinator.disableAll(removeCalendars: removeCalendars)
    }

    func reconcileIfNeeded() {
        guard !ProcessInfo.isBenchmarkIsolated, coordinator.hasAnyEnabledMirror else { return }
        pendingReconcileTask?.cancel()
        let delayMs = debounceMilliseconds
        pendingReconcileTask = Task { @MainActor [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self, self.coordinator.hasAnyEnabledMirror else { return }
            await self.performReconcile()
        }
    }

    func waitForPendingReconcile() async {
        await pendingReconcileTask?.value
    }

    func waitForPendingBackgroundWork() async {
        await coordinator.waitForPendingBackgroundWork()
    }

    private func handleWorkspaceChange(_ event: WorkspaceStore.WorkspaceChangeEvent) {
        switch event {
        case .contentChanged:
            reconcileIfNeeded()
        case .pathsMoved(let pathMapping, _):
            coordinator.remapMovedPaths(pathMapping)
            reconcileIfNeeded()
        case .logicalPathsRemoved, .layoutDeleted:
            break
        }
    }

    private func performReconcile() async {
        guard let store else { return }
        let views = store.index.entries
            .filter(\.isView)
            .compactMap { store.resolveView(at: $0.path)?.resolvedView }
        let gid = store.groupID
        let gname = store.groupName
        await coordinator.reconcileAllEnabled(
            views: views,
            evaluate: { [weak store] view in
                guard let store else { return [] }
                return store.evaluateView(view).calendarItems
            },
            groupID: gid,
            groupName: gname
        )
    }
}

// MARK: - Zero-Permission .ics Exporter (RFC 5545)

enum ICalendarExporter {
    static func export(
        items: [WorkspaceCalendarItem],
        viewTitle: String,
        groupID: UUID?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Data? {
        guard !items.isEmpty else { return nil }
        var lines: [String] = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//Spiti+//Calendar View//EN",
            "CALSCALE:GREGORIAN",
            "X-WR-CALNAME:\(escapeText(viewTitle))",
        ]

        let dtStamp = utcDateTimeString(now)
        for item in items {
            let summary = item.title
            let uidSeed = "\(groupID?.uuidString.lowercased() ?? "local")-\(item.id)"
            let safeSeed = sanitizeUIDComponent(uidSeed)
            let uid = "\(safeSeed)@spiti.app"
            let deepLink = SpitiNoteDeepLink(groupID: groupID, path: item.pagePath, itemID: item.id)?.url

            lines.append("BEGIN:VEVENT")
            lines.append("UID:\(uid)")
            lines.append("DTSTAMP:\(dtStamp)")
            if item.isAllDay {
                let startDay = calendar.startOfDay(for: item.startDate)
                let endDay = calendar.startOfDay(for: item.endDate)
                let exclusiveEnd = calendar.date(byAdding: .day, value: 1, to: endDay) ?? endDay.addingTimeInterval(86_400)
                lines.append("DTSTART;VALUE=DATE:\(localDateString(startDay, calendar: calendar))")
                lines.append("DTEND;VALUE=DATE:\(localDateString(exclusiveEnd, calendar: calendar))")
            } else {
                lines.append("DTSTART:\(utcDateTimeString(item.startDate))")
                let effectiveEnd = item.endDate > item.startDate
                    ? item.endDate
                    : item.startDate.addingTimeInterval(1800)
                lines.append("DTEND:\(utcDateTimeString(effectiveEnd))")
            }
            lines.append("SUMMARY:\(escapeText(summary))")
            if let deepLink {
                lines.append("URL:\(deepLink.absoluteString)")
            }
            lines.append("DESCRIPTION:\(escapeText("Exported from Spiti+ (\(viewTitle)). Edit in Spiti+."))")
            lines.append("END:VEVENT")
        }

        lines.append("END:VCALENDAR")
        let folded = lines.map(foldLine)
        let payload = folded.joined(separator: "\r\n") + "\r\n"
        return Data(payload.utf8)
    }

    private static func sanitizeUIDComponent(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        var out = ""
        out.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            if allowed.contains(scalar) {
                out.unicodeScalars.append(scalar)
            } else {
                out.append(String(format: "_%02X", scalar.value & 0xFF))
            }
        }
        return out.isEmpty ? "item" : out
    }

    /// RFC 5545 §3.1: content lines SHOULD NOT exceed 75 octets excluding CRLF.
    /// Fold on UTF-8 character boundaries using CRLF + single space.
    private static func foldLine(_ line: String) -> String {
        guard line.utf8.count > 75 else { return line }
        var result = ""
        var currentBytes = 0
        var isFirstLine = true
        for ch in line {
            let chBytes = ch.utf8.count
            let limit = isFirstLine ? 75 : 74 // continuation lines start with 1-byte space
            if currentBytes > 0 && currentBytes + chBytes > limit {
                result.append("\r\n ")
                currentBytes = 0
                isFirstLine = false
            }
            result.append(ch)
            currentBytes += chBytes
        }
        return result
    }

    static func suggestedFilename(for viewTitle: String) -> String {
        let slug = WorkspacePath.slugify(viewTitle.isEmpty ? "calendar" : viewTitle)
        return "\(slug.isEmpty ? "calendar" : slug).ics"
    }

    private static func escapeText(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private static func localDateString(_ date: Date, calendar: Calendar) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let comps = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    private static func utcDateTimeString(_ date: Date) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02dT%02d%02d%02dZ",
            comps.year ?? 1970,
            comps.month ?? 1,
            comps.day ?? 1,
            comps.hour ?? 0,
            comps.minute ?? 0,
            comps.second ?? 0
        )
    }
}

struct ICalendarExportItem: Transferable {
    let filename: String
    private let makeData: @Sendable () -> Data

    init(filename: String, data: Data) {
        self.filename = filename
        self.makeData = { data }
    }

    init(filename: String, makeData: @escaping @Sendable () -> Data) {
        self.filename = filename
        self.makeData = makeData
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .calendarEvent) { item in
            item.makeData()
        }
        .suggestedFileName { item in
            item.filename
        }
    }
}

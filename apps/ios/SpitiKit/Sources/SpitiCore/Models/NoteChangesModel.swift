import Foundation
import NotesPeer

public struct NoteChangeEntry: Identifiable, Equatable {
    public let id: String
    public let timestamp: Date?
    public let authorID: UUID?
    public let authorName: String
    public var agentSessionID: String? = nil
    public var agentSessionTitle: String? = nil
    public var actorSystem: String? = nil
    public var actorID: String? = nil
    public var actorHandle: String? = nil
    public let isLocalDevice: Bool
    public let isFolderSync: Bool
    public let isRestore: Bool
    public let isCurrent: Bool
    public let markdown: String
    public let previousMarkdown: String?
    public let addedLines: Int
    public let removedLines: Int

    public init(
        id: String,
        timestamp: Date?,
        authorID: UUID?,
        authorName: String,
        agentSessionID: String? = nil,
        agentSessionTitle: String? = nil,
        actorSystem: String? = nil,
        actorID: String? = nil,
        actorHandle: String? = nil,
        isLocalDevice: Bool,
        isFolderSync: Bool,
        isRestore: Bool,
        isCurrent: Bool,
        markdown: String,
        previousMarkdown: String?,
        addedLines: Int,
        removedLines: Int
    ) {
        self.id = id
        self.timestamp = timestamp
        self.authorID = authorID
        self.authorName = authorName
        self.agentSessionID = agentSessionID
        self.agentSessionTitle = agentSessionTitle
        self.actorSystem = actorSystem
        self.actorID = actorID
        self.actorHandle = actorHandle
        self.isLocalDevice = isLocalDevice
        self.isFolderSync = isFolderSync
        self.isRestore = isRestore
        self.isCurrent = isCurrent
        self.markdown = markdown
        self.previousMarkdown = previousMarkdown
        self.addedLines = addedLines
        self.removedLines = removedLines
    }

    public var isAgentEdit: Bool {
        let hasSession = !(agentSessionID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasActor = !(actorHandle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return hasSession || hasActor
    }

    public var displayAuthorLabel: String {
        if let handle = actorHandle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !handle.isEmpty {
            return handle
        }
        if let title = agentSessionTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            return "Agent · \(title)"
        }
        if isAgentEdit {
            return "Agent"
        }
        return authorName
    }

    public var isInitialCreation: Bool {
        previousMarkdown == nil
    }

    public var changeSummaryText: String {
        if isRestore {
            return "Restored earlier version"
        }
        if isInitialCreation {
            return "Created note"
        }
        switch (addedLines, removedLines) {
        case (0, 0):
            return "No text changes"
        case (let added, 0):
            return added == 1 ? "+1 line" : "+\(added) lines"
        case (0, let removed):
            return removed == 1 ? "−1 line" : "−\(removed) lines"
        case (let added, let removed):
            return "+\(added) −\(removed) lines"
        }
    }

    public var previewSnippet: String? {
        if isInitialCreation {
            let bodyLines = NoteLineDiff.lines(of: NoteDocument(markdown).body)
            for line in bodyLines {
                let cleaned = Self.cleanSnippet(line)
                if !cleaned.isEmpty { return cleaned }
            }
            return nil
        }
        let hunks = NoteLineDiff.hunks(from: previousMarkdown, to: markdown, contextLines: 0)
        for hunk in hunks {
            for line in hunk.lines where line.kind == .added {
                let cleaned = Self.cleanSnippet(line.text)
                if !cleaned.isEmpty { return cleaned }
            }
        }
        for hunk in hunks {
            for line in hunk.lines where line.kind == .removed {
                let cleaned = Self.cleanSnippet(line.text)
                if !cleaned.isEmpty { return cleaned }
            }
        }
        return nil
    }

    private static func cleanSnippet(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "---" { return "" }
        while text.hasPrefix("#") {
            text.removeFirst()
        }
        text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("- [ ] ") || text.hasPrefix("- [x] ") || text.hasPrefix("- [X] ") {
            text = String(text.dropFirst(6))
        } else if text.hasPrefix("- ") || text.hasPrefix("* ") {
            text = String(text.dropFirst(2))
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    public static func from(
        peerChange: PeerNoteChange,
        isCurrent: Bool,
        localDisplayName: String,
        roster: HouseholdRoster?
    ) -> NoteChangeEntry {
        let authorID = peerChange.authorId.flatMap(UUID.init(uuidString:))
        let resolvedAuthor: String = {
            if let authorID,
               let member = roster?.members.first(where: { $0.id == authorID }),
               !member.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return member.name
            }
            if let peerName = peerChange.authorName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !peerName.isEmpty {
                return peerName
            }
            if peerChange.isLocalDevice {
                let local = localDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !local.isEmpty { return local }
                if let current = roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines),
                   !current.isEmpty {
                    return current
                }
                return "You"
            }
            return "Household device"
        }()

        let timestamp = peerChange.timestampMs > 0
            ? Date(timeIntervalSince1970: TimeInterval(peerChange.timestampMs) / 1000.0)
            : nil

        return NoteChangeEntry(
            id: peerChange.id,
            timestamp: timestamp,
            authorID: authorID,
            authorName: resolvedAuthor,
            agentSessionID: peerChange.agentSessionId,
            agentSessionTitle: peerChange.agentSessionTitle,
            actorSystem: peerChange.actorSystem,
            actorID: peerChange.actorId,
            actorHandle: peerChange.actorHandle,
            isLocalDevice: peerChange.isLocalDevice,
            isFolderSync: peerChange.isFolderSync,
            isRestore: peerChange.isRestore,
            isCurrent: isCurrent,
            markdown: peerChange.markdown,
            previousMarkdown: peerChange.previousMarkdown,
            addedLines: Int(peerChange.addedLines),
            removedLines: Int(peerChange.removedLines)
        )
    }
}

public struct NoteChangeDayGroup: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let changes: [NoteChangeEntry]

    public static func group(
        _ changes: [NoteChangeEntry],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [NoteChangeDayGroup] {
        var groups: [NoteChangeDayGroup] = []
        let currentYear = calendar.component(.year, from: now)

        for change in changes {
            let (key, title): (String, String)
            if let date = change.timestamp {
                let startOfDay = calendar.startOfDay(for: date)
                key = String(Int(startOfDay.timeIntervalSince1970))
                if calendar.isDate(date, inSameDayAs: now) {
                    title = "Today"
                } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                          calendar.isDate(date, inSameDayAs: yesterday) {
                    title = "Yesterday"
                } else if calendar.component(.year, from: date) == currentYear {
                    title = date.formatted(.dateTime.month(.abbreviated).day())
                } else {
                    title = date.formatted(.dateTime.month(.abbreviated).day().year())
                }
            } else {
                key = "earlier"
                title = "Earlier"
            }

            if let lastIndex = groups.indices.last, groups[lastIndex].id == key {
                let existing = groups[lastIndex]
                groups[lastIndex] = NoteChangeDayGroup(
                    id: existing.id,
                    title: existing.title,
                    changes: existing.changes + [change]
                )
            } else {
                groups.append(NoteChangeDayGroup(id: key, title: title, changes: [change]))
            }
        }
        return groups
    }

    public init(
        id: String,
        title: String,
        changes: [NoteChangeEntry]
    ) {
        self.id = id
        self.title = title
        self.changes = changes
    }
}

public enum NoteDiffLineKind: Equatable {
    case context
    case added
    case removed
}

public struct NoteDiffLine: Identifiable, Equatable {
    public let id: Int
    public let kind: NoteDiffLineKind
    public let text: String

    public init(
        id: Int,
        kind: NoteDiffLineKind,
        text: String
    ) {
        self.id = id
        self.kind = kind
        self.text = text
    }
}

public struct NoteDiffHunk: Identifiable, Equatable {
    public let id: Int
    public let skippedBeforeCount: Int
    public let lines: [NoteDiffLine]

    public init(
        id: Int,
        skippedBeforeCount: Int,
        lines: [NoteDiffLine]
    ) {
        self.id = id
        self.skippedBeforeCount = skippedBeforeCount
        self.lines = lines
    }
}

public enum NoteLineDiff {
    public static func lines(of text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    public static func diffLines(from previous: String?, to current: String) -> [NoteDiffLine] {
        let newLines = lines(of: current)
        guard let previous else {
            return newLines.enumerated().map { NoteDiffLine(id: $0.offset, kind: .added, text: $0.element) }
        }
        let oldLines = lines(of: previous)

        var prefix = 0
        while prefix < oldLines.count, prefix < newLines.count, oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix + prefix < oldLines.count,
              suffix + prefix < newLines.count,
              oldLines[oldLines.count - 1 - suffix] == newLines[newLines.count - 1 - suffix] {
            suffix += 1
        }

        let oldMid = Array(oldLines[prefix..<(oldLines.count - suffix)])
        let newMid = Array(newLines[prefix..<(newLines.count - suffix)])

        var result: [(NoteDiffLineKind, String)] = []
        result.reserveCapacity(oldLines.count + newLines.count)

        for i in 0..<prefix {
            result.append((.context, oldLines[i]))
        }

        if oldMid.isEmpty {
            for line in newMid { result.append((.added, line)) }
        } else if newMid.isEmpty {
            for line in oldMid { result.append((.removed, line)) }
        } else if oldMid.count * newMid.count <= 160_000 {
            let m = oldMid.count
            let n = newMid.count
            var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if oldMid[i] == newMid[j] {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
            var i = 0
            var j = 0
            while i < m && j < n {
                if oldMid[i] == newMid[j] {
                    result.append((.context, oldMid[i]))
                    i += 1
                    j += 1
                } else if dp[i + 1][j] >= dp[i][j + 1] {
                    result.append((.removed, oldMid[i]))
                    i += 1
                } else {
                    result.append((.added, newMid[j]))
                    j += 1
                }
            }
            while i < m {
                result.append((.removed, oldMid[i]))
                i += 1
            }
            while j < n {
                result.append((.added, newMid[j]))
                j += 1
            }
        } else {
            for line in oldMid { result.append((.removed, line)) }
            for line in newMid { result.append((.added, line)) }
        }

        for i in (oldLines.count - suffix)..<oldLines.count {
            result.append((.context, oldLines[i]))
        }

        return result.enumerated().map { index, item in
            NoteDiffLine(id: index, kind: item.0, text: item.1)
        }
    }

    public static func hunks(from previous: String?, to current: String, contextLines: Int = 2) -> [NoteDiffHunk] {
        let all = diffLines(from: previous, to: current)
        guard !all.isEmpty else { return [] }

        let changedIndices = all.indices.filter { all[$0].kind != .context }
        guard !changedIndices.isEmpty else { return [] }

        var ranges: [ClosedRange<Int>] = []
        for idx in changedIndices {
            let lower = max(0, idx - contextLines)
            let upper = min(all.count - 1, idx + contextLines)
            if let last = ranges.last, lower <= last.upperBound + 1 {
                ranges[ranges.count - 1] = last.lowerBound...max(last.upperBound, upper)
            } else {
                ranges.append(lower...upper)
            }
        }

        var hunks: [NoteDiffHunk] = []
        var cursor = 0
        for (hunkIndex, range) in ranges.enumerated() {
            let skipped = max(0, range.lowerBound - cursor)
            hunks.append(
                NoteDiffHunk(
                    id: hunkIndex,
                    skippedBeforeCount: skipped,
                    lines: Array(all[range])
                )
            )
            cursor = range.upperBound + 1
        }
        return hunks
    }
}

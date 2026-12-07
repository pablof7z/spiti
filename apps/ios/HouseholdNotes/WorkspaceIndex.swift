import Foundation

struct WorkspaceTagSummary: Equatable, Identifiable, Hashable {
    let tag: String
    let count: Int

    var id: String { tag }
    var display: String { "#\(tag)" }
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
    let phone: String?
    let email: String?
    let role: String?
    let directoryLabel: String?

    var id: String { path }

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
            let formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate("EEE MMM d")
            return ("Due \(formatter.string(from: target))", false, false)
        }
    }
}

enum WorkspaceHashtags {
    private static let regex = try! NSRegularExpression(
        pattern: #"(?:^|[\s(\[{,:;])(#([A-Za-z0-9][\p{L}\p{N}_-]{0,39}))"#
    )
    private static let codeSpanRegex = try! NSRegularExpression(pattern: #"`[^`\r\n]+`"#)
    private static let linkURLRegex = try! NSRegularExpression(pattern: #"\]\([^)\r\n]+\)"#)
    private static let bareURLRegex = try! NSRegularExpression(pattern: #"https?://\S+"#, options: .caseInsensitive)

    static func spans(in body: String) -> [(range: NSRange, tag: String)] {
        let ns = body as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard full.length > 0 else { return [] }

        let excluded = codeSpanRegex.matches(in: body, range: full).map(\.range)
            + linkURLRegex.matches(in: body, range: full).map(\.range)
            + bareURLRegex.matches(in: body, range: full).map(\.range)

        var results: [(NSRange, String)] = []
        for match in regex.matches(in: body, range: full) {
            let hashRange = match.range(at: 1)
            let nameRange = match.range(at: 2)
            guard hashRange.location != NSNotFound, nameRange.location != NSNotFound else { continue }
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

struct WorkspaceIndex {
    let entries: [WorkspaceEntrySummary]
    let allTags: [WorkspaceTagSummary]
    let crmTags: [WorkspaceTagSummary]

    static func build(
        paths: [String],
        textForPath: (String) -> String,
        modifiedAtForPath: (String) -> Date
    ) -> WorkspaceIndex {
        var summaries: [WorkspaceEntrySummary] = []
        var globalTagCounts: [String: Int] = [:]
        var crmTagCounts: [String: Int] = [:]

        for path in paths {
            let source = textForPath(path)
            let document = NoteDocument(source)
            let body = document.body
            let noteSummary = NoteSummary(text: body, pending: false, blocked: false, showsApproval: false)
            let fallbackTitle = WorkspacePath.displayName(for: path)
            let title = noteSummary.isUntitled ? fallbackTitle : noteSummary.title
            let preview = Self.twoLinePreview(from: body, omittingTitle: noteSummary.isUntitled ? nil : noteSummary.title)
            let tags = WorkspaceHashtags.extract(from: body)
            let isContact = WorkspacePath.isCRMPath(path)
            let dir = WorkspacePath.parentDirectory(of: path)

            for tag in tags {
                globalTagCounts[tag, default: 0] += 1
                if isContact {
                    crmTagCounts[tag, default: 0] += 1
                }
            }

            summaries.append(WorkspaceEntrySummary(
                path: path,
                title: title,
                preview: preview,
                updatedAt: modifiedAtForPath(path),
                dueDateString: document.dueDateString,
                dueDate: document.dueDate,
                tags: tags,
                isContact: isContact,
                phone: document.propertyValue(forKey: "phone"),
                email: document.propertyValue(forKey: "email"),
                role: document.propertyValue(forKey: "role") ?? document.propertyValue(forKey: "company"),
                directoryLabel: dir.isEmpty ? nil : dir
            ))
        }

        let allTags = globalTagCounts
            .map { WorkspaceTagSummary(tag: $0.key, count: $0.value) }
            .sorted { ($0.count, $1.tag) > ($1.count, $0.tag) }
        let crmTags = crmTagCounts
            .map { WorkspaceTagSummary(tag: $0.key, count: $0.value) }
            .sorted { ($0.count, $1.tag) > ($1.count, $0.tag) }

        return WorkspaceIndex(entries: summaries, allTags: allTags, crmTags: crmTags)
    }

    func upcomingDueItems(
        withinDays days: Int = 7,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [WorkspaceEntrySummary] {
        let startOfToday = calendar.startOfDay(for: now)
        guard let cutoff = calendar.date(byAdding: .day, value: days, to: startOfToday) else { return [] }
        return entries
            .filter { entry in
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

    func recentItems(limit: Int = 30) -> [WorkspaceEntrySummary] {
        entries
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.path.localizedCaseInsensitiveCompare(rhs.path) == .orderedAscending
            }
            .prefix(limit)
            .map { $0 }
    }

    var contacts: [WorkspaceEntrySummary] {
        entries
            .filter(\.isContact)
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Direct files in the directory of a README.md (sorted by most recent activity).
    func directoryCards(forReadmePath readmePath: String) -> [WorkspaceEntrySummary] {
        guard WorkspacePath.isReadme(readmePath) else { return [] }
        let dir = WorkspacePath.parentDirectory(of: readmePath)
        return entries
            .filter { entry in
                guard entry.path.caseInsensitiveCompare(readmePath) != .orderedSame else { return false }
                guard !entry.isContact else { return false }
                let parent = WorkspacePath.parentDirectory(of: entry.path)
                if parent.caseInsensitiveCompare(dir) == .orderedSame {
                    return true
                }
                if WorkspacePath.isReadme(entry.path) {
                    let grandParent = WorkspacePath.parentDirectory(of: parent)
                    if grandParent.caseInsensitiveCompare(dir) == .orderedSame,
                       parent.caseInsensitiveCompare(WorkspacePath.crmDirectory) != .orderedSame {
                        return true
                    }
                }
                return false
            }
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
    }

    func search(
        query: String,
        selectedTag: String? = nil,
        contactsOnly: Bool = false,
        textForPath: (String) -> String
    ) -> [WorkspaceEntrySummary] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTag = selectedTag?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased()
        let queryTag = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()).lowercased() : nil

        return entries
            .filter { entry in
                if contactsOnly && !entry.isContact { return false }
                if let tag = normalizedTag, !tag.isEmpty, !entry.tags.contains(tag) {
                    return false
                }
                if trimmed.isEmpty {
                    return normalizedTag != nil || contactsOnly
                }
                if let queryTag, !queryTag.isEmpty {
                    if entry.tags.contains(where: { $0.contains(queryTag) }) {
                        return true
                    }
                }
                if entry.title.localizedCaseInsensitiveContains(trimmed)
                    || entry.path.localizedCaseInsensitiveContains(trimmed)
                    || entry.tags.contains(where: { $0.localizedCaseInsensitiveContains(trimmed) })
                    || (entry.phone?.localizedCaseInsensitiveContains(trimmed) ?? false)
                    || (entry.email?.localizedCaseInsensitiveContains(trimmed) ?? false)
                    || (entry.role?.localizedCaseInsensitiveContains(trimmed) ?? false) {
                    return true
                }
                let doc = NoteDocument(textForPath(entry.path))
                if doc.customProperties.contains(where: {
                    $0.key.localizedCaseInsensitiveContains(trimmed) || $0.value.localizedCaseInsensitiveContains(trimmed)
                }) {
                    return true
                }
                return NoteSummary.plainText(from: doc.body).localizedCaseInsensitiveContains(trimmed)
            }
            .sorted { lhs, rhs in
                if contactsOnly {
                    return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
                }
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
    }

    static func twoLinePreview(from body: String, omittingTitle title: String?) -> String? {
        let lines = body
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var collected: [String] = []
        var skippedTitle = false
        for raw in lines {
            if raw.hasPrefix("![") && raw.contains("](") { continue }
            let clean = NoteSummary.plainText(from: raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            if !skippedTitle, let title, clean == title {
                skippedTitle = true
                continue
            }
            collected.append(clean)
            if collected.count == 2 { break }
        }
        return collected.isEmpty ? nil : collected.joined(separator: "\n")
    }
}

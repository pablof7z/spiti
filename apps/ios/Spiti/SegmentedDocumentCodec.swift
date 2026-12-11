import Foundation

struct SegmentedChecklistItem: Identifiable, Equatable, Hashable {
    var id: UUID = UUID()
    var isChecked: Bool
    var title: String
    var linkTarget: String?
    var wikilinkAlias: String? = nil
    var usesWikilink: Bool = true
    var indentLevel: Int = 0

    func toMarkdownLine() -> String {
        let indent = String(repeating: "  ", count: max(0, indentLevel))
        let box = isChecked ? "- [x] " : "- [ ] "
        let core: String
        if let linkTarget, !linkTarget.isEmpty {
            if usesWikilink {
                if let alias = wikilinkAlias, !alias.isEmpty {
                    core = "[[\(linkTarget)|\(alias)]]"
                } else {
                    core = "[[\(linkTarget)]]"
                }
            } else {
                let safeTitle = title.isEmpty ? WorkspacePath.displayName(for: linkTarget) : title
                core = "[\(safeTitle)](\(linkTarget))"
            }
        } else {
            core = title
        }
        return "\(indent)\(box)\(core)"
    }
}

enum SegmentedBlock: Identifiable, Equatable {
    case prose(id: UUID = UUID(), text: String)
    case checklist(id: UUID = UUID(), items: [SegmentedChecklistItem])
    case widget(id: UUID = UUID(), block: EmbeddedWidgetBlock, rawFence: String)
    case image(id: UUID = UUID(), alt: String, target: String)

    var id: UUID {
        switch self {
        case .prose(let id, _): return id
        case .checklist(let id, _): return id
        case .widget(let id, _, _): return id
        case .image(let id, _, _): return id
        }
    }
}

struct SegmentedDocument: Equatable {
    var title: String
    var hasLeadingTitle: Bool
    var blocks: [SegmentedBlock]
}

enum SegmentedDocumentCodec {
    private static let standaloneImageRegex = try! NSRegularExpression(
        pattern: #"^!\[([^\[\]\r\n]*)\]\(([^)\r\n]+)\)$"#
    )

    static func parse(_ body: String, preservingIDsFrom existingBlocks: [SegmentedBlock] = []) -> SegmentedDocument {
        let rawLines = body.components(separatedBy: "\n")
        var title = ""
        var hasLeadingTitle = false
        var startIndex = 0

        for (idx, line) in rawLines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed == "#" || trimmed.hasPrefix("# ") {
                title = trimmed == "#" ? "" : String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                hasLeadingTitle = true
                startIndex = idx + 1
                while startIndex < rawLines.count && rawLines[startIndex].trimmingCharacters(in: .whitespaces).isEmpty {
                    startIndex += 1
                }
            }
            break
        }

        // Parse embedded widgets with their exact source ranges
        let bodyRemainder = startIndex < rawLines.count
            ? rawLines[startIndex...].joined(separator: "\n")
            : ""
        let widgets = EmbeddedWidgetParser.parse(bodyRemainder)
        let nsBody = bodyRemainder as NSString

        // Split bodyRemainder into segments around widget ranges
        var segments: [(isWidget: Bool, text: String, widget: EmbeddedWidgetBlock?)] = []
        var cursor = 0
        for widget in widgets.sorted(by: { $0.fullRange.location < $1.fullRange.location }) {
            let start = widget.fullRange.location
            let end = widget.fullRange.location + widget.fullRange.length
            guard start >= cursor, end <= nsBody.length else { continue }
            if start > cursor {
                let before = nsBody.substring(with: NSRange(location: cursor, length: start - cursor))
                segments.append((false, before, nil))
            }
            let rawFence = nsBody.substring(with: widget.fullRange)
            segments.append((true, rawFence, widget))
            cursor = end
        }
        if cursor < nsBody.length {
            segments.append((false, nsBody.substring(from: cursor), nil))
        }

        var blocks: [SegmentedBlock] = []

        for segment in segments {
            if segment.isWidget, let widget = segment.widget {
                blocks.append(.widget(block: widget, rawFence: segment.text))
                continue
            }

            let lines = segment.text.components(separatedBy: "\n")
            var proseBuffer: [String] = []
            var checklistBuffer: [SegmentedChecklistItem] = []

            func flushProse() {
                while proseBuffer.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                    proseBuffer.removeFirst()
                }
                while proseBuffer.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                    proseBuffer.removeLast()
                }
                if !proseBuffer.isEmpty {
                    blocks.append(.prose(text: proseBuffer.joined(separator: "\n")))
                    proseBuffer.removeAll()
                }
            }

            func flushChecklist() {
                if !checklistBuffer.isEmpty {
                    blocks.append(.checklist(items: checklistBuffer))
                    checklistBuffer.removeAll()
                }
            }

            var activeFence: (marker: Character, count: Int)? = nil

            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if let fence = activeFence {
                    proseBuffer.append(line)
                    if isClosingFence(trimmed, marker: fence.marker, minCount: fence.count) {
                        activeFence = nil
                    }
                    continue
                }
                if let opened = openingFence(trimmed) {
                    flushChecklist()
                    activeFence = opened
                    proseBuffer.append(line)
                    continue
                }
                if let item = parseChecklistLine(line) {
                    flushProse()
                    checklistBuffer.append(item)
                } else if let img = parseStandaloneImageLine(line) {
                    flushChecklist()
                    flushProse()
                    blocks.append(.image(alt: img.alt, target: img.target))
                } else {
                    flushChecklist()
                    proseBuffer.append(line)
                }
            }

            flushChecklist()
            flushProse()
        }

        let reconciledBlocks = existingBlocks.isEmpty
            ? blocks
            : reconcileIDs(from: existingBlocks, into: blocks)
        return SegmentedDocument(title: title, hasLeadingTitle: hasLeadingTitle, blocks: reconciledBlocks)
    }

    private static func openingFence(_ trimmed: String) -> (marker: Character, count: Int)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        if first == "`" {
            let info = trimmed.dropFirst(count)
            if info.contains("`") { return nil }
        }
        return (first, count)
    }

    private static func isClosingFence(_ trimmed: String, marker: Character, minCount: Int) -> Bool {
        guard trimmed.first == marker else { return false }
        let count = trimmed.prefix(while: { $0 == marker }).count
        guard count >= minCount else { return false }
        return trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty
    }

    static func reconcileIDs(from oldBlocks: [SegmentedBlock], into newBlocks: [SegmentedBlock]) -> [SegmentedBlock] {
        enum Kind { case prose, checklist, widget, image }
        func kind(of block: SegmentedBlock) -> Kind {
            switch block {
            case .prose: return .prose
            case .checklist: return .checklist
            case .widget: return .widget
            case .image: return .image
            }
        }
        func sameContent(_ a: SegmentedBlock, _ b: SegmentedBlock) -> Bool {
            switch (a, b) {
            case (.prose(_, let t1), .prose(_, let t2)): return t1 == t2
            case (.widget(_, _, let f1), .widget(_, _, let f2)): return f1 == f2
            case (.image(_, let a1, let t1), .image(_, let a2, let t2)): return a1 == a2 && t1 == t2
            case (.checklist(_, let i1), .checklist(_, let i2)):
                return i1.map(\.title) == i2.map(\.title) && i1.map(\.linkTarget) == i2.map(\.linkTarget)
            default: return false
            }
        }
        func reconcileChecklistItems(from oldItems: [SegmentedChecklistItem], into newItems: [SegmentedChecklistItem]) -> [SegmentedChecklistItem] {
            var usedOld = Set<Int>()
            var result = newItems
            // First pass: exact linkTarget or title match
            for (newIdx, item) in newItems.enumerated() {
                if let matchIdx = oldItems.indices.first(where: { idx in
                    !usedOld.contains(idx) && (
                        (item.linkTarget != nil && oldItems[idx].linkTarget == item.linkTarget)
                        || (item.linkTarget == nil && oldItems[idx].linkTarget == nil && oldItems[idx].title == item.title)
                    )
                }) {
                    usedOld.insert(matchIdx)
                    result[newIdx].id = oldItems[matchIdx].id
                }
            }
            // Second pass: positional fallback
            for newIdx in result.indices {
                if oldItems.contains(where: { $0.id == result[newIdx].id }) { continue }
                if let matchIdx = oldItems.indices.first(where: { !usedOld.contains($0) }) {
                    usedOld.insert(matchIdx)
                    result[newIdx].id = oldItems[matchIdx].id
                }
            }
            return result
        }
        func applyingID(from oldBlock: SegmentedBlock, to newBlock: SegmentedBlock) -> SegmentedBlock {
            switch (oldBlock, newBlock) {
            case (.prose(let id, _), .prose(_, let text)):
                return .prose(id: id, text: text)
            case (.checklist(let id, let oldItems), .checklist(_, let newItems)):
                return .checklist(id: id, items: reconcileChecklistItems(from: oldItems, into: newItems))
            case (.widget(let id, _, _), .widget(_, let block, let rawFence)):
                return .widget(id: id, block: block, rawFence: rawFence)
            case (.image(let id, _, _), .image(_, let alt, let target)):
                return .image(id: id, alt: alt, target: target)
            default:
                return newBlock
            }
        }

        var usedOld = Set<Int>()
        var matched = Array<Int?>(repeating: nil, count: newBlocks.count)

        // Pass 1: exact content matches
        for (newIdx, newBlock) in newBlocks.enumerated() {
            if let oldIdx = oldBlocks.indices.first(where: { !usedOld.contains($0) && sameContent(oldBlocks[$0], newBlock) }) {
                usedOld.insert(oldIdx)
                matched[newIdx] = oldIdx
            }
        }
        // Pass 2: positional match within same block kind
        for (newIdx, newBlock) in newBlocks.enumerated() where matched[newIdx] == nil {
            let targetKind = kind(of: newBlock)
            if let oldIdx = oldBlocks.indices.first(where: { !usedOld.contains($0) && kind(of: oldBlocks[$0]) == targetKind }) {
                usedOld.insert(oldIdx)
                matched[newIdx] = oldIdx
            }
        }

        return newBlocks.enumerated().map { newIdx, newBlock in
            if let oldIdx = matched[newIdx] {
                return applyingID(from: oldBlocks[oldIdx], to: newBlock)
            }
            return newBlock
        }
    }

    static func serialize(_ document: SegmentedDocument) -> String {
        var sections: [String] = []
        let trimmedTitle = document.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty || document.hasLeadingTitle {
            sections.append("# \(trimmedTitle)")
        }

        for block in document.blocks {
            switch block {
            case .prose(_, let text):
                let trimmed = text.trimmingCharacters(in: .newlines)
                if !trimmed.isEmpty {
                    sections.append(trimmed)
                }
            case .checklist(_, let items):
                if !items.isEmpty {
                    sections.append(items.map { $0.toMarkdownLine() }.joined(separator: "\n"))
                }
            case .widget(_, _, let rawFence):
                let trimmed = rawFence.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    sections.append(trimmed)
                }
            case .image(_, let alt, let target):
                sections.append("![\(alt)](\(target))")
            }
        }

        guard !sections.isEmpty else { return "" }
        return sections.joined(separator: "\n\n") + "\n"
    }

    static func parseChecklistLine(_ line: String) -> SegmentedChecklistItem? {
        let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" })
        let indentCount = leadingSpaces.reduce(0) { acc, ch in acc + (ch == "\t" ? 2 : 1) } / 2
        let trimmed = String(line.dropFirst(leadingSpaces.count))

        let isChecked: Bool
        let remainder: String
        if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("* [ ] ") || trimmed.hasPrefix("+ [ ] ") {
            isChecked = false
            remainder = String(trimmed.dropFirst(6))
        } else if trimmed == "- [ ]" || trimmed == "* [ ]" || trimmed == "+ [ ]" {
            isChecked = false
            remainder = ""
        } else if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ")
                    || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ")
                    || trimmed.hasPrefix("+ [x] ") || trimmed.hasPrefix("+ [X] ") {
            isChecked = true
            remainder = String(trimmed.dropFirst(6))
        } else if trimmed == "- [x]" || trimmed == "- [X]"
                    || trimmed == "* [x]" || trimmed == "* [X]"
                    || trimmed == "+ [x]" || trimmed == "+ [X]" {
            isChecked = true
            remainder = ""
        } else {
            return nil
        }

        if let wiki = parseExactWikilink(remainder) {
            return SegmentedChecklistItem(
                isChecked: isChecked,
                title: wiki.label ?? WorkspacePath.displayName(for: wiki.target),
                linkTarget: wiki.target,
                wikilinkAlias: wiki.label,
                usesWikilink: true,
                indentLevel: max(0, indentCount)
            )
        }

        if let mdLink = parseExactMarkdownLink(remainder) {
            return SegmentedChecklistItem(
                isChecked: isChecked,
                title: mdLink.title,
                linkTarget: mdLink.href,
                usesWikilink: false,
                indentLevel: max(0, indentCount)
            )
        }

        return SegmentedChecklistItem(
            isChecked: isChecked,
            title: remainder,
            linkTarget: nil,
            usesWikilink: true,
            indentLevel: max(0, indentCount)
        )
    }

    static func parseExactWikilink(_ text: String) -> (target: String, label: String?)? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[["), trimmed.hasSuffix("]]") else { return nil }
        let inner = String(trimmed.dropFirst(2).dropLast(2))
        guard !inner.isEmpty, !inner.contains("[[") else { return nil }
        if let bar = inner.firstIndex(of: "|") {
            let target = String(inner[..<bar]).trimmingCharacters(in: .whitespaces)
            let label = String(inner[inner.index(after: bar)...]).trimmingCharacters(in: .whitespaces)
            guard !target.isEmpty else { return nil }
            return (target, label.isEmpty ? nil : label)
        }
        return (inner.trimmingCharacters(in: .whitespaces), nil)
    }

    static func parseExactMarkdownLink(_ text: String) -> (title: String, href: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["),
              trimmed.hasSuffix(")"),
              let mid = trimmed.range(of: "](") else {
            return nil
        }
        let title = String(trimmed[trimmed.index(after: trimmed.startIndex)..<mid.lowerBound])
        let href = String(trimmed[mid.upperBound..<trimmed.index(before: trimmed.endIndex)])
        guard !title.isEmpty, !href.isEmpty, !title.contains("]") else { return nil }
        return (title, href)
    }

    private static func parseStandaloneImageLine(_ line: String) -> (alt: String, target: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let ns = trimmed as NSString
        guard let match = standaloneImageRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 3 else {
            return nil
        }
        let alt = ns.substring(with: match.range(at: 1))
        let target = ns.substring(with: match.range(at: 2))
        return (alt, target)
    }

    /// Updates or inserts the leading `# H1` title in a note's raw source (preserving YAML frontmatter).
    static func updatingLeadingTitle(in source: String, to newTitle: String) -> String {
        let doc = NoteDocument(source)
        let cleanTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = doc.body.components(separatedBy: "\n")
        var updatedLines = lines
        if let firstNonEmpty = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            let trimmed = lines[firstNonEmpty].trimmingCharacters(in: .whitespaces)
            if trimmed == "#" || trimmed.hasPrefix("# ") {
                updatedLines[firstNonEmpty] = "# \(cleanTitle)"
            } else {
                updatedLines.insert(contentsOf: ["# \(cleanTitle)", ""], at: firstNonEmpty)
            }
        } else {
            updatedLines = ["# \(cleanTitle)", ""]
        }
        return doc.replacingBody(with: updatedLines.joined(separator: "\n"))
    }

    /// Extracts the first prose note paragraph immediately below the `# H1` title (for the Reminders focus card's `Add Note` field).
    static func extractLeadNoteText(from source: String) -> String {
        let doc = NoteDocument(source)
        let parsed = parse(doc.body)
        guard case .prose(_, let text) = parsed.blocks.first else {
            return ""
        }
        let firstLine = text
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") }
        return firstLine ?? ""
    }

    /// Replaces or inserts the lead note text right below the `# H1` title (preserving frontmatter, checklists, and trailing prose).
    static func updatingLeadNoteText(in source: String, titleFallback: String, noteText: String) -> String {
        let doc = NoteDocument(source)
        var parsed = parse(doc.body)
        if parsed.title.isEmpty {
            parsed.title = titleFallback
            parsed.hasLeadingTitle = true
        }
        let trimmedNote = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .prose(let id, let existing) = parsed.blocks.first {
            var lines = existing.components(separatedBy: "\n")
            if let firstBodyLine = lines.firstIndex(where: {
                let t = $0.trimmingCharacters(in: .whitespaces)
                return !t.isEmpty && !t.hasPrefix("#")
            }) {
                if trimmedNote.isEmpty {
                    lines.remove(at: firstBodyLine)
                } else {
                    lines[firstBodyLine] = trimmedNote
                }
                let joined = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if joined.isEmpty {
                    parsed.blocks.removeFirst()
                } else {
                    parsed.blocks[0] = .prose(id: id, text: joined)
                }
            } else if !trimmedNote.isEmpty {
                parsed.blocks.insert(.prose(text: trimmedNote), at: 0)
            }
        } else if !trimmedNote.isEmpty {
            parsed.blocks.insert(.prose(text: trimmedNote), at: 0)
        }
        return doc.replacingBody(with: serialize(parsed))
    }
}

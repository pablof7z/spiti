import Combine
import Foundation

@MainActor
final class ExpansionStateStore: ObservableObject {
    static let storageKey = "household-notes-expanded-branches-v1"

    @Published private(set) var revision = 0
    private let defaults: UserDefaults
    private var entries: [String: [String]]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let stored = defaults.dictionary(forKey: Self.storageKey) as? [String: [String]] {
            self.entries = stored
        } else {
            self.entries = [:]
        }
    }

    func isExpanded(childPath: String, in parentPath: String) -> Bool {
        guard let parentKey = normalizedKey(parentPath),
              let childKey = normalizedKey(childPath) else { return false }
        return entries[parentKey]?.contains(childKey) == true
    }

    func expandedChildren(in parentPath: String) -> Set<String> {
        guard let parentKey = normalizedKey(parentPath),
              let list = entries[parentKey] else { return [] }
        return Set(list)
    }

    @discardableResult
    func toggleExpanded(childPath: String, in parentPath: String) -> Bool {
        let next = !isExpanded(childPath: childPath, in: parentPath)
        setExpanded(next, childPath: childPath, in: parentPath)
        return next
    }

    func setExpanded(_ expanded: Bool, childPath: String, in parentPath: String) {
        guard let parentKey = normalizedKey(parentPath),
              let childKey = normalizedKey(childPath) else { return }
        var list = entries[parentKey] ?? []
        if expanded {
            if !list.contains(childKey) {
                list.append(childKey)
                entries[parentKey] = list
                persist()
            }
        } else {
            if let idx = list.firstIndex(of: childKey) {
                list.remove(at: idx)
                if list.isEmpty {
                    entries.removeValue(forKey: parentKey)
                } else {
                    entries[parentKey] = list
                }
                persist()
            }
        }
    }

    private func normalizedKey(_ rawPath: String) -> String? {
        WorkspacePath.normalize(rawPath)?.lowercased()
    }

    private func persist() {
        defaults.set(entries, forKey: Self.storageKey)
        revision += 1
    }
}

struct OutlineNode: Equatable, Hashable, Identifiable {
    let id: String
    let ownerPath: String
    let blockIndex: Int
    let block: MarkdownBlock
    let visualDepth: Int
    let resolvedLinkPath: String?
    let isExpanded: Bool
    let isCycle: Bool
    let isVirtualEmptyChild: Bool
    let isPlaceholderTitle: Bool

    static func == (lhs: OutlineNode, rhs: OutlineNode) -> Bool {
        lhs.id == rhs.id
            && lhs.ownerPath == rhs.ownerPath
            && lhs.blockIndex == rhs.blockIndex
            && lhs.block == rhs.block
            && lhs.visualDepth == rhs.visualDepth
            && lhs.resolvedLinkPath == rhs.resolvedLinkPath
            && lhs.isExpanded == rhs.isExpanded
            && lhs.isCycle == rhs.isCycle
            && lhs.isVirtualEmptyChild == rhs.isVirtualEmptyChild
            && lhs.isPlaceholderTitle == rhs.isPlaceholderTitle
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

enum OutlineProjection {
    static func build(
        rootPath: String,
        bodyForPath: (String) -> String,
        isExpanded: (_ childPath: String, _ parentPath: String) -> Bool
    ) -> [OutlineNode] {
        let normalizedRoot = WorkspacePath.normalize(rootPath) ?? rootPath
        var result: [OutlineNode] = []
        let ancestors: Set<String> = [normalizedRoot.lowercased()]
        projectFile(
            path: normalizedRoot,
            branchKey: "root",
            baseDepth: 0,
            parentLabel: nil,
            isRoot: true,
            ancestors: ancestors,
            bodyForPath: bodyForPath,
            isExpanded: isExpanded,
            into: &result
        )
        return result
    }

    static func visibleOwnerPaths(in nodes: [OutlineNode]) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for node in nodes {
            let key = node.ownerPath.lowercased()
            if seen.insert(key).inserted {
                ordered.append(node.ownerPath)
            }
        }
        return ordered
    }

    private static func projectFile(
        path: String,
        branchKey: String,
        baseDepth: Int,
        parentLabel: String?,
        isRoot: Bool,
        ancestors: Set<String>,
        bodyForPath: (String) -> String,
        isExpanded: (_ childPath: String, _ parentPath: String) -> Bool,
        into result: inout [OutlineNode]
    ) {
        let body = bodyForPath(path)
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)

        if !isRoot && trimmed.isEmpty {
            let placeholder = MarkdownBlock(
                id: "virtual-0",
                kind: .bullet(indentLevel: 0, marker: "-"),
                rawRange: NSRange(location: 0, length: 0),
                lineRange: NSRange(location: 0, length: 0),
                prefixRange: NSRange(location: 0, length: 0),
                contentRange: NSRange(location: 0, length: 0),
                rawText: "",
                displayText: "",
                linkTarget: nil,
                isExternalLink: false
            )
            result.append(OutlineNode(
                id: "\(branchKey)|\(path)#virtual-0",
                ownerPath: path,
                blockIndex: 0,
                block: placeholder,
                visualDepth: baseDepth,
                resolvedLinkPath: nil,
                isExpanded: false,
                isCycle: false,
                isVirtualEmptyChild: true,
                isPlaceholderTitle: false
            ))
            return
        }

        let blocks = MarkdownBlocks.parse(body)
        var skippedMatchingHeading = false
        var emittedChildContent = false

        for (index, block) in blocks.enumerated() {
            if !isRoot && !skippedMatchingHeading {
                let isLeadingEmpty = block.kind == .paragraph && block.rawText.trimmingCharacters(in: .whitespaces).isEmpty
                if isLeadingEmpty { continue }
                skippedMatchingHeading = true
                if case .heading = block.kind,
                   let parentLabel,
                   block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(parentLabel.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame {
                    continue
                }
            }

            // Skip synthetic trailing empty paragraph inside expanded child projections so trees stay tight.
            if !isRoot
                && index == blocks.count - 1
                && block.kind == .paragraph
                && block.rawText.isEmpty
                && body.hasSuffix("\n") {
                continue
            }

            let resolvedLink: String?
            if block.isListItem, let target = block.linkTarget, !block.isExternalLink {
                resolvedLink = WorkspacePath.resolveLink(target, from: path)
            } else {
                resolvedLink = nil
            }

            let isCycle = resolvedLink.map { ancestors.contains($0.lowercased()) } ?? false
            let expanded = resolvedLink.map { !isCycle && isExpanded($0, path) } ?? false
            let depth = baseDepth + block.indentLevel
            let nodeID = "\(branchKey)|\(path)#\(index)"

            result.append(OutlineNode(
                id: nodeID,
                ownerPath: path,
                blockIndex: index,
                block: block,
                visualDepth: depth,
                resolvedLinkPath: resolvedLink,
                isExpanded: expanded,
                isCycle: isCycle,
                isVirtualEmptyChild: false,
                isPlaceholderTitle: isRoot && body.isEmpty && index == 0
            ))
            emittedChildContent = true

            if expanded, let childPath = resolvedLink {
                var childAncestors = ancestors
                childAncestors.insert(childPath.lowercased())
                projectFile(
                    path: childPath,
                    branchKey: "\(branchKey)/\(index)->\(childPath)",
                    baseDepth: depth + 1,
                    parentLabel: block.displayText,
                    isRoot: false,
                    ancestors: childAncestors,
                    bodyForPath: bodyForPath,
                    isExpanded: isExpanded,
                    into: &result
                )
            }
        }

        // If a child file only contained its matching heading (e.g., `# grandchild`), still offer an editable inline bullet.
        if !isRoot && !emittedChildContent {
            let placeholder = MarkdownBlock(
                id: "virtual-after-heading",
                kind: .bullet(indentLevel: 0, marker: "-"),
                rawRange: NSRange(location: (body as NSString).length, length: 0),
                lineRange: NSRange(location: (body as NSString).length, length: 0),
                prefixRange: NSRange(location: (body as NSString).length, length: 0),
                contentRange: NSRange(location: (body as NSString).length, length: 0),
                rawText: "",
                displayText: "",
                linkTarget: nil,
                isExternalLink: false
            )
            result.append(OutlineNode(
                id: "\(branchKey)|\(path)#virtual-tail",
                ownerPath: path,
                blockIndex: blocks.count,
                block: placeholder,
                visualDepth: baseDepth,
                resolvedLinkPath: nil,
                isExpanded: false,
                isCycle: false,
                isVirtualEmptyChild: true,
                isPlaceholderTitle: false
            ))
        }
    }
}

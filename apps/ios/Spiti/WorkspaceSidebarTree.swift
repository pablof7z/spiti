import Foundation
import SpitiPluginKit

enum WorkspaceHierarchyTarget: Hashable {
    case note(path: String)
    case contactsRoot
}

struct WorkspaceHierarchyItem: Identifiable, Hashable {
    let target: WorkspaceHierarchyTarget
    let title: String
    let systemImage: String
    let icon: String?
    let isCurrent: Bool

    var id: WorkspaceHierarchyTarget { target }
}

struct WorkspaceNavigationHierarchy: Equatable {
    let parents: [WorkspaceHierarchyItem]
    let siblings: [WorkspaceHierarchyItem]

    var showsSiblings: Bool {
        siblings.contains(where: { !$0.isCurrent })
    }

    var isEmpty: Bool {
        parents.isEmpty && !showsSiblings
    }
}

enum WorkspaceSidebarIconKind: Hashable {
    case folder
    case checklist
    case photo
    case contentSymbol(String)
    case document

    var systemImage: String {
        switch self {
        case .folder: return "folder"
        case .checklist: return "checkmark.circle"
        case .photo: return "photo"
        case .contentSymbol(let name): return name
        case .document: return NoteDocument.DocumentKind.note.defaultSystemIcon
        }
    }
}

struct WorkspaceSidebarNode: Identifiable, Hashable {
    let id: String
    let title: String
    let notePath: String
    let logicalPath: String
    let childDirectory: String
    let isDirectory: Bool
    let iconKind: WorkspaceSidebarIconKind
    let icon: String?
    let isInsideChecklist: Bool
    let isHidden: Bool
    let isArchived: Bool
    let createdAt: Date?
    let updatedAt: Date?
    let children: [WorkspaceSidebarNode]?

    init(
        id: String,
        title: String,
        notePath: String,
        logicalPath: String,
        childDirectory: String,
        isDirectory: Bool,
        iconKind: WorkspaceSidebarIconKind,
        icon: String?,
        isInsideChecklist: Bool = false,
        isHidden: Bool = false,
        isArchived: Bool = false,
        createdAt: Date? = nil,
        updatedAt: Date? = nil,
        children: [WorkspaceSidebarNode]?
    ) {
        self.id = id
        self.title = title
        self.notePath = notePath
        self.logicalPath = logicalPath
        self.childDirectory = childDirectory
        self.isDirectory = isDirectory
        self.iconKind = iconKind
        self.icon = icon
        self.isInsideChecklist = isInsideChecklist
        self.isHidden = isHidden
        self.isArchived = isArchived
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.children = children
    }

    private static let pluginMountIDPrefix = "plugin-mount:"
    private static let pluginNodeIDPrefix = "plugin-node:"

    static func pluginMountID(for logicalPath: String) -> String {
        "\(pluginMountIDPrefix)\(logicalPath)"
    }

    static func pluginNodeID(for logicalPath: String) -> String {
        "\(pluginNodeIDPrefix)\(logicalPath)"
    }

    static func pluginVirtualPath(forNodeID nodeID: String) -> String? {
        if nodeID.hasPrefix(pluginMountIDPrefix) {
            return String(nodeID.dropFirst(pluginMountIDPrefix.count))
        }
        if nodeID.hasPrefix(pluginNodeIDPrefix) {
            return String(nodeID.dropFirst(pluginNodeIDPrefix.count))
        }
        return nil
    }

    var systemImage: String {
        iconKind.systemImage
    }

    /// Sidebar tree system icon when no explicit page `icon` is set.
    /// Items inside a checklist omit default icons so checklist children stay uncluttered.
    var sidebarSystemImage: String? {
        isInsideChecklist ? nil : iconKind.systemImage
    }
}

enum SidebarUnseenKind: Hashable {
    case none
    case direct
    case descendant
}

enum WorkspaceSidebarTree {
    static func unseenKindByNodeID(
        in nodes: [WorkspaceSidebarNode],
        unseenPaths: Set<String>,
        expandedNodeIDs: Set<String>,
        archivedPaths: Set<String> = []
    ) -> [String: SidebarUnseenKind] {
        guard !unseenPaths.isEmpty else { return [:] }
        let archivedLower = Set(archivedPaths.map { $0.lowercased() })
        let unseenLower = Set(unseenPaths.map { $0.lowercased() }).subtracting(archivedLower)
        guard !unseenLower.isEmpty else { return [:] }
        var result: [String: SidebarUnseenKind] = [:]

        @discardableResult
        func visit(_ node: WorkspaceSidebarNode) -> Bool {
            let lowerNotePath = node.notePath.lowercased()
            let isDirect = unseenLower.contains(lowerNotePath)

            var hasVisibleChildUnseen = false
            if let children = node.children {
                for child in children {
                    if visit(child) {
                        hasVisibleChildUnseen = true
                    }
                }
            }

            let prefix = node.childDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            let hasDirectHiddenChildUnseen: Bool
            if !prefix.isEmpty {
                let dirPrefix = "\(prefix)/"
                let visibleChildren = node.children ?? []
                hasDirectHiddenChildUnseen = unseenLower.contains { path in
                    guard path != lowerNotePath, path.hasPrefix(dirPrefix) else { return false }
                    return !visibleChildren.contains { child in
                        let childNote = child.notePath.lowercased()
                        if path == childNote { return true }
                        let childDir = child.childDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
                        return !childDir.isEmpty && path.hasPrefix("\(childDir)/")
                    }
                }
            } else {
                hasDirectHiddenChildUnseen = false
            }

            let hasAnyDescendantUnseen = hasVisibleChildUnseen || hasDirectHiddenChildUnseen

            if isDirect {
                result[node.id] = .direct
            } else if hasDirectHiddenChildUnseen || (hasAnyDescendantUnseen && !expandedNodeIDs.contains(node.id)) {
                result[node.id] = .descendant
            }
            return isDirect || hasAnyDescendantUnseen
        }

        for node in nodes {
            visit(node)
        }
        return result
    }

    static func unseenSubtreePaths(
        for node: WorkspaceSidebarNode,
        in unseenPaths: Set<String>
    ) -> [String] {
        guard !unseenPaths.isEmpty else { return [] }
        let lowerNotePath = node.notePath.lowercased()
        let prefix = node.childDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let dirPrefix = prefix.isEmpty ? nil : "\(prefix)/"
        return unseenPaths.filter { raw in
            let lower = raw.lowercased()
            if lower == lowerNotePath { return true }
            if let dirPrefix, lower.hasPrefix(dirPrefix) { return true }
            return false
        }.sorted()
    }
    private final class FolderBucket {
        let segment: String
        let fullDirPath: String
        var readmeEntry: WorkspaceEntrySummary?
        var leafFiles: [WorkspaceEntrySummary] = []
        var subfolders: [String: FolderBucket] = [:]

        init(segment: String, fullDirPath: String) {
            self.segment = segment
            self.fullDirPath = fullDirPath
        }
    }

    struct SidebarSignature: Equatable {
        let title: String
        let icon: String?
        let documentKind: NoteDocument.DocumentKind
        let isDirectlyArchived: Bool
        let leafIconKind: WorkspaceSidebarIconKind
        let containerIconKind: WorkspaceSidebarIconKind
        let directoryLeafIconKind: WorkspaceSidebarIconKind
        let directoryContainerIconKind: WorkspaceSidebarIconKind
        let internalLinkTargets: Set<String>
        let checklistLinkedTargets: Set<String>
        let hasChecklistItems: Bool

        func iconKind(isDirectory: Bool, hasChildren: Bool) -> WorkspaceSidebarIconKind {
            switch (isDirectory, hasChildren) {
            case (false, false): leafIconKind
            case (false, true): containerIconKind
            case (true, false): directoryLeafIconKind
            case (true, true): directoryContainerIconKind
            }
        }

        func changesTopology(from previous: Self?) -> Bool {
            guard let previous else { return true }
            return previous.isDirectlyArchived != isDirectlyArchived
                || previous.documentKind != documentKind
        }
    }

    /// Captures every property of a single note that can change `WorkspaceSidebarTree.build`.
    /// When `oldText` and `newText` produce an equal signature and the file set did not change,
    /// the cached sidebar tree remains valid without re-indexing or re-walking the vault.
    static func sidebarSignature(
        forPath path: String,
        markdown: String?,
        pathCatalog: LogicalPathCatalog = .empty
    ) -> SidebarSignature {
        guard let markdown else {
            return SidebarSignature(
                title: WorkspacePath.displayName(for: path),
                icon: nil,
                documentKind: .note,
                isDirectlyArchived: false,
                leafIconKind: .document,
                containerIconKind: .folder,
                directoryLeafIconKind: .folder,
                directoryContainerIconKind: .folder,
                internalLinkTargets: [],
                checklistLinkedTargets: [],
                hasChecklistItems: false
            )
        }
        let doc = NoteDocument(markdown)
        let title = NoteSummary.explicitTitle(from: doc.body) ?? WorkspacePath.displayName(for: path)
        let companionDir = pathCatalog.companionDirectory(forStorage: path)
        let blocks = MarkdownBlocks.parse(doc.body)
        let links = checklistLinkedTargetPaths(
            from: blocks,
            sourcePath: path,
            companionDirectory: companionDir,
            pathCatalog: pathCatalog
        )
        let hasChecklist = blocks.contains(where: \.isChecklist)
        let metrics = iconMetrics(forPath: path, blocks: blocks, contactPaths: [], pathCatalog: pathCatalog)
        return SidebarSignature(
            title: title,
            icon: doc.icon,
            documentKind: doc.documentKind,
            isDirectlyArchived: doc.isArchived && !WorkspacePath.isRoot(path),
            leafIconKind: resolveIconKind(kind: doc.documentKind, metrics: metrics, isDirectory: false, hasChildren: false),
            containerIconKind: resolveIconKind(kind: doc.documentKind, metrics: metrics, isDirectory: false, hasChildren: true),
            directoryLeafIconKind: resolveIconKind(kind: doc.documentKind, metrics: metrics, isDirectory: true, hasChildren: false),
            directoryContainerIconKind: resolveIconKind(kind: doc.documentKind, metrics: metrics, isDirectory: true, hasChildren: true),
            internalLinkTargets: metrics.internalLinkTargets,
            checklistLinkedTargets: links,
            hasChecklistItems: hasChecklist
        )
    }

    static func build(
        from entries: [WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog? = nil,
        textForPath: ((String) -> String)? = nil,
        signatureForPath: ((String) -> SidebarSignature?)? = nil,
        includeHidden: Bool = false,
        isHiddenDirectory: ((String) -> Bool)? = nil,
        sortForDirectory: ((String) -> SortSpec)? = nil,
        sortContext: ItemSortContext = .empty
    ) -> [WorkspaceSidebarNode] {
        let catalog = pathCatalog ?? LogicalPathCatalog(storagePaths: entries.map(\.path))
        let entryByLowerPath = Dictionary(entries.map { ($0.path.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let root = FolderBucket(segment: "", fullDirPath: "")
        var contactPaths: Set<String> = []
        for entry in entries where !entry.isArchived {
            if !includeHidden && entry.isHidden { continue }
            if entry.isContact {
                contactPaths.insert(entry.path.lowercased())
                continue
            }
            if catalog.isRoot(storagePath: entry.path) { continue }

            let parts = entry.path.split(separator: "/").map(String.init)
            guard !parts.isEmpty else { continue }

            var current = root
            if parts.count > 1 {
                for segment in parts.dropLast() {
                    let key = segment.lowercased()
                    if let existing = current.subfolders[key] {
                        current = existing
                    } else {
                        let nextPath = current.fullDirPath.isEmpty ? segment : "\(current.fullDirPath)/\(segment)"
                        let bucket = FolderBucket(segment: segment, fullDirPath: nextPath)
                        current.subfolders[key] = bucket
                        current = bucket
                    }
                }
            }

            if catalog.isFolderReadme(forStorage: entry.path) {
                current.readmeEntry = entry
            } else {
                current.leafFiles.append(entry)
            }
        }

        let rootChecklistLinks = signatureForPath?(WorkspacePath.rootStoragePath)?.checklistLinkedTargets
            ?? checklistLinkedTargetPaths(
                in: textForPath?(WorkspacePath.rootStoragePath),
                from: WorkspacePath.rootStoragePath,
                companionDirectory: "",
                pathCatalog: catalog
            )
        return buildNodes(
            in: root,
            pathCatalog: catalog,
            textForPath: textForPath,
            signatureForPath: signatureForPath,
            contactPaths: contactPaths,
            parentChecklistLinks: rootChecklistLinks,
            isHiddenDirectory: isHiddenDirectory,
            sortForDirectory: sortForDirectory,
            entryByLowerPath: entryByLowerPath,
            sortContext: sortContext
        )
    }

    /// Inserts materialized plugin mount points and any lazily loaded virtual children into the
    /// sidebar tree purely in memory (zero I/O).
    static func insertingPluginMounts(
        _ mounts: [PluginMountPoint],
        virtualChildrenByPath: [String: [PluginVirtualNode]] = [:],
        includeHidden: Bool = true,
        isHiddenPath: ((String) -> Bool)? = nil,
        into nodes: [WorkspaceSidebarNode]
    ) -> [WorkspaceSidebarNode] {
        guard !mounts.isEmpty else { return nodes }
        var result = nodes
        for mount in mounts {
            let mountHidden = isHiddenPath?(mount.logicalPath) ?? false
            if mountHidden && !includeHidden { continue }
            let children = buildVirtualSidebarNodes(
                forParentLogicalPath: mount.logicalPath,
                virtualChildrenByPath: virtualChildrenByPath,
                includeHidden: includeHidden,
                isHiddenPath: isHiddenPath
            )
            let mountNode = WorkspaceSidebarNode(
                id: WorkspaceSidebarNode.pluginMountID(for: mount.logicalPath),
                title: mount.title,
                notePath: mount.logicalPath,
                logicalPath: mount.logicalPath,
                childDirectory: mount.logicalPath,
                isDirectory: mount.available,
                iconKind: .document,
                icon: "🔌",
                isInsideChecklist: false,
                isHidden: mountHidden,
                children: mount.available ? (children ?? []) : nil
            )
            if !insertMount(mountNode, underParentLogicalPath: mount.parentLogicalPath, in: &result) {
                result.append(mountNode)
            }
        }
        return result
    }

    private static func buildVirtualSidebarNodes(
        forParentLogicalPath logicalPath: String,
        virtualChildrenByPath: [String: [PluginVirtualNode]],
        includeHidden: Bool,
        isHiddenPath: ((String) -> Bool)?
    ) -> [WorkspaceSidebarNode]? {
        guard let children = virtualChildrenByPath[logicalPath] else { return nil }
        return children.compactMap { child in
            let childHidden = isHiddenPath?(child.logicalPath) ?? false
            if childHidden && !includeHidden { return nil }
            let nested = child.isContainer
                ? (buildVirtualSidebarNodes(
                    forParentLogicalPath: child.logicalPath,
                    virtualChildrenByPath: virtualChildrenByPath,
                    includeHidden: includeHidden,
                    isHiddenPath: isHiddenPath
                ) ?? [])
                : nil
            return WorkspaceSidebarNode(
                id: WorkspaceSidebarNode.pluginNodeID(for: child.logicalPath),
                title: child.title,
                notePath: child.logicalPath,
                logicalPath: child.logicalPath,
                childDirectory: child.isContainer ? child.logicalPath : "",
                isDirectory: child.isContainer,
                iconKind: .document,
                icon: nil,
                isInsideChecklist: false,
                isHidden: childHidden,
                children: nested
            )
        }
    }

    private static func insertMount(
        _ mountNode: WorkspaceSidebarNode,
        underParentLogicalPath parentLogical: String,
        in nodes: inout [WorkspaceSidebarNode]
    ) -> Bool {
        guard parentLogical != "/" else { return false }
        for idx in nodes.indices {
            let cur = nodes[idx]
            if cur.logicalPath == parentLogical {
                var children = cur.children ?? []
                if !children.contains(where: { $0.logicalPath == mountNode.logicalPath }) {
                    children.append(mountNode)
                    nodes[idx] = WorkspaceSidebarNode(
                        id: cur.id,
                        title: cur.title,
                        notePath: cur.notePath,
                        logicalPath: cur.logicalPath,
                        childDirectory: cur.childDirectory,
                        isDirectory: cur.isDirectory,
                        iconKind: cur.iconKind,
                        icon: cur.icon,
                        isInsideChecklist: cur.isInsideChecklist,
                        isHidden: cur.isHidden,
                        children: children
                    )
                }
                return true
            }
            if var children = cur.children,
               insertMount(mountNode, underParentLogicalPath: parentLogical, in: &children) {
                nodes[idx] = WorkspaceSidebarNode(
                    id: cur.id,
                    title: cur.title,
                    notePath: cur.notePath,
                    logicalPath: cur.logicalPath,
                    childDirectory: cur.childDirectory,
                    isDirectory: cur.isDirectory,
                    iconKind: cur.iconKind,
                    icon: cur.icon,
                    isInsideChecklist: cur.isInsideChecklist,
                    isHidden: cur.isHidden,
                    children: children
                )
                return true
            }
        }
        return false
    }

    static func canMove(node: WorkspaceSidebarNode, toDirectory rawDestination: String) -> Bool {
        if WorkspacePath.isRoot(node.notePath) {
            return false
        }
        let destination = rawDestination.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let currentParent: String
        if node.isDirectory {
            currentParent = WorkspacePath.parentDirectory(of: node.childDirectory)
        } else {
            currentParent = WorkspacePath.parentDirectory(of: node.notePath)
        }
        if destination.caseInsensitiveCompare(currentParent) == .orderedSame {
            return false
        }
        let ownSubtree = node.childDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !ownSubtree.isEmpty {
            if destination.caseInsensitiveCompare(ownSubtree) == .orderedSame
                || destination.lowercased().hasPrefix("\(ownSubtree.lowercased())/") {
                return false
            }
        }
        return true
    }

    private static let inlineMarkdownLinkRegex = try! NSRegularExpression(
        pattern: #"\[([^\[\]\r\n]+)\]\(([^)\r\n]+)\)"#
    )
    private static let inlineBareFileLinkRegex = try! NSRegularExpression(
        pattern: #"(?<!\])\[([^\[\]\r\n]+\.md)\](?!\()"#,
        options: .caseInsensitive
    )
    private static let inlineImageRegex = try! NSRegularExpression(
        pattern: #"!\[[^\[\]\r\n]*\]\((?:<[^>\r\n]+>|[^)\r\n]+)\)"#
    )

    private struct IconMetrics {
        let meaningfulCount: Int
        let checklistCount: Int
        let internalLinkCount: Int
        let internalLinkTargets: Set<String>
        let imageCount: Int
    }

    static func classifyIcon(
        forPath path: String,
        markdown: String?,
        isDirectory: Bool,
        hasChildren: Bool,
        contactPaths: Set<String> = [],
        pathCatalog: LogicalPathCatalog = .empty
    ) -> WorkspaceSidebarIconKind {
        guard let markdown else {
            return isDirectory ? .folder : .document
        }
        let document = NoteDocument(markdown)
        let blocks = MarkdownBlocks.parse(document.body)
        let metrics = iconMetrics(forPath: path, blocks: blocks, contactPaths: contactPaths, pathCatalog: pathCatalog)
        return resolveIconKind(kind: document.documentKind, metrics: metrics, isDirectory: isDirectory, hasChildren: hasChildren)
    }

    private static func iconMetrics(
        forPath path: String,
        blocks: [MarkdownBlock],
        contactPaths: Set<String>,
        pathCatalog: LogicalPathCatalog
    ) -> IconMetrics {
        var meaningfulCount = 0
        var checklistCount = 0
        var internalLinkCount = 0
        var internalLinkTargets: Set<String> = []
        var imageCount = 0

        for block in blocks {
            if case .heading = block.kind { continue }
            let trimmed = block.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if isTagOnlyLine(trimmed) { continue }

            meaningfulCount += 1
            if block.isChecklist {
                checklistCount += 1
            } else if let targets = internalNoteLinkBlockTargets(block, sourcePath: path, contactPaths: contactPaths, pathCatalog: pathCatalog) {
                internalLinkCount += 1
                internalLinkTargets.formUnion(targets)
            } else if isImageOnlyLine(trimmed) {
                imageCount += 1
            }
        }

        return IconMetrics(
            meaningfulCount: meaningfulCount,
            checklistCount: checklistCount,
            internalLinkCount: internalLinkCount,
            internalLinkTargets: internalLinkTargets,
            imageCount: imageCount
        )
    }

    private static func resolveIconKind(
        kind: NoteDocument.DocumentKind,
        metrics: IconMetrics,
        isDirectory: Bool,
        hasChildren: Bool
    ) -> WorkspaceSidebarIconKind {
        if let symbol = kind.contentSystemIcon { return .contentSymbol(symbol) }
        if metrics.meaningfulCount == 0 {
            return (isDirectory || hasChildren) ? .folder : .document
        }
        if metrics.internalLinkCount > 0 && metrics.internalLinkCount * 2 >= metrics.meaningfulCount
            && (isDirectory || hasChildren || metrics.internalLinkCount >= 2) {
            return .folder
        }
        if metrics.checklistCount > 0 && metrics.checklistCount * 2 >= metrics.meaningfulCount {
            return .checklist
        }
        if metrics.imageCount > 0 && metrics.imageCount * 2 >= metrics.meaningfulCount {
            return .photo
        }
        if isDirectory {
            return .folder
        }
        return .document
    }

    private static func isTagOnlyLine(_ trimmed: String) -> Bool {
        let tokens = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return false }
        var hasTag = false
        for token in tokens {
            if token.hasPrefix("#") && token.count > 1 {
                hasTag = true
            } else if token == "·" || token == "•" || token == "," || token == "|" {
                continue
            } else {
                return false
            }
        }
        return hasTag
    }

    private static func internalNoteLinkBlockTargets(
        _ block: MarkdownBlock,
        sourcePath: String,
        contactPaths: Set<String>,
        pathCatalog: LogicalPathCatalog
    ) -> [String]? {
        if let target = block.linkTarget, !block.isExternalLink,
           let resolved = pathCatalog.resolveNoteLink(target, from: sourcePath) {
            let lower = resolved.lowercased()
            if !contactPaths.contains(lower) {
                return [lower]
            }
        }
        let trimmed = block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("![") else { return nil }
        let ns = trimmed as NSString
        let full = NSRange(location: 0, length: ns.length)

        var linkRanges: [NSRange] = []
        var targets: [String] = []
        for match in inlineMarkdownLinkRegex.matches(in: trimmed, range: full) {
            let target = ns.substring(with: match.range(at: 2))
            if !WorkspacePath.isExternalURL(target),
               let resolved = pathCatalog.resolveNoteLink(target, from: sourcePath) {
                let lower = resolved.lowercased()
                if !contactPaths.contains(lower) {
                    linkRanges.append(match.range)
                    targets.append(lower)
                }
            }
        }
        for match in inlineBareFileLinkRegex.matches(in: trimmed, range: full) {
            let target = ns.substring(with: match.range(at: 1))
            if let resolved = pathCatalog.resolveNoteLink(target, from: sourcePath) {
                let lower = resolved.lowercased()
                if !contactPaths.contains(lower) {
                    linkRanges.append(match.range)
                    targets.append(lower)
                }
            }
        }
        guard !linkRanges.isEmpty else { return nil }

        let stripped = NSMutableString(string: trimmed)
        for range in linkRanges.sorted(by: { $0.location > $1.location }) {
            stripped.replaceCharacters(in: range, with: "")
        }
        let remainder = (stripped as String).trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·•,|/-"))
        )
        return remainder.isEmpty ? targets : nil
    }

    private static func isImageOnlyLine(_ trimmed: String) -> Bool {
        let ns = trimmed as NSString
        let full = NSRange(location: 0, length: ns.length)
        let matches = inlineImageRegex.matches(in: trimmed, range: full)
        guard !matches.isEmpty else { return false }
        let stripped = NSMutableString(string: trimmed)
        for match in matches.reversed() {
            stripped.replaceCharacters(in: match.range, with: "")
        }
        return (stripped as String).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func ancestorIDs(forNotePath targetPath: String, in nodes: [WorkspaceSidebarNode]) -> Set<String> {
        var result: Set<String> = []
        _ = collectAncestors(targetPath: targetPath, in: nodes, into: &result)
        return result
    }

    /// Returns all ancestor node IDs needed to reveal every node whose `logicalPath`
    /// is in `selectedPaths` (case-insensitive, leading-slash tolerant).
    static func ancestorIDs(forFilterPaths selectedPaths: Set<String>, in nodes: [WorkspaceSidebarNode]) -> Set<String> {
        let normalizedSelected = Set(selectedPaths.map { QuickOpenPathFormatting.normalizedFilterPath($0) })
        guard !normalizedSelected.isEmpty else { return [] }
        var result: Set<String> = []

        @discardableResult
        func visit(_ list: [WorkspaceSidebarNode]) -> Bool {
            var foundAny = false
            for node in list {
                let selfMatches = normalizedSelected.contains(QuickOpenPathFormatting.normalizedFilterPath(node.logicalPath))
                let childMatches = node.children.map { visit($0) } ?? false
                if childMatches {
                    result.insert(node.id)
                }
                if selfMatches || childMatches {
                    foundAny = true
                }
            }
            return foundAny
        }

        _ = visit(nodes)
        return result
    }

    /// Filters a sidebar tree to nodes matching `query` (by title or path) plus their ancestors,
    /// returning the pruned tree and the set of ancestor node IDs to auto-expand.
    static func filtered(
        _ nodes: [WorkspaceSidebarNode],
        matching query: String
    ) -> (nodes: [WorkspaceSidebarNode], expandedIDs: Set<String>) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nodes, []) }
        let normalizedQuery = QuickOpenPathFormatting.normalizedMatchPath(trimmed)
        let effectiveQuery = normalizedQuery.isEmpty ? trimmed : normalizedQuery
        let foldedQuery = effectiveQuery.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let typoQuery = TypoQuery(trimmed)
        var expanded: Set<String> = []

        func prune(_ list: [WorkspaceSidebarNode]) -> [WorkspaceSidebarNode] {
            var out: [WorkspaceSidebarNode] = []
            for node in list {
                let normalizedPath = QuickOpenPathFormatting.normalizedMatchPath(node.logicalPath)
                let foldedTitle = node.title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                let foldedPath = normalizedPath.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                let directMatch = QuickOpenFuzzyMatcher.match(query: foldedQuery, candidate: foldedTitle) != nil
                    || QuickOpenFuzzyMatcher.match(query: foldedQuery, candidate: foldedPath) != nil
                    || typoQuery?.matches(node.title) == true
                    || typoQuery?.matches(normalizedPath) == true
                let prunedChildren = node.children.map { prune($0) } ?? []
                if directMatch {
                    // Keep matching node and its filtered children (or full children if user matched the parent)
                    let keptChildren = prunedChildren.isEmpty ? node.children : prunedChildren
                    if !prunedChildren.isEmpty {
                        expanded.insert(node.id)
                    }
                    out.append(
                        WorkspaceSidebarNode(
                            id: node.id,
                            title: node.title,
                            notePath: node.notePath,
                            logicalPath: node.logicalPath,
                            childDirectory: node.childDirectory,
                            isDirectory: node.isDirectory,
                            iconKind: node.iconKind,
                            icon: node.icon,
                            isInsideChecklist: node.isInsideChecklist,
                            isHidden: node.isHidden,
                            children: keptChildren
                        )
                    )
                } else if !prunedChildren.isEmpty {
                    expanded.insert(node.id)
                    out.append(
                        WorkspaceSidebarNode(
                            id: node.id,
                            title: node.title,
                            notePath: node.notePath,
                            logicalPath: node.logicalPath,
                            childDirectory: node.childDirectory,
                            isDirectory: node.isDirectory,
                            iconKind: node.iconKind,
                            icon: node.icon,
                            isInsideChecklist: node.isInsideChecklist,
                            isHidden: node.isHidden,
                            children: prunedChildren
                        )
                    )
                }
            }
            return out
        }

        return (prune(nodes), expanded)
    }

    struct HoistBreadcrumbItem: Equatable, Hashable {
        let title: String
        /// `nil` represents the workspace root (`Home` / `/`).
        let notePath: String?
        let logicalPath: String
    }

    struct HoistContext: Equatable {
        let rootNode: WorkspaceSidebarNode
        /// Full ancestor trail from `[Home, ..., rootNode]`.
        let breadcrumbs: [HoistBreadcrumbItem]
        let children: [WorkspaceSidebarNode]
        let childDirectory: String
    }

    /// Returns the ancestor-to-target node chain `[topLevel, ..., targetNode]` for `targetPath`,
    /// or `nil` if `targetPath` is not present in `nodes`.
    static func nodeChain(
        forNotePath targetPath: String,
        in nodes: [WorkspaceSidebarNode]
    ) -> [WorkspaceSidebarNode]? {
        for node in nodes {
            if node.notePath.caseInsensitiveCompare(targetPath) == .orderedSame {
                return [node]
            }
            if let children = node.children,
               let tail = nodeChain(forNotePath: targetPath, in: children) {
                return [node] + tail
            }
        }
        return nil
    }

    /// Resolves the deepest pinned container (longest-prefix match) along the ancestor chain
    /// of `targetPath` (including `targetPath` itself). Leaf pins, pinned Views without children,
    /// and the workspace root are excluded so hoisting never empties the sidebar tree.
    static func longestPrefixPinnedContainer(
        forNotePath targetPath: String,
        in tree: [WorkspaceSidebarNode],
        pinnedPathsLower: Set<String>
    ) -> WorkspaceSidebarNode? {
        guard !targetPath.isEmpty,
              !WorkspacePath.isRoot(targetPath),
              !pinnedPathsLower.isEmpty,
              let chain = nodeChain(forNotePath: targetPath, in: tree) else {
            return nil
        }
        for node in chain.reversed() {
            if !WorkspacePath.isRoot(node.notePath),
               pinnedPathsLower.contains(node.notePath.lowercased()),
               !(node.children?.isEmpty ?? true) {
                return node
            }
        }
        return nil
    }

    /// Builds the hoisted sidebar tree context and location breadcrumb trail for `rootNotePath`.
    /// Returns `nil` if the node does not exist in `tree` or has no children.
    struct SidebarTreeProjection: Equatable {
        let nodes: [WorkspaceSidebarNode]
        let hoistRootPath: String?
        let isMultiRoot: Bool
        let isMissingAllConfiguredRoots: Bool
    }

    /// Single owning projection boundary for both `Default` (single `/` with optional pinned auto-hoist)
    /// and custom multi-root layouts (ordered list of explicit directory roots with auto-hoist disabled).
    static func project(
        tree: [WorkspaceSidebarNode],
        rootPaths: [String],
        hoistState: WorkspaceSidebarHoistState
    ) -> SidebarTreeProjection {
        let cleanedRoots = rootPaths.compactMap { WorkspaceLayoutScope.rootScopePath(from: $0) }
        guard !cleanedRoots.isEmpty else {
            return SidebarTreeProjection(
                nodes: tree,
                hoistRootPath: hoistState.hoistRootPath,
                isMultiRoot: false,
                isMissingAllConfiguredRoots: false
            )
        }

        var projected: [WorkspaceSidebarNode] = []
        var seenIDs = Set<String>()
        for rootScope in cleanedRoots {
            if let match = findNode(forLogicalDirectory: rootScope, in: tree),
               seenIDs.insert(match.id).inserted {
                projected.append(match)
            }
        }
        return SidebarTreeProjection(
            nodes: projected,
            hoistRootPath: nil,
            isMultiRoot: true,
            isMissingAllConfiguredRoots: projected.isEmpty
        )
    }

    /// Returns the first existing note's storage path in depth-first sidebar order across `nodes`.
    static func firstExistingNotePath(
        in nodes: [WorkspaceSidebarNode],
        catalog: LogicalPathCatalog
    ) -> String? {
        for node in nodes {
            if let storagePath = catalog.resolveStoragePath(forLogical: node.logicalPath) {
                return storagePath
            }
            if let children = node.children,
               let match = firstExistingNotePath(in: children, catalog: catalog) {
                return match
            }
        }
        return nil
    }

    private static func findNode(
        forLogicalDirectory logicalDirectory: String,
        in nodes: [WorkspaceSidebarNode]
    ) -> WorkspaceSidebarNode? {
        let target = CanonicalLogicalPath(logicalDirectory)
        for node in nodes {
            let nodeLogical = CanonicalLogicalPath(node.logicalPath)
            let nodeDir = CanonicalLogicalPath(node.childDirectory)
            if nodeLogical == target || (!nodeDir.isRoot && nodeDir == target) {
                return node
            }
            if let children = node.children,
               let found = findNode(forLogicalDirectory: logicalDirectory, in: children) {
                return found
            }
        }
        return nil
    }

    static func hoistContext(
        forRootNotePath rootNotePath: String,
        in tree: [WorkspaceSidebarNode]
    ) -> HoistContext? {
        guard !rootNotePath.isEmpty,
              !WorkspacePath.isRoot(rootNotePath),
              let chain = nodeChain(forNotePath: rootNotePath, in: tree),
              let rootNode = chain.last,
              let children = rootNode.children,
              !children.isEmpty else {
            return nil
        }
        var breadcrumbs: [HoistBreadcrumbItem] = [
            HoistBreadcrumbItem(
                title: "Home",
                notePath: nil,
                logicalPath: WorkspacePath.rootLogicalPath
            ),
        ]
        breadcrumbs.append(contentsOf: chain.map {
            HoistBreadcrumbItem(
                title: $0.title,
                notePath: $0.notePath,
                logicalPath: $0.logicalPath
            )
        })
        return HoistContext(
            rootNode: rootNode,
            breadcrumbs: breadcrumbs,
            children: children,
            childDirectory: rootNode.childDirectory
        )
    }

    /// Returns true if `notePath` sits strictly below `rootNotePath` inside `tree`.
    static func isDescendant(
        notePath: String,
        ofRootNotePath rootNotePath: String,
        in tree: [WorkspaceSidebarNode]
    ) -> Bool {
        guard let chain = nodeChain(forNotePath: notePath, in: tree), chain.count > 1 else {
            return false
        }
        return chain.dropLast().contains {
            $0.notePath.caseInsensitiveCompare(rootNotePath) == .orderedSame
        }
    }

    static func node(forNotePath targetPath: String, in nodes: [WorkspaceSidebarNode]) -> WorkspaceSidebarNode? {
        for node in nodes {
            if node.notePath.caseInsensitiveCompare(targetPath) == .orderedSame {
                return node
            }
            if let children = node.children,
               let match = self.node(forNotePath: targetPath, in: children) {
                return match
            }
        }
        return nil
    }

    static func node(forLogicalPath targetLogicalPath: String, in nodes: [WorkspaceSidebarNode]) -> WorkspaceSidebarNode? {
        let normalizedTarget = LayeredSettingsResolver.normalizePath(targetLogicalPath)
        for node in nodes {
            if LayeredSettingsResolver.normalizePath(node.logicalPath)
                .caseInsensitiveCompare(normalizedTarget) == .orderedSame {
                return node
            }
            if let children = node.children,
               let match = self.node(forLogicalPath: targetLogicalPath, in: children) {
                return match
            }
        }
        return nil
    }

    static func navigationHierarchy(
        forPath activePath: String?,
        draftDirectory: String?,
        in index: WorkspaceIndex,
        textForPath: ((String) -> String)? = nil,
        sidebarTree: @autoclosure () -> [WorkspaceSidebarNode]? = nil
    ) -> WorkspaceNavigationHierarchy {
        navigationHierarchy(
            forPath: activePath,
            draftDirectory: draftDirectory,
            isContact: activePath.map { index.isContact(path: $0) } ?? false,
            contacts: index.contacts,
            pathCatalog: index.pathCatalog,
            entriesForFallback: index.entries,
            textForPath: textForPath,
            sidebarTree: sidebarTree()
        )
    }

    static func navigationHierarchy(
        forPath activePath: String?,
        draftDirectory: String?,
        isContact: Bool,
        contacts: @autoclosure () -> [WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog,
        entriesForFallback: @autoclosure () -> [WorkspaceEntrySummary] = [],
        textForPath: ((String) -> String)? = nil,
        sidebarTree: @autoclosure () -> [WorkspaceSidebarNode]? = nil
    ) -> WorkspaceNavigationHierarchy {
        if let activePath {
            if WorkspacePath.isRoot(activePath) {
                return WorkspaceNavigationHierarchy(parents: [], siblings: [])
            }
            if isContact {
                let parent = WorkspaceHierarchyItem(
                    target: .contactsRoot,
                    title: "Contacts",
                    systemImage: "person.crop.circle",
                    icon: nil,
                    isCurrent: false
                )
                let siblings = contacts().map { contact in
                    WorkspaceHierarchyItem(
                        target: .note(path: contact.path),
                        title: contact.title,
                        systemImage: "person",
                        icon: contact.icon,
                        isCurrent: contact.path.caseInsensitiveCompare(activePath) == .orderedSame
                    )
                }
                return WorkspaceNavigationHierarchy(parents: [parent], siblings: siblings)
            }
        }

        let tree = sidebarTree() ?? build(from: entriesForFallback(), textForPath: textForPath)

        func makeItem(_ node: WorkspaceSidebarNode, currentPath: String?) -> WorkspaceHierarchyItem {
            WorkspaceHierarchyItem(
                target: .note(path: node.notePath),
                title: node.title,
                systemImage: node.systemImage,
                icon: node.icon,
                isCurrent: currentPath.map { node.notePath.caseInsensitiveCompare($0) == .orderedSame } ?? false
            )
        }

        if let activePath,
           let match = findNoteLocation(forNotePath: activePath, in: tree, ancestors: []) {
            let parents = match.ancestors.map { makeItem($0, currentPath: nil) }
            let siblings = match.siblings.map { makeItem($0, currentPath: activePath) }
            return WorkspaceNavigationHierarchy(parents: parents, siblings: siblings)
        }

        let fallbackDirectory: String
        if let activePath {
            fallbackDirectory = WorkspacePath.parentContainerDirectory(for: activePath, in: pathCatalog)
        } else {
            fallbackDirectory = draftDirectory ?? ""
        }

        let normalizedDir = fallbackDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if normalizedDir.isEmpty {
            let siblings = tree.map { makeItem($0, currentPath: activePath) }
            return WorkspaceNavigationHierarchy(parents: [], siblings: siblings)
        }

        if let match = findDirectoryLocation(forChildDirectory: normalizedDir, in: tree, ancestors: []) {
            let parents = match.ancestorsIncludingNode.map { makeItem($0, currentPath: nil) }
            let siblings = match.children.map { makeItem($0, currentPath: activePath) }
            return WorkspaceNavigationHierarchy(parents: parents, siblings: siblings)
        }

        // Deepest existing ancestor directory fallback when nested directories aren't in the index yet.
        var deepestParents: [WorkspaceSidebarNode] = []
        var prefix = ""
        for segment in normalizedDir.split(separator: "/").map(String.init) {
            prefix = prefix.isEmpty ? segment : "\(prefix)/\(segment)"
            if let match = findDirectoryLocation(forChildDirectory: prefix, in: tree, ancestors: []) {
                deepestParents = match.ancestorsIncludingNode
            }
        }
        let parents = deepestParents.map { makeItem($0, currentPath: nil) }
        return WorkspaceNavigationHierarchy(parents: parents, siblings: [])
    }

    private static func findNoteLocation(
        forNotePath targetPath: String,
        in nodes: [WorkspaceSidebarNode],
        ancestors: [WorkspaceSidebarNode]
    ) -> (ancestors: [WorkspaceSidebarNode], siblings: [WorkspaceSidebarNode])? {
        for node in nodes {
            if node.notePath.caseInsensitiveCompare(targetPath) == .orderedSame {
                return (ancestors, nodes)
            }
            if let children = node.children,
               let match = findNoteLocation(forNotePath: targetPath, in: children, ancestors: ancestors + [node]) {
                return match
            }
        }
        return nil
    }

    private static func findDirectoryLocation(
        forChildDirectory targetDir: String,
        in nodes: [WorkspaceSidebarNode],
        ancestors: [WorkspaceSidebarNode]
    ) -> (ancestorsIncludingNode: [WorkspaceSidebarNode], children: [WorkspaceSidebarNode])? {
        for node in nodes {
            if node.childDirectory.caseInsensitiveCompare(targetDir) == .orderedSame {
                return (ancestors + [node], node.children ?? [])
            }
            if let children = node.children,
               let match = findDirectoryLocation(forChildDirectory: targetDir, in: children, ancestors: ancestors + [node]) {
                return match
            }
        }
        return nil
    }

    private static func collectAncestors(
        targetPath: String,
        in nodes: [WorkspaceSidebarNode],
        into result: inout Set<String>
    ) -> Bool {
        for node in nodes {
            if node.notePath.caseInsensitiveCompare(targetPath) == .orderedSame {
                return true
            }
            if let children = node.children,
               collectAncestors(targetPath: targetPath, in: children, into: &result) {
                result.insert(node.id)
                return true
            }
        }
        return false
    }

    private static func buildNodes(
        in bucket: FolderBucket,
        pathCatalog: LogicalPathCatalog,
        textForPath: ((String) -> String)?,
        signatureForPath: ((String) -> SidebarSignature?)?,
        contactPaths: Set<String>,
        insideChecklist: Bool = false,
        parentChecklistLinks: Set<String> = [],
        isHiddenDirectory: ((String) -> Bool)? = nil,
        sortForDirectory: ((String) -> SortSpec)? = nil,
        entryByLowerPath: [String: WorkspaceEntrySummary],
        sortContext: ItemSortContext
    ) -> [WorkspaceSidebarNode] {
        var nodes: [WorkspaceSidebarNode] = []
        var absorbedSubfolders: Set<String> = []

        for leaf in bucket.leafFiles {
            let stemKey = WorkspacePath.fileStem(for: leaf.path, in: pathCatalog).lowercased()
            let companion = bucket.subfolders[stemKey]
            let hasChildren = companion.map {
                $0.readmeEntry != nil || !$0.leafFiles.isEmpty || !$0.subfolders.isEmpty
            } ?? false
            let cachedSig = signatureForPath?(leaf.path)
            let icon: WorkspaceSidebarIconKind
            if let sig = cachedSig, contactPaths.isEmpty || sig.internalLinkTargets.isDisjoint(with: contactPaths) {
                icon = sig.iconKind(isDirectory: false, hasChildren: hasChildren)
            } else {
                icon = classifyIcon(
                    forPath: leaf.path,
                    markdown: textForPath?(leaf.path),
                    isDirectory: false,
                    hasChildren: hasChildren,
                    contactPaths: contactPaths,
                    pathCatalog: pathCatalog
                )
            }
            let childInsideChecklist = insideChecklist || (icon == .checklist)
            var childNodes: [WorkspaceSidebarNode] = []

            if let companion {
                absorbedSubfolders.insert(stemKey)
                let parentChecklistLinks = cachedSig?.checklistLinkedTargets
                    ?? checklistLinkedTargetPaths(
                        in: textForPath?(leaf.path),
                        from: leaf.path,
                        companionDirectory: companion.fullDirPath,
                        pathCatalog: pathCatalog
                    )
                childNodes.append(
                    contentsOf: buildNodes(
                        in: companion,
                        pathCatalog: pathCatalog,
                        textForPath: textForPath,
                        signatureForPath: signatureForPath,
                        contactPaths: contactPaths,
                        insideChecklist: childInsideChecklist,
                        parentChecklistLinks: parentChecklistLinks,
                        isHiddenDirectory: isHiddenDirectory,
                        sortForDirectory: sortForDirectory,
                        entryByLowerPath: entryByLowerPath,
                        sortContext: sortContext
                    )
                )
            }
            if shouldHideChecklistLeaf(
                notePath: leaf.path,
                hasVisibleChildren: !childNodes.isEmpty,
                parentChecklistLinks: parentChecklistLinks,
                markdown: textForPath?(leaf.path)
            ) {
                continue
            }
            nodes.append(
                WorkspaceSidebarNode(
                    id: leaf.path,
                    title: leaf.title,
                    notePath: leaf.path,
                    logicalPath: pathCatalog.logicalPath(forStorage: leaf.path),
                    childDirectory: pathCatalog.companionDirectory(forStorage: leaf.path),
                    isDirectory: false,
                    iconKind: icon,
                    icon: leaf.icon,
                    isInsideChecklist: insideChecklist,
                    isHidden: leaf.isHidden,
                    isArchived: leaf.isArchived,
                    createdAt: leaf.createdAt,
                    updatedAt: leaf.updatedAt,
                    children: childNodes.isEmpty ? nil : childNodes
                )
            )
        }

        for (key, subfolder) in bucket.subfolders where !absorbedSubfolders.contains(key) {
            let fallbackNotePath = "\(subfolder.fullDirPath).md"
            let notePath = subfolder.readmeEntry?.path ?? fallbackNotePath
            let title = subfolder.readmeEntry?.title ?? WorkspacePath.displayName(forDirectory: subfolder.fullDirPath)
            let nodeID = subfolder.readmeEntry?.path ?? "dir:\(subfolder.fullDirPath)"
            let cachedSig = subfolder.readmeEntry.flatMap { signatureForPath?($0.path) }
            let hasChildren = !subfolder.leafFiles.isEmpty || !subfolder.subfolders.isEmpty
            let icon: WorkspaceSidebarIconKind
            if let sig = cachedSig, contactPaths.isEmpty || sig.internalLinkTargets.isDisjoint(with: contactPaths) {
                icon = sig.iconKind(isDirectory: true, hasChildren: hasChildren)
            } else {
                let readmeMarkdown = subfolder.readmeEntry.flatMap { textForPath?($0.path) }
                icon = classifyIcon(
                    forPath: notePath,
                    markdown: readmeMarkdown,
                    isDirectory: true,
                    hasChildren: hasChildren,
                    contactPaths: contactPaths,
                    pathCatalog: pathCatalog
                )
            }
            let childInsideChecklist = insideChecklist || (icon == .checklist)
            let subParentChecklistLinks = cachedSig?.checklistLinkedTargets
                ?? checklistLinkedTargetPaths(
                    in: subfolder.readmeEntry.flatMap { textForPath?($0.path) },
                    from: notePath,
                    companionDirectory: subfolder.fullDirPath,
                    pathCatalog: pathCatalog
                )
            let subChildren = buildNodes(
                in: subfolder,
                pathCatalog: pathCatalog,
                textForPath: textForPath,
                signatureForPath: signatureForPath,
                contactPaths: contactPaths,
                insideChecklist: childInsideChecklist,
                parentChecklistLinks: subParentChecklistLinks,
                isHiddenDirectory: isHiddenDirectory,
                sortForDirectory: sortForDirectory,
                entryByLowerPath: entryByLowerPath,
                sortContext: sortContext
            )
            let folderIsHidden = subfolder.readmeEntry?.isHidden
                ?? (isHiddenDirectory?(subfolder.fullDirPath) ?? false)
            let folderIsArchived = subfolder.readmeEntry?.isArchived ?? false
            let folderCreatedAt = subfolder.readmeEntry?.createdAt
                ?? subChildren.compactMap(\.createdAt).min()
            let folderUpdatedAt = subfolder.readmeEntry?.updatedAt
                ?? subChildren.compactMap(\.updatedAt).max()

            nodes.append(
                WorkspaceSidebarNode(
                    id: nodeID,
                    title: title,
                    notePath: notePath,
                    logicalPath: "/\(subfolder.fullDirPath)",
                    childDirectory: subfolder.fullDirPath,
                    isDirectory: true,
                    iconKind: icon,
                    icon: subfolder.readmeEntry?.icon,
                    isInsideChecklist: insideChecklist,
                    isHidden: folderIsHidden,
                    isArchived: folderIsArchived,
                    createdAt: folderCreatedAt,
                    updatedAt: folderUpdatedAt,
                    children: subChildren.isEmpty ? nil : subChildren
                )
            )
        }

        let sortSpec = sortForDirectory?(bucket.fullDirPath) ?? .defaultFolder
        return ItemSorter.sort(nodes, by: sortSpec) { node in
            let entry = entryByLowerPath[node.notePath.lowercased()]
            return SortableItem(
                title: node.title,
                canonicalPath: node.notePath,
                createdAt: node.createdAt ?? entry?.createdAt,
                updatedAt: node.updatedAt ?? entry?.updatedAt,
                lastPresence: sortContext.lastPresence(forPath: node.notePath),
                matchingCount: nil,
                resolvedProperties: sortContext.properties(for: node.notePath),
                roster: sortContext.roster
            )
        }
    }

    private static func checklistLinkedTargetPaths(
        from blocks: [MarkdownBlock],
        sourcePath parentPath: String,
        companionDirectory: String,
        pathCatalog: LogicalPathCatalog
    ) -> Set<String> {
        var targets: Set<String> = []
        for block in blocks where block.isChecklist {
            guard let rawTarget = block.linkTarget, !rawTarget.isEmpty,
                  !block.isExternalLink,
                  !WorkspacePath.isExternalURL(rawTarget) else { continue }
            if let resolved = pathCatalog.resolveNoteLink(rawTarget, from: parentPath) {
                targets.insert(resolved.lowercased())
            }
            if !rawTarget.contains("/") && !companionDirectory.isEmpty {
                if let resolved = pathCatalog.resolveNoteLink(
                    "\(companionDirectory)/\(rawTarget)",
                    from: WorkspacePath.rootStoragePath
                ) {
                    targets.insert(resolved.lowercased())
                }
            }
        }
        return targets
    }

    private static func checklistLinkedTargetPaths(
        in markdown: String?,
        from parentPath: String,
        companionDirectory: String,
        pathCatalog: LogicalPathCatalog
    ) -> Set<String> {
        guard let markdown, !markdown.isEmpty else { return [] }
        let blocks = MarkdownBlocks.parse(NoteDocument(markdown).body)
        return checklistLinkedTargetPaths(
            from: blocks,
            sourcePath: parentPath,
            companionDirectory: companionDirectory,
            pathCatalog: pathCatalog
        )
    }

    private static func shouldHideChecklistLeaf(
        notePath: String,
        hasVisibleChildren: Bool,
        parentChecklistLinks: Set<String>,
        markdown: String?
    ) -> Bool {
        guard !hasVisibleChildren,
              parentChecklistLinks.contains(notePath.lowercased()) else {
            return false
        }
        guard let markdown, !markdown.isEmpty else {
            return true
        }
        let parsed = SegmentedDocumentCodec.parse(NoteDocument(markdown).body)
        let hasOwnChecklist = parsed.blocks.contains { block in
            if case .checklist(_, let items) = block { return !items.isEmpty }
            return false
        }
        return !hasOwnChecklist
    }

    // MARK: - Sibling Collapsing

    static let siblingCollapseThreshold = 5

    struct SiblingDisplayPartition: Equatable {
        let visibleNodes: [WorkspaceSidebarNode]
        let collapsedCount: Int
    }

    /// Collapses inactive sibling nodes (both folders and leaves) when a parent has more than
    /// `siblingCollapseThreshold` (5) siblings and the user has not expanded them. Nodes that
    /// (themselves or via any descendant) are currently opened, recently opened, recently modified
    /// within `collapseWindow`, or have unread changes stay visible.
    static func partitionSiblingsForDisplay(
        _ nodes: [WorkspaceSidebarNode],
        isExpanded: Bool,
        collapseWindow: FolderCollapseWindow = .default,
        activeNotePaths: Set<String>,
        recentlyOpenedAtByPath: [String: Date] = [:],
        unseenPaths: Set<String>,
        liveUpdatedAtForPath: ((String) -> Date?)? = nil,
        now: Date = Date()
    ) -> SiblingDisplayPartition {
        guard !isExpanded,
              nodes.count > siblingCollapseThreshold,
              let interval = collapseWindow.timeInterval else {
            return SiblingDisplayPartition(visibleNodes: nodes, collapsedCount: 0)
        }

        let recentCutoff = now.addingTimeInterval(-interval)
        var visible: [WorkspaceSidebarNode] = []
        visible.reserveCapacity(nodes.count)
        var collapsedCount = 0

        for node in nodes {
            if nodeOrDescendantStaysVisible(
                node,
                activeNotePaths: activeNotePaths,
                recentlyOpenedAtByPath: recentlyOpenedAtByPath,
                unseenPaths: unseenPaths,
                liveUpdatedAtForPath: liveUpdatedAtForPath,
                recentCutoff: recentCutoff
            ) {
                visible.append(node)
            } else {
                collapsedCount += 1
            }
        }

        return SiblingDisplayPartition(visibleNodes: visible, collapsedCount: collapsedCount)
    }

    private static func nodeOrDescendantStaysVisible(
        _ node: WorkspaceSidebarNode,
        activeNotePaths: Set<String>,
        recentlyOpenedAtByPath: [String: Date],
        unseenPaths: Set<String>,
        liveUpdatedAtForPath: ((String) -> Date?)?,
        recentCutoff: Date
    ) -> Bool {
        let lowerPath = node.notePath.lowercased()
        let effectiveUpdatedAt: Date? = {
            let live = liveUpdatedAtForPath?(node.notePath)
            switch (node.updatedAt, live) {
            case (let a?, let b?): return max(a, b)
            case (let a?, nil): return a
            case (nil, let b?): return b
            case (nil, nil): return nil
            }
        }()
        if activeNotePaths.contains(lowerPath)
            || (recentlyOpenedAtByPath[lowerPath].map { $0 >= recentCutoff } ?? false)
            || unseenPaths.contains(lowerPath)
            || (effectiveUpdatedAt.map { $0 >= recentCutoff } ?? false) {
            return true
        }
        if let children = node.children {
            for child in children {
                if nodeOrDescendantStaysVisible(
                    child,
                    activeNotePaths: activeNotePaths,
                    recentlyOpenedAtByPath: recentlyOpenedAtByPath,
                    unseenPaths: unseenPaths,
                    liveUpdatedAtForPath: liveUpdatedAtForPath,
                    recentCutoff: recentCutoff
                ) {
                    return true
                }
            }
        }
        return false
    }
}

enum SidebarNavigationOrigin: Equatable {
    /// Explicit click on a sidebar row (`.home`, `.pinned`, `.note`) or initial restore.
    case sidebar
    /// Navigation from links, the launcher, history, or a change in the focused pane or tab.
    case detailNavigation
    /// Explicit tap on the hoist breadcrumb header (`nil` = Home/de-hoist, non-nil = ancestor container).
    case breadcrumbOverride(String?)
}

/// Keeps the sidebar scoped to the current note's pinned container and remembers manual breadcrumb overrides.
struct WorkspaceSidebarHoistState: Equatable {
    /// Active hoisted container `notePath` (`nil` = global `/` tree).
    private(set) var hoistRootPath: String?
    /// True when `hoistRootPath` was explicitly selected via an unpinned breadcrumb ancestor.
    private(set) var isExplicitBreadcrumbScope: Bool = false
    /// Suppresses passive auto-hoisting for a specific container after manual breadcrumb de-hoist.
    private(set) var suppressedAutoHoistRootLower: String?

    init(hoistRootPath: String? = nil) {
        self.hoistRootPath = hoistRootPath
    }

    mutating func reset() {
        hoistRootPath = nil
        isExplicitBreadcrumbScope = false
        suppressedAutoHoistRootLower = nil
    }

    func activeContext(in tree: [WorkspaceSidebarNode]) -> WorkspaceSidebarTree.HoistContext? {
        guard let hoistRootPath else { return nil }
        return WorkspaceSidebarTree.hoistContext(forRootNotePath: hoistRootPath, in: tree)
    }

    mutating func reconcile(
        tree: [WorkspaceSidebarNode],
        pinnedPathsLower: Set<String>,
        currentSelectionNotePath: String?
    ) {
        guard let currentRoot = hoistRootPath else {
            if let suppressed = suppressedAutoHoistRootLower,
               !pinnedPathsLower.contains(suppressed) {
                suppressedAutoHoistRootLower = nil
            }
            return
        }

        guard let context = WorkspaceSidebarTree.hoistContext(forRootNotePath: currentRoot, in: tree) else {
            isExplicitBreadcrumbScope = false
            if let currentSelectionNotePath,
               let fallback = WorkspaceSidebarTree.longestPrefixPinnedContainer(
                   forNotePath: currentSelectionNotePath,
                   in: tree,
                   pinnedPathsLower: pinnedPathsLower
               ) {
                hoistRootPath = fallback.notePath
            } else {
                hoistRootPath = nil
            }
            return
        }

        hoistRootPath = context.rootNode.notePath

        if !isExplicitBreadcrumbScope && !pinnedPathsLower.contains(context.rootNode.notePath.lowercased()) {
            let fallbackTarget = currentSelectionNotePath ?? context.rootNode.notePath
            if let fallback = WorkspaceSidebarTree.longestPrefixPinnedContainer(
                forNotePath: fallbackTarget,
                in: tree,
                pinnedPathsLower: pinnedPathsLower
            ) {
                hoistRootPath = fallback.notePath
            } else {
                hoistRootPath = nil
            }
        }
    }

    mutating func applyNavigation(
        selection: WorkspaceSidebarSelection?,
        origin: SidebarNavigationOrigin,
        tree: [WorkspaceSidebarNode],
        pinnedPathsLower: Set<String>
    ) {
        switch origin {
        case .breadcrumbOverride(let targetRootPath):
            guard let targetRootPath else {
                if let activePath = selection?.activeNotePath,
                   let match = WorkspaceSidebarTree.longestPrefixPinnedContainer(
                       forNotePath: activePath,
                       in: tree,
                       pinnedPathsLower: pinnedPathsLower
                   ) {
                    suppressedAutoHoistRootLower = match.notePath.lowercased()
                } else {
                    suppressedAutoHoistRootLower = nil
                }
                hoistRootPath = nil
                isExplicitBreadcrumbScope = false
                return
            }
            if let context = WorkspaceSidebarTree.hoistContext(forRootNotePath: targetRootPath, in: tree) {
                hoistRootPath = context.rootNode.notePath
                isExplicitBreadcrumbScope = !pinnedPathsLower.contains(context.rootNode.notePath.lowercased())
                suppressedAutoHoistRootLower = nil
            } else {
                hoistRootPath = nil
                isExplicitBreadcrumbScope = false
                suppressedAutoHoistRootLower = nil
            }

        case .sidebar, .detailNavigation:
            if origin == .sidebar {
                suppressedAutoHoistRootLower = nil
            }

            switch selection {
            case .home:
                reset()
            case .empty, .search, .newDraft, .web, .pluginPane, .whatsNew, .pendingUpdates, .none:
                return
            case .note(let path):
                if WorkspacePath.isRoot(path) {
                    reset()
                    return
                }

                let match = WorkspaceSidebarTree.longestPrefixPinnedContainer(
                    forNotePath: path,
                    in: tree,
                    pinnedPathsLower: pinnedPathsLower
                )
                if let match, match.notePath.lowercased() == suppressedAutoHoistRootLower {
                    return
                }

                if isExplicitBreadcrumbScope,
                   let currentRoot = hoistRootPath,
                   (path.caseInsensitiveCompare(currentRoot) == .orderedSame ||
                    WorkspaceSidebarTree.isDescendant(notePath: path, ofRootNotePath: currentRoot, in: tree)) {
                    guard let match,
                          WorkspaceSidebarTree.isDescendant(
                              notePath: match.notePath,
                              ofRootNotePath: currentRoot,
                              in: tree
                          ) else { return }
                }

                hoistRootPath = match?.notePath
                isExplicitBreadcrumbScope = false
                suppressedAutoHoistRootLower = nil
            }
        }
    }

    mutating func remapMovedPaths(_ pathMapping: [String: String]) {
        let mappedByLower = Dictionary(
            pathMapping.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
        if let currentRoot = hoistRootPath,
           let remapped = mappedByLower[currentRoot.lowercased()] {
            hoistRootPath = remapped
        }
        if let suppressed = suppressedAutoHoistRootLower,
           let remapped = mappedByLower[suppressed] {
            suppressedAutoHoistRootLower = remapped.lowercased()
        }
    }
}

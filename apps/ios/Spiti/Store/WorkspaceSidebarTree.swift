import Foundation
import SpitiExtensionPoints
import SpitiCore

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
    case contentSymbol(String)
    case document

    var systemImage: String {
        switch self {
        case .folder: return "folder"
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

    var isPluginVirtualChild: Bool {
        id.hasPrefix(Self.pluginNodeIDPrefix)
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
        let hasChecklistItems: Bool

        func iconKind(isDirectory: Bool, hasChildren: Bool) -> WorkspaceSidebarIconKind {
            WorkspaceSidebarTree.resolveIconKind(
                kind: documentKind,
                isDirectory: isDirectory,
                hasChildren: hasChildren
            )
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
                hasChecklistItems: false
            )
        }
        let doc = NoteDocument(markdown)
        let title = SpitiCore.NoteSummary.explicitTitle(from: doc.body) ?? WorkspacePath.displayName(for: path)
        let hasChecklist = MarkdownBlocks.parse(doc.body).contains(where: \.isChecklist)
        return SidebarSignature(
            title: title,
            icon: doc.icon,
            documentKind: doc.documentKind,
            isDirectlyArchived: doc.isArchived,
            hasChecklistItems: hasChecklist
        )
    }

    static func build(
        from entries: [WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog? = nil,
        signatureForPath: ((String) -> SidebarSignature?)? = nil,
        includeHidden: Bool = false,
        isHiddenDirectory: ((String) -> Bool)? = nil,
        sortForDirectory: ((String) -> SortSpec)? = nil,
        sortContext: ItemSortContext = .empty
    ) -> [WorkspaceSidebarNode] {
        let catalog = pathCatalog ?? LogicalPathCatalog(storagePaths: entries.map(\.path))
        let entryByLowerPath = Dictionary(entries.map { ($0.path.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let root = FolderBucket(segment: "", fullDirPath: "")
        for entry in entries where entry.isDiscoveryAdmitted {
            if !includeHidden && entry.isHidden { continue }
            if entry.isContact { continue }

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

            current.leafFiles.append(entry)
        }

        return buildNodes(
            in: root,
            pathCatalog: catalog,
            signatureForPath: signatureForPath,
            isHiddenDirectory: isHiddenDirectory,
            sortForDirectory: sortForDirectory,
            entryByLowerPath: entryByLowerPath,
            sortContext: sortContext
        )
    }

    /// Inserts materialized plugin mount points and any lazily loaded virtual children into the
    /// sidebar tree purely in memory (zero I/O).
    static func insertingPluginMounts(
        _ mounts: [MountPoint],
        virtualChildrenByPath: [String: [VirtualNode]] = [:],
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
        virtualChildrenByPath: [String: [VirtualNode]],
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
                    isHidden: cur.isHidden,
                    children: children
                )
                return true
            }
        }
        return false
    }

    static func canMove(node: WorkspaceSidebarNode, toDirectory rawDestination: String) -> Bool {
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

    static func resolveIconKind(
        kind: NoteDocument.DocumentKind,
        isDirectory: Bool,
        hasChildren: Bool
    ) -> WorkspaceSidebarIconKind {
        if let symbol = kind.contentSystemIcon { return .contentSymbol(symbol) }
        return (isDirectory || hasChildren) ? .folder : .document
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

    enum SidebarProjectionKind: Equatable {
        /// Default layout: full vault `/`.
        case vaultRoot
        /// Single-root custom layout: children flattened to depth 0, owning root directory/nodeID tracked.
        case singleRoot(directory: String, rootNodeID: String, rootNotePath: String)
        /// Custom layout whose configured root no longer exists in the tree.
        case missingRoot

        var isCustomScoped: Bool {
            switch self {
            case .vaultRoot: return false
            case .singleRoot, .missingRoot: return true
            }
        }

        var scopedRootDirectory: String? {
            if case .singleRoot(let directory, _, _) = self { return directory }
            return nil
        }

        var scopedRootNodeID: String? {
            if case .singleRoot(_, let nodeID, _) = self { return nodeID }
            return nil
        }

        var scopedRootNotePath: String? {
            if case .singleRoot(_, _, let notePath) = self { return notePath }
            return nil
        }
    }

    struct SidebarTreeProjection: Equatable {
        let nodes: [WorkspaceSidebarNode]
        let kind: SidebarProjectionKind

        var isCustomScoped: Bool { kind.isCustomScoped }
        var isMissingConfiguredRoot: Bool { kind == .missingRoot }
        var scopedRootDirectory: String? { kind.scopedRootDirectory }
        var scopedRootNodeID: String? { kind.scopedRootNodeID }
        var scopedRootNotePath: String? { kind.scopedRootNotePath }
    }

    /// Single owning projection boundary for `Default` (full `/`)
    /// and single-root custom layouts (flattened children at depth 0).
    static func project(
        tree: [WorkspaceSidebarNode],
        rootPath: String?
    ) -> SidebarTreeProjection {
        guard let cleanedRoot = rootPath.flatMap(WorkspaceLayoutScope.rootScopePath(from:)) else {
            return SidebarTreeProjection(
                nodes: tree,
                kind: .vaultRoot
            )
        }

        guard let match = findNode(forLogicalDirectory: cleanedRoot, in: tree) else {
            return SidebarTreeProjection(nodes: [], kind: .missingRoot)
        }
        return SidebarTreeProjection(
            nodes: match.children ?? [],
            kind: .singleRoot(
                directory: match.childDirectory,
                rootNodeID: match.id,
                rootNotePath: match.notePath
            )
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

        let tree = sidebarTree() ?? build(from: entriesForFallback())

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
        signatureForPath: ((String) -> SidebarSignature?)?,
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
                !$0.leafFiles.isEmpty || !$0.subfolders.isEmpty
            } ?? false
            let icon: WorkspaceSidebarIconKind
            if let sig = signatureForPath?(leaf.path) {
                icon = sig.iconKind(isDirectory: false, hasChildren: hasChildren)
            } else {
                icon = resolveIconKind(
                    kind: leaf.documentKind,
                    isDirectory: false,
                    hasChildren: hasChildren
                )
            }
            var childNodes: [WorkspaceSidebarNode] = []

            if let companion {
                absorbedSubfolders.insert(stemKey)
                childNodes.append(
                    contentsOf: buildNodes(
                        in: companion,
                        pathCatalog: pathCatalog,
                        signatureForPath: signatureForPath,
                        isHiddenDirectory: isHiddenDirectory,
                        sortForDirectory: sortForDirectory,
                        entryByLowerPath: entryByLowerPath,
                        sortContext: sortContext
                    )
                )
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
                    isHidden: leaf.isHidden,
                    isArchived: leaf.isArchived,
                    createdAt: leaf.createdAt,
                    updatedAt: leaf.updatedAt,
                    children: childNodes.isEmpty ? nil : childNodes
                )
            )
        }

        for (key, subfolder) in bucket.subfolders where !absorbedSubfolders.contains(key) {
            let notePath = "\(subfolder.fullDirPath).md"
            let title = WorkspacePath.displayName(forDirectory: subfolder.fullDirPath)
            let nodeID = "dir:\(subfolder.fullDirPath)"
            let hasChildren = !subfolder.leafFiles.isEmpty || !subfolder.subfolders.isEmpty
            let icon = resolveIconKind(
                kind: .note,
                isDirectory: true,
                hasChildren: hasChildren
            )
            let subChildren = buildNodes(
                in: subfolder,
                pathCatalog: pathCatalog,
                signatureForPath: signatureForPath,
                isHiddenDirectory: isHiddenDirectory,
                sortForDirectory: sortForDirectory,
                entryByLowerPath: entryByLowerPath,
                sortContext: sortContext
            )
            let folderIsHidden = isHiddenDirectory?(subfolder.fullDirPath) ?? false
            let folderCreatedAt = subChildren.compactMap(\.createdAt).min()
            let folderUpdatedAt = subChildren.compactMap(\.updatedAt).max()

            nodes.append(
                WorkspaceSidebarNode(
                    id: nodeID,
                    title: title,
                    notePath: notePath,
                    logicalPath: "/\(subfolder.fullDirPath)",
                    childDirectory: subfolder.fullDirPath,
                    isDirectory: true,
                    iconKind: icon,
                    icon: nil,
                    isHidden: folderIsHidden,
                    isArchived: false,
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
}

extension WorkspaceLayoutScope {
    /// Single authoritative parent-breadcrumb trimmer shared by Mac breadcrumbs and iOS/iPad
    /// back-button hierarchy menus. When a custom layout root is active, omits the layout root
    /// and every ancestor above it so `/path1/path2/path3/path4` displays as `path3 > path4`.
    func relativeParents(
        from parents: [WorkspaceHierarchyItem],
        currentPath: String?,
        pathCatalog: LogicalPathCatalog? = nil
    ) -> [WorkspaceHierarchyItem] {
        guard let normalizedRoot = rootPath?.lowercased() else {
            return parents
        }

        func matchesLayoutRoot(_ storagePath: String) -> Bool {
            let logical: String
            if let pathCatalog {
                logical = CanonicalLogicalPath(pathCatalog.logicalPath(forStorage: storagePath)).rawValue
            } else {
                logical = CanonicalLogicalPath(storagePath).rawValue
            }
            return logical.lowercased() == normalizedRoot
        }

        if let currentPath, matchesLayoutRoot(currentPath) {
            return []
        }
        if let matchIndex = parents.firstIndex(where: { parent in
            if case .note(let parentPath) = parent.target {
                return matchesLayoutRoot(parentPath)
            }
            return false
        }) {
            return Array(parents.dropFirst(matchIndex + 1))
        }
        return parents
    }
}

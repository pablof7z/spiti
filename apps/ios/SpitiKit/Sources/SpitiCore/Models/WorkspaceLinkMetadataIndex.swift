import Foundation

/// Lightweight metadata index for link lists, inline links, breadcrumbs, tabs, and the
/// unlinked-children footer. Keyed on `linkMetadataTick` and `directoryTopologyRevision`
/// (never invalidated by plain-prose `revisionTick`), and never runs `NoteSummary`'s
/// 26-regex preview pass or todo/calendar extractors.
public struct WorkspaceLinkMetadataIndex {
    public let entries: [WorkspaceEntrySummary]
    public let entriesByLowerPath: [String: WorkspaceEntrySummary]
    public let allPropertyKeys: [String]
    public let pathCatalog: LogicalPathCatalog

    public static let empty = WorkspaceLinkMetadataIndex(
        entries: [],
        entriesByLowerPath: [:],
        allPropertyKeys: [],
        pathCatalog: .empty
    )

    public func entry(forPath path: String) -> WorkspaceEntrySummary? {
        entriesByLowerPath[path.lowercased()]
    }

    public func isContact(path: String) -> Bool {
        entry(forPath: path)?.isContact ?? false
    }

    public func linkedNote(_ target: String?, from path: String) -> WorkspaceEntrySummary? {
        WorkspaceIndex.linkedNote(
            target,
            from: path,
            pathCatalog: pathCatalog,
            entryForLowerPath: { entriesByLowerPath[$0] }
        )
    }

    public var contacts: [WorkspaceEntrySummary] {
        entries
            .filter { $0.isContact && $0.isDiscoveryAdmitted && !$0.isHidden }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    public struct Cache {
        private struct CachedMetadata {
            let source: String
            let title: String
            let icon: String?
            let documentKind: NoteDocument.DocumentKind
            let isPinned: Bool
            let isDirectlyArchived: Bool
            let shortDescription: String?
            let description: String?
            let userProperties: [String: String]
            let userPropertyKeys: [(id: String, key: String)]
        }

        private var cachedByPath: [String: CachedMetadata] = [:]

        public mutating func build(
            paths: [String],
            textForPath: (String) -> String,
            modifiedAtForPath: (String) -> Date,
            createdAtForPath: (String) -> Date?,
            isHiddenScope: ((String) -> Bool)?,
            pathCatalog: LogicalPathCatalog,
            archiveAncestors: [String: String],
            activePaths: Set<String>,
            draftPaths: Set<String> = []
        ) -> WorkspaceLinkMetadataIndex {
            var nextCache: [String: CachedMetadata] = [:]
            nextCache.reserveCapacity(paths.count)

            var rawSummaries: [WorkspaceEntrySummary] = []
            rawSummaries.reserveCapacity(paths.count)
            var propertyKeysByID: [String: String] = [:]

            for path in paths {
                let source = textForPath(path)
                let meta: CachedMetadata
                if let cached = cachedByPath[path], cached.source == source {
                    meta = cached
                } else {
                    let document = NoteDocument(source)
                    let title = NoteSummary.explicitTitle(from: document.body) ?? WorkspacePath.displayName(for: path)
                    let descriptions = document.linkedDescriptions
                    meta = CachedMetadata(
                        source: source,
                        title: title,
                        icon: document.icon,
                        documentKind: document.documentKind,
                        isPinned: document.isPinned,
                        isDirectlyArchived: document.isArchived,
                        shortDescription: descriptions.short,
                        description: descriptions.long,
                        userProperties: Dictionary(
                            document.userProperties.map { ($0.id, $0.value) },
                            uniquingKeysWith: { first, _ in first }
                        ),
                        userPropertyKeys: document.userProperties.map { (id: $0.id, key: $0.key) }
                    )
                }
                nextCache[path] = meta

                let dir = WorkspacePath.parentDirectory(of: path)
                var summary = WorkspaceEntrySummary(
                    path: path,
                    title: meta.title,
                    preview: nil,
                    updatedAt: modifiedAtForPath(path),
                    tags: [],
                    documentKind: meta.documentKind,
                    directoryLabel: dir.isEmpty ? nil : dir,
                    icon: meta.icon,
                    isPinned: meta.isPinned
                )
                summary.shortDescription = meta.shortDescription
                summary.description = meta.description
                summary.createdAt = createdAtForPath(path)
                summary.frontmatterProperties = meta.userProperties
                summary.isDirectlyArchived = meta.isDirectlyArchived
                summary.archivedAncestorPath = archiveAncestors[path]
                summary.isDraft = draftPaths.contains(path)
                summary.isDiscoveryAdmitted = !summary.isDraft && !summary.isArchived && activePaths.contains(path)
                if summary.isDiscoveryAdmitted {
                    collectContentPropertyKeys(meta.userPropertyKeys, kind: meta.documentKind, into: &propertyKeysByID)
                }
                rawSummaries.append(summary)
            }

            cachedByPath = nextCache

            var resolvedEntries: [WorkspaceEntrySummary] = []
            resolvedEntries.reserveCapacity(rawSummaries.count)
            for var summary in rawSummaries {
                if let isHiddenScope {
                    let scopePath = LayeredSettingsResolver.scopePath(forNotePath: summary.path, in: pathCatalog)
                    summary.isHidden = isHiddenScope(scopePath)
                }
                resolvedEntries.append(summary)
            }

            let byLowerPath = Dictionary(
                resolvedEntries.map { ($0.path.lowercased(), $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let allPropertyKeys = propertyKeysByID.values.sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
            return WorkspaceLinkMetadataIndex(
                entries: resolvedEntries,
                entriesByLowerPath: byLowerPath,
                allPropertyKeys: allPropertyKeys,
                pathCatalog: pathCatalog
            )
        }

        public init() {}
    }

    public init(
        entries: [WorkspaceEntrySummary],
        entriesByLowerPath: [String: WorkspaceEntrySummary],
        allPropertyKeys: [String],
        pathCatalog: LogicalPathCatalog
    ) {
        self.entries = entries
        self.entriesByLowerPath = entriesByLowerPath
        self.allPropertyKeys = allPropertyKeys
        self.pathCatalog = pathCatalog
    }
}

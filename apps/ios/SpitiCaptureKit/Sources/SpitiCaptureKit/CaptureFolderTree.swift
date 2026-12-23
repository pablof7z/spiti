import Foundation

public struct CaptureFolderTreeNode: Equatable, Identifiable, Sendable {
    public let logicalPath: String
    public let name: String
    public var children: [CaptureFolderTreeNode]?

    public var id: String { logicalPath }

    public init(logicalPath: String, name: String, children: [CaptureFolderTreeNode]? = nil) {
        self.logicalPath = logicalPath
        self.name = name
        self.children = children
    }
}

public enum CaptureFolderTree {
    /// Builds a sorted hierarchical folder tree from canonical logical folder paths
    /// (excluding `"/"` which is represented separately as Workspace Root).
    public static func build(from logicalFolderPaths: [String]) -> [CaptureFolderTreeNode] {
        final class MutableNode {
            let logicalPath: String
            let name: String
            var childrenByLowerKey: [String: MutableNode] = [:]

            init(logicalPath: String, name: String) {
                self.logicalPath = logicalPath
                self.name = name
            }

            func freeze() -> CaptureFolderTreeNode {
                let sorted = childrenByLowerKey.values
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    .map { $0.freeze() }
                return CaptureFolderTreeNode(
                    logicalPath: logicalPath,
                    name: name,
                    children: sorted.isEmpty ? nil : sorted
                )
            }
        }

        let root = MutableNode(logicalPath: "/", name: "/")
        for rawPath in logicalFolderPaths {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != "/", !trimmed.isEmpty else { continue }
            let segments = trimmed.split(separator: "/").map(String.init)
            guard !segments.isEmpty else { continue }

            var cursor = root
            var builtPath = ""
            for segment in segments {
                builtPath += "/\(segment)"
                let key = segment.lowercased()
                if let existing = cursor.childrenByLowerKey[key] {
                    cursor = existing
                } else {
                    let created = MutableNode(logicalPath: builtPath, name: segment)
                    cursor.childrenByLowerKey[key] = created
                    cursor = created
                }
            }
        }

        return root.childrenByLowerKey.values
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { $0.freeze() }
    }

    /// Filters a folder tree by case-insensitive substring match against node name or full path,
    /// preserving ancestor chains for matching descendants.
    public static func filtered(
        _ nodes: [CaptureFolderTreeNode],
        matching rawQuery: String
    ) -> [CaptureFolderTreeNode] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nodes }

        return nodes.compactMap { node in
            let matchesSelf = node.name.localizedCaseInsensitiveContains(query)
                || node.logicalPath.localizedCaseInsensitiveContains(query)
            let filteredChildren = filtered(node.children ?? [], matching: query)
            if matchesSelf {
                return CaptureFolderTreeNode(
                    logicalPath: node.logicalPath,
                    name: node.name,
                    children: filteredChildren.isEmpty ? node.children : filteredChildren
                )
            }
            if !filteredChildren.isEmpty {
                return CaptureFolderTreeNode(
                    logicalPath: node.logicalPath,
                    name: node.name,
                    children: filteredChildren
                )
            }
            return nil
        }
    }
}

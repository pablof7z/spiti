import Foundation

struct WorkspaceScope: Equatable, Hashable {
    static let home = WorkspaceScope(rootPath: WorkspacePath.rootReadme)

    let rootPath: String

    init(rootPath: String) {
        let trimmed = rootPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            self.rootPath = WorkspacePath.rootReadme
        } else if let normalized = WorkspacePath.normalize(trimmed) {
            self.rootPath = normalized.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                ? WorkspacePath.rootReadme
                : normalized
        } else {
            self.rootPath = WorkspacePath.rootReadme
        }
    }

    var isHome: Bool {
        rootPath.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
    }

    var companionDirectory: String {
        LogicalPathCatalog.empty.companionDirectory(forStorage: rootPath)
    }

    func companionDirectory(in catalog: LogicalPathCatalog) -> String {
        catalog.companionDirectory(forStorage: rootPath)
    }

    func contains(path: String, in catalog: LogicalPathCatalog? = nil) -> Bool {
        if isHome { return true }
        let candidate = WorkspacePath.normalize(path) ?? path
        if candidate.caseInsensitiveCompare(rootPath) == .orderedSame {
            return true
        }
        let dir = catalog?.companionDirectory(forStorage: rootPath) ?? companionDirectory
        guard !dir.isEmpty else { return true }
        return candidate.lowercased().hasPrefix(dir.lowercased() + "/")
    }

    func headerTitle(
        in index: WorkspaceIndex,
        textForPath: (String) -> String
    ) -> (title: String, isFilenameFallback: Bool) {
        let body = NoteDocument(textForPath(rootPath)).body
        let summary = NoteSummary(text: body, pending: false, blocked: false, showsApproval: false)
        if isHome {
            return (summary.isUntitled ? "Home" : summary.title, false)
        }
        if !summary.isUntitled {
            return (summary.title, false)
        }
        let fallback = index.entry(forPath: rootPath)?.title ?? WorkspacePath.displayName(for: rootPath)
        return (fallback, false)
    }

    func relativeBreadcrumb(for path: String, in index: WorkspaceIndex) -> String? {
        let candidate = WorkspacePath.normalize(path) ?? path
        if candidate.caseInsensitiveCompare(rootPath) == .orderedSame
            || candidate.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame {
            return nil
        }

        let candidateLogical = index.pathCatalog.logicalPath(forStorage: candidate)
        guard candidateLogical != "/" else { return nil }
        let logicalParts = candidateLogical.split(separator: "/").map(String.init)
        let ancestorSegments = Array(logicalParts.dropLast(1))
        guard !ancestorSegments.isEmpty else { return nil }

        let scopeSegments: [String] = isHome
            ? []
            : index.pathCatalog.companionDirectory(forStorage: rootPath)
                .split(separator: "/").map(String.init)

        var prefixLength = 0
        if !scopeSegments.isEmpty, ancestorSegments.count >= scopeSegments.count {
            let matchesPrefix = zip(ancestorSegments, scopeSegments).allSatisfy {
                $0.caseInsensitiveCompare($1) == .orderedSame
            }
            if matchesPrefix {
                prefixLength = scopeSegments.count
            }
        }

        guard prefixLength < ancestorSegments.count else { return nil }

        var titles: [String] = []
        var runningPath = ""
        for (idx, segment) in ancestorSegments.enumerated() {
            runningPath = runningPath.isEmpty ? segment : "\(runningPath)/\(segment)"
            guard idx >= prefixLength else { continue }
            let resolvedStorage = index.pathCatalog.resolveStoragePath(forLogical: "/\(runningPath)")
            let title = resolvedStorage.flatMap { index.entry(forPath: $0)?.title }
                ?? WorkspacePath.displayName(for: "\(runningPath)/README.md")
            titles.append(title)
        }
        return titles.isEmpty ? nil : titles.joined(separator: " › ")
    }
}

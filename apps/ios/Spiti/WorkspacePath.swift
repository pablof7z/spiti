import Foundation
import NotesPeer

/// Single-source-of-truth logical path lookup table computed once in O(N) via `LogicalPathResolver`.
struct LogicalPathCatalog {
    struct Entry {
        let storagePath: String
        let logicalPath: String
        let companionDir: String
        let isFolderReadme: Bool
    }

    private final class LinkResolutionCache: @unchecked Sendable {
        private struct Key: Hashable {
            let rawTarget: String
            let sourceStoragePath: String
        }

        private let lock = NSLock()
        private var values: [Key: ResolvedWorkspaceLink?] = [:]

        func getOrCompute(
            rawTarget: String,
            from sourceStoragePath: String,
            compute: () -> ResolvedWorkspaceLink?
        ) -> ResolvedWorkspaceLink? {
            let key = Key(rawTarget: rawTarget, sourceStoragePath: sourceStoragePath)
            if let cached = lock.withLock({ values[key] }) {
                return cached
            }
            let result = compute()
            lock.withLock {
                values[key] = result
            }
            return result
        }
    }

    static let empty = LogicalPathCatalog(storagePaths: [], assetPaths: [])

    let storagePaths: [String]
    let assetPaths: [String]
    private let resolver: LogicalPathResolver?
    private let byLowerStorage: [String: Entry]
    private let storageByLowerLogical: [String: String]
    private let linkCache = LinkResolutionCache()

    init(storagePaths: [String], assetPaths: [String] = []) {
        self.storagePaths = storagePaths
        self.assetPaths = assetPaths
        if storagePaths.isEmpty && assetPaths.isEmpty {
            self.resolver = nil
            self.byLowerStorage = [:]
            self.storageByLowerLogical = [:]
            return
        }
        let resolver = LogicalPathResolver(
            existingStoragePaths: storagePaths,
            existingAssetPaths: assetPaths
        )
        self.resolver = resolver
        let mappings = resolver.mappings()
        var byStorage: [String: Entry] = [:]
        var byLogical: [String: String] = [:]
        byStorage.reserveCapacity(mappings.count)
        byLogical.reserveCapacity(mappings.count)
        for m in mappings {
            let entry = Entry(
                storagePath: m.storagePath,
                logicalPath: m.logicalPath,
                companionDir: m.companionDir,
                isFolderReadme: m.isFolderReadme
            )
            byStorage[m.storagePath.lowercased()] = entry
            byLogical[logicalPathComparisonKey(path: m.logicalPath)] = m.storagePath
        }
        self.byLowerStorage = byStorage
        self.storageByLowerLogical = byLogical
    }

    func entry(forStorage storagePath: String) -> Entry? {
        byLowerStorage[storagePath.lowercased()]
    }

    func logicalPath(forStorage storagePath: String) -> String {
        if let entry = byLowerStorage[storagePath.lowercased()] {
            return entry.logicalPath
        }
        if let resolver {
            if let resolved = resolver.logicalPathForStorage(storagePath: storagePath) {
                return resolved
            }
        }
        if let resolved = logicalPathForStorage(storagePath: storagePath, existingStoragePaths: [storagePath]) {
            return resolved
        }
        return "/" + storagePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    func canonicalLogicalPath(forStorage storagePath: String) -> CanonicalLogicalPath {
        CanonicalLogicalPath(logicalPath(forStorage: storagePath))
    }

    func containingDirectory(forStorage path: String) -> CanonicalLogicalPath? {
        guard !path.isEmpty else { return nil }
        return logicalParentPath(logicalPath: logicalPath(forStorage: path)).map(CanonicalLogicalPath.init)
    }

    func scope(forStorageDirectory directory: String) -> CanonicalLogicalPath {
        CanonicalLogicalPath(directory)
    }

    struct ResolvedScope {
        private struct DirectoryPrefix {
            let key: String
            let depth: Int

            init(_ path: String) {
                key = path.isEmpty ? "" : logicalPathComparisonKey(path: path) + "/"
                depth = path.split(separator: "/").count
            }

            func relativePath(_ path: String) -> Substring? {
                if key.isEmpty { return path[...] }
                guard logicalPathComparisonKey(path: path).hasPrefix(key) else { return nil }
                var suffix = path[...]
                for _ in 0..<depth {
                    guard let separator = suffix.firstIndex(of: "/") else { return nil }
                    suffix = suffix[suffix.index(after: separator)...]
                }
                return suffix
            }
        }

        let directory: String
        let ownerPath: String?
        private let storagePrefix: DirectoryPrefix
        private let logicalPrefix: DirectoryPrefix

        init(scope: CanonicalLogicalPath, directory: String, ownerPath: String?) {
            self.directory = directory
            self.ownerPath = ownerPath
            storagePrefix = DirectoryPrefix(directory)
            logicalPrefix = DirectoryPrefix(scope.relativeDirectoryPath)
        }

        func contains(storagePath: String, includingOwner: Bool = false) -> Bool {
            if includingOwner, let ownerPath,
               logicalPathComparisonKey(path: storagePath) == logicalPathComparisonKey(path: ownerPath) {
                return true
            }
            return relativeStoragePath(storagePath) != nil
        }

        func relativeStoragePath(_ path: String) -> Substring? {
            storagePrefix.relativePath(path)
        }

        fileprivate func relativeLogicalDisplayPath(_ path: String) -> Substring? {
            logicalPrefix.relativePath(path)
        }
    }

    func resolveScope(forStorageOwner ownerPath: String) -> ResolvedScope {
        ResolvedScope(scope: canonicalLogicalPath(forStorage: ownerPath), directory: companionDirectory(forStorage: ownerPath), ownerPath: ownerPath)
    }

    func resolveScope(_ scope: CanonicalLogicalPath) -> ResolvedScope {
        let ownerPath = resolveStoragePath(for: scope)
        guard !scope.isRoot else { return ResolvedScope(scope: scope, directory: "", ownerPath: ownerPath) }
        if let ownerPath {
            let directory = companionDirectory(forStorage: ownerPath)
            if !directory.isEmpty { return ResolvedScope(scope: scope, directory: directory, ownerPath: ownerPath) }
        }
        let directory = existingFolderDirectory(for: scope) ?? scope.relativeDirectoryPath
        return ResolvedScope(scope: scope, directory: directory, ownerPath: ownerPath)
    }

    func scopeAncestors(forStorageDirectory directory: String) -> [(directory: String, scope: CanonicalLogicalPath)] {
        var current = directory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var ancestors: [(directory: String, scope: CanonicalLogicalPath)] = []
        while !current.isEmpty {
            ancestors.append((current, scope(forStorageDirectory: current)))
            current = WorkspacePath.parentDirectory(of: current)
        }
        return Array(ancestors.reversed())
    }

    func existingFolderDirectory(
        for scope: CanonicalLogicalPath,
        including acceptsPath: (String) -> Bool = { _ in true }
    ) -> String? {
        guard !scope.isRoot else { return nil }
        let expected = ResolvedScope(scope: scope, directory: scope.relativeDirectoryPath, ownerPath: nil)
        for path in storagePaths {
            if let suffix = expected.relativeStoragePath(path), acceptsPath(path) {
                return String(path[..<suffix.startIndex].dropLast())
            }
        }
        return nil
    }

    func displayPath(forStorage storagePath: String, relativeTo scope: ResolvedScope?) -> String {
        let logical = logicalPath(forStorage: storagePath)
        if logical == "/" { return logical }
        let display = String(logical.dropFirst())
        return scope?.relativeLogicalDisplayPath(display).map(String.init) ?? display
    }

    func storageDirectory(for scope: CanonicalLogicalPath) -> String {
        resolveScope(scope).directory
    }

    func displayLogicalPath(for scope: CanonicalLogicalPath) -> String {
        if let storage = resolveStoragePath(for: scope) { return logicalPath(forStorage: storage) }
        return casedScope(for: scope)
    }

    func directoryLeaf(for scope: CanonicalLogicalPath) -> String {
        storageDirectory(for: scope).split(separator: "/").last.map(String.init) ?? ""
    }

    func casedScope(for scope: CanonicalLogicalPath) -> String {
        "/" + storageDirectory(for: scope)
    }

    func hasDescendant(of scopePath: String) -> Bool {
        guard let scope = folderSettingsScopeKey(scopePath: scopePath) else { return false }
        let prefix = scope == "/" ? scope : scope + "/"
        return byLowerStorage.values.contains { entry in
            guard let key = folderSettingsScopeKey(scopePath: entry.logicalPath) else { return false }
            return key != scope && key.utf8.starts(with: prefix.utf8)
        }
    }

    func companionDirectory(forStorage storagePath: String) -> String {
        if let entry = byLowerStorage[storagePath.lowercased()] {
            return entry.companionDir
        }
        let logical = logicalPath(forStorage: storagePath)
        return logical == "/" ? "" : String(logical.dropFirst())
    }

    func isRoot(storagePath: String) -> Bool {
        logicalPath(forStorage: storagePath) == WorkspacePath.rootLogicalPath
    }

    func isFolderReadme(forStorage storagePath: String) -> Bool {
        if let entry = byLowerStorage[storagePath.lowercased()] {
            return entry.isFolderReadme
        }
        return WorkspacePath.isReadme(storagePath)
    }

    func resolveStoragePath(for path: CanonicalLogicalPath) -> String? {
        resolveStoragePath(forLogical: path.rawValue)
    }

    func resolveStoragePath(forLogical rawLogical: String) -> String? {
        let trimmed = rawLogical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let inner = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let normalized = inner.isEmpty ? "/" : "/\(inner)"
        if let hit = storageByLowerLogical[logicalPathComparisonKey(path: normalized)] {
            return hit
        }
        if let resolver {
            return resolver.resolveLogicalNotePath(logicalPath: normalized)
        }
        return resolveLogicalNotePath(logicalPath: normalized, existingStoragePaths: storagePaths)
    }

    func resolveWorkspaceLink(_ rawTarget: String, from sourceStoragePath: String) -> ResolvedWorkspaceLink? {
        linkCache.getOrCompute(rawTarget: rawTarget, from: sourceStoragePath) {
            if let resolver {
                return resolver.resolveWorkspaceLink(
                    rawTarget: rawTarget,
                    fromStoragePath: sourceStoragePath
                )
            }
            return NotesPeer.resolveWorkspaceLink(
                rawTarget: rawTarget,
                fromStoragePath: sourceStoragePath,
                existingStoragePaths: storagePaths,
                existingAssetPaths: assetPaths
            )
        }
    }

    func resolveNoteLink(_ rawTarget: String, from sourceStoragePath: String) -> String? {
        guard case .note(let storagePath) = resolveWorkspaceLink(rawTarget, from: sourceStoragePath) else {
            return nil
        }
        return storagePath
    }

    func resolveEmbedAsset(_ rawTarget: String, from sourceStoragePath: String) -> String? {
        if let resolver {
            return resolver.resolveEmbedAsset(
                rawTarget: rawTarget,
                fromStoragePath: sourceStoragePath
            )
        }
        let temp = LogicalPathResolver(
            existingStoragePaths: storagePaths,
            existingAssetPaths: assetPaths
        )
        return temp.resolveEmbedAsset(
            rawTarget: rawTarget,
            fromStoragePath: sourceStoragePath
        )
    }
}

enum WorkspacePath {
    static let rootLogicalPath = "/"
    static let rootStoragePath = "README.md"
    static let blankBrowserURLString = "about:blank"
    static let blankBrowserURL = URL(string: blankBrowserURLString)!

    static func isRoot(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == rootLogicalPath {
            return true
        }
        return trimmed.caseInsensitiveCompare(rootStoragePath) == .orderedSame
    }

    static func normalize(_ input: String) -> String? {
        normalizeNotePath(path: input)
    }

    static func normalizeAsset(_ input: String) -> String? {
        normalizeAssetPath(path: input)
    }

    static func attachmentKind(for path: String) -> PeerAttachmentKind {
        classifyAttachmentKind(path: path)
    }

    static func markdownDestination(for relativePath: String) -> String {
        formatMarkdownDestination(relativePath: relativePath)
    }

    fileprivate static func isReadme(_ path: String) -> Bool {
        let last = path.split(separator: "/").last.map(String.init) ?? path
        return last.caseInsensitiveCompare("README.md") == .orderedSame
    }

    static func isRelativeFilterPath(_ operand: String) -> Bool {
        isExplicitRelativePath(reference: operand)
    }

    static func bindFilterPath(_ operand: String, directory: CanonicalLogicalPath?) throws -> String {
        guard isRelativeFilterPath(operand) else { return operand }
        let path = operand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let directory, let resolved = bindRelativeLogicalPath(reference: path, base: directory.rawValue) else {
            throw ViewQueryError.invalid("Could not resolve the relative path ‘\(path)’.")
        }
        return resolved
    }

    static func parentDirectory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    static func isExternalURL(_ target: String) -> Bool {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else { return false }
        let scheme = trimmed[..<colon].lowercased()
        return ["http", "https", "mailto", "tel", "sms", "household-member", "spiti", "tts29"].contains(scheme)
    }

    /// Returns a validated `http` or `https` URL with a non-empty host.
    /// Rejects non-web schemes (`file:`, `mailto:`, `tel:`, `sms:`, `spiti:`, `javascript:`, `data:`) and malformed strings.
    static func webURL(from target: String) -> URL? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    static func isBlankBrowserURL(_ url: URL) -> Bool {
        url.absoluteString.caseInsensitiveCompare(blankBrowserURLString) == .orderedSame
    }

    static func isBlankBrowserURLString(_ target: String) -> Bool {
        target.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(blankBrowserURLString) == .orderedSame
    }

    /// Returns a valid `http`/`https` URL or the sentinel `about:blank` URL for an open browser tab awaiting user input.
    static func browserPaneURL(from target: String) -> URL? {
        if isBlankBrowserURLString(target) {
            return blankBrowserURL
        }
        return webURL(from: target)
    }

    /// Parses user-typed location bar input into a navigable `http` or `https` URL.
    /// Prepends `http://` for local hosts (`localhost`, `127.0.0.1`, `[::1]`, `*.local`)
    /// and `https://` for other host-like inputs without an explicit scheme.
    /// Rejects non-web schemes and inputs containing whitespace.
    static func navigableWebURL(from input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return nil
        }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return webURL(from: trimmed)
        }

        // Reject any other explicit scheme (e.g., file://, ftp://, spiti://, javascript:, data:, mailto:).
        if trimmed.contains("://") {
            return nil
        }
        if let colonIndex = trimmed.firstIndex(of: ":") {
            let prefix = String(trimmed[..<colonIndex]).lowercased()
            let disallowedBareSchemes: Set<String> = [
                "file", "javascript", "data", "mailto", "tel", "sms",
                "about", "blob", "spiti", "household-member", "ftp", "ssh",
            ]
            if disallowedBareSchemes.contains(prefix) {
                return nil
            }
        }

        let authorityEnd = trimmed.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? trimmed.endIndex
        let authority = String(trimmed[..<authorityEnd]).lowercased()
        let hostWithoutPort: String = {
            if authority.hasPrefix("["), let closeBracket = authority.firstIndex(of: "]") {
                return String(authority[...closeBracket])
            }
            if let colon = authority.firstIndex(of: ":") {
                return String(authority[..<colon])
            }
            return authority
        }()

        let isLocalHost = hostWithoutPort == "localhost"
            || hostWithoutPort == "127.0.0.1"
            || hostWithoutPort == "[::1]"
            || hostWithoutPort.hasSuffix(".local")
        let defaultScheme = isLocalHost ? "http://" : "https://"

        guard let candidate = webURL(from: "\(defaultScheme)\(trimmed)") else {
            return nil
        }
        let host = (candidate.host ?? "").lowercased()
        let hasDot = host.contains(".")
        let hasPort = candidate.port != nil
        guard isLocalHost || hasDot || hasPort else {
            return nil
        }
        return candidate
    }

    static func displayHost(for url: URL) -> String {
        guard let host = url.host, !host.isEmpty else {
            return url.absoluteString
        }
        if host.lowercased().hasPrefix("www."), host.count > 4 {
            return String(host.dropFirst(4))
        }
        return host
    }

    static func relativeLink(from sourcePath: String, to targetPath: String) -> String {
        let baseParts = parentDirectory(of: sourcePath).split(separator: "/").map(String.init)
        let targetParts = targetPath.split(separator: "/").map(String.init)
        var common = 0
        while common < baseParts.count && common < targetParts.count - 1 && baseParts[common] == targetParts[common] {
            common += 1
        }
        let ups = Array(repeating: "..", count: baseParts.count - common)
        let downs = Array(targetParts[common...])
        return (ups + downs).joined(separator: "/")
    }

    static func slugify(_ input: String) -> String {
        let folded = input
            .folding(options: [.diacriticInsensitive], locale: .current)
            .lowercased()
        var result = ""
        var previousDash = false
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                result.unicodeScalars.append(scalar)
                previousDash = false
            } else if !previousDash && !result.isEmpty {
                result.append("-")
                previousDash = true
            }
        }
        while result.hasSuffix("-") { result.removeLast() }
        let trimmed = String(result.prefix(64))
        return trimmed.isEmpty ? "note" : trimmed
    }

    private static let leadingISODatePattern = try! NSRegularExpression(
        pattern: #"^(\d{4}-\d{2}(?:-\d{2})?)(?:[-_]+(.*))?$"#
    )

    static func displayName(for path: String) -> String {
        if isRoot(path) {
            return "Notes"
        }
        let parts = path.split(separator: "/").map(String.init)
        let stem: String
        if isReadme(path), parts.count >= 2 {
            stem = parts[parts.count - 2]
        } else {
            let last = parts.last ?? path
            stem = last.lowercased().hasSuffix(".md") ? String(last.dropLast(3)) : last
        }
        return formatDisplayStem(stem)
    }

    /// Formats a directory/logical path segment for display without stripping a literal `.md` suffix
    /// (e.g. `"projects/workout.md"` -> `"Workout.md"`).
    static func displayName(forDirectory directory: String) -> String {
        let trimmed = directory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return "Notes" }
        let segment = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        return formatDisplayStem(segment)
    }

    private static func formatDisplayStem(_ stem: String) -> String {
        let nsStem = stem as NSString
        if let match = leadingISODatePattern.firstMatch(in: stem, range: NSRange(location: 0, length: nsStem.length)) {
            let datePart = nsStem.substring(with: match.range(at: 1))
            let restRange = match.range(at: 2)
            if restRange.location == NSNotFound || restRange.length == 0 {
                return datePart
            }
            let rest = nsStem.substring(with: restRange)
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "_", with: " ")
                .trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? datePart : "\(datePart) \(rest)"
        }
        let spaced = stem.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        guard let first = spaced.first else { return "Untitled" }
        return first.uppercased() + spaced.dropFirst()
    }

    /// Basename including extension (e.g. `projects/untitled.md` -> `untitled.md`).
    static func fileName(for path: String) -> String {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return rootStoragePath }
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }

    /// Logical parent container directory (e.g. `trips/athens/hotels.md` -> `"trips/athens"`,
    /// `trips/README.md` -> `""`, `README.md` -> `""`).
    static func parentContainerDirectory(for path: String, in catalog: LogicalPathCatalog) -> String {
        catalog.containingDirectory(forStorage: path)?.relativeDirectoryPath ?? ""
    }

    static func fileStem(for path: String, in catalog: LogicalPathCatalog) -> String {
        let logical = catalog.logicalPath(forStorage: path)
        if logical == "/" {
            return "README"
        }
        return logical.split(separator: "/").last.map(String.init) ?? String(logical.dropFirst())
    }

    static func storageNotePath(inDirectory directory: String, slug: String) -> String {
        directory.isEmpty ? "\(slug).md" : "\(directory)/\(slug).md"
    }

    static func proposeChildPath(
        for label: String,
        from parentPath: String,
        existingPaths: Set<String>,
        in catalog: LogicalPathCatalog
    ) -> String {
        let slug = slugify(label)
        let dir = catalog.companionDirectory(forStorage: parentPath)
        return availableNotePath(inDirectory: dir, slug: slug, existingPaths: existingPaths)
    }

    static func availableNotePath(inDirectory directory: String, slug: String, existingPaths: some Sequence<String>) -> String {
        let lowerExisting = Set(existingPaths.map { $0.lowercased() })
        var path = storageNotePath(inDirectory: directory, slug: slug)
        var suffix = 2
        while lowerExisting.contains(path.lowercased()) {
            path = storageNotePath(inDirectory: directory, slug: "\(slug)-\(suffix)")
            suffix += 1
        }
        return path
    }
}

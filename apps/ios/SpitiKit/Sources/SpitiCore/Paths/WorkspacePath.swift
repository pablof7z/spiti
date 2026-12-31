import Foundation
import NotesPeer

/// Single-source-of-truth logical path lookup table computed once in O(N) via `LogicalPathResolver`.
public struct LogicalPathCatalog {
    public struct Entry {
        public let storagePath: String
        public let logicalPath: String
        public let companionDir: String
        public let canonicalLogicalPath: CanonicalLogicalPath

        public init(
            storagePath: String,
            logicalPath: String,
            companionDir: String,
            canonicalLogicalPath: CanonicalLogicalPath
        ) {
            self.storagePath = storagePath
            self.logicalPath = logicalPath
            self.companionDir = companionDir
            self.canonicalLogicalPath = canonicalLogicalPath
        }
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

    public static let empty = LogicalPathCatalog(storagePaths: [], assetPaths: [])

    public let storagePaths: [String]
    public let assetPaths: [String]
    private let resolver: LogicalPathResolver
    private let byExactStorage: [String: Entry]
    private let byLowerStorage: [String: Entry]
    private let storageByLowerLogical: [String: String]
    private let populatedDirectories: Set<String>
    private let linkCache = LinkResolutionCache()

    public init(snapshotMappings: [LogicalPathMapping]) throws {
        storagePaths = snapshotMappings.map(\.storagePath)
        assetPaths = []
        resolver = try LogicalPathResolver.fromMappings(mappings: snapshotMappings)
        (byExactStorage, byLowerStorage, storageByLowerLogical, populatedDirectories) = Self.lookupTables(snapshotMappings)
    }

    public init(storagePaths: [String], assetPaths: [String] = []) {
        self.storagePaths = storagePaths
        self.assetPaths = assetPaths
        let resolver = LogicalPathResolver(
            existingStoragePaths: storagePaths,
            existingAssetPaths: assetPaths
        )
        self.resolver = resolver
        (byExactStorage, byLowerStorage, storageByLowerLogical, populatedDirectories) = Self.lookupTables(resolver.mappings())
    }

    private static func lookupTables(_ mappings: [LogicalPathMapping]) -> ([String: Entry], [String: Entry], [String: String], Set<String>) {
        var byExact: [String: Entry] = [:]
        var byStorage: [String: Entry] = [:]
        var byLogical: [String: String] = [:]
        var populatedDirs = Set<String>()
        byExact.reserveCapacity(mappings.count)
        byLogical.reserveCapacity(mappings.count)
        byStorage.reserveCapacity(mappings.count)
        for m in mappings {
            let canonical = CanonicalLogicalPath(catalogIdentity: m.logicalPath) ?? CanonicalLogicalPath(m.logicalPath)
            let entry = Entry(
                storagePath: m.storagePath,
                logicalPath: m.logicalPath,
                companionDir: m.companionDir,
                canonicalLogicalPath: canonical
            )
            byExact[m.storagePath] = entry
            byStorage[logicalPathComparisonKey(path: m.storagePath)] = entry
            byLogical[m.logicalPath.lowercased()] = m.storagePath
            var dir = WorkspacePath.parentDirectory(of: m.storagePath)
            while !dir.isEmpty {
                let folded = logicalPathComparisonKey(path: dir)
                if !populatedDirs.insert(folded).inserted { break }
                dir = WorkspacePath.parentDirectory(of: dir)
            }
        }
        return (byExact, byStorage, byLogical, populatedDirs)
    }

    public func hasChildren(forStorage storagePath: String) -> Bool {
        let dir = companionDirectory(forStorage: storagePath)
        guard !dir.isEmpty else { return false }
        return populatedDirectories.contains(logicalPathComparisonKey(path: dir))
    }

    public func entry(forStorage storagePath: String) -> Entry? {
        if let exact = byExactStorage[storagePath] {
            return exact
        }
        return byLowerStorage[logicalPathComparisonKey(path: storagePath)]
    }

    public func logicalPath(forStorage storagePath: String) -> String {
        if let entry = entry(forStorage: storagePath) {
            return entry.logicalPath
        }
        if let resolved = resolver.logicalPathForStorage(storagePath: storagePath) {
            return resolved
        }
        return "/" + storagePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    public func canonicalLogicalPath(forStorage storagePath: String) -> CanonicalLogicalPath {
        if let entry = entry(forStorage: storagePath) {
            return entry.canonicalLogicalPath
        }
        let identity = logicalPath(forStorage: storagePath)
        return CanonicalLogicalPath(catalogIdentity: identity) ?? CanonicalLogicalPath(identity)
    }

    public func containingDirectory(forStorage path: String) -> CanonicalLogicalPath? {
        guard !path.isEmpty else { return nil }
        return logicalParentPath(logicalPath: logicalPath(forStorage: path)).map { CanonicalLogicalPath($0) }
    }

    public func scope(forStorageDirectory directory: String) -> CanonicalLogicalPath {
        CanonicalLogicalPath(storageDirectory: directory)
    }

    public struct ResolvedScope {
        public let directory: String
        public let ownerPath: String?
        private let storagePrefix: WorkspaceScopePrefix
        private let logicalPrefix: WorkspaceScopePrefix

        public init(scope: CanonicalLogicalPath, directory: String, ownerPath: String?) {
            self.directory = directory
            self.ownerPath = ownerPath
            storagePrefix = WorkspaceScopePrefix(directory: directory)
            logicalPrefix = WorkspaceScopePrefix(directory: scope.authoredPath)
        }

        public func contains(storagePath: String, includingOwner: Bool = false) -> Bool {
            if includingOwner, let ownerPath,
               logicalPathComparisonKey(path: storagePath) == logicalPathComparisonKey(path: ownerPath) {
                return true
            }
            return relativeStoragePath(storagePath) != nil
        }

        public func relativeStoragePath(_ path: String) -> String? {
            storagePrefix.relativePath(path: path)
        }

        fileprivate func relativeLogicalDisplayPath(_ path: String) -> String? {
            logicalPrefix.relativePath(path: path)
        }
    }

    public func resolveScope(forStorageOwner ownerPath: String) -> ResolvedScope {
        ResolvedScope(scope: canonicalLogicalPath(forStorage: ownerPath), directory: companionDirectory(forStorage: ownerPath), ownerPath: ownerPath)
    }

    public func resolveScope(_ scope: CanonicalLogicalPath) -> ResolvedScope? {
        guard let location = scopeLocation(scope) else { return nil }
        return ResolvedScope(scope: scope, directory: location.directory, ownerPath: location.ownerStoragePath)
    }

    public func scopeLocation(_ scope: CanonicalLogicalPath) -> WorkspaceScopeLocation? {
        resolver.resolveScope(logicalPath: scope.authoredPath)
    }

    public func hasExistingScope(_ scope: CanonicalLogicalPath) -> Bool {
        resolver.hasExistingScope(logicalPath: scope.authoredPath)
    }

    public func resolveActionDirectory(target: String, relativeTo anchor: CanonicalLogicalPath) -> String? {
        resolver.resolveActionDirectory(anchor: anchor.authoredPath, target: target)
    }

    public func scopeAncestors(forStorageDirectory directory: String) -> [(directory: String, scope: CanonicalLogicalPath)] {
        var current = directory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var ancestors: [(directory: String, scope: CanonicalLogicalPath)] = []
        while !current.isEmpty {
            ancestors.append((current, scope(forStorageDirectory: current)))
            current = WorkspacePath.parentDirectory(of: current)
        }
        return Array(ancestors.reversed())
    }

    public func existingFolderDirectory(
        for scope: CanonicalLogicalPath,
        including acceptsPath: ((String) -> Bool)? = nil
    ) -> String? {
        resolver.existingScopeFolder(
            logicalPath: scope.authoredPath,
            eligibleStoragePaths: acceptsPath.map { storagePaths.filter($0) }
        )
    }

    public func displayPath(forStorage storagePath: String, relativeTo scope: ResolvedScope?) -> String {
        let logical = logicalPath(forStorage: storagePath)
        if logical == "/" { return logical }
        let display = String(logical.dropFirst())
        return scope?.relativeLogicalDisplayPath(display) ?? display
    }

    public func storageDirectory(for scope: CanonicalLogicalPath) -> String? {
        resolveScope(scope)?.directory
    }

    public func displayLogicalPath(for scope: CanonicalLogicalPath) -> String {
        if let storage = resolveStoragePath(for: scope) { return logicalPath(forStorage: storage) }
        return casedScope(for: scope)
    }

    public func casedScope(for scope: CanonicalLogicalPath) -> String {
        storageDirectory(for: scope).map { "/" + $0 } ?? scope.authoredPath
    }

    public func companionDirectory(forStorage storagePath: String) -> String {
        if let entry = entry(forStorage: storagePath) {
            return entry.companionDir
        }
        let logical = logicalPath(forStorage: storagePath)
        return logical == "/" ? "" : String(logical.dropFirst())
    }

    public func resolveStoragePath(for path: CanonicalLogicalPath) -> String? {
        resolver.resolveCatalogIdentity(authoredPath: path.authoredPath)
    }

    public func resolveStoragePath(forLogical rawLogical: String) -> String? {
        let trimmed = rawLogical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let inner = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let normalized = inner.isEmpty ? "/" : "/\(inner)"
        if let hit = storageByLowerLogical[normalized.lowercased()] {
            return hit
        }
        return resolver.resolveLogicalNotePath(logicalPath: normalized)
    }

    public func resolveForWrite(logicalPath: String) -> FfiWritePathResolution {
        resolver.resolveForWrite(logicalPath: logicalPath)
    }

    public func resolveWorkspaceLink(_ rawTarget: String, from sourceStoragePath: String) -> ResolvedWorkspaceLink? {
        linkCache.getOrCompute(rawTarget: rawTarget, from: sourceStoragePath) {
            resolver.resolveWorkspaceLink(
                rawTarget: rawTarget,
                fromStoragePath: sourceStoragePath
            )
        }
    }

    public func resolveNoteLink(_ rawTarget: String, from sourceStoragePath: String) -> String? {
        guard case .note(let storagePath) = resolveWorkspaceLink(rawTarget, from: sourceStoragePath) else {
            return nil
        }
        return storagePath
    }

    public func resolveChecklistLink(_ rawTarget: String, from sourceStoragePath: String) -> String? {
        if let direct = resolveNoteLink(rawTarget, from: sourceStoragePath),
           entry(forStorage: direct) != nil {
            return direct
        }
        guard !rawTarget.contains("/") else { return nil }
        let companionDir = companionDirectory(forStorage: sourceStoragePath)
        guard !companionDir.isEmpty else { return nil }
        let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = trimmed.lowercased().hasSuffix(".md") ? String(trimmed.dropLast(3)) : trimmed
        return resolveStoragePath(forLogical: "/\(companionDir)/\(stem)")
    }

    public func resolveEmbedAsset(_ rawTarget: String, from sourceStoragePath: String) -> String? {
        resolver.resolveEmbedAsset(
            rawTarget: rawTarget,
            fromStoragePath: sourceStoragePath
        )
    }
}

public struct WorkspaceWebAddress: Equatable {
    public static let blank = WorkspaceWebAddress(url: WorkspacePath.blankBrowserURL)

    public let url: URL

    fileprivate init(url: URL) {
        self.url = url
    }
}

public enum OpenableWorkspaceAddress {
    case web(WorkspaceWebAddress)
    case external(URL)

    private static let registeredAppSchemes: Set<String> = {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        return Set(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() })
    }()

    public static func isRegisteredAppScheme(_ scheme: String) -> Bool {
        registeredAppSchemes.contains(scheme.lowercased())
    }

    public static func hasReservedScheme(_ input: String) -> Bool {
        guard let colon = input.firstIndex(of: ":") else { return false }
        let scheme = input[..<colon].lowercased()
        switch scheme {
        case "http", "https", "mailto", "tel", "sms", "ftp", "ssh":
            return true
        default:
            return isRegisteredAppScheme(scheme) || workspaceLinkHasDocumentLocalScheme(target: input)
        }
    }

    public static func parse(_ input: String) -> Self? {
        guard let address = workspaceLinkOpenableUri(target: input),
              let url = URL(string: address) else { return nil }
        switch url.scheme?.lowercased() {
        case "http", "https":
            return .web(WorkspaceWebAddress(url: url))
        default:
            return .external(url)
        }
    }

    public static func isLocalWebHost(_ host: String) -> Bool {
        host == "localhost" || host == "127.0.0.1" || host == "::1" ||
            host == "[::1]" || host.hasSuffix(".local")
    }

    public static func bareWebAddress(from input: String) -> WorkspaceWebAddress? {
        guard !input.isEmpty, !input.contains("://"),
              input != ".", input != "..",
              !input.hasPrefix("./"), !input.hasPrefix("../"),
              input.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !hasReservedScheme(input) else {
            return nil
        }
        let authority = input.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        let bareHost = authority.hasPrefix("[")
            ? authority.prefix(through: authority.firstIndex(of: "]") ?? authority.startIndex).lowercased()
            : authority.prefix { $0 != ":" }.lowercased()
        let isLocalHost = isLocalWebHost(bareHost)
        let scheme = isLocalHost ? "http" : "https"
        guard case .web(let candidate) = parse("\(scheme)://\(input)"),
              candidate.url.user == nil, let host = candidate.url.host,
              isLocalHost || host.contains(".") || candidate.url.port != nil else {
            return nil
        }
        if !isLocalHost {
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            guard labels.allSatisfy({ !$0.isEmpty }),
                  labels.last?.lowercased() != "md" else {
                return nil
            }
        }
        return candidate
    }
}

public enum WorkspacePath {
    public static let rootLogicalPath = "/"
    public static let blankBrowserURLString = "about:blank"
    public static let blankBrowserURL = URL(string: blankBrowserURLString)!

    public struct DeepLinkReference {
        public let path: String
        public let isRoot: Bool
        public let isStorageRelative: Bool

        public init?(_ rawPath: String) {
            let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return nil }
            self.path = path
            isRoot = path.allSatisfy { $0 == "/" }
            isStorageRelative = !path.hasPrefix("/")
        }

        public var draftStoragePath: String? {
            isStorageRelative ? WorkspacePath.normalize(path) : nil
        }
    }

    public static func normalize(_ input: String) -> String? {
        normalizeNotePath(path: input)
    }

    public static func normalizeAsset(_ input: String) -> String? {
        normalizeAssetPath(path: input)
    }

    public static func attachmentKind(for path: String) -> PeerAttachmentKind {
        classifyAttachmentKind(path: path)
    }

    public static func markdownDestination(for relativePath: String) -> String {
        formatMarkdownDestination(relativePath: relativePath)
    }

    public static func isRelativeFilterPath(_ operand: String) -> Bool {
        isExplicitRelativePath(reference: operand)
    }

    public static func bindFilterPath(_ operand: String, directory: CanonicalLogicalPath?) throws -> String {
        guard isRelativeFilterPath(operand) else { return operand }
        let path = operand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let directory, let resolved = bindRelativeLogicalPath(reference: path, base: directory.rawValue) else {
            throw ViewQueryError.invalid("Could not resolve the relative path ‘\(path)’.")
        }
        return resolved
    }

    public static func parentDirectory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    public static func isExternalURL(_ target: String) -> Bool {
        target.contains(":") && isExternalUrl(target: target)
    }

    /// Returns an absolute HTTP(S) URL for a browser pane.
    public static func webURL(from target: String) -> URL? {
        guard case .web(let address) = OpenableWorkspaceAddress.parse(target) else { return nil }
        return address.url
    }

    public static func isBlankBrowserURL(_ url: URL) -> Bool {
        url.absoluteString.caseInsensitiveCompare(blankBrowserURLString) == .orderedSame
    }

    public static func isBlankBrowserURLString(_ target: String) -> Bool {
        target.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(blankBrowserURLString) == .orderedSame
    }

    /// Returns a valid `http`/`https` URL or the sentinel `about:blank` URL for an open browser tab awaiting user input.
    public static func browserPaneURL(from target: String) -> URL? {
        if isBlankBrowserURLString(target) {
            return blankBrowserURL
        }
        return webURL(from: target)
    }

    /// Parses user-typed browser location input, including a bare host and port.
    public static func navigableWebURL(from input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return webURL(from: trimmed) ?? OpenableWorkspaceAddress.bareWebAddress(from: trimmed)?.url
    }

    public static func displayHost(for url: URL) -> String {
        guard let host = url.host, !host.isEmpty else {
            return url.absoluteString
        }
        if host.lowercased().hasPrefix("www."), host.count > 4 {
            return String(host.dropFirst(4))
        }
        return host
    }

    public static func relativeLink(from sourcePath: String, to targetPath: String) -> String {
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

    public static func slugify(_ input: String) -> String {
        suggestedNoteSlug(title: input, fallbackName: "note")
    }

    private static let leadingISODatePattern = try! NSRegularExpression(
        pattern: #"^(\d{4}-\d{2}(?:-\d{2})?)(?:[-_]+(.*))?$"#
    )

    public static func displayName(for path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == rootLogicalPath {
            return "Notes"
        }
        let parts = trimmed.split(separator: "/").map(String.init)
        let last = parts.last ?? trimmed
        let stem = last.lowercased().hasSuffix(".md") ? String(last.dropLast(3)) : last
        return formatDisplayStem(stem)
    }

    /// Formats a directory/logical path segment for display without stripping a literal `.md` suffix
    /// (e.g. `"projects/workout.md"` -> `"Workout.md"`).
    public static func displayName(forDirectory directory: String) -> String {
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
    public static func fileName(for path: String) -> String {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return "" }
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }

    /// Logical parent container directory (e.g. `trips/athens/hotels.md` -> `"trips/athens"`).
    public static func parentContainerDirectory(for path: String, in catalog: LogicalPathCatalog) -> String {
        catalog.containingDirectory(forStorage: path)?.relativeDirectoryPath ?? ""
    }

    public static func fileStem(for path: String, in catalog: LogicalPathCatalog) -> String {
        let logical = catalog.logicalPath(forStorage: path)
        if logical == "/" {
            return ""
        }
        return logical.split(separator: "/").last.map(String.init) ?? String(logical.dropFirst())
    }

    public static func proposeChildPath(
        for label: String,
        from parentPath: String,
        existingPaths: Set<String>,
        in catalog: LogicalPathCatalog
    ) -> String {
        let slug = slugify(label)
        let dir = catalog.companionDirectory(forStorage: parentPath)
        return availableNotePath(inDirectory: dir, slug: slug, existingPaths: existingPaths)
    }

    public static func availableNotePath(inDirectory directory: String, slug: String, existingPaths: some Sequence<String>) -> String {
        availableNoteStoragePath(directory: directory, slug: slug, existingPaths: Array(existingPaths))
    }
}

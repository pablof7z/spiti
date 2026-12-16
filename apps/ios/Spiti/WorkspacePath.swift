import Foundation
import NotesPeer
import os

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

        private let lock = OSAllocatedUnfairLock()
        private var values: [Key: String?] = [:]

        func getOrCompute(
            rawTarget: String,
            from sourceStoragePath: String,
            compute: () -> String?
        ) -> String? {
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

    static let empty = LogicalPathCatalog(storagePaths: [])

    let storagePaths: [String]
    private let resolver: LogicalPathResolver?
    private let byLowerStorage: [String: Entry]
    private let storageByLowerLogical: [String: String]
    private let linkCache = LinkResolutionCache()

    init(storagePaths: [String]) {
        self.storagePaths = storagePaths
        if storagePaths.isEmpty {
            self.resolver = nil
            self.byLowerStorage = [:]
            self.storageByLowerLogical = [:]
            return
        }
        let resolver = LogicalPathResolver(existingStoragePaths: storagePaths)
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
            byLogical[m.logicalPath.lowercased()] = m.storagePath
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
        } else if let resolved = logicalPathForStorage(storagePath: storagePath, existingStoragePaths: storagePaths) {
            return resolved
        }
        return "/" + storagePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    func companionDirectory(forStorage storagePath: String) -> String {
        if let entry = byLowerStorage[storagePath.lowercased()] {
            return entry.companionDir
        }
        return WorkspacePath.companionDirectory(for: storagePath)
    }

    func isFolderReadme(forStorage storagePath: String) -> Bool {
        if let entry = byLowerStorage[storagePath.lowercased()] {
            return entry.isFolderReadme
        }
        return WorkspacePath.isReadme(storagePath)
    }

    func resolveStoragePath(forLogical rawLogical: String) -> String? {
        let trimmed = rawLogical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let inner = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let normalized = inner.isEmpty ? "/" : "/\(inner)"
        if let hit = storageByLowerLogical[normalized.lowercased()] {
            return hit
        }
        if let resolver {
            return resolver.resolveLogicalNotePath(logicalPath: normalized)
        }
        return resolveLogicalNotePath(logicalPath: normalized, existingStoragePaths: storagePaths)
    }

    func resolveMarkdownLink(_ rawTarget: String, from sourceStoragePath: String) -> String? {
        linkCache.getOrCompute(rawTarget: rawTarget, from: sourceStoragePath) {
            if let resolver {
                return resolver.resolveMarkdownLink(
                    rawTarget: rawTarget,
                    fromStoragePath: sourceStoragePath
                )
            }
            return NotesPeer.resolveMarkdownLink(
                rawTarget: rawTarget,
                fromStoragePath: sourceStoragePath,
                existingStoragePaths: []
            )
        }
    }
}

enum WorkspacePath {
    static let rootReadme = "README.md"
    static let assetsDirectory = "assets"
    static let supportedImageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "heic"]
    static let blankBrowserURLString = "about:blank"
    static let blankBrowserURL = URL(string: blankBrowserURLString)!

    static func normalize(_ input: String) -> String? {
        normalizeNotePath(path: input)
    }

    static func normalizeAsset(_ input: String) -> String? {
        normalizeAssetPath(path: input)
    }

    static func isSupportedImagePath(_ path: String) -> Bool {
        guard let dot = path.lastIndex(of: ".") else { return false }
        let ext = String(path[path.index(after: dot)...]).lowercased()
        return supportedImageExtensions.contains(ext)
    }

    static func resolveAssetLink(_ rawTarget: String, from sourcePath: String) -> String? {
        var target = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, !isExternalURL(target) else { return nil }
        if target.hasPrefix("<"), target.hasSuffix(">"), target.count >= 2 {
            target = String(target.dropFirst().dropLast())
        }
        if let hash = target.firstIndex(of: "#") {
            target = String(target[..<hash])
        }
        if let query = target.firstIndex(of: "?") {
            target = String(target[..<query])
        }
        target = target.removingPercentEncoding ?? target
        guard !target.isEmpty, !target.contains("\\"), !target.contains("\0") else { return nil }

        let isRootRelative = target.hasPrefix("/")
        var stack: [String] = isRootRelative
            ? []
            : parentDirectory(of: sourcePath).split(separator: "/").map(String.init)
        let parts = target.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for part in parts {
            if part == "." { continue }
            if part == ".." {
                guard !stack.isEmpty else { return nil }
                stack.removeLast()
            } else {
                if part.hasPrefix(".") || part.contains(":") { return nil }
                stack.append(part)
            }
        }
        guard !stack.isEmpty else { return nil }
        let joined = stack.joined(separator: "/")
        guard isSupportedImagePath(joined) else { return nil }
        return normalizeAsset(joined)
    }

    static func isReadme(_ path: String) -> Bool {
        let last = path.split(separator: "/").last.map(String.init) ?? path
        return last.caseInsensitiveCompare("README.md") == .orderedSame
    }

    static func parentDirectory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    /// Option A companion directory for child/unlinked files:
    /// - `README.md` -> `""` (workspace root)
    /// - `trips/README.md` -> `"trips"`
    /// - `project1.md` -> `"project1"` (no move/symlink required)
    /// - `trips/athens.md` -> `"trips/athens"`
    static func companionDirectory(for path: String) -> String {
        if isReadme(path) {
            return parentDirectory(of: path)
        }
        if path.lowercased().hasSuffix(".md") {
            return String(path.dropLast(3))
        }
        return path
    }

    static func isExternalURL(_ target: String) -> Bool {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else { return false }
        let scheme = trimmed[..<colon].lowercased()
        return ["http", "https", "mailto", "tel", "sms", "household-member", "spiti"].contains(scheme)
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

    static func resolveLink(_ rawTarget: String, from sourcePath: String) -> String? {
        var target = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, !isExternalURL(target) else { return nil }
        if target.hasPrefix("<"), target.hasSuffix(">"), target.count >= 2 {
            target = String(target.dropFirst().dropLast())
        }
        if let hash = target.firstIndex(of: "#") {
            target = String(target[..<hash])
        }
        if let query = target.firstIndex(of: "?") {
            target = String(target[..<query])
        }
        target = target.removingPercentEncoding ?? target
        guard !target.isEmpty, !target.contains("\\"), !target.contains("\0") else { return nil }

        let isRootRelative = target.hasPrefix("/")
        var stack: [String] = isRootRelative
            ? []
            : parentDirectory(of: sourcePath).split(separator: "/").map(String.init)

        let trailingSlash = target.hasSuffix("/")
        let parts = target.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for part in parts {
            if part == "." { continue }
            if part == ".." {
                guard !stack.isEmpty else { return nil }
                stack.removeLast()
            } else {
                if part.hasPrefix(".") || part.contains(":") { return nil }
                stack.append(part)
            }
        }

        if stack.isEmpty {
            return rootReadme
        }

        var last = stack.removeLast()
        if trailingSlash {
            last += ".md"
            stack.append(last)
        } else if !last.lowercased().hasSuffix(".md") {
            last += ".md"
            stack.append(last)
        } else {
            stack.append(last)
        }
        return normalize(stack.joined(separator: "/"))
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

    static func proposeChildPath(for label: String, from parentPath: String, existingPaths: Set<String>) -> String {
        let slug = slugify(label)
        let dir = companionDirectory(for: parentPath)
        let lowerExisting = Set(existingPaths.map { $0.lowercased() })

        func candidate(_ name: String) -> String {
            dir.isEmpty ? "\(name).md" : "\(dir)/\(name).md"
        }

        var path = candidate(slug)
        var suffix = 2
        while lowerExisting.contains(path.lowercased()) {
            path = candidate("\(slug)-\(suffix)")
            suffix += 1
        }
        return path
    }

    private static let leadingISODatePattern = try! NSRegularExpression(
        pattern: #"^(\d{4}-\d{2}(?:-\d{2})?)(?:[-_]+(.*))?$"#
    )

    static func displayName(for path: String) -> String {
        if path.caseInsensitiveCompare(rootReadme) == .orderedSame {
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

    /// Raw file stem without `.md` (or directory name for nested `README.md`) for navigation chrome.
    static func fileStem(for path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        if isReadme(path) {
            return parts.count >= 2 ? parts[parts.count - 2] : "README"
        }
        let last = parts.last ?? path
        return last.lowercased().hasSuffix(".md") ? String(last.dropLast(3)) : last
    }

    /// Basename including extension (e.g. `projects/untitled.md` -> `untitled.md`).
    static func fileName(for path: String) -> String {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return rootReadme }
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }

    /// Immediate parent directory name for the back button (e.g. `path1/a/b/c/file.md` -> `"c"`,
    /// `item1/item-1-a.md` -> `"item1"`, `item1.md` -> `nil` meaning root).
    static func parentDirectoryName(for path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        if isReadme(path) {
            // `path1/a/README.md` -> parent directory above `a` is `path1`.
            guard parts.count >= 3 else { return nil }
            return parts[parts.count - 3]
        }
        guard parts.count >= 2 else { return nil }
        return parts[parts.count - 2]
    }

    /// First path segment under the file title (e.g. `path1/a/b/c/file.md` -> `"path1"`,
    /// `item1/item-1-a.md` -> `"item1"`, `item1.md` -> `nil`).
    static func firstPathSegment(for path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        if isReadme(path) {
            guard parts.count >= 3 else { return nil }
            return parts.first
        }
        guard parts.count >= 2 else { return nil }
        return parts.first
    }

    /// Navigation stack trail inside the Notes tab from root `README.md` down to `targetPath`.
    /// - `README.md` -> `[]` (stay at Notes root with no back button)
    /// - `something.md` -> `["something.md"]`
    /// - `something/child.md` (when `something.md` exists) -> `["something.md", "something/child.md"]`
    /// - `trips/athens/hotels.md` (when `trips/README.md` and `trips/athens.md` exist) -> `["trips/README.md", "trips/athens.md", "trips/athens/hotels.md"]`
    static func companionDirectory(for path: String, in catalog: LogicalPathCatalog) -> String {
        catalog.companionDirectory(forStorage: path)
    }

    static func resolveLink(_ rawTarget: String, from sourcePath: String, in catalog: LogicalPathCatalog) -> String? {
        catalog.resolveMarkdownLink(rawTarget, from: sourcePath)
    }

    static func fileStem(for path: String, in catalog: LogicalPathCatalog) -> String {
        let logical = catalog.logicalPath(forStorage: path)
        if logical == "/" {
            return "README"
        }
        return logical.split(separator: "/").last.map(String.init) ?? fileStem(for: path)
    }

    static func proposeChildPath(
        for label: String,
        from parentPath: String,
        existingPaths: Set<String>,
        in catalog: LogicalPathCatalog
    ) -> String {
        let slug = slugify(label)
        let dir = catalog.companionDirectory(forStorage: parentPath)
        let lowerExisting = Set(existingPaths.map { $0.lowercased() })

        func candidate(_ name: String) -> String {
            dir.isEmpty ? "\(name).md" : "\(dir)/\(name).md"
        }

        var path = candidate(slug)
        var suffix = 2
        while lowerExisting.contains(path.lowercased()) {
            path = candidate("\(slug)-\(suffix)")
            suffix += 1
        }
        return path
    }

    static func navigationTrail(to targetPath: String, existingPaths: Set<String>) -> [String] {
        guard let normalized = normalize(targetPath) else { return [] }
        if normalized.caseInsensitiveCompare(rootReadme) == .orderedSame {
            return []
        }

        let catalog = LogicalPathCatalog(storagePaths: Array(existingPaths))
        var canonicalByLower: [String: String] = [:]
        for existing in existingPaths {
            canonicalByLower[existing.lowercased()] = existing
        }

        let canonicalTarget = canonicalByLower[normalized.lowercased()] ?? normalized
        let logicalTarget = catalog.logicalPath(forStorage: canonicalTarget)
        if logicalTarget == "/" {
            return []
        }
        let logicalParts = logicalTarget.split(separator: "/").map(String.init)
        let ancestorSegments = logicalParts.dropLast(1)

        var trail: [String] = []
        var prefix = ""
        for segment in ancestorSegments {
            prefix = "\(prefix)/\(segment)"
            if let resolved = catalog.resolveStoragePath(forLogical: prefix),
               resolved.caseInsensitiveCompare(canonicalTarget) != .orderedSame {
                trail.append(resolved)
            }
        }
        trail.append(canonicalTarget)
        return trail
    }

    private static let markdownLinkTargetRegex = try! NSRegularExpression(
        pattern: #"(!?\[[^\[\]\r\n]*\]\()([^)\r\n]+)(\))"#
    )

    /// Rewrites relative workspace note and asset links inside a document when files move.
    static func rewriteRelativeLinks(
        in source: String,
        from oldSourcePath: String,
        to newSourcePath: String,
        movedPaths: [String: String],
        catalog: LogicalPathCatalog? = nil
    ) -> String {
        let doc = NoteDocument(source)
        let body = doc.body
        let ns = body as NSString
        let matches = markdownLinkTargetRegex.matches(
            in: body,
            range: NSRange(location: 0, length: ns.length)
        )
        guard !matches.isEmpty else { return source }

        let movedByLower = Dictionary(
            movedPaths.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
        let mutable = NSMutableString(string: body)
        var changed = false

        for match in matches.reversed() {
            let prefix = ns.substring(with: match.range(at: 1))
            let rawTarget = ns.substring(with: match.range(at: 2))
            let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !isExternalURL(trimmed) else { continue }

            let isAngleWrapped = trimmed.hasPrefix("<") && trimmed.hasSuffix(">") && trimmed.count >= 2
            let unwrapped = isAngleWrapped ? String(trimmed.dropFirst().dropLast()) : trimmed

            var suffix = ""
            var pathPart = unwrapped
            if let hashIdx = pathPart.firstIndex(of: "#") {
                suffix = String(pathPart[hashIdx...])
                pathPart = String(pathPart[..<hashIdx])
            }
            if let queryIdx = pathPart.firstIndex(of: "?") {
                suffix = String(pathPart[queryIdx...]) + suffix
                pathPart = String(pathPart[..<queryIdx])
            }
            guard !pathPart.isEmpty else { continue }

            let isImage = prefix.hasPrefix("!")
            let updatedRelative: String
            if isImage {
                guard let resolvedAsset = resolveAssetLink(pathPart, from: oldSourcePath) else { continue }
                updatedRelative = relativeLink(from: newSourcePath, to: resolvedAsset)
            } else {
                guard let resolvedNote = catalog?.resolveMarkdownLink(pathPart, from: oldSourcePath)
                    ?? resolveLink(pathPart, from: oldSourcePath) else { continue }
                let finalTarget = movedByLower[resolvedNote.lowercased()] ?? resolvedNote
                updatedRelative = relativeLink(from: newSourcePath, to: finalTarget)
            }

            let rebuiltTarget = isAngleWrapped
                ? "<\(updatedRelative)\(suffix)>"
                : "\(updatedRelative)\(suffix)"
            if rebuiltTarget != rawTarget {
                mutable.replaceCharacters(in: match.range(at: 2), with: rebuiltTarget)
                changed = true
            }
        }

        return changed ? doc.replacingBody(with: mutable as String) : source
    }
}

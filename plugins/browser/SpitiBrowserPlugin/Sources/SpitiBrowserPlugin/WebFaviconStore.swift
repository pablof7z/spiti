import CryptoKit
import Foundation
import ImageIO
import Observation
#if canImport(UIKit)
import UIKit
#endif

public struct WebFaviconCandidate: Equatable, Hashable, Sendable {
    public let url: URL
    public let rel: String
    public let mimeType: String
    public let sizes: String

    public init(url: URL, rel: String, mimeType: String, sizes: String) {
        self.url = url
        self.rel = rel
        self.mimeType = mimeType
        self.sizes = sizes
    }
}

#if canImport(UIKit)
public struct ResolvedWebFavicon {
    public let image: UIImage
    public let cacheKey: String

    public init(image: UIImage, cacheKey: String) {
        self.image = image
        self.cacheKey = cacheKey
    }
}
#endif

/// Fetches, decodes, and caches favicons for webpage tabs.
///
/// Owned by `ExtensionHost.processResources` — zero global static mutable state.
/// Lookup is synchronous from an in-memory cache so tab strip renders never block.
@MainActor
@Observable
public final class WebFaviconStore {
    /// Incremented whenever a new or updated favicon becomes available in memory.
    public private(set) var revision: Int = 0

    @ObservationIgnored private var revisionObservers: [UUID: @MainActor () -> Void] = [:]

    @discardableResult
    public func addRevisionObserver(_ observer: @escaping @MainActor () -> Void) -> UUID {
        let token = UUID()
        revisionObservers[token] = observer
        return token
    }

    public func removeRevisionObserver(_ token: UUID) {
        revisionObservers.removeValue(forKey: token)
    }

    public func notifyRevisionObserversForTesting() {
        revision &+= 1
        notifyRevisionObservers()
    }

    private func notifyRevisionObservers() {
        for observer in revisionObservers.values {
            observer()
        }
    }

    /// Extracts `<link rel="...icon...">` candidates from the active document.
    public static let faviconDiscoveryScriptSource = """
    (function() {
      var links = document.querySelectorAll('link[rel]');
      var results = [];
      for (var i = 0; i < links.length; i++) {
        var link = links[i];
        var rel = (link.getAttribute('rel') || '').toLowerCase();
        var tokens = rel.split(/\\s+/);
        var isIcon = tokens.indexOf('icon') !== -1
          || tokens.indexOf('apple-touch-icon') !== -1
          || tokens.indexOf('apple-touch-icon-precomposed') !== -1;
        if (!isIcon) continue;
        var href = link.href;
        if (!href) continue;
        results.push({
          href: href,
          rel: rel,
          type: (link.getAttribute('type') || '').toLowerCase(),
          sizes: (link.getAttribute('sizes') || '').toLowerCase()
        });
      }
      return results;
    })();
    """

    public typealias DataFetcher = @Sendable (URL) async throws -> Data?

    private static let maxFaviconBytes = 512 * 1024
    private static let maxCachedEntries = 256
    private static let failedLookupTTL: TimeInterval = 5 * 60

    @ObservationIgnored private let fetcher: DataFetcher
    @ObservationIgnored private let diskCacheDirectory: URL?
    #if canImport(UIKit)
    @ObservationIgnored private var originCache: [String: ResolvedWebFavicon] = [:]
    @ObservationIgnored private var pageCache: [String: ResolvedWebFavicon] = [:]
    #endif
    @ObservationIgnored private var originAccessOrder: [String] = []
    @ObservationIgnored private var pageAccessOrder: [String] = []
    @ObservationIgnored private var inFlightOriginKeys: Set<String> = []
    @ObservationIgnored private var inFlightPageKeys: Set<String> = []
    @ObservationIgnored private var failedOriginLookups: [String: Date] = [:]

    public init(
        fetcher: @escaping DataFetcher = { try await WebFaviconStore.defaultDataFetcher($0) },
        diskCacheDirectory: URL? = WebFaviconStore.defaultDiskCacheDirectory()
    ) {
        self.fetcher = fetcher
        self.diskCacheDirectory = diskCacheDirectory
    }

    public func clearCache() {
        #if canImport(UIKit)
        originCache.removeAll()
        pageCache.removeAll()
        #endif
        originAccessOrder.removeAll()
        pageAccessOrder.removeAll()
        inFlightOriginKeys.removeAll()
        inFlightPageKeys.removeAll()
        failedOriginLookups.removeAll()
    }

    #if canImport(UIKit)
    /// Returns a cached favicon for `url` if available in memory.
    /// Does not mutate observable state synchronously; on a miss, schedules a background load.
    public func favicon(for url: URL) -> ResolvedWebFavicon? {
        guard !BrowserURLUtils.isBlankURL(url),
              let originKey = Self.originKey(for: url) else {
            return nil
        }
        let pageKey = Self.pageKey(for: url)
        if let pageHit = pageCache[pageKey] {
            return pageHit
        }
        if let originHit = originCache[originKey] {
            return originHit
        }
        scheduleFallbackLoadIfNeeded(for: url, originKey: originKey)
        return nil
    }

    /// Updates the favicon for a loaded page using `<link>` candidates extracted from its DOM.
    public func refreshFavicon(for pageURL: URL, discoveredCandidates: [WebFaviconCandidate]) {
        guard !BrowserURLUtils.isBlankURL(pageURL),
              let originKey = Self.originKey(for: pageURL) else {
            return
        }
        let pageKey = Self.pageKey(for: pageURL)
        let rankedURLs = Self.rankedCandidateURLs(pageURL: pageURL, discovered: discoveredCandidates)
        guard let primaryURL = rankedURLs.first else { return }

        let expectedPrimaryKey = "favicon:\(originKey):\(primaryURL.absoluteString)"
        if pageCache[pageKey]?.cacheKey == expectedPrimaryKey
            || (discoveredCandidates.isEmpty && originCache[originKey]?.cacheKey == expectedPrimaryKey) {
            return
        }

        let requestKey = "\(pageKey)|\(primaryURL.absoluteString)"
        guard !inFlightPageKeys.contains(requestKey) else { return }
        inFlightPageKeys.insert(requestKey)

        Task { [weak self] in
            guard let self else { return }
            defer { self.inFlightPageKeys.remove(requestKey) }
            await self.fetchAndStoreFirstValid(
                candidateURLs: rankedURLs,
                originKey: originKey,
                pageKey: pageKey,
                storeAsPageOverride: !discoveredCandidates.isEmpty
            )
        }
    }
    #endif

    /// Parses the raw array returned by `faviconDiscoveryScriptSource`.
    public nonisolated static func parseDiscoveryPayload(_ payload: Any?) -> [WebFaviconCandidate] {
        guard let items = payload as? [[String: Any]] else { return [] }
        return items.compactMap { dict in
            guard let href = dict["href"] as? String,
                  let url = URL(string: href) else {
                return nil
            }
            let rel = (dict["rel"] as? String) ?? ""
            let mimeType = (dict["type"] as? String) ?? ""
            let sizes = (dict["sizes"] as? String) ?? ""
            return WebFaviconCandidate(url: url, rel: rel, mimeType: mimeType, sizes: sizes)
        }
    }

    // MARK: - Keying & Candidate Ranking

    public nonisolated static func originKey(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        let portSuffix: String
        if let port = url.port {
            let isDefault = (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
            portSuffix = isDefault ? "" : ":\(port)"
        } else {
            portSuffix = ""
        }
        return "\(scheme)://\(host)\(portSuffix)"
    }

    public nonisolated static func pageKey(for url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return url.absoluteString
        }
        components.fragment = nil
        return components.string ?? url.absoluteString
    }

    public nonisolated static func defaultFaviconURL(for pageURL: URL) -> URL? {
        guard let origin = originKey(for: pageURL) else { return nil }
        return URL(string: "\(origin)/favicon.ico")
    }

    public nonisolated static func rankedCandidateURLs(
        pageURL: URL,
        discovered: [WebFaviconCandidate]
    ) -> [URL] {
        let rasterCandidates = discovered.filter { candidate in
            guard let scheme = candidate.url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" || scheme == "data" else {
                return false
            }
            return !isSVGCandidate(candidate)
        }

        let sorted = rasterCandidates.enumerated().sorted { lhs, rhs in
            let lhsScore = candidateScore(lhs.element)
            let rhsScore = candidateScore(rhs.element)
            if lhsScore != rhsScore {
                return lhsScore > rhsScore
            }
            return lhs.offset < rhs.offset
        }

        var seen: Set<String> = []
        var result: [URL] = []
        for entry in sorted {
            let key = entry.element.url.absoluteString
            if seen.insert(key).inserted {
                result.append(entry.element.url)
            }
        }
        if let fallback = defaultFaviconURL(for: pageURL),
           seen.insert(fallback.absoluteString).inserted {
            result.append(fallback)
        }
        return result
    }

    private nonisolated static func isSVGCandidate(_ candidate: WebFaviconCandidate) -> Bool {
        let mime = candidate.mimeType.lowercased()
        if mime.contains("svg") {
            return true
        }
        let lowerURL = candidate.url.absoluteString.lowercased()
        if lowerURL.hasPrefix("data:image/svg+xml") {
            return true
        }
        if candidate.url.pathExtension.lowercased() == "svg" {
            return true
        }
        return false
    }

    private nonisolated static func candidateScore(_ candidate: WebFaviconCandidate) -> Int {
        var score = 0
        let tokens = Set(candidate.rel.lowercased().split(whereSeparator: \.isWhitespace).map(String.init))
        if tokens.contains("icon") {
            score += 40
        } else if tokens.contains("apple-touch-icon") || tokens.contains("apple-touch-icon-precomposed") {
            score += 20
        }

        let mime = candidate.mimeType.lowercased()
        let ext = candidate.url.pathExtension.lowercased()
        if mime.contains("png") || ext == "png" {
            score += 15
        } else if mime.contains("icon") || ext == "ico" {
            score += 12
        } else if mime.contains("webp") || ext == "webp" {
            score += 10
        }

        if let maxDimension = largestParsedDimension(in: candidate.sizes) {
            if (32...64).contains(maxDimension) {
                score += 20
            } else if (24...128).contains(maxDimension) {
                score += 12
            } else if maxDimension > 128 {
                score += 6
            } else if maxDimension >= 16 {
                score += 4
            }
        }
        return score
    }

    private nonisolated static func largestParsedDimension(in sizes: String) -> Int? {
        var best: Int?
        for token in sizes.lowercased().split(whereSeparator: \.isWhitespace) {
            let parts = token.split(separator: "x")
            guard parts.count == 2,
                  let w = Int(parts[0]),
                  let h = Int(parts[1]),
                  w > 0, h > 0 else {
                continue
            }
            let dim = max(w, h)
            best = max(best ?? 0, dim)
        }
        return best
    }

    // MARK: - Decoding

    public nonisolated static func decodeDataURL(_ url: URL) -> Data? {
        guard url.scheme?.lowercased() == "data" else { return nil }
        let raw = url.absoluteString
        guard let commaIndex = raw.firstIndex(of: ",") else { return nil }
        let header = String(raw[raw.index(raw.startIndex, offsetBy: 5)..<commaIndex]).lowercased()
        guard header.hasPrefix("image/"), !header.contains("svg") else { return nil }
        let payload = String(raw[raw.index(after: commaIndex)...])
        if header.contains(";base64") {
            return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
        }
        return payload.removingPercentEncoding?.data(using: .utf8)
    }

    #if canImport(UIKit)
    public nonisolated static func decodeFaviconImage(from data: Data, maxPixelSize: Int = 64) -> UIImage? {
        guard !data.isEmpty, data.count <= maxFaviconBytes else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0 else { return nil }

        let targetPixels = max(32, maxPixelSize)
        var bestIndex = 0
        var bestMetric = -1

        for idx in 0..<frameCount {
            let props = CGImageSourceCopyPropertiesAtIndex(source, idx, nil) as? [CFString: Any]
            let width = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0
            let height = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
            let dim = max(width, height)
            guard dim > 0 else { continue }
            let metric: Int
            if dim >= 32 && dim <= targetPixels {
                metric = 10_000 - abs(dim - 32)
            } else if dim > targetPixels {
                metric = 5_000 - min(4_999, dim - targetPixels)
            } else {
                metric = dim
            }
            if metric > bestMetric {
                bestMetric = metric
                bestIndex = idx
            }
        }

        let props = CGImageSourceCopyPropertiesAtIndex(source, bestIndex, nil) as? [CFString: Any]
        let width = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let height = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        let maxDim = max(width, height)

        let cgImage: CGImage?
        if maxDim > targetPixels {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: targetPixels,
            ]
            cgImage = CGImageSourceCreateThumbnailAtIndex(source, bestIndex, options as CFDictionary)
        } else {
            cgImage = CGImageSourceCreateImageAtIndex(source, bestIndex, nil)
        }

        guard let cgImage, cgImage.width > 0, cgImage.height > 0 else {
            return nil
        }
        return UIImage(cgImage: cgImage, scale: 2.0, orientation: .up)
    }

    // MARK: - Loading & Caching

    private func scheduleFallbackLoadIfNeeded(for url: URL, originKey: String) {
        if inFlightOriginKeys.contains(originKey) {
            return
        }
        if let failedAt = failedOriginLookups[originKey],
           Date().timeIntervalSince(failedAt) < Self.failedLookupTTL {
            return
        }
        inFlightOriginKeys.insert(originKey)

        let fallbackURL = Self.defaultFaviconURL(for: url)
        Task { [weak self] in
            guard let self else { return }
            defer { self.inFlightOriginKeys.remove(originKey) }

            if let diskImage = await self.loadFromDisk(originKey: originKey) {
                self.store(
                    image: diskImage,
                    cacheKey: "favicon-disk:\(originKey)",
                    originKey: originKey,
                    pageKey: nil
                )
                return
            }

            guard let fallbackURL else { return }
            let loaded = await self.fetchAndStoreFirstValid(
                candidateURLs: [fallbackURL],
                originKey: originKey,
                pageKey: nil,
                storeAsPageOverride: false
            )
            if !loaded {
                self.failedOriginLookups[originKey] = Date()
            }
        }
    }

    @discardableResult
    private func fetchAndStoreFirstValid(
        candidateURLs: [URL],
        originKey: String,
        pageKey: String?,
        storeAsPageOverride: Bool
    ) async -> Bool {
        let fetcher = self.fetcher
        for candidateURL in candidateURLs {
            let data: Data?
            if candidateURL.scheme?.lowercased() == "data" {
                data = Self.decodeDataURL(candidateURL)
            } else {
                data = try? await fetcher(candidateURL)
            }
            guard let data,
                  let image = Self.decodeFaviconImage(from: data) else {
                continue
            }
            let cacheKey = "favicon:\(originKey):\(candidateURL.absoluteString)"
            failedOriginLookups.removeValue(forKey: originKey)
            store(
                image: image,
                cacheKey: cacheKey,
                originKey: originKey,
                pageKey: storeAsPageOverride ? pageKey : nil
            )
            saveToDisk(image: image, originKey: originKey)
            return true
        }
        return false
    }

    private func store(
        image: UIImage,
        cacheKey: String,
        originKey: String,
        pageKey: String?
    ) {
        let resolved = ResolvedWebFavicon(image: image, cacheKey: cacheKey)
        let originChanged = originCache[originKey]?.cacheKey != cacheKey
        originCache[originKey] = resolved
        touch(&originAccessOrder, key: originKey, dictionary: &originCache)

        var pageChanged = false
        if let pageKey {
            pageChanged = pageCache[pageKey]?.cacheKey != cacheKey
            pageCache[pageKey] = resolved
            touch(&pageAccessOrder, key: pageKey, dictionary: &pageCache)
        }

        if originChanged || pageChanged {
            revision &+= 1
            notifyRevisionObservers()
        }
    }

    private func touch(
        _ order: inout [String],
        key: String,
        dictionary: inout [String: ResolvedWebFavicon]
    ) {
        order.removeAll { $0 == key }
        order.append(key)
        if order.count > Self.maxCachedEntries {
            let overflow = order.count - Self.maxCachedEntries
            for evicted in order.prefix(overflow) {
                dictionary.removeValue(forKey: evicted)
            }
            order.removeFirst(overflow)
        }
    }

    private func loadFromDisk(originKey: String) async -> UIImage? {
        guard let directory = diskCacheDirectory else { return nil }
        let fileURL = Self.diskCacheURL(for: originKey, in: directory)
        return await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: fileURL) else { return nil }
            return Self.decodeFaviconImage(from: data)
        }.value
    }

    private func saveToDisk(image: UIImage, originKey: String) {
        guard let directory = diskCacheDirectory else { return }
        let fileURL = Self.diskCacheURL(for: originKey, in: directory)
        guard let pngData = image.pngData() else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? pngData.write(to: fileURL, options: .atomic)
        }
    }
    #endif

    // MARK: - Disk Cache

    public nonisolated static func defaultDiskCacheDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SpitiWebFavicons", isDirectory: true)
    }

    private nonisolated static func diskCacheURL(for originKey: String, in directory: URL) -> URL {
        let digest = SHA256.hash(data: Data(originKey.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(hex).png")
    }

    // MARK: - Network Transport

    public nonisolated static func defaultDataFetcher(_ url: URL) async throws -> Data? {
        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 10)
        request.setValue("image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            return nil
        }
        guard !data.isEmpty, data.count <= maxFaviconBytes else {
            return nil
        }
        return data
    }
}

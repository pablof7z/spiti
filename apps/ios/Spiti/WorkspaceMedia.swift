import CryptoKit
import Foundation
import UniformTypeIdentifiers
import UIKit

enum WorkspaceMedia {
    static let maxDimension: CGFloat = 1600
    static let maxBytes = 900_000
    static let avatarMaxDimension: CGFloat = 256
    static let avatarMaxBytes = 120_000

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    private static let avatarCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    static func prepareJPEGData(
        from image: UIImage,
        maxDimension: CGFloat = maxDimension,
        maxBytes: Int = maxBytes
    ) -> Data? {
        let resized = downscaledImage(image, maxDimension: maxDimension)
        let qualities: [CGFloat] = [0.78, 0.65, 0.52, 0.40, 0.30]
        for quality in qualities {
            if let data = resized.jpegData(compressionQuality: quality), data.count <= maxBytes {
                return data
            }
        }
        let smaller = downscaledImage(resized, maxDimension: max(640, maxDimension * 0.6))
        return smaller.jpegData(compressionQuality: 0.45)
    }

    static func prepareAvatarJPEGData(
        from image: UIImage,
        maxDimension: CGFloat = avatarMaxDimension,
        maxBytes: Int = avatarMaxBytes
    ) -> Data? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let cropped = squareAvatarImage(image, maxDimension: maxDimension)
        let qualities: [CGFloat] = [0.82, 0.72, 0.60, 0.48, 0.36]
        for quality in qualities {
            if let data = cropped.jpegData(compressionQuality: quality), data.count <= maxBytes {
                return data
            }
        }
        let smaller = squareAvatarImage(cropped, maxDimension: min(160, maxDimension * 0.65))
        guard let data = smaller.jpegData(compressionQuality: 0.45), data.count <= maxBytes else {
            return nil
        }
        return data
    }

    static func squareAvatarImage(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let shortest = min(size.width, size.height)
        let targetSide = max(1, floor(min(shortest, maxDimension)))
        let scale = targetSide / shortest
        let scaledSize = CGSize(width: size.width * scale, height: size.height * scale)
        let origin = CGPoint(
            x: (targetSide - scaledSize.width) / 2,
            y: (targetSide - scaledSize.height) / 2
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: targetSide, height: targetSide),
            format: format
        )
        return renderer.image { _ in
            image.draw(in: CGRect(origin: origin, size: scaledSize))
        }
    }

    static func avatarImage(for data: Data?) -> UIImage? {
        guard let data, !data.isEmpty else { return nil }
        let digest = SHA256.hash(data: data)
        let key = digest.map { String(format: "%02x", $0) }.joined() as NSString
        if let existing = avatarCache.object(forKey: key) {
            return existing
        }
        guard let image = UIImage(data: data) else { return nil }
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        avatarCache.setObject(image, forKey: key, cost: max(1, cost))
        return image
    }

    static func downscaledImage(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let longest = max(size.width, size.height)
        let scale = longest > maxDimension ? (maxDimension / longest) : 1.0
        let targetSize = CGSize(
            width: max(1, floor(size.width * scale)),
            height: max(1, floor(size.height * scale))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    static func makeAssetPath(date: Date = Date(), id: UUID = UUID()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        let day = formatter.string(from: date)
        let shortID = id.uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        return "\(WorkspacePath.assetsDirectory)/\(day)-\(shortID).jpg"
    }

    static func markdownImageSyntax(for assetPath: String, from sourcePath: String, alt: String = "Photo") -> String {
        let relative = WorkspacePath.relativeLink(from: sourcePath, to: assetPath)
        return "![\(alt)](\(relative))"
    }

    static func cacheKey(namespace: String, assetPath: String) -> String {
        "\(namespace)::\(assetPath)"
    }

    static func cachedImage(for key: String, dataProvider: () -> Data?) -> UIImage? {
        let nsKey = key as NSString
        if let existing = cache.object(forKey: nsKey) {
            return existing
        }
        guard let data = dataProvider(), let image = UIImage(data: data) else {
            return nil
        }
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: nsKey, cost: max(1, cost))
        return image
    }

    static func storeCachedImage(_ image: UIImage, for key: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: key as NSString, cost: max(1, cost))
    }

    static func clearCache(for key: String) {
        cache.removeObject(forKey: key as NSString)
    }

    static func clearAllCache() {
        cache.removeAllObjects()
    }

    // MARK: - Pasteboard & Drag-and-Drop Image Extraction

    private static let pasteboardImageTypes: [UTType] = [
        .png, .jpeg, .heic, .gif, .webP, .tiff, .image
    ]

    static func pasteboardHasImage(in pasteboard: UIPasteboard = .general) -> Bool {
        if pasteboard.hasImages {
            return true
        }
        if let urls = pasteboard.urls,
           urls.contains(where: { $0.isFileURL && WorkspacePath.isSupportedImagePath($0.lastPathComponent) }) {
            return true
        }
        return false
    }

    static func pasteboardImage(from pasteboard: UIPasteboard = .general) -> UIImage? {
        // Prefer local image file URLs first (on Mac Catalyst, Finder Cmd+C on an image file
        // can populate pasteboard.image with a low-res file icon while pasteboard.urls has the real file).
        if let urls = pasteboard.urls {
            for url in urls where url.isFileURL && WorkspacePath.isSupportedImagePath(url.lastPathComponent) {
                if let image = loadImage(fromFileURL: url) {
                    return image
                }
            }
        }
        if let image = pasteboard.image {
            return image
        }
        for type in pasteboardImageTypes {
            if let data = pasteboard.data(forPasteboardType: type.identifier),
               let image = UIImage(data: data) {
                return image
            }
        }
        return nil
    }

    static func canAcceptImageDrop(_ providers: [NSItemProvider]) -> Bool {
        providers.contains { provider in
            if provider.canLoadObject(ofClass: UIImage.self) {
                return true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                return true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
               let suggestedName = provider.suggestedName,
               WorkspacePath.isSupportedImagePath(suggestedName) {
                return true
            }
            return false
        }
    }

    static func loadImages(
        from providers: [NSItemProvider],
        completion: @escaping @MainActor ([UIImage]) -> Void
    ) {
        guard !providers.isEmpty else {
            Task { @MainActor in completion([]) }
            return
        }
        let group = DispatchGroup()
        let lock = NSLock()
        var indexed: [Int: UIImage] = [:]

        for (index, provider) in providers.enumerated() {
            group.enter()
            loadSingleImage(from: provider) { image in
                if let image {
                    lock.lock()
                    indexed[index] = image
                    lock.unlock()
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            let ordered = indexed.keys.sorted().compactMap { indexed[$0] }
            Task { @MainActor in
                completion(ordered)
            }
        }
    }

    private static func loadSingleImage(
        from provider: NSItemProvider,
        completion: @escaping @Sendable (UIImage?) -> Void
    ) {
        // 1. Check local file URL first when it's an image file (Finder drags on Mac Catalyst).
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let url = extractFileURL(from: item),
                   WorkspacePath.isSupportedImagePath(url.lastPathComponent),
                   let image = loadImage(fromFileURL: url) {
                    completion(image)
                    return
                }
                loadDirectImage(from: provider, completion: completion)
            }
            return
        }
        loadDirectImage(from: provider, completion: completion)
    }

    private static func loadDirectImage(
        from provider: NSItemProvider,
        completion: @escaping @Sendable (UIImage?) -> Void
    ) {
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                if let data, let image = UIImage(data: data) {
                    completion(image)
                    return
                }
                provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
                    if let url, let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
                        completion(image)
                        return
                    }
                    loadObjectImage(from: provider, completion: completion)
                }
            }
            return
        }
        loadObjectImage(from: provider, completion: completion)
    }

    private static func loadObjectImage(
        from provider: NSItemProvider,
        completion: @escaping @Sendable (UIImage?) -> Void
    ) {
        guard provider.canLoadObject(ofClass: UIImage.self) else {
            completion(nil)
            return
        }
        provider.loadObject(ofClass: UIImage.self) { object, _ in
            completion(object as? UIImage)
        }
    }

    private static func extractFileURL(from item: NSSecureCoding?) -> URL? {
        if let url = item as? URL {
            return url.isFileURL ? url : nil
        }
        if let data = item as? Data,
           let raw = String(data: data, encoding: .utf8)?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: raw),
           url.isFileURL {
            return url
        }
        if let raw = item as? String,
           let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
           url.isFileURL {
            return url
        }
        return nil
    }

    private static func loadImage(fromFileURL url: URL) -> UIImage? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }
}

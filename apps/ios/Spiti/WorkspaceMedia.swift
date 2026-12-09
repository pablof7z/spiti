import CryptoKit
import Foundation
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
}

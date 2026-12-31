import CryptoKit
import Foundation
import SpitiCaptureKit
import UniformTypeIdentifiers
import UIKit
import SpitiCore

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

    static func markdownAttachmentSyntax(for assetPath: String, from sourcePath: String, label: String) -> String {
        let relative = WorkspacePath.relativeLink(from: sourcePath, to: assetPath)
        let dest = WorkspacePath.markdownDestination(for: relative)
        return "![\(label)](\(dest))"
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

    // MARK: - Universal Pasteboard & Drag-and-Drop Attachment Extraction

    struct StagedAttachment: Sendable {
        let fileURL: URL
        let originalFilename: String
        let isTemporary: Bool

        func cleanupIfTemporary() {
            guard isTemporary else { return }
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    struct AttachmentExtractionResult: Sendable {
        let attachments: [StagedAttachment]
        let rejectedMarkdownOrDirectory: Bool
    }

    static let acceptedDropTypes: [UTType] = [
        .fileURL, .image, .audio, .pdf, .movie, .archive
    ]

    private static let pasteboardImageTypes: [UTType] = [
        .png, .jpeg, .heic, .gif, .webP, .tiff, .image
    ]

    private static let directFileTypes: [(UTType, String)] = [
        (.audio, "audio.m4a"),
        (.pdf, "document.pdf"),
        (.movie, "video.mov"),
        (.archive, "archive.zip")
    ]

    static func isRejectedAttachmentFileURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return true }
        if url.pathExtension.lowercased() == "md" {
            return true
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey]),
           values.isDirectory == true {
            return true
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return true
        }
        return false
    }

    static func pasteboardHasAttachment(in pasteboard: UIPasteboard = .general) -> Bool {
        if let urls = pasteboard.urls, urls.contains(where: \.isFileURL) {
            return true
        }
        if pasteboard.hasImages {
            return true
        }
        for type in pasteboardImageTypes {
            if pasteboard.contains(pasteboardTypes: [type.identifier]) {
                return true
            }
        }
        for (type, _) in directFileTypes {
            if pasteboard.contains(pasteboardTypes: [type.identifier]) {
                return true
            }
        }
        return false
    }

    static func extractPasteboardAttachments(from pasteboard: UIPasteboard = .general) -> AttachmentExtractionResult {
        // Check local file URLs first (on Mac Catalyst, Finder Cmd+C on any file or folder
        // populates pasteboard.image with a Finder icon while pasteboard.urls has the real file).
        if let urls = pasteboard.urls {
            let localURLs = urls.filter(\.isFileURL)
            if !localURLs.isEmpty {
                var staged: [StagedAttachment] = []
                var rejected = false
                for url in localURLs {
                    if isRejectedAttachmentFileURL(url) {
                        rejected = true
                        continue
                    }
                    if let item = stageCopyOfFileURL(url) {
                        staged.append(item)
                    }
                }
                // Short-circuit: never fall through to pasteboard.image when local file URLs were present.
                return AttachmentExtractionResult(attachments: staged, rejectedMarkdownOrDirectory: rejected)
            }
        }
        if let image = pasteboard.image,
           let item = stageJPEG(from: image, filename: "pasted-image.jpg") {
            return AttachmentExtractionResult(attachments: [item], rejectedMarkdownOrDirectory: false)
        }
        for type in pasteboardImageTypes {
            if let data = pasteboard.data(forPasteboardType: type.identifier),
               let image = UIImage(data: data),
               let item = stageJPEG(from: image, filename: "pasted-image.jpg") {
                return AttachmentExtractionResult(attachments: [item], rejectedMarkdownOrDirectory: false)
            }
        }
        for (type, fallbackName) in directFileTypes {
            if let data = pasteboard.data(forPasteboardType: type.identifier),
               let item = stageData(data, filename: fallbackName) {
                return AttachmentExtractionResult(attachments: [item], rejectedMarkdownOrDirectory: false)
            }
        }
        return AttachmentExtractionResult(attachments: [], rejectedMarkdownOrDirectory: false)
    }

    static func canAcceptAttachmentDrop(_ providers: [NSItemProvider]) -> Bool {
        providers.contains { provider in
            if provider.canLoadObject(ofClass: UIImage.self) {
                return true
            }
            for type in acceptedDropTypes {
                if provider.hasItemConformingToTypeIdentifier(type.identifier) {
                    return true
                }
            }
            return false
        }
    }

    static func loadAttachments(
        from providers: [NSItemProvider],
        completion: @escaping @MainActor (AttachmentExtractionResult) -> Void
    ) {
        guard !providers.isEmpty else {
            Task { @MainActor in
                completion(AttachmentExtractionResult(attachments: [], rejectedMarkdownOrDirectory: false))
            }
            return
        }
        let group = DispatchGroup()
        let lock = NSLock()
        var indexed: [Int: StagedAttachment] = [:]
        var rejectedAny = false

        for (index, provider) in providers.enumerated() {
            group.enter()
            loadSingleAttachment(from: provider) { staged, rejected in
                lock.lock()
                if let staged {
                    indexed[index] = staged
                }
                if rejected {
                    rejectedAny = true
                }
                lock.unlock()
                group.leave()
            }
        }

        group.notify(queue: .main) {
            let ordered = indexed.keys.sorted().compactMap { indexed[$0] }
            let rejected = rejectedAny
            Task { @MainActor in
                completion(AttachmentExtractionResult(attachments: ordered, rejectedMarkdownOrDirectory: rejected))
            }
        }
    }

    private static func loadSingleAttachment(
        from provider: NSItemProvider,
        completion: @escaping @Sendable (StagedAttachment?, Bool) -> Void
    ) {
        ItemProviderFileStager.stageFile(
            from: provider,
            shouldRejectFileURL: { isRejectedAttachmentFileURL($0) },
            includeImageTypes: false,
            includeGenericDataFallback: false
        ) { staged, rejected in
            if rejected {
                completion(nil, true)
                return
            }
            if let staged {
                completion(
                    StagedAttachment(
                        fileURL: staged.fileURL,
                        originalFilename: staged.originalFilename,
                        isTemporary: staged.isTemporary
                    ),
                    false
                )
                return
            }
            loadImageAttachment(from: provider, completion: completion)
        }
    }

    private static func loadImageAttachment(
        from provider: NSItemProvider,
        completion: @escaping @Sendable (StagedAttachment?, Bool) -> Void
    ) {
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
                if let url, !isRejectedAttachmentFileURL(url), let staged = stageCopyOfFileURL(url) {
                    completion(staged, false)
                    return
                }
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    if let data, let image = UIImage(data: data) {
                        let baseName = provider.suggestedName.flatMap { $0.isEmpty ? nil : $0 } ?? "dropped-image"
                        let name = baseName.contains(".") ? baseName : "\(baseName).jpg"
                        completion(stageJPEG(from: image, filename: name), false)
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
        completion: @escaping @Sendable (StagedAttachment?, Bool) -> Void
    ) {
        guard provider.canLoadObject(ofClass: UIImage.self) else {
            completion(nil, false)
            return
        }
        let suggested = provider.suggestedName
        provider.loadObject(ofClass: UIImage.self) { object, _ in
            guard let image = object as? UIImage else {
                completion(nil, false)
                return
            }
            let baseName = suggested.flatMap { $0.isEmpty ? nil : $0 } ?? "dropped-image"
            let name = baseName.contains(".") ? baseName : "\(baseName).jpg"
            completion(stageJPEG(from: image, filename: name), false)
        }
    }

    private static func stageCopyOfFileURL(_ url: URL) -> StagedAttachment? {
        guard let staged = ItemProviderFileStager.stageCopyOfFileURL(url) else { return nil }
        return StagedAttachment(
            fileURL: staged.fileURL,
            originalFilename: staged.originalFilename,
            isTemporary: staged.isTemporary
        )
    }

    private static func stageJPEG(from image: UIImage, filename: String) -> StagedAttachment? {
        guard let jpeg = prepareJPEGData(from: image) else { return nil }
        return stageData(jpeg, filename: filename)
    }

    private static func stageData(_ data: Data, filename: String) -> StagedAttachment? {
        guard let staged = ItemProviderFileStager.stageData(data, filename: filename) else { return nil }
        return StagedAttachment(
            fileURL: staged.fileURL,
            originalFilename: staged.originalFilename,
            isTemporary: staged.isTemporary
        )
    }
}

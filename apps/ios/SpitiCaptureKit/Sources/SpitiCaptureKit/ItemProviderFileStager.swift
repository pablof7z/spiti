import Foundation
import UniformTypeIdentifiers

/// UIKit-free `NSItemProvider` file-streaming primitive shared by Share/Action extensions
/// and the host app's drag/drop attachment loader (`WorkspaceMedia`).
public enum ItemProviderFileStager {
    public static let directFileTypes: [(UTType, String)] = [
        (.audio, "audio.m4a"),
        (.pdf, "document.pdf"),
        (.movie, "video.mp4"),
        (.archive, "archive.zip"),
    ]

    public static func stageFile(
        from provider: NSItemProvider,
        shouldRejectFileURL: (@Sendable (URL) -> Bool)? = nil,
        includeImageTypes: Bool = true,
        includeGenericDataFallback: Bool = false,
        completion: @escaping @Sendable (StagedItemProviderFile?, Bool) -> Void
    ) {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let url = extractFileURL(from: item) {
                    if shouldRejectFileURL?(url) == true {
                        completion(nil, true)
                        return
                    }
                    if let staged = stageCopyOfFileURL(url) {
                        completion(staged, false)
                        return
                    }
                    completion(nil, false)
                    return
                }
                loadDirectFile(
                    from: provider,
                    shouldRejectFileURL: shouldRejectFileURL,
                    includeImageTypes: includeImageTypes,
                    includeGenericDataFallback: includeGenericDataFallback,
                    completion: completion
                )
            }
            return
        }
        loadDirectFile(
            from: provider,
            shouldRejectFileURL: shouldRejectFileURL,
            includeImageTypes: includeImageTypes,
            includeGenericDataFallback: includeGenericDataFallback,
            completion: completion
        )
    }

    public static func stageFile(
        from provider: NSItemProvider,
        shouldRejectFileURL: (@Sendable (URL) -> Bool)? = nil,
        includeImageTypes: Bool = true,
        includeGenericDataFallback: Bool = false
    ) async -> (file: StagedItemProviderFile?, rejected: Bool) {
        await withCheckedContinuation { continuation in
            stageFile(
                from: provider,
                shouldRejectFileURL: shouldRejectFileURL,
                includeImageTypes: includeImageTypes,
                includeGenericDataFallback: includeGenericDataFallback
            ) { file, rejected in
                continuation.resume(returning: (file, rejected))
            }
        }
    }

    private static func loadDirectFile(
        from provider: NSItemProvider,
        shouldRejectFileURL: (@Sendable (URL) -> Bool)?,
        includeImageTypes: Bool,
        includeGenericDataFallback: Bool,
        completion: @escaping @Sendable (StagedItemProviderFile?, Bool) -> Void
    ) {
        var candidates = directFileTypes
        if includeImageTypes {
            candidates.append((.image, "image.jpg"))
        }
        if includeGenericDataFallback {
            candidates.append((.data, "attachment.bin"))
        }

        for (type, fallbackName) in candidates {
            if provider.hasItemConformingToTypeIdentifier(type.identifier) {
                provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                    if let url {
                        if shouldRejectFileURL?(url) == true {
                            completion(nil, true)
                            return
                        }
                        if let staged = stageCopyOfFileURL(url, fallbackUTType: type) {
                            completion(staged, false)
                            return
                        }
                    }
                    provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                        guard let data else {
                            completion(nil, false)
                            return
                        }
                        let filename = resolvedFilename(
                            suggestedName: provider.suggestedName,
                            fallback: fallbackName,
                            utType: type
                        )
                        completion(stageData(data, filename: filename, utTypeIdentifier: type.identifier), false)
                    }
                }
                return
            }
        }
        completion(nil, false)
    }

    public static func stageCopyOfFileURL(
        _ url: URL,
        fallbackUTType: UTType = .data
    ) -> StagedItemProviderFile? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let originalFilename = url.lastPathComponent.isEmpty ? "attachment.bin" : url.lastPathComponent
        let ext = url.pathExtension
        let resolvedType = (ext.isEmpty ? nil : UTType(filenameExtension: ext)) ?? fallbackUTType
        let tempName = ext.isEmpty
            ? "spiti-stage-\(UUID().uuidString)"
            : "spiti-stage-\(UUID().uuidString).\(ext)"
        let destURL = FileManager.default.temporaryDirectory.appendingPathComponent(tempName)
        do {
            try FileManager.default.copyItem(at: url, to: destURL)
            return StagedItemProviderFile(
                fileURL: destURL,
                originalFilename: originalFilename,
                utTypeIdentifier: resolvedType.identifier,
                isTemporary: true
            )
        } catch {
            return nil
        }
    }

    public static func stageData(
        _ data: Data,
        filename: String,
        utTypeIdentifier: String = UTType.data.identifier
    ) -> StagedItemProviderFile? {
        let ext = URL(fileURLWithPath: filename).pathExtension
        let tempName = ext.isEmpty
            ? "spiti-stage-\(UUID().uuidString)"
            : "spiti-stage-\(UUID().uuidString).\(ext)"
        let destURL = FileManager.default.temporaryDirectory.appendingPathComponent(tempName)
        do {
            try data.write(to: destURL, options: .atomic)
            return StagedItemProviderFile(
                fileURL: destURL,
                originalFilename: filename,
                utTypeIdentifier: utTypeIdentifier,
                isTemporary: true
            )
        } catch {
            return nil
        }
    }

    public static func extractFileURL(from item: NSSecureCoding?) -> URL? {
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

    private static func resolvedFilename(suggestedName: String?, fallback: String, utType: UTType) -> String {
        guard let suggested = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !suggested.isEmpty else {
            return fallback
        }
        if !URL(fileURLWithPath: suggested).pathExtension.isEmpty {
            return suggested
        }
        if let ext = utType.preferredFilenameExtension, !ext.isEmpty {
            return "\(suggested).\(ext)"
        }
        let fallbackExt = URL(fileURLWithPath: fallback).pathExtension
        return fallbackExt.isEmpty ? suggested : "\(suggested).\(fallbackExt)"
    }
}

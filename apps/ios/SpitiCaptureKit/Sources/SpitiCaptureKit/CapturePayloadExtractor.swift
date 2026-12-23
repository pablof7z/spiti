import Foundation
import UniformTypeIdentifiers

public enum CapturePayloadExtractor {
    public static func extract(from extensionItems: [NSExtensionItem]) async -> CaptureDraft {
        var webContext: CaptureWebContext?
        var textFragments: [String] = []
        var stagedAttachments: [StagedItemProviderFile] = []

        for item in extensionItems {
            if let attributed = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !attributed.isEmpty {
                textFragments.append(attributed)
            }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier),
                   let jsContext = await extractWebContextFromJSPreprocessing(provider) {
                    webContext = mergeWebContext(existing: webContext, incoming: jsContext)
                    continue
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    let result = await ItemProviderFileStager.stageFile(
                        from: provider,
                        includeImageTypes: true,
                        includeGenericDataFallback: true
                    )
                    if let file = result.file {
                        stagedAttachments.append(file)
                    }
                    continue
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let url = await extractWebURL(from: provider) {
                    let title = item.attributedTitle?.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    let incoming = CaptureWebContext(
                        url: url,
                        title: (title?.isEmpty == false) ? title : nil,
                        selection: nil
                    )
                    webContext = mergeWebContext(existing: webContext, incoming: incoming)
                    continue
                }

                if isMediaOrBinaryProvider(provider) {
                    let result = await ItemProviderFileStager.stageFile(
                        from: provider,
                        includeImageTypes: true,
                        includeGenericDataFallback: true
                    )
                    if let file = result.file {
                        stagedAttachments.append(file)
                    }
                    continue
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                   let text = await extractPlainText(from: provider) {
                    textFragments.append(text)
                    continue
                }

                // Fallback for any other shareable UTType.
                let fallback = await ItemProviderFileStager.stageFile(
                    from: provider,
                    includeImageTypes: true,
                    includeGenericDataFallback: true
                )
                if let file = fallback.file {
                    stagedAttachments.append(file)
                }
            }
        }

        let deduplicatedText = deduplicateTextFragments(textFragments, webURL: webContext?.url)
        return CaptureDraft(
            titleOverride: nil,
            noteText: deduplicatedText,
            webContext: webContext,
            stagedAttachments: stagedAttachments
        )
    }

    private static func isMediaOrBinaryProvider(_ provider: NSItemProvider) -> Bool {
        let binaryTypes: [UTType] = [.image, .audio, .movie, .pdf, .archive]
        return binaryTypes.contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
    }

    private static func extractWebContextFromJSPreprocessing(_ provider: NSItemProvider) async -> CaptureWebContext? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier, options: nil) { item, _ in
                guard let dict = item as? [String: Any],
                      let js = dict[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any],
                      let rawURL = js["url"] as? String,
                      let url = URL(string: rawURL),
                      !url.isFileURL else {
                    continuation.resume(returning: nil)
                    return
                }
                let rawTitle = (js["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawSelection = (js["selection"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: CaptureWebContext(
                    url: url,
                    title: (rawTitle?.isEmpty == false) ? rawTitle : nil,
                    selection: (rawSelection?.isEmpty == false) ? rawSelection : nil
                ))
            }
        }
    }

    private static func extractWebURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let url = item as? URL, !url.isFileURL {
                    continuation.resume(returning: url)
                    return
                }
                if let raw = item as? String,
                   let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                   let scheme = url.scheme, !scheme.isEmpty, !url.isFileURL {
                    continuation.resume(returning: url)
                    return
                }
                continuation.resume(returning: nil)
            }
        }
    }

    private static func extractPlainText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let text = item as? String {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: trimmed.isEmpty ? nil : trimmed)
                    return
                }
                if let data = item as? Data,
                   let text = String(data: data, encoding: .utf8)?
                       .trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty {
                    continuation.resume(returning: text)
                    return
                }
                continuation.resume(returning: nil)
            }
        }
    }

    private static func mergeWebContext(
        existing: CaptureWebContext?,
        incoming: CaptureWebContext
    ) -> CaptureWebContext {
        guard let existing else { return incoming }
        return CaptureWebContext(
            url: existing.url,
            title: existing.title ?? incoming.title,
            selection: existing.selection ?? incoming.selection
        )
    }

    private static func deduplicateTextFragments(_ fragments: [String], webURL: URL?) -> String? {
        var seen: Set<String> = []
        var kept: [String] = []
        let urlString = webURL?.absoluteString
        for raw in fragments {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let urlString, trimmed == urlString { continue }
            if seen.insert(trimmed).inserted {
                kept.append(trimmed)
            }
        }
        return kept.isEmpty ? nil : kept.joined(separator: "\n\n")
    }
}

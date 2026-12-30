#if targetEnvironment(macCatalyst)
import Foundation
import SwiftTerm
import UIKit
import UniformTypeIdentifiers

enum TerminalTransferPayload: Equatable, Sendable {
    case text(String)
    case fileURLs([URL])
    case imageData(Data, preferredExtension: String)
}

enum TerminalTransferFormatter {
    private static let bracketedPasteStart = "\u{1b}[200~"
    private static let bracketedPasteEnd = "\u{1b}[201~"

    /// Returns an unquoted path when every scalar is safe in POSIX unquoted shells,
    /// otherwise wraps in single quotes with internal single quotes escaped as `'\''`.
    static func shellEscapePath(_ path: String) -> String {
        guard !path.isEmpty else { return "''" }
        let allSafe = path.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 48...57,   // 0-9
                 65...90,   // A-Z
                 97...122,  // a-z
                 46,        // .
                 95,        // _
                 47,        // /
                 58,        // :
                 43,        // +
                 45,        // -
                 61,        // =
                 64:        // @
                return true
            default:
                return false
            }
        }
        if allSafe {
            return path
        }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Encodes pasted text as UTF-8 bytes, optionally framed in DECSET 2004 bracketed paste
    /// after stripping any embedded bracketed-paste control sequences to prevent breakout.
    static func wrapBracketedPaste(_ text: String, enabled: Bool) -> [UInt8] {
        guard !text.isEmpty else { return [] }
        guard enabled else { return Array(text.utf8) }
        let sanitized = text
            .replacingOccurrences(of: bracketedPasteStart, with: "")
            .replacingOccurrences(of: bracketedPasteEnd, with: "")
        guard !sanitized.isEmpty else { return [] }
        return Array("\(bracketedPasteStart)\(sanitized)\(bracketedPasteEnd)".utf8)
    }

    /// Shell-escapes each non-empty path, joins with spaces, and applies bracketed paste framing.
    static func formatPaths(_ paths: [String], bracketedPaste: Bool) -> [UInt8] {
        let escaped = paths
            .filter { !$0.isEmpty }
            .map(shellEscapePath)
        guard !escaped.isEmpty else { return [] }
        return wrapBracketedPaste(escaped.joined(separator: " "), enabled: bracketedPaste)
    }
}

final class TerminalTempImageStore: @unchecked Sendable {
    static let shared = TerminalTempImageStore()

    let baseDirectory: URL
    let maxAge: TimeInterval
    private let fileManager: FileManager
    private let now: () -> Date

    init(
        baseDirectory: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-terminal-transfers", isDirectory: true),
        fileManager: FileManager = .default,
        now: @escaping () -> Date = Date.init,
        maxAge: TimeInterval = 24 * 3600
    ) {
        self.baseDirectory = baseDirectory
        self.fileManager = fileManager
        self.now = now
        self.maxAge = maxAge
    }

    func materialize(
        imageData: Data,
        preferredExtension: String = "png",
        prefix: String = "paste"
    ) throws -> URL {
        try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        pruneExpired()

        let sanitizedExt = preferredExtension
            .lowercased()
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let ext = sanitizedExt.isEmpty ? "png" : sanitizedExt
        let filename = "\(prefix)-\(UUID().uuidString.prefix(8).lowercased()).\(ext)"
        let fileURL = baseDirectory.appendingPathComponent(filename, isDirectory: false)
        try imageData.write(to: fileURL, options: .atomic)
        return fileURL
    }

    func pruneExpired() {
        guard let items = try? fileManager.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let cutoff = now().addingTimeInterval(-maxAge)
        for item in items {
            guard let values = try? item.resourceValues(forKeys: [.contentModificationDateKey]),
                  let modifiedAt = values.contentModificationDate else {
                continue
            }
            if modifiedAt < cutoff {
                try? fileManager.removeItem(at: item)
            }
        }
    }
}

// MARK: - Clipboard Paste

extension SpitiTerminalView {
    func handlePaste(from pasteboard: UIPasteboard, imageStore: TerminalTempImageStore = .shared) {
        guard let payload = Self.resolvePasteboardPayload(from: pasteboard) else { return }
        let bracketed = getTerminal().bracketedPasteMode
        switch payload {
        case .fileURLs(let urls):
            let bytes = TerminalTransferFormatter.formatPaths(
                urls.map(\.path),
                bracketedPaste: bracketed
            )
            if !bytes.isEmpty {
                send(bytes)
            }
        case .text(let text):
            let bytes = TerminalTransferFormatter.wrapBracketedPaste(text, enabled: bracketed)
            if !bytes.isEmpty {
                send(bytes)
            }
        case .imageData(let data, let preferredExtension):
            guard let fileURL = try? imageStore.materialize(
                imageData: data,
                preferredExtension: preferredExtension,
                prefix: "paste"
            ) else {
                return
            }
            let bytes = TerminalTransferFormatter.formatPaths(
                [fileURL.path],
                bracketedPaste: bracketed
            )
            if !bytes.isEmpty {
                send(bytes)
            }
        }
    }

    static func resolvePasteboardPayload(from pasteboard: UIPasteboard) -> TerminalTransferPayload? {
        // 1. Local file URLs first so Finder Cmd+C pastes full paths instead of bare filenames.
        if let fileURLs = pasteboard.urls?.filter(\.isFileURL).map(\.standardizedFileURL), !fileURLs.isEmpty {
            return .fileURLs(fileURLs)
        }
        if let rawURLData = pasteboard.data(forPasteboardType: UTType.fileURL.identifier),
           let url = URL(dataRepresentation: rawURLData, relativeTo: nil),
           url.isFileURL {
            return .fileURLs([url.standardizedFileURL])
        }

        // 2. Plain text before image so rich-text copies don't paste as images.
        if let text = pasteboard.string, !text.isEmpty {
            return .text(text)
        }

        // 3. Clipboard image (e.g. macOS screenshot).
        if let pngData = pasteboard.data(forPasteboardType: UTType.png.identifier), !pngData.isEmpty {
            return .imageData(pngData, preferredExtension: "png")
        }
        if let pngData = pasteboard.image?.pngData(), !pngData.isEmpty {
            return .imageData(pngData, preferredExtension: "png")
        }

        return nil
    }
}

// MARK: - Drag and Drop

extension TerminalContainerUIView: UIDropInteractionDelegate {
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        session.hasItemsConforming(toTypeIdentifiers: [
            UTType.fileURL.identifier,
            UTType.image.identifier,
        ])
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnter session: any UIDropSession) {
        setDropHighlight(active: true)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession) {
        setDropHighlight(active: false)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession) {
        setDropHighlight(active: false)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        setDropHighlight(active: false)
        _ = terminalView.becomeFirstResponder()
        handleDroppedItemProviders(session.items.map(\.itemProvider))
    }

    func setDropHighlight(active: Bool) {
        if active {
            layer.borderWidth = 2
            layer.borderColor = tintColor.withAlphaComponent(0.6).cgColor
            layer.cornerRadius = 6
        } else {
            layer.borderWidth = 0
            layer.borderColor = nil
            layer.cornerRadius = 0
        }
    }

    func handleDroppedItemProviders(
        _ providers: [NSItemProvider],
        imageStore: TerminalTempImageStore = .shared,
        completion: (() -> Void)? = nil
    ) {
        guard !providers.isEmpty else {
            completion?()
            return
        }

        Task { @MainActor [weak self] in
            var paths: [String] = []
            paths.reserveCapacity(providers.count)
            for provider in providers {
                if let path = await Self.resolveDroppedPath(from: provider, imageStore: imageStore) {
                    paths.append(path)
                }
            }
            guard let self else {
                completion?()
                return
            }
            let bytes = TerminalTransferFormatter.formatPaths(
                paths,
                bracketedPaste: self.terminalView.getTerminal().bracketedPasteMode
            )
            if !bytes.isEmpty {
                self.terminalView.send(bytes)
            }
            completion?()
        }
    }

    private static func resolveDroppedPath(
        from provider: NSItemProvider,
        imageStore: TerminalTempImageStore
    ) async -> String? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let fileURL = await loadLocalFileURL(from: provider) {
            return fileURL.path
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.png.identifier),
           let pngData = await loadDataRepresentation(from: provider, typeIdentifier: UTType.png.identifier),
           !pngData.isEmpty,
           let fileURL = try? imageStore.materialize(imageData: pngData, preferredExtension: "png", prefix: "drop") {
            return fileURL.path
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            if let image = await loadUIImage(from: provider),
               let pngData = image.pngData(),
               !pngData.isEmpty,
               let fileURL = try? imageStore.materialize(imageData: pngData, preferredExtension: "png", prefix: "drop") {
                return fileURL.path
            }
            if let imageData = await loadDataRepresentation(from: provider, typeIdentifier: UTType.image.identifier),
               !imageData.isEmpty {
                let pngData = UIImage(data: imageData)?.pngData() ?? imageData
                if let fileURL = try? imageStore.materialize(imageData: pngData, preferredExtension: "png", prefix: "drop") {
                    return fileURL.path
                }
            }
        }

        return nil
    }

    private static func loadLocalFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let url = item as? URL, url.isFileURL {
                    continuation.resume(returning: url.standardizedFileURL)
                } else if let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil),
                          url.isFileURL {
                    continuation.resume(returning: url.standardizedFileURL)
                } else if let str = item as? String,
                          let url = URL(string: str),
                          url.isFileURL {
                    continuation.resume(returning: url.standardizedFileURL)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadDataRepresentation(
        from provider: NSItemProvider,
        typeIdentifier: String
    ) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    private static func loadUIImage(from provider: NSItemProvider) async -> UIImage? {
        guard provider.canLoadObject(ofClass: UIImage.self) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: UIImage.self) { object, _ in
                continuation.resume(returning: object as? UIImage)
            }
        }
    }
}
#endif

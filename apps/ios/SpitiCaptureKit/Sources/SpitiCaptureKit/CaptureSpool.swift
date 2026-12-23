import Foundation

public enum CaptureSpoolError: LocalizedError, Equatable {
    case containerUnavailable
    case emptyCapture

    public var errorDescription: String? {
        switch self {
        case .containerUnavailable:
            return "Spiti shared container is unavailable."
        case .emptyCapture:
            return "Nothing shareable was found in the selected item."
        }
    }
}

/// Atomic Maildir-style (`spool/tmp/<id>/` -> `spool/new/<id>/`) App Group spool.
public struct CaptureSpool: Sendable {
    public let containerURL: URL

    public init(containerURL: URL) {
        self.containerURL = containerURL
    }

    public static func shared(fileManager: FileManager = .default) throws -> CaptureSpool {
        guard let url = SpitiAppGroup.containerURL(fileManager: fileManager) else {
            throw CaptureSpoolError.containerUnavailable
        }
        return CaptureSpool(containerURL: url)
    }

    public var snapshotURL: URL {
        containerURL.appendingPathComponent("directory-snapshot.json")
    }

    private var spoolTmpDirectory: URL {
        containerURL
            .appendingPathComponent("spool", isDirectory: true)
            .appendingPathComponent("tmp", isDirectory: true)
    }

    private var spoolNewDirectory: URL {
        containerURL
            .appendingPathComponent("spool", isDirectory: true)
            .appendingPathComponent("new", isDirectory: true)
    }

    public func readSnapshot() -> CaptureDirectorySnapshot? {
        guard let data = try? Data(contentsOf: snapshotURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CaptureDirectorySnapshot.self, from: data)
    }

    public func writeSnapshot(_ snapshot: CaptureDirectorySnapshot) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: containerURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: snapshotURL, options: .atomic)
    }

    @discardableResult
    public func enqueue(
        _ draft: CaptureDraft,
        target: CaptureTarget,
        id: UUID = UUID(),
        capturedAt: Date = Date()
    ) throws -> UUID {
        guard !draft.isEmpty else {
            throw CaptureSpoolError.emptyCapture
        }
        let fm = FileManager.default
        try fm.createDirectory(at: spoolTmpDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: spoolNewDirectory, withIntermediateDirectories: true)

        let tmpDir = spoolTmpDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        let blobsDir = tmpDir.appendingPathComponent("blobs", isDirectory: true)
        try fm.createDirectory(at: blobsDir, withIntermediateDirectories: true)

        var attachmentRefs: [CaptureAttachmentRef] = []
        do {
            for (index, staged) in draft.stagedAttachments.enumerated() {
                let safeName = sanitizedBlobFilename(staged.originalFilename, index: index)
                let relative = "blobs/\(safeName)"
                let dest = tmpDir.appendingPathComponent(relative)
                try fm.copyItem(at: staged.fileURL, to: dest)
                attachmentRefs.append(CaptureAttachmentRef(
                    relativeFilename: relative,
                    originalFilename: staged.originalFilename,
                    utTypeIdentifier: staged.utTypeIdentifier
                ))
            }

            let envelope = CaptureEnvelope(
                id: id,
                capturedAt: capturedAt,
                target: target,
                titleOverride: draft.titleOverride?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                noteText: draft.noteText?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                webContext: draft.webContext,
                attachments: attachmentRefs
            )

            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let manifestData = try encoder.encode(envelope)
            let manifestURL = tmpDir.appendingPathComponent("manifest.json")
            try manifestData.write(to: manifestURL, options: .atomic)

            let committedDir = spoolNewDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
            try fm.moveItem(at: tmpDir, to: committedDir)
        } catch {
            try? fm.removeItem(at: tmpDir)
            throw error
        }

        // Clean up temporary staged files after successful commit.
        for staged in draft.stagedAttachments where staged.isTemporary {
            try? fm.removeItem(at: staged.fileURL)
        }

        return id
    }

    public func pendingEnvelopes() throws -> [(envelope: CaptureEnvelope, directoryURL: URL)] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: spoolNewDirectory.path) else {
            return []
        }
        let entries = try fm.contentsOfDirectory(
            at: spoolNewDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var results: [(envelope: CaptureEnvelope, directoryURL: URL)] = []
        for dir in entries {
            let manifestURL = dir.appendingPathComponent("manifest.json")
            guard let data = try? Data(contentsOf: manifestURL),
                  let envelope = try? decoder.decode(CaptureEnvelope.self, from: data) else {
                continue
            }
            results.append((envelope, dir))
        }
        results.sort { lhs, rhs in
            if lhs.envelope.capturedAt != rhs.envelope.capturedAt {
                return lhs.envelope.capturedAt < rhs.envelope.capturedAt
            }
            return lhs.envelope.id.uuidString < rhs.envelope.id.uuidString
        }
        return results
    }

    public func removeEnvelope(at directoryURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: directoryURL.path) {
            try fm.removeItem(at: directoryURL)
        }
    }

    private func sanitizedBlobFilename(_ raw: String, index: Int) -> String {
        let base = URL(fileURLWithPath: raw).lastPathComponent
        let cleaned = base.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = cleaned.isEmpty ? "attachment.bin" : cleaned
        return "\(index)-\(effective)"
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

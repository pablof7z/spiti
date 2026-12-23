import Foundation

public struct FormattedCaptureNote: Equatable, Sendable {
    public let title: String
    public let markdownBody: String
    public let sourceURL: URL?

    public init(title: String, markdownBody: String, sourceURL: URL?) {
        self.title = title
        self.markdownBody = markdownBody
        self.sourceURL = sourceURL
    }
}

public enum CaptureNoteFormatter {
    public static func format(
        envelope: CaptureEnvelope,
        attachmentMarkdowns: [String]
    ) -> FormattedCaptureNote {
        let title = resolveTitle(for: envelope)
        var sections: [String] = ["# \(title)"]

        if let noteText = envelope.noteText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !noteText.isEmpty {
            sections.append(noteText)
        }

        if let web = envelope.webContext {
            let linkLabel = web.title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? web.url.absoluteString
            sections.append("[\(linkLabel)](\(web.url.absoluteString))")
            if let selection = web.selection?.trimmingCharacters(in: .whitespacesAndNewlines),
               !selection.isEmpty {
                let quoted = selection
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .map { "> \($0)" }
                    .joined(separator: "\n")
                sections.append(quoted)
            }
        }

        for attachment in attachmentMarkdowns {
            let trimmed = attachment.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                sections.append(trimmed)
            }
        }

        let body = sections.joined(separator: "\n\n") + "\n"
        return FormattedCaptureNote(
            title: title,
            markdownBody: body,
            sourceURL: envelope.webContext?.url
        )
    }

    private static func resolveTitle(for envelope: CaptureEnvelope) -> String {
        if let override = envelope.titleOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override
        }
        if let webTitle = envelope.webContext?.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !webTitle.isEmpty {
            return webTitle
        }
        if let host = envelope.webContext?.url.host, !host.isEmpty {
            return host
        }
        if let firstLine = envelope.noteText?
            .split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) {
            let clipped = firstLine.count > 72 ? String(firstLine.prefix(72)).trimmingCharacters(in: .whitespaces) : firstLine
            if !clipped.isEmpty {
                return clipped
            }
        }
        if let firstAttachment = envelope.attachments.first {
            let stem = URL(fileURLWithPath: firstAttachment.originalFilename)
                .deletingPathExtension()
                .lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stem.isEmpty {
                return stem
            }
        }
        return "Captured Note"
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}

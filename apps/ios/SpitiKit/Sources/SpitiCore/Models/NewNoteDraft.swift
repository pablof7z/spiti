import Foundation

public struct NewNoteDraft: Codable, Hashable, Sendable {
    public let id: UUID
    public let directory: String
    /// Optional explicit target path (e.g., from Quick Open "Create `projects/foo.md`").
    /// When nil, the path is derived on commit from the typed title or `fallbackSlug`.
    public let explicitPath: String?
    /// Fallback filename slug when no explicit title is present (e.g., `"item"` or `"note"`).
    public let fallbackSlug: String
    /// Initial full markdown (frontmatter + optional template body).
    public let initialMarkdown: String
    /// Display title for pane/tab/breadcrumb chrome before the draft is committed.
    public let displayTitle: String

    public init(
        id: UUID = UUID(),
        directory: String,
        explicitPath: String? = nil,
        fallbackSlug: String = "note",
        initialMarkdown: String = "",
        displayTitle: String = "New Note"
    ) {
        self.id = id
        self.directory = directory
        self.explicitPath = explicitPath
        self.fallbackSlug = fallbackSlug
        self.initialMarkdown = initialMarkdown
        self.displayTitle = displayTitle
    }

    public static func blank(inDirectory directory: String) -> NewNoteDraft {
        NewNoteDraft(directory: directory)
    }

    public static func normalizedComparableBody(_ body: String) -> String {
        if let heading = NoteSummary.leadingTitle(in: body), heading.source.isEmpty {
            return heading.rest.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func normalizedComparableProperties(_ propertiesSource: String) -> String {
        propertiesSource.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func shouldCommit(initialMarkdown: String, currentMarkdown: String) -> Bool {
        if currentMarkdown == initialMarkdown {
            return false
        }
        let initialDoc = NoteDocument(initialMarkdown)
        let currentDoc = NoteDocument(currentMarkdown)
        if normalizedComparableProperties(currentDoc.propertiesSource) != normalizedComparableProperties(initialDoc.propertiesSource) {
            return true
        }
        let normalizedInitialBody = normalizedComparableBody(initialDoc.body)
        let normalizedCurrentBody = normalizedComparableBody(currentDoc.body)
        guard !normalizedCurrentBody.isEmpty else {
            return false
        }
        return normalizedCurrentBody != normalizedInitialBody
    }

    /// True once the user has written body content below the title line or edited properties.
    /// Keeps single-line title edits in memory until the user finishes the title or leaves,
    /// avoiding premature half-typed slugs and orphan files when the user clears the title.
    public static func shouldAutoCommitWhileEditing(initialMarkdown: String, currentMarkdown: String) -> Bool {
        guard shouldCommit(initialMarkdown: initialMarkdown, currentMarkdown: currentMarkdown) else {
            return false
        }
        let initialDoc = NoteDocument(initialMarkdown)
        let currentDoc = NoteDocument(currentMarkdown)
        if normalizedComparableProperties(currentDoc.propertiesSource) != normalizedComparableProperties(initialDoc.propertiesSource) {
            return true
        }
        return normalizedComparableBody(currentDoc.body).contains("\n")
    }
}

import Foundation

public enum SpitiAppGroup {
    public static let identifier = "group.app.pfer.spiti"

    public static func containerURL(fileManager: FileManager = .default) -> URL? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }
}

public struct CaptureWorkspaceID: RawRepresentable, Codable, Equatable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

public struct CaptureDestination: Codable, Equatable, Hashable, Sendable {
    public let workspaceID: CaptureWorkspaceID
    /// Opaque canonical logical folder path produced by the host's `LogicalPathCatalog` (`"/"`, `"/inbox"`, ...).
    public let logicalFolderPath: String

    public init(workspaceID: CaptureWorkspaceID, logicalFolderPath: String) {
        self.workspaceID = workspaceID
        self.logicalFolderPath = logicalFolderPath
    }
}

public enum CaptureTarget: Codable, Equatable, Hashable, Sendable {
    case quickShareDefault
    case explicit(CaptureDestination)
}

public struct CaptureWorkspaceSummary: Codable, Equatable, Identifiable, Sendable {
    public let id: CaptureWorkspaceID
    public let name: String
    /// Canonical logical folder paths starting with `"/"`.
    public let logicalFolderPaths: [String]

    public init(id: CaptureWorkspaceID, name: String, logicalFolderPaths: [String]) {
        self.id = id
        self.name = name
        self.logicalFolderPaths = logicalFolderPaths
    }
}

public struct CaptureDirectorySnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let updatedAt: Date
    public let workspaces: [CaptureWorkspaceSummary]
    /// UI pre-selection hint for `SpitiShareExtension` only; never read by `SpitiQuickShareExtension`.
    public let defaultQuickShare: CaptureDestination?

    public init(
        schemaVersion: Int = CaptureDirectorySnapshot.currentSchemaVersion,
        updatedAt: Date = Date(),
        workspaces: [CaptureWorkspaceSummary],
        defaultQuickShare: CaptureDestination?
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.workspaces = workspaces
        self.defaultQuickShare = defaultQuickShare
    }
}

public struct CaptureAttachmentRef: Codable, Equatable, Sendable {
    /// Relative path inside the envelope directory (e.g. `"blobs/0-IMG_1234.heic"`).
    public let relativeFilename: String
    public let originalFilename: String
    public let utTypeIdentifier: String

    public init(relativeFilename: String, originalFilename: String, utTypeIdentifier: String) {
        self.relativeFilename = relativeFilename
        self.originalFilename = originalFilename
        self.utTypeIdentifier = utTypeIdentifier
    }
}

public struct CaptureWebContext: Codable, Equatable, Sendable {
    public let url: URL
    public let title: String?
    public let selection: String?

    public init(url: URL, title: String? = nil, selection: String? = nil) {
        self.url = url
        self.title = title
        self.selection = selection
    }
}

public struct CaptureEnvelope: Codable, Equatable, Identifiable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let id: UUID
    /// Spool ordering metadata only; never written to note YAML frontmatter.
    public let capturedAt: Date
    public let target: CaptureTarget
    public let titleOverride: String?
    public let noteText: String?
    public let webContext: CaptureWebContext?
    public let attachments: [CaptureAttachmentRef]

    public init(
        schemaVersion: Int = CaptureEnvelope.currentSchemaVersion,
        id: UUID = UUID(),
        capturedAt: Date = Date(),
        target: CaptureTarget,
        titleOverride: String? = nil,
        noteText: String? = nil,
        webContext: CaptureWebContext? = nil,
        attachments: [CaptureAttachmentRef] = []
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.capturedAt = capturedAt
        self.target = target
        self.titleOverride = titleOverride
        self.noteText = noteText
        self.webContext = webContext
        self.attachments = attachments
    }
}

public struct StagedItemProviderFile: Equatable, Sendable {
    public let fileURL: URL
    public let originalFilename: String
    public let utTypeIdentifier: String
    public let isTemporary: Bool

    public init(
        fileURL: URL,
        originalFilename: String,
        utTypeIdentifier: String,
        isTemporary: Bool
    ) {
        self.fileURL = fileURL
        self.originalFilename = originalFilename
        self.utTypeIdentifier = utTypeIdentifier
        self.isTemporary = isTemporary
    }
}

public struct CaptureDraft: Equatable, Sendable {
    public var titleOverride: String?
    public var noteText: String?
    public var webContext: CaptureWebContext?
    public var stagedAttachments: [StagedItemProviderFile]

    public init(
        titleOverride: String? = nil,
        noteText: String? = nil,
        webContext: CaptureWebContext? = nil,
        stagedAttachments: [StagedItemProviderFile] = []
    ) {
        self.titleOverride = titleOverride
        self.noteText = noteText
        self.webContext = webContext
        self.stagedAttachments = stagedAttachments
    }

    public var isEmpty: Bool {
        let hasText = !(noteText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasTitle = !(titleOverride?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return !hasText && !hasTitle && webContext == nil && stagedAttachments.isEmpty
    }
}

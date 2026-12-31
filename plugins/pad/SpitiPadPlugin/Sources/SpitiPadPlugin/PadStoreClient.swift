import Foundation
import SpitiExtensionPoints

/// Typed error returned by `PadStoreClient`.
public enum PadStoreError: LocalizedError, Equatable, Sendable {
    case notFound(String)
    case unavailable(String)
    case superseded(String)
    case invalidInput(String)
    case rejected(String)
    case providerFailure(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let detail),
             .unavailable(let detail),
             .superseded(let detail),
             .invalidInput(let detail),
             .rejected(let detail),
             .providerFailure(let detail):
            return detail
        }
    }
}

public struct PadNoteAnchor: Hashable, Sendable {
    public let startCursor: [UInt8]
    public let endCursor: [UInt8]
    public let exact: String
    public let prefix: String
    public let suffix: String
    public let hintUTF16Start: UInt32

    public init(
        startCursor: [UInt8],
        endCursor: [UInt8],
        exact: String,
        prefix: String,
        suffix: String,
        hintUTF16Start: UInt32
    ) {
        self.startCursor = startCursor
        self.endCursor = endCursor
        self.exact = exact
        self.prefix = prefix
        self.suffix = suffix
        self.hintUTF16Start = hintUTF16Start
    }
}

public struct PadResolvedAnchor: Hashable, Sendable {
    public let status: String
    public let utf16Start: UInt32?
    public let utf16End: UInt32?
    public let exact: String

    public init(status: String, utf16Start: UInt32?, utf16End: UInt32?, exact: String) {
        self.status = status
        self.utf16Start = utf16Start
        self.utf16End = utf16End
        self.exact = exact
    }
}

public struct PadAnswer: Hashable, Sendable {
    public let wording: String
    public let optionID: String?

    public init(wording: String, optionID: String?) {
        self.wording = wording
        self.optionID = optionID
    }
}

public struct PadMessage: Identifiable, Hashable, Sendable {
    public let id: String
    public let role: String
    public let author: String
    public let body: String
    public let atMs: Int64
    public let answer: PadAnswer?

    public init(
        id: String,
        role: String,
        author: String,
        body: String,
        atMs: Int64,
        answer: PadAnswer?
    ) {
        self.id = id
        self.role = role
        self.author = author
        self.body = body
        self.atMs = atMs
        self.answer = answer
    }
}

public struct PadQuestion: Hashable, Sendable {
    public struct Option: Identifiable, Hashable, Sendable {
        public let id: String
        public let wording: String

        public init(id: String, wording: String) {
            self.id = id
            self.wording = wording
        }
    }

    public let options: [Option]

    public init(options: [Option]) {
        self.options = options
    }
}

public struct PadProjectedThread: Hashable, Sendable {
    public let id: String
    public let createdAtMs: Int64
    public let anchor: PadNoteAnchor
    public let messages: [PadMessage]
    public let question: PadQuestion?

    public init(
        id: String,
        createdAtMs: Int64,
        anchor: PadNoteAnchor,
        messages: [PadMessage],
        question: PadQuestion?
    ) {
        self.id = id
        self.createdAtMs = createdAtMs
        self.anchor = anchor
        self.messages = messages
        self.question = question
    }
}

public struct PadProjectionRequest: Hashable, Sendable {
    public let binding: NoteBinding?
    public let expectedDocument: UUID?
    public let basisDocument: UUID?
    public let textRevision: [UInt8]?
    public let anchors: [String: PadNoteAnchor]

    public init(
        binding: NoteBinding?,
        expectedDocument: UUID?,
        basisDocument: UUID?,
        textRevision: [UInt8]?,
        anchors: [String: PadNoteAnchor]
    ) {
        self.binding = binding
        self.expectedDocument = expectedDocument
        self.basisDocument = basisDocument
        self.textRevision = textRevision
        self.anchors = anchors
    }
}

public struct PadProjectionResponse: Hashable, Sendable {
    public let binding: NoteBinding
    public let incarnation: UUID
    public let path: String
    public let threads: [PadProjectedThread]
    public let placements: [String: PadResolvedAnchor]
    public let textRevision: [UInt8]?
    public let markdown: String?

    public init(
        binding: NoteBinding,
        incarnation: UUID,
        path: String,
        threads: [PadProjectedThread],
        placements: [String: PadResolvedAnchor],
        textRevision: [UInt8]?,
        markdown: String?
    ) {
        self.binding = binding
        self.incarnation = incarnation
        self.path = path
        self.threads = threads
        self.placements = placements
        self.textRevision = textRevision
        self.markdown = markdown
    }
}

public struct PadCaptureCommentRequest: Hashable, Sendable {
    public let binding: NoteBinding?
    public let expectedDocument: UUID?
    public let utf16Start: UInt32
    public let utf16End: UInt32
    public let bodyOffset: UInt32
    public let displayedBody: String

    public init(
        binding: NoteBinding?,
        expectedDocument: UUID?,
        utf16Start: UInt32,
        utf16End: UInt32,
        bodyOffset: UInt32,
        displayedBody: String
    ) {
        self.binding = binding
        self.expectedDocument = expectedDocument
        self.utf16Start = utf16Start
        self.utf16End = utf16End
        self.bodyOffset = bodyOffset
        self.displayedBody = displayedBody
    }
}

public struct PadCapturedComment: Hashable, Sendable {
    public let documentID: String
    public let anchor: PadNoteAnchor

    public init(documentID: String, anchor: PadNoteAnchor) {
        self.documentID = documentID
        self.anchor = anchor
    }
}

public struct PadCaptureCommentResponse: Hashable, Sendable {
    public let binding: NoteBinding
    public let incarnation: UUID
    public let path: String
    public let capture: PadCapturedComment

    public init(
        binding: NoteBinding,
        incarnation: UUID,
        path: String,
        capture: PadCapturedComment
    ) {
        self.binding = binding
        self.incarnation = incarnation
        self.path = path
        self.capture = capture
    }
}

public struct PadReviewEntry: Hashable, Sendable {
    public let threadID: String
    public let body: String
    public let answer: PadAnswer?

    public init(threadID: String, body: String, answer: PadAnswer?) {
        self.threadID = threadID
        self.body = body
        self.answer = answer
    }
}

public struct PadReviewNewComment: Hashable, Sendable {
    public let draftID: String
    public let body: String
    public let capture: PadCapturedComment

    public init(draftID: String, body: String, capture: PadCapturedComment) {
        self.draftID = draftID
        self.body = body
        self.capture = capture
    }
}

public struct PadCommitReviewRequest: Hashable, Sendable {
    public let binding: NoteBinding
    public let incarnation: UUID
    public let attempt: UUID
    public let entries: [PadReviewEntry]
    public let comments: [PadReviewNewComment]

    public init(
        binding: NoteBinding,
        incarnation: UUID,
        attempt: UUID,
        entries: [PadReviewEntry],
        comments: [PadReviewNewComment]
    ) {
        self.binding = binding
        self.incarnation = incarnation
        self.attempt = attempt
        self.entries = entries
        self.comments = comments
    }
}

public struct PadCommitReviewResponse: Hashable, Sendable {
    public let binding: NoteBinding
    public let incarnation: UUID
    public let path: String
    public let created: [String: String]

    public init(
        binding: NoteBinding,
        incarnation: UUID,
        path: String,
        created: [String: String]
    ) {
        self.binding = binding
        self.incarnation = incarnation
        self.path = path
        self.created = created
    }
}

public struct PadCreateThreadResult: Hashable, Sendable {
    public let threadID: String

    public init(threadID: String) {
        self.threadID = threadID
    }
}

/// Pure-Swift client boundary for Pad's Rust `PadStore` UniFFI object.
/// Bridged in `apps/ios/Spiti/Bridges/` so `SpitiPadPlugin` never depends on `NotesPeer`.
public protocol PadStoreClient: AnyObject, Sendable {
    @MainActor func documentRevision(for logicalPath: String) -> Int
    func reviewProjection(
        logicalPath: String,
        request: PadProjectionRequest,
        author: String,
        role: String
    ) async throws -> PadProjectionResponse
    func captureComment(
        logicalPath: String,
        request: PadCaptureCommentRequest,
        author: String,
        role: String
    ) async throws -> PadCaptureCommentResponse
    func commitReview(
        logicalPath: String,
        request: PadCommitReviewRequest,
        author: String,
        role: String
    ) async throws -> PadCommitReviewResponse
    func createThread(
        logicalPath: String,
        utf16Start: UInt32,
        utf16End: UInt32,
        body: String?,
        author: String,
        role: String
    ) async throws -> PadCreateThreadResult
    func deleteThread(
        logicalPath: String,
        threadID: String,
        author: String,
        role: String
    ) async throws
}

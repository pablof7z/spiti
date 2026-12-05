import Foundation

enum EditBase: Codable, Equatable {
    case revision(Int)
    case submission(UUID)

    private enum Keys: String, CodingKey { case revision, submissionID }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        if let revision = try fields.decodeIfPresent(Int.self, forKey: .revision) {
            self = .revision(revision)
        } else {
            self = .submission(try fields.decode(UUID.self, forKey: .submissionID))
        }
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Keys.self)
        switch self {
        case .revision(let revision): try fields.encode(revision, forKey: .revision)
        case .submission(let id): try fields.encode(id, forKey: .submissionID)
        }
    }
}

struct Mutation: Codable, Equatable {
    // A previous app build can have a frozen review action in its checkpoint.
    enum Kind: String, Codable { case write, resolveReview }
    let kind: Kind
    let mutationID: UUID
    let noteID: UUID
    var base: EditBase?
    var body: String?
    var expectedRevision: Int?
    var reviewID: UUID?

    init(write noteID: UUID, base: EditBase?, body: String) {
        kind = .write
        mutationID = UUID()
        self.noteID = noteID
        self.base = base
        self.body = body
    }

    private enum Keys: String, CodingKey {
        case kind, mutationID, noteID, base, body, expectedRevision, reviewID
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Keys.self)
        try fields.encode(kind, forKey: .kind)
        try fields.encode(mutationID, forKey: .mutationID)
        try fields.encode(noteID, forKey: .noteID)
        switch kind {
        case .write:
            try fields.encode(base, forKey: .base)
            try fields.encode(body, forKey: .body)
        case .resolveReview:
            try fields.encode(expectedRevision, forKey: .expectedRevision)
            try fields.encode(reviewID, forKey: .reviewID)
        }
    }
}

struct SyncRequest: Codable { let mutation: Mutation? }

struct SharedNote: Codable, Equatable {
    let noteID: UUID
    let revision: Int
    let body: String
}

struct Receipt: Codable, Equatable {
    let mutationID: UUID
    let noteID: UUID
    let revision: Int
}

struct Exchange: Codable {
    let receipt: Receipt?
    let notes: [SharedNote]
    let roster: HouseholdRoster?

    init(receipt: Receipt?, notes: [SharedNote], roster: HouseholdRoster? = nil) {
        self.receipt = receipt
        self.notes = notes
        self.roster = roster
    }
}

enum SyncFailure: Error, Equatable {
    case approvalRequired
    case staleReview
    case invalidRequest
    case requestTooLarge
    case incompatibleState
    case unavailable
}

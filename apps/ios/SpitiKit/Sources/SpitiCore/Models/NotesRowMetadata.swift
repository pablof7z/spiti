import Foundation

public struct NotesRowMetadata: Equatable {
    public struct Field: Equatable {
        public let label: String
        public let text: String
        public var isStatus = false

        public init(label: String, text: String, isStatus: Bool = false) {
            self.label = label
            self.text = text
            self.isStatus = isStatus
        }
    }

    public var showsUnread = false
    public var fields: [Field] = []

    public init(showsUnread: Bool = false, fields: [Field] = []) {
        self.showsUnread = showsUnread
        self.fields = fields
    }
}

public extension WorkspaceEntrySummary {
    static func bulletLinkDescriptions(for entry: WorkspaceEntrySummary?) -> (short: String?, long: String?) {
        guard let entry else { return (nil, nil) }
        let short = entry.shortDescription.flatMap { raw -> String? in
            let normalized = raw
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return normalized.isEmpty ? nil : normalized
        }
        let long = entry.description.flatMap { raw -> String? in
            let normalized = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\r\n", with: "\u{2028}")
                .replacingOccurrences(of: "\n", with: "\u{2028}")
                .replacingOccurrences(of: "\r", with: "\u{2028}")
            return normalized.isEmpty ? nil : normalized
        }
        return (short, long)
    }
}

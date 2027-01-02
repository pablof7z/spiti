import Foundation

public struct PendingSubNote: Hashable, Sendable {
    public let parentPath: String
    public let block: MarkdownBlock

    public init(parentPath: String, block: MarkdownBlock) {
        self.parentPath = parentPath
        self.block = block
    }

    public var title: String {
        block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var initialBody: String { "# \(title)\n" }
}

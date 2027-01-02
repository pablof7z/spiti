import Foundation
import SpitiExtensionPoints

public enum WorkspaceSidebarSelection: Hashable, Codable, Sendable {
    case empty
    case search
    case note(path: String)
    case newDraft(NewNoteDraft)
    case pendingSubNote(path: String, draft: PendingSubNote)
    case pluginPane(PaneDescriptor)
    case pendingURI(title: String)

    private enum CodingKeys: String, CodingKey {
        case kind
        case path
        case pluginPane
    }

    public var persistedSelection: WorkspaceSidebarSelection {
        switch self {
        case .empty, .newDraft, .pendingSubNote, .pendingURI:
            return .empty
        case .search:
            return .search
        case .note(let path):
            return path.isEmpty ? .empty : .note(path: path)
        case .pluginPane(let descriptor):
            return .pluginPane(descriptor)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "empty", "home":
            self = .empty
        case "search":
            self = .search
        case "note":
            let path = try container.decode(String.self, forKey: .path)
            self = path.isEmpty ? .empty : .note(path: path)
        case "pluginPane":
            let descriptor = try container.decode(PaneDescriptor.self, forKey: .pluginPane)
            self = .pluginPane(descriptor)
        default:
            self = .empty
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch persistedSelection {
        case .empty, .newDraft, .pendingSubNote, .pendingURI:
            try container.encode("empty", forKey: .kind)
        case .search:
            try container.encode("search", forKey: .kind)
        case .note(let path):
            try container.encode("note", forKey: .kind)
            try container.encode(path, forKey: .path)
        case .pluginPane(let descriptor):
            try container.encode("pluginPane", forKey: .kind)
            try container.encode(descriptor, forKey: .pluginPane)
        }
    }

    public var activeNotePath: String? {
        switch self {
        case .note(let path):
            return path
        case .empty, .search, .newDraft, .pendingSubNote, .pluginPane, .pendingURI:
            return nil
        }
    }

    public var isPluginPane: Bool {
        if case .pluginPane = self { return true }
        return false
    }

    public var isPendingURI: Bool {
        if case .pendingURI = self { return true }
        return false
    }

    public var pluginPaneDescriptor: PaneDescriptor? {
        if case .pluginPane(let descriptor) = self { return descriptor }
        return nil
    }
}

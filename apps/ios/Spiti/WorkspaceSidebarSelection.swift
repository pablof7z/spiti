import SpitiExtensionPoints
import SwiftUI

enum WorkspaceSidebarSelection: Hashable {
    case empty
    case search
    case note(path: String)
    case newDraft(NewNoteDraft)
    case web(url: String)
    case pluginPane(PaneDescriptor)
    case pendingURI(title: String)

    var activeNotePath: String? {
        switch self {
        case .note(let path):
            return path
        case .empty, .search, .newDraft, .web, .pluginPane, .pendingURI:
            return nil
        }
    }

    var isWeb: Bool {
        if case .web = self { return true }
        return false
    }

    var isPluginPane: Bool {
        if case .pluginPane = self { return true }
        return false
    }

    var isPendingURI: Bool {
        if case .pendingURI = self { return true }
        return false
    }

    var pluginPaneDescriptor: PaneDescriptor? {
        if case .pluginPane(let descriptor) = self { return descriptor }
        return nil
    }

    var webURLString: String? {
        if case .web(let url) = self { return url }
        return nil
    }
}

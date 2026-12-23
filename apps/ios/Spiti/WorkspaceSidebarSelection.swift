import SpitiPluginKit
import SwiftUI

enum WorkspaceSidebarSelection: Hashable {
    case empty
    case search
    case note(path: String)
    case newDraft(NewNoteDraft)
    case web(url: String)
    case pluginPane(PluginPaneDescriptor)
    case pendingURI(title: String)
    case whatsNew(markdown: String)
    case pendingUpdates

    var activeNotePath: String? {
        switch self {
        case .note(let path):
            return path
        case .empty, .search, .newDraft, .web, .pluginPane, .pendingURI, .whatsNew, .pendingUpdates:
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

    var pluginPaneDescriptor: PluginPaneDescriptor? {
        if case .pluginPane(let descriptor) = self { return descriptor }
        return nil
    }

    var isTransientWhatsNew: Bool {
        if case .whatsNew = self { return true }
        return false
    }

    var isTransientUpdatePane: Bool {
        switch self {
        case .whatsNew, .pendingUpdates:
            return true
        case .empty, .search, .note, .newDraft, .web, .pluginPane, .pendingURI:
            return false
        }
    }

    var webURLString: String? {
        if case .web(let url) = self { return url }
        return nil
    }
}

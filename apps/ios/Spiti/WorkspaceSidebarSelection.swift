import SpitiExtensionPoints
import SwiftUI
import SpitiCore

enum WorkspaceSidebarSelection: Hashable {
    case empty
    case search
    case note(path: String)
    case newDraft(NewNoteDraft)
    case pluginPane(PaneDescriptor)
    case pendingURI(title: String)

    var activeNotePath: String? {
        switch self {
        case .note(let path):
            return path
        case .empty, .search, .newDraft, .pluginPane, .pendingURI:
            return nil
        }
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
}

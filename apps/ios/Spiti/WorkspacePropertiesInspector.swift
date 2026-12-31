import SwiftUI
import UIKit
import SpitiCore

struct WorkspacePropertiesInspectorSyncKey: Equatable {
    let isActivePane: Bool
    let canShow: Bool
    let path: String
    let source: String
    let icon: String?
    let isContact: Bool
}

@MainActor
@Observable
final class WorkspacePropertiesInspectorController {
    struct Target {
        let token: UUID
        let path: String
        let source: String
        let isContact: Bool
        let allowsArchiving: Bool
        let pageIcon: String?
        let pageIconImage: UIImage?
        let onSaveIcon: (String?) throws -> Void
        let onChange: (WorkspacePropertyMutation) throws -> NotePropertiesView.ChangeReceipt
    }

    var isPresented: Bool = false
    var activeTarget: Target?
    var selectedTabID: String = "info"

    var canPresent: Bool {
        activeTarget != nil
    }

    func setPresented(_ presented: Bool) {
        let resolved = presented && canPresent
        if isPresented != resolved {
            isPresented = resolved
        }
    }

    func update(target: Target) {
        if let existing = activeTarget,
           existing.token != target.token || existing.path != target.path {
            isPresented = false
        }
        activeTarget = target
    }

    func clear(token: UUID) {
        if activeTarget?.token == token {
            activeTarget = nil
            isPresented = false
        }
    }
}

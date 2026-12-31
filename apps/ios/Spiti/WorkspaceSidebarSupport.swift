import UIKit
import SpitiCore

enum WorkspaceSidebarMode: Equatable {
    case fullSidebar
    case compactDrawer
    case pathMultiPicker
}

struct SidebarPinnedCommandItem: Equatable, Hashable, Sendable {
    let resolved: ResolvedPinnedCommand
    let title: String
    let systemImage: String
}

final class ModifierFlagsTrackingGestureRecognizer: UIGestureRecognizer {
    var latestModifierFlags: UIKeyModifierFlags = []

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        latestModifierFlags = event.modifierFlags
        state = .failed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        latestModifierFlags = event.modifierFlags
        state = .failed
    }
}

enum WorkspaceSidebarDropTargetKind: Equatable {
    case topNonHome
    case home
    case pinnedSection
    case note(WorkspaceSidebarNode)
    case notesEmptyArea
    case outsideDropArea
}

enum WorkspaceSidebarDropPayload: Equatable {
    case notes([WorkspaceSidebarNode])
    case pinned([String])
}

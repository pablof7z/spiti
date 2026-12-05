import Foundation
import SwiftUI
import UIKit

enum HighContrastTint {
    static let accent = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0.30, green: 0.28, blue: 0.80, alpha: 1)
        }
        return UIColor(red: 0.22, green: 0.20, blue: 0.68, alpha: 1)
    })
}

enum NoteSyncIndicator: Equatable {
    case none
    case waiting
    case needsAttention

    var label: String? {
        switch self {
        case .none: return nil
        case .waiting: return "Waiting to sync"
        case .needsAttention: return "Needs attention"
        }
    }

    var systemImage: String? {
        switch self {
        case .none: return nil
        case .waiting: return "arrow.up.circle"
        case .needsAttention: return "exclamationmark.triangle.fill"
        }
    }
}

struct NoteSummary: Equatable {
    let title: String
    let preview: String?
    let syncIndicator: NoteSyncIndicator

    init(text: String, pending: Bool, blocked: Bool, showsApproval: Bool) {
        let nonEmptyLines = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        self.title = nonEmptyLines.first ?? "Untitled"
        self.preview = nonEmptyLines.count > 1 ? nonEmptyLines[1] : nil

        if !showsApproval || !pending {
            self.syncIndicator = .none
        } else if blocked {
            self.syncIndicator = .needsAttention
        } else {
            self.syncIndicator = .waiting
        }
    }
}

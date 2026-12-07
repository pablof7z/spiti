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

    static let secondaryText = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(white: 0.72, alpha: 1)
        }
        return UIColor(white: 0.36, alpha: 1)
    })

    static let linkText = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0.48, green: 0.68, blue: 1.0, alpha: 1)
        }
        return UIColor(red: 0.16, green: 0.25, blue: 0.72, alpha: 1)
    })

    static let overdueText = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 1.0, green: 0.48, blue: 0.46, alpha: 1)
        }
        return UIColor(red: 0.74, green: 0.12, blue: 0.12, alpha: 1)
    })

    static let todayText = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 1.0, green: 0.72, blue: 0.30, alpha: 1)
        }
        return UIColor(red: 0.64, green: 0.34, blue: 0.0, alpha: 1)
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
    let isUntitled: Bool
    let syncIndicator: NoteSyncIndicator

    private static let mentionPattern = try! NSRegularExpression(
        pattern: #"\[(@[^\[\]\r\n]+)\]\(household-member:[0-9a-fA-F-]{36}\)"#
    )
    private static let leadingSyntaxPattern = try! NSRegularExpression(
        pattern: #"^(?:[ \t]*)(?:#{1,6}[ \t]+|[-+*][ \t]+\[[ xX]\](?:[ \t]+|$)|[-+*][ \t]+|\d+[.)][ \t]+|>[ \t]*)"#
    )
    private static let boldPattern = try! NSRegularExpression(
        pattern: #"\*\*(?![\s*])((?:[^*\r\n]|\*(?!\*))+?)(?<!\s)\*\*"#
    )
    private static let italicPattern = try! NSRegularExpression(
        pattern: #"(?<!\*)\*(?![\s*])([^*\r\n]+?)(?<!\s)\*(?!\*)"#
    )
    private static let strikePattern = try! NSRegularExpression(
        pattern: #"~~(?![\s~])([^~\r\n]+?)(?<!\s)~~"#
    )
    private static let codePattern = try! NSRegularExpression(
        pattern: #"`([^`\r\n]+)`"#
    )

    static func plainLine(from line: Substring) -> String {
        var result = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }
        let replace: (NSRegularExpression, String) -> Void = { regex, template in
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        replace(mentionPattern, "$1")
        replace(leadingSyntaxPattern, "")
        replace(boldPattern, "$1")
        replace(italicPattern, "$1")
        replace(strikePattern, "$1")
        replace(codePattern, "$1")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func plainText(from markdown: String) -> String {
        markdown
            .split(whereSeparator: \.isNewline)
            .map(plainLine(from:))
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    init(text: String, pending: Bool, blocked: Bool, showsApproval: Bool) {
        let nonEmptyLines = text
            .split(whereSeparator: \.isNewline)
            .map(Self.plainLine(from:))
            .filter { !$0.isEmpty }

        self.isUntitled = nonEmptyLines.isEmpty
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

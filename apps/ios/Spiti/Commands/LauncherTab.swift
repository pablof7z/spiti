import Foundation
import SpitiCore

enum LauncherTab: Int, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case pinned = 1
    case recent = 2
    case commands = 3
    case paths = 4

    var id: Int { rawValue }

    var systemImage: String {
        switch self {
        case .pinned: return "pin"
        case .recent: return "clock"
        case .commands: return "command"
        case .paths: return "folder"
        }
    }

    var selectedSystemImage: String {
        switch self {
        case .pinned: return "pin.fill"
        case .recent: return "clock.fill"
        case .commands: return "command"
        case .paths: return "folder.fill"
        }
    }

    var title: String {
        switch self {
        case .pinned: return "Pinned"
        case .recent: return "Recent"
        case .commands: return "Commands"
        case .paths: return "Paths"
        }
    }

    var wireValue: String {
        switch self {
        case .pinned: return "pinned"
        case .recent: return "recent"
        case .commands: return "commands"
        case .paths: return "paths"
        }
    }

    init?(wireValue: String) {
        switch wireValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "pinned": self = .pinned
        case "recent": self = .recent
        case "commands": self = .commands
        case "paths": self = .paths
        default: return nil
        }
    }

    var shortcutHint: String {
        "⌘\(rawValue)"
    }
}

enum CommandPalettePathFormatter {
    static func relativePath(for rawPath: String) -> String {
        if let normalized = WorkspacePath.normalize(rawPath) {
            return normalized
        }
        return String(rawPath.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "/" }))
    }

    static func fullFilePath(for rawPath: String, mirrorFolderURL: URL) -> String {
        let relative = relativePath(for: rawPath)
        guard !relative.isEmpty else { return mirrorFolderURL.path }
        return mirrorFolderURL.appendingPathComponent(relative, isDirectory: false).path
    }

    static func uri(
        for rawPath: String,
        in catalog: LogicalPathCatalog = .empty,
        workspaceName: String?
    ) -> String? {
        let relative = relativePath(for: rawPath)
        let logical = catalog.logicalPath(forStorage: relative)
        let address = SpitiWorkspaceAddress.forWorkspaceName(workspaceName)
        return SpitiNoteDeepLink(workspaceAddress: address, path: logical)?.uri.absoluteString
    }
}

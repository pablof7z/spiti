import Foundation

/// Open command identifier namespace. Well-known built-in IDs live here as typed constants;
/// dynamic group-switch commands and plugin commands (`plugin.<pluginID>.<commandID>`) share
/// the exact same `CommandTarget.command(id:)` case.
enum CommandID {
    // General
    static let newNote = "workspace.new-note"
    static let newContact = "workspace.new-contact"
    static let newView = "workspace.new-view"
    static let newTemplate = "workspace.new-template"
    static let saveNote = "note.save"
    static let insertInlineView = "note.insert-inline-view"
    static let insertKanbanColumn = "kanban.insert-column"
    static let settings = "app.settings"
    static let resetAllHotkeys = "settings.reset-all-hotkeys"
    static let addDevice = "app.add-device"
    static let close = "window.close"
    static let newWindow = "window.new"
    static let openFolder = "workspace.open-folder"
    static let openURI = "workspace.open-uri"
    static let switchGroup = "workspace.switch-group"
    static let clipboardCopy = "clipboard.copy"

    // Path actions
    static let togglePinNote = "note.toggle-pin"
    static let pageSettings = "note.page-settings"
    static let copyURI = "note.copy-uri"
    static let copyFullPath = "note.copy-full-path"
    static let copyMarkdown = "note.copy-markdown"
    static let archiveNote = "note.archive"
    static let deleteNote = "note.delete"

    // Search & Launcher
    static let launcher = "launcher.open"
    static let searchWorkspace = "workspace.search"
    static let launcherTogglePin = "launcher.toggle-pin"
    static let launcherRecordHotkey = "launcher.record-hotkey"

    // Navigation
    static let back = "navigation.back"
    static let forward = "navigation.forward"
    static let focusLocationBar = "navigation.focus-location-bar"
    static let toggleSidebar = "navigation.toggle-sidebar"
    static let toggleProperties = "navigation.toggle-properties"
    static let toggleHiddenPaths = "navigation.toggle-hidden-paths"
    static let goHome = "navigation.home"
    static let calendarToday = "calendar.today"

    // Tabs (Mac)
    static let newTab = "tabs.new"
    static let reopenClosedTab = "tabs.reopen-closed"
    static let previousTab = "tabs.previous"
    static let nextTab = "tabs.next"
    static let selectTab1 = "tabs.select-1"
    static let selectTab2 = "tabs.select-2"
    static let selectTab3 = "tabs.select-3"
    static let selectTab4 = "tabs.select-4"
    static let selectTab5 = "tabs.select-5"
    static let selectTab6 = "tabs.select-6"
    static let selectTab7 = "tabs.select-7"
    static let selectTab8 = "tabs.select-8"
    static let selectTab9 = "tabs.select-9"

    static let numberedTabIDs: [String] = [
        selectTab1, selectTab2, selectTab3, selectTab4, selectTab5,
        selectTab6, selectTab7, selectTab8, selectTab9,
    ]

    static func selectTab(index: Int) -> String? {
        guard numberedTabIDs.indices.contains(index) else { return nil }
        return numberedTabIDs[index]
    }

    static func tabIndex(for id: String) -> Int? {
        numberedTabIDs.firstIndex(of: id)
    }

    // Split Panes (Mac)
    static let splitVertically = "panes.split-vertically"
    static let splitHorizontally = "panes.split-horizontally"
    static let focusPaneLeft = "panes.focus-left"
    static let focusPaneRight = "panes.focus-right"
    static let focusPaneUp = "panes.focus-up"
    static let focusPaneDown = "panes.focus-down"

    // Layouts
    static let layoutDeleteCurrent = "layout.delete-current"
    static let layoutSwitch = "layout.switch"

    // Editor
    static let editorToggleBold = "editor.toggle-bold"
    static let editorToggleBullet = "editor.toggle-bullet"
    static let editorToggleChecklist = "editor.toggle-checklist"
    static let editorHeading1 = "editor.heading-1"
    static let editorHeading2 = "editor.heading-2"
    static let editorHeading3 = "editor.heading-3"
    static let editorBody = "editor.body"
    static let editorCreatePage = "editor.create-page"
    static let editorAttachPhoto = "editor.attach-photo"
    static let editorTakePhoto = "editor.take-photo"
    static let editorRecordVoiceNote = "editor.record-voice-note"
    static let editorChooseFile = "editor.choose-file"
    static let editorToggleToolbar = "editor.toggle-toolbar"

    enum PluginCommandValidationError: LocalizedError, Equatable, Sendable {
        case invalidPluginID(String)
        case invalidLocalActionID(pluginID: String, actionID: String)
        case duplicateCanonicalID(String)
        case mismatchedActionOwner(String, String)

        var errorDescription: String? {
            switch self {
            case .invalidPluginID(let pluginID):
                return "Invalid plugin ID '\(pluginID)' (expected lowercase [a-z0-9_-]+)"
            case .invalidLocalActionID(let pluginID, let actionID):
                return "Invalid local action ID '\(actionID)' for plugin '\(pluginID)' (expected unqualified lowercase [a-z0-9_-]+ without '.')"
            case .duplicateCanonicalID(let canonicalID):
                return "Duplicate canonical plugin command ID '\(canonicalID)'"
            case .mismatchedActionOwner(let canonicalID, let pluginID):
                return "Plugin '\(pluginID)' cannot register a composer for '\(canonicalID)'."
            }
        }
    }

    private static func isValidUnqualifiedSegment(_ value: String) -> Bool {
        guard !value.isEmpty, !value.contains(".") else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 97 && scalar.value <= 122) // a-z
                || (scalar.value >= 48 && scalar.value <= 57) // 0-9
                || scalar == "-" || scalar == "_"
        }
    }

    /// Validates an unqualified local action ID and constructs `plugin.<pluginID>.<actionID>`.
    /// Rejects already-qualified IDs (e.g. `pad.comment` or `plugin.pad.comment`).
    static func validatedPluginCommandID(
        pluginID: String,
        localActionID: String
    ) throws -> String {
        let p = pluginID.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = localActionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidUnqualifiedSegment(p) else {
            throw PluginCommandValidationError.invalidPluginID(pluginID)
        }
        guard isValidUnqualifiedSegment(a) else {
            throw PluginCommandValidationError.invalidLocalActionID(pluginID: p, actionID: localActionID)
        }
        return "plugin.\(p).\(a)"
    }

    static func plugin(pluginID: String, commandID: String) -> String {
        let p = pluginID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let c = commandID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "plugin.\(p).\(c)"
    }

    static func isPluginCommand(_ id: String) -> Bool {
        id.hasPrefix("plugin.")
    }

    static func pluginID(for commandID: String) -> String {
        let normalized = normalize(commandID)
        if normalized.hasPrefix("plugin.") {
            let rest = normalized.dropFirst("plugin.".count)
            if let dot = rest.firstIndex(of: ".") {
                return String(rest[..<dot])
            }
        }
        return "builtin"
    }

    static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

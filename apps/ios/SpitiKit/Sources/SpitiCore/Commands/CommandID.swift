import Foundation

/// Open command identifier namespace. Well-known built-in IDs live here as typed constants;
/// dynamic group-switch commands and plugin commands (`plugin.<pluginID>.<commandID>`) share
/// the exact same `CommandTarget.command(id:)` case.
public enum CommandID {
    // General
    public static let newNote = "workspace.new-note"
    public static let newContact = "workspace.new-contact"
    public static let newView = "workspace.new-view"
    public static let newTemplate = "workspace.new-template"
    public static let saveNote = "note.save"
    public static let insertInlineView = "note.insert-inline-view"
    public static let insertKanbanColumn = "kanban.insert-column"
    public static let settings = "app.settings"
    public static let resetAllHotkeys = "settings.reset-all-hotkeys"
    public static let addDevice = "app.add-device"
    public static let close = "window.close"
    public static let newWindow = "window.new"
    public static let openFolder = "workspace.open-folder"
    public static let openURI = "workspace.open-uri"
    public static let switchGroup = "workspace.switch-group"
    public static let clipboardCopy = "clipboard.copy"

    // Path actions
    public static let togglePinNote = "note.toggle-pin"
    public static let pageSettings = "note.page-settings"
    public static let copyURI = "note.copy-uri"
    public static let copyFullPath = "note.copy-full-path"
    public static let copyMarkdown = "note.copy-markdown"
    public static let archiveNote = "note.archive"
    public static let deleteNote = "note.delete"

    // Search & Launcher
    public static let launcher = "launcher.open"
    public static let searchWorkspace = "workspace.search"
    public static let launcherTogglePin = "launcher.toggle-pin"
    public static let launcherRecordHotkey = "launcher.record-hotkey"

    // Navigation
    public static let back = "navigation.back"
    public static let forward = "navigation.forward"
    public static let focusLocationBar = "navigation.focus-location-bar"
    public static let toggleSidebar = "navigation.toggle-sidebar"
    public static let toggleProperties = "navigation.toggle-properties"
    public static let toggleHiddenPaths = "navigation.toggle-hidden-paths"
    public static let goHome = "navigation.home"
    public static let calendarToday = "calendar.today"

    // Tabs (Mac)
    public static let newTab = "tabs.new"
    public static let reopenClosedTab = "tabs.reopen-closed"
    public static let previousTab = "tabs.previous"
    public static let nextTab = "tabs.next"
    public static let selectTab1 = "tabs.select-1"
    public static let selectTab2 = "tabs.select-2"
    public static let selectTab3 = "tabs.select-3"
    public static let selectTab4 = "tabs.select-4"
    public static let selectTab5 = "tabs.select-5"
    public static let selectTab6 = "tabs.select-6"
    public static let selectTab7 = "tabs.select-7"
    public static let selectTab8 = "tabs.select-8"
    public static let selectTab9 = "tabs.select-9"

    public static let numberedTabIDs: [String] = [
        selectTab1, selectTab2, selectTab3, selectTab4, selectTab5,
        selectTab6, selectTab7, selectTab8, selectTab9,
    ]

    public static func selectTab(index: Int) -> String? {
        guard numberedTabIDs.indices.contains(index) else { return nil }
        return numberedTabIDs[index]
    }

    public static func tabIndex(for id: String) -> Int? {
        numberedTabIDs.firstIndex(of: id)
    }

    // Split Panes (Mac)
    public static let splitVertically = "panes.split-vertically"
    public static let splitHorizontally = "panes.split-horizontally"
    public static let focusPaneLeft = "panes.focus-left"
    public static let focusPaneRight = "panes.focus-right"
    public static let focusPaneUp = "panes.focus-up"
    public static let focusPaneDown = "panes.focus-down"

    // Layouts
    public static let layoutDeleteCurrent = "layout.delete-current"
    public static let layoutSwitch = "layout.switch"

    // Editor
    public static let editorToggleBold = "editor.toggle-bold"
    public static let editorToggleBullet = "editor.toggle-bullet"
    public static let editorToggleChecklist = "editor.toggle-checklist"
    public static let editorHeading1 = "editor.heading-1"
    public static let editorHeading2 = "editor.heading-2"
    public static let editorHeading3 = "editor.heading-3"
    public static let editorBody = "editor.body"
    public static let editorCreatePage = "editor.create-page"
    public static let editorAttachPhoto = "editor.attach-photo"
    public static let editorTakePhoto = "editor.take-photo"
    public static let editorRecordVoiceNote = "editor.record-voice-note"
    public static let editorChooseFile = "editor.choose-file"
    public static let editorToggleToolbar = "editor.toggle-toolbar"

    public enum PluginCommandValidationError: LocalizedError, Equatable, Sendable {
        case invalidPluginID(String)
        case invalidLocalActionID(pluginID: String, actionID: String)
        case duplicateCanonicalID(String)
        case mismatchedActionOwner(String, String)

        public var errorDescription: String? {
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
    public static func validatedPluginCommandID(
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

    public static func plugin(pluginID: String, commandID: String) -> String {
        let p = pluginID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let c = commandID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "plugin.\(p).\(c)"
    }

    public static func isPluginCommand(_ id: String) -> Bool {
        id.hasPrefix("plugin.")
    }

    public static func pluginID(for commandID: String) -> String {
        let normalized = normalize(commandID)
        if normalized.hasPrefix("plugin.") {
            let rest = normalized.dropFirst("plugin.".count)
            if let dot = rest.firstIndex(of: ".") {
                return String(rest[..<dot])
            }
        }
        return "builtin"
    }

    public static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

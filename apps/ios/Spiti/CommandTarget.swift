import Foundation
import Observation

/// Open command identifier namespace. Well-known built-in IDs live here as typed constants;
/// dynamic group-switch commands and plugin commands (`plugin.<pluginID>.<commandID>`) share
/// the exact same `CommandTarget.command(id:)` case.
enum CommandID {
    // General
    static let newNote = "workspace.new-note"
    static let newNoteRoot = "workspace.new-note-root"
    static let newContact = "workspace.new-contact"
    static let newView = "workspace.new-view"
    static let newTemplate = "workspace.new-template"
    static let saveNote = "note.save"
    static let insertInlineView = "note.insert-inline-view"
    static let insertKanbanColumn = "kanban.insert-column"
    static let settings = "app.settings"
    static let addDevice = "app.add-device"
    static let close = "window.close"
    static let newWindow = "window.new"
    static let openFolder = "workspace.open-folder"
    static let openInNewWindow = "window.open-in-new"

    // Search & Launcher
    static let launcher = "launcher.open"
    static let searchWorkspace = "workspace.search"
    static let findInAllNotes = "workspace.find-all"
    static let launcherTogglePin = "launcher.toggle-pin"
    static let launcherRecordHotkey = "launcher.record-hotkey"
    static let launcherSavePreset = "launcher.save-preset"

    // Navigation
    static let back = "navigation.back"
    static let forward = "navigation.forward"
    static let focusLocationBar = "navigation.focus-location-bar"
    static let toggleSidebar = "navigation.toggle-sidebar"
    static let toggleProperties = "navigation.toggle-properties"
    static let toggleHiddenPaths = "navigation.toggle-hidden-paths"
    static let goHome = "navigation.home"
    static let goSearch = "navigation.search"
    static let calendarToday = "calendar.today"

    // Tabs (Mac)
    static let newTab = "tabs.new"
    static let newBrowserTab = "tabs.new-browser"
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

    static func editorAction(for commandID: String) -> EditorCommandAction? {
        switch normalize(commandID) {
        case editorToggleBold: return .toggleBold
        case editorToggleBullet: return .toggleBullet
        case editorToggleChecklist: return .toggleChecklist
        case editorHeading1: return .heading(.h1)
        case editorHeading2: return .heading(.h2)
        case editorHeading3: return .heading(.h3)
        case editorBody: return .heading(.body)
        case editorCreatePage: return .createPageFromSelection
        case editorAttachPhoto: return .attach(.photoLibrary)
        case editorTakePhoto: return .attach(.takePhoto)
        case editorRecordVoiceNote: return .attach(.recordVoiceNote)
        case editorChooseFile: return .attach(.chooseFile)
        default: return nil
        }
    }

    enum PluginCommandValidationError: LocalizedError, Equatable, Sendable {
        case invalidPluginID(String)
        case invalidLocalActionID(pluginID: String, actionID: String)
        case duplicateCanonicalID(String)

        var errorDescription: String? {
            switch self {
            case .invalidPluginID(let pluginID):
                return "Invalid plugin ID '\(pluginID)' (expected lowercase [a-z0-9_-]+)"
            case .invalidLocalActionID(let pluginID, let actionID):
                return "Invalid local action ID '\(actionID)' for plugin '\(pluginID)' (expected unqualified lowercase [a-z0-9_-]+ without '.')"
            case .duplicateCanonicalID(let canonicalID):
                return "Duplicate canonical plugin command ID '\(canonicalID)'"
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

    static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Single canonical identity for every bindable, pinnable, MRU-tracked, and runnable target in Spiti+.
enum CommandTarget: Codable, Hashable, Sendable {
    /// Any global, built-in, contextual active-note, group-switch, or plugin command.
    case command(id: String)
    /// Canonical logical path (note, folder, or mounted plugin path — resolved via `LogicalPathCatalog`).
    case path(CanonicalLogicalPath)
    /// A command bound to a specific canonical logical path scope.
    case scopedCommand(commandID: String, scopePath: CanonicalLogicalPath)
    /// A path-scoped quick action anchored to a specific canonical logical path.
    case quickAction(
        definedAtScopePath: CanonicalLogicalPath,
        actionID: String,
        anchorScopePath: CanonicalLogicalPath
    )
    /// Instantiate a template in a fixed scope or in the active directory.
    case template(path: CanonicalLogicalPath, scope: CanonicalLogicalPath?)
    /// A saved pre-filled launcher invocation ("meta-command").
    case launcherPreset(id: UUID)

    static func globalCommand(_ id: String) -> CommandTarget {
        .command(id: CommandID.normalize(id))
    }

    static func logicalPath(_ rawPath: String) -> CommandTarget {
        .path(CanonicalLogicalPath(rawPath))
    }

    static func boundCommand(id: String, scopePath: String) -> CommandTarget {
        boundCommand(id: id, scope: CanonicalLogicalPath(scopePath))
    }

    static func boundCommand(id: String, scope: CanonicalLogicalPath) -> CommandTarget {
        .scopedCommand(commandID: CommandID.normalize(id), scopePath: scope)
    }

    static func quickAction(resolved: ResolvedPathQuickAction) -> CommandTarget {
        .quickAction(
            definedAtScopePath: CanonicalLogicalPath(resolved.definedAtScopePath),
            actionID: CommandID.normalize(resolved.action.id),
            anchorScopePath: CanonicalLogicalPath(resolved.anchorScopePath)
        )
    }

    var isPath: Bool {
        if case .path = self { return true }
        return false
    }

    var storageID: String {
        switch self {
        case .command(let id):
            return "cmd:\(id)"
        case .path(let path):
            return "path:\(path.rawValue)"
        case .scopedCommand(let commandID, let scopePath):
            return "scoped-cmd:\(commandID)@\(scopePath.rawValue)"
        case .quickAction(let definedAt, let actionID, let anchor):
            return "qa:\(definedAt.rawValue)::\(actionID)@\(anchor.rawValue)"
        case .template(let path, let scope):
            return "template:\(path.rawValue.utf8.count):\(path.rawValue)\(scope?.rawValue ?? "")"
        case .launcherPreset(let id):
            return "preset:\(id.uuidString.lowercased())"
        }
    }
}

// MARK: - Persistent Launcher Presets & Ephemeral Presentation State

/// Persistent, serializable launcher state saved in a `LauncherPreset`.
struct LauncherPresetSpec: Codable, Equatable, Hashable, Sendable {
    var tab: LauncherTab
    var scopePath: CanonicalLogicalPath?
    var query: String

    init(
        tab: LauncherTab = .recent,
        scopePath: CanonicalLogicalPath? = nil,
        query: String = ""
    ) {
        self.tab = tab
        self.scopePath = scopePath
        self.query = query
    }

    /// Human-readable summary shared by Launcher rows, Settings rows, and catalog metadata.
    var summarySubtitle: String {
        var parts: [String] = [tab.title]
        if let scopePath, !scopePath.isRoot {
            parts.append(scopePath.rawValue)
        }
        if !query.isEmpty {
            parts.append("“\(query)”")
        }
        return parts.joined(separator: " · ")
    }
}

/// Named, partially-applied launcher invocation ("meta-command") atomically owned by `KeymapStore`.
struct LauncherPreset: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: UUID
    var title: String
    var spec: LauncherPresetSpec

    init(id: UUID = UUID(), title: String, spec: LauncherPresetSpec) {
        self.id = id
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.spec = spec
    }
}

enum LauncherQuerySelection: String, Codable, Hashable, Sendable {
    case end
    case selectAll
}

/// Constrained prompt mode for parameterized commands (e.g. plugin mount needing a target path).
/// Submitting calls `WorkspaceCommandRouter.shared.dispatch(prompt.target, input: typedInput)`.
struct LauncherCommandPrompt: Equatable, Hashable, Sendable {
    let target: CommandTarget
    let title: String
    let verb: String
}

/// Ephemeral runtime presentation state owned by `WorkspaceViews` and bound into `LauncherView`.
struct LauncherPresentationState: Equatable, Sendable {
    var spec: LauncherPresetSpec
    var querySelection: LauncherQuerySelection
    var selectionToken: UUID
    var commandPrompt: LauncherCommandPrompt?

    init(
        spec: LauncherPresetSpec = LauncherPresetSpec(),
        querySelection: LauncherQuerySelection = .end,
        selectionToken: UUID = UUID(),
        commandPrompt: LauncherCommandPrompt? = nil
    ) {
        self.spec = spec
        self.querySelection = querySelection
        self.selectionToken = selectionToken
        self.commandPrompt = commandPrompt
    }
}

/// Owns the optional active `LauncherPresentationState` together with the frozen last-active snapshot.
/// While a compact `.sheet` is animating out (`active == nil`), SwiftUI keeps reading and occasionally
/// writing to the presentation binding (for example `TabView` paging layout during keyboard dismissal).
/// Freezing `presentedValue` avoids regenerating `selectionToken` or flash-resetting UI mid-dismissal,
/// and ignoring writes while `active == nil` guarantees a dismissing sheet can never resurrect itself.
struct LauncherSessionState: Equatable, Sendable {
    private(set) var active: LauncherPresentationState?
    private(set) var lastActive: LauncherPresentationState

    static let dismissedFallback = LauncherPresentationState(
        spec: LauncherPresetSpec(),
        querySelection: .end,
        selectionToken: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
        commandPrompt: nil
    )

    init(active: LauncherPresentationState? = nil) {
        self.active = active
        self.lastActive = active ?? Self.dismissedFallback
    }

    var isOpen: Bool { active != nil }

    var presentedValue: LauncherPresentationState {
        active ?? lastActive
    }

    mutating func open(_ state: LauncherPresentationState = LauncherPresentationState()) {
        active = state
        lastActive = state
    }

    mutating func dismiss() {
        active = nil
    }

    mutating func updateIfOpen(_ next: LauncherPresentationState) {
        guard active != nil else { return }
        active = next
        lastActive = next
    }
}

/// Observable controller that decouples `isOpen` (observed by `WorkspaceView`) from
/// `presentation` (observed only inside `LauncherView`), so typing in the omnibar
/// never invalidates the root workspace view, toolbar, sidebar, or active editor.
@Observable
@MainActor
final class LauncherSessionController {
    private(set) var isOpen: Bool = false
    var presentation: LauncherPresentationState = LauncherSessionState.dismissedFallback

    func open(_ state: LauncherPresentationState = LauncherPresentationState()) {
        presentation = state
        if !isOpen {
            isOpen = true
        }
    }

    func dismiss() {
        if isOpen {
            isOpen = false
        }
    }
}

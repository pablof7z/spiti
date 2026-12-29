import SpitiPluginKit
import Foundation
import Observation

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
    static let launcherSavePreset = "launcher.save-preset"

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
    static let layoutNew = "layout.new"
    static let layoutEditCurrent = "layout.edit-current"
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

/// Canonical parameter IDs for the built-in `workspace.new-note` parameterized command.
enum NewNoteCommandArgs {
    static let template = "template"
    static let directory = "directory"
    static let title = "title"
}

/// Canonical parameter IDs for the built-in `layout.switch` parameterized command.
enum LayoutSwitchArgs {
    static let layout = "layout"
}

/// Canonical parameter IDs for the built-in `clipboard.copy` parameterized command.
enum ClipboardCopyArgs {
    static let text = "text"
}

extension CanonicalLogicalPath.Relocation {
    func rewriteCommandPathArgument(_ argument: CommandValue) -> CommandValue {
        guard let value = argument.stringValue, let current = CanonicalLogicalPath(absoluteReference: value) else {
            return argument
        }
        let mapped = resolve(current)
        return mapped == current ? argument : .string(mapped.authoredPath)
    }
}

/// Single canonical identity for every bindable, pinnable, MRU-tracked, and runnable target in Spiti+.
enum CommandTarget: Codable, Hashable, Sendable {
    /// Any global, built-in, contextual active-note, group-switch, or plugin command.
    case command(id: String)
    /// A partially-applied command with non-empty bound arguments (empty args collapse to `.command(id:)`).
    case parameterizedCommand(id: String, boundArguments: [String: CommandValue])
    /// A saved pre-filled launcher invocation ("meta-command").
    case launcherPreset(id: UUID)
    /// A saved command pipeline.
    case pipeline(id: UUID)

    static func globalCommand(_ id: String) -> CommandTarget {
        .command(id: CommandID.normalize(id))
    }

    /// Canonical factory that collapses empty `boundArguments` to `.command(id:)` so
    /// unbound commands never have two distinct identities.
    static func command(id: String, boundArguments: [String: CommandValue]) -> CommandTarget {
        let normalizedID = CommandID.normalize(id)
        let cleaned = boundArguments.reduce(into: [String: CommandValue]()) { acc, pair in
            let k = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty, pair.value.isBoundValue {
                acc[k] = pair.value
            }
        }
        if cleaned.isEmpty {
            return .command(id: normalizedID)
        }
        return .parameterizedCommand(id: normalizedID, boundArguments: cleaned)
    }

    static func openURI(_ uri: String, extraArguments: [String: CommandValue] = [:]) -> CommandTarget {
        var args = extraArguments
        args["uri"] = .string(uri)
        return command(id: CommandID.openURI, boundArguments: args)
    }

    static func openPath(_ path: CanonicalLogicalPath) -> CommandTarget {
        openURI(path.authoredPath)
    }

    var openLogicalPath: CanonicalLogicalPath? {
        guard case .parameterizedCommand(let id, let args) = self,
              id == CommandID.openURI,
              let uri = args["uri"]?.stringValue,
              let canonical = CanonicalLogicalPath(absoluteReference: uri) else {
            return nil
        }
        return canonical
    }

    static func switchLayoutTarget(id: WorkspaceLayoutID) -> CommandTarget {
        command(id: CommandID.layoutSwitch, boundArguments: [LayoutSwitchArgs.layout: .string(id.rawValue)])
    }

    static func switchGroupTarget(id: UUID) -> CommandTarget {
        command(
            id: CommandID.switchGroup,
            boundArguments: [SwitchGroupCommandArgs.group: .string(SpitiWorkspaceAddress.forGroupID(id).hostString)]
        )
    }

    static func switchGroupTarget(address: SpitiWorkspaceAddress) -> CommandTarget {
        command(
            id: CommandID.switchGroup,
            boundArguments: [SwitchGroupCommandArgs.group: .string(address.hostString)]
        )
    }

    /// Collapses `.parameterizedCommand(id, bound)` into `(.command(id), mergedArgs)` once at dispatch entry,
    /// overlaying explicit runtime arguments on top of bound defaults.
    func normalizedForDispatch(
        merging explicitArguments: [String: CommandValue]
    ) -> (target: CommandTarget, arguments: [String: CommandValue]) {
        switch self {
        case .command(let id):
            return (.globalCommand(id), explicitArguments)
        case .parameterizedCommand(let id, let bound):
            var merged = bound
            for (k, v) in explicitArguments {
                merged[k] = v
            }
            return (.globalCommand(id), merged)
        default:
            return (self, explicitArguments)
        }
    }

    var canonicalCommandID: String? {
        switch self {
        case .command(let id), .parameterizedCommand(let id, _):
            return id
        case .launcherPreset, .pipeline:
            return nil
        }
    }

    var pluginCommandID: String? {
        switch self {
        case .command(let id), .parameterizedCommand(let id, _):
            return CommandID.isPluginCommand(id) ? id : nil
        case .launcherPreset, .pipeline:
            return nil
        }
    }

    var storageID: String {
        switch self {
        case .command(let id):
            return "cmd:\(id)"
        case .parameterizedCommand(let id, let args):
            let encoded = args
                .sorted { $0.key < $1.key }
                .map { k, v in
                    let ek = k.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? k
                    let raw = v.encodedJSONString(sortedKeys: true) ?? v.displayText
                    let ev = raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? raw
                    return "\(ek)=\(ev)"
                }
                .joined(separator: "&")
            return "cmd:\(id)?\(encoded)"
        case .launcherPreset(let id):
            return "preset:\(id.uuidString.lowercased())"
        case .pipeline(let id):
            return "pipeline:\(id.uuidString.lowercased())"
        }
    }
}

// MARK: - Persistent Launcher Presets & Ephemeral Presentation State

enum LauncherScopeMode: String, Codable, Equatable, Hashable, Sendable {
    case subtree
    case actions
}

struct LauncherPathScope: Codable, Equatable, Hashable, Sendable {
    var path: CanonicalLogicalPath
    var mode: LauncherScopeMode

    init(path: CanonicalLogicalPath, mode: LauncherScopeMode = .subtree) {
        self.path = path
        self.mode = mode
    }
}

/// Persistent, serializable launcher state saved in a `LauncherPreset`.
struct LauncherPresetSpec: Codable, Equatable, Hashable, Sendable {
    var tab: LauncherTab
    var pathScope: LauncherPathScope?
    var query: String

    init(
        tab: LauncherTab = .recent,
        pathScope: LauncherPathScope? = nil,
        query: String = ""
    ) {
        self.tab = tab
        self.pathScope = pathScope
        self.query = query
    }

    private enum CodingKeys: String, CodingKey {
        case tab, pathScope, query
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        tab = try values.decode(LauncherTab.self, forKey: .tab)
        query = try values.decode(String.self, forKey: .query)
        pathScope = try values.decodeIfPresent(LauncherPathScope.self, forKey: .pathScope)
    }

    /// Human-readable summary shared by Launcher rows, Settings rows, and catalog metadata.
    var summarySubtitle: String {
        var parts: [String] = [tab.title]
        if let pathScope, !pathScope.path.isRoot {
            let label = pathScope.mode == .actions
                ? "\(pathScope.path.rawValue) (Actions)"
                : pathScope.path.rawValue
            parts.append(label)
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

/// Result of dispatching any item through `LauncherView.onDispatch`.
enum LauncherDispatchOutcome: Equatable, Sendable {
    case dismissed
    case prompt(LauncherPresentationState)
    case failed(String)
}

/// Unified inline composition state for parameterized commands in the Omnibar.
/// Ephemeral runtime presentation state owned by `WorkspaceViews` and bound into `LauncherView`.
enum LauncherPopOutcome: Equatable, Sendable {
    case poppedOptionsTier
    case exitedOptions(parentItemID: LauncherItem.ID?)
    case updatedComposition(LauncherPipelineComposition)
    case exitedComposition
    case poppedScope
    case clearedDefaultParameterOverrides
    case noop
}

struct LauncherPresentationState: Equatable, Sendable {
    var spec: LauncherPresetSpec
    var querySelection: LauncherQuerySelection
    var selectionToken: UUID
    var composition: LauncherPipelineComposition?
    var commandOptions: LauncherCommandOptionsSession?
    /// Generic semantic-type parameter default overrides (e.g. `⌘T` sets `[.disposition: .string("new-tab")]`).
    var defaultParameterOverrides: [CommandSemanticType: CommandValue]
    var invocationSnapshot: CommandPipelineRunner.SnapshotContext?

    init(
        spec: LauncherPresetSpec = LauncherPresetSpec(),
        querySelection: LauncherQuerySelection = .end,
        selectionToken: UUID = UUID(),
        composition: LauncherPipelineComposition? = nil,
        commandOptions: LauncherCommandOptionsSession? = nil,
        defaultParameterOverrides: [CommandSemanticType: CommandValue] = [:],
        invocationSnapshot: CommandPipelineRunner.SnapshotContext? = nil
    ) {
        self.spec = spec
        self.querySelection = querySelection
        self.selectionToken = selectionToken
        self.composition = composition
        self.commandOptions = commandOptions
        self.defaultParameterOverrides = defaultParameterOverrides
        self.invocationSnapshot = invocationSnapshot
    }

    /// Single source of truth for Row 1 context visibility and hiding the view switcher.
    var hasActiveHeaderContext: Bool {
        spec.pathScope != nil || commandOptions != nil || composition != nil || !defaultParameterOverrides.isEmpty
    }

    /// Resolves any active `.disposition` default override from `defaultParameterOverrides`.
    var defaultDispositionOverride: OpenDisposition? {
        defaultParameterOverrides[.disposition]?.stringValue.flatMap(OpenDisposition.init(wireValue:))
    }

    /// Applies matching `defaultParameterOverrides` to `arguments` only for parameters declared by
    /// `parameters` whose `allowedValues` accept the override value.
    func applyingDefaultOverrides(
        to arguments: [String: CommandValue],
        parameters: [CommandParameter]
    ) -> [String: CommandValue] {
        guard !defaultParameterOverrides.isEmpty else { return arguments }
        var merged = arguments
        for param in parameters where merged[param.id] == nil {
            guard let overrideVal = defaultParameterOverrides[param.semanticType] else { continue }
            if let allowed = param.allowedValues, !allowed.isEmpty, !allowed.contains(overrideVal) {
                continue
            }
            merged[param.id] = overrideVal
        }
        return merged
    }

    /// Resolves the open placement outside `commandOptions` (existing or prospective paths).
    func effectivePlacement(modifierOverride: OpenDisposition?) -> PanePlacement? {
        if let modifierOverride {
            return PanePlacement(disposition: modifierOverride)
        }
        if let disp = defaultDispositionOverride {
            let splitSize = defaultParameterOverrides[.splitSize]?.stringValue.flatMap(SplitPaneSize.parse)
            return PanePlacement(disposition: disp, splitSize: splitSize)
        }
        return nil
    }

    /// Pure single-step context unwind for `←` (when empty), `⇧Tab`, Backspace (when empty), and Row 1 back.
    mutating func popTopContext(
        activeScope: LauncherScope?,
        hasVisibleDescendants: Bool
    ) -> LauncherPopOutcome {
        if var options = commandOptions {
            switch options.drillOut() {
            case .poppedTier:
                commandOptions = options
                spec.query = ""
                return .poppedOptionsTier
            case .exitedSession(let parentID):
                commandOptions = nil
                spec.query = ""
                return .exitedOptions(parentItemID: parentID)
            }
        }
        if var comp = composition {
            if comp.stepBack() {
                composition = comp
                spec.query = ""
                return .updatedComposition(comp)
            }
            composition = nil
            spec.query = ""
            return .exitedComposition
        }
        if let current = activeScope {
            if let popped = current.popped(hasVisibleDescendants: hasVisibleDescendants) {
                spec.pathScope = LauncherPathScope(path: popped.logicalPath, mode: popped.mode)
            } else {
                spec.pathScope = nil
            }
            return .poppedScope
        }
        if !defaultParameterOverrides.isEmpty {
            defaultParameterOverrides.removeAll()
            return .clearedDefaultParameterOverrides
        }
        return .noop
    }
}

/// Owns the optional active `LauncherPresentationState` together with the frozen last-active snapshot.
/// While a compact `.sheet` is animating out (`active == nil`), SwiftUI keeps reading and occasionally
/// Observable controller that is the single owner of Launcher session state.
/// Decouples `isOpen` (observed by `WorkspaceView`) from `presentation` (observed only inside
/// `LauncherPresentationHost` / `LauncherView`), so typing in the omnibar never invalidates the
/// root workspace view, toolbar, sidebar, or active editor.
/// Freezing `presentation` on dismissal and ignoring binding writes while `!isOpen` guarantees a
/// dismissing sheet never regenerates `selectionToken` or resurrects itself from late `TabView` writes.
@Observable
@MainActor
final class LauncherSessionController {
    static let dismissedFallback = LauncherPresentationState(
        spec: LauncherPresetSpec(),
        querySelection: .end,
        selectionToken: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
        composition: nil
    )

    private(set) var isOpen: Bool = false
    private var storedPresentation: LauncherPresentationState
    @ObservationIgnored var captureInvocationSnapshot: (() -> CommandPipelineRunner.SnapshotContext)?

    init(active: LauncherPresentationState? = nil) {
        self.isOpen = (active != nil)
        self.storedPresentation = active ?? Self.dismissedFallback
    }

    var presentation: LauncherPresentationState {
        get { storedPresentation }
        set {
            guard isOpen else { return }
            storedPresentation = newValue
        }
    }

    func open(_ state: LauncherPresentationState = LauncherPresentationState()) {
        var nextState = state
        if !isOpen, nextState.invocationSnapshot == nil {
            nextState.invocationSnapshot = captureInvocationSnapshot?()
        }
        storedPresentation = nextState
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

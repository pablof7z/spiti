import Foundation
import SpitiMarkdown
import SpitiExtensionPoints
import SwiftUI
import SpitiCore

/// Device-local Mac Catalyst toolbar layout preference.
/// Never synced through Loro CRDT settings; iPhone and iPad always keep the keyboard accessory bar.
enum MacEditorToolbarPlacement: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case hidden
    case topBar
    case floatingLeftRail

    static let defaultPlacement: MacEditorToolbarPlacement = .hidden
    static let defaultVisiblePlacement: MacEditorToolbarPlacement = .floatingLeftRail

    /// Minimum pane width (in points) required to display the floating left rail without
    /// crowding or overlapping prose text in Mac split panes.
    static let minimumFloatingRailPaneWidth: CGFloat = 520

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .hidden: return "Hidden"
        case .topBar: return "Top Bar"
        case .floatingLeftRail: return "Floating Left Rail"
        }
    }

    var isVisible: Bool {
        self != .hidden
    }

    enum ResolvedSlot: Equatable, Sendable {
        case none
        case topBar
        case floatingLeftRail
    }

    /// Resolves which Mac editor toolbar slot should be active for a pane without mutating
    /// the user's persisted placement preference. When a plugin toolbar mode is active:
    /// - `.topBar` renders in the top bar
    /// - `.floatingLeftRail` and `.hidden` render in the floating left rail (falling back
    ///   to `.topBar` when the pane is narrower than `minimumFloatingRailPaneWidth`).
    func resolvedSlot(
        isActiveWorkspacePane: Bool,
        toolbarState: SegmentedToolbarState,
        hasPluginToolbarMode: Bool,
        paneWidth: CGFloat
    ) -> ResolvedSlot {
        guard isActiveWorkspacePane else { return .none }
        if hasPluginToolbarMode {
            switch self {
            case .topBar:
                return .topBar
            case .floatingLeftRail, .hidden:
                return paneWidth >= Self.minimumFloatingRailPaneWidth ? .floatingLeftRail : .topBar
            }
        }
        guard toolbarState.allowsDocumentEditing && toolbarState.hasEditingFocus else {
            return .none
        }
        switch self {
        case .hidden:
            return .none
        case .topBar:
            return .topBar
        case .floatingLeftRail:
            return paneWidth >= Self.minimumFloatingRailPaneWidth ? .floatingLeftRail : .none
        }
    }
}

/// Device-local store for Mac editor chrome preferences (`Settings > Editor`).
@MainActor
final class EditorPreferencesStore: ObservableObject {
    static let shared = EditorPreferencesStore()

    private enum Keys {
        static let toolbarPlacement = "spiti.macEditorToolbarPlacement"
        static let lastVisiblePlacement = "spiti.macEditorToolbarLastVisiblePlacement"
    }

    private let defaults: UserDefaults

    @Published var toolbarPlacement: MacEditorToolbarPlacement {
        didSet {
            guard toolbarPlacement != oldValue else { return }
            defaults.set(toolbarPlacement.rawValue, forKey: Keys.toolbarPlacement)
            if toolbarPlacement.isVisible {
                lastVisiblePlacement = toolbarPlacement
                defaults.set(toolbarPlacement.rawValue, forKey: Keys.lastVisiblePlacement)
            }
            onPlacementChanged?()
        }
    }

    private(set) var lastVisiblePlacement: MacEditorToolbarPlacement

    /// Optional callback used by `WorkspaceViews` / `WorkspaceCommandRouter` to refresh
    /// menu bar titles (e.g. "Show Editor Toolbar" vs "Hide Editor Toolbar").
    var onPlacementChanged: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedPlacement = defaults.string(forKey: Keys.toolbarPlacement)
            .flatMap(MacEditorToolbarPlacement.init(rawValue:))
            ?? MacEditorToolbarPlacement.defaultPlacement
        let storedLastVisible = defaults.string(forKey: Keys.lastVisiblePlacement)
            .flatMap(MacEditorToolbarPlacement.init(rawValue:))
            .flatMap { $0.isVisible ? $0 : nil }
            ?? (storedPlacement.isVisible ? storedPlacement : MacEditorToolbarPlacement.defaultVisiblePlacement)
        self.lastVisiblePlacement = storedLastVisible
        self.toolbarPlacement = storedPlacement
    }

    /// Toggles between `.hidden` and the most recently used visible placement
    /// (defaulting to `.floatingLeftRail` if never explicitly shown).
    func toggleToolbar() {
        if toolbarPlacement == .hidden {
            toolbarPlacement = lastVisiblePlacement
        } else {
            toolbarPlacement = .hidden
        }
    }
}

/// Unified action vocabulary shared across the editor toolbar, Command Palette,
/// customizable Hotkeys, and the macOS Format menu bar.
enum EditorCommandAction: Equatable, Hashable, Sendable {
    case heading(SegmentedHeadingLevel)
    case toggleBold
    case toggleChecklist
    case toggleBullet
    case createPageFromSelection
    case attach(EditorAttachmentAction)
}

/// Per-scene weak bridge connecting the active workspace pane's `SegmentedEditorSession`
/// to `WorkspaceViews`, `LauncherView`, and `WorkspaceCommandRouter`.
@MainActor
final class ActiveEditorTarget {
    private(set) weak var session: SegmentedEditorSession?
    private(set) var activeLogicalPath: String?
    var onStateChanged: (() -> Void)?
    private var attachmentHandler: (token: UUID, handler: @MainActor (EditorAttachmentAction) async -> [String]?)?
    private let waiter = AsyncConditionWaiter()
    private var pendingCreatePage: SingleShotAction<String>?

    var canEdit: Bool {
        session?.allowsEditing == true
    }

    var canTakePhoto: Bool {
        session?.canTakePhoto == true
    }

    var canFormatProse: Bool {
        guard let session, session.allowsEditing else { return false }
        return session.canPerformProseFormatting
    }

    func register(session: SegmentedEditorSession, logicalPath: String? = nil) {
        let normalized = logicalPath.flatMap { $0.isEmpty ? nil : CanonicalLogicalPath($0).rawValue }
        let changed = self.session !== session || self.activeLogicalPath != normalized
        self.session = session
        self.activeLogicalPath = normalized
        waiter.notify()
        if changed {
            onStateChanged?()
        }
    }

    func updateLogicalPath(_ logicalPath: String?, for session: SegmentedEditorSession) {
        guard self.session === session else { return }
        let normalized = logicalPath.flatMap { $0.isEmpty ? nil : CanonicalLogicalPath($0).rawValue }
        guard activeLogicalPath != normalized else { return }
        activeLogicalPath = normalized
        waiter.notify()
    }

    func notifyStateChanged(from session: SegmentedEditorSession) {
        guard self.session === session else { return }
        waiter.notify()
        onStateChanged?()
    }

    func unregister(session: SegmentedEditorSession) {
        guard self.session === session else { return }
        self.session = nil
        self.activeLogicalPath = nil
        resolveCreatePage(nil)
        waiter.notify()
        onStateChanged?()
    }

    func registerAttachmentHandler(
        token: UUID,
        handler: @escaping @MainActor (EditorAttachmentAction) async -> [String]?
    ) {
        attachmentHandler = (token, handler)
    }

    func unregisterAttachmentHandler(token: UUID) {
        if attachmentHandler?.token == token {
            attachmentHandler = nil
        }
    }

    func waitUntilReady(logicalPath: String? = nil, timeout: Duration = .milliseconds(1500)) async -> Bool {
        let expected = logicalPath.flatMap { $0.isEmpty ? nil : CanonicalLogicalPath($0).rawValue }
        return await waiter.waitUntil(timeout: timeout) { [weak self] in
            guard let self, self.canEdit else { return false }
            if let expected {
                return self.activeLogicalPath == expected
            }
            return true
        }
    }

    func resolveCreatePage(_ resolvedStoragePath: String?) {
        guard let pending = pendingCreatePage else { return }
        pendingCreatePage = nil
        pending.finish(resolvedStoragePath)
    }

    func performCreatePage() async -> String? {
        guard let session, session.allowsEditing else { return nil }
        pendingCreatePage?.finish(nil)
        let action = SingleShotAction<String>()
        pendingCreatePage = action
        guard session.performEditorCommand(.createPageFromSelection) else {
            resolveCreatePage(nil)
            return nil
        }
        if session.proseAction == nil && pendingCreatePage === action {
            // Non-prose/checklist promotion resolves synchronously through onOpenLinkedTarget / onOpenPendingSubNote.
            resolveCreatePage(nil)
        }
        return await action.wait(timeout: .seconds(3))
    }

    func performAttachment(_ action: EditorAttachmentAction) async -> [String]? {
        guard canEdit, let handler = attachmentHandler?.handler else { return nil }
        return await handler(action)
    }

    @discardableResult
    func perform(_ action: EditorCommandAction) -> Bool {
        guard let session else { return false }
        return session.performEditorCommand(action)
    }
}

/// Out-of-band overlay dismissal tracker for `SegmentedNoteEditor` so plugin overlay
/// `onDismiss` callbacks fire deterministically on replacement, dismissal, path change, or teardown.
@MainActor
final class EditorOverlayDismissTracker {
    private var activeDismiss: (id: UUID, callback: @MainActor () -> Void)?

    func track(invocationID: UUID, onDismiss: (@MainActor () -> Void)?) {
        fireIfNeeded()
        if let onDismiss {
            activeDismiss = (invocationID, onDismiss)
        }
    }

    func fireIfNeeded() {
        guard let current = activeDismiss else { return }
        activeDismiss = nil
        current.callback()
    }
}

private struct ActiveEditorTargetKey: EnvironmentKey {
    static let defaultValue: ActiveEditorTarget? = nil
}

extension EnvironmentValues {
    var activeEditorTarget: ActiveEditorTarget? {
        get { self[ActiveEditorTargetKey.self] }
        set { self[ActiveEditorTargetKey.self] = newValue }
    }
}

extension CommandID {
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
}

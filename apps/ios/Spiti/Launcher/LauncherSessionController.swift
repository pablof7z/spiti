import Foundation
import Observation
import SpitiCore
import SpitiExtensionPoints

// MARK: - Ephemeral Launcher Presentation State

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

/// Pure single-step context unwind result for `←` (when empty), `⇧Tab`, Backspace (when empty), and Row 1 back.
enum LauncherPopOutcome: Equatable, Sendable {
    case stayedInCommandSession(restoredSelection: String?)
    case exitedCommandSession(parentItemID: LauncherItem.ID?)
    case poppedScope(restoredSelection: LauncherItem.ID?)
    case clearedDefaultTarget
    case noop
}

/// Snapshot of a prior Omnibar navigation state pushed on drill-in (`→` / `Tab`)
/// so `←` unwinds temporally back to the exact prior screen and selection.
struct LauncherNavigationSnapshot: Equatable, Hashable, Sendable {
    let tab: LauncherTab
    let pathScope: CanonicalLogicalPath?
    let query: String
    let selectedItemID: LauncherItem.ID?
}

/// Ephemeral runtime presentation state owned by `LauncherSessionController` and bound into `LauncherView`.
struct LauncherPresentationState: Equatable, Sendable {
    var tab: LauncherTab
    var pathScope: CanonicalLogicalPath?
    var query: String
    var querySelection: LauncherQuerySelection
    var selectionToken: UUID
    var commandSession: LauncherCommandSession?
    /// Optional default target disposition (e.g. `⌘T` sets `.newTab`).
    var defaultTarget: Disposition?
    var invocationSnapshot: CommandPipelineRunner.SnapshotContext?
    var navigationStack: [LauncherNavigationSnapshot]

    init(
        tab: LauncherTab = .recent,
        pathScope: CanonicalLogicalPath? = nil,
        query: String = "",
        querySelection: LauncherQuerySelection = .end,
        selectionToken: UUID = UUID(),
        commandSession: LauncherCommandSession? = nil,
        defaultTarget: Disposition? = nil,
        invocationSnapshot: CommandPipelineRunner.SnapshotContext? = nil,
        navigationStack: [LauncherNavigationSnapshot] = []
    ) {
        self.tab = tab
        self.pathScope = pathScope.flatMap { $0.isRoot ? nil : $0 }
        self.query = query
        self.querySelection = querySelection
        self.selectionToken = selectionToken
        self.commandSession = commandSession
        self.defaultTarget = defaultTarget
        self.invocationSnapshot = invocationSnapshot
        self.navigationStack = navigationStack
    }

    mutating func pushNavigationSnapshot(selectedItemID: LauncherItem.ID?) {
        navigationStack.append(LauncherNavigationSnapshot(
            tab: tab,
            pathScope: pathScope,
            query: query,
            selectedItemID: selectedItemID
        ))
    }

    /// Single source of truth for Row 1 context visibility and hiding the view switcher.
    var hasActiveHeaderContext: Bool {
        pathScope != nil || commandSession != nil || defaultTarget != nil
    }

    /// Applies `defaultTarget` to `arguments` for a `.disposition` parameter when supported.
    func applyingDefaultTarget(
        to arguments: [String: CommandValue],
        parameters: [CommandParameter]
    ) -> [String: CommandValue] {
        guard let defaultTarget else { return arguments }
        var merged = arguments
        let capabilities = OpenTargetCapabilities(from: parameters)
        for param in parameters where param.semanticType == .disposition && merged[param.id] == nil {
            if let capabilities, !capabilities.supports(defaultTarget.kind) {
                continue
            }
            merged[param.id] = .string(defaultTarget.wireValue)
        }
        return merged
    }

    /// Resolves the open disposition outside `commandSession` (existing or prospective paths).
    func effectiveDisposition(modifierOverride: DispositionKind?) -> Disposition? {
        if let modifierOverride {
            return modifierOverride.defaultDisposition
        }
        return defaultTarget
    }

    /// Pure single-step context unwind for `←` (when empty), `⇧Tab`, Backspace (when empty), and Row 1 back.
    mutating func popTopContext(
        activeScope: LauncherScope?,
        hasVisibleDescendants: Bool
    ) -> LauncherPopOutcome {
        if var session = commandSession {
            switch session.drillOut() {
            case .stayedInSession(let restoredSelection):
                commandSession = session
                query = ""
                return .stayedInCommandSession(restoredSelection: restoredSelection)
            case .exitedSession(let parentID):
                commandSession = nil
                query = ""
                return .exitedCommandSession(parentItemID: parentID)
            }
        }
        if let snapshot = navigationStack.popLast() {
            tab = snapshot.tab
            pathScope = snapshot.pathScope
            query = snapshot.query
            return .poppedScope(restoredSelection: snapshot.selectedItemID)
        }
        if let current = activeScope {
            let popped = current.popped(tab: tab, hasVisibleDescendants: hasVisibleDescendants)
            tab = popped.tab
            pathScope = popped.scope?.logicalPath
            return .poppedScope(restoredSelection: nil)
        }
        if defaultTarget != nil {
            defaultTarget = nil
            return .clearedDefaultTarget
        }
        return .noop
    }
}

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
        tab: .recent,
        pathScope: nil,
        query: "",
        querySelection: .end,
        selectionToken: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
        commandSession: nil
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

    func completionDismissal() -> (@MainActor () -> Void)? {
        guard isOpen else { return nil }
        let token = presentation.selectionToken
        return { [weak self] in
            guard let self, self.presentation.selectionToken == token else { return }
            self.dismiss()
        }
    }

    func dismiss() {
        if isOpen {
            isOpen = false
        }
    }
}

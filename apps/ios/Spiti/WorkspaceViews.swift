import Combine
import NotesPeer
import PhotosUI
import SpitiPluginKit
import SwiftUI

struct NewNoteDraft: Codable, Hashable, Sendable {
    let id: UUID
    let directory: String
    /// Optional explicit target path (e.g., from Quick Open "Create `projects/foo.md`").
    /// When nil, the path is derived on commit from the typed title or `fallbackSlug`.
    let explicitPath: String?
    /// Fallback filename slug when no explicit title is present (e.g., `"item"` or `"note"`).
    let fallbackSlug: String
    /// Initial full markdown (frontmatter + optional template body).
    let initialMarkdown: String
    /// Display title for pane/tab/breadcrumb chrome before the draft is committed.
    let displayTitle: String

    init(
        id: UUID = UUID(),
        directory: String,
        explicitPath: String? = nil,
        fallbackSlug: String = "note",
        initialMarkdown: String = "",
        displayTitle: String = "New Note"
    ) {
        self.id = id
        self.directory = directory
        self.explicitPath = explicitPath
        self.fallbackSlug = fallbackSlug
        self.initialMarkdown = initialMarkdown
        self.displayTitle = displayTitle
    }

    static func blank(inDirectory directory: String) -> NewNoteDraft {
        NewNoteDraft(directory: directory)
    }

    static func normalizedComparableBody(_ body: String) -> String {
        if let heading = NoteSummary.leadingTitle(in: body), heading.source.isEmpty {
            return heading.rest.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizedComparableProperties(_ propertiesSource: String) -> String {
        propertiesSource.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func shouldCommit(initialMarkdown: String, currentMarkdown: String) -> Bool {
        if currentMarkdown == initialMarkdown {
            return false
        }
        let initialDoc = NoteDocument(initialMarkdown)
        let currentDoc = NoteDocument(currentMarkdown)
        if normalizedComparableProperties(currentDoc.propertiesSource) != normalizedComparableProperties(initialDoc.propertiesSource) {
            return true
        }
        let normalizedInitialBody = normalizedComparableBody(initialDoc.body)
        let normalizedCurrentBody = normalizedComparableBody(currentDoc.body)
        guard !normalizedCurrentBody.isEmpty else {
            return false
        }
        return normalizedCurrentBody != normalizedInitialBody
    }

    /// True once the user has written body content below the title line or edited properties.
    /// Keeps single-line title edits in memory until the user finishes the title or leaves,
    /// avoiding premature half-typed slugs and orphan files when the user clears the title.
    static func shouldAutoCommitWhileEditing(initialMarkdown: String, currentMarkdown: String) -> Bool {
        guard shouldCommit(initialMarkdown: initialMarkdown, currentMarkdown: currentMarkdown) else {
            return false
        }
        let initialDoc = NoteDocument(initialMarkdown)
        let currentDoc = NoteDocument(currentMarkdown)
        if normalizedComparableProperties(currentDoc.propertiesSource) != normalizedComparableProperties(initialDoc.propertiesSource) {
            return true
        }
        return normalizedComparableBody(currentDoc.body).contains("\n")
    }
}

private struct CreationDirectoryTarget: Identifiable, Hashable {
    let id = UUID()
    let directory: String
    var initialTitle: String = ""
}

private struct PendingTemplateLaunch: Identifiable {
    let id = UUID()
    let request: TemplateLaunchRequest
    let disposition: OpenDisposition
    let sourcePaneID: UUID?
}

private struct WorkspaceCreationSheetsModifier: ViewModifier {
    let store: WorkspaceStore
    let activeNewNoteDirectory: String
    @Binding var newContactTarget: CreationDirectoryTarget?
    @Binding var pendingContactPickerDirectory: String?
    @Binding var showingWorkspaceContactPicker: Bool
    @Binding var newViewTarget: CreationDirectoryTarget?
    @Binding var newViewErrorMessage: String?
    @Binding var pendingTemplateLaunch: PendingTemplateLaunch?
    let onFinishTemplateLaunch: (PendingTemplateLaunch, [String: String]) -> Void
    let onOpenEntry: (String) -> Void
    @Environment(\.activeWorkspaceLayoutID) private var activeWorkspaceLayoutID

    func body(content: Content) -> some View {
        content
            .sheet(item: $newContactTarget, onDismiss: {
                if pendingContactPickerDirectory != nil {
                    showingWorkspaceContactPicker = true
                }
            }) { target in
                NewContactSheet(
                    initialName: target.initialTitle,
                    onImportFromContacts: {
                        pendingContactPickerDirectory = target.directory
                    },
                    onCreate: { name, phone, email, role, notes in
                        let createdPath = store.createContact(
                            name: name,
                            phone: phone,
                            email: email,
                            role: role,
                            notes: notes,
                            inDirectory: target.directory
                        )
                        onOpenEntry(createdPath)
                    }
                )
            }
            .background(
                ContactPickerPresenter(isPresented: $showingWorkspaceContactPicker) { imported in
                    let directory = pendingContactPickerDirectory ?? activeNewNoteDirectory
                    pendingContactPickerDirectory = nil
                    let createdPath = store.createContact(
                        name: imported.name,
                        phone: imported.phone,
                        email: imported.email,
                        role: imported.role,
                        address: imported.address,
                        notes: imported.notes,
                        inDirectory: directory
                    )
                    onOpenEntry(createdPath)
                }
            )
            .sheet(item: $newViewTarget) { target in
                NewViewSheet(directory: target.directory, initialTitle: target.initialTitle) { view, pinToSidebar in
                    do {
                        let createdPath = try store.createViewNote(
                            view,
                            folder: target.directory,
                            pinForMe: pinToSidebar,
                            pinLayoutID: activeWorkspaceLayoutID
                        )
                        onOpenEntry(createdPath)
                    } catch {
                        newViewErrorMessage = error.localizedDescription
                    }
                }
            }
            .onChange(of: store.settingsGroupKey) { _, _ in
                pendingTemplateLaunch = nil
            }
            .sheet(item: $pendingTemplateLaunch) { launch in
                TemplateVariablesPromptSheet(
                    title: launch.request.displayName,
                    variables: launch.request.variables,
                    initialValues: store.defaultVariableValues(for: launch.request),
                    onCancel: {
                        pendingTemplateLaunch = nil
                    },
                    onSubmit: { values in
                        guard pendingTemplateLaunch?.id == launch.id else { return }
                        pendingTemplateLaunch = nil
                        onFinishTemplateLaunch(launch, values)
                    }
                )
            }
            .alert(
                "Couldn’t Create View",
                isPresented: Binding(
                    get: { newViewErrorMessage != nil },
                    set: { if !$0 { newViewErrorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(newViewErrorMessage ?? "Please try again.")
            }
    }
}

enum WorkspaceDestination: Hashable {
    case file(path: String, autoFocus: Bool, pendingSubNote: PendingSubNote? = nil)
    case newDraft(NewNoteDraft)
    case search
    case web(id: UUID, url: String)
}

struct PendingSubNote: Hashable {
    let parentPath: String
    let block: MarkdownBlock

    var title: String {
        block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var initialBody: String { "# \(title)\n" }
}

private struct WorkspacePullDownQuickOpenKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var workspacePullDownQuickOpen: (() -> Void)? {
        get { self[WorkspacePullDownQuickOpenKey.self] }
        set { self[WorkspacePullDownQuickOpenKey.self] = newValue }
    }
}

struct PullDownQuickOpenModifier: ViewModifier {
    let isEnabled: Bool
    @Environment(\.workspacePullDownQuickOpen) private var onPullDownQuickOpen
    @State private var overscroll: CGFloat = 0
    @State private var didTrigger = false

    private let cueStartOffset: CGFloat = 24
    private let triggerThreshold: CGFloat = 136

    private var progress: CGFloat {
        guard isEnabled, onPullDownQuickOpen != nil else { return 0 }
        let span = max(1, triggerThreshold - cueStartOffset)
        return min(1, max(0, (overscroll - cueStartOffset) / span))
    }

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
        #else
        content
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                max(0, -(geo.contentOffset.y + geo.contentInsets.top))
            } action: { _, nextOverscroll in
                overscroll = nextOverscroll
                guard isEnabled, let onPullDownQuickOpen else {
                    if nextOverscroll < 8 { didTrigger = false }
                    return
                }
                if nextOverscroll >= triggerThreshold && !didTrigger {
                    didTrigger = true
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onPullDownQuickOpen()
                } else if nextOverscroll < 12 {
                    didTrigger = false
                }
            }
            .overlay(alignment: .top) {
                if progress > 0.02 {
                    let armed = progress >= 1 || didTrigger
                    HStack(spacing: 8) {
                        ZStack {
                            Circle()
                                .stroke(Color(.tertiaryLabel).opacity(0.35), lineWidth: 2)
                                .frame(width: 24, height: 24)
                            Circle()
                                .trim(from: 0, to: progress)
                                .stroke(
                                    armed ? Color(.label) : Color(.secondaryLabel),
                                    style: StrokeStyle(lineWidth: 2, lineCap: .round)
                                )
                                .rotationEffect(.degrees(-90))
                                .frame(width: 24, height: 24)
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(armed ? Color(.label) : Color(.secondaryLabel))
                        }
                        Text(armed ? "Launcher" : "Pull for Launcher")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(armed ? Color(.label) : Color(.secondaryLabel))
                    }
                    .scaleEffect(0.86 + 0.14 * progress)
                    .opacity(min(1, progress * 1.4))
                    .padding(.top, min(28, max(8, (overscroll - cueStartOffset) * 0.28)))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        #endif
    }
}

enum DocumentBlockKind {
    case inlineView
    case kanbanColumn
}

@MainActor
final class DocumentBlockRequest {
    let kind: DocumentBlockKind
    var accepted = false

    init(_ kind: DocumentBlockKind) {
        self.kind = kind
    }
}

private struct CanInsertDocumentBlock: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = nextValue() || value
    }
}

extension EnvironmentValues {
    @Entry var documentBlockRequests: PassthroughSubject<DocumentBlockRequest, Never>? = nil
}

extension Notification.Name {
    static let spitiToggleSidebar = Notification.Name("app.pfer.spiti.toggleSidebar")
    static let spitiToggleProperties = Notification.Name("app.pfer.spiti.toggleProperties")
    static let spitiSaveActiveNote = Notification.Name("app.pfer.spiti.saveActiveNote")
}

/// Stable reference bridge registered on `WorkspaceCommandRouter.shared` and `SpitiPluginHost` per scene.
@MainActor
private final class WorkspaceSceneCommandBridge: WorkspaceCommandDispatcher, CommandTargetCatalog {
    var dispatchHandler: ((CommandTarget, String?) -> CommandDispatchResult)?
    var catalogHandler: ((CommandTarget) -> ResolvedCommandTargetInfo)?
    var pluginDescriptorsHandler: (() -> [AppCommandDescriptor])?
    var registeredSceneID: String?
    var commandToken: UUID = UUID()
    var pluginToken: UUID = UUID()
    var onOpenPluginPath: ((String, PluginOpenDisposition?) -> Void)?
    var onOpenPluginURL: ((URL) -> Void)?
    var onOpenPluginTarget: ((PluginNavigationTarget, PluginOpenDisposition?, Bool) -> Void)?
    var onUpdatePluginPane: ((UUID, String?, String?) -> Void)?
    var onOwnsPane: ((UUID) -> Bool)?
    var onSelectedLogicalPath: (() -> String?)?
    var onPresentPluginSheet: ((IdentifiedPluginSheet) -> Void)?
    var onDismissPluginSheet: (() -> Void)?

    func makeScenePluginRouter() -> ScenePluginRouter {
        ScenePluginRouter(
            openPath: { [weak self] logicalPath, disposition in
                self?.onOpenPluginPath?(logicalPath, disposition)
            },
            openURL: { [weak self] url in
                self?.onOpenPluginURL?(url)
            },
            openPluginTarget: { [weak self] target, disposition, revealIfOpen in
                self?.onOpenPluginTarget?(target, disposition, revealIfOpen)
            },
            updatePluginPane: { [weak self] paneID, title, payloadJSON in
                self?.onUpdatePluginPane?(paneID, title, payloadJSON)
            },
            ownsPane: { [weak self] paneID in
                self?.onOwnsPane?(paneID) ?? false
            },
            selectedLogicalPath: { [weak self] in
                self?.onSelectedLogicalPath?()
            },
            presentSheet: { [weak self] sheet in
                self?.onPresentPluginSheet?(sheet)
            },
            dismissSheet: { [weak self] in
                self?.onDismissPluginSheet?()
            }
        )
    }

    func dispatch(_ target: CommandTarget, input: String?) -> CommandDispatchResult {
        dispatchHandler?(target, input) ?? .unavailable(reason: "Workspace unavailable")
    }

    func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
        catalogHandler?(target) ?? ResolvedCommandTargetInfo(
            title: KeymapStore.shared.title(for: target),
            subtitle: nil,
            systemImage: "command",
            isStale: false
        )
    }

    func activePluginCommandDescriptors() -> [AppCommandDescriptor] {
        pluginDescriptorsHandler?() ?? []
    }
}

struct WorkspaceRootView: View {
    @Environment(\.openURL) private var openURL
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let switchGroup: (JoinedGroupEntry) async throws -> Void
    let openSettings: () -> Void
    var openAddDevice: (() -> Void)? = nil
    var openGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil
    var windowSceneID: String? = nil
    var onActiveLayoutChanged: ((WorkspaceLayoutID) -> Void)? = nil
    var tryFocusOtherWindowOwningLayout: ((WorkspaceLayoutID) -> Bool)? = nil
    @Binding var pendingDeepLink: SpitiNoteDeepLink?
    @Binding var pendingURITarget: WorkspacePool.PendingURIDelivery.Target?
    var onDeepLinkNoteMissing: (() -> Void)? = nil
    var showsSidebar: Bool = true
    var initialDetachedTarget: DetachedWindowTarget? = nil
    var onDetachedTitleChange: ((String) -> Void)? = nil
    @State private var commandBridge = WorkspaceSceneCommandBridge()
    @State private var sceneNavigationBox = PluginNavigationBox()
    @State private var compactNavigationBox = PluginNavigationBox()
    @State private var presentedPluginSheet: IdentifiedPluginSheet?
    @State private var activeEditorTarget = ActiveEditorTarget()
    @State private var editorCapabilitiesRevision: Int = 0

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        joinedGroups: [JoinedGroupEntry],
        activeGroupLocation: WorkspaceLocation,
        switchGroup: @escaping (JoinedGroupEntry) async throws -> Void,
        openSettings: @escaping () -> Void,
        openAddDevice: (() -> Void)? = nil,
        openGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil,
        windowSceneID: String? = nil,
        onActiveLayoutChanged: ((WorkspaceLayoutID) -> Void)? = nil,
        tryFocusOtherWindowOwningLayout: ((WorkspaceLayoutID) -> Bool)? = nil,
        pendingDeepLink: Binding<SpitiNoteDeepLink?> = .constant(nil),
        pendingURITarget: Binding<WorkspacePool.PendingURIDelivery.Target?> = .constant(nil),
        onDeepLinkNoteMissing: (() -> Void)? = nil,
        showsSidebar: Bool = true,
        initialDetachedTarget: DetachedWindowTarget? = nil,
        onDetachedTitleChange: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.sync = sync
        self.joinedGroups = joinedGroups
        self.activeGroupLocation = activeGroupLocation
        self.switchGroup = switchGroup
        self.openSettings = openSettings
        self.openAddDevice = openAddDevice
        self.openGroupInNewWindow = openGroupInNewWindow
        self.windowSceneID = windowSceneID
        self.onActiveLayoutChanged = onActiveLayoutChanged
        self.tryFocusOtherWindowOwningLayout = tryFocusOtherWindowOwningLayout
        self._pendingDeepLink = pendingDeepLink
        self._pendingURITarget = pendingURITarget
        self.onDeepLinkNoteMissing = onDeepLinkNoteMissing
        self.showsSidebar = showsSidebar
        self.initialDetachedTarget = initialDetachedTarget
        self.onDetachedTitleChange = onDetachedTitleChange
        let pool = WorkspaceWebViewPool()
        #if targetEnvironment(macCatalyst)
        let detachedTarget = initialDetachedTarget
        let initialController = Self.makeInitialLayoutController(
            store: store,
            pool: pool,
            initialDetachedTarget: detachedTarget
        )
        let initialSelection = initialController.activeSelection
        self._webViewPool = StateObject(wrappedValue: pool)
        self._layoutController = StateObject(wrappedValue: initialController)
        self._sidebarSelection = State(initialValue: initialSelection)
        #else
        let layoutStore = store.layoutStore
        let initialLayoutID = layoutStore.loadActiveLayoutID()
        let resolvedInitialLayoutID = store.layouts.contains(where: { $0.id == initialLayoutID })
            ? initialLayoutID
            : .default
        self._webViewPool = StateObject(wrappedValue: pool)
        self._layoutController = StateObject(
            wrappedValue: WorkspaceLayoutController(
                layoutStore: layoutStore,
                initialLayoutID: resolvedInitialLayoutID
            )
        )
        #endif
    }

    #if targetEnvironment(macCatalyst)
    private static func makeInitialLayoutController(
        store: WorkspaceStore,
        pool: WorkspaceWebViewPool,
        initialDetachedTarget: DetachedWindowTarget?
    ) -> WorkspaceLayoutController {
        let controller: WorkspaceLayoutController
        if let detached = initialDetachedTarget {
            controller = WorkspaceLayoutController(
                layoutStore: nil,
                initialSelection: detached.resolvedSidebarSelection,
                initialWebTitle: detached.webTitle,
                initialAutoFocus: detached.autoFocus
            )
        } else {
            let persistedLayoutID = store.layoutStore.loadActiveLayoutID()
            let resolvedInitialLayoutID = store.layouts.contains(where: { $0.id == persistedLayoutID })
                ? persistedLayoutID
                : .default
            controller = WorkspaceLayoutController(
                layoutStore: store.layoutStore,
                initialLayoutID: resolvedInitialLayoutID
            )
        }
        controller.onPanesClosed = { [weak pool, weak store] ids in
            pool?.evict(paneIDs: ids)
            store?.pluginHost.notifyPanesClosed(ids)
        }
        controller.onDuplicatePluginPaneForSplit = { [weak store] paneID, descriptor in
            store?.pluginHost.duplicateDescriptorForSplit(sourcePaneID: paneID, descriptor: descriptor)
        }
        return controller
    }
    #endif

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if targetEnvironment(macCatalyst)
    @Environment(\.openWindow) private var openWindow
    #endif

    @StateObject private var webViewPool: WorkspaceWebViewPool
    @StateObject private var layoutController: WorkspaceLayoutController
    @State private var iosRootWebPaneID = UUID()
    @State private var macPaneFrames: [UUID: CGRect] = [:]
    @State private var macSplitContainerSize: CGSize = .zero

    @State private var layoutEditorPresentation: LayoutEditorPresentation? = nil
    @State private var pendingDeleteLayoutID: WorkspaceLayoutID? = nil
    @State private var showingTreeSheet = false
    @State private var confirmingResetAllHotkeys = false
    @State private var compactSidebarFocusPath: String? = nil
    @State private var compactNavPath: [WorkspaceDestination] = []
    @State private var splitDetailNavPath: [WorkspaceDestination] = []
    @State private var sidebarSelection: WorkspaceSidebarSelection? = nil
    @State private var sidebarHistory: [WorkspaceHistoryEntry] = []
    @State private var sidebarHistoryIndex = 0
    @State private var isNavigatingSidebarHistory = false
    @State private var pendingAutoFocusPath: String?
    @State private var launcherSession = LauncherSessionController()
    private var isLauncherOpen: Bool { launcherSession.isOpen }
    @State private var pendingLauncherAction: (@MainActor () -> Void)? = nil
    @State private var commandPaletteToast: String? = nil
    @State private var commandPaletteToastTask: Task<Void, Never>? = nil
    @State private var commandPalettePageSettingsPath: String? = nil
    @State private var canInsertDocumentBlockInScene = false
    @State private var documentBlockRequests = PassthroughSubject<DocumentBlockRequest, Never>()
    @State private var drawerPathSettingsTarget: SettingsPathTarget? = nil
    @State private var commandPaletteDeletePath: String? = nil
    @State private var commandPaletteAlertMessage: String? = nil
    @State private var newContactTarget: CreationDirectoryTarget? = nil
    @State private var pendingContactPickerDirectory: String? = nil
    @State private var showingWorkspaceContactPicker = false
    @State private var newViewTarget: CreationDirectoryTarget? = nil
    @State private var newViewErrorMessage: String? = nil
    @State private var pendingTemplateLaunch: PendingTemplateLaunch? = nil
    @State private var searchQuery = ""
    @State private var searchSelectedTags: Set<String> = []
    @State private var pendingSearchFocus = false

    private var usesSidebarNavigation: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        horizontalSizeClass == .regular
        #endif
    }

    private var canGoBack: Bool {
        let _ = webViewPool.navigationRevision
        #if targetEnvironment(macCatalyst)
        if layoutController.activeSelection.isWeb,
           webViewPool.existingSession(for: layoutController.activePaneID)?.canGoBack == true {
            return true
        }
        return layoutController.canGoBackInActivePane
        #else
        if let activeID = activeIOSWebPaneID,
           webViewPool.existingSession(for: activeID)?.canGoBack == true {
            return true
        }
        return usesSidebarNavigation && sidebarHistoryIndex > 0
        #endif
    }

    private var canGoForward: Bool {
        let _ = webViewPool.navigationRevision
        #if targetEnvironment(macCatalyst)
        if layoutController.activeSelection.isWeb,
           webViewPool.existingSession(for: layoutController.activePaneID)?.canGoForward == true {
            return true
        }
        return layoutController.canGoForwardInActivePane
        #else
        if let activeID = activeIOSWebPaneID,
           webViewPool.existingSession(for: activeID)?.canGoForward == true {
            return true
        }
        return usesSidebarNavigation && sidebarHistoryIndex < sidebarHistory.count - 1
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    private var activeIOSWebPaneID: UUID? {
        if !usesSidebarNavigation, case .web(let id, _) = compactNavPath.last {
            return id
        }
        if usesSidebarNavigation, case .web(let id, _) = splitDetailNavPath.last {
            return id
        }
        if sidebarSelection?.isWeb == true {
            return iosRootWebPaneID
        }
        return nil
    }
    #endif

    private var isAtCompactRoot: Bool {
        compactNavPath.isEmpty
    }

    private var compactDrawerSelection: WorkspaceSidebarSelection {
        if let focusPath = compactSidebarFocusPath {
            return .note(path: focusPath)
        }
        if let last = compactNavPath.last {
            switch last {
            case .file(let path, _, _):
                return .note(path: path)
            case .newDraft(let draft):
                return .newDraft(draft)
            case .search:
                return .search
            case .web(_, let url):
                return .web(url: url)
            }
        }
        return sidebarSelection ?? (store.defaultSelection)
    }

    private var defaultScopedNewNoteDirectory: String {
        let layout = store.layout(id: layoutController.activeLayoutID)
        let uniqueRoots = WorkspaceSidebarTree.deduplicatedRootScopes(from: layout.rootPaths)
        guard uniqueRoots.count == 1 else { return "" }
        return CanonicalLogicalPath(uniqueRoots[0]).relativeDirectoryPath
    }

    private var activeNewNoteDirectory: String {
        if !usesSidebarNavigation, let last = compactNavPath.last {
            switch last {
            case .file(let path, _, _):
                return store.pathCatalog.companionDirectory(forStorage: path)
            case .newDraft(let draft):
                return draft.directory
            case .search, .web:
                return defaultScopedNewNoteDirectory
            }
        }
        switch sidebarSelection ?? (store.defaultSelection) {
        case .note(let path):
            return store.pathCatalog.companionDirectory(forStorage: path)
        case .newDraft(let draft):
            return draft.directory
        case .empty, .search, .web, .pluginPane, .whatsNew, .pendingUpdates:
            return defaultScopedNewNoteDirectory
        }
    }

    var body: some View {
        let capabilities = CommandMenuCapabilities(
            hasActiveWorkspace: true,
            canGoBack: canGoBack,
            canGoForward: canGoForward,
            hasNewContact: true,
            hasNewView: true,
            hasNewTab: macNewTabAction != nil,
            hasReopenClosedTab: macReopenClosedTabAction != nil,
            hasNewBrowserTab: openBrowserTabAction != nil,
            hasSplitVertically: macSplitVerticallyAction != nil,
            hasSplitHorizontally: macSplitHorizontallyAction != nil,
            hasClosePaneOrTab: macClosePaneOrTabAction != nil,
            hasFocusPane: macFocusPaneAction != nil,
            hasPreviousTab: macPreviousTabAction != nil,
            hasNextTab: macNextTabAction != nil,
            hasSelectTabAtIndex: macSelectTabAtIndexAction != nil,
            hasToggleSidebar: macToggleSidebarAction != nil,
            hasToggleProperties: macTogglePropertiesAction != nil,
            hasToggleHiddenPaths: true,
            isShowingHiddenPaths: store.showHiddenPaths,
            isLauncherOpen: isLauncherOpen,
            hasFocusLocationBar: focusLocationBarAction != nil,
            canEditActiveNote: activeEditorTarget.canEdit,
            canFormatProse: activeEditorTarget.canFormatProse,
            canTakePhoto: activeEditorTarget.canTakePhoto,
            isEditorToolbarVisible: EditorPreferencesStore.shared.toolbarPlacement.isVisible
        )
        let _ = editorCapabilitiesRevision
        let resolvedSceneID = windowSceneID ?? "default"
        let _ = {
            activeEditorTarget.onStateChanged = {
                editorCapabilitiesRevision &+= 1
            }
            commandBridge.dispatchHandler = { target, input in
                dispatchCommandTarget(target, input: input)
            }
            commandBridge.catalogHandler = { target in
                resolveCatalogInfo(for: target)
            }
            commandBridge.pluginDescriptorsHandler = {
                store.pluginHost.launcherCommands().map { hostCmd in
                    let schema = Dictionary(
                        uniqueKeysWithValues: hostCmd.command.parameters.map { ($0.id, "string") }
                    )
                    return AppCommandDescriptor(
                        id: hostCmd.canonicalCommandID,
                        title: hostCmd.command.title,
                        description: hostCmd.command.subtitle ?? hostCmd.command.title,
                        scope: hostCmd.command.acceptsPathParameter ? "path" : "window",
                        executionMode: "ui",
                        inputSchema: schema,
                        producesOutput: false,
                        available: true,
                        unavailableReason: nil,
                        source: "mac_app"
                    )
                }
            }
            let sceneOpenPath: (String, PluginOpenDisposition?) -> Void = { logicalPath, disposition in
                openPluginLogicalPath(logicalPath, disposition: disposition)
            }
            let sceneOpenURL: (URL) -> Void = { url in
                openPluginExternalURL(url)
            }
            let sceneOpenPluginTarget: (PluginNavigationTarget, PluginOpenDisposition?, Bool) -> Void = { target, disposition, revealIfOpen in
                openPluginTarget(target, disposition: disposition, revealIfOpen: revealIfOpen)
            }
            commandBridge.onOpenPluginPath = sceneOpenPath
            commandBridge.onOpenPluginURL = sceneOpenURL
            commandBridge.onOpenPluginTarget = sceneOpenPluginTarget
            commandBridge.onUpdatePluginPane = { paneID, title, payloadJSON in
                #if targetEnvironment(macCatalyst)
                layoutController.updatePluginPane(id: paneID, title: title, payloadJSON: payloadJSON)
                #endif
            }
            commandBridge.onOwnsPane = { paneID in
                #if targetEnvironment(macCatalyst)
                layoutController.tabs.contains { $0.root.pane(id: paneID) != nil }
                #else
                false
                #endif
            }
            commandBridge.onSelectedLogicalPath = {
                currentSelectedLogicalPath()
            }
            commandBridge.onPresentPluginSheet = { sheet in
                presentedPluginSheet = sheet
            }
            commandBridge.onDismissPluginSheet = {
                presentedPluginSheet = nil
            }
            sceneNavigationBox.onOpenPath = sceneOpenPath
            sceneNavigationBox.onOpenURL = sceneOpenURL
            sceneNavigationBox.onOpenPluginTarget = sceneOpenPluginTarget
            compactNavigationBox.onOpenPath = { logicalPath, _ in
                switch store.resolveTarget(forLogicalPath: logicalPath) {
                case .root:
                    if let startPath = store.resolvedStartPageStoragePath {
                        compactNavPath.append(.file(path: startPath, autoFocus: false))
                    }
                case .virtualPlugin(let path):
                    compactNavPath.append(.file(path: path, autoFocus: false))
                case .note(let storagePath, _):
                    compactNavPath.append(.file(path: storagePath, autoFocus: false))
                case .folder, .missing, .storageCollision, .invalidPath:
                    break
                }
            }
            compactNavigationBox.onOpenURL = sceneOpenURL
            compactNavigationBox.onOpenPluginTarget = sceneOpenPluginTarget
        }()

        let workspace = Group {
            #if DEBUG && targetEnvironment(simulator)
            let _ = IdleRenderReview.record("workspace")
            #endif
            if usesSidebarNavigation {
                WorkspaceSplitView(
                    store: store,
                    sync: sync,
                    joinedGroups: joinedGroups,
                    activeGroupLocation: activeGroupLocation,
                    onSwitchGroup: { entry in
                        #if targetEnvironment(macCatalyst)
                        layoutController.flushAllPanes()
                        layoutController.persistImmediately()
                        #endif
                        webViewPool.evictAll()
                        try await switchGroup(entry)
                    },
                    onOpenGroupInNewWindow: openGroupInNewWindow,
                    selection: macSyncedSelectionBinding,
                    detailNavPath: $splitDetailNavPath,
                    pendingAutoFocusPath: $pendingAutoFocusPath,
                    searchQuery: $searchQuery,
                    searchSelectedTags: $searchSelectedTags,
                    pendingSearchFocus: $pendingSearchFocus,
                    onShowSettings: openSettings,
                    onShowSearch: openSearch(tag:focusField:),
                    onOpenLauncher: {
                        launcherSession.open()
                    },
                    onOpenEntry: { openEntry($0) },
                    onCreateNote: { createNewNote(inDirectory: $0) },
                    onCreateContact: presentNewContact(inDirectory:),
                    onCreateView: presentNewView(inDirectory:),
                    onRunPinnedCommand: { resolved, notePath, paneID in
                        executePinnedCommand(resolved, contextNotePath: notePath, sourcePaneID: paneID)
                    },
                    onSelectHistoryTarget: navigateSidebar(to:),
                    canGoBack: canGoBack,
                    canGoForward: canGoForward,
                    onGoBack: goBackInSidebar,
                    onGoForward: goForwardInSidebar,
                    layoutController: macLayoutController,
                    onPaneFramesChange: { macPaneFrames = $0 },
                    onSplitContainerSizeChange: { macSplitContainerSize = $0 },
                    showsSidebar: showsSidebar,
                    windowSceneID: windowSceneID,
                    iosWebPaneID: iosRootWebPaneID,
                    onOpenInNewWindow: macOpenInNewWindowHandler,
                    activeLayoutID: layoutController.activeLayoutID,
                    onSelectLayout: { selectLayout($0) },
                    onCreateLayout: { presentNewLayoutSheet(initialRootPath: nil) },
                    onEditLayout: { layoutEditorPresentation = LayoutEditorPresentation(existingLayout: $0, initialRootPath: nil) },
                    onAddRootToLayout: { rootPath, layoutID in
                        try? store.addRootPath(rootPath, to: layoutID)
                    },
                    onOpenFolderInNewLayout: { rootPath in
                        presentNewLayoutSheet(initialRootPath: rootPath)
                    }
                )
                .environment(\.workspaceWebViewPool, webViewPool)
                .environment(\.documentBlockRequests, documentBlockRequests)
                .environment(\.activeEditorTarget, activeEditorTarget)
                .environment(\.activeWorkspaceLayoutID, layoutController.activeLayoutID)
                #if targetEnvironment(macCatalyst)
                .environment(\.workspaceWindowSceneID, windowSceneID)
                #endif
            } else {
                ZStack {
                    compactUnifiedView
                        .environment(\.workspaceWebViewPool, webViewPool)
                        .environment(\.documentBlockRequests, documentBlockRequests)
                        .environment(\.activeEditorTarget, activeEditorTarget)
                        .environment(\.activeWorkspaceLayoutID, layoutController.activeLayoutID)
                        .environment(\.workspaceRunPinnedCommand, { resolved, notePath in
                            executePinnedCommand(resolved, contextNotePath: notePath)
                        })
                        .environment(\.workspacePullDownQuickOpen, {
                            guard !showingTreeSheet,
                                  !isLauncherOpen,
                                  sidebarSelection != .search,
                                  compactNavPath.last != .search else { return }
                            launcherSession.open()
                        })
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 20, coordinateSpace: .global)
                                .onEnded { value in
                                    guard !showingTreeSheet,
                                          isAtCompactRoot,
                                          value.startLocation.x < 28,
                                          value.translation.width > 64,
                                          abs(value.translation.width) > abs(value.translation.height) * 1.4 else {
                                        return
                                    }
                                    showingTreeSheet = true
                                }
                        )

                    WorkspaceSidebarDrawerOverlay(
                        isPresented: $showingTreeSheet,
                        store: store,
                        download: sync.download,
                        fallbackGroupName: store.groupName,
                        joinedGroups: joinedGroups,
                        activeGroupLocation: activeGroupLocation,
                        currentSelection: compactDrawerSelection,
                        onSelectDestination: { destination in
                            let current = compactDrawerSelection
                            showingTreeSheet = false
                            if destination == current {
                                return
                            }
                            compactNavPath = []
                            navigateSidebar(to: destination)
                        },
                        onSwitchGroup: switchGroup,
                        onCreateNote: { directory in
                            createNewNote(inDirectory: directory)
                        },
                        onCreateContact: { directory in
                            presentNewContact(inDirectory: directory)
                        },
                        onCreateView: { directory in
                            presentNewView(inDirectory: directory)
                        },
                        onRunPinnedCommand: { resolved, notePath in
                            executePinnedCommand(resolved, contextNotePath: notePath)
                        },
                        onOpenAppearance: { path, title in
                            drawerPathSettingsTarget = LayeredSettingsResolver.target(
                                forNotePath: path,
                                title: title,
                                in: store.pathCatalog
                            )
                        },
                        onOpenLauncher: {
                            launcherSession.open()
                        },
                        onOpenSettings: {
                            showingTreeSheet = false
                            openSettings()
                        },
                        activeLayoutID: layoutController.activeLayoutID,
                        onSelectLayout: { layoutID in
                            showingTreeSheet = false
                            selectLayout(layoutID)
                        },
                        onCreateLayout: {
                            showingTreeSheet = false
                            presentNewLayoutSheet(initialRootPath: nil)
                        },
                        onEditLayout: { layout in
                            showingTreeSheet = false
                            layoutEditorPresentation = LayoutEditorPresentation(existingLayout: layout, initialRootPath: nil)
                        },
                        onSwitchToDefaultLayout: {
                            selectLayout(.default)
                        }
                    )
                }
            }
        }
        .sheet(item: $layoutEditorPresentation) { presentation in
            let initialRootNode: WorkspaceSidebarNode? = presentation.initialRootPath.flatMap { rootPath in
                WorkspaceSidebarTree.node(forLogicalPath: rootPath, in: store.sidebarTree)
            }
            let initialName: String? = presentation.initialRootPath.map { rootPath in
                initialRootNode?.title
                    ?? WorkspacePath.displayName(forDirectory: CanonicalLogicalPath(rootPath).relativeDirectoryPath)
            }
            let initialRoots: [String] = presentation.initialRootPath.map { [$0] } ?? []
            LayoutEditorSheet(
                existingLayout: presentation.existingLayout,
                initialName: initialName,
                initialRootPaths: initialRoots,
                nextOrder: store.nextCustomLayoutOrder,
                sidebarTree: store.sidebarTree,
                folderIconImage: { store.folderIconImage(forDirectory: $0) },
                noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) },
                onSave: { definition in
                    saveLayoutDefinition(definition, switchAfterCreate: presentation.existingLayout == nil)
                },
                onDelete: presentation.existingLayout.map { _ in
                    { id in performDeleteLayout(id: id) }
                }
            )
        }
        .confirmationDialog(
            "Delete Current Layout?",
            isPresented: Binding(
                get: { pendingDeleteLayoutID != nil },
                set: { if !$0 { pendingDeleteLayoutID = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Layout", role: .destructive) {
                if let id = pendingDeleteLayoutID {
                    pendingDeleteLayoutID = nil
                    performDeleteLayout(id: id)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteLayoutID = nil
            }
        } message: {
            Text("Closes its saved tabs and panes on this device and removes this layout.")
        }
        .onAppear {
            KeymapStore.shared.syncDynamicLayoutCommands(store.layouts)
            onActiveLayoutChanged?(layoutController.activeLayoutID)
        }
        .onChange(of: store.layouts) { _, updated in
            KeymapStore.shared.syncDynamicLayoutCommands(updated)
            if !updated.contains(where: { $0.id == layoutController.activeLayoutID }) {
                _ = layoutController.deleteLayout(id: layoutController.activeLayoutID)
                onActiveLayoutChanged?(layoutController.activeLayoutID)
                sidebarSelection = layoutController.activeSelection
            }
        }
        .onChange(of: showingTreeSheet) { _, presented in
            if !presented {
                compactSidebarFocusPath = nil
            }
        }
        .onChange(of: sidebarSelection) { _, newValue in
            guard let newValue else { return }
            recordSidebarHistoryIfNeeded(newValue)
        }
        #if targetEnvironment(macCatalyst)
        .onChange(of: layoutController.activeSelection) { _, next in
            if sidebarSelection != next {
                sidebarSelection = next
            }
            publishDetachedTitleIfNeeded()
        }
        .onChange(of: layoutController.activePane.webTitle) { _, _ in
            publishDetachedTitleIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                layoutController.flushAllPanes()
                layoutController.persistImmediately()
            } else {
                openPendingWhatsNewTabIfNeeded()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .spitiFlushBeforeRestart)) { _ in
            layoutController.flushAllPanes()
            layoutController.persistImmediately()
        }
        .onReceive(MacRestartCoordinator.shared.$pendingWhatsNewMarkdown) { markdown in
            guard markdown != nil, scenePhase == .active else { return }
            openPendingWhatsNewTabIfNeeded()
        }
        .onReceive(EditorPreferencesStore.shared.$toolbarPlacement.dropFirst()) { _ in
            editorCapabilitiesRevision &+= 1
        }
        .task {
            guard ProcessInfo.isBenchmarkIsolated && LauncherPerfProbe.shared.isEnabled else { return }
            try? await Task.sleep(for: .milliseconds(800))
            if !launcherSession.isOpen {
                launcherSession.open()
            }
        }
        #endif
        .onChange(of: usesSidebarNavigation) { _, isSidebar in
            if isSidebar {
                splitDetailNavPath = compactNavPath
            } else {
                compactNavPath = splitDetailNavPath
            }
        }
        .onPreferenceChange(CanInsertDocumentBlock.self) { canInsertDocumentBlockInScene = $0 }
        .onChange(of: compactNavPath) { oldPath, newPath in
            let remainingWebIDs = Set(newPath.compactMap { destination -> UUID? in
                if case .web(let id, _) = destination { return id }
                return nil
            })
            let poppedWebIDs = oldPath.compactMap { destination -> UUID? in
                if case .web(let id, _) = destination, !remainingWebIDs.contains(id) { return id }
                return nil
            }
            if !poppedWebIDs.isEmpty {
                webViewPool.evict(paneIDs: poppedWebIDs)
            }
        }
        .onDisappear {
            #if targetEnvironment(macCatalyst)
            layoutController.flushAllPanes()
            layoutController.persistImmediately()
            #endif
            webViewPool.evictAll()
            let registered = commandBridge.registeredSceneID ?? (windowSceneID ?? "default")
            WorkspaceCommandRouter.shared.unregister(sceneID: registered, token: commandBridge.commandToken)
            store.pluginHost.unregisterScene(sceneID: registered, token: commandBridge.pluginToken)
            commandBridge.registeredSceneID = nil
        }
        .onAppear {
            syncSceneRegistrations(sceneID: resolvedSceneID, capabilities: capabilities)
            #if targetEnvironment(macCatalyst)
            if initialDetachedTarget?.draft == nil {
                layoutController.sanitizeAgainstStore(store)
            }
            sidebarSelection = layoutController.activeSelection
            publishDetachedTitleIfNeeded()
            if scenePhase == .active {
                openPendingWhatsNewTabIfNeeded()
            }
            #endif
            consumePendingDeepLink()
        }
        .onChange(of: resolvedSceneID) { _, newSceneID in
            syncSceneRegistrations(sceneID: newSceneID, capabilities: capabilities)
        }
        .onChange(of: capabilities) { _, newCapabilities in
            syncSceneRegistrations(sceneID: resolvedSceneID, capabilities: newCapabilities)
        }
        .environment(\.pluginNavigation, sceneNavigationBox)
        .sheet(item: $presentedPluginSheet) { sheet in
            sheet.view
                .environment(\.pluginNavigation, sceneNavigationBox)
        }
        #if targetEnvironment(macCatalyst)
        .onChange(of: store.revisionTick) { _, _ in
            layoutController.reconcileDeletedNotes(against: store)
            if sidebarSelection != layoutController.activeSelection {
                sidebarSelection = layoutController.activeSelection
            }
            publishDetachedTitleIfNeeded()
        }
        #endif
        .onChange(of: pendingDeepLink) { _, _ in
            consumePendingDeepLink()
        }
        .onChange(of: pendingURITarget, initial: true) { _, _ in
            consumePendingURITarget()
        }

        return workspace
        .sheet(isPresented: compactLauncherSheetBinding, onDismiss: {
            let action = pendingLauncherAction
            pendingLauncherAction = nil
            action?()
        }) {
            launcherContent()
        }
        .modifier(
            WorkspaceCreationSheetsModifier(
                store: store,
                activeNewNoteDirectory: activeNewNoteDirectory,
                newContactTarget: $newContactTarget,
                pendingContactPickerDirectory: $pendingContactPickerDirectory,
                showingWorkspaceContactPicker: $showingWorkspaceContactPicker,
                newViewTarget: $newViewTarget,
                newViewErrorMessage: $newViewErrorMessage,
                pendingTemplateLaunch: $pendingTemplateLaunch,
                onFinishTemplateLaunch: finishTemplateLaunch,
                onOpenEntry: { openEntry($0) }
            )
        )
        .sheet(isPresented: Binding(
            get: { drawerPathSettingsTarget != nil },
            set: { if !$0 { drawerPathSettingsTarget = nil } }
        )) {
            if let target = drawerPathSettingsTarget {
                PathSettingsSheet(
                    store: store,
                    sync: sync,
                    target: target,
                    contributedSections: PathSettingsSectionItem.noteSections(store: store, sync: sync, target: target)
                )
            }
        }
        .sheet(isPresented: commandPalettePageSettingsBinding) {
            if let path = commandPalettePageSettingsPath {
                commandPalettePageSettings(for: path)
                    .environment(\.activeWorkspaceLayoutID, layoutController.activeLayoutID)
            }
        }
        .confirmationDialog(
            "Delete this note?",
            isPresented: Binding(
                get: { commandPaletteDeletePath != nil },
                set: { if !$0 { commandPaletteDeletePath = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Note", role: .destructive) {
                guard let path = commandPaletteDeletePath else { return }
                commandPaletteDeletePath = nil
                do {
                    try store.softDelete(path)
                    #if targetEnvironment(macCatalyst)
                    layoutController.handleDeletedNotes([path])
                    #endif
                    if case .file(let detailPath, _, _) = splitDetailNavPath.last,
                       detailPath.caseInsensitiveCompare(path) == .orderedSame {
                        splitDetailNavPath.removeLast()
                    }
                    if case .note(let activePath) = sidebarSelection,
                       activePath.caseInsensitiveCompare(path) == .orderedSame {
                        sidebarSelection = store.defaultSelection
                    }
                    if !usesSidebarNavigation, !compactNavPath.isEmpty {
                        compactNavPath.removeLast()
                    }
                } catch {
                    commandPaletteAlertMessage = error.localizedDescription
                }
            }
        } message: {
            Text("Linked notes will stay in the workspace.")
        }
        .alert("Reset All Hotkeys?", isPresented: $confirmingResetAllHotkeys) {
            Button("Reset All", role: .destructive) {
                KeymapStore.shared.resetAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All customized keyboard shortcuts and navigation modifiers will be restored to their defaults.")
        }
        .alert(
            "Couldn’t run command",
            isPresented: Binding(
                get: { commandPaletteAlertMessage != nil },
                set: { if !$0 { commandPaletteAlertMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(commandPaletteAlertMessage ?? "")
        }
        .overlay {
            floatingPaletteOverlay
        }
        .overlay(alignment: .bottom) {
            if let toast = commandPaletteToast {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    Text(toast)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color(uiColor: .secondarySystemBackground))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Color(uiColor: .separator).opacity(0.6), lineWidth: 0.5)
                        )
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                )
                .padding(.bottom, 24)
                .allowsHitTesting(false)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("command-palette-toast")
            }
        }
    }

    private var commandPalettePageSettingsBinding: Binding<Bool> {
        Binding(
            get: { commandPalettePageSettingsPath != nil },
            set: { if !$0 { commandPalettePageSettingsPath = nil } }
        )
    }

    private func commandPalettePageSettings(for path: String) -> PathSettingsSheet {
        let shellTarget = PathActionPolicy.target(for: path, in: store)
        let capabilities = PathActionPolicy.capabilities(for: shellTarget, in: store)
        switch shellTarget {
        case .virtualPlugin(let resolvedPath, let resourceKind, let available):
            let title = WorkspacePath.displayName(for: resolvedPath)
            let target = SettingsPathTarget(
                scopePath: LayeredSettingsResolver.normalizePath(resolvedPath),
                isDirectory: true,
                displayTitle: title
            )
            let pluginSections = available
                ? store.pluginHost.pathSettingsSections(for: resourceKind, logicalPath: resolvedPath)
                    .map { PathSettingsSectionItem(pluginSection: $0) }
                : []
            return PathSettingsSheet(
                store: store,
                sync: sync,
                target: target,
                notePath: nil,
                noteTitle: title,
                capabilities: capabilities,
                contributedSections: pluginSections
            )
        case .view(let viewPath, _):
            let title = store.view(at: viewPath)?.title ?? WorkspacePath.displayName(for: viewPath)
            let target = LayeredSettingsResolver.target(forNotePath: viewPath, title: title, in: store.pathCatalog)
            return PathSettingsSheet(
                store: store,
                sync: sync,
                target: target,
                notePath: viewPath,
                noteTitle: title,
                capabilities: capabilities,
                contributedSections: PathSettingsSectionItem.standaloneViewSections(
                    for: viewPath,
                    store: store,
                    sync: sync
                ),
                onRestoredVersion: {
                    commandPalettePageSettingsPath = nil
                }
            )
        case .note, .draft:
            let title = NoteSummary.explicitTitle(from: store.text(for: path))
                ?? WorkspacePath.displayName(for: path)
            let target = LayeredSettingsResolver.target(forNotePath: path, title: title, in: store.pathCatalog)
            return PathSettingsSheet(
                store: store,
                sync: sync,
                target: target,
                notePath: path,
                noteTitle: title,
                capabilities: capabilities,
                contributedSections: PathSettingsSectionItem.noteSections(store: store, sync: sync, target: target),
                onRestoredVersion: {
                    commandPalettePageSettingsPath = nil
                }
            )
        }
    }

    private var compactLauncherSheetBinding: Binding<Bool> {
        Binding(
            get: { !usesSidebarNavigation && launcherSession.isOpen },
            set: { isPresented in
                if !isPresented {
                    launcherSession.dismiss()
                }
            }
        )
    }

    private struct LauncherPresentationHost<Content: View>: View {
        @Bindable var session: LauncherSessionController
        let content: (Binding<LauncherPresentationState>) -> Content

        var body: some View {
            content($session.presentation)
        }
    }

    @ViewBuilder
    private var floatingPaletteOverlay: some View {
        if usesSidebarNavigation && isLauncherOpen {
            FloatingPaletteOverlay(
                idealWidth: 600,
                idealHeight: 480,
                onDismiss: { launcherSession.dismiss() }
            ) {
                launcherContent()
            }
        }
    }

    private var activeLayoutDefinition: WorkspaceLayoutDefinition {
        store.layout(id: layoutController.activeLayoutID)
    }

    private var activeLayoutScope: WorkspaceLayoutScope {
        let def = activeLayoutDefinition
        return WorkspaceLayoutScope(layoutID: def.id, rootPaths: def.rootPaths)
    }

    @ViewBuilder
    private func launcherContent() -> some View {
        LauncherPresentationHost(session: launcherSession) { presentationBinding in
        LauncherView(
            store: store,
            pinStore: store.launcherPins,
            historyStore: store.launcherHistory,
            activeFolder: activeQuickOpenFolder,
            layoutScope: activeLayoutScope,
            layoutName: activeLayoutDefinition.name,
            presentation: presentationBinding,
            onOpenNote: { path, disposition in
                launcherSession.dismiss()
                openEntry(path, disposition: disposition)
            },
            onCreateNote: { path in
                launcherSession.dismiss()
                if let normalized = WorkspacePath.normalize(path),
                   let existing = store.paths.first(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) {
                    openEntry(existing)
                } else if let draft = store.prepareNewNoteDraft(atPath: path) {
                    openNewDraft(draft)
                }
            },
            onOpenURLAction: { action, disposition, completion in
                WorkspaceNavigator.openResolvedURL(
                    action.target,
                    externally: action.operation == .openExternally || disposition == .externalApp,
                    openURL: openURL,
                    openBrowser: { url in
                        if usesSidebarNavigation {
                            openInAppBrowser(url: url, disposition: disposition)
                        } else {
                            pendingLauncherAction = { openInAppBrowser(url: url, disposition: disposition) }
                        }
                        return true
                    },
                    openPluginPane: { pane in
                        openPluginTarget(
                            pane.navigationTarget,
                            disposition: disposition?.pluginOpenDisposition,
                            revealIfOpen: false
                        )
                    },
                    completion: completion
                )
            },
            globalCommandsProvider: {
                buildGlobalLauncherCommands()
            },
            scopedCommandsProvider: { scope in
                buildPathTargetCommands(
                    scope: scope,
                    activeNotePath: nil,
                    includeScopedCreation: true
                )
            },
            resolveCommandForTarget: { target in
                resolveLauncherCommand(for: target)
            },
            onRunCommand: { command, typedTitle, disposition in
                let keepsLauncherOpen: Bool = {
                    if case .launcherPreset = command.target { return true }
                    return store.commandCatalog.isParameterized(command.target)
                }()
                if usesSidebarNavigation {
                    if keepsLauncherOpen {
                        command.perform(typedTitle, disposition)
                    } else {
                        launcherSession.dismiss()
                        command.perform(typedTitle, disposition)
                    }
                } else if keepsLauncherOpen {
                    command.perform(typedTitle, disposition)
                } else {
                    pendingLauncherAction = {
                        command.perform(typedTitle, disposition)
                    }
                    launcherSession.dismiss()
                }
            },
            onRunComposedCommand: { composition, disposition in
                if usesSidebarNavigation {
                    launcherSession.dismiss()
                    executeComposedPluginCommand(composition, disposition: disposition)
                } else {
                    pendingLauncherAction = {
                        executeComposedPluginCommand(composition, disposition: disposition)
                    }
                    launcherSession.dismiss()
                }
            },
            onDismiss: { launcherSession.dismiss() }
        )
        }
    }

    @ViewBuilder
    private var compactUnifiedView: some View {
        let current = sidebarSelection ?? (store.defaultSelection)
        NavigationStack(path: $compactNavPath) {
            compactRootDestination(for: current)
                .navigationDestination(for: WorkspaceDestination.self) { destination in
                    WorkspaceDestinationRouter(
                        destination: destination,
                        store: store,
                        sync: sync,
                        searchQuery: $searchQuery,
                        searchSelectedTags: $searchSelectedTags,
                        pendingSearchFocus: $pendingSearchFocus,
                        onNavigate: { compactNavPath.append($0) },
                        onNavigateBack: {
                            if !compactNavPath.isEmpty { compactNavPath.removeLast() }
                        },
                        onJumpToHierarchy: handleJumpToHierarchy,
                        onOpenTagSearch: { tag in openSearch(tag: tag, focusField: false) },
                        onOpenTreeSheet: { showingTreeSheet = true },
                        onOpenPluginSettings: openSettings,
                        onViewCreated: { created in
                            compactNavPath = []
                            navigateSidebar(to: .note(path: created.id))
                        }
                    )
                }
        }
        .environment(\.workspaceOpenCompactSidebar) { focusPath in
            compactSidebarFocusPath = focusPath
            showingTreeSheet = true
        }
        .environment(\.pluginNavigation, compactNavigationBox)
    }

    private func syncSceneRegistrations(sceneID: String, capabilities: CommandMenuCapabilities) {
        if let previous = commandBridge.registeredSceneID, previous != sceneID {
            WorkspaceCommandRouter.shared.unregister(sceneID: previous, token: commandBridge.commandToken)
            store.pluginHost.unregisterScene(sceneID: previous, token: commandBridge.pluginToken)
        }
        commandBridge.registeredSceneID = sceneID
        WorkspaceCommandRouter.shared.register(
            sceneID: sceneID,
            dispatcher: commandBridge,
            capabilities: capabilities,
            catalog: commandBridge,
            token: commandBridge.commandToken
        )
        store.pluginHost.registerScene(
            sceneID: sceneID,
            router: commandBridge.makeScenePluginRouter(),
            token: commandBridge.pluginToken
        )
    }

    private func currentSelectedLogicalPath() -> String? {
        #if targetEnvironment(macCatalyst)
        let activeSelection = layoutController.activeSelection
        #else
        if !usesSidebarNavigation, case .file(let pushedPath, _, _) = compactNavPath.last {
            return store.pluginHost.isKnownVirtualOrUnavailablePath(pushedPath)
                ? pushedPath
                : store.pathCatalog.logicalPath(forStorage: pushedPath)
        }
        if usesSidebarNavigation, case .file(let pushedPath, _, _) = splitDetailNavPath.last {
            return store.pluginHost.isKnownVirtualOrUnavailablePath(pushedPath)
                ? pushedPath
                : store.pathCatalog.logicalPath(forStorage: pushedPath)
        }
        let activeSelection = sidebarSelection ?? (store.defaultSelection)
        #endif
        switch activeSelection {
        case .note(let path):
            if store.pluginHost.isKnownVirtualOrUnavailablePath(path) {
                return path
            }
            return store.pathCatalog.logicalPath(forStorage: path)
        case .empty, .newDraft, .search, .web, .pluginPane, .whatsNew, .pendingUpdates:
            return nil
        }
    }

    private func openPluginLogicalPath(_ logicalPath: String, disposition: PluginOpenDisposition?) {
        let target: WorkspaceSidebarSelection
        switch store.resolveTarget(forLogicalPath: logicalPath) {
        case .root:
            target = store.defaultSelection
        case .virtualPlugin(let path):
            target = .note(path: path)
        case .note(let storagePath, _):
            target = .note(path: storagePath)
        case .folder, .missing, .storageCollision, .invalidPath:
            return
        }
        #if targetEnvironment(macCatalyst)
        let modifiers = disposition == nil ? MacKeyModifiers.consumeCurrent() : []
        let resolvedDisposition = WorkspaceNavigationPolicy.resolve(
            selection: target,
            surface: .note,
            modifiers: modifiers,
            modifierMap: KeymapStore.shared.navigationModifiers,
            explicitDisposition: disposition?.openDisposition
        )
        WorkspaceNavigator.execute(
            selection: target,
            disposition: resolvedDisposition,
            sourcePaneID: layoutController.activePaneID,
            controller: layoutController,
            availableSize: macSplitContainerSize.width > 0 ? macSplitContainerSize : nil,
            openExternalURL: { openURL($0) },
            openInNewWindow: { sel, autoFocus in
                openTargetInDetachedWindow(sel, autoFocus: autoFocus, webTitle: nil)
            }
        )
        sidebarSelection = layoutController.activeSelection
        #else
        compactNavPath = []
        splitDetailNavPath = []
        navigateSidebar(to: target)
        #endif
    }

    private func openPluginExternalURL(_ url: URL) {
        #if targetEnvironment(macCatalyst)
        WorkspaceNavigator.openExternalURL(
            url,
            surface: .note,
            pluginHost: store.pluginHost,
            pluginNavigation: sceneNavigationBox,
            openURL: openURL,
            openWebLink: { webURL, disposition in
                WorkspaceNavigator.execute(
                    selection: .web(url: webURL.absoluteString),
                    disposition: disposition,
                    sourcePaneID: layoutController.activePaneID,
                    controller: layoutController,
                    availableSize: macSplitContainerSize.width > 0 ? macSplitContainerSize : nil,
                    openExternalURL: { openURL($0) },
                    openInNewWindow: { sel, autoFocus in
                        openTargetInDetachedWindow(sel, autoFocus: autoFocus, webTitle: nil)
                    }
                )
                sidebarSelection = layoutController.activeSelection
            }
        )
        #else
        WorkspaceNavigator.openExternalURL(
            url,
            surface: .note,
            pluginHost: store.pluginHost,
            pluginNavigation: sceneNavigationBox,
            openURL: openURL
        )
        #endif
    }

    private func openPluginTarget(
        _ target: PluginNavigationTarget,
        disposition: PluginOpenDisposition?,
        revealIfOpen: Bool
    ) {
        #if targetEnvironment(macCatalyst)
        WorkspaceNavigator.openPluginTarget(
            target,
            disposition: disposition,
            revealIfOpen: revealIfOpen,
            surface: .note,
            sourcePaneID: layoutController.activePaneID,
            controller: layoutController,
            availableSize: macSplitContainerSize.width > 0 ? macSplitContainerSize : nil,
            openExternalURL: { openURL($0) },
            openInNewWindow: { sel, autoFocus in
                openTargetInDetachedWindow(sel, autoFocus: autoFocus, webTitle: nil)
            }
        )
        sidebarSelection = layoutController.activeSelection
        #else
        let selection = WorkspaceSidebarSelection.pluginPane(target.descriptor)
        compactNavPath = []
        splitDetailNavPath = []
        navigateSidebar(to: selection)
        #endif
    }

    @ViewBuilder
    private func compactRootDestination(for selection: WorkspaceSidebarSelection) -> some View {
        switch selection {
        case .search:
            WorkspaceSearchView(
                store: store,
                sync: sync,
                query: $searchQuery,
                selectedTags: $searchSelectedTags,
                pendingFocus: $pendingSearchFocus,
                activeScope: .home,
                layoutScope: activeLayoutScope,
                layoutName: activeLayoutDefinition.name,
                onSelectPath: { selectedPath in
                    compactNavPath.append(.file(path: selectedPath, autoFocus: false))
                },
                onOpenTreeSheet: { showingTreeSheet = true },
                onViewCreated: { created in
                    compactNavPath = []
                    navigateSidebar(to: .note(path: created.id))
                }
            )
            .id("compact-search")

        case .note(let path) where store.pluginHost.isKnownVirtualOrUnavailablePath(path):
            WorkspacePluginContentView(
                logicalPath: path,
                store: store,
                sync: sync,
                pluginHost: store.pluginHost,
                onOpenPluginSettings: openSettings,
                onOpenTreeSheet: { showingTreeSheet = true },
                onNavigate: { compactNavPath.append($0) }
            )
            .id("compact-plugin-\(path)")

        case .note(let path):
            WorkspaceDocumentScreen(
                path: path,
                autoFocus: pendingAutoFocusPath == path,
                showsBackButton: false,
                store: store,
                sync: sync,
                onNavigate: { compactNavPath.append($0) },
                onNavigateBack: { navigateSidebar(to: store.defaultSelection) },
                onJumpToHierarchy: handleJumpToHierarchy,
                onOpenTagSearch: { tag in openSearch(tag: tag, focusField: false) },
                onOpenTreeSheet: { showingTreeSheet = true }
            )

        case .newDraft(let draft):
            WorkspaceDocumentScreen(
                path: nil,
                draft: draft,
                autoFocus: true,
                showsBackButton: false,
                store: store,
                sync: sync,
                onNavigate: { compactNavPath.append($0) },
                onNavigateBack: {
                    navigateSidebar(to: store.defaultSelection)
                },
                onJumpToHierarchy: handleJumpToHierarchy,
                onOpenTagSearch: { tag in openSearch(tag: tag, focusField: false) },
                onDraftCommitted: { createdPath in
                    pendingAutoFocusPath = createdPath
                    navigateSidebar(to: .note(path: createdPath))
                },
                onOpenTreeSheet: { showingTreeSheet = true }
            )
            .id("compact-draft-\(draft.id.uuidString)")
        case .web(let urlString):
            #if !targetEnvironment(macCatalyst)
            if let validURL = WorkspacePath.browserPaneURL(from: urlString) {
                WorkspaceStandaloneWebBrowserView(
                    paneID: iosRootWebPaneID,
                    url: validURL,
                    canGoBackHistory: false,
                    canGoForwardHistory: false,
                    onGoBackHistory: {},
                    onGoForwardHistory: {},
                    onOpenNewWebURL: { targetURL in
                        compactNavPath.append(.web(id: UUID(), url: targetURL.absoluteString))
                    },
                    onOpenTreeSheet: { showingTreeSheet = true },
                    onNewBrowserTab: {
                        openInAppBrowser(url: WorkspacePath.blankBrowserURL)
                    }
                )
                .id("compact-web-\(iosRootWebPaneID.uuidString)")
            } else {
                EmptyView()
            }
            #else
            EmptyView()
            #endif
        case .pluginPane(let descriptor):
            UnavailablePluginView(
                pluginID: descriptor.pluginID,
                logicalPath: descriptor.title
            )
        case .empty:
            ContentUnavailableView(
                "No Notes Yet",
                systemImage: "doc.text",
                description: Text("Create a note to get started.")
            )
            .accessibilityIdentifier("empty-workspace-view")
        case .whatsNew, .pendingUpdates:
            EmptyView()
        }
    }

    #if targetEnvironment(macCatalyst)
    private func openPendingWhatsNewTabIfNeeded() {
        guard showsSidebar else { return }
        guard let markdown = MacRestartCoordinator.shared.takePendingWhatsNew() else { return }
        layoutController.createTab(opening: .whatsNew(markdown: markdown))
        sidebarSelection = layoutController.activeSelection
    }

    private func publishDetachedTitleIfNeeded() {
        guard !showsSidebar else { return }
        onDetachedTitleChange?(layoutController.activePane.displayTitle(using: store))
    }

    private func openTargetInDetachedWindow(
        _ selection: WorkspaceSidebarSelection,
        autoFocus: Bool = false,
        webTitle: String? = nil
    ) {
        layoutController.flushPane(id: layoutController.activePaneID)
        let request = DetachedWindowTarget(
            location: activeGroupLocation,
            sidebarSelection: selection,
            webTitle: webTitle,
            autoFocus: autoFocus
        )
        openWindow(id: "detached", value: request)
    }

    private var macOpenInNewWindowHandler: ((WorkspaceSidebarSelection, Bool, String?) -> Void)? {
        { selection, autoFocus, webTitle in
            openTargetInDetachedWindow(selection, autoFocus: autoFocus, webTitle: webTitle)
        }
    }
    #else
    private var macOpenInNewWindowHandler: ((WorkspaceSidebarSelection, Bool, String?) -> Void)? {
        nil
    }
    #endif

    private func openSearch(tag: String?, focusField: Bool) {
        if let tag {
            searchSelectedTags = [tag]
            searchQuery = ""
        }
        if focusField {
            pendingSearchFocus = true
        }
        if usesSidebarNavigation {
            splitDetailNavPath = []
            navigateSidebar(to: .search)
        } else {
            if compactNavPath.last != .search {
                compactNavPath.append(.search)
            }
        }
    }

    private var activeQuickOpenFolder: String? {
        guard let path = (sidebarSelection ?? (store.defaultSelection)).activeNotePath else { return nil }
        let dir = WorkspacePath.parentDirectory(of: path)
        return dir.isEmpty ? nil : dir
    }

    private func consumePendingDeepLink() {
        guard let deepLink = pendingDeepLink else { return }
        if let targetGroupID = deepLink.groupID, targetGroupID != store.groupID {
            // Wait until the target group's WorkspaceRootView mounts.
            return
        }
        pendingDeepLink = nil
        guard let target = store.resolveSelection(forDeepLinkPath: deepLink.path) else {
            onDeepLinkNoteMissing?()
            return
        }
        showingTreeSheet = false
        launcherSession.dismiss()
        openDeepLinkSelection(target, disposition: deepLink.disposition)
    }

    private func consumePendingURITarget() {
        guard let target = pendingURITarget else { return }
        pendingURITarget = nil
        showingTreeSheet = false
        launcherSession.dismiss()
        switch target {
        case .web(let url, let disposition):
            openInAppBrowser(url: url, disposition: disposition)
        case .plugin(let pluginTarget, let disposition):
            openPluginTarget(
                pluginTarget,
                disposition: disposition?.pluginOpenDisposition,
                revealIfOpen: false
            )
        case .incomingURL:
            break
        }
    }

    private func openDeepLinkSelection(
        _ target: WorkspaceSidebarSelection,
        disposition: OpenDisposition?
    ) {
        let isDraft: Bool
        if case .newDraft = target {
            isDraft = true
        } else {
            isDraft = false
        }
        #if targetEnvironment(macCatalyst)
        if usesSidebarNavigation {
            if let disposition {
                WorkspaceNavigator.execute(
                    selection: target,
                    autoFocus: isDraft,
                    disposition: disposition,
                    sourcePaneID: nil,
                    controller: layoutController,
                    availableSize: macSplitContainerSize,
                    openExternalURL: { openURL($0) },
                    openInNewWindow: { sel, focus in openTargetInDetachedWindow(sel, autoFocus: focus) }
                )
                sidebarSelection = layoutController.activeSelection
                return
            }
            if layoutController.revealSelectionIfOpen(target) {
                sidebarSelection = layoutController.activeSelection
                return
            }
        }
        #endif
        pendingAutoFocusPath = isDraft ? target.activeNotePath : nil
        splitDetailNavPath = []
        compactNavPath = []
        if case .newDraft(let draft) = target, !usesSidebarNavigation {
            compactNavPath.append(.newDraft(draft))
        } else {
            navigateSidebar(to: target)
        }
    }

    private struct LayoutEditorPresentation: Identifiable {
        let id = UUID()
        let existingLayout: WorkspaceLayoutDefinition?
        let initialRootPath: String?
    }

    private func presentNewLayoutSheet(initialRootPath: String?) {
        layoutEditorPresentation = LayoutEditorPresentation(
            existingLayout: nil,
            initialRootPath: initialRootPath
        )
    }

    private func selectLayout(_ targetLayoutID: WorkspaceLayoutID) {
        let resolvedTarget = store.layouts.contains(where: { $0.id == targetLayoutID })
            ? targetLayoutID
            : .default
        if resolvedTarget != layoutController.activeLayoutID,
           tryFocusOtherWindowOwningLayout?(resolvedTarget) == true {
            return
        }
        let fallbackSelection: WorkspaceSidebarSelection = {
            let def = store.layout(id: resolvedTarget)
            guard !def.rootPaths.isEmpty else { return store.defaultSelection }
            let projected = WorkspaceSidebarTree.project(
                tree: store.sidebarTree,
                rootPaths: def.rootPaths,
                hoistState: WorkspaceSidebarHoistState()
            )
            if let firstNote = WorkspaceSidebarTree.firstExistingNotePath(
                in: projected.nodes,
                catalog: store.pathCatalog
            ) {
                return .note(path: firstNote)
            }
            if let firstRoot = def.rootPaths.first,
               let storagePath = store.pathCatalog.resolveStoragePath(forLogical: firstRoot) {
                return .note(path: storagePath)
            }
            return store.defaultSelection
        }()
        layoutController.switchLayout(to: resolvedTarget, fallbackSelection: fallbackSelection)
        onActiveLayoutChanged?(layoutController.activeLayoutID)
        sidebarSelection = layoutController.activeSelection
    }

    private func saveLayoutDefinition(_ definition: WorkspaceLayoutDefinition, switchAfterCreate: Bool) {
        do {
            try store.upsertLayout(definition)
            KeymapStore.shared.syncDynamicLayoutCommands(store.layouts)
            if switchAfterCreate {
                selectLayout(definition.id)
            }
        } catch {
            commandPaletteAlertMessage = "Couldn’t save layout: \(error.localizedDescription)"
        }
    }

    private func performDeleteLayout(id layoutID: WorkspaceLayoutID) {
        guard !layoutID.isDefault else { return }
        _ = layoutController.deleteLayout(id: layoutID)
        onActiveLayoutChanged?(layoutController.activeLayoutID)
        try? store.deleteLayout(id: layoutID)
        KeymapStore.shared.syncDynamicLayoutCommands(store.layouts)
        sidebarSelection = layoutController.activeSelection
    }

    private func openEntry(_ selectedPath: String, autoFocus: Bool = false, disposition: OpenDisposition? = nil) {
        let target: WorkspaceSidebarSelection = .note(path: selectedPath)
        #if targetEnvironment(macCatalyst)
        if usesSidebarNavigation {
            let resolvedDisposition: OpenDisposition
            if let disposition {
                resolvedDisposition = disposition
            } else {
                let modifiers = MacKeyModifiers.consumeCurrent()
                resolvedDisposition = WorkspaceNavigationPolicy.resolve(
                    selection: target,
                    surface: .launcher,
                    modifiers: modifiers,
                    modifierMap: KeymapStore.shared.navigationModifiers
                )
            }
            if resolvedDisposition != .currentPane {
                WorkspaceNavigator.execute(
                    selection: target,
                    autoFocus: autoFocus,
                    disposition: resolvedDisposition,
                    sourcePaneID: nil,
                    controller: layoutController,
                    availableSize: macSplitContainerSize,
                    openExternalURL: { openURL($0) },
                    openInNewWindow: { sel, focus in openTargetInDetachedWindow(sel, autoFocus: focus) }
                )
                sidebarSelection = layoutController.activeSelection
                return
            }
        }
        #endif
        pendingAutoFocusPath = autoFocus ? selectedPath : nil
        splitDetailNavPath = []
        compactNavPath = []
        navigateSidebar(to: target)
    }

    private func handleJumpToHierarchy(_ target: WorkspaceHierarchyTarget) {
        switch target {
        case .note(let path):
            openEntry(path)
        case .contactsRoot:
            if let contactsViewPath = store.allViews.first(where: { $0.viewAs == .contacts })?.id {
                splitDetailNavPath = []
                compactNavPath = []
                navigateSidebar(to: .note(path: contactsViewPath))
            }
        }
    }

    private func createNewNote(
        inDirectory directory: String,
        disposition: OpenDisposition? = nil,
        sourcePaneID: UUID? = nil
    ) {
        openNewDraft(.blank(inDirectory: directory), disposition: disposition, sourcePaneID: sourcePaneID)
    }

    private func createNewTemplate(in scope: CanonicalLogicalPath? = nil) {
        do {
            openNewDraft(try store.prepareNewTemplateDraft(scope: scope, inDirectory: activeNewNoteDirectory))
        } catch {
            showCommandPaletteToast(error.localizedDescription)
        }
    }

    private func presentNewContact(inDirectory directory: String) {
        newContactTarget = CreationDirectoryTarget(directory: directory)
    }

    private func presentNewView(inDirectory directory: String) {
        newViewTarget = CreationDirectoryTarget(directory: directory)
    }

    private func openNewDraft(
        _ draft: NewNoteDraft,
        disposition: OpenDisposition? = nil,
        sourcePaneID: UUID? = nil
    ) {
        let target = WorkspaceSidebarSelection.newDraft(draft)
        if usesSidebarNavigation {
            splitDetailNavPath = []
            compactNavPath = []
            #if targetEnvironment(macCatalyst)
            if let disposition {
                WorkspaceNavigator.execute(
                    selection: target,
                    autoFocus: true,
                    disposition: disposition,
                    sourcePaneID: sourcePaneID,
                    controller: layoutController,
                    availableSize: macSplitContainerSize,
                    openExternalURL: { openURL($0) },
                    openInNewWindow: { selection, focus in openTargetInDetachedWindow(selection, autoFocus: focus) }
                )
                return
            }
            #endif
            navigateSidebar(to: target)
        } else {
            compactNavPath.append(.newDraft(draft))
        }
    }

    private var macLayoutController: WorkspaceLayoutController? {
        #if targetEnvironment(macCatalyst)
        layoutController
        #else
        nil
        #endif
    }

    private var macSyncedSelectionBinding: Binding<WorkspaceSidebarSelection?> {
        #if targetEnvironment(macCatalyst)
        Binding(
            get: { layoutController.activeSelection },
            set: { newValue in
                guard let newValue else { return }
                navigateSidebar(to: newValue)
            }
        )
        #else
        $sidebarSelection
        #endif
    }

    private var macNewTabAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        {
            layoutController.createTab(opening: store.defaultSelection)
            sidebarSelection = layoutController.activeSelection
        }
        #else
        nil
        #endif
    }

    private var macReopenClosedTabAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        layoutController.canReopenClosedTab ? {
            if layoutController.reopenClosedTab() {
                sidebarSelection = layoutController.activeSelection
            }
        } : nil
        #else
        nil
        #endif
    }

    private func openInAppBrowser(url: URL, disposition: OpenDisposition? = nil) {
        let selection: WorkspaceSidebarSelection = .web(url: url.absoluteString)
        #if targetEnvironment(macCatalyst)
        let effectiveDisposition = disposition ?? .newTab
        if usesSidebarNavigation {
            WorkspaceNavigator.execute(
                selection: selection,
                disposition: effectiveDisposition,
                sourcePaneID: nil,
                controller: layoutController,
                availableSize: macSplitContainerSize,
                openExternalURL: { openURL($0) },
                openInNewWindow: { sel, focus in openTargetInDetachedWindow(sel, autoFocus: focus) }
            )
            sidebarSelection = layoutController.activeSelection
            return
        }
        layoutController.createTab(opening: selection)
        sidebarSelection = layoutController.activeSelection
        #else
        if usesSidebarNavigation {
            let previousRootID = iosRootWebPaneID
            iosRootWebPaneID = UUID()
            webViewPool.evict(paneIDs: [previousRootID])
            splitDetailNavPath = []
            navigateSidebar(to: selection)
        } else {
            compactNavPath.append(.web(id: UUID(), url: url.absoluteString))
        }
        #endif
    }

    private var openBrowserTabAction: (() -> Void)? {
        {
            openInAppBrowser(url: WorkspacePath.blankBrowserURL)
        }
    }

    private var macSplitVerticallyAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        layoutController.activeSelection != .empty ? {
            let size = macSplitContainerSize.width > 0 ? macSplitContainerSize : nil
            if layoutController.splitActivePane(axis: .vertical, availableSize: size) {
                sidebarSelection = layoutController.activeSelection
            }
        } : nil
        #else
        nil
        #endif
    }

    private var macSplitHorizontallyAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        layoutController.activeSelection != .empty ? {
            let size = macSplitContainerSize.height > 0 ? macSplitContainerSize : nil
            if layoutController.splitActivePane(axis: .horizontal, availableSize: size) {
                sidebarSelection = layoutController.activeSelection
            }
        } : nil
        #else
        nil
        #endif
    }

    private var macClosePaneOrTabAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        let canClose = showsSidebar ? layoutController.canClosePaneOrTab : !layoutController.isSingleTabSinglePane
        return canClose ? {
            if layoutController.closeActivePaneOrTab() {
                sidebarSelection = layoutController.activeSelection
            }
        } : nil
        #else
        nil
        #endif
    }

    private var macFocusPaneAction: ((SplitDirection) -> Void)? {
        #if targetEnvironment(macCatalyst)
        layoutController.hasMultiplePanesInActiveTab ? { direction in
            if layoutController.focusPane(in: direction, rects: macPaneFrames) {
                sidebarSelection = layoutController.activeSelection
            }
        } : nil
        #else
        nil
        #endif
    }

    private var macPreviousTabAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        layoutController.hasMultipleTabs ? {
            layoutController.selectAdjacentTab(delta: -1)
            sidebarSelection = layoutController.activeSelection
        } : nil
        #else
        nil
        #endif
    }

    private var macNextTabAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        layoutController.hasMultipleTabs ? {
            layoutController.selectAdjacentTab(delta: 1)
            sidebarSelection = layoutController.activeSelection
        } : nil
        #else
        nil
        #endif
    }

    private var macSelectTabAtIndexAction: ((Int) -> Void)? {
        #if targetEnvironment(macCatalyst)
        (!isLauncherOpen && layoutController.hasMultipleTabs) ? { index in
            layoutController.selectTab(at: index)
            sidebarSelection = layoutController.activeSelection
        } : nil
        #else
        nil
        #endif
    }

    private var macToggleSidebarAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        showsSidebar ? {
            NotificationCenter.default.post(name: .spitiToggleSidebar, object: windowSceneID)
        } : nil
        #else
        nil
        #endif
    }

    private var macTogglePropertiesAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        {
            NotificationCenter.default.post(name: .spitiToggleProperties, object: windowSceneID)
        }
        #else
        nil
        #endif
    }

    private var focusLocationBarAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        guard layoutController.activeSelection.isWeb,
              let session = webViewPool.existingSession(for: layoutController.activePaneID) else {
            return nil
        }
        return {
            session.requestFocusLocationBar()
        }
        #else
        guard let activeID = activeIOSWebPaneID,
              let session = webViewPool.existingSession(for: activeID) else {
            return nil
        }
        return {
            session.requestFocusLocationBar()
        }
        #endif
    }

    private func navigateSidebar(to target: WorkspaceSidebarSelection) {
        if target.activeNotePath != pendingAutoFocusPath {
            pendingAutoFocusPath = nil
        }
        #if targetEnvironment(macCatalyst)
        layoutController.navigateActivePane(to: target)
        sidebarSelection = layoutController.activeSelection
        #else
        sidebarSelection = target
        #endif
    }

    private func recordSidebarHistoryIfNeeded(_ target: WorkspaceSidebarSelection) {
        guard !isNavigatingSidebarHistory else { return }
        if case .newDraft = target { return }
        let entry = WorkspaceHistoryEntry(selection: target)
        if sidebarHistoryIndex < sidebarHistory.count, sidebarHistory[sidebarHistoryIndex] == entry {
            return
        }
        if sidebarHistoryIndex < sidebarHistory.count - 1 {
            sidebarHistory.removeSubrange((sidebarHistoryIndex + 1)...)
        }
        sidebarHistory.append(entry)
        sidebarHistoryIndex = sidebarHistory.count - 1
    }

    private func goBackInSidebar() {
        pendingAutoFocusPath = nil
        #if targetEnvironment(macCatalyst)
        if layoutController.activeSelection.isWeb,
           webViewPool.existingSession(for: layoutController.activePaneID)?.goBack() == true {
            return
        }
        if layoutController.goBackInActivePane() {
            sidebarSelection = layoutController.activeSelection
        }
        #else
        if let activeID = activeIOSWebPaneID,
           webViewPool.existingSession(for: activeID)?.goBack() == true {
            return
        }
        if sidebarHistoryIndex > 0 {
            isNavigatingSidebarHistory = true
            sidebarHistoryIndex -= 1
            let entry = sidebarHistory[sidebarHistoryIndex]
            sidebarSelection = entry.selection
            isNavigatingSidebarHistory = false
        } else if sidebarSelection != (store.defaultSelection) {
            let fallback = store.defaultSelection
            isNavigatingSidebarHistory = true
            sidebarHistory = [WorkspaceHistoryEntry(selection: fallback)]
            sidebarHistoryIndex = 0
            sidebarSelection = fallback
            isNavigatingSidebarHistory = false
        }
        #endif
    }

    private func goForwardInSidebar() {
        #if targetEnvironment(macCatalyst)
        pendingAutoFocusPath = nil
        if layoutController.activeSelection.isWeb,
           webViewPool.existingSession(for: layoutController.activePaneID)?.goForward() == true {
            return
        }
        if layoutController.goForwardInActivePane() {
            sidebarSelection = layoutController.activeSelection
        }
        #else
        if let activeID = activeIOSWebPaneID,
           webViewPool.existingSession(for: activeID)?.goForward() == true {
            return
        }
        guard sidebarHistoryIndex < sidebarHistory.count - 1 else { return }
        pendingAutoFocusPath = nil
        isNavigatingSidebarHistory = true
        sidebarHistoryIndex += 1
        let entry = sidebarHistory[sidebarHistoryIndex]
        sidebarSelection = entry.selection
        isNavigatingSidebarHistory = false
        #endif
    }

    private var activeNotePathForCommands: String? {
        if !usesSidebarNavigation {
            if let last = compactNavPath.last {
                switch last {
                case .file(let path, _, _):
                    return store.exists(path) ? path : nil
                case .newDraft, .search, .web:
                    return nil
                }
            }
            switch sidebarSelection ?? (store.defaultSelection) {
            case .note(let path):
                return store.exists(path) ? path : nil
            case .empty, .newDraft, .search, .web, .pluginPane, .whatsNew, .pendingUpdates:
                return nil
            }
        }

        if let last = splitDetailNavPath.last {
            switch last {
            case .file(let path, _, _):
                return store.exists(path) ? path : nil
            case .newDraft, .search, .web:
                return nil
            }
        }

        let currentSelection: WorkspaceSidebarSelection
        #if targetEnvironment(macCatalyst)
        currentSelection = layoutController.activeSelection
        #else
        currentSelection = sidebarSelection ?? (store.defaultSelection)
        #endif

        switch currentSelection {
        case .note(let path):
            return store.exists(path) ? path : nil
        case .empty, .newDraft, .search, .web, .pluginPane, .whatsNew, .pendingUpdates:
            return nil
        }
    }

    private var isShowingNewDraftForCommands: Bool {
        if !usesSidebarNavigation {
            if let last = compactNavPath.last {
                if case .newDraft = last { return true }
                return false
            }
            if case .newDraft = (sidebarSelection ?? (store.defaultSelection)) { return true }
            return false
        }
        if let last = splitDetailNavPath.last {
            if case .newDraft = last { return true }
            return false
        }
        let currentSelection: WorkspaceSidebarSelection
        #if targetEnvironment(macCatalyst)
        currentSelection = layoutController.activeSelection
        #else
        currentSelection = sidebarSelection ?? (store.defaultSelection)
        #endif
        if case .newDraft = currentSelection { return true }
        return false
    }

    private func saveActiveNote() {
        if let activePath = activeNotePathForCommands {
            NotificationCenter.default.post(
                name: .spitiSaveActiveNote,
                object: store,
                userInfo: ["path": activePath]
            )
            showCommandPaletteToast("Saved")
        } else if isShowingNewDraftForCommands {
            NotificationCenter.default.post(
                name: .spitiSaveActiveNote,
                object: store
            )
            if activeNotePathForCommands != nil {
                showCommandPaletteToast("Saved")
            }
        }
    }

    private func showCommandPaletteToast(_ message: String) {
        commandPaletteToastTask?.cancel()
        UIAccessibility.post(notification: .announcement, argument: message)
        if reduceMotion {
            commandPaletteToast = message
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                commandPaletteToast = message
            }
        }
        commandPaletteToastTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled else { return }
            if reduceMotion {
                commandPaletteToast = nil
            } else {
                withAnimation(.easeIn(duration: 0.2)) {
                    commandPaletteToast = nil
                }
            }
        }
    }

    private func startTemplateLaunch(
        _ request: TemplateLaunchRequest,
        disposition: OpenDisposition = .currentPane,
        sourcePaneID: UUID? = nil
    ) {
        let launch = PendingTemplateLaunch(request: request, disposition: disposition, sourcePaneID: sourcePaneID)
        if request.variables.isEmpty {
            finishTemplateLaunch(launch, variableValues: [:])
        } else {
            pendingTemplateLaunch = launch
        }
    }

    private func finishTemplateLaunch(_ launch: PendingTemplateLaunch, variableValues: [String: String]) {
        guard let draft = store.prepareDraft(for: launch.request, variableValues: variableValues) else { return }
        openNewDraft(draft, disposition: launch.disposition, sourcePaneID: launch.sourcePaneID)
    }

    private func executePinnedCommand(
        _ resolved: ResolvedPinnedCommand,
        contextNotePath: String? = nil,
        sourcePaneID: UUID? = nil,
        explicitDisposition: OpenDisposition? = nil
    ) {
        let disposition = explicitDisposition ?? resolved.pin.disposition?.openDisposition
        let contextScope = contextNotePath.map { store.pathCatalog.canonicalLogicalPath(forStorage: $0) }
        _ = dispatchCommandTarget(resolved.target, input: nil, disposition: disposition, contextScope: contextScope, sourcePaneID: sourcePaneID)
    }

    private func executeNewNoteCommand(
        boundArguments: [String: String],
        input: String?,
        contextScope: CanonicalLogicalPath?,
        disposition: OpenDisposition?,
        sourcePaneID: UUID?
    ) -> CommandDispatchResult {
        let anchorScope: CanonicalLogicalPath = contextScope
            ?? activeNotePathForCommands.map { store.pathCatalog.scope(forStorageDirectory: store.pathCatalog.companionDirectory(forStorage: $0)) }
            ?? .root
        let fallbackDir = contextScope.flatMap { store.pathCatalog.storageDirectory(for: $0) } ?? activeNewNoteDirectory
        switch store.commandCatalog.resolveNewNote(boundArguments: boundArguments, input: input, anchorScope: anchorScope, fallbackDirectory: fallbackDir) {
        case .unavailable(let reason):
            showCommandPaletteToast(reason)
            return .unavailable(reason: reason)
        case .template(let request):
            launcherSession.dismiss()
            startTemplateLaunch(request, disposition: disposition ?? .currentPane, sourcePaneID: sourcePaneID)
            return .executed
        case .blank(let targetDirectory, let effectiveTitle):
            launcherSession.dismiss()
            if let effectiveTitle {
                let markdown = setLeadingMarkdownH1(markdown: "", title: effectiveTitle, replaceExisting: true)
                let draft = NewNoteDraft(directory: targetDirectory, explicitPath: nil, fallbackSlug: WorkspacePath.slugify(effectiveTitle), initialMarkdown: markdown, displayTitle: effectiveTitle)
                openNewDraft(draft, disposition: disposition, sourcePaneID: sourcePaneID)
            } else {
                createNewNote(inDirectory: targetDirectory, disposition: disposition, sourcePaneID: sourcePaneID)
            }
            return .executed
        }
    }

    private func makeTemplateCommand(
        _ template: TemplateChoice,
        scope: CanonicalLogicalPath?,
        destination: LauncherBoundTarget?
    ) -> LauncherCommand {
        var args: [String: String] = [NewNoteCommandArgs.template: template.logicalPath.rawValue]
        if let scope, !scope.isRoot {
            args[NewNoteCommandArgs.directory] = scope.rawValue
        }
        let target = CommandTarget.command(id: CommandID.newNote, boundArguments: args)
        return LauncherCommand(
            descriptor: LauncherCommandDescriptor(
                target: target,
                title: "New from Template: \(template.label)",
                category: scope == nil ? .note : .create,
                systemImage: NoteDocument.DocumentKind.template.defaultSystemIcon,
                keywords: ["template", "new", "create", template.title, template.displayPath],
                acceptsTypedTitle: scope != nil,
                boundTarget: destination,
                footerVerb: "create",
                dispositionSupport: .allPaneTargets(default: .currentPane)
            )
        ) { typedTitle, disposition in
            _ = dispatchCommandTarget(target, input: typedTitle, disposition: disposition)
        }
    }

    private func makePinnedCommand(_ resolved: ResolvedPinnedCommand) -> LauncherCommand {
        let title = store.commandCatalog.displayTitle(for: resolved.pin)
        let icon = store.commandCatalog.displayIcon(for: resolved.pin)
        return LauncherCommand(
            descriptor: LauncherCommandDescriptor(
                target: resolved.target,
                title: title,
                subtitle: nil,
                category: .pinned,
                systemImage: icon,
                keywords: ["pinned", title],
                footerVerb: "run",
                dispositionSupport: store.commandCatalog.dispositionSupport(
                    for: resolved.target,
                    defaultOverride: resolved.pin.disposition?.openDisposition
                )
            )
        ) { typedTitle, disposition in
            let effectiveDisposition = disposition ?? resolved.pin.disposition?.openDisposition
            _ = dispatchCommandTarget(resolved.target, input: typedTitle, disposition: effectiveDisposition)
        }
    }

    /// Single source of truth for all path-targeted commands & quick actions (used both
    /// for active-note context at root and for drilled-in path scopes via Tab).
    private func buildPathTargetCommands(
        scope canonicalScope: CanonicalLogicalPath,
        activeNotePath: String?,
        includeScopedCreation: Bool
    ) -> [LauncherCommand] {
        var commands: [LauncherCommand] = []
        guard let target = LauncherRanker.resolveTarget(
            forScope: canonicalScope,
            entries: store.index.entries,
            pathCatalog: store.pathCatalog
        ) else { return [] }
        let isActiveNote = activeNotePath != nil

        func commandTarget(for id: String) -> CommandTarget {
            isActiveNote ? .globalCommand(id) : .boundCommand(id: id, scope: canonicalScope)
        }

        func add(
            _ id: String,
            target explicitTarget: CommandTarget? = nil,
            title: String,
            category: LauncherCommandCategory,
            systemImage: String,
            keywords: [String],
            acceptsTypedTitle: Bool = false,
            isDestructive: Bool = false,
            footerVerb: String = "run",
            dispositionSupport: DispositionSupport = .none,
            perform: @escaping @MainActor (String?, OpenDisposition?) -> Void
        ) {
            commands.append(LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    target: explicitTarget ?? commandTarget(for: id),
                    title: title,
                    subtitle: nil,
                    category: category,
                    systemImage: systemImage,
                    keywords: keywords,
                    acceptsTypedTitle: acceptsTypedTitle,
                    isDestructive: isDestructive,
                    boundTarget: target,
                    footerVerb: footerVerb,
                    dispositionSupport: dispositionSupport
                ),
                perform: perform
            ))
        }

        func addCopy(
            _ id: String,
            title: String,
            systemImage: String,
            keywords: [String],
            toast: String,
            value: @escaping @MainActor () -> String
        ) {
            add(id, title: title, category: .clipboard, systemImage: systemImage, keywords: keywords, footerVerb: "copy") { _, _ in
                UIPasteboard.general.string = value()
                showCommandPaletteToast(toast)
            }
        }

        // 1. Path Pinned Commands resolved for this scope
        let pinnedCommands = store.resolvedPinnedCommands(in: canonicalScope)
        for resolved in pinnedCommands {
            commands.append(makePinnedCommand(resolved))
        }

        // 2. Scoped creation actions (when drilled into a path scope)
        if includeScopedCreation {
            let scopedNewNote = CommandTarget.command(
                id: CommandID.newNote,
                boundArguments: [NewNoteCommandArgs.directory: canonicalScope.rawValue]
            )
            add(CommandID.newNote, target: scopedNewNote, title: "New Note", category: .create, systemImage: "square.and.pencil",
                keywords: ["new", "create", "note", "page"], footerVerb: "create",
                dispositionSupport: .allPaneTargets(default: .currentPane)) { typedTitle, disposition in
                _ = dispatchCommandTarget(scopedNewNote, input: typedTitle, disposition: disposition)
            }
            add("create-view", title: "New View", category: .create, systemImage: "rectangle.grid.1x2",
                keywords: ["new", "create", "view", "kanban", "table", "list", "calendar"],
                acceptsTypedTitle: true, footerVerb: "create") { typedTitle, _ in
                newViewTarget = CreationDirectoryTarget(directory: target.directoryPath, initialTitle: typedTitle ?? "")
            }
            add("create-contact", title: "New Contact", category: .create, systemImage: "person.crop.circle.badge.plus",
                keywords: ["new", "create", "contact", "person", "people"],
                acceptsTypedTitle: true, footerVerb: "create") { typedTitle, _ in
                newContactTarget = CreationDirectoryTarget(directory: target.directoryPath, initialTitle: typedTitle ?? "")
            }
            let createTemplate = CommandTarget.boundCommand(id: CommandID.newTemplate, scope: canonicalScope)
            add(CommandID.newTemplate, target: createTemplate, title: "New Template", category: .create,
                systemImage: NoteDocument.DocumentKind.template.defaultSystemIcon,
                keywords: ["new", "create", "template"],
                footerVerb: "create") { _, _ in
                createNewTemplate(in: canonicalScope)
            }
            commands += TemplateChoice.options(from: store.allTemplates).map { template in
                makeTemplateCommand(template, scope: canonicalScope, destination: target)
            }
            for hostCmd in store.pluginHost.launcherCommands() where hostCmd.command.acceptsPathParameter {
                let pluginCmd = hostCmd.command
                add(hostCmd.canonicalCommandID, title: pluginCmd.title,
                    category: .create, systemImage: pluginCmd.systemImage,
                    keywords: ["plugin", "mount", pluginCmd.title],
                    acceptsTypedTitle: true, footerVerb: "mount",
                    dispositionSupport: pluginCmd.dispositionSupport?.dispositionSupport ?? .none) { typedTitle, disposition in
                    var args: [String: String] = [:]
                    if let pathParam = pluginCmd.parameters.first(where: { $0.kind == .path }),
                       let raw = typedTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                        let scope = canonicalScope.isRoot ? nil : canonicalScope
                        if let resolved = CanonicalLogicalPath.resolvedPromptPath(scopePath: scope, input: raw)?.rawValue {
                            args[pathParam.id] = resolved
                        }
                    }
                    runPluginLauncherCommand(
                        hostCmd,
                        boundArguments: args,
                        disposition: disposition,
                        contextLogicalPath: store.pathCatalog.displayLogicalPath(for: canonicalScope)
                    )
                }
            }
        }

        // 3. Note-only commands (only when an owning note/README exists at this path)
        if let notePath = activeNotePath ?? target.ownerNotePath {
            let noteURI = CommandPalettePathFormatter.uri(
                for: notePath,
                in: store.pathCatalog,
                groupName: store.groupName
            )
            let fullPath = CommandPalettePathFormatter.fullFilePath(
                for: notePath,
                mirrorFolderURL: store.markdownFolderURL
            )
            let currentLayoutID = layoutController.activeLayoutID
            let pinned = store.isPinned(path: notePath, in: currentLayoutID)

            if isActiveNote {
                add(CommandID.saveNote, target: .command(id: CommandID.saveNote), title: "Save Note",
                    category: .note, systemImage: "square.and.arrow.down",
                    keywords: ["save", "note", "flush", "sync", "hook"],
                    footerVerb: "save") { _, _ in
                    saveActiveNote()
                }
            }

            add("toggle-pin-note", title: pinned ? "Unpin Note" : "Pin Note", category: .note,
                systemImage: pinned ? "pin.slash" : "pin",
                keywords: ["pin", "unpin", "favorite", "sidebar"],
                footerVerb: pinned ? "unpin" : "pin") { _, _ in
                do {
                    try store.setPinned(!pinned, path: notePath, in: currentLayoutID)
                    showCommandPaletteToast(pinned ? "Note unpinned" : "Note pinned")
                } catch {
                    commandPaletteAlertMessage = error.localizedDescription
                }
            }

            add("page-settings", title: "Page Settings", category: .note, systemImage: "slider.horizontal.3",
                keywords: ["page", "settings", "properties", "quick actions", "icon", "appearance", "views", "versions", "history"],
                footerVerb: "open") { _, _ in
                commandPalettePageSettingsPath = notePath
            }

            addCopy("copy-uri", title: "Copy URI", systemImage: "link",
                    keywords: ["copy", "uri", "url", "link", "spiti", "path", "relative", "deep link"],
                    toast: "Copied URI") { noteURI }
            addCopy("copy-full-path", title: "Copy Absolute Path", systemImage: "doc.on.clipboard",
                    keywords: ["copy", "absolute", "full", "path", "mirror", "disk", "file"],
                    toast: "Copied absolute path") { fullPath }
            addCopy("copy-markdown", title: "Copy Markdown Content", systemImage: "doc.plaintext",
                    keywords: ["copy", "markdown", "md", "content", "source", "text"],
                    toast: "Copied Markdown content") { store.text(for: notePath) }

            if store.canArchive(path: notePath) {
                let isArchived = store.isDirectlyArchived(path: notePath)
                add("archive-note", title: isArchived ? "Unarchive Note" : "Archive Note", category: .note,
                    systemImage: isArchived ? "tray.and.arrow.up" : "archivebox",
                    keywords: isArchived ? ["unarchive", "restore", "archive"] : ["archive", "hide", "done"],
                    footerVerb: isArchived ? "unarchive" : "archive") { _, _ in
                    do {
                        try store.setArchived(!isArchived, path: notePath)
                        showCommandPaletteToast(isArchived ? "Note unarchived" : "Note archived")
                    } catch {
                        commandPaletteAlertMessage = error.localizedDescription
                    }
                }
            }

            add("delete-note", title: "Delete Note", category: .note, systemImage: "trash",
                keywords: ["delete", "remove", "trash"], isDestructive: true, footerVerb: "delete") { _, _ in
                commandPaletteDeletePath = notePath
            }
        }

        return commands
    }

    private func buildGlobalLauncherCommands() -> [LauncherCommand] {
        var commands: [LauncherCommand] = []

        func add(
            _ id: String,
            target: CommandTarget? = nil,
            title: String,
            subtitle: String? = nil,
            category: LauncherCommandCategory,
            systemImage: String,
            keywords: [String],
            boundTarget: LauncherBoundTarget? = nil,
            footerVerb: String = "run",
            dispositionSupport: DispositionSupport = .none,
            perform: @escaping @MainActor (OpenDisposition?) -> Void
        ) {
            commands.append(LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    target: target ?? .globalCommand(id),
                    title: title,
                    subtitle: subtitle,
                    category: category,
                    systemImage: systemImage,
                    keywords: keywords,
                    boundTarget: boundTarget,
                    footerVerb: footerVerb,
                    dispositionSupport: dispositionSupport
                )
            ) { _, disposition in perform(disposition) })
        }

        // Contextual active-note commands & pinned commands
        if let activePath = activeNotePathForCommands {
            let activeDir = store.pathCatalog.companionDirectory(forStorage: activePath)
            commands.append(contentsOf: buildPathTargetCommands(
                scope: store.pathCatalog.scope(forStorageDirectory: activeDir),
                activeNotePath: activePath,
                includeScopedCreation: false
            ))
        } else {
            let rootPinnedCommands = store.resolvedPinnedCommands(forNotePath: nil)
            for resolved in rootPinnedCommands {
                commands.append(makePinnedCommand(resolved))
            }
        }

        if canInsertDocumentBlockInScene {
            add(CommandID.insertInlineView, target: .command(id: CommandID.insertInlineView),
                   title: "Insert Inline View…", category: .note, systemImage: "list.bullet.rectangle",
                   keywords: ["insert", "view", "filter", "embed"], footerVerb: "insert") { _ in
                let request = DocumentBlockRequest(.inlineView)
                documentBlockRequests.send(request)
            }
            add(CommandID.insertKanbanColumn, target: .command(id: CommandID.insertKanbanColumn),
                   title: "Insert Kanban Column", category: .note, systemImage: "rectangle.split.3x1",
                   keywords: ["insert", "kanban", "column", "embed"], footerVerb: "insert") { _ in
                let request = DocumentBlockRequest(.kanbanColumn)
                documentBlockRequests.send(request)
            }
        }

        // Global workspace commands (zero raw paths in subtitles)
        let activeCreateTarget = activeNewNoteDirectory.isEmpty
            ? nil
            : LauncherRanker.resolveTarget(
                forScope: store.pathCatalog.scope(forStorageDirectory: activeNewNoteDirectory),
                entries: store.index.entries,
                pathCatalog: store.pathCatalog
            )

        func addDispatched(
            _ id: String,
            title: String,
            subtitle: String? = nil,
            category: LauncherCommandCategory,
            systemImage: String,
            keywords: [String],
            boundTarget: LauncherBoundTarget? = nil,
            footerVerb: String = "run",
            dispositionSupport: DispositionSupport = .none
        ) {
            add(
                id,
                title: title,
                subtitle: subtitle,
                category: category,
                systemImage: systemImage,
                keywords: keywords,
                boundTarget: boundTarget,
                footerVerb: footerVerb,
                dispositionSupport: dispositionSupport
            ) { disposition in
                _ = dispatchCommandTarget(.command(id: id), input: nil, disposition: disposition)
            }
        }

        addDispatched(CommandID.newNote, title: "New Note",
            subtitle: activeCreateTarget == nil ? "Create in workspace root" : nil,
            category: .note, systemImage: "square.and.pencil",
            keywords: ["create", "draft", "document", "add"],
            boundTarget: activeCreateTarget, footerVerb: "create",
            dispositionSupport: .allPaneTargets(default: .currentPane))

        addDispatched(CommandID.newContact, title: "New Contact",
            subtitle: activeCreateTarget == nil ? "Create in workspace root" : nil,
            category: .note, systemImage: "person.badge.plus",
            keywords: ["create", "person", "contact", "add"],
            boundTarget: activeCreateTarget, footerVerb: "create")

        addDispatched(CommandID.newView, title: "New View",
            subtitle: activeCreateTarget == nil ? "Create in workspace root" : nil,
            category: .views, systemImage: "doc.text.magnifyingglass",
            keywords: ["create", "view", "kanban", "calendar", "todos", "contacts", "add"],
            boundTarget: activeCreateTarget, footerVerb: "create")

        addDispatched(CommandID.newTemplate, title: "New Template",
            subtitle: activeCreateTarget == nil ? "Create in workspace root" : nil,
            category: .note, systemImage: NoteDocument.DocumentKind.template.defaultSystemIcon,
            keywords: ["create", "template", "add"],
            boundTarget: activeCreateTarget, footerVerb: "create")

        commands += TemplateChoice.options(from: store.allTemplates).map { makeTemplateCommand($0, scope: nil, destination: activeCreateTarget) }

        addDispatched(CommandID.searchWorkspace, title: "Search", subtitle: "Find across all notes",
            category: .navigation, systemImage: "magnifyingglass",
            keywords: ["search", "find", "grep", "query", "workspace"],
            footerVerb: "open")

        addDispatched(CommandID.goHome, title: "Go to Home", category: .navigation, systemImage: "house",
            keywords: ["home", "root", "start"], footerVerb: "open",
            dispositionSupport: .allPaneTargets(default: .currentPane))

        addDispatched(CommandID.layoutNew, title: "Layout: New Layout…",
            subtitle: "Create a live workspace layout",
            category: .navigation, systemImage: "square.grid.2x2.fill",
            keywords: ["layout", "workspace", "space", "new", "create"], footerVerb: "create")
        addDispatched(CommandID.layoutEditCurrent, title: "Layout: Edit Current Layout…",
            subtitle: "Rename, change icon, or edit workspace roots",
            category: .navigation, systemImage: "slider.horizontal.3",
            keywords: ["layout", "workspace", "roots", "edit"], footerVerb: "open")
        if !layoutController.activeLayoutID.isDefault {
            addDispatched(CommandID.layoutDeleteCurrent, title: "Layout: Delete Current Layout…",
                subtitle: "Remove \(store.layout(id: layoutController.activeLayoutID).name)",
                category: .navigation, systemImage: "trash",
                keywords: ["layout", "workspace", "delete", "remove"], footerVerb: "run")
        }
        for layout in store.layouts {
            let cmdID = CommandID.switchLayout(id: layout.id)
            let rootTitles = layout.rootPaths.map { rootPath in
                WorkspaceSidebarTree.node(forLogicalPath: rootPath, in: store.sidebarTree)?.title
                    ?? WorkspacePath.displayName(forDirectory: CanonicalLogicalPath(rootPath).relativeDirectoryPath)
            }
            let label = SidebarSwitcherLayoutPresentation.displayLabel(for: layout, sidebarTree: store.sidebarTree)
            addDispatched(
                cmdID,
                title: "Layout: Switch to \(label)",
                subtitle: rootTitles.isEmpty ? "Full workspace" : rootTitles.joined(separator: ", "),
                category: .navigation,
                systemImage: "square.grid.2x2",
                keywords: ["layout", "workspace", "switch", layout.name] + rootTitles + layout.rootPaths,
                footerVerb: "switch"
            )
        }

        // Views: keyed by canonical logical path so running them doesn't create duplicate
        // command rows alongside the view's own note entry; filtered out when paths are already shown.
        for view in store.allViews {
            let viewPath = view.id
            let target = LauncherRanker.pathTarget(forStoragePath: viewPath, pathCatalog: store.pathCatalog)
            add("view-\(viewPath)", target: target, title: "Open \(view.title)",
                category: .views, systemImage: view.systemIcon,
                keywords: ["view", view.title, view.viewAs.rawValue], footerVerb: "open",
                dispositionSupport: .allPaneTargets(default: .currentPane)) { disposition in
                openEntry(viewPath, disposition: disposition)
            }
        }

        if canGoBack {
            addDispatched(CommandID.back, title: "Go Back", category: .navigation, systemImage: "chevron.left",
                keywords: ["back", "previous", "history"])
        }

        if canGoForward {
            addDispatched(CommandID.forward, title: "Go Forward", category: .navigation, systemImage: "chevron.right",
                keywords: ["forward", "next", "history"])
        }

        addDispatched(CommandID.toggleHiddenPaths,
            title: store.showHiddenPaths ? "Hide Hidden Paths" : "Show Hidden Paths",
            subtitle: store.showHiddenPaths ? "Hide paths marked as hidden" : "Temporarily show paths marked as hidden",
            category: .views, systemImage: store.showHiddenPaths ? "eye.slash" : "eye",
            keywords: ["hidden", "paths", "views", "dotfiles", "show", "hide", "sidebar"])

        addDispatched(CommandID.settings, title: "Open Settings", category: .settings, systemImage: "gearshape",
            keywords: ["settings", "preferences", "sync", "account", "editor"],
            footerVerb: "open")

        addDispatched(CommandID.resetAllHotkeys, title: "Reset All Hotkeys",
            subtitle: "Restore all keyboard shortcuts to defaults",
            category: .settings, systemImage: "arrow.counterclockwise",
            keywords: ["reset", "hotkeys", "shortcuts", "keymap", "defaults"],
            footerVerb: "reset")

        if openAddDevice != nil {
            addDispatched(CommandID.addDevice, title: "Add a Device",
                subtitle: "Create a pairing link for another device",
                category: .settings, systemImage: "qrcode",
                keywords: ["device", "pair", "pairing", "link", "offer", "qr", "android", "iphone", "ipad", "mac", "sync"],
                footerVerb: "open")
        }

        if showsSidebar {
            for entry in joinedGroups where entry.location != activeGroupLocation {
                add("switch-group-\(entry.id)", title: "Switch Group: \(entry.name)",
                    subtitle: "Switch active workspace", category: .groups, systemImage: "person.2",
                    keywords: ["group", "switch", "workspace", "household", entry.name], footerVerb: "switch",
                    dispositionSupport: openGroupInNewWindow != nil ? .windowOnly : .none) { disposition in
                    if disposition == .newWindow, let openGroupInNewWindow {
                        openGroupInNewWindow(entry)
                        return
                    }
                    Task {
                        #if targetEnvironment(macCatalyst)
                        layoutController.flushAllPanes()
                        layoutController.persistImmediately()
                        #endif
                        webViewPool.evictAll()
                        do {
                            try await switchGroup(entry)
                        } catch {
                            commandPaletteAlertMessage = error.localizedDescription
                        }
                    }
                }
            }
        }

        if openBrowserTabAction != nil {
            addDispatched(CommandID.newBrowserTab, title: "Open Browser", subtitle: "Open the in-app browser",
                category: .navigation, systemImage: "globe",
                keywords: ["browser", "web", "url", "tab", "open", "new", "safari", "http"],
                footerVerb: "open",
                dispositionSupport: .allPaneTargets(default: .newTab))
        }

        #if targetEnvironment(macCatalyst)
        if macToggleSidebarAction != nil {
            addDispatched(CommandID.toggleSidebar, title: "Toggle Sidebar", category: .window, systemImage: "sidebar.left",
                keywords: ["sidebar", "hide", "show", "navigation"])
        }
        if macTogglePropertiesAction != nil {
            addDispatched(CommandID.toggleProperties, title: "Toggle Properties", category: .window, systemImage: "sidebar.right",
                keywords: ["properties", "inspector", "metadata", "frontmatter", "sidebar", "hide", "show"])
        }
        if macNewTabAction != nil {
            addDispatched(CommandID.newTab, title: "New Tab", category: .window, systemImage: "plus.square.on.square",
                keywords: ["tab", "open", "new"])
        }
        if macReopenClosedTabAction != nil {
            addDispatched(CommandID.reopenClosedTab, title: "Reopen Closed Tab", category: .window, systemImage: "arrow.uturn.backward.square",
                keywords: ["reopen", "undo", "closed", "tab", "restore", "pane"])
        }
        if macSplitVerticallyAction != nil {
            addDispatched(CommandID.splitVertically, title: "Split Right", subtitle: "Split vertically",
                category: .window, systemImage: "rectangle.split.2x1",
                keywords: ["split", "right", "vertical", "pane"])
        }
        if macSplitHorizontallyAction != nil {
            addDispatched(CommandID.splitHorizontally, title: "Split Down", subtitle: "Split horizontally",
                category: .window, systemImage: "rectangle.split.1x2",
                keywords: ["split", "down", "horizontal", "pane"])
        }
        if macClosePaneOrTabAction != nil {
            addDispatched(CommandID.close, title: "Close Pane or Tab", category: .window, systemImage: "xmark.square",
                keywords: ["close", "pane", "tab"])
        }
        if macNextTabAction != nil {
            addDispatched(CommandID.nextTab, title: "Next Tab", category: .window, systemImage: "arrow.right.square",
                keywords: ["tab", "next", "switch"])
        }
        if macPreviousTabAction != nil {
            addDispatched(CommandID.previousTab, title: "Previous Tab", category: .window, systemImage: "arrow.left.square",
                keywords: ["tab", "previous", "switch"])
        }

        addDispatched(CommandID.openInNewWindow, title: "Open in New Window",
            subtitle: "Open current view in a detached window", category: .window,
            systemImage: "macwindow.badge.plus",
            keywords: ["window", "detach", "detached", "pop out", "independent", "open", "new"])

        addDispatched(CommandID.openFolder, title: "Open Folder…",
            subtitle: "Open a local directory as a workspace", category: .window,
            systemImage: "folder.badge.plus",
            keywords: ["folder", "directory", "open", "local", "workspace"])

        addDispatched(CommandID.newWindow, title: "New Window", category: .window, systemImage: "macwindow.badge.plus",
            keywords: ["window", "new", "open"])

        addDispatched(
            CommandID.editorToggleToolbar,
            title: "Editor: Toggle Toolbar",
            subtitle: EditorPreferencesStore.shared.toolbarPlacement.isVisible ? "Hide editor toolbar" : "Show editor toolbar",
            category: .editor,
            systemImage: "menubar.rectangle",
            keywords: ["editor", "toolbar", "formatting", "bar", "hide", "show", "toggle", "chrome"]
        )
        #endif

        if activeEditorTarget.canEdit {
            if activeEditorTarget.canFormatProse {
                addDispatched(
                    CommandID.editorToggleBold,
                    title: "Editor: Toggle Bold",
                    category: .editor,
                    systemImage: SegmentedEditorToolbarSpec.boldSymbol,
                    keywords: ["editor", "bold", "strong", "format", "style", "text"]
                )
            }
            addDispatched(
                CommandID.editorToggleBullet,
                title: "Editor: Toggle Bullet List",
                category: .editor,
                systemImage: SegmentedEditorToolbarSpec.bulletSymbol,
                keywords: ["editor", "bullet", "list", "unordered", "point", "format"]
            )
            addDispatched(
                CommandID.editorToggleChecklist,
                title: "Editor: Toggle Checklist",
                category: .editor,
                systemImage: "checklist",
                keywords: ["editor", "checklist", "todo", "task", "checkbox", "list"]
            )
            addDispatched(
                CommandID.editorHeading1,
                title: "Editor: Heading 1",
                category: .editor,
                systemImage: "textformat.size.larger",
                keywords: ["editor", "heading", "h1", "title", "header", "style"]
            )
            addDispatched(
                CommandID.editorHeading2,
                title: "Editor: Heading 2",
                category: .editor,
                systemImage: "textformat.size",
                keywords: ["editor", "heading", "h2", "subtitle", "header", "style"]
            )
            addDispatched(
                CommandID.editorHeading3,
                title: "Editor: Heading 3",
                category: .editor,
                systemImage: "textformat.size.smaller",
                keywords: ["editor", "heading", "h3", "header", "style"]
            )
            addDispatched(
                CommandID.editorBody,
                title: "Editor: Body",
                category: .editor,
                systemImage: "text.alignleft",
                keywords: ["editor", "body", "paragraph", "plain", "normal", "style"]
            )
            addDispatched(
                CommandID.editorCreatePage,
                title: "Editor: Create Page from Selection",
                category: .editor,
                systemImage: SegmentedEditorToolbarSpec.createPageSymbol,
                keywords: ["editor", "create", "page", "promote", "selection", "link", "subnote"]
            )
            addDispatched(
                CommandID.editorAttachPhoto,
                title: "Editor: Attach Photo",
                category: .editor,
                systemImage: "photo.on.rectangle",
                keywords: ["editor", "attach", "photo", "image", "picture", "library", "insert"]
            )
            if activeEditorTarget.canTakePhoto {
                addDispatched(
                    CommandID.editorTakePhoto,
                    title: "Editor: Take Photo",
                    category: .editor,
                    systemImage: "camera",
                    keywords: ["editor", "attach", "camera", "photo", "capture", "insert"]
                )
            }
            addDispatched(
                CommandID.editorRecordVoiceNote,
                title: "Editor: Record Voice Note",
                category: .editor,
                systemImage: "mic",
                keywords: ["editor", "record", "voice", "audio", "note", "mic", "microphone", "attach"]
            )
            addDispatched(
                CommandID.editorChooseFile,
                title: "Editor: Choose File",
                category: .editor,
                systemImage: "doc",
                keywords: ["editor", "attach", "file", "document", "pdf", "insert"]
            )
        }

        // Saved Launcher Presets ("meta-commands")
        for preset in KeymapStore.shared.presets {
            commands.append(makeLauncherPresetCommand(preset))
        }

        for hostCmd in store.pluginHost.launcherCommands() {
            let cmd = hostCmd.command
            add(
                hostCmd.canonicalCommandID,
                title: cmd.title,
                subtitle: cmd.subtitle,
                category: cmd.acceptsPathParameter ? .create : .navigation,
                systemImage: cmd.systemImage,
                keywords: ["plugin", cmd.title],
                footerVerb: cmd.parameters.isEmpty ? (cmd.dispositionSupport != nil ? "open" : "run") : "compose",
                dispositionSupport: cmd.dispositionSupport?.dispositionSupport ?? .none,
                perform: { disposition in
                    _ = dispatchCommandTarget(.command(id: hostCmd.canonicalCommandID), input: nil, disposition: disposition)
                }
            )
        }

        return commands
    }

    private func makeLauncherPresetCommand(_ preset: LauncherPreset) -> LauncherCommand {
        LauncherCommand(
            descriptor: LauncherCommandDescriptor(
                target: .launcherPreset(id: preset.id),
                title: preset.title,
                subtitle: preset.spec.summarySubtitle,
                category: .navigation,
                systemImage: preset.spec.tab.systemImage,
                keywords: ["preset", "launcher", "meta", preset.spec.tab.title, preset.spec.query],
                footerVerb: "open"
            )
        ) { _, _ in
            _ = dispatchCommandTarget(.launcherPreset(id: preset.id), input: nil)
        }
    }

    private func runPluginLauncherCommand(
        _ hostCmd: SpitiPluginHost.HostPluginLauncherCommand,
        boundArguments: [String: String] = [:],
        disposition: OpenDisposition? = nil,
        contextLogicalPath: String? = nil
    ) {
        let invokingSceneID = commandBridge.registeredSceneID ?? (windowSceneID ?? "default")
        let hostSelectedPath = store.pluginHost.selectedLogicalPath
        let snapPath: String?
        let snapSel: PluginEditorSelection?
        if let contextLogicalPath {
            snapPath = contextLogicalPath
            let matchesSelected = hostSelectedPath.map { CanonicalLogicalPath($0) } == CanonicalLogicalPath(contextLogicalPath)
            snapSel = matchesSelected ? store.pluginHost.editor.currentSelection : nil
        } else {
            snapPath = hostSelectedPath
            snapSel = store.pluginHost.editor.currentSelection
        }
        let wasOpen = launcherSession.isOpen
        let openToken = launcherSession.presentation.selectionToken
        Task { @MainActor in
            let dynamic = await store.pluginHost.dynamicParameters(
                for: hostCmd.canonicalCommandID,
                boundArguments: boundArguments
            )
            // If launched from an open launcher and the user dismissed or replaced it while
            // dynamicParameters was in flight, abort instead of resurrecting or running stale work.
            if wasOpen && (!launcherSession.isOpen || launcherSession.presentation.selectionToken != openToken) {
                return
            }
            let allParams = hostCmd.command.parameters + dynamic
            if let firstUnboundIndex = allParams.firstIndex(where: {
                (boundArguments[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) {
                let activeParam = allParams[firstUnboundIndex]
                let initialQuery = activeParam.kind == .path ? activeParam.placeholder : ""
                launcherSession.open(LauncherPresentationState(
                    spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: initialQuery),
                    querySelection: initialQuery.isEmpty ? .end : .selectAll,
                    selectionToken: UUID(),
                    composition: LauncherCommandComposition(
                        canonicalCommandID: hostCmd.canonicalCommandID,
                        title: hostCmd.command.title,
                        parameterSummary: hostCmd.command.parameterSummary,
                        baseParameters: hostCmd.command.parameters,
                        dynamicParameters: dynamic,
                        boundArguments: boundArguments,
                        activeParameterIndex: firstUnboundIndex,
                        contextLogicalPath: snapPath,
                        contextSelection: snapSel
                    )
                ))
                return
            }

            let invoke = {
                let invocation = PluginCommandInvocation(
                    logicalPath: snapPath,
                    selection: snapSel,
                    boundArguments: boundArguments
                )
                store.pluginHost.withActiveScene(invokingSceneID) {
                    hostCmd.command.perform(invocation, disposition?.pluginOpenDisposition)
                }
            }
            if !usesSidebarNavigation && launcherSession.isOpen {
                pendingLauncherAction = invoke
                launcherSession.dismiss()
            } else {
                launcherSession.dismiss()
                invoke()
            }
        }
    }

    private func executeComposedPluginCommand(
        _ composition: LauncherCommandComposition,
        disposition: OpenDisposition?
    ) {
        if let hostCmd = store.pluginHost.launcherCommands().first(where: {
            $0.canonicalCommandID == composition.canonicalCommandID
        }) {
            let invokingSceneID = commandBridge.registeredSceneID ?? (windowSceneID ?? "default")
            let invocation = PluginCommandInvocation(
                logicalPath: composition.contextLogicalPath,
                selection: composition.contextSelection,
                boundArguments: composition.boundArguments
            )
            store.pluginHost.withActiveScene(invokingSceneID) {
                hostCmd.command.perform(invocation, disposition?.pluginOpenDisposition)
            }
            return
        }
        let target = CommandTarget.command(
            id: composition.canonicalCommandID,
            boundArguments: composition.boundArguments
        )
        let contextScope = composition.contextLogicalPath.map { CanonicalLogicalPath($0) }
        _ = dispatchCommandTarget(target, input: nil, disposition: disposition, contextScope: contextScope)
    }

    private func resolveLauncherCommand(for target: CommandTarget) -> LauncherCommand? {
        switch target {
        case .parameterizedCommand(let id, let boundArguments):
            guard let spec = store.commandCatalog.command(id: id) else {
                return nil
            }
            let title = store.commandCatalog.formattedTitle(
                canonicalCommandID: id,
                boundArguments: boundArguments,
                includePluginPrefix: true
            )
            return LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    target: target,
                    title: title,
                    subtitle: spec.pluginDisplayName != nil ? "Runs on active note" : nil,
                    category: spec.pluginDisplayName != nil ? .navigation : .create,
                    systemImage: spec.systemImage,
                    keywords: [title] + Array(boundArguments.values),
                    footerVerb: spec.pluginDisplayName != nil ? "run" : "create",
                    dispositionSupport: spec.dispositionSupport
                )
            ) { typedTitle, disposition in
                _ = dispatchCommandTarget(target, input: typedTitle, disposition: disposition)
            }
        case .scopedCommand(_, let scopePath):
            return buildPathTargetCommands(
                scope: scopePath,
                activeNotePath: nil,
                includeScopedCreation: true
            ).first(where: { $0.target == target })
        case .launcherPreset(let id):
            guard let preset = KeymapStore.shared.preset(id: id) else { return nil }
            return makeLauncherPresetCommand(preset)
        case .command:
            return buildGlobalLauncherCommands().first(where: { $0.target == target })
        case .path:
            return nil
        }
    }

    @discardableResult
    private func dispatchCommandTarget(
        _ target: CommandTarget,
        input: String?,
        disposition: OpenDisposition? = nil,
        contextScope: CanonicalLogicalPath? = nil,
        sourcePaneID: UUID? = nil
    ) -> CommandDispatchResult {
        let disposition = disposition ?? KeymapStore.shared.overrides[target]?.disposition?.openDisposition
        switch target {
        case .command(let id):
            if id == CommandID.launcher {
                if isLauncherOpen {
                    launcherSession.dismiss()
                } else {
                    launcherSession.open()
                }
                return .executed
            }
            // Dismiss any open Launcher before executing non-launcher commands.
            if isLauncherOpen {
                launcherSession.dismiss()
            }
            switch id {
            case CommandID.newNote:
                return executeNewNoteCommand(
                    boundArguments: [:],
                    input: input,
                    contextScope: contextScope,
                    disposition: disposition,
                    sourcePaneID: sourcePaneID
                )
            case CommandID.newContact:
                presentNewContact(inDirectory: activeNewNoteDirectory)
                return .executed
            case CommandID.newView:
                presentNewView(inDirectory: activeNewNoteDirectory)
                return .executed
            case CommandID.newTemplate:
                createNewTemplate()
                return .executed
            case CommandID.saveNote:
                saveActiveNote()
                return .executed
            case CommandID.insertInlineView, CommandID.insertKanbanColumn:
                let kind: DocumentBlockKind = id == CommandID.insertInlineView ? .inlineView : .kanbanColumn
                let request = DocumentBlockRequest(kind)
                documentBlockRequests.send(request)
                return request.accepted ? .executed : .unavailable(reason: "Open an editable note to insert a View")
            case CommandID.searchWorkspace:
                openSearch(tag: nil, focusField: true)
                return .executed
            case CommandID.goHome:
                if let startPath = store.resolvedStartPageStoragePath {
                    openEntry(startPath, disposition: disposition)
                }
                return .executed
            case CommandID.settings:
                openSettings()
                return .executed
            case CommandID.resetAllHotkeys:
                confirmingResetAllHotkeys = true
                return .executed
            case CommandID.addDevice:
                guard let openAddDevice else { return .unavailable(reason: "Device pairing unavailable") }
                openAddDevice()
                return .executed
            case CommandID.back:
                guard canGoBack else { return .unavailable(reason: "Cannot go back") }
                goBackInSidebar()
                return .executed
            case CommandID.forward:
                guard canGoForward else { return .unavailable(reason: "Cannot go forward") }
                goForwardInSidebar()
                return .executed
            case CommandID.toggleHiddenPaths:
                store.toggleShowHiddenPaths()
                return .executed
            case CommandID.focusLocationBar:
                guard let action = focusLocationBarAction else { return .unavailable(reason: "Location bar unavailable") }
                action()
                return .executed
            case CommandID.toggleSidebar:
                guard let action = macToggleSidebarAction else { return .unavailable(reason: "Sidebar unavailable") }
                action()
                return .executed
            case CommandID.toggleProperties:
                guard let action = macTogglePropertiesAction else { return .unavailable(reason: "Properties unavailable") }
                action()
                return .executed
            case CommandID.newTab:
                guard let action = macNewTabAction else { return .unavailable(reason: "Tabs unavailable") }
                action()
                return .executed
            case CommandID.reopenClosedTab:
                guard let action = macReopenClosedTabAction else { return .unavailable(reason: "No recently closed tab") }
                action()
                return .executed
            case CommandID.newBrowserTab:
                guard openBrowserTabAction != nil else { return .unavailable(reason: "Browser tabs unavailable") }
                openInAppBrowser(url: WorkspacePath.blankBrowserURL, disposition: disposition)
                return .executed
            case CommandID.previousTab:
                guard let action = macPreviousTabAction else { return .unavailable(reason: "Tabs unavailable") }
                action()
                return .executed
            case CommandID.nextTab:
                guard let action = macNextTabAction else { return .unavailable(reason: "Tabs unavailable") }
                action()
                return .executed
            case CommandID.splitVertically:
                guard let action = macSplitVerticallyAction else { return .unavailable(reason: "Split unavailable") }
                action()
                return .executed
            case CommandID.splitHorizontally:
                guard let action = macSplitHorizontallyAction else { return .unavailable(reason: "Split unavailable") }
                action()
                return .executed
            case CommandID.openInNewWindow:
                #if targetEnvironment(macCatalyst)
                let pane = layoutController.activePane
                openTargetInDetachedWindow(pane.selection, webTitle: pane.webTitle)
                return .executed
                #else
                return .unavailable(reason: "Detached windows unavailable")
                #endif
            case CommandID.openFolder:
                #if targetEnvironment(macCatalyst)
                guard WorkspaceCommandRouter.shared.openFolderPickerIfAvailable() else {
                    return .unavailable(reason: "Folder picker unavailable")
                }
                return .executed
                #else
                return .unavailable(reason: "Open Folder is available on Mac")
                #endif
            case CommandID.newWindow:
                #if targetEnvironment(macCatalyst)
                openWindow(id: "workspace")
                return .executed
                #else
                return .unavailable(reason: "New window unavailable")
                #endif
            case CommandID.close:
                if let action = macClosePaneOrTabAction {
                    action()
                    return .executed
                }
                #if targetEnvironment(macCatalyst)
                if !showsSidebar {
                    SpitiCommands.closeActiveMacWindow()
                    return .executed
                }
                return .unavailable(reason: "Nothing open to close")
                #else
                return .unavailable(reason: "Close unavailable")
                #endif
            case CommandID.focusPaneLeft:
                guard let action = macFocusPaneAction else { return .unavailable(reason: "Split panes unavailable") }
                action(.left)
                return .executed
            case CommandID.focusPaneRight:
                guard let action = macFocusPaneAction else { return .unavailable(reason: "Split panes unavailable") }
                action(.right)
                return .executed
            case CommandID.focusPaneUp:
                guard let action = macFocusPaneAction else { return .unavailable(reason: "Split panes unavailable") }
                action(.up)
                return .executed
            case CommandID.focusPaneDown:
                guard let action = macFocusPaneAction else { return .unavailable(reason: "Split panes unavailable") }
                action(.down)
                return .executed
            case CommandID.editorToggleToolbar:
                #if targetEnvironment(macCatalyst)
                EditorPreferencesStore.shared.toggleToolbar()
                return .executed
                #else
                return .unavailable(reason: "Editor toolbar toggle is only available on Mac")
                #endif
            case CommandID.layoutNew:
                launcherSession.dismiss()
                presentNewLayoutSheet(initialRootPath: nil)
                return .executed
            case CommandID.layoutEditCurrent:
                launcherSession.dismiss()
                layoutEditorPresentation = LayoutEditorPresentation(
                    existingLayout: store.layout(id: layoutController.activeLayoutID),
                    initialRootPath: nil
                )
                return .executed
            case CommandID.layoutDeleteCurrent:
                guard !layoutController.activeLayoutID.isDefault else {
                    return .unavailable(reason: "Default layout cannot be deleted")
                }
                launcherSession.dismiss()
                pendingDeleteLayoutID = layoutController.activeLayoutID
                return .executed
            default:
                if let targetLayoutID = CommandID.layoutID(forSwitchCommand: id) {
                    launcherSession.dismiss()
                    selectLayout(targetLayoutID)
                    return .executed
                }
                if let editorAction = CommandID.editorAction(for: id) {
                    if activeEditorTarget.perform(editorAction) {
                        return .executed
                    }
                    return .unavailable(reason: "Open an editable note to run editor commands")
                }
                if let tabIdx = CommandID.tabIndex(for: id) {
                    guard let action = macSelectTabAtIndexAction else { return .unavailable(reason: "Tabs unavailable") }
                    action(tabIdx)
                    return .executed
                }
                if let hostCmd = store.pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == id }) {
                    var args: [String: String] = [:]
                    if let input, !input.isEmpty,
                       let pathParam = hostCmd.command.parameters.first(where: { $0.kind == .path }) {
                        args[pathParam.id] = input
                    }
                    runPluginLauncherCommand(hostCmd, boundArguments: args, disposition: disposition)
                    return .executed
                }
                if let cmd = buildGlobalLauncherCommands().first(where: { $0.target == target }) {
                    cmd.perform(input, disposition)
                    return .executed
                }
                let label = KeymapStore.shared.title(for: target)
                showCommandPaletteToast("Command unavailable: \(label)")
                return .unavailable(reason: label)
            }

        case .parameterizedCommand(let id, let boundArguments):
            if id == CommandID.newNote {
                return executeNewNoteCommand(
                    boundArguments: boundArguments,
                    input: input,
                    contextScope: contextScope,
                    disposition: disposition,
                    sourcePaneID: sourcePaneID
                )
            }
            if let hostCmd = store.pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == id }) {
                let contextPath = contextScope.map { store.pathCatalog.displayLogicalPath(for: $0) }
                runPluginLauncherCommand(
                    hostCmd,
                    boundArguments: boundArguments,
                    disposition: disposition,
                    contextLogicalPath: contextPath
                )
                return .executed
            }
            let label = KeymapStore.shared.title(for: target)
            showCommandPaletteToast("Command unavailable: \(label)")
            return .unavailable(reason: label)

        case .path(let canonicalPath):
            switch store.resolveTarget(forLogicalPath: canonicalPath.rawValue) {
            case .note(let storagePath, let isArchived) where !isArchived:
                launcherSession.dismiss()
                openEntry(storagePath, disposition: disposition)
                return .executed
            case .root:
                launcherSession.dismiss()
                if let startPath = store.resolvedStartPageStoragePath {
                    openEntry(startPath, disposition: disposition)
                }
                return .executed
            case .virtualPlugin(let logicalPath):
                launcherSession.dismiss()
                openEntry(logicalPath, disposition: disposition)
                return .executed
            case .folder:
                launcherSession.open(LauncherPresentationState(
                    spec: LauncherPresetSpec(tab: .paths, pathScope: LauncherPathScope(path: canonicalPath), query: ""),
                    querySelection: .end,
                    selectionToken: UUID(),
                    composition: nil
                ))
                return .executed
            case .note, .missing, .storageCollision, .invalidPath:
                showCommandPaletteToast("Target not found: \(canonicalPath.rawValue)")
                return .staleTarget(label: canonicalPath.rawValue)
            }

        case .scopedCommand:
            if let cmd = resolveLauncherCommand(for: target) {
                launcherSession.dismiss()
                cmd.perform(input, disposition)
                return .executed
            }
            let label = KeymapStore.shared.title(for: target)
            showCommandPaletteToast("Target not found: \(label)")
            return .staleTarget(label: label)

        case .launcherPreset(let id):
            guard let preset = KeymapStore.shared.preset(id: id) else {
                let label = KeymapStore.shared.title(for: target)
                showCommandPaletteToast("Preset not found: \(label)")
                return .staleTarget(label: label)
            }
            launcherSession.open(LauncherPresentationState(
                spec: preset.spec,
                querySelection: .end,
                selectionToken: UUID(),
                composition: nil
            ))
            return .executed
        }
    }

    private func resolveCatalogInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
        switch target {
        case .parameterizedCommand(let id, let boundArguments):
            if let spec = store.commandCatalog.command(id: id) {
                return ResolvedCommandTargetInfo(
                    title: store.commandCatalog.formattedTitle(
                        canonicalCommandID: id,
                        boundArguments: boundArguments,
                        includePluginPrefix: true
                    ),
                    subtitle: spec.pluginDisplayName != nil ? "Runs on active note" : nil,
                    systemImage: spec.systemImage,
                    isStale: false
                )
            }
            return ResolvedCommandTargetInfo(
                title: KeymapStore.shared.title(for: target),
                subtitle: "Command unavailable",
                systemImage: "command",
                isStale: true
            )
        case .command(let id):
            if let def = CommandRegistry.definition(for: target) {
                return ResolvedCommandTargetInfo(title: def.title, subtitle: def.subtitle, systemImage: "command", isStale: false)
            }
            if let cmd = buildGlobalLauncherCommands().first(where: { $0.target == target }) {
                return ResolvedCommandTargetInfo(
                    title: cmd.descriptor.title,
                    subtitle: cmd.descriptor.subtitle,
                    systemImage: cmd.descriptor.systemImage,
                    isStale: false
                )
            }
            if CommandID.isPluginCommand(id) {
                return ResolvedCommandTargetInfo(
                    title: KeymapStore.shared.title(for: target),
                    subtitle: "Plugin command unavailable",
                    systemImage: "puzzlepiece",
                    isStale: true
                )
            }
            return ResolvedCommandTargetInfo(
                title: KeymapStore.shared.title(for: target),
                subtitle: nil,
                systemImage: "command",
                isStale: false
            )

        case .path(let canonicalPath):
            switch store.resolveTarget(forLogicalPath: canonicalPath.rawValue) {
            case .note(let storagePath, let isArchived) where !isArchived:
                let entry = store.linkMetadataEntry(forPath: storagePath)
                let displayTitle = (entry?.title.isEmpty == false ? entry?.title : nil)
                    ?? WorkspacePath.fileStem(for: storagePath, in: store.pathCatalog)
                return ResolvedCommandTargetInfo(
                    title: displayTitle,
                    subtitle: canonicalPath.rawValue,
                    systemImage: "doc.text",
                    isStale: false
                )
            case .root:
                return ResolvedCommandTargetInfo(
                    title: "Home",
                    subtitle: canonicalPath.rawValue,
                    systemImage: "house",
                    isStale: false
                )
            case .virtualPlugin:
                return ResolvedCommandTargetInfo(
                    title: KeymapStore.shared.title(for: target),
                    subtitle: canonicalPath.rawValue,
                    systemImage: "puzzlepiece",
                    isStale: false
                )
            case .folder(let dir, _):
                return ResolvedCommandTargetInfo(
                    title: WorkspacePath.displayName(forDirectory: dir),
                    subtitle: canonicalPath.rawValue,
                    systemImage: "folder",
                    isStale: false
                )
            case .note, .missing, .storageCollision, .invalidPath:
                return ResolvedCommandTargetInfo(
                    title: KeymapStore.shared.title(for: target),
                    subtitle: canonicalPath.rawValue,
                    systemImage: "doc.text",
                    isStale: true
                )
            }

        case .scopedCommand(_, let scopePath):
            if let cmd = resolveLauncherCommand(for: target) {
                return ResolvedCommandTargetInfo(
                    title: cmd.descriptor.title,
                    subtitle: store.pathCatalog.displayLogicalPath(for: scopePath),
                    systemImage: cmd.descriptor.systemImage,
                    isStale: false
                )
            }
            return ResolvedCommandTargetInfo(
                title: KeymapStore.shared.title(for: target),
                subtitle: store.pathCatalog.displayLogicalPath(for: scopePath),
                systemImage: "command",
                isStale: true
            )

        case .launcherPreset(let id):
            if let preset = KeymapStore.shared.preset(id: id) {
                return ResolvedCommandTargetInfo(
                    title: preset.title,
                    subtitle: preset.spec.summarySubtitle,
                    systemImage: preset.spec.tab.systemImage,
                    isStale: false
                )
            }
            return ResolvedCommandTargetInfo(
                title: KeymapStore.shared.title(for: target),
                subtitle: "Deleted preset",
                systemImage: "bookmark.circle",
                isStale: true
            )
        }
    }
}

struct WorkspaceDestinationRouter: View {
    let destination: WorkspaceDestination
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    var searchQuery: Binding<String> = .constant("")
    var searchSelectedTags: Binding<Set<String>> = .constant([])
    var pendingSearchFocus: Binding<Bool> = .constant(false)
    let onNavigate: (WorkspaceDestination) -> Void
    let onNavigateBack: () -> Void
    let onJumpToHierarchy: (WorkspaceHierarchyTarget) -> Void
    let onOpenTagSearch: (String) -> Void
    var onOpenTreeSheet: (() -> Void)? = nil
    var onOpenPluginSettings: (() -> Void)? = nil
    var onViewCreated: ((WorkspaceView) -> Void)? = nil
    @Environment(\.activeWorkspaceLayoutID) private var activeWorkspaceLayoutID

    var body: some View {
        switch destination {
        case .file(let path, _, _) where store.pluginHost.isKnownVirtualOrUnavailablePath(path):
            WorkspacePluginContentView(
                logicalPath: path,
                store: store,
                sync: sync,
                pluginHost: store.pluginHost,
                onOpenPluginSettings: onOpenPluginSettings,
                onNavigate: onNavigate
            )
            .id(destination)
        case .file(let path, let autoFocus, let pendingSubNote):
            WorkspaceDocumentScreen(
                path: path,
                pendingSubNote: pendingSubNote,
                autoFocus: autoFocus,
                store: store,
                sync: sync,
                onNavigate: onNavigate,
                onNavigateBack: onNavigateBack,
                onJumpToHierarchy: onJumpToHierarchy,
                onOpenTagSearch: onOpenTagSearch,
                onOpenTreeSheet: onOpenTreeSheet
            )
            .id(destination)
        case .newDraft(let draft):
            WorkspaceDocumentScreen(
                path: nil,
                draft: draft,
                autoFocus: true,
                store: store,
                sync: sync,
                onNavigate: onNavigate,
                onNavigateBack: onNavigateBack,
                onJumpToHierarchy: onJumpToHierarchy,
                onOpenTagSearch: onOpenTagSearch,
                onOpenTreeSheet: onOpenTreeSheet
            )
            .id(destination)
        case .search:
            let layoutDef = store.layout(id: activeWorkspaceLayoutID)
            let layoutScope = WorkspaceLayoutScope(layoutID: layoutDef.id, rootPaths: layoutDef.rootPaths)
            WorkspaceSearchView(
                store: store,
                sync: sync,
                query: searchQuery,
                selectedTags: searchSelectedTags,
                pendingFocus: pendingSearchFocus,
                activeScope: .home,
                layoutScope: layoutScope,
                layoutName: layoutDef.name,
                onSelectPath: { selectedPath in
                    onNavigate(.file(path: selectedPath, autoFocus: false))
                },
                onOpenTreeSheet: nil,
                onViewCreated: onViewCreated
            )
            .id(destination)
        case .web(let paneID, let urlString):
            #if !targetEnvironment(macCatalyst)
            if let validURL = WorkspacePath.browserPaneURL(from: urlString) {
                WorkspaceStandaloneWebBrowserView(
                    paneID: paneID,
                    url: validURL,
                    canGoBackHistory: false,
                    canGoForwardHistory: false,
                    onGoBackHistory: onNavigateBack,
                    onGoForwardHistory: {},
                    onOpenNewWebURL: { targetURL in
                        onNavigate(.web(id: UUID(), url: targetURL.absoluteString))
                    },
                    onOpenTreeSheet: nil,
                    onNewBrowserTab: {
                        onNavigate(.web(id: UUID(), url: WorkspacePath.blankBrowserURLString))
                    }
                )
                .id(destination)
            } else {
                EmptyView()
            }
            #else
            EmptyView()
            #endif
        }
    }
}

struct WorkspaceDownloadIndicator: View {
    @ObservedObject var download: WorkspaceDownload

    var body: some View {
        Color.clear
            .frame(width: 24, height: 18)
            .overlay {
                if let status = download.status {
                    indicator(for: status)
                }
            }
    }

    private func indicator(for status: WorkspaceDownload.Status) -> some View {
        let label = status.isReceiving ? "Syncing group" : "Waiting to sync"
        let count = status.notes.map { "\($0.received) of \($0.total) notes downloaded" } ?? ""

        return Group {
            if !status.isReceiving {
                Image(systemName: "clock")
                    .font(.footnote)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(count)
        .accessibilityIdentifier("sync-download-status")
        #if targetEnvironment(macCatalyst)
        .help(count.isEmpty ? label : "\(label). \(count)")
        #endif
    }
}

enum NoteArchiveMenuAction: Equatable {
    case none
    case archive
    case unarchive
    case openArchivedParent(String)

    static func resolve(
        path: String,
        hasSavedDocument: Bool,
        isDirectlyArchived: Bool,
        archivedAncestorPath: String?
    ) -> NoteArchiveMenuAction {
        guard hasSavedDocument else {
            return .none
        }
        if isDirectlyArchived {
            return .unarchive
        }
        if let ancestor = archivedAncestorPath {
            return .openArchivedParent(ancestor)
        }
        return .archive
    }
}

struct ArchivedNoteStatusBar: View {
    let isDirectlyArchived: Bool
    let ancestorTitle: String?
    let canUnarchive: Bool
    let onUnarchive: () -> Void
    let onOpenAncestor: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label(
                    isDirectlyArchived
                        ? "This item is archived."
                        : "Archived via \(ancestorTitle ?? "parent folder").",
                    systemImage: "archivebox"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)

                Spacer(minLength: 8)

                if isDirectlyArchived && canUnarchive {
                    Button("Unarchive", action: onUnarchive)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Unarchive")
                        .accessibilityIdentifier("archived-note-unarchive-button")
                } else if !isDirectlyArchived, let onOpenAncestor {
                    Button("Open \(ancestorTitle ?? "Parent")", action: onOpenAncestor)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Open \(ancestorTitle ?? "Parent")")
                        .accessibilityIdentifier("archived-note-open-ancestor-button")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemGroupedBackground))
            Divider()
        }
        .accessibilityIdentifier("archived-note-status-bar")
    }
}

struct WorkspaceDocumentScreen: View {
    let initialPath: String?
    let draft: NewNoteDraft?
    let pendingSubNote: PendingSubNote?
    let autoFocus: Bool
    let showsBackButton: Bool
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let onNavigate: (WorkspaceDestination) -> Void
    let onNavigateBack: () -> Void
    let onJumpToHierarchy: (WorkspaceHierarchyTarget) -> Void
    let onOpenTagSearch: (String) -> Void
    let onDraftCommitted: ((String) -> Void)?
    let onOpenTreeSheet: (() -> Void)?
    let isActivePane: Bool
    let onRegisterFlush: ((UUID, @escaping () -> Void) -> Void)?
    let onUnregisterFlush: ((UUID) -> Void)?
    let shouldKeepPresenceOpen: ((String) -> Bool)?
    let onRequestFocusPane: (() -> Void)?
    let onOpenInSplit: ((String, Bool) -> Void)?

    @State private var activePath: String?
    @State private var activeDraft: NewNoteDraft?
    @State private var draftSource: String
    @State private var pendingDraftSaveTask: Task<Void, Never>?
    @State private var pendingBeginViewingTask: Task<Void, Never>?
    @State private var focusTitleTrigger = 0
    @State private var focusEditorTrigger = 0
    @State private var editorFlushHandle = EditorFlushHandle()
    @State private var blockInsertion: BlockInsertionPresentation?
    @State private var documentIsVisible = false
    @State private var moveObserverID: UUID?
    @State private var movedDocumentFrom: String?
    @Environment(\.documentBlockRequests) private var blockRequests

    private struct BlockInsertionPresentation: Identifiable {
        let id = UUID()
        let kind: DocumentBlockKind
        let hostPath: String
        let commit: SegmentedEditorSession.CapturedBlockInsertion
    }

    private var canInsertDocumentBlock: Bool {
        let document = NoteDocument(currentSource)
        return documentIsVisible && isActivePane && !document.isContact && !document.isView
    }

    @discardableResult
    private func beginBlockInsertion(_ kind: DocumentBlockKind) -> Bool {
        guard canInsertDocumentBlock, blockInsertion == nil,
              let commit = editorFlushHandle.captureBlockInsertion?() else { return false }
        blockInsertion = BlockInsertionPresentation(kind: kind, hostPath: effectivePath, commit: commit)
        return true
    }

    @discardableResult
    private func commitBlockInsertion(_ request: BlockInsertionPresentation, markdown: String, undoName: String) -> Bool {
        guard canInsertDocumentBlock, request.hostPath == effectivePath, blockInsertion?.id == request.id,
              request.commit(markdown, undoName) else { return false }
        blockInsertion = nil
        return true
    }

    @State private var toolbarActions = DocumentToolbarActionsBox()
    @State private var hasEditedSinceLastExplicitSave = false
    @State private var isEditing: Bool
    @State private var viewVisibilityToken = UUID()
    @State private var flushRegistrationToken = UUID()
    @State private var inspectorRegistrationToken = UUID()
    @State private var isEditorFocused = false
    @State private var localPropertiesOpen = false
    @State private var compactInspectorTabID = "info"
    @Environment(WorkspacePropertiesInspectorController.self) private var workspaceInspectorController: WorkspacePropertiesInspectorController?
    @State private var showsIconEditor = false
    @State private var showsPageSettings = false
    @State private var pendingDeletePath: String?
    @State private var noteActionIssue: String?
    @State private var saveErrorTrigger = 0
    @State private var saveRecoveredTrigger = 0

    // Attachment capture & insertion state
    @State private var showingPhotosPicker = false
    @State private var showingCamera = false
    @State private var showingVoiceRecorder = false
    @State private var showingFileImporter = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var pendingInsertToken = 0
    @State private var pendingInsertText: String?
    @State private var activeLightbox: LightboxContent?
    @State private var pendingLightboxDismissAction: (() -> Void)?
    @State private var quickLookItem: QuickLookPreviewItem?

    @Environment(\.workspaceRunPinnedCommand) private var runPinnedCommand
    @Environment(\.workspaceConsumeAutoFocus) private var consumeAutoFocus

    @Environment(\.openURL) private var openURL
    @Environment(\.pluginNavigation) private var pluginNavigation
    @Environment(\.activeWorkspaceLayoutID) private var activeWorkspaceLayoutID
    #if targetEnvironment(macCatalyst)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.workspaceOpenInNewWindow) private var openInNewWindow
    @Environment(\.workspaceOpenWebLink) private var openWebLink
    @Environment(\.workspaceOpenResolvedNote) private var openResolvedNote
    @Environment(\.workspaceWindowSceneID) private var windowSceneID
    #endif
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        path: String?,
        draft: NewNoteDraft? = nil,
        pendingSubNote: PendingSubNote? = nil,
        autoFocus: Bool,
        showsBackButton: Bool = true,
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        onNavigate: @escaping (WorkspaceDestination) -> Void,
        onNavigateBack: @escaping () -> Void,
        onJumpToHierarchy: @escaping (WorkspaceHierarchyTarget) -> Void,
        onOpenTagSearch: @escaping (String) -> Void,
        onDraftCommitted: ((String) -> Void)? = nil,
        onOpenTreeSheet: (() -> Void)? = nil,
        isActivePane: Bool = true,
        onRegisterFlush: ((UUID, @escaping () -> Void) -> Void)? = nil,
        onUnregisterFlush: ((UUID) -> Void)? = nil,
        shouldKeepPresenceOpen: ((String) -> Bool)? = nil,
        onRequestFocusPane: (() -> Void)? = nil,
        onOpenInSplit: ((String, Bool) -> Void)? = nil
    ) {
        self.initialPath = path
        self.draft = draft
        self.pendingSubNote = pendingSubNote
        #if DEBUG
        let effectiveAutoFocus = autoFocus || (ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_SCENARIO"] == "typing-perf-large" && path == store.resolvedStartPageStoragePath)
        #else
        let effectiveAutoFocus = autoFocus
        #endif
        self.autoFocus = effectiveAutoFocus
        self.showsBackButton = showsBackButton
        self.store = store
        self.sync = sync
        self.onNavigate = onNavigate
        self.onNavigateBack = onNavigateBack
        self.onJumpToHierarchy = onJumpToHierarchy
        self.onOpenTagSearch = onOpenTagSearch
        self.onDraftCommitted = onDraftCommitted
        self.onOpenTreeSheet = onOpenTreeSheet
        self.isActivePane = isActivePane
        self.onRegisterFlush = onRegisterFlush
        self.onUnregisterFlush = onUnregisterFlush
        self.shouldKeepPresenceOpen = shouldKeepPresenceOpen
        self.onRequestFocusPane = onRequestFocusPane
        self.onOpenInSplit = onOpenInSplit
        let isUnwrittenSubNote = pendingSubNote != nil
            && !(path.map { store.exists($0) || store.didFailSave($0) } ?? false)
        let resolvedInitialPath = isUnwrittenSubNote ? nil : path
        let initialDraftSource = pendingSubNote?.initialBody ?? draft?.initialMarkdown ?? ""
        _activePath = State(initialValue: resolvedInitialPath)
        _activeDraft = State(initialValue: draft)
        _draftSource = State(initialValue: initialDraftSource)
        _isEditing = State(initialValue: effectiveAutoFocus || path == nil || isUnwrittenSubNote)
    }

    private var usesInspectorSidebar: Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return horizontalSizeClass == .regular
        #endif
    }

    private var usesNativeWindowInspector: Bool {
        workspaceInspectorController != nil && usesInspectorSidebar
    }

    private var isPropertiesPresented: Bool {
        if usesNativeWindowInspector, let workspaceInspectorController {
            return workspaceInspectorController.isPresented
        }
        return localPropertiesOpen
    }

    private func setPropertiesPresented(_ presented: Bool) {
        if usesNativeWindowInspector, let workspaceInspectorController {
            workspaceInspectorController.setPresented(presented)
        } else {
            localPropertiesOpen = presented
        }
    }

    private func metadataBaseSource(for path: String) -> String {
        let existing = store.text(for: path)
        guard !store.exists(path),
              !store.didFailSave(path),
              existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return existing
        }
        let descendants = store.directoryCards(
            forDocumentPath: path,
            includeHidden: store.showHiddenPaths,
            sort: store.folderSort(forNotePath: path)
        )
        return descendants.isEmpty
            ? existing
            : NoteMarkdown.synthesizedDirectoryBody(forDocumentPath: path, descendants: descendants)
    }

    private func handlePropertyChange(_ change: WorkspacePropertyMutation) throws -> NotePropertiesView.ChangeReceipt {
        if let activePath {
            editorFlushHandle.flush?()
            if store.exists(activePath) {
                try store.updateNoteProperties(atStoragePath: activePath, mutations: [change])
            } else {
                let baseSource = metadataBaseSource(for: activePath)
                let updated = try store.applyingPropertyMutations(
                    [change],
                    to: baseSource,
                    targetDescription: activePath
                )
                try saveMetadata(updated, at: activePath)
            }
            return change.receipt(for: store.text(for: activePath))
        } else if draft != nil {
            draftSource = try store.applyingPropertyMutations(
                [change],
                to: draftSource,
                targetDescription: effectivePath
            )
            hasEditedSinceLastExplicitSave = true
            return change.receipt(for: draftSource)
        }
        throw NoteDocument.EditError.unavailable
    }

    private func handleIconSave(_ icon: String?) throws {
        _ = try handlePropertyChange(.setIcon(icon))
    }

    private var draftDirectory: String? {
        draft?.directory
    }

    private var canCapturePhotoWithCamera: Bool {
        #if !targetEnvironment(macCatalyst)
        UIImagePickerController.isSourceTypeAvailable(.camera)
        #else
        false
        #endif
    }

    private var deviceLabel: String {
        (ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.isMacCatalystApp) ? "Mac" : "iPhone"
    }

    private var effectivePath: String {
        if let activePath { return activePath }
        if let initialPath { return initialPath }
        if let explicit = draft?.explicitPath { return explicit }
        let dir = draftDirectory ?? ""
        return dir.isEmpty ? "__draft__.md" : "\(dir)/__draft__.md"
    }

    private var isDraft: Bool {
        activePath == nil
    }

    private var currentSource: String {
        guard let activePath else { return draftSource }
        return store.text(for: activePath)
    }

    private var isContact: Bool {
        guard activePath != nil else { return false }
        return NoteDocument(currentSource).isContact
    }

    private var currentDirectory: String {
        if let path = activePath ?? initialPath {
            return store.pathCatalog.companionDirectory(forStorage: path)
        }
        return draftDirectory ?? ""
    }

    private struct DocumentRouteKey: Equatable {
        let initialPath: String?
        let draftID: UUID?
        let pendingSubNoteParentPath: String?
        let pendingSubNoteTitle: String?
    }

    struct SavedDocumentPresence: Equatable {
        let activePath: String?
        let hasSavedDocument: Bool

        enum Transition: Equatable {
            case none
            case created(path: String)
            case deleted(path: String)
        }

        static func transition(from previous: Self, to current: Self) -> Transition {
            if !previous.hasSavedDocument, current.hasSavedDocument, let path = current.activePath {
                return .created(path: path)
            }
            if previous.hasSavedDocument,
               !current.hasSavedDocument,
               let previousPath = previous.activePath,
               let currentPath = current.activePath,
               previousPath.caseInsensitiveCompare(currentPath) == .orderedSame {
                return .deleted(path: currentPath)
            }
            return .none
        }
    }

    private var documentRouteKey: DocumentRouteKey {
        DocumentRouteKey(
            initialPath: initialPath,
            draftID: draft?.id,
            pendingSubNoteParentPath: pendingSubNote?.parentPath,
            pendingSubNoteTitle: pendingSubNote?.title
        )
    }

    private func documentScopeHeader(for summary: NoteSummary) -> (title: String, isFilenameFallback: Bool) {
        if let activePath {
            let scope = WorkspaceScope(rootPath: activePath)
            if scope.isHome {
                return (summary.isUntitled ? "Home" : summary.title, false)
            }
            if !summary.isUntitled {
                return (summary.title, false)
            }
            let fallback = store.linkMetadataEntry(forPath: scope.rootPath)?.title
                ?? WorkspacePath.displayName(for: scope.rootPath)
            return (fallback, false)
        }
        if let pendingSubNote {
            let fallback = pendingSubNote.title.isEmpty ? "New Note" : pendingSubNote.title
            return (summary.isUntitled ? fallback : summary.title, false)
        }
        let fallback = draft?.displayTitle ?? "New Note"
        return (summary.isUntitled ? fallback : summary.title, false)
    }

    private func navTitle(for summary: NoteSummary, isContact: Bool) -> String {
        guard let path = activePath ?? initialPath else { return draft?.displayTitle ?? "New Note" }
        if isContact {
            if !summary.isUntitled {
                return summary.title.count > 24 ? String(summary.title.prefix(23)) + "…" : summary.title
            }
            return WorkspacePath.displayName(for: path)
        }
        let stem = WorkspacePath.fileStem(for: path, in: store.pathCatalog)
        return stem.count > 24 ? String(stem.prefix(23)) + "…" : stem
    }

    private func scheduleBeginViewing(path: String) {
        pendingBeginViewingTask?.cancel()
        let token = viewVisibilityToken
        pendingBeginViewingTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            store.beginViewing(token: token, path: path)
        }
    }

    private func cancelPendingBeginViewing() {
        pendingBeginViewingTask?.cancel()
        pendingBeginViewingTask = nil
    }

    private func togglePropertiesInspector() {
        if usesInspectorSidebar {
            setPropertiesPresented(!isPropertiesPresented)
        } else {
            withAnimation {
                setPropertiesPresented(!isPropertiesPresented)
            }
        }
    }

    var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        let _ = IdleRenderReview.record("note")
        #endif
        let _ = store.revisionTick
        let assetTick = store.assetRevisionTick
        let document = NoteDocument(currentSource)
        let documentIsContact = document.isContact
        let pageIconImage = store.noteIconImage(forPath: effectivePath, frontmatterIcon: document.icon)
        let canShowPropertiesInspector = activePath != nil || draft != nil
        let compactPropertiesSheetBinding = Binding<Bool>(
            get: { !usesNativeWindowInspector && canShowPropertiesInspector && isPropertiesPresented },
            set: { newValue in
                if !usesNativeWindowInspector {
                    setPropertiesPresented(newValue)
                }
            }
        )
        let inspectorSyncKey = WorkspacePropertiesInspectorSyncKey(
            isActivePane: isActivePane,
            canShow: usesNativeWindowInspector && canShowPropertiesInspector,
            path: effectivePath,
            source: document.propertiesSource,
            icon: document.icon,
            isContact: documentIsContact
        )
        let publishInspectorTarget: () -> Void = {
            guard let workspaceInspectorController else { return }
            if inspectorSyncKey.isActivePane && inspectorSyncKey.canShow {
                workspaceInspectorController.update(
                    target: WorkspacePropertiesInspectorController.Target(
                        token: inspectorRegistrationToken,
                        path: effectivePath,
                        source: document.propertiesSource,
                        isContact: documentIsContact,
                        allowsArchiving: true,
                        pageIcon: document.icon,
                        pageIconImage: pageIconImage,
                        onSaveIcon: handleIconSave,
                        onChange: handlePropertyChange
                    )
                )
            } else {
                workspaceInspectorController.clear(token: inspectorRegistrationToken)
            }
        }
        Group {
            if let activePath, document.isView {
                ViewDetailView(
                    store: store,
                    sync: sync,
                    path: activePath,
                    onOpenPage: { targetPath in
                        onNavigate(.file(path: targetPath, autoFocus: false))
                    },
                    onOpenPageInEditMode: { targetPath in
                        onNavigate(.file(path: targetPath, autoFocus: true))
                    },
                    onOpenPageInSplit: onOpenInSplit,
                    onOpenSubNote: { draft in
                        onNavigate(.file(
                            path: store.proposedSubNotePath(for: draft),
                            autoFocus: true,
                            pendingSubNote: draft
                        ))
                    },
                    onJumpToHome: {
                        if let startPath = store.resolvedStartPageStoragePath {
                            onJumpToHierarchy(.note(path: startPath))
                        }
                    },
                    onOpenTagSearch: onOpenTagSearch,
                    onOpenTreeSheet: !showsBackButton ? onOpenTreeSheet : nil,
                    onNavigate: onNavigate,
                    usesInspectorSidebar: usesInspectorSidebar,
                    onToggleProperties: togglePropertiesInspector,
                    onRequestDelete: { targetPath in
                        pendingDeletePath = targetPath
                    }
                )
                .id(activePath)
            } else {
                regularDocumentBody(document: document, assetTick: assetTick)
            }
        }
        .sheet(isPresented: compactPropertiesSheetBinding) {
            let logicalPath = store.pathCatalog.logicalPath(forStorage: effectivePath)
            InspectorTabHostView(
                store: store,
                logicalPath: logicalPath,
                storagePath: effectivePath,
                source: document.propertiesSource,
                isContact: documentIsContact,
                allowsArchiving: true,
                pageIcon: document.icon,
                pageIconImage: pageIconImage,
                isSheetPresentation: true,
                selectedTabID: Binding(
                    get: { workspaceInspectorController?.selectedTabID ?? compactInspectorTabID },
                    set: { next in
                        compactInspectorTabID = next
                        workspaceInspectorController?.selectedTabID = next
                    }
                ),
                onSaveIcon: handleIconSave,
                onChange: handlePropertyChange,
                onDismiss: {
                    setPropertiesPresented(false)
                }
            )
        }
        .onAppear {
            documentIsVisible = true
            if moveObserverID == nil {
                moveObserverID = store.addChangeObserver { event in
                    guard case .pathsMoved(let mapping, _) = event, let oldPath = activePath,
                          let newPath = mapping[oldPath], newPath != oldPath else { return }
                    blockInsertion = nil
                    movedDocumentFrom = oldPath
                    activePath = newPath
                }
            }
            publishInspectorTarget()
        }
        .onChange(of: inspectorSyncKey) { _, _ in
            publishInspectorTarget()
        }
        .onDisappear {
            documentIsVisible = false
            blockInsertion = nil
            if let moveObserverID {
                store.removeChangeObserver(moveObserverID)
                self.moveObserverID = nil
            }
            workspaceInspectorController?.clear(token: inspectorRegistrationToken)
        }
        .onReceive(NotificationCenter.default.publisher(for: .spitiToggleProperties)) { notification in
            #if targetEnvironment(macCatalyst)
            if let targetSceneID = notification.object as? String,
               let windowSceneID,
               targetSceneID != windowSceneID {
                return
            }
            #endif
            guard isActivePane, canShowPropertiesInspector else { return }
            setPropertiesPresented(!isPropertiesPresented)
        }
        .confirmationDialog(
            "Delete this note?",
            isPresented: Binding(
                get: { pendingDeletePath != nil },
                set: { if !$0 { pendingDeletePath = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Note", role: .destructive) {
                guard let targetPath = pendingDeletePath else { return }
                pendingDeletePath = nil
                let target = PathActionPolicy.target(for: targetPath, in: store)
                guard PathActionPolicy.authorize(.delete, for: target, in: store) else { return }
                performNoteAction { try store.softDelete(targetPath) }
                if targetPath == activePath {
                    onNavigateBack()
                }
            }
        } message: {
            Text("Linked notes will stay in the workspace.")
        }
        .alert("Couldn’t change note", isPresented: Binding(
            get: { noteActionIssue != nil },
            set: { if !$0 { noteActionIssue = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(noteActionIssue ?? "")
        }
        .onChange(of: documentRouteKey) { _, _ in
            handleDocumentRouteChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: .spitiSaveActiveNote)) { notification in
            if let senderStore = notification.object as? WorkspaceStore, senderStore !== store {
                return
            }
            #if targetEnvironment(macCatalyst)
            guard isActivePane else { return }
            #endif
            let requestedPath = notification.userInfo?["path"] as? String
            if let requestedPath {
                guard activePath == requestedPath else { return }
            } else if !isDraft {
                return
            }
            flushAndCommitDraftIfNeeded()
            if let activePath {
                markExplicitSave(for: activePath, force: true)
            }
        }
        .preference(key: CanInsertDocumentBlock.self, value: canInsertDocumentBlock)
        .onReceive(blockRequests?.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { request in
            guard !request.accepted else { return }
            request.accepted = beginBlockInsertion(request.kind)
        }
        .sheet(item: $blockInsertion) { request in
            switch request.kind {
            case .inlineView:
                InlineViewBlockEditorSheet(
                    store: store, parentPath: request.hostPath, initialRawCode: nil, mode: .insert
                ) { _, code in
                    commitBlockInsertion(
                        request,
                        markdown: SegmentedDocumentCodec.formatFencedBlock(language: ViewDocument.fenceLanguage, rawCode: code),
                        undoName: "Insert Inline View"
                    )
                }
            case .kanbanColumn:
                KanbanColumnPickerSheet(
                    store: store, initialBoardPath: nil, initialColumnID: nil, mode: .insert
                ) { spec in
                    if !commitBlockInsertion(
                        request,
                        markdown: KanbanColumnBlockParser.formatFencedBlock(spec),
                        undoName: "Insert Kanban Column"
                    ) {
                        blockInsertion = nil
                        noteActionIssue = "The note changed. Move the cursor and try inserting again."
                    }
                }
            }
        }
    }

    private func flushAndCommitDraftIfNeeded(notifyRoute: Bool = true) {
        editorFlushHandle.flush?()
        pendingDraftSaveTask?.cancel()
        pendingDraftSaveTask = nil
        if isDraft {
            commitDraftIfReady(force: true, notifyRoute: notifyRoute)
        }
    }

    private func finalizeLeavingDocument(path oldPath: String, isCompactDraftHandoff: Bool) {
        let keptOpenElsewhere = shouldKeepPresenceOpen?(oldPath) == true
        let prunedEmptyDraft = (!isCompactDraftHandoff && !keptOpenElsewhere)
            ? store.finalizeSessionDraftIfNeeded(at: oldPath)
            : false
        if !prunedEmptyDraft {
            markExplicitSave(for: oldPath, force: false)
        }
        if !keptOpenElsewhere {
            sync.hideNote(oldPath)
        }
    }

    private func markExplicitSave(for path: String, force: Bool) {
        guard force || hasEditedSinceLastExplicitSave else { return }
        flushAndCommitDraftIfNeeded()
        store.markNoteSaved(path)
        hasEditedSinceLastExplicitSave = false
    }

    private func handleDocumentRouteChange() {
        // If we just committed a draft to `initialPath`, `activePath` already matches it.
        if let targetPath = initialPath, activePath == targetPath {
            activeDraft = draft
            return
        }
        blockInsertion = nil
        movedDocumentFrom = nil
        flushAndCommitDraftIfNeeded(notifyRoute: false)
        if let oldPath = activePath {
            finalizeLeavingDocument(path: oldPath, isCompactDraftHandoff: false)
        }
        localPropertiesOpen = false
        showsIconEditor = false
        showsPageSettings = false
        pendingDeletePath = nil

        let isUnwrittenSubNote = pendingSubNote != nil
            && !(initialPath.map { store.exists($0) || store.didFailSave($0) } ?? false)
        let nextActivePath = isUnwrittenSubNote ? nil : initialPath
        let nextDraftSource = pendingSubNote?.initialBody ?? draft?.initialMarkdown ?? ""
        let nextDocument: NoteDocument? = {
            if let nextActivePath {
                return NoteDocument(store.text(for: nextActivePath))
            }
            if let draft {
                return NoteDocument(draft.initialMarkdown)
            }
            return nil
        }()
        let nextIsView = nextDocument?.isView ?? false
        let nextIsEditing = !nextIsView && (autoFocus || initialPath == nil || isUnwrittenSubNote)

        activePath = nextActivePath
        activeDraft = draft
        draftSource = nextDraftSource
        isEditing = nextIsEditing
        hasEditedSinceLastExplicitSave = false
        if let nextActivePath, isActivePane, !nextIsView {
            sync.showNote(nextActivePath, editing: false)
        }
        if autoFocus && !nextIsView {
            if let nextActivePath {
                focusEditorTrigger += 1
                consumeAutoFocus?(nextActivePath)
            } else {
                focusTitleTrigger += 1
            }
        }
        if !nextIsView {
            onRegisterFlush?(flushRegistrationToken) {
                flushAndCommitDraftIfNeeded()
            }
        }
    }

    @ViewBuilder
    private func regularDocumentBody(document: NoteDocument, assetTick: Int) -> some View {
        let pagePinnedCommands: [ResolvedPinnedCommand] = {
            guard let activePath, !isDraft else { return [] }
            return store.resolvedPinnedCommands(forNotePath: activePath)
        }()
        let documentIsContact = activePath != nil && document.isContact
        let summary = NoteSummary(text: document.body, pending: false, blocked: false, showsApproval: false)
        let titleText = navTitle(for: summary, isContact: documentIsContact)
        let saveFailed = activePath.map { store.didFailSave($0) } ?? false
        let hasSavedDocument = activePath.map { store.exists($0) } ?? false
        let unlinkedForMissingFile: [WorkspaceEntrySummary] = {
            guard let activePath,
                  !hasSavedDocument,
                  !saveFailed,
                  !documentIsContact else {
                return []
            }
            return store.directoryCards(
                forDocumentPath: activePath,
                includeHidden: store.showHiddenPaths,
                sort: store.folderSort(forNotePath: activePath)
            )
        }()
        let editorBody: String = {
            if let activePath, !unlinkedForMissingFile.isEmpty {
                return NoteMarkdown.synthesizedDirectoryBody(
                    forDocumentPath: activePath,
                    descendants: unlinkedForMissingFile
                )
            }
            return document.body
        }()
        let showsContactRenderer = documentIsContact && !isEditing && !isDraft
        let usesNativeLargeTitle = false
        let scopeHeader = documentScopeHeader(for: summary)
        let pageIconImage = store.noteIconImage(forPath: effectivePath, frontmatterIcon: document.icon)
        let resolvedAppearance = store.resolvedAppearance(forNotePath: activePath ?? effectivePath).effective

        let resolvedPluginOverflowActions: [PluginPathOverflowAction] = {
            guard isActivePane, let path = activePath else { return [] }
            let logicalPath = store.pathCatalog.logicalPath(forStorage: path)
            return store.pluginHost.pathOverflowActions(
                for: PluginResourceKind.note,
                logicalPath: logicalPath
            )
        }()
        let toolbarState: DocumentToolbarState = {
            guard isActivePane else {
                return DocumentToolbarState.inactive
            }
            let hierarchy: WorkspaceNavigationHierarchy? = showsBackButton
                ? WorkspaceSidebarTree.navigationHierarchy(
                    forPath: activePath,
                    draftDirectory: draftDirectory,
                    isContact: documentIsContact,
                    contacts: store.linkMetadataContacts,
                    pathCatalog: store.pathCatalog,
                    entriesForFallback: store.linkMetadata.entries,
                    sidebarTree: store.sidebarTree
                )
                : nil
            let collaborators: [DocumentToolbarCollaborator] = isDraft ? [] : sync.collaborators.map { peer in
                let label: String
                let isExternal: Bool
                switch peer.presentity {
                case .member:
                    isExternal = false
                    label = peer.editing ? "\(peer.name), editing" : peer.name
                case .external(let system, _, let name):
                    isExternal = true
                    switch peer.activity {
                    case .working(let status):
                        if let status, !status.isEmpty {
                            label = "@\(name) (\(system)) — \(status)"
                        } else {
                            label = "@\(name) (\(system)), working"
                        }
                    case .editing:
                        label = "@\(name) (\(system)), editing"
                    case .viewing:
                        label = "@\(name) (\(system))"
                    }
                }
                let avatarByteCount = isExternal
                    ? 0
                    : (store.roster?.avatarData(forPeerEndpoint: peer.endpoint, fallbackName: peer.name)?.count ?? 0)
                return DocumentToolbarCollaborator(
                    endpoint: peer.endpoint,
                    name: peer.name,
                    colorKey: peer.externalActorID ?? peer.name,
                    label: label,
                    isExternal: isExternal,
                    avatarByteCount: avatarByteCount
                )
            }
            let overflowTarget: PathShellTarget?
            let overflowCapabilities: PathCapabilities
            let isPinned: Bool
            let isDirectlyArchived: Bool
            let archivedAncestorPath: String?
            let showsContactEdit: Bool
            if let path = activePath {
                let shellTarget: PathShellTarget = .note(path: path, hasSavedDocument: hasSavedDocument)
                overflowTarget = shellTarget
                overflowCapabilities = PathActionPolicy.capabilities(for: shellTarget, in: store)
                isPinned = store.isPinned(path: path, in: activeWorkspaceLayoutID)
                isDirectlyArchived = store.isDirectlyArchived(path: path)
                archivedAncestorPath = store.archivedAncestorPath(for: path)
                showsContactEdit = documentIsContact && !isDraft && !isEditing
            } else if draft != nil {
                overflowTarget = .draft
                overflowCapabilities = PathActionPolicy.capabilities(for: .draft, in: store)
                isPinned = false
                isDirectlyArchived = false
                archivedAncestorPath = nil
                showsContactEdit = false
            } else {
                overflowTarget = nil
                overflowCapabilities = .none
                isPinned = false
                isDirectlyArchived = false
                archivedAncestorPath = nil
                showsContactEdit = false
            }
            return DocumentToolbarState(
                isActivePane: true,
                showsBackHierarchyButton: showsBackButton,
                showsTreeSheetButton: !showsBackButton && onOpenTreeSheet != nil,
                showsBackButton: showsBackButton,
                hierarchy: hierarchy,
                pagePinnedCommands: runPinnedCommand != nil ? pagePinnedCommands : [],
                collaborators: collaborators,
                colorScheme: colorScheme,
                showsDoneButton: !isDraft && (isEditorFocused || (documentIsContact && isEditing)),
                overflowTarget: overflowTarget,
                overflowCapabilities: overflowCapabilities,
                isPinned: isPinned,
                isDirectlyArchived: isDirectlyArchived,
                archivedAncestorPath: archivedAncestorPath,
                usesInspectorSidebar: usesInspectorSidebar,
                showsContactEdit: showsContactEdit,
                pluginOverflowActions: resolvedPluginOverflowActions.map {
                    DocumentPluginOverflowActionDescriptor(
                        id: $0.id,
                        title: $0.title,
                        systemImage: $0.systemImage,
                        isSelected: $0.isSelected
                    )
                }
            )
        }()
        let _ = {
            toolbarActions.onBack = {
                flushAndCommitDraftIfNeeded(notifyRoute: false)
                onNavigateBack()
            }
            toolbarActions.onSelectHierarchy = { target in
                flushAndCommitDraftIfNeeded(notifyRoute: false)
                onJumpToHierarchy(target)
            }
            toolbarActions.onOpenTreeSheet = onOpenTreeSheet
            toolbarActions.onRunPinnedCommand = runPinnedCommand.map { handler in { resolved in handler(resolved, activePath) } }
            toolbarActions.labelForPinnedCommand = { store.commandCatalog.displayTitle(for: $0.pin) }
            toolbarActions.iconForPinnedCommand = { store.commandCatalog.displayIcon(for: $0.pin) }
            toolbarActions.avatarForCollaborator = { endpoint, name in
                let data = store.roster?.avatarData(forPeerEndpoint: endpoint, fallbackName: name)
                return WorkspaceMedia.avatarImage(for: data)
            }
            toolbarActions.onDone = {
                editorFlushHandle.flush?()
                if let activePath {
                    markExplicitSave(for: activePath, force: true)
                }
                editorFlushHandle.dismissEditing?()
                isEditing = false
            }
            toolbarActions.onToggleProperties = togglePropertiesInspector
            toolbarActions.onTogglePinned = { capturedPath, nextPinned in
                let capturedTarget = PathActionPolicy.target(for: capturedPath, in: store)
                guard PathActionPolicy.authorize(.pin, for: capturedTarget, in: store) else { return }
                performNoteAction {
                    try store.setPinned(nextPinned, path: capturedPath, in: activeWorkspaceLayoutID)
                }
            }
            toolbarActions.onSetArchived = { capturedPath, archived in
                let capturedTarget = PathActionPolicy.target(for: capturedPath, in: store)
                guard PathActionPolicy.authorize(.archive, for: capturedTarget, in: store) else { return }
                performNoteAction {
                    try store.setArchived(archived, path: capturedPath)
                }
            }
            toolbarActions.onOpenArchivedParent = { ancestor in
                onNavigate(.file(path: ancestor, autoFocus: false))
            }
            toolbarActions.onOpenSettings = {
                showsPageSettings = true
            }
            toolbarActions.onRequestDelete = { capturedPath in
                pendingDeletePath = capturedPath
            }
            toolbarActions.onStartContactEdit = {
                isEditing = true
                focusEditorTrigger += 1
            }
            toolbarActions.pluginOverflowPerformByID = Dictionary(
                uniqueKeysWithValues: resolvedPluginOverflowActions.map { ($0.id, $0.perform) }
            )
        }()

        Group {
            if showsContactRenderer {
                ContactDetailView(
                    store: store,
                    path: effectivePath,
                    document: document,
                    titleProperties: store.documentTitleProperties(for: effectivePath, document: document),
                    appearance: resolvedAppearance,
                    pageIconImage: pageIconImage,
                    liveMarkers: effectivePath == sync.openPath ? sync.liveMarkers : [],
                    liveHighlights: effectivePath == sync.openPath ? sync.liveHighlights : [],
                    onOpenLinkedTarget: { handleOpenLinkedTarget($0, disposition: nil) },
                    onOpenTag: onOpenTagSearch,
                    onRequestEdit: {
                        isEditing = true
                        focusEditorTrigger += 1
                    }
                )
            } else {
                segmentedEditor(
                    body: editorBody, document: document,
                    hasSavedDocument: hasSavedDocument, hasSyntheticBody: !unlinkedForMissingFile.isEmpty,
                    showsDocumentTitle: !usesNativeLargeTitle
                )
                .ignoresSafeArea(.container, edges: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if saveFailed {
                    saveFailureBanner
                } else if store.folderUnavailable || sync.status == .approvalRequired {
                    Label(store.folderUnavailable
                          ? "Notes folder unavailable. Reconnect it or choose a folder in Settings."
                          : "Sharing paused. Leave this group in Settings to join again.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color(.systemBackground))
                        .overlay(alignment: .bottom) { Divider() }
                        .accessibilityIdentifier("sync-status")
                }
                if let path = activePath, store.isArchived(path: path) {
                    let isDirect = store.isDirectlyArchived(path: path)
                    let ancestorPath = store.archivedAncestorPath(for: path)
                    let ancestorTitle = ancestorPath.map {
                        store.linkMetadataEntry(forPath: $0)?.title ?? WorkspacePath.displayName(for: $0)
                    }
                    ArchivedNoteStatusBar(
                        isDirectlyArchived: isDirect,
                        ancestorTitle: ancestorTitle,
                        canUnarchive: true,
                        onUnarchive: {
                            performNoteAction {
                                try store.setArchived(false, path: path)
                            }
                        },
                        onOpenAncestor: ancestorPath.map { target in
                            { onNavigate(.file(path: target, autoFocus: false)) }
                        }
                    )
                }
            }
        }
        .navigationTitle(usesNativeLargeTitle
            ? WorkspaceArchiveDisplay.titled(
                scopeHeader.title,
                isArchived: activePath.map { store.isArchived(path: $0) } ?? false
            )
            : "")
        .navigationBarTitleDisplayMode(usesNativeLargeTitle ? .large : .inline)
        .navigationBarBackButtonHidden(showsBackButton)
        #if !targetEnvironment(macCatalyst)
        .background {
            if showsBackButton {
                WorkspaceInteractiveBack()
            }
        }
        #endif
        .modifier(DocumentToolbarModifier(state: toolbarState, actions: toolbarActions))
        .compactPageHeader(
            title: scopeHeader.title,
            icon: document.icon,
            iconImage: pageIconImage,
            focusPath: activePath,
            isActivePane: isActivePane,
            store: store,
            onWillOpen: { flushAndCommitDraftIfNeeded(notifyRoute: false) },
            onNavigate: onNavigate
        )
        .sheet(isPresented: $showsIconEditor) {
            NoteIconEditor(icon: document.icon, onSave: handleIconSave)
        }
        .sheet(isPresented: $showsPageSettings) {
            if let activePath {
                pageSettings(for: activePath, title: titleText)
            }
        }
        .photosPicker(isPresented: $showingPhotosPicker, selection: $selectedPhotoItem, matching: .images)
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            selectedPhotoItem = nil
            loadSelectedPhoto(item)
        }
        .sheet(isPresented: $showingVoiceRecorder) {
            VoiceNoteRecorderSheet { url, filename in
                attachFile(from: url, originalFilename: filename, cleanupAfter: true)
            }
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                var rejectedAny = false
                for url in urls {
                    if WorkspaceMedia.isRejectedAttachmentFileURL(url) {
                        rejectedAny = true
                        continue
                    }
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer {
                        if accessed { url.stopAccessingSecurityScopedResource() }
                    }
                    attachFile(from: url, originalFilename: url.lastPathComponent, cleanupAfter: false)
                }
                if rejectedAny {
                    noteActionIssue = "Markdown files and folders cannot be attached to a note."
                }
            case .failure(let error):
                noteActionIssue = error.localizedDescription
            }
        }
        #if !targetEnvironment(macCatalyst)
        .fullScreenCover(isPresented: $showingCamera) {
            CameraPhotoPicker { image in
                attachImage(image)
            }
            .ignoresSafeArea()
        }
        #endif
        #if !targetEnvironment(macCatalyst)
        .fullScreenCover(
            item: $activeLightbox,
            onDismiss: {
                let action = pendingLightboxDismissAction
                pendingLightboxDismissAction = nil
                action?()
            }
        ) { content in
            LightboxContentView(
                content: content,
                onDismissWithAction: { action in
                    pendingLightboxDismissAction = action
                    activeLightbox = nil
                }
            )
        }
        #endif
        .sheet(item: $quickLookItem) { item in
            QuickLookPreview(url: item.url)
                .ignoresSafeArea()
        }
        .onReceive(NotificationCenter.default.publisher(for: .spitiFlushBeforeRestart)) { _ in
            flushAndCommitDraftIfNeeded()
        }
        .onAppear {
            onRegisterFlush?(flushRegistrationToken) { flushAndCommitDraftIfNeeded() }
            if let activePath {
                if isActivePane { scheduleBeginViewing(path: activePath); sync.showNote(activePath, editing: isEditorFocused) }
                if autoFocus, let consumeAutoFocus {
                    let pathToConsume = activePath
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { consumeAutoFocus(pathToConsume) }
                }
            }
        }
        .onChange(of: isActivePane) { _, active in
            if active {
                if let activePath { scheduleBeginViewing(path: activePath); sync.showNote(activePath, editing: isEditorFocused) }
            } else {
                cancelPendingBeginViewing(); store.endViewing(token: viewVisibilityToken); flushAndCommitDraftIfNeeded()
                if let activePath {
                    markExplicitSave(for: activePath, force: false)
                    if shouldKeepPresenceOpen?(activePath) != true { sync.hideNote(activePath) }
                }
            }
        }
        .onChange(of: activePath) { oldPath, newPath in
            if oldPath != nil && newPath != nil && oldPath != newPath && !autoFocus {
                isEditing = false
            }
            if let newPath, isActivePane {
                scheduleBeginViewing(path: newPath)
            } else {
                cancelPendingBeginViewing()
                store.endViewing(token: viewVisibilityToken)
            }
        }
        .onChange(of: autoFocus) { _, shouldFocus in
            if shouldFocus {
                isEditing = true
                focusEditorTrigger += 1
            }
        }
        .onDisappear {
            onUnregisterFlush?(flushRegistrationToken)
            cancelPendingBeginViewing()
            store.endViewing(token: viewVisibilityToken)
            isEditing = false
            let wasDraftBeforeDisappear = isDraft
            flushAndCommitDraftIfNeeded(notifyRoute: false)
            if let activePath {
                let isCompactDraftHandoff = !wasDraftBeforeDisappear && initialPath == nil && onDraftCommitted != nil
                finalizeLeavingDocument(path: activePath, isCompactDraftHandoff: isCompactDraftHandoff)
            }
        }
        .onChange(of: saveFailed) { oldValue, newValue in
            if newValue && !oldValue { saveErrorTrigger += 1 }
            else if !newValue && oldValue { saveRecoveredTrigger += 1 }
        }
        .onChange(of: SavedDocumentPresence(activePath: activePath, hasSavedDocument: hasSavedDocument)) { previous, current in
            switch SavedDocumentPresence.transition(from: previous, to: current) {
            case .created(let path):
                if pendingSubNote != nil {
                    sync.showNote(path, editing: isEditorFocused)
                }
            case .deleted(let path):
                sync.hideNote(path)
                onNavigateBack()
            case .none:
                break
            }
        }
        .sensoryFeedback(.error, trigger: saveErrorTrigger)
        .sensoryFeedback(.success, trigger: saveRecoveredTrigger)
    }

    private func loadSelectedPhoto(_ item: PhotosPickerItem) {
        Task { @MainActor in
            if let data = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                attachImage(image)
            }
        }
    }

    private func segmentedEditor(
        body editorBody: String,
        document: NoteDocument,
        hasSavedDocument: Bool,
        hasSyntheticBody: Bool,
        showsDocumentTitle: Bool = true
    ) -> some View {
        let isArchivedNote = activePath.map { store.isArchived(path: $0) } ?? false
        let supportsProperties = activePath != nil || draft != nil
        let showsInlineProperties = supportsProperties && document.isContact
        return SegmentedNoteEditor(
            store: store,
            sync: sync,
            path: effectivePath,
            movedFromPath: movedDocumentFrom,
            bodyText: editorBody,
            bodySourceOffsetUTF16: document.bodyOffset,
            allowsEditing: true,
            autoFocus: autoFocus,
            focusTitleTrigger: focusTitleTrigger,
            focusEditorTrigger: focusEditorTrigger,
            liveMarkers: effectivePath == sync.openPath && !isDraft ? sync.liveMarkers : [],
            liveHighlights: effectivePath == sync.openPath && !isDraft ? sync.liveHighlights : [],
            pendingInsertToken: pendingInsertToken,
            pendingInsertText: pendingInsertText,
            flushHandle: editorFlushHandle,
            showsProperties: showsInlineProperties,
            canShowProperties: supportsProperties && document.isContact,
            propertiesSource: document.propertiesSource,
            workspacePropertyKeys: showsInlineProperties ? store.linkMetadataAllPropertyKeys : [],
            autoHiddenPropertyKeys: store.autoHidePropertyKeys,
            appearance: store.resolvedAppearance(forNotePath: activePath ?? effectivePath).effective,
            roster: store.roster,
            isContact: document.isContact,
            pageIcon: document.icon,
            pageIconImage: store.noteIconImage(forPath: effectivePath, frontmatterIcon: document.icon),
            titleProperties: store.documentTitleProperties(for: effectivePath, document: document),
            showsDocumentTitle: showsDocumentTitle,
            isArchived: isArchivedNote,
            isDraft: isDraft,
            onTapIcon: {
                showsIconEditor = true
            },
            onShowProperties: {
                withAnimation {
                    setPropertiesPresented(true)
                }
            },
            onHideProperties: {},
            onPropertyChange: { _ = try handlePropertyChange($0) },
            imageProvider: { store.image(for: $0, relativeTo: effectivePath) },
            onEdit: { original, body, snapshot in
                let baseSource: String
                if hasSavedDocument || (activePath != nil && store.exists(effectivePath)) {
                    guard store.exists(effectivePath), let snapshot,
                          let source = store.editorSource(for: effectivePath, snapshot: snapshot, displaying: original) else {
                        noteActionIssue = "This note changed during editing. Please try that edit again."
                        return false
                    }
                    baseSource = source
                } else {
                    baseSource = currentSource
                }
                let base = NoteDocument(baseSource)
                guard base.body.utf16.elementsEqual(original.utf16) ||
                    (!hasSavedDocument && hasSyntheticBody && editorBody.utf16.elementsEqual(original.utf16)) else {
                    noteActionIssue = "This note changed during editing. Please try that edit again."
                    return false
                }
                handleBodyEdit(body, base: base, snapshot: snapshot)
                return true
            },
            onOpenLinkedTarget: { handleOpenLinkedTarget($0, disposition: $1) },
            onOpenWorkspacePage: { targetPath in
                onNavigate(.file(path: targetPath, autoFocus: false))
            },
            onOpenCreatedPage: { target in
                guard let resolved = store.pathCatalog.resolveNoteLink(target, from: effectivePath) else { return }
                onNavigate(.file(path: resolved, autoFocus: true))
            },
            onOpenPendingSubNote: handleCreateOrOpenSubNote,
            onOpenSubNote: { draft in
                onNavigate(.file(
                    path: store.proposedSubNotePath(for: draft),
                    autoFocus: true,
                    pendingSubNote: draft
                ))
            },
            onOpenTag: onOpenTagSearch,
            onArchiveLink: { targetPath in
                performNoteAction {
                    try store.setArchived(true, path: targetPath)
                }
            },
            folderSort: store.folderSort(forNotePath: effectivePath),
            collapseWindow: store.folderCollapseWindow(forNotePath: effectivePath),
            onChangeFolderSort: { newSort in
                performNoteAction {
                    let noteTitle = store.linkMetadataEntry(forPath: effectivePath)?.title
                        ?? WorkspacePath.displayName(for: effectivePath)
                    let target = LayeredSettingsResolver.target(
                        forNotePath: effectivePath,
                        title: noteTitle,
                        in: store.pathCatalog
                    )
                    let canEditShared = sync.isLinked ? sync.canRenameGroup : (store.folder != nil)
                    if canEditShared {
                        try sync.setSharedPathFolderSort(newSort, for: target)
                    } else {
                        try store.setPersonalPathFolderSort(newSort, forScopePath: target.scopePath)
                    }
                }
            },
            onChangeCollapseWindow: { newWindow in
                performNoteAction {
                    let noteTitle = store.linkMetadataEntry(forPath: effectivePath)?.title
                        ?? WorkspacePath.displayName(for: effectivePath)
                    let target = LayeredSettingsResolver.target(
                        forNotePath: effectivePath,
                        title: noteTitle,
                        in: store.pathCatalog
                    )
                    let canEditShared = sync.isLinked ? sync.canRenameGroup : (store.folder != nil)
                    if canEditShared {
                        try sync.setSharedPathFolderCollapseWindow(newWindow, for: target)
                    } else {
                        try store.setPersonalPathFolderCollapseWindow(newWindow, forScopePath: target.scopePath)
                    }
                }
            },
            onOpenLightbox: { content in
                #if targetEnvironment(macCatalyst)
                MacLightboxPresenter.shared.present(content)
                MacSceneActivator.activateOrOpen(sceneID: "lightbox", openWindow: openWindow)
                #else
                activeLightbox = content
                #endif
            },
            onTapAttachmentFile: { url in
                quickLookItem = QuickLookPreviewItem(url: url)
            },
            onAttach: { action in
                _ = ensureNotePathForAttachment()
                switch action {
                case .photoLibrary:
                    showingPhotosPicker = true
                case .takePhoto:
                    if canCapturePhotoWithCamera {
                        showingCamera = true
                    } else {
                        showingPhotosPicker = true
                    }
                case .recordVoiceNote:
                    showingVoiceRecorder = true
                case .chooseFile:
                    showingFileImporter = true
                }
            },
            canTakePhoto: canCapturePhotoWithCamera,
            ensureNotePathForAttachment: {
                ensureNotePathForAttachment()
            },
            onAttachmentRejected: {
                noteActionIssue = "Markdown files and folders cannot be attached to a note."
            },
            onDismissKeyboard: {
                if isEditing {
                    isEditing = false
                }
            },
            onFocusChange: { focused in
                isEditorFocused = focused
                if focused {
                    onRequestFocusPane?()
                }
                if !focused && isDraft {
                    flushAndCommitDraftIfNeeded()
                }
                if let activePath, isActivePane {
                    sync.showNote(activePath, editing: focused)
                }
            },
            onSelectionChange: { selection in
                if let activePath {
                    sync.updateLocalSelection(selection, for: activePath)
                }
            }
        )
    }

    private func pageSettings(for path: String, title: String) -> some View {
        let target = LayeredSettingsResolver.target(forNotePath: path, title: title, in: store.pathCatalog)
        let shellTarget = PathActionPolicy.target(for: path, in: store)
        let capabilities = PathActionPolicy.capabilities(for: shellTarget, in: store)
        return PathSettingsSheet(
            store: store,
            sync: sync,
            target: target,
            notePath: path,
            noteTitle: title,
            capabilities: capabilities,
            contributedSections: PathSettingsSectionItem.noteSections(store: store, sync: sync, target: target),
            onRestoredVersion: {
                showsPageSettings = false
            },
            onOpenPath: { ancestor in
                showsPageSettings = false
                onNavigate(.file(path: ancestor, autoFocus: false))
            }
        )
    }

    private func saveMetadata(_ source: String, at path: String) throws {
        store.edit(path, text: source)
        if store.didFailSave(path) { throw WorkspaceError.Save }
        hasEditedSinceLastExplicitSave = true
    }

    private func performNoteAction(_ action: () throws -> Void) {
        do { try action() }
        catch { noteActionIssue = error.localizedDescription }
    }

    private func ensureNotePathForAttachment() -> String {
        if let pendingSubNote, isDraft {
            let target = store.proposedSubNotePath(for: pendingSubNote)
            activePath = target
            isEditing = true
            store.promotePendingSubNote(
                parentPath: pendingSubNote.parentPath,
                block: pendingSubNote.block,
                targetPath: target,
                initialText: draftSource.isEmpty ? pendingSubNote.initialBody : draftSource
            )
            editorFlushHandle.promoteDraftPath?(target)
            hasEditedSinceLastExplicitSave = true
            return target
        }
        if isDraft && pendingSubNote == nil {
            flushAndCommitDraftIfNeeded()
            if activePath == nil {
                if let currentDraft = activeDraft ?? draft,
                   let created = try? store.commitNewNoteDraft(currentDraft, markdown: draftSource) {
                    activePath = created
                    activeDraft = nil
                    isEditing = true
                    editorFlushHandle.promoteDraftPath?(created)
                    sync.showNote(created, editing: isEditorFocused)
                    onDraftCommitted?(created)
                } else {
                    let created = store.createNote(inDirectory: currentDirectory, title: "Attachment", body: NoteDocument(draftSource).body)
                    activePath = created
                    editorFlushHandle.promoteDraftPath?(created)
                }
            }
        }
        return effectivePath
    }

    private func attachImage(_ image: UIImage) {
        let targetPath = ensureNotePathForAttachment()
        guard let imported = store.importPhoto(image, forNotePath: targetPath) else { return }
        pendingInsertText = imported.markdown
        pendingInsertToken += 1
    }

    private func attachFile(from url: URL, originalFilename: String, cleanupAfter: Bool) {
        defer {
            if cleanupAfter {
                try? FileManager.default.removeItem(at: url)
            }
        }
        let targetPath = ensureNotePathForAttachment()
        guard let imported = store.importAttachment(
            fromFileURL: url,
            originalFilename: originalFilename,
            forNotePath: targetPath
        ) else { return }
        pendingInsertText = imported.markdown
        pendingInsertToken += 1
    }

    private func handleBodyEdit(_ newBody: String, base: NoteDocument, snapshot: PeerNoteEditSnapshot?) {
        if let pendingSubNote, isDraft {
            draftSource = newBody
            let content = newBody.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefilledTitle = pendingSubNote.initialBody.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty, content != prefilledTitle else { return }
            let target = store.proposedSubNotePath(for: pendingSubNote)
            activePath = target
            isEditing = true
            store.promotePendingSubNote(
                parentPath: pendingSubNote.parentPath,
                block: pendingSubNote.block,
                targetPath: target,
                initialText: newBody
            )
            editorFlushHandle.promoteDraftPath?(target)
            hasEditedSinceLastExplicitSave = true
            return
        }
        if let activePath {
            let promoted = base.promotingLeadingInlineProperty(
                in: newBody,
                previousBody: base.body,
                isContact: base.isContact,
                roster: store.roster,
                registry: store.propertyRegistry
            )
            let updated = promoted?.source ?? base.replacingBody(with: newBody)
            sync.recordLocalBodyEdit(from: base.body, to: NoteDocument(updated).body, for: activePath)
            if let snapshot {
                store.applyEditorEdit(activePath, from: snapshot, markdown: updated)
            } else {
                store.edit(activePath, text: updated)
            }
            hasEditedSinceLastExplicitSave = true
            return
        }
        // Deferred draft mode: preserve any template/quick-action frontmatter and only create the file
        // once the user has written content beyond an in-progress title line (or modified metadata).
        let updatedSource = NoteDocument(draftSource).replacingBody(with: newBody)
        draftSource = updatedSource
        hasEditedSinceLastExplicitSave = true
        pendingDraftSaveTask?.cancel()
        pendingDraftSaveTask = nil
        guard let currentDraft = activeDraft ?? draft,
              NewNoteDraft.shouldAutoCommitWhileEditing(
                  initialMarkdown: currentDraft.initialMarkdown,
                  currentMarkdown: updatedSource
              ) else {
            return
        }
        let initialBodyEmpty = NewNoteDraft.normalizedComparableBody(NoteDocument(currentDraft.initialMarkdown).body).isEmpty
        let normalizedCurrentBody = NewNoteDraft.normalizedComparableBody(newBody)
        if initialBodyEmpty && normalizedCurrentBody.contains("\n") {
            commitDraftIfReady(force: false)
            return
        }
        pendingDraftSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else { return }
            editorFlushHandle.flush?()
            commitDraftIfReady(force: false)
        }
    }

    private func commitDraftIfReady(force: Bool, notifyRoute: Bool = true) {
        guard isDraft, pendingSubNote == nil, let currentDraft = activeDraft ?? draft else { return }
        let ready = force
            ? NewNoteDraft.shouldCommit(initialMarkdown: currentDraft.initialMarkdown, currentMarkdown: draftSource)
            : NewNoteDraft.shouldAutoCommitWhileEditing(initialMarkdown: currentDraft.initialMarkdown, currentMarkdown: draftSource)
        guard ready else { return }
        guard let created = try? store.commitNewNoteDraft(currentDraft, markdown: draftSource) else { return }
        var current = store.text(for: created)
        let createdDoc = NoteDocument(current)
        if let promoted = createdDoc.promotingLeadingInlineProperty(
            in: createdDoc.body,
            previousBody: "",
            isContact: false,
            roster: store.roster,
            registry: store.propertyRegistry
        ) {
            current = promoted.source
            store.edit(created, text: current)
        }
        activePath = created
        activeDraft = nil
        isEditing = true
        editorFlushHandle.promoteDraftPath?(created)
        sync.showNote(created, editing: isEditorFocused)
        if notifyRoute {
            onDraftCommitted?(created)
        }
    }

    private func handleCreateOrOpenSubNote(_ block: MarkdownBlock) {
        flushAndCommitDraftIfNeeded()
        guard let activePath else { return }
        let draft = PendingSubNote(parentPath: activePath, block: block)
        guard !draft.title.isEmpty else { return }
        onNavigate(.file(path: store.proposedSubNotePath(for: draft), autoFocus: true, pendingSubNote: draft))
    }

    private func handleOpenLinkedTarget(_ target: String, disposition: OpenDisposition? = nil) {
        #if targetEnvironment(macCatalyst)
        let webHandler = openWebLink
        #else
        let webHandler: ((URL, OpenDisposition) -> Void)? = nil
        #endif
        WorkspaceNavigator.openWorkspaceLink(
            target,
            from: effectivePath,
            store: store,
            surface: .note,
            disposition: disposition,
            pluginNavigation: pluginNavigation,
            openURL: openURL,
            openWebLink: webHandler,
            onOpenNote: { resolved, resolvedDisposition in
                #if targetEnvironment(macCatalyst)
                if resolvedDisposition != .currentPane, let openResolvedNote {
                    openResolvedNote(WorkspaceResolvedNoteTarget(path: resolved), resolvedDisposition)
                    return
                }
                #endif
                let exists = store.exists(resolved)
                let isSynthesizedDirectory = !exists && !store.directoryCards(
                    forDocumentPath: resolved,
                    includeHidden: store.showHiddenPaths
                ).isEmpty
                onNavigate(.file(path: resolved, autoFocus: !exists && !isSynthesizedDirectory))
            },
            onOpenAttachment: { localURL in
                quickLookItem = QuickLookPreviewItem(url: localURL)
            },
            onMissingAttachment: {
                noteActionIssue = "This attachment is still downloading."
            }
        )
    }

    private var saveFailureBanner: some View {
        let showDetailLine = !(typeSize.isAccessibilitySize && isEditorFocused)
        let message = VStack(alignment: .leading, spacing: 4) {
            Label("Couldn’t save changes", systemImage: "exclamationmark.triangle.fill")
                .font(typeSize.isAccessibilitySize ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if showDetailLine {
                Text("Your text is still here. Retry to save it to this device.")
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        let retryButton = Button("Retry") {
            guard let activePath else { return }
            editorFlushHandle.flush?()
            store.retrySave(activePath)
        }
        .buttonStyle(.borderedProminent)
        .tint(HighContrastTint.accent)

        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    message
                    retryButton
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    message
                    Spacer(minLength: 8)
                    retryButton
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(.systemBackground))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("save-failure-banner")
    }
}

private struct DocumentToolbarCollaborator: Equatable, Identifiable {
    let endpoint: String
    let name: String
    let colorKey: String
    let label: String
    let isExternal: Bool
    let avatarByteCount: Int

    var id: String { endpoint }
}

private struct DocumentPluginOverflowActionDescriptor: Identifiable, Equatable {
    let id: String
    let title: String
    let systemImage: String
    let isSelected: Bool
}

private struct DocumentToolbarState: Equatable {
    let isActivePane: Bool
    let showsBackHierarchyButton: Bool
    let showsTreeSheetButton: Bool
    let showsBackButton: Bool
    let hierarchy: WorkspaceNavigationHierarchy?
    let pagePinnedCommands: [ResolvedPinnedCommand]
    let collaborators: [DocumentToolbarCollaborator]
    let colorScheme: ColorScheme
    let showsDoneButton: Bool
    let overflowTarget: PathShellTarget?
    let overflowCapabilities: PathCapabilities
    let isPinned: Bool
    let isDirectlyArchived: Bool
    let archivedAncestorPath: String?
    let usesInspectorSidebar: Bool
    let showsContactEdit: Bool
    let pluginOverflowActions: [DocumentPluginOverflowActionDescriptor]

    static let inactive = DocumentToolbarState(
        isActivePane: false,
        showsBackHierarchyButton: false,
        showsTreeSheetButton: false,
        showsBackButton: false,
        hierarchy: nil,
        pagePinnedCommands: [],
        collaborators: [],
        colorScheme: .light,
        showsDoneButton: false,
        overflowTarget: nil,
        overflowCapabilities: .none,
        isPinned: false,
        isDirectlyArchived: false,
        archivedAncestorPath: nil,
        usesInspectorSidebar: false,
        showsContactEdit: false,
        pluginOverflowActions: []
    )
}

/// Stable reference box updated in-place by `WorkspaceDocumentScreen` so plain body saves
/// do not pass fresh closures into `DocumentToolbarModifier` and trigger Mac Catalyst
/// `ToolbarBridge.preferencesDidChange` / `UIBarButtonItem.setMenu:` rebuilds.
@MainActor
private final class DocumentToolbarActionsBox {
    var onBack: () -> Void = {}
    var onSelectHierarchy: (WorkspaceHierarchyTarget) -> Void = { _ in }
    var onOpenTreeSheet: (() -> Void)?
    var onRunPinnedCommand: ((ResolvedPinnedCommand) -> Void)?
    var labelForPinnedCommand: (ResolvedPinnedCommand) -> String = { $0.pin.label ?? $0.pin.id }
    var iconForPinnedCommand: (ResolvedPinnedCommand) -> String = { $0.pin.icon ?? "pin.fill" }
    var avatarForCollaborator: (String, String) -> UIImage? = { _, _ in nil }
    var onDone: () -> Void = {}
    var onToggleProperties: () -> Void = {}
    var onTogglePinned: (String, Bool) -> Void = { _, _ in }
    var onSetArchived: (String, Bool) -> Void = { _, _ in }
    var onOpenArchivedParent: (String) -> Void = { _ in }
    var onOpenSettings: () -> Void = {}
    var onRequestDelete: (String) -> Void = { _ in }
    var onStartContactEdit: () -> Void = {}
    var pluginOverflowPerformByID: [String: @MainActor () -> Void] = [:]
}

private struct DocumentToolbarModifier: ViewModifier {
    let state: DocumentToolbarState
    let actions: DocumentToolbarActionsBox

    func body(content: Content) -> some View {
        content.toolbar {
            if state.isActivePane {
                if state.showsBackHierarchyButton {
                    ToolbarItem(placement: .topBarLeading) {
                        BackHierarchyButton(
                            hierarchy: state.hierarchy.flatMap { $0.isEmpty ? nil : $0 },
                            onBack: { actions.onBack() },
                            onSelectHierarchy: { actions.onSelectHierarchy($0) }
                        )
                    }
                } else if state.showsTreeSheetButton {
                    ToolbarItem(placement: .topBarLeading) {
                        WorkspaceSidebarDrawerButton(action: { actions.onOpenTreeSheet?() })
                    }
                }
                if !state.pagePinnedCommands.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        PinnedCommandsToolbarControl(
                            pins: state.pagePinnedCommands,
                            labelForPin: actions.labelForPinnedCommand,
                            iconForPin: actions.iconForPinnedCommand,
                            compactStyle: false,
                            onRun: { actions.onRunPinnedCommand?($0) }
                        )
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !state.collaborators.isEmpty {
                        peopleMenu
                    }
                    if state.showsDoneButton {
                        Button("Done") {
                            actions.onDone()
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Color.spitiAccent)
                        .accessibilityIdentifier("note-edit-toggle")
                    }
                    if let target = state.overflowTarget {
                        let pluginMenuActions = state.pluginOverflowActions.map { descriptor in
                            PluginPathOverflowAction(
                                id: descriptor.id,
                                title: descriptor.title,
                                systemImage: descriptor.systemImage,
                                isSelected: descriptor.isSelected
                            ) {
                                actions.pluginOverflowPerformByID[descriptor.id]?()
                            }
                        }
                        PathOverflowMenu(
                            target: target,
                            capabilities: state.overflowCapabilities,
                            isPinned: state.isPinned,
                            isDirectlyArchived: state.isDirectlyArchived,
                            archivedAncestorPath: state.archivedAncestorPath,
                            usesInspectorSidebar: state.usesInspectorSidebar,
                            hasViewContributions: state.showsContactEdit,
                            pluginActions: pluginMenuActions,
                            onToggleProperties: { actions.onToggleProperties() },
                            onTogglePinned: { path, pinned in actions.onTogglePinned(path, pinned) },
                            onSetArchived: { path, archived in actions.onSetArchived(path, archived) },
                            onOpenArchivedParent: { ancestor in actions.onOpenArchivedParent(ancestor) },
                            onOpenSettings: { actions.onOpenSettings() },
                            onRequestDelete: { path in actions.onRequestDelete(path) }
                        ) {
                            if state.showsContactEdit {
                                Button {
                                    actions.onStartContactEdit()
                                } label: {
                                    Label("Edit", systemImage: "pencil")
                                }
                                .accessibilityIdentifier("note-edit-toggle")
                            }
                        }
                    }
                }
            }
        }
    }

    private var peopleMenu: some View {
        let participants = state.collaborators.prefix(2).map { peer in
            (
                name: peer.name,
                colorKey: peer.colorKey,
                avatar: peer.isExternal ? nil : actions.avatarForCollaborator(peer.endpoint, peer.name)
            )
        }
        return Menu {
            ForEach(state.collaborators) { peer in
                Label {
                    Text(peer.label)
                } icon: {
                    if peer.isExternal {
                        Image(systemName: "sparkles")
                    } else {
                        Image(uiImage: CollaboratorColor.swatchImage(
                            for: peer.name,
                            avatar: actions.avatarForCollaborator(peer.endpoint, peer.name)
                        ))
                    }
                }
            }
        } label: {
            Image(uiImage: CollaboratorColor.avatarStripImage(
                participants: participants,
                overflow: max(0, state.collaborators.count - participants.count),
                colorScheme: state.colorScheme
            ))
        }
        .accessibilityLabel("People in this note")
    }
}

#if !targetEnvironment(macCatalyst)
private struct WorkspaceInteractiveBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var edgeSwipe: UIGestureRecognizer?
        private weak var originalDelegate: (any UIGestureRecognizerDelegate)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let gesture = navigationController?.interactivePopGestureRecognizer,
                  gesture.delegate !== self else { return }
            // UIKit disables swipe-to-pop when SwiftUI hides the system Back button.
            // The workspace supplies its own Back button with a page hierarchy menu.
            edgeSwipe = gesture
            originalDelegate = gesture.delegate
            gesture.delegate = self
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if edgeSwipe?.delegate === self {
                edgeSwipe?.delegate = originalDelegate
            }
            edgeSwipe = nil
            originalDelegate = nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let navigationController, let topViewController = navigationController.topViewController,
                  navigationController.viewControllers.count > 1,
                  navigationController.transitionCoordinator == nil else { return false }
            return view.isDescendant(of: topViewController.view)
        }
    }
}
#endif

private struct BackHierarchyButton: View {
    let hierarchy: WorkspaceNavigationHierarchy?
    let onBack: () -> Void
    let onSelectHierarchy: (WorkspaceHierarchyTarget) -> Void

    @State private var showingHierarchy = false
    @State private var didTriggerLongPress = false

    var body: some View {
        Button {
            if showingHierarchy || didTriggerLongPress {
                didTriggerLongPress = false
                return
            }
            onBack()
        } label: {
            Image(systemName: "chevron.backward")
                .font(.body.weight(.semibold))
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4)
                .onEnded { _ in
                    guard hierarchy != nil else { return }
                    didTriggerLongPress = true
                    showingHierarchy = true
                }
        )
        .sensoryFeedback(.selection, trigger: showingHierarchy) { _, isPresented in
            isPresented
        }
        .onChange(of: showingHierarchy) { _, isPresented in
            if !isPresented {
                didTriggerLongPress = false
            }
        }
        .accessibilityLabel("Back")
        .accessibilityHint(hierarchy == nil ? "" : "Long press to view page hierarchy")
        .accessibilityIdentifier("nav-back-button")
        .accessibilityActions {
            if hierarchy != nil {
                Button("Show page hierarchy") {
                    showingHierarchy = true
                }
            }
        }
        .popover(isPresented: $showingHierarchy, arrowEdge: .top) {
            if let hierarchy {
                HierarchyTreePopover(hierarchy: hierarchy) { target in
                    showingHierarchy = false
                    if let target {
                        onSelectHierarchy(target)
                    }
                }
                .presentationCompactAdaptation(.popover)
            }
        }
    }
}

private struct HierarchyTreePopover: View {
    let hierarchy: WorkspaceNavigationHierarchy
    let onFinish: (WorkspaceHierarchyTarget?) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var iconWidth: CGFloat = 20

    private struct TreeRow: Identifiable {
        let id: String
        let item: WorkspaceHierarchyItem
        let depth: Int
    }

    private var rows: [TreeRow] {
        var result: [TreeRow] = []
        for (index, parent) in hierarchy.parents.enumerated() {
            result.append(TreeRow(id: "parent-\(index)-\(parent.title)", item: parent, depth: index))
        }
        let siblingDepth = hierarchy.parents.count
        for (index, sibling) in hierarchy.siblings.enumerated() {
            result.append(TreeRow(id: "sibling-\(index)-\(sibling.title)", item: sibling, depth: siblingDepth))
        }
        return result
    }

    var body: some View {
        let indentStep: CGFloat = typeSize.isAccessibilitySize ? 14 : 18
        let maxHeight: CGFloat = typeSize.isAccessibilitySize ? 420 : 340

        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(rows) { row in
                    let indent = CGFloat(min(row.depth, 5)) * indentStep
                    Button {
                        onFinish(row.item.isCurrent ? nil : row.item.target)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            rowIcon(for: row.item)
                            Text(row.item.title)
                                .font(.body.weight(row.item.isCurrent ? .semibold : .regular))
                                .foregroundStyle(Color(.label))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if row.item.isCurrent {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.leading, 12 + indent)
                        .padding(.trailing, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(row.item.isCurrent ? Color(.secondarySystemFill) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(row.item.title)
                    .accessibilityValue(row.item.isCurrent ? "Current page, level \(row.depth + 1)" : "Level \(row.depth + 1)")
                    .accessibilityAddTraits(row.item.isCurrent ? .isSelected : [])
                }
            }
            .padding(8)
        }
        .frame(
            minWidth: typeSize.isAccessibilitySize ? 280 : 250,
            idealWidth: typeSize.isAccessibilitySize ? 320 : 280,
            maxWidth: 360
        )
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func rowIcon(for item: WorkspaceHierarchyItem) -> some View {
        if let icon = item.icon {
            Text(icon)
                .font(.body)
                .accessibilityHidden(true)
        } else {
            Image(systemName: item.systemImage)
                .font(.subheadline)
                .foregroundStyle(item.isCurrent ? Color(.label) : .secondary)
                .frame(minWidth: iconWidth, alignment: .center)
                .accessibilityHidden(true)
        }
    }
}

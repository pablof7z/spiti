import SpitiPluginKit
import SwiftUI

enum WorkspaceSelectionSurface: Equatable {
    case compactRoot
    case singleDetailPane
    case macSplitLeaf
}

/// Unified single call-site wrapper around `WorkspaceDocumentScreen` shared by
/// `WorkspaceSelectionContentView` and `WorkspaceDestinationRouter`.
struct WorkspaceDocumentRoute: View {
    let path: String?
    var draft: NewNoteDraft? = nil
    var pendingSubNote: PendingSubNote? = nil
    var autoFocus: Bool = false
    var showsBackButton: Bool = true
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let onNavigate: (WorkspaceDestination) -> Void
    let onNavigateBack: () -> Void
    let onJumpToHierarchy: (WorkspaceHierarchyTarget) -> Void
    let onOpenTagSearch: (String) -> Void
    var onDraftCommitted: ((String) -> Void)? = nil
    var onOpenTreeSheet: (() -> Void)? = nil
    var isActivePane: Bool = true
    var onRegisterFlush: ((UUID, @escaping () -> Void) -> Void)? = nil
    var onUnregisterFlush: ((UUID) -> Void)? = nil
    var shouldKeepPresenceOpen: ((String) -> Bool)? = nil
    var onRequestFocusPane: (() -> Void)? = nil
    var onOpenInSplit: ((String, Bool) -> Void)? = nil

    var body: some View {
        WorkspaceDocumentScreen(
            path: path,
            draft: draft,
            pendingSubNote: pendingSubNote,
            autoFocus: autoFocus,
            showsBackButton: showsBackButton,
            store: store,
            sync: sync,
            onNavigate: onNavigate,
            onNavigateBack: onNavigateBack,
            onJumpToHierarchy: onJumpToHierarchy,
            onOpenTagSearch: onOpenTagSearch,
            onDraftCommitted: onDraftCommitted,
            onOpenTreeSheet: onOpenTreeSheet,
            isActivePane: isActivePane,
            onRegisterFlush: onRegisterFlush,
            onUnregisterFlush: onUnregisterFlush,
            shouldKeepPresenceOpen: shouldKeepPresenceOpen,
            onRequestFocusPane: onRequestFocusPane,
            onOpenInSplit: onOpenInSplit
        )
    }
}

struct WorkspaceSelectionContentView: View {
    let surface: WorkspaceSelectionSurface
    let selection: WorkspaceSidebarSelection
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @Binding var searchQuery: String
    @Binding var searchSelectedTags: Set<String>
    @Binding var pendingSearchFocus: Bool
    let layoutScope: WorkspaceLayoutScope
    let layoutName: String
    let autoFocusPath: String?
    var isActivePane: Bool = true
    var iosWebPaneID: UUID = UUID()
    var canGoBackWebHistory: Bool = false
    var canGoForwardWebHistory: Bool = false
    var onGoBackWebHistory: (() -> Void)? = nil
    var onGoForwardWebHistory: (() -> Void)? = nil
    var onOpenNewWebURL: ((URL) -> Void)? = nil
    var onNewBrowserTab: (() -> Void)? = nil
    var macWebPaneView: ((URL) -> AnyView)? = nil
    var macPluginPaneView: ((PluginPaneDescriptor) -> AnyView)? = nil
    let onNavigate: (WorkspaceDestination) -> Void
    let onNavigateBack: () -> Void
    let onJumpToHierarchy: (WorkspaceHierarchyTarget) -> Void
    let onOpenTagSearch: (String) -> Void
    let onDraftCommitted: (String) -> Void
    let onOpenPluginSettings: () -> Void
    let onSelectSearchPath: (String) -> Void
    let onViewCreated: (WorkspaceView) -> Void
    var onOpenTreeSheet: (() -> Void)? = nil
    var onRegisterFlush: ((UUID, @escaping () -> Void) -> Void)? = nil
    var onUnregisterFlush: ((UUID) -> Void)? = nil
    var shouldKeepPresenceOpen: ((String) -> Bool)? = nil
    var onRequestFocusPane: (() -> Void)? = nil
    var onOpenInSplit: ((String, Bool) -> Void)? = nil
    var onRunPinnedCommand: ((ResolvedPinnedCommand, String?) -> Void)? = nil
    var onConsumeAutoFocus: ((String) -> Void)? = nil

    var body: some View {
        switch selection {
        case .empty:
            emptyView

        case .note(let path) where store.pluginHost.isKnownVirtualOrUnavailablePath(path):
            pluginContentView(logicalPath: path)

        case .note, .newDraft:
            documentContentView

        case .search:
            searchContentView

        case .web(let urlString):
            webContentView(urlString: urlString)

        case .pluginPane(let descriptor):
            pluginPaneView(descriptor: descriptor)

        case .pendingURI(let title):
            PendingCommandPane(title: title)

        case .whatsNew(let markdown):
            #if targetEnvironment(macCatalyst)
            if surface != .compactRoot {
                MacWhatsNewTabView(markdown: markdown, store: store)
            } else {
                EmptyView()
            }
            #else
            EmptyView()
            #endif

        case .pendingUpdates:
            #if targetEnvironment(macCatalyst)
            if surface != .compactRoot {
                MacPendingUpdatesPaneView(store: store)
            } else {
                EmptyView()
            }
            #else
            EmptyView()
            #endif
        }
    }

    @ViewBuilder
    private var emptyView: some View {
        switch surface {
        case .compactRoot:
            EmptyCompactWorkspaceView(openSidebar: { onOpenTreeSheet?() })
        case .singleDetailPane:
            ContentUnavailableView(
                "No Notes Yet",
                systemImage: "doc.text",
                description: Text("Create a note to get started.")
            )
            .accessibilityIdentifier("empty-workspace-view")
        case .macSplitLeaf:
            Color(.systemBackground)
                .ignoresSafeArea()
                .navigationTitle("")
                .accessibilityIdentifier("workspace-empty-detail")
        }
    }

    @ViewBuilder
    private func pluginContentView(logicalPath: String) -> some View {
        let base = WorkspacePluginContentView(
            logicalPath: logicalPath,
            store: store,
            sync: sync,
            pluginHost: store.pluginHost,
            onOpenPluginSettings: onOpenPluginSettings,
            onOpenTreeSheet: surface == .compactRoot ? onOpenTreeSheet : nil,
            onNavigate: surface == .compactRoot ? onNavigate : nil
        )
        if surface == .compactRoot {
            base.id("compact-plugin-\(logicalPath)")
        } else {
            base
        }
    }

    @ViewBuilder
    private var documentContentView: some View {
        let route: (path: String?, draft: NewNoteDraft?, autoFocus: Bool, onDraftCommitted: ((String) -> Void)?) = {
            switch selection {
            case .note(let path):
                return (path, nil, autoFocusPath == path, nil)
            case .newDraft(let draft):
                return (nil, draft, true, onDraftCommitted)
            default:
                let fallbackPath = store.resolvedStartPageStoragePath ?? ""
                return (fallbackPath, nil, false, nil)
            }
        }()

        let document = WorkspaceDocumentRoute(
            path: route.path,
            draft: route.draft,
            autoFocus: route.autoFocus,
            showsBackButton: false,
            store: store,
            sync: sync,
            onNavigate: onNavigate,
            onNavigateBack: onNavigateBack,
            onJumpToHierarchy: onJumpToHierarchy,
            onOpenTagSearch: onOpenTagSearch,
            onDraftCommitted: route.onDraftCommitted,
            onOpenTreeSheet: surface == .compactRoot ? onOpenTreeSheet : nil,
            isActivePane: isActivePane,
            onRegisterFlush: onRegisterFlush,
            onUnregisterFlush: onUnregisterFlush,
            shouldKeepPresenceOpen: shouldKeepPresenceOpen,
            onRequestFocusPane: onRequestFocusPane,
            onOpenInSplit: onOpenInSplit
        )

        if surface == .compactRoot {
            if case .newDraft(let draft) = selection {
                document.id("compact-draft-\(draft.id.uuidString)")
            } else {
                document
            }
        } else if let onConsumeAutoFocus {
            document
                .environment(\.workspaceRunPinnedCommand, onRunPinnedCommand)
                .environment(\.workspaceConsumeAutoFocus, onConsumeAutoFocus)
        } else {
            document
                .environment(\.workspaceRunPinnedCommand, onRunPinnedCommand)
        }
    }

    @ViewBuilder
    private var searchContentView: some View {
        let search = WorkspaceSearchView(
            store: store,
            sync: sync,
            query: $searchQuery,
            selectedTags: $searchSelectedTags,
            pendingFocus: $pendingSearchFocus,
            activeScope: .home,
            layoutScope: layoutScope,
            layoutName: layoutName,
            onSelectPath: onSelectSearchPath,
            onOpenTreeSheet: surface == .compactRoot ? onOpenTreeSheet : nil,
            onViewCreated: onViewCreated
        )
        if surface == .compactRoot {
            search.id("compact-search")
        } else {
            search
        }
    }

    @ViewBuilder
    private func webContentView(urlString: String) -> some View {
        #if targetEnvironment(macCatalyst)
        if surface != .compactRoot,
           let validURL = WorkspacePath.browserPaneURL(from: urlString),
           let macWebPaneView {
            macWebPaneView(validURL)
        } else {
            EmptyView()
        }
        #else
        if let validURL = WorkspacePath.browserPaneURL(from: urlString) {
            WorkspaceStandaloneWebBrowserView(
                paneID: iosWebPaneID,
                url: validURL,
                canGoBackHistory: canGoBackWebHistory,
                canGoForwardHistory: canGoForwardWebHistory,
                onGoBackHistory: onGoBackWebHistory ?? {},
                onGoForwardHistory: onGoForwardWebHistory ?? {},
                onOpenNewWebURL: { targetURL in
                    onOpenNewWebURL?(targetURL)
                },
                onOpenTreeSheet: surface == .compactRoot ? onOpenTreeSheet : nil,
                onNewBrowserTab: {
                    onNewBrowserTab?()
                }
            )
            .id(surface == .compactRoot ? "compact-web-\(iosWebPaneID.uuidString)" : "ipad-web-\(iosWebPaneID.uuidString)")
        } else {
            EmptyView()
        }
        #endif
    }

    @ViewBuilder
    private func pluginPaneView(descriptor: PluginPaneDescriptor) -> some View {
        #if targetEnvironment(macCatalyst)
        if surface != .compactRoot, let macPluginPaneView {
            macPluginPaneView(descriptor)
        } else {
            UnavailablePluginView(
                pluginID: descriptor.pluginID,
                logicalPath: descriptor.title
            )
        }
        #else
        UnavailablePluginView(
            pluginID: descriptor.pluginID,
            logicalPath: descriptor.title
        )
        #endif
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
            WorkspaceDocumentRoute(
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
            WorkspaceDocumentRoute(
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

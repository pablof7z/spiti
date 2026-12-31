#if canImport(UIKit)
import SpitiExtensionPoints
import SwiftUI
import UIKit

public struct WorkspaceWebPaneView: View {
    public let paneID: UUID
    public let url: URL
    public let initialTitle: String?
    public let isActive: Bool
    public let isMultiPane: Bool
    public let canGoBackInPaneHistory: Bool
    public let canGoForwardInPaneHistory: Bool
    @ObservedObject public var session: WebPaneSession
    public let onGoBackPaneHistory: () -> Void
    public let onGoForwardPaneHistory: () -> Void
    public let onOpenExternalBrowser: (URL) -> Void
    public let onOpenWebLink: (URL, Disposition) -> Void
    public let onClosePane: (() -> Void)?
    public let onFocusPane: () -> Void
    public let onMetadataChange: (URL, String?) -> Void
    public var onHoverURL: ((String?) -> Void)?
    public var onOpenTreeSheet: (() -> Void)?
    public var onNewBrowserTab: (() -> Void)?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var copiedLink = false

    public init(
        paneID: UUID,
        url: URL,
        initialTitle: String?,
        isActive: Bool,
        isMultiPane: Bool,
        canGoBackInPaneHistory: Bool,
        canGoForwardInPaneHistory: Bool,
        session: WebPaneSession,
        onGoBackPaneHistory: @escaping () -> Void,
        onGoForwardPaneHistory: @escaping () -> Void,
        onOpenExternalBrowser: @escaping (URL) -> Void,
        onOpenWebLink: @escaping (URL, Disposition) -> Void,
        onClosePane: (() -> Void)?,
        onFocusPane: @escaping () -> Void,
        onMetadataChange: @escaping (URL, String?) -> Void,
        onHoverURL: ((String?) -> Void)? = nil,
        onOpenTreeSheet: (() -> Void)? = nil,
        onNewBrowserTab: (() -> Void)? = nil
    ) {
        self.paneID = paneID
        self.url = url
        self.initialTitle = initialTitle
        self.isActive = isActive
        self.isMultiPane = isMultiPane
        self.canGoBackInPaneHistory = canGoBackInPaneHistory
        self.canGoForwardInPaneHistory = canGoForwardInPaneHistory
        self.session = session
        self.onGoBackPaneHistory = onGoBackPaneHistory
        self.onGoForwardPaneHistory = onGoForwardPaneHistory
        self.onOpenExternalBrowser = onOpenExternalBrowser
        self.onOpenWebLink = onOpenWebLink
        self.onClosePane = onClosePane
        self.onFocusPane = onFocusPane
        self.onMetadataChange = onMetadataChange
        self.onHoverURL = onHoverURL
        self.onOpenTreeSheet = onOpenTreeSheet
        self.onNewBrowserTab = onNewBrowserTab
    }

    private var effectiveCanGoBack: Bool {
        session.canGoBack || canGoBackInPaneHistory
    }

    private var effectiveCanGoForward: Bool {
        session.canGoForward || canGoForwardInPaneHistory
    }

    private var headerTitle: String {
        if session.isBlank {
            return "Browser"
        }
        if let error = session.loadError {
            return BrowserURLUtils.displayHost(for: error.url)
        }
        if let title = session.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let initialTitle = initialTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !initialTitle.isEmpty {
            return initialTitle
        }
        return BrowserURLUtils.displayHost(for: session.effectiveURL)
    }

    private func performCopyLink() {
        UIPasteboard.general.string = session.effectiveURL.absoluteString
        copiedLink = true
        Task { @MainActor in
            // timer-allow: ui-delay Reset copy-link confirmation badge
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            copiedLink = false
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            #if targetEnvironment(macCatalyst)
            if isMultiPane {
                WorkspaceWebPaneToolbarRepresentable(
                    paneID: paneID,
                    title: headerTitle,
                    urlString: session.locationBarText,
                    focusToken: session.focusLocationBarToken,
                    isActive: isActive,
                    isMultiPane: isMultiPane,
                    canGoBack: effectiveCanGoBack,
                    canGoForward: effectiveCanGoForward,
                    isLoading: session.isLoading,
                    progress: session.estimatedProgress,
                    copiedLink: copiedLink,
                    onBack: {
                        onFocusPane()
                        if !session.goBack() {
                            onGoBackPaneHistory()
                        }
                    },
                    onForward: {
                        onFocusPane()
                        if !session.goForward() {
                            onGoForwardPaneHistory()
                        }
                    },
                    onReloadOrStop: {
                        onFocusPane()
                        session.reloadOrStop()
                    },
                    onSubmitURL: { nextURL in
                        onFocusPane()
                        session.navigateToUserInput(nextURL)
                    },
                    onFocusPane: onFocusPane,
                    onCopyLink: performCopyLink,
                    onOpenExternalBrowser: {
                        onOpenExternalBrowser(session.effectiveURL)
                    },
                    onOpenWebLink: { mode in
                        onOpenWebLink(session.effectiveURL, mode)
                    },
                    onClosePane: onClosePane
                )
                .frame(height: 38)
                .draggable(paneID.uuidString)
            } else if session.isLoading {
                WorkspaceWebProgressBarRepresentable(
                    isLoading: session.isLoading,
                    progress: session.estimatedProgress
                )
                .frame(height: 2)
            }
            #else
            VStack(spacing: 0) {
                WorkspaceWebLocationFieldRepresentable(
                    urlString: session.locationBarText,
                    focusToken: session.focusLocationBarToken,
                    onFocusPane: onFocusPane,
                    onSubmitURL: { nextURL in
                        onFocusPane()
                        session.navigateToUserInput(nextURL)
                    }
                )
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)

                if session.isLoading {
                    WorkspaceWebProgressBarRepresentable(
                        isLoading: session.isLoading,
                        progress: session.estimatedProgress
                    )
                    .frame(height: 2)
                } else {
                    Divider()
                }
            }
            .background(Color(uiColor: .systemBackground))
            #endif

            if let error = session.loadError {
                WorkspaceWebErrorViewRepresentable(
                    error: error,
                    onRetry: { session.retry() },
                    onOpenExternalBrowser: onOpenExternalBrowser
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session.isBlank {
                ContentUnavailableView(
                    "New Browser Tab",
                    systemImage: "globe",
                    description: Text("Enter a URL in the address bar above.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("web-pane-blank-view")
            } else {
                WorkspaceWebViewRepresentable(webView: session.webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        #if !targetEnvironment(macCatalyst)
        .navigationTitle(headerTitle)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            #if targetEnvironment(macCatalyst)
            if isActive {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        onFocusPane()
                        session.reloadOrStop()
                    } label: {
                        Label(
                            session.isLoading ? "Stop Loading" : "Reload",
                            systemImage: session.isLoading ? "xmark" : "arrow.clockwise"
                        )
                    }
                    .help(session.isLoading ? "Stop Loading" : "Reload")
                    .accessibilityIdentifier("web-pane-reload")
                    .disabled(session.isBlank)

                    Button {
                        performCopyLink()
                    } label: {
                        Label("Copy Link", systemImage: copiedLink ? "checkmark" : "link")
                    }
                    .help("Copy Link")
                    .accessibilityIdentifier("web-pane-copy-link")
                    .disabled(session.isBlank)

                    Button {
                        onOpenExternalBrowser(session.effectiveURL)
                    } label: {
                        Label("Open in Default Browser", systemImage: "arrow.up.right.square")
                    }
                    .help("Open in Default Browser")
                    .accessibilityIdentifier("web-pane-open-browser")
                    .disabled(session.isBlank)

                    Menu {
                        Section {
                            Button {
                                onOpenWebLink(session.effectiveURL, .splitRight)
                            } label: {
                                Label("Open in Split Right", systemImage: "rectangle.righthalf.inset.filled")
                            }
                            Button {
                                onOpenWebLink(session.effectiveURL, .splitDown)
                            } label: {
                                Label("Open in Split Below", systemImage: "rectangle.bottomhalf.inset.filled")
                            }
                            Button {
                                onOpenWebLink(session.effectiveURL, .newTab)
                            } label: {
                                Label("Open in New Tab", systemImage: "plus.rectangle.on.rectangle")
                            }
                            Button {
                                onOpenWebLink(session.effectiveURL, .newWindow)
                            } label: {
                                Label("Open in New Window", systemImage: "macwindow.badge.plus")
                            }
                        }
                        Section {
                            Button {
                                performCopyLink()
                            } label: {
                                Label("Copy Link", systemImage: "link")
                            }
                            Button {
                                onOpenExternalBrowser(session.effectiveURL)
                            } label: {
                                Label("Open in Default Browser", systemImage: "safari")
                            }
                        }
                    } label: {
                        Label("Web Pane Actions", systemImage: "ellipsis.circle")
                    }
                    .help("Web Pane Actions")
                    .accessibilityIdentifier("web-pane-more-menu")
                    .disabled(session.isBlank)
                }
            }
            #else
            if let onOpenTreeSheet, horizontalSizeClass == .compact {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onOpenTreeSheet) {
                        Label("Sidebar", systemImage: "sidebar.left")
                    }
                    .accessibilityIdentifier("web-pane-sidebar-toggle")
                }
            }

            if horizontalSizeClass == .compact {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let onNewBrowserTab {
                            Button(action: onNewBrowserTab) {
                                Label("New Browser Tab", systemImage: "plus.rectangle.on.rectangle")
                            }
                        }
                        if !session.isBlank {
                            Button(action: performCopyLink) {
                                Label(copiedLink ? "Copied Link" : "Copy Link", systemImage: copiedLink ? "checkmark" : "link")
                            }
                            Button {
                                onOpenExternalBrowser(session.effectiveURL)
                            } label: {
                                Label("Open in Default Browser", systemImage: "safari")
                            }
                        }
                    } label: {
                        Label("Browser Actions", systemImage: "ellipsis.circle")
                    }
                    .accessibilityIdentifier("web-pane-more-menu")
                }

                ToolbarItemGroup(placement: .bottomBar) {
                    Button {
                        onFocusPane()
                        if !session.goBack() {
                            onGoBackPaneHistory()
                        }
                    } label: {
                        Label("Back", systemImage: "chevron.backward")
                    }
                    .accessibilityIdentifier("web-pane-back")
                    .disabled(!effectiveCanGoBack)

                    Spacer()

                    Button {
                        onFocusPane()
                        if !session.goForward() {
                            onGoForwardPaneHistory()
                        }
                    } label: {
                        Label("Forward", systemImage: "chevron.forward")
                    }
                    .accessibilityIdentifier("web-pane-forward")
                    .disabled(!effectiveCanGoForward)

                    Spacer()

                    Button {
                        onFocusPane()
                        session.reloadOrStop()
                    } label: {
                        Label(
                            session.isLoading ? "Stop Loading" : "Reload",
                            systemImage: session.isLoading ? "xmark" : "arrow.clockwise"
                        )
                    }
                    .accessibilityIdentifier("web-pane-reload")
                    .disabled(session.isBlank)

                    Spacer()

                    Button(action: performCopyLink) {
                        Label("Copy Link", systemImage: copiedLink ? "checkmark" : "link")
                    }
                    .accessibilityIdentifier("web-pane-copy-link")
                    .disabled(session.isBlank)

                    Spacer()

                    Button {
                        onOpenExternalBrowser(session.effectiveURL)
                    } label: {
                        Label("Open in Default Browser", systemImage: "safari")
                    }
                    .accessibilityIdentifier("web-pane-open-browser")
                    .disabled(session.isBlank)
                }
            } else {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        onFocusPane()
                        if !session.goBack() {
                            onGoBackPaneHistory()
                        }
                    } label: {
                        Label("Back", systemImage: "chevron.backward")
                    }
                    .accessibilityIdentifier("web-pane-back")
                    .disabled(!effectiveCanGoBack)

                    Button {
                        onFocusPane()
                        if !session.goForward() {
                            onGoForwardPaneHistory()
                        }
                    } label: {
                        Label("Forward", systemImage: "chevron.forward")
                    }
                    .accessibilityIdentifier("web-pane-forward")
                    .disabled(!effectiveCanGoForward)

                    Button {
                        onFocusPane()
                        session.reloadOrStop()
                    } label: {
                        Label(
                            session.isLoading ? "Stop Loading" : "Reload",
                            systemImage: session.isLoading ? "xmark" : "arrow.clockwise"
                        )
                    }
                    .accessibilityIdentifier("web-pane-reload")
                    .disabled(session.isBlank)

                    Button(action: performCopyLink) {
                        Label("Copy Link", systemImage: copiedLink ? "checkmark" : "link")
                    }
                    .accessibilityIdentifier("web-pane-copy-link")
                    .disabled(session.isBlank)

                    Button {
                        onOpenExternalBrowser(session.effectiveURL)
                    } label: {
                        Label("Open in Default Browser", systemImage: "safari")
                    }
                    .accessibilityIdentifier("web-pane-open-browser")
                    .disabled(session.isBlank)
                }
            }
            #endif
        }
        .onAppear {
            attachCallbacks()
            session.navigateIfNeeded(to: url)
        }
        .onChange(of: url) { _, nextURL in
            attachCallbacks()
            session.navigateIfNeeded(to: nextURL)
        }
        #if targetEnvironment(macCatalyst)
        .onDisappear {
            session.clearLinkHover()
        }
        #endif
    }

    private func attachCallbacks() {
        session.onMetadataChange = onMetadataChange
        session.onOpenWebLink = onOpenWebLink
        session.onOpenExternalURL = onOpenExternalBrowser
        session.onFocusPane = onFocusPane
        session.onHoverURL = onHoverURL
    }
}
#endif

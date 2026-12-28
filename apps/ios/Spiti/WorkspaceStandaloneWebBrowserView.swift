#if !targetEnvironment(macCatalyst)
import SwiftUI

/// Adaptive iOS / iPadOS wrapper over `WorkspaceWebPaneView` that shares the workspace's
/// bounded `WorkspaceWebViewPool` and translates web-pane callbacks to native iOS navigation.
struct WorkspaceStandaloneWebBrowserView: View {
    let paneID: UUID
    let url: URL
    let canGoBackHistory: Bool
    let canGoForwardHistory: Bool
    let onGoBackHistory: () -> Void
    let onGoForwardHistory: () -> Void
    let onOpenNewWebURL: (URL) -> Void
    var onOpenTreeSheet: (() -> Void)? = nil
    var onNewBrowserTab: (() -> Void)? = nil

    @Environment(\.workspaceWebViewPool) private var webViewPool
    @Environment(\.openURL) private var openURL
    @StateObject private var fallbackPool = WorkspaceWebViewPool()

    var body: some View {
        let pool = webViewPool ?? fallbackPool
        let session = pool.session(
            for: paneID,
            initialURL: url,
            protectedPaneIDs: [paneID]
        )
        WorkspaceWebPaneView(
            paneID: paneID,
            url: url,
            initialTitle: nil,
            isActive: true,
            isMultiPane: false,
            canGoBackInPaneHistory: canGoBackHistory,
            canGoForwardInPaneHistory: canGoForwardHistory,
            session: session,
            onGoBackPaneHistory: onGoBackHistory,
            onGoForwardPaneHistory: onGoForwardHistory,
            onOpenExternalBrowser: { externalURL in
                openURL(externalURL)
            },
            onOpenWebLink: { targetURL, disposition in
                switch disposition {
                case .externalApp:
                    openURL(targetURL)
                case .currentPane, .newTab, .backgroundTab, .splitRight, .splitLeft, .splitDown, .splitUp, .newWindow:
                    onOpenNewWebURL(targetURL)
                }
            },
            onClosePane: nil,
            onFocusPane: {},
            onMetadataChange: { _, _ in },
            onOpenTreeSheet: onOpenTreeSheet,
            onNewBrowserTab: onNewBrowserTab
        )
    }
}
#endif

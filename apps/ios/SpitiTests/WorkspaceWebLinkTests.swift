import SpitiBrowserPlugin
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SpitiExtensionPoints
import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
final class WorkspaceWebLinkTests: XCTestCase {

    // MARK: - URL Validation (FR-005)

    func testWebURLValidationAcceptsHTTPAndHTTPSWithHost() {
        XCTAssertEqual(
            WorkspacePath.webURL(from: "https://example.com/path?q=1")?.absoluteString,
            "https://example.com/path?q=1"
        )
        XCTAssertEqual(
            WorkspacePath.webURL(from: "  http://docs.example.org  ")?.absoluteString,
            "http://docs.example.org"
        )
        XCTAssertEqual(
            WorkspacePath.webURL(from: "HTTPS://WWW.EXAMPLE.COM/page")?.host,
            "WWW.EXAMPLE.COM"
        )
    }

    func testWebURLValidationRejectsNonWebAndMalformedURLs() {
        let rejected = [
            "",
            "   ",
            "notes/recipe.md",
            "mailto:test@example.com",
            "tel:+15551234567",
            "sms:+15551234567",
            "spiti://open/note",
            "household-member://pablo",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "data:text/html,<h1>hi</h1>",
            "https://",
            "http://",
        ]
        for candidate in rejected {
            XCTAssertNil(WorkspacePath.webURL(from: candidate), "Expected nil for \(candidate)")
        }
    }

    func testDisplayHostStripsLeadingWWW() {
        let withWWW = URL(string: "https://www.example.com/articles/1")!
        let plain = URL(string: "https://docs.apple.com/swift")!
        XCTAssertEqual(WorkspacePath.displayHost(for: withWWW), "example.com")
        XCTAssertEqual(WorkspacePath.displayHost(for: plain), "docs.apple.com")
    }

    func testNavigableWebURLNormalizesHostAndLocalhostAndRejectsUnsafeSchemes() {
        XCTAssertEqual(
            WorkspacePath.navigableWebURL(from: "devbox:8080/status")?.absoluteString,
            "https://devbox:8080/status"
        )
        XCTAssertNil(WorkspacePath.navigableWebURL(from: "tel:1234"))
        XCTAssertNil(WorkspacePath.navigableWebURL(from: "spiti:8080"))
        XCTAssertNil(WorkspacePath.navigableWebURL(from: "household-member:8080"))
        XCTAssertEqual(
            WorkspacePath.navigableWebURL(from: "https://example.com/a?b=1")?.absoluteString,
            "https://example.com/a?b=1"
        )
        XCTAssertEqual(
            WorkspacePath.navigableWebURL(from: "  example.com/path  ")?.absoluteString,
            "https://example.com/path"
        )
        XCTAssertEqual(
            WorkspacePath.navigableWebURL(from: "localhost:3000/dashboard")?.absoluteString,
            "http://localhost:3000/dashboard"
        )
        XCTAssertEqual(
            WorkspacePath.navigableWebURL(from: "127.0.0.1:8080")?.absoluteString,
            "http://127.0.0.1:8080"
        )
        XCTAssertEqual(
            WorkspacePath.navigableWebURL(from: "mybox.local/status")?.absoluteString,
            "http://mybox.local/status"
        )
        XCTAssertEqual(
            WorkspacePath.navigableWebURL(from: "bücher.de/café")?.absoluteString,
            "https://xn--bcher-kva.de/caf%C3%A9"
        )

        let rejected = [
            "",
            "   ",
            "hello world",
            "justaword",
            "file:///etc/passwd",
            "file:/etc/passwd",
            "javascript:alert(1)",
            "data:text/html,<h1>hi</h1>",
            "mailto:family@example.com",
            "spiti://open.md",
            "ftp://example.com/file",
        ]
        for candidate in rejected {
            XCTAssertNil(WorkspacePath.navigableWebURL(from: candidate), "Expected nil for \(candidate)")
        }
    }

    // MARK: - Mac Catalyst Web Pane, Navigation Policy, Pool, and Runtime UIKit Hierarchy Tests

    #if targetEnvironment(macCatalyst)

    func testNavigationPolicyClassifiesModifiersAndSchemes() {
        let httpsURL = URL(string: "https://example.com/article")!
        let fileURL = URL(string: "file:///Users/test/secret.md")!
        let mailURL = URL(string: "mailto:family@example.com")!
        let spitiURL = URL(string: "spiti://note/home")!
        let jsURL = URL(string: "javascript:void(0)")!

        // Plain click inside web pane navigates in-pane
        XCTAssertEqual(
            WebPaneNavigationPolicy.classify(url: httpsURL, navigationType: .linkActivated, modifierFlags: []),
            .allow
        )

        // Cmd+Click opens background tab
        XCTAssertEqual(
            WebPaneNavigationPolicy.classify(url: httpsURL, navigationType: .linkActivated, modifierFlags: [.command]),
            .openWeb(httpsURL, .backgroundTab)
        )

        // Shift+Click opens vertical split pane (right)
        XCTAssertEqual(
            WebPaneNavigationPolicy.classify(url: httpsURL, navigationType: .linkActivated, modifierFlags: [.shift]),
            .openWeb(httpsURL, .splitRight)
        )

        // Cmd+Shift+Click opens new foreground tab
        XCTAssertEqual(
            WebPaneNavigationPolicy.classify(url: httpsURL, navigationType: .linkActivated, modifierFlags: [.command, .shift]),
            .openWeb(httpsURL, .newTab)
        )

        // Option+Click opens in external default browser
        XCTAssertEqual(
            WebPaneNavigationPolicy.classify(url: httpsURL, navigationType: .linkActivated, modifierFlags: [.alternate]),
            .openWeb(httpsURL, .externalApp)
        )

        // Non-web schemes and file: security boundary
        XCTAssertEqual(
            WebPaneNavigationPolicy.classify(url: fileURL, navigationType: .linkActivated, modifierFlags: []),
            .cancel
        )
        XCTAssertEqual(
            WebPaneNavigationPolicy.classify(url: mailURL, navigationType: .linkActivated, modifierFlags: []),
            .openExternalScheme(mailURL)
        )
        XCTAssertEqual(
            WebPaneNavigationPolicy.classify(url: spitiURL, navigationType: .linkActivated, modifierFlags: []),
            .openExternalScheme(spitiURL)
        )
        XCTAssertEqual(
            WebPaneNavigationPolicy.classify(url: jsURL, navigationType: .linkActivated, modifierFlags: []),
            .cancel
        )
    }

    func testWebViewPoolIsLazyEvictsOnCloseAndEnforcesLRUCap() {
        let pool = WorkspaceWebViewPool()
        let bgPaneID = UUID()

        // Restored background tab has zero WKWebView instances until explicitly requested
        XCTAssertNil(pool.existingSession(for: bgPaneID))
        XCTAssertTrue(pool.entries.isEmpty)

        // Requesting session creates and reuses the same WKWebView instance
        let url1 = URL(string: "https://example.com/1")!
        let session1 = pool.session(for: bgPaneID, initialURL: url1)
        let session1Again = pool.session(for: bgPaneID, initialURL: url1)
        XCTAssertTrue(session1 === session1Again)
        XCTAssertEqual(pool.entries.count, 1)

        // Explicit eviction removes and stops session
        pool.evict(paneIDs: [bgPaneID])
        XCTAssertNil(pool.existingSession(for: bgPaneID))
        XCTAssertTrue(pool.entries.isEmpty)

        // LRU cap of 8 evicts oldest unprotected session
        var ids: [UUID] = []
        for i in 0..<10 {
            let id = UUID()
            ids.append(id)
            _ = pool.session(
                for: id,
                initialURL: URL(string: "https://example.com/\(i)")!,
                protectedPaneIDs: [ids[0]]
            )
        }
        XCTAssertEqual(pool.entries.count, WorkspaceWebViewPool.maxCachedSessions)
        XCTAssertNotNil(pool.existingSession(for: ids[0]), "Protected active pane must not be evicted")
        XCTAssertNil(pool.existingSession(for: ids[1]), "Oldest unprotected pane should be evicted")

        pool.evictAll()
        XCTAssertTrue(pool.entries.isEmpty)
    }

    func testLayoutControllerEvictsClosedWebPaneAndResetsSingleWebPaneToHome() {
        let pool = WorkspaceWebViewPool()
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "home.md"))
        controller.onPanesClosed = { ids in
            pool.evict(paneIDs: ids)
        }

        let webURL = URL(string: "https://example.com")!
        let webSelection = WorkspaceSidebarSelection.pluginPane(BrowserURLUtils.makeDescriptor(url: webURL))
        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: webSelection))
        let webPaneID = controller.activePaneID
        _ = pool.session(for: webPaneID, initialURL: webURL)
        XCTAssertNotNil(pool.existingSession(for: webPaneID))

        // Closing the web split pane evicts its pooled WKWebView
        XCTAssertTrue(controller.closeActivePaneOrTab())
        XCTAssertNil(pool.existingSession(for: webPaneID))
        XCTAssertEqual(controller.activeSelection, .note(path: "home.md"))

        // Single tab + single web pane: Cmd+W clears to .empty, clears history, and evicts pool
        controller.navigateActivePane(to: webSelection)
        let singleID = controller.activePaneID
        _ = pool.session(for: singleID, initialURL: webURL)
        XCTAssertTrue(controller.canClosePaneOrTab)
        XCTAssertTrue(controller.closeActivePaneOrTab())
        XCTAssertEqual(controller.activeSelection, .empty)
        XCTAssertFalse(controller.canGoBackInActivePane, "Closing last web pane must not leave closed web URL on back history")
        XCTAssertNil(pool.existingSession(for: singleID))
    }

    func testWebViewPoolPublishesNavigationRevisionAndUpdatesDescriptorOnRedirect() throws {
        let pool = WorkspaceWebViewPool()
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "home.md"))
        let urlA = URL(string: "https://example.com/a")!
        let urlB = URL(string: "https://example.com/b")!

        XCTAssertTrue(controller.splitActivePane(axis: .vertical, opening: .pluginPane(BrowserURLUtils.makeDescriptor(url: urlA))))
        let paneID = controller.activePaneID
        let session = pool.session(for: paneID, initialURL: urlA)

        // Navigation revision ticks when session.canGoBack / canGoForward change
        let rev0 = pool.navigationRevision
        session.canGoBack = true
        XCTAssertGreaterThan(pool.navigationRevision, rev0)
        let rev1 = pool.navigationRevision
        session.canGoForward = true
        XCTAssertGreaterThan(pool.navigationRevision, rev1)

        // Updating plugin pane title and payload persists into the PaneDescriptor
        controller.updatePluginPane(id: paneID, title: "Page A")
        XCTAssertEqual(controller.activePane.selection.pluginPaneDescriptor?.title, "Page A")
        let payloadB = try PaneCodec.encode(BrowserPanePayload(url: urlB.absoluteString))
        controller.updatePluginPanePayload(id: paneID, payloadJSON: payloadB)
        controller.updatePluginPane(id: paneID, title: BrowserURLUtils.displayHost(for: urlB))
        let updated = try XCTUnwrap(controller.activePane.selection.pluginPaneDescriptor)
        XCTAssertEqual(try PaneCodec.decode(BrowserPanePayload.self, from: updated.payloadJSON).url, urlB.absoluteString)
        XCTAssertEqual(updated.title, "example.com")
    }

    func testRuntimeHierarchyWebPaneMountsWKWebViewUIToolbarUIProgressViewAndUIContentUnavailableView() {
        let paneID = UUID()
        let url = URL(string: "https://example.com")!
        let session = WebPaneSession(paneID: paneID, initialURL: url, initialTitle: "Example")

        let view = WorkspaceWebPaneView(
            paneID: paneID,
            url: url,
            initialTitle: "Example",
            isActive: true,
            isMultiPane: true,
            canGoBackInPaneHistory: false,
            canGoForwardInPaneHistory: false,
            session: session,
            onGoBackPaneHistory: {},
            onGoForwardPaneHistory: {},
            onOpenExternalBrowser: { _ in },
            onOpenWebLink: { _, _ in },
            onClosePane: {},
            onFocusPane: {},
            onMetadataChange: { _, _ in }
        )

        let host = mountInLiveWindow(view)

        // 1. Positive runtime proof: native WKWebView
        let webViews = descendants(of: host.view, matching: WKWebView.self)
        XCTAssertEqual(webViews.count, 1, "WorkspaceWebPaneView must host a live native WKWebView")

        // 2. Positive runtime proof: native UIToolbar with navigation, location field, and close button
        let toolbars = descendants(of: host.view, matching: UIToolbar.self)
        XCTAssertEqual(toolbars.count, 1, "WorkspaceWebPaneView must host a live native UIToolbar")
        XCTAssertEqual(toolbars.first?.items?.count, 5, "Multi-pane web header should only contain back, forward, location, spacer, and close")
        let locationFields = descendants(of: host.view, matching: WebLocationTextField.self)
        XCTAssertEqual(locationFields.count, 1, "Multi-pane web toolbar must host a live editable WebLocationTextField")
        XCTAssertEqual(locationFields.first?.text, session.effectiveURL.absoluteString)

        // 3. Positive runtime proof: native UIProgressView while loading
        session.webView.stopLoading()
        session.isLoading = true
        session.estimatedProgress = 0.45
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        host.view.layoutIfNeeded()
        let progressViews = descendants(of: host.view, matching: UIProgressView.self)
        XCTAssertEqual(progressViews.count, 1, "WorkspaceWebPaneView must host a live native UIProgressView")
        XCTAssertEqual(progressViews.first?.isHidden, false, "UIProgressView must be visible while loading")

        // 4. Positive runtime proof: native UIContentUnavailableView on load error
        session.webView.navigationDelegate = nil
        session.webView.stopLoading()
        session.isLoading = false
        session.loadError = WebPaneLoadError(url: url, message: "The Internet connection appears to be offline.")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        XCTAssertNotNil(session.loadError, "Simulated load error state must remain active")
        let unavailableViews = descendants(of: host.view, matching: UIContentUnavailableView.self)
        XCTAssertEqual(unavailableViews.count, 1, "Simulated load error must mount a live native UIContentUnavailableView")
        XCTAssertTrue(descendants(of: host.view, matching: WKWebView.self).isEmpty)
    }

    func testRuntimeHierarchyTabStripRendersGlobeWebItem() {
        let tabID = UUID()
        let item = WorkspaceTabStripItem(
            id: tabID,
            title: "Example Domain",
            systemImage: "globe",
            emojiIcon: nil,
            iconImage: nil,
            iconCacheKey: nil,
            isActive: true,
            showsTrailingSeparator: false
        )
        let strip = WorkspaceTabStripCollectionView(
            items: [item],
            onSelectTab: { _ in },
            onCloseTab: { _ in },
            onCloseOtherTabs: { _ in }
        )
        let host = mountInLiveWindow(strip.frame(width: 240, height: 32))
        let collectionViews = descendants(of: host.view, matching: UICollectionView.self)
        XCTAssertEqual(collectionViews.count, 1, "Tab strip must be backed by native UICollectionView")
        collectionViews.first?.layoutIfNeeded()
        XCTAssertEqual(collectionViews.first?.numberOfItems(inSection: 0), 1)
    }

    func testRuntimeHierarchyReadOnlyProseViewContextMenuIncludesWebActions() {
        var invoked: [(String, Disposition)] = []
        let view = SegmentedProseTextView(
            readOnlyMarkdown: "Visit [Example](https://example.com) today.",
            accentUIColor: .systemBlue
        )
        .environment(\.workspaceOpenLinkInSplit) { target, mode in
            invoked.append((target, mode))
        }
        let host = mountInLiveWindow(view.frame(width: 400, height: 120))
        guard let textView = descendants(of: host.view, matching: UITextView.self).first,
              let delegate = textView.delegate else {
            return XCTFail("Expected live UITextView with delegate inside SegmentedProseTextView")
        }
        XCTAssertTrue(delegate.responds(to: #selector(UITextViewDelegate.textView(_:menuConfigurationFor:defaultMenu:))))
        XCTAssertTrue(invoked.isEmpty)
    }

    func testContactMessagingURLRejectsNonWebSchemes() {
        XCTAssertEqual(ContactMessagingURL.web("example.com")?.absoluteString, "https://example.com")
        XCTAssertEqual(ContactMessagingURL.web("https://example.com/a")?.absoluteString, "https://example.com/a")
        XCTAssertNil(ContactMessagingURL.web("file:///etc/hosts.txt"))
        XCTAssertNil(ContactMessagingURL.web("spiti://open.md"))
        XCTAssertNil(ContactMessagingURL.web("mailto:alice@example.com"))
        XCTAssertNil(ContactMessagingURL.web("tel:+15551234567"))
        XCTAssertNil(ContactMessagingURL.web("javascript:alert(1)"))
    }

    func testWebPaneRetryAndEffectiveURLUseFailedURL() {
        let startURL = URL(string: "https://example.com/start")!
        let failedURL = URL(string: "https://broken.invalid/article")!
        let session = WebPaneSession(paneID: UUID(), initialURL: startURL)
        session.loadError = WebPaneLoadError(url: failedURL, message: "Offline")

        XCTAssertEqual(session.effectiveURL, failedURL)
        session.retry()
        XCTAssertEqual(session.currentURL, failedURL)
        XCTAssertNil(session.loadError)
    }

    func testWebPaneUIDelegateSupportsLinkContextMenu() {
        let session = WebPaneSession(paneID: UUID(), initialURL: URL(string: "https://example.com")!)
        XCTAssertTrue(
            session.responds(to: #selector(WKUIDelegate.webView(_:contextMenuConfigurationForElement:completionHandler:))),
            "WebPaneSession must implement WKUIDelegate link context menu"
        )
    }

    func testRuntimeHierarchyWebLocationBarMountsNativeUITextFieldAndNavigatesOnReturn() {
        let initialURL = URL(string: "https://example.com")!
        let session = WebPaneSession(paneID: UUID(), initialURL: initialURL)
        var metadataUpdates: [(URL, String?)] = []
        session.onMetadataChange = { url, title in
            metadataUpdates.append((url, title))
        }
        var submittedURLs: [URL] = []

        let bar = WorkspaceWebLocationBar(
            session: session,
            width: 360,
            onFocusPane: {},
            onSubmitURL: { nextURL in
                submittedURLs.append(nextURL)
                session.navigateToUserInput(nextURL)
            }
        )
        let host = mountInLiveWindow(bar)
        guard let field = descendants(of: host.view, matching: WebLocationTextField.self).first else {
            return XCTFail("Expected live native WebLocationTextField in WorkspaceWebLocationBar")
        }
        XCTAssertEqual(field.accessibilityIdentifier, "web-pane-location-bar")
        XCTAssertEqual(field.text, initialURL.absoluteString)

        // Invalid input is rejected without navigating
        field.text = "javascript:alert(1)"
        XCTAssertFalse(field.textFieldShouldReturn(field))
        XCTAssertTrue(submittedURLs.isEmpty)
        XCTAssertEqual(session.currentURL, initialURL)

        // Valid bare host is normalized to https:// and navigates the session
        field.text = "docs.apple.com/swift"
        XCTAssertTrue(field.textFieldShouldReturn(field))
        XCTAssertEqual(submittedURLs.last?.absoluteString, "https://docs.apple.com/swift")
        XCTAssertEqual(session.currentURL.absoluteString, "https://docs.apple.com/swift")
        XCTAssertEqual(metadataUpdates.last?.0.absoluteString, "https://docs.apple.com/swift")
        session.stopAndRelease()
    }

    func testRuntimeHierarchySinglePaneWebViewOmitsDuplicateEmbeddedToolbar() {
        let paneID = UUID()
        let url = URL(string: "https://example.com")!
        let session = WebPaneSession(paneID: paneID, initialURL: url, initialTitle: "Example")

        let view = WorkspaceWebPaneView(
            paneID: paneID,
            url: url,
            initialTitle: "Example",
            isActive: true,
            isMultiPane: false,
            canGoBackInPaneHistory: false,
            canGoForwardInPaneHistory: false,
            session: session,
            onGoBackPaneHistory: {},
            onGoForwardPaneHistory: {},
            onOpenExternalBrowser: { _ in },
            onOpenWebLink: { _, _ in },
            onClosePane: nil,
            onFocusPane: {},
            onMetadataChange: { _, _ in }
        )

        let host = mountInLiveWindow(view)
        XCTAssertEqual(descendants(of: host.view, matching: WKWebView.self).count, 1)
        XCTAssertTrue(
            descendants(of: host.view, matching: WebPaneToolbarContainerView.self).isEmpty,
            "Single-pane browser mode should not render a duplicate embedded pane toolbar"
        )

        session.webView.stopLoading()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        session.isLoading = true
        session.estimatedProgress = 0.5
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        XCTAssertEqual(descendants(of: host.view, matching: UIProgressView.self).count, 1)
        session.stopAndRelease()
    }

    func testBlankBrowserTabLifecycleAndLocationBar() throws {
        XCTAssertNil(WorkspacePath.webURL(from: WorkspacePath.blankBrowserURLString))
        XCTAssertEqual(
            WorkspacePath.browserPaneURL(from: WorkspacePath.blankBrowserURLString),
            WorkspacePath.blankBrowserURL
        )

        let controller = WorkspaceLayoutController(initialSelection: .note(path: "home.md"))
        controller.createTab(opening: .pluginPane(BrowserURLUtils.makeDescriptor(url: BrowserPanePayload.blankURL)))
        XCTAssertTrue(controller.activeSelection.isPluginPane)

        let paneID = controller.activePaneID
        let session = WebPaneSession(paneID: paneID, initialURL: WorkspacePath.blankBrowserURL)
        XCTAssertTrue(session.isBlank)
        XCTAssertEqual(session.locationBarText, "")
        XCTAssertEqual(session.focusLocationBarToken, 1)

        // Blank session does not start a network load for about:blank
        session.loadInitialIfNeeded()
        XCTAssertNil(session.webView.url)

        // Location bar displays empty string (placeholder) instead of about:blank
        let locationBar = WorkspaceWebLocationBar(
            session: session,
            width: 360,
            onFocusPane: {},
            onSubmitURL: { nextURL in
                session.navigateToUserInput(nextURL)
            }
        )
        let barHost = mountInLiveWindow(locationBar)
        let fields = descendants(of: barHost.view, matching: WebLocationTextField.self)
        XCTAssertEqual(fields.count, 1)
        XCTAssertEqual(fields[0].text ?? "", "")

        // Blank pane renders empty state rather than an empty WKWebView
        let paneView = WorkspaceWebPaneView(
            paneID: paneID,
            url: WorkspacePath.blankBrowserURL,
            initialTitle: nil,
            isActive: true,
            isMultiPane: false,
            canGoBackInPaneHistory: false,
            canGoForwardInPaneHistory: false,
            session: session,
            onGoBackPaneHistory: {},
            onGoForwardPaneHistory: {},
            onOpenExternalBrowser: { _ in },
            onOpenWebLink: { _, _ in },
            onClosePane: nil,
            onFocusPane: {},
            onMetadataChange: { updatedURL, updatedTitle in
                if let json = try? PaneCodec.encode(BrowserPanePayload(url: updatedURL.absoluteString)) {
                    controller.updatePluginPanePayload(id: paneID, payloadJSON: json)
                }
                controller.updatePluginPane(id: paneID, title: updatedTitle)
            }
        )
        let paneHost = mountInLiveWindow(paneView)
        XCTAssertTrue(descendants(of: paneHost.view, matching: WKWebView.self).isEmpty)

        // Navigating to a real URL exits blank mode and updates layout state
        let targetURL = URL(string: "https://example.com")!
        session.navigateToUserInput(targetURL)
        XCTAssertFalse(session.isBlank)
        XCTAssertEqual(session.locationBarText, "https://example.com")
        let updatedDesc = try XCTUnwrap(controller.activeSelection.pluginPaneDescriptor)
        let decodedPayload = try PaneCodec.decode(BrowserPanePayload.self, from: updatedDesc.payloadJSON)
        XCTAssertEqual(decodedPayload.url, "https://example.com")
        session.stopAndRelease()
    }

    #endif

    // MARK: - Cross-Platform Web Session, Pool, and iOS/iPad Browser Tests

    func testBrowserCommandsAreCrossPlatformInRegistry() {
        let openCommand = Spiti.CommandRegistry.definition(for: .command(id: CommandID.openURI))
        XCTAssertEqual(openCommand?.title, "Open")
        XCTAssertEqual(openCommand?.isMacOnly, false)
        XCTAssertNil(Spiti.CommandRegistry.builtInsByID["tabs.new-browser"])
        XCTAssertNil(Spiti.CommandRegistry.builtInsByID["window.open-in-new"])

        let focusBar = Spiti.CommandRegistry.definition(for: .command(id: CommandID.focusLocationBar))
        XCTAssertEqual(focusBar?.isMacOnly, false)
        XCTAssertNotNil(focusBar?.defaultBinding(isMac: true))
        XCTAssertNotNil(focusBar?.defaultBinding(isMac: false))
    }

    func testWebViewPoolEnforcesPlatformSessionLimitAndEvictsLRU() {
        let pool = WorkspaceWebViewPool(maxCachedSessions: 2)
        let id1 = UUID()
        let id2 = UUID()
        let id3 = UUID()
        let url = URL(string: "https://example.com")!

        _ = pool.session(for: id1, initialURL: url, protectedPaneIDs: [id1])
        _ = pool.session(for: id2, initialURL: url, protectedPaneIDs: [id2])
        XCTAssertEqual(pool.entries.count, 2)

        // Adding a 3rd session discards oldest unprotected session (id1)
        _ = pool.session(for: id3, initialURL: url, protectedPaneIDs: [id3])
        XCTAssertEqual(pool.entries.count, 2)
        XCTAssertNil(pool.existingSession(for: id1))
        XCTAssertNotNil(pool.existingSession(for: id2))
        XCTAssertNotNil(pool.existingSession(for: id3))

        pool.evictAll()
        XCTAssertTrue(pool.entries.isEmpty)
    }

    #if !targetEnvironment(macCatalyst)
    func testIOSNavigationPolicyBlocksFileAndAllowsHTTPAndExternalSchemes() {
        let httpsURL = URL(string: "https://example.com/article")!
        let fileURL = URL(string: "file:///etc/passwd")!
        let mailURL = URL(string: "mailto:family@example.com")!
        let spitiURL = URL(string: "spiti://note/home")!
        let jsURL = URL(string: "javascript:alert(1)")!

        XCTAssertEqual(
            WebPaneNavigationPolicy.classify(url: httpsURL, navigationType: .linkActivated, modifierFlags: []),
            .allow
        )
        XCTAssertEqual(
            WebPaneNavigationPolicy.classify(url: fileURL, navigationType: .linkActivated, modifierFlags: []),
            .cancel
        )
        XCTAssertEqual(
            WebPaneNavigationPolicy.classify(url: mailURL, navigationType: .linkActivated, modifierFlags: []),
            .openExternalScheme(mailURL)
        )
        XCTAssertEqual(
            WebPaneNavigationPolicy.classify(url: spitiURL, navigationType: .linkActivated, modifierFlags: []),
            .openExternalScheme(spitiURL)
        )
        XCTAssertEqual(
            WebPaneNavigationPolicy.classify(url: jsURL, navigationType: .linkActivated, modifierFlags: []),
            .cancel
        )
        XCTAssertEqual(WorkspaceWebViewPool.maxCachedSessions, 2)
    }

    func testStandaloneIOSBrowserMountsNativeLocationFieldAndWebView() throws {
        let host = ExtensionHost()
        host.register(BrowserModule())
        let paneID = UUID()
        let url = URL(string: "https://example.com")!
        let descriptor = BrowserURLUtils.makeDescriptor(url: url)
        let paneView = try XCTUnwrap(host.panes.makeView(
            descriptor: descriptor,
            rawContext: RawPaneContext(paneID: paneID, isActive: true)
        ))
        let view = NavigationStack { paneView }

        let hosted = mountInLiveWindow(view)
        XCTAssertEqual(descendants(of: hosted.view, matching: WebLocationTextField.self).count, 1)
        XCTAssertEqual(descendants(of: hosted.view, matching: WKWebView.self).count, 1)
        host.processResources.teardownAll()
    }
    #endif

    // MARK: - Webpage Tab Favicon Store & Rendering Tests

    func testFaviconOriginKeyAndCandidateRanking() {
        XCTAssertEqual(
            WebFaviconStore.originKey(for: URL(string: "HTTPS://GitHub.com:443/pablof7z/spiti")!),
            "https://github.com"
        )
        XCTAssertEqual(
            WebFaviconStore.originKey(for: URL(string: "http://localhost:3000/dashboard")!),
            "http://localhost:3000"
        )
        XCTAssertNil(WebFaviconStore.originKey(for: URL(string: WorkspacePath.blankBrowserURLString)!))

        let pageURL = URL(string: "https://example.com/docs/intro")!
        let candidates: [WebFaviconCandidate] = [
            WebFaviconCandidate(
                url: URL(string: "https://example.com/icon.svg")!,
                rel: "icon",
                mimeType: "image/svg+xml",
                sizes: "any"
            ),
            WebFaviconCandidate(
                url: URL(string: "https://example.com/apple-touch-icon.png")!,
                rel: "apple-touch-icon",
                mimeType: "image/png",
                sizes: "180x180"
            ),
            WebFaviconCandidate(
                url: URL(string: "https://example.com/favicon-32.png")!,
                rel: "icon",
                mimeType: "image/png",
                sizes: "32x32"
            ),
            WebFaviconCandidate(
                url: URL(string: "https://example.com/favicon-16.ico")!,
                rel: "shortcut icon",
                mimeType: "image/x-icon",
                sizes: "16x16"
            ),
        ]

        let ranked = WebFaviconStore.rankedCandidateURLs(pageURL: pageURL, discovered: candidates)
        XCTAssertEqual(
            ranked.map(\.absoluteString),
            [
                "https://example.com/favicon-32.png",
                "https://example.com/favicon-16.ico",
                "https://example.com/apple-touch-icon.png",
                "https://example.com/favicon.ico",
            ]
        )
    }

    func testFaviconStoreLoadsFallbackOverridesPerPageAndPersistsToDisk() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-favicon-test-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let defaultPNG = makeSolidPNGData(color: .systemBlue, size: CGSize(width: 32, height: 32))
        let docsPNG = makeSolidPNGData(color: .systemGreen, size: CGSize(width: 128, height: 128))
        let requestedURLs = LockedURLArray()

        let store = WebFaviconStore(
            fetcher: { url in
                requestedURLs.append(url)
                if url.absoluteString == "https://example.com/favicon.ico" {
                    return defaultPNG
                }
                if url.absoluteString == "https://example.com/docs-icon.png" {
                    return docsPNG
                }
                return nil
            },
            diskCacheDirectory: tempDir
        )

        let homeURL = URL(string: "https://example.com/")!
        let docsURL = URL(string: "https://example.com/docs")!

        // Blank browser tab never resolves or fetches a favicon.
        XCTAssertNil(store.favicon(for: URL(string: WorkspacePath.blankBrowserURLString)!))

        // Initial lookup misses and kicks off background fallback load.
        XCTAssertNil(store.favicon(for: homeURL))
        try await waitUntil { store.favicon(for: homeURL) != nil }
        let initialFavicon = try XCTUnwrap(store.favicon(for: homeURL))
        XCTAssertTrue(initialFavicon.cacheKey.contains("https://example.com/favicon.ico"))
        XCTAssertEqual(store.revision, 1)

        // Discovered page-specific <link rel="icon"> overrides the icon for /docs and downscales to <= 64px.
        store.refreshFavicon(
            for: docsURL,
            discoveredCandidates: [
                WebFaviconCandidate(
                    url: URL(string: "https://example.com/docs-icon.png")!,
                    rel: "icon",
                    mimeType: "image/png",
                    sizes: "128x128"
                )
            ]
        )
        try await waitUntil {
            store.favicon(for: docsURL)?.cacheKey.contains("docs-icon.png") == true
        }
        let docsFavicon = try XCTUnwrap(store.favicon(for: docsURL))
        let cg = try XCTUnwrap(docsFavicon.image.cgImage)
        XCTAssertLessThanOrEqual(max(cg.width, cg.height), 64)

        // Wait briefly for detached disk write, then verify a fresh store loads from disk without network.
        try await Task.sleep(for: .milliseconds(150))
        let networkCallsForColdStore = LockedURLArray()
        let coldStore = WebFaviconStore(
            fetcher: { url in
                networkCallsForColdStore.append(url)
                return nil
            },
            diskCacheDirectory: tempDir
        )
        XCTAssertNil(coldStore.favicon(for: homeURL))
        try await waitUntil { coldStore.favicon(for: homeURL) != nil }
        XCTAssertEqual(networkCallsForColdStore.snapshot(), [])
    }

    func testFaviconDataURLDecodingSkipsSVGAndDecodesPNG() throws {
        let pngData = makeSolidPNGData(color: .systemRed, size: CGSize(width: 24, height: 24))
        let pngURL = try XCTUnwrap(URL(string: "data:image/png;base64,\(pngData.base64EncodedString())"))
        let decoded = try XCTUnwrap(WebFaviconStore.decodeDataURL(pngURL))
        XCTAssertNotNil(WebFaviconStore.decodeFaviconImage(from: decoded))

        let svgURL = try XCTUnwrap(URL(string: "data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg'/>"))
        XCTAssertNil(WebFaviconStore.decodeDataURL(svgURL))
    }

    func testWorkspaceTabCellDisplaysFaviconImageWhenProvided() throws {
        let pngData = makeSolidPNGData(color: .systemOrange, size: CGSize(width: 32, height: 32))
        let faviconImage = try XCTUnwrap(WebFaviconStore.decodeFaviconImage(from: pngData))

        let items = [
            WorkspaceTabStripItem(
                id: UUID(),
                title: "Example",
                systemImage: "globe",
                iconImage: faviconImage,
                iconCacheKey: "favicon:https://example.com:https://example.com/favicon.ico",
                isActive: true
            ),
            WorkspaceTabStripItem(
                id: UUID(),
                title: "Blank",
                systemImage: "globe",
                iconImage: nil,
                iconCacheKey: nil,
                isActive: false
            ),
        ]

        let view = WorkspaceTabStripView(
            items: items,
            onSelectTab: { _ in },
            onCloseTab: { _ in },
            onCloseOtherTabs: { _ in }
        )
        let host = mountInLiveWindow(view)
        let cells = descendants(of: host.view, matching: WorkspaceTabCollectionViewCell.self)
        XCTAssertEqual(cells.count, 2)

        let faviconCell = try XCTUnwrap(cells.first { $0.accessibilityLabel == "Example" })
        let iconViews = descendants(of: faviconCell, matching: UIImageView.self)
        XCTAssertTrue(iconViews.contains { $0.image === faviconImage && !$0.isHidden })
    }

    #if targetEnvironment(macCatalyst)
    func testMacWorkspaceTabStripBarUpdatesWebTabCellWhenFaviconLoadsAsync() async throws {
        let pngData = makeSolidPNGData(color: .systemPurple, size: CGSize(width: 32, height: 32))
        let dataURL = try XCTUnwrap(URL(string: "data:image/png;base64,\(pngData.base64EncodedString())"))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-tab-bar-test-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: tempDir)
        }
        let store = try WorkspaceStore(rootDirectory: tempDir)
        let faviconStore = try XCTUnwrap(
            store.pluginHost.extensionHost.processResources.existingResource(WebFaviconStore.self)
        )

        let controller = WorkspaceLayoutController(initialSelection: .note(path: "home.md"))
        let url = URL(string: "https://example.com/tab-strip-test-\(UUID().uuidString)")!
        controller.createTab(opening: .pluginPane(BrowserURLUtils.makeDescriptor(url: url)))

        let bar = MacWorkspaceTabStripBar(
            controller: controller,
            store: store,
            onOpenInNewWindow: nil
        )
        let host = mountInLiveWindow(bar.frame(width: 600, height: 40))

        faviconStore.refreshFavicon(
            for: url,
            discoveredCandidates: [
                WebFaviconCandidate(url: dataURL, rel: "icon", mimeType: "image/png", sizes: "32x32")
            ]
        )

        try await waitUntil {
            guard let expected = faviconStore.favicon(for: url)?.image else {
                return false
            }
            host.view.layoutIfNeeded()
            let cells = self.descendants(of: host.view, matching: WorkspaceTabCollectionViewCell.self)
            return cells.contains { cell in
                self.descendants(of: cell, matching: UIImageView.self).contains { $0.image === expected && !$0.isHidden }
            }
        }
    }
    #endif

    private func makeSolidPNGData(color: UIColor, size: CGSize) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.pngData { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - Live Window Helpers

    private func mountInLiveWindow<V: View>(_ view: V) -> UIHostingController<V> {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        addTeardownBlock {
            window.isHidden = true
            window.rootViewController = nil
        }
        return host
    }

    private func descendants<T: UIView>(of root: UIView, matching type: T.Type) -> [T] {
        var result: [T] = []
        if let match = root as? T {
            result.append(match)
        }
        for subview in root.subviews {
            result.append(contentsOf: descendants(of: subview, matching: type))
        }
        return result
    }

    private func hasDescendant(in root: UIView, predicate: (UIView) -> Bool) -> Bool {
        if predicate(root) { return true }
        return root.subviews.contains { hasDescendant(in: $0, predicate: predicate) }
    }
}

private final class LockedURLArray: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        values.append(url)
        lock.unlock()
    }

    func snapshot() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

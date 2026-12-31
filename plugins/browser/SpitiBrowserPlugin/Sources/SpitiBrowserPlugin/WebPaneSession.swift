import Combine
import Foundation
import SpitiExtensionPoints
#if canImport(UIKit)
import UIKit
import WebKit
#endif

public struct WebPaneLoadError: Equatable, Sendable {
    public let url: URL
    public let message: String

    public init(url: URL, message: String) {
        self.url = url
        self.message = message
    }
}

public enum WebPaneNavigationDecision: Equatable, Sendable {
    case allow
    case cancel
    case openWeb(URL, Disposition)
    case openExternalScheme(URL)
}

#if canImport(UIKit)
public enum WebPaneNavigationPolicy {
    public static let allowedExternalSchemes: Set<String> = [
        "mailto",
        "tel",
        "sms",
        "spiti",
        "household-member",
    ]

    public static func resolveLinkDisposition(modifierFlags: UIKeyModifierFlags) -> Disposition {
        #if targetEnvironment(macCatalyst)
        let cmd = modifierFlags.contains(.command)
        let shift = modifierFlags.contains(.shift)
        let opt = modifierFlags.contains(.alternate)
        if cmd && opt { return .newWindow }
        if cmd && shift { return .newTab }
        if cmd { return .backgroundTab }
        if shift { return .splitRight }
        if opt { return .externalApp }
        return .currentPane
        #else
        return .currentPane
        #endif
    }

    public static func classify(
        url: URL,
        navigationType: WKNavigationType,
        modifierFlags: UIKeyModifierFlags,
        isMainFrame: Bool = true
    ) -> WebPaneNavigationDecision {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "file" {
            return .cancel
        }
        if scheme == "http" || scheme == "https" {
            guard BrowserURLUtils.webURL(from: url.absoluteString) != nil else {
                return .cancel
            }
            if navigationType == .linkActivated {
                #if targetEnvironment(macCatalyst)
                let resolved = resolveLinkDisposition(modifierFlags: modifierFlags)
                if resolved != .currentPane {
                    return .openWeb(url, resolved)
                }
                #endif
            }
            return .allow
        }
        if allowedExternalSchemes.contains(scheme) {
            return .openExternalScheme(url)
        }
        if !isMainFrame && (scheme == "about" || scheme == "data" || scheme == "blob") {
            return .allow
        }
        return .cancel
    }
}

@MainActor
public final class WebPaneSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, UIGestureRecognizerDelegate {
    public let paneID: UUID
    public let webView: WKWebView

    @Published public private(set) var currentURL: URL
    @Published public private(set) var title: String?
    @Published public var canGoBack: Bool = false {
        didSet {
            if oldValue != canGoBack {
                onNavigationStateChange?()
            }
        }
    }
    @Published public var canGoForward: Bool = false {
        didSet {
            if oldValue != canGoForward {
                onNavigationStateChange?()
            }
        }
    }
    @Published public var isLoading: Bool = false
    @Published public var estimatedProgress: Double = 0
    @Published public var loadError: WebPaneLoadError?
    @Published public private(set) var focusLocationBarToken: Int = 0

    public var onMetadataChange: ((URL, String?) -> Void)?
    public var onNavigationStateChange: (() -> Void)?
    public var onOpenWebLink: ((URL, Disposition) -> Void)?
    public var onOpenExternalURL: ((URL) -> Void)?
    public var onFocusPane: (() -> Void)?
    public var onHoverURL: ((String?) -> Void)?

    private weak var faviconStore: WebFaviconStore?
    #if targetEnvironment(macCatalyst)
    private static let linkHoverMessageName = "spitiLinkHover"
    public static let linkHoverUserScriptSource = """
    (function() {
      if (window.__spitiLinkHoverInstalled) return;
      window.__spitiLinkHoverInstalled = true;
      var lastHref = null;
      function emit(href) {
        if (href === lastHref) return;
        lastHref = href;
        try { window.webkit.messageHandlers.spitiLinkHover.postMessage(href); } catch (_) {}
      }
      function anchorFor(node) {
        while (node && node.nodeType === 1) {
          if (node.tagName === 'A' && node.href) return node;
          node = node.parentElement;
        }
        return null;
      }
      document.addEventListener('mouseover', function(e) {
        var a = anchorFor(e.target);
        emit(a ? a.href : null);
      }, true);
      document.addEventListener('mouseout', function(e) {
        if (!e.relatedTarget || !anchorFor(e.relatedTarget)) emit(null);
      }, true);
      document.addEventListener('focusin', function(e) {
        var a = anchorFor(e.target);
        if (a) emit(a.href);
      }, true);
      document.addEventListener('focusout', function() { emit(null); }, true);
    })();
    """
    #endif

    private var hasStartedInitialLoad = false
    private var observations: [NSKeyValueObservation] = []

    public init(
        paneID: UUID,
        initialURL: URL,
        initialTitle: String? = nil,
        faviconStore: WebFaviconStore? = nil
    ) {
        self.paneID = paneID
        self.currentURL = initialURL
        self.title = initialTitle
        self.faviconStore = faviconStore
        if BrowserURLUtils.isBlankURL(initialURL) {
            self.focusLocationBarToken = 1
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        #if targetEnvironment(macCatalyst)
        let hoverScript = WKUserScript(
            source: Self.linkHoverUserScriptSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(hoverScript)
        #endif
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        self.webView = webView

        super.init()

        #if targetEnvironment(macCatalyst)
        let weakHandler = WeakWebPaneScriptMessageHandler(target: self)
        webView.configuration.userContentController.add(weakHandler, name: Self.linkHoverMessageName)
        #endif

        webView.navigationDelegate = self
        webView.uiDelegate = self

        let focusTap = UITapGestureRecognizer(target: self, action: #selector(handleWebViewTap))
        focusTap.cancelsTouchesInView = false
        focusTap.delaysTouchesBegan = false
        focusTap.delaysTouchesEnded = false
        focusTap.delegate = self
        webView.addGestureRecognizer(focusTap)

        installObservers()
    }

    deinit {
        observations.forEach { $0.invalidate() }
        #if targetEnvironment(macCatalyst)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.linkHoverMessageName)
        #endif
    }

    #if targetEnvironment(macCatalyst)
    public func clearLinkHover() {
        onHoverURL?(nil)
    }

    public func handleLinkHoverMessage(_ rawHref: String?) {
        guard let rawHref,
              !rawHref.isEmpty,
              let url = URL(string: rawHref) else {
            onHoverURL?(nil)
            return
        }
        let decision = WebPaneNavigationPolicy.classify(
            url: url,
            navigationType: .linkActivated,
            modifierFlags: [],
            isMainFrame: true
        )
        switch decision {
        case .allow, .openWeb, .openExternalScheme:
            onHoverURL?(url.absoluteString)
        case .cancel:
            onHoverURL?(nil)
        }
    }
    #endif

    private func installObservers() {
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                guard let url = view.url else { return }
                let isLoading = view.isLoading
                Task { @MainActor [weak self] in
                    guard let self, let valid = BrowserURLUtils.webURL(from: url.absoluteString) else { return }
                    if self.currentURL != valid {
                        self.currentURL = valid
                        self.title = nil
                        self.onMetadataChange?(valid, nil)
                        if !isLoading {
                            self.refreshFavicon(for: valid)
                        }
                    }
                }
            },
            webView.observe(\.title, options: [.new]) { [weak self] view, _ in
                let rawTitle = view.title
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let cleaned = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let nextTitle = (cleaned?.isEmpty == false) ? cleaned : nil
                    if self.title != nextTitle {
                        self.title = nextTitle
                        self.onMetadataChange?(self.currentURL, nextTitle)
                    }
                }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                let value = view.canGoBack
                Task { @MainActor [weak self] in self?.canGoBack = value }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
                let value = view.canGoForward
                Task { @MainActor [weak self] in self?.canGoForward = value }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
                let value = view.isLoading
                Task { @MainActor [weak self] in self?.isLoading = value }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                let value = view.estimatedProgress
                Task { @MainActor [weak self] in self?.estimatedProgress = value }
            },
        ]
    }

    public func loadInitialIfNeeded() {
        guard !hasStartedInitialLoad else { return }
        hasStartedInitialLoad = true
        loadError = nil
        guard !BrowserURLUtils.isBlankURL(currentURL) else { return }
        webView.load(URLRequest(url: currentURL))
    }

    public func navigateIfNeeded(to url: URL) {
        if BrowserURLUtils.isBlankURL(url) {
            if !hasStartedInitialLoad {
                currentURL = url
                hasStartedInitialLoad = true
                loadError = nil
            }
            return
        }
        if !hasStartedInitialLoad {
            currentURL = url
            loadInitialIfNeeded()
            return
        }
        guard currentURL != url else { return }
        currentURL = url
        title = nil
        loadError = nil
        webView.load(URLRequest(url: url))
    }

    public func navigateToUserInput(_ url: URL) {
        loadError = nil
        hasStartedInitialLoad = true
        if currentURL == url {
            webView.load(URLRequest(url: url))
            return
        }
        currentURL = url
        title = nil
        onMetadataChange?(url, nil)
        webView.load(URLRequest(url: url))
    }

    public func requestFocusLocationBar() {
        focusLocationBarToken &+= 1
    }

    public var effectiveURL: URL {
        loadError?.url ?? currentURL
    }

    public var isBlank: Bool {
        BrowserURLUtils.isBlankURL(effectiveURL)
    }

    public var locationBarText: String {
        isBlank ? "" : effectiveURL.absoluteString
    }

    public func retry() {
        let targetURL = loadError?.url ?? currentURL
        guard !BrowserURLUtils.isBlankURL(targetURL) else { return }
        currentURL = targetURL
        loadError = nil
        hasStartedInitialLoad = true
        webView.load(URLRequest(url: targetURL))
    }

    public func reloadOrStop() {
        guard !isBlank else { return }
        if isLoading {
            webView.stopLoading()
        } else if loadError != nil {
            retry()
        } else {
            webView.reload()
        }
    }

    @discardableResult
    public func goBack() -> Bool {
        guard webView.canGoBack else { return false }
        loadError = nil
        webView.goBack()
        return true
    }

    @discardableResult
    public func goForward() -> Bool {
        guard webView.canGoForward else { return false }
        loadError = nil
        webView.goForward()
        return true
    }

    public func stopAndRelease() {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        observations.forEach { $0.invalidate() }
        observations.removeAll()
    }

    @objc private func handleWebViewTap() {
        onFocusPane?()
    }

    public nonisolated func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    // MARK: - WKNavigationDelegate

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let decision = WebPaneNavigationPolicy.classify(
            url: url,
            navigationType: navigationAction.navigationType,
            modifierFlags: navigationAction.modifierFlags,
            isMainFrame: isMainFrame
        )
        switch decision {
        case .allow:
            if isMainFrame {
                loadError = nil
            }
            decisionHandler(.allow)
        case .cancel:
            decisionHandler(.cancel)
        case .openWeb(let targetURL, let mode):
            onOpenWebLink?(targetURL, mode)
            decisionHandler(.cancel)
        case .openExternalScheme(let targetURL):
            onOpenExternalURL?(targetURL)
            decisionHandler(.cancel)
        }
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loadError = nil
        #if targetEnvironment(macCatalyst)
        clearLinkHover()
        #endif
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadError = nil
        if let url = webView.url, let valid = BrowserURLUtils.webURL(from: url.absoluteString) {
            currentURL = valid
            let cleaned = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            title = (cleaned?.isEmpty == false) ? cleaned : nil
            onMetadataChange?(valid, title)
            refreshFavicon(for: valid)
        }
    }

    private func refreshFavicon(for pageURL: URL) {
        guard !BrowserURLUtils.isBlankURL(pageURL), let faviconStore else { return }
        webView.evaluateJavaScript(WebFaviconStore.faviconDiscoveryScriptSource) { [weak self, weak faviconStore] result, _ in
            let candidates = WebFaviconStore.parseDiscoveryPayload(result)
            Task { @MainActor [weak self, weak faviconStore] in
                guard let self, self.currentURL == pageURL else { return }
                faviconStore?.refreshFavicon(for: pageURL, discoveredCandidates: candidates)
            }
        }
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleLoadFailure(error)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleLoadFailure(error)
    }

    private func handleLoadFailure(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            return
        }
        let failedURL = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? currentURL
        loadError = WebPaneLoadError(url: failedURL, message: error.localizedDescription)
    }

    // MARK: - WKUIDelegate

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let url = navigationAction.request.url else {
            return nil
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "file" {
            return nil
        }
        if WebPaneNavigationPolicy.allowedExternalSchemes.contains(scheme) {
            onOpenExternalURL?(url)
            return nil
        }
        guard let valid = BrowserURLUtils.webURL(from: url.absoluteString) else {
            return nil
        }
        #if targetEnvironment(macCatalyst)
        let resolved = WebPaneNavigationPolicy.resolveLinkDisposition(modifierFlags: navigationAction.modifierFlags)
        let disposition: Disposition = resolved == .currentPane ? .newTab : resolved
        #else
        let disposition: Disposition = .newTab
        #endif
        onOpenWebLink?(valid, disposition)
        return nil
    }

    public func webView(
        _ webView: WKWebView,
        contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
        completionHandler: @escaping (UIContextMenuConfiguration?) -> Void
    ) {
        guard let linkURL = elementInfo.linkURL,
              let valid = BrowserURLUtils.webURL(from: linkURL.absoluteString) else {
            completionHandler(nil)
            return
        }
        let config = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggestedActions in
            let webActions = Self.makeDispositionActions { disposition in
                self?.onOpenWebLink?(valid, disposition)
            }
            return UIMenu(children: [UIMenu(options: .displayInline, children: webActions)] + suggestedActions)
        }
        completionHandler(config)
    }

    static func makeDispositionActions(handler: @escaping (Disposition) -> Void) -> [UIAction] {
        #if targetEnvironment(macCatalyst)
        return [
            UIAction(title: "Open in Split Right", image: UIImage(systemName: "rectangle.righthalf.inset.filled")) { _ in
                handler(.splitRight)
            },
            UIAction(title: "Open in Split Below", image: UIImage(systemName: "rectangle.bottomhalf.inset.filled")) { _ in
                handler(.splitDown)
            },
            UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.rectangle.on.rectangle")) { _ in
                handler(.newTab)
            },
            UIAction(title: "Open in New Window", image: UIImage(systemName: "macwindow.badge.plus")) { _ in
                handler(.newWindow)
            },
            UIAction(title: "Open in Default Browser", image: UIImage(systemName: "safari")) { _ in
                handler(.externalApp)
            },
        ]
        #else
        return [
            UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.rectangle.on.rectangle")) { _ in
                handler(.newTab)
            },
            UIAction(title: "Open in Default Browser", image: UIImage(systemName: "safari")) { _ in
                handler(.externalApp)
            },
        ]
        #endif
    }
}

#if targetEnvironment(macCatalyst)
private final class WeakWebPaneScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WebPaneSession?

    init(target: WebPaneSession) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let href = message.body as? String
        Task { @MainActor [weak target] in
            target?.handleLinkHoverMessage(href)
        }
    }
}
#endif
#endif

/// Process-scoped bounded LRU pool of live `WebPaneSession` instances owned by `ModuleProcessResources`.
@MainActor
public final class WorkspaceWebViewPool: ObservableObject {
    #if targetEnvironment(macCatalyst) || os(macOS)
    public nonisolated static let maxCachedSessions = 8
    #else
    public nonisolated static let maxCachedSessions = 2
    #endif

    public let sessionLimit: Int
    @Published public private(set) var navigationRevision: Int = 0
    private var navigationObservers: [UUID: @MainActor () -> Void] = [:]

    @discardableResult
    public func addNavigationObserver(_ observer: @escaping @MainActor () -> Void) -> UUID {
        let token = UUID()
        navigationObservers[token] = observer
        return token
    }

    public func removeNavigationObserver(_ token: UUID) {
        navigationObservers.removeValue(forKey: token)
    }

    private func notifyNavigationObservers() {
        navigationRevision &+= 1
        for observer in navigationObservers.values {
            observer()
        }
    }

    #if canImport(UIKit)
    public private(set) var entries: [UUID: WebPaneSession] = [:]
    #else
    public private(set) var entries: [UUID: URL] = [:]
    #endif
    public private(set) var accessOrder: [UUID] = []

    public init(maxCachedSessions: Int = WorkspaceWebViewPool.maxCachedSessions) {
        self.sessionLimit = max(1, maxCachedSessions)
    }

    #if canImport(UIKit)
    public func existingSession(for paneID: UUID) -> WebPaneSession? {
        entries[paneID]
    }

    public func session(
        for paneID: UUID,
        initialURL: URL,
        initialTitle: String? = nil,
        faviconStore: WebFaviconStore? = nil,
        protectedPaneIDs: Set<UUID> = []
    ) -> WebPaneSession {
        if let existing = entries[paneID] {
            touch(paneID)
            return existing
        }
        let created = WebPaneSession(
            paneID: paneID,
            initialURL: initialURL,
            initialTitle: initialTitle,
            faviconStore: faviconStore
        )
        created.onNavigationStateChange = { [weak self] in
            self?.notifyNavigationObservers()
        }
        entries[paneID] = created
        touch(paneID)
        evictIfNeeded(protectedPaneIDs: protectedPaneIDs.union([paneID]))
        notifyNavigationObservers()
        return created
    }
    #else
    public func registerSession(for paneID: UUID, url: URL, protectedPaneIDs: Set<UUID> = []) {
        entries[paneID] = url
        touch(paneID)
        evictIfNeeded(protectedPaneIDs: protectedPaneIDs.union([paneID]))
        notifyNavigationObservers()
    }
    #endif

    public func evict(paneIDs: [UUID]) {
        guard !paneIDs.isEmpty else { return }
        let evictedSet = Set(paneIDs)
        for paneID in evictedSet {
            #if canImport(UIKit)
            if let session = entries.removeValue(forKey: paneID) {
                session.stopAndRelease()
            }
            #else
            entries.removeValue(forKey: paneID)
            #endif
        }
        accessOrder.removeAll { evictedSet.contains($0) }
    }

    public func evictAll() {
        #if canImport(UIKit)
        for session in entries.values {
            session.stopAndRelease()
        }
        #endif
        entries.removeAll()
        accessOrder.removeAll()
    }

    private func touch(_ paneID: UUID) {
        accessOrder.removeAll { $0 == paneID }
        accessOrder.append(paneID)
    }

    private func evictIfNeeded(protectedPaneIDs: Set<UUID>) {
        guard entries.count > sessionLimit else { return }
        let overflow = entries.count - sessionLimit
        let victims = Array(accessOrder.lazy.filter { !protectedPaneIDs.contains($0) }.prefix(overflow))
        evict(paneIDs: victims)
    }
}

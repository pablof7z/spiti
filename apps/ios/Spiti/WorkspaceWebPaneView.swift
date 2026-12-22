import Combine
import SwiftUI
import UIKit
import WebKit

struct WebPaneLoadError: Equatable {
    let url: URL
    let message: String
}

enum WebPaneNavigationDecision: Equatable {
    case allow
    case cancel
    case openWeb(URL, OpenDisposition)
    case openExternalScheme(URL)
}

enum WebPaneNavigationPolicy {
    static let allowedExternalSchemes: Set<String> = [
        "mailto",
        "tel",
        "sms",
        "spiti",
        "household-member",
    ]

    static func classify(
        url: URL,
        navigationType: WKNavigationType,
        modifierFlags: UIKeyModifierFlags,
        fallbackModifiers: NavigationModifiers = [],
        modifierMap: NavigationModifierMap = .defaults,
        isMainFrame: Bool = true
    ) -> WebPaneNavigationDecision {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "file" {
            return .cancel
        }
        if scheme == "http" || scheme == "https" {
            guard WorkspacePath.webURL(from: url.absoluteString) != nil else {
                return .cancel
            }
            if navigationType == .linkActivated {
                #if targetEnvironment(macCatalyst)
                var effectiveModifiers = NavigationModifiers(uiKeyModifierFlags: modifierFlags)
                effectiveModifiers.formUnion(fallbackModifiers)
                let disposition = WorkspaceNavigationPolicy.resolve(
                    selection: .web(url: url.absoluteString),
                    surface: .webPane,
                    modifiers: effectiveModifiers,
                    modifierMap: modifierMap
                )
                if disposition != .currentPane {
                    return .openWeb(url, disposition)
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
final class WebPaneSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, UIGestureRecognizerDelegate {
    let paneID: UUID
    let webView: WKWebView

    @Published private(set) var currentURL: URL
    @Published private(set) var title: String?
    @Published var canGoBack: Bool = false {
        didSet {
            if oldValue != canGoBack {
                onNavigationStateChange?()
            }
        }
    }
    @Published var canGoForward: Bool = false {
        didSet {
            if oldValue != canGoForward {
                onNavigationStateChange?()
            }
        }
    }
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0
    @Published var loadError: WebPaneLoadError?
    @Published private(set) var focusLocationBarToken: Int = 0

    var onMetadataChange: ((URL, String?) -> Void)?
    var onNavigationStateChange: (() -> Void)?
    var onOpenWebLink: ((URL, OpenDisposition) -> Void)?
    var onOpenExternalURL: ((URL) -> Void)?
    var onFocusPane: (() -> Void)?
    #if targetEnvironment(macCatalyst)
    weak var hoverPreview: NavigationHoverPreviewController?
    private var activeHoverLinkID: String?
    private static let linkHoverMessageName = "spitiLinkHover"
    static let linkHoverUserScriptSource = """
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

    init(paneID: UUID, initialURL: URL, initialTitle: String? = nil) {
        self.paneID = paneID
        self.currentURL = initialURL
        self.title = initialTitle
        if WorkspacePath.isBlankBrowserURL(initialURL) {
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
    func clearLinkHover() {
        guard let id = activeHoverLinkID else { return }
        activeHoverLinkID = nil
        hoverPreview?.endHover(id: id)
    }

    func handleLinkHoverMessage(_ rawHref: String?) {
        guard let rawHref,
              !rawHref.isEmpty,
              let url = URL(string: rawHref) else {
            clearLinkHover()
            return
        }
        let decision = WebPaneNavigationPolicy.classify(
            url: url,
            navigationType: .linkActivated,
            modifierFlags: [],
            isMainFrame: true
        )
        switch decision {
        case .allow, .openWeb:
            let hoverID = "web-pane-link-\(paneID)-\(url.absoluteString)"
            activeHoverLinkID = hoverID
            hoverPreview?.beginHover(
                .webURL(id: hoverID, url: url, surface: .webPane, visibility: .always)
            )
        case .openExternalScheme(let externalURL):
            let hoverID = "web-pane-ext-\(paneID)-\(externalURL.absoluteString)"
            activeHoverLinkID = hoverID
            hoverPreview?.beginHover(
                .externalURL(id: hoverID, url: externalURL, surface: .webPane, visibility: .always)
            )
        case .cancel:
            clearLinkHover()
        }
    }
    #endif

    private func installObservers() {
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                guard let url = view.url else { return }
                let isLoading = view.isLoading
                Task { @MainActor [weak self] in
                    guard let self, let valid = WorkspacePath.webURL(from: url.absoluteString) else { return }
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

    func loadInitialIfNeeded() {
        guard !hasStartedInitialLoad else { return }
        hasStartedInitialLoad = true
        loadError = nil
        guard !WorkspacePath.isBlankBrowserURL(currentURL) else { return }
        webView.load(URLRequest(url: currentURL))
    }

    func navigateIfNeeded(to url: URL) {
        if WorkspacePath.isBlankBrowserURL(url) {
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

    func navigateToUserInput(_ url: URL) {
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

    func requestFocusLocationBar() {
        focusLocationBarToken &+= 1
    }

    var effectiveURL: URL {
        loadError?.url ?? currentURL
    }

    var isBlank: Bool {
        WorkspacePath.isBlankBrowserURL(effectiveURL)
    }

    var locationBarText: String {
        isBlank ? "" : effectiveURL.absoluteString
    }

    func retry() {
        let targetURL = loadError?.url ?? currentURL
        guard !WorkspacePath.isBlankBrowserURL(targetURL) else { return }
        currentURL = targetURL
        loadError = nil
        hasStartedInitialLoad = true
        webView.load(URLRequest(url: targetURL))
    }

    func reloadOrStop() {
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
    func goBack() -> Bool {
        guard webView.canGoBack else { return false }
        loadError = nil
        webView.goBack()
        return true
    }

    @discardableResult
    func goForward() -> Bool {
        guard webView.canGoForward else { return false }
        loadError = nil
        webView.goForward()
        return true
    }

    func stopAndRelease() {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        observations.forEach { $0.invalidate() }
        observations.removeAll()
    }

    @objc private func handleWebViewTap() {
        onFocusPane?()
    }

    nonisolated func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        #if targetEnvironment(macCatalyst)
        let fallbackModifiers = MacKeyModifiers.current.union(MacKeyModifiers.currentHardwareModifiers())
        let modifierMap = KeymapStore.shared.navigationModifiers
        #else
        let fallbackModifiers: NavigationModifiers = []
        let modifierMap: NavigationModifierMap = .defaults
        #endif
        let decision = WebPaneNavigationPolicy.classify(
            url: url,
            navigationType: navigationAction.navigationType,
            modifierFlags: navigationAction.modifierFlags,
            fallbackModifiers: fallbackModifiers,
            modifierMap: modifierMap,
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
            #if targetEnvironment(macCatalyst)
            MacKeyModifiers.clear()
            #endif
            onOpenWebLink?(targetURL, mode)
            decisionHandler(.cancel)
        case .openExternalScheme(let targetURL):
            onOpenExternalURL?(targetURL)
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loadError = nil
        #if targetEnvironment(macCatalyst)
        clearLinkHover()
        #endif
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadError = nil
        if let url = webView.url, let valid = WorkspacePath.webURL(from: url.absoluteString) {
            currentURL = valid
            let cleaned = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            title = (cleaned?.isEmpty == false) ? cleaned : nil
            onMetadataChange?(valid, title)
            refreshFavicon(for: valid)
        }
    }

    private func refreshFavicon(for pageURL: URL) {
        guard !WorkspacePath.isBlankBrowserURL(pageURL) else { return }
        webView.evaluateJavaScript(WebFaviconStore.faviconDiscoveryScriptSource) { [weak self] result, _ in
            let candidates = WebFaviconStore.parseDiscoveryPayload(result)
            Task { @MainActor [weak self] in
                guard let self, self.currentURL == pageURL else { return }
                WebFaviconStore.shared.refreshFavicon(for: pageURL, discoveredCandidates: candidates)
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleLoadFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleLoadFailure(error)
    }

    private func handleLoadFailure(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            // Frame load interrupted by policy change (e.g., modifier+click or external scheme).
            return
        }
        let failedURL = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? currentURL
        loadError = WebPaneLoadError(url: failedURL, message: error.localizedDescription)
    }

    // MARK: - WKUIDelegate

    func webView(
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
        guard let valid = WorkspacePath.webURL(from: url.absoluteString) else {
            return nil
        }
        #if targetEnvironment(macCatalyst)
        var effectiveModifiers = NavigationModifiers(uiKeyModifierFlags: navigationAction.modifierFlags)
        effectiveModifiers.formUnion(MacKeyModifiers.consumeCurrent())
        let disposition: OpenDisposition = effectiveModifiers.isEmpty
            ? .newTab
            : WorkspaceNavigationPolicy.resolve(
                selection: .web(url: valid.absoluteString),
                surface: .webPane,
                modifiers: effectiveModifiers,
                modifierMap: KeymapStore.shared.navigationModifiers
            )
        #else
        let disposition: OpenDisposition = .newTab
        #endif
        onOpenWebLink?(valid, disposition)
        return nil
    }

    func webView(
        _ webView: WKWebView,
        contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
        completionHandler: @escaping (UIContextMenuConfiguration?) -> Void
    ) {
        guard let linkURL = elementInfo.linkURL,
              let valid = WorkspacePath.webURL(from: linkURL.absoluteString) else {
            completionHandler(nil)
            return
        }
        let config = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggestedActions in
            #if targetEnvironment(macCatalyst)
            let webActions = WorkspaceNavigator.openDispositionContextActions(
                dispositions: [.split(.right), .split(.down), .newTab, .newWindow, .externalApp],
                surface: .webPane,
                support: .webLink(surface: .webPane)
            ) { disposition in
                self?.onOpenWebLink?(valid, disposition)
            }
            #else
            let webActions = WorkspaceNavigator.openDispositionContextActions(
                dispositions: [.newTab, .externalApp],
                surface: .webPane,
                support: .webLink(surface: .webPane)
            ) { disposition in
                self?.onOpenWebLink?(valid, disposition)
            }
            #endif
            return UIMenu(children: [UIMenu(options: .displayInline, children: webActions)] + suggestedActions)
        }
        completionHandler(config)
    }
}

@MainActor
final class WorkspaceWebViewPool: ObservableObject {
    #if targetEnvironment(macCatalyst)
    static let maxCachedSessions = 8
    #else
    static let maxCachedSessions = 2
    #endif

    let sessionLimit: Int
    @Published private(set) var navigationRevision: Int = 0
    private(set) var entries: [UUID: WebPaneSession] = [:]
    private(set) var accessOrder: [UUID] = []

    init(maxCachedSessions: Int = WorkspaceWebViewPool.maxCachedSessions) {
        self.sessionLimit = max(1, maxCachedSessions)
    }

    func existingSession(for paneID: UUID) -> WebPaneSession? {
        entries[paneID]
    }

    func session(
        for paneID: UUID,
        initialURL: URL,
        initialTitle: String? = nil,
        protectedPaneIDs: Set<UUID> = []
    ) -> WebPaneSession {
        if let existing = entries[paneID] {
            touch(paneID)
            return existing
        }
        let created = WebPaneSession(paneID: paneID, initialURL: initialURL, initialTitle: initialTitle)
        created.onNavigationStateChange = { [weak self] in
            self?.navigationRevision &+= 1
        }
        entries[paneID] = created
        touch(paneID)
        evictIfNeeded(protectedPaneIDs: protectedPaneIDs.union([paneID]))
        return created
    }

    func evict(paneIDs: [UUID]) {
        for paneID in paneIDs {
            if let session = entries.removeValue(forKey: paneID) {
                session.stopAndRelease()
            }
            accessOrder.removeAll { $0 == paneID }
        }
    }

    func evictAll() {
        for session in entries.values {
            session.stopAndRelease()
        }
        entries.removeAll()
        accessOrder.removeAll()
    }

    private func touch(_ paneID: UUID) {
        accessOrder.removeAll { $0 == paneID }
        accessOrder.append(paneID)
    }

    private func evictIfNeeded(protectedPaneIDs: Set<UUID>) {
        while entries.count > sessionLimit {
            guard let victimID = accessOrder.first(where: { !protectedPaneIDs.contains($0) }) else {
                break
            }
            evict(paneIDs: [victimID])
        }
    }
}

extension EnvironmentValues {
    @Entry var workspaceWebViewPool: WorkspaceWebViewPool? = nil
}

// MARK: - Native UIKit / WebKit Representables

struct WorkspaceWebViewRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct WorkspaceWebErrorViewRepresentable: UIViewRepresentable {
    let error: WebPaneLoadError
    let onRetry: () -> Void
    let onOpenExternalBrowser: (URL) -> Void

    final class Coordinator {
        var lastError: WebPaneLoadError?
        var onRetry: () -> Void
        var onOpenExternalBrowser: (URL) -> Void

        init(onRetry: @escaping () -> Void, onOpenExternalBrowser: @escaping (URL) -> Void) {
            self.onRetry = onRetry
            self.onOpenExternalBrowser = onOpenExternalBrowser
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onRetry: onRetry, onOpenExternalBrowser: onOpenExternalBrowser)
    }

    func makeUIView(context: Context) -> UIContentUnavailableView {
        context.coordinator.lastError = error
        let view = UIContentUnavailableView(configuration: makeConfiguration(coordinator: context.coordinator))
        view.accessibilityIdentifier = "web-pane-error-view"
        return view
    }

    func updateUIView(_ uiView: UIContentUnavailableView, context: Context) {
        context.coordinator.onRetry = onRetry
        context.coordinator.onOpenExternalBrowser = onOpenExternalBrowser
        guard context.coordinator.lastError != error else { return }
        context.coordinator.lastError = error
        uiView.configuration = makeConfiguration(coordinator: context.coordinator)
    }

    private func makeConfiguration(coordinator: Coordinator) -> UIContentUnavailableConfiguration {
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: "wifi.exclamationmark")
        config.text = "Couldn’t Load Page"
        config.secondaryText = "\(error.url.absoluteString)\n\(error.message)"

        var retryConfig = UIButton.Configuration.filled()
        retryConfig.title = "Retry"
        config.button = retryConfig
        config.buttonProperties.primaryAction = UIAction(title: "Retry") { [weak coordinator] _ in
            coordinator?.onRetry()
        }

        let targetURL = error.url
        var browserConfig = UIButton.Configuration.tinted()
        browserConfig.title = "Open in Browser"
        config.secondaryButton = browserConfig
        config.secondaryButtonProperties.primaryAction = UIAction(title: "Open in Browser") { [weak coordinator] _ in
            coordinator?.onOpenExternalBrowser(targetURL)
        }
        return config
    }
}

final class WebLocationTextField: UITextField, UITextFieldDelegate {
    var onFocusPane: (() -> Void)?
    var onSubmitURL: ((URL) -> Void)?

    private var displayedURLString: String = ""
    private var lastHandledFocusToken: Int = 0
    private var pendingFocusOnWindowAttach = false
    private var showingInvalidFeedback = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        #if targetEnvironment(macCatalyst)
        font = UIFont.systemFont(ofSize: 13)
        #else
        font = UIFont.preferredFont(forTextStyle: .subheadline)
        adjustsFontForContentSizeCategory = true
        #endif
        textColor = .label
        placeholder = "Enter URL"
        borderStyle = .none
        backgroundColor = .tertiarySystemFill
        layer.cornerRadius = 7
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        keyboardType = .URL
        returnKeyType = .go
        textContentType = .URL
        clearButtonMode = .whileEditing
        enablesReturnKeyAutomatically = true
        accessibilityLabel = "Address"
        accessibilityIdentifier = "web-pane-location-bar"

        let iconContainer = UIView(frame: CGRect(x: 0, y: 0, width: 26, height: 26))
        let globeView = UIImageView(image: UIImage(systemName: "globe"))
        globeView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        globeView.tintColor = .secondaryLabel
        globeView.contentMode = .center
        globeView.frame = CGRect(x: 6, y: 0, width: 16, height: 26)
        iconContainer.addSubview(globeView)
        leftView = iconContainer
        leftViewMode = .always

        updateBorderAppearance()

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: WebLocationTextField, _) in
            self.updateBorderAppearance()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func textRect(forBounds bounds: CGRect) -> CGRect {
        let base = super.textRect(forBounds: bounds)
        return base.inset(by: UIEdgeInsets(top: 0, left: 2, bottom: 0, right: 6))
    }

    override func editingRect(forBounds bounds: CGRect) -> CGRect {
        let base = super.editingRect(forBounds: bounds)
        return base.inset(by: UIEdgeInsets(top: 0, left: 2, bottom: 0, right: 4))
    }

    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleEscape))
        escape.wantsPriorityOverSystemBehavior = true
        return [escape]
    }

    func setDisplayedURL(_ urlString: String) {
        displayedURLString = urlString
        #if targetEnvironment(macCatalyst)
        if toolTip != urlString {
            toolTip = urlString
        }
        #endif
        if !isFirstResponder && text != urlString {
            text = urlString
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && pendingFocusOnWindowAttach {
            pendingFocusOnWindowAttach = false
            DispatchQueue.main.async { [weak self] in
                self?.focusAndSelectAll()
            }
        }
    }

    func applyFocusTokenIfNeeded(_ token: Int) {
        guard token != lastHandledFocusToken else { return }
        lastHandledFocusToken = token
        guard token > 0 else { return }
        if window != nil {
            DispatchQueue.main.async { [weak self] in
                self?.focusAndSelectAll()
            }
        } else {
            pendingFocusOnWindowAttach = true
        }
    }

    func focusAndSelectAll() {
        becomeFirstResponder()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isFirstResponder else { return }
            self.selectAll(nil)
        }
    }

    @objc private func handleEscape() {
        showingInvalidFeedback = false
        text = displayedURLString
        resignFirstResponder()
        updateBorderAppearance()
    }

    private func updateBorderAppearance() {
        if showingInvalidFeedback {
            layer.borderColor = UIColor.systemRed.withAlphaComponent(0.85).cgColor
        } else if isFirstResponder {
            layer.borderColor = tintColor.withAlphaComponent(0.75).cgColor
        } else {
            layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
        }
    }

    // MARK: - UITextFieldDelegate

    func textFieldDidBeginEditing(_ textField: UITextField) {
        showingInvalidFeedback = false
        onFocusPane?()
        updateBorderAppearance()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isFirstResponder else { return }
            self.selectAll(nil)
        }
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        showingInvalidFeedback = false
        if text != displayedURLString {
            text = displayedURLString
        }
        updateBorderAppearance()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let raw = textField.text ?? ""
        guard let url = WorkspacePath.navigableWebURL(from: raw) else {
            showingInvalidFeedback = true
            updateBorderAppearance()
            textField.selectAll(nil)
            return false
        }
        showingInvalidFeedback = false
        displayedURLString = url.absoluteString
        textField.text = url.absoluteString
        textField.resignFirstResponder()
        updateBorderAppearance()
        onSubmitURL?(url)
        return true
    }
}

struct WorkspaceWebLocationFieldRepresentable: UIViewRepresentable {
    let urlString: String
    let focusToken: Int
    let onFocusPane: () -> Void
    let onSubmitURL: (URL) -> Void

    func makeUIView(context: Context) -> WebLocationTextField {
        let field = WebLocationTextField()
        field.setDisplayedURL(urlString)
        return field
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: WebLocationTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: proposal.height ?? 28)
    }

    func updateUIView(_ uiView: WebLocationTextField, context: Context) {
        uiView.onFocusPane = onFocusPane
        uiView.onSubmitURL = onSubmitURL
        uiView.setDisplayedURL(urlString)
        uiView.applyFocusTokenIfNeeded(focusToken)
    }
}

struct WorkspaceWebLocationBar: View {
    @ObservedObject var session: WebPaneSession
    let width: CGFloat
    let onFocusPane: () -> Void
    let onSubmitURL: (URL) -> Void

    var body: some View {
        WorkspaceWebLocationFieldRepresentable(
            urlString: session.locationBarText,
            focusToken: session.focusLocationBarToken,
            onFocusPane: onFocusPane,
            onSubmitURL: onSubmitURL
        )
        .frame(width: width, height: 28)
        .frame(height: 32, alignment: .center)
    }
}

struct WorkspaceWebProgressBarRepresentable: UIViewRepresentable {
    let isLoading: Bool
    let progress: Double

    func makeUIView(context: Context) -> UIProgressView {
        let progressView = UIProgressView(progressViewStyle: .bar)
        progressView.accessibilityIdentifier = "web-pane-progress"
        return progressView
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIProgressView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: 2)
    }

    func updateUIView(_ uiView: UIProgressView, context: Context) {
        uiView.isHidden = !isLoading
        if isLoading {
            uiView.setProgress(Float(max(0.05, min(1.0, progress))), animated: false)
        }
    }
}

#if targetEnvironment(macCatalyst)
final class WebPaneToolbarContainerView: UIView {
    let toolbar = UIToolbar()
    let progressView = UIProgressView(progressViewStyle: .bar)
    let locationField = WebLocationTextField()
    private var locationFieldWidthConstraint: NSLayoutConstraint!

    private var backItem: UIBarButtonItem!
    private var forwardItem: UIBarButtonItem!
    private var reloadItem: UIBarButtonItem!
    private var locationItem: UIBarButtonItem!
    private var copyItem: UIBarButtonItem!
    private var openBrowserItem: UIBarButtonItem!
    private var moreItem: UIBarButtonItem!
    private var closeItem: UIBarButtonItem!

    var onBack: (() -> Void)?
    var onForward: (() -> Void)?
    var onReloadOrStop: (() -> Void)?
    var onSubmitURL: ((URL) -> Void)?
    var onFocusPane: (() -> Void)?
    var onCopyLink: (() -> Void)?
    var onOpenExternalBrowser: (() -> Void)?
    var onOpenWebLink: ((OpenDisposition) -> Void)?
    var onClosePane: (() -> Void)?

    struct Config: Equatable {
        let paneID: UUID
        let title: String
        let urlString: String
        let focusToken: Int
        let isActive: Bool
        let isMultiPane: Bool
        let canGoBack: Bool
        let canGoForward: Bool
        let isLoading: Bool
        let progress: Double
        let copiedLink: Bool
    }

    private var lastConfig: Config?
    private var lastIsActive: Bool?
    private var lastIsMultiPane: Bool?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        let appearance = UIToolbarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = .systemBackground
        toolbar.standardAppearance = appearance
        toolbar.compactAppearance = appearance
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toolbar)

        progressView.translatesAutoresizingMaskIntoConstraints = false
        progressView.isHidden = true
        progressView.accessibilityIdentifier = "web-pane-progress"
        addSubview(progressView)

        locationField.translatesAutoresizingMaskIntoConstraints = false
        locationFieldWidthConstraint = locationField.widthAnchor.constraint(equalToConstant: 200)
        NSLayoutConstraint.activate([
            locationFieldWidthConstraint,
            locationField.heightAnchor.constraint(equalToConstant: 26),
        ])
        locationField.onFocusPane = { [weak self] in
            self?.onFocusPane?()
        }
        locationField.onSubmitURL = { [weak self] url in
            self?.onSubmitURL?(url)
        }

        backItem = UIBarButtonItem(
            image: UIImage(systemName: "chevron.backward"),
            style: .plain,
            target: self,
            action: #selector(handleBack)
        )
        backItem.accessibilityLabel = "Back"
        backItem.accessibilityIdentifier = "web-pane-back"

        forwardItem = UIBarButtonItem(
            image: UIImage(systemName: "chevron.forward"),
            style: .plain,
            target: self,
            action: #selector(handleForward)
        )
        forwardItem.accessibilityLabel = "Forward"
        forwardItem.accessibilityIdentifier = "web-pane-forward"

        reloadItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.clockwise"),
            style: .plain,
            target: self,
            action: #selector(handleReloadOrStop)
        )
        reloadItem.accessibilityLabel = "Reload"
        reloadItem.accessibilityIdentifier = "web-pane-reload"

        locationItem = UIBarButtonItem(customView: locationField)

        copyItem = UIBarButtonItem(
            image: UIImage(systemName: "link"),
            style: .plain,
            target: self,
            action: #selector(handleCopyLink)
        )
        copyItem.accessibilityLabel = "Copy Link"
        copyItem.accessibilityIdentifier = "web-pane-copy-link"

        openBrowserItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.up.right.square"),
            style: .plain,
            target: self,
            action: #selector(handleOpenBrowser)
        )
        openBrowserItem.accessibilityLabel = "Open in Default Browser"
        openBrowserItem.accessibilityIdentifier = "web-pane-open-browser"

        moreItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: makeActionsMenu()
        )
        moreItem.accessibilityLabel = "Web Pane Actions"
        moreItem.accessibilityIdentifier = "web-pane-more-menu"

        closeItem = UIBarButtonItem(
            image: UIImage(systemName: "xmark"),
            style: .plain,
            target: self,
            action: #selector(handleClose)
        )
        closeItem.accessibilityLabel = "Close Pane"

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: trailingAnchor),
            toolbar.bottomAnchor.constraint(equalTo: bottomAnchor),
            progressView.leadingAnchor.constraint(equalTo: leadingAnchor),
            progressView.trailingAnchor.constraint(equalTo: trailingAnchor),
            progressView.bottomAnchor.constraint(equalTo: bottomAnchor),
            progressView.heightAnchor.constraint(equalToConstant: 2),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 38)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let reservedWidth: CGFloat = (lastIsMultiPane == true) ? 200 : 160
        let targetWidth = max(110, bounds.width - reservedWidth)
        if abs(locationFieldWidthConstraint.constant - targetWidth) > 1 {
            locationFieldWidthConstraint.constant = targetWidth
        }
    }

    func configure(_ config: Config) {
        guard lastConfig != config else { return }
        lastConfig = config

        let paneID = config.paneID
        let urlString = config.urlString
        let isActive = config.isActive
        let isMultiPane = config.isMultiPane
        let canGoBack = config.canGoBack
        let canGoForward = config.canGoForward
        let isLoading = config.isLoading
        let progress = config.progress
        let copiedLink = config.copiedLink

        if lastIsActive != isActive {
            lastIsActive = isActive
            let appearance = UIToolbarAppearance()
            appearance.configureWithOpaqueBackground()
            appearance.backgroundColor = isActive ? .secondarySystemBackground : .systemBackground
            toolbar.standardAppearance = appearance
            toolbar.compactAppearance = appearance
        }

        if backItem.isEnabled != canGoBack {
            backItem.isEnabled = canGoBack
        }
        if forwardItem.isEnabled != canGoForward {
            forwardItem.isEnabled = canGoForward
        }
        let expectedReloadLabel = isLoading ? "Stop Loading" : "Reload"
        if reloadItem.accessibilityLabel != expectedReloadLabel {
            reloadItem.image = UIImage(systemName: isLoading ? "xmark" : "arrow.clockwise")
            reloadItem.accessibilityLabel = expectedReloadLabel
        }

        locationField.setDisplayedURL(urlString)
        locationField.applyFocusTokenIfNeeded(config.focusToken)

        let hasURL = !urlString.isEmpty
        if reloadItem.isEnabled != hasURL {
            reloadItem.isEnabled = hasURL
        }
        if copyItem.isEnabled != hasURL {
            copyItem.isEnabled = hasURL
        }
        if openBrowserItem.isEnabled != hasURL {
            openBrowserItem.isEnabled = hasURL
        }
        if moreItem.isEnabled != hasURL {
            moreItem.isEnabled = hasURL
        }

        let expectedCopyImage = copiedLink ? "checkmark" : "link"
        if copyItem.accessibilityValue != expectedCopyImage {
            copyItem.image = UIImage(systemName: expectedCopyImage)
            copyItem.accessibilityValue = expectedCopyImage
        }
        closeItem.accessibilityIdentifier = "pane-close-\(paneID.uuidString)"

        if lastIsMultiPane != isMultiPane {
            lastIsMultiPane = isMultiPane
            var items: [UIBarButtonItem] = [
                backItem,
                forwardItem,
                locationItem,
                UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            ]
            if isMultiPane {
                items.append(closeItem)
            }
            toolbar.setItems(items, animated: false)
            setNeedsLayout()
        }

        if progressView.isHidden != !isLoading {
            progressView.isHidden = !isLoading
        }
        if isLoading {
            progressView.setProgress(Float(max(0.05, min(1.0, progress))), animated: false)
        }
    }

    private func makeActionsMenu() -> UIMenu {
        let layoutActions = WorkspaceNavigator.openDispositionContextActions(
            dispositions: [.split(.right), .split(.down), .newTab, .newWindow],
            surface: .webPane,
            support: .webLink(surface: .webPane)
        ) { [weak self] disposition in
            self?.onOpenWebLink?(disposition)
        }
        let externalActions = [
            UIAction(title: "Copy Link", image: UIImage(systemName: "link")) { [weak self] _ in
                self?.onCopyLink?()
            },
            UIAction(title: "Open in Default Browser", image: UIImage(systemName: "safari")) { [weak self] _ in
                self?.onOpenExternalBrowser?()
            },
        ]
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: layoutActions),
            UIMenu(options: .displayInline, children: externalActions),
        ])
    }

    @objc private func handleBack() { onBack?() }
    @objc private func handleForward() { onForward?() }
    @objc private func handleReloadOrStop() { onReloadOrStop?() }
    @objc private func handleCopyLink() { onCopyLink?() }
    @objc private func handleOpenBrowser() { onOpenExternalBrowser?() }
    @objc private func handleClose() { onClosePane?() }
}

struct WorkspaceWebPaneToolbarRepresentable: UIViewRepresentable {
    let paneID: UUID
    let title: String
    let urlString: String
    let focusToken: Int
    let isActive: Bool
    let isMultiPane: Bool
    let canGoBack: Bool
    let canGoForward: Bool
    let isLoading: Bool
    let progress: Double
    let copiedLink: Bool
    let onBack: () -> Void
    let onForward: () -> Void
    let onReloadOrStop: () -> Void
    let onSubmitURL: (URL) -> Void
    let onFocusPane: () -> Void
    let onCopyLink: () -> Void
    let onOpenExternalBrowser: () -> Void
    let onOpenWebLink: (OpenDisposition) -> Void
    let onClosePane: (() -> Void)?

    func makeUIView(context: Context) -> WebPaneToolbarContainerView {
        WebPaneToolbarContainerView()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: WebPaneToolbarContainerView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: 38)
    }

    func updateUIView(_ uiView: WebPaneToolbarContainerView, context: Context) {
        uiView.onBack = onBack
        uiView.onForward = onForward
        uiView.onReloadOrStop = onReloadOrStop
        uiView.onSubmitURL = onSubmitURL
        uiView.onFocusPane = onFocusPane
        uiView.onCopyLink = onCopyLink
        uiView.onOpenExternalBrowser = onOpenExternalBrowser
        uiView.onOpenWebLink = onOpenWebLink
        uiView.onClosePane = onClosePane
        uiView.configure(
            WebPaneToolbarContainerView.Config(
                paneID: paneID,
                title: title,
                urlString: urlString,
                focusToken: focusToken,
                isActive: isActive,
                isMultiPane: isMultiPane,
                canGoBack: canGoBack,
                canGoForward: canGoForward,
                isLoading: isLoading,
                progress: progress,
                copiedLink: copiedLink
            )
        )
    }
}
#endif

struct WorkspaceWebPaneView: View {
    let paneID: UUID
    let url: URL
    let initialTitle: String?
    let isActive: Bool
    let isMultiPane: Bool
    let canGoBackInPaneHistory: Bool
    let canGoForwardInPaneHistory: Bool
    @ObservedObject var session: WebPaneSession
    let onGoBackPaneHistory: () -> Void
    let onGoForwardPaneHistory: () -> Void
    let onOpenExternalBrowser: (URL) -> Void
    let onOpenWebLink: (URL, OpenDisposition) -> Void
    let onClosePane: (() -> Void)?
    let onFocusPane: () -> Void
    let onMetadataChange: (URL, String?) -> Void
    var onOpenTreeSheet: (() -> Void)? = nil
    var onNewBrowserTab: (() -> Void)? = nil

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #if targetEnvironment(macCatalyst)
    @Environment(\.navigationHoverPreview) private var hoverPreview
    #endif
    @State private var copiedLink = false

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
            return WorkspacePath.displayHost(for: error.url)
        }
        if let title = session.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let initialTitle = initialTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !initialTitle.isEmpty {
            return initialTitle
        }
        return WorkspacePath.displayHost(for: session.effectiveURL)
    }

    private func performCopyLink() {
        UIPasteboard.general.string = session.effectiveURL.absoluteString
        copiedLink = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            copiedLink = false
        }
    }

    var body: some View {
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
                            OpenDispositionContextMenuButtons(
                                dispositions: [.split(.right), .split(.down), .newTab, .newWindow],
                                surface: .webPane,
                                support: .webLink(surface: .webPane)
                            ) { disposition in
                                onOpenWebLink(session.effectiveURL, disposition)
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
        #if targetEnvironment(macCatalyst)
        session.hoverPreview = hoverPreview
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

#if !targetEnvironment(macCatalyst)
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
                case .currentPane, .newTab, .backgroundTab, .split, .newWindow:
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

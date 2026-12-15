#if targetEnvironment(macCatalyst)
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
    case openWeb(URL, WorkspaceLinkOpenMode)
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
        fallbackCommandPressed: Bool = false,
        fallbackShiftPressed: Bool = false,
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
                if modifierFlags.contains(.alternate) {
                    return .openWeb(url, .externalBrowser)
                }
                if modifierFlags.contains(.command) || fallbackCommandPressed {
                    return .openWeb(url, .backgroundTab)
                }
                if modifierFlags.contains(.shift) || fallbackShiftPressed {
                    return .openWeb(url, .splitVertical)
                }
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

    var onMetadataChange: ((URL, String?) -> Void)?
    var onNavigationStateChange: (() -> Void)?
    var onOpenWebLink: ((URL, WorkspaceLinkOpenMode) -> Void)?
    var onOpenExternalURL: ((URL) -> Void)?
    var onFocusPane: (() -> Void)?

    private var hasStartedInitialLoad = false
    private var observations: [NSKeyValueObservation] = []

    init(paneID: UUID, initialURL: URL, initialTitle: String? = nil) {
        self.paneID = paneID
        self.currentURL = initialURL
        self.title = initialTitle

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        self.webView = webView

        super.init()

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
    }

    private func installObservers() {
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                guard let url = view.url else { return }
                Task { @MainActor [weak self] in
                    guard let self, let valid = WorkspacePath.webURL(from: url.absoluteString) else { return }
                    if self.currentURL != valid {
                        self.currentURL = valid
                        self.title = nil
                        self.onMetadataChange?(valid, nil)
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
        webView.load(URLRequest(url: currentURL))
    }

    func navigateIfNeeded(to url: URL) {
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

    var effectiveURL: URL {
        loadError?.url ?? currentURL
    }

    func retry() {
        let targetURL = loadError?.url ?? currentURL
        currentURL = targetURL
        loadError = nil
        hasStartedInitialLoad = true
        webView.load(URLRequest(url: targetURL))
    }

    func reloadOrStop() {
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
        let decision = WebPaneNavigationPolicy.classify(
            url: url,
            navigationType: navigationAction.navigationType,
            modifierFlags: navigationAction.modifierFlags,
            fallbackCommandPressed: MacKeyModifiers.isCommandPressed,
            fallbackShiftPressed: MacKeyModifiers.isShiftPressed,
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
            MacKeyModifiers.clear()
            onOpenWebLink?(targetURL, mode)
            decisionHandler(.cancel)
        case .openExternalScheme(let targetURL):
            onOpenExternalURL?(targetURL)
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loadError = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadError = nil
        if let url = webView.url, let valid = WorkspacePath.webURL(from: url.absoluteString) {
            currentURL = valid
            let cleaned = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            title = (cleaned?.isEmpty == false) ? cleaned : nil
            onMetadataChange?(valid, title)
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
        let flags = navigationAction.modifierFlags
        let mode: WorkspaceLinkOpenMode
        if flags.contains(.alternate) {
            mode = .externalBrowser
        } else if flags.contains(.command) || MacKeyModifiers.isCommandPressed {
            mode = .backgroundTab
        } else if flags.contains(.shift) || MacKeyModifiers.isShiftPressed {
            mode = .splitVertical
        } else {
            mode = .newTab
        }
        MacKeyModifiers.clear()
        onOpenWebLink?(valid, mode)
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
            let webActions = [
                UIAction(title: "Open in Split Right", image: UIImage(systemName: "rectangle.split.2x1")) { _ in
                    self?.onOpenWebLink?(valid, .splitVertical)
                },
                UIAction(title: "Open in Split Below", image: UIImage(systemName: "rectangle.split.1x2")) { _ in
                    self?.onOpenWebLink?(valid, .splitHorizontal)
                },
                UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.rectangle.on.rectangle")) { _ in
                    self?.onOpenWebLink?(valid, .newTab)
                },
                UIAction(title: "Open in Default Browser", image: UIImage(systemName: "safari")) { _ in
                    self?.onOpenWebLink?(valid, .externalBrowser)
                },
            ]
            return UIMenu(children: [UIMenu(options: .displayInline, children: webActions)] + suggestedActions)
        }
        completionHandler(config)
    }
}

@MainActor
final class WorkspaceWebViewPool: ObservableObject {
    static let maxCachedSessions = 8

    @Published private(set) var navigationRevision: Int = 0
    private(set) var entries: [UUID: WebPaneSession] = [:]
    private(set) var accessOrder: [UUID] = []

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
        while entries.count > Self.maxCachedSessions {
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

    func makeUIView(context: Context) -> UIContentUnavailableView {
        let view = UIContentUnavailableView(configuration: makeConfiguration())
        view.accessibilityIdentifier = "web-pane-error-view"
        return view
    }

    func updateUIView(_ uiView: UIContentUnavailableView, context: Context) {
        uiView.configuration = makeConfiguration()
    }

    private func makeConfiguration() -> UIContentUnavailableConfiguration {
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: "wifi.exclamationmark")
        config.text = "Couldn’t Load Page"
        config.secondaryText = "\(error.url.absoluteString)\n\(error.message)"

        var retryConfig = UIButton.Configuration.filled()
        retryConfig.title = "Retry"
        config.button = retryConfig
        config.buttonProperties.primaryAction = UIAction(title: "Retry") { _ in
            onRetry()
        }

        var browserConfig = UIButton.Configuration.tinted()
        browserConfig.title = "Open in Browser"
        config.secondaryButton = browserConfig
        config.secondaryButtonProperties.primaryAction = UIAction(title: "Open in Browser") { _ in
            onOpenExternalBrowser(error.url)
        }
        return config
    }
}

final class WebPaneToolbarContainerView: UIView {
    let toolbar = UIToolbar()
    let progressView = UIProgressView(progressViewStyle: .bar)
    private let titleLabel = UILabel()
    private let titleContainer = UIStackView()
    private let titleToolTipInteraction = UIToolTipInteraction()

    private var backItem: UIBarButtonItem!
    private var forwardItem: UIBarButtonItem!
    private var reloadItem: UIBarButtonItem!
    private var titleItem: UIBarButtonItem!
    private var copyItem: UIBarButtonItem!
    private var openBrowserItem: UIBarButtonItem!
    private var moreItem: UIBarButtonItem!
    private var closeItem: UIBarButtonItem!

    var onBack: (() -> Void)?
    var onForward: (() -> Void)?
    var onReloadOrStop: (() -> Void)?
    var onCopyLink: (() -> Void)?
    var onOpenExternalBrowser: (() -> Void)?
    var onOpenWebLink: ((WorkspaceLinkOpenMode) -> Void)?
    var onClosePane: (() -> Void)?

    struct Config: Equatable {
        let paneID: UUID
        let title: String
        let urlString: String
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

        let globeView = UIImageView(image: UIImage(systemName: "globe"))
        globeView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        globeView.tintColor = .secondaryLabel
        globeView.setContentHuggingPriority(.required, for: .horizontal)

        titleLabel.font = UIFont.preferredFont(forTextStyle: .footnote)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        titleContainer.axis = .horizontal
        titleContainer.alignment = .center
        titleContainer.spacing = 5
        titleContainer.addArrangedSubview(globeView)
        titleContainer.addArrangedSubview(titleLabel)
        titleContainer.addInteraction(titleToolTipInteraction)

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

        titleItem = UIBarButtonItem(customView: titleContainer)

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

    func configure(_ config: Config) {
        guard lastConfig != config else { return }
        lastConfig = config

        let paneID = config.paneID
        let title = config.title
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

        if titleLabel.text != title {
            titleLabel.text = title
        }
        if titleToolTipInteraction.defaultToolTip != urlString {
            titleToolTipInteraction.defaultToolTip = urlString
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
                reloadItem,
                titleItem,
                UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
                copyItem,
                openBrowserItem,
                moreItem,
            ]
            if isMultiPane {
                items.append(closeItem)
            }
            toolbar.setItems(items, animated: false)
        }

        if progressView.isHidden != !isLoading {
            progressView.isHidden = !isLoading
        }
        if isLoading {
            progressView.setProgress(Float(max(0.05, min(1.0, progress))), animated: false)
        }
    }

    private func makeActionsMenu() -> UIMenu {
        let layoutActions = [
            UIAction(title: "Open in Split Right", image: UIImage(systemName: "rectangle.split.2x1")) { [weak self] _ in
                self?.onOpenWebLink?(.splitVertical)
            },
            UIAction(title: "Open in Split Below", image: UIImage(systemName: "rectangle.split.1x2")) { [weak self] _ in
                self?.onOpenWebLink?(.splitHorizontal)
            },
            UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.rectangle.on.rectangle")) { [weak self] _ in
                self?.onOpenWebLink?(.newTab)
            },
        ]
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
    let onCopyLink: () -> Void
    let onOpenExternalBrowser: () -> Void
    let onOpenWebLink: (WorkspaceLinkOpenMode) -> Void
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
        uiView.onCopyLink = onCopyLink
        uiView.onOpenExternalBrowser = onOpenExternalBrowser
        uiView.onOpenWebLink = onOpenWebLink
        uiView.onClosePane = onClosePane
        uiView.configure(
            WebPaneToolbarContainerView.Config(
                paneID: paneID,
                title: title,
                urlString: urlString,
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
    let onOpenWebLink: (URL, WorkspaceLinkOpenMode) -> Void
    let onClosePane: (() -> Void)?
    let onFocusPane: () -> Void
    let onMetadataChange: (URL, String?) -> Void

    @State private var copiedLink = false

    private var effectiveCanGoBack: Bool {
        session.canGoBack || canGoBackInPaneHistory
    }

    private var effectiveCanGoForward: Bool {
        session.canGoForward || canGoForwardInPaneHistory
    }

    private var headerTitle: String {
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

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceWebPaneToolbarRepresentable(
                paneID: paneID,
                title: headerTitle,
                urlString: session.effectiveURL.absoluteString,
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
                onCopyLink: {
                    UIPasteboard.general.string = session.effectiveURL.absoluteString
                    copiedLink = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        copiedLink = false
                    }
                },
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

            if let error = session.loadError {
                WorkspaceWebErrorViewRepresentable(
                    error: error,
                    onRetry: { session.retry() },
                    onOpenExternalBrowser: onOpenExternalBrowser
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                WorkspaceWebViewRepresentable(webView: session.webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            attachCallbacks()
            session.navigateIfNeeded(to: url)
        }
        .onChange(of: url) { _, nextURL in
            attachCallbacks()
            session.navigateIfNeeded(to: nextURL)
        }
    }

    private func attachCallbacks() {
        session.onMetadataChange = onMetadataChange
        session.onOpenWebLink = onOpenWebLink
        session.onOpenExternalURL = onOpenExternalBrowser
        session.onFocusPane = onFocusPane
    }
}
#endif

#if canImport(UIKit)
import SpitiExtensionPoints
import SwiftUI
import UIKit
import WebKit

// MARK: - Native UIKit / WebKit Representables

public struct WorkspaceWebViewRepresentable: UIViewRepresentable {
    public let webView: WKWebView

    public init(webView: WKWebView) {
        self.webView = webView
    }

    public func makeUIView(context: Context) -> WKWebView {
        webView
    }

    public func updateUIView(_ uiView: WKWebView, context: Context) {}
}

public struct WorkspaceWebErrorViewRepresentable: UIViewRepresentable {
    public let error: WebPaneLoadError
    public let onRetry: () -> Void
    public let onOpenExternalBrowser: (URL) -> Void

    public init(
        error: WebPaneLoadError,
        onRetry: @escaping () -> Void,
        onOpenExternalBrowser: @escaping (URL) -> Void
    ) {
        self.error = error
        self.onRetry = onRetry
        self.onOpenExternalBrowser = onOpenExternalBrowser
    }

    public final class Coordinator {
        var lastError: WebPaneLoadError?
        var onRetry: () -> Void
        var onOpenExternalBrowser: (URL) -> Void

        init(onRetry: @escaping () -> Void, onOpenExternalBrowser: @escaping (URL) -> Void) {
            self.onRetry = onRetry
            self.onOpenExternalBrowser = onOpenExternalBrowser
        }
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onRetry: onRetry, onOpenExternalBrowser: onOpenExternalBrowser)
    }

    public func makeUIView(context: Context) -> UIContentUnavailableView {
        context.coordinator.lastError = error
        let view = UIContentUnavailableView(configuration: makeConfiguration(coordinator: context.coordinator))
        view.accessibilityIdentifier = "web-pane-error-view"
        return view
    }

    public func updateUIView(_ uiView: UIContentUnavailableView, context: Context) {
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

public final class WebLocationTextField: UITextField, UITextFieldDelegate {
    public var onFocusPane: (() -> Void)?
    public var onSubmitURL: ((URL) -> Void)?

    private var displayedURLString: String = ""
    private var lastHandledFocusToken: Int = 0
    private var pendingFocusOnWindowAttach = false
    private var showingInvalidFeedback = false

    public override init(frame: CGRect) {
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

    public override func textRect(forBounds bounds: CGRect) -> CGRect {
        let base = super.textRect(forBounds: bounds)
        return base.inset(by: UIEdgeInsets(top: 0, left: 2, bottom: 0, right: 6))
    }

    public override func editingRect(forBounds bounds: CGRect) -> CGRect {
        let base = super.editingRect(forBounds: bounds)
        return base.inset(by: UIEdgeInsets(top: 0, left: 2, bottom: 0, right: 4))
    }

    public override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleEscape))
        escape.wantsPriorityOverSystemBehavior = true
        return [escape]
    }

    public func setDisplayedURL(_ urlString: String) {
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

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && pendingFocusOnWindowAttach {
            pendingFocusOnWindowAttach = false
            DispatchQueue.main.async { [weak self] in
                self?.focusAndSelectAll()
            }
        }
    }

    public func applyFocusTokenIfNeeded(_ token: Int) {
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

    public func focusAndSelectAll() {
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

    public func textFieldDidBeginEditing(_ textField: UITextField) {
        showingInvalidFeedback = false
        onFocusPane?()
        updateBorderAppearance()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isFirstResponder else { return }
            self.selectAll(nil)
        }
    }

    public func textFieldDidEndEditing(_ textField: UITextField) {
        showingInvalidFeedback = false
        if text != displayedURLString {
            text = displayedURLString
        }
        updateBorderAppearance()
    }

    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let raw = textField.text ?? ""
        guard let url = BrowserURLUtils.navigableWebURL(from: raw) else {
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

public struct WorkspaceWebLocationFieldRepresentable: UIViewRepresentable {
    public let urlString: String
    public let focusToken: Int
    public let onFocusPane: () -> Void
    public let onSubmitURL: (URL) -> Void

    public init(
        urlString: String,
        focusToken: Int,
        onFocusPane: @escaping () -> Void,
        onSubmitURL: @escaping (URL) -> Void
    ) {
        self.urlString = urlString
        self.focusToken = focusToken
        self.onFocusPane = onFocusPane
        self.onSubmitURL = onSubmitURL
    }

    public func makeUIView(context: Context) -> WebLocationTextField {
        let field = WebLocationTextField()
        field.setDisplayedURL(urlString)
        return field
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: WebLocationTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: proposal.height ?? 28)
    }

    public func updateUIView(_ uiView: WebLocationTextField, context: Context) {
        uiView.onFocusPane = onFocusPane
        uiView.onSubmitURL = onSubmitURL
        uiView.setDisplayedURL(urlString)
        uiView.applyFocusTokenIfNeeded(focusToken)
    }
}

public struct WorkspaceWebLocationBar: View {
    @ObservedObject public var session: WebPaneSession
    public let width: CGFloat
    public let onFocusPane: () -> Void
    public let onSubmitURL: (URL) -> Void

    public init(
        session: WebPaneSession,
        width: CGFloat,
        onFocusPane: @escaping () -> Void,
        onSubmitURL: @escaping (URL) -> Void
    ) {
        self.session = session
        self.width = width
        self.onFocusPane = onFocusPane
        self.onSubmitURL = onSubmitURL
    }

    public var body: some View {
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

public struct WorkspaceWebProgressBarRepresentable: UIViewRepresentable {
    public let isLoading: Bool
    public let progress: Double

    public init(isLoading: Bool, progress: Double) {
        self.isLoading = isLoading
        self.progress = progress
    }

    public func makeUIView(context: Context) -> UIProgressView {
        let progressView = UIProgressView(progressViewStyle: .bar)
        progressView.accessibilityIdentifier = "web-pane-progress"
        return progressView
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIProgressView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: 2)
    }

    public func updateUIView(_ uiView: UIProgressView, context: Context) {
        uiView.isHidden = !isLoading
        if isLoading {
            uiView.setProgress(Float(max(0.05, min(1.0, progress))), animated: false)
        }
    }
}

#if targetEnvironment(macCatalyst)
public final class WebPaneToolbarContainerView: UIView {
    public let toolbar = UIToolbar()
    public let progressView = UIProgressView(progressViewStyle: .bar)
    public let locationField = WebLocationTextField()
    private var locationFieldWidthConstraint: NSLayoutConstraint!

    private var backItem: UIBarButtonItem!
    private var forwardItem: UIBarButtonItem!
    private var reloadItem: UIBarButtonItem!
    private var locationItem: UIBarButtonItem!
    private var copyItem: UIBarButtonItem!
    private var openBrowserItem: UIBarButtonItem!
    private var moreItem: UIBarButtonItem!
    private var closeItem: UIBarButtonItem!

    public var onBack: (() -> Void)?
    public var onForward: (() -> Void)?
    public var onReloadOrStop: (() -> Void)?
    public var onSubmitURL: ((URL) -> Void)?
    public var onFocusPane: (() -> Void)?
    public var onCopyLink: (() -> Void)?
    public var onOpenExternalBrowser: (() -> Void)?
    public var onOpenWebLink: ((Disposition) -> Void)?
    public var onClosePane: (() -> Void)?

    public struct Config: Equatable {
        public let paneID: UUID
        public let title: String
        public let urlString: String
        public let focusToken: Int
        public let isActive: Bool
        public let isMultiPane: Bool
        public let canGoBack: Bool
        public let canGoForward: Bool
        public let isLoading: Bool
        public let progress: Double
        public let copiedLink: Bool
    }

    private var lastConfig: Config?
    private var lastIsActive: Bool?
    private var lastIsMultiPane: Bool?

    public override init(frame: CGRect) {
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

    public override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 38)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let reservedWidth: CGFloat = (lastIsMultiPane == true) ? 200 : 160
        let targetWidth = max(110, bounds.width - reservedWidth)
        if abs(locationFieldWidthConstraint.constant - targetWidth) > 1 {
            locationFieldWidthConstraint.constant = targetWidth
        }
    }

    public func configure(_ config: Config) {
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
        if reloadItem.isEnabled != hasURL { reloadItem.isEnabled = hasURL }
        if copyItem.isEnabled != hasURL { copyItem.isEnabled = hasURL }
        if openBrowserItem.isEnabled != hasURL { openBrowserItem.isEnabled = hasURL }
        if moreItem.isEnabled != hasURL { moreItem.isEnabled = hasURL }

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
        let layoutActions = [
            UIAction(title: "Open in Split Right", image: UIImage(systemName: "rectangle.righthalf.inset.filled")) { [weak self] _ in
                self?.onOpenWebLink?(.splitRight)
            },
            UIAction(title: "Open in Split Below", image: UIImage(systemName: "rectangle.bottomhalf.inset.filled")) { [weak self] _ in
                self?.onOpenWebLink?(.splitDown)
            },
            UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.rectangle.on.rectangle")) { [weak self] _ in
                self?.onOpenWebLink?(.newTab)
            },
            UIAction(title: "Open in New Window", image: UIImage(systemName: "macwindow.badge.plus")) { [weak self] _ in
                self?.onOpenWebLink?(.newWindow)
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

public struct WorkspaceWebPaneToolbarRepresentable: UIViewRepresentable {
    public let paneID: UUID
    public let title: String
    public let urlString: String
    public let focusToken: Int
    public let isActive: Bool
    public let isMultiPane: Bool
    public let canGoBack: Bool
    public let canGoForward: Bool
    public let isLoading: Bool
    public let progress: Double
    public let copiedLink: Bool
    public let onBack: () -> Void
    public let onForward: () -> Void
    public let onReloadOrStop: () -> Void
    public let onSubmitURL: (URL) -> Void
    public let onFocusPane: () -> Void
    public let onCopyLink: () -> Void
    public let onOpenExternalBrowser: () -> Void
    public let onOpenWebLink: (Disposition) -> Void
    public let onClosePane: (() -> Void)?

    public func makeUIView(context: Context) -> WebPaneToolbarContainerView {
        WebPaneToolbarContainerView()
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: WebPaneToolbarContainerView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: 38)
    }

    public func updateUIView(_ uiView: WebPaneToolbarContainerView, context: Context) {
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
#endif

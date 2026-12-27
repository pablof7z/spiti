#if targetEnvironment(macCatalyst)
import SwiftUI
import WebKit

extension WebPaneSession {
    var currentRegistrableSiteDomain: String? {
        guard !isBlank, let host = effectiveURL.host, !host.isEmpty else { return nil }
        let domain = BrowserCookieDomainMatcher.registrableDomain(forHost: host)
        return domain.isEmpty ? nil : domain
    }

    func performMainFrameAutoCookieImportIfNeeded(
        for url: URL,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) -> Bool {
        guard BrowserCookieSyncCoordinator.shared.autoImportDomainIfNeeded(for: url) != nil else {
            return false
        }
        Task { @MainActor in
            await BrowserCookieSyncCoordinator.shared.autoImportIfNeeded(for: url)
            decisionHandler(.allow)
        }
        return true
    }

    func importBrowserCookiesForCurrentSite() async -> String? {
        guard let domain = currentRegistrableSiteDomain else { return nil }
        do {
            let result = try await BrowserCookieSyncCoordinator.shared.importCookies(
                forSiteDomain: domain,
                force: true
            )
            if result.importedCount == 0 {
                return "No active cookies found for \(domain) in \(result.browser.displayName)."
            }
            webView.reload()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

struct WebPaneBrowserCookieMenuSection: View {
    @ObservedObject var session: WebPaneSession
    @Binding var alertMessage: String?

    var body: some View {
        if let domain = session.currentRegistrableSiteDomain {
            let settings = BrowserCookieImportSettings.shared
            let browserName = settings.sourceBrowser.displayName
            let isAutoEnabled = settings.isAutoImportEnabled(forSiteDomain: domain)

            Section {
                Button {
                    Task { @MainActor in
                        alertMessage = await session.importBrowserCookiesForCurrentSite()
                    }
                } label: {
                    Label("Import Cookies from \(browserName)", systemImage: "key.horizontal")
                }

                Button {
                    let enabled = settings.toggleAutoImportDomain(domain)
                    if enabled {
                        Task { @MainActor in
                            alertMessage = await session.importBrowserCookiesForCurrentSite()
                        }
                    }
                } label: {
                    Label(
                        "Auto-Import Cookies for \(domain)",
                        systemImage: isAutoEnabled ? "checkmark.circle.fill" : "circle"
                    )
                }
            }
        }
    }
}
#endif

import Foundation
import SpitiExtensionPoints
import SwiftUI

/// First-party Spiti+ module providing embedded `WKWebView` browser panes,
/// `http`/`https`/`about:blank` URL routing, favicon resolution, and `"New Browser Tab"`.
public struct BrowserModule: SpitiModule {
    public static let moduleID = "browser"
    public let id = BrowserModule.moduleID

    public static let webLinkCapabilities = OpenTargetCapabilities(
        defaultDisposition: .newTab,
        supported: [.currentPane, .newTab, .backgroundTab, .splitRight, .splitDown, .newWindow, .externalApp]
    )

    public static let noteWebLinkCapabilities = OpenTargetCapabilities(
        defaultDisposition: .externalApp,
        supported: [.currentPane, .newTab, .backgroundTab, .splitRight, .splitDown, .newWindow, .externalApp]
    )

    public init() {}

    @MainActor
    public func register(into host: ExtensionHost) {
        let pool = host.processResources.resource(
            WorkspaceWebViewPool.self,
            make: { WorkspaceWebViewPool() },
            onTeardown: { $0.evictAll() }
        )
        let faviconStore = host.processResources.resource(
            WebFaviconStore.self,
            make: { WebFaviconStore() },
            onTeardown: { $0.clearCache() }
        )

        let navToken = pool.addNavigationObserver { [weak host] in
            host?.panes.navigationInvalidator.invalidate()
        }
        let revToken = faviconStore.addRevisionObserver { [weak host] in
            host?.panes.presentationInvalidator.invalidate()
        }
        host.onShutdown { [weak pool, weak faviconStore] in
            pool?.removeNavigationObserver(navToken)
            faviconStore?.removeRevisionObserver(revToken)
        }

        host.panes.register(
            BrowserPanePayload.self,
            presentation: { _, payload, desc in
                guard let url = BrowserURLUtils.browserPaneURL(from: payload.url),
                      !BrowserURLUtils.isBlankURL(url) else {
                    return PanePresentation(subtitle: nil, icon: .systemSymbol("globe"))
                }
                let hostSubtitle = BrowserURLUtils.displayHost(for: url)
                let subtitle = hostSubtitle != desc.title ? hostSubtitle : nil
                #if canImport(UIKit)
                if let favicon = faviconStore.favicon(for: url) {
                    return PanePresentation(
                        subtitle: subtitle,
                        icon: .image(cacheKey: favicon.cacheKey, image: favicon.image)
                    )
                }
                #endif
                return PanePresentation(subtitle: subtitle, icon: .systemSymbol("globe"))
            },
            duplicateForSplit: { _, payload, _ in
                BrowserPanePayload(url: payload.url)
            },
            onClose: { paneIDs in
                pool.evict(paneIDs: paneIDs)
            },
            makeLeadingToolbarView: { payload, ctx, maxWidth in
                #if targetEnvironment(macCatalyst)
                guard let url = BrowserURLUtils.browserPaneURL(from: payload.url) else {
                    return nil
                }
                let session = pool.session(
                    for: ctx.paneID,
                    initialURL: url,
                    faviconStore: faviconStore,
                    protectedPaneIDs: [ctx.paneID]
                )
                let width = min(max(240, maxWidth - 120), 540)
                return AnyView(
                    WorkspaceWebLocationBar(
                        session: session,
                        width: width,
                        onFocusPane: ctx.focus,
                        onSubmitURL: { nextURL in
                            ctx.focus()
                            session.navigateToUserInput(nextURL)
                        }
                    )
                )
                #else
                return nil
                #endif
            },
            canGoBack: { paneID in
                #if canImport(UIKit)
                pool.existingSession(for: paneID)?.canGoBack ?? false
                #else
                false
                #endif
            },
            canGoForward: { paneID in
                #if canImport(UIKit)
                pool.existingSession(for: paneID)?.canGoForward ?? false
                #else
                false
                #endif
            },
            goBack: { paneID in
                #if canImport(UIKit)
                pool.existingSession(for: paneID)?.goBack() ?? false
                #else
                false
                #endif
            },
            goForward: { paneID in
                #if canImport(UIKit)
                pool.existingSession(for: paneID)?.goForward() ?? false
                #else
                false
                #endif
            },
            canFocusLocationBar: { _ in
                true
            },
            focusLocationBar: { paneID in
                #if canImport(UIKit)
                guard let session = pool.existingSession(for: paneID) else { return false }
                session.requestFocusLocationBar()
                return true
                #else
                false
                #endif
            },
            makeView: { [weak host] payload, ctx in
                #if canImport(UIKit)
                guard let url = BrowserURLUtils.browserPaneURL(from: payload.url) else {
                    return nil
                }
                let session = pool.session(
                    for: ctx.paneID,
                    initialURL: url,
                    faviconStore: faviconStore,
                    protectedPaneIDs: [ctx.paneID]
                )
                return AnyView(
                    WorkspaceWebPaneView(
                        paneID: ctx.paneID,
                        url: url,
                        initialTitle: nil,
                        isActive: ctx.isActive,
                        isMultiPane: ctx.isMultiPane,
                        canGoBackInPaneHistory: ctx.canGoBack,
                        canGoForwardInPaneHistory: ctx.canGoForward,
                        session: session,
                        onGoBackPaneHistory: ctx.goBack,
                        onGoForwardPaneHistory: ctx.goForward,
                        onOpenExternalBrowser: { externalURL in
                            host?.navigation.openSystemURL(externalURL)
                        },
                        onOpenWebLink: { targetURL, disposition in
                            if disposition == .externalApp {
                                host?.navigation.openSystemURL(targetURL)
                            } else {
                                let descriptor = BrowserURLUtils.makeDescriptor(url: targetURL)
                                _ = host?.navigation.openPane(
                                    descriptor,
                                    capabilities: Self.webLinkCapabilities,
                                    disposition: disposition,
                                    revealIfOpen: false
                                )
                            }
                        },
                        onClosePane: ctx.isMultiPane ? ctx.close : nil,
                        onFocusPane: ctx.focus,
                        onMetadataChange: { updatedURL, updatedTitle in
                            ctx.updatePayload(BrowserPanePayload(url: updatedURL.absoluteString))
                            let nextTitle = updatedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
                            ctx.updateTitle(
                                (nextTitle?.isEmpty == false)
                                    ? nextTitle!
                                    : BrowserURLUtils.displayHost(for: updatedURL)
                            )
                        },
                        onHoverURL: ctx.onHoverURL,
                        onOpenTreeSheet: ctx.openSidebar,
                        onNewBrowserTab: {
                            let blankDescriptor = BrowserURLUtils.makeDescriptor(url: BrowserPanePayload.blankURL)
                            _ = host?.navigation.openPane(
                                blankDescriptor,
                                capabilities: Self.webLinkCapabilities,
                                disposition: .newTab,
                                revealIfOpen: false
                            )
                        }
                    )
                )
                #else
                return nil
                #endif
            }
        )

        host.urls.register(
            schemes: ["http", "https"],
            resolve: { url in
                guard let valid = BrowserURLUtils.webURL(from: url.absoluteString) else {
                    return .invalid
                }
                let descriptor = BrowserURLUtils.makeDescriptor(url: valid)
                return .pane(
                    descriptor: descriptor,
                    actionTitle: "Open in Spiti+ Browser",
                    capabilities: Self.webLinkCapabilities,
                    noteLinkCapabilities: Self.noteWebLinkCapabilities,
                    hoverLabel: valid.absoluteString
                )
            }
        )

        host.urls.register(
            schemes: ["about"],
            resolve: { url in
                guard BrowserURLUtils.isBlankURL(url) else {
                    return .invalid
                }
                let descriptor = BrowserURLUtils.makeDescriptor(url: BrowserPanePayload.blankURL)
                return .pane(
                    descriptor: descriptor,
                    actionTitle: "Open in Spiti+ Browser",
                    capabilities: Self.webLinkCapabilities
                )
            }
        )

        host.commands.register(.init(
            moduleID: id,
            displayName: "Browser",
            commands: { [weak host] in
                guard let host else { return [] }
                return [
                    LauncherCommand(
                        id: "new-tab",
                        title: "New Browser Tab",
                        subtitle: "Open a new browser tab",
                        systemImage: "globe",
                        parameters: [
                            .disposition(capabilities: .allPaneTargets(default: .newTab)),
                        ],
                        outputFields: [
                            CommandOutputField(id: "pane", label: "Pane Target", semanticType: .pane, mayBeMissing: true),
                        ],
                        perform: { [weak host] invocation in
                            guard let host else { return nil }
                            let descriptor = BrowserURLUtils.makeDescriptor(url: BrowserPanePayload.blankURL)
                            let disposition = Disposition(wireValue: invocation.arguments[CommandParameterID.disposition]?.stringValue)
                            let paneHandle = host.navigation.openPane(
                                descriptor,
                                capabilities: .allPaneTargets(default: .newTab),
                                disposition: disposition,
                                revealIfOpen: false
                            )
                            return .object([
                                "pane": paneHandle.map(CommandValue.string) ?? .null,
                            ])
                        }
                    ),
                ]
            }
        ))
    }
}

import Foundation
import SpitiExtensionPoints
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(TTS29PlaybackUI)
import TTS29PlaybackUI
#endif
#if canImport(TTS29PlayerBridge)
import TTS29PlayerBridge
#endif

/// Process-scoped state for `TTS29Module`, owned by `ModuleProcessResources` (zero static mutable pools).
@MainActor
public final class TTS29BridgeState {
    var cachedTitlesByItemID: [String: String] = [:]
    var inFlightItemIDs: Set<String> = []
    var failedItemIDsAt: [String: TimeInterval] = [:]

    #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
    let transport: PlayerBridgeTransport
    var clients: [UUID: RemotePlayerClient] = [:]
    private var sidebarSinks: [UUID: SidebarAccessorySink] = [:]
    private var activePlaybackSubID: UUID?
    private var lastActivePlayback: ActivePlaybackSnapshot?

    var isBridgeAvailable: Bool {
        PlayerBridgeDiscovery.readEndpoint() != nil
    }

    func setSidebarAccessoryActive(_ active: Bool, id: UUID, sink: SidebarAccessorySink?) {
        if active, let sink {
            sidebarSinks[id] = sink
            sink.replaceAccessories(Self.makeSidebarAccessories(for: lastActivePlayback, transport: transport))
            if activePlaybackSubID == nil {
                activePlaybackSubID = transport.subscribeActivePlayback { [weak self] snapshot in
                    guard let self else { return }
                    self.lastActivePlayback = snapshot
                    let accessories = Self.makeSidebarAccessories(for: snapshot, transport: self.transport)
                    for activeSink in self.sidebarSinks.values {
                        activeSink.replaceAccessories(accessories)
                    }
                }
            }
        } else {
            sidebarSinks.removeValue(forKey: id)
            sink?.replaceAccessories([])
            if sidebarSinks.isEmpty, let subID = activePlaybackSubID {
                activePlaybackSubID = nil
                lastActivePlayback = nil
                transport.unsubscribeActivePlayback(id: subID)
            }
        }
    }

    private static func makeSidebarAccessories(
        for snapshot: ActivePlaybackSnapshot?,
        transport: PlayerBridgeTransport
    ) -> [SidebarAccessory] {
        guard let snapshot, snapshot.phase != .idle, snapshot.phase != .completed else {
            return []
        }
        let payload = TTS29PanePayload(itemID: snapshot.rootItemID)
        let title = snapshot.subject.isEmpty ? "TTS29" : snapshot.subject
        let descriptor = (try? PaneDescriptor(payload: payload, title: title, systemImage: "waveform"))
            ?? PaneDescriptor(kind: TTS29PanePayload.paneKind, title: title, systemImage: "waveform", payloadJSON: "{}")
        let isPlayingOrLoading = (snapshot.phase == .playing || snapshot.phase == .loading)
        let toggleAction = SidebarAccessoryAction(
            id: "toggle-playback",
            systemImage: isPlayingOrLoading ? "pause.fill" : "play.fill",
            accessibilityLabel: isPlayingOrLoading ? "Pause TTS29" : "Resume TTS29",
            perform: {
                if isPlayingOrLoading {
                    transport.send(.pause)
                } else {
                    transport.send(.play(itemID: snapshot.activeItemID))
                }
            }
        )
        let progress: Double? = snapshot.duration > 0
            ? min(max(snapshot.currentTime / snapshot.duration, 0), 1)
            : nil
        return [
            SidebarAccessory(
                id: "miniplayer",
                title: title,
                subtitle: snapshot.subtitle,
                icon: TTS29Module.brandIcon,
                progress: progress,
                primaryDescriptor: descriptor,
                primaryCapabilities: .allPaneTargets(default: .newTab),
                actions: [toggleAction]
            ),
        ]
    }

    func client(for paneID: UUID, itemID: String) -> RemotePlayerClient {
        if let existing = clients[paneID], existing.pinnedItemID == itemID {
            return existing
        }
        clients[paneID]?.stop()
        let client = RemotePlayerClient(itemID: itemID, transport: transport)
        client.start()
        clients[paneID] = client
        return client
    }

    func clientSnapshot(for paneID: UUID) -> (
        connected: Bool,
        rootItemID: String?,
        rootSubject: String?,
        activePlaybackItemID: String?
    )? {
        guard let client = clients[paneID] else { return nil }
        return (
            connected: client.connectionState == .connected,
            rootItemID: client.rootItem?.id,
            rootSubject: client.rootItem?.subject,
            activePlaybackItemID: client.state.playback.activeItemID
        )
    }

    func sendPlay(paneID: UUID, itemID: String) {
        clients[paneID]?.send(.play(itemID: itemID))
    }

    func sendPause(paneID: UUID) {
        clients[paneID]?.send(.pause)
    }

    public init(transport: PlayerBridgeTransport? = nil) {
        self.transport = transport ?? .shared
    }
    #else
    public init() {}
    #endif

    public func stopClients(_ paneIDs: [UUID]) {
        #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
        for paneID in paneIDs {
            if let client = clients.removeValue(forKey: paneID) {
                client.stop()
            }
        }
        #endif
    }

    public func stopAll() {
        #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
        for client in clients.values {
            client.stop()
        }
        clients.removeAll()
        sidebarSinks.removeAll()
        if let subID = activePlaybackSubID {
            activePlaybackSubID = nil
            lastActivePlayback = nil
            transport.unsubscribeActivePlayback(id: subID)
        }
        #endif
    }

    func resolvedCachedTitle(for itemID: String) -> String? {
        let canonical = TTS29PanePayload.canonicalItemID(itemID)
        if let cached = cachedTitlesByItemID[canonical], !cached.isEmpty {
            return cached
        }
        #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
        for client in clients.values {
            if TTS29PanePayload.canonicalItemID(client.pinnedItemID) == canonical,
               let subject = client.rootItem?.subject, !subject.isEmpty {
                return subject
            }
        }
        #endif
        return nil
    }

    func scheduleTitleFetchIfNeeded(for itemID: String, invalidator: URLRouteRegistry.LinkInvalidator) {
        #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
        let canonical = TTS29PanePayload.canonicalItemID(itemID)
        guard !inFlightItemIDs.contains(canonical) else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if let failedAt = failedItemIDsAt[canonical], now - failedAt < 15 {
            return
        }
        inFlightItemIDs.insert(canonical)
        Task.detached(priority: .utility) { [weak self, weak invalidator] in
            let title = await TTS29PlayerBridgeClient.fetchItemTitle(itemID: canonical)
            await MainActor.run {
                guard let self else { return }
                self.inFlightItemIDs.remove(canonical)
                if let title, !title.isEmpty {
                    self.failedItemIDsAt.removeValue(forKey: canonical)
                    if self.cachedTitlesByItemID[canonical] != title {
                        self.cachedTitlesByItemID[canonical] = title
                        invalidator?.invalidate()
                    }
                } else {
                    self.failedItemIDsAt[canonical] = Date().timeIntervalSinceReferenceDate
                }
            }
        }
        #endif
    }

    func resolveURL(_ url: URL) -> URLResolution {
        #if canImport(TTS29PlaybackUI)
        guard url.scheme?.lowercased() == ItemDeepLink.scheme else { return .unhandled }
        guard let route = Self.route(from: url) else { return .invalid }
        guard case .item(let itemID) = route else { return .system }
        #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
        let payload = TTS29PanePayload(itemID: itemID)
        let title = resolvedCachedTitle(for: itemID) ?? "TTS29"
        let descriptor = (try? PaneDescriptor(payload: payload, title: title, systemImage: "waveform"))
            ?? PaneDescriptor(kind: TTS29PanePayload.paneKind, title: title, systemImage: "waveform", payloadJSON: "{}")
        return .pane(
            descriptor: descriptor,
            actionTitle: String(localized: "Open in TTS29 Tab"),
            capabilities: .allPaneTargets(default: .newTab)
        )
        #else
        return .system
        #endif
        #else
        return .unhandled
        #endif
    }

    func linkPresentation(for url: URL, invalidator: URLRouteRegistry.LinkInvalidator) -> LinkPresentation? {
        #if canImport(TTS29PlaybackUI)
        guard case .item(let itemID) = Self.route(from: url) else { return nil }
        let cachedTitle = resolvedCachedTitle(for: itemID)
        if cachedTitle == nil {
            scheduleTitleFetchIfNeeded(for: itemID, invalidator: invalidator)
        }
        return LinkPresentation(
            title: cachedTitle,
            subtitle: nil,
            icon: TTS29Module.brandIcon
        )
        #else
        return nil
        #endif
    }

    #if canImport(TTS29PlaybackUI)
    private static func route(from url: URL) -> AppDeepLinkRoute? {
        guard let route = ItemDeepLink.route(from: url) else { return nil }
        if case .item(let uri) = route, let id = ItemDeepLink.itemIdentifier(from: uri) {
            return .item(id)
        }
        return route
    }
    #endif
}

/// Mac Catalyst Spiti+ feature module embedding the shared `TTS29PlayerPane`,
/// `tts29://` URL routing, link unfurling, and sidebar miniplayer.
public struct TTS29Module: SpitiModule {
    public static let moduleID = "tts29"
    public let id = TTS29Module.moduleID

    public static var brandIcon: ExtensionIcon {
        #if canImport(TTS29PlaybackUI) && canImport(UIKit)
        if let image = TTS29AppIcon.uiImage {
            return .image(cacheKey: TTS29AppIcon.cacheKey, image: image)
        }
        #endif
        return .systemSymbol("waveform")
    }

    public init() {}

    @MainActor
    public func register(into host: ExtensionHost) {
        let state = host.processResources.resource(
            TTS29BridgeState.self,
            make: { TTS29BridgeState() },
            onTeardown: { $0.stopAll() }
        )
        let linkInvalidator = host.urls.linkInvalidator

        host.panes.register(
            TTS29PanePayload.self,
            presentation: { _, _, _ in
                PanePresentation(subtitle: nil, icon: Self.brandIcon)
            },
            duplicateForSplit: { _, payload, _ in payload },
            onClose: { paneIDs in
                state.stopClients(paneIDs)
            },
            makeInvalidPayloadView: { _ in
                AnyView(
                    ContentUnavailableView(
                        "Invalid TTS29 link",
                        systemImage: "waveform.slash",
                        description: Text("This tab is missing its pinned item identifier.")
                    )
                )
            },
            makeView: { payload, ctx in
                #if targetEnvironment(macCatalyst) && canImport(TTS29PlaybackUI) && canImport(TTS29PlayerBridge)
                let client = state.client(for: ctx.paneID, itemID: payload.itemID)
                return AnyView(
                    SpitiTTS29PaneWrapper(
                        paneID: ctx.paneID,
                        itemID: payload.itemID,
                        client: client,
                        onTitleChange: { newTitle in
                            if !newTitle.isEmpty, state.cachedTitlesByItemID[payload.itemID] != newTitle {
                                state.cachedTitlesByItemID[payload.itemID] = newTitle
                                linkInvalidator.invalidate()
                            }
                            ctx.updateTitle(newTitle)
                        }
                    )
                )
                #else
                return AnyView(
                    ContentUnavailableView(
                        "TTS29 unavailable",
                        systemImage: "waveform",
                        description: Text("Embedded TTS29 playback is available on macOS.")
                    )
                )
                #endif
            }
        )

        host.urls.register(
            schemes: ["tts29"],
            resolve: { url in state.resolveURL(url) },
            linkPresentation: { url in state.linkPresentation(for: url, invalidator: linkInvalidator) }
        )

        if host.sidebarAccessoriesEnabled {
            let sinkID = UUID()
            host.chrome.registerSidebarAccessory(moduleID: id) { active, sink in
                #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
                state.setSidebarAccessoryActive(active, id: sinkID, sink: sink)
                #else
                sink.replaceAccessories([])
                #endif
            }
            host.onShutdown {
                #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
                state.setSidebarAccessoryActive(false, id: sinkID, sink: nil)
                #endif
            }
        }
    }
}

#if targetEnvironment(macCatalyst) && canImport(TTS29PlaybackUI) && canImport(TTS29PlayerBridge)
private struct SpitiTTS29PaneWrapper: View {
    let paneID: UUID
    let itemID: String
    let client: RemotePlayerClient
    let onTitleChange: (String) -> Void

    @State private var childPath: [SpokenItem] = []
    @State private var lastReportedTitle: String?

    var body: some View {
        NavigationStack(path: $childPath) {
            rootContent
                .navigationDestination(for: SpokenItem.self) { child in
                    let live = resolveChild(id: child.id) ?? child
                    TTS29PlayerPane(
                        displayedItem: live,
                        state: client.state,
                        actions: makeActions()
                    )
                }
        }
        .onChange(of: childPath.count) { oldCount, newCount in
            if newCount < oldCount, newCount == 0, let root = client.rootItem {
                client.send(.resumeParentIfPaused(parentID: root.id))
            }
        }
        .onChange(of: client.rootItem?.subject, initial: true) { _, subject in
            guard let subject, !subject.isEmpty, subject != lastReportedTitle else { return }
            lastReportedTitle = subject
            onTitleChange(subject)
        }
    }

    @ViewBuilder
    private var rootContent: some View {
        if client.itemFound, let item = client.rootItem {
            TTS29PlayerPane(
                displayedItem: item,
                state: client.state,
                actions: makeActions()
            )
        } else {
            switch client.connectionState {
            case .connecting:
                ProgressView("Connecting to TTS29…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .disconnected:
                ContentUnavailableView {
                    Label("TTS29 is not running", systemImage: "waveform")
                } description: {
                    Text("Open TTS29 to play and inspect this update.")
                } actions: {
                    Button("Open TTS29") {
                        openExternal(ItemDeepLink.openWindowURL)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ExtensionTheme.primaryActionTint)
                }
            case .connected:
                ContentUnavailableView {
                    Label("Update not found", systemImage: "waveform.slash")
                } description: {
                    Text("TTS29 does not currently have item \(itemID) loaded.")
                } actions: {
                    Button("Open TTS29") {
                        openExternal(ItemDeepLink.openWindowURL)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func makeActions() -> PlayerPaneActions {
        client.actions(
            openChild: { child in childPath.append(child) },
            requestLogin: { openExternal(ItemDeepLink.openAccountURL) }
        )
    }

    private func resolveChild(id: String) -> SpokenItem? {
        guard let root = client.rootItem else { return nil }
        return ItemDeepLink.resolveItem(id: id, in: [root])
    }

    private func openExternal(_ url: URL) {
        #if canImport(UIKit)
        UIApplication.shared.open(url)
        #endif
    }
}
#endif

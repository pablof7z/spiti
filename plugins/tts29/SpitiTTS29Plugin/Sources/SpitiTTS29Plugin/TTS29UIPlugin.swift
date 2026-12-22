import Foundation
import Network
import SpitiPluginKit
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

/// Mac Catalyst Spiti+ plugin that embeds the shared `TTS29PlayerPane` (main
/// player + attachment pane, no item list or queue) pinned to a specific
/// `itemID` opened from `tts29://<id>` links.
@MainActor
public final class TTS29UIPlugin: SpitiUIPlugin, PluginPaneProviding, PluginURLHandling, PluginLinkPresentationProviding, PluginSidebarAccessoryProviding {
    public static let id = "tts29"
    public static let paneKind = "player"

    public static var brandIcon: PluginIcon {
        #if canImport(TTS29PlaybackUI) && canImport(UIKit)
        if let image = TTS29AppIcon.uiImage {
            return .image(cacheKey: TTS29AppIcon.cacheKey, image: image)
        }
        #endif
        return .systemSymbol("waveform")
    }

    @MainActor
    public final class ProcessState {
        var cachedTitlesByItemID: [String: String] = [:]
        var inFlightItemIDs: Set<String> = []
        var failedItemIDsAt: [String: TimeInterval] = [:]

        #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
        let transport: PlayerBridgeTransport
        var clients: [UUID: RemotePlayerClient] = [:]
        private var sidebarSinks: [UUID: PluginSidebarAccessorySink] = [:]
        private var activePlaybackSubID: UUID?
        private var lastActivePlayback: ActivePlaybackSnapshot?

        var isBridgeAvailable: Bool {
            PlayerBridgeDiscovery.readEndpoint() != nil
        }

        func registerSidebarSink(id: UUID, sink: PluginSidebarAccessorySink) {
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
        }

        func unregisterSidebarSink(id: UUID) {
            sidebarSinks.removeValue(forKey: id)
            if sidebarSinks.isEmpty, let subID = activePlaybackSubID {
                activePlaybackSubID = nil
                lastActivePlayback = nil
                transport.unsubscribeActivePlayback(id: subID)
            }
        }

        private static func makeSidebarAccessories(
            for snapshot: ActivePlaybackSnapshot?,
            transport: PlayerBridgeTransport
        ) -> [PluginSidebarAccessory] {
            guard let snapshot, snapshot.phase != .idle, snapshot.phase != .completed else {
                return []
            }
            let payload = TTS29PanePayload(itemID: snapshot.rootItemID)
            let descriptor = PluginPaneDescriptor(
                pluginID: TTS29UIPlugin.id,
                paneKind: TTS29UIPlugin.paneKind,
                payloadJSON: payload.encodedJSON(),
                title: snapshot.subject.isEmpty ? "TTS29" : snapshot.subject,
                systemImage: "waveform"
            )
            let isPlayingOrLoading = (snapshot.phase == .playing || snapshot.phase == .loading)
            let toggleAction = PluginSidebarAccessoryAction(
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
                PluginSidebarAccessory(
                    id: "miniplayer",
                    title: snapshot.subject.isEmpty ? "TTS29" : snapshot.subject,
                    subtitle: snapshot.subtitle,
                    icon: TTS29UIPlugin.brandIcon,
                    progress: progress,
                    primaryTarget: PluginNavigationTarget(
                        descriptor: descriptor,
                        dispositionSupport: .allPaneTargets(default: .newTab)
                    ),
                    actions: [toggleAction]
                ),
            ]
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
    }

    public let pluginID = TTS29UIPlugin.id
    public let displayName = "TTS29"

    private let processState: ProcessState
    private let registrationID = UUID()

    public init(processState: ProcessState? = nil) {
        self.processState = processState ?? ProcessState()
    }

    deinit {
        #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
        let id = registrationID
        let state = processState
        Task { @MainActor in
            state.unregisterSidebarSink(id: id)
        }
        #endif
    }

    // MARK: - PluginSidebarAccessoryProviding

    public func onSidebarAccessoryLifecycleChanged(
        active: Bool,
        context: any PluginHostContext,
        sink: PluginSidebarAccessorySink
    ) {
        #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
        if active {
            processState.registerSidebarSink(id: registrationID, sink: sink)
        } else {
            processState.unregisterSidebarSink(id: registrationID)
            sink.replaceAccessories([])
        }
        #else
        sink.replaceAccessories([])
        #endif
    }

    // MARK: - PluginLinkPresentationProviding

    public func linkPresentation(for url: URL, context: any PluginHostContext) -> PluginLinkPresentation? {
        #if canImport(TTS29PlaybackUI)
        guard case .item(let itemID) = Self.route(from: url) else { return nil }
        let cachedTitle = resolvedCachedTitle(for: itemID)
        if cachedTitle == nil {
            scheduleTitleFetchIfNeeded(for: itemID, context: context)
        }
        return PluginLinkPresentation(
            title: cachedTitle,
            subtitle: nil,
            icon: Self.brandIcon
        )
        #else
        return nil
        #endif
    }

    private func resolvedCachedTitle(for itemID: String) -> String? {
        let canonical = TTS29PanePayload.canonicalItemID(itemID)
        if let cached = processState.cachedTitlesByItemID[canonical], !cached.isEmpty {
            return cached
        }
        #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
        for client in processState.clients.values {
            if TTS29PanePayload.canonicalItemID(client.pinnedItemID) == canonical,
               let subject = client.rootItem?.subject, !subject.isEmpty {
                return subject
            }
        }
        #endif
        return nil
    }

    private func scheduleTitleFetchIfNeeded(for itemID: String, context: any PluginHostContext) {
        #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
        let canonical = TTS29PanePayload.canonicalItemID(itemID)
        guard !processState.inFlightItemIDs.contains(canonical) else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if let failedAt = processState.failedItemIDsAt[canonical], now - failedAt < 15 {
            return
        }
        processState.inFlightItemIDs.insert(canonical)
        Task.detached(priority: .utility) { [weak self, weak context] in
            let title = await Self.fetchItemTitleFromBridge(itemID: canonical)
            await MainActor.run {
                guard let self else { return }
                self.processState.inFlightItemIDs.remove(canonical)
                if let title, !title.isEmpty {
                    self.processState.failedItemIDsAt.removeValue(forKey: canonical)
                    if self.processState.cachedTitlesByItemID[canonical] != title {
                        self.processState.cachedTitlesByItemID[canonical] = title
                        context?.invalidateLinkPresentations()
                    }
                } else {
                    self.processState.failedItemIDsAt[canonical] = Date().timeIntervalSinceReferenceDate
                }
            }
        }
        #endif
    }

    #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
    private nonisolated static func fetchItemTitleFromBridge(itemID: String) async -> String? {
        guard let endpoint = PlayerBridgeDiscovery.readEndpoint(),
              let port = NWEndpoint.Port(rawValue: endpoint.port) else {
            return nil
        }
        let connection = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
        let queue = DispatchQueue(label: "app.pfer.spiti.tts29.link-title")
        defer { connection.cancel() }

        let connected: Bool = await withCheckedContinuation { cont in
            let lock = NSLock()
            var resumed = false
            func finish(_ ok: Bool) {
                lock.lock()
                defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                cont.resume(returning: ok)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + 2.0) { finish(false) }
            connection.start(queue: queue)
        }
        guard connected else { return nil }

        let encoder = JSONEncoder()
        guard let authData = try? encoder.encode(PlayerBridgeClientMessage.auth(token: endpoint.token)),
              let subData = try? encoder.encode(PlayerBridgeClientMessage.subscribe(itemID: itemID)) else {
            return nil
        }
        var payload = Data()
        payload.append(authData)
        payload.append(0x0A)
        payload.append(subData)
        payload.append(0x0A)

        let sent: Bool = await withCheckedContinuation { cont in
            connection.send(content: payload, completion: .contentProcessed { error in
                cont.resume(returning: error == nil)
            })
        }
        guard sent else { return nil }

        return await withCheckedContinuation { cont in
            let lock = NSLock()
            var resumed = false
            var buffer = Data()
            func finish(_ value: String?) {
                lock.lock()
                defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                cont.resume(returning: value)
            }
            queue.asyncAfter(deadline: .now() + 2.0) { finish(nil) }

            func readNext() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                    if let data, !data.isEmpty {
                        buffer.append(data)
                        while let newlineIndex = buffer.firstIndex(of: 0x0A) {
                            let line = buffer.prefix(upTo: newlineIndex)
                            buffer.removeSubrange(...newlineIndex)
                            if let msg = try? JSONDecoder().decode(PlayerBridgeServerMessage.self, from: line) {
                                switch msg {
                                case .snapshot(let snap):
                                    if snap.itemID == itemID {
                                        let subject = snap.rootItem?.subject.trimmingCharacters(in: .whitespacesAndNewlines)
                                        finish(subject?.isEmpty == false ? subject : nil)
                                        return
                                    }
                                case .activePlayback:
                                    break
                                }
                            }
                        }
                    }
                    if isComplete || error != nil {
                        finish(nil)
                        return
                    }
                    readNext()
                }
            }
            readNext()
        }
    }
    #endif

    // MARK: - PluginURLHandling

    public func resolveURL(_ url: URL) -> PluginURLResolution {
        #if canImport(TTS29PlaybackUI)
        guard url.scheme?.lowercased() == ItemDeepLink.scheme else { return .unhandled }
        guard let route = Self.route(from: url) else { return .invalid }
        guard case .item(let itemID) = route else { return .system }
        #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
        let payload = TTS29PanePayload(itemID: itemID)
        let title = resolvedCachedTitle(for: itemID) ?? "TTS29"
        let descriptor = PluginPaneDescriptor(
            pluginID: pluginID,
            paneKind: Self.paneKind,
            payloadJSON: payload.encodedJSON(),
            title: title,
            systemImage: "waveform"
        )
        return .pane(PluginURLPane(
            descriptor: descriptor,
            actionTitle: String(localized: "Open in TTS29 Tab"),
            dispositionSupport: .allPaneTargets(default: .newTab)
        ))
        #else
        return .system
        #endif
        #else
        return .unhandled
        #endif
    }

    #if canImport(TTS29PlaybackUI)
    private static func route(from url: URL) -> AppDeepLinkRoute? {
        let canonicalPrefix = "\(ItemDeepLink.scheme)://"
        let alternatePrefix = canonicalPrefix + "/"
        let spelling = url.absoluteString
        guard spelling.prefix(alternatePrefix.count).lowercased() == alternatePrefix else {
            return ItemDeepLink.route(from: url)
        }
        // Existing Spiti notes also use a triple-slash item URL.
        let canonicalSpelling = canonicalPrefix + String(spelling.dropFirst(alternatePrefix.count))
        guard let canonicalURL = URL(string: canonicalSpelling, encodingInvalidCharacters: false),
              canonicalURL.user == nil, canonicalURL.password == nil, canonicalURL.port == nil,
              case .item(let itemID) = ItemDeepLink.route(from: canonicalURL) else { return nil }
        return .item(itemID)
    }
    #endif

    // MARK: - PluginPaneProviding

    public func makePaneView(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        isActive: Bool,
        context: any PluginHostContext
    ) -> AnyView? {
        guard descriptor.pluginID == pluginID, descriptor.paneKind == Self.paneKind else {
            return nil
        }
        guard let payload = TTS29PanePayload.decode(from: descriptor.payloadJSON) else {
            return AnyView(
                ContentUnavailableView(
                    "Invalid TTS29 link",
                    systemImage: "waveform.slash",
                    description: Text("This tab is missing its pinned item identifier.")
                )
            )
        }
        #if targetEnvironment(macCatalyst) && canImport(TTS29PlaybackUI) && canImport(TTS29PlayerBridge)
        let client = clientForPane(paneID: paneID, itemID: payload.itemID)
        return AnyView(
            SpitiTTS29PaneWrapper(
                paneID: paneID,
                itemID: payload.itemID,
                client: client,
                onTitleChange: { [weak self] newTitle in
                    if let self, !newTitle.isEmpty, self.processState.cachedTitlesByItemID[payload.itemID] != newTitle {
                        self.processState.cachedTitlesByItemID[payload.itemID] = newTitle
                        context.invalidateLinkPresentations()
                    }
                    context.updatePluginPane(paneID: paneID, title: newTitle, payloadJSON: nil)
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

    public func panePresentation(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        context: any PluginHostContext
    ) -> PluginPanePresentation {
        PluginPanePresentation(subtitle: nil, icon: Self.brandIcon)
    }

    public func duplicateDescriptorForSplit(
        sourcePaneID: UUID,
        descriptor: PluginPaneDescriptor,
        context: any PluginHostContext
    ) -> PluginPaneDescriptor? {
        guard descriptor.pluginID == pluginID, descriptor.paneKind == Self.paneKind else {
            return nil
        }
        return descriptor
    }

    public func onPanesClosed(_ paneIDs: [UUID]) {
        #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
        for paneID in paneIDs {
            if let client = processState.clients.removeValue(forKey: paneID) {
                client.stop()
            }
        }
        #endif
    }

    #if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
    private func clientForPane(paneID: UUID, itemID: String) -> RemotePlayerClient {
        if let existing = processState.clients[paneID], existing.pinnedItemID == itemID {
            return existing
        }
        processState.clients[paneID]?.stop()
        let client = RemotePlayerClient(itemID: itemID, transport: processState.transport)
        client.start()
        processState.clients[paneID] = client
        return client
    }
    #endif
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
                    .tint(SpitiPluginTheme.primaryActionTint)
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

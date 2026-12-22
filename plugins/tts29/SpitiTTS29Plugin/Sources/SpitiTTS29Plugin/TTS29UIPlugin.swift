import Foundation
import SpitiPluginKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(TTS29PlaybackUI)
import TTS29PlaybackUI
#endif
#if targetEnvironment(macCatalyst) && canImport(TTS29PlayerBridge)
import TTS29PlayerBridge
#endif

/// Mac Catalyst Spiti+ plugin that embeds the shared `TTS29PlayerPane` (main
/// player + attachment pane, no item list or queue) pinned to a specific
/// `itemID` opened from `tts29://<id>` links.
@MainActor
public final class TTS29UIPlugin: SpitiUIPlugin, PluginPaneProviding, PluginURLHandling {
    public static let id = "tts29"
    public static let paneKind = "player"

    public let pluginID = TTS29UIPlugin.id
    public let displayName = "TTS29"

    private let processState: ProcessState

    public init(processState: ProcessState? = nil) {
        self.processState = processState ?? ProcessState()
    }

    public func resolveURL(_ url: URL) -> PluginURLResolution {
        #if canImport(TTS29PlaybackUI)
        guard url.scheme?.lowercased() == ItemDeepLink.scheme else { return .unhandled }
        guard let route = ItemDeepLink.route(from: url) else { return .invalid }
        guard case .item(let itemID) = route else { return .system }
        return resolveItemPane(itemID: itemID)
        #else
        return .unhandled
        #endif
    }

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
        return makePlayerPane(paneID: paneID, itemID: payload.itemID, context: context)
    }

    public func makePaneToolbar(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        maxWidth: CGFloat,
        context: any PluginHostContext
    ) -> AnyView? {
        guard descriptor.pluginID == pluginID, descriptor.paneKind == Self.paneKind else {
            return nil
        }
        return AnyView(
            HStack(spacing: 6) {
                Image(systemName: "waveform")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(descriptor.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: maxWidth, alignment: .leading)
        )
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
}

#if targetEnvironment(macCatalyst) && canImport(TTS29PlaybackUI) && canImport(TTS29PlayerBridge)
extension TTS29UIPlugin {
    @MainActor
    public final class ProcessState {
        var clients: [UUID: RemotePlayerClient] = [:]

        var isBridgeAvailable: Bool {
            PlayerBridgeDiscovery.readEndpoint() != nil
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

        public init() {}
    }

    private func resolveItemPane(itemID: String) -> PluginURLResolution {
        let descriptor = PluginPaneDescriptor(
            pluginID: pluginID,
            paneKind: Self.paneKind,
            payloadJSON: TTS29PanePayload(itemID: itemID).encodedJSON(),
            title: "TTS29",
            systemImage: "waveform"
        )
        return .pane(PluginURLPane(
            descriptor: descriptor,
            actionTitle: String(localized: "Open in TTS29 Tab"),
            disposition: .newTab
        ))
    }

    private func makePlayerPane(paneID: UUID, itemID: String, context: any PluginHostContext) -> AnyView {
        let client = clientForPane(paneID: paneID, itemID: itemID)
        return AnyView(
            SpitiTTS29PaneWrapper(
                paneID: paneID,
                itemID: itemID,
                client: client,
                onTitleChange: { newTitle in
                    context.updatePluginPane(paneID: paneID, title: newTitle, payloadJSON: nil)
                }
            )
        )
    }

    public func onPanesClosed(_ paneIDs: [UUID]) {
        for paneID in paneIDs {
            if let client = processState.clients.removeValue(forKey: paneID) {
                client.stop()
            }
        }
    }

    private func clientForPane(paneID: UUID, itemID: String) -> RemotePlayerClient {
        if let existing = processState.clients[paneID], existing.pinnedItemID == itemID {
            return existing
        }
        processState.clients[paneID]?.stop()
        let client = RemotePlayerClient(itemID: itemID)
        client.start()
        processState.clients[paneID] = client
        return client
    }
}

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
#else
extension TTS29UIPlugin {
    @MainActor
    public final class ProcessState {
        public init() {}
    }

    private func resolveItemPane(itemID: String) -> PluginURLResolution { .system }

    private func makePlayerPane(paneID: UUID, itemID: String, context: any PluginHostContext) -> AnyView {
        return AnyView(
            ContentUnavailableView(
                "TTS29 unavailable",
                systemImage: "waveform",
                description: Text("Embedded TTS29 playback is available on macOS.")
            )
        )
    }
}
#endif

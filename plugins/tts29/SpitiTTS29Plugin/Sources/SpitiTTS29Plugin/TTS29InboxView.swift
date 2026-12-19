import SpitiPluginKit
import SwiftUI
import TTS29PlaybackUI

/// Mounted read-only TTS29 inbox view (`resourceKind == "tts29.inbox"`).
struct TTS29InboxView: View {
    let logicalPath: String
    let context: any PluginHostContext

    @State private var payload: TTS29InboxPayload?
    @State private var cursor: String?
    @State private var errorMessage: String?
    @State private var isLoading = true

    var body: some View {
        Group {
            if let payload {
                if payload.items.isEmpty {
                    ContentUnavailableView(
                        "No TTS29 Briefings",
                        systemImage: "waveform",
                        description: Text("Items published to \(payload.groupID) will appear here.")
                    )
                } else {
                    List(payload.items) { item in
                        Button {
                            context.openPath(TTS29UIPlugin.itemLogicalPath(mountPath: logicalPath, itemID: item.id))
                        } label: {
                            inboxRow(for: item)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("tts29-inbox-row-\(item.id)")
                    }
                    .listStyle(.plain)
                }
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Couldn't Load TTS29 Inbox", systemImage: "waveform.slash")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Retry") {
                        Task { await loadInitial() }
                    }
                    .buttonStyle(.bordered)
                }
            } else if isLoading {
                ProgressView("Loading TTS29 briefings…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityIdentifier("tts29-inbox-view")
        .task(id: logicalPath) {
            await loadInitial()
            await pollLoop()
        }
    }

    private func inboxRow(for item: SpokenItem) -> some View {
        let rowAudio = RowAudioState(item: item, playbackFailure: nil)
        let accent = item.resolvedProjectIdentity?.baseColor ?? item.agentIdentity.baseColor
        return HStack(alignment: .top, spacing: 12) {
            RowAudioAvatar(
                identity: AgentIdentity(item),
                showsUnheard: !item.isHeard,
                audioState: rowAudio,
                size: 34
            )
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(!item.subject.isEmpty ? item.subject : (!item.summary.isEmpty ? item.summary : item.body))
                        .font(.headline)
                        .lineLimit(2)
                        .foregroundStyle(item.isHeard ? .secondary : .primary)
                    Spacer(minLength: 4)
                    RowAudioCue(audioState: rowAudio)
                }
                ItemContextLine(item: item)
                HStack(spacing: 6) {
                    ItemBadges(item: item)
                    ForEach(item.reactions) { reaction in
                        ReactionChip(reaction: reaction)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func loadInitial() async {
        isLoading = true
        errorMessage = nil
        do {
            let artifact = try await context.readVirtualResource(at: logicalPath)
            let decoded = try JSONDecoder().decode(TTS29InboxPayload.self, from: artifact.bytes)
            payload = decoded
            cursor = artifact.cursor
            isLoading = false
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func pollLoop() async {
        while !Task.isCancelled {
            do {
                if let delta = try await context.pollVirtualDelta(
                    at: logicalPath,
                    sinceCursor: cursor,
                    timeoutMs: 20_000
                ) {
                    cursor = delta.cursor
                    if let bytes = delta.payload?.bytes,
                       let decoded = try? JSONDecoder().decode(TTS29InboxPayload.self, from: bytes) {
                        payload = decoded
                        errorMessage = nil
                    }
                }
            } catch {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

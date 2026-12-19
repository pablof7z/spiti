import SpitiPluginKit
import SwiftUI
import TTS29PlaybackUI

/// Mounted read-only TTS29 item viewer (`resourceKind == "tts29.item"`).
///
/// Wraps `TTS29PlaybackUI.NowPlayingView` and `MarkdownAttachmentPlayerView`
/// directly inside a Spiti+ document pane with a pane-scoped `PlaybackController`,
/// live `poll_delta` hydration, and signed NIP-29 write-back via `invoke`.
struct TTS29ItemPaneView: View {
    let logicalPath: String
    let context: any PluginHostContext

    @State private var payload: TTS29ItemPayload?
    @State private var cursor: String?
    @State private var errorMessage: String?
    @State private var isLoading = true
    @State private var playback = PlaybackController()
    @State private var path: [PlayerRoute] = []
    @State private var isFollowingTranscript = true
    @State private var followTrigger = 0
    @State private var answerSubmission: AnswerSubmission?
    @State private var actionError: String?

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let payload {
                    playerView(for: payload.item, payload: payload)
                } else if let errorMessage {
                    ContentUnavailableView {
                        Label("Update Unavailable", systemImage: "waveform")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("Retry") {
                            Task { await loadInitial() }
                        }
                        .buttonStyle(.bordered)
                    }
                    .accessibilityIdentifier("tts29-item-unavailable")
                } else if isLoading {
                    ProgressView("Loading TTS29 briefing…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationDestination(for: PlayerRoute.self) { route in
                switch route {
                case let .item(childID):
                    if let payload, let child = findItem(id: childID, in: payload.item) {
                        playerView(for: child, payload: payload)
                    } else {
                        ContentUnavailableView("Update Unavailable", systemImage: "waveform")
                    }
                case let .markdownAttachment(attachmentRoute):
                    MarkdownAttachmentPlayerView(
                        route: attachmentRoute,
                        parent: payload?.item,
                        usesCustomWindowChrome: false,
                        onBack: nil,
                        onOpenChild: { child in
                            path.append(.item(child.id))
                        },
                        onOpenMarkdownAttachment: { attachment in
                            path.append(
                                .markdownAttachment(
                                    MarkdownAttachmentRoute(
                                        parentID: attachmentRoute.parentID,
                                        attachment: attachment
                                    )
                                )
                            )
                        }
                    )
                }
            }
        }
        .accessibilityIdentifier("tts29-item-pane")
        .toolbar {
            if let payload {
                ToolbarItemGroup(placement: .primaryAction) {
                    if !isFollowingTranscript {
                        Button {
                            followTrigger += 1
                        } label: {
                            Label("Follow", systemImage: "text.line.first.and.arrowtriangle.forward")
                        }
                        .accessibilityIdentifier("tts29-resume-follow")
                    }
                    Menu {
                        Button {
                            Task {
                                await invokeAction(
                                    actionID: "set_archived",
                                    payload: ["archived": !payload.item.isManuallyArchived]
                                )
                            }
                        } label: {
                            Label(
                                payload.item.isManuallyArchived ? "Unarchive" : "Archive",
                                systemImage: payload.item.isManuallyArchived ? "tray.and.arrow.up" : "archivebox"
                            )
                        }
                        Button {
                            Task {
                                await invokeAction(actionID: "regenerate_audio", payload: [:])
                            }
                        } label: {
                            Label("Regenerate Audio", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Label("TTS29 Actions", systemImage: "waveform.circle")
                    }
                    .accessibilityIdentifier("tts29-item-actions")
                }
            }
        }
        .alert("TTS29 Action Failed", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .task(id: logicalPath) {
            configurePlaybackCallbacks()
            await loadInitial()
            await pollLoop()
        }
        .onDisappear {
            // KISS: pane-scoped playback stops cleanly when the pane closes.
            playback.stop()
        }
    }

    private func playerView(for item: SpokenItem, payload: TTS29ItemPayload) -> some View {
        let identity: IdentitySnapshot = if let pubkey = payload.signedInPubkey, !pubkey.isEmpty {
            IdentitySnapshot(phase: .signedIn, pubkey: pubkey, error: nil)
        } else {
            .signedOut
        }
        return NowPlayingView(
            item: item,
            playback: playback,
            identity: identity,
            submission: answerSubmission,
            sessionNavigation: .default,
            upcomingItems: [],
            usesCustomWindowChrome: false,
            showsTitleInBody: true,
            onBack: nil,
            onInteraction: {},
            onOpenChild: { child in
                path.append(.item(child.id))
            },
            onOpenMarkdownAttachment: { attachment in
                path.append(
                    .markdownAttachment(
                        MarkdownAttachmentRoute(parentID: item.id, attachment: attachment)
                    )
                )
            },
            onOpenAttachment: nil,
            selectedAttachmentID: nil,
            onLogin: {},
            onSubmitAnswer: { answers in
                Task { await submitAnswers(answers, for: item) }
            },
            onJumpSession: {},
            followTrigger: followTrigger,
            onFollowingChange: { isFollowingTranscript = $0 }
        )
    }

    private func configurePlaybackCallbacks() {
        playback.onMarkedHeard = { _ in
            Task { @MainActor in
                await invokeAction(actionID: "mark_heard", payload: [:])
            }
        }
    }

    private func loadInitial() async {
        isLoading = true
        errorMessage = nil
        do {
            let artifact = try await context.readVirtualResource(at: logicalPath)
            let decoded = try JSONDecoder().decode(TTS29ItemPayload.self, from: artifact.bytes)
            payload = decoded
            cursor = artifact.cursor
            playback.synchronize(with: [decoded.item])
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
                       let decoded = try? JSONDecoder().decode(TTS29ItemPayload.self, from: bytes) {
                        payload = decoded
                        errorMessage = nil
                        playback.synchronize(with: [decoded.item])
                    }
                }
            } catch {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func makeSubmission(itemID: String, phase: String, error: String?) -> AnswerSubmission? {
        var dict: [String: Any] = ["item_id": itemID, "phase": phase]
        if let error { dict["error"] = error }
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return try? JSONDecoder().decode(AnswerSubmission.self, from: data)
    }

    private func submitAnswers(_ answers: [QuestionAnswer], for item: SpokenItem) async {
        answerSubmission = makeSubmission(itemID: item.id, phase: "submitting", error: nil)
        do {
            struct Payload: Encodable {
                let answers: [QuestionAnswer]
            }
            let data = try JSONEncoder().encode(Payload(answers: answers))
            let json = String(data: data, encoding: .utf8) ?? "{}"
            let result = try await context.invokeVirtualAction(
                at: logicalPath,
                actionID: "submit_answer",
                payloadJSON: json
            )
            if let bytes = result.updatedPayload?.bytes,
               let decoded = try? JSONDecoder().decode(TTS29ItemPayload.self, from: bytes) {
                payload = decoded
                playback.synchronize(with: [decoded.item])
            }
            answerSubmission = nil
        } catch {
            answerSubmission = makeSubmission(
                itemID: item.id,
                phase: "failed",
                error: error.localizedDescription
            )
        }
    }

    private func invokeAction(actionID: String, payload body: [String: Any]) async {
        do {
            let data = try JSONSerialization.data(withJSONObject: body)
            let json = String(data: data, encoding: .utf8) ?? "{}"
            let result = try await context.invokeVirtualAction(
                at: logicalPath,
                actionID: actionID,
                payloadJSON: json
            )
            if let bytes = result.updatedPayload?.bytes,
               let decoded = try? JSONDecoder().decode(TTS29ItemPayload.self, from: bytes) {
                self.payload = decoded
                playback.synchronize(with: [decoded.item])
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func findItem(id: String, in root: SpokenItem) -> SpokenItem? {
        if root.id == id { return root }
        for child in root.children {
            if let found = findItem(id: id, in: child) { return found }
        }
        for prev in root.previousVersions {
            if let found = findItem(id: id, in: prev) { return found }
        }
        return nil
    }
}

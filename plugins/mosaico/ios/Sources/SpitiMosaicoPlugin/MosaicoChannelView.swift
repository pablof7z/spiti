import SpitiPluginKit
import SwiftUI

/// Native chat timeline + `MosaicoReplyComposer` for mounted and `mosaico://` channels.
public struct MosaicoChannelView: View {
    public let source: MosaicoChannelSource
    public let context: any PluginHostContext
    public let initialTargetHandle: String?
    @ObservedObject private var localSettings = MosaicoLocalSettingsStore.shared
    @State private var payload: MosaicoChannelPayload?
    @State private var errorMessage: String?
    @State private var selectedTarget: String = ""
    @State private var isLoading: Bool
    @State private var loadedKey: String?
    @State private var reloadNonce: Int = 0

    @MainActor
    public init(
        logicalPath: String,
        context: any PluginHostContext,
        initialPayload: MosaicoChannelPayload? = nil,
        initialError: String? = nil,
        initialTargetHandle: String? = nil
    ) {
        self.init(
            source: .mounted(logicalPath: logicalPath),
            context: context,
            initialPayload: initialPayload,
            initialError: initialError,
            initialTargetHandle: initialTargetHandle
        )
    }

    @MainActor
    public init(
        source: MosaicoChannelSource,
        context: any PluginHostContext,
        initialPayload: MosaicoChannelPayload? = nil,
        initialError: String? = nil,
        initialTargetHandle: String? = nil
    ) {
        self.source = source
        self.context = context
        let normalizedInitial = initialTargetHandle
            .map(MosaicoUIPlugin.normalizeAgentHandle)
            .flatMap { $0.isEmpty ? nil : $0 }
        self.initialTargetHandle = normalizedInitial
        let rev = MosaicoLocalSettingsStore.shared.revision
        _payload = State(initialValue: initialPayload)
        _errorMessage = State(initialValue: initialError)
        _selectedTarget = State(initialValue: normalizedInitial ?? initialPayload?.onlineAgents.first?.handle ?? "")
        _isLoading = State(initialValue: initialPayload == nil && initialError == nil)
        _loadedKey = State(initialValue: (initialPayload != nil || initialError != nil) ? "\(source.identityKey)#\(rev)#0" : nil)
    }

    public var body: some View {
        Group {
            if let payload {
                let entries = MosaicoChatEntry.buildEntries(from: payload.messages)
                let effectiveTarget = selectedTarget.isEmpty ? payload.onlineAgents.first?.handle : selectedTarget
                VStack(spacing: 0) {
                    if payload.messages.isEmpty {
                        ContentUnavailableView(
                            "No Messages",
                            systemImage: "bubble.left.and.text.bubble.right",
                            description: Text("No messages cached for \(payload.channel).")
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    if !payload.about.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        Text(payload.about)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .frame(maxWidth: .infinity, alignment: .center)
                                            .padding(.bottom, 8)
                                    }

                                    ForEach(entries) { entry in
                                        if entry.showDaySeparator && entry.message.createdAt > 0 {
                                            MosaicoChatDaySeparator(timestamp: entry.message.createdAt)
                                        }
                                        MosaicoMessageRow(
                                            message: entry.message,
                                            isGroupedWithPrevious: entry.isGroupedWithPrevious,
                                            isGroupedWithNext: entry.isGroupedWithNext,
                                            onAnswer: answerQuestion
                                        )
                                        .id(entry.id)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                            }
                            .background(Color(.systemBackground))
                            .defaultScrollAnchor(.bottom)
                            .onAppear {
                                if let lastID = entries.last?.id {
                                    proxy.scrollTo(lastID, anchor: .bottom)
                                }
                            }
                            .onChange(of: entries.last?.id) { _, newLastID in
                                guard let newLastID else { return }
                                withAnimation(.easeOut(duration: 0.2)) {
                                    proxy.scrollTo(newLastID, anchor: .bottom)
                                }
                            }
                        }
                    }

                    Divider()

                    MosaicoReplyComposer(
                        targetHandle: effectiveTarget,
                        placeholder: effectiveTarget.map { "Message @\($0) in \(payload.channel)…" } ?? "No online agents in \(payload.channel)",
                        availableTargets: payload.onlineAgents,
                        onSelectTarget: { selectedTarget = $0 },
                        onSend: sendReply
                    )
                }
                .navigationTitle(payload.channel)
            } else if isLoading {
                ProgressView("Loading channel…")
            } else {
                ContentUnavailableView {
                    Label("Mosaico Unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage ?? "Configure your Mosaico relay in Settings → Mosaico to view live channels.")
                } actions: {
                    Button("Retry") {
                        reloadNonce &+= 1
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SpitiPluginTheme.primaryActionTint)
                }
            }
        }
        .onChange(of: initialTargetHandle) { _, newTarget in
            selectedTarget = newTarget ?? payload?.onlineAgents.first?.handle ?? ""
        }
        .task(id: "\(source.identityKey)#\(localSettings.revision)#\(reloadNonce)") {
            let key = "\(source.identityKey)#\(localSettings.revision)#\(reloadNonce)"
            if loadedKey != key {
                loadedKey = key
                payload = nil
                errorMessage = nil
                selectedTarget = initialTargetHandle ?? ""
                isLoading = true
            }
            await observeChannel(key: key)
        }
    }

    @MainActor
    private func observeChannel(key: String) async {
        let stream = MosaicoResourceClient.subscribeChannel(source: source, context: context)
        var receivedRevision = false
        do {
            for try await _ in stream {
                guard !Task.isCancelled, loadedKey == key else { return }
                receivedRevision = true
                let loaded: TypedVirtualResource<MosaicoChannelPayload>
                if let existing = payload {
                    loaded = try await MosaicoResourceClient.readChannelDelta(
                        source: source,
                        existing: existing,
                        context: context
                    )
                } else {
                    loaded = try await MosaicoResourceClient.readChannel(source: source, context: context)
                }
                guard !Task.isCancelled, loadedKey == key else { return }
                payload = loaded.payload
                if selectedTarget.isEmpty {
                    selectedTarget = initialTargetHandle ?? loaded.payload.onlineAgents.first?.handle ?? ""
                }
                errorMessage = nil
                isLoading = false
            }
            guard !Task.isCancelled, loadedKey == key else { return }
            isLoading = false
            if !receivedRevision, payload == nil, errorMessage == nil {
                errorMessage = "Mosaico stream closed before loading channel data."
            }
        } catch is CancellationError {
            return
        } catch let error as PluginTransportError {
            guard !Task.isCancelled, loadedKey == key else { return }
            switch error {
            case .unavailable(let detail), .providerFailure(let detail):
                errorMessage = detail
            case .unsupported:
                errorMessage = error.localizedDescription
            }
            isLoading = false
        } catch {
            guard !Task.isCancelled, loadedKey == key else { return }
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    @MainActor
    private func sendReply(target: String, message: String) async -> String? {
        let res = await MosaicoResourceClient.invokeChannelAction(
            .reply(target: target, message: message),
            source: source,
            context: context
        )
        if let updated = res.updated {
            payload = updated
        }
        return res.error
    }

    @MainActor
    private func answerQuestion(
        questionEventID: String,
        answers: [MosaicoQuestionAnswer]
    ) async -> String? {
        let res = await MosaicoResourceClient.invokeChannelAction(
            .answer(questionEventID: questionEventID, answers: answers),
            source: source,
            context: context
        )
        if let updated = res.updated {
            payload = updated
        }
        return res.error
    }
}

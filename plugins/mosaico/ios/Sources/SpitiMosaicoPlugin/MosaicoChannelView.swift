import SpitiPluginKit
import SwiftUI

/// Native chat timeline + `MosaicoReplyComposer` for mounted and `mosaico://` channels.
public struct MosaicoChannelView: View {
    public let source: MosaicoChannelSource
    public let context: any PluginHostContext
    public let initialTargetHandle: String?
    private let usesLinkedAgent: Bool
    @ObservedObject private var localSettings = MosaicoLocalSettingsStore.shared
    @State private var payload: MosaicoChannelPayload?
    @State private var errorMessage: String?
    @State private var selectedTarget: String = ""
    @State private var isLoading: Bool
    @State private var loadedKey: String?
    @State private var lastCursor: String?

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
        initialTargetHandle: String? = nil,
        usesLinkedAgent: Bool = false
    ) {
        self.source = source
        self.context = context
        let normalizedInitial = initialTargetHandle
            .map(MosaicoUIPlugin.normalizeAgentHandle)
            .flatMap { $0.isEmpty ? nil : $0 }
        self.initialTargetHandle = normalizedInitial
        self.usesLinkedAgent = usesLinkedAgent
        let rev = MosaicoLocalSettingsStore.shared.revision
        _payload = State(initialValue: initialPayload)
        _errorMessage = State(initialValue: initialError)
        _selectedTarget = State(initialValue: usesLinkedAgent ? "" : normalizedInitial ?? initialPayload?.onlineAgents.first?.handle ?? "")
        _isLoading = State(initialValue: initialPayload == nil && initialError == nil)
        _loadedKey = State(initialValue: (initialPayload != nil || initialError != nil) ? "\(source.identityKey)#\(rev)" : nil)
    }

    public var body: some View {
        Group {
            if let payload {
                let entries = MosaicoChatEntry.buildEntries(from: payload.messages)
                let usesLinkedRecipient = usesLinkedAgent && selectedTarget.isEmpty
                let effectiveTarget = usesLinkedRecipient ? nil : selectedTarget.isEmpty ? payload.onlineAgents.first?.handle : selectedTarget
                let targetLabel = usesLinkedRecipient ? String(localized: "Linked agent") : effectiveTarget.map { "@\($0)" }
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
                        targetLabel: targetLabel,
                        usesLinkedRecipient: usesLinkedRecipient,
                        placeholder: targetLabel.map { "Message \($0) in \(payload.channel)…" } ?? "No online agents in \(payload.channel)",
                        availableTargets: payload.onlineAgents,
                        onSelectTarget: { selectedTarget = $0 },
                        onSend: sendReply
                    )
                }
                .navigationTitle(payload.channel)
            } else if isLoading {
                ProgressView("Loading channel…")
            } else {
                ContentUnavailableView(
                    "Mosaico Unavailable",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage ?? "Configure your Mosaico relay in Settings → Mosaico to view live channels.")
                )
            }
        }
        .onChange(of: initialTargetHandle) { _, newTarget in
            if let newTarget, !newTarget.isEmpty {
                selectedTarget = newTarget
            }
        }
        .task(id: "\(source.identityKey)#\(localSettings.revision)") {
            let key = "\(source.identityKey)#\(localSettings.revision)"
            if loadedKey != key {
                loadedKey = key
                payload = nil
                errorMessage = nil
                selectedTarget = initialTargetHandle ?? ""
                lastCursor = nil
                await reload()
            }
            if payload != nil {
                await pollLoop()
            }
        }
    }

    @MainActor
    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let loaded = try await source.read(context: context)
            payload = loaded.payload
            lastCursor = loaded.cursor
            if selectedTarget.isEmpty && !usesLinkedAgent {
                selectedTarget = initialTargetHandle ?? loaded.payload.onlineAgents.first?.handle ?? ""
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func pollLoop() async {
        await MosaicoDeltaPoller.pollLoop(currentCursor: { lastCursor }, next: { cursor in
            try await source.poll(context: context, sinceCursor: cursor)
        }, onUpdate: { incoming, cursor in
            lastCursor = cursor
            payload = incoming
            if selectedTarget.isEmpty && !usesLinkedAgent {
                selectedTarget = initialTargetHandle ?? incoming.onlineAgents.first?.handle ?? ""
            }
        })
    }

    @MainActor
    private func sendReply(target: String?, message: String) async -> String? {
        let res = await source.sendReply(context: context, target: target, message: message)
        if let updated = res.updated {
            payload = updated
        }
        if let cursor = res.cursor {
            lastCursor = cursor
        }
        return res.error
    }

    @MainActor
    private func answerQuestion(
        questionEventID: String,
        answers: [MosaicoQuestionAnswer]
    ) async -> String? {
        let res = await source.answerQuestion(
            context: context,
            questionEventID: questionEventID,
            answers: answers
        )
        if let updated = res.updated {
            payload = updated
        }
        if let cursor = res.cursor {
            lastCursor = cursor
        }
        return res.error
    }
}

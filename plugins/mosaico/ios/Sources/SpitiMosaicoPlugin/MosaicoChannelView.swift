import SpitiPluginKit
import SwiftUI

/// Native chat timeline + `MosaicoReplyComposer` for mounted Mosaico channels.
public struct MosaicoChannelView: View {
    public let logicalPath: String
    public let context: any PluginHostContext
    @ObservedObject private var localSettings = MosaicoLocalSettingsStore.shared
    @State private var payload: MosaicoChannelPayload?
    @State private var errorMessage: String?
    @State private var selectedTarget: String = ""
    @State private var isLoading: Bool
    @State private var loadedPath: String?
    @State private var lastCursor: String?

    @MainActor
    public init(
        logicalPath: String,
        context: any PluginHostContext,
        initialPayload: MosaicoChannelPayload? = nil,
        initialError: String? = nil
    ) {
        self.logicalPath = logicalPath
        self.context = context
        let rev = MosaicoLocalSettingsStore.shared.revision
        _payload = State(initialValue: initialPayload)
        _errorMessage = State(initialValue: initialError)
        _selectedTarget = State(initialValue: initialPayload?.onlineAgents.first?.handle ?? "")
        _isLoading = State(initialValue: initialPayload == nil && initialError == nil)
        _loadedPath = State(initialValue: (initialPayload != nil || initialError != nil) ? "\(logicalPath)#\(rev)" : nil)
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
                ContentUnavailableView(
                    "Mosaico Unavailable",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage ?? "Configure your Mosaico relay in Settings → Mosaico to view live channels.")
                )
            }
        }
        .task(id: "\(logicalPath)#\(localSettings.revision)") {
            if loadedPath != "\(logicalPath)#\(localSettings.revision)" {
                loadedPath = "\(logicalPath)#\(localSettings.revision)"
                payload = nil
                errorMessage = nil
                selectedTarget = ""
                lastCursor = nil
                await reload()
            }
            if payload != nil {
                await MosaicoDeltaPoller.pollLoop(
                    context: context,
                    logicalPath: logicalPath,
                    currentCursor: { lastCursor }
                ) { (decoded: MosaicoChannelPayload, cursor: String) in
                    lastCursor = cursor
                    payload = decoded
                    if selectedTarget.isEmpty {
                        selectedTarget = decoded.onlineAgents.first?.handle ?? ""
                    }
                }
            }
        }
    }

    @MainActor
    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let artifact = try await context.readVirtualResource(at: logicalPath)
            let decoded = try JSONDecoder().decode(MosaicoChannelPayload.self, from: artifact.bytes)
            payload = decoded
            lastCursor = artifact.cursor
            if selectedTarget.isEmpty {
                selectedTarget = decoded.onlineAgents.first?.handle ?? ""
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func sendReply(target: String, message: String) async -> String? {
        do {
            let body = try JSONSerialization.data(
                withJSONObject: ["target": target, "message": message]
            )
            let json = String(data: body, encoding: .utf8) ?? "{}"
            let result = try await context.invokeVirtualAction(
                at: logicalPath,
                actionID: "send_to_session",
                payloadJSON: json
            )
            if let updated = result.updatedPayload,
               let decoded = try? JSONDecoder().decode(MosaicoChannelPayload.self, from: updated.bytes) {
                payload = decoded
                if let cursor = updated.cursor {
                    lastCursor = cursor
                }
            }
            return result.ok ? nil : (result.message ?? "Send failed")
        } catch {
            return error.localizedDescription
        }
    }

    @MainActor
    private func answerQuestion(
        questionEventID: String,
        answers: [MosaicoQuestionAnswer]
    ) async -> String? {
        await MosaicoDeltaPoller.invokeAnswerQuestion(
            context: context,
            logicalPath: logicalPath,
            questionEventID: questionEventID,
            answers: answers
        ) { (decoded: MosaicoChannelPayload, cursor: String?) in
            payload = decoded
            if let cursor {
                lastCursor = cursor
            }
        }
    }
}

import SpitiPluginKit
import SwiftUI

/// Virtual session resource view composing `MosaicoSessionDetailView`.
public struct MosaicoSessionView: View {
    public let logicalPath: String
    public let context: any PluginHostContext
    @ObservedObject private var localSettings = MosaicoLocalSettingsStore.shared
    @State private var payload: MosaicoSessionPayload?
    @State private var errorMessage: String?
    @State private var isLoading: Bool
    @State private var loadedPath: String?
    @State private var lastCursor: String?

    @MainActor
    public init(
        logicalPath: String,
        context: any PluginHostContext,
        initialPayload: MosaicoSessionPayload? = nil,
        initialError: String? = nil
    ) {
        self.logicalPath = logicalPath
        self.context = context
        let rev = MosaicoLocalSettingsStore.shared.revision
        _payload = State(initialValue: initialPayload)
        _errorMessage = State(initialValue: initialError)
        _isLoading = State(initialValue: initialPayload == nil && initialError == nil)
        _loadedPath = State(initialValue: (initialPayload != nil || initialError != nil) ? "\(logicalPath)#\(rev)" : nil)
    }

    public var body: some View {
        Group {
            if isLoading {
                ProgressView("Loading session…")
            } else {
                MosaicoSessionDetailView(
                    session: payload,
                    errorMessage: errorMessage,
                    onSend: sendReply,
                    onAnswer: answerQuestion
                )
            }
        }
        .navigationTitle(payload.map { "@\($0.handle)" } ?? "Session")
        .task(id: "\(logicalPath)#\(localSettings.revision)") {
            if loadedPath != "\(logicalPath)#\(localSettings.revision)" {
                loadedPath = "\(logicalPath)#\(localSettings.revision)"
                payload = nil
                errorMessage = nil
                lastCursor = nil
                await reload()
            }
            if payload != nil {
                await MosaicoDeltaPoller.pollLoop(
                    currentCursor: { lastCursor },
                    next: { cursor in
                        guard let delta = try await MosaicoResourceClient.pollSession(
                            at: logicalPath,
                            sinceCursor: cursor,
                            context: context
                        ) else {
                            return nil
                        }
                        return (delta.payload, delta.cursor)
                    },
                    onUpdate: { (decoded: MosaicoSessionPayload, cursor: String) in
                        lastCursor = cursor
                        payload = decoded
                    }
                )
            }
        }
    }

    @MainActor
    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let resource = try await MosaicoResourceClient.readSession(at: logicalPath, context: context)
            payload = resource.payload
            lastCursor = resource.cursor
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func sendReply(target: String, message: String) async -> String? {
        await invoke(.reply(target: target, message: message))
    }

    @MainActor
    private func answerQuestion(questionEventID: String, answers: [MosaicoQuestionAnswer]) async -> String? {
        await invoke(.answer(questionEventID: questionEventID, answers: answers))
    }

    @MainActor
    private func invoke(_ action: MosaicoResourceAction) async -> String? {
        let result = await MosaicoResourceClient.invokeSessionAction(action, at: logicalPath, context: context)
        if let updated = result.updated { payload = updated }
        if let cursor = result.cursor { lastCursor = cursor }
        return result.error
    }
}

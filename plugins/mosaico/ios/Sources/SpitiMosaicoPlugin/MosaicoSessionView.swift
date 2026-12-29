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
    @State private var reloadNonce: Int = 0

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
        _loadedPath = State(initialValue: (initialPayload != nil || initialError != nil) ? "\(logicalPath)#\(rev)#0" : nil)
    }

    public var body: some View {
        Group {
            if isLoading {
                ProgressView("Loading session…")
            } else if payload == nil {
                ContentUnavailableView {
                    Label("Mosaico Session Unavailable", systemImage: "terminal")
                } description: {
                    Text(errorMessage ?? "Could not reach the configured Mosaico relay. Check Settings → Mosaico.")
                } actions: {
                    Button("Retry") {
                        reloadNonce &+= 1
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SpitiPluginTheme.primaryActionTint)
                }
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
        .task(id: "\(logicalPath)#\(localSettings.revision)#\(reloadNonce)") {
            let key = "\(logicalPath)#\(localSettings.revision)#\(reloadNonce)"
            if loadedPath != key {
                loadedPath = key
                payload = nil
                errorMessage = nil
                isLoading = true
            }
            await observeSession(key: key)
        }
    }

    @MainActor
    private func observeSession(key: String) async {
        let stream = MosaicoResourceClient.subscribeSession(logicalPath: logicalPath, context: context)
        var receivedRevision = false
        do {
            for try await _ in stream {
                guard !Task.isCancelled, loadedPath == key else { return }
                receivedRevision = true
                let resource = try await MosaicoResourceClient.readSession(at: logicalPath, context: context)
                guard !Task.isCancelled, loadedPath == key else { return }
                payload = resource.payload
                errorMessage = nil
                isLoading = false
            }
            guard !Task.isCancelled, loadedPath == key else { return }
            isLoading = false
            if !receivedRevision, payload == nil, errorMessage == nil {
                errorMessage = "Mosaico stream closed before loading session data."
            }
        } catch is CancellationError {
            return
        } catch let error as PluginTransportError {
            guard !Task.isCancelled, loadedPath == key else { return }
            switch error {
            case .unavailable(let detail), .providerFailure(let detail):
                errorMessage = detail
            case .unsupported:
                errorMessage = error.localizedDescription
            }
            isLoading = false
        } catch {
            guard !Task.isCancelled, loadedPath == key else { return }
            errorMessage = error.localizedDescription
            isLoading = false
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
        return result.error
    }
}

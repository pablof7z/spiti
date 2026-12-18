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
                    onSend: sendReply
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
            while !Task.isCancelled && payload != nil {
                if let delta = try? await context.pollVirtualDelta(
                    at: logicalPath,
                    sinceCursor: lastCursor,
                    timeoutMs: 3000
                ) {
                    lastCursor = delta.cursor
                    if let updated = delta.payload,
                       let decoded = try? JSONDecoder().decode(MosaicoSessionPayload.self, from: updated.bytes) {
                        payload = decoded
                    }
                } else {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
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
            payload = try JSONDecoder().decode(MosaicoSessionPayload.self, from: artifact.bytes)
            lastCursor = artifact.cursor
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
               let decoded = try? JSONDecoder().decode(MosaicoSessionPayload.self, from: updated.bytes) {
                payload = decoded
            }
            return result.ok ? nil : (result.message ?? "Send failed")
        } catch {
            return error.localizedDescription
        }
    }
}

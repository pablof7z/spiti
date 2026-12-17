import SpitiPluginKit
import SwiftUI

/// Docked `.inspector(isPresented:)` tab anchored to the active note's `mosaico-agent`.
/// Thin wrapper composing shared `MosaicoSessionDetailView`.
public struct MosaicoInspectorView: View {
    public let noteLogicalPath: String
    public let context: any PluginHostContext
    @State private var session: MosaicoSessionPayload?
    @State private var sessionLogicalPath: String?
    @State private var errorMessage: String?
    @State private var isLoading: Bool
    @State private var loadedNotePath: String?

    public init(
        noteLogicalPath: String,
        context: any PluginHostContext,
        initialSession: MosaicoSessionPayload? = nil,
        initialError: String? = nil
    ) {
        self.noteLogicalPath = noteLogicalPath
        self.context = context
        _session = State(initialValue: initialSession)
        _errorMessage = State(initialValue: initialError)
        _isLoading = State(initialValue: initialSession == nil && initialError == nil)
        _loadedNotePath = State(initialValue: (initialSession != nil || initialError != nil) ? noteLogicalPath : nil)
    }

    public var body: some View {
        Group {
            if isLoading {
                ProgressView("Loading agent…")
            } else if session != nil {
                MosaicoSessionDetailView(
                    session: session,
                    errorMessage: errorMessage,
                    onSend: sendReply
                )
            } else {
                ContentUnavailableView(
                    "No Bound Mosaico Agent",
                    systemImage: "bubble.left.and.text.bubble.right",
                    description: Text(
                        errorMessage
                            ?? "Set a `mosaico-agent` property on this note to reply directly from the inspector."
                    )
                )
            }
        }
        .task(id: noteLogicalPath) {
            guard loadedNotePath != noteLogicalPath else { return }
            loadedNotePath = noteLogicalPath
            session = nil
            sessionLogicalPath = nil
            errorMessage = nil
            await reload()
        }
    }

    @MainActor
    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        let props = context.noteProperties(for: noteLogicalPath)
        guard let rawHandle = props["mosaico-agent"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHandle.isEmpty else {
            errorMessage = "No `mosaico-agent` assigned to this note."
            return
        }
        let handle = rawHandle.hasPrefix("@") ? String(rawHandle.dropFirst()) : rawHandle
        guard let mount = MosaicoUIPlugin.nearestMount(for: noteLogicalPath, context: context) else {
            errorMessage = "No Mosaico mount configured for this group."
            return
        }
        let targetPath = "\(mount.logicalPath)/sessions/\(handle)"
        sessionLogicalPath = targetPath
        do {
            let artifact = try await context.readVirtualResource(at: targetPath)
            session = try JSONDecoder().decode(MosaicoSessionPayload.self, from: artifact.bytes)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func sendReply(target: String, message: String) async -> String? {
        guard let targetPath = sessionLogicalPath else {
            return "No mounted Mosaico session path."
        }
        do {
            let body = try JSONSerialization.data(
                withJSONObject: ["target": target, "message": message]
            )
            let json = String(data: body, encoding: .utf8) ?? "{}"
            let result = try await context.invokeVirtualAction(
                at: targetPath,
                actionID: "send_to_session",
                payloadJSON: json
            )
            if let updated = result.updatedPayload,
               let decoded = try? JSONDecoder().decode(MosaicoSessionPayload.self, from: updated.bytes) {
                session = decoded
            }
            return result.ok ? nil : (result.message ?? "Send failed")
        } catch {
            return error.localizedDescription
        }
    }
}

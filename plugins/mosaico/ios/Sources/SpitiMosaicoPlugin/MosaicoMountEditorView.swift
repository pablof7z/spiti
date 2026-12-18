import SpitiPluginKit
import SwiftUI

/// Native SwiftUI form owned by the Mosaico plugin for creating and editing mount bindings.
public struct MosaicoMountEditorView: View {
    public let existingBinding: PluginMountBinding?
    public let context: any PluginHostContext
    public let onSave: @MainActor (PluginMountBinding) throws -> Void
    public let onCancel: @MainActor () -> Void
    public let onRemove: (@MainActor () throws -> Void)?

    @State private var mountPath: String
    @State private var viewMode: MosaicoViewMode
    @State private var includeWorkspacesText: String
    @State private var excludeWorkspacesText: String
    @State private var includeChannelsText: String
    @State private var excludeChannelsText: String
    @State private var includeStoppedSessions: Bool
    @State private var errorMessage: String?

    public init(
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        context: any PluginHostContext,
        onSave: @escaping @MainActor (PluginMountBinding) throws -> Void,
        onCancel: @escaping @MainActor () -> Void,
        onRemove: (@MainActor () throws -> Void)? = nil
    ) {
        self.existingBinding = binding
        self.context = context
        self.onSave = onSave
        self.onCancel = onCancel
        self.onRemove = onRemove

        let initialPath = binding?.mountPath ?? binding?.pattern ?? suggestedMountPath ?? "/mosaico"
        let opts = MosaicoMountOptions.decode(fromJSON: binding?.optionsJSON ?? "{}")

        _mountPath = State(initialValue: initialPath)
        _viewMode = State(initialValue: opts.view)
        _includeWorkspacesText = State(initialValue: opts.effectiveIncludeWorkspaces.joined(separator: ", "))
        _excludeWorkspacesText = State(initialValue: opts.excludeWorkspaces.joined(separator: ", "))
        _includeChannelsText = State(initialValue: opts.includeChannels.joined(separator: ", "))
        _excludeChannelsText = State(initialValue: opts.excludeChannels.joined(separator: ", "))
        _includeStoppedSessions = State(initialValue: opts.includeStoppedSessions)
    }

    private var isCreating: Bool { existingBinding == nil }

    public var body: some View {
        Form {
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }

            Section {
                if isCreating {
                    TextField("Path", text: $mountPath, prompt: Text("/projects/spiti/mosaico"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else {
                    LabeledContent("Path", value: mountPath)
                }
            } header: {
                Text("Location")
            } footer: {
                if isCreating {
                    Text("Must be a new path that does not already exist in this group.")
                }
            }

            Section("View") {
                Picker("Show", selection: $viewMode) {
                    ForEach(MosaicoViewMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                if viewMode != .channels {
                    Toggle("Include Stopped Sessions", isOn: $includeStoppedSessions)
                }
            }

            Section {
                TextField(
                    "Include",
                    text: $includeWorkspacesText,
                    prompt: Text("All workspaces (e.g. household, mosaico)")
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                TextField(
                    "Exclude",
                    text: $excludeWorkspacesText,
                    prompt: Text("None (e.g. tmp)")
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            } header: {
                Text("Workspaces")
            } footer: {
                Text("Comma-separated workspace names. Leave Include blank to show all workspaces.")
            }

            Section {
                TextField(
                    "Include",
                    text: $includeChannelsText,
                    prompt: Text("All channels (e.g. #household, #household/android)")
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                TextField(
                    "Exclude",
                    text: $excludeChannelsText,
                    prompt: Text("None (e.g. #household/noise)")
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            } header: {
                Text("Channels")
            } footer: {
                Text("Comma-separated channel paths. Prefix matches include subchannels.")
            }

            if let onRemove, !isCreating {
                Section {
                    Button("Remove Mount", role: .destructive) {
                        do {
                            try onRemove()
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
            }
        }
        .navigationTitle(isCreating ? "Mount Mosaico View" : "Mosaico Mount")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    onCancel()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isCreating ? "Mount" : "Save") {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .tint(SpitiPluginTheme.primaryActionTint)
            }
        }
    }

    private func save() {
        let normalizedPath = Self.normalizeLogicalPath(mountPath)
        guard !normalizedPath.isEmpty, normalizedPath != "/" else {
            errorMessage = "Enter a valid path such as /projects/spiti/mosaico."
            return
        }
        if isCreating && context.pathExists(normalizedPath) {
            errorMessage = "\(normalizedPath) already exists. Choose a new path."
            return
        }

        let includeWorkspaces = Self.parseCSV(includeWorkspacesText)
        let excludeWorkspaces = Self.parseCSV(excludeWorkspacesText)
        let includeChannels = Self.parseCSV(includeChannelsText)
        let excludeChannels = Self.parseCSV(excludeChannelsText)

        let options = MosaicoMountOptions(
            view: viewMode,
            workspace: nil,
            includeWorkspaces: includeWorkspaces,
            excludeWorkspaces: excludeWorkspaces,
            includeChannels: includeChannels,
            excludeChannels: excludeChannels,
            includeStoppedSessions: includeStoppedSessions
        )

        let id = existingBinding?.id ?? Self.deriveMountID(for: normalizedPath)
        let isPattern = existingBinding?.pattern != nil
        let binding = PluginMountBinding(
            id: id,
            pluginID: "mosaico",
            mountPath: isPattern ? nil : normalizedPath,
            pattern: isPattern ? existingBinding?.pattern : nil,
            optionsJSON: options.encodeToJSON()
        )

        do {
            try onSave(binding)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public static func normalizeLogicalPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let segments = trimmed.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard !segments.isEmpty else { return "/" }
        return "/" + segments.joined(separator: "/")
    }

    public static func parseCSV(_ raw: String) -> [String] {
        var out: [String] = []
        for piece in raw.split(separator: ",") {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !out.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                out.append(trimmed)
            }
        }
        return out
    }

    public static func deriveMountID(for logicalPath: String) -> String {
        let slug = logicalPath
            .lowercased()
            .map { ch -> Character in
                if ch.isASCII && (ch.isLetter || ch.isNumber) {
                    return ch
                }
                return "-"
            }
        let collapsed = String(slug)
            .split(separator: "-")
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        let base = collapsed.isEmpty ? "mosaico" : collapsed
        return String(base.prefix(48))
    }
}

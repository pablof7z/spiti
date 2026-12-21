import Foundation
import SpitiPluginKit
import SwiftUI

/// Local Mac-only preferences for `SpitiTerminalPlugin`.
@MainActor
public final class TerminalPreferences: ObservableObject {
    public static let shared = TerminalPreferences()

    private enum Keys {
        static let fallbackDirectory = "spiti.terminal.fallbackDirectory"
        static let shellPath = "spiti.terminal.shellPath"
        static let tmuxPath = "spiti.terminal.tmuxPath"
        static let fontSize = "spiti.terminal.fontSize"
    }

    private let defaults: UserDefaults

    @Published public var fallbackDirectory: String {
        didSet { defaults.set(fallbackDirectory, forKey: Keys.fallbackDirectory) }
    }

    @Published public var shellPath: String {
        didSet { defaults.set(shellPath, forKey: Keys.shellPath) }
    }

    @Published public var tmuxPath: String {
        didSet { defaults.set(tmuxPath, forKey: Keys.tmuxPath) }
    }

    @Published public var fontSize: Double {
        didSet { defaults.set(fontSize, forKey: Keys.fontSize) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.fallbackDirectory = defaults.string(forKey: Keys.fallbackDirectory) ?? "~"
        self.shellPath = defaults.string(forKey: Keys.shellPath)
            ?? ProcessInfo.processInfo.environment["SHELL"]
            ?? "/bin/zsh"
        self.tmuxPath = defaults.string(forKey: Keys.tmuxPath)
            ?? Self.detectDefaultTmuxPath()
        let storedFont = defaults.double(forKey: Keys.fontSize)
        self.fontSize = storedFont >= 10 && storedFont <= 28 ? storedFont : 13
    }

    public static func detectDefaultTmuxPath() -> String {
        let candidates = [
            "/opt/homebrew/bin/tmux",
            "/usr/local/bin/tmux",
            "/usr/bin/tmux",
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "/opt/homebrew/bin/tmux"
    }

    public var resolvedTmuxBinary: String? {
        let trimmed = tmuxPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, FileManager.default.isExecutableFile(atPath: trimmed) else {
            return nil
        }
        return trimmed
    }

    public var resolvedShellBinary: String {
        let trimmed = shellPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, FileManager.default.isExecutableFile(atPath: trimmed) {
            return trimmed
        }
        return "/bin/zsh"
    }
}

struct TerminalSettingsView: View {
    let pluginID: String
    let displayName: String
    let context: any PluginHostContext
    @ObservedObject var preferences: TerminalPreferences

    @State private var enabledInGroup: Bool
    @State private var errorMessage: String?

    @MainActor
    init(
        pluginID: String,
        displayName: String,
        context: any PluginHostContext,
        preferences: TerminalPreferences = .shared
    ) {
        self.pluginID = pluginID
        self.displayName = displayName
        self.context = context
        self.preferences = preferences
        self._enabledInGroup = State(initialValue: context.isPluginEnabled(pluginID))
    }

    var body: some View {
        Form {
            Section {
                Toggle("Enable \(displayName) in this Group", isOn: $enabledInGroup)
                    .accessibilityIdentifier("\(pluginID)-settings-enable-toggle")
                    .onChange(of: enabledInGroup) { _, next in
                        do {
                            try context.setPluginEnabled(pluginID, enabled: next)
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                            enabledInGroup = context.isPluginEnabled(pluginID)
                        }
                    }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section("Session Defaults (This Mac)") {
                LabeledContent("Fallback Directory") {
                    TextField("~", text: $preferences.fallbackDirectory)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                }
                LabeledContent("Shell") {
                    TextField("/bin/zsh", text: $preferences.shellPath)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                }
                LabeledContent("tmux Binary") {
                    TextField("/opt/homebrew/bin/tmux", text: $preferences.tmuxPath)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                }
                Stepper(
                    "Font Size: \(Int(preferences.fontSize)) pt",
                    value: $preferences.fontSize,
                    in: 10...24,
                    step: 1
                )
            }

            Section {
                if let tmux = preferences.resolvedTmuxBinary {
                    Label("Persistent tmux sessions active (\(tmux))", systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Label(
                        "tmux not found at configured path; terminals will fall back to non-persistent login shells.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            enabledInGroup = context.isPluginEnabled(pluginID)
        }
    }
}

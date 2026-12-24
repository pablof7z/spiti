import SpitiPluginKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Storage (Mac Only, Single Tappable Location Row)

struct StorageSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    let changeFolder: (URL?) throws -> Void
    @State private var choosingFolder = false
    @State private var folderError: String?

    private var folderLocation: String {
        guard let url = store.folder?.url else { return "App Storage" }
        return DevicePlatform.isMac ? url.path : url.lastPathComponent
    }

    var body: some View {
        Form {
            Section {
                Button {
                    choosingFolder = true
                } label: {
                    LabeledContent("Location") {
                        HStack(spacing: 6) {
                            Text(folderLocation)
                                .foregroundStyle(HighContrastTint.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .accessibilityIdentifier("current-notes-folder")
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("storage-location-row")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            do {
                let folder = try result.get()
                try changeFolder(folder)
            } catch {
                if (error as? CocoaError)?.code == .userCancelled { return }
                folderError = (error as? NotesFolderError)?.errorDescription
                    ?? NotesFolderError.unavailable.errorDescription
            }
        }
        .alert("Storage", isPresented: Binding(
            get: { folderError != nil },
            set: { if !$0 { folderError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(folderError ?? "")
        }
    }
}

// MARK: - App Advanced Settings

struct AdvancedSettingsView: View {
    @Environment(\.openWindow) private var openWindow
    @State private var hitchWatchdogEnabled: Bool = MainThreadHitchWatchdog.shared.isEnabled
    @State private var reportCount: Int = MainThreadHitchWatchdog.shared.reportFiles().count
    @State private var diagnosticsBadge: String = ""
    @State private var diagnosticsTrend: PerformanceTrend?
    @State private var copiedLogsPath = false

    private var logsPath: String {
        MainThreadHitchWatchdog.shared.reportsDirectoryURL.path
    }

    private func openPerformanceDashboardWindow() {
        #if targetEnvironment(macCatalyst)
        MacSceneActivator.activateOrOpen(sceneID: "performance-dashboard", openWindow: openWindow)
        #endif
    }

    var body: some View {
        Form {
            Section {
                Toggle("Main-Thread Hitch Watchdog", isOn: $hitchWatchdogEnabled)
                    .accessibilityIdentifier("advanced-hitch-watchdog-toggle")
                    .onChange(of: hitchWatchdogEnabled) { _, enabled in
                        MainThreadHitchWatchdog.shared.setEnabled(enabled)
                        refreshDiagnosticsState()
                    }

                if DevicePlatform.isMac {
                    Button {
                        openPerformanceDashboardWindow()
                    } label: {
                        LabeledContent("Performance Diagnostics") {
                            HStack(spacing: 6) {
                                Text(diagnosticsBadge)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                if let trend = diagnosticsTrend, let trendBadge = trend.compactBadgeText {
                                    Text(trendBadge)
                                        .font(.subheadline.weight(.medium).monospacedDigit())
                                        .foregroundStyle(trend.direction == .regressing ? Color.red : Color.green)
                                }
                                Image(systemName: "arrow.up.forward.square")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("advanced-performance-diagnostics-row")
                } else {
                    NavigationLink {
                        PerformanceDiagnosticsView()
                    } label: {
                        LabeledContent("Performance Diagnostics") {
                            HStack(spacing: 6) {
                                Text(diagnosticsBadge)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                if let trend = diagnosticsTrend, let trendBadge = trend.compactBadgeText {
                                    Text(trendBadge)
                                        .font(.subheadline.weight(.medium).monospacedDigit())
                                        .foregroundStyle(trend.direction == .regressing ? Color.red : Color.green)
                                }
                            }
                        }
                    }
                    .accessibilityIdentifier("advanced-performance-diagnostics-row")
                }

                if hitchWatchdogEnabled || reportCount > 0 {
                    if DevicePlatform.isMac {
                        Button {
                            UIPasteboard.general.string = logsPath
                            copiedLogsPath = true
                        } label: {
                            LabeledContent("Hitch Logs") {
                                Text(copiedLogsPath ? "Copied Path" : "Copy Path")
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("advanced-copy-hitch-logs-path")
                    }

                    if reportCount > 0 {
                        Button("Clear Hitch Logs", role: .destructive) {
                            MainThreadHitchWatchdog.shared.clearReports()
                            refreshDiagnosticsState()
                        }
                        .accessibilityIdentifier("advanced-clear-hitch-logs")
                    }
                }
            } header: {
                Text("Diagnostics")
            } footer: {
                Text("Monitors main-thread responsiveness and saves a stack snapshot whenever the UI stalls for more than \(MainThreadHitchWatchdog.defaultThresholdMs) ms. Disabled by default.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            hitchWatchdogEnabled = MainThreadHitchWatchdog.shared.isEnabled
            refreshDiagnosticsState()
            copiedLogsPath = false
        }
    }

    private func refreshDiagnosticsState() {
        let watchdog = MainThreadHitchWatchdog.shared
        let reports = watchdog.loadReports()
        let history = watchdog.loadHistory()
        reportCount = reports.count
        let summary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: reports,
            activeMonitoredSeconds: watchdog.activeMonitoredSeconds,
            currentBuildNumber: MainThreadHitchWatchdog.currentBuildNumber,
            history: history
        )
        diagnosticsTrend = summary.trend
        let countLabel = reportCount == 1 ? "1 hitch" : "\(reportCount) hitches"
        if let ratio = summary.hitchTimeRatioMsPerSec, reportCount > 0 {
            diagnosticsBadge = "\(countLabel) · \(PerformanceDiagnosticsAnalyzer.formattedHitchRatio(ratio))"
        } else if let band = summary.healthBand, reportCount == 0 {
            diagnosticsBadge = band.label
        } else {
            diagnosticsBadge = countLabel
        }
    }
}

// MARK: - Nostr Settings

struct NostrSettingsView: View {
    @ObservedObject var localStore: SpitiLocalStore
    @State private var savedRelay: String
    @State private var relayDraft: String
    @State private var savedNsec: String
    @State private var nsecDraft: String
    @State private var errorMessage: String?

    @MainActor
    init(localStore: SpitiLocalStore) {
        self.localStore = localStore
        let existingRelay = localStore.string(forKey: SpitiLocalStore.Keys.nostrRelay) ?? ""
        let existingNsec = localStore.secret(forKey: SpitiLocalStore.Keys.nostrNsec) ?? ""
        _savedRelay = State(initialValue: existingRelay)
        _relayDraft = State(initialValue: existingRelay)
        _savedNsec = State(initialValue: existingNsec)
        _nsecDraft = State(initialValue: existingNsec)
    }

    private var trimmedRelayDraft: String {
        relayDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedNsecDraft: String {
        nsecDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasUnsavedChanges: Bool {
        trimmedRelayDraft != savedRelay || trimmedNsecDraft != savedNsec
    }

    var body: some View {
        Form {
            Section {
                TextField("Relay URL (wss://…)", text: $relayDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    .onSubmit(save)
                    .onChange(of: relayDraft) { _, _ in errorMessage = nil }
                    .accessibilityIdentifier("nostr-settings-relay-field")

                SecureField("Signing Key (nsec1… or 64-char hex)", text: $nsecDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(save)
                    .onChange(of: nsecDraft) { _, _ in errorMessage = nil }
                    .accessibilityIdentifier("nostr-settings-nsec-field")

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Nostr")
            } footer: {
                Text("Shared with Nostr plugins such as Mosaico. Stored only on this device.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Nostr")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(!hasUnsavedChanges)
                    .accessibilityIdentifier("nostr-settings-save-button")
            }
        }
        .onAppear {
            let currentRelay = localStore.string(forKey: SpitiLocalStore.Keys.nostrRelay) ?? ""
            let currentNsec = localStore.secret(forKey: SpitiLocalStore.Keys.nostrNsec) ?? ""
            savedRelay = currentRelay
            relayDraft = currentRelay
            savedNsec = currentNsec
            nsecDraft = currentNsec
        }
    }

    private func save() {
        let trimmedRelay = trimmedRelayDraft
        let trimmedNsec = trimmedNsecDraft
        guard SpitiLocalStore.isValidRelayURL(trimmedRelay) else {
            errorMessage = SpitiLocalStoreError.invalidRelayURL.errorDescription
            return
        }
        guard SpitiLocalStore.isValidNsec(trimmedNsec) else {
            errorMessage = SpitiLocalStoreError.invalidNsec.errorDescription
            return
        }
        do {
            localStore.set(trimmedRelay.isEmpty ? nil : trimmedRelay, forKey: SpitiLocalStore.Keys.nostrRelay)
            try localStore.setSecret(trimmedNsec.isEmpty ? nil : trimmedNsec, forKey: SpitiLocalStore.Keys.nostrNsec)
            savedRelay = trimmedRelay
            relayDraft = trimmedRelay
            savedNsec = trimmedNsec
            nsecDraft = trimmedNsec
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Folder Picker

struct ChooseNotesFolderButton: View {
    var title: String = "Choose Folder…"
    let action: (Result<URL?, Error>) -> Void
    @State private var isChoosing = false

    var body: some View {
        Button(title) { isChoosing = true }
            .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) {
                action($0.map(Optional.some))
            }
    }
}

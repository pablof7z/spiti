import CoreImage.CIFilterBuiltins
import NotesPeer
import SwiftUI

struct DevicesSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation?
    let pairingCoordinator: DevicePairingCoordinator
    let acceptPairingLink: (DevicePairingLink) async throws -> Int

    @State private var devices: [LinkedDeviceSummary] = []
    @State private var reloadTask: Task<Void, Never>?
    @State private var showingAddDevice = false
    @State private var showingScanPairing = false
    @State private var pairingInProgress = false
    @State private var pendingRemoval: LinkedDeviceSummary?
    @State private var statusMessage: String?

    private var effectiveDisplayName: String {
        let local = store.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !local.isEmpty { return local }
        return store.roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Household member"
    }

    var body: some View {
        List {
            if !devices.isEmpty {
                Section {
                    ForEach(devices) { device in
                        deviceRow(device)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if !device.isCurrentDevice {
                                    Button("Remove", role: .destructive) {
                                        pendingRemoval = device
                                    }
                                    .accessibilityIdentifier("device-swipe-remove-\(device.displayName)")
                                }
                            }
                            .contextMenu {
                                if !device.isCurrentDevice {
                                    Button("Remove Device", role: .destructive) {
                                        pendingRemoval = device
                                    }
                                }
                            }
                    }
                }
            }

            Section {
                Button {
                    showingAddDevice = true
                } label: {
                    Label("Add a Device", systemImage: "qrcode")
                }
                .disabled(!sync.canIssueInvite || pairingInProgress)
                .accessibilityIdentifier("devices-add-button")

                Button {
                    showingScanPairing = true
                } label: {
                    Label("Link to Existing Device", systemImage: "qrcode.viewfinder")
                }
                .disabled(pairingInProgress)
                .accessibilityIdentifier("devices-scan-button")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Devices")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if sync.canIssueInvite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingAddDevice = true
                    } label: {
                        Label("Add a Device", systemImage: "plus")
                    }
                    .accessibilityIdentifier("devices-toolbar-add-button")
                }
            }
        }
        .onAppear(perform: reloadDevices)
        .onChange(of: store.roster) { _, _ in reloadDevices() }
        .onChange(of: joinedGroups) { _, _ in reloadDevices() }
        .sheet(isPresented: $showingAddDevice, onDismiss: reloadDevices) {
            NavigationStack {
                AddDevicePairingView(
                    sync: sync,
                    joinedGroups: joinedGroups,
                    activeGroupLocation: activeGroupLocation,
                    displayName: effectiveDisplayName,
                    avatarData: store.avatarData,
                    pairingCoordinator: pairingCoordinator
                )
            }
        }
        .sheet(isPresented: $showingScanPairing) {
            DirectQRScannerSheet(
                title: "Link Device",
                accept: { url in
                    guard let link = DevicePairingLink(url: url) else {
                        statusMessage = "This code isn’t a Spiti+ device pairing link."
                        return false
                    }
                    showingScanPairing = false
                    startClientPairing(link)
                    return true
                }
            )
        }
        .alert(
            "Remove “\(pendingRemoval?.displayName ?? "Device")”?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            )
        ) {
            Button("Remove", role: .destructive) {
                if let target = pendingRemoval {
                    pendingRemoval = nil
                    performRemoval(target)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingRemoval = nil
            }
        } message: {
            Text("This device will stop syncing across your shared groups.")
        }
        .alert("Devices", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(statusMessage ?? "")
        }
    }

    @ViewBuilder
    private func deviceRow(_ device: LinkedDeviceSummary) -> some View {
        HStack(spacing: 12) {
            SettingsIconBadge(
                systemImage: DeviceIdentity.systemImageName(for: device.deviceClass),
                color: device.isCurrentDevice ? Color(.secondaryLabel) : Color(.systemGray),
                size: 28
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(device.displayName)
                    .foregroundStyle(.primary)
                Text(device.isCurrentDevice ? "This \(DevicePlatform.deviceName) · \(device.groupCountLabel)" : device.groupCountLabel)
                    .font(.footnote)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
            .padding(.vertical, 2)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(device.isCurrentDevice ? "device-row-current" : "device-row-\(device.displayName)")
    }

    private func reloadDevices() {
        reloadTask?.cancel()
        reloadTask = Task {
            let loaded = await pairingCoordinator.loadLinkedDevices(
                activeSync: sync,
                activeLocation: activeGroupLocation,
                joinedGroups: joinedGroups
            )
            guard !Task.isCancelled else { return }
            devices = loaded
        }
    }

    private func performRemoval(_ target: LinkedDeviceSummary) {
        Task {
            do {
                try await pairingCoordinator.removeDevice(
                    target,
                    activeSync: sync,
                    activeLocation: activeGroupLocation,
                    joinedGroups: joinedGroups
                )
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                reloadDevices()
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                statusMessage = "Couldn’t remove that device. Try again."
            }
        }
    }

    private func startClientPairing(_ link: DevicePairingLink) {
        pairingInProgress = true
        Task {
            defer { pairingInProgress = false }
            do {
                let added = try await acceptPairingLink(link)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                reloadDevices()
                if added == 0 {
                    statusMessage = "This device is already linked to all of those groups."
                }
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                statusMessage = "Couldn’t link with that device. Keep Add a Device open on your other device and try again."
            }
        }
    }
}

private struct AddDevicePairingView: View {
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation?
    let displayName: String
    let avatarData: Data?
    let pairingCoordinator: DevicePairingCoordinator

    @Environment(\.dismiss) private var dismiss
    @State private var host: DevicePairingHost?
    @State private var pairingURL: URL?
    @State private var copiedLink = false
    @State private var pairedDeviceName: String?
    @State private var errorMessage: String?

    private var localFixture: Bool {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        ProcessInfo.processInfo.environment["SPITI_PEER_REVIEW"] == "1"
        #else
        false
        #endif
    }

    var body: some View {
        Form {
            if let pairedDeviceName {
                Section {
                    Label("Linked \(pairedDeviceName)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            } else if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(HighContrastTint.overdueText)
                }
            } else if let pairingURL {
                Section {
                    PairingQRCode(link: pairingURL)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    ShareLink(item: pairingURL) {
                        Label("Share Pairing Link", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        UIPasteboard.general.url = pairingURL
                        copiedLink = true
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    } label: {
                        Label(
                            copiedLink ? "Pairing Link Copied" : "Copy Pairing Link",
                            systemImage: copiedLink ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .accessibilityIdentifier("pairing-copy-link")
                }
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Waiting for your other device…")
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                }
            } else {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Preparing pairing code…")
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                }
            }
        }
        .navigationTitle("Add a Device")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") {
                    host?.cancel()
                    dismiss()
                }
                .buttonStyle(.glassProminent)
                .tint(Color.spitiAccent)
                .accessibilityIdentifier("pairing-done-button")
            }
        }
        .task {
            await runHostSession()
        }
        .onDisappear {
            host?.cancel()
        }
    }

    private func runHostSession() async {
        do {
            let started = try await pairingCoordinator.startPairingHost(
                activeSync: sync,
                activeLocation: activeGroupLocation,
                joinedGroups: joinedGroups,
                displayName: displayName,
                avatarData: avatarData,
                localFixture: localFixture
            )
            if Task.isCancelled {
                started.cancel()
                return
            }
            host = started
            let link = try DevicePairingLink(token: started.pairingToken())
            pairingURL = link.link

            let deviceName = try await withTaskCancellationHandler {
                try await started.waitForPairing()
            } onCancel: {
                started.cancel()
            }
            try? sync.store.reload()
            pairedDeviceName = deviceName
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            if !Task.isCancelled && pairedDeviceName == nil {
                errorMessage = "Pairing ended before another device connected."
            }
        }
    }
}

private struct PairingQRCode: View {
    let link: URL
    private static let context = CIContext()

    private var code: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.absoluteString.utf8)
        guard let output = filter.outputImage else { return nil }
        return Self.context.createCGImage(output, from: output.extent)
    }

    var body: some View {
        if let code {
            Image(code, scale: 1, label: Text("Device pairing QR code"))
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 224, maxHeight: 224)
                .padding(16)
                .background(.white, in: .rect(cornerRadius: 12))
                .accessibilityIdentifier("pairing-qr-code")
        }
    }
}

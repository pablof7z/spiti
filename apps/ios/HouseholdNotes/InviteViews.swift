import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI
import VisionKit

struct ShareInviteView: View {
    let credential: InstallationCredential
    var overrideToken: String? = nil
    @State private var name = ""
    @State private var link: URL?
    @State private var issuing = false
    @State private var problem: String?
    @FocusState private var isNameFocused: Bool

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var nameTooLong: Bool {
        trimmedName.utf8.count > NotesInvite.maxNameUTF8Bytes
    }

    private var activeToken: String? {
        overrideToken ?? (try? credential.read())
    }

    var body: some View {
        Form {
            Section {
                Text("Recipient’s display name")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(.label))
                    .listRowSeparator(.hidden)

                TextField("Name", text: $name)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .focused($isNameFocused)
                    .onSubmit { isNameFocused = false }
                    .accessibilityLabel("Recipient’s display name")
                    .disabled(issuing)
                if link == nil {
                    Button(problem == nil ? "Create invite" : "Retry") {
                        isNameFocused = false
                        Task { await issueInvite() }
                    }
                    .disabled(issuing || trimmedName.isEmpty || nameTooLong || activeToken == nil)
                    if issuing { ProgressView("Creating invite…") }
                    if let problem { Text(problem).foregroundStyle(.secondary) }
                }
            } footer: {
                if nameTooLong {
                    Text("Name is too long for an invite link. Shorten it to continue.")
                        .foregroundStyle(.red)
                } else if trimmedName.isEmpty {
                    Text("Enter a display name to generate a QR code and shareable invite link.")
                        .foregroundStyle(.primary)
                } else if activeToken == nil {
                    Text("This device doesn’t have an active invite credential yet.")
                        .foregroundStyle(.red)
                }
            }

            if let link {
                Section {
                    InviteQRCode(link: link, recipientName: trimmedName)
                        .frame(maxWidth: .infinity)
                    ShareLink(item: link) {
                        HStack(spacing: 8) {
                            Image(systemName: "square.and.arrow.up")
                                .accessibilityHidden(true)
                            Text("Share invite link")
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(HighContrastTint.accent)
                }
            }
        }
        .onChange(of: name) { _, _ in
            link = nil
            problem = nil
        }
        .navigationTitle("Invite someone")
        .navigationBarTitleDisplayMode(.inline)
    }

    @MainActor
    private func issueInvite() async {
        guard !issuing else { return }
        issuing = true
        problem = nil
        defer { issuing = false }
        do {
            try Task.checkCancellation()
            let issued: String
            if let overrideToken {
                issued = overrideToken
            } else {
                guard let token = try credential.read() else { throw SyncFailure.approvalRequired }
                issued = try await SyncClient(origin: NotesInvite.stagingOrigin).issueInvite(token: token)
            }
            guard let invite = NotesInvite(name: trimmedName, credential: issued) else { throw SyncFailure.invalidRequest }
            link = invite.link
        } catch SyncFailure.approvalRequired {
            problem = "This device needs approval before it can create an invite."
        } catch {
            problem = "Couldn’t create the invite. Check your connection and try again."
        }
    }
}

private struct InviteQRCode: View {
    let link: URL
    let recipientName: String
    private static let context = CIContext()

    private var code: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.absoluteString.utf8)
        guard let output = filter.outputImage else { return nil }
        return Self.context.createCGImage(output, from: output.extent)
    }

    var body: some View {
        if let code {
            Image(code, scale: 1, label: Text("Invite QR code for \(recipientName)"))
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 224, maxHeight: 224)
                .padding(16)
                .background(.white, in: .rect(cornerRadius: 12))
                .accessibilityIdentifier("invite-qr-code")
        }
    }
}

struct InviteWelcomeView: View {
    let rejected: Bool
    let accept: (URL) -> Bool
    var onInvalidPaste: () -> Void = {}
    @State private var scanning = false
    @State private var problem: String?
    @State private var canOpenSettings = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "person.crop.circle.badge.plus")
                    .font(.system(.largeTitle))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Join Household Notes")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text(rejected ? "This invite can no longer sync. Ask someone for a new one."
                              : "Ask someone in your household for an invite, then scan their QR code or open their link.")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    Task { await startScanner() }
                } label: {
                    Label("Scan invite QR code", systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(.borderedProminent)
                .tint(HighContrastTint.accent)
                .padding(.top, 4)
                PasteButton(payloadType: String.self) { values in
                    guard let value = values.first,
                          let url = NotesInvite.extract(from: value) else {
                        onInvalidPaste()
                        return
                    }
                    _ = accept(url)
                }
                .accessibilityLabel("Paste invite link")
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
        }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                InviteQRScanner { url in
                    guard NotesInvite(url: url) != nil else { return false }
                    scanning = false
                    _ = accept(url)
                    return true
                }
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Scan invite")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Cancel") { scanning = false } }
            }
        }
        .alert("Can’t scan a QR code", isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { problem = nil } }
        )) {
            if canOpenSettings,
               let settings = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { openURL(settings) }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    @MainActor
    private func startScanner() async {
        canOpenSettings = false
        guard DataScannerViewController.isSupported else {
            problem = "Open or paste the invite link on this device to join."
            return
        }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .restricted {
            problem = "Camera access is restricted on this device. Open or paste the invite link instead."
            return
        }
        if status == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        guard DataScannerViewController.isAvailable else {
            let latest = AVCaptureDevice.authorizationStatus(for: .video)
            canOpenSettings = (latest == .denied)
            problem = latest == .restricted
                ? "Camera access is restricted on this device. Open or paste the invite link instead."
                : "Allow camera access in Settings, or open the invite link on this device."
            return
        }
        scanning = true
    }
}

private struct InviteQRScanner: UIViewControllerRepresentable {
    let receive: (URL) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(receive: receive) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                               recognizesMultipleItems: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let receive: (URL) -> Bool
        private var lastPayload: String?

        init(receive: @escaping (URL) -> Bool) { self.receive = receive }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for case .barcode(let code) in addedItems {
                guard let payload = code.payloadStringValue, payload != lastPayload,
                      let url = URL(string: payload) else { continue }
                lastPayload = payload
                if receive(url) {
                    scanner.stopScanning()
                    return
                }
            }
        }
    }
}

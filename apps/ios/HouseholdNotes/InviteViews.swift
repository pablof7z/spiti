import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI
import VisionKit

struct ShareInviteView: View {
    let credential: InstallationCredential
    @State private var name = ""
    @State private var link: URL?
    @State private var issuing = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                TextField("Recipient’s display name", text: $name)
                    .textContentType(.name)
                    .disabled(issuing)
                if link == nil {
                    Button(problem == nil ? "Create invite" : "Retry") {
                        Task { await issueInvite() }
                    }
                    .disabled(issuing || recipientName.isEmpty || recipientName.utf8.count > 240)
                    if issuing { ProgressView("Creating invite…") }
                    if let problem { Text(problem).foregroundStyle(.secondary) }
                }
            }
            if let link {
                Section {
                    InviteQRCode(link: link)
                        .frame(maxWidth: .infinity)
                    ShareLink(item: link) {
                        Label("Share invite link", systemImage: "square.and.arrow.up")
                    }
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

    private var recipientName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @MainActor
    private func issueInvite() async {
        guard !issuing else { return }
        issuing = true
        problem = nil
        defer { issuing = false }
        do {
            try Task.checkCancellation()
            guard let token = try credential.read() else { throw SyncFailure.approvalRequired }
            let issued = try await SyncClient(origin: NotesInvite.stagingOrigin).issueInvite(token: token)
            guard let invite = NotesInvite(name: recipientName, credential: issued) else { throw SyncFailure.invalidRequest }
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
    private static let context = CIContext()

    private var code: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.absoluteString.utf8)
        guard let output = filter.outputImage else { return nil }
        return Self.context.createCGImage(output, from: output.extent)
    }

    var body: some View {
        if let code {
            Image(decorative: code, scale: 1)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: 224, height: 224)
                .padding(16)
                .background(.white, in: .rect(cornerRadius: 12))
                .accessibilityLabel("Invite QR code")
        }
    }
}

struct InviteWelcomeView: View {
    let rejected: Bool
    let accept: (URL) -> Bool
    @State private var scanning = false
    @State private var problem: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 20) {
            ContentUnavailableView(
                "Join Household Notes",
                systemImage: "person.crop.circle.badge.plus",
                description: Text(rejected ? "This invite can no longer sync. Ask someone for a new one."
                                  : "Ask someone in your household for an invite, then scan their QR code or open their link.")
            )
            .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await startScanner() }
            } label: {
                Label("Scan invite QR code", systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(.borderedProminent)
            PasteButton(payloadType: String.self) { values in
                if let value = values.first, let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    _ = accept(url)
                }
            }
            .accessibilityLabel("Paste invite link")
        }
        .padding()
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
            if AVCaptureDevice.authorizationStatus(for: .video) == .denied,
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
        guard DataScannerViewController.isSupported else {
            problem = "Open the invite link on this device to join."
            return
        }
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        guard DataScannerViewController.isAvailable else {
            problem = "Allow camera access in Settings, or open the invite link on this device."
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

import AVFoundation
import CoreImage.CIFilterBuiltins
import CoreTransferable
import SwiftUI
import VisionKit

struct ShareInviteView: View {
    let issue: (String) throws -> URL
    @State private var name = ""
    @State private var link: URL?
    @State private var problem: String?
    @FocusState private var isNameFocused: Bool

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var nameTooLong: Bool {
        trimmedName.utf8.count > NotesInvite.maxNameUTF8Bytes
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
                    .disabled(link != nil)
                if link == nil {
                    Button(problem == nil ? "Create invite" : "Retry") {
                        isNameFocused = false
                        issueInvite()
                    }
                    .disabled(trimmedName.isEmpty || nameTooLong)
                    if let problem { Text(problem).foregroundStyle(.secondary) }
                }
            } footer: {
                if nameTooLong {
                    Text("Name is too long for an invite link. Shorten it to continue.")
                        .foregroundStyle(.red)
                } else if trimmedName.isEmpty {
                    Text("Enter a display name to generate a QR code and shareable invite link.")
                        .foregroundStyle(.primary)
                } else if link != nil {
                    Text("Share this invite only with \(trimmedName). Anyone with the code can join as them.")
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

    private func issueInvite() {
        problem = nil
        do {
            link = try issue(trimmedName)
        } catch {
            problem = "Couldn’t save the invite. Try again."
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
    let accept: (URL) -> Bool
    var onInvalidPaste: () -> Void = {}
    @State private var scanning = false
    @State private var problem: String?
    @State private var canOpenSettings = false
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "person.crop.circle.badge.plus")
                        .font(.system(.largeTitle))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text("Join a Group")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Scan the QR code or paste the link a group member sent you.")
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
                PasteButton(payloadType: PastedInvite.self) { values in
                    guard let url = values.lazy.compactMap({ NotesInvite.extract(from: $0.text) }).first else {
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

private struct PastedInvite: Transferable {
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (url: URL) in PastedInvite(text: url.absoluteString) })
        ProxyRepresentation(importing: { (text: String) in PastedInvite(text: text) })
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

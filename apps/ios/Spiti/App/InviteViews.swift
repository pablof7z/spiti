import AVFoundation
import SpitiDesignSystem
import CoreImage.CIFilterBuiltins
import CoreTransferable
import SpitiCore
import SwiftUI
#if !targetEnvironment(macCatalyst)
import VisionKit
#endif

struct ShareInviteView: View {
    let issue: (String) throws -> URL
    @State private var name = ""
    @State private var link: URL?
    @State private var problem: String?
    @State private var copiedLink = false
    @FocusState private var isNameFocused: Bool

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var nameTooLong: Bool {
        trimmedName.utf8.count > NotesInvite.maxNameUTF8Bytes
    }

    var body: some View {
        Form {
            if let link {
                Section {
                    InviteQRCode(link: link, recipientName: trimmedName)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    ShareLink(item: link) {
                        HStack(spacing: 10) {
                            Image(systemName: "square.and.arrow.up")
                                .accessibilityHidden(true)
                            Text("Share Invite Link")
                        }
                        .padding(.vertical, 2)
                    }
                    Button {
                        UIPasteboard.general.url = link
                        copiedLink = true
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: copiedLink ? "checkmark" : "doc.on.doc")
                                .accessibilityHidden(true)
                            Text(copiedLink ? "Invite Link Copied" : "Copy Invite Link")
                        }
                        .padding(.vertical, 2)
                    }
                    .accessibilityIdentifier("invite-copy-link")
                } footer: {
                    Text("Anyone with this invite can join as \(trimmedName).")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            } else {
                Section {
                    TextField("Name", text: $name)
                        .textContentType(.name)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.go)
                        .focused($isNameFocused)
                        .onSubmit(createInvite)
                        .accessibilityLabel("Recipient’s display name")
                    if nameTooLong {
                        Text("Shorten the name to create an invite.")
                            .foregroundStyle(HighContrastTint.secondaryText)
                    } else if let problem {
                        Text(problem)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                } header: {
                    Text("Recipient")
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }
        }
        .onChange(of: name) { _, _ in problem = nil }
        .navigationTitle("Invite Member")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if link == nil {
                isNameFocused = true
            }
        }
        .toolbar {
            if link == nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create Invite", action: createInvite)
                        .disabled(trimmedName.isEmpty || nameTooLong)
                }
            }
        }
    }

    private func createInvite() {
        guard !trimmedName.isEmpty, !nameTooLong else { return }
        isNameFocused = false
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

struct DirectQRScannerSheet: View {
    var title: String = "Join a Workspace"
    let accept: (URL) -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var authorized = false
    @State private var problem: String?
    @State private var canOpenSettings = false

    private var isDataScannerSupported: Bool {
        #if !targetEnvironment(macCatalyst)
        DataScannerViewController.isSupported
        #else
        false
        #endif
    }

    private var isDataScannerAvailable: Bool {
        #if !targetEnvironment(macCatalyst)
        DataScannerViewController.isAvailable
        #else
        false
        #endif
    }

    private var canScanWithCamera: Bool {
        isDataScannerSupported || AVCaptureDevice.default(for: .video) != nil
    }

    var body: some View {
        NavigationStack {
            Group {
                if authorized {
                    #if !targetEnvironment(macCatalyst)
                    if DataScannerViewController.isSupported {
                        InviteQRScanner { url in
                            handleScanned(url)
                        }
                    } else {
                        CameraQRScanner { url in
                            handleScanned(url)
                        }
                    }
                    #else
                    CameraQRScanner { url in
                        handleScanned(url)
                    }
                    #endif
                } else {
                    Color.black
                        .overlay {
                            if problem == nil {
                                ProgressView()
                                    .tint(.white)
                            }
                        }
                }
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Label("Close", systemImage: "xmark")
                    }
                    .accessibilityLabel("Close")
                }
            }
            .accessibilityIdentifier("settings-join-qr-scanner")
        }
        .task { await prepareCamera() }
        .alert("Can’t scan a QR code", isPresented: Binding(
            get: { problem != nil },
            set: { if !$0 { problem = nil; dismiss() } }
        )) {
            if canOpenSettings,
               let settings = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") {
                    openURL(settings)
                    dismiss()
                }
            }
            Button("OK", role: .cancel) { dismiss() }
        } message: {
            Text(problem ?? "")
        }
    }

    private func handleScanned(_ url: URL) -> Bool {
        guard NotesInvite(url: url) != nil || DevicePairingLink(url: url) != nil else { return false }
        dismiss()
        _ = accept(url)
        return true
    }

    @MainActor
    private func prepareCamera() async {
        canOpenSettings = false
        guard canScanWithCamera else {
            problem = "No camera is available on this device. Open an invite link directly instead."
            return
        }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .restricted {
            problem = "Camera access is restricted on this device."
            return
        }
        if status == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        let latest = AVCaptureDevice.authorizationStatus(for: .video)
        let available = isDataScannerSupported
            ? isDataScannerAvailable
            : latest == .authorized
        guard latest == .authorized && available else {
            canOpenSettings = (latest == .denied)
            problem = latest == .restricted
                ? "Camera access is restricted on this device."
                : "Allow camera access in Settings to scan QR codes."
            return
        }
        authorized = true
    }
}

struct InviteWelcomeView: View {
    let accept: (URL) -> Bool
    var onInvalidPaste: () -> Void = {}
    @State private var scanning = false
    @State private var manualLink = ""
    @State private var problem: String?
    @State private var canOpenSettings = false
    @Environment(\.openURL) private var openURL

    private var isDataScannerSupported: Bool {
        #if !targetEnvironment(macCatalyst)
        DataScannerViewController.isSupported
        #else
        false
        #endif
    }

    private var isDataScannerAvailable: Bool {
        #if !targetEnvironment(macCatalyst)
        DataScannerViewController.isAvailable
        #else
        false
        #endif
    }

    private var isRunningOnMac: Bool {
        ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.isMacCatalystApp
    }

    private var canScanWithCamera: Bool {
        isDataScannerSupported || AVCaptureDevice.default(for: .video) != nil
    }

    var body: some View {
        Form {
            if canScanWithCamera {
                Section {
                    Button {
                        Task { await startScanner() }
                    } label: {
                        Label("Scan invite QR code", systemImage: "qrcode.viewfinder")
                    }
                }
            }
            Section {
                TextField("Invite link", text: $manualLink)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.join)
                    .onSubmit(submitManualLink)
                if isRunningOnMac {
                    Button(action: pasteFromClipboard) {
                        Label("Paste invite link", systemImage: "document.on.clipboard")
                    }
                } else {
                    PasteButton(payloadType: PastedInvite.self) { values in
                        acceptLink(values.first?.text ?? "")
                    }
                    .accessibilityLabel("Paste invite link")
                }
            }
        }
        .navigationTitle("Join a Workspace")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !manualLink.isEmpty {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Join", action: submitManualLink)
                }
            }
        }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                Group {
                    #if !targetEnvironment(macCatalyst)
                    if DataScannerViewController.isSupported {
                        InviteQRScanner { url in
                            handleScanned(url)
                        }
                    } else {
                        CameraQRScanner { url in
                            handleScanned(url)
                        }
                    }
                    #else
                    CameraQRScanner { url in
                        handleScanned(url)
                    }
                    #endif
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

    private func handleScanned(_ url: URL) -> Bool {
        guard NotesInvite(url: url) != nil || DevicePairingLink(url: url) != nil else { return false }
        scanning = false
        _ = accept(url)
        return true
    }

    private func pasteFromClipboard() {
        acceptLink(UIPasteboard.general.url?.absoluteString ?? UIPasteboard.general.string ?? "")
    }

    private func submitManualLink() {
        acceptLink(manualLink)
    }

    private func acceptLink(_ text: String) {
        guard let url = NotesInvite.extract(from: text) else {
            onInvalidPaste()
            return
        }
        _ = accept(url)
    }

    @MainActor
    private func startScanner() async {
        canOpenSettings = false
        guard canScanWithCamera else {
            problem = "No camera is available. Paste the invite link on this device to join."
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
        let latest = AVCaptureDevice.authorizationStatus(for: .video)
        let available = isDataScannerSupported
            ? isDataScannerAvailable
            : (latest == .authorized && AVCaptureDevice.default(for: .video) != nil)
        guard available else {
            canOpenSettings = (latest == .denied)
            problem = latest == .restricted
                ? "Camera access is restricted on this device. Open or paste the invite link instead."
                : "Allow camera access in Settings, or paste the invite link on this device."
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

private struct CameraQRScanner: UIViewControllerRepresentable {
    let receive: (URL) -> Bool

    func makeUIViewController(context: Context) -> CameraQRScannerController {
        CameraQRScannerController(receive: receive)
    }

    func updateUIViewController(_ controller: CameraQRScannerController, context: Context) {}
}

private final class CameraQRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let receive: (URL) -> Bool
    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var lastPayload: String?

    init(receive: @escaping (URL) -> Bool) {
        self.receive = receive
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init(receive:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            return
        }
        session.addInput(input)

        let metadata = AVCaptureMetadataOutput()
        if session.canAddOutput(metadata) {
            session.addOutput(metadata)
            metadata.setMetadataObjectsDelegate(self, queue: .main)
            if metadata.availableMetadataObjectTypes.contains(.qr) {
                metadata.metadataObjectTypes = [.qr]
            }
        }

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)
        previewLayer = preview
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        let session = self.session
        DispatchQueue.global(qos: .userInitiated).async {
            if !session.isRunning {
                session.startRunning()
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let session = self.session
        DispatchQueue.global(qos: .userInitiated).async {
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        for case let code as AVMetadataMachineReadableCodeObject in metadataObjects {
            guard let payload = code.stringValue, payload != lastPayload,
                  let url = URL(string: payload) else { continue }
            lastPayload = payload
            if receive(url) {
                let session = self.session
                DispatchQueue.global(qos: .userInitiated).async {
                    session.stopRunning()
                }
                return
            }
        }
    }
}

#if !targetEnvironment(macCatalyst)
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
#endif

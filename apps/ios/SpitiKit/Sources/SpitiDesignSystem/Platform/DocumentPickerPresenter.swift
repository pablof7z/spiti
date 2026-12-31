import Foundation
import PhotosUI
import SpitiExtensionPoints
import UIKit
import UniformTypeIdentifiers

/// Shared UIKit `UIDocumentPickerViewController` presenter for folder and file picking
/// with guaranteed single-shot completion on selection, cancellation, swipe dismissal, or error.
@MainActor
public final class DocumentPickerPresenter: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    public static let shared = DocumentPickerPresenter()

    private var activeSession: (pickerID: ObjectIdentifier, action: SingleShotAction<[URL]>)?

    #if targetEnvironment(macCatalyst)
    public func pickFolder(preferredSceneID: String? = nil) async -> URL? {
        let urls = await pick(
            contentTypes: [.folder],
            allowsMultipleSelection: false,
            preferredSceneID: preferredSceneID
        )
        return urls?.first
    }
    #endif

    public func pickFiles(
        contentTypes: [UTType] = [.item],
        allowsMultipleSelection: Bool = true,
        preferredSceneID: String? = nil
    ) async -> [URL]? {
        await pick(
            contentTypes: contentTypes,
            allowsMultipleSelection: allowsMultipleSelection,
            preferredSceneID: preferredSceneID
        )
    }

    private func pick(
        contentTypes: [UTType],
        allowsMultipleSelection: Bool,
        preferredSceneID: String?
    ) async -> [URL]? {
        activeSession?.action.finish(nil)
        activeSession = nil
        guard let presenter = await Self.topMostViewControllerAwaitingDismissal(preferredSceneID: preferredSceneID) else {
            return nil
        }
        let action = SingleShotAction<[URL]>()
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes)
        let pickerID = ObjectIdentifier(picker)
        activeSession = (pickerID, action)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = self
        picker.presentationController?.delegate = self
        presenter.present(picker, animated: true)
        if picker.presentingViewController == nil && presenter.presentedViewController !== picker {
            finishSession(pickerID: pickerID, urls: nil)
            return nil
        }
        return await action.wait()
    }

    private func finishSession(pickerID: ObjectIdentifier, urls: [URL]?) {
        guard let session = activeSession, session.pickerID == pickerID else { return }
        activeSession = nil
        session.action.finish(urls)
    }

    public nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let pickerID = ObjectIdentifier(controller)
        Task { @MainActor [weak self] in
            self?.finishSession(pickerID: pickerID, urls: urls)
        }
    }

    public nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        let pickerID = ObjectIdentifier(controller)
        Task { @MainActor [weak self] in
            self?.finishSession(pickerID: pickerID, urls: nil)
        }
    }

    public nonisolated func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        let pickerID = ObjectIdentifier(presentationController.presentedViewController)
        Task { @MainActor [weak self] in
            self?.finishSession(pickerID: pickerID, urls: nil)
        }
    }

    public static func topMostViewControllerAwaitingDismissal(preferredSceneID: String? = nil) async -> UIViewController? {
        for _ in 0..<20 {
            guard let candidate = topMostViewController(preferredSceneID: preferredSceneID) else { return nil }
            if candidate.presentedViewController?.isBeingDismissed == true {
                try? await Task.sleep(for: .milliseconds(30))
                continue
            }
            return candidate
        }
        return topMostViewController(preferredSceneID: preferredSceneID)
    }

    public static func topMostViewController(preferredSceneID: String? = nil) -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        if let preferredSceneID,
           let preferred = scenes.first(where: { $0.session.persistentIdentifier == preferredSceneID }),
           let vc = rootViewController(in: preferred) {
            return topMost(from: vc)
        }
        let ordered = scenes.sorted { lhs, rhs in
            (lhs.activationState == .foregroundActive ? 0 : 1) < (rhs.activationState == .foregroundActive ? 0 : 1)
        }
        for scene in ordered {
            if let vc = rootViewController(in: scene) {
                return topMost(from: vc)
            }
        }
        return nil
    }

    private static func rootViewController(in scene: UIWindowScene) -> UIViewController? {
        scene.windows.first(where: { $0.isKeyWindow })?.rootViewController
            ?? scene.windows.first?.rootViewController
    }

    private static func topMost(from root: UIViewController) -> UIViewController {
        var current = root
        while let presented = current.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }
}

/// Shared UIKit `PHPickerViewController` presenter replacing SwiftUI `.photosPicker`
/// so photo attachment commands receive deterministic completion on both selection and cancellation.
@MainActor
public final class PhotoPickerPresenter: NSObject, PHPickerViewControllerDelegate, UIAdaptivePresentationControllerDelegate {
    public static let shared = PhotoPickerPresenter()

    private var activeSession: (pickerID: ObjectIdentifier, action: SingleShotAction<Data>)?

    public func pickImageData(preferredSceneID: String? = nil) async -> Data? {
        activeSession?.action.finish(nil)
        activeSession = nil
        guard let presenter = await DocumentPickerPresenter.topMostViewControllerAwaitingDismissal(preferredSceneID: preferredSceneID) else {
            return nil
        }
        let action = SingleShotAction<Data>()
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        let pickerID = ObjectIdentifier(picker)
        activeSession = (pickerID, action)
        picker.delegate = self
        picker.presentationController?.delegate = self
        presenter.present(picker, animated: true)
        if picker.presentingViewController == nil && presenter.presentedViewController !== picker {
            finishSession(pickerID: pickerID, data: nil)
            return nil
        }
        return await action.wait()
    }

    private func finishSession(pickerID: ObjectIdentifier, data: Data?) {
        guard let session = activeSession, session.pickerID == pickerID else { return }
        activeSession = nil
        session.action.finish(data)
    }

    public nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let pickerID = ObjectIdentifier(picker)
        guard let provider = results.first?.itemProvider,
              provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
            Task { @MainActor [weak self] in
                picker.dismiss(animated: true)
                self?.finishSession(pickerID: pickerID, data: nil)
            }
            return
        }
        Task { @MainActor in
            picker.dismiss(animated: true)
        }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
            Task { @MainActor [weak self] in
                self?.finishSession(pickerID: pickerID, data: data)
            }
        }
    }

    public nonisolated func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        let pickerID = ObjectIdentifier(presentationController.presentedViewController)
        Task { @MainActor [weak self] in
            self?.finishSession(pickerID: pickerID, data: nil)
        }
    }
}

import Contacts
import SpitiDesignSystem
import ContactsUI
import SwiftUI
import UIKit
import SpitiCore

struct ImportedContact: Equatable {
    let name: String
    let role: String
    let phone: String
    let email: String
    let address: String
    let notes: String
}

enum ContactImportMapper {
    static func extract(from contact: CNContact) -> ImportedContact {
        let formattedFullName: String
        if contact.areKeysAvailable([CNContactFormatter.descriptorForRequiredKeys(for: .fullName)]) {
            formattedFullName = (CNContactFormatter.string(from: contact, style: .fullName) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            let given = contact.isKeyAvailable(CNContactGivenNameKey)
                ? contact.givenName.trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            let family = contact.isKeyAvailable(CNContactFamilyNameKey)
                ? contact.familyName.trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            formattedFullName = [given, family].filter { !$0.isEmpty }.joined(separator: " ")
        }

        let organizationName = contact.isKeyAvailable(CNContactOrganizationNameKey)
            ? contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        let jobTitle = contact.isKeyAvailable(CNContactJobTitleKey)
            ? contact.jobTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        let nickname = contact.isKeyAvailable(CNContactNicknameKey)
            ? contact.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            : ""

        let phoneEntries: [(label: String?, value: String)] = contact.isKeyAvailable(CNContactPhoneNumbersKey)
            ? contact.phoneNumbers.compactMap { entry in
                let trimmed = entry.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : (entry.label, trimmed)
            }
            : []

        let emailEntries: [(label: String?, value: String)] = contact.isKeyAvailable(CNContactEmailAddressesKey)
            ? contact.emailAddresses.compactMap { entry in
                let trimmed = (entry.value as String).trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : (entry.label, trimmed)
            }
            : []

        let addressEntries: [(label: String?, value: String)] = contact.isKeyAvailable(CNContactPostalAddressesKey)
            ? contact.postalAddresses.compactMap { entry in
                let formatted = CNPostalAddressFormatter.string(from: entry.value, style: .mailingAddress)
                let singleLine = singleLineAddress(formatted)
                return singleLine.isEmpty ? nil : (entry.label, singleLine)
            }
            : []

        let urlEntries: [(label: String?, value: String)] = contact.isKeyAvailable(CNContactUrlAddressesKey)
            ? contact.urlAddresses.compactMap { entry in
                let trimmed = (entry.value as String).trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : (entry.label, trimmed)
            }
            : []

        let primaryPhone = phoneEntries.first?.value ?? ""
        let primaryEmail = emailEntries.first?.value ?? ""
        let primaryAddress = addressEntries.first?.value ?? ""

        let name: String
        if !formattedFullName.isEmpty {
            name = formattedFullName
        } else if !organizationName.isEmpty {
            name = organizationName
        } else if !nickname.isEmpty {
            name = nickname
        } else if !primaryEmail.isEmpty {
            name = primaryEmail
        } else if !primaryPhone.isEmpty {
            name = primaryPhone
        } else {
            name = "Imported Contact"
        }

        let includeOrganizationInRole = !organizationName.isEmpty
            && name.caseInsensitiveCompare(organizationName) != .orderedSame
        let roleParts = [jobTitle, includeOrganizationInRole ? organizationName : ""].filter { !$0.isEmpty }
        let role = roleParts.joined(separator: ", ")

        var noteLines: [String] = []
        for extraPhone in phoneEntries.dropFirst() {
            let prefix = localizedLabel(extraPhone.label, fallback: "Other")
            noteLines.append("- \(prefix) phone: \(extraPhone.value)")
        }
        for extraEmail in emailEntries.dropFirst() {
            let prefix = localizedLabel(extraEmail.label, fallback: "Other")
            noteLines.append("- \(prefix) email: \(extraEmail.value)")
        }
        for extraAddress in addressEntries.dropFirst() {
            let prefix = localizedLabel(extraAddress.label, fallback: "Other")
            noteLines.append("- \(prefix) address: \(extraAddress.value)")
        }
        for url in urlEntries {
            let prefix = websiteLabel(url.label)
            noteLines.append("- \(prefix): \(url.value)")
        }

        return ImportedContact(
            name: name,
            role: role,
            phone: primaryPhone,
            email: primaryEmail,
            address: primaryAddress,
            notes: noteLines.joined(separator: "\n")
        )
    }

    static func singleLineAddress(_ raw: String) -> String {
        raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    private static func localizedLabel(_ rawLabel: String?, fallback: String) -> String {
        guard let rawLabel, !rawLabel.isEmpty else { return fallback }
        let localized = CNLabeledValue<NSString>.localizedString(forLabel: rawLabel)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !localized.isEmpty else { return fallback }
        return localized.prefix(1).uppercased() + localized.dropFirst()
    }

    private static func websiteLabel(_ rawLabel: String?) -> String {
        guard let rawLabel, !rawLabel.isEmpty else { return "Website" }
        let localized = CNLabeledValue<NSString>.localizedString(forLabel: rawLabel)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = localized.lowercased()
        if localized.isEmpty || lower == "home page" || lower == "homepage" {
            return "Website"
        }
        return localized.prefix(1).uppercased() + localized.dropFirst()
    }
}

struct ContactPickerPresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onSelect: (ImportedContact) -> Void
    var onCancel: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let host = UIViewController()
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        return host
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        context.coordinator.parent = self
        guard isPresented else { return }
        if context.coordinator.isPresenting, context.coordinator.activePicker?.presentingViewController != nil {
            return
        }
        guard host.viewIfLoaded?.window != nil else { return }

        var presenter: UIViewController = host
        while let next = presenter.presentedViewController, !next.isBeingDismissed {
            presenter = next
        }
        if presenter is CNContactPickerViewController {
            return
        }
        if presenter.presentedViewController?.isBeingDismissed == true {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak host] in
                guard let host, context.coordinator.parent.isPresented else { return }
                self.updateUIViewController(host, context: context)
            }
            return
        }

        let picker = CNContactPickerViewController()
        picker.delegate = context.coordinator
        picker.predicateForSelectionOfContact = NSPredicate(value: true)
        context.coordinator.isPresenting = true
        context.coordinator.didFinishCurrentPresentation = false
        context.coordinator.activePicker = picker

        presenter.present(picker, animated: true)
        if picker.presentingViewController == nil && presenter.presentedViewController !== picker {
            context.coordinator.isPresenting = false
            context.coordinator.activePicker = nil
            DispatchQueue.main.async {
                context.coordinator.parent.isPresented = false
                context.coordinator.parent.onCancel?()
            }
        }
    }

    final class Coordinator: NSObject, CNContactPickerDelegate {
        var parent: ContactPickerPresenter
        var isPresenting = false
        var didFinishCurrentPresentation = false
        weak var activePicker: CNContactPickerViewController?

        init(parent: ContactPickerPresenter) {
            self.parent = parent
        }

        func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
            let imported = ContactImportMapper.extract(from: contact)
            finish(picker: picker, imported: imported)
        }

        func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
            finish(picker: picker, imported: nil)
        }

        private func finish(picker: CNContactPickerViewController, imported: ImportedContact?) {
            guard !didFinishCurrentPresentation else { return }
            didFinishCurrentPresentation = true

            let deliver = { [weak self] in
                guard let self else { return }
                self.isPresenting = false
                self.activePicker = nil
                self.didFinishCurrentPresentation = false
                if self.parent.isPresented {
                    self.parent.isPresented = false
                }
                if let imported {
                    self.parent.onSelect(imported)
                } else {
                    self.parent.onCancel?()
                }
            }

            if let transition = picker.transitionCoordinator {
                transition.animate(alongsideTransition: nil) { _ in
                    DispatchQueue.main.async(execute: deliver)
                }
            } else if picker.presentingViewController != nil && !picker.isBeingDismissed {
                picker.dismiss(animated: true) {
                    DispatchQueue.main.async(execute: deliver)
                }
            } else {
                DispatchQueue.main.async(execute: deliver)
            }
        }
    }
}

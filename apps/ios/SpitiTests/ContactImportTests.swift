import Contacts
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import Foundation
import XCTest
@testable import Spiti
@testable import SpitiCore

final class ContactImportTests: XCTestCase {
    func testFullContactMappingExtractsPrimaryFieldsAndOverflowNotes() {
        let contact = CNMutableContact()
        contact.givenName = "Kate"
        contact.familyName = "Bell"
        contact.jobTitle = "Producer"
        contact.organizationName = "Creative Consulting"
        contact.phoneNumbers = [
            CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "(555) 564-8583")),
            CNLabeledValue(label: CNLabelWork, value: CNPhoneNumber(stringValue: "(415) 555-3695")),
        ]
        contact.emailAddresses = [
            CNLabeledValue(label: CNLabelWork, value: "kate-bell@mac.com" as NSString),
            CNLabeledValue(label: CNLabelHome, value: "kate@example.org" as NSString),
        ]

        let homeAddress = CNMutablePostalAddress()
        homeAddress.street = "165 Davis Street\nSuite 4B"
        homeAddress.city = "Hillsborough"
        homeAddress.state = "CA"
        homeAddress.postalCode = "94010"

        let workAddress = CNMutablePostalAddress()
        workAddress.street = "500 Market Street"
        workAddress.city = "San Francisco"
        workAddress.state = "CA"

        contact.postalAddresses = [
            CNLabeledValue(label: CNLabelHome, value: homeAddress),
            CNLabeledValue(label: CNLabelWork, value: workAddress),
        ]
        contact.urlAddresses = [
            CNLabeledValue(label: CNLabelURLAddressHomePage, value: "https://creative.example.com" as NSString),
        ]

        let imported = ContactImportMapper.extract(from: contact)
        XCTAssertEqual(imported.name, "Kate Bell")
        XCTAssertEqual(imported.role, "Producer, Creative Consulting")
        XCTAssertEqual(imported.phone, "(555) 564-8583")
        XCTAssertEqual(imported.email, "kate-bell@mac.com")
        XCTAssertFalse(imported.address.contains("\n"))
        XCTAssertTrue(imported.address.contains("165 Davis Street"))
        XCTAssertTrue(imported.address.contains("Suite 4B"))
        XCTAssertTrue(imported.address.contains("Hillsborough"))
        XCTAssertTrue(imported.notes.contains("phone: (415) 555-3695"))
        XCTAssertTrue(imported.notes.contains("email: kate@example.org"))
        XCTAssertTrue(imported.notes.contains("address:"))
        XCTAssertTrue(imported.notes.contains("500 Market Street"))
        XCTAssertTrue(imported.notes.contains("- Website: https://creative.example.com"))
    }

    func testOrganizationOnlyContactAvoidsDuplicatingOrgInRole() {
        let contact = CNMutableContact()
        contact.organizationName = "Acme Plumbing"
        contact.phoneNumbers = [
            CNLabeledValue(label: CNLabelWork, value: CNPhoneNumber(stringValue: "+1-555-0100")),
        ]

        let imported = ContactImportMapper.extract(from: contact)
        XCTAssertEqual(imported.name, "Acme Plumbing")
        XCTAssertEqual(imported.role, "")
        XCTAssertEqual(imported.phone, "+1-555-0100")

        // When an organization-only contact also has a jobTitle, preserve jobTitle without repeating org
        contact.jobTitle = "Emergency Dispatch"
        let withJobTitle = ContactImportMapper.extract(from: contact)
        XCTAssertEqual(withJobTitle.name, "Acme Plumbing")
        XCTAssertEqual(withJobTitle.role, "Emergency Dispatch")
    }

    func testMinimalAndEmptyContactFallbacks() {
        let nicknameOnly = CNMutableContact()
        nicknameOnly.nickname = "Tio Luis"
        XCTAssertEqual(ContactImportMapper.extract(from: nicknameOnly).name, "Tio Luis")

        let emailOnly = CNMutableContact()
        emailOnly.emailAddresses = [CNLabeledValue(label: CNLabelHome, value: "info@clinic.example" as NSString)]
        XCTAssertEqual(ContactImportMapper.extract(from: emailOnly).name, "info@clinic.example")

        let phoneOnly = CNMutableContact()
        phoneOnly.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMain, value: CNPhoneNumber(stringValue: "+34 600 111 222"))]
        XCTAssertEqual(ContactImportMapper.extract(from: phoneOnly).name, "+34 600 111 222")

        let completelyEmpty = CNMutableContact()
        let fallback = ContactImportMapper.extract(from: completelyEmpty)
        XCTAssertEqual(fallback.name, "Imported Contact")
        XCTAssertEqual(fallback.phone, "")
        XCTAssertEqual(fallback.email, "")
        XCTAssertEqual(fallback.address, "")
        XCTAssertEqual(fallback.notes, "")
    }

    func testUnfetchedKeySafetyNeverTouchesNoteKey() {
        // Default CNContact() has no fetched keys except none/minimal; verify mapper never throws
        let emptyContact = CNContact()
        let imported = ContactImportMapper.extract(from: emptyContact)
        XCTAssertEqual(imported.name, "Imported Contact")
        XCTAssertEqual(imported.phone, "")
        XCTAssertEqual(imported.email, "")
    }

    @MainActor
    func testCreateContactPersistsAddressAndAvoidsOverwritingDuplicateNames() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let firstPath = store.createContact(
            name: "Kate Bell",
            phone: "(555) 564-8583",
            email: "kate-bell@mac.com",
            role: "Producer, Creative Consulting",
            address: "165 Davis Street\nHillsborough CA 94010",
            notes: "- Work phone: (415) 555-3695"
        )
        XCTAssertEqual(firstPath, "contacts/kate-bell.md")

        let doc = NoteDocument(store.text(for: firstPath))
        XCTAssertTrue(doc.isContact)
        XCTAssertEqual(doc.noteType, "contact")
        XCTAssertEqual(doc.propertyValue(forKey: "phone"), "(555) 564-8583")
        XCTAssertEqual(doc.propertyValue(forKey: "email"), "kate-bell@mac.com")
        XCTAssertEqual(doc.propertyValue(forKey: "role"), "Producer, Creative Consulting")
        XCTAssertEqual(doc.propertyValue(forKey: "address"), "165 Davis Street, Hillsborough CA 94010")
        XCTAssertTrue(doc.body.contains("# Kate Bell"))
        XCTAssertTrue(doc.body.contains("- Work phone: (415) 555-3695"))

        // Search indexes the single-line address property automatically
        let matches = store.index.search(query: "Hillsborough", contactsOnly: true) { store.text(for: $0) }
        XCTAssertEqual(matches.map(\.path), ["contacts/kate-bell.md"])

        // Importing a duplicate name creates kate-bell-2.md without overwriting the first contact
        let secondPath = store.createContact(name: "Kate Bell", phone: "+1-555-9999")
        XCTAssertEqual(secondPath, "contacts/kate-bell-2.md")
        XCTAssertTrue(NoteDocument(store.text(for: secondPath)).isContact)
        XCTAssertEqual(NoteDocument(store.text(for: firstPath)).propertyValue(forKey: "phone"), "(555) 564-8583")
        XCTAssertEqual(NoteDocument(store.text(for: secondPath)).propertyValue(forKey: "phone"), "+1-555-9999")
    }
}

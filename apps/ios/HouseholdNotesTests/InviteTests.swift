import Foundation
import XCTest
@testable import HouseholdNotes

final class InviteTests: XCTestCase {
    private let token = String(repeating: "A", count: 43)

    func testInviteHasOnePayloadForQRHTTPSAndAppLinks() throws {
        let invite = try XCTUnwrap(NotesInvite(name: "  María 🏡  ", credential: token))
        let link = try XCTUnwrap(invite.link)
        let parts = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false))
        XCTAssertEqual(invite.name, "María 🏡")
        XCTAssertNil(parts.query)
        XCTAssertEqual(NotesInvite(url: link), invite)
        let appLink = try XCTUnwrap(URL(string: "household-notes://invite#\(parts.fragment!)"))
        XCTAssertEqual(NotesInvite(url: appLink), invite)
    }

    func testRejectsWrongOriginMalformedPayloadAndInvalidFields() throws {
        XCTAssertNil(NotesInvite(name: " ", credential: token))
        XCTAssertNil(NotesInvite(name: "Name", credential: "bad token"))
        let invite = try XCTUnwrap(NotesInvite(name: "Name", credential: token))
        let link = try XCTUnwrap(invite.link)
        let fragment = try XCTUnwrap(link.fragment)
        for base in ["https://example.com/invite", "http://notes-staging.f7z.io/invite",
                     "https://notes-staging.f7z.io/v1/sync", "household-notes://elsewhere",
                     "https://notes-staging.f7z.io/invite?other=1"] {
            XCTAssertNil(NotesInvite(url: try XCTUnwrap(URL(string: base + "#" + fragment))), base)
        }
        XCTAssertNil(NotesInvite(url: try XCTUnwrap(URL(string: "household-notes://invite#v2.invalid"))))
        XCTAssertNil(NotesInvite(url: try XCTUnwrap(URL(string: "household-notes://invite#v1.invalid"))))
    }

    func testExtractsInviteLinkFromRawOrEmbeddedClipboardText() throws {
        let invite = try XCTUnwrap(NotesInvite(name: "Marina", credential: token))
        let link = try XCTUnwrap(invite.link)

        XCTAssertEqual(NotesInvite.extract(from: "  \(link.absoluteString)\n"), link)
        XCTAssertEqual(
            NotesInvite.extract(from: "Join Household Notes here: (\(link.absoluteString))."),
            link
        )
        XCTAssertNil(NotesInvite.extract(from: "Not an invite link at all"))
        XCTAssertNil(NotesInvite.extract(from: "https://example.com/invite#v1.abc"))
        XCTAssertEqual(NotesInvite.maxNameUTF8Bytes, 240)
    }
}

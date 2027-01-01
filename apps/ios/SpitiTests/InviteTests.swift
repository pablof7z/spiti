import Foundation
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import XCTest
@testable import Spiti
@testable import SpitiCore

final class InviteTests: XCTestCase {
    private let token = "synthetic-peer-invite"

    func testQRHTTPSAndAppLinksCarryTheSameToken() throws {
        let invite = try NotesInvite(token: token)
        let parts = try XCTUnwrap(URLComponents(url: invite.link, resolvingAgainstBaseURL: false))
        XCTAssertNil(parts.query)
        XCTAssertEqual(NotesInvite(url: invite.link), invite)
        let appLink = try XCTUnwrap(URL(string: "spiti://invite#\(parts.fragment!)"))
        XCTAssertEqual(NotesInvite(url: appLink), invite)
    }

    func testRejectsWrongOriginMalformedPayloadAndOldLinks() throws {
        XCTAssertThrowsError(try NotesInvite(token: "bad token"))
        let fragment = try XCTUnwrap(try NotesInvite(token: token).link.fragment)
        for base in ["https://example.com/invite", "http://notes.f7z.io/invite",
                     "https://notes.f7z.io/v1/sync", "spiti://elsewhere",
                     "https://notes.f7z.io/invite?other=1"] {
            XCTAssertNil(NotesInvite(url: try XCTUnwrap(URL(string: base + "#" + fragment))), base)
        }
        XCTAssertNil(NotesInvite(url: try XCTUnwrap(URL(string: "spiti://invite#v1.synthetic"))))
    }

    func testExtractsInviteLinkFromRawOrEmbeddedClipboardText() throws {
        let link = try NotesInvite(token: token).link
        XCTAssertEqual(NotesInvite.extract(from: "  \(link.absoluteString)\n"), link)
        XCTAssertEqual(NotesInvite.extract(from: "Join Spiti+ here: (\(link.absoluteString))."), link)
        XCTAssertNil(NotesInvite.extract(from: "Not an invite link at all"))
    }
}

import Foundation
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import XCTest
@testable import Spiti
@testable import SpitiCore

final class NoteDocumentTests: XCTestCase {
    func testLinkedDescriptionsReadOpensidianFrontmatter() {
        let document = NoteDocument("""
        ---
        short-description: 'Calm & quiet'
        description: |-
          First **line**.
          Second line.
        nested:
          short-description: Ignore this
        ---
        # Kitchen
        """)
        XCTAssertEqual(document.linkedDescriptions.short, "Calm & quiet")
        XCTAssertEqual(document.linkedDescriptions.long, "First **line**.\nSecond line.")
    }

    func testLinkedDescriptionsOmitInvalidAndNonStringValues() {
        XCTAssertNil(NoteDocument("---\nshort-description: true\n---").linkedDescriptions.short)
        XCTAssertNil(NoteDocument("---\ndescription: [one, two]\n---").linkedDescriptions.long)
        XCTAssertNil(NoteDocument("---\ndescription: [unterminated\n---").linkedDescriptions.long)
        XCTAssertNil(NoteDocument("---\ndescription: \"  \"\n---").linkedDescriptions.long)
        XCTAssertNil(NoteDocument("---\nshort-desc: Different key\n---").linkedDescriptions.short)
        XCTAssertNil(NoteDocument("# Heading\ndescription: Body text").linkedDescriptions.long)
    }

    func testPinAndEmojiPreserveOtherPropertiesAndMarkdown() throws {
        let original = "---\r\ndue: 2027-01-15\r\n# keep this comment\r\n---\r\n# Plan\r\n- [ ] Call\r\n"
        let pinned = try NoteDocument(original).settingPinned(true)
        let changed = try NoteDocument(pinned).settingIcon("🏗️")
        let document = NoteDocument(changed)
        XCTAssertTrue(document.isPinned)
        XCTAssertEqual(document.icon, "🏗️")
        XCTAssertEqual(document.propertyValue(forKey: "due"), "2027-01-15")
        XCTAssertFalse(document.hasUnsupportedProperties)
        XCTAssertEqual(document.body, NoteDocument(original).body)
        XCTAssertThrowsError(try document.settingIcon("ab"))
        XCTAssertThrowsError(try document.settingIcon("1"))
        XCTAssertTrue(NoteDocument.isEmoji("👨‍👩‍👧‍👦"))
        XCTAssertTrue(NoteDocument.isEmoji("🇬🇷"))

        let unpinned = try document.settingPinned(false)
        XCTAssertFalse(NoteDocument(unpinned).isPinned)
        XCTAssertEqual(try NoteDocument(unpinned).settingIcon(nil), original)
    }

    func testContactTypeFrontmatterParsesAndUpdatesCleanly() throws {
        XCTAssertFalse(NoteDocument("# Maria\n").isContact)
        XCTAssertFalse(NoteDocument("---\ntype: note\n---\n# Maria\n").isContact)
        XCTAssertFalse(NoteDocument("---\ntype:\n---\n# Maria\n").isContact)
        XCTAssertFalse(NoteDocument("---\nphone: \"555-0100\"\n---\n# Maria\n").isContact)

        XCTAssertTrue(NoteDocument("---\ntype: contact\n---\n# Maria\n").isContact)
        XCTAssertTrue(NoteDocument("---\n\"type\": \"contact\"\n---\n# Maria\n").isContact)
        XCTAssertTrue(NoteDocument("---\ntype: 'contact'\n---\n# Maria\n").isContact)
        XCTAssertTrue(NoteDocument("---\nType: Contact # household\n---\n# Maria\n").isContact)

        let plain = "# Maria\nPlumber\n"
        let tagged = try NoteDocument(plain).settingType("contact")
        XCTAssertEqual(tagged, "---\ntype: contact\n---\n" + plain)
        let contactDoc = NoteDocument(tagged)
        XCTAssertTrue(contactDoc.isContact)
        XCTAssertEqual(contactDoc.noteType, "contact")
        XCTAssertFalse(contactDoc.hasUnsupportedProperties)
        XCTAssertEqual(contactDoc.body, plain)

        let cleared = try contactDoc.settingType(nil)
        XCTAssertEqual(cleared, plain)
        XCTAssertFalse(NoteDocument(cleared).isContact)
    }

    func testPlainNoteUsesTheWholeBodyAndAcceptsAProperty() throws {
        let body = "Groceries 🥛\r\nMilk\r\n"
        let plain = NoteDocument(body)
        let updated = try plain.settingProperty(key: "Store", value: "Market")
        let document = NoteDocument(updated)

        XCTAssertEqual(plain.body, body)
        XCTAssertEqual(plain.bodyOffset, 0)
        XCTAssertTrue(plain.canEditProperties)
        XCTAssertEqual(document.body, body)
        XCTAssertEqual(document.userProperties, [.init(key: "Store", value: "Market")])
        XCTAssertEqual(document.replacingBody(with: body), updated)
        XCTAssertEqual(try document.removingProperty(key: "Store"), body)
    }

    func testFreeformKeysAndMultilineUnicodeValuesRoundTrip() throws {
        let key = " Shelf # \"a\" "
        let value = "Café 👩🏽‍🤝‍👩🏻\nSecond line\t# text\r\nLast line\u{2028}After separator"
        let document = try NoteDocument(NoteDocument("Notes").settingProperty(key: key, value: value))
        let renamed = try NoteDocument(document.settingProperty(key: "Budget?", value: "", renaming: key))

        XCTAssertEqual(document.userProperties, [.init(key: key, value: value)])
        XCTAssertEqual(renamed.userProperties, [.init(key: "Budget?", value: "")])
        XCTAssertEqual(renamed.body, "Notes")
    }

    func testPrefixUsesUTF16AndPreservesCRLFAndUnrelatedRows() throws {
        let prefix = "---\r\n# Keep this\r\n\"🌿\" : \"old\"\r\nTags: [one, {two: \"a ] # b\"}] # preserve\r\nCount: 3\r\n---\r\n"
        let document = NoteDocument(prefix + "Packing")
        let updated = try document.settingProperty(key: "🌿", value: "new", renaming: "🌿")

        XCTAssertEqual(document.body, "Packing")
        XCTAssertEqual(document.bodyOffset, prefix.utf16.count)
        XCTAssertEqual(document.replacingBody(with: "Updated body"), prefix + "Updated body")
        XCTAssertEqual(NoteDocument(updated).propertyValue(forKey: "🌿"), "new")
        XCTAssertTrue(updated.contains("Tags: [one, {two: \"a ] # b\"}] # preserve\r\n"))
        XCTAssertTrue(NoteDocument(updated).hasUnsupportedProperties)
    }

    func testSafePlainScalarsRemainReadableAndUnsupportedTypesArePreserved() throws {
        let source = "---\nLocation: Athens # trip\nNotes: \"a # b\" # comment\nTags: [gear, food]\nArchived: true\nCount: 3\n---\nBody"
        let document = NoteDocument(source)

        XCTAssertEqual(document.userProperties, [.init(key: "Location", value: "Athens"),
                                                   .init(key: "Notes", value: "a # b"),
                                                   .init(key: "Count", value: "3")])
        XCTAssertTrue(document.hasUnsupportedProperties)
        XCTAssertThrowsError(try document.removingProperty(key: "Tags")) {
            XCTAssertEqual($0 as? NoteDocument.EditError, .unsupportedProperty)
        }
    }

    func testKeyValidationPreventsDuplicateAndReservedNamesAndRetainsOtherRows() throws {
        let existing = try NoteDocument("Packing").settingProperty(key: "Café", value: "Bag")
        let document = NoteDocument(existing)

        XCTAssertThrowsError(try document.settingProperty(key: "  CAFE\u{0301}\u{FEFF}", value: "Other")) {
            XCTAssertEqual($0 as? NoteDocument.EditError, .duplicateKey)
        }
        XCTAssertThrowsError(try document.settingProperty(key: " archived ", value: "true")) {
            XCTAssertEqual($0 as? NoteDocument.EditError, .reservedKey)
        }
        for key in ["  ", "Broken\nKey", "Broken\u{000B}Key", "Broken\0Key"] {
            XCTAssertThrowsError(try document.settingProperty(key: key, value: "Other")) {
                XCTAssertEqual($0 as? NoteDocument.EditError, .invalidKey)
            }
        }
        XCTAssertEqual(document.replacingBody(with: "Packing"), existing)
    }

    func testAmbiguousFrontmatterStaysAccessibleAsText() throws {
        let ambiguous = [
            "---",
            "---\nMissing closing delimiter\nBody",
            "---\nTheme: dark\n theme: light\n---\nBody",
            "---\nTheme: dark\n\"THEME\": light\n---\nBody",
            "---\nTags: [gear,\nLocation: Athens\n---\nBody",
            "---\nNotes: \"draft\nLocation: Athens\n---\nBody",
        ]
        for source in ambiguous {
            let document = NoteDocument(source)
            XCTAssertFalse(document.canEditProperties, source)
            XCTAssertEqual(document.body, source)
            XCTAssertEqual(document.bodyOffset, 0)
            XCTAssertThrowsError(try document.settingProperty(key: "Location", value: "Athens")) {
                XCTAssertEqual($0 as? NoteDocument.EditError, .unavailable)
            }
        }
    }

    func testAddingBodyAfterClosingDelimiterAtEndOfFileInsertsOneSeparator() {
        let source = "---\r\nLocation: Athens\r\n---"
        let document = NoteDocument(source)
        XCTAssertEqual(document.body, "")
        XCTAssertEqual(document.bodyOffset, source.utf16.count)
        XCTAssertEqual(document.replacingBody(with: "Body"), source + "\r\nBody")
    }

    func testReplacingBodyPreservesHeaderlessByteOrderMark() {
        let document = NoteDocument("\u{FEFF}Original")
        XCTAssertEqual(document.body, "Original")
        XCTAssertEqual(document.bodyOffset, 1)
        XCTAssertEqual(document.propertiesSource, "")
        XCTAssertEqual(document.replacingBody(with: "Updated"), "\u{FEFF}Updated")
    }

    func testRemovingLastPropertyDoesNotExposeAFrontmatterLikeBody() throws {
        let body = "---\nExample: preserved\n---\nSample note"
        let document = NoteDocument("---\nLabel: Sample\n---\n" + body)
        let updated = NoteDocument(try document.removingProperty(key: "Label"))

        XCTAssertEqual(updated.body, body)
        XCTAssertTrue(updated.userProperties.isEmpty)
    }

    func testAssignedToCanBeSetAndCleared() throws {
        let assignee = "[@Jordan](household-member:47a8121f-609a-4602-8cf0-5d92880ede85)"
        let assigned = try NoteDocument(NoteDocument("Packing").settingProperty(key: "Assigned to", value: assignee, propertyType: .entityMember))
        let cleared = try NoteDocument(assigned.settingProperty(key: "Assigned to", value: nil, propertyType: .entityMember))

        XCTAssertEqual(assigned.propertyValue(forKey: "Assigned to"), assignee)
        XCTAssertNil(cleared.propertyValue(forKey: "Assigned to"))
        XCTAssertTrue(cleared.userProperties.isEmpty)
        XCTAssertEqual(cleared.body, "Packing")
    }

    func testUnsupportedBuiltInValueIsPreserved() throws {
        let source = "---\nAssigned to: [Marina, Jordan]\n---\nPacking"
        let document = NoteDocument(source)
        XCTAssertTrue(try document.settingProperty(key: "Saved", value: "")
            .contains("Assigned to: [Marina, Jordan]\n"))
    }

    func testCalendarDateAndDateRangeFrontmatterRoundTripWithoutUnsupportedWarning() throws {
        let source = """
        ---
        date: 2026-12-15
        date-range: 2026-12-20 09:30 to 2026-12-20 11:00
        due: 2026-12-10
        ---
        # Event
        """
        let doc = NoteDocument(source)
        XCTAssertFalse(doc.hasUnsupportedProperties)
        XCTAssertEqual(doc.propertyValue(forKey: "date"), "2026-12-15")
        XCTAssertEqual(doc.propertyValue(forKey: "due"), "2026-12-10")
        let parsedRange = WorkspaceDateRange.parse(doc.propertyValue(forKey: "date-range") ?? "")
        XCTAssertNotNil(parsedRange)
        XCTAssertEqual(parsedRange?.hasTime, true)

        // Alternative syntax: ISO slash, dots, same-day shorthand, inline YAML array, quoted
        XCTAssertNotNil(WorkspaceDateRange.parse("2026-12-20..2026-12-24"))
        XCTAssertNotNil(WorkspaceDateRange.parse("2026-12-20T09:00/2026-12-20T10:30"))
        XCTAssertNotNil(WorkspaceDateRange.parse("2026-12-20 09:30 - 11:00"))
        XCTAssertNotNil(WorkspaceDateRange.parse("[2026-12-20, 2026-12-24]"))
        XCTAssertNil(WorkspaceDateRange.parse("2026-12-24 to 2026-12-20"))
        XCTAssertNil(WorkspaceDateRange.parse("not-a-date"))

        // Programmatic write and clear
        let setDate = try NoteDocument("# Plan\n").settingProperty(key: "date", value: "2026-12-18", propertyType: .date)
        XCTAssertEqual(NoteDocument(setDate).propertyValue(forKey: "date"), "2026-12-18")
        XCTAssertTrue(setDate.contains("date: 2026-12-18"))
        let clearedDate = try NoteDocument(setDate).settingProperty(key: "date", value: nil, propertyType: .date)
        XCTAssertNil(NoteDocument(clearedDate).propertyValue(forKey: "date"))
        XCTAssertEqual(clearedDate, "# Plan\n")

        let range = WorkspaceDateRange.parse("2026-12-20 to 2026-12-24")!
        let setRange = try NoteDocument("# Trip\n").settingProperty(key: "date-range", value: range.formattedYAML(), propertyType: .dateRange)
        XCTAssertTrue(setRange.contains("date-range: 2026-12-20 to 2026-12-24"))
        XCTAssertEqual(WorkspaceDateRange.parse(NoteDocument(setRange).propertyValue(forKey: "date-range") ?? "")?.hasTime, false)
    }

    func testFrontmatterAbsorbsTrailingBlankLinesAndRoundTripsLosslessly() throws {
        let source = "---\nicon: 🗂️\n---\n\n# Questions\n\n- Inbox\n"
        let document = NoteDocument(source)

        XCTAssertEqual(document.icon, "🗂️")
        XCTAssertEqual(document.body, "# Questions\n\n- Inbox\n")
        XCTAssertEqual(document.bodyOffset, ("---\nicon: 🗂️\n---\n\n" as NSString).length)
        XCTAssertEqual(document.replacingBody(with: "# Answers\n"), "---\nicon: 🗂️\n---\n\n# Answers\n")

        let pinned = try document.settingPinned(true)
        XCTAssertEqual(pinned, "---\nicon: 🗂️\npinned: true\n---\n\n# Questions\n\n- Inbox\n")

        let clearedIcon = try document.settingIcon(nil)
        XCTAssertEqual(clearedIcon, "# Questions\n\n- Inbox\n")
    }

    func testIconPropertyPreservesEmojiAndImageAssetPaths() {
        XCTAssertEqual(NoteDocument("---\nicon: 🔥\n---\n# Fire\n").icon, "🔥")
        XCTAssertEqual(
            NoteDocument("---\nicon: cauce/cauce-d-flow-iris.png\n---\n# Cauce\n").icon,
            "cauce/cauce-d-flow-iris.png"
        )
        XCTAssertNil(NoteDocument("---\nicon: rectangle.split.3x1\n---\n# View\n").icon)
        XCTAssertNil(NoteDocument("---\nicon: plain-text\n---\n# Plain\n").icon)
    }

    func testSummaryItemsAutoHidesConfiguredFrontmatterKeysCaseInsensitively() throws {
        let doc = NoteDocument("""
        ---
        short-description: Podcast player with transcripts
        Description: Podcast player with transcripts and conversational playback
        status: active
        aliases: pod0
        ---
        # Pod0
        """)

        // Default auto-hide omits short-description and description (case-insensitive)
        XCTAssertEqual(
            NotePropertiesView.summaryItems(for: doc, roster: nil),
            ["status: active", "aliases: pod0"]
        )

        // Custom auto-hide list can hide additional keys or show previously hidden ones
        XCTAssertEqual(
            NotePropertiesView.summaryItems(for: doc, roster: nil, autoHiddenKeys: ["aliases", "status"]),
            [
                "short-description: Podcast player with transcripts",
                "Description: Podcast player with transcripts and conversational playback",
            ]
        )

        // Empty auto-hide list shows every property
        XCTAssertEqual(
            NotePropertiesView.summaryItems(for: doc, roster: nil, autoHiddenKeys: []).count,
            4
        )

        // Note with only default-hidden keys produces an empty preview bar
        let onlyHidden = NoteDocument("""
        ---
        short-description: Brief summary
        description: Full summary
        ---
        # Pod0
        """)
        XCTAssertEqual(
            NotePropertiesView.summaryItems(for: onlyHidden, roster: nil),
            []
        )
    }

    @MainActor
    func testWorkspaceStoreCurrentMemberReferenceResolvesRosterAndDisplayNameFallback() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-member-ref-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        XCTAssertNil(store.currentMemberReference)

        try store.setDisplayName("  Pablo  ")
        XCTAssertEqual(store.currentMemberReference, "Pablo")

        try store.notes.createGroup(name: "Household", displayName: "Pablo", localFixture: true)
        try store.reload()
        let current = try XCTUnwrap(store.roster?.currentMember)
        let roster = try XCTUnwrap(store.roster)
        XCTAssertEqual(store.currentMemberReference, current.reference(in: roster))
    }
}

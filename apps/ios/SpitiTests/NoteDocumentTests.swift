import Foundation
import XCTest
@testable import Spiti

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
        XCTAssertEqual(document.dueDateString, "2027-01-15")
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

    func testLockFrontmatterTogglesTrueAndFalseAndPreservesContent() throws {
        let plain = "# House Rules\n- [ ] Check gas valve\n"
        XCTAssertFalse(NoteDocument(plain).isLocked)

        let locked = try NoteDocument(plain).settingLocked(true)
        XCTAssertEqual(locked, "---\nlock: true\n---\n" + plain)
        let lockedDoc = NoteDocument(locked)
        XCTAssertTrue(lockedDoc.isLocked)
        XCTAssertFalse(lockedDoc.hasUnsupportedProperties)
        XCTAssertTrue(lockedDoc.customProperties.isEmpty)
        XCTAssertEqual(lockedDoc.body, plain)
        XCTAssertThrowsError(try lockedDoc.settingProperty(key: "lock", value: "true")) {
            XCTAssertEqual($0 as? NoteDocument.EditError, .reservedKey)
        }

        let unlocked = try lockedDoc.settingLocked(false)
        XCTAssertEqual(unlocked, "---\nlock: false\n---\n" + plain)
        let unlockedDoc = NoteDocument(unlocked)
        XCTAssertFalse(unlockedDoc.isLocked)
        XCTAssertFalse(unlockedDoc.hasUnsupportedProperties)
        XCTAssertEqual(unlockedDoc.body, plain)

        let existing = "---\r\ndue: 2027-01-15\r\nLock: false\r\n---\r\n# Plan\r\n"
        let relocked = try NoteDocument(existing).settingLocked(true)
        XCTAssertEqual(relocked, "---\r\ndue: 2027-01-15\r\nLock: true\r\n---\r\n# Plan\r\n")
        XCTAssertTrue(NoteDocument(relocked).isLocked)
        XCTAssertEqual(NoteDocument(relocked).dueDateString, "2027-01-15")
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
        XCTAssertEqual(document.customProperties, [.init(key: "Store", value: "Market")])
        XCTAssertEqual(document.replacingBody(with: body), updated)
        XCTAssertEqual(try document.removingProperty(key: "Store"), body)
    }

    func testFreeformKeysAndMultilineUnicodeValuesRoundTrip() throws {
        let key = " Shelf: # \"a\" "
        let value = "Café 👩🏽‍🤝‍👩🏻\nSecond line\t# text\r\nLast line\u{2028}After separator"
        let document = try NoteDocument(NoteDocument("Notes").settingProperty(key: key, value: value))
        let renamed = try NoteDocument(document.settingProperty(key: "Budget?", value: "", renaming: key))

        XCTAssertEqual(document.customProperties, [.init(key: key, value: value)])
        XCTAssertEqual(renamed.customProperties, [.init(key: "Budget?", value: "")])
        XCTAssertEqual(renamed.body, "Notes")
    }

    func testPrefixUsesUTF16AndPreservesCRLFAndUnrelatedRows() throws {
        let prefix = "---\r\n# Keep this\r\n\"🌿\" : \"old\"\r\nTags: [one, {two: \"a ] # b\"}] # preserve\r\nCount: 3\r\n---\r\n"
        let document = NoteDocument(prefix + "Packing")
        let updated = try document.settingProperty(key: "🌿", value: "new", renaming: "🌿")

        XCTAssertEqual(document.body, "Packing")
        XCTAssertEqual(document.bodyOffset, prefix.utf16.count)
        XCTAssertEqual(document.replacingBody(with: "Updated body"), prefix + "Updated body")
        XCTAssertEqual(updated, prefix.replacingOccurrences(of: "\"🌿\" : \"old\"", with: "\"🌿\": \"new\"") + "Packing")
        XCTAssertTrue(NoteDocument(updated).hasUnsupportedProperties)
    }

    func testSafePlainScalarsRemainReadableAndUnsupportedTypesArePreserved() throws {
        let source = "---\nLocation: Athens # trip\nNotes: \"a # b\" # comment\nTags: [gear, food]\nArchived: true\nCount: 3\n---\nBody"
        let document = NoteDocument(source)

        XCTAssertEqual(document.customProperties, [.init(key: "Location", value: "Athens"),
                                                   .init(key: "Notes", value: "a # b")])
        XCTAssertTrue(document.hasUnsupportedProperties)
        XCTAssertThrowsError(try document.removingProperty(key: "Count")) {
            XCTAssertEqual($0 as? NoteDocument.EditError, .unsupportedProperty)
        }
    }

    func testKeyValidationPreventsDuplicateAndReservedNamesAndRetainsOtherRows() throws {
        let existing = try NoteDocument("Packing").settingProperty(key: "Café", value: "Bag")
        let document = NoteDocument(existing)

        XCTAssertThrowsError(try document.settingProperty(key: "  CAFE\u{0301}\u{FEFF}", value: "Other")) {
            XCTAssertEqual($0 as? NoteDocument.EditError, .duplicateKey)
        }
        XCTAssertThrowsError(try document.settingProperty(key: " Assigned to ", value: "Jordan")) {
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

    func testRemovingLastPropertyDoesNotExposeAFrontmatterLikeBody() throws {
        let body = "---\nExample: preserved\n---\nSample note"
        let document = NoteDocument("---\nLabel: Sample\n---\n" + body)
        let updated = NoteDocument(try document.removingProperty(key: "Label"))

        XCTAssertEqual(updated.body, body)
        XCTAssertTrue(updated.customProperties.isEmpty)
    }

    func testBuiltInPeopleCanBeSetAndClearedIndependently() throws {
        let author = "[@Marina](household-member:5f922f49-763b-4b9b-99d5-3eb404136e84)"
        let assignee = "[@Jordan](household-member:47a8121f-609a-4602-8cf0-5d92880ede85)"
        let document = try NoteDocument(NoteDocument("Packing").settingPerson(.createdBy, reference: author))
        let assigned = try NoteDocument(document.settingPerson(.assignedTo, reference: assignee))
        let cleared = try NoteDocument(assigned.settingPerson(.assignedTo, reference: nil))

        XCTAssertEqual(assigned.assignedTo, assignee)
        XCTAssertEqual(cleared.createdBy, author)
        XCTAssertNil(cleared.assignedTo)
        XCTAssertTrue(cleared.customProperties.isEmpty)
        XCTAssertEqual(cleared.body, "Packing")
    }

    func testUnsupportedBuiltInValueIsPreserved() throws {
        let source = "---\nAssigned to: [Marina, Jordan]\n---\nPacking"
        let document = NoteDocument(source)
        XCTAssertFalse(document.canEditPerson(.assignedTo))
        XCTAssertThrowsError(try document.settingPerson(.assignedTo, reference: nil)) {
            XCTAssertEqual($0 as? NoteDocument.EditError, .unsupportedProperty)
        }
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
        XCTAssertEqual(doc.calendarDateString, "2026-12-15")
        XCTAssertEqual(doc.dueDateString, "2026-12-10")
        XCTAssertNotNil(doc.dateRange)
        XCTAssertEqual(doc.dateRange?.hasTime, true)
        XCTAssertTrue(doc.canEditCalendarDate)
        XCTAssertTrue(doc.canEditDateRange)

        // Alternative syntax: ISO slash, dots, same-day shorthand, inline YAML array, quoted
        XCTAssertNotNil(WorkspaceDateRange.parse("2026-12-20..2026-12-24"))
        XCTAssertNotNil(WorkspaceDateRange.parse("2026-12-20T09:00/2026-12-20T10:30"))
        XCTAssertNotNil(WorkspaceDateRange.parse("2026-12-20 09:30 - 11:00"))
        XCTAssertNotNil(WorkspaceDateRange.parse("[2026-12-20, 2026-12-24]"))
        XCTAssertNil(WorkspaceDateRange.parse("2026-12-24 to 2026-12-20"))
        XCTAssertNil(WorkspaceDateRange.parse("not-a-date"))

        // Programmatic write and clear
        let setDate = try NoteDocument("# Plan\n").settingCalendarDate("2026-12-18")
        XCTAssertEqual(NoteDocument(setDate).calendarDateString, "2026-12-18")
        XCTAssertTrue(setDate.contains("date: 2026-12-18"))
        let clearedDate = try NoteDocument(setDate).settingCalendarDate(nil)
        XCTAssertNil(NoteDocument(clearedDate).calendarDateString)
        XCTAssertEqual(clearedDate, "# Plan\n")

        let range = WorkspaceDateRange.parse("2026-12-20 to 2026-12-24")!
        let setRange = try NoteDocument("# Trip\n").settingDateRange(range)
        XCTAssertTrue(setRange.contains("date-range: 2026-12-20 to 2026-12-24"))
        XCTAssertEqual(NoteDocument(setRange).dateRange?.hasTime, false)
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

    func testLockFrontmatterRecordsAndClearsLockedByMember() throws {
        let plain = "# House Rules\n- [ ] Check gas valve\n"
        let lockedByName = try NoteDocument(plain).settingLocked(true, by: "Pablo")
        XCTAssertEqual(lockedByName, "---\nlock: true\nlocked_by: Pablo\n---\n" + plain)
        let docByName = NoteDocument(lockedByName)
        XCTAssertTrue(docByName.isLocked)
        XCTAssertEqual(docByName.lockedBy, "Pablo")
        XCTAssertFalse(docByName.hasUnsupportedProperties)
        XCTAssertTrue(docByName.customProperties.isEmpty)
        XCTAssertThrowsError(try docByName.settingProperty(key: "locked_by", value: "Other")) {
            XCTAssertEqual($0 as? NoteDocument.EditError, .reservedKey)
        }
        XCTAssertThrowsError(try docByName.settingProperty(key: "locked by", value: "Other")) {
            XCTAssertEqual($0 as? NoteDocument.EditError, .reservedKey)
        }
        XCTAssertThrowsError(try docByName.removingProperty(key: "Locked_By")) {
            XCTAssertEqual($0 as? NoteDocument.EditError, .reservedKey)
        }

        let unlocked = try docByName.settingLocked(false)
        XCTAssertEqual(unlocked, "---\nlock: false\n---\n" + plain)
        XCTAssertFalse(NoteDocument(unlocked).isLocked)
        XCTAssertNil(NoteDocument(unlocked).lockedBy)

        let memberRef = "[@Marina](household-member:5f922f49-763b-4b9b-99d5-3eb404136e84)"
        let lockedByRef = try NoteDocument(plain).settingLocked(true, by: memberRef)
        let docByRef = NoteDocument(lockedByRef)
        XCTAssertTrue(docByRef.isLocked)
        XCTAssertEqual(docByRef.lockedBy, memberRef)
        XCTAssertFalse(docByRef.hasUnsupportedProperties)
        XCTAssertTrue(docByRef.customProperties.isEmpty)
        XCTAssertNil(NoteDocument(try docByRef.settingLocked(false)).lockedBy)

        // Reads legacy `Locked By` and normalizes to `locked_by` on re-lock; preserves `LOCKED_BY` casing
        let legacyKey = "---\nLOCK: false\nLocked By:   Alex  \n---\n# Plan\n"
        XCTAssertEqual(NoteDocument(legacyKey).lockedBy, "Alex")
        let relockedFromLegacy = try NoteDocument(legacyKey).settingLocked(true, by: "Marina")
        XCTAssertTrue(relockedFromLegacy.contains("LOCK: true"))
        XCTAssertTrue(relockedFromLegacy.contains("locked_by: Marina"))
        XCTAssertEqual(NoteDocument(relockedFromLegacy).lockedBy, "Marina")

        let existingCasing = "---\nLOCK: false\nLOCKED_BY: Alex\n---\n# Plan\n"
        let relocked = try NoteDocument(existingCasing).settingLocked(true, by: "Marina")
        XCTAssertTrue(relocked.contains("LOCKED_BY: Marina"))
        XCTAssertEqual(NoteDocument(relocked).lockedBy, "Marina")
    }

    func testCanBeUnlockedMatchesOnlyLocker() throws {
        let pabloID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let eleniID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let pablo = HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true)
        let eleni = HouseholdMember(id: eleniID, name: "Eleni", detail: nil, active: true)
        let pabloRoster = HouseholdRoster(currentMemberID: pabloID, members: [pablo, eleni])
        let eleniRoster = HouseholdRoster(currentMemberID: eleniID, members: [pablo, eleni])

        let lockedByPablo = NoteDocument(try NoteDocument("# Notes\n").settingLocked(true, by: pablo.reference(in: pabloRoster)))
        XCTAssertTrue(lockedByPablo.canBeUnlocked(by: pabloRoster, displayName: "Pablo"))
        XCTAssertFalse(lockedByPablo.canBeUnlocked(by: eleniRoster, displayName: "Eleni"))

        // Plain-name fallback when locked without roster reference
        let lockedByPlainName = NoteDocument("---\nlock: true\nlocked_by: Pablo\n---\n# Notes\n")
        XCTAssertTrue(lockedByPlainName.canBeUnlocked(by: pabloRoster, displayName: "Pablo"))
        XCTAssertTrue(lockedByPlainName.canBeUnlocked(by: nil, displayName: "pablo"))
        XCTAssertFalse(lockedByPlainName.canBeUnlocked(by: eleniRoster, displayName: "Eleni"))
        XCTAssertFalse(lockedByPlainName.canBeUnlocked(by: nil, displayName: "Eleni"))

        // Legacy lock without locked_by stays unlockable
        let lockWithoutOwner = NoteDocument("---\nlock: true\n---\n# Notes\n")
        XCTAssertTrue(lockWithoutOwner.canBeUnlocked(by: eleniRoster, displayName: "Eleni"))
    }

    func testSummaryItemsIncludeLockedByOnlyWhenLockedAndResolveRoster() throws {
        let alexID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let alex = HouseholdMember(id: alexID, name: "Alex", detail: "Kitchen", active: true)
        let formerID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let former = HouseholdMember(id: formerID, name: "Casey", detail: nil, active: false)
        let roster = HouseholdRoster(currentMemberID: alexID, members: [alex, former])

        let staleUnlocked = NoteDocument("""
        ---
        lock: false
        locked by: Pablo
        Created by: "\(alex.reference(in: roster))"
        ---
        # Rules
        """)
        XCTAssertEqual(
            NotePropertiesView.summaryItems(for: staleUnlocked, roster: roster),
            ["Created by: Alex"]
        )

        let lockedWithRoster = NoteDocument(try staleUnlocked.settingLocked(true, by: alex.reference(in: roster)))
        XCTAssertEqual(
            NotePropertiesView.summaryItems(for: lockedWithRoster, roster: roster),
            ["Locked by: Alex", "Created by: Alex"]
        )

        let lockedByFormer = NoteDocument(try NoteDocument("# Notes\n").settingLocked(true, by: former.reference(in: roster)))
        XCTAssertEqual(
            NotePropertiesView.summaryItems(for: lockedByFormer, roster: roster),
            ["Locked by: Casey (former member)"]
        )

        let lockedOfflineFallback = NoteDocument(try NoteDocument("# Notes\n").settingLocked(true, by: "Pablo"))
        XCTAssertEqual(
            NotePropertiesView.summaryItems(for: lockedOfflineFallback, roster: nil),
            ["Locked by: Pablo"]
        )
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

        // Locked by remains visible even if other keys are hidden
        let locked = NoteDocument(try onlyHidden.settingLocked(true, by: "Pablo"))
        XCTAssertEqual(
            NotePropertiesView.summaryItems(for: locked, roster: nil),
            ["Locked by: Pablo"]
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

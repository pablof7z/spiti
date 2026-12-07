import UIKit
import XCTest

final class BlockWorkspaceWorkflowTests: XCTestCase {
    @MainActor
    private func openNotesTab(_ app: XCUIApplication) {
        let notesTab = app.tabBars.buttons["Notes"]
        XCTAssertTrue(notesTab.waitForExistence(timeout: 10))
        if !notesTab.isSelected {
            notesTab.tap()
        }
    }

    @MainActor
    private func openHomeTab(_ app: XCUIApplication) {
        let homeTab = app.tabBars.buttons["Home"]
        XCTAssertTrue(homeTab.waitForExistence(timeout: 10))
        if !homeTab.isSelected {
            homeTab.tap()
        }
    }

    @MainActor
    private func openContactsTab(_ app: XCUIApplication) {
        let contactsTab = app.tabBars.buttons["Contacts"]
        XCTAssertTrue(contactsTab.waitForExistence(timeout: 10))
        if !contactsTab.isSelected {
            contactsTab.tap()
        }
    }

    @MainActor
    private func scrollToFind(_ element: XCUIElement, in container: XCUIElement, maxSwipes: Int = 4) -> Bool {
        if element.waitForExistence(timeout: 3) {
            return true
        }
        for _ in 0..<maxSwipes {
            container.swipeUp()
            if element.waitForExistence(timeout: 2) {
                return true
            }
        }
        return false
    }

    @MainActor
    func testSearchOpensNoteFromMisspelledBodyWord() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        let search = app.buttons["home-search-button"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("direclty")
        XCTAssertEqual(field.value as? String, "direclty")

        let result = app.buttons["search-result-3.md"]
        if !result.isHittable {
            field.typeText("\n")
            XCTAssertEqual(field.value as? String, "direclty")
        }
        XCTAssertTrue(scrollToFind(result, in: app))
        if !result.isHittable { app.swipeUp() }
        capture("Search result for a misspelled note word", in: app)
        result.tap()

        let editor = app.textViews["Note text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue((editor.value as? String)?.contains("Opens directly from README") == true)
        capture("Opened note from the search result", in: app)
    }

    @MainActor
    func testHomeFeedSearchHashtagsAndContactsCRM() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        // 1. Home tab opens with top-right Search + Settings, Due This Week, and Recently Modified
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["home-search-button"].exists)
        XCTAssertTrue(app.buttons["home-settings-button"].exists)
        XCTAssertTrue(app.tabBars.buttons["Home"].exists)
        XCTAssertTrue(app.tabBars.buttons["Notes"].exists)
        XCTAssertTrue(app.tabBars.buttons["Contacts"].exists)
        XCTAssertTrue(app.staticTexts["Due This Week"].waitForExistence(timeout: 5))
        capture("Home feed with Due This Week and Recently Modified", in: app)
        try audit(app)
        XCTAssertTrue(scrollToFind(app.buttons["home-due-crm/maria-garcia.md"], in: app))
        XCTAssertTrue(scrollToFind(app.buttons["home-due-3.md"], in: app))

        // 2. Workspace-wide Search + #hashtag filtering across notes and contacts
        app.buttons["home-search-button"].tap()
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 5))
        let homeTag = app.buttons["search-tag-home"]
        XCTAssertTrue(scrollToFind(homeTag, in: app))
        homeTag.tap()
        capture("Workspace search filtered by #home", in: app)
        try audit(app)
        XCTAssertTrue(scrollToFind(app.buttons["search-result-README.md"], in: app))
        XCTAssertTrue(scrollToFind(app.buttons["search-result-crm/maria-garcia.md"], in: app))
        app.navigationBars["Search"].buttons["Done"].tap()

        // 3. Contacts tab (Markdown CRM under /crm/) with tag filter and New Contact creation
        openContactsTab(app)
        XCTAssertTrue(app.navigationBars["Contacts"].waitForExistence(timeout: 5))
        capture("Contacts CRM list", in: app)
        try audit(app)
        XCTAssertTrue(scrollToFind(app.buttons["contact-row-crm/maria-garcia.md"], in: app))
        XCTAssertTrue(scrollToFind(app.buttons["contact-row-crm/dr-patel.md"], in: app))
        // Scroll back to top for tag chips if we had to scroll at AXXXL
        let plumberChip = app.buttons["crm-tag-plumber"]
        for _ in 0..<4 where !plumberChip.exists {
            app.swipeDown()
        }
        XCTAssertTrue(plumberChip.waitForExistence(timeout: 5))
        plumberChip.tap()
        XCTAssertTrue(scrollToFind(app.buttons["contact-row-crm/maria-garcia.md"], in: app))
        XCTAssertFalse(app.buttons["contact-row-crm/dr-patel.md"].exists)
        for _ in 0..<4 where !plumberChip.exists {
            app.swipeDown()
        }
        plumberChip.tap()

        // Create a new contact -> saves /crm/carlos-vega.md with frontmatter + notes
        app.buttons["add-contact-button"].tap()
        let nameField = app.textFields["new-contact-name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText("Carlos Vega")
        let roleField = app.textFields["new-contact-role"]
        XCTAssertTrue(scrollToFind(roleField, in: app))
        roleField.tap()
        roleField.typeText("Electrician")
        let phoneField = app.textFields["new-contact-phone"]
        XCTAssertTrue(scrollToFind(phoneField, in: app))
        phoneField.tap()
        phoneField.typeText("+1-555-0199")
        app.buttons["save-contact-button"].tap()

        // Opens contact detail with interactive contact header card + single-UITextView editor
        XCTAssertTrue(app.buttons["contact-edit-fields"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textViews["Note text"].waitForExistence(timeout: 5))
        capture("Contact detail with frontmatter card and Markdown notes", in: app)
        try audit(app)
    }

    @MainActor
    func testNotesFolderSettingsAndPickerCancellation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let choose = app.buttons["Choose folder…"]
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["current-notes-folder"].label, "App storage")
        capture("Notes folder in Settings", in: app)
        choose.tap()
        XCTAssertTrue(app.buttons["Open"].firstMatch.waitForExistence(timeout: 10))
        let cancel = app.buttons["Cancel"].firstMatch
        if !cancel.exists {
            app.tabBars.buttons["Recents"].tap()
        }
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), app.debugDescription)
        capture("System folder picker", in: app)
        cancel.tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["current-notes-folder"].label, "App storage")
        app.navigationBars["Settings"].buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testOpenExistingFolderAndReopenAfterEditing() throws {
        continueAfterFailure = false
        guard let folderName = ProcessInfo.processInfo.environment["NOTES_FOLDER_REVIEW_FIXTURE"] else {
            throw XCTSkip("No Markdown folder fixture in local Files storage")
        }
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        app.buttons["Choose folder…"].tap()
        let browse = app.tabBars.buttons["Browse"].firstMatch
        XCTAssertTrue(browse.waitForExistence(timeout: 10))
        if !browse.isSelected { browse.tap() }
        let openedFolder = app.buttons["\(folderName), Actions Menu"].firstMatch
        if !openedFolder.waitForExistence(timeout: 3) {
            let onDevice = app.staticTexts["On My iPhone"].firstMatch
            if onDevice.waitForExistence(timeout: 3) { onDevice.tap() }
            let folder = app.cells["\(folderName), Folder"].firstMatch
            XCTAssertTrue(folder.waitForExistence(timeout: 5), app.debugDescription)
            folder.images.firstMatch.tap()
        }
        XCTAssertTrue(openedFolder.waitForExistence(timeout: 5), app.debugDescription)
        capture("Selected folder in system picker", in: app)
        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()

        openNotesTab(app)
        let check = app.buttons.matching(NSPredicate(format: "label == %@", "Pack snacks")).firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 5), app.debugDescription)
        check.tap()
        XCTAssertEqual(check.value as? String, "Completed")
        capture("Existing folder after editing", in: app)
        app.terminate()
        app.launch()
        openNotesTab(app)
        XCTAssertTrue(check.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(check.value as? String, "Completed")
        openHomeTab(app)
        settings.tap()
        XCTAssertEqual(app.staticTexts["current-notes-folder"].label, folderName)
        app.buttons["Use app storage"].tap()
        openNotesTab(app)
        XCTAssertTrue(app.links["Linked note"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testFreshPeerInviteAndNoteHandoff() throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        guard let invite = environment["NOTES_PEER_REVIEW_INVITE"] else {
            throw XCTSkip("No isolated group peer fixture configured")
        }
        let reviewID = try XCTUnwrap(environment["NOTES_PEER_REVIEW_ID"])
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = reviewID
        app.launchEnvironment["SPITI_PEER_REVIEW"] = "1"
        app.launch()

        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        app.buttons["Join a Group"].tap()
        XCTAssertTrue(app.textFields["Invite link"].waitForExistence(timeout: 5))
        capture("Join a group", in: app)
        let inviteURL = try XCTUnwrap(URL(string: invite))
        UIPasteboard.general.url = inviteURL
        let paste = app.buttons["Paste invite link"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        openNotesTab(app)

        if let text = environment["NOTES_PEER_REVIEW_WRITE"] {
            let editor = app.textViews.firstMatch
            XCTAssertTrue(editor.waitForExistence(timeout: 5))
            editor.tap()
            editor.typeText(text)
            XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", text))
                .firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(app.images["waiting-to-share"].exists)
            if let markdownPath = environment["NOTES_PEER_REVIEW_KIND2_MARKDOWN"] {
                let handoff = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    (try? String(contentsOfFile: markdownPath, encoding: .utf8))?.contains(text) == true
                }, object: nil)
                wait(for: [handoff], timeout: 15)
            }
        } else if let text = environment["NOTES_PEER_REVIEW_EXPECT"] {
            XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", text))
                .firstMatch.waitForExistence(timeout: 15))
        }
        if let fixture = environment["NOTES_PEER_REVIEW_PRESENCE_DIR"] {
            let people = app.buttons["People in this note"]
            XCTAssertTrue(people.waitForExistence(timeout: 5))
            capture("Online peer and live caret", in: app)
            people.tap()
            let editing = app.descendants(matching: .any)["Alex, editing"].firstMatch
            XCTAssertTrue(editing.waitForExistence(timeout: 5))
            capture("Online peer editing", in: app)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).tap()
            XCTAssertTrue(people.waitForExistence(timeout: 5))

            let signal = URL(fileURLWithPath: fixture).appendingPathComponent("leave")
            try Data().write(to: signal, options: .atomic)
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: people)
            wait(for: [gone], timeout: 5)
            capture("Live peer departed", in: app)
        }
        capture("Enrolled workspace", in: app)
    }

    @MainActor
    func testReadmeDirectoryCardsAutoSortNewFileCaretAndPhotos() throws {
        continueAfterFailure = false
        let reviewID = UUID().uuidString
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = reviewID
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launchEnvironment["SPITI_UI_REVIEW_COLLABORATOR"] = "1"
        app.launch()

        // 1. Switch to Notes tab -> /README.md opens as ONE real UITextView + live collaborator cursor & highlights + directory file cards below
        openNotesTab(app)
        let editor = app.textViews["Note text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertEqual(app.collectionViews.count, 0)
        XCTAssertTrue(app.buttons["new-note-button"].exists)
        XCTAssertTrue(app.buttons["People in this note"].waitForExistence(timeout: 5))
        let initialValue = editor.value as? String ?? ""
        XCTAssertTrue(initialValue.contains("Household Home"))
        XCTAssertTrue(initialValue.contains("Shampoo"))
        XCTAssertTrue(initialValue.contains("item1"))
        capture("Notes README with live collaborator cursor and directory cards", in: app)
        try audit(app)

        // 2. Checkbox 'Shampoo': 1-tap toggles completion AND auto-sorts Shampoo below Flight ticket
        let shampooCheck = app.buttons.matching(NSPredicate(format: "label == %@", "Shampoo")).firstMatch
        let flightCheck = app.buttons.matching(NSPredicate(format: "label == %@", "Flight ticket")).firstMatch
        XCTAssertTrue(shampooCheck.waitForExistence(timeout: 5))
        XCTAssertTrue(flightCheck.waitForExistence(timeout: 5))
        XCTAssertEqual(shampooCheck.value as? String, "Incomplete")
        shampooCheck.tap()
        XCTAssertEqual(shampooCheck.value as? String, "Completed")
        let sortedValue = editor.value as? String ?? ""
        if let flightIdx = sortedValue.range(of: "Flight ticket")?.lowerBound,
           let shampooIdx = sortedValue.range(of: "Shampoo")?.lowerBound {
            XCTAssertLessThan(flightIdx, shampooIdx, "Checked Shampoo should auto-sort below unchecked Flight ticket")
        }
        capture("Checked Shampoo auto-sorted below Flight ticket", in: app)

        // 3. Directory file card under README opens 3.md with inline photo + lightbox
        let dirCard = app.buttons["directory-card-3.md"]
        if !dirCard.isHittable { editor.swipeUp() }
        XCTAssertTrue(dirCard.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Files in This Folder"].exists)
        dirCard.tap()
        let inlinePhoto = app.buttons["inline-photo-card"].firstMatch
        XCTAssertTrue(inlinePhoto.waitForExistence(timeout: 5))
        capture("Note with inline rendered photo", in: app)
        try audit(app)
        inlinePhoto.tap()
        XCTAssertTrue(app.navigationBars["Kitchen renovation"].waitForExistence(timeout: 5))
        capture("Full-screen photo lightbox", in: app)
        app.navigationBars["Kitchen renovation"].buttons["Done"].tap()
        app.buttons["nav-back-button"].tap()

        // 4. Top-right [+] creates a new file in current directory and saves under sluggified title once typed
        let newNoteButton = app.buttons["new-note-button"]
        XCTAssertTrue(newNoteButton.waitForExistence(timeout: 5))
        newNoteButton.tap()
        let draftEditor = app.textViews["Note text"]
        XCTAssertTrue(draftEditor.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.exists {
            draftEditor.tap()
        }
        // Minimal keyboard bar has Photo button and NO Indent/Outdent/@
        XCTAssertTrue(app.buttons["keyboard-insert-photo"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Indent"].exists)
        XCTAssertFalse(app.buttons["Outdent"].exists)
        XCTAssertFalse(app.buttons["Mention"].exists)
        draftEditor.typeText("Garden Plan\nBuy compost")
        XCTAssertTrue(app.navigationBars["garden-plan"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Buy compost"))
            .firstMatch.waitForExistence(timeout: 5))
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        capture("New file saved under sluggified title garden-plan", in: app)
        app.buttons["nav-back-button"].tap()

        // 5. Far-right caret on focused bullet creates /item2.md and nested /item2/item-2-a.md
        if !app.links["Linked note"].firstMatch.isHittable { editor.swipeDown() }
        let linkedLink = app.links["Linked note"].firstMatch
        XCTAssertTrue(linkedLink.waitForExistence(timeout: 5))
        // Place cursor at end of Linked note line and add `* item2`
        let lineEnd = linkedLink.coordinate(withNormalizedOffset: CGVector(dx: 1.5, dy: 0.5))
        lineEnd.tap()
        if !app.keyboards.firstMatch.exists {
            editor.tap()
        }
        editor.typeText("\nitem2")
        let caret = app.buttons["list-item-caret"]
        XCTAssertTrue(caret.waitForExistence(timeout: 5))
        capture("Focused list item showing far-right caret", in: app)
        caret.tap()

        let properties = app.buttons["note-properties"]
        XCTAssertTrue(properties.waitForExistence(timeout: 5))
        let childEditor = app.textViews["Note text"]
        XCTAssertTrue(childEditor.waitForExistence(timeout: 5))
        XCTAssertTrue((childEditor.value as? String ?? "").contains("# item2"))
        if !app.keyboards.firstMatch.exists {
            childEditor.tap()
        }
        childEditor.typeText("* item 2 a")
        XCTAssertTrue(caret.waitForExistence(timeout: 5))
        caret.tap()

        let backButton = app.buttons["nav-back-button"]
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        XCTAssertEqual(backButton.label, "item2")
        XCTAssertTrue(app.navigationBars.staticTexts["item-2-a"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars.staticTexts["item2"].waitForExistence(timeout: 5))
        let nestedEditor = app.textViews["Note text"]
        XCTAssertTrue(nestedEditor.waitForExistence(timeout: 5))
        XCTAssertTrue((nestedEditor.value as? String ?? "").contains("# item 2 a"))
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        capture("Nested file item-2-a.md with parent directory back button and first-path subtitle", in: app)
        try audit(app)
    }

    @MainActor
    func testSettingsInviteAndSaveFailureRecovery() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "invite-welcome"
        app.launch()

        XCTAssertTrue(app.navigationBars["Join a Group"].waitForExistence(timeout: 10))
        try audit(app)

        app.terminate()
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "save-failure"
        app.launch()

        openNotesTab(app)
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        editor.typeText("Unsaved draft")
        let retry = app.buttons["Retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        try audit(app)
        retry.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testAssigningAndClearingNoteMemberWithNativePicker() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launchEnvironment["SPITI_UI_REVIEW_ROSTER"] = "1"
        app.launch()

        openNotesTab(app)
        let note = app.links["Linked note"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        note.tap()
        let properties = app.buttons["note-properties"]
        XCTAssertTrue(properties.waitForExistence(timeout: 5))
        properties.tap()
        XCTAssertTrue(app.switches["due-date-toggle"].waitForExistence(timeout: 5))
        let picker = app.descendants(matching: .any)["assigned-to-picker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        let member = app.buttons["Alex (Garden)"].firstMatch
        XCTAssertTrue(member.waitForExistence(timeout: 5))
        member.tap()
        XCTAssertTrue(picker.label.contains("Alex (Garden)") || picker.value as? String == "Alex (Garden)")
        capture("Native note assignment picker and due date", in: app)
        picker.tap()
        let clear = app.buttons["Not set"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        XCTAssertTrue(picker.label.contains("Not set") || picker.value as? String == "Not set")
    }

    @MainActor
    func testSettingsDoneSavesDisplayNameAndCancelDiscardsChanges() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launch()

        let settings = app.buttons["Settings"]
        let bar = app.navigationBars["Settings"]
        let name = app.textFields["Display name"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        if !name.isHittable { app.swipeUp() }
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Save name"].exists)
        name.tap()
        name.typeText("Casey")
        capture("Display name with native Done", in: app)
        bar.buttons["Done"].tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5))

        app.terminate()
        app.launch()
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        if !name.isHittable { app.swipeUp() }
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Casey")
        name.tap()
        name.typeText(" Jones")
        bar.buttons["Cancel"].tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5))
        settings.tap()
        if !name.isHittable { app.swipeUp() }
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Casey")
    }

    @MainActor
    func testCreateInviteUnlinkAndReopenNotes() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let create = app.buttons["Create a Group"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        capture("Unlinked Settings", in: app)
        create.tap()

        let groupName = app.textFields["Group name"]
        XCTAssertTrue(groupName.waitForExistence(timeout: 5))
        groupName.tap()
        groupName.typeText("Family Notes")
        let yourName = app.textFields["Your name"]
        yourName.tap()
        yourName.typeText("Alex")
        capture("Create a group", in: app)
        app.navigationBars["Create a Group"].buttons["Create"].tap()

        // Write a note inside the created group so unlinking verifies offline preservation
        openNotesTab(app)
        let editor = app.textViews["Note text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        editor.typeText("Private after unlink")
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }

        openHomeTab(app)
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let invite = app.buttons["Invite someone"]
        XCTAssertTrue(invite.waitForExistence(timeout: 5))
        capture("Linked Settings", in: app)
        invite.tap()

        let guest = app.textFields["Recipient’s display name"]
        XCTAssertTrue(guest.waitForExistence(timeout: 5))
        guest.tap()
        guest.typeText("Casey")
        app.buttons["Create Invite"].tap()
        XCTAssertTrue(app.images["Invite QR code for Casey"].waitForExistence(timeout: 5))
        capture("Invite QR code", in: app)
        app.navigationBars["Invite someone"].buttons["Settings"].tap()

        let unlink = app.buttons["Unlink This iPhone"]
        XCTAssertTrue(unlink.waitForExistence(timeout: 5))
        unlink.tap()
        let confirmation = app.alerts.buttons["Unlink This iPhone"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        capture("Unlink confirmation", in: app)
        confirmation.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForNonExistence(timeout: 10))
        app.terminate()
        app.launch()
        openNotesTab(app)
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Private after unlink"))
            .firstMatch.waitForExistence(timeout: 10))
        openHomeTab(app)
        settings.tap()
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        app.buttons["Join a Group"].tap()
        XCTAssertTrue(app.textFields["Invite link"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Paste invite link"].exists)
        capture("Join a group", in: app)
    }

    @MainActor
    private func audit(_ app: XCUIApplication) throws {
        let navBarFrame = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame : .zero
        let tabBarFrame = app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame : .zero
        try app.performAccessibilityAudit { issue in
            let isSystemToolbarDone = issue.element?.elementType == .button
                && issue.element?.label == "Done"
                && (issue.auditType == .dynamicType
                    || issue.auditType == .sufficientElementDescription
                    || issue.auditType == .elementDetection)
            let isSystemNavBarSubtitle = issue.auditType == .dynamicType
                && issue.element?.elementType == .staticText
                && !navBarFrame.isEmpty
                && issue.element.map { navBarFrame.intersects($0.frame) } == true
            let tabEdgeFadeZone = tabBarFrame.isEmpty ? .zero : tabBarFrame.insetBy(dx: 0, dy: -44)
            let isBehindFloatingTabBar = issue.auditType == .contrast
                && !tabEdgeFadeZone.isEmpty
                && (issue.element.map { !$0.exists || tabEdgeFadeZone.intersects($0.frame) } ?? true)
            let isSystemSearchField = issue.auditType == .textClipped
                && issue.element?.elementType == .searchField
            let isModalBackdropOCR = issue.element == nil
                && issue.compactDescription == "Potentially inaccessible text"
            return isSystemToolbarDone || isSystemNavBarSubtitle || isBehindFloatingTabBar || isSystemSearchField || isModalBackdropOCR
        }
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

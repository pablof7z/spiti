import UIKit
import XCTest

final class BlockWorkspaceWorkflowTests: XCTestCase {
    #if targetEnvironment(simulator)
    @MainActor
    func testIPhoneSoftwareKeyboardShiftDoesNotReengageInsideAutoPairedParens() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("Exercises the iOS software keyboard")
        #else
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("Exercises the iPhone software keyboard")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "checklist-quick-add"
        app.launch()

        let proseEditor = app.textViews.matching(NSPredicate(format: "value CONTAINS 'Packing list'")).firstMatch
        if !proseEditor.waitForExistence(timeout: 3) {
            let openSidebar = app.buttons["scope-title-button"].firstMatch
            if openSidebar.waitForExistence(timeout: 5) {
                openSidebar.tap()
            }
            let homeRow = app.staticTexts["Household Home"].firstMatch
            XCTAssertTrue(homeRow.waitForExistence(timeout: 5), app.debugDescription)
            homeRow.tap()
        }
        XCTAssertTrue(proseEditor.waitForExistence(timeout: 10), app.debugDescription)
        proseEditor.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "Software keyboard must be visible")

        // Tap space so we are mid-sentence, then type '(' via the software keyboard.
        keyboard.keys["space"].tap()
        keyboard.keys["more"].tap()
        XCTAssertTrue(keyboard.keys["("].waitForExistence(timeout: 3))
        keyboard.keys["("].tap()
        keyboard.keys["more"].tap()

        func tapLetterKey(_ lower: String) {
            let upper = lower.uppercased()
            if keyboard.keys[lower].exists {
                keyboard.keys[lower].tap()
            } else if keyboard.keys[upper].exists {
                keyboard.keys[upper].tap()
            } else {
                XCTFail("Neither \(lower) nor \(upper) key exists on keyboard")
            }
        }

        // Type "hello" using the actual software keyboard layout (so any spurious Shift activation
        // produces uppercase letters like "hELLO" or "HELLO").
        for ch in ["h", "e", "l", "l", "o"] {
            tapLetterKey(ch)
        }

        let valueAfterParens = (proseEditor.value as? String) ?? ""
        XCTAssertTrue(
            valueAfterParens.contains("(hello)"),
            "Expected lowercase '(hello)' inside auto-paired parens, got: \(valueAfterParens)"
        )
        XCTAssertTrue(
            keyboard.keys["a"].exists,
            "Shift should remain OFF after typing lowercase letters inside auto-paired parens"
        )

        // Also verify typing after an autocomplete trigger '@' does not force Shift ON.
        keyboard.keys["space"].tap()
        keyboard.keys["more"].tap()
        XCTAssertTrue(keyboard.keys["@"].waitForExistence(timeout: 3))
        keyboard.keys["@"].tap()
        keyboard.keys["more"].tap()
        for ch in ["a", "l", "e", "x"] {
            tapLetterKey(ch)
        }

        let valueAfterMention = (proseEditor.value as? String) ?? ""
        XCTAssertTrue(
            valueAfterMention.contains("@alex"),
            "Expected lowercase '@alex' during autocomplete typing, got: \(valueAfterMention)"
        )
        #endif
    }

    @MainActor
    func testPadMixedReviewShowsInlineQuestionAndSavedDecision() throws {
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "pad-showcase"
        app.launchEnvironment["SPITI_UI_REVIEW_FAIL_FIRST_SEND"] = "1"
        app.launch()

        let note = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Review the plan")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 20), app.debugDescription)
        note.tap()

        let option = app.buttons["Keep Tuesday"].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 15), app.debugDescription)
        capture("Pad open inline question", in: app)
        option.tap()

        let annotations = app.buttons["Annotations"].firstMatch
        XCTAssertTrue(annotations.waitForExistence(timeout: 5), app.debugDescription)
        annotations.tap()
        let sheet = app.otherElements["pad-annotations-popover"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), app.debugDescription)
        let discussion = sheet.buttons["Please include the handoff details."].firstMatch
        XCTAssertTrue(discussion.waitForExistence(timeout: 5), app.debugDescription)
        discussion.tap()

        let reply = sheet.textViews["Reply…"].firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 5), app.debugDescription)
        reply.tap()
        reply.typeText("I will include the checklist.")
        XCTAssertTrue(sheet.staticTexts["2 pending"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        #if !targetEnvironment(macCatalyst)
        let toolbar = app.navigationBars["Annotations"].firstMatch
        let questionPrompt = sheet.staticTexts["When should we deliver?"].firstMatch
        let selectedAnswer = sheet.staticTexts["Keep Tuesday"].firstMatch
        let assertVisibleReview = {
            XCTAssertTrue(questionPrompt.isHittable, app.debugDescription)
            XCTAssertTrue(selectedAnswer.isHittable, app.debugDescription)
            XCTAssertGreaterThanOrEqual(questionPrompt.frame.minY, toolbar.frame.maxY)
            XCTAssertGreaterThanOrEqual(selectedAnswer.frame.minY, questionPrompt.frame.maxY)
            XCTAssertTrue(reply.isHittable)
        }
        assertVisibleReview()
        #endif
        capture("Pad staged mixed review", in: app)
        let send = sheet.buttons["Send replies"].firstMatch
        XCTAssertTrue(send.isHittable, app.debugDescription)
        send.tap()
        let retry = sheet.buttons["Retry Send replies"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(sheet.staticTexts["2 pending"].firstMatch.exists)
        #if !targetEnvironment(macCatalyst)
        assertVisibleReview()
        XCTAssertTrue(retry.isHittable)
        XCTAssertTrue(sheet.staticTexts["The workspace couldn’t save replies. Try again."].firstMatch.isHittable)
        #endif
        capture("Pad failed send with both drafts retained", in: app)
        retry.tap()
        let decisionLabel = NSPredicate(format: "label CONTAINS %@", "Saved answer: Keep Tuesday")
        XCTAssertTrue(sheet.descendants(matching: .any).matching(decisionLabel).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        sheet.buttons["Done"].firstMatch.tap()
        let decision = app.buttons.matching(decisionLabel).firstMatch
        XCTAssertTrue(decision.waitForExistence(timeout: 10), app.debugDescription)
        capture("Pad collapsed saved decision", in: app)
        decision.tap()
        let disclosedPrompt = app.staticTexts["When should we deliver?"].firstMatch
        XCTAssertTrue(disclosedPrompt.waitForExistence(timeout: 5), app.debugDescription)
        decision.tap()
        XCTAssertTrue(disclosedPrompt.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testPadEditsSuggestionInPlaceAndSavesItsWording() throws {
        let app = try launchPadPhoneReview()
        openPadReviewNote("Review the plan", in: app)
        let choice = app.buttons["Keep Tuesday"].firstMatch
        XCTAssertTrue(scrollToFind(choice, in: app), app.debugDescription)
        choice.tap()

        let annotations = app.buttons["Annotations"].firstMatch
        let send = app.buttons["Send replies"].firstMatch
        let done = app.buttons["note-edit-toggle"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertTrue(annotations.isHittable)
        XCTAssertTrue(choice.isSelected)
        XCTAssertFalse(done.exists)
        let unscrolledOptionBottom = app.buttons["Move to Wednesday"].firstMatch.frame.maxY

        let wording = openPadOptionEditor(choice, in: app)
        let keyboard = app.keyboards.firstMatch
        let prompt = app.staticTexts["When should we deliver?"].firstMatch
        wording.typeText(" morning")
        XCTAssertTrue(keyboard.isHittable)
        XCTAssertEqual(wording.value as? String, "Keep Tuesday morning")
        XCTAssertFalse(send.exists)
        XCTAssertFalse(annotations.exists)
        XCTAssertFalse(app.buttons["Bold"].firstMatch.exists)
        XCTAssertTrue(prompt.isHittable)
        XCTAssertTrue(wording.isHittable)
        XCTAssertGreaterThan(unscrolledOptionBottom, keyboard.frame.minY, "The fixture must exercise keyboard occlusion")
        XCTAssertGreaterThanOrEqual(prompt.frame.minY, app.navigationBars.firstMatch.frame.maxY)
        XCTAssertLessThanOrEqual(prompt.frame.maxY, keyboard.frame.minY)
        XCTAssertLessThanOrEqual(wording.frame.maxY, keyboard.frame.minY)
        let context = app.textViews["Add context…"].firstMatch
        XCTAssertTrue(context.isHittable)
        XCTAssertLessThanOrEqual(context.frame.maxY, keyboard.frame.minY)
        XCTAssertTrue(done.isHittable)
        capture("Pad editing a suggestion in its row", in: app)

        finishPadOptionEdit(wording, in: app)
        XCTAssertTrue(send.isHittable)
        send.tap()
        assertSavedPadAnswer(in: app)
        capture("Pad saved the edited option", in: app)
    }

    @MainActor
    func testPadInlineOptionEditingKeepsOtherNoteAndRetryIndependent() throws {
        let app = try launchPadPhoneReview(failFirstSend: true)
        let back = app.buttons["nav-back-button"].firstMatch
        let annotations = app.buttons["Annotations"].firstMatch
        let send = app.buttons["Send replies"].firstMatch
        let done = app.buttons["note-edit-toggle"].firstMatch

        openPadReviewNote("Review the handoff", in: app)
        let secondNoteChoice = app.buttons["Keep the team room"].firstMatch
        XCTAssertTrue(scrollToFind(secondNoteChoice, in: app), app.debugDescription)
        secondNoteChoice.tap()
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        back.tap()

        openPadReviewNote("Review the plan", in: app)
        let firstNoteChoice = app.buttons["Keep Tuesday"].firstMatch
        XCTAssertTrue(scrollToFind(firstNoteChoice, in: app), app.debugDescription)
        let firstEditor = openPadOptionEditor(firstNoteChoice, in: app)
        XCTAssertTrue(done.isHittable)
        back.tap()

        openPadReviewNote("Review the handoff", in: app)
        XCTAssertTrue(secondNoteChoice.waitForExistence(timeout: 5))
        XCTAssertTrue(secondNoteChoice.isSelected)
        XCTAssertTrue(annotations.isHittable)
        XCTAssertTrue(send.isHittable)
        XCTAssertFalse(done.exists)
        XCTAssertFalse(firstEditor.exists)
        back.tap()

        openPadReviewNote("Review the plan", in: app)
        XCTAssertTrue(scrollToFind(firstNoteChoice, in: app), app.debugDescription)
        let wording = openPadOptionEditor(firstNoteChoice, in: app)
        wording.typeText(" morning")
        finishPadOptionEdit(wording, in: app)
        send.tap()

        let retry = app.buttons["Retry Send replies"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["The workspace couldn’t save replies. Try again."].firstMatch.isHittable)
        XCTAssertTrue(app.buttons["Keep Tuesday morning"].firstMatch.isSelected)
        XCTAssertFalse(wording.exists)
        XCTAssertFalse(done.exists)
        XCTAssertTrue(retry.isHittable)
        capture("Pad retains the edited option after send failure", in: app)
        retry.tap()
        assertSavedPadAnswer(in: app)
    }

    @MainActor
    func testPadOptionFocusHandoffRestoresReplyControls() throws {
        let app = try launchPadPhoneReview()
        openPadReviewNote("Review the plan", in: app)
        let choice = app.buttons["Keep Tuesday"].firstMatch
        XCTAssertTrue(scrollToFind(choice, in: app), app.debugDescription)
        let wording = openPadOptionEditor(choice, in: app)
        wording.typeText(" morning")

        let context = app.textViews["Add context…"].firstMatch
        XCTAssertTrue(context.isHittable)
        context.tap()
        XCTAssertTrue(wording.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.isHittable)
        XCTAssertTrue(app.buttons["Bold"].firstMatch.waitForExistence(timeout: 5))
        context.typeText("Please confirm.")
        XCTAssertEqual(context.value as? String, "Please confirm.")
        XCTAssertTrue(app.buttons["Keep Tuesday morning"].firstMatch.isSelected)
        XCTAssertTrue(app.buttons["Annotations"].firstMatch.isHittable)
        XCTAssertTrue(app.buttons["Send replies"].firstMatch.isHittable)
        capture("Pad editing context after leaving option wording", in: app)
    }

    @MainActor
    func testPadOptionFocusLossOffersMarkedWordingRecovery() throws {
        let app = try launchPadPhoneReview(markedWording: true)
        openPadReviewNote("Review the plan", in: app)
        let choice = app.buttons["Keep Tuesday"].firstMatch
        XCTAssertTrue(scrollToFind(choice, in: app), app.debugDescription)
        let wording = openPadOptionEditor(choice, in: app)
        XCTAssertEqual(wording.value as? String, "Keep Tuesday 午前")

        let context = app.textViews["Add context…"].firstMatch
        XCTAssertTrue(context.isHittable)
        context.tap()
        XCTAssertTrue(wording.waitForNonExistence(timeout: 5))
        let restore = app.buttons["Restore previous text"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        XCTAssertTrue(choice.isSelected)
        capture("Pad offers wording recovery after focus loss", in: app)
        restore.tap()
        XCTAssertTrue(restore.waitForNonExistence(timeout: 5))
        XCTAssertTrue(choice.isSelected)

        _ = openPadOptionEditor(choice, in: app)
        XCTAssertEqual(wording.value as? String, "Keep Tuesday 午前")
        context.tap()
        let accept = app.buttons["Use recovered text"].firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 5))
        accept.tap()
        let recovered = app.buttons["Keep Tuesday 午前"].firstMatch
        XCTAssertTrue(recovered.waitForExistence(timeout: 5))
        XCTAssertTrue(recovered.isSelected)
        XCTAssertFalse(wording.exists)
        let send = app.buttons["Send replies"].firstMatch
        XCTAssertTrue(send.isHittable)
        send.tap()
        XCTAssertTrue(app.buttons["Saved answer: Keep Tuesday 午前"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testPadTallQuestionRevealsActiveOptionAboveKeyboard() throws {
        let app = try launchPadPhoneReview(tallQuestion: true)
        openPadReviewNote("Review the plan", in: app)
        let choice = app.buttons["Move to Wednesday"].firstMatch
        XCTAssertTrue(scrollToFind(choice, in: app), app.debugDescription)
        let wording = openPadOptionEditor(choice, in: app)
        let keyboard = app.keyboards.firstMatch
        let prompt = app.staticTexts["When should we deliver?"].firstMatch
        let viewportTop = app.navigationBars.firstMatch.frame.maxY
        XCTAssertTrue(keyboard.isHittable)
        XCTAssertTrue(prompt.exists)
        XCTAssertGreaterThan(wording.frame.maxY - prompt.frame.minY, keyboard.frame.minY - viewportTop)
        XCTAssertTrue(wording.isHittable)
        XCTAssertGreaterThanOrEqual(wording.frame.minY, viewportTop)
        XCTAssertLessThanOrEqual(wording.frame.maxY, keyboard.frame.minY)
        wording.typeText(" afternoon")
        XCTAssertEqual(wording.value as? String, "Move to Wednesday afternoon")
        XCTAssertTrue(app.buttons["note-edit-toggle"].firstMatch.isHittable)
        capture("Pad editing a low option in a tall question", in: app)
    }

    @MainActor
    private func launchPadPhoneReview(
        failFirstSend: Bool = false, tallQuestion: Bool = false, markedWording: Bool = false
    ) throws -> XCUIApplication {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Requires an iPhone software keyboard")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "pad-showcase"
        app.launchEnvironment["SPITI_UI_REVIEW_PAD_KEYBOARD"] = "1"
        if markedWording {
            app.launchEnvironment["SPITI_UI_REVIEW_PAD_MARKED_WORDING"] = "1"
        }
        if tallQuestion {
            app.launchEnvironment["SPITI_UI_REVIEW_PAD_TALL_QUESTION"] = "1"
        }
        if failFirstSend {
            app.launchEnvironment["SPITI_UI_REVIEW_FAIL_FIRST_SEND"] = "1"
        }
        app.launch()
        return app
    }

    @MainActor
    private func openPadReviewNote(_ title: String, in app: XCUIApplication) {
        let note = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 20), app.debugDescription)
        note.tap()
    }

    @MainActor
    private func openPadOptionEditor(_ choice: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        choice.press(forDuration: 0.8)
        let edit = app.buttons["Edit option"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5), app.debugDescription)
        edit.tap()
        let wording = app.textViews["Option wording"].firstMatch
        XCTAssertTrue(wording.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "Expected the software keyboard")
        return wording
    }

    @MainActor
    private func finishPadOptionEdit(_ wording: XCUIElement, in app: XCUIApplication) {
        app.buttons["note-edit-toggle"].firstMatch.tap()
        XCTAssertTrue(wording.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let editedChoice = app.buttons["Keep Tuesday morning"].firstMatch
        XCTAssertTrue(editedChoice.waitForExistence(timeout: 5))
        XCTAssertTrue(editedChoice.isSelected)
        XCTAssertFalse(app.buttons["Saved answer: Keep Tuesday morning"].firstMatch.exists)
        XCTAssertTrue(app.buttons["Send replies"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    private func assertSavedPadAnswer(in app: XCUIApplication) {
        let saved = app.buttons.matching(NSPredicate(format: "label == %@", "Saved answer: Keep Tuesday morning"))
        XCTAssertTrue(saved.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(saved.count, 1)
    }

    @MainActor
    func testPadCompactDiscussionShowsItsPassage() throws {
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "pad-showcase"
        app.launch()

        let note = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Test 1")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 20), app.debugDescription)
        note.tap()
        app.buttons["note-actions"].firstMatch.tap()
        let annotationsMode = app.buttons["Annotations"].firstMatch
        XCTAssertTrue(annotationsMode.waitForExistence(timeout: 5), app.debugDescription)
        annotationsMode.tap()
        let annotationsList = app.buttons["Annotations List"].firstMatch
        XCTAssertTrue(annotationsList.waitForExistence(timeout: 5), app.debugDescription)
        annotationsList.tap()
        let first = app.staticTexts["“Lorem ipsum dolor sit amet”"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5), app.debugDescription)
        let firstRow = app.cells.containing(.staticText, identifier: "“Lorem ipsum dolor sit amet”").firstMatch
        firstRow.buttons["Reveal passage"].firstMatch.tap()

        let heading = app.staticTexts["Discussion"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThan(heading.frame.minY, app.frame.height * 0.45, "Discussion should leave the passage in view")
        XCTAssertTrue(app.staticTexts["Lorem ipsum dolor sit amet"].firstMatch.exists)
        XCTAssertTrue(app.textViews["Reply…"].firstMatch.exists)
        capture("Pad compact discussion and passage", in: app)
        app.buttons["Dismiss annotation"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Discussion"].firstMatch.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testIPhonePadHighlightTapOpensComment() throws {
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "pad-showcase"
        app.launch()

        let link = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Test 1'")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 15), app.debugDescription)
        link.tap()

        let textView = app.textViews.matching(NSPredicate(format: "value CONTAINS 'Lorem ipsum dolor sit amet'")).firstMatch
        XCTAssertTrue(textView.waitForExistence(timeout: 10), app.debugDescription)
        Thread.sleep(forTimeInterval: 1.0)

        // Tap helper in screen coordinates so textView height changes don't shift targets.
        func tapScreen(x: CGFloat, y: CGFloat) {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)).tap()
        }

        // Case A: Tap highlight #1 ("Lorem ipsum dolor sit amet") at top of paragraph 1.
        let tvFrame = textView.frame
        tapScreen(x: tvFrame.minX + 60, y: tvFrame.minY + 14)
        let comment1 = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Inline comment demo'")).firstMatch
        XCTAssertTrue(comment1.waitForExistence(timeout: 5), "Case A failed.\n\(app.debugDescription)")

        // Dismiss by swiping down on the sheet, then re-tap the SAME highlight.
        let sheetMid = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        sheetMid.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        XCTAssertTrue(comment1.waitForNonExistence(timeout: 5), "Swipe down should dismiss sheet")

        // Case B: Re-tap the SAME highlight after swipe-down dismiss!
        tapScreen(x: tvFrame.minX + 60, y: tvFrame.minY + 14)
        XCTAssertTrue(comment1.waitForExistence(timeout: 5), "Case B FAILED: re-tapping same highlight after swipe-down dismiss!\n\(app.debugDescription)")
        app.buttons["Dismiss annotation"].firstMatch.tap()
        XCTAssertTrue(comment1.waitForNonExistence(timeout: 3))

        // Case C: Tap highlight #2 ("voluptate velit esse cillum dolore", highlight-only).
        tapScreen(x: tvFrame.minX + 100, y: tvFrame.minY + 215)
        let removeHighlight = app.buttons["Remove Highlight"].firstMatch
        XCTAssertTrue(removeHighlight.waitForExistence(timeout: 5), "Case C FAILED: highlight-only tap!\n\(app.debugDescription)")
        app.buttons["Dismiss annotation"].firstMatch.tap()
        XCTAssertTrue(removeHighlight.waitForNonExistence(timeout: 3))

        // Case D: Tap highlight #3 ("Sed ut perspiciatis", paragraph 3).
        tapScreen(x: tvFrame.minX + 60, y: tvFrame.minY + 345)
        let comment3 = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'This is a comment on paragraph three'")).firstMatch
        XCTAssertTrue(comment3.waitForExistence(timeout: 5), "Case D FAILED: paragraph 3 tap!\n\(app.debugDescription)")
        app.buttons["Dismiss annotation"].firstMatch.tap()
        XCTAssertTrue(comment3.waitForNonExistence(timeout: 3))

        // Case E: Scroll down and tap highlight below the fold!
        app.swipeUp()
        Thread.sleep(forTimeInterval: 0.6)
        capture("Case E scrolled before tap", in: app)
        let scrolledFrame = textView.frame
        // Tap near the bottom of the visible textView where "Below the fold highlighted target" is rendered.
        tapScreen(x: scrolledFrame.minX + 80, y: scrolledFrame.maxY - 35)
        Thread.sleep(forTimeInterval: 0.8)
        capture("Case E after tapping scrolled highlight", in: app)
        let comment4 = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Scrolled comment below the fold'")).firstMatch
        XCTAssertTrue(comment4.waitForExistence(timeout: 5), "Case E FAILED: scrolled highlight tap!\n\(app.debugDescription)")
    }

    @MainActor
    func testLiveAndroidInviteAndNoteExchange() throws {
        guard let directory = ProcessInfo.processInfo.environment["SPITI_LIVE_APP_EXCHANGE_DIR"] else {
            throw XCTSkip("Requires the Android exchange runner on the same host")
        }
        continueAfterFailure = false
        let exchange = URL(fileURLWithPath: directory, isDirectory: true)
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "onboarding"
        app.launch()

        let create = app.buttons["onboarding-create-group"]
        XCTAssertTrue(create.waitForExistence(timeout: 20))
        create.tap()
        let group = app.textFields["create-group-name"]
        XCTAssertTrue(group.waitForExistence(timeout: 10))
        group.tap()
        group.typeText("Mobile Exchange Review")
        let owner = app.textFields["create-group-display-name"]
        owner.tap()
        owner.typeText("iPhone Reviewer")
        app.buttons["create-group-submit"].tap()

        let canvas = app.otherElements["note-body-canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 15))
        canvas.tap()
        let marker = "iPhone live exchange marker"
        app.typeText(marker)
        let editedBody = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", marker)).firstMatch
        XCTAssertTrue(editedBody.waitForExistence(timeout: 10), app.debugDescription)
        if app.buttons["Dismiss keyboard"].exists { app.buttons["Dismiss keyboard"].tap() }
        openSettings(app)

        for id in ["settings-groups-row", "settings-group-row", "group-members-row", "members-invite-button"] {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 10), id)
            button.tap()
        }
        let guest = app.textFields["Recipient’s display name"]
        XCTAssertTrue(guest.waitForExistence(timeout: 10))
        guest.tap()
        guest.typeText("Android Reviewer")
        app.buttons["Create Invite"].tap()
        let copy = app.buttons["invite-copy-link"]
        XCTAssertTrue(copy.waitForExistence(timeout: 15))
        if !copy.isHittable { app.swipeUp() }
        copy.tap()
        XCTAssertTrue(app.buttons["Invite Link Copied"].firstMatch.exists || copy.label == "Invite Link Copied")
        try Data().write(to: exchange.appendingPathComponent("iphone-invite-copied"))

        for title in ["Invite Member", "Members", "Mobile Exchange Review", "Workspaces"] {
            let bar = app.navigationBars[title]
            XCTAssertTrue(bar.waitForExistence(timeout: 10), title)
            bar.buttons.element(boundBy: 0).tap()
        }
        let done = app.buttons["settings-done-button"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 10), app.debugDescription)
        done.tap()
        let drawer = app.buttons["scope-title-button"].firstMatch
        if drawer.isHittable && drawer.label == "Open sidebar" { drawer.tap() }
        let received = app.descendants(matching: .any)["sidebar-note-android-live-note.md"].firstMatch
        XCTAssertTrue(received.waitForExistence(timeout: 150), "The Android note did not appear on iPhone")
        received.tap()
        let text = "Android live exchange marker"
        let visibleBody = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        let textView = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch
        if !visibleBody.waitForExistence(timeout: 3) {
            XCTAssertTrue(textView.waitForExistence(timeout: 12), app.debugDescription)
        }
        try Data().write(to: exchange.appendingPathComponent("iphone-received"))
    }
    #endif

    #if targetEnvironment(macCatalyst)
    @MainActor
    func testMacBackPrecedesBreadcrumbs() {
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sidebar-showcase"
        app.launch()

        let projects = app.descendants(matching: .any)["sidebar-note-projects.md"].firstMatch
        XCTAssertTrue(projects.waitForExistence(timeout: 10), app.debugDescription)
        projects.tap()

        let back = app.buttons["mac-history-back"].firstMatch
        let breadcrumb = app.buttons["Projects"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(breadcrumb.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertLessThan(back.frame.maxX, breadcrumb.frame.minX)
        capture("Back before the Mac breadcrumb trail", in: app)
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 5))
    }
    #endif

    @MainActor
    func testChecklistChildNoteOnFirstOpen() throws {
        #if !targetEnvironment(macCatalyst)
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Requires the split workspace.") }
        #endif
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "checklist-quick-add"
        app.launch()

        let packingList = app.descendants(matching: .any)["sidebar-note-packing.md"].firstMatch
        XCTAssertTrue(packingList.waitForExistence(timeout: 10), app.debugDescription)
        packingList.tap()
        let item = app.textFields.matching(NSPredicate(format: "value == %@", "Pack socks")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        item.tap()
        let details = app.buttons["Details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 5), app.debugDescription)
        details.tap()

        let back = app.buttons["nav-back-button"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
        let title = app.descendants(matching: .any)["segmented-note-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Pack socks")
        capture("Checklist child on first open", in: app)
        #if targetEnvironment(macCatalyst)
        let parent = app.buttons["Packing list"].firstMatch
        XCTAssertTrue(parent.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Household Home"].exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts["Pack socks"].exists, app.debugDescription)
        XCTAssertLessThan(back.frame.maxX, parent.frame.minX)
        parent.tap()
        #else
        back.tap()
        #endif
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testFullGFMReadModeAndLosslessStyledEditMode() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "gfm-showcase"
        app.launch()

        // Always-live editor renders title inline and GFM blocks (table, prose/code, checklist) immediately
        let title = app.descendants(matching: .any)["segmented-note-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Weekly Kitchen Plan")
        XCTAssertTrue(app.descendants(matching: .any)["segmented-table"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        capture("GFM Always-Live View", in: app)

        // Toolbar hides + and Done while unfocused; no legacy Edit item in ... menu
        XCTAssertFalse(app.buttons["new-note-button"].exists)
        let editToggle = app.buttons["note-edit-toggle"]
        XCTAssertFalse(editToggle.exists)

        // Tapping a prose block immediately focuses live editing and reveals Done
        let proseEditor = app.textViews.firstMatch
        XCTAssertTrue(proseEditor.waitForExistence(timeout: 5), app.debugDescription)
        proseEditor.tap()
        XCTAssertTrue(editToggle.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(editToggle.label, "Done")
        capture("GFM Focused Live Edit Mode", in: app)

        // Tapping Done dismisses focus while keeping the same live GFM surface
        editToggle.tap()
        XCTAssertTrue(editToggle.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["segmented-table"].firstMatch.exists)
    }

    @MainActor
    func testKeyboardFormattingRemainsReachableWhileEditing() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("Exercises the iOS software keyboard")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "checklist-quick-add"
        app.launch()

        let keyboard = app.keyboards.firstMatch
        let finishEditing = app.buttons["note-edit-toggle"]
        let keyboardDone = app.buttons.matching(NSPredicate(
            format: "label == %@ AND identifier != %@", "Done", "note-edit-toggle"
        ))

        // Focus prose directly in always-live mode (tap trailing whitespace to avoid the Packing list link)
        let proseEditor = app.textViews.firstMatch
        XCTAssertTrue(proseEditor.waitForExistence(timeout: 10), app.debugDescription)
        proseEditor.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let proseHeading = app.buttons["Text Style"]
        XCTAssertTrue(proseHeading.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(proseHeading.isHittable)
        XCTAssertTrue(app.buttons["Bold"].isHittable)
        XCTAssertTrue(finishEditing.waitForExistence(timeout: 5))
        XCTAssertTrue(finishEditing.isHittable)
        XCTAssertEqual(keyboardDone.count, 0)
        capture("Prose keyboard before scroll", in: app)

        func swipeLeftOnToolbar(at row: XCUIElement) {
            let toolbarY = row.frame.midY - app.frame.minY
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: app.frame.width * 0.8, dy: toolbarY))
            let end = origin.withOffset(CGVector(dx: app.frame.width * 0.25, dy: toolbarY))
            start.press(forDuration: 0.05, thenDragTo: end)
        }

        let photo = app.buttons["Insert Photo"]
        if app.frame.width < 390 {
            let initialX = proseHeading.frame.midX
            swipeLeftOnToolbar(at: proseHeading)
            XCTAssertLessThan(proseHeading.frame.midX, initialX)
        }
        XCTAssertTrue(photo.isHittable)
        XCTAssertTrue(keyboard.exists)
        capture("Prose keyboard after scroll", in: app)

        let title = app.descendants(matching: .any)["segmented-note-title"].firstMatch
        title.tap()
        let textStyle = app.buttons["Text Style"]
        XCTAssertTrue(textStyle.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(textStyle.isHittable)
        XCTAssertEqual(keyboardDone.count, 0)
        capture("Title keyboard", in: app)
        if app.frame.width < 390 {
            swipeLeftOnToolbar(at: textStyle)
        }
        XCTAssertTrue(photo.isHittable)
        XCTAssertTrue(keyboard.exists)
        capture("Title keyboard after scroll", in: app)

        finishEditing.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))

        let todo = app.staticTexts["Check the weather"].firstMatch
        XCTAssertTrue(todo.waitForExistence(timeout: 5))
        todo.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertTrue(textStyle.waitForExistence(timeout: 5))
        XCTAssertTrue(textStyle.isHittable)
        XCTAssertTrue(app.buttons["Turn off checklist"].isHittable)
        XCTAssertEqual(keyboardDone.count, 0)
        capture("Editing mode checklist keyboard", in: app)
        #endif
    }

    @MainActor
    func testWYSIWYGMarkdownEditingPersistsHeadingsBoldAndLinkLabels() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("Exercises the iPhone keyboard formatting toolbar.")
        #else
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("Exercises the iPhone keyboard formatting toolbar.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "wysiwyg-markdown"
        app.launch()

        let editor = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Check the")).firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10), app.debugDescription)
        capture("Markdown before editing", in: app)

        let before = try XCTUnwrap(editor.value as? String)
        XCTAssertTrue(before.contains("Moving day"))
        XCTAssertTrue(before.contains("Check the keys."))
        XCTAssertTrue(before.contains("Pantelis"))
        XCTAssertFalse(before.contains("## Moving day"))
        XCTAssertFalse(before.contains("**keys**"))
        XCTAssertFalse(before.contains("contacts/pantelis.md"))

        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.92)).tap()
        app.typeText(" confirmed\n\n")
        XCTAssertTrue((editor.value as? String ?? "").contains("Pantelis confirmed"), app.debugDescription)

        let headingStyle = app.buttons["Text Style"].firstMatch
        XCTAssertTrue(headingStyle.waitForExistence(timeout: 5), app.debugDescription)
        headingStyle.tap()
        let heading = app.buttons["Heading 3"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
        heading.tap()

        let bold = app.buttons["Bold"].firstMatch
        XCTAssertTrue(bold.waitForExistence(timeout: 5), app.debugDescription)
        bold.tap()
        app.typeText("Packing")
        let after = try XCTUnwrap(editor.value as? String)
        XCTAssertTrue(after.hasSuffix("Packing"), after)
        XCTAssertFalse(after.contains("###"))
        XCTAssertFalse(after.contains("**"))
        capture("Markdown headings, bold and link labels while editing", in: app)

        let done = app.buttons["note-edit-toggle"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()

        let reopenedEditor = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Packing")).firstMatch
        XCTAssertTrue(reopenedEditor.waitForExistence(timeout: 10), app.debugDescription)
        capture("Markdown after reopening", in: app)

        let actions = app.buttons["note-actions"].firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 5), app.debugDescription)
        openPageSettings(app, from: actions)
        let changes = app.buttons["note-changes"].firstMatch
        XCTAssertTrue(changes.waitForExistence(timeout: 5), app.debugDescription)
        changes.tap()
        let latest = app.buttons["change-row-0"].firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 5), app.debugDescription)
        latest.tap()
        let fullNote = app.segmentedControls["change-view-mode-picker"].buttons["Full Note"].firstMatch
        XCTAssertTrue(fullNote.waitForExistence(timeout: 5), app.debugDescription)
        fullNote.tap()

        let savedSource = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "### **Packing**")).firstMatch
        XCTAssertTrue(savedSource.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(savedSource.label.contains("## Moving day"))
        XCTAssertTrue(savedSource.label.contains("Check the **keys**."))
        XCTAssertTrue(savedSource.label.contains("[Pantelis](contacts/pantelis.md) confirmed"))
        capture("Saved Markdown in Changes", in: app)
        #endif
    }

    @MainActor
    func testFormattedMarkdownEditSurfaceAtCurrentTextSize() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("Exercises the iOS note editor.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "wysiwyg-markdown"
        app.launch()

        let editor = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Check the")).firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10), app.debugDescription)
        let visible = try XCTUnwrap(editor.value as? String)
        XCTAssertTrue(visible.contains("Moving day"))
        XCTAssertTrue(visible.contains("Check the keys."))
        XCTAssertTrue(visible.contains("Pantelis"))
        XCTAssertFalse(visible.contains("##"))
        XCTAssertFalse(visible.contains("**"))
        XCTAssertFalse(visible.contains("contacts/pantelis.md"))
        capture("Formatted Markdown at the selected text size", in: app)
        #endif
    }

    @MainActor
    func testCreatePageFromKeyboardOpensForEditing() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Uses the iPhone keyboard toolbar") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "checklist-quick-add"
        app.launch()

        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10), app.debugDescription)
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText("\n\nPassport renewal")
        let create = app.buttons["Create Page from Selection"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tap()

        let title = app.descendants(matching: .any)["segmented-note-title"].firstMatch
        let done = app.buttons["note-edit-toggle"]
        let back = app.buttons["nav-back-button"]
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Passport renewal")
        XCTAssertTrue(title.isEnabled)
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertTrue(done.isHittable)
        capture("New linked note open in edit mode", in: app)
        app.otherElements["note-body-canvas"].firstMatch.tap()
        let childEditor = app.textViews.firstMatch
        XCTAssertTrue(childEditor.waitForExistence(timeout: 5))
        childEditor.typeText("Gather the documents")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        back.tap()
        let parentProse = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Passport renewal")).firstMatch
        XCTAssertTrue(parentProse.waitForExistence(timeout: 5), app.debugDescription)
        parentProse.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.82)).tap()
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(done.exists)
        let reopenedBody = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Gather the documents")).firstMatch
        XCTAssertTrue(reopenedBody.waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testTodoDateAssigneePickersAndRowSwipe() {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "checklist-quick-add"
        app.launchEnvironment["SPITI_UI_REVIEW_ROSTER"] = "1"
        app.launch()

        let todo = app.staticTexts["Check the weather"].firstMatch
        XCTAssertTrue(todo.waitForExistence(timeout: 10))
        if isPhone {
            swipeRow(in: app, at: todo, toLeft: false)
            XCTAssertTrue(app.buttons["Open"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
            capture("To-do with Open swipe action", in: app)
        }

        todo.tap()
        let dueButton = app.buttons["Due Date"].firstMatch
        XCTAssertTrue(dueButton.waitForExistence(timeout: 5))
        dueButton.tap()
        let dueBar = app.navigationBars["Due Date"]
        XCTAssertTrue(dueBar.waitForExistence(timeout: 5), app.debugDescription)
        capture(isPhone ? "To-do due date sheet" : "To-do due date popover", in: app)
        dueBar.buttons["Done"].tap()
        XCTAssertTrue(dueBar.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Today"].waitForExistence(timeout: 5))

        let assignee = app.buttons["Assignee"].firstMatch
        if !assignee.isHittable { todo.tap() }
        XCTAssertTrue(assignee.waitForExistence(timeout: 5))
        assignee.tap()
        let assigneeBar = app.navigationBars["Assignee"]
        XCTAssertTrue(assigneeBar.waitForExistence(timeout: 5))
        let member = app.buttons["Alex (Garden)"].firstMatch
        XCTAssertTrue(member.isHittable)
        capture("To-do assignee sheet", in: app)
        member.tap()
        XCTAssertTrue(assigneeBar.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Alex (Garden)"].waitForExistence(timeout: 5))

        guard isPhone else { return }
        swipeRow(in: app, at: todo)
        let remove = app.buttons["Remove"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5), app.debugDescription)
        capture("To-do with Remove swipe action", in: app)
        remove.tap()
        let confirmation = app.sheets["Remove to-do?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Remove"].tap()
        XCTAssertTrue(todo.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testLinkListShowsAppAndNoteDestinations() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "link-list-showcase"
        app.launch()

        let rows = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", "link-list-row-"))
        let note = rows.matching(NSPredicate(format: "label BEGINSWITH %@", "Spiti+")).firstMatch
        let walkthrough = rows.matching(NSPredicate(format: "label BEGINSWITH %@", "TTS29 walkthrough")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(walkthrough.waitForExistence(timeout: 5), app.debugDescription)
        capture("Note, web, and TTS29 indicators", in: app)

        note.tap()
        let editor = app.textViews.matching(
            NSPredicate(format: "value CONTAINS %@", "Shared household notes app.")
        ).firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testLinkedBulletSwipeUnlinksSharedNoteAndDeletesSoleReference() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Exercises compact row swipes") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "link-list-showcase"
        app.launch()

        let rows = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", "link-list-row-"))
        let shared = rows.matching(NSPredicate(format: "label BEGINSWITH %@", "Spiti+")).firstMatch
        let sole = rows.matching(NSPredicate(format: "label BEGINSWITH %@", "Pod0")).firstMatch
        func reveal(_ row: XCUIElement) {
            for _ in 0..<5 where !row.isHittable || row.frame.midY >= app.frame.maxY - 55 {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.43))
                start.press(forDuration: 0.04, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
            }
            XCTAssertTrue(row.isHittable, app.debugDescription)
            XCTAssertLessThan(row.frame.midY, app.frame.maxY - 55, app.debugDescription)
        }

        XCTAssertTrue(shared.waitForExistence(timeout: 10), app.debugDescription)
        reveal(shared)
        swipeRow(in: app, at: shared)
        let unlink = app.buttons["Unlink"].firstMatch
        XCTAssertTrue(unlink.waitForExistence(timeout: 5), app.debugDescription)
        capture("Shared linked note with Unlink", in: app)
        unlink.tap()
        XCTAssertTrue(shared.waitForNonExistence(timeout: 5))

        XCTAssertTrue(sole.waitForExistence(timeout: 5))
        reveal(sole)
        swipeRow(in: app, at: sole)
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5), app.debugDescription)
        capture("Sole linked note with Delete", in: app)
        delete.tap()
        let confirmation = app.alerts["Delete note?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5), app.debugDescription)
        capture("Delete note confirmation", in: app)
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(sole.waitForExistence(timeout: 5))

        swipeRow(in: app, at: sole)
        XCTAssertTrue(delete.waitForExistence(timeout: 5), app.debugDescription)
        delete.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Delete"].tap()
        XCTAssertTrue(sole.waitForNonExistence(timeout: 5), app.debugDescription)
        capture("Remaining linked rows", in: app)
    }

    private func swipeRow(in app: XCUIApplication, at row: XCUIElement, toLeft: Bool = true) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let y = row.frame.midY - app.frame.minY
        let left = origin.withOffset(CGVector(dx: app.frame.width * 0.30, dy: y))
        let right = origin.withOffset(CGVector(dx: app.frame.width * 0.74, dy: y))
        let (start, end) = toLeft ? (right, left) : (left, right)
        start.press(forDuration: 0.04, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }

    @MainActor
    func testAlwaysLiveChecklistEditing() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "checklist-quick-add"
        app.launch()

        let title = app.descendants(matching: .any)["segmented-note-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Household Home")

        // 1. Opens always-live: inline title is editable, toolbar hides + and Done until focused
        XCTAssertFalse(app.buttons["new-note-button"].exists)
        let editToggle = app.buttons["note-edit-toggle"]
        XCTAssertFalse(editToggle.exists)
        XCTAssertTrue(title.isEnabled)

        // 2. Tapping prose focuses live editing (Done in toolbar) and Done dismisses focus
        let proseEditor = app.textViews.firstMatch
        XCTAssertTrue(proseEditor.waitForExistence(timeout: 5), app.debugDescription)
        proseEditor.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(editToggle.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(editToggle.label, "Done")
        editToggle.tap()
        XCTAssertTrue(editToggle.waitForNonExistence(timeout: 5))

        // 3. Inline checklist editing, Return-add, and Return-on-empty dismiss work directly
        let existingTodo = app.staticTexts["Check the weather"].firstMatch
        XCTAssertTrue(existingTodo.waitForExistence(timeout: 5), app.debugDescription)
        existingTodo.tap()
        let focusedChecklistEditor = app.textViews["checklist-title-editor"].firstMatch
        XCTAssertTrue(focusedChecklistEditor.waitForExistence(timeout: 5), app.debugDescription)
        focusedChecklistEditor.typeText("\n")
        XCTAssertTrue(focusedChecklistEditor.waitForExistence(timeout: 5), app.debugDescription)
        focusedChecklistEditor.typeText("Buy umbrellas\n")
        XCTAssertTrue(app.staticTexts["Buy umbrellas"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(focusedChecklistEditor.waitForExistence(timeout: 5), app.debugDescription)
        focusedChecklistEditor.typeText("\n")
        XCTAssertTrue(focusedChecklistEditor.waitForNonExistence(timeout: 3))
        if editToggle.exists && editToggle.isHittable {
            editToggle.tap()
        }
        capture("Always-live note after editing checklist", in: app)
    }

    @MainActor
    func testChecklistInlineLinksRenderWrapAndNavigate() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "checklist-inline-links"
        app.launch()

        let title = app.descendants(matching: .any)["segmented-note-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Action Items (Priority Order)")

        // Rendered inline-link checklist row hides raw Markdown URL syntax and wraps cleanly
        let renderedRow = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@ AND NOT (label CONTAINS %@)", "Decouple Store from Nip29View & Split Domain Repos", "projects/mosaico/audit/")
        ).firstMatch
        XCTAssertTrue(renderedRow.waitForExistence(timeout: 5), app.debugDescription)
        capture("Checklist inline links rendered", in: app)

        // Tapping the inline link opens the linked note
        let inlineLink = app.links["Decouple Store from Nip29View & Split Domain Repos"].firstMatch
        if inlineLink.waitForExistence(timeout: 3) {
            inlineLink.tap()
        } else {
            renderedRow.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.35)).tap()
        }
        let targetTitle = app.descendants(matching: .any)["segmented-note-title"].firstMatch
        let predicate = NSPredicate(format: "value == %@", "Decouple Store from Nip29View & Split Domain Repos")
        expectation(for: predicate, evaluatedWith: targetTitle)
        waitForExpectations(timeout: 8)
        capture("Navigated from checklist inline link", in: app)
    }

    @MainActor
    func testChecklistQuickAddInNote() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "checklist-quick-add"
        app.launch()

        let addItem = app.buttons["add-checklist-item"]
        let packingList = app.links["Packing list"].firstMatch
        XCTAssertTrue(packingList.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(addItem.exists)
        packingList.tap()
        let editor = app.textViews["Note text"]
        let editToggle = app.buttons["note-edit-toggle"]
        if editToggle.waitForExistence(timeout: 2) {
            XCTAssertFalse(addItem.exists)
            editToggle.tap()
        }
        XCTAssertTrue(addItem.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(addItem.label, "Add checklist item")
        let tabBar = app.tabBars.firstMatch
        if !addItem.isHittable || (tabBar.exists && addItem.frame.maxY > tabBar.frame.minY) {
            editor.swipeUp()
        }
        XCTAssertTrue(addItem.isHittable)
        capture("Checklist with add button", in: app)

        addItem.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText("Pack a raincoat")
        XCTAssertTrue((editor.value as? String)?.contains("\n- [ ] Pack a raincoat") == true, app.debugDescription)
        XCTAssertTrue(addItem.exists)
        capture("New checklist item being edited inline", in: app)

        app.buttons["Dismiss keyboard"].tap()
        let back = app.buttons["nav-back-button"]
        if back.exists {
            back.tap()
        } else {
            app.descendants(matching: .any)["sidebar-home"].firstMatch.tap()
        }
        XCTAssertTrue(packingList.waitForExistence(timeout: 5))
        packingList.tap()
        if editToggle.waitForExistence(timeout: 2) {
            editToggle.tap()
        }
        XCTAssertTrue(addItem.waitForExistence(timeout: 5))
        XCTAssertTrue((editor.value as? String)?.contains("\n- [ ] Pack a raincoat") == true)
    }

    @MainActor
    private func openNotesTab(_ app: XCUIApplication) {
        openHomeTab(app)
    }

    @MainActor
    private func openGeneralPageSettings(in app: XCUIApplication) {
        let menu = app.buttons["note-actions"]
        if !app.buttons["note-settings-action"].firstMatch.exists {
            XCTAssertTrue(menu.waitForExistence(timeout: 5))
            menu.tap()
        }
        let settings = app.buttons["note-settings-action"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5), app.debugDescription)
        settings.tap()
        let general = app.buttons["path-settings-general-row"].firstMatch
        XCTAssertTrue(general.waitForExistence(timeout: 5), app.debugDescription)
        general.tap()
    }

    @MainActor
    private func setPinned(_ pinned: Bool, in app: XCUIApplication) {
        runPaletteCommand(pinned ? "Pin Note" : "Unpin Note", in: app)
    }

    private func openHomeTab(_ app: XCUIApplication) {
        let notesTab = app.tabBars.buttons["Notes"].firstMatch.exists
            ? app.tabBars.buttons["Notes"].firstMatch
            : app.tabBars.buttons["Home"].firstMatch
        XCTAssertTrue(notesTab.waitForExistence(timeout: 10), app.debugDescription)
        if !notesTab.isSelected {
            notesTab.tap()
        }
    }

    @MainActor
    private func openSettings(_ app: XCUIApplication) {
        let direct = app.buttons["sidebar-settings-button"].firstMatch
        if direct.exists {
            direct.tap()
            return
        }
        let scopeTitle = app.buttons["scope-title-button"].firstMatch
        if scopeTitle.waitForExistence(timeout: 10) {
            scopeTitle.tap()
            let treeSettings = app.buttons["tree-sheet-settings-button"].firstMatch
            XCTAssertTrue(treeSettings.waitForExistence(timeout: 5), app.debugDescription)
            treeSettings.tap()
            return
        }
        let fallback = app.buttons["Settings"].firstMatch
        XCTAssertTrue(fallback.waitForExistence(timeout: 5), app.debugDescription)
        fallback.tap()
    }

    @MainActor
    private func openCalendarTab(_ app: XCUIApplication) {
        let calendarTab = app.tabBars.buttons["Calendar"]
        XCTAssertTrue(calendarTab.waitForExistence(timeout: 10), app.debugDescription)
        if !calendarTab.isSelected {
            calendarTab.tap()
        }
    }

    @MainActor
    private func openTodosTab(_ app: XCUIApplication) {
        let todosTab = app.tabBars.buttons["Todos"]
        XCTAssertTrue(todosTab.waitForExistence(timeout: 10), app.debugDescription)
        if !todosTab.isSelected {
            todosTab.tap()
        }
    }

    @MainActor
    private func openContactsTab(_ app: XCUIApplication) {
        let contactsTab = app.tabBars.buttons["Contacts"]
        if !contactsTab.waitForExistence(timeout: 2) {
            if app.buttons["Cancel"].firstMatch.exists {
                app.buttons["Cancel"].firstMatch.tap()
            } else if app.tabBars.buttons["Notes"].exists {
                app.tabBars.buttons["Notes"].tap()
            } else if app.tabBars.buttons["Home"].exists {
                app.tabBars.buttons["Home"].tap()
            }
        }
        XCTAssertTrue(contactsTab.waitForExistence(timeout: 10), app.debugDescription)
        if !contactsTab.isSelected {
            contactsTab.tap()
        }
    }

    @MainActor
    private func openSearchTab(_ app: XCUIApplication) {
        let searchTab = app.tabBars.buttons["Search"]
        XCTAssertTrue(searchTab.waitForExistence(timeout: 10), app.debugDescription)
        if !searchTab.isSelected {
            searchTab.tap()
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
    private func openSearchScreen(in app: XCUIApplication) {
        if UIDevice.current.userInterfaceIdiom == .pad {
            app.typeKey("f", modifierFlags: [.command, .shift])
        } else {
            runPaletteCommand("Search", in: app)
        }
    }

    @MainActor
    private func runPaletteCommand(_ title: String, in app: XCUIApplication) {
        #if targetEnvironment(macCatalyst)
        app.typeKey("p", modifierFlags: [.command])
        #else
        if UIDevice.current.userInterfaceIdiom == .pad {
            app.typeKey("p", modifierFlags: [.command])
        } else {
            let drawerButton = app.buttons["scope-title-button"]
            XCTAssertTrue(drawerButton.waitForExistence(timeout: 10), app.debugDescription)
            drawerButton.tap()
            let launcher = app.buttons["sidebar-drawer-launcher-button"].firstMatch
            XCTAssertTrue(launcher.waitForExistence(timeout: 5), app.debugDescription)
            launcher.tap()
        }
        #endif
        let input = app.textFields["launcher-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5), app.debugDescription)
        input.typeText(title)
        let commandRows = app.descendants(matching: .any).matching(identifier: "launcher-row-cmd:action")
        let titleMatches = NSPredicate(format: "label ==[c] %@ OR label BEGINSWITH[c] %@", title, title + ",")
        let directlyLabeledRow = commandRows.matching(titleMatches).firstMatch
        let labeledButton = commandRows.buttons.matching(titleMatches).firstMatch
        let command = directlyLabeledRow.exists ? directlyLabeledRow : labeledButton
        XCTAssertTrue(command.waitForExistence(timeout: 5), app.debugDescription)
        command.tap()
    }

    @MainActor
    func testSearchPathDepthIsDisclosedAfterSelectingPath() {
        continueAfterFailure = false
        let app = launchFilterReview(scenario: "sidebar-showcase")
        openSearchScreen(in: app)
        let closeKeyboard = app.buttons["close"].firstMatch
        if closeKeyboard.waitForExistence(timeout: 2) {
            let keyboardIntroduction = app.buttons["Continue"]
            if keyboardIntroduction.isHittable { keyboardIntroduction.tap() }
            closeKeyboard.tap()
        }

        let filters = app.buttons["add-filter-menu-button"]
        XCTAssertTrue(filters.waitForExistence(timeout: 5), app.debugDescription)
        filters.tap()
        let category = app.descendants(matching: .any)["filter-category-path"].firstMatch
        revealFilterRow(category, in: app)
        category.tap()

        let options = app.buttons["criterion-path-options"]
        XCTAssertFalse(options.exists)
        capture("Path filter before selecting a folder", in: app)
        let tree = app.otherElements["criterion-path-tree"]
        let projects = tree.cells["sidebar-note-projects.md"].firstMatch
        XCTAssertTrue(projects.waitForExistence(timeout: 5), app.debugDescription)
        projects.tap()
        XCTAssertTrue(options.waitForExistence(timeout: 5), app.debugDescription)
        options.tap()
        let immediateChildren = app.buttons["Immediate Children"].firstMatch
        XCTAssertTrue(immediateChildren.waitForExistence(timeout: 5), app.debugDescription)
        capture("Path options for a selected folder", in: app)
        immediateChildren.tap()
        let preview = app.staticTexts["criterion-english-preview"]
        XCTAssertTrue(preview.label.contains("Immediate Children"))
        capture("Immediate children applied", in: app)

        options.tap()
        app.buttons["All Levels"].firstMatch.tap()
        XCTAssertFalse(preview.label.contains("Immediate Children"))
        app.buttons["criterion-path-clear"].tap()
        XCTAssertFalse(options.exists)
    }

    @MainActor
    func testSearchFiltersStayOpenForMultipleSelections() {
        continueAfterFailure = false
        let app = launchFilterReview()
        openSearchScreen(in: app)
        let closeKeyboard = app.buttons["close"].firstMatch
        if closeKeyboard.waitForExistence(timeout: 2) {
            let keyboardIntroduction = app.buttons["Continue"]
            if keyboardIntroduction.isHittable { keyboardIntroduction.tap() }
            closeKeyboard.tap()
        }

        let filters = app.buttons["add-filter-menu-button"]
        XCTAssertTrue(filters.waitForExistence(timeout: 5), app.debugDescription)
        filters.tap()
        let tagsCategory = app.descendants(matching: .any)["filter-category-tags"].firstMatch
        XCTAssertTrue(tagsCategory.waitForExistence(timeout: 5), app.debugDescription)
        tagsCategory.tap()

        let errands = app.descendants(matching: .any)["criterion-tag-errands"].firstMatch
        let home = app.descendants(matching: .any)["criterion-tag-home"].firstMatch
        revealFilterRow(errands, in: app)
        capture("Tag filters before selection", in: app)
        tapFilterOption(errands)
        XCTAssertTrue(app.navigationBars["Tags"].waitForExistence(timeout: 3), app.debugDescription)
        revealFilterRow(home, in: app)
        tapFilterOption(home)

        let preview = app.staticTexts["criterion-english-preview"]
        revealFilterRow(preview, in: app, scrollingUp: true)
        XCTAssertTrue(preview.label.contains("#errands"))
        XCTAssertTrue(preview.label.contains("#home"))
        XCTAssertEqual(app.switches["criterion-tag-home"].value as? String, "1")
        capture("Two tag filters selected in one visit", in: app)

        app.navigationBars["Tags"].buttons.firstMatch.tap()
        let typeCategory = app.descendants(matching: .any)["filter-category-type"].firstMatch
        revealFilterRow(typeCategory, in: app)
        typeCategory.tap()
        let notes = app.switches["criterion-option-note"]
        let todos = app.switches["criterion-option-todo"]
        revealFilterRow(notes, in: app)
        tapFilterOption(notes)
        revealFilterRow(todos, in: app)
        tapFilterOption(todos)
        XCTAssertEqual(notes.value as? String, "1")
        XCTAssertEqual(todos.value as? String, "1")
        capture("Two type filters selected with native switches", in: app)
        app.navigationBars["Type"].buttons.firstMatch.tap()
        app.buttons["filter-builder-done"].tap()
        XCTAssertTrue(app.buttons["search-result-3.md"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testSavedDateWindowAcceptsAndReopensCustomDayCounts() {
        continueAfterFailure = false
        let app = launchFilterReview()
        openSearchScreen(in: app)
        let closeKeyboard = app.buttons["close"].firstMatch
        if closeKeyboard.waitForExistence(timeout: 2) {
            let keyboardIntroduction = app.buttons["Continue"]
            if keyboardIntroduction.isHittable { keyboardIntroduction.tap() }
            closeKeyboard.tap()
        }

        let filters = app.buttons["add-filter-menu-button"]
        XCTAssertTrue(filters.waitForExistence(timeout: 5), app.debugDescription)
        filters.tap()
        let due = app.descendants(matching: .any)["filter-category-due"].firstMatch
        revealFilterRow(due, in: app)
        due.tap()
        let past = app.buttons["criterion-date-window-past"]
        let next = app.buttons["criterion-date-window-next"]
        let days = app.textFields["criterion-date-window-days"]
        let preview = app.staticTexts["criterion-english-preview"]

        func enterDays(_ value: String) {
            revealFilterRow(days, in: app)
            days.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
            let current = days.value as? String ?? ""
            days.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count) + value)
            XCTAssertEqual(days.value as? String, value, app.debugDescription)
            capture("Entering \(value) days on the number pad", in: app)
            let done = app.buttons["criterion-date-window-keyboard-done"].firstMatch
            XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            done.tap()
        }

        revealFilterRow(past, in: app)
        past.tap()
        enterDays("12")
        revealFilterRow(preview, in: app, scrollingUp: true)
        XCTAssertEqual(preview.label, "Due in the past 12 days")
        capture("Past 12 days in the date editor", in: app)

        revealFilterRow(next, in: app)
        next.tap()
        enterDays("23")
        revealFilterRow(preview, in: app, scrollingUp: true)
        XCTAssertEqual(preview.label, "Due in the next 23 days")
        app.navigationBars["Due Date"].buttons.firstMatch.tap()
        app.buttons["filter-builder-done"].tap()

        let saveView = app.buttons["search-save-view-button"]
        XCTAssertTrue(saveView.waitForExistence(timeout: 5), app.debugDescription)
        saveView.tap()
        let confirm = app.buttons["save-view-confirm-button"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        confirm.tap()

        let savedFilters = app.buttons["view-filter-button"]
        XCTAssertTrue(savedFilters.waitForExistence(timeout: 5), app.debugDescription)
        savedFilters.tap()
        let active = app.buttons["Due in the next 23 days"].firstMatch
        XCTAssertTrue(active.waitForExistence(timeout: 5), app.debugDescription)
        active.tap()
        revealFilterRow(days, in: app)
        XCTAssertEqual(days.value as? String, "23")
        capture("Saved Next 23 days filter reopened", in: app)
    }

    @MainActor
    func testViewFilterStaysOpenAfterRemovingLastOption() {
        continueAfterFailure = false
        let app = launchFilterReview()
        if UIDevice.current.userInterfaceIdiom == .phone {
            let sidebar = app.buttons["scope-title-button"]
            XCTAssertTrue(sidebar.waitForExistence(timeout: 10), app.debugDescription)
            sidebar.tap()
        }
        let contactsView = app.cells["sidebar-view-default-contacts"]
        XCTAssertTrue(contactsView.waitForExistence(timeout: 5), app.debugDescription)
        contactsView.tap()
        let filters = app.buttons["view-filter-button"]
        XCTAssertTrue(filters.waitForExistence(timeout: 5), app.debugDescription)
        filters.tap()
        let existingType = app.buttons["Contacts"]
        XCTAssertTrue(existingType.waitForExistence(timeout: 5), app.debugDescription)
        existingType.tap()

        let contacts = app.switches["criterion-option-contact"]
        revealFilterRow(contacts, in: app)
        XCTAssertEqual(contacts.value as? String, "1")
        tapFilterOption(contacts)
        XCTAssertTrue(app.navigationBars["Type"].exists, app.debugDescription)
        XCTAssertEqual(contacts.value as? String, "0")
        tapFilterOption(contacts)
        XCTAssertEqual(contacts.value as? String, "1")
        app.navigationBars["Type"].buttons.firstMatch.tap()
        app.buttons["filter-builder-done"].tap()
        XCTAssertTrue(app.buttons["contact-row-contacts/maria-garcia.md"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func launchFilterReview(scenario: String = "sample-workspace") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = scenario
        app.launch()
        return app
    }

    @MainActor
    private func tapFilterOption(_ option: XCUIElement) {
        if option.elementType == .switch {
            option.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: -24, dy: 0))
                .tap()
        } else {
            option.tap()
        }
    }

    @MainActor
    private func revealFilterRow(
        _ row: XCUIElement,
        in app: XCUIApplication,
        scrollingUp: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let criteria = app.collectionViews["filter-criteria-list"]
        let list = criteria.exists ? criteria : app.collectionViews["filter-builder-list"]
        for _ in 0..<5 where !row.isHittable {
            if scrollingUp { list.swipeDown() } else { list.swipeUp() }
        }
        XCTAssertTrue(row.isHittable, app.debugDescription, file: file, line: line)
    }

    @MainActor
    func testSearchOpensNoteFromMisspelledBodyWord() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        openSearchTab(app)
        XCTAssertTrue(app.staticTexts["Recent"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["search-quick-calendar"].exists)
        XCTAssertFalse(app.buttons["search-quick-todos"].exists)
        capture("Search with recent notes", in: app)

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
        XCTAssertTrue((editor.value as? String)?.contains("Opens directly from Home") == true)
        capture("Opened note from the search result", in: app)
        // Back returns to the Search tab with results preserved
        let back = app.buttons["nav-back-button"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(app.buttons["search-result-3.md"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testContactRendersFromContactsAndSearchAndSwipesBack() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "unified-home-showcase"
        app.launch()

        let usesCompactNavigation = app.frame.width < 600
        let drawer = app.buttons["scope-title-button"]
        if usesCompactNavigation {
            XCTAssertTrue(drawer.waitForExistence(timeout: 10))
            drawer.tap()
        }
        let contacts = app.cells["sidebar-view-default-contacts"]
        XCTAssertTrue(contacts.waitForExistence(timeout: 5))
        contacts.tap()

        let contactPath = "contacts/maria-garcia.md"
        let row = app.buttons["contact-row-\(contactPath)"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()

        let call = app.buttons["property-call-phone"]
        let message = app.buttons["property-message-phone"]
        XCTAssertTrue(call.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(message.exists)
        capture("Contact opened from Contacts", in: app)

        if !usesCompactNavigation {
            app.buttons["nav-back-button"].tap()
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            return
        }

        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.003, dy: 0.62))
        let inside = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.62))
        edge.press(forDuration: 0.05, thenDragTo: inside, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        capture("Contacts after edge swipe", in: app)
        XCTAssertTrue(row.isHittable)
        XCTAssertFalse(contacts.isHittable)

        row.tap()
        XCTAssertTrue(call.waitForExistence(timeout: 5))
        app.buttons["nav-back-button"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))

        openSearchScreen(in: app)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Maria Garcia")
        let result = app.buttons["search-result-\(contactPath)"]
        XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
        result.tap()
        XCTAssertTrue(call.waitForExistence(timeout: 5))
        XCTAssertTrue(message.exists)
        capture("Contact opened from Search", in: app)

        edge.press(forDuration: 0.05, thenDragTo: inside, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testContactPropertiesOmitImplementationCopy() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "unified-home-showcase"
        app.launch()

        openSidebarView("contacts", in: app)
        let contact = app.buttons["contact-row-contacts/maria-garcia.md"]
        XCTAssertTrue(contact.waitForExistence(timeout: 5), app.debugDescription)
        contact.tap()
        XCTAssertTrue(app.buttons["property-call-phone"].waitForExistence(timeout: 5))
        capture("Contact properties", in: app)
        XCTAssertFalse(app.staticTexts["Other frontmatter properties are preserved in the file."].exists)
    }

    @MainActor
    func testEmptyContactsAndCalendarShowActionsWithoutImplementationCopy() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "checklist-quick-add"
        app.launch()

        openSidebarView("contacts", in: app)
        let addContact = app.buttons["empty-add-contact"]
        XCTAssertTrue(addContact.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["empty-import-contact"].exists)
        capture("Empty Contacts", in: app)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "frontmatter")).firstMatch.exists)
        addContact.tap()
        XCTAssertTrue(app.navigationBars["New Contact"].waitForExistence(timeout: 5))
        app.navigationBars["New Contact"].buttons["Cancel"].tap()

        openSidebarView("calendar", in: app)
        XCTAssertTrue(app.staticTexts["calendar-empty-status"].waitForExistence(timeout: 5))
        capture("Empty Calendar", in: app)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "date-range")).firstMatch.exists)
    }

    @MainActor
    private func openSidebarView(_ name: String, in app: XCUIApplication) {
        if app.frame.width < 600 {
            let drawer = app.buttons["scope-title-button"]
            XCTAssertTrue(drawer.waitForExistence(timeout: 10))
            drawer.tap()
        }
        let view = app.cells["sidebar-view-default-\(name)"]
        XCTAssertTrue(view.waitForExistence(timeout: 5), app.debugDescription)
        view.tap()
    }

    @MainActor
    func testPinSetIconAndDeleteNoteFromActionsMenu() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Requires the compact note sheet.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "unified-home-showcase"
        app.launch()

        let link = app.cells.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "link-list-row-", "Linked note"
        )).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(link.isHittable, app.debugDescription)
        link.tap()
        assertOpenedNote(in: app, containing: "Opens directly from Home.")
        setPinned(true, in: app)
        let menu = app.buttons["note-actions"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5), app.debugDescription)
        menu.tap()
        capture("Note actions", in: app)

        let properties = app.buttons["note-properties-toggle"].firstMatch
        XCTAssertTrue(properties.waitForExistence(timeout: 5), app.debugDescription)
        properties.tap()
        let icon = app.buttons["property-page-icon-button"].firstMatch
        XCTAssertTrue(icon.waitForExistence(timeout: 5), app.debugDescription)
        icon.tap()
        let pinEmoji = app.buttons["📌"].firstMatch
        XCTAssertTrue(pinEmoji.waitForExistence(timeout: 5), app.debugDescription)
        pinEmoji.tap()
        let iconChanged = NSPredicate(format: "label == %@", "Change page icon")
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: iconChanged, object: icon)], timeout: 5),
            .completed,
            app.debugDescription
        )
        capture("Note emoji changed", in: app)
        app.navigationBars["Info"].buttons["Done"].tap()

        setPinned(false, in: app)
        openGeneralPageSettings(in: app)

        let delete = app.buttons["note-delete-action"].firstMatch
        XCTAssertTrue(scrollToFind(delete, in: app), app.debugDescription)
        XCTAssertEqual(app.switches.count, 0, "Pin and archive belong outside Path Settings")
        capture("Delete action in General", in: app)
        try audit(app)
        delete.tap()
        let confirmDelete = app.buttons["Delete Note"].firstMatch
        XCTAssertTrue(confirmDelete.waitForExistence(timeout: 5), app.debugDescription)
        confirmDelete.tap()
        assertOpenedNote(in: app, containing: "Quick hub")
    }

    @MainActor
    func testGroupDownloadKeepsHomeAndSidebarControlsInPlace() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let layouts = ["settled", "receiving", "waiting"].map { state in
            app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
            app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
            app.launchEnvironment["SPITI_UI_REVIEW_DOWNLOAD"] = state
            app.launch()

            let editor = app.textViews.matching(
                NSPredicate(format: "value CONTAINS %@", "Household Home")
            ).firstMatch
            XCTAssertTrue(editor.waitForExistence(timeout: 10), app.debugDescription)
            let documentFrame = editor.frame
            capture("Home while download is \(state)", in: app)

            let sidebarButton = app.buttons["scope-title-button"].firstMatch
            let usesDrawer = sidebarButton.exists
            if usesDrawer {
                sidebarButton.tap()
            }

            let sidebarAnchor = usesDrawer
                ? app.buttons["tree-sheet-settings-button"].firstMatch
                : app.cells["sidebar-home"].firstMatch
            let visible = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "hittable == true"), object: sidebarAnchor
            )
            XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 5), .completed, app.debugDescription)
            let indicator = app.descendants(matching: .any)["sync-download-status"].firstMatch
            if state == "settled" {
                XCTAssertFalse(indicator.exists)
            } else {
                XCTAssertTrue(indicator.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertEqual(indicator.label, state == "receiving" ? "Syncing group" : "Waiting to sync")
                XCTAssertEqual(indicator.value as? String, "3 of 8 notes downloaded")
            }
            capture("Sidebar while download is \(state)", in: app)
            let sidebarFrame = sidebarAnchor.frame
            app.terminate()
            return (document: documentFrame, sidebar: sidebarFrame)
        }

        let settled = try XCTUnwrap(layouts.first)
        for layout in layouts.dropFirst() {
            XCTAssertEqual(layout.document, settled.document)
            XCTAssertEqual(layout.sidebar, settled.sidebar)
        }
    }

    @MainActor
    func testSidebarTitlesStayOnOneLine() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sidebar-title-layout"
        app.launch()

        let sidebarButton = app.buttons["scope-title-button"]
        func openSidebarOnPhone() {
            if UIDevice.current.userInterfaceIdiom == .phone {
                XCTAssertTrue(sidebarButton.waitForExistence(timeout: 10))
                sidebarButton.tap()
            }
        }
        openSidebarOnPhone()

        let longView = app.cells["sidebar-view-long-title"]
        let shortView = app.cells["sidebar-view-short-title"]
        let longNote = app.cells["sidebar-note-a-long-note.md"]
        let shortNote = app.cells["sidebar-note-b-short-note.md"]
        XCTAssertTrue(shortView.waitForExistence(timeout: 10), app.debugDescription)
        capture("View titles in the sidebar", in: app)
        XCTAssertEqual(longView.frame.height, shortView.frame.height, accuracy: 1)
        let viewTitle = "All supplies and measurements for the upstairs renovation"
        XCTAssertEqual(longView.label, viewTitle)
        XCTAssertTrue((longView.value as? String)?.contains("items") == true)
        longView.tap()
        let viewTitleField = app.textFields["view-title-field"]
        XCTAssertTrue(viewTitleField.waitForExistence(timeout: 5))
        XCTAssertEqual(viewTitleField.value as? String, viewTitle)
        openSidebarOnPhone()

        let sidebar = app.collectionViews.containing(.cell, identifier: "sidebar-view-long-title").firstMatch
        for _ in 0..<4 where !shortNote.isHittable { sidebar.swipeUp() }
        XCTAssertTrue(shortNote.isHittable)
        capture("Note titles in the sidebar", in: app)
        XCTAssertEqual(longNote.frame.height, shortNote.frame.height, accuracy: 1)
        let noteTitle = "A detailed list of supplies and measurements for the upstairs renovation"
        XCTAssertTrue(longNote.label.contains(noteTitle))
        longNote.tap()
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(app.navigationBars[noteTitle].waitForExistence(timeout: 5), app.debugDescription)
        } else {
            XCTAssertTrue(app.textFields["segmented-note-title"].waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(longNote.isSelected)
        }
    }

    @MainActor
    func testDirectoryEmojiUpdatesSidebar() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Requires the regular-width sidebar.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sidebar-showcase"
        app.launch()

        let projects = app.descendants(matching: .any)["sidebar-note-projects.md"].firstMatch
        XCTAssertTrue(projects.waitForExistence(timeout: 10), app.debugDescription)
        projects.tap()
        app.buttons["note-actions"].tap()
        app.buttons["Properties"].firstMatch.tap()
        let icon = app.buttons["note-icon-property"].firstMatch
        XCTAssertTrue(icon.waitForExistence(timeout: 5))
        icon.tap()
        let construction = app.buttons["🏗️"].firstMatch
        XCTAssertTrue(construction.waitForExistence(timeout: 5))
        construction.tap()
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(projects.waitForExistence(timeout: 5))
        capture("Directory emoji in Notes sidebar", in: app)
        try audit(app, region: projects.frame)
    }

    @MainActor
    func testSidebarSearchTabAndPinnedSectionBeforeNotes() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Requires the regular-width sidebar.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sidebar-showcase"
        app.launch()

        let homeRow = app.descendants(matching: .any)["sidebar-home"].firstMatch
        let searchRow = app.descendants(matching: .any)["sidebar-search"].firstMatch
        XCTAssertTrue(homeRow.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(searchRow.exists)
        XCTAssertFalse(app.buttons["sidebar-search-button"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["sidebar-section-pinned"].exists)

        // Open Search via the Search command (⌘⇧F) in the main detail pane (not a modal)
        openSearchScreen(in: app)
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Search"].buttons["Done"].exists)
        XCTAssertTrue(app.staticTexts["Recent"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["search-quick-calendar"].exists)
        XCTAssertFalse(app.buttons["search-quick-todos"].exists)
        capture("Sidebar Search tab in detail pane", in: app)

        // Search for Project 1 and open it
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        searchField.tap()
        searchField.typeText("Kitchen")
        let result = app.buttons["search-result-projects/project-1.md"]
        XCTAssertTrue(scrollToFind(result, in: app))
        result.tap()
        XCTAssertTrue(app.textViews["Note text"].waitForExistence(timeout: 5))

        // Pin Project 1 -> appears in Pinned sidebar section before Notes tree
        setPinned(true, in: app)

        let pinnedHeader = app.descendants(matching: .any)["sidebar-section-pinned"].firstMatch
        let notesHeader = app.descendants(matching: .any)["sidebar-section-notes"].firstMatch
        let pinnedItem = app.descendants(matching: .any)["sidebar-pinned-projects/project-1.md"].firstMatch
        XCTAssertTrue(pinnedHeader.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(pinnedItem.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(notesHeader.exists)
        XCTAssertLessThan(pinnedHeader.frame.minY, pinnedItem.frame.minY)
        XCTAssertLessThan(pinnedItem.frame.maxY, notesHeader.frame.minY)
        capture("Sidebar with Pinned section before Notes tree", in: app)
        try audit(app, region: pinnedItem.frame)
    }

    @MainActor
    func testSidebarFolderMenuOmitsCreationActions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sidebar-showcase"
        app.launch()

        if UIDevice.current.userInterfaceIdiom == .phone {
            let sidebarToggle = app.buttons["scope-title-button"]
            XCTAssertTrue(sidebarToggle.waitForExistence(timeout: 10), app.debugDescription)
            sidebarToggle.tap()
        }

        let sidebar = app.collectionViews.containing(.cell, identifier: "sidebar-home").firstMatch
        XCTAssertTrue(sidebar.waitForExistence(timeout: 10), app.debugDescription)
        let projects = sidebar.cells["sidebar-note-projects.md"].firstMatch
        for _ in 0..<4 where !projects.isHittable { sidebar.swipeUp() }
        XCTAssertTrue(projects.isHittable, app.debugDescription)
        projects.press(forDuration: 0.8)

        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Pin"].firstMatch.exists)
        XCTAssertFalse(app.buttons["New note in Projects"].exists)
        XCTAssertFalse(app.buttons["New Contact in Projects"].exists)
        XCTAssertFalse(app.buttons["New View in Projects"].exists)
        capture("Sidebar folder context menu", in: app)

        open.tap()
        assertOpenedNote(in: app, containing: "Active household projects.")
    }

    @MainActor
    func testSidebarTreeVerticalGuidesAndChecklistChildren() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Requires the regular-width sidebar.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sidebar-showcase"
        app.launch()

        let projects = app.descendants(matching: .any)["sidebar-note-projects.md"].firstMatch
        XCTAssertTrue(projects.waitForExistence(timeout: 10), app.debugDescription)

        // Trailing disclosure caret exists on parents with children and toggles expansion
        let projectsCaret = app.buttons["sidebar-disclosure-projects.md"].firstMatch
        XCTAssertTrue(projectsCaret.waitForExistence(timeout: 5), app.debugDescription)

        // Tapping a collapsed parent opens and expands it
        projects.tap()
        let project1 = app.descendants(matching: .any)["sidebar-note-projects/project-1.md"].firstMatch
        XCTAssertTrue(project1.waitForExistence(timeout: 5), app.debugDescription)
        let project1Caret = app.buttons["sidebar-disclosure-projects/project-1.md"].firstMatch
        XCTAssertTrue(project1Caret.waitForExistence(timeout: 5), app.debugDescription)

        // Expand checklist Project 1 via its trailing caret to reveal iconless and explicit-icon checklist children
        project1Caret.tap()
        let sidebar = app.collectionViews.firstMatch
        let plainChild = app.descendants(matching: .any)["sidebar-note-projects/project-1/confirm-tile-delivery.md"].firstMatch
        let iconChild = app.descendants(matching: .any)["sidebar-note-projects/project-1/tile-samples.md"].firstMatch
        XCTAssertTrue(plainChild.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["sidebar-disclosure-projects/project-1/confirm-tile-delivery.md"].exists)
        for _ in 0..<3 where !iconChild.exists {
            sidebar.swipeUp()
        }
        XCTAssertTrue(iconChild.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["sidebar-disclosure-projects/project-1/tile-samples.md"].exists)

        // Also expand Something else -> Child 1 -> Child 1.1 to inspect multi-level vertical guide lines
        let something = app.descendants(matching: .any)["sidebar-note-something-else.md"].firstMatch
        for _ in 0..<4 where !something.isHittable {
            sidebar.swipeUp()
        }
        XCTAssertTrue(something.waitForExistence(timeout: 5), app.debugDescription)
        something.tap()
        let child1 = app.descendants(matching: .any)["sidebar-note-something-else/child-1.md"].firstMatch
        for _ in 0..<3 where !child1.isHittable {
            sidebar.swipeUp()
        }
        XCTAssertTrue(child1.waitForExistence(timeout: 5), app.debugDescription)
        child1.tap()
        let child11 = app.descendants(matching: .any)["sidebar-note-something-else/child-1/child-1-1.md"].firstMatch
        for _ in 0..<3 where !child11.exists {
            sidebar.swipeUp()
        }
        XCTAssertTrue(child11.waitForExistence(timeout: 5), app.debugDescription)

        // Select checklist parent Project 1 again to inspect selected state above checklist children
        for _ in 0..<4 where !project1.isHittable {
            sidebar.swipeDown()
        }
        project1.tap()
        XCTAssertTrue(plainChild.exists)
        capture("Sidebar vertical tree guides and checklist children", in: app)
        try audit(app, region: project1.frame)

        // Tapping already-selected parent collapses it
        project1.tap()
        XCTAssertFalse(plainChild.waitForExistence(timeout: 2))
    }

    @MainActor
    func testHomeFeedSearchHashtagsAndContactsCRM() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "unified-home-showcase"
        app.launch()

        // 1. Variant F compact navigation rooted at /home.md with 5 tabs (Notes, Todos, Calendar, Contacts + trailing Search)
        XCTAssertTrue(app.textViews["Note text"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.tabBars.buttons.count, 5)
        let notesTab = app.tabBars.buttons["Notes"]
        let todosTab = app.tabBars.buttons["Todos"]
        let calendarTab = app.tabBars.buttons["Calendar"]
        let contactsTab = app.tabBars.buttons["Contacts"]
        let searchTab = app.tabBars.buttons["Search"]
        XCTAssertTrue(notesTab.exists)
        XCTAssertTrue(todosTab.exists)
        XCTAssertTrue(calendarTab.exists)
        XCTAssertTrue(contactsTab.exists)
        XCTAssertTrue(searchTab.exists)
        XCTAssertLessThan(notesTab.frame.midX, todosTab.frame.midX)
        XCTAssertLessThan(todosTab.frame.midX, calendarTab.frame.midX)
        XCTAssertLessThan(calendarTab.frame.midX, contactsTab.frame.midX)
        XCTAssertLessThan(contactsTab.frame.maxX, searchTab.frame.minX)
        XCTAssertGreaterThan(searchTab.frame.midX, app.frame.midX)
        XCTAssertTrue(app.buttons["scope-title-button"].exists)
        XCTAssertFalse(app.buttons["home-settings-button"].exists)
        XCTAssertFalse(app.buttons["home-search-button"].exists)
        XCTAssertTrue(app.buttons["note-actions"].exists)
        XCTAssertTrue(app.buttons["new-note-button"].exists)
        // Root directory cards are suppressed when home.md has a ```recent``` widget
        XCTAssertFalse(app.buttons["directory-card-3.md"].exists)
        capture("Unified Home with embedded Pinned and Recent widgets", in: app)
        try audit(app)

        // 1b. Embedded Recent widget excludes contact entries and hosting home.md; tapping opens on Notes stack with Back
        let recentProject = app.buttons["widget-recent-projects/project1.md"]
        XCTAssertTrue(scrollToFind(recentProject, in: app, maxSwipes: 4), app.debugDescription)
        XCTAssertFalse(app.buttons["widget-recent-contacts/maria-garcia.md"].exists)
        XCTAssertFalse(app.buttons["widget-recent-contacts/dr-patel.md"].exists)
        XCTAssertFalse(app.buttons["widget-recent-home.md"].exists)
        recentProject.tap()
        XCTAssertTrue(app.buttons["nav-back-button"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Notes"].isSelected)

        app.buttons["nav-back-button"].tap()
        XCTAssertFalse(app.buttons["nav-back-button"].exists)
        XCTAssertTrue(app.tabBars.buttons["Notes"].isSelected)

        // 1d. Tapping Edit on an embedded widget reveals its raw Markdown fence
        let editRecent = app.buttons["widget-edit-recent"]
        XCTAssertTrue(scrollToFind(editRecent, in: app, maxSwipes: 4))
        editRecent.tap()
        XCTAssertTrue((app.textViews["Note text"].value as? String)?.contains("```recent") == true)
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }

        // 2. Scoped Search tab (non-modal) + Filter sheet with tag checkboxes
        openSearchTab(app)
        XCTAssertTrue(app.buttons["scope-title-button"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars.buttons["Done"].exists)
        XCTAssertTrue(app.staticTexts["Recent"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["search-quick-calendar"].exists)
        XCTAssertFalse(app.buttons["search-quick-todos"].exists)
        XCTAssertFalse(app.buttons["search-tag-home"].exists)
        let searchFilterButton = app.buttons["search-filter-button"]
        XCTAssertTrue(searchFilterButton.waitForExistence(timeout: 5))
        searchFilterButton.tap()
        let homeTag = app.buttons["search-tag-home"]
        XCTAssertTrue(homeTag.waitForExistence(timeout: 5), app.debugDescription)
        homeTag.tap()
        capture("Search tag filter checkbox sheet", in: app)
        app.buttons["filter-sheet-done"].tap()
        capture("Workspace search filtered by #home", in: app)
        try audit(app)
        XCTAssertTrue(scrollToFind(app.buttons["search-result-home.md"], in: app))
        XCTAssertTrue(scrollToFind(app.buttons["search-result-contacts/maria-garcia.md"], in: app))
        let activeHomeTag = app.buttons["search-active-tag-home"]
        for _ in 0..<4 where !activeHomeTag.exists {
            app.swipeDown()
        }
        if activeHomeTag.waitForExistence(timeout: 3) {
            activeHomeTag.tap()
        }

        // 3. Contacts tab (type: contact frontmatter) with Filter sheet and New Contact creation
        openContactsTab(app)
        XCTAssertTrue(app.buttons["scope-title-button"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["crm-tag-plumber"].exists)
        capture("Contacts list", in: app)
        try audit(app)
        XCTAssertTrue(scrollToFind(app.buttons["contact-row-contacts/maria-garcia.md"], in: app))
        XCTAssertTrue(scrollToFind(app.buttons["contact-row-contacts/dr-patel.md"], in: app))
        let contactsFilterButton = app.buttons["contacts-filter-button"]
        XCTAssertTrue(contactsFilterButton.waitForExistence(timeout: 5))
        contactsFilterButton.tap()
        let plumberSwitch = app.switches["crm-tag-plumber"]
        XCTAssertTrue(plumberSwitch.waitForExistence(timeout: 5), app.debugDescription)
        plumberSwitch.tap()
        app.buttons["filter-sheet-done"].tap()
        XCTAssertTrue(scrollToFind(app.buttons["contact-row-contacts/maria-garcia.md"], in: app))
        XCTAssertFalse(app.buttons["contact-row-contacts/dr-patel.md"].exists)
        let activePlumberTag = app.buttons["crm-active-tag-plumber"]
        XCTAssertTrue(activePlumberTag.waitForExistence(timeout: 5))
        activePlumberTag.tap()

        // Create a new contact -> saves contacts/carlos-vega.md with type: contact frontmatter + notes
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
        XCTAssertTrue(app.buttons["note-actions"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textViews["Note text"].waitForExistence(timeout: 5))
        capture("Contact detail with frontmatter card and Markdown notes", in: app)
        try audit(app)
    }

    @MainActor
    func testPipesAndSavesCommandInOmnibar() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        // Settings must no longer expose a Composite/Saved Commands screen.
        openSettings(app)
        XCTAssertFalse(app.buttons["settings-composite-commands-row"].exists)
        #if targetEnvironment(macCatalyst)
        app.typeKey("w", modifierFlags: .command)
        #else
        let done = app.buttons["Done"].firstMatch
        if done.waitForExistence(timeout: 3) { done.tap() }
        #endif

        // Pipe Open | Open inline inside Cmd+P and save it as a reusable command.
        runPaletteCommand("Open", in: app)
        let input = app.textFields["launcher-input"].firstMatch
        let prompt = app.textViews["launcher-composition-text-input"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 5), app.debugDescription)
        prompt.tap()
        prompt.typeText("/3")

        let pipeButton = app.buttons["launcher-composition-pipe-button"].firstMatch
        XCTAssertTrue(pipeButton.waitForExistence(timeout: 5), app.debugDescription)
        pipeButton.tap()
        let pipeList = app.collectionViews["launcher-pipe-picker-list"].firstMatch
        XCTAssertTrue(pipeList.waitForExistence(timeout: 5), app.debugDescription)
        let openCandidate = app.buttons["launcher-pipe-candidate-workspace.open-uri"].firstMatch
        XCTAssertTrue(openCandidate.waitForExistence(timeout: 5), app.debugDescription)
        openCandidate.tap()
        capture("Piped command in Omnibar", in: app)

        let saveRow = app.buttons["launcher-composition-save-pipeline-row"].firstMatch
        XCTAssertTrue(saveRow.waitForExistence(timeout: 5), app.debugDescription)
        saveRow.tap()

        // Invoke the saved piped command from Cmd+P and verify the destination note opens.
        runPaletteCommand("Open → Open", in: app)
        assertOpenedNote(in: app, containing: "Opens directly from Home.")
        capture("Saved piped command invoked from Omnibar", in: app)
        _ = input
    }

    @MainActor
    func testOmnibarCompositionUsesUnifiedRow1HeaderWithInlinePipeButton() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        runPaletteCommand("Open", in: app)
        // Row 1 context header mounts cleanly with view switcher hidden.
        XCTAssertTrue(app.descendants(matching: .any)["launcher-context-header-bar"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["launcher-view-switcher"].exists)

        let prompt = app.textViews["launcher-composition-text-input"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 5), app.debugDescription)
        capture("Unified Row 1 composition header in Omnibar", in: app)
        prompt.tap()
        #if targetEnvironment(macCatalyst)
        prompt.typeText("/3\n")
        #else
        prompt.typeText("/3")
        let submit = app.buttons["launcher-composition-submit"].firstMatch
        XCTAssertTrue(submit.waitForExistence(timeout: 5), app.debugDescription)
        submit.tap()
        #endif
        assertOpenedNote(in: app, containing: "Opens directly from Home.")
    }

    @MainActor
    func testOmnibarUnifiedPrimitivesEndToEnd() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        // 1. Trigger Cmd+T via the New Tab button (routed through CommandID.newTab -> defaultTarget = .newTab)
        #if targetEnvironment(macCatalyst)
        let newTabBtn = app.buttons["workspace-new-tab-button"].firstMatch
        XCTAssertTrue(newTabBtn.waitForExistence(timeout: 10), app.debugDescription)
        newTabBtn.tap()

        let headerBar = app.descendants(matching: .any)["launcher-context-header-bar"].firstMatch
        XCTAssertTrue(headerBar.waitForExistence(timeout: 5), app.debugDescription)
        let defaultTargetPill = app.descendants(matching: .any)["launcher-default-target"].firstMatch
        XCTAssertTrue(defaultTargetPill.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["launcher-view-switcher"].exists, "View switcher must hide when Row 1 is active")

        let input = app.textFields["launcher-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThanOrEqual(input.frame.minY, headerBar.frame.maxY - 2, "Row 1 context bar must sit above full-width input")
        capture("Omnibar Cmd+T Open in New Tab", in: app)

        // Dismiss Cmd+T omnibar via Escape
        input.typeText(XCUIKeyboardKey.escape.rawValue)
        XCTAssertTrue(input.waitForNonExistence(timeout: 5), app.debugDescription)
        #endif

        // 2. Open Launcher, drill into New Note options, verify flat Target list & live preview bar
        #if targetEnvironment(macCatalyst)
        app.typeKey("p", modifierFlags: .command)
        #else
        let drawerBtn = app.buttons["scope-title-button"].firstMatch
        if drawerBtn.waitForExistence(timeout: 5) { drawerBtn.tap() }
        let launcherBtn = app.buttons["sidebar-drawer-launcher-button"].firstMatch
        XCTAssertTrue(launcherBtn.waitForExistence(timeout: 5), app.debugDescription)
        launcherBtn.tap()
        #endif

        let searchInput = app.textFields["launcher-input"].firstMatch
        XCTAssertTrue(searchInput.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["launcher-view-switcher"].waitForExistence(timeout: 3), "View switcher must appear at root")
        searchInput.typeText("New Note")
        // Press Right Arrow at end of query to drill into New Note options
        searchInput.typeText(XCUIKeyboardKey.rightArrow.rawValue)

        let previewBar = app.descendants(matching: .any)["launcher-command-preview-bar"].firstMatch
        XCTAssertTrue(previewBar.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["launcher-view-switcher"].exists, "View switcher must hide in options mode")
        let targetRow = app.descendants(matching: .any)["launcher-option-row-option.param.disposition"].firstMatch
        XCTAssertTrue(targetRow.waitForExistence(timeout: 5), app.debugDescription)
        capture("Omnibar Row 1 Command Options", in: app)

        // Open flat Target picker and confirm Split Right is directly selectable
        targetRow.tap()
        let splitRight = app.descendants(matching: .any)["launcher-option-row-param.choice.disposition.split-right"].firstMatch
        XCTAssertTrue(splitRight.waitForExistence(timeout: 5), app.debugDescription)
        capture("Omnibar Flat Target Picker", in: app)

        // Select Split Right -> returns to parameter list with live Target chip and flat Run button
        splitRight.tap()
        let runBtn = app.buttons["launcher-command-run-button"].firstMatch
        XCTAssertTrue(runBtn.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(
            app.descendants(matching: .any)["launcher-preview-chip-disposition"].firstMatch.waitForExistence(timeout: 5),
            app.debugDescription
        )
        capture("Omnibar Options After Target Pick", in: app)

        // Go back from command session -> returns to root with view switcher visible
        let backBtn = app.buttons["launcher-context-back"].firstMatch
        XCTAssertTrue(backBtn.waitForExistence(timeout: 5), app.debugDescription)
        backBtn.tap()
        XCTAssertTrue(app.buttons["launcher-view-switcher"].waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testNotesFolderSettingsAndPickerCancellation() throws {
        #if !targetEnvironment(macCatalyst)
        throw XCTSkip("Storage settings are Mac-only.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        openSettings(app)
        let storageRow = app.buttons["settings-storage-row"].firstMatch
        XCTAssertTrue(storageRow.waitForExistence(timeout: 5))
        storageRow.tap()
        let locationRow = app.buttons["storage-location-row"].firstMatch
        XCTAssertTrue(locationRow.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["current-notes-folder"].label, "App Storage")
        capture("Notes folder in Settings", in: app)
        locationRow.tap()
        XCTAssertTrue(app.buttons["Open"].firstMatch.waitForExistence(timeout: 10))
        let cancel = app.buttons["Cancel"].firstMatch
        if !cancel.exists {
            app.tabBars.buttons["Recents"].tap()
        }
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), app.debugDescription)
        capture("System folder picker", in: app)
        cancel.tap()
        XCTAssertTrue(locationRow.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["current-notes-folder"].label, "App Storage")
        #endif
    }

    @MainActor
    func testOpenExistingFolderAndReopenAfterEditing() throws {
        #if !targetEnvironment(macCatalyst)
        throw XCTSkip("Storage settings are Mac-only.")
        #else
        continueAfterFailure = false
        guard let folderName = ProcessInfo.processInfo.environment["NOTES_FOLDER_REVIEW_FIXTURE"] else {
            throw XCTSkip("No Markdown folder fixture in local Files storage")
        }
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        openSettings(app)
        app.buttons["settings-storage-row"].firstMatch.tap()
        app.buttons["storage-location-row"].firstMatch.tap()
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
        openSettings(app)
        app.buttons["settings-storage-row"].firstMatch.tap()
        XCTAssertEqual(app.staticTexts["current-notes-folder"].label, folderName)
        #endif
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

        openSettings(app)
        app.buttons["Join a Workspace"].tap()
        XCTAssertTrue(app.textFields["Invite link"].waitForExistence(timeout: 5))
        capture("Join a workspace", in: app)
        let inviteURL = try XCTUnwrap(URL(string: invite))
        UIPasteboard.general.url = inviteURL
        let paste = app.buttons["Paste invite link"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        XCTAssertTrue(app.buttons["scope-title-button"].waitForExistence(timeout: 15))
        openNotesTab(app)

        if let text = environment["NOTES_PEER_REVIEW_WRITE"] {
            let editToggle = app.buttons["note-edit-toggle"]
            if editToggle.waitForExistence(timeout: 2) {
                editToggle.tap()
            }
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
    func testLinkedNoteDescriptionsAndHashtags() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "linked-note-rendering"
        app.launch()

        let editor = app.textViews["Note text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let kitchen = app.links["Kitchen"].firstMatch
        XCTAssertTrue(kitchen.waitForExistence(timeout: 5))
        let short = app.staticTexts.matching(identifier: "linked-short-description").matching(
            NSPredicate(format: "label == %@", "Paint samples")
        ).firstMatch
        let long = app.staticTexts.matching(identifier: "linked-description").matching(
            NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Compare matte finishes.", "Keep the oak trim.")
        ).firstMatch
        XCTAssertTrue(short.waitForExistence(timeout: 5))
        capture("Linked descriptions and deterministic hashtags", in: app)
        XCTAssertTrue(long.exists, app.debugDescription)
        XCTAssertGreaterThan(long.frame.minY, kitchen.frame.minY)
        XCTAssertGreaterThan(long.frame.minY, short.frame.minY)
        XCTAssertLessThanOrEqual(long.frame.maxY, app.links["Guest room"].firstMatch.frame.minY)

        for _ in 0..<4 where !editor.frame.insetBy(dx: 0, dy: 66).contains(long.frame) {
            editor.swipeUp(velocity: .slow)
        }
        capture("Description layout and surrounding bullets", in: app)
        kitchen.tap()
        let openedKitchen = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "Kitchen details"), object: editor
        )
        XCTAssertEqual(XCTWaiter.wait(for: [openedKitchen], timeout: 5), .completed, app.debugDescription)
        let home = app.descendants(matching: .any).matching(identifier: "sidebar-home").firstMatch
        if home.isHittable {
            home.tap()
        } else {
            let back = app.buttons["nav-back-button"]
            XCTAssertTrue(back.waitForExistence(timeout: 5))
            back.tap()
        }
        XCTAssertTrue(short.waitForExistence(timeout: 5))

        XCTAssertTrue(app.links["#hashtag1"].firstMatch.exists)
        XCTAssertTrue(app.links["#hashtag2"].firstMatch.exists)
        XCTAssertTrue(app.links["#status/needs-decision"].firstMatch.exists)
        let tag = app.links["#status/plan"].firstMatch
        for _ in 0..<4 where !tag.isHittable {
            if tag.frame.midY < editor.frame.midY { editor.swipeDown() }
            else { editor.swipeUp() }
        }
        XCTAssertTrue(tag.isHittable, app.debugDescription)
        capture("Repeated hashtags in note text", in: app)
        tag.tap()
        XCTAssertTrue(app.buttons["search-active-tag-status/plan"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testPageIconOnlyOffersEditingInEditMode() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "link-list-showcase"
        app.launch()

        let project = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", "link-list-row-")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10), app.debugDescription)
        project.tap()

        let menu = app.buttons["note-actions"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5), app.debugDescription)
        let changeIcon = app.buttons["Change page icon"].firstMatch
        XCTAssertTrue(changeIcon.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(changeIcon.isEnabled)
        capture("Page icon in always-live mode", in: app)
        changeIcon.tap()
        let iconNav = app.navigationBars["Icon"]
        XCTAssertTrue(iconNav.waitForExistence(timeout: 5), app.debugDescription)
        iconNav.buttons["Cancel"].firstMatch.tap()
    }

    @MainActor
    func testInlinePhotoFitsAndOpensFullScreen() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "note-image-display"
        app.launch()

        let editor = app.textViews.firstMatch
        if !editor.waitForExistence(timeout: 3) {
            let drawerButton = app.buttons["scope-title-button"].firstMatch
            if drawerButton.waitForExistence(timeout: 5) && drawerButton.isHittable {
                drawerButton.tap()
            }
            let photoNote = app.descendants(matching: .any)["sidebar-note-home.md"].firstMatch
            XCTAssertTrue(photoNote.waitForExistence(timeout: 5), app.debugDescription)
            photoNote.tap()
        }
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let photoCards = app.buttons.matching(identifier: "inline-photo-card")
        let tallPhoto = photoCards.matching(NSPredicate(format: "label == %@", "Tall photo")).firstMatch
        XCTAssertTrue(tallPhoto.waitForExistence(timeout: 5))
        capture("Tall image inline, top edge", in: app)
        let tallFrame = tallPhoto.frame
        XCTAssertEqual(tallFrame.height, tallFrame.width * 560 / 320, accuracy: 2)

        tallPhoto.tap()
        let close = app.buttons["Close photo"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        capture("Tall image in full-screen viewer", in: app)
        XCTAssertFalse(editor.isHittable)
        XCTAssertTrue(app.buttons["Share photo"].exists)
        XCTAssertTrue(app.staticTexts["1 / 3"].exists)
        let image = app.images["Tall photo"]
        XCTAssertTrue(image.exists)
        try audit(app)

        let nextButton = app.buttons["Next photo"]
        if nextButton.waitForExistence(timeout: 2) && nextButton.isHittable {
            nextButton.tap()
            XCTAssertTrue(app.staticTexts["2 / 3"].waitForExistence(timeout: 3))
            capture("Second image in multi-image lightbox", in: app)
            let prevButton = app.buttons["Previous photo"]
            XCTAssertTrue(prevButton.waitForExistence(timeout: 2))
            prevButton.tap()
            XCTAssertTrue(app.staticTexts["1 / 3"].waitForExistence(timeout: 3))
        }

        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
        let shortDrag = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.47))
        let longDrag = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
        start.press(forDuration: 0.12, thenDragTo: shortDrag, withVelocity: .slow, thenHoldForDuration: 0)
        XCTAssertTrue(close.isHittable, "A short drag should snap back to the photo")
        if UIDevice.current.userInterfaceIdiom != .mac {
            image.doubleTap()
            capture("Tall image zoomed", in: app)
            start.press(forDuration: 0.12, thenDragTo: longDrag, withVelocity: .slow, thenHoldForDuration: 0)
            XCTAssertTrue(close.isHittable, "A drag while zoomed should pan the photo")
            start.doubleTap()
            start.press(forDuration: 0.12, thenDragTo: longDrag, withVelocity: .slow, thenHoldForDuration: 0)
            XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        } else {
            close.tap()
        }
        XCTAssertTrue(tallPhoto.waitForExistence(timeout: 5))
        XCTAssertTrue(tallPhoto.isHittable)
        capture("Back in the note after swiping to close", in: app)

        let widePhoto = photoCards.matching(NSPredicate(format: "label == %@", "Wide photo")).firstMatch
        for _ in 0..<4 where !widePhoto.isHittable {
            editor.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(widePhoto.isHittable)
        let missingPhoto = app.staticTexts["Missing photo"]
        XCTAssertTrue(missingPhoto.exists)
        // Consecutive image attachments render side-by-side in a 2-column gallery grid with uniform tile height.
        XCTAssertEqual(widePhoto.frame.height, 200, accuracy: 8)
        XCTAssertLessThan(widePhoto.frame.maxX, missingPhoto.frame.minX + 16)
        capture("Note after scrolling to the 2-column image gallery", in: app)

        widePhoto.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["2 / 3"].waitForExistence(timeout: 3))
        close.tap()
        XCTAssertTrue(widePhoto.waitForExistence(timeout: 5))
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

        // 1. Switch to Notes tab -> /home.md opens as ONE real UITextView + live collaborator cursor & highlights + directory file cards below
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

        // 3. Linked note opens 3.md with inline photo + lightbox (and unlocked pages open in reading mode on iPhone)
        let linkedNote = app.links["Linked note"].firstMatch
        XCTAssertTrue(linkedNote.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["directory-card-3.md"].exists)
        linkedNote.tap()
        let inlinePhoto = app.buttons["inline-photo-card"].firstMatch
        XCTAssertTrue(inlinePhoto.waitForExistence(timeout: 5))
        capture("Note with inline rendered photo", in: app)
        try audit(app)
        inlinePhoto.tap()
        XCTAssertTrue(app.images["Kitchen renovation"].waitForExistence(timeout: 5))
        capture("Full-screen photo lightbox", in: app)
        app.buttons["Close photo"].tap()

        // 3b. Top-right [+] adds an item to 3.md's last list and enters edit mode on iPhone
        let leafAddItemButton = app.buttons["new-note-button"]
        XCTAssertTrue(leafAddItemButton.waitForExistence(timeout: 5))
        leafAddItemButton.tap()
        let leafBack = app.buttons["nav-back-button"]
        XCTAssertTrue(leafBack.waitForExistence(timeout: 5))
        XCTAssertEqual(leafBack.label, "Back")
        let subEditor = app.textViews["Note text"]
        XCTAssertTrue(subEditor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        subEditor.typeText("Sub Idea")
        let subCaret = app.buttons["list-item-caret"]
        XCTAssertTrue(subCaret.waitForExistence(timeout: 5))
        subCaret.tap()
        let subNoteEditor = app.textViews["Note text"]
        XCTAssertTrue(subNoteEditor.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.exists {
            subNoteEditor.tap()
        }
        subNoteEditor.typeText("Nested under 3")
        XCTAssertTrue(app.buttons["note-actions"].waitForExistence(timeout: 5))
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        capture("New file from leaf note saved in companion directory 3/sub-idea.md", in: app)
        app.buttons["nav-back-button"].tap()
        XCTAssertTrue(app.links["Sub Idea"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["directory-card-3/sub-idea.md"].exists)
        capture("Leaf note 3.md showing linked sub-note in list", in: app)
        app.buttons["nav-back-button"].tap()

        // 4. Top-right [+] on README appends a list item and exposes Heading + Photo buttons on keyboard bar
        let addItemButton = app.buttons["new-note-button"]
        XCTAssertTrue(addItemButton.waitForExistence(timeout: 5))
        addItemButton.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["format-heading"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["keyboard-insert-photo"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Indent"].exists)
        XCTAssertFalse(app.buttons["Outdent"].exists)
        XCTAssertFalse(app.buttons["Mention"].exists)
        editor.typeText("Garden Plan")
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        capture("README after adding item via toolbar plus button", in: app)

        // 5. The caret opens a draft. Writing creates and links the child note.
        let editToggle = app.buttons["note-edit-toggle"]
        addItemButton.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText("item2")
        let caret = app.buttons["list-item-caret"]
        XCTAssertTrue(caret.waitForExistence(timeout: 5))
        capture("Focused list item showing far-right caret", in: app)
        caret.tap()

        let childEditor = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "# item2")).firstMatch
        XCTAssertTrue(childEditor.waitForExistence(timeout: 5))
        app.buttons["nav-back-button"].tap()
        let linkedLink = app.links["Linked note"].firstMatch
        XCTAssertTrue(linkedLink.waitForExistence(timeout: 5))
        XCTAssertFalse((editor.value as? String ?? "").contains("[item2]("))
        XCTAssertFalse(app.buttons["directory-card-item2.md"].exists)

        // Refocus the untouched item and open the same draft again.
        if editToggle.waitForExistence(timeout: 2), editToggle.label == "Edit" {
            editToggle.tap()
        }
        XCTAssertTrue(caret.waitForExistence(timeout: 5))
        XCTAssertEqual(caret.label, "Open item2")
        caret.tap()
        XCTAssertTrue(childEditor.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.exists {
            childEditor.tap()
        }
        childEditor.typeText("* item 2 a")
        XCTAssertTrue(caret.waitForExistence(timeout: 5))
        caret.tap()

        let backButton = app.buttons["nav-back-button"]
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        XCTAssertEqual(backButton.label, "Back")
        let nestedEditor = app.textViews["Note text"]
        XCTAssertTrue(nestedEditor.waitForExistence(timeout: 5))
        XCTAssertTrue((nestedEditor.value as? String ?? "").contains("# item 2 a"))
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        capture("Nested draft with back button and first-path subtitle", in: app)
        try audit(app)
        if editToggle.waitForExistence(timeout: 2), editToggle.label == "Edit" {
            editToggle.tap()
        }
        if !app.keyboards.firstMatch.exists {
            nestedEditor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()
        }
        nestedEditor.typeText("Nested content")
        app.buttons["nav-back-button"].tap()
        XCTAssertTrue(app.links["item 2 a"].waitForExistence(timeout: 5))
        app.buttons["nav-back-button"].tap()
        XCTAssertTrue(app.links["item2"].waitForExistence(timeout: 5))
        app.links["item2"].tap()
        XCTAssertTrue(childEditor.waitForExistence(timeout: 5))
        app.links["item 2 a"].tap()
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Nested content"))
            .firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testTitleMenuNavigatesParentsAndSiblings() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sidebar-showcase"
        app.launch()

        openNotesTab(app)
        let somethingRow = app.descendants(matching: .any)["sidebar-note-something-else.md"].firstMatch
        if !somethingRow.exists {
            let scope = app.buttons["scope-title-button"].firstMatch
            XCTAssertTrue(scope.waitForExistence(timeout: 5), app.debugDescription)
            scope.tap()
        }
        XCTAssertTrue(scrollToFind(somethingRow, in: app, maxSwipes: 4), app.debugDescription)
        somethingRow.tap()

        XCTAssertEqual(app.buttons["nav-back-button"].label, "Back")
        let addSubNote = app.buttons["new-note-button"]
        XCTAssertTrue(addSubNote.waitForExistence(timeout: 5))
        addSubNote.tap()

        let parentEditor = app.textViews["Note text"]
        XCTAssertTrue(parentEditor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        parentEditor.typeText("Child 2")
        let childCaret = app.buttons["list-item-caret"]
        XCTAssertTrue(childCaret.waitForExistence(timeout: 5))
        childCaret.tap()

        let draftEditor = app.textViews["Note text"]
        XCTAssertTrue(draftEditor.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.exists { draftEditor.tap() }
        draftEditor.typeText("Second sibling under Something else")
        XCTAssertTrue(app.buttons["note-actions"].waitForExistence(timeout: 5))
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        let backButton = app.buttons["nav-back-button"]
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        XCTAssertEqual(backButton.label, "Back")
        XCTAssertFalse(app.buttons["note-title-menu"].exists)
        XCTAssertFalse(app.navigationBars.buttons["child-2"].exists)
        capture("Nested note child-2 without nav title and with Back button", in: app)
        try audit(app)

        // Long-press < Back button to open Parents & Siblings tree
        backButton.press(forDuration: 0.7)

        let siblingButton = app.buttons["Child 1"].firstMatch
        XCTAssertTrue(siblingButton.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Something else"].firstMatch.exists)
        capture("Back long-press tree showing Parents and Siblings", in: app)

        // Navigate to sibling Child 1
        siblingButton.tap()
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "First-level child note"))
            .firstMatch.waitForExistence(timeout: 5))
        capture("Navigated to sibling Child 1 via Back long-press tree", in: app)

        // Long-press < Back button on Child 1 and jump up to parent Something else
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        backButton.press(forDuration: 0.7)
        let parentButton = app.buttons["Something else"].firstMatch
        XCTAssertTrue(parentButton.waitForExistence(timeout: 5), app.debugDescription)
        parentButton.tap()
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Something else"))
            .firstMatch.waitForExistence(timeout: 5))

        // Short-tap < Back button on Something else returns normally to root Household Home
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        backButton.tap()
        XCTAssertFalse(app.buttons["nav-back-button"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Household Home"))
            .firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testSettingsInviteAndSaveFailureRecovery() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "invite-welcome"
        app.launch()

        XCTAssertTrue(app.navigationBars["Join a Workspace"].waitForExistence(timeout: 10))
        try audit(app)

        app.terminate()
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "save-failure"
        app.launch()

        openNotesTab(app)
        let editToggle = app.buttons["note-edit-toggle"]
        if editToggle.waitForExistence(timeout: 2), editToggle.label == "Edit" {
            editToggle.tap()
        }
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
        app.buttons["note-actions"].tap()
        let properties = app.buttons["Properties"].firstMatch
        XCTAssertTrue(properties.waitForExistence(timeout: 5))
        properties.tap()
        XCTAssertTrue(app.descendants(matching: .any)["due-date-picker"].waitForExistence(timeout: 5), app.debugDescription)
        let keyField = app.textFields["property-key"].firstMatch
        XCTAssertTrue(keyField.waitForExistence(timeout: 5), app.debugDescription)
        keyField.tap()
        let assignedSuggestion = app.buttons["property-suggestion-assigned-to"].firstMatch
        XCTAssertTrue(assignedSuggestion.waitForExistence(timeout: 5), app.debugDescription)
        capture("Inline note properties key picker list", in: app)
        assignedSuggestion.tap()
        let picker = app.descendants(matching: .any)["assigned-to-picker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<3 where !picker.isHittable { app.swipeUp() }
        if !picker.isHittable {
            for _ in 0..<3 where !picker.isHittable { app.swipeDown() }
        }
        picker.tap()
        let member = app.buttons["Alex (Garden)"].firstMatch
        XCTAssertTrue(member.waitForExistence(timeout: 5), app.debugDescription)
        member.tap()
        XCTAssertTrue(picker.label.contains("Alex (Garden)") || picker.value as? String == "Alex (Garden)")
        capture("Inline note properties with assignment picker and due date", in: app)
        let removeAssigned = app.buttons["property-remove-assigned-to"].firstMatch
        XCTAssertTrue(removeAssigned.waitForExistence(timeout: 5), app.debugDescription)
        removeAssigned.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testSettingsProfileSaveUpdatesGroupMembers() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        openSettings(app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))

        // iOS Settings removes Create a Group and Notes Folder
        XCTAssertFalse(app.buttons["Create a Workspace"].exists)
        XCTAssertFalse(app.staticTexts["Notes Folder"].exists)
        XCTAssertFalse(app.staticTexts["Notes folder"].exists)
        capture("Linked Settings", in: app)
        try audit(app, types: .all.subtracting(.dynamicType))

        let profileRow = app.buttons["settings-profile-row"]
        XCTAssertTrue(profileRow.waitForExistence(timeout: 5))
        profileRow.tap()

        let name = app.textFields["profile-display-name-field"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        capture("Edit Profile", in: app)
        try audit(app, types: .all.subtracting(.dynamicType))

        name.tap()
        if let existing = name.value as? String, !existing.isEmpty {
            let deleteString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count)
            name.typeText(deleteString)
        }
        name.typeText("Pablo\n")

        // Navigate back to Settings and verify auto-saved display name
        app.navigationBars["Profile"].buttons["BackButton"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Pablo"].waitForExistence(timeout: 5))

        // Verify synced display name appears immediately in Settings > Groups > Active Group > Members
        let groupsRow = app.buttons["settings-groups-row"]
        XCTAssertTrue(groupsRow.waitForExistence(timeout: 5))
        groupsRow.tap()
        let groupRow = app.buttons["settings-group-row"]
        XCTAssertTrue(groupRow.waitForExistence(timeout: 5))
        groupRow.tap()
        let membersRow = app.buttons["group-members-row"]
        XCTAssertTrue(membersRow.waitForExistence(timeout: 5))
        capture("Workspace Settings", in: app)
        try audit(app, types: .all.subtracting(.dynamicType))
        membersRow.tap()
        XCTAssertTrue(app.navigationBars["Members"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Pablo"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Casey"].waitForExistence(timeout: 5))
        capture("Workspace Members", in: app)
        try audit(app)

        // Blank name is rejected and preserves the saved display name when navigating back
        app.navigationBars["Members"].buttons["BackButton"].tap()
        app.navigationBars["Household"].buttons["BackButton"].tap()
        app.navigationBars["Workspaces"].buttons["BackButton"].tap()
        XCTAssertTrue(profileRow.waitForExistence(timeout: 5))
        profileRow.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        if let existing = name.value as? String, !existing.isEmpty {
            let deleteString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count)
            name.typeText(deleteString)
        }
        name.typeText("\n")
        XCTAssertTrue(app.staticTexts["Enter a display name."].waitForExistence(timeout: 5))
        app.navigationBars["Profile"].buttons["BackButton"].tap()
        XCTAssertTrue(app.staticTexts["Pablo"].waitForExistence(timeout: 5))
        app.buttons["settings-done-button"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForNonExistence(timeout: 5))

        app.terminate()
        app.launch()
        openSettings(app)
        XCTAssertTrue(app.staticTexts["Pablo"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCreateInviteUnlinkAndReopenNotes() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "onboarding"
        app.launch()

        // 1. Unlinked device opens straight to dedicated Onboarding
        let create = app.buttons["onboarding-create-group"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["onboarding-join-group"].exists)
        capture("Onboarding", in: app)
        try audit(app)
        create.tap()

        // 2. Create a Group transitions directly into the workspace
        let groupName = app.textFields["create-group-name"]
        XCTAssertTrue(groupName.waitForExistence(timeout: 5))
        groupName.tap()
        groupName.typeText("Family Notes")
        let yourName = app.textFields["create-group-display-name"]
        yourName.tap()
        yourName.typeText("Alex")
        capture("Create a workspace", in: app)
        app.buttons["create-group-submit"].tap()

        // 3. Write a note inside the created group
        openNotesTab(app)
        let editToggle = app.buttons["note-edit-toggle"]
        if editToggle.waitForExistence(timeout: 2), editToggle.label == "Edit" {
            editToggle.tap()
        }
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        editor.typeText("Shared household note")
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }

        // 4. Settings > Groups > Active Group > Members > + Invite Member
        openHomeTab(app)
        openSettings(app)
        XCTAssertFalse(app.buttons["Create a Workspace"].exists)
        XCTAssertFalse(app.staticTexts["Notes Folder"].exists)

        let groupsRow = app.buttons["settings-groups-row"]
        XCTAssertTrue(groupsRow.waitForExistence(timeout: 5))
        groupsRow.tap()

        let groupRow = app.buttons["settings-group-row"]
        XCTAssertTrue(groupRow.waitForExistence(timeout: 5))
        groupRow.tap()

        let membersRow = app.buttons["group-members-row"]
        XCTAssertTrue(membersRow.waitForExistence(timeout: 5))
        membersRow.tap()
        XCTAssertTrue(app.staticTexts["Alex"].waitForExistence(timeout: 5))

        let invite = app.buttons["members-invite-button"]
        XCTAssertTrue(invite.waitForExistence(timeout: 5))
        invite.tap()

        let guest = app.textFields["Recipient’s display name"]
        XCTAssertTrue(guest.waitForExistence(timeout: 5))
        guest.tap()
        guest.typeText("Casey")
        app.buttons["Create Invite"].tap()
        XCTAssertTrue(app.images["Invite QR code for Casey"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["invite-copy-link"].exists)
        capture("Invite QR code", in: app)
        // Inside the compact Settings sheet on 667pt iPhone SE, the QR footer scrolls below the viewport at AX5.
        try audit(app, types: .all.subtracting(.dynamicType))

        // Returning to Members shows the newly invited person immediately
        app.navigationBars["Invite Member"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Members"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Casey"].waitForExistence(timeout: 5))

        // 5. Swipe to Leave from Groups returns directly to Onboarding
        app.navigationBars["Members"].buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(groupRow.waitForExistence(timeout: 5))
        groupRow.swipeLeft()
        let leaveAction = app.buttons["Leave"].firstMatch
        XCTAssertTrue(leaveAction.waitForExistence(timeout: 5), app.debugDescription)
        leaveAction.tap()
        let confirmation = app.alerts.buttons["Leave"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        capture("Leave workspace confirmation", in: app)
        confirmation.tap()

        XCTAssertTrue(create.waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(create.waitForExistence(timeout: 10))

        // 6. Join a Group from Onboarding
        app.buttons["onboarding-join-group"].tap()
        XCTAssertTrue(app.textFields["Invite link"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Paste invite link"].exists)
        capture("Join a workspace", in: app)
        try audit(app)
    }

    @MainActor
    func testContactsLongPressImportFromSystemPicker() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        let contactsTab = app.tabBars.buttons["Contacts"]
        XCTAssertTrue(contactsTab.waitForExistence(timeout: 10))
        contactsTab.tap()

        let addButton = app.buttons["add-contact-button"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 5))

        // 1. Single tap still opens blank New Contact form immediately
        addButton.tap()
        XCTAssertTrue(app.textFields["new-contact-name"].waitForExistence(timeout: 5))
        app.navigationBars["New Contact"].buttons["Cancel"].tap()
        XCTAssertTrue(addButton.waitForExistence(timeout: 5))

        let openContactsPicker: (Bool) -> Void = { captureMenu in
            addButton.press(forDuration: 1.0)
            let importMenuItem = app.buttons["Import from Contacts"].firstMatch
            if importMenuItem.waitForExistence(timeout: 3) {
                if captureMenu {
                    self.capture("Contacts plus long-press menu", in: app)
                }
                importMenuItem.tap()
            } else {
                // At Accessibility Dynamic Type sizes, iOS's Large Content Viewer intercepts
                // long-press on toolbar items and fires primaryAction (New Contact) on release.
                // Verify the accessible Import from Contacts fallback row inside New Contact works.
                let fallbackImport = app.buttons["new-contact-import-button"]
                XCTAssertTrue(fallbackImport.waitForExistence(timeout: 5), app.debugDescription)
                if captureMenu {
                    self.capture("New Contact accessibility import fallback", in: app)
                }
                fallbackImport.tap()
            }
        }

        // 2. Open system picker via long-press menu (or AXXXL New Contact fallback) and test Cancel
        openContactsPicker(true)
        let pickerCancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(pickerCancel.waitForExistence(timeout: 10), app.debugDescription)
        capture("System Contacts picker", in: app)
        pickerCancel.tap()
        if !pickerCancel.waitForNonExistence(timeout: 3) && pickerCancel.exists {
            pickerCancel.tap()
            _ = pickerCancel.waitForNonExistence(timeout: 5)
        }
        XCTAssertTrue(addButton.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["contact-row-contacts/kate-bell.md"].exists)

        // 3. Open system picker again -> select built-in synthetic contact "Kate Bell"
        openContactsPicker(false)

        let kateBellCell = app.cells.containing(.staticText, identifier: "Kate Bell").firstMatch
        let kateBellText = app.staticTexts["Kate Bell"].firstMatch
        if !kateBellCell.waitForExistence(timeout: 5) {
            let bannerClose = app.buttons["Close"].firstMatch
            if bannerClose.exists && bannerClose.isHittable {
                bannerClose.tap()
            }
            if !kateBellCell.waitForExistence(timeout: 3) {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                for _ in 0..<6 where !kateBellCell.exists && !kateBellText.exists {
                    start.press(forDuration: 0.05, thenDragTo: end)
                }
            }
        }
        if kateBellCell.exists {
            kateBellCell.tap()
        } else {
            XCTAssertTrue(kateBellText.waitForExistence(timeout: 5), app.debugDescription)
            kateBellText.tap()
        }

        // 5. Picker dismisses and Spiti+ saves immediately and opens imported contact detail
        XCTAssertTrue(app.buttons["Call (555) 564-8583"].waitForExistence(timeout: 10), app.debugDescription)
        let messageButton = app.buttons["Message (555) 564-8583"].firstMatch
        XCTAssertTrue(messageButton.exists, app.debugDescription)
        XCTAssertTrue(app.buttons["Email kate-bell@mac.com"].exists, app.debugDescription)
        XCTAssertTrue(app.textViews["Note text"].waitForExistence(timeout: 5))
        capture("Imported contact detail", in: app)
        try audit(app)

        // Verify Message dropdown offers WhatsApp and Viber
        messageButton.tap()
        XCTAssertTrue(app.buttons["WhatsApp"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Viber"].exists, app.debugDescription)
        capture("Contact phone message dropdown", in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()

        // 6. Navigate back to Contacts list and verify imported row exists
        app.buttons["nav-back-button"].firstMatch.tap()
        XCTAssertTrue(addButton.waitForExistence(timeout: 5))
        XCTAssertTrue(scrollToFind(app.buttons["contact-row-contacts/kate-bell.md"], in: app))
        capture("Contacts list after import", in: app)
        try audit(app)
    }

    @MainActor
    func testTodoHierarchyDragSwipeAndLinkedPreview() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "todo-hierarchy"
        app.launch()

        if UIDevice.current.userInterfaceIdiom == .pad {
            let todos = app.descendants(matching: .any)["sidebar-todos"].firstMatch
            XCTAssertTrue(todos.waitForExistence(timeout: 10))
            todos.tap()
        } else {
            openTodosTab(app)
        }

        let accessibilitySize = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_LARGE_TYPE"] == "1"
        let header = app.buttons["todos-page-header-home.md"]
        XCTAssertTrue(header.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["todos-page-header-research.md"].exists)
        let parent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "todo-row-home.md-", "Research")).firstMatch
        let sibling = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "todo-row-home.md-", "Another task")).firstMatch
        let child = app.buttons["todo-row-research.md-0"]
        let summary = app.staticTexts["todos-summary-footer"]
        XCTAssertTrue(summary.label.contains("1 completed"))

        XCTAssertTrue(scrollToFind(parent, in: app))
        let parentX = parent.frame.minX
        XCTAssertTrue(parent.label.contains("Compare three options first."))
        capture("Todos hierarchy with linked preview", in: app)
        XCTAssertTrue(scrollToFind(child, in: app))
        XCTAssertGreaterThan(child.frame.minX, parentX)
        XCTAssertEqual(child.value as? String, "Child of Research")

        // At accessibility sizes there may be room for only part of the list.
        if !accessibilitySize {
            let reorder = app.buttons["todos-reorder"]
            reorder.tap()
            let reorderHandle = app.buttons["Reorder Complete Research"]
            let siblingHandle = app.buttons["Reorder Complete Another task"]
            XCTAssertTrue(reorderHandle.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(siblingHandle.exists)
            let siblingTarget = siblingHandle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
            reorderHandle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.6, thenDragTo: siblingTarget)
            let moved = NSPredicate { _, _ in sibling.frame.minY < parent.frame.minY }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 5), .completed, app.debugDescription)
            reorder.tap()

            sibling.swipeLeft()
            let remove = app.buttons["Remove"].firstMatch
            XCTAssertTrue(remove.waitForExistence(timeout: 5), app.debugDescription)
            remove.tap()
            XCTAssertFalse(sibling.exists)
            let undo = app.buttons["todos-undo-button"]
            XCTAssertTrue(undo.waitForExistence(timeout: 5), app.debugDescription)
            undo.tap()
            XCTAssertTrue(sibling.waitForExistence(timeout: 5))
        }

        let parentCheck = app.buttons["Complete Research"]
        func scrollToTap(_ element: XCUIElement) {
            for _ in 0..<8 where !element.isHittable {
                let below = !element.exists || element.frame.midY > app.frame.midY
                let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.42))
                let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.64))
                (below ? lower : upper).press(forDuration: 0.05, thenDragTo: below ? upper : lower)
            }
        }
        scrollToTap(parentCheck)
        XCTAssertTrue(parentCheck.isHittable)
        parentCheck.tap()
        XCTAssertTrue(app.buttons["Reopen Research"].waitForExistence(timeout: 5))
        XCTAssertTrue(scrollToFind(child, in: app))
        for _ in 0..<4 where !summary.isHittable { app.swipeDown() }
        XCTAssertTrue(summary.label.contains("2 completed"))

        if accessibilitySize {
            for _ in 0..<4 where !header.isHittable { app.swipeUp() }
        }
        header.tap()
        XCTAssertTrue(app.textViews["Note text"].waitForExistence(timeout: 5))
        if !accessibilitySize {
            let text = try XCTUnwrap(app.textViews["Note text"].value as? String)
            let first = try XCTUnwrap(text.range(of: "Another task"))
            let second = try XCTUnwrap(text.range(of: "Research"))
            XCTAssertLessThan(first.lowerBound, second.lowerBound)
        }
        let editorPreview = app.staticTexts["checklist-linked-preview"].firstMatch
        XCTAssertTrue(scrollToFind(editorPreview, in: app))
        XCTAssertTrue(editorPreview.label.contains("Compare three options first."))
        capture("Linked checklist preview in the note editor", in: app)
    }

    @MainActor
    func testTodosViewGroupingFiltersSortingAndToggle() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "todos-showcase"
        app.launch()

        // Open Todos from its dedicated tab.
        openTodosTab(app)
        XCTAssertTrue(app.buttons["todos-filter-button"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["todos-chip-all"].exists)
        capture("Todos grouped by page (Most Recent)", in: app)
        try audit(app)

        XCTAssertTrue(scrollToFind(app.buttons["todos-page-header-contacts/maria-garcia.md"], in: app, maxSwipes: 6))
        XCTAssertTrue(scrollToFind(app.buttons["todos-page-header-home.md"], in: app, maxSwipes: 6))
        XCTAssertTrue(scrollToFind(app.buttons["todos-page-header-projects/kitchen.md"], in: app, maxSwipes: 6))
        XCTAssertFalse(app.staticTexts["Pay electricity bill"].exists)
        XCTAssertFalse(app.staticTexts["Ignore code block item"].exists)

        // Return to top for recency order check
        for _ in 0..<4 { app.swipeDown() }

        // 3. Verify default Most Recent ordering (Maria above README when both visible)
        let mariaHeader = app.buttons["todos-page-header-contacts/maria-garcia.md"]
        let readmeHeader = app.buttons["todos-page-header-home.md"]
        if mariaHeader.exists && readmeHeader.exists {
            XCTAssertLessThan(mariaHeader.frame.minY, readmeHeader.frame.minY)
        }

        // 4. Switch Sort to Oldest First via toolbar Sort menu
        let sortButton = app.buttons["todos-sort-button"]
        XCTAssertTrue(sortButton.waitForExistence(timeout: 5))
        sortButton.tap()
        let oldestOption = app.buttons["Oldest First"].firstMatch
        XCTAssertTrue(oldestOption.waitForExistence(timeout: 5), app.debugDescription)
        oldestOption.tap()
        let kitchenHeader = app.buttons["todos-page-header-projects/kitchen.md"]
        XCTAssertTrue(scrollToFind(kitchenHeader, in: app, maxSwipes: 6))
        capture("Todos sorted by Oldest First", in: app)

        // 5. Filter by #errands via native Filter menu -> only Kitchen Remodel's "Pick up grout" remains
        let todosFilterButton = app.buttons["todos-filter-button"]
        XCTAssertTrue(todosFilterButton.waitForExistence(timeout: 5))
        todosFilterButton.tap()
        let errandsOption = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "#errands")).firstMatch
        if !errandsOption.waitForExistence(timeout: 3) {
            let tagsMenu = app.buttons["todos-filter-menu-tags"].firstMatch
            if tagsMenu.waitForExistence(timeout: 2) { tagsMenu.tap() }
        }
        XCTAssertTrue(errandsOption.waitForExistence(timeout: 5), app.debugDescription)
        errandsOption.tap()
        let groutRow = app.buttons["todo-row-projects/kitchen.md-1"]
        XCTAssertTrue(scrollToFind(groutRow, in: app, maxSwipes: 6))
        XCTAssertFalse(app.buttons["todos-page-header-home.md"].exists)
        capture("Todos filtered by #errands", in: app)

        // 6. Tap todo row -> opens source page -> Back returns to filtered Todos
        if !groutRow.isHittable { app.swipeUp() }
        groutRow.tap()
        XCTAssertTrue(app.textViews["Note text"].waitForExistence(timeout: 5))
        app.buttons["nav-back-button"].firstMatch.tap()
        XCTAssertTrue(app.buttons["todos-filter-button"].waitForExistence(timeout: 5))
        XCTAssertTrue(scrollToFind(app.buttons["todo-row-projects/kitchen.md-1"], in: app, maxSwipes: 6))

        // 7. Clear active #errands filter pill -> all pages return
        let activeErrandsPill = app.buttons["todos-active-tag-errands"]
        for _ in 0..<3 where !activeErrandsPill.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(activeErrandsPill.waitForExistence(timeout: 5))
        activeErrandsPill.tap()
        XCTAssertTrue(scrollToFind(app.buttons["todos-page-header-home.md"], in: app, maxSwipes: 6))

        // 8. Complete a todo checkbox -> moves to bottom of section without Completed toast flash; tapping again reopens it
        for _ in 0..<4 { app.swipeDown() }
        let tileCheckbox = app.buttons["todo-checkbox-projects/kitchen.md-0"]
        XCTAssertTrue(scrollToFind(tileCheckbox, in: app, maxSwipes: 6))
        if !tileCheckbox.isHittable {
            let scrollDown = tileCheckbox.frame.minY < app.frame.midY
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: scrollDown ? 0.45 : 0.65))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: scrollDown ? 0.65 : 0.45))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(tileCheckbox.waitForExistence(timeout: 5))
        tileCheckbox.tap()
        XCTAssertFalse(app.buttons["todos-undo-button"].waitForExistence(timeout: 1))
        let reopenCheckbox = app.buttons["todo-checkbox-projects/kitchen.md-completed-0"].firstMatch
        XCTAssertTrue(scrollToFind(reopenCheckbox, in: app, maxSwipes: 4), app.debugDescription)
        capture("Todos completed in-list without toast flash", in: app)
        reopenCheckbox.tap()
        XCTAssertTrue(scrollToFind(app.buttons["todo-row-projects/kitchen.md-0"], in: app, maxSwipes: 6))

        // 9. Older completed items live under bottom "Show N completed" disclosure
        let toggleCompleted = app.buttons["todos-toggle-completed-button"]
        XCTAssertTrue(scrollToFind(toggleCompleted, in: app, maxSwipes: 6), app.debugDescription)
        toggleCompleted.tap()
        XCTAssertTrue(scrollToFind(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Pay electricity bill")).firstMatch, in: app, maxSwipes: 4))
    }

    @MainActor
    func testDirectoryFileCardsRenderCleanMarkdownPreviews() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "file-cards-showcase"
        app.launch()

        openNotesTab(app)
        let editor = app.textViews["Note text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["directory-card-family.md"].exists)
        XCTAssertFalse(app.buttons["directory-card-move-to-platy-gialos.md"].exists)
        XCTAssertTrue(app.links["Deliveries and errands"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.links["Family"].exists, "Unlinked descendants must not auto-mutate parent README Markdown")
        XCTAssertFalse(app.links["Move to Platy Gialos"].exists, "Unlinked descendants must not auto-mutate parent README Markdown")
        let familyRow = app.cells["unlinked-child-row-family.md"].firstMatch
        let moveRow = app.cells["unlinked-child-row-move-to-platy-gialos.md"].firstMatch
        XCTAssertFalse(familyRow.exists)
        XCTAssertFalse(moveRow.exists)
        XCTAssertFalse(app.staticTexts["Unlinked Pages"].exists)

        capture("Authored README without an automatic child list", in: app)
        try audit(app)

        // Verify Search recent rows also show clean previews without raw markdown syntax
        openSearchTab(app)
        XCTAssertTrue(app.staticTexts["Recent"].waitForExistence(timeout: 5))
        let searchMoveRow = app.buttons.containing(.staticText, identifier: "Move to Platy Gialos").firstMatch
        XCTAssertTrue(scrollToFind(searchMoveRow, in: app, maxSwipes: 4))
        XCTAssertTrue(searchMoveRow.label.contains("Pantelis offered to help with the van."), searchMoveRow.label)
        XCTAssertFalse(searchMoveRow.label.contains("]("), searchMoveRow.label)
        capture("Search recent rows with clean Markdown previews", in: app)
        try audit(app)
    }

    @MainActor
    func testPageOutlineModeBulkDescendantCreation() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        let notesTab = app.tabBars.buttons["Notes"]
        if notesTab.waitForExistence(timeout: 2) {
            if !notesTab.isSelected { notesTab.tap() }
        } else {
            openHomeTab(app)
        }
        let noteEditor = app.textViews["Note text"]
        XCTAssertTrue(noteEditor.waitForExistence(timeout: 10))

        // Create a clean dedicated note ("Path 1") via [+] list item + caret promotion so Outline Mode exercises Pablo's workflow cleanly
        let addNote = app.buttons["new-note-button"]
        XCTAssertTrue(addNote.waitForExistence(timeout: 5))
        addNote.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        noteEditor.typeText("Path 1")
        let path1Caret = app.buttons["list-item-caret"]
        XCTAssertTrue(path1Caret.waitForExistence(timeout: 5))
        path1Caret.tap()

        let draftEditor = app.textViews["Note text"]
        XCTAssertTrue(draftEditor.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.exists { draftEditor.tap() }
        draftEditor.typeText("\nThis is a list of things\n")
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }

        // Open [...] -> Outline Mode on Path 1
        let actionsButton = app.buttons["note-actions"]
        XCTAssertTrue(actionsButton.waitForExistence(timeout: 8))
        actionsButton.tap()

        let outlineMenuItem = app.buttons["note-outline-mode"].firstMatch
        XCTAssertTrue(outlineMenuItem.waitForExistence(timeout: 5), app.debugDescription)
        outlineMenuItem.tap()

        // Editor swaps in-place to the outline editor (no modal sheet, no status count bar)
        let outlineEditor = app.textViews["outline-editor"]
        XCTAssertTrue(outlineEditor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["outline-cancel-button"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["outline-done-button"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["outline-status-bar"].exists)

        // Focus outline editor at bottom and verify Indent/Outdent controls appear on the keyboard bar
        outlineEditor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
        let indentButton = app.buttons["keyboard-indent"]
        let outdentButton = app.buttons["keyboard-outdent"]
        XCTAssertTrue(indentButton.waitForExistence(timeout: 5))
        XCTAssertTrue(outdentButton.waitForExistence(timeout: 5))

        // Type a 2-level nested outline with indented continuation prose using keyboard Indent/Outdent
        outlineEditor.typeText("\n* item 1\nitem 2\n")
        indentButton.tap()
        outlineEditor.typeText("child 1\n")
        // Toggle bullet off and indent continuation prose under child 1
        let bulletToggle = app.buttons["Bullet List"]
        XCTAssertTrue(bulletToggle.waitForExistence(timeout: 3))
        bulletToggle.tap()
        indentButton.tap()
        outlineEditor.typeText("Some content on child 1\n")
        bulletToggle.tap()
        outlineEditor.typeText("child 1.1\n")
        outdentButton.tap()
        outlineEditor.typeText("child 2\n")
        outdentButton.tap()
        outlineEditor.typeText("item 3")

        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        capture("In-place Outline Mode with nested bullets and prose", in: app)
        try audit(app)

        // Tap Done to materialize descendant pages atomically and return in-place to normal editor
        app.buttons["outline-done-button"].tap()
        XCTAssertTrue(noteEditor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["note-actions"].waitForExistence(timeout: 5))
        // Linked child pages should not be duplicated as bottom file cards
        XCTAssertFalse(app.buttons["directory-card-path-1/item-2.md"].exists)
        capture("Normal page after Outline Mode commit", in: app)
        try audit(app)

        // Navigate into created item 2 -> created child 1
        let item2Link = app.links["item 2"].firstMatch
        XCTAssertTrue(item2Link.waitForExistence(timeout: 5), app.debugDescription)
        item2Link.tap()

        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "child 2"))
            .firstMatch.waitForExistence(timeout: 5))
        let child1Link = app.links["child 1"].firstMatch
        XCTAssertTrue(child1Link.waitForExistence(timeout: 5), app.debugDescription)
        child1Link.tap()

        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Some content on child 1"))
            .firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "child 1.1"))
            .firstMatch.waitForExistence(timeout: 5))
        capture("Created grandchild page from Outline Mode", in: app)
        try audit(app)

        // Go back to Path 1, reopen Outline Mode to confirm hydration, and Cancel cleanly
        app.buttons["nav-back-button"].tap()
        XCTAssertTrue(app.buttons["nav-back-button"].waitForExistence(timeout: 5))
        app.buttons["nav-back-button"].tap()
        XCTAssertTrue(actionsButton.waitForExistence(timeout: 5))
        actionsButton.tap()
        XCTAssertTrue(outlineMenuItem.waitForExistence(timeout: 5))
        outlineMenuItem.tap()
        XCTAssertTrue(outlineEditor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Some content on child 1"))
            .firstMatch.waitForExistence(timeout: 5))
        capture("Reopened Outline Mode with hydrated descendants", in: app)
        app.buttons["outline-cancel-button"].tap()
        XCTAssertTrue(noteEditor.waitForExistence(timeout: 5))
    }

    @MainActor
    private func openPageSettings(_ app: XCUIApplication, from menu: XCUIElement, menuIsOpen: Bool = false) {
        if !menuIsOpen { menu.tap() }
        let settings = app.buttons["note-settings-action"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5), app.debugDescription)
        settings.tap()
        let generalRow = app.buttons["page-settings-general-row"].firstMatch
        if generalRow.waitForExistence(timeout: 5) {
            generalRow.tap()
        }
    }

    @MainActor
    func testBackspacePreservesMarkdownForImagesLinksAndBold() throws {
        continueAfterFailure = false
        let reviewID = UUID().uuidString
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = reviewID
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        // 1. Open 3.md containing an inline rendered photo card.
        openNotesTab(app)
        let rootEditor = app.textViews["Note text"]
        XCTAssertTrue(rootEditor.waitForExistence(timeout: 10))
        let linkedNote = app.links["Linked note"].firstMatch
        XCTAssertTrue(linkedNote.waitForExistence(timeout: 5))
        linkedNote.tap()

        let inlinePhoto = app.buttons["inline-photo-card"].firstMatch
        XCTAssertTrue(inlinePhoto.waitForExistence(timeout: 5))
        capture("Backspace review - photo before delete", in: app)

        // Enter edit mode on iPhone, focus below the photo, and press Backspace: the photo block must disappear cleanly.
        let editToggle = app.buttons["note-edit-toggle"]
        if editToggle.waitForExistence(timeout: 2), editToggle.label == "Edit" {
            editToggle.tap()
        }
        let noteEditor = app.textViews["Note text"]
        XCTAssertTrue(noteEditor.waitForExistence(timeout: 5))
        let tabBar = app.tabBars.firstMatch
        let editorBottom = tabBar.exists ? min(noteEditor.frame.maxY, tabBar.frame.minY) : noteEditor.frame.maxY
        if inlinePhoto.frame.maxY + 32 > editorBottom - 24 {
            noteEditor.swipeUp(velocity: .slow)
        }
        let targetY = min(editorBottom - 18, inlinePhoto.frame.maxY + 28)
        let normalizedY = max(0.1, min(0.95, (targetY - noteEditor.frame.minY) / max(1, noteEditor.frame.height)))
        noteEditor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: normalizedY)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        noteEditor.typeText(XCUIKeyboardKey.delete.rawValue)

        let afterPhotoDelete = noteEditor.value as? String ?? ""
        XCTAssertFalse(afterPhotoDelete.contains("![Kitchen renovation]"), "Backspace must remove the image block instead of breaking Markdown: \(afterPhotoDelete)")
        XCTAssertFalse(afterPhotoDelete.contains("sample-kitchen.jpg"), "Image target must not leak into raw Markdown: \(afterPhotoDelete)")
        XCTAssertFalse(inlinePhoto.exists, "Inline photo card should be removed after backspace")
        capture("Backspace review - photo cleanly removed", in: app)

        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        try audit(app)

        // 2. Create a new note via [+] + caret and test backspacing across a Markdown link and bold text.
        app.buttons["nav-back-button"].tap()
        let newNoteButton = app.buttons["new-note-button"]
        XCTAssertTrue(newNoteButton.waitForExistence(timeout: 5))
        newNoteButton.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        rootEditor.typeText("Check")
        let checkCaret = app.buttons["list-item-caret"]
        XCTAssertTrue(checkCaret.waitForExistence(timeout: 5))
        checkCaret.tap()

        let draftEditor = app.textViews["Note text"]
        XCTAssertTrue(draftEditor.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) {
            draftEditor.tap()
        }
        draftEditor.typeText("\n- [Family](family.md) ok")
        // Delete " ok" (3 backspaces) + 1 backspace into the link label -> "Famil" (link intact, never broken `)`).
        draftEditor.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
        let afterLinkCharDelete = draftEditor.value as? String ?? ""
        XCTAssertTrue(afterLinkCharDelete.contains("[Famil](family.md)"), "Backspace after link should edit label cleanly, got: \(afterLinkCharDelete)")
        capture("Backspace review - link label edited intact", in: app)

        // Delete remaining 5 characters of "Famil" -> entire link disappears cleanly with no `[](family.md)`.
        draftEditor.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5))
        let afterLinkRemoved = draftEditor.value as? String ?? ""
        XCTAssertFalse(afterLinkRemoved.contains("family.md"), "Deleting final label char must remove full link, got: \(afterLinkRemoved)")
        XCTAssertFalse(afterLinkRemoved.contains("["), "No orphan bracket may remain, got: \(afterLinkRemoved)")

        // Type bold text and backspace once -> "**bol**" intact, never broken "**bol*".
        draftEditor.typeText("**bold**")
        draftEditor.typeText(XCUIKeyboardKey.delete.rawValue)
        let afterBoldDelete = draftEditor.value as? String ?? ""
        XCTAssertTrue(afterBoldDelete.contains("**bol**"), "Backspace at end of bold must keep delimiters valid, got: \(afterBoldDelete)")
        capture("Backspace review - bold intact after backspace", in: app)

        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        try audit(app)
    }

    @MainActor
    func testSavedCalendarLayoutsAndEmptyResults() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("Requires the compact workspace.")
        }
        continueAfterFailure = false
        let app = launchCalendarReview()
        let today = app.buttons["calendar-today-button"]
        let todayCell = app.descendants(matching: .any)["calendar-day-\(calendarReviewTodayISO)"].firstMatch
        let period = app.staticTexts["calendar-period-title"]
        let dinner = app.buttons["calendar-event-events/family-dinner.md#date"].firstMatch
        let plumber = app.buttons["calendar-event-meetings/plumber-visit.md#date-range"].firstMatch
        let vacation = app.buttons["calendar-event-trips/island-weekend.md#date-range"].firstMatch

        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(todayCell.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(today.isHittable)
        capture("Calendar Month", in: app)
        try audit(app, types: [.sufficientElementDescription])
        let currentMonth = period.label
        XCTAssertTrue(scrollToFind(dinner, in: app), app.debugDescription)

        selectCalendarLayout("Agenda", from: "Month", in: app)
        XCTAssertTrue(dinner.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(todayCell.exists)
        capture("Calendar Agenda", in: app)
        for _ in 0..<4 where !vacation.isHittable { app.swipeUp() }
        XCTAssertTrue(vacation.isHittable, app.debugDescription)
        capture("Calendar Agenda later dates", in: app)
        today.tap()
        XCTAssertTrue(dinner.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertTrue(plumber.waitForExistence(timeout: 5), app.debugDescription)
        plumber.tap()
        XCTAssertTrue(app.navigationBars["Plumber Visit"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Check kitchen faucet #home"].exists)
        app.buttons["nav-back-button"].tap()

        selectCalendarLayout("Month", from: "Agenda", in: app)
        let filter = app.buttons["view-filter-button"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5), app.debugDescription)
        filter.tap()
        let textFilter = app.descendants(matching: .any)["filter-category-text"].firstMatch
        revealFilterRow(textFilter, in: app)
        textFilter.tap()
        let query = app.textFields["criterion-text-textfield"]
        revealFilterRow(query, in: app)
        query.tap()
        query.typeText("nothing-matches-this-7c9f")
        app.navigationBars["Text"].buttons.firstMatch.tap()
        app.buttons["filter-builder-done"].tap()

        XCTAssertTrue(todayCell.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(dinner.exists)
        XCTAssertEqual(app.staticTexts["calendar-empty-status"].label, "No matching items")
        capture("Calendar Month with no matching events", in: app)
        app.buttons["calendar-next-period"].tap()
        XCTAssertNotEqual(period.label, currentMonth)
        today.tap()
        XCTAssertTrue(period.wait(for: \.label, toEqual: currentMonth, timeout: 5))

        selectCalendarLayout("Agenda", from: "Month", in: app)
        XCTAssertTrue(app.staticTexts["calendar-empty-agenda-date"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["calendar-empty-status"].label, "No matching items")
    }

    @MainActor
    func testRegularWidthSavedCalendarDayInspector() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad || ProcessInfo.processInfo.isMacCatalystApp else {
            throw XCTSkip("Requires the split workspace.")
        }
        continueAfterFailure = false
        let app = launchCalendarReview()
        let todayButton = app.buttons["calendar-day-select-\(calendarReviewTodayISO)"].firstMatch
        XCTAssertTrue(todayButton.waitForExistence(timeout: 5), app.debugDescription)
        capture("Calendar Month at regular width", in: app)

        todayButton.tap()
        let inspector = app.descendants(matching: .any)["calendar-day-inspector"].firstMatch
        XCTAssertTrue(inspector.waitForExistence(timeout: 5), app.debugDescription)
        capture("Calendar Month with Day sidebar", in: app)
        app.buttons["calendar-inspector-close"].tap()
    }

    private var calendarReviewTodayISO: String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar.current
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    @MainActor
    private func launchCalendarReview() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "calendar-showcase"
        app.launch()

        if UIDevice.current.userInterfaceIdiom == .phone {
            let sidebar = app.buttons["scope-title-button"]
            XCTAssertTrue(sidebar.waitForExistence(timeout: 10), app.debugDescription)
            sidebar.tap()
        }
        let calendar = app.cells["sidebar-view-default-calendar"].firstMatch
        XCTAssertTrue(calendar.waitForExistence(timeout: 5), app.debugDescription)
        calendar.tap()
        return app
    }

    @MainActor
    private func selectCalendarLayout(_ layout: String, from current: String, in app: XCUIApplication) {
        let options = app.buttons["view-options-menu-button"]
        XCTAssertTrue(options.waitForExistence(timeout: 5), app.debugDescription)
        options.tap()
        let layoutMenu = app.buttons["Layout: \(current)"].firstMatch
        XCTAssertTrue(layoutMenu.waitForExistence(timeout: 5), app.debugDescription)
        layoutMenu.tap()
        let choice = app.buttons[layout].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
        choice.tap()
    }

    @MainActor
    func testMultiHouseholdSwitchingCreateRenameAndUnlink() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "multi-household-showcase"
        app.launch()

        func waitForNoteContent(_ needle: String, timeout: TimeInterval = 5) -> Bool {
            let editor = app.textViews["Note text"].firstMatch
            let predicate = NSPredicate { _, _ in
                if app.staticTexts[needle].exists { return true }
                if editor.exists, let text = editor.value as? String, text.contains(needle) { return true }
                return false
            }
            let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
            return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
        }

        // 1. Starts in Athens Home.
        XCTAssertTrue(waitForNoteContent("Athens Home Hub"), app.debugDescription)

        // 2. Open Settings > Groups: verify both Athens Home (Active) and Island Cabin (Inactive) plus '+' menu.
        openSettings(app)

        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), app.debugDescription)
        try audit(app, types: .all.subtracting(.dynamicType))
        let groupsRow = app.buttons["settings-groups-row"].firstMatch
        XCTAssertTrue(groupsRow.waitForExistence(timeout: 5), app.debugDescription)
        groupsRow.tap()

        let activeRow = app.buttons["settings-group-row"].firstMatch
        XCTAssertTrue(scrollToFind(activeRow, in: app), app.debugDescription)
        XCTAssertTrue(app.buttons["settings-add-group-button"].waitForExistence(timeout: 5), app.debugDescription)
        let inactiveCabin = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "settings-inactive-group-row-", "Island Cabin")).firstMatch
        XCTAssertTrue(scrollToFind(inactiveCabin, in: app), app.debugDescription)
        capture("Settings multi-household groups list", in: app)

        // 3. Tap active group to open Group Settings and rename Athens Home -> Athens Flat (auto-saves on submit).
        for _ in 0..<3 where !activeRow.isHittable { app.swipeDown() }
        activeRow.tap()
        let groupNameField = app.textFields["group-name-field"].firstMatch
        XCTAssertTrue(groupNameField.waitForExistence(timeout: 5), app.debugDescription)
        capture("Group Settings with editable Group Name", in: app)
        try audit(app, types: .all.subtracting(.dynamicType))

        groupNameField.tap()
        if let current = groupNameField.value as? String, !current.isEmpty {
            let deleteString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count)
            groupNameField.typeText(deleteString)
        }
        groupNameField.typeText("Athens Flat\n")

        // Navigate back to Groups and confirm updated group name.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(scrollToFind(app.buttons["settings-group-row"], in: app), app.debugDescription)
        XCTAssertTrue(app.buttons["settings-group-row"].label.contains("Athens Flat"), app.debugDescription)

        // 4. Tap inactive Island Cabin to switch in place, then close Settings to inspect the workspace.
        let cabinRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "settings-inactive-group-row-", "Island Cabin")).firstMatch
        XCTAssertTrue(scrollToFind(cabinRow, in: app), app.debugDescription)
        cabinRow.tap()
        let activeCabinRow = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "settings-group-row", "Island Cabin")).firstMatch
        XCTAssertTrue(activeCabinRow.waitForExistence(timeout: 10), app.debugDescription)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let doneButton = app.buttons["settings-done-button"].firstMatch
        if doneButton.waitForExistence(timeout: 3) {
            doneButton.tap()
        }

        XCTAssertTrue(waitForNoteContent("Island Cabin Hub"), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Athens Home Hub"].exists, app.debugDescription)
        let cabinEditor = app.textViews["Note text"].firstMatch
        if cabinEditor.exists {
            let cabinEditorText = cabinEditor.value as? String ?? ""
            XCTAssertFalse(cabinEditorText.contains("Athens Home Hub"), app.debugDescription)
        }
        capture("Switched to Island Cabin workspace", in: app)

        // 5. Open Settings > Groups, tap '+' -> Create a Group to add a 3rd group ("Work Notes").
        openSettings(app)
        XCTAssertTrue(groupsRow.waitForExistence(timeout: 5), app.debugDescription)
        groupsRow.tap()

        let addGroupButton = app.buttons["settings-add-group-button"].firstMatch
        XCTAssertTrue(addGroupButton.waitForExistence(timeout: 5), app.debugDescription)
        addGroupButton.tap()
        let createOption = app.buttons["Create a Workspace"].firstMatch
        XCTAssertTrue(createOption.waitForExistence(timeout: 5), app.debugDescription)
        createOption.tap()

        let newGroupName = app.textFields["create-group-name"].firstMatch
        XCTAssertTrue(newGroupName.waitForExistence(timeout: 5), app.debugDescription)
        // Unified profile: creating a group from Settings must not ask for a per-group display name.
        XCTAssertFalse(app.textFields["create-group-display-name"].exists, app.debugDescription)
        capture("Create group from Settings without per-group display name", in: app)
        newGroupName.tap()
        newGroupName.typeText("Work Notes")
        app.buttons["create-group-submit"].firstMatch.tap()

        let activeWorkNotes = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "settings-group-row", "Work Notes")).firstMatch
        if activeWorkNotes.waitForExistence(timeout: 5) {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            if doneButton.waitForExistence(timeout: 3) {
                doneButton.tap()
            }
        }
        XCTAssertTrue(waitForNoteContent("Work Notes"), app.debugDescription)

        // 5b. Edit Profile in Work Notes and verify it propagates to Island Cabin after leaving Work Notes.
        openSettings(app)

        let profileRow = app.buttons["settings-profile-row"].firstMatch
        XCTAssertTrue(profileRow.waitForExistence(timeout: 5), app.debugDescription)
        profileRow.tap()
        XCTAssertTrue(app.buttons["profile-avatar-button"].waitForExistence(timeout: 5), app.debugDescription)
        let profileName = app.textFields["profile-display-name-field"].firstMatch
        XCTAssertTrue(profileName.waitForExistence(timeout: 5), app.debugDescription)
        profileName.tap()
        if let current = profileName.value as? String, !current.isEmpty {
            let deleteString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count)
            profileName.typeText(deleteString)
        }
        profileName.typeText("Pablo\n")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["Pablo"].waitForExistence(timeout: 5), app.debugDescription)

        // 6. Swipe to Leave Work Notes -> should switch directly to remaining group (Island Cabin), NOT Onboarding.
        XCTAssertTrue(groupsRow.waitForExistence(timeout: 5), app.debugDescription)
        groupsRow.tap()
        let activeWorkRow = app.buttons["settings-group-row"].firstMatch
        XCTAssertTrue(scrollToFind(activeWorkRow, in: app), app.debugDescription)
        activeWorkRow.swipeLeft()
        let leaveWork = app.buttons["Leave"].firstMatch
        XCTAssertTrue(leaveWork.waitForExistence(timeout: 5), app.debugDescription)
        leaveWork.tap()
        let confirmLeave = app.alerts.buttons["Leave"].firstMatch
        XCTAssertTrue(confirmLeave.waitForExistence(timeout: 5), app.debugDescription)
        confirmLeave.tap()

        XCTAssertTrue(activeCabinRow.waitForExistence(timeout: 10), app.debugDescription)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        if doneButton.waitForExistence(timeout: 3) {
            doneButton.tap()
        }

        XCTAssertTrue(waitForNoteContent("Island Cabin Hub"), app.debugDescription)
        XCTAssertFalse(app.buttons["onboarding-create-group"].exists, app.debugDescription)

        // Confirm unified profile name propagated to Island Cabin's Settings and Group Members.
        openSettings(app)
        XCTAssertTrue(app.staticTexts["Pablo"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(groupsRow.waitForExistence(timeout: 5), app.debugDescription)
        groupsRow.tap()
        let cabinGroupRow = app.buttons["settings-group-row"].firstMatch
        XCTAssertTrue(scrollToFind(cabinGroupRow, in: app), app.debugDescription)
        cabinGroupRow.tap()
        let cabinMembersRow = app.buttons["group-members-row"].firstMatch
        XCTAssertTrue(scrollToFind(cabinMembersRow, in: app), app.debugDescription)
        cabinMembersRow.tap()
        XCTAssertTrue(app.staticTexts["Pablo"].waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testProfileAvatarDisplayEditMenuAndRemoval() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "linked-settings"
        app.launchEnvironment["SPITI_UI_REVIEW_AVATAR"] = "1"
        app.launch()

        openSettings(app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["settings-devices-row"].exists, "Devices belongs inside Settings > Profile, not top-level Settings.")
        capture("Settings with profile avatar", in: app)
        try audit(app, types: .all.subtracting(.dynamicType))

        let profileRow = app.buttons["settings-profile-row"].firstMatch
        XCTAssertTrue(profileRow.waitForExistence(timeout: 5), app.debugDescription)
        profileRow.tap()

        let avatarButton = app.buttons["profile-avatar-button"].firstMatch
        XCTAssertTrue(avatarButton.waitForExistence(timeout: 5), app.debugDescription)
        let addDeviceButton = app.buttons["devices-add-button"].firstMatch
        XCTAssertTrue(scrollToFind(addDeviceButton, in: app), app.debugDescription)
        capture("Profile with avatar and devices", in: app)
        try audit(app, types: .all.subtracting(.dynamicType))

        // Open avatar menu and remove the photo.
        avatarButton.tap()
        let removePhoto = app.buttons["Remove Photo"].firstMatch
        XCTAssertTrue(removePhoto.waitForExistence(timeout: 5), app.debugDescription)
        capture("Profile avatar edit menu", in: app)
        removePhoto.tap()

        // Removing avatar auto-saves immediately.
        app.navigationBars["Profile"].buttons["BackButton"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), app.debugDescription)
        // Reopen Profile to verify removal persisted and button shows Add Photo.
        profileRow.tap()
        XCTAssertTrue(avatarButton.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Add Photo"].exists || avatarButton.label.contains("Add"), app.debugDescription)
        capture("Profile after avatar removed", in: app)
        try audit(app, types: .all.subtracting(.dynamicType))
    }

    @MainActor
    func testCompactBottomTabBarCalendarAndTodosFlows() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Requires compact iPhone tab bar.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "todos-showcase"
        app.launch()

        // 1. Verify all 5 bottom tabs exist in Variant F order: Notes, Todos, Calendar, Contacts, Search, with scoped badges.
        XCTAssertTrue(app.textViews["Note text"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.tabBars.buttons.count, 5, app.tabBars.debugDescription)
        let notesTab = app.tabBars.buttons["Notes"]
        let todosTab = app.tabBars.buttons["Todos"]
        let calendarTab = app.tabBars.buttons["Calendar"]
        let contactsTab = app.tabBars.buttons["Contacts"]
        let searchTab = app.tabBars.buttons["Search"]
        XCTAssertTrue(notesTab.exists && todosTab.exists && calendarTab.exists && contactsTab.exists && searchTab.exists)
        XCTAssertLessThan(notesTab.frame.midX, todosTab.frame.midX)
        XCTAssertLessThan(todosTab.frame.midX, calendarTab.frame.midX)
        XCTAssertLessThan(calendarTab.frame.midX, contactsTab.frame.midX)
        XCTAssertLessThan(contactsTab.frame.maxX, searchTab.frame.minX)
        XCTAssertTrue(app.buttons["scope-title-button"].exists)
        XCTAssertFalse(app.buttons["home-settings-button"].exists)
        capture("Compact 5-tab bottom bar on Notes", in: app)
        try audit(app)

        // 2. Open Calendar directly from bottom tab, switch to Week view to drill into a due item, and verify Back returns to Calendar.
        openCalendarTab(app)
        XCTAssertTrue(app.buttons["calendar-today-button"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["calendar-filter-button"].exists)
        XCTAssertTrue(app.buttons["scope-title-button"].exists)
        capture("Compact Calendar bottom tab", in: app)
        // At XXXL Dynamic Type the 5-row Month grid expands above the agenda row, shifting the
        // bottom "No items" row below the viewport during XCUITest's live size step.
        try audit(app, types: .all.subtracting(.dynamicType))
        try audit(app, region: app.navigationBars.firstMatch.frame)

        let weekButton = app.buttons["calendar-mode-week"]
        XCTAssertTrue(weekButton.waitForExistence(timeout: 5))
        weekButton.tap()
        let kitchenDue = app.buttons["calendar-event-projects/kitchen.md#due"]
        XCTAssertTrue(scrollToFind(kitchenDue, in: app, maxSwipes: 6), app.debugDescription)
        kitchenDue.tap()
        XCTAssertTrue(app.buttons["nav-back-button"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Kitchen Remodel")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["nav-back-button"].tap()
        XCTAssertTrue(app.buttons["calendar-today-button"].waitForExistence(timeout: 5))

        // 3. Open Todos directly from bottom tab, verify populated todos + icon-only '+' quick-add + lazy PendingSubNote + Back.
        openTodosTab(app)
        XCTAssertTrue(app.buttons["todos-filter-button"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["todos-sort-button"].exists)
        XCTAssertTrue(app.buttons["scope-title-button"].exists)
        XCTAssertFalse(app.staticTexts["Add item"].exists)
        capture("Compact Todos bottom tab", in: app)
        try audit(app, region: app.tabBars.firstMatch.frame)
        try audit(app, region: app.navigationBars.firstMatch.frame)

        // 3a. Icon-only '+' quick-add appends inline without "Add item" label
        let quickAdd = app.buttons["todos-quick-add-projects/kitchen.md"]
        XCTAssertTrue(scrollToFind(quickAdd, in: app, maxSwipes: 6), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Add item"].exists)
        quickAdd.tap()
        let quickAddField = app.textFields["todos-quick-add-field-projects/kitchen.md"]
        XCTAssertTrue(quickAddField.waitForExistence(timeout: 5), app.debugDescription)
        quickAddField.typeText("Measure backsplash\n")
        XCTAssertTrue(scrollToFind(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Measure backsplash")).firstMatch, in: app, maxSwipes: 4))
        // Collapse quick-add field with empty submit
        if quickAddField.exists {
            quickAddField.typeText("\n")
        }

        // 3b. Lazy PendingSubNote: tapping unlinked todo -> Back without typing creates NO file; typing creates + links it
        let backsplashRow = app.buttons["todo-row-projects/kitchen.md-2"]
        XCTAssertTrue(scrollToFind(backsplashRow, in: app, maxSwipes: 4), app.debugDescription)
        backsplashRow.tap()
        let subNoteEditor = app.textViews["Note text"]
        XCTAssertTrue(subNoteEditor.waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["nav-back-button"].firstMatch.tap()
        XCTAssertTrue(app.buttons["todos-filter-button"].waitForExistence(timeout: 5))

        // Open Kitchen Remodel header and confirm "Measure backsplash" is NOT linked yet (zero file created!)
        let kitchenHeader = app.buttons["todos-page-header-projects/kitchen.md"]
        XCTAssertTrue(scrollToFind(kitchenHeader, in: app, maxSwipes: 6), app.debugDescription)
        for _ in 0..<3 where kitchenHeader.frame.midY > app.tabBars.firstMatch.frame.minY - 24 {
            app.swipeUp()
        }
        kitchenHeader.tap()
        XCTAssertTrue(app.buttons["nav-back-button"].waitForExistence(timeout: 5))
        let kitchenBefore = (app.textViews["Note text"].value as? String) ?? ""
        XCTAssertTrue(kitchenBefore.contains("Measure backsplash"), kitchenBefore)
        XCTAssertFalse(kitchenBefore.contains("[Measure backsplash]("), kitchenBefore)
        app.buttons["nav-back-button"].tap()
        XCTAssertTrue(app.buttons["todos-filter-button"].waitForExistence(timeout: 5))

        // Tap "Measure backsplash" again and actually type body content -> creates child & links parent
        let backsplashRowAgain = app.buttons["todo-row-projects/kitchen.md-2"]
        XCTAssertTrue(scrollToFind(backsplashRowAgain, in: app, maxSwipes: 6), app.debugDescription)
        backsplashRowAgain.tap()
        XCTAssertTrue(subNoteEditor.waitForExistence(timeout: 5), app.debugDescription)
        subNoteEditor.tap()
        subNoteEditor.typeText("\nNeeds 60cm clearance")
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        app.buttons["nav-back-button"].firstMatch.tap()
        XCTAssertTrue(app.buttons["todos-filter-button"].waitForExistence(timeout: 5))
        XCTAssertTrue(scrollToFind(kitchenHeader, in: app, maxSwipes: 6), app.debugDescription)
        kitchenHeader.tap()
        let kitchenAfter = (app.textViews["Note text"].value as? String) ?? ""
        XCTAssertTrue(kitchenAfter.contains("[Measure backsplash]("), kitchenAfter)
        app.buttons["nav-back-button"].tap()
        XCTAssertTrue(app.buttons["todos-filter-button"].waitForExistence(timeout: 5))

        // 4. Open Sidebar Drawer via scope title button, scope to Kitchen Remodel, confirm staying on Todos with only Kitchen visible
        let scopeTitle = app.buttons["scope-title-button"].firstMatch
        XCTAssertTrue(scopeTitle.waitForExistence(timeout: 5))
        scopeTitle.tap()
        XCTAssertTrue(app.buttons["sidebar-drawer-header"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["tree-sheet-settings-button"].exists)
        XCTAssertFalse(app.cells["sidebar-home"].exists)
        capture("Variant F Sidebar Drawer with profile footer and Settings", in: app)
        let projectsToggle = app.buttons["sidebar-disclosure-projects.md"]
        if projectsToggle.waitForExistence(timeout: 3) {
            projectsToggle.tap()
        }
        let kitchenNode = app.cells["sidebar-note-projects/kitchen.md"]
        XCTAssertTrue(scrollToFind(kitchenNode, in: app, maxSwipes: 4), app.debugDescription)
        kitchenNode.tap()
        // Stays on Todos tab, scoped to Kitchen Remodel (home.md todos are excluded)
        XCTAssertTrue(app.tabBars.buttons["Todos"].isSelected)
        XCTAssertTrue(app.buttons["todos-page-header-projects/kitchen.md"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["todos-page-header-home.md"].exists)
        capture("Variant F Todos scoped to Kitchen Remodel", in: app)

        // 5. Switch to Notes tab -> opens Kitchen Remodel root cleanly; open Tree Sheet -> Settings reachable from anywhere
        openHomeTab(app)
        XCTAssertTrue(app.textViews["Note text"].waitForExistence(timeout: 5))
        XCTAssertTrue(((app.textViews["Note text"].value as? String) ?? "").contains("Kitchen Remodel"))
        openSettings(app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        app.buttons["settings-done-button"].tap()
    }

    @MainActor
    private func audit(
        _ app: XCUIApplication,
        region: CGRect? = nil,
        types: XCUIAccessibilityAuditType = .all
    ) throws {
        let navBarFrame = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame : .zero
        let tabBarFrame = app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame : .zero
        let scopeTitleFrame = app.buttons["scope-title-button"].firstMatch.exists
            ? app.buttons["scope-title-button"].firstMatch.frame
            : .zero
        try app.performAccessibilityAudit(for: types) { issue in
            if let region, let element = issue.element, !region.intersects(element.frame) {
                return true
            }
            let isSystemToolbarDone = (issue.element?.elementType == .button || issue.element?.elementType == .staticText)
                && (issue.element?.label == "Done" || issue.element?.label == "Cancel")
                && (issue.auditType == .dynamicType
                    || issue.auditType == .sufficientElementDescription
                    || issue.auditType == .elementDetection
                    || issue.auditType == .contrast)
            let isSystemNavBarSubtitle = issue.auditType == .dynamicType
                && issue.element?.elementType == .staticText
                && !navBarFrame.isEmpty
                && issue.element.map { navBarFrame.intersects($0.frame) } == true
            let isSystemNavBarScopeTitle = issue.auditType == .contrast
                && issue.element?.elementType == .staticText
                && !scopeTitleFrame.isEmpty
                && issue.element.map { scopeTitleFrame.intersects($0.frame) } == true
            let isSystemNavBarTitleMenu = issue.auditType == .hitRegion
                && issue.element?.elementType == .button
                && !navBarFrame.isEmpty
                && issue.element.map {
                    navBarFrame.intersects($0.frame) && $0.label == app.navigationBars.firstMatch.identifier
                } == true
            let tabEdgeFadeZone = tabBarFrame.isEmpty ? .zero : tabBarFrame.insetBy(dx: 0, dy: -44)
            let isBehindFloatingTabBar = (issue.auditType == .contrast
                && !tabEdgeFadeZone.isEmpty
                && (issue.element.map { !$0.exists || tabEdgeFadeZone.intersects($0.frame) } ?? true))
                || (issue.auditType == .dynamicType
                    && !tabBarFrame.isEmpty
                    && issue.element.map { tabBarFrame.intersects($0.frame) } == true)
            let isSystemSearchField = issue.auditType == .textClipped
                && (issue.element?.elementType == .searchField
                    || issue.detailedDescription.contains("UISearchBarTextField")
                    || (issue.element == nil && issue.compactDescription == "Text clipped"))
            let isModalBackdropOCR = issue.element == nil
                && issue.compactDescription == "Potentially inaccessible text"
            let isColorEmojiContrast: Bool = {
                guard issue.auditType == .contrast,
                      issue.element?.elementType == .staticText,
                      let label = issue.element?.label,
                      !label.isEmpty
                else { return false }
                let scalars = label.unicodeScalars
                return scalars.contains { $0.properties.isEmojiPresentation }
                    && scalars.allSatisfy {
                        $0.properties.isEmojiPresentation
                            || $0.properties.isEmoji
                            || $0.value == 0xFE0F
                            || $0.value == 0x200D
                    }
            }()
            return isSystemToolbarDone || isSystemNavBarSubtitle || isSystemNavBarScopeTitle || isSystemNavBarTitleMenu || isBehindFloatingTabBar || isSystemSearchField || isModalBackdropOCR || isColorEmojiContrast
        }
    }

    @MainActor
    func testSavePersonalViewWithSuggestedName() {
        reviewSavingTaggedView(shareWithGroup: false)
    }

    @MainActor
    func testSaveSharedViewWithEditedName() {
        reviewSavingTaggedView(shareWithGroup: true)
    }

    @MainActor
    private func reviewSavingTaggedView(shareWithGroup: Bool) {
        continueAfterFailure = false
        let app = launchFilterReview()

        openSearchScreen(in: app)
        let closeKeyboard = app.buttons["close"].firstMatch
        if closeKeyboard.waitForExistence(timeout: 2) {
            let keyboardIntroduction = app.buttons["Continue"]
            if keyboardIntroduction.isHittable { keyboardIntroduction.tap() }
            closeKeyboard.tap()
        }

        let filter = app.buttons["add-filter-menu-button"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5), app.debugDescription)
        filter.tap()
        let tags = app.descendants(matching: .any)["filter-category-tags"].firstMatch
        XCTAssertTrue(tags.waitForExistence(timeout: 5), app.debugDescription)
        tags.tap()
        let homeTag = app.switches["criterion-tag-home"]
        revealFilterRow(homeTag, in: app)
        tapFilterOption(homeTag)
        app.navigationBars["Tags"].buttons.firstMatch.tap()
        app.buttons["filter-builder-done"].tap()

        let saveView = app.buttons["search-save-view-button"]
        XCTAssertTrue(saveView.waitForExistence(timeout: 5), app.debugDescription)
        saveView.tap()
        let title = app.descendants(matching: .any)["save-view-title-field"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
        capture("Save View", in: app)
        XCTAssertEqual(title.value as? String, "Tagged #home")

        let share = app.switches["save-view-share-with-group"]
        XCTAssertTrue(share.exists, app.debugDescription)
        XCTAssertFalse(app.staticTexts["Pin for everybody"].exists)
        XCTAssertFalse(app.staticTexts["Pin for me"].exists)
        XCTAssertEqual(share.label, "Share with group", app.debugDescription)
        XCTAssertEqual(share.value as? String, "0")

        if shareWithGroup {
            tapFilterOption(share)
            XCTAssertEqual(share.value as? String, "1")
            capture("Save View with sharing enabled", in: app)
            title.tap()
            title.typeText(" test")
            XCTAssertTrue((title.value as? String)?.contains(" test") == true)
            capture("Editing the suggested name", in: app)
        }

        let savedName = (title.value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let confirm = app.buttons["save-view-confirm-button"]
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()
        let savedTitle = app.textFields["view-title-field"]
        XCTAssertTrue(savedTitle.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(savedTitle.value as? String, savedName)

        if UIDevice.current.userInterfaceIdiom == .phone { app.buttons["scope-title-button"].tap() }
        let row = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'sidebar-view-' AND label BEGINSWITH %@", savedName))
        let sidebar = app.collectionViews.containing(.cell, identifier: "sidebar-section-views").firstMatch
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<4 where !row.firstMatch.isHittable { sidebar.swipeUp() }
        XCTAssertTrue(row.firstMatch.isHittable, app.debugDescription)
        XCTAssertEqual(row.count, 1)
        row.firstMatch.press(forDuration: 0.8)
        let deleteLabel = shareWithGroup ? "Delete for Everybody" : "Delete Personal View"
        XCTAssertTrue(app.buttons[deleteLabel].waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testGroupPropertiesAutoHideUsedKeys() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "calendar-showcase"
        app.launch()

        func openProperties() {
            openSettings(app)
            for identifier in ["settings-groups-row", "settings-group-row", "group-advanced-row", "group-properties-row"] {
                let row = app.buttons[identifier].firstMatch
                XCTAssertTrue(scrollToFind(row, in: app), app.debugDescription)
                row.tap()
            }
        }

        openProperties()
        capture("Group Properties before hiding a key", in: app)
        let due = app.buttons["auto-hide-suggest-due"]
        XCTAssertTrue(scrollToFind(due, in: app), app.debugDescription)
        XCTAssertEqual(due.label, "Auto-hide due")
        for key in ["date", "date-range", "role"] {
            XCTAssertTrue(scrollToFind(app.buttons["auto-hide-suggest-\(key)"], in: app), key)
        }
        for _ in 0..<4 where !due.isHittable { app.swipeDown() }
        XCTAssertTrue(due.isHittable)
        due.tap()
        let unhideDue = app.buttons["auto-hide-remove-due"]
        XCTAssertTrue(unhideDue.waitForExistence(timeout: 5))
        XCTAssertFalse(due.exists)
        capture("Due in Auto-Hide", in: app)

        app.terminate()
        app.launch()
        openProperties()
        XCTAssertTrue(unhideDue.waitForExistence(timeout: 5))
        XCTAssertFalse(due.exists)
        unhideDue.tap()
        XCTAssertTrue(scrollToFind(due, in: app))
        XCTAssertFalse(unhideDue.exists)
    }

    @MainActor
    private func assertOpenedNote(
        in app: XCUIApplication,
        containing bodyText: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let body = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", bodyText)).firstMatch
        XCTAssertTrue(
            body.waitForExistence(timeout: 5),
            "Expected the note containing ‘\(bodyText)’ to open. \(app.debugDescription)",
            file: file,
            line: line
        )
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension BlockWorkspaceWorkflowTests {
    @MainActor
    func testViewEmojiCanBeChangedAndRemoved() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let sidebar = app.buttons["scope-title-button"]
        let todos = app.cells["sidebar-view-default-todos"]
        func openTodos() {
            if isPhone {
                XCTAssertTrue(sidebar.waitForExistence(timeout: 10), app.debugDescription)
                sidebar.tap()
            }
            XCTAssertTrue(todos.waitForExistence(timeout: 10), app.debugDescription)
            todos.tap()
        }
        openTodos()
        let title = app.textFields["view-title-field"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
        capture("View before picking an emoji", in: app)

        let icon = app.buttons["view-icon-button"]
        XCTAssertTrue(icon.isHittable, app.debugDescription)
        icon.tap()
        let picker = app.navigationBars["Icon"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), app.debugDescription)
        capture("Note icon picker in a view", in: app)
        let emoji = "🛒"
        let choice = app.buttons[emoji].firstMatch
        XCTAssertTrue(choice.isHittable, app.debugDescription)
        choice.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5))
        XCTAssertEqual(icon.value as? String, emoji)
        XCTAssertEqual(title.value as? String, "Todos")
        XCTAssertFalse(app.buttons["view-save-button"].exists)
        capture("Chosen emoji on the view", in: app)

        if isPhone {
            sidebar.tap()
            XCTAssertTrue(todos.isHittable)
        }
        capture("Chosen emoji on the sidebar row", in: app)
        app.terminate()
        app.launch()
        openTodos()
        XCTAssertEqual(icon.value as? String, emoji)

        icon.tap()
        let remove = picker.buttons["Remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5), app.debugDescription)
        remove.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5))
        XCTAssertNotEqual(icon.value as? String, emoji)
        if isPhone {
            sidebar.tap()
            XCTAssertTrue(todos.isHittable)
        }
        capture("Default icon restored in the sidebar", in: app)
    }

    @MainActor
    func testInlineNotesViewEditorWorkflow() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "inline-notes-view-showcase"
        app.launch()

        let decision = app.cells["inline-view-note-work/decision.md"].firstMatch
        XCTAssertTrue(decision.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Unlinked Pages"].exists)
        XCTAssertTrue((decision.value as? String)?.contains("in-progress") == true)
        // Limit of 1 caps results at evaluation time; no expander, no header title, no Full View button.
        XCTAssertFalse(app.cells["inline-view-note-work/review.md"].exists)
        XCTAssertFalse(app.cells["inline-view-note-workshop.md"].exists)
        XCTAssertFalse(app.buttons["inline-view-notes-expand"].exists)
        XCTAssertFalse(app.buttons["inline-view-open-full-button"].exists)
        XCTAssertFalse(app.buttons["inline-view-menu-button"].exists)
        XCTAssertFalse(app.buttons["inline-view-empty-edit-button"].exists)
        XCTAssertFalse(app.staticTexts["Project Work"].exists)
        capture("Inline Notes View chromeless with capped relative results and trailing metadata", in: app)
    }

    @MainActor
    func testNoteOverflowMenuOmitsInsertInlineViewAndShowsPropertiesLabel() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "inline-notes-view-showcase"
        app.launch()

        let noteMenu = app.buttons["note-actions"].firstMatch
        XCTAssertTrue(noteMenu.waitForExistence(timeout: 15), app.debugDescription)
        noteMenu.tap()

        let propertiesButton = app.buttons["note-properties-toggle"].firstMatch
        XCTAssertTrue(propertiesButton.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(propertiesButton.label, "Properties")
        XCTAssertFalse(app.buttons["note-insert-inline-view"].exists)
        capture("Note overflow menu without Insert Inline View and static Properties label", in: app)

        // Toggle Properties open and verify the menu label stays "Properties" (never "Hide Properties").
        propertiesButton.tap()
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertTrue(noteMenu.waitForExistence(timeout: 5), app.debugDescription)
            noteMenu.tap()
            let propertiesWhileOpen = app.buttons["note-properties-toggle"].firstMatch
            XCTAssertTrue(propertiesWhileOpen.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(propertiesWhileOpen.label, "Properties")
            XCTAssertFalse(app.buttons["note-insert-inline-view"].exists)
            capture("Note overflow menu while Properties inspector is open", in: app)
        }
    }

    @MainActor
    func testInlinedTodoViewsShowcase() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "inlined-views-showcase"
        app.launch()

        let inlineView = app.descendants(matching: .any)["segmented-inline-view"].firstMatch
        XCTAssertTrue(inlineView.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.buttons["inline-view-show-more-button"].exists)
        XCTAssertFalse(app.buttons["inline-view-open-full-button"].exists)
        capture("Inline Todo Views chromeless in Note", in: app)

        // Toggle a todo checkbox live inside the embedded view and confirm it stays visible as completed.
        let checkbox = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "inline-view-checkbox-")
        ).firstMatch
        XCTAssertTrue(checkbox.waitForExistence(timeout: 5), app.debugDescription)
        checkbox.tap()
        let reopenCheckbox = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Reopen ")
        ).firstMatch
        XCTAssertTrue(reopenCheckbox.waitForExistence(timeout: 5), app.debugDescription)
        capture("Inline Todo View Checked", in: app)
    }

    @MainActor
    func testClearingNewNoteTitleLeavesNoEmptyFileBehind() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let sidebarToggle = app.buttons["scope-title-button"]
        let homeCell = app.cells["sidebar-home"].firstMatch

        func openSidebarIfCompact() {
            if isPhone {
                XCTAssertTrue(sidebarToggle.waitForExistence(timeout: 10), app.debugDescription)
                sidebarToggle.tap()
            }
            XCTAssertTrue(homeCell.waitForExistence(timeout: 10), app.debugDescription)
        }

        // 1. Start a new note, type "How abo" in the title, pause past debounce windows,
        // then clear the title and leave — no "How abo" note may remain.
        openSidebarIfCompact()
        homeCell.press(forDuration: 0.7)
        let newNoteAction = app.buttons["New Note"].firstMatch
        XCTAssertTrue(newNoteAction.waitForExistence(timeout: 5), app.debugDescription)
        newNoteAction.tap()

        let titleField = app.descendants(matching: .any)["segmented-note-title"].firstMatch
        XCTAssertTrue(titleField.waitForExistence(timeout: 8), app.debugDescription)
        titleField.tap()
        titleField.typeText("How abo")
        XCTAssertEqual(titleField.value as? String, "How abo")
        capture("New note draft with typed title How abo", in: app)

        // Wait longer than the old 350ms + 750ms debounce timers to prove single-line title typing does not prematurely commit.
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        // Delete every character from the title and close/leave back to Home.
        titleField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7))
        capture("New note draft after clearing title", in: app)

        openSidebarIfCompact()
        homeCell.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        if isPhone {
            openSidebarIfCompact()
        }

        XCTAssertFalse(
            app.staticTexts["How abo"].exists,
            "Clearing a new note's title before closing must not leave an empty 'How abo' file behind"
        )
        capture("Sidebar after leaving cleared draft — no How abo file remains", in: app)
    }

    @MainActor
    func testCompactPageHeaderShowsIconAndOpensFocusedSidebar() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Compact header sidebar focus is iPhone-specific")
        continueAfterFailure = false

        let screenshotDir = ProcessInfo.processInfo.environment["SPITI_SCREENSHOT_DIR"]
        func saveShot(_ name: String, in app: XCUIApplication) {
            capture(name, in: app)
            if let screenshotDir, !screenshotDir.isEmpty {
                let url = URL(fileURLWithPath: screenshotDir)
                    .appendingPathComponent("\(name.replacingOccurrences(of: " ", with: "-")).png")
                try? app.screenshot().pngRepresentation.write(to: url)
            }
        }

        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sidebar-showcase"
        app.launch()

        // 1. On Home (no icon configured), header shows title without an icon value.
        let headerButton = app.buttons["compact-page-header-button"].firstMatch
        XCTAssertTrue(headerButton.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(headerButton.label, "Home")
        XCTAssertEqual((headerButton.value as? String) ?? "", "")
        saveShot("iphone-home-header", in: app)

        // 2. Open Search and push a deeply nested note with an icon ("Tile samples", 🎨) onto compactNavPath.
        openSearchScreen(in: app)
        if !app.searchFields.firstMatch.exists {
            let searchTrigger = app.buttons.matching(
                NSPredicate(format: "label == 'Search'")
            ).firstMatch
            if searchTrigger.waitForExistence(timeout: 3) {
                searchTrigger.tap()
            }
        }
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 5), app.debugDescription)
        searchField.tap()
        searchField.typeText("Tile samples")
        let tileSamplesResult = app.descendants(matching: .any)["search-result-projects/project-1/tile-samples.md"].firstMatch
        XCTAssertTrue(tileSamplesResult.waitForExistence(timeout: 5), app.debugDescription)
        tileSamplesResult.tap()

        XCTAssertTrue(app.buttons["nav-back-button"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(headerButton.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(headerButton.label, "Tile samples")
        XCTAssertEqual((headerButton.value as? String) ?? "", "🎨")
        saveShot("iphone-tile-samples-header-with-icon", in: app)

        // 3. Tapping the compact header opens the existing sidebar drawer (not a separate sheet),
        // expanded, scrolled, and selected on Tile samples (even though sidebarSelection was Search).
        headerButton.tap()
        let drawer = app.descendants(matching: .any)["workspace-sidebar-drawer"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.descendants(matching: .any)["focused-subtree-sheet"].exists)
        let tileRow = drawer.cells["sidebar-note-projects/project-1/tile-samples.md"].firstMatch
        XCTAssertTrue(tileRow.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThanOrEqual(drawer.frame.minX, -1, "Sidebar drawer should slide onscreen")
        XCTAssertTrue(tileRow.isHittable, "Focused Tile samples row should be visible and hittable in sidebar")
        XCTAssertTrue(tileRow.isSelected, "Focused Tile samples row should be selected in sidebar")
        saveShot("iphone-sidebar-focused-on-tile-samples", in: app)

        // 4. Tapping the already-selected current row dismisses the drawer and preserves the page and Back stack.
        tileRow.tap()
        XCTAssertTrue(headerButton.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(headerButton.label, "Tile samples")
        XCTAssertTrue(app.buttons["nav-back-button"].exists)

        // 5. Pressing Back pops cleanly back to Search.
        app.buttons["nav-back-button"].firstMatch.tap()
        XCTAssertFalse(app.buttons["nav-back-button"].waitForExistence(timeout: 2))
    }

    @MainActor
    func testTemplatePromptCancelAndCreateFromCompactLauncher() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "templates"
        app.launch()

        let header = app.buttons["compact-page-header-button"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 15))
        func openTemplate() {
            app.buttons["scope-title-button"].firstMatch.tap()
            app.buttons["sidebar-drawer-launcher-button"].firstMatch.tap()
            let input = app.textFields["launcher-input"].firstMatch
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            input.tap()
            input.typeText(">New from Template")
            let row = app.descendants(matching: .any).matching(identifier: "launcher-row-cmd:action")
                .buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "New from Template: Planning Session")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
            row.tap()
        }

        let topic = app.textFields["template-var-field-topic"]
        let host = app.textFields["template-var-field-host"]
        let cancel = app.buttons["template-vars-cancel-button"]
        openTemplate()
        XCTAssertTrue(topic.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(host.value as? String, "Alex")
        capture("Template prompt with default", in: app)
        topic.tap()
        topic.typeText("Cancel this input")
        cancel.tap()
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertEqual(header.label, "Home")
        XCTAssertFalse(app.buttons["nav-back-button"].exists)

        openTemplate()
        XCTAssertTrue(topic.waitForExistence(timeout: 5))
        XCTAssertNotEqual(topic.value as? String, "Cancel this input")
        topic.tap()
        topic.typeText("Kitchen")
        app.buttons["template-vars-create-button"].tap()
        let back = app.buttons["nav-back-button"]
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(cancel.exists)
        capture("Rendered planning draft", in: app)
    }

    @MainActor
    func testCompactOmnibarShowsURLActionsAndOpensBuiltInBrowser() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sidebar-showcase"
        app.launch()

        let drawer = app.buttons["scope-title-button"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 15))
        func openOmnibar() -> XCUIElement {
            drawer.tap()
            app.buttons["sidebar-drawer-launcher-button"].firstMatch.tap()
            let input = app.textFields["launcher-input"].firstMatch
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            input.tap()
            return input
        }

        let invalid = openOmnibar()
        invalid.typeText("https://")
        let feedback = app.staticTexts["launcher-url-feedback"].firstMatch
        XCTAssertTrue(feedback.waitForExistence(timeout: 5), app.debugDescription)
        invalid.typeText("\n")
        XCTAssertEqual(invalid.value as? String, "https://")
        XCTAssertFalse(app.staticTexts["Open in Spiti+ Browser"].exists)
        capture("Omnibar keeps invalid address editable", in: app)
        app.buttons["Cancel"].firstMatch.tap()

        let unhandled = "spiti-ui-review-\(UUID().uuidString.lowercased())://sample"
        let first = openOmnibar()
        first.typeText(unhandled)
        let openSystem = app.staticTexts["Open with System"].firstMatch
        XCTAssertTrue(openSystem.waitForExistence(timeout: 5))
        first.typeText("\n")
        XCTAssertTrue(feedback.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(first.value as? String, unhandled)
        capture("Omnibar retains a declined URL", in: app)
        app.buttons["Cancel"].firstMatch.tap()

        let input = openOmnibar()
        input.typeText("https://example.com/")
        let openBrowser = app.staticTexts["Open in Spiti+ Browser"].firstMatch
        let external = app.staticTexts["Open Externally"].firstMatch
        let copy = app.staticTexts["Copy Link"].firstMatch
        XCTAssertTrue(openBrowser.waitForExistence(timeout: 5))
        XCTAssertTrue(external.exists)
        XCTAssertTrue(copy.exists)
        capture("Omnibar web URL actions", in: app)
        input.typeText("\n")

        let browser = app.descendants(matching: .any)["web-pane-open-browser"].firstMatch
        XCTAssertTrue(browser.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(input.exists)
        capture("Built-in browser opened from Omnibar", in: app)
    }

    @MainActor
    func testCompactLauncherDismissesCleanlyWithoutReopening() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Compact launcher sheet is iPhone-specific")
        continueAfterFailure = false

        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sidebar-showcase"
        app.launch()

        let headerButton = app.buttons["compact-page-header-button"].firstMatch
        XCTAssertTrue(headerButton.waitForExistence(timeout: 15), app.debugDescription)

        func openLauncherViaSidebar() {
            let drawerBtn = app.buttons["scope-title-button"].firstMatch
            XCTAssertTrue(drawerBtn.waitForExistence(timeout: 5), app.debugDescription)
            drawerBtn.tap()
            let launcherBtn = app.buttons["sidebar-drawer-launcher-button"].firstMatch
            XCTAssertTrue(launcherBtn.waitForExistence(timeout: 5), app.debugDescription)
            launcherBtn.tap()
            let modal = app.descendants(matching: .any)["launcher-modal"].firstMatch
            XCTAssertTrue(modal.waitForExistence(timeout: 5), app.debugDescription)
        }

        func assertLauncherStaysDismissed(_ context: String) {
            let modal = app.descendants(matching: .any)["launcher-modal"].firstMatch
            let gonePredicate = NSPredicate(format: "exists == false")
            let goneExp = expectation(for: gonePredicate, evaluatedWith: modal)
            let result = XCTWaiter.wait(for: [goneExp], timeout: 3.0)
            XCTAssertEqual(result, .completed, "Launcher did not dismiss (\(context)):\n\(app.debugDescription)")
            // Wait 1.5s to ensure the sheet does NOT slide back in!
            Thread.sleep(forTimeInterval: 1.5)
            XCTAssertFalse(modal.exists, "Launcher reopened unexpectedly after dismissal (\(context)):\n\(app.debugDescription)")
        }

        // Case 1: Open via sidebar drawer, tap Cancel.
        openLauncherViaSidebar()
        capture("iPhone Launcher open", in: app)
        let cancelBtn = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancelBtn.waitForExistence(timeout: 5), app.debugDescription)
        cancelBtn.tap()
        assertLauncherStaysDismissed("sidebar open -> Cancel")
        capture("iPhone Launcher dismissed after Cancel", in: app)

        // Case 2: Open via sidebar drawer, switch tab via switcher to Paths, tap a note.
        openLauncherViaSidebar()
        let switcher = app.buttons["launcher-view-switcher"].firstMatch
        XCTAssertTrue(switcher.waitForExistence(timeout: 5), app.debugDescription)
        switcher.tap()
        let pathsOption = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Paths")).firstMatch
        XCTAssertTrue(pathsOption.waitForExistence(timeout: 5), app.debugDescription)
        pathsOption.tap()

        let projectsRow = app.descendants(matching: .any).matching(identifier: "launcher-row-note")
            .buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Projects")).firstMatch
        XCTAssertTrue(projectsRow.waitForExistence(timeout: 5), app.debugDescription)
        projectsRow.tap()
        assertLauncherStaysDismissed("sidebar open -> Paths tab -> tap Projects")
        XCTAssertEqual(headerButton.label, "Projects")
        capture("iPhone Projects opened cleanly from Launcher", in: app)

        // Case 3: Open via sidebar drawer, switch to Commands tab, tap a command (Toggle Hidden Paths).
        openLauncherViaSidebar()
        XCTAssertTrue(switcher.waitForExistence(timeout: 5), app.debugDescription)
        switcher.tap()
        let commandsOption = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Commands")).firstMatch
        XCTAssertTrue(commandsOption.waitForExistence(timeout: 5), app.debugDescription)
        commandsOption.tap()
        let firstCmdRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'launcher-row-cmd:'")).firstMatch
        XCTAssertTrue(firstCmdRow.waitForExistence(timeout: 5), app.debugDescription)
        firstCmdRow.buttons.firstMatch.tap()
        assertLauncherStaysDismissed("sidebar open -> Commands tab -> tap command")

        // Case 4: Open via sidebar drawer, type query in search field, tap a note.
        openLauncherViaSidebar()
        let input = app.textFields["launcher-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5), app.debugDescription)
        input.tap()
        input.typeText("Tile samples")
        let tileRow = app.descendants(matching: .any).matching(identifier: "launcher-row-note")
            .buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Tile samples")).firstMatch
        XCTAssertTrue(tileRow.waitForExistence(timeout: 5), app.debugDescription)
        tileRow.tap()
        assertLauncherStaysDismissed("sidebar open -> typed query -> tap result")

        // Case 5: Pull down on note to open Launcher, tap a result.
        let topCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        let bottomCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        topCoord.press(forDuration: 0.05, thenDragTo: bottomCoord)
        let modalAfterPull = app.descendants(matching: .any)["launcher-modal"].firstMatch
        XCTAssertTrue(modalAfterPull.waitForExistence(timeout: 5), "Pull-down did not open launcher:\n\(app.debugDescription)")
        let firstRowAfterPull = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'launcher-row-'")).firstMatch
        XCTAssertTrue(firstRowAfterPull.waitForExistence(timeout: 5), app.debugDescription)
        firstRowAfterPull.buttons.firstMatch.tap()
        assertLauncherStaysDismissed("pull-down open -> tap first row")

        // Case 6: Open via sidebar drawer, swipe horizontally in TabView to change tab, tap a row.
        openLauncherViaSidebar()
        let modal = app.descendants(matching: .any)["launcher-modal"].firstMatch
        modal.swipeLeft()
        Thread.sleep(forTimeInterval: 0.5)
        let firstRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'launcher-row-'")).firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 5), app.debugDescription)
        firstRow.buttons.firstMatch.tap()
        assertLauncherStaysDismissed("sidebar open -> swipe tab -> tap first row")

        // Case 7: Open via sidebar drawer, type '>' (command mode -> hides TabView!), tap a command.
        openLauncherViaSidebar()
        let input2 = app.textFields["launcher-input"].firstMatch
        XCTAssertTrue(input2.waitForExistence(timeout: 5), app.debugDescription)
        input2.tap()
        input2.typeText(">")
        let cmdRow2 = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'launcher-row-cmd:'")).firstMatch
        XCTAssertTrue(cmdRow2.waitForExistence(timeout: 5), app.debugDescription)
        cmdRow2.buttons.firstMatch.tap()
        assertLauncherStaysDismissed("sidebar open -> '>' command mode -> tap command")

        // Case 8: Open via sidebar drawer, swipe down on sheet to interactively dismiss.
        openLauncherViaSidebar()
        let sheetTop = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        let sheetBottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92))
        sheetTop.press(forDuration: 0.05, thenDragTo: sheetBottom)
        assertLauncherStaysDismissed("sidebar open -> swipe down dismiss")

        // Case 9: Open Projects via compact header sidebar drawer, then pull down to open Launcher and tap a note.
        let headerBtn = app.buttons["compact-page-header-button"].firstMatch
        XCTAssertTrue(headerBtn.waitForExistence(timeout: 5), app.debugDescription)
        headerBtn.tap()
        let drawer = app.descendants(matching: .any)["workspace-sidebar-drawer"].firstMatch
        if drawer.waitForExistence(timeout: 3) {
            let proj = drawer.staticTexts["Projects"].firstMatch
            if proj.waitForExistence(timeout: 3) {
                proj.tap()
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        topCoord.press(forDuration: 0.05, thenDragTo: bottomCoord)
        let modalOnChild = app.descendants(matching: .any)["launcher-modal"].firstMatch
        if modalOnChild.waitForExistence(timeout: 3) {
            let anyRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'launcher-row-'")).firstMatch
            if anyRow.waitForExistence(timeout: 5) {
                anyRow.buttons.firstMatch.tap()
                assertLauncherStaysDismissed("pushed child -> pull-down -> tap row")
            }
        }
    }

    @MainActor
    func testFollowingLinkOutsidePinnedProjectRestoresWorkspaceTree() throws {
        #if !targetEnvironment(macCatalyst)
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Requires the regular-width sidebar.") }
        #endif
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "pinned-hoist-showcase"
        app.launch()

        let pinnedSpiti = app.descendants(matching: .any)["sidebar-pinned-projects/spiti.md"].firstMatch
        XCTAssertTrue(pinnedSpiti.waitForExistence(timeout: 10), app.debugDescription)
        pinnedSpiti.tap()

        let hoistHeader = app.buttons["sidebar-hoist-root-projects/spiti.md"].firstMatch
        XCTAssertTrue(hoistHeader.waitForExistence(timeout: 5))
        capture("Sidebar scoped to Spiti+", in: app)

        let link = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", "link-list-row-")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5), app.debugDescription)
        link.tap()

        assertOpenedNote(in: app, containing: "Outside the pinned projects.")

        let personalNotes = app.descendants(matching: .any)["sidebar-note-personal-notes.md"].firstMatch
        XCTAssertTrue(personalNotes.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(hoistHeader.exists)
        capture("Full workspace tree after opening Personal Notes", in: app)

        #if targetEnvironment(macCatalyst)
        app.buttons["mac-history-back"].firstMatch.tap()
        XCTAssertTrue(hoistHeader.waitForExistence(timeout: 5))
        #endif
    }

    @MainActor
    func testPinnedHoistHeaderElidedBreadcrumbsAndTopSettings() throws {
        #if !targetEnvironment(macCatalyst)
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Requires the regular-width sidebar.") }
        #endif
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "pinned-hoist-showcase"
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_DEV_ISOLATION"] = "1"
        app.launch()

        let screenshotDir = ProcessInfo.processInfo.environment["SPITI_SCREENSHOT_DIR"]
        func saveShot(_ name: String) {
            let shot = app.screenshot()
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            if let screenshotDir, !screenshotDir.isEmpty {
                let url = URL(fileURLWithPath: screenshotDir).appendingPathComponent("\(name).png")
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? shot.pngRepresentation.write(to: url)
            }
        }

        // Bottom footer search/launcher buttons must be removed; top Settings button must exist.
        let settingsBtn = app.buttons["sidebar-settings-button"].firstMatch
        XCTAssertTrue(settingsBtn.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.buttons["sidebar-footer-search-button"].exists)
        XCTAssertFalse(app.buttons["sidebar-footer-launcher-button"].exists)

        // Click pinned Spiti+ to hoist it.
        let pinnedSpiti = app.descendants(matching: .any)["sidebar-pinned-projects/spiti.md"].firstMatch
        XCTAssertTrue(pinnedSpiti.waitForExistence(timeout: 10), app.debugDescription)
        pinnedSpiti.tap()

        // Hoisted sidebar root header must show Spiti+ (no Home > Projects > crumbs).
        let hoistHeader = app.buttons["sidebar-hoist-root-projects/spiti.md"].firstMatch
        XCTAssertTrue(hoistHeader.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["sidebar-hoist-crumb-home"].exists)
        XCTAssertFalse(app.buttons["sidebar-hoist-crumb-projects.md"].exists)
        Thread.sleep(forTimeInterval: 0.4)
        saveShot("01-hoisted-pin")

        let workRow = app.descendants(matching: .any)["sidebar-note-projects/spiti/work.md"].firstMatch
        XCTAssertTrue(workRow.waitForExistence(timeout: 10), app.debugDescription)
        workRow.tap()

        let editorRow = app.descendants(matching: .any)["sidebar-note-projects/spiti/work/editor.md"].firstMatch
        XCTAssertTrue(editorRow.waitForExistence(timeout: 5), app.debugDescription)
        editorRow.tap()

        let docRow = app.descendants(matching: .any)["sidebar-note-projects/spiti/work/editor/mac-editor-toolbar.md"].firstMatch
        XCTAssertTrue(docRow.waitForExistence(timeout: 5), app.debugDescription)
        docRow.tap()

        let editor = app.textViews.matching(
            NSPredicate(format: "value CONTAINS %@", "Configurable editor toolbar notes for Mac Catalyst verification.")
        ).firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(hoistHeader.exists)
        saveShot("02-hoisted-descendant")

        settingsBtn.tap()
        let settingsGroups = app.buttons["settings-groups-row"].firstMatch
        XCTAssertTrue(settingsGroups.waitForExistence(timeout: 5), app.debugDescription)
        saveShot("03-settings-opened")
    }
}

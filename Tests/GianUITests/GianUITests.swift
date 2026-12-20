import XCTest

/// UI tests launch the app with the explicit `-previewScript` argument, which
/// selects the fictional PreviewGianClientService. Production bootstrap never
/// consults this; there is no silent preview fallback.
@MainActor
final class GianUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Run on an unfolded Duo in portrait with the software keyboard enabled.
    func testExpandedPortraitComposerKeepsKeyboardAndDraft() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chat"]
        app.launch()
        XCTAssertGreaterThan(app.windows.firstMatch.frame.width, 600, "Run this test with the Duo unfolded")

        let field = app.textFields["Message"]
        let message = field.waitForExistence(timeout: 30) ? field : app.textViews["Message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        message.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "The composer should show the software keyboard")
        message.typeText("Fictional draft")
        XCTAssertTrue(app.keyboards.firstMatch.exists, "The keyboard should remain visible while editing")
        let typed = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        XCTAssertTrue((typed.value as? String ?? "").contains("Fictional draft"))
    }

    /// Run on an expanded display (an unfolded Duo, or an iPad). Rotating to
    /// landscape — even mid-typing, keyboard up — brings the list in beside the
    /// conversation.
    func testRotatingExpandedPortraitToLandscapeShowsTheListBesideTheChat() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady", "-previewDestination", "chat"]
        app.launch()
        XCTAssertGreaterThan(app.windows.firstMatch.frame.width, 600, "Run this test on an expanded display")
        let message = app.textFields["Message"]
        XCTAssertTrue(message.waitForExistence(timeout: 30))
        let listRow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Old quiet")).firstMatch
        XCTAssertFalse(listRow.exists && listRow.isHittable, "Expanded portrait shows the conversation full page")
        message.tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        let beside = expectation(for: NSPredicate(format: "exists == true AND hittable == true"), evaluatedWith: listRow)
        wait(for: [beside], timeout: 10)
        XCTAssertTrue(app.textFields["Message"].exists, "The conversation stays open beside the list")
        XCUIDevice.shared.orientation = .portrait
    }

    func testExpandedPortraitUsesFullPageConversationNavigation() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady", "-previewHostName"]
        app.launch()
        XCTAssertGreaterThan(app.windows.firstMatch.frame.width, 600, "Run this test with the Duo unfolded")
        let host = app.buttons["Work Gian, Online"]
        XCTAssertTrue(host.waitForExistence(timeout: 30))
        let search = app.buttons["Search conversations"]
        let options = app.buttons["List options"]
        let newChat = app.buttons["Start a new chat"]
        let settings = app.buttons["Settings"]
        XCTAssertTrue(search.exists && options.exists && newChat.exists && settings.exists)
        // The Host title on the leading edge; list and global actions after it.
        let width = app.windows.firstMatch.frame.width
        XCTAssertLessThan(host.frame.minX, width / 4)
        XCTAssertGreaterThan(search.frame.minX, host.frame.maxX)
        XCTAssertGreaterThan(options.frame.minX, host.frame.maxX)
        XCTAssertGreaterThan(newChat.frame.minX, host.frame.maxX)
        XCTAssertGreaterThan(settings.frame.minX, host.frame.maxX)
        XCTAssertFalse(app.textFields["Message"].exists, "The directory should use the whole page")
        let conversation = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Mooring notes")).firstMatch
        XCTAssertTrue(conversation.waitForExistence(timeout: 10))
        conversation.tap()
        XCTAssertTrue(app.textFields["Message"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Show sidebar"].exists)
        let title = app.descendants(matching: .any)["conversation-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertLessThan(title.frame.minX, width / 4, "the title sits on the leading edge, after Back")
        XCTAssertGreaterThan(app.buttons["Start a new chat"].frame.minX, title.frame.maxX)
        XCTAssertGreaterThan(app.buttons["Settings"].frame.minX, title.frame.maxX)
        app.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(host.waitForExistence(timeout: 10))
    }

    func testSentTranslationBubbleIsRightAlignedAndContentSized() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chat", "-previewSentTranslation"]
        app.launch()
        let translated = app.staticTexts["Hello there."]
        XCTAssertTrue(translated.waitForExistence(timeout: 30))
        let original = app.staticTexts["Hello."]
        let label = app.staticTexts["sent-translation-label"]
        let box = app.descendants(matching: .any)["sent-translation"]
        let bubble = app.descendants(matching: .any).matching(identifier: "user-message-bubble")
            .containing(.staticText, identifier: "Hello.").firstMatch
        XCTAssertTrue(bubble.exists && original.exists && label.exists && box.exists)
        XCTAssertLessThan(bubble.frame.width, app.windows.firstMatch.frame.width * 0.8)
        // As on the desktop: the translation sits beneath the bubble, labelled,
        // and both hug the trailing edge.
        XCTAssertGreaterThan(box.frame.minY, bubble.frame.maxY)
        XCTAssertLessThan(label.frame.midY, box.frame.minY)
        XCTAssertLessThan(abs(box.frame.maxX - bubble.frame.maxX), 4)
        XCTAssertLessThanOrEqual(abs(label.frame.maxX - box.frame.maxX), 5)
    }

    /// As on the desktop: Send empties the composer at once and the message
    /// shows, dimmed, with "Translating" and Send original beneath it.
    func testTranslatedSendShowsThePendingMessageUntilSent() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chatTranslate", "-previewSlowTranslation"]
        app.launch()
        let pending = app.descendants(matching: .any)["pending-user-message"]
        XCTAssertTrue(pending.waitForExistence(timeout: 30))
        XCTAssertTrue(app.descendants(matching: .any)["Translating"].exists)
        let message = app.textFields["Message"].exists ? app.textFields["Message"] : app.textViews["Message"]
        XCTAssertFalse((message.value as? String ?? "").contains("amarre"), "The composer is empty while the message is on its way")
        app.buttons["Send original"].tap()
        XCTAssertTrue(pending.waitForNonExistence(timeout: 10))
    }

    /// A failed translation sends nothing; the user retries, sends the
    /// original, or takes the text back into the composer.
    func testFailedTranslationOffersTakeTextBack() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chatTranslate", "-previewFailedTranslation"]
        app.launch()
        XCTAssertTrue(app.staticTexts["The translation Agent is offline."].waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["Retry translation"].exists)
        XCTAssertTrue(app.buttons["Send original"].exists)
        app.buttons["Take text back"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["pending-user-message"].waitForNonExistence(timeout: 10))
        let restored = app.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS 'amarre'")).firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 5), "The text is back in the composer")
    }

    /// Gian's accents, Plum by default; the choice tints bubbles and status.
    func testAccentPickerDefaultsToPlumAndChanges() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady", "-previewDestination", "settings"]
        app.launch()
        let plum = app.buttons["Plum"]
        // The list builds rows as they scroll in (Appearance sits below Hosts).
        XCTAssertTrue(app.collectionViews.firstMatch.waitForExistence(timeout: 30))
        for _ in 0..<6 where !(plum.exists && plum.isHittable) { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(plum.waitForExistence(timeout: 5))
        XCTAssertTrue(plum.isSelected, "Plum is the default accent")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "accent-picker"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["Ink"].tap()
        XCTAssertTrue(app.buttons["Ink"].isSelected)
        XCTAssertFalse(plum.isSelected)
        // Leave the default for the next run (the choice persists).
        plum.tap()
        XCTAssertTrue(plum.isSelected)
    }

    func testBannerOpensItsConversationInExpandedPortrait() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chatWithBanner"]
        app.launch()
        XCTAssertGreaterThan(app.windows.firstMatch.frame.width, 600, "Run this test with the Duo unfolded")

        let banner = app.buttons["transient-banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 30))
        // Once it has slid in.
        let settled = expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: banner)
        wait(for: [settled], timeout: 3)
        banner.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)).tap()
        let target = app.descendants(matching: .any).matching(identifier: "conversation-title").matching(
            NSPredicate(format: "label == %@", "Night watch")
        ).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 10), "The banner should open its own conversation. \(app.debugDescription)")
    }

    func testSwipingTheBannerUpDismissesItInPlace() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chatWithBanner"]
        app.launch()
        let banner = app.buttons["transient-banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["Dismiss notification"].exists, "no close button: a swipe up dismisses")
        XCTAssertTrue(banner.label.contains("Turn complete"))
        banner.swipeUp()
        XCTAssertTrue(banner.waitForNonExistence(timeout: 3))
        let title = app.descendants(matching: .any).matching(identifier: "conversation-title").matching(
            NSPredicate(format: "label == %@", "Mooring notes")
        ).firstMatch
        XCTAssertTrue(title.exists, "Dismissing the banner should not navigate")
    }

    func testKeyboardKeepsLatestMessageVisibleAndSendDismissesIt() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chatLong"]
        app.launch()
        let message = app.textFields["Message"]
        XCTAssertTrue(message.waitForExistence(timeout: 30))
        let latest = app.staticTexts["Preview message 30"]
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        message.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "Keyboard did not remain visible. \(app.debugDescription)")
        XCTAssertTrue(latest.isHittable, "The latest message must stay visible above the keyboard")
        XCTAssertLessThanOrEqual(latest.frame.maxY, message.frame.minY, "The composer must not cover the latest message")
        message.typeText("Fictional draft")
        app.buttons["Send"].tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "Sending should dismiss the keyboard")
    }

    /// Like a messaging app: tapping the field while reading older messages
    /// jumps to the newest one, which then sits just above the keyboard.
    func testFocusingTheComposerJumpsToTheLatestMessage() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chatLong"]
        app.launch()
        let message = app.textFields["Message"]
        XCTAssertTrue(message.waitForExistence(timeout: 30))
        let latest = app.staticTexts["Preview message 30"]
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        let transcript = app.scrollViews["transcript"]
        for _ in 0..<3 { transcript.swipeDown() }
        XCTAssertFalse(latest.isHittable, "Reading older messages first")
        message.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertTrue(latest.isHittable, "Focusing should jump to the latest message. \(app.debugDescription)")
        XCTAssertLessThanOrEqual(latest.frame.maxY, message.frame.minY + 1, "The latest message sits above the composer")
        XCTAssertGreaterThan(latest.frame.maxY, message.frame.minY - 140, "…right above it, not somewhere higher up")
        do { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "focus-latest"; shot.lifetime = .keepAlways; add(shot) }
    }

    /// The same with long replies of uneven height (lazily laid out), read
    /// from far up: the jump must leave where the reader was. (This lazy
    /// list's newest rows are often missing from the accessibility snapshot,
    /// so the screenshot shows where it landed.)
    func testFocusingTheComposerJumpsToTheLatestOfLongReplies() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chatLongReplies"]
        app.launch()
        let message = app.textFields["Message"]
        XCTAssertTrue(message.waitForExistence(timeout: 30))
        sleep(3)
        let transcript = app.scrollViews["transcript"]
        for _ in 0..<8 { transcript.swipeDown(velocity: .fast) }
        let early = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Reply 4.'")).firstMatch
        XCTAssertTrue(early.waitForExistence(timeout: 5) && early.isHittable, "Reading older replies first. \(app.debugDescription)")
        message.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        do { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "focus-latest-long"; shot.lifetime = .keepAlways; add(shot) }
        // Before the fix the screen stayed on these older replies.
        XCTAssertFalse(early.exists && early.isHittable, "Focusing should leave the older replies")
        XCTAssertFalse(app.buttons["Jump to latest"].exists)
    }

    /// Like a messaging app: dragging the messages while typing puts the
    /// keyboard away, and the draft stays.
    func testDraggingTheMessagesHidesTheKeyboard() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chatLong"]
        app.launch()
        let message = app.textFields["Message"]
        XCTAssertTrue(message.waitForExistence(timeout: 30))
        message.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        message.typeText("Half a thought")
        // A short drag down on the messages, well above the keyboard.
        let transcript = app.scrollViews["transcript"]
        let start = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.25))
        start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 120)), withVelocity: .slow, thenHoldForDuration: 0)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 3), "Dragging the messages should hide the keyboard")
        XCTAssertEqual(message.value as? String, "Half a thought", "The draft stays")
    }

    func testRunningConversationQueuesAndCanSendQueueNow() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chat", "-previewQueue"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Fictional queued message"].waitForExistence(timeout: 30))
        let message = app.textFields["Message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        message.tap()
        message.typeText("Second fictional message")
        app.buttons["Send"].tap()
        XCTAssertTrue(app.staticTexts["Second fictional message"].waitForExistence(timeout: 10))
        app.buttons["Send queue now"].tap()
        let confirm = app.buttons["Send now"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Second fictional message"].waitForNonExistence(timeout: 10))
    }

    func testFocusingComposerReturnsFromHistoryToLatest() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chatLong"]
        app.launch()
        let latest = app.staticTexts["Preview message 30"]
        XCTAssertTrue(latest.waitForExistence(timeout: 30))
        let history = app.scrollViews.firstMatch
        history.swipeDown()
        history.swipeDown()
        XCTAssertFalse(latest.isHittable, "The user should be reading earlier messages")
        let message = app.textFields["Message"]
        message.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(latest.waitForExistence(timeout: 5))
        XCTAssertTrue(latest.isHittable, "Focusing the composer should return to the latest message")
    }

    func testStreamingDoesNotPullReaderOutOfHistory() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chatLongStream"]
        app.launch()
        let latest = app.staticTexts["Preview message 30"]
        XCTAssertTrue(latest.waitForExistence(timeout: 30))
        let history = app.scrollViews.firstMatch
        history.swipeDown()
        history.swipeDown()
        let jump = app.buttons["Jump to latest"]
        XCTAssertTrue(jump.waitForExistence(timeout: 5))
        sleep(2)
        XCTAssertTrue(jump.exists, "Streaming updates should not force the reader to the bottom")
        XCTAssertFalse(latest.isHittable)
        jump.tap()
        XCTAssertTrue(jump.waitForNonExistence(timeout: 5))
    }

    func testHistoryPositionSurvivesRotation() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chatLong"]
        app.launch()
        let latest = app.staticTexts["Preview message 30"]
        XCTAssertTrue(latest.waitForExistence(timeout: 30))
        let history = app.scrollViews.firstMatch
        history.swipeDown()
        history.swipeDown()
        XCTAssertTrue(app.buttons["Jump to latest"].waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["Jump to latest"].waitForExistence(timeout: 5), "Rotation should preserve the reading position")
        XCTAssertFalse(latest.isHittable)
        XCUIDevice.shared.orientation = .portrait
    }

    func testKeyboardKeepsFocusWhileMessagesStream() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chatStream"]
        app.launch()
        let message = app.textFields["Message"]
        XCTAssertTrue(message.waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["Hide sidebar"].exists, "The sidebar should not cover the composer. \(app.debugDescription)")
        message.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "The keyboard should open while updates arrive. \(app.debugDescription)")
        message.typeText("Draft during updates")
        XCTAssertTrue(keyboard.exists, "Streaming updates should not dismiss the keyboard")
        let typed = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        XCTAssertTrue((typed.value as? String ?? "").contains("Draft during updates"))
    }

    /// The chat title opens the conversation's details; Files browses its
    /// workspace into a file; Rename changes the title.
    func testConversationDetailsFilesAndRename() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady", "-previewDestination", "chat"]
        app.launch()
        let title = app.buttons["conversation-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        title.tap()
        let files = app.buttons["Files"]
        XCTAssertTrue(files.waitForExistence(timeout: 5), "The details panel should offer Files. \(app.debugDescription)")
        XCTAssertTrue(app.staticTexts["Agent"].exists)
        do { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "details-panel"; shot.lifetime = .keepAlways; add(shot) }
        files.tap()
        let sources = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Sources'")).firstMatch
        XCTAssertTrue(sources.waitForExistence(timeout: 10), "The workspace's folders should list")
        sources.tap()
        let file = app.buttons.matching(NSPredicate(format: "label CONTAINS 'MooringLine.swift'")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        do { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "files-folder"; shot.lifetime = .keepAlways; add(shot) }
        file.tap()
        let text = app.descendants(matching: .any)["file-reference-text"]
        XCTAssertTrue(text.waitForExistence(timeout: 10), "The file should open")
        do { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "file-viewer"; shot.lifetime = .keepAlways; add(shot) }
        app.buttons["Done"].tap()

        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        app.buttons["Rename…"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        if let current = field.value as? String, !current.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        field.typeText("Renamed in test")
        app.alerts.buttons["Rename"].tap()
        let renamed = app.descendants(matching: .any).matching(identifier: "conversation-title")
            .matching(NSPredicate(format: "label CONTAINS 'Renamed in test'")).firstMatch
        XCTAssertTrue(renamed.waitForExistence(timeout: 10), "The title should change")
    }

    /// Share to Gian from Photos: the extension saves the photo, and Gian
    /// opens it as a new chat's draft. Drives Photos, so it runs only when
    /// asked (TEST_RUNNER_GIAN_SHARE_CHECK=1).
    func testSharingAPhotoOpensANewChatDraft() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GIAN_SHARE_CHECK"] == "1", "Set TEST_RUNNER_GIAN_SHARE_CHECK=1")
        XCUIDevice.shared.orientation = .portrait
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        XCTAssertTrue(photos.images.firstMatch.waitForExistence(timeout: 20), "Photos should show its library. \(photos.debugDescription)")
        sleep(2)
        // A fresh simulator's Photos first shows What's New.
        if photos.buttons["Continue"].exists { photos.buttons["Continue"].tap(); sleep(1) }
        // Photos' grid images report themselves as not hittable; tap the first one's middle.
        // (Photos may reopen on the photo a previous run left open.)
        let share = photos.buttons["Share"]
        if !share.exists {
            let first = photos.images.firstMatch.frame
            photos.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: first.midX, dy: first.midY)).tap()
        }
        if !share.waitForExistence(timeout: 5) {
            // A tap on an open photo hides its toolbar; another brings it back.
            photos.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(share.waitForExistence(timeout: 10), "\(photos.debugDescription)")
        share.tap()
        var gian = photos.cells.matching(NSPredicate(format: "label == 'Gian'")).firstMatch
        if !gian.waitForExistence(timeout: 10) {
            gian = photos.buttons.matching(NSPredicate(format: "label == 'Gian'")).firstMatch
        }
        XCTAssertTrue(gian.waitForExistence(timeout: 5), "Gian should be in the share sheet. \(photos.debugDescription)")
        gian.tap()
        let save = photos.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 15), "The extension should open. \(photos.debugDescription)")
        do { let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "share-sheet"; shot.lifetime = .keepAlways; add(shot) }
        save.tap()
        let done = photos.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        do { let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "share-saved"; shot.lifetime = .keepAlways; add(shot) }
        done.tap()

        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady"]
        app.launch()
        let attachment = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'Remove'")).firstMatch
        XCTAssertTrue(attachment.waitForExistence(timeout: 20), "The new chat should hold the shared photo. \(app.debugDescription)")
        do { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "share-draft"; shot.lifetime = .keepAlways; add(shot) }
    }

    /// Changes lists the repository's changed files with their line counts,
    /// switches to the last turn's, and opens a file's coloured diff.
    func testConversationChangesListAndDiff() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady", "-previewDestination", "chat"]
        app.launch()
        let title = app.buttons["conversation-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        title.tap()
        let changes = app.buttons["Changes"]
        XCTAssertTrue(changes.waitForExistence(timeout: 5), "The details panel should offer Changes")
        changes.tap()
        let test = app.buttons.matching(NSPredicate(format: "label CONTAINS 'MooringLineTests.swift'")).firstMatch
        XCTAssertTrue(test.waitForExistence(timeout: 10), "Uncommitted changes should list. \(app.debugDescription)")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '2 files'")).firstMatch.exists)
        do { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "changes-list"; shot.lifetime = .keepAlways; add(shot) }

        app.buttons["Last turn"].tap()
        XCTAssertTrue(test.waitForNonExistence(timeout: 10), "The last turn changed one file")
        let source = app.buttons.matching(NSPredicate(format: "label CONTAINS 'MooringLine.swift'")).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        source.tap()
        let added = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'static let limit = 95.0'")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 10), "The diff should show the added line")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'diff --git'")).firstMatch.exists,
                       "Git's header lines are left out")
        do { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "changes-diff"; shot.lifetime = .keepAlways; add(shot) }
        app.buttons["Done"].tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
    }

    /// An approval names what it approves (the command), and answering it
    /// leaves a line saying what was answered.
    func testApprovalShowsItsCommandAndAnswering() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady", "-previewDestination", "chat"]
        app.launch()
        let command = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'swift test --filter MooringLineTests'")).firstMatch
        XCTAssertTrue(command.waitForExistence(timeout: 30), "The approval should show its command. \(app.debugDescription)")
        app.buttons["Allow"].tap()
        let answered = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Answered'")).firstMatch
        XCTAssertTrue(answered.waitForExistence(timeout: 10), "Answering should leave an Answered line")
    }

    func testQueuedMessageCanBeEditedAndRemoved() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady",
                                "-previewDestination", "chat", "-previewQueue"]
        app.launch()
        let edit = app.buttons["Edit queued message"]
        XCTAssertTrue(edit.waitForExistence(timeout: 30))
        edit.tap()
        // A multi-line editor in a sheet, ready to type.
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "The editor should take focus")
        field.typeText(" revised")
        let edited = try XCTUnwrap(field.value as? String)
        XCTAssertTrue(edited.contains("revised"))
        app.navigationBars.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts[edited].waitForExistence(timeout: 10))
        app.buttons["Remove queued message"].tap()
        XCTAssertTrue(app.staticTexts[edited].waitForNonExistence(timeout: 10))
    }

    /// Full setup flow against the scripted preview service: server address
    /// and enrollment token (no account sign-in) → Host pairing with the
    /// one-time code → home directory with the scripted task and conversation.
    func testSetupFlowReachesHomeDirectory() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "legacyContract"]
        app.launch()

        // Server step: address and the enrollment token (no account sign-in).
        let serverField = app.textFields.firstMatch
        XCTAssertTrue(serverField.waitForExistence(timeout: 10))
        serverField.tap()
        serverField.typeText("https://remote.example.test")
        let token = app.textFields["Enrollment token"]
        token.tap()
        token.typeText("preview-enrollment-token")
        app.buttons["Continue"].tap()

        // Pairing: QR scanning by default, the one-time code a tap away.
        let enterCode = app.buttons["Enter one-time code"]
        XCTAssertTrue(enterCode.waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'GitHub'")).firstMatch.exists,
                       "There is no GitHub sign-in")
        enterCode.tap()
        let code = app.textFields["One-time code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "The code field should take focus by itself")
        // No hyphen to type; all 8 characters pair straight away.
        code.typeText("7k3mq9tx")

        // Home: scripted task group and its conversation appear; the new-chat
        // entry exists. No notification bell or inbox exists anywhere.
        XCTAssertTrue(app.buttons["Start a new chat"].waitForExistence(timeout: 15))
        let taskGroup = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Paint the harbor'")).firstMatch
        XCTAssertTrue(taskGroup.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Mooring notes"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.images["bell"].exists)
    }
}

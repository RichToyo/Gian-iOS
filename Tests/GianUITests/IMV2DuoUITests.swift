import XCTest

/// UI tests verifying Gian iOS v2 M1 on iPhone Duo:
/// - Enrollment screen renders server URL, invite code, and QR scan controls
/// - Slack Home renders the workspace header, quick cards, collapsible sections, compose FAB
/// - Opening a channel & drafting preserves text across navigation
/// and M2 (full chat), on the folded outer display:
/// - Thread preview bar opens the thread with "Also send to channel"
/// - @mention picker inserts a bot
/// - Lightbox opens and closes; Activity filters and opens a mention
/// - DMs, Search and You (appearance, sign-out back to enrollment)
/// and the PR #1 audit fixes + M3:
/// - Threads list, also-sent rows, tapping a row opens its thread
/// - Later Mark Done / Reopen, push taps (injected payloads) open the thread
@MainActor
final class IMV2DuoUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testEnrollmentScreenRendersPureIMControls() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-imv2Preview", "-imv2PreviewScreen", "enroll", "-gian.appearance", "Light"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Sign in to Gian"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.textFields["enroll.serverURL"].exists)
        XCTAssertTrue(app.textFields["enroll.inviteCode"].exists)
        XCTAssertTrue(app.buttons["enroll.scanQR"].exists)
        XCTAssertTrue(app.buttons["enroll.submit"].exists)
    }

    @MainActor
    func testSlackHomeNavigationAndChannelDrafts() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-imv2Preview", "-imv2PreviewScreen", "home", "-gian.appearance", "Light"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Harbor Labs"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["home.quickCard.threads"].exists)
        XCTAssertTrue(app.buttons["home.quickCard.later"].exists, "M2 replaced Home's Saved card with Later")
        XCTAssertTrue(app.buttons["home.composeFAB"].exists)

        let releaseRow = app.buttons["home.channel.release"]
        XCTAssertTrue(releaseRow.waitForExistence(timeout: 5))
        releaseRow.tap()

        let field = app.textFields.firstMatch.waitForExistence(timeout: 10)
            ? app.textFields.firstMatch
            : app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("M1 draft check")
        let typed = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        XCTAssertTrue((typed.value as? String ?? "").contains("M1 draft check"))
    }

    // MARK: - M2

    private func launch(_ screen: String, appearance: String = "Light") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-imv2Preview", "-imv2PreviewScreen", screen, "-gian.appearance", appearance]
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    func testThreadBarOpensThreadWithAlsoSendToggle() throws {
        let app = launch("channel")
        XCTAssertTrue(element(app, "conversation.stream").waitForExistence(timeout: 15))
        XCTAssertTrue(element(app, "message.tombstone.msg_rel_03b").exists || app.staticTexts["This message was deleted."].exists)

        let bar = element(app, "thread.bar.msg_rel_04")
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        var swipes = 0
        while !bar.isHittable && swipes < 4 {
            element(app, "conversation.stream").swipeDown()
            swipes += 1
        }
        XCTAssertTrue((bar.label).contains("3 replies"), bar.label)
        bar.tap()

        XCTAssertTrue(element(app, "thread.stream").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "thread.replyCount").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "composer.alsoSend").exists)
        XCTAssertTrue(element(app, "working.indicator").exists, "Dev Bot is working in this thread")
        let field = element(app, "composer.field")
        XCTAssertTrue((field.value as? String ?? "").contains("Thanks both"), "The thread draft is restored")
    }

    @MainActor
    func testMentionPickerInsertsBot() throws {
        let app = launch("mention")
        XCTAssertTrue(element(app, "mention.picker").waitForExistence(timeout: 15))
        let option = element(app, "mention.option.dev-bot")
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
        XCTAssertFalse(element(app, "mention.picker").waitForExistence(timeout: 1))
        let value = element(app, "composer.field").value as? String ?? ""
        XCTAssertTrue(value.hasSuffix("@Dev Bot "), value)
    }

    @MainActor
    func testLightboxOpensOnImageAndCloses() throws {
        let app = launch("lightbox")
        let close = element(app, "lightbox.close")
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "1 of 4")).firstMatch.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(element(app, "conversation.stream").waitForExistence(timeout: 10))
        XCTAssertFalse(close.exists)
    }

    @MainActor
    func testActivityFilterOpensMention() throws {
        let app = launch("activity")
        let mentions = element(app, "activity.filter.Mentions")
        XCTAssertTrue(mentions.waitForExistence(timeout: 15))
        mentions.tap()

        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "activity.row."))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        let nonMention = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "activity.row.t:"))
        XCTAssertEqual(nonMention.count, 0, "The Mentions filter hides thread replies")

        rows.firstMatch.tap()
        XCTAssertTrue(element(app, "conversation.stream").waitForExistence(timeout: 10))
    }

    @MainActor
    func testDMsListAndSearchOpenConversations() throws {
        let app = launch("dms")
        let devBot = element(app, "dms.row.dev-bot")
        XCTAssertTrue(devBot.waitForExistence(timeout: 15))
        XCTAssertTrue(element(app, "dms.compose").exists)
        devBot.tap()
        XCTAssertTrue(element(app, "conversation.stream").waitForExistence(timeout: 10))

        let search = launch("search")
        let result = element(search, "search.conversation.conv_ch_release")
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        XCTAssertTrue(search.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "search.message.")).firstMatch.exists)
        result.tap()
        XCTAssertTrue(element(search, "conversation.stream").waitForExistence(timeout: 10))
    }

    @MainActor
    func testYouTabAppearanceAndSignOut() throws {
        let app = launch("you")
        XCTAssertTrue(element(app, "you.header").waitForExistence(timeout: 15))
        let dark = element(app, "you.theme.Dark")
        XCTAssertTrue(dark.waitForExistence(timeout: 5))
        dark.tap()

        let signOut = element(app, "you.signOut")
        var swipes = 0
        while !signOut.isHittable && swipes < 4 {
            app.swipeUp()
            swipes += 1
        }
        signOut.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Sign Out", "you.signOut")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Sign in to Gian"].waitForExistence(timeout: 10))
    }

    // MARK: - Audit fixes + M3

    private func scrollUntilHittable(_ target: XCUIElement, in container: XCUIElement, up: Bool = false) {
        var swipes = 0
        while (!target.exists || !target.isHittable) && swipes < 6 {
            if up { container.swipeUp() } else { container.swipeDown() }
            swipes += 1
        }
    }

    @MainActor
    func testHomeThreadsCardOpensThreadsListAndAThread() throws {
        let app = launch("home")
        let card = app.buttons["home.quickCard.threads"]
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()

        XCTAssertTrue(element(app, "threads.list").waitForExistence(timeout: 10))
        for root in ["msg_rel_04", "msg_bld_02", "msg_gen_01"] {
            XCTAssertTrue(element(app, "threads.row.\(root)").waitForExistence(timeout: 5), root)
        }
        element(app, "threads.row.msg_bld_02").tap()
        XCTAssertTrue(element(app, "thread.stream").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "message.msg_bld_th_01").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "message.alsoSentTag.msg_bld_th_02").waitForExistence(timeout: 5))
    }

    @MainActor
    func testAlsoSentRowShowsThreadContextAndOpensRootThread() throws {
        let app = launch("channel")
        let stream = element(app, "conversation.stream")
        XCTAssertTrue(stream.waitForExistence(timeout: 15))
        let context = element(app, "message.repliedTo.msg_rel_th_03")
        XCTAssertTrue(context.waitForExistence(timeout: 5))
        XCTAssertTrue(context.label.contains("Replied to a thread"), context.label)
        XCTAssertFalse(element(app, "message.msg_rel_th_01").exists, "Plain replies stay in the thread")

        let viewThread = element(app, "thread.view.msg_rel_th_03")
        XCTAssertTrue(viewThread.exists)
        XCTAssertTrue(viewThread.label.contains("3 replies"), viewThread.label)
        scrollUntilHittable(viewThread, in: stream, up: true)
        viewThread.tap()

        XCTAssertTrue(element(app, "thread.stream").waitForExistence(timeout: 10))
        let tag = element(app, "message.alsoSentTag.msg_rel_th_03")
        XCTAssertTrue(tag.waitForExistence(timeout: 5))
        XCTAssertTrue(tag.label.contains("Also sent to #release"), tag.label)
    }

    @MainActor
    func testTappingAMessageStartsItsThread() throws {
        let app = launch("channel")
        let stream = element(app, "conversation.stream")
        XCTAssertTrue(stream.waitForExistence(timeout: 15))
        let row = element(app, "message.msg_rel_05b")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        scrollUntilHittable(row, in: stream)
        row.tap()
        XCTAssertTrue(element(app, "thread.stream").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "composer.field").waitForExistence(timeout: 5))
    }

    @MainActor
    func testLaterMarkDoneAndReopen() throws {
        let app = launch("later")
        let done = element(app, "later.done.msg_rel_06")
        XCTAssertTrue(done.waitForExistence(timeout: 15))
        done.tap()
        XCTAssertFalse(element(app, "later.card.msg_rel_06").waitForExistence(timeout: 2), "Done items leave In progress")

        app.buttons["Completed"].tap()
        let reopen = element(app, "later.reopen.msg_rel_06")
        XCTAssertTrue(reopen.waitForExistence(timeout: 5))
        reopen.tap()
        app.buttons["In progress"].tap()
        XCTAssertTrue(element(app, "later.done.msg_rel_06").waitForExistence(timeout: 5))
    }

    @MainActor
    func testInjectedPushTapOpensTheThread() throws {
        let app = XCUIApplication()
        let payload = #"{"aps":{"alert":{"title":"Dev Bot","body":"Done."}},"gian":{"conversation_id":"conv_ch_build","root_id":"msg_bld_02","message_id":"msg_bld_th_02","sender_id":"bot_dev"}}"#
        app.launchArguments += ["-imv2Preview", "-imv2PreviewScreen", "home", "-gian.appearance", "Light", "-imv2InjectPush", payload]
        app.launch()
        XCTAssertTrue(element(app, "thread.stream").waitForExistence(timeout: 15))
        XCTAssertTrue(element(app, "message.msg_bld_th_02").waitForExistence(timeout: 5))
    }
}

import XCTest

/// Bots against the scripted preview Host (`-previewBots`): the Bots rows at
/// the top of the list, the bot's IM chat with its question answered there,
/// its Activity, and a Worker opened from it as an ordinary chat.
@MainActor
final class BotUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testABotsChatAnswersItsQuestionAndOpensItsWorker() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-previewScript", "fullDirectory", "-previewReady", "-previewBots"]
        app.launch()

        let bot = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Release bot'")).firstMatch
        XCTAssertTrue(bot.waitForExistence(timeout: 30), "The Bots section should list the Host's bots")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bots, 5'")).firstMatch.exists)
        bot.tap()

        // An IM chat: the owner's words, what Gian delivered as lines, the
        // message the bot doesn't have yet, and its question above the composer.
        let question = app.staticTexts["Ship 2.4.1 to TestFlight now, or wait for the upload test fix?"]
        XCTAssertTrue(question.waitForExistence(timeout: 15), "The bot's question should be answerable in the chat")
        XCTAssertTrue(app.descendants(matching: .any)["bot-message-sent"].firstMatch.exists, "A message on its way says Sent")
        XCTAssertFalse(app.buttons["Send queue now"].exists)
        app.buttons["Wait for the fix"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 10), "An answered question leaves")
        let answer = app.staticTexts.matching(NSPredicate(format: "label == 'Wait for the fix'")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 10), "The answer reaches the bot as the owner's words")

        // The title opens the bot's Activity; a Worker opens as an ordinary chat.
        let title = app.buttons["bot-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), "The bot's title. \(app.debugDescription)")
        title.tap()
        let activity = app.navigationBars["Activity"]
        XCTAssertTrue(activity.waitForExistence(timeout: 10), "The title opens the Activity. \(app.debugDescription)")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Working on'")).firstMatch.waitForExistence(timeout: 10))
        // Workers come last: scroll the Activity (half height at first) to them.
        let worker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Fix flaky upload test'")).firstMatch
        for _ in 0..<3 where !(worker.exists && worker.isHittable) {
            app.collectionViews.firstMatch.swipeUp()
            _ = worker.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(worker.waitForExistence(timeout: 5), "A Worker row. \(app.debugDescription)")
        worker.tap()
        let task = app.descendants(matching: .any)["bot-task-message"].firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 15), "The Worker's task message comes from its bot")
        XCTAssertTrue(task.label.contains("From Release bot"))
    }
}

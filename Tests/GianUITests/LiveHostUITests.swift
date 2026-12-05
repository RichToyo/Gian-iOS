import XCTest

/// Drives the real app against the local test Gian (see build/live15/README.md):
/// server + enrollment token (admitted as a controller, no account) → one-time
/// code pairing → home → new chat with real catalog options → one message →
/// a mid-conversation `session.update`. Skipped unless a fresh enrollment
/// token and pairing code are passed:
///
///     TEST_RUNNER_GIAN_LIVE_SERVER=https://localhost:8444 \
///     TEST_RUNNER_GIAN_LIVE_ENROLLMENT_TOKEN=<from build/live15/enroll-token15.sh> \
///     TEST_RUNNER_GIAN_LIVE_PAIRING_CODE=<XXXX-XXXX from build/live15/pair-host15.sh --no-wait> \
///       xcodebuild … -only-testing:GianUITests/LiveHostUITests test
@MainActor
final class LiveHostUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testConnectsToLocalHostAndChangesConversationSettings() throws {
        let environment = ProcessInfo.processInfo.environment
        let token = try XCTUnwrap(environment["GIAN_LIVE_ENROLLMENT_TOKEN"].flatMap { $0.isEmpty ? nil : $0 },
                                  "Set TEST_RUNNER_GIAN_LIVE_ENROLLMENT_TOKEN")
        let code = try XCTUnwrap(environment["GIAN_LIVE_PAIRING_CODE"].flatMap { $0.isEmpty ? nil : $0 },
                                 "Set TEST_RUNNER_GIAN_LIVE_PAIRING_CODE")
        try connect(server: environment["GIAN_LIVE_SERVER"] ?? "https://localhost:8444", enrollmentToken: token, code: code)

        let newChat = app.buttons["Start a new chat"]
        XCTAssertTrue(newChat.waitForExistence(timeout: 60), "Pairing did not complete")
        sleep(2)
        snap("live-01-home")

        newChat.tap()
        choose(menu: "Agent", item: "Codex")
        choose(menu: "Task", item: "iOS live test")
        sleep(2)
        snap("live-02-new-chat")

        let more = app.buttons["More options"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap(); sleep(1)
        snap("live-03-new-chat-more")
        // Rows show the current values (Codex: default thinking, Ask for approval).
        for value in ["Default", "Ask for approval"] {
            XCTAssertTrue(app.buttons[value].exists, "\(value) missing for Codex")
        }
        dismissMenu()

        // An optional title, kept by the Host instead of its automatic one.
        let title = app.textFields["new-chat-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Live title check")

        // Multi-line fields surface as text views.
        let field = app.textFields["Message"]
        let message = field.waitForExistence(timeout: 5) ? field : app.textViews["Message"]
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        message.tap()
        message.typeText("ping")
        // Return inserts a line break now; Send is the button.
        app.buttons["Send"].tap()
        // Leaving New chat means the conversation was created and opened.
        let newChatTitle = app.staticTexts["New chat"]
        let deadline = Date().addingTimeInterval(45)
        while newChatTitle.exists, Date() < deadline { sleep(1) }
        XCTAssertFalse(newChatTitle.exists, "The first message did not create a conversation")

        // The created conversation opens with the first message delivered (not
        // held back by the new chat's access check).
        XCTAssertTrue(app.buttons["More options"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["ping"].waitForExistence(timeout: 30), "The first message was not delivered")
        let named = app.descendants(matching: .any).matching(identifier: "conversation-title")
            .matching(NSPredicate(format: "label CONTAINS %@", "Live title check")).firstMatch
        XCTAssertTrue(named.waitForExistence(timeout: 15), "The conversation should carry the title given at creation")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'being verified'")).firstMatch.exists,
                       "The first message was held back by the access check")
        // Change approval mid-conversation.
        sleep(3)
        snap("live-04-conversation")
        app.buttons["More options"].tap(); sleep(1)
        // The Approval row shows its current value; switch to the other one.
        let ask = app.buttons["Ask for approval"], auto = app.buttons["Approve for me"]
        let current = ask.waitForExistence(timeout: 20) ? ask : auto
        XCTAssertTrue(current.exists, "Approval missing from ⋯ in the conversation")
        let target = current == ask ? "Approve for me" : "Ask for approval"
        current.tap(); sleep(1)
        snap("live-05-approval-choices")
        let choice = app.buttons[target]
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
        sleep(3)
        app.buttons["More options"].tap(); sleep(1)
        snap("live-06-after-update")
        XCTAssertTrue(app.buttons[target].waitForExistence(timeout: 10), "Host did not confirm the approval change")
        dismissMenu()

        // Files: the workspace through file.tree, a file through file.resolve
        // and file.preview (build/live15 puts README.md in the demo workspace).
        let chatTitle = app.buttons["conversation-title"]
        XCTAssertTrue(chatTitle.waitForExistence(timeout: 10))
        chatTitle.tap()
        let files = app.buttons["Files"]
        XCTAssertTrue(files.waitForExistence(timeout: 5), "Files missing from the conversation's details")
        files.tap()
        let readme = app.buttons.matching(NSPredicate(format: "label CONTAINS 'README.md'")).firstMatch
        XCTAssertTrue(readme.waitForExistence(timeout: 20), "The workspace did not list. \(app.debugDescription)")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'notes'")).firstMatch.exists, "Folders should list")
        snap("live-07-files")
        readme.tap()
        XCTAssertTrue(app.descendants(matching: .any)["file-reference-text"].waitForExistence(timeout: 20), "The file did not open")
        snap("live-08-file")
        app.buttons["Done"].tap()

        // Rename through session.update.
        XCTAssertTrue(chatTitle.waitForExistence(timeout: 5))
        chatTitle.tap()
        app.buttons["Rename…"].tap()
        let renameField = app.alerts.textFields.firstMatch
        XCTAssertTrue(renameField.waitForExistence(timeout: 5))
        renameField.tap()
        if let current = renameField.value as? String, !current.isEmpty {
            renameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        renameField.typeText("Live renamed")
        app.alerts.buttons["Rename"].tap()
        let renamed = app.descendants(matching: .any).matching(identifier: "conversation-title")
            .matching(NSPredicate(format: "label CONTAINS 'Live renamed'")).firstMatch
        XCTAssertTrue(renamed.waitForExistence(timeout: 15), "The Host did not rename the conversation")
    }

    /// Add Host while signed in: pair the second test Host from the Hosts
    /// menu, land on it, and switch back. Needs two Hosts on the same Server
    /// and a one-time code for each:
    ///
    ///     TEST_RUNNER_GIAN_LIVE_ENROLLMENT_TOKEN=<token> \
    ///     TEST_RUNNER_GIAN_LIVE_PAIRING_CODE=<code for "Gian-iOS Test Host"> \
    ///     TEST_RUNNER_GIAN_LIVE_PAIRING_CODE_2=<code for "Gian-iOS Test Host 2"> \
    ///       xcodebuild … -only-testing:GianUITests/LiveHostUITests/testAddsASecondHost test
    func testAddsASecondHost() throws {
        let environment = ProcessInfo.processInfo.environment
        let token = try XCTUnwrap(environment["GIAN_LIVE_ENROLLMENT_TOKEN"].flatMap { $0.isEmpty ? nil : $0 },
                                  "Set TEST_RUNNER_GIAN_LIVE_ENROLLMENT_TOKEN")
        let first = try XCTUnwrap(environment["GIAN_LIVE_PAIRING_CODE"].flatMap { $0.isEmpty ? nil : $0 },
                                  "Set TEST_RUNNER_GIAN_LIVE_PAIRING_CODE")
        let second = try XCTUnwrap(environment["GIAN_LIVE_PAIRING_CODE_2"].flatMap { $0.isEmpty ? nil : $0 },
                                   "Set TEST_RUNNER_GIAN_LIVE_PAIRING_CODE_2")
        try connect(server: environment["GIAN_LIVE_SERVER"] ?? "https://localhost:8444", enrollmentToken: token, code: first)

        let hostOne = hostTitle("Gian-iOS Test Host,")
        XCTAssertTrue(hostOne.waitForExistence(timeout: 30), "First Host not current")
        sleep(3)
        snap("live-10-first-host")
        hostOne.tap()
        app.buttons["Add Host"].tap()
        let enterCode = app.buttons["Enter one-time code"]
        XCTAssertTrue(enterCode.waitForExistence(timeout: 10), "Add Host sheet missing")
        enterCode.tap()
        let codeField = app.textFields["One-time code"]
        XCTAssertTrue(codeField.waitForExistence(timeout: 10))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        codeField.typeText(second.replacingOccurrences(of: "-", with: ""))
        snap("live-11-add-host-waiting")
        XCTAssertTrue(codeField.waitForNonExistence(timeout: 60), "Second Host was not confirmed")

        let hostTwo = hostTitle("Gian-iOS Test Host 2,")
        XCTAssertTrue(hostTwo.waitForExistence(timeout: 30), "The new Host did not become current")
        // Its list loads by itself once it connects, like the first Host's.
        let notLoaded = app.staticTexts["Not loaded yet"]
        let connecting = app.staticTexts["Connecting to the Host…"]
        let deadline = Date().addingTimeInterval(30)
        while notLoaded.exists || connecting.exists, Date() < deadline { sleep(1) }
        XCTAssertFalse(notLoaded.exists || connecting.exists, "The new Host's list did not load")
        snap("live-12-second-host")
        hostTwo.tap(); sleep(1)
        snap("live-13-hosts-menu")
        let backToFirst = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Gian-iOS Test Host' AND NOT (label BEGINSWITH 'Gian-iOS Test Host 2')")).firstMatch
        XCTAssertTrue(backToFirst.waitForExistence(timeout: 5), "First Host missing from the Hosts menu")
        backToFirst.tap()
        XCTAssertTrue(hostTitle("Gian-iOS Test Host,").waitForExistence(timeout: 30), "Could not switch back")
        snap("live-14-back-to-first")
    }

    /// The connection through idle time and trips away from the app: a short
    /// trip (inside the background grace) must not reconnect at all, a long
    /// one must come back online quickly. Runs only with
    /// TEST_RUNNER_GIAN_LIVE_SOAK=1 (it takes about four minutes).
    func testConnectionThroughIdleAndTripsAway() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["GIAN_LIVE_SOAK"] == "1" else { throw XCTSkip("Set TEST_RUNNER_GIAN_LIVE_SOAK=1") }
        let token = try XCTUnwrap(environment["GIAN_LIVE_ENROLLMENT_TOKEN"].flatMap { $0.isEmpty ? nil : $0 })
        let code = try XCTUnwrap(environment["GIAN_LIVE_PAIRING_CODE"].flatMap { $0.isEmpty ? nil : $0 })
        try connect(server: environment["GIAN_LIVE_SERVER"] ?? "https://localhost:8444", enrollmentToken: token, code: code)
        let online = hostTitle("Gian-iOS Test Host 15, Online")
        XCTAssertTrue(online.waitForExistence(timeout: 30), "Not online after pairing")

        func secondsUntilOnline(limit: TimeInterval) -> TimeInterval? {
            let start = Date()
            while Date().timeIntervalSince(start) < limit {
                if online.exists { return Date().timeIntervalSince(start) }
                usleep(200_000)
            }
            return nil
        }
        // Another app in front (the Home button press doesn't background an
        // app on the Duo simulator).
        let other = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        func away(_ seconds: UInt32) {
            other.activate()
            XCTAssertTrue(other.wait(for: .runningForeground, timeout: 10))
            sleep(seconds)
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        }

        // Idle on the list.
        for _ in 0..<9 {
            sleep(10)
            XCTAssertTrue(online.exists, "Went offline while idle")
        }
        // A short trip: still connected on return.
        away(8)
        let short = secondsUntilOnline(limit: 10)
        XCTAssertNotNil(short, "Not online after a short trip away")
        XCTAssertLessThan(short ?? 99, 1.5, "A short trip away should not reconnect")
        // A long trip (past the grace): back online quickly.
        away(45)
        let long = secondsUntilOnline(limit: 30)
        XCTAssertNotNil(long, "Not online after a long trip away")
        // Short again, then idle.
        away(8)
        XCTAssertNotNil(secondsUntilOnline(limit: 10), "Not online after the second short trip")
        for _ in 0..<6 {
            sleep(10)
            XCTAssertTrue(online.exists, "Went offline while idle after the trips")
        }
        snap("live-soak-end")
    }

    /// Setup: server + enrollment token, then the Host's one-time code.
    private func connect(server: String, enrollmentToken: String, code: String) throws {
        app = XCUIApplication()
        // Sending a message would otherwise ask for notifications.
        app.launchArguments += ["-skipNotificationPrompt"]
        app.launch()
        let serverField = app.textFields.firstMatch
        XCTAssertTrue(serverField.waitForExistence(timeout: 15))
        type(server, into: serverField)
        type(enrollmentToken, into: app.textFields["Enrollment token"])
        app.buttons["Continue"].tap()
        let enterCode = app.buttons["Enter one-time code"]
        XCTAssertTrue(enterCode.waitForExistence(timeout: 60), "The server did not admit this device")
        snap("live-00-pairing")
        enterCode.tap()
        let codeField = app.textFields["One-time code"]
        XCTAssertTrue(codeField.waitForExistence(timeout: 10))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        codeField.typeText(code.replacingOccurrences(of: "-", with: ""))
        XCTAssertTrue(app.buttons["Start a new chat"].waitForExistence(timeout: 60), "Pairing did not complete")
    }

    /// Right after launch the first tap can land before the field is ready.
    private func type(_ text: String, into field: XCUIElement) {
        for _ in 0..<3 {
            field.tap()
            let focused = NSPredicate(format: "hasKeyboardFocus == true")
            if XCTWaiter.wait(for: [expectation(for: focused, evaluatedWith: field)], timeout: 3) == .completed { break }
        }
        field.typeText(text)
    }

    /// The centered Host title reads "<name>, Online|Offline".
    private func hostTitle(_ prefix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    private func choose(menu: String, item: String) {
        let button = app.buttons[menu]
        XCTAssertTrue(button.waitForExistence(timeout: 15), "\(menu) menu missing")
        button.tap()
        let choice = app.buttons[item]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "\(item) missing from \(menu)")
        choice.tap()
        sleep(1)
    }

    private func dismissMenu() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.15)).tap()
        sleep(1)
    }

    private func snap(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

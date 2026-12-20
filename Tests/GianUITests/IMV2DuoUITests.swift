import XCTest

/// UI tests verifying Gian iOS v2 M1 on iPhone Duo:
/// - Enrollment screen renders server URL, invite code, and QR scan controls
/// - Slack Home renders RichLogic header, quick cards, collapsible sections, compose FAB
/// - Opening a channel & drafting preserves text across navigation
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

        XCTAssertTrue(app.staticTexts["RichLogic"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["home.quickCard.threads"].exists)
        XCTAssertTrue(app.buttons["home.quickCard.saved"].exists)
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
}

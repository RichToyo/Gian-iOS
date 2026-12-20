import XCTest
import GianCore
@testable import Gian

/// Unit tests for Gian iOS v2 M1:
/// - Enrollment QR & URL parsing
/// - iPhone Duo adaptive layout metrics (outer cover, inner portrait, inner landscape, AX1+)
/// - Fold/unfold navigation continuity (conversation, thread, scroll anchors, drafts, snapshot)
/// - Preview fixtures integrity (pure IM, no host/admin clutter)
final class IMV2M1Tests: XCTestCase {

    // MARK: - Enrollment QR & URL Parsing

    func testEnrollmentQRParserSupportsJSONPayloads() {
        let raw = #"{"server_url":"https://im.harborlabs.example","enrollment_code":"INV-9988"}"#
        let parsed = IMV2EnrollmentQRParser.parse(raw)
        XCTAssertEqual(parsed?.serverURLString, "https://im.harborlabs.example")
        XCTAssertEqual(parsed?.inviteCode, "INV-9988")
    }

    func testEnrollmentQRParserSupportsDeepLinkAndHTTPSURLs() {
        let deep = IMV2EnrollmentQRParser.parse("gian://enroll?server=https://im.example.test&code=CODE123")
        XCTAssertEqual(deep?.serverURLString, "https://im.example.test")
        XCTAssertEqual(deep?.inviteCode, "CODE123")

        let web = IMV2EnrollmentQRParser.parse("https://im.example.test:8443/enroll?invite_code=ABCD-5678")
        XCTAssertEqual(web?.serverURLString, "https://im.example.test:8443")
        XCTAssertEqual(web?.inviteCode, "ABCD-5678")
    }

    func testEnrollmentQRParserSupportsPlainInviteCodeAndRejectsBlankOrWhitespaceText() {
        let plain = IMV2EnrollmentQRParser.parse("  JOIN-4242  ")
        XCTAssertNil(plain?.serverURLString)
        XCTAssertEqual(plain?.inviteCode, "JOIN-4242")

        XCTAssertNil(IMV2EnrollmentQRParser.parse("   "))
        XCTAssertNil(IMV2EnrollmentQRParser.parse("not a valid payload with spaces"))
    }

    func testServerURLNormalizationPrependsHTTPSAndStripsQuery() {
        let url = IMV2EnrollmentQRParser.normalizeServerURL("im.harborlabs.example/")
        XCTAssertEqual(url?.absoluteString, "https://im.harborlabs.example")

        let http = IMV2EnrollmentQRParser.normalizeServerURL("http://127.0.0.1:8080/api?foo=bar")
        XCTAssertEqual(http?.absoluteString, "http://127.0.0.1:8080/api")

        XCTAssertNil(IMV2EnrollmentQRParser.normalizeServerURL("ftp://im.example.com"))
        XCTAssertNil(IMV2EnrollmentQRParser.normalizeServerURL(""))
    }

    // MARK: - iPhone Duo Adaptive Layout Geometry

    func testOuterCoverLayoutUsesCompactVerticalRail() {
        let layout = IMV2LayoutMetrics.resolve(
            windowSize: CGSize(width: 466, height: 678),
            trailingSafeAreaInset: 84,
            isRegularWidth: false
        )
        XCTAssertEqual(layout.mode, .compactRail)
        XCTAssertTrue(layout.usesVerticalRail)
        XCTAssertFalse(layout.usesLeadingTitles)
        XCTAssertEqual(layout.panePresentation(for: .thread(rootID: "r1"), sidebarVisible: false), .compactPush)
        XCTAssertEqual(layout.panePresentation(for: .memberProfile(memberID: "b1"), sidebarVisible: false), .compactSheet)
    }

    func testInnerLandscapeLayoutUsesVerticalRailAndFullWidthThreadPage() {
        let layout = IMV2LayoutMetrics.resolve(
            windowSize: CGSize(width: 951, height: 669),
            trailingSafeAreaInset: 84,
            isRegularWidth: true
        )
        XCTAssertEqual(layout.mode, .regularLandscapeRail)
        XCTAssertTrue(layout.usesVerticalRail)
        XCTAssertTrue(layout.usesLeadingTitles)
        XCTAssertEqual(layout.effectiveWidth, 867, accuracy: 0.5)
        XCTAssertTrue(layout.canDockThreeColumns)
        // Threads are a full-width detail page with a Back button, never a 290pt inspector.
        XCTAssertEqual(layout.panePresentation(for: .thread(rootID: "r1"), sidebarVisible: true), .replaceDetail)
        XCTAssertEqual(layout.panePresentation(for: .thread(rootID: "r1"), sidebarVisible: false), .replaceDetail)
    }

    func testInnerPortraitLayoutUsesHorizontalBarsAndFullWidthThreadPage() {
        let layout = IMV2LayoutMetrics.resolve(
            windowSize: CGSize(width: 669, height: 951),
            trailingSafeAreaInset: 0,
            isRegularWidth: true
        )
        XCTAssertEqual(layout.mode, .regularPortraitHorizontal)
        XCTAssertFalse(layout.usesVerticalRail)
        XCTAssertTrue(layout.usesLeadingTitles)
        XCTAssertEqual(layout.effectiveWidth, 669, accuracy: 0.5)
        XCTAssertTrue(layout.canDockConversationAndPane)
        XCTAssertEqual(layout.panePresentation(for: .thread(rootID: "r1"), sidebarVisible: false), .replaceDetail)
        XCTAssertEqual(layout.panePresentation(for: .thread(rootID: "r1"), sidebarVisible: true), .replaceDetail)
    }

    func testAccessibilityDynamicTypeReplacesDetailInsteadOfClippingColumns() {
        let landscapeAX = IMV2LayoutMetrics.resolve(
            windowSize: CGSize(width: 951, height: 669),
            trailingSafeAreaInset: 84,
            isRegularWidth: true,
            isAccessibilityCategory: true
        )
        XCTAssertEqual(landscapeAX.threeColumnThreshold, 1080)
        XCTAssertEqual(landscapeAX.panePresentation(for: .thread(rootID: "r1"), sidebarVisible: true), .replaceDetail)

        let portraitAX = IMV2LayoutMetrics.resolve(
            windowSize: CGSize(width: 669, height: 951),
            trailingSafeAreaInset: 0,
            isRegularWidth: true,
            isAccessibilityCategory: true
        )
        XCTAssertEqual(portraitAX.twoColumnPaneThreshold, 780)
        XCTAssertEqual(portraitAX.panePresentation(for: .thread(rootID: "r1"), sidebarVisible: false), .replaceDetail)
    }

    // MARK: - Fold / Unfold Continuity & Deep Links

    @MainActor
    func testFoldUnfoldRotateCyclePreservesConversationThreadScrollAndFocus() {
        let nav = IMV2NavigationModel()
        nav.handleModeTransition(to: .compactRail, defaultConversationID: "conv_ch_release")
        nav.selectConversation("conv_ch_release", in: .compactRail)
        nav.openThread(conversationID: "conv_ch_release", rootID: "msg_rel_04")
        nav.setScrollAnchor("msg_rel_05", for: .conversation("conv_ch_release"))
        nav.setScrollAnchor("msg_rel_th_02", for: .thread(conversationID: "conv_ch_release", rootID: "msg_rel_04"))
        nav.focusTarget = .composer(conversationID: "conv_ch_release", rootID: "msg_rel_04")

        // Unfold to inner landscape -> sidebar docks, everything preserved.
        nav.handleModeTransition(to: .regularLandscapeRail, defaultConversationID: "conv_ch_release")
        XCTAssertEqual(nav.columnVisibility, .all)
        XCTAssertEqual(nav.selectedConversationID, "conv_ch_release")
        XCTAssertEqual(nav.activeThreadRootID, "msg_rel_04")
        XCTAssertEqual(nav.scrollAnchor(for: .conversation("conv_ch_release")), "msg_rel_05")
        XCTAssertEqual(nav.scrollAnchor(for: .thread(conversationID: "conv_ch_release", rootID: "msg_rel_04")), "msg_rel_th_02")
        XCTAssertEqual(nav.focusTarget, .composer(conversationID: "conv_ch_release", rootID: "msg_rel_04"))

        // Rotate to inner portrait -> drawer hides, conversation + thread + scroll + focus preserved.
        nav.handleModeTransition(to: .regularPortraitHorizontal, defaultConversationID: "conv_ch_release")
        XCTAssertEqual(nav.columnVisibility, .detailOnly)
        XCTAssertEqual(nav.selectedConversationID, "conv_ch_release")
        XCTAssertEqual(nav.activeThreadRootID, "msg_rel_04")

        // Open drawer and pick another conversation -> drawer auto-closes.
        nav.toggleSidebar(in: .regularPortraitHorizontal)
        XCTAssertEqual(nav.columnVisibility, .all)
        nav.selectConversation("conv_dm_dev", in: .regularPortraitHorizontal)
        XCTAssertEqual(nav.columnVisibility, .detailOnly)
        XCTAssertEqual(nav.selectedConversationID, "conv_dm_dev")

        // Fold back -> selection preserved.
        nav.handleModeTransition(to: .compactRail, defaultConversationID: "conv_ch_release")
        XCTAssertEqual(nav.selectedConversationID, "conv_dm_dev")
    }

    @MainActor
    func testNavigationSnapshotRoundTripsScrollAnchorsAndThreadState() throws {
        let nav = IMV2NavigationModel()
        nav.tab = .dms
        nav.openThread(conversationID: "conv_ch_release", rootID: "msg_rel_04")
        nav.setScrollAnchor("msg_rel_05", for: .conversation("conv_ch_release"))
        nav.setScrollAnchor("msg_rel_th_03", for: .thread(conversationID: "conv_ch_release", rootID: "msg_rel_04"))
        nav.focusTarget = .composer(conversationID: "conv_ch_release", rootID: "msg_rel_04")

        let data = try XCTUnwrap(nav.encodeSnapshotData())
        let restored = IMV2NavigationModel()
        restored.restoreSnapshotData(data)

        XCTAssertEqual(restored.tab, .dms)
        XCTAssertEqual(restored.selectedConversationID, "conv_ch_release")
        XCTAssertEqual(restored.activeThreadRootID, "msg_rel_04")
        XCTAssertEqual(restored.scrollAnchor(for: .conversation("conv_ch_release")), "msg_rel_05")
        XCTAssertEqual(restored.scrollAnchor(for: .thread(conversationID: "conv_ch_release", rootID: "msg_rel_04")), "msg_rel_th_03")
        XCTAssertEqual(restored.focusTarget, .composer(conversationID: "conv_ch_release", rootID: "msg_rel_04"))
    }

    func testDeepLinkParserHandlesConversationThreadAndMessage() throws {
        let url = try XCTUnwrap(URL(string: "gian://im/c/conv_ch_release?root=msg_rel_04&m=msg_rel_th_02"))
        let link = try XCTUnwrap(IMV2DeepLink(url: url))
        XCTAssertEqual(link.conversationID, "conv_ch_release")
        XCTAssertEqual(link.rootID, "msg_rel_04")
        XCTAssertEqual(link.messageID, "msg_rel_th_02")
    }

    // MARK: - Preview Fixtures & Store Binding

    @MainActor
    func testPreviewFixturesHydrateIMV2StoreWithChannelsDMsDraftsAndSavedItems() async throws {
        let store = await IMV2PreviewFixtures.makeStore(authenticated: true)
        XCTAssertTrue(store.authState.isAuthenticated)
        XCTAssertEqual(store.currentMember?.id, IMV2PreviewFixtures.meID)
        XCTAssertEqual(store.channels.count, 5)
        XCTAssertEqual(store.dms.count, 7)
        XCTAssertEqual(store.savedItems.count, 3)
        XCTAssertFalse(store.draftText(conversationID: IMV2PreviewFixtures.releaseChannelID, rootID: IMV2PreviewFixtures.releaseThreadRootID).isEmpty)
        XCTAssertGreaterThan(store.mentionMessages.count, 0)

        // Verify offline preview enrollment flow works end-to-end.
        let enrollStore = await IMV2PreviewFixtures.makeStore(authenticated: false)
        XCTAssertFalse(enrollStore.authState.isAuthenticated)
        try await enrollStore.enroll(
            serverURL: IMV2PreviewFixtures.serverURL,
            inviteCode: "DEMO-INVITE-01",
            deviceLabel: "iPhone Duo"
        )
        XCTAssertTrue(enrollStore.authState.isAuthenticated)
        await enrollStore.refreshAll()
        XCTAssertEqual(enrollStore.channels.count, 5)
    }

    func testPreviewLaunchConfigParsesArguments() {
        let disabled = IMV2PreviewLaunchConfig.fromProcessArguments(["Gian"])
        XCTAssertFalse(disabled.enabled)

        let enroll = IMV2PreviewLaunchConfig.fromProcessArguments(["Gian", "-imv2Preview", "-imv2PreviewScreen", "enroll"])
        XCTAssertTrue(enroll.enabled)
        XCTAssertEqual(enroll.screen, .enroll)

        let defaultScreen = IMV2PreviewLaunchConfig.fromProcessArguments(["Gian", "-imv2Preview"])
        XCTAssertTrue(defaultScreen.enabled)
        XCTAssertEqual(defaultScreen.screen, .home)
    }
}

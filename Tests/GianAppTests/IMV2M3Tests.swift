import UIKit
import UserNotifications
import XCTest
import GianCore
@testable import Gian

/// Unit tests for the PR #1 audit fixes (P1/P2) and M3 push: full-width thread
/// pages on the unfolded Duo, also-sent replies, the Threads list, mention
/// highlighting, image detection, composer rules, the combined store target,
/// push routing and the Notification Service preview.
final class IMV2M3Tests: XCTestCase {

    private let base = Date(timeIntervalSince1970: 1_797_673_320)

    private func msg(
        _ id: String,
        seq: Int64,
        from sender: String,
        at offset: TimeInterval = 0,
        body: String = "hi",
        rootID: String? = nil,
        alsoSend: Bool = false,
        mentions: [String] = [],
        deleted: Bool = false,
        replyCount: Int = 0,
        conversationID: String = "conv_a"
    ) -> IMV2Message {
        IMV2Message(
            id: id,
            conversationID: conversationID,
            clientMsgID: "c_\(id)",
            seq: seq,
            sender: IMV2Actor(kind: sender.hasPrefix("bot") ? .bot : .human, id: sender),
            body: body,
            rootID: rootID,
            alsoSend: alsoSend,
            mentions: mentions.map { IMV2Actor(kind: $0.hasPrefix("bot") ? .bot : .human, id: $0) },
            createdAt: base.addingTimeInterval(offset),
            deletedAt: deleted ? base.addingTimeInterval(offset + 1) : nil,
            replyCount: replyCount
        )
    }

    // MARK: P1.1 Full-width thread page

    func testEveryUnfoldedModeReplacesTheDetailForThreadsAndProfiles() {
        let landscape = IMV2LayoutMetrics.resolve(windowSize: CGSize(width: 951, height: 669), trailingSafeAreaInset: 84, isRegularWidth: true)
        let portrait = IMV2LayoutMetrics.resolve(windowSize: CGSize(width: 669, height: 951), trailingSafeAreaInset: 0, isRegularWidth: true)
        for layout in [landscape, portrait] {
            for sidebar in [true, false] {
                XCTAssertEqual(layout.panePresentation(for: .thread(rootID: "r"), sidebarVisible: sidebar), .replaceDetail, "\(layout.mode)")
                XCTAssertEqual(layout.panePresentation(for: .memberProfile(memberID: "m"), sidebarVisible: sidebar), .replaceDetail, "\(layout.mode)")
            }
        }
    }

    func testDetailPathMapsTheWholePaneStack() {
        let routes = IMV2DetailPath.routes(
            for: [.thread(rootID: "r1"), .memberProfile(memberID: "bot_dev"), .thread(rootID: "r2")],
            conversationID: "conv_a"
        )
        XCTAssertEqual(routes, [
            .thread(conversationID: "conv_a", rootID: "r1"),
            .memberProfile("bot_dev"),
            .thread(conversationID: "conv_a", rootID: "r2"),
        ])
        XCTAssertTrue(IMV2DetailPath.routes(for: [], conversationID: "conv_a").isEmpty)
    }

    @MainActor
    func testBackPopsOnePaneInsteadOfClosingAll() {
        let nav = IMV2NavigationModel()
        nav.openThread(conversationID: "conv_a", rootID: "r1")
        nav.openMemberProfile("bot_dev", in: .regularLandscapeRail)
        XCTAssertEqual(nav.paneStack.count, 2)

        nav.truncatePanes(to: 1)
        XCTAssertEqual(nav.paneStack, [.thread(rootID: "r1")])
        XCTAssertEqual(nav.selectedConversationID, "conv_a")

        nav.truncatePanes(to: 5)
        XCTAssertEqual(nav.paneStack, [.thread(rootID: "r1")], "a longer path never adds panes")

        nav.truncatePanes(to: 0)
        XCTAssertTrue(nav.paneStack.isEmpty)
        XCTAssertEqual(nav.selectedConversationID, "conv_a", "Back from a thread returns to its conversation")
    }

    // MARK: P0.6 One combined store target

    @MainActor
    func testCrossConversationThreadJumpIsOneStoreTargetChange() {
        let nav = IMV2NavigationModel()
        nav.selectConversation("conv_a")
        XCTAssertEqual(nav.storeTarget, IMV2StoreTarget(conversationID: "conv_a", rootID: nil))

        nav.openThread(conversationID: "conv_b", rootID: "r9")
        XCTAssertEqual(nav.storeTarget, IMV2StoreTarget(conversationID: "conv_b", rootID: "r9"))

        nav.popPane()
        XCTAssertEqual(nav.storeTarget, IMV2StoreTarget(conversationID: "conv_b", rootID: nil))

        nav.returnHomeCompact()
        XCTAssertEqual(nav.storeTarget, IMV2StoreTarget(conversationID: nil, rootID: nil))
    }

    // MARK: P1.2 Also-sent replies

    func testAlsoSentRepliesAreNeverGrouped() {
        let messages = [
            msg("1", seq: 1, from: "bot_dev", at: 0),
            msg("2", seq: 2, from: "bot_dev", at: 30, rootID: "1", alsoSend: true),
            msg("3", seq: 3, from: "bot_dev", at: 60),
            msg("4", seq: 4, from: "bot_dev", at: 90),
        ]
        let items = IMV2StreamBuilder.items(for: messages, readCursor: nil, currentMemberID: "mem_me")
        XCTAssertEqual(items.map(\.isGrouped), [false, false, false, true])
    }

    func testAlsoSendLabels() {
        let channel = IMV2Conversation(id: "conv_a", companyID: "cmp", kind: .channel, name: "release")
        let dm = IMV2Conversation(id: "conv_d", companyID: "cmp", kind: .dm, memberIDs: ["mem_me", "bot_dev"])
        let reply = msg("2", seq: 2, from: "bot_dev", rootID: "1", alsoSend: true)
        XCTAssertEqual(IMV2AlsoSendLogic.threadTag(for: reply, conversation: channel), "Also sent to #release")
        XCTAssertEqual(IMV2AlsoSendLogic.threadTag(for: reply, conversation: dm), "Also sent to DM")
        XCTAssertNil(IMV2AlsoSendLogic.threadTag(for: msg("3", seq: 3, from: "bot_dev", rootID: "1"), conversation: channel))

        let root = msg("1", seq: 1, from: "mem_me", body: "Staging run **finished**")
        XCTAssertEqual(IMV2AlsoSendLogic.repliedContext(root: root), "Replied to a thread: Staging run finished")
        XCTAssertEqual(IMV2AlsoSendLogic.repliedContext(root: nil), "Replied to a thread")
        XCTAssertEqual(IMV2AlsoSendLogic.repliedContext(root: msg("1", seq: 1, from: "mem_me", deleted: true)),
                       "Replied to a thread: This message was deleted.")

        XCTAssertEqual(IMV2AlsoSendLogic.viewThreadLabel(replyCount: 0), "View thread")
        XCTAssertEqual(IMV2AlsoSendLogic.viewThreadLabel(replyCount: 1), "View thread · 1 reply")
        XCTAssertEqual(IMV2AlsoSendLogic.viewThreadLabel(replyCount: 4), "View thread · 4 replies")
        XCTAssertEqual(reply.threadRootID, "1")
        XCTAssertEqual(root.threadRootID, "1")
    }

    @MainActor
    func testRowActionsOpenTheRootThreadOfAnAlsoSentReply() async {
        let store = await IMV2PreviewFixtures.makeStore()
        let nav = IMV2NavigationModel()
        let factory = IMV2RowActionsFactory(store: store, nav: nav, layoutMode: .regularLandscapeRail, threadRootID: nil,
                                            onAddReaction: { _ in }, onDelete: { _ in })
        let reply = msg("msg_rel_th_03", seq: 10, from: IMV2PreviewFixtures.meID, rootID: IMV2PreviewFixtures.releaseThreadRootID,
                        alsoSend: true, conversationID: IMV2PreviewFixtures.releaseChannelID)
        let actions = factory.actions(for: reply, opensThread: !reply.isDeleted)
        XCTAssertNotNil(actions.onOpenThread)
        actions.onOpenThread?()
        XCTAssertEqual(nav.activeThreadRootID, IMV2PreviewFixtures.releaseThreadRootID)

        let plain = msg("msg_gen_02", seq: 2, from: IMV2PreviewFixtures.mayaID, conversationID: IMV2PreviewFixtures.generalChannelID)
        factory.actions(for: plain, opensThread: true).onOpenThread?()
        XCTAssertEqual(nav.storeTarget, IMV2StoreTarget(conversationID: IMV2PreviewFixtures.generalChannelID, rootID: "msg_gen_02"),
                       "tapping a plain row starts its thread")
        XCTAssertNil(factory.actions(for: msg("x", seq: 3, from: "bot_dev", deleted: true), opensThread: false).onOpenThread)
    }

    // MARK: P1.3 Threads list

    func testThreadsInboxListsInvolvedThreadsNewestReplyFirst() {
        let me = "mem_me"
        let roots: [String: IMV2Message] = [
            "r_started": msg("r_started", seq: 1, from: me, at: 0, replyCount: 1),
            "r_replied": msg("r_replied", seq: 2, from: "bot_dev", at: 10, replyCount: 1),
            "r_mention": msg("r_mention", seq: 3, from: "bot_dev", at: 20, mentions: [me], replyCount: 1),
            "r_other": msg("r_other", seq: 4, from: "bot_dev", at: 30, replyCount: 1),
            "r_empty": msg("r_empty", seq: 5, from: me, at: 40),
        ]
        let replies: [String: [IMV2Message]] = [
            "r_started": [msg("a", seq: 10, from: "bot_dev", at: 100, rootID: "r_started")],
            "r_replied": [msg("b", seq: 11, from: me, at: 300, rootID: "r_replied")],
            "r_mention": [msg("c", seq: 12, from: "bot_dev", at: 200, rootID: "r_mention")],
            "r_other": [msg("d", seq: 13, from: "bot_dev", at: 400, rootID: "r_other")],
            "r_follow": [msg("e", seq: 14, from: "bot_dev", at: 500, rootID: "r_follow", conversationID: "conv_b")],
        ]
        let follows = ["r_follow": IMV2ThreadFollow(conversationID: "conv_b", rootID: "r_follow", memberID: me)]
        let items = IMV2ThreadsInboxBuilder.items(roots: roots, threadReplies: replies, follows: follows,
                                                  currentMemberID: me, threadUnreadCounts: ["r_mention": 2, "r_follow": -1])
        XCTAssertEqual(items.map(\.rootID), ["r_follow", "r_replied", "r_mention", "r_started"])
        XCTAssertEqual(items.first?.involvement, .followed)
        XCTAssertEqual(items.first?.conversationID, "conv_b")
        XCTAssertEqual(items.first?.unreadCount, 0)
        XCTAssertTrue(items[1].involvement.contains(.replied))
        XCTAssertTrue(items[2].involvement.contains(.mentioned))
        XCTAssertEqual(items[2].unreadCount, 2)
        XCTAssertTrue(items[3].involvement.contains(.started))
        XCTAssertTrue(IMV2ThreadsInboxBuilder.items(roots: roots, threadReplies: replies, follows: follows,
                                                    currentMemberID: nil, threadUnreadCounts: [:]).isEmpty)
    }

    @MainActor
    func testPreviewStoreHasThreadsAndTheThreadsRouteOnTheFoldedStack() async {
        let store = await IMV2PreviewFixtures.makeStore(screen: .threads)
        let roots = store.threadsInboxItems.map(\.rootID)
        XCTAssertTrue(roots.contains(IMV2PreviewFixtures.releaseThreadRootID))
        XCTAssertTrue(roots.contains(IMV2PreviewFixtures.buildThreadRootID))
        XCTAssertTrue(roots.contains(IMV2PreviewFixtures.generalThreadRootID))
        XCTAssertEqual(store.displayWorkspaceName, IMV2PreviewFixtures.workspaceName)

        let nav = IMV2NavigationModel()
        nav.showingThreads = true
        XCTAssertEqual(IMV2CompactPath.routes(nav: nav, tab: .home), [.threads])
        nav.showingLater = true
        XCTAssertFalse(nav.showingThreads, "Later and Threads are exclusive")
        nav.showingThreads = true
        nav.openThread(conversationID: "conv_a", rootID: "r1")
        XCTAssertEqual(IMV2CompactPath.routes(nav: nav, tab: .home),
                       [.threads, .conversation("conv_a"), .thread(conversationID: "conv_a", rootID: "r1")])
        IMV2CompactPath.apply([.threads], to: nav, tab: .home)
        XCTAssertTrue(nav.showingThreads)
        XCTAssertNil(nav.selectedConversationID)
    }

    @MainActor
    func testPreviewThreadPageIncludesRootAndAlsoSentRowsInTimeline() async {
        let store = await IMV2PreviewFixtures.makeStore()
        await store.selectConversation(IMV2PreviewFixtures.buildChannelID)
        let timeline = store.messagesByConversation[IMV2PreviewFixtures.buildChannelID] ?? []
        XCTAssertTrue(timeline.contains { $0.id == "msg_bld_th_02" && $0.isAlsoSentReply })
        XCTAssertFalse(timeline.contains { $0.id == "msg_bld_th_01" }, "plain replies stay in the thread")

        await store.openThread(conversationID: IMV2PreviewFixtures.buildChannelID, rootID: IMV2PreviewFixtures.buildThreadRootID)
        XCTAssertEqual(store.threadMessagesByRoot[IMV2PreviewFixtures.buildThreadRootID]?.map(\.id), ["msg_bld_th_01", "msg_bld_th_02"])
        XCTAssertEqual(store.threadRoot(conversationID: IMV2PreviewFixtures.buildChannelID, rootID: IMV2PreviewFixtures.buildThreadRootID)?.replyCount, 2)
    }

    // MARK: P2 Mentions, images, composer

    func testHighlightTokensCoverDisplayNameAndHandleLongestFirst() {
        let members = [
            "bot_dev": IMV2Member(id: "bot_dev", kind: .bot, handle: "dev-bot", displayName: "Dev Bot"),
            "mem_me": IMV2Member(id: "mem_me", kind: .human, handle: "alex", displayName: "Alex"),
            "mem_al": IMV2Member(id: "mem_al", kind: .human, handle: "Alex", displayName: "Alex"),
        ]
        let tokens = IMV2MentionLogic.highlightTokens(
            for: [IMV2Actor(kind: .bot, id: "bot_dev"), IMV2Actor(kind: .human, id: "mem_me"), IMV2Actor(kind: .human, id: "mem_al"),
                  IMV2Actor(kind: .human, id: "mem_missing")],
            membersByID: members,
            currentMemberID: "mem_me"
        )
        XCTAssertEqual(tokens.count, 3, "one @Alex for two members with that name")
        XCTAssertEqual(tokens.last?.text, "@Alex", "longest first")
        XCTAssertEqual(Set(tokens.map(\.text)), ["@Dev Bot", "@dev-bot", "@Alex"])
        XCTAssertEqual(tokens.first(where: { $0.text == "@Alex" })?.isYou, true)
        XCTAssertEqual(tokens.first(where: { $0.text == "@Dev Bot" })?.isYou, false)
    }

    func testImagesAreDetectedByExtensionWhenTheTypeIsGeneric() {
        for ext in ["png", "JPG", "jpeg", "gif", "webp", "bmp", "avif"] {
            let attachment = IMV2Attachment(id: "a", name: "shot.\(ext)", contentType: "application/octet-stream", size: 10)
            XCTAssertTrue(IMV2AttachmentKind.isImage(attachment), ext)
            XCTAssertEqual(IMV2AttachmentKind.symbol(for: attachment), "photo")
        }
        XCTAssertTrue(IMV2AttachmentKind.isImage(IMV2Attachment(id: "a", name: "blob", contentType: "image/heic", size: 1)))
        XCTAssertFalse(IMV2AttachmentKind.isImage(IMV2Attachment(id: "a", name: "notes.md", contentType: "application/octet-stream", size: 1)))
        XCTAssertFalse(IMV2AttachmentKind.isImage(IMV2Attachment(id: "a", name: "png", contentType: "text/plain", size: 1)))
    }

    func testComposerSendsTextOrUploadedFilesButNotWhileUploading() {
        let uploaded = IMV2PendingAttachment(filename: "a.png", mime: "image/png", thumbnail: nil,
                                             state: .uploaded(IMV2Attachment(id: "att", name: "a.png", contentType: "image/png", size: 1)))
        let uploading = IMV2PendingAttachment(filename: "b.png", mime: "image/png", thumbnail: nil)
        let failed = IMV2PendingAttachment(filename: "c.png", mime: "image/png", thumbnail: nil, state: .failed)
        XCTAssertFalse(IMV2ComposerRules.canSend(body: "  ", attachments: [], isEditing: false))
        XCTAssertTrue(IMV2ComposerRules.canSend(body: "hi", attachments: [], isEditing: false))
        XCTAssertTrue(IMV2ComposerRules.canSend(body: "", attachments: [uploaded], isEditing: false))
        XCTAssertFalse(IMV2ComposerRules.canSend(body: "hi", attachments: [uploaded, uploading], isEditing: false))
        XCTAssertFalse(IMV2ComposerRules.canSend(body: "", attachments: [failed], isEditing: false))
        XCTAssertFalse(IMV2ComposerRules.canSend(body: "", attachments: [uploaded], isEditing: true))
    }

    // MARK: M3 Push routing

    @MainActor
    func testPushRouteOpensTheThreadPageOrTheConversation() {
        let nav = IMV2NavigationModel()
        nav.tab = .activity
        nav.showingThreads = true
        nav.openPushRoute(IMV2PushRoute(conversationID: "conv_a", rootID: "r1", messageID: "m5"), in: .regularLandscapeRail)
        XCTAssertEqual(nav.tab, .home)
        XCTAssertFalse(nav.showingThreads)
        XCTAssertEqual(nav.storeTarget, IMV2StoreTarget(conversationID: "conv_a", rootID: "r1"))
        XCTAssertEqual(nav.scrollAnchorBySurface[.thread(conversationID: "conv_a", rootID: "r1")], "m5")

        nav.openPushRoute(IMV2PushRoute(conversationID: "conv_b", messageID: "m7"), in: .compactRail)
        XCTAssertEqual(nav.storeTarget, IMV2StoreTarget(conversationID: "conv_b", rootID: nil))
        XCTAssertEqual(nav.highlightedMessageID, "m7")
    }

    @MainActor
    func testBridgeQueuesATapUntilTheStoreIsAttachedThenRoutesIt() async {
        let bridge = IMV2PushBridge()
        let payload: [AnyHashable: Any] = ["gian": ["conversation_id": IMV2PreviewFixtures.releaseChannelID,
                                                   "root_id": IMV2PreviewFixtures.releaseThreadRootID]]
        XCTAssertTrue(bridge.handleTap(userInfo: payload))
        XCTAssertFalse(bridge.handleTap(userInfo: ["gian": ["host_id": "h1"]]), "Host notices go to PushNotifications")

        let store = await IMV2PreviewFixtures.makeStore()
        XCTAssertNil(store.pendingDeepLinkRoute)
        bridge.attach(store)
        XCTAssertEqual(store.pendingDeepLinkRoute,
                       IMV2PushRoute(conversationID: IMV2PreviewFixtures.releaseChannelID, rootID: IMV2PreviewFixtures.releaseThreadRootID))

        let route = await store.consumePendingDeepLinkRoute()
        XCTAssertEqual(route?.rootID, IMV2PreviewFixtures.releaseThreadRootID)
        XCTAssertEqual(store.deepLinkRequest?.route, route)
        XCTAssertEqual(store.selectedConversationID, IMV2PreviewFixtures.releaseChannelID)
        XCTAssertEqual(store.activeThreadRootID, IMV2PreviewFixtures.releaseThreadRootID)
        XCTAssertNotNil(store.threadMessagesByRoot[IMV2PreviewFixtures.releaseThreadRootID])
    }

    func testBannerIsHiddenOnlyForWhatIsOnScreen() {
        let conv = IMV2PushRoute(conversationID: "conv_a")
        let thread = IMV2PushRoute(conversationID: "conv_a", rootID: "r1")
        XCTAssertTrue(IMV2PushBridge.isOnScreen(conv, selectedConversationID: "conv_a", activeThreadRootID: nil))
        XCTAssertFalse(IMV2PushBridge.isOnScreen(conv, selectedConversationID: "conv_a", activeThreadRootID: "r1"))
        XCTAssertTrue(IMV2PushBridge.isOnScreen(thread, selectedConversationID: "conv_a", activeThreadRootID: "r1"))
        XCTAssertFalse(IMV2PushBridge.isOnScreen(thread, selectedConversationID: "conv_a", activeThreadRootID: nil))
        XCTAssertFalse(IMV2PushBridge.isOnScreen(conv, selectedConversationID: "conv_b", activeThreadRootID: nil))
        XCTAssertEqual(IMV2PushBridge.hex(Data([0x00, 0xAB, 0x10])), "00ab10")
    }

    @MainActor
    func testPushDirectoryHasPlaceAndMemberNames() async {
        let store = await IMV2PreviewFixtures.makeStore()
        let directory = IMV2PushBridge.directory(for: store)
        XCTAssertEqual(directory.conversations[IMV2PreviewFixtures.releaseChannelID], "#release")
        XCTAssertEqual(directory.conversations[IMV2PreviewFixtures.dmDevBotID], "Dev Bot")
        XCTAssertEqual(directory.members[IMV2PreviewFixtures.devBotID], "Dev Bot")
    }

    func testInjectedPushLaunchArgumentParses() {
        let json = #"{"gian":{"conversation_id":"conv_ch_release","root_id":"msg_rel_04"}}"#
        let userInfo = IMV2PreviewLaunchConfig.injectedPushUserInfo(["Gian", "-imv2Preview", "-imv2InjectPush", json])
        XCTAssertEqual(userInfo.flatMap(IMV2PushRoute.init(userInfo:)), IMV2PushRoute(conversationID: "conv_ch_release", rootID: "msg_rel_04"))
        XCTAssertNil(IMV2PreviewLaunchConfig.injectedPushUserInfo(["Gian", "-imv2InjectPush"]))
        XCTAssertNil(IMV2PreviewLaunchConfig.injectedPushUserInfo(["Gian", "-imv2InjectPush", "not json"]))
    }

    // MARK: M3 Notification Service preview

    func testNotificationServicePreviewForIMPushes() {
        XCTAssertNil(IMV2PushPreview.route(from: ["gian": ["host_id": "h1", "c": "…"]]), "Host notices are not IM pushes")
        XCTAssertNil(IMV2PushPreview.route(from: ["aps": ["alert": "x"]]))
        let route = IMV2PushPreview.route(from: ["gian": ["conversation_id": "conv_a", "root_id": "r1", "sender_id": "bot_dev", "message_id": " "]])
        XCTAssertEqual(route, IMV2PushPreview.Route(conversationID: "conv_a", rootID: "r1", messageID: nil, senderID: "bot_dev"))

        let directory = IMV2PushPreview.Directory(conversations: ["conv_a": "#release", "conv_d": "Dev Bot"], members: ["bot_dev": "Dev Bot"])
        let thread = IMV2PushPreview.preview(route: route!, title: "", subtitle: "", body: "Tagged **v0.8.2** in [PR #212](https://example.com)", directory: directory)
        XCTAssertEqual(thread.title, "Dev Bot")
        XCTAssertEqual(thread.subtitle, "Thread in #release")
        XCTAssertEqual(thread.body, "Tagged v0.8.2 in PR #212")
        XCTAssertEqual(thread.threadIdentifier, "imv2:conv_a:r1")

        let channel = IMV2PushPreview.preview(route: .init(conversationID: "conv_a", senderID: "bot_dev"), title: "", subtitle: "", body: "hi", directory: directory)
        XCTAssertEqual(channel.subtitle, "#release")
        XCTAssertEqual(channel.threadIdentifier, "imv2:conv_a")

        let dm = IMV2PushPreview.preview(route: .init(conversationID: "conv_d", senderID: "bot_dev"), title: "Server title", subtitle: "", body: "", directory: directory)
        XCTAssertEqual(dm.title, "Server title", "the server's alert title wins")
        XCTAssertEqual(dm.subtitle, "")
        XCTAssertEqual(dm.body, "Sent an attachment")

        let long = IMV2PushPreview.bodyPreview(String(repeating: "word ", count: 100))
        XCTAssertEqual(long.count, IMV2PushPreview.maxBodyLength)
        XCTAssertTrue(long.hasSuffix("…"))

        let content = UNMutableNotificationContent()
        content.userInfo = ["gian": ["conversation_id": "conv_a"]]
        content.body = "Hello\n\nthere"
        XCTAssertTrue(IMV2PushPreview.apply(to: content, directory: nil))
        XCTAssertEqual(content.body, "Hello there")
        XCTAssertEqual(content.title, "New message")
        XCTAssertEqual(content.categoryIdentifier, IMV2PushPreview.categoryIdentifier)
        XCTAssertEqual(content.threadIdentifier, "imv2:conv_a")
    }

    func testPushDirectoryRoundTripsThroughDefaults() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "imv2-push-test-\(UUID().uuidString)"))
        let directory = IMV2PushPreview.Directory(conversations: ["c": "#x"], members: ["m": "M"])
        IMV2PushPreview.saveDirectory(directory, to: defaults)
        XCTAssertEqual(IMV2PushPreview.loadDirectory(from: defaults), directory)
    }
}

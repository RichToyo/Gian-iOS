import UIKit
import XCTest
import GianCore
@testable import Gian

/// Unit tests for Gian iOS v2 M2 (full chat): stream grouping, thread preview
/// bar, relative times, @mentions, bot working labels, read sync, Activity,
/// attachments, one-line previews, folded navigation paths, and the offline
/// preview fixtures behind every new screen.
final class IMV2M2Tests: XCTestCase {

    private let base = Date(timeIntervalSince1970: 1_797_673_320) // Dec 2026, fixed.
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func msg(
        _ id: String,
        seq: Int64,
        from sender: String,
        at offset: TimeInterval,
        body: String = "hi",
        rootID: String? = nil,
        mentions: [String] = [],
        reactions: [IMV2Reaction] = [],
        deleted: Bool = false,
        replyCount: Int = 0,
        state: IMV2DeliveryState = .sent,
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
            mentions: mentions.map { IMV2Actor(kind: $0.hasPrefix("bot") ? .bot : .human, id: $0) },
            reactions: reactions,
            createdAt: base.addingTimeInterval(offset),
            deletedAt: deleted ? base.addingTimeInterval(offset + 1) : nil,
            replyCount: replyCount,
            deliveryState: state
        )
    }

    private func member(_ id: String, _ name: String, handle: String? = nil, bot: Bool = false, active: Bool = true) -> IMV2Member {
        IMV2Member(
            id: id,
            kind: bot ? .bot : .human,
            handle: handle ?? name.lowercased().replacingOccurrences(of: " ", with: "-"),
            displayName: name,
            status: active ? .active : .offboarded
        )
    }

    // MARK: - Stream Builder

    func testStreamGroupsSameSenderWithinFiveMinutes() {
        let items = IMV2StreamBuilder.items(
            for: [
                msg("1", seq: 1, from: "mem_a", at: 0),
                msg("2", seq: 2, from: "mem_a", at: 60),
                msg("3", seq: 3, from: "mem_a", at: 60 + 301),
                msg("4", seq: 4, from: "mem_b", at: 400),
            ],
            readCursor: nil,
            currentMemberID: "mem_me",
            calendar: utc
        )
        XCTAssertEqual(items.map(\.isGrouped), [false, true, false, false])
        XCTAssertEqual(items.map(\.showsDayHeader), [true, false, false, false])
        XCTAssertFalse(items.contains(where: \.isFirstUnread))
    }

    func testStreamNeverGroupsAcrossTombstonesOrDays() {
        let items = IMV2StreamBuilder.items(
            for: [
                msg("1", seq: 1, from: "mem_a", at: 0),
                msg("2", seq: 2, from: "mem_a", at: 30, deleted: true),
                msg("3", seq: 3, from: "mem_a", at: 60),
                msg("4", seq: 4, from: "mem_a", at: 86_400),
            ],
            readCursor: nil,
            currentMemberID: nil,
            calendar: utc
        )
        XCTAssertEqual(items.map(\.isGrouped), [false, false, false, false])
        XCTAssertEqual(items.map(\.showsDayHeader), [true, false, false, true])
    }

    func testStreamFirstUnreadSkipsOwnPendingAndDeletedAndBreaksGroup() {
        let items = IMV2StreamBuilder.items(
            for: [
                msg("1", seq: 1, from: "mem_a", at: 0),
                msg("2", seq: 2, from: "mem_me", at: 10),
                msg("3", seq: 3, from: "mem_b", at: 20, deleted: true),
                msg("p", seq: 0, from: "mem_b", at: 25, state: .sending),
                msg("4", seq: 4, from: "mem_b", at: 30),
                msg("5", seq: 5, from: "mem_b", at: 40),
            ],
            readCursor: 1,
            currentMemberID: "mem_me",
            calendar: utc
        )
        XCTAssertEqual(items.filter(\.isFirstUnread).map(\.id), ["4"])
        // The "New" line starts a new group even though Bea sent the pending one just before.
        XCTAssertFalse(items.first(where: { $0.id == "4" })!.isGrouped)
        XCTAssertTrue(items.first(where: { $0.id == "5" })!.isGrouped)

        let allRead = IMV2StreamBuilder.items(for: items.map(\.message), readCursor: 5, currentMemberID: "mem_me", calendar: utc)
        XCTAssertFalse(allRead.contains(where: \.isFirstUnread))
    }

    func testDayLabels() {
        let now = base
        XCTAssertEqual(IMV2StreamBuilder.dayLabel(for: now.addingTimeInterval(-60), now: now, calendar: Calendar.current), "Today")
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        XCTAssertEqual(IMV2StreamBuilder.dayLabel(for: yesterday, now: now), "Yesterday")
        let older = Calendar.current.date(byAdding: .day, value: -9, to: now)!
        let label = IMV2StreamBuilder.dayLabel(for: older, now: now)
        XCTAssertNotEqual(label, "Today")
        XCTAssertNotEqual(label, "Yesterday")
        XCTAssertFalse(label.isEmpty)
    }

    // MARK: - Thread Summary

    func testThreadSummaryCountsLiveRepliesAndParticipants() throws {
        let root = msg("root", seq: 1, from: "mem_a", at: 0, replyCount: 2)
        let replies = [
            msg("r1", seq: 2, from: "bot_dev", at: 10, rootID: "root"),
            msg("r2", seq: 3, from: "mem_b", at: 20, rootID: "root"),
            msg("r3", seq: 4, from: "bot_dev", at: 30, rootID: "root"),
            msg("r4", seq: 5, from: "mem_c", at: 40, rootID: "root", deleted: true),
            msg("r5", seq: 6, from: "mem_d", at: 50, rootID: "root"),
        ]
        let summary = try XCTUnwrap(IMV2ThreadSummary.make(root: root, replies: replies, unreadCount: 2))
        XCTAssertEqual(summary.replyCount, 4)
        XCTAssertEqual(summary.replyLabel, "4 replies")
        XCTAssertEqual(summary.participantIDs, ["mem_d", "bot_dev", "mem_b"])
        XCTAssertEqual(summary.lastReplyAt, base.addingTimeInterval(50))
        XCTAssertEqual(summary.unreadCount, 2)
    }

    func testThreadSummaryUsesServerCountBeforeRepliesLoadAndHidesEmptyThreads() throws {
        var root = msg("root", seq: 1, from: "mem_a", at: 0, replyCount: 1)
        root.lastReplyAt = base.addingTimeInterval(99)
        let summary = try XCTUnwrap(IMV2ThreadSummary.make(root: root, replies: [], unreadCount: -3))
        XCTAssertEqual(summary.replyLabel, "1 reply")
        XCTAssertEqual(summary.lastReplyAt, base.addingTimeInterval(99))
        XCTAssertEqual(summary.unreadCount, 0)

        XCTAssertNil(IMV2ThreadSummary.make(root: msg("x", seq: 1, from: "mem_a", at: 0), replies: [], unreadCount: 0))
    }

    // MARK: - Relative Time

    func testRelativeTimeShortForms() {
        let now = base
        XCTAssertEqual(IMV2RelativeTime.short(now.addingTimeInterval(-20), now: now), "just now")
        XCTAssertEqual(IMV2RelativeTime.short(now.addingTimeInterval(-120), now: now), "2m ago")
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        XCTAssertEqual(IMV2RelativeTime.short(yesterday, now: now), "Yesterday")
        let threeHours = now.addingTimeInterval(-3 * 3600)
        if Calendar.current.isDate(threeHours, inSameDayAs: now) {
            XCTAssertEqual(IMV2RelativeTime.short(threeHours, now: now), "3h ago")
        }
    }

    // MARK: - Mentions

    func testMentionActiveQuery() {
        XCTAssertEqual(IMV2MentionLogic.activeQuery(in: "@"), "")
        XCTAssertEqual(IMV2MentionLogic.activeQuery(in: "ping @de"), "de")
        XCTAssertNil(IMV2MentionLogic.activeQuery(in: "mail me at a@b"))
        XCTAssertNil(IMV2MentionLogic.activeQuery(in: "@Dev Bot can you"))
        XCTAssertNil(IMV2MentionLogic.activeQuery(in: "no mention"))
        XCTAssertNil(IMV2MentionLogic.activeQuery(in: "@" + String(repeating: "x", count: 33)))
    }

    func testMentionCandidatesBotsFirstThenConversationMembers() {
        let members = [
            member("mem_me", "Alex"),
            member("mem_dana", "Dana"),
            member("mem_devi", "Devi Rao", handle: "devi"),
            member("bot_dev", "Dev Bot", handle: "dev", bot: true),
            member("bot_old", "Deploy Bot", bot: true, active: false),
            member("mem_zed", "Zed"),
        ]
        let all = IMV2MentionLogic.candidates(query: "", members: members, conversationMemberIDs: ["mem_zed"], currentMemberID: "mem_me")
        XCTAssertEqual(all.map(\.id), ["bot_dev", "mem_zed", "mem_dana", "mem_devi"])

        let de = IMV2MentionLogic.candidates(query: "De", members: members, conversationMemberIDs: [], currentMemberID: "mem_me")
        XCTAssertEqual(de.map(\.id), ["bot_dev", "mem_devi"])

        let rao = IMV2MentionLogic.candidates(query: "rao", members: members, conversationMemberIDs: [], currentMemberID: "mem_me")
        XCTAssertEqual(rao.map(\.id), ["mem_devi"])

        XCTAssertEqual(IMV2MentionLogic.candidates(query: "", members: members, conversationMemberIDs: [], currentMemberID: nil, limit: 2).count, 2)
    }

    func testMentionInsertReplacesTrailingQuery() {
        let bot = member("bot_dev", "Dev Bot", bot: true)
        XCTAssertEqual(IMV2MentionLogic.insert(bot, into: "ping @de"), "ping @Dev Bot ")
        XCTAssertEqual(IMV2MentionLogic.insert(bot, into: "@"), "@Dev Bot ")
        XCTAssertEqual(IMV2MentionLogic.insert(bot, into: "hello"), "hello @Dev Bot ")
        XCTAssertEqual(IMV2MentionLogic.insert(bot, into: ""), "@Dev Bot ")
    }

    func testResolveMentionsPrefersLongestNameAndWordBoundaries() {
        let members = [
            member("mem_dev", "Dev", handle: "devp"),
            member("bot_dev", "Dev Bot", handle: "devbot", bot: true),
            member("mem_maya", "Maya"),
            member("mem_gone", "Gone", active: false),
        ]
        let actors = IMV2MentionLogic.resolveMentions(
            in: "@Maya and @Dev Bot, then @dev again; also @Mayan, @Gone and @maya.",
            members: members
        )
        XCTAssertEqual(actors, [
            IMV2Actor(kind: .human, id: "mem_maya"),
            IMV2Actor(kind: .bot, id: "bot_dev"),
            IMV2Actor(kind: .human, id: "mem_dev"),
        ])
        XCTAssertEqual(IMV2MentionLogic.resolveMentions(in: "email a@devbot.example", members: members), [])
        XCTAssertEqual(IMV2MentionLogic.resolveMentions(in: "cc @devbot", members: members), [IMV2Actor(kind: .bot, id: "bot_dev")])
        XCTAssertEqual(IMV2MentionLogic.mentionRanges(of: "@Dev", in: "@Dev Bot @Devon @Dev").count, 2)
    }

    // MARK: - Working Indicator

    func testWorkingIndicatorsFilterBySurfaceAndExpiry() {
        let now = base
        let all = [
            IMV2WorkingIndicator(conversationID: "c", actorID: "bot_b", phase: .working, updatedAt: now.addingTimeInterval(-5)),
            IMV2WorkingIndicator(conversationID: "c", actorID: "bot_a", phase: .thinking, updatedAt: now.addingTimeInterval(-10)),
            IMV2WorkingIndicator(conversationID: "c", actorID: "bot_t", rootID: "root", phase: .working, label: "Running tests", updatedAt: now),
            IMV2WorkingIndicator(conversationID: "c", actorID: "bot_x", phase: .working, updatedAt: now.addingTimeInterval(-100), expiresAt: now.addingTimeInterval(-1)),
            IMV2WorkingIndicator(conversationID: "c", actorID: "bot_i", phase: .idle, updatedAt: now),
        ]
        XCTAssertEqual(IMV2WorkingLogic.indicators(all, rootID: nil, now: now).map(\.actorID), ["bot_a", "bot_b"])
        XCTAssertEqual(IMV2WorkingLogic.indicators(all, rootID: "root", now: now).map(\.actorID), ["bot_t"])
    }

    func testWorkingLabels() {
        let names = ["bot_a": "Dev Bot", "bot_b": "Review", "bot_c": "Scribe"]
        func ind(_ id: String, _ phase: IMV2WorkingPhase = .working, label: String? = nil) -> IMV2WorkingIndicator {
            IMV2WorkingIndicator(conversationID: "c", actorID: id, phase: phase, label: label, updatedAt: base)
        }
        XCTAssertNil(IMV2WorkingLogic.label(for: [], names: names))
        XCTAssertEqual(IMV2WorkingLogic.label(for: [ind("bot_a")], names: names), "Dev Bot is working…")
        XCTAssertEqual(IMV2WorkingLogic.label(for: [ind("bot_a", .thinking)], names: names), "Dev Bot is thinking…")
        XCTAssertEqual(IMV2WorkingLogic.label(for: [ind("bot_a", label: "Tagging v0.8.2")], names: names), "Dev Bot · Tagging v0.8.2…")
        XCTAssertEqual(IMV2WorkingLogic.label(for: [ind("bot_a", label: "Done...")], names: names), "Dev Bot · Done...")
        XCTAssertEqual(IMV2WorkingLogic.label(for: [ind("bot_a"), ind("bot_b")], names: names), "Dev Bot and Review are working…")
        XCTAssertEqual(IMV2WorkingLogic.label(for: [ind("bot_a"), ind("bot_b"), ind("bot_c")], names: names), "3 bots are working…")
        XCTAssertEqual(IMV2WorkingLogic.label(for: [ind("bot_unknown")], names: names), "A bot is working…")
    }

    // MARK: - Read Sync

    func testReadSyncMarksOnlyForward() {
        let messages = [
            msg("1", seq: 4, from: "a", at: 0),
            msg("2", seq: 9, from: "a", at: 1),
            msg("p", seq: 0, from: "me", at: 2, state: .sending),
            msg("f", seq: 12, from: "me", at: 3, state: .failed),
        ]
        XCTAssertEqual(IMV2ReadSync.latestSeq(in: messages), 9)
        XCTAssertNil(IMV2ReadSync.latestSeq(in: []))
        XCTAssertEqual(IMV2ReadSync.seqToMark(seenSeq: 9, currentCursor: 4), 9)
        XCTAssertNil(IMV2ReadSync.seqToMark(seenSeq: 4, currentCursor: 4))
        XCTAssertNil(IMV2ReadSync.seqToMark(seenSeq: 3, currentCursor: 4))
        XCTAssertNil(IMV2ReadSync.seqToMark(seenSeq: nil, currentCursor: 0))
    }

    // MARK: - Activity

    func testActivityCollectsMentionsThreadRepliesAndReactions() {
        let me = "mem_me"
        let main: [String: [IMV2Message]] = [
            "c1": [
                msg("m_mention", seq: 5, from: "mem_b", at: 50, mentions: [me], conversationID: "c1"),
                msg("m_mine", seq: 3, from: me, at: 30, reactions: [IMV2Reaction(emoji: "🎉", memberIDs: [me, "mem_b"]), IMV2Reaction(emoji: "👍", memberIDs: [me])], replyCount: 2, conversationID: "c1"),
                msg("m_other_root", seq: 2, from: "mem_c", at: 20, replyCount: 1, conversationID: "c1"),
                msg("m_deleted_mention", seq: 6, from: "mem_b", at: 60, mentions: [me], deleted: true, conversationID: "c1"),
            ],
        ]
        let threads: [String: [IMV2Message]] = [
            "m_mine": [
                msg("t1", seq: 7, from: "bot_dev", at: 70, rootID: "m_mine", conversationID: "c1"),
                msg("t2", seq: 8, from: "mem_b", at: 80, rootID: "m_mine", mentions: [me], conversationID: "c1"),
            ],
            "m_other_root": [
                msg("t3", seq: 9, from: "mem_c", at: 90, rootID: "m_other_root", conversationID: "c1"),
            ],
        ]
        let items = IMV2ActivityBuilder.items(
            mainMessages: main,
            threadMessages: threads,
            currentMemberID: me,
            readCursors: ["c1": 5],
            threadReadCursors: ["m_mine": 7]
        )
        XCTAssertEqual(items.map(\.id), ["m:t2", "t:t1", "m:m_mention", "r:m_mine:🎉"])
        XCTAssertEqual(items.map(\.isUnread), [true, false, false, false])
        XCTAssertEqual(items.last?.actorID, "mem_b")
        XCTAssertTrue(IMV2ActivityBuilder.items(mainMessages: main, threadMessages: threads, currentMemberID: nil, readCursors: [:], threadReadCursors: [:]).isEmpty)

        XCTAssertTrue(IMV2ActivityFilter.all.includes(.reaction))
        XCTAssertTrue(IMV2ActivityFilter.mentions.includes(.mention))
        XCTAssertFalse(IMV2ActivityFilter.mentions.includes(.threadReply))
        XCTAssertTrue(IMV2ActivityFilter.threads.includes(.threadReply))
        XCTAssertFalse(IMV2ActivityFilter.reactions.includes(.mention))
    }

    // MARK: - Attachments

    func testImageGridShowsTwoTilesAndOverflow() {
        XCTAssertEqual(IMV2ImageGridLayout.visibleCount(total: 0), 0)
        XCTAssertEqual(IMV2ImageGridLayout.visibleCount(total: 1), 1)
        XCTAssertEqual(IMV2ImageGridLayout.visibleCount(total: 4), 2)
        XCTAssertEqual(IMV2ImageGridLayout.overflow(total: 4), 2)
        XCTAssertEqual(IMV2ImageGridLayout.overflow(total: 2), 0)
        XCTAssertEqual(IMV2ImageGridLayout.overflow(total: -1), 0)
    }

    func testAttachmentKindLabelsAndDetails() {
        let md = IMV2Attachment(id: "a", name: "notes.md", contentType: "text/markdown", size: 4096)
        XCTAssertEqual(IMV2AttachmentKind.label(for: md), "Markdown")
        XCTAssertTrue(IMV2AttachmentKind.detail(for: md).hasPrefix("Markdown · "))
        XCTAssertEqual(IMV2AttachmentKind.symbol(for: md), "doc.text")
        XCTAssertFalse(IMV2AttachmentKind.isImage(md))

        let png = IMV2Attachment(id: "b", name: "shot.png", contentType: "image/png", size: 0)
        XCTAssertTrue(IMV2AttachmentKind.isImage(png))
        XCTAssertEqual(IMV2AttachmentKind.detail(for: png), "Image")
        XCTAssertEqual(IMV2AttachmentKind.symbol(for: png), "photo")

        XCTAssertEqual(IMV2AttachmentKind.label(for: IMV2Attachment(id: "c", name: "logs.zip", contentType: "application/zip", size: 1)), "ZIP archive")
        XCTAssertEqual(IMV2AttachmentKind.label(for: IMV2Attachment(id: "d", name: "spec.pdf", contentType: "", size: 1)), "PDF")
        XCTAssertEqual(IMV2AttachmentKind.label(for: IMV2Attachment(id: "e", name: "build.ipa", contentType: "application/octet-stream", size: 1)), "IPA")
        XCTAssertEqual(IMV2AttachmentKind.label(for: IMV2Attachment(id: "f", name: "blob", contentType: "", size: 1)), "File")
    }

    // MARK: - Plain-Text Previews

    func testPlainTextPreviewStripsMarkdown() {
        XCTAssertEqual(IMV2PlainText.preview("## Done: **PR #212** · `ci: cache`"), "Done: PR #212 · ci: cache")
        XCTAssertEqual(IMV2PlainText.preview("See [the PR](https://git.example/pr/1) now"), "See the PR now")
        XCTAssertEqual(IMV2PlainText.preview("Run:\n```sh\nmake test\n```\n> quoted"), "Run: make test quoted")
        XCTAssertEqual(IMV2PlainText.preview("- one\n- two"), "one two")
        XCTAssertEqual(IMV2PlainText.preview("abcdefghij", limit: 5), "abcd…")
        XCTAssertEqual(IMV2PlainText.preview("   "), "")
    }

    // MARK: - Navigation

    @MainActor
    func testCompactPathIncludesLaterAndThread() {
        let nav = IMV2NavigationModel()
        nav.tab = .home
        nav.showingLater = true
        nav.openThread(conversationID: "c1", rootID: "r1")
        XCTAssertEqual(IMV2CompactPath.routes(nav: nav, tab: .home), [.later, .conversation("c1"), .thread(conversationID: "c1", rootID: "r1")])
        XCTAssertEqual(IMV2CompactPath.routes(nav: nav, tab: .dms), [.conversation("c1"), .thread(conversationID: "c1", rootID: "r1")])

        // Back from the thread keeps the conversation and Later.
        IMV2CompactPath.apply([.later, .conversation("c1")], to: nav, tab: .home)
        XCTAssertTrue(nav.showingLater)
        XCTAssertEqual(nav.selectedConversationID, "c1")
        XCTAssertNil(nav.activeThreadRootID)

        // Back to Later, then to Home.
        IMV2CompactPath.apply([.later], to: nav, tab: .home)
        XCTAssertNil(nav.selectedConversationID)
        XCTAssertTrue(nav.showingLater)
        IMV2CompactPath.apply([], to: nav, tab: .home)
        XCTAssertFalse(nav.showingLater)
    }

    @MainActor
    func testOpenMessageRoutesToThreadOrHighlightsInConversation() {
        let nav = IMV2NavigationModel()
        nav.openMessage(conversationID: "c1", messageID: "m5", rootID: nil, in: .compactRail)
        XCTAssertEqual(nav.selectedConversationID, "c1")
        XCTAssertNil(nav.activeThreadRootID)
        XCTAssertEqual(nav.highlightedMessageID, "m5")
        XCTAssertEqual(nav.scrollAnchor(for: .conversation("c1")), "m5")

        nav.openMessage(conversationID: "c2", messageID: "r9", rootID: "root2", in: .compactRail)
        XCTAssertEqual(nav.selectedConversationID, "c2")
        XCTAssertEqual(nav.activeThreadRootID, "root2")
        XCTAssertEqual(nav.scrollAnchor(for: .thread(conversationID: "c2", rootID: "root2")), "r9")
    }

    @MainActor
    func testEditingClearsWhenLeavingItsConversationOrThread() {
        let nav = IMV2NavigationModel()
        nav.selectConversation("c1")
        nav.editing = IMV2EditingState(conversationID: "c1", rootID: nil, messageID: "m1", text: "x")
        nav.openThread(conversationID: "c1", rootID: "r1")
        XCTAssertNotNil(nav.editing, "A main-stream edit survives opening a thread beside it")

        nav.editing = IMV2EditingState(conversationID: "c1", rootID: "r1", messageID: "m2", text: "y")
        nav.openThread(conversationID: "c1", rootID: "r2")
        XCTAssertNil(nav.editing)

        nav.editing = IMV2EditingState(conversationID: "c1", rootID: nil, messageID: "m1", text: "x")
        nav.selectConversation("c2")
        XCTAssertNil(nav.editing)
    }

    @MainActor
    func testLightboxClosesOnFoldButNotOnFirstLayout() {
        let nav = IMV2NavigationModel()
        let state = IMV2LightboxState(conversationID: "c1", messageID: "m1", index: 2)
        nav.lightbox = state
        nav.handleModeTransition(to: .compactRail, defaultConversationID: nil)
        XCTAssertEqual(nav.lightbox, state, "Launching straight into the lightbox keeps it")
        nav.handleModeTransition(to: .regularLandscapeRail, defaultConversationID: "c1")
        XCTAssertNil(nav.lightbox)
        XCTAssertEqual(state.id, "c1|m1")
    }

    // MARK: - Preview Fixtures

    func testFixturesCoverM2Content() throws {
        let messages = IMV2PreviewFixtures.messages()
        let release = messages.filter { $0.conversationID == IMV2PreviewFixtures.releaseChannelID }
        XCTAssertTrue(release.contains(where: \.isDeleted), "#release shows a tombstone")
        XCTAssertTrue(release.contains(where: { $0.editedAt != nil }), "#release shows an edited message")
        let root = try XCTUnwrap(release.first(where: { $0.id == IMV2PreviewFixtures.releaseThreadRootID }))
        XCTAssertEqual(root.attachments.filter(IMV2AttachmentKind.isImage).count, 4)
        XCTAssertFalse(root.reactions.isEmpty)
        XCTAssertTrue(release.contains(where: { $0.attachments.contains { !IMV2AttachmentKind.isImage($0) } }), "#release has a file chip")
        XCTAssertTrue(release.contains(where: { $0.rootID == root.id && $0.alsoSend }), "a reply was also sent to the channel")
        XCTAssertTrue(messages.contains(where: { $0.mentions.contains { $0.id == IMV2PreviewFixtures.meID } }))

        let working = IMV2PreviewFixtures.workingIndicators()
        XCTAssertTrue(working.contains { $0.conversationID == IMV2PreviewFixtures.dmDevBotID && $0.rootID == nil })
        XCTAssertTrue(working.contains { $0.rootID == IMV2PreviewFixtures.releaseThreadRootID })

        XCTAssertEqual(IMV2MentionLogic.activeQuery(in: IMV2PreviewFixtures.mentionDraft), "")

        for screen in ["you", "lightbox", "mention", "later", "search", "activity", "dms"] {
            XCTAssertNotNil(IMV2PreviewScreen(rawValue: screen), screen)
        }
    }

    func testPreviewArtIsDecodableAndVariesByAttachment() {
        let first = IMV2PreviewArt.png(variant: 0)
        let second = IMV2PreviewArt.png(variant: 1)
        XCTAssertNotNil(UIImage(data: first))
        XCTAssertNotEqual(first, second)
    }

    @MainActor
    func testPreviewStoreFeedsActivityWorkingAndMentionDraft() async throws {
        let store = await IMV2PreviewFixtures.makeStore(authenticated: true, screen: .mention)
        XCTAssertEqual(
            store.draftText(conversationID: IMV2PreviewFixtures.generalChannelID, rootID: nil),
            IMV2PreviewFixtures.mentionDraft
        )
        XCTAssertFalse(store.activityItems.isEmpty)
        XCTAssertTrue(store.activityItems.contains { $0.kind == .mention })

        let plain = await IMV2PreviewFixtures.makeStore(authenticated: true)
        XCTAssertTrue(plain.draftText(conversationID: IMV2PreviewFixtures.generalChannelID, rootID: nil).isEmpty)

        await plain.selectConversation(IMV2PreviewFixtures.dmDevBotID)
        let working = plain.workingByConversation[IMV2PreviewFixtures.dmDevBotID] ?? []
        XCTAssertEqual(working.map(\.actorID), [IMV2PreviewFixtures.devBotID])

        await plain.openThread(conversationID: IMV2PreviewFixtures.releaseChannelID, rootID: IMV2PreviewFixtures.releaseThreadRootID)
        let replies = plain.threadMessagesByRoot[IMV2PreviewFixtures.releaseThreadRootID] ?? []
        XCTAssertEqual(replies.count, 3)
        let summary = try XCTUnwrap(IMV2ThreadSummary.make(
            root: try XCTUnwrap(plain.findMessage(id: IMV2PreviewFixtures.releaseThreadRootID, conversationID: IMV2PreviewFixtures.releaseChannelID)),
            replies: replies,
            unreadCount: plain.threadUnreadCountByRoot[IMV2PreviewFixtures.releaseThreadRootID] ?? 0
        ))
        XCTAssertEqual(summary.replyCount, 3)
        XCTAssertGreaterThan(summary.unreadCount, 0)
    }
}

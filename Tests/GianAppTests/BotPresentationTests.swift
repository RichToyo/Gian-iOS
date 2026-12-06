import XCTest
import UIKit
@testable import GianCore
@testable import Gian

/// Bots (`wire.bots_v1`) as the list, the bot's IM chat and a Worker's chat
/// show them. Pure projections over constructed state.
final class BotPresentationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_781_000_000)

    private func id<Kind>(_ raw: String, _ type: ScopedID<Kind>.Type = ScopedID<Kind>.self) -> ScopedID<Kind> {
        guard let value = ScopedID<Kind>(rawValue: raw) else { fatalError("invalid test id \(raw)") }
        return value
    }

    private func session(_ raw: String, title: String, task: TaskID? = nil, status: SessionStatus = .done) -> SessionRecord {
        SessionRecord(id: id(raw), hostID: id("host-1"), title: title, revision: "r1", taskID: task,
                      workspaceID: id("ws-1"), agentID: id("agent-1"), agentName: "Ada", pluginID: "ada.plugin",
                      status: status, lastActivityAt: now, activityIsMessageOrExecution: true, updatedAt: now)
    }

    private func bot(_ raw: String = "bot-1", session: String? = "session-bot", state: BotState = .needsYou,
                     icon: String = "rocket", color: String = "indigo") -> BotRecord {
        BotRecord(id: id(raw), name: "Release bot", icon: icon, color: color,
                  agent: BotAgent(id: id("agent-1"), name: "Ada", pluginID: "ada.plugin"),
                  sessionID: session.map { id($0) }, state: state, counts: BotCounts(working: 1, needsYou: 1, watching: 3),
                  unread: true, lastActivityAt: now)
    }

    private func item(_ raw: String, turn: Int, at offset: TimeInterval, body: TranscriptBody,
                      bot marker: TranscriptBotMarker? = nil) -> TranscriptItem {
        TranscriptItem(id: id(raw), turnID: id("turn-\(turn)"), turn: turn, timestamp: now.addingTimeInterval(offset),
                       body: body, bot: marker)
    }

    private func user(_ text: String, attachments: [AttachmentID] = []) -> TranscriptBody {
        .user(text: text, deliveryID: nil, attachmentIDs: attachments, translation: nil)
    }

    /// A ready state with the bot's conversation open.
    private func botChatState(items: [TranscriptItem], detail: BotDetail? = nil, hasOlder: Bool = false) -> GianClientState {
        var state = GianClientState.signedOut()
        state.phase = .ready
        let record = bot()
        state.bots = BotsProjection(support: .enabled, revision: "r1", bots: [record])
        state.navigation.destination = .conversation(id("session-bot"))
        state.conversation = ConversationProjection(session: session("session-bot", title: "Release bot"), items: items,
                                                    cursor: nil, hasOlder: hasOlder, hydratedFromCache: false)
        state.botChat = BotChatState(botID: record.id, sessionID: id("session-bot"), detail: detail ?? BotDetail(bot: record))
        return state
    }

    // MARK: - Look

    func testEveryHostIconHasASystemSymbolAndUnknownOnesFallBack() {
        // @gian/shared BOT_ICONS (bot-appearance.ts).
        let hostIcons = [
            "bot", "sparkles", "brain", "inbox", "mail", "message-square", "megaphone", "bell",
            "git-branch", "git-pull-request", "code", "terminal", "bug", "wrench", "hammer", "rocket",
            "shield", "shield-check", "flask-conical", "microscope", "telescope", "book-open", "library", "notebook",
            "file-text", "newspaper", "calendar", "calendar-clock", "clock", "list-checks", "clipboard-list", "chart-line",
            "chart-bar", "gauge", "activity", "radar", "database", "server", "cloud", "globe",
            "compass", "target", "briefcase", "wallet", "users", "palette", "lightbulb", "languages",
        ]
        XCTAssertEqual(Set(BotIcon.symbols.keys), Set(hostIcons))
        for (icon, symbol) in BotIcon.symbols {
            XCTAssertNotNil(UIImage(systemName: symbol), "\(icon) → \(symbol) is not an SF Symbol here")
        }
        XCTAssertEqual(BotIcon.symbol(for: "not-a-lucide-icon"), BotIcon.symbol(for: "bot"))
        XCTAssertEqual(BotColor(name: "teal"), .teal)
        XCTAssertEqual(BotColor(name: "chartreuse"), .plum)
        XCTAssertEqual(Set(BotColor.allCases.map(\.rawValue)),
                       ["plum", "rose", "brick", "amber", "olive", "green", "teal", "blue", "indigo", "slate"])
    }

    func testStatusWordsAndTheActivityPill() {
        XCTAssertNil(BotStatusWord(.idle))
        XCTAssertEqual(BotStatusWord(.working)?.text, "Running")
        XCTAssertEqual(BotStatusWord(.needsYou)?.text, "Needs you")
        XCTAssertEqual(BotStatusWord(.notReady)?.text, "Not ready")
        XCTAssertEqual(BotStatusWord(.paused)?.badge, nil)
        XCTAssertEqual(BotStatusWord(.needsYou)?.badge, .waiting)
        XCTAssertEqual(BotActivityPill.text(BotCounts(working: 2, needsYou: 1, watching: 3)), "2 running · 1 needs you · watching 3")
        XCTAssertEqual(BotActivityPill.text(BotCounts(watching: 3)), "Watching 3")
        XCTAssertEqual(BotActivityPill.text(BotCounts(working: 1)), "1 running")
        XCTAssertNil(BotActivityPill.text(BotCounts()))
        XCTAssertEqual(BotActivityPill.text(BotCounts(working: 1), paused: true), "Paused")
    }

    // MARK: - List

    func testBotsComeFirstAndTheirConversationsAreNotListedTwice() {
        var state = GianClientState.signedOut()
        let task: TaskID = id("task-1")
        let botSession = session("session-bot", title: "Release bot", task: task)
        let worker = session("session-worker", title: "Fix flaky upload test", task: task)
        state.directory.tasks = [TaskSection(id: task, title: "Release 2.4.1", conversations: [
            DirectoryFilter.summary(botSession, names: [:]), DirectoryFilter.summary(worker, names: [:]),
        ])]
        state.bots = BotsProjection(support: .enabled, revision: "r1",
                                    bots: [bot(), bot("bot-2", session: nil, state: .notReady)])
        let directory = StoreProjection.directory(state)
        XCTAssertEqual(directory.bots.map(\.name), ["Release bot", "Release bot"])
        XCTAssertEqual(directory.bots.first?.status, .needsYou)
        XCTAssertEqual(directory.bots.first?.agentName, "Ada")
        XCTAssertEqual(directory.bots.first?.appearance.symbol, "airplane.departure")
        XCTAssertEqual(directory.bots.last?.isReady, false)
        XCTAssertEqual(directory.tasks.first?.conversations.map(\.title), ["Fix flaky upload test"])
        // Assistants off: no Bots, and the conversation is an ordinary row again.
        state.bots.support = .disabled
        let off = StoreProjection.directory(state)
        XCTAssertTrue(off.bots.isEmpty)
        XCTAssertEqual(off.tasks.first?.conversations.count, 2)
        state.bots = BotsProjection(support: .unsupported)
        XCTAssertTrue(StoreProjection.directory(state).bots.isEmpty)
    }

    // MARK: - Bot chat

    func testDeliveriesShowTheOwnersWordsLinesAndTaskCardsNotTheirFallbackText() {
        let attachment: AttachmentID = id("attachment-1")
        let items = [
            item("item-1", turn: 1, at: 0, body: user("Fallback text", attachments: [attachment]), bot: TranscriptBotMarker(
                botID: id("bot-1"), parts: [
                    .owner(id: "part-owner", text: "Ship it"),
                    .note(id: "part-note", tag: .worker, text: "Tests pass", sessionID: id("session-worker")),
                    .task(id: "part-task", title: "Release 2.4.1", taskID: nil),
                ])),
            item("item-2", turn: 2, at: 10, body: user("Progress"), bot: TranscriptBotMarker(botID: id("bot-1"), parts: [])),
            item("item-3", turn: 3, at: 20, body: .assistant(text: "Done.", delta: false)),
            item("item-4", turn: 4, at: 30, body: user("Written while assistants were off")),
        ]
        var detail = BotDetail(bot: bot(), working: false, lastSeenAt: now.addingTimeInterval(40))
        detail.notes = []
        let state = botChatState(items: items, detail: detail)
        let conversation = try! XCTUnwrap(StoreProjection.activeConversation(state, now: now))
        let rows = conversation.rows.filter { if case .timeMarker = $0 { false } else { true } }
        guard rows.count == 5,
              case .user(let owner) = rows[0], case .botNote(let note) = rows[1], case .botTask(let task) = rows[2],
              case .assistant = rows[3], case .user(let plain) = rows[4] else {
            return XCTFail("unexpected rows \(rows.map(\.id))")
        }
        XCTAssertEqual(owner.text, "Ship it")
        XCTAssertEqual(owner.attachmentIDs, [attachment])
        XCTAssertNil(owner.botStatus)
        XCTAssertEqual(note.label, "Worker")
        XCTAssertEqual(note.sessionID, id("session-worker"))
        XCTAssertEqual(task.title, "Release 2.4.1")
        XCTAssertEqual(plain.text, "Written while assistants were off")
        // Under the owner's last message.
        XCTAssertEqual(plain.botStatus, .seen(now.addingTimeInterval(40)))
        XCTAssertFalse(conversation.rows.contains { if case .user(let row) = $0 { row.text == "Fallback text" } else { false } })

        var working = state
        working.botChat?.detail?.working = true
        let busy = StoreProjection.activeConversation(working, now: now)?.rows.compactMap { row -> UserRow? in
            if case .user(let user) = row { user } else { nil }
        }
        XCTAssertEqual(busy?.last?.botStatus, .working)
    }

    func testAnOwnerMessageOfOnlyAttachmentsShowsThemWithoutAnEmptyBubble() {
        let attachment: AttachmentID = id("attachment-2")
        let items = [item("item-1", turn: 1, at: 0, body: user("", attachments: [attachment]), bot: TranscriptBotMarker(
            botID: id("bot-1"), parts: [.owner(id: "part-a", text: ""), .owner(id: "part-b", text: "")]))]
        let rows = StoreProjection.activeConversation(botChatState(items: items), now: now)?.rows.compactMap { row -> UserRow? in
            if case .user(let user) = row { user } else { nil }
        }
        XCTAssertEqual(rows?.count, 1)
        XCTAssertEqual(rows?.first?.text, "")
        XCTAssertEqual(rows?.first?.attachmentIDs, [attachment])
    }

    func testRecordLinesGoAmongTheItemsByTimeOnceEach() {
        let items = [
            item("item-1", turn: 1, at: 0, body: user("Shown"), bot: TranscriptBotMarker(botID: id("bot-1"), parts: [
                .note(id: "note-in-transcript", tag: .worker, text: "Already delivered", sessionID: nil)])),
            item("item-2", turn: 2, at: 100, body: .assistant(text: "Later reply", delta: false)),
        ]
        var detail = BotDetail(bot: bot())
        detail.notes = [
            BotNote(at: now.addingTimeInterval(-50), part: .note(id: "note-old", tag: .memory, text: "Older than the page", sessionID: nil)),
            BotNote(at: now.addingTimeInterval(5), part: .note(id: "note-in-transcript", tag: .worker, text: "Already delivered", sessionID: nil)),
            BotNote(at: now.addingTimeInterval(50), part: .note(id: "note-approval", tag: .approval, text: "Allowed swift test", sessionID: nil)),
            BotNote(at: now.addingTimeInterval(200), part: .task(id: "note-task", title: "Follow up tomorrow", taskID: nil)),
        ]
        func ids(_ state: GianClientState) -> [String] {
            (StoreProjection.activeConversation(state, now: now)?.rows ?? []).compactMap { row in
                switch row {
                case .botNote(let note): note.id
                case .botTask(let task): task.id
                case .assistant: "reply"
                default: nil
                }
            }
        }
        // Older pages remain: the note older than the oldest item waits for them.
        XCTAssertEqual(ids(botChatState(items: items, detail: detail, hasOlder: true)),
                       ["note-in-transcript", "note-approval", "reply", "note-task"])
        XCTAssertEqual(ids(botChatState(items: items, detail: detail, hasOlder: false)),
                       ["note-old", "note-in-transcript", "note-approval", "reply", "note-task"])
    }

    func testMessagesOnTheirWayMergeTheHostsAndThisDevicesOnce() {
        let items = [item("item-1", turn: 1, at: 0, body: user("x"), bot: TranscriptBotMarker(botID: id("bot-1"), parts: [
            .owner(id: "delivered", text: "Already in the transcript")]))]
        var detail = BotDetail(bot: bot())
        detail.pending = [
            BotPendingMessage(id: "delivered", text: "Already in the transcript", createdAt: now, state: .sent),
            BotPendingMessage(id: "failed", text: "Tag it", createdAt: now.addingTimeInterval(10), state: .failed, error: "Paused"),
            BotPendingMessage(id: "resent", text: "Sent again from here", createdAt: now.addingTimeInterval(11), state: .failed),
            BotPendingMessage(id: "sent", text: "Bump the build", createdAt: now.addingTimeInterval(20), state: .sent),
        ]
        var state = botChatState(items: items, detail: detail)
        state.botChat?.resent = ["resent"]
        state.botChat?.localSends = [
            BotLocalSend(id: "sent", text: "Bump the build", createdAt: now.addingTimeInterval(19), phase: .sent),
            BotLocalSend(id: "local-1", text: "On its way", createdAt: now.addingTimeInterval(30), phase: .sending),
        ]
        let pending = (StoreProjection.activeConversation(state, now: now)?.rows ?? []).compactMap { row -> BotPendingRow? in
            if case .botPending(let row) = row { row } else { nil }
        }
        XCTAssertEqual(pending.map(\.id), ["failed", "sent", "local-1"])
        XCTAssertEqual(pending.map(\.phase), [.failed("Paused"), .sent, .sending])
    }

    func testABotChatHasNoQueueItsQuestionsAndSaysSending() {
        var state = botChatState(items: [])
        state.capabilities = CapabilityProjection(grants: BusinessCapability.allCases.map {
            CapabilityGrant(capability: $0, state: .supported) }, negotiatedFeatures: [])
        state.conversation?.session.status = .running
        state.conversation?.session.queue = SessionQueue(revision: "q1", entries: [QueuedMessage(id: "q", text: "queued")])
        state.botChat?.detail?.asks = [
            BotAsk(id: id("ask-1"), question: "Ship now?", options: ["Ship now", "Wait"], sessionID: id("session-worker"), createdAt: now),
            BotAsk(id: id("ask-2"), question: "Answered here", createdAt: now),
        ]
        state.botChat?.detail?.workers = [BotWorker(sessionID: id("session-worker"), title: "Fix flaky upload test",
                                                    status: .active, updatedAt: now)]
        state.botChat?.answers = [id("ask-2"): .answered, id("ask-1"): .failed("Closed")]
        var intent = DurableSendIntent(draftID: state.composer.draft.id, stage: .send, sessionID: id("session-bot"))
        intent.sendDispatched = true
        state.composer.draft.text = "Ship after the fix"
        state.composer.send = .sending(intent)
        let conversation = try! XCTUnwrap(StoreProjection.activeConversation(state, now: now))
        XCTAssertNil(conversation.queue)
        XCTAssertFalse(conversation.canSendQueueNow)
        XCTAssertEqual(conversation.pendingSend?.phase, .sending(showsStatus: true))
        let bot = try! XCTUnwrap(conversation.bot)
        XCTAssertEqual(bot.pill, "1 running · 1 needs you · watching 3")
        XCTAssertEqual(bot.asks.map(\.question), ["Ship now?"])
        XCTAssertEqual(bot.asks.first?.workerTitle, "Fix flaky upload test")
        XCTAssertEqual(bot.asks.first?.phase, .failed("Closed"))
        XCTAssertFalse(bot.isLoading)
        // Not a bot's (or bots off): an ordinary conversation.
        state.bots.support = .disabled
        XCTAssertNil(StoreProjection.activeConversation(state, now: now)?.bot)
        XCTAssertNotNil(StoreProjection.activeConversation(state, now: now)?.queue)
    }

    func testAWorkersTaskMessageIsFromItsBot() {
        var state = botChatState(items: [])
        state.botChat = nil
        state.navigation.destination = .conversation(id("session-worker"))
        state.conversation = ConversationProjection(session: session("session-worker", title: "Fix flaky upload test"), items: [
            item("item-1", turn: 1, at: 0, body: user("Fix the flaky test"), bot: TranscriptBotMarker(botID: id("bot-1"), parts: nil)),
            item("item-2", turn: 1, at: 5, body: user("From a bot this device doesn't know"),
                 bot: TranscriptBotMarker(botID: id("bot-gone"), parts: nil)),
        ], cursor: nil, hasOlder: false, hydratedFromCache: false)
        let conversation = try! XCTUnwrap(StoreProjection.activeConversation(state, now: now))
        XCTAssertNil(conversation.bot)
        let users = conversation.rows.compactMap { row -> UserRow? in if case .user(let user) = row { user } else { nil } }
        XCTAssertEqual(users.first?.fromBot?.name, "Release bot")
        XCTAssertEqual(users.first?.fromBot?.appearance.color, .indigo)
        XCTAssertEqual(users.last?.fromBot?.name, "a bot")
        XCTAssertNil(users.first?.botStatus)
    }
}

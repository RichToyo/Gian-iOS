import Foundation
import Testing
@testable import GianCore

/// Wire shapes from docs/remote-bots.md (v1) and @gian/remote-protocol bots.ts.
@MainActor
enum BotWire {
    static let botID = "00000000-0000-7000-8000-0000000000b1"
    static let askID = "00000000-0000-7000-8000-0000000000a1"
    static let workerID = "00000000-0000-7000-8000-0000000000c1"
    static let partID = "00000000-0000-7000-8000-0000000000d1"
    static let noteID = "00000000-0000-7000-8000-0000000000d2"

    static func bot(_ fixture: RemoteFixture, state: String = "needs_you", sessionID: WireValue? = nil) -> WireValue {
        .object(["id": .string(botID), "name": .string("Release bot"), "icon": .string("rocket"), "color": .string("indigo"),
            "agent": .object(["id": .string(fixture.agentID), "name": .string("Fixture Agent"), "proxy": .string("fixture")]),
            "session_id": sessionID ?? .string(fixture.sessionID), "state": .string(state),
            "counts": .object(["working": .int(2), "needs_you": .int(1), "watching": .int(3)]),
            "unread": .bool(true), "unseen_messages": .int(1), "active_workers": .int(2), "last_activity_at": .int(1_790_000_000_000)])
    }

    static func list(_ fixture: RemoteFixture, enabled: Bool = true, bots: [WireValue]? = nil) -> WireValue {
        .object(["version": .int(1), "enabled": .bool(enabled), "revision": .string("bots-r1"),
                 "bots": .array(bots ?? (enabled ? [bot(fixture)] : []))])
    }

    static func detail(_ fixture: RemoteFixture) -> WireValue {
        .object([
            "version": .int(1), "bot": bot(fixture), "working": .bool(true), "last_seen_at": .int(1_790_000_000_000),
            "pending": .array([.object(["id": .string(partID), "text": .string("Also bump the build"),
                "created_at": .int(1_790_000_001_000), "state": .string("failed"), "error": .string("The bot is paused.")])]),
            "asks": .array([.object(["id": .string(askID), "question": .string("Ship now?"), "options": .strings(["Ship now", "Wait"]),
                "task_title": .string("Release 2.4.1"), "session_id": .string(workerID), "created_at": .int(1_790_000_000_500)])]),
            "tasks": .array([.object(["id": .string("00000000-0000-7000-8000-0000000000e1"), "title": .string("Release 2.4.1"),
                "state": .string("needs_you"), "step": .object(["index": .int(2), "total": .int(4), "title": .string("Run the tests")]),
                "workers": .object(["active": .int(1), "total": .int(2)]), "updated_at": .int(1_790_000_000_400)])]),
            "workers": .array([.object(["session_id": .string(workerID), "title": .string("Fix flaky upload test"),
                "status": .string("active"), "awaiting_reply": .bool(false), "updated_at": .int(1_790_000_000_300)])]),
            "notes": .array([.object(["at": .int(1_790_000_000_200), "part": .object(["type": .string("note"), "id": .string(noteID),
                "tag": .string("approval"), "text": .string("Allowed swift test"), "session_id": .string(workerID)])])]),
        ])
    }

    static func changed(_ fixture: RemoteFixture, revision: String = "bots-r2", generation: String? = nil) -> WireValue {
        .object(["type": .string("bots.changed"), "version": .int(1), "host_generation": .string(generation ?? fixture.generation),
                 "revision": .string(revision)])
    }
}

@MainActor
struct RemoteBotsTests {
    private func connected(directory: Bool = true, bots: Bool = true) async throws -> (RemoteFixture, FixtureRelaySocket) {
        let fixture = RemoteFixture()
        try await fixture.connectAndClaim()
        let socket = FixtureRelaySocket(fixture)
        socket.directoryEnabled = directory
        socket.botsEnabled = bots
        fixture.transport.socket = socket
        guard case .snapshot = await fixture.service.refreshDirectory(scope: fixture.scope) else { throw RemoteClientError.invalidPayload }
        return (fixture, socket)
    }

    @Test func helloOffersBotsAndListReadsTheHostsBots() async throws {
        let (fixture, socket) = try await connected()
        #expect(socket.advertisedFeatures.contains(.string("wire.bots_v1")))
        #expect(socket.advertisedFeatures.contains(.string("wire.session_directory_v1")))
        #expect(fixture.service.relay?.features.contains(.botsV1) == true)
        socket.botsListReply = BotWire.list(fixture)
        guard case .list(let directory) = await fixture.service.listBots(scope: fixture.scope) else {
            Issue.record("Expected the bots list"); return
        }
        #expect(directory.enabled && directory.revision == "bots-r1")
        let bot = try #require(directory.bots.first)
        #expect(bot.id.rawValue == BotWire.botID && bot.name == "Release bot" && bot.icon == "rocket" && bot.color == "indigo")
        #expect(bot.agent?.name == "Fixture Agent" && bot.agent?.pluginID == "fixture")
        #expect(bot.sessionID?.rawValue == fixture.sessionID && bot.state == .needsYou)
        #expect(bot.counts == BotCounts(working: 2, needsYou: 1, watching: 3))
        #expect(bot.unread && bot.unseenMessages == 1 && bot.activeWorkers == 2)
        #expect(bot.lastActivityAt == Date(timeIntervalSince1970: 1_790_000_000))
        #expect(try socket.commandRequests.last?.string("method") == "bots.list")
        #expect(socket.commandRequests.last?["params"] == .object([:]))
        await fixture.service.disconnect()
    }

    @Test func botsNeedTheSessionDirectoryOnTheSameConnection() async throws {
        // An older Host: neither feature.
        let (old, oldSocket) = try await connected(directory: false, bots: false)
        #expect(await old.service.listBots(scope: old.scope) == .unsupported)
        #expect(await old.service.readBot(scope: old.scope, botID: BotID(rawValue: BotWire.botID)!) == .unsupported)
        #expect(!oldSocket.commands.contains { $0.hasPrefix("bots.") })
        await old.service.disconnect()
        // Bots negotiated without the directory: not effective.
        let (fixture, socket) = try await connected(directory: false, bots: true)
        #expect(fixture.service.relay?.features.contains(.botsV1) == true)
        #expect(await fixture.service.listBots(scope: fixture.scope) == .unsupported)
        guard case .failed = await fixture.service.answerBot(scope: fixture.scope, request: BotAnswerRequest(
            commandID: CommandID(rawValue: fixture.service.newID())!, botID: BotID(rawValue: BotWire.botID)!,
            askID: BotAskID(rawValue: BotWire.askID)!, answer: "Ship now")) else { Issue.record("Expected a refusal"); return }
        #expect(!socket.commands.contains { $0.hasPrefix("bots.") })
        // …and a hint on such a connection is a protocol error.
        #expect(throws: RemoteClientError.invalidPayload) {
            try fixture.service.receive(BotWire.changed(fixture), scope: fixture.scope)
        }
        await fixture.service.disconnect()
    }

    @Test func assistantsSwitchedOffListsNoBots() async throws {
        let (fixture, socket) = try await connected()
        socket.botsListReply = BotWire.list(fixture, enabled: false)
        #expect(await fixture.service.listBots(scope: fixture.scope) == .list(BotDirectory(enabled: false, revision: "bots-r1", bots: [])))
        socket.botsErrorCode = "REMOTE_CAPABILITY_DENIED"
        #expect(await fixture.service.readBot(scope: fixture.scope, botID: BotID(rawValue: BotWire.botID)!) == .denied)
        #expect(await fixture.service.listBots(scope: fixture.scope) == .denied)
        socket.botsErrorCode = "RESOURCE_NOT_FOUND"
        #expect(await fixture.service.readBot(scope: fixture.scope, botID: BotID(rawValue: BotWire.botID)!) == .notFound)
        await fixture.service.disconnect()
    }

    @Test func readMapsEverythingTheChatNeeds() async throws {
        let (fixture, socket) = try await connected()
        socket.botsReadReply = BotWire.detail(fixture)
        let botID = try #require(BotID(rawValue: BotWire.botID))
        guard case .detail(let detail) = await fixture.service.readBot(scope: fixture.scope, botID: botID) else {
            Issue.record("Expected the bot's detail"); return
        }
        #expect(try socket.commandRequests.last?["params"].string("bot_id") == BotWire.botID)
        #expect(detail.working && detail.lastSeenAt == Date(timeIntervalSince1970: 1_790_000_000))
        #expect(detail.pending == [BotPendingMessage(id: BotWire.partID, text: "Also bump the build",
            createdAt: Date(timeIntervalSince1970: 1_790_000_001), state: .failed, error: "The bot is paused.")])
        let ask = try #require(detail.asks.first)
        #expect(ask.id.rawValue == BotWire.askID && ask.options == ["Ship now", "Wait"] && ask.taskTitle == "Release 2.4.1")
        #expect(ask.sessionID?.rawValue == BotWire.workerID)
        let task = try #require(detail.tasks.first)
        #expect(task.state == .needsYou && task.step == BotTaskStep(index: 2, total: 4, title: "Run the tests"))
        #expect(task.activeWorkers == 1 && task.totalWorkers == 2)
        #expect(detail.workers.first?.status == .active && detail.workers.first?.sessionID.rawValue == BotWire.workerID)
        #expect(detail.notes.first?.part == .note(id: BotWire.noteID, tag: .approval, text: "Allowed swift test",
                                                    sessionID: SessionID(rawValue: BotWire.workerID)))
        // A read of another bot than asked for is refused.
        #expect(await fixture.service.readBot(scope: fixture.scope, botID: BotID(rawValue: BotWire.askID)!) != .detail(detail))
        await fixture.service.disconnect()
    }

    @Test func answerIsALedgeredMutationWithItsAnswer() async throws {
        let (fixture, socket) = try await connected()
        socket.botsAnswerReply = .object(["ask_id": .string(BotWire.askID), "status": .string("answered")])
        let command = try #require(CommandID(rawValue: fixture.service.newID()))
        let request = BotAnswerRequest(commandID: command, botID: BotID(rawValue: BotWire.botID)!,
                                       askID: BotAskID(rawValue: BotWire.askID)!, answer: "Ship now")
        #expect(await fixture.service.answerBot(scope: fixture.scope, request: request) == .succeeded(CommandSuccess(commandID: command)))
        let sent = try #require(socket.commandRequests.last)
        #expect(try sent.string("method") == "bots.answer" && sent["params"] == .object([
            "bot_id": .string(BotWire.botID), "ask_id": .string(BotWire.askID), "answer": .string("Ship now")]))
        let empty = BotAnswerRequest(commandID: CommandID(rawValue: fixture.service.newID())!, botID: request.botID,
                                     askID: request.askID, answer: "   ")
        guard case .failed = await fixture.service.answerBot(scope: fixture.scope, request: empty) else { Issue.record("Empty answer"); return }
        socket.botsErrorCode = "PRECONDITION_FAILED"
        let closed = BotAnswerRequest(commandID: CommandID(rawValue: fixture.service.newID())!, botID: request.botID,
                                      askID: request.askID, answer: "Wait")
        guard case .failed = await fixture.service.answerBot(scope: fixture.scope, request: closed) else { Issue.record("Closed question"); return }
        await fixture.service.disconnect()
    }

    @Test func hintEmitsALiveOnlyEventWithoutTouchingTheCursor() async throws {
        let (fixture, _) = try await connected()
        let cursor = fixture.service.cursor
        try fixture.service.receive(BotWire.changed(fixture), scope: fixture.scope)
        #expect(fixture.service.cursor == cursor)
        #expect(throws: RemoteClientError.integrity) {
            try fixture.service.receive(BotWire.changed(fixture, generation: "00000000-0000-7000-8000-000000000099"), scope: fixture.scope)
        }
        #expect(throws: RemoteClientError.invalidPayload) {
            try fixture.service.receive(.object(["type": .string("bots.changed"), "version": .int(1),
                "host_generation": .string(fixture.generation), "revision": .string("r"), "extra": .bool(true)]), scope: fixture.scope)
        }
        await fixture.service.disconnect()
        fixture.service.eventContinuation.finish()
        var hints: [String] = []
        for await envelope in fixture.service.events {
            if case .botsChanged(_, let revision) = envelope.event { hints.append(revision) }
        }
        #expect(hints == ["bots-r2"])
    }

    @Test func lookUpSubscribesToAConversationOutsideTheDirectory() async throws {
        let (fixture, socket) = try await connected()
        socket.tasklessSession = true
        let session = try #require(SessionID(rawValue: fixture.sessionID))
        guard case .session(let record) = await fixture.service.lookUpSession(scope: fixture.scope, sessionID: session) else {
            Issue.record("Expected the conversation"); return
        }
        #expect(record.id == session && record.title == "Fixture conversation")
        #expect(socket.commands.last == "session.subscribe")
        #expect(fixture.service.subscribedSession == session)
        socket.subscribeDenied = true
        #expect(await fixture.service.lookUpSession(scope: fixture.scope, sessionID: session) == .unavailable)
        await fixture.service.disconnect()
    }

    @Test func transcriptUserItemsCarryTheBotMarker() throws {
        let fixture = RemoteFixture()
        func user(_ bot: WireValue) -> WireValue {
            .object(["kind": .string("user"), "id": .string("00000000-0000-7000-8000-0000000000f1"),
                     "turn_id": .string("00000000-0000-7000-8000-0000000000f2"), "turn": .int(3), "ts": .int(1_790_000_000_000),
                     "text": .string("Fallback"), "bot": bot])
        }
        let delivery = try RemoteMapping.transcript(user(.object(["bot_id": .string(BotWire.botID), "parts": .array([
            .object(["type": .string("owner"), "id": .string(BotWire.partID), "text": .string("Ship it")]),
            .object(["type": .string("note"), "id": .string(BotWire.noteID), "tag": .string("worker"), "text": .string("Tests pass"),
                     "session_id": .string(BotWire.workerID)]),
            .object(["type": .string("task"), "id": .string("00000000-0000-7000-8000-0000000000d3"), "title": .string("Release"),
                     "task_id": .string(fixture.taskID)]),
        ])])))
        #expect(delivery.bot?.botID.rawValue == BotWire.botID)
        #expect(delivery.bot?.parts == [
            .owner(id: BotWire.partID, text: "Ship it"),
            .note(id: BotWire.noteID, tag: .worker, text: "Tests pass", sessionID: SessionID(rawValue: BotWire.workerID)),
            .task(id: "00000000-0000-7000-8000-0000000000d3", title: "Release", taskID: TaskID(rawValue: fixture.taskID)),
        ])
        // A Worker's task message: the bot, no parts.
        let task = try RemoteMapping.transcript(user(.object(["bot_id": .string(BotWire.botID)])))
        #expect(task.bot == TranscriptBotMarker(botID: BotID(rawValue: BotWire.botID)!, parts: nil))
        #expect(try RemoteMapping.transcript(user(.object(["bot_id": .string(BotWire.botID), "parts": .array([])]))).bot?.parts == [])
        // A message that held only attachments has no words (82da7f1).
        let attachmentsOnly = try RemoteMapping.transcript(user(.object(["bot_id": .string(BotWire.botID), "parts": .array([
            .object(["type": .string("owner"), "id": .string(BotWire.partID), "text": .string("")])])])))
        #expect(attachmentsOnly.bot?.parts == [.owner(id: BotWire.partID, text: "")])
        // Unknown tags, unknown part types, extra fields and explicit nulls fail closed.
        for bad in [
            WireValue.object(["bot_id": .string(BotWire.botID), "parts": .array([.object(["type": .string("note"), "id": .string(BotWire.noteID),
                "tag": .string("boss"), "text": .string("x")])])]),
            .object(["bot_id": .string(BotWire.botID), "parts": .array([.object(["type": .string("card"), "id": .string(BotWire.noteID)])])]),
            .object(["bot_id": .string(BotWire.botID), "extra": .bool(true)]),
            .object(["bot_id": .string(BotWire.botID), "parts": .null]),
            .object(["bot_id": .string(BotWire.botID), "parts": .array([.object(["type": .string("note"), "id": .string(BotWire.noteID),
                "tag": .string("worker"), "text": .string("")])])]),
        ] {
            #expect(throws: RemoteClientError.invalidPayload) { try RemoteMapping.transcript(user(bad)) }
        }
    }

    @Test func closedShapesFailClosed() throws {
        let fixture = RemoteFixture()
        guard case .object(var bot) = BotWire.bot(fixture) else { return }
        bot["pinned"] = .bool(true)
        #expect(throws: RemoteClientError.invalidPayload) { try RemoteMapping.bot(.object(bot)) }
        #expect(throws: RemoteClientError.invalidPayload) { try RemoteMapping.bot(BotWire.bot(fixture, state: "sleeping")) }
        // A bot without a conversation yet.
        #expect(try RemoteMapping.bot(BotWire.bot(fixture, state: "not_ready", sessionID: .null)).sessionID == nil)
        #expect(throws: RemoteClientError.invalidPayload) {
            try RemoteMapping.botList(.object(["version": .int(2), "enabled": .bool(true), "revision": .string("r"), "bots": .array([])]))
        }
        #expect(throws: RemoteClientError.invalidPayload) {
            try RemoteMapping.botList(BotWire.list(fixture, bots: [BotWire.bot(fixture), BotWire.bot(fixture)]))
        }
        // Notes never carry the owner's words.
        guard case .object(var detail) = BotWire.detail(fixture) else { return }
        detail["notes"] = .array([.object(["at": .int(1), "part": .object(["type": .string("owner"), "id": .string(BotWire.partID),
                                                                          "text": .string("Hi")])])])
        #expect(throws: RemoteClientError.invalidPayload) { try RemoteMapping.botDetail(.object(detail)) }
        #expect(throws: RemoteClientError.invalidPayload) { try RemoteMapping.botAnswer(.object(["ask_id": .string(BotWire.askID), "status": .string("closed")])) }
    }
}

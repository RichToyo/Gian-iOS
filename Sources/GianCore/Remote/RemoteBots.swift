import Foundation

// Remote bots, `wire.bots_v1` (Gian-Dev docs/remote-bots.md, v1 as of
// 82da7f1; @gian/remote-protocol bots.ts). Every object is closed; a field
// the contract doesn't list is a protocol error.

extension WireValue {
    /// An optional field that is either absent or a value: the contract's
    /// optional fields are never sent as `null`.
    func presentOptional(_ key: String) throws -> WireValue? {
        guard case .object(let fields) = self, let value = fields[key] else { return nil }
        guard !value.isNull else { throw RemoteClientError.invalidPayload }
        return value
    }

    /// A non-empty string of at most `maximum` UTF-16 units.
    func nonEmptyString(_ key: String, maximum: Int = 16_384) throws -> String {
        let value = try string(key, maximum: maximum)
        guard !value.isEmpty else { throw RemoteClientError.invalidPayload }
        return value
    }

    /// Unix milliseconds.
    func unixDate(_ key: String) throws -> Date {
        Date(timeIntervalSince1970: Double(try integer(key)) / 1000)
    }

    func optionalUnixDate(_ key: String) throws -> Date? {
        self[key].isNull ? nil : try unixDate(key)
    }
}

extension RemoteMapping {
    static let botNameLimit = 256

    static func bot(_ value: WireValue) throws -> BotRecord {
        try value.closed(["id", "name", "icon", "color", "agent", "session_id", "state", "counts", "unread",
                          "unseen_messages", "active_workers", "last_activity_at"])
        let agent: BotAgent?
        if value["agent"].isNull { agent = nil } else {
            let wire = value["agent"]
            try wire.closed(["id", "name", "proxy"])
            agent = BotAgent(id: try wire.scoped("id"), name: try wire.nonEmptyString("name", maximum: botNameLimit),
                             pluginID: try wire.nonEmptyString("proxy", maximum: botNameLimit))
        }
        let counts = value["counts"]
        try counts.closed(["working", "needs_you", "watching"])
        return BotRecord(
            id: try value.scoped("id"),
            name: try value.nonEmptyString("name", maximum: botNameLimit),
            icon: try value.nonEmptyString("icon", maximum: botNameLimit),
            color: try value.nonEmptyString("color", maximum: botNameLimit),
            agent: agent,
            sessionID: value["session_id"].isNull ? nil : try value.scoped("session_id"),
            state: try enumeration(value, "state"),
            counts: BotCounts(working: try counts.integer("working"), needsYou: try counts.integer("needs_you"),
                              watching: try counts.integer("watching")),
            unread: try value.boolean("unread"),
            unseenMessages: try value.integer("unseen_messages"),
            activeWorkers: try value.integer("active_workers"),
            lastActivityAt: try value.optionalUnixDate("last_activity_at")
        )
    }

    static func botPart(_ value: WireValue) throws -> BotPart {
        switch try value.string("type", maximum: 32) {
        case "owner":
            try value.closed(["type", "id", "text"])
            // Empty when the message held only attachments (they ride on the item).
            return .owner(id: try value.identifier("id"), text: try value.string("text"))
        case "note":
            try value.closed(["type", "id", "tag", "text"], optional: ["session_id"])
            let session: SessionID? = try value.presentOptional("session_id") == nil ? nil : try value.scoped("session_id")
            return .note(id: try value.identifier("id"), tag: try enumeration(value, "tag"), text: try value.nonEmptyString("text"),
                         sessionID: session)
        case "task":
            try value.closed(["type", "id", "title"], optional: ["task_id"])
            let task: TaskID? = try value.presentOptional("task_id") == nil ? nil : try value.scoped("task_id")
            return .task(id: try value.identifier("id"), title: try value.nonEmptyString("title", maximum: botNameLimit), taskID: task)
        default:
            throw RemoteClientError.invalidPayload
        }
    }

    /// The `bot` field of a user transcript item.
    static func botMarker(_ value: WireValue) throws -> TranscriptBotMarker {
        try value.closed(["bot_id"], optional: ["parts"])
        let parts = try value.presentOptional("parts") == nil ? nil : try value.array("parts", maximum: 64).map(botPart)
        return TranscriptBotMarker(botID: try value.scoped("bot_id"), parts: parts)
    }

    static func botList(_ value: WireValue) throws -> BotDirectory {
        try value.closed(["version", "enabled", "revision", "bots"])
        _ = try value.integer("version", range: 1...1)
        let bots = try value.array("bots", maximum: 256).map(bot)
        guard Set(bots.map(\.id)).count == bots.count else { throw RemoteClientError.invalidPayload }
        return BotDirectory(enabled: try value.boolean("enabled"), revision: try value.nonEmptyString("revision"), bots: bots)
    }

    static func botDetail(_ value: WireValue) throws -> BotDetail {
        try value.closed(["version", "bot", "working", "last_seen_at", "pending", "asks", "tasks", "workers", "notes"])
        _ = try value.integer("version", range: 1...1)
        let pending = try value.array("pending", maximum: 64).map { entry in
            try entry.closed(["id", "text", "created_at", "state"], optional: ["error"])
            return BotPendingMessage(id: try entry.identifier("id"), text: try entry.nonEmptyString("text"),
                createdAt: try entry.unixDate("created_at"), state: try enumeration(entry, "state"),
                error: try entry.presentOptional("error") == nil ? nil : try entry.nonEmptyString("error"))
        }
        let asks = try value.array("asks", maximum: 32).map { ask in
            try ask.closed(["id", "question", "options", "task_title", "session_id", "created_at"])
            let options = try ask.array("options", maximum: 16).map { option -> String in
                guard case .string(let text) = option, !text.isEmpty, text.utf16.count <= botNameLimit else {
                    throw RemoteClientError.invalidPayload
                }
                return text
            }
            return BotAsk(id: try ask.scoped("id"), question: try ask.nonEmptyString("question"), options: options,
                taskTitle: ask["task_title"].isNull ? nil : try ask.nonEmptyString("task_title", maximum: botNameLimit),
                sessionID: ask["session_id"].isNull ? nil : try ask.scoped("session_id"),
                createdAt: try ask.unixDate("created_at"))
        }
        let tasks = try value.array("tasks", maximum: 32).map { task in
            try task.closed(["id", "title", "state", "step", "workers", "updated_at"])
            var step: BotTaskStep?
            if !task["step"].isNull {
                let wire = task["step"]
                try wire.closed(["index", "total", "title"])
                step = BotTaskStep(index: try wire.integer("index", range: 1...9_007_199_254_740_991),
                    total: try wire.integer("total", range: 1...9_007_199_254_740_991),
                    title: try wire.nonEmptyString("title", maximum: botNameLimit))
            }
            let workers = task["workers"]
            try workers.closed(["active", "total"])
            return BotTask(id: try task.identifier("id"), title: try task.nonEmptyString("title", maximum: botNameLimit),
                state: try enumeration(task, "state"), step: step, activeWorkers: try workers.integer("active"),
                totalWorkers: try workers.integer("total"), updatedAt: try task.unixDate("updated_at"))
        }
        let workers = try value.array("workers", maximum: 32).map { worker in
            try worker.closed(["session_id", "title", "status", "awaiting_reply", "updated_at"])
            return BotWorker(sessionID: try worker.scoped("session_id"),
                title: try worker.nonEmptyString("title", maximum: botNameLimit), status: try enumeration(worker, "status"),
                awaitingReply: try worker.boolean("awaiting_reply"), updatedAt: try worker.unixDate("updated_at"))
        }
        let notes = try value.array("notes", maximum: 64).map { note in
            try note.closed(["at", "part"])
            let part = try botPart(note["part"])
            // Notes never carry the owner's words.
            if case .owner = part { throw RemoteClientError.invalidPayload }
            return BotNote(at: try note.unixDate("at"), part: part)
        }
        guard Set(asks.map(\.id)).count == asks.count, Set(pending.map(\.id)).count == pending.count else {
            throw RemoteClientError.invalidPayload
        }
        return BotDetail(bot: try bot(value["bot"]), working: try value.boolean("working"),
            lastSeenAt: try value.optionalUnixDate("last_seen_at"), pending: pending, asks: asks, tasks: tasks,
            workers: workers, notes: notes)
    }

    static func botAnswer(_ value: WireValue, askID: BotAskID? = nil) throws {
        try value.closed(["ask_id", "status"])
        let answered = try value.identifier("ask_id")
        guard try value.string("status", maximum: 32) == "answered",
              askID.map({ $0.rawValue == answered }) ?? true else { throw RemoteClientError.invalidPayload }
    }
}

extension LiveGianClientService {
    /// The feature is effective only with `wire.session_directory_v1` on the
    /// same connection; otherwise no `bots.*` method may be called.
    func botsEffective(_ relay: RemoteRelay?) -> Bool {
        guard let relay else { return false }
        return relay.features.contains(.botsV1) && relay.features.contains(.sessionDirectoryV1)
    }

    public func listBots(scope: ClientScope) async -> BotListResponse {
        do {
            guard botsEffective(try requireConnection(scope)) else { return .unsupported }
            try requireCapability(.sessionRead, scope: scope)
            let captured = epoch
            let result = try await rpc(scope: scope, method: "bots.list", params: .object([:]))
            try checkEpoch(captured)
            return .list(try RemoteMapping.botList(result))
        } catch {
            let safe = note(error)
            return safe == .capabilityDenied ? .denied : .failed(safe.safeDescription)
        }
    }

    public func readBot(scope: ClientScope, botID: BotID) async -> BotReadResponse {
        do {
            guard botsEffective(try requireConnection(scope)) else { return .unsupported }
            try requireCapability(.sessionRead, scope: scope)
            let captured = epoch
            let result = try await rpc(scope: scope, method: "bots.read", params: .object(["bot_id": .string(botID.rawValue)]))
            try checkEpoch(captured)
            let detail = try RemoteMapping.botDetail(result)
            guard detail.bot.id == botID else { throw RemoteClientError.integrity }
            return .detail(detail)
        } catch {
            let safe = note(error)
            if safe == .capabilityDenied { return .denied }
            if safe == .server(code: "RESOURCE_NOT_FOUND", retryAfter: nil) { return .notFound }
            return .failed(safe.safeDescription)
        }
    }

    public func answerBot(scope: ClientScope, request: BotAnswerRequest) async -> CommandDispatchResponse {
        let answer = request.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty, request.answer.count <= BotAnswerRequest.answerLimit else {
            return .failed(request.commandID, message: "Write an answer of at most \(BotAnswerRequest.answerLimit) characters.")
        }
        do {
            guard botsEffective(try requireConnection(scope)) else {
                return .failed(request.commandID, message: RemoteClientError.unsupported.safeDescription)
            }
        } catch { return .failed(request.commandID, message: note(error).safeDescription) }
        return await dispatchCommand(scope: scope, id: request.commandID, method: "bots.answer", params: .object([
            "bot_id": .string(request.botID.rawValue), "ask_id": .string(request.askID.rawValue), "answer": .string(request.answer),
        ]), capability: .sessionSend)
    }

    public func lookUpSession(scope: ClientScope, sessionID: SessionID) async -> SessionLookupResponse {
        do {
            guard try requireConnection(scope).features.contains(.sessionDirectoryV1) else { return .unsupported }
            try requireCapability(.sessionRead, scope: scope)
            let captured = epoch
            let outcome = try await subscribe(scope: scope, sessionID: sessionID, epoch: captured, fence: sessionFence(sessionID))
            if outcome.waiting { requestSubscriptionRefresh(scope: scope) }
            guard let session = outcome.session, session.id == sessionID else { return .failed(RemoteClientError.invalidPayload.safeDescription) }
            return .session(session)
        } catch {
            let safe = note(error)
            if safe == .capabilityDenied || safe == .server(code: "RESOURCE_NOT_FOUND", retryAfter: nil) { return .unavailable }
            return .failed(safe.safeDescription)
        }
    }

    /// `bots.changed`: a live-only hint (no canonical sequence, never replayed).
    func receiveBotsChanged(_ message: WireValue, scope: ClientScope) throws {
        guard botsEffective(relay) else { throw RemoteClientError.invalidPayload }
        try message.closed(["type", "version", "host_generation", "revision"])
        _ = try message.integer("version", range: 1...1)
        let generation: HostGenerationID = try message.scoped("host_generation")
        let revision = try message.nonEmptyString("revision")
        guard generation.rawValue == relay?.generation else { throw RemoteClientError.integrity }
        emit(.botsChanged(generation: generation, revision: revision), scope: scope)
    }
}

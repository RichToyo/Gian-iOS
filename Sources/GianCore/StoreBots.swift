import Foundation

/// How a read of the Host's bots ended (see `refreshBots`).
enum BotsRefreshOutcome: Equatable {
    case complete
    /// Not now: no Host, not caught up, offline.
    case blocked
    /// Something newer (another Host, another read) overtook it.
    case stale
    case failed
}

extension GianClientStore {
    /// The bot whose conversation `id` is, while the Host's bots are on.
    func botForSession(_ id: SessionID) -> BotRecord? { state.bots.bot(forSession: id) }

    /// Keeps the open bot chat on the conversation on screen, and the bots'
    /// unread flags on what was read here (as the conversation rows do).
    /// Called by every reprojection.
    func projectBots() {
        if case .conversation(let id) = state.navigation.destination, let bot = state.bots.bot(forSession: id) {
            if state.botChat?.botID != bot.id || state.botChat?.sessionID != id {
                state.botChat = BotChatState(botID: bot.id, sessionID: id)
                botDetailPending = true
            }
        } else if state.botChat != nil {
            state.botChat = nil
            botDetailPending = false
        }
        guard state.bots.bots.contains(where: \.unread) else { return }
        for index in state.bots.bots.indices where state.bots.bots[index].unread {
            guard let id = state.bots.bots[index].sessionID else { continue }
            let session = sessions.first { $0.id == id }
            let activity = session.map(ReadMarks.activity) ?? state.bots.bots[index].lastActivityAt
            if currentSessionID == id || readMarks.covers(id, activity: activity) { state.bots.bots[index].unread = false }
        }
    }

    /// `bots.changed`: re-read the list (and the open bot chat) unless the
    /// list read here is already at that revision.
    func noteBotsChanged(revision: String) -> GianDispatchResult {
        if state.bots.support != .unknown, state.bots.revision == revision { return .applied }
        botsRefreshPending = true
        if state.botChat != nil { botDetailPending = true }
        return .applied
    }

    /// Reads what is pending: `bots.list`, then `bots.read` for the open bot
    /// chat. Reads only; safe to repeat.
    func refreshBots() async -> BotsRefreshOutcome {
        guard let scope = readyScope(), directoryReadyForRecovery() else { return .blocked }
        let token = epoch
        if botsRefreshPending {
            botsRefreshPending = false
            botsReadSequence += 1
            let sequence = botsReadSequence
            let response = await service.listBots(scope: scope)
            guard responseIsCurrent(token), readyScope() == scope, sequence == botsReadSequence else { return .stale }
            switch response {
            case .list(let directory):
                state.bots = BotsProjection(support: directory.enabled ? .enabled : .disabled, revision: directory.revision,
                                            bots: directory.enabled ? directory.bots : [])
            case .unsupported, .denied:
                state.bots = BotsProjection(support: .unsupported)
            case .failed:
                botsRefreshPending = true
                return .failed
            }
            reproject()
            schedulePersistence()
        }
        guard botDetailPending else { return .complete }
        botDetailPending = false
        guard let chat = state.botChat else { return .complete }
        let response = await service.readBot(scope: scope, botID: chat.botID)
        guard responseIsCurrent(token), readyScope() == scope, state.botChat?.botID == chat.botID,
              state.botChat?.sessionID == chat.sessionID else { return .stale }
        switch response {
        case .detail(let detail):
            state.botChat?.detail = detail
            state.botChat?.failure = nil
            // The list's row follows the newer read.
            if let index = state.bots.bots.firstIndex(where: { $0.id == detail.bot.id }) {
                state.bots.bots[index] = detail.bot
            }
            pruneBotChat()
            reproject()
        case .notFound, .denied, .unsupported:
            // Gone, no longer visible, or assistants were turned off: the
            // list says which.
            state.botChat?.detail = nil
            botsRefreshPending = true
        case .failed(let message):
            state.botChat?.failure = message
            botDetailPending = true
            return .failed
        }
        return .complete
    }

    /// What the reducer runs for `.refreshBots`.
    func refreshBotsNow() async -> GianDispatchResult {
        guard readyScope() != nil else { return reject(.notAuthorized) }
        botsRefreshPending = true
        if state.botChat != nil { botDetailPending = true }
        switch await refreshBots() {
        case .complete: return .applied
        case .blocked: return reject(.mutationsDisabled)
        case .stale: return reject(.staleOperation)
        case .failed: return reject(.notFound)
        }
    }

    /// Drops messages sent from here once the Host lists them (pending) or
    /// the transcript has them (an `owner` part with the same id).
    func pruneBotChat() {
        guard let chat = state.botChat else { return }
        let known = Set(chat.detail?.pending.map(\.id) ?? []).union(ownerPartIDs(in: state.conversation?.items ?? []))
        state.botChat?.localSends.removeAll { send in
            if case .sent = send.phase { return known.contains(send.id) }
            return false
        }
        let asks = Set(chat.detail?.asks.map(\.id) ?? [])
        state.botChat?.answers = chat.answers.filter { asks.contains($0.key) }
        let failed = Set(chat.detail?.pending.filter { $0.state == .failed }.map(\.id) ?? [])
        state.botChat?.resent = chat.resent.intersection(failed)
    }

    func ownerPartIDs(in items: [TranscriptItem]) -> Set<String> {
        var ids = Set<String>()
        for item in items {
            for part in item.bot?.parts ?? [] { if case .owner(let id, _) = part { ids.insert(id) } }
        }
        return ids
    }

    /// A message the composer just sent to the open bot chat: shown as sent
    /// until the Host's next read lists it.
    func noteBotSend(deliveryID: String?, text: String, session: SessionID) {
        guard state.botChat?.sessionID == session else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let deliveryID, !trimmed.isEmpty, state.botChat?.localSends.contains(where: { $0.id == deliveryID }) == false {
            state.botChat?.localSends.append(BotLocalSend(id: deliveryID, text: text, createdAt: clock.now(), phase: .sent))
        }
        botDetailPending = true
    }

    func openBot(_ id: BotID) async -> GianDispatchResult {
        guard readyScope() != nil else { return reject(.notAuthorized) }
        guard let bot = state.bots.bot(id), let session = bot.sessionID else { return reject(.notFound) }
        return await openConversation(session)
    }

    /// Opens a conversation, asking the Host for one the directory hasn't
    /// listed here (`session.subscribe`), as Remote Web does.
    func openConversation(_ id: SessionID) async -> GianDispatchResult {
        if (sessions + searchHits).contains(where: { $0.id == id && $0.authorized && !$0.archived }) {
            return await selectConversation(id)
        }
        guard let scope = readyScope() else { return reject(.notAuthorized) }
        guard !deniedSessionAccess.contains(id), !sessionAccessOverflow else { return reject(.notFound) }
        guard state.localConnectivity == .available, state.connection == .online else { return reject(.mutationsDisabled) }
        let token = epoch
        let navigation = navigationEpoch
        let response = await service.lookUpSession(scope: scope, sessionID: id)
        guard responseIsCurrent(token), readyScope() == scope, navigation == navigationEpoch else { return reject(.staleOperation) }
        switch response {
        case .session(let record):
            guard record.id == id, record.hostID == scope.host, record.authorized, !record.archived else { return reject(.notFound) }
            upsertSession(record)
            guard sessions.contains(where: { $0.id == id && $0.authorized && !$0.archived }) else { return reject(.notFound) }
            return await selectConversation(id)
        case .unavailable: return reject(.notFound)
        case .unsupported: return reject(.capabilityUnsupported)
        case .failed: return reject(.mutationsDisabled)
        }
    }

    func answerBotAsk(_ askID: BotAskID, answer raw: String) async -> GianDispatchResult {
        // Settle first, as answering a card does.
        _ = await settleMutations()
        guard let scope = readyScope(), let chat = state.botChat,
              chat.detail?.asks.contains(where: { $0.id == askID }) == true else { return reject(.notFound) }
        let answer = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty, answer.utf16.count <= BotAnswerRequest.answerLimit else { return reject(.emptyDraft) }
        if chat.answers[askID] == .sending { return reject(.operationInFlight) }
        if chat.answers[askID] == .answered { return .applied }
        guard mutationsAllowed() else { return reject(.mutationsDisabled) }
        if let code = requireCapability(.sessionSend) { return reject(code) }
        state.botChat?.answers[askID] = .sending
        let token = epoch
        let response = await service.answerBot(scope: scope,
            request: BotAnswerRequest(commandID: mint(), botID: chat.botID, askID: askID, answer: answer))
        guard responseIsCurrent(token), state.botChat?.botID == chat.botID else { return reject(.staleOperation) }
        switch response {
        case .succeeded:
            state.botChat?.answers[askID] = .answered
            botDetailPending = true
        case .failed(_, let message):
            state.botChat?.answers[askID] = .failed(message)
        case .unknownOutcome:
            // Answering again with the same words is a no-op on the Host.
            state.botChat?.answers[askID] = .failed("The Host didn't confirm the answer. Try again.")
        }
        return .applied
    }

    /// "Send again" for a message the bot didn't get: a new `session.send`
    /// of the same words.
    func resendBotMessage(_ id: String) async -> GianDispatchResult {
        guard let scope = readyScope(), let chat = state.botChat else { return reject(.notFound) }
        let text: String
        if let pending = chat.detail?.pending.first(where: { $0.id == id && $0.state == .failed }), !chat.resent.contains(id) {
            text = pending.text
        } else if let local = chat.localSends.first(where: { $0.id == id }), case .failed = local.phase {
            text = local.text
        } else { return reject(.notFound) }
        guard await settleMutations() else { return reject(.mutationsDisabled) }
        if let code = requireCapability(.sessionSend) { return reject(code) }
        let commandID: CommandID = mint()
        let localID = "local-\(commandID.rawValue)"
        state.botChat?.resent.insert(id)
        state.botChat?.localSends.removeAll { $0.id == id }
        state.botChat?.localSends.append(BotLocalSend(id: localID, text: text, createdAt: clock.now(), phase: .sending))
        let token = epoch
        let response = await service.sendMessage(scope: scope, request: SessionSendRequest(
            commandID: commandID, sessionID: chat.sessionID, text: text, attachmentIDs: [], busy: nil, translation: nil))
        guard responseIsCurrent(token), state.botChat?.sessionID == chat.sessionID,
              let index = state.botChat?.localSends.firstIndex(where: { $0.id == localID }) else { return reject(.staleOperation) }
        switch response {
        case .succeeded(let success):
            state.botChat?.localSends[index].phase = .sent
            if let delivery = success.deliveryID { state.botChat?.localSends[index].id = delivery }
            botDetailPending = true
        case .failed(_, let message):
            state.botChat?.localSends[index].phase = .failed(message)
        case .unknownOutcome:
            state.botChat?.localSends[index].phase = .failed("The Host didn't confirm it. It may have been sent.")
        }
        pruneBotChat()
        return .applied
    }

    /// A new Host or account starts without the last one's bots.
    func resetBots() {
        state.bots = .unknown
        state.botChat = nil
        botsRefreshPending = false
        botDetailPending = false
        botsReadSequence += 1
    }
}

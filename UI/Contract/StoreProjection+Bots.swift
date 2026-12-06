import Foundation
import GianCore

extension StoreProjection {
    // MARK: - Bots list

    /// The Bots rows, in the Host's order (newest activity first).
    static func botRows(_ state: GianClientState) -> [BotRowItem] {
        state.bots.visible.map { bot in
            BotRowItem(
                id: bot.id,
                name: bot.name,
                appearance: BotAppearance(icon: bot.icon, color: bot.color),
                agentName: bot.agent?.name,
                status: BotStatusWord(bot.state),
                unread: bot.unread,
                sessionID: bot.sessionID
            )
        }
    }

    /// Conversations the Bots rows stand for: not listed twice below.
    static func botSessionIDs(_ state: GianClientState) -> Set<SessionID> {
        Set(state.bots.visible.compactMap(\.sessionID))
    }

    // MARK: - Bot chat

    /// The open bot chat's header, questions and Activity.
    static func botChat(_ state: GianClientState, sessionID: SessionID) -> BotChatPresentation? {
        guard let chat = state.botChat, chat.sessionID == sessionID, let listed = state.bots.bot(chat.botID) else { return nil }
        let bot = chat.detail?.bot ?? listed
        let titles = Dictionary((chat.detail?.workers ?? []).map { ($0.sessionID, $0.title) }, uniquingKeysWith: { first, _ in first })
        let asks = (chat.detail?.asks ?? []).compactMap { ask -> BotAskItem? in
            let phase = chat.answers[ask.id]
            // Answered here: gone until the Host's next read says otherwise.
            if phase == .answered { return nil }
            return BotAskItem(id: ask.id, question: ask.question, options: ask.options, taskTitle: ask.taskTitle,
                              workerSessionID: ask.sessionID, workerTitle: ask.sessionID.flatMap { titles[$0] }, phase: phase)
        }
        return BotChatPresentation(
            id: bot.id,
            name: bot.name,
            appearance: BotAppearance(icon: bot.icon, color: bot.color),
            agentName: bot.agent?.name,
            pill: BotActivityPill.text(bot.counts, paused: bot.state == .paused),
            status: BotStatusWord(bot.state),
            asks: asks,
            tasks: chat.detail?.tasks ?? [],
            workers: chat.detail?.workers ?? [],
            watching: bot.counts.watching,
            isLoading: chat.detail == nil && chat.failure == nil,
            failure: chat.detail == nil ? chat.failure : nil
        )
    }

    /// What the transcript of the conversation on screen needs about bots:
    /// the bot chat's own lines, or who a Worker's task message is from.
    static func botTranscriptContext(_ state: GianClientState, sessionID: SessionID, items: [TranscriptItem],
                                     hasOlder: Bool) -> BotTranscriptContext? {
        var senders: [BotID: BotSender] = [:]
        for item in items {
            guard let marker = item.bot, marker.parts == nil, senders[marker.botID] == nil else { continue }
            if let bot = state.bots.bot(marker.botID) {
                senders[marker.botID] = BotSender(name: bot.name, appearance: BotAppearance(icon: bot.icon, color: bot.color))
            }
        }
        let chat = state.botChat.flatMap { chat -> BotChatContext? in
            guard chat.sessionID == sessionID, state.bots.bot(chat.botID) != nil else { return nil }
            return BotChatContext(notes: botNotes(chat.detail?.notes ?? [], items: items, hasOlder: hasOlder),
                                  pending: botPending(chat, items: items),
                                  working: chat.detail?.working ?? false,
                                  lastSeenAt: chat.detail?.lastSeenAt)
        }
        if senders.isEmpty, chat == nil { return nil }
        return BotTranscriptContext(senders: senders, chat: chat)
    }

    /// The bot's record lines to show among the transcript items: not one a
    /// loaded delivery already carries, and none older than the oldest
    /// loaded item while older pages remain.
    static func botNotes(_ notes: [BotNote], items: [TranscriptItem], hasOlder: Bool) -> [BotNote] {
        let shown = Set(items.flatMap { $0.bot?.parts?.map(\.id) ?? [] })
        let oldest = items.map(\.timestamp).min()
        return notes.filter { note in
            if shown.contains(note.part.id) { return false }
            if case .owner = note.part { return false }
            if hasOlder, let oldest, note.at < oldest { return false }
            return true
        }.sorted { $0.at < $1.at }
    }

    /// The owner's messages the bot doesn't have yet: the Host's pending
    /// ones, then those sent from here it doesn't list yet. Not ones the
    /// transcript already has, nor failed ones sent again from here.
    static func botPending(_ chat: BotChatState, items: [TranscriptItem]) -> [BotPendingRow] {
        var delivered = Set<String>()
        for item in items {
            for part in item.bot?.parts ?? [] { if case .owner(let id, _) = part { delivered.insert(id) } }
        }
        let hostPending = chat.detail?.pending ?? []
        let listed = Set(hostPending.map(\.id))
        var rows = hostPending.filter { !delivered.contains($0.id) && !chat.resent.contains($0.id) }.map { message in
            BotPendingRow(id: message.id, text: message.text, phase: {
                switch message.state {
                case .sent: .sent
                case .failed: .failed(message.error)
                case .cancelled: .cancelled
                }
            }(), createdAt: message.createdAt)
        }
        rows += chat.localSends.filter { !listed.contains($0.id) && !delivered.contains($0.id) }.map { send in
            BotPendingRow(id: send.id, text: send.text, phase: {
                switch send.phase {
                case .sending: .sending
                case .sent: .sent
                case .failed(let message): .failed(message)
                }
            }(), createdAt: send.createdAt)
        }
        return rows.sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt }
    }
}

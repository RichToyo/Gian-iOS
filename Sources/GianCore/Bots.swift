import Foundation

// Remote bots (`wire.bots_v1`, Gian-Dev docs/remote-bots.md). A bot is a
// personal assistant with one ongoing conversation the owner messages like a
// chat app; it starts Worker conversations (ordinary conversations), answers
// their approvals and follows up. These are the values the Host sends about
// bots, as this app keeps them.

/// The row's status word (`RemoteBot.state`), computed by the Host the way
/// desktop Messages does it.
public enum BotState: String, Sendable, Equatable, Codable, CaseIterable {
    case notReady = "not_ready"
    case paused
    case needsYou = "needs_you"
    case working
    case failed
    case done
    /// No word is shown (never "Idle").
    case idle
}

/// The bot's Activity pill: tasks working, items needing the owner,
/// Automations and connectors it watches.
public struct BotCounts: Sendable, Equatable, Codable {
    public var working: Int
    public var needsYou: Int
    public var watching: Int

    public init(working: Int = 0, needsYou: Int = 0, watching: Int = 0) {
        self.working = working
        self.needsYou = needsYou
        self.watching = watching
    }
}

/// The bot's own Agent (same ids as a session's Agent).
public struct BotAgent: Sendable, Equatable, Codable {
    public var id: AgentID
    public var name: String
    public var pluginID: String

    public init(id: AgentID, name: String, pluginID: String) {
        self.id = id
        self.name = name
        self.pluginID = pluginID
    }
}

/// One bot as `bots.list` (and `bots.read`) describe it.
public struct BotRecord: Sendable, Equatable, Codable, Identifiable {
    public var id: BotID
    public var name: String
    /// A Lucide icon name from the Host's set; clients render `bot` for one
    /// they don't know.
    public var icon: String
    /// A colour name from the Host's palette; clients render `plum` for one
    /// they don't know.
    public var color: String
    /// Nil when the bot's Agent is gone.
    public var agent: BotAgent?
    /// The bot's conversation; nil before it exists (`notReady`).
    public var sessionID: SessionID?
    public var state: BotState
    public var counts: BotCounts
    public var unread: Bool
    /// Owner messages the bot has not received yet.
    public var unseenMessages: Int
    /// Workers running now.
    public var activeWorkers: Int
    public var lastActivityAt: Date?

    public init(
        id: BotID,
        name: String,
        icon: String = "bot",
        color: String = "plum",
        agent: BotAgent? = nil,
        sessionID: SessionID? = nil,
        state: BotState = .idle,
        counts: BotCounts = BotCounts(),
        unread: Bool = false,
        unseenMessages: Int = 0,
        activeWorkers: Int = 0,
        lastActivityAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.color = color
        self.agent = agent
        self.sessionID = sessionID
        self.state = state
        self.counts = counts
        self.unread = unread
        self.unseenMessages = unseenMessages
        self.activeWorkers = activeWorkers
        self.lastActivityAt = lastActivityAt
    }
}

/// Who or what a line in a bot's conversation came from.
public enum BotTag: String, Sendable, Equatable, Codable, CaseIterable {
    case you, worker, approval
    case needsYou = "needs_you"
    case work
    case followUp = "follow_up"
    case memory, connector, bot, gian
}

/// What one delivery into a bot's conversation carried, or one entry of the
/// bot's own record. `id` is the bot event id; an `owner` part's id is the
/// `delivery_id` that `session.send` returned.
public enum BotPart: Sendable, Equatable, Codable, Identifiable {
    /// The owner's words, exactly as typed; empty when the message held only
    /// attachments (they ride on the transcript item).
    case owner(id: String, text: String)
    /// One line: a Worker's report, an approval the bot gave, a follow-up…
    /// `sessionID` is the Worker conversation it is about.
    case note(id: String, tag: BotTag, text: String, sessionID: SessionID?)
    /// The bot (or the owner) started a task.
    case task(id: String, title: String, taskID: TaskID?)

    public var id: String {
        switch self {
        case .owner(let id, _), .note(let id, _, _, _), .task(let id, _, _): id
        }
    }
}

/// The `bot` field of a user transcript item. In the bot's conversation it
/// carries the delivery's `parts`; in a Worker's conversation the bot's task
/// message carries no parts.
public struct TranscriptBotMarker: Sendable, Equatable, Codable {
    public var botID: BotID
    public var parts: [BotPart]?

    public init(botID: BotID, parts: [BotPart]?) {
        self.botID = botID
        self.parts = parts
    }
}

public enum BotPendingState: String, Sendable, Equatable, Codable {
    /// Gian has it; the bot doesn't yet.
    case sent
    /// Not delivered.
    case failed
    case cancelled
}

/// An owner message not in the transcript yet.
public struct BotPendingMessage: Sendable, Equatable, Codable, Identifiable {
    /// The `session.send` delivery id, and later the `owner` part's id.
    public var id: String
    public var text: String
    public var createdAt: Date
    public var state: BotPendingState
    /// Why it failed (redacted by the Host).
    public var error: String?

    public init(id: String, text: String, createdAt: Date, state: BotPendingState, error: String? = nil) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.state = state
        self.error = error
    }
}

/// An open question the bot asks the owner (Needs you).
public struct BotAsk: Sendable, Equatable, Codable, Identifiable {
    public var id: BotAskID
    public var question: String
    /// Suggested answers; free text is allowed too.
    public var options: [String]
    public var taskTitle: String?
    /// The Worker conversation it concerns.
    public var sessionID: SessionID?
    public var createdAt: Date

    public init(id: BotAskID, question: String, options: [String] = [], taskTitle: String? = nil,
                sessionID: SessionID? = nil, createdAt: Date) {
        self.id = id
        self.question = question
        self.options = options
        self.taskTitle = taskTitle
        self.sessionID = sessionID
        self.createdAt = createdAt
    }
}

public enum BotTaskState: String, Sendable, Equatable, Codable {
    case working
    case needsYou = "needs_you"
    case waiting
}

public struct BotTaskStep: Sendable, Equatable, Codable {
    public var index: Int
    public var total: Int
    public var title: String

    public init(index: Int, total: Int, title: String) {
        self.index = index
        self.total = total
        self.title = title
    }
}

/// One unfinished task of the bot (the compact Activity).
public struct BotTask: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var title: String
    public var state: BotTaskState
    /// "Step 2 of 4 · …"
    public var step: BotTaskStep?
    public var activeWorkers: Int
    public var totalWorkers: Int
    public var updatedAt: Date

    public init(id: String, title: String, state: BotTaskState, step: BotTaskStep? = nil,
                activeWorkers: Int = 0, totalWorkers: Int = 0, updatedAt: Date) {
        self.id = id
        self.title = title
        self.state = state
        self.step = step
        self.activeWorkers = activeWorkers
        self.totalWorkers = totalWorkers
        self.updatedAt = updatedAt
    }
}

public enum BotWorkerStatus: String, Sendable, Equatable, Codable {
    case active, completed, failed, stopped, unknown
}

/// One Worker conversation the bot started; it opens as an ordinary chat.
public struct BotWorker: Sendable, Equatable, Codable, Identifiable {
    public var sessionID: SessionID
    public var title: String
    public var status: BotWorkerStatus
    /// Its last turn ended by asking something.
    public var awaitingReply: Bool
    public var updatedAt: Date
    public var id: SessionID { sessionID }

    public init(sessionID: SessionID, title: String, status: BotWorkerStatus, awaitingReply: Bool = false, updatedAt: Date) {
        self.sessionID = sessionID
        self.title = title
        self.status = status
        self.awaitingReply = awaitingReply
        self.updatedAt = updatedAt
    }
}

/// A line of the bot's own record the transcript doesn't carry, shown at its
/// time among the transcript items (a `note` or `task`, never `owner`).
public struct BotNote: Sendable, Equatable, Codable {
    public var at: Date
    public var part: BotPart

    public init(at: Date, part: BotPart) {
        self.at = at
        self.part = part
    }
}

/// `bots.read`: everything a bot's IM chat needs beside the transcript.
public struct BotDetail: Sendable, Equatable, Codable {
    public var bot: BotRecord
    /// "Working on it…" under the owner's last message.
    public var working: Bool
    /// When the bot last received an owner message ("Seen 14:02").
    public var lastSeenAt: Date?
    /// Oldest first.
    public var pending: [BotPendingMessage]
    /// Oldest first.
    public var asks: [BotAsk]
    /// Newest activity first.
    public var tasks: [BotTask]
    /// Newest first.
    public var workers: [BotWorker]
    /// Oldest first.
    public var notes: [BotNote]

    public init(bot: BotRecord, working: Bool = false, lastSeenAt: Date? = nil, pending: [BotPendingMessage] = [],
                asks: [BotAsk] = [], tasks: [BotTask] = [], workers: [BotWorker] = [], notes: [BotNote] = []) {
        self.bot = bot
        self.working = working
        self.lastSeenAt = lastSeenAt
        self.pending = pending
        self.asks = asks
        self.tasks = tasks
        self.workers = workers
        self.notes = notes
    }
}

/// `bots.list`.
public struct BotDirectory: Sendable, Equatable, Codable {
    /// The Host's assistants switch.
    public var enabled: Bool
    /// Changes whenever `bots.changed` is sent.
    public var revision: String
    /// Newest activity first.
    public var bots: [BotRecord]

    public init(enabled: Bool, revision: String, bots: [BotRecord]) {
        self.enabled = enabled
        self.revision = revision
        self.bots = bots
    }
}

public enum BotsSupport: String, Sendable, Equatable, Codable {
    /// Not read from this Host yet.
    case unknown
    /// The Host (or this connection) doesn't offer bots, or the device may
    /// not read them: no Bots UI at all.
    case unsupported
    /// The Host's assistants are switched off: no Bots UI, and a former bot
    /// conversation is an ordinary one.
    case disabled
    case enabled
}

/// The current Host's bots as last read (kept with the Host's local history,
/// so a cached list shows them before the connection is back).
public struct BotsProjection: Sendable, Equatable, Codable {
    public var support: BotsSupport
    public var revision: String?
    public var bots: [BotRecord]

    public init(support: BotsSupport, revision: String? = nil, bots: [BotRecord] = []) {
        self.support = support
        self.revision = revision
        self.bots = bots
    }

    public static let unknown = BotsProjection(support: .unknown)

    /// Bots to show: none unless the Host's assistants are on.
    public var visible: [BotRecord] { support == .enabled ? bots : [] }

    /// The bot whose conversation this is, while bots are on.
    public func bot(forSession id: SessionID) -> BotRecord? {
        visible.first { $0.sessionID == id }
    }

    public func bot(_ id: BotID) -> BotRecord? {
        visible.first { $0.id == id }
    }
}

/// A message sent from this device to a bot that the Host's `bots.read`
/// doesn't list yet (or a "Send again" still on its way).
public struct BotLocalSend: Sendable, Equatable, Identifiable {
    public enum Phase: Sendable, Equatable {
        case sending
        case sent
        case failed(String)
    }

    /// The delivery id once known; a local id while sending.
    public var id: String
    public var text: String
    public var createdAt: Date
    public var phase: Phase

    public init(id: String, text: String, createdAt: Date, phase: Phase) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.phase = phase
    }
}

public enum BotAnswerPhase: Sendable, Equatable {
    case sending
    /// Answered here; the card goes once the Host's next read drops it.
    case answered
    case failed(String)
}

/// The open bot chat: the bot's conversation is the conversation on screen.
public struct BotChatState: Sendable, Equatable {
    public var botID: BotID
    public var sessionID: SessionID
    /// The last `bots.read`; nil until it answers.
    public var detail: BotDetail?
    /// Why the last read failed, while nothing newer is known.
    public var failure: String?
    public var localSends: [BotLocalSend]
    public var answers: [BotAskID: BotAnswerPhase]
    /// Failed messages sent again from here: no longer offered.
    public var resent: Set<String>

    public init(botID: BotID, sessionID: SessionID, detail: BotDetail? = nil, failure: String? = nil,
                localSends: [BotLocalSend] = [], answers: [BotAskID: BotAnswerPhase] = [:], resent: Set<String> = []) {
        self.botID = botID
        self.sessionID = sessionID
        self.detail = detail
        self.failure = failure
        self.localSends = localSends
        self.answers = answers
        self.resent = resent
    }
}

// MARK: - Service

public enum BotListResponse: Sendable, Equatable {
    case list(BotDirectory)
    /// The connection didn't negotiate `wire.bots_v1` together with
    /// `wire.session_directory_v1`: no `bots.*` call was made.
    case unsupported
    /// The device has no `session.read`.
    case denied
    case failed(String)
}

public enum BotReadResponse: Sendable, Equatable {
    case detail(BotDetail)
    case unsupported
    /// Assistants are off or the grant is missing.
    case denied
    /// Unknown or no longer visible bot.
    case notFound
    case failed(String)
}

public struct BotAnswerRequest: Sendable, Equatable {
    public var commandID: CommandID
    public var botID: BotID
    public var askID: BotAskID
    public var answer: String

    /// The protocol's answer bound.
    public static let answerLimit = 8000

    public init(commandID: CommandID, botID: BotID, askID: BotAskID, answer: String) {
        self.commandID = commandID
        self.botID = botID
        self.askID = askID
        self.answer = answer
    }
}

/// A conversation looked up by id (`session.subscribe`), for one the
/// directory hasn't listed here: a bot's conversation or a Worker.
public enum SessionLookupResponse: Sendable, Equatable {
    case session(SessionRecord)
    /// Unknown, or not one this device may open.
    case unavailable
    case unsupported
    case failed(String)
}

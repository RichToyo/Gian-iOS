import Foundation
import GianCore

// Presentation values for bots (`wire.bots_v1`): the Bots rows at the top of
// the conversation list, the bot's IM chat (its header, Activity, questions)
// and the rows its transcript adds. Pure values; see StoreProjection+Bots.

// MARK: - Look

/// A bot's icon: the Host names a Lucide icon from a curated set
/// (`@gian/shared` BOT_ICONS); each maps to the closest SF Symbol. An icon
/// this app doesn't know renders as `bot` does.
enum BotIcon {
    static let fallbackName = "bot"

    static func symbol(for name: String) -> String {
        symbols[name] ?? symbols[fallbackName]!
    }

    /// Every Host icon name, with its SF Symbol.
    static let symbols: [String: String] = [
        "bot": "cpu",
        "sparkles": "sparkles",
        "brain": "brain",
        "inbox": "tray",
        "mail": "envelope",
        "message-square": "message",
        "megaphone": "megaphone",
        "bell": "bell",
        "git-branch": "arrow.triangle.branch",
        "git-pull-request": "arrow.triangle.pull",
        "code": "chevron.left.forwardslash.chevron.right",
        "terminal": "terminal",
        "bug": "ladybug",
        "wrench": "wrench.adjustable",
        "hammer": "hammer",
        "rocket": "airplane.departure",
        "shield": "shield",
        "shield-check": "checkmark.shield",
        "flask-conical": "flask",
        "microscope": "magnifyingglass.circle",
        "telescope": "binoculars",
        "book-open": "book",
        "library": "books.vertical",
        "notebook": "book.closed",
        "file-text": "doc.text",
        "newspaper": "newspaper",
        "calendar": "calendar",
        "calendar-clock": "calendar.badge.clock",
        "clock": "clock",
        "list-checks": "checklist",
        "clipboard-list": "list.clipboard",
        "chart-line": "chart.line.uptrend.xyaxis",
        "chart-bar": "chart.bar",
        "gauge": "gauge.with.dots.needle.33percent",
        "activity": "waveform.path.ecg",
        "radar": "dot.radiowaves.left.and.right",
        "database": "cylinder.split.1x2",
        "server": "server.rack",
        "cloud": "cloud",
        "globe": "globe",
        "compass": "location.north.circle",
        "target": "target",
        "briefcase": "briefcase",
        "wallet": "wallet.bifold",
        "users": "person.2",
        "palette": "paintpalette",
        "lightbulb": "lightbulb",
        "languages": "character.bubble",
    ]
}

/// A bot's colour (`@gian/shared` BOT_COLORS), in the desktop's OKLCH values
/// (`assistant-avatar.css`). An unknown name is plum.
enum BotColor: String, CaseIterable, Sendable {
    case plum, rose, brick, amber, olive, green, teal, blue, indigo, slate

    init(name: String) { self = BotColor(rawValue: name) ?? .plum }

    var lightness: Double {
        switch self {
        case .plum: 0.54
        case .rose: 0.57
        case .brick: 0.55
        case .amber: 0.62
        case .olive: 0.56
        case .green: 0.55
        case .teal: 0.55
        case .blue: 0.55
        case .indigo: 0.53
        case .slate: 0.5
        }
    }

    var chroma: Double {
        switch self {
        case .plum: 0.13
        case .rose: 0.16
        case .brick: 0.15
        case .amber: 0.14
        case .olive: 0.11
        case .green: 0.12
        case .teal: 0.09
        case .blue: 0.13
        case .indigo: 0.14
        case .slate: 0.03
        }
    }

    var hue: Double {
        switch self {
        case .plum: 320
        case .rose: 5
        case .brick: 35
        case .amber: 70
        case .olive: 115
        case .green: 150
        case .teal: 195
        case .blue: 245
        case .indigo: 280
        case .slate: 250
        }
    }
}

struct BotAppearance: Equatable, Sendable {
    var symbol: String
    var color: BotColor

    init(icon: String, color: String) {
        symbol = BotIcon.symbol(for: icon)
        self.color = BotColor(name: color)
    }

    static let fallback = BotAppearance(icon: BotIcon.fallbackName, color: BotColor.plum.rawValue)
}

// MARK: - List

/// The status word a bot's row shows (desktop Messages), none when idle.
enum BotStatusWord: Equatable, Sendable {
    case paused, notReady, needsYou, running, failed, done

    init?(_ state: BotState) {
        switch state {
        case .paused: self = .paused
        case .notReady: self = .notReady
        case .needsYou: self = .needsYou
        case .working: self = .running
        case .failed: self = .failed
        case .done: self = .done
        case .idle: return nil
        }
    }

    var text: String {
        switch self {
        case .paused: "Paused"
        case .notReady: "Not ready"
        case .needsYou: "Needs you"
        case .running: "Running"
        case .failed: "Failed"
        case .done: "Done"
        }
    }

    /// The list's status glyph for the same state (with the row's unread flag).
    var badge: StatusBadge? {
        switch self {
        case .running: .working
        case .needsYou: .waiting
        case .failed: .failed
        case .done: .idle
        case .paused, .notReady: nil
        }
    }
}

struct BotRowItem: Identifiable, Equatable, Sendable {
    let id: BotID
    var name: String
    var appearance: BotAppearance
    /// The bot's Agent; nil when the Agent is gone.
    var agentName: String?
    var status: BotStatusWord?
    var unread: Bool
    /// The bot's conversation; nil until it exists (the row can't open yet).
    var sessionID: SessionID?

    var isReady: Bool { sessionID != nil }
}

/// The bot's Activity pill (desktop: "2 running · 1 needs you · watching 3").
/// Parts that are 0 are left out; with nothing running or needing the owner
/// it reads "Watching 3". Never a bare "Idle": nothing at all is nil.
enum BotActivityPill {
    static func text(_ counts: BotCounts, paused: Bool = false) -> String? {
        if paused { return "Paused" }
        var parts: [String] = []
        if counts.working > 0 { parts.append("\(counts.working) running") }
        if counts.needsYou > 0 { parts.append("\(counts.needsYou) needs you") }
        if counts.watching > 0 { parts.append(parts.isEmpty ? "Watching \(counts.watching)" : "watching \(counts.watching)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Chat

/// Who a Worker's task message is from ("From Release bot").
struct BotSender: Equatable, Sendable {
    var name: String
    var appearance: BotAppearance
}

/// Under the owner's last message in a bot chat.
enum BotDeliveryStatus: Equatable, Sendable {
    case working
    case seen(Date)
}

/// A one-line event in a bot's conversation: who it came from, what happened.
struct BotNoteRow: Equatable, Identifiable, Sendable {
    let id: String
    var tag: BotTag
    var text: String
    /// The Worker conversation it is about (tap to open it).
    var sessionID: SessionID?
    var time: Date?

    var label: String { Self.label(tag) }

    static func label(_ tag: BotTag) -> String {
        switch tag {
        case .you: "You"
        case .worker: "Worker"
        case .approval: "Approval"
        case .needsYou: "Needs you"
        case .work: "Work"
        case .followUp: "Follow-up"
        case .memory: "Memory"
        case .connector: "Connector"
        case .bot: "Bot"
        case .gian: "Gian"
        }
    }
}

/// "Task started": the bot (or the owner) started a task.
struct BotTaskRow: Equatable, Identifiable, Sendable {
    let id: String
    var title: String
    var time: Date?
}

/// An owner message the bot doesn't have yet.
struct BotPendingRow: Equatable, Identifiable, Sendable {
    enum Phase: Equatable, Sendable {
        /// On its way from this device.
        case sending
        /// Gian has it; the bot doesn't yet.
        case sent
        /// Not delivered; can be sent again.
        case failed(String?)
        case cancelled
    }

    let id: String
    var text: String
    var phase: Phase
    var createdAt: Date
}

/// What the transcript needs to render a bot's conversation or a Worker's.
struct BotTranscriptContext: Equatable, Sendable {
    /// Bots a Worker's task message may come from.
    var senders: [BotID: BotSender] = [:]
    /// The bot's own conversation (nil in a Worker's).
    var chat: BotChatContext?
}

struct BotChatContext: Equatable, Sendable {
    /// The bot's record lines the transcript doesn't carry, oldest first.
    var notes: [BotNote] = []
    /// Owner messages not in the transcript yet, oldest first.
    var pending: [BotPendingRow] = []
    var working = false
    var lastSeenAt: Date?
}

/// One of the bot's open questions, above the composer.
struct BotAskItem: Equatable, Identifiable, Sendable {
    let id: BotAskID
    var question: String
    var options: [String]
    var taskTitle: String?
    /// The Worker it concerns (Open Worker).
    var workerSessionID: SessionID?
    var workerTitle: String?
    var phase: BotAnswerPhase?
}

/// The open bot chat: its header, its questions and its Activity.
struct BotChatPresentation: Equatable, Sendable {
    let id: BotID
    var name: String
    var appearance: BotAppearance
    var agentName: String?
    var pill: String?
    var status: BotStatusWord?
    var asks: [BotAskItem] = []
    /// Unfinished tasks, newest activity first.
    var tasks: [BotTask] = []
    /// Worker conversations, newest first.
    var workers: [BotWorker] = []
    var watching = 0
    /// `bots.read` hasn't answered yet.
    var isLoading = true
    var failure: String?
}

extension BotTask {
    /// "Step 2 of 4 · Run the tests".
    var stepText: String? {
        step.map { "Step \($0.index) of \($0.total) · \($0.title)" }
    }

    var stateText: String {
        switch state {
        case .working: "Working"
        case .needsYou: "Needs you"
        case .waiting: "Waiting"
        }
    }

    /// "1 Worker running", "2 Workers running".
    var workersText: String? {
        guard activeWorkers > 0 else { return nil }
        return activeWorkers == 1 ? "1 Worker running" : "\(activeWorkers) Workers running"
    }
}

extension BotWorker {
    var statusText: String {
        if awaitingReply { return "Waiting for a reply" }
        switch status {
        case .active: return "Running"
        case .completed: return "Done"
        case .failed: return "Failed"
        case .stopped: return "Stopped"
        case .unknown: return "Unknown"
        }
    }
}

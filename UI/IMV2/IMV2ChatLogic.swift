import Foundation
import GianCore

// Pure, view-free rules behind the M2 chat screens. Everything here takes
// plain values (messages, members, cursors) so it can be unit-tested without
// SwiftUI or a live `IMV2Store`.

// MARK: - Message Stream (Day Headers, Grouping, "New" Line)

/// One row of a channel, DM or thread stream.
struct IMV2StreamItem: Identifiable, Equatable {
    let message: IMV2Message
    /// First message of a calendar day: draw "Today" / "Yesterday" / a date above it.
    let showsDayHeader: Bool
    /// A follow-up from the same sender: no avatar or name, tighter spacing.
    let isGrouped: Bool
    /// First unread message from someone else: draw the "New" line above it.
    let isFirstUnread: Bool

    var id: String { message.id }
}

enum IMV2StreamBuilder {
    /// Follow-ups within this window from the same sender are grouped (Slack uses 5 minutes).
    static let groupingWindow: TimeInterval = 5 * 60

    /// Builds stream rows from messages sorted oldest first.
    /// - Parameters:
    ///   - readCursor: the read cursor captured when the screen opened (`nil` = no "New" line).
    ///   - currentMemberID: your own messages never start the unread line.
    static func items(
        for messages: [IMV2Message],
        readCursor: Int64?,
        currentMemberID: String?,
        calendar: Calendar = .current
    ) -> [IMV2StreamItem] {
        let firstUnreadID = readCursor.flatMap { cursor in
            messages.first(where: { msg in
                msg.seq > cursor
                    && msg.deliveryState == .sent
                    && !msg.isDeleted
                    && msg.sender.id != currentMemberID
            })?.id
        }

        var result: [IMV2StreamItem] = []
        result.reserveCapacity(messages.count)
        var previous: IMV2Message?
        for message in messages {
            let newDay = previous.map { !calendar.isDate($0.createdAt, inSameDayAs: message.createdAt) } ?? true
            let isFirstUnread = message.id == firstUnreadID
            var grouped = false
            if let prev = previous, !newDay, !isFirstUnread {
                grouped = prev.sender.id == message.sender.id
                    && !prev.isDeleted
                    && !message.isDeleted
                    && message.createdAt.timeIntervalSince(prev.createdAt) >= 0
                    && message.createdAt.timeIntervalSince(prev.createdAt) < groupingWindow
            }
            result.append(IMV2StreamItem(
                message: message,
                showsDayHeader: newDay,
                isGrouped: grouped,
                isFirstUnread: isFirstUnread
            ))
            previous = message
        }
        return result
    }

    /// "Today", "Yesterday", or "Wednesday, December 16".
    static func dayLabel(for date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }
}

// MARK: - Thread Preview Bar

/// What the inline `N replies · Last reply …` bar under a root message shows.
struct IMV2ThreadSummary: Equatable {
    let replyCount: Int
    let lastReplyAt: Date?
    /// Up to three distinct repliers, most recent first.
    let participantIDs: [String]
    let unreadCount: Int

    var replyLabel: String { replyCount == 1 ? "1 reply" : "\(replyCount) replies" }

    /// `nil` when the message has no replies, so no bar is drawn.
    static func make(root: IMV2Message, replies: [IMV2Message], unreadCount: Int) -> IMV2ThreadSummary? {
        let live = replies.filter { !$0.isDeleted && $0.rootID == root.id }
        let count = max(root.replyCount, live.count)
        guard count > 0, !root.isDeleted || !live.isEmpty else { return nil }

        let latestLive = live.map(\.createdAt).max()
        let last: Date? = switch (root.lastReplyAt, latestLive) {
        case let (a?, b?): max(a, b)
        case let (a?, nil): a
        case let (nil, b?): b
        case (nil, nil): nil
        }

        var participants: [String] = []
        for reply in live.sorted(by: { $0.createdAt > $1.createdAt }) where !participants.contains(reply.sender.id) {
            participants.append(reply.sender.id)
            if participants.count == 3 { break }
        }
        return IMV2ThreadSummary(
            replyCount: count,
            lastReplyAt: last,
            participantIDs: participants,
            unreadCount: max(0, unreadCount)
        )
    }
}

// MARK: - Relative Times

enum IMV2RelativeTime {
    /// "just now", "2m ago", "3h ago", "Yesterday", "Mon", or "Dec 2".
    static func short(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if calendar.isDate(date, inSameDayAs: now) { return "\(Int(seconds / 3600))h ago" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        if seconds < 6 * 86_400 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

// MARK: - @Mentions

enum IMV2MentionLogic {
    /// The `@query` being typed at the end of the draft (the composer's caret
    /// sits at the end while typing), or `nil` when no mention is in progress.
    /// "@" must start the text or follow whitespace; the query has no spaces
    /// and is at most 32 characters.
    static func activeQuery(in text: String) -> String? {
        guard let at = text.lastIndex(of: "@") else { return nil }
        if at != text.startIndex {
            let before = text[text.index(before: at)]
            guard before.isWhitespace else { return nil }
        }
        let query = text[text.index(after: at)...]
        guard query.count <= 32, !query.contains(where: { $0.isWhitespace || $0 == "@" }) else { return nil }
        return String(query)
    }

    /// Members offered by the picker for `query`: active, not you, matching the
    /// start of the display name, any word of it, or the handle. Bots first,
    /// conversation members before others, then by name.
    static func candidates(
        query: String,
        members: [IMV2Member],
        conversationMemberIDs: [String],
        currentMemberID: String?,
        limit: Int = 8
    ) -> [IMV2Member] {
        let q = query.lowercased()
        let inConversation = Set(conversationMemberIDs)
        let matches = members.filter { member in
            guard member.isActive, member.id != currentMemberID else { return false }
            guard !q.isEmpty else { return true }
            let name = member.displayName.lowercased()
            if name.hasPrefix(q) || member.handle.lowercased().hasPrefix(q) { return true }
            return name.split(separator: " ").contains { $0.hasPrefix(q) }
        }
        return Array(matches.sorted { lhs, rhs in
            if lhs.isBot != rhs.isBot { return lhs.isBot }
            let lhsIn = inConversation.contains(lhs.id)
            let rhsIn = inConversation.contains(rhs.id)
            if lhsIn != rhsIn { return lhsIn }
            let cmp = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.id < rhs.id
        }.prefix(limit))
    }

    /// Replaces the trailing `@query` with `@Display Name ` (or appends it).
    static func insert(_ member: IMV2Member, into text: String) -> String {
        let token = "@\(member.displayName) "
        if activeQuery(in: text) != nil, let at = text.lastIndex(of: "@") {
            return String(text[..<at]) + token
        }
        if text.isEmpty || text.last?.isWhitespace == true {
            return text + token
        }
        return text + " " + token
    }

    /// Actors mentioned in `body` as `@Display Name` or `@handle`. Longer names
    /// win ("@Dev Bot" is Dev Bot, not a member called "Dev"); a name must end
    /// at a word boundary. Ordered by first appearance, without duplicates.
    static func resolveMentions(in body: String, members: [IMV2Member]) -> [IMV2Actor] {
        var hits: [(offset: Int, member: IMV2Member)] = []
        var claimed: [Range<String.Index>] = []
        let tokens = members.filter(\.isActive).flatMap { member -> [(String, IMV2Member)] in
            var names = [member.displayName]
            if !member.handle.isEmpty, member.handle.caseInsensitiveCompare(member.displayName) != .orderedSame {
                names.append(member.handle)
            }
            return names.filter { !$0.isEmpty }.map { ("@" + $0, member) }
        }.sorted { $0.0.count > $1.0.count }

        for (token, member) in tokens {
            for range in mentionRanges(of: token, in: body) where !claimed.contains(where: { $0.overlaps(range) }) {
                claimed.append(range)
                hits.append((body.distance(from: body.startIndex, to: range.lowerBound), member))
            }
        }
        var seen = Set<String>()
        return hits.sorted { $0.offset < $1.offset }.compactMap { hit in
            guard seen.insert(hit.member.id).inserted else { return nil }
            return IMV2Actor(kind: hit.member.isBot ? .bot : .human, id: hit.member.id)
        }
    }

    /// Ranges of `token` (e.g. "@Dev Bot") in `text`, case-insensitive, that
    /// start a word and end at a word boundary.
    static func mentionRanges(of token: String, in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: token, options: [.caseInsensitive], range: searchStart..<text.endIndex) {
            let startsWord = range.lowerBound == text.startIndex
                || !isNameCharacter(text[text.index(before: range.lowerBound)])
            let endsWord = range.upperBound == text.endIndex || !isNameCharacter(text[range.upperBound])
            if startsWord && endsWord {
                ranges.append(range)
            }
            searchStart = range.upperBound
        }
        return ranges
    }

    private static func isNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "-"
    }
}

// MARK: - Bot "Working…" Indicator

enum IMV2WorkingLogic {
    /// Active indicators for one surface: the conversation (`rootID == nil`) or a thread.
    static func indicators(
        _ all: [IMV2WorkingIndicator],
        rootID: String?,
        now: Date
    ) -> [IMV2WorkingIndicator] {
        all.filter { $0.rootID == rootID && $0.isActive(at: now) }
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt < rhs.updatedAt }
                return lhs.actorID < rhs.actorID
            }
    }

    /// "Dev Bot is working…", "Dev Bot is thinking…", "Dev Bot · Running tests…",
    /// "Dev Bot and Review are working…", or "3 bots are working…".
    static func label(for indicators: [IMV2WorkingIndicator], names: [String: String]) -> String? {
        guard !indicators.isEmpty else { return nil }
        let display = indicators.map { names[$0.actorID] ?? "A bot" }
        if indicators.count == 1, let only = indicators.first {
            if let custom = only.label {
                let trimmed = custom.hasSuffix("…") || custom.hasSuffix("...") ? custom : custom + "…"
                return "\(display[0]) · \(trimmed)"
            }
            return "\(display[0]) is \(only.phase == .thinking ? "thinking" : "working")…"
        }
        if indicators.count == 2 {
            return "\(display[0]) and \(display[1]) are working…"
        }
        return "\(indicators.count) bots are working…"
    }
}

// MARK: - Read Cursor Sync

enum IMV2ReadSync {
    /// The newest confirmed sequence number in `messages` (pending sends have seq 0).
    static func latestSeq(in messages: [IMV2Message]) -> Int64? {
        messages.lazy.filter { $0.deliveryState == .sent && $0.seq > 0 }.map(\.seq).max()
    }

    /// The cursor to send once the reader has seen everything up to `seenSeq`,
    /// or `nil` when the stored cursor is already there.
    static func seqToMark(seenSeq: Int64?, currentCursor: Int64) -> Int64? {
        guard let seenSeq, seenSeq > currentCursor else { return nil }
        return seenSeq
    }
}

// MARK: - Activity Feed

enum IMV2ActivityKind: String, Equatable, Sendable {
    case mention
    case threadReply
    case reaction
}

struct IMV2ActivityItem: Identifiable, Equatable {
    let kind: IMV2ActivityKind
    let message: IMV2Message
    /// Who did it: the sender for mentions and replies, the first reactor for reactions.
    let actorID: String
    let emoji: String?
    let date: Date
    let isUnread: Bool

    var id: String {
        switch kind {
        case .mention: "m:\(message.id)"
        case .threadReply: "t:\(message.id)"
        case .reaction: "r:\(message.id):\(emoji ?? "")"
        }
    }
}

enum IMV2ActivityFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case mentions = "Mentions"
    case threads = "Threads"
    case reactions = "Reactions"

    var id: String { rawValue }

    func includes(_ kind: IMV2ActivityKind) -> Bool {
        switch self {
        case .all: true
        case .mentions: kind == .mention
        case .threads: kind == .threadReply
        case .reactions: kind == .reaction
        }
    }
}

enum IMV2ActivityBuilder {
    /// Mentions of you, replies in threads you started or joined, and reactions
    /// to your messages, newest first. A message that mentions you is listed
    /// once, as a mention. Unread follows the conversation or thread read cursor;
    /// reactions carry no timestamp in IM V2, so they are never unread.
    static func items(
        mainMessages: [String: [IMV2Message]],
        threadMessages: [String: [IMV2Message]],
        currentMemberID: String?,
        readCursors: [String: Int64],
        threadReadCursors: [String: Int64]
    ) -> [IMV2ActivityItem] {
        guard let me = currentMemberID else { return [] }
        var byID: [String: IMV2ActivityItem] = [:]

        func isUnread(_ msg: IMV2Message) -> Bool {
            if let root = msg.rootID {
                return msg.seq > (threadReadCursors[root] ?? 0)
            }
            return msg.seq > (readCursors[msg.conversationID] ?? 0)
        }

        var allMessages: [String: IMV2Message] = [:]
        for list in mainMessages.values { for msg in list { allMessages[msg.id] = msg } }
        for list in threadMessages.values { for msg in list { allMessages[msg.id] = msg } }

        // Mentions.
        for msg in allMessages.values
        where !msg.isDeleted && msg.sender.id != me && msg.deliveryState == .sent
            && msg.mentions.contains(where: { $0.id == me }) {
            let item = IMV2ActivityItem(kind: .mention, message: msg, actorID: msg.sender.id, emoji: nil, date: msg.createdAt, isUnread: isUnread(msg))
            byID[item.id] = item
        }

        // Thread replies in threads you started or replied to.
        for (rootID, replies) in threadMessages {
            let root = allMessages[rootID]
            let involved = root?.sender.id == me || replies.contains(where: { $0.sender.id == me })
            guard involved else { continue }
            for reply in replies
            where !reply.isDeleted && reply.sender.id != me && reply.deliveryState == .sent
                && !reply.mentions.contains(where: { $0.id == me }) {
                let item = IMV2ActivityItem(kind: .threadReply, message: reply, actorID: reply.sender.id, emoji: nil, date: reply.createdAt, isUnread: isUnread(reply))
                byID[item.id] = item
            }
        }

        // Reactions from others on your messages.
        for msg in allMessages.values where msg.sender.id == me && !msg.isDeleted {
            for reaction in msg.reactions {
                guard let reactor = reaction.memberIDs.first(where: { $0 != me }) else { continue }
                let item = IMV2ActivityItem(kind: .reaction, message: msg, actorID: reactor, emoji: reaction.emoji, date: msg.createdAt, isUnread: false)
                byID[item.id] = item
            }
        }

        return byID.values.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.id < rhs.id
        }
    }
}

// MARK: - Image Grid

enum IMV2ImageGridLayout {
    /// The grid shows at most two tiles side by side; the last visible tile
    /// carries "+N" for the rest (as in Slack's compact layout).
    static let maxVisible = 2

    static func visibleCount(total: Int) -> Int { min(max(total, 0), maxVisible) }

    static func overflow(total: Int) -> Int { max(0, total - maxVisible) }
}

// MARK: - Attachment Labels

enum IMV2AttachmentKind {
    /// "Markdown", "PDF", "ZIP archive", "Plain text", or the file extension in capitals.
    static func label(for attachment: IMV2Attachment) -> String {
        let type = attachment.contentType.lowercased()
        let ext = (attachment.name as NSString).pathExtension.lowercased()
        if type == "text/markdown" || ext == "md" { return "Markdown" }
        if type == "application/pdf" || ext == "pdf" { return "PDF" }
        if type.contains("zip") || ext == "zip" { return "ZIP archive" }
        if type == "application/json" || ext == "json" { return "JSON" }
        if type == "text/csv" || ext == "csv" { return "CSV" }
        if type.hasPrefix("text/") { return "Plain text" }
        if type.hasPrefix("image/") { return "Image" }
        if type.hasPrefix("video/") { return "Video" }
        if type.hasPrefix("audio/") { return "Audio" }
        return ext.isEmpty ? "File" : ext.uppercased()
    }

    static func symbol(for attachment: IMV2Attachment) -> String {
        let type = attachment.contentType.lowercased()
        if type.hasPrefix("image/") { return "photo" }
        if type.hasPrefix("video/") { return "film" }
        if type.hasPrefix("audio/") { return "waveform" }
        if type.contains("zip") { return "doc.zipper" }
        if type == "application/pdf" { return "doc.richtext" }
        return "doc.text"
    }

    static func isImage(_ attachment: IMV2Attachment) -> Bool {
        attachment.contentType.lowercased().hasPrefix("image/")
    }

    static func detail(for attachment: IMV2Attachment) -> String {
        let kind = label(for: attachment)
        guard attachment.size > 0 else { return kind }
        return "\(kind) · \(ByteCountFormatter.string(fromByteCount: attachment.size, countStyle: .file))"
    }
}

// MARK: - One-Line Previews

enum IMV2PlainText {
    /// A message body as one line for lists (DMs, Activity, Later, Search):
    /// code fences, emphasis markers, heading/quote markers and link targets
    /// removed, whitespace collapsed, cut at `limit` characters with "…".
    static func preview(_ body: String, limit: Int = 120) -> String {
        var lines: [String] = []
        var inFence = false
        for rawLine in body.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                inFence.toggle()
                continue
            }
            if inFence {
                lines.append(line)
                continue
            }
            var cleaned = line
            for prefix in ["#### ", "### ", "## ", "# ", "> ", "- ", "* "] where cleaned.hasPrefix(prefix) {
                cleaned.removeFirst(prefix.count)
                break
            }
            lines.append(cleaned)
        }
        var text = lines.filter { !$0.isEmpty }.joined(separator: " ")
        // [label](url) -> label
        while let open = text.range(of: "]("), let labelStart = text[..<open.lowerBound].lastIndex(of: "["),
              let close = text[open.upperBound...].firstIndex(of: ")") {
            let label = text[text.index(after: labelStart)..<open.lowerBound]
            text.replaceSubrange(labelStart...close, with: label)
        }
        for marker in ["**", "__", "`", "~~"] {
            text = text.replacingOccurrences(of: marker, with: "")
        }
        while text.contains("  ") {
            text = text.replacingOccurrences(of: "  ", with: " ")
        }
        text = text.trimmingCharacters(in: .whitespaces)
        guard text.count > limit else { return text }
        return String(text.prefix(max(1, limit - 1))).trimmingCharacters(in: .whitespaces) + "…"
    }
}

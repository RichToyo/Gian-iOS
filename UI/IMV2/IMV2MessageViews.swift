import SwiftUI
import UIKit
import GianCore

extension EnvironmentValues {
    /// A fixed "now" for offline previews and screenshots; `nil` = the clock.
    @Entry var imv2ReferenceDate: Date? = nil
}

// MARK: - Message Row Actions

/// What a message row can do. Optional actions are hidden when `nil`
/// (no Reply in Thread inside a thread, no Edit/Delete on others' messages).
struct IMV2MessageActions {
    var onTapSender: (String) -> Void
    var onOpenThread: (() -> Void)?
    var onToggleReaction: (String) -> Void
    var onAddReaction: () -> Void
    var onToggleSave: () -> Void
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?
    var onOpenImage: (Int) -> Void
    var onRetry: (() -> Void)?
}

enum IMV2TimestampStyle {
    /// "9:30 AM" (channel and DM stream).
    case time
    /// "Today at 9:30 AM" (thread parent and replies).
    case dayAndTime
}

// MARK: - Slack Message Row

/// Slack stream row: 36 pt rounded-square avatar, bold name + BOT tag + muted
/// time, Markdown body with @mention chips, image grid, file chips, reactions
/// and the inline thread bar. Grouped follow-ups drop the avatar and header.
struct IMV2MessageRow: View {
    let store: IMV2Store
    let message: IMV2Message
    let isGrouped: Bool
    var timestampStyle: IMV2TimestampStyle = .time
    var threadSummary: IMV2ThreadSummary? = nil
    var threadWorkingLabel: String? = nil
    var isSaved: Bool = false
    /// Timeline only: an also-sent reply shows "Replied to a thread: …" and
    /// "View thread · N replies", both opening its thread.
    var showsAlsoSentContext: Bool = false
    /// The also-sent reply's root (`nil` until it is known).
    var alsoSentRoot: IMV2Message? = nil
    /// Thread only: "Also sent to #release" / "Also sent to DM".
    var threadTag: String? = nil
    var isHighlighted: Bool = false
    /// Tapping the row (outside links, reactions, images and the avatar)
    /// opens or starts the message's thread.
    var opensThreadOnTap: Bool = false
    let actions: IMV2MessageActions

    @Environment(\.gianAccent) private var accent
    @Environment(\.imv2ReferenceDate) private var referenceDate

    private var sender: IMV2Member? { store.membersByID[message.sender.id] }
    private var senderName: String { sender?.displayName ?? message.sender.id }
    private var isBot: Bool { sender?.isBot == true || message.sender.kind == .bot }
    private var isMine: Bool { message.sender.id == store.currentMemberID }

    private var timeText: String {
        switch timestampStyle {
        case .time: IMV2TimeFormat.messageTime(message.createdAt)
        case .dayAndTime: IMV2TimeFormat.dayAndTime(message.createdAt, now: referenceDate ?? Date())
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: IMV2Space.gap) {
            avatarColumn

            VStack(alignment: .leading, spacing: 5) {
                if showsAlsoSentContext && message.isAlsoSentReply {
                    alsoSentContext
                }
                if !isGrouped {
                    header
                }

                if message.isDeleted {
                    Text("This message was deleted.")
                        .font(.body.italic())
                        .foregroundStyle(IMV2Color.label3)
                        .accessibilityIdentifier("message.tombstone.\(message.id)")
                } else {
                    if !message.body.isEmpty {
                        IMV2MessageBody(text: message.body, mentionTokens: mentionTokens)
                            .foregroundStyle(IMV2Color.label)
                    }
                    if isGrouped && message.isEdited {
                        Text("(edited)")
                            .font(.caption2)
                            .foregroundStyle(IMV2Color.label3)
                    }
                    attachments
                    if !message.reactions.isEmpty {
                        IMV2ReactionsRow(
                            reactions: message.reactions,
                            currentMemberID: store.currentMemberID,
                            membersByID: store.membersByID,
                            onToggle: actions.onToggleReaction,
                            onAdd: actions.onAddReaction
                        )
                    }
                }

                if let threadSummary, let open = actions.onOpenThread {
                    IMV2ThreadPreviewBar(
                        store: store,
                        summary: threadSummary,
                        workingLabel: threadWorkingLabel,
                        rootID: message.id,
                        onOpen: open
                    )
                }

                if showsAlsoSentContext && message.isAlsoSentReply, let open = actions.onOpenThread {
                    viewThreadBar(open: open)
                }

                if let threadTag {
                    Label(threadTag, systemImage: "arrowshape.turn.up.forward")
                        .font(.caption)
                        .foregroundStyle(IMV2Color.label3)
                        // One element read as its text (not the icon's name).
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(threadTag)
                        .accessibilityIdentifier("message.alsoSentTag.\(message.id)")
                }

                deliveryFooter
            }
        }
        .padding(.horizontal, IMV2Space.margin)
        .padding(.top, isGrouped ? IMV2Space.xs : 8)
        .padding(.bottom, isGrouped ? IMV2Space.xs : 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isHighlighted ? IMV2Color.youSoft.opacity(0.6) : Color.clear)
        .contentShape(Rectangle())
        // Buttons inside the row (links, reactions, images, avatar, name) win
        // over this tap; anywhere else opens the thread.
        .onTapGesture {
            if opensThreadOnTap, !message.isDeleted, let open = actions.onOpenThread {
                open()
            }
        }
        .accessibilityAction(named: "Open Thread") {
            if !message.isDeleted, let open = actions.onOpenThread { open() }
        }
        .contextMenu { if !message.isDeleted { contextMenuItems } }
        // `.contain` keeps the row's own id off its children (thread bar, chips).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message.\(message.id)")
    }

    // MARK: Pieces

    /// "↳ Replied to a thread: <root excerpt>" above an also-sent reply.
    private var alsoSentContext: some View {
        Button {
            actions.onOpenThread?()
        } label: {
            Label(IMV2AlsoSendLogic.repliedContext(root: alsoSentRoot), systemImage: "arrowshape.turn.up.left")
                .font(.footnote)
                .foregroundStyle(IMV2Color.label3)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the thread")
        .accessibilityIdentifier("message.repliedTo.\(message.id)")
    }

    /// "View thread · 3 replies" under an also-sent reply.
    private func viewThreadBar(open: @escaping () -> Void) -> some View {
        let liveCount = (store.threadMessagesByRoot[message.threadRootID] ?? []).filter { !$0.isDeleted }.count
        let count = max(alsoSentRoot?.replyCount ?? 0, liveCount)
        return Button(action: open) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble")
                    .font(.footnote.weight(.semibold))
                Text(IMV2AlsoSendLogic.viewThreadLabel(replyCount: count))
                    .font(.subheadline.bold())
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(IMV2Color.accentText(for: accent))
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("thread.view.\(message.id)")
    }

    @ViewBuilder
    private var avatarColumn: some View {
        if isGrouped {
            Color.clear
                .frame(width: IMV2Space.avatarMessage, height: 1)
                .accessibilityHidden(true)
        } else if message.isDeleted {
            Image(systemName: "trash")
                .font(.subheadline)
                .foregroundStyle(IMV2Color.label3)
                .frame(width: IMV2Space.avatarMessage, height: IMV2Space.avatarMessage)
                .background(IMV2Color.surface2, in: RoundedRectangle(cornerRadius: IMV2Radius.medium, style: .continuous))
                .accessibilityHidden(true)
        } else {
            Button {
                actions.onTapSender(message.sender.id)
            } label: {
                IMV2MemberAvatar(
                    member: sender,
                    fallbackName: senderName,
                    isSelf: isMine,
                    size: IMV2Space.avatarMessage
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if message.isDeleted {
                Text("Deleted message")
                    .font(.body.bold())
                    .foregroundStyle(IMV2Color.label3)
            } else {
                Button {
                    actions.onTapSender(message.sender.id)
                } label: {
                    Text(senderName)
                        .font(.body.bold())
                        .foregroundStyle(IMV2Color.label)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                if isBot {
                    IMV2BotTag()
                }
            }
            Text(timeText)
                .font(.footnote)
                .foregroundStyle(IMV2Color.label3)
                .lineLimit(1)
            if message.isEdited && !message.isDeleted {
                Text("(edited)")
                    .font(.caption2)
                    .foregroundStyle(IMV2Color.label3)
            }
            if isSaved {
                Image(systemName: "bookmark.fill")
                    .font(.caption2)
                    .foregroundStyle(IMV2Color.reminder)
                    .accessibilityLabel("Saved for later")
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var attachments: some View {
        let images = message.attachments.filter(IMV2AttachmentKind.isImage)
        let files = message.attachments.filter { !IMV2AttachmentKind.isImage($0) }
        if !images.isEmpty {
            IMV2ImageGrid(images: images, conversationID: message.conversationID, onOpen: actions.onOpenImage)
                .padding(.top, 2)
        }
        ForEach(files) { file in
            IMV2FileChip(attachment: file, conversationID: message.conversationID)
        }
    }

    @ViewBuilder
    private var deliveryFooter: some View {
        switch message.deliveryState {
        case .sending:
            Text("Sending…")
                .font(.caption)
                .foregroundStyle(IMV2Color.label3)
        case .failed:
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill")
                Text("Not sent")
                if let retry = actions.onRetry {
                    Text("·")
                    Button("Retry", action: retry)
                        .font(.caption.bold())
                        .buttonStyle(.plain)
                        .foregroundStyle(IMV2Color.accentText(for: accent))
                }
            }
            .font(.caption)
            .foregroundStyle(IMV2Color.badge)
        case .sent:
            EmptyView()
        }
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        ControlGroup {
            ForEach(IMV2Emoji.quick, id: \.self) { emoji in
                Button(emoji) { actions.onToggleReaction(emoji) }
            }
        }
        .controlGroupStyle(.compactMenu)

        Button("Add Reaction", systemImage: "face.smiling", action: actions.onAddReaction)
        if let open = actions.onOpenThread {
            Button("Reply in Thread", systemImage: "text.bubble", action: open)
        }
        Button("Copy Text", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = message.body
        }
        Button(isSaved ? "Remove from Later" : "Save for Later",
               systemImage: isSaved ? "bookmark.slash" : "bookmark",
               action: actions.onToggleSave)
        if let edit = actions.onEdit {
            Button("Edit Message", systemImage: "pencil", action: edit)
        }
        if let delete = actions.onDelete {
            Button("Delete Message", systemImage: "trash", role: .destructive, action: delete)
        }
    }

    private var mentionTokens: [IMV2MentionToken] {
        IMV2MentionLogic.highlightTokens(
            for: message.mentions,
            membersByID: store.membersByID,
            currentMemberID: store.currentMemberID
        )
    }
}

// MARK: - Message Body (MarkdownView + @mention chips)

struct IMV2MentionToken: Equatable {
    let text: String
    let isYou: Bool
}

/// Renders Markdown with Gian's `MarkdownView` blocks. Paragraphs that
/// contain mentions are drawn here so "@you" gets the amber chip and other
/// mentions the accent tint.
struct IMV2MessageBody: View {
    let text: String
    var mentionTokens: [IMV2MentionToken] = []

    @Environment(\.gianAccent) private var accent

    var body: some View {
        if mentionTokens.isEmpty {
            MarkdownView(source: text)
        } else {
            VStack(alignment: .leading, spacing: GianTheme.Metrics.paddingMedium) {
                ForEach(Array(MarkdownCache.blocks(text).enumerated()), id: \.offset) { _, block in
                    if case .paragraph(let paragraph) = block {
                        Text(highlighted(paragraph))
                            .font(GianTheme.Typography.body)
                    } else {
                        MarkdownBlockView(block: block)
                    }
                }
            }
        }
    }

    private func highlighted(_ paragraph: String) -> AttributedString {
        var attributed = MarkdownCache.inline(paragraph) ?? AttributedString(paragraph)
        let plain = String(attributed.characters)
        var claimed: [Range<String.Index>] = []
        for token in mentionTokens {
            for range in IMV2MentionLogic.mentionRanges(of: token.text, in: plain) where !claimed.contains(where: { $0.overlaps(range) }) {
                claimed.append(range)
                let lower = plain.distance(from: plain.startIndex, to: range.lowerBound)
                let length = plain.distance(from: range.lowerBound, to: range.upperBound)
                let start = attributed.characters.index(attributed.startIndex, offsetBy: lower)
                let end = attributed.characters.index(start, offsetBy: length)
                attributed[start..<end].backgroundColor = token.isYou ? IMV2Color.youSoft : IMV2Color.accentSoft(for: accent)
                attributed[start..<end].foregroundColor = token.isYou ? IMV2Color.youText : IMV2Color.accentText(for: accent)
                attributed[start..<end].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        return attributed
    }
}

// MARK: - Reactions

struct IMV2ReactionsRow: View {
    let reactions: [IMV2Reaction]
    let currentMemberID: String?
    let membersByID: [String: IMV2Member]
    var onToggle: (String) -> Void
    var onAdd: () -> Void

    @Environment(\.gianAccent) private var accent

    var body: some View {
        IMV2FlowLayout(spacing: 6) {
            ForEach(reactions, id: \.emoji) { reaction in
                let isMine = currentMemberID.map(reaction.memberIDs.contains) ?? false
                Button {
                    onToggle(reaction.emoji)
                } label: {
                    HStack(spacing: 4) {
                        Text(reaction.emoji)
                            .font(.footnote)
                        Text("\(reaction.count)")
                            .font(.footnote.bold().monospacedDigit())
                            .foregroundStyle(isMine ? IMV2Color.accentText(for: accent) : IMV2Color.label2)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(isMine ? IMV2Color.accentSoft(for: accent) : IMV2Color.surface2, in: Capsule())
                    .overlay(
                        Capsule().stroke(
                            isMine ? IMV2Color.accent(for: accent) : IMV2Color.hairline,
                            lineWidth: isMine ? 1 : 0.5
                        )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityLabel(for: reaction, isMine: isMine))
            }

            Button(action: onAdd) {
                Image(systemName: "face.smiling")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(IMV2Color.label2)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "plus")
                            .font(.system(size: 7, weight: .heavy))
                            .foregroundStyle(IMV2Color.label2)
                            .offset(x: 5, y: -3)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(IMV2Color.surface2, in: Capsule())
                    .overlay(Capsule().stroke(IMV2Color.hairline, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add reaction")
        }
        .padding(.top, 2)
    }

    private func accessibilityLabel(for reaction: IMV2Reaction, isMine: Bool) -> String {
        let names = reaction.memberIDs.prefix(3).map { id in
            id == currentMemberID ? "you" : (membersByID[id]?.displayName ?? "someone")
        }
        return "\(reaction.emoji), \(reaction.count), from \(names.joined(separator: ", "))"
    }
}

/// Wraps reaction pills onto further lines instead of clipping them.
struct IMV2FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += lineHeight + spacing
                x = 0
                lineHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: widest, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += lineHeight + spacing
                x = bounds.minX
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

// MARK: - Inline Thread Preview Bar

/// `[mini avatars] 3 replies  Last reply 2m ago` under a root message, with an
/// unread count and the bot's live "working…" state when there is one.
struct IMV2ThreadPreviewBar: View {
    let store: IMV2Store
    let summary: IMV2ThreadSummary
    var workingLabel: String?
    let rootID: String
    var onOpen: () -> Void

    @Environment(\.gianAccent) private var accent
    @Environment(\.imv2ReferenceDate) private var referenceDate

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: IMV2Space.md) {
                if !summary.participantIDs.isEmpty {
                    HStack(spacing: -6) {
                        ForEach(summary.participantIDs, id: \.self) { pid in
                            IMV2MemberAvatar(
                                member: store.membersByID[pid],
                                fallbackName: pid,
                                isSelf: pid == store.currentMemberID,
                                size: IMV2Space.avatarMini
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: IMV2Radius.small, style: .continuous)
                                    .stroke(IMV2Color.background, lineWidth: 1.5)
                            )
                        }
                    }
                }
                Text(summary.replyLabel)
                    .font(.subheadline.bold())
                    .foregroundStyle(IMV2Color.accentText(for: accent))
                    .lineLimit(1)
                    .layoutPriority(1)

                if workingLabel != nil {
                    // The bar is narrow; the full "Dev Bot · Tagging…" label is
                    // in the thread and in the accessibility label.
                    IMV2WorkingDots()
                    Text("Working…")
                        .font(.footnote)
                        .foregroundStyle(IMV2Color.label3)
                        .lineLimit(1)
                } else if let last = summary.lastReplyAt {
                    Text("Last reply \(IMV2RelativeTime.short(last, now: referenceDate ?? Date()))")
                        .font(.footnote)
                        .foregroundStyle(IMV2Color.label3)
                        .lineLimit(1)
                }
                if summary.unreadCount > 0 {
                    Text("\(summary.unreadCount) new")
                        .font(.caption2.bold())
                        .foregroundStyle(IMV2Color.onBadge)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(IMV2Color.badge, in: Capsule())
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens the thread")
        .accessibilityIdentifier("thread.bar.\(rootID)")
    }

    private var accessibilityText: String {
        var parts = [summary.replyLabel]
        if summary.unreadCount > 0 { parts.append("\(summary.unreadCount) new") }
        if let workingLabel { parts.append(workingLabel) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Working Indicator

/// Three pulsing dots for a bot that is working.
struct IMV2WorkingDots: View {
    @Environment(\.gianAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "ellipsis")
            .font(.footnote.bold())
            .foregroundStyle(IMV2Color.accent(for: accent))
            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
            .accessibilityHidden(true)
    }
}

/// The live "Dev Bot is working…" line above a composer.
struct IMV2WorkingIndicatorBar: View {
    let store: IMV2Store
    let indicators: [IMV2WorkingIndicator]

    var body: some View {
        if let label = IMV2WorkingLogic.label(for: indicators, names: store.membersByID.mapValues(\.displayName)) {
            HStack(spacing: IMV2Space.md) {
                if let first = indicators.first {
                    IMV2MemberAvatar(
                        member: store.membersByID[first.actorID],
                        fallbackName: first.actorID,
                        size: IMV2Space.avatarMini
                    )
                }
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(IMV2Color.label2)
                    .lineLimit(1)
                IMV2WorkingDots()
                Spacer(minLength: 0)
            }
            .padding(.horizontal, IMV2Space.margin + 4)
            .padding(.top, 6)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(label)
            .accessibilityIdentifier("working.indicator")
            .transition(.opacity)
        }
    }
}

// MARK: - Emoji

enum IMV2Emoji {
    /// Quick reactions in the long-press menu.
    static let quick = ["✅", "👀", "👍", "🎉", "❤️", "🙏"]

    /// The reaction and composer emoji picker.
    static let all: [String] = [
        "✅", "👀", "👍", "👎", "🎉", "❤️", "🙏", "🔥",
        "🚀", "💯", "😀", "😂", "🙂", "😉", "🤔", "😅",
        "😮", "😢", "😍", "🤝", "👏", "🙌", "💪", "👋",
        "⭐️", "⚡️", "🐛", "🧪", "📌", "📝", "📎", "🔧",
        "❌", "⚠️", "⏳", "✨", "☕️", "🍕", "🌱", "🎯",
    ]
}

struct IMV2EmojiPicker: View {
    let title: String
    var onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 8), spacing: 6) {
                    ForEach(IMV2Emoji.all, id: \.self) { emoji in
                        Button {
                            onPick(emoji)
                            dismiss()
                        } label: {
                            Text(emoji)
                                .font(.title2)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(emoji)
                    }
                }
                .padding(IMV2Space.margin)
            }
            .background(IMV2Color.background)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - @Mention Picker

/// Above the composer while an "@name" is being typed: bots first (they pick
/// up work when mentioned), then people. Tapping inserts "@Display Name ".
struct IMV2MentionPicker: View {
    let candidates: [IMV2Member]
    var onPick: (IMV2Member) -> Void

    var body: some View {
        let bots = candidates.filter(\.isBot)
        let people = candidates.filter { !$0.isBot }
        VStack(alignment: .leading, spacing: 0) {
            if !bots.isEmpty {
                sectionHeader("Bots")
                ForEach(bots) { row($0) }
            }
            if !people.isEmpty {
                sectionHeader("People")
                ForEach(people) { row($0) }
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(IMV2Color.surface, in: RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
                .stroke(IMV2Color.hairline2, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mention.picker")
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote.bold())
            .foregroundStyle(IMV2Color.label3)
            .padding(.horizontal, IMV2Space.gap)
            .padding(.top, 6)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ member: IMV2Member) -> some View {
        Button {
            onPick(member)
        } label: {
            HStack(spacing: IMV2Space.md) {
                IMV2MemberAvatar(
                    member: member,
                    size: IMV2Space.avatarRow,
                    showsPresence: true,
                    presenceCutoutColor: IMV2Color.surface
                )
                Text(member.displayName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(IMV2Color.label)
                    .lineLimit(1)
                if member.isBot {
                    IMV2BotTag()
                }
                Text("@\(member.handle)")
                    .font(.footnote)
                    .foregroundStyle(IMV2Color.label3)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, IMV2Space.gap)
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("mention.option.\(member.handle)")
    }
}

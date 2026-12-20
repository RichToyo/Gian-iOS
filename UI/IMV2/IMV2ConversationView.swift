import SwiftUI
import GianCore

/// Slack-style channel or DM conversation screen bound directly to `IMV2Store`.
/// - Reuses `MarkdownView` from `UI/Transcript/`
/// - Anchors scroll position by message ID in `IMV2NavigationModel` (fold/unfold continuity)
/// - Binds composer text directly to `IMV2Store.drafts` (fold/unfold continuity)
/// - Pure IM: zero colored Host badges or admin controls.
struct IMV2ConversationView: View {
    let store: IMV2Store
    @Bindable var nav: IMV2NavigationModel
    let conversationID: String
    let layoutMode: IMV2ShellMode

    @Environment(\.gianAccent) private var accent
    @FocusState private var composerFocused: Bool

    @State private var scrollID: String?
    @State private var isSending = false

    private var conversation: IMV2Conversation? {
        store.conversationsByID[conversationID]
    }

    private var messages: [IMV2Message] {
        (store.messagesByConversation[conversationID] ?? []).filter { !$0.isDeleted }
    }

    private var peerMember: IMV2Member? {
        guard let conv = conversation, conv.kind == .dm else { return nil }
        let meID = store.currentMemberID ?? ""
        return conv.peerMemberID(excluding: meID).flatMap { store.membersByID[$0] }
    }

    private var titleText: String {
        guard let conv = conversation else { return "Conversation" }
        if conv.kind == .channel { return conv.name }
        return peerMember?.displayName ?? (conv.name.isEmpty ? "Direct Message" : conv.name)
    }

    private var subtitleText: String {
        guard let conv = conversation else { return "" }
        if conv.kind == .channel {
            let count = max(1, conv.memberIDs.count)
            return count == 1 ? "1 member" : "\(count) members"
        }
        return peerMember?.online == true ? "Active" : "Away"
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: { store.draftText(conversationID: conversationID, rootID: nil) },
            set: { newValue in
                Task { await store.setDraft(conversationID: conversationID, rootID: nil, body: newValue) }
            }
        )
    }

    private var scrollSurface: IMV2ScrollSurface {
        .conversation(conversationID)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if messages.isEmpty {
                        emptyConversationBanner
                    } else {
                        messageStream
                    }
                }
                .frame(maxWidth: IMV2Space.readableMeasure, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.top, IMV2Space.md)
                .padding(.bottom, IMV2Space.margin)
            }
            .defaultScrollAnchor(.bottom)
            .scrollPosition(id: $scrollID, anchor: .top)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: scrollID) { _, newID in
                if let newID {
                    nav.setScrollAnchor(newID, for: scrollSurface)
                }
            }
            .onAppear {
                if let saved = nav.scrollAnchor(for: scrollSurface) {
                    scrollID = saved
                }
                if nav.focusTarget == .composer(conversationID: conversationID, rootID: nil) {
                    composerFocused = true
                }
            }
            .onChange(of: conversationID) { _, _ in
                scrollID = nav.scrollAnchor(for: scrollSurface)
            }

            IMV2ComposerBar(
                text: draftBinding,
                placeholder: conversation?.kind == .channel ? "Message #\(titleText)" : "Message \(titleText)",
                isSending: isSending,
                isFocused: $composerFocused,
                onSend: sendCurrentDraft
            )
            .frame(maxWidth: IMV2Space.readableMeasure)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, IMV2Space.margin)
            .padding(.vertical, IMV2Space.md)
            .onChange(of: composerFocused) { _, focused in
                let target = IMV2FocusTarget.composer(conversationID: conversationID, rootID: nil)
                if focused {
                    nav.focusTarget = target
                } else if nav.focusTarget == target {
                    nav.focusTarget = nil
                }
            }
        }
        .background(IMV2Color.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ScreenTitleItem(leading: true) {
                titlePill
            }

            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if let peer = peerMember {
                        Button("View Profile", systemImage: "person.crop.circle") {
                            nav.openMemberProfile(peer.id, in: layoutMode)
                        }
                    }
                    Button("Mark as Read", systemImage: "checkmark.circle") {
                        Task { await markConversationRead() }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("Conversation options")
            }
        }
    }

    // MARK: - Title Pill

    private var titlePill: some View {
        HStack(spacing: IMV2Space.md) {
            if conversation?.kind == .channel {
                Image(systemName: "number")
                    .font(.subheadline.bold())
                    .foregroundStyle(IMV2Color.label2)
            } else {
                IMV2MemberAvatar(
                    member: peerMember,
                    fallbackName: titleText,
                    size: 26,
                    showsPresence: false
                )
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text(titleText)
                        .font(.headline.bold())
                        .foregroundStyle(IMV2Color.label)
                        .lineLimit(1)
                    if peerMember?.isBot == true {
                        IMV2BotTag()
                    }
                }
                HStack(spacing: 4) {
                    if let peer = peerMember {
                        Circle()
                            .fill(peer.online ? IMV2Color.presence : IMV2Color.label3)
                            .frame(width: 6, height: 6)
                    }
                    Text(subtitleText)
                        .font(.caption)
                        .foregroundStyle(IMV2Color.label3)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .gianGlassSurface(in: Capsule())
    }

    // MARK: - Message Stream

    @ViewBuilder
    private var messageStream: some View {
        let readCursor = store.readCursorByConversation[conversationID] ?? 0
        let firstUnreadID = messages.first(where: { $0.seq > readCursor && $0.sender.id != store.currentMemberID })?.id

        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
            let prev = index > 0 ? messages[index - 1] : nil
            let showDayHeader = prev == nil || !Calendar.current.isDate(prev!.createdAt, inSameDayAs: message.createdAt)
            let isGrouped = !showDayHeader
                && prev?.sender.id == message.sender.id
                && message.createdAt.timeIntervalSince(prev!.createdAt) < 300
                && firstUnreadID != message.id

            VStack(alignment: .leading, spacing: 0) {
                if showDayHeader {
                    dayDivider(for: message.createdAt)
                }
                if firstUnreadID == message.id {
                    newUnreadDivider
                }
                IMV2MessageRow(
                    store: store,
                    message: message,
                    isGrouped: isGrouped,
                    onTapSender: { memberID in
                        nav.openMemberProfile(memberID, in: layoutMode)
                    },
                    onOpenThread: {
                        nav.openThread(conversationID: conversationID, rootID: message.id)
                    },
                    onToggleReaction: { emoji in
                        Task { try? await store.toggleReaction(conversationID: conversationID, messageID: message.id, emoji: emoji) }
                    },
                    onToggleSave: {
                        let currentlySaved = store.savedItems.contains(where: { $0.messageID == message.id })
                        Task { try? await store.setLater(conversationID: conversationID, messageID: message.id, saved: !currentlySaved) }
                    }
                )
            }
            .id(message.id)
        }
    }

    private func dayDivider(for date: Date) -> some View {
        let label: String = {
            let cal = Calendar.current
            if cal.isDateInToday(date) { return "Today" }
            if cal.isDateInYesterday(date) { return "Yesterday" }
            return date.formatted(.dateTime.weekday(.wide).month().day())
        }()

        return HStack(spacing: IMV2Space.gap) {
            Text(label)
                .font(.subheadline.bold())
                .foregroundStyle(IMV2Color.label)
            Rectangle()
                .fill(IMV2Color.hairline)
                .frame(height: 0.5)
        }
        .padding(.horizontal, IMV2Space.margin)
        .padding(.top, IMV2Space.margin)
        .padding(.bottom, IMV2Space.md)
    }

    private var newUnreadDivider: some View {
        HStack(spacing: IMV2Space.md) {
            Rectangle()
                .fill(IMV2Color.badge)
                .frame(height: 1)
            Text("New")
                .font(.caption2.bold())
                .foregroundStyle(IMV2Color.onBadge)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(IMV2Color.badge, in: Capsule())
        }
        .padding(.horizontal, IMV2Space.margin)
        .padding(.vertical, IMV2Space.md)
    }

    private var emptyConversationBanner: some View {
        VStack(alignment: .leading, spacing: IMV2Space.gap) {
            Image(systemName: conversation?.kind == .channel ? "number" : "bubble.left.and.bubble.right")
                .font(.title2.bold())
                .foregroundStyle(IMV2Color.accentText(for: accent))
                .frame(width: 48, height: 48)
                .background(
                    IMV2Color.accentSoft(for: accent),
                    in: RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
                )

            Text(conversation?.kind == .channel ? "This is the very beginning of #\(titleText)" : "Start chatting with \(titleText)")
                .font(.title3.bold())
                .foregroundStyle(IMV2Color.label)

            if let topic = conversation?.topic, !topic.isEmpty {
                Text(topic)
                    .font(.subheadline)
                    .foregroundStyle(IMV2Color.label2)
            } else {
                Text("Drop a message below or @mention a bot when you want it to pick something up.")
                    .font(.subheadline)
                    .foregroundStyle(IMV2Color.label2)
            }
        }
        .padding(.horizontal, IMV2Space.margin)
        .padding(.top, IMV2Space.emptyRhythm)
    }

    // MARK: - Actions

    private func sendCurrentDraft() {
        let body = store.draftText(conversationID: conversationID, rootID: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !isSending else { return }
        isSending = true
        Task {
            defer { isSending = false }
            _ = try? await store.sendMessage(conversationID: conversationID, body: body)
        }
    }

    private func markConversationRead() async {
        if let maxSeq = messages.map(\.seq).max(), maxSeq > 0 {
            try? await store.markRead(conversationID: conversationID, seq: maxSeq)
        }
    }
}

// MARK: - Thread View (Docked Inspector or Pushed Detail)

struct IMV2ThreadView: View {
    let store: IMV2Store
    @Bindable var nav: IMV2NavigationModel
    let conversationID: String
    let rootID: String
    let isDockedInspector: Bool

    @Environment(\.gianAccent) private var accent
    @FocusState private var composerFocused: Bool
    @State private var scrollID: String?
    @State private var alsoSendToChannel = false
    @State private var isSending = false

    private var conversation: IMV2Conversation? {
        store.conversationsByID[conversationID]
    }

    private var parentMessage: IMV2Message? {
        store.messagesByConversation[conversationID]?.first(where: { $0.id == rootID })
    }

    private var replies: [IMV2Message] {
        (store.threadMessagesByRoot[rootID] ?? []).filter { !$0.isDeleted }
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: { store.draftText(conversationID: conversationID, rootID: rootID) },
            set: { newValue in
                Task { await store.setDraft(conversationID: conversationID, rootID: rootID, body: newValue) }
            }
        )
    }

    private var scrollSurface: IMV2ScrollSurface {
        .thread(conversationID: conversationID, rootID: rootID)
    }

    private var channelLabel: String {
        guard let conv = conversation else { return "conversation" }
        return conv.kind == .channel ? "#\(conv.name)" : "conversation"
    }

    var body: some View {
        VStack(spacing: 0) {
            if isDockedInspector {
                dockedHeader
                Rectangle().fill(IMV2Color.hairline).frame(height: 0.5)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let parent = parentMessage {
                        IMV2MessageRow(
                            store: store,
                            message: parent,
                            isGrouped: false,
                            showsThreadSummary: false,
                            onTapSender: { nav.openMemberProfile($0, in: nav.activeMode ?? .compactRail) },
                            onOpenThread: {},
                            onToggleReaction: { emoji in
                                Task { try? await store.toggleReaction(conversationID: conversationID, messageID: parent.id, emoji: emoji) }
                            },
                            onToggleSave: {
                                let saved = store.savedItems.contains(where: { $0.messageID == parent.id })
                                Task { try? await store.setLater(conversationID: conversationID, messageID: parent.id, saved: !saved) }
                            }
                        )
                        .id(parent.id)
                    }

                    HStack {
                        Text(replies.count == 1 ? "1 reply" : "\(replies.count) replies")
                            .font(.subheadline.bold())
                            .foregroundStyle(IMV2Color.label2)
                        Rectangle()
                            .fill(IMV2Color.hairline)
                            .frame(height: 0.5)
                    }
                    .padding(.horizontal, IMV2Space.margin)
                    .padding(.vertical, IMV2Space.gap)

                    ForEach(replies) { reply in
                        IMV2MessageRow(
                            store: store,
                            message: reply,
                            isGrouped: false,
                            showsThreadSummary: false,
                            onTapSender: { nav.openMemberProfile($0, in: nav.activeMode ?? .compactRail) },
                            onOpenThread: {},
                            onToggleReaction: { emoji in
                                Task { try? await store.toggleReaction(conversationID: conversationID, messageID: reply.id, emoji: emoji) }
                            },
                            onToggleSave: {
                                let saved = store.savedItems.contains(where: { $0.messageID == reply.id })
                                Task { try? await store.setLater(conversationID: conversationID, messageID: reply.id, saved: !saved) }
                            }
                        )
                        .id(reply.id)
                    }
                }
                .padding(.bottom, IMV2Space.margin)
            }
            .defaultScrollAnchor(.bottom)
            .scrollPosition(id: $scrollID, anchor: .top)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: scrollID) { _, newID in
                if let newID { nav.setScrollAnchor(newID, for: scrollSurface) }
            }
            .onAppear {
                if let saved = nav.scrollAnchor(for: scrollSurface) {
                    scrollID = saved
                }
                if nav.focusTarget == .composer(conversationID: conversationID, rootID: rootID) {
                    composerFocused = true
                }
            }

            VStack(alignment: .leading, spacing: IMV2Space.md) {
                Button {
                    alsoSendToChannel.toggle()
                } label: {
                    HStack(spacing: IMV2Space.md) {
                        Image(systemName: alsoSendToChannel ? "checkmark.square.fill" : "square")
                            .foregroundStyle(alsoSendToChannel ? IMV2Color.accent(for: accent) : IMV2Color.label3)
                        Text("Also send to \(channelLabel)")
                            .font(.footnote)
                            .foregroundStyle(IMV2Color.label2)
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, IMV2Space.margin)

                IMV2ComposerBar(
                    text: draftBinding,
                    placeholder: "Reply…",
                    isSending: isSending,
                    isFocused: $composerFocused,
                    onSend: sendReply
                )
                .padding(.horizontal, IMV2Space.margin)
            }
            .padding(.vertical, IMV2Space.md)
            .onChange(of: composerFocused) { _, focused in
                let target = IMV2FocusTarget.composer(conversationID: conversationID, rootID: rootID)
                if focused {
                    nav.focusTarget = target
                } else if nav.focusTarget == target {
                    nav.focusTarget = nil
                }
            }
        }
        .background(IMV2Color.background)
        .navigationTitle("Thread")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var dockedHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text("Thread")
                    .font(.headline.bold())
                    .foregroundStyle(IMV2Color.label)
                Text(channelLabel)
                    .font(.footnote)
                    .foregroundStyle(IMV2Color.label3)
            }
            Spacer()
            Button {
                nav.popPane()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(IMV2Color.label2)
                    .frame(width: 32, height: 32)
                    .gianGlassSurface(in: Circle(), interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close thread")
        }
        .padding(.horizontal, IMV2Space.margin)
        .padding(.vertical, 10)
    }

    private func sendReply() {
        let body = store.draftText(conversationID: conversationID, rootID: rootID)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !isSending else { return }
        isSending = true
        Task {
            defer { isSending = false }
            _ = try? await store.sendMessage(
                conversationID: conversationID,
                body: body,
                rootID: rootID,
                alsoSend: alsoSendToChannel
            )
        }
    }
}

// MARK: - Slack Message Row

struct IMV2MessageRow: View {
    let store: IMV2Store
    let message: IMV2Message
    let isGrouped: Bool
    var showsThreadSummary: Bool = true
    var onTapSender: (String) -> Void
    var onOpenThread: () -> Void
    var onToggleReaction: (String) -> Void
    var onToggleSave: () -> Void

    @Environment(\.gianAccent) private var accent

    private var sender: IMV2Member? {
        store.membersByID[message.sender.id]
    }

    private var senderName: String {
        sender?.displayName ?? message.sender.id
    }

    private var isBot: Bool {
        sender?.isBot == true || message.sender.kind == .bot
    }

    private var threadReplies: [IMV2Message] {
        (store.threadMessagesByRoot[message.id] ?? []).filter { !$0.isDeleted }
    }

    private var resolvedReplyCount: Int {
        max(message.replyCount, threadReplies.count)
    }

    var body: some View {
        HStack(alignment: .top, spacing: IMV2Space.gap) {
            if isGrouped {
                Color.clear
                    .frame(width: IMV2Space.avatarMessage, height: 1)
            } else {
                Button {
                    onTapSender(message.sender.id)
                } label: {
                    IMV2MemberAvatar(
                        member: sender,
                        fallbackName: senderName,
                        isSelf: message.sender.id == store.currentMemberID,
                        size: IMV2Space.avatarMessage
                    )
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 5) {
                if !isGrouped {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Button {
                            onTapSender(message.sender.id)
                        } label: {
                            Text(senderName)
                                .font(.body.bold())
                                .foregroundStyle(IMV2Color.label)
                        }
                        .buttonStyle(.plain)

                        if isBot {
                            IMV2BotTag()
                        }

                        Text(IMV2TimeFormat.messageTime(message.createdAt))
                            .font(.footnote)
                            .foregroundStyle(IMV2Color.label3)

                        if message.isEdited {
                            Text("(edited)")
                                .font(.caption2)
                                .foregroundStyle(IMV2Color.label3)
                        }
                        Spacer(minLength: 0)
                    }
                }

                // Reuses Gian's MarkdownView from UI/Transcript/
                MarkdownView(source: message.body)
                    .foregroundStyle(IMV2Color.label)

                if !message.attachments.isEmpty {
                    attachmentsView
                }

                if !message.reactions.isEmpty {
                    reactionsRow
                }

                if showsThreadSummary && resolvedReplyCount > 0 {
                    threadSummaryRow
                }

                if message.deliveryState == .sending {
                    Text("Sending…")
                        .font(.caption)
                        .foregroundStyle(IMV2Color.label3)
                } else if message.deliveryState == .failed {
                    Text("Not sent")
                        .font(.caption)
                        .foregroundStyle(IMV2Color.badge)
                }
            }
        }
        .padding(.horizontal, IMV2Space.margin)
        .padding(.vertical, isGrouped ? IMV2Space.sm : 8)
        .contextMenu {
            Button("Reply in Thread", systemImage: "text.bubble", action: onOpenThread)
            Button("React ✅", systemImage: "face.smiling") { onToggleReaction("✅") }
            Button("Save for Later", systemImage: "bookmark", action: onToggleSave)
        }
    }

    private var attachmentsView: some View {
        VStack(alignment: .leading, spacing: IMV2Space.md) {
            let images = message.attachments.filter { $0.contentType.hasPrefix("image/") }
            let files = message.attachments.filter { !$0.contentType.hasPrefix("image/") }

            if !images.isEmpty {
                HStack(spacing: IMV2Space.md) {
                    ForEach(images.prefix(2)) { att in
                        VStack(alignment: .leading, spacing: 4) {
                            Image(systemName: "photo")
                                .font(.title2)
                                .foregroundStyle(IMV2Color.label3)
                            Text(att.name)
                                .font(.caption)
                                .foregroundStyle(IMV2Color.label2)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: 140, minHeight: 74)
                        .padding(IMV2Space.md)
                        .background(IMV2Color.surface2, in: RoundedRectangle(cornerRadius: IMV2Radius.medium, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: IMV2Radius.medium, style: .continuous)
                                .stroke(IMV2Color.hairline, lineWidth: 0.5)
                        )
                    }
                }
            }

            ForEach(files) { file in
                HStack(spacing: IMV2Space.gap) {
                    Image(systemName: "doc.text.fill")
                        .font(.title3)
                        .foregroundStyle(IMV2Color.accentText(for: accent))
                        .frame(width: 34, height: 34)
                        .background(IMV2Color.accentSoft(for: accent), in: RoundedRectangle(cornerRadius: IMV2Radius.medium, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(file.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(IMV2Color.label)
                            .lineLimit(1)
                        Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                            .font(.caption)
                            .foregroundStyle(IMV2Color.label3)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(IMV2Color.surface, in: RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
                        .stroke(IMV2Color.hairline2, lineWidth: 0.5)
                )
            }
        }
    }

    private var reactionsRow: some View {
        HStack(spacing: 6) {
            let meID = store.currentMemberID ?? ""
            ForEach(message.reactions, id: \.emoji) { reaction in
                let isMine = reaction.memberIDs.contains(meID)
                Button {
                    onToggleReaction(reaction.emoji)
                } label: {
                    HStack(spacing: 4) {
                        Text(reaction.emoji)
                            .font(.footnote)
                        Text("\(reaction.count)")
                            .font(.footnote.bold().monospacedDigit())
                            .foregroundStyle(isMine ? IMV2Color.accentText(for: accent) : IMV2Color.label2)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        isMine ? IMV2Color.accentSoft(for: accent) : IMV2Color.surface2,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().stroke(
                            isMine ? IMV2Color.accent(for: accent) : IMV2Color.hairline,
                            lineWidth: isMine ? 1 : 0.5
                        )
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 2)
    }

    private var threadSummaryRow: some View {
        let participantIDs: [String] = {
            var seen: [String] = []
            for reply in threadReplies {
                if !seen.contains(reply.sender.id) {
                    seen.append(reply.sender.id)
                }
                if seen.count == 3 { break }
            }
            return seen
        }()

        return Button(action: onOpenThread) {
            HStack(spacing: IMV2Space.md) {
                if !participantIDs.isEmpty {
                    HStack(spacing: -5) {
                        ForEach(participantIDs, id: \.self) { pid in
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
                Text(resolvedReplyCount == 1 ? "1 reply" : "\(resolvedReplyCount) replies")
                    .font(.subheadline.bold())
                    .foregroundStyle(IMV2Color.accentText(for: accent))
                if let lastAt = message.lastReplyAt ?? threadReplies.last?.createdAt {
                    Text("Last reply \(IMV2TimeFormat.short(lastAt))")
                        .font(.footnote)
                        .foregroundStyle(IMV2Color.label3)
                }
            }
            .padding(.top, 2)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Slack Glass Composer Pill

struct IMV2ComposerBar: View {
    @Binding var text: String
    let placeholder: String
    let isSending: Bool
    var isFocused: FocusState<Bool>.Binding
    var onSend: () -> Void

    @Environment(\.gianAccent) private var accent

    private var hasDraft: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(alignment: .center, spacing: IMV2Space.md) {
            Image(systemName: "plus")
                .font(.body.weight(.medium))
                .foregroundStyle(IMV2Color.label2)
                .frame(width: 30, height: 30)
                .background(IMV2Color.fill, in: Circle())
                .accessibilityHidden(true)

            TextField(placeholder, text: $text, axis: .vertical)
                .font(.body)
                .foregroundStyle(IMV2Color.label)
                .lineLimit(1...5)
                .focused(isFocused)
                .submitLabel(.send)
                .onSubmit {
                    if hasDraft { onSend() }
                }

            if hasDraft {
                Button(action: onSend) {
                    Image(systemName: "arrow.up")
                        .font(.subheadline.bold())
                        .foregroundStyle(IMV2Color.onAccent)
                        .frame(width: 32, height: 32)
                        .background(IMV2Color.accent(for: accent), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(isSending)
                .accessibilityLabel("Send message")
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "face.smiling")
                    Image(systemName: "mic")
                }
                .font(.body)
                .foregroundStyle(IMV2Color.label3)
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(minHeight: IMV2Space.pillHeight)
        .background(IMV2Color.surface, in: Capsule())
        .overlay(Capsule().stroke(IMV2Color.hairline2, lineWidth: 0.5))
    }
}

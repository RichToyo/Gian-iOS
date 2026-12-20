import SwiftUI
import GianCore

// MARK: - Shared Row Wiring

/// Builds a row's actions for the conversation and thread screens, so both
/// react, save, edit, delete, retry and open images the same way.
@MainActor
struct IMV2RowActionsFactory {
    let store: IMV2Store
    let nav: IMV2NavigationModel
    let layoutMode: IMV2ShellMode
    /// The thread the row is shown in (`nil` in the channel/DM stream).
    let threadRootID: String?
    var onAddReaction: (IMV2Message) -> Void
    var onDelete: (IMV2Message) -> Void

    func actions(for message: IMV2Message, opensThread: Bool) -> IMV2MessageActions {
        let store = store
        let nav = nav
        let isMine = message.sender.id == store.currentMemberID
        let canChange = isMine && !message.isDeleted && message.deliveryState == .sent
        let editRoot = threadRootID
        return IMV2MessageActions(
            onTapSender: { nav.openMemberProfile($0, in: layoutMode) },
            // Replies (also-sent rows) open their root's thread; roots their own.
            onOpenThread: opensThread ? { nav.openThread(conversationID: message.conversationID, rootID: message.rootID ?? message.id) } : nil,
            onToggleReaction: { emoji in
                Task { try? await store.toggleReaction(conversationID: message.conversationID, messageID: message.id, emoji: emoji) }
            },
            onAddReaction: { onAddReaction(message) },
            onToggleSave: {
                let saved = store.savedItems.contains { $0.messageID == message.id && !$0.done }
                Task { try? await store.setLater(conversationID: message.conversationID, messageID: message.id, saved: !saved) }
            },
            onEdit: canChange ? {
                nav.editing = IMV2EditingState(
                    conversationID: message.conversationID,
                    rootID: editRoot,
                    messageID: message.id,
                    text: message.body
                )
            } : nil,
            onDelete: canChange ? { onDelete(message) } : nil,
            onOpenImage: { index in
                nav.lightbox = IMV2LightboxState(conversationID: message.conversationID, messageID: message.id, index: index)
            },
            onRetry: message.deliveryState == .failed ? {
                Task {
                    _ = try? await store.sendMessage(
                        conversationID: message.conversationID,
                        body: message.body,
                        rootID: message.rootID,
                        alsoSend: message.alsoSend,
                        mentions: message.mentions,
                        attachments: message.attachments,
                        clientMsgID: message.clientMsgID
                    )
                }
            } : nil
        )
    }
}

/// Debounces read-cursor writes while rows scroll into view.
@MainActor
final class IMV2ReadMarker {
    private var seenSeq: Int64 = 0
    private var task: Task<Void, Never>?

    func reset() {
        seenSeq = 0
        task?.cancel()
        task = nil
    }

    func noteSeen(_ seq: Int64, currentCursor: @escaping @MainActor () -> Int64, mark: @escaping @MainActor (Int64) async -> Void) {
        guard seq > seenSeq else { return }
        seenSeq = seq
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self else { return }
            if let target = IMV2ReadSync.seqToMark(seenSeq: self.seenSeq, currentCursor: currentCursor()) {
                await mark(target)
            }
        }
    }
}

// MARK: - Channel / DM Conversation

/// Slack-style channel or DM bound to `IMV2Store`: grouped stream with day
/// headers and the "New" line, tombstones, image grids, file chips,
/// reactions, thread bars, the bot "working…" line and the composer.
/// Rows marked as seen move the read cursor (`POST /v2/read`).
struct IMV2ConversationView: View {
    let store: IMV2Store
    @Bindable var nav: IMV2NavigationModel
    let conversationID: String
    let layoutMode: IMV2ShellMode

    @Environment(\.gianAccent) private var accent
    @Environment(\.imv2ReferenceDate) private var referenceDate

    @State private var scrollID: String?
    @State private var openedReadCursor: Int64?
    @State private var readMarker = IMV2ReadMarker()
    @State private var reactionTarget: IMV2Message?
    @State private var deleteTarget: IMV2Message?
    @State private var highlightedID: String?
    /// A saved anchor or highlight waiting for its message to load.
    @State private var pendingAnchorID: String?
    @State private var pendingHighlightID: String?

    private static let bottomID = "conversation.bottom"

    private var conversation: IMV2Conversation? { store.conversationsByID[conversationID] }
    private var messages: [IMV2Message] { store.messagesByConversation[conversationID] ?? [] }
    private var now: Date { referenceDate ?? Date() }

    private var peerMember: IMV2Member? {
        guard let conv = conversation, conv.kind == .dm else { return nil }
        return conv.peerMemberID(excluding: store.currentMemberID ?? "").flatMap { store.membersByID[$0] }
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

    private var workingIndicators: [IMV2WorkingIndicator] {
        IMV2WorkingLogic.indicators(store.workingByConversation[conversationID] ?? [], rootID: nil, now: now)
    }

    private var rowFactory: IMV2RowActionsFactory {
        IMV2RowActionsFactory(
            store: store,
            nav: nav,
            layoutMode: layoutMode,
            threadRootID: nil,
            onAddReaction: { reactionTarget = $0 },
            onDelete: { deleteTarget = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if messages.isEmpty {
                            emptyConversationBanner
                        } else {
                            if messages.count < 6 { channelIntro }
                            stream
                        }
                        Color.clear.frame(height: 1).id(Self.bottomID)
                    }
                    .frame(maxWidth: IMV2Space.readableMeasure, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.top, IMV2Space.md)
                    .padding(.bottom, IMV2Space.md)
                }
                .defaultScrollAnchor(.bottom)
                .scrollPosition(id: $scrollID, anchor: .top)
                .scrollDismissesKeyboard(.immediately)
                .accessibilityIdentifier("conversation.stream")
                .onChange(of: scrollID) { _, newID in
                    if let newID, newID != Self.bottomID {
                        nav.setScrollAnchor(newID, for: .conversation(conversationID))
                    }
                }
                .onChange(of: messages.last?.id) { old, _ in
                    // Your own new message: jump to it (clear the pinned row first).
                    guard old != nil, let last = messages.last, last.sender.id == store.currentMemberID else { return }
                    scrollID = nil
                    withAnimation(.snappy) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                }
                .onChange(of: messages.count) { _, _ in
                    applyPendingAnchorAndHighlight()
                }
            }

            IMV2WorkingIndicatorBar(store: store, indicators: workingIndicators)
                .frame(maxWidth: IMV2Space.readableMeasure, alignment: .leading)
                .frame(maxWidth: .infinity)

            IMV2ChatComposer(
                store: store,
                nav: nav,
                conversationID: conversationID,
                rootID: nil,
                placeholder: conversation?.kind == .channel ? "Message #\(titleText)" : "Message \(titleText)"
            )
            .frame(maxWidth: IMV2Space.readableMeasure)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, IMV2Space.margin)
            .padding(.top, IMV2Space.md)
            .padding(.bottom, IMV2Space.md)
        }
        .animation(.easeOut(duration: 0.2), value: workingIndicators.map(\.id))
        .background(IMV2Color.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ScreenTitleItem(leading: true) {
                titlePill
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    if let peer = peerMember {
                        Button("View Profile", systemImage: "person.crop.circle") {
                            nav.openMemberProfile(peer.id, in: layoutMode)
                        }
                    }
                    Button("Mark as Read", systemImage: "checkmark.circle") {
                        Task { await markConversationRead() }
                    }
                    Button("Copy Link", systemImage: "link") {
                        UIPasteboard.general.string = "gian://im/c/\(conversationID)"
                    }
                }
                .accessibilityLabel("Conversation options")
            }
        }
        .task(id: conversationID) {
            readMarker.reset()
            openedReadCursor = nil
            captureReadCursorIfSynced()
            pendingAnchorID = nav.scrollAnchor(for: .conversation(conversationID))
            pendingHighlightID = nav.highlightedMessageID
            nav.highlightedMessageID = nil
            applyPendingAnchorAndHighlight()
        }
        // The "New" line uses the server's cursor, so it is placed only after
        // the fetch (a cached 0 would put it above message #1).
        .onChange(of: store.syncedReadCursorConversations.contains(conversationID)) { _, _ in
            captureReadCursorIfSynced()
        }
        .onChange(of: nav.highlightedMessageID) { _, target in
            guard let target else { return }
            pendingHighlightID = target
            pendingAnchorID = nav.scrollAnchor(for: .conversation(conversationID)) ?? target
            nav.highlightedMessageID = nil
            applyPendingAnchorAndHighlight()
        }
        .sheet(item: $reactionTarget) { message in
            IMV2EmojiPicker(title: "Add Reaction") { emoji in
                Task { try? await store.toggleReaction(conversationID: message.conversationID, messageID: message.id, emoji: emoji) }
            }
        }
        .confirmationDialog(
            "Delete this message?",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible,
            presenting: deleteTarget
        ) { message in
            Button("Delete Message", role: .destructive) {
                Task { try? await store.deleteMessage(conversationID: message.conversationID, messageID: message.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Everyone in the conversation will see that it was deleted.")
        }
    }

    // MARK: Title

    private var titlePill: some View {
        HStack(spacing: IMV2Space.md) {
            if conversation?.kind == .channel {
                Image(systemName: "number")
                    .font(.subheadline.bold())
                    .foregroundStyle(IMV2Color.label2)
            } else {
                IMV2MemberAvatar(member: peerMember, fallbackName: titleText, size: 26, showsPresence: false)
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
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("conversation.title")
    }

    // MARK: Stream

    @ViewBuilder
    private var stream: some View {
        let items = IMV2StreamBuilder.items(
            for: messages,
            readCursor: openedReadCursor,
            currentMemberID: store.currentMemberID
        )
        let factory = rowFactory
        let allWorking = store.workingByConversation[conversationID] ?? []
        let names = store.membersByID.mapValues(\.displayName)

        ForEach(items) { item in
            let message = item.message
            let alsoSentRoot = message.isAlsoSentReply
                ? store.threadRoot(conversationID: conversationID, rootID: message.threadRootID)
                : nil
            VStack(alignment: .leading, spacing: 0) {
                if item.showsDayHeader {
                    IMV2DayDivider(label: IMV2StreamBuilder.dayLabel(for: message.createdAt, now: now))
                }
                if item.isFirstUnread {
                    IMV2NewMessagesDivider()
                }
                IMV2MessageRow(
                    store: store,
                    message: message,
                    isGrouped: item.isGrouped,
                    threadSummary: message.isThreadReply ? nil : IMV2ThreadSummary.make(
                        root: message,
                        replies: store.threadMessagesByRoot[message.id] ?? [],
                        unreadCount: store.threadUnreadCountByRoot[message.id] ?? 0
                    ),
                    threadWorkingLabel: IMV2WorkingLogic.label(
                        for: IMV2WorkingLogic.indicators(allWorking, rootID: message.id, now: now),
                        names: names
                    ),
                    isSaved: store.savedItems.contains { $0.messageID == message.id && !$0.done },
                    showsAlsoSentContext: true,
                    alsoSentRoot: alsoSentRoot,
                    isHighlighted: highlightedID == message.id,
                    opensThreadOnTap: true,
                    actions: factory.actions(for: message, opensThread: !message.isDeleted)
                )
            }
            .id(message.id)
            .onAppear { noteSeen(message) }
            .task(id: message.isAlsoSentReply && alsoSentRoot == nil ? message.id : "") {
                // An also-sent reply to an older thread: fetch its root for the excerpt.
                guard message.isAlsoSentReply, alsoSentRoot == nil else { return }
                _ = await store.threadRootMessage(conversationID: conversationID, rootID: message.threadRootID)
            }
        }
    }

    private var channelIntro: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(conversation?.kind == .channel ? "#\(titleText)" : titleText)
                .font(.title3.bold())
                .foregroundStyle(IMV2Color.label)
            if let topic = conversation?.topic, !topic.isEmpty {
                Text(topic)
                    .font(.subheadline)
                    .foregroundStyle(IMV2Color.label2)
            }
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
                .background(IMV2Color.accentSoft(for: accent), in: RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous))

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

    // MARK: Read Cursor, Anchor & Highlight

    private func captureReadCursorIfSynced() {
        guard openedReadCursor == nil, store.syncedReadCursorConversations.contains(conversationID) else { return }
        openedReadCursor = store.readCursorByConversation[conversationID] ?? conversation?.lastReadSeq ?? 0
    }

    /// Scrolls to the saved anchor and flashes the highlight once their
    /// message is in the stream (it may arrive after an async load).
    private func applyPendingAnchorAndHighlight() {
        if let anchor = pendingAnchorID, messages.contains(where: { $0.id == anchor }) {
            scrollID = anchor
            pendingAnchorID = nil
        }
        if let target = pendingHighlightID, messages.contains(where: { $0.id == target }) {
            pendingHighlightID = nil
            highlightedID = target
            if scrollID != target, pendingAnchorID == nil, nav.scrollAnchor(for: .conversation(conversationID)) == nil {
                scrollID = target
            }
            Task {
                try? await Task.sleep(for: .seconds(2))
                withAnimation(.easeOut(duration: 0.6)) {
                    if highlightedID == target { highlightedID = nil }
                }
            }
        }
    }

    private func noteSeen(_ message: IMV2Message) {
        guard message.deliveryState == .sent, message.seq > 0 else { return }
        let store = store
        let conversationID = conversationID
        readMarker.noteSeen(
            message.seq,
            currentCursor: { store.readCursorByConversation[conversationID] ?? 0 },
            mark: { seq in try? await store.markRead(conversationID: conversationID, seq: seq) }
        )
    }

    private func markConversationRead() async {
        if let latest = IMV2ReadSync.latestSeq(in: messages) {
            try? await store.markRead(conversationID: conversationID, seq: latest)
        }
    }
}

// MARK: - Dividers

struct IMV2DayDivider: View {
    let label: String

    var body: some View {
        HStack(spacing: IMV2Space.gap) {
            Rectangle().fill(IMV2Color.hairline).frame(height: 0.5)
            Text(label)
                .font(.footnote.bold())
                .foregroundStyle(IMV2Color.label2)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .overlay(Capsule().stroke(IMV2Color.hairline, lineWidth: 0.5))
            Rectangle().fill(IMV2Color.hairline).frame(height: 0.5)
        }
        .padding(.horizontal, IMV2Space.margin)
        .padding(.top, IMV2Space.gap)
        .padding(.bottom, IMV2Space.sm)
        .accessibilityAddTraits(.isHeader)
    }
}

struct IMV2NewMessagesDivider: View {
    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(IMV2Color.badge).frame(height: 1)
            Text("New")
                .font(.caption.bold())
                .foregroundStyle(IMV2Color.onBadge)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(IMV2Color.badge, in: Capsule())
        }
        .padding(.leading, 0)
        .padding(.trailing, IMV2Space.margin)
        .padding(.vertical, IMV2Space.sm)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("New messages")
        .accessibilityIdentifier("conversation.newDivider")
    }
}

// MARK: - Thread View (Full-Width Page)

/// A thread: the parent message with its full date, "N replies", the replies,
/// the bot "working…" line, "Also send to #channel" and the reply composer.
/// Seen replies move the thread read cursor (`POST /v2/threads/read`).
struct IMV2ThreadView: View {
    let store: IMV2Store
    @Bindable var nav: IMV2NavigationModel
    let conversationID: String
    let rootID: String

    @Environment(\.imv2ReferenceDate) private var referenceDate

    @State private var scrollID: String?
    @State private var openedReadCursor: Int64?
    @State private var readMarker = IMV2ReadMarker()
    @State private var reactionTarget: IMV2Message?
    @State private var deleteTarget: IMV2Message?
    @State private var rootLookupFinished = false
    @State private var pendingAnchorID: String?

    private static let bottomID = "thread.bottom"

    private var conversation: IMV2Conversation? { store.conversationsByID[conversationID] }
    private var now: Date { referenceDate ?? Date() }

    /// The root from the timeline, the thread page, or `GET /v2/message`
    /// (deep links and older threads), so it never spins forever.
    private var parentMessage: IMV2Message? {
        store.threadRoot(conversationID: conversationID, rootID: rootID)
    }

    private var replies: [IMV2Message] {
        store.threadMessagesByRoot[rootID] ?? []
    }

    private var replyCount: Int {
        max(parentMessage?.replyCount ?? 0, replies.filter { !$0.isDeleted }.count)
    }

    private var placeLabel: String {
        guard let conv = conversation else { return "conversation" }
        if conv.kind == .channel { return "#\(conv.name)" }
        let peer = conv.peerMemberID(excluding: store.currentMemberID ?? "").flatMap { store.membersByID[$0] }
        return peer?.displayName ?? "Direct message"
    }

    private var alsoSendLabel: String {
        conversation?.kind == .channel ? "Also send to \(placeLabel)" : "Also send as direct message"
    }

    private var workingIndicators: [IMV2WorkingIndicator] {
        IMV2WorkingLogic.indicators(store.workingByConversation[conversationID] ?? [], rootID: rootID, now: now)
    }

    private var layoutMode: IMV2ShellMode { nav.activeMode ?? .compactRail }

    var body: some View {
        let factory = IMV2RowActionsFactory(
            store: store,
            nav: nav,
            layoutMode: layoutMode,
            threadRootID: rootID,
            onAddReaction: { reactionTarget = $0 },
            onDelete: { deleteTarget = $0 }
        )
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let parent = parentMessage {
                            IMV2MessageRow(
                                store: store,
                                message: parent,
                                isGrouped: false,
                                timestampStyle: .dayAndTime,
                                isSaved: store.savedItems.contains { $0.messageID == parent.id && !$0.done },
                                actions: factory.actions(for: parent, opensThread: false)
                            )
                            .id(parent.id)
                        } else if rootLookupFinished {
                            Label("The first message of this thread isn't available.", systemImage: "exclamationmark.bubble")
                                .font(.subheadline)
                                .foregroundStyle(IMV2Color.label3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(IMV2Space.margin)
                                .accessibilityIdentifier("thread.rootUnavailable")
                        } else {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                                .padding(IMV2Space.margin)
                        }

                        repliesSeparator

                        let items = IMV2StreamBuilder.items(
                            for: replies,
                            readCursor: openedReadCursor,
                            currentMemberID: store.currentMemberID
                        )
                        ForEach(items) { item in
                            VStack(alignment: .leading, spacing: 0) {
                                if item.isFirstUnread {
                                    IMV2NewMessagesDivider()
                                }
                                IMV2MessageRow(
                                    store: store,
                                    message: item.message,
                                    isGrouped: item.isGrouped,
                                    timestampStyle: .dayAndTime,
                                    isSaved: store.savedItems.contains { $0.messageID == item.message.id && !$0.done },
                                    threadTag: IMV2AlsoSendLogic.threadTag(for: item.message, conversation: conversation),
                                    actions: factory.actions(for: item.message, opensThread: false)
                                )
                            }
                            .id(item.message.id)
                            .onAppear { noteSeen(item.message) }
                        }
                        Color.clear.frame(height: 1).id(Self.bottomID)
                    }
                    .frame(maxWidth: IMV2Space.readableMeasure, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, IMV2Space.md)
                }
                .defaultScrollAnchor(.bottom)
                .scrollPosition(id: $scrollID, anchor: .top)
                .scrollDismissesKeyboard(.immediately)
                .accessibilityIdentifier("thread.stream")
                .onChange(of: scrollID) { _, newID in
                    if let newID, newID != Self.bottomID {
                        nav.setScrollAnchor(newID, for: .thread(conversationID: conversationID, rootID: rootID))
                    }
                }
                .onChange(of: replies.last?.id) { old, _ in
                    guard old != nil, replies.last?.sender.id == store.currentMemberID else { return }
                    scrollID = nil
                    withAnimation(.snappy) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                }
                .onChange(of: replies.count) { _, _ in
                    applyPendingAnchor()
                }
            }

            IMV2WorkingIndicatorBar(store: store, indicators: workingIndicators)

            IMV2ChatComposer(
                store: store,
                nav: nav,
                conversationID: conversationID,
                rootID: rootID,
                placeholder: "Reply…",
                alsoSendLabel: alsoSendLabel
            )
            .padding(.horizontal, IMV2Space.margin)
            .padding(.vertical, IMV2Space.md)
        }
        .animation(.easeOut(duration: 0.2), value: workingIndicators.map(\.id))
        .background(IMV2Color.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ScreenTitleItem(leading: true) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Thread")
                        .font(.headline.bold())
                        .foregroundStyle(IMV2Color.label)
                    Text(placeLabel)
                        .font(.caption)
                        .foregroundStyle(IMV2Color.label3)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .gianGlassSurface(in: Capsule())
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("thread.title")
            }
            ToolbarItem(placement: .topBarTrailing) {
                threadMenu
            }
        }
        .task(id: rootID) {
            readMarker.reset()
            openedReadCursor = nil
            rootLookupFinished = false
            captureReadCursorIfSynced()
            pendingAnchorID = nav.scrollAnchor(for: .thread(conversationID: conversationID, rootID: rootID))
            applyPendingAnchor()
            if parentMessage == nil {
                _ = await store.threadRootMessage(conversationID: conversationID, rootID: rootID)
            }
            rootLookupFinished = true
        }
        .onChange(of: store.syncedThreadReadCursorRoots.contains(rootID)) { _, _ in
            captureReadCursorIfSynced()
        }
        .sheet(item: $reactionTarget) { message in
            IMV2EmojiPicker(title: "Add Reaction") { emoji in
                Task { try? await store.toggleReaction(conversationID: message.conversationID, messageID: message.id, emoji: emoji) }
            }
        }
        .confirmationDialog(
            "Delete this message?",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible,
            presenting: deleteTarget
        ) { message in
            Button("Delete Message", role: .destructive) {
                Task { try? await store.deleteMessage(conversationID: message.conversationID, messageID: message.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Everyone in the thread will see that it was deleted.")
        }
    }

    private var repliesSeparator: some View {
        HStack(spacing: IMV2Space.gap) {
            Text(replyCount == 1 ? "1 reply" : "\(replyCount) replies")
                .font(.subheadline.bold())
                .foregroundStyle(IMV2Color.label)
                .accessibilityIdentifier("thread.replyCount")
            Rectangle()
                .fill(IMV2Color.hairline)
                .frame(height: 0.5)
        }
        .padding(.horizontal, IMV2Space.margin)
        .padding(.vertical, IMV2Space.gap)
        .background(alignment: .top) {
            Rectangle().fill(IMV2Color.hairline).frame(height: 0.5)
        }
    }

    private var threadMenu: some View {
        Menu("More", systemImage: "ellipsis") {
            Button("Mark Thread as Read", systemImage: "checkmark.circle") {
                Task { await markThreadRead() }
            }
            let following = store.isFollowingThread(rootID: rootID)
            Button(following ? "Unfollow Thread" : "Follow Thread", systemImage: following ? "bell.slash" : "bell") {
                Task { try? await store.setThreadFollow(conversationID: conversationID, rootID: rootID, following: !following) }
            }
            Button("Copy Link", systemImage: "link") {
                UIPasteboard.general.string = "gian://im/c/\(conversationID)?root=\(rootID)"
            }
        }
        .accessibilityLabel("Thread options")
    }

    private func captureReadCursorIfSynced() {
        guard openedReadCursor == nil, store.syncedThreadReadCursorRoots.contains(rootID) else { return }
        openedReadCursor = store.threadReadCursorByRoot[rootID] ?? 0
    }

    private func applyPendingAnchor() {
        guard let anchor = pendingAnchorID, replies.contains(where: { $0.id == anchor }) else { return }
        scrollID = anchor
        pendingAnchorID = nil
    }

    private func noteSeen(_ message: IMV2Message) {
        guard message.deliveryState == .sent, message.seq > 0 else { return }
        let store = store
        let conversationID = conversationID
        let rootID = rootID
        readMarker.noteSeen(
            message.seq,
            currentCursor: { store.threadReadCursorByRoot[rootID] ?? 0 },
            mark: { seq in try? await store.markThreadRead(conversationID: conversationID, rootID: rootID, seq: seq) }
        )
    }

    private func markThreadRead() async {
        if let latest = IMV2ReadSync.latestSeq(in: replies) {
            try? await store.markThreadRead(conversationID: conversationID, rootID: rootID, seq: latest)
        }
    }
}

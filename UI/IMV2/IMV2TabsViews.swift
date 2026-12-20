import SwiftUI
import GianCore

// MARK: - Appearance Preference

enum IMV2Appearance: String, CaseIterable, Identifiable, Sendable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

// MARK: - Store Projections Used by the Tabs

extension IMV2Store {
    /// Activity feed (mentions, thread replies, reactions to you), newest first.
    var activityItems: [IMV2ActivityItem] {
        IMV2ActivityBuilder.items(
            mainMessages: messagesByConversation,
            threadMessages: threadMessagesByRoot,
            currentMemberID: currentMemberID,
            readCursors: readCursorByConversation,
            threadReadCursors: threadReadCursorByRoot,
            threadRoots: threadRootsByID,
            followedRootIDs: Set(threadFollowsByRoot.keys)
        )
    }

    /// Every known thread root: from timelines (with replies), thread pages and fetches.
    var knownThreadRoots: [String: IMV2Message] {
        var roots = threadRootsByID
        for list in messagesByConversation.values {
            for message in list where !message.isThreadReply && message.replyCount > 0 && roots[message.id] == nil {
                roots[message.id] = message
            }
        }
        return roots
    }

    /// Threads you started, replied to, follow or were mentioned in, newest reply first.
    var threadsInboxItems: [IMV2ThreadsInboxItem] {
        IMV2ThreadsInboxBuilder.items(
            roots: knownThreadRoots,
            threadReplies: threadMessagesByRoot,
            follows: threadFollowsByRoot,
            currentMemberID: currentMemberID,
            threadUnreadCounts: threadUnreadCountByRoot
        )
    }

    /// The workspace name from the server, or a neutral placeholder.
    var displayWorkspaceName: String {
        guard let name = workspaceName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return IMV2Preferences.fallbackWorkspaceName
        }
        return name
    }

    /// Unread Activity rows (the Activity tab badge).
    var unreadActivityCount: Int {
        activityItems.filter(\.isUnread).count
    }

    /// Finds a message in a conversation's stream, thread roots, loaded threads or fetches.
    func findMessage(id: String, conversationID: String) -> IMV2Message? {
        message(id: id, conversationID: conversationID)
    }

    /// "#release", a DM peer's name, or "Conversation".
    func placeName(for conversationID: String) -> String {
        guard let conv = conversationsByID[conversationID] else { return "Conversation" }
        if conv.kind == .channel { return "#\(conv.name)" }
        let peer = conv.peerMemberID(excluding: currentMemberID ?? "").flatMap { membersByID[$0] }
        return peer?.displayName ?? "Direct message"
    }
}

// MARK: - DMs Tab

struct IMV2DMsView: View {
    let store: IMV2Store
    @Bindable var nav: IMV2NavigationModel
    let isSidebar: Bool
    let layoutMode: IMV2ShellMode

    @Environment(\.gianAccent) private var accent
    @Environment(\.imv2ReferenceDate) private var referenceDate

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            IMV2Color.background.ignoresSafeArea()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text("Direct Messages")
                        .font(.title.bold())
                        .foregroundStyle(IMV2Color.label)
                        .padding(.horizontal, IMV2Space.margin)
                        .padding(.top, IMV2Space.md)
                        .padding(.bottom, IMV2Space.gap)
                        .accessibilityAddTraits(.isHeader)

                    if store.dms.isEmpty {
                        ContentUnavailableView(
                            "No direct messages yet",
                            systemImage: "bubble.left.and.bubble.right",
                            description: Text("Tap + to message a teammate or bot.")
                        )
                        .padding(.top, IMV2Space.emptyRhythm)
                    } else {
                        ForEach(store.dms) { dm in
                            dmListRow(dm)
                        }
                    }

                    Spacer(minLength: 92)
                }
            }
            .refreshable {
                await store.refreshAll()
            }

            Button {
                nav.showingComposeSheet = true
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(IMV2Color.onAccent)
                    .frame(width: IMV2Space.fabSize, height: IMV2Space.fabSize)
                    .background(IMV2Color.accent(for: accent), in: Circle())
                    .shadow(color: Color.black.opacity(0.24), radius: 12, y: 6)
            }
            .buttonStyle(.plain)
            .padding(.trailing, IMV2Space.margin)
            .padding(.bottom, IMV2Space.margin)
            .accessibilityLabel("Start a new direct message")
            .accessibilityIdentifier("dms.compose")
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func dmListRow(_ dm: IMV2Conversation) -> some View {
        let meID = store.currentMemberID ?? ""
        let peer = dm.peerMemberID(excluding: meID).flatMap { store.membersByID[$0] }
        let title = peer?.displayName ?? "Direct Message"
        let unread = store.unreadCountByConversation[dm.id] ?? dm.unreadCount
        let lastMessage = store.messagesByConversation[dm.id]?.last
        let working = IMV2WorkingLogic.indicators(store.workingByConversation[dm.id] ?? [], rootID: nil, now: referenceDate ?? Date())
        let previewText: String = {
            guard let msg = lastMessage else { return "No messages yet" }
            if msg.isDeleted { return "This message was deleted." }
            let prefix = msg.sender.id == meID ? "You: " : ""
            let text = IMV2PlainText.preview(msg.body)
            if text.isEmpty, let first = msg.attachments.first { return prefix + first.name }
            return prefix + text
        }()
        let isSelected = isSidebar && nav.selectedConversationID == dm.id

        return Button {
            nav.selectConversation(dm.id, in: layoutMode)
        } label: {
            HStack(alignment: .center, spacing: IMV2Space.gap) {
                IMV2MemberAvatar(
                    member: peer,
                    fallbackName: title,
                    size: IMV2Space.avatarList,
                    showsPresence: true,
                    presenceCutoutColor: isSelected ? IMV2Color.selectionFill(for: accent) : IMV2Color.background
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(unread > 0 || isSelected ? .body.bold() : .body.weight(.medium))
                            .foregroundStyle(isSelected ? IMV2Color.onSelection : IMV2Color.label)
                            .lineLimit(1)
                        if peer?.isBot == true {
                            IMV2BotTag()
                        }
                        Spacer(minLength: 4)
                        if let date = lastMessage?.createdAt ?? dm.lastMessageAt {
                            Text(IMV2TimeFormat.short(date, now: referenceDate ?? Date()))
                                .font(.footnote)
                                .foregroundStyle(isSelected ? IMV2Color.onSelection.opacity(0.85) : IMV2Color.label3)
                        }
                    }

                    HStack(spacing: IMV2Space.md) {
                        if working.isEmpty {
                            Text(previewText)
                                .font(.subheadline)
                                .foregroundStyle(isSelected ? IMV2Color.onSelection.opacity(0.9) : IMV2Color.label2)
                                .lineLimit(1)
                        } else {
                            HStack(spacing: 4) {
                                IMV2WorkingDots()
                                Text("Working…")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(isSelected ? IMV2Color.onSelection : IMV2Color.accentText(for: accent))
                            }
                        }
                        Spacer(minLength: 4)
                        if unread > 0 && !isSelected {
                            IMV2UnreadBadge(count: unread)
                        }
                    }
                }
            }
            .padding(.horizontal, IMV2Space.gap)
            .padding(.vertical, 10)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
                        .fill(IMV2Color.selectionFill(for: accent))
                }
            }
            .padding(.horizontal, IMV2Space.sm)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("dms.row.\(peer?.handle ?? dm.id)")
    }
}

// MARK: - Activity Tab

struct IMV2ActivityView: View {
    let store: IMV2Store
    @Bindable var nav: IMV2NavigationModel
    let layoutMode: IMV2ShellMode

    @Environment(\.gianAccent) private var accent
    @Environment(\.imv2ReferenceDate) private var referenceDate
    @State private var filter: IMV2ActivityFilter = .all

    private var items: [IMV2ActivityItem] {
        store.activityItems.filter { filter.includes($0.kind) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("Activity")
                    .font(.title.bold())
                    .foregroundStyle(IMV2Color.label)
                    .padding(.horizontal, IMV2Space.margin)
                    .padding(.top, IMV2Space.md)
                    .accessibilityAddTraits(.isHeader)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: IMV2Space.md) {
                        ForEach(IMV2ActivityFilter.allCases) { option in
                            let selected = filter == option
                            Button {
                                filter = option
                            } label: {
                                Text(option.rawValue)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(selected ? IMV2Color.background : IMV2Color.label)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(selected ? IMV2Color.label : IMV2Color.surface, in: Capsule())
                                    .overlay(Capsule().stroke(IMV2Color.hairline2, lineWidth: selected ? 0 : 0.5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("activity.filter.\(option.rawValue)")
                        }
                    }
                    .padding(.horizontal, IMV2Space.margin)
                    .padding(.vertical, IMV2Space.gap)
                }

                if items.isEmpty {
                    ContentUnavailableView(
                        "You're all caught up",
                        systemImage: "bell.slash",
                        description: Text("Mentions, thread replies and reactions will appear here.")
                    )
                    .padding(.top, IMV2Space.emptyRhythm)
                } else {
                    ForEach(items) { item in
                        activityRow(item)
                    }
                }
            }
        }
        .background(IMV2Color.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Mark All Read", systemImage: "checkmark") {
                    Task { await markAllRead() }
                }
                .disabled(!store.activityItems.contains(where: \.isUnread))
                .accessibilityIdentifier("activity.markAllRead")
            }
        }
    }

    private func activityRow(_ item: IMV2ActivityItem) -> some View {
        let message = item.message
        let actor = store.membersByID[item.actorID]
        let place = store.placeName(for: message.conversationID)
        let context: String = switch item.kind {
        case .mention: message.isThreadReply ? "Mention in thread · \(place)" : "Mention in \(place)"
        case .threadReply: "Reply in thread · \(place)"
        case .reaction: "Reaction in \(place)"
        }
        let mentionTokens = IMV2MentionLogic.highlightTokens(
            for: message.mentions,
            membersByID: store.membersByID,
            currentMemberID: store.currentMemberID
        )

        return Button {
            nav.openMessage(conversationID: message.conversationID, messageID: message.id, rootID: message.rootID, in: layoutMode)
        } label: {
            HStack(alignment: .top, spacing: IMV2Space.gap) {
                IMV2MemberAvatar(member: actor, fallbackName: item.actorID, size: IMV2Space.avatarMessage)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(context)
                            .font(.footnote)
                            .foregroundStyle(IMV2Color.label3)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(IMV2TimeFormat.short(item.date, now: referenceDate ?? Date()))
                            .font(.footnote)
                            .foregroundStyle(IMV2Color.label3)
                        if item.isUnread {
                            Circle()
                                .fill(IMV2Color.accent(for: accent))
                                .frame(width: 8, height: 8)
                                .accessibilityLabel("Unread")
                        }
                    }

                    HStack(spacing: 6) {
                        Text(actor?.displayName ?? item.actorID)
                            .font(.body.bold())
                            .foregroundStyle(IMV2Color.label)
                        if actor?.isBot == true {
                            IMV2BotTag()
                        }
                    }

                    if item.kind == .reaction, let emoji = item.emoji {
                        Text("\(emoji)  reacted to “\(IMV2PlainText.preview(message.body, limit: 40))”")
                            .font(.subheadline)
                            .foregroundStyle(IMV2Color.label2)
                            .lineLimit(2)
                    } else {
                        IMV2MessageBody(text: IMV2PlainText.preview(message.body, limit: 160), mentionTokens: mentionTokens)
                            .foregroundStyle(IMV2Color.label2)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                }
            }
            .padding(.horizontal, IMV2Space.margin)
            .padding(.vertical, IMV2Space.gap)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(item.isUnread ? IMV2Color.accentSoft(for: accent) : IMV2Color.background)
            .overlay(alignment: .bottom) {
                Rectangle().fill(IMV2Color.hairline).frame(height: 0.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("activity.row.\(item.id)")
    }

    private func markAllRead() async {
        var conversationSeq: [String: Int64] = [:]
        var threadSeq: [String: (conversationID: String, seq: Int64)] = [:]
        for item in store.activityItems where item.isUnread {
            let message = item.message
            if let root = message.rootID {
                let current = threadSeq[root]?.seq ?? 0
                threadSeq[root] = (message.conversationID, max(current, message.seq))
            } else {
                conversationSeq[message.conversationID] = max(conversationSeq[message.conversationID] ?? 0, message.seq)
            }
        }
        for (convID, seq) in conversationSeq {
            try? await store.markRead(conversationID: convID, seq: seq)
        }
        for (root, entry) in threadSeq {
            try? await store.markThreadRead(conversationID: entry.conversationID, rootID: root, seq: entry.seq)
        }
    }
}

// MARK: - Later (Saved Messages)

struct IMV2LaterView: View {
    let store: IMV2Store
    @Bindable var nav: IMV2NavigationModel
    let layoutMode: IMV2ShellMode
    /// In the unfolded sidebar the list replaces Home, so it needs its own way back.
    var showsBackToHome: Bool = false

    enum Segment: String, CaseIterable, Identifiable {
        case inProgress = "In progress"
        case completed = "Completed"
        var id: String { rawValue }
    }

    @Environment(\.imv2ReferenceDate) private var referenceDate
    @State private var segment: Segment = .inProgress

    private var filteredItems: [IMV2SavedItem] {
        switch segment {
        case .inProgress: store.savedItems.filter { !$0.done }
        case .completed: store.savedItems.filter(\.done)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: IMV2Space.gap) {
                Text("Later")
                    .font(.title.bold())
                    .foregroundStyle(IMV2Color.label)
                    .padding(.horizontal, IMV2Space.margin)
                    .padding(.top, IMV2Space.md)
                    .accessibilityAddTraits(.isHeader)

                Picker("Saved filter", selection: $segment) {
                    ForEach(Segment.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, IMV2Space.margin)

                if filteredItems.isEmpty {
                    ContentUnavailableView(
                        segment == .inProgress ? "No saved items" : "No completed items",
                        systemImage: "bookmark",
                        description: Text("Long-press a message and choose Save for Later.")
                    )
                    .padding(.top, IMV2Space.emptyRhythm)
                } else {
                    ForEach(filteredItems) { item in
                        savedCard(item)
                    }
                }
            }
            .padding(.bottom, IMV2Space.sectionGap)
        }
        .background(IMV2Color.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsBackToHome {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Home", systemImage: "chevron.left") {
                        nav.showingLater = false
                    }
                }
            }
        }
        // Saved messages older than the loaded timelines come from `GET /v2/message`.
        .task(id: store.savedItems.map(\.id)) {
            for item in store.savedItems where store.findMessage(id: item.messageID, conversationID: item.conversationID) == nil {
                guard !Task.isCancelled else { return }
                await store.hydrateMessage(conversationID: item.conversationID, messageID: item.messageID)
            }
        }
        .accessibilityIdentifier("later.list")
    }

    private func setDone(_ item: IMV2SavedItem, _ done: Bool) {
        Task { try? await store.setLaterDone(itemID: item.id, done: done) }
    }

    private func savedCard(_ item: IMV2SavedItem) -> some View {
        let message = store.findMessage(id: item.messageID, conversationID: item.conversationID)
        let sender = message.flatMap { store.membersByID[$0.sender.id] }
        let conv = store.conversationsByID[item.conversationID]

        let open = {
            nav.openMessage(conversationID: item.conversationID, messageID: item.messageID, rootID: message?.rootID, in: layoutMode)
        }
        return Group {
            VStack(alignment: .leading, spacing: IMV2Space.md) {
                HStack {
                    Label(store.placeName(for: item.conversationID), systemImage: conv?.kind == .channel ? "number" : "bubble.left.and.bubble.right")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(IMV2Color.label3)
                    Spacer()
                    Text("Saved \(IMV2TimeFormat.short(item.createdAt, now: referenceDate ?? Date()))")
                        .font(.footnote)
                        .foregroundStyle(IMV2Color.reminder)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(IMV2Color.reminderSoft, in: Capsule())
                }

                HStack(spacing: IMV2Space.md) {
                    IMV2MemberAvatar(member: sender, fallbackName: sender?.displayName ?? "?", size: IMV2Space.avatarRow)
                    Text(sender?.displayName ?? "Teammate")
                        .font(.subheadline.bold())
                        .foregroundStyle(IMV2Color.label)
                    if sender?.isBot == true {
                        IMV2BotTag()
                    }
                    Spacer()
                }

                if let message {
                    Text(message.isDeleted ? "This message was deleted." : IMV2PlainText.preview(message.body, limit: 200))
                        .font(.subheadline)
                        .foregroundStyle(IMV2Color.label2)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                } else {
                    Text("Loading the saved message…")
                        .font(.subheadline)
                        .foregroundStyle(IMV2Color.label3)
                }

                HStack {
                    Spacer()
                    Button {
                        setDone(item, !item.done)
                    } label: {
                        Label(item.done ? "Reopen" : "Mark Done",
                              systemImage: item.done ? "arrow.uturn.backward.circle" : "checkmark.circle")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(IMV2Color.surface2, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(IMV2Color.label2)
                    .accessibilityIdentifier(item.done ? "later.reopen.\(item.messageID)" : "later.done.\(item.messageID)")
                }
            }
            .padding(IMV2Space.margin)
            .background(IMV2Color.surface, in: RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
                    .stroke(IMV2Color.hairline2, lineWidth: 0.5)
            )
            .padding(.horizontal, IMV2Space.margin)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .accessibilityAction(named: "Open", open)
        }
        .contextMenu {
            if item.done {
                Button("Reopen", systemImage: "arrow.uturn.backward.circle") { setDone(item, false) }
            } else {
                Button("Mark Done", systemImage: "checkmark.circle") { setDone(item, true) }
            }
            Button("Remove from Later", systemImage: "bookmark.slash") {
                Task { try? await store.setLater(conversationID: item.conversationID, messageID: item.messageID, saved: false) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("later.card.\(item.messageID)")
    }
}

// MARK: - Search (Jump to) Tab

struct IMV2SearchView: View {
    let store: IMV2Store
    @Binding var query: String
    var recentIDs: [String] = []
    var onSelectConversation: (String) -> Void
    var onSelectMessage: (IMV2Message) -> Void

    @Environment(\.gianAccent) private var accent
    @Environment(\.imv2ReferenceDate) private var referenceDate
    @State private var remoteResults: [IMV2Message] = []

    private var trimmed: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchingConversations: [IMV2Conversation] {
        let all = store.channels.filter { !$0.isArchived } + store.dms
        guard !trimmed.isEmpty else {
            let recent = recentIDs.compactMap { store.conversationsByID[$0] }
            return recent.isEmpty ? Array(all.prefix(6)) : Array(recent.prefix(6))
        }
        let q = trimmed.lowercased()
        let meID = store.currentMemberID ?? ""
        return all.filter { conv in
            if conv.kind == .channel {
                return conv.name.lowercased().contains(q)
            }
            let peer = conv.peerMemberID(excluding: meID).flatMap { store.membersByID[$0] }
            return (peer?.displayName.lowercased().contains(q) ?? false) || (peer?.handle.lowercased().contains(q) ?? false)
        }
    }

    private var displayedMessages: [IMV2Message] {
        guard !trimmed.isEmpty else { return [] }
        if !remoteResults.isEmpty {
            return remoteResults.filter { !$0.isDeleted }
        }
        let q = trimmed.lowercased()
        var seen = Set<String>()
        let cached = store.messagesByConversation.values.flatMap { $0 } + store.threadMessagesByRoot.values.flatMap { $0 }
        return cached
            .filter { !$0.isDeleted && $0.body.lowercased().contains(q) && seen.insert($0.id).inserted }
            .sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        List {
            if !matchingConversations.isEmpty {
                Section(trimmed.isEmpty ? "Recent" : "Conversations") {
                    ForEach(matchingConversations) { conv in
                        conversationHitRow(conv)
                    }
                }
            }

            if !displayedMessages.isEmpty {
                Section("Messages") {
                    ForEach(displayedMessages) { message in
                        messageHitRow(message)
                    }
                }
            }

            if !trimmed.isEmpty && matchingConversations.isEmpty && displayedMessages.isEmpty {
                ContentUnavailableView.search(text: trimmed)
                    .listRowBackground(IMV2Color.background)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(IMV2Color.background)
        .navigationTitle("Jump to")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Jump to or search…")
        .task(id: trimmed) {
            guard trimmed.count >= 2 else {
                remoteResults = []
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            if let hits = try? await store.searchMessages(query: trimmed, limit: 30) {
                remoteResults = hits.sorted { $0.createdAt > $1.createdAt }
            }
        }
    }

    private func conversationHitRow(_ conv: IMV2Conversation) -> some View {
        let meID = store.currentMemberID ?? ""
        let peer = conv.peerMemberID(excluding: meID).flatMap { store.membersByID[$0] }
        let unread = store.unreadCountByConversation[conv.id] ?? 0
        return Button {
            onSelectConversation(conv.id)
        } label: {
            HStack(spacing: IMV2Space.gap) {
                if conv.kind == .channel {
                    Image(systemName: "number")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(IMV2Color.label2)
                        .frame(width: IMV2Space.avatarRow)
                    Text(highlighted(conv.name))
                        .font(unread > 0 ? .body.bold() : .body)
                        .foregroundStyle(IMV2Color.label)
                    Spacer()
                    Text(conv.memberIDs.count == 1 ? "1 member" : "\(conv.memberIDs.count) members")
                        .font(.footnote)
                        .foregroundStyle(IMV2Color.label3)
                } else {
                    IMV2MemberAvatar(member: peer, fallbackName: "DM", size: IMV2Space.avatarRow, showsPresence: true)
                    Text(highlighted(peer?.displayName ?? "Direct Message"))
                        .font(unread > 0 ? .body.bold() : .body)
                        .foregroundStyle(IMV2Color.label)
                    if peer?.isBot == true {
                        IMV2BotTag()
                    }
                    Spacer()
                }
                if unread > 0 {
                    IMV2UnreadBadge(count: unread)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(IMV2Color.background)
        .accessibilityIdentifier("search.conversation.\(conv.id)")
    }

    private func messageHitRow(_ message: IMV2Message) -> some View {
        let sender = store.membersByID[message.sender.id]
        let place = store.placeName(for: message.conversationID)
        let context = message.isThreadReply ? "\(place) · thread" : place
        return Button {
            onSelectMessage(message)
        } label: {
            HStack(alignment: .top, spacing: IMV2Space.gap) {
                IMV2MemberAvatar(member: sender, fallbackName: message.sender.id, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(sender?.displayName ?? message.sender.id)
                            .font(.subheadline.bold())
                            .foregroundStyle(IMV2Color.label)
                            .lineLimit(1)
                        Text("\(context) · \(IMV2TimeFormat.short(message.createdAt, now: referenceDate ?? Date()))")
                            .font(.footnote)
                            .foregroundStyle(IMV2Color.label3)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    Text(highlighted(IMV2PlainText.preview(message.body, limit: 180)))
                        .font(.subheadline)
                        .foregroundStyle(IMV2Color.label2)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(IMV2Color.background)
        .accessibilityIdentifier("search.message.\(message.id)")
    }

    /// The query, bold in the label colour, wherever it appears.
    private func highlighted(_ text: String) -> AttributedString {
        var attributed = AttributedString(text)
        guard !trimmed.isEmpty else { return attributed }
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: trimmed, options: .caseInsensitive, range: searchStart..<text.endIndex) {
            let lower = text.distance(from: text.startIndex, to: range.lowerBound)
            let length = text.distance(from: range.lowerBound, to: range.upperBound)
            let start = attributed.characters.index(attributed.startIndex, offsetBy: lower)
            let end = attributed.characters.index(start, offsetBy: length)
            attributed[start..<end].inlinePresentationIntent = .stronglyEmphasized
            attributed[start..<end].foregroundColor = IMV2Color.label
            searchStart = range.upperBound
        }
        return attributed
    }
}

// MARK: - You Tab (Profile, Appearance, Sign Out)

/// Your profile, the theme and accent, and sign out. Nothing about servers,
/// devices or bots (those live in the Web Admin Console).
struct IMV2YouView: View {
    let store: IMV2Store

    @AppStorage(IMV2Preferences.appearanceStorageKey) private var storedAppearance: String = IMV2Appearance.system.rawValue
    @AppStorage(IMV2Preferences.accentStorageKey) private var storedAccent: String = IMV2Preferences.defaultAccent.rawValue
    @State private var confirmSignOut = false
    @State private var signingOut = false

    private var appearance: Binding<IMV2Appearance> {
        Binding(
            get: { IMV2Appearance(rawValue: storedAppearance) ?? .system },
            set: { storedAppearance = $0.rawValue }
        )
    }

    private var accent: GianAccent {
        GianAccent(rawValue: storedAccent) ?? IMV2Preferences.defaultAccent
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: IMV2Space.gap) {
                    IMV2MemberAvatar(
                        member: store.currentMember,
                        fallbackName: "You",
                        isSelf: true,
                        size: 56,
                        showsPresence: true,
                        presenceCutoutColor: IMV2Color.surface
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.currentMember?.displayName ?? "You")
                            .font(.title3.bold())
                            .foregroundStyle(IMV2Color.label)
                        if let handle = store.currentMember?.handle, !handle.isEmpty {
                            Text("@\(handle)")
                                .font(.subheadline)
                                .foregroundStyle(IMV2Color.label3)
                        }
                        HStack(spacing: 6) {
                            Circle()
                                .fill(IMV2Color.presence)
                                .frame(width: 8, height: 8)
                            Text("Active · \(store.displayWorkspaceName)")
                                .font(.subheadline)
                                .foregroundStyle(IMV2Color.label2)
                        }
                    }
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("you.header")
            }
            .listRowBackground(IMV2Color.surface)

            Section("Appearance") {
                Picker("Theme", selection: appearance) {
                    ForEach(IMV2Appearance.allCases) { mode in
                        Text(mode.rawValue)
                            .tag(mode)
                            .accessibilityIdentifier("you.theme.\(mode.rawValue)")
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()

                VStack(alignment: .leading, spacing: IMV2Space.md) {
                    Text("Accent")
                        .font(.subheadline)
                        .foregroundStyle(IMV2Color.label2)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(GianAccent.allCases) { preset in
                                Button {
                                    storedAccent = preset.rawValue
                                } label: {
                                    Circle()
                                        .fill(IMV2Color.accent(for: preset))
                                        .frame(width: 30, height: 30)
                                        .overlay {
                                            if accent == preset {
                                                Image(systemName: "checkmark")
                                                    .font(.caption.bold())
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(preset.name)
                                .accessibilityAddTraits(accent == preset ? .isSelected : [])
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .padding(.vertical, 4)
            }
            .listRowBackground(IMV2Color.surface)

            Section {
                Button(role: .destructive) {
                    confirmSignOut = true
                } label: {
                    HStack {
                        Text("Sign Out")
                        Spacer()
                        if signingOut { ProgressView() }
                    }
                }
                .disabled(signingOut)
                .accessibilityIdentifier("you.signOut")
            } footer: {
                Text("Signing out removes this device's key and clears cached messages and drafts.")
            }
            .listRowBackground(IMV2Color.surface)
        }
        .scrollContentBackground(.hidden)
        .background(IMV2Color.background)
        .navigationTitle("You")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Sign out of \(store.displayWorkspaceName)?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) {
                signingOut = true
                Task {
                    await store.signOut()
                    signingOut = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Cached messages and drafts on this device will be cleared.")
        }
    }
}

// MARK: - Compose Sheet (New DM or New Channel — Pure IM)

struct IMV2ComposeSheet: View {
    let store: IMV2Store
    var onOpened: (String) -> Void

    enum Mode: String, CaseIterable, Identifiable {
        case dm = "Direct Message"
        case channel = "New Channel"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.gianAccent) private var accent
    @State private var mode: Mode = .dm
    @State private var searchText = ""
    @State private var channelName = ""
    @State private var channelTopic = ""
    @State private var busy = false
    @State private var errorMessage: String?

    private var availableMembers: [IMV2Member] {
        let meID = store.currentMemberID
        let list = store.members.filter { $0.id != meID && $0.isActive }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return list }
        return list.filter {
            $0.displayName.lowercased().contains(q) || $0.handle.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Compose mode", selection: $mode) {
                    ForEach(Mode.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(IMV2Space.margin)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(IMV2Color.badge)
                        .padding(.horizontal, IMV2Space.margin)
                        .padding(.bottom, IMV2Space.md)
                }

                switch mode {
                case .dm:
                    dmPicker
                case .channel:
                    channelCreator
                }
            }
            .background(IMV2Color.background)
            .navigationTitle("New Message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private var dmPicker: some View {
        List(availableMembers) { member in
            Button {
                startDM(with: member)
            } label: {
                HStack(spacing: IMV2Space.gap) {
                    IMV2MemberAvatar(member: member, size: 32, showsPresence: true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(member.displayName)
                                .font(.body.weight(.medium))
                                .foregroundStyle(IMV2Color.label)
                            if member.isBot {
                                IMV2BotTag()
                            }
                        }
                        Text("@\(member.handle)")
                            .font(.footnote)
                            .foregroundStyle(IMV2Color.label3)
                    }
                    Spacer()
                }
            }
            .disabled(busy)
            .listRowBackground(IMV2Color.background)
        }
        .listStyle(.plain)
        .searchable(text: $searchText, prompt: "Filter teammates and bots")
    }

    private var channelCreator: some View {
        Form {
            Section("Channel details") {
                TextField("Channel name (e.g. mobile-v2)", text: $channelName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Topic (optional)", text: $channelTopic)
            }

            Section {
                Button {
                    createChannel()
                } label: {
                    HStack {
                        Spacer()
                        if busy { ProgressView() }
                        Text("Create Channel")
                            .font(.body.weight(.semibold))
                        Spacer()
                    }
                }
                .disabled(busy || channelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .foregroundStyle(IMV2Color.accent(for: accent))
            }
        }
        .scrollContentBackground(.hidden)
    }

    private func startDM(with member: IMV2Member) {
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                let conv = try await store.openDM(targetMemberID: member.id)
                onOpened(conv.id)
            } catch let error as IMV2APIError {
                errorMessage = error.userFacingMessage
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func createChannel() {
        let slug = channelName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
        guard !slug.isEmpty else { return }
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                let conv = try await store.createChannel(
                    name: slug,
                    topic: channelTopic.trimmingCharacters(in: .whitespacesAndNewlines),
                    discoverable: true
                )
                onOpened(conv.id)
            } catch let error as IMV2APIError {
                errorMessage = error.userFacingMessage
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Recent History Sheet & Pure IM Member Profile

struct IMV2RecentHistorySheet: View {
    let store: IMV2Store
    let recentIDs: [String]
    var onSelect: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private var conversations: [IMV2Conversation] {
        let resolved = recentIDs.compactMap { store.conversationsByID[$0] }
        return resolved.isEmpty ? Array((store.channels + store.dms).prefix(6)) : resolved
    }

    var body: some View {
        NavigationStack {
            List(conversations) { conv in
                let meID = store.currentMemberID ?? ""
                let peer = conv.peerMemberID(excluding: meID).flatMap { store.membersByID[$0] }
                Button {
                    onSelect(conv.id)
                } label: {
                    HStack(spacing: IMV2Space.gap) {
                        if conv.kind == .channel {
                            Image(systemName: "number")
                                .foregroundStyle(IMV2Color.label2)
                                .frame(width: IMV2Space.avatarRow)
                            Text(conv.name)
                                .foregroundStyle(IMV2Color.label)
                        } else {
                            IMV2MemberAvatar(member: peer, fallbackName: "DM", size: IMV2Space.avatarRow, showsPresence: true)
                            Text(peer?.displayName ?? "Direct Message")
                                .foregroundStyle(IMV2Color.label)
                            if peer?.isBot == true { IMV2BotTag() }
                        }
                    }
                }
            }
            .navigationTitle("Recent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

struct IMV2MemberProfileView: View {
    let store: IMV2Store
    let member: IMV2Member
    var onStartDM: (String) -> Void

    @Environment(\.gianAccent) private var accent
    @State private var busy = false

    var body: some View {
        VStack(spacing: IMV2Space.margin) {
            IMV2MemberAvatar(member: member, size: 72, showsPresence: true)
                .padding(.top, IMV2Space.sectionGap)

            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Text(member.displayName)
                        .font(.title2.bold())
                        .foregroundStyle(IMV2Color.label)
                    if member.isBot {
                        IMV2BotTag()
                    }
                }
                Text("@\(member.handle)")
                    .font(.subheadline)
                    .foregroundStyle(IMV2Color.label3)
                HStack(spacing: 6) {
                    Circle()
                        .fill(member.online ? IMV2Color.presence : IMV2Color.label3)
                        .frame(width: 8, height: 8)
                    Text(member.online ? "Active" : "Away")
                        .font(.footnote)
                        .foregroundStyle(IMV2Color.label2)
                }
                .padding(.top, 2)
            }

            if member.id != store.currentMemberID {
                Button {
                    busy = true
                    Task {
                        defer { busy = false }
                        if let conv = try? await store.openDM(targetMemberID: member.id) {
                            onStartDM(conv.id)
                        }
                    }
                } label: {
                    Label("Message", systemImage: "bubble.left")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(IMV2Color.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(
                            IMV2Color.accent(for: accent),
                            in: RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .padding(.horizontal, IMV2Space.margin)
                .padding(.top, IMV2Space.md)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(IMV2Color.background)
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Compact Time Formatter

enum IMV2TimeFormat {
    /// "9:30 AM" today, "Yesterday", or the weekday.
    static func short(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        if now.timeIntervalSince(date) < 6 * 86_400 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func messageTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// "Today at 9:30 AM", "Yesterday at 9:30 AM", or "Dec 16 at 9:30 AM".
    static func dayAndTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = messageTime(date)
        if calendar.isDate(date, inSameDayAs: now) { return "Today at \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday at \(time)"
        }
        return "\(date.formatted(.dateTime.month(.abbreviated).day())) at \(time)"
    }
}

import SwiftUI
import GianCore

/// Threads (Gian Desktop parity): every thread you started, replied to,
/// follow or were mentioned in, newest reply first. Each card shows where it
/// is, the root, the latest replies and the unread count; tapping opens it.
struct IMV2ThreadsView: View {
    let store: IMV2Store
    @Bindable var nav: IMV2NavigationModel
    let layoutMode: IMV2ShellMode
    /// In the unfolded sidebar the list replaces Home, so it needs its own way back.
    var showsBackToHome: Bool = false

    @Environment(\.gianAccent) private var accent
    @Environment(\.imv2ReferenceDate) private var referenceDate

    /// Threads whose replies are fetched when the list opens.
    static let prefetchLimit = 12

    private var items: [IMV2ThreadsInboxItem] { store.threadsInboxItems }
    private var now: Date { referenceDate ?? Date() }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: IMV2Space.gap) {
                Text("Threads")
                    .font(.title.bold())
                    .foregroundStyle(IMV2Color.label)
                    .padding(.horizontal, IMV2Space.margin)
                    .padding(.top, IMV2Space.md)
                    .accessibilityAddTraits(.isHeader)

                if items.isEmpty {
                    ContentUnavailableView(
                        "No threads yet",
                        systemImage: "text.bubble",
                        description: Text("Threads you start, reply to, follow or are mentioned in show up here.")
                    )
                    .padding(.top, IMV2Space.emptyRhythm)
                } else {
                    ForEach(items) { item in
                        threadCard(item)
                    }
                }
            }
            .padding(.bottom, IMV2Space.sectionGap)
        }
        .background(IMV2Color.background)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await prefetch(force: true) }
        .toolbar {
            if showsBackToHome {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Home", systemImage: "chevron.left") {
                        nav.showingThreads = false
                    }
                }
            }
        }
        .task { await prefetch(force: false) }
        .accessibilityIdentifier("threads.list")
    }

    /// Loads the replies of followed and listed threads that aren't loaded yet,
    /// so "replied to" and the latest replies are right.
    private func prefetch(force: Bool) async {
        var targets: [(conversationID: String, rootID: String)] = []
        for follow in store.threadFollowsByRoot.values.sorted(by: { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }) {
            targets.append((follow.conversationID, follow.rootID))
        }
        for item in items {
            targets.append((item.conversationID, item.rootID))
        }
        var seen = Set<String>()
        let pending = targets.filter { target in
            guard !target.conversationID.isEmpty, seen.insert(target.rootID).inserted else { return false }
            return force || !store.loadedThreadRoots.contains(target.rootID)
        }
        for target in pending.prefix(Self.prefetchLimit) {
            guard !Task.isCancelled else { return }
            await store.loadThread(conversationID: target.conversationID, rootID: target.rootID)
        }
    }

    private func threadCard(_ item: IMV2ThreadsInboxItem) -> some View {
        let conv = store.conversationsByID[item.conversationID]
        return Button {
            nav.openThread(conversationID: item.conversationID, rootID: item.rootID)
        } label: {
            VStack(alignment: .leading, spacing: IMV2Space.md) {
                HStack(spacing: 6) {
                    Label(store.placeName(for: item.conversationID), systemImage: conv?.kind == .channel ? "number" : "bubble.left.and.bubble.right")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(IMV2Color.label3)
                        .lineLimit(1)
                    if item.involvement.contains(.followed) && !item.involvement.contains(.started) && !item.involvement.contains(.replied) {
                        Image(systemName: "bell.fill")
                            .font(.caption2)
                            .foregroundStyle(IMV2Color.label3)
                            .accessibilityLabel("Following")
                    }
                    Spacer(minLength: 4)
                    Text(IMV2RelativeTime.short(item.lastActivity, now: now))
                        .font(.footnote)
                        .foregroundStyle(IMV2Color.label3)
                    if item.unreadCount > 0 {
                        Text("\(item.unreadCount) new")
                            .font(.caption2.bold())
                            .foregroundStyle(IMV2Color.onBadge)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(IMV2Color.badge, in: Capsule())
                    }
                }

                if let root = item.root {
                    line(for: root, bold: true)
                } else {
                    Text("Thread")
                        .font(.subheadline.bold())
                        .foregroundStyle(IMV2Color.label)
                }

                if !item.recentReplies.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(item.recentReplies) { reply in
                            line(for: reply, bold: false)
                        }
                    }
                    .padding(.leading, IMV2Space.md)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(IMV2Color.hairline2).frame(width: 2)
                    }
                }

                Text(item.replyCount == 1 ? "1 reply" : "\(item.replyCount) replies")
                    .font(.footnote.bold())
                    .foregroundStyle(IMV2Color.accentText(for: accent))
            }
            .padding(IMV2Space.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                item.unreadCount > 0 ? IMV2Color.accentSoft(for: accent) : IMV2Color.surface,
                in: RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
                    .stroke(IMV2Color.hairline2, lineWidth: 0.5)
            )
            .padding(.horizontal, IMV2Space.margin)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("threads.row.\(item.rootID)")
    }

    private func line(for message: IMV2Message, bold: Bool) -> some View {
        let sender = store.membersByID[message.sender.id]
        let text = message.isDeleted ? "This message was deleted." : IMV2PlainText.preview(message.body, limit: 140)
        return HStack(alignment: .top, spacing: IMV2Space.md) {
            IMV2MemberAvatar(
                member: sender,
                fallbackName: sender?.displayName ?? message.sender.id,
                isSelf: message.sender.id == store.currentMemberID,
                size: IMV2Space.avatarMini
            )
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(sender?.displayName ?? message.sender.id)
                        .font(.footnote.bold())
                        .foregroundStyle(IMV2Color.label)
                        .lineLimit(1)
                    if sender?.isBot == true { IMV2BotTag() }
                }
                Text(text.isEmpty ? (message.attachments.first?.name ?? "") : text)
                    .font(bold ? .subheadline.weight(.medium) : .subheadline)
                    .foregroundStyle(bold ? IMV2Color.label : IMV2Color.label2)
                    .lineLimit(bold ? 2 : 1)
                    .multilineTextAlignment(.leading)
            }
        }
    }
}

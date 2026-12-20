import SwiftUI
import GianCore

/// Pure IM Slack-style Home view:
/// - RichLogic workspace header on a soft ember/cocoa wash
/// - Horizontal quick cards (Threads, Saved, Drafts)
/// - Collapsible Channels & Direct Messages sections
/// - Floating + compose FAB
/// - Zero admin UI, zero Hosts strip, zero colored Host badges.
struct IMV2HomeView: View {
    let store: IMV2Store
    @Bindable var nav: IMV2NavigationModel
    let isSidebar: Bool
    let isNarrowHeader: Bool
    let layoutMode: IMV2ShellMode

    @Environment(\.gianAccent) private var accent
    @State private var channelsExpanded = true
    @State private var dmsExpanded = true

    private var activeThreadCount: Int {
        let unreadThreads = store.threadUnreadCountByRoot.values.filter { $0 > 0 }.count
        if unreadThreads > 0 { return unreadThreads }
        return store.threadMessagesByRoot.count
    }

    private var activeThreadSubtitle: String {
        let unreadThreads = store.threadUnreadCountByRoot.values.filter { $0 > 0 }.count
        if unreadThreads > 0 { return "\(unreadThreads) new" }
        let total = store.threadMessagesByRoot.count
        return total == 1 ? "1 active" : "\(total) active"
    }

    private var savedCount: Int {
        store.savedItems.filter { !$0.done }.count
    }

    private var draftCount: Int {
        store.drafts.values.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            IMV2Color.background.ignoresSafeArea()

            VStack(spacing: 0) {
                LinearGradient(
                    colors: [
                        IMV2Color.workspaceWash.opacity(0.60),
                        IMV2Color.workspaceWash.opacity(0.18),
                        IMV2Color.background.opacity(0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 150)
                Spacer(minLength: 0)
            }
            .ignoresSafeArea(edges: [.top, .horizontal])
            .allowsHitTesting(false)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    workspaceHeader
                    quickCardsRow
                        .padding(.top, IMV2Space.gap)
                        .padding(.bottom, IMV2Space.margin)

                    sectionDivider

                    channelsSection

                    sectionDivider
                        .padding(.top, IMV2Space.md)

                    directMessagesSection

                    // Room for floating compose FAB & bottom bar.
                    Spacer(minLength: 92)
                }
            }
            .refreshable {
                await store.refreshAll()
            }

            composeFAB
                .padding(.trailing, IMV2Space.margin)
                .padding(.bottom, IMV2Space.margin)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Recent", systemImage: "clock.arrow.circlepath") {
                    nav.showingHistorySheet = true
                }
                .accessibilityLabel("Recent conversations")

                Button {
                    nav.showingPersonalSheet = true
                } label: {
                    IMV2ToolbarAvatar(member: store.currentMember)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Your profile and appearance")
            }
            .verticalPreferredOnDuo()
        }
    }

    // MARK: - Workspace Header (RichLogic + Ember Top Wash)

    private var workspaceHeader: some View {
        HStack(spacing: IMV2Space.gap) {
            IMV2WorkspaceMark(name: IMV2Preferences.workspaceName, size: 36)
            if !isNarrowHeader {
                Text(IMV2Preferences.workspaceName)
                    .font(.title.bold())
                    .foregroundStyle(IMV2Color.label)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, IMV2Space.margin)
        .padding(.top, IMV2Space.md)
        .padding(.bottom, IMV2Space.gap)
    }

    // MARK: - Horizontal Quick Cards (Threads / Saved / Drafts)

    private var quickCardsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: IMV2Space.md) {
                quickCard(
                    title: "Threads",
                    subtitle: activeThreadSubtitle,
                    systemImage: "text.bubble",
                    highlighted: store.threadUnreadCountByRoot.values.reduce(0, +) > 0
                ) {
                    openFirstActiveThread()
                }
                .accessibilityIdentifier("home.quickCard.threads")

                quickCard(
                    title: "Saved",
                    subtitle: savedCount == 1 ? "1 item" : "\(savedCount) items",
                    systemImage: "bookmark",
                    highlighted: false
                ) {
                    nav.tab = .later
                }
                .accessibilityIdentifier("home.quickCard.saved")

                if draftCount > 0 {
                    quickCard(
                        title: "Drafts",
                        subtitle: draftCount == 1 ? "1 item" : "\(draftCount) items",
                        systemImage: "paperplane",
                        highlighted: false
                    ) {
                        openFirstDraft()
                    }
                    .accessibilityIdentifier("home.quickCard.drafts")
                }
            }
            .padding(.horizontal, IMV2Space.margin)
        }
    }

    private func quickCard(
        title: String,
        subtitle: String,
        systemImage: String,
        highlighted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: IMV2Space.md) {
                Image(systemName: systemImage)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(highlighted ? IMV2Color.accentText(for: accent) : IMV2Color.label2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(IMV2Color.label)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(highlighted ? IMV2Color.accentText(for: accent) : IMV2Color.label3)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                IMV2Color.surface,
                in: RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
                    .stroke(IMV2Color.hairline2, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Collapsible Channels Section

    private var channelsSection: some View {
        VStack(alignment: .leading, spacing: IMV2Space.xs) {
            collapsibleHeader(
                title: "Channels",
                systemImage: "number",
                isExpanded: $channelsExpanded
            )
            .accessibilityIdentifier("home.section.channels")

            if channelsExpanded {
                ForEach(store.channels) { channel in
                    channelRow(channel)
                }

                Button {
                    nav.showingComposeSheet = true
                } label: {
                    HStack(spacing: IMV2Space.gap) {
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(IMV2Color.label3)
                            .frame(width: IMV2Space.avatarRow)
                        Text("Add channel")
                            .font(.body)
                            .foregroundStyle(IMV2Color.label2)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, IMV2Space.margin)
                    .frame(minHeight: IMV2Space.rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, IMV2Space.md)
    }

    private func channelRow(_ channel: IMV2Conversation) -> some View {
        let unread = store.unreadCountByConversation[channel.id] ?? channel.unreadCount
        let isSelected = isSidebar && nav.selectedConversationID == channel.id

        return Button {
            nav.selectConversation(channel.id, in: layoutMode)
        } label: {
            HStack(spacing: IMV2Space.gap) {
                Image(systemName: "number")
                    .font(.subheadline.weight(unread > 0 || isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? IMV2Color.onSelection : (unread > 0 ? IMV2Color.label : IMV2Color.label2))
                    .frame(width: IMV2Space.avatarRow)

                Text(channel.name)
                    .font(unread > 0 || isSelected ? .body.bold() : .body)
                    .foregroundStyle(isSelected ? IMV2Color.onSelection : (unread > 0 ? IMV2Color.label : IMV2Color.label2))
                    .lineLimit(1)

                Spacer(minLength: IMV2Space.md)

                if unread > 0 && !isSelected {
                    IMV2UnreadBadge(count: unread)
                }
            }
            .padding(.horizontal, IMV2Space.gap)
            .frame(minHeight: IMV2Space.rowHeight)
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
        .accessibilityIdentifier("home.channel.\(channel.name)")
    }

    // MARK: - Collapsible Direct Messages Section

    private var directMessagesSection: some View {
        VStack(alignment: .leading, spacing: IMV2Space.xs) {
            collapsibleHeader(
                title: "Direct Messages",
                systemImage: "bubble.left.and.bubble.right",
                isExpanded: $dmsExpanded
            )
            .accessibilityIdentifier("home.section.dms")

            if dmsExpanded {
                // Self space row (optional, matches Slack Home's "You" row at top of DMs).
                if let me = store.currentMember {
                    selfDMRow(me)
                }

                ForEach(store.dms) { dm in
                    dmRow(dm)
                }

                Button {
                    nav.showingComposeSheet = true
                } label: {
                    HStack(spacing: IMV2Space.gap) {
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(IMV2Color.label3)
                            .frame(width: IMV2Space.avatarRow)
                        Text("Start a new message")
                            .font(.body)
                            .foregroundStyle(IMV2Color.label2)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, IMV2Space.margin)
                    .frame(minHeight: IMV2Space.rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, IMV2Space.md)
    }

    private func selfDMRow(_ me: IMV2Member) -> some View {
        Button {
            nav.showingPersonalSheet = true
        } label: {
            HStack(spacing: IMV2Space.gap) {
                IMV2MemberAvatar(
                    member: me,
                    isSelf: true,
                    size: IMV2Space.avatarRow,
                    showsPresence: true,
                    presenceCutoutColor: IMV2Color.background
                )
                Text("\(me.displayName) (you)")
                    .font(.body)
                    .foregroundStyle(IMV2Color.label2)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, IMV2Space.margin)
            .frame(minHeight: IMV2Space.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func dmRow(_ dm: IMV2Conversation) -> some View {
        let meID = store.currentMemberID ?? ""
        let peerID = dm.peerMemberID(excluding: meID)
        let peer = peerID.flatMap { store.membersByID[$0] }
        let title = peer?.displayName ?? (dm.name.isEmpty ? "Direct Message" : dm.name)
        let unread = store.unreadCountByConversation[dm.id] ?? dm.unreadCount
        let isSelected = isSidebar && nav.selectedConversationID == dm.id

        return Button {
            nav.selectConversation(dm.id, in: layoutMode)
        } label: {
            HStack(spacing: IMV2Space.gap) {
                IMV2MemberAvatar(
                    member: peer,
                    fallbackName: title,
                    size: IMV2Space.avatarRow,
                    showsPresence: true,
                    presenceCutoutColor: isSelected ? IMV2Color.selectionFill(for: accent) : IMV2Color.background
                )

                Text(title)
                    .font(unread > 0 || isSelected ? .body.bold() : .body)
                    .foregroundStyle(isSelected ? IMV2Color.onSelection : (unread > 0 ? IMV2Color.label : IMV2Color.label2))
                    .lineLimit(1)

                if peer?.isBot == true {
                    IMV2BotTag()
                        .opacity(isSelected ? 0.9 : 1)
                }

                Spacer(minLength: IMV2Space.md)

                if unread > 0 && !isSelected {
                    IMV2UnreadBadge(count: unread)
                }
            }
            .padding(.horizontal, IMV2Space.gap)
            .frame(minHeight: IMV2Space.rowHeight)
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
        .accessibilityIdentifier("home.dm.\(peer?.handle ?? dm.id)")
    }

    // MARK: - Shared Chrome

    private func collapsibleHeader(
        title: String,
        systemImage: String,
        isExpanded: Binding<Bool>
    ) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) {
                isExpanded.wrappedValue.toggle()
            }
        } label: {
            HStack(spacing: IMV2Space.md) {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(IMV2Color.label2)
                    .frame(width: IMV2Space.avatarRow)
                Text(title)
                    .font(.headline.bold())
                    .foregroundStyle(IMV2Color.label)
                Spacer(minLength: 0)
                Image(systemName: isExpanded.wrappedValue ? "chevron.up" : "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(IMV2Color.label3)
            }
            .padding(.horizontal, IMV2Space.margin)
            .frame(minHeight: IMV2Space.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
    }

    private var sectionDivider: some View {
        Rectangle()
            .fill(IMV2Color.hairline)
            .frame(height: 0.5)
            .padding(.horizontal, IMV2Space.margin)
    }

    private var composeFAB: some View {
        Button {
            nav.showingComposeSheet = true
        } label: {
            Image(systemName: "plus")
                .font(.title2.weight(.semibold))
                .foregroundStyle(IMV2Color.onAccent)
                .frame(width: IMV2Space.fabSize, height: IMV2Space.fabSize)
                .background(IMV2Color.accent(for: accent), in: Circle())
                .shadow(color: Color.black.opacity(0.24), radius: 12, y: 6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("New message or channel")
        .accessibilityIdentifier("home.composeFAB")
    }

    // MARK: - Quick Card Actions

    private func openFirstActiveThread() {
        if let rootID = store.threadUnreadCountByRoot.first(where: { $0.value > 0 })?.key
            ?? store.threadMessagesByRoot.keys.sorted().first,
           let firstReply = store.threadMessagesByRoot[rootID]?.first {
            nav.openThread(conversationID: firstReply.conversationID, rootID: rootID)
        } else if let channel = store.channels.first {
            nav.selectConversation(channel.id, in: layoutMode)
        }
    }

    private func openFirstDraft() {
        guard let key = store.drafts.first(where: { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?.key else {
            return
        }
        if let rootID = key.rootID, !rootID.isEmpty {
            nav.openThread(conversationID: key.conversationID, rootID: rootID)
        } else {
            nav.selectConversation(key.conversationID, in: layoutMode)
        }
    }
}

import SwiftUI
import GianCore

/// Directory row: the title on the first line; the Agent's icon on the
/// second, with the repository (Tasks, search) or the last activity (Repos,
/// whose group already names the repository); Gian's status icon at the end.
struct ConversationRow: View {
    let item: ConversationRowItem
    var isSelected: Bool = false
    /// False inside repository groups, where the header already names it and
    /// the row shows its time instead.
    var showsRepo: Bool = true
    /// False while the connection is down: the status can be stale, so it
    /// shows faded and still (a "Working" spinner kept spinning offline).
    var isLive: Bool = true
    var onSelect: () -> Void

    @Environment(\.gianAccent) private var accent

    /// Repository and last activity in Tasks and search (so the latest work
    /// stands out); the time alone in Repos, whose group names the repository.
    private var detail: String? {
        let time = item.lastActivity.map { RowTimestamp.text(for: $0) }
        guard showsRepo else { return time }
        let repo = item.repoName.flatMap { $0.isEmpty ? nil : $0 }
        return [repo, time].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: GianTheme.Metrics.paddingSmall) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(GianTheme.Typography.title)
                        .foregroundStyle(GianTheme.Colors.label)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        AgentAvatar(logo: item.agent, name: item.agentName, size: 16)
                        if let detail {
                            Text(detail)
                                .font(GianTheme.Typography.caption)
                                .foregroundStyle(GianTheme.Colors.secondaryLabel)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
                if let status = SessionStatusIcon(badge: item.badge, unread: item.unread) {
                    status
                        .opacity(isLive ? 1 : 0.35)
                        .saturation(isLive ? 1 : 0)
                        .transaction { if !isLive { $0.animation = nil } }
                }
            }
            .padding(.horizontal, GianTheme.Metrics.paddingMedium)
            .padding(.vertical, 10)
            .frame(minHeight: GianTheme.Metrics.minHitTarget)
            .background(
                // The accent's soft tint, as the user's bubbles.
                isSelected ? accent.soft : Color.clear,
                in: RoundedRectangle(cornerRadius: GianTheme.Metrics.cornerRadiusMedium, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, GianTheme.Metrics.paddingSmall)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension ConversationRow: Equatable {
    /// Selecting dispatches for this row; the item and display decide what renders.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.isSelected == rhs.isSelected && lhs.showsRepo == rhs.showsRepo && lhs.isLive == rhs.isLive
    }
}

/// Messages-style row time: clock time today, weekday this week, else date.
enum RowTimestamp {
    static func text(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7, days >= 0 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(date: .numeric, time: .omitted)
    }
}

/// Collapsible group header, e.g. "Auth Reliability Sprint  2".
struct DirectoryGroupHeader: View {
    let title: String
    let count: Int
    @Binding var isExpanded: Bool
    /// What the count counts, for VoiceOver.
    var noun = "conversations"

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(GianTheme.Colors.label)
                    .lineLimit(1)
                Text(count, format: .number)
                    .font(.subheadline)
                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
                    .rotationEffect(.degrees(isExpanded ? 0 : -90))
            }
            .padding(.horizontal, GianTheme.Metrics.paddingLarge)
            .padding(.top, GianTheme.Metrics.paddingSmall)
            .frame(minHeight: GianTheme.Metrics.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count) \(noun)")
        .accessibilityHint(isExpanded ? "Collapse group" : "Expand group")
    }
}

#Preview("Conversation rows") {
    VStack(spacing: 0) {
        DirectoryGroupHeader(title: "Auth Reliability Sprint", count: 2, isExpanded: .constant(true))
        ConversationRow(
            item: ConversationRowItem(
                id: SessionID(rawValue: "c1")!, title: "Fix login redirect",
                agent: .claude, agentName: "Claude", repoName: "gian-dev",
                badge: .working, lastActivity: .now
            ),
            onSelect: {}
        )
        ConversationRow(
            item: ConversationRowItem(
                id: SessionID(rawValue: "c2")!, title: "iOS client design board",
                agent: .kimi, agentName: "Kimi", repoName: "design",
                badge: .waiting, lastActivity: .now
            ),
            isSelected: true,
            onSelect: {}
        )
        ConversationRow(
            item: ConversationRowItem(
                id: SessionID(rawValue: "c3")!, title: "Release check script",
                agent: .codex, agentName: "Codex", repoName: "infra",
                badge: .failed, lastActivity: .now
            ),
            onSelect: {}
        )
        ConversationRow(
            item: ConversationRowItem(
                id: SessionID(rawValue: "c4")!, title: "Chart build times",
                agent: .claude, agentName: "Claude", repoName: "infra",
                badge: .idle, lastActivity: .now, unread: true
            ),
            showsRepo: false,
            onSelect: {}
        )
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

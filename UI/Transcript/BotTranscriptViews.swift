import SwiftUI
import GianCore

/// A one-line event in a bot's conversation: who or what it came from, what
/// happened. One about a Worker opens that conversation.
struct BotNoteView: View {
    let row: BotNoteRow
    var onOpenConversation: (SessionID) -> Void = { _ in }

    var body: some View {
        let content = HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(row.label)
                .font(GianTheme.Typography.badge)
                .foregroundStyle(GianTheme.Colors.secondaryLabel)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(GianTheme.Colors.secondaryLabel.opacity(0.14), in: Capsule())
            Text(row.text)
                .font(GianTheme.Typography.caption)
                .foregroundStyle(GianTheme.Colors.secondaryLabel)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            if row.sessionID != nil {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        if let session = row.sessionID {
            Button { onOpenConversation(session) } label: { content }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Opens the Worker's conversation")
                .accessibilityIdentifier("bot-note")
        } else {
            content
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("bot-note")
        }
    }
}

/// "Task started": the bot (or the owner) started a task.
struct BotTaskCardView: View {
    let row: BotTaskRow

    var body: some View {
        HStack(spacing: GianTheme.Metrics.paddingSmall) {
            Image(systemName: "checklist")
                .foregroundStyle(GianTheme.Colors.secondaryLabel)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.time.map { "Task started · \($0.formatted(date: .omitted, time: .shortened))" } ?? "Task started")
                    .font(GianTheme.Typography.caption)
                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
                Text(row.title)
                    .font(GianTheme.Typography.title)
                    .foregroundStyle(GianTheme.Colors.label)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, GianTheme.Metrics.paddingMedium)
        .padding(.vertical, GianTheme.Metrics.paddingSmall)
        .background(GianTheme.Colors.card, in: RoundedRectangle(cornerRadius: GianTheme.Metrics.cornerRadiusMedium, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: GianTheme.Metrics.cornerRadiusMedium, style: .continuous)
                .strokeBorder(GianTheme.Colors.separator, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("bot-task-started")
    }
}

/// An owner message the bot doesn't have yet: the bubble, dimmed, with where
/// it is (Sending, Sent, Not delivered with Send again, Cancelled).
struct BotPendingView: View {
    let row: BotPendingRow
    var actionsEnabled = true
    var onResend: () -> Void = {}

    @Environment(\.gianAccent) private var accent

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(row.text)
                .font(GianTheme.Typography.body)
                .foregroundStyle(accent.text)
                .opacity(row.phase == .sent ? 0.8 : 0.6)
                .textSelection(.enabled)
                .padding(.horizontal, GianTheme.Metrics.paddingMedium)
                .padding(.vertical, GianTheme.Metrics.paddingSmall)
                .background(accent.soft, in: RoundedRectangle(cornerRadius: GianTheme.Metrics.bubbleRadius, style: .continuous))
                .accessibilityIdentifier("bot-pending-message")
            status
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var status: some View {
        switch row.phase {
        case .sending:
            HStack(spacing: 6) {
                Text("Sending")
                TranslationDots()
            }
            .font(GianTheme.Typography.caption)
            .foregroundStyle(GianTheme.Colors.secondaryLabel)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Sending")
        case .sent:
            Label("Sent", systemImage: "checkmark")
                .font(GianTheme.Typography.caption)
                .foregroundStyle(GianTheme.Colors.secondaryLabel)
                .accessibilityIdentifier("bot-message-sent")
        case .failed(let error):
            VStack(alignment: .trailing, spacing: 2) {
                Label(error.map { "Not delivered · \($0)" } ?? "Not delivered", systemImage: "exclamationmark.circle")
                    .font(GianTheme.Typography.caption)
                    .foregroundStyle(GianTheme.Colors.failure)
                    .multilineTextAlignment(.trailing)
                Button("Send again", action: onResend)
                    .font(GianTheme.Typography.caption)
                    .foregroundStyle(accent.text)
                    .buttonStyle(.plain)
                    .gianHitTarget()
                    .disabled(!actionsEnabled)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("bot-message-failed")
        case .cancelled:
            Text("Cancelled")
                .font(GianTheme.Typography.caption)
                .foregroundStyle(GianTheme.Colors.secondaryLabel)
        }
    }
}

/// Under the owner's last message in a bot chat.
struct BotDeliveryStatusView: View {
    let status: BotDeliveryStatus

    var body: some View {
        switch status {
        case .working:
            HStack(spacing: 6) {
                Text("Working on it")
                TranslationDots()
            }
            .font(GianTheme.Typography.caption)
            .foregroundStyle(GianTheme.Colors.secondaryLabel)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Working on it")
            .accessibilityIdentifier("bot-message-status")
        case .seen(let date):
            Label("Seen \(date.formatted(date: .omitted, time: .shortened))", systemImage: "checkmark.circle")
                .font(GianTheme.Typography.caption)
                .foregroundStyle(GianTheme.Colors.secondaryLabel)
                .accessibilityIdentifier("bot-message-status")
        }
    }
}

/// A Worker's task message: from the bot that started it.
struct BotTaskMessageView: View {
    let row: UserRow
    let sender: BotSender

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                BotAvatar(appearance: sender.appearance, size: 20)
                Text("From \(sender.name)")
                    .font(GianTheme.Typography.caption.weight(.semibold))
                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
            }
            Text(row.text)
                .font(GianTheme.Typography.body)
                .foregroundStyle(GianTheme.Colors.label)
                .textSelection(.enabled)
                .padding(.horizontal, GianTheme.Metrics.paddingMedium)
                .padding(.vertical, GianTheme.Metrics.paddingSmall)
                .background(GianTheme.Colors.card, in: RoundedRectangle(cornerRadius: GianTheme.Metrics.bubbleRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: GianTheme.Metrics.bubbleRadius, style: .continuous)
                        .strokeBorder(GianTheme.Colors.separator, lineWidth: 1)
                )
            if let time = row.time { MessageTime(date: time) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("bot-task-message")
    }
}

import SwiftUI
import GianCore

/// The chat title, which opens the conversation's details: where it runs,
/// who answers, how full the Agent's context is, and Rename, Files and Changes.
struct ConversationTitleButton: View {
    let title: String
    let details: ConversationDetails
    var onRename: () -> Void
    var onFiles: () -> Void
    var onChanges: () -> Void = {}

    @State private var showsDetails = false

    var body: some View {
        Button { showsDetails = true } label: {
            HStack(spacing: 4) {
                HostScopedTitle(title: title, host: nil)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
                    .fixedSize()
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint("Shows the conversation's details, Rename, Files and Changes")
        .popover(isPresented: $showsDetails) {
            ConversationDetailsPanel(details: details,
                                     onRename: { showsDetails = false; onRename() },
                                     onFiles: { showsDetails = false; onFiles() },
                                     onChanges: { showsDetails = false; onChanges() })
                .presentationCompactAdaptation(.popover)
        }
    }
}

struct ConversationDetailsPanel: View {
    let details: ConversationDetails
    var onRename: () -> Void
    var onFiles: () -> Void
    var onChanges: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if let task = details.taskTitle { row("Task", task, systemImage: "checklist") }
                if let repository = details.repositoryName { row("Repository", repository, systemImage: "folder") }
                row("Agent", [details.agentName, details.model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                    systemImage: "cpu")
                if let summary = details.contextSummary, let fraction = details.contextFraction {
                    VStack(alignment: .leading, spacing: 4) {
                        row("Context", summary, systemImage: "gauge.with.dots.needle.33percent")
                        ProgressView(value: fraction)
                            .tint(fraction > 0.85 ? GianTheme.Colors.warning : GianTheme.Colors.tint)
                            .padding(.leading, 28)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(16)
            Divider()
            action("Rename…", systemImage: "pencil", action: onRename)
            action("Files", systemImage: "folder.badge.gearshape", action: onFiles)
            action("Changes", systemImage: "plusminus", action: onChanges)
        }
        .frame(minWidth: 260, maxWidth: 340, alignment: .leading)
        .accessibilityIdentifier("conversation-details")
    }

    private func row(_ label: String, _ value: String, systemImage: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(GianTheme.Colors.secondaryLabel)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
                Text(value)
                    .font(GianTheme.Typography.caption)
                    .foregroundStyle(GianTheme.Colors.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func action(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(GianTheme.Typography.body)
                .foregroundStyle(GianTheme.Colors.label)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

import SwiftUI
import GianCore

/// A bot's avatar, as on the desktop: its icon in a rounded tile tinted with
/// its colour (softer in light, deeper in dark).
struct BotAvatar: View {
    let appearance: BotAppearance
    var size: CGFloat = GianTheme.Metrics.avatarMedium

    var body: some View {
        let color = appearance.color
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(Color.oklch(light: color.lightness, dark: color.lightness, chroma: color.chroma, hue: color.hue,
                              lightOpacity: 0.16, darkOpacity: 0.32))
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(Color.oklch(light: color.lightness, dark: color.lightness, chroma: color.chroma, hue: color.hue,
                                              lightOpacity: 0.26, darkOpacity: 0.36), lineWidth: 1)
            )
            .overlay(
                Image(systemName: appearance.symbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(Color.oklch(light: color.lightness, dark: min(color.lightness + 0.2, 0.9),
                                                 chroma: color.chroma, hue: color.hue))
            )
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// A row in Bots: the avatar, the bot's name, its Agent and status word, and
/// the list's status glyph (or the unread mark).
struct BotRow: View {
    let item: BotRowItem
    var isSelected: Bool = false
    /// False while the connection is down: the status can be stale.
    var isLive: Bool = true
    var onSelect: () -> Void

    @Environment(\.gianAccent) private var accent

    private var subtitle: Text {
        let agent = Text(item.agentName ?? "No Agent")
        guard let status = item.status else { return agent }
        let color: Color = switch status {
        case .needsYou: accent.text
        case .failed: GianTheme.Colors.failure
        default: GianTheme.Colors.secondaryLabel
        }
        return agent + Text(" · ") + Text(status.text).foregroundStyle(color)
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: GianTheme.Metrics.paddingMedium) {
                BotAvatar(appearance: item.appearance, size: GianTheme.Metrics.avatarMedium)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(GianTheme.Typography.title)
                        .foregroundStyle(GianTheme.Colors.label)
                        .lineLimit(1)
                    subtitle
                        .font(GianTheme.Typography.caption)
                        .foregroundStyle(GianTheme.Colors.secondaryLabel)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let status = SessionStatusIcon(badge: item.status?.badge ?? .idle, unread: item.unread) {
                    status
                        .opacity(isLive ? 1 : 0.35)
                        .saturation(isLive ? 1 : 0)
                        .transaction { if !isLive { $0.animation = nil } }
                }
            }
            .padding(.horizontal, GianTheme.Metrics.paddingMedium)
            .padding(.vertical, 8)
            .frame(minHeight: GianTheme.Metrics.minHitTarget)
            .background(
                isSelected ? accent.soft : Color.clear,
                in: RoundedRectangle(cornerRadius: GianTheme.Metrics.cornerRadiusMedium, style: .continuous)
            )
            .contentShape(Rectangle())
            .opacity(item.isReady ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .disabled(!item.isReady)
        .padding(.horizontal, GianTheme.Metrics.paddingSmall)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("bot-row")
    }
}

extension BotRow: Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.isSelected == rhs.isSelected && lhs.isLive == rhs.isLive
    }
}

/// The bot chat's title: the bot's avatar and name over its Activity pill.
/// Opens the Activity.
struct BotTitleButton: View {
    let bot: BotChatPresentation
    var onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                BotAvatar(appearance: bot.appearance, size: 28)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 3) {
                        Text(bot.name)
                            .font(GianTheme.Typography.navTitle)
                            .foregroundStyle(GianTheme.Colors.label)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(GianTheme.Colors.secondaryLabel)
                    }
                    if let line = bot.pill ?? bot.agentName {
                        Text(line)
                            .font(GianTheme.Typography.navSubtitle)
                            .foregroundStyle(GianTheme.Colors.secondaryLabel)
                            .lineLimit(1)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([bot.name, bot.pill].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Shows the bot's Activity")
        .accessibilityIdentifier("bot-title")
    }
}

/// The bot's Activity by task (desktop's title-bar pill, opened): what needs
/// the owner, what it is working on, its Workers (each opens as an ordinary
/// conversation) and what it watches.
struct BotActivitySheet: View {
    let bot: BotChatPresentation
    var onOpenConversation: (SessionID) -> Void
    var onClose: () -> Void
    /// Opens at full height (screenshots); otherwise at half.
    var startsLarge = false

    @State private var detent: PresentationDetent = .medium

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: GianTheme.Metrics.paddingMedium) {
                        BotAvatar(appearance: bot.appearance, size: GianTheme.Metrics.avatarLarge)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(bot.name).font(GianTheme.Typography.title)
                            if let agent = bot.agentName {
                                Text("Runs on \(agent)")
                                    .font(GianTheme.Typography.caption)
                                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
                            }
                            if let pill = bot.pill {
                                Text(pill)
                                    .font(GianTheme.Typography.caption)
                                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if bot.isLoading {
                    Section {
                        HStack(spacing: GianTheme.Metrics.paddingSmall) {
                            ProgressView().controlSize(.small)
                            Text("Loading the Activity…").foregroundStyle(GianTheme.Colors.secondaryLabel)
                        }
                        .font(GianTheme.Typography.caption)
                    }
                } else if let failure = bot.failure {
                    Section {
                        Label(failure, systemImage: "exclamationmark.circle")
                            .font(GianTheme.Typography.caption)
                            .foregroundStyle(GianTheme.Colors.failure)
                    }
                }
                let needsYou = bot.tasks.filter { $0.state == .needsYou }
                if !bot.asks.isEmpty || !needsYou.isEmpty {
                    Section("Needs you") {
                        ForEach(bot.asks) { ask in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ask.question).font(GianTheme.Typography.body)
                                Text("Answer it in the chat")
                                    .font(GianTheme.Typography.caption)
                                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
                            }
                        }
                        ForEach(needsYou) { task in taskRow(task) }
                    }
                }
                let working = bot.tasks.filter { $0.state != .needsYou }
                Section("Working on") {
                    if working.isEmpty {
                        Text("Nothing right now")
                            .font(GianTheme.Typography.caption)
                            .foregroundStyle(GianTheme.Colors.secondaryLabel)
                    }
                    ForEach(working) { task in taskRow(task) }
                }
                if !bot.workers.isEmpty {
                    Section("Workers") {
                        ForEach(bot.workers) { worker in
                            Button { onOpenConversation(worker.sessionID) } label: {
                                HStack(spacing: GianTheme.Metrics.paddingSmall) {
                                    Image(systemName: worker.status == .active ? "circle.dotted.circle" : workerSymbol(worker.status))
                                        .foregroundStyle(workerTint(worker))
                                        .frame(width: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(worker.title)
                                            .font(GianTheme.Typography.body)
                                            .foregroundStyle(GianTheme.Colors.label)
                                            .lineLimit(2)
                                        Text(worker.statusText)
                                            .font(GianTheme.Typography.caption)
                                            .foregroundStyle(GianTheme.Colors.secondaryLabel)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(GianTheme.Colors.secondaryLabel)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Opens the Worker's conversation")
                            .accessibilityIdentifier("bot-worker")
                        }
                    }
                }
                if bot.watching > 0 {
                    Section {
                        Label(bot.watching == 1 ? "Watching 1 automation or connector" : "Watching \(bot.watching) automations and connectors",
                              systemImage: "eye")
                            .font(GianTheme.Typography.caption)
                            .foregroundStyle(GianTheme.Colors.secondaryLabel)
                    }
                }
            }
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onClose)
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .onAppear { if startsLarge { detent = .large } }
        .accessibilityIdentifier("bot-activity")
    }

    private func taskRow(_ task: BotTask) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(task.title)
                    .font(GianTheme.Typography.body)
                    .lineLimit(2)
                Spacer(minLength: GianTheme.Metrics.paddingSmall)
                Text(task.stateText)
                    .font(GianTheme.Typography.badge)
                    .foregroundStyle(task.state == .needsYou ? GianTheme.Colors.warning : GianTheme.Colors.secondaryLabel)
            }
            if let step = task.stepText {
                Text(step)
                    .font(GianTheme.Typography.caption)
                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
                    .lineLimit(2)
            }
            if let workers = task.workersText {
                Label(workers, systemImage: "person.2")
                    .font(GianTheme.Typography.caption)
                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func workerSymbol(_ status: BotWorkerStatus) -> String {
        switch status {
        case .active: "circle.dotted.circle"
        case .completed: "checkmark.circle"
        case .failed: "exclamationmark.circle"
        case .stopped: "stop.circle"
        case .unknown: "questionmark.circle"
        }
    }

    private func workerTint(_ worker: BotWorker) -> Color {
        if worker.awaitingReply { return GianTheme.Colors.warning }
        switch worker.status {
        case .active: return GianTheme.Colors.tint
        case .completed: return GianTheme.Colors.success
        case .failed: return GianTheme.Colors.failure
        case .stopped, .unknown: return GianTheme.Colors.secondaryLabel
        }
    }
}

/// The bot's open questions above the composer (Needs you).
struct BotAsksPanel: View {
    let bot: BotChatPresentation
    var enabled = true
    var onAnswer: (BotAskID, String) -> Void
    var onOpenConversation: (SessionID) -> Void

    var body: some View {
        VStack(spacing: GianTheme.Metrics.paddingSmall) {
            // The oldest first; a long list scrolls instead of pushing the
            // composer off the folded screen.
            ForEach(bot.asks.prefix(3)) { ask in
                BotAskCard(ask: ask, appearance: bot.appearance, enabled: enabled,
                           onAnswer: { onAnswer(ask.id, $0) }, onOpenWorker: onOpenConversation)
            }
            if bot.asks.count > 3 {
                Text("+\(bot.asks.count - 3) more")
                    .font(GianTheme.Typography.caption)
                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
            }
        }
    }
}

/// One question: its suggested answers as buttons, or the owner's own words.
struct BotAskCard: View {
    let ask: BotAskItem
    let appearance: BotAppearance
    var enabled = true
    var onAnswer: (String) -> Void
    var onOpenWorker: (SessionID) -> Void

    @State private var text = ""
    @Environment(\.gianAccent) private var accent

    private var sending: Bool { ask.phase == .sending }

    var body: some View {
        VStack(alignment: .leading, spacing: GianTheme.Metrics.paddingSmall) {
            HStack(spacing: 6) {
                BotAvatar(appearance: appearance, size: 18)
                Text(header)
                    .font(GianTheme.Typography.badge)
                    .foregroundStyle(GianTheme.Colors.warning)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let worker = ask.workerSessionID {
                    Button("Open Worker") { onOpenWorker(worker) }
                        .font(GianTheme.Typography.caption)
                        .foregroundStyle(accent.text)
                        .buttonStyle(.plain)
                        .frame(minHeight: 32)
                }
            }
            Text(ask.question)
                .font(GianTheme.Typography.body)
                .foregroundStyle(GianTheme.Colors.label)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if !ask.options.isEmpty {
                // Wraps on the folded screen.
                FlowRow(spacing: 6) {
                    ForEach(ask.options, id: \.self) { option in
                        Button(option) { onAnswer(option) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(accent.color)
                            .accessibilityIdentifier("bot-ask-option")
                    }
                }
            }
            HStack(spacing: 6) {
                TextField("Your answer", text: $text, axis: .vertical)
                    .lineLimit(1...4)
                    .font(GianTheme.Typography.body)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(GianTheme.Colors.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityIdentifier("bot-ask-answer")
                if sending {
                    ProgressView().controlSize(.small).frame(width: 36, height: 36)
                } else {
                    Button {
                        onAnswer(text)
                        text = ""
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .foregroundStyle(accent.color)
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Answer")
                }
            }
            if case .failed(let message) = ask.phase {
                Text(message)
                    .font(GianTheme.Typography.caption)
                    .foregroundStyle(GianTheme.Colors.failure)
            }
        }
        .disabled(!enabled || sending)
        .padding(GianTheme.Metrics.paddingMedium)
        .background(GianTheme.Colors.card, in: RoundedRectangle(cornerRadius: GianTheme.Metrics.cornerRadiusMedium, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: GianTheme.Metrics.cornerRadiusMedium, style: .continuous)
                .strokeBorder(GianTheme.Colors.warning.opacity(0.45), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bot-ask")
    }

    private var header: String {
        if let worker = ask.workerTitle { return "Needs you · Worker “\(worker)”" }
        if let task = ask.taskTitle { return "Needs you · \(task)" }
        return "Needs you"
    }
}

/// Lays its children out in rows, wrapping to the next when one is full.
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { y += line + spacing; x = 0; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { y += line + spacing; x = bounds.minX; line = 0 }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

#Preview("Bot rows") {
    VStack(spacing: 0) {
        BotRow(item: BotRowItem(id: BotID(rawValue: "b1")!, name: "Release bot",
                                appearance: BotAppearance(icon: "rocket", color: "indigo"), agentName: "Claude",
                                status: .needsYou, unread: true, sessionID: SessionID(rawValue: "s1")), onSelect: {})
        BotRow(item: BotRowItem(id: BotID(rawValue: "b2")!, name: "Inbox triage",
                                appearance: BotAppearance(icon: "inbox", color: "teal"), agentName: "Codex",
                                status: .running, unread: false, sessionID: SessionID(rawValue: "s2")), onSelect: {})
        BotRow(item: BotRowItem(id: BotID(rawValue: "b3")!, name: "New helper",
                                appearance: BotAppearance(icon: "unknown-icon", color: "unknown"), agentName: nil,
                                status: .notReady, unread: false, sessionID: nil), onSelect: {})
    }
}

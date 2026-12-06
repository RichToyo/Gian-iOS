import SwiftUI
import GianCore

/// Ordered transcript rendering over projected rows. Persisted history
/// renders immediately; live updates arrive as ordered rows from the store.
/// Scroll position is the caller's concern so navigation never loses it.
struct TranscriptView: View {
    let rows: [TranscriptRow]
    var translationEnabled: Bool = false
    var translationAvailable: Bool = false
    var translationRecoveryEnabled: Bool = false

    var onRespondToInteraction: (InteractionID, ActionID, [String: InteractionValue]) -> Void = { _, _, _ in }
    var onRequestTranslation: (String, String) -> Void = { _, _ in }
    var onCancelTranslation: (String) -> Void = { _ in }
    var onRetryTranslation: (String, String) -> Void = { _, _ in }
    var onRecoverTranslation: (String) -> Void = { _ in }
    var onPageTranslation: (TranslationRecordID) -> Void = { _ in }
    var attachmentPresentation: (AttachmentID) -> AttachmentFilePresentation = { _ in .unknown }
    var attachmentIsImage: (AttachmentID) -> Bool = { _ in false }
    var attachmentData: (AttachmentID) -> Data? = { _ in nil }
    var autoLoadImages: Bool = false
    var onDownloadAttachment: (AttachmentID) -> Void = { _ in }
    var onPreviewAttachment: (AttachmentID) -> Void = { _ in }
    /// The user's message on its way, after the last row.
    var pendingSend: PendingSendRow? = nil
    var pendingActionsEnabled = true
    var onSendOriginal: () -> Void = {}
    var onRetryTranslationSend: () -> Void = {}
    var onTakeTextBack: () -> Void = {}
    /// Rows this update adds fade in on their own (see `arrival`).
    var rowsArrive = false
    /// The Agent is working on a turn: until something shows it (a working
    /// card, a card waiting on the user), a "Working…" line does.
    var isTurnActive = false
    /// A bot chat says "Working on it…" under the owner's message instead.
    var isBotChat = false
    /// Opens a conversation a bot's line is about (a Worker).
    var onOpenConversation: (SessionID) -> Void = { _ in }
    /// "Send again" for a message the bot didn't get.
    var onResendBotMessage: (String) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
        LazyVStack(spacing: GianTheme.Metrics.paddingMedium) {
            ForEach(rows) { row in
                Group {
                switch row {
                case .timeMarker(_, let label):
                    Text(label)
                        .font(GianTheme.Typography.caption)
                        .foregroundStyle(GianTheme.Colors.secondaryLabel)
                        .padding(.horizontal, GianTheme.Metrics.paddingMedium)
                        .padding(.vertical, 4)
                        .background(
                            GianTheme.Colors.secondaryLabel.opacity(0.12),
                            in: Capsule()
                        )
                        .frame(maxWidth: .infinity)
                case .user(let userRow):
                    if let sender = userRow.fromBot {
                        BotTaskMessageView(row: userRow, sender: sender)
                    } else {
                        UserMessageView(
                            row: userRow,
                            attachmentPresentation: attachmentPresentation,
                            attachmentIsImage: attachmentIsImage,
                            attachmentData: attachmentData,
                            autoLoadImages: autoLoadImages,
                            onDownloadAttachment: onDownloadAttachment,
                            onPreviewAttachment: onPreviewAttachment
                        )
                    }
                case .assistant(let assistantRow):
                    AssistantMessageView(
                        row: assistantRow,
                        translationEnabled: translationEnabled,
                        translationAvailable: translationAvailable,
                        recoveryEnabled: translationRecoveryEnabled,
                        onRequestTranslation: {
                            onRequestTranslation(assistantRow.translationSourceID ?? assistantRow.id.rawValue, assistantRow.markdown)
                        },
                        onRetryTranslation: {
                            onRetryTranslation(assistantRow.translationSourceID ?? assistantRow.id.rawValue, assistantRow.markdown)
                        },
                        onCancelTranslation: {
                            onCancelTranslation(assistantRow.translationSourceID ?? assistantRow.id.rawValue)
                        },
                        onRecoverTranslation: {
                            onRecoverTranslation(assistantRow.translationSourceID ?? assistantRow.id.rawValue)
                        },
                        onPageTranslation: {
                            if case .needsPaging(let record) = assistantRow.reading {
                                onPageTranslation(record.id)
                            }
                        }
                    )
                    // Unchanged messages skip re-rendering (and re-reading their
                    // markdown) while another row streams.
                    .equatable()
                case .work(let card):
                    WorkCardView(card: card)
                        .equatable()
                case .interaction(let record):
                    InteractionCard(record: record) { actionID, values in
                        onRespondToInteraction(record.id, actionID, values)
                    }
                case .turnOutcome(_, let outcome):
                    switch outcome {
                    case .failed:
                        TurnOutcomeRow(outcome: .failed)
                    case .stopped:
                        TurnOutcomeRow(outcome: .stopped)
                    case .worked:
                        EmptyView()
                    }
                case .severeError:
                    TurnOutcomeRow(outcome: .severeError)
                case .notice(_, let severity, let code):
                    noticeRow(severity: severity, code: code)
                case .botNote(let note):
                    BotNoteView(row: note, onOpenConversation: onOpenConversation)
                case .botTask(let task):
                    BotTaskCardView(row: task)
                case .botPending(let pending):
                    BotPendingView(row: pending, actionsEnabled: pendingActionsEnabled,
                                   onResend: { onResendBotMessage(pending.id) })
                }
                }
                .transition(arrival)
            }
        }
        // New rows settle in with the pacing step that shows them (an explicit
        // animation); nothing here animates the stack as a whole, so a sync
        // that brings many rows, or text growing, never moves the rest.
        .scrollTargetLayout()
        VStack(spacing: 0) {
            if showsWorking {
                WorkingRow()
                    .padding(.top, GianTheme.Metrics.paddingMedium)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: showsWorking)
        // Its own container, animated on its own: the pending message fades in
        // and out without moving the rows above, and takes no room otherwise.
        VStack(spacing: 0) {
            if let pendingSend {
                PendingSendView(
                    row: pendingSend,
                    actionsEnabled: pendingActionsEnabled,
                    onSendOriginal: onSendOriginal,
                    onRetryTranslation: onRetryTranslationSend,
                    onTakeTextBack: onTakeTextBack
                )
                .padding(.top, GianTheme.Metrics.paddingMedium)
                .transition(arrival)
            }
        }
        .id("pending-send")
        .animation(.easeOut(duration: 0.2), value: pendingSend == nil)
        }
        .padding(.horizontal, GianTheme.Metrics.paddingMedium)
        .padding(.vertical, GianTheme.Metrics.paddingSmall)
    }

    /// Something is shown working only when the turn has nothing else saying
    /// so yet: right after Send, or while a reply's text streams.
    private var showsWorking: Bool {
        guard isTurnActive, !isBotChat, pendingSend == nil else { return false }
        let start = rows.lastIndex { if case .user = $0 { return true }; return false }.map { $0 + 1 } ?? 0
        for row in rows[start...] {
            switch row {
            case .work(let card) where card.phase == .working: return false
            case .interaction(let record) where [.pending, .responding, .uncertain, .failed].contains(record.phase): return false
            default: continue
            }
        }
        return true
    }

    /// Rises a little as it fades in (only fades with Reduce Motion); fades
    /// out. A row revealed on its own (`rowsArrive`) carries its own
    /// animation: the update that adds it isn't animated, so the rows around
    /// it and the scroll position settle in the same frame. Rows that come
    /// together (a burst, a page) appear at once.
    private var arrival: AnyTransition {
        switch (rowsArrive, reduceMotion) {
        case (true, false): Self.riseOnItsOwn
        case (true, true): Self.fadeOnItsOwn
        case (false, false): Self.rise
        case (false, true): .opacity
        }
    }

    private static let rise = AnyTransition.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity)
    private static let riseOnItsOwn = AnyTransition.asymmetric(
        insertion: .opacity.combined(with: .offset(y: 10)).animation(.easeOut(duration: 0.25)), removal: .opacity)
    private static let fadeOnItsOwn = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.25)), removal: .opacity)

    private func noticeRow(severity: NoticeSeverity, code: String) -> some View {
        HStack(spacing: GianTheme.Metrics.paddingSmall) {
            Image(systemName: severity == .error
                  ? "exclamationmark.octagon"
                  : severity == .warning ? "exclamationmark.triangle" : "info.circle")
                .foregroundStyle(severity == .error
                                 ? GianTheme.Colors.failure
                                 : severity == .warning ? GianTheme.Colors.warning : GianTheme.Colors.secondaryLabel)
            Text(code)
                .font(GianTheme.Typography.caption)
                .foregroundStyle(GianTheme.Colors.secondaryLabel)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

extension TranscriptView: Equatable {
    /// The closures dispatch actions or read the store when called; the rows
    /// and flags (which also gate those closures) decide what renders.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rows == rhs.rows
            && lhs.translationEnabled == rhs.translationEnabled
            && lhs.translationAvailable == rhs.translationAvailable
            && lhs.translationRecoveryEnabled == rhs.translationRecoveryEnabled
            && lhs.autoLoadImages == rhs.autoLoadImages
            && lhs.pendingSend == rhs.pendingSend
            && lhs.pendingActionsEnabled == rhs.pendingActionsEnabled
            && lhs.isTurnActive == rhs.isTurnActive
            && lhs.isBotChat == rhs.isBotChat
    }
}

/// "Working…" with a spinner, under the latest message while the Agent is on it.
struct WorkingRow: View {
    var body: some View {
        HStack(spacing: GianTheme.Metrics.paddingSmall) {
            ProgressView().controlSize(.small)
            Text("Working…")
                .font(GianTheme.Typography.caption)
                .foregroundStyle(GianTheme.Colors.secondaryLabel)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("transcript-working")
    }
}

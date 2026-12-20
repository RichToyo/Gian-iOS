import SwiftUI
import GianCore

/// Main chat screen. The bar shows the conversation title (centered, or on the
/// leading edge when expanded) with its connection status, and Back on compact
/// screens. Translation lives in the composer's ⋯ menu; in-app notifications
/// show over every screen (`BannerHost`). All edits and operations dispatch
/// typed `GianClientAction`s via closures.
struct ChatScreen: View {
    let conversation: ActiveConversationPresentation
    /// Read inside the composer's own surface, so typing doesn't re-render
    /// the transcript.
    let composer: () -> ComposerProjection
    /// Authoritative mutation gate from the store; controls stay editable for
    /// drafts, but remote actions (send/interaction/translation/download) are
    /// disabled until catch-up completes.
    var mutationsReady: Bool = true
    /// Whether Stop can be used (lighter than `mutationsReady`).
    var stopReady: Bool = true
    var diagnostic: DiagnosticPresentation = .none
    /// UI-local thumbnails captured at attachment pick time.
    var thumbnail: (AttachmentID) -> Image? = { _ in nil }

    var onRetrySynchronization: () -> Void = {}
    var onRetryTranscriptSync: () -> Void = {}
    var onToggleAutomaticTranslation: (Bool) -> Void = { _ in }
    var onEditDraft: (String) -> Void = { _ in }
    var onSend: () -> Void = {}
    var onStop: () -> Void = {}
    var onMutateQueue: (QueueMutation) -> Void = { _ in }
    var onRecoverQueue: () -> Void = {}
    var onRetryTranslationSend: () -> Void = {}
    var onSendOriginal: () -> Void = {}
    var onCancelTranslationSend: () -> Void = {}
    var onRecoverUncertain: () -> Void = {}
    var onRemoveAttachment: (AttachmentID) -> Void = { _ in }
    var onRetryAttachmentUpload: (AttachmentID) -> Void = { _ in }
    var onPageOlder: () -> Void = {}
    var onRespondToInteraction: (InteractionID, ActionID, [String: InteractionValue]) -> Void = { _, _, _ in }
    var onRequestTranslation: (String, String) -> Void = { _, _ in }
    var onCancelReadingTranslation: (String) -> Void = { _ in }
    var onRecoverReadingTranslation: (String) -> Void = { _ in }
    var onPageTranslation: (TranslationRecordID) -> Void = { _ in }
    var attachmentPresentation: (AttachmentID) -> AttachmentFilePresentation = { _ in .unknown }
    var attachmentIsImage: (AttachmentID) -> Bool = { _ in false }
    var onDownloadAttachment: (AttachmentID) -> Void = { _ in }
    var attachmentData: (AttachmentID) -> Data? = { _ in nil }
    var attachmentDescriptorName: (AttachmentID) -> String = { _ in "Attachment" }
    var attachmentPicker: AttachmentPickerButton
    /// Options for the composer's ⋯ (model, thinking, fast, approval).
    var settings: ConversationSettingsPresentation? = nil
    var onSelectModel: (String?) -> Void = { _ in }
    var onSelectThinking: (String?) -> Void = { _ in }
    var onSetFast: (Bool) -> Void = { _ in }
    var onSelectApproval: (String?) -> Void = { _ in }
    /// Reads the Agent's `catalog.agent` options when the conversation opens.
    var onLoadOptions: () -> Void = {}
    /// Global actions stay in the bar inside a conversation.
    var onOpenNewChat: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    /// The current Host, shown under the title.
    var host: HostItem? = nil
    /// Opens a file a reply links to (read-only, through the Host).
    var onOpenFileReference: (String) async -> FileReferencePreviewResponse = { _ in .unsupported }
    /// Lists a folder of the conversation's workspace (Files).
    var onBrowseWorkspace: (String, String?) async -> WorkspaceListingResponse = { _, _ in .unsupported }
    /// The repository's changes and a file's diff (Changes).
    var onReadChanges: (ChangeScope) async -> ChangesResponse = { _ in .unsupported }
    var onReadDiff: (ChangedFile, ChangeScope) async -> FileDiffResponse = { _, _ in .unsupported }
    var onRename: (String) -> Void = { _ in }
    /// Opens a conversation by id (a bot's Worker), also one not listed here.
    var onOpenConversation: (SessionID) -> Void = { _ in }
    /// Answers one of the bot's open questions.
    var onAnswerBotAsk: (BotAskID, String) -> Void = { _, _ in }
    /// "Send again" for a message the bot didn't get.
    var onResendBotMessage: (String) -> Void = { _ in }

    @Environment(\.globalActionsAtBottom) private var globalActionsAtBottom
    @Environment(\.titlesLeading) private var titlesLeading
    @State private var previewedAttachment: (id: AttachmentID, name: String, data: Data)?
    @State private var openedFile: OpenedFile?
    @State private var showsFiles = false
    @State private var showsChanges = false
    @State private var renaming = false
    @State private var renameText = ""
    /// The bot's Activity (a bot chat's title opens it).
    @State private var showsActivity = false
    /// Screenshots (`-previewDestination botActivity`) open it once.
    @MainActor private static var openedPreviewActivity = false

    private struct OpenedFile: Identifiable {
        let reference: String
        var id: String { reference }
    }
    /// Bumped by Send and composer focus; the transcript jumps to its latest line.
    @State private var latestScrollRequest = 0

    var body: some View {
        TranscriptScroller(chat: self, latestScrollRequest: latestScrollRequest)
        // Links in replies: web links open in the browser, links to files in
        // the repository open here, read-only; nothing else is followed.
        .environment(\.openURL, OpenURLAction { url in
            switch LinkDestination(url) {
            case .web: return .systemAction
            case .file(let reference):
                openedFile = OpenedFile(reference: reference)
                return .handled
            case .blocked: return .discarded
            }
        })
        .sheet(item: $openedFile) { file in
            FileReferenceSheet(reference: file.reference, load: onOpenFileReference, onClose: { openedFile = nil })
        }
        .sheet(isPresented: $showsFiles) {
            WorkspaceBrowserSheet(browse: onBrowseWorkspace, open: onOpenFileReference, onClose: { showsFiles = false })
        }
        .sheet(isPresented: $showsChanges) {
            ChangesSheet(read: onReadChanges, diff: onReadDiff, onClose: { showsChanges = false })
        }
        .sheet(isPresented: $showsActivity) {
            if let bot = conversation.bot {
                BotActivitySheet(bot: bot, onOpenConversation: { id in
                    showsActivity = false
                    onOpenConversation(id)
                }, onClose: { showsActivity = false },
                   startsLarge: GianAppComposition.previewDestination == "botActivity")
            }
        }
        .onChange(of: conversation.bot == nil) { _, isOrdinary in
            if isOrdinary { showsActivity = false }
        }
        .task(id: conversation.bot?.id) {
            if conversation.bot != nil, GianAppComposition.previewDestination == "botActivity", !Self.openedPreviewActivity {
                Self.openedPreviewActivity = true
                try? await Task.sleep(for: .seconds(1))
                showsActivity = true
            }
        }
        .alert("Rename conversation", isPresented: $renaming) {
            TextField("Title", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { onRename(renameText) }
                .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .safeAreaBar(edge: .bottom) {
            PresentationSurface { composerArea }
        }
        .background(GianTheme.Colors.background)
        .navigationTitle(conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: conversation.id) { onLoadOptions() }
        .toolbar {
            // Centered (also in the Duo's vertical-bar layout, where the
            // system title would sit on the leading edge); leading when expanded.
            ScreenTitleItem(leading: titlesLeading) {
                let status = ConversationStatusPresentation.make(
                    connectivity: conversation.connectivity,
                    diagnostic: diagnostic,
                    transcriptSync: conversation.transcriptSync
                )
                HStack(spacing: 0) {
                    if let bot = conversation.bot {
                        // A bot chat: the bot, and what it is doing by task.
                        BotTitleButton(bot: bot, onOpen: { showsActivity = true })
                            .layoutPriority(1)
                    } else {
                        ConversationTitleButton(title: conversation.title, details: conversation.details,
                                                onRename: { renameText = conversation.title; renaming = true },
                                                onFiles: { showsFiles = true },
                                                onChanges: { showsChanges = true })
                            .accessibilityIdentifier("conversation-title")
                            .layoutPriority(1)
                    }
                    ConversationTitleStatus(status: status, onRetryConnection: onRetrySynchronization,
                                            onRetryMessages: onRetryTranscriptSync)
                        // A different conversation starts without the last one's mark.
                        .id(conversation.id)
                }
            }
            GlobalToolbarActions(atBottom: globalActionsAtBottom, onNewChat: onOpenNewChat, onSettings: onOpenSettings)
        }
        .toolbarVisibility(.visible, for: .navigationBar)
        .modifier(PersistentChatToolbar())
        .sheet(item: previewBinding) { preview in
            AttachmentPreviewSheet(
                name: preview.name,
                data: preview.data,
                onClose: { previewedAttachment = nil }
            )
        }
    }

    /// Opens the preview sheet only when Core returns verified cached bytes.
    fileprivate func previewAttachment(_ id: AttachmentID) {
        guard let data = attachmentData(id) else { return }
        previewedAttachment = (id, attachmentDescriptorName(id), data)
    }

    private struct PreviewItem: Identifiable {
        let id: AttachmentID
        let name: String
        let data: Data
    }

    private var previewBinding: Binding<PreviewItem?> {
        Binding(
            get: {
                previewedAttachment.map { PreviewItem(id: $0.id, name: $0.name, data: $0.data) }
            },
            set: { newValue in
                if newValue == nil { previewedAttachment = nil }
            }
        )
    }

    /// The queue panel stays while there is a queue or a command in flight; a
    /// failure that left the queue empty has nothing to act on.
    private var showsQueue: Bool {
        if conversation.queue?.entries.isEmpty == false { return true }
        switch conversation.queueCommand {
        case .pending, .uncertain: return true
        case .failed, nil: return false
        }
    }

    // MARK: - Composer

    private var composerArea: some View {
        let composer = composer()
        return VStack(spacing: GianTheme.Metrics.paddingSmall) {
            // A bot's open questions, answered here (no queue in a bot chat).
            if let bot = conversation.bot, !bot.asks.isEmpty {
                BotAsksPanel(bot: bot, enabled: mutationsReady, onAnswer: onAnswerBotAsk,
                             onOpenConversation: onOpenConversation)
                    .id(conversation.id)
            }
            if showsQueue {
                let queue = conversation.queue ?? SessionQueue(revision: "", entries: [])
                QueueList(queue: queue, command: conversation.queueCommand,
                          enabled: mutationsReady, canUpdate: conversation.canUpdateQueue,
                          canRemove: conversation.canRemoveQueue, canClear: conversation.canClearQueue,
                          canSendNow: conversation.canSendQueueNow,
                          onMutation: onMutateQueue, onRecover: onRecoverQueue)
                    .id(conversation.id)
            }
            // While the draft is on its way it shows as the pending message
            // in the transcript, and the composer stays empty, as on the desktop.
            let held = conversation.holdsDraft
            ComposerView(
            draft: Binding(
                get: { held ? "" : composer.draft.text },
                set: { onEditDraft($0) }
            ),
            attachments: held ? [] : composer.draft.attachments,
            sendPhase: held ? .held : SendPhasePresentation(composer.send),
            // The pending message carries its own status and choices.
            notice: held ? .none : ComposerNoticePresentation(composer.notice),
            isTurnActive: conversation.isTurnActive,
            queuesWhileWorking: conversation.bot == nil,
            remoteReady: mutationsReady,
            stopEnabled: stopReady,
            thumbnail: thumbnail,
            moreMenu: ComposerMoreMenu(
                settings: settings,
                // A bot gets what the owner typed: no send translation.
                translation: conversation.bot == nil ? conversation.translation : nil,
                translationEnabled: mutationsReady,
                onSelectModel: onSelectModel,
                onSelectThinking: onSelectThinking,
                onSetFast: onSetFast,
                onSelectApproval: onSelectApproval,
                onToggleAutomaticTranslation: onToggleAutomaticTranslation
            ),
            onSend: {
                latestScrollRequest += 1
                onSend()
            },
            onStop: onStop,
            onRetryTranslationSend: onRetryTranslationSend,
            onSendOriginal: onSendOriginal,
            onCancelTranslation: onCancelTranslationSend,
            onRecoverUncertain: onRecoverUncertain,
            onRemoveAttachment: onRemoveAttachment,
            onRetryAttachmentUpload: onRetryAttachmentUpload,
            onFocusChange: { focused in
                if focused { latestScrollRequest += 1 }
            },
            attachmentPicker: attachmentPicker
            )
        }
        .frame(maxWidth: GianTheme.Metrics.readableWidth)
        .padding(.horizontal, GianTheme.Metrics.paddingMedium)
        .padding(.bottom, GianTheme.Metrics.paddingSmall)
        .frame(maxWidth: .infinity)
    }
}

/// The scrolling transcript, apart from the rest of the chat: its scroll
/// state (top row, following, older pages) changes many times while dragging,
/// and only this view re-renders for it, not the bar, title and composer.
private struct TranscriptScroller: View {
    let chat: ChatScreen
    /// Bumped by Send and composer focus.
    let latestScrollRequest: Int

    @State private var followsLatest = true
    /// Per-frame scroll bookkeeping; a plain reference, so dragging does not
    /// re-render the transcript.
    @State private var scroll = TranscriptScrollTracker()
    /// The top row, bound to the scroll view. Kept in state: a binding whose
    /// value changes outside an update reads as a request to scroll to it.
    @State private var visibleRowID: String?
    @State private var olderPageAnchor: String?
    @State private var awaitingOlderPage = false
    /// While following and not touched, growth keeps the latest line in place
    /// in the same frame (the scroll view's own anchor), instead of a scroll
    /// a moment later.
    @State private var pinsLatest = true

    private var conversation: ActiveConversationPresentation { chat.conversation }
    private var mutationsReady: Bool { chat.mutationsReady }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    if conversation.hasOlderPages {
                        Group {
                            if awaitingOlderPage {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Loading earlier messages…")
                                }
                                .foregroundStyle(GianTheme.Colors.secondaryLabel)
                                .frame(minHeight: GianTheme.Metrics.minHitTarget)
                            } else {
                                Button("Load earlier messages") { loadOlder() }
                                    .foregroundStyle(GianTheme.Colors.tint)
                                    .gianHitTarget()
                            }
                        }
                        .font(GianTheme.Typography.caption)
                        .padding(.top, GianTheme.Metrics.paddingSmall)
                    }
                    if conversation.rows.isEmpty, conversation.pendingSend == nil {
                        emptyTranscript
                    }
                    TranscriptView(
                        rows: conversation.rows,
                        translationEnabled: mutationsReady
                            && conversation.translation?.capability == .configured,
                        translationAvailable: conversation.translation?.capability == .configured,
                        translationRecoveryEnabled: mutationsReady,
                        // Always live: the store waits out a brief sync, and a refusal
                        // is explained instead of the tap doing nothing.
                        onRespondToInteraction: chat.onRespondToInteraction,
                        onRequestTranslation: chat.onRequestTranslation,
                        onCancelTranslation: { chat.onCancelReadingTranslation($0) },
                        onRetryTranslation: chat.onRequestTranslation,
                        onRecoverTranslation: chat.onRecoverReadingTranslation,
                        onPageTranslation: chat.onPageTranslation,
                        attachmentPresentation: chat.attachmentPresentation,
                        attachmentIsImage: chat.attachmentIsImage,
                        attachmentData: chat.attachmentData,
                        autoLoadImages: mutationsReady,
                        onDownloadAttachment: chat.onDownloadAttachment,
                        onPreviewAttachment: chat.previewAttachment,
                        pendingSend: conversation.pendingSend,
                        pendingActionsEnabled: mutationsReady,
                        onSendOriginal: chat.onSendOriginal,
                        onRetryTranslationSend: chat.onRetryTranslationSend,
                        onTakeTextBack: chat.onCancelTranslationSend,
                        rowsArrive: conversation.rowsArrive,
                        isTurnActive: conversation.isTurnActive,
                        isBotChat: conversation.bot != nil,
                        onOpenConversation: chat.onOpenConversation,
                        onResendBotMessage: chat.onResendBotMessage
                    )
                    // Unchanged rows aren't re-rendered while scrolling moves the top row.
                    .equatable()
                    Color.clear.frame(height: 1).id("transcript-latest")
                }
                .frame(maxWidth: GianTheme.Metrics.readableWidth)
                .frame(maxWidth: .infinity)
            }
            .id(conversation.id)
            .accessibilityIdentifier("transcript")
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(pinsLatest ? .bottom : .top, for: .sizeChanges)
            .scrollPosition(id: $visibleRowID, anchor: .top)
            // Like a messaging app: dragging the messages puts the keyboard
            // away at once (the draft stays). Interactively, it only moved
            // once the finger reached it, so it seemed not to go at all.
            .scrollDismissesKeyboard(.immediately)
            .onScrollGeometryChange(for: TranscriptScrollEdges.self) { geometry in
                return TranscriptScrollEdges(
                    nearBottom: geometry.contentSize.height - geometry.visibleRect.maxY <= 64,
                    viewportHeight: geometry.visibleRect.height,
                    contentHeight: geometry.contentSize.height
                )
            } action: { previous, value in
                scroll.nearBottom = value.nearBottom
                if scroll.userScrolling, followsLatest != value.nearBottom { followsLatest = value.nearBottom }
                // Size changes (streaming text, keyboard, composer) keep the
                // latest line in place: the scroll view's anchor does while
                // pinned (a scroll here would cut a step's glide short), this
                // only when that fell short.
                if previous.viewportHeight != value.viewportHeight || previous.contentHeight != value.contentHeight,
                   !pinsLatest || !value.nearBottom {
                    followLatest(proxy)
                }
            }
            // Older messages load on their own once the reader scrolls up to
            // the top (the button stays for a short chat that never scrolls).
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top < 160
            } action: { _, nearTop in
                if nearTop, scroll.userScrolling, conversation.hasOlderPages, !awaitingOlderPage { loadOlder() }
            }
            .task(id: awaitingOlderPage) {
                // A page that never comes (a failed read) doesn't spin forever.
                guard awaitingOlderPage else { return }
                try? await Task.sleep(for: .seconds(12))
                if !Task.isCancelled { awaitingOlderPage = false; olderPageAnchor = nil }
            }
            .onScrollPhaseChange { old, phase in
                let touching: (ScrollPhase) -> Bool = { $0 == .tracking || $0 == .interacting }
                if touching(phase), !touching(old) { scroll.drags += 1 }
                switch phase {
                case .tracking, .interacting, .decelerating:
                    scroll.userScrolling = true
                    if pinsLatest { pinsLatest = false }
                case .idle:
                    if scroll.userScrolling {
                        if followsLatest != scroll.nearBottom { followsLatest = scroll.nearBottom }
                        // Back at the latest messages, an unanswered older page no longer holds the view.
                        if scroll.nearBottom { awaitingOlderPage = false; olderPageAnchor = nil }
                    }
                    scroll.userScrolling = false
                    if pinsLatest != followsLatest { pinsLatest = followsLatest }
                default: break
                }
            }
            .onChange(of: TranscriptFollowSignal(rows: conversation.rows)) { old, new in
                if awaitingOlderPage && new.isPrepend(after: old) {
                    if let anchor = olderPageAnchor, conversation.rows.contains(where: { $0.id == anchor }) {
                        proxy.scrollTo(anchor, anchor: .top)
                    }
                    awaitingOlderPage = false
                    olderPageAnchor = nil
                    return
                }
                guard new.shouldFollow(after: old) else { return }
                // Many rows at once (a catch-up): scroll in this same update.
                // A follow a moment later first showed them laid out from
                // where the view was (from the top in a short chat).
                if new.count - old.count >= 3, followsLatest, !scroll.userScrolling {
                    proxy.scrollTo("transcript-latest", anchor: .bottom)
                } else if !pinsLatest || !scroll.nearBottom {
                    followLatest(proxy)
                }
            }
            .onChange(of: followsLatest) { _, follows in
                let pins = follows && !scroll.userScrolling
                if pinsLatest != pins { pinsLatest = pins }
            }
            .onChange(of: conversation.id) { _, _ in
                followsLatest = true
                scroll = TranscriptScrollTracker()
                visibleRowID = nil
                awaitingOlderPage = false
                olderPageAnchor = nil
            }
            .onChange(of: visibleRowID) { _, value in
                if awaitingOlderPage && scroll.userScrolling { olderPageAnchor = stableAnchor(for: value) }
            }
            .onChange(of: latestScrollRequest) { _, _ in
                followsLatest = true
                awaitingOlderPage = false
                olderPageAnchor = nil
                jumpToLatest(proxy, animated: false)
            }
            .overlay(alignment: .bottomTrailing) {
                if !followsLatest {
                    Button {
                        followsLatest = true
                        awaitingOlderPage = false
                        olderPageAnchor = nil
                        jumpToLatest(proxy, animated: true)
                    } label: {
                        Image(systemName: "arrow.down")
                            .frame(width: 44, height: 44)
                            .background(.regularMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Jump to latest")
                    .padding(GianTheme.Metrics.paddingMedium)
                }
            }
        }
    }

    /// Keeps the latest line in view while following, deferred a turn so the
    /// new layout exists. Following never animates: an animated scroll fights
    /// a swipe that starts during it, and it waits out Jump to latest's glide.
    /// Follows coalesce: one pending scroll at a time, so a streamed chunk
    /// doesn't queue several that could land as a swipe starts.
    private func followLatest(_ proxy: ScrollViewProxy) {
        let scroll = scroll
        // Not one queued during a swipe or fling: it would run as the
        // scroll comes to rest and snap the view after the user let go.
        guard !scroll.followPending, !scroll.userScrolling else { return }
        scroll.followPending = true
        Task { @MainActor in
            await Task.yield()
            scroll.followPending = false
            guard followsLatest, !scroll.userScrolling, !awaitingOlderPage, Date.now >= scroll.animationEnds else { return }
            proxy.scrollTo("transcript-latest", anchor: .bottom)
        }
    }

    /// The user's own request to see the newest message: Send, tapping the
    /// message field, Jump to latest. One scroll isn't enough in a long chat:
    /// rows that aren't laid out yet have estimated heights, so it stops
    /// short, and the keyboard rising right after a tap moves the bottom
    /// again (the top row held its place instead). So it keeps landing on
    /// the latest line for a moment, and gives way as soon as the reader
    /// drags or asks again.
    private func jumpToLatest(_ proxy: ScrollViewProxy, animated: Bool) {
        let scroll = scroll
        scroll.jump += 1
        let jump = scroll.jump
        let drags = scroll.drags
        // The top row the reader left would otherwise hold the layout: the
        // scroll view kept it at the top, so the jump reached the bottom by
        // offset while the screen still showed that row.
        visibleRowID = nil
        Task { @MainActor in
            await Task.yield()
            if animated {
                scroll.animationEnds = .now + 0.25
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("transcript-latest", anchor: .bottom) }
                try? await Task.sleep(for: .milliseconds(250))
            }
            // About as long as the keyboard takes to rise, then done.
            for _ in 0..<16 {
                // Even mid-fling (the jump stops it); not once the reader
                // drags again or asks again.
                guard scroll.jump == jump, scroll.drags == drags else { return }
                // A fling the jump cut short ends "away from the bottom".
                if !followsLatest { followsLatest = true }
                proxy.scrollTo("transcript-latest", anchor: .bottom)
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func loadOlder() {
        followsLatest = false
        awaitingOlderPage = true
        olderPageAnchor = stableAnchor(for: visibleRowID)
        chat.onPageOlder()
    }

    /// A chat with nothing to show yet says why: still loading, failed (with
    /// Retry), or simply empty.
    @ViewBuilder
    private var emptyTranscript: some View {
        Group {
            switch conversation.transcriptSync {
            case .syncing:
                VStack(spacing: GianTheme.Metrics.paddingSmall) {
                    ProgressView()
                    Text("Loading messages…")
                }
            case .failed:
                VStack(spacing: GianTheme.Metrics.paddingSmall) {
                    Text("Couldn't load messages.")
                    Button("Try Again", action: chat.onRetryTranscriptSync)
                        .foregroundStyle(GianTheme.Colors.tint)
                }
            case .idle:
                Text(conversation.isTurnActive ? "" : "No messages yet.")
            }
        }
        .font(GianTheme.Typography.caption)
        .foregroundStyle(GianTheme.Colors.secondaryLabel)
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
        .accessibilityIdentifier("transcript-empty")
    }

    private func stableAnchor(for visible: String?) -> String? {
        guard let visible, let index = conversation.rows.firstIndex(where: { $0.id == visible }) else { return visible }
        if case .timeMarker = conversation.rows[index] {
            return conversation.rows.dropFirst(index + 1).first?.id ?? visible
        }
        return visible
    }

}

private struct QueueList: View {
    let queue: SessionQueue
    let command: QueueCommandState?
    let enabled: Bool
    let canUpdate: Bool
    let canRemove: Bool
    let canClear: Bool
    let canSendNow: Bool
    let onMutation: (QueueMutation) -> Void
    let onRecover: () -> Void
    /// Open, so what was just queued shows; the header collapses it.
    @State private var expanded = true
    @State private var editing: QueuedMessage?
    @State private var editedText = ""
    @State private var confirmingSendNow = false
    @State private var confirmingClear = false

    private var controlsEnabled: Bool {
        guard enabled else { return false }
        switch command {
        case .pending, .uncertain: return false
        case .failed, nil: return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
        DisclosureGroup(isExpanded: $expanded) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(queue.entries) { entry in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "clock")
                                .foregroundStyle(GianTheme.Colors.secondaryLabel)
                            Text(entry.text.isEmpty ? "Attachment" : entry.text)
                                .lineLimit(2)
                            if entry.attachmentCount > 0 {
                                Label("\(entry.attachmentCount)", systemImage: "paperclip")
                                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
                            }
                            Spacer(minLength: 0)
                            if canUpdate {
                                Button {
                                    editedText = entry.text
                                    editing = entry
                                } label: { Image(systemName: "pencil").frame(width: 36, height: 36).contentShape(Rectangle()) }
                                    .accessibilityLabel("Edit queued message")
                                    .disabled(!controlsEnabled)
                            }
                            if canRemove {
                                Button { onMutation(.remove(id: entry.id)) } label: {
                                    Image(systemName: "xmark").frame(width: 36, height: 36).contentShape(Rectangle())
                                }
                                    .accessibilityLabel("Remove queued message")
                                    .disabled(!controlsEnabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .font(GianTheme.Typography.caption)
                .padding(.top, 8)
            }
            .frame(maxHeight: 120)
        } label: {
            HStack {
                Label("Queued (\(queue.entries.count))", systemImage: "text.line.first.and.arrowtriangle.forward")
                Spacer()
                if canSendNow && !queue.entries.isEmpty {
                    Button { confirmingSendNow = true } label: {
                        Image(systemName: "arrow.up.circle").frame(width: 36, height: 36).contentShape(Rectangle())
                    }
                        .accessibilityLabel("Send queue now")
                        .disabled(!controlsEnabled)
                }
                if canClear && !queue.entries.isEmpty {
                    Button { confirmingClear = true } label: {
                        Image(systemName: "trash").frame(width: 36, height: 36).contentShape(Rectangle())
                    }
                        .accessibilityLabel("Clear queued messages")
                        .disabled(!controlsEnabled)
                }
            }
            .font(GianTheme.Typography.caption)
        }
        switch command {
        case .pending: ProgressView().controlSize(.mini)
        case .uncertain: Button("Check queue status", action: onRecover).font(GianTheme.Typography.caption)
        case .failed(let message): Text(message).font(GianTheme.Typography.caption).foregroundStyle(GianTheme.Colors.failure).lineLimit(2)
        case nil: EmptyView()
        }
        }
        // A multi-line editor: queued messages are often several lines, and
        // a one-line alert field flattened them.
        .sheet(item: $editing) { entry in
            QueueEditSheet(text: $editedText, onCancel: { editing = nil }, onSave: {
                onMutation(.update(id: entry.id, text: editedText))
                editing = nil
            })
        }
        .confirmationDialog("Send queued messages now?",
                            isPresented: $confirmingSendNow, titleVisibility: .visible) {
            Button("Send now") { onMutation(.sendNow) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("While a turn is running, all queued messages are steered into it. Otherwise, the next queued message starts a new turn.")
        }
        .confirmationDialog("Clear all queued messages?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear queue", role: .destructive) { onMutation(.clear) }
            Button("Cancel", role: .cancel) {}
        }
        .padding(10)
        .background(GianTheme.Colors.card, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Edits a queued message with the keyboard already up.
private struct QueueEditSheet: View {
    @Binding var text: String
    var onCancel: () -> Void
    var onSave: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .font(GianTheme.Typography.body)
                .focused($focused)
                .padding(.horizontal, GianTheme.Metrics.paddingMedium)
                .navigationTitle("Edit queued message")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", action: onSave)
                            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .task {
            // After the sheet has settled, or the focus doesn't take.
            try? await Task.sleep(for: .milliseconds(350))
            focused = true
        }
    }
}

@MainActor
private final class TranscriptScrollTracker {
    /// Counts jumps to the latest message; a newer one (or a drag) ends the last.
    var jump = 0
    /// Counts touches that start dragging the transcript.
    var drags = 0
    var nearBottom = true
    var userScrolling = false
    var followPending = false
    var animationEnds = Date.distantPast
}

private struct TranscriptScrollEdges: Equatable {
    let nearBottom: Bool
    let viewportHeight: CGFloat
    let contentHeight: CGFloat
}

private struct PersistentChatToolbar: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content
                .toolbarMinimizationBehavior(.never, for: .navigationBar)
        } else {
            content
        }
    }
}

/// What decides whether the transcript follows a change: built on every
/// scroller update (each row crossing the top while scrolling), so it reads
/// only the ends of the rows, never all of them.
struct TranscriptFollowSignal: Equatable {
    let count: Int
    let firstID: String?
    let lastID: String?
    let lastAssistantID: String?
    let lastAssistantLength: Int

    init(rows: [TranscriptRow]) {
        count = rows.count
        firstID = rows.first?.id
        lastID = rows.last?.id
        var assistant: AssistantRow?
        for row in rows.reversed() {
            if case .assistant(let item) = row { assistant = item; break }
        }
        lastAssistantID = assistant?.id.rawValue
        lastAssistantLength = assistant?.markdown.utf8.count ?? 0
    }

    func shouldFollow(after old: TranscriptFollowSignal) -> Bool {
        if isPrepend(after: old) { return false }
        return lastID != old.lastID || lastAssistantID != old.lastAssistantID || lastAssistantLength != old.lastAssistantLength
    }

    /// An older page: rows above, the same latest row.
    func isPrepend(after old: TranscriptFollowSignal) -> Bool {
        count > old.count && lastID == old.lastID && firstID != old.firstID
    }
}

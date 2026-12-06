import Foundation
import Observation
import SwiftUI
import GianCore

/// Store state projected into separately observed presentation values. The
/// store publishes one `state` value, so a view reading it re-renders on every
/// change anywhere (a keystroke, a streamed chunk). Screens read these values
/// instead: each is reassigned only when it actually changes, so a change
/// re-renders only the screens that show it. Transcript rows and the directory
/// are rebuilt only when their inputs change.
@MainActor
@Observable
final class AppPresentation {
    private(set) var phase: ClientPhase
    private(set) var hosts: [HostItem] = []
    private(set) var listNotice: ListConnectionNotice?
    private(set) var directory: DirectoryPresentation
    private(set) var navigation: NavigationState
    private(set) var conversation: ActiveConversationPresentation?
    private(set) var composer: ComposerProjection
    private(set) var workspaces: [WorkspaceRecord] = []
    private(set) var agents: [AgentRecord] = []
    private(set) var openTasks: [TaskGroupItem] = []
    private(set) var mutationsReady = false
    /// Whether Stop is available (lighter than `mutationsReady`; see the store).
    private(set) var stopReady = false
    private(set) var directoryNegotiated = false
    private(set) var canRetryUncertainCreate = false
    private(set) var diagnostic: DiagnosticPresentation = .none
    private(set) var storageError: String?
    private(set) var serverOutcomeUnconfirmed = false
    private(set) var invalidationUnconfirmed = false
    private(set) var selectedAgentModels: [AgentModelRecord] = []
    private(set) var conversationSettings: ConversationSettingsPresentation?
    private(set) var newChatSettings: ConversationSettingsPresentation?
    private(set) var serverAddress = "—"
    private(set) var pairing = PairingState()
    private(set) var agentLogos: [String: AgentLogoImages] = [:]
    private(set) var logoTrigger: AgentLogoTrigger
    private(set) var optionsTrigger: AgentOptionsTrigger
    private(set) var pushTrigger: PushTrigger
    private(set) var restorationHint: RestorationHintSelection
    /// The transcript's attachments as shown. Read here, not through the store
    /// from inside message views, which would make each of them re-render on
    /// every store change (each streamed chunk).
    private(set) var attachments: [AttachmentID: AttachmentFacts] = [:]
    /// The in-app notification shown over every screen.
    private(set) var banner: BannerPresentation?
    /// Why the last tap did nothing, shown briefly over every screen.
    private(set) var actionNotice: ActionNotice?

    struct ActionNotice: Equatable, Identifiable {
        let id = UUID()
        var message: String
    }

    func showNotice(_ message: String) { actionNotice = ActionNotice(message: message) }
    func dismissNotice(_ id: UUID) { if actionNotice?.id == id { actionNotice = nil } }

    struct AttachmentFacts: Equatable {
        var presentation: AttachmentFilePresentation
        var isImage: Bool
    }

    struct PairingState: Equatable {
        var isWaiting = false
        var didPair = false
        var notice: String?
    }

    @ObservationIgnored private var rowsInput: StoreProjection.TranscriptRowsInput?
    @ObservationIgnored private var rows: [TranscriptRow] = []
    @ObservationIgnored private var rowAttachmentIDs: [AttachmentID] = []
    /// What the attachment facts were computed from: each lookup scans the
    /// conversation, so they are recomputed only when it or a download changes.
    @ObservationIgnored private var attachmentsInput: AttachmentsInput?
    @ObservationIgnored private var rowsGeneration = 0

    private struct AttachmentsInput: Equatable {
        let rowsGeneration: Int
        let states: [AttachmentID: AttachmentBodyState]
    }
    /// A moment of not-ready isn't shown (see `displayedReady`).
    @ObservationIgnored private var readyHold: Task<Void, Never>?
    @ObservationIgnored private var readyHoldExpired = false
    /// Background parsing of the open conversation's messages (see `prepareMarkdown`).
    @ObservationIgnored private var markdownPreparation: Task<Void, Never>?
    @ObservationIgnored private var preparedRows: PreparedRows?

    private struct PreparedRows: Equatable {
        let session: SessionID
        let count: Int
    }
    /// New transcript content is revealed a step at a time (see TranscriptPacing).
    @ObservationIgnored private var pacing = TranscriptPacing()
    @ObservationIgnored private var pacingStep: Task<Void, Never>?
    @ObservationIgnored private var directoryInput: DirectoryInput?
    /// The chat title's status inputs as shown, and newer ones while they settle.
    @ObservationIgnored private var shownStatus = ConversationStatusInputs.quiet
    @ObservationIgnored private var settlingStatus: ConversationStatusInputs?
    @ObservationIgnored private var statusSettle: Task<Void, Never>?

    private struct DirectoryInput: Equatable {
        let directory: DirectoryProjection
        let view: DirectoryView
        let awaitingUser: [InteractionRecord]
        let bots: BotsProjection
    }

    init(store: GianClientStore) {
        let state = store.state
        phase = state.phase
        directory = StoreProjection.directory(state)
        navigation = state.navigation
        composer = state.composer
        logoTrigger = AgentLogoTrigger(store)
        optionsTrigger = AgentOptionsTrigger(store)
        pushTrigger = PushTrigger(store)
        restorationHint = RestorationHintSelection(state)
        sync(store)
    }

    /// The store's presentation, built once. SwiftUI evaluates a view's
    /// `@State` initial value on every init of the view, and building a
    /// presentation reads the store: inside the parent's body, that made the
    /// parent depend on the store, so every store change (each streamed chunk)
    /// re-ran the app's root and built a full presentation only to drop it.
    static func shared(for store: GianClientStore) -> AppPresentation {
        built.removeAll { $0.store == nil || $0.presentation == nil }
        if let presentation = built.first(where: { $0.store === store })?.presentation { return presentation }
        let presentation = AppPresentation(store: store)
        built.append(Built(store: store, presentation: presentation))
        return presentation
    }

    /// Kept alive by the view state holding it.
    private final class Built {
        weak var store: GianClientStore?
        weak var presentation: AppPresentation?

        init(store: GianClientStore, presentation: AppPresentation) {
            self.store = store
            self.presentation = presentation
        }
    }

    private static var built: [Built] = []

    /// Re-syncs after every store change until cancelled. Changes made in one
    /// main-actor turn are coalesced into one sync. Only the store is tracked
    /// (not this object's own values, which the sync reads to compare).
    func track(_ store: GianClientStore) async {
        // One registration can report more than once; the stream keeps at most
        // one pending sync either way.
        let (changes, changed) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        func observe() {
            withObservationTracking {
                _ = store.state
                _ = store.mutationsReady
                _ = store.serviceDiagnostic
                _ = store.serverOutcomeUnconfirmed
                _ = store.authorizationInvalidationUnconfirmed
                _ = store.transcriptFileStates
            } onChange: {
                changed.yield()
            }
            sync(store)
        }
        observe()
        for await _ in changes {
            observe()
        }
    }

    /// `transcriptAnimation` animates the conversation (a growing message),
    /// and nothing else this sync happens to change. `rowsArrive` lets the
    /// rows it adds fade in (a new row revealed on its own).
    private func sync(_ store: GianClientStore, transcriptAnimation: Animation? = nil, rowsArrive: Bool = false) {
        let state = store.state
        let ready = displayedReady(store.mutationsReady, store: store)
        assign(\.phase, state.phase)
        assign(\.hosts, StoreProjection.hosts(state))
        assign(\.listNotice, StoreProjection.listConnectionNotice(state))
        assign(\.directory, projectedDirectory(state))
        assign(\.navigation, state.navigation)
        var transcriptWaits = false
        var conversation = StoreProjection.activeConversation(state) { input in
            var shown = input
            if let session = state.conversation?.session.id {
                let visible = pacing.visible(input.items, session: session, interactions: input.interactions)
                transcriptWaits = visible.waiting
                shown = input.showing(visible.items)
            }
            if shown != rowsInput {
                rows = StoreProjection.transcriptRows(shown)
                rowsInput = shown
                rowAttachmentIDs = rows.flatMap { row -> [AttachmentID] in
                    if case .user(let user) = row { user.attachmentIDs } else { [] }
                }
                rowsGeneration += 1
                if let session = state.conversation?.session.id {
                    prepareMarkdown(session: session, streaming: shown.isTurnActive)
                }
            }
            return rows
        }
        if transcriptWaits { scheduleRevealStep(store) } else { pacingStep?.cancel(); pacingStep = nil }
        let status = ConversationStatusInputs(session: conversation?.id, connectivity: ConnectivityPresentation(state.connection),
            diagnostic: StoreProjection.diagnostic(store.serviceDiagnostic), transcriptSync: conversation?.transcriptSync ?? .idle)
        if state.foreground == .foreground { settleStatus(status) } else {
            // The background (inactive included) disconnects on purpose and
            // coming back reconnects: rather than come back offline, the title
            // keeps what it showed, taking only changes that apply at once.
            shownStatus = ConversationStatusInputs.next(shown: shownStatus, latest: status).now
            holdStatus()
        }
        conversation?.connectivity = shownStatus.connectivity
        conversation?.rowsArrive = rowsArrive
        conversation?.transcriptSync = shownStatus.transcriptSync
        // When a turn ends its work card moves from the turn's end to above
        // the final answer (as in Gian), which moves the answer down by the
        // card's height: it glides there instead of jumping.
        let turnEnded = conversation?.id == self.conversation?.id
            && self.conversation?.isTurnActive == true && conversation?.isTurnActive == false
        if let animation = transcriptAnimation ?? (turnEnded ? .easeInOut(duration: 0.3) : nil) {
            withAnimation(animation) { assign(\.conversation, conversation) }
        } else {
            assign(\.conversation, conversation)
        }
        let attachmentStates = rowAttachmentIDs.reduce(into: [AttachmentID: AttachmentBodyState]()) { states, id in
            states[id] = store.transcriptFileStates[id]
        }
        let attachmentsKey = AttachmentsInput(rowsGeneration: conversation == nil ? -1 : rowsGeneration, states: attachmentStates)
        if attachmentsKey != attachmentsInput {
            attachmentsInput = attachmentsKey
            assign(\.attachments, conversation == nil ? [:] : Dictionary(rowAttachmentIDs.map { id in
                let descriptor = store.transcriptFileDescriptor(for: id)
                return (id, AttachmentFacts(
                    presentation: StoreProjection.attachmentPresentation(descriptor: descriptor, state: store.transcriptFileStates[id]),
                    isImage: descriptor?.mime.lowercased().hasPrefix("image/") == true
                ))
            }, uniquingKeysWith: { first, _ in first }))
        }
        assign(\.composer, state.composer)
        assign(\.workspaces, state.workspaces)
        assign(\.agents, state.agents)
        assign(\.openTasks, state.openTasks.map { TaskGroupItem(id: $0.id, title: $0.title, conversations: []) })
        assign(\.mutationsReady, ready)
        assign(\.stopReady, store.stopReady)
        assign(\.directoryNegotiated, state.capabilities.directoryNegotiated)
        assign(\.canRetryUncertainCreate, StoreProjection.canRetryUncertainCreate(state, mutationsReady: ready))
        assign(\.diagnostic, shownStatus.diagnostic)
        assign(\.storageError, state.storageError)
        assign(\.serverOutcomeUnconfirmed, store.serverOutcomeUnconfirmed)
        assign(\.invalidationUnconfirmed, store.authorizationInvalidationUnconfirmed)
        assign(\.selectedAgentModels, state.composer.selection.agentID.flatMap { id in
            state.agents.first { $0.id == id }?.models
        } ?? [])
        assign(\.conversationSettings, StoreProjection.conversationSettings(state, mutationsReady: ready))
        assign(\.newChatSettings, StoreProjection.newChatSettings(state, mutationsReady: ready))
        assign(\.serverAddress, state.server?.absoluteString ?? "—")
        assign(\.pairing, PairingState(
            isWaiting: state.pendingPairing != nil,
            didPair: { if case .paired = state.pairingOutcome { true } else { false } }(),
            notice: StoreProjection.pairingNotice(state.pairingOutcome)
        ))
        assign(\.agentLogos, state.agentLogos)
        assign(\.logoTrigger, AgentLogoTrigger(store))
        assign(\.optionsTrigger, AgentOptionsTrigger(store))
        assign(\.pushTrigger, PushTrigger(store))
        assign(\.restorationHint, RestorationHintSelection(state))
        assign(\.banner, StoreProjection.banner(state))
    }

    /// Parses the newest messages' Markdown in the background when a
    /// conversation opens or gains rows, so scrolling through them doesn't
    /// parse in the frame each comes into view. The message still streaming
    /// renders as it grows instead.
    private func prepareMarkdown(session: SessionID, streaming: Bool) {
        let key = PreparedRows(session: session, count: rows.count)
        guard key != preparedRows else { return }
        preparedRows = key
        var sources: [String] = []
        for row in rows.reversed() {
            guard case .assistant(let message) = row else { continue }
            sources.append(message.markdown)
            if sources.count == 80 { break }
        }
        if streaming, !sources.isEmpty { sources.removeFirst() }
        markdownPreparation?.cancel()
        markdownPreparation = Task { await MarkdownCache.prepare(sources) }
    }

    /// Whether controls show as ready. While a turn streams events, the store
    /// is briefly not ready again and again (its event cursor a moment behind
    /// the connection's); showing that grayed Send and the ⋯ options out in
    /// flickers. A not-ready moment shorter than this is not shown; a longer
    /// one is. (The store still refuses what isn't allowed.)
    private func displayedReady(_ ready: Bool, store: GianClientStore) -> Bool {
        if ready {
            readyHold?.cancel()
            readyHold = nil
            readyHoldExpired = false
            return true
        }
        guard mutationsReady, !readyHoldExpired else { return false }
        if readyHold == nil {
            readyHold = Task { [weak self, weak store] in
                try? await Task.sleep(for: .milliseconds(600))
                guard let self, let store, !Task.isCancelled else { return }
                self.readyHold = nil
                self.readyHoldExpired = true
                self.sync(store)
            }
        }
        return true
    }

    /// Reveals the next step of the transcript after the pacing interval. Steps
    /// keep coming while anything is waiting.
    private func scheduleRevealStep(_ store: GianClientStore) {
        guard pacingStep == nil else { return }
        pacingStep = Task { [weak self, weak store] in
            try? await Task.sleep(for: TranscriptPacing.interval)
            guard let self, let store, !Task.isCancelled else { return }
            self.pacingStep = nil
            let step = store.state.conversation.map { self.pacing.advance($0.items) } ?? .none
            switch step {
            // A new row fades in by its own transition (see TranscriptView);
            // the layout around it isn't animated. Animating it animated the
            // pin to the bottom too, and the row's measured height (smaller
            // than the lazy stack's first estimate) then landed mid-animation:
            // everything dropped and glided back up.
            case .newRow: self.sync(store, rowsArrive: true)
            // A growing message glides through the step's interval, so its
            // steps read as one movement rather than a staircase.
            case .grew: self.sync(store, transcriptAnimation: .linear(duration: TranscriptPacing.interval / .seconds(1)))
            // Everything at once (a burst) and nothing new apply as they are.
            case .all, .none: self.sync(store)
            }
        }
    }

    /// The chat title shows a status change once it has lasted
    /// `ConversationStatusInputs.settle`, so a quick sync or reconnect never
    /// flickers in it. Only the title reads these inputs.
    private func settleStatus(_ latest: ConversationStatusInputs) {
        let (now, settling) = ConversationStatusInputs.next(shown: shownStatus, latest: latest)
        shownStatus = now
        guard settling else { holdStatus(); return }
        // Newer details of the status already settling don't restart it.
        let restarts = settlingStatus?.status?.label != latest.status?.label
        settlingStatus = latest
        guard restarts || statusSettle == nil else { return }
        statusSettle?.cancel()
        statusSettle = Task { [weak self] in
            try? await Task.sleep(for: ConversationStatusInputs.settle)
            guard let self, !Task.isCancelled, let settled = self.settlingStatus else { return }
            self.shownStatus = settled
            self.settlingStatus = nil
            self.statusSettle = nil
            if var current = self.conversation, current.id == settled.session {
                current.connectivity = settled.connectivity
                current.transcriptSync = settled.transcriptSync
                self.assign(\.conversation, current)
            }
            self.assign(\.diagnostic, settled.diagnostic)
        }
    }

    private func holdStatus() {
        settlingStatus = nil
        statusSettle?.cancel(); statusSettle = nil
    }

    private func projectedDirectory(_ state: GianClientState) -> DirectoryPresentation {
        let input = DirectoryInput(
            directory: state.directory,
            view: state.navigation.directoryView,
            awaitingUser: state.interactions.filter { $0.phase == .pending },
            bots: state.bots
        )
        guard input != directoryInput else { return directory }
        directoryInput = input
        return StoreProjection.directory(state)
    }

    /// Observers are notified on every assignment, equal or not.
    private func assign<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<AppPresentation, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }
}

import Foundation

public enum PreviewFixtures {
    public static let instant = Date(timeIntervalSince1970: 1_781_000_000)
    public static let server = "https://remote.example.test"
    public static let qr = "https://remote.example.test/pair#nonce=abcdefghijklmnop"
    public static let enrollmentToken = "preview-enrollment-token"
    public static let pairingCode = "7K3M-Q9TX"
    /// A code the scripted Host no longer accepts.
    public static let staleCode = "0000-0000"
    public static let account = AccountID(provider: .controller, id: "install-1")!
    public static let otherAccount = AccountID(provider: .controller, id: "install-2")!
    public static let hostID = id("host-harbor", HostID.self)
    public static let deviceID = id("device-phone", DeviceID.self)
    public static let generationID = id("generation-1", HostGenerationID.self)
    public static let sessionID = id("session-mooring", SessionID.self)
    public static let taskID = id("task-paint", TaskID.self)
    public static let agentID = id("agent-ada", AgentID.self)
    public static let workspaceID = id("ws-harbor", WorkspaceID.self)
    public static let actionID = id("action-allow", ActionID.self)
    public static let interactionID = id("interaction-1", InteractionID.self)

    static func id<Kind>(_ raw: String, _: ScopedID<Kind>.Type) -> ScopedID<Kind> {
        guard let value = ScopedID<Kind>(rawValue: raw) else {
            preconditionFailure("invalid fixture id \(raw)")
        }
        return value
    }
}

public enum PreviewCommandBehavior: Sendable, Equatable {
    case succeed
    case lostAckNotSeen
    case lostAckStillUnknown
    case fail
    case createSucceedsSendUnknown
}

public enum PreviewRefreshBehavior: Sendable, Equatable {
    case snapshot, fail
}

public enum PreviewPairingConfirmation: Sendable, Equatable {
    case immediate, onRefresh
}

/// How the scripted Server answers its identity check.
public enum PreviewServerIdentity: Sendable, Equatable {
    case verified, changed, unreachable
}

public struct PreviewScript: Sendable, Equatable {
    public var account: AccountIdentity
    public var serverIdentity: PreviewServerIdentity
    public var confirmation: PreviewPairingConfirmation
    public var directory: DirectorySnapshotPayload
    public var commandBehavior: PreviewCommandBehavior
    public var refreshBehavior: PreviewRefreshBehavior
    public var transcript: [TranscriptItem]
    public var searchSessions: [SessionRecord]
    public var uploadSHA256Override: String?
    public var downloadExpired: Bool
    public var translatedText: String
    public var translationUnknown: Bool
    public var translationPageText: String
    /// Seconds a send translation takes, so its pending state can be seen.
    public var translationDelay: Double = 0
    /// Fails send translations with this message.
    public var translationFailure: String?
    /// Fails the next answer to a card with this message (then answers work).
    public var respondFailure: String?
    /// The Host's bots (`wire.bots_v1`); nil: a Host without bots.
    public var bots: PreviewBots?
    /// Per-conversation transcripts; others get `transcript`.
    public var transcripts: [SessionID: [TranscriptItem]] = [:]

    public init(
        account: AccountIdentity,
        serverIdentity: PreviewServerIdentity = .verified,
        confirmation: PreviewPairingConfirmation,
        directory: DirectorySnapshotPayload,
        commandBehavior: PreviewCommandBehavior,
        refreshBehavior: PreviewRefreshBehavior,
        transcript: [TranscriptItem],
        searchSessions: [SessionRecord],
        uploadSHA256Override: String? = nil,
        downloadExpired: Bool = false,
        translatedText: String = "Hola",
        translationUnknown: Bool = false,
        translationPageText: String = "hello"
    ) {
        self.account = account
        self.serverIdentity = serverIdentity
        self.confirmation = confirmation
        self.directory = directory
        self.commandBehavior = commandBehavior
        self.refreshBehavior = refreshBehavior
        self.transcript = transcript
        self.searchSessions = searchSessions
        self.uploadSHA256Override = uploadSHA256Override
        self.downloadExpired = downloadExpired
        self.translatedText = translatedText
        self.translationUnknown = translationUnknown
        self.translationPageText = translationPageText
    }

    public static let legacyContract = PreviewScript(
        account: AccountIdentity(
            account: PreviewFixtures.account,
            installationID: PreviewFixtures.id("install-1", InstallationID.self)
        ),
        confirmation: .immediate,
        directory: PreviewDirectory.make(authority: .legacyOpenDoingTasksOnly, extras: false),
        commandBehavior: .succeed,
        refreshBehavior: .snapshot,
        transcript: PreviewDirectory.transcript,
        searchSessions: []
    )

    /// This script on a Host with bots (`PreviewBots.sample`): their
    /// conversations and Workers join the directory.
    public func withBots(_ bots: PreviewBots = .sample) -> PreviewScript {
        var script = self
        script.bots = bots
        script.directory.sessions += bots.sessions.filter { session in !script.directory.sessions.contains { $0.id == session.id } }
        if !script.directory.tasks.contains(where: { $0.id == bots.task.id }) { script.directory.tasks.insert(bots.task, at: 0) }
        script.transcripts.merge(bots.transcripts) { _, new in new }
        return script
    }

    public static let fullDirectory = PreviewScript(
        account: legacyContract.account,
        confirmation: .immediate,
        directory: PreviewDirectory.make(authority: .fullAuthorizedDirectory, extras: true),
        commandBehavior: .succeed,
        refreshBehavior: .snapshot,
        transcript: PreviewDirectory.transcript,
        searchSessions: PreviewDirectory.olderSearchHits()
    )
}

enum PreviewDirectory {
    /// Fictional Agent with a model catalog, so the composer's ⋯ shows real
    /// choices in previews.
    static var ada: AgentRecord {
        var agent = AgentRecord(id: PreviewFixtures.agentID, name: "Ada", pluginID: "ada.plugin")
        let thinking = ["low", "medium", "high"]
        agent.models = [
            AgentModelRecord(id: "ada-large", label: "Ada Large", isDefault: true, supportedThinking: thinking),
            AgentModelRecord(id: "ada-swift", label: "Ada Swift", isDefault: false, supportedThinking: thinking),
        ]
        agent.defaultModel = "ada-large"
        return agent
    }

    static let adaOptions = AgentConversationOptions(
        thinking: [
            AgentOptionChoice(value: "low", label: "Light"),
            AgentOptionChoice(value: "medium", label: "Medium"),
            AgentOptionChoice(value: "high", label: "High"),
        ],
        approval: [
            AgentOptionChoice(value: "ask", label: "Ask for approval"),
            AgentOptionChoice(value: "auto", label: "Approve for me"),
            AgentOptionChoice(value: "full-access", label: "Full access"),
        ],
        approvalDefault: "ask",
        supportsFast: true,
        fastModels: ["ada-swift"]
    )

    static func make(authority: DirectoryAuthority, extras: Bool) -> DirectorySnapshotPayload {
        let now = PreviewFixtures.instant
        var sessions = [mooring(now)]
        var tasks = [openTask(now)]
        if extras {
            sessions.append(contentsOf: extraSessions(now))
            tasks.append(TaskRecord(id: PreviewFixtures.id("task-done", TaskID.self), title: "Done pier", status: .completed, updatedAt: now))
        }
        return DirectorySnapshotPayload(
            authority: authority,
            host: HostSummary(id: PreviewFixtures.hostID, name: "Harbor", online: true, version: "0.6.9"),
            tasks: tasks,
            sessions: sessions,
            interactions: [interaction],
            workspaces: [WorkspaceRecord(id: PreviewFixtures.workspaceID, name: "Harbor Repo")],
            agents: [PreviewDirectory.ada],
            capabilities: BusinessCapability.allCases.map { CapabilityGrant(capability: $0, state: .supported) },
            negotiatedFeatures: KnownWireFeature.allCases.filter { $0 != .sessionDirectoryV1 },
            cursor: SyncCursor(hostGeneration: PreviewFixtures.generationID, eventSequence: 4, revision: "rev-4"),
            catalogRevision: "catalog-1"
        )
    }

    static func olderSearchHits() -> [SessionRecord] {
        [session(id: "session-old-log", title: "Old log", taskID: PreviewFixtures.taskID, status: .done, archived: false, activity: PreviewFixtures.instant.addingTimeInterval(-30 * 24 * 60 * 60), real: true, now: PreviewFixtures.instant)]
    }

    static var transcript: [TranscriptItem] {
        [
            TranscriptItem(
                id: PreviewFixtures.id("item-1", TranscriptItemID.self),
                turnID: PreviewFixtures.id("turn-1", TurnID.self),
                turn: 1,
                timestamp: PreviewFixtures.instant,
                body: .user(text: "Check the mooring line", deliveryID: nil, attachmentIDs: [], translation: nil)
            ),
        ]
    }

    private static func openTask(_ now: Date) -> TaskRecord {
        TaskRecord(id: PreviewFixtures.taskID, title: "Paint the harbor", status: .open, updatedAt: now)
    }

    private static func mooring(_ now: Date) -> SessionRecord {
        {
            var record = session(id: "session-mooring", title: "Mooring notes", taskID: PreviewFixtures.taskID, status: .done, archived: false, activity: now.addingTimeInterval(-3600), real: true, now: now)
            record.contextTokensUsed = 84_000
            record.contextWindowTokens = 200_000
            return record
        }()
    }

    private static func extraSessions(_ now: Date) -> [SessionRecord] {
        [
            session(id: "session-old-quiet", title: "Old quiet", taskID: PreviewFixtures.taskID, status: .done, archived: false, activity: now.addingTimeInterval(-8 * 24 * 60 * 60), real: true, now: now),
            session(id: "session-night", title: "Night watch", taskID: PreviewFixtures.taskID, status: .running, archived: false, activity: now.addingTimeInterval(-30 * 24 * 60 * 60), real: true, now: now),
            session(id: "session-viewed", title: "Only viewed", taskID: PreviewFixtures.taskID, status: .done, archived: false, activity: now.addingTimeInterval(-60), real: false, now: now),
            session(id: "session-archived", title: "Archived log", taskID: PreviewFixtures.taskID, status: .done, archived: true, activity: now.addingTimeInterval(-60), real: true, now: now),
            session(id: "session-loose", title: "Unassigned", taskID: nil, status: .done, archived: false, activity: now.addingTimeInterval(-60), real: true, now: now),
        ]
    }

    private static func session(
        id: String,
        title: String,
        taskID: TaskID?,
        status: SessionStatus,
        archived: Bool,
        activity: Date,
        real: Bool,
        now: Date
    ) -> SessionRecord {
        SessionRecord(
            id: PreviewFixtures.id(id, SessionID.self),
            hostID: PreviewFixtures.hostID,
            title: title,
            revision: "rev-1",
            taskID: taskID,
            workspaceID: PreviewFixtures.workspaceID,
            agentID: PreviewFixtures.agentID,
            agentName: "Ada",
            pluginID: "ada.plugin",
            status: status,
            archived: archived,
            lastActivityAt: activity,
            activityIsMessageOrExecution: real,
            updatedAt: now
        )
    }

    private static var interaction: InteractionRecord {
        InteractionRecord(
            id: PreviewFixtures.interactionID,
            revision: "1",
            sessionID: PreviewFixtures.sessionID,
            turnID: PreviewFixtures.id("turn-1", TurnID.self),
            kind: .approval,
            title: "Allow the sample tool",
            detail: "Fictional approval",
            risk: .low,
            actions: [InteractionAction(id: PreviewFixtures.actionID, label: "Allow", tone: .default)],
            subject: "swift test --filter MooringLineTests"
        )
    }
}

/// Explicit fictional backend. Construct this only for previews and tests.
@MainActor
public final class PreviewGianClientService: GianClientServicing {
    public var script: PreviewScript
    private(set) var createCount = 0
    private(set) var sendCount = 0
    private(set) var searchCount = 0
    private(set) var translationRequestCount = 0
    private(set) var respondCount = 0
    private(set) var uploadCount = 0
    private var createIDs: Set<CommandID> = []
    private var sendIDs: Set<CommandID> = []
    private var created: [CommandID: SessionRecord] = [:]
    private var updated: [SessionID: SessionRecord] = [:]
    private var serial = 0
    private var claimed = false

    public init(script: PreviewScript) {
        self.script = script
    }

    public func connectServer(server: ServerAddress, enrollmentToken: String?) async -> ServerConnectResponse {
        _ = server
        switch script.serverIdentity {
        case .verified:
            // Like a first connection to a Remote 1.5 Server: admission needs a token.
            guard enrollmentToken?.isEmpty == false else { return .failed("Enter the enrollment token from the server's enrollment page.") }
            return .connected(script.account)
        case .changed: return .identityChanged
        case .unreachable: return .failed("The remote service is temporarily unavailable.")
        }
    }

    public func claimHost(server: ServerAddress, account: AccountID, invitation: HostPairingInvitation) async -> HostPairingResponse {
        _ = (server, account)
        if invitation == .code(PreviewFixtures.staleCode) { return .failed("That code isn't valid anymore. Make a new one on the Host.") }
        if script.confirmation == .onRefresh && !claimed {
            claimed = true
            return .pendingConfirmation(PreviewFixtures.id("pairing-1", PairingID.self), script.directory.host.id)
        }
        return confirmedHost()
    }

    public func refreshHostPairing(server: ServerAddress, account: AccountID, pairingID: PairingID) async -> HostPairingResponse {
        _ = (server, account, pairingID)
        return confirmedHost()
    }

    public func refreshDirectory(scope: ClientScope) async -> DirectoryRefreshResponse {
        _ = scope
        switch script.refreshBehavior {
        case .snapshot: return .snapshot(script.directory)
        case .fail: return .failed("directory unavailable")
        }
    }

    public func createSession(scope: ClientScope, request: SessionCreateRequest) async -> CommandDispatchResponse {
        _ = scope
        createCount += 1
        createIDs.insert(request.commandID)
        switch script.commandBehavior {
        case .succeed, .createSucceedsSendUnknown:
            let session = createdSession(request)
            return .succeeded(CommandSuccess(commandID: request.commandID, session: session))
        case .fail:
            return .failed(request.commandID, message: "create failed")
        case .lostAckNotSeen, .lostAckStillUnknown:
            return .unknownOutcome(request.commandID)
        }
    }

    public func sendMessage(scope: ClientScope, request: SessionSendRequest) async -> CommandDispatchResponse {
        _ = scope
        sendCount += 1
        sendIDs.insert(request.commandID)
        switch script.commandBehavior {
        case .succeed:
            if request.busy == .queue,
               let index = script.directory.sessions.firstIndex(where: { $0.id == request.sessionID }),
               var queue = script.directory.sessions[index].queue {
                queue.entries.append(QueuedMessage(id: "preview-queued-\(sendCount + 1)", text: request.text,
                                                   attachmentCount: request.attachmentIDs.count))
                queue.revision = "preview-queue-\(sendCount + 1)"
                script.directory.sessions[index].queue = queue
                return .succeeded(CommandSuccess(commandID: request.commandID, session: script.directory.sessions[index], deliveryID: "delivery-1"))
            }
            if let bot = script.bots?.directory.bots.first(where: { $0.sessionID == request.sessionID }) {
                let delivery = "preview-delivery-\(sendCount)"
                script.bots?.details[bot.id, default: BotDetail(bot: bot)].pending.append(BotPendingMessage(
                    id: delivery, text: request.text, createdAt: PreviewFixtures.instant, state: .sent))
                return .succeeded(CommandSuccess(commandID: request.commandID, deliveryID: delivery))
            }
            return .succeeded(CommandSuccess(commandID: request.commandID, deliveryID: "delivery-1"))
        case .createSucceedsSendUnknown, .lostAckStillUnknown, .lostAckNotSeen:
            return .unknownOutcome(request.commandID)
        case .fail:
            return .failed(request.commandID, message: "send failed")
        }
    }

    public func stopSession(scope: ClientScope, request: SessionStopRequest) async -> CommandDispatchResponse {
        _ = scope
        return .succeeded(CommandSuccess(commandID: request.commandID))
    }

    public func mutateQueue(scope: ClientScope, request: QueueMutationRequest) async -> CommandDispatchResponse {
        guard let index = script.directory.sessions.firstIndex(where: { $0.id == request.sessionID && $0.hostID == scope.host }),
              var queue = script.directory.sessions[index].queue, queue.revision == request.revision else {
            return .failed(request.commandID, message: "Queue changed. Refresh and try again.")
        }
        switch request.mutation {
        case .update(let id, let text):
            guard let entry = queue.entries.firstIndex(where: { $0.id == id }) else { return .failed(request.commandID, message: "Message not found.") }
            queue.entries[entry].text = text
        case .remove(let id): queue.entries.removeAll { $0.id == id }
        case .clear: queue.entries.removeAll()
        case .sendNow:
            if script.directory.sessions[index].status == .running { queue.entries.removeAll() }
            else if !queue.entries.isEmpty { queue.entries.removeFirst() }
        }
        serial += 1
        queue.revision = "preview-queue-updated-\(serial)"
        script.directory.sessions[index].queue = queue
        return .succeeded(CommandSuccess(commandID: request.commandID, queue: queue))
    }

    public func queryCommand(scope: ClientScope, commandID: CommandID) async -> CommandStatusResponse {
        _ = scope
        switch script.commandBehavior {
        case .succeed:
            return .succeeded(CommandSuccess(commandID: commandID, session: created[commandID]))
        case .lostAckNotSeen:
            return .notSeen(commandID)
        case .lostAckStillUnknown:
            return .unknownOutcome(commandID)
        case .fail:
            return .failed(commandID, message: "failed")
        case .createSucceedsSendUnknown:
            if sendIDs.contains(commandID) { return .unknownOutcome(commandID) }
            return .succeeded(CommandSuccess(commandID: commandID, session: created[commandID]))
        }
    }

    /// A small fictional workspace for the Files browser.
    static let previewWorkspace: [String: [WorkspaceEntry]] = [
        "": [WorkspaceEntry(name: "Sources", reference: "Sources", isDirectory: true),
             WorkspaceEntry(name: "README.md", reference: "README.md", isDirectory: false)],
        "Sources": [WorkspaceEntry(name: "MooringLine.swift", reference: "Sources/MooringLine.swift", isDirectory: false)],
    ]
    static let previewFiles: [String: String] = [
        "README.md": "# Harbor\n\nFictional mooring monitor used in previews.\n",
        "Sources/MooringLine.swift": "struct MooringLine {\n    let tension: Double  // kN\n    var isSafe: Bool { tension < 95 }\n}\n",
    ]

    public func browseWorkspace(scope: ClientScope, sessionID: SessionID, directory: String, after: String?) async -> WorkspaceListingResponse {
        _ = (scope, sessionID, after)
        guard let entries = Self.previewWorkspace[directory] else { return .failed("No such folder.") }
        return .entries(entries, hasMore: false)
    }

    static let previewChanges: [ChangedFile] = [
        ChangedFile(path: "Sources/MooringLine.swift", kind: .updated, added: 3, removed: 1),
        ChangedFile(path: "Tests/MooringLineTests.swift", kind: .created, added: 9),
    ]
    static let previewDiffs: [String: String] = [
        "Sources/MooringLine.swift": """
            diff --git a/Sources/MooringLine.swift b/Sources/MooringLine.swift
            --- a/Sources/MooringLine.swift
            +++ b/Sources/MooringLine.swift
            @@ -1,4 +1,6 @@
             struct MooringLine {
                 let tension: Double  // kN
            -    var isSafe: Bool { tension < 95 }
            +    /// Rated load, with a 5 kN margin.
            +    static let limit = 95.0
            +    var isSafe: Bool { tension < Self.limit }
             }
            """,
        "Tests/MooringLineTests.swift": """
            --- /dev/null
            +++ b/Tests/MooringLineTests.swift
            @@ -0,0 +1,9 @@
            +import Testing
            +
            +struct MooringLineTests {
            +    @Test func belowTheLimitIsSafe() {
            +        #expect(MooringLine(tension: 90).isSafe)
            +        #expect(!MooringLine(tension: 95).isSafe)
            +    }
            +}
            +
            """,
    ]

    public func readChanges(scope: ClientScope, sessionID: SessionID, changeScope: ChangeScope) async -> ChangesResponse {
        _ = (scope, sessionID)
        return .files(changeScope == .lastTurn ? [Self.previewChanges[0]] : Self.previewChanges)
    }

    public func readDiff(scope: ClientScope, sessionID: SessionID, file: ChangedFile, changeScope: ChangeScope) async -> FileDiffResponse {
        _ = (scope, sessionID, changeScope)
        return .diff(Self.previewDiffs[file.path] ?? "")
    }

    public func previewFileReference(scope: ClientScope, sessionID: SessionID, reference: String) async -> FileReferencePreviewResponse {
        _ = (scope, sessionID)
        guard let text = Self.previewFiles[reference] else { return .failed("That file wasn't found in this conversation's repository.") }
        return .preview(name: (reference as NSString).lastPathComponent, data: Data(text.utf8))
    }

    public func respondToInteraction(scope: ClientScope, request: InteractionRespondRequest) async -> CommandDispatchResponse {
        _ = scope
        respondCount += 1
        if let failure = script.respondFailure {
            script.respondFailure = nil
            return .failed(request.commandID, message: failure)
        }
        return .succeeded(CommandSuccess(commandID: request.commandID))
    }

    public func setAutoTranslation(scope: ClientScope, request: TranslationAutoRequest) async -> TranslationCommandResponse {
        _ = scope
        var state = TranslationSessionState.unsupported
        state.supported = true
        state.enabled = request.enabled
        state.configured = true
        state.sendingLanguage = "en"
        state.readingLanguage = "es"
        state.revision = (request.expectedRevision ?? 0) + 1
        state.configRevision = 1
        return .state(state)
    }

    public func requestTranslation(scope: ClientScope, request: TranslationRequest) async -> TranslationCommandResponse {
        _ = scope
        translationRequestCount += 1
        if script.translationDelay > 0 { try? await Task.sleep(for: .seconds(script.translationDelay)) }
        if let failure = script.translationFailure { return .settled(request.requestID, record: nil, error: failure) }
        if script.translationUnknown { return .unknown(request.requestID) }
        let text = script.translatedText
        let record = TranslationReducer.verifiedRecord(
            id: PreviewFixtures.id("translation-receipt", TranslationRecordID.self),
            sourceID: request.sourceID,
            targetLanguage: "es",
            text: text,
            textLength: text.utf16.count,
            textSHA256: SHA256Hex.digest(Data(text.utf8)),
            sourceSHA256: SHA256Hex.digest(Data(request.text.utf8)),
            paged: false
        )
        return .settled(request.requestID, record: record, error: nil)
    }

    public func cancelTranslation(scope: ClientScope, request: TranslationCancelRequest) async -> TranslationCommandResponse {
        _ = scope
        return .cancelled(request.requestID)
    }

    public func pageTranslationText(scope: ClientScope, request: TranslationTextPageRequest) async -> TranslationTextPageResponse {
        _ = (scope, request)
        return .page(text: script.translationPageText, nextOffset: nil)
    }

    public func translationRequestStatus(scope: ClientScope, request: TranslationStatusRequest) async -> TranslationCommandResponse {
        _ = scope
        if script.translationUnknown { return .unknown(request.requestID) }
        return .failed("not seen")
    }

    public func uploadAttachment(scope: ClientScope, request: AttachmentUploadRequest) async -> AttachmentTransferResponse {
        _ = scope
        uploadCount += 1
        let sha = script.uploadSHA256Override ?? request.sha256
        return .uploaded(remoteID: PreviewFixtures.id("remote-file", AttachmentID.self), sha256: sha)
    }

    public func downloadAttachment(scope: ClientScope, request: AttachmentDownloadRequest) async -> AttachmentTransferResponse {
        _ = scope
        if script.downloadExpired { return .expired }
        let bytes = Data("hello".utf8)
        return .downloaded(sha256: request.sha256, bytes: bytes)
    }

    public func pageTranscript(scope: ClientScope, sessionID: SessionID, cursor: String?) async -> TranscriptPageResponse {
        _ = (scope, cursor)
        return TranscriptPageResponse(items: script.transcripts[sessionID] ?? script.transcript, cursor: nil, hasOlder: false)
    }

    public func listBots(scope: ClientScope) async -> BotListResponse {
        _ = scope
        guard let bots = script.bots else { return .unsupported }
        return .list(bots.directory)
    }

    public func readBot(scope: ClientScope, botID: BotID) async -> BotReadResponse {
        _ = scope
        guard let bots = script.bots else { return .unsupported }
        guard bots.directory.enabled else { return .denied }
        if let detail = bots.details[botID] { return .detail(detail) }
        guard let bot = bots.directory.bots.first(where: { $0.id == botID }) else { return .notFound }
        return .detail(BotDetail(bot: bot))
    }

    /// Answers the question: it leaves the bot's open questions, and the
    /// answer reaches the bot as the owner's words.
    public func answerBot(scope: ClientScope, request: BotAnswerRequest) async -> CommandDispatchResponse {
        _ = scope
        guard var detail = script.bots?.details[request.botID],
              detail.asks.contains(where: { $0.id == request.askID }) else {
            return .failed(request.commandID, message: "That question is no longer open.")
        }
        detail.asks.removeAll { $0.id == request.askID }
        serial += 1
        detail.pending.append(BotPendingMessage(id: "preview-answer-\(serial)", text: request.answer,
                                                createdAt: PreviewFixtures.instant, state: .sent))
        script.bots?.details[request.botID] = detail
        return .succeeded(CommandSuccess(commandID: request.commandID))
    }

    public func lookUpSession(scope: ClientScope, sessionID: SessionID) async -> SessionLookupResponse {
        _ = scope
        guard let session = script.directory.sessions.first(where: { $0.id == sessionID }) else { return .unavailable }
        return .session(session)
    }

    public func searchSessions(scope: ClientScope, query: String) async -> SearchResponse {
        _ = (scope, query)
        searchCount += 1
        return SearchResponse(supported: true, sessions: script.searchSessions)
    }

    private func confirmedHost() -> HostPairingResponse {
        .confirmed(
            script.directory.host,
            deviceID: PreviewFixtures.deviceID
        )
    }

    public func agentOptions(scope: ClientScope, request: AgentOptionsRequest) async -> AgentOptionsResponse {
        _ = scope
        return request.agentID == PreviewFixtures.agentID ? .options(PreviewDirectory.adaOptions) : .unavailable
    }

    /// Applies the change to the scripted record and bumps its revision, like
    /// the Host's `session.update` result.
    public func updateSession(scope: ClientScope, request: SessionUpdateRequest) async -> SessionUpdateResponse {
        _ = scope
        guard var record = updated[request.sessionID]
                ?? script.directory.sessions.first(where: { $0.id == request.sessionID })
                ?? created.values.first(where: { $0.id == request.sessionID }) else {
            return .rejected(message: "Unknown conversation")
        }
        guard record.revision == request.sessionRevision else { return .rejected(message: "Revision mismatch") }
        switch request.change {
        case .name(let name): record.title = name
        case .model(let model):
            record.model = model
            record.thinking = nil
        case .thinking(let thinking): record.thinking = thinking
        case .fast(let enabled): record.serviceTier = enabled ? "fast" : nil
        case .approvalMode(let mode): record.approvalMode = mode
        }
        serial += 1
        record.revision = "rev-update-\(serial)"
        updated[request.sessionID] = record
        return .updated(record)
    }

    private func createdSession(_ request: SessionCreateRequest) -> SessionRecord {
        if let existing = created[request.commandID] { return existing }
        serial += 1
        var record = SessionRecord(
            id: PreviewFixtures.id("session-created-\(serial)", SessionID.self),
            hostID: script.directory.host.id,
            title: request.name ?? "New conversation",
            revision: "rev-new",
            taskID: request.taskID,
            workspaceID: request.workspaceID,
            agentID: request.agentID,
            agentName: "Ada",
            pluginID: "ada.plugin",
            status: .new,
            lastActivityAt: PreviewFixtures.instant,
            activityIsMessageOrExecution: true,
            updatedAt: PreviewFixtures.instant
        )
        record.model = request.model
        record.thinking = request.thinking
        record.serviceTier = request.serviceTier
        created[request.commandID] = record
        return record
    }
}

import Foundation
import Testing
@testable import GianCore

private func phaseKind(_ phase: SendPhase) -> String {
    switch phase {
    case .idle: return "idle"
    case .creating: return "creating"
    case .awaitingTranslation: return "awaiting"
    case .sending: return "sending"
    case .uncertain: return "uncertain"
    case .failed: return "failed"
    case .succeeded: return "succeeded"
    }
}

@MainActor
struct ContractTests {
    @Test func serverAddressAndEnrollmentTokenConnectWithoutAnyAccount() async throws {
        #expect(GianCore.contractRevision == "0.1.0-contract.3")
        #expect(RemoteBaseline.inspectedCommit == "0c0f2f5c92bc70f78269b105e4e0b98cf99770d0")
        #expect(RemoteBaseline.serverIdentityProofType == "gian.remote.server_identity/1")
        #expect(KnownWireFeature.conversationTranslation.rawValue == "wire.conversation_translation")

        let (store, _, _) = makeHarness()
        #expect(store.state.phase == .signedOut)
        #expect(await store.dispatch(.setServerAddress("http://remote.example.test")) == .rejected(.invalidServerAddress))
        #expect(await store.dispatch(.setServerAddress("https://user:pass@remote.example.test")) == .rejected(.invalidServerAddress))
        #expect(await store.dispatch(.setServerAddress("https://remote.example.test/pair")) == .rejected(.invalidServerAddress))
        #expect(ServerAddress(parsing: "https://remote.example.test/")?.absoluteString == "https://remote.example.test")
        #expect(ServerAddress(parsing: "https://remote.example.test:8443")?.origin.port == 8443)

        // A first connection needs the Server's enrollment token.
        #expect(await store.dispatch(.setServerAddress(PreviewFixtures.server)) == .applied)
        #expect(store.state.phase == .serverEntered)
        #expect(store.state.account.status == .error)
        #expect(store.state.account.failure == "Enter the enrollment token from the server's enrollment page.")

        // One step: the Server proves its identity and admits this app, then Host pairing.
        #expect(await store.dispatch(.setServerAddress(PreviewFixtures.server, enrollmentToken: PreviewFixtures.enrollmentToken)) == .applied)
        #expect(store.state.server?.absoluteString == "https://remote.example.test")
        #expect(store.state.phase == .awaitingHostPairing)
        #expect(store.state.account.status == .signedIn)
        #expect(store.state.account.accountID == PreviewFixtures.account)
        #expect(storedLabels(of: store.state.account) == Set(["status", "accountID", "installationID", "failure"]))
    }

    @Test func aChangedServerIdentityStopsSetupUntilForgotten() async {
        var script = PreviewScript.legacyContract
        script.serverIdentity = .changed
        let (store, service, _) = makeHarness(script: script)
        #expect(await store.dispatch(.setServerAddress(PreviewFixtures.server, enrollmentToken: PreviewFixtures.enrollmentToken))
            == .rejected(.serverIdentityChanged))
        #expect(store.state.phase == .serverEntered)
        #expect(store.state.account.status == .serverIdentityChanged)
        #expect(store.state.account.accountID == nil)
        #expect(await store.dispatch(.beginHostPairingFromQR(PreviewFixtures.qr)) == .rejected(.notAuthorized))

        service.script.serverIdentity = .verified
        #expect(await store.dispatch(.forgetServerIdentity(enrollmentToken: PreviewFixtures.enrollmentToken)) == .applied)
        #expect(store.state.phase == .awaitingHostPairing)
    }

    @Test func unreachableServerDoesNotUsePreviewFixtures() async {
        let store = GianClientStore(
            service: RejectingService(),
            clock: ManualGianClock(instant: PreviewFixtures.instant),
            ids: SequenceIDGenerator(),
            storage: InMemoryGianStorage()
        )
        #expect((await store.dispatch(.setServerAddress(PreviewFixtures.server))).isApplied)
        #expect(store.state.phase == .serverEntered)
        #expect(store.state.account.status == .error)
        #expect(store.state.account.failure == "unreachable")
        #expect(store.state.directory.tasks.isEmpty)
        #expect(store.state.directory.repos.isEmpty)
        #expect(store.state.hosts.isEmpty)
    }

    @Test func oneTimeCodesPairWithoutTheHyphen() async throws {
        let service = ControlledService()
        let clock = ManualGianClock(instant: PreviewFixtures.instant)
        let store = GianClientStore(service: service, clock: clock, ids: SequenceIDGenerator(), storage: InMemoryGianStorage())
        try await authenticate(store, clock: clock)
        #expect(await store.dispatch(.beginHostPairingWithCode("7K3M")) == .rejected(.pairingQRInvalid))
        #expect(store.state.pairingOutcome == .invalidCode)
        #expect(service.claimInvitations.isEmpty)
        #expect(await store.dispatch(.beginHostPairingWithCode("7k3mq9tx")) == .applied)
        #expect(service.claimInvitations == [.code("7K3M-Q9TX")])
        #expect(store.state.phase == .ready)
    }

    @Test func qrPairsGrantNonceOnly() async throws {
        let (store, _, clock) = makeHarness()
        try await authenticate(store, clock: clock)
        let mismatch = "https://other.example.test/pair#nonce=abcdefghijklmnop"
        #expect(await store.dispatch(.beginHostPairingFromQR(mismatch)) == .rejected(.pairingServerMismatch))
        let password = "https://remote.example.test/pair?password=no&nonce=abcdefghijklmnop"
        #expect(await store.dispatch(.beginHostPairingFromQR(password)) == .rejected(.pairingQRInvalid))
        let both = "https://remote.example.test/pair?nonce=abcdefghijklmnop#nonce=abcdefghijklmnop"
        #expect(await store.dispatch(.beginHostPairingFromQR(both)) == .rejected(.pairingQRInvalid))
        #expect(store.state.phase == .awaitingHostPairing)
        #expect(store.state.pendingPairing == nil)
        #expect((await store.dispatch(.beginHostPairingFromQR(PreviewFixtures.qr))).isApplied)
        #expect(store.state.phase == .ready)
        #expect(store.state.hosts.contains { $0.id == PreviewFixtures.hostID })
    }

    @Test func pendingPairingDoesNotInventDirectory() async throws {
        var script = PreviewScript.legacyContract
        script.confirmation = .onRefresh
        let (store, _, clock) = makeHarness(script: script)
        try await authenticate(store, clock: clock)
        #expect((await store.dispatch(.beginHostPairingFromQR(PreviewFixtures.qr))).isApplied)
        #expect(store.state.phase == .awaitingHostPairing)
        #expect(store.state.pendingPairing != nil)
        #expect(store.state.directory.tasks.isEmpty)
        #expect((await store.dispatch(.refreshHostPairing)).isApplied)
        #expect(store.state.phase == .ready)
        #expect(store.state.directory.tasks.contains { $0.title == "Paint the harbor" })
    }

    @Test func legacyDirectoryHidesReposAndSearch() async throws {
        let (store, service, clock) = makeHarness()
        _ = try await signIn(store, clock: clock)
        // `.done` is an idle conversation whose last turn finished, not a
        // completed one; a legacy Host has no completed_at to hide it by.
        #expect(store.state.directory.tasks.contains { section in
            section.title == "Paint the harbor" && section.conversations.contains { $0.title == "Mooring notes" }
        })
        #expect(store.state.directory.repos.isEmpty)
        #expect(store.state.directory.reposSupport == .unsupported(.reposDirectory))
        #expect(store.state.directory.searchSupport == .unsupported(.olderSearch))
        #expect(store.state.directory.legacyLimitations.map(\.surface).contains(.tasklessFirstSend))
        #expect((await store.dispatch(.selectDirectoryView(.repos))).isApplied)
        #expect(store.state.navigation.directoryView == .repos)
        #expect(await store.dispatch(.search("Old log")) == .rejected(.legacySearchUnsupported))
        #expect(service.searchCount == 0)
    }

    @Test func fullDirectoryKeepsRecentReposAndOlderSearch() async throws {
        let (store, service, clock) = makeHarness(script: .fullDirectory)
        _ = try await signIn(store, clock: clock)
        let repos = Set(store.state.directory.repos.map(\.title))
        #expect(repos.contains("Mooring notes"))
        #expect(repos.contains("Night watch"))
        #expect(repos.contains("Unassigned"))
        #expect(!repos.contains("Old quiet"))
        #expect(!repos.contains("Only viewed"))
        #expect(!repos.contains("Archived log"))
        #expect(store.state.directory.tasks.map(\.title) == ["Paint the harbor"])
        let taskTitles = Set(store.state.directory.tasks.flatMap { $0.conversations.map(\.title) })
        #expect(!taskTitles.contains("Unassigned"))
        #expect((await store.dispatch(.search("Old log"))).isApplied)
        #expect(service.searchCount == 1)
        #expect(store.state.directory.searchResults.map(\.title) == ["Old log"])
    }

    @Test func draftsSurviveNavigationLogoutAndStayScoped() async throws {
        var script = PreviewScript.legacyContract
        script.directory.sessions[0].status = .new
        let (store, service, clock) = makeHarness(script: script)
        _ = try await signIn(store, clock: clock)
        #expect((await store.dispatch(.openNewChat)).isApplied)
        #expect((await store.dispatch(.editDraftText("harbor draft"))).isApplied)
        #expect((await store.dispatch(.openSettings)).isApplied)
        #expect(store.state.navigation.settingsOpen)
        #expect(store.state.composer.draft.text == "harbor draft")
        #expect((await store.dispatch(.closeSettings)).isApplied)
        #expect((await store.dispatch(.selectConversation(PreviewFixtures.sessionID))).isApplied)
        #expect(store.state.composer.draft.text != "harbor draft")
        #expect((await store.dispatch(.openNewChat)).isApplied)
        #expect(store.state.composer.draft.text == "harbor draft")

        let server = try #require(ServerAddress(parsing: PreviewFixtures.server))
        let original = ClientScope(server: server, account: PreviewFixtures.account, host: PreviewFixtures.hostID)
        #expect((await store.dispatch(.logout)).isApplied)
        #expect(store.state.phase == .signedOut)
        #expect(store.state.drafts.isEmpty)
        try store.memory.load(original)
        #expect(store.memory.bundle(for: original).drafts.contains { $0.text == "harbor draft" })

        _ = try await signIn(store, clock: clock)
        #expect(store.state.composer.draft.text == "harbor draft")

        #expect((await store.dispatch(.logout)).isApplied)
        service.script.refreshBehavior = .fail
        let failedRefresh = try await signIn(store, clock: clock)
        #expect(failedRefresh == .rejected(.notFound))
        #expect(store.state.phase == .ready)
        #expect(store.state.composer.draft.text == "harbor draft")
        #expect(store.state.directory.tasks.contains { section in
            section.conversations.contains { $0.title == "Mooring notes" }
        })

        #expect((await store.dispatch(.logout)).isApplied)
        service.script.account = AccountIdentity(
            account: PreviewFixtures.otherAccount,
            installationID: PreviewFixtures.id("install-2", InstallationID.self)
        )
        _ = try await signIn(store, clock: clock)
        #expect(store.state.account.accountID == PreviewFixtures.otherAccount)
        #expect(store.state.composer.draft.text != "harbor draft")
        let other = ClientScope(server: server, account: PreviewFixtures.otherAccount, host: PreviewFixtures.hostID)
        try store.memory.load(original)
        #expect(store.memory.bundle(for: original).drafts.contains { $0.text == "harbor draft" })
        #expect(!store.memory.bundle(for: other).drafts.contains { $0.text == "harbor draft" })
        #expect(!store.state.drafts.contains { $0.text == "harbor draft" })
    }

    @Test func offlineSendKeepsTheDraft() async throws {
        let (store, service, clock) = makeHarness()
        _ = try await signIn(store, clock: clock)
        await prepareComposer(store)
        #expect((await store.dispatch(.noteLocalConnectivity(.unavailable))).isApplied)
        #expect(await store.dispatch(.send) == .rejected(.offlineDraftRetained))
        #expect(service.createCount == 0)
        #expect(service.sendCount == 0)
        #expect(store.state.composer.draft.text == "Check the line")
    }

    @Test func firstSendUsesIndependentCreateAndSendIDs() async throws {
        let (store, service, clock) = makeHarness()
        _ = try await signIn(store, clock: clock)
        await prepareComposer(store)
        #expect((await store.dispatch(.send)).isApplied)
        #expect(phaseKind(store.state.composer.send) == "succeeded")
        let intent = try #require(store.state.composer.send.intent)
        let creationID = try #require(intent.creationID)
        let sendID = try #require(intent.sendID)
        #expect(creationID != sendID)
        #expect(isUUIDv7(creationID.rawValue))
        #expect(isUUIDv7(sendID.rawValue))
        #expect(intent.createDispatched)
        #expect(intent.sendDispatched)
        #expect(service.createCount == 1)
        #expect(service.sendCount == 1)
        #expect(store.state.composer.draft.text.isEmpty)
    }

    @Test func legacyHostRejectsTasklessCreateAndEmptyCatalog() async throws {
        let (store, service, clock) = makeHarness()
        _ = try await signIn(store, clock: clock)
        await prepareComposer(store, task: false)
        #expect(await store.dispatch(.send) == .rejected(.legacyTasklessCreateUnsupported))
        #expect(service.createCount == 0)
        #expect(store.state.composer.notice == .legacyTaskRequired)

        service.script.directory.catalogRevision = ""
        #expect((await store.dispatch(.refreshDirectory)).isApplied)
        #expect(store.state.catalogRevision.isEmpty)
        await prepareComposer(store)
        #expect(await store.dispatch(.send) == .rejected(.missingCatalog))
        #expect(service.createCount == 0)
    }

    @Test func notSeenDoesNotAuthorizeAnotherCreateIdentity() async throws {
        let (store, service, clock) = makeHarness()
        service.script.commandBehavior = .lostAckNotSeen
        _ = try await signIn(store, clock: clock)
        await prepareComposer(store)
        #expect((await store.dispatch(.send)).isApplied)
        #expect(phaseKind(store.state.composer.send) == "uncertain")
        #expect(service.createCount == 1)
        #expect(service.sendCount == 0)
        let firstCreation = try #require(store.state.composer.send.intent?.creationID)
        #expect(await store.dispatch(.send) == .rejected(.uncertainOutcome))
        #expect(service.createCount == 1)

        #expect((await store.dispatch(.recoverUncertainOperation)).isApplied)
        #expect(phaseKind(store.state.composer.send) == "uncertain")
        #expect(store.state.composer.send.intent?.creationID == firstCreation)
        #expect(store.state.composer.draft.text == "Check the line")

        #expect(await store.dispatch(.send) == .rejected(.uncertainOutcome))
        #expect(service.createCount == 1)
        #expect(service.sendCount == 0)
        #expect(store.state.composer.send.intent?.creationID == firstCreation)
    }

    @Test func unknownCreateAndUnknownSendAreNotRetried() async throws {
        let (store, service, clock) = makeHarness()
        service.script.commandBehavior = .lostAckStillUnknown
        _ = try await signIn(store, clock: clock)
        await prepareComposer(store)
        #expect((await store.dispatch(.send)).isApplied)
        #expect((await store.dispatch(.recoverUncertainOperation)).isApplied)
        #expect(phaseKind(store.state.composer.send) == "uncertain")
        #expect(await store.dispatch(.send) == .rejected(.uncertainOutcome))
        #expect(service.createCount == 1)
        #expect(service.sendCount == 0)
        #expect(store.state.composer.draft.text == "Check the line")

        let again = makeHarness()
        again.1.script.commandBehavior = .createSucceedsSendUnknown
        _ = try await signIn(again.0, clock: again.2)
        await prepareComposer(again.0)
        #expect((await again.0.dispatch(.send)).isApplied)
        #expect(again.1.createCount == 1)
        #expect(again.1.sendCount == 1)
        #expect(again.0.state.composer.send.intent?.stage == .send)
        #expect(phaseKind(again.0.state.composer.send) == "uncertain")
        #expect((await again.0.dispatch(.recoverUncertainOperation)).isApplied)
        #expect(phaseKind(again.0.state.composer.send) == "uncertain")
        #expect(again.1.createCount == 1)
        #expect(again.1.sendCount == 1)
    }

    @Test func interactionResponsesUseHostActionIDs() async throws {
        let (store, service, clock) = makeHarness()
        _ = try await signIn(store, clock: clock)
        let missing = try #require(ActionID(rawValue: "action-nope"))
        #expect(await store.dispatch(.respondToInteraction(PreviewFixtures.interactionID, actionID: missing, values: [:])) == .rejected(.unknownActionID))
        #expect(await store.dispatch(.respondToInteraction(
            PreviewFixtures.interactionID,
            actionID: PreviewFixtures.actionID,
            values: ["extra": .text("no")]
        )) == .rejected(.unknownInputID))
        #expect(service.respondCount == 0)
    }

    @Test func renamingTheOpenConversationKeepsTheHostsTitle() async throws {
        let (store, _, clock) = makeHarness()
        _ = try await signIn(store, clock: clock)
        #expect((await store.dispatch(.selectConversation(PreviewFixtures.sessionID))).isApplied)
        #expect((await store.dispatch(.renameConversation("  Night shift notes  "))).isApplied)
        #expect(store.state.conversation?.session.title == "Night shift notes")
        #expect(await store.dispatch(.renameConversation("   ")) == .rejected(.emptyDraft))
    }

    @Test func theWorkspaceIsBrowsedThroughTheOpenConversation() async throws {
        let (store, _, clock) = makeHarness()
        _ = try await signIn(store, clock: clock)
        #expect(await store.browseWorkspace(directory: "") == .failed("Open the conversation first."))
        #expect((await store.dispatch(.selectConversation(PreviewFixtures.sessionID))).isApplied)
        guard case .entries(let root, let more) = await store.browseWorkspace(directory: "") else { Issue.record("no listing"); return }
        #expect(root.map(\.name) == ["Sources", "README.md"])
        #expect(root.first?.isDirectory == true)
        #expect(!more)
        guard case .preview(let name, let data) = await store.previewFileReference("Sources/MooringLine.swift") else {
            Issue.record("no preview"); return
        }
        #expect(name == "MooringLine.swift")
        #expect(String(decoding: data, as: UTF8.self).contains("struct MooringLine"))
    }

    /// A failed answer used to be final ("The response failed to send").
    @Test func aFailedAnswerKeepsItsReasonAndCanBeSentAgain() async throws {
        let (store, service, clock) = makeHarness()
        _ = try await signIn(store, clock: clock)
        #expect((await store.dispatch(.selectConversation(PreviewFixtures.sessionID))).isApplied)
        service.script.respondFailure = "The Host refused it."
        #expect((await store.dispatch(.respondToInteraction(PreviewFixtures.interactionID, actionID: PreviewFixtures.actionID, values: [:]))).isApplied)
        let failed = try #require(store.state.interactions.first { $0.id == PreviewFixtures.interactionID })
        #expect(failed.phase == .failed)
        #expect(failed.failureMessage == "The Host refused it.")
        #expect((await store.dispatch(.respondToInteraction(PreviewFixtures.interactionID, actionID: PreviewFixtures.actionID, values: [:]))).isApplied)
        let answered = try #require(store.state.interactions.first { $0.id == PreviewFixtures.interactionID })
        #expect(answered.phase == .resolvedHere)
        #expect(answered.failureMessage == nil)
        #expect(service.respondCount == 2)
    }

    @Test func unconfiguredTranslationBlocksSend() async throws {
        let (store, service, clock) = makeHarness()
        _ = try await signIn(store, clock: clock)
        #expect((await store.dispatch(.selectConversation(PreviewFixtures.sessionID))).isApplied)
        var translation = TranslationSessionState.unsupported
        translation.supported = true
        translation.enabled = true
        translation.configured = false
        translation.revision = 1
        translation.configRevision = 1
        let ingested = store.ingest(InboundEnvelope(
            scope: try clientScope(store),
            event: .translation(
                sessionID: PreviewFixtures.sessionID,
                update: .state(translation, authoritativeBaseline: true)
            )
        ))
        #expect(ingested.isApplied)
        #expect((await store.dispatch(.editDraftText("Translate this"))).isApplied)
        #expect(await store.dispatch(.send) == .rejected(.translationNotConfigured))
        #expect(store.state.composer.notice == .translationNeedsChoice)
        #expect(service.sendCount == 0)
        #expect(service.translationRequestCount == 0)
        #expect(service.createCount == 0)
        #expect(store.state.composer.draft.text == "Translate this")
    }

    @Test func canonicalGapsAndGenerationAreNotApplied() async throws {
        var script = PreviewScript.legacyContract
        script.directory.sessions[0].status = .new
        let (store, _, clock) = makeHarness(script: script)
        _ = try await signIn(store, clock: clock)
        let scope = try clientScope(store)
        var shifted = try #require(store.sessions.first { $0.id == PreviewFixtures.sessionID })
        shifted.title = "Shifted title"
        let skipped = store.ingest(InboundEnvelope(
            scope: scope,
            event: .canonical(sequence: 6, generation: PreviewFixtures.generationID, body: .session(shifted))
        ))
        #expect(skipped.isApplied)
        #expect(store.state.sync.needsSnapshot)
        #expect(store.state.sync.reason == .gapEvicted)
        #expect(store.state.sync.cursor?.eventSequence == 4)
        #expect(conversationTitles(store).contains("Mooring notes"))
        #expect(!conversationTitles(store).contains("Shifted title"))

        shifted.title = "Late title"
        _ = store.ingest(InboundEnvelope(
            scope: scope,
            event: .canonical(sequence: 5, generation: PreviewFixtures.generationID, body: .session(shifted))
        ))
        #expect(store.state.sync.needsSnapshot)
        #expect(!conversationTitles(store).contains("Late title"))

        let ordered = makeHarness(script: script)
        _ = try await signIn(ordered.0, clock: ordered.2)
        let orderedScope = try clientScope(ordered.0)
        var applied = try #require(ordered.0.sessions.first { $0.id == PreviewFixtures.sessionID })
        applied.title = "Applied title"
        _ = ordered.0.ingest(InboundEnvelope(
            scope: orderedScope,
            event: .canonical(sequence: 5, generation: PreviewFixtures.generationID, body: .session(applied))
        ))
        #expect(ordered.0.state.sync.cursor?.eventSequence == 5)
        #expect(!ordered.0.state.sync.needsSnapshot)
        #expect(conversationTitles(ordered.0).contains("Applied title"))
        applied.title = "Duplicate title"
        _ = ordered.0.ingest(InboundEnvelope(
            scope: orderedScope,
            event: .canonical(sequence: 5, generation: PreviewFixtures.generationID, body: .session(applied))
        ))
        #expect(ordered.0.state.sync.needsSnapshot)
        #expect(ordered.0.state.sync.reason == .gapEvicted)
        #expect(conversationTitles(ordered.0).contains("Applied title"))
        #expect(!conversationTitles(ordered.0).contains("Duplicate title"))

        let restarted = makeHarness(script: script)
        _ = try await signIn(restarted.0, clock: restarted.2)
        var renamed = try #require(restarted.0.sessions.first { $0.id == PreviewFixtures.sessionID })
        renamed.title = "Other generation"
        let generation = try #require(HostGenerationID(rawValue: "generation-2"))
        _ = restarted.0.ingest(InboundEnvelope(
            scope: try clientScope(restarted.0),
            event: .canonical(sequence: 5, generation: generation, body: .session(renamed))
        ))
        #expect(restarted.0.state.sync.reason == .generationChanged)
        #expect(restarted.0.state.sync.cursor?.eventSequence == 4)
        #expect(!conversationTitles(restarted.0).contains("Other generation"))
        renamed.title = "After restart"
        _ = restarted.0.ingest(InboundEnvelope(
            scope: try clientScope(restarted.0),
            event: .canonical(sequence: 5, generation: PreviewFixtures.generationID, body: .session(renamed))
        ))
        #expect(!conversationTitles(restarted.0).contains("After restart"))

        var outsider = scope
        outsider.host = try #require(HostID(rawValue: "host-other"))
        let foreign = store.ingest(InboundEnvelope(
            scope: outsider,
            event: .canonical(sequence: 5, generation: PreviewFixtures.generationID, body: .session(shifted))
        ))
        #expect(foreign == .rejected(.scopeMismatch))
    }

    @Test func sessionUpdatesKeepAttentionUntilAttentionClearsIt() async throws {
        let (store, _, clock) = makeHarness()
        _ = try await signIn(store, clock: clock)
        let scope = try clientScope(store)
        let id = PreviewFixtures.sessionID
        func attention() -> AttentionKind? { store.sessions.first { $0.id == id }?.attention }
        func apply(_ patch: CanonicalStatePatch, _ revision: String) throws {
            let cursor = try #require(store.state.sync.cursor)
            #expect(store.applyStatePatch(sequence: cursor.eventSequence + 1, generation: cursor.hostGeneration,
                                          baseRevision: cursor.revision, revision: revision, patch: patch).isApplied)
        }
        var waiting = CanonicalStatePatch(); waiting.attention = [id: .interaction]
        try apply(waiting, "attention-set")
        #expect(attention() == .interaction)

        // A sessions patch and a session.updated event carry the record only.
        var renamed = try #require(store.sessions.first { $0.id == id })
        renamed.attention = nil
        renamed.title = "Renamed"
        var update = CanonicalStatePatch(); update.sessions = [renamed]
        try apply(update, "session-renamed")
        #expect(attention() == .interaction)
        renamed.title = "Renamed again"
        let cursor = try #require(store.state.sync.cursor)
        #expect(store.ingest(InboundEnvelope(scope: scope, event: .canonical(sequence: cursor.eventSequence + 1,
            generation: cursor.hostGeneration, body: .session(renamed)))).isApplied)
        #expect(store.sessions.first { $0.id == id }?.title == "Renamed again")
        #expect(attention() == .interaction)
        #expect(store.state.directory.tasks.flatMap(\.conversations).first { $0.id == id }?.attention == .interaction)

        var cleared = CanonicalStatePatch(); cleared.attention = [:]
        try apply(cleared, "attention-cleared")
        #expect(attention() == nil)
    }

    @Test func openingBannerNavigatesToItsOwnConversation() async throws {
        let (store, _, clock) = makeHarness()
        _ = try await signIn(store, clock: clock)
        let first = makeSession(id: "banner-first", title: "First conversation", taskID: nil, status: .running)
        let second = makeSession(id: "banner-second", title: "Second conversation", taskID: nil, status: .running)
        store.sessions.append(contentsOf: [first, second])
        store.reproject()
        _ = await store.dispatch(.selectConversation(PreviewFixtures.sessionID))
        _ = await store.dispatch(.editDraftText("Unsent fictional draft"))

        for session in [first, second] {
            var done = session; done.status = .done
            try applyEvent(store, .session(done))
        }
        let firstBanner = try #require(store.state.banners.first { $0.sessionID == first.id })
        #expect((await store.dispatch(.openBanner(firstBanner.id))).isApplied)
        #expect(store.state.navigation.destination == .conversation(first.id))
        #expect(store.state.conversation?.session.id == first.id)
        #expect(store.state.banners.contains { $0.sessionID == second.id })

        _ = await store.dispatch(.selectConversation(PreviewFixtures.sessionID))
        #expect(store.state.composer.draft.text == "Unsent fictional draft")
    }

    @Test func conversationsNotifyWhenTheyCompleteWaitOrFail() async throws {
        let (store, _, clock) = makeHarness()
        _ = try await signIn(store, clock: clock)
        let running = makeSession(id: "notify-running", title: "Running chat", taskID: nil, status: .running)
        let other = makeSession(id: "notify-other", title: "Other chat", taskID: nil, status: .running)
        store.sessions.append(contentsOf: [running, other])
        store.reproject()
        #expect((await store.dispatch(.openNewChat)).isApplied)
        #expect(store.state.banners.isEmpty, "states already so when first seen are not news")

        // Transcript activity never notifies.
        let scope = try clientScope(store)
        #expect(store.ingest(InboundEnvelope(scope: scope, event: .transcript(
            sessionID: running.id, item: transcriptItem(id: "activity", turn: 3, text: "Working on it"))) ).isApplied)
        #expect(store.state.banners.isEmpty)

        // The Agent waits on the user: an approval.
        let approval = InteractionRecord(
            id: PreviewFixtures.id("approval-1", InteractionID.self), revision: "1", sessionID: running.id,
            turnID: PreviewFixtures.id("turn-3", TurnID.self), kind: .approval, title: "Run tests?", detail: "",
            risk: .low, actions: [], phase: .pending)
        try applyEvent(store, .interaction(approval))
        #expect(store.state.banners.map(\.kind) == [.waiting])
        #expect(store.state.banners.first?.summary == "Approval needed")
        #expect(store.state.banners.first?.title == "Running chat")

        // Answered elsewhere: the waiting notification is withdrawn.
        var answered = approval; answered.phase = .resolvedElsewhere
        try applyEvent(store, .interaction(answered))
        #expect(store.state.banners.isEmpty)

        // The turn completes; the conversation's newest event replaces its earlier one.
        var done = running; done.status = .done
        try applyEvent(store, .session(done))
        #expect(store.state.banners.map(\.kind) == [.completed])
        #expect(store.state.banners.first?.summary == "Turn complete")
        try applyEvent(store, .attention(sessionID: running.id, kind: .failed))
        #expect(store.state.banners.map(\.kind) == [.failed])
        #expect(store.state.banners.first?.summary == "Turn failed")

        // Another conversation queues after it.
        try applyEvent(store, .attention(sessionID: other.id, kind: .interaction))
        #expect(store.state.banners.map(\.sessionID) == [running.id, other.id])

        // Never for the conversation on screen, nor in the background.
        _ = await store.dispatch(.selectConversation(other.id))
        #expect(!store.state.banners.contains { $0.sessionID == other.id }, "opening a conversation clears its own")
        try applyEvent(store, .attention(sessionID: other.id, kind: .failed))
        #expect(!store.state.banners.contains { $0.sessionID == other.id })
        #expect((await store.dispatch(.openNewChat)).isApplied)
        #expect((await store.dispatch(.setForeground(.background))).isApplied)
        try applyEvent(store, .attention(sessionID: other.id, kind: .running))
        try applyEvent(store, .attention(sessionID: other.id, kind: .completed))
        #expect(!store.state.banners.contains { $0.sessionID == other.id })
    }

    @Test func completingWithoutHavingWorkedIsNotNews() {
        #expect(ConversationAlerts.announcement(from: .working, to: .completed) == .completed)
        #expect(ConversationAlerts.announcement(from: .waiting, to: .completed) == .completed)
        #expect(ConversationAlerts.announcement(from: .idle, to: .completed) == nil)
        #expect(ConversationAlerts.announcement(from: nil, to: .waiting) == nil)
        #expect(ConversationAlerts.announcement(from: .completed, to: .working) == nil)
        #expect(ConversationAlerts.announcement(from: .working, to: .failed) == .failed)
    }

    private func applyEvent(_ store: GianClientStore, _ body: CanonicalBody) throws {
        let cursor = try #require(store.state.sync.cursor)
        #expect(store.ingest(InboundEnvelope(scope: try clientScope(store), event: .canonical(
            sequence: cursor.eventSequence + 1, generation: cursor.hostGeneration, body: body))).isApplied)
    }

    @Test func attachmentsKeepIntegrityAndDraftBytes() async throws {
        let (store, _, clock) = makeHarness()
        _ = try await signIn(store, clock: clock)
        #expect(await store.dispatch(.addDraftAttachment(AttachmentDraftInput(filename: "empty.txt", mime: "text/plain", bytes: Data()))) == .rejected(.attachmentRejected))
        #expect((await store.dispatch(.selectConversation(PreviewFixtures.sessionID))).isApplied)
        #expect(store.state.conversation?.items.isEmpty == false)
        #expect((await store.dispatch(.openNewChat)).isApplied)
        #expect((await store.dispatch(.editDraftText("keep me"))).isApplied)
        let added = await store.dispatch(.addDraftAttachment(
            AttachmentDraftInput(filename: "hello.txt", mime: "text/plain", bytes: Data("hello".utf8))
        ))
        #expect(added.isApplied)
        let id = try #require(store.state.composer.draft.attachments.first?.id)
        #expect(store.state.composer.draft.attachments.first?.state == .uploaded)
        #expect((await store.dispatch(.downloadAttachment(id))).isApplied)
        #expect(store.state.composer.draft.attachments.first?.state == .cached)
        #expect((await store.dispatch(.clearAttachmentCache)).isApplied)
        #expect(store.state.composer.draft.text == "keep me")
        #expect(store.state.composer.draft.attachments.first?.state == .uploaded)
        let scope = try dataScope(store)
        #expect(store.memory.bundle(for: scope).draftBytes[id] == Data("hello".utf8))
        #expect(store.memory.bundle(for: scope).downloads[id] == nil)
        #expect(!(store.memory.bundle(for: scope).transcripts[PreviewFixtures.sessionID] ?? []).isEmpty)
        #expect(store.state.conversation?.items.isEmpty == false)

        let mismatched = makeHarness()
        mismatched.1.script.uploadSHA256Override = String(repeating: "ab", count: 32)
        _ = try await signIn(mismatched.0, clock: mismatched.2)
        #expect((await mismatched.0.dispatch(.openNewChat)).isApplied)
        #expect((await mismatched.0.dispatch(.editDraftText("keep me"))).isApplied)
        #expect((await mismatched.0.dispatch(.addDraftAttachment(
            AttachmentDraftInput(filename: "hello.txt", mime: "text/plain", bytes: Data("hello".utf8))
        ))).isApplied)
        #expect(mismatched.0.state.composer.draft.attachments.first?.state == .hashMismatch)
        #expect(mismatched.1.uploadCount == 1)
        let localID = try #require(mismatched.0.state.composer.draft.attachments.first?.id)
        #expect((await mismatched.0.dispatch(.clearAttachmentCache)).isApplied)
        #expect(mismatched.0.state.composer.draft.text == "keep me")
        #expect(mismatched.0.memory.bundle(for: try dataScope(mismatched.0)).draftBytes[localID] == Data("hello".utf8))

        let lied = makeHarness()
        _ = try await signIn(lied.0, clock: lied.2)
        #expect((await lied.0.dispatch(.openNewChat)).isApplied)
        #expect((await lied.0.dispatch(.addDraftAttachment(
            AttachmentDraftInput(filename: "note.txt", mime: "text/plain", bytes: Data("note".utf8))
        ))).isApplied)
        #expect(lied.0.state.composer.draft.attachments.first?.state == .uploaded)
        let noteID = try #require(lied.0.state.composer.draft.attachments.first?.id)
        #expect((await lied.0.dispatch(.downloadAttachment(noteID))).isApplied)
        #expect(lied.0.state.composer.draft.attachments.first?.state == .hashMismatch)
    }
}

@MainActor
private func conversationTitles(_ store: GianClientStore) -> Set<String> {
    Set(store.state.directory.tasks.flatMap { $0.conversations.map(\.title) })
}

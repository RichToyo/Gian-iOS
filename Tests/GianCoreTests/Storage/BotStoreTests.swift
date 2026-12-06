import Foundation
import Testing
@testable import GianCore

@MainActor
struct BotStoreTests {
    private func readyStore(script: PreviewScript = PreviewScript.fullDirectory.withBots(),
                            storage: InMemoryGianStorage = InMemoryGianStorage()) async throws
        -> (GianClientStore, PreviewGianClientService) {
        let service = PreviewGianClientService(script: script)
        let store = GianClientStore(service: service, clock: ManualGianClock(instant: PreviewFixtures.instant),
                                    ids: SequenceIDGenerator(), storage: storage)
        _ = try await signIn(store, clock: ManualGianClock(instant: PreviewFixtures.instant))
        return (store, service)
    }

    @Test func aSnapshotReadsTheBotsAndAHostWithoutThemShowsNone() async throws {
        let (store, _) = try await readyStore()
        #expect(store.state.bots.support == .enabled)
        #expect(store.state.bots.revision == "bots-r1")
        #expect(store.state.bots.visible.map(\.name) == ["Release bot", "Inbox triage", "Docs gardener", "Weekly report", "New helper"])
        let (plain, _) = try await readyStore(script: .fullDirectory)
        #expect(plain.state.bots.support == .unsupported)
        #expect(plain.state.bots.visible.isEmpty)
    }

    @Test func assistantsOffHideTheBotsAndTheirChatBecomesOrdinary() async throws {
        let (store, service) = try await readyStore()
        #expect(await store.dispatch(.openBot(PreviewBots.releaseBotID)) == .applied)
        #expect(store.state.botChat?.botID == PreviewBots.releaseBotID)
        #expect(store.state.botChat?.detail?.asks.count == 1)
        service.script.bots?.directory = BotDirectory(enabled: false, revision: "bots-r2", bots: [])
        #expect(await store.dispatch(.refreshBots) == .applied)
        #expect(store.state.bots.support == .disabled)
        #expect(store.state.bots.visible.isEmpty)
        #expect(store.state.botChat == nil)
        // Still the same conversation on screen.
        #expect(store.state.conversation?.session.id == PreviewBots.releaseSessionID)
    }

    @Test func openingABotOpensItsConversationAndReadsItsChat() async throws {
        let (store, _) = try await readyStore()
        #expect(await store.dispatch(.openBot(PreviewBots.releaseBotID)) == .applied)
        #expect(store.state.navigation.destination == .conversation(PreviewBots.releaseSessionID))
        let chat = try #require(store.state.botChat)
        #expect(chat.sessionID == PreviewBots.releaseSessionID)
        #expect(chat.detail?.pending.first?.text == "Also bump the build number.")
        #expect(chat.detail?.workers.count == 3)
        #expect(store.state.conversation?.items.contains { $0.bot?.parts?.isEmpty == false } == true)
        // Its row is read once it is on screen.
        #expect(store.state.bots.bot(PreviewBots.releaseBotID)?.unread == false)
        // A bot without a conversation yet can't be opened.
        #expect(await store.dispatch(.openBot(PreviewFixtures.id("bot-helper", BotID.self))) == .rejected(.notFound))
        // Leaving the conversation closes the bot chat.
        #expect(await store.dispatch(.returnHome) == .applied)
        #expect(store.state.botChat == nil)
    }

    @Test func aWorkerOutsideTheListedConversationsIsLookedUp() async throws {
        var script = PreviewScript.fullDirectory.withBots()
        let worker = try #require(script.directory.sessions.first { $0.id == PreviewBots.fixWorkerID })
        script.directory.sessions.removeAll { $0.id == PreviewBots.fixWorkerID }
        let (store, service) = try await readyStore(script: script)
        #expect(await store.dispatch(.openConversation(PreviewBots.fixWorkerID)) == .rejected(.notFound))
        service.script.directory.sessions.append(worker)
        #expect(await store.dispatch(.openConversation(PreviewBots.fixWorkerID)) == .applied)
        #expect(store.state.conversation?.session.id == PreviewBots.fixWorkerID)
        #expect(store.state.botChat == nil)
        #expect(store.state.conversation?.items.first?.bot?.parts == nil)
        #expect(store.state.conversation?.items.first?.bot?.botID == PreviewBots.releaseBotID)
    }

    @Test func sendingToABotSkipsTheQueueAndTranslationAndShowsItAsSent() async throws {
        var script = PreviewScript.fullDirectory.withBots()
        let index = try #require(script.directory.sessions.firstIndex { $0.id == PreviewBots.releaseSessionID })
        script.directory.sessions[index].status = .running
        script.directory.capabilities = script.directory.capabilities.map {
            $0.capability == .queueAdd ? CapabilityGrant(capability: .queueAdd, state: .unsupported) : $0
        }
        let (store, service) = try await readyStore(script: script)
        #expect(await store.dispatch(.openBot(PreviewBots.releaseBotID)) == .applied)
        let scope = try clientScope(store)
        _ = store.ingest(InboundEnvelope(scope: scope, event: .translation(sessionID: PreviewBots.releaseSessionID,
            update: .state(translationState(revision: 1, configRevision: 1), authoritativeBaseline: true))))
        #expect(await store.dispatch(.editDraftText("Ship it after the fix")) == .applied)
        #expect(await store.dispatch(.send) == .applied)
        #expect(service.translationRequestCount == 0)
        #expect(service.sendCount == 1)
        guard case .succeeded = store.state.composer.send else { Issue.record("Expected the send to succeed"); return }
        #expect(store.state.composer.draft.text.isEmpty)
        // The bot's next read lists it as pending; nothing is left over locally.
        let chat = try #require(store.state.botChat)
        #expect(chat.detail?.pending.map(\.text).contains("Ship it after the fix") == true)
        #expect(chat.localSends.isEmpty)
    }

    @Test func answeringAQuestionReachesTheBotOnce() async throws {
        let (store, service) = try await readyStore()
        #expect(await store.dispatch(.openBot(PreviewBots.releaseBotID)) == .applied)
        #expect(await store.dispatch(.answerBotAsk(PreviewBots.askID, answer: "  ")) == .rejected(.emptyDraft))
        #expect(await store.dispatch(.answerBotAsk(PreviewBots.askID, answer: "Wait for the fix")) == .applied)
        let chat = try #require(store.state.botChat)
        #expect(chat.detail?.asks.isEmpty == true)
        #expect(chat.answers.isEmpty)
        #expect(chat.detail?.pending.last?.text == "Wait for the fix")
        #expect(service.script.bots?.details[PreviewBots.releaseBotID]?.asks.isEmpty == true)
        #expect(await store.dispatch(.answerBotAsk(PreviewBots.askID, answer: "Ship now")) == .rejected(.notFound))
    }

    @Test func aFailedMessageCanBeSentAgain() async throws {
        var script = PreviewScript.fullDirectory.withBots()
        script.bots?.details[PreviewBots.releaseBotID]?.pending = [BotPendingMessage(
            id: "pending-failed", text: "Tag the release", createdAt: PreviewFixtures.instant, state: .failed, error: "The bot is paused.")]
        let (store, service) = try await readyStore(script: script)
        #expect(await store.dispatch(.openBot(PreviewBots.releaseBotID)) == .applied)
        #expect(await store.dispatch(.resendBotMessage("pending-unknown")) == .rejected(.notFound))
        #expect(await store.dispatch(.resendBotMessage("pending-failed")) == .applied)
        #expect(service.sendCount == 1)
        let chat = try #require(store.state.botChat)
        #expect(chat.resent.contains("pending-failed"))
        #expect(chat.detail?.pending.contains { $0.text == "Tag the release" && $0.state == .sent } == true)
        #expect(chat.localSends.isEmpty)
        // Not offered twice.
        #expect(await store.dispatch(.resendBotMessage("pending-failed")) == .rejected(.notFound))
    }

    @Test func aHintAtTheListedRevisionReadsNothing() async throws {
        var script = PreviewScript.fullDirectory.withBots()
        script.directory.negotiatedFeatures = KnownWireFeature.allCases
        let (store, _) = try await readyStore(script: script)
        let scope = try clientScope(store)
        let generation = try #require(store.state.sync.cursor?.hostGeneration)
        #expect(store.state.bots.revision == "bots-r1")
        #expect(store.ingest(InboundEnvelope(scope: scope, event: .botsChanged(generation: generation, revision: "bots-r1"))) == .applied)
        #expect(!store.botsRefreshPending)
        #expect(store.ingest(InboundEnvelope(scope: scope, event: .botsChanged(generation: generation, revision: "bots-r2"))) == .applied)
        #expect(store.botsRefreshPending)
        let other = PreviewFixtures.id("generation-other", HostGenerationID.self)
        #expect(store.ingest(InboundEnvelope(scope: scope, event: .botsChanged(generation: other, revision: "bots-r3"))) == .rejected(.staleOperation))
    }

    @Test func theBotsAreKeptWithTheHostsHistory() async throws {
        let storage = InMemoryGianStorage()
        let (store, _) = try await readyStore(storage: storage)
        #expect(store.flushStorage() == .applied)
        let scope = try clientScope(store)
        let memory = ScopedMemory(storage: storage, retentionClock: ManualGianClock(instant: PreviewFixtures.instant))
        try memory.load(scope)
        #expect(memory.bundle(for: scope).bots?.visible.map(\.name).first == "Release bot")
        // Switching Hosts forgets them until that Host is read.
        store.resetBots()
        #expect(store.state.bots == .unknown)
    }
}

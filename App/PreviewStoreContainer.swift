import SwiftUI
import GianCore

/// Explicit preview/UI-test support. Drives a `PreviewGianClientService`-
/// backed store, optionally through the scripted setup flow into `.ready`.
/// Selected only by previews and the `-previewScript` launch argument, never
/// by production bootstrap.
struct PreviewStoreContainer<Content: View>: View {
    let store: GianClientStore
    let content: (GianClientStore) -> Content

    /// When true, performs the scripted setup to reach `.ready`.
    var drivesSetupToReady: Bool = true

    // Explicit so `content` comes last: the memberwise init orders it before the
    // flag, which breaks trailing-closure calls that pass `drivesSetupToReady:`.
    init(
        store: GianClientStore,
        drivesSetupToReady: Bool = true,
        @ViewBuilder content: @escaping (GianClientStore) -> Content
    ) {
        self.store = store
        self.drivesSetupToReady = drivesSetupToReady
        self.content = content
    }

    var body: some View {
        content(store)
            .task {
                if drivesSetupToReady {
                    await driveToReady()
                }
            }
    }

    @MainActor
    private func driveToReady() async {
        _ = await store.dispatch(.setServerAddress(PreviewFixtures.server, enrollmentToken: PreviewFixtures.enrollmentToken))
        _ = await store.dispatch(.beginHostPairingFromQR(PreviewFixtures.qr))
        switch GianAppComposition.previewDestination {
        case "repos": _ = await store.dispatch(.selectDirectoryView(.repos))
        case "chat": _ = await store.dispatch(.selectConversation(PreviewFixtures.sessionID))
        case "chatTranslate":
            // A translated send in progress (see -previewSlowTranslation /
            // -previewFailedTranslation).
            _ = await store.dispatch(.selectConversation(PreviewFixtures.sessionID))
            if let server = ServerAddress(parsing: PreviewFixtures.server) {
                let scope = ClientScope(server: server, account: PreviewFixtures.account, host: PreviewFixtures.hostID)
                var translation = TranslationSessionState.unsupported
                translation.supported = true
                translation.enabled = true
                translation.configured = true
                translation.sendingLanguage = "en"
                translation.readingLanguage = "es"
                translation.revision = 1
                translation.configRevision = 1
                _ = store.ingest(InboundEnvelope(scope: scope, event: .translation(
                    sessionID: PreviewFixtures.sessionID, update: .state(translation, authoritativeBaseline: true))))
            }
            _ = await store.dispatch(.editDraftText("Revisa la línea de amarre"))
            Task { _ = await store.dispatch(.send) }
        case "chatLong", "chatLongStream", "chatLongReplies":
            _ = await store.dispatch(.selectConversation(PreviewFixtures.sessionID))
            if let server = ServerAddress(parsing: PreviewFixtures.server) {
                let scope = ClientScope(server: server, account: PreviewFixtures.account, host: PreviewFixtures.hostID)
                // Long replies of uneven height (paragraphs, lists, code), like
                // a real conversation, for scrolling and keyboard checks.
                let longReplies = GianAppComposition.previewDestination == "chatLongReplies"
                for number in 1...30 {
                    guard let itemID = TranscriptItemID(rawValue: "preview-scroll-message-\(number)"),
                          let turnID = TurnID(rawValue: "preview-scroll-turn-\(number)") else { continue }
                    let text = longReplies ? PreviewLongReply.text(number) : "Preview message \(number)"
                    let item = TranscriptItem(id: itemID, turnID: turnID, turn: number,
                                              timestamp: PreviewFixtures.instant.addingTimeInterval(Double(number)),
                                              body: .assistant(text: text, delta: false))
                    _ = store.ingest(InboundEnvelope(scope: scope, event: .transcript(sessionID: PreviewFixtures.sessionID, item: item)))
                }
                if GianAppComposition.previewDestination == "chatLongStream",
                   let itemID = TranscriptItemID(rawValue: "preview-long-stream-message"),
                   let turnID = TurnID(rawValue: "preview-long-stream-turn") {
                    for number in 1...100 {
                        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                        let item = TranscriptItem(id: itemID, turnID: turnID, turn: 31,
                                                  timestamp: PreviewFixtures.instant.addingTimeInterval(Double(30 + number)),
                                                  body: .assistant(text: "Preview update ", delta: true))
                        _ = store.ingest(InboundEnvelope(scope: scope, event: .transcript(sessionID: PreviewFixtures.sessionID, item: item)))
                    }
                }
            }
        case "chatStream":
            _ = await store.dispatch(.selectConversation(PreviewFixtures.sessionID))
            if let server = ServerAddress(parsing: PreviewFixtures.server),
               let itemID = TranscriptItemID(rawValue: "preview-stream-message"),
               let turnID = TurnID(rawValue: "preview-stream-turn") {
                let scope = ClientScope(server: server, account: PreviewFixtures.account, host: PreviewFixtures.hostID)
                for number in 1...100 {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    let item = TranscriptItem(id: itemID, turnID: turnID, turn: 10,
                                              timestamp: PreviewFixtures.instant.addingTimeInterval(Double(number)),
                                              body: .assistant(text: "Preview update ", delta: true))
                    _ = store.ingest(InboundEnvelope(scope: scope, event: .transcript(sessionID: PreviewFixtures.sessionID, item: item)))
                }
            }
        case "chatWithBanner", "homeWithBanner":
            // Another conversation ("Night watch", running) finishes its turn.
            if GianAppComposition.previewDestination == "chatWithBanner" {
                _ = await store.dispatch(.selectConversation(PreviewFixtures.sessionID))
            }
            try? await Task.sleep(for: .seconds(1))
            if let server = ServerAddress(parsing: PreviewFixtures.server),
               var night = PreviewScript.fullDirectory.directory.sessions.first(where: { $0.id.rawValue == "session-night" }),
               let cursor = store.state.sync.cursor {
                let scope = ClientScope(server: server, account: PreviewFixtures.account, host: PreviewFixtures.hostID)
                night.status = .done
                _ = store.ingest(InboundEnvelope(scope: scope, event: .canonical(
                    sequence: cursor.eventSequence + 1, generation: cursor.hostGeneration, body: .session(night))))
            }
        case "chatAgent":
            _ = await store.dispatch(.selectConversation(PreviewFixtures.sessionID))
            await PreviewAgentTurn.play(store)
        case "chatCatchUp":
            _ = await store.dispatch(.selectConversation(PreviewFixtures.sessionID))
            await PreviewAgentTurn.catchUp(store)
        case "botChat", "botActivity": _ = await store.dispatch(.openBot(PreviewBots.releaseBotID))
        case "botWorker": _ = await store.dispatch(.openConversation(PreviewBots.fixWorkerID))
        case "newChat": _ = await store.dispatch(.openNewChat)
        case "settings": _ = await store.dispatch(.openSettings)
        default: break
        }
    }
}

#Preview("App · ready (preview service)") {
    PreviewStoreContainer(
        store: GianAppComposition.makePreviewStore(script: .fullDirectory)
    ) { store in
        AppRootView(store: store)
    }
}

#Preview("App · signed out (preview service)") {
    PreviewStoreContainer(
        store: GianAppComposition.makePreviewStore(script: .legacyContract),
        drivesSetupToReady: false
    ) { store in
        AppRootView(store: store)
    }
}

/// Fictional replies of uneven length for the long-replies preview.
enum PreviewLongReply {
    static func text(_ number: Int) -> String {
        let paragraph = "The mooring line held through the night, but the tension log shows short spikes every few minutes. "
        var parts = ["**Reply \(number).** " + String(repeating: paragraph, count: 1 + number % 4)]
        if number % 3 == 0 {
            parts.append((1...(2 + number % 5)).map { "- Check bollard \($0) for chafe and note the reading." }.joined(separator: "\n"))
        }
        if number % 4 == 1 {
            parts.append("```swift\n" + (1...(4 + number % 7)).map { "let reading\($0) = sensor.tension(at: \($0))" }.joined(separator: "\n") + "\n```")
        }
        if number == 30 { parts.append("Latest reply: all lines are within limits.") }
        return parts.joined(separator: "\n\n")
    }
}

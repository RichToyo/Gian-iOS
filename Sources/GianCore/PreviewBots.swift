import Foundation

/// Fictional bots for previews and UI tests (`-previewBots`): a release bot
/// waiting on the owner with Workers in its Task, a busy inbox bot, a quiet
/// one, a paused one and one without a conversation yet.
public struct PreviewBots: Sendable, Equatable {
    public var directory: BotDirectory
    public var details: [BotID: BotDetail]
    /// Conversations the bots use (their own and their Workers').
    public var sessions: [SessionRecord]
    public var task: TaskRecord
    public var transcripts: [SessionID: [TranscriptItem]]

    public static let releaseBotID = PreviewFixtures.id("bot-release", BotID.self)
    public static let releaseSessionID = PreviewFixtures.id("session-release-bot", SessionID.self)
    public static let fixWorkerID = PreviewFixtures.id("session-worker-fix", SessionID.self)
    public static let notesWorkerID = PreviewFixtures.id("session-worker-notes", SessionID.self)
    public static let testsWorkerID = PreviewFixtures.id("session-worker-tests", SessionID.self)
    public static let askID = PreviewFixtures.id("ask-ship", BotAskID.self)

    public static var sample: PreviewBots {
        let now = PreviewFixtures.instant
        let ada = BotAgent(id: PreviewFixtures.agentID, name: "Ada", pluginID: "ada.plugin")
        let release = BotRecord(id: releaseBotID, name: "Release bot", icon: "rocket", color: "indigo", agent: ada,
            sessionID: releaseSessionID, state: .needsYou, counts: BotCounts(working: 1, needsYou: 1, watching: 3),
            unread: true, unseenMessages: 1, activeWorkers: 1, lastActivityAt: now.addingTimeInterval(-60))
        let inbox = BotRecord(id: PreviewFixtures.id("bot-inbox", BotID.self), name: "Inbox triage", icon: "inbox",
            color: "teal", agent: ada, sessionID: PreviewFixtures.id("session-inbox-bot", SessionID.self), state: .working,
            counts: BotCounts(working: 2, watching: 2), activeWorkers: 2, lastActivityAt: now.addingTimeInterval(-900))
        let docs = BotRecord(id: PreviewFixtures.id("bot-docs", BotID.self), name: "Docs gardener", icon: "book-open",
            color: "amber", agent: ada, sessionID: PreviewFixtures.id("session-docs-bot", SessionID.self), state: .idle,
            counts: BotCounts(watching: 1), lastActivityAt: now.addingTimeInterval(-26 * 3600))
        let weekly = BotRecord(id: PreviewFixtures.id("bot-weekly", BotID.self), name: "Weekly report", icon: "chart-line",
            color: "rose", agent: ada, sessionID: PreviewFixtures.id("session-weekly-bot", SessionID.self), state: .paused,
            lastActivityAt: now.addingTimeInterval(-4 * 86_400))
        let helper = BotRecord(id: PreviewFixtures.id("bot-helper", BotID.self), name: "New helper", icon: "sparkles",
            color: "plum", agent: ada, sessionID: nil, state: .notReady, lastActivityAt: nil)
        let bots = [release, inbox, docs, weekly, helper]

        let task = TaskRecord(id: PreviewFixtures.id("task-release", TaskID.self), title: "Release 2.4.1", status: .open, updatedAt: now)
        func session(_ id: SessionID, _ title: String, status: SessionStatus, minutesAgo: Double, task: TaskID?) -> SessionRecord {
            SessionRecord(id: id, hostID: PreviewFixtures.hostID, title: title, revision: "rev-1", taskID: task,
                workspaceID: PreviewFixtures.workspaceID, agentID: PreviewFixtures.agentID, agentName: "Ada",
                pluginID: "ada.plugin", status: status, lastActivityAt: now.addingTimeInterval(-minutesAgo * 60),
                activityIsMessageOrExecution: true, updatedAt: now)
        }
        let sessions = [
            session(releaseSessionID, "Release bot", status: .done, minutesAgo: 1, task: task.id),
            session(inbox.sessionID!, "Inbox triage", status: .running, minutesAgo: 15, task: nil),
            session(docs.sessionID!, "Docs gardener", status: .done, minutesAgo: 26 * 60, task: nil),
            session(weekly.sessionID!, "Weekly report", status: .done, minutesAgo: 4 * 1440, task: nil),
            session(fixWorkerID, "Fix flaky upload test", status: .running, minutesAgo: 3, task: task.id),
            session(notesWorkerID, "Draft release notes", status: .done, minutesAgo: 12, task: task.id),
            session(testsWorkerID, "Run the full test suite", status: .done, minutesAgo: 35, task: task.id),
        ]

        let detail = BotDetail(
            bot: release,
            working: false,
            lastSeenAt: now.addingTimeInterval(-6 * 60),
            pending: [BotPendingMessage(id: "pending-build-number", text: "Also bump the build number.",
                                        createdAt: now.addingTimeInterval(-60), state: .sent)],
            asks: [BotAsk(id: askID, question: "Ship 2.4.1 to TestFlight now, or wait for the upload test fix?",
                          options: ["Ship now", "Wait for the fix"], taskTitle: "Release 2.4.1",
                          sessionID: fixWorkerID, createdAt: now.addingTimeInterval(-4 * 60))],
            tasks: [
                BotTask(id: "work-fix", title: "Fix flaky upload test", state: .working,
                        step: BotTaskStep(index: 2, total: 3, title: "Run UploadTests again"),
                        activeWorkers: 1, totalWorkers: 1, updatedAt: now.addingTimeInterval(-3 * 60)),
                BotTask(id: "work-release", title: "Release 2.4.1", state: .needsYou,
                        step: BotTaskStep(index: 3, total: 4, title: "Upload to TestFlight"),
                        activeWorkers: 0, totalWorkers: 2, updatedAt: now.addingTimeInterval(-4 * 60)),
            ],
            workers: [
                BotWorker(sessionID: fixWorkerID, title: "Fix flaky upload test", status: .active, updatedAt: now.addingTimeInterval(-3 * 60)),
                BotWorker(sessionID: notesWorkerID, title: "Draft release notes", status: .completed, updatedAt: now.addingTimeInterval(-12 * 60)),
                BotWorker(sessionID: testsWorkerID, title: "Run the full test suite", status: .completed, updatedAt: now.addingTimeInterval(-35 * 60)),
            ],
            notes: [
                BotNote(at: now.addingTimeInterval(-20 * 60), part: .note(id: "note-approval", tag: .approval,
                    text: "Allowed swift test --filter UploadTests for Fix flaky upload test", sessionID: fixWorkerID)),
                BotNote(at: now.addingTimeInterval(-4 * 60), part: .note(id: "note-ask", tag: .needsYou,
                    text: "Asked you: ship now, or wait for the upload test fix?", sessionID: nil)),
            ]
        )
        let inboxDetail = BotDetail(bot: inbox, working: true, lastSeenAt: now.addingTimeInterval(-16 * 60),
            tasks: [BotTask(id: "work-inbox", title: "Sort this morning's issues", state: .working, activeWorkers: 2,
                            totalWorkers: 2, updatedAt: now.addingTimeInterval(-15 * 60))])

        var transcripts: [SessionID: [TranscriptItem]] = [:]
        transcripts[releaseSessionID] = releaseTranscript(now: now)
        transcripts[fixWorkerID] = workerTranscript(now: now)
        transcripts[inbox.sessionID!] = [
            item("inbox-1", turn: 1, at: now.addingTimeInterval(-16 * 60), body: .user(text: "Sort this morning's issues", deliveryID: nil, attachmentIDs: [], translation: nil),
                 bot: TranscriptBotMarker(botID: inbox.id, parts: [.owner(id: "inbox-owner-1", text: "Sort this morning's issues and label the crashes.")])),
        ]
        return PreviewBots(
            directory: BotDirectory(enabled: true, revision: "bots-r1", bots: bots),
            details: [release.id: detail, inbox.id: inboxDetail],
            sessions: sessions,
            task: task,
            transcripts: transcripts
        )
    }

    private static func item(_ id: String, turn: Int, at: Date, body: TranscriptBody, bot: TranscriptBotMarker? = nil) -> TranscriptItem {
        TranscriptItem(id: PreviewFixtures.id(id, TranscriptItemID.self), turnID: PreviewFixtures.id("turn-\(id)", TurnID.self),
                       turn: turn, timestamp: at, body: body, bot: bot)
    }

    private static func delivery(_ id: String, turn: Int, at: Date, parts: [BotPart]) -> TranscriptItem {
        let text = parts.map { part -> String in
            switch part {
            case .owner(_, let text): text
            case .note(_, _, let text, _): text
            case .task(_, let title, _): "Task started: \(title)"
            }
        }.joined(separator: "\n")
        return item(id, turn: turn, at: at, body: .user(text: text.isEmpty ? "Progress" : text, deliveryID: nil, attachmentIDs: [], translation: nil),
                    bot: TranscriptBotMarker(botID: releaseBotID, parts: parts))
    }

    private static func reply(_ id: String, turn: Int, at: Date, _ text: String) -> [TranscriptItem] {
        [item(id, turn: turn, at: at, body: .assistant(text: text, delta: false)),
         item("\(id)-end", turn: turn, at: at.addingTimeInterval(1), body: .turnEnd(outcome: .worked))]
    }

    private static func releaseTranscript(now: Date) -> [TranscriptItem] {
        func at(_ minutesAgo: Double) -> Date { now.addingTimeInterval(-minutesAgo * 60) }
        var items: [TranscriptItem] = []
        items.append(delivery("release-1", turn: 1, at: at(50), parts: [
            .owner(id: "owner-release-1", text: "Get 2.4.1 ready for TestFlight. Run the full test suite first."),
        ]))
        items += reply("release-1-reply", turn: 1, at: at(49),
            "On it. I started a Worker to run the full suite and one to draft the release notes.")
        items.append(delivery("release-2", turn: 2, at: at(48), parts: [
            .task(id: "task-started-release", title: "Release 2.4.1", taskID: PreviewFixtures.id("task-release", TaskID.self)),
        ]))
        // A Worker's progress: nothing to show.
        items.append(delivery("release-progress", turn: 3, at: at(40), parts: []))
        items.append(delivery("release-3", turn: 4, at: at(35), parts: [
            .note(id: "note-tests", tag: .worker, text: "Run the full test suite: 1 test failed (UploadTests.testResume)",
                  sessionID: testsWorkerID),
        ]))
        items += reply("release-3-reply", turn: 4, at: at(34),
            "One test fails: `UploadTests.testResume` times out on slow networks. I started a Worker to fix it.")
        items.append(delivery("release-4", turn: 5, at: at(12), parts: [
            .note(id: "note-notes", tag: .worker, text: "Draft release notes: done", sessionID: notesWorkerID),
        ]))
        items += reply("release-4-reply", turn: 5, at: at(11),
            "The release notes are drafted:\n\n- Uploads resume after a dropped connection\n- Faster first launch\n- Fixes for the share sheet")
        items.append(delivery("release-5", turn: 6, at: at(6), parts: [
            .owner(id: "owner-release-5", text: "Looks good. Keep the notes short."),
        ]))
        items += reply("release-5-reply", turn: 6, at: at(5),
            "Shortened them to three lines. One question before I upload the build, see below.")
        return items
    }

    private static func workerTranscript(now: Date) -> [TranscriptItem] {
        [
            item("worker-fix-1", turn: 1, at: now.addingTimeInterval(-30 * 60), body: .user(
                text: "Fix the flaky UploadTests.testResume: it times out on slow networks. Keep the change small.",
                deliveryID: nil, attachmentIDs: [], translation: nil), bot: TranscriptBotMarker(botID: releaseBotID, parts: nil)),
            item("worker-fix-2", turn: 1, at: now.addingTimeInterval(-28 * 60), body: .assistant(
                text: "The test waits a fixed 2 seconds for the resumed upload. I'll wait for the upload's completion instead.", delta: false)),
            item("worker-fix-3", turn: 1, at: now.addingTimeInterval(-27 * 60), body: .command(status: .success, exitCode: 0)),
        ]
    }
}

import Foundation
import Observation

// MARK: - Auth State

public enum IMV2AuthState: Sendable, Equatable {
    case signedOut
    case enrolling
    case authenticated(IMV2SessionCredentials)
    case revoked(IMV2APIError)

    public var isAuthenticated: Bool {
        if case .authenticated = self { return true }
        return false
    }

    public var credentials: IMV2SessionCredentials? {
        if case .authenticated(let creds) = self { return creds }
        return nil
    }
}

// MARK: - Main-Actor SwiftUI Store (Pure Slack Chat Model)

/// SwiftUI-ready `@Observable` store for Gian-IM V2 (`channels`, `dms`, `threads`,
/// `saved/later`, `activity/mentions`, `members` with live `online` + `isBot` badges).
@MainActor
@Observable
public final class IMV2Store {
    // MARK: Published Observable State

    public private(set) var authState: IMV2AuthState = .signedOut
    public private(set) var connectionState: IMV2ConnectionState = .disconnected
    public private(set) var currentMember: IMV2Member?
    public private(set) var membersByID: [String: IMV2Member] = [:]
    public private(set) var conversationsByID: [String: IMV2Conversation] = [:]
    public private(set) var messagesByConversation: [String: [IMV2Message]] = [:]
    public private(set) var threadMessagesByRoot: [String: [IMV2Message]] = [:]
    public private(set) var workingByConversation: [String: [IMV2WorkingIndicator]] = [:]
    public private(set) var readCursorByConversation: [String: Int64] = [:]
    public private(set) var threadReadCursorByRoot: [String: Int64] = [:]
    public private(set) var unreadCountByConversation: [String: Int] = [:]
    public private(set) var threadUnreadCountByRoot: [String: Int] = [:]
    public private(set) var drafts: [IMV2DraftKey: String] = [:]
    public private(set) var savedItems: [IMV2SavedItem] = []
    public private(set) var pinsByConversation: [String: [IMV2Pin]] = [:]
    public private(set) var selectedConversationID: String?
    public private(set) var activeThreadRootID: String?
    public private(set) var pendingDeepLinkRoute: IMV2PushRoute?
    public private(set) var lastError: IMV2APIError?
    public private(set) var lastEventSeq: Int64 = 0

    // MARK: Computed Slack Projections

    public var currentMemberID: String? {
        authState.credentials?.memberID ?? currentMember?.id
    }

    public var channels: [IMV2Conversation] {
        conversationsByID.values
            .filter { $0.kind == .channel }
            .sorted { lhs, rhs in
                if lhs.isArchived != rhs.isArchived {
                    return !lhs.isArchived
                }
                let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.id < rhs.id
            }
    }

    public var dms: [IMV2Conversation] {
        conversationsByID.values
            .filter { $0.kind == .dm }
            .sorted { lhs, rhs in
                let lhsDate = lhs.lastMessageAt ?? lhs.updatedAt
                let rhsDate = rhs.lastMessageAt ?? rhs.updatedAt
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                return lhs.id < rhs.id
            }
    }

    public var members: [IMV2Member] {
        membersByID.values.sorted { lhs, rhs in
            if lhs.isActive != rhs.isActive { return lhs.isActive }
            if lhs.online != rhs.online { return lhs.online }
            let cmp = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    public var totalUnreadCount: Int {
        unreadCountByConversation.values.reduce(0, +)
    }

    /// Activity / mentions feed targeting the current signed-in member.
    public var mentionMessages: [IMV2Message] {
        guard let me = currentMemberID else { return [] }
        var byID: [String: IMV2Message] = [:]
        for list in messagesByConversation.values {
            for msg in list where !msg.isDeleted && msg.mentions.contains(where: { $0.id == me }) {
                byID[msg.id] = msg
            }
        }
        for list in threadMessagesByRoot.values {
            for msg in list where !msg.isDeleted && msg.mentions.contains(where: { $0.id == me }) {
                byID[msg.id] = msg
            }
        }
        return byID.values.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.seq > rhs.seq
        }
    }

    // MARK: Dependencies & Internal State

    @ObservationIgnored private let credentialStore: any IMV2CredentialStore
    @ObservationIgnored private let cache: IMV2SQLiteCache?
    @ObservationIgnored private let transport: any IMV2HTTPTransport
    @ObservationIgnored private let webSocketFactory: any IMV2WebSocketFactory
    @ObservationIgnored private let webSocketConfig: IMV2WebSocketConfig
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: IMV2WebSocketClient.SleepHandler

    @ObservationIgnored private var apiClient: IMV2APIClient?
    @ObservationIgnored private var wsClient: IMV2WebSocketClient?
    @ObservationIgnored private var wsTask: Task<Void, Never>?
    @ObservationIgnored private var workingPruneTask: Task<Void, Never>?
    @ObservationIgnored private var lastRegisteredPushToken: (token: String, env: IMV2PushEnvironment, bundleID: String)?

    public init(
        credentialStore: any IMV2CredentialStore = KeychainIMV2CredentialStore(),
        cache: IMV2SQLiteCache? = nil,
        transport: any IMV2HTTPTransport = URLSessionIMV2Transport(),
        webSocketFactory: any IMV2WebSocketFactory = URLSessionIMV2WebSocketFactory(),
        webSocketConfig: IMV2WebSocketConfig = IMV2WebSocketConfig(),
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping IMV2WebSocketClient.SleepHandler = { seconds in
            let nanos = UInt64(max(0, seconds) * 1_000_000_000)
            try await Task.sleep(nanoseconds: nanos)
        }
    ) {
        self.credentialStore = credentialStore
        self.cache = cache
        self.transport = transport
        self.webSocketFactory = webSocketFactory
        self.webSocketConfig = webSocketConfig
        self.now = now
        self.sleep = sleep
    }

    // MARK: - Lifecycle & Authentication

    /// Hydrates credentials and offline SQLite state immediately at app launch.
    public func bootstrapFromCache() async {
        do {
            if let creds = try credentialStore.loadCredentials() {
                authState = .authenticated(creds)
                apiClient = IMV2APIClient(credentials: creds, transport: transport, now: now)
            } else {
                authState = .signedOut
                apiClient = nil
            }
        } catch {
            authState = .signedOut
            apiClient = nil
        }

        guard let cache else { return }

        do {
            lastEventSeq = try await cache.loadLastEventSeq()

            let cachedMembers = try await cache.loadMembers()
            var memberMap: [String: IMV2Member] = [:]
            for member in cachedMembers {
                memberMap[member.id] = member
            }
            membersByID = memberMap
            if let meID = currentMemberID {
                currentMember = memberMap[meID]
            }

            let cachedConvs = try await cache.loadConversations()
            var convMap: [String: IMV2Conversation] = [:]
            for conv in cachedConvs {
                convMap[conv.id] = conv
            }
            conversationsByID = convMap

            let cursors = try await cache.loadReadCursors()
            var readMap: [String: Int64] = [:]
            for cursor in cursors where currentMemberID == nil || cursor.memberID == currentMemberID {
                readMap[cursor.conversationID] = max(readMap[cursor.conversationID] ?? 0, cursor.seq)
            }
            readCursorByConversation = readMap

            let threadCursors = try await cache.loadThreadReadCursors()
            var threadReadMap: [String: Int64] = [:]
            for cursor in threadCursors where currentMemberID == nil || cursor.memberID == currentMemberID {
                threadReadMap[cursor.rootID] = max(threadReadMap[cursor.rootID] ?? 0, cursor.seq)
            }
            threadReadCursorByRoot = threadReadMap

            let allMessages = try await cache.loadAllMessages()
            var mainByConv: [String: [IMV2Message]] = [:]
            var threadsByRoot: [String: [IMV2Message]] = [:]
            for msg in allMessages {
                if msg.isVisibleInMainTimeline {
                    mainByConv[msg.conversationID, default: []].append(msg)
                }
                if let rootID = msg.rootID, !rootID.isEmpty {
                    threadsByRoot[rootID, default: []].append(msg)
                }
            }
            for (convID, list) in mainByConv {
                messagesByConversation[convID] = Self.sortMessages(list)
            }
            for (rootID, list) in threadsByRoot {
                threadMessagesByRoot[rootID] = Self.sortMessages(list)
            }

            let cachedDrafts = try await cache.loadAllDrafts()
            var draftMap: [IMV2DraftKey: String] = [:]
            for draft in cachedDrafts {
                draftMap[draft.key] = draft.body
            }
            drafts = draftMap

            savedItems = try await cache.loadSavedItems()

            for convID in conversationsByID.keys {
                recomputeUnread(forConversation: convID)
            }
            for rootID in threadMessagesByRoot.keys {
                recomputeThreadUnread(forRoot: rootID)
            }
        } catch {
            // Leave store usable even if cache read fails.
        }
    }

    public func enroll(serverURL: URL, inviteCode: String, deviceLabel: String) async throws {
        authState = .enrolling
        lastError = nil
        do {
            let (creds, enrollment, me) = try await IMV2APIClient.enroll(
                serverURL: serverURL,
                inviteCode: inviteCode,
                deviceLabel: deviceLabel,
                transport: transport,
                resolveCompany: true,
                now: now
            )
            try credentialStore.saveCredentials(creds)
            authState = .authenticated(creds)
            apiClient = IMV2APIClient(credentials: creds, transport: transport, now: now)

            let member = me?.member ?? enrollment.member
            currentMember = member
            membersByID[member.id] = member
            if let cache {
                try? await cache.upsertMembers([member])
            }
            if let pendingToken = lastRegisteredPushToken {
                try? await apiClient?.registerPushToken(
                    tokenHex: pendingToken.token,
                    environment: pendingToken.env,
                    bundleID: pendingToken.bundleID
                )
            }
        } catch {
            let apiError = mapError(error)
            lastError = apiError
            authState = .signedOut
            throw apiError
        }
    }

    public func signOut() async {
        // Best-effort unregister push token before tearing down credentials.
        if let client = apiClient {
            try? await client.unregisterPushToken()
        }
        await disconnectRealtime()
        workingPruneTask?.cancel()
        workingPruneTask = nil

        try? credentialStore.deleteCredentials()
        if let cache {
            try? await cache.clearAll()
        }

        apiClient = nil
        authState = .signedOut
        connectionState = .disconnected
        currentMember = nil
        membersByID = [:]
        conversationsByID = [:]
        messagesByConversation = [:]
        threadMessagesByRoot = [:]
        workingByConversation = [:]
        readCursorByConversation = [:]
        threadReadCursorByRoot = [:]
        unreadCountByConversation = [:]
        threadUnreadCountByRoot = [:]
        drafts = [:]
        savedItems = []
        pinsByConversation = [:]
        selectedConversationID = nil
        activeThreadRootID = nil
        pendingDeepLinkRoute = nil
        lastError = nil
        lastEventSeq = 0
    }

    // MARK: - Sync & Realtime

    public func refreshAll() async {
        guard let client = activeClient() else { return }
        do {
            let me = try await client.fetchMe(includeAvatars: false)
            var updatedCreds = client.credentials
            if !me.companyID.isEmpty && updatedCreds.companyID != me.companyID {
                updatedCreds.companyID = me.companyID
                try? credentialStore.saveCredentials(updatedCreds)
                authState = .authenticated(updatedCreds)
                apiClient = IMV2APIClient(credentials: updatedCreds, transport: transport, now: now)
            }
            let effectiveClient = apiClient ?? client
            currentMember = me.member
            membersByID[me.member.id] = me.member

            let directory = try await effectiveClient.listMembers(includeAvatars: false)
            var nextMembers = membersByID
            for member in directory {
                nextMembers[member.id] = member
            }
            membersByID = nextMembers
            if let refreshedSelf = nextMembers[me.member.id] {
                currentMember = refreshedSelf
            }
            if let cache {
                try? await cache.upsertMembers(Array(nextMembers.values))
            }

            let conversations = try await effectiveClient.listConversations()
            var nextConvs: [String: IMV2Conversation] = [:]
            for var conv in conversations {
                if let existing = conversationsByID[conv.id] {
                    if conv.memberIDs.isEmpty { conv.memberIDs = existing.memberIDs }
                    if conv.lastMessageAt == nil { conv.lastMessageAt = existing.lastMessageAt }
                    conv.lastReadSeq = max(conv.lastReadSeq, readCursorByConversation[conv.id] ?? existing.lastReadSeq)
                    conv.unreadCount = unreadCountByConversation[conv.id] ?? existing.unreadCount
                }
                nextConvs[conv.id] = conv
            }
            conversationsByID = nextConvs
            if let cache {
                try? await cache.upsertConversations(Array(nextConvs.values))
            }
            for convID in nextConvs.keys {
                recomputeUnread(forConversation: convID)
            }

            if let selected = selectedConversationID, nextConvs[selected] != nil {
                await loadConversationMessages(conversationID: selected)
            }
            lastError = nil
        } catch {
            await handleError(error)
        }
    }

    public func connectRealtime() async {
        guard let client = activeClient(), let creds = authState.credentials else { return }
        await disconnectRealtime()

        let ws = IMV2WebSocketClient(
            credentials: creds,
            factory: webSocketFactory,
            config: webSocketConfig,
            now: now,
            sleep: sleep,
            catchUp: { afterSeq in
                guard afterSeq > 0 else { return [] }
                return try await client.listEvents(afterSeq: afterSeq, limit: 200)
            }
        )
        wsClient = ws
        let stream = await ws.events(afterSeq: lastEventSeq)
        wsTask = Task { [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { break }
                await self.applyRealtimeEvent(event)
            }
        }
    }

    public func disconnectRealtime() async {
        wsTask?.cancel()
        wsTask = nil
        if let wsClient {
            await wsClient.disconnect()
            self.wsClient = nil
        }
        if case .authFailed = connectionState {
            // Preserve permanent auth failure state for the UI banner.
        } else {
            connectionState = .disconnected
        }
    }

    // MARK: - Navigation & Data Loading

    public func selectConversation(_ conversationID: String?) async {
        selectedConversationID = conversationID
        activeThreadRootID = nil
        guard let conversationID else { return }
        await loadConversationMessages(conversationID: conversationID)
    }

    public func openThread(conversationID: String, rootID: String) async {
        selectedConversationID = conversationID
        activeThreadRootID = rootID

        if let cache, let cached = try? await cache.loadMessages(conversationID: conversationID, rootID: rootID), !cached.isEmpty {
            threadMessagesByRoot[rootID] = Self.sortMessages(cached)
            recomputeThreadUnread(forRoot: rootID)
        }

        guard let client = activeClient() else { return }
        do {
            let remoteReplies = try await client.listMessages(conversationID: conversationID, rootID: rootID)
            mergeThreadMessages(remoteReplies, rootID: rootID)
            if let cache {
                try? await cache.upsertMessages(remoteReplies)
            }
            if let cursor = try? await client.getThreadReadCursor(conversationID: conversationID, rootID: rootID) {
                threadReadCursorByRoot[rootID] = max(threadReadCursorByRoot[rootID] ?? 0, cursor.seq)
                if let cache {
                    try? await cache.upsertThreadReadCursor(cursor)
                }
            }
            recomputeThreadUnread(forRoot: rootID)
        } catch {
            await handleError(error)
        }
    }

    public func closeThread() {
        activeThreadRootID = nil
    }

    private func loadConversationMessages(conversationID: String) async {
        if let cache, let cached = try? await cache.loadMessages(conversationID: conversationID, rootID: nil), !cached.isEmpty {
            messagesByConversation[conversationID] = Self.sortMessages(cached)
            recomputeUnread(forConversation: conversationID)
        }

        guard let client = activeClient() else { return }
        do {
            let remote = try await client.listMessages(conversationID: conversationID, rootID: nil)
            mergeMainMessages(remote, conversationID: conversationID)
            if let cache {
                try? await cache.upsertMessages(remote)
            }
            if let cursor = try? await client.getReadCursor(conversationID: conversationID) {
                readCursorByConversation[conversationID] = max(readCursorByConversation[conversationID] ?? 0, cursor.seq)
                if let cache {
                    try? await cache.upsertReadCursor(cursor)
                }
            }
            if let working = try? await client.listWorking(conversationID: conversationID) {
                workingByConversation[conversationID] = working.filter { $0.isActive(at: now()) }
                scheduleWorkingPruneIfNeeded()
            }
            recomputeUnread(forConversation: conversationID)
        } catch {
            await handleError(error)
        }
    }

    // MARK: - Messaging Actions (Optimistic Echo + Idempotency)

    @discardableResult
    public func sendMessage(
        conversationID: String,
        body: String,
        rootID: String? = nil,
        alsoSend: Bool = false,
        mentions: [IMV2Actor] = [],
        attachments: [IMV2Attachment] = [],
        attachmentIDs: [String] = [],
        clientMsgID: String? = nil
    ) async throws -> IMV2Message {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        let resolvedClientMsgID = clientMsgID ?? UUID().uuidString.lowercased()
        let normalizedRoot = rootID?.isEmpty == true ? nil : rootID

        let optimistic = IMV2Message(
            id: "local:\(resolvedClientMsgID)",
            conversationID: conversationID,
            clientMsgID: resolvedClientMsgID,
            seq: 0,
            sender: IMV2Actor(kind: .human, id: client.credentials.memberID, hostID: client.credentials.deviceID),
            body: body,
            rootID: normalizedRoot,
            alsoSend: alsoSend,
            mentions: mentions,
            attachments: attachments,
            reactions: [],
            createdAt: now(),
            deliveryState: .sending
        )
        upsertLocalMessage(optimistic)

        do {
            let confirmed = try await client.sendMessage(
                conversationID: conversationID,
                body: body,
                rootID: normalizedRoot,
                alsoSend: alsoSend,
                mentions: mentions,
                attachments: attachments,
                attachmentIDs: attachmentIDs,
                clientMsgID: resolvedClientMsgID
            )
            reconcileConfirmedMessage(confirmed)
            if let cache {
                try? await cache.upsertMessage(confirmed)
            }
            await setDraft(conversationID: conversationID, rootID: normalizedRoot, body: "")
            return confirmed
        } catch {
            markOptimisticFailed(conversationID: conversationID, rootID: normalizedRoot, clientMsgID: resolvedClientMsgID)
            await handleError(error)
            throw mapError(error)
        }
    }

    public func editMessage(conversationID: String, messageID: String, body: String) async throws {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        do {
            try await client.editMessage(conversationID: conversationID, messageID: messageID, body: body)
            updateExistingMessage(conversationID: conversationID, messageID: messageID) { msg in
                msg.body = body
                msg.editedAt = now()
            }
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    public func deleteMessage(conversationID: String, messageID: String) async throws {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        do {
            try await client.deleteMessage(conversationID: conversationID, messageID: messageID)
            updateExistingMessage(conversationID: conversationID, messageID: messageID) { msg in
                msg.body = ""
                msg.mentions = []
                msg.attachments = []
                msg.deletedAt = now()
            }
            recomputeUnread(forConversation: conversationID)
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    public func toggleReaction(conversationID: String, messageID: String, emoji: String) async throws {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        do {
            try await client.toggleReaction(conversationID: conversationID, messageID: messageID, emoji: emoji)
            let me = client.credentials.memberID
            updateExistingMessage(conversationID: conversationID, messageID: messageID) { msg in
                if let idx = msg.reactions.firstIndex(where: { $0.emoji == emoji }) {
                    var reaction = msg.reactions[idx]
                    if let mIdx = reaction.memberIDs.firstIndex(of: me) {
                        reaction.memberIDs.remove(at: mIdx)
                    } else {
                        reaction.memberIDs.append(me)
                    }
                    reaction.count = reaction.memberIDs.count
                    if reaction.count == 0 {
                        msg.reactions.remove(at: idx)
                    } else {
                        msg.reactions[idx] = reaction
                    }
                } else {
                    msg.reactions.append(IMV2Reaction(emoji: emoji, memberIDs: [me], count: 1))
                }
            }
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    // MARK: - Read Cursors

    public func markRead(conversationID: String, seq: Int64) async throws {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        let nextSeq = max(readCursorByConversation[conversationID] ?? 0, seq)
        readCursorByConversation[conversationID] = nextSeq
        recomputeUnread(forConversation: conversationID)
        let cursor = IMV2ReadCursor(conversationID: conversationID, memberID: client.credentials.memberID, seq: nextSeq)
        if let cache {
            try? await cache.upsertReadCursor(cursor)
        }
        do {
            try await client.markRead(conversationID: conversationID, seq: nextSeq)
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    public func markThreadRead(conversationID: String, rootID: String, seq: Int64) async throws {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        let nextSeq = max(threadReadCursorByRoot[rootID] ?? 0, seq)
        threadReadCursorByRoot[rootID] = nextSeq
        recomputeThreadUnread(forRoot: rootID)
        let cursor = IMV2ThreadReadCursor(
            conversationID: conversationID,
            memberID: client.credentials.memberID,
            rootID: rootID,
            seq: nextSeq
        )
        if let cache {
            try? await cache.upsertThreadReadCursor(cursor)
        }
        do {
            try await client.markThreadRead(conversationID: conversationID, rootID: rootID, seq: nextSeq)
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    // MARK: - Drafts

    public func setDraft(conversationID: String, rootID: String? = nil, body: String) async {
        let key = IMV2DraftKey(conversationID: conversationID, rootID: rootID)
        if body.isEmpty {
            drafts.removeValue(forKey: key)
        } else {
            drafts[key] = body
        }
        if let cache {
            try? await cache.saveDraft(conversationID: conversationID, rootID: key.rootID, body: body, updatedAt: now())
        }
    }

    public func draftText(conversationID: String, rootID: String? = nil) -> String {
        drafts[IMV2DraftKey(conversationID: conversationID, rootID: rootID)] ?? ""
    }

    // MARK: - Conversations, Pins, Saved/Later, Search

    @discardableResult
    public func openDM(targetMemberID: String) async throws -> IMV2Conversation {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        do {
            let conv = try await client.openDM(targetMemberID: targetMemberID)
            conversationsByID[conv.id] = conv
            if let cache { try? await cache.upsertConversations([conv]) }
            return conv
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    @discardableResult
    public func createChannel(
        name: String,
        topic: String = "",
        discoverable: Bool = true,
        memberIDs: [String] = []
    ) async throws -> IMV2Conversation {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        do {
            let conv = try await client.createChannel(name: name, topic: topic, discoverable: discoverable, memberIDs: memberIDs)
            conversationsByID[conv.id] = conv
            if let cache { try? await cache.upsertConversations([conv]) }
            return conv
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    public func joinConversation(id: String) async throws {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        do {
            try await client.joinConversation(id: id)
            let conv = try await client.getConversation(id: id)
            conversationsByID[conv.id] = conv
            if let cache { try? await cache.upsertConversations([conv]) }
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    public func leaveConversation(id: String) async throws {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        do {
            try await client.leaveConversation(id: id)
            conversationsByID.removeValue(forKey: id)
            messagesByConversation.removeValue(forKey: id)
            unreadCountByConversation.removeValue(forKey: id)
            if selectedConversationID == id {
                selectedConversationID = nil
                activeThreadRootID = nil
            }
            if let cache { try? await cache.deleteConversation(id: id) }
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    public func setLater(conversationID: String, messageID: String, saved: Bool) async throws {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        do {
            try await client.setLater(conversationID: conversationID, messageID: messageID, saved: saved)
            if saved {
                let item = IMV2SavedItem(
                    conversationID: conversationID,
                    messageID: messageID,
                    memberID: client.credentials.memberID,
                    done: false,
                    createdAt: now()
                )
                savedItems.removeAll { $0.conversationID == conversationID && $0.messageID == messageID }
                savedItems.insert(item, at: 0)
            } else {
                savedItems.removeAll { $0.conversationID == conversationID && $0.messageID == messageID }
            }
            if let cache { try? await cache.replaceSavedItems(savedItems) }
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    public func setPin(conversationID: String, messageID: String, pinned: Bool) async throws {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        do {
            try await client.setPin(conversationID: conversationID, messageID: messageID, pinned: pinned)
            var list = pinsByConversation[conversationID] ?? []
            list.removeAll { $0.messageID == messageID }
            if pinned {
                list.append(IMV2Pin(conversationID: conversationID, messageID: messageID, memberID: client.credentials.memberID, createdAt: now()))
            }
            pinsByConversation[conversationID] = list
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    public func searchMessages(query: String, conversationID: String? = nil, limit: Int = 50) async throws -> [IMV2Message] {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        do {
            return try await client.searchMessages(query: query, conversationID: conversationID, limit: limit)
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    // MARK: - APNs Push Registration & Deep-Link Routing

    @discardableResult
    public func handlePushNotification(userInfo: [AnyHashable: Any]) -> IMV2PushRoute? {
        guard let route = IMV2PushRoute(userInfo: userInfo) else {
            return nil
        }
        pendingDeepLinkRoute = route
        return route
    }

    public func consumePendingDeepLinkRoute() async {
        guard let route = pendingDeepLinkRoute else { return }
        pendingDeepLinkRoute = nil
        if let rootID = route.rootID, !rootID.isEmpty {
            await openThread(conversationID: route.conversationID, rootID: rootID)
        } else {
            await selectConversation(route.conversationID)
        }
    }

    public func registerDevicePushToken(
        _ tokenHex: String,
        environment: IMV2PushEnvironment,
        bundleID: String
    ) async throws {
        lastRegisteredPushToken = (tokenHex, environment, bundleID)
        guard let client = activeClient() else { return }
        do {
            try await client.registerPushToken(tokenHex: tokenHex, environment: environment, bundleID: bundleID)
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    // MARK: - Realtime Event Application

    public func applyRealtimeEvent(_ event: IMV2RealtimeEvent) async {
        if let seq = event.eventSeq, seq > lastEventSeq {
            lastEventSeq = seq
            if let cache {
                try? await cache.setLastEventSeq(seq)
            }
        }

        switch event {
        case .connectionStateChanged(let state):
            connectionState = state
            if case .authFailed(let authError) = state {
                await tripAuthCircuitBreaker(authError)
            }

        case .messageCreated(_, let message):
            reconcileConfirmedMessage(message)
            if let cache {
                try? await cache.upsertMessage(message)
            }

        case .messageUpdated(_, let message):
            reconcileConfirmedMessage(message)
            if let cache {
                try? await cache.upsertMessage(message)
            }

        case .messageDeleted(_, let message):
            var tombstone = message
            if tombstone.deletedAt == nil {
                tombstone.deletedAt = now()
            }
            tombstone.body = ""
            tombstone.mentions = []
            tombstone.attachments = []
            reconcileConfirmedMessage(tombstone)
            if let cache {
                try? await cache.upsertMessage(tombstone)
            }

        case .reactionUpdated(_, let message):
            reconcileConfirmedMessage(message)
            if let cache {
                try? await cache.upsertMessage(message)
            }

        case .pinUpdated(_, let pin, let pinned):
            var list = pinsByConversation[pin.conversationID] ?? []
            list.removeAll { $0.messageID == pin.messageID }
            if pinned {
                list.append(pin)
            }
            pinsByConversation[pin.conversationID] = list

        case .readUpdated(_, let cursor):
            if currentMemberID == nil || cursor.memberID == currentMemberID {
                let nextSeq = max(readCursorByConversation[cursor.conversationID] ?? 0, cursor.seq)
                readCursorByConversation[cursor.conversationID] = nextSeq
                recomputeUnread(forConversation: cursor.conversationID)
                if let cache {
                    try? await cache.upsertReadCursor(cursor)
                }
            }

        case .threadReadUpdated(_, let cursor):
            if currentMemberID == nil || cursor.memberID == currentMemberID {
                let nextSeq = max(threadReadCursorByRoot[cursor.rootID] ?? 0, cursor.seq)
                threadReadCursorByRoot[cursor.rootID] = nextSeq
                recomputeThreadUnread(forRoot: cursor.rootID)
                if let cache {
                    try? await cache.upsertThreadReadCursor(cursor)
                }
            }

        case .workingUpdated(let indicator):
            applyWorkingIndicator(indicator)

        case .memberUpdated(_, let convID, let convMember):
            if var conv = conversationsByID[convID], !conv.memberIDs.contains(convMember.actor.id) {
                conv.memberIDs.append(convMember.actor.id)
                conversationsByID[convID] = conv
                if let cache { try? await cache.upsertConversations([conv]) }
            }
            if var existing = membersByID[convMember.actor.id] {
                existing.online = convMember.online
                membersByID[convMember.actor.id] = existing
            }

        case .memberRemoved(_, let convID, let convMember):
            if convMember.actor.id == currentMemberID {
                conversationsByID.removeValue(forKey: convID)
                messagesByConversation.removeValue(forKey: convID)
                unreadCountByConversation.removeValue(forKey: convID)
                if let cache { try? await cache.deleteConversation(id: convID) }
            } else if var conv = conversationsByID[convID] {
                conv.memberIDs.removeAll { $0 == convMember.actor.id }
                conversationsByID[convID] = conv
                if let cache { try? await cache.upsertConversations([conv]) }
            }

        case .directoryMemberUpdated(_, let member):
            membersByID[member.id] = member
            if member.id == currentMemberID {
                currentMember = member
            }
            if let cache { try? await cache.upsertMembers([member]) }

        case .conversationCreated(_, let conv), .conversationUpdated(_, let conv):
            var merged = conv
            if let existing = conversationsByID[conv.id] {
                if merged.memberIDs.isEmpty { merged.memberIDs = existing.memberIDs }
                if merged.lastMessageAt == nil { merged.lastMessageAt = existing.lastMessageAt }
                merged.lastReadSeq = max(merged.lastReadSeq, readCursorByConversation[conv.id] ?? existing.lastReadSeq)
                merged.unreadCount = unreadCountByConversation[conv.id] ?? existing.unreadCount
            }
            conversationsByID[conv.id] = merged
            if let cache { try? await cache.upsertConversations([merged]) }

        case .conversationDeleted(_, let conv):
            conversationsByID.removeValue(forKey: conv.id)
            messagesByConversation.removeValue(forKey: conv.id)
            unreadCountByConversation.removeValue(forKey: conv.id)
            if selectedConversationID == conv.id {
                selectedConversationID = nil
                activeThreadRootID = nil
            }
            if let cache { try? await cache.deleteConversation(id: conv.id) }

        case .unknown:
            break
        }
    }

    // MARK: - Working Indicator TTL Pruning

    public func pruneExpiredWorkingIndicators(at referenceDate: Date? = nil) {
        let current = referenceDate ?? now()
        var hasAnyRemaining = false
        for convID in Array(workingByConversation.keys) {
            let active = (workingByConversation[convID] ?? []).filter { $0.isActive(at: current) }
            if active.isEmpty {
                workingByConversation.removeValue(forKey: convID)
            } else {
                workingByConversation[convID] = active
                hasAnyRemaining = true
            }
        }
        if !hasAnyRemaining {
            workingPruneTask?.cancel()
            workingPruneTask = nil
        }
    }

    private func applyWorkingIndicator(_ indicator: IMV2WorkingIndicator) {
        let convID = indicator.conversationID
        guard !convID.isEmpty else { return }
        var list = workingByConversation[convID] ?? []
        list.removeAll { $0.actorID == indicator.actorID && $0.rootID == indicator.rootID }
        if indicator.isActive(at: now()) {
            list.append(indicator)
        }
        if list.isEmpty {
            workingByConversation.removeValue(forKey: convID)
        } else {
            workingByConversation[convID] = list
            scheduleWorkingPruneIfNeeded()
        }
    }

    private func scheduleWorkingPruneIfNeeded() {
        let allExpires = workingByConversation.values.flatMap { $0 }.compactMap(\.expiresAt)
        guard let soonest = allExpires.min() else { return }
        let delay = max(0.05, soonest.timeIntervalSince(now()) + 0.05)
        workingPruneTask?.cancel()
        workingPruneTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.sleep(delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.pruneExpiredWorkingIndicators()
            self.scheduleWorkingPruneIfNeeded()
        }
    }

    // MARK: - Message Merge & Unread Helpers

    private func upsertLocalMessage(_ message: IMV2Message) {
        if message.isVisibleInMainTimeline {
            var main = messagesByConversation[message.conversationID] ?? []
            replaceOrAppend(&main, message: message)
            messagesByConversation[message.conversationID] = Self.sortMessages(main)
        }
        if let rootID = message.rootID, !rootID.isEmpty {
            var replies = threadMessagesByRoot[rootID] ?? []
            replaceOrAppend(&replies, message: message)
            threadMessagesByRoot[rootID] = Self.sortMessages(replies)
        }
    }

    private func reconcileConfirmedMessage(_ message: IMV2Message) {
        var confirmed = message
        confirmed.deliveryState = .sent

        if confirmed.isVisibleInMainTimeline {
            var main = messagesByConversation[confirmed.conversationID] ?? []
            replaceOrAppend(&main, message: confirmed)
            messagesByConversation[confirmed.conversationID] = Self.sortMessages(main)
        }

        if let rootID = confirmed.rootID, !rootID.isEmpty {
            var replies = threadMessagesByRoot[rootID] ?? []
            replaceOrAppend(&replies, message: confirmed)
            threadMessagesByRoot[rootID] = Self.sortMessages(replies)
            updateParentThreadSummary(conversationID: confirmed.conversationID, rootID: rootID, latestReply: confirmed)
            recomputeThreadUnread(forRoot: rootID)
        }

        if var conv = conversationsByID[confirmed.conversationID] {
            if let existing = conv.lastMessageAt {
                conv.lastMessageAt = max(existing, confirmed.createdAt)
            } else {
                conv.lastMessageAt = confirmed.createdAt
            }
            conversationsByID[confirmed.conversationID] = conv
        }

        recomputeUnread(forConversation: confirmed.conversationID)
    }

    private func updateParentThreadSummary(conversationID: String, rootID: String, latestReply: IMV2Message) {
        guard var main = messagesByConversation[conversationID],
              let idx = main.firstIndex(where: { $0.id == rootID }) else { return }
        let liveReplies = (threadMessagesByRoot[rootID] ?? []).filter { !$0.isDeleted && $0.deliveryState == .sent }
        var root = main[idx]
        root.replyCount = max(root.replyCount, liveReplies.count)
        if !latestReply.isDeleted {
            if let prev = root.lastReplyAt {
                root.lastReplyAt = max(prev, latestReply.createdAt)
            } else {
                root.lastReplyAt = latestReply.createdAt
            }
        }
        main[idx] = root
        messagesByConversation[conversationID] = main
    }

    private func markOptimisticFailed(conversationID: String, rootID: String?, clientMsgID: String) {
        if var main = messagesByConversation[conversationID],
           let idx = main.firstIndex(where: { $0.clientMsgID == clientMsgID && $0.deliveryState == .sending }) {
            main[idx].deliveryState = .failed
            messagesByConversation[conversationID] = main
        }
        if let rootID, !rootID.isEmpty,
           var replies = threadMessagesByRoot[rootID],
           let idx = replies.firstIndex(where: { $0.clientMsgID == clientMsgID && $0.deliveryState == .sending }) {
            replies[idx].deliveryState = .failed
            threadMessagesByRoot[rootID] = replies
        }
    }

    private func updateExistingMessage(conversationID: String, messageID: String, mutate: (inout IMV2Message) -> Void) {
        var updatedMessage: IMV2Message?
        if var main = messagesByConversation[conversationID],
           let idx = main.firstIndex(where: { $0.id == messageID }) {
            mutate(&main[idx])
            updatedMessage = main[idx]
            messagesByConversation[conversationID] = main
        }
        for (rootID, var replies) in threadMessagesByRoot {
            if let idx = replies.firstIndex(where: { $0.id == messageID }) {
                mutate(&replies[idx])
                updatedMessage = replies[idx]
                threadMessagesByRoot[rootID] = replies
            }
        }
        if let updatedMessage, let cache {
            Task { try? await cache.upsertMessage(updatedMessage) }
        }
    }

    private func mergeMainMessages(_ remote: [IMV2Message], conversationID: String) {
        var list = messagesByConversation[conversationID] ?? []
        for msg in remote where msg.isVisibleInMainTimeline {
            replaceOrAppend(&list, message: msg)
        }
        messagesByConversation[conversationID] = Self.sortMessages(list)
    }

    private func mergeThreadMessages(_ remote: [IMV2Message], rootID: String) {
        var list = threadMessagesByRoot[rootID] ?? []
        for msg in remote {
            replaceOrAppend(&list, message: msg)
        }
        threadMessagesByRoot[rootID] = Self.sortMessages(list)
    }

    private func replaceOrAppend(_ list: inout [IMV2Message], message: IMV2Message) {
        if let idx = list.firstIndex(where: { $0.id == message.id }) {
            list[idx] = message
            return
        }
        if !message.clientMsgID.isEmpty,
           let idx = list.firstIndex(where: { $0.clientMsgID == message.clientMsgID }) {
            list[idx] = message
            return
        }
        list.append(message)
    }

    private static func sortMessages(_ list: [IMV2Message]) -> [IMV2Message] {
        list.sorted { lhs, rhs in
            let lhsConfirmed = lhs.seq > 0
            let rhsConfirmed = rhs.seq > 0
            if lhsConfirmed != rhsConfirmed { return lhsConfirmed }
            if lhs.seq != rhs.seq { return lhs.seq < rhs.seq }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id < rhs.id
        }
    }

    /// Computes main-timeline unread count for `conversationID`.
    /// Thread-only replies (`rootID != nil && !alsoSend`) are never double-counted here.
    private func recomputeUnread(forConversation conversationID: String) {
        let cursor = readCursorByConversation[conversationID] ?? 0
        let me = currentMemberID
        let count = (messagesByConversation[conversationID] ?? []).reduce(into: 0) { acc, msg in
            guard msg.deliveryState == .sent,
                  !msg.isDeleted,
                  msg.isVisibleInMainTimeline,
                  msg.seq > cursor,
                  msg.sender.id != me else { return }
            acc += 1
        }
        unreadCountByConversation[conversationID] = count
        if var conv = conversationsByID[conversationID] {
            conv.unreadCount = count
            conv.lastReadSeq = cursor
            conversationsByID[conversationID] = conv
        }
    }

    private func recomputeThreadUnread(forRoot rootID: String) {
        let cursor = threadReadCursorByRoot[rootID] ?? 0
        let me = currentMemberID
        let count = (threadMessagesByRoot[rootID] ?? []).reduce(into: 0) { acc, msg in
            guard msg.deliveryState == .sent,
                  !msg.isDeleted,
                  msg.seq > cursor,
                  msg.sender.id != me else { return }
            acc += 1
        }
        threadUnreadCountByRoot[rootID] = count
    }

    // MARK: - Auth Circuit Breaker & Error Mapping

    private func activeClient() -> IMV2APIClient? {
        guard case .authenticated = authState else { return nil }
        return apiClient
    }

    private func handleError(_ error: Error) async {
        let apiError = mapError(error)
        lastError = apiError
        if apiError.isPermanentAuthFailure {
            await tripAuthCircuitBreaker(apiError)
        }
    }

    private func tripAuthCircuitBreaker(_ error: IMV2APIError) async {
        wsTask?.cancel()
        wsTask = nil
        if let wsClient {
            await wsClient.disconnect()
            self.wsClient = nil
        }
        apiClient = nil
        connectionState = .authFailed(error)
        authState = .revoked(error)
        lastError = error
    }

    private func mapError(_ error: Error) -> IMV2APIError {
        if let apiError = error as? IMV2APIError {
            return apiError
        }
        return .networkUnavailable(message: error.localizedDescription)
    }
}

import CryptoKit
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

/// One push-notification tap to mirror into navigation. `id` changes on every
/// tap so the same route opened twice still navigates.
public struct IMV2DeepLinkRequest: Sendable, Equatable {
    public let id: UUID
    public let route: IMV2PushRoute

    public init(id: UUID = UUID(), route: IMV2PushRoute) {
        self.id = id
        self.route = route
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
    /// Replies only (`root_id == R`), oldest first. The root itself is in `threadRootsByID`.
    public private(set) var threadMessagesByRoot: [String: [IMV2Message]] = [:]
    /// Thread roots by ID, from `GET /v2/messages?root_id=` or `GET /v2/message`.
    public private(set) var threadRootsByID: [String: IMV2Message] = [:]
    /// Roots whose replies were fetched from the server this session: their
    /// reply count is the live count of loaded replies.
    public private(set) var loadedThreadRoots: Set<String> = []
    /// Followed threads by root ID (`GET /v2/threads/follows`).
    public private(set) var threadFollowsByRoot: [String: IMV2ThreadFollow] = [:]
    /// Conversation members (`GET /v2/members`). Presence is not taken from here.
    public private(set) var conversationMembersByConversation: [String: [IMV2ConversationMember]] = [:]
    /// Messages fetched one by one (`GET /v2/message`) for Later and deep links.
    public private(set) var fetchedMessagesByID: [String: IMV2Message] = [:]
    /// The workspace display name from `GET /v1/me` (persisted for the next launch).
    public private(set) var workspaceName: String?
    /// Conversations whose read cursor was fetched from the server (or could
    /// not be, offline) since launch: the "New" line is only placed after that.
    public private(set) var syncedReadCursorConversations: Set<String> = []
    /// Threads whose read cursor was fetched from the server since launch.
    public private(set) var syncedThreadReadCursorRoots: Set<String> = []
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
    /// The last consumed push route, for the UI to mirror into navigation.
    public private(set) var deepLinkRequest: IMV2DeepLinkRequest?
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
    /// Replies already counted into a not-loaded root's `replyCount` (created / deleted).
    @ObservationIgnored private var countedReplyIDsByRoot: [String: Set<String>] = [:]
    @ObservationIgnored private var countedDeletedReplyIDsByRoot: [String: Set<String>] = [:]
    @ObservationIgnored private let attachmentCacheDirectory: URL?
    @ObservationIgnored private let attachmentMemoryCache = NSCache<NSString, NSData>()
    @ObservationIgnored private var attachmentDownloads: [String: Task<Data, Error>] = [:]
    @ObservationIgnored private var messageFetches: [String: Task<IMV2Message?, Never>] = [:]
    /// Parallel requests while hydrating conversations in `refreshAll()`.
    @ObservationIgnored public var hydrationConcurrency = 4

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
        },
        attachmentCacheDirectory: URL? = IMV2Store.defaultAttachmentCacheDirectory()
    ) {
        self.attachmentCacheDirectory = attachmentCacheDirectory
        attachmentMemoryCache.totalCostLimit = 48 * 1024 * 1024
        self.credentialStore = credentialStore
        self.cache = cache
        self.transport = transport
        self.webSocketFactory = webSocketFactory
        self.webSocketConfig = webSocketConfig
        self.now = now
        self.sleep = sleep
    }

    public static let workspaceNameKey = "workspace_name"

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
            if let name = try await cache.loadMetadata(key: Self.workspaceNameKey), !name.isEmpty {
                workspaceName = name
            }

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
        threadRootsByID = [:]
        loadedThreadRoots = []
        threadFollowsByRoot = [:]
        conversationMembersByConversation = [:]
        fetchedMessagesByID = [:]
        workspaceName = nil
        syncedReadCursorConversations = []
        syncedThreadReadCursorRoots = []
        countedReplyIDsByRoot = [:]
        countedDeletedReplyIDsByRoot = [:]
        clearAttachmentCache()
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
        deepLinkRequest = nil
        lastError = nil
        lastEventSeq = 0
    }

    // MARK: - Sync & Realtime

    /// Pulls the directory, conversations and, for every active conversation
    /// (bounded parallel), its members, latest main-timeline messages, read
    /// cursor and saved items, plus thread follows and the latest event seq.
    /// That feeds unread counts, DM previews, Activity, Threads and Later
    /// without opening each conversation first.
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
            if let name = me.workspaceName, !name.isEmpty {
                workspaceName = name
                if let cache { try? await cache.setMetadata(key: Self.workspaceNameKey, value: name) }
            }

            // Presence (`online`) comes from the V1 directory only.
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

            let active = nextConvs.values.filter { !$0.isArchived }.map(\.id).sorted()
            let hydrated = await Self.hydrate(
                conversationIDs: active,
                client: effectiveClient,
                concurrency: max(1, hydrationConcurrency)
            )
            await applyHydration(hydrated)

            if let follows = try? await effectiveClient.listThreadFollows() {
                var map: [String: IMV2ThreadFollow] = [:]
                for follow in follows where follow.following && !follow.rootID.isEmpty {
                    map[follow.rootID] = follow
                }
                threadFollowsByRoot = map
            }

            if let latest = try? await effectiveClient.latestEventSeq(), latest > lastEventSeq {
                lastEventSeq = latest
                if let cache { try? await cache.setLastEventSeq(latest) }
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

    /// One conversation's hydration results; `nil` fields failed and keep the local state.
    struct ConversationHydration: Sendable {
        let conversationID: String
        var members: [IMV2ConversationMember]?
        var messages: [IMV2Message]?
        var readCursor: IMV2ReadCursor?
        var saved: [IMV2SavedItem]?
        var authFailure: IMV2APIError?
    }

    /// Messages fetched per conversation while hydrating (the newest ones).
    static let hydrationMessageLimit = 100

    nonisolated private static func hydrate(
        conversationIDs: [String],
        client: IMV2APIClient,
        concurrency: Int
    ) async -> [ConversationHydration] {
        await withTaskGroup(of: ConversationHydration.self) { group in
            var results: [ConversationHydration] = []
            var iterator = conversationIDs.makeIterator()
            func addNext() -> Bool {
                guard let convID = iterator.next() else { return false }
                group.addTask { await hydrateOne(conversationID: convID, client: client) }
                return true
            }
            for _ in 0..<concurrency {
                if !addNext() { break }
            }
            while let result = await group.next() {
                results.append(result)
                _ = addNext()
            }
            return results
        }
    }

    nonisolated private static func hydrateOne(conversationID: String, client: IMV2APIClient) async -> ConversationHydration {
        var result = ConversationHydration(conversationID: conversationID)
        func note(_ error: Error) {
            if let apiError = error as? IMV2APIError, apiError.isPermanentAuthFailure {
                result.authFailure = apiError
            }
        }
        do { result.members = try await client.listConversationMembers(conversationID: conversationID) } catch { note(error) }
        do {
            result.messages = try await client.listMessages(conversationID: conversationID, rootID: nil, limit: hydrationMessageLimit)
        } catch { note(error) }
        do { result.readCursor = try await client.getReadCursor(conversationID: conversationID) } catch { note(error) }
        do { result.saved = try await client.listLater(conversationID: conversationID) } catch { note(error) }
        return result
    }

    private func applyHydration(_ results: [ConversationHydration]) async {
        if let authFailure = results.compactMap(\.authFailure).first {
            await tripAuthCircuitBreaker(authFailure)
            return
        }
        var savedByConversation: [String: [IMV2SavedItem]] = [:]
        var allMessages: [IMV2Message] = []
        var cursors: [IMV2ReadCursor] = []
        for result in results {
            let convID = result.conversationID
            if let members = result.members {
                conversationMembersByConversation[convID] = members
                if var conv = conversationsByID[convID] {
                    let ids = members.map(\.actor.id)
                    if !ids.isEmpty, Set(ids) != Set(conv.memberIDs) {
                        conv.memberIDs = ids
                        conversationsByID[convID] = conv
                    }
                }
            }
            if let messages = result.messages {
                mergeMainMessages(messages, conversationID: convID)
                // Roots seen in the timeline are also the thread roots.
                for message in messages where !message.isThreadReply && message.replyCount > 0 {
                    threadRootsByID[message.id] = message
                }
                allMessages.append(contentsOf: messages)
                if let newest = messages.map(\.createdAt).max(), var conv = conversationsByID[convID] {
                    conv.lastMessageAt = max(conv.lastMessageAt ?? newest, newest)
                    conversationsByID[convID] = conv
                }
            }
            if let cursor = result.readCursor {
                readCursorByConversation[convID] = max(readCursorByConversation[convID] ?? 0, cursor.seq)
                cursors.append(cursor)
                syncedReadCursorConversations.insert(convID)
            }
            if let saved = result.saved {
                savedByConversation[convID] = saved.filter { $0.memberID.isEmpty || $0.memberID == currentMemberID }
            }
            recomputeUnread(forConversation: convID)
        }
        if !savedByConversation.isEmpty {
            var next = savedItems.filter { savedByConversation[$0.conversationID] == nil }
            for items in savedByConversation.values {
                next.append(contentsOf: items)
            }
            savedItems = next.sorted { $0.createdAt > $1.createdAt }
        }
        if let cache {
            if !allMessages.isEmpty { try? await cache.upsertMessages(allMessages) }
            for cursor in cursors { try? await cache.upsertReadCursor(cursor) }
            if !savedByConversation.isEmpty { try? await cache.replaceSavedItems(savedItems) }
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

    /// Selects a conversation and loads its timeline. `preserveThread` keeps
    /// the open thread (a jump straight into another conversation's thread).
    public func selectConversation(_ conversationID: String?, preserveThread: Bool = false) async {
        selectedConversationID = conversationID
        if !preserveThread {
            activeThreadRootID = nil
        }
        guard let conversationID else { return }
        await loadConversationMessages(conversationID: conversationID)
    }

    public func openThread(conversationID: String, rootID: String) async {
        selectedConversationID = conversationID
        activeThreadRootID = rootID
        await loadThread(conversationID: conversationID, rootID: rootID)
    }

    /// Fetches a thread without changing the selection.
    ///
    /// `GET /v2/messages?root_id=R` returns the root (`id == R`, no root) and
    /// its replies (`root_id == R`): the root goes to `threadRootsByID` (and the
    /// conversation timeline when loaded), only the replies to `threadMessagesByRoot`.
    public func loadThread(conversationID: String, rootID: String) async {
        if threadMessagesByRoot[rootID] == nil,
           let cache, let cached = try? await cache.loadMessages(conversationID: conversationID, rootID: rootID), !cached.isEmpty {
            threadMessagesByRoot[rootID] = Self.sortMessages(cached.filter { $0.rootID == rootID && $0.id != rootID })
            recomputeThreadUnread(forRoot: rootID)
        }

        guard let client = activeClient() else {
            syncedThreadReadCursorRoots.insert(rootID)
            return
        }
        do {
            let page = try await client.listMessages(conversationID: conversationID, rootID: rootID)
            let split = Self.splitThreadPage(page, rootID: rootID)
            if let root = split.root {
                applyThreadRoot(root)
            }
            replaceThreadReplies(split.replies, rootID: rootID)
            loadedThreadRoots.insert(rootID)
            countedReplyIDsByRoot[rootID] = nil
            countedDeletedReplyIDsByRoot[rootID] = nil
            refreshRootReplyCount(conversationID: conversationID, rootID: rootID)
            if let cache {
                try? await cache.upsertMessages(page)
            }
            if let cursor = try? await client.getThreadReadCursor(conversationID: conversationID, rootID: rootID) {
                threadReadCursorByRoot[rootID] = max(threadReadCursorByRoot[rootID] ?? 0, cursor.seq)
                if let cache {
                    try? await cache.upsertThreadReadCursor(cursor)
                }
            }
            syncedThreadReadCursorRoots.insert(rootID)
            recomputeThreadUnread(forRoot: rootID)
            if threadRoot(conversationID: conversationID, rootID: rootID) == nil {
                _ = await threadRootMessage(conversationID: conversationID, rootID: rootID)
            }
        } catch {
            syncedThreadReadCursorRoots.insert(rootID)
            await handleError(error)
        }
    }

    /// Splits a `root_id=R` page into the root and the replies whose `root_id` is R.
    public nonisolated static func splitThreadPage(_ page: [IMV2Message], rootID: String) -> (root: IMV2Message?, replies: [IMV2Message]) {
        let root = page.first { $0.id == rootID && !$0.isThreadReply }
        let replies = page.filter { $0.id != rootID && $0.rootID == rootID }
        return (root, replies)
    }

    /// The thread root if it is already known (timeline, thread page, or fetched).
    public func threadRoot(conversationID: String, rootID: String) -> IMV2Message? {
        if let main = messagesByConversation[conversationID]?.first(where: { $0.id == rootID }) {
            return main
        }
        if let root = threadRootsByID[rootID] { return root }
        if let fetched = fetchedMessagesByID[rootID], fetched.conversationID == conversationID { return fetched }
        return nil
    }

    /// The thread root, fetched with `GET /v2/message` when it is not loaded
    /// (deep links, threads older than the loaded timeline). `nil` when the
    /// server doesn't have it either.
    public func threadRootMessage(conversationID: String, rootID: String) async -> IMV2Message? {
        if let known = threadRoot(conversationID: conversationID, rootID: rootID) {
            return known
        }
        guard let fetched = await fetchMessage(conversationID: conversationID, messageID: rootID) else {
            return nil
        }
        if !fetched.isThreadReply {
            applyThreadRoot(fetched)
        }
        return fetched
    }

    /// A message from any loaded list, or fetched with `GET /v2/message`
    /// (saved items older than the loaded timeline).
    @discardableResult
    public func hydrateMessage(conversationID: String, messageID: String) async -> IMV2Message? {
        if let known = message(id: messageID, conversationID: conversationID) {
            return known
        }
        return await fetchMessage(conversationID: conversationID, messageID: messageID)
    }

    /// Finds a message in the timeline, thread roots, loaded threads, or one-off fetches.
    public func message(id: String, conversationID: String) -> IMV2Message? {
        if let found = messagesByConversation[conversationID]?.first(where: { $0.id == id }) {
            return found
        }
        if let root = threadRootsByID[id] { return root }
        for replies in threadMessagesByRoot.values {
            if let found = replies.first(where: { $0.id == id }) { return found }
        }
        return fetchedMessagesByID[id]
    }

    private func fetchMessage(conversationID: String, messageID: String) async -> IMV2Message? {
        guard let client = activeClient() else { return nil }
        let key = "\(conversationID)|\(messageID)"
        if let running = messageFetches[key] {
            return await running.value
        }
        let task = Task<IMV2Message?, Never> {
            do {
                return try await client.getMessage(conversationID: conversationID, messageID: messageID)
            } catch {
                await self.handleError(error)
                return nil
            }
        }
        messageFetches[key] = task
        let result = await task.value
        messageFetches[key] = nil
        if let result {
            fetchedMessagesByID[result.id] = result
            if let cache { try? await cache.upsertMessage(result) }
        }
        return result
    }

    private func applyThreadRoot(_ root: IMV2Message) {
        var merged = root
        merged.deliveryState = .sent
        threadRootsByID[root.id] = merged
        if var main = messagesByConversation[root.conversationID], merged.isVisibleInMainTimeline {
            replaceOrAppend(&main, message: merged)
            messagesByConversation[root.conversationID] = Self.sortMessages(main)
        }
    }

    /// Replaces a thread's replies with the server page, keeping local sends
    /// that are still pending or failed.
    private func replaceThreadReplies(_ replies: [IMV2Message], rootID: String) {
        var list = replies.map { reply -> IMV2Message in
            var copy = reply
            copy.deliveryState = .sent
            return copy
        }
        let serverClientIDs = Set(replies.map(\.clientMsgID).filter { !$0.isEmpty })
        for local in threadMessagesByRoot[rootID] ?? [] where local.deliveryState != .sent {
            if local.clientMsgID.isEmpty || !serverClientIDs.contains(local.clientMsgID) {
                list.append(local)
            }
        }
        threadMessagesByRoot[rootID] = Self.sortMessages(list)
    }

    public func closeThread() {
        activeThreadRootID = nil
    }

    private func loadConversationMessages(conversationID: String) async {
        if let cache, let cached = try? await cache.loadMessages(conversationID: conversationID, rootID: nil), !cached.isEmpty {
            messagesByConversation[conversationID] = Self.sortMessages(cached)
            recomputeUnread(forConversation: conversationID)
        }

        guard let client = activeClient() else {
            syncedReadCursorConversations.insert(conversationID)
            return
        }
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
            syncedReadCursorConversations.insert(conversationID)
            if let working = try? await client.listWorking(conversationID: conversationID) {
                workingByConversation[conversationID] = working.filter { $0.isActive(at: now()) }
                scheduleWorkingPruneIfNeeded()
            }
            recomputeUnread(forConversation: conversationID)
        } catch {
            syncedReadCursorConversations.insert(conversationID)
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
            reconcileConfirmedMessage(confirmed, replyChange: .created)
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
            var deletedReply: IMV2Message?
            updateExistingMessage(conversationID: conversationID, messageID: messageID) { msg in
                msg.body = ""
                msg.mentions = []
                msg.attachments = []
                msg.deletedAt = now()
                if msg.isThreadReply { deletedReply = msg }
            }
            if let deletedReply, let rootID = deletedReply.rootID {
                applyReplyCountChange(.deleted, reply: deletedReply, rootID: rootID)
                recomputeThreadUnread(forRoot: rootID)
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
            let members = memberIDs.map { IMV2Actor(kind: actorKind(forMemberID: $0), id: $0) }
            let conv = try await client.createChannel(name: name, topic: topic, discoverable: discoverable, members: members)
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

    /// Marks a saved item done (Later > Completed) or reopens it. `itemID` is `IMV2SavedItem.id`.
    public func setLaterDone(itemID: String, done: Bool) async throws {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        guard let index = savedItems.firstIndex(where: { $0.id == itemID }) else {
            throw IMV2APIError.notFound(message: "That saved item is gone.")
        }
        let item = savedItems[index]
        let previous = item.done
        savedItems[index].done = done
        do {
            try await client.setLaterDone(conversationID: item.conversationID, messageID: item.messageID, done: done)
            if let cache { try? await cache.replaceSavedItems(savedItems) }
        } catch {
            if let idx = savedItems.firstIndex(where: { $0.id == itemID }) {
                savedItems[idx].done = previous
            }
            await handleError(error)
            throw mapError(error)
        }
    }

    // MARK: - Thread Follows

    public func isFollowingThread(rootID: String) -> Bool {
        threadFollowsByRoot[rootID]?.following == true
    }

    /// Follows or unfollows a thread (`POST /v2/threads/follow`), optimistically.
    public func setThreadFollow(conversationID: String, rootID: String, following: Bool) async throws {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        let previous = threadFollowsByRoot[rootID]
        if following {
            threadFollowsByRoot[rootID] = IMV2ThreadFollow(
                conversationID: conversationID,
                rootID: rootID,
                memberID: client.credentials.memberID,
                following: true,
                updatedAt: now()
            )
        } else {
            threadFollowsByRoot.removeValue(forKey: rootID)
        }
        do {
            try await client.followThread(conversationID: conversationID, rootID: rootID, following: following)
        } catch {
            threadFollowsByRoot[rootID] = previous
            await handleError(error)
            throw mapError(error)
        }
    }

    // MARK: - Attachments

    /// Attachment bytes, from memory, then disk, then `GET /v2/attachments/download`.
    public func attachmentData(conversationID: String, attachmentID: String) async throws -> Data {
        let key = attachmentID as NSString
        if let cached = attachmentMemoryCache.object(forKey: key) {
            return cached as Data
        }
        if let url = attachmentFileURL(attachmentID), let onDisk = try? Data(contentsOf: url) {
            attachmentMemoryCache.setObject(onDisk as NSData, forKey: key, cost: onDisk.count)
            return onDisk
        }
        if let running = attachmentDownloads[attachmentID] {
            return try await running.value
        }
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        let task = Task<Data, Error> {
            try await client.downloadAttachment(conversationID: conversationID, attachmentID: attachmentID).data
        }
        attachmentDownloads[attachmentID] = task
        defer { attachmentDownloads[attachmentID] = nil }
        do {
            let data = try await task.value
            storeAttachment(data, attachmentID: attachmentID)
            return data
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    /// Uploads a file for the next message (`POST /v2/attachments/upload`) and
    /// keeps its bytes in the cache so the sent message shows it at once.
    public func uploadAttachment(
        conversationID: String,
        filename: String,
        contentType: String,
        data: Data
    ) async throws -> IMV2Attachment {
        guard let client = activeClient() else {
            throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
        }
        do {
            var attachment = try await client.uploadAttachment(
                conversationID: conversationID,
                filename: filename,
                contentType: contentType,
                data: data
            )
            if attachment.name.isEmpty { attachment.name = filename }
            if attachment.contentType.isEmpty { attachment.contentType = contentType }
            if attachment.size <= 0 { attachment.size = Int64(data.count) }
            storeAttachment(data, attachmentID: attachment.id)
            return attachment
        } catch {
            await handleError(error)
            throw mapError(error)
        }
    }

    /// `Caches/imv2-attachments` (purgeable by the system).
    public nonisolated static func defaultAttachmentCacheDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("imv2-attachments", isDirectory: true)
    }

    private func storeAttachment(_ data: Data, attachmentID: String) {
        attachmentMemoryCache.setObject(data as NSData, forKey: attachmentID as NSString, cost: data.count)
        guard let url = attachmentFileURL(attachmentID) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func attachmentFileURL(_ attachmentID: String) -> URL? {
        guard let attachmentCacheDirectory, !attachmentID.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data(attachmentID.utf8)).map { String(format: "%02x", $0) }.joined()
        return attachmentCacheDirectory.appendingPathComponent(digest, isDirectory: false)
    }

    private func clearAttachmentCache() {
        attachmentMemoryCache.removeAllObjects()
        for task in attachmentDownloads.values { task.cancel() }
        attachmentDownloads = [:]
        if let attachmentCacheDirectory {
            try? FileManager.default.removeItem(at: attachmentCacheDirectory)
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

    /// Opens the pending push route (its thread or conversation) and publishes
    /// it as `deepLinkRequest` so the UI navigates there.
    @discardableResult
    public func consumePendingDeepLinkRoute() async -> IMV2PushRoute? {
        guard let route = pendingDeepLinkRoute else { return nil }
        pendingDeepLinkRoute = nil
        deepLinkRequest = IMV2DeepLinkRequest(route: route)
        if let rootID = route.rootID, !rootID.isEmpty {
            if selectedConversationID != route.conversationID {
                await selectConversation(route.conversationID, preserveThread: true)
            }
            await openThread(conversationID: route.conversationID, rootID: rootID)
        } else {
            await selectConversation(route.conversationID)
        }
        return route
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
            reconcileConfirmedMessage(message, replyChange: .created)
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
            reconcileConfirmedMessage(tombstone, replyChange: .deleted)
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
            // Presence comes from `GET /v1/members` only: a V2 member event
            // carries `online: false` for everyone and must not clear it.
            var members = conversationMembersByConversation[convID] ?? []
            members.removeAll { $0.actor.id == convMember.actor.id }
            members.append(convMember)
            conversationMembersByConversation[convID] = members

        case .memberRemoved(_, let convID, let convMember):
            if convMember.actor.id == currentMemberID {
                conversationsByID.removeValue(forKey: convID)
                messagesByConversation.removeValue(forKey: convID)
                unreadCountByConversation.removeValue(forKey: convID)
                if let cache { try? await cache.deleteConversation(id: convID) }
            } else if var conv = conversationsByID[convID] {
                conversationMembersByConversation[convID]?.removeAll { $0.actor.id == convMember.actor.id }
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

    /// How a confirmed message changes its thread root's reply count.
    enum ReplyCountChange {
        case none
        case created
        case deleted
    }

    private func reconcileConfirmedMessage(_ message: IMV2Message, replyChange: ReplyCountChange = .none) {
        var confirmed = message
        confirmed.deliveryState = .sent

        if confirmed.isVisibleInMainTimeline {
            var main = messagesByConversation[confirmed.conversationID] ?? []
            replaceOrAppend(&main, message: confirmed)
            messagesByConversation[confirmed.conversationID] = Self.sortMessages(main)
        }
        if threadRootsByID[confirmed.id] != nil {
            threadRootsByID[confirmed.id] = confirmed
        }
        if fetchedMessagesByID[confirmed.id] != nil {
            fetchedMessagesByID[confirmed.id] = confirmed
        }

        if let rootID = confirmed.rootID, !rootID.isEmpty {
            let wasKnown = threadMessagesByRoot[rootID]?.contains(where: { $0.id == confirmed.id }) == true
            var replies = threadMessagesByRoot[rootID] ?? []
            replaceOrAppend(&replies, message: confirmed)
            threadMessagesByRoot[rootID] = Self.sortMessages(replies)
            switch replyChange {
            case .created where !wasKnown:
                applyReplyCountChange(.created, reply: confirmed, rootID: rootID)
            case .deleted:
                applyReplyCountChange(.deleted, reply: confirmed, rootID: rootID)
            default:
                refreshRootReplyCount(conversationID: confirmed.conversationID, rootID: rootID)
            }
            recomputeThreadUnread(forRoot: rootID)
        }

        if var conv = conversationsByID[confirmed.conversationID], !confirmed.isDeleted {
            if let existing = conv.lastMessageAt {
                conv.lastMessageAt = max(existing, confirmed.createdAt)
            } else {
                conv.lastMessageAt = confirmed.createdAt
            }
            conversationsByID[confirmed.conversationID] = conv
        }

        recomputeUnread(forConversation: confirmed.conversationID)
    }

    /// Keeps a root's `replyCount` right:
    /// - loaded thread: the live count of loaded replies;
    /// - not loaded: +1 per confirmed new reply and −1 per deleted one
    ///   (each reply ID counted once, never below 0).
    private func applyReplyCountChange(_ change: ReplyCountChange, reply: IMV2Message, rootID: String) {
        let conversationID = reply.conversationID
        if loadedThreadRoots.contains(rootID) {
            refreshRootReplyCount(conversationID: conversationID, rootID: rootID, latestReply: reply)
            return
        }
        var delta = 0
        switch change {
        case .created:
            guard reply.deliveryState == .sent || reply.seq > 0, !reply.isDeleted else { break }
            if countedReplyIDsByRoot[rootID, default: []].insert(reply.id).inserted {
                delta = 1
            }
        case .deleted:
            if countedDeletedReplyIDsByRoot[rootID, default: []].insert(reply.id).inserted {
                delta = -1
            }
        case .none:
            break
        }
        mutateRoot(conversationID: conversationID, rootID: rootID) { root in
            root.replyCount = max(0, root.replyCount + delta)
            if change == .created, !reply.isDeleted {
                root.lastReplyAt = max(root.lastReplyAt ?? reply.createdAt, reply.createdAt)
            }
        }
    }

    /// For a loaded thread, sets the root's count to the live reply count.
    private func refreshRootReplyCount(conversationID: String, rootID: String, latestReply: IMV2Message? = nil) {
        guard loadedThreadRoots.contains(rootID) else { return }
        let live = (threadMessagesByRoot[rootID] ?? []).filter { !$0.isDeleted && $0.deliveryState == .sent && $0.rootID == rootID }
        let latest = live.map(\.createdAt).max()
        mutateRoot(conversationID: conversationID, rootID: rootID) { root in
            root.replyCount = live.count
            if let latest {
                root.lastReplyAt = max(root.lastReplyAt ?? latest, latest)
            }
        }
    }

    private func mutateRoot(conversationID: String, rootID: String, _ mutate: (inout IMV2Message) -> Void) {
        if var main = messagesByConversation[conversationID],
           let idx = main.firstIndex(where: { $0.id == rootID }) {
            mutate(&main[idx])
            messagesByConversation[conversationID] = main
        }
        if var root = threadRootsByID[rootID] {
            mutate(&root)
            threadRootsByID[rootID] = root
        }
        if var fetched = fetchedMessagesByID[rootID] {
            mutate(&fetched)
            fetchedMessagesByID[rootID] = fetched
        }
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
            if threadRootsByID[msg.id] != nil {
                threadRootsByID[msg.id] = msg
            }
        }
        messagesByConversation[conversationID] = Self.sortMessages(list)
        for msg in remote where loadedThreadRoots.contains(msg.id) {
            refreshRootReplyCount(conversationID: conversationID, rootID: msg.id)
        }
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

    /// `.bot` for directory bots, otherwise `.human`.
    func actorKind(forMemberID memberID: String) -> IMV2ActorKind {
        membersByID[memberID]?.isBot == true ? .bot : .human
    }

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

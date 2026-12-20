import Foundation

// MARK: - API Errors

public enum IMV2APIError: Error, Sendable, Equatable {
    case invalidURL(String)
    case encodingFailed(String)
    case decodingFailed(String)
    case unauthorized(code: String?, message: String)
    case deviceRevoked(message: String)
    case memberOffboarded(message: String)
    case forbiddenLocalOnly(message: String)
    case forbidden(code: String?, message: String)
    case notFound(message: String)
    case conflict(code: String?, message: String)
    case rateLimited(retryAfterSeconds: Int?, message: String)
    case payloadTooLarge(message: String)
    case invalidArgument(message: String)
    case networkUnavailable(message: String)
    case serverError(statusCode: Int, code: String?, message: String)

    /// True when the current device credentials can no longer authenticate and reconnect loops must stop.
    public var isPermanentAuthFailure: Bool {
        switch self {
        case .deviceRevoked, .memberOffboarded:
            return true
        case .unauthorized(let code, _):
            if let code = code?.uppercased(),
               code == "AUTH_TIMESTAMP_SKEW" || code == "AUTH_NONCE_REPLAY" {
                return false
            }
            return true
        default:
            return false
        }
    }

    public var userFacingMessage: String {
        switch self {
        case .invalidURL(let msg),
             .encodingFailed(let msg),
             .decodingFailed(let msg),
             .unauthorized(_, let msg),
             .deviceRevoked(let msg),
             .memberOffboarded(let msg),
             .forbiddenLocalOnly(let msg),
             .forbidden(_, let msg),
             .notFound(let msg),
             .conflict(_, let msg),
             .rateLimited(_, let msg),
             .payloadTooLarge(let msg),
             .invalidArgument(let msg),
             .networkUnavailable(let msg),
             .serverError(_, _, let msg):
            return msg
        }
    }
}

// MARK: - Injectable HTTP Transport

public protocol IMV2HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public final class URLSessionIMV2Transport: IMV2HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw IMV2APIError.networkUnavailable(message: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw IMV2APIError.networkUnavailable(message: "Non-HTTP response received.")
        }
        return (data, http)
    }
}

// MARK: - Attachment Download Result

public struct IMV2AttachmentDownload: Sendable, Equatable {
    public var attachment: IMV2Attachment
    public var data: Data

    public init(attachment: IMV2Attachment, data: Data) {
        self.attachment = attachment
        self.data = data
    }
}

// MARK: - IM V2 API Client

public final class IMV2APIClient: Sendable {
    public let credentials: IMV2SessionCredentials
    private let transport: any IMV2HTTPTransport
    private let now: @Sendable () -> Date

    public init(
        credentials: IMV2SessionCredentials,
        transport: any IMV2HTTPTransport = URLSessionIMV2Transport(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.credentials = credentials
        self.transport = transport
        self.now = now
    }

    private var selfActor: IMV2Actor {
        IMV2Actor(kind: .human, id: credentials.memberID, hostID: credentials.deviceID)
    }

    // MARK: - Enrollment (Unauthenticated POST /v1/enroll)

    /// Generates an Ed25519 keypair, enrolls the iOS device via `POST /v1/enroll`,
    /// and optionally resolves `company_id` via `GET /v1/me`.
    public static func enroll(
        serverURL: URL,
        inviteCode: String,
        deviceLabel: String,
        transport: any IMV2HTTPTransport = URLSessionIMV2Transport(),
        resolveCompany: Bool = true,
        now: @escaping @Sendable () -> Date = Date.init
    ) async throws -> (credentials: IMV2SessionCredentials, enrollment: IMV2EnrollmentResult, me: IMV2MeResponse?) {
        let trimmedCode = inviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCode.isEmpty else {
            throw IMV2APIError.invalidArgument(message: "Enrollment code is required.")
        }
        let trimmedLabel = deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLabel.isEmpty else {
            throw IMV2APIError.invalidArgument(message: "Device label is required.")
        }

        let signingKey = IMV2SigningKey()
        let url = try buildURL(base: serverURL, path: "/v1/enroll", queryItems: [])

        struct EnrollBody: Encodable {
            let enrollmentCode: String
            let publicKey: String
            let deviceLabel: String
            let platform: String

            enum CodingKeys: String, CodingKey {
                case enrollmentCode = "enrollment_code"
                case publicKey = "public_key"
                case deviceLabel = "device_label"
                case platform
            }
        }

        let bodyData = try encodeJSON(EnrollBody(
            enrollmentCode: trimmedCode,
            publicKey: signingKey.publicKeyBase64URL,
            deviceLabel: trimmedLabel,
            platform: IMV2DevicePlatform.ios.rawValue
        ))

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await transport.data(for: request)
        try validateHTTPResponse(response, data: data)
        let enrollment: IMV2EnrollmentResult = try decodeJSON(IMV2EnrollmentResult.self, from: data)

        var creds = IMV2SessionCredentials(
            serverURL: normalizeServerURL(serverURL),
            deviceID: enrollment.deviceID,
            deviceLabel: trimmedLabel,
            memberID: enrollment.memberID,
            companyID: "",
            privateKeyRaw: signingKey.rawRepresentation
        )

        var meResponse: IMV2MeResponse?
        if resolveCompany {
            let authedClient = IMV2APIClient(credentials: creds, transport: transport, now: now)
            if let me = try? await authedClient.fetchMe(includeAvatars: false) {
                meResponse = me
                creds.companyID = me.companyID
            }
        }

        return (creds, enrollment, meResponse)
    }

    // MARK: - V1 Identity & Directory

    public func fetchMe(includeAvatars: Bool = false) async throws -> IMV2MeResponse {
        var query: [URLQueryItem] = []
        if includeAvatars {
            query.append(URLQueryItem(name: "include_avatars", value: "true"))
        }
        return try await sendSignedJSON(method: "GET", path: "/v1/me", queryItems: query, body: Optional<EmptyBody>.none)
    }

    public func listMembers(includeAvatars: Bool = false) async throws -> [IMV2Member] {
        struct MembersResponse: Decodable {
            let members: [IMV2Member]
        }
        let query = [URLQueryItem(name: "include_avatars", value: includeAvatars ? "true" : "false")]
        let res: MembersResponse = try await sendSignedJSON(method: "GET", path: "/v1/members", queryItems: query, body: Optional<EmptyBody>.none)
        return res.members
    }

    // MARK: - V1 Push Tokens

    public func registerPushToken(
        tokenHex: String,
        environment: IMV2PushEnvironment,
        bundleID: String
    ) async throws {
        struct PushTokenBody: Encodable {
            let token: String
            let environment: String
            let bundleID: String

            enum CodingKeys: String, CodingKey {
                case token
                case environment
                case bundleID = "bundle_id"
            }
        }
        let payload = PushTokenBody(
            token: tokenHex.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
            environment: environment.rawValue,
            bundleID: bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        _ = try await sendSignedRaw(method: "POST", path: "/v1/devices/push-token", queryItems: [], body: payload)
    }

    public func unregisterPushToken() async throws {
        _ = try await sendSignedRaw(method: "DELETE", path: "/v1/devices/push-token", queryItems: [], body: Optional<EmptyBody>.none)
    }

    // MARK: - V2 Conversations & DMs

    public func listConversations() async throws -> [IMV2Conversation] {
        var query: [URLQueryItem] = []
        if !credentials.companyID.isEmpty {
            query.append(URLQueryItem(name: "company_id", value: credentials.companyID))
        }
        return try await sendSignedJSON(method: "GET", path: "/v2/conversations", queryItems: query, body: Optional<EmptyBody>.none)
    }

    public func listDiscoverableChannels(query searchQuery: String = "") async throws -> [IMV2Conversation] {
        var items: [URLQueryItem] = []
        if !credentials.companyID.isEmpty {
            items.append(URLQueryItem(name: "company_id", value: credentials.companyID))
        }
        if !searchQuery.isEmpty {
            items.append(URLQueryItem(name: "q", value: searchQuery))
        }
        return try await sendSignedJSON(method: "GET", path: "/v2/channels/discoverable", queryItems: items, body: Optional<EmptyBody>.none)
    }

    public func getConversation(id: String) async throws -> IMV2Conversation {
        let query = [URLQueryItem(name: "conversation_id", value: id)]
        return try await sendSignedJSON(method: "GET", path: "/v2/conversation", queryItems: query, body: Optional<EmptyBody>.none)
    }

    public func listConversationMembers(conversationID: String) async throws -> [IMV2ConversationMember] {
        let query = [URLQueryItem(name: "conversation_id", value: conversationID)]
        return try await sendSignedJSON(method: "GET", path: "/v2/members", queryItems: query, body: Optional<EmptyBody>.none)
    }

    public func createChannel(
        name: String,
        topic: String = "",
        discoverable: Bool = true,
        memberIDs: [String] = [],
        opID: String = UUID().uuidString.lowercased()
    ) async throws -> IMV2Conversation {
        try await createChannel(
            name: name,
            topic: topic,
            discoverable: discoverable,
            members: memberIDs.map { IMV2Actor(kind: .human, id: $0) },
            opID: opID
        )
    }

    /// Creates a channel and adds `members` with their real actor kind: the
    /// server rejects a bot added as `human` with 409.
    public func createChannel(
        name: String,
        topic: String = "",
        discoverable: Bool = true,
        members: [IMV2Actor],
        opID: String = UUID().uuidString.lowercased()
    ) async throws -> IMV2Conversation {
        struct CreateConversationCmd: Encodable {
            let opID: String
            let actor: IMV2Actor
            let companyID: String
            let kind: IMV2ConversationKind
            let name: String
            let topic: String
            let discoverable: Bool

            enum CodingKeys: String, CodingKey {
                case opID = "op_id"
                case actor
                case companyID = "company_id"
                case kind
                case name
                case topic
                case discoverable
            }
        }
        let cmd = CreateConversationCmd(
            opID: opID,
            actor: selfActor,
            companyID: credentials.companyID,
            kind: .channel,
            name: name,
            topic: topic,
            discoverable: discoverable
        )
        var created: IMV2Conversation = try await sendSignedJSON(method: "POST", path: "/v2/conversations/create", queryItems: [], body: cmd)

        var addedIDs: [String] = [credentials.memberID]
        for member in members where !member.id.isEmpty && member.id != credentials.memberID && !addedIDs.contains(member.id) {
            let kind: IMV2ActorKind = member.kind == .bot ? .bot : .human
            try await upsertMember(conversationID: created.id, memberID: member.id, kind: kind, role: .member)
            addedIDs.append(member.id)
        }
        if created.memberIDs.isEmpty {
            created.memberIDs = addedIDs
        }
        return created
    }

    public func upsertMember(
        conversationID: String,
        memberID: String,
        kind: IMV2ActorKind = .human,
        role: IMV2ConversationRole = .member,
        opID: String = UUID().uuidString.lowercased()
    ) async throws {
        struct UpsertMemberCmd: Encodable {
            let opID: String
            let actor: IMV2Actor
            let conversationID: String
            let member: IMV2ConversationMember

            enum CodingKeys: String, CodingKey {
                case opID = "op_id"
                case actor
                case conversationID = "conversation_id"
                case member
            }
        }
        let cmd = UpsertMemberCmd(
            opID: opID,
            actor: selfActor,
            conversationID: conversationID,
            member: IMV2ConversationMember(actor: IMV2Actor(kind: kind, id: memberID), role: role)
        )
        _ = try await sendSignedRaw(method: "POST", path: "/v2/members/upsert", queryItems: [], body: cmd)
    }

    public func openDM(
        targetMemberID: String,
        opID: String = UUID().uuidString.lowercased()
    ) async throws -> IMV2Conversation {
        struct GetOrCreateDMCmd: Encodable {
            let opID: String
            let actor: IMV2Actor
            let companyID: String
            let peerMemberID: String

            enum CodingKeys: String, CodingKey {
                case opID = "op_id"
                case actor
                case companyID = "company_id"
                case peerMemberID = "peer_member_id"
            }
        }
        let cmd = GetOrCreateDMCmd(
            opID: opID,
            actor: selfActor,
            companyID: credentials.companyID,
            peerMemberID: targetMemberID
        )
        return try await sendSignedJSON(method: "POST", path: "/v2/conversations/dm", queryItems: [], body: cmd)
    }

    public func joinConversation(
        id: String,
        opID: String = UUID().uuidString.lowercased()
    ) async throws {
        struct JoinConversationCmd: Encodable {
            let opID: String
            let actor: IMV2Actor
            let conversationID: String

            enum CodingKeys: String, CodingKey {
                case opID = "op_id"
                case actor
                case conversationID = "conversation_id"
            }
        }
        let cmd = JoinConversationCmd(opID: opID, actor: selfActor, conversationID: id)
        _ = try await sendSignedRaw(method: "POST", path: "/v2/conversations/join", queryItems: [], body: cmd)
    }

    public func leaveConversation(
        id: String,
        opID: String = UUID().uuidString.lowercased()
    ) async throws {
        struct RemoveMemberCmd: Encodable {
            let opID: String
            let actor: IMV2Actor
            let conversationID: String
            let memberID: String

            enum CodingKeys: String, CodingKey {
                case opID = "op_id"
                case actor
                case conversationID = "conversation_id"
                case memberID = "member_id"
            }
        }
        let cmd = RemoveMemberCmd(
            opID: opID,
            actor: selfActor,
            conversationID: id,
            memberID: credentials.memberID
        )
        _ = try await sendSignedRaw(method: "POST", path: "/v2/members/remove", queryItems: [], body: cmd)
    }

    // MARK: - V2 Messages & Threads

    public func listMessages(
        conversationID: String,
        rootID: String? = nil,
        afterSeq: Int64? = nil,
        limit: Int? = nil
    ) async throws -> [IMV2Message] {
        var query = [URLQueryItem(name: "conversation_id", value: conversationID)]
        query.append(URLQueryItem(name: "root_id", value: rootID ?? ""))
        var messages: [IMV2Message] = try await sendSignedJSON(method: "GET", path: "/v2/messages", queryItems: query, body: Optional<EmptyBody>.none)
        if let afterSeq {
            messages = messages.filter { $0.seq > afterSeq }
        }
        if let limit, limit > 0, messages.count > limit {
            if afterSeq != nil {
                messages = Array(messages.prefix(limit))
            } else {
                messages = Array(messages.suffix(limit))
            }
        }
        return messages
    }

    /// One message by ID (`GET /v2/message`): a thread root that is not in the
    /// loaded timeline, or a saved message from older history.
    public func getMessage(conversationID: String, messageID: String) async throws -> IMV2Message {
        let query = [
            URLQueryItem(name: "conversation_id", value: conversationID),
            URLQueryItem(name: "message_id", value: messageID),
        ]
        let data = try await sendSignedRaw(method: "GET", path: "/v2/message", queryItems: query, body: Optional<EmptyBody>.none)
        struct Envelope: Decodable { let message: IMV2Message }
        if let wrapped = try? IMV2JSON.makeDecoder().decode(Envelope.self, from: data) {
            return wrapped.message
        }
        return try Self.decodeJSON(IMV2Message.self, from: data)
    }

    public func sendMessage(
        conversationID: String,
        body: String,
        rootID: String? = nil,
        alsoSend: Bool = false,
        mentions: [IMV2Actor] = [],
        attachments: [IMV2Attachment] = [],
        attachmentIDs: [String] = [],
        clientMsgID: String = UUID().uuidString.lowercased()
    ) async throws -> IMV2Message {
        var mergedAttachments = attachments
        let existingIDs = Set(attachments.map(\.id))
        for attID in attachmentIDs where !attID.isEmpty && !existingIDs.contains(attID) {
            mergedAttachments.append(IMV2Attachment(id: attID, name: "", contentType: "application/octet-stream", size: 0))
        }

        struct SendMessageCmd: Encodable {
            let clientMsgID: String
            let actor: IMV2Actor
            let conversationID: String
            let body: String
            let rootID: String?
            let alsoSend: Bool
            let mentions: [IMV2Actor]?
            let attachments: [IMV2Attachment]?

            enum CodingKeys: String, CodingKey {
                case clientMsgID = "client_msg_id"
                case actor
                case conversationID = "conversation_id"
                case body
                case rootID = "root_id"
                case alsoSend = "also_send"
                case mentions
                case attachments
            }
        }

        let cmd = SendMessageCmd(
            clientMsgID: clientMsgID,
            actor: selfActor,
            conversationID: conversationID,
            body: body,
            rootID: rootID?.isEmpty == true ? nil : rootID,
            alsoSend: alsoSend,
            mentions: mentions.isEmpty ? nil : mentions,
            attachments: mergedAttachments.isEmpty ? nil : mergedAttachments
        )
        return try await sendSignedJSON(method: "POST", path: "/v2/messages/send", queryItems: [], body: cmd)
    }

    public func editMessage(
        conversationID: String,
        messageID: String,
        body: String,
        opID: String = UUID().uuidString.lowercased()
    ) async throws {
        struct EditMessageCmd: Encodable {
            let opID: String
            let actor: IMV2Actor
            let conversationID: String
            let messageID: String
            let body: String

            enum CodingKeys: String, CodingKey {
                case opID = "op_id"
                case actor
                case conversationID = "conversation_id"
                case messageID = "message_id"
                case body
            }
        }
        let cmd = EditMessageCmd(opID: opID, actor: selfActor, conversationID: conversationID, messageID: messageID, body: body)
        _ = try await sendSignedRaw(method: "POST", path: "/v2/messages/edit", queryItems: [], body: cmd)
    }

    public func deleteMessage(
        conversationID: String,
        messageID: String,
        opID: String = UUID().uuidString.lowercased()
    ) async throws {
        struct DeleteMessageCmd: Encodable {
            let opID: String
            let actor: IMV2Actor
            let conversationID: String
            let messageID: String

            enum CodingKeys: String, CodingKey {
                case opID = "op_id"
                case actor
                case conversationID = "conversation_id"
                case messageID = "message_id"
            }
        }
        let cmd = DeleteMessageCmd(opID: opID, actor: selfActor, conversationID: conversationID, messageID: messageID)
        _ = try await sendSignedRaw(method: "POST", path: "/v2/messages/delete", queryItems: [], body: cmd)
    }

    public func toggleReaction(
        conversationID: String,
        messageID: String,
        emoji: String,
        opID: String = UUID().uuidString.lowercased()
    ) async throws {
        struct ToggleReactionCmd: Encodable {
            let opID: String
            let actor: IMV2Actor
            let conversationID: String
            let messageID: String
            let emoji: String

            enum CodingKeys: String, CodingKey {
                case opID = "op_id"
                case actor
                case conversationID = "conversation_id"
                case messageID = "message_id"
                case emoji
            }
        }
        let cmd = ToggleReactionCmd(opID: opID, actor: selfActor, conversationID: conversationID, messageID: messageID, emoji: emoji)
        _ = try await sendSignedRaw(method: "POST", path: "/v2/reactions/toggle", queryItems: [], body: cmd)
    }

    // MARK: - V2 Pins & Saved/Later

    public func listPins(conversationID: String) async throws -> [IMV2Pin] {
        let query = [URLQueryItem(name: "conversation_id", value: conversationID)]
        return try await sendSignedJSON(method: "GET", path: "/v2/pins", queryItems: query, body: Optional<EmptyBody>.none)
    }

    public func setPin(
        conversationID: String,
        messageID: String,
        pinned: Bool,
        opID: String = UUID().uuidString.lowercased()
    ) async throws {
        struct SetPinCmd: Encodable {
            let opID: String
            let actor: IMV2Actor
            let conversationID: String
            let messageID: String
            let pinned: Bool

            enum CodingKeys: String, CodingKey {
                case opID = "op_id"
                case actor
                case conversationID = "conversation_id"
                case messageID = "message_id"
                case pinned
            }
        }
        let cmd = SetPinCmd(opID: opID, actor: selfActor, conversationID: conversationID, messageID: messageID, pinned: pinned)
        _ = try await sendSignedRaw(method: "POST", path: "/v2/pins/set", queryItems: [], body: cmd)
    }

    public func listLater(conversationID: String) async throws -> [IMV2SavedItem] {
        let query = [
            URLQueryItem(name: "conversation_id", value: conversationID),
            URLQueryItem(name: "member_id", value: credentials.memberID),
        ]
        return try await sendSignedJSON(method: "GET", path: "/v2/later", queryItems: query, body: Optional<EmptyBody>.none)
    }

    /// Aggregates saved/later items across all conversations visible to the current member.
    public func listLater() async throws -> [IMV2SavedItem] {
        let conversations = try await listConversations()
        var results: [IMV2SavedItem] = []
        for conv in conversations {
            let items = try await listLater(conversationID: conv.id)
            results.append(contentsOf: items)
        }
        return results.sorted { $0.createdAt > $1.createdAt }
    }

    public func setLater(
        conversationID: String,
        messageID: String,
        saved: Bool,
        opID: String = UUID().uuidString.lowercased()
    ) async throws {
        struct SetSavedCmd: Encodable {
            let opID: String
            let actor: IMV2Actor
            let conversationID: String
            let messageID: String
            let saved: Bool

            enum CodingKeys: String, CodingKey {
                case opID = "op_id"
                case actor
                case conversationID = "conversation_id"
                case messageID = "message_id"
                case saved
            }
        }
        let cmd = SetSavedCmd(opID: opID, actor: selfActor, conversationID: conversationID, messageID: messageID, saved: saved)
        _ = try await sendSignedRaw(method: "POST", path: "/v2/later/set", queryItems: [], body: cmd)
    }

    public func setLaterDone(
        conversationID: String,
        messageID: String,
        done: Bool,
        opID: String = UUID().uuidString.lowercased()
    ) async throws {
        struct SetSavedDoneCmd: Encodable {
            let opID: String
            let actor: IMV2Actor
            let conversationID: String
            let messageID: String
            let done: Bool

            enum CodingKeys: String, CodingKey {
                case opID = "op_id"
                case actor
                case conversationID = "conversation_id"
                case messageID = "message_id"
                case done
            }
        }
        let cmd = SetSavedDoneCmd(opID: opID, actor: selfActor, conversationID: conversationID, messageID: messageID, done: done)
        _ = try await sendSignedRaw(method: "POST", path: "/v2/later/done", queryItems: [], body: cmd)
    }

    // MARK: - V2 Read Cursors

    public func getReadCursor(conversationID: String) async throws -> IMV2ReadCursor {
        let query = [
            URLQueryItem(name: "conversation_id", value: conversationID),
            URLQueryItem(name: "member_id", value: credentials.memberID),
        ]
        return try await sendSignedJSON(method: "GET", path: "/v2/read", queryItems: query, body: Optional<EmptyBody>.none)
    }

    public func markRead(
        conversationID: String,
        seq: Int64,
        opID: String = UUID().uuidString.lowercased()
    ) async throws {
        struct MarkReadCmd: Encodable {
            let opID: String
            let actor: IMV2Actor
            let conversationID: String
            let seq: Int64

            enum CodingKeys: String, CodingKey {
                case opID = "op_id"
                case actor
                case conversationID = "conversation_id"
                case seq
            }
        }
        let cmd = MarkReadCmd(opID: opID, actor: selfActor, conversationID: conversationID, seq: seq)
        _ = try await sendSignedRaw(method: "POST", path: "/v2/read", queryItems: [], body: cmd)
    }

    public func getThreadReadCursor(conversationID: String, rootID: String) async throws -> IMV2ThreadReadCursor {
        let query = [
            URLQueryItem(name: "conversation_id", value: conversationID),
            URLQueryItem(name: "member_id", value: credentials.memberID),
            URLQueryItem(name: "root_id", value: rootID),
        ]
        return try await sendSignedJSON(method: "GET", path: "/v2/threads/read", queryItems: query, body: Optional<EmptyBody>.none)
    }

    public func markThreadRead(
        conversationID: String,
        rootID: String,
        seq: Int64,
        opID: String = UUID().uuidString.lowercased()
    ) async throws {
        struct MarkThreadReadCmd: Encodable {
            let opID: String
            let actor: IMV2Actor
            let conversationID: String
            let rootID: String
            let seq: Int64

            enum CodingKeys: String, CodingKey {
                case opID = "op_id"
                case actor
                case conversationID = "conversation_id"
                case rootID = "root_id"
                case seq
            }
        }
        let cmd = MarkThreadReadCmd(opID: opID, actor: selfActor, conversationID: conversationID, rootID: rootID, seq: seq)
        _ = try await sendSignedRaw(method: "POST", path: "/v2/threads/read", queryItems: [], body: cmd)
    }

    // MARK: - V2 Thread Follows

    /// Threads the member follows (`GET /v2/threads/follows`).
    public func listThreadFollows() async throws -> [IMV2ThreadFollow] {
        var query = [URLQueryItem(name: "member_id", value: credentials.memberID)]
        if !credentials.companyID.isEmpty {
            query.append(URLQueryItem(name: "company_id", value: credentials.companyID))
        }
        let data = try await sendSignedRaw(method: "GET", path: "/v2/threads/follows", queryItems: query, body: Optional<EmptyBody>.none)
        return try Self.decodeList(IMV2ThreadFollow.self, from: data, wrapperKeys: ["follows", "items", "threads"])
    }

    /// Follows or unfollows a thread (`POST /v2/threads/follow`).
    public func followThread(
        conversationID: String,
        rootID: String,
        following: Bool,
        opID: String = UUID().uuidString.lowercased()
    ) async throws {
        struct FollowThreadCmd: Encodable {
            let opID: String
            let actor: IMV2Actor
            let conversationID: String
            let rootID: String
            let following: Bool

            enum CodingKeys: String, CodingKey {
                case opID = "op_id"
                case actor
                case conversationID = "conversation_id"
                case rootID = "root_id"
                case following
            }
        }
        let cmd = FollowThreadCmd(opID: opID, actor: selfActor, conversationID: conversationID, rootID: rootID, following: following)
        _ = try await sendSignedRaw(method: "POST", path: "/v2/threads/follow", queryItems: [], body: cmd)
    }

    // MARK: - V2 Attachments

    public func uploadAttachment(
        conversationID: String,
        filename: String,
        contentType: String,
        data: Data
    ) async throws -> IMV2Attachment {
        let boundary = "GianIMV2-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let safeFilename = (filename as NSString).lastPathComponent
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        let resolvedName = safeFilename.isEmpty ? "attachment.bin" : safeFilename
        let resolvedType = contentType.isEmpty ? "application/octet-stream" : contentType

        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(resolvedName)\"\r\n".utf8))
        body.append(Data("Content-Type: \(resolvedType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let url = try Self.buildURL(
            base: credentials.serverURL,
            path: "/v2/attachments/upload",
            queryItems: [URLQueryItem(name: "conversation_id", value: conversationID)]
        )
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        try signRequest(&request, body: body)

        let (respData, response) = try await transport.data(for: request)
        try Self.validateHTTPResponse(response, data: respData)
        return try Self.decodeJSON(IMV2Attachment.self, from: respData)
    }

    public func downloadAttachment(
        conversationID: String,
        attachmentID: String
    ) async throws -> IMV2AttachmentDownload {
        let url = try Self.buildURL(
            base: credentials.serverURL,
            path: "/v2/attachments/download",
            queryItems: [
                URLQueryItem(name: "conversation_id", value: conversationID),
                URLQueryItem(name: "attachment_id", value: attachmentID),
            ]
        )
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        try signRequest(&request, body: nil)

        let (data, response) = try await transport.data(for: request)
        try Self.validateHTTPResponse(response, data: data)

        let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
        let disposition = response.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        let filename = Self.extractFilename(fromContentDisposition: disposition) ?? attachmentID
        let size = Int64(response.value(forHTTPHeaderField: "Content-Length") ?? "") ?? Int64(data.count)
        let ref = IMV2Attachment(id: attachmentID, name: filename, contentType: contentType, size: size)
        return IMV2AttachmentDownload(attachment: ref, data: data)
    }

    // MARK: - V2 Ephemeral Working Status

    public func listWorking(conversationID: String) async throws -> [IMV2WorkingIndicator] {
        struct WorkingListResponse: Decodable {
            let items: [IMV2WorkingIndicator]
        }
        let encodedID = conversationID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? conversationID
        let res: WorkingListResponse = try await sendSignedJSON(
            method: "GET",
            path: "/v2/conversations/\(encodedID)/working",
            queryItems: [],
            body: Optional<EmptyBody>.none
        )
        return res.items.map { item in
            var copy = item
            if copy.conversationID.isEmpty {
                copy.conversationID = conversationID
            }
            return copy
        }
    }

    public func setWorking(
        conversationID: String,
        phase: IMV2WorkingPhase,
        label: String? = nil,
        rootID: String? = nil,
        actorID: String? = nil
    ) async throws -> IMV2WorkingIndicator {
        struct SetWorkingBody: Encodable {
            let actorID: String?
            let rootID: String?
            let phase: IMV2WorkingPhase
            let label: String?

            enum CodingKeys: String, CodingKey {
                case actorID = "actor_id"
                case rootID = "root_id"
                case phase
                case label
            }
        }
        let encodedID = conversationID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? conversationID
        let payload = SetWorkingBody(actorID: actorID, rootID: rootID, phase: phase, label: label)
        return try await sendSignedJSON(
            method: "POST",
            path: "/v2/conversations/\(encodedID)/working",
            queryItems: [],
            body: payload
        )
    }

    // MARK: - V2 Search & Event Catch-Up

    public func searchMessages(
        query searchQuery: String,
        conversationID: String? = nil,
        limit: Int = 50
    ) async throws -> [IMV2Message] {
        var items = [URLQueryItem(name: "q", value: searchQuery)]
        if !credentials.companyID.isEmpty {
            items.append(URLQueryItem(name: "company_id", value: credentials.companyID))
        }
        if let conversationID, !conversationID.isEmpty {
            items.append(URLQueryItem(name: "conversation_id", value: conversationID))
        }
        if limit > 0 {
            items.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        return try await sendSignedJSON(method: "GET", path: "/v2/messages/search", queryItems: items, body: Optional<EmptyBody>.none)
    }

    public func latestEventSeq() async throws -> Int64 {
        var items: [URLQueryItem] = []
        if !credentials.companyID.isEmpty {
            items.append(URLQueryItem(name: "company_id", value: credentials.companyID))
        }
        let data = try await sendSignedRaw(method: "GET", path: "/v2/events/latest", queryItems: items, body: Optional<EmptyBody>.none)
        return try Self.decodeSeq(from: data)
    }

    public func listEvents(afterSeq: Int64, limit: Int = 200) async throws -> [IMV2RealtimeEvent] {
        var items: [URLQueryItem] = []
        if !credentials.companyID.isEmpty {
            items.append(URLQueryItem(name: "company_id", value: credentials.companyID))
        }
        items.append(URLQueryItem(name: "after_seq", value: String(max(0, afterSeq))))
        items.append(URLQueryItem(name: "limit", value: String(max(1, min(1000, limit)))))

        let data = try await sendSignedRaw(method: "GET", path: "/v2/events", queryItems: items, body: Optional<EmptyBody>.none)
        return try IMV2EventDecoder.decodeEventArray(from: data)
    }

    // MARK: - Internal Helpers

    private struct EmptyBody: Encodable {}

    private func sendSignedJSON<Body: Encodable, Output: Decodable>(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        body: Body?
    ) async throws -> Output {
        let data = try await sendSignedRaw(method: method, path: path, queryItems: queryItems, body: body)
        return try Self.decodeJSON(Output.self, from: data)
    }

    private func sendSignedRaw<Body: Encodable>(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        body: Body?
    ) async throws -> Data {
        let url = try Self.buildURL(base: credentials.serverURL, path: path, queryItems: queryItems)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        var bodyData: Data?
        if let body {
            let encoded = try Self.encodeJSON(body)
            bodyData = encoded
            request.httpBody = encoded
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        try signRequest(&request, body: bodyData)

        let (data, response) = try await transport.data(for: request)
        try Self.validateHTTPResponse(response, data: data)
        return data
    }

    private func signRequest(_ request: inout URLRequest, body: Data?) throws {
        do {
            try IMV2RequestSigner.sign(request: &request, credentials: credentials, body: body, timestamp: now())
        } catch {
            throw IMV2APIError.encodingFailed("Failed to sign request: \(error)")
        }
    }

    /// Decodes `[T]`, or an object that wraps the array under one of `wrapperKeys`.
    static func decodeList<T: Decodable>(_ type: T.Type, from data: Data, wrapperKeys: [String]) throws -> [T] {
        let decoder = IMV2JSON.makeDecoder()
        if let list = try? decoder.decode([T].self, from: data) {
            return list
        }
        if data.isEmpty { return [] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw IMV2APIError.decodingFailed("Failed to decode [\(T.self)]")
        }
        let arrays = object.filter { $0.value is [Any] }
        let chosen = wrapperKeys.lazy.compactMap { arrays[$0] }.first
            ?? (arrays.count == 1 ? arrays.first?.value : nil)
        if let chosen, let arrayData = try? JSONSerialization.data(withJSONObject: chosen) {
            return try decodeJSON([T].self, from: arrayData)
        }
        if arrays.isEmpty { return [] }
        throw IMV2APIError.decodingFailed("Failed to decode [\(T.self)]")
    }

    /// Decodes a bare sequence number or `{"seq"|"latest_seq"|"event_seq": N}`.
    static func decodeSeq(from data: Data) throws -> Int64 {
        let decoder = IMV2JSON.makeDecoder()
        if let bare = try? decoder.decode(Int64.self, from: data) {
            return bare
        }
        struct Wrapped: Decodable {
            let seq: Int64?
            let latestSeq: Int64?
            let eventSeq: Int64?
            enum CodingKeys: String, CodingKey {
                case seq
                case latestSeq = "latest_seq"
                case eventSeq = "event_seq"
            }
        }
        if let wrapped = try? decoder.decode(Wrapped.self, from: data),
           let value = wrapped.latestSeq ?? wrapped.seq ?? wrapped.eventSeq {
            return value
        }
        throw IMV2APIError.decodingFailed("Failed to decode the latest event sequence")
    }

    static func normalizeServerURL(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        while components.path.hasSuffix("/") && components.path != "/" {
            components.path.removeLast()
        }
        if components.path == "/" {
            components.path = ""
        }
        return components.url ?? url
    }

    static func buildURL(base: URL, path: String, queryItems: [URLQueryItem]) throws -> URL {
        let normalized = normalizeServerURL(base)
        guard var components = URLComponents(url: normalized, resolvingAgainstBaseURL: false) else {
            throw IMV2APIError.invalidURL(base.absoluteString)
        }
        let cleanPath = path.hasPrefix("/") ? path : "/\(path)"
        components.path = components.path + cleanPath
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw IMV2APIError.invalidURL("\(base.absoluteString)\(cleanPath)")
        }
        return url
    }

    static func encodeJSON<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try IMV2JSON.makeEncoder().encode(value)
        } catch {
            throw IMV2APIError.encodingFailed(error.localizedDescription)
        }
    }

    static func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try IMV2JSON.makeDecoder().decode(type, from: data)
        } catch {
            throw IMV2APIError.decodingFailed("Failed to decode \(T.self): \(error.localizedDescription)")
        }
    }

    static func validateHTTPResponse(_ response: HTTPURLResponse, data: Data) throws {
        guard !(200...299).contains(response.statusCode) else { return }
        throw parseAPIError(statusCode: response.statusCode, headers: response.allHeaderFields, data: data)
    }

    public static func parseAPIError(statusCode: Int, headers: [AnyHashable: Any] = [:], data: Data) -> IMV2APIError {
        struct V1ErrorEnvelope: Decodable {
            struct Inner: Decodable {
                let code: String
                let message: String
            }
            let error: Inner
        }
        struct V2ErrorEnvelope: Decodable {
            let code: String
            let message: String
        }

        let decoder = IMV2JSON.makeDecoder()
        var code: String?
        var message: String?

        if let v1 = try? decoder.decode(V1ErrorEnvelope.self, from: data) {
            code = v1.error.code
            message = v1.error.message
        } else if let v2 = try? decoder.decode(V2ErrorEnvelope.self, from: data) {
            code = v2.code
            message = v2.message
        }

        let resolvedMessage = (message?.isEmpty == false ? message! : HTTPURLResponse.localizedString(forStatusCode: statusCode))
        let upperCode = code?.uppercased()

        if upperCode == "AUTH_DEVICE_REVOKED" {
            return .deviceRevoked(message: resolvedMessage)
        }
        if upperCode == "AUTH_MEMBER_OFFBOARDED" || upperCode == "MEMBER_OFFBOARDED" {
            return .memberOffboarded(message: resolvedMessage)
        }
        if upperCode == "FORBIDDEN_LOCAL_ONLY" || upperCode == "LOCAL_ONLY" ||
            (statusCode == 403 && resolvedMessage.lowercased().contains("local only")) {
            return .forbiddenLocalOnly(message: resolvedMessage)
        }

        switch statusCode {
        case 400:
            return .invalidArgument(message: resolvedMessage)
        case 401:
            return .unauthorized(code: code, message: resolvedMessage)
        case 403:
            return .forbidden(code: code, message: resolvedMessage)
        case 404:
            return .notFound(message: resolvedMessage)
        case 409, 410:
            return .conflict(code: code, message: resolvedMessage)
        case 413:
            return .payloadTooLarge(message: resolvedMessage)
        case 429:
            let retryAfter = headers.first { ($0.key as? String)?.caseInsensitiveCompare("Retry-After") == .orderedSame }
                .flatMap { Int(String(describing: $0.value).trimmingCharacters(in: .whitespacesAndNewlines)) }
            return .rateLimited(retryAfterSeconds: retryAfter, message: resolvedMessage)
        default:
            return .serverError(statusCode: statusCode, code: code, message: resolvedMessage)
        }
    }

    private static func extractFilename(fromContentDisposition header: String) -> String? {
        guard let range = header.range(of: "filename=", options: .caseInsensitive) else { return nil }
        var value = String(header[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if let semicolon = value.firstIndex(of: ";") {
            value = String(value[..<semicolon]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        }
        return value.isEmpty ? nil : value
    }
}

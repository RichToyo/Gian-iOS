import CryptoKit
import Foundation
import Testing
@testable import GianCore

// MARK: - Deterministic Test Doubles

private final class MockIMV2HTTPTransport: IMV2HTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)

    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    private let handler: Handler

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _requests
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { _requests.append(request) }
        return try handler(request)
    }

    static func jsonResponse(
        url: URL,
        status: Int = 200,
        headers: [String: String] = ["Content-Type": "application/json"],
        body: Any
    ) throws -> (Data, HTTPURLResponse) {
        let data = try JSONSerialization.data(withJSONObject: body, options: [])
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        return (data, response)
    }

    static func rawResponse(
        url: URL,
        status: Int = 200,
        headers: [String: String] = ["Content-Type": "application/json"],
        data: Data = Data()
    ) -> (Data, HTTPURLResponse) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        return (data, response)
    }
}

private final class MockWebSocketTask: IMV2WebSocketTaskProtocol, @unchecked Sendable {
    enum Step: Sendable {
        case frame(IMV2WebSocketFrame)
        case fail(Error)
    }

    private let lock = NSLock()
    private var steps: [Step]
    private(set) var cancelled = false
    private(set) var pingCount = 0
    let httpResponse: HTTPURLResponse?

    init(steps: [Step], httpResponse: HTTPURLResponse? = nil) {
        self.steps = steps
        self.httpResponse = httpResponse
    }

    func resume() {}

    func receive() async throws -> IMV2WebSocketFrame {
        let next: Step? = {
            lock.lock()
            defer { lock.unlock() }
            if steps.isEmpty { return nil }
            return steps.removeFirst()
        }()
        guard let next else {
            throw URLError(.networkConnectionLost)
        }
        switch next {
        case .frame(let frame): return frame
        case .fail(let err): throw err
        }
    }

    func sendPing() async throws {
        lock.withLock { pingCount += 1 }
    }

    func cancel(closeCode: URLSessionWebSocketTask.CloseCode) {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

private final class MockWebSocketFactory: IMV2WebSocketFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    private var tasks: [MockWebSocketTask]

    init(tasks: [MockWebSocketTask]) {
        self.tasks = tasks
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _requests
    }

    func makeWebSocketTask(for request: URLRequest) -> any IMV2WebSocketTaskProtocol {
        lock.lock()
        defer { lock.unlock() }
        _requests.append(request)
        if !tasks.isEmpty {
            return tasks.removeFirst()
        }
        return MockWebSocketTask(steps: [.fail(URLError(.networkConnectionLost))])
    }
}

private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        self.current = start
    }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}

private func makeTempDBURL(name: String = UUID().uuidString) -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("gian-imv2-tests-\(name)", isDirectory: true)
        .appendingPathComponent("cache.sqlite3")
}

private func makeTestCredentials(
    server: String = "https://im.example.test",
    deviceID: String = "dev_ios_1",
    memberID: String = "mem_toyo",
    companyID: String = "co_toyo"
) -> (IMV2SessionCredentials, IMV2SigningKey) {
    let key = IMV2SigningKey()
    let creds = IMV2SessionCredentials(
        serverURL: URL(string: server)!,
        deviceID: deviceID,
        deviceLabel: "Toyo iPhone Duo",
        memberID: memberID,
        companyID: companyID,
        privateKeyRaw: key.rawRepresentation
    )
    return (creds, key)
}

// MARK: - Auth & Wire Interop Tests

struct IMV2AuthTests {
    @Test func ed25519SigningMatchesGoCanonicalFormat() throws {
        // Deterministic 32-byte seed for cross-language Go verification.
        let seed = Data((0..<32).map { UInt8($0) })
        let key = try IMV2SigningKey(rawRepresentation: seed)
        #expect(key.publicKeyBase64URL.count == 43)
        #expect(!key.publicKeyBase64URL.contains("="))
        #expect(!key.publicKeyBase64URL.contains("+"))
        #expect(!key.publicKeyBase64URL.contains("/"))

        let url = URL(string: "https://im.example.test/v2/messages?conversation_id=conv_1&root_id=")!
        let body = Data("{\"body\":\"hello gian\"}".utf8)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body

        let fixedDate = Date(timeIntervalSince1970: 1_770_000_000)
        let fixedNonce = "abcdefghijklmnop123456"
        try IMV2RequestSigner.sign(
            request: &req,
            deviceID: "dev_ios_001",
            privateKeyRaw: seed,
            body: body,
            timestamp: fixedDate,
            nonce: fixedNonce
        )

        #expect(req.value(forHTTPHeaderField: IMV2AuthHeaders.deviceID) == "dev_ios_001")
        #expect(req.value(forHTTPHeaderField: IMV2AuthHeaders.timestamp) == "1770000000")
        #expect(req.value(forHTTPHeaderField: IMV2AuthHeaders.nonce) == fixedNonce)
        let sig = try #require(req.value(forHTTPHeaderField: IMV2AuthHeaders.signature))
        #expect(sig.count == 86)

        // Exact byte-for-byte public key and body SHA-256 match against Go 1.26 crypto/ed25519 + Gian-IM server/internal/auth!
        #expect(key.publicKeyBase64URL == "A6EHv_POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg")
        #expect(IMV2RequestSigner.bodySHA256Hex(body) == "011714eaa64f76ce971d0cf66e629a2ce822ecded802b031e3af5aa230843e4e")

        // Bidirectional interop: Swift verifies Go's exact deterministic Ed25519 signature (CryptoKit uses hedged Ed25519).
        let goVector1Headers: [String: String] = [
            IMV2AuthHeaders.deviceID: "dev_ios_001",
            IMV2AuthHeaders.timestamp: "1770000000",
            IMV2AuthHeaders.nonce: fixedNonce,
            IMV2AuthHeaders.signature: "xwj7kaFdc5AZPlgeEEEQDNASdT0szQzLPKn3UtuSJQCRAU7z-3_RjCa4v8O2hSWJ15Wqixqlur-3nRtAQE4iDg",
        ]
        #expect(IMV2RequestSigner.verify(
            method: "POST",
            requestURI: "/v2/messages?conversation_id=conv_1&root_id=",
            headers: goVector1Headers,
            body: body,
            publicKeyBase64URL: key.publicKeyBase64URL
        ))

        // Vector 2: GET /v2/ws?after_seq=42 with empty body
        var wsReq = URLRequest(url: URL(string: "wss://im.example.test/v2/ws?after_seq=42")!)
        wsReq.httpMethod = "GET"
        try IMV2RequestSigner.sign(
            request: &wsReq,
            deviceID: "dev_ios_001",
            privateKeyRaw: seed,
            body: nil,
            timestamp: Date(timeIntervalSince1970: 1_770_000_005),
            nonce: "wsnonce_1234567890abcd"
        )
        #expect(wsReq.value(forHTTPHeaderField: IMV2AuthHeaders.signature)?.count == 86)
        #expect(IMV2RequestSigner.verify(
            method: "GET",
            requestURI: "/v2/ws?after_seq=42",
            headers: wsReq.allHTTPHeaderFields ?? [:],
            body: nil,
            publicKeyBase64URL: key.publicKeyBase64URL
        ))
        let goVector2Headers: [String: String] = [
            IMV2AuthHeaders.deviceID: "dev_ios_001",
            IMV2AuthHeaders.timestamp: "1770000005",
            IMV2AuthHeaders.nonce: "wsnonce_1234567890abcd",
            IMV2AuthHeaders.signature: "jC2MyiOjOQTV43A_6Ip-R6QnBqKN5Fl5x2zCaxYFIPSAzkKWbtmNUESegHkF3nS6f7DfB1-Hs1KlOtYgtRUsCQ",
        ]
        #expect(IMV2RequestSigner.verify(
            method: "GET",
            requestURI: "/v2/ws?after_seq=42",
            headers: goVector2Headers,
            body: nil,
            publicKeyBase64URL: key.publicKeyBase64URL
        ))

        let expectedBodyHash = IMV2RequestSigner.bodySHA256Hex(body)
        let expectedCanonical = """
        gian-im-v1
        POST
        /v2/messages?conversation_id=conv_1&root_id=
        1770000000
        abcdefghijklmnop123456
        \(expectedBodyHash)
        """
        let built = IMV2RequestSigner.buildCanonicalString(
            method: "post",
            requestURI: try IMV2RequestSigner.canonicalRequestURI(for: url),
            timestamp: "1770000000",
            nonce: fixedNonce,
            bodySHA256Hex: expectedBodyHash
        )
        #expect(built == expectedCanonical)

        let verified = IMV2RequestSigner.verify(
            method: "POST",
            requestURI: "/v2/messages?conversation_id=conv_1&root_id=",
            headers: req.allHTTPHeaderFields ?? [:],
            body: body,
            publicKeyBase64URL: key.publicKeyBase64URL
        )
        #expect(verified)

        // Empty body uses exact SHA-256 constant.
        #expect(IMV2RequestSigner.bodySHA256Hex(nil) == IMV2AuthConstants.emptyBodySHA256)
        #expect(IMV2RequestSigner.bodySHA256Hex(Data()) == IMV2AuthConstants.emptyBodySHA256)
    }

    @Test func credentialsRedactPrivateKeyAndStoreRoundTrips() throws {
        let (creds, _) = makeTestCredentials()
        #expect(!creds.description.contains(creds.privateKeyRaw.base64EncodedString()))
        #expect(creds.description.contains("<redacted>"))

        let store = InMemoryIMV2CredentialStore()
        #expect(try store.loadCredentials() == nil)
        try store.saveCredentials(creds)
        #expect(try store.loadCredentials() == creds)
        try store.deleteCredentials()
        #expect(try store.loadCredentials() == nil)
    }
}

// MARK: - DTO & APNs Payload Tests

struct IMV2ModelDecodingTests {
    @Test func decodesMessageThreadSummaryMemberOnlineAndWorkingEvent() throws {
        let decoder = IMV2JSON.makeDecoder()

        let msgJSON = Data("""
        {
          "id": "msg_root_1",
          "client_msg_id": "cmsg_1",
          "conversation_id": "conv_eng",
          "sender": { "kind": "bot", "id": "bot_pa", "host_id": "dev_mac" },
          "body": "Morning briefing is ready",
          "root_id": "",
          "also_send": false,
          "mentions": [{ "kind": "human", "id": "mem_toyo" }],
          "attachments": [{ "id": "att_1", "name": "brief.pdf", "content_type": "application/pdf", "size": 4096 }],
          "reactions": [{ "emoji": "🔥", "member_ids": ["mem_toyo"], "count": 1 }],
          "seq": 42,
          "created_at": "2026-12-20T03:00:00.123Z",
          "reply_count": 3,
          "last_reply_at": "2026-12-20T03:05:12.456789Z"
        }
        """.utf8)
        let msg = try decoder.decode(IMV2Message.self, from: msgJSON)
        #expect(msg.id == "msg_root_1")
        #expect(msg.rootID == nil)
        #expect(msg.replyCount == 3)
        #expect(msg.lastReplyAt != nil)
        #expect(msg.sender.kind == .bot)
        #expect(msg.attachments.count == 1)
        #expect(msg.reactions.first?.emoji == "🔥")
        #expect(msg.deliveryState == .sent)

        let memberJSON = Data("""
        {
          "id": "bot_pa",
          "kind": "bot",
          "handle": "pa_bot",
          "display_name": "PA Bot",
          "avatar_url": null,
          "status": "active",
          "owner_member_id": "mem_toyo",
          "host_device_id": "dev_mac",
          "host_label": "Mac Studio",
          "metadata": { "dm_visibility": "owner_only" },
          "created_at": "2026-12-20T01:00:00.000Z",
          "updated_at": "2026-12-20T02:00:00.000Z",
          "offboarded_at": null,
          "online": true
        }
        """.utf8)
        let member = try decoder.decode(IMV2Member.self, from: memberJSON)
        #expect(member.isBot)
        #expect(member.online)
        #expect(member.dmVisibility == "owner_only")

        // Ephemeral working.updated WS frame from pkg/transport/httpapi/working.go
        let workingJSON = Data("""
        {
          "type": "working.updated",
          "company_id": "co_toyo",
          "conversation_id": "conv_dm_1",
          "actor_id": "bot_pa",
          "root_id": "msg_root_1",
          "phase": "thinking",
          "label": "Drafting report",
          "updated_at": "2026-12-20T03:10:00.000Z",
          "expires_at": "2026-12-20T03:11:30.000Z",
          "created_at": "2026-12-20T03:10:00.000Z"
        }
        """.utf8)
        let workingEvent = try IMV2EventDecoder.decodeEvent(from: workingJSON)
        guard case .workingUpdated(let indicator) = workingEvent else {
            Issue.record("Expected workingUpdated event")
            return
        }
        #expect(indicator.conversationID == "conv_dm_1")
        #expect(indicator.actorID == "bot_pa")
        #expect(indicator.rootID == "msg_root_1")
        #expect(indicator.phase == .thinking)
        #expect(indicator.label == "Drafting report")
        #expect(indicator.expiresAt != nil)

        // thread.read.updated canonical Go wire type
        let threadReadJSON = Data("""
        {
          "seq": 88,
          "company_id": "co_toyo",
          "conversation_id": "conv_eng",
          "type": "thread.read.updated",
          "payload": {
            "conversation_id": "conv_eng",
            "member_id": "mem_toyo",
            "root_id": "msg_root_1",
            "seq": 55
          },
          "created_at": "2026-12-20T03:12:00.000Z"
        }
        """.utf8)
        let threadReadEvent = try IMV2EventDecoder.decodeEvent(from: threadReadJSON)
        guard case .threadReadUpdated(let seq, let cursor) = threadReadEvent else {
            Issue.record("Expected threadReadUpdated event")
            return
        }
        #expect(seq == 88)
        #expect(cursor == IMV2ThreadReadCursor(conversationID: "conv_eng", memberID: "mem_toyo", rootID: "msg_root_1", seq: 55))
    }

    @Test func decodesAPNsDeepLinkPayloadAndUserInfo() throws {
        // Exact JSON emitted by Go server/internal/push/apns.go BuildMessagePayload
        let apnsJSON = Data("""
        {
          "aps": {
            "alert": {
              "title": "#general",
              "subtitle": "PA Bot",
              "body": "Details attached in thread"
            },
            "sound": "default",
            "mutable-content": 1,
            "thread-id": "msg_root_1"
          },
          "gian": {
            "conversation_id": "conv_general",
            "root_id": "msg_root_1",
            "message_id": "msg_reply_2",
            "sender_id": "bot_pa"
          }
        }
        """.utf8)
        let payload = try IMV2JSON.makeDecoder().decode(IMV2APNsPayload.self, from: apnsJSON)
        #expect(payload.aps.alert.title == "#general")
        #expect(payload.aps.alert.subtitle == "PA Bot")
        #expect(payload.aps.mutableContent == 1)
        #expect(payload.aps.threadID == "msg_root_1")
        #expect(payload.gian == IMV2PushRoute(
            conversationID: "conv_general",
            rootID: "msg_root_1",
            messageID: "msg_reply_2",
            senderID: "bot_pa"
        ))

        let userInfo: [AnyHashable: Any] = [
            "aps": ["sound": "default"],
            "gian": [
                "conversation_id": "conv_dm_9",
                "root_id": "",
                "message_id": "msg_99",
                "sender_id": "bot_pa",
            ],
        ]
        let route = try #require(IMV2PushRoute(userInfo: userInfo))
        #expect(route.conversationID == "conv_dm_9")
        #expect(route.rootID == nil)
        #expect(route.messageID == "msg_99")
        #expect(route.senderID == "bot_pa")
    }
}

// MARK: - REST API Client Tests

struct IMV2APIClientTests {
    @Test func enrollAndSignedEndpointsMatchWireContract() async throws {
        let serverURL = URL(string: "https://im.example.test")!
        let transport = MockIMV2HTTPTransport { req in
            let path = req.url?.path ?? ""
            switch (req.httpMethod, path) {
            case ("POST", "/v1/enroll"):
                let bodyObj = try JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any]
                #expect(bodyObj?["platform"] as? String == "ios")
                #expect((bodyObj?["public_key"] as? String)?.count == 43)
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, status: 201, body: [
                    "device_id": "dev_new_ios",
                    "member_id": "mem_toyo",
                    "member": [
                        "id": "mem_toyo",
                        "kind": "human",
                        "handle": "toyo",
                        "display_name": "Toyo",
                        "status": "active",
                        "online": true,
                    ],
                    "device": [
                        "id": "dev_new_ios",
                        "member_id": "mem_toyo",
                        "device_label": "Toyo iPhone Duo",
                        "platform": "ios",
                        "public_key": bodyObj?["public_key"] as? String ?? "",
                        "status": "active",
                    ],
                ])
            case ("GET", "/v1/me"):
                #expect(req.value(forHTTPHeaderField: IMV2AuthHeaders.deviceID) == "dev_new_ios")
                #expect(req.value(forHTTPHeaderField: IMV2AuthHeaders.signature)?.count == 86)
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    "company_id": "co_toyo",
                    "member": [
                        "id": "mem_toyo",
                        "kind": "human",
                        "handle": "toyo",
                        "display_name": "Toyo",
                        "status": "active",
                        "online": true,
                    ],
                    "device": [
                        "id": "dev_new_ios",
                        "member_id": "mem_toyo",
                        "device_label": "Toyo iPhone Duo",
                        "platform": "ios",
                        "public_key": String(repeating: "A", count: 43),
                        "status": "active",
                    ],
                    "hosted_bots": [],
                    "latest_seq": 12,
                ])
            case ("POST", "/v1/devices/push-token"):
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: ["ok": true])
            case ("POST", "/v2/attachments/upload"):
                let ct = req.value(forHTTPHeaderField: "Content-Type") ?? ""
                #expect(ct.hasPrefix("multipart/form-data; boundary="))
                let bodyText = String(decoding: req.httpBody ?? Data(), as: UTF8.self)
                #expect(bodyText.contains("name=\"file\"; filename=\"note.txt\""))
                #expect(bodyText.contains("hello attachment"))
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    "id": "att_7",
                    "name": "note.txt",
                    "content_type": "text/plain",
                    "size": 16,
                ])
            case ("GET", "/v2/attachments/download"):
                return MockIMV2HTTPTransport.rawResponse(
                    url: req.url!,
                    status: 200,
                    headers: [
                        "Content-Type": "text/plain",
                        "Content-Disposition": "attachment; filename=\"note.txt\"",
                        "Content-Length": "16",
                    ],
                    data: Data("hello attachment".utf8)
                )
            default:
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, status: 404, body: ["code": "not_found", "message": "missing"])
            }
        }

        let (creds, enrollment, me) = try await IMV2APIClient.enroll(
            serverURL: serverURL,
            inviteCode: "INVITE-123",
            deviceLabel: "Toyo iPhone Duo",
            transport: transport
        )
        #expect(enrollment.deviceID == "dev_new_ios")
        #expect(creds.companyID == "co_toyo")
        #expect(me?.latestSeq == 12)

        let client = IMV2APIClient(credentials: creds, transport: transport)
        try await client.registerPushToken(tokenHex: String(repeating: "ab", count: 32), environment: .production, bundleID: "com.gian.ios")

        let uploaded = try await client.uploadAttachment(
            conversationID: "conv_1",
            filename: "note.txt",
            contentType: "text/plain",
            data: Data("hello attachment".utf8)
        )
        #expect(uploaded.id == "att_7")

        let downloaded = try await client.downloadAttachment(conversationID: "conv_1", attachmentID: "att_7")
        #expect(downloaded.attachment.name == "note.txt")
        #expect(String(decoding: downloaded.data, as: UTF8.self) == "hello attachment")
    }

    @Test func parsesV1AndV2AuthErrorsAccurately() {
        let revokedData = Data("""
        {"error":{"code":"AUTH_DEVICE_REVOKED","message":"This trusted device has been revoked."}}
        """.utf8)
        let revoked = IMV2APIClient.parseAPIError(statusCode: 401, data: revokedData)
        #expect(revoked == .deviceRevoked(message: "This trusted device has been revoked."))
        #expect(revoked.isPermanentAuthFailure)

        let skewData = Data("""
        {"error":{"code":"AUTH_TIMESTAMP_SKEW","message":"Clock skew exceeded."}}
        """.utf8)
        let skew = IMV2APIClient.parseAPIError(statusCode: 401, data: skewData)
        #expect(!skew.isPermanentAuthFailure)

        let v2UnauthData = Data("""
        {"code":"unauthenticated","message":"authentication required","retryable":false}
        """.utf8)
        let v2Unauth = IMV2APIClient.parseAPIError(statusCode: 401, data: v2UnauthData)
        #expect(v2Unauth == .unauthorized(code: "unauthenticated", message: "authentication required"))
        #expect(v2Unauth.isPermanentAuthFailure)

        let localOnlyData = Data("""
        {"code":"FORBIDDEN_LOCAL_ONLY","message":"Local only operation"}
        """.utf8)
        let localOnly = IMV2APIClient.parseAPIError(statusCode: 403, data: localOnlyData)
        #expect(localOnly == .forbiddenLocalOnly(message: "Local only operation"))
    }

    @Test func coversAllV2ConversationMessagePinLaterReadWorkingAndSearchEndpoints() async throws {
        let (creds, _) = makeTestCredentials()
        let nowISO = "2026-12-20T04:00:00.000Z"
        let transport = MockIMV2HTTPTransport { req in
            let path = req.url?.path ?? ""
            let query = req.url?.query ?? ""
            switch (req.httpMethod, path) {
            case ("GET", "/v1/members"):
                #expect(query.contains("include_avatars=false"))
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    "members": [
                        ["id": "bot_pa", "kind": "bot", "handle": "pa_bot", "display_name": "PA Bot", "status": "active", "online": true]
                    ]
                ])
            case ("GET", "/v2/conversations"):
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    ["id": "conv_1", "company_id": "co_toyo", "kind": "channel", "name": "general", "topic": "", "discoverable": true, "archived": false, "created_at": nowISO, "updated_at": nowISO]
                ])
            case ("GET", "/v2/conversation"):
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    "id": "conv_1", "company_id": "co_toyo", "kind": "channel", "name": "general", "topic": "All", "discoverable": true, "archived": false, "created_at": nowISO, "updated_at": nowISO
                ])
            case ("POST", "/v2/conversations/create"):
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    "id": "conv_new", "company_id": "co_toyo", "kind": "channel", "name": "launch", "topic": "Ship", "discoverable": true, "archived": false, "created_at": nowISO, "updated_at": nowISO
                ])
            case ("POST", "/v2/members/upsert"),
                 ("POST", "/v2/conversations/join"),
                 ("POST", "/v2/members/remove"),
                 ("POST", "/v2/messages/edit"),
                 ("POST", "/v2/messages/delete"),
                 ("POST", "/v2/reactions/toggle"),
                 ("POST", "/v2/pins/set"),
                 ("POST", "/v2/later/set"),
                 ("POST", "/v2/read"),
                 ("POST", "/v2/threads/read"),
                 ("DELETE", "/v1/devices/push-token"):
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: ["ok": true])
            case ("POST", "/v2/conversations/dm"):
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    "id": "conv_dm", "company_id": "co_toyo", "kind": "dm", "name": "", "topic": "", "dm_key": "bot_pa:mem_toyo", "discoverable": false, "archived": false, "created_at": nowISO, "updated_at": nowISO
                ])
            case ("GET", "/v2/messages"):
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    ["id": "m1", "client_msg_id": "c1", "conversation_id": "conv_1", "sender": ["kind": "bot", "id": "bot_pa"], "body": "One", "also_send": false, "seq": 1, "created_at": nowISO],
                    ["id": "m2", "client_msg_id": "c2", "conversation_id": "conv_1", "sender": ["kind": "bot", "id": "bot_pa"], "body": "Two", "also_send": false, "seq": 2, "created_at": nowISO],
                ])
            case ("GET", "/v2/pins"):
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    ["conversation_id": "conv_1", "message_id": "m1", "member_id": "mem_toyo", "created_at": nowISO]
                ])
            case ("GET", "/v2/later"):
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    ["conversation_id": "conv_1", "message_id": "m2", "member_id": "mem_toyo", "done": false, "created_at": nowISO]
                ])
            case ("GET", "/v2/conversations/conv_1/working"):
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    "items": [
                        ["actor_id": "bot_pa", "phase": "working", "label": "Compiling", "updated_at": nowISO, "expires_at": "2026-12-20T04:01:30.000Z"]
                    ]
                ])
            case ("GET", "/v2/messages/search"):
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    ["id": "m2", "client_msg_id": "c2", "conversation_id": "conv_1", "sender": ["kind": "bot", "id": "bot_pa"], "body": "Two", "also_send": false, "seq": 2, "created_at": nowISO]
                ])
            default:
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, status: 404, body: ["code": "not_found", "message": path])
            }
        }

        let client = IMV2APIClient(credentials: creds, transport: transport)
        let members = try await client.listMembers()
        #expect(members.count == 1 && members[0].isBot && members[0].online)

        let convs = try await client.listConversations()
        #expect(convs.map(\.id) == ["conv_1"])
        #expect((try await client.getConversation(id: "conv_1")).topic == "All")

        let created = try await client.createChannel(name: "launch", topic: "Ship", discoverable: true, memberIDs: ["bot_pa"])
        #expect(created.id == "conv_new")
        #expect(created.memberIDs.contains("bot_pa"))

        let dm = try await client.openDM(targetMemberID: "bot_pa")
        #expect(dm.peerMemberID(excluding: "mem_toyo") == "bot_pa")

        try await client.joinConversation(id: "conv_1")
        try await client.leaveConversation(id: "conv_1")

        let filtered = try await client.listMessages(conversationID: "conv_1", afterSeq: 1, limit: 10)
        #expect(filtered.map(\.id) == ["m2"])

        try await client.editMessage(conversationID: "conv_1", messageID: "m1", body: "Updated")
        try await client.deleteMessage(conversationID: "conv_1", messageID: "m1")
        try await client.toggleReaction(conversationID: "conv_1", messageID: "m2", emoji: "👍")
        #expect((try await client.listPins(conversationID: "conv_1")).count == 1)
        try await client.setPin(conversationID: "conv_1", messageID: "m1", pinned: true)
        #expect((try await client.listLater()).count == 1)
        try await client.setLater(conversationID: "conv_1", messageID: "m2", saved: true)
        try await client.markRead(conversationID: "conv_1", seq: 2)
        try await client.markThreadRead(conversationID: "conv_1", rootID: "m1", seq: 3)

        let working = try await client.listWorking(conversationID: "conv_1")
        #expect(working.count == 1 && working[0].conversationID == "conv_1" && working[0].phase == .working)

        let hits = try await client.searchMessages(query: "Two", conversationID: "conv_1", limit: 20)
        #expect(hits.map(\.id) == ["m2"])

        try await client.unregisterPushToken()
    }
}

// MARK: - SQLite Cache Tests

struct IMV2SQLiteCacheTests {
    @Test func persistsEntitiesThreadsDraftsAndClearsCleanly() async throws {
        let dbURL = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }

        let t0 = Date(timeIntervalSince1970: 1_770_000_000)
        let t1 = t0.addingTimeInterval(10)
        let t2 = t0.addingTimeInterval(20)

        let member = IMV2Member(id: "bot_pa", kind: .bot, handle: "pa_bot", displayName: "PA Bot", online: true)
        let conv = IMV2Conversation(id: "conv_1", companyID: "co_1", kind: .channel, name: "engineering", topic: "Ship V2", createdAt: t0, updatedAt: t0)
        let rootMsg = IMV2Message(id: "m1", conversationID: "conv_1", clientMsgID: "cm1", seq: 1, sender: IMV2Actor(kind: .human, id: "mem_1"), body: "Root", createdAt: t0)
        let threadReply = IMV2Message(id: "m2", conversationID: "conv_1", clientMsgID: "cm2", seq: 2, sender: IMV2Actor(kind: .bot, id: "bot_pa"), body: "Reply only", rootID: "m1", alsoSend: false, createdAt: t1)
        let alsoSendReply = IMV2Message(id: "m3", conversationID: "conv_1", clientMsgID: "cm3", seq: 3, sender: IMV2Actor(kind: .bot, id: "bot_pa"), body: "Reply + main", rootID: "m1", alsoSend: true, createdAt: t2)

        do {
            let cache = try IMV2SQLiteCache(databaseURL: dbURL)
            try await cache.upsertMembers([member])
            try await cache.upsertConversations([conv])
            try await cache.upsertMessages([rootMsg, threadReply, alsoSendReply])
            try await cache.upsertReadCursor(IMV2ReadCursor(conversationID: "conv_1", memberID: "mem_1", seq: 1))
            try await cache.upsertThreadReadCursor(IMV2ThreadReadCursor(conversationID: "conv_1", memberID: "mem_1", rootID: "m1", seq: 2))
            try await cache.setLastEventSeq(33)
            try await cache.saveDraft(conversationID: "conv_1", rootID: nil, body: "Main draft", updatedAt: t1)
            try await cache.saveDraft(conversationID: "conv_1", rootID: "m1", body: "Thread draft", updatedAt: t2)
        }

        // Reopen fresh instance against the same SQLite file to verify durable persistence!
        let reloaded = try IMV2SQLiteCache(databaseURL: dbURL)
        #expect(try await reloaded.loadMembers() == [member])
        #expect(try await reloaded.loadConversations().map(\.id) == ["conv_1"])
        #expect(try await reloaded.loadLastEventSeq() == 33)

        let mainMessages = try await reloaded.loadMessages(conversationID: "conv_1", rootID: nil)
        #expect(mainMessages.map(\.id) == ["m1", "m3"]) // thread-only m2 excluded; alsoSend m3 included!

        let threadMessages = try await reloaded.loadMessages(conversationID: "conv_1", rootID: "m1")
        #expect(threadMessages.map(\.id) == ["m2", "m3"])

        #expect(try await reloaded.loadDraft(conversationID: "conv_1", rootID: nil)?.body == "Main draft")
        #expect(try await reloaded.loadDraft(conversationID: "conv_1", rootID: "m1")?.body == "Thread draft")

        // Saving empty body deletes draft cleanly.
        try await reloaded.saveDraft(conversationID: "conv_1", rootID: "m1", body: "")
        #expect(try await reloaded.loadDraft(conversationID: "conv_1", rootID: "m1") == nil)

        // clearAll wipes everything.
        try await reloaded.clearAll()
        #expect(try await reloaded.loadMembers().isEmpty)
        #expect(try await reloaded.loadConversations().isEmpty)
        #expect(try await reloaded.loadAllMessages().isEmpty)
        #expect(try await reloaded.loadAllDrafts().isEmpty)
        #expect(try await reloaded.loadLastEventSeq() == 0)
    }
}

// MARK: - WebSocket Client Tests

struct IMV2WebSocketClientTests {
    @Test func circuitBreaksImmediatelyOn401WithoutReconnecting() async throws {
        let (creds, _) = makeTestCredentials()
        let wsURL = URL(string: "wss://im.example.test/v2/ws")!
        let unauthResponse = HTTPURLResponse(url: wsURL, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!
        let firstTask = MockWebSocketTask(steps: [.fail(URLError(.userAuthenticationRequired))], httpResponse: unauthResponse)
        let factory = MockWebSocketFactory(tasks: [firstTask])

        let client = IMV2WebSocketClient(
            credentials: creds,
            factory: factory,
            config: IMV2WebSocketConfig(initialBackoffSeconds: 0.01, maxBackoffSeconds: 0.05, pingIntervalSeconds: 60),
            sleep: { _ in }
        )

        var states: [IMV2ConnectionState] = []
        let stream = await client.events(afterSeq: 10)
        for await event in stream {
            if case .connectionStateChanged(let state) = event {
                states.append(state)
            }
        }

        // Only 1 upgrade attempt should have occurred — zero reconnect spinning!
        #expect(factory.requests.count == 1)
        #expect(factory.requests.first?.url?.absoluteString == "wss://im.example.test/v2/ws?after_seq=10")
        #expect(factory.requests.first?.value(forHTTPHeaderField: IMV2AuthHeaders.signature)?.count == 86)
        guard case .authFailed(let err) = states.last else {
            Issue.record("Expected terminal authFailed state, got \(states)")
            return
        }
        #expect(err.isPermanentAuthFailure)
    }

    @Test func reconnectsWithBackoffAndCatchesUpAfterSeq() async throws {
        let (creds, _) = makeTestCredentials()
        let frame1 = """
        {"seq":12,"company_id":"co_toyo","conversation_id":"conv_1","type":"read.updated","payload":{"conversation_id":"conv_1","member_id":"mem_toyo","seq":5},"created_at":"2026-12-20T04:00:00.000Z"}
        """
        let frame2 = """
        {"seq":15,"company_id":"co_toyo","conversation_id":"conv_1","type":"read.updated","payload":{"conversation_id":"conv_1","member_id":"mem_toyo","seq":9},"created_at":"2026-12-20T04:01:00.000Z"}
        """
        let task1 = MockWebSocketTask(steps: [.frame(.text(frame1)), .fail(URLError(.networkConnectionLost))])
        let task2 = MockWebSocketTask(steps: [.frame(.text(frame2)), .fail(IMV2APIError.deviceRevoked(message: "done"))])
        let factory = MockWebSocketFactory(tasks: [task1, task2])

        let client = IMV2WebSocketClient(
            credentials: creds,
            factory: factory,
            config: IMV2WebSocketConfig(initialBackoffSeconds: 0.01, maxBackoffSeconds: 0.05, pingIntervalSeconds: 60),
            sleep: { _ in },
            catchUp: { afterSeq in
                if afterSeq == 12 {
                    return [.readUpdated(seq: 14, cursor: IMV2ReadCursor(conversationID: "conv_1", memberID: "mem_toyo", seq: 8))]
                }
                return []
            }
        )

        var receivedSeqs: [Int64] = []
        var sawReconnecting = false
        let stream = await client.events(afterSeq: 10)
        for await event in stream {
            if let seq = event.eventSeq {
                receivedSeqs.append(seq)
            }
            if case .connectionStateChanged(.reconnecting) = event {
                sawReconnecting = true
            }
        }

        #expect(sawReconnecting)
        #expect(receivedSeqs == [12, 14, 15])
        #expect(await client.currentSeq() == 15)
        #expect(factory.requests.count == 2)
        #expect(factory.requests[0].url?.query == "after_seq=10")
        #expect(factory.requests[1].url?.query == "after_seq=12")
    }
}

// MARK: - IMV2Store Behavioral Tests

@MainActor
struct IMV2StoreTests {
    @Test func optimisticSendReconcilesWithWSAndClearsDraft() async throws {
        let dbURL = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let cache = try IMV2SQLiteCache(databaseURL: dbURL)
        let (creds, _) = makeTestCredentials()
        let credStore = InMemoryIMV2CredentialStore(initial: creds)
        let clock = ManualClock(Date(timeIntervalSince1970: 1_770_000_100))

        let transport = MockIMV2HTTPTransport { req in
            if req.url?.path == "/v2/messages/send" {
                let body = try JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any]
                let cmsg = body?["client_msg_id"] as? String ?? ""
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    "id": "msg_srv_100",
                    "client_msg_id": cmsg,
                    "conversation_id": "conv_1",
                    "sender": ["kind": "human", "id": creds.memberID],
                    "body": "Ship it!",
                    "also_send": false,
                    "seq": 100,
                    "created_at": IMV2DateCoding.format(clock.now),
                ])
            }
            return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, status: 200, body: [:])
        }

        let store = IMV2Store(
            credentialStore: credStore,
            cache: cache,
            transport: transport,
            now: { clock.now },
            sleep: { _ in }
        )
        await store.bootstrapFromCache()
        await store.setDraft(conversationID: "conv_1", body: "Ship it!")
        #expect(store.draftText(conversationID: "conv_1") == "Ship it!")

        // Send message -> reconciles optimistic placeholder to server msg_srv_100.
        let sent = try await store.sendMessage(conversationID: "conv_1", body: "Ship it!", clientMsgID: "cmsg_unique_1")
        #expect(sent.id == "msg_srv_100")
        #expect(store.draftText(conversationID: "conv_1").isEmpty)

        // Duplicate WS message.created arrives for the same client_msg_id -> still exactly 1 message!
        await store.applyRealtimeEvent(.messageCreated(seq: 100, message: sent))
        let messages = store.messagesByConversation["conv_1"] ?? []
        #expect(messages.count == 1)
        #expect(messages.first?.id == "msg_srv_100")
        #expect(messages.first?.deliveryState == .sent)
        #expect(store.lastEventSeq == 100)
    }

    @Test func editDeleteTombstoneAndSeparateMainVsThreadUnreads() async throws {
        let (creds, _) = makeTestCredentials(memberID: "mem_toyo")
        let store = IMV2Store(credentialStore: InMemoryIMV2CredentialStore(initial: creds), sleep: { _ in })
        await store.bootstrapFromCache()

        let conv = IMV2Conversation(id: "conv_eng", companyID: "co_toyo", kind: .channel, name: "eng")
        await store.applyRealtimeEvent(.conversationCreated(seq: 1, conversation: conv))

        let bot = IMV2Actor(kind: .bot, id: "bot_pa")
        let me = IMV2Actor(kind: .human, id: "mem_toyo")
        let t0 = Date(timeIntervalSince1970: 1_770_000_200)

        // 1. Bot posts 2 main timeline messages; self posts 1 main message.
        let root1 = IMV2Message(id: "m1", conversationID: "conv_eng", clientMsgID: "c1", seq: 10, sender: bot, body: "First", createdAt: t0)
        let root2 = IMV2Message(id: "m2", conversationID: "conv_eng", clientMsgID: "c2", seq: 11, sender: bot, body: "Second", createdAt: t0.addingTimeInterval(1))
        let selfMsg = IMV2Message(id: "m3", conversationID: "conv_eng", clientMsgID: "c3", seq: 12, sender: me, body: "Ack", createdAt: t0.addingTimeInterval(2))
        await store.applyRealtimeEvent(.messageCreated(seq: 10, message: root1))
        await store.applyRealtimeEvent(.messageCreated(seq: 11, message: root2))
        await store.applyRealtimeEvent(.messageCreated(seq: 12, message: selfMsg))
        #expect(store.unreadCountByConversation["conv_eng"] == 2) // selfMsg excluded!

        // 2. Bot posts a thread-only reply under m1 -> MUST NOT increment main conversation unread!
        let reply1 = IMV2Message(id: "r1", conversationID: "conv_eng", clientMsgID: "cr1", seq: 13, sender: bot, body: "Thread detail", rootID: "m1", alsoSend: false, createdAt: t0.addingTimeInterval(3))
        await store.applyRealtimeEvent(.messageCreated(seq: 13, message: reply1))
        #expect(store.unreadCountByConversation["conv_eng"] == 2) // never double-counted!
        #expect(store.threadUnreadCountByRoot["m1"] == 1)
        #expect(store.messagesByConversation["conv_eng"]?.first(where: { $0.id == "m1" })?.replyCount == 1)

        // 3. Edit m2 via WS -> body and editedAt updated.
        var editedM2 = root2
        editedM2.body = "Second (edited)"
        editedM2.editedAt = t0.addingTimeInterval(4)
        await store.applyRealtimeEvent(.messageUpdated(seq: 14, message: editedM2))
        #expect(store.messagesByConversation["conv_eng"]?.first(where: { $0.id == "m2" })?.body == "Second (edited)")
        #expect(store.messagesByConversation["conv_eng"]?.first(where: { $0.id == "m2" })?.isEdited == true)

        // 4. Delete m2 via WS -> tombstone clears body and decrements unread to 1!
        var deletedM2 = editedM2
        deletedM2.deletedAt = t0.addingTimeInterval(5)
        await store.applyRealtimeEvent(.messageDeleted(seq: 15, message: deletedM2))
        let tombstone = store.messagesByConversation["conv_eng"]?.first(where: { $0.id == "m2" })
        #expect(tombstone?.isDeleted == true)
        #expect(tombstone?.body == "")
        #expect(store.unreadCountByConversation["conv_eng"] == 1)

        // 5. Read cursor updates clear main and thread unreads independently.
        await store.applyRealtimeEvent(.readUpdated(seq: 16, cursor: IMV2ReadCursor(conversationID: "conv_eng", memberID: "mem_toyo", seq: 12)))
        #expect(store.unreadCountByConversation["conv_eng"] == 0)
        #expect(store.threadUnreadCountByRoot["m1"] == 1)

        await store.applyRealtimeEvent(.threadReadUpdated(seq: 17, cursor: IMV2ThreadReadCursor(conversationID: "conv_eng", memberID: "mem_toyo", rootID: "m1", seq: 13)))
        #expect(store.threadUnreadCountByRoot["m1"] == 0)
    }

    @Test func workingIndicatorExpiry401CircuitBreakerAndAPNsDeepLinking() async throws {
        let clock = ManualClock(Date(timeIntervalSince1970: 1_770_000_500))
        let (creds, _) = makeTestCredentials()
        let transport = MockIMV2HTTPTransport { req in
            if req.url?.path == "/v1/me" {
                return try MockIMV2HTTPTransport.jsonResponse(
                    url: req.url!,
                    status: 401,
                    body: ["error": ["code": "AUTH_DEVICE_REVOKED", "message": "Device revoked."]]
                )
            }
            return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [])
        }
        let store = IMV2Store(
            credentialStore: InMemoryIMV2CredentialStore(initial: creds),
            transport: transport,
            now: { clock.now },
            sleep: { _ in try await Task.sleep(nanoseconds: 60_000_000_000) }
        )
        await store.bootstrapFromCache()

        // Working indicator appears and then expires when clock advances past expiresAt.
        let ind = IMV2WorkingIndicator(
            conversationID: "conv_dm",
            actorID: "bot_pa",
            rootID: nil,
            phase: .working,
            label: "Running tests",
            updatedAt: clock.now,
            expiresAt: clock.now.addingTimeInterval(30)
        )
        await store.applyRealtimeEvent(.workingUpdated(indicator: ind))
        #expect(store.workingByConversation["conv_dm"]?.count == 1)

        clock.advance(by: 31)
        store.pruneExpiredWorkingIndicators()
        #expect(store.workingByConversation["conv_dm"] == nil)

        // APNs deep-link routing parses userInfo["gian"] and opens conversation + thread.
        let route = store.handlePushNotification(userInfo: [
            "gian": [
                "conversation_id": "conv_dm",
                "root_id": "msg_root_7",
                "message_id": "msg_reply_8",
                "sender_id": "bot_pa",
            ]
        ])
        #expect(route?.conversationID == "conv_dm")
        #expect(route?.rootID == "msg_root_7")
        #expect(store.pendingDeepLinkRoute == route)

        await store.consumePendingDeepLinkRoute()
        #expect(store.pendingDeepLinkRoute == nil)
        #expect(store.selectedConversationID == "conv_dm")
        #expect(store.activeThreadRootID == "msg_root_7")

        // 401 AUTH_DEVICE_REVOKED trips circuit breaker cleanly!
        await store.refreshAll()
        guard case .revoked(let authErr) = store.authState else {
            Issue.record("Expected authState == .revoked, got \(store.authState)")
            return
        }
        #expect(authErr == .deviceRevoked(message: "Device revoked."))
        #expect(store.connectionState == .authFailed(authErr))
    }

    @Test func signOutUnregistersPushClearsCacheAndResetsStore() async throws {
        let dbURL = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let cache = try IMV2SQLiteCache(databaseURL: dbURL)
        let (creds, _) = makeTestCredentials()
        let credStore = InMemoryIMV2CredentialStore(initial: creds)

        let transport = MockIMV2HTTPTransport { req in
            try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: ["ok": true])
        }
        let store = IMV2Store(credentialStore: credStore, cache: cache, transport: transport, sleep: { _ in })
        await store.bootstrapFromCache()
        await store.setDraft(conversationID: "conv_1", body: "Persisted draft")
        await store.applyRealtimeEvent(.conversationCreated(seq: 5, conversation: IMV2Conversation(id: "conv_1", kind: .channel, name: "general")))
        #expect(store.channels.count == 1)
        #expect(try await cache.loadAllDrafts().count == 1)

        await store.signOut()

        #expect(store.authState == .signedOut)
        #expect(store.channels.isEmpty)
        #expect(store.drafts.isEmpty)
        #expect(try credStore.loadCredentials() == nil)
        #expect(try await cache.loadConversations().isEmpty)
        #expect(try await cache.loadAllDrafts().isEmpty)
        #expect(transport.requests.contains { $0.httpMethod == "DELETE" && $0.url?.path == "/v1/devices/push-token" })
    }
}

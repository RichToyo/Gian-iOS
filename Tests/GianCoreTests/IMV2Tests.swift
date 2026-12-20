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

    /// When set, the upgrade "fails" before `didOpenWithProtocol`.
    var openError: Error?

    func resume() {}

    func waitUntilOpen() async throws {
        if let openError { throw openError }
    }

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


// MARK: - P0 Audit Fixes (Thread Split, Reply Counts, Presence, Hydration, Push, Attachments, Later)

private let p0ISO = "2026-12-20T04:00:00.000Z"

/// A lock-guarded value the mock transport's handler can read and change.
private final class P0Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func update<R>(_ body: (inout Value) -> R) -> R { lock.withLock { body(&value) } }
}

private func p0Message(
    _ id: String,
    conv: String = "conv_1",
    seq: Int64,
    root: String = "",
    sender: String = "bot_pa",
    kind: String = "bot",
    body: String = "text",
    replyCount: Int = 0,
    alsoSend: Bool = false
) -> [String: Any] {
    var json: [String: Any] = [
        "id": id, "client_msg_id": "c_\(id)", "conversation_id": conv,
        "sender": ["kind": kind, "id": sender], "body": body, "root_id": root,
        "also_send": alsoSend, "seq": seq, "created_at": p0ISO,
    ]
    if replyCount > 0 { json["reply_count"] = replyCount }
    return json
}

private func p0Conversation(_ id: String, name: String = "general", kind: String = "channel") -> [String: Any] {
    ["id": id, "company_id": "co_toyo", "kind": kind, "name": name, "topic": "", "discoverable": true,
     "archived": false, "created_at": p0ISO, "updated_at": p0ISO]
}

private func p0Member(_ id: String, kind: String = "human", online: Bool = false) -> [String: Any] {
    ["id": id, "kind": kind, "handle": id, "display_name": id.uppercased(), "status": "active", "online": online]
}

private func p0Query(_ request: URLRequest, _ name: String) -> String? {
    URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}

private func p0Decode(_ json: [String: Any]) throws -> IMV2Message {
    try IMV2JSON.makeDecoder().decode(IMV2Message.self, from: JSONSerialization.data(withJSONObject: json))
}

@MainActor
struct IMV2P0StoreTests {
    private func makeStore(
        memberID: String = "mem_toyo",
        attachmentDir: URL? = nil,
        handler: @escaping MockIMV2HTTPTransport.Handler
    ) async -> (IMV2Store, MockIMV2HTTPTransport) {
        let (creds, _) = makeTestCredentials(memberID: memberID)
        let transport = MockIMV2HTTPTransport(handler: handler)
        let store = IMV2Store(
            credentialStore: InMemoryIMV2CredentialStore(initial: creds),
            transport: transport,
            sleep: { _ in },
            attachmentCacheDirectory: attachmentDir
        )
        await store.bootstrapFromCache()
        return (store, transport)
    }

    // P0.1 - thread split

    @Test func openThreadSplitsRootFromRepliesAndMergesRootIntoLoadedTimeline() async throws {
        let (store, _) = await makeStore { req in
            if req.url?.path == "/v2/messages", p0Query(req, "root_id") == "root_1" {
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    p0Message("root_1", seq: 5, body: "Root (edited)", replyCount: 9),
                    p0Message("r_1", seq: 6, root: "root_1"),
                    p0Message("r_2", seq: 7, root: "root_1", sender: "mem_toyo", kind: "human"),
                    p0Message("r_other", seq: 8, root: "root_2"),
                ])
            }
            return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, status: 404, body: ["code": "not_found", "message": "nope"])
        }
        let staleRoot = try p0Decode(p0Message("root_1", seq: 5, body: "Root", replyCount: 1))
        await store.applyRealtimeEvent(.messageCreated(seq: 1, message: staleRoot))

        await store.openThread(conversationID: "conv_1", rootID: "root_1")

        #expect(store.threadMessagesByRoot["root_1"]?.map(\.id) == ["r_1", "r_2"])
        #expect(store.threadRootsByID["root_1"]?.body == "Root (edited)")
        #expect(store.loadedThreadRoots.contains("root_1"))
        let mainRoot = try #require(store.messagesByConversation["conv_1"]?.first { $0.id == "root_1" })
        #expect(mainRoot.body == "Root (edited)")
        #expect(mainRoot.replyCount == 2, "A loaded thread counts its live replies, not the root")
        #expect(store.threadUnreadCountByRoot["root_1"] == 1)
        #expect(store.messagesByConversation["conv_1"]?.count == 1)
    }

    @Test func threadRootMessageFallsBackToGetMessageAndNeverHangs() async throws {
        let (store, transport) = await makeStore { req in
            switch (req.url?.path, p0Query(req, "message_id")) {
            case ("/v2/message", "root_old"):
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: p0Message("root_old", conv: "conv_9", seq: 3, body: "Old root", replyCount: 4))
            case ("/v2/message", _):
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, status: 404, body: ["code": "not_found", "message": "gone"])
            default:
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [])
            }
        }
        let root = await store.threadRootMessage(conversationID: "conv_9", rootID: "root_old")
        #expect(root?.body == "Old root")
        #expect(store.threadRoot(conversationID: "conv_9", rootID: "root_old")?.replyCount == 4)
        let fetches = transport.requests.filter { $0.url?.path == "/v2/message" }
        #expect(fetches.count == 1)
        #expect(p0Query(fetches[0], "conversation_id") == "conv_9")

        // Known now: no second request.
        _ = await store.threadRootMessage(conversationID: "conv_9", rootID: "root_old")
        #expect(transport.requests.filter { $0.url?.path == "/v2/message" }.count == 1)

        // Missing on the server too: returns nil instead of waiting forever.
        let missing = await store.threadRootMessage(conversationID: "conv_9", rootID: "root_missing")
        #expect(missing == nil)
    }

    // P0.2 - reply counts

    @Test func unloadedThreadCountsConfirmedRepliesOnceAndNeverBelowZero() async throws {
        let (store, _) = await makeStore { req in
            try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [])
        }
        await store.applyRealtimeEvent(.messageCreated(seq: 1, message: try p0Decode(p0Message("root", seq: 1, replyCount: 3))))
        func count() -> Int? { store.messagesByConversation["conv_1"]?.first { $0.id == "root" }?.replyCount }
        #expect(count() == 3)

        let reply = try p0Decode(p0Message("r_new", seq: 2, root: "root"))
        await store.applyRealtimeEvent(.messageCreated(seq: 2, message: reply))
        #expect(count() == 4)
        await store.applyRealtimeEvent(.messageCreated(seq: 3, message: reply))
        #expect(count() == 4, "A duplicate created event is counted once")

        var edited = reply
        edited.body = "edited"
        await store.applyRealtimeEvent(.messageUpdated(seq: 4, message: edited))
        #expect(count() == 4, "Edits don't change the count")

        await store.applyRealtimeEvent(.messageDeleted(seq: 5, message: reply))
        #expect(count() == 3)
        await store.applyRealtimeEvent(.messageDeleted(seq: 6, message: reply))
        #expect(count() == 3, "A duplicate deleted event is counted once")

        for (index, id) in ["x1", "x2", "x3", "x4"].enumerated() {
            await store.applyRealtimeEvent(.messageDeleted(seq: Int64(7 + index), message: try p0Decode(p0Message(id, seq: Int64(20 + index), root: "root"))))
        }
        #expect(count() == 0, "Never below zero")
        #expect(store.loadedThreadRoots.isEmpty)
    }

    @Test func loadedThreadUsesLiveReplyCount() async throws {
        let (store, _) = await makeStore { req in
            if req.url?.path == "/v2/messages", p0Query(req, "root_id") == "root" {
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    p0Message("root", seq: 1, replyCount: 7),
                    p0Message("r1", seq: 2, root: "root"),
                ])
            }
            return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [])
        }
        await store.applyRealtimeEvent(.messageCreated(seq: 1, message: try p0Decode(p0Message("root", seq: 1, replyCount: 7))))
        await store.loadThread(conversationID: "conv_1", rootID: "root")
        func count() -> Int? { store.messagesByConversation["conv_1"]?.first { $0.id == "root" }?.replyCount }
        #expect(count() == 1)

        let r2 = try p0Decode(p0Message("r2", seq: 3, root: "root"))
        await store.applyRealtimeEvent(.messageCreated(seq: 3, message: r2))
        await store.applyRealtimeEvent(.messageCreated(seq: 4, message: r2))
        #expect(count() == 2)
        await store.applyRealtimeEvent(.messageDeleted(seq: 5, message: r2))
        #expect(count() == 1)
        #expect(store.threadRootsByID["root"]?.replyCount == 1)
    }

    // P0.3 - presence

    @Test func v2MemberUpdatedNeverClearsDirectoryPresence() async throws {
        let (store, _) = await makeStore { req in
            switch req.url?.path {
            case "/v1/me":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    "company_id": "co_toyo", "member": p0Member("mem_toyo", online: true),
                    "device": ["id": "dev_ios_1", "member_id": "mem_toyo", "device_label": "Duo", "platform": "ios", "public_key": "k", "status": "active"],
                ])
            case "/v1/members":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: ["members": [p0Member("bot_pa", kind: "bot", online: true)]])
            case "/v2/conversations":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [p0Conversation("conv_1")])
            default:
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [])
            }
        }
        await store.refreshAll()
        #expect(store.membersByID["bot_pa"]?.online == true)

        let event = IMV2ConversationMember(actor: IMV2Actor(kind: .bot, id: "bot_pa"), role: .member, online: false)
        await store.applyRealtimeEvent(.memberUpdated(seq: 50, conversationID: "conv_1", member: event))
        #expect(store.membersByID["bot_pa"]?.online == true)
        #expect(store.conversationsByID["conv_1"]?.memberIDs.contains("bot_pa") == true)
        #expect(store.conversationMembersByConversation["conv_1"]?.contains { $0.id == "bot_pa" } == true)
    }

    // P0.4 - actor kinds

    @Test func createChannelAddsBotsAsBotsAndPeopleAsHumans() async throws {
        let (store, transport) = await makeStore { req in
            switch req.url?.path {
            case "/v1/me":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, status: 500, body: ["code": "x", "message": "skip"])
            case "/v2/conversations/create":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: p0Conversation("conv_new", name: "launch"))
            case "/v2/members/upsert":
                let body = try JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any]
                let member = body?["member"] as? [String: Any]
                let actor = member?["actor"] as? [String: Any]
                if actor?["id"] as? String == "bot_pa", actor?["kind"] as? String != "bot" {
                    return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, status: 409, body: ["code": "conflict", "message": "kind mismatch"])
                }
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: ["ok": true])
            default:
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [])
            }
        }
        await store.applyRealtimeEvent(.directoryMemberUpdated(seq: 1, member: IMV2Member(id: "bot_pa", kind: .bot, handle: "pa", displayName: "PA Bot")))
        await store.applyRealtimeEvent(.directoryMemberUpdated(seq: 2, member: IMV2Member(id: "mem_ann", kind: .human, handle: "ann", displayName: "Ann")))

        let conv = try await store.createChannel(name: "launch", memberIDs: ["bot_pa", "mem_ann"])
        #expect(conv.id == "conv_new")
        let kinds = transport.requests.filter { $0.url?.path == "/v2/members/upsert" }.compactMap { req -> String? in
            let body = try? JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any]
            let actor = (body?["member"] as? [String: Any])?["actor"] as? [String: Any]
            return "\(actor?["id"] as? String ?? ""):\(actor?["kind"] as? String ?? "")"
        }
        #expect(kinds == ["bot_pa:bot", "mem_ann:human"])
    }

    // P0.5 - refresh hydration

    @Test func refreshAllHydratesEveryActiveConversationInBoundedParallel() async throws {
        let inFlight = P0Box((now: 0, max: 0))
        let convIDs = ["conv_a", "conv_b", "conv_c", "conv_d", "conv_e"]
        let (store, transport) = await makeStore { req in
            let path = req.url?.path ?? ""
            let conv = p0Query(req, "conversation_id") ?? ""
            let perConversation = ["/v2/members", "/v2/messages", "/v2/read", "/v2/later"].contains(path)
            if perConversation {
                inFlight.update { $0.now += 1; $0.max = max($0.max, $0.now) }
                Thread.sleep(forTimeInterval: 0.01)
                inFlight.update { $0.now -= 1 }
            }
            switch path {
            case "/v1/me":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    "company_id": "co_toyo", "company": ["name": "Example Works"],
                    "member": p0Member("mem_toyo"),
                    "device": ["id": "dev_ios_1", "member_id": "mem_toyo", "device_label": "Duo", "platform": "ios", "public_key": "k", "status": "active"],
                ])
            case "/v1/members":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: ["members": [p0Member("bot_pa", kind: "bot", online: true)]])
            case "/v2/conversations":
                var list = convIDs.map { p0Conversation($0, name: $0) }
                var archived = p0Conversation("conv_old", name: "old")
                archived["archived"] = true
                list.append(archived)
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: list)
            case "/v2/members":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    ["actor": ["kind": "human", "id": "mem_toyo"], "role": "owner", "online": false],
                    ["actor": ["kind": "bot", "id": "bot_pa"], "role": "member", "online": false],
                ])
            case "/v2/messages":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    p0Message("\(conv)_1", conv: conv, seq: 1, body: "hello", replyCount: 2),
                    p0Message("\(conv)_2", conv: conv, seq: 2, body: "latest"),
                ])
            case "/v2/read":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: ["conversation_id": conv, "member_id": "mem_toyo", "seq": 1])
            case "/v2/later":
                let items: [[String: Any]] = conv == "conv_b"
                    ? [["conversation_id": conv, "message_id": "conv_b_1", "member_id": "mem_toyo", "done": false, "created_at": p0ISO]]
                    : []
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: items)
            case "/v2/threads/follows":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    "follows": [["conversation_id": "conv_a", "root_id": "conv_a_1", "member_id": "mem_toyo", "following": true]],
                ])
            case "/v2/events/latest":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: ["latest_seq": 900])
            default:
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, status: 404, body: ["code": "not_found", "message": path])
            }
        }
        store.hydrationConcurrency = 2
        await store.refreshAll()

        #expect(store.workspaceName == "Example Works")
        for convID in convIDs {
            #expect(store.messagesByConversation[convID]?.map(\.id) == ["\(convID)_1", "\(convID)_2"])
            #expect(store.unreadCountByConversation[convID] == 1)
            #expect(store.conversationMembersByConversation[convID]?.count == 2)
            #expect(store.conversationsByID[convID]?.memberIDs.sorted() == ["bot_pa", "mem_toyo"])
            #expect(store.threadRootsByID["\(convID)_1"] != nil)
        }
        #expect(store.messagesByConversation["conv_old"] == nil, "Archived conversations are not hydrated")
        #expect(store.savedItems.map(\.messageID) == ["conv_b_1"])
        #expect(store.isFollowingThread(rootID: "conv_a_1"))
        #expect(store.lastEventSeq == 900)
        #expect(inFlight.get().max <= 2, "At most `hydrationConcurrency` conversations hydrate at once")
        let hydratedConversations = Set(transport.requests.filter { $0.url?.path == "/v2/read" }.compactMap { p0Query($0, "conversation_id") })
        #expect(hydratedConversations == Set(convIDs))
    }

    @Test func workspaceNameFromMeIsPersistedForTheNextLaunch() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("imv2-ws-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (creds, _) = makeTestCredentials(memberID: "mem_toyo")
        let transport = MockIMV2HTTPTransport { req in
            if req.url?.path == "/v1/me" {
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    "company_id": "co_toyo", "company_name": "Example Works",
                    "member": p0Member("mem_toyo"),
                    "device": ["id": "dev_ios_1", "member_id": "mem_toyo", "device_label": "Duo", "platform": "ios", "public_key": "k", "status": "active"],
                ])
            }
            return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [])
        }
        let first = IMV2Store(
            credentialStore: InMemoryIMV2CredentialStore(initial: creds),
            cache: try IMV2SQLiteCache(databaseURL: dir.appendingPathComponent("a.sqlite3")),
            transport: transport,
            sleep: { _ in },
            attachmentCacheDirectory: nil
        )
        await first.bootstrapFromCache()
        #expect(first.workspaceName == nil)
        await first.refreshAll()
        #expect(first.workspaceName == "Example Works")

        // Next launch, offline: the name is there before any request.
        let offline = MockIMV2HTTPTransport { _ in throw URLError(.notConnectedToInternet) }
        let second = IMV2Store(
            credentialStore: InMemoryIMV2CredentialStore(initial: creds),
            cache: try IMV2SQLiteCache(databaseURL: dir.appendingPathComponent("a.sqlite3")),
            transport: offline,
            sleep: { _ in },
            attachmentCacheDirectory: nil
        )
        await second.bootstrapFromCache()
        #expect(second.workspaceName == "Example Works")

        await second.signOut()
        #expect(second.workspaceName == nil)
    }

    @Test func readCursorsCountAsSyncedOnlyAfterTheServerAnswers() async throws {
        let (store, _) = await makeStore { req in
            switch req.url?.path ?? "" {
            case "/v2/messages":
                if p0Query(req, "root_id") == "root_1" {
                    return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                        p0Message("root_1", seq: 1, replyCount: 1),
                        p0Message("r_1", seq: 3, root: "root_1"),
                    ])
                }
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    p0Message("root_1", seq: 1, replyCount: 1),
                    p0Message("m_2", seq: 2),
                ])
            case "/v2/read":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: ["conversation_id": "conv_1", "member_id": "mem_toyo", "seq": 2])
            case "/v2/threads/read":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    "conversation_id": "conv_1", "member_id": "mem_toyo", "root_id": "root_1", "seq": 1,
                ])
            default:
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [])
            }
        }
        #expect(!store.syncedReadCursorConversations.contains("conv_1"))
        await store.selectConversation("conv_1")
        #expect(store.syncedReadCursorConversations.contains("conv_1"))
        #expect(store.readCursorByConversation["conv_1"] == 2, "the cursor is the server's, not a local guess")

        #expect(!store.syncedThreadReadCursorRoots.contains("root_1"))
        await store.openThread(conversationID: "conv_1", rootID: "root_1")
        #expect(store.syncedThreadReadCursorRoots.contains("root_1"))
        #expect(store.threadReadCursorByRoot["root_1"] == 1)
    }

    @Test func readCursorIsMarkedSyncedEvenWhenTheServerFails() async throws {
        let (store, _) = await makeStore { req in
            if req.url?.path == "/v2/read" {
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, status: 500, body: ["code": "x", "message": "down"])
            }
            return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [])
        }
        await store.selectConversation("conv_1")
        #expect(store.syncedReadCursorConversations.contains("conv_1"), "a failed fetch must not leave the New line waiting forever")
    }

    @Test func followThreadPostsAndRevertsOnFailure() async throws {
        let shouldFail = P0Box(false)
        let (store, transport) = await makeStore { req in
            if req.url?.path == "/v2/threads/follow" {
                let fail = shouldFail.get()
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, status: fail ? 500 : 200, body: fail ? ["code": "x", "message": "down"] : ["ok": true])
            }
            return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [])
        }
        try await store.setThreadFollow(conversationID: "conv_1", rootID: "root", following: true)
        #expect(store.isFollowingThread(rootID: "root"))
        let body = try JSONSerialization.jsonObject(with: transport.requests.last?.httpBody ?? Data()) as? [String: Any]
        #expect(body?["root_id"] as? String == "root")
        #expect(body?["following"] as? Bool == true)

        shouldFail.update { $0 = true }
        await #expect(throws: IMV2APIError.self) {
            try await store.setThreadFollow(conversationID: "conv_1", rootID: "root", following: false)
        }
        #expect(store.isFollowingThread(rootID: "root"), "A failed unfollow is rolled back")
    }

    // P0.6 - selection

    @Test func selectConversationCanPreserveTheOpenThread() async throws {
        let (store, _) = await makeStore { req in try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: []) }
        await store.openThread(conversationID: "conv_1", rootID: "root")
        await store.selectConversation("conv_2", preserveThread: true)
        #expect(store.selectedConversationID == "conv_2")
        #expect(store.activeThreadRootID == "root")
        await store.selectConversation("conv_3")
        #expect(store.activeThreadRootID == nil)
    }

    // P0.7 - push routing

    @Test func pushTapOpensThreadAndPublishesDeepLinkRequest() async throws {
        let (store, transport) = await makeStore { req in
            if req.url?.path == "/v2/messages", p0Query(req, "root_id") == "root_7" {
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [
                    p0Message("root_7", conv: "conv_dm", seq: 1, replyCount: 1),
                    p0Message("reply_8", conv: "conv_dm", seq: 2, root: "root_7"),
                ])
            }
            return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [])
        }
        #expect(store.handlePushNotification(userInfo: ["aps": ["alert": "x"]]) == nil, "Not a Gian IM payload")

        let route = store.handlePushNotification(userInfo: [
            "aps": ["alert": ["title": "PA Bot", "body": "Done"]],
            "gian": ["conversation_id": "conv_dm", "root_id": "root_7", "message_id": "reply_8"],
        ])
        #expect(route?.rootID == "root_7")
        let consumed = await store.consumePendingDeepLinkRoute()
        #expect(consumed == route)
        #expect(store.deepLinkRequest?.route == route)
        #expect(store.pendingDeepLinkRoute == nil)
        #expect(store.selectedConversationID == "conv_dm")
        #expect(store.activeThreadRootID == "root_7")
        #expect(store.threadMessagesByRoot["root_7"]?.map(\.id) == ["reply_8"])
        #expect(store.threadRootsByID["root_7"] != nil)
        #expect(transport.requests.contains { p0Query($0, "root_id") == "root_7" })

        // A second tap on the same route is a new request.
        let firstID = store.deepLinkRequest?.id
        store.handlePushNotification(userInfo: ["gian": ["conversation_id": "conv_dm"]])
        await store.consumePendingDeepLinkRoute()
        #expect(store.deepLinkRequest?.id != firstID)
        #expect(store.activeThreadRootID == nil)
        #expect(await store.consumePendingDeepLinkRoute() == nil)
    }

    @Test func deviceTokenIsRegisteredNowOrAfterEnrollment() async throws {
        let (store, transport) = await makeStore { req in try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: ["ok": true]) }
        try await store.registerDevicePushToken("ABCDEF01", environment: .sandbox, bundleID: "dev.gian.ios")
        let request = try #require(transport.requests.first { $0.url?.path == "/v1/devices/push-token" })
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        #expect(body?["token"] as? String == "abcdef01")
        #expect(body?["environment"] as? String == "sandbox")
        #expect(body?["bundle_id"] as? String == "dev.gian.ios")
    }

    // P0.7 - attachments

    @Test func attachmentDataUsesMemoryThenDiskCache() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("imv2-att-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let payload = Data("PNGDATA".utf8)
        let handler: MockIMV2HTTPTransport.Handler = { req in
            switch req.url?.path {
            case "/v2/attachments/download":
                return MockIMV2HTTPTransport.rawResponse(url: req.url!, headers: ["Content-Type": "image/png"], data: payload)
            case "/v2/attachments/upload":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: ["id": "att_up", "name": "", "content_type": "", "size": 0])
            default:
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [])
            }
        }
        let (store, transport) = await makeStore(attachmentDir: dir, handler: handler)
        #expect(try await store.attachmentData(conversationID: "conv_1", attachmentID: "att_1") == payload)
        #expect(try await store.attachmentData(conversationID: "conv_1", attachmentID: "att_1") == payload)
        #expect(transport.requests.filter { $0.url?.path == "/v2/attachments/download" }.count == 1)

        // A fresh store (relaunch) reads the disk cache.
        let (relaunched, relaunchedTransport) = await makeStore(attachmentDir: dir, handler: handler)
        #expect(try await relaunched.attachmentData(conversationID: "conv_1", attachmentID: "att_1") == payload)
        #expect(relaunchedTransport.requests.isEmpty)

        // Uploads seed the cache and fill in missing metadata.
        let uploaded = try await relaunched.uploadAttachment(conversationID: "conv_1", filename: "shot.png", contentType: "image/png", data: Data("UP".utf8))
        #expect(uploaded.id == "att_up" && uploaded.name == "shot.png" && uploaded.contentType == "image/png" && uploaded.size == 2)
        #expect(try await relaunched.attachmentData(conversationID: "conv_1", attachmentID: "att_up") == Data("UP".utf8))
        #expect(!relaunchedTransport.requests.contains { $0.url?.path == "/v2/attachments/download" })

        await relaunched.signOut()
        #expect(!FileManager.default.fileExists(atPath: dir.path), "Sign out clears the attachment cache")
    }

    // P0.7 - Later done

    @Test func setLaterDoneMarksAndReopensAndRollsBack() async throws {
        let fail = P0Box(false)
        let (store, transport) = await makeStore { req in
            if req.url?.path == "/v2/later/done" {
                let shouldFail = fail.get()
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, status: shouldFail ? 500 : 200, body: shouldFail ? ["code": "x", "message": "down"] : ["ok": true])
            }
            return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: ["ok": true])
        }
        try await store.setLater(conversationID: "conv_1", messageID: "m1", saved: true)
        let itemID = try #require(store.savedItems.first?.id)

        try await store.setLaterDone(itemID: itemID, done: true)
        #expect(store.savedItems.first?.done == true)
        let body = try JSONSerialization.jsonObject(with: transport.requests.last?.httpBody ?? Data()) as? [String: Any]
        #expect(body?["message_id"] as? String == "m1")
        #expect(body?["done"] as? Bool == true)

        try await store.setLaterDone(itemID: itemID, done: false)
        #expect(store.savedItems.first?.done == false)

        fail.update { $0 = true }
        await #expect(throws: IMV2APIError.self) { try await store.setLaterDone(itemID: itemID, done: true) }
        #expect(store.savedItems.first?.done == false)
        await #expect(throws: IMV2APIError.self) { try await store.setLaterDone(itemID: "missing", done: true) }
    }

    @Test func hydrateMessageFetchesSavedMessagesOutsideTheTimeline() async throws {
        let (store, _) = await makeStore { req in
            if req.url?.path == "/v2/message" {
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: ["message": p0Message("old_saved", seq: 2, body: "From last month")])
            }
            return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [])
        }
        let message = await store.hydrateMessage(conversationID: "conv_1", messageID: "old_saved")
        #expect(message?.body == "From last month")
        #expect(store.message(id: "old_saved", conversationID: "conv_1")?.body == "From last month")
    }
}

struct IMV2P0WireTests {
    @Test func decodesFollowsLatestSeqAndWorkspaceNameVariants() throws {
        let follows = try IMV2APIClient.decodeList(
            IMV2ThreadFollow.self,
            from: Data(#"[{"conversation_id":"c","root_id":"r","member_id":"m"}]"#.utf8),
            wrapperKeys: ["follows"]
        )
        #expect(follows.first?.following == true && follows.first?.id == "c:r")
        let wrapped = try IMV2APIClient.decodeList(
            IMV2ThreadFollow.self,
            from: Data(#"{"items":[{"conversation_id":"c","root_id":"r2","following":false}]}"#.utf8),
            wrapperKeys: ["follows", "items"]
        )
        #expect(wrapped.first?.rootID == "r2" && wrapped.first?.following == false)
        #expect(try IMV2APIClient.decodeList(IMV2ThreadFollow.self, from: Data(#"{"follows":null}"#.utf8), wrapperKeys: ["follows"]).isEmpty)

        #expect(try IMV2APIClient.decodeSeq(from: Data("42".utf8)) == 42)
        #expect(try IMV2APIClient.decodeSeq(from: Data(#"{"seq":7}"#.utf8)) == 7)
        #expect(try IMV2APIClient.decodeSeq(from: Data(#"{"latest_seq":9}"#.utf8)) == 9)

        let device = #""device":{"id":"d","member_id":"m","device_label":"l","platform":"ios","public_key":"k","status":"active"}"#
        let member = #""member":{"id":"m","kind":"human","handle":"m","display_name":"M","status":"active"}"#
        for (json, expected) in [
            ("{\(member),\(device),\"company_name\":\"Acme\"}", "Acme"),
            ("{\(member),\(device),\"company\":{\"id\":\"co\",\"display_name\":\"Acme Co\"}}", "Acme Co"),
            ("{\(member),\(device),\"workspace_name\":\" Acme WS \"}", "Acme WS"),
            ("{\(member),\(device)}", nil),
        ] as [(String, String?)] {
            let me = try IMV2JSON.makeDecoder().decode(IMV2MeResponse.self, from: Data(json.utf8))
            #expect(me.workspaceName == expected)
        }
    }

    @Test func getMessageAndFollowEndpointsMatchWireContract() async throws {
        let (creds, _) = makeTestCredentials()
        let transport = MockIMV2HTTPTransport { req in
            switch req.url?.path {
            case "/v2/message":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: p0Message("m9", seq: 9))
            case "/v2/threads/follows":
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: [["conversation_id": "conv_1", "root_id": "m9"]])
            default:
                return try MockIMV2HTTPTransport.jsonResponse(url: req.url!, body: ["ok": true])
            }
        }
        let client = IMV2APIClient(credentials: creds, transport: transport)
        #expect(try await client.getMessage(conversationID: "conv_1", messageID: "m9").seq == 9)
        #expect(try await client.listThreadFollows().map(\.rootID) == ["m9"])
        try await client.followThread(conversationID: "conv_1", rootID: "m9", following: true)

        let get = transport.requests[0]
        #expect(get.httpMethod == "GET")
        #expect(p0Query(get, "conversation_id") == "conv_1" && p0Query(get, "message_id") == "m9")
        #expect(get.value(forHTTPHeaderField: IMV2AuthHeaders.signature) != nil)
        let follow = transport.requests[2]
        #expect(follow.httpMethod == "POST" && follow.url?.path == "/v2/threads/follow")
        let body = try JSONSerialization.jsonObject(with: follow.httpBody ?? Data()) as? [String: Any]
        #expect(body?["conversation_id"] as? String == "conv_1")
        #expect((body?["actor"] as? [String: Any])?["id"] as? String == creds.memberID)
        #expect(body?["op_id"] as? String != nil)
    }

    @Test func webSocketReportsConnectedOnlyAfterTheHandshakeOpens() async throws {
        let (creds, _) = makeTestCredentials()
        let refused = MockWebSocketTask(steps: [])
        refused.openError = URLError(.badServerResponse)
        let opens = MockWebSocketTask(steps: [.fail(IMV2APIError.deviceRevoked(message: "stop"))])
        let factory = MockWebSocketFactory(tasks: [refused, opens])
        let client = IMV2WebSocketClient(
            credentials: creds,
            factory: factory,
            config: IMV2WebSocketConfig(initialBackoffSeconds: 0.01, maxBackoffSeconds: 0.01, pingIntervalSeconds: 60),
            sleep: { _ in }
        )
        var states: [String] = []
        for await event in await client.events(afterSeq: 0) {
            if case .connectionStateChanged(let state) = event {
                switch state {
                case .connecting: states.append("connecting")
                case .connected: states.append("connected")
                case .reconnecting: states.append("reconnecting")
                case .authFailed: states.append("authFailed")
                case .disconnected: states.append("disconnected")
                }
            }
        }
        #expect(states.prefix(4) == ["connecting", "reconnecting", "reconnecting", "connected"], "\(states)")
        #expect(states.filter { $0 == "connected" }.count == 1, "The refused socket never reported connected")
        #expect(states.last == "authFailed")
    }
}

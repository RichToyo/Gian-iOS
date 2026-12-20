import Foundation

// MARK: - Connection State & Realtime Events

public enum IMV2ConnectionState: Sendable, Equatable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int, nextRetrySeconds: TimeInterval)
    case authFailed(IMV2APIError)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

public enum IMV2RealtimeEvent: Sendable, Equatable {
    case connectionStateChanged(IMV2ConnectionState)
    case messageCreated(seq: Int64, message: IMV2Message)
    case messageUpdated(seq: Int64, message: IMV2Message)
    case messageDeleted(seq: Int64, message: IMV2Message)
    case reactionUpdated(seq: Int64, message: IMV2Message)
    case pinUpdated(seq: Int64, pin: IMV2Pin, pinned: Bool)
    case readUpdated(seq: Int64, cursor: IMV2ReadCursor)
    case threadReadUpdated(seq: Int64, cursor: IMV2ThreadReadCursor)
    case workingUpdated(indicator: IMV2WorkingIndicator)
    case memberUpdated(seq: Int64, conversationID: String, member: IMV2ConversationMember)
    case memberRemoved(seq: Int64, conversationID: String, member: IMV2ConversationMember)
    case directoryMemberUpdated(seq: Int64, member: IMV2Member)
    case conversationCreated(seq: Int64, conversation: IMV2Conversation)
    case conversationUpdated(seq: Int64, conversation: IMV2Conversation)
    case conversationDeleted(seq: Int64, conversation: IMV2Conversation)
    case unknown(seq: Int64, type: String, conversationID: String)

    public var eventSeq: Int64? {
        switch self {
        case .messageCreated(let seq, _),
             .messageUpdated(let seq, _),
             .messageDeleted(let seq, _),
             .reactionUpdated(let seq, _),
             .pinUpdated(let seq, _, _),
             .readUpdated(let seq, _),
             .threadReadUpdated(let seq, _),
             .memberUpdated(let seq, _, _),
             .memberRemoved(let seq, _, _),
             .directoryMemberUpdated(let seq, _),
             .conversationCreated(let seq, _),
             .conversationUpdated(let seq, _),
             .conversationDeleted(let seq, _),
             .unknown(let seq, _, _):
            return seq > 0 ? seq : nil
        case .connectionStateChanged, .workingUpdated:
            return nil
        }
    }
}

// MARK: - Wire Event Decoder

public enum IMV2EventDecoder {
    private struct WireEnvelope: Decodable {
        let seq: Int64?
        let companyID: String?
        let conversationID: String?
        let type: String
        let payload: RawJSON?
        // Ephemeral working.updated top-level fields
        let actorID: String?
        let rootID: String?
        let phase: IMV2WorkingPhase?
        let label: String?
        let updatedAt: Date?
        let expiresAt: Date?

        enum CodingKeys: String, CodingKey {
            case seq
            case companyID = "company_id"
            case conversationID = "conversation_id"
            case type
            case payload
            case actorID = "actor_id"
            case rootID = "root_id"
            case phase
            case label
            case updatedAt = "updated_at"
            case expiresAt = "expires_at"
        }
    }

    private struct PinPayload: Decodable {
        let conversationID: String
        let messageID: String
        let memberID: String
        let createdAt: Date
        let pinned: Bool

        enum CodingKeys: String, CodingKey {
            case conversationID = "conversation_id"
            case messageID = "message_id"
            case memberID = "member_id"
            case createdAt = "created_at"
            case pinned
        }
    }

    private struct DirectoryMemberPayload: Decodable {
        let member: IMV2Member
    }

    /// Captures arbitrary nested JSON bytes for typed payload decoding.
    private struct RawJSON: Decodable {
        let data: Data

        init(from decoder: any Decoder) throws {
            let value = try AnyDecodable(from: decoder)
            self.data = try JSONSerialization.data(withJSONObject: value.foundationObject, options: [])
        }
    }

    private struct AnyDecodable: Decodable {
        let foundationObject: Any

        init(from decoder: any Decoder) throws {
            if let container = try? decoder.container(keyedBy: DynamicCodingKey.self) {
                var dict: [String: Any] = [:]
                for key in container.allKeys {
                    let nested = try container.decode(AnyDecodable.self, forKey: key)
                    dict[key.stringValue] = nested.foundationObject
                }
                self.foundationObject = dict
            } else if var unkeyed = try? decoder.unkeyedContainer() {
                var array: [Any] = []
                while !unkeyed.isAtEnd {
                    let item = try unkeyed.decode(AnyDecodable.self)
                    array.append(item.foundationObject)
                }
                self.foundationObject = array
            } else {
                let single = try decoder.singleValueContainer()
                if single.decodeNil() {
                    self.foundationObject = NSNull()
                } else if let bool = try? single.decode(Bool.self) {
                    self.foundationObject = bool
                } else if let int = try? single.decode(Int64.self) {
                    self.foundationObject = int
                } else if let double = try? single.decode(Double.self) {
                    self.foundationObject = double
                } else if let string = try? single.decode(String.self) {
                    self.foundationObject = string
                } else {
                    throw DecodingError.dataCorruptedError(in: single, debugDescription: "Unsupported JSON value")
                }
            }
        }
    }

    private struct DynamicCodingKey: CodingKey {
        var stringValue: String
        var intValue: Int?
        init?(stringValue: String) { self.stringValue = stringValue; self.intValue = nil }
        init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
    }

    public static func decodeEvent(from data: Data) throws -> IMV2RealtimeEvent {
        let decoder = IMV2JSON.makeDecoder()
        let envelope = try decoder.decode(WireEnvelope.self, from: data)
        return try materialize(envelope: envelope, decoder: decoder)
    }

    public static func decodeEventArray(from data: Data) throws -> [IMV2RealtimeEvent] {
        let decoder = IMV2JSON.makeDecoder()
        let envelopes = try decoder.decode([WireEnvelope].self, from: data)
        return try envelopes.map { try materialize(envelope: $0, decoder: decoder) }
    }

    private static func materialize(envelope: WireEnvelope, decoder: JSONDecoder) throws -> IMV2RealtimeEvent {
        let seq = envelope.seq ?? 0
        let convID = envelope.conversationID ?? ""

        if envelope.type == "working.updated" {
            if let actorID = envelope.actorID, let phase = envelope.phase {
                return .workingUpdated(indicator: IMV2WorkingIndicator(
                    conversationID: convID,
                    actorID: actorID,
                    rootID: envelope.rootID,
                    phase: phase,
                    label: envelope.label,
                    updatedAt: envelope.updatedAt ?? Date(),
                    expiresAt: envelope.expiresAt
                ))
            }
            if let payloadData = envelope.payload?.data {
                var ind = try decoder.decode(IMV2WorkingIndicator.self, from: payloadData)
                if ind.conversationID.isEmpty { ind.conversationID = convID }
                return .workingUpdated(indicator: ind)
            }
        }

        guard let payloadData = envelope.payload?.data else {
            return .unknown(seq: seq, type: envelope.type, conversationID: convID)
        }

        switch envelope.type {
        case "message.created":
            let message = try decoder.decode(IMV2Message.self, from: payloadData)
            return .messageCreated(seq: seq, message: message)

        case "message.updated":
            let message = try decoder.decode(IMV2Message.self, from: payloadData)
            return .messageUpdated(seq: seq, message: message)

        case "message.deleted":
            let message = try decoder.decode(IMV2Message.self, from: payloadData)
            return .messageDeleted(seq: seq, message: message)

        case "reaction.updated":
            let message = try decoder.decode(IMV2Message.self, from: payloadData)
            return .reactionUpdated(seq: seq, message: message)

        case "pin.updated":
            let pinPayload = try decoder.decode(PinPayload.self, from: payloadData)
            let pin = IMV2Pin(
                conversationID: pinPayload.conversationID,
                messageID: pinPayload.messageID,
                memberID: pinPayload.memberID,
                createdAt: pinPayload.createdAt
            )
            return .pinUpdated(seq: seq, pin: pin, pinned: pinPayload.pinned)

        case "read.updated":
            let cursor = try decoder.decode(IMV2ReadCursor.self, from: payloadData)
            return .readUpdated(seq: seq, cursor: cursor)

        case "thread.read.updated", "thread_read.updated":
            let cursor = try decoder.decode(IMV2ThreadReadCursor.self, from: payloadData)
            return .threadReadUpdated(seq: seq, cursor: cursor)

        case "member.updated":
            if let convMember = try? decoder.decode(IMV2ConversationMember.self, from: payloadData) {
                return .memberUpdated(seq: seq, conversationID: convID, member: convMember)
            }
            if let dirPayload = try? decoder.decode(DirectoryMemberPayload.self, from: payloadData) {
                return .directoryMemberUpdated(seq: seq, member: dirPayload.member)
            }
            if let dirMember = try? decoder.decode(IMV2Member.self, from: payloadData) {
                return .directoryMemberUpdated(seq: seq, member: dirMember)
            }
            return .unknown(seq: seq, type: envelope.type, conversationID: convID)

        case "member.removed":
            let convMember = try decoder.decode(IMV2ConversationMember.self, from: payloadData)
            return .memberRemoved(seq: seq, conversationID: convID, member: convMember)

        case "conversation.created":
            let conv = try decoder.decode(IMV2Conversation.self, from: payloadData)
            return .conversationCreated(seq: seq, conversation: conv)

        case "conversation.updated":
            let conv = try decoder.decode(IMV2Conversation.self, from: payloadData)
            return .conversationUpdated(seq: seq, conversation: conv)

        case "conversation.deleted":
            let conv = try decoder.decode(IMV2Conversation.self, from: payloadData)
            return .conversationDeleted(seq: seq, conversation: conv)

        default:
            return .unknown(seq: seq, type: envelope.type, conversationID: convID)
        }
    }
}

// MARK: - Injectable WebSocket Abstraction

public enum IMV2WebSocketFrame: Sendable {
    case text(String)
    case data(Data)
}

public protocol IMV2WebSocketTaskProtocol: Sendable {
    func resume()
    /// Returns once the server accepted the upgrade (`didOpenWithProtocol`);
    /// throws if the handshake failed or the socket closed first.
    func waitUntilOpen() async throws
    func receive() async throws -> IMV2WebSocketFrame
    func sendPing() async throws
    func cancel(closeCode: URLSessionWebSocketTask.CloseCode)
    var httpResponse: HTTPURLResponse? { get }
}

public protocol IMV2WebSocketFactory: Sendable {
    func makeWebSocketTask(for request: URLRequest) -> any IMV2WebSocketTaskProtocol
}

private final class URLSessionWebSocketTaskAdapter: IMV2WebSocketTaskProtocol, @unchecked Sendable {
    private enum OpenState {
        case pending([CheckedContinuation<Void, Error>])
        case opened
        case failed(Error)
    }

    private let task: URLSessionWebSocketTask
    private let lock = NSLock()
    private var openState: OpenState = .pending([])

    init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    var httpResponse: HTTPURLResponse? {
        task.response as? HTTPURLResponse
    }

    func resume() {
        task.resume()
    }

    func waitUntilOpen() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            switch openState {
            case .pending(var waiters):
                waiters.append(continuation)
                openState = .pending(waiters)
                lock.unlock()
            case .opened:
                lock.unlock()
                continuation.resume()
            case .failed(let error):
                lock.unlock()
                continuation.resume(throwing: error)
            }
        }
    }

    /// `urlSession(_:webSocketTask:didOpenWithProtocol:)`.
    func markOpened() {
        settle(.opened)
    }

    /// The handshake failed, or the socket closed before opening.
    func markFailed(_ error: Error) {
        settle(.failed(error))
    }

    private func settle(_ next: OpenState) {
        lock.lock()
        guard case .pending(let waiters) = openState else {
            lock.unlock()
            return
        }
        openState = next
        lock.unlock()
        for waiter in waiters {
            switch next {
            case .opened: waiter.resume()
            case .failed(let error): waiter.resume(throwing: error)
            case .pending: break
            }
        }
    }

    func receive() async throws -> IMV2WebSocketFrame {
        let message = try await task.receive()
        switch message {
        case .string(let text):
            return .text(text)
        case .data(let data):
            return .data(data)
        @unknown default:
            return .data(Data())
        }
    }

    func sendPing() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    func cancel(closeCode: URLSessionWebSocketTask.CloseCode) {
        task.cancel(with: closeCode, reason: nil)
        markFailed(CancellationError())
    }
}

/// Routes URLSession WebSocket delegate callbacks to the adapter of each task.
private final class WebSocketOpenRouter: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var adapters: [Int: URLSessionWebSocketTaskAdapter] = [:]

    func register(_ adapter: URLSessionWebSocketTaskAdapter, for task: URLSessionTask) {
        lock.withLock { adapters[task.taskIdentifier] = adapter }
    }

    private func adapter(for task: URLSessionTask, remove: Bool = false) -> URLSessionWebSocketTaskAdapter? {
        lock.withLock {
            remove ? adapters.removeValue(forKey: task.taskIdentifier) : adapters[task.taskIdentifier]
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        adapter(for: webSocketTask)?.markOpened()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        adapter(for: webSocketTask)?.markFailed(URLError(.networkConnectionLost))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        adapter(for: task, remove: true)?.markFailed(error ?? URLError(.networkConnectionLost))
    }
}

public final class URLSessionIMV2WebSocketFactory: IMV2WebSocketFactory {
    private let session: URLSession
    private let router: WebSocketOpenRouter

    public init(configuration: URLSessionConfiguration = .default) {
        let router = WebSocketOpenRouter()
        self.router = router
        self.session = URLSession(configuration: configuration, delegate: router, delegateQueue: nil)
    }

    public func makeWebSocketTask(for request: URLRequest) -> any IMV2WebSocketTaskProtocol {
        let task = session.webSocketTask(with: request)
        let adapter = URLSessionWebSocketTaskAdapter(task: task)
        router.register(adapter, for: task)
        return adapter
    }
}

// MARK: - IM V2 WebSocket Client

public struct IMV2WebSocketConfig: Sendable {
    public var initialBackoffSeconds: TimeInterval
    public var maxBackoffSeconds: TimeInterval
    public var pingIntervalSeconds: TimeInterval

    public init(
        initialBackoffSeconds: TimeInterval = 1.0,
        maxBackoffSeconds: TimeInterval = 30.0,
        pingIntervalSeconds: TimeInterval = 25.0
    ) {
        self.initialBackoffSeconds = initialBackoffSeconds
        self.maxBackoffSeconds = maxBackoffSeconds
        self.pingIntervalSeconds = pingIntervalSeconds
    }
}

public actor IMV2WebSocketClient {
    public typealias CatchUpHandler = @Sendable (_ afterSeq: Int64) async throws -> [IMV2RealtimeEvent]
    public typealias SleepHandler = @Sendable (_ seconds: TimeInterval) async throws -> Void

    private let credentials: IMV2SessionCredentials
    private let factory: any IMV2WebSocketFactory
    private let config: IMV2WebSocketConfig
    private let now: @Sendable () -> Date
    private let sleep: SleepHandler
    private let catchUp: CatchUpHandler?

    private var activeTask: Task<Void, Never>?
    private var currentSocket: (any IMV2WebSocketTaskProtocol)?
    private var continuation: AsyncStream<IMV2RealtimeEvent>.Continuation?
    private var lastSeq: Int64 = 0
    private var isStopped = false

    public init(
        credentials: IMV2SessionCredentials,
        factory: any IMV2WebSocketFactory = URLSessionIMV2WebSocketFactory(),
        config: IMV2WebSocketConfig = IMV2WebSocketConfig(),
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping SleepHandler = { seconds in
            let nanos = UInt64(max(0, seconds) * 1_000_000_000)
            try await Task.sleep(nanoseconds: nanos)
        },
        catchUp: CatchUpHandler? = nil
    ) {
        self.credentials = credentials
        self.factory = factory
        self.config = config
        self.now = now
        self.sleep = sleep
        self.catchUp = catchUp
    }

    public func currentSeq() -> Int64 {
        lastSeq
    }

    /// Starts streaming `/v2/ws` events with signed Ed25519 headers, `after_seq` cursor resume,
    /// heartbeat pings, and exponential backoff reconnect that stops permanently on 401/device-revoked.
    public func events(afterSeq: Int64 = 0) -> AsyncStream<IMV2RealtimeEvent> {
        disconnect()
        isStopped = false
        lastSeq = max(0, afterSeq)

        let (stream, cont) = AsyncStream<IMV2RealtimeEvent>.makeStream(bufferingPolicy: .unbounded)
        self.continuation = cont
        cont.onTermination = { [weak self] _ in
            Task { await self?.disconnect() }
        }

        activeTask = Task { [weak self] in
            await self?.runLoop()
        }
        return stream
    }

    public func disconnect() {
        isStopped = true
        activeTask?.cancel()
        activeTask = nil
        currentSocket?.cancel(closeCode: .goingAway)
        currentSocket = nil
        if let cont = continuation {
            cont.yield(.connectionStateChanged(.disconnected))
            cont.finish()
            continuation = nil
        }
    }

    /// Builds a signed WebSocket upgrade `URLRequest` for `/v2/ws`.
    public static func makeSignedUpgradeRequest(
        credentials: IMV2SessionCredentials,
        afterSeq: Int64 = 0,
        timestamp: Date = Date()
    ) throws -> URLRequest {
        var queryItems: [URLQueryItem] = []
        if afterSeq > 0 {
            queryItems.append(URLQueryItem(name: "after_seq", value: String(afterSeq)))
        }
        let httpURL = try IMV2APIClient.buildURL(base: credentials.serverURL, path: "/v2/ws", queryItems: queryItems)
        guard var components = URLComponents(url: httpURL, resolvingAgainstBaseURL: false) else {
            throw IMV2APIError.invalidURL(httpURL.absoluteString)
        }
        switch components.scheme?.lowercased() {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        default: break
        }
        guard let wsURL = components.url else {
            throw IMV2APIError.invalidURL(httpURL.absoluteString)
        }
        var request = URLRequest(url: wsURL)
        request.httpMethod = "GET"
        try IMV2RequestSigner.sign(request: &request, credentials: credentials, body: nil, timestamp: timestamp)
        return request
    }

    // MARK: - Run Loop

    private func runLoop() async {
        var attempt = 0
        while !isStopped && !Task.isCancelled {
            emit(.connectionStateChanged(attempt == 0 ? .connecting : .reconnecting(attempt: attempt, nextRetrySeconds: 0)))

            let request: URLRequest
            do {
                request = try Self.makeSignedUpgradeRequest(
                    credentials: credentials,
                    afterSeq: lastSeq,
                    timestamp: now()
                )
            } catch {
                let apiErr = (error as? IMV2APIError) ?? .invalidURL(error.localizedDescription)
                emit(.connectionStateChanged(.authFailed(apiErr)))
                finishStream()
                return
            }

            let socket = factory.makeWebSocketTask(for: request)
            currentSocket = socket
            socket.resume()

            // `.connected` only once the server accepted the upgrade.
            var terminalError: Error?
            do {
                try await socket.waitUntilOpen()
            } catch {
                terminalError = error
            }

            if terminalError == nil {
                emit(.connectionStateChanged(.connected))
                attempt = 0
            }

            // Optional catch-up replay via /v2/events once the socket is open.
            if terminalError == nil, let catchUp {
                do {
                    let missed = try await catchUp(lastSeq)
                    for ev in missed {
                        recordAndEmit(ev)
                    }
                } catch let apiError as IMV2APIError where apiError.isPermanentAuthFailure {
                    socket.cancel(closeCode: .policyViolation)
                    currentSocket = nil
                    emit(.connectionStateChanged(.authFailed(apiError)))
                    finishStream()
                    return
                } catch {
                    // Non-fatal catch-up error; continue with live socket or reconnect.
                }
            }

            let pingTask = startPingLoop(socket: socket)

            while terminalError == nil && !isStopped && !Task.isCancelled {
                do {
                    let frame = try await socket.receive()
                    let payloadData: Data
                    switch frame {
                    case .text(let text): payloadData = Data(text.utf8)
                    case .data(let data): payloadData = data
                    }
                    if let event = try? IMV2EventDecoder.decodeEvent(from: payloadData) {
                        recordAndEmit(event)
                    }
                } catch {
                    terminalError = error
                    break
                }
            }

            pingTask.cancel()
            socket.cancel(closeCode: .goingAway)
            currentSocket = nil

            if isStopped || Task.isCancelled {
                break
            }

            // Inspect HTTP upgrade rejection or thrown permanent auth error (circuit-break on 401/revoked!).
            if let authError = extractPermanentAuthFailure(socket: socket, error: terminalError) {
                emit(.connectionStateChanged(.authFailed(authError)))
                finishStream()
                return
            }

            attempt += 1
            let delay = backoffDelay(forAttempt: attempt)
            emit(.connectionStateChanged(.reconnecting(attempt: attempt, nextRetrySeconds: delay)))
            do {
                try await sleep(delay)
            } catch {
                break
            }
        }
        finishStream()
    }

    private func startPingLoop(socket: any IMV2WebSocketTaskProtocol) -> Task<Void, Never> {
        let interval = config.pingIntervalSeconds
        let sleepFn = self.sleep
        return Task {
            guard interval > 0 else { return }
            while !Task.isCancelled {
                do {
                    try await sleepFn(interval)
                    guard !Task.isCancelled else { return }
                    try await socket.sendPing()
                } catch {
                    socket.cancel(closeCode: .abnormalClosure)
                    return
                }
            }
        }
    }

    private func extractPermanentAuthFailure(
        socket: any IMV2WebSocketTaskProtocol,
        error: Error?
    ) -> IMV2APIError? {
        if let apiError = error as? IMV2APIError, apiError.isPermanentAuthFailure {
            return apiError
        }
        if let http = socket.httpResponse, http.statusCode == 401 || http.statusCode == 403 {
            let parsed = IMV2APIClient.parseAPIError(statusCode: http.statusCode, headers: http.allHeaderFields, data: Data())
            if http.statusCode == 401 || parsed.isPermanentAuthFailure {
                return parsed
            }
        }
        return nil
    }

    private func backoffDelay(forAttempt attempt: Int) -> TimeInterval {
        let exponent = max(0, min(attempt - 1, 10))
        let delay = config.initialBackoffSeconds * pow(2.0, Double(exponent))
        return min(config.maxBackoffSeconds, delay)
    }

    private func recordAndEmit(_ event: IMV2RealtimeEvent) {
        if let seq = event.eventSeq, seq > lastSeq {
            lastSeq = seq
        }
        emit(event)
    }

    private func emit(_ event: IMV2RealtimeEvent) {
        continuation?.yield(event)
    }

    private func finishStream() {
        if let cont = continuation {
            cont.finish()
            continuation = nil
        }
    }
}

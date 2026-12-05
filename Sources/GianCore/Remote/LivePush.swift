import Foundation

/// Which conversation events this device wants a system notification for.
public struct PushEvents: Sendable, Equatable, Codable {
    public var completed: Bool
    public var waiting: Bool
    public var failed: Bool

    public init(completed: Bool = true, waiting: Bool = true, failed: Bool = true) {
        self.completed = completed; self.waiting = waiting; self.failed = failed
    }

    public var any: Bool { completed || waiting || failed }
}

/// This device on a Host whose connection negotiated `wire.push_v1`: what an
/// encrypted notice's associated data names.
public struct PushTarget: Sendable, Equatable {
    public let host: HostID
    public let deviceID: String
}

public enum PushTokenEnvironment: String, Sendable {
    case sandbox, production
}

public enum PushSetupResponse: Sendable, Equatable {
    case done
    /// The Host (or Server) doesn't take push settings.
    case unsupported
    case failed(String)
}

extension LiveGianClientService {
    /// Whether the open connection to this Host negotiated push notices.
    public func pushTarget(scope: ClientScope) -> PushTarget? {
        guard relayScope == scope, let relay, relay.isOpen, relay.features.contains(.pushV1),
              let vault = try? requireVault(server: scope.server, account: scope.account),
              let device = vault.hosts[scope.host.rawValue]?.deviceID else { return nil }
        return PushTarget(host: scope.host, deviceID: device)
    }

    /// `push.configure`: hands the Host this device's notice key (over the
    /// end-to-end encrypted relay only) and the events it wants; `key: nil`
    /// turns its notices off.
    public func configurePush(scope: ClientScope, key: Data?, keyID: String?, events: PushEvents) async -> PushSetupResponse {
        do {
            let remote = try requireConnection(scope)
            guard remote.features.contains(.pushV1) else { return .unsupported }
            try requireCapability(.sessionRead, scope: scope)
            var params: [String: WireValue] = ["enabled": .bool(key != nil)]
            if let key {
                guard key.count == 32, let keyID else { throw RemoteClientError.integrity }
                params["key"] = .string(RemoteWire.base64(key))
                params["key_id"] = .string(try RemoteWire.id(keyID))
                params["events"] = .object(["completed": .bool(events.completed), "waiting": .bool(events.waiting),
                                            "failed": .bool(events.failed)])
            }
            let result = try await rpc(scope: scope, method: "push.configure", params: .object(params))
            try result.closed(["enabled"])
            guard try result.boolean("enabled") == (key != nil) else { throw RemoteClientError.integrity }
            return .done
        } catch {
            // Not noted as the connection's failure: a notice setting doesn't
            // make the conversation unusable.
            let safe = error is CancellationError ? RemoteClientError.cancelled : (error as? RemoteClientError) ?? .transport
            if safe == .capabilityDenied { return .unsupported }
            return .failed(safe.safeDescription)
        }
    }

    /// `POST /api/v1/devices/push-token` (`DELETE` when `token` is nil): the
    /// Server delivers this Host's notices for this device to that APNs token.
    public func registerPushToken(scope: ClientScope, token: Data?, environment: PushTokenEnvironment,
                                  topic: String) async -> PushSetupResponse {
        do {
            _ = try requireConnection(scope)
            let captured = epoch
            let lease: RemoteDeviceLease
            if let cached = try reusableDeviceLease(scope) { lease = cached }
            else { lease = try await authenticateDevice(scope: scope, epoch: captured) }
            try checkEpoch(captured)
            var body: [String: WireValue] = ["protocol": .string(RemoteBaseline.authProtocol), "host_id": .string(scope.host.rawValue)]
            if let token {
                guard (32...100).contains(token.count), !topic.isEmpty, topic.utf8.count <= 155 else { throw RemoteClientError.integrity }
                body["token"] = .string(token.map { String(format: "%02x", $0) }.joined())
                body["environment"] = .string(environment.rawValue)
                body["topic"] = .string(topic)
            }
            let response = try await http(server: scope.server, path: "/api/v1/devices/push-token",
                                          method: token == nil ? "DELETE" : "POST", body: .object(body), bearer: lease.token)
            try validateProtocol(response)
            guard try response.boolean("ok") else { throw RemoteClientError.invalidPayload }
            return .done
        } catch {
            let safe = error is CancellationError ? RemoteClientError.cancelled : (error as? RemoteClientError) ?? .transport
            // An older Server has no such route (404 without a known code).
            if safe == .invalidPayload { return .unsupported }
            return .failed(safe.safeDescription)
        }
    }
}

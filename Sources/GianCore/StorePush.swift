import Foundation

/// System notifications: the app's notification layer asks the connected
/// Host to send encrypted notices while this device is away.
extension GianClientStore {
    /// This device on the current Host, once it is connected and its
    /// connection negotiated `wire.push_v1`; nil otherwise.
    public func pushTarget() -> PushTarget? {
        guard let scope = readyScope(), state.connection == .online, state.localConnectivity == .available else { return nil }
        return service.pushTarget(scope: scope)
    }

    public func configurePush(for target: PushTarget, key: Data?, keyID: String?, events: PushEvents) async -> PushSetupResponse {
        guard let scope = readyScope(), scope.host == target.host, service.pushTarget(scope: scope) == target else {
            return .failed("Not connected to that Host.")
        }
        return await service.configurePush(scope: scope, key: key, keyID: keyID, events: events)
    }

    public func registerPushToken(for target: PushTarget, token: Data?, environment: PushTokenEnvironment,
                                  topic: String) async -> PushSetupResponse {
        guard let scope = readyScope(), scope.host == target.host, service.pushTarget(scope: scope) == target else {
            return .failed("Not connected to that Host.")
        }
        return await service.registerPushToken(scope: scope, token: token, environment: environment, topic: topic)
    }

    /// Whether `.selectConversation` can open this conversation now (a
    /// notification can name one the directory hasn't listed yet).
    public func canOpenConversation(_ id: SessionID) -> Bool {
        guard readyScope() != nil else { return false }
        return (sessions + searchHits).contains { $0.id == id && $0.authorized && !$0.archived }
    }
}

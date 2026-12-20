import SwiftUI
import UIKit
import UserNotifications
import OSLog
import GianCore

/// System notifications while the app is away (`wire.push_v1`).
///
/// Once notifications are allowed, each time the app is connected to a Host
/// that supports them it makes sure that Host has this device's notice key
/// (one per Host, kept in the keychain the Notification Service Extension
/// shares) and the events it wants, and that the Server has this device's
/// APNs token for that Host. The Host encrypts each notice; the extension
/// decrypts it. Tapping a notification opens its conversation.
@MainActor @Observable
final class PushNotifications: NSObject {
    static let shared = PushNotifications()

    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    /// Which events notify; applies to every Host.
    var events: PushEvents {
        didSet {
            guard events != oldValue else { return }
            Self.save(events, key: Self.eventsKey)
            scheduleSync()
        }
    }

    @ObservationIgnored private weak var store: GianClientStore?
    /// Until iOS has answered, "not determined" means "not asked yet".
    @ObservationIgnored private var authorizationKnown = false
    @ObservationIgnored private var deviceToken: Data?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false
    /// What was attempted this launch, so a failing Host or Server isn't
    /// asked again on every reconnect.
    @ObservationIgnored private var attempted: Set<String> = []
    @ObservationIgnored private var pendingOpen: (host: HostID, session: SessionID)?
    @ObservationIgnored private var openTask: Task<Void, Never>?
    @ObservationIgnored private let keys = PushKeyStore()
    @ObservationIgnored private let log = Logger(subsystem: "dev.gian.ios", category: "push")

    private static let eventsKey = "push.events"
    private static let recordsKey = "push.hosts"
    private static let askedKey = "push.asked"
    /// A Host's settings are sent again after this long even if unchanged.
    private static let refreshInterval: TimeInterval = 3 * 24 * 3600

    override init() {
        events = Self.load(PushEvents.self, key: Self.eventsKey) ?? PushEvents()
        super.init()
    }

    /// Only the live app has notifications (not previews or UI tests).
    var isAttached: Bool { store != nil }

    var isAllowed: Bool {
        switch authorization {
        case .authorized, .provisional, .ephemeral: true
        default: false
        }
    }

    // MARK: Lifecycle

    /// The live store. Called once at launch; tests and previews don't attach.
    func attach(_ store: GianClientStore) {
        self.store = store
        Task { await refreshAuthorization() }
        if pendingOpen != nil { openPending() }
    }

    func refreshAuthorization() async {
        guard store != nil else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorization = settings.authorizationStatus
        authorizationKnown = true
        if isAllowed { UIApplication.shared.registerForRemoteNotifications() }
        scheduleSync()
    }

    /// Asks once, at a moment the user expects it (their first message):
    /// replies often finish after they've left the app.
    func askAfterFirstMessage() {
        guard store != nil, authorization == .notDetermined, !UserDefaults.standard.bool(forKey: Self.askedKey),
              !ProcessInfo.processInfo.arguments.contains("-skipNotificationPrompt") else { return }
        UserDefaults.standard.set(true, forKey: Self.askedKey)
        Task { await requestAuthorization() }
    }

    func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await refreshAuthorization()
    }

    func didRegister(token: Data) {
        guard token != deviceToken else { return }
        deviceToken = token
        scheduleSync()
    }

    func didFailToRegister(_ error: any Error) {
        log.error("APNs registration failed: \(error.localizedDescription, privacy: .public)")
    }

    // MARK: Host settings

    /// When the connected Host or its readiness changes.
    func connectionChanged() { scheduleSync() }

    private func scheduleSync() {
        guard syncTask == nil else { syncAgain = true; return }
        syncTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                syncAgain = false
                await sync()
            } while syncAgain
            syncTask = nil
        }
    }

    private struct Record: Codable, Equatable {
        var deviceID: String
        var keyID: String
        var token: String
        var events: PushEvents
        var enabled: Bool
        var at: Date

        func same(as other: Record) -> Bool {
            deviceID == other.deviceID && keyID == other.keyID && token == other.token && events == other.events && enabled == other.enabled
        }
        var signature: String { "\(deviceID)|\(keyID)|\(token)|\(events.completed)\(events.waiting)\(events.failed)|\(enabled)" }
    }

    private func sync() async {
        guard let store, authorizationKnown else { return }
        var records = Self.load([String: Record].self, key: Self.recordsKey) ?? [:]
        // Keys of Hosts this device no longer pairs with (all of them once
        // signed out).
        if store.state.phase == .ready || store.state.phase == .signedOut {
            let paired = store.state.phase == .ready ? Set(store.state.hosts.map(\.id.rawValue)) : []
            for host in records.keys where !paired.contains(host) {
                keys.delete(hostID: host)
                records.removeValue(forKey: host)
            }
            Self.save(records, key: Self.recordsKey)
            Self.sharedDefaults?.set(Dictionary(store.state.hosts.map { ($0.id.rawValue, $0.name) }) { first, _ in first },
                                     forKey: PushNotices.hostNamesKey)
        }
        guard let target = store.pushTarget() else { return }
        let host = target.host.rawValue
        let previous = records[host]

        guard isAllowed, events.any else {
            // Turned off (or not allowed any more): stop this Host's notices.
            guard let previous, previous.enabled else { return }
            var off = previous
            off.enabled = false; off.at = .now
            guard attempted.insert(host + "|" + off.signature).inserted else { return }
            guard await store.configurePush(for: target, key: nil, keyID: nil, events: events) == .done else { return }
            _ = await store.registerPushToken(for: target, token: nil, environment: Self.environment, topic: Self.topic)
            records[host] = off
            Self.save(records, key: Self.recordsKey)
            return
        }

        // The token arrives a moment after launch; this runs again then.
        guard let token = deviceToken else { return }
        var key = keys.load(hostID: host)
        if key == nil || key?.deviceID != target.deviceID {
            // First time, or paired again (a new device ID): a new key.
            let fresh = PushKey.make(hostID: host, deviceID: target.deviceID, keyID: UUID().uuidString.lowercased())
            guard keys.save(fresh) else { log.error("Couldn't save the notice key"); return }
            key = fresh
        }
        guard let key else { return }
        let record = Record(deviceID: target.deviceID, keyID: key.keyID, token: token.map { String(format: "%02x", $0) }.joined(),
                            events: events, enabled: true, at: .now)
        if let previous, previous.same(as: record), Date.now.timeIntervalSince(previous.at) < Self.refreshInterval { return }
        guard attempted.insert(host + "|" + record.signature).inserted else { return }
        let configured = await store.configurePush(for: target, key: key.key, keyID: key.keyID, events: events)
        guard configured == .done else {
            log.notice("Host push settings not applied: \(String(describing: configured), privacy: .public)")
            return
        }
        let registered = await store.registerPushToken(for: target, token: token, environment: Self.environment, topic: Self.topic)
        guard registered == .done else {
            log.notice("Push token not registered: \(String(describing: registered), privacy: .public)")
            return
        }
        records[host] = record
        Self.save(records, key: Self.recordsKey)
    }

    // MARK: Opening

    /// A tapped notification: its Host, then its conversation once that
    /// Host's list has it (a conversation started while away may take a
    /// moment to arrive).
    func open(host: HostID, session: SessionID?) {
        guard let session else { return }
        pendingOpen = (host, session)
        openPending()
    }

    private func openPending() {
        guard let store, let pending = pendingOpen else { return }
        openTask?.cancel()
        openTask = Task { [weak self] in
            if store.state.currentHostID != pending.host, store.state.hosts.contains(where: { $0.id == pending.host }) {
                _ = await store.dispatch(.selectHost(pending.host))
            }
            for _ in 0..<60 {
                guard !Task.isCancelled, store.state.currentHostID == pending.host else { break }
                if store.canOpenConversation(pending.session) {
                    _ = await store.dispatch(.selectConversation(pending.session))
                    break
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            self?.pendingOpen = nil
        }
    }

    /// Delivered notifications about a conversation that is now on screen.
    func conversationOpened(_ session: SessionID?) {
        guard let session else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            let delivered = await center.deliveredNotifications()
            let ids = delivered.filter { $0.request.content.userInfo["session_id"] as? String == session.rawValue }
                .map(\.request.identifier)
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    // MARK: Helpers


    static var topic: String { Bundle.main.bundleIdentifier ?? "dev.gian.ios" }

    /// The APNs environment this build's signing chose (development builds,
    /// including Release ones run from Xcode, use the sandbox).
    static let environment: PushTokenEnvironment = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else {
            // App Store and TestFlight builds carry no profile; the simulator neither.
            #if targetEnvironment(simulator)
            return .sandbox
            #else
            return .production
            #endif
        }
        return entitlements["aps-environment"] as? String == "production" ? .production : .sandbox
    }()

    static let sharedDefaults = UserDefaults(suiteName: PushNotices.appGroup)

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private static func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }
}

extension PushNotifications: UNUserNotificationCenterDelegate {
    /// In front: the in-app banner covers the current Host; another Host's
    /// notice still shows.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let host = Self.hostID(notification.request.content.userInfo)
        return await MainActor.run {
            host != nil && host == store?.state.currentHostID?.rawValue ? [] : [.banner, .list, .sound]
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let userInfo = response.notification.request.content.userInfo
        let host = Self.hostID(userInfo)
        let session = userInfo["session_id"] as? String
        await MainActor.run {
            guard let host = host.flatMap(HostID.init(rawValue:)) else { return }
            open(host: host, session: session.flatMap(SessionID.init(rawValue:)))
        }
    }

    nonisolated private static func hostID(_ userInfo: [AnyHashable: Any]) -> String? {
        if let host = userInfo["host_id"] as? String { return host }
        return (userInfo["gian"] as? [String: Any])?["host_id"] as? String
    }
}

/// Registers for APNs and routes notification taps (UIKit callbacks).
final class GianAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Before launch finishes, so a tap that launched the app is delivered.
        // IM v2 pushes are handled by the bridge; Host notices are passed on
        // to `PushNotifications`.
        UNUserNotificationCenter.current().delegate = IMV2PushBridge.shared
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        IMV2PushBridge.shared.didRegister(token: deviceToken)
        PushNotifications.shared.didRegister(token: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        PushNotifications.shared.didFailToRegister(error)
    }
}

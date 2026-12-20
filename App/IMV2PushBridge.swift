import Foundation
import OSLog
import UIKit
import UserNotifications
import GianCore

/// APNs for IM v2 (M3).
///
/// - Forwards the APNs device token to `IMV2Store.registerDevicePushToken`
///   (the store keeps it and registers again after enrollment).
/// - Routes a notification tap to `IMV2Store.handlePushNotification`; the
///   shell consumes the pending route and opens the conversation or thread.
///   A tap that arrives before the store exists is kept until `attach`.
/// - Hides the banner for the conversation (or thread) already on screen.
/// - Publishes conversation and member names to the app group so the
///   Notification Service extension can show a rich preview.
///
/// Host (`wire.push_v1`) notices still go to `PushNotifications`.
@MainActor
final class IMV2PushBridge: NSObject {
    static let shared = IMV2PushBridge()

    private weak var store: IMV2Store?
    private var deviceToken: Data?
    private var pendingTaps: [[AnyHashable: Any]] = []
    private var requestedAuthorization = false
    private let log = Logger(subsystem: "dev.gian.ios", category: "imv2-push")

    /// The live store, or the preview store for injected test payloads.
    /// APNs registration starts separately, once signed in (`registerIfAllowed`).
    func attach(_ store: IMV2Store) {
        self.store = store
        if let deviceToken { forward(token: deviceToken) }
        let taps = pendingTaps
        pendingTaps.removeAll()
        taps.forEach { handleTap(userInfo: $0) }
    }

    var isAttached: Bool { store != nil }

    /// Asks for permission once the member is signed in, then registers with APNs.
    func registerIfAllowed() async {
        guard let store, store.authState.isAuthenticated else { return }
        let center = UNUserNotificationCenter.current()
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined, !requestedAuthorization,
           !ProcessInfo.processInfo.arguments.contains("-skipNotificationPrompt") {
            requestedAuthorization = true
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            status = await center.notificationSettings().authorizationStatus
        }
        switch status {
        case .authorized, .provisional, .ephemeral:
            UIApplication.shared.registerForRemoteNotifications()
        default:
            break
        }
    }

    func didRegister(token: Data) {
        deviceToken = token
        forward(token: token)
    }

    private func forward(token: Data) {
        guard let store else { return }
        let hex = Self.hex(token)
        let environment = Self.environment
        let bundleID = PushNotifications.topic
        Task {
            do {
                try await store.registerDevicePushToken(hex, environment: environment, bundleID: bundleID)
            } catch {
                log.notice("IM push token not registered: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// A tapped IM notification (or an injected payload in previews).
    @discardableResult
    func handleTap(userInfo: [AnyHashable: Any]) -> Bool {
        guard IMV2PushRoute(userInfo: userInfo) != nil else { return false }
        guard let store else {
            pendingTaps.append(userInfo)
            return true
        }
        store.handlePushNotification(userInfo: userInfo)
        return true
    }

    /// Whether a push for this route is about what is already on screen.
    func isOnScreen(_ route: IMV2PushRoute) -> Bool {
        guard let store, UIApplication.shared.applicationState == .active else { return false }
        return Self.isOnScreen(route, selectedConversationID: store.selectedConversationID, activeThreadRootID: store.activeThreadRootID)
    }

    nonisolated static func isOnScreen(_ route: IMV2PushRoute, selectedConversationID: String?, activeThreadRootID: String?) -> Bool {
        guard route.conversationID == selectedConversationID else { return false }
        if let root = route.rootID { return root == activeThreadRootID }
        return activeThreadRootID == nil
    }

    /// Conversation and member names for the Notification Service extension.
    func publishDirectory() {
        guard let store else { return }
        IMV2PushPreview.saveDirectory(Self.directory(for: store))
    }

    static func directory(for store: IMV2Store) -> IMV2PushPreview.Directory {
        var directory = IMV2PushPreview.Directory()
        for conversation in store.conversationsByID.values {
            directory.conversations[conversation.id] = store.placeName(for: conversation.id)
        }
        for member in store.membersByID.values {
            directory.members[member.id] = member.displayName
        }
        return directory
    }

    nonisolated static func hex(_ token: Data) -> String {
        token.map { String(format: "%02x", $0) }.joined()
    }

    static var environment: IMV2PushEnvironment {
        PushNotifications.environment == .production ? .production : .sandbox
    }
}

extension IMV2PushBridge: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let userInfo = notification.request.content.userInfo
        if let route = IMV2PushRoute(userInfo: userInfo) {
            let onScreen = await MainActor.run { isOnScreen(route) }
            return onScreen ? [] : [.banner, .list, .sound]
        }
        return await PushNotifications.shared.userNotificationCenter(center, willPresent: notification)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        nonisolated(unsafe) let userInfo = response.notification.request.content.userInfo
        if IMV2PushRoute(userInfo: userInfo) != nil {
            await MainActor.run { _ = handleTap(userInfo: userInfo) }
            return
        }
        await PushNotifications.shared.userNotificationCenter(center, didReceive: response)
    }
}

import Foundation
import OSLog
import UserNotifications

/// Decrypts a Gian notice (wire.push_v1) and shows the conversation's title
/// and what happened. Anything it can't read is shown as delivered: the
/// Server's generic "New activity in a conversation", never content.
final class NotificationService: UNNotificationServiceExtension {
    private static let log = Logger(subsystem: "dev.gian.ios", category: "push-extension")
    private var handler: ((UNNotificationContent) -> Void)?
    private var best: UNMutableNotificationContent?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        handler = contentHandler
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        best = content
        // IM v2 messages: plain APNs alerts, improved with local names.
        if IMV2PushPreview.apply(to: content, directory: IMV2PushPreview.loadDirectory()) {
            contentHandler(content)
            return
        }
        let keys = PushKeyStore()
        let names = UserDefaults(suiteName: PushNotices.appGroup)?.dictionary(forKey: PushNotices.hostNamesKey) as? [String: String]
        let outcome = PushNoticeDelivery.apply(to: content, key: { keys.load(hostID: $0) }, hostNames: names)
        // Why a notice stayed generic; never its content.
        if outcome != .shown { Self.log.notice("Notice not decrypted: \(String(describing: outcome), privacy: .public)") }
        contentHandler(content)
    }

    override func serviceExtensionTimeWillExpire() {
        if let handler, let best { handler(best) }
    }
}

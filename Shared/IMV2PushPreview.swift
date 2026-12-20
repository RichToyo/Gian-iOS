import Foundation
import UserNotifications

/// Rich previews for IM v2 pushes (`{"aps": …, "gian": {"conversation_id", "root_id",
/// "message_id", "sender_id"}}`), shared by the app and the Notification Service
/// extension. The extension does not link GianCore and never talks to the
/// server: it only improves what APNs delivered, using a small directory of
/// conversation and member names the app writes to the shared app group.
enum IMV2PushPreview {
    static let directoryKey = "imv2.push.directory"
    static let categoryIdentifier = "imv2.message"
    static let maxBodyLength = 180

    /// Names the extension may show: conversation titles ("#release", "Dev Bot")
    /// and member display names. Never message content.
    struct Directory: Codable, Equatable, Sendable {
        var conversations: [String: String] = [:]
        var members: [String: String] = [:]
    }

    /// The `gian` part of an IM push.
    struct Route: Equatable, Sendable {
        var conversationID: String
        var rootID: String?
        var messageID: String?
        var senderID: String?
    }

    /// An IM push carries `gian.conversation_id`; Host notices carry `host_id`
    /// and an encrypted `c` instead.
    static func route(from userInfo: [AnyHashable: Any]) -> Route? {
        guard let gian = userInfo["gian"] as? [AnyHashable: Any],
              gian["host_id"] == nil, gian["c"] == nil,
              let conversationID = clean(gian["conversation_id"]) else { return nil }
        return Route(
            conversationID: conversationID,
            rootID: clean(gian["root_id"]),
            messageID: clean(gian["message_id"]),
            senderID: clean(gian["sender_id"])
        )
    }

    struct Preview: Equatable, Sendable {
        var title: String
        var subtitle: String
        var body: String
        var threadIdentifier: String
        var targetContentIdentifier: String
    }

    /// What to show for an IM push, from the APNs alert plus local names.
    static func preview(route: Route, title: String, subtitle: String, body: String, directory: Directory?) -> Preview {
        let place = directory?.conversations[route.conversationID]
        let sender = route.senderID.flatMap { directory?.members[$0] }
        let isChannel = place?.hasPrefix("#") == true

        var resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedTitle.isEmpty {
            resolvedTitle = isChannel ? (sender ?? place ?? "New message") : (place ?? sender ?? "New message")
        }

        var resolvedSubtitle = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedSubtitle.isEmpty {
            if route.rootID != nil {
                resolvedSubtitle = place.map { "Thread in \($0)" } ?? "Thread reply"
            } else if isChannel, let place, place != resolvedTitle {
                resolvedSubtitle = place
            }
        }

        let thread = route.rootID.map { "imv2:\(route.conversationID):\($0)" } ?? "imv2:\(route.conversationID)"
        return Preview(
            title: resolvedTitle,
            subtitle: resolvedSubtitle,
            body: bodyPreview(body),
            threadIdentifier: thread,
            targetContentIdentifier: thread
        )
    }

    /// Plain, single-paragraph text: Markdown markers dropped, whitespace
    /// collapsed, cut at `maxBodyLength`.
    static func bodyPreview(_ raw: String) -> String {
        var text = raw
        for marker in ["```", "**", "__", "~~", "`"] {
            text = text.replacingOccurrences(of: marker, with: "")
        }
        // [label](url) → label
        text = text.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if text.isEmpty { return "Sent an attachment" }
        guard text.count > maxBodyLength else { return text }
        return String(text.prefix(maxBodyLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Rewrites an IM push in place. Returns false when it isn't one.
    @discardableResult
    static func apply(to content: UNMutableNotificationContent, directory: Directory?) -> Bool {
        guard let route = route(from: content.userInfo) else { return false }
        let preview = preview(route: route, title: content.title, subtitle: content.subtitle, body: content.body, directory: directory)
        content.title = preview.title
        content.subtitle = preview.subtitle
        content.body = preview.body
        content.threadIdentifier = preview.threadIdentifier
        content.targetContentIdentifier = preview.targetContentIdentifier
        content.categoryIdentifier = categoryIdentifier
        return true
    }

    static func loadDirectory(from defaults: UserDefaults? = UserDefaults(suiteName: PushNotices.appGroup)) -> Directory? {
        defaults?.data(forKey: directoryKey).flatMap { try? JSONDecoder().decode(Directory.self, from: $0) }
    }

    static func saveDirectory(_ directory: Directory, to defaults: UserDefaults? = UserDefaults(suiteName: PushNotices.appGroup)) {
        guard let defaults, let data = try? JSONEncoder().encode(directory) else { return }
        if defaults.data(forKey: directoryKey) != data { defaults.set(data, forKey: directoryKey) }
    }

    private static func clean(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

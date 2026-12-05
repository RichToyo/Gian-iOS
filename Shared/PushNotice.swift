import CryptoKit
import Foundation
import Security
import UserNotifications

/// Push notifications (wire.push_v1), shared by the app and its Notification
/// Service Extension. The Host encrypts each notice with a key only this
/// device and that Host know (sent over the end-to-end encrypted relay); the
/// Remote Server relays ciphertext and never reads it.
enum PushNotices {
    /// The App Group the app and the extension share (keychain and files).
    static let appGroup = "group.dev.gian.ios"
    static let keychainService = "dev.gian.push"
    /// Paired Hosts' names (App Group defaults), for the subtitle when more
    /// than one is paired.
    static let hostNamesKey = "push.hostNames"
}

/// The decrypted notice (protocol `pushNoticeSchema`).
struct PushNotice: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case completed, waiting, failed }

    var v: Int
    var kind: Kind
    var hostID: String
    var sessionID: String
    var title: String
    var body: String
    var at: Int

    enum CodingKeys: String, CodingKey {
        case v, kind, title, body, at
        case hostID = "host_id"
        case sessionID = "session_id"
    }
}

/// One Host's notice key on this device.
struct PushKey: Codable, Equatable, Sendable {
    var hostID: String
    var deviceID: String
    var keyID: String
    /// 32 random bytes (AES-256-GCM).
    var key: Data

    static func make(hostID: String, deviceID: String, keyID: String) -> PushKey {
        PushKey(hostID: hostID, deviceID: deviceID, keyID: keyID, key: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    /// AAD binding a notice to its Host, device and key.
    var associatedData: Data { Data("gian.push/1:\(hostID):\(deviceID):\(keyID)".utf8) }
}

enum PushNoticeCrypto {
    /// base64url(nonce ‖ ciphertext ‖ tag) → the notice, or nil when it isn't
    /// for this key or doesn't verify.
    static func open(_ ciphertext: String, key: PushKey) -> PushNotice? {
        guard let combined = Data(base64URL: ciphertext), combined.count > 12 + 16,
              let box = try? AES.GCM.SealedBox(combined: combined),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key.key), authenticating: key.associatedData),
              let notice = try? JSONDecoder().decode(PushNotice.self, from: plain),
              notice.v == 1, notice.hostID == key.hostID else { return nil }
        return notice
    }

    /// The Host's side, for tests: seal a notice the way the Host does.
    static func seal(_ notice: PushNotice, key: PushKey) throws -> String {
        let plain = try JSONEncoder().encode(notice)
        let box = try AES.GCM.seal(plain, using: SymmetricKey(data: key.key), authenticating: key.associatedData)
        guard let combined = box.combined else { throw CryptoKitError.incorrectParameterSize }
        return combined.base64URLEncodedString()
    }

    /// What the extension shows for a notice: the conversation's title, and
    /// what happened.
    static func content(for notice: PushNotice) -> (title: String, body: String) {
        let title = notice.title.isEmpty ? "Conversation" : notice.title
        if !notice.body.isEmpty { return (title, notice.body) }
        switch notice.kind {
        case .completed: return (title, "Finished.")
        case .waiting: return (title, "Waiting for you.")
        case .failed: return (title, "Failed.")
        }
    }
}

/// What the Notification Service Extension does with a delivered push.
enum PushNoticeDelivery {
    enum Outcome: Equatable { case shown, notGian, noKey, staleKey, unreadable }

    /// Replaces the Server's generic text with the decrypted notice; when it
    /// can't (another key, tampered, not a Gian notice) the content stays as
    /// delivered, which never holds conversation content.
    static func apply(to content: UNMutableNotificationContent, key: (String) -> PushKey?,
                      hostNames: [String: String]?) -> Outcome {
        guard let gian = content.userInfo["gian"] as? [String: Any], let hostID = gian["host_id"] as? String,
              let keyID = gian["key_id"] as? String, let ciphertext = gian["c"] as? String else { return .notGian }
        guard let stored = key(hostID) else { return .noKey }
        guard stored.keyID == keyID else { return .staleKey }
        guard let notice = PushNoticeCrypto.open(ciphertext, key: stored) else { return .unreadable }
        let shown = PushNoticeCrypto.content(for: notice)
        content.title = shown.title
        content.body = shown.body
        content.threadIdentifier = notice.sessionID
        if let hostNames, hostNames.count > 1, let name = hostNames[notice.hostID] { content.subtitle = name }
        content.userInfo["host_id"] = notice.hostID
        content.userInfo["session_id"] = notice.sessionID
        content.userInfo["kind"] = notice.kind.rawValue
        content.userInfo.removeValue(forKey: "gian")
        return .shown
    }
}

/// Notice keys in the keychain, shared with the extension through the App
/// Group. One key per Host.
struct PushKeyStore: Sendable {
    var accessGroup: String? = PushNotices.appGroup

    func load(hostID: String) -> PushKey? {
        var query = base(hostID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(PushKey.self, from: data)
    }

    @discardableResult
    func save(_ key: PushKey) -> Bool {
        guard let data = try? JSONEncoder().encode(key) else { return false }
        let query = base(key.hostID)
        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecSuccess { return true }
        var add = query
        add.merge(attributes) { $1 }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    func delete(hostID: String) {
        SecItemDelete(base(hostID) as CFDictionary)
    }

    private func base(_ hostID: String) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: PushNotices.keychainService,
                                    kSecAttrAccount as String: hostID]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }
}

extension Data {
    init?(base64URL: String) {
        var standard = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        standard += String(repeating: "=", count: (4 - standard.count % 4) % 4)
        self.init(base64Encoded: standard)
    }

    func base64URLEncodedString() -> String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

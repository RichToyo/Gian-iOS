import XCTest
import UserNotifications
@testable import Gian

/// The extension's side of wire.push_v1 notices: AES-256-GCM with the
/// device's key and AAD `gian.push/1:<host>:<device>:<key id>`.
final class PushNoticeTests: XCTestCase {
    private let key = PushKey(hostID: "00000000-0000-7000-8000-000000000011", deviceID: "00000000-0000-7000-8000-000000000012",
                              keyID: "00000000-0000-4000-8000-000000000099", key: Data((0..<32).map { UInt8($0) }))

    /// Sealed by CryptoKit with nonce a0…ab and checked with node:crypto
    /// (what the Host uses); the Host's tests carry the same vector.
    private let vector = "oKGio6SlpqeoqaqrnToKD3_6Lp0JDOm3JUDivR_BKXz3wycIviIE7hDYAV67EmXFjRJjDW-sNPg5V7PJdytrf1LgKlN5bjtuiUC1gISMtV8AldTRxcDTOvyrv8mkZMX7rKW7QMxFDqqBqn2kv6kbmzOeoqyu6zZ9vbjdGAlgUZ7uBasMH__ulYN33m-xeMQTtmC6NXEwhqtmIvT25LbKAtDwmPma75HXzahQUuQiPfXZBCUson5DR0-h05IET5L2IgXBUenrExk18T8lUVA-rBO53ondf2ztKFAQj2Pe0twLVeiA3fFo1W27qcP77_AETOlg1O05cbnqbg"

    func testOpensTheSharedVector() throws {
        let notice = try XCTUnwrap(PushNoticeCrypto.open(vector, key: key))
        XCTAssertEqual(notice.kind, .completed)
        XCTAssertEqual(notice.sessionID, "00000000-0000-7000-8000-000000000017")
        XCTAssertEqual(notice.title, "Fix the login bug")
        XCTAssertEqual(notice.body, "Done: the session cookie is refreshed.")
        XCTAssertEqual(notice.at, 1_764_460_800_000)
    }

    func testANoticeForAnotherDeviceOrKeyDoesNotOpen() {
        var otherDevice = key
        otherDevice.deviceID = "00000000-0000-7000-8000-000000000013"
        XCTAssertNil(PushNoticeCrypto.open(vector, key: otherDevice))
        var otherKeyID = key
        otherKeyID.keyID = "00000000-0000-4000-8000-000000000098"
        XCTAssertNil(PushNoticeCrypto.open(vector, key: otherKeyID))
        var otherBytes = key
        otherBytes.key = Data(repeating: 1, count: 32)
        XCTAssertNil(PushNoticeCrypto.open(vector, key: otherBytes))
        XCTAssertNil(PushNoticeCrypto.open(String(vector.dropLast(2)), key: key))
        XCTAssertNil(PushNoticeCrypto.open("", key: key))
    }

    func testRoundTripAndHostBinding() throws {
        let fresh = PushKey.make(hostID: key.hostID, deviceID: key.deviceID, keyID: key.keyID)
        XCTAssertEqual(fresh.key.count, 32)
        let notice = PushNotice(v: 1, kind: .waiting, hostID: key.hostID, sessionID: "00000000-0000-7000-8000-000000000017",
                                title: "Deploy", body: "", at: 1)
        XCTAssertEqual(PushNoticeCrypto.open(try PushNoticeCrypto.seal(notice, key: fresh), key: fresh), notice)
        // A notice naming another Host than the key's is refused even if it verifies.
        var foreign = notice
        foreign.hostID = "00000000-0000-7000-8000-000000000099"
        XCTAssertNil(PushNoticeCrypto.open(try PushNoticeCrypto.seal(foreign, key: fresh), key: fresh))
        var future = notice
        future.v = 2
        XCTAssertNil(PushNoticeCrypto.open(try PushNoticeCrypto.seal(future, key: fresh), key: fresh))
    }

    func testShownTextFallsBackPerKind() {
        let base = PushNotice(v: 1, kind: .waiting, hostID: key.hostID, sessionID: "s", title: "", body: "", at: 0)
        XCTAssertEqual(PushNoticeCrypto.content(for: base).title, "Conversation")
        XCTAssertEqual(PushNoticeCrypto.content(for: base).body, "Waiting for you.")
        var failed = base
        failed.kind = .failed; failed.title = "Build"; failed.body = "The Agent stopped: out of credits."
        XCTAssertEqual(PushNoticeCrypto.content(for: failed).title, "Build")
        XCTAssertEqual(PushNoticeCrypto.content(for: failed).body, "The Agent stopped: out of credits.")
    }

    // MARK: The extension's handling (PushNoticeDelivery)

    private func delivered(_ gian: [String: Any]?) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Gian"
        content.body = "New activity in a conversation"
        content.threadIdentifier = "completed-00000000-0000-7000-8000-000000000017"
        if let gian { content.userInfo = ["gian": gian] }
        return content
    }

    private var gian: [String: Any] {
        ["v": 1, "host_id": key.hostID, "device_id": key.deviceID, "key_id": key.keyID, "c": vector]
    }

    func testTheExtensionShowsTheDecryptedNotice() {
        let content = delivered(gian)
        XCTAssertEqual(PushNoticeDelivery.apply(to: content, key: { $0 == self.key.hostID ? self.key : nil }, hostNames: nil), .shown)
        XCTAssertEqual(content.title, "Fix the login bug")
        XCTAssertEqual(content.body, "Done: the session cookie is refreshed.")
        XCTAssertEqual(content.subtitle, "")
        XCTAssertEqual(content.threadIdentifier, "00000000-0000-7000-8000-000000000017")
        XCTAssertEqual(content.userInfo["host_id"] as? String, key.hostID)
        XCTAssertEqual(content.userInfo["session_id"] as? String, "00000000-0000-7000-8000-000000000017")
        XCTAssertNil(content.userInfo["gian"], "The ciphertext isn't kept")
    }

    func testTheHostNameIsTheSubtitleOnlyWithMoreThanOneHost() {
        let one = delivered(gian)
        _ = PushNoticeDelivery.apply(to: one, key: { _ in self.key }, hostNames: [key.hostID: "Studio"])
        XCTAssertEqual(one.subtitle, "")
        let two = delivered(gian)
        _ = PushNoticeDelivery.apply(to: two, key: { _ in self.key }, hostNames: [key.hostID: "Studio", "other": "Laptop"])
        XCTAssertEqual(two.subtitle, "Studio")
    }

    func testWhatCantBeReadStaysGeneric() {
        let noKey = delivered(gian)
        XCTAssertEqual(PushNoticeDelivery.apply(to: noKey, key: { _ in nil }, hostNames: nil), .noKey)
        XCTAssertEqual(noKey.title, "Gian")
        XCTAssertEqual(noKey.body, "New activity in a conversation")

        var rotated = key
        rotated.keyID = "00000000-0000-4000-8000-000000000098"
        XCTAssertEqual(PushNoticeDelivery.apply(to: delivered(gian), key: { _ in rotated }, hostNames: nil), .staleKey)

        var tampered = gian
        tampered["c"] = String(vector.dropLast(4)) + "AAAA"
        let bad = delivered(tampered)
        XCTAssertEqual(PushNoticeDelivery.apply(to: bad, key: { _ in self.key }, hostNames: nil), .unreadable)
        XCTAssertEqual(bad.body, "New activity in a conversation")

        XCTAssertEqual(PushNoticeDelivery.apply(to: delivered(nil), key: { _ in self.key }, hostNames: nil), .notGian)
    }

    /// The app's keychain group is the App Group the extension also has.
    func testKeysRoundTripThroughTheSharedKeychain() {
        let store = PushKeyStore()
        let hostID = "00000000-0000-7000-8000-0000000000aa"
        store.delete(hostID: hostID)
        defer { store.delete(hostID: hostID) }
        let made = PushKey.make(hostID: hostID, deviceID: key.deviceID, keyID: key.keyID)
        XCTAssertTrue(store.save(made))
        XCTAssertEqual(store.load(hostID: hostID), made)
        var replaced = made
        replaced.keyID = "00000000-0000-4000-8000-000000000097"
        XCTAssertTrue(store.save(replaced), "Saving again replaces the key")
        XCTAssertEqual(store.load(hostID: hostID), replaced)
        store.delete(hostID: hostID)
        XCTAssertNil(store.load(hostID: hostID))
    }
}

import XCTest
@testable import GianCore
@testable import Gian

@MainActor
final class SharedInboxTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testItemsComeBackOldestFirstAndAreRemoved() throws {
        let inbox = SharedInbox(root: root)
        try inbox.add(text: "second", files: [], now: Date(timeIntervalSince1970: 200))
        try inbox.add(text: "first", files: [SharedFile(name: "a.png", mime: "image/png", data: Data([1, 2, 3]))],
                      now: Date(timeIntervalSince1970: 100))
        let taken = inbox.take()
        XCTAssertEqual(taken.map(\.text), ["first", "second"])
        XCTAssertEqual(taken[0].files, [SharedFile(name: "a.png", mime: "image/png", data: Data([1, 2, 3]))])
        XCTAssertTrue(inbox.take().isEmpty, "Taking removes them")
    }

    func testLimitsAndEmptyShares() throws {
        let inbox = SharedInbox(root: root)
        XCTAssertThrowsError(try inbox.add(text: "  \n", files: []))
        let files = (0..<6).map { SharedFile(name: "f\($0).jpg", mime: "image/jpeg", data: Data([UInt8($0)])) }
            + [SharedFile(name: "empty.jpg", mime: "image/jpeg", data: Data())]
        try inbox.add(text: "", files: files)
        XCTAssertEqual(inbox.take().first?.files.count, SharedInbox.maxFiles)
        XCTAssertEqual(SharedInbox.safeName("../etc/passwd", index: 0), "Shared 1")
        XCTAssertEqual(SharedInbox.safeName("notes/today.txt", index: 0), "notes-today.txt")
        XCTAssertEqual(SharedInbox.safeName(".hidden", index: 1), "Shared 2")
        XCTAssertEqual(SharedInbox.safeName("  ", index: 0), "Shared 1")
    }

    func testAnUnfinishedItemIsSkipped() throws {
        let inbox = SharedInbox(root: root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("partial"), withIntermediateDirectories: true)
        try inbox.add(text: "done", files: [])
        XCTAssertEqual(inbox.take().map(\.text), ["done"])
    }

    func testSharedTextAndImagesOpenANewChatDraft() async throws {
        let store = GianAppComposition.makePreviewStore(script: .fullDirectory)
        _ = await store.dispatch(.setServerAddress(PreviewFixtures.server, enrollmentToken: PreviewFixtures.enrollmentToken))
        _ = await store.dispatch(.beginHostPairingFromQR(PreviewFixtures.qr))
        XCTAssertEqual(store.state.phase, .ready)
        let inbox = SharedInbox(root: root)
        try inbox.add(text: "https://example.com/mooring", files: [], now: Date(timeIntervalSince1970: 1))
        try inbox.add(text: "Look at this", files: [SharedFile(name: "line.png", mime: "image/png", data: Data(repeating: 7, count: 64))],
                      now: Date(timeIntervalSince1970: 2))

        await SharedInboxIntake.deliver(to: store, inbox: inbox)
        XCTAssertEqual(store.state.navigation.destination, .newChat)
        XCTAssertEqual(store.state.composer.draft.text, "https://example.com/mooring\n\nLook at this")
        XCTAssertEqual(store.state.composer.draft.attachments.count, 1)
        XCTAssertTrue(inbox.take().isEmpty)
    }

    func testNothingIsTakenBeforeAHostIsPaired() async throws {
        let store = GianAppComposition.makePreviewStore(script: .fullDirectory)
        let inbox = SharedInbox(root: root)
        try inbox.add(text: "later", files: [])
        await SharedInboxIntake.deliver(to: store, inbox: inbox)
        XCTAssertEqual(inbox.take().map(\.text), ["later"], "Kept until Gian is ready")
    }
}

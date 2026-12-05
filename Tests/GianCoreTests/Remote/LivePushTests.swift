import Foundation
import Testing
@testable import GianCore

/// `wire.push_v1`: the notice key goes to the Host over the encrypted relay
/// (`push.configure`), the APNs token to the Server (`/api/v1/devices/push-token`).
@MainActor
struct LivePushTests {
    func connected(push: Bool = true) async throws -> (RemoteFixture, FixtureRelaySocket) {
        let fixture = RemoteFixture()
        try await fixture.connectAndClaim()
        let socket = FixtureRelaySocket(fixture)
        socket.pushEnabled = push
        fixture.transport.socket = socket
        guard case .snapshot = await fixture.service.refreshDirectory(scope: fixture.scope) else { throw RemoteClientError.invalidPayload }
        return (fixture, socket)
    }

    @Test func settingsGoToTheHostAndTheTokenToTheServer() async throws {
        let (fixture, socket) = try await connected()
        #expect(socket.advertisedFeatures.contains(.string("wire.push_v1")))
        let target = try #require(fixture.service.pushTarget(scope: fixture.scope))
        #expect(target.deviceID == fixture.pairingID)
        #expect(target.host.rawValue == fixture.hostID)

        let key = Data((0..<32).map { UInt8($0) })
        let keyID = "00000000-0000-4000-8000-000000000099"
        let configured = await fixture.service.configurePush(scope: fixture.scope, key: key, keyID: keyID,
                                                             events: PushEvents(completed: true, waiting: true, failed: false))
        #expect(configured == .done)
        let wire = try #require(socket.commandRequests.last { (try? $0.string("method")) == "push.configure" })
        #expect(try wire["params"].boolean("enabled"))
        #expect(try wire["params"].string("key") == RemoteWire.base64(key))
        #expect(try wire["params"].string("key_id") == keyID)
        #expect(try wire["params"]["events"].boolean("completed"))
        #expect(try !wire["params"]["events"].boolean("failed"))

        let token = Data(repeating: 0xab, count: 32)
        #expect(await fixture.service.registerPushToken(scope: fixture.scope, token: token, environment: .sandbox, topic: "dev.gian.ios") == .done)
        let request = try #require(fixture.transport.requests.last { $0.url?.path == "/api/v1/devices/push-token" })
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Origin") == "https://remote.fixture.test")
        let body = try WireValue.decode(try #require(request.httpBody))
        #expect(try body.string("host_id") == fixture.hostID)
        #expect(try body.string("token") == String(repeating: "ab", count: 32))
        #expect(try body.string("environment") == "sandbox")
        #expect(try body.string("topic") == "dev.gian.ios")
        await fixture.service.disconnect()
    }

    @Test func turningOffSendsNoKeyAndDeletesTheToken() async throws {
        let (fixture, socket) = try await connected()
        #expect(await fixture.service.configurePush(scope: fixture.scope, key: nil, keyID: nil, events: PushEvents()) == .done)
        let wire = try #require(socket.commandRequests.last { (try? $0.string("method")) == "push.configure" })
        try wire["params"].closed(["enabled"])
        #expect(try !wire["params"].boolean("enabled"))
        #expect(await fixture.service.registerPushToken(scope: fixture.scope, token: nil, environment: .production, topic: "dev.gian.ios") == .done)
        let request = try #require(fixture.transport.requests.last { $0.url?.path == "/api/v1/devices/push-token" })
        #expect(request.httpMethod == "DELETE")
        let body = try WireValue.decode(try #require(request.httpBody))
        try body.closed(["protocol", "host_id"])
        await fixture.service.disconnect()
    }

    @Test func aHostWithoutPushIsNeverAsked() async throws {
        let (fixture, socket) = try await connected(push: false)
        #expect(fixture.service.pushTarget(scope: fixture.scope) == nil)
        let result = await fixture.service.configurePush(scope: fixture.scope, key: Data(count: 32),
                                                         keyID: "00000000-0000-4000-8000-000000000099", events: PushEvents())
        #expect(result == .unsupported)
        #expect(!socket.commands.contains("push.configure"))
        await fixture.service.disconnect()
    }

    @Test func aMalformedKeyIsNotSent() async throws {
        let (fixture, socket) = try await connected()
        let short = await fixture.service.configurePush(scope: fixture.scope, key: Data(count: 16),
                                                        keyID: "00000000-0000-4000-8000-000000000099", events: PushEvents())
        #expect(short != .done)
        let badID = await fixture.service.configurePush(scope: fixture.scope, key: Data(count: 32), keyID: "not-an-id", events: PushEvents())
        #expect(badID != .done)
        #expect(!socket.commands.contains("push.configure"))
        await fixture.service.disconnect()
    }
}

/// Changes: `git.read` `changed` and `diff` for the open conversation.
@MainActor
struct RemoteChangesTests {
    @Test func changedFilesAndADiffAreReadThroughGitRead() async throws {
        let (fixture, socket) = try await LivePushTests().connected()
        let session = SessionID(rawValue: fixture.sessionID)!
        guard case .files(let files) = await fixture.service.readChanges(scope: fixture.scope, sessionID: session, changeScope: .lastTurn) else {
            Issue.record("Expected changed files"); await fixture.service.disconnect(); return
        }
        #expect(files == [
            ChangedFile(path: "Sources/App.swift", kind: .updated, added: 2, removed: 1),
            ChangedFile(path: "notes/new.md", kind: .created, staged: true, added: 4, root: "/other", external: true),
        ])
        let changed = try #require(socket.commandRequests.last { (try? $0.string("method")) == "git.read" })
        #expect(try changed["params"].string("operation") == "changed")
        #expect(try changed["params"].string("scope") == "lastturn")
        #expect(try changed["params"].string("session_id") == fixture.sessionID)

        #expect(await fixture.service.readDiff(scope: fixture.scope, sessionID: session, file: files[1], changeScope: .lastTurn)
            == .diff("@@ -1 +1 @@\n-old\n+new\n"))
        let diff = try #require(socket.commandRequests.last { (try? $0.string("method")) == "git.read" })
        #expect(try diff["params"].string("operation") == "diff")
        #expect(try diff["params"].string("reference") == "notes/new.md")
        #expect(try diff["params"].string("root") == "/other")
        await fixture.service.disconnect()
    }

    @Test func anOlderHostThatRefusesIsUnsupported() async throws {
        let (fixture, socket) = try await LivePushTests().connected()
        socket.gitDenied = true
        let session = SessionID(rawValue: fixture.sessionID)!
        #expect(await fixture.service.readChanges(scope: fixture.scope, sessionID: session, changeScope: .uncommitted) == .unsupported)
        #expect(await fixture.service.readDiff(scope: fixture.scope, sessionID: session,
                                               file: ChangedFile(path: "a", kind: .updated), changeScope: .uncommitted) == .unsupported)
        await fixture.service.disconnect()
    }
}

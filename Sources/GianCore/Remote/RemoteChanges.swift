import Foundation

/// A file the conversation's repository changed (`git.read` `changed`).
public struct ChangedFile: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case created = "create", updated = "update", deleted = "delete", renamed = "rename" }

    public var path: String
    public var kind: Kind
    public var staged: Bool
    public var added: Int
    public var removed: Int
    /// The producing repository root when a turn touched more than one.
    public var root: String?
    /// Changed in another working tree than this conversation's.
    public var external: Bool
    public var id: String { (root ?? "") + "\u{0}" + path }

    public init(path: String, kind: Kind, staged: Bool = false, added: Int = 0, removed: Int = 0,
                root: String? = nil, external: Bool = false) {
        self.path = path; self.kind = kind; self.staged = staged; self.added = added; self.removed = removed
        self.root = root; self.external = external
    }
}

/// Which changes: everything not yet committed, or what the last turn did.
public enum ChangeScope: String, Sendable, CaseIterable {
    case uncommitted = "all"
    case lastTurn = "lastturn"
}

public enum ChangesResponse: Sendable, Equatable {
    case files([ChangedFile])
    case failed(String)
    /// The Host doesn't show this conversation's changes to this device
    /// (an older Gian shows only exported executions').
    case unsupported
}

public enum FileDiffResponse: Sendable, Equatable {
    /// Unified diff text ("" when the file has no textual change).
    case diff(String)
    case failed(String)
    case unsupported
}

extension LiveGianClientService {
    public func readChanges(scope: ClientScope, sessionID: SessionID, changeScope: ChangeScope) async -> ChangesResponse {
        do {
            let value = try await gitRead(scope: scope, params: [
                "session_id": .string(sessionID.rawValue), "operation": .string("changed"), "scope": .string(changeScope.rawValue),
            ])
            guard case .array(let entries) = value, entries.count <= 5000 else { throw RemoteClientError.invalidPayload }
            return .files(try entries.map(Self.changedFile))
        } catch {
            if isGitUnsupported(error) { return .unsupported }
            return .failed(gitMessage(error))
        }
    }

    public func readDiff(scope: ClientScope, sessionID: SessionID, file: ChangedFile, changeScope: ChangeScope) async -> FileDiffResponse {
        do {
            guard !file.path.isEmpty, file.path.utf16.count <= 4096, (file.root?.utf16.count ?? 0) <= 4096 else {
                throw RemoteClientError.invalidPayload
            }
            var params: [String: WireValue] = [
                "session_id": .string(sessionID.rawValue), "operation": .string("diff"),
                "reference": .string(file.path), "scope": .string(changeScope.rawValue),
            ]
            if let root = file.root { params["root"] = .string(root) }
            let value = try await gitRead(scope: scope, params: params)
            return .diff(try value.string("diff", maximum: 192 * 1024))
        } catch {
            if isGitUnsupported(error) { return .unsupported }
            return .failed(gitMessage(error))
        }
    }

    /// `git.read` answers with the desktop's own JSON as text.
    private func gitRead(scope: ClientScope, params: [String: WireValue]) async throws -> WireValue {
        try requireCapability(.sessionRead, scope: scope)
        let result = try await rpc(scope: scope, method: "git.read", params: .object(params))
        try result.closed(["result_json"])
        let text = try result.string("result_json", maximum: 192 * 1024)
        return try WireValue.decode(Data(text.utf8), maximum: 192 * 1024 * 4)
    }

    static func changedFile(_ entry: WireValue) throws -> ChangedFile {
        guard let kind = ChangedFile.Kind(rawValue: try entry.string("kind")) else { throw RemoteClientError.invalidPayload }
        func count(_ key: String) -> Int { (try? entry.integer(key, range: 0...100_000_000)) ?? 0 }
        return ChangedFile(path: try entry.string("path", maximum: 4096), kind: kind,
                           staged: (try? entry.boolean("staged")) ?? false, added: count("added"), removed: count("removed"),
                           root: try entry.optionalString("root", maximum: 4096),
                           external: (try? entry.boolean("external")) ?? false)
    }

    private func isGitUnsupported(_ error: any Error) -> Bool {
        let safe = (error as? RemoteClientError) ?? .transport
        return safe == .capabilityDenied
    }

    private func gitMessage(_ error: any Error) -> String {
        let safe = error is CancellationError ? RemoteClientError.cancelled : (error as? RemoteClientError) ?? .transport
        if case .server(let code, _) = safe, code == "RESOURCE_NOT_FOUND" {
            return "This conversation has no repository to read changes from."
        }
        if case .server(let code, _) = safe, code == "FRAME_TOO_LARGE" {
            return "Too many changes to show here."
        }
        return safe.safeDescription
    }
}

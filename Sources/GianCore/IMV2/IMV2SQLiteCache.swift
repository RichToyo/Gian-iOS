import CSQLite
import Foundation

public enum IMV2CacheError: Error, Sendable, Equatable {
    case unavailable(String)
    case corruptData(String)
    case unsupportedSchema(Int32)
    case unsafeLocation
}

/// Actor-isolated offline-first SQLite cache for Gian-IM V2 (WAL mode, schema versioned).
public actor IMV2SQLiteCache {
    private static let currentSchemaVersion: Int32 = 1

    private let db: SQLiteHandleBox
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(databaseURL: URL) throws {
        guard databaseURL.isFileURL else {
            throw IMV2CacheError.unsafeLocation
        }
        let standardized = databaseURL.standardizedFileURL
        let parentDir = standardized.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parentDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        self.db = try SQLiteHandleBox(fileURL: standardized)
        self.encoder = IMV2JSON.makeEncoder()
        self.decoder = IMV2JSON.makeDecoder()

        try Self.bootstrapSchema(handle: db.handle)

        #if os(iOS)
        for suffix in ["", "-wal", "-shm"] {
            let path = standardized.path + suffix
            if FileManager.default.fileExists(atPath: path) {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o600, .protectionKey: FileProtectionType.complete],
                    ofItemAtPath: path
                )
            }
        }
        #endif
    }

    public static func applicationSupport(applicationIdentifier: String = "com.richlogic.gian.ios") throws -> IMV2SQLiteCache {
        guard !applicationIdentifier.isEmpty,
              applicationIdentifier != ".",
              applicationIdentifier != "..",
              applicationIdentifier.unicodeScalars.allSatisfy({
                  CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-"
              }) else {
            throw IMV2CacheError.unsafeLocation
        }
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = root
            .appendingPathComponent(applicationIdentifier, isDirectory: true)
            .appendingPathComponent("IMV2", isDirectory: true)
        return try IMV2SQLiteCache(databaseURL: dir.appendingPathComponent("imv2_cache.sqlite3"))
    }

    // MARK: - Schema Bootstrap

    private static func bootstrapSchema(handle: OpaquePointer) throws {
        try exec(handle, "PRAGMA foreign_keys = ON")
        try exec(handle, "PRAGMA journal_mode = WAL")
        try exec(handle, "PRAGMA synchronous = FULL")

        let version = try queryInt32(handle, "PRAGMA user_version")
        guard version <= currentSchemaVersion else {
            throw IMV2CacheError.unsupportedSchema(version)
        }

        try exec(handle, "BEGIN IMMEDIATE")
        do {
            try exec(handle, """
                CREATE TABLE IF NOT EXISTS metadata (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                ) WITHOUT ROWID
                """)
            try exec(handle, """
                CREATE TABLE IF NOT EXISTS members (
                    id TEXT PRIMARY KEY,
                    updated_at REAL NOT NULL,
                    payload BLOB NOT NULL
                ) WITHOUT ROWID
                """)
            try exec(handle, """
                CREATE TABLE IF NOT EXISTS conversations (
                    id TEXT PRIMARY KEY,
                    kind TEXT NOT NULL,
                    updated_at REAL NOT NULL,
                    payload BLOB NOT NULL
                ) WITHOUT ROWID
                """)
            try exec(handle, """
                CREATE TABLE IF NOT EXISTS messages (
                    id TEXT PRIMARY KEY,
                    conversation_id TEXT NOT NULL,
                    root_id TEXT NOT NULL,
                    also_send INTEGER NOT NULL DEFAULT 0,
                    client_msg_id TEXT NOT NULL,
                    seq INTEGER NOT NULL,
                    created_at REAL NOT NULL,
                    payload BLOB NOT NULL
                )
                """)
            try exec(handle, """
                CREATE INDEX IF NOT EXISTS idx_messages_conv_root_seq
                ON messages (conversation_id, root_id, seq, created_at)
                """)
            try exec(handle, """
                CREATE INDEX IF NOT EXISTS idx_messages_conv_client
                ON messages (conversation_id, client_msg_id)
                """)
            try exec(handle, """
                CREATE TABLE IF NOT EXISTS read_cursors (
                    conversation_id TEXT NOT NULL,
                    member_id TEXT NOT NULL,
                    seq INTEGER NOT NULL,
                    PRIMARY KEY (conversation_id, member_id)
                ) WITHOUT ROWID
                """)
            try exec(handle, """
                CREATE TABLE IF NOT EXISTS thread_read_cursors (
                    conversation_id TEXT NOT NULL,
                    member_id TEXT NOT NULL,
                    root_id TEXT NOT NULL,
                    seq INTEGER NOT NULL,
                    PRIMARY KEY (conversation_id, member_id, root_id)
                ) WITHOUT ROWID
                """)
            try exec(handle, """
                CREATE TABLE IF NOT EXISTS drafts (
                    conversation_id TEXT NOT NULL,
                    root_id TEXT NOT NULL,
                    body TEXT NOT NULL,
                    updated_at REAL NOT NULL,
                    PRIMARY KEY (conversation_id, root_id)
                ) WITHOUT ROWID
                """)
            try exec(handle, """
                CREATE TABLE IF NOT EXISTS saved_items (
                    conversation_id TEXT NOT NULL,
                    message_id TEXT NOT NULL,
                    payload BLOB NOT NULL,
                    PRIMARY KEY (conversation_id, message_id)
                ) WITHOUT ROWID
                """)
            if version < currentSchemaVersion {
                try exec(handle, "PRAGMA user_version = \(currentSchemaVersion)")
            }
            try exec(handle, "COMMIT")
        } catch {
            try? exec(handle, "ROLLBACK")
            throw error
        }
    }

    // MARK: - Event Cursor

    public func loadLastEventSeq() throws -> Int64 {
        try withStatement("SELECT value FROM metadata WHERE key = 'last_event_seq'") { stmt in
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { return 0 }
            guard step == SQLITE_ROW else {
                throw IMV2CacheError.unavailable("Failed reading last_event_seq")
            }
            return Int64(readText(stmt, column: 0)) ?? 0
        }
    }

    public func setLastEventSeq(_ seq: Int64) throws {
        try withStatement("""
            INSERT INTO metadata(key, value) VALUES ('last_event_seq', ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            """) { stmt in
            try bindText(String(max(0, seq)), to: stmt, index: 1)
            try stepDone(stmt)
        }
    }

    // MARK: - Metadata

    /// A small persisted value (e.g. `workspace_name`), `nil` when unset.
    public func loadMetadata(key: String) throws -> String? {
        try withStatement("SELECT value FROM metadata WHERE key = ?") { stmt in
            try bindText(key, to: stmt, index: 1)
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { return nil }
            guard step == SQLITE_ROW else {
                throw IMV2CacheError.unavailable("Failed reading metadata")
            }
            return readText(stmt, column: 0)
        }
    }

    public func setMetadata(key: String, value: String) throws {
        try withStatement("""
            INSERT INTO metadata(key, value) VALUES (?, ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            """) { stmt in
            try bindText(key, to: stmt, index: 1)
            try bindText(value, to: stmt, index: 2)
            try stepDone(stmt)
        }
    }

    // MARK: - Members

    public func upsertMembers(_ members: [IMV2Member]) throws {
        guard !members.isEmpty else { return }
        try transaction {
            for member in members {
                let blob = try encodePayload(member)
                let ts = (member.updatedAt ?? Date()).timeIntervalSince1970
                try withStatement("""
                    INSERT INTO members(id, updated_at, payload) VALUES (?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET updated_at = excluded.updated_at, payload = excluded.payload
                    """) { stmt in
                    try bindText(member.id, to: stmt, index: 1)
                    try bindDouble(ts, to: stmt, index: 2)
                    try bindBlob(blob, to: stmt, index: 3)
                    try stepDone(stmt)
                }
            }
        }
    }

    public func loadMembers() throws -> [IMV2Member] {
        try withStatement("SELECT payload FROM members ORDER BY id ASC") { stmt in
            var result: [IMV2Member] = []
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else { throw IMV2CacheError.unavailable("Failed loading members") }
                result.append(try decodePayload(IMV2Member.self, from: readBlob(stmt, column: 0)))
            }
            return result
        }
    }

    // MARK: - Conversations

    public func upsertConversations(_ conversations: [IMV2Conversation]) throws {
        guard !conversations.isEmpty else { return }
        try transaction {
            for conv in conversations {
                let blob = try encodePayload(conv)
                let ts = (conv.lastMessageAt ?? conv.updatedAt).timeIntervalSince1970
                try withStatement("""
                    INSERT INTO conversations(id, kind, updated_at, payload) VALUES (?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        kind = excluded.kind,
                        updated_at = excluded.updated_at,
                        payload = excluded.payload
                    """) { stmt in
                    try bindText(conv.id, to: stmt, index: 1)
                    try bindText(conv.kind.rawValue, to: stmt, index: 2)
                    try bindDouble(ts, to: stmt, index: 3)
                    try bindBlob(blob, to: stmt, index: 4)
                    try stepDone(stmt)
                }
            }
        }
    }

    public func deleteConversation(id: String) throws {
        try transaction {
            try withStatement("DELETE FROM conversations WHERE id = ?") { stmt in
                try bindText(id, to: stmt, index: 1)
                try stepDone(stmt)
            }
            try withStatement("DELETE FROM messages WHERE conversation_id = ?") { stmt in
                try bindText(id, to: stmt, index: 1)
                try stepDone(stmt)
            }
            try withStatement("DELETE FROM read_cursors WHERE conversation_id = ?") { stmt in
                try bindText(id, to: stmt, index: 1)
                try stepDone(stmt)
            }
            try withStatement("DELETE FROM thread_read_cursors WHERE conversation_id = ?") { stmt in
                try bindText(id, to: stmt, index: 1)
                try stepDone(stmt)
            }
            try withStatement("DELETE FROM drafts WHERE conversation_id = ?") { stmt in
                try bindText(id, to: stmt, index: 1)
                try stepDone(stmt)
            }
            try withStatement("DELETE FROM saved_items WHERE conversation_id = ?") { stmt in
                try bindText(id, to: stmt, index: 1)
                try stepDone(stmt)
            }
        }
    }

    public func loadConversations() throws -> [IMV2Conversation] {
        try withStatement("SELECT payload FROM conversations ORDER BY updated_at DESC, id ASC") { stmt in
            var result: [IMV2Conversation] = []
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else { throw IMV2CacheError.unavailable("Failed loading conversations") }
                result.append(try decodePayload(IMV2Conversation.self, from: readBlob(stmt, column: 0)))
            }
            return result
        }
    }

    // MARK: - Messages (Main + Threads)

    public func upsertMessage(_ message: IMV2Message) throws {
        try upsertMessages([message])
    }

    public func upsertMessages(_ messages: [IMV2Message]) throws {
        guard !messages.isEmpty else { return }
        try transaction {
            for message in messages {
                // Remove any local optimistic placeholder sharing the same client_msg_id when server ID arrives.
                if !message.clientMsgID.isEmpty && !message.id.hasPrefix("local:") {
                    try withStatement("""
                        DELETE FROM messages
                        WHERE conversation_id = ? AND client_msg_id = ? AND id != ? AND id LIKE 'local:%'
                        """) { stmt in
                        try bindText(message.conversationID, to: stmt, index: 1)
                        try bindText(message.clientMsgID, to: stmt, index: 2)
                        try bindText(message.id, to: stmt, index: 3)
                        try stepDone(stmt)
                    }
                }
                let blob = try encodePayload(message)
                try withStatement("""
                    INSERT INTO messages(id, conversation_id, root_id, also_send, client_msg_id, seq, created_at, payload)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        conversation_id = excluded.conversation_id,
                        root_id = excluded.root_id,
                        also_send = excluded.also_send,
                        client_msg_id = excluded.client_msg_id,
                        seq = excluded.seq,
                        created_at = excluded.created_at,
                        payload = excluded.payload
                    """) { stmt in
                    try bindText(message.id, to: stmt, index: 1)
                    try bindText(message.conversationID, to: stmt, index: 2)
                    try bindText(message.rootID ?? "", to: stmt, index: 3)
                    try bindInt64(message.alsoSend ? 1 : 0, to: stmt, index: 4)
                    try bindText(message.clientMsgID, to: stmt, index: 5)
                    try bindInt64(message.seq, to: stmt, index: 6)
                    try bindDouble(message.createdAt.timeIntervalSince1970, to: stmt, index: 7)
                    try bindBlob(blob, to: stmt, index: 8)
                    try stepDone(stmt)
                }
            }
        }
    }

    public func deleteMessage(id: String) throws {
        try withStatement("DELETE FROM messages WHERE id = ?") { stmt in
            try bindText(id, to: stmt, index: 1)
            try stepDone(stmt)
        }
    }

    /// Loads main timeline messages (`rootID == nil`, including `also_send` replies)
    /// or replies within a specific thread (`rootID != nil`).
    public func loadMessages(conversationID: String, rootID: String? = nil) throws -> [IMV2Message] {
        let normalizedRoot = rootID?.isEmpty == true ? nil : rootID
        let sql: String
        if normalizedRoot == nil {
            sql = """
                SELECT payload FROM messages
                WHERE conversation_id = ? AND (root_id = '' OR also_send = 1)
                ORDER BY CASE WHEN seq > 0 THEN 0 ELSE 1 END ASC, seq ASC, created_at ASC, id ASC
                """
        } else {
            sql = """
                SELECT payload FROM messages
                WHERE conversation_id = ? AND root_id = ?
                ORDER BY CASE WHEN seq > 0 THEN 0 ELSE 1 END ASC, seq ASC, created_at ASC, id ASC
                """
        }

        return try withStatement(sql) { stmt in
            try bindText(conversationID, to: stmt, index: 1)
            if let normalizedRoot {
                try bindText(normalizedRoot, to: stmt, index: 2)
            }
            var result: [IMV2Message] = []
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else { throw IMV2CacheError.unavailable("Failed loading messages") }
                result.append(try decodePayload(IMV2Message.self, from: readBlob(stmt, column: 0)))
            }
            return result
        }
    }

    public func loadAllMessages(conversationID: String? = nil) throws -> [IMV2Message] {
        let sql: String
        if conversationID != nil {
            sql = """
                SELECT payload FROM messages
                WHERE conversation_id = ?
                ORDER BY CASE WHEN seq > 0 THEN 0 ELSE 1 END ASC, seq ASC, created_at ASC, id ASC
                """
        } else {
            sql = """
                SELECT payload FROM messages
                ORDER BY CASE WHEN seq > 0 THEN 0 ELSE 1 END ASC, seq ASC, created_at ASC, id ASC
                """
        }
        return try withStatement(sql) { stmt in
            if let conversationID {
                try bindText(conversationID, to: stmt, index: 1)
            }
            var result: [IMV2Message] = []
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else { throw IMV2CacheError.unavailable("Failed loading all messages") }
                result.append(try decodePayload(IMV2Message.self, from: readBlob(stmt, column: 0)))
            }
            return result
        }
    }

    // MARK: - Read Cursors

    public func upsertReadCursor(_ cursor: IMV2ReadCursor) throws {
        try withStatement("""
            INSERT INTO read_cursors(conversation_id, member_id, seq) VALUES (?, ?, ?)
            ON CONFLICT(conversation_id, member_id) DO UPDATE SET seq = MAX(seq, excluded.seq)
            """) { stmt in
            try bindText(cursor.conversationID, to: stmt, index: 1)
            try bindText(cursor.memberID, to: stmt, index: 2)
            try bindInt64(cursor.seq, to: stmt, index: 3)
            try stepDone(stmt)
        }
    }

    public func loadReadCursors() throws -> [IMV2ReadCursor] {
        try withStatement("SELECT conversation_id, member_id, seq FROM read_cursors") { stmt in
            var result: [IMV2ReadCursor] = []
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else { throw IMV2CacheError.unavailable("Failed loading read cursors") }
                result.append(IMV2ReadCursor(
                    conversationID: readText(stmt, column: 0),
                    memberID: readText(stmt, column: 1),
                    seq: sqlite3_column_int64(stmt, 2)
                ))
            }
            return result
        }
    }

    public func upsertThreadReadCursor(_ cursor: IMV2ThreadReadCursor) throws {
        try withStatement("""
            INSERT INTO thread_read_cursors(conversation_id, member_id, root_id, seq) VALUES (?, ?, ?, ?)
            ON CONFLICT(conversation_id, member_id, root_id) DO UPDATE SET seq = MAX(seq, excluded.seq)
            """) { stmt in
            try bindText(cursor.conversationID, to: stmt, index: 1)
            try bindText(cursor.memberID, to: stmt, index: 2)
            try bindText(cursor.rootID, to: stmt, index: 3)
            try bindInt64(cursor.seq, to: stmt, index: 4)
            try stepDone(stmt)
        }
    }

    public func loadThreadReadCursors() throws -> [IMV2ThreadReadCursor] {
        try withStatement("SELECT conversation_id, member_id, root_id, seq FROM thread_read_cursors") { stmt in
            var result: [IMV2ThreadReadCursor] = []
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else { throw IMV2CacheError.unavailable("Failed loading thread read cursors") }
                result.append(IMV2ThreadReadCursor(
                    conversationID: readText(stmt, column: 0),
                    memberID: readText(stmt, column: 1),
                    rootID: readText(stmt, column: 2),
                    seq: sqlite3_column_int64(stmt, 3)
                ))
            }
            return result
        }
    }

    // MARK: - Per-Conversation / Per-Thread Drafts (iPhone Duo fold/unfold continuity)

    public func saveDraft(
        conversationID: String,
        rootID: String? = nil,
        body: String,
        updatedAt: Date = Date()
    ) throws {
        let rootKey = rootID?.isEmpty == true ? "" : (rootID ?? "")
        if body.isEmpty {
            try withStatement("DELETE FROM drafts WHERE conversation_id = ? AND root_id = ?") { stmt in
                try bindText(conversationID, to: stmt, index: 1)
                try bindText(rootKey, to: stmt, index: 2)
                try stepDone(stmt)
            }
            return
        }
        try withStatement("""
            INSERT INTO drafts(conversation_id, root_id, body, updated_at) VALUES (?, ?, ?, ?)
            ON CONFLICT(conversation_id, root_id) DO UPDATE SET
                body = excluded.body,
                updated_at = excluded.updated_at
            """) { stmt in
            try bindText(conversationID, to: stmt, index: 1)
            try bindText(rootKey, to: stmt, index: 2)
            try bindText(body, to: stmt, index: 3)
            try bindDouble(updatedAt.timeIntervalSince1970, to: stmt, index: 4)
            try stepDone(stmt)
        }
    }

    public func loadDraft(conversationID: String, rootID: String? = nil) throws -> IMV2Draft? {
        let rootKey = rootID?.isEmpty == true ? "" : (rootID ?? "")
        return try withStatement("""
            SELECT body, updated_at FROM drafts WHERE conversation_id = ? AND root_id = ?
            """) { stmt in
            try bindText(conversationID, to: stmt, index: 1)
            try bindText(rootKey, to: stmt, index: 2)
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { return nil }
            guard step == SQLITE_ROW else { throw IMV2CacheError.unavailable("Failed loading draft") }
            return IMV2Draft(
                conversationID: conversationID,
                rootID: rootKey.isEmpty ? nil : rootKey,
                body: readText(stmt, column: 0),
                updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
            )
        }
    }

    public func loadAllDrafts() throws -> [IMV2Draft] {
        try withStatement("SELECT conversation_id, root_id, body, updated_at FROM drafts ORDER BY updated_at DESC") { stmt in
            var result: [IMV2Draft] = []
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else { throw IMV2CacheError.unavailable("Failed loading drafts") }
                let root = readText(stmt, column: 1)
                result.append(IMV2Draft(
                    conversationID: readText(stmt, column: 0),
                    rootID: root.isEmpty ? nil : root,
                    body: readText(stmt, column: 2),
                    updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
                ))
            }
            return result
        }
    }

    // MARK: - Saved / Later Items

    public func replaceSavedItems(_ items: [IMV2SavedItem]) throws {
        try transaction {
            try Self.exec(db.handle, "DELETE FROM saved_items")
            for item in items {
                let blob = try encodePayload(item)
                try withStatement("""
                    INSERT INTO saved_items(conversation_id, message_id, payload) VALUES (?, ?, ?)
                    ON CONFLICT(conversation_id, message_id) DO UPDATE SET payload = excluded.payload
                    """) { stmt in
                    try bindText(item.conversationID, to: stmt, index: 1)
                    try bindText(item.messageID, to: stmt, index: 2)
                    try bindBlob(blob, to: stmt, index: 3)
                    try stepDone(stmt)
                }
            }
        }
    }

    public func loadSavedItems() throws -> [IMV2SavedItem] {
        try withStatement("SELECT payload FROM saved_items") { stmt in
            var result: [IMV2SavedItem] = []
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else { throw IMV2CacheError.unavailable("Failed loading saved items") }
                result.append(try decodePayload(IMV2SavedItem.self, from: readBlob(stmt, column: 0)))
            }
            return result.sorted { $0.createdAt > $1.createdAt }
        }
    }

    // MARK: - Clear All (Sign-Out / Unenroll)

    public func clearAll() throws {
        try transaction {
            try Self.exec(db.handle, "DELETE FROM metadata")
            try Self.exec(db.handle, "DELETE FROM members")
            try Self.exec(db.handle, "DELETE FROM conversations")
            try Self.exec(db.handle, "DELETE FROM messages")
            try Self.exec(db.handle, "DELETE FROM read_cursors")
            try Self.exec(db.handle, "DELETE FROM thread_read_cursors")
            try Self.exec(db.handle, "DELETE FROM drafts")
            try Self.exec(db.handle, "DELETE FROM saved_items")
        }
    }

    // MARK: - Low-Level SQLite Helpers

    private func encodePayload<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try encoder.encode(value)
        } catch {
            throw IMV2CacheError.corruptData("Encode failed: \(error.localizedDescription)")
        }
    }

    private func decodePayload<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw IMV2CacheError.corruptData("Decode \(T.self) failed: \(error.localizedDescription)")
        }
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try Self.exec(db.handle, "BEGIN IMMEDIATE")
        do {
            let value = try body()
            try Self.exec(db.handle, "COMMIT")
            return value
        } catch {
            try? Self.exec(db.handle, "ROLLBACK")
            throw error
        }
    }

    private func withStatement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db.handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            let message = String(cString: sqlite3_errmsg(db.handle))
            throw IMV2CacheError.unavailable(message)
        }
        defer { sqlite3_finalize(stmt) }
        return try body(stmt)
    }

    private static func exec(_ handle: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(handle))
            throw IMV2CacheError.unavailable(message)
        }
    }

    private static func queryInt32(_ handle: OpaquePointer, _ sql: String) throws -> Int32 {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw IMV2CacheError.unavailable(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            throw IMV2CacheError.unavailable("Expected integer row for \(sql)")
        }
        return sqlite3_column_int(stmt, 0)
    }

    private func bindText(_ value: String, to stmt: OpaquePointer, index: Int32) throws {
        let rc = value.withCString {
            sqlite3_bind_text(stmt, index, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        guard rc == SQLITE_OK else { throw IMV2CacheError.unavailable("Bind text failed") }
    }

    private func bindInt64(_ value: Int64, to stmt: OpaquePointer, index: Int32) throws {
        guard sqlite3_bind_int64(stmt, index, value) == SQLITE_OK else {
            throw IMV2CacheError.unavailable("Bind int64 failed")
        }
    }

    private func bindDouble(_ value: Double, to stmt: OpaquePointer, index: Int32) throws {
        guard sqlite3_bind_double(stmt, index, value) == SQLITE_OK else {
            throw IMV2CacheError.unavailable("Bind double failed")
        }
    }

    private func bindBlob(_ data: Data, to stmt: OpaquePointer, index: Int32) throws {
        guard data.count <= Int(Int32.max) else {
            throw IMV2CacheError.unavailable("Blob exceeds SQLite limit")
        }
        let rc = data.withUnsafeBytes { raw in
            sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(raw.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        guard rc == SQLITE_OK else { throw IMV2CacheError.unavailable("Bind blob failed") }
    }

    private func stepDone(_ stmt: OpaquePointer) throws {
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw IMV2CacheError.unavailable(String(cString: sqlite3_errmsg(db.handle)))
        }
    }

    private func readText(_ stmt: OpaquePointer, column: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, column) else { return "" }
        return String(cString: ptr)
    }

    private func readBlob(_ stmt: OpaquePointer, column: Int32) throws -> Data {
        let size = Int(sqlite3_column_bytes(stmt, column))
        guard size > 0, let ptr = sqlite3_column_blob(stmt, column) else {
            throw IMV2CacheError.corruptData("Empty or missing blob")
        }
        return Data(bytes: ptr, count: size)
    }
}

private final class SQLiteHandleBox: @unchecked Sendable {
    let handle: OpaquePointer

    init(fileURL: URL) throws {
        var ptr: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(fileURL.path, &ptr, flags, nil)
        guard rc == SQLITE_OK, let ptr else {
            let msg = ptr.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed (\(rc))"
            if let ptr { sqlite3_close_v2(ptr) }
            throw IMV2CacheError.unavailable(msg)
        }
        sqlite3_busy_timeout(ptr, 2_000)
        self.handle = ptr
    }

    deinit {
        sqlite3_close_v2(handle)
    }
}

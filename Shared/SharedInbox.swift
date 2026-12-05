import Foundation

/// What the share extension hands the app: text and files saved in the App
/// Group container, taken (and deleted) by the app the next time it opens.
struct SharedInboxItem: Codable, Equatable, Sendable {
    struct File: Codable, Equatable, Sendable {
        var name: String
        var mime: String
        /// The file's name inside the item's folder.
        var stored: String
    }

    var text: String
    var files: [File]
    var createdAt: Date
}

/// One shared file, read back.
struct SharedFile: Equatable, Sendable {
    var name: String
    var mime: String
    var data: Data
}

struct SharedInbox: Sendable {
    /// Like the composer: four attachments, each within the Host's limit.
    static let maxFiles = 4
    static let maxFileBytes = 20 * 1024 * 1024
    static let maxTextCharacters = 100_000

    let root: URL?

    init(root: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: PushNotices.appGroup)?
        .appendingPathComponent("Inbox", isDirectory: true)) {
        self.root = root
    }

    enum SaveError: Error { case unavailable, nothingToSave }

    /// Saves one shared item (the extension).
    func add(text: String, files: [SharedFile], now: Date = .now) throws {
        guard let root else { throw SaveError.unavailable }
        let text = String(text.prefix(Self.maxTextCharacters))
        let files = Array(files.filter { !$0.data.isEmpty && $0.data.count <= Self.maxFileBytes }.prefix(Self.maxFiles))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty else { throw SaveError.nothingToSave }
        let folder = root.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            var stored: [SharedInboxItem.File] = []
            for (index, file) in files.enumerated() {
                let name = "file-\(index)"
                try file.data.write(to: folder.appendingPathComponent(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                stored.append(.init(name: Self.safeName(file.name, index: index), mime: file.mime, stored: name))
            }
            let item = SharedInboxItem(text: text, files: stored, createdAt: now)
            // Written last: a folder without it is unfinished and skipped.
            try JSONEncoder().encode(item).write(to: folder.appendingPathComponent("item.json"), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Takes every finished item, oldest first, and deletes them (the app).
    /// Unfinished folders older than a day are cleared too.
    func take(now: Date = .now) -> [(text: String, files: [SharedFile])] {
        guard let root, let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey]) else {
            return []
        }
        var items: [(SharedInboxItem, URL)] = []
        for folder in folders {
            if let data = try? Data(contentsOf: folder.appendingPathComponent("item.json")),
               let item = try? JSONDecoder().decode(SharedInboxItem.self, from: data) {
                items.append((item, folder))
            } else if let created = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate,
                      now.timeIntervalSince(created) > 24 * 3600 {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        let taken = items.sorted { $0.0.createdAt < $1.0.createdAt }.map { item, folder in
            let files = item.files.compactMap { file -> SharedFile? in
                guard !file.stored.contains("/"), let data = try? Data(contentsOf: folder.appendingPathComponent(file.stored)) else { return nil }
                return SharedFile(name: file.name, mime: file.mime, data: data)
            }
            try? FileManager.default.removeItem(at: folder)
            return (item.text, files)
        }
        return taken
    }

    /// A file name the Host accepts: no folders, not empty, not too long.
    static func safeName(_ name: String, index: Int) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.hasPrefix(".") else { return "Shared \(index + 1)" }
        return String(cleaned.prefix(200))
    }
}

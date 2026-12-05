import Foundation
import GianCore

/// Opens what was shared to Gian (the share extension's inbox) as a new
/// chat's draft: its text after any draft already there, and its files as
/// attachments. Waits until a Host is paired; the user picks the Agent and
/// sends.
@MainActor
enum SharedInboxIntake {
    /// Returns the files it added, so the composer can show their thumbnails.
    @discardableResult
    static func deliver(to store: GianClientStore, inbox: SharedInbox = SharedInbox()) async -> [SharedFile] {
        guard store.state.phase == .ready, store.state.currentHostID != nil else { return [] }
        let items = inbox.take()
        guard !items.isEmpty else { return [] }
        _ = await store.dispatch(.openNewChat)
        let shared = items.map(\.text).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !shared.isEmpty {
            let current = store.state.composer.draft.text
            let joined = shared.joined(separator: "\n\n")
            _ = await store.dispatch(.editDraftText(current.isEmpty ? joined : current + "\n\n" + joined))
        }
        let files = items.flatMap(\.files)
        for file in files {
            _ = await store.dispatch(.addDraftAttachment(AttachmentDraftInput(filename: file.name, mime: file.mime, bytes: file.data)))
        }
        return files
    }
}

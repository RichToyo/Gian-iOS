import SwiftUI
import GianCore

/// A message being edited in place of the composer's draft.
struct IMV2EditingState: Equatable, Sendable {
    let conversationID: String
    let rootID: String?
    let messageID: String
    var text: String
}

/// The composer of a channel, DM or thread, bound to `IMV2Store`:
/// - the draft lives in `IMV2Store.drafts` (per conversation and thread), so it
///   survives fold, unfold and relaunch;
/// - typing "@" opens the bot/people picker, and sent messages carry the
///   resolved `mentions` so the mentioned bot picks the work up;
/// - "Also send to #channel" (threads) sets `also_send`;
/// - Edit Message swaps the draft for the message text until Save or Cancel.
struct IMV2ChatComposer: View {
    let store: IMV2Store
    @Bindable var nav: IMV2NavigationModel
    let conversationID: String
    let rootID: String?
    let placeholder: String
    /// Thread composers pass "Also send to #release"; `nil` hides the toggle.
    var alsoSendLabel: String? = nil
    var onSent: () -> Void = {}

    @FocusState private var focused: Bool
    @State private var draft = ""
    @State private var isSending = false
    @State private var showingEmoji = false
    @State private var errorText: String?

    private var key: IMV2DraftKey { IMV2DraftKey(conversationID: conversationID, rootID: rootID) }

    private var isEditing: Bool {
        guard let editing = nav.editing else { return false }
        return editing.conversationID == conversationID && editing.rootID == rootID
    }

    private var text: Binding<String> {
        Binding(
            get: { isEditing ? (nav.editing?.text ?? "") : draft },
            set: { newValue in
                if isEditing {
                    nav.editing?.text = newValue
                } else {
                    draft = newValue
                }
            }
        )
    }

    private var alsoSend: Binding<Bool> {
        Binding(
            get: { rootID.map { nav.alsoSendRootIDs.contains($0) } ?? false },
            set: { on in
                guard let rootID else { return }
                if on { nav.alsoSendRootIDs.insert(rootID) } else { nav.alsoSendRootIDs.remove(rootID) }
            }
        )
    }

    private var mentionCandidates: [IMV2Member] {
        guard let query = IMV2MentionLogic.activeQuery(in: text.wrappedValue) else { return [] }
        return IMV2MentionLogic.candidates(
            query: query,
            members: store.members,
            conversationMemberIDs: store.conversationsByID[conversationID]?.memberIDs ?? [],
            currentMemberID: store.currentMemberID,
            limit: 6
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: IMV2Space.md) {
            let candidates = mentionCandidates
            if !candidates.isEmpty {
                IMV2MentionPicker(candidates: candidates) { member in
                    text.wrappedValue = IMV2MentionLogic.insert(member, into: text.wrappedValue)
                    focused = true
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if isEditing {
                HStack(spacing: IMV2Space.md) {
                    Image(systemName: "pencil")
                        .foregroundStyle(IMV2Color.label3)
                    Text("Editing message")
                        .font(.footnote.bold())
                        .foregroundStyle(IMV2Color.label2)
                    Spacer()
                    Button("Cancel") {
                        nav.editing = nil
                    }
                    .font(.footnote.bold())
                    .accessibilityIdentifier("composer.cancelEdit")
                }
                .padding(.horizontal, IMV2Space.sm)
            } else if let alsoSendLabel {
                IMV2AlsoSendToggle(label: alsoSendLabel, isOn: alsoSend)
            }

            if let errorText {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(IMV2Color.badge)
                    .padding(.horizontal, IMV2Space.sm)
            }

            IMV2ComposerBar(
                text: text,
                placeholder: isEditing ? "Edit message" : placeholder,
                isSending: isSending,
                isEditing: isEditing,
                isFocused: $focused,
                onMention: insertMentionTrigger,
                onEmoji: { showingEmoji = true },
                onCodeBlock: insertCodeBlock,
                onSend: send
            )
        }
        .animation(.snappy(duration: 0.18), value: mentionCandidates.map(\.id))
        .task(id: key) {
            draft = store.draftText(conversationID: conversationID, rootID: rootID)
        }
        .onChange(of: draft) { _, newValue in
            guard newValue != store.draftText(conversationID: conversationID, rootID: rootID) else { return }
            let conversationID = conversationID
            let rootID = rootID
            Task { await store.setDraft(conversationID: conversationID, rootID: rootID, body: newValue) }
        }
        .onChange(of: nav.editing) { _, editing in
            if editing?.conversationID == conversationID && editing?.rootID == rootID {
                focused = true
            }
        }
        .onAppear {
            if nav.focusTarget == .composer(conversationID: conversationID, rootID: rootID) {
                focused = true
            }
        }
        .onChange(of: focused) { _, isFocused in
            let target = IMV2FocusTarget.composer(conversationID: conversationID, rootID: rootID)
            if isFocused {
                nav.focusTarget = target
            } else if nav.focusTarget == target {
                nav.focusTarget = nil
            }
        }
        .sheet(isPresented: $showingEmoji) {
            IMV2EmojiPicker(title: "Insert Emoji") { emoji in
                text.wrappedValue += emoji
            }
        }
    }

    // MARK: Actions

    private func insertMentionTrigger() {
        let current = text.wrappedValue
        if IMV2MentionLogic.activeQuery(in: current) == nil {
            text.wrappedValue = current.isEmpty || current.last?.isWhitespace == true ? current + "@" : current + " @"
        }
        focused = true
    }

    private func insertCodeBlock() {
        let current = text.wrappedValue
        let prefix = current.isEmpty || current.hasSuffix("\n") ? "" : "\n"
        text.wrappedValue = current + prefix + "```\n\n```"
        focused = true
    }

    private func send() {
        let body = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !isSending else { return }
        errorText = nil

        if isEditing, let editing = nav.editing {
            isSending = true
            Task {
                defer { isSending = false }
                do {
                    try await store.editMessage(conversationID: editing.conversationID, messageID: editing.messageID, body: body)
                    nav.editing = nil
                } catch {
                    errorText = "Couldn't save the edit. Try again."
                }
            }
            return
        }

        let mentions = IMV2MentionLogic.resolveMentions(in: body, members: store.members)
        let alsoSendOn = rootID != nil && alsoSend.wrappedValue
        draft = ""
        isSending = true
        let conversationID = conversationID
        let rootID = rootID
        Task {
            defer { isSending = false }
            await store.setDraft(conversationID: conversationID, rootID: rootID, body: "")
            do {
                _ = try await store.sendMessage(
                    conversationID: conversationID,
                    body: body,
                    rootID: rootID,
                    alsoSend: alsoSendOn,
                    mentions: mentions
                )
            } catch {
                // The failed message stays in the stream with "Not sent · Retry".
            }
        }
        onSent()
    }
}

/// "☑ Also send to #release" above a thread's composer.
struct IMV2AlsoSendToggle: View {
    let label: String
    @Binding var isOn: Bool

    @Environment(\.gianAccent) private var accent

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: IMV2Space.md) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .font(.body)
                    .foregroundStyle(isOn ? IMV2Color.accent(for: accent) : IMV2Color.label3)
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(IMV2Color.label2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, IMV2Space.sm)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
        .accessibilityIdentifier("composer.alsoSend")
    }
}

// MARK: - Glass Composer Pill

/// `+ · Message #channel · @ · emoji` pill; Send appears while drafting.
struct IMV2ComposerBar: View {
    @Binding var text: String
    let placeholder: String
    let isSending: Bool
    var isEditing: Bool = false
    var isFocused: FocusState<Bool>.Binding
    var onMention: () -> Void
    var onEmoji: () -> Void
    var onCodeBlock: () -> Void
    var onSend: () -> Void

    @Environment(\.gianAccent) private var accent

    private var hasDraft: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: IMV2Space.md) {
            Menu {
                Button("Mention a Bot or Person", systemImage: "at", action: onMention)
                Button("Insert Emoji", systemImage: "face.smiling", action: onEmoji)
                Button("Insert Code Block", systemImage: "chevron.left.forwardslash.chevron.right", action: onCodeBlock)
            } label: {
                Image(systemName: "plus")
                    .font(.body.weight(.medium))
                    .foregroundStyle(IMV2Color.label2)
                    .frame(width: 32, height: 32)
                    .background(IMV2Color.fill, in: Circle())
            }
            .accessibilityLabel("More composer options")
            .accessibilityIdentifier("composer.plus")

            TextField(placeholder, text: $text, axis: .vertical)
                .font(.body)
                .foregroundStyle(IMV2Color.label)
                .lineLimit(1...6)
                .focused(isFocused)
                .padding(.vertical, 6)
                .accessibilityIdentifier("composer.field")

            Button(action: onMention) {
                Image(systemName: "at")
                    .font(.body.weight(.medium))
                    .foregroundStyle(IMV2Color.label2)
                    .frame(width: 30, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Mention a bot or person")
            .accessibilityIdentifier("composer.mention")

            if !hasDraft {
                Button(action: onEmoji) {
                    Image(systemName: "face.smiling")
                        .font(.body.weight(.medium))
                        .foregroundStyle(IMV2Color.label2)
                        .frame(width: 30, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Insert emoji")
                .accessibilityIdentifier("composer.emoji")
            }

            if hasDraft {
                Button(action: onSend) {
                    Image(systemName: isEditing ? "checkmark" : "arrow.up")
                        .font(.subheadline.bold())
                        .foregroundStyle(IMV2Color.onAccent)
                        .frame(width: 32, height: 32)
                        .background(IMV2Color.accent(for: accent), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(isSending)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel(isEditing ? "Save edit" : "Send message")
                .accessibilityIdentifier("composer.send")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(minHeight: IMV2Space.pillHeight)
        .background(IMV2Color.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(IMV2Color.hairline2, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.06), radius: 10, y: 3)
    }
}

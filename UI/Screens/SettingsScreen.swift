import SwiftUI
import GianCore

/// Settings bound to the contract: Done, Server (address; "Change server…"
/// asks for the new address with Cancel first and only then signs out; a
/// confirmed Sign out via `.logout`), paired Hosts list with Add Host, Appearance (UI-local preference), and the evictable
/// attachment cache (`.clearAttachmentCache`), and system notifications
/// (only in the live app, which provides `PushNotifications`).
///
/// The current Host can be removed (`.removeCurrentHost`, confirmed first).
/// No offline-history clear action and no cache-size query exist in the
/// contract yet, so those rows are omitted rather than rendered as fake
/// unconnected buttons.
struct SettingsScreen: View {
    enum Appearance: String, CaseIterable, Sendable {
        case system = "System"
        case light = "Light"
        case dark = "Dark"
    }

    let serverAddress: String
    let hosts: [HostItem]
    /// Honest disclosures from the store (sanitized; never raw data).
    var storageError: String? = nil
    var serverOutcomeUnconfirmed: Bool = false
    var invalidationUnconfirmed: Bool = false

    @Binding var appearance: Appearance
    /// Tints the user's bubble and the status icons, as on the desktop.
    @Binding var accent: GianAccent

    var onBack: () -> Void = {}
    var onSignOut: () -> Void = {}
    /// Called only after the new address and its enrollment token are
    /// confirmed; signs out of this server.
    var onChangeServer: (String, String) -> Void = { _, _ in }
    var onEvictAttachmentCache: () -> Void = {}
    var addHost = AddHostPresentation()
    var onRemoveCurrentHost: () -> Void = {}

    @Environment(PushNotifications.self) private var push: PushNotifications?
    @State private var confirmsSignOut = false
    @State private var confirmsRemoveHost = false
    @State private var changesServer = false
    @State private var addsHost = false

    var body: some View {
        List {
            serverSection
            hostsSection
            if let push, push.isAttached { NotificationsSection(push: push) }
            appearanceSection
            storageSection
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(GianTheme.Colors.background)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: onBack)
            }
        }
        .addHostSheet(isPresented: $addsHost, pairing: addHost)
    }

    private var serverSection: some View {
        Section("Server") {
            LabeledContent("Address", value: serverAddress)
            Button("Change server…") { changesServer = true }
                .accessibilityHint("Asks for the new address; nothing changes until you confirm")
                .sheet(isPresented: $changesServer) {
                    ChangeServerSheet(current: serverAddress) { address, token in
                        changesServer = false
                        onChangeServer(address, token)
                    }
                }
            Button("Sign out", role: .destructive) { confirmsSignOut = true }
                .accessibilityHint("Forgets this server and its Hosts on this device")
                .confirmationDialog("Sign out of \(serverAddress)?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                    Button("Sign out", role: .destructive, action: onSignOut)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This device forgets this server and its Hosts. To reconnect, you'll need a new enrollment token and to pair a Host again.")
                }
        }
    }

    private var hostsSection: some View {
        Section("Hosts") {
            ForEach(hosts) { host in
                HStack {
                    Image(systemName: "laptopcomputer")
                        .foregroundStyle(GianTheme.Colors.secondaryLabel)
                    Text(host.name)
                    Spacer()
                    HostStatusDot(status: host.status)
                    if host.isCurrent {
                        Text("Current")
                            .font(GianTheme.Typography.badge)
                            .foregroundStyle(GianTheme.Colors.secondaryLabel)
                    }
                }
            }
            Button("Add Host", systemImage: "plus") { addsHost = true }
            if let current = hosts.first(where: \.isCurrent) {
                Button("Remove \(current.name)…", systemImage: "minus.circle", role: .destructive) { confirmsRemoveHost = true }
                    .confirmationDialog("Remove \(current.name)?", isPresented: $confirmsRemoveHost, titleVisibility: .visible) {
                        Button("Remove Host", role: .destructive, action: onRemoveCurrentHost)
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This device stops being paired with it and forgets its saved conversations. To use it again, pair it again.")
                    }
            }
        }
    }

    private var appearanceSection: some View {
        Section("Appearance") {
            // Inline: the choice's checkmark sits at the end of its row.
            Picker("Theme", selection: $appearance) {
                ForEach(Appearance.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            AccentPicker(selection: $accent)
        }
    }

    private var storageSection: some View {
        Section("Storage") {
            if let storageError {
                Label("Local storage error: \(storageError). Changes may not be saved.",
                      systemImage: "exclamationmark.triangle")
                    .font(GianTheme.Typography.caption)
                    .foregroundStyle(GianTheme.Colors.failure)
            }
            if serverOutcomeUnconfirmed {
                Text("The last server sign-out is not confirmed. Local data stays hidden on this device.")
                    .font(GianTheme.Typography.caption)
                    .foregroundStyle(GianTheme.Colors.warning)
            }
            if invalidationUnconfirmed {
                Text("Durable removal of saved authorization could not be confirmed. Do not treat this device as clean after a restart without signing in again.")
                    .font(GianTheme.Typography.caption)
                    .foregroundStyle(GianTheme.Colors.warning)
            }
            Button("Clear cached attachments", action: onEvictAttachmentCache)
                .accessibilityHint("Re-downloads attachments when needed; drafts and history are kept")
        }
    }
}

/// Settings › Notifications: allow them, and which events notify. A Host
/// on an older Gian (0.6.17 or earlier) never sends any.
private struct NotificationsSection: View {
    @Bindable var push: PushNotifications
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            switch push.authorization {
            case .notDetermined:
                Button("Turn on notifications", systemImage: "bell.badge") {
                    Task { await push.requestAuthorization() }
                }
            case .denied:
                Button("Allow in iOS Settings", systemImage: "gear") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            default:
                Toggle("Finished", isOn: $push.events.completed)
                Toggle("Waiting for you", isOn: $push.events.waiting)
                Toggle("Failed", isOn: $push.events.failed)
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text(footer)
        }
    }

    private var footer: String {
        switch push.authorization {
        case .denied: "Notifications for Gian are off in iOS Settings."
        case .notDetermined: "Know when a reply finishes or needs you while Gian is closed."
        default: "When a conversation finishes, needs your approval or answer, or fails while Gian is closed. They follow the Host's own notification settings too. The Host encrypts them for this iPhone; the Server can't read them."
        }
    }
}

/// New server address and its enrollment token, with Cancel. Switching signs
/// out of the current server, so nothing happens until the user confirms.
private struct ChangeServerSheet: View {
    let current: String
    var onSwitch: (String, String) -> Void

    @State private var address = ""
    @State private var token = ""
    @Environment(\.dismiss) private var dismiss

    private var trimmed: String {
        address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://server.example.com", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Enrollment token", text: $token)
                        .textContentType(.oneTimeCode)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("Generate the token on the new server's /enrollment page. Switching signs this device out of \(current); you'll pair a Host on the new server.")
                }
            }
            .navigationTitle("Change Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Switch") { onSwitch(trimmed, token.trimmingCharacters(in: .whitespacesAndNewlines)) }
                        .disabled(trimmed.isEmpty || trimmed == current || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .onAppear { address = current }
    }
}

/// The desktop's accent swatches: one circle per preset, the chosen one ringed.
private struct AccentPicker: View {
    @Binding var selection: GianAccent

    var body: some View {
        VStack(alignment: .leading, spacing: GianTheme.Metrics.paddingSmall) {
            HStack {
                Text("Accent")
                Spacer()
                Text(selection.name)
                    .foregroundStyle(GianTheme.Colors.secondaryLabel)
            }
            HStack(spacing: 0) {
                ForEach(GianAccent.allCases) { accent in
                    Button {
                        selection = accent
                    } label: {
                        Circle()
                            .fill(accent.swatch)
                            .frame(width: 26, height: 26)
                            .padding(3)
                            .overlay {
                                if accent == selection {
                                    Circle().strokeBorder(accent.swatch, lineWidth: 2)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: GianTheme.Metrics.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(accent.name)
                    .accessibilityAddTraits(accent == selection ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 4)
    }
}

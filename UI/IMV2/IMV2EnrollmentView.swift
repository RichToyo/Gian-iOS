import AVFoundation
import SwiftUI
import UIKit
import VisionKit
import GianCore

/// Pure IM v2 enrollment screen: server URL + invite code or QR scan -> `IMV2Store.enroll`.
/// No Host pairing, no admin controls, no Dynamic Island chrome.
struct IMV2EnrollmentView: View {
    let store: IMV2Store
    var revokedError: IMV2APIError? = nil
    var onEnrolled: () -> Void = {}

    @Environment(\.gianAccent) private var accent
    @State private var serverURLText: String = ""
    @State private var inviteCode: String = ""
    @State private var deviceLabel: String = UIDevice.current.name
    @State private var localError: String?
    @State private var showingScanner = false

    private var isEnrolling: Bool {
        store.authState == .enrolling
    }

    private var parsedServerURL: URL? {
        IMV2EnrollmentQRParser.normalizeServerURL(serverURLText)
    }

    private var trimmedInviteCode: String {
        inviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var resolvedDeviceLabel: String {
        let trimmed = deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "iPhone" : trimmed
    }

    private var canSubmit: Bool {
        !isEnrolling && parsedServerURL != nil && !trimmedInviteCode.isEmpty
    }

    private var displayedError: String? {
        localError ?? store.lastError?.userFacingMessage
    }

    var body: some View {
        ZStack(alignment: .top) {
            IMV2Color.background.ignoresSafeArea()

            // Soft ember top wash matching Slack Home branding.
            LinearGradient(
                colors: [IMV2Color.workspaceWash.opacity(0.45), IMV2Color.background.opacity(0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 220)
            .ignoresSafeArea(edges: [.top, .horizontal])

            ScrollView {
                VStack(spacing: IMV2Space.sectionGap) {
                    Spacer(minLength: 28)
                    header
                    if let revokedError {
                        revokedBanner(revokedError)
                    }
                    formCard
                    qrButton
                    Spacer(minLength: 24)
                }
                .frame(maxWidth: 440)
                .padding(.horizontal, IMV2Space.margin)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .sheet(isPresented: $showingScanner) {
            IMV2EnrollmentQRScannerSheet { payload in
                showingScanner = false
                handleQRPayload(payload)
            } onCancel: {
                showingScanner = false
            }
        }
    }

    private var header: some View {
        VStack(spacing: IMV2Space.md) {
            IMV2WorkspaceMark(name: "Gian", size: 56)
            Text("Sign in to Gian")
                .font(.title.bold())
                .foregroundStyle(IMV2Color.label)
            Text("Enter your workspace server and invite code, or scan an enrollment QR code.")
                .font(.subheadline)
                .foregroundStyle(IMV2Color.label2)
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
    }

    private func revokedBanner(_ error: IMV2APIError) -> some View {
        HStack(alignment: .top, spacing: IMV2Space.gap) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(IMV2Color.badge)
                .font(.body)
            VStack(alignment: .leading, spacing: IMV2Space.sm) {
                Text("Device session ended")
                    .font(.subheadline.bold())
                    .foregroundStyle(IMV2Color.label)
                Text(error.userFacingMessage)
                    .font(.footnote)
                    .foregroundStyle(IMV2Color.label2)
            }
            Spacer(minLength: 0)
        }
        .padding(IMV2Space.gap)
        .background(IMV2Color.surface, in: RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
                .stroke(IMV2Color.badge.opacity(0.4), lineWidth: 1)
        )
    }

    private var formCard: some View {
        VStack(alignment: .leading, spacing: IMV2Space.gap) {
            fieldLabel("Server URL")
            TextField("https://im.example.com", text: $serverURLText)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .disabled(isEnrolling)
                .imv2InputField()
                .accessibilityIdentifier("enroll.serverURL")

            fieldLabel("Invite code")
            TextField("Paste invite code", text: $inviteCode)
                .textContentType(.oneTimeCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { submit() }
                .disabled(isEnrolling)
                .imv2InputField()
                .accessibilityIdentifier("enroll.inviteCode")

            fieldLabel("Device name")
            TextField("iPhone", text: $deviceLabel)
                .textInputAutocapitalization(.words)
                .disabled(isEnrolling)
                .imv2InputField()
                .accessibilityIdentifier("enroll.deviceLabel")

            if let displayedError {
                Label(displayedError, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(IMV2Color.badge)
                    .padding(.top, IMV2Space.sm)
            }

            Button(action: submit) {
                HStack(spacing: IMV2Space.md) {
                    if isEnrolling {
                        ProgressView()
                            .tint(IMV2Color.onAccent)
                    }
                    Text(isEnrolling ? "Enrolling…" : "Continue")
                        .font(.body.weight(.semibold))
                }
                .foregroundStyle(IMV2Color.onAccent)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(
                    IMV2Color.accent(for: accent).opacity(canSubmit ? 1 : 0.38),
                    in: RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
            .padding(.top, IMV2Space.sm)
            .accessibilityIdentifier("enroll.submit")
        }
        .padding(IMV2Space.margin)
        .background(IMV2Color.surface, in: RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
                .stroke(IMV2Color.hairline2, lineWidth: 0.5)
        )
    }

    private var qrButton: some View {
        Button {
            localError = nil
            showingScanner = true
        } label: {
            Label("Scan enrollment QR code", systemImage: "qrcode.viewfinder")
                .font(.callout.weight(.semibold))
                .foregroundStyle(IMV2Color.accentText(for: accent))
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(
                    IMV2Color.accentSoft(for: accent),
                    in: RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .disabled(isEnrolling)
        .accessibilityIdentifier("enroll.scanQR")
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(IMV2Color.label2)
    }

    private func handleQRPayload(_ raw: String) {
        guard let parsed = IMV2EnrollmentQRParser.parse(raw) else {
            localError = "That QR code does not contain a valid Gian enrollment payload."
            return
        }
        localError = nil
        if let server = parsed.serverURLString {
            serverURLText = server
        }
        if let code = parsed.inviteCode {
            inviteCode = code
        }
        if canSubmit {
            submit()
        }
    }

    private func submit() {
        guard let url = parsedServerURL else {
            localError = "Enter a valid server URL (for example, https://im.example.com)."
            return
        }
        guard !trimmedInviteCode.isEmpty else {
            localError = "Enter an invite code to enroll this device."
            return
        }
        localError = nil
        Task {
            do {
                try await store.enroll(
                    serverURL: url,
                    inviteCode: trimmedInviteCode,
                    deviceLabel: resolvedDeviceLabel
                )
                await store.refreshAll()
                await store.connectRealtime()
                onEnrolled()
            } catch let error as IMV2APIError {
                localError = error.userFacingMessage
            } catch {
                localError = error.localizedDescription
            }
        }
    }
}

/// Modal wrapper around the reused `QRScannerSheet` with graceful simulator / denied-camera fallback.
private struct IMV2EnrollmentQRScannerSheet: View {
    var onPayload: (String) -> Void
    var onCancel: () -> Void

    @State private var cameraAvailable: Bool?

    var body: some View {
        NavigationStack {
            Group {
                switch cameraAvailable {
                case .some(true):
                    QRScannerSheet(onPayload: onPayload, onCancel: onCancel)
                        .ignoresSafeArea(edges: .bottom)
                case .some(false):
                    ContentUnavailableView(
                        "Camera unavailable",
                        systemImage: "camera.slash",
                        description: Text("Allow camera access in Settings or enter the server URL and invite code manually.")
                    )
                    .background(IMV2Color.background)
                case .none:
                    ProgressView("Preparing camera…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(IMV2Color.background)
                }
            }
            .navigationTitle("Scan QR Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
        }
        .task {
            cameraAvailable = await Self.checkCameraAvailability()
        }
    }

    private static func checkCameraAvailability() async -> Bool {
        guard DataScannerViewController.isSupported else { return false }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return DataScannerViewController.isAvailable
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            return granted && DataScannerViewController.isAvailable
        default:
            return false
        }
    }
}

private extension View {
    func imv2InputField() -> some View {
        font(.body)
            .foregroundStyle(IMV2Color.label)
            .padding(.horizontal, IMV2Space.gap)
            .padding(.vertical, 12)
            .background(
                IMV2Color.surface2,
                in: RoundedRectangle(cornerRadius: IMV2Radius.medium, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: IMV2Radius.medium, style: .continuous)
                    .stroke(IMV2Color.hairline, lineWidth: 0.5)
            )
    }
}

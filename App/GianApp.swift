import SwiftUI
import GianCore

/// Application entry for Gian iOS v2 (pure IM client bound to `IMV2Store`).
///
/// Production composes `IMV2Store` over `KeychainIMV2CredentialStore` and
/// protected `IMV2SQLiteCache`. Bootstrap storage failures render an honest
/// error — no preview or in-memory fallback is ever substituted.
///
/// Legacy Host/Workspace/Changes/AddHost navigation is decoupled from live app
/// startup. Preview fixtures are activated solely by the explicit `-imv2Preview`
/// launch argument for Simulator testing and screenshot capture.
@main
struct GianApp: App {
    @UIApplicationDelegateAdaptor(GianAppDelegate.self) private var appDelegate
    private let liveStore: IMV2Store?
    private let previewConfig: IMV2PreviewLaunchConfig
    private let bootstrapError: GianAppComposition.BootstrapError?

    @MainActor
    init() {
        let preview = IMV2PreviewLaunchConfig.fromProcessArguments()
        self.previewConfig = preview
        if preview.enabled {
            self.liveStore = nil
            self.bootstrapError = nil
            return
        }

        do {
            let cache = try IMV2SQLiteCache.applicationSupport(applicationIdentifier: "dev.gian.ios")
            let store = IMV2Store(
                credentialStore: KeychainIMV2CredentialStore(),
                cache: cache
            )
            self.liveStore = store
            self.bootstrapError = nil
            IMV2PushBridge.shared.attach(store)
        } catch {
            self.liveStore = nil
            self.bootstrapError = .storageUnavailable
        }
    }

    var body: some Scene {
        WindowGroup {
            if previewConfig.enabled {
                IMV2PreviewContainerView(config: previewConfig)
            } else if let liveStore {
                IMV2AppRootView(store: liveStore, previewConfig: previewConfig)
            } else {
                BootstrapFailureView(error: bootstrapError)
            }
        }
    }
}

/// Honest bootstrap failure surface. No fake data, no silent preview, no raw
/// error text, paths or payloads.
struct BootstrapFailureView: View {
    let error: GianAppComposition.BootstrapError?

    var body: some View {
        ContentUnavailableView(
            "Gian can't start",
            systemImage: "exclamationmark.triangle",
            description: Text(failureDescription)
        )
        .background(IMV2Color.background)
    }

    private var failureDescription: String {
        switch error {
        case .storageUnavailable:
            "Local protected storage could not be opened. No data is shown and nothing is stored in memory instead."
        case .clientUnavailable, nil:
            "The client failed to initialize. No cached or preview data is shown instead."
        }
    }
}

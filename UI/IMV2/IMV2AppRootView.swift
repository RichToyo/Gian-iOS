import SwiftUI
import GianCore

/// Root view for Gian iOS v2, bound directly to `IMV2Store`.
/// Routes between `IMV2EnrollmentView` (signedOut / enrolling / revoked)
/// and `IMV2AdaptiveShell` (authenticated).
struct IMV2AppRootView: View {
    let store: IMV2Store
    let previewConfig: IMV2PreviewLaunchConfig

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(IMV2Preferences.appearanceStorageKey) private var storedAppearance: String = IMV2Appearance.system.rawValue
    @AppStorage(IMV2Preferences.accentStorageKey) private var storedAccent: String = IMV2Preferences.defaultAccent.rawValue

    @State private var nav = IMV2NavigationModel()
    @State private var bootstrapped = false

    private var appearance: IMV2Appearance {
        IMV2Appearance(rawValue: storedAppearance) ?? .system
    }

    private var accent: GianAccent {
        GianAccent(rawValue: storedAccent) ?? IMV2Preferences.defaultAccent
    }

    private var pushDirectorySignature: [String] {
        store.conversationsByID.values.map { "\($0.id)|\($0.name)" }.sorted()
            + store.membersByID.values.map { "\($0.id)|\($0.displayName)" }.sorted()
    }

    var body: some View {
        Group {
            if !bootstrapped && !previewConfig.enabled {
                IMV2Color.background
                    .ignoresSafeArea()
                    .overlay {
                        ProgressView()
                            .tint(IMV2Color.accent(for: accent))
                    }
            } else {
                switch store.authState {
                case .signedOut, .enrolling:
                    IMV2EnrollmentView(store: store)
                case .revoked(let error):
                    IMV2EnrollmentView(store: store, revokedError: error)
                case .authenticated:
                    IMV2AdaptiveShell(
                        store: store,
                        nav: nav,
                        initialPreviewScreen: previewConfig.enabled ? previewConfig.screen : nil
                    )
                }
            }
        }
        .preferredColorScheme(appearance.colorScheme)
        .environment(\.gianAccent, accent)
        .task {
            guard !bootstrapped else { return }
            if !previewConfig.enabled {
                await store.bootstrapFromCache()
                bootstrapped = true
                if store.authState.isAuthenticated {
                    await IMV2PushBridge.shared.registerIfAllowed()
                    await store.refreshAll()
                    await store.connectRealtime()
                }
            } else {
                bootstrapped = true
            }
        }
        .onChange(of: store.authState.isAuthenticated) { _, authenticated in
            guard authenticated, !previewConfig.enabled else { return }
            Task { await IMV2PushBridge.shared.registerIfAllowed() }
        }
        // Names for rich notification previews (Notification Service extension).
        .onChange(of: pushDirectorySignature, initial: true) { _, _ in
            guard !previewConfig.enabled else { return }
            IMV2PushBridge.shared.publishDirectory()
        }
        .onChange(of: scenePhase) { _, phase in
            guard !previewConfig.enabled, store.authState.isAuthenticated else { return }
            switch phase {
            case .active:
                Task {
                    await store.refreshAll()
                    await store.connectRealtime()
                }
            case .background:
                Task {
                    await store.disconnectRealtime()
                }
            case .inactive:
                break
            @unknown default:
                break
            }
        }
    }
}

/// Async bootstrapper for `-imv2Preview` launches so all screens render
/// deterministically in Simulator without a live server.
struct IMV2PreviewContainerView: View {
    let config: IMV2PreviewLaunchConfig
    @State private var store: IMV2Store?

    var body: some View {
        Group {
            if let store {
                IMV2AppRootView(store: store, previewConfig: config)
            } else {
                IMV2Color.background.ignoresSafeArea()
            }
        }
        .task {
            guard store == nil else { return }
            let created = await IMV2PreviewFixtures.makeStore(authenticated: config.screen != .enroll, screen: config.screen)
            store = created
            // Simulator routing check without APNs: `-imv2InjectPush '<payload JSON>'`
            // is handled exactly like a notification tap.
            IMV2PushBridge.shared.attach(created)
            if let userInfo = IMV2PreviewLaunchConfig.injectedPushUserInfo() {
                IMV2PushBridge.shared.handleTap(userInfo: userInfo)
            }
        }
    }
}

import SwiftUI
import GianCore

/// iPhone Duo adaptive root shell for Gian iOS v2.
///
/// - Outer cover (466×678pt) & inner landscape (951×669pt): system iOS 27.1
///   right-edge vertical Liquid Glass rail (`TabView` + `Tab(role: .search)`).
/// - Inner portrait (669×951pt): top-left sidebar toggle + glass channel title
///   pill, top-right system status, floating bottom pill tab bar + round Search
///   button, and a slide-over sidebar drawer (`.prominentDetail`).
/// - Zero Dynamic Island / top-center pill chrome.
/// - Fold/unfold preserves active conversation, thread, scroll position, and drafts.
struct IMV2AdaptiveShell: View {
    let store: IMV2Store
    @Bindable var nav: IMV2NavigationModel
    var initialPreviewScreen: IMV2PreviewScreen? = nil

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @SceneStorage("imv2.nav") private var storedNavData: Data?
    @AppStorage(IMV2Preferences.accentStorageKey) private var storedAccent: String = IMV2Preferences.defaultAccent.rawValue
    @AppStorage(IMV2Preferences.appearanceStorageKey) private var storedAppearance: String = IMV2Appearance.system.rawValue

    @State private var windowMetrics = IMV2WindowMetrics()
    @State private var fallbackSize: CGSize = .zero
    @State private var didRestoreInitialState = false
    @State private var searchQuery: String = ""

    private var accent: GianAccent {
        GianAccent(rawValue: storedAccent) ?? IMV2Preferences.defaultAccent
    }

    private var appearance: IMV2Appearance {
        IMV2Appearance(rawValue: storedAppearance) ?? .system
    }

    private var measuredSize: CGSize {
        windowMetrics.size == .zero ? fallbackSize : windowMetrics.size
    }

    private var layout: IMV2LayoutMetrics {
        IMV2LayoutMetrics.resolve(
            windowSize: measuredSize,
            trailingSafeAreaInset: windowMetrics.trailingSafeAreaInset,
            isRegularWidth: horizontalSizeClass == .regular,
            isAccessibilityCategory: dynamicTypeSize.isAccessibilitySize
        )
    }

    private var unreadDMCount: Int {
        store.dms.reduce(0) { $0 + (store.unreadCountByConversation[$1.id] ?? $1.unreadCount) }
    }

    private var unreadActivityCount: Int {
        store.unreadActivityCount
    }

    private var isPreview: Bool { initialPreviewScreen != nil }

    /// Offline previews draw fictional images; live builds download through Gian-IM.
    private var attachmentLoader: any IMV2AttachmentLoading {
        if isPreview { return IMV2PreviewAttachmentLoader() }
        if let credentials = store.authState.credentials {
            return IMV2LiveAttachmentLoader(credentials: credentials)
        }
        return IMV2UnavailableAttachmentLoader()
    }

    var body: some View {
        Group {
            if measuredSize == .zero {
                IMV2Color.background.ignoresSafeArea()
            } else {
                mainTabs
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            IMV2WindowSizeProbe { metrics in
                windowMetrics = metrics
            }
            .allowsHitTesting(false)
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            if windowMetrics.size == .zero, size.width > 0, size.height > 0, fallbackSize != size {
                fallbackSize = size
            }
        }
        .onChange(of: layout.mode) { _, newMode in
            applyModeTransition(newMode)
        }
        .onChange(of: measuredSize) { _, newSize in
            guard newSize.width > 0, newSize.height > 0 else { return }
            if !didRestoreInitialState {
                restoreOrSeedInitialState()
            }
            applyModeTransition(layout.mode)
        }
        .onChange(of: nav.selectedConversationID) { _, newID in
            Task { await store.selectConversation(newID) }
            persistNavSnapshot()
        }
        .onChange(of: nav.activeThreadRootID) { _, rootID in
            if let rootID, let convID = nav.selectedConversationID {
                Task { await store.openThread(conversationID: convID, rootID: rootID) }
            } else {
                store.closeThread()
            }
            persistNavSnapshot()
        }
        .onChange(of: nav.tab) { _, _ in
            persistNavSnapshot()
        }
        .onOpenURL { url in
            if let deepLink = IMV2DeepLink(url: url) {
                nav.openDeepLink(deepLink)
            }
        }
        .sheet(isPresented: $nav.showingComposeSheet) {
            IMV2ComposeSheet(store: store) { conversationID in
                nav.showingComposeSheet = false
                nav.tab = .home
                nav.selectConversation(conversationID, in: layout.mode)
            }
        }
        .fullScreenCover(item: $nav.lightbox) { state in
            IMV2LightboxView(store: store, state: state) {
                nav.lightbox = nil
            }
            .environment(\.imv2AttachmentLoader, attachmentLoader)
            .environment(\.imv2ReferenceDate, isPreview ? IMV2PreviewFixtures.referenceNow : nil)
            .environment(\.gianAccent, accent)
        }
        .sheet(isPresented: $nav.showingHistorySheet) {
            IMV2RecentHistorySheet(
                store: store,
                recentIDs: nav.recentConversationIDs,
                onSelect: { convID in
                    nav.showingHistorySheet = false
                    nav.selectConversation(convID, in: layout.mode)
                }
            )
        }
        .sheet(
            item: Binding(
                get: { nav.showingCompactProfileMemberID.flatMap { store.membersByID[$0] } },
                set: { if $0 == nil { nav.showingCompactProfileMemberID = nil } }
            )
        ) { member in
            NavigationStack {
                IMV2MemberProfileView(
                    store: store,
                    member: member,
                    onStartDM: { dmID in
                        nav.showingCompactProfileMemberID = nil
                        nav.selectConversation(dmID, in: layout.mode)
                    }
                )
            }
            .presentationDetents([.medium, .large])
        }
        .tint(IMV2Color.accent(for: accent))
        .environment(\.gianAccent, accent)
        .environment(\.imv2AttachmentLoader, attachmentLoader)
        .environment(\.imv2ReferenceDate, isPreview ? IMV2PreviewFixtures.referenceNow : nil)
        .environment(\.globalActionsAtBottom, layout.usesVerticalRail)
        .environment(\.titlesLeading, layout.usesLeadingTitles)
        .preferredColorScheme(appearance.colorScheme)
    }

    // MARK: - Root TabView (System Right-Edge Rail on Duo Outer/Landscape, Floating Pill in Inner Portrait)

    private var mainTabs: some View {
        TabView(selection: tabSelection) {
            Tab("Home", systemImage: "house", value: IMV2Tab.home) {
                tabRootContainer(for: .home)
            }

            Tab("DMs", systemImage: "bubble.left.and.bubble.right", value: IMV2Tab.dms) {
                tabRootContainer(for: .dms)
            }
            .badge(unreadDMCount)

            Tab("Activity", systemImage: "bell", value: IMV2Tab.activity) {
                tabRootContainer(for: .activity)
            }
            .badge(unreadActivityCount)

            Tab("You", systemImage: "person.crop.circle", value: IMV2Tab.you) {
                tabRootContainer(for: .you)
            }

            Tab(value: IMV2Tab.search, role: .search) {
                NavigationStack {
                    searchView
                }
            }
        }
        .tabViewStyle(.tabBarOnly)
    }

    /// Tab taps by the user. In inner portrait the lists live in the drawer,
    /// so switching to another list tab opens it; otherwise the conversation
    /// would stay on screen and the tap would look like it did nothing.
    private var tabSelection: Binding<IMV2Tab> {
        Binding(
            get: { nav.tab },
            set: { newTab in
                if newTab != nav.tab, newTab != .search, layout.mode == .regularPortraitHorizontal {
                    nav.columnVisibility = .all
                }
                nav.tab = newTab
            }
        )
    }

    private var searchView: some View {
        IMV2SearchView(
            store: store,
            query: $searchQuery,
            recentIDs: nav.recentConversationIDs,
            onSelectConversation: { convID in
                nav.tab = .home
                nav.showingLater = false
                nav.selectConversation(convID, in: layout.mode)
            },
            onSelectMessage: { message in
                nav.tab = .home
                nav.showingLater = false
                nav.openMessage(
                    conversationID: message.conversationID,
                    messageID: message.id,
                    rootID: message.rootID,
                    in: layout.mode
                )
            }
        )
    }

    @ViewBuilder
    private func tabRootContainer(for tab: IMV2Tab) -> some View {
        switch layout.mode {
        case .compactRail:
            compactStack(for: tab)
        case .regularLandscapeRail, .regularPortraitHorizontal:
            regularSplit(for: tab)
        }
    }

    // MARK: - Compact Layout (Outer Cover 466×678pt)

    /// The folded stack is derived from the navigation model, so fold/unfold
    /// rebuilds it exactly: Home's Later list (when open), then the
    /// conversation, then its thread.
    private func compactPath(for tab: IMV2Tab) -> Binding<[IMV2CompactRoute]> {
        Binding(
            get: { IMV2CompactPath.routes(nav: nav, tab: tab) },
            set: { newPath in IMV2CompactPath.apply(newPath, to: nav, tab: tab) }
        )
    }

    private func compactStack(for tab: IMV2Tab) -> some View {
        NavigationStack(path: compactPath(for: tab)) {
            sidebarFeedContent(for: tab, isSidebar: false, isNarrowHeader: false)
                .navigationDestination(for: IMV2CompactRoute.self) { route in
                    switch route {
                    case .later:
                        IMV2LaterView(store: store, nav: nav, layoutMode: layout.mode)
                    case .conversation(let convID):
                        IMV2ConversationView(
                            store: store,
                            nav: nav,
                            conversationID: convID,
                            layoutMode: layout.mode
                        )
                    case .thread(let convID, let rootID):
                        IMV2ThreadView(
                            store: store,
                            nav: nav,
                            conversationID: convID,
                            rootID: rootID,
                            isDockedInspector: false
                        )
                    }
                }
        }
    }

    // MARK: - Regular Layout (Inner Landscape 2/3-Column & Inner Portrait Slide-Over Drawer)

    private var panePresentation: IMV2PanePresentation {
        layout.panePresentation(for: nav.topPane, sidebarVisible: nav.isSidebarVisible)
    }

    private var isDockedPaneActive: Bool {
        panePresentation == .dockedInspector && nav.topPane != nil
    }

    private var detailReplacePath: Binding<[IMV2DetailRoute]> {
        Binding(
            get: {
                guard panePresentation == .replaceDetail,
                      let convID = nav.selectedConversationID,
                      let topPane = nav.topPane else { return [] }
                switch topPane {
                case .thread(let rootID):
                    return [.thread(conversationID: convID, rootID: rootID)]
                case .memberProfile(let memberID):
                    return [.memberProfile(memberID)]
                }
            },
            set: { newPath in
                if newPath.isEmpty {
                    nav.closeAllPanes()
                }
            }
        )
    }

    private var isNarrowThreeColumnSidebar: Bool {
        layout.mode == .regularLandscapeRail && isDockedPaneActive && nav.isSidebarVisible
    }

    @ViewBuilder
    private func regularSplit(for tab: IMV2Tab) -> some View {
        let split = NavigationSplitView(columnVisibility: $nav.columnVisibility) {
            sidebarFeedContent(
                for: tab,
                isSidebar: true,
                isNarrowHeader: isNarrowThreeColumnSidebar
            )
            .navigationSplitViewColumnWidth(
                min: layout.sidebarMin,
                ideal: isNarrowThreeColumnSidebar ? layout.sidebarMin : layout.sidebarIdeal,
                max: isNarrowThreeColumnSidebar ? 260 : layout.sidebarMax
            )
        } detail: {
            HStack(spacing: 0) {
                NavigationStack(path: detailReplacePath) {
                    detailConversationSurface
                        .navigationDestination(for: IMV2DetailRoute.self) { route in
                            switch route {
                            case .thread(let convID, let rootID):
                                IMV2ThreadView(
                                    store: store,
                                    nav: nav,
                                    conversationID: convID,
                                    rootID: rootID,
                                    isDockedInspector: false
                                )
                            case .memberProfile(let memberID):
                                if let member = store.membersByID[memberID] {
                                    IMV2MemberProfileView(
                                        store: store,
                                        member: member,
                                        onStartDM: { dmID in
                                            nav.closeAllPanes()
                                            nav.selectConversation(dmID, in: layout.mode)
                                        }
                                    )
                                }
                            }
                        }
                }
                .frame(minWidth: layout.conversationMin, maxWidth: .infinity, maxHeight: .infinity)

                if isDockedPaneActive {
                    Rectangle()
                        .fill(IMV2Color.hairline)
                        .frame(width: 0.5)
                        .ignoresSafeArea(edges: .vertical)

                    dockedInspectorContent
                        .frame(width: layout.paneMin)
                        .frame(maxHeight: .infinity)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .background(IMV2Color.background)
        }

        if layout.mode == .regularLandscapeRail {
            split.navigationSplitViewStyle(.balanced)
        } else {
            // Inner portrait (669×951pt): sidebar slides over the conversation as a drawer.
            split.navigationSplitViewStyle(.prominentDetail)
        }
    }

    @ViewBuilder
    private var detailConversationSurface: some View {
        if let convID = nav.selectedConversationID ?? defaultConversationID {
            IMV2ConversationView(
                store: store,
                nav: nav,
                conversationID: convID,
                layoutMode: layout.mode
            )
        } else {
            ContentUnavailableView(
                "Select a conversation",
                systemImage: "bubble.left.and.bubble.right",
                description: Text("Choose a channel or direct message to start chatting.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(IMV2Color.background)
        }
    }

    @ViewBuilder
    private var dockedInspectorContent: some View {
        if let topPane = nav.topPane {
            switch topPane {
            case .thread(let rootID):
                if let convID = nav.selectedConversationID ?? defaultConversationID {
                    IMV2ThreadView(
                        store: store,
                        nav: nav,
                        conversationID: convID,
                        rootID: rootID,
                        isDockedInspector: true
                    )
                }
            case .memberProfile(let memberID):
                if let member = store.membersByID[memberID] {
                    NavigationStack {
                        IMV2MemberProfileView(
                            store: store,
                            member: member,
                            onStartDM: { dmID in
                                nav.closeAllPanes()
                                nav.selectConversation(dmID, in: layout.mode)
                            }
                        )
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Close", systemImage: "xmark") {
                                    nav.popPane()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func sidebarFeedContent(for tab: IMV2Tab, isSidebar: Bool, isNarrowHeader: Bool) -> some View {
        switch tab {
        case .home:
            if isSidebar && nav.showingLater {
                IMV2LaterView(store: store, nav: nav, layoutMode: layout.mode, showsBackToHome: true)
            } else {
                IMV2HomeView(
                    store: store,
                    nav: nav,
                    isSidebar: isSidebar,
                    isNarrowHeader: isNarrowHeader,
                    layoutMode: layout.mode
                )
            }
        case .dms:
            IMV2DMsView(store: store, nav: nav, isSidebar: isSidebar, layoutMode: layout.mode)
        case .activity:
            IMV2ActivityView(store: store, nav: nav, layoutMode: layout.mode)
        case .you:
            IMV2YouView(store: store)
        case .search:
            searchView
        }
    }

    // MARK: - Helpers & State Continuity

    private var defaultConversationID: String? {
        store.channels.first(where: { $0.name == "release" })?.id
            ?? store.channels.first?.id
            ?? store.dms.first?.id
    }

    private func applyModeTransition(_ newMode: IMV2ShellMode) {
        nav.handleModeTransition(to: newMode, defaultConversationID: defaultConversationID)
        // Preview screen override for portrait sidebar drawer screenshot.
        if let screen = initialPreviewScreen, newMode == .regularPortraitHorizontal,
           [.drawer, .dms, .activity, .later, .you].contains(screen) {
            nav.columnVisibility = .all
        }
    }

    private func restoreOrSeedInitialState() {
        didRestoreInitialState = true
        if let screen = initialPreviewScreen {
            applyPreviewScreen(screen)
            return
        }
        if let data = storedNavData {
            nav.restoreSnapshotData(data)
        }
    }

    private func applyPreviewScreen(_ screen: IMV2PreviewScreen) {
        switch screen {
        case .enroll:
            break
        case .home:
            nav.tab = .home
            if layout.mode != .compactRail {
                nav.selectedConversationID = IMV2PreviewFixtures.releaseChannelID
            } else {
                nav.selectedConversationID = nil
            }
            nav.closeAllPanes()
        case .dms:
            nav.tab = .dms
            nav.selectedConversationID = layout.mode == .compactRail ? nil : IMV2PreviewFixtures.dmDevBotID
            nav.closeAllPanes()
        case .activity:
            nav.tab = .activity
            nav.selectedConversationID = layout.mode == .compactRail ? nil : IMV2PreviewFixtures.buildChannelID
            nav.closeAllPanes()
        case .later:
            nav.tab = .home
            nav.showingLater = true
            nav.selectedConversationID = layout.mode == .compactRail ? nil : IMV2PreviewFixtures.releaseChannelID
            nav.closeAllPanes()
        case .you:
            nav.tab = .you
            nav.selectedConversationID = layout.mode == .compactRail ? nil : IMV2PreviewFixtures.generalChannelID
            nav.closeAllPanes()
        case .search:
            nav.tab = .search
            searchQuery = "rel"
        case .lightbox:
            nav.tab = .home
            nav.selectedConversationID = IMV2PreviewFixtures.releaseChannelID
            nav.closeAllPanes()
            nav.lightbox = IMV2LightboxState(
                conversationID: IMV2PreviewFixtures.releaseChannelID,
                messageID: IMV2PreviewFixtures.releaseThreadRootID,
                index: 0
            )
        case .mention:
            nav.tab = .home
            nav.selectedConversationID = IMV2PreviewFixtures.generalChannelID
            nav.closeAllPanes()
            // The "@" draft is seeded by IMV2PreviewFixtures.makeStore(screen:).
        case .channel:
            nav.tab = .home
            nav.selectedConversationID = IMV2PreviewFixtures.releaseChannelID
            nav.closeAllPanes()
        case .dm:
            nav.tab = .home
            nav.selectedConversationID = IMV2PreviewFixtures.dmDevBotID
            nav.closeAllPanes()
        case .thread:
            nav.tab = .home
            nav.openThread(
                conversationID: IMV2PreviewFixtures.releaseChannelID,
                rootID: IMV2PreviewFixtures.releaseThreadRootID
            )
        case .drawer:
            nav.tab = .home
            nav.selectedConversationID = IMV2PreviewFixtures.releaseChannelID
            nav.closeAllPanes()
            nav.columnVisibility = .all
        }
    }

    private func persistNavSnapshot() {
        guard initialPreviewScreen == nil else { return }
        storedNavData = nav.encodeSnapshotData()
    }
}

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
        store.mentionMessages.count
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
        .sheet(isPresented: $nav.showingPersonalSheet) {
            IMV2PersonalSheet(
                store: store,
                appearance: Binding(
                    get: { appearance },
                    set: { storedAppearance = $0.rawValue }
                ),
                accent: Binding(
                    get: { accent },
                    set: { storedAccent = $0.rawValue }
                )
            )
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
        .environment(\.globalActionsAtBottom, layout.usesVerticalRail)
        .environment(\.titlesLeading, layout.usesLeadingTitles)
        .preferredColorScheme(appearance.colorScheme)
    }

    // MARK: - Root TabView (System Right-Edge Rail on Duo Outer/Landscape, Floating Pill in Inner Portrait)

    private var mainTabs: some View {
        TabView(selection: $nav.tab) {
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

            Tab("Later", systemImage: "bookmark", value: IMV2Tab.later) {
                tabRootContainer(for: .later)
            }

            Tab(value: IMV2Tab.search, role: .search) {
                NavigationStack {
                    IMV2SearchView(
                        store: store,
                        query: $searchQuery,
                        onSelectConversation: { convID in
                            nav.tab = .home
                            nav.selectConversation(convID, in: layout.mode)
                        },
                        onSelectMessage: { message in
                            nav.tab = .home
                            if let rootID = message.rootID, !rootID.isEmpty {
                                nav.openThread(conversationID: message.conversationID, rootID: rootID)
                                nav.setScrollAnchor(message.id, for: .thread(conversationID: message.conversationID, rootID: rootID))
                            } else {
                                nav.selectConversation(message.conversationID, in: layout.mode)
                                nav.setScrollAnchor(message.id, for: .conversation(message.conversationID))
                            }
                        }
                    )
                }
            }
        }
        .tabViewStyle(.tabBarOnly)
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

    private var compactPath: Binding<[IMV2CompactRoute]> {
        Binding(
            get: {
                guard let convID = nav.selectedConversationID else { return [] }
                if let rootID = nav.activeThreadRootID {
                    return [.conversation(convID), .thread(conversationID: convID, rootID: rootID)]
                }
                return [.conversation(convID)]
            },
            set: { newPath in
                if newPath.isEmpty {
                    nav.returnHomeCompact()
                } else if newPath.count == 1, case .conversation(let convID) = newPath[0] {
                    nav.selectedConversationID = convID
                    nav.closeAllPanes()
                }
            }
        )
    }

    private func compactStack(for tab: IMV2Tab) -> some View {
        NavigationStack(path: compactPath) {
            sidebarFeedContent(for: tab, isSidebar: false, isNarrowHeader: false)
                .navigationDestination(for: IMV2CompactRoute.self) { route in
                    switch route {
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
            IMV2HomeView(
                store: store,
                nav: nav,
                isSidebar: isSidebar,
                isNarrowHeader: isNarrowHeader,
                layoutMode: layout.mode
            )
        case .dms:
            IMV2DMsView(store: store, nav: nav, isSidebar: isSidebar, layoutMode: layout.mode)
        case .activity:
            IMV2ActivityView(store: store, nav: nav, layoutMode: layout.mode)
        case .later:
            IMV2LaterView(store: store, nav: nav, layoutMode: layout.mode)
        case .search:
            IMV2SearchView(
                store: store,
                query: $searchQuery,
                onSelectConversation: { convID in
                    nav.tab = .home
                    nav.selectConversation(convID, in: layout.mode)
                },
                onSelectMessage: { message in
                    nav.tab = .home
                    nav.selectConversation(message.conversationID, in: layout.mode)
                }
            )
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
        if initialPreviewScreen == .drawer, newMode == .regularPortraitHorizontal {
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
            nav.tab = .later
            nav.selectedConversationID = layout.mode == .compactRail ? nil : IMV2PreviewFixtures.releaseChannelID
            nav.closeAllPanes()
        case .search:
            nav.tab = .search
            searchQuery = "rel"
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

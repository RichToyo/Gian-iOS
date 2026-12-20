import SwiftUI
import UIKit
import GianCore

// MARK: - Navigation Value Types

/// Home · DMs · Activity · You, plus the Search circle. Later (saved items)
/// opens from Home's Later card.
enum IMV2Tab: String, CaseIterable, Hashable, Codable, Sendable {
    case home
    case dms
    case activity
    case you
    case search
}

enum IMV2Pane: Hashable, Codable, Sendable {
    case thread(rootID: String)
    case memberProfile(memberID: String)
}

enum IMV2SidebarPreference: String, Codable, Sendable {
    case auto
    case shown
    case hidden
}

enum IMV2ScrollSurface: Hashable, Codable, Sendable {
    case conversation(String)
    case thread(conversationID: String, rootID: String)
}

enum IMV2FocusTarget: Hashable, Codable, Sendable {
    case composer(conversationID: String, rootID: String?)
    case search
}

enum IMV2CompactRoute: Hashable, Sendable {
    case later
    case threads
    case conversation(String)
    case thread(conversationID: String, rootID: String)
}

enum IMV2DetailRoute: Hashable, Sendable {
    case thread(conversationID: String, rootID: String)
    case memberProfile(String)
}

// MARK: - Layout Mode & Thresholds (duo/SPEC.md §4 & §11)

enum IMV2ShellMode: Equatable, Sendable {
    /// Outer cover (466×678pt) or standard iPhone compact width.
    case compactRail
    /// Unfolded inner landscape (951×669pt): docked sidebar + right-edge vertical rail.
    case regularLandscapeRail
    /// Unfolded inner portrait (669×951pt): full-width conversation + slide-over drawer + horizontal bars.
    case regularPortraitHorizontal
}

enum IMV2PanePresentation: Equatable, Sendable {
    case none
    /// Unfolded (both orientations): a full-width page pushed inside the
    /// detail `NavigationStack`, with a Back button. Never a docked sidebar.
    case replaceDetail
    case compactPush
    case compactSheet
}

struct IMV2LayoutMetrics: Equatable, Sendable {
    let mode: IMV2ShellMode
    let effectiveWidth: CGFloat
    let sidebarMin: CGFloat
    let sidebarIdeal: CGFloat
    let sidebarMax: CGFloat
    let conversationMin: CGFloat
    let paneMin: CGFloat
    let paneIdeal: CGFloat
    let paneMax: CGFloat

    /// Threshold for 3 simultaneous columns (sidebar + conversation + docked pane).
    var threeColumnThreshold: CGFloat { sidebarMin + conversationMin + paneMin }
    /// Threshold for 2 columns without docked sidebar (conversation + docked pane).
    var twoColumnPaneThreshold: CGFloat { conversationMin + paneMin }

    var canDockThreeColumns: Bool {
        mode == .regularLandscapeRail && effectiveWidth >= threeColumnThreshold
    }

    var canDockConversationAndPane: Bool {
        switch mode {
        case .compactRail:
            return false
        case .regularLandscapeRail:
            return effectiveWidth >= threeColumnThreshold
        case .regularPortraitHorizontal:
            return effectiveWidth >= twoColumnPaneThreshold
        }
    }

    var usesVerticalRail: Bool {
        mode == .compactRail || mode == .regularLandscapeRail
    }

    var usesLeadingTitles: Bool {
        mode == .regularLandscapeRail || mode == .regularPortraitHorizontal
    }

    /// Threads and profiles: pushed on the folded display (profiles as a sheet);
    /// on the unfolded display always a full-width page in the detail stack,
    /// whatever the width (physical-Duo feedback: the docked 290 pt pane was too narrow).
    func panePresentation(for topPane: IMV2Pane?, sidebarVisible: Bool) -> IMV2PanePresentation {
        guard let topPane else { return .none }
        switch mode {
        case .compactRail:
            switch topPane {
            case .thread: return .compactPush
            case .memberProfile: return .compactSheet
            }
        case .regularLandscapeRail, .regularPortraitHorizontal:
            return .replaceDetail
        }
    }

    /// Resolves Duo layout geometry solely from window dimensions, size class,
    /// trailing safe-area inset (rail), and Dynamic Type — never device names.
    static func resolve(
        windowSize: CGSize,
        trailingSafeAreaInset: CGFloat = 0,
        isRegularWidth: Bool,
        isAccessibilityCategory: Bool = false
    ) -> IMV2LayoutMetrics {
        let mode: IMV2ShellMode
        if !isRegularWidth {
            mode = .compactRail
        } else if windowSize.width > windowSize.height {
            mode = .regularLandscapeRail
        } else {
            mode = .regularPortraitHorizontal
        }

        // Measured rail width on Duo is ~84pt; derive from trailing inset when available.
        let railAllowance: CGFloat
        switch mode {
        case .compactRail, .regularLandscapeRail:
            railAllowance = trailingSafeAreaInset > 20 ? trailingSafeAreaInset : 84
        case .regularPortraitHorizontal:
            railAllowance = 0
        }
        let effectiveW = max(0, windowSize.width - railAllowance)

        if isAccessibilityCategory {
            // AX1+ scaled minimums (duo/SPEC.md §11): T3 = 1080, TP = 780.
            return IMV2LayoutMetrics(
                mode: mode,
                effectiveWidth: effectiveW,
                sidebarMin: 300,
                sidebarIdeal: 340,
                sidebarMax: 400,
                conversationMin: 420,
                paneMin: 360,
                paneIdeal: 360,
                paneMax: 420
            )
        }
        // Default Dynamic Type minimums (duo/SPEC.md §4.1): T3 = 860, TP = 620.
        return IMV2LayoutMetrics(
            mode: mode,
            effectiveWidth: effectiveW,
            sidebarMin: 240,
            sidebarIdeal: 320,
            sidebarMax: 400,
            conversationMin: 330,
            paneMin: 290,
            paneIdeal: 320,
            paneMax: 380
        )
    }
}

// MARK: - Deep Link Parsing

struct IMV2DeepLink: Equatable, Sendable {
    var conversationID: String
    var rootID: String?
    var messageID: String?

    /// Parses `gian://im/c/<conversation_id>?root=<root_id>&m=<message_id>`.
    init?(url: URL) {
        guard url.scheme?.lowercased() == "gian",
              url.host?.lowercased() == "im" else { return nil }
        let components = url.pathComponents.filter { $0 != "/" }
        guard components.count >= 2, components[0] == "c", !components[1].isEmpty else {
            return nil
        }
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let root = queryItems.first(where: { $0.name == "root" })?.value
        let msg = queryItems.first(where: { $0.name == "m" })?.value
        self.conversationID = components[1]
        self.rootID = root?.isEmpty == true ? nil : root
        self.messageID = msg?.isEmpty == true ? nil : msg
    }
}

/// What `IMV2Store` should have selected and loaded.
struct IMV2StoreTarget: Hashable, Sendable {
    var conversationID: String?
    var rootID: String?
}

// MARK: - Single Source of Truth Navigation Model (Survives Fold/Unfold)

@MainActor
@Observable
final class IMV2NavigationModel {
    struct Snapshot: Codable, Equatable, Sendable {
        var tab: IMV2Tab
        var selectedConversationID: String?
        var paneStack: [IMV2Pane]
        var sidebarPreference: IMV2SidebarPreference
        var scrollAnchors: [String: String]
        var focusTarget: IMV2FocusTarget?
    }

    var tab: IMV2Tab = .home
    var selectedConversationID: String?
    var paneStack: [IMV2Pane] = []
    var sidebarPreference: IMV2SidebarPreference = .auto
    var columnVisibility: NavigationSplitViewVisibility = .detailOnly
    var scrollAnchorBySurface: [IMV2ScrollSurface: String] = [:]
    var focusTarget: IMV2FocusTarget?

    /// Home's Later list is open (pushed on the folded display, in the sidebar when unfolded).
    var showingLater: Bool = false {
        didSet { if showingLater { showingThreads = false } }
    }
    /// Home's Threads list is open (like Later).
    var showingThreads: Bool = false {
        didSet { if showingThreads { showingLater = false } }
    }
    /// A message being edited; survives fold/unfold with the composer that owns it.
    var editing: IMV2EditingState?
    /// Threads whose composer has "Also send to #channel" ticked.
    var alsoSendRootIDs: Set<String> = []
    /// A message to flash once when its conversation opens (from Search, Activity, Later).
    var highlightedMessageID: String?

    /// Transient UI state (closed on fold/unfold/rotation per duo/SPEC.md §8).
    var showingComposeSheet: Bool = false
    var showingHistorySheet: Bool = false
    var showingCompactProfileMemberID: String?
    var lightbox: IMV2LightboxState?
    var recentConversationIDs: [String] = []

    /// Tracks the last applied layout mode to manage sidebar transitions cleanly.
    private(set) var activeMode: IMV2ShellMode?

    var topPane: IMV2Pane? { paneStack.last }

    var activeThreadRootID: String? {
        for pane in paneStack.reversed() {
            if case .thread(let rootID) = pane { return rootID }
        }
        return nil
    }

    var isSidebarVisible: Bool {
        columnVisibility != .detailOnly
    }

    // MARK: - Mutations

    func selectConversation(_ conversationID: String?, in mode: IMV2ShellMode? = nil) {
        let changed = selectedConversationID != conversationID
        selectedConversationID = conversationID
        if changed {
            paneStack.removeAll()
            showingCompactProfileMemberID = nil
            if editing?.conversationID != conversationID {
                editing = nil
            }
        }
        if let conversationID {
            recordRecent(conversationID)
        }
        // In inner portrait drawer mode, picking a row closes the overlay drawer.
        if (mode ?? activeMode) == .regularPortraitHorizontal {
            columnVisibility = .detailOnly
        }
    }

    /// The conversation and thread the store should have loaded, observed as
    /// one value so a jump into another conversation's thread is one change.
    var storeTarget: IMV2StoreTarget {
        IMV2StoreTarget(conversationID: selectedConversationID, rootID: selectedConversationID == nil ? nil : activeThreadRootID)
    }

    func openThread(conversationID: String, rootID: String) {
        selectedConversationID = conversationID
        recordRecent(conversationID)
        paneStack = [.thread(rootID: rootID)]
        showingCompactProfileMemberID = nil
        if let editing, editing.conversationID != conversationID || (editing.rootID != nil && editing.rootID != rootID) {
            self.editing = nil
        }
        if activeMode == .regularPortraitHorizontal {
            columnVisibility = .detailOnly
        }
    }

    /// Opens a message from Search, Activity or Later: its thread when it is a
    /// reply, otherwise its conversation scrolled to it with a brief highlight.
    func openMessage(conversationID: String, messageID: String, rootID: String?, in mode: IMV2ShellMode) {
        if let rootID, !rootID.isEmpty {
            openThread(conversationID: conversationID, rootID: rootID)
            setScrollAnchor(messageID, for: .thread(conversationID: conversationID, rootID: rootID))
        } else {
            selectConversation(conversationID, in: mode)
            setScrollAnchor(messageID, for: .conversation(conversationID))
            highlightedMessageID = messageID
        }
    }

    func openMemberProfile(_ memberID: String, in mode: IMV2ShellMode) {
        if mode == .compactRail {
            showingCompactProfileMemberID = memberID
        } else {
            if let idx = paneStack.firstIndex(of: .memberProfile(memberID: memberID)) {
                paneStack.removeSubrange((idx + 1)...)
            } else {
                if paneStack.count >= 3 { paneStack.removeFirst() }
                paneStack.append(.memberProfile(memberID: memberID))
            }
        }
    }

    /// Mirrors the detail stack after the system popped (Back, swipe): keeps the
    /// first `count` panes.
    func truncatePanes(to count: Int) {
        guard count < paneStack.count else { return }
        while paneStack.count > max(0, count) {
            popPane()
        }
    }

    /// A tapped push notification: its thread, or its conversation.
    func openPushRoute(_ route: IMV2PushRoute, in mode: IMV2ShellMode) {
        tab = .home
        showingLater = false
        showingThreads = false
        if let rootID = route.rootID, !rootID.isEmpty {
            openThread(conversationID: route.conversationID, rootID: rootID)
            if let messageID = route.messageID, messageID != rootID {
                setScrollAnchor(messageID, for: .thread(conversationID: route.conversationID, rootID: rootID))
            }
        } else {
            selectConversation(route.conversationID, in: mode)
            if let messageID = route.messageID {
                setScrollAnchor(messageID, for: .conversation(route.conversationID))
                highlightedMessageID = messageID
            }
        }
    }

    func popPane() {
        if !paneStack.isEmpty {
            paneStack.removeLast()
        }
        showingCompactProfileMemberID = nil
    }

    func closeAllPanes() {
        paneStack.removeAll()
        showingCompactProfileMemberID = nil
    }

    func returnHomeCompact() {
        selectedConversationID = nil
        paneStack.removeAll()
        showingCompactProfileMemberID = nil
    }

    func toggleSidebar(in mode: IMV2ShellMode) {
        if columnVisibility == .detailOnly {
            columnVisibility = .all
            if mode == .regularLandscapeRail {
                sidebarPreference = .shown
            }
        } else {
            columnVisibility = .detailOnly
            if mode == .regularLandscapeRail {
                sidebarPreference = .hidden
            }
        }
    }

    func setScrollAnchor(_ messageID: String?, for surface: IMV2ScrollSurface) {
        if let messageID, !messageID.isEmpty {
            scrollAnchorBySurface[surface] = messageID
        } else {
            scrollAnchorBySurface.removeValue(forKey: surface)
        }
    }

    func scrollAnchor(for surface: IMV2ScrollSurface) -> String? {
        scrollAnchorBySurface[surface]
    }

    /// Re-projects transient UI and sidebar visibility when folding, unfolding, or rotating.
    /// Never discards `selectedConversationID`, `paneStack`, `scrollAnchorBySurface`, or `focusTarget`.
    func handleModeTransition(to newMode: IMV2ShellMode, defaultConversationID: String?) {
        let previous = activeMode
        guard previous != newMode else { return }
        activeMode = newMode

        // Close transient menus/sheets on geometry transitions (SPEC §8).
        showingHistorySheet = false
        if previous != nil {
            lightbox = nil
        }
        if newMode != .compactRail {
            showingCompactProfileMemberID = nil
        }

        // Ensure an active conversation is selected when unfolding into regular split view.
        if newMode != .compactRail, selectedConversationID == nil, let fallback = defaultConversationID {
            selectedConversationID = fallback
        }

        // Fold/unfold resets manual sidebar override per SPEC §4.3.
        if previous == .compactRail || newMode == .compactRail {
            sidebarPreference = .auto
        }

        switch newMode {
        case .compactRail:
            columnVisibility = .detailOnly
        case .regularLandscapeRail:
            switch sidebarPreference {
            case .auto, .shown:
                columnVisibility = .all
            case .hidden:
                columnVisibility = .detailOnly
            }
        case .regularPortraitHorizontal:
            // Portrait always starts full-width with drawer hidden; user toggles drawer explicitly.
            columnVisibility = .detailOnly
        }
    }

    func openDeepLink(_ link: IMV2DeepLink) {
        tab = .home
        selectedConversationID = link.conversationID
        recordRecent(link.conversationID)
        if let rootID = link.rootID, !rootID.isEmpty {
            paneStack = [.thread(rootID: rootID)]
            if let messageID = link.messageID {
                setScrollAnchor(messageID, for: .thread(conversationID: link.conversationID, rootID: rootID))
            }
        } else {
            paneStack.removeAll()
            if let messageID = link.messageID {
                setScrollAnchor(messageID, for: .conversation(link.conversationID))
            }
        }
    }

    // MARK: - Scene Persistence Snapshot

    func makeSnapshot() -> Snapshot {
        var encodedAnchors: [String: String] = [:]
        for (surface, msgID) in scrollAnchorBySurface {
            switch surface {
            case .conversation(let cid):
                encodedAnchors["c:\(cid)"] = msgID
            case .thread(let cid, let rootID):
                encodedAnchors["t:\(cid):\(rootID)"] = msgID
            }
        }
        return Snapshot(
            tab: tab,
            selectedConversationID: selectedConversationID,
            paneStack: paneStack,
            sidebarPreference: sidebarPreference,
            scrollAnchors: encodedAnchors,
            focusTarget: focusTarget
        )
    }

    func restore(from snapshot: Snapshot) {
        tab = snapshot.tab
        selectedConversationID = snapshot.selectedConversationID
        paneStack = snapshot.paneStack
        sidebarPreference = snapshot.sidebarPreference
        focusTarget = snapshot.focusTarget
        var restored: [IMV2ScrollSurface: String] = [:]
        for (key, msgID) in snapshot.scrollAnchors {
            if key.hasPrefix("c:") {
                restored[.conversation(String(key.dropFirst(2)))] = msgID
            } else if key.hasPrefix("t:") {
                let parts = key.dropFirst(2).split(separator: ":", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    restored[.thread(conversationID: parts[0], rootID: parts[1])] = msgID
                }
            }
        }
        scrollAnchorBySurface = restored
    }

    func encodeSnapshotData() -> Data? {
        try? JSONEncoder().encode(makeSnapshot())
    }

    func restoreSnapshotData(_ data: Data) {
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        restore(from: snapshot)
    }

    private func recordRecent(_ conversationID: String) {
        recentConversationIDs.removeAll { $0 == conversationID }
        recentConversationIDs.insert(conversationID, at: 0)
        if recentConversationIDs.count > 12 {
            recentConversationIDs = Array(recentConversationIDs.prefix(12))
        }
    }
}

// MARK: - Folded Navigation Path

/// Maps the navigation model to the folded display's stack and back.
enum IMV2CompactPath {
    @MainActor
    static func routes(nav: IMV2NavigationModel, tab: IMV2Tab) -> [IMV2CompactRoute] {
        var path: [IMV2CompactRoute] = []
        if tab == .home && nav.showingLater {
            path.append(.later)
        } else if tab == .home && nav.showingThreads {
            path.append(.threads)
        }
        guard let convID = nav.selectedConversationID else { return path }
        path.append(.conversation(convID))
        if let rootID = nav.activeThreadRootID {
            path.append(.thread(conversationID: convID, rootID: rootID))
        }
        return path
    }

    /// Applies a path the system changed (Back, swipe back).
    @MainActor
    static func apply(_ newPath: [IMV2CompactRoute], to nav: IMV2NavigationModel, tab: IMV2Tab) {
        let startsWithLater = newPath.first == .later
        let startsWithThreads = newPath.first == .threads
        if tab == .home {
            nav.showingLater = startsWithLater
            nav.showingThreads = startsWithThreads
        }
        let rest = (startsWithLater || startsWithThreads) ? Array(newPath.dropFirst()) : newPath
        if rest.isEmpty {
            nav.returnHomeCompact()
        } else if rest.count == 1, case .conversation(let convID) = rest[0] {
            nav.selectedConversationID = convID
            nav.closeAllPanes()
        }
    }
}

// MARK: - Unfolded Detail Path

/// Maps the pane stack to the unfolded detail `NavigationStack`: every pane
/// is a full-width page above the conversation.
enum IMV2DetailPath {
    static func routes(for paneStack: [IMV2Pane], conversationID: String) -> [IMV2DetailRoute] {
        paneStack.map { pane in
            switch pane {
            case .thread(let rootID): .thread(conversationID: conversationID, rootID: rootID)
            case .memberProfile(let memberID): .memberProfile(memberID)
            }
        }
    }
}

// MARK: - Window Bounds Probe (Keyboard-Independent Geometry)

/// Reports window bounds and trailing safe-area inset independently of the
/// software keyboard, preventing layout flips while typing.
struct IMV2WindowMetrics: Equatable, Sendable {
    var size: CGSize = .zero
    var trailingSafeAreaInset: CGFloat = 0
}

struct IMV2WindowSizeProbe: UIViewRepresentable {
    let onChange: (IMV2WindowMetrics) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.onChange = onChange
    }

    final class ProbeView: UIView {
        var onChange: (IMV2WindowMetrics) -> Void = { _ in }
        private var lastReported = IMV2WindowMetrics()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        private func report() {
            guard let window else { return }
            let size = window.bounds.size
            guard size.width > 0, size.height > 0 else { return }
            let metrics = IMV2WindowMetrics(
                size: size,
                trailingSafeAreaInset: window.safeAreaInsets.right
            )
            guard metrics != lastReported else { return }
            lastReported = metrics
            DispatchQueue.main.async { [weak self] in
                self?.onChange(metrics)
            }
        }
    }
}

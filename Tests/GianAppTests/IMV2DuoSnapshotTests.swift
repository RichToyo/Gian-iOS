import SwiftUI
import UIKit
import XCTest
import GianCore
@testable import Gian

/// Renders `IMV2AdaptiveShell` directly inside a live `UIWindow` on the `iPhone Duo`
/// simulator at exact inner display dimensions:
/// - Inner portrait: 669×951 pt (2007×2853 px @3x, regular width, horizontal bars + drawer)
/// - Inner landscape: 951×669 pt (2853×2007 px @3x, regular width, 2-col & 3-col split)
///
/// When `IMV2_SNAPSHOT_OUT` is set in the environment, writes PNGs for visual inspection.
@MainActor
final class IMV2DuoSnapshotTests: XCTestCase {

    private typealias Spec = (name: String, size: CGSize, screen: IMV2PreviewScreen, style: UIUserInterfaceStyle)

    private static let portrait = CGSize(width: 669, height: 951)
    private static let landscape = CGSize(width: 951, height: 669)

    func testRenderInnerPortraitAndLandscapeLightAndDark() async throws {
        let specs: [Spec] = [
            ("inner-portrait-channel-light", Self.portrait, .channel, .light),
            ("inner-portrait-channel-dark", Self.portrait, .channel, .dark),
            ("inner-portrait-drawer-light", Self.portrait, .drawer, .light),
            ("inner-portrait-drawer-dark", Self.portrait, .drawer, .dark),
            ("inner-landscape-channel-light", Self.landscape, .channel, .light),
            ("inner-landscape-channel-dark", Self.landscape, .channel, .dark),
            ("inner-landscape-thread-light", Self.landscape, .thread, .light),
            ("inner-landscape-thread-dark", Self.landscape, .thread, .dark),
        ]
        try await render(specs)
    }

    /// M2 screens on both inner orientations, light and dark.
    func testRenderM2ScreensInnerPortraitAndLandscape() async throws {
        let screens: [IMV2PreviewScreen] = [.dm, .thread, .lightbox, .mention, .dms, .activity, .search, .you, .later]
        var specs: [Spec] = []
        for screen in screens {
            for (orientation, size) in [("portrait", Self.portrait), ("landscape", Self.landscape)] {
                for (styleName, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
                    specs.append(("m2-inner-\(orientation)-\(screen.rawValue)-\(styleName)", size, screen, style))
                }
            }
        }
        try await render(specs)
    }

    /// PR #1 audit fixes + M3: the full-width thread page (never a docked
    /// inspector), the Threads list, and channels with also-sent replies.
    func testRenderM3ScreensInnerPortraitAndLandscape() async throws {
        let screens: [IMV2PreviewScreen] = [.channel, .thread, .threads, .home]
        var specs: [Spec] = []
        for screen in screens {
            for (orientation, size) in [("portrait", Self.portrait), ("landscape", Self.landscape)] {
                for (styleName, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
                    specs.append(("m3-inner-\(orientation)-\(screen.rawValue)-\(styleName)", size, screen, style))
                }
            }
        }
        try await render(specs)
    }

    private func render(_ specs: [Spec]) async throws {
        let outDir = ProcessInfo.processInfo.environment["IMV2_SNAPSHOT_OUT"]

        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first
        )

        for spec in specs {
            let store = await IMV2PreviewFixtures.makeStore(authenticated: true, screen: spec.screen)
            let nav = IMV2NavigationModel()
            let appearanceName = spec.style == .dark ? IMV2Appearance.dark.rawValue : IMV2Appearance.light.rawValue
            UserDefaults.standard.set(appearanceName, forKey: IMV2Preferences.appearanceStorageKey)

            let rootView = IMV2AdaptiveShell(
                store: store,
                nav: nav,
                initialPreviewScreen: spec.screen
            )
            .environment(\.horizontalSizeClass, .regular)

            let host = UIHostingController(rootView: rootView)
            host.traitOverrides.horizontalSizeClass = .regular
            host.traitOverrides.userInterfaceStyle = spec.style

            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: spec.size)
            window.overrideUserInterfaceStyle = spec.style
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()

            // Allow WindowSizeProbe and NavigationSplitView transitions to settle.
            try await Task.sleep(for: .milliseconds(750))
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(350))

            let format = UIGraphicsImageRendererFormat()
            format.scale = 3.0
            let renderer = UIGraphicsImageRenderer(size: spec.size, format: format)
            let image = renderer.image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }

            XCTAssertEqual(image.size, spec.size)
            let png = try XCTUnwrap(image.pngData())
            XCTAssertGreaterThan(png.count, 5_000, "Snapshot \(spec.name) should not be blank")

            if let outDir, !outDir.isEmpty {
                let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
                try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
                try png.write(to: dirURL.appendingPathComponent("\(spec.name).png"))
            }

            window.isHidden = true
            window.rootViewController = nil
        }

        UserDefaults.standard.removeObject(forKey: IMV2Preferences.appearanceStorageKey)
    }
}

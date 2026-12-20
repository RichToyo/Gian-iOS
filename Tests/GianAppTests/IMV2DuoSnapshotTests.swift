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

    func testRenderInnerPortraitAndLandscapeLightAndDark() async throws {
        let outDir = ProcessInfo.processInfo.environment["IMV2_SNAPSHOT_OUT"]

        let specs: [(name: String, size: CGSize, screen: IMV2PreviewScreen, style: UIUserInterfaceStyle)] = [
            ("inner-portrait-channel-light", CGSize(width: 669, height: 951), .channel, .light),
            ("inner-portrait-channel-dark", CGSize(width: 669, height: 951), .channel, .dark),
            ("inner-portrait-drawer-light", CGSize(width: 669, height: 951), .drawer, .light),
            ("inner-portrait-drawer-dark", CGSize(width: 669, height: 951), .drawer, .dark),
            ("inner-landscape-channel-light", CGSize(width: 951, height: 669), .channel, .light),
            ("inner-landscape-channel-dark", CGSize(width: 951, height: 669), .channel, .dark),
            ("inner-landscape-thread-light", CGSize(width: 951, height: 669), .thread, .light),
            ("inner-landscape-thread-dark", CGSize(width: 951, height: 669), .thread, .dark),
        ]

        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first
        )

        for spec in specs {
            let store = await IMV2PreviewFixtures.makeStore(authenticated: true)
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

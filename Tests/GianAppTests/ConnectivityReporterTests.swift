import XCTest
@testable import GianCore
@testable import Gian

/// A phone's network path blinks during Wi-Fi/cellular hand-overs; each blink
/// used to drop the Host connection and rebuild it with a full resync.
@MainActor
final class ConnectivityReporterTests: XCTestCase {
    /// A sleep the test ends by hand, standing in for the patience period.
    private final class ManualSleep: @unchecked Sendable {
        var waiting: [CheckedContinuation<Void, Error>] = []
        func sleep() async throws { try await withCheckedThrowingContinuation { waiting.append($0) } }
        func elapse() { let all = waiting; waiting = []; all.forEach { $0.resume() } }
    }

    func testABriefLossIsNotReported() async {
        let clock = ManualSleep()
        var reports: [LocalConnectivity] = []
        let reporter = ConnectivityReporter(sleep: { _ in try await clock.sleep() }) { reports.append($0) }
        await reporter.update(.available)
        await reporter.update(.unavailable)
        await reporter.update(.available)  // back within the patience period
        clock.elapse()
        await reporter.settle()
        XCTAssertEqual(reports, [.available])
    }

    func testALastingLossIsReportedOnceAndTheReturnAtOnce() async {
        let clock = ManualSleep()
        var reports: [LocalConnectivity] = []
        let reporter = ConnectivityReporter(sleep: { _ in try await clock.sleep() }) { reports.append($0) }
        await reporter.update(.available)
        await reporter.update(.unavailable)
        await reporter.update(.unavailable)
        for _ in 0..<20 where clock.waiting.isEmpty { await Task.yield() }
        clock.elapse()
        await reporter.settle()
        XCTAssertEqual(reports, [.available, .unavailable])
        await reporter.update(.available)
        await reporter.update(.available)
        XCTAssertEqual(reports, [.available, .unavailable, .available])
    }
}

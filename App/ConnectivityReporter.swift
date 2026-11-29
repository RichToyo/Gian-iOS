import Foundation
import GianCore

/// Turns network path updates into the store's local connectivity. A path
/// reports a moment without a route during a Wi-Fi/cellular hand-over or a
/// VPN change, and the Host connection often survives it; the app used to
/// treat each such moment as "no network", drop the connection and rebuild
/// it (with a full resync) — on a phone, over and over. Only a loss that
/// lasts `patience` is reported; a route coming back is reported at once,
/// and repeats of the same state not at all.
@MainActor
final class ConnectivityReporter {
    private let report: (LocalConnectivity) async -> Void
    private let patience: Duration
    private let sleep: (Duration) async throws -> Void
    private var reported: LocalConnectivity?
    private var pendingLoss: Task<Void, Never>?

    init(patience: Duration = .seconds(3),
         sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         report: @escaping (LocalConnectivity) async -> Void) {
        self.patience = patience
        self.sleep = sleep
        self.report = report
    }

    func update(_ connectivity: LocalConnectivity) async {
        switch connectivity {
        case .available:
            pendingLoss?.cancel(); pendingLoss = nil
            guard reported != .available else { return }
            reported = .available
            await report(.available)
        case .unavailable:
            guard reported != .unavailable, pendingLoss == nil else { return }
            pendingLoss = Task { @MainActor [weak self] in
                guard let self else { return }
                do { try await self.sleep(self.patience) } catch { return }
                guard !Task.isCancelled else { return }
                self.pendingLoss = nil
                self.reported = .unavailable
                await self.report(.unavailable)
            }
        }
    }

    /// Waits for a loss still being confirmed (tests).
    func settle() async { await pendingLoss?.value }
}

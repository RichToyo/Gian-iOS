import UIKit

/// Keeps the Host connection through a short trip away from the app (a
/// glance at another app, the app switcher). The app used to disconnect the
/// moment it stopped being active — even for Notification Center, Control
/// Center or a Face ID sheet — and every return then rebuilt the connection
/// and re-read the directory ("Syncing…", controls grayed out). Now it lets go
/// only after `grace`, or as soon as iOS says background time is up.
@MainActor
final class BackgroundGrace {
    static let grace: Duration = .seconds(25)

    private var timer: Task<Void, Never>?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var letGo: (@MainActor () async -> Void)?
    /// Bumped on every return: a letting-go that iOS's expiry queued while
    /// the app was being suspended must not run after the app is back (it
    /// used to, and then disconnected a visible app and left it believing it
    /// was in the background).
    private var generation = 0

    var isPending: Bool { timer != nil }

    func begin(letGo: @escaping @MainActor () async -> Void) {
        guard timer == nil else { return }
        self.letGo = letGo
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Keep the Host connection") { [weak self] in
            // iOS is about to suspend the app: let go now, and hand the
            // background time back at once (it must end before returning;
            // storage was already saved when the app left the screen).
            MainActor.assumeIsolated {
                self?.expire()
                self?.endBackgroundTask()
            }
        }
        timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: Self.grace) } catch { return }
            self?.expire()
        }
    }

    /// Back in front within the grace: the connection never dropped.
    func cancel() {
        generation += 1
        timer?.cancel(); timer = nil
        letGo = nil
        endBackgroundTask()
    }

    private func expire() {
        guard timer != nil, let letGo else { return }
        timer?.cancel(); timer = nil
        self.letGo = nil
        let token = generation
        Task { @MainActor [weak self] in
            // Back in front already (the app was suspended before this ran):
            // the return has taken over; letting go now would disconnect it.
            guard let self, token == self.generation, UIApplication.shared.applicationState != .active else {
                self?.endBackgroundTask()
                return
            }
            await letGo()
            self.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

#if os(iOS)
@preconcurrency import UIKit

/// Keeps the app running for the short time iOS allows after it leaves the
/// screen, so the connection to the Mac survives a quick app switch.
///
/// iOS suspends an app within seconds of it going to the background, and a
/// suspended app's sockets go stale: the next return then has to probe and
/// redial the Mac. A background task asks iOS for its usual grace period
/// (about 30 seconds) first. Coming back inside that window finds the
/// connection still open. iOS gives no way to hold a plain network connection
/// open longer than that for this kind of app.
@MainActor
final class MobileBackgroundConnectionGrace {
    private var taskID: UIBackgroundTaskIdentifier = .invalid

    /// Starts the grace period when the app goes to the background.
    func begin() {
        guard taskID == .invalid else { return }
        taskID = UIApplication.shared.beginBackgroundTask(withName: "fleet.connectionGrace") { [weak self] in
            // iOS is about to suspend the app; give the task back on time.
            MainActor.assumeIsolated { self?.end() }
        }
    }

    /// Ends the grace period when the app returns, or when iOS asks for it back.
    func end() {
        guard taskID != .invalid else { return }
        let id = taskID
        taskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }
}
#endif

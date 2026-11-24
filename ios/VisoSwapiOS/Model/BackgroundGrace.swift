import UIKit

/// The two system side effects a transfer needs: a short background-time grace when the app is
/// switched away, and a screen that stays awake. A protocol so tests can observe the calls.
@MainActor
protocol BackgroundGrace: AnyObject {
    /// Ask for extra time; `onExpire` runs when the system is about to suspend the app.
    func begin(name: String, onExpire: @escaping @MainActor () -> Void) -> Int
    func end(_ token: Int)
    func setScreenAwake(_ awake: Bool)
}

@MainActor
final class UIKitBackgroundGrace: BackgroundGrace {
    func begin(name: String, onExpire: @escaping @MainActor () -> Void) -> Int {
        UIApplication.shared.beginBackgroundTask(withName: name) {
            MainActor.assumeIsolated { onExpire() }
        }.rawValue
    }

    func end(_ token: Int) {
        UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: token))
    }

    func setScreenAwake(_ awake: Bool) { UIApplication.shared.isIdleTimerDisabled = awake }
}

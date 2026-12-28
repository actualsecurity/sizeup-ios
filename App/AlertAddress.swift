import SizeUpKit
import UIKit

/// The address Apple gives this phone for alerts. It can change: the app asks each time it comes on screen.
@Observable @MainActor
final class AlertAddress: NSObject, UIApplicationDelegate {
    private(set) var token: Data?
    /// iOS wouldn't give one.
    private(set) var isRefused = false

    func ask() {
        #if DEBUG
        if let made = ProcessInfo.processInfo.environment["SIZEUP_ALERT_ADDRESS"] { return token = Data(made.utf8) }
        #endif
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// Told of every alert the app hears of, on screen or not, before anything is read for it.
    static var arrived: (@MainActor (_ isOnScreen: Bool) -> Void)?

    /// What an alert has the app do while it is off screen. Set as the app starts: iOS may start it for an alert, with no
    /// screen at all.
    static var woken: (@MainActor () async -> Void)?

    /// Told as iOS hands the app an alert that wakes it, with the time: kept for how long it took (`AlertTimes`).
    static var timed: (@MainActor (_ userInfo: [AnyHashable: Any], _ at: Date) -> Void)?

    /// An alert that asks for it (`content-available`) wakes the app, or starts it. Not after the person force-quit it, and
    /// not with Background App Refresh off.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        // (.inactive: a tap is opening the app, and this is when the person tapped, not when the alert arrived)
        if application.applicationState != .inactive { Self.timed?(userInfo, .now) }
        Self.arrived?(application.applicationState == .active)
        guard application.applicationState != .active, let woken = Self.woken else { return .noData }
        let work = Task { await woken() }
        // (iOS ends an app that takes over 30 seconds)
        let limit = Task {
            try await Task.sleep(for: .seconds(25))
            work.cancel()
        }
        await work.value
        limit.cancel()
        return .newData
    }

    /// Set as the app starts, like `woken`.
    static var signal: SignalWatch?

    /// A transfer that was waiting for a signal is over (`SignalWatch`).
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        nonisolated(unsafe) let done = completionHandler
        guard let signal = Self.signal else { return done() }
        signal.woken(identifier) { done() }
    }

    /// Signed out: nothing more comes to this phone, even if the hub can't be told yet.
    func drop() {
        token = nil
        isRefused = false
        UIApplication.shared.unregisterForRemoteNotifications()
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        self.token = token
        isRefused = false
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) { isRefused = true }

    /// Whether this build's address is for Apple's test service: one that Xcode put on the phone. TestFlight's are not.
    static let isSandbox: Bool = {
        #if targetEnvironment(simulator)
        true
        #else
        guard let file = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"), let signed = try? Data(contentsOf: file),
              let start = signed.range(of: Data("<?xml".utf8))?.lowerBound, let end = signed.range(of: Data("</plist>".utf8))?.upperBound, start < end,
              let profile = try? PropertyListSerialization.propertyList(from: signed[start..<end], format: nil) as? [String: Any],
              let rights = profile["Entitlements"] as? [String: Any] else { return false }
        return rights["aps-environment"] as? String == "development"
        #endif
    }()
}

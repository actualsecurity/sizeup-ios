import SizeUpKit
import UIKit
import UserNotifications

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
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]); NSLog("TRYWAKE asked, refresh %d", UIApplication.shared.backgroundRefreshStatus.rawValue) }
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// What an alert has the app do while it is off screen. Set as the app starts: iOS may start it for an alert, with no
    /// screen at all.
    static var woken: (@MainActor () async -> Void)?

    /// An alert that asks for it (`content-available`) wakes the app, or starts it. Not after the person force-quit it, and
    /// not with Background App Refresh off.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        NSLog("TRYWAKE state %d", application.applicationState.rawValue)
        guard application.applicationState != .active, let woken = Self.woken else { return .noData }
        let work = Task { await woken() }
        // (iOS ends an app that takes over 30 seconds)
        let limit = Task {
            try await Task.sleep(for: .seconds(25))
            work.cancel()
        }
        await work.value
        NSLog("TRYWAKE done")
        limit.cancel()
        return .newData
    }

    // (trial: the Simulator calls this old one for `content-available`, Apple's bug FB7625283)
    func application(_ application: UIApplication, performFetchWithCompletionHandler done: @escaping (UIBackgroundFetchResult) -> Void) {
        NSLog("TRYWAKE by performFetch")
        Task { done(await self.application(application, didReceiveRemoteNotification: [:])) }
    }

    /// Signed out: nothing more comes to this phone, even if the hub can't be told yet.
    func drop() {
        token = nil
        isRefused = false
        UIApplication.shared.unregisterForRemoteNotifications()
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        self.token = token
        NSLog("TRYWAKE registered")
        isRefused = false
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) { NSLog("TRYWAKE refused %@", "\(error)"); isRefused = true }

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

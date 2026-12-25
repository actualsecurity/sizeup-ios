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

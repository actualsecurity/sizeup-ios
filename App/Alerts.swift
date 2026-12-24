import SizeUpKit
import SwiftUI
import UserNotifications

/// The alerts this phone gets, whether it may sound them, and the one that was tapped.
@Observable @MainActor
final class Alerts: NSObject {
    /// What iOS lets the app do; nil until it has been asked.
    private(set) var permission: Permission?
    /// The alert someone tapped, until the app has gone to it.
    var tapped: PushAlert?
    /// The last alert about each call: what is known of it when the hub can't be reached.
    private(set) var about: [SizeUp.ID: PushAlert] = [:]

    struct Permission: Equatable {
        /// Nobody has been asked yet: iOS shows its question once only.
        let isUnasked: Bool
        let isOn, hasSound: Bool
        /// Through a Focus.
        let isTimeSensitive: Bool
        /// Through the mute switch and every Focus.
        let isCritical: Bool
    }

    /// Whether this build carries Apple's Critical Alerts entitlement. A build without it may not even ask.
    nonisolated static let mayBeCritical = Bundle.main.object(forInfoDictionaryKey: "SizeupCriticalAlerts") as? Bool ?? false

    private let center = UNUserNotificationCenter.current()

    /// Made as the app starts: a tap that starts the app is told to the delegate right away.
    override init() {
        super.init()
        center.delegate = self
    }

    func readPermission() async {
        let settings = await center.notificationSettings()
        permission = Permission(isUnasked: settings.authorizationStatus == .notDetermined,
                                isOn: settings.authorizationStatus == .authorized, hasSound: settings.soundSetting == .enabled,
                                isTimeSensitive: settings.timeSensitiveSetting == .enabled, isCritical: settings.criticalAlertSetting == .enabled)
    }

    func ask() async {
        _ = try? await center.requestAuthorization(options: Self.mayBeCritical ? [.alert, .sound, .criticalAlert] : [.alert, .sound])
        await readPermission()
    }

    /// One alert from this phone to itself, as loud as this build can be. The hub has no part in it.
    func test(after seconds: TimeInterval = 5) async {
        let now = Date.now.timeIntervalSince1970
        await send(title: "TEST", body: "Test alert from this phone", facts: [
            "id": "test:\(Int(now))", "kind": "dispatch", "phase": "new", "at": now, "expires_at": now + 600, "test": true,
        ], after: seconds)
    }

    private func send(title: String, body: String, facts: [String: Any], after seconds: TimeInterval) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = ["sizeup": facts]
        content.sound = Self.mayBeCritical ? .defaultCriticalSound(withAudioVolume: 1) : .default
        content.interruptionLevel = Self.mayBeCritical ? .critical : .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: facts["id"] as? String ?? "", content: content, trigger: trigger))
    }

    #if DEBUG
    /// `SIZEUP_ALERT` in the scheme, the `sizeup` part of a push: it comes in as a notification soon after the start.
    func playDebugAlert() async {
        guard let text = ProcessInfo.processInfo.environment["SIZEUP_ALERT"],
              let facts = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
        await ask()
        await send(title: "Structure fire", body: "12 Example St", facts: facts, after: 1)
    }
    #endif

    private func open(_ alert: PushAlert) {
        if let call = alert.callID { about[call] = alert }
        tapped = alert
    }
}

extension Alerts: UNUserNotificationCenterDelegate {
    /// With the app open too: it may be on another call, or lying on a seat.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler show: @escaping (UNNotificationPresentationOptions) -> Void) {
        show([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let content = response.notification.request.content
        let alert = PushAlert(title: content.title, body: content.body, userInfo: content.userInfo)
        // (UserNotifications calls this on the main thread)
        MainActor.assumeIsolated { if let alert { open(alert) } }
        done()
    }
}

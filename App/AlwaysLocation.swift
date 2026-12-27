import CoreLocation
import UIKit

/// iOS's location questions up to "Always", in the order it takes them: "While Using", then "Change to Always". For
/// sharing while responding and for automatic duty. Only from the person's tap: iOS shows each once.
@MainActor enum AlwaysLocation {
    private static let manager = CLLocationManager()
    private static let asked = "locationAlwaysAsked"

    /// "Change to Always" has been asked for on this phone: after that only iOS Settings can change it.
    static var isAsked: Bool { UserDefaults.standard.bool(forKey: asked) }

    /// Returns once iOS has the person's answers. For "Keep Only While Using" it says nothing at all (the app stays
    /// active, no status changes): that answer is waited for a minute.
    static func ask() async {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
            await wait { manager.authorizationStatus != .notDetermined }
        }
        guard manager.authorizationStatus == .authorizedWhenInUse, !Task.isCancelled else { return }
        let isFirst = !isAsked
        UserDefaults.standard.set(true, forKey: asked)
        manager.requestAlwaysAuthorization()
        // (asked before: iOS shows nothing, so there is nothing to wait for)
        if isFirst { await wait { manager.authorizationStatus != .authorizedWhenInUse || UIApplication.shared.applicationState == .background } }
    }

    private static func wait(until done: () -> Bool) async {
        for _ in 0..<300 where !done() && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
    }
}

import CoreLocation
import Foundation

/// iOS's word that the phone moved a long way, which starts the app when it isn't running. A second wake beside the
/// circles, so that one of their events that never comes isn't the end of it.
@MainActor protocol Moves: AnyObject {
    /// Does nothing while it is on already, or iOS doesn't allow it. `moved` gets where iOS says the phone is.
    func start(_ moved: @escaping @MainActor (Presence.Fix?) -> Void)
    /// Also off what an earlier run of the app left on.
    func stop()
}

#if os(iOS)
/// Significant-change location: from cell towers and Wi-Fi, a few hundred metres at the least. It needs "Always".
@MainActor final class SignificantMoves: NSObject, Moves, @preconcurrency CLLocationManagerDelegate {
    // (made, and given its delegate, as the app starts: that is how a launch for a move is heard)
    private let manager = CLLocationManager()
    private var moved: @MainActor (Presence.Fix?) -> Void = { _ in }
    private var isOn = false

    override init() {
        super.init()
        manager.delegate = self
    }

    func start(_ moved: @escaping @MainActor (Presence.Fix?) -> Void) {
        self.moved = moved
        guard !isOn, manager.authorizationStatus == .authorizedAlways, CLLocationManager.significantLocationChangeMonitoringAvailable() else { return }
        isOn = true
        manager.startMonitoringSignificantLocationChanges()
    }

    func stop() {
        isOn = false
        manager.stopMonitoringSignificantLocationChanges()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isOn, let place = locations.last else { return }
        moved(place.horizontalAccuracy < 0 ? nil : Presence.Fix(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude, accuracy: place.horizontalAccuracy,
                                                                 speed: place.speed >= 0 ? place.speed : nil, age: max(0, -place.timestamp.timeIntervalSinceNow)))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {}
}
#endif

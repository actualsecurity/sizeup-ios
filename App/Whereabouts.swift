import CoreLocation
import SizeUpKit

/// Where the phone is, for a moment, to suggest a firehouse. Never sent or kept.
@Observable @MainActor
final class Whereabouts {
    private(set) var here: Here?
    @ObservationIgnored private let manager = CLLocationManager()

    /// Asks once whether it may; a no leaves the choice to the person.
    func look() async {
        // (where it was the last time says nothing about now)
        here = nil
        #if DEBUG
        if let made = ProcessInfo.processInfo.environment["SIZEUP_HERE"]?.split(separator: ",").compactMap({ Double($0) }), made.count == 2 {
            return here = Here(point: Point(latitude: made[0], longitude: made[1]), accuracy: 10)
        }
        #endif
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        let start = ContinuousClock.now
        do {
            for try await update in CLLocationUpdate.liveUpdates() {
                if let place = update.location, place.horizontalAccuracy >= 0, place.timestamp.timeIntervalSinceNow > -60 {
                    here = Here(point: Point(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude), accuracy: place.horizontalAccuracy)
                    // (good enough to tell one firehouse from the next)
                    if place.horizontalAccuracy <= 50 { return }
                }
                if update.authorizationDenied || update.authorizationDeniedGlobally || start.duration(to: .now) > .seconds(20) { return }
            }
        } catch {}
    }
}

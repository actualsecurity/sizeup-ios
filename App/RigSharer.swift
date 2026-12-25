import CoreLocation
import Observation
import SizeUpKit

/// The CoreLocation and hub side of `RigShare`. Location is on only while the hub wants this phone's places.
///
/// "While Using" is all it asks: a share starts with the app on screen, and iOS lets it go on with the screen locked.
@Observable @MainActor
final class RigSharer: NSObject, CLLocationManagerDelegate {
    /// Why nothing can be sent though the person chose this phone.
    enum Blocked { case off, imprecise }

    private(set) var share: RigShare
    private(set) var blocked: Blocked?
    private(set) var isBusy = false
    /// The last tap didn't reach the hub.
    private(set) var failure: HubFailure?

    @ObservationIgnored private let client: HubClient?
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var isSending = false
    @ObservationIgnored private var beat: Task<Void, Never>?
    private static let held = "rigNotInIt"

    init(client: HubClient?) {
        self.client = client
        share = RigShare(isHeld: UserDefaults.standard.bool(forKey: Self.held))
        super.init()
        manager.delegate = self
        look()
    }

    func heard(_ rig: MyRig?) {
        share.heard(rig, at: .now)
        // (said while the hub couldn't be reached: said again)
        if share.isHeld, !isBusy { Task { await tell(inRig: false) } }
        apply()
    }

    /// The person's tap.
    func say(inRig: Bool) async {
        if inRig, Self.made == nil, manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        share.tapped(inRig: inRig, at: .now)
        apply()
        await tell(inRig: inRig)
    }

    private func tell(inRig: Bool) async {
        guard let client else { return }
        isBusy = true
        defer { isBusy = false }
        do throws(HubFailure) {
            let rig = try await client.rigPhone(inRig: inRig)
            failure = nil
            share.heard(rig, at: .now)
            if inRig { share.tapped(inRig: true, at: .now) }
        } catch {
            failure = error
        }
        apply()
    }

    /// Signed out: everything stops and nothing is kept.
    func forget() {
        share = RigShare()
        failure = nil
        apply()
    }

    func look() {
        let status = manager.authorizationStatus
        blocked = Self.made != nil || status == .notDetermined ? nil
            : status != .authorizedWhenInUse && status != .authorizedAlways ? .off
            : manager.accuracyAuthorization != .fullAccuracy ? .imprecise : nil
        apply()
    }

    private func apply() {
        UserDefaults.standard.set(share.isHeld, forKey: Self.held)
        let wants = share.isSending && blocked == nil
        guard wants != isReading else { return }
        isReading = wants
        if wants {
            if Self.made == nil {
                manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
                manager.distanceFilter = kCLDistanceFilterNone
                manager.pausesLocationUpdatesAutomatically = false
                manager.allowsBackgroundLocationUpdates = true
                manager.showsBackgroundLocationIndicator = true
                manager.startUpdatingLocation()
            }
            // (a rig standing still may get nothing new from iOS: what there is is sent again)
            beat = Task { [weak self] in
                while !Task.isCancelled {
                    if let place = Self.made { self?.saw(RigFix(latitude: place.latitude, longitude: place.longitude, time: .now, accuracy: 5)) }
                    self?.send()
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        } else {
            beat?.cancel()
            manager.stopUpdatingLocation()
            manager.allowsBackgroundLocationUpdates = false
        }
    }

    private func saw(_ fix: RigFix) {
        share.saw(fix)
        send()
    }

    private func send() {
        guard !isSending, let client, let due = share.due(at: .now) else { return }
        isSending = true
        Task {
            defer { isSending = false }
            do throws(HubFailure) {
                let said = try await client.send(due.fix, age: due.age)
                share.answered(share: said.share, reason: said.reason, at: .now)
            } catch {
                // (busy or out of reach: the next one is sent. A hub that won't take them at all: stop.)
                if [.notServed, .signInNeeded, .accountInactive, .notAllowed].contains(error) { share.heard(nil, at: .now) }
            }
            apply()
        }
    }

    nonisolated func locationManager(_: CLLocationManager, didUpdateLocations places: [CLLocation]) {
        guard let place = places.last else { return }
        let fix = RigFix(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude, time: place.timestamp,
                         accuracy: place.horizontalAccuracy, heading: place.course, speed: place.speed)
        // (the manager was made on the main thread: iOS calls back there)
        MainActor.assumeIsolated { saw(fix) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_: CLLocationManager) {
        MainActor.assumeIsolated { look() }
    }

    nonisolated func locationManager(_: CLLocationManager, didFailWithError _: any Error) {}

    /// `SIZEUP_HERE`: for the screen tests, a place instead of iOS's, and no question asked.
    private static let made: (latitude: Double, longitude: Double)? = {
        #if DEBUG
        if let made = ProcessInfo.processInfo.environment["SIZEUP_HERE"]?.split(separator: ",").compactMap({ Double($0) }), made.count == 2 {
            return (made[0], made[1])
        }
        #endif
        return nil
    }()
}

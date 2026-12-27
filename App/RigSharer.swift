import CoreLocation
import Observation
import SizeUpKit
import UIKit

/// The CoreLocation and iOS side of `RigSession`. Location is on only while the hub wants this phone's places and answers.
///
/// "While Using" is all it asks: a share starts with the app on screen, and iOS lets it go on with the screen locked.
@Observable @MainActor
final class RigSharer: NSObject, CLLocationManagerDelegate {
    let session: RigSession

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var beat: Task<Void, Never>?
    private static let held = "rigHold", removing = "rigRemoval", noes = "rigNoes", asked = "rigAsked"

    init(client: HubClient?) {
        session = RigSession(hub: client.map { RigSession.Hub($0) }, held: UserDefaults.standard.data(forKey: Self.held).flatMap { try? JSONDecoder().decode(RigHold.self, from: $0) },
                             removing: UserDefaults.standard.string(forKey: Self.removing).flatMap(RigRemoval.init),
                             noes: UserDefaults.standard.data(forKey: Self.noes).flatMap { try? JSONDecoder().decode([RigNo].self, from: $0) } ?? [],
                             standing: UserDefaults.standard.data(forKey: Self.asked).flatMap { try? JSONDecoder().decode(RigNo.self, from: $0) })
        super.init()
        manager.delegate = self
        session.changed = { [weak self] in self?.apply() }
        session.shown = { ShownNotice.tell($0) }
        session.asked = {
            UserDefaults.standard.set($0.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.asked)
            OutNotice.ask($0)
        }
        session.refused = { if $0.fromNotice || UIApplication.shared.applicationState != .active { OutNotice.refused($0) } }
        look()
    }

    var share: RigShare { session.share }

    func heard(_ rig: MyRig?, consent: RigConsent?, asOf: Date) {
        // (a share stopped for want of an answer starts again only with the app open)
        if !share.isLost || UIApplication.shared.applicationState == .active { session.heard(rig, consent: consent, asOf: asOf) }
    }

    /// The person's tap.
    func say(inRig: Bool) async {
        if inRig { ask() }
        await deliver(mustArrive: !inRig) { await session.say(inRig: inRig) }
    }

    /// Their yes to "Are you in <rig> now?", on the screen or on the notification. It is never sent late: iOS's time
    /// running out drops it, and off the screen they are told that it didn't go.
    func sayYes(_ question: RigNo, fromNotice: Bool = false) async {
        let sending = Task { await session.sayYes(question, fromNotice: fromNotice) }
        var background = UIBackgroundTaskIdentifier.invalid
        let end = {
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            background = .invalid
        }
        background = UIApplication.shared.beginBackgroundTask { sending.cancel(); end() }
        if await !sending.value, fromNotice || UIApplication.shared.applicationState != .active { OutNotice.unsent() }
        end()
    }

    /// "No": nothing is sent.
    func sayNo(_ question: RigNo) { session.sayNo(question) }

    /// "Stop using this phone".
    func remove() async {
        await deliver(mustArrive: true) { await session.remove() }
    }

    /// The person's yes or no to sharing their location while responding.
    func agree(_ on: Bool) async {
        if on { ask() }
        await deliver(mustArrive: !on) { await session.agree(on) }
    }

    private func deliver(mustArrive: Bool, _ tap: () async -> Void) async {
        // (a "not in the rig" or a removal with no signal goes on being said for as long as iOS gives, the app off screen or not)
        var background = UIBackgroundTaskIdentifier.invalid
        let end = {
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            background = .invalid
        }
        var isOut = false
        if mustArrive { background = UIApplication.shared.beginBackgroundTask { isOut = true; end() } }
        await tap()
        if mustArrive { await session.insist { if !isOut { try? await Task.sleep(for: .seconds(3)) } } }
        end()
    }

    /// iOS's question, if it hasn't been answered (after "Allow Once" it is asked again).
    func ask() {
        if Self.made == nil, manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    func forget() { session.forget() }

    func look() {
        let status = manager.authorizationStatus
        session.location = Self.made != nil ? .granted
            : status == .notDetermined ? .unasked
            : status != .authorizedWhenInUse && status != .authorizedAlways ? .off
            : manager.accuracyAuthorization != .fullAccuracy ? .imprecise : .granted
        apply()
    }

    private func apply() {
        UserDefaults.standard.set(share.held.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.held)
        UserDefaults.standard.set(share.removing?.rawValue, forKey: Self.removing)
        UserDefaults.standard.set(try? JSONEncoder().encode(share.noes), forKey: Self.noes)
        if share.isSending, share.location == .unasked, UIApplication.shared.applicationState == .active { ask() }
        let wants = share.isReading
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
            // (a rig standing still may get nothing new from iOS: the hub is still sent what there is, or asked)
            beat = Task { [weak self] in
                while !Task.isCancelled {
                    if let place = Self.made { self?.session.saw(RigFix(latitude: place.latitude, longitude: place.longitude, time: .now, accuracy: 5)) }
                    self?.session.tick()
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        } else {
            beat?.cancel()
            manager.stopUpdatingLocation()
            manager.allowsBackgroundLocationUpdates = false
        }
    }

    nonisolated func locationManager(_: CLLocationManager, didUpdateLocations places: [CLLocation]) {
        guard let place = places.last else { return }
        let fix = RigFix(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude, time: place.timestamp,
                         accuracy: place.horizontalAccuracy, heading: place.course, speed: place.speed)
        // (the manager was made on the main thread: iOS calls back there)
        MainActor.assumeIsolated { session.saw(fix) }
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

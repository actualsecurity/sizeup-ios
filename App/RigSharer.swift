import CoreLocation
import Observation
import SizeUpKit
import UIKit

/// The CoreLocation and iOS side of `RigSession`. Location is on only while the hub wants this phone's places and answers.
///
/// A share starts with the app on screen, and iOS lets it go on with the screen locked: "While Using" is enough for
/// that. "Always" is asked too, with the person's yes to sharing (`askAlways`); nothing here starts a share without the app.
@Observable @MainActor
final class RigSharer: NSObject, CLLocationManagerDelegate {
    let session: RigSession
    /// iOS allows "Always".
    private(set) var isAlways = false
    /// The person has said yes or no to sharing: not asked again on this phone.
    private var said = RigAnswered(of: UserDefaults.standard.string(forKey: answeredFor)
        ?? (UserDefaults.standard.bool(forKey: answered) ? "" : nil))     // (an earlier version kept only that it was)
    var isAnswered: Bool { said.covers(share) }
    /// The answer this phone last knew of was a no.
    private(set) var isSaidNo = UserDefaults.standard.bool(forKey: saidNo)
    /// "Keep it as it was" to what is new: nothing was sent, and it isn't asked again on this phone.
    private(set) var isKeptOld = UserDefaults.standard.bool(forKey: keptOld)
    /// Of the cards after a yes, each offered once: location at all, "Always", and that the iPhone refuses it.
    private(set) var isAllowOffered = UserDefaults.standard.bool(forKey: allowOffered)
    private(set) var isAlwaysOffered = UserDefaults.standard.bool(forKey: offered)
    private(set) var isOffClosed = UserDefaults.standard.bool(forKey: offClosed)
    /// iOS's questions under way.
    @ObservationIgnored private var asking: Task<Void, Never>?

    @ObservationIgnored private let hub: HubClient?
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var beat: Task<Void, Never>?
    private static let held = "rigHold", removing = "rigRemoval", answered = "rigAnswered", answeredFor = "rigAnsweredFor", offered = "rigAlwaysOffered"
    private static let allowOffered = "rigAllowOffered", offClosed = "rigOffClosed", followed = "rigFollows"
    private static let saidNo = "rigSaidNo", keptOld = "rigKeptOld", newWords = "rigNewWords"
    private static let bySigns = "rigSigns", provedShare = "rigProved", lastWord = "rigWordAt"

    init(client: HubClient?) {
        hub = client
        session = RigSession(hub: client.map { RigSession.Hub($0) }, held: UserDefaults.standard.data(forKey: Self.held).flatMap { try? JSONDecoder().decode(RigHold.self, from: $0) },
                             removing: UserDefaults.standard.string(forKey: Self.removing).flatMap(RigRemoval.init),
                             proved: UserDefaults.standard.string(forKey: Self.provedShare),
                             wordAt: UserDefaults.standard.object(forKey: Self.lastWord) as? Date)
        super.init()
        manager.delegate = self
        session.changed = { [weak self] in self?.apply() }
        session.awake = { Self.awake() }
        session.shown = { [weak self] in ShownNotice.tell($0, isSilent: self?.session.signs == true) }
        session.asks = { AskNotice.tell($0) }
        session.went = { AlongNotice.tell($0) }
        session.follows = UserDefaults.standard.bool(forKey: Self.followed)
        session.knowsNewWords = UserDefaults.standard.bool(forKey: Self.newWords)
        session.signs = UserDefaults.standard.bool(forKey: Self.bySigns)
        look()
    }

    var share: RigShare { session.share }

    func heard(_ rig: MyRig?, consent: RigConsent?, wording: SharingWording?, asOf: Date, sent: RigShare.Moment?) {
        // (a share stopped for want of an answer starts again only with the app open)
        if !share.isLost || UIApplication.shared.applicationState == .active { session.heard(rig, consent: consent, wording: wording, asOf: asOf, sent: sent) }
    }

    /// Came back with the person's own answer. Only with the app open: iOS lets nothing start otherwise.
    func heard(withAnswer rig: MyRig, asOf: Date, sent: RigShare.Moment?) {
        if UIApplication.shared.applicationState == .active { session.heard(withAnswer: rig, asOf: asOf, sent: sent) }
    }

    /// Whether the hub tells whose phone is the rig by the signs (#1482): asked until it has said.
    func readSigns() async {
        while let hub, !Task.isCancelled {
            if let signs = try? await hub.tellsRigBySigns() {
                guard !Task.isCancelled else { return }
                UserDefaults.standard.set(signs, forKey: Self.bySigns)
                return session.signs = signs
            }
            try? await Task.sleep(for: .seconds(30))
        }
    }

    /// The person's tap.
    func say(inRig: Bool) async {
        if inRig { ask() }
        await deliver(mustArrive: !inRig) { await session.say(inRig: inRig) }
    }

    /// The hub offers "Responding with the rig", so it takes people along with their rig (#1401).
    func hubFollows() {
        guard !session.follows else { return }
        session.follows = true
        UserDefaults.standard.set(true, forKey: Self.followed)
    }

    /// Their answer "Responding with the rig", just said.
    func respondedWith(_ unit: String, call: String) async {
        hubFollows()
        // (never a question to somebody the hub doesn't ask about sharing)
        if share.asksLocationWithRig { ask() }
        await session.saidWithRig(unit, call: call)
    }

    /// "Stop using this phone".
    func remove() async {
        await deliver(mustArrive: true) { await session.remove() }
    }

    /// The person's yes or no to sharing their location while responding.
    func agree(_ on: Bool) async {
        if on { askAlways() } else { asking?.cancel() }
        keep(isSaidNo: !on)
        keep(isKeptOld: false)
        await deliver(mustArrive: !on) { await session.agree(on) }
    }

    /// Their old yes stands on the hub and covers what it covered.
    func keepOld() { keep(isKeptOld: true) }

    private func keep(isKeptOld: Bool) {
        self.isKeptOld = isKeptOld
        UserDefaults.standard.set(isKeptOld, forKey: Self.keptOld)
    }

    private func keep(isSaidNo: Bool) {
        self.isSaidNo = isSaidNo
        UserDefaults.standard.set(isSaidNo, forKey: Self.saidNo)
    }

    private func deliver(mustArrive: Bool, _ tap: () async -> Void) async {
        // (a "not in the rig" or a removal with no signal goes on being said for as long as iOS gives, the app off screen or not)
        var isOut = false
        let end = mustArrive ? Self.awake { isOut = true } : {}
        await tap()
        if mustArrive { await session.insist { if !isOut { try? await Task.sleep(for: .seconds(3)) } } }
        end()
    }

    /// Time in the background until the closure returned is called, or iOS says it is up.
    private static func awake(onExpiry: @escaping @MainActor () -> Void = {}) -> @MainActor () -> Void {
        var background = UIBackgroundTaskIdentifier.invalid
        let end: @MainActor () -> Void = {
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            background = .invalid
        }
        background = UIApplication.shared.beginBackgroundTask { onExpiry(); end() }
        return end
    }

    /// iOS's question, if it hasn't been answered (after "Allow Once" it is asked again).
    func ask() {
        if Self.made == nil, manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    /// The same, on to "Always" (`AlwaysLocation`). Only from the person's tap.
    func askAlways() {
        allowNoMore()
        offerNoMore()
        guard Self.made == nil else { return }
        asking?.cancel()
        asking = Task { [weak self] in
            await AlwaysLocation.ask()
            self?.look()
        }
    }

    /// "Continue" to "Always": where iOS has asked that already, only its Settings can.
    func continueToAlways() {
        if Self.made == nil, AlwaysLocation.isAsked, share.location != .unasked, let settings = URL(string: UIApplication.openSettingsURLString) {
            offerNoMore()
            UIApplication.shared.open(settings)
        } else {
            askAlways()
        }
    }

    /// "Continue" or "Not now" to location at all.
    func allowNoMore() {
        isAllowOffered = true
        UserDefaults.standard.set(true, forKey: Self.allowOffered)
    }

    /// "Not now" to "Always", or it has been asked.
    func offerNoMore() {
        isAlwaysOffered = true
        UserDefaults.standard.set(true, forKey: Self.offered)
    }

    /// "Close" on the card that says the iPhone doesn't allow location.
    func closeOff() {
        isOffClosed = true
        UserDefaults.standard.set(true, forKey: Self.offClosed)
    }

    /// Signed out: the next person on this phone has said nothing yet.
    func forgetAnswers() {
        asking?.cancel()
        (said, isAllowOffered, isAlwaysOffered, isOffClosed, isSaidNo, isKeptOld) = (RigAnswered(), false, false, false, false, false)
        session.knowsNewWords = false
        for key in [Self.saidNo, Self.keptOld, Self.newWords, Self.answered, Self.answeredFor, Self.allowOffered, Self.offered, Self.offClosed] { UserDefaults.standard.removeObject(forKey: key) }
    }

    func forget() {
        for key in [Self.followed, Self.bySigns] { UserDefaults.standard.removeObject(forKey: key) }
        (session.follows, session.signs) = (false, false)
        session.forget()
        forgetAnswers()
    }

    func look() {
        let status = manager.authorizationStatus
        isAlways = Self.made != nil || status == .authorizedAlways
        session.location = Self.made != nil ? .granted
            : status == .notDetermined ? .unasked
            : status != .authorizedWhenInUse && status != .authorizedAlways ? .off
            : manager.accuracyAuthorization != .fullAccuracy ? .imprecise : .granted
        apply()
    }

    private func apply() {
        UserDefaults.standard.set(share.held.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.held)
        UserDefaults.standard.set(share.removing?.rawValue, forKey: Self.removing)
        UserDefaults.standard.set(share.proved, forKey: Self.provedShare)
        UserDefaults.standard.set(share.wordAt, forKey: Self.lastWord)
        UserDefaults.standard.set(share.signs, forKey: Self.bySigns)
        UserDefaults.standard.set(share.knowsNewWords, forKey: Self.newWords)
        if share.consent == .on || share.consent == .off, isSaidNo != (share.consent == .off) { keep(isSaidNo: share.consent == .off) }
        if said.look(share) { UserDefaults.standard.set(said.of, forKey: Self.answeredFor) }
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
            if share.wantsLastKnown || !share.signs, let last = lastKnown { session.lastKnown(last) }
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

    /// What iOS has from before, with the time it was true.
    private var lastKnown: RigFix? {
        guard let made = Self.made else { return manager.location.map(Self.fix) }
        return Self.madeAgo.map { RigFix(latitude: made.latitude, longitude: made.longitude, time: .now - $0, accuracy: 10) }
    }

    private nonisolated static func fix(_ place: CLLocation) -> RigFix {
        RigFix(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude, time: place.timestamp,
               accuracy: place.horizontalAccuracy, heading: place.course, speed: place.speed)
    }

    nonisolated func locationManager(_: CLLocationManager, didUpdateLocations places: [CLLocation]) {
        guard let place = places.last else { return }
        let fix = Self.fix(place)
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

    /// `SIZEUP_HERE_AGO`: with it, that place was known this many seconds ago too.
    private static let madeAgo: TimeInterval? = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["SIZEUP_HERE_AGO"].flatMap(TimeInterval.init)
        #else
        return nil
        #endif
    }()
}

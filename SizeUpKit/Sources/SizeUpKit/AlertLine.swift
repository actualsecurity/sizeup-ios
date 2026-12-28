import Foundation
import Observation
import SizeUpAPI

/// What the hub must know of this phone for its alerts to reach it.
public struct AlertPhone: Hashable, Sendable {
    public enum Permission: String, Sendable { case authorized, provisional, denied, notDetermined = "not_determined" }
    public enum Critical: String, Sendable { case authorized, denied, notDetermined = "not_determined", notSupported = "not_supported" }

    public var token: Data
    /// Whether the build's token is for Apple's test service.
    public var isSandbox: Bool
    public var permission: Permission
    public var critical: Critical

    public init(token: Data, isSandbox: Bool, permission: Permission, critical: Critical) {
        (self.token, self.isSandbox, self.permission, self.critical) = (token, isSandbox, permission, critical)
    }
}

/// Which alerts the person gets, and how loud. The same on all their phones.
public struct AlertChoices: Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case dispatch, prealert, emergency, aircraft, radio
        /// As loud as this kind can be. A person can only lower it.
        public var loudest: Level { self == .aircraft || self == .radio ? .ordinary : .critical }
    }

    public enum Level: String, CaseIterable, Comparable, Sendable {
        case critical, ordinary, off
        private var order: Int { switch self { case .off: 0; case .ordinary: 1; case .critical: 2 } }
        public static func < (one: Level, other: Level) -> Bool { one.order < other.order }
    }

    /// As the hub words them: one that this version doesn't know goes back unchanged.
    private var words: [Kind: String]

    /// Nil for a level this version doesn't know.
    public subscript(kind: Kind) -> Level? {
        get { words[kind].flatMap(Level.init) }
        set { if let newValue { words[kind] = newValue.rawValue } }
    }

    init(_ choices: Components.Schemas.PushChoices) {
        words = [.dispatch: choices.dispatch, .prealert: choices.prealert, .emergency: choices.emergency, .aircraft: choices.aircraft, .radio: choices.radio]
    }

    var toSend: Components.Schemas.PushChoices {
        .init(dispatch: words[.dispatch]!, prealert: words[.prealert]!, emergency: words[.emergency]!, aircraft: words[.aircraft]!, radio: words[.radio]!)
    }
}

/// What the hub has of this phone.
public struct AlertStanding: Hashable, Sendable {
    public let isRegistered: Bool
    public let choices: AlertChoices
    /// Whether the hub sends critical alerts yet: not before Apple has approved them.
    public let sendsCritical: Bool
    /// Whether this person's role may get radio pre-alerts.
    public let mayHaveRadio: Bool

    init(_ state: Components.Schemas.PushState) {
        (isRegistered, choices) = (state.registered, AlertChoices(state.choices))
        (sendsCritical, mayHaveRadio) = (state.available.critical, state.available.radio)
    }
}

/// What became of a test alert. The hub never knows whether one arrived.
public enum AlertTest: Sendable { case onItsWay, handedOver, failed }

public protocol AlertHub: Sendable {
    func alertStanding() async throws(HubFailure) -> AlertStanding
    func register(_ phone: AlertPhone) async throws(HubFailure) -> AlertStanding
    func choose(_ choices: AlertChoices) async throws(HubFailure) -> AlertStanding
    /// Asking again with the same key says what became of it, and sends nothing more.
    func testAlert(_ level: AlertChoices.Level, key: String) async throws(HubFailure) -> AlertTest
    /// Whether this person looks after the hub's app settings.
    func isAdmin() async throws(HubFailure) -> Bool
}

extension HubClient: AlertHub {}

/// Keeps this phone known to the hub, so that alerts reach it.
@Observable @MainActor
public final class AlertLine {
    /// Nil until the hub has said it, since the app started.
    public private(set) var standing: AlertStanding?
    /// Why the last try didn't work.
    public private(set) var failure: HubFailure?
    /// Whether iOS wouldn't give this phone an address for alerts.
    public private(set) var hasNoAddress = false

    @ObservationIgnored private let hub: (any AlertHub)?
    /// How long before the first new try; each one after waits twice as long, up to 5 minutes.
    @ObservationIgnored private let patience: Duration
    private var failures = 0
    private var phone: AlertPhone?
    /// What the hub last took: an address from before doesn't count for the one the phone has now.
    private var known: AlertPhone?
    /// Counts the sign-outs: an answer from before one is about someone else.
    @ObservationIgnored private var era = 0
    @ObservationIgnored private var choices = 0
    @ObservationIgnored private let bell = Bell()

    public convenience init(hub: (any AlertHub)?) { self.init(hub: hub, patience: .seconds(5)) }
    init(hub: (any AlertHub)?, patience: Duration) { (self.hub, self.patience) = (hub, patience) }

    /// Whether this person may have the hub send a test alert.
    public private(set) var mayTest = false

    /// Alerts can't reach this phone, and waiting won't mend it. Not for a hub that is away, or that sends none.
    public var isBroken: Bool {
        // (one answer that can't be read may be some Wi-Fi's own page)
        if let failure, ![.notServed, .unreachable, .busy, .signInNeeded, .phoneLocked].contains(failure), failure != .unexpected || failures > 2 { return true }
        guard let standing else { return false }
        return hasNoAddress || !standing.isRegistered
    }

    /// The hub has this phone as it is now, and alerts can come.
    public var isRegistered: Bool { standing?.isRegistered == true && known != nil && known?.token == phone?.token }

    /// The hub answers, but for minutes now it hasn't taken this phone. (With no signal the app says that by itself.)
    public var isStuck: Bool { !isRegistered && failure == .busy && failures > 5 }

    /// What Calls and Settings say of the alerts.
    public enum Summary: Sendable {
        case on
        /// The person switched off calls, pre-alerts or maydays.
        case someOff
        /// They can't come to this phone at all.
        case off
    }

    /// `phoneAllows`: whether iOS lets an alert sound and show; nil while not yet asked of it.
    public func summary(phoneAllows: Bool?) -> Summary {
        guard !isBroken, !isStuck, phoneAllows ?? true else { return .off }
        return [AlertChoices.Kind.dispatch, .prealert, .emergency].allSatisfy { standing?.choices[$0] != .off } ? .on : .someOff
    }

    /// The hub sends no alerts to apps.
    public var isNotServed: Bool { failure == .notServed }

    /// As it is now. The hub hears of it when anything changed.
    public func set(_ new: AlertPhone) {
        hasNoAddress = false
        guard new != phone else { return }
        phone = new
        bell.ring()
    }

    /// The app came on screen: the hub may have dropped this phone since, or be back.
    public func look() { bell.ring() }

    public func noAddress() {
        guard phone == nil, !hasNoAddress else { return }
        hasNoAddress = true
        bell.ring()
    }

    /// Signed out.
    public func forget() {
        era += 1
        (standing, failure, failures, phone, known, hasNoAddress, mayTest) = (nil, nil, 0, nil, nil, false, false)
    }

    /// Tells the hub at every start of the app, once a day after that, and whenever something changed. Until cancelled.
    public func keep() async {
        failures = 0
        while !Task.isCancelled {
            let heard = bell.rings
            var wait = Duration.seconds(24 * 3600)
            // (without an address it still asks: a hub that sends no alerts is no reason to warn anyone)
            if let hub, phone != nil || hasNoAddress {
                let before = choices, person = era, phone = phone
                do throws(HubFailure) {
                    let new = if let phone { try await hub.register(phone) } else { try await hub.alertStanding() }
                    guard !Task.isCancelled else { return }
                    guard person == era else { continue }
                    known = phone
                    // (its answer may be from before a choice made meanwhile)
                    if before == choices { standing = new }
                    (failure, failures) = (nil, 0)
                } catch {
                    guard !Task.isCancelled else { return }
                    guard person == era else { continue }
                    (failure, failures) = (error, failures + 1)
                    if error == .notServed { standing = nil }
                    // (after a deploy every phone tries again: not all in the same second)
                    wait = error == .notServed ? .seconds(3600) : pause(after: failures)
                }
            }
            _ = await bell.wait(since: heard, upTo: wait)
        }
    }

    private func pause(after failures: Int) -> Duration {
        var wait = patience
        for _ in 1..<min(max(failures, 1), 10) + 1 where wait < .seconds(300) { wait += wait }
        return min(wait / 2, .seconds(300)) + patience * Int.random(in: 0...3) / 10
    }

    /// Stands once the hub has it, and not before.
    public func choose(_ level: AlertChoices.Level, for kind: AlertChoices.Kind) async throws(HubFailure) {
        guard let hub, var new = standing?.choices else { throw .unreachable }
        new[kind] = min(level, kind.loudest)
        choices += 1
        defer { choices += 1 }
        let person = era, answer = try await hub.choose(new)
        if person == era { standing = answer }
    }

    public func readRole() async {
        let person = era
        if let hub, let isAdmin = try? await hub.isAdmin(), person == era { mayTest = isAdmin }
    }

    /// One alert from the hub to this phone, until it is known what became of it.
    public func test(_ level: AlertChoices.Level) async throws(HubFailure) -> AlertTest {
        guard let hub else { throw .unreachable }
        let key = UUID().uuidString
        var state = AlertTest.onItsWay
        for _ in 0..<10 {
            state = try await hub.testAlert(level, key: key)
            guard state == .onItsWay, (try? await Task.sleep(for: .seconds(1))) != nil else { break }
        }
        return state
    }
}

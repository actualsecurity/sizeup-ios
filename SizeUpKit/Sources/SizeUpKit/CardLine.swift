import Foundation
import Observation

/// The push token of the lock screen card that is up, and what it is the card of.
public struct CardAddress: Hashable, Sendable {
    public var token: Data
    /// The Live Activity's id, and the call it was started for.
    public var activity: String
    public var incident: Int

    public init(token: Data, activity: String, incident: Int) { (self.token, self.activity, self.incident) = (token, activity, incident) }
}

/// What the hub does for the card.
public struct CardFeatures: Equatable, Sendable {
    /// Keeps a card the app started up to date (`live_card`), and starts one by push (`live_card_start`).
    public var updates, starts: Bool
    public init(updates: Bool = false, starts: Bool = false) { (self.updates, self.starts) = (updates, starts) }
}

/// `seq`: this phone's count of these writes, so that the hub ignores one that arrives after a newer one.
public protocol CardHub: Sendable {
    func cardFeatures() async throws(HubFailure) -> CardFeatures
    func keepCard(_ card: CardAddress, isSandbox: Bool, seq: Int) async throws(HubFailure)
    func dropCard(activity: String, seq: Int) async throws(HubFailure)
    func keepCardStart(_ token: Data, isSandbox: Bool, seq: Int) async throws(HubFailure)
    func dropCardStart(seq: Int) async throws(HubFailure)
}

/// What is remembered between runs. No token.
public struct CardMemory: Equatable, Sendable {
    public var features: CardFeatures
    /// The last `seq` used, and the card the hub was last told of and may still have.
    public var seq: Int
    public var activity: String?
    public init(features: CardFeatures = .init(), seq: Int = 0, activity: String? = nil) { (self.features, self.seq, self.activity) = (features, seq, activity) }
}

/// Tells the hub the card's tokens until it has taken them: always the newest, however often iOS changes one. Tokens are
/// never kept on the phone, shown or logged.
@Observable @MainActor
public final class CardLine {
    /// As last read, and remembered between runs: a card can be started before the hub has been asked again.
    public var features: CardFeatures { memory.features }
    private var memory: CardMemory { didSet { if memory != oldValue { remember(memory) } } }

    /// What is wanted and what the hub has taken. `want` nil: nothing is known, so nothing is said; `.some(nil)`: none.
    private struct Slot<Value: Equatable> {
        var want: Value??
        var sent: Value??
        /// The count of what is wanted, taken when it became so: a retry says the same one.
        var seq = 0
        var isDue: Bool { want != nil && want != sent }
    }

    private var card = Slot<CardAddress>()
    private var start = Slot<Data>()

    @ObservationIgnored private let hub: (any CardHub)?
    @ObservationIgnored private let isSandbox: Bool
    @ObservationIgnored private let remember: (CardMemory) -> Void
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let patience: Duration
    /// How long what the hub says of the card stands, and how long a token it took is taken to be there still.
    @ObservationIgnored private let again: Duration
    @ObservationIgnored private let bell = Bell()

    public convenience init(hub: (any CardHub)?, isSandbox: Bool, memory: CardMemory, remember: @escaping (CardMemory) -> Void) {
        self.init(hub: hub, isSandbox: isSandbox, memory: memory, remember: remember, patience: .seconds(5), again: .seconds(3600))
    }

    init(hub: (any CardHub)?, isSandbox: Bool, memory: CardMemory = .init(), remember: @escaping (CardMemory) -> Void = { _ in },
         patience: Duration, again: Duration, now: @escaping () -> Date = Date.init) {
        (self.hub, self.isSandbox, self.memory, self.remember) = (hub, isSandbox, memory, remember)
        (self.patience, self.again, self.now) = (patience, again, now)
    }

    /// One more than the last, and never behind the clock: so a reinstall, which forgets the last, still counts up.
    private func count() -> Int {
        memory.seq = max(memory.seq + 1, Int(now().timeIntervalSince1970 * 1000))
        return memory.seq
    }

    /// The hub has the token of the card that is up, and keeps it up to date.
    public var isFed: Bool { features.updates && card.sent != nil && card.sent! != nil && card.sent == card.want }

    /// The card that is up, or nil: none is.
    public func set(card new: CardAddress?) {
        guard card.want != .some(new) else { return }
        (card.want, card.seq) = (.some(new), count())
        bell.ring()
    }

    /// This phone's push-to-start token; nil when no card may be started on it (Live Activities off).
    public func set(start new: Data?) {
        guard start.want != .some(new) else { return }
        (start.want, start.seq) = (.some(new), count())
        bell.ring()
    }

    /// The app came on screen, or signed in: what the hub does may have changed.
    public func look() {
        isToRead = true
        bell.ring()
    }

    /// Signed out: the hub drops the tokens with the phone. The one that starts a card is this phone's, and is told again
    /// for whoever signs in next.
    public func forget() {
        card = Slot()
        memory.activity = nil
        // (a new count: this is for another registration)
        if start.want != nil { (start.sent, start.seq) = (nil, count()) }
        isToRead = true
    }

    @ObservationIgnored private var isToRead = true

    /// Until cancelled.
    public func keep() async {
        var failures = 0
        while !Task.isCancelled {
            let heard = bell.rings
            var wait = again
            do throws(HubFailure) {
                if let hub {
                    if isToRead {
                        let new = try await hub.cardFeatures()
                        memory.features = new
                        isToRead = false
                    }
                    try await tell(hub)
                }
                failures = 0
            } catch {
                failures += 1
                // (the switch went off since it was read)
                if error == .notServed { isToRead = true }
                var pause = patience
                for _ in 1..<min(failures, 8) where pause < .seconds(300) { pause += pause }
                wait = min(pause, .seconds(300))
            }
            let answer = await bell.wait(since: heard, upTo: wait)
            // (a whole wait with no news: the switches are read again, and what was taken is told again, in case the
            // hub has since dropped this phone)
            if answer == .nothing, wait == again { (isToRead, card.sent, start.sent) = (true, nil, nil) }
        }
    }

    private func tell(_ hub: any CardHub) async throws(HubFailure) {
        if features.updates, card.isDue, let want = card.want {
            let seq = card.seq
            if let want {
                // (noted first: sent or not, the hub may have it)
                memory.activity = want.activity
                try await hub.keepCard(want, isSandbox: isSandbox, seq: seq)
            } else if let activity = memory.activity {
                try await hub.dropCard(activity: activity, seq: seq)
                if card.seq == seq { memory.activity = nil }
            }
            // (not after a sign-out, or a newer card, meanwhile)
            if card.seq == seq, card.want != nil { card.sent = .some(want) }
        }
        if features.starts, start.isDue, let want = start.want {
            let seq = start.seq
            if let want { try await hub.keepCardStart(want, isSandbox: isSandbox, seq: seq) } else { try await hub.dropCardStart(seq: seq) }
            if start.seq == seq { start.sent = .some(want) }
        }
    }
}

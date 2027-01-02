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

public protocol CardHub: Sendable {
    func cardFeatures() async throws(HubFailure) -> CardFeatures
    func keepCard(_ card: CardAddress, isSandbox: Bool) async throws(HubFailure)
    func dropCard() async throws(HubFailure)
    func keepCardStart(_ token: Data, isSandbox: Bool) async throws(HubFailure)
    func dropCardStart() async throws(HubFailure)
}

/// Tells the hub the card's tokens until it has taken them: always the newest, however often iOS changes one. Tokens are
/// never kept on the phone, shown or logged.
@Observable @MainActor
public final class CardLine {
    /// As last read, and remembered between runs: a card can be started before the hub has been asked again.
    public private(set) var features: CardFeatures

    /// What is wanted and what the hub has taken. `want` nil: nothing is known, so nothing is said; `.some(nil)`: none.
    private struct Slot<Value: Equatable> {
        var want: Value??
        var sent: Value??
        var isDue: Bool { want != nil && want != sent }
    }

    private var card = Slot<CardAddress>()
    private var start = Slot<Data>()

    @ObservationIgnored private let hub: (any CardHub)?
    @ObservationIgnored private let isSandbox: Bool
    @ObservationIgnored private let remember: (CardFeatures) -> Void
    @ObservationIgnored private let patience: Duration
    /// How long what the hub says of the card stands, and how long a token it took is taken to be there still.
    @ObservationIgnored private let again: Duration
    @ObservationIgnored private let bell = Bell()

    public convenience init(hub: (any CardHub)?, isSandbox: Bool, known: CardFeatures, remember: @escaping (CardFeatures) -> Void) {
        self.init(hub: hub, isSandbox: isSandbox, known: known, remember: remember, patience: .seconds(5), again: .seconds(3600))
    }

    init(hub: (any CardHub)?, isSandbox: Bool, known: CardFeatures = .init(), remember: @escaping (CardFeatures) -> Void = { _ in },
         patience: Duration, again: Duration) {
        (self.hub, self.isSandbox, features, self.remember, self.patience, self.again) = (hub, isSandbox, known, remember, patience, again)
    }

    /// The hub has the token of the card that is up, and keeps it up to date.
    public var isFed: Bool { features.updates && card.sent != nil && card.sent! != nil && card.sent == card.want }

    /// The card that is up, or nil: none is.
    public func set(card new: CardAddress?) {
        guard card.want != .some(new) else { return }
        card.want = .some(new)
        bell.ring()
    }

    /// This phone's push-to-start token; nil when no card may be started on it (Live Activities off).
    public func set(start new: Data?) {
        guard start.want != .some(new) else { return }
        start.want = .some(new)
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
        start.sent = nil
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
                        if new != features {
                            features = new
                            remember(new)
                        }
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
            if let want { try await hub.keepCard(want, isSandbox: isSandbox) } else { try await hub.dropCard() }
            // (not after a sign-out meanwhile)
            if card.want != nil { card.sent = .some(want) }
        }
        if features.starts, start.isDue, let want = start.want {
            if let want { try await hub.keepCardStart(want, isSandbox: isSandbox) } else { try await hub.dropCardStart() }
            start.sent = .some(want)
        }
    }
}

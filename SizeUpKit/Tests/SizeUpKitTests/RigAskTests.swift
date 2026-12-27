import Foundation
import Testing

@testable import SizeUpKit

private func share(_ consent: RigConsent?, location: RigLocation = .unasked) -> RigShare {
    var share = RigShare()
    share.heard(consent: consent)
    share.location = location
    return share
}

private func ask(_ share: RigShare, answered: Bool = false, always: Bool = false, allow: Bool = false, offered: Bool = false,
                 closed: Bool = false, alerts: Bool = true, quiet: Bool = true) -> RigAsk? {
    RigAsk(share: share, isAnswered: answered, isAlways: always, isAllowOffered: allow, isAlwaysOffered: offered, isOffClosed: closed,
           isAlertsAsked: alerts, isQuiet: quiet)
}

@Test func locationIsAskedOfWhoHasNotAnsweredAndOnlyInAQuietMomentAfterTheAlertsQuestion() {
    #expect(ask(share(.unasked)) == .share)
    #expect(ask(share(.unasked, location: .off)) == .share)
    #expect(ask(share(nil)) == nil)
    #expect(ask(share(.unasked), quiet: false) == nil)
    #expect(ask(share(.unasked), alerts: false) == nil)
    // (a yes or no ends it, also if the hub should forget it)
    #expect(ask(share(.off)) == nil)
    #expect(ask(share(.off, location: .off)) == nil)
    #expect(ask(share(.unasked), answered: true) == nil)
    var no = share(.unasked)
    no.removed(sharing: true, at: .now)
    #expect(ask(no) == nil)
}

@Test func aYesIsToldOnceWhatTheIPhoneStillLacks() {
    // (never asked by iOS: the plain step, not "Always"; "Not now" to "Always" doesn't hide it)
    #expect(ask(share(.on), answered: true) == .allow)
    #expect(ask(share(.on), answered: true, offered: true) == .allow)
    #expect(ask(share(.on), answered: true, allow: true) == nil)
    #expect(ask(share(.on, location: .off), answered: true, allow: true, offered: true) == .off)
    #expect(ask(share(.on, location: .off), answered: true, closed: true) == nil)
    #expect(ask(share(.on, location: .granted), answered: true) == .always)
    #expect(ask(share(.on, location: .imprecise), answered: true) == .always)
    #expect(ask(share(.on, location: .granted), answered: true, always: true) == nil)
    #expect(ask(share(.on, location: .granted), answered: true, offered: true) == nil)
}

@Test func aQuestionTakesItsPlaceAsTheListComesUpOrOnceItHasLainStill() {
    let start = Date(timeIntervalSince1970: 1000)
    var place = QuietPlace()
    func look(_ after: TimeInterval, quiet: Bool = true, read: Bool = true, rows: [String] = []) -> Bool {
        place.look(isQuiet: quiet, isRead: read, rows: rows, at: start + after)
        return place.isPlaced
    }
    // (not before the list is read)
    #expect(!look(0, read: false))
    #expect(look(2))
    #expect(look(3, rows: ["1"]))
    // (gone for something of ours, it doesn't come back under a finger)
    #expect(!look(4, quiet: false))
    #expect(!look(5))
    #expect(!look(50, rows: ["2"]))
    #expect(!look(100, rows: ["2"]))
    #expect(look(111, rows: ["2"]))
    // (an opening with something of ours going on is not one for it)
    place.left()
    #expect(!look(200, quiet: false))
    #expect(!look(201))
    #expect(look(262))
    place.left()
    #expect(look(300, rows: ["2"]))
}

@Test func onlyOnTheWayIsShownQuietly() {
    func shown(_ phase: RigPhase, location: RigLocation = .granted, asks: Bool = false) -> Bool {
        var rig = MyRig(unit: "L99", isShared: true, isThisPhone: true, reason: "on_call")
        (rig.isChoice, rig.phase, rig.asks) = (true, phase, asks)
        var share = RigShare()
        share.location = location
        share.heard(rig, at: .now)
        return share.isShownOnTheWay
    }
    #expect(shown(.onWay))
    #expect(!shown(.inRig))
    #expect(!shown(.atFirehouse))
    #expect(!shown(.onWay, location: .off))
    #expect(!shown(.onWay, asks: true))
}

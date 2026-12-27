import Foundation
import Testing

@testable import SizeUpKit

private func share(_ consent: RigConsent?, location: RigLocation = .unasked) -> RigShare {
    var share = RigShare()
    share.heard(consent: consent)
    share.location = location
    return share
}

private func ask(_ share: RigShare, answered: Bool = false, always: Bool = false, offered: Bool = false, alerts: Bool = true, quiet: Bool = true) -> RigAsk? {
    RigAsk(share: share, isAnswered: answered, isAlways: always, isAlwaysOffered: offered, isAlertsAsked: alerts, isQuiet: quiet)
}

@Test func locationIsAskedOfWhoHasNotAnsweredAndOnlyInAQuietMomentAfterTheAlertsQuestion() {
    #expect(ask(share(.unasked)) == .share)
    #expect(ask(share(nil)) == nil)
    #expect(ask(share(.unasked), quiet: false) == nil)
    #expect(ask(share(.unasked), alerts: false) == nil)
    // (a yes or no ends it, also if the hub should forget it)
    #expect(ask(share(.off)) == nil)
    #expect(ask(share(.unasked), answered: true) == nil)
    var no = share(.unasked)
    no.removed(sharing: true, at: .now)
    #expect(ask(no) == nil)
}

@Test func alwaysIsOfferedOnceToAYesThatLacksIt() {
    #expect(ask(share(.on), answered: true) == .always)
    #expect(ask(share(.on, location: .granted), answered: true) == .always)
    #expect(ask(share(.on, location: .granted), answered: true, always: true) == nil)
    #expect(ask(share(.on, location: .granted), answered: true, offered: true) == nil)
    #expect(ask(share(.on, location: .off), answered: true) == nil)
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

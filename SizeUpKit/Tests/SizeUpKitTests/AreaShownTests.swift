import Foundation
import Testing
@testable import SizeUpKit

@Test func theLocationCardsAndTheDutyCardAreNeverUpOnTheSameDay() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let now = Date(timeIntervalSince1970: 1_700_000_000), earlier = now.addingTimeInterval(-3600), yesterday = now.addingTimeInterval(-86400)
    func due(askable: Bool = true, quiet: Bool = true, alerts: Bool = true, rig: RigAsk? = nil, rigShown: Date? = nil) -> Bool {
        DutyAsk.isDue(isAskable: askable, isQuiet: quiet, isAlertsAsked: alerts, rig: rig, rigShown: rigShown, now: now, calendar: calendar)
    }
    #expect(due() && due(rigShown: yesterday))
    #expect(!due(askable: false) && !due(quiet: false) && !due(alerts: false) && !due(rig: .share) && !due(rigShown: earlier))
    #expect(DutyAsk.holdsRig(dutyShown: earlier, now: now, calendar: calendar))
    #expect(!DutyAsk.holdsRig(dutyShown: yesterday, now: now, calendar: calendar) && !DutyAsk.holdsRig(dutyShown: nil, now: now, calendar: calendar))
}

@Test func theStreamSaysWhenTheAreaChanged() {
    var reader = NewsReader()
    #expect(reader.take("event: area") == nil)
    #expect(reader.take("data: {}") == .area)
}

@Test func aLookThatCannotTellInTheAreaByItselfIsNotNewlyFound() {
    let house = Presence.Region(id: "example-1", kind: .firehouse, latitude: 10, longitude: 20, radius: 200)
    let area = Presence.Region(id: "area", kind: .area, latitude: 10, longitude: 20.1, radius: 3000)
    var presence = Presence()
    let start = Tap(boot: "a", clock: 0, wall: .now), later = Tap(boot: "a", clock: 7200, wall: .now)
    presence.watch([house, area], at: start)
    presence.heard(house.key, inside: false, at: start)
    presence.heard(area.key, inside: true, at: start)
    // At the area's edge, and surely out of the firehouse: "in the area" is only what was known before.
    let edge = Presence.Fix(latitude: 10, longitude: 20.1 + 3000 / (111_320 * cos(10 * .pi / 180)), accuracy: 30)
    presence.saw(edge, at: later)
    #expect(presence.report(at: later)?.ageSeconds == 7200)
    presence.saw(Presence.Fix(latitude: 10, longitude: 20.1, accuracy: 10), at: later)
    #expect(presence.report(at: later)?.ageSeconds == 0)
}

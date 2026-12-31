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

private let station = Presence.Region(id: "example-1", kind: .firehouse, latitude: 10, longitude: 20, radius: 200)
private let town = Presence.Region(id: "area", kind: .area, latitude: 10, longitude: 20, radius: 3000)
private func moment(_ minutes: Double) -> Tap { Tap(boot: "a", clock: minutes * 60, wall: Date(timeIntervalSince1970: 1_700_000_000 + minutes * 60)) }
private func there(_ speed: Double? = 0, age: TimeInterval = 0) -> Presence.Fix { Presence.Fix(latitude: 10, longitude: 20, accuracy: 10, speed: speed, age: age) }
/// Out of the firehouse, well inside the area.
private let downTown = Presence.Fix(latitude: 10.01, longitude: 20, accuracy: 10)

private func watching(inside: Bool) -> Presence {
    var presence = Presence()
    presence.watch([station, town], at: moment(0))
    presence.heard(station.key, inside: inside, at: moment(0))
    presence.heard(town.key, inside: true, at: moment(0))
    return presence
}

@Test func aWakesLookNeverStartsAStayAlsoNotThroughLaterNews() {
    var presence = watching(inside: false)
    presence.saw(there(), by: .woken, at: moment(30))
    #expect(presence.report(at: moment(30)) == .init(inside: true, at: "", forSeconds: 1800, ageSeconds: 1800))
    presence.heard(town.key, inside: true, at: moment(31))
    #expect(presence.report(at: moment(31))?.at == "")
}

@Test func aWakesLookRepeatsTheStaySaidAndSaysWhenItIsOver() {
    var presence = watching(inside: true)
    presence.saw(there(), by: .woken, at: moment(60))
    #expect(presence.report(at: moment(60)) == .init(inside: true, at: "example-1", forSeconds: 3600, ageSeconds: 0))
    presence.saw(downTown, by: .woken, at: moment(70))
    #expect(presence.report(at: moment(70)) == .init(inside: true, at: "", forSeconds: 0, ageSeconds: 0))
    // (nor is a stay just left taken up again by a wake)
    presence.saw(there(), by: .woken, at: moment(72))
    #expect(presence.report(at: moment(72))?.at == "")
}

@Test(arguments: [Double?.some(10), Double?.some(2.1), nil]) func aLookThatDoesNotShowAPhoneStandingStillStartsNoStay(speed: Double?) {
    var presence = watching(inside: false)
    presence.saw(there(speed), at: moment(30))
    // (with no speed it may be standing there: nothing is said of firehouses then, rather than "at none")
    let said: String? = speed == nil ? nil : ""
    #expect(presence.report(at: moment(30))?.at == said && presence.report(at: moment(30))?.inside == true)
    presence.heard(town.key, inside: true, at: moment(31))
    #expect(presence.report(at: moment(31))?.at == said)
    // A stay already there is still said by it.
    var staying = watching(inside: true)
    staying.saw(there(speed), at: moment(30))
    #expect(staying.report(at: moment(30))?.at == "example-1" && staying.report(at: moment(30))?.ageSeconds == 0)
    presence.saw(there(2), at: moment(40))
    #expect(presence.report(at: moment(40))?.at == "example-1")
}

@Test(arguments: [Presence.Look.opened, .woken]) func leavingIsSaidAlsoAtTheEdgeOfTheArea(look: Presence.Look) {
    let edge = Presence.Region(id: "edge", kind: .area, latitude: 10, longitude: 20.1, radius: 3000)
    var presence = Presence()
    presence.watch([station, edge], at: moment(0))
    presence.heard(station.key, inside: true, at: moment(0))
    presence.heard(edge.key, inside: true, at: moment(0))
    presence.saw(.init(latitude: 10, longitude: 20.1 + 3000 / (111_320 * cos(10 * .pi / 180)), accuracy: 30), by: look, at: moment(60))
    #expect(presence.report(at: moment(60))?.at == "")
}

@Test func whatALookFindsIsAsOldAsItsFixAndWithNoCirclesItFindsNothing() {
    var presence = watching(inside: true)
    presence.saw(there(age: 40), by: .woken, at: moment(60))
    #expect(presence.report(at: moment(60))?.ageSeconds == 40)
    var none = Presence()
    none.saw(there(), at: moment(1))
    #expect(none == Presence())
}

@Test func whatKeepsAutomaticDutyFromWorkingIsSaidUntilClosedForTheDay() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let now = Date(timeIntervalSince1970: 1_767_200_400)          // 17:00
    func isDue(_ need: DutyLack?, quiet: Bool = true, closed: TimeInterval? = nil) -> Bool {
        DutyAsk.isNeedDue(need, isQuiet: quiet, closed: closed.map { now.addingTimeInterval(-$0) }, now: now, calendar: calendar)
    }
    #expect(isDue(.location(.always)) && isDue(.location(.precise)) && isDue(.location(.allowed)) && isDue(.refresh))
    #expect(!isDue(nil) && !isDue(.refresh, quiet: false))
    #expect(!isDue(.location(.always), closed: 3600) && isDue(.location(.always), closed: 24 * 3600))
}

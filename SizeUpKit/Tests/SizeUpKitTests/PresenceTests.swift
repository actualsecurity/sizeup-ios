import Foundation
import Testing
@testable import SizeUpKit

private func tap(_ minutes: Double, boot: String = "a") -> Tap { Tap(boot: boot, clock: minutes * 60, wall: Date(timeIntervalSince1970: 1_000_000 + minutes * 60)) }

// Invented places: two firehouses close together, one far off, one circle for the area.
private let one = Presence.Region(id: "example-1", kind: .firehouse, latitude: 10.000, longitude: 20, radius: 200)
private let two = Presence.Region(id: "example-2", kind: .firehouse, latitude: 10.003, longitude: 20, radius: 200)
private let far = Presence.Region(id: "example-3", kind: .firehouse, latitude: 10.020, longitude: 20, radius: 200)
private let area = Presence.Region(id: "area", kind: .area, latitude: 10.01, longitude: 20, radius: 3000)

/// Everything watched, the phone outside all of it at minute 0.
private func outside(home: String? = nil) -> Presence {
    var presence = Presence()
    presence.watch([one, two, far, area], at: tap(0))
    presence.home = home
    for region in [one, two, far, area] { presence.heard(region.key, inside: false, at: tap(0)) }
    return presence
}

@Test func nothingIsSaidUntilItIsSure() {
    var presence = Presence()
    presence.watch([one, area], at: tap(0))
    #expect(presence.report(at: tap(0)) == nil)
    presence.heard(one.key, inside: false, at: tap(0))
    #expect(presence.report(at: tap(0)) == nil)
    presence.heard(area.key, inside: true, at: tap(1))
    #expect(presence.report(at: tap(1)) == .init(inside: true, at: "", forSeconds: 60, ageSeconds: 0))
}

@Test func inTheAreaAndOutside() throws {
    var presence = outside()
    #expect(presence.report(at: tap(0))?.inside == false)
    presence.heard(area.key, inside: true, at: tap(1))
    #expect(presence.report(at: tap(2)) == .init(inside: true, at: "", forSeconds: 120, ageSeconds: 60))
}

@Test func arrivingAndLeavingCarryTheirTimes() {
    var presence = outside()
    presence.heard(far.key, inside: true, at: tap(10))
    #expect(presence.report(at: tap(12)) == .init(inside: true, at: "example-3", forSeconds: 120, ageSeconds: 120))
    presence.heard(far.key, inside: false, at: tap(100))
    #expect(presence.report(at: tap(101))?.at == "")
    #expect(presence.report(at: tap(101))?.forSeconds == 60)
}

@Test func aShortWanderIsTheSameStayAndALongOneIsNot() {
    var presence = outside()
    presence.heard(far.key, inside: true, at: tap(10))
    presence.heard(far.key, inside: false, at: tap(60))
    presence.heard(far.key, inside: true, at: tap(65))
    #expect(presence.report(at: tap(70))?.forSeconds == 3600.0)
    presence.heard(far.key, inside: false, at: tap(70))
    presence.heard(far.key, inside: true, at: tap(85))
    #expect(presence.report(at: tap(85))?.forSeconds == 0)
}

@Test func betweenTwoTheHomeFirehouseElseNone() {
    var home = outside(home: "example-2"), none = outside()
    for region in [one, two] {
        home.heard(region.key, inside: true, at: tap(1))
        none.heard(region.key, inside: true, at: tap(1))
    }
    #expect(home.report(at: tap(1))?.at == "example-2")
    #expect(none.report(at: tap(1))?.at == "" && none.report(at: tap(1))?.inside == true)
}

@Test func aClearFixBeatsTheHomeFirehouseAndAPoorOneDoesNot() {
    for (accuracy, expected) in [(10.0, "example-1"), (400.0, "example-2")] {
        var presence = outside(home: "example-2")
        presence.heard(one.key, inside: true, at: tap(1))
        presence.heard(two.key, inside: true, fix: .init(latitude: 10.000, longitude: 20, accuracy: accuracy), at: tap(1))
        #expect(presence.report(at: tap(1))?.at == expected)
    }
}

@Test func aCountedStayIsKeptWhileItCouldStillBeThatOne() {
    var presence = outside(home: "example-2")
    presence.heard(one.key, inside: true, at: tap(1))
    presence.heard(two.key, inside: true, at: tap(30))
    #expect(presence.report(at: tap(30))?.at == "example-1")
}

/// Counted at one, away from both for a moment, then one look finds it in its circle and the home one's.
@Test(arguments: [(30.0, "example-1", 2040.0), (3.0, "example-2", 0.0)]) func aCountedStayJustLeftIsNotLostToTheHomeFirehouse(left: Double, at: String, for seconds: Double) {
    var presence = outside(home: "example-2")
    presence.heard(one.key, inside: true, at: tap(1))
    presence.heard(one.key, inside: false, at: tap(1 + left))
    presence.saw(.init(latitude: 10.0015, longitude: 20, accuracy: 20), at: tap(7 + left - 2))
    #expect(presence.report(at: tap(7 + left - 2))?.at == at)
}

@Test func withNoHomeKnownAStayJustLeftIsNotTakenUpBetweenTwo() {
    var presence = outside()
    presence.heard(one.key, inside: true, at: tap(1))
    presence.heard(one.key, inside: false, at: tap(30))
    presence.saw(.init(latitude: 10.0015, longitude: 20, accuracy: 20), at: tap(35))
    #expect(presence.report(at: tap(35))?.at == "")
}

@Test func notKnowingIsNotLeaving() {
    var presence = outside()
    presence.heard(area.key, inside: true, at: tap(1))
    presence.heard(far.key, inside: true, at: tap(1))
    presence.heard(far.key, inside: nil, at: tap(20))
    #expect(presence.report(at: tap(20))?.at == "example-3")
}

@Test func aLookSaysOnlyWhatItIsSureOf() {
    var presence = outside()
    presence.saw(.init(latitude: 10.020, longitude: 20, accuracy: 20), at: tap(5))
    #expect(presence.report(at: tap(5))?.at == "example-3")
    // At the edge of that circle, give or take: nothing changes of it.
    presence.saw(.init(latitude: 10.0218, longitude: 20, accuracy: 100), at: tap(30))
    #expect(presence.report(at: tap(30))?.at == "example-3")
    presence.saw(.init(latitude: 10.020, longitude: 20, accuracy: 5000), at: tap(40))
    // (nor is the stay newly found by the look that couldn't tell of it)
    #expect(presence.report(at: tap(40))?.ageSeconds == 2100.0)
}

@Test func itOutlastsTheAppAndARestart() throws {
    var presence = outside()
    presence.heard(far.key, inside: true, at: tap(1))
    var again = try JSONDecoder().decode(Presence.self, from: JSONEncoder().encode(presence))
    #expect(again == presence)
    again.watch([one, two, far, area], at: tap(2))
    // (after a restart the steady clock starts over: the time of day has to do)
    #expect(again.report(at: Tap(boot: "b", clock: 3, wall: tap(61).wall))?.forSeconds == 3600.0)
}

@Test func aFirehouseTakenOffTheListIsLeft() {
    var presence = outside()
    presence.heard(far.key, inside: true, at: tap(1))
    presence.watch([one, two, area], at: tap(9))
    #expect(presence.report(at: tap(10)) == .init(inside: false, at: "", forSeconds: 60, ageSeconds: 9 * 60))
}

@Test func forgettingLeavesNothing() {
    var presence = outside()
    presence.heard(far.key, inside: true, at: tap(1))
    presence.forget()
    #expect(presence == Presence() && presence.report(at: tap(2)) == nil)
}

@Test func onlyTheseFieldsAreSent() throws {
    var presence = outside()
    presence.heard(far.key, inside: true, at: tap(1))
    let body = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(presence.report(at: tap(2)))) as? [String: Any])
    #expect(Set(body.keys) == ["inside", "at", "for_s", "age_s"])
}

@Test func aLookThatCannotTellAboutTheStayDoesNotMakeItNew() {
    var presence = Presence()
    presence.watch([one, area], at: tap(0))
    presence.heard(one.key, inside: true, at: tap(0))
    // Deep in the area, and too coarse to say anything of the firehouse's circle.
    presence.saw(.init(latitude: 10.0017, longitude: 20, accuracy: 100), at: tap(600))
    #expect(presence.report(at: tap(600))?.ageSeconds == 36_000)
}

@Test func whereTheyWereIsDroppedAfterTenMinutes() throws {
    var presence = Presence()
    presence.watch([one, area], at: tap(0))
    presence.heard(one.key, inside: true, at: tap(0))
    presence.heard(one.key, inside: false, at: tap(30))
    #expect(String(decoding: try JSONEncoder().encode(presence), as: UTF8.self).contains("\"left\""))
    presence.drop(at: tap(40))
    #expect(!String(decoding: try JSONEncoder().encode(presence), as: UTF8.self).contains("\"left\""))
}

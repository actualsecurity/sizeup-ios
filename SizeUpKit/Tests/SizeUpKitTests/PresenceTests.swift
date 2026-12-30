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
@Test(arguments: [(30.0, "example-1", 2040.0), (1.0, "example-2", 0.0)]) func aCountedStayJustLeftIsNotLostToTheHomeFirehouse(left: Double, at: String, for seconds: Double) {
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

@Test func whatIOSHasOnRecordIsTakenOnlyWhereNothingIsKnown() {
    var presence = Presence()
    presence.watch([one, area], at: tap(0))
    let first = presence.recorded(area.key, inside: true, at: tap(1)), second = presence.recorded(one.key, inside: true, at: tap(0))
    #expect(first && second)
    // (as old as iOS says it is, and never older than what was found already)
    #expect(presence.report(at: tap(3)) == .init(inside: true, at: "example-1", forSeconds: 180, ageSeconds: 120))
    presence.heard(one.key, inside: false, at: tap(4))
    let again = presence.recorded(one.key, inside: true, at: tap(1))
    #expect(!again)
    #expect(presence.report(at: tap(4))?.at == "")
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

// Standing still or indoors iOS gives no speed. Invented places.

/// A second.
private func at(_ seconds: Double) -> Tap { tap(seconds / 60) }

/// So many metres north of the first firehouse.
private func north(_ metres: Double, speed: Double? = nil, accuracy: Double = 10) -> Presence.Fix {
    .init(latitude: 10 + metres / 111_320, longitude: 20, accuracy: accuracy, speed: speed)
}

/// Watched, and nothing known: the first look, or the first after off and on.
private func unknown(_ regions: [Presence.Region] = [one, area], home: String? = nil) -> Presence {
    var presence = Presence()
    presence.watch(regions, at: at(0))
    presence.home = home
    return presence
}

@Test func atAFirehouseWithNoSpeedIsInTheAreaAndNothingOfFirehouses() {
    var presence = unknown()
    presence.saw(north(0), at: at(1))
    #expect(presence.report(at: at(1)) == .init(inside: true, at: nil, forSeconds: nil, ageSeconds: 0))
}

@Test(arguments: [0.0, 1.4]) func atAFirehouseWithASpeedOnFootIsThere(speed: Double) {
    var presence = unknown()
    presence.saw(north(0, speed: speed), at: at(1))
    #expect(presence.report(at: at(1))?.at == "example-1" && presence.report(at: at(1))?.inside == true)
}

@Test func awayFromEveryFirehouseWithNoSpeedIsAtNone() {
    var presence = unknown()
    presence.saw(north(-500), at: at(1))
    #expect(presence.report(at: at(1))?.inside == true && presence.report(at: at(1))?.at == "")
}

@Test func saidAtNoneBeforeAndNowAtAFirehouseWithNoSpeedItSaysNothingOfFirehouses() {
    var presence = unknown()
    presence.saw(north(-500), at: at(1))
    presence.saw(north(0), at: at(300))
    #expect(presence.report(at: at(300)) == .init(inside: true, at: nil, forSeconds: nil, ageSeconds: 0))
}

@Test func twoLooksSomeSecondsApartAtOneSpotAreAnArrivalCountedFromTheFirst() {
    var presence = unknown()
    presence.saw(north(0), at: at(0))
    presence.saw(north(6), at: at(10))
    #expect(presence.report(at: at(10))?.at == nil)
    presence.saw(north(3), at: at(20))
    #expect(presence.report(at: at(20)) == .init(inside: true, at: "example-1", forSeconds: 20, ageSeconds: 0))
}

@Test func twoLooksFarApartInTimeAreNoPair() {
    var presence = unknown()
    presence.saw(north(0), at: at(0))
    presence.saw(north(0), at: at(3600))
    #expect(presence.report(at: at(3600))?.at == nil)
}

@Test func aWakesLooksArriveNowhereHoweverStill() {
    var presence = unknown()
    for second in [0.0, 20, 40] { presence.saw(north(0), by: .woken, at: at(second)) }
    #expect(presence.report(at: at(40)) == nil)
}

/// Looks every `every` seconds of one going north past the firehouse; every firehouse said of on the way.
private func passing(metresPerSecond: Double, every: Double, speed: Double? = nil) -> Set<String> {
    var presence = unknown()
    var said: Set<String> = []
    for second in stride(from: 0.0, through: 300 / metresPerSecond, by: every) {
        presence.saw(north(-150 + metresPerSecond * second, speed: speed), at: at(second))
        if let house = presence.report(at: at(second))?.at, !house.isEmpty { said.insert(house) }
    }
    return said
}

@Test(arguments: [1.0, 5, 15, 20]) func walkingPastWithNoSpeedIsNoArrival(every: Double) {
    #expect(passing(metresPerSecond: 1.4, every: every).isEmpty)
}

@Test(arguments: [1.0, 5, 15, 20]) func drivingPastIsNeverAnArrival(every: Double) {
    #expect(passing(metresPerSecond: 8, every: every).isEmpty)
    #expect(passing(metresPerSecond: 8, every: every, speed: 8).isEmpty)
}

@Test func aRedLightWithTheAppOpenEndsWithTheNextLookOutsideInUnderTwoMinutes() {
    var presence = unknown()
    for second in stride(from: 0.0, through: 90, by: 10) { presence.saw(north(50), at: at(second)) }
    let there = presence.report(at: at(90))
    #expect(there?.at == "example-1" && there?.forSeconds == 90)
    presence.saw(north(400, speed: 10), at: at(110))
    let after = presence.report(at: at(110))
    #expect(after?.at == "" && after?.forSeconds == 0)
    // (so the hub has a visit shorter than it takes to put someone on duty)
    #expect(110 < Presence.counted)
}

@Test func betweenTwoFirehousesAPairPicksTheNearerElseTheHomeOne() {
    for (metres, home, expected) in [(30.0, "example-2", "example-1"), (167.0, "example-2", "example-2")] {
        var presence = unknown([one, two, area], home: home)
        presence.saw(north(metres), at: at(0))
        presence.saw(north(metres), at: at(20))
        #expect(presence.report(at: at(20))?.at == expected)
    }
}

@Test func forgottenByOffOrASignOutItIsFoundAgainByTwoLooks() {
    var presence = unknown()
    presence.saw(north(0, speed: 0), at: at(0))
    presence.forget()
    presence.watch([one, area], at: at(5))
    presence.saw(north(0), at: at(6))
    #expect(presence.report(at: at(6)) == .init(inside: true, at: nil, forSeconds: nil, ageSeconds: 0))
    presence.saw(north(0), at: at(26))
    #expect(presence.report(at: at(26)) == .init(inside: true, at: "example-1", forSeconds: 20, ageSeconds: 0))
}

@Test func noPositionIsKept() throws {
    var presence = unknown()
    presence.saw(north(3), at: at(0))
    let kept = try JSONDecoder().decode(Presence.self, from: JSONEncoder().encode(presence))
    var again = kept
    again.saw(north(3), at: at(20))
    #expect(again.report(at: at(20))?.at == nil)
}

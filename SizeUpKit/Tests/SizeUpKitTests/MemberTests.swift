import Foundation
import Testing
@testable import SizeUpKit
import SizeUpAPI

@Test func outOfServiceIsOOSOnScreenAndInWordsAloud() {
    #expect(StatusWords.shown("Out of service") == "OOS" && StatusWords.spoken("OOS") == "Out of service")
    #expect(StatusWords.spoken("Out of service") == "Out of service")
    #expect(StatusWords.shown("Unmanned") == "Unmanned" && StatusWords.spoken("Available") == "Available")
}

/// What stands after a person's name (#111, as the website writes it).
struct MemberTests {
    private func member(_ name: String = "Alex Sample", unit: String? = "E99", callsign: String = "") -> Member {
        Member(.init(id: "7", name: name, callsign: callsign, primaryUnit: unit, rank: .init(id: "lt", short: "LT", name: "Lieutenant"),
                     quals: [.init(id: "ecc", short: "ECC", name: "Engine Company Chauffeur")]))
    }

    @Test func nameUnitRankThenQualifications() {
        #expect(member().written(isChief: false) == "Alex Sample E99 LT ECC")
        #expect(member().spoken(isChief: false) == "Alex Sample, E99, Lieutenant, Engine Company Chauffeur")
        #expect(member(unit: nil).written(isChief: false) == "Alex Sample LT ECC")
    }

    @Test func aChiefIsNameAndNumberOnly() {
        let chief = member(unit: "9901", callsign: "55")
        #expect(chief.written(isChief: true) == "Alex Sample 9901")
        #expect(chief.spoken(isChief: true) == "Alex Sample, 9901")
        // (no unit: nothing to be a chief by)
        #expect(member(unit: nil).written(isChief: true) == "Alex Sample LT ECC")
    }

    @Test func nothingIsSaidTwice() {
        #expect(member(callsign: " e99 ").after(isChief: false).callsign == "")
        #expect(member(callsign: "55").after(isChief: false).callsign == "55")
        #expect(member(callsign: "55").spoken(isChief: false) == "Alex Sample, E99, 55, Lieutenant, Engine Company Chauffeur")
        #expect(member(callsign: "55").spoken(isChief: false, callsign: false) == "Alex Sample, E99, Lieutenant, Engine Company Chauffeur")
        #expect(member("E99").after(isChief: false).unit == "")
    }

    @Test func someoneOnTheMapIsWrittenTheSameWay() throws {
        let said = Components.Schemas.RigPerson(person: .init(id: "7", name: "Alex Sample", callsign: "55", primaryUnit: "9901",
                                                             quals: [.init(id: "ecc", short: "ECC", name: "Engine Company Chauffeur")]),
                                               rig: .init(id: "3", name: "E99"), incidentId: "1042", place: .init(id: "a", name: "Example Engine Co. 1"),
                                               state: "on_way", lat: 41.5, lon: -73.5, at: 0, stale: false)
        var person = try #require(RigPerson(said))
        #expect(person.written == "Alex Sample 9901 ECC" && person.spoken == "Alex Sample, 9901, Engine Company Chauffeur")
        person.isChief = true
        #expect(person.written == "Alex Sample 9901")
    }
}

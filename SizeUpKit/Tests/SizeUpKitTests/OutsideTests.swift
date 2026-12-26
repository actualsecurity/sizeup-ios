import Foundation
import SizeUpAPI
import Testing
@testable import SizeUpKit

private let read = Date(timeIntervalSince1970: 1_767_225_600)
private var newYork: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    return calendar
}

private func around(_ changes: [String: Any] = [:]) throws -> Outside {
    let example = try #require(try fixture("SizeUp")["around"] as? [String: Any])
    guard case .known(let outside) = try surroundings(["around": example.merging(changes) { $1 }]).outside else {
        Issue.record("not known")
        throw CancellationError()
    }
    return outside
}

private func lines(_ outside: Outside, after: TimeInterval = 0) -> [OutsideLine] { outside.lines(now: read + after, calendar: newYork) }

private func nothing() throws -> Outside { try around(quiet()) }

private func quiet() -> [String: Any] {
    ["weather": NSNull(), "alerts": NSNull(), "rail": ["as_of": "", "items": [Any]()], "highways": NSNull(),
     "roads": ["checked_at": 1_767_225_600, "sources": ["511NY", "Thruway"], "way_in_checked": true, "items": [Any]()]]
}

@Test func theSurroundingsAreSaidHazardsFirstAndWeatherLast() throws {
    let said = lines(try around())
    #expect(said.map(\.kind) == [.alert, .road, .rail, .weather])
    #expect(said[0].text.hasPrefix("Winter Storm Warning until "))
    #expect(said[1].text == "2,100 ft · Example Ave")
    #expect(said[1].detail.hasPrefix("Road closed · Way in from Station 1 · until "))
    #expect(said[1].more.first == "Road closed: Example Ave between Sample St and Test St until 15:00 (511NY)")
    #expect(said[2].text == "Railroad 180 ft: Example Rail Line" && said[2].detail == "Overhead wires: treat as live")
    #expect(said[3].text == "Freezing 29°F · Light Snow · Wind NW 14 mph, gusts 27")
    #expect(said.allSatisfy { $0.isWarning })
}

@Test func nothingIsSaidInTheCardWhenThereIsNothingAndNoRoadIsEverCalledClear() throws {
    let none = try nothing()
    #expect(lines(none).isEmpty)
    #expect(none.quietLine(now: read, calendar: newYork) == "No closures reported by 511NY, Thruway")
    var unchecked = quiet()
    unchecked["roads"] = ["checked_at": 1_767_225_600, "sources": ["511NY"], "way_in_checked": false, "items": [Any]()]
    #expect(try around(unchecked).quietLine(now: read, calendar: newYork) == "Road closures not known")
    unchecked["roads"] = NSNull()
    #expect(try around(unchecked).quietLine(now: read, calendar: newYork) == "Road closures not known")
}

private func windy(_ mph: Int?, _ gust: Int?) throws -> Outside {
    var mild = quiet()
    mild["weather"] = ["observed_at": 1_767_225_600, "station": "KHPN",
                       "wind": ["mph": mph.map { $0 as Any } ?? NSNull(), "gust_mph": gust.map { $0 as Any } ?? NSNull(), "from_deg": 315, "from": "NW"],
                       "temp_f": 60, "temp_concern": "", "precipitation": ""]
    return try around(mild)
}

@Test func onlyAStrongWindIsInTheCard() throws {
    for (mph, gust, card) in [(14, 24, false), (15, nil, true), (6, 25, true), (nil, 24, false)] as [(Int?, Int?, Bool)] {
        let outside = try windy(mph, gust)
        #expect(lines(outside).isEmpty != card)
        #expect(outside.quietLine(now: read, calendar: newYork)?.contains("Wind") == !card)
    }
    #expect(try windy(6, nil).quietLine(now: read, calendar: newYork) == "No closures reported by 511NY, Thruway · Wind NW 6 mph")
    #expect(try windy(0, nil).quietLine(now: read, calendar: newYork)?.hasSuffix("· Wind calm") == true)
    #expect(lines(try windy(18, 27)).map(\.text) == ["Wind NW 18 mph, gusts 27"])
}

@Test func whatIsOldSaysFromWhen() throws {
    let outside = try around()
    #expect(lines(outside, after: 10 * 60).map(\.detail).allSatisfy { !$0.contains("As of") })
    let later = lines(outside, after: 2 * 3600)
    #expect([0, 1, 3].allSatisfy { later[$0].detail.hasPrefix("As of ") } && !later[2].detail.contains("As of"))
    #expect(try nothing().quietLine(now: read + 3600, calendar: newYork) == "No closures reported by 511NY, Thruway, as of 19:00")
}

@Test func theHubsTimesAreSaidIn24Hours() {
    #expect(Outside.in24Hours("Closed until 3:00 PM, from 12 a.m. to 12:30pm (511NY)") == "Closed until 15:00, from 00:00 to 12:30 (511NY)")
    #expect(Outside.in24Hours("Exit 21 Amity St until 09:15") == "Exit 21 Amity St until 09:15")
}

@Test func aHubWithoutItShowsNothingAndAReadThatFailedKeepsTheLast() throws {
    #expect(try surroundings(["around": NSNull()]).outside == .notKnown)
    let good = try surroundings()
    let failed = try surroundings(["around": NSNull(), "failed": ["around"]])
    #expect(failed.outside == .unread && !failed.isWhole && failed.keeping(good).outside == good.outside)
}

@Test func anAlertStillAheadSaysFromWhen() throws {
    var soon = quiet()
    soon["alerts"] = ["checked_at": 1_767_225_600,
                      "items": [["event": "Winter Storm Warning", "level": "warning", "until": NSNull(), "starts": 1_767_238_200]]]
    let outside = try around(soon)
    #expect(lines(outside).map(\.text) == ["Winter Storm Warning from 22:30"])
    #expect(lines(outside, after: 4 * 3600).map(\.text) == ["Winter Storm Warning"])
}

@Test func aDriveInNotCheckedIsNeverSpokenOfAsChecked() throws {
    let example = try #require(try fixture("SizeUp")["around"] as? [String: Any])
    var roads = try #require(example["roads"] as? [String: Any])
    roads["way_in_checked"] = false
    var near = try #require((roads["items"] as? [[String: Any]])?.first)
    (near["where"], near["stations"]) = ("near", [String]())
    for items in [[near], []] {
        roads["items"] = items
        let outside = try around(["roads": roads])
        let said = lines(outside).flatMap { [$0.text, $0.detail] + $0.more } + [outside.quietLine(now: read, calendar: newYork) ?? ""]
        #expect(!said.contains { $0.localizedCaseInsensitiveContains("way in") || $0.contains("No closures") })
    }
}

@Test func aDayFarOffIsSaidByItsDate() throws {
    var far = quiet()
    let until = { (days: Double) in ["checked_at": 1_767_225_600, "items": [["event": "Flood Watch", "level": "watch",
                                     "until": 1_767_225_600 + days * 86400, "starts": NSNull()] as [String: Any]]] as [String: Any] }
    for (days, said) in [(5.0, "Flood Watch until Mon 19:00"), (6.0, "Flood Watch until Jan 6 19:00"), (21.0, "Flood Watch until Jan 21 19:00")] {
        far["alerts"] = until(days)
        #expect(lines(try around(far)).map(\.text) == [said])
    }
}

@Test func whatHasEndedIsNotShownFromAKeptAnswer() throws {
    var kept = quiet()
    kept["alerts"] = ["checked_at": 1_767_225_600,
                      "items": [["event": "Flood Watch", "level": "watch", "until": 1_767_229_200, "starts": NSNull()] as [String: Any]]]
    let example = try #require(try fixture("SizeUp")["around"] as? [String: Any])
    var roads = try #require(example["roads"] as? [String: Any])
    var road = try #require((roads["items"] as? [[String: Any]])?.first)
    road["until"] = 1_767_229_200
    roads["items"] = [road]
    kept["roads"] = roads
    let outside = try around(kept)
    #expect(lines(outside).map(\.kind) == [.alert, .road])
    #expect(lines(outside, after: 2 * 3600).isEmpty)
}

@Test func aDriveInNotCheckedIsReadAgainSoonAFewTimes() throws {
    var quietRoads = quiet()
    quietRoads["roads"] = ["checked_at": 1_767_225_600, "sources": ["511NY"], "way_in_checked": false, "items": [Any]()]
    let unchecked = Known.known(try around(quietRoads)), checked = Known.known(try nothing())
    var pace = SurroundingsPace()
    #expect((0..<6).map { _ in pace.pause(isWhole: true, outside: unchecked) } == [5, 5, 5, 5, 60, 60].map { .seconds($0) })
    #expect(pace.pause(isWhole: true, outside: checked) == .seconds(60))
    #expect(pace.pause(isWhole: true, outside: unchecked) == .seconds(5))
    #expect(pace.pause(isWhole: false, outside: checked) == .seconds(5))
}

@Test func aClosedRoadRanksAboveAnAdvisoryAndAnUncheckedDriveInIsSaid() throws {
    let example = try #require(try fixture("SizeUp")["around"] as? [String: Any])
    var roads = try #require(example["roads"] as? [String: Any])
    roads["way_in_checked"] = false
    let outside = try around(["roads": roads, "alerts": ["checked_at": 1_767_225_600,
        "items": [["event": "Wind Advisory", "level": "advisory", "until": NSNull(), "starts": NSNull()] as [String: Any]]]])
    let said = lines(outside)
    #expect(said.prefix(3).map(\.kind) == [.road, .alert, .road])
    #expect(said[2].text == "Drive in not checked yet")
}

@Test func aLookedUpPlaceSaysNothingOfRoadsOrWeather() throws {
    let data = try JSONSerialization.data(withJSONObject: fixture("PlaceSizeUp"))
    let place = PlaceSizeUp(try JSONDecoder().decode(Components.Schemas.PlaceSizeUp.self, from: data))
    #expect(place.around.outside == .notKnown)
}

import Foundation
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
    #expect(said[1].detail == "On the way in from Station 1")
    #expect(said[2].text == "Railroad 180 ft: Example Rail Line" && said[2].detail == "Overhead wires: treat as live")
    #expect(said[3].text == "Freezing 29°F · Light Snow · Wind 14 mph from NW, gusts 27")
    #expect(said.allSatisfy { $0.isWarning })
}

@Test func nothingIsSaidWhenThereIsNothingAndNoRoadIsEverCalledClear() throws {
    let none = try around(quiet())
    #expect(lines(none).isEmpty)
    #expect(none.roadsNote(now: read, calendar: newYork) == "No closures reported by 511NY, Thruway")
    var unchecked = quiet()
    unchecked["roads"] = ["checked_at": 1_767_225_600, "sources": ["511NY"], "way_in_checked": false, "items": [Any]()]
    #expect(try around(unchecked).roadsNote(now: read, calendar: newYork) == nil)
    unchecked["roads"] = NSNull()
    #expect(try around(unchecked).roadsNote(now: read, calendar: newYork) == "Road closures not known")
}

@Test func whatIsOldSaysFromWhen() throws {
    let outside = try around()
    #expect(lines(outside, after: 10 * 60).map(\.detail).allSatisfy { !$0.contains("As of") })
    let later = lines(outside, after: 2 * 3600)
    #expect([0, 1, 3].allSatisfy { later[$0].detail.contains("As of ") } && !later[2].detail.contains("As of"))
    let none = try nothing()
    #expect(none.roadsNote(now: read + 3600, calendar: newYork) == "No closures reported by 511NY, Thruway, as of 19:00")
}

@Test func aCalmDryMildDayIsOneQuietLine() throws {
    var mild = quiet()
    mild["weather"] = ["observed_at": 1_767_225_600, "station": "KHPN", "wind": ["mph": 0, "gust_mph": NSNull(), "from_deg": NSNull(), "from": ""],
                       "temp_f": 60, "temp_concern": "", "precipitation": ""]
    let said = lines(try around(mild))
    #expect(said.map(\.text) == ["Wind calm"] && said.first?.isWarning == false)
}

@Test func aHubWithoutItShowsNothingAndAReadThatFailedKeepsTheLast() throws {
    #expect(try surroundings(["around": NSNull()]).outside == .notKnown)
    let good = try surroundings()
    let failed = try surroundings(["around": NSNull(), "failed": ["around"]])
    #expect(failed.outside == .unread && !failed.isWhole && failed.keeping(good).outside == good.outside)
}

import Foundation
import HTTPTypes
import Testing
@testable import SizeUpKit

/// An open one from the hub's time 900, with `changes`.
private func one(_ changes: [String: Any] = [:]) throws -> [String: Any] {
    try fixture("Prealert").filter { !["ended_at", "end_code", "end_text"].contains($0.key) }
        .merging(["status": "open", "at": 900.0, "incident_id": NSNull()]) { $1 }.merging(changes) { $1 }
}

private func ended(_ at: Double, _ changes: [String: Any] = [:]) throws -> [String: Any] {
    try one(["status": "ended", "ended_at": at, "end_code": "landed", "end_text": "Aircraft landed"].merging(changes) { $1 })
}

/// The hub's snapshot at its time 1000.
private func board(_ prealerts: [[String: Any]]?) async throws -> HubClient.Board {
    var json: [String: Any] = ["incidents": [Any](), "units": [Any](), "alarms": [Any](), "server_time": 1000, "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b"]
    json["prealerts"] = prealerts
    return try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().board()
}

private func rows(_ items: [[String: Any]], after: Int = 0, calls: Set<SizeUp.ID> = [], alarms: Set<Alarm.ID> = []) async throws -> (above: [HeardAlerts.Row], earlier: [HeardAlerts.Row]) {
    let list = try #require(try await board(items).heardAlerts)
    return list.rows(at: list.heard + .seconds(after), calls: calls, alarms: alarms)
}

@Test func anOlderHubSaysNothingOfThem() async throws {
    #expect(try await board(nil).heardAlerts == nil)
    #expect(try await board([]).heardAlerts?.items.isEmpty == true)
}

@Test func anOpenOneStandsAboveTheCallsUntilItHasOne() async throws {
    let row = try #require(try await rows([one()]).above.first)
    #expect(row.id == "aircraft:12" && row.alert.title == "HPN Alert 1 · standby" && row.alert.source == "60 Control")
    #expect(row.alert.isAirport && row.alert.isOpen && row.alert.ending.isEmpty && row.unread == nil)
    let tied = try await rows([one(["incident_id": "1042"])], calls: ["1042"])
    #expect(tied.above.isEmpty && tied.earlier.map(\.id) == ["aircraft:12"])
    // (nor after that call was closed)
    let closed = try await rows([one(["incident_id": "1042"])])
    #expect(closed.above.isEmpty && closed.earlier.count == 1)
}

@Test func howItEndedIsSaidBrieflyAndStaysFindableForADay() async throws {
    let now = try await rows([ended(990)])
    #expect(now.above.first?.alert.ending == "Aircraft landed" && now.earlier.isEmpty)
    #expect(try await rows([ended(990)], after: 289).above.count == 1)
    let later = try await rows([ended(990)], after: 291)
    #expect(later.above.isEmpty && later.earlier.count == 1)
    // (its call is there: that is what became of it)
    let call = try await rows([ended(990, ["status": "accepted", "incident_id": "1042"])], calls: ["1042"])
    #expect(call.above.isEmpty && call.earlier.count == 1)
    let old = try await rows([ended(1000 - 24 * 3600)])
    #expect(old.above.isEmpty && old.earlier.isEmpty)
}

@Test func aStatusOfALaterHubIsAnEnd() async throws {
    let row = try #require(try await rows([one(["status": "something new"])]).earlier.first)
    #expect(!row.alert.isOpen && row.alert.ending.isEmpty)
}

@Test func oldNewsIsMarkedAndDoesNotStandAboveTheCalls() async throws {
    #expect(try await rows([one()], after: 29).above.first?.unread == nil)
    #expect(try await rows([one()], after: 47).above.first?.unread == 40)
    let gone = try await rows([one()], after: 300)
    #expect(gone.above.isEmpty && gone.earlier.first?.unread == 300)
}

@Test func theOneAnAlarmSaysOverTheScreenIsNotARowToo() async throws {
    let item = try one(["alarm_id": "7"])
    let said = try await rows([item], alarms: ["7"])
    #expect(said.above.isEmpty && said.earlier.isEmpty)
    #expect(try await rows([item], alarms: ["8"]).above.count == 1)
}

private func detail(_ changes: [String: Any] = [:]) async throws -> (HeardDetail, FakeHub) {
    let fake = FakeHub(200, try JSONSerialization.data(withJSONObject: fixture("PrealertDetail").merging(changes) { $1 }))
    return (try #require(try await fake.client().heardAlert("aircraft:12", since: "\"0a\"")).detail, fake)
}

@Test func whatWasHeardIsToldApartFromWhatCameAfter() async throws {
    let (read, fake) = try await detail()
    #expect(read.radio.map(\.id) == ["example-2", "example-1"])          // (the latest first)
    #expect(read.heard.map(\.id) == ["example-1"] && read.after.map(\.id) == ["example-2"])
    #expect(read.radio.map(\.hasAudio) == [true, true])
    let plane = try #require(read.aircraft.first)
    #expect(plane.name == "N100EX · C560" && plane.whereabouts == "4.2 NM from HPN · 1,400 ft" && plane.match == "ADS-B match 92%" && plane.asOf != nil)
    #expect(read.following == .init(channel: "60 Control", key: "p25:county:301") && read.moved == nil && read.isRadioOpen)
    #expect(read.place.isEmpty && read.facts.map(\.label) == ["Confidence", "Alert"] && read.facts.first?.text == "High · 100%")
    let asked = try #require(await fake.asked)
    #expect(asked.headerFields[.ifNoneMatch] == "\"0a\"")
    #expect(asked.path?.removingPercentEncoding == "/api/v1/prealerts/aircraft:12")
}

@Test func whatTheHubDoesNotSayIsNotMadeUp() async throws {
    let place: [String: Any] = ["label": "Example Ave", "town": "Sampletown", "lat": NSNull(), "lon": NSNull(), "radius_m": NSNull(), "approximate": true]
    let (read, _) = try await detail(["place": place, "following": ["channel": "FG9", "channel_key": "", "since": 5],
                                      "moved": ["channel": "FG9", "at": 5, "how": "something new"]])
    #expect(read.place == "Example Ave · Sampletown" && read.isPlaceApproximate)
    #expect(read.liveKey == nil && read.moved?.channel == "FG9" && read.point == nil && read.ring.isEmpty)
    // (left out: the status decides)
    var json = try fixture("PrealertDetail")
    json["radio_open"] = nil
    for (status, isOpen) in [("open", true), ("ended", false)] {
        json["status"] = status
        let answer = try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().heardAlert("aircraft:12", since: nil)
        #expect(answer?.detail.isRadioOpen == isOpen)
    }
}

@Test func anUnconfirmedPlaceIsAnAreaAndNeverASpot() async throws {
    func reach(_ radius: Any, approximate: Bool) async throws -> Double {
        let place: [String: Any] = ["label": "Example Ave", "town": "", "lat": 41.0, "lon": -73.6, "radius_m": radius, "approximate": approximate]
        let (read, _) = try await detail(["place": place])
        return try #require(read.ring.first).latitude - 41.0
    }
    #expect(try await abs(reach(400, approximate: true) * 111_320 - 400) < 1)
    #expect(try await abs(reach(NSNull(), approximate: true) * 111_320 - 150) < 1)
    #expect(try await reach(NSNull(), approximate: false) * 111_320 < 20)
}

@Test func unchangedIsNothingNewAndMissingIsNotServed() async throws {
    #expect(try await FakeHub(304).client().heardAlert("aircraft:12", since: "\"0a\"") == nil)
    await #expect(throws: HubFailure.notServed) {
        _ = try await FakeHub(404, Data(#"{"error":{"code":"not_found","message":"y"}}"#.utf8)).client().heardAlert("radio:1", since: nil)
    }
}

@Test func oneNearACallStandsAboveTheCallsAndOnThatCallsPage() async throws {
    let item = try one(["id": "radio:5", "source": "intel", "near_incident_id": "1042"])
    let list = try #require(try await board([item, one()]).heardAlerts)
    #expect(list.rows(at: list.heard, calls: ["1042"]).above.map(\.alert.nearID) == ["1042", nil])
    #expect(list.near("1042", at: list.heard).map(\.id) == ["radio:5"] && list.near("1041", at: list.heard).isEmpty)
    // (old news doesn't stand there as if it were now)
    #expect(list.near("1042", at: list.heard + .seconds(300)).isEmpty)
}

@Test func anAircraftsEmergencyIsFoundByItsAlarm() async throws {
    let list = try #require(try await board([one(["alarm_id": "7"])]).heardAlerts)
    #expect(list.id(for: "aircraft:squawk-7") == "aircraft:12" && list.id(for: "aircraft:squawk-8") == nil)
    #expect(list.id(for: "aircraft:12") == "aircraft:12" && HeardAlerts.empty.id(for: "radio:5") == "radio:5")
}

@Test func itsPushOpensIt() throws {
    func isHeard(_ changes: [String: Any]) throws -> Bool {
        let facts: [String: Any] = ["at": 1.0, "id": "aircraft:7", "kind": "aircraft"].merging(changes) { $1 }
        return try #require(PushAlert(title: "", body: "", userInfo: ["sizeup": facts])).isHeard
    }
    for changes in [[:], ["id": "radio:55", "kind": "radio"], ["id": "aircraft:squawk-7"]] as [[String: Any]] { #expect(try isHeard(changes)) }
    for changes in [["test": true], ["id": "test:55", "kind": "radio"], ["id": "prealert:5", "kind": "prealert"]] as [[String: Any]] {
        let isOne = try isHeard(changes)
        #expect(!isOne)
    }
}

/// What the hub answers to a read of one: under `id`, at its time `at`.
private func answer(_ id: String, at: Double, _ changes: [String: Any] = [:]) async throws -> (detail: HeardDetail, mark: String?) {
    (try await detail(["id": id, "server_time": at].merging(changes) { $1 }).0, "\"0b\"")
}

private func list(_ items: [[String: Any]]) async throws -> HeardAlerts { try #require(try await board(items).heardAlerts) }

@MainActor @Test func aChangeOfWhoMaySeeThemIsReadFromTheListAlone() async throws {
    var reader = NewsReader(), pressing = PressingNews(), book = HeardBook()
    _ = reader.take("event: change")
    let word = reader.take(#"data: {"seq":1,"epoch":"e","kind":"prealert","id":"access","rev":"","at":1,"server_time":1}"#)
    let news = try #require(word)
    #expect(news == .changed(kind: "prealert", id: "access"))
    let isPressing = pressing.isPressing(news, listed: [])
    #expect(!isPressing)
    // The list then has what this person may see; "access" is none of them.
    _ = book.take(try await list([one(), one(["id": "radio:5"])]))
    let again = book.take(try await list([one()]))
    #expect(again == ["radio:5"])
    #expect(book.list.items.map(\.id) == ["aircraft:12"] && book.alert("access") == nil && book.details.isEmpty)
}

@Test func oneAnsweredUnderAnotherIdGoesOnByThatAndIsSaidOnce() async throws {
    var book = HeardBook()
    // (its push was tapped before anything was read)
    #expect(book.id(for: "radio:5") == "radio:5")
    book.take(try await answer("aircraft:12", at: 900), for: "radio:5", at: .now)
    #expect(book.id(for: "radio:5") == "aircraft:12" && book.alert("aircraft:12") != nil && book.failures.isEmpty)
    #expect(book.mark(of: "aircraft:12") != nil && book.mark(of: "radio:5") == nil)
    _ = book.take(try await list([one()]))
    #expect(book.id(for: "radio:5") == "aircraft:12")
    // A list from before has it by the other id, alone or beside: one row either way.
    for items in [[try one(["id": "radio:5"])], [try one(["id": "radio:5"]), try one()]] {
        var late = HeardBook()
        _ = late.take(try await list(items))
        late.take(try await answer("aircraft:12", at: 1001), for: "radio:5", at: .now)
        #expect(late.list.items.map(\.id) == ["aircraft:12"] && late.id(for: "radio:5") == "aircraft:12")
    }
    // (and back, when the hub lists it by the first again)
    book.take(try await answer("radio:5", at: 1002), for: "aircraft:12", at: .now)
    #expect(book.id(for: "aircraft:12") == "radio:5" && book.id(for: "radio:5") == "radio:5")
}

@Test func oneWhoseRowGoesToItsTwinIsTakenThereOrStaysAsItWas() async throws {
    var book = HeardBook()
    _ = book.take(try await list([one(["id": "radio:5", "title": "Example Police · Smoke reported"])]))
    // (opened, and not yet read)
    var unread = book
    let rung = unread.take(try await list([one()]))
    #expect(rung == ["radio:5", "aircraft:12"])
    #expect(unread.alert("radio:5")?.title == "Example Police · Smoke reported")
    unread.take(try await answer("aircraft:12", at: 1001), for: "radio:5", at: .now)
    #expect(unread.id(for: "radio:5") == "aircraft:12" && unread.list.items.count == 1)
    // (read before: all of it stays while the hub can't be reached)
    book.take(try await answer("radio:5", at: 1000), for: "radio:5", at: .now)
    let again = book.take(try await list([one()]))
    #expect(again == ["radio:5", "aircraft:12"])
    book.fail(.unreachable, for: "radio:5")
    #expect(book.id(for: "radio:5") == "radio:5" && book.alert("radio:5") != nil && book.details["radio:5"]?.radio.count == 2)
    book.take(try await answer("aircraft:12", at: 1001), for: "radio:5", at: .now)
    #expect(book.id(for: "radio:5") == "aircraft:12" && book.details["aircraft:12"]?.radio.count == 2 && book.details["radio:5"] == nil)
}

@Test func oneThePersonMayNotSeeAnyMoreIsDroppedAndSaidToBeGone() async throws {
    var book = HeardBook()
    // (an older hub has none of them: that is not one that has gone)
    book.fail(.notServed, for: "radio:5")
    #expect(!book.isGone("radio:5"))
    _ = book.take(try await list([one(["id": "radio:5"]), one()]))
    book.take(try await answer("radio:5", at: 1000), for: "radio:5", at: .now)
    _ = book.take(try await list([one()]))
    #expect(book.alert("radio:5") != nil && !book.isGone("radio:5"))
    book.fail(.notServed, for: "radio:5")
    #expect(book.isGone("radio:5") && book.alert("radio:5") == nil && book.details["radio:5"] == nil)
    #expect(book.readAt["radio:5"] == nil && book.mark(of: "radio:5") == nil && book.alert("aircraft:12") != nil)
    // (and back, once the hub has it for them again)
    book.take(try await answer("radio:5", at: 1002), for: "radio:5", at: .now)
    #expect(!book.isGone("radio:5") && book.alert("radio:5") != nil)
}

@Test func twoStandAboveTheCallsTheAircraftsEmergencyAndTheAirportFirst() async throws {
    // (as the hub has them: the newest first)
    let items = [try one(["id": "radio:9", "source": "intel", "at": 990.0]), try one(["id": "radio:8", "source": "intel", "at": 980.0]),
                 try one(["id": "aircraft:14", "at": 970.0]), try one(["id": "aircraft:13", "at": 960.0]),
                 try one(["id": "aircraft:12", "alarm_id": "7", "at": 950.0])]
    let above = try await rows(items).above
    #expect(HeardAlerts.firstFirst(above).map(\.id) == ["aircraft:12", "aircraft:14", "aircraft:13", "radio:9", "radio:8"])
    // (an open Alert 1 is not folded behind two later ones from the radio)
    let radio = try await rows([items[0], items[1], items[3]]).above
    #expect(HeardAlerts.firstFirst(radio).prefix(HeardAlerts.mostAbove).map(\.id) == ["aircraft:13", "radio:9"] && HeardAlerts.mostAbove == 2)
    // (one that is over waits for all that are open)
    let over = try await rows([one(["id": "radio:9", "source": "intel"]), ended(990, ["alarm_id": "7"])]).above
    #expect(HeardAlerts.firstFirst(over).map(\.id) == ["radio:9", "aircraft:12"])
}

@Test func aCallLeadsToWhatItWasMadeOf() async throws {
    let items = [try one(["id": "radio:5", "near_incident_id": "1042"]), try one(["incident_id": "1042"]),
                 try ended(900, ["id": "radio:4", "status": "accepted", "incident_id": "1042"]), try one(["id": "radio:3", "incident_id": "1041"])]
    let list = try await list(items)
    #expect(list.of("1042", at: list.heard).map(\.id) == ["aircraft:12", "radio:4"])
    #expect(list.near("1042", at: list.heard).map(\.id) == ["radio:5"] && list.of("1040", at: list.heard).isEmpty)
    // (it stays the way to it, and says how old it is)
    #expect(list.of("1042", at: list.heard + .seconds(300)).map(\.unread) == [300, nil])
}

@Test func aGuessedAircraftIsCalledProbable() async throws {
    let words: [String: Any] = ["callsign": "N100EX", "type": "C560"]
    for (match, name) in [("Probable: no callsign heard", "Probable N100EX · C560"), ("Heard, not on ADS-B", "N100EX · C560"), ("Picked by a person", "N100EX · C560")] {
        let (read, _) = try await detail(["aircraft_words": [words.merging(["match": match]) { $1 }]])
        #expect(read.aircraft.first?.name == name && read.aircraft.first?.match == match)
    }
    let (nameless, _) = try await detail(["aircraft_words": [["callsign": "", "type": "", "match": "Probable: no callsign heard"]]])
    #expect(nameless.aircraft.first?.name == "")
}

@Test func thatNobodyWasSentAndHowSureItIsAreSaidWhenTheHubSaysThem() async throws {
    func isSaid(_ changes: [String: Any]) async throws -> Bool? { try await rows([one(changes)]).above.first?.alert.isUndispatched }
    #expect(try await isSaid(["dispatched": false]) == true)
    #expect(try await isSaid(["dispatched": true]) == false)
    #expect(try await isSaid([:]) == false)
    let (sure, _) = try await detail(["confidence": "high", "confidence_percent": 100])
    #expect(sure.facts.first == .init(label: "Confidence", text: "High · 100%") && sure.facts.count == 2 && sure.saysHowSure)
    let (word, _) = try await detail(["confidence": "medium", "confidence_percent": NSNull()])
    #expect(word.facts.first?.text == "Medium" && word.saysHowSure)
    // (a hub that says neither: the alert's own words have to stay beside it)
    let (neither, _) = try await detail(["confidence": NSNull(), "confidence_percent": NSNull()])
    #expect(!neither.saysHowSure && neither.facts.first?.label == "Alert")
}

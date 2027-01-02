import Foundation
import Testing
import SizeUpLock
@testable import SizeUpKit

private let now = 1_767_225_600.0

private func glance(asOf: Double = now, calls: [Glance.Call] = [], duty: [Glance.Member]? = nil, mine: Glance.Mine? = nil) -> Glance {
    Glance(asOf: asOf, calls: calls, duty: duty, mine: mine)
}

@Test func theCopyGetsOldAndThenIsNotShown() {
    #expect(glance().age(at: now + 599) == .fresh)
    #expect(glance().age(at: now + 600) == .old)
    #expect(glance().age(at: now + 7200) == .gone)
    #expect(glance().moments(after: now) == [now, now + 600, now + 7200])
    #expect(glance(duty: [.init(name: "A", until: now + 60)]).moments(after: now + 700) == [now + 700, now + 7200])
    #expect(glance(mine: .init(isOn: true, until: now + 60, isUnsent: false)).moments(after: now) == [now, now + 60, now + 600, now + 7200])
}

@Test func theCopyIsWrittenOverWhenItChangesOrIsAMinuteNewer() {
    #expect(glance().replaces(nil))
    #expect(!glance(asOf: now + 59).replaces(glance()))
    #expect(glance(asOf: now + 60).replaces(glance()))
    #expect(glance(asOf: now + 1, duty: []).replaces(glance()))
    #expect(!glance(asOf: now - 1, duty: []).replaces(glance()))
    #expect(glance(asOf: now + 1).replaces(glance(), isLeaving: true))
}

@Test func anAlertMakesTheCopyOldUntilSomethingAskedForAfterItIsRead() {
    var marked = glance()
    marked.alertAt = now + 5
    #expect(marked.age(at: now + 6) == .old)
    #expect(marked.age(at: now + 7200) == .gone)
    // (asked for before the alert, answered after it)
    #expect(!glance(asOf: now + 3, duty: []).replaces(marked))
    #expect(glance(asOf: now + 6).replaces(marked))
    // (and when there was no copy yet to mark)
    #expect(!glance(asOf: now + 3).replaces(nil, alertAt: now + 5))
    #expect(glance(asOf: now + 6).replaces(nil, alertAt: now + 5))
}

@Test func anAlertInTheOpenAppIsNotUndoneAsItLeavesTheScreen() {
    // (the reads since the alert have failed: what the app has is from before it)
    var marked = glance()
    marked.alertAt = now + 5
    #expect(!glance().replaces(marked, isLeaving: true))
    #expect(!glance(duty: []).replaces(marked, isLeaving: true, alertAt: now + 5))
}

@Test func aDutyChangeOnItsWayIsNeverShownAsSettled() {
    let off = Glance.Mine(isOn: false, until: nil, isUnsent: false), on = Glance.Mine(isOn: true, until: nil, isUnsent: false)
    var waiting = off
    waiting.isUnsent = true
    let change = Statement.duty(isOn: true, until: nil, place: nil)
    #expect(Glance.Mine.kept(read: on, unsent: change, last: nil)?.isUnsent == true)
    #expect(Glance.Mine.kept(read: nil, unsent: change, last: off) == waiting)
    #expect(Glance.Mine.kept(read: nil, unsent: change, last: nil)?.isUnsent == true)
    #expect(Glance.Mine.kept(read: nil, unsent: nil, last: on) == on)
    #expect(Glance.Mine.kept(read: nil, unsent: nil, last: waiting) == nil)
    #expect(Glance.Mine.kept(read: on, unsent: nil, last: waiting) == on)
}

@Test func theCopyIsKeptAndRemoved() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = GlanceStore(folder: folder)
    #expect(store.read() == nil)
    let kept = glance(calls: [.init(id: "1", type: "Structure fire", address: "100 Example Ave", opened: now, isEmergency: false, units: ["E1"], coming: 2)])
    store.write(kept)
    #expect(store.read() == kept)
    store.clear()
    #expect(store.read() == nil)
}

private func made(_ calls: [SizeUp], opened: [SizeUp.ID: SizeUp] = [:], last: Glance? = nil) -> Glance {
    Glance(calls: calls, opened: opened, coming: [:], alarms: [], roster: nil, mine: nil, asOf: Date(timeIntervalSince1970: now), clockAhead: 5, last: last)
}

@Test func theCopyHasEmergenciesFirstThenTheNewestAndNoApartment() throws {
    let calls = [try call(["id": "1", "created_at": now - 300, "emergency": false, "status": "active"]),
                 try call(["id": "2", "created_at": now - 100, "emergency": false, "status": "active", "address": "100 Example Ave", "unit": "Apt 9Z", "lat": 41.5, "lon": -73.5]),
                 try call(["id": "3", "created_at": now - 900, "emergency": true, "status": "active"]),
                 try call(["id": "4", "created_at": now - 10, "status": "closed"])]
    let copy = made(calls)
    #expect(copy.calls.map(\.id) == ["3", "2"])
    #expect(copy.more == 1)
    #expect(copy.calls[1].address == "100 Example Ave")
    #expect(copy.calls[1].opened == now - 105)
}

@Test func theCopyKeepsAHazardItWasToldOfAndSaysNothingWithoutOne() throws {
    let listed = try call(["id": "1042", "status": "active"])
    #expect(made([listed]).calls[0].hazard == nil)
    let full = try call(["id": "1042", "status": "active", "premise": [note(1, "hazard", 1, "Example oxygen tanks")]])
    let first = made([listed], opened: ["1042": full])
    #expect(first.calls[0].hazard == "Hazard: Example oxygen tanks")
    #expect(made([listed], last: first).calls[0].hazard == first.calls[0].hazard)
}

@Test func theWidgetTakesThisAddresssOwnHazardBeforeAnothers() throws {
    let listed = try call(["id": "1042", "status": "active"])
    // (another address's note, and notes come before points: it must still not stand in for this address's own point)
    let other = note(1, "hazard", 1, "Example propane").merging(["at_address": "109 Example Ave", "nearby": true]) { $1 }
    let own = item(2, "hazard", 1, label: "Example oxygen tanks")
    let full = try call(["id": "1042", "status": "active", "premise": [other], "preplan": [own]])
    #expect(full.facts[.hazards]?.map(\.id) == ["point-2", "note-1"])
    #expect(full.critical.map(\.id) == ["point-2"])
    #expect(full.facts[.hazards]?.last?.nearby == nil)
    #expect(made([listed], opened: ["1042": full]).calls[0].hazard == "Hazard: Example oxygen tanks")
    let alone = try call(["id": "1042", "status": "active", "premise": [other], "preplan": [[String: Any]]()])
    #expect(alone.critical.isEmpty)
    #expect(made([listed], opened: ["1042": alone]).calls[0].hazard == "At 109 Example Ave: Hazard: Example propane")
}

@Test func theWidgetSaysInWordsThatARigsStatusIsNotConfirmed() throws {
    // (the unsure one is second by name, and still leads: the widget's one line is cut at its end)
    let units = [["unit_id": "1", "name": "E1", "status": "ER", "status_name": "Responding", "status_role": "enroute"],
                 ["unit_id": "2", "name": "E2", "status": "ER", "status_name": "Responding", "status_role": "enroute", "unconfirmed": true]] as [[String: Any]]
    #expect(made([try call(["id": "1", "status": "active", "units": units])]).calls[0].units == ["E2 not confirmed", "E1"])
}

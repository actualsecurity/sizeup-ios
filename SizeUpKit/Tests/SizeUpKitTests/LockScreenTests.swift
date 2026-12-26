import Foundation
import SizeUpAPI
import SizeUpLock
import Testing
@testable import SizeUpKit

struct LockScreenTests {
    private func example<T: Decodable>(_ name: String, _ changes: [String: Any] = [:]) throws -> T {
        let file = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json.merge(changes) { $1 }
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func call(_ changes: [String: Any] = [:]) throws -> SizeUp {
        SizeUp(try example("Incident", changes) as Components.Schemas.Incident, asOf: 1000)
    }

    private func alarm(_ changes: [String: Any] = [:]) throws -> Alarm {
        Alarm(try example("Alarm", ["what": "mayday", "who": "Example Member", "channel": "Example TAC", "text": "example words", "drill": false, "level": "urgent"]
            .merging(changes) { $1 }) as Components.Schemas.Alarm)
    }

    private let now = Date(timeIntervalSince1970: 2000)

    private func incident(_ id: String, _ changes: [String: Any] = [:]) throws -> SizeUp {
        try call(["id": id, "status": "active", "emergency": false, "created_at": 1000].merging(changes) { $1 })
    }

    private func card(_ calls: [SizeUp], _ answers: [String: Statement.Answer?] = [:], alarms: [Alarm] = [], 
                      previous: LockedCard? = nil, declining: Set<String> = []) throws -> LockedCard {
        let answers = answers.mapValues { CardAnswer(mine: $0, words: $0.map { "\($0)" }, coming: 3) }
        return try #require(LockedCard.of(calls, asOf: now, answers: answers, alarms: alarms, previous: previous, declining: declining))
    }

    /// Anyone can read a lock screen.
    @Test func theLockScreenHasTheTypeAndAddressAndNothingAboutAnyone() throws {
        let call = try call(["remarks": "example remarks", "subtype": "example_subtype", "status": "active"])
        let shown = try card([call], alarms: [try alarm()])
        #expect(shown.calls.first?.type == call.kind && shown.calls.first?.address == call.street)
        #expect(shown.alarm == .init(words: "MAYDAY · Example TAC", isDrill: false))
        let written = String(decoding: try JSONEncoder().encode(shown), as: UTF8.self)
        for hidden in ["example remarks", "Example Member", "example words", "xample_subtype", "xample subtype"] {
            #expect(!written.contains(hidden))
        }
    }

    @Test func theLockScreenHasNoApartmentAndNoWordsThatAreNotOnTheMap() throws {
        func shown(_ changes: [String: Any]) throws -> String {
            LockedCall(try call(["address": "100 Example Ave", "unit": "Apt 9Z"].merging(changes) { $1 })).address
        }
        #expect(try shown([:]) == "100 Example Ave")
        #expect(try shown(["lat": NSNull(), "lon": NSNull()]) == "")
    }

    @Test func theCallBeingGoneToIsFirstThenEmergenciesThenTheNewest() throws {
        let calls = [try incident("1", ["created_at": 100]), try incident("2", ["created_at": 300]),
                     try incident("3", ["created_at": 50, "emergency": true]), try incident("4", ["created_at": 200])]
        let plain = try card(calls)
        #expect(plain.calls.map(\.id) == ["3", "2"] && plain.more == 2 && plain.open == 4)
        let going = try card(calls, ["1": .toStation])
        #expect(going.calls.map(\.id) == ["1", "3"])
        // Read in another order, or with the answer not read this time: nothing moves.
        #expect(try card(calls.reversed(), previous: going).calls.map(\.id) == ["1", "3"])
    }

    @Test func callsJoinAndLeaveAndItEndsWithTheLast() throws {
        let one = try incident("1"), two = try incident("2", ["created_at": 1100]), closed = try incident("1", ["status": "closed"])
        #expect(try card([one]).open == 1)
        #expect(try card([one, two]).calls.map(\.id) == ["2", "1"])
        #expect(try card([closed, two]).calls.map(\.id) == ["2"])
        #expect(try card([closed]).calls.isEmpty && card([]).calls.isEmpty)
    }

    @Test func aFailedReadNeverSaysThereAreNoCalls() {
        #expect(LockedCard.of([], asOf: nil, answers: [:], alarms: []) == nil)
    }

    @Test func aMaydayOnAnyCallIsOnTheCard() throws {
        #expect(try card([try incident("1"), try incident("2")], alarms: [try alarm(["incident_id": "9"])]).alarm != nil)
        #expect(try card([try incident("1")], alarms: [try alarm(["clear_at": 900, "clear_by": "x"])]).alarm == nil)
    }

    @Test func aCallNotBeingGoneToIsLeftOffUnlessItBecomesAnEmergencyAfterThat() throws {
        let calm = try incident("1"), upgraded = try incident("1", ["emergency": true])
        let off = try card([calm], ["1": .notComing])
        #expect(off.calls.isEmpty && off.declined == ["1": false])
        // (also when its answer isn't read this time)
        #expect(try card([calm], previous: off).calls.isEmpty)
        let back = try card([upgraded], ["1": .notComing], previous: off)
        #expect(back.calls.map(\.id) == ["1"])
        #expect(try card([upgraded], ["1": .notComing], previous: back, declining: ["1"]).calls.isEmpty)
        // Said of an emergency: it stays off.
        #expect(try card([upgraded], ["1": .notComing]).calls.isEmpty)
    }

    @Test func saidNotComingItsRowGoesAtOnce() throws {
        let two = try card([try incident("1"), try incident("2", ["emergency": true])])
        let one = try #require(two.declining("2"))
        #expect(one.calls.map(\.id) == ["1"] && one.declined == ["2": true] && one.replaces(two))
        #expect(one.declining("1")?.calls.isEmpty == true && one.declining("9") == nil)
    }

    @Test func anOlderListNeverChangesOrTakesDownANewerCard() throws {
        let up = try card([try incident("1"), try incident("2")])
        // The app's list is behind the wake that put the second call on.
        var older = try card([try incident("1")], ["1": .notComing])
        older.asOf = up.asOf - 10
        #expect(older.calls.isEmpty)
        #expect(older.step(over: up, after: up, isOn: true, isWanted: false) == .ignore)
        var listed = try card([try incident("1")])
        listed.asOf = up.asOf - 10
        #expect(listed.step(over: up, after: up, isOn: true, isWanted: true) == .ignore)
        // Read, and not on the lock screen yet.
        var made = up, between = listed
        made.asOf += 20
        between.asOf = up.asOf + 10
        #expect(between.step(over: up, after: made, isOn: true, isWanted: false) == .ignore)
        var newer = try card([], ["1": .notComing])
        newer.asOf = up.asOf
        #expect(newer.step(over: up, after: up, isOn: true, isWanted: false) == .takeDown)
    }

    @Test func anAnswerNotSentYetGoesOverTheHubs() throws {
        func row(unsent: Statement.Answer?, hub: Statement.Answer?, previous: LockedCard? = nil) throws -> LockedCard {
            let known: CardAnswer? = CardAnswer.known(unsent: unsent, isStuck: true, mine: hub, coming: 2, isRead: true) { "\($0)" }
            let answer: CardAnswer = try #require(known)
            return try #require(LockedCard.of([try incident("1")], asOf: Date(timeIntervalSince1970: 1000),
                                              answers: ["1": answer], alarms: [], previous: previous))
        }
        let off = try row(unsent: .notComing, hub: .toScene)
        #expect(off.calls.isEmpty && off.declined == ["1": false])
        #expect(try row(unsent: .notComing, hub: nil).calls.isEmpty)
        let back = try row(unsent: .toScene, hub: .notComing, previous: off)
        #expect(back.calls.first?.answer == "toScene · not sent" && back.declined.isEmpty)
        let unread: CardAnswer? = CardAnswer.known(unsent: nil, isStuck: false, mine: nil, coming: nil, isRead: false) { "\($0)" }
        #expect(unread == nil)
    }

    @Test func aDeclinedOnlyCallComesBackWhenItIsUpgraded() throws {
        let off = try card([try incident("1")], ["1": .notComing])
        #expect(off.step(over: off, after: nil, isOn: true, isWanted: false) == .takeDown)
        let back = try card([try incident("1", ["emergency": true])], previous: off)
        #expect(back.step(over: nil, after: off, isOn: false, isWanted: false) == .start)
        // Once: swiped away after that, it stays away.
        #expect(back.step(over: nil, after: back, isOn: true, isWanted: false) == .forget)
    }

    @Test func aNoticeIsNeverOnItAndAnEmergencyAlwaysIs() throws {
        let calls = [try incident("1", ["notice": true]), try incident("2", ["emergency": true, "notice": true])]
        #expect(try card(calls).calls.map(\.id) == ["2"])
    }

    @Test func noAnswerIsToldApartFromOneThatIsNotKnown() throws {
        let calls = [try incident("1"), try incident("2", ["created_at": 900])]
        let shown = try card(calls, ["1": Statement.Answer?.none])
        #expect(shown.calls.map(\.answer) == ["", nil])
    }

    @Test func anOlderReadNeverReplacesANewerOne() throws {
        let call = LockedCall(try incident("1"))
        let up = LockedCard(calls: [call], asOf: 1000)
        #expect(!LockedCard(calls: [], asOf: 999).replaces(up))
        #expect(!LockedCard(calls: [call], asOf: 1010).replaces(up))
        #expect(LockedCard(calls: [call], asOf: 1030).replaces(up) && LockedCard(calls: [call], asOf: 1001).replaces(up, isLeaving: true))
        #expect(LockedCard(calls: [call], more: 1, asOf: 1000).replaces(up))
    }

    @Test func aCardLeftByTheVersionBeforeIsStillRead() throws {
        let old = #"{"type":"Structure fire","address":"100 Example Ave","isEmergency":true,"opened":900,"asOf":1000,"answer":"To station","alarm":{"words":"MAYDAY","isDrill":true}}"#
        let card = try JSONDecoder().decode(LockedCard.self, from: Data(old.utf8)).naming("1042")
        #expect(card.calls.map(\.id) == ["1042"] && card.calls[0].answer == "To station" && card.more == 0 && card.alarm?.isDrill == true)
        #expect(try JSONDecoder().decode(LockedCard.self, from: JSONEncoder().encode(card)) == card)
    }

    @Test func aCallReadByItselfSinceTheListIsOpenTooOrGone() throws {
        let listed = try incident("1"), newer = SizeUp(try example("Incident", ["id": "2", "status": "active"]) as Components.Schemas.Incident, asOf: 2000)
        #expect(SizeUp.open([listed], asOf: Date(timeIntervalSince1970: 1500), opened: ["2": newer]).map(\.id) == ["1", "2"])
        #expect(SizeUp.open([listed], asOf: Date(timeIntervalSince1970: 2500), opened: ["2": newer]).map(\.id) == ["1"])
    }

    @Test func aCallIsOverOnceTheOpenCallsNoLongerHaveIt() throws {
        let call = try call(["status": "active"]), closed = try self.call(["status": "closed"])
        let before = Date(timeIntervalSince1970: 999), after = Date(timeIntervalSince1970: 1001)
        #expect(!SizeUp.isOver(call.id, open: [call], asOf: after, opened: nil))
        #expect(SizeUp.isOver(call.id, open: [], asOf: after, opened: nil))
        // Read by itself after the list was: that is newer.
        #expect(!SizeUp.isOver(call.id, open: [], asOf: before, opened: call))
        #expect(SizeUp.isOver(call.id, open: [], asOf: before, opened: closed))
        #expect(SizeUp.isOver(call.id, open: [], asOf: after, opened: call))
    }

    @Test func theLayoutsOfOneTwoAndFourCalls() throws {
        let answers: [String: Statement.Answer?] = ["1": Statement.Answer?.none, "2": .toStation]
        let calls = try (1...4).map { try incident("\($0)", ["created_at": 1000 - $0]) }
        let one = try card([calls[0]], answers)
        #expect(one.isSingle && !one.isTight && one.moreWords == nil && one.answers(one.calls[0]) == "3 coming")
        let two = try card(Array(calls.prefix(2)), answers)
        #expect(!two.isSingle && two.calls.count == 2 && two.moreWords == nil)
        #expect(two.calls.map(two.answers) == ["toStation · 3 coming", "Not answered · 3 coming"])
        let four = try card(calls, answers)
        #expect(four.calls.count == 2 && four.moreWords == "+ 2 more calls")
        #expect(try card(calls, answers, alarms: [try alarm()]).isTight && !(try card([calls[0]], alarms: [try alarm()]).isTight))
    }

    @Test func aTappedLinkNamesItsCall() throws {
        #expect(LockedCall.call(in: LockedCall.listLink) == "")
        for id in ["1042", "a b/c?d"] { #expect(LockedCall.call(in: try #require(LockedCall.link(to: id))) == id) }
        #expect(LockedCall.call(in: try #require(URL(string: "other:1042"))) == nil)
    }
}

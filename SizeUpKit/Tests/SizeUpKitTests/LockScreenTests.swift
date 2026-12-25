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

    /// Anyone can read a lock screen.
    @Test func theLockScreenHasTheTypeAndAddressAndNothingAboutAnyone() throws {
        let call = try call(["remarks": "example remarks", "subtype": "example_subtype"])
        let shown = LockedCall(call, answer: nil, coming: 3, alarms: [try alarm()], asOf: Date(timeIntervalSince1970: 1000))
        #expect(shown.type == call.kind)
        #expect(shown.address == call.address)
        #expect(shown.alarm == .init(words: "MAYDAY · Example TAC", isDrill: false))
        let written = String(decoding: try JSONEncoder().encode(shown), as: UTF8.self)
        for hidden in ["example remarks", "Example Member", "example words", "xample_subtype", "xample subtype"] {
            #expect(!written.contains(hidden))
        }
    }

    @Test func onlyAnAlarmThatIsNotOverIsShown() throws {
        let over = try alarm(["clear_at": 900, "clear_by": "x"])
        #expect(LockedCall(try call(), answer: nil, coming: nil, alarms: [over], asOf: .now).alarm == nil)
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

    @Test func aTappedLinkNamesItsCall() throws {
        for id in ["1042", "a b/c?d"] { #expect(LockedCall.call(in: try #require(LockedCall.link(to: id))) == id) }
        #expect(LockedCall.call(in: try #require(URL(string: "other:1042"))) == nil)
    }
}

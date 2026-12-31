import Foundation
import Testing
@testable import SizeUpAPI
@testable import SizeUpKit
import SizeUpLock

/// What the hub worked out, or heard only once, says so and is never worded as firm.
struct UnconfirmedTests {
    private func alarm(_ changes: [String: Any]) throws -> Alarm {
        let json = try fixture("Alarm").merging(changes) { $1 }
        return Alarm(try JSONDecoder().decode(Components.Schemas.Alarm.self, from: JSONSerialization.data(withJSONObject: json)))
    }

    private func unit(_ changes: [String: Any]) throws -> UnitOnCall {
        let json: [String: Any] = ["unit_id": "1", "name": "E1", "status": "ER", "status_name": "Responding", "status_role": "enroute"]
        let data = try JSONSerialization.data(withJSONObject: json.merging(changes) { $1 })
        return UnitOnCall(try JSONDecoder().decode(Components.Schemas.Assignment.self, from: data), names: .bundled)
    }

    @Test func aStatusThatWasWorkedOutSaysSo() throws {
        let unsure = try unit(["unconfirmed": true])
        #expect(unsure.isUnconfirmed && unsure.said.hasSuffix(" · not confirmed") && unsure.spoken.hasSuffix(" · not confirmed"))
        // (it is still on the way: only the wording and the weight change)
        #expect(unsure.progress == .responding)
        let firm = try unit([:])
        #expect(!firm.isUnconfirmed && firm.said == "Responding")
        #expect(try !unit(["unconfirmed": true, "cleared_at": 900]).isUnconfirmed)
    }

    @Test func aMaydayNotYetConfirmedSaysSoAndIsAsPressing() throws {
        let unsure = try alarm(["what": "mayday", "unconfirmed": true])
        #expect(unsure.what == "MAYDAY (not confirmed)" && unsure.kind == .mayday && unsure.isUrgent)
        // (the hub may write the mark itself: once is enough)
        #expect(try alarm(["what": "mayday (not confirmed)", "unconfirmed": true]).what == "MAYDAY (not confirmed)")
        #expect(try alarm(["what": "firefighter down", "unconfirmed": true]).what == "Firefighter down (not confirmed)")
        #expect(try alarm(["what": "mayday"]).what == "Mayday")
        #expect(LockedCard.Alarm(unsure).words.hasPrefix("MAYDAY (not confirmed)"))
        #expect(try LockedCard.Alarm(alarm(["what": "mayday"])).words.hasPrefix("MAYDAY ·"))
    }

    @Test func aPersonsAllClearWinsTheWords() throws {
        for who in ["Casey", ""] {
            let cleared = try alarm(["what": "mayday (not confirmed)", "unconfirmed": true, "state": "recent", "clear_at": 2.0, "clear_by": who])
            #expect(!cleared.isUnconfirmed && cleared.what == "Mayday" && cleared.stage == .cleared(by: who))
        }
        let ended = try alarm(["what": "mayday", "unconfirmed": true, "state": "recent", "clear_at": 2.0, "clear_by": "new transcript: no mayday"])
        #expect(ended.isUnconfirmed && ended.what == "MAYDAY (not confirmed)" && !ended.isUrgent)
    }

    @Test func confirmingChangesTheWordsAndNothingAboutHowPressingItIs() throws {
        let before = try alarm(["id": "7", "what": "mayday", "unconfirmed": true])
        let after = try alarm(["id": "7", "what": "mayday"])
        #expect(before.id == after.id && before.stage == after.stage && before.isUrgent == after.isUrgent)
        #expect(Alarm.inOrder([before, after]).count == 2 && !after.isUnconfirmed)
    }
}

import Foundation
import Testing
@testable import SizeUpKit

private var dispatch: [String: Any] { ["v": 1, "kind": "dispatch", "id": "dispatch:412", "rev": 1, "phase": "new", "incident": "412",
                                       "at": 1767225600.0, "expires_at": 1767226200.0, "drill": false, "test": false] }

private func alert(_ changes: [String: Any] = [:], without key: String = "") -> PushAlert? {
    PushAlert(title: "Structure fire", body: "12 Example St", userInfo: ["aps": [String: Any](), "sizeup": dispatch.merging(changes) { $1 }.filter { $0.key != key }])
}

@Test func anAlertSaysWhichCallToOpen() throws {
    let read = try #require(alert())
    #expect(read.callID == "412" && read.kind == .dispatch && read.phase == .new && read.id == "dispatch:412")
    #expect(read.expires.timeIntervalSince(read.at) == 600)
    #expect(!read.isDrill && !read.isTest)
}

@Test func aRingingPhoneHasNoCallToOpenYet() throws {
    #expect(try #require(alert(["kind": "prealert"], without: "incident")).callID == nil)
    #expect(try #require(alert(["incident": ""])).callID == nil)
}

@Test func anAlertThisVersionDoesNotKnowIsStillShown() throws {
    let read = try #require(alert(["kind": "something new", "phase": "something else", "v": 2]))
    #expect(read.kind == .other && read.phase == .changed && read.callID == "412")
}

@Test func anotherAppsNotificationIsNotAnAlert() {
    #expect(PushAlert(title: "", body: "", userInfo: [:]) == nil)
    #expect(alert(without: "id") == nil)
    #expect(alert(without: "at") == nil)
}

import Foundation
import Testing
@testable import SizeUpKit

private let start = 1_767_225_600.0

/// A push as the hub sends it, through JSON as it comes.
private func push(_ id: String = "dispatch:412", rev: Int = 1, sentAt: Double? = start + 0.412, wakes: Bool = true,
                  with more: [String: Any] = [:]) -> [AnyHashable: Any] {
    var facts: [String: Any] = ["v": 1, "kind": "dispatch", "id": id, "rev": rev, "at": start]
    facts["sent_at"] = sentAt
    let whole: [String: Any] = ["aps": wakes ? ["content-available": 1] : [:], "sizeup": facts.merging(more) { $1 }]
    let data = try! JSONSerialization.data(withJSONObject: whole)
    return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
}

private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: start + seconds) }

/// (every test is on the main actor, one call after another)
private final class TimesHub: AlertTimesHub, @unchecked Sendable {
    var clockOffset: TimeInterval? = 0.5
    var isOn = true, isWanted = true
    var failure: HubFailure?
    var reports: [[AlertTime]] = []
    var offsets: [TimeInterval] = []
    var asked = 0

    func takesAlertTimes() async throws(HubFailure) -> Bool { isOn }

    func report(_ times: [AlertTime], clockOffset: TimeInterval) async throws(HubFailure) -> Bool {
        asked += 1
        if let failure { throw failure }
        reports.append(times)
        offsets.append(clockOffset)
        return isWanted
    }
}

@MainActor private final class Phone {
    var time = at(5)
    let hub = TimesHub()
    let file = KeptFile<AlertTimes.Kept>(FileManager.default.temporaryDirectory.appending(path: "times-\(UUID().uuidString)/alert-times.json"))
    lazy var times: AlertTimes = run()

    /// The app as started anew: only the file is left.
    func run() -> AlertTimes { AlertTimes(hub: hub, file: file, now: { [unowned self] in time }) }

    func inCenter(_ userInfo: [AnyHashable: Any], at date: Date) { times.saw(delivered: [(AlertSend(userInfo: userInfo)!, date)]) }
}

@MainActor @Test func wokenThenOpenedEachTimeIsToldOnce() async {
    let phone = Phone(), send = AlertSend(userInfo: push())!
    phone.times.woken(push(), at: at(3))
    await phone.times.send()
    #expect(phone.hub.reports == [[AlertTime(send, received: start + 3)]])

    // (the app ended meanwhile, and the person opens it)
    phone.times = phone.run()
    phone.inCenter(push(), at: at(2))
    await phone.times.send()
    #expect(phone.hub.reports.last == [AlertTime(send, delivered: start + 2)])

    // (nothing new: nothing is sent, however often it is looked at)
    phone.inCenter(push(), at: at(2))
    phone.times.woken(push(), at: at(40))
    await phone.times.send()
    #expect(phone.hub.asked == 2)
}

/// iOS has taken the tapped one out of Notification Center: the tap's own date is all there is.
@MainActor @Test func aTappedAlertHasItsDateFromTheTap() async {
    let phone = Phone(), send = AlertSend(userInfo: push())!
    phone.times.woken(push(), at: at(3))
    await phone.times.send()
    phone.times.tapped(send, delivered: at(2))
    await phone.times.send()
    #expect(phone.hub.reports.last == [AlertTime(send, delivered: start + 2)])
    // (a second tap, or the same one still listed: nothing new)
    phone.times.tapped(send, delivered: at(2))
    phone.inCenter(push(), at: at(2))
    await phone.times.send()
    #expect(phone.hub.asked == 2)
}

@MainActor @Test func openedOnlyHasNoTimeOfWaking() async {
    let phone = Phone()
    phone.inCenter(push("prealert:88", wakes: false), at: at(2))
    await phone.times.send()
    #expect(phone.hub.reports == [[AlertTime(AlertSend(userInfo: push("prealert:88"))!, delivered: start + 2)]])
}

@MainActor @Test func aReplacedAlertKeepsItsOwnTimes() async {
    let phone = Phone()
    phone.times.woken(push(), at: at(3))
    phone.times.woken(push(rev: 2, sentAt: start + 8), at: at(9))
    // (iOS keeps only the newer one)
    phone.inCenter(push(rev: 2, sentAt: start + 8), at: at(8.5))
    phone.time = at(10)
    await phone.times.send()
    #expect(phone.hub.reports == [[AlertTime(AlertSend(userInfo: push())!, received: start + 3),
                                  AlertTime(AlertSend(userInfo: push(rev: 2, sentAt: start + 8))!, received: start + 9, delivered: start + 8.5)]])
}

@MainActor @Test func withoutSentAtOrForADrillNothingIsNoted() async {
    #expect(AlertSend(userInfo: push(sentAt: nil)) == nil)
    #expect(AlertSend(userInfo: push(with: ["drill": true])) == nil)
    #expect(AlertSend(userInfo: push(with: ["test": true])) == nil)
    #expect(AlertSend(userInfo: [:]) == nil)
    let phone = Phone()
    phone.times.woken(push(sentAt: nil), at: at(3))
    phone.times.woken(push(wakes: false), at: at(3))
    await phone.times.send()
    #expect(phone.hub.asked == 0)
}

@MainActor @Test func nothingGoesUntilTheHubsClockIsKnown() async {
    let phone = Phone()
    phone.hub.clockOffset = nil
    phone.times.woken(push(), at: at(3))
    await phone.times.send()
    #expect(phone.hub.asked == 0)
    phone.hub.clockOffset = -1.25
    await phone.times.send()
    #expect(phone.hub.offsets == [-1.25])
}

@Test func theOffsetIsThePhonesClockLessTheHubs() {
    let clock = HubClock()
    #expect(clock.offset == nil)
    clock.heard(start, asked: at(2), answered: at(4))
    #expect(clock.offset == 3)
    // (a slow answer doesn't replace a quick one)
    clock.heard(start, asked: at(2), answered: at(30))
    #expect(clock.offset == 3)
}

@MainActor @Test func atMostTwelveGoAtOnce() async {
    let phone = Phone()
    for call in 1...45 { phone.times.woken(push("dispatch:\(call)"), at: at(3)) }
    await phone.times.send()
    #expect(phone.hub.reports.map(\.count) == [12, 12, 12, 9])
}

@MainActor @Test func aBusyHubIsNotStormedAndGetsItLater() async {
    let phone = Phone()
    phone.times.woken(push(), at: at(3))
    phone.hub.failure = .busy
    await phone.times.send()
    await phone.times.send()
    #expect(phone.hub.asked == 1)
    phone.hub.failure = nil
    phone.time = at(16)
    await phone.times.send()
    #expect(phone.hub.asked == 2 && phone.hub.reports.count == 1)
}

@MainActor @Test func whatCouldNotBeSentForADayIsDropped() async {
    let phone = Phone()
    phone.hub.failure = .unreachable
    phone.times.woken(push(), at: at(3))
    await phone.times.send()
    phone.hub.failure = nil
    phone.time = at(24 * 3600 + 60)
    // (still in Notification Center: not begun again)
    phone.inCenter(push(), at: at(2))
    await phone.times.send()
    #expect(phone.hub.asked == 1 && phone.hub.reports.isEmpty)
}

@MainActor @Test(arguments: [true, false]) func withTheFeatureOffOrARefusalItIsDroppedAndNotAskedForAWhile(saysSoInFeatures: Bool) async {
    let phone = Phone()
    if saysSoInFeatures { phone.hub.isOn = false } else { phone.hub.isWanted = false }
    phone.times.woken(push(), at: at(3))
    await phone.times.send()
    let asked = saysSoInFeatures ? 0 : 1
    #expect(phone.hub.asked == asked)

    (phone.hub.isOn, phone.hub.isWanted, phone.hub.reports) = (true, true, [])
    phone.times = phone.run()
    phone.times.woken(push("dispatch:413"), at: at(60))
    phone.time = at(61)
    await phone.times.send()
    #expect(phone.hub.asked == asked)

    // (after a while: only what came since)
    phone.time = at(3700)
    await phone.times.send()
    #expect(phone.hub.reports.map { $0.map(\.send.push) } == [["dispatch:413"]])
}

@MainActor @Test func aSignOutWhileNotificationCenterIsReadLeavesNothing() async throws {
    let phone = Phone(), seen = [(AlertSend(userInfo: push())!, at(2))], times = phone.times
    await times.saw(reading: {
        times.forget()
        return seen
    }, isSignedIn: { true })
    #expect(try phone.file.read() == nil)
    await times.saw(reading: { seen }, isSignedIn: { false })
    #expect(try phone.file.read() == nil)
    await times.saw(reading: { seen }, isSignedIn: { true })
    #expect(try phone.file.read() != nil)
}

@MainActor @Test func signingOutRemovesIt() async throws {
    let phone = Phone()
    phone.times.woken(push(), at: at(3))
    #expect(try phone.file.read() != nil)
    phone.times.forget()
    #expect(try phone.file.read() == nil)
    await phone.times.send()
    await phone.run().send()
    #expect(phone.hub.asked == 0)
}

@Test func aTimeNotKnownIsSentAsNull() async throws {
    let fake = FakeHub(204)
    let send = AlertSend(push: "dispatch:412", rev: 1, sentAt: start + 0.412)
    #expect(try await fake.client().report([AlertTime(send, received: start + 3)], clockOffset: 0.42))
    let asked = try #require(await fake.asked)
    #expect(asked.method == .put && asked.path == "/api/v1/me/alert-times")
    let sent = await fake.sent
    let body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
    #expect(body["clock_offset"] as? Double == 0.42)
    let item = try #require((body["items"] as? [[String: Any]])?.first)
    #expect(Set(item.keys) == ["push_id", "rev", "sent_at", "received_at", "delivered_at"])
    #expect(item["sent_at"] as? Double == start + 0.412 && item["received_at"] as? Double == start + 3)
    #expect(item["delivered_at"] is NSNull)
}

@Test(arguments: [400, 404, 413]) func theHubsNoIsFinal(status: Int) async throws {
    let fake = FakeHub(status, Data(#"{"error":{"code":"x","message":"y"}}"#.utf8))
    let isTaken = try await fake.client().report([], clockOffset: 0)
    #expect(!isTaken)
}

/// The hub reads no more than 4096 bytes, and the client writes its JSON over several lines.
@MainActor @Test func aFullReportFitsWhatTheHubReads() async throws {
    let fake = FakeHub(204)
    let send = AlertSend(push: String(repeating: "x", count: 64), rev: 1_000_000, sentAt: start + 0.123456)
    let full = AlertTime(send, received: start + 3.123456, delivered: start + 2.123456)
    _ = try await fake.client().report(Array(repeating: full, count: AlertTimes.batch), clockOffset: -1234.123456)
    let size = await fake.sent.count
    #expect(size > 0 && size <= 4096)
}

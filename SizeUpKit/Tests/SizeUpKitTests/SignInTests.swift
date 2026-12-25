import Foundation
import OpenAPIRuntime
import Synchronization
import Testing
@testable import SizeUpKit

private final class Store: TokenStore {
    struct Locked: Error {}
    let kept: Mutex<Kept>, isLocked: Mutex<Bool>
    init(_ tokens: Tokens? = nil, isLocked: Bool = false) {
        var first = Kept()
        (first.tokens, first.device) = (tokens, tokens?.device)
        kept = Mutex(first)
        self.isLocked = Mutex(isLocked)
    }
    var now: Kept { kept.withLock { $0 } }
    func lock(_ locked: Bool) { isLocked.withLock { $0 = locked } }
    func read() throws -> Kept { if isLocked.withLock({ $0 }) { throw Locked() }; return now }
    func write(_ new: Kept) throws { if isLocked.withLock({ $0 }) { throw Locked() }; kept.withLock { $0 = new } }
}

/// The hub's token endpoint: gives out numbered tokens, or answers as told.
private actor Desk {
    private(set) var asked: [[String: String]] = []
    private var answers: [Result<(Int, String), URLError>] = []
    private var isHeld = false
    private var released: Set<Int> = []

    func next(_ status: Int, _ body: String) { answers.append(.success((status, body))) }
    func lose() { answers.append(.failure(URLError(.timedOut))) }
    func hold(_ held: Bool) { isHeld = held }
    func release(_ n: Int) { released.insert(n) }

    func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
        asked.append(try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody)))
        let n = asked.count
        let made = (200, #"{"access_token":"a\#(n)","refresh_token":"r\#(n)","device_id":"d","token_type":"Bearer","expires_in":900}"#)
        let answer = answers.isEmpty ? .success(made) : answers.removeFirst()
        while isHeld, !released.contains(n) { try? await Task.sleep(for: .milliseconds(2)) }
        let (status, body) = try answer.get()
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

private let start = Date(timeIntervalSince1970: 1767225600)
private let redirect = "org.example.sizeup:/callback"
private func held(for seconds: Double = 900) -> Tokens { Tokens(access: "a0", refresh: "r0", device: "d", issued: start.addingTimeInterval(-900), expires: start.addingTimeInterval(seconds)) }

private func revoked(_ token: String) -> RefusedToken { RefusedToken(token: token, isRevoked: true) }

private func signIn(_ store: Store, _ desk: Desk, now: @escaping @Sendable () -> Date = { start }) -> SignIn {
    SignIn(app: .init(hub: hub, client: "sizeup-ios", redirect: redirect, version: "0.1.0"), store: store,
           send: { try await desk.answer($0) }, now: now)
}

@Test func theCodeFromTheSignInPageBecomesTokens() async throws {
    let store = Store(), desk = Desk(), phone = signIn(store, desk)
    #expect(await phone.isSignedIn == false)
    let visit = await phone.visit(deviceName: "Sam's iPhone + 1")
    #expect(visit.page.absoluteString.hasPrefix("https://hub.example.org/auth/v1/authorize?") && visit.page.absoluteString.contains("%2B%201"))
    let items = Dictionary(uniqueKeysWithValues: URLComponents(url: visit.page, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
    #expect(items["redirect_uri"] == redirect && items["code_challenge_method"] == "S256")
    #expect(items["code_challenge"] == SignIn.challenge(visit.verifier) && items["code_challenge"]?.count == 43)

    try await phone.finish(visit, returned: URL(string: "\(redirect)?code=c1&state=\(visit.state)")!)
    let asked = try #require(await desk.asked.first)
    #expect(asked == ["grant_type": "authorization_code", "code": "c1", "code_verifier": visit.verifier, "redirect_uri": redirect,
                      "client_id": "sizeup-ios", "app_version": "0.1.0"])
    #expect(store.now.tokens?.refresh == "r1")
    #expect(await phone.isSignedIn == true)
    #expect(try await phone.token() == "a1")
}

@Test func theChallengeIsAsTheStandardHasIt() {                  // RFC 7636, appendix B
    #expect(SignIn.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
}

@Test(arguments: ["?code=c1&state=other", "?code=c1", "?state=STATE", "?code=c1&code=c2&state=STATE"])
func aReturnThatIsNotThisVisitsIsRefused(query: String) async {
    let desk = Desk(), phone = signIn(Store(), desk)
    let visit = await phone.visit(deviceName: "iPhone")
    let back = URL(string: redirect + query.replacingOccurrences(of: "STATE", with: visit.state))!
    await #expect(throws: HubFailure.unexpected) { try await phone.finish(visit, returned: back) }
    #expect(await desk.asked.isEmpty)
}

@Test func aGoodTokenIsUsedAsItIsAndAnOldOneRenewedOnce() async throws {
    let desk = Desk()
    #expect(try await signIn(Store(held()), desk).token() == "a0")
    #expect(await desk.asked.isEmpty)

    let store = Store(held(for: 30)), phone = signIn(store, desk)
    await desk.hold(true)
    let all = (1...8).map { _ in Task { try await phone.token() } }
    while await desk.asked.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
    all[0].cancel()                                              // the screen that wanted it is closed
    try await Task.sleep(for: .milliseconds(20))
    await desk.hold(false)
    for one in all { #expect(try await one.value == "a1") }
    #expect(await desk.asked.map { $0["refresh_token"] } == ["r0"])
    #expect(store.now.tokens?.refresh == "r1")
}

@Test func aLostAnswerIsNotTheEndOfTheSignIn() async throws {
    let store = Store(held(for: 0)), desk = Desk(), phone = signIn(store, desk)
    await desk.lose()
    await #expect(throws: HubFailure.unreachable) { try await phone.token() }
    #expect(store.now.tokens == held(for: 0))
    #expect(try await phone.token() == "a2")
    #expect(await desk.asked.map { $0["refresh_token"] } == ["r0", "r0"])
}

@Test(arguments: [(409, "x", HubFailure.busy), (429, "x", .busy), (503, "x", .busy), (400, "invalid_request", .unexpected),
                  (401, "invalid_client", .unexpected), (403, "x", .unexpected), (426, "upgrade_required", .updateNeeded)])
func onlyThePlainWordOfTheHubEndsASignIn(status: Int, error: String, failure: HubFailure) async {
    let store = Store(held(for: 0)), desk = Desk(), phone = signIn(store, desk)
    await desk.next(status, #"{"error":"\#(error)"}"#)
    await #expect(throws: failure) { try await phone.token() }
    #expect(await phone.isSignedIn == true && store.now.tokens != nil)
}

@Test(arguments: [(400, "invalid_grant", HubFailure.signInNeeded), (401, "device_revoked", .signInNeeded), (401, "user_inactive", .accountInactive)])
func aRevokedPhoneForgetsItsTokens(status: Int, error: String, failure: HubFailure) async {
    let store = Store(held(for: 0)), desk = Desk(), phone = signIn(store, desk)
    await desk.next(status, #"{"error":"\#(error)"}"#)
    await #expect(throws: failure) { try await phone.token() }
    #expect(await phone.isSignedIn == false && store.now.tokens == nil)
}

@Test func aHubBroughtBackFromACopyIsAskedWithTheTokenBefore() async throws {
    let store = Store(held(for: 0)), desk = Desk(), phone = signIn(store, desk)
    #expect(try await phone.token() == "a1")
    await desk.next(400, #"{"error":"invalid_grant"}"#)
    #expect(try await phone.token(insteadOf: revoked("a1")) == "a3")
    #expect(await desk.asked.map { $0["refresh_token"] } == ["r0", "r1", "r0"])

    for _ in 1...2 { await desk.next(400, #"{"error":"invalid_grant"}"#) }
    await #expect(throws: HubFailure.signInNeeded) { try await phone.token(insteadOf: revoked("a3")) }
    #expect(await phone.isSignedIn == false && store.now.tokens == nil)
}

@Test func aPhoneNotUnlockedYetIsNotSignedOut() async throws {
    let store = Store(held(), isLocked: true), phone = signIn(store, Desk())
    #expect(await phone.isSignedIn == nil)
    await #expect(throws: HubFailure.phoneLocked) { try await phone.token() }
    store.lock(false)
    #expect(try await phone.token() == "a0")
}

@Test func signingOutWinsOverARenewalOnItsWay() async throws {
    let store = Store(held(for: 0)), desk = Desk(), phone = signIn(store, desk)
    await desk.hold(true)
    let renewal = Task { try await phone.token() }
    while await desk.asked.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
    let out = Task { await phone.signOut() }
    while store.now.tokens != nil { try await Task.sleep(for: .milliseconds(2)) }
    await desk.hold(false)
    await out.value
    await #expect(throws: HubFailure.signInNeeded) { try await renewal.value }
    #expect(await phone.isSignedIn == false && store.now.tokens == nil)
    #expect(await desk.asked.last?["token"] == "r0")
}

@Test func aTokenTheHubRefusesIsReplacedOnce() async throws {
    let desk = Desk(), phone = signIn(Store(held()), desk), fake = FakeHub(401, Data(#"{"error":{"code":"token_expired","message":"x"}}"#.utf8))
    for _ in 1...3 { await #expect(throws: HubFailure.unexpected) { try await fake.client(phone).board() } }
    #expect(await fake.asked?.headerFields[.authorization] == "Bearer a1")
    #expect(await phone.isSignedIn == true)
    #expect(await desk.asked.count == 1)
}

@Test func aSignOutTheHubDidNotHearIsToldLater() async throws {
    let store = Store(held()), desk = Desk()
    await desk.lose()
    await signIn(store, desk).signOut()
    #expect(store.now.tokens == nil && store.now.goodbyes.map(\.refresh) == ["r0"])

    let later = signIn(store, desk)                              // the app was closed since
    await desk.next(503, "{}")
    await later.sayGoodbyes()
    await desk.next(200, "<html>Welcome to our Wi-Fi</html>")
    await later.sayGoodbyes()
    #expect(store.now.goodbyes.count == 1)
    await later.sayGoodbyes()
    #expect(store.now.goodbyes.isEmpty && store.now.device == "d")
    #expect(await desk.asked.map { $0["token"] } == ["r0", "r0", "r0", "r0"])
}

@Test func aSignOutThatCouldNotBeWrittenIsWrittenLater() async {
    let store = Store(held()), phone = signIn(store, Desk())
    #expect(await phone.isSignedIn == true)
    store.lock(true)
    await phone.signOut()
    #expect(store.now.tokens != nil)
    store.lock(false)
    await phone.sayGoodbyes()
    #expect(store.now.tokens == nil && store.now.goodbyes.isEmpty)
}

@Test func signingInAgainIsTheSamePhoneAndTakesBackItsGoodbye() async throws {
    let store = Store(held()), desk = Desk(), phone = signIn(store, desk)
    await desk.lose()
    await phone.signOut()
    let visit = await phone.visit(deviceName: "iPhone")
    #expect(visit.page.query()?.contains("device_id=d") == true)
    try await phone.finish(visit, returned: URL(string: "\(redirect)?code=c1&state=\(visit.state)")!)
    #expect(await desk.asked.last?["device_id"] == "d")
    #expect(store.now.goodbyes.isEmpty && store.now.tokens != nil)
}

@Test(arguments: [nil, "invalid_grant"]) func aRenewalOnItsWayDoesNotTouchTheNextSignIn(refusal: String?) async throws {
    let store = Store(held(for: 0)), desk = Desk(), phone = signIn(store, desk)
    if let refusal { await desk.next(400, #"{"error":"\#(refusal)"}"#) }
    await desk.hold(true)
    let renewal = Task { try await phone.token() }
    while await desk.asked.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
    let visit = await phone.visit(deviceName: "iPhone")
    let back = URL(string: "\(redirect)?code=c1&state=\(visit.state)")!
    let again = Task { try await phone.finish(visit, returned: back) }
    while await desk.asked.count < 2 { try await Task.sleep(for: .milliseconds(2)) }
    await desk.release(2)
    try await again.value
    #expect(try await phone.token() == "a2")
    await desk.hold(false)
    _ = await renewal.result
    #expect(try await phone.token() == "a2")
    #expect(store.now.tokens?.refresh == "r2")
}

@Test func aFailedWriteIsTriedAgain() async throws {
    let store = Store(held(for: 0)), desk = Desk(), phone = signIn(store, desk)
    #expect(await phone.isSignedIn == true)
    store.lock(true)
    #expect(try await phone.token() == "a1")
    #expect(store.now.tokens?.refresh == "r0")
    store.lock(false)
    #expect(try await phone.token() == "a1")
    #expect(store.now.tokens?.refresh == "r1")
}

@Test func theEndIsTold() async throws {
    let desk = Desk(), phone = signIn(Store(held(for: 0)), desk)
    await desk.next(401, #"{"error":"user_inactive"}"#)
    await #expect(throws: HubFailure.accountInactive) { try await phone.token() }
    var endings = phone.endings.makeAsyncIterator()
    #expect(await endings.next() == .accountInactive)
}

@Test func anOldTokenIsNotTriedLongAfterItWasReplaced() async {
    let store = Store(held(for: 0)), desk = Desk()
    store.kept.withLock { $0.tokens?.previous = "before" }
    let phone = signIn(store, desk, now: { start.addingTimeInterval(31 * 86400) })
    await desk.next(400, #"{"error":"invalid_grant"}"#)
    await #expect(throws: HubFailure.signInNeeded) { try await phone.token() }
    #expect(await desk.asked.count == 1)
}

@Test func theEndOfTheSessionIsKeptThroughEveryRenewal() async throws {
    let store = Store(held(for: 0)), desk = Desk(), phone = signIn(store, desk)
    #expect(await phone.sessionEnds == nil)
    await desk.next(200, #"{"access_token":"a1","refresh_token":"r1","device_id":"d","token_type":"Bearer","expires_in":900,"session_expires_at":1782777600}"#)
    _ = try await phone.token()
    #expect(await phone.sessionEnds == Date(timeIntervalSince1970: 1_782_777_600))
    var told = phone.ends.makeAsyncIterator()                    // (nobody had to ask)
    #expect(await told.next() == .some(Date(timeIntervalSince1970: 1_782_777_600)))
    #expect(store.now.tokens?.sessionEnds == Date(timeIntervalSince1970: 1_782_777_600))
    // What a version before this one kept still reads.
    var old = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(store.now)) as? [String: Any]), tokens = old["tokens"] as! [String: Any]
    tokens["sessionEnds"] = nil
    old["tokens"] = tokens
    #expect(try JSONDecoder().decode(Kept.self, from: JSONSerialization.data(withJSONObject: old)).tokens?.refresh == "r1")
}

@Test func theWarningsComeBeforeTheSignInEnds() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour, minute: minute))! }
    let ends = at(3, 20, 2, 30)                                  // (the clocks change on March 14)
    let all = SignInWarning.coming(before: ends, now: at(1, 1, 0), calendar: calendar)
    #expect(all.map(\.days) == [14, 3, 1, 0] && all.map(\.at) == [at(3, 6, 10), at(3, 17, 10), at(3, 19, 10), ends])
    #expect(SignInWarning.coming(before: ends, now: at(3, 18, 12), calendar: calendar).map(\.days) == [1, 0])
    #expect(SignInWarning.coming(before: ends, now: at(3, 21, 0), calendar: calendar).isEmpty)
    // Whoever comes from the first one finds the button, and the day it names is still good.
    #expect(!SignInWarning.isDue(ends, now: at(3, 6, 9), calendar: calendar) && SignInWarning.isDue(ends, now: at(3, 6, 10), calendar: calendar))
    #expect(calendar.component(.day, from: SignInWarning.lastDay(before: ends)) == 19 && calendar.component(.day, from: SignInWarning.lastDay(before: at(3, 20, 15))) == 20)
}

@Test func someoneElseSigningInHereTakesNothingOver() async throws {
    let store = Store(held()), desk = Desk(), phone = signIn(store, desk)
    #expect(await phone.isSignedIn == true)
    func come(back device: String) async throws -> (isOther: Bool, before: String?) {
        await desk.next(200, #"{"access_token":"n-\#(device)","refresh_token":"rn","device_id":"\#(device)","token_type":"Bearer","expires_in":900}"#)
        let visit = await phone.visit(deviceName: "x"), before = Mutex<String?>(nil)
        let isOther = try await phone.finish(visit, returned: URL(string: "\(redirect)?code=c&state=\(visit.state)")!) { before.withLock { $0 = store.now.tokens?.device } }
        return (isOther, before.withLock { $0 })
    }
    let same = try await come(back: "d")
    #expect(!same.isOther && same.before == nil && store.now.goodbyes.isEmpty)
    let theirs = try await phone.token()
    let other = try await come(back: "e")
    #expect(other.isOther && other.before == "d")                // (what they had could be put away while it was still theirs)
    #expect(store.now.tokens?.device == "e" && store.now.goodbyes.map(\.device) == ["d"])
    // What the first one still had on its way isn't sent again as the second.
    await #expect(throws: HubFailure.signInNeeded) { try await phone.token(insteadOf: RefusedToken(token: theirs, isRevoked: true)) }
    #expect(try await phone.token() == "n-e")
}

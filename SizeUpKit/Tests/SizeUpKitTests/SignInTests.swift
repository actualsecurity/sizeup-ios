import Foundation
import OpenAPIRuntime
import Synchronization
import Testing
@testable import SizeUpKit

private final class Store: TokenStore {
    struct Locked: Error {}
    let held: Mutex<Tokens?>, isLocked: Mutex<Bool>
    init(_ tokens: Tokens? = nil, isLocked: Bool = false) {
        held = Mutex(tokens)
        self.isLocked = Mutex(isLocked)
    }
    func read() throws -> Tokens? { if isLocked.withLock({ $0 }) { throw Locked() }; return held.withLock { $0 } }
    func write(_ tokens: Tokens?) { held.withLock { $0 = tokens } }
}

/// The hub's token endpoint: gives out numbered tokens, or answers as told.
private actor Desk {
    private(set) var asked: [[String: String]] = []
    private var answers: [Result<(Int, String), URLError>] = []
    private var isHeld = false

    func next(_ status: Int, _ body: String) { answers.append(.success((status, body))) }
    func lose() { answers.append(.failure(URLError(.timedOut))) }
    func hold(_ held: Bool) { isHeld = held }

    func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
        asked.append(try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody)))
        let n = asked.count
        while isHeld { try? await Task.sleep(for: .milliseconds(2)) }
        let made = (200, #"{"access_token":"a\#(n)","refresh_token":"r\#(n)","device_id":"d","token_type":"Bearer","expires_in":900}"#)
        let (status, body) = answers.isEmpty ? made : try answers.removeFirst().get()
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

private let start = Date(timeIntervalSince1970: 1767225600)
private let redirect = "org.example.sizeup:/callback"
private func held(for seconds: Double = 900) -> Tokens { Tokens(access: "a0", refresh: "r0", device: "d", expires: start.addingTimeInterval(seconds)) }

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
    #expect(store.held.withLock { $0?.refresh } == "r1")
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
    #expect(store.held.withLock { $0?.refresh } == "r1")
}

@Test func aLostAnswerIsNotTheEndOfTheSignIn() async throws {
    let store = Store(held(for: 0)), desk = Desk(), phone = signIn(store, desk)
    await desk.lose()
    await #expect(throws: HubFailure.unreachable) { try await phone.token() }
    #expect(store.held.withLock { $0 } == held(for: 0))
    #expect(try await phone.token() == "a2")
    #expect(await desk.asked.map { $0["refresh_token"] } == ["r0", "r0"])
}

@Test(arguments: [(409, "x", HubFailure.busy), (429, "x", .busy), (503, "x", .busy), (400, "invalid_request", .unexpected),
                  (401, "invalid_client", .unexpected), (403, "x", .unexpected), (426, "upgrade_required", .updateNeeded)])
func onlyThePlainWordOfTheHubEndsASignIn(status: Int, error: String, failure: HubFailure) async {
    let store = Store(held(for: 0)), desk = Desk(), phone = signIn(store, desk)
    await desk.next(status, #"{"error":"\#(error)"}"#)
    await #expect(throws: failure) { try await phone.token() }
    #expect(await phone.isSignedIn == true && store.held.withLock { $0 } != nil)
}

@Test(arguments: [(400, "invalid_grant", HubFailure.signInNeeded), (401, "device_revoked", .signInNeeded), (401, "user_inactive", .accountInactive)])
func aRevokedPhoneForgetsItsTokens(status: Int, error: String, failure: HubFailure) async {
    let store = Store(held(for: 0)), desk = Desk(), phone = signIn(store, desk)
    await desk.next(status, #"{"error":"\#(error)"}"#)
    await #expect(throws: failure) { try await phone.token() }
    #expect(await phone.isSignedIn == false && store.held.withLock { $0 } == nil)
}

@Test func aHubBroughtBackFromACopyIsAskedWithTheTokenBefore() async throws {
    let store = Store(held(for: 0)), desk = Desk(), phone = signIn(store, desk)
    #expect(try await phone.token() == "a1")
    await desk.next(400, #"{"error":"invalid_grant"}"#)
    #expect(try await phone.token(insteadOf: "a1") == "a3")
    #expect(await desk.asked.map { $0["refresh_token"] } == ["r0", "r1", "r0"])

    for _ in 1...2 { await desk.next(400, #"{"error":"invalid_grant"}"#) }
    await #expect(throws: HubFailure.signInNeeded) { try await phone.token(insteadOf: "a3") }
    #expect(await phone.isSignedIn == false && store.held.withLock { $0 } == nil)
}

@Test func aPhoneNotUnlockedYetIsNotSignedOut() async throws {
    let store = Store(held(), isLocked: true), phone = signIn(store, Desk())
    #expect(await phone.isSignedIn == nil)
    await #expect(throws: HubFailure.phoneLocked) { try await phone.token() }
    store.isLocked.withLock { $0 = false }
    #expect(try await phone.token() == "a0")
}

@Test func signingOutWinsOverARenewalOnItsWay() async throws {
    let store = Store(held(for: 0)), desk = Desk(), phone = signIn(store, desk)
    await desk.hold(true)
    let renewal = Task { try await phone.token() }
    while await desk.asked.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
    let out = Task { await phone.signOut() }
    while store.held.withLock({ $0 }) != nil { try await Task.sleep(for: .milliseconds(2)) }
    await desk.hold(false)
    await out.value
    await #expect(throws: HubFailure.signInNeeded) { try await renewal.value }
    #expect(await phone.isSignedIn == false && store.held.withLock { $0 } == nil)
    #expect(await desk.asked.last?["token"] == "r0")
}

@Test func aTokenTheHubRefusesIsReplacedOnce() async throws {
    let desk = Desk(), phone = signIn(Store(held()), desk), fake = FakeHub(401, Data(#"{"error":{"code":"token_expired","message":"x"}}"#.utf8))
    await #expect(throws: HubFailure.signInNeeded) { try await fake.client(phone).board() }
    #expect(await fake.asked?.headerFields[.authorization] == "Bearer a1")
    #expect(await desk.asked.count == 1)
}

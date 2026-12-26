import CryptoKit
import Foundation
import Security

/// What lets this phone read the hub. The access part lasts minutes; the refresh part gets the next one, and changes each time.
public struct Tokens: Codable, Equatable, Sendable {
    public let access: String, refresh: String, device: String
    public let issued: Date, expires: Date
    /// When the person has to sign in themselves again. Nil from a hub, or a version of the app, that didn't say it.
    var sessionEnds: Date?
    /// The refresh part before this one. A hub brought back from a copy may know only that.
    var previous: String?
}

/// What the phone holds of its sign-in.
public struct Kept: Codable, Equatable, Sendable {
    public var tokens: Tokens?
    /// What the hub calls this phone. Kept when a sign-in ends, so that the next one doesn't count as another phone.
    public var device: String?
    /// Signed out here, and the hub hasn't heard of it yet.
    public var goodbyes: [Goodbye] = []

    public struct Goodbye: Codable, Equatable, Sendable { let device: String, refresh: String }
    public init() {}
}

public protocol TokenStore: Sendable {
    /// Throws when it can't tell, as before the phone's first unlock. That isn't the same as having none.
    func read() throws -> Kept
    func write(_ kept: Kept) throws
}

/// Kept on this phone only, never in a backup, and readable while it is locked: an alert can come then.
public struct Keychain: TokenStore {
    struct Failure: Error { let status: OSStatus }
    private let service: String, account: String

    public init(service: String, account: String = "tokens") { (self.service, self.account) = (service, account) }

    private var item: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    public func read() throws -> Kept { try value() ?? Kept() }
    public func write(_ kept: Kept) throws { try set(kept) }

    public func value<Value: Decodable>() throws -> Value? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw Failure(status: status) }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    public func set(_ new: some Encodable) throws {
        let value: [CFString: Any] = [kSecValueData: try JSONEncoder().encode(new),
                                      kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(item.merging(value) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}

/// Gives each request to the hub its token.
public protocol Credential: Sendable {
    /// `refused`: the one the hub has just said no to, so another is needed.
    func token(insteadOf refused: RefusedToken?) async throws(HubFailure) -> String
}

public struct RefusedToken: Sendable {
    let token: String
    /// The hub said more than that it ran out: this phone or its person may be off the list.
    let isRevoked: Bool
}

/// The sign-in of this phone: through the department's own sign-in page once, then renewed by itself.
public actor SignIn: Credential {
    /// Which app this is, as the hub's settings know it.
    public struct App: Sendable {
        public let hub: URL, client: String, redirect: String, version: String
        public init(hub: URL, client: String, redirect: String, version: String) {
            (self.hub, self.client, self.redirect, self.version) = (hub, client, redirect, version)
        }
    }

    /// One visit to the sign-in page. What it returns with is good for this one only.
    public struct Visit: Sendable {
        public let page: URL
        let state: String, verifier: String
    }

    typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let app: App
    private let store: any TokenStore
    private let send: Send
    private let now: @Sendable () -> Date
    private var kept: Kept?
    private var isUnsaved = false
    private var renewal: Task<Result<Tokens, HubFailure>, Never>?
    /// What requests were given under this sign-in, and under those before it.
    private var given: Set<String> = [], past: Set<String> = []
    private let ending: AsyncStream<HubFailure>.Continuation

    /// Each time the hub ends the sign-in, and why. Not for `signOut`.
    public nonisolated let endings: AsyncStream<HubFailure>
    /// `sessionEnds`, each time it changes: a renewal can bring it, with the app on no screen.
    public nonisolated let ends: AsyncStream<Date?>
    private let endsChange: AsyncStream<Date?>.Continuation

    public init(app: App, store: any TokenStore) {
        self.init(app: app, store: store, send: { try await URLSession.hub.data(for: $0) })
    }

    init(app: App, store: any TokenStore, send: @escaping Send, now: @escaping @Sendable () -> Date = { .now }) {
        (self.app, self.store, self.send, self.now) = (app, store, send, now)
        (endings, ending) = AsyncStream.makeStream()
        (ends, endsChange) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// Nil when it can't be told yet: the phone hasn't been unlocked since it started.
    public var isSignedIn: Bool? { (try? current()).map { $0.tokens != nil } }

    /// What the hub calls this phone: the same name again only for the same person. Kept when a sign-in runs out.
    public var device: String? { (try? current())?.device }

    /// When the person has to sign in themselves again, whatever the app does until then.
    public var sessionEnds: Date? { (try? current())?.tokens?.sessionEnds }

    // MARK: signing in

    public func visit(deviceName: String) -> Visit {
        let state = Self.random(), verifier = Self.random()
        var page = URLComponents(url: app.hub.appending(path: "auth/v1/authorize"), resolvingAgainstBaseURL: false)!
        page.queryItems = [
            .init(name: "response_type", value: "code"), .init(name: "client_id", value: app.client),
            .init(name: "redirect_uri", value: app.redirect), .init(name: "state", value: state),
            .init(name: "code_challenge", value: Self.challenge(verifier)), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "device_name", value: String(deviceName.prefix(60))),
        ]
        if let device = kept?.device { page.queryItems?.append(.init(name: "device_id", value: device)) }
        // (a name with "+" in it: the hub reads a bare one as a space)
        page.percentEncodedQuery = page.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return Visit(page: page.url!, state: state, verifier: verifier)
    }

    /// `returned`: where the sign-in page sent the app back to. Whether it is someone else than who was signed in here;
    /// `makeWay` is called before their sign-in takes the place, so that nothing of the one before goes out under it.
    @discardableResult
    public func finish(_ visit: Visit, returned: URL, makeWay: @Sendable () async -> Void = {}) async throws(HubFailure) -> Bool {
        let items = URLComponents(url: returned, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func only(_ name: String) -> String? {
            let values = items.filter { $0.name == name }
            return values.count == 1 ? values[0].value : nil
        }
        guard only("state") == visit.state, let code = only("code") else { throw .unexpected }
        var facts = ["grant_type": "authorization_code", "code": code, "code_verifier": visit.verifier, "redirect_uri": app.redirect]
        facts["device_id"] = kept?.device
        let new = try await ask(facts)
        // (the hub gives a phone the same name again only for the same person)
        let isOther = kept?.tokens.map { $0.device != new.device } ?? false
        if isOther { await makeWay() }
        if kept?.tokens?.device != new.device { (past, given) = (past.union(given), []) }
        renewal = nil
        change {
            if isOther, let old = $0.tokens { $0.goodbyes.append(.init(device: old.device, refresh: old.refresh)) }
            $0.tokens = new
            $0.device = new.device
            // (the same phone to the hub: it has dropped what came before, and a goodbye would be for this sign-in)
            $0.goodbyes.removeAll { $0.device == new.device }
        }
        return isOther
    }

    /// Off this phone at once. The hub hears of it now, or from `sayGoodbyes` later.
    public func signOut() async {
        renewal = nil
        change {
            if let old = $0.tokens { $0.goodbyes.append(.init(device: old.device, refresh: old.refresh)) }
            $0.tokens = nil
        }
        await sayGoodbyes()
    }

    /// Tells the hub which sign-ins ended here without its knowing: until then they count as phones, and get alerts.
    public func sayGoodbyes() async {
        if isUnsaved { change { _ in } }
        for goodbye in (try? current())?.goodbyes ?? [] {
            // (the hub's own answer: the sign-in page of a public Wi-Fi is a 200 too)
            guard let (data, response) = try? await send(request("auth/v1/revoke", ["token": goodbye.refresh])),
                  (response as? HTTPURLResponse)?.statusCode == 200, (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return }
            change { $0.goodbyes.removeAll { $0 == goodbye } }
        }
    }

    // MARK: staying signed in

    public func token(insteadOf refused: RefusedToken? = nil) async throws(HubFailure) -> String {
        let held: Tokens?
        do { held = try current().tokens } catch { throw .phoneLocked }
        if isUnsaved { change { _ in } }
        guard let held else { throw .signInNeeded }
        // (a request of whoever was signed in before must not go out again under this one's name)
        if let refused, past.contains(refused.token) { throw .signInNeeded }
        let age = now().timeIntervalSince(held.issued)
        if held.access == refused?.token {
            // (new, and refused all the same: another won't help, and asking for one with every request would do harm)
            if refused?.isRevoked == false, (0..<60).contains(age) { throw .unexpected }
        // (a minute early: a slow request must not arrive with one that has just ended)
        } else if held.expires.timeIntervalSince(now()) > 60 { return give(held) }
        return try await give(renewed(held))
    }

    private func give(_ tokens: Tokens) -> String {
        given.insert(tokens.access)
        return tokens.access
    }

    /// One renewal at a time, and it isn't given up with the screen that wanted it: its answer holds the only next token.
    private func renewed(_ old: Tokens) async throws(HubFailure) -> Tokens {
        if let renewal { return try await renewal.value.get() }
        let task = Task { await renew(old) }
        renewal = task
        let result = await task.value
        if renewal == task { renewal = nil }
        return try result.get()
    }

    private func renew(_ old: Tokens) async -> Result<Tokens, HubFailure> {
        do throws(HubFailure) {
            let new = try await next(after: old)
            // (signed out, or in as someone else, while it was on its way)
            guard kept?.tokens?.refresh == old.refresh else { return .failure(.signInNeeded) }
            change { $0.tokens = new }
            return .success(new)
        } catch {
            if [.signInNeeded, .accountInactive].contains(error), kept?.tokens?.refresh == old.refresh {
                change { $0.tokens = nil }
                ending.yield(error)
            }
            return .failure(error)
        }
    }

    private func next(after old: Tokens) async throws(HubFailure) -> Tokens {
        var new: Tokens
        do {
            new = try await ask(["grant_type": "refresh_token", "refresh_token": old.refresh])
            new.previous = old.refresh
        } catch {
            // (only soon after it was replaced: later it isn't good for anything)
            guard error == .signInNeeded, let previous = old.previous, now().timeIntervalSince(old.issued) < 86400 else { throw error }
            new = try await ask(["grant_type": "refresh_token", "refresh_token": previous])
            new.previous = previous
        }
        return new
    }

    private func current() throws -> Kept {
        if let kept { return kept }
        let read = try store.read()
        kept = read
        return read
    }

    /// The keychain first, so that what a request uses is never newer than what a restarted app finds. If it can't be
    /// written now, `token` tries again.
    private func change(_ what: (inout Kept) -> Void) {
        guard var new = try? current() else { return }
        let ends = new.tokens?.sessionEnds
        what(&new)
        if new.tokens?.sessionEnds != ends { endsChange.yield(new.tokens?.sessionEnds) }
        do { try store.write(new); isUnsaved = false } catch { isUnsaved = true }
        kept = new
    }

    // MARK: the hub's answers

    private struct Answer: Decodable {
        let access_token: String, refresh_token: String, device_id: String
        let expires_in: Double
        let session_expires_at: Double?
    }

    private struct Refusal: Decodable { let error: String }

    private func ask(_ facts: [String: String]) async throws(HubFailure) -> Tokens {
        let asked = now(), data: Data, response: URLResponse
        do { (data, response) = try await send(request("auth/v1/token", facts)) } catch { throw error is URLError ? .unreachable : .unexpected }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw .unexpected }
        if status == 200 {
            guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw .unexpected }
            return Tokens(access: answer.access_token, refresh: answer.refresh_token, device: answer.device_id, issued: asked,
                          expires: asked.addingTimeInterval(answer.expires_in),
                          sessionEnds: answer.session_expires_at.map(Date.init(timeIntervalSince1970:)))
        }
        // Only the hub's own plain word ends a sign-in. Anything else may come from what is between it and the phone.
        throw switch (status, (try? JSONDecoder().decode(Refusal.self, from: data))?.error) {
        case (400, "invalid_grant"), (401, "device_revoked"): .signInNeeded
        case (401, "user_inactive"): .accountInactive
        case (403, "device_limit"): .tooManyPhones
        case (426, _): .updateNeeded
        case (409, _), (429, _), (500..., _): .busy
        default: .unexpected
        }
    }

    private func request(_ path: String, _ facts: [String: String]) -> URLRequest {
        var request = URLRequest(url: app.hub.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(facts.merging(["client_id": app.client, "app_version": app.version]) { $1 })
        return request
    }

    // MARK: PKCE

    /// 32 random bytes, which only this app knows: a code caught on its way back is no use to another.
    private static func random() -> String { base64URL(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }
    static func challenge(_ verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }
    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

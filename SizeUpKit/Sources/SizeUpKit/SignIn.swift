import CryptoKit
import Foundation
import Security

/// What lets this phone read the hub. The access part lasts minutes; the refresh part gets the next one, and changes each time.
public struct Tokens: Codable, Equatable, Sendable {
    public let access: String, refresh: String, device: String
    public let expires: Date
    /// The refresh part before this one. A hub brought back from a copy may know only that.
    var previous: String?
}

public protocol TokenStore: Sendable {
    /// Throws when it can't tell, as before the phone's first unlock. That isn't the same as having none.
    func read() throws -> Tokens?
    func write(_ tokens: Tokens?) throws
}

/// Kept on this phone only, never in a backup, and readable while it is locked: an alert can come then.
public struct Keychain: TokenStore {
    struct Failure: Error { let status: OSStatus }
    private let service: String

    public init(service: String) { self.service = service }

    private var item: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "tokens"]
    }

    public func read() throws -> Tokens? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw Failure(status: status) }
        return try? JSONDecoder().decode(Tokens.self, from: data)
    }

    public func write(_ tokens: Tokens?) throws {
        guard let tokens else {
            let status = SecItemDelete(item as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
            return
        }
        let value: [CFString: Any] = [kSecValueData: try JSONEncoder().encode(tokens),
                                      kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(item.merging(value) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}

/// Gives each request to the hub its token.
public protocol Credential: Sendable {
    /// `refused`: the token the hub has just said no to, so another is needed.
    func token(insteadOf refused: String?) async throws(HubFailure) -> String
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
    private var tokens: Tokens?
    private var isRead = false
    private var renewal: Task<Result<Tokens, HubFailure>, Never>?

    public init(app: App, store: any TokenStore) {
        self.init(app: app, store: store, send: { try await URLSession.hub.data(for: $0) })
    }

    init(app: App, store: any TokenStore, send: @escaping Send, now: @escaping @Sendable () -> Date = { .now }) {
        (self.app, self.store, self.send, self.now) = (app, store, send, now)
    }

    /// Nil when it can't be told yet: the phone hasn't been unlocked since it started.
    public var isSignedIn: Bool? {
        do { return try current() != nil } catch { return nil }
    }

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
        // (a name with "+" in it: the hub reads a bare one as a space)
        page.percentEncodedQuery = page.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return Visit(page: page.url!, state: state, verifier: verifier)
    }

    /// `returned`: where the sign-in page sent the app back to.
    public func finish(_ visit: Visit, returned: URL) async throws(HubFailure) {
        let items = URLComponents(url: returned, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func only(_ name: String) -> String? {
            let values = items.filter { $0.name == name }
            return values.count == 1 ? values[0].value : nil
        }
        guard only("state") == visit.state, let code = only("code") else { throw .unexpected }
        let new = try await ask(["grant_type": "authorization_code", "code": code, "code_verifier": visit.verifier,
                                 "redirect_uri": app.redirect])
        renewal = nil
        keep(new)
    }

    /// Off this phone at once, whether or not the hub hears of it.
    public func signOut() async {
        let old = try? current()
        keep(nil)
        renewal = nil
        guard let old else { return }
        _ = try? await send(request("auth/v1/revoke", ["token": old.refresh]))
    }

    // MARK: staying signed in

    public func token(insteadOf refused: String? = nil) async throws(HubFailure) -> String {
        let held: Tokens?
        do { held = try current() } catch { throw .phoneLocked }
        guard let held else { throw .signInNeeded }
        // (a minute early: a slow request must not arrive with one that has just ended)
        if held.access != refused, held.expires.timeIntervalSince(now()) > 60 { return held.access }
        return try await renewed(held).access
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
            guard tokens?.refresh == old.refresh else { return .failure(.signInNeeded) }
            keep(new)
            return .success(new)
        } catch {
            if [.signInNeeded, .accountInactive].contains(error), tokens?.refresh == old.refresh { keep(nil) }
            return .failure(error)
        }
    }

    private func next(after old: Tokens) async throws(HubFailure) -> Tokens {
        var new: Tokens
        do {
            new = try await ask(["grant_type": "refresh_token", "refresh_token": old.refresh])
            new.previous = old.refresh
        } catch {
            guard error == .signInNeeded, let previous = old.previous else { throw error }
            new = try await ask(["grant_type": "refresh_token", "refresh_token": previous])
            new.previous = previous
        }
        return new
    }

    private func current() throws -> Tokens? {
        if !isRead {
            tokens = try store.read()
            isRead = true
        }
        return tokens
    }

    /// The keychain first, so that what a request uses is never newer than what a restarted app finds. If it can't be
    /// written, the sign-in still works until the app is closed.
    private func keep(_ new: Tokens?) {
        try? store.write(new)
        (tokens, isRead) = (new, true)
    }

    // MARK: the hub's answers

    private struct Answer: Decodable {
        let access_token: String, refresh_token: String, device_id: String
        let expires_in: Double
    }

    private struct Refusal: Decodable { let error: String }

    private func ask(_ facts: [String: String]) async throws(HubFailure) -> Tokens {
        let asked = now(), data: Data, response: URLResponse
        do { (data, response) = try await send(request("auth/v1/token", facts)) } catch { throw error is URLError ? .unreachable : .unexpected }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw .unexpected }
        if status == 200 {
            guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw .unexpected }
            return Tokens(access: answer.access_token, refresh: answer.refresh_token, device: answer.device_id,
                          expires: asked.addingTimeInterval(answer.expires_in))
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

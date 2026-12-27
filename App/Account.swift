import AuthenticationServices
import SizeUpKit
import SwiftUI

/// Whether this phone is signed in, and the way in and out.
@Observable @MainActor
final class Account {
    enum State { case unknown, noHub, signedOut, signedIn }

    private(set) var state: State
    /// Why the sign-in ended, or why the last try didn't work.
    private(set) var failure: HubFailure?
    private(set) var isBusy = false
    /// When the person has to sign in themselves again; nil if the hub hasn't said.
    private(set) var sessionEnds: Date?
    /// Counts the times that someone signed in over someone else.
    private(set) var person = 0
    /// Has the app forget all it knows of the one before.
    @ObservationIgnored var makeWay: @MainActor () -> Void = {}
    /// Starts sending what may not be lost by signing out; returns the wait for it, nil when there is nothing.
    @ObservationIgnored var lastWord: @MainActor () -> (@MainActor () async -> Void)? = { nil }
    private let signIn: SignIn?

    init(hub: Hub) {
        signIn = hub.signIn
        state = hub.client == nil ? .noHub : hub.signIn == nil ? .signedIn : .unknown
    }

    /// What the hub calls this phone; a local hub's made-up device has one name.
    func device() async -> String? {
        guard let signIn else { return "local" }
        return await signIn.device
    }

    /// Not for a local hub that takes a made-up device.
    var canSignOut: Bool { signIn != nil }

    /// As the app comes on screen.
    func read() async {
        #if DEBUG
        // A screen test holds the first reading back, so that what comes before it (a tapped link) is seen to be kept.
        if state == .unknown, let held = ProcessInfo.processInfo.environment["SIZEUP_SIGN_IN_AFTER"].flatMap(Double.init) {
            try? await Task.sleep(for: .seconds(held))
        }
        #endif
        // (nil: the phone hasn't been unlocked yet, so what was known stays)
        guard let signIn, let isSignedIn = await signIn.isSignedIn else { return }
        if state == .unknown { state = isSignedIn ? .signedIn : .signedOut }
        // (`follow` missed it)
        if state == .signedIn, !isSignedIn { (state, failure) = (.signedOut, .signInNeeded) }
        sessionEnds = await signIn.sessionEnds
        await signIn.sayGoodbyes()
    }

    /// Hears from the sign-in itself when the hub ends it.
    func follow() async {
        guard let signIn else { return }
        for await why in signIn.endings { (state, failure, sessionEnds) = (.signedOut, why, nil) }
    }

    func followEnds() async {
        guard let signIn else { return }
        for await ends in signIn.ends { sessionEnds = ends }
    }

    func signIn(through browser: WebAuthenticationSession) async {
        guard let signIn, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        failure = nil
        let visit = await signIn.visit(deviceName: UIDevice.current.name)
        do {
            // (in a browser of its own: nobody else's sign-in is there, and this one doesn't stay in Safari)
            let returned = try await browser.authenticate(using: visit.page, callback: Hub.callback, preferredBrowserSession: .ephemeral, additionalHeaderFields: [:])
            if try await signIn.finish(visit, returned: returned, makeWay: { await self.makeWay() }) {
                // (again: a request on its way may have brought something back)
                makeWay()
                person += 1
                Task { await signIn.sayGoodbyes() }
            }
            state = .signedIn
            sessionEnds = await signIn.sessionEnds
        } catch let error as HubFailure {
            failure = error
        } catch {
            // (closed by the person: they know)
            if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin { failure = .unexpected }
        }
    }

    func signOut() async {
        // (taken before the app forgets, and sent while the sign-in still works; the screen doesn't wait for it)
        let last = lastWord()
        (state, failure, sessionEnds) = (.signedOut, nil, nil)
        await last?()
        await signIn?.signOut()
    }
}

/// The hub this build speaks with, and what the app calls itself there.
struct Hub {
    /// Nil when there is none.
    var url: URL?
    var client: HubClient?
    var signIn: SignIn?
    /// Where what the person said waits until the hub has it.
    var outbox: KeychainOutbox?
    /// A press of the incoming-page button that has no answer yet.
    var press: KeychainPress?
    /// Site information, where the hub has it on.
    var site: (any SiteHub)?

    private static let app = Bundle.main.bundleIdentifier!
    private static let returnPath = "/app/signed-in"

    /// `SIZEUP_HUB_HOST` in Config/Local.xcconfig. Never in the Simulator: that is for invented calls.
    private static let host: String? = {
        #if targetEnvironment(simulator)
        nil
        #else
        (Bundle.main.object(forInfoDictionaryKey: "SizeupHubHost") as? String).flatMap { $0.wholeMatch(of: /[a-z0-9-]+(\.[a-z0-9-]+)+/) == nil ? nil : $0 }
        #endif
    }()

    /// Where the sign-in page sends the app back to. The hub's settings must name it.
    static let callback: ASWebAuthenticationSession.Callback = host.map { .https(host: $0, path: returnPath) } ?? .customScheme(app)

    static let configured: Hub = {
        if let host { return through(URL(string: "https://\(host)")!, returningTo: "https://\(host)\(returnPath)", keptAs: app) }
        #if DEBUG && targetEnvironment(simulator)
        // sizeup's tools/mobile_hub.py on this Mac. `SIZEUP_HUB` in the scheme points at another port, and `SIZEUP_SIGN_IN`
        // asks for the real sign-in there, not the made-up device.
        let facts = ProcessInfo.processInfo.environment
        guard let hub = URL(string: facts["SIZEUP_HUB"] ?? "http://127.0.0.1:8090"), ["127.0.0.1", "localhost"].contains(hub.host()) else { return Hub() }
        var made = facts["SIZEUP_SIGN_IN"] == nil ? Hub(url: hub, client: HubClient(hub: hub, credential: FixedToken("dev-local")))
            : through(hub, returningTo: "\(app):/callback", keptAs: "\(app).local")
        // `SIZEUP_SITE` in the scheme: invented site information, without a hub that has it.
        made.site = SiteStandIn(facts["SIZEUP_SITE"]).map { $0 as any SiteHub } ?? made.client.map { HubSite($0) }
        return made
        #else
        return Hub()
        #endif
    }()

    private static func through(_ hub: URL, returningTo redirect: String, keptAs service: String) -> Hub {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let signIn = SignIn(app: .init(hub: hub, client: "sizeup-ios", redirect: redirect, version: version), store: Keychain(service: service))
        let client = HubClient(hub: hub, credential: signIn)
        return Hub(url: hub, client: client, signIn: signIn, outbox: KeychainOutbox(service: service), press: KeychainPress(service: service), site: HubSite(client))
    }
}

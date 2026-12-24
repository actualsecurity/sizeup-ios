import AuthenticationServices
import SizeUpKit
import SwiftUI

/// Whether this phone is signed in, and the way in and out.
@Observable @MainActor
final class Account {
    enum State { case unknown, signedOut, signedIn }

    private(set) var state: State
    /// Why the sign-in ended, or why the last try didn't work.
    private(set) var failure: HubFailure?
    private(set) var isBusy = false
    private let signIn: SignIn?

    /// Without a sign-in: a local hub that takes a made-up device.
    init(signIn: SignIn?) {
        self.signIn = signIn
        state = signIn == nil ? .signedIn : .unknown
    }

    var canSignOut: Bool { signIn != nil }

    /// `ended`: what a read of the hub failed with, when it may be the end of the sign-in.
    func read(ended: HubFailure? = nil) async {
        // (nil: the phone hasn't been unlocked yet, so what was known stays)
        guard let signIn, !isBusy, let isSignedIn = await signIn.isSignedIn else { return }
        if !isSignedIn, state == .signedIn { failure = ended ?? .signInNeeded }
        state = isSignedIn ? .signedIn : .signedOut
    }

    func signIn(through browser: WebAuthenticationSession) async {
        guard let signIn, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        failure = nil
        let visit = await signIn.visit(deviceName: UIDevice.current.name)
        do {
            // (in a browser of its own: nobody else's sign-in is there, and this one doesn't stay in Safari)
            let returned = try await browser.authenticate(using: visit.page, callback: .customScheme(Hub.scheme), preferredBrowserSession: .ephemeral, additionalHeaderFields: [:])
            try await signIn.finish(visit, returned: returned)
            state = .signedIn
        } catch let error as HubFailure {
            failure = error
        } catch {
            // (closed by the person: they know)
            if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin { failure = .unexpected }
        }
    }

    func signOut() async {
        await signIn?.signOut()
        (state, failure) = (.signedOut, nil)
    }
}

/// The hub this build speaks with, and what the app calls itself there.
enum Hub {
    /// Where the sign-in page sends the app back to: `<bundle ID>:/callback`, which the hub's settings must name.
    static let scheme = Bundle.main.bundleIdentifier!

    static let configured: (client: HubClient?, signIn: SignIn?) = {
        #if DEBUG
        // sizeup's tools/mobile_hub.py on this Mac. `SIZEUP_HUB` in the scheme points at another port, and `SIZEUP_SIGN_IN`
        // asks for the real sign-in there, not the made-up device.
        let facts = ProcessInfo.processInfo.environment
        if host.isEmpty || facts["SIZEUP_HUB"] != nil {
            guard let hub = URL(string: facts["SIZEUP_HUB"] ?? "http://127.0.0.1:8090"), ["127.0.0.1", "localhost"].contains(hub.host()) else { return (nil, nil) }
            guard facts["SIZEUP_SIGN_IN"] != nil else { return (HubClient(hub: hub, credential: FixedToken("dev-local")), nil) }
            return through(hub, keptAs: "\(scheme).local")
        }
        #endif
        guard !host.isEmpty, let hub = URL(string: "https://\(host)") else { return (nil, nil) }
        return through(hub, keptAs: scheme)
    }()

    /// `SIZEUP_HUB_HOST` in Config/Local.xcconfig.
    private static let host = Bundle.main.object(forInfoDictionaryKey: "SizeupHubHost") as? String ?? ""

    private static func through(_ hub: URL, keptAs service: String) -> (HubClient?, SignIn?) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let signIn = SignIn(app: .init(hub: hub, client: "sizeup-ios", redirect: "\(scheme):/callback", version: version), store: Keychain(service: service))
        return (HubClient(hub: hub, credential: signIn), signIn)
    }
}

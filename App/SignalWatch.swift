import ActivityKit
import BackgroundTasks
import SizeUpKit
import SizeUpLock
import UIKit

/// Wakes the app once there is a signal again, so that what waits in the outbox goes with no screen up.
///
/// A transfer in a background `URLSession` waits for a connection, also with the app ended (not after a force-quit), and
/// iOS starts the app when it is over. This one asks for one page at the hub's door with no key and no sign-in: being
/// refused there is answer enough. What was said is then sent the usual way, with the sign-in. At most one waits.
/// A background refresh, when iOS grants one, is the second chance.
@MainActor final class SignalWatch: NSObject {
    private static let identifier = "\(Bundle.main.bundleIdentifier!).signal"
    private let page: URL?
    /// Sends what waits. While something still does, how long from now to try again (`Crew.sendWaiting`).
    var send: (@MainActor () async -> Duration?)?
    /// Something else than what `wait` was told of waits too, so the waiting isn't called off.
    var alsoWaiting: @MainActor () -> Bool = { false }
    private var work: Task<Void, Never>?
    /// iOS's, for when what it woke the app for is done.
    private var done: (@MainActor () -> Void)?

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.timeoutIntervalForResource = 24 * 3600                          // (later nothing is sent)
        (configuration.httpCookieStorage, configuration.urlCredentialStorage, configuration.urlCache) = (nil, nil, nil)
        return URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }()

    /// `hub`: nil with no hub to send to.
    init(hub: URL?) {
        page = hub?.appending(path: "api/v1/meta")
        super.init()
        // (made now: what finished while the app was ended is told to it)
        if page != nil { _ = session }
    }

    func wait(_ isWaiting: Bool) {
        guard let page else { return }
        let isWaiting = isWaiting || alsoWaiting()
        session.getAllTasks { [session] tasks in
            let waiting = tasks.filter { $0.state == .running || $0.state == .suspended }
            if !isWaiting { waiting.forEach { $0.cancel() } }
            else if waiting.isEmpty { session.downloadTask(with: page).resume() }
        }
        if isWaiting { askForRefresh(in: .seconds(5 * 60)) }
    }

    /// The same request as the lock screen's: iOS keeps one refresh per app, and the last asked for counts. So with a
    /// card up it is never later than the card's own 5 minutes.
    private func askForRefresh(in pause: Duration) {
        let isCardUp = Activity<CallAttributes>.activities.contains { $0.activityState == .active || $0.activityState == .stale }
        let pause = isCardUp ? min(pause, .seconds(5 * 60)) : pause
        let request = BGAppRefreshTaskRequest(identifier: LockScreen.refresh)
        request.earliestBeginDate = Date(timeIntervalSinceNow: Double(pause.components.seconds))
        try? BGTaskScheduler.shared.submit(request)
    }

    /// What a background refresh does for the outbox, and what follows the transfer's end: another is asked for while
    /// something still waits, as the transfer itself isn't asked for again.
    func refresh() async {
        if let pause = await send?() { askForRefresh(in: pause) }
    }

    func woken(_ identifier: String, done: @escaping @MainActor () -> Void) {
        guard identifier == Self.identifier, page != nil else { return done() }
        self.done = done
        _ = session
    }

    private func arrived() {
        work = Task {
            let sending = Task { await refresh() }
            // (iOS ends an app that takes over 30 seconds)
            let limit = Task {
                try await Task.sleep(for: .seconds(25))
                sending.cancel()
            }
            await sending.value
            limit.cancel()
        }
    }

    private func over() {
        guard let done else { return }
        self.done = nil
        let work = work
        Task {
            await work?.value
            done()
        }
    }
}

// (the session's queue is the main one)
extension SignalWatch: URLSessionDownloadDelegate {
    nonisolated func urlSession(_: URLSession, downloadTask _: URLSessionDownloadTask, didFinishDownloadingTo _: URL) {}

    /// Whatever came back, or nothing: it is time to try.
    nonisolated func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard (error as? URLError)?.code != .cancelled else { return }
        MainActor.assumeIsolated { arrived() }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        MainActor.assumeIsolated { over() }
    }
}

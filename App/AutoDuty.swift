import ActivityKit
import BackgroundTasks
import CoreLocation
import Observation
import SizeUpKit
import SizeUpLock
import UIKit
import UserNotifications

/// The iOS side of `AreaSession`: the circles iOS watches, what of location it has allowed, the notices, and time to
/// send in the background.
@Observable @MainActor
final class AutoDuty {
    let session: AreaSession
    /// What woke the app for automatic duty, and what came of it.
    let checks: CheckLog
    private(set) var need: LocationNeed?
    private(set) var refreshState = BackgroundRefresh.on
    /// What keeps it from working that the person can put right.
    var lack: DutyLack? { DutyLack(isOn: session.isOn && !session.isBusy, location: need, refresh: refreshState) }
    /// iOS still has its own question for that: it shows each once, and after that only its Settings can change it.
    private(set) var mayAsk = false
    @ObservationIgnored private let watch: any RegionWatching
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private let changes = Changes()
    /// Asks to be woken when there is a signal (`SignalWatch`).
    @ObservationIgnored var wake: () -> Void = {}
    /// What waited when last looked: the wake is asked for when something starts to wait, not at every try.
    @ObservationIgnored private var waited = false
    /// Something else of this phone's waits to be sent: it goes before the checks.
    @ObservationIgnored var othersWait: () -> Bool = { false }
    /// How many wakes' works are under way, and the checks waiting for the last of them.
    @ObservationIgnored private var working = 0
    @ObservationIgnored private var checksWaiting: Task<Void, Never>?
    /// What location lacks, on or off: for the checks.
    @ObservationIgnored private var lacking: LocationNeed?

    init(client: HubClient?) {
        let folder = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var watch: (any RegionWatching)?
        #if DEBUG
        watch = MadeWatch()
        // `SIZEUP_AUTODUTY_NEW`: as on a phone where nothing was ever said of it, whatever an earlier test left.
        if ProcessInfo.processInfo.environment["SIZEUP_AUTODUTY_NEW"] != nil { try? FileManager.default.removeItem(at: folder.appending(path: "autoduty.json")) }
        #endif
        let real = watch == nil ? RegionWatch(file: folder.appending(path: "presence.json")) : nil
        self.watch = watch ?? real!
        let checks = CheckLog(file: folder.appending(path: "checks.json"))
        self.checks = checks
        if let client { checks.send(over: client) }
        session = AreaSession(hub: client.map { CheckedHub($0, log: checks) }, watch: self.watch, store: KeptFile(folder.appending(path: "autoduty.json")), tell: Self.tell)
        waited = session.isUnsent
        checks.missing = { [weak self] in
            [self?.lacking?.word, UIApplication.shared.backgroundRefreshStatus != .available ? "refresh" : nil,
             ProcessInfo.processInfo.isLowPowerModeEnabled ? "low_power" : nil].compactMap(\.self)
        }
        if let version = CheckLog.version(of: Bundle.main.infoDictionary) { checks.version = version }
        session.paused = { checks.note($0 ? .paused : .resumed) }
        real?.news = { [weak self] in await self?.inTime { await self?.session.send() } }
        real?.checks = checks
        real?.awake = { [weak self] work in await self?.inTime(work) }
        real?.isOnScreen = { UIApplication.shared.applicationState == .active }
        // (from the "Turn on" tap only)
        real?.ask = { await AlwaysLocation.ask() }
        // (turned off or narrowed in Settings, also while the app is closed)
        changes.changed = { [weak self] in Task { await self?.look() } }
        manager.delegate = changes
        for name in [UIApplication.backgroundRefreshStatusDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.look() }
            }
        }
        // (started before the first unlock: everything waits for it)
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.resume() }
        }
    }

    /// At every launch and every wake: what is still unsent goes.
    func resume() async {
        await inTime { await session.resume() }
        await look()
    }

    /// Notes one wake, and what the phone holds after it where that was found just now.
    func checked(_ cause: Check.Cause, _ work: @MainActor () async -> Void) async {
        let id = session.isOn && !session.isPaused ? checks.begin(cause) : nil
        working += 1
        await work()
        working -= 1
        checks.end(id, watch.report(), isOn: session.isOn && !session.isPaused)
        sendChecksLast()
    }

    /// When the app comes to the front: the person may have been in Settings.
    func refresh() async {
        checks.cameToFront()
        await look()
        await checked(.opened) { await session.refresh() }
        noteWaiting()
        sendChecksLast()
        // (whatever was looked at or not, a phone with nothing to say looks further while the app is in front)
        session.startSearch()
    }

    /// The app left the screen: the looking ends with it.
    func leftScreen() { session.stopSearch() }

    /// Only from the person's tap, with the app in front: iOS takes "Always" no other way. It asks them then
    /// (`AlwaysLocation`).
    func turnOn() async {
        let id = checks.begin(.opened)
        await session.turnOn()
        checks.end(id, watch.report(), isOn: session.isOn && !session.isPaused)
        noteWaiting()
        await look()
        await askToBeWoken()
    }

    /// Woken for something else: says again that the person is still here (`AreaSession.confirm`).
    func confirm() async {
        await inTime {
            // (first, and also when nothing is due: the refresh that woke the app is used up)
            await askToBeWoken()
            await session.confirm()
        }
    }

    /// A background refresh in an hour or so, which iOS grants or doesn't. Never over one asked for already, or while the
    /// call's card is up: that asks for its own, sooner, and iOS keeps only the last.
    private func askToBeWoken() async {
        guard session.isOn, !session.isPaused else { return }
        let name = LockScreen.refresh
        let isAsked = await withCheckedContinuation { done in
            // (iOS answers on a thread of its own: nothing of the main actor's in here)
            BGTaskScheduler.shared.getPendingTaskRequests { @Sendable asked in done.resume(returning: asked.contains { $0.identifier == name }) }
        }
        guard !isAsked, !Activity<CallAttributes>.activities.contains(where: { $0.activityState == .active || $0.activityState == .stale }) else { return }
        let request = BGAppRefreshTaskRequest(identifier: name)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    func turnOff() async {
        await inTime { await session.turnOff() }
        // (off for good: none of them is to go any more)
        checks.clear()
        await look()
    }

    func forget(isForced: Bool = false) async {
        need = nil
        await session.forget(isForced: isForced)
        checks.clear()
    }

    /// From the person's tap: iOS's own question where it still has one, else its Settings.
    func allow() async {
        if mayAsk {
            // (iOS doesn't say so when the answer is no: its Settings are the way from here on)
            mayAsk = false
            await AlwaysLocation.ask()
            await look()
        } else if let settings = URL(string: UIApplication.openSettingsURLString) {
            await UIApplication.shared.open(settings)
        }
    }

    private func readRefresh() -> BackgroundRefresh {
        #if DEBUG
        // `SIZEUP_REFRESH`: as iOS would report it, "off", "low" or "restricted".
        switch ProcessInfo.processInfo.environment["SIZEUP_REFRESH"] {
        case "off": return .off
        case "low": return .lowPower
        case "restricted": return .restricted
        case "on": return .on
        default: break
        }
        // (a screen test's phone is as it is said to be, not as the simulator happens to be set)
        if watch is MadeWatch { return .on }
        #endif
        let status = UIApplication.shared.backgroundRefreshStatus
        return BackgroundRefresh(isAvailable: status == .available, isRestricted: status == .restricted,
                                 isLowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    func look() async {
        refreshState = readRefresh()
        session.background(refreshState)
        #if DEBUG
        // `SIZEUP_LOCATION_NEED`: as where iOS allows location only while the app is open.
        // "ask": and it hasn't been asked for more yet.
        if let made = ProcessInfo.processInfo.environment["SIZEUP_LOCATION_NEED"] {
            mayAsk = made == "ask"
            return need = session.isOn && !session.isBusy ? .always : nil
        }
        #endif
        guard watch is RegionWatch else { return need = nil }
        let status = manager.authorizationStatus
        let isAllowed = status == .authorizedAlways || status == .authorizedWhenInUse
        // ("not asked" again after it was allowed: "Allow Once" has run out)
        let lacks = LocationNeed(isAsked: status != .notDetermined || session.kept.hadLocation, isAllowed: isAllowed,
                                 isAlways: status == .authorizedAlways, isPrecise: manager.accuracyAuthorization == .fullAccuracy)
        lacking = lacks
        // (not while "Turn on" waits for the person's answer to iOS)
        need = session.isOn && !session.isBusy ? lacks : nil
        mayAsk = status == .notDetermined || need == .always && !AlwaysLocation.isAsked
        await inTime { await session.location(isLacking: lacks != nil, isAllowed: isAllowed) }
    }

    private static func tell(_ notice: AreaSession.Notice) {
        let content = UNMutableNotificationContent()
        switch notice {
        case .refresh:
            content.title = "Turn on Background App Refresh"   // (a longer title is cut off on the banner)
            content.body = "With the app closed you won't go on or off duty. Open Sizeup to fix it."
        case .location:
            content.title = "Automatic duty is paused"
            content.body = "You won't show as on duty at the firehouse. Open Sizeup to fix it."
        case .signedOut:
            content.title = "Automatic duty is off"
            content.body = "This iPhone was signed out. Open Sizeup to sign in."
        case .unserved:
            content.title = "Automatic duty is off"
            content.body = "Automatic duty is switched off. Set your duty yourself."
        case .stopped:
            content.title = "Automatic duty is off"
            content.body = "It was turned off, or another of your phones does it now. Open Sizeup."
        }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: AreaSession.notice, content: content, trigger: nil))
    }

    private func inTime(_ work: @MainActor () async -> Void) async {
        let end = holdOn()
        working += 1
        await work()
        working -= 1
        noteWaiting()
        sendChecksLast()
        end()
    }

    /// Asks iOS not to stop the app in the middle: the phone may be in a pocket. Call what comes back when done.
    private func holdOn() -> @MainActor () -> Void {
        var background = UIBackgroundTaskIdentifier.invalid
        let end: @MainActor () -> Void = {
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            background = .invalid
        }
        background = UIApplication.shared.beginBackgroundTask { end() }
        return end
    }

    /// The checks go last of all that a wake sends: after a moment in which nothing more came up, and not while
    /// something else still waits to go. Nothing waits for them.
    private func sendChecksLast() {
        checksWaiting?.cancel()
        let end = holdOn()
        checksWaiting = Task {
            defer { end() }
            guard (try? await Task.sleep(for: .seconds(2))) != nil, working == 0, !othersWait() else { return }
            await session.upload(checks, inFront: UIApplication.shared.applicationState == .active)
        }
    }

    private func noteWaiting() {
        let waits = session.isUnsent
        if waits, !waited { wake() }
        waited = waits
    }

    // (called where the manager was made: the main thread)
    @MainActor private final class Changes: NSObject, @preconcurrency CLLocationManagerDelegate {
        var changed: () -> Void = {}

        func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { changed() }
    }
}

#if DEBUG
/// `SIZEUP_HERE`: for the screen tests, a phone that is where it says, with no iOS circles and no question asked.
/// "none": one that can't be found; a search for it gives up after `SIZEUP_FIND_S` seconds.
@MainActor private final class MadeWatch: RegionWatching {
    private var presence = Presence()
    private let here: Presence.Fix?

    init?() {
        guard let said = ProcessInfo.processInfo.environment["SIZEUP_HERE"] else { return nil }
        let made = said.split(separator: ",").compactMap { Double($0) }
        guard said == "none" || made.count == 2 else { return nil }
        here = made.count == 2 ? Presence.Fix(latitude: made[0], longitude: made[1], accuracy: 10) : nil
    }

    func start(_ regions: [Presence.Region], home: String?) async { presence.watch(regions) }
    func answered() async {}
    func resume() async {}
    func check() async { if let here { presence.saw(here) } }
    func recheck() async { if let here { presence.saw(here, by: .woken) } }
    func seek(found: @MainActor () async -> Void) async -> Bool {
        await check()
        if report() != nil {
            await found()
            return false
        }
        let seconds = ProcessInfo.processInfo.environment["SIZEUP_FIND_S"].flatMap(Double.init) ?? 60
        try? await Task.sleep(for: .seconds(seconds))
        return !Task.isCancelled
    }
    func stop() async { presence.forget() }
    func report() -> Presence.Report? { presence.report() }
    var isByFirehouse: Bool { presence.isInFirehouseCircle }
    func tidy() async {}
}
#endif

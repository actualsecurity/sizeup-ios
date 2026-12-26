import CoreLocation
import Observation
import SizeUpKit
import UIKit
import UserNotifications

/// The iOS side of `AreaSession`: the circles iOS watches, what of location it has allowed, the notices, and time to
/// send in the background.
@Observable @MainActor
final class AutoDuty {
    let session: AreaSession
    private(set) var need: LocationNeed?
    @ObservationIgnored private let watch: any RegionWatching
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private let changes = Changes()

    init(client: HubClient?) {
        let folder = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var watch: (any RegionWatching)?
        #if DEBUG
        watch = MadeWatch()
        #endif
        let real = watch == nil ? RegionWatch(file: folder.appending(path: "presence.json")) : nil
        self.watch = watch ?? real!
        session = AreaSession(hub: client, watch: self.watch, store: KeptFile(folder.appending(path: "autoduty.json")), tell: Self.tell)
        real?.news = { [weak self] in await self?.inTime { await self?.session.send() } }
        // (turned off or narrowed in Settings, also while the app is closed)
        changes.changed = { [weak self] in Task { await self?.look() } }
        manager.delegate = changes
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

    /// When the app comes to the front: the person may have been in Settings.
    func refresh() async {
        await look()
        await session.refresh()
    }

    /// Only from the person's tap, with the app in front: iOS takes "Always" no other way. It asks them then.
    func turnOn() async {
        await session.turnOn()
        await look()
    }

    func turnOff() async {
        await inTime { await session.turnOff() }
        await look()
    }

    func forget() async {
        need = nil
        await session.forget()
    }

    func look() async {
        guard watch is RegionWatch else { return need = nil }
        let status = manager.authorizationStatus
        let isAllowed = status == .authorizedAlways || status == .authorizedWhenInUse
        // ("not asked" again after it was allowed: "Allow Once" has run out)
        let lacks = LocationNeed(isAsked: status != .notDetermined || session.kept.hadLocation, isAllowed: isAllowed,
                                 isAlways: status == .authorizedAlways, isPrecise: manager.accuracyAuthorization == .fullAccuracy)
        need = session.isOn ? lacks : nil
        await inTime { await session.location(isLacking: lacks != nil, isAllowed: isAllowed) }
    }

    private static func tell(_ notice: AreaSession.Notice) {
        let content = UNMutableNotificationContent()
        switch notice {
        case .location:
            content.title = "Automatic duty is paused"
            content.body = "Location is no longer set to Always with Precise Location. Open Sizeup."
        case .stopped:
            content.title = "Automatic duty is off"
            content.body = "It was turned off, or another of your phones does it now. Open Sizeup."
        }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "autoduty", content: content, trigger: nil))
    }

    /// Asks iOS not to stop the app in the middle: the phone may be in a pocket.
    private func inTime(_ work: @MainActor () async -> Void) async {
        var background = UIBackgroundTaskIdentifier.invalid
        let end = {
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            background = .invalid
        }
        background = UIApplication.shared.beginBackgroundTask { end() }
        await work()
        end()
    }

    // (called where the manager was made: the main thread)
    @MainActor private final class Changes: NSObject, @preconcurrency CLLocationManagerDelegate {
        var changed: () -> Void = {}

        func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { changed() }
    }
}

#if DEBUG
/// `SIZEUP_HERE`: for the screen tests, a phone that is where it says, with no iOS circles and no question asked.
@MainActor private final class MadeWatch: RegionWatching {
    private var presence = Presence()
    private let here: Presence.Fix

    init?() {
        guard let made = ProcessInfo.processInfo.environment["SIZEUP_HERE"]?.split(separator: ",").compactMap({ Double($0) }), made.count == 2 else { return nil }
        here = Presence.Fix(latitude: made[0], longitude: made[1], accuracy: 10)
    }

    func start(_ regions: [Presence.Region], home: String?) async { presence.watch(regions) }
    func resume() async {}
    func check() async { presence.saw(here) }
    func stop() async { presence.forget() }
    func report() -> Presence.Report? { presence.report() }
}
#endif

import CoreLocation
import Observation
import SizeUpKit
import UIKit

/// The iOS side of `AreaSession`: the circles iOS watches, what of location it has allowed, and time to send in the
/// background.
@Observable @MainActor
final class AutoDuty {
    let session: AreaSession
    private(set) var need: LocationNeed?
    @ObservationIgnored private let watch: any RegionWatching
    @ObservationIgnored private let manager = CLLocationManager()
    private static let key = "autoDuty"

    init(client: HubClient?) {
        let folder = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let kept = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(AreaSession.Kept.self, from: $0) }
        var watch: (any RegionWatching)?
        #if DEBUG
        watch = MadeWatch()
        #endif
        let real = watch == nil ? RegionWatch(file: folder.appending(path: "presence.json")) : nil
        self.watch = watch ?? real!
        session = AreaSession(hub: client, watch: self.watch, kept: kept ?? AreaSession.Kept()) {
            UserDefaults.standard.set(try? JSONEncoder().encode($0), forKey: Self.key)
        }
        real?.news = { [weak self] in await self?.inTime { await self?.session.send() } }
    }

    func resume() async { await inTime { await session.resume() } }

    /// When the app comes to the front: the person may have been in Settings.
    func refresh() async {
        look()
        await session.refresh()
    }

    /// Only from the person's tap, with the app in front: iOS takes "Always" no other way. It asks them then.
    func turnOn() async {
        await session.turnOn()
        look()
    }

    func turnOff() async {
        await inTime { await session.turnOff() }
        look()
    }

    func forget() async {
        need = nil
        await session.forget()
    }

    func look() {
        let status = manager.authorizationStatus
        need = !session.isOn || watch is RegionWatch == false ? nil
            : LocationNeed(isAsked: status != .notDetermined, isAllowed: status == .authorizedAlways || status == .authorizedWhenInUse,
                           isAlways: status == .authorizedAlways, isPrecise: manager.accuracyAuthorization == .fullAccuracy)
    }

    /// Asks iOS not to stop the app in the middle: the phone may be in a pocket.
    private func inTime(_ work: () async -> Void) async {
        var background = UIBackgroundTaskIdentifier.invalid
        let end = {
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            background = .invalid
        }
        background = UIApplication.shared.beginBackgroundTask { end() }
        await work()
        end()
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

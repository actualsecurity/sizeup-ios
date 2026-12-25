import CoreLocation
import SizeUpKit

/// The person's yes to duty by itself, and the watching it starts. Nothing creates one yet: the list of regions comes
/// from the hub and what `send` sends goes to it, and neither is built.
@Observable @MainActor
final class AutoDuty {
    private(set) var isOn: Bool
    private(set) var need: LocationNeed?
    @ObservationIgnored private let watch: RegionWatch
    @ObservationIgnored private let manager = CLLocationManager()
    private static let key = "autoDuty"

    init(send: @escaping @Sendable (Presence.Report) async -> Void) {
        let folder = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        watch = RegionWatch(file: folder.appending(path: "presence.json"), send: send)
        isOn = UserDefaults.standard.bool(forKey: Self.key)
    }

    /// Only from the person's tap, with the app in front: iOS takes "Always" no other way. It asks them then.
    func turnOn(_ regions: [Presence.Region], home: String?) async {
        isOn = true
        UserDefaults.standard.set(true, forKey: Self.key)
        await watch.start(regions, home: home)
        look()
    }

    /// (The hub has to be told sharing is off too: that is what ends an automatic duty. Not wired.)
    func turnOff() async {
        isOn = false
        UserDefaults.standard.removeObject(forKey: Self.key)
        need = nil
        await watch.stop()
    }

    /// At every launch, also one iOS made for a region.
    func resume() async {
        guard isOn else { return }
        await watch.resume()
        look()
    }

    /// Again when the app comes to the front: the person may have been in Settings.
    func look() {
        let status = manager.authorizationStatus
        need = isOn ? LocationNeed(isAsked: status != .notDetermined, isAllowed: status == .authorizedAlways || status == .authorizedWhenInUse,
                                   isAlways: status == .authorizedAlways, isPrecise: manager.accuracyAuthorization == .fullAccuracy) : nil
    }
}

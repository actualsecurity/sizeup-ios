import Foundation

/// The small copy of the open calls the app leaves for the Home Screen widget. The widget reads only this: it has no
/// sign-in and asks nobody. Signing out removes it.
///
/// Times are seconds since 1970 by this phone's clock.
public struct Glance: Codable, Equatable, Sendable {
    public struct Call: Codable, Equatable, Sendable, Identifiable {
        public var id, type, address: String
        /// 0 when it isn't known.
        public var opened: Double
        public var isEmergency: Bool
        /// The first hazard known of the building. nil says nothing about whether there is one.
        public var hazard: String?
        /// The units responding or there.
        public var units: [String]
        /// Members on the way or there; nil when that isn't known.
        public var coming: Int?

        public init(id: String, type: String, address: String, opened: Double, isEmergency: Bool, hazard: String? = nil,
                    units: [String] = [], coming: Int? = nil) {
            (self.id, self.type, self.address, self.opened, self.isEmergency) = (id, type, address, opened, isEmergency)
            (self.hazard, self.units, self.coming) = (hazard, units, coming)
        }
    }

    public struct Member: Codable, Equatable, Sendable {
        public var name: String
        public var until: Double?
        public init(name: String, until: Double?) { (self.name, self.until) = (name, until) }
    }

    /// The person's own duty, as the others see it.
    public struct Mine: Codable, Equatable, Sendable {
        public var isOn: Bool
        public var until: Double?
        /// A change said here that hasn't gone yet.
        public var isUnsent: Bool
        /// The firehouse they are at; nil for none.
        public var place: String?
        public init(isOn: Bool, until: Double?, isUnsent: Bool, place: String? = nil) {
            (self.isOn, self.until, self.isUnsent, self.place) = (isOn, until, isUnsent, place)
        }

        public func isOn(at time: Double) -> Bool { isOn && until.map { $0 > time } ?? true }
    }

    /// Hazard, units and names are hidden on a locked phone for a person who has switched off widgets' details there
    /// (iOS's own setting); everyone else reads them, as with alerts. False: readable for them too.
    public static let hidesWithLockedAccessOff = true

    /// When all of this was read.
    public var asOf: Double
    /// Emergencies first, then the newest; no more than are shown.
    public var calls: [Call]
    /// Open calls that aren't among them.
    public var more: Int
    /// A mayday, an emergency button or an aircraft emergency: it takes the first place.
    public var alarm: LockedCard.Alarm?
    /// Who is on duty; nil when that isn't known.
    public var duty: [Member]?
    public var mine: Mine?
    /// When the last alert came. A copy read before it is old whatever its time, and nothing read before it is written.
    public var alertAt: Double?
    public var isBehindAnAlert: Bool { alertAt.map { asOf <= $0 } ?? false }

    public init(asOf: Double, calls: [Call], more: Int = 0, alarm: LockedCard.Alarm? = nil, duty: [Member]? = nil, mine: Mine? = nil) {
        (self.asOf, self.calls, self.more, self.alarm, self.duty, self.mine) = (asOf, calls, more, alarm, duty, mine)
    }

    /// How far it can be trusted.
    public enum Age: Sendable {
        case fresh
        /// Shown, marked old.
        case old
        /// Too old to show: a call by now may be another one.
        case gone
    }

    static let old = 10 * 60.0, gone = 2 * 3600.0

    public func age(at time: Double) -> Age {
        time - asOf >= Self.gone ? .gone : isBehindAnAlert || time - asOf >= Self.old ? .old : .fresh
    }

    /// When the widget must be drawn again with nothing new from the app: as this gets old, and as duty runs out.
    public func moments(after now: Double) -> [Double] {
        let ends = (duty?.compactMap(\.until) ?? []) + [mine?.until].compactMap(\.self)
        let all = [asOf + Self.old, asOf + Self.gone] + ends.filter { $0 < asOf + Self.gone }
        return [now] + Set(all.filter { $0 > now }).sorted()
    }

    /// Whether it is worth writing over `last`: something in it changed, or it is a minute newer. Never with an older
    /// reading, nor with one begun before the last alert. `isLeaving`: any change, as the app goes off screen.
    public func replaces(_ last: Glance?, isLeaving: Bool = false, alertAt alert: Double? = nil) -> Bool {
        if let alert = [alert, last?.alertAt].compactMap(\.self).max(), asOf <= alert { return false }
        guard var same = last else { return true }
        guard asOf >= same.asOf else { return false }
        let (written, wasBehind) = (same.asOf, same.isBehindAnAlert)
        (same.asOf, same.alertAt) = (asOf, alertAt)
        return same != self || (isLeaving ? asOf != written : wasBehind || asOf - written >= 60)
    }
}

/// Where the copy lies: the folder the app and its widget share.
public struct GlanceStore: Sendable {
    private let file: URL

    public init(folder: URL) { file = folder.appending(path: "glance.json") }

    /// nil in a build that wasn't given a shared folder.
    public static var shared: GlanceStore? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "SizeupAppGroup") as? String,
              let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return GlanceStore(folder: folder)
    }

    public func read() -> Glance? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Glance.self, from: $0) }
    }

    public func write(_ glance: Glance) {
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        // (the widget is drawn while the phone is locked too)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        guard let data = try? JSONEncoder().encode(glance), (try? data.write(to: file, options: options)) != nil else { return }
        // (it has no place in a backup)
        var url = file, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    public func clear() { try? FileManager.default.removeItem(at: file) }
}

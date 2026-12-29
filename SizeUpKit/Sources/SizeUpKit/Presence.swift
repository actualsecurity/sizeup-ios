import Foundation

/// What the phone's regions say, turned into what is sent of it: in the area or not, and at which firehouse or none
/// (sizeup's docs/mobile-api.md, 10.3 and 10.4). A position never leaves this. The hub does all the waiting.
///
/// Kept on the phone between wakes, the regions too: iOS may start the app with no network.
public struct Presence: Codable, Equatable, Sendable {
    /// A circle the hub asks the phone to watch.
    public struct Region: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable { case firehouse, area }

        public let id: String
        public let kind: Kind
        public let latitude, longitude, radius: Double

        public init(id: String, kind: Kind, latitude: Double, longitude: Double, radius: Double) {
            (self.id, self.kind, self.latitude, self.longitude, self.radius) = (id, kind, latitude, longitude, radius)
        }

        /// A firehouse and a circle of the area may share an id.
        public var key: String { "\(kind.rawValue):\(id)" }
    }

    /// One look at where the phone is. Never kept, never sent.
    public struct Fix: Hashable, Sendable {
        let latitude, longitude, accuracy: Double

        public init(latitude: Double, longitude: Double, accuracy: Double) {
            (self.latitude, self.longitude, self.accuracy) = (latitude, longitude, accuracy)
        }

        /// iOS may give only the neighbourhood: no use among firehouses.
        var isGood: Bool { accuracy >= 0 && accuracy <= 150 }

        /// In metres. Over a town the earth is flat enough.
        func distance(to region: Region) -> Double {
            let metres = 111_320.0
            let north = (region.latitude - latitude) * metres
            let east = (region.longitude - longitude) * metres * cos(latitude * .pi / 180)
            return (north * north + east * east).squareRoot()
        }
    }

    /// The body of `PUT /api/v1/me/area`, all but `seq`.
    public struct Report: Encodable, Equatable, Sendable {
        public let inside: Bool
        /// The firehouse; empty for none. Nil: the phone can't tell, and says nothing about firehouses.
        public let at: String?
        /// How long `at` has been so.
        public let forSeconds: Double?
        /// How long ago the phone found this.
        public let ageSeconds: Double

        enum CodingKeys: String, CodingKey { case inside, at, forSeconds = "for_s", ageSeconds = "age_s" }
    }

    private struct Stay: Codable, Equatable, Sendable {
        let firehouse: String
        let since: Tap
    }

    private struct Left: Codable, Equatable, Sendable {
        let stay: Stay
        let at: Tap
    }

    /// Back this soon, it is the same stay: a fix that wanders at the edge is not leaving and coming back.
    static let sameStay: TimeInterval = 10 * 60
    /// From then on the hub has counted a stay.
    static let counted: TimeInterval = 5 * 60
    /// The most the hub takes for `for_s`.
    static let longest: TimeInterval = 7 * 86400

    public private(set) var regions: [Region] = []
    /// The person's own company's firehouse, where their profile says one.
    public var home: String?
    /// By region key. Not there: not known.
    private var isInside: [String: Bool] = [:]
    private var stay: Stay?
    private var left: Left?
    /// Since when the phone has been at no firehouse.
    private var away: Tap?
    /// The last time any of this was found out.
    private var found: Tap?

    public init() {}

    /// The hub's list. A circle that moved is one the phone knows nothing about.
    public mutating func watch(_ list: [Region], at now: Tap = .now) {
        let kept = Set(list).intersection(regions).map(\.key)
        regions = list
        isInside = isInside.filter { kept.contains($0.key) }
        // (a firehouse taken off the list is one nobody is at)
        if let stay, !list.contains(where: { $0.kind == .firehouse && $0.id == stay.firehouse }) { leave(at: now) }
        if let left, !list.contains(where: { $0.kind == .firehouse && $0.id == left.stay.firehouse }) { self.left = nil }
    }

    /// iOS said of one region that the phone is in it or out of it; nil when it can't say.
    public mutating func heard(_ key: String, inside: Bool?, fix: Fix? = nil, at now: Tap = .now) {
        guard regions.contains(where: { $0.key == key }) else { return }
        isInside[key] = inside
        guard inside != nil else { return }
        found = now
        settle(fix: fix, at: now)
    }

    /// A look at where the phone is, while it runs anyway. It says only what it is sure of.
    public mutating func saw(_ fix: Fix, at now: Tap = .now) {
        guard fix.isGood else { return }
        var sure = false
        for region in regions {
            let distance = fix.distance(to: region)
            if distance + fix.accuracy <= region.radius { (isInside[region.key], sure) = (true, true) }
            else if distance - fix.accuracy > region.radius { (isInside[region.key], sure) = (false, true) }
        }
        guard sure else { return }
        // Only a look that settles the stay counted makes it newly found: else an old one would be sent as new.
        if let stay {
            guard let house = regions.first(where: { $0.kind == .firehouse && $0.id == stay.firehouse }) else { return }
            let distance = fix.distance(to: house)
            guard distance + fix.accuracy <= house.radius || distance - fix.accuracy > house.radius else { return }
        }
        found = now
        settle(fix: fix, at: now)
    }

    /// Whether two firehouses' circles both hold the phone, so that a look at where it is would help.
    public var isBetweenFirehouses: Bool { candidates.count > 1 }

    private var candidates: [Region] { regions.filter { $0.kind == .firehouse && isInside[$0.key] == true } }

    /// Where they were before is forgotten as soon as a return would be a new stay.
    public mutating func drop(at now: Tap = .now) {
        if let left, left.at.age(at: now) >= Self.sameStay { self.left = nil }
    }

    private mutating func settle(fix: Fix?, at now: Tap) {
        drop(at: now)
        let near = candidates
        if let here = choose(among: near, fix: fix, at: now) {
            arrive(here, at: now)
        } else if !near.isEmpty {
            // At one of several and no telling which: at none.
            leave(at: now)
        } else if let stay {
            // Only when iOS says so of that one: not knowing is not having left.
            if regions.contains(where: { $0.kind == .firehouse && $0.id == stay.firehouse && isInside[$0.key] == false }) { leave(at: now) }
        } else if away == nil, allOutOfFirehouses {
            away = now
        }
    }

    /// The one a fix clearly picks; else the stay already counted; else the only one; else, with the home
    /// firehouse among them, a counted one just left or that home.
    private func choose(among near: [Region], fix: Fix?, at now: Tap) -> String? {
        if near.count > 1, let fix, fix.isGood {
            let sorted = near.map { ($0.id, fix.distance(to: $0)) }.sorted { $0.1 < $1.1 }
            if sorted[1].1 - sorted[0].1 > fix.accuracy { return sorted[0].0 }
        }
        if let stay, stay.since.age(at: now) >= Self.counted, near.contains(where: { $0.id == stay.firehouse }) { return stay.firehouse }
        if near.count == 1 { return near[0].id }
        guard let homeHere = near.first(where: { $0.id == home })?.id else { return nil }
        // (a stay just left is still that one, not to be lost to the home firehouse)
        if stay == nil, let left, left.stay.since.age(at: left.at) >= Self.counted, near.contains(where: { $0.id == left.stay.firehouse }) { return left.stay.firehouse }
        return homeHere
    }

    private mutating func arrive(_ firehouse: String, at now: Tap) {
        if stay?.firehouse == firehouse { return }
        if let left, left.stay.firehouse == firehouse, left.at.age(at: now) < Self.sameStay {
            stay = left.stay
        } else {
            stay = Stay(firehouse: firehouse, since: now)
        }
        (left, away) = (nil, nil)
    }

    private mutating func leave(at now: Tap) {
        if let stay {
            left = Left(stay: stay, at: now)
            (self.stay, away) = (nil, now)
        } else if away == nil {
            away = now
        }
    }

    private var allOutOfFirehouses: Bool {
        let houses = regions.filter { $0.kind == .firehouse }
        return !houses.isEmpty && houses.allSatisfy { isInside[$0.key] == false }
    }

    /// In the area: in one of its circles or at a firehouse. Nil while that can't be told.
    private var inArea: Bool? {
        if regions.contains(where: { isInside[$0.key] == true }) { return true }
        return !regions.isEmpty && regions.allSatisfy { isInside[$0.key] == false } ? false : nil
    }

    /// What to tell the hub now; nil when the phone has nothing sure to say.
    public func report(at now: Tap = .now) -> Report? {
        guard let inside = inArea, let found else { return nil }
        var at: String?, since: Tap?
        if let stay { (at, since) = (stay.firehouse, stay.since) }
        else if let away { (at, since) = ("", away) }
        return Report(inside: inside, at: at, forSeconds: since.map { min($0.age(at: now), Self.longest) }, ageSeconds: found.age(at: now))
    }

    /// Turned off, paused or signed out: nothing of where the phone was stays on it.
    public mutating func forget() { self = Presence() }
}

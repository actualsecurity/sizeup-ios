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

    /// One look at where the phone is. Never written down, never sent.
    public struct Fix: Hashable, Sendable {
        let latitude, longitude, accuracy: Double
        /// In metres a second; nil when iOS doesn't say.
        let speed: Double?
        /// How old the fix was when it was taken.
        let age: TimeInterval
        /// iOS says with it that the phone isn't moving: the position holds now, however old.
        let isStationary: Bool

        public init(latitude: Double, longitude: Double, accuracy: Double, speed: Double? = 0, age: TimeInterval = 0, stationary: Bool = false) {
            (self.latitude, self.longitude, self.accuracy) = (latitude, longitude, accuracy)
            (self.speed, self.age, isStationary) = (speed, age, stationary)
        }

        /// Only a phone known to be about still is arriving somewhere: with no speed, nothing says it isn't driving past.
        var isStill: Bool { speed.map { $0 <= 2 } ?? false }

        /// iOS may give only the neighbourhood: no use among firehouses.
        var isGood: Bool { accuracy >= 0 && accuracy <= 150 }

        /// The same fix, this much later.
        func aged(by seconds: TimeInterval) -> Fix {
            Fix(latitude: latitude, longitude: longitude, accuracy: accuracy, speed: speed, age: age + seconds, stationary: isStationary)
        }

        /// In metres. Over a town the earth is flat enough.
        func distance(to region: Region) -> Double { distance(latitude: region.latitude, longitude: region.longitude) }

        func distance(latitude toLatitude: Double, longitude toLongitude: Double) -> Double {
            let metres = 111_320.0
            let north = (toLatitude - latitude) * metres
            let east = (toLongitude - longitude) * metres * cos(latitude * .pi / 180)
            return (north * north + east * east).squareRoot()
        }
    }

    /// A look with no speed, held in memory only while the next may show the phone stayed where it was.
    private struct Seen: Equatable, Sendable {
        let fix: Fix
        let at: Tap

        /// No further than their accuracy allows, and no faster than on foot.
        func isAboutWhere(_ other: Fix, after seconds: TimeInterval) -> Bool {
            let metres = other.distance(latitude: fix.latitude, longitude: fix.longitude)
            return metres <= min(fix.accuracy + other.accuracy, max(2 * seconds, other.accuracy))
        }
    }

    /// Looks closer together than this say nothing of standing still, and ones further apart than that may have
    /// been anywhere between.
    static let pair = 15.0...120.0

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
    static let counted: TimeInterval = 2 * 60
    /// The most the hub takes for `for_s`.
    static let longest: TimeInterval = 7 * 86400

    public private(set) var regions: [Region] = []
    /// The person's own company's firehouse, where their profile says one.
    public var home: String?
    /// By region key. Not there: not known.
    private(set) var isInside: [String: Bool] = [:]
    private var stay: Stay?
    private var left: Left?
    /// Since when the phone has been at no firehouse.
    private var away: Tap?
    /// The last time any of this was found out.
    private var found: Tap?
    private var seen: Seen?
    // (all optional: a file kept by an earlier version has none of them)
    /// By region key, the firehouses whose circle the last look was surely in, and when it was.
    private var lookedIn: [String: Tap]?
    /// The circles iOS itself last said the phone is in.
    private var saidInside: Set<String>?
    /// The circles iOS was told it is in (`assumed`).
    private var toldInside: Set<String>?
    /// The circles iOS is still to be told again that the phone is inside (`RegionWatch.watchOn`).
    private(set) var owedInside: Set<String>?
    /// Since when these circles have been watched.
    private var began: Tap?
    /// By region key, when the phone was last found in a circle, and when out of it: an older word of the other counts
    /// for nothing.
    private var lastIn: [String: Tap]?
    private var lastOut: [String: Tap]?
    /// What the hub last took from this phone.
    var told: Check.Found?

    /// (not `seen`: no position is kept)
    private enum CodingKeys: String, CodingKey { case regions, home, isInside, stay, left, away, found, lookedIn, saidInside, toldInside, owedInside, began, lastIn, lastOut, told }

    public init() {}

    /// The hub's list. A circle that moved is one the phone knows nothing about.
    public mutating func watch(_ list: [Region], at now: Tap = .now) {
        let kept = Set(list).intersection(regions).map(\.key)
        if regions.isEmpty { began = now }
        regions = list
        lookedIn = lookedIn?.filter { kept.contains($0.key) }
        lastIn = lastIn?.filter { kept.contains($0.key) }
        lastOut = lastOut?.filter { kept.contains($0.key) }
        saidInside = saidInside?.filter { kept.contains($0) }
        toldInside = toldInside?.filter { kept.contains($0) }
        owedInside = owedInside?.filter { kept.contains($0) }
        isInside = isInside.filter { kept.contains($0.key) }
        // (a firehouse taken off the list is one nobody is at)
        if let stay, !list.contains(where: { $0.kind == .firehouse && $0.id == stay.firehouse }) { leave(at: now) }
        if let left, !list.contains(where: { $0.kind == .firehouse && $0.id == left.stay.firehouse }) { self.left = nil }
    }

    /// iOS said of one region that the phone is in it or out of it; nil when it can't say.
    public mutating func heard(_ key: String, inside: Bool?, fix: Fix? = nil, at now: Tap = .now) {
        guard regions.contains(where: { $0.key == key }) else { return }
        // An "outside" from before the phone was found inside, or the other way round, is old news however late it comes.
        if let inside, isOld(key, inside: inside, at: now) { return }
        if let inside { note(key, inside: inside, at: now) }
        if inside == true { saidInside = (saidInside ?? []).union([key]) } else { saidInside?.remove(key) }
        if inside == false { toldInside?.remove(key) }
        // (heard anew: what was owed is settled by it)
        if inside != nil { owedInside?.remove(key) }
        isInside[key] = inside
        guard inside != nil else { return }
        found = now
        settle(fix: fix, at: now)
    }

    public mutating func owe(_ key: String, _ isOwed: Bool) {
        if isOwed { owedInside = (owedInside ?? []).union([key]) } else { owedInside?.remove(key) }
    }

    /// Whether an "outside" for this circle would say the phone left a firehouse: one more look is worth its seconds.
    /// Not for an "outside" older than the last the phone was found inside: that one is old news.
    public func isLeaving(_ key: String, saidAt said: Tap = .now) -> Bool {
        !isOld(key, inside: false, at: said) && regions.contains { $0.key == key && $0.kind == .firehouse && (isInside[$0.key] == true || stay?.firehouse == $0.id) }
    }

    /// Whether this fix settles that "outside": taken since iOS said it, surely inside its circle or surely outside; or
    /// from before, where iOS says the phone isn't moving and it is surely inside. Any other from before shows nothing of
    /// where the phone is now.
    public func settles(_ fix: Fix, _ key: String, saidAt said: Tap, at now: Tap = .now) -> Bool {
        guard fix.isGood, let house = regions.first(where: { $0.key == key }), said.boot == now.boot else { return false }
        let distance = fix.distance(to: house)
        let isInside = distance + fix.accuracy <= house.radius
        if now.clock - fix.age < said.clock { return fix.isStationary && isInside }
        return isInside || distance - fix.accuracy > house.radius
    }

    /// iOS says the phone left this firehouse, where a look taken since finds it surely inside: not said as left. It
    /// sometimes says so of a phone lying still in the building. False, and nothing changed: no such look, so it is to be
    /// heard as said (`heard`).
    public mutating func stayed(_ key: String, fix: Fix, saidAt said: Tap, at now: Tap = .now) -> Bool {
        guard isLeaving(key, saidAt: said), settles(fix, key, saidAt: said, at: now), let house = regions.first(where: { $0.key == key }),
              fix.distance(to: house) + fix.accuracy <= house.radius else { return false }
        // (a phone that isn't moving is there now, however old the position)
        saw(fix.isStationary ? fix.aged(by: -fix.age) : fix, by: .woken, at: now)
        return true
    }

    private func isOld(_ key: String, inside: Bool, at then: Tap) -> Bool {
        let other = inside ? [lastOut?[key]] : [lastIn?[key], lookedIn?[key]]
        return other.contains { $0.map { then.age(at: $0) > 0 } ?? false }
    }

    private mutating func note(_ key: String, inside: Bool, at then: Tap) {
        if inside { lastIn = (lastIn ?? [:]).merging([key: then]) { old, new in new.age(at: old) > 0 ? old : new } }
        else { lastOut = (lastOut ?? [:]).merging([key: then]) { old, new in new.age(at: old) > 0 ? old : new } }
    }

    /// What iOS has on record of a circle, taken for one the phone knows nothing about, or where iOS found otherwise
    /// after the last the phone found out (its event never came). True when it was taken.
    public mutating func recorded(_ key: String, inside: Bool, at then: Tap) -> Bool {
        // (what a file of an earlier version knows was found by then at the latest: said before any of it changes)
        if let found { for (key, inside) in isInside where lastIn?[key] == nil && lastOut?[key] == nil { note(key, inside: inside, at: found) } }
        guard isInside[key] != inside, regions.contains(where: { $0.key == key }), !isOld(key, inside: inside, at: then) else { return false }
        // Newer than what is known of this circle (a second's grace: the same moment, told twice, is not newer).
        if isInside[key] != nil {
            guard let known = inside ? lastOut?[key] : lastIn?[key], known.age(at: then) > 1 else { return false }
        }
        // (nor one from before these were watched: of a circle that couldn't be taken off at "off")
        if let began, then.age(at: began) > 0 { return false }
        let had = found
        heard(key, inside: inside, at: then)
        if let had, then.age(at: had) > 0 { found = had }
        return true
    }

    /// Why the phone looks: the person has the app open, iOS woke it because the phone moved a long way, or for
    /// something else.
    public enum Look: Sendable { case opened, woken, moved }

    /// A look at where the phone is, while it runs anyway. It says only what it is sure of.
    ///
    /// Arriving at a firehouse is told by iOS's circles, and by a look only with the app opened and the phone about
    /// still: by the speed iOS gives, or, where it gives none, by two looks some seconds apart at one spot in the
    /// circle, the stay counted from the first. A wake's look puts the phone in no circle it wasn't in: it says again
    /// what was said, or that it is over. One after a long move may also find it in the area, never at a firehouse.
    public mutating func saw(_ fix: Fix, by look: Look = .opened, at now: Tap = .now) {
        guard fix.isGood, !regions.isEmpty else { return }
        let then = Tap(boot: now.boot, clock: now.clock - fix.age, wall: now.wall.addingTimeInterval(-fix.age))
        let before = look == .opened ? stillSince(fix, at: then) : nil
        for region in regions where region.kind == .firehouse {
            let distance = fix.distance(to: region)
            if distance + fix.accuracy <= region.radius { lookedIn = (lookedIn ?? [:]).merging([region.key: then]) { $1 } }
            if distance - fix.accuracy > region.radius { lookedIn?[region.key] = nil }
        }
        for region in regions {
            let distance = fix.distance(to: region)
            if distance - fix.accuracy > region.radius { note(region.key, inside: false, at: then) }
            // (firehouses too: an arrival only a look saw can then be left by iOS's record)
            if distance + fix.accuracy <= region.radius { note(region.key, inside: true, at: then) }
        }
        var next = self, isSurelyIn = false, isSurelyOut = true, isArriving = false
        var unsettled: [String] = []
        for region in regions {
            let distance = fix.distance(to: region)
            if distance + fix.accuracy <= region.radius {
                isSurelyIn = true
                let heldBoth = before.map { $0.fix.distance(to: region) + $0.fix.accuracy <= region.radius } ?? false
                let arrives = look == .opened && (fix.isStill || heldBoth)
                if arrives && region.kind == .firehouse { isArriving = true }
                if arrives || isInside[region.key] == true || (look != .woken && region.kind == .area) { next.isInside[region.key] = true }
                else if region.kind == .firehouse { unsettled.append(region.key) }
            }
            if distance - fix.accuracy > region.radius { next.isInside[region.key] = false } else { isSurelyOut = false }
        }
        let mayArrive = look == .opened && (fix.isStill || isArriving)
        if mayArrive { isInside = next.isInside }
        // Only a look that settles the stay counted makes it newly found: else an old one would be sent as new.
        var isLeaving = false
        if let stay {
            guard let house = regions.first(where: { $0.kind == .firehouse && $0.id == stay.firehouse }) else { return }
            let distance = fix.distance(to: house)
            isLeaving = distance - fix.accuracy > house.radius
            guard isLeaving || distance + fix.accuracy <= house.radius else { return }
        }
        // In the area or not has to follow from this look alone, or what was known before would be sent as new. But
        // leaving a firehouse is said also where the look can't tell of the area.
        guard isSurelyIn || isSurelyOut || isLeaving else { return }
        if !mayArrive, !isLeaving, stay == nil {
            if isSurelyIn && next.inArea != true { return }
            // At a firehouse, and not known to have come to it: in the area, and nothing of firehouses, not "at none".
            if !unsettled.isEmpty {
                // (one known to be moving changes nothing that was said)
                guard look == .moved || look == .opened && (fix.speed == nil || away == nil) else { return }
                for key in unsettled { next.isInside[key] = nil }
                next.away = nil
            }
        }
        self = next
        if found.map({ $0.age(at: now) > fix.age }) ?? true { found = then }
        if mayArrive { return settle(fix: fix, at: now, since: fix.isStill ? now : before?.at ?? now) }
        drop(at: now)
        if isLeaving || (stay == nil && away == nil && unsettled.isEmpty && allOutOfFirehouses) { leave(at: now) }
    }

    /// A position too coarse or too old for `saw`, such as a significant change gives: it settles only the circles of
    /// the area it is surely in or out of, never a firehouse's. True when that says whether the phone is in the area.
    mutating func sawArea(_ fix: Fix, at now: Tap = .now) -> Bool {
        guard fix.accuracy >= 0 else { return false }
        // (it may have gone on since: at a road's speed, or faster where iOS says so)
        let unsure = fix.accuracy + max(fix.speed ?? 0, 30) * fix.age
        let then = Tap(boot: now.boot, clock: now.clock - fix.age, wall: now.wall.addingTimeInterval(-fix.age))
        var next = self, isSurelyIn = false, areAllOut = true
        for region in regions where region.kind == .area {
            let distance = fix.distance(to: region)
            let inside: Bool? = distance + unsure <= region.radius ? true : distance - unsure > region.radius ? false : nil
            if inside != false { areAllOut = false }
            guard let inside, !isOld(region.key, inside: inside, at: then) else { continue }
            next.note(region.key, inside: inside, at: then)
            next.isInside[region.key] = inside
            if inside { isSurelyIn = true }
        }
        // (no circle changes where the whole answer is "can't tell": one circle left may be another one entered)
        guard isSurelyIn || areAllOut && next.inArea == false else { return false }
        self = next
        if found.map({ $0.age(at: now) > fix.age }) ?? true { found = then }
        return true
    }

    /// The earlier look that, with this one, shows the phone about still; else this one is kept for the next.
    private mutating func stillSince(_ fix: Fix, at then: Tap) -> Seen? {
        // (with a speed, iOS has said it itself)
        guard fix.speed == nil else {
            seen = nil
            return nil
        }
        if let seen, seen.at.boot == then.boot {
            let seconds = then.clock - seen.at.clock
            // (the same fix told again keeps its place: nothing new is known by it)
            if seconds >= 0, seconds <= Self.pair.upperBound, seen.isAboutWhere(fix, after: seconds) {
                return seconds >= Self.pair.lowerBound ? seen : nil
            }
        }
        seen = Seen(fix: fix, at: then)
        return nil
    }

    /// Whether the last look that could tell was inside a firehouse's circle.
    public var isInFirehouseCircle: Bool { !(lookedIn ?? [:]).isEmpty }

    /// The circle of the firehouse the phone is taken to be at, when only a look says so: iOS never saw it come, so it
    /// would not tell of its leaving. It is to be told it is inside (`assumed`), which gives it something to change from.
    public var toBeAssumed: Region? {
        guard let stay, let house = regions.first(where: { $0.kind == .firehouse && $0.id == stay.firehouse }),
              saidInside?.contains(house.key) != true, toldInside?.contains(house.key) != true else { return nil }
        return house
    }

    /// iOS is being told: once, until it says the phone is outside.
    public mutating func assumed(_ key: String) { toldInside = (toldInside ?? []).union([key]) }

    /// Whether two firehouses' circles both hold the phone, so that a look at where it is would help.
    public var isBetweenFirehouses: Bool { candidates.count > 1 }

    private var candidates: [Region] { regions.filter { $0.kind == .firehouse && isInside[$0.key] == true } }

    /// Where they were before is forgotten as soon as a return would be a new stay.
    public mutating func drop(at now: Tap = .now) {
        if let left, left.at.age(at: now) >= Self.sameStay { self.left = nil }
    }

    private mutating func settle(fix: Fix?, at now: Tap, since: Tap? = nil) {
        drop(at: now)
        let near = candidates
        if let here = choose(among: near, fix: fix, at: now) {
            arrive(here, at: since ?? now)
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

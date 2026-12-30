import CoreLocation
import Foundation

/// The CoreLocation side of `Presence`: asks iOS to watch the hub's circles, asks it what it knows of them, looks for
/// the phone while there is nothing to say, and says when there is something to send. What is sure is `Presence`'s.
///
/// Call `start` or `resume` as soon as the app launches, also when iOS launched it for a region: the events wait for a
/// monitor of the same name. It needs "Always" and precise location, and both usage strings in Info.plist.
@MainActor
public final class RegionWatch: RegionWatching {
    private let file: KeptFile<Presence>
    private var isLoaded = false
    /// There is something new to say (`report`). It has seconds: iOS gives about ten when it wakes the app.
    public var news: @MainActor () async -> Void = {}
    private var presence: Presence
    /// What keeps iOS asked for "Always".
    private var session: AnyObject?
    /// One reader of iOS's events for as long as the app runs, also through off and on: `CLMonitor`'s events end for
    /// good once a reader of them is cancelled, and no later one hears anything.
    private var events: Task<Void, Never>?
    /// The reader ended, which `CLMonitor`'s does not by itself: nothing more is heard from that monitor.
    private var isDeaf = false
    /// A file that says circles are still to be taken off, also after a restart.
    private let owed: URL
    private let circles: BoundedCircles
    /// The longest anything waits for one call into iOS.
    private let limit: Duration
    private let fixes: () -> AsyncStream<Presence.Fix>
    private let hold: () -> AnyObject?
    private let sleep: (Duration) async -> Void
    /// How long a search goes on, and how often iOS is asked meanwhile.
    static let searchSeconds = 60
    private static let askEvery = 5
    private static let renewEvery = 10
    /// By circle, when iOS was last told again that the phone is inside (`watchOn`).
    private var toldAgain: [String: Tap] = [:]
    private static let tellAgain: TimeInterval = 120

    init(file: URL, open: @escaping () async -> any Circles, fixes: @escaping () -> AsyncStream<Presence.Fix>,
         hold: @escaping () -> AnyObject? = { nil },
         sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) }, limit: Duration = .seconds(5)) {
        self.file = KeptFile(file)
        owed = file.appendingPathExtension("off")
        (self.fixes, self.hold, self.sleep, self.limit) = (fixes, hold, sleep, limit)
        circles = BoundedCircles(limit: limit, open: open)
        presence = Presence()
        load()
        // (a circle taken off or added long after it was asked for is put right: nothing stays watched after "off")
        circles.late = { [weak self] in Task { await self?.matchCircles() } }
    }

    /// False before the first unlock: nothing is saved over what can't be read.
    @discardableResult private func load() -> Bool {
        if !isLoaded {
            do {
                presence = try file.read() ?? Presence()
                isLoaded = true
                presence.drop()
            } catch {}
        }
        return isLoaded
    }

    /// The person said yes and the hub listed these.
    public func start(_ regions: [Presence.Region], home: String?) async {
        guard load() else { return }
        presence.watch(regions)
        presence.home = home
        save()
        await resume()
    }

    /// iOS's questions, asked by the app: the session below has been seen to ask nothing by itself.
    public var ask: @MainActor () async -> Void = {}

    public func answered() async {
        guard session != nil else { return }
        await ask()
    }

    /// Watches what was kept, and asks iOS what it already knows of it. Does nothing when the person never said yes.
    public func resume() async {
        guard load() else { return }
        guard !presence.regions.isEmpty else { return await takeOff() }
        if session == nil { session = hold() }
        if isDeaf {
            isDeaf = false
            await within(limit * 2) { await self.keeper.reopen { self.circles.close() } }
        }
        await matchCircles()
        // (turned off meanwhile: nothing is listened for)
        if events == nil, !presence.regions.isEmpty {
            events = Task { [weak self, circles] in
                for await word in await circles.words() { await self?.heard(word) }
                self?.events = nil
                self?.isDeaf = true
            }
        }
        await askCircles()
    }

    /// With nothing to watch: takes off what an "off" couldn't.
    public func tidy() async {
        if load(), presence.regions.isEmpty { await takeOff() }
    }

    private func takeOff() async {
        guard FileManager.default.fileExists(atPath: owed.path) else { return }
        keeper.clear()
        await matchCircles()
        if !keeper.isOwed { try? FileManager.default.removeItem(at: owed) }
    }

    /// iOS is told of an arrival that only a look saw, so that it tells of the leaving.
    private func assume() async {
        guard let region = presence.toBeAssumed else { return }
        presence.assumed(region.key)
        save()
        await within(limit * 2) { await self.keeper.assume(region) }
    }

    /// iOS has the phone outside a circle it is in: told it is inside again, so that it tells of the next leaving. Not
    /// again at once: where it goes on saying "outside", that would go round and round.
    private func watchOn(_ key: String) async {
        let now = Tap.now
        if let last = toldAgain[key], last.age(at: now) < Self.tellAgain { return }
        guard let region = presence.regions.first(where: { $0.key == key }) else { return }
        toldAgain[key] = now
        await within(limit * 2) { await self.keeper.assume(region) }
    }

    public var isByFirehouse: Bool { presence.isInFirehouseCircle }

    /// The pass goes on by itself where iOS is slow: who asked for it doesn't wait for ever.
    private func matchCircles() async {
        await within(limit * 2) { await self.keeper.match() }
    }

    /// What iOS has on record of the circles the phone knows nothing about. Its word on one may never come as an event:
    /// it came before anyone listened, or the circle was taken off and added again.
    private func askCircles() async {
        await within(limit * 2) {
            var taken: CircleWord?
            for region in self.presence.regions {
                guard let word = await self.circles.said(region.key), let inside = word.inside else { continue }
                // (saved one by one: nothing is saved of a watch stopped meanwhile)
                if self.presence.recorded(region.key, inside: inside, at: Self.tap(of: word.date)) {
                    taken = word
                    self.save()
                }
            }
            // Two firehouses' circles at once: a look tells them apart, as when iOS says it as it happens.
            if let taken, self.presence.isBetweenFirehouses, let fix = await self.fix() {
                self.presence.heard(taken.key, inside: taken.inside, fix: fix, at: Self.tap(of: taken.date))
                self.save()
            }
        }
    }

    /// A look while the app runs anyway, so that what was said doesn't run out.
    public func check() async {
        // (reached from a launch in the background too: only an app on screen was opened)
        await look(isOnScreen() ? .opened : .woken)
    }

    /// Whether the app is on screen: set by the app, and taken for not until it is.
    public var isOnScreen: @MainActor () -> Bool = { false }

    public func recheck() async { await look(.woken) }

    private func look(_ kind: Presence.Look) async {
        guard load(), !presence.regions.isEmpty, let fix = await fix() else { return }
        presence.saw(fix, by: kind)
        // (the one who asked for the look sends it)
        save()
        await assume()
    }

    /// Looks and asks iOS for up to a minute, with the app on screen, until a firehouse can be told of. `found` is called
    /// each time there is something more to say. Here a poorer fix is taken too: `Presence` says only what it is sure
    /// of by it. True when the whole minute went by.
    public func seek(found: @MainActor () async -> Void) async -> Bool {
        guard load(), !presence.regions.isEmpty, isOnScreen() else { return false }
        var reading = read()
        defer { reading.cancel() }
        var told: Presence.Report?
        for second in 0...Self.searchSeconds {
            if second % Self.askEvery == 0 { await askCircles() }
            // (a phone that stays put may be given one fix and no more: asked anew, it says again where it is)
            if second > 0, second % Self.renewEvery == 0 {
                reading.cancel()
                reading = read()
            }
            // (what was just started gets to run first: a fix may be there already)
            await Task.yield()
            guard !Task.isCancelled, isOnScreen(), !presence.regions.isEmpty else { return false }
            if let report = report(), told == nil || told?.inside != report.inside || told?.at != report.at {
                told = report
                await found()
            }
            // ("at none" may be iOS's older word, or one circle of two: not while a look says inside one)
            if let at = told?.at, !at.isEmpty || !presence.isInFirehouseCircle { return false }
            if second < Self.searchSeconds { await sleep(.seconds(1)) }
        }
        return !Task.isCancelled
    }

    /// Every fix of a new stream, shown to `Presence`, until cancelled.
    private func read() -> Task<Void, Never> {
        let stream = fixes()
        return Task { [weak self] in
            for await fix in stream {
                guard !Task.isCancelled, let self, self.isOnScreen(), !self.presence.regions.isEmpty else { return }
                self.presence.saw(fix)
                self.save()
                await self.assume()
            }
        }
    }

    /// Turned off, paused or signed out.
    public func stop() async {
        session = nil
        let mayBeWatched = !presence.regions.isEmpty || circles.isOpened
        // (forgotten before anything is waited for: what runs meanwhile finds nothing wanted)
        presence.forget()
        file.remove()
        guard mayBeWatched || FileManager.default.fileExists(atPath: owed.path) else { return }
        // (written first: also a restart in the middle finds it)
        try? Data().write(to: owed)
        await takeOff()
    }

    private lazy var keeper = CircleKeeper(open: { [unowned self] in circles },
                                           wanted: { [unowned self] in presence.regions })

    /// When it happened, which can be before iOS got to wake the app.
    private static func tap(of date: Date) -> Tap {
        let now = Tap.now, ago = max(0, -date.timeIntervalSinceNow)
        return Tap(boot: now.boot, clock: now.clock - ago, wall: now.wall.addingTimeInterval(-ago))
    }

    private func heard(_ word: CircleWord) async {
        // (a word that comes after "off" is nothing to keep or say)
        guard load(), !presence.regions.isEmpty else { return }
        let then = Self.tap(of: word.date)
        if await isStillThere(word, then) { return await tell() }
        presence.heard(word.key, inside: word.inside, at: then)
        // Two firehouses' circles at once: a look tells them apart, where iOS can give one.
        if presence.isBetweenFirehouses, let fix = await fix() { presence.heard(word.key, inside: word.inside, fix: fix, at: then) }
        await tell()
    }

    /// "Outside" a firehouse: the hub ends the duty 2 minutes later, so a look first, while the wake lasts. True when
    /// it finds the phone surely inside still: then it is not said as left, and iOS goes on watching.
    private func isStillThere(_ word: CircleWord, _ then: Tap) async -> Bool {
        guard word.inside == false, presence.isLeaving(word.key),
              let fix = await fix(where: { self.presence.settles($0, word.key, saidAt: then) }), !presence.regions.isEmpty,
              presence.stayed(word.key, fix: fix, saidAt: then) else { return false }
        save()
        await watchOn(word.key)
        return true
    }

    private func tell() async {
        save()
        await news()
    }

    public func report() -> Presence.Report? { presence.report() }

    private func save() {
        guard isLoaded else { return }
        presence.drop()
        try? file.write(presence)
    }

    /// One fix good enough to tell firehouses apart (or the one asked for), or none within a few seconds.
    private func fix(where isWanted: @escaping @MainActor (Presence.Fix) -> Bool = { $0.accuracy <= 50 }) async -> Presence.Fix? {
        let stream = fixes()
        let reading = Task { () -> Presence.Fix? in
            for await fix in stream where isWanted(fix) { return fix }
            return nil
        }
        let limit = Task {
            try? await Task.sleep(for: .seconds(5))
            reading.cancel()
        }
        defer { limit.cancel() }
        return await reading.value
    }
}

#if os(iOS)
extension RegionWatch {
    public convenience init(file: URL) {
        self.init(file: file, open: { Monitored(monitor: await CLMonitor("SizeupRegions")) }, fixes: Self.updates,
                  hold: { Self.askAlways() })
    }

    /// Holding it asks iOS for "Always" (first "While Using", where it hasn't asked), while the app is in front and iOS
    /// still may.
    public static func askAlways() -> CLServiceSession { CLServiceSession(authorization: .always) }

    /// The phone's fixes of the last minute that are any use (`Presence.Fix.isGood`), until no one reads.
    private static func updates() -> AsyncStream<Presence.Fix> {
        AsyncStream { out in
            let reading = Task {
                do {
                    for try await update in CLLocationUpdate.liveUpdates() {
                        if Task.isCancelled || update.authorizationDenied || update.authorizationDeniedGlobally { break }
                        if let place = update.location, place.horizontalAccuracy >= 0, place.horizontalAccuracy <= 150, place.timestamp.timeIntervalSinceNow > -60 {
                            out.yield(Presence.Fix(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude, accuracy: place.horizontalAccuracy,
                                                   speed: place.speed >= 0 ? place.speed : nil, age: max(0, -place.timestamp.timeIntervalSinceNow)))
                        }
                    }
                } catch {}
                out.finish()
            }
            out.onTermination = { _ in reading.cancel() }
        }
    }
}

private struct Monitored: Circles {
    let monitor: CLMonitor

    func keys() async -> [String]? { await monitor.identifiers }

    func holds(_ region: Presence.Region) async -> Bool {
        guard let circle = await monitor.record(for: region.key)?.condition as? CLMonitor.CircularGeographicCondition else { return false }
        return circle.center.latitude == region.latitude && circle.center.longitude == region.longitude && circle.radius == region.radius
    }

    func add(_ region: Presence.Region, inside: Bool) async {
        let circle = CLMonitor.CircularGeographicCondition(center: CLLocationCoordinate2D(latitude: region.latitude, longitude: region.longitude), radius: region.radius)
        await monitor.add(circle, identifier: region.key, assuming: inside ? .satisfied : .unknown)
    }

    func remove(_ key: String) async { await monitor.remove(key) }

    func said(_ key: String) async -> CircleWord? {
        await monitor.record(for: key).map { Self.word($0.lastEvent) }
    }

    func words() async -> AsyncStream<CircleWord> {
        let events = await monitor.events
        return AsyncStream { out in
            let reading = Task {
                do {
                    for try await event in events { out.yield(Self.word(event)) }
                } catch {}
                out.finish()
            }
            out.onTermination = { _ in reading.cancel() }
        }
    }

    private static func word(_ event: CLMonitor.Event) -> CircleWord {
        let inside: Bool? = switch event.state {
        case .satisfied: true
        case .unsatisfied: false
        default: nil
        }
        return CircleWord(key: event.identifier, inside: inside, date: event.date)
    }
}
#endif

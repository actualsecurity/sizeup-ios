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
    /// Where each wake and what it found is noted.
    public var checks: CheckLog? {
        didSet { checks?.taken = { [weak self] in self?.hubTook($0) } }
    }
    /// Asks iOS not to stop the app while a wake is dealt with.
    public var awake: @MainActor (@MainActor () async -> Void) async -> Void = { await $0() }
    /// The second wake: the phone moved a long way (`Moves`).
    private let moves: (any Moves)?
    private var isMoving = false
    /// What was last handed to `news`, and the circles' records taken, so that their events aren't said a second time.
    private var passed: Check.Found?
    private var taken: [String: CircleWord] = [:]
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
    var tellAgain: TimeInterval = 120
    /// The wake's one look: the one under way, and what the last came to, for whoever asks within iOS's few seconds.
    private var reading: Task<(fix: Presence.Fix, got: Tap)?, Never>?
    private var lastLook: (fix: Presence.Fix?, at: Tap)?
    private static let lookLasts: TimeInterval = 10
    /// By circle, the "outside" a look found the phone inside after: that crossing is dealt with.
    private var stayedAfter: [String: Date] = [:]

    init(file: URL, open: @escaping () async -> any Circles, fixes: @escaping () -> AsyncStream<Presence.Fix>,
         hold: @escaping () -> AnyObject? = { nil },
         sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) }, limit: Duration = .seconds(5),
         moves: (any Moves)? = nil) {
        self.moves = moves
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
        // ("Always" may have been given just now)
        follow()
    }

    private func follow() {
        guard !presence.regions.isEmpty else { return }
        moves?.start { [weak self] fix in Task { await self?.moved(fix) } }
    }

    /// iOS woke the app, or has it running, because the phone moved a long way: one more chance to hear of the circles,
    /// for when their own events don't come.
    func moved(_ delivered: Presence.Fix?) async {
        guard load(), !presence.regions.isEmpty, !isMoving else { return }
        isMoving = true
        defer { isMoving = false }
        // (one row and one send for this wake: what the records say first, then the look)
        await awake {
            // (a usable position that came with the wake is its look)
            if let delivered, delivered.isGood, delivered.age < 60 { self.lastLook = (delivered, .now) }
            await self.resume()
            guard !self.presence.regions.isEmpty else { return }
            let good = delivered.flatMap { $0.isGood && $0.age < 60 ? $0 : nil }
            var isSettled = false
            if good == nil, let delivered {
                isSettled = self.presence.sawArea(delivered)
                self.save()
            }
            var fix = good
            if fix == nil { fix = await self.fix() }
            guard !self.presence.regions.isEmpty else { return }
            if let fix {
                self.presence.saw(fix, by: .moved)
                self.save()
                await self.assume()
            }
            await self.askCircles()
            guard !self.presence.regions.isEmpty else { return }
            let finding = self.finding, isNews = finding != nil && finding != self.presence.told
            self.checks?.add(.moved, found: isNews || fix != nil || isSettled ? finding : nil)
            if isNews { await self.pass() }
        }
    }

    private func pass() async {
        save()
        passed = finding
        await news()
    }

    /// The hub has this: until then what was found is still to be said, also after the app was ended.
    private func hubTook(_ report: Presence.Report) {
        guard load(), !presence.regions.isEmpty else { return }
        presence.told = Check.Found(report)
        save()
    }

    private var finding: Check.Found? { presence.report().map(Check.Found.init) }

    /// Watches what was kept, and asks iOS what it already knows of it. Does nothing when the person never said yes.
    public func resume() async {
        guard load() else { return }
        guard !presence.regions.isEmpty else { return await takeOff() }
        if session == nil { session = hold() }
        follow()
        if isDeaf {
            isDeaf = false
            await within(limit * 2) { await self.keeper.reopen { self.circles.close() } }
        }
        // (listened to before the pass: iOS stops watching a circle whose event finds no one to take it)
        // (turned off meanwhile: nothing is listened for)
        if events == nil, !presence.regions.isEmpty {
            events = Task { [weak self, circles] in
                for await word in await circles.words() { await self?.heard(word) }
                self?.events = nil
                self?.isDeaf = true
            }
        }
        await matchCircles()
        let isTaken = await askCircles()
        await tellOwed()
        // What the hub doesn't have yet, from the records or from before the app was ended. A move says its own.
        guard !isMoving, let finding, finding != presence.told else { return }
        if isTaken { checks?.add(.record, found: finding) }
        await pass()
    }

    /// With nothing to watch: takes off what an "off" couldn't.
    public func tidy() async {
        if load(), presence.regions.isEmpty {
            moves?.stop()
            await takeOff()
        }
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
    /// again at once: where it goes on saying "outside", that would go round and round. It is owed until then, and done
    /// at the first wake after, or by itself where the app still runs.
    private func watchOn(_ key: String) async {
        let now = Tap.now
        guard let region = presence.regions.first(where: { $0.key == key }) else { return }
        if let last = toldAgain[key], last.age(at: now) < tellAgain {
            presence.owe(key, true)
            save()
            let wait = tellAgain - last.age(at: now)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                await self?.tellOwed()
            }
            return
        }
        toldAgain[key] = now
        presence.owe(key, false)
        save()
        await within(limit * 2) { await self.keeper.assume(region) }
    }

    private func tellOwed() async {
        for key in presence.owedInside ?? [] where presence.isInside[key] == true { await watchOn(key) }
    }

    public var isByFirehouse: Bool { presence.isInFirehouseCircle }

    /// The pass goes on by itself where iOS is slow: who asked for it doesn't wait for ever.
    private func matchCircles() async {
        await within(limit * 2) { await self.keeper.match() }
    }

    /// What iOS has on record of the circles the phone knows nothing about. Its word on one may never come as an event:
    /// it came before anyone listened, or the circle was taken off and added again.
    @discardableResult private func askCircles() async -> Bool {
        await within(limit * 2) {
            var last: CircleWord?
            for region in self.presence.regions {
                guard let word = await self.circles.said(region.key), let inside = word.inside else { continue }
                // "Outside" a firehouse that would be said as left: a look first, as for its event.
                var next = self.presence
                if !inside, next.recorded(region.key, inside: false, at: Self.tap(of: word.date)), await self.isStillThere(word) {
                    self.checks?.add(.record, found: self.finding)
                    continue
                }
                // (saved one by one: nothing is saved of a watch stopped meanwhile)
                if self.presence.recorded(region.key, inside: inside, at: Self.tap(of: word.date)) {
                    last = word
                    self.taken[word.key] = word
                    self.save()
                }
            }
            // Two firehouses' circles at once: a look tells them apart, as when iOS says it as it happens.
            if let last, self.presence.isBetweenFirehouses, let fix = await self.fix() {
                self.presence.heard(last.key, inside: last.inside, fix: fix, at: Self.tap(of: last.date))
                self.save()
            }
            return last != nil
        } ?? false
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
        await tellOwed()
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
                // (an old position of a phone that isn't moving answers only an "outside")
                if fix.isStationary, fix.age >= 60 { continue }
                self.presence.saw(fix)
                self.save()
                await self.assume()
            }
        }
    }

    /// Turned off, paused or signed out.
    public func stop() async {
        session = nil
        moves?.stop()
        (passed, taken) = (nil, [:])
        (lastLook, stayedAfter) = (nil, [:])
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
        // The event of a crossing its record already told of: a circle's after all, and not said again.
        if let record = taken.removeValue(forKey: word.key), record.inside == word.inside, abs(record.date.timeIntervalSince(word.date)) < 1,
           finding == presence.told || finding == passed {
            checks?.wasEvent()
            return
        }
        // The event of a crossing a look has already dealt with: its row is there, and nothing is to be said.
        if word.inside == false, let after = stayedAfter[word.key], abs(after.timeIntervalSince(word.date)) < 1 {
            checks?.wasEvent()
            return
        }
        // (what an earlier look found is no answer to what is heard now)
        lastLook = nil
        // (the look and the send in one piece of background time)
        await awake { await self.take(word) }
    }

    private func take(_ word: CircleWord) async {
        let then = Self.tap(of: word.date)
        if await isStillThere(word) {
            save()
            checks?.add(.circle, found: finding)
            // (sent only where the hub hasn't had just this)
            if finding != presence.told, finding != passed { await pass() }
            return
        }
        presence.heard(word.key, inside: word.inside, at: then)
        // Two firehouses' circles at once: a look tells them apart, where iOS can give one.
        if presence.isBetweenFirehouses, let fix = await fix() { presence.heard(word.key, inside: word.inside, fix: fix, at: then) }
        await tell()
    }

    /// "Outside" a firehouse: the hub ends the duty 2 minutes later, so a look first, while the wake lasts. True when
    /// it finds the phone surely inside still: then it is not said as left, iOS goes on watching, and the record of that
    /// "outside" is older than what is now known.
    private func isStillThere(_ word: CircleWord) async -> Bool {
        let then = Self.tap(of: word.date)
        guard word.inside == false, presence.isLeaving(word.key, saidAt: then) else { return false }
        let fix = await fix(since: then, where: { self.presence.settles($0, word.key, saidAt: then) })
        // (its event and its record asked at once: the other has had the answer)
        if let after = stayedAfter[word.key], abs(after.timeIntervalSince(word.date)) < 1 { return true }
        guard let fix, !presence.regions.isEmpty, presence.stayed(word.key, fix: fix, saidAt: then) else { return false }
        stayedAfter[word.key] = word.date
        save()
        await watchOn(word.key)
        return true
    }

    private func tell() async {
        save()
        checks?.add(.circle, found: finding)
        await pass()
    }

    public func report() -> Presence.Report? { presence.report() }

    private func save() {
        guard isLoaded else { return }
        presence.drop()
        try? file.write(presence)
    }

    /// The wake's look, when it is one asked for: one fix good enough to tell firehouses apart (or as asked), or none.
    /// `since`: one from before then is no answer, and is looked for again.
    private func fix(since then: Tap? = nil,
                     where isWanted: @MainActor (Presence.Fix) -> Bool = { $0.accuracy <= 50 && (!$0.isStationary || $0.age < 60) }) async -> Presence.Fix? {
        await oneLook(since: then).flatMap { isWanted($0) ? $0 : nil }
    }

    /// Whether this fix says something of where the phone was since then: taken since, or the phone hasn't moved.
    private static func answers(_ fix: Presence.Fix, since then: Tap?) -> Bool {
        then.map { fix.isStationary || $0.age(at: .now) >= fix.age } ?? (!fix.isStationary || fix.age < 60)
    }

    /// One look for all who ask in a wake, within iOS's few seconds: the first fix within 50 m, else after 5 s the best
    /// of those that are any use. `again`: a look already under way may end with one from before `then`; then one more.
    private func oneLook(since then: Tap?, again: Bool = true) async -> Presence.Fix? {
        if let under = reading {
            let found = await under.value
            let fix = found.map { $0.fix.aged(by: $0.got.age(at: .now)) }
            guard again, let fix, !Self.answers(fix, since: then) else { return fix }
            if reading == under { (reading, lastLook) = (nil, nil) }
            return await oneLook(since: then, again: false)
        }
        if let last = lastLook {
            let past = last.at.age(at: .now), fix = last.fix?.aged(by: past)
            if past < Self.lookLasts, fix.map({ Self.answers($0, since: then) }) ?? (then.map { $0.age(at: .now) >= past } ?? true) {
                return fix
            }
        }
        let stream = fixes()
        let task = Task { () -> (fix: Presence.Fix, got: Tap)? in
            var best: (fix: Presence.Fix, got: Tap, rank: (Int, Double))?
            for await fix in stream where fix.isGood {
                // (iOS may give what it had before first)
                let isSince = Self.answers(fix, since: then)
                // (an old position ends nothing at once: a new one may follow)
                if isSince, fix.accuracy <= 50, then.map({ $0.age(at: .now) >= fix.age }) ?? true { return (fix, .now) }
                let rank = (isSince ? 0 : 1, fix.accuracy)
                if best.map({ rank < $0.rank }) ?? true { best = (fix, .now, rank) }
            }
            return best.map { ($0.fix, $0.got) }
        }
        reading = task
        let limit = Task {
            try? await Task.sleep(for: .seconds(5))
            task.cancel()
        }
        defer { limit.cancel() }
        // (the time it waited for a better one is part of its age)
        let fix = await task.value.map { $0.fix.aged(by: $0.got.age(at: .now)) }
        // (not over a later look's)
        if reading == task { (reading, lastLook) = (nil, (fix, .now)) }
        return fix
    }
}

#if os(iOS)
extension RegionWatch {
    public convenience init(file: URL) {
        self.init(file: file, open: { Monitored(monitor: await CLMonitor("SizeupRegions")) }, fixes: Self.updates,
                  hold: { Self.askAlways() }, moves: SignificantMoves())
    }

    /// Holding it asks iOS for "Always" (first "While Using", where it hasn't asked), while the app is in front and iOS
    /// still may.
    public static func askAlways() -> CLServiceSession { CLServiceSession(authorization: .always) }

    /// The phone's fixes that are any use (`Presence.Fix.isGood`), until no one reads: of the last minute, and older ones
    /// where iOS says the phone isn't moving.
    private static func updates() -> AsyncStream<Presence.Fix> {
        AsyncStream { out in
            let reading = Task {
                do {
                    for try await update in CLLocationUpdate.liveUpdates() {
                        if Task.isCancelled || update.authorizationDenied || update.authorizationDeniedGlobally { break }
                        if let place = update.location, place.horizontalAccuracy >= 0, place.horizontalAccuracy <= 150, update.stationary || place.timestamp.timeIntervalSinceNow > -60 {
                            out.yield(Presence.Fix(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude, accuracy: place.horizontalAccuracy,
                                                   speed: place.speed >= 0 ? place.speed : nil, age: max(0, -place.timestamp.timeIntervalSinceNow),
                                                   stationary: update.stationary))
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
        // (one iOS says it no longer watches is added again)
        guard let record = await monitor.record(for: region.key), record.lastEvent.state != .unmonitored,
              let circle = record.condition as? CLMonitor.CircularGeographicCondition else { return false }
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

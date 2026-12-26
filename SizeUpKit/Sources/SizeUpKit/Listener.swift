import Foundation
import Observation

/// A channel a person can listen to.
public struct LiveChannel: Identifiable, Equatable, Sendable {
    /// The channel's key, as the hub names it.
    public let id: String
    public let name, group: String
    /// Our own.
    public let isOurs: Bool
    /// Our own fire or EMS: heard first when two talk.
    public let isFirst: Bool

    public init(id: String, name: String, group: String, isOurs: Bool, isFirst: Bool) {
        (self.id, self.name, self.group, self.isOurs, self.isFirst) = (id, name, group, isOurs, isFirst)
    }
}

/// The line to the radio.
public protocol LiveRadio: Sendable {
    func listeningServed() async throws(HubFailure) -> Bool
    func liveChannels() async throws(HubFailure) -> [LiveChannel]
    /// Lasts as long as the listen does. `have`: what of a transmission is already heard, after a lost connection.
    func listen(to channels: [String], first: [String], have: [String]) -> AsyncThrowingStream<ListenLine, any Error>
    /// False: this listen is over.
    func keep(_ listen: String) async throws(HubFailure) -> Bool
    func end(_ listen: String) async
}

/// What plays the live radio. The app's plays through the phone; the tests' only remembers.
@MainActor
public protocol LiveSpeaker: AnyObject {
    /// The phone needs the sound for something else (a call, Siri), and has it back.
    var onInterrupted: (@MainActor () -> Void)? { get set }
    var onResumable: (@MainActor () -> Void)? { get set }
    /// Headphones or the car gone: nothing may start up out loud.
    var onOutputLost: (@MainActor () -> Void)? { get set }
    /// Stopped from the lock screen or a headset.
    var onStopAsked: (@MainActor () -> Void)? { get set }
    /// Takes the phone's sound and keeps it, silent while nothing is said: that is what keeps the app running locked.
    func begin() throws
    func end()
    /// After whatever is still to be played.
    func play(_ sound: ListenLine.Sound)
    /// Drops what is still to be played.
    func hush()
    /// Turned down, for an alert.
    func setLow(_ isLow: Bool)
    /// Two short tones: the radio is not being heard.
    func warn()
    /// For the lock screen.
    func show(_ title: String, _ detail: String)
}

/// Live radio, while the person has Listen on.
///
/// Nothing is kept: a transmission is only ever in memory, and only until it has been played.
@Observable @MainActor
public final class Listener {
    public enum State: Equatable, Sendable {
        case off
        case connecting
        case on
        /// The connection is gone and being tried again. What is said meanwhile is not heard.
        case lost
        /// The hub has too many listeners.
        case full
        /// The phone needs the sound for something else.
        case interrupted
    }

    /// Why it stopped when nobody stopped it.
    public enum Stopped: Equatable, Sendable { case outputLost, tooLong, notOffered, elsewhere, noSound }

    public struct Heard: Equatable, Sendable {
        public let channel, name: String
        public let isEmergency: Bool
    }

    public private(set) var state: State = .off
    public private(set) var stopped: Stopped?
    /// The hub offers live listening. Until it says so, there is no button.
    public private(set) var isOffered = false
    public private(set) var channels: [LiveChannel] = []
    /// What is listened to, or will be.
    public private(set) var picked: Set<String>
    /// Picked, and not streaming now: dispatch needs the capacity.
    public private(set) var waiting: Set<String> = []
    /// False: nothing can be live just now (the station is away).
    public private(set) var isLive = true
    /// The one being heard.
    public private(set) var speaking: Heard?
    /// Silent for a recording the person asked for.
    public private(set) var isHeld = false

    /// An emergency transmission is about to play: whatever else sounds must stop.
    @ObservationIgnored public var onEmergency: @MainActor () -> Void = {}

    private struct Line {
        let transmission: ListenLine.Transmission
        var next = 0
        /// Not yet given to the speaker.
        var sound: [ListenLine.Sound] = []
        var isOver = false
        var lastHeard = ContinuousClock.now
    }

    @ObservationIgnored private var lines: [String: Line] = [:]
    @ObservationIgnored private var current: String?
    @ObservationIgnored private var listenID: String?
    @ObservationIgnored private var keepEvery: TimeInterval = 4
    @ObservationIgnored private var connection: Task<Void, Never>?
    @ObservationIgnored private var keeping: Task<Void, Never>?
    @ObservationIgnored private var lowering: Task<Void, Never>?
    @ObservationIgnored private var warning: Task<Void, Never>?
    private let radio: any LiveRadio
    private let speaker: any LiveSpeaker
    private let clock: any Clock<Duration>
    private let random: @Sendable () -> Double
    private let store: UserDefaults
    /// A transmission nothing more comes of is given up after this, when another waits.
    private let stall: Duration
    private static let key = "listen.channels"

    public init(radio: any LiveRadio, speaker: any LiveSpeaker, store: UserDefaults = .standard,
                clock: any Clock<Duration> = ContinuousClock(), random: @escaping @Sendable () -> Double = { .random(in: 0..<1) },
                stall: Duration = .seconds(6)) {
        (self.radio, self.speaker, self.store, self.clock, self.random, self.stall) = (radio, speaker, store, clock, random, stall)
        picked = Set(store.stringArray(forKey: Self.key) ?? [])
        speaker.onInterrupted = { [weak self] in self?.interrupted() }
        speaker.onResumable = { [weak self] in self?.resume() }
        speaker.onOutputLost = { [weak self] in self?.stop(because: .outputLost) }
        speaker.onStopAsked = { [weak self] in self?.stop() }
    }

    public var isOn: Bool { state != .off }

    /// Whether the hub offers it, and the channels if it does. Without an answer, what was known stays.
    public func look() async {
        guard let offered = try? await radio.listeningServed() else { return }
        isOffered = offered
        guard offered else { return stop(because: isOn ? .notOffered : nil) }
        if let channels = try? await radio.liveChannels() { self.channels = channels }
    }

    /// A channel put on or taken off the list. While listening, it takes effect at once.
    public func pick(_ channel: String, _ isPicked: Bool) {
        if isPicked { picked.insert(channel) } else { picked.remove(channel) }
        store.set(picked.sorted(), forKey: Self.key)
        guard isOn, state != .interrupted else { return }
        if listened.isEmpty { stop() } else { connect() }
    }

    /// The picked ones there still are.
    public var listened: [LiveChannel] { channels.filter { picked.contains($0.id) } }

    public func start() {
        guard !isOn, !listened.isEmpty else { return }
        stopped = nil
        do { try speaker.begin() } catch { return stopped = .noSound }
        connect()
    }

    /// Stopped by the person, or for `because`.
    public func stop(because: Stopped? = nil) {
        if let because { stopped = because }
        guard isOn else { return }
        disconnect(ending: true)
        warning?.cancel()
        warning = nil
        lowering?.cancel()
        (state, waiting, isLive, isHeld) = (.off, [], true, false)
        forgetSound()
        speaker.setLow(false)
        speaker.end()
    }

    /// Signed out: nothing of it stays.
    public func forget() {
        stop()
        (channels, picked, isOffered, stopped) = ([], [], false, nil)
        store.removeObject(forKey: Self.key)
    }

    /// An alert is sounding: the radio is turned down for it, and comes back by itself. An emergency is never turned down.
    public func makeWay(for seconds: TimeInterval = 8) {
        guard isOn, speaking?.isEmergency != true else { return }
        speaker.setLow(true)
        lowering?.cancel()
        lowering = Task { [weak self, clock] in
            try? await clock.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.speaker.setLow(false) }
        }
    }

    /// Silent while a recording plays: the two never play over each other. What is said meanwhile is not heard live.
    public func hold(_ isHeld: Bool) {
        guard isOn, self.isHeld != isHeld else { return }
        self.isHeld = isHeld
        if isHeld {
            speaker.hush()
            for sid in lines.keys { lines[sid]?.sound = [] }
            speaking = nil
        }
    }

    private func interrupted() {
        guard isOn else { return }
        disconnect(ending: true)
        forgetSound()
        state = .interrupted
        show()
    }

    /// After an interruption, also when the system never said it was over and the app is opened.
    public func resume() {
        guard state == .interrupted else { return }
        // (the phone may still be in its call: then it stays as it is)
        guard (try? speaker.begin()) != nil else { return }
        connect()
    }

    private func forgetSound() {
        speaker.hush()
        (lines, current, speaking) = ([:], nil, nil)
    }

    private func disconnect(ending: Bool) {
        connection?.cancel()
        connection = nil
        keeping?.cancel()
        keeping = nil
        if ending, let id = listenID { Task { [radio] in await radio.end(id) } }
        listenID = nil
    }

    private func connect() {
        // (the new listen takes over from the old one at the hub: no `end` between them)
        disconnect(ending: false)
        if state != .lost && state != .full { state = .connecting }
        show()
        warnIfNotHeard()
        connection = Task { [weak self] in await self?.run() }
    }

    private func run() async {
        var failures = 0
        while !Task.isCancelled {
            let keys = listened.map(\.id).sorted()
            let first = listened.filter(\.isFirst).map(\.id)
            // (what is already heard of the transmissions on the air, so only what was missed comes)
            let have = lines.filter { !$0.value.isOver && $0.value.next > 0 }.map { "\($0.key)@\($0.value.next)" }.prefix(16)
            var wait: TimeInterval?, reason: String?
            do {
                for try await line in radio.listen(to: keys, first: first, have: Array(have)) {
                    guard !Task.isCancelled else { return }
                    if case .close(let why) = line { reason = why; break }
                    if case .opened = line { failures = 0 }
                    take(line)
                }
            } catch {
                guard !Task.isCancelled else { return }
                switch error as? HubFailure {
                case .signInNeeded, .notAllowed, .accountInactive: return stop()
                case .notServed: return stop(because: .notOffered)
                case .busy:
                    state = .full
                    wait = 10
                default: break
                }
            }
            guard !Task.isCancelled else { return }
            switch reason {
            case "revoked", "ended": return stop()
            case "superseded": return stop(because: .elsewhere)
            case "expired": return stop(because: .tooLong)
            default: break
            }
            keeping?.cancel()
            listenID = nil
            if state != .full { state = .lost }
            speaking = nil
            show()
            warnIfNotHeard()
            let backoff = [0.5, 1, 2, 5][min(failures, 3)]
            failures += 1
            try? await clock.sleep(for: .seconds((wait ?? backoff) + random() * 0.5))
        }
    }

    private func take(_ line: ListenLine) {
        switch line {
        case .opened(let opened):
            (listenID, keepEvery, isLive) = (opened.id, opened.keepEvery, opened.isLive)
            waiting = Set(opened.waiting)
            state = .on
            keep(opened.id)
            // (of a lost connection's transmissions, only those named again go on)
            for sid in lines.keys { lines[sid]?.isOver = true }
        case .stream(let transmission):
            if lines[transmission.sid] == nil { lines[transmission.sid] = Line(transmission: transmission) }
            lines[transmission.sid]?.isOver = false
            // (an emergency is heard now, whatever else is on)
            if transmission.isEmergency, current != transmission.sid {
                onEmergency()
                isHeld = false
                speaker.hush()
                speaker.setLow(false)
                current = transmission.sid
                speaking = Heard(transmission)
            }
        case .audio(let sid, let seq, let sound):
            guard var one = lines[sid], seq >= one.next else { return }
            one.next = seq + 1
            one.lastHeard = .now
            if !isHeld { one.sound.append(sound) }
            lines[sid] = one
        case .end(let sid):
            lines[sid]?.isOver = true
        case .alert: makeWay()
        case .status(let isLive, let waiting): (self.isLive, self.waiting) = (isLive, Set(waiting))
        case .close: break
        }
        giveUp()
        play()
        tidy()
        show()
        warnIfNotHeard()
    }

    /// One whose end never came (its channel was taken off the air for us) doesn't hold up the others for good.
    private func giveUp() {
        guard let sid = current, let one = lines[sid], !one.isOver, one.sound.isEmpty, ContinuousClock.now - one.lastHeard > stall,
              lines.values.contains(where: { !$0.sound.isEmpty }) else { return }
        lines[sid] = nil
        current = nil
    }

    /// One transmission at a time, each to its end: ours first, then in the order they went on the air.
    private func play() {
        while !isHeld {
            if current == nil || lines[current!] == nil {
                let first = Set(channels.filter(\.isFirst).map(\.id))
                current = lines.values.filter { !$0.sound.isEmpty }.map(\.transmission)
                    .min { (first.contains($0.channel) ? 0 : 1, $0.at, $0.sid) < (first.contains($1.channel) ? 0 : 1, $1.at, $1.sid) }?.sid
            }
            guard let sid = current, var one = lines[sid] else {
                speaking = nil
                return
            }
            for sound in one.sound { speaker.play(sound) }
            if !one.sound.isEmpty { speaking = Heard(one.transmission) }
            one.sound = []
            lines[sid] = one
            guard one.isOver else { return }
            lines[sid] = nil
            current = nil
        }
        // (held: what ended meanwhile is gone)
        lines = lines.filter { !$0.value.isOver }
    }

    /// A transmission over with nothing left to play (dropped as noise, or missed) is forgotten.
    private func tidy() {
        lines = lines.filter { !$0.value.isOver || !$0.value.sound.isEmpty || $0.key == current }
    }

    private func keep(_ id: String) {
        keeping?.cancel()
        keeping = Task { [weak self, radio, clock] in
            while !Task.isCancelled {
                guard let wait = self?.keepEvery else { return }
                try? await clock.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                do throws(HubFailure) {
                    // (lapsed, or the hub restarted: a new one)
                    if try await !radio.keep(id) {
                        if !Task.isCancelled { self?.connect() }
                        return
                    }
                } catch {
                    // (else it is tried again next time: the lease allows two misses)
                    if error == .signInNeeded { self?.stop() }
                }
            }
        }
    }

    /// Silence must never pass for "nothing was said": when the radio can't be heard it says so, out loud too.
    private var isHeard: Bool { state == .on && isLive }

    private func warnIfNotHeard() {
        guard isOn, state != .interrupted, !isHeard else {
            warning?.cancel()
            warning = nil
            return
        }
        guard warning == nil else { return }
        warning = Task { [weak self, clock] in
            var wait = 5.0
            while !Task.isCancelled {
                try? await clock.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self else { return }
                // (never over a recording)
                if !self.isHeld { self.speaker.warn() }
                wait = 30
            }
        }
    }

    private func show() {
        guard isOn else { return }
        let names = listened.map(\.name).joined(separator: ", ")
        switch state {
        case .on where !isLive: speaker.show("Live radio unavailable", names)
        case .on: speaker.show(speaking?.name ?? "Listening", speaking == nil ? names : "Live")
        case .lost: speaker.show("No connection", "Trying again")
        case .full: speaker.show("Too many listening", "Trying again")
        case .interrupted: speaker.show("Paused", names)
        case .connecting: speaker.show("Connecting", names)
        case .off: break
        }
    }
}

private extension Listener.Heard {
    init(_ transmission: ListenLine.Transmission) {
        self.init(channel: transmission.channel, name: transmission.name, isEmergency: transmission.isEmergency)
    }
}

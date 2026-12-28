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
    /// Nil: the hub doesn't say.
    public let hear: Hear?

    public enum Hear: Equatable, Sendable {
        /// From the key-up; or each transmission's recording when it ends.
        case live, after
        /// Not at all, and why.
        case noReceiver, stationAway, cannot

        public var words: String? {
            switch self {
            case .live: nil
            case .after: "Plays after each transmission"
            case .noReceiver: "No receiver"
            case .stationAway: "Station away"
            case .cannot: "Can't be heard now"
            }
        }
        public var isSilent: Bool { self != .live && self != .after }
    }

    public init(id: String, name: String, group: String, isOurs: Bool, isFirst: Bool, hear: Hear? = nil) {
        (self.id, self.name, self.group, self.isOurs, self.isFirst, self.hear) = (id, name, group, isOurs, isFirst, hear)
    }
}

/// The line to the radio.
public protocol LiveRadio: Sendable {
    func listeningServed() async throws(HubFailure) -> Bool
    func liveChannels() async throws(HubFailure) -> [LiveChannel]
    /// Lasts as long as the listen does. `have`: what of a transmission is already heard, after a lost connection.
    /// `since`: when the listen before was last heard from, so what ended since then comes too.
    func listen(to channels: [String], first: [String], have: [String], since: Date?) -> AsyncThrowingStream<ListenLine, any Error>
    /// A recording's WAV file.
    func recording(_ id: String) async throws(HubFailure) -> Data
    /// The channels still listened to; nil: this listen is over.
    func keep(_ listen: String) async throws(HubFailure) -> [String]?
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
    /// Sound that had stopped couldn't be started again.
    var onFailed: (@MainActor () -> Void)? { get set }
    /// The network changed; false: there is none.
    var onPath: (@MainActor (_ isUp: Bool) -> Void)? { get set }
    /// Takes the phone's sound and keeps it, silent while nothing is said: that is what keeps the app running locked.
    func begin() throws
    /// `isToned`: the two tones first.
    func end(isToned: Bool)
    /// After whatever is still to be played. `done`: it has been heard, or dropped.
    func play(_ sound: ListenLine.Sound, done: @escaping @MainActor () -> Void)
    /// Drops what is still to be played.
    func hush()
    /// Turned down, for an alert.
    func setLow(_ isLow: Bool)
    /// Two short tones: the radio is not being heard.
    func warn()
    /// For the lock screen.
    func show(_ title: String, _ detail: String, isLive: Bool)
    /// A notification, unless the app is on screen. It takes the place of the one before.
    func tell(_ title: String, _ body: String, after seconds: TimeInterval)
    /// What was told, or was still to be, is taken back.
    func untell()
}

/// Live radio, while the person has Listen on.
///
/// What wasn't heard live comes as a recording, played after what is live. Nothing is kept: a transmission is only ever
/// in memory, and only until it has been played.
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
    public enum Stopped: Equatable, Sendable {
        case outputLost, tooLong, notOffered, elsewhere, noSound, ended, signedOut, unheard

        public var words: String {
            switch self {
            case .outputLost: "Headphones or car disconnected."
            case .tooLong: "It had run for 4 hours."
            case .notOffered: "Live radio isn't available."
            case .elsewhere: "You're listening somewhere else."
            case .noSound: "The phone couldn't play sound."
            case .ended: "It was ended for this phone."
            case .signedOut: "You're signed out."
            case .unheard: "Nothing could be heard for 20 minutes."
            }
        }
    }

    /// How long things are waited for.
    public struct Timing: Sendable {
        var tick, warnAfter, warnEvery, steady, giveUp, longest, skipNote: Duration
        /// How often the channel list is read again while listening.
        var relook: Duration = .seconds(30)
        /// How long after a recording is named it may still start (an emergency's: always).
        var fresh: Duration = .seconds(60)
        /// A transmission nothing more comes of is given up after this, when another waits.
        var stall: Duration

        public init(tick: Duration = .seconds(1), warnAfter: Duration = .seconds(5), warnEvery: Duration = .seconds(30),
                    steady: Duration = .seconds(10), giveUp: Duration = .seconds(20 * 60), longest: Duration = .seconds(4 * 3600),
                    skipNote: Duration = .seconds(10), stall: Duration = .seconds(6)) {
            (self.tick, self.warnAfter, self.warnEvery, self.steady) = (tick, warnAfter, warnEvery, steady)
            (self.giveUp, self.longest, self.skipNote, self.stall) = (giveUp, longest, skipNote, stall)
        }
    }

    /// The most channels the hub takes in one listen.
    public static let most = 32
    /// More than this waiting to be played is no longer live: it is skipped.
    private static let backlog: TimeInterval = 10
    /// The same for sound that waited its turn.
    private static let longBacklog: TimeInterval = 60

    /// The most recordings that wait their turn.
    private static let mostWaiting = 8
    /// Live sound never waits longer for a recording than this, whatever a line says.
    private static let longestHold: TimeInterval = 15
    /// A recording said this close to the time `coming` gave is the one it meant.
    private static let sameStart: TimeInterval = 1.5

    public struct Heard: Equatable, Sendable {
        public let channel, name: String
        public let isEmergency: Bool
        /// Nil: live. Else when what is played back was said.
        public var recordedAt: Date? = nil
        /// Who is talking in the sound that is coming out. Nil: not known.
        public var talker: String? = nil

        /// "Fire/EMS 15 · E60": the channel, and who, where that is known.
        public var title: String { [name, talker].compactMap(\.self).joined(separator: " · ") }
    }

    private struct Recorded {
        var info: ListenLine.Recording
        /// When the phone heard of it: the hub names only fresh ones, and its clock and the station's may differ.
        let named = ContinuousClock.now
        var sound: [ListenLine.Sound]? = nil
        /// An emergency's, while its own live sound is coming out: it waits no longer than this.
        var waitsUntil: ContinuousClock.Instant? = nil
    }

    /// A piece of sound. `at`: how many seconds into its transmission it begins; nil: not said.
    private struct Piece {
        let sound: ListenLine.Sound
        let seq: Int
        let at: TimeInterval?
    }

    /// A stretch of a transmission, in seconds from its start.
    private struct Part {
        var from, to: TimeInterval
    }

    /// A transmission that came live, or a recording, and the parts of it that were heard.
    private struct Span {
        let channel: String
        let began: Date
        /// How far into it the pieces went that came, heard or not; and the `seq` after the last of them.
        var sent: TimeInterval = 0, next = 0
        /// In order, and apart from each other.
        var parts: [Part] = []
        /// Its end has come, with the recordings it became: how far into it each begins.
        var isOver = false
        var clips: [String: TimeInterval] = [:]

        mutating func arrived(_ piece: Piece) {
            next = max(next, piece.seq + 1)
            if let at = piece.at { sent = max(sent, at + piece.sound.seconds) }
        }

        mutating func hear(_ piece: Piece) {
            guard let at = piece.at else { return }
            hear(Part(from: at, to: at + piece.sound.seconds))
        }

        mutating func hear(_ heard: Part) {
            var new = heard, kept: [Part] = []
            for part in parts {
                if part.to + Listener.between < new.from || new.to + Listener.between < part.from {
                    kept.append(part)
                } else {
                    new = Part(from: min(new.from, part.from), to: max(new.to, part.to))
                }
            }
            kept.append(new)
            parts = kept.sorted { $0.from < $1.from }
        }

        func wasHeard(_ piece: Piece) -> Bool {
            guard let at = piece.at else { return false }
            return parts.contains { at >= $0.from - Listener.between && at + piece.sound.seconds <= $0.to + Listener.between }
        }
    }

    /// Pieces this little apart, in seconds, have nothing missing between them.
    private nonisolated static let between: TimeInterval = 0.05
    /// Less than this missing is let go: before or between what was heard, and after it; and of an emergency.
    private static let smallGap: TimeInterval = 0.75, smallRest: TimeInterval = 1, smallEmergency: TimeInterval = 0.2
    /// Unless all of it together is this much.
    private static let mostLetGo: TimeInterval = 1
    /// What was missed is played from this much before it, so no word is cut.
    private static let lead: TimeInterval = 0.5

    public private(set) var state: State = .off
    public private(set) var stopped: Stopped?
    /// The hub offers live listening. Until it says so, there is no button.
    public private(set) var isOffered = false
    public private(set) var channels: [LiveChannel] = []
    /// What is listened to, or will be.
    public private(set) var picked: Set<String>
    /// The person's own picks, while a channel was added to them or left out: they are back when it all stops.
    @ObservationIgnored private var usual: Set<String>?
    /// Picked, and not streaming now: dispatch needs the capacity.
    public private(set) var waiting: Set<String> = []
    /// Asked for and not given, or taken away since.
    public private(set) var refused: Set<String> = []
    /// Some of what was said has just been skipped to stay live.
    public private(set) var hasSkipped = false
    /// How many seconds behind the air what is heard now is, when it is enough to say: it waited behind another.
    public private(set) var behind: Int?
    /// False: nothing can be live just now (the station is away).
    public private(set) var isLive = true
    /// The one being heard.
    public private(set) var speaking: Heard?
    /// Silent for a recording the person asked for.
    public private(set) var isHeld = false

    /// An emergency transmission is about to play: whatever else sounds must stop.
    @ObservationIgnored public var onEmergency: @MainActor () -> Void = {}

    private struct Line {
        var transmission: ListenLine.Transmission
        var next = 0
        /// Not yet given to the speaker.
        var sound: [Piece] = []
        var isOver = false
        var lastHeard = ContinuousClock.now
        /// Some of the sound arrived while another had the turn.
        var hasWaited = false
    }

    private struct Queued {
        var transmission: ListenLine.Transmission
        let piece: Piece
        /// It waited behind another: it is late for that reason, and is heard all the same.
        let hasWaited: Bool
    }

    /// A transmission the hub said is coming as a recording (`coming`). Until that is here, is known not to come, or the
    /// time is up, its channel's later live sound is kept and not yet played. Once here, it goes first when that sound's
    /// turn comes, however long that takes.
    private struct Awaited {
        var ref: String
        let channel: String
        let at: Date?
        let hold: TimeInterval
        /// The transmissions of its channel that were already being heard: they go on.
        let spared: Set<String>
        /// The recording it turned out to be, once named.
        var clip: String? = nil
        var timer: Task<Void, Never>? = nil
        /// The time counts from the start of what waits for it, once that is here.
        var isCounting = false
    }

    @ObservationIgnored private var awaited: [Awaited] = []
    @ObservationIgnored private var lines: [String: Line] = [:]
    /// By `sid`: who was said to talk on it, the earliest first.
    @ObservationIgnored private var talkers: [String: [(at: Date, unit: String)]] = [:]
    @ObservationIgnored private var current: String?
    @ObservationIgnored private var listenID: String?
    @ObservationIgnored private var keepEvery: TimeInterval = 4
    @ObservationIgnored private var connection: Task<Void, Never>?
    @ObservationIgnored private var keeping: Task<Void, Never>?
    @ObservationIgnored private var lowering: Task<Void, Never>?
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var skipping: Task<Void, Never>?
    /// What the speaker still has to play.
    @ObservationIgnored private var queue: [Queued] = []
    /// The app was away: what couldn't be heard meanwhile isn't counted.
    @ObservationIgnored private var isBack = false
    /// Counts the hushes: what was dropped isn't counted as heard.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var spoken: String?
    @ObservationIgnored private var asked: [String] = []
    /// Recordings named and not yet started, in the order they are played.
    @ObservationIgnored private var recordings: [Recorded] = []
    /// On their way, by id; and the one of them that the others wait their turn behind.
    @ObservationIgnored private var fetching: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var inLine: String?
    /// What was heard, by both ways, so nothing is played twice over a new listen, and what was missed still is.
    @ObservationIgnored private var spans: [String: Span] = [:]
    /// The recordings played to their end, or heard whole.
    @ObservationIgnored private var heardClips: [String: Date] = [:]
    /// What was played of each recording: not played again should it come live, or the recording be named again.
    @ObservationIgnored private var playedClips: [String: Span] = [:]
    /// When Listen was pressed: nothing from before is asked for.
    @ObservationIgnored private var began = Date()
    /// The hub's clock less the phone's.
    @ObservationIgnored private var offset: TimeInterval = 0
    @ObservationIgnored private var lastLine: Date?
    /// An alert is sounding: a recording waits for it.
    @ObservationIgnored private var isGivingWay = false
    private let radio: any LiveRadio
    private let speaker: any LiveSpeaker
    private let clock: any Clock<Duration>
    private let random: @Sendable () -> Double
    private let store: UserDefaults
    private let timing: Timing
    private static let key = "listen.channels"

    public init(radio: any LiveRadio, speaker: any LiveSpeaker, store: UserDefaults = .standard,
                clock: any Clock<Duration> = ContinuousClock(), random: @escaping @Sendable () -> Double = { .random(in: 0..<1) },
                timing: Timing = Timing()) {
        (self.radio, self.speaker, self.store, self.clock, self.random, self.timing) = (radio, speaker, store, clock, random, timing)
        picked = Set(store.stringArray(forKey: Self.key) ?? [])
        speaker.onInterrupted = { [weak self] in self?.interrupted() }
        speaker.onResumable = { [weak self] in self?.resume() }
        speaker.onOutputLost = { [weak self] in self?.stop(because: .outputLost) }
        speaker.onStopAsked = { [weak self] in self?.stop() }
        // (during a phone call the sound can't be started, and needn't be: it is started when the call is over)
        speaker.onFailed = { [weak self] in
            if self?.state != .interrupted { self?.stop(because: .noSound) }
        }
        speaker.onPath = { [weak self] in self?.path(isUp: $0) }
    }

    public var isOn: Bool { state != .off }

    /// Whether the hub offers it, and the channels if it does. Without an answer, what was known stays: false,
    /// and it has to be asked again, or there is no button.
    @discardableResult
    public func look() async -> Bool {
        guard let offered = try? await radio.listeningServed() else { return false }
        isOffered = offered
        guard offered else {
            stop(because: isOn ? .notOffered : nil)
            return true
        }
        guard let channels = try? await radio.liveChannels() else { return false }
        self.channels = channels
        return true
    }

    /// The hub says how each channel is heard, and sends recordings of what isn't heard live.
    public var playsRecordings: Bool { channels.contains { $0.hear != nil } }

    /// The picked channels that aren't heard, whatever else is.
    public var unheard: [LiveChannel] {
        listened.filter { refused.contains($0.id) || $0.hear?.isSilent == true || !playsRecordings && waiting.contains($0.id) }
    }

    /// A channel put on or taken off the list. While listening, it takes effect at once.
    public func pick(_ channel: String, _ isPicked: Bool) {
        if isPicked {
            guard listened.count < Self.most else { return }
            picked.insert(channel)
            usual?.insert(channel)
        } else {
            picked.remove(channel)
            usual?.remove(channel)
        }
        store.set((usual ?? picked).sorted(), forKey: Self.key)
        guard isOn, state != .interrupted else { return }
        if !isPicked { drop([channel]) }
        if listened.isEmpty { stop() } else { connect() }
    }

    /// The picked ones there still are.
    public var listened: [LiveChannel] { channels.filter { picked.contains($0.id) } }

    public func start() {
        guard !isOn, !listened.isEmpty else { return }
        stopped = nil
        lastLine = nil
        began = Date()
        speaker.untell()
        do { try speaker.begin() } catch { return stopped = .noSound }
        connect()
        watch()
    }

    /// Whether that channel is there to be heard, live or right after.
    public func canHear(_ channel: String) -> Bool { isOffered && channels.contains { $0.id == channel && $0.hear?.isSilent != true } }

    /// That channel too: beside what is listened to, or alone when nothing is. Until it is left or all is stopped;
    /// what the person has picked stays theirs.
    public func listen(to channel: String) {
        guard canHear(channel), !isOn || !picked.contains(channel) && listened.count < Self.most else { return }
        if usual == nil { usual = picked }
        if isOn {
            picked.insert(channel)
            if state != .interrupted { connect() }
        } else {
            picked = [channel]
            start()
            if !isOn { backToUsual() }                           // (the phone gave no sound)
        }
    }

    /// That channel no more, and the others as they were; with none left, it stops.
    public func leave(_ channel: String) {
        guard isOn, picked.contains(channel) else { return }
        if usual == nil { usual = picked }
        picked.remove(channel)
        if listened.isEmpty { return stop() }
        guard state != .interrupted else { return }
        drop([channel])
        connect()
    }

    private func backToUsual() {
        if let usual { picked = usual }
        usual = nil
    }

    /// Stopped by the person, or for `because`: then it is said, out loud and as a notification.
    public func stop(because: Stopped? = nil) {
        guard isOn else { return }
        stopped = because
        disconnect(ending: true)
        watching?.cancel()
        watching = nil
        lowering?.cancel()
        skipping?.cancel()
        (state, waiting, refused, isLive, isHeld, hasSkipped) = (.off, [], [], true, false, false)
        forgetSound()
        (spans, heardClips, playedClips, lastLine, talkers) = ([:], [:], [:], nil, [:])
        speaker.setLow(false)
        if let because {
            speaker.tell("Live radio stopped", because.words, after: 0)
        } else {
            speaker.untell()
        }
        // (with the headphones gone, nothing may sound out loud)
        speaker.end(isToned: because != nil && because != .outputLost)
        backToUsual()
    }

    /// The reason it stopped has been read.
    public func dismiss() { stopped = nil }

    /// Signed out: nothing of it stays. `isForced`: it wasn't the person's doing.
    public func forget(isForced: Bool = false) {
        stop(because: isForced ? .signedOut : nil)
        // (what was said of a sign-out stays; asked for, nothing of it does)
        if !isForced { speaker.untell() }
        (channels, picked, isOffered, stopped) = ([], [], false, nil)
        store.removeObject(forKey: Self.key)
    }

    /// An alert is sounding: the radio is turned down for it, and comes back by itself. An emergency is never turned down.
    public func makeWay(for seconds: TimeInterval = 8) {
        guard isOn, speaking?.isEmergency != true else { return }
        speaker.setLow(true)
        // (live is only turned down; a recording stops, and goes on afterwards)
        isGivingWay = true
        makeRoom(for: 2)
        label()
        lowering?.cancel()
        lowering = Task { [weak self, clock] in
            try? await clock.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.comeBack() }
        }
    }

    private func comeBack() {
        speaker.setLow(false)
        isGivingWay = false
        goOn()
    }

    /// Silent while a recording plays: the two never play over each other. What is said meanwhile is not heard live.
    public func hold(_ isHeld: Bool) {
        guard isOn, self.isHeld != isHeld else { return }
        self.isHeld = isHeld
        if isHeld {
            // (a recording isn't live: it goes on afterwards from where it was)
            let back = queue.filter(\.transmission.isRecording)
            hush()
            for (sid, one) in lines where !one.transmission.isRecording { lines[sid]?.sound = [] }
            putBack(back)
            speaking = nil
            giveUpOn { _ in true }
        } else {
            goOn()
        }
    }

    /// What waited may start now.
    private func goOn() {
        play()
        tidy()
        label()
        show()
    }

    /// Nothing more is waited for: what was kept plays, after what is already here for it.
    private func release() {
        guard !awaited.isEmpty else { return }
        for ref in awaited.map(\.ref) { runOut(ref) }
        goOn()
    }

    private func path(isUp: Bool) {
        guard isOn, state != .interrupted else { return }
        // (the old connection may be a dead one, and say nothing for a while yet)
        if isUp { return connect() }
        disconnect(ending: false)
        state = .lost
        speaking = nil
        release()
        show()
    }

    private func interrupted() {
        guard isOn else { return }
        disconnect(ending: true)
        forgetSound()
        state = .interrupted
        show()
        // (iOS doesn't always say when it is over, and the app may not be running by then)
        speaker.tell("Live radio is paused", "Open Sizeup to go on.", after: 60)
    }

    /// After an interruption, also when the system never said it was over and the app is opened.
    public func resume() {
        guard state == .interrupted else { return }
        // (the phone may still be in its call: then it stays as it is)
        guard (try? speaker.begin()) != nil else { return }
        isBack = true
        speaker.untell()
        connect()
    }

    private func hush() {
        turn += 1
        queue = []
        speaker.hush()
    }

    private func forgetSound() {
        hush()
        (lines, current, speaking, spoken) = ([:], nil, nil, nil)
        fetching.values.forEach { $0.cancel() }
        (fetching, inLine, recordings, isGivingWay) = ([:], nil, [], false)
        behind = nil
        giveUpOn { _ in true }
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
        // (the new listen says nothing of what the old one said was coming)
        release()
        show()
        connection = Task { [weak self] in await self?.run() }
    }

    private func run() async {
        var failures = 0
        while !Task.isCancelled {
            let keys = Array(listened.map(\.id).sorted().prefix(Self.most))
            asked = keys
            let first = listened.filter(\.isFirst).map(\.id)
            // (what is already heard of the transmissions on the air, so only what was missed comes)
            let have = lines.filter { !$0.value.isOver && $0.value.next > 0 }.map { "\($0.key)@\($0.value.next)" }.prefix(16)
            var wait: TimeInterval?, reason: String?, isBusy = false
            do {
                // (from a while before: one that ended then may not have been named yet. What was heard isn't repeated.)
                let since = lastLine.map { max($0.addingTimeInterval(-30), began).addingTimeInterval(offset) }
                for try await line in radio.listen(to: keys, first: first, have: Array(have), since: since) {
                    guard !Task.isCancelled else { return }
                    if case .close(let why) = line { reason = why; break }
                    if case .opened = line { failures = 0 }
                    take(line)
                }
            } catch {
                guard !Task.isCancelled else { return }
                switch error as? HubFailure {
                case .signInNeeded, .accountInactive: return stop(because: .signedOut)
                case .notAllowed: return stop(because: .ended)
                case .notServed: return stop(because: .notOffered)
                case .busy: (isBusy, wait) = (true, 10)
                default: break
                }
            }
            guard !Task.isCancelled else { return }
            switch reason {
            case "revoked", "ended": return stop(because: .ended)
            case "superseded": return stop(because: .elsewhere)
            case "expired": return stop(because: .tooLong)
            default: break
            }
            keeping?.cancel()
            listenID = nil
            state = isBusy ? .full : .lost
            speaking = nil
            release()
            show()
            let backoff = [0.5, 1, 2, 5][min(failures, 3)]
            failures += 1
            try? await clock.sleep(for: .seconds((wait ?? backoff) + random() * 0.5))
        }
    }

    private func take(_ line: ListenLine) {
        lastLine = Date()
        switch line {
        case .opened(let opened):
            (listenID, keepEvery, isLive) = (opened.id, opened.keepEvery, opened.isLive)
            (waiting, refused) = (Set(opened.waiting), Set(opened.refused))
            offset = opened.serverTime.map { $0 - Date().timeIntervalSince1970 } ?? 0
            state = .on
            keep(opened.id)
            // (a name a listen gave says nothing in the next one)
            for n in recordings.indices { recordings[n].info.ref = nil }
            for n in awaited.indices where awaited[n].timer == nil { awaited[n].ref = "" }
            // (of a lost connection's transmissions, only those named again go on)
            for sid in lines.keys { lines[sid]?.isOver = true }
        case .stream(let transmission):
            if lines[transmission.sid] == nil { lines[transmission.sid] = Line(transmission: transmission) }
            lines[transmission.sid]?.isOver = false
            if spans[transmission.sid] == nil {
                spans[transmission.sid] = Span(channel: transmission.channel, began: transmission.at)
            }
            // (nothing was said in a start the station left out: its recording isn't played for that)
            if transmission.quiet > 0 { spans[transmission.sid]?.hear(Part(from: 0, to: transmission.quiet)) }
            // (an emergency is heard now, whatever else is on)
            if transmission.isEmergency, current != transmission.sid {
                onEmergency()
                isHeld = false
                speaker.setLow(false)
                // (an earlier emergency is heard to its end first)
                if current.flatMap({ lines[$0]?.transmission.isEmergency }) != true,
                   !queue.contains(where: \.transmission.isEmergency) {
                    makeRoom(for: 0)
                    (current, spoken) = (transmission.sid, transmission.sid)
                    speaking = heard(transmission)
                }
            }
        case .talker(let sid, let unit, let at):
            talkers[sid] = ((talkers[sid] ?? []).filter { $0.at != at } + [(at, unit)]).sorted { $0.at < $1.at }
        case .audio(let sid, let seq, let sound, let at):
            guard var one = lines[sid], seq >= one.next else { return }
            one.next = seq + 1
            one.lastHeard = .now
            let began = one.transmission.at
            let piece = Piece(sound: sound, seq: seq, at: at.map { $0.timeIntervalSince(began) })
            let isAgain = cameBefore(piece, of: sid)
            spans[sid]?.arrived(piece)
            // (an emergency's live sound is never left out for its recording)
            if !isHeld, !isAgain, one.transmission.isEmergency || !wasPlayed(piece, of: one.transmission) {
                one.sound.append(piece)
                // (what waits for an earlier recording is late for that reason, and is heard all the same)
                if current != nil && current != sid || waitsForEarlier(sid, one) { one.hasWaited = true }
            }
            lines[sid] = one
        case .end(let sid, let clips):
            lines[sid]?.isOver = true
            spans[sid]?.isOver = true
            spans[sid]?.clips.merge(clips) { $1 }
            prune()
        case .recording(let recording): add(recording)
        case .coming(let ref, let channel, let at, let hold): expect(ref, channel: channel, at: at, hold: hold)
        case .notComing(let ref): giveUpOn { $0.ref == ref }
        case .alert: makeWay()
        case .status(let isLive, let waiting): (self.isLive, self.waiting) = (isLive, Set(waiting))
        case .close: break
        }
        giveUp()
        play()
        tidy()
        label()
        show()
    }

    /// One whose end never came (its channel was taken off the air for us) doesn't hold up the others for good.
    @discardableResult
    private func giveUp() -> Bool {
        guard let sid = current, let one = lines[sid], !one.isOver, one.sound.isEmpty, ContinuousClock.now - one.lastHeard > timing.stall,
              lines.contains(where: { isReady($0.key, $0.value) }) || !recordings.isEmpty
        else { return false }
        lines[sid] = nil
        current = nil
        return true
    }

    private static let clipLine = "recording:"

    /// What nothing can still come of is forgotten.
    private func prune() {
        let old = Date().addingTimeInterval(offset - 300)
        heardClips = heardClips.filter { $0.value > old }
        spans = spans.filter { $0.value.began.addingTimeInterval($0.value.sent) > old }
        playedClips = playedClips.filter { $0.value.began.addingTimeInterval($0.value.sent) > old }
        talkers = talkers.filter { spans[$0.key] != nil || lines[$0.key] != nil }
    }

    /// A recording to play, unless it was heard or already waits.
    private func add(_ recording: ListenLine.Recording) {
        let sid = Self.clipLine + recording.id
        prune()
        // (also one that isn't played: what waited for it goes on)
        let isAwaited = claim(recording)
        guard picked.contains(recording.channel), heardClips[recording.id] == nil,
              !recordings.contains(where: { $0.info.id == recording.id }),
              lines[sid] == nil, !queue.contains(where: { $0.transmission.sid == sid }), !wasHeardWhole(recording) else { return }
        // (an emergency's goes before the others that wait, and so does one that live sound waits for)
        place(Recorded(info: recording), first: recording.isEmergency || isAwaited)
        if recordings.count > Self.mostWaiting,
           let oldest = recordings.firstIndex(where: { !$0.info.isEmergency && !isWaitedFor($0.info.id) }) {
            forgetFetch(recordings[oldest].info.id)
            recordings.remove(at: oldest)
        }
        fetch()
    }

    /// Among the recordings that wait: emergencies first, then those waited for in the order they were said, then the
    /// others as they were named.
    private func place(_ entry: Recorded, first: Bool) {
        let info = entry.info
        let at = !first ? nil : recordings.firstIndex { other in
            if other.info.isEmergency { return false }
            return info.isEmergency || !(isWaitedFor(other.info.id) && other.info.at <= info.at)
        }
        recordings.insert(entry, at: at ?? recordings.count)
    }

    /// Back where it would have been as named.
    private func putAmongOthers(_ id: String) {
        guard let from = recordings.firstIndex(where: { $0.info.id == id && !$0.info.isEmergency }) else { return }
        let entry = recordings.remove(at: from)
        let at = recordings.firstIndex { !$0.info.isEmergency && !isWaitedFor($0.info.id) && $0.named > entry.named }
        recordings.insert(entry, at: at ?? recordings.count)
    }

    private func expect(_ ref: String, channel: String, at: Date?, hold: TimeInterval) {
        // (held quiet for a recording the person asked for, nothing live is kept: there is nothing to put in order)
        guard picked.contains(channel), !isHeld, heardClips[ref] == nil, !awaited.contains(where: { $0.ref == ref }) else { return }
        let spared = lines.filter { $0.value.transmission.channel == channel && $0.value.next > 0 }
        var one = Awaited(ref: ref, channel: channel, at: at, hold: min(hold, Self.longestHold), spared: Set(spared.keys))
        // (it may be named already, and wait for its turn or for its fetch's)
        let named = recordings.first { $0.info.channel == channel && ($0.info.id == ref || $0.info.ref == ref) }
        let started = Self.clipLine + ref
        let onItsWay = lines[started]?.transmission.channel == channel
            || queue.contains { $0.transmission.sid == started && $0.transmission.channel == channel }
        one.clip = named?.info.id ?? (onItsWay ? ref : nil)
        awaited.append(one)
        arm(ref, for: one.hold)
        guard let named, let n = recordings.firstIndex(where: { $0.info.id == named.info.id }) else { return }
        place(recordings.remove(at: n), first: true)
        // (no wait of its own before it is fetched any more)
        if named.sound == nil { forgetFetch(named.info.id) }
        fetch()
    }

    /// Whether it is one that was said to be coming: then it is named as that one's.
    private func claim(_ recording: ListenLine.Recording) -> Bool {
        if isWaitedFor(recording.id) { return true }
        guard let n = awaited.firstIndex(where: { one in
            guard one.clip == nil, one.channel == recording.channel else { return false }
            if one.ref == recording.id || one.ref == recording.ref { return true }
            guard recording.ref == nil, let at = one.at else { return false }
            return abs(at.timeIntervalSince(recording.at)) <= Self.sameStart
        }) else { return false }
        awaited[n].clip = recording.id
        return true
    }

    private func isWaitedFor(_ clip: String) -> Bool { awaited.contains { $0.clip == clip } }

    /// Live sound that stays where it is until an earlier recording of its channel has played. Never an emergency's.
    private func waitsForEarlier(_ sid: String, _ line: Line) -> Bool { !earlier(than: sid, line).isEmpty }

    private func arm(_ ref: String, for seconds: TimeInterval) {
        guard let n = awaited.firstIndex(where: { $0.ref == ref }) else { return }
        awaited[n].timer?.cancel()
        awaited[n].timer = Task { [weak self, clock] in
            try? await clock.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            runOut(ref)
            goOn()
        }
    }

    /// The time is up: what isn't here is waited for no more. What is here waits for nothing but its turn.
    private func runOut(_ ref: String) {
        guard let n = awaited.firstIndex(where: { $0.ref == ref }) else { return }
        guard isHere(awaited[n]) else {
            let clip = awaited[n].clip
            giveUpOn { $0.ref == ref }
            // (no longer ahead of the others: a slow download mustn't keep them waiting)
            if let clip { putAmongOthers(clip) }
            return
        }
        awaited[n].timer?.cancel()
        (awaited[n].timer, awaited[n].isCounting) = (nil, true)
    }

    /// Its recording is on the phone, or already on its way out.
    private func isHere(_ one: Awaited) -> Bool {
        guard let id = one.clip else { return false }
        let sid = Self.clipLine + id
        return recordings.contains { $0.info.id == id && $0.sound != nil } || lines[sid] != nil
            || queue.contains { $0.transmission.sid == sid }
    }

    /// What holds this transmission back.
    private func earlier(than sid: String, _ line: Line) -> [Awaited] {
        let its = line.transmission
        guard !its.isEmergency, !its.isRecording else { return [] }
        return awaited.filter { $0.channel == its.channel && !$0.spared.contains(sid) }
    }

    /// Sound that may have its turn: nothing it waits for is still to come.
    private func isReady(_ sid: String, _ line: Line) -> Bool {
        !line.sound.isEmpty && earlier(than: sid, line).allSatisfy(isHere)
    }

    private func giveUpOn(_ which: (Awaited) -> Bool) {
        for one in awaited where which(one) { one.timer?.cancel() }
        awaited.removeAll(where: which)
    }

    /// What has played, or won't, is waited for no more; and the time of the others counts from the start of what waits.
    private func settle() {
        giveUpOn { one in
            guard let id = one.clip else { return false }
            let sid = Self.clipLine + id
            return !recordings.contains { $0.info.id == id } && lines[sid] == nil && !queue.contains { $0.transmission.sid == sid }
        }
        for one in awaited where !one.isCounting {
            let held = lines.filter {
                !$0.value.sound.isEmpty && $0.value.transmission.channel == one.channel && !one.spared.contains($0.key)
                    && !$0.value.transmission.isEmergency && !$0.value.transmission.isRecording
            }
            guard let began = held.values.map(\.transmission.at).min(),
                  let n = awaited.firstIndex(where: { $0.ref == one.ref }) else { continue }
            awaited[n].isCounting = true
            // (never longer than the hub said, whatever the two clocks make of each other)
            let left = min(one.hold, began.timeIntervalSince1970 + one.hold - (Date().timeIntervalSince1970 + offset))
            if left > 0 { arm(one.ref, for: left) } else { runOut(one.ref) }
        }
        // (a recording already on its way out when its channel's sound began to wait ranks as that does: nothing that
        // waited for it takes its turn)
        for one in awaited {
            guard let id = one.clip, lines.contains(where: {
                !$0.value.sound.isEmpty && earlier(than: $0.key, $0.value).contains { $0.ref == one.ref }
            }) else { continue }
            let sid = Self.clipLine + id, place = liveRank(one.channel)
            lines[sid]?.transmission.place = place
            for n in queue.indices where queue[n].transmission.sid == sid { queue[n].transmission.place = place }
        }
    }

    /// One at a time, in the order they will be played; an emergency's and one that is waited for at once, beside whatever
    /// is on its way.
    private func fetch() {
        for entry in recordings where (entry.info.isEmergency || isWaitedFor(entry.info.id)) && entry.sound == nil
            && fetching[entry.info.id] == nil {
            get(entry, after: 0)
        }
        guard inLine == nil,
              let next = recordings.first(where: { $0.sound == nil && fetching[$0.info.id] == nil }) else { return }
        inLine = next.info.id
        // (many phones hear of the same one together)
        get(next, after: random())
    }

    private func get(_ entry: Recorded, after delay: TimeInterval) {
        let info = entry.info, id = info.id, named = entry.named, fresh = timing.fresh
        fetching[id] = Task { [weak self, radio, clock, random] in
            if delay > 0 { try? await clock.sleep(for: .seconds(delay)) }
            // (the last of it may have been heard meanwhile)
            if !Task.isCancelled, self?.wasHeardWhole(info) == true {
                self?.fetched(id, nil)
                return
            }
            var retries = Retries()
            var sound: [ListenLine.Sound]?
            while !Task.isCancelled {
                let note = RetryNote()
                let answer = await RetryNote.$current.withValue(note) { () async -> Result<Data, HubFailure> in
                    do throws(HubFailure) { return .success(try await radio.recording(id)) } catch { return .failure(error) }
                }
                if case .success(let data) = answer { sound = ListenLine.Sound.pieces(wav: data) }
                // (busy or no answer: again, while it may still be played)
                guard case .failure(let failure) = answer,
                      let wait = retries.wait(after: failure, retryAfter: note.seconds, random: random()),
                      ContinuousClock.now - named + wait < fresh else { break }
                try? await clock.sleep(for: wait)
            }
            if !Task.isCancelled { self?.fetched(id, sound) }
        }
    }

    private func forgetFetch(_ id: String) {
        fetching.removeValue(forKey: id)?.cancel()
        if inLine == id { inLine = nil }
    }

    private func fetched(_ id: String, _ sound: [ListenLine.Sound]?) {
        forgetFetch(id)
        if let at = recordings.firstIndex(where: { $0.info.id == id }) {
            if let sound { recordings[at].sound = sound } else { recordings.remove(at: at) }
        }
        if isOn { goOn() }
        fetch()
    }

    /// The recording that may start now: an emergency's at once, another in its turn and only when nothing else is heard.
    private func nextUp() -> Int? {
        for n in recordings.indices where recordings[n].info.isEmergency && recordings[n].sound != nil {
            // (only while its own live sound is coming out, and no longer than that takes: behind any other it cuts in)
            let its = places(of: recordings[n])
            guard let now = queue.first, Self.isIn(now.piece, its[now.transmission.sid]) else { return n }
            let seconds = queue.filter { Self.isIn($0.piece, its[$0.transmission.sid]) }.reduce(0) { $0 + $1.piece.sound.seconds }
            let until = recordings[n].waitsUntil ?? ContinuousClock.now.advanced(by: .seconds(seconds + 0.5))
            recordings[n].waitsUntil = until
            if ContinuousClock.now >= until { return n }
        }
        guard !isHeld, !isGivingWay, queue.isEmpty, current.flatMap({ lines[$0] }) == nil,
              !lines.contains(where: { isReady($0.key, $0.value) }),
              let n = recordings.firstIndex(where: { !follows($0.info) }),
              recordings[n].sound != nil, !recordings[n].info.isEmergency else { return nil }
        return n
    }

    /// Whether live sound of its channel that is held back goes before it: that began before it, or is the same one.
    /// (What that sound waits for goes before it all the same: `bringFirst`.)
    private func follows(_ recording: ListenLine.Recording) -> Bool {
        guard !recording.isEmergency else { return false }
        let its = streams(of: recording)
        return lines.contains { sid, line in
            guard !line.sound.isEmpty, line.transmission.channel == recording.channel else { return false }
            let waitedFor = earlier(than: sid, line)
            guard !waitedFor.isEmpty, !waitedFor.contains(where: { $0.clip == recording.id }) else { return false }
            return its.contains(sid) || line.transmission.at <= recording.at.addingTimeInterval(Self.between)
        }
    }

    /// Puts the next recording among what is to be heard.
    private func promote() {
        while let n = nextUp() {
            if bring(n) != nil { return }
        }
    }

    /// Takes a recording from those that wait to what is to be heard. Nil: none of it is to be played.
    private func bring(_ n: Int) -> String? {
        let next = recordings.remove(at: n), info = next.info, sound = next.sound ?? []
        let length = sound.reduce(0) { $0 + $1.seconds }
        guard picked.contains(info.channel),
              info.isEmergency || isWaitedFor(info.id) || ContinuousClock.now - next.named <= timing.fresh else { return nil }
        if info.isEmergency { letGo(places(of: next)) }
        let parts = missed(of: info, length: length)
        var pieces: [Piece] = [], at: TimeInterval = 0
        for (n, one) in sound.enumerated() {
            let end = at + one.seconds
            if parts.contains(where: { at < $0.to - 0.01 && end > $0.from + 0.01 }) { pieces.append(Piece(sound: one, seq: n, at: at)) }
            at = end
        }
        // (all of it was heard)
        guard !pieces.isEmpty else {
            heardClips[info.id] = info.at
            return nil
        }
        let sid = Self.clipLine + info.id
        lines[sid] = Line(transmission: .init(sid: sid, channel: info.channel, name: info.name, at: info.at,
                                              isEmergency: info.isEmergency, isRecording: true, unit: info.unit), sound: pieces, isOver: true)
        if playedClips[info.id] == nil { playedClips[info.id] = Span(channel: info.channel, began: info.at, sent: length) }
        if info.isEmergency {
            // (as a live one: whatever else sounds stops)
            onEmergency()
            isHeld = false
            speaker.setLow(false)
        }
        return sid
    }

    /// What is still to be heard of these, given to the speaker or not.
    private func waiting(_ sids: Set<String>) -> [Piece] {
        let given = queue.filter { sids.contains($0.transmission.sid) }.map(\.piece)
        return given + lines.filter { sids.contains($0.key) }.values.flatMap(\.sound)
    }

    /// Where a recording lies in each of its live streams, in seconds from their start.
    private func places(of entry: Recorded) -> [String: ClosedRange<TimeInterval>] {
        let length = (entry.sound ?? []).reduce(0) { $0 + $1.seconds }, all = live(of: entry.info)
        var places: [String: ClosedRange<TimeInterval>] = [:]
        for sid in streams(of: entry.info) {
            guard let span = spans[sid] else { continue }
            let from = offset(of: entry.info, in: span, among: all)
            places[sid] = (from - Self.between)...(from + length + Self.between)
        }
        return places
    }

    private static func isIn(_ piece: Piece, _ place: ClosedRange<TimeInterval>?) -> Bool {
        guard let place, let at = piece.at else { return false }
        return at >= place.lowerBound && at + piece.sound.seconds <= place.upperBound
    }

    /// What is still to be heard live of a recording is left to it: it starts now. Its stream's other sound stays.
    private func letGo(_ places: [String: ClosedRange<TimeInterval>]) {
        for (sid, place) in places { lines[sid]?.sound.removeAll { Self.isIn($0, place) } }
        if let sid = current, places[sid] != nil { current = nil }
        let kept = queue.filter { !Self.isIn($0.piece, places[$0.transmission.sid]) }
        guard kept.count != queue.count else { return }
        hush()
        for entry in kept { send(entry) }
    }

    /// Whether this sound of a live transmission was played from a recording, or is about to be. In doubt it wasn't.
    private func wasPlayed(_ piece: Piece, of transmission: ListenLine.Transmission) -> Bool {
        guard let at = piece.at else { return false }
        return playedClips.contains { id, clip in
            guard clip.channel == transmission.channel else { return false }
            var its = clip
            for one in waiting([Self.clipLine + id]) { its.hear(one) }
            let there = transmission.at.addingTimeInterval(at).timeIntervalSince(clip.began)
            return its.wasHeard(Piece(sound: piece.sound, seq: piece.seq, at: there))
        }
    }

    /// Sent again over a new listen, and heard already or still to be.
    private func cameBefore(_ piece: Piece, of sid: String) -> Bool {
        guard let span = spans[sid], piece.seq < span.next else { return false }
        return span.wasHeard(piece) || queue.contains { $0.transmission.sid == sid && $0.piece.seq == piece.seq }
    }

    /// A transmission streamed again part way is named "<sid>.2", then ".3": the same one.
    private static func plain(_ sid: String) -> String {
        guard let dot = sid.lastIndex(of: "."), let again = Int(sid[sid.index(after: dot)...]), (2...99).contains(again) else { return sid }
        return String(sid[..<dot])
    }

    /// The live transmission a recording is of: its end named the recording, or they have the same id.
    private func streams(of recording: ListenLine.Recording) -> Set<String> {
        let named = spans.filter { $0.value.clips[recording.id] != nil }.map { Self.plain($0.key) }
        let ids = Set(named + [recording.id])
        return Set(spans.keys.filter { ids.contains($0) || ids.contains(Self.plain($0)) })
    }

    private func live(of recording: ListenLine.Recording) -> [Span] { streams(of: recording).compactMap { spans[$0] } }

    /// The same; or else what was live on its channel at its time. An emergency's is never taken for heard by that alone.
    private func matched(_ recording: ListenLine.Recording, length: TimeInterval) -> [Span] {
        let own = live(of: recording)
        guard own.isEmpty, !recording.isEmergency else { return own }
        // (one that became another recording isn't this one; nor is a neighbour that only touches it)
        let others = Set(spans.filter { !$0.value.clips.isEmpty }.map { Self.plain($0.key) })
        let start = recording.at, stop = start.addingTimeInterval(length), need = min(0.5, length / 2)
        var found: [Span] = []
        for (sid, span) in spans where span.channel == recording.channel && span.sent > 0 && !others.contains(Self.plain(sid)) {
            let end = min(stop, span.began.addingTimeInterval(span.sent))
            if end.timeIntervalSince(max(start, span.began)) >= need { found.append(span) }
        }
        return found
    }

    /// How far into a live stream a recording begins: as its end says, or that of the same transmission's; else by the two times.
    private func offset(of recording: ListenLine.Recording, in span: Span, among spans: [Span]) -> TimeInterval {
        if let offset = span.clips[recording.id] { return offset }
        let naming = spans.first { $0.clips[recording.id] != nil }
        let start = naming?.began.addingTimeInterval(naming?.clips[recording.id] ?? 0) ?? recording.at
        return start.timeIntervalSince(span.began)
    }

    /// What was heard of a recording, in these and by itself, in seconds from its start.
    private func heard(of recording: ListenLine.Recording, length: TimeInterval, in spans: [Span]) -> [Part] {
        var parts = playedClips[recording.id]?.parts ?? []
        for span in spans {
            let into = offset(of: recording, in: span, among: spans)
            for part in span.parts {
                let one = Part(from: max(part.from - into, 0), to: min(part.to - into, length))
                if one.to > one.from { parts.append(one) }
            }
        }
        return parts
    }

    /// What is left out between these parts, but for a little.
    private func gaps(_ heard: [Part], length: TimeInterval, isEmergency: Bool) -> [Part] {
        guard !heard.isEmpty else { return [Part(from: 0, to: length)] }
        let (small, smallRest) = isEmergency ? (Self.smallEmergency, Self.smallEmergency) : (Self.smallGap, Self.smallRest)
        var all: [Part] = [], big: [Part] = [], at: TimeInterval = 0, little: TimeInterval = 0
        func add(_ gap: Part, _ most: TimeInterval) {
            let seconds = gap.to - gap.from
            guard seconds > Self.between else { return }
            all.append(gap)
            if seconds >= most { big.append(gap) } else { little += seconds }
        }
        for part in heard.sorted(by: { $0.from < $1.from }) {
            add(Part(from: at, to: part.from), small)
            at = max(at, part.to)
        }
        add(Part(from: at, to: length), smallRest)
        return little >= Self.mostLetGo ? all : big
    }

    /// The parts of a recording to play: what wasn't heard, each from a little before it. Empty: all of it was heard.
    private func missed(of recording: ListenLine.Recording, length: TimeInterval) -> [Part] {
        let spans = matched(recording, length: length)
        var parts = heard(of: recording, length: length, in: spans)
        // (nothing of it is known here: as the hub says, but never of an emergency)
        if spans.isEmpty, !recording.isEmergency, recording.from > 0 { parts.append(Part(from: 0, to: min(recording.from, length))) }
        let left = gaps(parts, length: length, isEmergency: recording.isEmergency)
        guard let first = left.first else { return [] }
        // (an emergency's in one piece, to its end)
        if recording.isEmergency { return [Part(from: first.from - Self.lead, to: length)] }
        return left.map { Part(from: $0.from - Self.lead, to: $0.to) }
    }

    /// Heard live to its end with nothing missing: its recording isn't needed.
    private func wasHeardWhole(_ recording: ListenLine.Recording) -> Bool {
        let spans = live(of: recording)
        guard recording.length > 0, spans.contains(where: \.isOver) else { return false }
        let parts = heard(of: recording, length: recording.length, in: spans)
        return gaps(parts, length: recording.length, isEmergency: recording.isEmergency).isEmpty
    }

    /// An emergency before ours, ours before the rest, and what is live before any recording.
    private func rank(_ transmission: ListenLine.Transmission) -> Int {
        transmission.isEmergency ? 0 : transmission.place ?? (transmission.isRecording ? 3 : liveRank(transmission.channel))
    }

    private func liveRank(_ channel: String) -> Int { channels.contains { $0.isFirst && $0.id == channel } ? 1 : 2 }

    /// What ranks lower gives up its turn, and is heard afterwards from where it was.
    private func makeRoom(for rank: Int) {
        if let sid = current, let one = lines[sid], self.rank(one.transmission) > rank { current = nil }
        let back = queue.filter { self.rank($0.transmission) > rank }
        guard !back.isEmpty else { return }
        let kept = queue.filter { self.rank($0.transmission) <= rank }
        hush()
        for entry in kept { send(entry) }
        putBack(back)
    }

    /// Taken from the speaker, to be heard afterwards.
    private func putBack(_ back: [Queued]) {
        for (sid, entries) in Dictionary(grouping: back, by: \.transmission.sid) {
            var one = lines[sid] ?? Line(transmission: entries[0].transmission, isOver: true)
            one.sound.insert(contentsOf: entries.map(\.piece), at: 0)
            one.hasWaited = true
            lines[sid] = one
        }
    }

    /// One transmission at a time, each to its end: by rank, then in the order they went on the air.
    private func play() {
        settle()
        promote()
        // (what waits for a recording that isn't here stands aside)
        func ready() -> [ListenLine.Transmission] { lines.filter { isReady($0.key, $0.value) }.map(\.value.transmission) }
        if !isHeld, let best = ready().map({ rank($0) }).min() {
            makeRoom(for: best)
        }
        while !isHeld {
            if current == nil || lines[current!] == nil {
                promote()
                current = ready().filter { !(isGivingWay && rank($0) == 3) }
                    .min { (rank($0), $0.at, $0.sid) < (rank($1), $1.at, $1.sid) }?.sid
            }
            guard let sid = current, var one = lines[sid] else { return }
            if !one.sound.isEmpty { bringFirst(sid, one) }
            for piece in one.sound { give(piece, of: one.transmission, hasWaited: one.hasWaited) }
            (one.sound, one.hasWaited) = ([], false)
            lines[sid] = one
            guard one.isOver else { return }
            lines[sid] = nil
            current = nil
        }
        // (held: what ended meanwhile is gone, but for a recording)
        lines = lines.filter { !$0.value.isOver || $0.value.transmission.isRecording && !$0.value.sound.isEmpty }
    }

    /// Its turn has come: what it waited for goes first, in the order it was said.
    private func bringFirst(_ sid: String, _ line: Line) {
        let clips = Set(earlier(than: sid, line).compactMap(\.clip))
        guard !clips.isEmpty else { return }
        for id in recordings.filter({ clips.contains($0.info.id) && $0.sound != nil }).map(\.info.id) {
            guard let n = recordings.firstIndex(where: { $0.info.id == id }), let its = bring(n),
                  var one = lines.removeValue(forKey: its) else { continue }
            one.transmission.place = rank(line.transmission)
            for piece in one.sound { give(piece, of: one.transmission, hasWaited: false) }
        }
    }

    private func give(_ piece: Piece, of transmission: ListenLine.Transmission, hasWaited: Bool) {
        // (a recording is no backlog of the live radio: nothing is skipped for it)
        if transmission.isRecording { return send(Queued(transmission: transmission, piece: piece, hasWaited: false)) }
        // (what comes behind sound that waited is late with it)
        let hasWaited = hasWaited || queue.contains { $0.transmission.sid != transmission.sid || $0.hasWaited }
        // (too far behind to pass as live: what hasn't been heard goes. Never an emergency's.)
        if !transmission.isEmergency, !queue.contains(where: \.transmission.isEmergency),
           // (a recording ahead of it is no backlog either)
           queue.reduce(piece.sound.seconds, { $0 + ($1.transmission.isRecording ? 0 : $1.piece.sound.seconds) })
               > (hasWaited ? Self.longBacklog : Self.backlog) { skip() }
        send(Queued(transmission: transmission, piece: piece, hasWaited: hasWaited))
    }

    private func send(_ entry: Queued) {
        queue.append(entry)
        speaker.play(entry.piece.sound) { [weak self, turn] in self?.played(turn) }
    }

    private func skip() {
        hush()
        hasSkipped = true
        skipping?.cancel()
        skipping = Task { [weak self, timing] in
            try? await Task.sleep(for: timing.skipNote)
            if !Task.isCancelled { self?.hasSkipped = false }
        }
    }

    /// An emergency's recording is here, and waits for the last of it live.
    private var hasEmergencyToPlay: Bool { recordings.contains { $0.info.isEmergency && $0.sound != nil } }

    private func played(_ of: Int) {
        guard of == turn, !queue.isEmpty else { return }
        let done = queue.removeFirst(), one = done.transmission
        if one.isRecording {
            let id = String(one.sid.dropFirst(Self.clipLine.count))
            playedClips[id]?.hear(done.piece)
            // (only to its end: should the rest be dropped, it plays when the recording is named again)
            if waiting([one.sid]).isEmpty { heardClips[id] = one.at }
        } else {
            spans[one.sid]?.hear(done.piece)
        }
        if queue.isEmpty && !(recordings.isEmpty && awaited.isEmpty) || hasEmergencyToPlay { return goOn() }
        label()
        show()
    }

    /// A transmission as it is heard `at` so many seconds into it: with who is talking by then. The hub says who before
    /// the sound gets there, so a name is shown only once what comes out has reached it.
    private func heard(_ transmission: ListenLine.Transmission, at: TimeInterval? = nil) -> Heard {
        var heard = Heard(transmission)
        if !transmission.isRecording {
            let reached = transmission.at.addingTimeInterval((at ?? 0) + Self.between)
            heard.talker = talkers[transmission.sid]?.last { $0.at <= reached }?.unit
        }
        return heard
    }

    /// Whose sound is coming out now, not the last to arrive.
    private func label() {
        // (ours and an emergency are heard as they come: only what gave way to them runs late)
        let late = queue.first.map { rank($0.transmission) == 2 && !$0.transmission.isRecording } == true ? queue.reduce(0) { $0 + $1.piece.sound.seconds } : 0
        behind = late > Self.backlog ? Int(late / 5) * 5 : nil
        if let next = queue.first {
            spoken = next.transmission.sid
            speaking = heard(next.transmission, at: next.piece.at)
        } else if spoken == nil || current != spoken || lines[spoken!] == nil {
            speaking = nil
        }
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
                    let kept = try await radio.keep(id)
                    guard !Task.isCancelled else { return }
                    // (lapsed, or the hub restarted: a new one)
                    guard let kept else {
                        self?.connect()
                        return
                    }
                    self?.kept(kept)
                } catch {
                    // (else it is tried again next time: the lease allows two misses)
                    if error == .signInNeeded { self?.stop(because: .signedOut) }
                }
            }
        }
    }

    /// Nothing more of these channels: what sounds is hushed, what waits is forgotten.
    private func drop(_ channels: Set<String>) {
        for entry in recordings where channels.contains(entry.info.channel) { forgetFetch(entry.info.id) }
        recordings.removeAll { channels.contains($0.info.channel) }
        giveUpOn { channels.contains($0.channel) }
        lines = lines.filter { !channels.contains($0.value.transmission.channel) }
        let kept = queue.filter { !channels.contains($0.transmission.channel) }
        if kept.count != queue.count {
            hush()
            for entry in kept { send(entry) }
        }
        if current.flatMap({ lines[$0] }) == nil { current = nil }
        if queue.isEmpty { (speaking, spoken) = (nil, nil) }
        fetch()
        goOn()
    }

    /// One whose Record was turned off, or that isn't the person's any more, has gone from the list.
    private func kept(_ channels: [String]) {
        let gone = Set(asked).subtracting(channels)
        guard !gone.isSubset(of: refused) else { return }
        refused.formUnion(gone)
        drop(gone)
    }

    /// Silence must never pass for "nothing was said": when the radio can't be heard it says so, out loud too.
    public var isHeard: Bool {
        state == .on && (isLive || recordingsCanCome) && (listened.isEmpty || unheard.count < listened.count)
    }

    /// One plays, or a listened channel can send one: then nothing live is not silence.
    public var recordingsCanCome: Bool {
        speaking?.recordedAt != nil
            || playsRecordings && listened.contains { $0.hear?.isSilent != true && !refused.contains($0.id) }
    }

    /// From Listen to Stop, over every reconnect: two tones while nothing can be heard, an end to that after a while,
    /// and an end to the listening itself.
    private func watch() {
        watching?.cancel()
        watching = Task { [weak self, timing] in
            let began = ContinuousClock.now
            var last = began, unheard = Duration.zero, steady = Duration.zero, next = timing.warnAfter, looked = began
            while !Task.isCancelled {
                try? await Task.sleep(for: timing.tick)
                guard !Task.isCancelled, let self else { return }
                // (a long gap is the app having been asleep, which is no time spent listening to nothing)
                let now = ContinuousClock.now, passed = min(now - last, timing.tick * 10)
                last = now
                if self.isBack { (unheard, steady, next, self.isBack) = (.zero, .zero, timing.warnAfter, false) }
                if now - began >= timing.longest { return self.stop(because: .tooLong) }
                // (also when no line comes any more to show that one is over)
                if self.giveUp() || self.hasEmergencyToPlay { self.goOn() }
                // (a receiver can go, or come, while nobody looks at the list)
                if now - looked >= timing.relook {
                    looked = now
                    Task { await self.look() }
                }
                if self.isHeard {
                    // (a line that comes and goes is not heard: only a while of it starts the count again)
                    steady += passed
                    if steady >= timing.steady { (unheard, next) = (.zero, timing.warnAfter) }
                } else {
                    (unheard, steady) = (unheard + passed, .zero)
                    if unheard >= timing.giveUp { return self.stop(because: .unheard) }
                    // (never over a recording, nor over whatever has the phone)
                    if unheard >= next, self.state != .interrupted, !self.isHeld {
                        self.speaker.warn()
                        next = unheard + timing.warnEvery
                    }
                }
            }
        }
    }

    private func show() {
        guard isOn else { return }
        let names = listened.map(\.name).joined(separator: ", ")
        let missing = unheard.map(\.name).joined(separator: ", ")
        func say(_ title: String, _ detail: String) { speaker.show(title, detail, isLive: true) }
        switch state {
        case .on where speaking?.recordedAt != nil:
            let time = speaking!.recordedAt!.formatted(date: .omitted, time: .shortened)
            speaker.show(speaking!.title, "Recorded \(time)", isLive: false)
        case .on where !isLive && !recordingsCanCome: say("Live radio unavailable", names)
        case .on where !isHeard: say("Not hearing the radio", "Not live: \(missing)")
        case .on:
            let detail = hasSkipped ? "Skipped ahead" : behind.map { "\($0) s behind" } ?? (!missing.isEmpty ? "Not heard: \(missing)" : speaking != nil ? "Live" : isLive ? names : "Recordings only")
            say(speaking?.title ?? "Listening", detail)
        case .lost: say("No connection", "Trying again")
        case .full: say("Too many listening", "Trying again")
        case .interrupted: say("Paused", names)
        case .connecting: say("Connecting", names)
        case .off: break
        }
    }
}

private extension Listener.Heard {
    init(_ transmission: ListenLine.Transmission) {
        self.init(channel: transmission.channel, name: transmission.name, isEmergency: transmission.isEmergency,
                  recordedAt: transmission.isRecording ? transmission.at : nil, talker: transmission.unit)
    }
}

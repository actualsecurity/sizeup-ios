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

    public struct Heard: Equatable, Sendable {
        public let channel, name: String
        public let isEmergency: Bool
        /// Nil: live. Else when what is played back was said.
        public var recordedAt: Date? = nil
    }

    private struct Recorded {
        let info: ListenLine.Recording
        /// When the phone heard of it: the hub names only fresh ones, and its clock and the station's may differ.
        let named = ContinuousClock.now
        var sound: [ListenLine.Sound]? = nil
    }

    /// The air time of a transmission that was heard live.
    private struct Span {
        let channel: String
        let began: Date
        var until: Date
    }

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
        let transmission: ListenLine.Transmission
        var next = 0
        /// Not yet given to the speaker.
        var sound: [ListenLine.Sound] = []
        var isOver = false
        var lastHeard = ContinuousClock.now
        /// Some of the sound arrived while another had the turn.
        var hasWaited = false
    }

    private struct Queued {
        let transmission: ListenLine.Transmission
        let sound: ListenLine.Sound
        /// It waited behind another: it is late for that reason, and is heard all the same.
        let hasWaited: Bool
    }

    @ObservationIgnored private var lines: [String: Line] = [:]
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
    /// What was heard, by both ways, so nothing is played twice over a new listen.
    @ObservationIgnored private var spans: [String: Span] = [:]
    @ObservationIgnored private var heardClips: [String: Date] = [:]
    /// The air time played from recordings: not played again should it come live.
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
        (spans, heardClips, playedClips, lastLine) = ([:], [:], [:], nil)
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
            hush()
            for sid in lines.keys { lines[sid]?.sound = [] }
            speaking = nil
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

    private func path(isUp: Bool) {
        guard isOn, state != .interrupted else { return }
        // (the old connection may be a dead one, and say nothing for a while yet)
        if isUp { return connect() }
        disconnect(ending: false)
        state = .lost
        speaking = nil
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
            // (of a lost connection's transmissions, only those named again go on)
            for sid in lines.keys { lines[sid]?.isOver = true }
        case .stream(let transmission):
            if lines[transmission.sid] == nil { lines[transmission.sid] = Line(transmission: transmission) }
            lines[transmission.sid]?.isOver = false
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
                    speaking = Heard(transmission)
                }
            }
        case .audio(let sid, let seq, let sound):
            guard var one = lines[sid], seq >= one.next else { return }
            one.next = seq + 1
            one.lastHeard = .now
            if !isHeld, !wasPlayed(one.transmission.channel, at: one.transmission.at.addingTimeInterval(Double(seq) / 4)) {
                one.sound.append(sound)
                if current != nil, current != sid { one.hasWaited = true }
            }
            lines[sid] = one
        case .end(let sid):
            lines[sid]?.isOver = true
        case .recording(let recording): add(recording)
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
              lines.values.contains(where: { !$0.sound.isEmpty }) || !recordings.isEmpty else { return false }
        lines[sid] = nil
        current = nil
        return true
    }

    private static let clipLine = "recording:"

    /// A recording to play, unless it was heard or already waits.
    private func add(_ recording: ListenLine.Recording) {
        let sid = Self.clipLine + recording.id
        let old = Date().addingTimeInterval(offset - 300)
        heardClips = heardClips.filter { $0.value > old }
        spans = spans.filter { $0.value.until > old }
        playedClips = playedClips.filter { $0.value.until > old }
        guard picked.contains(recording.channel), heardClips[recording.id] == nil,
              !recordings.contains(where: { $0.info.id == recording.id }),
              lines[sid] == nil, !queue.contains(where: { $0.transmission.sid == sid }) else { return }
        // (an emergency's goes before the others that wait)
        let at = recording.isEmergency ? recordings.firstIndex { !$0.info.isEmergency } ?? recordings.count : recordings.count
        recordings.insert(Recorded(info: recording), at: at)
        if recordings.count > Self.mostWaiting, let oldest = recordings.firstIndex(where: { !$0.info.isEmergency }) {
            forgetFetch(recordings[oldest].info.id)
            recordings.remove(at: oldest)
        }
        fetch()
    }

    /// One at a time, in the order they will be played; an emergency's at once, beside whatever is on its way.
    private func fetch() {
        for entry in recordings where entry.info.isEmergency && entry.sound == nil && fetching[entry.info.id] == nil {
            get(entry, after: 0)
        }
        guard inLine == nil,
              let next = recordings.first(where: { $0.sound == nil && fetching[$0.info.id] == nil }) else { return }
        inLine = next.info.id
        // (many phones hear of the same one together)
        get(next, after: random())
    }

    private func get(_ entry: Recorded, after delay: TimeInterval) {
        let id = entry.info.id, named = entry.named, fresh = timing.fresh
        fetching[id] = Task { [weak self, radio, clock, random] in
            if delay > 0 { try? await clock.sleep(for: .seconds(delay)) }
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

    /// Puts the next recording among what is to be heard: an emergency's at once, another only when nothing else is.
    private func promote() {
        while let next = recordings.first, var sound = next.sound, next.info.isEmergency || !isHeld {
            let info = next.info
            let isIdle = queue.isEmpty && current.flatMap({ lines[$0] }) == nil && !lines.values.contains { !$0.sound.isEmpty }
            guard info.isEmergency || isIdle && !isGivingWay else { return }
            recordings.removeFirst()
            let length = sound.reduce(0) { $0 + $1.seconds }
            guard picked.contains(info.channel),
                  info.isEmergency || ContinuousClock.now - next.named <= timing.fresh else { continue }
            let from = max(info.from, heard(of: info, length: length))
            if from > 0 {
                // (within a second of its end: it was heard)
                guard from < length - 1 else { continue }
                sound = Array(sound.dropFirst(Int(from * 4)))
            }
            let sid = Self.clipLine + info.id
            lines[sid] = Line(transmission: .init(sid: sid, channel: info.channel, name: info.name, at: info.at,
                                                  isEmergency: info.isEmergency, isRecording: true), sound: sound, isOver: true)
            playedClips[info.id] = Span(channel: info.channel, began: info.at, until: info.at.addingTimeInterval(length))
            if info.isEmergency {
                // (as a live one: whatever else sounds stops)
                onEmergency()
                isHeld = false
                speaker.setLow(false)
            }
            return
        }
    }

    /// Whether this moment of a live transmission (a piece is a quarter of a second) was played from its recording.
    private func wasPlayed(_ channel: String, at: Date) -> Bool {
        playedClips.values.contains { $0.channel == channel && at >= $0.began.addingTimeInterval(-0.5) && at < $0.until }
    }

    /// How far into a recording its channel was already heard live.
    private func heard(of recording: ListenLine.Recording, length: TimeInterval) -> TimeInterval {
        let start = recording.at, stop = start.addingTimeInterval(length), need = min(0.5, length / 2)
        let until = spans.values.filter {
            $0.channel == recording.channel && min(stop, $0.until).timeIntervalSince(max(start, $0.began)) >= need
        }.map(\.until).max()
        return until.map { $0.timeIntervalSince(start) } ?? 0
    }

    /// An emergency before ours, ours before the rest, and what is live before any recording.
    private func rank(_ transmission: ListenLine.Transmission) -> Int {
        transmission.isEmergency ? 0 : transmission.isRecording ? 3
            : channels.contains { $0.isFirst && $0.id == transmission.channel } ? 1 : 2
    }

    /// What ranks lower gives up its turn, and is heard afterwards from where it was.
    private func makeRoom(for rank: Int) {
        if let sid = current, let one = lines[sid], self.rank(one.transmission) > rank { current = nil }
        let back = queue.filter { self.rank($0.transmission) > rank }
        guard !back.isEmpty else { return }
        let kept = queue.filter { self.rank($0.transmission) <= rank }
        hush()
        for entry in kept { send(entry) }
        for (sid, entries) in Dictionary(grouping: back, by: \.transmission.sid) {
            var one = lines[sid] ?? Line(transmission: entries[0].transmission, isOver: true)
            one.sound.insert(contentsOf: entries.map(\.sound), at: 0)
            one.hasWaited = true
            lines[sid] = one
        }
    }

    /// One transmission at a time, each to its end: by rank, then in the order they went on the air.
    private func play() {
        promote()
        if !isHeld, let best = lines.values.filter({ !$0.sound.isEmpty }).map({ rank($0.transmission) }).min() {
            makeRoom(for: best)
        }
        while !isHeld {
            if current == nil || lines[current!] == nil {
                promote()
                current = lines.values.filter { !$0.sound.isEmpty && !(isGivingWay && rank($0.transmission) == 3) }.map(\.transmission)
                    .min { (rank($0), $0.at, $0.sid) < (rank($1), $1.at, $1.sid) }?.sid
            }
            guard let sid = current, var one = lines[sid] else { return }
            for sound in one.sound { give(sound, of: one.transmission, hasWaited: one.hasWaited) }
            (one.sound, one.hasWaited) = ([], false)
            lines[sid] = one
            guard one.isOver else { return }
            lines[sid] = nil
            current = nil
        }
        // (held: what ended meanwhile is gone)
        lines = lines.filter { !$0.value.isOver }
    }

    private func give(_ sound: ListenLine.Sound, of transmission: ListenLine.Transmission, hasWaited: Bool) {
        // (a recording is no backlog of the live radio: nothing is skipped for it)
        if transmission.isRecording { return send(Queued(transmission: transmission, sound: sound, hasWaited: false)) }
        // (what comes behind sound that waited is late with it)
        let hasWaited = hasWaited || queue.contains { $0.transmission.sid != transmission.sid || $0.hasWaited }
        // (too far behind to pass as live: what hasn't been heard goes. Never an emergency's.)
        if !transmission.isEmergency, !queue.contains(where: \.transmission.isEmergency),
           queue.reduce(sound.seconds, { $0 + $1.sound.seconds }) > (hasWaited ? Self.longBacklog : Self.backlog) { skip() }
        send(Queued(transmission: transmission, sound: sound, hasWaited: hasWaited))
    }

    private func send(_ entry: Queued) {
        queue.append(entry)
        speaker.play(entry.sound) { [weak self, turn] in self?.played(turn) }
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

    private func played(_ of: Int) {
        guard of == turn, !queue.isEmpty else { return }
        let done = queue.removeFirst(), one = done.transmission
        if one.isRecording {
            heardClips[String(one.sid.dropFirst(Self.clipLine.count))] = one.at
        } else {
            var span = spans[one.sid] ?? Span(channel: one.channel, began: one.at, until: one.at)
            span.until.addTimeInterval(done.sound.seconds)
            spans[one.sid] = span
        }
        if queue.isEmpty, !recordings.isEmpty { return goOn() }
        label()
        show()
    }

    /// Whose sound is coming out now, not the last to arrive.
    private func label() {
        // (ours and an emergency are heard as they come: only what gave way to them runs late)
        let late = queue.first.map { rank($0.transmission) == 2 } == true ? queue.reduce(0) { $0 + $1.sound.seconds } : 0
        behind = late > Self.backlog ? Int(late / 5) * 5 : nil
        if let next = queue.first {
            spoken = next.transmission.sid
            speaking = Heard(next.transmission)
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
                if self.giveUp() { self.goOn() }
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
            speaker.show(speaking!.name, "Recorded \(time)", isLive: false)
        case .on where !isLive && !recordingsCanCome: say("Live radio unavailable", names)
        case .on where !isHeard: say("Not hearing the radio", "Not live: \(missing)")
        case .on:
            let detail = hasSkipped ? "Skipped ahead" : behind.map { "\($0) s behind" } ?? (!missing.isEmpty ? "Not heard: \(missing)" : speaking != nil ? "Live" : isLive ? names : "Recordings only")
            say(speaking?.name ?? "Listening", detail)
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
                  recordedAt: transmission.isRecording ? transmission.at : nil)
    }
}

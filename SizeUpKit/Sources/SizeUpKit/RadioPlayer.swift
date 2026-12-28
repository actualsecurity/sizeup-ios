import Foundation
import Observation

/// What makes the sound. The app's plays through the phone; the tests' only remembers.
@MainActor
public protocol Speaker: AnyObject {
    /// The recording played to its end.
    var onEnd: (@MainActor () -> Void)? { get set }
    /// The phone needs the sound for something else: a call, Siri, headphones pulled out.
    var onInterrupt: (@MainActor () -> Void)? { get set }
    /// Takes the phone's sound: whatever else was playing stops until it is given back.
    func takeSound() throws
    /// Lets whatever had it before go on.
    func giveBackSound()
    func play(_ recording: Data) throws
    func pause()
    /// False when it can't go on from where it was.
    func resume() -> Bool
    /// Ends the recording, and keeps the sound: another may follow.
    func hush()
}

/// A call's radio recordings, one at a time. It plays on to the next later one, as the console does.
///
/// A recording is only ever in memory, and only while it plays.
@Observable @MainActor
public final class RadioPlayer {
    /// A recording the hub is too busy to hand out is asked for again: this many times, with this much waiting in all.
    private static let again = 3
    private static let patience = Duration.seconds(10)

    public enum Phase: Equatable, Sendable { case loading, playing, paused }
    public struct Current: Equatable, Sendable {
        public let id: RadioLine.ID
        public fileprivate(set) var phase: Phase
    }
    public enum Trouble: Equatable, Sendable { case gone, failed }

    public private(set) var current: Current?
    /// A recording sounds, or is about to.
    public var isSounding: Bool { current.map { $0.phase != .paused } ?? false }
    public private(set) var troubles: [RadioLine.ID: Trouble] = [:]
    /// The hub hands out recordings. Until it says so, no line offers one.
    public private(set) var isOffered = false

    /// The call's lines, the latest first.
    @ObservationIgnored private var lines: [RadioLine] = []
    @ObservationIgnored private var fetching: Task<Void, Never>?
    /// From the first recording until playback really ends: given back in between, music would start and be cut off.
    @ObservationIgnored private var holdsSound = false
    private let speaker: any Speaker
    private let offered: @Sendable () async throws(HubFailure) -> Bool
    private let fetch: @Sendable (RadioLine.ID) async throws(HubFailure) -> Data

    private let clock: any Clock<Duration>
    private let random: @Sendable () -> Double

    public init(speaker: any Speaker, offered: @escaping @Sendable () async throws(HubFailure) -> Bool,
                fetch: @escaping @Sendable (RadioLine.ID) async throws(HubFailure) -> Data,
                clock: any Clock<Duration> = ContinuousClock(),
                random: @escaping @Sendable () -> Double = { .random(in: 0..<1) }) {
        (self.speaker, self.offered, self.fetch, self.clock, self.random) = (speaker, offered, fetch, clock, random)
        speaker.onEnd = { [weak self] in self?.playOn() }
        speaker.onInterrupt = { [weak self] in self?.stop() }
    }

    /// Whether the hub answered. Without an answer, what was known stays.
    @discardableResult
    public func look() async -> Bool {
        guard let answer = try? await offered() else { return false }
        isOffered = answer
        if !answer { stop() }
        return true
    }

    /// The button on a line: play, pause, or go on.
    public func tap(_ id: RadioLine.ID, in lines: [RadioLine]) {
        self.lines = lines
        guard let current, current.id == id else { return start(id) }
        switch current.phase {
        case .loading: stop()
        case .playing:
            speaker.pause()
            self.current?.phase = .paused
        case .paused:
            if (try? takeSound()) != nil, speaker.resume() { self.current?.phase = .playing } else { start(id) }
        }
    }

    /// More was said while one was playing: it is played on to as well. (Lines of another screen, under the one it
    /// plays on, change nothing.)
    public func update(_ lines: [RadioLine]) {
        if let current, !lines.contains(where: { $0.id == current.id }) { return }
        self.lines = lines
    }

    public func stop() {
        fetching?.cancel()
        fetching = nil
        current = nil
        speaker.hush()
        if holdsSound {
            holdsSound = false
            speaker.giveBackSound()
        }
    }

    private func takeSound() throws {
        try speaker.takeSound()
        holdsSound = true
    }

    /// Signed out: nothing of it stays.
    public func forget() {
        stop()
        (lines, troubles, isOffered) = ([], [:], false)
    }

    private func playOn() {
        guard let current, current.phase != .loading else { return }
        playOn(after: current.id)
    }

    private func playOn(after id: RadioLine.ID) {
        let later = lines.prefix { $0.id != id }
        guard later.count < lines.count, let next = later.reversed().first(where: { $0.hasAudio && troubles[$0.id] != .gone }) else { return stop() }
        start(next.id)
    }

    private func start(_ id: RadioLine.ID) {
        fetching?.cancel()
        // (whatever still sounds, before the wait for the next)
        speaker.hush()
        troubles[id] = nil
        current = Current(id: id, phase: .loading)
        // (stopping, or another one tapped, cancels it: also in a wait to ask again)
        fetching = Task { [weak self, fetch, clock, random] in
            var retries = Retries(), tries = 0, waited = Duration.zero
            while !Task.isCancelled {
                let note = RetryNote()
                let answer = await RetryNote.$current.withValue(note) { () async -> Result<Data, HubFailure> in
                    do throws(HubFailure) { return .success(try await fetch(id)) } catch { return .failure(error) }
                }
                // (stopped, or another one tapped, while it was on its way)
                guard !Task.isCancelled else { return }
                // (the line goes on saying that it is loading)
                if case .failure(.busy) = answer, tries < Self.again,
                   let wait = retries.wait(after: .busy, retryAfter: note.seconds, random: random()), waited + wait <= Self.patience {
                    (tries, waited) = (tries + 1, waited + wait)
                    try? await clock.sleep(for: wait)
                } else {
                    self?.arrived(answer, for: id)
                    return
                }
            }
        }
    }

    private func arrived(_ answer: Result<Data, HubFailure>, for id: RadioLine.ID) {
        guard current?.id == id else { return }
        do {
            let recording = try answer.get()
            try takeSound()
            try speaker.play(recording)
            current?.phase = .playing
        } catch HubFailure.notServed {
            troubles[id] = .gone
            playOn(after: id)
        } catch {
            troubles[id] = .failed
            stop()
        }
    }
}

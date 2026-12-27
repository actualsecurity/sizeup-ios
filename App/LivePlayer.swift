import AVFoundation
import MediaPlayer
import Network
import SizeUpKit
import UIKit
import UserNotifications

/// Plays the live radio, with the ringer switched off and the screen locked too: the person asked for it.
///
/// The engine runs from Listen to Stop, also while nothing is said: that is what keeps the app going in the background.
@MainActor
final class LivePlayer: LiveSpeaker {
    var onInterrupted, onResumable, onOutputLost, onStopAsked, onFailed: (@MainActor () -> Void)?
    var onPath: (@MainActor (Bool) -> Void)?
    /// Made at the first Listen, not at every start of the app.
    private var engine: AVAudioEngine?
    private var node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
    private var isOn = false, isWatched = false
    /// Counts the beginnings: an end still sounding its tones leaves a newer one alone.
    private var turn = 0
    private var retrying: Task<Void, Never>?
    /// Sound that came while the engine was down, played once it is up again.
    private var waiting: [(samples: [Float], done: @MainActor () -> Void)] = []
    private var path: NWPathMonitor?
    private var network: String?
    nonisolated static let notice = "listen"

    func begin() throws {
        watchTheSystem()
        try PhoneSound.take(.live)
        turn += 1
        retrying?.cancel()
        retrying = nil
        do { try start() } catch {
            PhoneSound.giveBack(.live)
            throw error
        }
        isOn = true
        follow()
    }

    private func start() throws {
        if engine == nil {
            let new = AVAudioEngine()
            node = AVAudioPlayerNode()
            new.attach(node)
            new.connect(node, to: new.mainMixerNode, format: format)
            engine = new
        }
        if engine?.isRunning == false { try engine?.start() }
        node.play()
    }

    func end(isToned: Bool) {
        isOn = false
        waiting = []
        retrying?.cancel()
        retrying = nil
        path?.cancel()
        (path, network) = (nil, nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        let ending = turn
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self, turn == ending, !isOn else { return }
            node.stop()
            engine?.stop()
            PhoneSound.giveBack(.live)
        }
        guard isToned, engine?.isRunning == true else { return finish() }
        node.stop()
        node.volume = 1
        node.play()
        schedule(Self.tones) { finish() }
    }

    /// Once, the first time.
    private func watchTheSystem() {
        guard !isWatched else { return }
        isWatched = true
        let center = NotificationCenter.default
        _ = center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                if began { self?.onInterrupted?() } else if options.contains(.shouldResume) { self?.onResumable?() }
            }
        }
        _ = center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let lost = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            MainActor.assumeIsolated { if lost, self?.isOn == true { self?.onOutputLost?() } }
        }
        // (another output, another rate: the engine stops by itself)
        _ = center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.run() }
        }
        // (the system's sound was started over: nothing made before works any more)
        _ = center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.startOver()
            }
        }
        let remote = MPRemoteCommandCenter.shared()
        for command in [remote.pauseCommand, remote.stopCommand, remote.togglePlayPauseCommand] {
            command.addTarget { [weak self] _ in
                MainActor.assumeIsolated { self?.onStopAsked?() }
                return .success
            }
        }
    }

    private func startOver() {
        engine = nil
        guard isOn else { return }
        do {
            try PhoneSound.take(.live)
            try start()
        } catch { tryAgain() }
    }

    /// A new network is told at once: the connection over the old one says nothing for a while yet.
    private func follow() {
        path?.cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let now = path.status == .satisfied ? path.availableInterfaces.first?.name ?? "up" : ""
            Task { @MainActor in
                guard let self, self.isOn, self.network != now else { return }
                let isFirst = self.network == nil
                self.network = now
                // (the first word is what there already was)
                if !isFirst || now.isEmpty { self.onPath?(!now.isEmpty) }
            }
        }
        monitor.start(queue: .global(qos: .utility))
        path = monitor
    }

    private func run() {
        guard isOn, engine?.isRunning != true else { return }
        do { try start() } catch { tryAgain() }
    }

    /// The system may be busy with the sound for a moment (a call coming in): a few goes before it is given up.
    private func tryAgain() {
        guard retrying == nil else { return }
        retrying = Task { [weak self] in
            for _ in 0..<5 {
                try? await Task.sleep(for: .seconds(2))
                guard let self, isOn, !Task.isCancelled else { break }
                if (try? PhoneSound.take(.live)) != nil, (try? start()) != nil {
                    retrying = nil
                    flush()
                    return
                }
            }
            guard !Task.isCancelled, let self, isOn else { return }
            retrying = nil
            onFailed?()
        }
    }

    func play(_ sound: ListenLine.Sound, done: @escaping @MainActor () -> Void) {
        run()
        schedule(sound.samples, done: done)
    }

    func hush() {
        waiting = []
        node.stop()
        if isOn, engine?.isRunning == true { node.play() }
    }

    func setLow(_ isLow: Bool) { node.volume = isLow ? 0.25 : 1 }

    func warn() {
        run()
        schedule(Self.tones) {}
    }

    /// Two short falling tones.
    private static let tones: [Float] = {
        let tone = { (pitch: Float) in (0..<1200).map { sin(2 * .pi * pitch * Float($0) / 8000) * 0.3 } }
        return tone(660) + [Float](repeating: 0, count: 400) + tone(440)
    }()

    private func flush() {
        let held = waiting
        waiting = []
        for one in held { schedule(one.samples, done: one.done) }
    }

    private func schedule(_ samples: [Float], done: @escaping @MainActor () -> Void) {
        // (held while it is being started again, not counted as heard)
        if engine?.isRunning != true, retrying != nil { return waiting.append((samples, done)) }
        if engine?.isRunning == true, !waiting.isEmpty { flush() }
        guard engine?.isRunning == true, !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return done() }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in Task { @MainActor in done() } }
    }

    /// The channel, and whether it is live. Nothing that was said, and no address: it is on the lock screen.
    func show(_ title: String, _ detail: String, isLive: Bool) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title, MPMediaItemPropertyArtist: detail,
            MPNowPlayingInfoPropertyIsLiveStream: isLive, MPNowPlayingInfoPropertyPlaybackRate: 1.0,
        ]
    }

    /// On screen the app says it itself.
    func tell(_ title: String, _ body: String, after seconds: TimeInterval) {
        if seconds == 0, UIApplication.shared.applicationState == .active { return }
        let content = UNMutableNotificationContent()
        (content.title, content.body) = (title, body)
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let trigger = seconds > 0 ? UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false) : nil
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.notice, content: content, trigger: trigger))
    }

    func untell() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.notice])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notice])
    }
}

#if DEBUG
/// For the screen tests: the Simulator plays through this Mac, and a test makes no sound.
@MainActor
private final class NoPlayer: LiveSpeaker {
    var onInterrupted, onResumable, onOutputLost, onStopAsked, onFailed: (@MainActor () -> Void)?
    var onPath: (@MainActor (Bool) -> Void)?
    func begin() {}
    func end(isToned _: Bool) {}
    /// What is still "playing": one sound after another, each as long as it is.
    private var last: Task<Void, Never>?
    func play(_ sound: ListenLine.Sound, done: @escaping @MainActor () -> Void) {
        last = Task { [before = last] in
            await before?.value
            try? await Task.sleep(for: .seconds(sound.seconds))
            done()
        }
    }
    func hush() { last = nil }
    func setLow(_: Bool) {}
    func warn() {}
    func show(_: String, _: String, isLive _: Bool) {}
    func tell(_: String, _: String, after _: TimeInterval) {}
    func untell() {}
}
#endif

extension Listener {
    /// The phone's own.
    convenience init(hub: HubClient?) {
        #if DEBUG
        let speaker: any LiveSpeaker = ProcessInfo.processInfo.environment["SIZEUP_SILENT"] == nil ? LivePlayer() : NoPlayer()
        #else
        let speaker: any LiveSpeaker = LivePlayer()
        #endif
        self.init(radio: hub ?? NoRadio() as any LiveRadio, speaker: speaker)
    }
}

/// Without a hub there is nothing to listen to.
private struct NoRadio: LiveRadio {
    func listeningServed() async throws(HubFailure) -> Bool { false }
    func liveChannels() async throws(HubFailure) -> [LiveChannel] { [] }
    func listen(to _: [String], first _: [String], have _: [String], since _: Date?) -> AsyncThrowingStream<ListenLine, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func recording(_: String) async throws(HubFailure) -> Data { throw .notServed }
    func keep(_: String) async throws(HubFailure) -> [String]? { nil }
    func end(_: String) async {}
}

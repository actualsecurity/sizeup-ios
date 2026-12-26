import AVFoundation
import MediaPlayer
import SizeUpKit

/// Plays the live radio, with the ringer switched off and the screen locked too: the person asked for it.
///
/// The engine runs from Listen to Stop, also while nothing is said: that is what keeps the app going in the background.
@MainActor
final class LivePlayer: LiveSpeaker {
    var onInterrupted, onResumable, onOutputLost, onStopAsked: (@MainActor () -> Void)?
    private let engine = AVAudioEngine(), node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
    private var isOn = false, isWired = false

    init() {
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
        _ = center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.run() }
        }
        let remote = MPRemoteCommandCenter.shared()
        for command in [remote.pauseCommand, remote.stopCommand, remote.togglePlayPauseCommand] {
            command.addTarget { [weak self] _ in
                MainActor.assumeIsolated { self?.onStopAsked?() }
                return .success
            }
        }
    }

    func begin() throws {
        try PhoneSound.take(.live)
        if !isWired {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            isWired = true
        }
        do { try engine.start() } catch {
            PhoneSound.giveBack(.live)
            throw error
        }
        node.play()
        isOn = true
    }

    func end() {
        isOn = false
        node.stop()
        engine.stop()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        PhoneSound.giveBack(.live)
    }

    private func run() {
        guard isOn, !engine.isRunning, (try? engine.start()) != nil else { return }
        node.play()
    }

    func play(_ sound: ListenLine.Sound) { schedule(sound.samples) }

    func hush() {
        node.stop()
        if isOn, engine.isRunning { node.play() }
    }

    func setLow(_ isLow: Bool) { node.volume = isLow ? 0.25 : 1 }

    /// Two short falling tones.
    func warn() {
        let tone = { (pitch: Float) in (0..<1200).map { sin(2 * .pi * pitch * Float($0) / 8000) * 0.3 } }
        schedule(tone(660) + [Float](repeating: 0, count: 400) + tone(440))
    }

    private func schedule(_ samples: [Float]) {
        run()
        guard isOn, engine.isRunning, !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        node.scheduleBuffer(buffer, completionHandler: nil)
    }

    /// The channel and that it is live. Nothing that was said, and no address: it is on the lock screen.
    func show(_ title: String, _ detail: String) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title, MPMediaItemPropertyArtist: detail,
            MPNowPlayingInfoPropertyIsLiveStream: true, MPNowPlayingInfoPropertyPlaybackRate: 1.0,
        ]
    }
}

#if DEBUG
/// For the screen tests: the Simulator plays through this Mac, and a test makes no sound.
@MainActor
private final class NoPlayer: LiveSpeaker {
    var onInterrupted, onResumable, onOutputLost, onStopAsked: (@MainActor () -> Void)?
    func begin() {}
    func end() {}
    func play(_: ListenLine.Sound) {}
    func hush() {}
    func setLow(_: Bool) {}
    func warn() {}
    func show(_: String, _: String) {}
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
    func listen(to _: [String], first _: [String], have _: [String]) -> AsyncThrowingStream<ListenLine, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func keep(_: String) async throws(HubFailure) -> Bool { false }
    func end(_: String) async {}
}

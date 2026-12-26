import AVFoundation
import SizeUpKit

/// Plays a recording through the phone or the car, with the ringer switched off too: the person asked for it.
@MainActor
final class ClipSpeaker: NSObject, Speaker, AVAudioPlayerDelegate {
    var onEnd: (@MainActor () -> Void)?
    var onInterrupt: (@MainActor () -> Void)?
    private var player: AVAudioPlayer?
    private let session = AVAudioSession.sharedInstance()

    override init() {
        super.init()
        let center = NotificationCenter.default
        _ = center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            MainActor.assumeIsolated { if began { self?.interrupt() } }
        }
        // (headphones or the car gone: the radio must not start up out loud)
        _ = center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let lost = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            MainActor.assumeIsolated { if lost { self?.interrupt() } }
        }
    }

    func takeSound() throws {
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
    }

    func giveBackSound() { try? session.setActive(false, options: .notifyOthersOnDeactivation) }

    func play(_ recording: Data) throws {
        let player = try AVAudioPlayer(data: recording)
        player.delegate = self
        guard player.play() else { throw HubFailure.unexpected }
        self.player = player
    }

    func pause() { player?.pause() }

    func resume() -> Bool { player?.play() == true }

    func hush() {
        player?.stop()
        player = nil
    }

    /// Also with nothing sounding: the next recording may be on its way.
    private func interrupt() { onInterrupt?() }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully _: Bool) { over(ObjectIdentifier(player)) }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error _: (any Error)?) { over(ObjectIdentifier(player)) }

    private nonisolated func over(_ which: ObjectIdentifier) {
        Task { @MainActor in if self.player.map(ObjectIdentifier.init) == which { self.onEnd?() } }
    }
}

extension RadioPlayer {
    /// The phone's own. Without a hub, no line offers a recording.
    convenience init(hub: HubClient?) {
        self.init(speaker: ClipSpeaker(),
                  offered: { () async throws(HubFailure) -> Bool in
                      guard let hub else { return false }
                      return try await hub.servesRecordings()
                  },
                  fetch: { (id) async throws(HubFailure) -> Data in
                      guard let hub else { throw .signInNeeded }
                      return try await hub.recording(id)
                  })
    }
}

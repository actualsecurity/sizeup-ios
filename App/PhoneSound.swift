import AVFoundation

/// The phone's sound, shared by the recordings and the live radio: given back only when neither uses it.
@MainActor
enum PhoneSound {
    enum User { case recording, live }
    private static var users: Set<User> = []

    static func take(_ user: User) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
        users.insert(user)
    }

    static func giveBack(_ user: User) {
        guard users.remove(user) != nil, users.isEmpty else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

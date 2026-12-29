import Foundation
import Testing
@testable import SizeUpKit

/// Every wait a hundred times shorter.
private struct Quick: Clock {
    struct Instant: InstantProtocol {
        let real: ContinuousClock.Instant
        func advanced(by duration: Duration) -> Instant { Instant(real: real.advanced(by: duration / 100)) }
        func duration(to other: Instant) -> Duration { real.duration(to: other.real) * 100 }
        static func < (a: Instant, b: Instant) -> Bool { a.real < b.real }
    }
    var now: Instant { Instant(real: .now) }
    var minimumResolution: Duration { .zero }
    func sleep(until deadline: Instant, tolerance _: Duration?) async throws { try await ContinuousClock().sleep(until: deadline.real) }
}

private extension Listener.Timing {
    static let quick = Listener.Timing(tick: .milliseconds(5), warnAfter: .milliseconds(50), warnEvery: .milliseconds(300),
                                       steady: .milliseconds(100), giveUp: .seconds(60), longest: .seconds(60))
}

/// Makes no sound: it writes down what it was told.
@MainActor private final class Silent: LiveSpeaker {
    var onInterrupted, onResumable, onOutputLost, onStopAsked, onFailed: (@MainActor () -> Void)?
    var onPath: (@MainActor (Bool) -> Void)?
    /// False: nothing is heard to its end until the test says so.
    var isPrompt = true
    var unheard: [@MainActor () -> Void] = [], told: [String] = []
    func tell(_ title: String, _ body: String, after seconds: TimeInterval) { told.append("\(title) | \(body) | \(Int(seconds))") }
    func untell() { told.append("untell") }
    func finishOne() { if !unheard.isEmpty { unheard.removeFirst()() } }
    var did: [String] = [], shown: [String] = [], cannot = false
    func begin() throws {
        if cannot { throw CocoaError(.featureUnsupported) }
        did.append("begin")
    }
    func end(isToned: Bool) { did.append(isToned ? "end toned" : "end") }
    func play(_ sound: ListenLine.Sound, done: @escaping @MainActor () -> Void) {
        did.append("play \(sound.samples.count)")
        if let first = sound.samples.first, first != 0 { numbers.append(Int((first * 32768).rounded()) - 1) }
        if isPrompt {
            Task {
                done()
                self.finished += 1
            }
        } else {
            unheard.append(done)
        }
    }
    /// How many were heard to their end by themselves, and which quarter seconds of a `numbered` recording were played.
    var finished = 0, numbers: [Int] = []
    func hush() { did.append("hush") }
    func setLow(_ isLow: Bool) { did.append(isLow ? "low" : "full") }
    func warn() { did.append("warn") }
    var shownLive: [Bool] = []
    func show(_ title: String, _ detail: String, isLive: Bool) {
        shown.append("\(title) | \(detail)")
        shownLive.append(isLive)
    }
    /// The sizes of what has been played: each test's sounds differ in length.
    var played: [Int] { did.compactMap { $0.hasPrefix("play ") ? Int($0.dropFirst(5)) : nil } }
}

@MainActor private final class Line: LiveRadio {
    var offered = true, count = 2
    var asked: [(channels: [String], first: [String], have: [String])] = []
    var ended: [String] = [], kept = 0, isKept = true
    var out: AsyncThrowingStream<ListenLine, any Error>.Continuation?

    var isUp = true, givesChannels = true

    func listeningServed() async throws(HubFailure) -> Bool {
        guard isUp else { throw .unreachable }
        return offered
    }
    func liveChannels() async throws(HubFailure) -> [LiveChannel] {
        guard givesChannels else { throw .busy }
        return [LiveChannel(id: "a", name: "Example Fire", group: "Ours", isOurs: true, isFirst: true, hear: hears["a"]),
         LiveChannel(id: "b", name: "Example Police", group: "Town", isOurs: false, isFirst: false, hear: hears["b"])]
            + (2..<max(count, 2)).map { LiveChannel(id: "c\($0)", name: "Example \($0)", group: "Town", isOurs: false, isFirst: false) }
    }
    var since: [Date?] = []
    var clips: [String: Data] = [:]
    var fetched: [String] = []
    var hears: [String: LiveChannel.Hear] = [:]
    /// How the next fetches of a recording fail, and those that never arrive.
    var fails: [String: [HubFailure]] = [:], slow: Set<String> = []
    func recording(_ id: String) async throws(HubFailure) -> Data {
        fetched.append(id)
        if slow.contains(id) {
            try? await Task.sleep(for: .seconds(30))
            throw .unreachable
        }
        if let failure = fails[id]?.first {
            fails[id]?.removeFirst()
            throw failure
        }
        guard let clip = clips[id] else { throw .notServed }
        return clip
    }
    nonisolated func listen(to channels: [String], first: [String], have: [String],
                            since: Date?) -> AsyncThrowingStream<ListenLine, any Error> {
        MainActor.assumeIsolated {
            asked.append((channels, first, have))
            self.since.append(since)
            let (stream, out) = AsyncThrowingStream<ListenLine, any Error>.makeStream()
            self.out = out
            return stream
        }
    }
    var channelsKept = ["a", "b"]
    func keep(_: String) async throws(HubFailure) -> [String]? {
        kept += 1
        defer { isKept = true }
        return isKept ? channelsKept : nil
    }
    func end(_ listen: String) async { ended.append(listen) }

    func say(_ lines: ListenLine...) { sayAll(lines) }
    func sayAll(_ lines: [ListenLine]) { lines.forEach { out?.yield($0) } }
    func open(_ id: String = "one") {
        say(.opened(.init(id: id, keepEvery: 4, isLive: true, channels: ["a", "b"], refused: [], waiting: [])))
    }
}

private func talk(_ sid: String, _ channel: String, at: Double = 100, emergency: Bool = false) -> ListenLine {
    .stream(.init(sid: sid, channel: channel, name: channel == "a" ? "Example Fire" : "Example Police",
                  at: Date(timeIntervalSince1970: at), isEmergency: emergency))
}

/// Silence of so many samples.
private func sound(_ sid: String, _ seq: Int, _ count: Int, at: Date? = nil) -> ListenLine {
    .audio(sid: sid, seq: seq, sound: .init(muLaw: Data(repeating: 0xFF, count: count)), at: at)
}

@MainActor private func until(_ done: () -> Bool, at: SourceLocation = #_sourceLocation) async {
    for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    #expect(done(), sourceLocation: at)
}

/// Listen is tapped, and nothing has answered it.
@MainActor private func started(_ picked: [String] = ["a", "b"], timing: Listener.Timing = .quick,
                               hears: [String: LiveChannel.Hear] = [:],
                               store: UserDefaults = UserDefaults(suiteName: UUID().uuidString)!) async -> (Listener, Line, Silent) {
    let (line, speaker) = (Line(), Silent())
    line.hears = hears
    let listener = Listener(radio: line, speaker: speaker, store: store, clock: Quick(), random: { 0 }, timing: timing)
    await listener.look()
    picked.forEach { listener.pick($0, true) }
    listener.start()
    return (listener, line, speaker)
}

@MainActor private func listening(_ picked: [String] = ["a", "b"], timing: Listener.Timing = .quick,
                                 hears: [String: LiveChannel.Hear] = [:],
                                 store: UserDefaults = UserDefaults(suiteName: UUID().uuidString)!) async -> (Listener, Line, Silent) {
    let (listener, line, speaker) = await started(picked, timing: timing, hears: hears, store: store)
    await until { line.asked.count == 1 }
    line.open()
    await until { listener.state == .on }
    return (listener, line, speaker)
}

@Test func aLineIsReadAndAnUnknownOneIsNothing() {
    #expect(ListenLine("") == nil)
    #expect(ListenLine(#"{"type":"something new"}"#) == nil)
    #expect(ListenLine(#"{"type":"close","reason":"handover"}"#) == .close(reason: "handover"))
    #expect(ListenLine(#"{"type":"status","live_available":false,"waiting":["a"]}"#) == .status(isLive: false, waiting: ["a"]))
    let audio = ListenLine(#"{"type":"audio","sid":"s","seq":2,"t0":1,"ms":1,"codec":"mulaw8k","data":"//8="}"#)
    #expect(audio == .audio(sid: "s", seq: 2, sound: .init(muLaw: Data([0xFF, 0xFF])), at: Date(timeIntervalSince1970: 1)))
    let end = ListenLine(#"{"type":"end","sid":"s","outcome":"clip","clips":[{"id":"c-1","offset_s":-0.3,"dur_s":4}]}"#)
    #expect(end == .end(sid: "s", clips: ["c-1": -0.3]))
    #expect(ListenLine(#"{"type":"end","sid":"s","outcome":"lost","clips":[]}"#) == .end(sid: "s"))
}

@Test func muLawAndPCMAreRead() {
    // (G.711's zero, its loudest each way)
    // (typed, and worked out before: inside the macro the compiler gave up on it on a slower Mac)
    let loudest: Float = 32124.0 / 32768
    let expected: [Float] = [0, loudest, -loudest]
    #expect(ListenLine.Sound(muLaw: Data([0xFF, 0x80, 0x00])).samples == expected)
    #expect(ListenLine.Sound(pcm16: Data([0x00, 0x40, 0x00, 0xC0, 0x07])).samples == [0.5, -0.5])
}

@Test @MainActor func nothingIsOfferedUntilTheHubSaysSo() async {
    let line = Line()
    line.offered = false
    let listener = Listener(radio: line, speaker: Silent(), store: UserDefaults(suiteName: UUID().uuidString)!)
    await listener.look()
    #expect(!listener.isOffered && listener.channels.isEmpty)
}

@Test @MainActor func noAnswerIsToldApartFromNotOffered() async {
    let line = Line()
    let listener = Listener(radio: line, speaker: Silent(), store: UserDefaults(suiteName: UUID().uuidString)!)
    // The hub is changing over just as the app is opened.
    line.isUp = false
    #expect(await !listener.look() && !listener.isOffered)
    (line.isUp, line.givesChannels) = (true, false)
    #expect(await !listener.look() && listener.isOffered)
    line.givesChannels = true
    #expect(await listener.look() && listener.channels.count == 2)
    // A later one that fails takes nothing away.
    line.isUp = false
    #expect(await !listener.look() && listener.isOffered && listener.channels.count == 2)
    (line.isUp, line.offered) = (true, false)
    #expect(await listener.look() && !listener.isOffered)
}

@Test @MainActor func oneTransmissionAtATimeAndOursFirst() async {
    let (listener, line, speaker) = await listening()
    speaker.isPrompt = false
    #expect(line.asked[0].channels == ["a", "b"] && line.asked[0].first == ["a"])
    line.say(talk("police", "b"), sound("police", 0, 1))
    await until { speaker.played == [1] }
    #expect(listener.speaking?.name == "Example Police")
    // (ours comes over it: heard at once, and the other afterwards from where it was)
    line.say(talk("fire", "a", at: 101), sound("fire", 0, 10))
    await until { speaker.played == [1, 10] }
    #expect(listener.speaking?.name == "Example Fire")
    line.say(sound("police", 1, 2), .end(sid: "police"))
    line.say(sound("fire", 0, 10), sound("fire", 1, 11), .end(sid: "fire"))     // (one heard before comes again)
    await until { speaker.played == [1, 10, 11, 1, 2] }
    while !speaker.unheard.isEmpty { speaker.finishOne() }
    #expect(listener.speaking == nil)
}

/// Nothing of a transmission is lost for having had to wait, and ours is heard first, from its beginning.
@Test @MainActor func soundThatWaitedItsTurnIsAllHeard() async {
    let (_, line, speaker) = await listening()
    speaker.isPrompt = false
    // (the police on the air; ours comes over it and is heard at once, the police after)
    line.say(talk("police", "b"), sound("police", 0, 701))
    await until { speaker.played == [701] }
    speaker.did = []
    line.say(talk("fire", "a", at: 101), sound("fire", 0, 801))
    await until { speaker.played == [801] }
    speaker.finishOne()
    line.say(.end(sid: "fire"))
    await until { speaker.played == [801, 701] }
    // (fifteen seconds that waited behind ours, handed over at once: all of it)
    speaker.finishOne()
    line.say(.end(sid: "police"), talk("fire2", "a", at: 102), sound("fire2", 0, 802), talk("police2", "b", at: 103))
    await until { speaker.played.contains(802) }
    speaker.did = []
    for n in 0..<15 { line.say(sound("police2", n, 8000)) }
    line.say(.end(sid: "fire2"), .end(sid: "police2"))
    await until { speaker.played.filter { $0 == 8000 }.count == 15 }
    #expect(!speaker.did.contains("hush"))
}

@Test @MainActor func whatGaveWayAndRunsLateSaysHowFarBehindItIs() async {
    let (listener, line, speaker) = await listening()
    speaker.isPrompt = false
    line.say(talk("fire", "a"), sound("fire", 0, 800), talk("police", "b", at: 101))
    for n in 0..<22 { line.say(sound("police", n, 8000)) }
    line.say(.end(sid: "fire"), .end(sid: "police"))
    await until { speaker.played.filter { $0 == 8000 }.count == 22 }
    #expect(listener.behind == nil, "ours is on: it is not late")
    speaker.finishOne()
    #expect(listener.behind == 20)
    while !speaker.unheard.isEmpty { speaker.finishOne() }
    #expect(listener.behind == nil)
}

@Test @MainActor func anEmergencysSoundIsNeverSkippedNorCutByAnother() async {
    let (listener, line, speaker) = await listening()
    speaker.isPrompt = false
    line.say(talk("mayday", "b", emergency: true))
    for n in 0..<12 { line.say(sound("mayday", n, 8000)) }
    await until { speaker.played.count == 12 }
    speaker.did = []
    line.say(.end(sid: "mayday"), talk("fire", "a"), sound("fire", 0, 5), talk("second", "a", at: 105, emergency: true), sound("second", 0, 6), .end(sid: "second"))
    // (the first one is heard out before the second, and both before the rest)
    await until { speaker.played.suffix(14) == Array(repeating: 8000, count: 12) + [6, 5] }
    #expect(!listener.hasSkipped)
}

@Test @MainActor func aSoundThatCantStartDuringACallEndsNothing() async {
    let (listener, _, speaker) = await listening()
    speaker.onInterrupted?()
    speaker.onFailed?()
    #expect(listener.state == .interrupted)
}

@Test @MainActor func anEmergencyCutsInAndIsNeverTurnedDown() async {
    let (listener, line, speaker) = await listening()
    var stopped = 0
    listener.onEmergency = { stopped += 1 }
    line.say(talk("fire", "a"), sound("fire", 0, 1), talk("mayday", "b", emergency: true), sound("mayday", 0, 5))
    await until { speaker.played == [1, 5] }
    #expect(stopped == 1 && listener.speaking?.isEmergency == true)
    speaker.did = []
    listener.makeWay(for: 1)
    line.say(.alert, sound("mayday", 1, 6))
    await until { speaker.played == [6] }
    #expect(!speaker.did.contains("low"))
}

@Test @MainActor func anAlertTurnsItDownAndItComesBack() async {
    let (listener, line, speaker) = await listening()
    speaker.did = []
    line.say(.alert)
    await until { speaker.did == ["low", "full"] }
    #expect(listener.state == .on)
}

@Test @MainActor func aLostConnectionIsSaidAndOnlyWhatWasMissedIsAskedFor() async {
    let (listener, line, speaker) = await listening()
    line.say(talk("fire", "a"), sound("fire", 0, 1), sound("fire", 1, 2))
    await until { speaker.played == [1, 2] }
    line.out?.finish(throwing: HubFailure.unreachable)
    await until { listener.state == .lost }
    #expect(speaker.shown.last == "No connection | Trying again")
    await until { line.asked.count == 2 }
    #expect(line.asked[1].have == ["fire@2"])
    await until { speaker.did.contains("warn") }
    line.open("two")
    await until { listener.state == .on }
    speaker.did = []
    try? await Task.sleep(for: .milliseconds(450))
    #expect(!speaker.did.contains("warn"), "back: no more tones")
}

@Test @MainActor func aStationThatIsAwayIsNotPassedOffAsQuiet() async {
    let (listener, line, speaker) = await listening()
    speaker.did = []                                            // (a slow machine may have warned while connecting)
    line.say(.status(isLive: false, waiting: ["b"]))
    await until { !listener.isLive && speaker.did.contains("warn") }
    #expect(listener.waiting == ["b"])
    #expect(speaker.shown.last?.hasPrefix("Live radio unavailable") == true)
}

@Test @MainActor func theLeaseIsKeptAndALapsedOneIsReplaced() async {
    let (listener, line, _) = await listening()
    await until { line.kept >= 2 }
    line.isKept = false
    await until { line.asked.count == 2 }
    #expect(line.ended.isEmpty && listener.isOn)
}

@Test @MainActor func stoppingEndsItAtTheHub() async {
    let (listener, line, speaker) = await listening()
    speaker.did = []                                            // (a slow machine may have warned while connecting)
    speaker.onStopAsked?()                                      // (from the lock screen)
    #expect(listener.state == .off && speaker.did.last == "end")
    await until { line.ended == ["one"] }
    try? await Task.sleep(for: .milliseconds(150))
    #expect(line.asked.count == 1 && !speaker.did.contains("warn"))
}

@Test @MainActor func itStopsWhereTheHubSaysToAndSaysWhy() async {
    for (reason, why) in [("superseded", Listener.Stopped.elsewhere), ("expired", .tooLong)] {
        let (listener, line, _) = await listening()
        line.say(.close(reason: reason))
        await until { listener.state == .off }
        #expect(listener.stopped == why)
    }
    for reason in ["revoked", "ended"] {
        let (listener, line, speaker) = await listening()
        line.say(.close(reason: reason))
        await until { listener.state == .off }
        #expect(listener.stopped == .ended && speaker.did.last == "end toned")
        #expect(speaker.told.last == "Live radio stopped | It was ended for this phone. | 0")
    }
    let (listener, line, _) = await listening()
    line.say(.close(reason: "handover"))
    await until { line.asked.count == 2 }
    #expect(listener.isOn)
}

@Test @MainActor func aPhoneCallStopsTheListeningUntilItIsOver() async {
    let (listener, line, speaker) = await listening()
    speaker.onInterrupted?()
    #expect(listener.state == .interrupted)
    await until { line.ended == ["one"] }
    speaker.cannot = true
    listener.resume()
    #expect(listener.state == .interrupted, "the call isn't over")
    speaker.cannot = false
    speaker.onResumable?()
    await until { line.asked.count == 2 }
}

@Test @MainActor func headphonesPulledOutStopsIt() async {
    let (listener, _, speaker) = await listening()
    speaker.onOutputLost?()
    #expect(listener.state == .off && listener.stopped == .outputLost)
    // (a notification, and nothing out loud)
    #expect(speaker.did.last == "end" && speaker.told.last?.contains("Headphones") == true)
}

@Test @MainActor func aRecordingAndTheLiveRadioNeverSoundTogether() async {
    let (listener, line, speaker) = await listening()
    line.say(talk("fire", "a"), sound("fire", 0, 1))
    await until { speaker.played == [1] }
    listener.hold(true)
    #expect(speaker.did.last == "hush" && listener.speaking == nil)
    line.say(sound("fire", 1, 2), .end(sid: "fire"), talk("police", "b"), sound("police", 0, 3), .status(isLive: true, waiting: ["x"]))
    await until { listener.waiting == ["x"] }
    #expect(speaker.played == [1])
    listener.hold(false)
    line.say(sound("police", 1, 4))
    await until { speaker.played == [1, 4] }
}

@Test @MainActor func changingChannelsTakesEffectAtOnceAndNoneLeftStopsIt() async {
    let (listener, line, _) = await listening()
    listener.pick("b", false)
    await until { line.asked.count == 2 }
    #expect(line.asked[1].channels == ["a"])
    listener.pick("a", false)
    #expect(listener.state == .off)
}

@Test @MainActor func aChannelIsAddedToWhatIsHeardAndOnlyThatOneTakenAway() async {
    let store = UserDefaults(suiteName: UUID().uuidString)!
    let (listener, line, speaker) = await listening(["a"], store: store)
    let own = store.stringArray(forKey: "listen.channels")
    line.say(talk("fire", "a"), sound("fire", 0, 1))
    await until { speaker.played == [1] }
    listener.listen(to: "b")
    await until { line.asked.count == 2 }
    #expect(line.asked[1].channels == ["a", "b"] && listener.picked == ["a", "b"])
    // What was being said goes on, and what comes on the first is still heard.
    #expect(!speaker.did.contains("hush"))
    line.open("two")
    line.say(talk("fire", "a"), sound("fire", 1, 2))
    await until { speaker.played == [1, 2] }
    // Again: nothing new.
    listener.listen(to: "b")
    #expect(line.asked.count == 2)
    listener.leave("b")
    await until { line.asked.count == 3 }
    #expect(line.asked[2].channels == ["a"] && listener.isOn)
    listener.stop()
    #expect(listener.picked == ["a"] && store.stringArray(forKey: "listen.channels") == own)
}

@Test @MainActor func fromSilenceOnlyThatChannelIsHeardUntilItIsLeft() async {
    let store = UserDefaults(suiteName: UUID().uuidString)!
    let (listener, line, _) = await listening(["a"], store: store)
    listener.stop()
    listener.listen(to: "b")
    await until { line.asked.count == 2 }
    #expect(line.asked[1].channels == ["b"])
    listener.leave("b")
    #expect(!listener.isOn && listener.picked == ["a"] && listener.stopped == nil)
    // What is picked meanwhile is theirs.
    listener.listen(to: "b")
    listener.pick("b", true)
    listener.stop()
    #expect(listener.picked == ["a", "b"] && store.stringArray(forKey: "listen.channels") == ["a", "b"])
}

@Test @MainActor func aPickOfTheirsThatIsLeftIsBackTheNextTime() async {
    let (listener, line, _) = await listening()
    listener.leave("b")
    await until { line.asked.count == 2 }
    #expect(line.asked[1].channels == ["a"])
    listener.stop()
    #expect(listener.picked == ["a", "b"])
}

@Test @MainActor func aChannelAddedDuringAPhoneCallIsHeardAfterIt() async {
    let (listener, line, speaker) = await listening(["a"])
    speaker.onInterrupted?()
    listener.listen(to: "b")
    #expect(listener.state == .interrupted && line.asked.count == 1)
    speaker.onResumable?()
    await until { line.asked.count == 2 }
    #expect(line.asked[1].channels == ["a", "b"])
}

@Test @MainActor func aChannelThatCantBeHeardIsNotAdded() async {
    let (listener, _, _) = await listening(["a"], hears: ["a": .live, "b": .noReceiver])
    #expect(listener.canHear("a") && !listener.canHear("b"))
    listener.listen(to: "b")
    #expect(listener.picked == ["a"])
}

@Test @MainActor func aTransmissionWhoseEndNeverComesHoldsNothingUp() async {
    let store = UserDefaults(suiteName: UUID().uuidString)!
    let (line, speaker) = (Line(), Silent())
    let listener = Listener(radio: line, speaker: speaker, store: store, clock: Quick(), random: { 0 },
                            timing: .init(stall: .milliseconds(50)))
    await listener.look()
    ["a", "b"].forEach { listener.pick($0, true) }
    listener.start()
    await until { line.asked.count == 1 }
    line.open()
    line.say(talk("fire", "a"), sound("fire", 0, 1), talk("police", "b"))
    await until { speaker.played == [1] }
    try? await Task.sleep(for: .milliseconds(100))
    line.say(sound("police", 0, 2))
    await until { speaker.played == [1, 2] }
}

@Test @MainActor func oneEndedWhileTheConnectionWasLostHoldsNothingUp() async {
    let (listener, line, speaker) = await listening()
    line.say(talk("fire", "a"), sound("fire", 0, 1))
    await until { speaker.played == [1] }
    line.out?.finish()
    await until { line.asked.count == 2 }
    line.open("two")
    line.say(talk("police", "b"), sound("police", 0, 2))
    await until { speaker.played == [1, 2] }
    #expect(listener.isOn)
}

@Test @MainActor func aForcedSignOutIsSaidAndOneAskedForIsNot() async {
    for isForced in [true, false] {
        let (listener, _, speaker) = await listening()
        listener.forget(isForced: isForced)
        #expect(speaker.did.last == (isForced ? "end toned" : "end") && listener.picked.isEmpty)
        #expect(speaker.told.last == (isForced ? "Live radio stopped | You're signed out. | 0" : "untell"))
    }
}

@Test @MainActor func aChannelThatIsntStreamingDoesntPassForAQuietOne() async {
    let (listener, line, speaker) = await listening()
    line.say(.status(isLive: true, waiting: ["b"]))
    await until { listener.unheard.map(\.id) == ["b"] }
    #expect(speaker.shown.last == "Listening | Not heard: Example Police")
    line.channelsKept = ["b"]                                   // (taken off the list by the hub: seen at the next keep)
    await until { listener.refused == ["a"] }
    #expect(listener.unheard.count == 2)
    #expect(speaker.shown.last?.hasPrefix("Not hearing the radio") == true)
    speaker.did = []
    await until { speaker.did.contains("warn") }
}

@Test @MainActor func theLabelFollowsWhatIsHeardAndALongBacklogIsSkipped() async {
    let (listener, line, speaker) = await listening()
    speaker.isPrompt = false
    line.say(talk("fire", "a"), sound("fire", 0, 800), .end(sid: "fire"), talk("police", "b"), sound("police", 0, 801))
    await until { speaker.played == [800, 801] }
    #expect(listener.speaking?.name == "Example Fire", "the second has only arrived")
    speaker.finishOne()
    #expect(listener.speaking?.name == "Example Police")
    // (eleven seconds of it at once, with nothing waiting before it)
    while !speaker.unheard.isEmpty { speaker.finishOne() }
    speaker.did = []
    for n in 1...11 { line.say(sound("police", n, 8000)) }
    await until { listener.hasSkipped }
    await until { speaker.played.count == 11 }
    #expect(speaker.did.contains("hush"))
}

@Test @MainActor func aLineThatComesAndGoesIsStillToldOf() async {
    var timing = Listener.Timing.quick
    timing.warnAfter = .milliseconds(150)
    timing.steady = .seconds(5)
    let (listener, line, speaker) = await listening(timing: timing)
    speaker.did = []
    for n in 0..<6 {
        line.say(.status(isLive: false, waiting: []))
        try? await Task.sleep(for: .milliseconds(50))
        line.say(.status(isLive: true, waiting: []))
        try? await Task.sleep(for: .milliseconds(20))
        if n == 0 { #expect(listener.isOn) }
    }
    #expect(speaker.did.contains("warn"))
}

@Test @MainActor func itEndsAfterTooLongUnheardOrTooLongAltogether() async {
    // (no line is opened: these times are too short for a slow machine to get one through first)
    var timing = Listener.Timing.quick
    timing.giveUp = .milliseconds(100)
    let (first, _, speaker) = await started(timing: timing)
    await until { first.state == .off }
    #expect(first.stopped == .unheard && speaker.did.last == "end toned")
    timing = .quick
    timing.longest = .milliseconds(200)
    let (second, _, _) = await started(timing: timing)
    await until { second.state == .off }
    #expect(second.stopped == .tooLong)
}

@Test @MainActor func aChangedNetworkOpensANewOneAndNoNetworkIsSaidAtOnce() async {
    let (listener, line, speaker) = await listening()
    speaker.onPath?(false)
    #expect(listener.state == .lost)
    speaker.onPath?(true)
    await until { line.asked.count == 2 }
}

@Test @MainActor func aPausedOneLeavesANotificationForWhenIOSNeverSaysItIsOver() async {
    let (listener, line, speaker) = await listening()
    speaker.onInterrupted?()
    #expect(speaker.told.last == "Live radio is paused | Open Sizeup to go on. | 60")
    listener.resume()
    await until { line.asked.count == 2 }
    #expect(speaker.told.last == "untell")
    speaker.onFailed?()
    #expect(listener.state == .off && listener.stopped == .noSound)
}

@Test @MainActor func noMoreThanTheHubTakesCanBePicked() async {
    let line = Line()
    line.count = 40
    let listener = Listener(radio: line, speaker: Silent(), store: UserDefaults(suiteName: UUID().uuidString)!)
    await listener.look()
    listener.channels.forEach { listener.pick($0.id, true) }
    #expect(listener.listened.count == 32)
}

@Test func theListenAsksWithTheDevicesToken() async throws {
    let request = try await FakeHub().client().listenRequest(to: ["fm:Example Fire", "p25:a+b"], first: ["p25:a+b"], have: ["Example Fire-1@2"],
                                                             since: Date(timeIntervalSince1970: 100.25))
    #expect(request.url?.absoluteString == "https://hub.example.org/api/v1/listen?channel=fm:Example%20Fire&channel=p25:a%2Bb&priority=p25:a%2Bb&have=Example%20Fire-1@2&recordings=true&since=100.2")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer a-token")
    #expect(request.timeoutInterval == 12)
}

/// A mu-law WAV of silence, so many samples long.
private func wav(_ count: Int) -> Data {
    func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    var wav = Data("RIFF".utf8) + bytes(UInt32(36 + count)) + Data("WAVEfmt ".utf8) + bytes(UInt32(16))
    wav += bytes(UInt16(7)) + bytes(UInt16(1)) + bytes(UInt32(8000)) + bytes(UInt32(8000)) + bytes(UInt16(1)) + bytes(UInt16(8))
    return wav + Data("data".utf8) + bytes(UInt32(count)) + Data(repeating: 0xFF, count: count)
}

private func recorded(_ id: String, _ channel: String = "b", ago: Double = 10, length: Double = 0.25,
                      from: Double = 0, emergency: Bool = false) -> ListenLine {
    .recording(.init(channel: channel, name: channel == "a" ? "Example Fire" : "Example Police", id: id,
                     at: Date().addingTimeInterval(-ago), length: length, from: from, isEmergency: emergency))
}

@Test func aRecordingIsReadFromItsLineAndItsFile() {
    let line = ListenLine(#"{"type":"recording","channel":"a","name":"Example Fire","id":"c-1","at":100,"dur_s":5,"from_s":1.5,"emergency":false}"#)
    #expect(line == .recording(.init(channel: "a", name: "Example Fire", id: "c-1", at: Date(timeIntervalSince1970: 100),
                                     length: 5, from: 1.5, isEmergency: false)))
    #expect(ListenLine.Sound.pieces(wav: wav(4500))?.map(\.samples.count) == [2000, 2000, 500])
    #expect(ListenLine.Sound.pieces(wav: Data("not a sound file".utf8)) == nil)
}

@Test @MainActor func recordingsPlayAfterWhatIsLiveInOrderAndSayTheyAreNotLive() async {
    let (listener, line, speaker) = await listening()
    speaker.isPrompt = false
    line.clips = ["r1": wav(901), "r2": wav(902)]
    line.say(talk("fire", "a"), sound("fire", 0, 10))
    await until { speaker.played == [10] }
    line.say(recorded("r1"), recorded("r2"))
    await until { line.fetched == ["r1", "r2"] }
    speaker.finishOne()
    #expect(speaker.played == [10], "the live one isn't over")
    line.say(.end(sid: "fire"))
    await until { speaker.played == [10, 901] }
    #expect(listener.speaking?.recordedAt != nil && listener.speaking?.name == "Example Police")
    #expect(speaker.shown.last?.hasPrefix("Example Police | Recorded ") == true && speaker.shownLive.last == false)
    speaker.finishOne()
    await until { speaker.played == [10, 901, 902] }
    speaker.finishOne()
    #expect(listener.speaking == nil)
}

@Test @MainActor func liveCutsIntoARecordingWhichThenGoesOnAndAnAlertPausesIt() async {
    let (listener, line, speaker) = await listening()
    speaker.isPrompt = false
    line.clips = ["r1": wav(4500)]
    line.say(recorded("r1", length: 0.56))
    await until { speaker.played == [2000, 2000, 500] }
    speaker.finishOne()
    speaker.did = []
    line.say(talk("fire", "a"), sound("fire", 0, 10))
    await until { speaker.played == [10] }
    #expect(speaker.did.contains("hush") && listener.speaking?.recordedAt == nil)
    // (what was hushed calls back too, and is not counted)
    while !speaker.unheard.isEmpty { speaker.finishOne() }
    speaker.did = []
    line.say(.end(sid: "fire"))
    await until { speaker.played == [2000, 500] }
    speaker.did = []
    listener.makeWay(for: 0)
    #expect(speaker.did.contains("hush") && listener.speaking == nil)
    await until { speaker.played == [2000, 500] }
}

@Test @MainActor func nothingIsPlayedTwiceOverANewListen() async {
    let (_, line, speaker) = await listening()
    line.clips = ["r1": wav(901), "live": wav(8000), "r3": wav(903)]
    line.say(recorded("r1"))
    await until { speaker.played == [901] }
    // (two seconds of it, heard live)
    let at = Date().addingTimeInterval(-5)
    line.say(.stream(.init(sid: "police", channel: "b", name: "Example Police", at: at, isEmergency: false)),
             sound("police", 0, 8001, at: at), sound("police", 1, 8002, at: at.addingTimeInterval(1)), .end(sid: "police"))
    await until { speaker.played == [901, 8001, 8002] }
    line.out?.finish()
    await until { line.asked.count == 2 }
    #expect(line.since[0] == nil && line.since[1] != nil)
    line.open("two")
    speaker.did = []
    line.say(recorded("r1"),
             .recording(.init(channel: "b", name: "Example Police", id: "live", at: at, length: 1, from: 0, isEmergency: false)),
             recorded("r3", ago: 30))
    await until { speaker.played == [903] }
    #expect(line.fetched.filter { $0 == "r1" }.count == 1)
}

@Test @MainActor func onlyWhatWasNotHeardOfAPartlyHeardOneIsPlayed() async {
    let (_, line, speaker) = await listening()
    line.clips = ["half": wav(32000)]
    line.say(recorded("half", length: 4, from: 2))
    // (its last two seconds, and half a second before them)
    await until { speaker.played.count == 10 }
    try? await Task.sleep(for: .milliseconds(50))
    #expect(speaker.played == Array(repeating: 2000, count: 10))
}

@Test @MainActor func anEmergencysRecordingComesFirstHoweverOld() async {
    let (listener, line, speaker) = await listening()
    speaker.isPrompt = false
    var stopped = 0
    listener.onEmergency = { stopped += 1 }
    line.clips = ["mayday": wav(905)]
    line.say(talk("fire", "a"), sound("fire", 0, 10))
    await until { speaker.played == [10] }
    line.say(recorded("mayday", ago: 90, emergency: true))
    await until { speaker.played.contains(905) }
    #expect(stopped == 1)
}

@Test @MainActor func aChannelThatCantBeHeardIsSaidAndOneThatPlaysAfterwardsIsNotUnheard() async {
    let line = Line()
    line.hears = ["a": .noReceiver, "b": .after]
    let listener = Listener(radio: line, speaker: Silent(), store: UserDefaults(suiteName: UUID().uuidString)!, clock: Quick(),
                            random: { 0 }, timing: .quick)
    await listener.look()
    ["a", "b"].forEach { listener.pick($0, true) }
    #expect(listener.playsRecordings && listener.unheard.map(\.id) == ["a"])
    listener.start()
    await until { line.asked.count == 1 }
    line.say(.opened(.init(id: "one", keepEvery: 4, isLive: true, channels: ["a", "b"], refused: [], waiting: ["b"])))
    await until { listener.state == .on }
    #expect(listener.unheard.map(\.id) == ["a"], "one waiting for room plays afterwards")
    listener.stop()
}

@Test @MainActor func anEmergencysRecordingIsHeardThoughARecordingIsBeingPlayedByHand() async {
    let (listener, line, speaker) = await listening()
    var stopped = 0
    listener.onEmergency = { stopped += 1 }
    line.clips = ["mayday": wav(905)]
    listener.hold(true)
    line.say(recorded("mayday", emergency: true))
    await until { speaker.played == [905] }
    #expect(stopped == 1 && !listener.isHeld)
}

@Test @MainActor func aChannelTakenOffStopsItsRecording() async {
    for byHub in [false, true] {
        let (listener, line, speaker) = await listening()
        speaker.isPrompt = false
        line.clips = ["r1": wav(4500), "r2": wav(906)]
        line.say(recorded("r1"), recorded("r2"))
        await until { speaker.played == [2000, 2000, 500] && line.fetched.count == 2 }
        speaker.did = []
        if byHub { line.channelsKept = ["a"] } else { listener.pick("b", false) }
        await until { speaker.did.contains("hush") }
        #expect(listener.speaking == nil)
        while !speaker.unheard.isEmpty { speaker.finishOne() }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(speaker.played.isEmpty)
        listener.stop()
    }
}

@Test @MainActor func aNewListenAsksFromAWhileBeforeTheLastLineWasHeard() async {
    let before = Date()
    let (_, line, speaker) = await listening()
    line.clips = ["r1": wav(901)]
    line.say(recorded("r1"))
    await until { speaker.played == [901] }
    try? await Task.sleep(for: .milliseconds(200))
    let last = Date()
    line.say(.status(isLive: true, waiting: []))
    try? await Task.sleep(for: .milliseconds(20))
    line.out?.finish()
    await until { line.asked.count == 2 }
    let since = line.since.last.flatMap { $0 }
    #expect(since != nil && since! < last && since! >= before)
    line.open("two")
    line.say(recorded("r1"))
    try? await Task.sleep(for: .milliseconds(50))
    #expect(speaker.played == [901])
}

@Test @MainActor func aFetchThatGetsNoAnswerIsTriedAgain() async {
    let (_, line, speaker) = await listening()
    line.clips = ["r1": wav(901)]
    line.fails = ["r1": [.unreachable, .busy, .unreachable]]
    line.say(recorded("r1"))
    await until { speaker.played == [901] }
}

@Test @MainActor func anEmergencysRecordingIsFetchedBesideTheOneOnItsWay() async {
    let (_, line, speaker) = await listening()
    line.clips = ["mayday": wav(905)]
    line.slow = ["r1"]
    line.say(recorded("r1"))
    await until { line.fetched == ["r1"] }
    line.say(recorded("mayday", emergency: true))
    await until { speaker.played == [905] }
}

@Test @MainActor func aStreamThatNeverEndsHoldsNoRecordingUpThoughNothingMoreIsSaid() async {
    var timing = Listener.Timing.quick
    timing.stall = .milliseconds(50)
    let (_, line, speaker) = await listening(timing: timing)
    line.clips = ["r1": wav(901)]
    line.say(talk("fire", "a"), sound("fire", 0, 10), recorded("r1"))
    await until { speaker.played == [10, 901] }
}

@Test @MainActor func withNothingLiveRecordingsThatCanComeAreNotSilence() async {
    // (no short `giveUp`: the time until the stream is open counts towards it, and a slow machine gave up there. Not
    // heard would warn within `warnEvery` of here, long before it gives up: a slow machine can't fail this)
    let (listener, line, speaker) = await listening(hears: ["a": .after, "b": .after])
    line.say(.status(isLive: false, waiting: []))
    await until { !listener.isLive }
    speaker.did = []
    try? await Task.sleep(for: .milliseconds(500))
    #expect(listener.isOn && listener.isHeard && !speaker.did.contains("warn"))
    line.clips = ["r1": wav(901)]
    speaker.isPrompt = false
    line.say(recorded("r1"))
    await until { speaker.played == [901] }
    #expect(speaker.shown.last?.hasPrefix("Example Police | Recorded ") == true)
}

@Test @MainActor func howOldARecordingIsGoesByWhenItWasNamedHere() async {
    let (_, line, speaker) = await listening()
    line.clips = ["r1": wav(901)]
    line.say(recorded("r1", ago: 90))                   // (the station's clock is behind)
    await until { speaker.played == [901] }
    var timing = Listener.Timing.quick
    timing.fresh = .milliseconds(50)
    let (second, other, its) = await listening(timing: timing)
    its.isPrompt = false
    other.clips = ["r2": wav(902)]
    other.say(talk("fire", "a"), sound("fire", 0, 10), recorded("r2"))
    await until { other.fetched == ["r2"] }
    try? await Task.sleep(for: .milliseconds(100))
    other.say(.end(sid: "fire"))
    while !its.unheard.isEmpty { its.finishOne() }
    try? await Task.sleep(for: .milliseconds(50))
    #expect(its.played == [10] && second.isOn)
}

@Test @MainActor func whatWasPlayedFromItsRecordingIsNotPlayedAgainLive() async {
    let (_, line, speaker) = await listening()
    line.clips = ["r1": wav(901)]
    let at = Date().addingTimeInterval(-5)
    line.say(.recording(.init(channel: "b", name: "Example Police", id: "r1", at: at, length: 0.11, from: 0, isEmergency: false)))
    await until { speaker.played == [901] }
    line.say(.stream(.init(sid: "late", channel: "b", name: "Example Police", at: at, isEmergency: false)),
             sound("late", 0, 801, at: at), .end(sid: "late"), talk("fire", "a"), sound("fire", 0, 10))
    await until { speaker.played.contains(10) }
    #expect(speaker.played == [901, 10])
}

/// A recording whose every quarter second has its number as its sound (`Silent.numbers`).
private func numbered(_ seconds: Double) -> Data {
    func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    let count = Int((seconds * 8000).rounded())
    var samples: [UInt8] = []
    for n in 0..<count { samples += [UInt8(n / 2000 + 1), 0] }
    var wav = Data("RIFF".utf8) + bytes(UInt32(36 + count * 2)) + Data("WAVEfmt ".utf8) + bytes(UInt32(16))
    wav += bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(UInt32(8000)) + bytes(UInt32(16000)) + bytes(UInt16(2)) + bytes(UInt16(16))
    return wav + Data("data".utf8) + bytes(UInt32(count * 2)) + Data(samples)
}

private func begun(_ sid: String, _ at: Date, emergency: Bool = false) -> ListenLine {
    .stream(.init(sid: sid, channel: "b", name: "Example Police", at: at, isEmergency: emergency))
}

/// Live sound in pieces of 0.14 s, from one to another of them, counted from the start of the transmission. `seq` only counts.
private func pieces(_ sid: String, _ began: Date, _ which: Range<Int>, seq: Int) -> [ListenLine] {
    which.map { sound(sid, seq + $0 - which.lowerBound, 1120, at: began.addingTimeInterval(Double($0) * 0.14)) }
}

private func named(_ id: String, _ at: Date, _ length: Double, from: Double = 0, emergency: Bool = false) -> ListenLine {
    .recording(.init(channel: "b", name: "Example Police", id: id, at: at, length: length, from: from, isEmergency: emergency))
}

@Test @MainActor func oneJoinedLateHasItsBeginningPlayedAndNoMore() async {
    let (_, line, speaker) = await listening()
    line.clips = ["x-t1": numbered(10)]
    let at = Date().addingTimeInterval(-20)
    // (its first piece is 4.2 s into it, and numbered 0)
    line.say(begun("x-t1", at))
    line.sayAll(pieces("x-t1", at, 30..<72, seq: 0))
    line.say(.end(sid: "x-t1", clips: ["x-t1": 0]))
    await until { speaker.finished == 42 }
    // (the hub knows only how far it was sent)
    line.say(named("x-t1", at, 10, from: 8))
    await until { speaker.numbers == Array(0...16) }
}

@Test @MainActor func aGapInTheMiddleIsPlayedFromALittleBeforeIt() async {
    let (_, line, speaker) = await listening()
    line.clips = ["x-t1": numbered(10)]
    let at = Date().addingTimeInterval(-20)
    // (one piece lost, two seconds long: one number is left out)
    line.say(begun("x-t1", at))
    line.sayAll(pieces("x-t1", at, 0..<21, seq: 0))
    line.sayAll(pieces("x-t1", at, 35..<72, seq: 22))
    line.say(.end(sid: "x-t1"))
    await until { speaker.finished == 58 }
    line.say(named("x-t1", at, 10))
    await until { speaker.numbers == Array(9...19) }
}

@Test @MainActor func twoNewListensInOneTransmissionLeaveTwoGapsAndRepeatNothing() async {
    let (_, line, speaker) = await listening()
    line.clips = ["x-t1": numbered(10)]
    let at = Date().addingTimeInterval(-20)
    line.say(begun("x-t1", at))
    line.sayAll(pieces("x-t1", at, 0..<15, seq: 0))
    await until { speaker.finished == 15 }
    line.out?.finish()
    await until { line.asked.count == 2 }
    line.open("two")
    // (some of it is sent again)
    line.say(begun("x-t1", at))
    line.sayAll(pieces("x-t1", at, 8..<15, seq: 8))
    line.sayAll(pieces("x-t1", at, 30..<45, seq: 30))
    await until { speaker.finished == 30 }
    line.out?.finish()
    await until { line.asked.count == 3 }
    line.open("three")
    line.say(begun("x-t1", at))
    line.sayAll(pieces("x-t1", at, 60..<72, seq: 60))
    line.say(.end(sid: "x-t1", clips: ["x-t1": 0]))
    await until { speaker.finished == 42 }
    line.say(named("x-t1", at, 10))
    let missed: [Int] = Array(6...16) + Array(23...33)
    await until { speaker.numbers == missed }
    #expect(speaker.played.filter { $0 == 1120 }.count == 42)
}

@Test @MainActor func whatWasHeldOrSkippedWasNotHeard() async {
    let (listener, line, speaker) = await listening()
    line.clips = ["x-t1": numbered(6.3), "x-t2": numbered(12.6)]
    let at = Date().addingTimeInterval(-60), later = Date().addingTimeInterval(-40)
    line.say(begun("x-t1", at))
    line.sayAll(pieces("x-t1", at, 0..<15, seq: 0))
    await until { speaker.finished == 15 }
    listener.hold(true)
    line.sayAll(pieces("x-t1", at, 15..<30, seq: 15))
    line.say(.status(isLive: true, waiting: ["x"]))
    await until { listener.waiting == ["x"] }
    listener.hold(false)
    line.sayAll(pieces("x-t1", at, 30..<45, seq: 30))
    line.say(.end(sid: "x-t1", clips: ["x-t1": 0]))
    await until { speaker.finished == 30 }
    line.say(named("x-t1", at, 6.3))
    await until { speaker.numbers == Array(6...16) }
    await until { speaker.finished == 41 }
    // (eleven seconds of the next at once, after its first: too much to be live)
    line.say(begun("x-t2", later))
    line.sayAll(pieces("x-t2", later, 0..<10, seq: 0))
    await until { speaker.finished == 51 }
    (speaker.isPrompt, speaker.numbers) = (false, [])
    line.sayAll(pieces("x-t2", later, 10..<90, seq: 10))
    line.say(.end(sid: "x-t2", clips: ["x-t2": 0]))
    await until { listener.hasSkipped && speaker.unheard.count == 80 }
    while !speaker.unheard.isEmpty { speaker.finishOne() }
    line.say(named("x-t2", later, 12.6))
    await until { speaker.numbers == Array(3...45) }
}

/// The end of a live one names its recording and where that begins: that counts, not the two times.
@Test @MainActor func aRecordingIsLaidOverItsTransmissionByWhereItBegins() async {
    let began = Date().addingTimeInterval(-20)
    let cases: [(id: String, offset: Double, at: Date, length: Double, expected: ClosedRange<Int>)] = [
        ("x-t1", 0, began.addingTimeInterval(2), 10.08, 9...19), ("x-t1", -0.3, began, 10.38, 10...20), ("c-1", 1, began, 9, 5...15),
    ]
    for (id, offset, at, length, expected) in cases {
        let (listener, line, speaker) = await listening()
        line.clips = [id: numbered(length)]
        line.say(begun("x-t1", began))
        line.sayAll(pieces("x-t1", began, 0..<20, seq: 0))
        line.sayAll(pieces("x-t1", began, 35..<72, seq: 21))
        line.say(.end(sid: "x-t1", clips: [id: offset]))
        await until { speaker.finished == 57 }
        line.say(named(id, at, length))
        await until { speaker.numbers == Array(expected) }
        listener.stop()
    }
}

@Test @MainActor func aRecordingWithoutTheIdIsMatchedByItsAirTime() async {
    let (_, line, speaker) = await listening()
    line.clips = ["c-1": numbered(9)]
    let at = Date().addingTimeInterval(-20)
    line.say(begun("s-1", at))
    line.sayAll(pieces("s-1", at, 0..<20, seq: 0))
    line.sayAll(pieces("s-1", at, 35..<72, seq: 21))
    line.say(.end(sid: "s-1"))
    await until { speaker.finished == 57 }
    line.say(named("c-1", at.addingTimeInterval(1), 9))
    await until { speaker.numbers == Array(5...15) }
}

@Test @MainActor func aTransmissionStreamedAgainIsTheSameOne() async {
    let (_, line, speaker) = await listening()
    line.clips = ["x-t1": numbered(10)]
    let at = Date().addingTimeInterval(-20)
    line.say(begun("x-t1", at))
    line.sayAll(pieces("x-t1", at, 0..<20, seq: 0))
    line.say(.end(sid: "x-t1"))
    line.say(begun("x-t1.2", at))
    line.sayAll(pieces("x-t1.2", at, 35..<72, seq: 0))
    line.say(.end(sid: "x-t1.2", clips: ["x-t1": 0]))
    await until { speaker.finished == 57 }
    line.say(named("x-t1", at, 10))
    await until { speaker.numbers == Array(9...19) }
}

@Test @MainActor func oneHeardWholeIsNotFetched() async {
    let (_, line, speaker) = await listening()
    line.clips = ["x-t1": numbered(6), "r2": wav(901)]
    let at = Date().addingTimeInterval(-20)
    line.say(begun("x-t1", at))
    line.sayAll(pieces("x-t1", at, 0..<43, seq: 0))
    line.say(.end(sid: "x-t1", clips: ["x-t1": 0]))
    await until { speaker.finished == 43 }
    line.say(named("x-t1", at, 6), recorded("r2", ago: 40))
    await until { speaker.played.last == 901 }
    #expect(line.fetched == ["r2"] && speaker.numbers.isEmpty)
}

@Test @MainActor func stoppedAndStartedAgainNothingCountsAsHeard() async {
    let (listener, line, speaker) = await listening()
    line.clips = ["x-t1": numbered(6)]
    let at = Date().addingTimeInterval(-20)
    line.say(begun("x-t1", at))
    line.sayAll(pieces("x-t1", at, 0..<43, seq: 0))
    line.say(.end(sid: "x-t1", clips: ["x-t1": 0]))
    await until { speaker.finished == 43 }
    listener.stop()
    listener.start()
    await until { line.asked.count == 2 }
    line.open("two")
    line.say(named("x-t1", at, 6))
    await until { speaker.numbers == Array(0...23) }
}

@Test @MainActor func anEmergencysRecordingPlaysFromWhatWasMissedToItsEnd() async {
    let (_, line, speaker) = await listening()
    line.clips = ["x-t1": numbered(10)]
    let at = Date().addingTimeInterval(-20)
    line.say(begun("x-t1", at, emergency: true))
    line.sayAll(pieces("x-t1", at, 0..<20, seq: 0))
    line.sayAll(pieces("x-t1", at, 35..<72, seq: 21))
    line.say(.end(sid: "x-t1", clips: ["x-t1": 0]))
    await until { speaker.finished == 57 }
    line.say(named("x-t1", at, 10, emergency: true))
    await until { speaker.numbers == Array(9...39) }
}

/// Its number says nothing of where a live piece belongs.
@Test @MainActor func liveSoundPastTheEndOfARecordingPlayedIsHeard() async {
    let (_, line, speaker) = await listening()
    line.clips = ["r1": wav(16000)]
    let at = Date().addingTimeInterval(-20)
    line.say(named("r1", at, 2))
    await until { speaker.finished == 8 }
    line.say(begun("s-1", at))
    line.sayAll(pieces("s-1", at, 0..<10, seq: 0))
    line.sayAll(pieces("s-1", at, 30..<35, seq: 10))
    await until { speaker.finished == 13 }
    #expect(speaker.played.filter { $0 == 1120 }.count == 5)
}

@Test @MainActor func aMaydayThatOnlyOverlapsWhatWasHeardPlaysWhole() async {
    let began = Date().addingTimeInterval(-20)
    let ends: [[String: TimeInterval]] = [["x-t1": 0], [:]]
    for clips in ends {
        let (listener, line, speaker) = await listening()
        line.clips = ["m": numbered(6)]
        line.say(begun("x-t1", began))
        line.sayAll(pieces("x-t1", began, 0..<70, seq: 0))
        line.say(.end(sid: "x-t1", clips: clips))
        await until { speaker.finished == 70 }
        line.say(named("m", began.addingTimeInterval(8), 6, from: 1.8, emergency: true))
        await until { speaker.numbers == Array(0...23) }
        listener.stop()
    }
}

@Test @MainActor func oneThatBecameAnotherRecordingIsNotTakenForThis() async {
    let (_, line, speaker) = await listening()
    line.clips = ["c-2": numbered(6)]
    let at = Date().addingTimeInterval(-20)
    line.say(begun("s-1", at))
    line.sayAll(pieces("s-1", at, 0..<70, seq: 0))
    line.say(.end(sid: "s-1", clips: ["c-1": 0]))
    await until { speaker.finished == 70 }
    line.say(named("c-2", at.addingTimeInterval(8), 6))
    await until { speaker.numbers == Array(0...23) }
}

@Test @MainActor func aLiveEmergencyIsNeverLeftOutForWhatWasPlayed() async {
    let (_, line, speaker) = await listening()
    line.clips = ["r1": wav(16000)]
    let at = Date().addingTimeInterval(-20)
    line.say(named("r1", at, 2))
    await until { speaker.finished == 8 }
    line.say(begun("s-1", at, emergency: true))
    line.sayAll(pieces("s-1", at, 0..<10, seq: 0))
    await until { speaker.finished == 18 }
}

/// A recording of five seconds, two of them heard when a phone call comes; and the listen after the call.
@MainActor private func cutOff(_ at: Date) async -> (Listener, Line, Silent) {
    let (listener, line, speaker) = await listening()
    speaker.isPrompt = false
    line.clips = ["r1": numbered(5)]
    line.say(named("r1", at, 5))
    await until { speaker.numbers == Array(0...19) }
    for _ in 0..<8 { speaker.finishOne() }
    speaker.onInterrupted?()
    (speaker.unheard, speaker.numbers) = ([], [])
    speaker.onResumable?()
    await until { line.asked.count == 2 }
    line.open("two")
    await until { listener.state == .on }
    return (listener, line, speaker)
}

@Test @MainActor func aRecordingCutOffByACallGoesOnWhenItIsNamedAgain() async {
    let at = Date().addingTimeInterval(-20)
    let (_, line, speaker) = await cutOff(at)
    line.say(named("r1", at, 5))
    await until { speaker.numbers == Array(6...19) }
    while !speaker.unheard.isEmpty { speaker.finishOne() }
    // (now it is heard, and not fetched once more)
    line.say(named("r1", at, 5), .status(isLive: true, waiting: ["x"]))
    try? await Task.sleep(for: .milliseconds(50))
    #expect(line.fetched == ["r1", "r1"])
}

@Test @MainActor func whatWasCutOffOfARecordingIsHeardShouldItComeLive() async {
    let at = Date().addingTimeInterval(-20)
    let (_, line, speaker) = await cutOff(at)
    line.say(begun("s-1", at))
    line.sayAll(pieces("s-1", at, 0..<10, seq: 0))
    line.sayAll(pieces("s-1", at, 30..<35, seq: 10))
    line.say(talk("fire", "a"), sound("fire", 0, 10))
    await until { speaker.played.contains(10) }
    #expect(speaker.played.filter { $0 == 1120 }.count == 5)
}

@Test @MainActor func aRecordingHeldGoesOnFromWhereItWas() async {
    let (listener, line, speaker) = await listening()
    speaker.isPrompt = false
    line.clips = ["r1": numbered(5)]
    line.say(named("r1", Date().addingTimeInterval(-20), 5))
    await until { speaker.numbers == Array(0...19) }
    for _ in 0..<8 { speaker.finishOne() }
    listener.hold(true)
    (speaker.unheard, speaker.numbers) = ([], [])
    line.say(.status(isLive: true, waiting: ["x"]))
    await until { listener.waiting == ["x"] }
    #expect(speaker.numbers.isEmpty)
    listener.hold(false)
    #expect(speaker.numbers == Array(8...19))
}

@Test @MainActor func anEmergencysRecordingWaitsForItsOwnLiveSoundAndNothingElse() async {
    let (_, line, speaker) = await listening()
    speaker.isPrompt = false
    line.clips = ["x-t1": numbered(5), "m2": wav(905)]
    let at = Date().addingTimeInterval(-20)
    line.say(begun("x-t1", at, emergency: true))
    line.sayAll(pieces("x-t1", at, 0..<20, seq: 0))
    line.say(.end(sid: "x-t1", clips: ["x-t1": 0]))
    await until { speaker.unheard.count == 20 }
    for _ in 0..<5 { speaker.finishOne() }
    line.say(named("x-t1", at, 5, emergency: true))
    await until { line.fetched == ["x-t1"] }
    // (another's doesn't wait for it)
    line.say(recorded("m2", emergency: true))
    await until { speaker.played.contains(905) }
    #expect(speaker.numbers.isEmpty)
    while !speaker.unheard.isEmpty { speaker.finishOne() }
    #expect(speaker.numbers == Array(9...19))
    #expect(speaker.played.filter { $0 == 1120 }.count == 20)
}

/// Nothing live says of it that it is an emergency: only its recording does.
@Test @MainActor func anEmergencysRecordingCutsInWhileItsLiveSoundWaitsBehindAnother() async {
    let (_, line, speaker) = await listening()
    speaker.isPrompt = false
    line.clips = ["x-t1": numbered(12)]
    let at = Date().addingTimeInterval(-20)
    line.say(talk("fire", "a"), sound("fire", 0, 10), begun("x-t1", at))
    line.sayAll(pieces("x-t1", at, 0..<85, seq: 0))
    line.say(.end(sid: "x-t1", clips: ["x-t1": 0]), named("x-t1", at, 12, emergency: true))
    await until { !speaker.numbers.isEmpty }
    #expect(speaker.numbers == Array(0...47))
    line.say(.end(sid: "fire"))
    try? await Task.sleep(for: .milliseconds(50))
    while !speaker.unheard.isEmpty { speaker.finishOne() }
    #expect(!speaker.played.contains(1120))
}

@Test @MainActor func itWaitsOnlyWhileItsOwnLiveSoundIsComingOut() async {
    let (_, line, speaker) = await listening()
    speaker.isPrompt = false
    line.clips = ["x-t1": numbered(5)]
    let at = Date().addingTimeInterval(-20)
    line.say(begun("x-t1", at))
    line.sayAll(pieces("x-t1", at, 0..<20, seq: 0))
    line.say(.end(sid: "x-t1", clips: ["x-t1": 0]))
    await until { speaker.unheard.count == 20 }
    for _ in 0..<5 { speaker.finishOne() }
    line.say(named("x-t1", at, 5, emergency: true))
    await until { line.fetched == ["x-t1"] }
    try? await Task.sleep(for: .milliseconds(50))
    #expect(speaker.numbers.isEmpty)
    // (ours comes over it: then the rest of it no longer sounds, and its recording cuts in)
    line.say(talk("fire", "a"), sound("fire", 0, 10))
    await until { speaker.played.contains(10) }
    #expect(speaker.numbers == Array(0...19))
    #expect(speaker.played.filter { $0 == 1120 }.count == 20)
}

@Test @MainActor func itWaitsNoLongerThanItsOwnLiveSoundTakes() async {
    let (_, line, speaker) = await listening()
    speaker.isPrompt = false
    line.clips = ["x-t1": numbered(5)]
    let at = Date().addingTimeInterval(-20)
    // (the speaker never says it is done)
    line.say(begun("x-t1", at))
    line.sayAll(pieces("x-t1", at, 0..<3, seq: 0))
    line.say(.end(sid: "x-t1", clips: ["x-t1": 0]), named("x-t1", at, 5, emergency: true))
    await until { speaker.numbers == Array(0...19) }
}

@Test @MainActor func whatIsNotInTheEmergencysRecordingStaysToBeHeard() async {
    let (_, line, speaker) = await listening()
    speaker.isPrompt = false
    line.clips = ["m": numbered(2.8)]
    let at = Date().addingTimeInterval(-20)
    // (one stream that became two recordings; the second is the emergency. One piece of it doesn't say when it was.)
    line.say(talk("fire", "a"), sound("fire", 0, 10), begun("s-1", at))
    line.sayAll(pieces("s-1", at, 0..<40, seq: 0))
    line.say(sound("s-1", 40, 1121), .end(sid: "s-1", clips: ["c-1": 0, "m": 2.8]))
    line.say(named("m", at.addingTimeInterval(2.8), 2.8, emergency: true))
    await until { speaker.numbers == Array(0...11) }
    #expect(!speaker.played.contains(1120))
    line.say(.end(sid: "fire"))
    await until { speaker.played.contains(1121) }
    #expect(speaker.played.filter { $0 == 1120 }.count == 20)
}

@Test @MainActor func littleIsLetGoOfAnEmergency() async {
    let (_, line, speaker) = await listening()
    line.clips = ["x-t1": numbered(4.9)]
    let at = Date().addingTimeInterval(-20)
    line.say(begun("x-t1", at, emergency: true))
    line.sayAll(pieces("x-t1", at, 0..<30, seq: 0))
    line.say(.end(sid: "x-t1", clips: ["x-t1": 0]))
    await until { speaker.finished == 30 }
    // (0.7 s are missing at its end)
    line.say(named("x-t1", at, 4.9, emergency: true))
    await until { speaker.numbers == Array(14...19) }
}

@Test @MainActor func smallGapsThatAddUpArePlayed() async {
    let (_, line, speaker) = await listening()
    line.clips = ["x-t1": numbered(5.6), "x-t2": numbered(5.6)]
    let at = Date().addingTimeInterval(-40), later = Date().addingTimeInterval(-20)
    // (0.56 s missing once, and twice)
    line.say(begun("x-t1", at))
    line.sayAll(pieces("x-t1", at, 0..<10, seq: 0))
    line.sayAll(pieces("x-t1", at, 14..<40, seq: 11))
    line.say(.end(sid: "x-t1", clips: ["x-t1": 0]), begun("x-t2", later))
    line.sayAll(pieces("x-t2", later, 0..<10, seq: 0))
    line.sayAll(pieces("x-t2", later, 14..<24, seq: 11))
    line.sayAll(pieces("x-t2", later, 28..<40, seq: 22))
    line.say(.end(sid: "x-t2", clips: ["x-t2": 0]))
    await until { speaker.finished == 68 }
    line.say(named("x-t1", at, 5.6), named("x-t2", later, 5.6))
    let missed: [Int] = Array(3...7) + Array(11...15)
    await until { speaker.numbers == missed }
    #expect(line.fetched == ["x-t2"])
}

@Test @MainActor func whatIsLongOverIsForgottenAtTheNextEndToo() async {
    let (_, line, speaker) = await listening()
    let at = Date().addingTimeInterval(-400)
    line.say(begun("s-1", at))
    line.sayAll(pieces("s-1", at, 0..<5, seq: 0))
    await until { speaker.finished == 5 }
    line.say(.end(sid: "s-1"), begun("s-1", at))
    line.sayAll(pieces("s-1", at, 0..<5, seq: 0))
    await until { speaker.finished == 10 }
}

@Test @MainActor func oneHeardWholeByItsAirTimeIsFetchedOnce() async {
    let (_, line, speaker) = await listening()
    line.clips = ["c-1": numbered(6), "r2": wav(901), "r3": wav(903)]
    let at = Date().addingTimeInterval(-20)
    line.say(begun("s-1", at))
    line.sayAll(pieces("s-1", at, 0..<43, seq: 0))
    line.say(.end(sid: "s-1"))
    await until { speaker.finished == 43 }
    line.say(named("c-1", at, 6), recorded("r2", ago: 40))
    await until { speaker.played.last == 901 }
    line.out?.finish()
    await until { line.asked.count == 2 }
    line.open("two")
    line.say(named("c-1", at, 6), recorded("r3", ago: 50))
    await until { speaker.played.last == 903 }
    #expect(line.fetched == ["c-1", "r2", "r3"] && speaker.numbers.isEmpty)
}

@Test func whoIsTalkingIsReadFromItsLines() {
    #expect(ListenLine(#"{"type":"talker","sid":"s","unit":"E60","at":100.5}"#) == .talker(sid: "s", unit: "E60", at: Date(timeIntervalSince1970: 100.5)))
    #expect(ListenLine(#"{"type":"talker","sid":"s","unit":"","at":100}"#) == nil)
    guard case .recording(let one) = ListenLine(#"{"type":"recording","channel":"a","id":"c-1","at":100,"unit":"E60"}"#) else { return #expect(Bool(false)) }
    #expect(one.unit == "E60")
}

@Test @MainActor func whoIsTalkingIsSaidOnceTheSoundThatComesOutReachesThem() async {
    let (listener, line, speaker) = await listening()
    speaker.isPrompt = false
    let at = { Date(timeIntervalSince1970: $0) }
    // (keyed up a moment before the stream's start: it counts from the start. The second isn't reached yet.)
    line.say(talk("one", "a"), .talker(sid: "one", unit: "E60", at: at(99.6)), .talker(sid: "one", unit: "L31", at: at(100.25)),
             sound("one", 0, 2000, at: at(100)), sound("one", 1, 2000, at: at(100.25)), .end(sid: "one"),
             talk("two", "b", at: 200), sound("two", 0, 2000, at: at(200)))
    // (all of it is with the speaker at once: what comes out is the first piece)
    await until { speaker.played.count == 3 }
    #expect(listener.speaking?.talker == "E60")
    #expect(listener.speaking?.title == "Example Fire · E60")
    #expect(speaker.shown.last?.hasPrefix("Example Fire · E60 | ") == true)
    speaker.finishOne()
    await until { listener.speaking?.talker == "L31" }
    #expect(speaker.shown.last?.hasPrefix("Example Fire · L31 | ") == true)
    // (the next transmission's sound, with no name known: the channel alone)
    speaker.finishOne()
    await until { listener.speaking?.channel == "b" }
    #expect(listener.speaking?.talker == nil && listener.speaking?.title == "Example Police")
    // (who it is comes while its sound plays)
    line.say(.talker(sid: "two", unit: "Car 2421", at: at(199)))
    await until { listener.speaking?.talker == "Car 2421" }
    line.say(.end(sid: "two"))
    speaker.finishOne()
    await until { listener.speaking == nil }
}

/// Live sound in quarter seconds, from one to another of them, counted from the start of the transmission.
private func quarters(_ sid: String, _ began: Date, _ which: Range<Int>) -> [ListenLine] {
    which.map { sound(sid, $0 - which.lowerBound, 2000, at: began.addingTimeInterval(Double($0) * 0.25)) }
}

private func quiet(_ sid: String, _ at: Date, _ seconds: Double) -> ListenLine {
    .stream(.init(sid: sid, channel: "b", name: "Example Police", at: at, isEmergency: false, quiet: seconds))
}

@Test func aQuietStartIsReadFromItsLine() {
    let at = Date(timeIntervalSince1970: 100)
    #expect(ListenLine(#"{"type":"stream","sid":"s","channel":"b","name":"Example Police","at":100,"quiet_s":1.5}"#) == quiet("s", at, 1.5))
    #expect(ListenLine(#"{"type":"stream","sid":"s","channel":"b","name":"Example Police","at":100}"#) == quiet("s", at, 0))
}

@Test @MainActor func aMissedStartPlaysAndNothingElseTwice() async {
    let (_, line, speaker) = await listening()
    line.clips = ["x-t1": numbered(10)]
    let at = Date().addingTimeInterval(-20)
    // (live from 5 s into 10: the recording is named for the start that wasn't sent)
    line.say(begun("x-t1", at))
    line.sayAll(quarters("x-t1", at, 20..<40))
    line.say(.end(sid: "x-t1", clips: ["x-t1": 0]))
    await until { speaker.finished == 20 }
    line.say(named("x-t1", at, 10, from: 0))
    await until { speaker.numbers == Array(0..<20) }
    try? await Task.sleep(for: .milliseconds(100))
    #expect(speaker.numbers == Array(0..<20))
}

@Test @MainActor func aQuietStartCountsAsHeard() async {
    let (_, line, speaker) = await listening()
    line.clips = ["x-t1": numbered(10), "x-t2": numbered(10)]
    let at = Date().addingTimeInterval(-40)
    // (all but 3 quiet seconds came live: nothing to play)
    line.say(quiet("x-t1", at, 3))
    line.sayAll(quarters("x-t1", at, 12..<40))
    line.say(.end(sid: "x-t1", clips: ["x-t1": 0]))
    await until { speaker.finished == 28 }
    line.say(named("x-t1", at, 10))
    // (2 quiet seconds, then nothing sent until 5: from half a second before what was missed)
    let later = at.addingTimeInterval(20)
    line.say(quiet("x-t2", later, 2))
    line.sayAll(quarters("x-t2", later, 20..<40))
    line.say(.end(sid: "x-t2", clips: ["x-t2": 0]))
    await until { speaker.finished == 48 }
    line.say(named("x-t2", later, 10))
    await until { speaker.numbers == Array(6..<20) }
    try? await Task.sleep(for: .milliseconds(100))
    #expect(speaker.numbers == Array(6..<20))
}

// MARK: - A recording on its way: what comes after it on its channel waits.

/// The later transmission, of another length than anything else: 0.1 s.
private func later(_ sid: String = "later", _ channel: String = "b", at: Date = Date(), count: Int = 800,
                   emergency: Bool = false) -> [ListenLine] {
    [.stream(.init(sid: sid, channel: channel, name: channel == "a" ? "Example Fire" : "Example Police", at: at, isEmergency: emergency)),
     sound(sid, 0, count, at: at)]
}

private func coming(_ ref: String, _ channel: String = "b", at: Date? = nil, hold: Double = 10) -> ListenLine {
    .coming(ref: ref, channel: channel, at: at, hold: hold)
}

/// With the clock as it is: what a hold is given is what it lasts.
@MainActor private func ordering(timing: Listener.Timing = .quick,
                                 random: @escaping @Sendable () -> Double = { 0 }) async -> (Listener, Line, Silent) {
    let (line, speaker) = (Line(), Silent())
    let listener = Listener(radio: line, speaker: speaker, store: UserDefaults(suiteName: UUID().uuidString)!,
                            random: random, timing: timing)
    await listener.look()
    ["a", "b"].forEach { listener.pick($0, true) }
    listener.start()
    await until { line.asked.count == 1 }
    line.open()
    await until { listener.state == .on }
    return (listener, line, speaker)
}

/// Long enough for a line to be taken in, and for anything that shouldn't happen to have happened.
private func aMoment() async { try? await Task.sleep(for: .milliseconds(150)) }

@Test func whatSaysARecordingIsComingIsRead() {
    let line = #"{"type":"coming","ref":"r1","channel":"b","at":100,"hold_s":2.5,"something":"new"}"#
    #expect(ListenLine(line) == coming("r1", at: Date(timeIntervalSince1970: 100), hold: 2.5))
    #expect(ListenLine(#"{"type":"coming","ref":"r1","channel":"b","hold_s":8}"#) == coming("r1", hold: 8))
    #expect(ListenLine(#"{"type":"coming","ref":"r1","channel":"b"}"#) == nil)
    #expect(ListenLine(#"{"type":"not_coming","ref":"r1"}"#) == .notComing(ref: "r1"))
    guard case .recording(let recording) = ListenLine(#"{"type":"recording","id":"c","channel":"b","at":1,"ref":"r1"}"#) else {
        Issue.record("not read")
        return
    }
    #expect(recording.ref == "r1")
}

@Test @MainActor func whatFollowsAMissedOneWaitsForItsRecordingWhichIsFetchedAtOnce() async {
    // (a second's wait of its own would be far longer than the test's)
    let (_, line, speaker) = await ordering(random: { 1000 })
    line.clips = ["x": wav(1600)]
    line.sayAll([coming("x")] + later())
    await aMoment()
    #expect(speaker.played.isEmpty)
    line.say(recorded("x"))
    await until { speaker.played == [1600, 800] }
    // (no more waiting: the next is heard as it comes)
    line.say(sound("later", 1, 801))
    await until { speaker.played.last == 801 }
}

@Test @MainActor func aRecordingIsKnownByTheTimeItWasSaidOrByTheName() async {
    let (_, line, speaker) = await ordering()
    line.clips = ["x": wav(1600), "y": wav(1602)]
    let at = Date().addingTimeInterval(-5)
    line.sayAll([coming("r1", at: at)] + later())
    line.say(.recording(.init(channel: "b", name: "Example Police", id: "x", at: at, length: 0.2, from: 0, isEmergency: false)))
    await until { speaker.played == [1600, 800] }
    line.say(.end(sid: "later"))
    line.sayAll([coming("r2")] + later("third", count: 802))
    line.say(.recording(.init(channel: "b", name: "Example Police", id: "y", at: Date(), length: 0.2, from: 0,
                              isEmergency: false, ref: "r2")))
    await until { speaker.played == [1600, 800, 1602, 802] }
}

@Test @MainActor func twoMissedInARowAreBothPlayedFirstInTheOrderTheyWereSaid() async {
    let (_, line, speaker) = await ordering()
    line.clips = ["x": wav(1600), "y": wav(1602)]
    line.sayAll([coming("x"), coming("y")] + later())
    // (named the other way round)
    line.say(recorded("y", ago: 5))
    await aMoment()
    #expect(!speaker.played.contains(800))
    line.say(recorded("x", ago: 9))
    await until { speaker.played.count == 3 }
    #expect(speaker.played.last == 800)
}

@Test @MainActor func oneThatIsNotComingLetsWhatWaitedPlayAtOnce() async {
    let (_, line, speaker) = await ordering()
    line.sayAll([coming("x"), coming("y")] + later())
    line.say(.notComing(ref: "x"))
    await aMoment()
    #expect(speaker.played.isEmpty)
    line.say(.notComing(ref: "y"))
    await until { speaker.played == [800] }
}

@Test @MainActor func whenTheTimeIsUpItPlaysAndALateRecordingFollowsAsBefore() async {
    let (_, line, speaker) = await ordering()
    line.clips = ["x": wav(1600)]
    line.sayAll([coming("x", hold: 0.4)] + later())
    await aMoment()
    #expect(speaker.played.isEmpty)
    await until { speaker.played == [800] }
    line.sayAll([.end(sid: "later"), recorded("x")])
    await until { speaker.played == [800, 1600] }
}

@Test @MainActor func theTimeCountsFromTheStartOfWhatWaits() async {
    let (_, line, speaker) = await ordering()
    // (keyed up longer ago than the hold: not held at all)
    line.sayAll([coming("x", hold: 2)] + later(at: Date().addingTimeInterval(-3)))
    let from = ContinuousClock.now
    await until { speaker.played == [800] }
    #expect(ContinuousClock.now - from < .seconds(1))
}

@Test @MainActor func nothingElseEverWaits() async {
    let (_, line, speaker) = await ordering()
    // (another channel is heard as ever)
    line.sayAll([coming("x")] + later("fire", "a", count: 700))
    await until { speaker.played == [700] }
    line.say(.end(sid: "fire"))
    // (an emergency on the very channel)
    line.sayAll(later("help", count: 900, emergency: true))
    await until { speaker.played == [700, 900] }
}

@Test @MainActor func oneAlreadyBeingHeardGoesOnAndOnlyWhatFollowsWaits() async {
    let (_, line, speaker) = await ordering()
    line.sayAll(later("first", count: 700))
    await until { speaker.played == [700] }
    line.sayAll([coming("x")] + later())
    line.say(sound("first", 1, 701))
    await until { speaker.played == [700, 701] }
    line.say(.end(sid: "first"))
    await aMoment()
    #expect(speaker.played == [700, 701])
    line.say(.notComing(ref: "x"))
    await until { speaker.played == [700, 701, 800] }
}

@Test @MainActor func whatIsKeptIsAllPlayedWithItsTalkerChanging() async {
    let (listener, line, speaker) = await ordering()
    line.clips = ["x": wav(1600)]
    speaker.isPrompt = false
    let at = Date()
    line.sayAll([coming("x"), .stream(.init(sid: "later", channel: "b", name: "Example Police", at: at, isEmergency: false)),
                 .talker(sid: "later", unit: "Unit 1", at: at), sound("later", 0, 800, at: at),
                 .talker(sid: "later", unit: "Unit 2", at: at.addingTimeInterval(0.1)),
                 sound("later", 1, 801, at: at.addingTimeInterval(0.1)), .end(sid: "later")])
    line.say(recorded("x"))
    // (the recording, and right behind it what waited)
    await until { speaker.played == [1600, 800, 801] }
    #expect(listener.speaking?.recordedAt != nil)
    speaker.finishOne()
    #expect(listener.speaking?.talker == "Unit 1")
    speaker.finishOne()
    await until { listener.speaking?.talker == "Unit 2" }
}

@Test @MainActor func aRecordingThatCannotBeFetchedHoldsNothing() async {
    let (_, line, speaker) = await ordering()
    line.sayAll([coming("x")] + later())
    line.say(recorded("x"))
    await until { speaker.played == [800] }
}

@Test @MainActor func aLostConnectionPlaysWhatWasKept() async {
    let (listener, line, speaker) = await ordering()
    line.sayAll([coming("x")] + later())
    await aMoment()
    #expect(speaker.played.isEmpty)
    line.out?.finish()
    await until { speaker.played == [800] }
    #expect(listener.state != .off)
}

@Test @MainActor func stopAndQuietDuringAHoldLeaveNothingWaiting() async {
    let (listener, line, speaker) = await ordering()
    line.sayAll([coming("x", hold: 0.3)] + later())
    await aMoment()
    listener.stop()
    try? await Task.sleep(for: .milliseconds(400))
    #expect(speaker.played.isEmpty)

    let (other, its, heard) = await ordering()
    its.sayAll([coming("x")] + later())
    await aMoment()
    other.hold(true)
    other.hold(false)
    // (what was kept is dropped as all live sound is, and what comes next is not held)
    its.sayAll(later("next", count: 802))
    await until { heard.played == [802] }
}

@Test @MainActor func aChannelLeftOutDuringAHoldIsForgotten() async {
    let (listener, line, speaker) = await ordering()
    line.sayAll([coming("x")] + later())
    await aMoment()
    listener.pick("b", false)
    await until { line.asked.count == 2 }
    listener.pick("b", true)
    await until { line.asked.count == 3 }
    line.open("three")
    line.sayAll(later("next", count: 802))
    await until { speaker.played == [802] }
}

/// The other channel is on the air, `count` of it given to a speaker that hears nothing to its end by itself; then a hold
/// on channel b that runs out while it talks.
@MainActor private func talkedOver(_ clips: [String: Data], coming: [String], emergency: Bool = false) async -> (Listener, Line, Silent) {
    let (listener, line, speaker) = await ordering()
    line.clips = clips
    speaker.isPrompt = false
    line.sayAll(later("fire", "a", count: 700, emergency: emergency))
    await until { speaker.played == [700] }
    line.sayAll(coming.map { .coming(ref: $0, channel: "b", at: nil, hold: 0.4) } + later())
    return (listener, line, speaker)
}

@Test @MainActor func aRecordingThatIsHereStillGoesFirstAfterTheTimeIsUp() async {
    let (_, line, speaker) = await talkedOver(["x": wav(1600)], coming: ["x"])
    line.say(recorded("x"))
    try? await Task.sleep(for: .milliseconds(700))
    #expect(speaker.played == [700])
    line.say(.end(sid: "fire"))
    await until { speaker.played == [700, 1600, 800] }
}

@Test @MainActor func twoThatAreHereBothGoFirstAfterTheTimeIsUp() async {
    let (_, line, speaker) = await talkedOver(["x": wav(1600), "y": wav(1602)], coming: ["x", "y"])
    line.sayAll([recorded("y", ago: 5), recorded("x", ago: 9)])
    await until { line.fetched.count == 2 }
    try? await Task.sleep(for: .milliseconds(700))
    #expect(speaker.played == [700])
    line.say(.end(sid: "fire"))
    await until { speaker.played == [700, 1600, 1602, 800] }
}

@Test @MainActor func anEmergencyElsewhereStillGoesFirst() async {
    let (_, line, speaker) = await talkedOver(["x": wav(1600)], coming: ["x"], emergency: true)
    line.say(recorded("x"))
    try? await Task.sleep(for: .milliseconds(700))
    line.say(sound("fire", 1, 701))
    await until { speaker.played == [700, 701] }
    line.say(.end(sid: "fire"))
    await until { speaker.played == [700, 701, 1600, 800] }
}

@Test @MainActor func oneNotHereWhenTheTimeIsUpIsWaitedForNoMore() async {
    let (_, line, speaker) = await talkedOver(["x": wav(1600)], coming: ["x"])
    try? await Task.sleep(for: .milliseconds(700))
    line.sayAll([.end(sid: "fire"), recorded("x")])
    await until { speaker.played == [700, 800] }
    speaker.finishOne()
    speaker.finishOne()
    await until { speaker.played == [700, 800, 1600] }
}

@Test @MainActor func aRecordingAlreadyPlayedIsNotWaitedFor() async {
    let (_, line, speaker) = await ordering()
    line.clips = ["x": wav(1600)]
    line.say(recorded("x"))
    await until { speaker.played == [1600] }
    await aMoment()
    line.sayAll([coming("x")] + later())
    await until { speaker.played == [1600, 800] }
}

private func said(_ id: String, _ channel: String = "b", at: Date, ref: String? = nil) -> ListenLine {
    .recording(.init(channel: channel, name: channel == "a" ? "Example Fire" : "Example Police", id: id, at: at, length: 0.2,
                     from: 0, isEmergency: false, ref: ref))
}

@Test @MainActor func aLongRecordingAheadOfKeptSoundIsNoBacklog() async {
    let (listener, line, speaker) = await ordering()
    line.clips = ["x": wav(61 * 8000)]
    speaker.isPrompt = false
    line.sayAll([coming("x")] + later())
    line.say(recorded("x", length: 61))
    await until { speaker.played.last == 800 }
    speaker.did = []
    line.say(sound("later", 1, 801))
    await until { speaker.played == [801] }
    #expect(!speaker.did.contains("hush") && !listener.hasSkipped)
}

@Test @MainActor func theKeptOnesOwnRecordingDoesNotGoAheadOfIt() async {
    let (_, line, speaker) = await ordering()
    line.clips = ["x": wav(1600), "later": wav(800)]
    let at = Date().addingTimeInterval(-3)
    line.sayAll([coming("x")] + later(at: at))
    line.say(said("later", at: at))
    await until { line.fetched == ["later"] }
    await aMoment()
    #expect(speaker.played.isEmpty)
    line.sayAll([said("x", at: at.addingTimeInterval(-2)), .end(sid: "later")])
    await until { speaker.played == [1600, 800] }
    await aMoment()
    #expect(speaker.played == [1600, 800])
}

@Test @MainActor func oneSaidAfterKeptSoundDoesNotGoAheadOfIt() async {
    let (_, line, speaker) = await ordering()
    line.clips = ["x": wav(1600), "y": wav(1602)]
    let at = Date().addingTimeInterval(-3)
    line.sayAll([coming("x")] + later("one", at: at) + [.end(sid: "one"), coming("y")]
        + later("two", at: at.addingTimeInterval(2), count: 802) + [.end(sid: "two")])
    line.say(said("y", at: at.addingTimeInterval(1)))
    await until { line.fetched == ["y"] }
    await aMoment()
    #expect(speaker.played.isEmpty)
    line.say(said("x", at: at.addingTimeInterval(-2)))
    await until { speaker.played == [1600, 800, 1602, 802] }
}

@Test @MainActor func aNameFromTheListenBeforeMeansNothing() async {
    let (_, line, speaker) = await ordering()
    line.clips = ["old": wav(1600)]
    // (an alert: the recording waits, fetched)
    line.sayAll([.alert, said("old", at: Date().addingTimeInterval(-10), ref: "r")])
    await until { line.fetched == ["old"] }
    line.out?.finish()
    await until { line.asked.count == 2 }
    line.open("two")
    line.sayAll([coming("r")] + later())
    await aMoment()
    #expect(speaker.played.isEmpty)
}

@Test @MainActor func aNameOnAnotherChannelMeansNothing() async {
    let (_, line, speaker) = await ordering()
    line.clips = ["old": wav(1600)]
    line.sayAll([.alert, said("old", "a", at: Date().addingTimeInterval(-10), ref: "r")])
    await until { line.fetched == ["old"] }
    line.sayAll([coming("r")] + later())
    await aMoment()
    #expect(speaker.played.isEmpty)
}

@Test @MainActor func aLostConnectionPlaysWhatIsHereFirst() async {
    let (_, line, speaker) = await talkedOver(["x": wav(1600)], coming: ["x"])
    line.say(recorded("x"))
    await until { line.fetched == ["x"] }
    await aMoment()
    line.out?.finish()
    await until { line.asked.count == 2 }
    line.open("two")
    await aMoment()
    speaker.finishOne()
    await until { speaker.played == [700, 1600, 800] }
}

@Test @MainActor func aSlowOneWhoseTimeIsUpKeepsNoOtherChannelWaiting() async {
    let (_, line, speaker) = await ordering()
    (line.clips, line.slow) = (["y": wav(1602)], ["x"])
    line.sayAll(later("fire", "a", count: 700))
    await until { speaker.played == [700] }
    line.say(said("y", "a", at: Date().addingTimeInterval(-10)))
    await until { line.fetched == ["y"] }
    line.sayAll([coming("x", hold: 0.3)] + later() + [.end(sid: "later")])
    line.say(recorded("x"))
    // (past the hold)
    try? await Task.sleep(for: .milliseconds(600))
    line.say(.end(sid: "fire"))
    await until { speaker.played == [700, 800, 1602] }
}

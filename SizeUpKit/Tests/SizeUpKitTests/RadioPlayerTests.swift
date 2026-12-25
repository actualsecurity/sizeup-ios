import Foundation
import Testing
@testable import SizeUpKit

/// Makes no sound: keeps what it was asked to do.
@MainActor private final class Quiet: Speaker {
    var onEnd: (@MainActor () -> Void)?
    var onInterrupt: (@MainActor () -> Void)?
    var played: [String] = [], isSounding = false, isBroken = false
    var holdsSound = false, timesGivenBack = 0

    func takeSound() throws { holdsSound = true }
    func giveBackSound() { (holdsSound, timesGivenBack) = (false, timesGivenBack + 1) }

    func play(_ recording: Data) throws {
        if isBroken { throw CocoaError(.fileReadCorruptFile) }
        played.append(String(decoding: recording, as: UTF8.self))
        isSounding = true
    }
    func pause() { isSounding = false }
    func resume() -> Bool { isSounding = true; return true }
    func hush() { isSounding = false }
}

private func line(_ id: String, at: Double, hasAudio: Bool = true) -> RadioLine {
    RadioLine(id: id, at: Date(timeIntervalSince1970: at), channel: "FG1", who: "E60", words: "On scene", isEmergency: false, hasAudio: hasAudio)
}

/// The latest first, as a call has them.
private let lines = [line("d", at: 4), line("c", at: 3, hasAudio: false), line("b", at: 2), line("a", at: 1)]

@MainActor private func player(_ speaker: Quiet, gone: Set<String> = [], down: Set<String> = []) -> RadioPlayer {
    RadioPlayer(speaker: speaker, offered: { () async throws(HubFailure) -> Bool in true }) { (id) async throws(HubFailure) -> Data in
        if gone.contains(id) { throw .notServed }
        if down.contains(id) { throw .unreachable }
        return Data(id.utf8)
    }
}

@MainActor private func settle(_ player: RadioPlayer) async {
    for _ in 0..<1000 where player.current?.phase == .loading { try? await Task.sleep(for: .milliseconds(2)) }
}

@MainActor @Test func itPlaysPausesAndGoesOn() async {
    let speaker = Quiet(), radio = player(speaker)
    radio.tap("a", in: lines)
    #expect(radio.current?.phase == .loading)
    await settle(radio)
    #expect(radio.current?.phase == .playing && speaker.isSounding)
    radio.tap("a", in: lines)
    #expect(radio.current?.phase == .paused && !speaker.isSounding)
    radio.tap("a", in: lines)
    #expect(radio.current?.phase == .playing && speaker.played == ["a"])
}

@MainActor @Test func itPlaysOnToTheLaterOnesAndStopsAfterTheLast() async {
    let speaker = Quiet(), radio = player(speaker)
    radio.tap("a", in: lines)
    for id in ["a", "b", "d"] {
        await settle(radio)
        #expect(radio.current?.id == id && radio.current?.phase == .playing)
        speaker.onEnd?()
    }
    #expect(radio.current == nil && speaker.played == ["a", "b", "d"])
}

@MainActor @Test func oneSaidWhileItPlaysIsPlayedToo() async {
    let speaker = Quiet(), radio = player(speaker)
    radio.tap("d", in: lines)
    await settle(radio)
    radio.update([line("e", at: 5)] + lines)
    speaker.onEnd?()
    await settle(radio)
    #expect(radio.current?.id == "e")
}

@MainActor @Test func aRecordingThatIsGoneIsPassedOverAndOfferedNoMore() async {
    let speaker = Quiet(), radio = player(speaker, gone: ["b"])
    radio.tap("a", in: lines)
    await settle(radio)
    speaker.onEnd?()
    await settle(radio)
    await settle(radio)
    #expect(radio.troubles["b"] == .gone && radio.current?.id == "d" && speaker.played == ["a", "d"])
}

@MainActor @Test func whatCannotBeFetchedOrPlayedStopsItAndSaysSo() async {
    let speaker = Quiet(), radio = player(speaker, down: ["a"])
    radio.tap("a", in: lines)
    await settle(radio)
    #expect(radio.current == nil && radio.troubles["a"] == .failed)
    speaker.isBroken = true
    radio.tap("b", in: lines)
    await settle(radio)
    #expect(radio.current == nil && radio.troubles["b"] == .failed && !speaker.isSounding)
}

@MainActor @Test func aCallOrAnAlertStopsItAndWhatWasOnItsWayNeverSounds() async {
    let speaker = Quiet(), radio = player(speaker)
    radio.tap("a", in: lines)
    await settle(radio)
    speaker.onInterrupt?()
    #expect(radio.current == nil && !speaker.isSounding)
    radio.tap("b", in: lines)
    radio.stop()
    try? await Task.sleep(for: .milliseconds(50))
    #expect(radio.current == nil && speaker.played == ["a"])
}

@MainActor @Test func theSoundIsKeptFromOneToTheNextAndGivenBackOnlyAtTheEnd() async {
    let speaker = Quiet(), radio = player(speaker)
    radio.tap("a", in: lines)
    await settle(radio)
    speaker.onEnd?()
    // (the next is on its way: the person's music must not start up in between)
    #expect(radio.current?.phase == .loading && !speaker.isSounding && speaker.holdsSound)
    await settle(radio)
    speaker.onEnd?()
    await settle(radio)
    speaker.onEnd?()
    #expect(radio.current == nil && !speaker.holdsSound && speaker.timesGivenBack == 1)
}

@MainActor @Test func headphonesPulledBetweenTwoStopTheOneOnItsWay() async {
    let speaker = Quiet(), radio = player(speaker)
    radio.tap("a", in: lines)
    await settle(radio)
    speaker.onEnd?()
    speaker.onInterrupt?()
    try? await Task.sleep(for: .milliseconds(50))
    #expect(radio.current == nil && speaker.played == ["a"] && !speaker.holdsSound)
}

@MainActor @Test func theSoundIsGivenBackWhenARecordingWontPlay() async {
    let speaker = Quiet(), radio = player(speaker)
    speaker.isBroken = true
    radio.tap("a", in: lines)
    await settle(radio)
    #expect(radio.troubles["a"] == .failed && !speaker.holdsSound && speaker.timesGivenBack == 1)
}

@MainActor @Test func nothingIsOfferedUntilTheHubSaysSoAndSigningOutForgets() async {
    let radio = player(Quiet(), down: ["a"])
    #expect(!radio.isOffered)
    await radio.look()
    #expect(radio.isOffered)
    radio.tap("a", in: lines)
    await settle(radio)
    radio.forget()
    #expect(!radio.isOffered && radio.troubles.isEmpty && radio.current == nil)
}

@Test func aRecordingIsAskedForWithTheDevicesTokenAtHalfSize() async throws {
    let fake = FakeHub(200, Data("RIFF".utf8), type: "audio/wav")
    #expect(try await fake.client().recording("FG1-1") == Data("RIFF".utf8))
    let asked = try #require(await fake.asked)
    #expect(asked.path == "/api/v1/clips/FG1-1/audio?format=mulaw" && asked.headerFields[.authorization] == "Bearer a-token")
}

@Test(arguments: [(404, HubFailure.notServed), (403, .notAllowed), (503, .busy)])
func aRecordingThatIsNotThereSaysSo(status: Int, failure: HubFailure) async {
    let fake = FakeHub(status, Data(#"{"error":{"code":"x","message":"y"}}"#.utf8))
    await #expect(throws: failure) { try await fake.client().recording("FG1-1") }
}

@Test(arguments: [(true, #""media":true"#), (false, #""media":false"#), (false, "")])
func theHubSaysWhetherItHasRecordings(serves: Bool, flag: String) async throws {
    let meta = #"{"api":"1.0","min_app":{"ios":"0.0.0","android":"0.0.0"},"features":{\#(flag)},"server_time":1,"epoch":null}"#
    #expect(try await FakeHub(200, Data(meta.utf8)).client().servesRecordings() == serves)
}

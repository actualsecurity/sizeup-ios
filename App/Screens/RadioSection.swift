import SizeUpKit
import SwiftUI

/// What was said on the radio about the call, the latest first.
struct RadioSection: View {
    let lines: [RadioLine]
    @State private var isAll = false
    private let first = 6
    @Environment(RadioPlayer.self) private var radio
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Section(title: "Radio") {
            ForEach(isAll ? lines : Array(lines.prefix(first))) { line in
                Line(line: line, lines: lines)
            }
            if lines.count > first {
                Button(isAll ? "Show fewer" : "Show all \(lines.count)") { isAll.toggle() }.frame(minHeight: 44)
            }
            Text("Automatic transcript. It may be wrong.").font(.footnote).foregroundStyle(.quiet)
        }
        .onChange(of: lines) { radio.update(lines) }
        .task(id: phase == .active) {
            // (until the hub has said whether there are recordings to be had)
            while phase == .active, !Task.isCancelled, await !radio.look() { try? await Task.sleep(for: .seconds(10)) }
        }
    }
}

/// What was said, with its recording beside it.
private struct Line: View {
    let line: RadioLine
    let lines: [RadioLine]
    @Environment(RadioPlayer.self) private var radio

    private var phase: RadioPlayer.Phase? { radio.current.flatMap { $0.id == line.id ? $0.phase : nil } }
    private var trouble: RadioPlayer.Trouble? { radio.troubles[line.id] }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    if line.isEmergency { Image(systemName: "exclamationmark.triangle.fill").accessibilityLabel("Emergency") }
                    Text([line.who, line.channel].filter { !$0.isEmpty }.joined(separator: " · ")).font(.subheadline.bold())
                    Spacer()
                    Text(line.at.clock).font(.subheadline).monospacedDigit().foregroundStyle(.quiet)
                }
                .foregroundStyle(line.isEmergency ? Color.emergency : .primary)
                Text(line.words.isEmpty ? "No words yet" : line.words).fontWeight(phase == nil ? .regular : .semibold)
                if let trouble { Text(trouble == .gone ? "Recording no longer available" : "Couldn't play it. Try again.").font(.subheadline.italic()) }
            }
            .accessibilityElement(children: .combine)
            if radio.isOffered, line.hasAudio, trouble != .gone { button }
        }
    }

    private var button: some View {
        Button { radio.tap(line.id, in: lines) } label: {
            Group {
                if phase == .loading { ProgressView() } else { Image(systemName: phase == .playing ? "pause.fill" : "play.fill").font(.title2) }
            }
            .frame(width: 32, height: 40)
        }
        .buttonStyle(.bordered)
        // (VoiceOver doesn't talk over the start of it)
        .accessibilityAddTraits(.startsMediaSession)
        .accessibilityLabel("\(verb) recording, \(line.who.isEmpty ? line.channel : line.who), \(line.at.clock)")
    }

    private var verb: String {
        switch phase {
        case .loading: "Stop loading"
        case .playing: "Pause"
        case .paused, nil: "Play"
        }
    }
}

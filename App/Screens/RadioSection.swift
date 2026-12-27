import SizeUpKit
import SwiftUI

/// The pages that went out for the call, and what was said on the radio about it, the latest first.
struct RadioSection: View {
    let lines: [RadioLine]
    let pages: [CallPage]
    @State private var isAllPages = false
    @Environment(RadioPlayer.self) private var radio

    var body: some View {
        let others = lines.besides(pages)
        let shown = pages.shown(isAll: isAllPages, playing: radio.current?.id)
        VStack(alignment: .leading, spacing: 16) {
            if !pages.isEmpty {
                Section(title: "Pages") {
                    ForEach(shown) { PageRow(page: $0, lines: lines) }
                    if pages.isFoldable {
                        Button(isAllPages ? "Show fewer" : "\(pages.count - shown.count) more") { isAllPages.toggle() }.frame(minHeight: 44)
                            .accessibilityLabel(isAllPages ? Text("Show fewer pages") : Text("\(pages.count - shown.count) more pages"))
                    }
                }
            }
            if !others.isEmpty { RadioLines(title: "Radio", lines: others, all: lines) }
            if !others.isEmpty || pages.contains(where: { !$0.words.isEmpty }) { TranscriptNote() }
        }
        .modifier(RadioUpkeep(lines: lines))
    }
}

/// Some of what was said, the latest first, folded to the first few. `all`: what a recording plays on through.
struct RadioLines: View {
    let title: LocalizedStringKey
    let lines: [RadioLine]
    let all: [RadioLine]
    @State private var isAll = false
    private let first = 6

    var body: some View {
        Section(title: title) {
            ForEach(isAll ? lines : Array(lines.prefix(first))) { Line(line: $0, lines: all) }
            if lines.count > first {
                Button(isAll ? "Show fewer" : "Show all \(lines.count)") { isAll.toggle() }.frame(minHeight: 44)
            }
        }
    }
}

struct TranscriptNote: View {
    var body: some View { Text("Automatic transcript. It may be wrong.").font(.footnote).foregroundStyle(.quiet) }
}

/// For the screen that has the lines: the player goes on to new ones, and knows whether there are recordings.
struct RadioUpkeep: ViewModifier {
    let lines: [RadioLine]
    @Environment(RadioPlayer.self) private var radio
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .onChange(of: lines) { radio.update(lines) }
            .task(id: phase == .active) {
                // (until the hub has said whether there are recordings to be had)
                while phase == .active, !Task.isCancelled, await !radio.look() { try? await Task.sleep(for: .seconds(10)) }
            }
    }
}

/// One page. One that may be another call's is drawn lighter, says so, and opens that call.
private struct PageRow: View {
    let page: CallPage
    let lines: [RadioLine]
    @Environment(RadioPlayer.self) private var radio

    private var phase: RadioPlayer.Phase? { radio.current.flatMap { $0.id == page.recording?.id ? $0.phase : nil } }
    private var trouble: RadioPlayer.Trouble? { page.recording.flatMap { radio.troubles[$0.id] } }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let other = page.other {
                NavigationLink(value: other) { said.frame(minHeight: 44).contentShape(.rect) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens that call")
            } else {
                said.accessibilityElement(children: .combine)
            }
            if let line = page.recording, radio.isOffered, line.hasAudio, trouble != .gone { PlayButton(line: line, lines: lines) }
        }
    }

    private var said: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(page.at.clock).monospacedDigit()
                    Text(page.about).bold()
                }
                .font(.subheadline)
                if page.isUnconfirmed { Text("May be this call").font(.subheadline.italic()) }
                if !page.words.isEmpty { Text(page.words).fontWeight(phase == nil ? .regular : .semibold) }
                if let trouble { TroubleWords(trouble: trouble) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if page.other != nil { Image(systemName: "chevron.right").accessibilityHidden(true) }
        }
        .foregroundStyle(page.isUnconfirmed ? Color.quiet : .primary)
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
                if let trouble { TroubleWords(trouble: trouble) }
            }
            .accessibilityElement(children: .combine)
            if radio.isOffered, line.hasAudio, trouble != .gone { PlayButton(line: line, lines: lines) }
        }
    }
}

private struct TroubleWords: View {
    let trouble: RadioPlayer.Trouble

    var body: some View { Text(trouble == .gone ? "Recording no longer available" : "Couldn't play it. Try again.").font(.subheadline.italic()) }
}

private struct PlayButton: View {
    let line: RadioLine
    let lines: [RadioLine]
    @Environment(RadioPlayer.self) private var radio

    private var phase: RadioPlayer.Phase? { radio.current.flatMap { $0.id == line.id ? $0.phase : nil } }

    var body: some View {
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

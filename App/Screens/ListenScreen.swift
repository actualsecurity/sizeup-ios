import SizeUpKit
import SwiftUI

/// Live radio as a sheet of its own.
struct ListenScreen: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView { LiveRadioView().padding() }
                .navigationTitle("Live radio").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() }.tint(.primary) }
        }
    }
}

/// The channels to hear live, and whether they are being heard. One view, to stand wherever the radio is shown.
struct LiveRadioView: View {
    /// On a call's Radio tab: the button and how it stands, and the channels a tap away.
    var isBrief = false
    @Environment(Listener.self) private var listener
    @Environment(Route.self) private var route
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                if listener.isOn { listener.stop() } else if listener.listened.isEmpty { route.sheet = .listen } else { listener.start() }
            } label: {
                Label(listener.isOn ? "Stop listening" : "Listen", systemImage: listener.isOn ? "stop.fill" : "play.fill")
                    .font(.title3.bold()).frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!isBrief && !listener.isOn && listener.listened.isEmpty)
            .accessibilityAddTraits(.startsMediaSession)
            if listener.isOn {
                ListenState().font(.headline)
            } else if let stopped = listener.stopped {
                Label("Stopped. \(stopped.words)", systemImage: "exclamationmark.triangle.fill").font(.headline)
            } else if listener.listened.isEmpty, !listener.channels.isEmpty {
                Text("Pick the channels to hear.").foregroundStyle(.quiet)
            }
            if isBrief {
                Button { route.sheet = .listen } label: {
                    HStack {
                        Text("Channels")
                        Spacer()
                        Text("\(listener.listened.count)").monospacedDigit()
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                    }
                    .font(.headline).frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
            } else {
                if let room { Text(room).font(.subheadline.bold()) }
                if listener.listened.count >= Listener.most {
                    Text("Up to \(Listener.most) channels at once.").foregroundStyle(.quiet)
                }
                ForEach(groups, id: \.name) { group in
                    Text(group.name).font(.subheadline.bold()).foregroundStyle(.quiet).padding(.top, 8).accessibilityAddTraits(.isHeader)
                    ForEach(group.channels) { row($0); Divider() }
                }
            }
        }
        // (only while it is looked at)
        .task(id: phase == .active) {
            while phase == .active, !Task.isCancelled {
                await listener.look()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    /// Said once: how many of the picked channels there was no room to stream.
    private var room: String? {
        guard listener.isOn, listener.playsRecordings else { return nil }
        let count = listener.listened.filter { listener.waiting.contains($0.id) }.count
        guard count > 0 else { return nil }
        return "Too many to stream them all. \(count) of \(listener.listened.count) \(count == 1 ? "plays" : "play") after each transmission."
    }

    /// Ours first, then as the hub has them.
    private var groups: [(name: String, channels: [LiveChannel])] {
        let sorted = listener.channels.filter(\.isOurs) + listener.channels.filter { !$0.isOurs }
        var names: [String] = []
        for channel in sorted where !names.contains(channel.group) { names.append(channel.group) }
        return names.map { name in (name, sorted.filter { $0.group == name }) }
    }

    private func row(_ channel: LiveChannel) -> some View {
        let isPicked = listener.picked.contains(channel.id)
        let isTalking = listener.speaking?.channel == channel.id
        let page = listener.page(on: channel.id)
        let isWaiting = listener.isOn && isPicked && listener.waiting.contains(channel.id)
        let isRefused = listener.isOn && isPicked && listener.refused.contains(channel.id)
        return Button { listener.pick(channel.id, !isPicked) } label: {
            HStack(spacing: 12) {
                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle").font(.title2)
                    .foregroundStyle(isPicked ? Color.accentColor : .secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.name).font(.headline)
                    if isRefused { Text("Not available").font(.subheadline.bold()) }
                    else if let words = channel.hear?.words { Text(words).font(.subheadline.bold()) }
                    else if isWaiting {
                        Text(listener.playsRecordings ? "Plays after each transmission" : "Not live right now").font(.subheadline.bold())
                    }
                    // (all of them, on as many lines as it takes)
                    if let page { PagedText(departments: page.departments).font(.subheadline.bold()) }
                }
                Spacer()
                if isTalking {
                    let isLive = listener.speaking?.recordedAt == nil
                    // (while a page goes out, who it is for stands where the talker's name does)
                    let who = isLive && page != nil ? nil : listener.speaking?.talker
                    Label { Text(who ?? (isLive ? "Talking" : "Playing")) } icon: { VoiceSymbol(name: isLive ? VoiceSymbol.live : VoiceSymbol.recording, isMoving: isLive) }
                        .font(.subheadline.bold())
                        .accessibilityLabel("\(who ?? (isLive ? "Talking" : "Playing")), \(isLive ? "live" : "recorded")")
                }
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!isPicked && listener.listened.count >= Listener.most)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

/// Over every page while Listen is on: what is heard, that it can't be, and the way to stop. After it stopped by
/// itself it stays and says why, until closed.
struct ListenBar: View {
    @Environment(Listener.self) private var listener
    @Environment(Route.self) private var route

    var body: some View {
        if listener.isOn || listener.stopped != nil {
            HStack(spacing: 12) {
                Button { route.sheet = .listen } label: {
                    Group {
                        if let stopped = listener.stopped, !listener.isOn {
                            OneLine(said: .init("Live radio stopped. \(stopped.words)", "Live radio stopped", "speaker.slash.fill"))
                        } else if let page = ListenState.page(listener) {
                            PagedLine(page: page, behind: listener.behind, isHeardNow: listener.speaking != nil)
                        } else {
                            OneLine(said: ListenState.words(listener))
                        }
                    }
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens live radio")
                if listener.isOn {
                    // (the height is inside the button: around it, it would not be there to press)
                    Button { listener.stop() } label: { Label("Stop", systemImage: "stop.fill").frame(minHeight: 30) }
                        .buttonStyle(.bordered).labelStyle(.titleAndIcon).fixedSize().tint(.primary)
                        .accessibilityLabel("Stop listening")
                } else {
                    Button("Close", systemImage: "xmark") { listener.dismiss() }.buttonStyle(.bordered).labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44).tint(.primary)
                }
            }
            .padding(.horizontal).padding(.vertical, 4)
            .foregroundStyle(isHeard ? Color.primary : .black)
            .background(isHeard ? AnyShapeStyle(.bar) : AnyShapeStyle(Color.stale), ignoresSafeAreaEdges: [])
            .onChange(of: words) { if !isHeard { AccessibilityNotification.Announcement(spoken).post() } }
        }
    }

    private var isHeard: Bool {
        listener.isHeard || listener.state == .connecting && listener.isLive
            && (listener.listened.isEmpty || listener.unheard.count < listener.listened.count)
    }
    private var words: String { listener.isOn ? ListenState.words(listener).words : "Live radio stopped. \(listener.stopped?.words ?? "")" }
    /// Without the list of names, which may be long.
    private var spoken: String { listener.isOn ? ListenState.words(listener).short : words }
}

/// The bar's words, on one line whatever is picked (two with large text): the whole of them where they fit, else the
/// short of it. A tap opens Listen, where all of it is.
private struct OneLine: View {
    let said: BarSaid
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        ViewThatFits(in: .horizontal) {
            BarLabel(said: said, words: said.words).lineLimit(1).fixedSize()
            BarLabel(said: said, words: said.short).lineLimit(1).fixedSize()
            // (a narrow phone or large text: the short of it, made to fit)
            // (cut in the middle, if at all: the time a recording was said stays)
            BarLabel(said: said, words: said.short).lineLimit(textSize.isAccessibilitySize ? 2 : 1).minimumScaleFactor(0.6).truncationMode(.middle)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// How it stands: the words, the short of them for one line, and the sign beside them.
private struct BarSaid {
    let words, short, image: String
    var isMoving = false
    /// "live" or "recorded", for VoiceOver, where a voice is heard: on screen the sign says it.
    var voice: String?

    init(_ words: String, _ short: String, _ image: String, isMoving: Bool = false, voice: String? = nil) {
        (self.words, self.short, self.image, self.isMoving, self.voice) = (words, short, image, isMoving, voice)
    }
}

private struct BarLabel: View {
    let said: BarSaid
    let words: String

    var body: some View {
        Label { Text(words) } icon: { VoiceSymbol(name: said.image, isMoving: said.isMoving) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(said.voice.map { "\(words), \($0)" } ?? words)
    }
}

/// "Paging: Example Town, Example Village": ours first, in our color. `more`: those there is no room for.
private struct PagedText: View {
    let departments: [ListenLine.Page.Department]
    var more = 0
    var tail = ""

    var body: some View {
        var said = AttributedString("Paging: ")
        for (at, one) in departments.enumerated() {
            var name = AttributedString(one.name)
            if one.ours { name.foregroundColor = .emergency }
            if at > 0 { said += AttributedString(", ") }
            said += name
        }
        if more > 0 { said += AttributedString(" +\(more)") }
        return Text(said + AttributedString(tail))
    }
}

/// The bar's line while a page goes out: as many names as fit, the rest counted. VoiceOver has them all.
private struct PagedLine: View {
    let page: ListenLine.Page
    let behind: Int?
    let isHeardNow: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let all = page.departments, tail = behind.map { " · \($0) s behind" } ?? ""
        Label {
            ViewThatFits(in: .horizontal) {
                ForEach(Array(stride(from: all.count, to: 0, by: -1)), id: \.self) { count in
                    PagedText(departments: Array(all.prefix(count)), more: all.count - count, tail: tail).lineLimit(1).fixedSize()
                }
                // (not even one name: it is cut, the count stays)
                PagedText(departments: Array(all.prefix(1)), more: all.count - 1).lineLimit(1).minimumScaleFactor(0.6).truncationMode(.middle)
            }
        } icon: { VoiceSymbol(name: VoiceSymbol.live, isMoving: isHeardNow) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(page.words + tail + (isHeardNow ? ", live" : ""))
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// Live is the radio waves, moving while somebody talks; a recording is a tape. Told apart by shape.
private struct VoiceSymbol: View {
    static let live = "dot.radiowaves.left.and.right", recording = "recordingtape"
    let name: String
    let isMoving: Bool

    var body: some View {
        Image(systemName: name).symbolEffect(.variableColor.iterative, isActive: isMoving)
    }
}

/// How it stands, in words.
private struct ListenState: View {
    @Environment(Listener.self) private var listener

    var body: some View {
        let said = Self.words(listener)
        BarLabel(said: said, words: said.words)
    }

    /// A recording: its channel and when it was said, so it never passes for live.
    private static func played(_ heard: Listener.Heard) -> BarSaid {
        let time = heard.recordedAt?.formatted(date: .omitted, time: .shortened) ?? ""
        let words = (heard.isEmergency ? "Emergency · " : "") + "\(heard.title) · \(time)"
        return BarSaid(words, words, heard.isEmergency ? "exclamationmark.triangle.fill" : VoiceSymbol.recording, voice: "recorded")
    }

    /// Why none of them is heard, when it is the same for all.
    private static func silence(_ channels: [LiveChannel]) -> String {
        let why = Set(channels.map { $0.hear?.isSilent == true ? $0.hear?.words : nil })
        if why.count == 1, let words = why.first ?? nil { return words + "." }
        return "Not live."
    }

    /// Up to two by name; more are counted.
    private static func names(_ channels: [LiveChannel]) -> String? {
        channels.count <= 2 ? channels.map(\.name).joined(separator: ", ") : nil
    }

    /// `short`: for where there is one line. It never leaves out that something isn't heard.
    /// The page the bar says, in place of the talker: only where the bar would say who is talking or that all is
    /// heard. An emergency, a recording and everything that isn't heard keep their words.
    static func page(_ listener: Listener) -> ListenLine.Page? {
        guard listener.state == .on, !listener.isHeld, !listener.hasSkipped else { return nil }
        if let speaking = listener.speaking {
            return speaking.recordedAt == nil && !speaking.isEmergency ? listener.page(on: speaking.channel) : nil
        }
        return listener.unheard.isEmpty ? listener.page() : nil
    }

    static func words(_ listener: Listener) -> BarSaid {
        let alert = "exclamationmark.triangle.fill"
        switch listener.state {
        case .off: return BarSaid("Not listening", "Not listening", "speaker.slash")
        case .connecting: return BarSaid("Connecting", "Connecting", VoiceSymbol.live)
        case .lost: return BarSaid("No connection. You're not hearing the radio.", "No connection: not heard", "wifi.slash")
        case .full: return BarSaid("Too many listening. You're not hearing the radio.", "Full: not heard", alert)
        case .interrupted: return BarSaid("Paused while the phone is in use", "Paused: phone in use", "pause.fill")
        case .on: break
        }
        let listened = listener.listened, unheard = listener.unheard
        let counted = "\(unheard.count) of \(listened.count) not heard"
        if let speaking = listener.speaking, speaking.recordedAt != nil { return played(speaking) }
        if !listener.isLive && !listener.recordingsCanCome { return BarSaid("Live radio is down. Check the recordings.", "Live radio is down", alert) }
        if !listened.isEmpty && unheard.count == listened.count { return BarSaid(silence(unheard) + " You're not hearing the radio.", counted, alert) }
        if listener.isHeld { return BarSaid("Quiet while a recording plays", "Quiet for a recording", "speaker.slash") }
        if listener.hasSkipped { return BarSaid("Skipped ahead to stay live", "Skipped ahead", "forward.fill") }
        if let speaking = listener.speaking {
            if speaking.isEmergency {
                let words = "Emergency · \(speaking.title)"
                return BarSaid(words, words, alert, voice: "live")
            }
            guard let behind = listener.behind else { return BarSaid(speaking.title, speaking.title, VoiceSymbol.live, isMoving: true, voice: "live") }
            return BarSaid("\(speaking.title) · \(behind) s behind", "\(behind) s behind · \(speaking.title)", VoiceSymbol.live, isMoving: true, voice: "live")
        }
        if !unheard.isEmpty { return BarSaid(names(unheard).map { "Not heard: \($0)" } ?? counted, counted, alert) }
        if !listener.isLive { return BarSaid("Nothing live. Recordings play as they come.", "Nothing live", VoiceSymbol.recording) }
        let count = "Listening · \(listened.count) \(listened.count == 1 ? "channel" : "channels")"
        return BarSaid(names(listened).map { "Listening · \($0)" } ?? count, count, VoiceSymbol.live)
    }
}

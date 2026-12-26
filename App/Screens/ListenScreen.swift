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
                }
                Spacer()
                if isTalking {
                    Label(listener.speaking?.recordedAt == nil ? "Talking" : "Playing", systemImage: "waveform").font(.subheadline.bold())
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

/// Over every screen while Listen is on: what is heard, that it can't be, and the way to stop. After it stopped by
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
                            Label("Live radio stopped. \(stopped.words)", systemImage: "speaker.slash.fill")
                        } else {
                            ListenState()
                        }
                    }
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens live radio")
                if listener.isOn {
                    Button("Stop", systemImage: "stop.fill") { listener.stop() }.buttonStyle(.bordered).labelStyle(.titleAndIcon)
                        .frame(minHeight: 44).tint(.primary)
                        .accessibilityLabel("Stop listening")
                } else {
                    Button("Close", systemImage: "xmark") { listener.dismiss() }.buttonStyle(.bordered).labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44).tint(.primary)
                }
            }
            .padding(.horizontal).padding(.vertical, 4)
            .foregroundStyle(isHeard ? Color.primary : .black)
            .background(isHeard ? AnyShapeStyle(.bar) : AnyShapeStyle(Color.stale), ignoresSafeAreaEdges: [])
            .onChange(of: words) { if !isHeard { AccessibilityNotification.Announcement(words).post() } }
        }
    }

    private var isHeard: Bool {
        listener.isHeard || listener.state == .connecting && listener.isLive
            && (listener.listened.isEmpty || listener.unheard.count < listener.listened.count)
    }
    private var words: String { listener.isOn ? ListenState.words(listener).0 : "Live radio stopped. \(listener.stopped?.words ?? "")" }
}

/// One line saying how it stands.
private struct ListenState: View {
    @Environment(Listener.self) private var listener

    var body: some View {
        let (words, image) = Self.words(listener)
        Label(words, systemImage: image)
    }

    /// A recording: its channel and when it was said, so it never passes for live.
    private static func played(_ heard: Listener.Heard) -> String {
        let time = heard.recordedAt?.formatted(date: .omitted, time: .shortened) ?? ""
        return (heard.isEmergency ? "Emergency · " : "") + "\(heard.name) · recorded \(time)"
    }

    /// Why none of them is heard, when it is the same for all.
    private static func silence(_ channels: [LiveChannel]) -> String {
        let why = Set(channels.map { $0.hear?.isSilent == true ? $0.hear?.words : nil })
        if why.count == 1, let words = why.first ?? nil { return words + "." }
        return "Not live."
    }

    static func words(_ listener: Listener) -> (String, String) {
        switch listener.state {
        case .off: ("Not listening", "speaker.slash")
        case .connecting: ("Connecting", "dot.radiowaves.left.and.right")
        case .lost: ("No connection. You're not hearing the radio.", "wifi.slash")
        case .full: ("Too many listening. You're not hearing the radio.", "exclamationmark.triangle.fill")
        case .interrupted: ("Paused while the phone is in use", "pause.fill")
        case .on where listener.speaking?.recordedAt != nil:
            (played(listener.speaking!), listener.speaking!.isEmergency ? "exclamationmark.triangle.fill" : "play.circle")
        case .on where !listener.isLive && !listener.recordingsCanCome: ("Live radio is down. Check the recordings.", "exclamationmark.triangle.fill")
        case .on where !listener.listened.isEmpty && listener.unheard.count == listener.listened.count:
            (silence(listener.unheard) + " You're not hearing the radio.", "exclamationmark.triangle.fill")
        case .on where listener.isHeld: ("Quiet while a recording plays", "speaker.slash")
        case .on where listener.hasSkipped: ("Skipped ahead to stay live", "forward.fill")
        case .on where !listener.unheard.isEmpty && listener.speaking == nil:
            ("Not heard: \(listener.unheard.map(\.name).joined(separator: ", "))", "exclamationmark.triangle.fill")
        case .on where !listener.isLive && listener.speaking == nil: ("Nothing live. Recordings play as they come.", "play.circle")
        case .on:
            if let speaking = listener.speaking {
                (speaking.isEmergency ? "Emergency · \(speaking.name)" : listener.behind.map { "\(speaking.name) · \($0) s behind" } ?? speaking.name,
                 speaking.isEmergency ? "exclamationmark.triangle.fill" : "waveform")
            } else {
                ("Listening · \(listener.listened.map(\.name).joined(separator: ", "))", "dot.radiowaves.left.and.right")
            }
        }
    }
}

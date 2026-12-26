import SizeUpKit
import SwiftUI

/// Live radio as a sheet of its own.
struct ListenScreen: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LiveRadioView()
                .navigationTitle("Live radio").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() }.tint(.primary) }
        }
    }
}

/// The channels to hear live, and whether they are being heard. One view, to stand wherever the radio is shown.
struct LiveRadioView: View {
    @Environment(Listener.self) private var listener

    var body: some View {
        List {
            SwiftUI.Section {
                Button { if listener.isOn { listener.stop() } else { listener.start() } } label: {
                    Label(listener.isOn ? "Stop listening" : "Listen", systemImage: listener.isOn ? "stop.fill" : "play.fill")
                        .font(.title3.bold()).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!listener.isOn && listener.listened.isEmpty)
                .accessibilityAddTraits(.startsMediaSession)
                if listener.isOn {
                    ListenState().font(.headline)
                } else if let stopped = listener.stopped {
                    Label(stopped.words, systemImage: "exclamationmark.triangle.fill").font(.headline)
                } else if listener.listened.isEmpty, !listener.channels.isEmpty {
                    Text("Pick the channels to hear.").foregroundStyle(.quiet)
                }
            }
            ForEach(groups, id: \.name) { group in
                SwiftUI.Section {
                    ForEach(group.channels) { row($0) }
                } header: {
                    ListHeading(title: LocalizedStringKey(group.name))
                }
            }
        }
        .task {
            while !Task.isCancelled {
                await listener.look()
                try? await Task.sleep(for: .seconds(10))
            }
        }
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
        let isWaiting = listener.isOn && listener.waiting.contains(channel.id)
        return Button { listener.pick(channel.id, !isPicked) } label: {
            HStack(spacing: 12) {
                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle").font(.title2)
                    .foregroundStyle(isPicked ? Color.accentColor : .secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.name).font(.headline)
                    if isWaiting { Text("Not live right now").font(.subheadline).foregroundStyle(.quiet) }
                }
                Spacer()
                if isTalking { Label("Talking", systemImage: "waveform").font(.subheadline.bold()) }
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

/// Over every screen while Listen is on: what is heard, that it can't be, and the way to stop.
struct ListenBar: View {
    @Environment(Listener.self) private var listener
    @Environment(Route.self) private var route

    var body: some View {
        if listener.isOn {
            HStack(spacing: 12) {
                Button { route.sheet = .listen } label: {
                    ListenState().font(.headline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens live radio")
                Button("Stop", systemImage: "stop.fill") { listener.stop() }.buttonStyle(.bordered).labelStyle(.titleAndIcon)
                    .frame(minHeight: 44).tint(.primary)
                    .accessibilityLabel("Stop listening")
            }
            .padding(.horizontal).padding(.vertical, 4)
            .foregroundStyle(isHeard ? Color.primary : .black)
            .background(isHeard ? AnyShapeStyle(.bar) : AnyShapeStyle(Color.stale), ignoresSafeAreaEdges: [])
            .onChange(of: words) { if !isHeard { AccessibilityNotification.Announcement(words).post() } }
        }
    }

    private var isHeard: Bool { [.on, .connecting].contains(listener.state) && listener.isLive }
    private var words: String { ListenState.words(listener).0 }
}

/// One line saying how it stands.
private struct ListenState: View {
    @Environment(Listener.self) private var listener

    var body: some View {
        let (words, image) = Self.words(listener)
        Label(words, systemImage: image)
    }

    static func words(_ listener: Listener) -> (String, String) {
        switch listener.state {
        case .off: ("Not listening", "speaker.slash")
        case .connecting: ("Connecting", "dot.radiowaves.left.and.right")
        case .lost: ("No connection. You're not hearing the radio.", "wifi.slash")
        case .full: ("Too many listening. You're not hearing the radio.", "exclamationmark.triangle.fill")
        case .interrupted: ("Paused while the phone is in use", "pause.fill")
        case .on where !listener.isLive: ("Live radio is down. Check the recordings.", "exclamationmark.triangle.fill")
        case .on where listener.listened.allSatisfy { listener.waiting.contains($0.id) }:
            ("Not live right now", "exclamationmark.triangle.fill")
        case .on where listener.isHeld: ("Quiet while a recording plays", "speaker.slash")
        case .on:
            if let speaking = listener.speaking {
                (speaking.isEmergency ? "Emergency · \(speaking.name)" : speaking.name, speaking.isEmergency ? "exclamationmark.triangle.fill" : "waveform")
            } else {
                ("Listening · \(listener.listened.map(\.name).joined(separator: ", "))", "dot.radiowaves.left.and.right")
            }
        }
    }
}

private extension Listener.Stopped {
    var words: String {
        switch self {
        case .outputLost: "Stopped: headphones or car disconnected."
        case .tooLong: "Stopped after 4 hours."
        case .notOffered: "Live radio isn't available."
        case .elsewhere: "Stopped: you're listening somewhere else."
        case .noSound: "Couldn't play sound. Try again after your call."
        }
    }
}

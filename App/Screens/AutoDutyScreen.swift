import SizeUpKit
import SwiftUI

/// What "duty by itself" does, what is sent of the person, and how to turn it off: read before iOS asks.
struct AutoDutyScreen: View {
    @Environment(AutoDuty.self) private var auto
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    /// The hub keeps what a phone said this long after its last word.
    private let hoursUnheard = 12

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let need = auto.need { missing(need) }
                    if let trouble { Label(trouble, systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(Color.critical) }
                    part("What it does", [
                        "5 minutes at a firehouse puts you on duty there.",
                        "30 minutes after you leave, you're off duty. A call of ours keeps you on, up to 4 hours.",
                        "In the department's area, you show as in the area.",
                        "Duty it starts goes on while your iPhone says you're still there. It ends \(hoursUnheard) hours after the last time it did.",
                        "Duty you set that runs out while you're still at the firehouse goes on by itself.",
                        "What you set yourself on Duty comes first.",
                    ])
                    part("What is sent", [
                        "Which firehouse you're at and since when, and whether you're in the area.",
                        "Never where you are.",
                        "Everyone signed in sees who is on duty and where, and who is in the area.",
                        "Your duty, with its firehouse, is kept for a year.",
                        "In the area keeps no history, and drops you after \(hoursUnheard) hours without word.",
                    ])
                    part("Turning it off", [
                        auto.session.isOn ? "Tap Turn off below." : "Come back here and tap Turn off.",
                        "That ends duty it started, at once.",
                        "Go off duty on Duty holds until you leave the firehouse and come back.",
                    ])
                    part("Your iPhone", [
                        "Set location to Always, with Precise Location on.",
                        "Don't swipe the app away: it may stop until you open it again.",
                        "Leave Background App Refresh on, so it can say you're still there.",
                    ])
                }
                .padding()
            }
            .safeAreaInset(edge: .bottom) { button.padding().background(.bar) }
            .navigationTitle("Automatic duty")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    @ViewBuilder private var button: some View {
        if auto.session.isOn {
            Button { Task { await auto.turnOff() } } label: { Text("Turn off").frame(maxWidth: .infinity, minHeight: 44) }
                .buttonStyle(.bordered).font(.headline)
        } else {
            Button { Task { await auto.turnOn() } } label: { Text("Turn on").frame(maxWidth: .infinity, minHeight: 44) }
                .buttonStyle(.borderedProminent).font(.headline).disabled(auto.session.isBusy || !auto.session.isOffered)
        }
    }

    private var trouble: LocalizedStringKey? {
        let session = auto.session
        if session.isOffUnsent { return "Off on this iPhone. Not sent yet: others may still see you until it is." }
        if session.isUnsent { return "Not sent yet. It goes when you have signal and the app gets to run." }
        if session.turnOnFailed { return "Not turned on. Check the connection and try again." }
        if session.wasStopped { return "Turned off: another of your phones does this now, or it was turned off." }
        return nil
    }

    private func missing(_ need: LocationNeed) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Not working yet", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(Color.critical)
            Text(remedy(need))
            Button { if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) } } label: {
                Text("Open Settings").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func remedy(_ need: LocationNeed) -> LocalizedStringKey {
        switch need {
        case .allowed: "Location is off for this app. In Settings, choose Location, then Always."
        case .always: "In Settings, choose Location, then Always."
        case .precise: "In Settings, choose Location, then turn on Precise Location."
        }
    }

    private func part(_ title: LocalizedStringKey, _ lines: [LocalizedStringKey]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(Array(lines.enumerated()), id: \.offset) { Text($0.element) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Asked once, on the list of calls, in a quiet moment.
struct DutyQuestion: View {
    @Environment(AutoDuty.self) private var auto

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Show you on duty by itself?").font(.headline)
            // (all of it is read before saying yes)
            Group {
                Text("At a firehouse you're on duty. In our area you show as in the area.")
                Text("Everyone signed in sees that. Your position is never sent.")
            }
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button { Task { await auto.turnOn() } } label: { Text("Turn on").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.borderedProminent)
                Button { auto.session.decline() } label: { Text("Not now").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.bordered).tint(.primary)
            }
            .font(.headline)
            if auto.session.turnOnFailed {
                Label("Not turned on. Check the connection and try again.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical)
            }
        }
        .padding(12)
        .background(.quaternary, in: .rect(cornerRadius: 12))
        .disabled(auto.session.isBusy)
    }
}

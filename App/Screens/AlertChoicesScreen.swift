import SizeUpKit
import SwiftUI

/// Which alerts the person gets, and how loud. The hub has the choice for all their phones.
struct AlertChoicesSection: View {
    let standing: AlertStanding
    let canSoundMuted: Bool
    @Environment(AlertLine.self) private var line
    @State private var lowering: Change?
    @State private var saving: AlertChoices.Kind?
    @State private var failure: HubFailure?

    private struct Change: Identifiable {
        let kind: AlertChoices.Kind, level: AlertChoices.Level
        var id: String { kind.rawValue + level.rawValue }
    }

    var body: some View {
        SwiftUI.Section {
            ForEach(AlertChoices.Kind.allCases.filter { $0 != .radio || standing.mayHaveRadio }, id: \.self) { kind in
                HStack {
                    Picker(kind.title, selection: choice(kind)) {
                        ForEach(AlertChoices.Level.allCases.filter { $0 <= kind.loudest }, id: \.self) { Text($0.title).tag(Optional($0)) }
                        if standing.choices[kind] == nil { Text("Other").tag(AlertChoices.Level?.none) }
                    }
                    if saving == kind { ProgressView() }
                }
                .frame(minHeight: 44)
            }
            .disabled(saving != nil)
            if let failure { Label("Not saved: \(failure.title)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical) }
        } header: { ListHeading(title: "How loud, on all your phones") } footer: {
            if canSoundMuted { Text("Critical sounds on a muted phone and through a Focus. A new call is critical only if it is an emergency.").foregroundStyle(.quiet) }
        }
        .alert("You may miss a call", isPresented: .init { lowering != nil } set: { if !$0 { lowering = nil } }, presenting: lowering) { change in
            Button(change.level == .off ? "Turn off" : "Make it quieter", role: .destructive) { save(change) }
            Button("Cancel", role: .cancel) {}
        } message: { change in
            Text(change.level == .off ? "You will not be told about \(change.kind.words) by this app."
                 : "Your phones will not sound for \(change.kind.words) when they are muted or in a Focus.")
        }
    }

    private func choice(_ kind: AlertChoices.Kind) -> Binding<AlertChoices.Level?> {
        .init { standing.choices[kind] } set: { level in
            guard let level, level != standing.choices[kind] else { return }
            let change = Change(kind: kind, level: level)
            // (what can wake someone is never made quieter by a slip of the finger)
            if kind.loudest == .critical, level < standing.choices[kind] ?? .critical { lowering = change } else { save(change) }
        }
    }

    private func save(_ change: Change) {
        Task {
            (saving, failure) = (change.kind, nil)
            do throws(HubFailure) { try await line.choose(change.level, for: change.kind) } catch { failure = error }
            saving = nil
        }
    }
}

/// For those who look after the app: an alert all the way from the hub.
struct RealTestSection: View {
    let isCritical: Bool
    @Environment(AlertLine.self) private var line
    @State private var isBusy = false
    @State private var outcome: String?

    var body: some View {
        SwiftUI.Section {
            // (above the button: under it, it could be off the screen)
            if let outcome { Text(outcome).font(.headline) }
            Button("Send test alert") {
                Task {
                    (isBusy, outcome) = (true, nil)
                    do throws(HubFailure) {
                        outcome = switch try await line.test(isCritical ? .critical : .ordinary) {
                        case .handedOver: "Sent. It should arrive now."
                        case .onItsWay: "Still sending. Try again in a minute."
                        case .failed: "It couldn't be sent."
                        }
                    } catch { outcome = "Not sent: \(error.title)" }
                    isBusy = false
                }
            }
            .disabled(isBusy)
        } footer: { Text("Only to this phone.").foregroundStyle(.quiet) }
    }
}

extension AlertChoices.Kind {
    var title: LocalizedStringKey {
        switch self {
        case .dispatch: "Calls"
        case .prealert: "Pre-alerts"
        case .emergency: "Maydays"
        case .aircraft: "Aircraft"
        case .radio: "Radio pre-alerts"
        }
    }

    /// Inside a sentence.
    var words: String {
        switch self {
        case .dispatch: "calls"
        case .prealert: "pre-alerts"
        case .emergency: "maydays and emergency buttons"
        case .aircraft: "aircraft"
        case .radio: "radio pre-alerts"
        }
    }
}

private extension AlertChoices.Level {
    var title: LocalizedStringKey {
        switch self {
        case .critical: "Critical"
        case .ordinary: "Normal"
        case .off: "Off"
        }
    }
}

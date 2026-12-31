import SizeUpKit
import SwiftUI
import UIKit

/// What automatic duty does, what is sent of the person, and how to turn it off: read before iOS asks.
struct AutoDutyScreen: View {
    @Environment(AutoDuty.self) private var auto
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let lack = auto.lack { missing(lack) } else if let search = auto.session.search { finding(search) }
                    if let held = auto.heldBack { Label(held, systemImage: "info.circle") }
                    if let trouble = auto.session.trouble { Label(trouble, systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(Color.critical) }
                    part("What it does", [
                        "After 2 minutes at a firehouse, you show as on duty there.",
                        "After you leave: off after 2 minutes.",
                        "After one of our calls you stay on for up to 30 minutes after it closes, so you can get back. 4 hours at most.",
                        "In our area, you show as in the area.",
                        "Nothing else ends it: if your iPhone can't report that you left, you stay on until you tap Go off duty.",
                        "If duty you set ends while you're still at the firehouse, you stay on automatically.",
                        "Duty you set yourself comes first.",
                    ])
                    part("What is sent", [
                        "Which firehouse you're at and since when, and whether you're in the area.",
                        "Never your exact location.",
                        "Everyone signed in can see who is on duty and where, who is in the area, and when a silent iPhone was last heard.",
                        "Duty you set yourself is kept for a year. Sizeup keeps no history of automatic duty or the area. Your iPhone keeps the last 30 checks until you sign out.",
                    ])
                    part("Turning it off", [
                        auto.session.isOn ? "Tap Turn off below." : "Come back here and tap Turn off.",
                        "That ends automatic duty right away.",
                        "If you tap Go off duty, you stay off until you leave the firehouse and come back.",
                    ])
                    part("Your iPhone", [
                        "Set Location to Always and turn on Precise Location.",
                        "Don't swipe the app closed. It may stop working until you open it again.",
                        "Leave Background App Refresh on, so it can notice that you left.",
                    ])
                    NavigationLink { RecentChecks() } label: {
                        HStack {
                            Text("Recent checks").font(.headline)
                            Spacer()
                            Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(.rect)
                    }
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

    @ViewBuilder private func finding(_ search: AreaSession.Search) -> some View {
        switch search {
        case .looking:
            HStack(spacing: 10) {
                ProgressView().accessibilityHidden(true)
                Text("Finding your location…").font(.headline)
            }
        case .failed:
            VStack(alignment: .leading, spacing: 10) {
                Label("Can't find your location. Go outside or try again.", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(Color.critical)
                Button { auto.session.startSearch() } label: { Text("Try again").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func missing(_ lack: DutyLack) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Not working yet", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(Color.critical)
            DutyRemedy(lack: lack)
            DutyFixButton(lack: lack)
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

extension LocationNeed {
    /// Where iOS asks next: which of its answers automatic duty needs.
    static var answer: LocalizedStringKey { "iOS asks next. Allow location, then choose “Change to Always Allow”." }

    var remedy: LocalizedStringKey {
        switch self {
        case .allowed: "Location is off for this app. In Settings, choose Location, then Always."
        case .always: "In Settings, choose Location, then Always."
        case .precise: "In Settings, choose Location, then turn on Precise Location."
        }
    }
}

extension AreaSession {
    /// What went wrong with what the person asked for.
    var trouble: LocalizedStringKey? {
        if isOffUnsent { return "Off on this iPhone, but not sent yet. Others may still see you until it is." }
        if isUnsent { return "Not sent yet. It sends when you have signal and the app can run." }
        if turnOnFailed { return "Couldn't turn it on. Check your connection and try again." }
        if wasStopped { return "Automatic duty is off. It was turned off, or another of your phones does it now." }
        return nil
    }
}

extension AutoDuty {
    /// What holds it back that there is nothing to switch for.
    var heldBack: LocalizedStringKey? {
        guard session.isOn else { return nil }
        return switch refreshState {
        case .lowPower: "Low Power Mode is on. Duty may not change while the app is closed."
        case .restricted: "This iPhone restricts Background App Refresh. Duty may not change while the app is closed."
        case .on, .off: nil
        }
    }
}

/// The way to put it right, in a line.
private struct DutyRemedy: View {
    let lack: DutyLack
    @Environment(AutoDuty.self) private var auto

    var body: some View {
        switch lack {
        case .location(let need): Text(auto.mayAsk ? LocationNeed.answer : need.remedy)
        // (the app's own page has no such switch while the whole phone's is off)
        case .refresh: Text("Turn on Background App Refresh in Settings. If it isn't there, turn it on under General.")
        }
    }
}

/// iOS's own question where it still has one (for location only), else its Settings.
private struct DutyFixButton: View {
    let lack: DutyLack
    @Environment(AutoDuty.self) private var auto
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            if lack == .refresh {
                if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
            } else {
                Task { await auto.allow() }
            }
        } label: { Text(lack != .refresh && auto.mayAsk ? "Allow location" : "Open Settings").frame(maxWidth: .infinity, minHeight: 44) }
            .buttonStyle(.borderedProminent)
    }
}

/// The switch, in Settings: what it does, and what is wrong with it if something is.
struct DutySwitchSection: View {
    @Environment(AutoDuty.self) private var auto
    @State private var isAboutShown = false

    var body: some View {
        let session = auto.session
        if session.isOffered || session.isOn || session.isUnsent || session.wasStopped {
            SwiftUI.Section {
                Toggle("Automatic duty", isOn: Binding(
                    get: { session.isOn || session.isBusy },
                    set: { on in Task { if on { await auto.turnOn() } else { await auto.turnOff() } } }))
                    .font(.headline)
                    .frame(minHeight: 44)
                    .disabled(session.isBusy || !session.isOn && !session.isOffered)
                Text("Shows you on duty at a firehouse and as in the area. Everyone signed in sees that, never your exact location.")
                    .font(.subheadline).foregroundStyle(.quiet)
                if let lack = auto.lack {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Not working yet", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(Color.critical)
                        DutyRemedy(lack: lack)
                        DutyFixButton(lack: lack)
                    }
                }
                if let held = auto.heldBack { Label(held, systemImage: "info.circle") }
                if session.search == .failed { Label("Can't find your location. Go outside or try again.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical) }
                if let trouble = session.trouble { Label(trouble, systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(Color.critical) }
                // (the sheet hangs on the button: on a section, each of its rows would present one)
                Button("How automatic duty works") { isAboutShown = true }
                    .frame(minHeight: 44)
                    .sheet(isPresented: $isAboutShown) { AutoDutyScreen() }
            }
        }
    }
}

/// On the list of calls: automatic duty is on, and iOS doesn't let it work.
struct DutyNotWorking: View {
    let lack: DutyLack
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label { Text("Automatic duty isn't working") } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.critical) }
                .font(.headline)
            Group {
                Text(lack == .refresh ? "With the app closed, you won't go on or off duty." : "You won't show as on duty at the firehouse.")
                DutyRemedy(lack: lack)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                DutyFixButton(lack: lack)
                Button(action: close) { Text("Not now").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.bordered).tint(.primary)
            }
            .font(.headline)
        }
        .padding(12)
        .background(.quaternary, in: .rect(cornerRadius: 12))
    }
}

/// What woke the app for automatic duty, what it found, and whether that was sent.
private struct RecentChecks: View {
    @Environment(AutoDuty.self) private var auto
    @Environment(Crew.self) private var crew

    var body: some View {
        List(auto.checks.items) { check in
            VStack(alignment: .leading, spacing: 4) {
                Text("\(time(check.date)) · \(cause(check.cause))").font(.subheadline)
                Text([found(check.found), outcome(check)].compactMap { $0 }.joined(separator: " · ")).font(.headline)
            }
            .accessibilityElement(children: .combine)
        }
        .overlay { if auto.checks.items.isEmpty { ContentUnavailableView("No checks yet", systemImage: "clock") } }
        .navigationTitle("Recent checks")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func time(_ date: Date) -> String {
        date.formatted(Calendar.current.isDateInToday(date) ? .dateTime.hour().minute().second() : .dateTime.weekday().hour().minute().second())
    }

    private func cause(_ cause: Check.Cause) -> String {
        switch cause {
        case .circle: "Circle"
        case .record: "iOS record"
        case .moved: "Moved"
        case .alert: "Alert"
        case .refresh: "Refresh"
        case .opened: "Opened"
        }
    }

    private func outcome(_ check: Check) -> String? {
        if check.isSent { return "Sent" }
        if auto.checks.isNoChange(check) { return "No change" }
        return check.found == nil ? nil : "Not sent"
    }

    private func found(_ found: Check.Found?) -> String {
        switch found {
        case .inArea: "In the area"
        case .outOfArea: "Out of the area"
        case .at(let id): "At \(crew.roster?.firehouses.first { $0.id == id }?.name ?? "a firehouse")"
        case nil: "No location"
        }
    }
}

/// Asked once, on the list of calls, in a quiet moment.
struct DutyQuestion: View {
    @Environment(AutoDuty.self) private var auto

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Go on duty automatically?").font(.headline)
            // (all of it is read before saying yes)
            Group {
                Text("At a firehouse, you show as on duty. In our area, you show as in the area.")
                Text("Everyone signed in can see that. Your exact location is never sent.")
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
                Label("Couldn't turn it on. Check your connection and try again.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical)
            }
        }
        .padding(12)
        .background(.quaternary, in: .rect(cornerRadius: 12))
        .disabled(auto.session.isBusy)
    }
}

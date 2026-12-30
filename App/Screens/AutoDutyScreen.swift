import SizeUpKit
import SwiftUI

/// What automatic duty does, what is sent of the person, and how to turn it off: read before iOS asks.
struct AutoDutyScreen: View {
    @Environment(AutoDuty.self) private var auto
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let need = auto.need { missing(need) } else if let search = auto.session.search { finding(search) }
                    if let trouble { Label(trouble, systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(Color.critical) }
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

    private var trouble: LocalizedStringKey? {
        let session = auto.session
        if session.isOffUnsent { return "Off on this iPhone, but not sent yet. Others may still see you until it is." }
        if session.isUnsent { return "Not sent yet. It sends when you have signal and the app can run." }
        if session.turnOnFailed { return "Couldn't turn it on. Check your connection and try again." }
        if session.wasStopped { return "Automatic duty is off. It was turned off, or another of your phones does it now." }
        return nil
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

    private func missing(_ need: LocationNeed) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Not working yet", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(Color.critical)
            Text(auto.mayAsk ? LocationNeed.answer : need.remedy)
            AllowButton()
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

/// iOS's own question where it still has one, else its Settings.
private struct AllowButton: View {
    @Environment(AutoDuty.self) private var auto

    var body: some View {
        Button { Task { await auto.allow() } } label: { Text(auto.mayAsk ? "Allow location" : "Open Settings").frame(maxWidth: .infinity, minHeight: 44) }
            .buttonStyle(.borderedProminent)
    }
}

/// On the list of calls: automatic duty is on, and iOS doesn't let it work.
struct DutyNotWorking: View {
    let need: LocationNeed
    let close: () -> Void
    @Environment(AutoDuty.self) private var auto

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label { Text("Automatic duty isn't working") } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.critical) }
                .font(.headline)
            Group {
                Text("You won't show as on duty at the firehouse.")
                Text(auto.mayAsk ? LocationNeed.answer : need.remedy)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                AllowButton()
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

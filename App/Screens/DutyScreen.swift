import SizeUpKit
import SwiftUI

/// Who is on duty, and the person's own duty.
struct DutyScreen: View {
    @Environment(Crew.self) private var crew
    @Environment(LiveHub.self) private var live

    var body: some View {
        NavigationStack {
            // (someone's time runs out without the hub saying so)
            TimelineView(.periodic(from: .now, by: 15)) { time in
                let now = live.now(time.date), onDuty = crew.roster?.onDuty(at: now) ?? []
                List {
                    MyDutyRow(now: now).listRowSeparator(.hidden)
                    SwiftUI.Section {
                        if crew.rosterFailure != nil, let asOf = crew.roster?.asOf { Text("As of \(asOf.clock)").font(.subheadline.bold()) }
                        if onDuty.isEmpty { Text("Nobody").foregroundStyle(.quiet) }
                        ForEach(onDuty) { entry in
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.member.name).font(.title3.bold())
                                    if !entry.member.callsign.isEmpty { Text(entry.member.callsign).font(.subheadline).foregroundStyle(.quiet) }
                                    if let place = entry.place { Label(place.name, systemImage: "house.fill").font(.subheadline.bold()) }
                                }
                                Spacer()
                                if let until = entry.until { Text("Until \(until.day(from: now))").monospacedDigit() }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    } header: { ListHeading(title: "On duty") }
                }
                .listStyle(.plain)
            }
            .safeAreaInset(edge: .top, spacing: 0) { Banners() }
            .navigationTitle("Duty")
        }
    }
}

private struct MyDutyRow: View {
    let now: Date
    @Environment(Crew.self) private var crew
    @Environment(\.scenePhase) private var phase
    @State private var whereabouts = Whereabouts()
    /// Picked here while off duty: a firehouse's id, "" for none.
    @State private var picked: String?

    /// What the others see.
    private var isOn: Bool { crew.knownDuty?.isOn(at: now) ?? false }

    private var firehouses: [Firehouse] { crew.roster?.firehouses ?? [] }

    /// What was said last, else what the hub has, else where the phone is. Nil when the hub doesn't ask.
    private var place: String? {
        if firehouses.isEmpty { return nil }
        if case .duty(true, _, let place?) = crew.unsent(.duty) { return place }
        if isOnNext { return crew.knownDuty?.place?.id ?? "" }
        return picked ?? firehouses.firehouse(at: whereabouts.here)?.id ?? ""
    }

    /// On duty already, or about to be, until then: a new place doesn't change it.
    private var end: Date? {
        if case .duty(let isOnNext, let until, _) = crew.unsent(.duty) { return isOnNext ? until : nil }
        return isOn ? crew.knownDuty?.until : nil
    }

    private var isOnNext: Bool {
        if case .duty(let isOnNext, _, _) = crew.unsent(.duty) { return isOnNext }
        return isOn
    }

    private func name(_ place: String) -> String {
        firehouses.first { $0.id == place }?.name ?? (crew.knownDuty?.place?.id == place ? crew.knownDuty?.place?.name : nil) ?? "Not at a firehouse"
    }

    private var placePicker: some View {
        Menu {
            Picker("Where", selection: .init { place ?? "" } set: { new in
                if isOnNext { crew.say(.duty(isOn: true, until: end, place: new)) } else { picked = new }
            }) {
                ForEach(firehouses.nearest(to: whereabouts.here)) { Text($0.name).tag($0.id) }
                Text("Not at a firehouse").tag("")
            }
        } label: {
            HStack {
                Image(systemName: "house.fill").accessibilityHidden(true)
                Text(name(place ?? ""))
                Spacer()
                Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
            }
            .frame(minHeight: 44).contentShape(.rect)
        }
        .font(.headline)
        .accessibilityLabel("Where: \(name(place ?? ""))")
        .task(id: phase == .active) { if phase == .active, !isOnNext { await whereabouts.look() } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(isOn ? crew.knownDuty?.until.map { "You're on duty until \($0.day(from: now))" } ?? "You're on duty" : "You're off duty").font(.title3.bold())
            if case .duty(let isOnNext, let until, _) = crew.unsent(.duty) {
                Text((crew.isStuck ? "Not sent yet: " : "Sending: ") + (isOnNext ? "on duty" + (until.map { " until \($0.day(from: now))" } ?? "") : "off duty")).font(.headline)
            }
            if !firehouses.isEmpty { placePicker }
            HStack(spacing: 8) {
                Menu {
                    ForEach([4, 8, 12, 24], id: \.self) { hours in
                        let end = now.addingTimeInterval(TimeInterval(hours) * 3600)
                        Button("\(hours) hours, until \(end.day(from: now))") { crew.say(.duty(isOn: true, until: end, place: place)) }
                    }
                } label: { Text(isOn ? "Change" : "Go on duty").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.borderedProminent)
                if isOn || crew.unsent(.duty) != nil { Button { picked = nil; crew.say(.duty(isOn: false, until: nil)) } label: { Text("Go off duty").frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.bordered) }
            }
            .font(.headline)
        }
        .padding(.vertical, 8)
    }
}

private extension Date {
    /// "18:00", and with the day when that isn't today.
    func day(from now: Date) -> String {
        Calendar.current.isDate(self, inSameDayAs: now) ? clock : "\(formatted(.dateTime.weekday(.abbreviated))) \(clock)"
    }
}

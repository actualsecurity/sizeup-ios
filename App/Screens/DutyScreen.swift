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

    private var unsent: Statement? { crew.unsent(.duty) }
    private var mine: (isOn: Bool, until: Date?) {
        if case .duty(let isOn, let until) = unsent { return (isOn, until) }
        let duty = crew.roster?.mine
        return (duty?.isOn(at: now) ?? false, duty?.until)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(mine.isOn ? mine.until.map { "You're on duty until \($0.day(from: now))" } ?? "You're on duty" : "You're off duty").font(.title3.bold())
            HStack(spacing: 8) {
                Menu {
                    ForEach([4, 8, 12, 24], id: \.self) { hours in
                        let end = now.addingTimeInterval(TimeInterval(hours) * 3600)
                        Button("\(hours) hours, until \(end.day(from: now))") { crew.say(.duty(isOn: true, until: end)) }
                    }
                } label: { Text(mine.isOn ? "Change" : "Go on duty").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.borderedProminent)
                if mine.isOn { Button { crew.say(.duty(isOn: false, until: nil)) } label: { Text("Go off duty").frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.bordered) }
            }
            .font(.headline)
            if unsent != nil {
                if crew.isStuck { Warning(text: "Not sent yet. Others don't see it.") } else { Text("Sending").foregroundStyle(.quiet) }
            } else if crew.lost.contains(.duty) {
                Warning(text: "Your duty wasn't recorded.")
            }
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

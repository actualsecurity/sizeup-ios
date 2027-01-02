import SizeUpKit
import SwiftUI

/// Who is on duty, and the person's own duty.
struct DutyScreen: View {
    @Environment(Crew.self) private var crew
    @Environment(LiveHub.self) private var live
    @Environment(AutoDuty.self) private var auto
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            // (someone's time runs out without the hub saying so)
            TimelineView(.periodic(from: .now, by: 15)) { time in
                let now = live.now(time.date), onDuty = crew.roster?.onDuty(at: now) ?? []
                List {
                    // (what does it automatically comes first; the buttons are the second way)
                    if auto.session.isOn { AutoDutyRow() }
                    if crew.roster != nil { MyDutyRow(now: now).listRowSeparator(.hidden) }
                    if !auto.session.isOn { AutoDutyRow() }
                    // (no list where the hub keeps no duty: only the way to turn automatic duty off)
                    if crew.roster != nil {
                        SwiftUI.Section {
                            if crew.rosterFailure != nil, let asOf = crew.roster?.asOf { Text("As of \(asOf.clock)").font(.subheadline.bold()) }
                            if onDuty.isEmpty { Text("Nobody").foregroundStyle(.quiet) }
                            ForEach(onDuty) { entry in
                                HStack(alignment: .firstTextBaseline) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        MemberName(member: entry.member)
                                        if let place = entry.place { Label(place.name, systemImage: "house.fill").font(.subheadline.bold()) }
                                        LastHeard(heard: entry.heard, now: now)
                                    }
                                    Spacer()
                                    if let until = entry.until { Text("Until \(until.day(from: now))").monospacedDigit().layoutPriority(1) }
                                }
                                .accessibilityElement(children: .combine)
                            }
                        } header: { ListHeading(title: "On duty") }
                        if let near = live.inArea.members(except: Set(onDuty.map(\.id)), at: now) {
                            SwiftUI.Section {
                                if let since = live.inArea.oldSince { Text("As of \(since.clock)").font(.subheadline.bold()) }
                                if near.isEmpty { Text("Nobody").foregroundStyle(.quiet) }
                                ForEach(near) { member in
                                    VStack(alignment: .leading, spacing: 1) {
                                        MemberName(member: member)
                                        if !member.callsign.isEmpty { Text(member.callsign).font(.subheadline).foregroundStyle(.quiet) }
                                        LastHeard(heard: live.inArea.heard(member.id), now: now)
                                    }
                                    .accessibilityElement(children: .combine)
                                }
                            } header: { ListHeading(title: "In the area") }
                        }
                    }
                }
                .listStyle(.plain)
            }
            .safeAreaInset(edge: .top, spacing: 0) { Banners(isPage: true) }
            .navigationTitle("Duty")
            .task(id: phase == .active) { if phase == .active { await live.inArea.follow() } }
        }
    }
}

/// "Last heard 7 h ago", and nothing while their phone was heard of late.
private struct LastHeard: View {
    let heard: Date?
    let now: Date

    var body: some View {
        if let hours = hoursUnheard(since: heard, at: now) {
            Text("Last heard \(hours) h ago").font(.subheadline).foregroundStyle(.quiet)
                .accessibilityLabel("Last heard \(hours) hours ago")
        }
    }
}

/// The way to automatic duty. Nothing where the hub doesn't do it.
struct AutoDutyRow: View {
    @Environment(AutoDuty.self) private var auto
    /// To the switch, in Settings.
    @Environment(Route.self) private var route

    private var isWorking: Bool { auto.session.isOn && !auto.session.isPaused && auto.lack == nil }

    var body: some View {
        if auto.session.isOffered || auto.session.isOn || auto.session.isUnsent || auto.session.wasStopped {
            Button { route.sheet = .settings } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Automatic duty").font(.headline)
                        if isWorking { Text("You go on duty when you're at a firehouse.").font(.subheadline) }
                        if let lack = auto.lack {
                            Text(lack == .refresh ? "Not working: check Background App Refresh" : "Not working: check location")
                                .font(.subheadline.bold()).foregroundStyle(Color.critical)
                        }
                        if auto.session.isUnsent { Text("Not sent yet").font(.subheadline.bold()).foregroundStyle(Color.critical) }
                    }
                    Spacer()
                    Text(auto.session.isOn ? "On" : "Off").foregroundStyle(.quiet)
                    Image(systemName: "chevron.right").foregroundStyle(.quiet).accessibilityHidden(true)
                }
                .frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct MyDutyRow: View {
    let now: Date
    @Environment(Crew.self) private var crew
    @Environment(AutoDuty.self) private var auto
    @Environment(\.scenePhase) private var phase
    @State private var whereabouts = Whereabouts()
    /// Picked here while off duty: a firehouse's id, "" for none.
    @State private var picked: String?
    /// The slider's hours once moved, until they are sent. Moving it alone sends nothing.
    @State private var chosen: Int?

    /// What the others see.
    private var isOn: Bool { crew.knownDuty?.isOn(at: now) ?? false }

    private var firehouses: [Firehouse] { crew.roster?.firehouses ?? [] }

    private var isOnNext: Bool { crew.isOnDuty(at: now) }

    /// Duty the hub set by itself: "Go on duty" makes it theirs, so that it doesn't end on leaving.
    private var isAutomatic: Bool { isOn && crew.knownDuty?.isAutomatic == true && crew.unsent(.duty) == nil }

    /// Also while off where the hub may yet put them on: "off" said then keeps it from doing so.
    private var mayGoOff: Bool { isOn || crew.unsent(.duty) != nil || auto.session.isOn }

    /// What was said last, else what the hub has, else where the phone is. Nil when the hub doesn't ask.
    private var place: String? {
        if firehouses.isEmpty { return nil }
        if case .duty(true, _, let place?) = crew.unsent(.duty) { return place }
        if isOnNext { return crew.knownDuty?.place?.id ?? "" }
        return picked ?? firehouses.firehouse(at: whereabouts.here)?.id ?? ""
    }

    private var placeName: String { !isOnNext && picked == nil && whereabouts.isLooking && place == "" ? "Finding where you are" : name(place ?? "") }

    private func name(_ place: String) -> String {
        firehouses.first { $0.id == place }?.name ?? (crew.knownDuty?.place?.id == place ? crew.knownDuty?.place?.name : nil) ?? "Not at a firehouse"
    }

    private var standing: LocalizedStringKey {
        guard isOn, let duty = crew.knownDuty else { return "You're off duty" }
        if duty.endsOnLeaving(at: now) { return "You're on duty until you leave the firehouse" }
        return duty.until.map { "You're on duty until \($0.day(from: now))" } ?? "You're on duty"
    }

    /// The hours left of a duty with an end, which the slider then starts from.
    private var left: Int? {
        guard isOnNext, !isAutomatic else { return nil }
        if case .duty(_, let until?, _) = crew.unsent(.duty) { return DutyLength.left(until: until, at: now) }
        return DutyLength.left(until: crew.knownDuty?.until, at: now)
    }

    private var hours: Int { chosen ?? left ?? DutyLength.usual }

    private var isUnmoved: Bool { chosen == nil && left != nil }

    private var end: Date { DutyLength.end(after: hours, from: now) }

    private var lengthPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(isUnmoved ? "About \(DutyLength.said(hours)) left" : "\(DutyLength.said(hours)), until \(end.day(from: now))")
                .font(.headline).monospacedDigit().accessibilityHidden(true)
            Slider(value: .init { Double(hours) } set: { chosen = Int($0) == left ? nil : Int($0) },
                   in: Double(DutyLength.range.lowerBound)...Double(DutyLength.range.upperBound), step: 1) {
                Text("How long")
            } minimumValueLabel: {
                Text("1 h").font(.subheadline).foregroundStyle(.quiet).accessibilityHidden(true)
            } maximumValueLabel: {
                Text("24 h").font(.subheadline).foregroundStyle(.quiet).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .accessibilityValue(isUnmoved ? "About \(DutyLength.said(hours)) left" : "\(DutyLength.said(hours)), until \(end.day(from: now))")
            .sensoryFeedback(.selection, trigger: chosen)
        }
        // (automatic duty coming on or ending by itself leaves what was picked: "Go on duty" stays and sends it)
        .onChange(of: isOnNext && !isAutomatic) { chosen = nil }
    }

    private func send() {
        if isOnNext { crew.stayOnDuty(until: end) } else { crew.say(.duty(isOn: true, until: end, place: place)) }
        chosen = nil
    }

    private var placePicker: some View {
        Menu {
            Picker("Where", selection: .init { place ?? "" } set: { new in
                if isOnNext { crew.stayOnDuty(at: new) } else { picked = new }
            }) {
                ForEach(firehouses.nearest(to: whereabouts.here)) { Text($0.name).tag($0.id) }
                Text("Not at a firehouse").tag("")
            }
        } label: {
            HStack {
                Image(systemName: "house.fill").accessibilityHidden(true)
                Text(placeName)
                Spacer()
                Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
            }
            .frame(minHeight: 44).contentShape(.rect)
        }
        .font(.headline)
        .accessibilityLabel("Where: \(placeName)")
        .task(id: phase == .active && !isOnNext) {
            // (what was picked is for now, not for the next time)
            picked = nil
            if phase == .active, !isOnNext { await whereabouts.look() }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(standing).font(.title3.bold())
            if isOn, crew.knownDuty?.isAutomatic == true { Text("Set by automatic duty").font(.subheadline).foregroundStyle(.quiet) }
            if case .duty(let isOnNext, let until, _) = crew.unsent(.duty) {
                Text((crew.isStuck ? "Not sent yet: " : "Sending: ") + (isOnNext ? "on duty" + (until.map { " until \($0.day(from: now))" } ?? "") : "off duty")).font(.headline)
            }
            if !isOn, auto.session.isOn, !auto.session.isPaused, auto.lack == nil { Text("Or set it yourself:").font(.subheadline).foregroundStyle(.quiet) }
            if !firehouses.isEmpty { placePicker }
            lengthPicker
            HStack(spacing: 8) {
                if !isUnmoved {
                    Button(action: send) { Text(isOnNext && !isAutomatic ? "Change" : "Go on duty").frame(maxWidth: .infinity, minHeight: 44) }
                        .buttonStyle(.borderedProminent)
                }
                if mayGoOff { Button { crew.say(.duty(isOn: false, until: nil)) } label: { Text("Go off duty").frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.bordered) }
            }
            .font(.headline)
        }
        .padding(.vertical, 8)
    }
}

extension Date {
    /// "18:00", and with the day when that isn't today.
    func day(from now: Date) -> String {
        Calendar.current.isDate(self, inSameDayAs: now) ? clock : "\(formatted(.dateTime.weekday(.abbreviated))) \(clock)"
    }
}

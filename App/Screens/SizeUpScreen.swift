import SizeUpKit
import SwiftUI

/// One call: what can't wait on top, the rest in tabs, each in the order a responder needs it.
struct SizeUpScreen: View {
    let id: SizeUp.ID
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(Alerts.self) private var alerts
    @Environment(RadioPlayer.self) private var radio
    @Environment(LockScreen.self) private var lock
    @Environment(Route.self) private var route
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass

    @State private var tab = CallTab.sizeUp
    /// The priority messages that have been in front of the person.
    @State private var seen: Set<String> = []
    @State private var isChanging = false
    @State private var isReadingHazards = false
    @State private var hasWaited = false
    /// The answer buttons have just moved, or come to where they are: a tap already on its way doesn't count.
    @State private var isSettling = false
    @State private var moves = 0
    /// The height the tabs have.
    @State private var room: CGFloat = 0

    private var call: SizeUp? { live.call(id) }
    /// What is around the call where it is now: never what was around a place it was moved from.
    private var known: LiveHub.Around? { live.surroundings[id].flatMap { $0.place == call?.whereabouts ? $0 : nil } }
    private var around: Surroundings? { known?.around }
    private var isLoading: Bool { live.opened[id] == nil }
    /// With very large text, or the phone on its side, what is on top would leave the tabs no room: it scrolls with them.
    private var isAllScrolled: Bool { typeSize.isAccessibilitySize || heightClass == .compact }

    var body: some View {
        Group {
            if let call {
                page(call)
            } else if let alert = alerts.about[id] {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        AlertCard(alert: alert)
                        if let failure = live.callFailure[id] { Text("\(failure.title). \(failure == .noSuchCall ? failure.advice : "This may be out of date.")").font(.headline) } else { ProgressView() }
                    }
                    .padding()
                }
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { if call == nil, alerts.about[id] == nil, let failure = live.callFailure[id] { ContentUnavailableView(failure.title, systemImage: "questionmark.circle", description: Text(failure.advice)) } }
        .safeAreaInset(edge: .top, spacing: 0) { Banners(call: id) }
        .safeAreaInset(edge: .bottom, spacing: 0) { if let call { CallTabBar(tab: $tab, news: news(call)) } }
        .task(id: moves) {
            guard isSettling else { return }
            try? await Task.sleep(for: Self.settling)
            if !Task.isCancelled { isSettling = false }
        }
        .navigationTitle(call?.number ?? "Call")
        .navigationBarTitleDisplayMode(.inline)
        // (the whole screen for the call: the call's own tabs are at the bottom of it)
        .toolbarVisibility(.hidden, for: .tabBar)
        // (its pause button leaves with the screen)
        .onDisappear { radio.stop() }
        .sheet(isPresented: $isReadingHazards) { if let call { AllHazards(facts: call.critical, address: call.address) } }
        // (a mayday is over the page, never behind a sheet of it)
        .onChange(of: live.urgent) { old, new in if !new.isSubset(of: old) { isReadingHazards = false } }
        // (an alert or a link to this very call, already on screen, starts over at the size-up)
        .onChange(of: route.arrivals) { (tab, isChanging, isReadingHazards) = (.sizeUp, false, false) }
        .onChange(of: urgent, initial: true) { if tab == .radio { seen.formUnion(urgent) } }
        .onChange(of: tab) { if tab == .radio { seen.formUnion(urgent) } }
        // (the answer buttons wait for the hazards over them, but not for long)
        .task {
            try? await Task.sleep(for: .seconds(2))
            hasWaited = true
        }
        // (on the lock screen too, from the moment the call is known to be open)
        .onChange(of: call?.isOpen == true, initial: true) { _, isOpen in if isOpen { lock.open(id, crew: crew) } }
        .task(id: phase == .active) { if phase == .active { await live.follow(id) } }
        .task(id: phase == .active) { if phase == .active { await crew.follow(id) } }
        .task(id: phase == .active && call?.isOpen == true && call?.point != nil) {
            if phase == .active, call?.isOpen == true, call?.point != nil { await live.followRigs() }
        }
        .task(id: Shown(isActive: phase == .active, place: call?.whereabouts)) {
            if phase == .active { await live.followSurroundings(id, at: call?.whereabouts) }
        }
    }

    /// What is always in sight, and under it the tabs: all of them are there, one in front, so that each keeps its place.
    private func page(_ call: SizeUp) -> some View {
        VStack(spacing: 0) {
            if !isAllScrolled {
                top(call).padding(.horizontal).padding(.vertical, 8)
                Divider()
            }
            ZStack {
                ForEach(CallTab.allCases, id: \.self) { one in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            if isAllScrolled { top(call) }
                            content(one, call)
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 10)
                    }
                    .refreshable {
                        await live.readCall(id)
                        await live.readSurroundings(id, at: call.whereabouts)
                    }
                    .opacity(tab == one ? 1 : 0)
                    .allowsHitTesting(tab == one)
                    .accessibilityHidden(tab != one)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }
        }
        // (a banner over the page pushes all of it down)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { shifted(from: $0, to: $1) }
    }

    private func top(_ call: SizeUp) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                CallHeading(call: call)
                // (a mayday takes room of its own: one hazard is written out then, the rest named)
                if !call.critical.isEmpty { Hazards(facts: call.critical, limit: isAllScrolled ? nil : urgentAlarms ? 1 : 2, isAll: $isReadingHazards) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shifted(from: $0, to: $1) }
            if call.isOpen, crew.mayAnswer(call.id), !isLoading || hasWaited || live.callFailure[id] != nil {
                MyAnswer(call: id, isChanging: $isChanging, isSettling: isSettling, settle: settle)
            }
        }
    }

    private func settle() { (isSettling, moves) = (true, moves + 1) }

    private func shifted(from old: CGFloat, to new: CGFloat) { if abs(new - old) > 8 { settle() } }

    private static var settling: Duration {
        #if DEBUG
        // `SIZEUP_SETTLE`: for the tests, long enough to tap within.
        if let seconds = ProcessInfo.processInfo.environment["SIZEUP_SETTLE"].flatMap(Double.init) { return .seconds(seconds) }
        #endif
        return .milliseconds(700)
    }

    // One line for each thing on a tab.
    @ViewBuilder private func content(_ tab: CallTab, _ call: SizeUp) -> some View {
        switch tab {
        case .sizeUp:
            // (the call can't be read, and the alert may be newer than what is known of it)
            if live.callFailure[id] != nil, let alert = alerts.about[id] { AlertCard(alert: alert); Divider() }
            if isLoading { loading }
            map(call)
            if !isLoading { WaterSection(water: around?.water, oldSince: known?.isWaterOld == true ? around?.waterAsOf : nil) }
            if !call.remarks.isEmpty { Section(title: "Remarks") { Text(call.remarks) } }
            if case .known(let building)? = around?.building { BuildingBrief(building: building) { self.tab = .building } }
        case .building:
            if isLoading { loading }
            facts(call)
            if let around { BuildingSection(building: around.building) }
            if let around { HistorySection(history: around.history) }
        case .crew:
            if let list = crew.coming[id], list.isOpen { ComingCounts(list: list, hasFailed: crew.comingFailure[id] != nil) }
            if let list = crew.coming[id], !list.answers.isEmpty { ComingSection(list: list, isOld: crew.comingFailure[id] != nil) }
            if !call.units.isEmpty { Units(units: call.units) }
            if call.units.isEmpty, crew.coming[id].map({ $0.answers.isEmpty && !$0.isOpen }) ?? true { nothing("No units or answers yet") }
        case .radio:
            if isLoading { loading }
            if !call.radio.isEmpty { RadioSection(lines: call.radio) }
            else if !isLoading { nothing("Nothing on the radio about this call yet") }
        }
    }

    private var loading: some View { ProgressView("Loading what's known here").frame(maxWidth: .infinity) }

    private func nothing(_ words: LocalizedStringKey) -> some View { Text(words).foregroundStyle(.quiet) }

    @ViewBuilder private func map(_ call: SizeUp) -> some View {
        if call.point != nil {
            // (by the clock too: a place grows old while nothing comes in)
            TimelineView(.periodic(from: .now, by: 10)) { time in
                LayeredMap(call: call, water: around?.water, rigs: call.isOpen ? RigMark.marks(of: live.places, on: call, now: live.now(time.date)) : [],
                           firehouses: crew.roster?.firehouses ?? [], height: mapHeight)
            }
        }
    }

    /// As tall as leaves the nearest hydrant in sight under it.
    private var mapHeight: CGFloat { isAllScrolled || room == 0 ? 300 : min(340, max(160, room - 135)) }

    @ViewBuilder private func facts(_ call: SizeUp) -> some View {
        ForEach(SizeUp.Topic.allCases, id: \.self) { topic in
            let facts = call.facts[topic, default: []].filter { !$0.isHighPriority }
            if !facts.isEmpty { Section(title: LocalizedStringKey(topic.title)) { ForEach(facts) { FactRow(fact: $0, under: topic.title) } } }
        }
        if !isLoading, call.facts.isEmpty { nothing("No notes or pre-plan for this address") }
    }

    private var urgentAlarms: Bool { live.alarms.contains(where: \.isUrgent) }

    /// What on the Radio tab can't wait: priority messages, and alarms of this call.
    private var urgent: Set<String> {
        Set((call?.radio.filter(\.isEmergency).map(\.id) ?? []) + live.alarms.filter { $0.callID == id && $0.isUrgent }.map { "alarm \($0.id)" })
    }

    private func news(_ call: SizeUp) -> [CallTab: TabNews] {
        let notes = call.facts.values.joined().count { !$0.isHighPriority }
        let coming = crew.coming[id].map { $0.count(.arrived) + $0.count(.toScene) + $0.count(.toStation) } ?? 0
        return [
            .building: TabNews(count: notes, spoken: notes == 0 ? "" : String(localized: "\(notes) notes")),
            .crew: TabNews(count: coming, spoken: coming == 0 ? "" : String(localized: "\(coming) coming")),
            .radio: TabNews(count: call.radio.count, spoken: call.radio.isEmpty ? "" : String(localized: "\(call.radio.count) messages"),
                            isUrgent: tab != .radio && !urgent.isSubset(of: seen)),
        ]
    }
}

extension View {
    /// Opens a call's link. Each call is a screen of its own (`id`): one put in another's place would keep reading the other.
    func callDestination() -> some View { navigationDestination(for: SizeUp.ID.self) { SizeUpScreen(id: $0).id($0) } }
}

/// What is around a call is read anew when either changes.
private struct Shown: Equatable {
    let isActive: Bool
    let place: CallPlace?
}

private struct Units: View {
    let units: [UnitOnCall]

    var body: some View {
        Section(title: "Units") {
            ForEach(units) { unit in
                HStack(alignment: .firstTextBaseline) {
                    Text(unit.name).font(.title3.monospaced().bold())
                    Text(unit.status).foregroundStyle(unit.progress == .clear ? Color.quiet : .primary)
                    Spacer()
                    if let since = unit.since { Text(since.clock).monospacedDigit().foregroundStyle(.quiet) }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct Section<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.bold()).foregroundStyle(.quiet).accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

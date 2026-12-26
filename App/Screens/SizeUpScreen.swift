import SizeUpKit
import SwiftUI

/// One call, in the order a responder needs it.
struct SizeUpScreen: View {
    let id: SizeUp.ID
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(Alerts.self) private var alerts
    @Environment(RadioPlayer.self) private var radio
    @Environment(LockScreen.self) private var lock
    @Environment(\.scenePhase) private var phase

    /// Where the content is scrolled to, and how tall the screen is.
    @State private var place = Place()
    @State private var position = ScrollPosition()
    /// The screen was scrolled to hold the answer buttons still: something arrived above them.
    @State private var isHeld = false
    @State private var room: CGFloat = 0
    /// The answer buttons wait this long for what goes above them, so that they rarely have to be held.
    @State private var hasWaited = false

    private var call: SizeUp? { live.call(id) }
    /// What is around the call where it is now: never what was around a place it was moved from.
    private var known: LiveHub.Around? { live.surroundings[id].flatMap { $0.place == call?.whereabouts ? $0 : nil } }
    private var around: Surroundings? { known?.around }
    private var isLoading: Bool { live.opened[id] == nil }

    var body: some View {
        ScrollView {
            if let call {
                VStack(alignment: .leading, spacing: 20) {
                    // (the call can't be read, and the alert may be newer than what is known of it)
                    if live.callFailure[id] != nil, let alert = alerts.about[id] { AlertCard(alert: alert); Divider() }
                    Heading(call: call)
                    if !call.critical.isEmpty { Critical(facts: call.critical) }
                    if call.isOpen { OutsideSection(outside: around?.outside) }
                    if call.isOpen, crew.mayAnswer(call.id), hasWaited || (!isLoading && around != nil) {
                        MyAnswer(call: id)
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("call")).minY } action: { hold(from: $0, to: $1) }
                    }
                    // (under the buttons: it goes away, and nothing over them may shrink)
                    if isLoading { ProgressView("Loading what's known here").frame(maxWidth: .infinity) }
                    if call.point != nil {
                        // (by the clock too: a place grows old while nothing comes in)
                        TimelineView(.periodic(from: .now, by: 10)) { time in
                            CallMap(call: call, water: around?.water, rigs: call.isOpen ? RigMark.marks(of: live.places, on: call, now: live.now(time.date)) : [],
                                    firehouses: crew.roster?.firehouses ?? [])
                        }
                        .frame(height: 300).clipShape(.rect(cornerRadius: 12))
                    }
                    if call.isOpen { QuietLine(outside: around?.outside) }
                    if !isLoading { WaterSection(water: around?.water, oldSince: known?.isWaterOld == true ? around?.waterAsOf : nil) }
                    if !call.remarks.isEmpty { Section(title: "Remarks") { Text(call.remarks) } }
                    if let around { BuildingSection(building: around.building) }
                    if !call.units.isEmpty { Units(units: call.units) }
                    if let list = crew.coming[id], !list.answers.isEmpty { ComingSection(list: list, isOld: crew.comingFailure[id] != nil) }
                    ForEach(SizeUp.Topic.allCases, id: \.self) { topic in
                        let facts = call.facts[topic, default: []].filter { !$0.isHighPriority }
                        if !facts.isEmpty { Section(title: topic.title) { ForEach(facts) { FactRow(fact: $0) } } }
                    }
                    if !isLoading, call.facts.isEmpty { Text("No notes or pre-plan for this address").foregroundStyle(.quiet) }
                    if !call.radio.isEmpty { RadioSection(lines: call.radio) }
                    if let around { HistorySection(history: around.history) }
                }
                .padding()
                // (long enough to be scrolled as far as holding the buttons needs)
                .frame(minHeight: room, alignment: .top)
                .coordinateSpace(.named("call"))
            } else if let alert = alerts.about[id] {
                VStack(alignment: .leading, spacing: 12) {
                    AlertCard(alert: alert)
                    if let failure = live.callFailure[id] { Text("\(failure.title). \(failure == .noSuchCall ? failure.advice : "This may be out of date.")").font(.headline) } else { ProgressView() }
                }
                .padding()
            }
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: Place.self) {
            Place(offset: $0.contentOffset.y + $0.contentInsets.top, height: $0.containerSize.height - $0.contentInsets.top - $0.contentInsets.bottom)
        } action: { old, new in
            place = new
            if old.offset > 1, new.offset <= 1 { isHeld = false }
        }
        .overlay(alignment: .top) {
            if isHeld, place.offset > 60, let call { MoreAbove(address: call.address) { withAnimation { position.scrollTo(edge: .top) } } }
        }
        .task {
            try? await Task.sleep(for: .seconds(1))
            hasWaited = true
        }
        .overlay { if call == nil, alerts.about[id] == nil, let failure = live.callFailure[id] { ContentUnavailableView(failure.title, systemImage: "questionmark.circle", description: Text(failure.advice)) } }
        .safeAreaInset(edge: .top, spacing: 0) { Banners(call: id) }
        .navigationTitle(call?.number ?? "Call")
        .navigationBarTitleDisplayMode(.inline)
        // (the whole screen for the call: the tabs would lie over its last lines)
        .toolbarVisibility(.hidden, for: .tabBar)
        // (its pause button leaves with the screen)
        .onDisappear { radio.stop() }
        .refreshable {
            await live.readCall(id)
            await live.readSurroundings(id, at: call?.whereabouts)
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

    /// Something above the answer buttons changed height: scroll by as much, so they stay where the finger is going.
    private func hold(from old: CGFloat, to new: CGFloat) {
        // (buttons not yet down to on screen have no finger near them)
        guard abs(new - old) > 0.5, old - place.offset < place.height else { return }
        let offset = max(0, place.offset + new - old)
        room = max(room, offset + place.height)
        place.offset = offset
        position.scrollTo(y: offset)
        if new > old { isHeld = true }
    }
}

private struct Place: Equatable {
    var offset: CGFloat = 0
    var height: CGFloat = 0
}

/// Says that the top of the call has moved up out of sight, and whose call it is.
private struct MoreAbove: View {
    let address: String
    let show: () -> Void

    var body: some View {
        Button(action: show) {
            Label("More above · \(address)", systemImage: "arrow.up")
                .font(.headline)
                .foregroundStyle(.black)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal)
                .background(Color.stale)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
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

private struct Heading: View {
    let call: SizeUp
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(call.title).font(.title2.bold()).foregroundStyle(call.isEmergency ? Color.emergency : .primary)
                Spacer()
                if call.isOpen { Elapsed(since: call.created).font(.title3) } else { Text("Closed").foregroundStyle(.quiet) }
            }
            Text(call.address).font(.title.bold()).textSelection(.enabled)
            if !call.crossStreets.isEmpty { Text(call.crossStreets).font(.title3).foregroundStyle(.quiet) }
            if let directions = call.directions {
                Button { openURL(directions) } label: {
                    Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill").frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
            }
        }
    }
}

private struct Critical: View {
    let facts: [Fact]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(facts) { fact in
                if fact.id != facts.first?.id { Divider().overlay(.white.opacity(0.4)) }
                FactRow(fact: fact, isCritical: true).padding(12)
            }
        }
        .foregroundStyle(.white)
        .background(Color.critical, in: .rect(cornerRadius: 12))
    }
}

private struct FactRow: View {
    let fact: Fact
    var isCritical = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                // (the same drawing as on the map)
                if fact.point != nil { Image(uiImage: MapArt.preplan(PreplanKind(code: fact.kind), side: 24)).accessibilityHidden(true) }
                Text(fact.title).font(isCritical ? .subheadline.bold() : .headline)
                if let floor = fact.floor { Text("Level \(floor)").font(.subheadline) }
                if fact.isReviewDue { Text("Needs review").font(.subheadline.italic()) }
            }
            if !fact.text.isEmpty { Text(fact.text).font(isCritical ? .title3.weight(.semibold) : .body) }
            if let nearby = fact.nearby { Text(nearby.isEmpty ? "Matched by location" : "Matched by location: \(nearby)").font(.subheadline.italic()) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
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

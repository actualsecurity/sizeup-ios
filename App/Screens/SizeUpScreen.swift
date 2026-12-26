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
    @Environment(Route.self) private var route
    @Environment(SiteAdditions.self) private var additions
    @Environment(SiteSession.self) private var site
    /// Photos of the place, on its map.
    @State private var photos: [SiteRecord.Photo] = []
    @State private var photo: SiteRecord.Photo?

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
                    if isLoading { ProgressView("Loading what's known here").frame(maxWidth: .infinity) }
                    if !call.critical.isEmpty { Critical(facts: call.critical) }
                    if call.isOpen, crew.mayAnswer(call.id) { MyAnswer(call: id) }
                    if call.point != nil {
                        // (by the clock too: a place grows old while nothing comes in)
                        TimelineView(.periodic(from: .now, by: 10)) { time in
                            CallMap(call: call, water: around?.water, rigs: call.isOpen ? RigMark.marks(of: live.places, on: call, now: live.now(time.date)) : [],
                                    firehouses: crew.roster?.firehouses ?? [], photos: photos) { id in photo = photos.first { $0.id == id } }
                        }
                        .frame(height: 300).clipShape(.rect(cornerRadius: 12))
                        if additions.mayAdd { SiteButton(waiting: additions.waiting(at: place(of: call)).count) { openSite(call) } }
                    }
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
            } else if let alert = alerts.about[id] {
                VStack(alignment: .leading, spacing: 12) {
                    AlertCard(alert: alert)
                    if let failure = live.callFailure[id] { Text("\(failure.title). \(failure == .noSuchCall ? failure.advice : "This may be out of date.")").font(.headline) } else { ProgressView() }
                }
                .padding()
            }
        }
        .overlay { if call == nil, alerts.about[id] == nil, let failure = live.callFailure[id] { ContentUnavailableView(failure.title, systemImage: "questionmark.circle", description: Text(failure.advice)) } }
        .safeAreaInset(edge: .top, spacing: 0) { Banners(call: id) }
        .navigationTitle(call?.number ?? "Call")
        .navigationBarTitleDisplayMode(.inline)
        // (the whole screen for the call: the tabs would lie over its last lines)
        .toolbarVisibility(.hidden, for: .tabBar)
        // (its pause button leaves with the screen)
        .onDisappear { radio.stop() }
        .sheet(item: $photo) { SitePhotoScreen(photo: $0) }
        // (again when something was sent: it may be a photo of this place)
        .task(id: SiteRead(place: call?.whereabouts, sent: additions.sent, isActive: phase == .active)) {
            guard phase == .active, let call, call.point != nil, let hub = additions.hub else { return }
            if let record = try? await hub.record(at: place(of: call)) { photos = record.photos }
        }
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
}

extension View {
    /// Opens a call's link. Each call is a screen of its own (`id`): one put in another's place would keep reading the other.
    func callDestination() -> some View { navigationDestination(for: SizeUp.ID.self) { SizeUpScreen(id: $0).id($0) } }
}

private extension SizeUpScreen {
    func place(of call: SizeUp) -> SitePlace {
        SitePlace(call.point ?? Point(latitude: 0, longitude: 0), address: call.street, call: call.id)
    }

    func openSite(_ call: SizeUp) {
        site.path = [.place(place(of: call))]
        route.sheet = .site
    }
}

private struct SiteRead: Equatable {
    let place: CallPlace?
    let sent: Int
    let isActive: Bool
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

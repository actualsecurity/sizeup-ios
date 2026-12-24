import SizeUpKit
import SwiftUI

/// One call, in the order a responder needs it.
struct SizeUpScreen: View {
    let id: SizeUp.ID
    @Environment(LiveHub.self) private var live
    @Environment(\.scenePhase) private var phase

    /// The full call, or what the list already knew while it loads.
    private var call: SizeUp? { live.opened[id] ?? live.calls.first { $0.id == id } }
    /// What is around the call where it is now: never what was around a place it was moved from.
    private var known: LiveHub.Around? { live.surroundings[id].flatMap { $0.point == call?.point ? $0 : nil } }
    private var around: Surroundings? { known?.around }
    private var isLoading: Bool { live.opened[id] == nil }

    var body: some View {
        ScrollView {
            if let call {
                VStack(alignment: .leading, spacing: 20) {
                    Heading(call: call)
                    if isLoading { ProgressView("Loading what's known here").frame(maxWidth: .infinity) }
                    if !call.critical.isEmpty { Critical(facts: call.critical) }
                    if call.point != nil { CallMap(call: call, water: around?.water).frame(height: 300).clipShape(.rect(cornerRadius: 12)) }
                    if !isLoading { WaterSection(water: around?.water, oldSince: known?.isWaterOld == true ? around?.waterAsOf : nil) }
                    if !call.remarks.isEmpty { Section(title: "Remarks") { Text(call.remarks) } }
                    if let around { BuildingSection(building: around.building) }
                    if !call.units.isEmpty { Units(units: call.units) }
                    ForEach(SizeUp.Topic.allCases, id: \.self) { topic in
                        let facts = call.facts[topic, default: []].filter { !$0.isHighPriority }
                        if !facts.isEmpty { Section(title: topic.title) { ForEach(facts) { FactRow(fact: $0) } } }
                    }
                    if !isLoading, call.facts.isEmpty { Text("No notes or pre-plan for this address").foregroundStyle(.secondary) }
                    if !call.radio.isEmpty { RadioSection(lines: call.radio) }
                    if let around { HistorySection(history: around.history) }
                }
                .padding()
            }
        }
        .overlay { if call == nil, let failure = live.failure { ContentUnavailableView(failure.title, systemImage: "questionmark.circle", description: Text(failure.advice)) } }
        .safeAreaInset(edge: .top, spacing: 0) { Banners(call: id) }
        .navigationTitle(call?.number ?? "Call")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await live.refresh(id)
            await live.readSurroundings(id, at: call?.point)
        }
        .task(id: phase == .active) { if phase == .active { await live.follow(id) } }
        .task(id: Place(isShown: phase == .active, point: call?.point)) {
            if phase == .active { await live.followSurroundings(id, at: call?.point) }
        }
    }
}

/// What is around a call is read anew when either changes.
private struct Place: Equatable {
    let isShown: Bool
    let point: Point?
}

private struct Heading: View {
    let call: SizeUp
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(call.title).font(.title2.bold()).foregroundStyle(call.isEmergency ? Color.emergency : .primary)
                Spacer()
                if call.isOpen { Elapsed(since: call.created).font(.title3) } else { Text("Closed").foregroundStyle(.secondary) }
            }
            Text(call.address).font(.title.bold()).textSelection(.enabled)
            if !call.crossStreets.isEmpty { Text(call.crossStreets).font(.title3).foregroundStyle(.secondary) }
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
                if fact.point != nil { Image(systemName: fact.symbol).foregroundStyle(isCritical ? .white : .blue).accessibilityHidden(true) }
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
                    Text(unit.status).foregroundStyle(unit.progress == .clear ? .secondary : .primary)
                    Spacer()
                    if let since = unit.since { Text(since.clock).monospacedDigit().foregroundStyle(.secondary) }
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
            Text(title).font(.subheadline.bold()).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

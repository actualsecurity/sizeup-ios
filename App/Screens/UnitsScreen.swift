import SizeUpKit
import SwiftUI

/// Who is out, who can go, and who can't.
struct UnitsScreen: View {
    @Environment(LiveHub.self) private var live
    @Environment(Route.self) private var route
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            List {
                let onCalls = live.units.filter { if case .onCall = $0.state { true } else { false } }
                if !onCalls.isEmpty { SwiftUI.Section { ForEach(onCalls) { OnCallRow(unit: $0).lineFromEdge() } } header: { ListHeading(title: "On calls") } }
                group("Available", live.units.filter { $0.state == .available })
                group("Other", live.units.filter { $0.state == .other })
                // (last, and said as on the map: "OOS" for the eye, the words for VoiceOver)
                group("OOS", live.units.filter { $0.state == .outOfService }, spoken: "Out of service")
            }
            .listStyle(.plain)
            .overlay {
                if live.units.isEmpty {
                    if live.boardAsOf != nil, live.boardFailure == nil { ContentUnavailableView("No units on the board", systemImage: "truck.box") }
                    else if let failure = live.boardFailure { ContentUnavailableView(failure.title, systemImage: "wifi.exclamationmark", description: Text(failure.advice)) }
                    else { ProgressView() }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { Banners(isPage: true) }
            .navigationTitle("Units")
            .callDestination()
            .refreshable { await live.readBoard() }
            .task(id: phase == .active) { if phase == .active { await live.followManning() } }
        }
    }

    @ViewBuilder private func group(_ title: LocalizedStringKey, _ units: [Rig], spoken: LocalizedStringKey? = nil) -> some View {
        if !units.isEmpty { SwiftUI.Section { ForEach(units) { row($0).lineFromEdge() } } header: { ListHeading(title: title).accessibilityLabel(Text(spoken ?? title)) } }
    }

    /// A tap says who there is for it; with nobody known there is nothing to tap.
    @ViewBuilder private func row(_ unit: Rig) -> some View {
        if unit.manning == nil { UnitRow(unit: unit) } else {
            Button { route.sheet = .manning(unit.id) } label: {
                HStack {
                    UnitRow(unit: unit)
                    Image(systemName: "chevron.right").foregroundStyle(.quiet).accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows who")
        }
    }
}

private extension View {
    /// The line under a row begins at the row's edge, not under the last of its words.
    func lineFromEdge() -> some View { alignmentGuide(.listRowSeparatorLeading) { $0[.leading] } }
}

/// Where it is going, or is; a tap opens the call.
private struct OnCallRow: View {
    let unit: Rig
    @Environment(LiveHub.self) private var live
    @Environment(Route.self) private var route

    var body: some View {
        if let call = unit.callIDs.first {
            NavigationLink(value: call) {
                VStack(alignment: .leading, spacing: 2) {
                    // (the row opens the call; who there is has a button of its own in it)
                    // (the board doesn't say which status was worked out: the call it is on does)
                    UnitRow(unit: unit, isUnconfirmed: live.listed(call)?.units.contains { $0.id == unit.id && $0.isUnconfirmed } ?? false) { route.sheet = .manning(unit.id) }
                    if let call = live.listed(call) { Text(call.address).font(.subheadline) }
                    if unit.callIDs.count > 1 { Text("On \(unit.callIDs.count) calls").font(.subheadline.bold()) }
                }
            }
        }
    }
}

private struct UnitRow: View {
    let unit: Rig
    var isUnconfirmed = false
    /// Where the row itself leads somewhere else.
    var who: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let isStacked = size.isAccessibilitySize
        let layout = isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 1)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        layout {
            VStack(alignment: .leading, spacing: 1) {
                Text(unit.name).font(.title3).fontWeight(unit.isAssumed ? .regular : .bold)
                    .foregroundStyle(unit.isAssumed ? Color.quiet : .primary)
                    .accessibilityLabel(unit.isAssumed ? "\(unit.name), assumed" : unit.name)
                if !unit.title.isEmpty { Text(unit.title).font(.subheadline).foregroundStyle(.quiet) }
                if unit.isSpare { Text("Spare").font(.subheadline.bold()) }
            }
            if !isStacked { Spacer() }
            VStack(alignment: isStacked ? .leading : .trailing, spacing: 1) {
                if !isSaidByHeading {
                    Text.status(unit.status).font(.headline).foregroundStyle(unit.isAssumed || isUnconfirmed ? Color.quiet : .primary)
                    if isUnconfirmed { Text("Not confirmed").font(.subheadline).foregroundStyle(.quiet) }
                }
                if !unit.reason.isEmpty { Text(unit.reason).font(.subheadline).multilineTextAlignment(isStacked ? .leading : .trailing) }
                if unit.state != .available, let since = unit.since { Text(since.clock).font(.subheadline).monospacedDigit().foregroundStyle(.quiet) }
                if let manning = unit.manning {
                    if let who {
                        Button(action: who) { ManningWords(manning: manning, isChief: unit.kind == "chief", isTrailing: !isStacked).frame(minHeight: 44).contentShape(.rect) }
                            .buttonStyle(.borderless)
                    } else { ManningWords(manning: manning, isChief: unit.kind == "chief", isTrailing: !isStacked) }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Under its own heading only: on a call, "Available" is news.
    private var isSaidByHeading: Bool {
        switch unit.state {
        case .available: unit.status == "Available"
        case .outOfService: StatusWords.isOut(unit.status)
        case .onCall, .other: false
        }
    }
}

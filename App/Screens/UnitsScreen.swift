import SizeUpKit
import SwiftUI

/// Who is out, who can go, and who can't.
struct UnitsScreen: View {
    @Environment(LiveHub.self) private var live

    var body: some View {
        NavigationStack {
            List {
                let onCalls = live.units.filter { if case .onCall = $0.state { true } else { false } }
                if !onCalls.isEmpty { SwiftUI.Section { ForEach(onCalls) { OnCallRow(unit: $0) } } header: { ListHeading(title: "On calls") } }
                group("Other", live.units.filter { $0.state == .other })
                group("Out of service", live.units.filter { if case .outOfService = $0.state { true } else { false } })
                group("Available", live.units.filter { $0.state == .available })
            }
            .listStyle(.plain)
            .overlay {
                if live.units.isEmpty {
                    if live.boardAsOf != nil { ContentUnavailableView("No units on the board", systemImage: "truck.box") }
                    else if let failure = live.boardFailure { ContentUnavailableView(failure.title, systemImage: "wifi.exclamationmark", description: Text(failure.advice)) }
                    else { ProgressView() }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { Banners() }
            .navigationTitle("Units")
            .navigationDestination(for: SizeUp.ID.self) { SizeUpScreen(id: $0) }
            .refreshable { await live.readBoard() }
        }
    }

    @ViewBuilder private func group(_ title: LocalizedStringKey, _ units: [Rig]) -> some View {
        if !units.isEmpty { SwiftUI.Section { ForEach(units) { UnitRow(unit: $0) } } header: { ListHeading(title: title) } }
    }
}

/// Where it is going, or is; a tap opens the call.
private struct OnCallRow: View {
    let unit: Rig
    @Environment(LiveHub.self) private var live

    var body: some View {
        if let call = unit.callIDs.first {
            NavigationLink(value: call) {
                VStack(alignment: .leading, spacing: 2) {
                    UnitRow(unit: unit)
                    if let call = live.call(call) { Text(call.address).font(.subheadline) }
                    if unit.callIDs.count > 1 { Text("On \(unit.callIDs.count) calls").font(.subheadline.bold()) }
                }
            }
        }
    }
}

private struct UnitRow: View {
    let unit: Rig

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text(unit.name).font(.title3.bold())
                if !unit.title.isEmpty { Text(unit.title).font(.subheadline).foregroundStyle(.quiet) }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                // (not again what the heading over it says)
                if unit.status != "Available", unit.status != "Out of service" { Text(unit.status).font(.headline) }
                if case .outOfService(let why) = unit.state, !why.isEmpty { Text(why).font(.subheadline).multilineTextAlignment(.trailing) }
                if unit.state != .available, let since = unit.since { Text(since.clock).font(.subheadline).monospacedDigit().foregroundStyle(.quiet) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

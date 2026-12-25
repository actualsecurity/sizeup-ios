import SizeUpKit
import SwiftUI

/// The open calls.
struct BoardScreen: View {
    @Environment(LiveHub.self) private var live
    @Environment(Alerts.self) private var alerts
    @Environment(AlertLine.self) private var line
    @Environment(Route.self) private var route

    var body: some View {
        @Bindable var route = route
        NavigationStack(path: $route.calls) {
            List {
                ForEach(live.calls) { call in NavigationLink(value: call.id) { CallRow(call: call) } }
                let quiet = live.alarms.filter { !$0.isUrgent }
                if !quiet.isEmpty {
                    SwiftUI.Section { ForEach(quiet) { AlarmRow(alarm: $0) } } header: { ListHeading(title: "Radio and aircraft notices") }
                }
            }
            .listStyle(.plain)
            .overlay { if live.calls.isEmpty, live.alarms.allSatisfy(\.isUrgent) { nothing } }
            .safeAreaInset(edge: .top, spacing: 0) { Banners() }
            .navigationTitle("Calls")
            .callDestination()
            .refreshable { await live.readBoard() }
            .toolbar {
                let canCome = !line.isBroken && !line.isStuck && alerts.permission.map { $0.isOn && $0.hasSound && $0.isShown && ($0.isCritical || !Alerts.mayBeCritical) } ?? true
                // (also when the person chose it: this is where they see it)
                let isOn = canCome && [AlertChoices.Kind.dispatch, .prealert, .emergency].allSatisfy { line.standing?.choices[$0] != .off }
                Button(isOn ? "Alerts" : canCome ? "Some alerts are off" : "Alerts are off", systemImage: isOn ? "bell.fill" : "bell.slash.fill") { route.sheet = .alertSettings }.tint(isOn ? .primary : .critical)
            }
        }
    }

    @ViewBuilder private var nothing: some View {
        if live.boardAsOf != nil, live.boardFailure == nil {
            ContentUnavailableView("No open calls", systemImage: "checkmark.circle")
        } else if let failure = live.boardFailure {
            ContentUnavailableView(failure.title, systemImage: "wifi.exclamationmark", description: Text(failure.advice))
        } else {
            ProgressView()
        }
    }
}

private struct CallRow: View {
    let call: SizeUp

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(call.title).font(.headline).foregroundStyle(call.isEmergency ? Color.emergency : .primary)
                Spacer()
                Elapsed(since: call.created)
            }
            Text(call.address).font(.title3.weight(.semibold))
            if !call.crossStreets.isEmpty { Text(call.crossStreets).foregroundStyle(.quiet) }
            if !call.units.isEmpty {
                Text(call.units.map(\.name).joined(separator: "  ")).font(.subheadline.monospaced()).foregroundStyle(.quiet)
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

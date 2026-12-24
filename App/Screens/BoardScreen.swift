import SizeUpKit
import SwiftUI

/// The open calls.
struct BoardScreen: View {
    @Environment(LiveHub.self) private var live
    @Environment(Alerts.self) private var alerts
    @Binding var path: [SizeUp.ID]
    @State private var isAlertsShown = false

    var body: some View {
        NavigationStack(path: $path) {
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
            .navigationDestination(for: SizeUp.ID.self) { SizeUpScreen(id: $0) }
            .refreshable { await live.readBoard() }
            .toolbar {
                let isOn = alerts.permission.map { $0.isOn && $0.hasSound } ?? true
                Button(isOn ? "Alerts" : "Alerts are off", systemImage: isOn ? "bell.fill" : "bell.slash.fill") { isAlertsShown = true }.tint(isOn ? .primary : .critical)
            }
            .sheet(isPresented: $isAlertsShown) { AlertSettingsScreen() }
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

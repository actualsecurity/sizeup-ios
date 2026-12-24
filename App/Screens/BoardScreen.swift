import SizeUpKit
import SwiftUI

/// The open calls.
struct BoardScreen: View {
    @Environment(LiveHub.self) private var live
    @Environment(\.scenePhase) private var phase
    @State private var path = Self.start

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(live.calls) { call in NavigationLink(value: call.id) { CallRow(call: call) } }
                let quiet = live.alarms.filter { !$0.isUrgent }
                if !quiet.isEmpty {
                    SwiftUI.Section("Radio and aircraft notices") { ForEach(quiet) { NoticeRow(alarm: $0) } }
                }
            }
            .listStyle(.plain)
            .overlay { if live.calls.isEmpty, live.alarms.allSatisfy(\.isUrgent) { nothing } }
            .safeAreaInset(edge: .top, spacing: 0) { Banners() }
            .navigationTitle("Calls")
            .navigationDestination(for: SizeUp.ID.self) { SizeUpScreen(id: $0) }
            .refreshable { await live.refresh() }
        }
        .task(id: [phase == .active, path.isEmpty]) {
            if phase == .active, path.isEmpty { await live.follow() }
        }
    }

    /// `SIZEUP_CALL` in the scheme opens on one call: a debug build's way straight to a screen.
    private static var start: [SizeUp.ID] {
        #if DEBUG
        [ProcessInfo.processInfo.environment["SIZEUP_CALL"]].compactMap(\.self)
        #else
        []
        #endif
    }

    @ViewBuilder private var nothing: some View {
        if live.boardAsOf != nil {
            ContentUnavailableView("No open calls", systemImage: "checkmark.circle")
        } else if let failure = live.failure {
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
            if !call.crossStreets.isEmpty { Text(call.crossStreets).foregroundStyle(.secondary) }
            if !call.units.isEmpty {
                Text(call.units.map(\.name).joined(separator: "  ")).font(.subheadline.monospaced()).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

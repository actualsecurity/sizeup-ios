import SizeUpKit
import SwiftUI

/// The calls and alerts of the last day that are over: behind "…", never on the list of calls.
struct PastScreen: View {
    private struct Opened: Identifiable { let id: HeardAlert.ID }
    private struct Read: Equatable {
        let open: Set<SizeUp.ID>
        let isActive: Bool
    }

    @Environment(LiveHub.self) private var live
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    /// Nil until they have been read.
    @State private var closed: [ClosedCall]?
    @State private var failure: HubFailure?
    @State private var opened: Opened?

    var body: some View {
        NavigationStack {
            // (by the clock too: an alert is over, or a day old, while nothing comes in)
            TimelineView(.periodic(from: .now, by: 10)) { _ in
                let calls = closed?.filter { !$0.call.isNotice } ?? [], notices = closed?.filter(\.call.isNotice) ?? []
                let alerts = live.heardAlerts.rows(at: .now, calls: Set(live.calls.map(\.id)), alarms: Banners.shown(of: live.alarms)).earlier
                List {
                    SwiftUI.Section {
                        if let failure { Label("Can't read past calls. \(failure.title)", systemImage: "wifi.exclamationmark").font(.headline) }
                        else if closed == nil { ProgressView().frame(maxWidth: .infinity) }
                        else if calls.isEmpty { Text("None").foregroundStyle(.quiet) }
                        ForEach(calls) { ClosedRow(one: $0) }
                    } header: { ListHeading(title: "Calls") }
                    if !alerts.isEmpty {
                        SwiftUI.Section { ForEach(alerts) { HeardAlertRow(row: $0) { opened = .init(id: $0) } } } header: { ListHeading(title: "Airport and radio alerts") }
                    }
                    if !notices.isEmpty {
                        SwiftUI.Section { ForEach(notices) { ClosedRow(one: $0) } } header: { ListHeading(title: "Notices") }
                    }
                }
                .listStyle(.plain)
            }
            .safeAreaInset(edge: .top, spacing: 0) { Banners() }
            .navigationTitle("Last 24 hours").navigationBarTitleDisplayMode(.inline)
            .callDestination()
            .refreshable { await read() }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(.primary) } }
        }
        // (over the list: "Done" goes back to it)
        .sheet(item: $opened) { HeardAlertScreen(named: $0.id, alert: nil) }
        // (again once a call has left the board: it is one of these now)
        .task(id: Read(open: Set(live.calls.map(\.id)), isActive: phase == .active)) {
            guard phase == .active else { return }
            while !Task.isCancelled, await !read() { try? await Task.sleep(for: .seconds(5)) }
        }
    }

    @discardableResult private func read() async -> Bool {
        do throws(HubFailure) {
            let new = try await live.closedCalls()
            (closed, failure) = (new, nil)
            return true
        } catch {
            if !Task.isCancelled { failure = error }
            return false
        }
    }
}

/// Never drawn as an open one: no red, no running time.
private struct ClosedRow: View {
    let one: ClosedCall
    @Environment(LiveHub.self) private var live

    var body: some View {
        let call = one.call, now = live.now()
        NavigationLink(value: call.id) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(call.title).font(.headline)
                    Spacer()
                    Text(call.created.day(from: now)).monospacedDigit().foregroundStyle(.quiet)
                }
                Text(call.address).font(.title3.weight(.semibold))
                Text([one.closed.map { String(localized: "Closed \($0.day(from: now))") } ?? String(localized: "Closed"), one.outcome].filter { !$0.isEmpty }.joined(separator: " · "))
                    .foregroundStyle(.quiet)
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
        }
    }
}

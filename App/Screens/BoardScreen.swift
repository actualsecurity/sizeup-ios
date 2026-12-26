import SizeUpKit
import SwiftUI

/// The open calls.
struct BoardScreen: View {
    @Environment(LiveHub.self) private var live
    @Environment(Alerts.self) private var alerts
    @Environment(AlertLine.self) private var line
    @Environment(Route.self) private var route
    @Environment(IncomingButton.self) private var incoming
    @Environment(SiteAdditions.self) private var additions
    @Environment(SiteSession.self) private var site

    var body: some View {
        @Bindable var route = route
        NavigationStack(path: $route.calls) {
            List {
                RigRow()
                ForEach(live.calls) { call in NavigationLink(value: call.id) { CallRow(call: call) } }
                let quiet = live.alarms.filter { !$0.isUrgent }
                if !quiet.isEmpty {
                    SwiftUI.Section { ForEach(quiet) { AlarmRow(alarm: $0) } } header: { ListHeading(title: "Radio and aircraft notices") }
                }
                // (below the calls: it can wait for them)
                NotSentRow()
                SignInAgainRow()
            }
            .listStyle(.plain)
            .overlay { if live.calls.isEmpty, live.alarms.allSatisfy(\.isUrgent) { nothing.allowsHitTesting(false) } }
            .safeAreaInset(edge: .top, spacing: 0) { Banners() }
            .safeAreaInset(edge: .bottom, spacing: 0) { IncomingBar() }
            .navigationTitle("Calls")
            .callDestination()
            .refreshable { await live.readBoard() }
            .toolbar {
                let canCome = !line.isBroken && !line.isStuck && alerts.permission.map { $0.isOn && $0.hasSound && $0.isShown && ($0.isCritical || !Alerts.mayBeCritical) } ?? true
                // (also when the person chose it: this is where they see it)
                let isOn = canCome && [AlertChoices.Kind.dispatch, .prealert, .emergency].allSatisfy { line.standing?.choices[$0] != .off }
                Button(isOn ? "Alerts" : canCome ? "Some alerts are off" : "Alerts are off", systemImage: isOn ? "bell.fill" : "bell.slash.fill") { route.sheet = .alertSettings }.tint(isOn ? .primary : .critical)
            }
            .toolbar {
                // (no menu with nothing in it)
                if incoming.canSend || additions.mayAdd {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu("More", systemImage: "ellipsis.circle") {
                            if incoming.canSend { Button("Send incoming call", systemImage: "megaphone") { route.sheet = .incoming } }
                            if additions.mayAdd {
                                Button("Site information", systemImage: "building.2") {
                                    site.path = []
                                    route.sheet = .site
                                }
                            }
                        }
                        .tint(.primary)
                    }
                }
            }
        }
    }

    @ViewBuilder private var nothing: some View {
        switch EmptyBoard(asOf: live.boardAsOf, failure: live.boardFailure) {
        case .noCalls: ContentUnavailableView("No open calls", systemImage: "checkmark.circle")
        case .failed(let failure): ContentUnavailableView(failure.title, systemImage: "wifi.exclamationmark", description: Text(failure.advice))
        case .reading: ProgressView()
        }
    }
}

/// In the last two weeks of a sign-in.
private struct SignInAgainRow: View {
    @Environment(Account.self) private var account
    @Environment(\.webAuthenticationSession) private var browser

    var body: some View {
        if let ends = account.sessionEnds, SignInWarning.isDue(ends, now: .now) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Sign in again by \(SignInWarning.lastDay(before: ends).formatted(.dateTime.weekday(.wide).month().day()))").font(.headline)
                Text("After that this phone gets no calls or alerts.")
                if let failure = account.failure { Label(failure.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical) }
                Button { Task { await account.signIn(through: browser) } } label: { Text("Sign in again").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.borderedProminent).font(.headline).disabled(account.isBusy)
            }
            .padding(.vertical, 8)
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

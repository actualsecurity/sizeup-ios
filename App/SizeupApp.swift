import SizeUpKit
import SwiftUI

@main
struct SizeupApp: App {
    @State private var account = Account(hub: .configured)
    @State private var live: LiveHub
    @State private var crew: Crew
    @State private var alerts = Alerts()
    @State private var route = Route()

    init() {
        let hub = Hub.configured, crew = Crew(hub: hub.client, store: hub.outbox, phone: .this)
        _crew = State(initialValue: crew)
        _live = State(initialValue: LiveHub(client: hub.client, crew: crew))
    }

    var body: some Scene {
        WindowGroup {
            Root()
                .environment(account)
                .environment(live)
                .environment(crew)
                .environment(alerts)
                .environment(route)
                .tint(.accentColor)
        }
    }
}

private struct Root: View {
    @Environment(Account.self) private var account
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(Alerts.self) private var alerts
    @Environment(Route.self) private var route
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            switch account.state {
            case .unknown: Waiting()
            case .noHub: ContentUnavailableView("No hub set", systemImage: "exclamationmark.triangle", description: Text("This version of the app was built without one."))
            case .signedOut: SignInScreen()
            case .signedIn: Tabs().id(account.person)
            }
        }
        .task(id: phase == .active) { if phase == .active { await account.read() } }
        .task { await account.follow() }
        .task { await account.followEnds() }
        .onAppear { account.makeWay = { forget(keepingTapped: false) } }
        .onChange(of: account.sessionEnds, initial: true) { if account.state != .unknown { alerts.warn(before: account.sessionEnds) } }
        // (iOS takes none before the person has allowed them)
        .onChange(of: alerts.permission?.isOn) { if account.state == .signedIn { alerts.warn(before: account.sessionEnds) } }
        .onChange(of: account.state) { old, state in
            // Nothing of a call stays for whoever has the phone next.
            guard state == .signedOut else { return }
            // (also what was kept when the app was ended before it could forget)
            crew.forget()
            alerts.warn(before: nil)
            guard old == .signedIn else { return }
            forget(keepingTapped: account.failure == .signInNeeded)
        }
    }

    private func forget(keepingTapped: Bool) {
        crew.forget()
        live.forget()
        alerts.forget(keepingTapped: keepingTapped)
        route.reset()
    }

    /// The keychain can't be read yet. It takes no time at all, unless the phone was just restarted.
    private struct Waiting: View {
        @Environment(Account.self) private var account
        @State private var isLong = false

        var body: some View {
            VStack(spacing: 16) {
                if isLong {
                    Text("Can't read this phone's sign-in").font(.headline)
                    Button("Try again") { Task { await account.read() } }.buttonStyle(.borderedProminent)
                }
            }
            .task {
                try? await Task.sleep(for: .seconds(2))
                isLong = true
            }
        }
    }
}

private struct Tabs: View {
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(Alerts.self) private var alerts
    @Environment(\.scenePhase) private var phase
    @Environment(Route.self) private var route

    var body: some View {
        @Bindable var route = route
        TabView(selection: $route.place) {
            Tab("Calls", systemImage: "flame.fill", value: .calls) { BoardScreen() }.badge(live.calls.count)
            Tab("Units", systemImage: "truck.box.fill", value: .units) { UnitsScreen() }
            if crew.roster != nil { Tab("Duty", systemImage: "person.2.fill", value: .duty) { DutyScreen() } }
        }
        .sheet(item: $route.sheet) { sheet in
            switch sheet {
            case .alertSettings: AlertSettingsScreen()
            case .emergencies: EmergenciesScreen()
            case .alert(let alert): AlertScreen(alert: alert)
            }
        }
        .task(id: phase == .active) {
            guard phase == .active else { return }
            await alerts.readPermission()
            await live.followBoard()
        }
        .task(id: phase == .active) { if phase == .active { await live.listen() } }
        .task(id: phase == .active) { if phase == .active { await crew.followRoster() } }
        .task { await crew.deliver() }
        .onChange(of: crew.roster == nil) { _, isGone in if isGone, route.place == .duty { route.place = .calls } }
        .onChange(of: alerts.tapped, initial: true) { _, tapped in
            guard let tapped else { return }
            alerts.tapped = nil
            route.go(to: tapped)
        }
        #if DEBUG
        .task { await alerts.playDebugAlert() }
        #endif
    }
}

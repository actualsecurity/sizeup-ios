import SizeUpKit
import SwiftUI

@main
struct SizeupApp: App {
    @State private var account = Account(signIn: Hub.configured.signIn)
    @State private var live = LiveHub(client: Hub.configured.client)
    @State private var alerts = Alerts()
    @State private var route = Route()

    var body: some Scene {
        WindowGroup {
            Root()
                .environment(account)
                .environment(live)
                .environment(alerts)
                .environment(route)
                .tint(.accentColor)
        }
    }
}

private struct Root: View {
    @Environment(Account.self) private var account
    @Environment(LiveHub.self) private var live
    @Environment(Alerts.self) private var alerts
    @Environment(Route.self) private var route
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            switch account.state {
            case .unknown: Color.clear
            case .signedOut: SignInScreen()
            case .signedIn: Tabs()
            }
        }
        .task(id: phase == .active) { if phase == .active { await account.read() } }
        .onChange(of: live.boardFailure) { _, failure in
            if failure == .signInNeeded || failure == .accountInactive { Task { await account.read(ended: failure) } }
        }
        .onChange(of: account.state) { _, state in
            // Nothing of a call stays for whoever has the phone next.
            if state == .signedOut { live.forget(); alerts.forget(); route.reset() }
        }
    }
}

private struct Tabs: View {
    @Environment(LiveHub.self) private var live
    @Environment(Alerts.self) private var alerts
    @Environment(\.scenePhase) private var phase
    @Environment(Route.self) private var route

    var body: some View {
        @Bindable var route = route
        TabView(selection: $route.place) {
            Tab("Calls", systemImage: "flame.fill", value: .calls) { BoardScreen() }.badge(live.calls.count)
            Tab("Units", systemImage: "truck.box.fill", value: .units) { UnitsScreen() }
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

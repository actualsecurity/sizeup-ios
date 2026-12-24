import SizeUpKit
import SwiftUI

@main
struct SizeupApp: App {
    @State private var live = LiveHub(client: .configured)
    @State private var alerts = Alerts()
    @State private var route = Route()

    var body: some Scene {
        WindowGroup {
            Tabs()
                .environment(live)
                .environment(alerts)
                .environment(route)
                .tint(.accentColor)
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

extension HubClient {
    /// The hub this build reads. There is no sign-in yet, so there is only the local one, in debug builds: sizeup's
    /// tools/mobile_hub.py, which answers a made-up device. `SIZEUP_HUB` in the scheme points at another port.
    static var configured: HubClient? {
        #if DEBUG
        let address = ProcessInfo.processInfo.environment["SIZEUP_HUB"] ?? "http://127.0.0.1:8090"
        guard let hub = URL(string: address), ["127.0.0.1", "localhost"].contains(hub.host()) else { return nil }
        return HubClient(hub: hub, credential: FixedToken("dev-local"))
        #else
        return nil
        #endif
    }
}

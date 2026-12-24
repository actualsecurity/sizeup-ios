import SizeUpKit
import SwiftUI

@main
struct SizeupApp: App {
    @State private var live = LiveHub(client: .configured)
    @State private var alerts = Alerts()

    var body: some Scene {
        WindowGroup {
            Tabs()
                .environment(live)
                .environment(alerts)
                .tint(.accentColor)
        }
    }
}

private struct Tabs: View {
    @Environment(LiveHub.self) private var live
    @Environment(Alerts.self) private var alerts
    @Environment(\.scenePhase) private var phase
    @State private var tab = Place.calls
    @State private var path = Self.start
    @State private var alert: PushAlert?

    private enum Place { case calls, units }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Calls", systemImage: "flame.fill", value: .calls) { BoardScreen(path: $path) }.badge(live.calls.count)
            Tab("Units", systemImage: "truck.box.fill", value: .units) { UnitsScreen() }
        }
        .sheet(item: $alert) { AlertScreen(alert: $0) }
        .task(id: phase == .active) {
            guard phase == .active else { return }
            await alerts.readPermission()
            await live.followBoard()
        }
        .onChange(of: alerts.tapped, initial: true) { _, tapped in if let tapped { go(to: tapped) } }
        #if DEBUG
        .task { await alerts.playDebugAlert() }
        #endif
    }

    /// From wherever the app is: to the alert's call, or to the alert itself while it has none.
    private func go(to tapped: PushAlert) {
        alerts.tapped = nil
        if let call = tapped.callID {
            alert = nil
            tab = .calls
            path = [call]
        } else {
            alert = tapped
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
}

extension HubClient {
    /// The hub this build reads. There is no sign-in yet, so there is only the local one, in debug builds: sizeup's
    /// tools/mobile_hub.py, which answers a made-up device. `SIZEUP_HUB` in the scheme points at another port.
    static var configured: HubClient? {
        #if DEBUG
        let address = ProcessInfo.processInfo.environment["SIZEUP_HUB"] ?? "http://127.0.0.1:8090"
        guard let hub = URL(string: address), ["127.0.0.1", "localhost"].contains(hub.host()) else { return nil }
        return HubClient(hub: hub, token: { "dev-local" })
        #else
        return nil
        #endif
    }
}

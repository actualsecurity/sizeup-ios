import SizeUpKit
import SwiftUI

@main
struct SizeupApp: App {
    @State private var live = LiveHub(client: .configured)

    var body: some Scene {
        WindowGroup {
            Tabs()
                .environment(live)
                .tint(.accentColor)
        }
    }
}

private struct Tabs: View {
    @Environment(LiveHub.self) private var live
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TabView {
            Tab("Calls", systemImage: "flame.fill") { BoardScreen() }.badge(live.calls.count)
            Tab("Units", systemImage: "truck.box.fill") { UnitsScreen() }
        }
        .task(id: phase == .active) { if phase == .active { await live.followBoard() } }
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

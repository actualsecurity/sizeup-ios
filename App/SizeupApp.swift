import SizeUpKit
import SwiftUI

@main
struct SizeupApp: App {
    @UIApplicationDelegateAdaptor(AlertAddress.self) private var address
    @State private var account = Account(hub: .configured)
    @State private var live: LiveHub
    @State private var crew: Crew
    @State private var line: AlertLine
    @State private var alerts = Alerts()
    @State private var route = Route()
    @State private var incoming: IncomingButton

    init() {
        let hub = Hub.configured, crew = Crew(hub: hub.client, store: hub.outbox, phone: .this)
        _crew = State(initialValue: crew)
        _line = State(initialValue: AlertLine(hub: hub.client))
        let incoming = IncomingButton(hub: hub.client, store: hub.press)
        _incoming = State(initialValue: incoming)
        _live = State(initialValue: LiveHub(client: hub.client, crew: crew, incoming: incoming))
    }

    var body: some Scene {
        WindowGroup {
            Root()
                .environment(account)
                .environment(live)
                .environment(crew)
                .environment(line)
                .environment(address)
                .environment(alerts)
                .environment(route)
                .environment(incoming)
                .tint(.accentColor)
        }
    }
}

private struct Root: View {
    @Environment(Account.self) private var account
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(AlertLine.self) private var line
    @Environment(AlertAddress.self) private var address
    @Environment(Alerts.self) private var alerts
    @Environment(Route.self) private var route
    @Environment(IncomingButton.self) private var incoming
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            switch account.state {
            case .unknown: Waiting()
            case .noHub: ContentUnavailableView("Not set up", systemImage: "exclamationmark.triangle", description: Text("This version of the app can't connect."))
            case .signedOut: SignInScreen()
            case .signedIn: Tabs().id(account.person)
            }
        }
        .task(id: phase == .active) { if phase == .active { await account.read() } }
        .task { await account.follow() }
        .task { await account.followEnds() }
        .onAppear { account.makeWay = {
            crew.forget()
            incoming.forget()
            forget(keepingTapped: false)
        } }
        .onChange(of: account.sessionEnds, initial: true) { if account.state != .unknown { alerts.warn(before: account.sessionEnds) } }
        // (iOS takes none before the person has allowed them)
        .onChange(of: alerts.permission?.isOn) { if account.state == .signedIn { alerts.warn(before: account.sessionEnds) } }
        .onChange(of: account.state) { old, state in
            // Nothing of a call stays for whoever has the phone next.
            guard state == .signedOut else { return }
            // (also what was kept when the app was ended before it could forget)
            crew.forget()
            incoming.forget()
            alerts.warn(before: nil)
            address.drop()
            guard old == .signedIn else { return }
            forget(keepingTapped: account.failure == .signInNeeded)
        }
    }

    /// All but what the crew keeps: forgetting that twice would lose that something was left unsent.
    private func forget(keepingTapped: Bool) {
        address.drop()
        live.forget()
        line.forget()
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
    @Environment(AlertLine.self) private var line
    @Environment(AlertAddress.self) private var address
    @Environment(Alerts.self) private var alerts
    @Environment(\.scenePhase) private var phase
    @Environment(Route.self) private var route
    @Environment(IncomingButton.self) private var incoming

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
            case .incoming: IncomingScreen()
            }
        }
        .task(id: phase == .active) {
            guard phase == .active else { return }
            address.ask()
            line.look()
            await alerts.readPermission()
            await live.followBoard()
        }
        .task(id: phase == .active) { if phase == .active { await live.listen() } }
        .task(id: phase == .active) { if phase == .active { await crew.followRoster() } }
        .task { await crew.deliver() }
        .task(id: phase == .active) { if phase == .active { await incoming.follow() } }
        .task { await incoming.deliver() }
        // (the phone goes back into the pocket right after the press)
        .onChange(of: phase) { _, phase in if phase == .background, incoming.isUnanswered { stayAwake() } }
        .task { await line.keep() }
        .onChange(of: phone, initial: true) { if let phone { line.set(phone) } }
        .onChange(of: address.isRefused, initial: true) { if address.isRefused { line.noAddress() } }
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

    /// Asks iOS to let the app go on until the press has its answer.
    private func stayAwake() {
        let task = UIApplication.shared.beginBackgroundTask(withName: "incoming call")
        Task {
            for _ in 0..<25 where incoming.isUnanswered { try? await Task.sleep(for: .seconds(1)) }
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    /// What the hub must know of this phone, once all of it is known.
    private var phone: AlertPhone? {
        guard let token = address.token, let permission = alerts.permission else { return nil }
        return AlertPhone(token: token, isSandbox: AlertAddress.isSandbox, permission: permission.status, critical: permission.critical)
    }
}

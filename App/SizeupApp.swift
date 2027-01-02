import SizeUpKit
import SizeUpLock
import SwiftUI

@main
struct SizeupApp: App {
    @UIApplicationDelegateAdaptor(AlertAddress.self) private var address
    @State private var account: Account
    @State private var live: LiveHub
    @State private var crew: Crew
    @State private var line: AlertLine
    @State private var alerts: Alerts
    @State private var route: Route
    @State private var radio: RadioPlayer
    @State private var listener: Listener
    @State private var incoming: IncomingButton
    @State private var lock: LockScreen
    @State private var sharer: RigSharer
    @State private var auto: AutoDuty
    @State private var additions: SiteAdditions
    @State private var site = SiteSession()
    @State private var layers: HubLayers
    @State private var own: OwnProfile
    @State private var stars: RigStars
    @State private var mapData: MapData
    private let mapUpkeep: MapUpkeep
    private let widget: HomeWidget
    private let actions: QuickActions
    private let timing: AlertTiming

    init() {
        let hub = Hub.configured, signal = SignalWatch(hub: hub.url)
        let crew = Crew(hub: hub.client, store: hub.outbox, phone: .this(waking: signal))
        let auto = AutoDuty(client: hub.client)
        _auto = State(initialValue: auto)
        // (an unsent "off" or leaving goes by the same wake as an unsent answer)
        auto.wake = { signal.wait(true) }
        auto.othersWait = { crew.mayBeWaiting }
        signal.alsoWaiting = { auto.session.mayBeWaiting }
        AlertAddress.signal = signal
        // (at once: iOS may have started the app for a circle, and what it saw waits for the watching)
        Task {
            await auto.resume()
            await auto.confirm()
        }
        _crew = State(initialValue: crew)
        let account = Account(hub: hub)
        _account = State(initialValue: account)
        _line = State(initialValue: AlertLine(hub: hub.client))
        let incoming = IncomingButton(hub: hub.client, store: hub.press, phone: .this)
        _incoming = State(initialValue: incoming)
        let live = LiveHub(client: hub.client, crew: crew, incoming: incoming)
        _live = State(initialValue: live)
        let lock = LockScreen(client: hub.client, crew: crew), listener = Listener(hub: hub.client)
        // (once a page, when the radio is quiet, and it waits its turn behind whatever VoiceOver is saying)
        listener.onPage = { words in
            var said = AttributedString(words)
            said.accessibilitySpeechAnnouncementPriority = .low
            AccessibilityNotification.Announcement(said).post()
        }
        lock.isRefreshWanted = { crew.mayBeWaiting || auto.session.mayBeWaiting || auto.session.isOn }
        crew.saidNotByHand = { lock.reflect() }
        signal.send = {
            let had = crew.mayBeWaiting
            let pause = await crew.sendWaiting()
            await auto.resume()
            // (what goes late reaches the card too)
            if had { await lock.readAgain() }
            await auto.confirm()
            return pause ?? (auto.session.mayBeWaiting ? .seconds(300) : nil)
        }
        _lock = State(initialValue: lock)
        _additions = State(initialValue: SiteAdditions(hub: hub.site, shelf: .onThisPhone))
        // (made here: a tap that starts the app is told to it right away, with no screen at all)
        let alerts = Alerts()
        alerts.onAnswer = { answer, call in
            // (only the alert of a call has the buttons; one that is a notice by now loses its card at the next read)
            lock.answered(answer, to: call, isNotice: false)
            await crew.answerFromAlert(answer, call: call)
            await lock.readAgain()
            // (not waited for: the answer is done)
            Task { await auto.confirm() }
        }
        alerts.onUndo = {
            await crew.undo($0)
            await lock.readAgain()
        }
        // (not sent now: it is kept, and the row and the call's page say so)
        alerts.onAcknowledge = { call in await crew.acknowledgeFromAlert(call) }
        _alerts = State(initialValue: alerts)
        let sharer = RigSharer(client: hub.client)
        alerts.onNotInRig = { await sharer.say(inRig: false) }
        alerts.onRigAnswer = { await sharer.say(inRig: $0) }
        crew.heardRig = { sharer.heard(withAnswer: $0, asOf: $1, sent: $2) }
        crew.rigMoment = { sharer.share.moment }
        live.rigMoment = { sharer.share.moment }
        _sharer = State(initialValue: sharer)
        // (an alert wakes the app: also a chance to send what didn't go)
        let widget = HomeWidget(client: hub.client, crew: crew)
        self.widget = widget
        AlertAddress.arrived = { isOnScreen in widget.markOld(isDrawn: isOnScreen) }
        // (kept between runs only with a real sign-in, like the layers)
        let times = AlertTimes(hub: hub.client, file: hub.outbox == nil ? nil : KeptFile(URL.applicationSupportDirectory.appending(path: "alert-times.json")))
        // (never before an answer or a duty change that still waits)
        let lookAtAlerts: @MainActor @Sendable () async -> Void = {
            await times.saw(reading: { await Alerts.delivered() }, isSignedIn: { account.state != .signedOut })
        }
        let tellTimes: @MainActor @Sendable () async -> Void = {
            guard account.state != .signedOut else { return }
            await lookAtAlerts()
            if account.state != .signedOut, !crew.mayBeWaiting, !auto.session.mayBeWaiting { await times.send() }
        }
        AlertAddress.timed = { userInfo, at in if account.state != .signedOut { times.woken(userInfo, at: at) } }
        AlertAddress.woken = {
            listener.makeWay()           // (an alert that wakes the app turns the live radio down too)
            async let card: Void = lock.readAgain()
            async let home: Void = widget.readAgain()
            _ = await (card, home)
            await auto.checked(.alert) {
                await auto.resume()
                // (it gets only the time iOS has left, and goes before the look, which takes some)
                await tellTimes()
                await auto.confirm()
            }
        }
        alerts.onTimed = { send, date in if account.state != .signedOut { times.tapped(send, delivered: date) } }
        alerts.onPresented = { send, date in if account.state != .signedOut { times.presented(send, at: date) } }
        timing = AlertTiming(times: times, look: lookAtAlerts, tell: tellTimes)
        // (kept between runs only with a real sign-in: a local hub's made-up device keeps nothing)
        _layers = State(initialValue: HubLayers(hub: hub.client, folder: hub.outbox == nil ? nil : URL.applicationSupportDirectory.appending(path: "layers")))
        // (a local hub's made-up device keeps nothing between runs)
        let upkeep = MapUpkeep()
        upkeep.callCameAt = { live.calls.map(\.created).max().map { Date.now.addingTimeInterval($0.timeIntervalSince(live.now())) } }
        mapUpkeep = upkeep
        let support = URL.applicationSupportDirectory, scratch = URL.temporaryDirectory.appending(path: "map-files")
        if hub.outbox == nil { try? FileManager.default.removeItem(at: scratch) }
        let source = hub.client?.map
        let files = source.map { source in
            MapFiles(folder: hub.outbox == nil ? scratch : support.appending(path: "map-files"), source: source,
                     conditions: { await upkeep.conditions })
        }
        MapBaseStore.files = files
        let client = hub.client
        let objects = MapObjects(source: source, folder: hub.outbox == nil ? nil : support.appending(path: "map"))
        _mapData = State(initialValue: MapData(objects: objects, files: files, features: {
            guard let client else { throw HubFailure.signInNeeded }
            return try await client.features()
        }, folder: hub.outbox == nil ? nil : support.appending(path: "map")))
        _own = State(initialValue: OwnProfile(hub: hub.client))
        _stars = State(initialValue: RigStars(file: hub.outbox == nil ? nil : KeptFile(URL.applicationSupportDirectory.appending(path: "rig-stars.json"))))
        _radio = State(initialValue: RadioPlayer(hub: hub.client))
        _listener = State(initialValue: listener)
        let actions = QuickActions(hub: hub.client, crew: crew) {
            await account.read()
            return account.state == .unknown ? nil : account.state == .signedIn
        }
        self.actions = actions
        let route = Route()
        _route = State(initialValue: route)
        (InApp.actions, InApp.route) = (actions, route)
        InApp.card = { await lock.readAgain() }
        alerts.onCall = { route.linked = $0 }
    }

    var body: some Scene {
        WindowGroup {
            MapProofGate(content: Root(mapUpkeep: mapUpkeep))
                .modifier(IconMenuPicks(actions: actions))
                #if DEBUG
                .modifier(ShortcutCheck())
                #endif
                .environment(account)
                .environment(own)
                .environment(stars)
                .environment(live)
                .environment(crew)
                .environment(line)
                .environment(address)
                .environment(alerts)
                .environment(route)
                .environment(radio)
                .environment(listener)
                .environment(incoming)
                .environment(lock)
                .environment(sharer)
                .environment(auto)
                .environment(additions)
                .environment(site)
                .environment(layers)
                .environment(mapData)
                .environment(\.homeWidget, widget)
                .environment(\.alertTiming, timing)
                .tint(.accentColor)
        }
        .backgroundTask(.appRefresh(LockScreen.refresh)) { [lock, auto, timing] in
            await AlertAddress.signal?.refresh()
            await lock.readAgain()
            await auto.checked(.refresh) {
                await auto.resume()
                await auto.confirm()
                // (inside: the checks go after it)
                await timing.tell()
            }
        }
    }
}

/// How long alerts took to reach this phone (`AlertTimes`): what notes it, and the telling.
struct AlertTiming: Sendable {
    let times: AlertTimes
    /// Notes what is still in Notification Center.
    let look: @MainActor @Sendable () async -> Void
    let tell: @MainActor @Sendable () async -> Void
}

extension EnvironmentValues {
    @Entry var alertTiming: AlertTiming?
}

private struct Root: View {
    let mapUpkeep: MapUpkeep
    @Environment(MapData.self) private var mapData
    @Environment(Account.self) private var account
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(AlertLine.self) private var line
    @Environment(AlertAddress.self) private var address
    @Environment(Alerts.self) private var alerts
    @Environment(Route.self) private var route
    @Environment(RadioPlayer.self) private var radio
    @Environment(Listener.self) private var listener
    @Environment(IncomingButton.self) private var incoming
    @Environment(LockScreen.self) private var lock
    @Environment(RigSharer.self) private var sharer
    @Environment(AutoDuty.self) private var auto
    @Environment(SiteAdditions.self) private var additions
    @Environment(SiteSession.self) private var site
    @Environment(HubLayers.self) private var layers
    @Environment(OwnProfile.self) private var own
    @Environment(RigStars.self) private var stars
    @Environment(\.homeWidget) private var widget
    @Environment(\.alertTiming) private var timing
    @Environment(\.scenePhase) private var phase

    /// (in two parts: one is more than the compiler takes)
    private var screens: some View {
        Group {
            switch account.state {
            case .unknown: Waiting()
            case .noHub: ContentUnavailableView("Not set up", systemImage: "exclamationmark.triangle", description: Text("This version of the app can't connect."))
            case .signedOut: SignInScreen()
            case .signedIn: Tabs(mapUpkeep: mapUpkeep).id(account.person)
            }
        }
        .task(id: phase == .active) { if phase == .active { await account.read() } }
        .task { await account.follow() }
        .task(id: account.state == .signedIn ? account.person : -1) {
            guard account.state == .signedIn, let device = await account.device() else { return }
            additions.signedIn(as: device)
            await additions.look()
        }
        .task { await account.followEnds() }
        // (the rigs' page needs their primary unit and company before it opens: read at sign-in and at each return)
        .task(id: phase == .active && account.state == .signedIn ? account.person : -1) {
            guard phase == .active, account.state == .signedIn else { return }
            // (sixty phones are opened by one alert: one that has it already asks again a little later)
            if own.profile != nil { guard (try? await Task.sleep(for: .seconds(Double.random(in: 3...8)))) != nil else { return } }
            await own.read()
        }
        .onChange(of: own.profile?.member.id, initial: true) { _, id in if let id { stars.signedIn(as: id) } }
        .onChange(of: crew.coming) { _, coming in for list in coming.values { stars.saw(list, board: live.units) } }
        // (here, not on the tabs: whatever is on screen, what the hub says of the rig decides)
        .onChange(of: live.boardAsOf) { _, asOf in if let asOf, !live.isMyRigUnread { sharer.heard(live.myRig, consent: live.rigSharing, asOf: asOf, sent: live.boardRigMoment) } }
        .onChange(of: crew.followsRigs) { _, follows in if follows { sharer.hubFollows() } }
        .task(id: phase == .active && account.state == .signedIn) {
            if phase == .active, account.state == .signedIn { await sharer.readSigns() }
        }
        // (the person may have been in Settings)
        .onChange(of: phase) { if phase == .active { sharer.look() } }
    }

    var body: some View {
        screens
        .task(id: phase == .active && account.state == .signedIn) { if phase == .active, account.state == .signedIn { await auto.refresh() } }
        .onChange(of: phase) { if phase == .background { auto.leftScreen() } }
        // (no recording carries on out of sight; the live radio does: it was asked to)
        .onChange(of: phase) { if phase == .background { radio.stop() } }
        // (the system doesn't always say that a phone call is over)
        .onChange(of: phase) { if phase == .active { listener.resume() } }
        // (the two never sound together)
        .onChange(of: radio.isSounding) { _, isSounding in listener.hold(isSounding) }
        .onChange(of: listener.isOn) { _, isOn in if isOn { radio.stop() } }
        // (an alert must be heard, and so must what VoiceOver says of a mayday)
        // (an alert may be of a possible call: that is read at once, not in its turn)
        .onAppear {
            alerts.onArrival = {
                mapUpkeep.alertArrived()
                radio.stop()
                listener.makeWay()
                incoming.hearNews()
                widget?.markOld(isDrawn: true)
                Task {
                    await auto.resume()
                    await auto.confirm()
                }
            }
            listener.onEmergency = { radio.stop() }
        }
        .onChange(of: live.urgent) { old, new in
            guard !new.isSubset(of: old) else { return }
            radio.stop()
            listener.makeWay()
        }
        // (here, not on the tabs: a tap that starts the app comes before the sign-in has been read)
        .onOpenURL { if let id = LockedCall.call(in: $0) { route.linked = id } }
        .onAppear {
            account.lastWord = { sharer.session.lastWord() }
            account.makeWay = {
                crew.forget()
                incoming.forget()
                Task { await auto.forget() }
                timing?.times.forget()
                // (their additions stay: it may be the same person, on a sign-in the hub named anew)
                additions.signedOut()
                own.forget()
                stars.forget()
                site.reset()
                forget(keepingTapped: false)
            }
        }
        .onChange(of: account.sessionEnds, initial: true) { if account.state != .unknown { alerts.warn(before: account.sessionEnds) } }
        // (iOS takes none before the person has allowed them)
        .onChange(of: alerts.permission?.isOn) { if account.state == .signedIn { alerts.warn(before: account.sessionEnds) } }
        .onChange(of: account.state) { old, state in
            // Nothing of a call stays for whoever has the phone next.
            guard state == .signedOut else { return }
            // (also what was kept when the app was ended before it could forget)
            crew.forget()
            incoming.forget()
            own.forget()
            stars.forget()
            timing?.times.forget()
            sharer.forgetAnswers()
            IconMenu.clear()
            // (also when the app starts signed out: one may be left from before)
            lock.end()
            widget?.clear()
            Task { await auto.forget(isForced: account.failure != nil) }
            layers.forget()
            mapData.forget()
            route.linked = nil
            alerts.warn(before: nil)
            address.drop()
            // (what was added stays for the same person: only signing out, or their own word, removes it)
            additions.signedOut()
            site.reset()
            guard old == .signedIn else { return }
            forget(keepingTapped: account.failure == .signInNeeded)
        }
    }

    /// All but what the crew keeps: forgetting that twice would lose that something was left unsent.
    private func forget(keepingTapped: Bool) {
        address.drop()
        lock.end()
        layers.forget()
        mapData.forget()
        widget?.clear()
        sharer.forget()
        live.forget()
        radio.forget()
        // (a sign-out nobody asked for is said out loud)
        listener.forget(isForced: account.failure != nil)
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

/// What is asked once when the app comes to the front: the hub may be changing over just then, and a button that waits
/// for the answer would stay away.
@MainActor private func untilAnswered(_ ask: () async -> Bool) async {
    var wait = 2.0
    while await !ask(), !Task.isCancelled {
        try? await Task.sleep(for: .seconds(wait))
        wait = min(wait * 2, 30)
    }
}

private struct Tabs: View {
    let mapUpkeep: MapUpkeep
    @Environment(MapData.self) private var mapData
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(AutoDuty.self) private var auto
    @Environment(AlertLine.self) private var line
    @Environment(AlertAddress.self) private var address
    @Environment(Alerts.self) private var alerts
    @Environment(\.scenePhase) private var phase
    @Environment(Route.self) private var route
    @Environment(IncomingButton.self) private var incoming
    @Environment(Listener.self) private var listener
    @Environment(SiteAdditions.self) private var additions
    @Environment(HubLayers.self) private var layers
    @Environment(\.alertTiming) private var timing

    @State private var isDeletingOthers = false
    /// Nothing is over the tabs, and no mayday or emergency is going: a question about old additions can wait.
    private var isQuiet: Bool { route.sheet == nil && !live.alarms.contains(where: \.isUrgent) }

    var body: some View {
        @Bindable var route = route
        TabView(selection: $route.place) {
            Tab("Calls", systemImage: "flame.fill", value: .calls) { BoardScreen() }.badge(live.calls.calls.count)
            Tab("Map", systemImage: "map.fill", value: .map) { MapScreen() }
            Tab("Units", systemImage: "truck.box.fill", value: .units) { UnitsScreen() }
            if hasDuty { Tab("Duty", systemImage: "person.2.fill", value: .duty) { DutyScreen() } }
        }
        // (before the sheets, which therefore don't have it)
        .environment(\.isOnTabs, true)
        .sheet(item: $route.sheet) { sheet in
            switch sheet {
            case .alertSettings: AlertSettingsScreen()
            case .emergencies: EmergenciesScreen()
            case .alert(let alert): AlertScreen(alert: alert)
            case .heard(let id, let alert): HeardAlertScreen(named: id, alert: alert)
            case .incoming: IncomingScreen()
            case .lookUp: LookUpScreen()
            case .past: PastScreen()
            case .listen: ListenScreen()
            case .settings: SettingsScreen()
            case .site: SiteSheet()
            case .rigs(let call): RigChoiceScreen(call: call)
            case .manning(let unit): ManningScreen(id: unit)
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
        .task(id: phase == .active) { if phase == .active { await live.followLookUp() } }
        .task(id: phase == .active) { if phase == .active { await crew.followRoster() } }
        .task(id: phase == .active) { if phase == .active { await untilAnswered { await listener.look() } } }
        .task { await crew.deliver() }
        .task(id: phase == .active) { if phase == .active { await tellTimes() } }
        .task(id: phase == .active) { if phase == .active { await incoming.follow() } }
        .task { await incoming.deliver() }
        .task(id: phase == .active) { if phase == .active { await layers.follow() } }
        .task(id: phase == .active) { if phase == .active { await mapUpkeep.keep(mapData) { live.boardReadAt != nil } } }
        // (a warning that ended may have ended in a call)
        .onChange(of: incoming.isWarned) { _, isWarned in if !isWarned { live.lookAtBoard() } }
        .task(id: phase == .active) {
            guard phase == .active else { return }
            additions.wake()
            await additions.follow()
        }
        .task { await additions.deliver() }
        // (never removed without a word: the phone may have changed hands, or not)
        .alert(additions.others == 1 ? "1 site addition by someone else wasn't sent" : "\(additions.others) site additions by someone else weren't sent",
               isPresented: .init { additions.asksAboutOthers && !isDeletingOthers && isQuiet } set: { _ in }) {
            Button("Keep", role: .cancel) { additions.keepOthers() }
            Button("Delete", role: .destructive) { isDeletingOthers = true }
        } message: {
            Text("Kept on this phone, they are sent when that person signs in.")
        }
        .alert("Delete them for good?", isPresented: .init { isDeletingOthers && isQuiet } set: { if !$0 { isDeletingOthers = false } }) {
            Button("Keep", role: .cancel) { additions.keepOthers() }
            Button("Delete", role: .destructive) { additions.discardOthers() }
        } message: {
            Text("They were never sent.")
        }
        .modifier(LockScreenUpkeep())
        .modifier(HomeWidgetUpkeep())
        // (the menu on the icon offers the one that would change something; also as the app goes, for a duty that ran out)
        .onChange(of: onDuty, initial: true) { offerInMenu() }
        .onChange(of: phase) { if phase == .background { offerInMenu() } }
        .task { await line.keep() }
        .onChange(of: phone, initial: true) { if let phone { line.set(phone) } }
        .onChange(of: address.isRefused, initial: true) { if address.isRefused { line.noAddress() } }
        .onChange(of: hasDuty) { _, has in if !has, route.place == .duty { route.place = .calls } }
        .onChange(of: alerts.tapped, initial: true) { _, tapped in
            guard let tapped else { return }
            alerts.tapped = nil
            route.go(to: tapped)
        }
        .onChange(of: route.linked, initial: true) { _, id in
            guard let id else { return }
            route.linked = nil
            // (empty: the card's "more calls")
            if id.isEmpty { route.goToCalls() } else { route.go(toCall: id) }
        }
        #if DEBUG
        .task { await alerts.playDebugAlert() }
        #endif
    }

    /// While the app is in front: what iOS says of the alerts is noted at once, and told once the calls have loaded.
    private func tellTimes() async {
        guard let timing else { return }
        await timing.look()
        // (every phone is opened by the same alert: not all in the same second, and after what the person came for)
        var wait = Double.random(in: 3...6)
        while (try? await Task.sleep(for: .seconds(wait))) != nil {
            let hasLoaded = live.boardReadAt != nil && live.boardFailure == nil && !live.isBoardOld(at: .now)
            if hasLoaded { await timing.tell() }
            wait = hasLoaded ? 30 : 5
        }
    }

    /// Also where the hub keeps no duty, while automatic duty is still on or to be said off here.
    private var hasDuty: Bool { crew.roster != nil || auto.session.isOn || auto.session.isUnsent }

    /// Nil while it isn't known.
    private var onDuty: Bool? { crew.roster == nil ? nil : crew.isOnDuty(at: live.now()) }

    private func offerInMenu() {
        // (not yet read: what the menu offers stays, unless the hub has said it has no duty)
        if let onDuty { IconMenu.offer(onDuty: onDuty) } else if crew.rosterFailure == .notServed { IconMenu.offer(onDuty: nil) }
    }

    /// What the hub must know of this phone, once all of it is known.
    private var phone: AlertPhone? {
        guard let token = address.token, let permission = alerts.permission else { return nil }
        return AlertPhone(token: token, isSandbox: AlertAddress.isSandbox, permission: permission.status, critical: permission.critical)
    }
}

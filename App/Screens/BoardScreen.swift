import SizeUpKit
import SwiftUI

/// The open calls.
struct BoardScreen: View {
    @Environment(Crew.self) private var crew
    @Environment(LiveHub.self) private var live
    @Environment(Alerts.self) private var alerts
    @Environment(AlertLine.self) private var line
    @Environment(Route.self) private var route
    @Environment(IncomingButton.self) private var incoming
    @Environment(Listener.self) private var listener
    @Environment(SiteAdditions.self) private var additions
    @Environment(SiteSession.self) private var site
    @Environment(RigSharer.self) private var sharer
    @Environment(AutoDuty.self) private var auto
    /// When a location card, and the card that asks for automatic duty, were last up (`DutyAsk`).
    @AppStorage("rigCardShown") private var rigShown = 0.0
    @AppStorage("dutyCardShown") private var dutyShown = 0.0
    /// When the card that says automatic duty isn't working was last closed.
    @AppStorage("dutyNeedClosed") private var needClosed = 0.0

    @State private var possible: [PossibleCall] = []
    /// What was heard or seen and may become a call, and those that are over.
    @State private var heard: [HeardAlerts.Row] = []
    @State private var earlier: [HeardAlerts.Row] = []
    @State private var place = QuietPlace()
    /// The list of calls was read just now.
    @State private var isBoardFresh = false
    @Environment(\.scenePhase) private var phase

    /// 60 Control dispatches, and that was heard just now: with no signal nobody knows.
    @State private var isSixtyControl = false
    /// The large title has gone under the bar.
    @State private var isScrolled = false
    /// The notices whose rows are open.
    @State private var openNotices: Set<SizeUp.ID> = []

    var body: some View {
        @Bindable var route = route
        NavigationStack(path: $route.calls) {
            let held = DutyAsk.holdsRig(dutyShown: Date(timeIntervalSince1970: dutyShown), now: .now)
            // (one card at a time: what they turned on and doesn't work comes first)
            let need = dutyNeed
            let ask = held || need != nil ? nil : rigAsk
            let asksDuty = need == nil && isDutyAsked(rig: ask)
            ScrollViewReader { list in
            List {
                ForEach(possible) { PossibleCallRow(call: $0) }
                HeardRows(rows: heard)
                RigRow(isBoardFresh: isBoardFresh)
                if let need {
                    DutyNotWorking(lack: need) { needClosed = Date.now.timeIntervalSince1970 }.listRowSeparator(.hidden)
                }
                // (asked in a quiet moment only; answered, it is gone for good)
                Group {
                    switch ask {
                    case .share: RigQuestion()
                    case .changed: RigChangedQuestion()
                    case .allow: RigAllowQuestion()
                    case .always: RigAlwaysQuestion()
                    case .off: RigRefusedCard()
                    case nil: EmptyView()
                    }
                }
                .listRowSeparator(.hidden)
                .onAppear { if ask != nil { rigShown = Date.now.timeIntervalSince1970 } }
                if asksDuty {
                    DutyQuestion().listRowSeparator(.hidden)
                        .onAppear { dutyShown = Date.now.timeIntervalSince1970 }
                }
                ForEach(live.calls.calls) { call in NavigationLink(value: call.id) { CallRow(call: call) } }
                // (with no calls, it still says so, above what else there is)
                if live.calls.calls.isEmpty, hasMore || need != nil || ask != nil || asksDuty { nothing.frame(maxWidth: .infinity, minHeight: 280).listRowSeparator(.hidden) }
                let quiet = quietAlarms
                if !quiet.isEmpty {
                    SwiftUI.Section { ForEach(quiet) { AlarmRow(alarm: $0) } } header: { ListHeading(title: "Radio and aircraft notices") }
                }
                // (below the calls: it can wait for them)
                NotSentRow()
                SignInAgainRow()
                // (the one place for notices: last, under everything)
                let notices = live.calls.notices
                if !notices.isEmpty {
                    SwiftUI.Section {
                        ForEach(notices) { call in
                            NoticeRow(call: call, isOpen: openNotices.contains(call.id)) { openNotices.formSymmetricDifference([call.id]) }.id(call.id)
                        }
                    } header: { ListHeading(title: "Notices") }
                }
            }
            .listStyle(.plain)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 4 } action: { isScrolled = $1 }
            // (a notice's alert was tapped: its row, opened and in view)
            .task(id: route.notice) { await show(route.notice, in: list) }
            }
            .overlay { if isEmpty, need == nil, ask == nil, !asksDuty, !hasMore { nothing.allowsHitTesting(false) } }
            .safeAreaInset(edge: .top, spacing: 0) { Banners(isPage: true) }
            .safeAreaInset(edge: .bottom, spacing: 0) { IncomingBar() }
            .navigationTitle("Calls")
            .callDestination()
            .refreshable {
                await incoming.read()
                await live.readBoard()
            }
            // (each second: a warning runs out, and goes old, with nothing new read)
            .task {
                while !Task.isCancelled {
                    look()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            .onChange(of: incoming.list?.heard) { look() }
            .onChange(of: live.calls.map(\.id)) { look() }
            .onChange(of: live.heardAlerts.items) { look() }
            .onChange(of: incoming.shownInBar) { look() }
            .onChange(of: phase) { if phase == .background { place.left() } }
            .toolbar {
                ToolbarItem(placement: .principal) { CallsTop(isSixtyControl: isSixtyControl, isScrolled: isScrolled) }
            }
            .toolbar {
                if listener.isOffered {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Listen", systemImage: "dot.radiowaves.left.and.right") { route.sheet = .listen }.tint(.primary)
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    let isOff = line.summary(phoneAllows: alerts.permission?.allows) == .off
                    Menu {
                        if live.canLookUp { Button("Look up an address", systemImage: "magnifyingglass") { route.sheet = .lookUp } }
                        if incoming.canSend { Button("Send incoming call", systemImage: "megaphone") { route.sheet = .incoming } }
                        if additions.mayAdd {
                            Button("Site information", systemImage: "building.2") {
                                site.path = []
                                route.sheet = .site
                            }
                        }
                        Button("Past calls and alerts", systemImage: "clock.arrow.circlepath") { route.sheet = .past }
                        // (the same words always: an entry that changes while the menu is open can lose the tap)
                        Button("Settings", systemImage: "gearshape") { route.sheet = .settings }
                    } label: {
                        // (a dot only where no alert can come: not for what the person chose)
                        Image(systemName: "ellipsis.circle")
                            .overlay(alignment: .topTrailing) {
                                if isOff { Circle().fill(Color.critical).frame(width: 9, height: 9).offset(x: 3, y: -3) }
                            }
                    }
                    .accessibilityLabel("More")
                    .accessibilityValue(isOff ? "Alerts are off" : "")
                    .tint(.primary)
                }
            }
        }
    }

    private func show(_ id: SizeUp.ID?, in list: ScrollViewProxy) async {
        guard let id else { return }
        openNotices.insert(id)
        // (the list may be from before the alert, or the notice a call by now)
        if !live.calls.notices.contains(where: { $0.id == id }) { await live.readBoard() }
        guard !Task.isCancelled else { return }
        guard live.calls.notices.contains(where: { $0.id == id }) else {
            route.notice = nil
            return route.go(toCall: id)
        }
        // (once the row is laid out as open)
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        withAnimation { list.scrollTo(id, anchor: .top) }
        route.notice = nil
    }

    /// What is said about location, when its moment is here.
    private var rigAsk: RigAsk? {
        guard place.isPlaced else { return nil }
        return RigAsk(share: sharer.share, isAnswered: sharer.isAnswered, isAlways: sharer.isAlways, isAllowOffered: sharer.isAllowOffered,
                      isAlwaysOffered: sharer.isAlwaysOffered, isOffClosed: sharer.isOffClosed,
                      isAlertsAsked: alerts.permission.map { $0.status != .notDetermined } ?? false, isQuiet: isQuiet, isSaidNo: sharer.isSaidNo, isKeptOld: sharer.isKeptOld)
    }

    private var dutyNeed: DutyLack? {
        place.isPlaced && DutyAsk.isNeedDue(auto.lack, isQuiet: isQuiet, closed: Date(timeIntervalSince1970: needClosed), now: .now) ? auto.lack : nil
    }

    /// The same moment, and with no call open at all.
    private func isDutyAsked(rig: RigAsk?) -> Bool {
        place.isPlaced && DutyAsk.isDue(isAskable: auto.session.isAskable, isQuiet: isQuiet && live.calls.calls.isEmpty,
                                        isAlertsAsked: alerts.permission.map { $0.status != .notDetermined } ?? false,
                                        rig: rig, rigShown: Date(timeIntervalSince1970: rigShown), now: .now)
    }

    /// Nothing of ours open, no mayday, and no warning of a call of any kind.
    private var isQuiet: Bool {
        possible.isEmpty && heard.isEmpty && !incoming.isWarned && incoming.word == nil && !live.calls.calls.contains(where: \.isOurs) && !live.alarms.contains(where: \.isUrgent)
    }

    /// No call to list, and nothing else in the list's place.
    private var isEmpty: Bool { live.calls.calls.isEmpty && quietAlarms.isEmpty }

    /// Something stands over or under where the calls would be: "No open calls" is a row between them then.
    private var hasMore: Bool { !heard.isEmpty || live.calls.contains(where: \.isNotice) }

    /// Those not said over the screen, nor in a row of their own that says more.
    private var quietAlarms: [Alarm] {
        let said = Set((heard + earlier).compactMap(\.alert.alarmID))
        return live.alarms.filter { !$0.isUrgent && !said.contains($0.id) }
    }

    private func look() {
        let now = PossibleCall.all(in: incoming.list, at: .now, calls: Set(live.calls.map(\.id)),
                                   except: incoming.shownInBar)
        if now != possible { possible = now }
        let rows = live.heardAlerts.rows(at: .now, calls: Set(live.calls.map(\.id)), alarms: Banners.shown(of: live.alarms))
        if rows.above != heard { heard = rows.above }
        if rows.earlier != earlier { earlier = rows.earlier }
        isSixtyControl = live.dispatching?.who == .sixtyControl && live.boardFailure == nil && !live.isBoardOld(at: .now)
        isBoardFresh = live.boardAsOf != nil && !live.isBoardOld(at: .now)
        place.look(isQuiet: isQuiet, isRead: isBoardFresh,
                   rows: live.calls.map(\.id) + possible.map { "\($0.id)" } + heard.map(\.id) + live.alarms.map { "\($0.id)" }, at: .now)
    }

    @ViewBuilder private var nothing: some View {
        switch EmptyBoard(asOf: live.boardAsOf, failure: live.boardFailure) {
        case .noCalls: ContentUnavailableView("No open calls", systemImage: "checkmark.circle")
        case .failed(let failure): ContentUnavailableView(failure.title, systemImage: "wifi.exclamationmark", description: Text(failure.advice))
        case .reading: ProgressView()
        }
    }
}

/// A warning that a call may be coming: to read, not to answer or open. Plain, so that it is never taken for a call.
private struct PossibleCallRow: View {
    let call: PossibleCall

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: call.isCanceled ? "phone.down" : "phone.arrow.down.left").font(.title3).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(call.title).font(.title3.weight(.semibold))
                if !call.note.isEmpty { Text(call.note) }
                Text("Since \(call.since.clock) · \(from)").foregroundStyle(.quiet)
                if let unread = call.unread { NotUpdated(seconds: unread) }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var from: String {
        guard let sender = call.sender else { return String(localized: "Station phone") }
        let page = sender.isEmpty ? String(localized: "incoming page") : String(localized: "page from \(sender)")
        return call.phoneRang ? String(localized: "Station phone and \(page)") : page.prefix(1).uppercased() + page.dropFirst()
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

/// A notice: in a line or three, and the rest of it under them on a tap. It has no page of its own.
private struct NoticeRow: View {
    let call: SizeUp
    let isOpen: Bool
    let toggle: () -> Void
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: toggle) { head }
                .buttonStyle(.plain)
                // (never "closed": a road may be)
                .accessibilityValue(isOpen ? "expanded" : "collapsed")
            if isOpen { rest }
        }
        .padding(.vertical, 6)
    }

    private var spot: String { call.address.isEmpty ? call.place : call.address }

    private var head: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(call.standing?.title ?? call.title).font(.headline)
                // (a closed road may have only a name, or only its crossing)
                if !spot.isEmpty { Text(spot).font(.title3.weight(.semibold)) }
                if !call.crossStreets.isEmpty { Text(call.crossStreets).foregroundStyle(.quiet) }
                if let standing = call.standing {
                    TimelineView(.periodic(from: .now, by: 5)) { tick in Text(standing.left(now: live.now(tick.date))).monospacedDigit() }
                }
                // (open, the button under it says so)
                if !isOpen, crew.isNew(call) { Text("Not acknowledged").font(.subheadline.bold()) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: isOpen ? "chevron.up" : "chevron.down").foregroundStyle(.quiet).accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var rest: some View {
        if !call.remarks.isEmpty { Text(call.remarks).font(.title3).textSelection(.enabled) }
        if crew.isNew(call) { AcknowledgeButton(call: call.id) }
        if crew.person != nil { AcknowledgedSection(call: call) }
        ForEach(call.ours(of: live.units)) { unit in
            Text("\(unit.name) · \(StatusWords.shown(unit.status))").font(.title3.bold())
                .accessibilityLabel("\(unit.name), \(StatusWords.spoken(unit.status))")
        }
        if let directions = call.directions {
            wide("Directions", "arrow.triangle.turn.up.right.diamond.fill") { openURL(directions) }
        }
        // (plans, hydrant notes, earlier calls: what the building has)
        if call.hasBuilding {
            NavigationLink(value: SizeUpScreen.building(call.id)) { Label("Building information", systemImage: "building.2.fill").font(.headline).frame(minHeight: 44) }
        }
    }

    private func wide(_ title: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.headline)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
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

import SizeUpKit
import SwiftUI

/// One call: what can't wait on top, the rest in tabs, each in the order a responder needs it.
struct SizeUpScreen: View {
    let id: SizeUp.ID
    /// Opened at the building, from a notice's row.
    var isForBuilding = false
    /// In the path to a call's screen: that one.
    static func building(_ id: SizeUp.ID) -> String { buildingPath + id }
    fileprivate static let buildingPath = ":building:"
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(Alerts.self) private var alerts
    @Environment(RadioPlayer.self) private var radio
    @Environment(Listener.self) private var listener
    @Environment(LockScreen.self) private var lock
    @Environment(Route.self) private var route
    @Environment(\.scenePhase) private var phase
    /// Here, not in the section: what is around the call may be read anew, or cleared, while someone is reading a plan.
    @State private var looking: Viewable?
    @Environment(SiteAdditions.self) private var additions
    @Environment(SiteSession.self) private var site
    /// Photos of the place, on its map.
    @State private var recorded: (place: CallPlace?, photos: [SiteRecord.Photo]) = (nil, [])
    /// Only those of where the call is now.
    private var photos: [SiteRecord.Photo] { recorded.place == call?.whereabouts ? recorded.photos : [] }
    @State private var photo: SiteRecord.Photo?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass

    @State private var tab = CallTab.sizeUp
    /// What has been in front of the person, to tell what is new: priority messages, remarks, notes.
    @State private var seen: Set<String> = []
    @State private var seenRemarks: String?
    @State private var seenNotes: Set<String>?
    @State private var isChanging = false
    @State private var isReadingHazards = false
    /// The answer buttons have just moved: a tap already on its way doesn't count.
    @State private var isSettling = false
    @State private var moves = 0
    /// A finger is on an answer: the hazards over it stay as they were until it is lifted.
    @State private var held: [Fact]?
    @State private var isTouching = false
    /// The tallest the "Updating" bar has been: so much room at the end of each tab. It only grows.
    @State private var barRoom: CGFloat = 0
    /// The heights of the page, of what is on top of it, and of the tab under that.
    @State private var pageHeight: CGFloat = 0
    @State private var topHeight: CGFloat = 0
    @State private var room: CGFloat = 0
    /// How far what is on top has given way to leave the tabs room: 1, a line to a hazard; 2, the answers in a row too.
    @State private var squeeze = 0

    private var call: SizeUp? { live.call(id) }
    /// What is around the call where it is now: never what was around a place it was moved from.
    private var known: LiveHub.Around? { live.surroundings[id].flatMap { $0.place == call?.whereabouts ? $0 : nil } }
    private var around: Surroundings? { known?.around }
    private var isLoading: Bool { live.opened[id] == nil }
    /// With very large text, or the phone on its side, the hazards are all written out and the top scrolls with the tabs.
    private var isLarge: Bool { typeSize.isAccessibilitySize || heightClass == .compact }

    var body: some View {
        Group {
            if call != nil || alerts.about[id] != nil {
                page
            } else {
                ScrollView {
                    if let failure = live.callFailure[id] { ContentUnavailableView(failure.title, systemImage: "questionmark.circle", description: Text(failure.advice)).containerRelativeFrame(.vertical) }
                }
                .refreshable { await read() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) { Banners(call: id, isPage: true, isUpdatingElsewhere: true) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if call != nil || alerts.about[id] != nil {
                VStack(spacing: 0) {
                    // (what is playing can be stopped from any tab)
                    if tab != .radio, let playing = radio.current, playing.phase != .paused { PauseBar { radio.tap(playing.id, in: call?.radio ?? []) } }
                    CallTabBar(tab: $tab, news: news)
                }
            }
        }
        .task(id: moves) {
            guard isSettling else { return }
            try? await Task.sleep(for: Self.settling)
            while isTouching, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            if !Task.isCancelled { isSettling = false }
        }
        .navigationTitle(call?.number ?? "Call")
        .navigationBarTitleDisplayMode(.inline)
        // (the whole screen for the call: the call's own tabs are at the bottom of it)
        .toolbarVisibility(.hidden, for: .tabBar)
        .fullScreenCover(item: $looking, onDismiss: {
            route.viewerGone()
            Task { [documents = live.documents] in await documents.doneLooking() }
        }) { DocumentViewer(document: $0) }
        .onChange(of: route.leave) { looking = nil }
        // (its pause button leaves with the screen)
        .onDisappear { radio.stop() }
        .sheet(item: $photo) { SitePhotoScreen(photo: $0) }
        // (again when something was sent: it may be a photo of this place)
        .task(id: SiteRead(place: call?.whereabouts, sent: additions.sent, isActive: phase == .active)) {
            guard phase == .active, let call, call.point != nil, let hub = additions.hub else { return }
            let place = call.whereabouts
            if let record = try? await hub.record(at: self.place(of: call)) { recorded = (place, record.photos) }
        }
        .sheet(isPresented: $isReadingHazards) { if let call { AllHazards(facts: call.critical, address: call.address) } }
        // (a mayday is over the page, never behind a sheet of it)
        .onChange(of: live.urgent) { old, new in if !new.isSubset(of: old) { isReadingHazards = false } }
        // (an alert or a link to this very call, already on screen, starts over at the size-up)
        .onChange(of: isForBuilding, initial: true) { if isForBuilding { tab = .building } }
        .onChange(of: route.arrivals) { (tab, isChanging, isReadingHazards, photo) = (.sizeUp, false, false, nil) }
        .onChange(of: call?.whereabouts) { photo = nil }
        .onChange(of: Looked(tab: tab, urgent: urgent, remarks: isLoading ? nil : call?.remarks, notes: isLoading ? nil : notes), initial: true) { look() }
        // (on its side each tab has the buttons where it was scrolled to)
        .onChange(of: tab) { if isLarge { settle() } }
        // (on the lock screen too, from the moment the call is known to be open)
        // (a notice gets no card)
        .onChange(of: call.map { $0.isOpen && !$0.isNotice } == true, initial: true) { _, isForCard in if isForCard { lock.open(id, crew: crew) } }
        .task(id: phase == .active) { if phase == .active { await live.follow(id) } }
        .task(id: phase == .active) { if phase == .active { await crew.follow(id) } }
        .task(id: phase == .active && call?.isOpen == true && call?.point != nil) {
            if phase == .active, call?.isOpen == true, call?.point != nil { await live.followRigs() }
        }
        .task(id: Shown(isActive: phase == .active, place: call?.whereabouts)) {
            if phase == .active { await live.followSurroundings(id, at: call?.whereabouts) }
        }
    }

    private func read() async {
        await live.readCall(id)
        await live.readSurroundings(id, at: call?.whereabouts)
    }

    /// What is always in sight, and under it the tabs: all of them are there, one in front, so that each keeps its place.
    private var page: some View {
        // The room there is, whatever is put in it: what doesn't fit must not be able to look like more room.
        Color.clear
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
            .overlay(alignment: .top) { pageContent }
        // (a banner over the page pushes all of it down)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { shifted(from: $0, to: $1) }
        .onChange(of: topHeight) { fit() }
        .onChange(of: Needs(page: pageHeight, hazards: call?.critical.count ?? 0, isAnswered: crew.mine(id) != nil && !isChanging)) {
            if squeeze == 0 { fit() } else { squeeze = 0 }
        }
    }

    private var pageContent: some View {
        VStack(spacing: 0) {
            if !isLarge {
                measuredTop.padding(.horizontal).padding(.vertical, 8)
                Divider()
            }
            ZStack {
                ForEach(CallTab.allCases, id: \.self) { one in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            if isLarge { measuredTop }
                            content(one)
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 10)
                        .padding(.bottom, barRoom)
                    }
                    // (an alert starts the size-up at its top again)
                    .id(one == .sizeUp ? route.arrivals : 0)
                    .refreshable { await read() }
                    .opacity(tab == one ? 1 : 0)
                    .allowsHitTesting(tab == one)
                    .accessibilityHidden(tab != one)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }
            // (over the foot of the tab: it takes no room, so no answer moves when it comes or goes)
            .overlay(alignment: .bottom) {
                StaleBanner(call: id, part: .updating, measured: { barRoom = max(barRoom, $0) })
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .allowsHitTesting(false)
            }
        }
    }

    /// Gives way, a step at a time, while the tabs have too little left. The type, the address, Directions and the banners never do.
    private func fit() {
        guard !isLarge, pageHeight > 0, topHeight > 0, pageHeight - topHeight < 150, squeeze < 2 else { return }
        squeeze = call?.critical.isEmpty ?? true ? 2 : squeeze + 1
    }

    private var measuredTop: some View {
        // (with its padding: what it takes where it is fixed)
        top.onGeometryChange(for: CGFloat.self) { $0.size.height + 16 } action: { topHeight = $0 }
    }

    private var top: some View {
        let alert = alerts.about[id]
        let facts = held ?? call?.critical ?? []
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                CallHeading(call: call, alert: alert)
                // (the call can't be read, or was read before the alert came: its words may be newer)
                if let alert, let call, live.callFailure[id] != nil || alert.at > call.asOf { NewerAlert(alert: alert) }
                // (a mayday takes room of its own: one hazard is written out then, the rest named)
                if !facts.isEmpty { Hazards(facts: facts, limit: isLarge ? nil : urgentAlarms && squeeze == 0 ? 1 : 2, isOneLine: squeeze > 0, isAll: $isReadingHazards) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shifted(from: $0, to: $1) }
            // (a notice is acknowledged, not answered, where the server keeps who has; the alert says so before it is read)
            if asks == .acknowledge {
                AcknowledgeButton(call: id)
            } else if asks == .answers, mayAnswer {
                MyAnswer(call: id, isChanging: $isChanging, isShort: squeeze > 1, isSettling: isSettling, isTouching: isTouching, settle: settle, touch: touch)
            }
        }
    }

    private var asks: Crew.Ask { crew.asks(id, read: call, alertSaysNotice: alerts.about[id]?.isNotice == true) }

    /// Before the call is read, by what the alert says: the buttons are there at once, where they stay.
    private var mayAnswer: Bool {
        let isOpen = call?.isOpen ?? alerts.about[id].map { $0.kind == .dispatch && $0.phase != .ended } ?? false
        return isOpen && crew.mayAnswer(id)
    }

    private func touch(_ isDown: Bool) {
        isTouching = isDown
        held = isDown ? call?.critical ?? [] : nil
    }

    private func settle() { (isSettling, moves) = (true, moves + 1) }

    private func shifted(from old: CGFloat, to new: CGFloat) { if abs(new - old) > 8 { settle() } }

    static var settling: Duration {
        #if DEBUG
        // `SIZEUP_SETTLE`: for the tests, long enough to tap within.
        if let seconds = ProcessInfo.processInfo.environment["SIZEUP_SETTLE"].flatMap(Double.init) { return .seconds(seconds) }
        #endif
        return .milliseconds(500)
    }

    // One line for each thing on a tab.
    @ViewBuilder private func content(_ tab: CallTab) -> some View {
        if let call {
            switch tab {
            case .sizeUp:
                // (first under the hazards; those on the way are for a person on a rig that goes by them)
                ForEach(call.notices(onRig: crew.rig(for: call.id, tied: live.myRig, units: live.units))) { PlaceNoticeCard(notice: $0) }
                CallAlerts(call: call.id)
                if isLoading { loading }
                if call.isNotice, crew.person != nil { AcknowledgedSection(call: call) }
                map(call)
                if call.isOpen { OutsideSection(outside: around == .unread ? nil : around?.outside) }
                if !isLoading { WaterSection(water: around?.water, oldSince: known?.isWaterOld == true ? around?.waterAsOf : nil) }
                if call.isOpen { QuietLine(outside: around?.outside) }
                if !call.remarks.isEmpty { Section(title: "Remarks") { Text(call.remarks) } }
                if case .known(let building)? = around?.building { BuildingBrief(building: building) { self.tab = .building } }
            case .building:
                if isLoading { loading }
                BuildingTab(call: call, areNotesRead: !isLoading, around: around, photos: photos,
                            spot: call.point == nil ? nil : place(of: call), documentCall: id,
                            openSite: { openSite(call) },
                            openDocument: {
                                route.isViewing = true
                                looking = $0
                            },
                            openPhoto: { photo = $0 })
            case .crew:
                if crew.comingFailure[id].map({ $0 != .notServed }) == true { Label("Couldn't read who is coming. Trying again.", systemImage: "exclamationmark.triangle.fill").font(.headline) }
                else if let list = crew.coming[id], list.isOpen { ComingCounts(list: list, hasFailed: false) }
                if let list = crew.coming[id], !list.answers.isEmpty { ComingSection(list: list, isOld: crew.comingFailure[id] != nil) }
                if !call.units.isEmpty { Units(units: call.units) }
                if call.units.isEmpty, crew.coming[id].map({ $0.answers.isEmpty && !$0.isOpen }) ?? true { nothing("No units or answers yet") }
            case .radio:
                if listener.isOffered { Section(title: "Live radio") { LiveRadioView(isBrief: true) } }
                if isLoading { loading }
                if !call.radio.isEmpty || !call.pages.isEmpty { RadioSection(lines: call.radio, pages: call.pages) }
                else if !isLoading { nothing("Nothing on the radio about this call yet") }
            }
        } else if tab == .sizeUp, let alert = alerts.about[id] {
            AlertCard(alert: alert)
            if let failure = live.callFailure[id] { Text("\(failure.title). \(failure == .noSuchCall ? failure.advice : "This may be out of date.")").font(.headline) } else { loading }
        } else {
            loading
        }
    }

    private var loading: some View { ProgressView("Loading what's known here").frame(maxWidth: .infinity) }

    private func nothing(_ words: LocalizedStringKey) -> some View { Text(words).foregroundStyle(.quiet) }

    @ViewBuilder private func map(_ call: SizeUp) -> some View {
        if call.point != nil {
            // (by the clock too: a place grows old while nothing comes in)
            TimelineView(.periodic(from: .now, by: 10)) { time in
                LayeredMap(call: call, water: around?.water, rigs: call.isOpen ? RigMark.marks(of: live.places, on: call, now: live.now(time.date)) : [],
                           firehouses: crew.roster?.firehouses ?? [],
                           people: call.isOpen ? live.people.filter { $0.call == call.id } : [], photos: photos, onPhoto: { id in photo = photos.first { $0.id == id } }, height: mapHeight)
            }
            // (on a short page, a strip beside it to scroll by)
            .padding(.trailing, !isLarge && room < 260 ? 44 : 0)
        }
    }

    /// As tall as leaves the nearest hydrant in sight under it, and never all of the page.
    private var mapHeight: CGFloat { isLarge || room == 0 ? 300 : min(340, max(100, room - 135)) }

    private var urgentAlarms: Bool { live.alarms.contains(where: \.isUrgent) }

    /// What on the Radio tab can't wait: priority messages, and alarms of this call.
    private var urgent: Set<String> {
        Set((call?.radio.filter(\.isEmergency).map(\.id) ?? []) + live.alarms.filter { $0.callID == id && $0.isUrgent }.map { "alarm \($0.id)" })
    }

    /// The notes on the Building tab, each as it reads.
    private var notes: Set<String> { Set(call?.facts.values.joined().filter { !$0.isHighPriority }.map { "\($0.id) \($0.text)" } ?? []) }

    private func look() {
        if tab == .radio { seen.formUnion(urgent) }
        guard !isLoading, let call else { return }
        if seenRemarks == nil || tab == .sizeUp { seenRemarks = call.remarks }
        if seenNotes == nil || tab == .building { seenNotes = notes }
    }

    private var news: [CallTab: TabNews] {
        guard let call else { return [:] }
        let cantRead = crew.comingFailure[id].map { $0 != .notServed } == true
        let coming = cantRead ? 0 : crew.coming[id].map { $0.count(.arrived) + $0.count(.toScene) + $0.count(.toStation) } ?? 0
        let isNewRemark = tab != .sizeUp && !call.remarks.isEmpty && seenRemarks.map { $0 != call.remarks } == true
        let isNewNote = tab != .building && seenNotes.map { !self.notes.isSubset(of: $0) } == true
        return [
            .sizeUp: TabNews(mark: isNewRemark ? .new : nil),
            .building: BuildingTab.news(call, around: around, mark: isNewNote ? .new : nil),
            .crew: TabNews(count: coming, spoken: coming == 0 ? "" : String(localized: "\(coming) coming"), mark: cantRead ? .unread : nil),
            .radio: TabNews(count: call.radio.count, spoken: call.radio.isEmpty ? "" : String(localized: "\(call.radio.count) messages"),
                            mark: tab != .radio && !urgent.isSubset(of: seen) ? .urgent : nil),
        ]
    }
}

/// What the person has in front of them: when any of it changes, it has been seen.
private struct Looked: Equatable {
    let tab: CallTab
    let urgent: Set<String>
    let remarks: String?
    let notes: Set<String>?
}

/// What the room on top depends on.
private struct Needs: Equatable {
    let page: CGFloat
    let hazards: Int
    let isAnswered: Bool
}

extension View {
    /// Opens a call's link. Each call is a screen of its own (`id`): one put in another's place would keep reading the other.
    func callDestination() -> some View {
        navigationDestination(for: SizeUp.ID.self) {
            if $0.hasPrefix(SizeUpScreen.buildingPath) {
                let id = String($0.dropFirst(SizeUpScreen.buildingPath.count))
                SizeUpScreen(id: id, isForBuilding: true).id(id)
            } else {
                SizeUpScreen(id: $0).id($0)
            }
        }
    }
}

private extension SizeUpScreen {
    func place(of call: SizeUp) -> SitePlace {
        SitePlace(call.point ?? Point(latitude: 0, longitude: 0), address: call.street, call: call.id)
    }

    func openSite(_ call: SizeUp) {
        site.path = [.place(place(of: call))]
        route.sheet = .site
    }
}

private struct SiteRead: Equatable {
    let place: CallPlace?
    let sent: Int
    let isActive: Bool
}

/// What is around a call is read anew when either changes.
private struct Shown: Equatable {
    let isActive: Bool
    let place: CallPlace?
}

/// What is known there that isn't urgent, by topic.
struct FactSections: View {
    let call: SizeUp

    var body: some View {
        ForEach(SizeUp.Topic.allCases, id: \.self) { topic in
            let facts = call.facts[topic, default: []].filter { !$0.isHighPriority }
            if !facts.isEmpty { Section(title: LocalizedStringKey(topic.title)) { ForEach(facts) { FactRow(fact: $0, under: topic.title) } } }
        }
    }
}

/// A notice up at this building, on this street or on the way: a line each, and the rest on a tap.
struct PlaceNoticeCard: View {
    let notice: PlaceNotice
    @Environment(LiveHub.self) private var live
    @State private var isAll = false

    /// The county's comment, which the notice itself has: it is in the list while it is up.
    private var remarks: String { live.listed(notice.id)?.remarks ?? "" }

    var body: some View {
        Button { isAll.toggle() } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.standing.title).font(.headline).lineLimit(isAll ? nil : 1).minimumScaleFactor(0.8)
                if let place = notice.placeLine { Text(place).lineLimit(isAll ? nil : 1).minimumScaleFactor(0.8) }
                TimelineView(.periodic(from: .now, by: 5)) { tick in
                    Text([notice.standing.left(now: live.now(tick.date)), remarks].filter { !$0.isEmpty }.joined(separator: " · "))
                        .lineLimit(isAll ? nil : 1)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // (not in the list, or not yet: without it the title stands alone)
        .task(id: notice.id) { if live.listed(notice.id) == nil { await live.readCall(notice.id) } }
    }
}

private struct Units: View {
    let units: [UnitOnCall]

    var body: some View {
        Section(title: "Units") {
            ForEach(units) { unit in
                HStack(alignment: .firstTextBaseline) {
                    Text(unit.name).font(.title3.monospaced()).fontWeight(unit.isAssumed ? .regular : .bold)
                        .foregroundStyle(unit.isAssumed ? Color.quiet : .primary)
                        .accessibilityLabel(unit.isAssumed ? "\(unit.name), assumed" : unit.name)
                    Text(unit.said).accessibilityLabel(unit.spoken)
                        .foregroundStyle(unit.progress == .clear || unit.isAssumed || unit.isUnconfirmed ? Color.quiet : .primary)
                    Spacer()
                    if let since = unit.since { Text(since.clock).monospacedDigit().foregroundStyle(.quiet) }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct Section<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.bold()).foregroundStyle(.quiet).accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

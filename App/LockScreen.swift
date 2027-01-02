import ActivityKit
import BackgroundTasks
import SizeUpKit
import SizeUpLock
import SwiftUI

/// The open calls on the lock screen and in the Dynamic Island, on one card.
///
/// It starts when the person opens or answers a call (iOS allows that only with the app on screen), then follows every
/// open call while the app runs, and goes when the last one closes or the phone is signed out. With the app off screen an
/// alert from the hub wakes it to read them again, and so does a background refresh, when iOS grants one. Between those it
/// says its age.
@Observable @MainActor
final class LockScreen {
    /// A card is up, or wanted.
    private(set) var isOn = false
    /// The person asked for it, and it isn't up yet.
    private var isWanted = false
    /// Counts the asking, so that it is acted on also when nothing to show has changed.
    private(set) var asks = 0
    /// Calls just said "Not coming" to, until the next card is made.
    private(set) var declining: Set<SizeUp.ID> = []
    /// The last card made, up or not: it remembers what isn't read again each time.
    private var last: LockedCard?

    private let client: HubClient?
    private let crew: Crew
    /// The card's push tokens, told to the hub, and whether the hub keeps the card up to date.
    let line: CardLine
    /// The cards whose token and state are being followed.
    private var followed: Set<String> = []
    private var isWatching = false
    /// With the hub keeping it up to date: it sends at least every 5 minutes, and no news for longer than this is old.
    private static let fed: TimeInterval = 8 * 60
    /// The background refresh is also for what waits to be sent (`SignalWatch`): not to be cancelled then.
    var isRefreshWanted: () -> Bool = { false }

    /// After this long with nothing new from the hub it is marked old.
    private static let fresh: TimeInterval = 90
    static let refresh = "\(Bundle.main.bundleIdentifier!).lockscreen"
    /// The most calls whose answers are read for the card.
    static let answersRead = 6

    init(client: HubClient?, crew: Crew) {
        (self.client, self.crew) = (client, crew)
        let kept = UserDefaults.standard
        let memory = CardMemory(features: CardFeatures(updates: kept.bool(forKey: "live_card"), starts: kept.bool(forKey: "live_card_start")),
                                seq: kept.integer(forKey: "card_seq"), activity: kept.string(forKey: "card_activity"))
        line = CardLine(hub: client, isSandbox: AlertAddress.isSandbox, memory: memory) {
            kept.set($0.features.updates, forKey: "live_card")
            kept.set($0.features.starts, forKey: "live_card_start")
            kept.set($0.seq, forKey: "card_seq")
            kept.set($0.activity, forKey: "card_activity")
        }
        // (left from before iOS ended the app, or by the version before)
        isOn = running() != nil
    }

    /// Taken down, but listed by iOS a while yet.
    private var ending: Set<String> = []

    private func running() -> Activity<CallAttributes>? {
        Activity<CallAttributes>.activities.first { ($0.activityState == .active || $0.activityState == .stale) && !ending.contains($0.id) }
    }

    // MARK: push

    /// From the start of the app, with no screen too (iOS starts it for a card started by push): the tokens are told as
    /// iOS gives them, and again whenever it changes one.
    func watch() {
        guard !isWatching else { return }
        isWatching = true
        Task { await line.keep() }
        for activity in Activity<CallAttributes>.activities { follow(activity.id) }
        Task { await Self.started { self.follow($0) } }
        Task {
            await Self.startTokens { self.line.set(start: $0) }
        }
        tellCard()
    }

    private func follow(_ id: String) {
        guard followed.insert(id).inserted else { return }
        // (one started by push is also one to keep, and to take down when nothing is open)
        if running() != nil { isOn = true }
        Task { await Self.changes(of: id) { self.tellCard() } }
        tellCard()
    }

    /// The card that is up, as the hub is to know it. One with no token yet says nothing.
    private func tellCard() {
        guard let up = running() else { return line.set(card: nil) }
        if let token = up.pushToken, let incident = Int(up.attributes.call) {
            line.set(card: CardAddress(token: token, activity: up.id, incident: incident))
        }
    }

    private nonisolated static func started(_ heard: @escaping @MainActor (String) -> Void) async {
        for await activity in Activity<CallAttributes>.activityUpdates { await heard(activity.id) }
    }

    /// None while the person has Live Activities off for the app.
    private nonisolated static func startTokens(_ heard: @escaping @MainActor (Data?) -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await token in Activity<CallAttributes>.pushToStartTokenUpdates {
                    await heard(ActivityAuthorizationInfo().areActivitiesEnabled ? token : nil)
                }
            }
            group.addTask {
                for await isOn in ActivityAuthorizationInfo().activityEnablementUpdates {
                    await heard(isOn ? Activity<CallAttributes>.pushToStartToken : nil)
                }
            }
        }
    }

    private nonisolated static func changes(of id: String, _ heard: @escaping @MainActor () -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                guard let activity = Activity<CallAttributes>.activities.first(where: { $0.id == id }) else { return }
                for await _ in activity.pushTokenUpdates { await heard() }
            }
            group.addTask {
                guard let activity = Activity<CallAttributes>.activities.first(where: { $0.id == id }) else { return }
                for await _ in activity.activityStateUpdates { await heard() }
            }
        }
    }

    /// What the next card is made from: what is up or the last one made.
    var previous: LockedCard? {
        LockedCard.basis(up: running().map { $0.content.state.naming($0.attributes.call) }, last: last, declined: declined)
    }

    /// Calls the person isn't coming to, and whether each was an emergency then. Kept here, and between runs: a card the
    /// hub pushes says nothing of it.
    private var declined = UserDefaults.standard.dictionary(forKey: "card_declined") as? [String: Bool] ?? [:] {
        didSet { if declined != oldValue { UserDefaults.standard.set(declined, forKey: "card_declined") } }
    }

    /// The person opened a call. Not to be called for a notice.
    func open(_ id: SizeUp.ID, crew: Crew) {
        guard crew.mine(id) != .notComing else { return }
        ask()
    }

    private func ask() {
        (isWanted, isOn) = (true, true)
        asks += 1
    }

    func answered(_ answer: Statement.Answer, to id: SizeUp.ID, isNotice: Bool) {
        if answer == .notComing {
            declining.insert(id)
            // (also with no signal: its row goes now, not at the next read)
            if let card = previous?.declining(id) { show(card) }
        } else {
            declining.remove(id)
            declined[id] = nil
            last?.declined[id] = nil
            // (a notice gets no card)
            if !isNotice { ask() }
        }
    }

    /// The newest of what is to be shown. `isLeaving`: the app is going off screen, so the age is brought up to date.
    func show(_ card: LockedCard, isLeaving: Bool = false, isOpening: Bool = false) {
        let activity = running()
        let step = card.step(over: activity?.content.state, after: last, isOn: isOn, isWanted: isWanted, isLeaving: isLeaving, isOpening: isOpening)
        // (the app's list can be behind what a wake in the background has read)
        guard step != .ignore else { return }
        (last, declined) = (card, card.declined)
        declining = []
        if let activity, !card.calls.isEmpty {
            isWanted = false
            end(Set(Activity<CallAttributes>.activities.map(\.id)).subtracting([activity.id]))
        }
        switch step {
        case .ignore, .keep: break
        // (every one closed, or not for this person)
        case .takeDown: takeDown()
        case .update:
            guard let activity else { return }
            let (id, content) = (activity.id, content(card))
            Task { await Self.update(id, content) }
        case .start:
            (isOn, isWanted) = (true, true)
            guard let first = card.calls.first, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            end(Set(Activity<CallAttributes>.activities.map(\.id)))
            // (refused when the app isn't on screen: asked for again with the next news)
            if let new = try? Activity.request(attributes: CallAttributes(call: first.id), content: content(card), pushType: line.features.updates ? .token : nil) {
                isWanted = false
                follow(new.id)
            }
        // Swiped away. It comes back when the person opens or answers a call.
        case .forget: isOn = false
        }
    }

    #if DEBUG
    /// `SIZEUP_CARD`: a content state as the hub would push it, put up at the start; `SIZEUP_CARD_STALE`: the seconds
    /// until it is out of date. The Simulator is sent no such push.
    func playDebugCard() {
        let set = ProcessInfo.processInfo.environment
        guard let text = set["SIZEUP_CARD"], let card = try? JSONDecoder().decode(LockedCard.self, from: Data(text.utf8)) else { return }
        end(Set(Activity<CallAttributes>.activities.map(\.id)))
        // (the one of the run before is no reason to take this one down when the calls are read)
        (isOn, isWanted) = (false, false)
        let stale = set["SIZEUP_CARD_STALE"].flatMap(Double.init) ?? 60
        let up = try? Activity.request(attributes: CallAttributes(call: "1042"),
                                       content: ActivityContent(state: card, staleDate: .now + (stale < 0 ? 60 : stale)))
        // (a card can't be asked for already out of date: it is made so once it is up)
        guard stale < 0, let up else { return }
        let (id, old) = (up.id, ActivityContent(state: card, staleDate: .now - 1))
        Task {
            try? await Task.sleep(for: .seconds(2))
            await Self.update(id, old)
        }
    }
    #endif

    /// The phone is signed out: everything goes at once.
    func end() {
        (last, declining, declined) = (nil, [], [:])
        takeDown()
        line.forget()
    }

    private func takeDown() {
        (isOn, isWanted) = (false, false)
        end(Set(Activity<CallAttributes>.activities.map(\.id)))
        tellCard()
        if !isRefreshWanted() { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refresh) }
    }

    private func end(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        ending.formUnion(ids)
        Task { await Self.end(ids) }
    }

    // (an `Activity` may not be handed from the main actor to its own methods, so they are found again off it)
    private nonisolated static func update(_ id: String, _ content: ActivityContent<LockedCard>) async {
        await Activity<CallAttributes>.activities.first { $0.id == id }?.update(content)
    }

    /// Only those there when asked: one started since is the new one.
    private nonisolated static func end(_ ids: Set<String>) async {
        for activity in Activity<CallAttributes>.activities where ids.contains(activity.id) { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private func content(_ card: LockedCard) -> ActivityContent<LockedCard> {
        ActivityContent(state: card, staleDate: Date(timeIntervalSince1970: card.asOf + (line.isFed ? Self.fed : Self.fresh)), relevanceScore: card.alarm == nil ? 50 : 100)
    }

    /// Asks iOS to wake the app some time, while something is on the lock screen. It may be minutes, hours or never.
    func askToBeWoken() {
        guard running() != nil else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refresh)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 5 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Puts what this phone has and hasn't sent on the card as it is: with no signal, nothing else changes it.
    func reflect() {
        guard running() != nil, var card = previous else { return }
        crew.readKept()
        var isChanged = false
        for call in card.calls {
            let unsent = crew.unsentAnswer(call.id), isWithdrawn = crew.isWithdrawing(call.id)
            guard unsent != nil || isWithdrawn,
                  let answer = CardAnswer.known(unsent: unsent, isWithdrawn: isWithdrawn, isStuck: crew.isStuck, mine: nil,
                                                coming: call.coming, isRead: false, title: { $0.title }),
                  let new = card.saying(call.id, answer) else { continue }
            (card, isChanged) = (new, true)
        }
        if isChanged { show(card) }
    }

    /// Woken in the background: new calls join, closed ones leave.
    func readAgain() async {
        guard let client, running() != nil else { return }
        reflect()
        askToBeWoken()
        do throws(HubFailure) {
            let board = try await client.board()
            // (noted before the reads too: one delivered meanwhile is in neither what was read nor what still waits)
            crew.readKept()
            var waiting: [SizeUp.ID: Statement.Answer] = [:], withdrawing: Set<SizeUp.ID> = []
            for call in board.calls {
                waiting[call.id] = crew.unsentAnswer(call.id)
                if crew.isWithdrawing(call.id) { withdrawing.insert(call.id) }
            }
            var read: [SizeUp.ID: Coming] = [:]
            for call in board.calls.filter(\.isOpen).sorted(by: { $0.created > $1.created }).prefix(Self.answersRead) {
                read[call.id] = try? await client.coming(to: call.id)
            }
            // (an answer given on this phone and not sent yet isn't in the hub's)
            crew.readKept()
            var answers: [SizeUp.ID: CardAnswer] = [:]
            for call in board.calls {
                let coming = read[call.id]
                let isWithdrawn = crew.isWithdrawing(call.id) || (withdrawing.contains(call.id) && crew.unsentAnswer(call.id) == nil)
                answers[call.id] = CardAnswer.known(unsent: crew.unsentAnswer(call.id) ?? waiting[call.id], isWithdrawn: isWithdrawn, isStuck: crew.isStuck,
                                                    mine: coming?.mine?.said, coming: coming?.onTheWay, isRead: coming != nil) { $0.title }
            }
            guard running() != nil,
                  let card = LockedCard.of(board.calls, asOf: board.asOf, answers: answers, alarms: board.alarms, previous: previous, declining: declining)
            else { return }
            show(card)
        } catch {
            if error == .signInNeeded || error == .accountInactive { end() }
        }
    }
}

/// Keeps the lock screen at what the app knows.
struct LockScreenUpkeep: ViewModifier {
    @Environment(LockScreen.self) private var lock
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(Route.self) private var route
    @Environment(\.scenePhase) private var phase

    /// The open calls; none until the list has been read.
    private var open: [SizeUp] { live.boardAsOf.map { SizeUp.open(live.calls, asOf: $0, opened: live.opened) } ?? [] }

    private var card: LockedCard? {
        var answers: [SizeUp.ID: CardAnswer] = [:]
        for call in open {
            let mine = crew.mine(call.id)
            answers[call.id] = CardAnswer.known(unsent: crew.unsentAnswer(call.id), isWithdrawn: crew.isWithdrawing(call.id), isStuck: crew.isStuck, mine: mine,
                                                coming: crew.comingFailure[call.id] == nil ? crew.coming[call.id]?.onTheWay : nil,
                                                isRead: mine != nil || crew.coming[call.id] != nil) { $0.title }
        }
        return LockedCard.of(open, asOf: live.boardAsOf, answers: answers, alarms: live.alarms, previous: lock.previous, declining: lock.declining)
    }

    /// The calls on the card whose answers no screen is reading.
    private var unread: [SizeUp.ID] {
        guard phase == .active, lock.isOn else { return [] }
        let looked = route.place == .calls ? route.calls.last : nil
        return open.sorted { $0.created > $1.created }.prefix(LockScreen.answersRead).map(\.id).filter { $0 != looked }.sorted()
    }

    private struct News: Equatable {
        let card: LockedCard?
        let asks: Int
        /// (it can only be started with the app on screen: asked again as it gets there)
        let isOnScreen: Bool
    }

    func body(content: Content) -> some View {
        content
            #if DEBUG
            .task { lock.playDebugCard() }
            #endif
            .onChange(of: News(card: card, asks: lock.asks, isOnScreen: phase == .active), initial: true) { _, news in
                if let card = news.card { lock.show(card) }
            }
            .onChange(of: phase) { _, phase in
                if phase == .active {
                    lock.line.look()
                    if let card { lock.show(card, isOpening: true) }
                }
                guard phase == .background else { return }
                if let card { lock.show(card, isLeaving: true) }
                lock.askToBeWoken()
            }
            .task(id: unread) {
                await withTaskGroup(of: Void.self) { group in
                    for id in unread { group.addTask { await crew.follow(id) } }
                }
            }
    }
}

import ActivityKit
import BackgroundTasks
import SizeUpKit
import SizeUpLock
import SwiftUI

/// The one call on the lock screen and in the Dynamic Island.
///
/// It starts when the person opens or answers a call (iOS allows that only with the app on screen), follows while the app
/// runs, and goes when the call closes or the phone is signed out. With the app off screen an alert from the hub wakes it
/// to read the call again, and so does a background refresh, when iOS grants one. Between those it says its age.
@Observable @MainActor
final class LockScreen {
    private var choice = CardChoice()
    /// The call shown, or about to be.
    var call: SizeUp.ID? { choice.call }
    /// The one wanted in its place, until its card has started.
    var next: SizeUp.ID? { choice.next }
    /// Counts the asking, so that it is acted on also when nothing to show has changed.
    private(set) var asks = 0

    private let client: HubClient?
    /// The background refresh is also for what waits to be sent (`SignalWatch`): not to be cancelled then.
    var isRefreshWanted: () -> Bool = { false }

    /// After this long with nothing new from the hub it is marked old.
    private static let fresh: TimeInterval = 90
    static let refresh = "\(Bundle.main.bundleIdentifier!).lockscreen"

    init(client: HubClient?) {
        self.client = client
        // (left from before iOS ended the app)
        choice = CardChoice(up: Activity<CallAttributes>.activities.first(where: Self.isUp)?.attributes.call)
    }

    /// Taken down, but listed by iOS a while yet.
    private var ending: Set<String> = []

    private func running(_ call: SizeUp.ID) -> Activity<CallAttributes>? {
        let all = Activity<CallAttributes>.activities
        let id = LockedCall.card(of: call, among: all.map { ($0.id, $0.attributes.call, Self.isUp($0)) }, ending: ending)
        return all.first { $0.id == id }
    }

    private nonisolated static func isUp(_ activity: Activity<CallAttributes>) -> Bool {
        activity.activityState == .active || activity.activityState == .stale
    }

    /// The person opened a call. One they are on their way to stays, unless they are on their way to this one too.
    /// Not to be called for a notice: none gets a card.
    func open(_ id: SizeUp.ID, crew: Crew) {
        guard crew.mine(id) != .notComing else { return }
        if let call, call != id, crew.mine(call).isComing, !crew.mine(id).isComing { return }
        ask(for: id)
    }

    private func ask(for id: SizeUp.ID) {
        choice.ask(for: id, isCallUp: call.flatMap(running) != nil)
        asks += 1
    }

    func answered(_ answer: Statement.Answer, to id: SizeUp.ID, isNotice: Bool) {
        if answer != .notComing, !isNotice { ask(for: id) }
        else if next == id { choice.forgetNext() }
        else if call == id { over() }
    }

    /// The call whose card is up is over, or not for this person: another one asked for meanwhile comes in its place.
    func over() {
        let wanted = next
        end()
        if let wanted { ask(for: wanted) }
    }

    /// The one wanted in its place is over before its card could start.
    func forgetNext() { choice.forgetNext() }

    /// The newest of what is to be shown of `id`, the call whose card is up or the one wanted in its place. `isAnswerKnown`:
    /// else the answer shown stays. `isLeaving`: the app is going off screen, so the age is brought up to date.
    func show(_ new: LockedCall, of id: SizeUp.ID, isAnswerKnown: Bool, isLeaving: Bool = false) {
        guard id == call || id == next else { return }
        var new = new
        if let activity = running(id) {
            choice.isUp(id)
            let old = activity.content.state
            if !isAnswerKnown { new.answer = old.answer }
            var same = new
            same.asOf = old.asOf
            // (the hub is read every few seconds; the age on the lock screen is in minutes)
            guard same != old || new.asOf - old.asOf >= (isLeaving ? 1 : 30) else { return }
            let (card, content) = (activity.id, Self.content(new))
            Task { await Self.update(card, content) }
        } else if id == next || choice.isWanted {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let old = Set(Activity<CallAttributes>.activities.map(\.id))
            // (refused when the app isn't on screen: asked for again with the next news)
            choice.start(id, request: { (try? Activity.request(attributes: CallAttributes(call: id), content: Self.content(new))) != nil },
                         endOthers: { end(old) })
        } else {
            // Swiped away. It comes back when the person opens or answers the call again.
            choice.leave()
        }
    }

    /// The call is over, or the phone is signed out: everything goes at once.
    func end() {
        choice = CardChoice()
        end(Set(Activity<CallAttributes>.activities.map(\.id)))
        if !isRefreshWanted() { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refresh) }
    }

    private func end(_ ids: Set<String>) {
        ending.formUnion(ids)
        Task { await Self.end(ids) }
    }

    // (an `Activity` may not be handed from the main actor to its own methods, so they are found again off it)
    private nonisolated static func update(_ id: String, _ content: ActivityContent<LockedCall>) async {
        await Activity<CallAttributes>.activities.first { $0.id == id }?.update(content)
    }

    /// Only those there when asked: one started since is for another call.
    private nonisolated static func end(_ ids: Set<String>) async {
        for activity in Activity<CallAttributes>.activities where ids.contains(activity.id) { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private static func content(_ call: LockedCall) -> ActivityContent<LockedCall> {
        ActivityContent(state: call, staleDate: Date(timeIntervalSince1970: call.asOf + fresh), relevanceScore: call.alarm == nil ? 50 : 100)
    }

    /// Asks iOS to wake the app some time, while something is on the lock screen. It may be minutes, hours or never.
    func askToBeWoken() {
        guard let call, running(call) != nil else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refresh)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 5 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Woken in the background: takes a closed call off, else brings it up to date.
    func readAgain() async {
        guard let client, let id = call, let activity = running(id) else { return }
        askToBeWoken()
        do throws(HubFailure) {
            let board = try await client.board()
            var listed = board.calls.first { $0.id == id }
            if listed == nil {
                do throws(HubFailure) { listed = try await client.sizeUp(id) } catch { if error != .noSuchCall { throw error } }
            }
            guard call == id else { return }
            guard let listed, listed.isOpen, !listed.isNotice else { return over() }
            let coming = try? await client.coming(to: id)
            var new = LockedCall(listed, answer: activity.content.state.answer, coming: coming?.onTheWay, alarms: board.alarms, asOf: board.asOf)
            // (an answer given on this phone and not sent yet isn't in the hub's)
            if let said = coming?.mine?.said, activity.content.state.answer?.contains("·") != true { new.answer = said.title }
            // (two alerts close together, or the app opened meanwhile: the newer one stays)
            guard new.asOf >= activity.content.state.asOf else { return }
            await Self.update(activity.id, Self.content(new))
        } catch {
            if error == .signInNeeded || error == .accountInactive { end() }
        }
    }
}

private extension Statement.Answer? {
    var isComing: Bool { self != nil && self != .notComing }
}

/// Keeps the lock screen at what the app knows.
struct LockScreenUpkeep: ViewModifier {
    @Environment(LockScreen.self) private var lock
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(Route.self) private var route
    @Environment(\.scenePhase) private var phase

    /// The one wanted in its place, with the app on screen to start its card; else the one up.
    private var now: Shown? {
        if phase == .active, let next = lock.next, let shown = shown(next) { return shown }
        return lock.call.flatMap(shown)
    }

    private struct Shown: Equatable {
        let id: SizeUp.ID
        let call: LockedCall
    }

    private func shown(_ id: SizeUp.ID) -> Shown? {
        guard let call = live.listed(id), let asOf = live.boardAsOf else { return nil }
        var answer = crew.mine(id)?.title
        if crew.unsent(.call(id)) != nil, let said = answer { answer = "\(said) · \(crew.isStuck ? "not sent" : "sending")" }
        let coming = crew.comingFailure[id] == nil ? crew.coming[id]?.onTheWay : nil
        return Shown(id: id, call: LockedCall(call, answer: answer, coming: coming, alarms: live.alarms, asOf: asOf))
    }

    /// The call whose answers no screen is reading.
    private var unread: SizeUp.ID? {
        guard phase == .active, let id = lock.call, !(route.place == .calls && route.calls.last == id) else { return nil }
        return id
    }

    private func isNotice(_ id: SizeUp.ID?) -> Bool { id.flatMap { live.listed($0) }?.isNotice == true }

    private func isAnswerKnown(_ id: SizeUp.ID) -> Bool { crew.coming[id] != nil || crew.mine(id) != nil }

    private struct News: Equatable {
        let shown: Shown?
        let asks: Int
        let isNotice, isNextNotice: Bool
        /// (it can only be started with the app on screen: asked again as it gets there)
        let isOnScreen: Bool
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: News(shown: now, asks: lock.asks, isNotice: isNotice(lock.call), isNextNotice: isNotice(lock.next), isOnScreen: phase == .active), initial: true) { _, news in
                // (a read says it is a notice now: none has a card)
                if news.isNextNotice { lock.forgetNext() }
                else if news.isNotice { lock.over() }
                else if let new = news.shown { lock.show(new.call, of: new.id, isAnswerKnown: isAnswerKnown(new.id)) }
            }
            .onChange(of: live.boardAsOf) { _, asOf in
                guard let asOf else { return }
                if let id = lock.next, SizeUp.isOver(id, open: live.calls, asOf: asOf, opened: live.opened[id]) { lock.forgetNext() }
                if let id = lock.call, SizeUp.isOver(id, open: live.calls, asOf: asOf, opened: live.opened[id]) { lock.over() }
            }
            .onChange(of: phase) { _, phase in
                guard phase == .background else { return }
                if let now { lock.show(now.call, of: now.id, isAnswerKnown: isAnswerKnown(now.id), isLeaving: true) }
                lock.askToBeWoken()
            }
            .task(id: unread) { if let unread { await crew.follow(unread) } }
    }
}

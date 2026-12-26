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
    /// The call shown, or about to be.
    private(set) var call: SizeUp.ID?
    /// The person asked for it, and it isn't up yet.
    private var isWanted = false
    /// Counts the asking, so that it is acted on also when nothing to show has changed.
    private(set) var asks = 0

    private let client: HubClient?

    /// After this long with nothing new from the hub it is marked old.
    private static let fresh: TimeInterval = 90
    static let refresh = "\(Bundle.main.bundleIdentifier!).lockscreen"

    init(client: HubClient?) {
        self.client = client
        // (left from before iOS ended the app)
        call = Activity<CallAttributes>.activities.first(where: Self.isUp)?.attributes.call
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
        (call, isWanted) = (id, true)
        asks += 1
    }

    func answered(_ answer: Statement.Answer, to id: SizeUp.ID, isNotice: Bool) {
        if answer != .notComing, !isNotice { ask(for: id) }
        else if call == id { end() }
    }

    /// The newest of what is to be shown. `isAnswerKnown`: else the answer shown stays. `isLeaving`: the app is going off
    /// screen, so the age is brought up to date.
    func show(_ new: LockedCall, isAnswerKnown: Bool, isLeaving: Bool = false) {
        guard let call else { return }
        var new = new
        if let activity = running(call) {
            isWanted = false
            let old = activity.content.state
            if !isAnswerKnown { new.answer = old.answer }
            var same = new
            same.asOf = old.asOf
            // (the hub is read every few seconds; the age on the lock screen is in minutes)
            guard same != old || new.asOf - old.asOf >= (isLeaving ? 1 : 30) else { return }
            let (id, content) = (activity.id, Self.content(new))
            Task { await Self.update(id, content) }
        } else if isWanted {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            endAll()
            // (refused when the app isn't on screen: asked for again with the next news)
            if (try? Activity.request(attributes: CallAttributes(call: call), content: Self.content(new))) != nil { isWanted = false }
        } else {
            // Swiped away. It comes back when the person opens or answers the call again.
            self.call = nil
        }
    }

    /// The call is over, or the phone is signed out: everything goes at once.
    func end() {
        (call, isWanted) = (nil, false)
        endAll()
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refresh)
    }

    private func endAll() {
        let ids = Set(Activity<CallAttributes>.activities.map(\.id))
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
            guard let listed, listed.isOpen, !listed.isNotice else { return end() }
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

    private var now: LockedCall? {
        guard let id = lock.call, let call = live.listed(id), let asOf = live.boardAsOf else { return nil }
        var answer = crew.mine(id)?.title
        if crew.unsent(.call(id)) != nil, let said = answer { answer = "\(said) · \(crew.isStuck ? "not sent" : "sending")" }
        let coming = crew.comingFailure[id] == nil ? crew.coming[id]?.onTheWay : nil
        return LockedCall(call, answer: answer, coming: coming, alarms: live.alarms, asOf: asOf)
    }

    /// The call whose answers no screen is reading.
    private var unread: SizeUp.ID? {
        guard phase == .active, let id = lock.call, !(route.place == .calls && route.calls.last == id) else { return nil }
        return id
    }

    private var isNotice: Bool { lock.call.flatMap { live.listed($0) }?.isNotice == true }

    private var isAnswerKnown: Bool { lock.call.map { crew.coming[$0] != nil || crew.mine($0) != nil } ?? false }

    private struct News: Equatable {
        let call: LockedCall?
        let asks: Int
        let isNotice: Bool
        /// (it can only be started with the app on screen: asked again as it gets there)
        let isOnScreen: Bool
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: News(call: now, asks: lock.asks, isNotice: isNotice, isOnScreen: phase == .active), initial: true) { _, news in
                // (a read says it is a notice now: none has a card)
                if news.isNotice { lock.end() }
                else if let new = news.call { lock.show(new, isAnswerKnown: isAnswerKnown) }
            }
            .onChange(of: live.boardAsOf) { _, asOf in
                guard let id = lock.call, let asOf else { return }
                if SizeUp.isOver(id, open: live.calls, asOf: asOf, opened: live.opened[id]) { lock.end() }
            }
            .onChange(of: phase) { _, phase in
                guard phase == .background else { return }
                if let now { lock.show(now, isAnswerKnown: isAnswerKnown, isLeaving: true) }
                lock.askToBeWoken()
            }
            .task(id: unread) { if let unread { await crew.follow(unread) } }
    }
}

import SizeUpKit
import SizeUpLock
import SwiftUI
import WidgetKit

/// Leaves the Home Screen widget its copy of the open calls, and takes it away.
///
/// The app writes it while it runs, and when an alert wakes it. Between those the widget says how old it is.
@MainActor
final class HomeWidget {
    private let client: HubClient?
    private let store = GlanceStore.shared
    /// Counts the clearing, so that a read begun before a sign-out writes nothing after it.
    private var cleared = 0

    /// What was written last, so that no screen reads the file.
    private(set) var last: Glance?

    init(client: HubClient?) {
        self.client = client
        last = store?.read()
    }

    func write(_ new: Glance, isLeaving: Bool = false) {
        guard let store else { return }
        var new = new
        #if DEBUG
        // `SIZEUP_WIDGET_AGE`: for the pictures, how a copy looks that many seconds after it was read.
        new.asOf -= ProcessInfo.processInfo.environment["SIZEUP_WIDGET_AGE"].flatMap(Double.init) ?? 0
        #endif
        // (an older read, as after two alerts close together, changes nothing)
        guard new.asOf >= last?.asOf ?? 0, isLeaving ? new != last : new.isNews(after: last) else { return }
        store.write(new)
        self.last = new
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Signed out: nothing of a call stays on the Home Screen.
    func clear() {
        cleared += 1
        last = nil
        store?.clear()
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Whether the person has put the widget anywhere: only then is anything read just for it.
    static func isInUse() async -> Bool {
        await withCheckedContinuation { done in
            WidgetCenter.shared.getCurrentConfigurations { done.resume(returning: (try? $0.get())?.isEmpty == false) }
        }
    }

    /// Woken in the background: reads what the widget shows.
    func readAgain() async {
        guard let client, store != nil, await Self.isInUse() else { return }
        let before = cleared
        do throws(HubFailure) {
            let board = try await client.board()
            let open = board.calls.filter(\.isOpen)
            var opened: [SizeUp.ID: SizeUp] = [:], coming: [SizeUp.ID: Coming] = [:]
            if let newest = open.max(by: { $0.created < $1.created })?.id {
                opened[newest] = try? await client.sizeUp(newest)
                coming[newest] = try? await client.coming(to: newest)
            }
            let roster = try? await client.roster()
            guard cleared == before else { return }
            let mine = roster.map { Glance.Mine($0.mine, clockAhead: board.asOf.timeIntervalSinceNow, unsent: nil) }
            write(Glance(calls: board.calls, opened: opened, coming: coming, alarms: board.alarms, roster: roster,
                         mine: mine ?? last?.mine, asOf: .now, clockAhead: board.asOf.timeIntervalSinceNow, last: last))
        } catch {
            if error == .signInNeeded || error == .accountInactive { clear() }
        }
    }
}

extension Glance.Mine {
    /// `unsent`: a duty change said here and still on its way.
    init(_ duty: MyDuty, clockAhead: TimeInterval, unsent: Statement?) {
        self.init(isOn: duty.isOn, until: duty.until.map { $0.timeIntervalSince1970 - clockAhead }, isUnsent: unsent != nil)
    }
}

/// Keeps the widget's copy at what the app knows.
struct HomeWidgetUpkeep: ViewModifier {
    @Environment(\.homeWidget) private var widget
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(\.scenePhase) private var phase

    private var now: Glance? {
        guard let widget, let asOf = live.boardReadAt, let hubTime = live.boardAsOf else { return nil }
        let ahead = hubTime.timeIntervalSince(asOf)
        let mine = crew.knownDuty.map { Glance.Mine($0, clockAhead: ahead, unsent: crew.unsent(.duty)) }
        return Glance(calls: live.calls, opened: live.opened, coming: crew.coming, alarms: live.alarms, roster: crew.roster,
                      mine: mine, asOf: asOf, clockAhead: ahead, last: widget.last)
    }

    /// The call whose hazard the widget would show and the app hasn't read yet.
    private var unread: SizeUp.ID? {
        guard phase == .active, let id = live.calls.filter(\.isOpen).max(by: { $0.created < $1.created })?.id, live.opened[id] == nil else { return nil }
        return id
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: now, initial: true) { _, now in if let now { widget?.write(now) } }
            .onChange(of: phase) { _, phase in if phase == .background, let now { widget?.write(now, isLeaving: true) } }
            .task(id: unread) { if let unread, await HomeWidget.isInUse() { await live.readCall(unread) } }
    }
}

extension EnvironmentValues {
    @Entry var homeWidget: HomeWidget?
}

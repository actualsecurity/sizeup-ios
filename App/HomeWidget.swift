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
    private let crew: Crew
    private let store = GlanceStore.shared
    /// Counts the clearing, so that a read begun before a sign-out writes nothing after it.
    private var cleared = 0
    /// What was written last, so that no screen reads the file.
    private(set) var last: Glance?

    init(client: HubClient?, crew: Crew) {
        (self.client, self.crew) = (client, crew)
        last = store?.read()
    }

    /// Only while the widget is somewhere: with none, nothing of a call is left on the phone.
    func write(_ new: Glance, isLeaving: Bool = false) async {
        let before = cleared
        guard let store, let isPlaced = await Self.isPlaced(), cleared == before else { return }
        guard isPlaced else { return remove() }
        var new = new
        #if DEBUG
        // `SIZEUP_WIDGET_AGE`: for the pictures, how a copy looks that many seconds after it was read.
        new.asOf -= ProcessInfo.processInfo.environment["SIZEUP_WIDGET_AGE"].flatMap(Double.init) ?? 0
        #endif
        guard new.replaces(last, isLeaving: isLeaving) else { return }
        store.write(new)
        last = new
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// An alert came: what the widget has may be behind it, until something newer is written.
    func markOld() {
        guard let store, var copy = last, !copy.isOutOfDate else { return }
        copy.isOutOfDate = true
        store.write(copy)
        last = copy
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Signed out: nothing of a call stays on the Home Screen.
    func clear() {
        cleared += 1
        remove()
    }

    private func remove() {
        last = nil
        store?.clear()
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Whether the person has put the widget anywhere; nil when iOS doesn't say.
    static func isPlaced() async -> Bool? {
        await withCheckedContinuation { done in
            WidgetCenter.shared.getCurrentConfigurations { done.resume(returning: (try? $0.get()).map { !$0.isEmpty }) }
        }
    }

    /// Woken in the background: reads what the widget shows. The calls are written as soon as they are read, the rest
    /// after. `markOld` comes first, so that a read that fails leaves nothing looking current.
    func readAgain() async {
        let before = cleared
        guard let client, store != nil, let isPlaced = await Self.isPlaced(), cleared == before else { return }
        guard isPlaced else { return remove() }
        do throws(HubFailure) {
            let board = try await client.board()
            guard cleared == before else { return }
            let asOf = Date.now, ahead = board.asOf.timeIntervalSince(asOf)
            func copy(_ opened: [SizeUp.ID: SizeUp], _ coming: [SizeUp.ID: Coming], _ roster: Roster?) -> Glance {
                let mine = Glance.Mine.kept(read: roster.map { Glance.Mine($0.mine, clockAhead: ahead) }, unsent: crew.unsentDuty(), last: last?.mine)
                return Glance(calls: board.calls, opened: opened, coming: coming, alarms: board.alarms, roster: roster,
                              mine: mine, asOf: asOf, clockAhead: ahead, last: last)
            }
            await write(copy([:], [:], nil))
            // (every phone wakes at the same moment: they don't all ask for the rest in the same instant)
            try? await Task.sleep(for: .milliseconds(.random(in: 0...3000)))
            var opened: [SizeUp.ID: SizeUp] = [:], coming: [SizeUp.ID: Coming] = [:]
            if let newest = board.calls.filter(\.isOpen).max(by: { $0.created < $1.created })?.id {
                opened[newest] = try? await client.sizeUp(newest)
                coming[newest] = try? await client.coming(to: newest)
            }
            let roster = try? await client.roster()
            guard cleared == before else { return }
            await write(copy(opened, coming, roster))
        } catch {
            if error == .signInNeeded || error == .accountInactive { clear() }
        }
    }
}

extension Glance.Mine {
    init(_ duty: MyDuty, clockAhead: TimeInterval) {
        self.init(isOn: duty.isOn, until: duty.until.map { $0.timeIntervalSince1970 - clockAhead }, isUnsent: false)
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
        let mine = Glance.Mine.kept(read: crew.knownDuty.map { Glance.Mine($0, clockAhead: ahead) }, unsent: crew.unsent(.duty),
                                    last: widget.last?.mine)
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
            .onChange(of: now, initial: true) { _, now in if let now { Task { await widget?.write(now) } } }
            .onChange(of: phase) { _, phase in if phase == .background, let now { Task { await widget?.write(now, isLeaving: true) } } }
            .task(id: unread) { if let unread, await HomeWidget.isPlaced() == true { await live.readCall(unread) } }
    }
}

extension EnvironmentValues {
    @Entry var homeWidget: HomeWidget?
}

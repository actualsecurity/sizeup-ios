import Observation
import SizeUpKit
import UIKit

/// Who is coming and who is on duty, and what the person said of themselves on this phone.
@Observable @MainActor
final class Crew {
    private(set) var coming: [SizeUp.ID: Coming] = [:]
    /// Nil until the hub has said, or when it doesn't offer it.
    private(set) var roster: Roster?
    /// Why it couldn't be read last time.
    private(set) var comingFailure: [SizeUp.ID: HubFailure] = [:]
    private(set) var rosterFailure: HubFailure?
    /// Never reached the hub, and won't.
    private(set) var lost: Set<Statement.Subject> = []
    /// Tried, and the hub didn't answer.
    private(set) var isStuck = false
    private var outbox = Outbox()

    private let client: HubClient?
    private let live: LiveHub
    /// Nil for a local hub's made-up device: nothing outlives a run there.
    private let store: Keychain?
    private var isLoaded = false
    private let tapped = Bell()
    /// How many answers the hub has taken: a list asked for before the last one may not know it yet.
    private var takes = 0
    private var task = UIBackgroundTaskIdentifier.invalid

    init(hub: Hub, live: LiveHub) {
        (client, self.live, store) = (hub.client, live, hub.outbox)
    }

    /// Said here, and not at the hub yet.
    func unsent(_ subject: Statement.Subject) -> Statement? { outbox.unsent(subject) }

    /// What the person last said for a call, whether the hub has it or not.
    func mine(_ call: SizeUp.ID) -> Statement.Answer? {
        if case .answer(let answer, _) = unsent(.call(call)) { return answer }
        return coming[call]?.mine?.said
    }

    /// Whether the person can answer for it: also before the hub has said who is coming, as with no signal.
    func mayAnswer(_ call: SizeUp) -> Bool {
        call.isOpen && (coming[call.id]?.isOpen ?? (roster != nil && comingFailure[call.id] != .notServed))
    }

    func say(_ statement: Statement) {
        load()
        lost.remove(statement.subject)
        outbox.say(statement)
        save()
        // (the phone goes back into the pocket right after the tap)
        if task == .invalid { task = UIApplication.shared.beginBackgroundTask { [weak self] in self?.rest() } }
        tapped.ring()
    }

    /// Signed out.
    func forget() {
        load()
        outbox.forget()
        save()
        (coming, comingFailure, roster, rosterFailure, lost, isStuck) = ([:], [:], nil, nil, [], false)
        rest()
    }

    /// Sends what was said until the hub has it. Runs whenever the app does, not only on screen.
    func deliver() async {
        load()
        var failures = 0
        while !Task.isCancelled {
            let heard = tapped.rings
            lost.formUnion(outbox.dropOld().map(\.subject))
            var isFailing = false
            for change in outbox.changes where await !deliver(change) { isFailing = true }
            guard !Task.isCancelled else { return }
            save()
            if outbox.changes.isEmpty { rest() }
            isStuck = isFailing
            failures = isFailing ? failures + 1 : 0
            // (renumbered: at once)
            if !isFailing, !outbox.changes.isEmpty { continue }
            _ = await tapped.wait(since: heard, upTo: isFailing ? .seconds(min(2 * failures, 10)) : .seconds(3600))
        }
    }

    /// Whether the hub answered.
    private func deliver(_ change: Outbox.Change) async -> Bool {
        guard let client, let reply = try? await client.send(change) else { return false }
        guard !Task.isCancelled else { return false }
        outbox.heard(reply.outcome, of: change, last: reply.last)
        takes += 1
        if reply.outcome == .refused { lost.insert(change.statement.subject) }
        switch (reply.standing, change.statement.subject) {
        case (.answer(let answer), .call(let call)): coming[call]?.mine = answer
        case (.duty(let duty), .duty): roster?.mine = duty
        default: break
        }
        live.crewBell.ring()
        return true
    }

    /// Reads who is coming to a call until cancelled.
    func follow(_ call: SizeUp.ID) async {
        while !Task.isCancelled {
            let heard = live.crewBell.rings, before = takes
            var wait = Duration.seconds(5)
            do throws(HubFailure) {
                guard let client else { throw .signInNeeded }
                let list = try await client.coming(to: call)
                guard !Task.isCancelled else { return }
                if takes == before {
                    coming[call] = list
                    outbox.saw(list, for: call)
                    resume()
                }
                comingFailure[call] = nil
            } catch {
                guard !Task.isCancelled else { return }
                comingFailure[call] = error
                if error == .notServed { (coming[call], wait) = (nil, .seconds(60)) }
            }
            await live.pause(on: live.crewBell, since: heard, upTo: wait)
        }
    }

    /// Reads who is on duty until cancelled.
    func followRoster() async {
        while !Task.isCancelled {
            let heard = live.crewBell.rings, before = takes
            var wait = Duration.seconds(15)
            do throws(HubFailure) {
                guard let client else { throw .signInNeeded }
                let new = try await client.roster()
                guard !Task.isCancelled else { return }
                if takes == before {
                    roster = new
                    outbox.saw(new)
                    resume()
                }
                rosterFailure = nil
            } catch {
                guard !Task.isCancelled else { return }
                rosterFailure = error
                if error == .notServed { (roster, wait) = (nil, .seconds(60)) }
            }
            await live.pause(on: live.crewBell, since: heard, upTo: wait)
        }
    }

    /// The hub's list may show that it lost something this phone said.
    private func resume() {
        save()
        if !outbox.changes.isEmpty, !isStuck { tapped.ring() }
    }

    private func load() {
        guard !isLoaded, let store else { return }
        // (it throws before the phone's first unlock: then later)
        guard let kept: Outbox? = try? store.value() else { return }
        isLoaded = true
        if let kept, outbox == Outbox() { outbox = kept }
    }

    private var saved: Outbox?
    private func save() {
        guard isLoaded, outbox != saved, let store, (try? store.set(outbox)) != nil else { return }
        saved = outbox
    }

    private func rest() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

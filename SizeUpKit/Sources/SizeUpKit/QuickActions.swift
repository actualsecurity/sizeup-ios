import Foundation

/// What can be asked of the app without going through its screens.
public enum QuickAction: String, CaseIterable, Sendable { case newestCall, onDuty, offDuty }

/// What `QuickActions` reads of the hub, fresh at each asking.
public protocol QuickHub: Sendable {
    func board() async throws(HubFailure) -> HubClient.Board
    func roster() async throws(HubFailure) -> Roster
}

extension HubClient: QuickHub {}

/// Does one of them, and says what it did. Nothing is guessed: what can't be told is said to be so.
@MainActor public struct QuickActions {
    /// A call, as much of it as can be said aloud.
    public struct Call: Hashable, Sendable {
        public let id: SizeUp.ID
        public let kind, detail, address: String
    }

    public enum Done: Equatable, Sendable {
        case signedOut
        /// The phone hasn't been unlocked since it started.
        case locked
        case newest(Call)
        case noOpenCalls
        case cannotRead(HubFailure)
        /// Nil: the hub hasn't said until when. `already`: nothing was changed.
        case onDuty(until: Date?, already: Bool)
        case offDuty(already: Bool)
        /// It waits on this phone. `why`: nil when the hub hasn't been heard from at all.
        case dutyNotSent(on: Bool, why: HubFailure?)
        case dutyNotRecorded
        /// The hub doesn't offer it.
        case noDuty
        case notAllowed
        /// Given up on: nothing was changed.
        case tooSlow
    }

    private let hub: (any QuickHub)?
    private let crew: Crew
    /// Nil: it can't be told yet.
    private let isSignedIn: @MainActor () async -> Bool?
    /// iOS gives a shortcut some 30 seconds, and then says something of its own.
    var limit = Duration.seconds(20)

    public init(hub: (any QuickHub)?, crew: Crew, isSignedIn: @escaping @MainActor () async -> Bool?) {
        (self.hub, self.crew, self.isSignedIn) = (hub, crew, isSignedIn)
    }

    /// Within `limit`, whatever the connection does.
    public func run(_ action: QuickAction) async -> Done {
        let heard = Bell()
        var done: Done?
        let work = Task {
            done = await perform(action)
            heard.ring()
        }
        _ = await heard.wait(since: Bell.Rings(), upTo: limit)
        if let done { return done }
        // (said already: it goes on, and waits if need be. Else nothing is said any more.)
        if action != .newestCall, case .duty(let isOn, _, _) = crew.unsent(.duty), isOn == (action == .onDuty) {
            return .dutyNotSent(on: isOn, why: nil)
        }
        work.cancel()
        return action == .newestCall ? .cannotRead(.unreachable) : .tooSlow
    }

    private func perform(_ action: QuickAction) async -> Done {
        guard let signedIn = await isSignedIn() else { return .locked }
        guard signedIn, let hub else { return .signedOut }
        // (a shortcut can be all that runs: what still waits from before counts, and is replaced by what is said now)
        crew.readKept()
        switch action {
        case .newestCall:
            do throws(HubFailure) {
                guard let call = try await hub.board().calls.calls.first else { return .noOpenCalls }
                return .newest(Call(id: call.id, kind: call.kind, detail: call.detail, address: call.address))
            } catch { return Self.ends(error) ?? .cannotRead(error) }
        case .onDuty: return await duty(on: true, hub)
        case .offDuty: return await duty(on: false, hub)
        }
    }

    private static func ends(_ failure: HubFailure) -> Done? {
        failure == .signInNeeded || failure == .accountInactive ? .signedOut : failure == .phoneLocked ? .locked : nil
    }

    private func duty(on: Bool, _ hub: any QuickHub) async -> Done {
        // (the opposite still waits: replaced before anything that can hang, or given up on, it would go out later)
        if case .duty(let waiting, _, _) = crew.unsent(.duty), waiting != on { crew.say(.duty(isOn: on, until: nil)) }
        var roster: Roster?
        do throws(HubFailure) { roster = try await hub.roster() } catch {
            if let end = Self.ends(error) { return end }
            if error == .notServed { return .noDuty }
            if error == .notAllowed { return .notAllowed }
            // (no connection: it is kept and sent later, as on the Duty tab)
        }
        guard !Task.isCancelled else { return .tooSlow }
        let told: Crew.Told
        var wasOff = false
        if case .duty(let waiting, _, _) = crew.unsent(.duty), waiting == on {
            // (asked for already, and not there yet: said again, it would end later than what was asked)
            told = await crew.send(.duty)
        } else if on, let roster, crew.unsent(.duty) == nil, roster.mine.isOn(at: roster.asOf), !roster.mine.isAutomatic {
            // (nor is an end that was set by hand moved by asking again; automatic duty becomes theirs by it)
            return .onDuty(until: roster.mine.until, already: true)
        } else {
            // ("off" always goes: by hand, so that arriving somewhere doesn't undo it)
            wasOff = !on && crew.unsent(.duty) == nil && roster.map { !$0.mine.isOn(at: $0.asOf) } == true
            told = await crew.tell(.duty(isOn: on, until: nil))
        }
        switch told {
        case .notSent:
            let why = crew.sendFailure
            return why.flatMap(Self.ends) == .signedOut ? .signedOut : .dutyNotSent(on: on, why: why)
        case .refused: return .dutyNotRecorded
        case .sent:
            // (what the hub has now: something newer may have been said on another phone)
            let mine = crew.knownDuty
            return mine?.isOn ?? on ? .onDuty(until: mine?.until, already: false) : .offDuty(already: wasOff)
        }
    }
}

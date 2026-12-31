import Foundation
import Observation

/// What `Crew` needs of the hub.
public protocol CrewHub: Sendable {
    func coming(to call: String) async throws(HubFailure) -> Coming
    func roster() async throws(HubFailure) -> Roster
    func person() async throws(HubFailure) -> String?
    func send(_ change: Outbox.Change) async throws(HubFailure) -> HubClient.Reply
    /// For an automation's answer: whether it may be sent at all, and the call as it is now.
    func takesAutoAnswers() async throws(HubFailure) -> Bool
    func sizeUp(_ call: String) async throws(HubFailure) -> SizeUp
}

public extension CrewHub {
    func takesAutoAnswers() async throws(HubFailure) -> Bool { false }
    func sizeUp(_ call: String) async throws(HubFailure) -> SizeUp { throw .notServed }
}

extension HubClient: CrewHub {}

public protocol OutboxStore: Sendable {
    /// Nil when nothing was ever kept. Throws when that can't be told, as before the phone's first unlock.
    func read() throws -> Outbox?
    func write(_ outbox: Outbox) throws
}

public struct KeychainOutbox: OutboxStore {
    private let keychain: Keychain
    public init(service: String) { keychain = Keychain(service: service, account: "outbox") }
    public func read() throws -> Outbox? { try keychain.value() }
    public func write(_ outbox: Outbox) throws { try keychain.set(outbox) }
}

/// Who is coming and who is on duty, and what the person said of themselves on this phone.
@Observable @MainActor
public final class Crew {
    /// What only the app can do.
    @MainActor public struct Phone {
        /// Asks iOS to let the app go on for a moment after it leaves the screen; the closure is called when that is over.
        var stayAwake: @MainActor (@escaping @MainActor () -> Void) -> Void
        var rest: @MainActor () -> Void
        /// Tells the person, when the app isn't on screen to show it, that something they said was not recorded; that it still
        /// waits to be sent; or that the call they answered is closed. And takes that back.
        var tellUnsent: @MainActor () -> Void
        var tellWaiting: @MainActor () -> Void
        var tellClosed: @MainActor () -> Void
        var takeBack: @MainActor () -> Void
        /// A notice was acknowledged after it had become a call: it wasn't recorded, and wants an answer.
        var tellCallNow: @MainActor () -> Void
        /// The rest of what a notification says of an acknowledgement, and takes back.
        var tellAcknowledgement: @MainActor (Acknowledging) -> Void

        public enum Acknowledging: Equatable, Sendable {
            /// The notice was closed first: not recorded.
            case closed
            /// Tapped on an alert, and not sent yet: and why.
            case waiting(HubFailure?)
            /// Nothing waits any more: the word that it does goes.
            case sent
        }

        /// True: something couldn't be sent, so the app is to be woken when there is a signal again. False: nothing waits.
        var wake: @MainActor (Bool) -> Void
        /// What became of an automation's answer, which is told on screen or not.
        var auto: @MainActor (AutoAnswer.News) -> Void
        /// The notification that says so. Signing out leaves it.
        public nonisolated static let notice = "unsent"

        /// Of the notifications on the phone, those that go when it is signed out.
        public nonisolated static func goingAtSignOut(_ delivered: [String]) -> [String] {
            delivered.filter { $0 != notice && $0 != AreaSession.notice }
        }

        public init(stayAwake: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void, rest: @escaping @MainActor () -> Void,
                    tellUnsent: @escaping @MainActor () -> Void, takeBack: @escaping @MainActor () -> Void,
                    tellWaiting: (@MainActor () -> Void)? = nil, tellClosed: (@MainActor () -> Void)? = nil,
                    wake: (@MainActor (Bool) -> Void)? = nil, tellCallNow: @escaping @MainActor () -> Void = {},
                    tellAcknowledgement: @escaping @MainActor (Acknowledging) -> Void = { _ in },
                    auto: (@MainActor (AutoAnswer.News) -> Void)? = nil) {
            self.tellAcknowledgement = tellAcknowledgement
            (self.stayAwake, self.rest, self.tellUnsent, self.takeBack) = (stayAwake, rest, tellUnsent, takeBack)
            (self.tellWaiting, self.tellClosed, self.tellCallNow) = (tellWaiting ?? tellUnsent, tellClosed ?? tellUnsent, tellCallNow)
            self.wake = wake ?? { _ in }
            self.auto = auto ?? { _ in }
        }

        static let none = Phone(stayAwake: { _ in }, rest: {}, tellUnsent: {}, takeBack: {})
    }

    public private(set) var coming: [String: Coming] = [:]
    /// The hub has offered "Responding with the rig" (#1401), so it takes people along with their rig.
    public var followsRigs: Bool { coming.values.contains { $0.rigChoice?.sceneRigs != nil } }
    public private(set) var roster: Roster?
    /// The person's id as others see them; nil until the hub has said, or when it keeps no acknowledgements.
    public var person: String? { outbox.person }
    /// Why it couldn't be read last time.
    public private(set) var comingFailure: [String: HubFailure] = [:]
    public private(set) var rosterFailure: HubFailure?
    /// Said here, and it never reached the hub or wasn't taken there. Until the person has seen it.
    public var lost: Set<Statement.Subject> { outbox.lost }
    /// Tried, and the hub couldn't be reached.
    public private(set) var isStuck = false
    /// The person was signed out before something they said had gone.
    public private(set) var leftUnsent = false

    /// What the hub has of the person's own. Apart from the lists: those can be a moment behind it.
    private var answers: [String: Answer] = [:]
    private var duty: MyDuty?
    private var outbox = Outbox()
    /// Whether the hub offers this at all; nil until it has said.
    private var isServed: Bool?

    @ObservationIgnored private let hub: (any CrewHub)?
    /// Nil for a local hub's made-up device: nothing outlives a run there.
    @ObservationIgnored private let store: (any OutboxStore)?
    @ObservationIgnored private let phone: Phone
    /// How long after it took something the hub's lists may still say what was before.
    @ObservationIgnored private let settling: Duration
    /// The least time between two reads of one list: sixty people answer within a minute.
    @ObservationIgnored private let spacing: Duration
    @ObservationIgnored private var takenAt: [Statement.Subject: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var isLoaded = false
    /// The person has been told that it is gone.
    @ObservationIgnored private var isToldLost = false
    /// Counts the sign-outs: what was asked for before one isn't taken after it.
    @ObservationIgnored private var forgets = 0
    /// Signed out while what was kept couldn't be read: who it was is dropped when it can be.
    @ObservationIgnored private var isStranger = false
    /// The longest to wait to hear what is said already, before an answer from an alert goes.
    @ObservationIgnored var patience = Duration.seconds(4)
    @ObservationIgnored var clock: any Clock<Duration> = ContinuousClock()
    @ObservationIgnored private var saved: Outbox?
    /// What the phone was last told of `wake`; nil when nothing yet.
    @ObservationIgnored private var isAwaiting: Bool?
    /// Told when an automation's answer, or Undo, is said here and before it goes anywhere.
    @ObservationIgnored public var saidNotByHand: @MainActor () -> Void = {}
    /// Told of the rig that came back with an answer: this phone is to share its location for it, from now.
    @ObservationIgnored public var heardRig: @MainActor (MyRig, Date, RigShare.Moment?) -> Void = { _, _, _ in }
    /// What the phone's share of a rig knows as an answer is sent: an older answer that comes late is told apart by it.
    @ObservationIgnored public var rigMoment: @MainActor () -> RigShare.Moment? = { nil }
    /// Why the last automation's answer for a call was dropped, and the call in words as last read.
    @ObservationIgnored private var refused: [String: AutoAnswer.Refusal] = [:]
    @ObservationIgnored private var lines: [String: String] = [:]
    /// On their way to the hub now.
    @ObservationIgnored private var sending: [Outbox.Change: Task<HubFailure?, Never>] = [:]
    @ObservationIgnored private let tapped = Bell()
    @ObservationIgnored private let rosterBell = Bell()
    @ObservationIgnored private var comingBells: [String: Bell] = [:]

    public convenience init(hub: (any CrewHub)?, store: (any OutboxStore)?, phone: Phone) {
        self.init(hub: hub, store: store, phone: phone, settling: .seconds(2), spacing: .seconds(3))
    }

    init(hub: (any CrewHub)?, store: (any OutboxStore)?, phone: Phone, settling: Duration, spacing: Duration) {
        (self.hub, self.store, self.phone, self.settling, self.spacing) = (hub, store, phone, settling, spacing)
    }

    // MARK: what the person said

    /// A duty change still on its way, read from the keychain too: an alert may start the app with no screen.
    public func unsentDuty() -> Statement? {
        load()
        return unsent(.duty)
    }

    /// Said here, and not at the hub yet.
    public func unsent(_ subject: Statement.Subject) -> Statement? { outbox.unsent(subject) }
    public var allUnsent: [Statement.Subject] { outbox.changes.map(\.statement.subject) }

    /// What the person said for a call that the hub doesn't have yet.
    public func unsentAnswer(_ call: String) -> Statement.Answer? {
        if case .answer(let answer, _, _) = unsent(.call(call)) { return answer }
        return nil
    }

    /// What the person last said for a call, whether the hub has it or not.
    public func mine(_ call: String) -> Statement.Answer? {
        if case .answer(let answer, _, _) = unsent(.call(call)) { return answer }
        // (being taken back: nothing is shown as said)
        if case .withdraw = unsent(.call(call)) { return nil }
        return answers[call]?.said
    }

    /// Undo said on this phone and not sent yet.
    public func isWithdrawing(_ call: String) -> Bool {
        if case .withdraw = unsent(.call(call)) { true } else { false }
    }

    /// Whether what stands of the person's own for this call was sent by an automation.
    public func isAutomatic(_ call: String) -> Bool {
        if let change = outbox.changes.first(where: { $0.statement.subject == .call(call) }) { return change.isAuto == true }
        return answers[call]?.isAutomatic == true
    }

    // MARK: an automation's answer

    /// Sends it, unless the person said something of this call by hand. Which call it is for is `QuickActions`' to find.
    public func answerAutomatically(_ answer: Statement.Answer, call: SizeUp) async -> AutoAnswer.Sent {
        let subject = Statement.Subject.call(call.id)
        load()
        guard !isWithdrawing(call.id) else { return .refused(.undone) }
        guard !outbox.isByHand(subject) else { return .refused(.byHand) }
        (refused[call.id], lines[call.id]) = (nil, call.line)
        say(.answer(answer, call: call.id), isUncompared: false, isAuto: true)
        _ = await send(subject)
        if let why = refused[call.id] { return .refused(why) }
        if unsent(subject) == nil { return .sent }
        if outbox.isByHand(subject) { return .refused(.byHand) }
        phone.auto(.waiting(answer, call: call.id, line: call.line))
        return .waiting(why: sendFailure)
    }

    /// Undo. Nothing when what stands was said by hand.
    public func undo(_ call: String) async {
        load()
        // (after the app was ended, nothing here may know that the one at the hub was an automation's: the hub does)
        guard !outbox.isByHand(.call(call)) else { return }
        _ = await tell(.withdraw(call: call))
        if isWithdrawing(call) { phone.auto(.undoWaiting(call: call)) }
    }

    /// The firehouse and the rig the person last said they are going for, whether the hub has it or not.
    public func getting(_ call: String) -> Statement.Getting? {
        if case .answer(_, _, let getting) = unsent(.call(call)) { return getting }
        guard let mine = answers[call], mine.firehouse != nil || mine.rig != nil else { return nil }
        return .init(place: mine.firehouse?.id, rig: mine.rig?.id)
    }

    /// Who else has the rig the person is going for.
    public func sharingRig(_ call: String) -> [Member] { getting(call)?.rig.flatMap { coming[call]?.getting($0) } ?? [] }

    /// The rig the person is going for, by its code alone.
    public func gettingRig(_ call: String) -> String? { getting(call)?.rig.flatMap { pickedName($0, call) } }

    /// "E60 with Casey · Firehouse", of what the person is going for; nil for nothing. `inFull`: as it is read out.
    public func gettingName(_ call: String, inFull: Bool = false) -> String? {
        guard let getting = getting(call) else { return nil }
        let choice = coming[call]?.rigChoice, mine = answers[call]
        let rig = gettingRig(call).map { RigPage.with($0, sharingRig(call), inFull: inFull) }
        let place = getting.place.flatMap { id in choice?.firehouses.first { $0.id == id }?.name ?? (mine?.firehouse?.id == id ? mine?.firehouse?.name : nil) }
        let words = [rig, place].compactMap(\.self)
        return words.isEmpty ? nil : words.joined(separator: " · ")
    }

    private func pickedName(_ rig: String, _ call: String) -> String? {
        let choice = coming[call]?.rigChoice, mine = answers[call]
        // (one that has left since is no longer in the choice)
        return (choice.map { $0.rigs + $0.others + ($0.sceneRigs ?? []) + $0.sceneOthers })?.first { $0.id == rig }?.name ?? (mine?.rig?.id == rig ? mine?.rig?.name : nil)
    }

    /// The rig this person is on for a call, by its board code, for the notices on its way: the one they picked for this
    /// call, said or still on its way; with none picked, the rig or car they are tied to (`tied`, the hub's `my_rig`).
    /// Nil with neither. `units`: the board, for a pick made before who is coming was read.
    public func rig(for call: String, tied: MyRig?, units: [Rig]) -> String? {
        if !isWithdrawing(call), let picked = getting(call)?.rig {
            return pickedName(picked, call) ?? units.first { $0.id == picked }?.name
        }
        guard let tied else { return nil }
        // (a pick the hub told of is no tie: it counts for its own call, until this phone knows what was said of it)
        if tied.isChoice, tied.call != call || unsent(.call(call)) != nil || answers[call] != nil { return nil }
        return tied.unit
    }

    /// Why the last `send` didn't get it there.
    public private(set) var sendFailure: HubFailure?

    /// What an earlier run kept, without what is too old to go: for whoever looks before `deliver` has run.
    public func readKept() {
        load()
        if dropOld() { phone.tellUnsent() }
    }

    /// What the hub has of the person's own duty: what the others see.
    public var knownDuty: MyDuty? { duty }

    /// On duty by what was said here last, else by what the hub has.
    public func isOnDuty(at now: Date) -> Bool {
        if case .duty(let isOn, _, _) = unsent(.duty) { return isOn }
        return duty?.isOn(at: now) ?? false
    }

    /// On duty already: a new end, or a new place. Only what the person touched is sent, with what still waits here: the
    /// rest may have changed on another of their phones.
    public func stayOnDuty(until: Date) {
        var place: String?
        if case .duty(true, _, let waiting) = unsent(.duty) { place = waiting }
        say(.duty(isOn: true, until: until, place: place))
    }

    public func stayOnDuty(at place: String) {
        var until: Date?
        if case .duty(true, let waiting, _) = unsent(.duty) { until = waiting }
        say(.duty(isOn: true, until: until, place: place))
    }

    /// Whether to offer it: with a bad connection too, when nobody has said yet who is coming.
    public func mayAnswer(_ call: String) -> Bool {
        if SizeUp.isNameless(call) { return false }
        if let list = coming[call] { return list.isOpen }
        guard let failure = comingFailure[call] else { return isServed ?? false }
        return failure != .notServed && isServed != false
    }

    /// A notice this person has still to acknowledge. One on its way stays so until it has arrived.
    public func isNew(_ call: SizeUp) -> Bool {
        guard call.isNotice, call.isOpen, !SizeUp.isNameless(call.id), let person, !call.acknowledged.contains(where: { $0.person == person }) else { return false }
        return unsent(.notice(call.id)) != nil || !outbox.isSaid(.notice(call.id))
    }

    public func say(_ statement: Statement) { say(statement, isUncompared: false) }

    private func say(_ statement: Statement, isUncompared: Bool, isAuto: Bool = false) {
        load()
        if case .acknowledge = statement, outbox.isSaid(statement.subject) { return }
        outbox.say(statement, isUncompared: isUncompared, isAuto: isAuto)
        switch statement {
        case .answer(_, let call, _) where !isAuto: phone.auto(.byHand(call: call))
        case .answer, .withdraw: saidNotByHand()
        case .duty, .acknowledge: break
        }
        isToldLost = false
        save()
        stayAwake()
        tapped.ring()
    }

    /// (the phone goes back into the pocket right after the tap)
    private func stayAwake() {
        phone.stayAwake { [weak self] in
            guard let self else { return }
            // (an acknowledgement still on its way is said on its row, and is no cause for alarm; it is still to be sent)
            if !outbox.changes.isEmpty {
                if outbox.changes.contains(where: { !$0.statement.subject.isNotice }) { phone.tellWaiting() }
                awaitSignal()
            }
            phone.rest()
        }
    }

    private func awaitSignal() {
        guard outbox.watch() else { return }
        save()
        isAwaiting = true
        phone.wake(true)
    }

    /// Something waits to be sent, or that can't be told yet.
    public var mayBeWaiting: Bool {
        load()
        return (!isLoaded && store != nil) || !outbox.changes.isEmpty
    }

    /// iOS woke the app, maybe with no screen: sends what waits, saying nothing unless it can't ever be sent. While
    /// something may still wait, how long from now to try again: as long as it has waited already, 5 minutes to an hour,
    /// so that a hub that is down isn't stormed. Nil: nothing waits.
    @discardableResult
    public func sendWaiting() async -> Duration? {
        load()
        if dropOld() { tellLost() }
        for subject in outbox.changes.map(\.statement.subject) { _ = await send(subject) }
        save()
        // (not while what was kept can't be read: the word that it hasn't gone stands)
        if isLoaded || store == nil, isAllTold { phone.takeBack() }
        guard mayBeWaiting else { return nil }
        let waited = outbox.changes.map { $0.tap.age(at: .now) }.max() ?? 0
        return .seconds(min(max(waited, 300), 3600))
    }

    /// Nothing for the word "your last answer or duty change" to be about.
    private var isAllTold: Bool { outbox.lost.allSatisfy(\.isNotice) && outbox.changes.allSatisfy(\.statement.subject.isNotice) }

    /// Acknowledged on an alert, maybe with no screen up. Not sent: it is kept, and the person is told so.
    public func acknowledgeFromAlert(_ call: String) async {
        say(.acknowledge(call: call))
        if await send(.notice(call)) == .notSent { phone.tellAcknowledgement(.waiting(sendFailure)) }
    }

    /// What is asked of the person on a call's page.
    public enum Ask: Equatable, Sendable { case answers, acknowledge, nothing }

    /// `read`: the call, once it is read. `alertSaysNotice`: the alert it was opened from is a notice's, which is enough
    /// before the hub has said who the person is, or anything else.
    public func asks(_ call: String, read: SizeUp?, alertSaysNotice: Bool) -> Ask {
        if SizeUp.isNameless(call) { return .nothing }
        guard read.map({ $0.isNotice && (person != nil || alertSaysNotice) }) ?? alertSaysNotice else { return .answers }
        if let read, !read.isOpen || read.acknowledged.contains(where: { $0.person == person }) { return .nothing }
        return unsent(.notice(call)) == nil && outbox.isSaid(.notice(call)) ? .nothing : .acknowledge
    }

    public func wasClosed(_ subject: Statement.Subject) -> Bool { outbox.isClosed(subject) }

    /// Drops what is too old to go. True: an answer or duty change among it, which is worth a word.
    private func dropOld() -> Bool {
        let old = outbox.dropOld()
        guard !old.isEmpty else { return false }
        save()
        // (an acknowledgement goes without one, and takes the word that it waits with it)
        if old.contains(where: \.subject.isNotice), !outbox.changes.contains(where: \.statement.subject.isNotice) { phone.tellAcknowledgement(.sent) }
        return old.contains { !$0.subject.isNotice }
    }

    private func tellLost() {
        isToldLost = true
        phone.tellUnsent()
    }

    /// What became of something said from outside the screens, where nothing else would show it.
    public enum Told: Equatable, Sendable { case sent, notSent, refused }

    /// Says it and sends it, and returns once that is known. Not sent: it waits here, as anything said does.
    public func tell(_ statement: Statement) async -> Told {
        say(statement)
        return await send(statement.subject)
    }

    /// Sends what still waits on `subject` now.
    public func send(_ subject: Statement.Subject) async -> Told {
        load()
        sendFailure = nil
        // (twice: once more when this phone's count was behind the hub's)
        for _ in 0..<2 {
            guard let change = outbox.changes.first(where: { $0.statement.subject == subject }) else { break }
            do throws(HubFailure) { try await deliver(change) } catch {
                sendFailure = error
                break
            }
            save()
        }
        // (all gone: no need to stay awake for it, or to say any more that something didn't go)
        if isAllTold { phone.takeBack() }
        if outbox.changes.isEmpty, lost.isEmpty { phone.rest() }
        if lost.contains(subject) { return .refused }
        return unsent(subject) == nil ? .sent : .notSent
    }

    /// The person has seen that it wasn't recorded.
    public func seen(_ subject: Statement.Subject) {
        outbox.seen(subject)
        save()
        if isAllTold { phone.takeBack() }
    }

    /// Signed out: nothing goes on to whoever signs in next.
    public func forget() {
        load()
        forgets += 1
        if !isLoaded, store != nil { isStranger = true }
        phone.tellAcknowledgement(.sent)
        leftUnsent = outbox.changes.contains { !$0.statement.subject.isNotice }
        let hadSomething = !outbox.isEmpty
        outbox.forget()
        save()
        // (also when the kept outbox couldn't be read)
        phone.wake(false)
        isAwaiting = false
        (coming, comingFailure, answers, takenAt) = ([:], [:], [:], [:])
        (roster, rosterFailure, duty, isServed) = (nil, nil, nil, nil)
        isStuck = false
        // (signed out with something still waiting: it is gone, and the person is left with that word)
        // (nothing to forget, as at a later start still signed out: a word left before stays)
        if leftUnsent { if !isToldLost { tellLost() } } else if hadSomething { phone.takeBack() }
        phone.rest()
    }

    // MARK: answering from an alert

    /// An answer tapped on an alert, maybe with no screen up and nothing else of the app running. Returns once the hub has
    /// it, or the person has been told that it doesn't.
    public func answerFromAlert(_ answer: Statement.Answer, call: String) async {
        let subject = Statement.Subject.call(call)
        load()
        // (a new answer replaces the last one whole: said again, "To station" would lose the rig picked in the app)
        if answer == .toStation, let waiting = outbox.changes.first(where: { $0.statement.subject == subject }),
           case .answer(.toStation, _, _) = waiting.statement, waiting.isAuto != true {
            // (tapped now: with the old time, something newer from another device would win over it and nothing be said)
            say(waiting.statement, isUncompared: waiting.isUncompared == true)
        } else {
            // (the tap is kept, and time asked for, before anything is waited for)
            say(.answer(answer, call: call), isUncompared: answer == .toStation && unsent(subject) == nil)
        }
        // (twice at most: the hub may have it sent again under a higher count)
        for _ in 0..<2 {
            guard !Task.isCancelled, let change = outbox.changes.first(where: { $0.statement.subject == subject }) else { break }
            do throws(HubFailure) { try await deliver(change) } catch {
                save()
                if unsent(subject) != nil {
                    // (kept, it goes when the app next runs; not with the sign-in ended, nor when the phone couldn't keep it)
                    let isKept = store == nil || saved == outbox
                    if error == .signInNeeded || error == .accountInactive || !isKept { tellLost() } else { phone.tellWaiting() }
                }
                phone.rest()
                tapped.ring()
                return
            }
            save()
        }
        if isAllTold { phone.takeBack() }
        phone.rest()
    }

    /// The person's answer as the hub has it, if it is this one. Nil too when that can't be told within `patience`.
    private func said(_ answer: Statement.Answer, call: String) async -> Answer? {
        guard let hub else { return nil }
        // (not a task group: that would wait for a request that doesn't give up)
        let heard = Bell()
        var there: Answer?
        let asking = Task {
            there = (try? await hub.coming(to: call))?.mine
            heard.ring()
        }
        _ = await heard.wait(since: Bell.Rings(), upTo: patience, clock: clock)
        asking.cancel()
        return there?.said == answer && there?.isAutomatic == false ? there : nil
    }

    /// Sends what was said until the hub has it. Runs whenever the app does, not only on screen.
    public func deliver() async {
        var failures = 0
        while !Task.isCancelled {
            let heard = tapped.rings
            load()
            if dropOld() { tellLost() }
            var failure: HubFailure?
            for change in outbox.changes {
                // (changed while the one before it was on its way)
                guard outbox.changes.contains(change) else { continue }
                do throws(HubFailure) { try await deliver(change) } catch { failure = error }
                guard !Task.isCancelled else { return }
                save()
            }
            failures = failure == nil ? 0 : failures + 1
            // (once isn't worth a word, unless there is no connection at all)
            isStuck = failure == .unreachable || failures > 1
            if failure == nil {
                if !outbox.changes.isEmpty { continue }          // under a new count, at once
                if isAllTold { phone.takeBack() }
                phone.rest()
            } else if isAllTold, !outbox.changes.isEmpty {
                // (only an acknowledgement still waits, which says so itself)
                phone.takeBack()
            }
            // (after a deploy every phone tries again: not all in the same second)
            let wait = failure == nil ? Duration.seconds(3600) : .seconds(Double(min(2 * failures, 10)) + .random(in: 0...1))
            _ = await tapped.wait(since: heard, upTo: wait)
        }
    }

    /// Once at a time for one change: `deliver` and `send` can both have it in hand.
    private func deliver(_ change: Outbox.Change) async throws(HubFailure) {
        let going = sending[change] ?? Task { () -> HubFailure? in
            defer { sending[change] = nil }
            do throws(HubFailure) { try await put(change) } catch { return error }
            return nil
        }
        sending[change] = going
        let failure = await withTaskCancellationHandler { await going.value } onCancel: { going.cancel() }
        if let failure {
            // (not with the sign-in ended: nothing would go)
            if failure != .signInNeeded, failure != .accountInactive, outbox.changes.contains(change) { awaitSignal() }
            throw failure
        }
    }

    private func put(_ change: Outbox.Change) async throws(HubFailure) {
        guard let hub else { throw .signInNeeded }
        // (here, so that it is compared also when it goes later, after the app was ended)
        if change.isUncompared == true, case .answer(let answer, let call, _) = change.statement {
            let there = await said(answer, call: call)
            // (something said by hand meanwhile wins)
            guard !Task.isCancelled, outbox.changes.contains(change) else { return }
            if let there {
                outbox.withdraw(change)
                answers[call] = there
                save()
                ring(.call(call))
                return
            }
        }
        if change.isAuto == true, case .answer(let answer, let call, _) = change.statement {
            let why = try await whyNot(answer, call: call)
            guard !Task.isCancelled, outbox.changes.contains(change) else { return }
            if let why {
                outbox.withdraw(change)
                drop(why, call: call)
                save()
                ring(.call(call))
                return
            }
        }
        let moment = rigMoment()
        let reply = try await hub.send(change)
        guard !Task.isCancelled else { return }
        if let (rig, asOf) = reply.rig { heardRig(rig, asOf, moment) }
        let subject = change.statement.subject
        takenAt[subject] = .now
        let end = outbox.heard(reply.outcome, of: change, last: reply.last)
        if change.isFinalWhenRefused { report(change, reply, end) }
        else if end == .lost {
            if subject.isNotice {
                if reply.outcome == .closed { phone.tellAcknowledgement(.closed) } else { phone.tellCallNow() }
            } else if reply.outcome == .closed { phone.tellClosed() } else { tellLost() }
        }
        if subject.isNotice, !outbox.changes.contains(where: \.statement.subject.isNotice) { phone.tellAcknowledgement(.sent) }
        switch (reply.standing, subject) {
        case (.answer(let answer), .call(let call)): answers[call] = answer
        case (.duty(let new), .duty): duty = new
        default: break
        }
        ring(subject)
    }

    /// The rules, read fresh each time it goes: it may have waited. Throws when that can't be told.
    private func whyNot(_ answer: Statement.Answer, call: String) async throws(HubFailure) -> AutoAnswer.Refusal? {
        guard let hub else { throw .signInNeeded }
        guard try await hub.takesAutoAnswers() else { return .off }
        let now: SizeUp
        do throws(HubFailure) { now = try await hub.sizeUp(call) } catch {
            if error == .noSuchCall { return .closed }
            throw error
        }
        lines[call] = now.line
        let list = try await hub.coming(to: call)
        return AutoAnswer.refusal(answer, for: now, mine: list.mine)
    }

    private func drop(_ why: AutoAnswer.Refusal, call: String) {
        refused[call] = why
        phone.auto(.dropped(why, call: call, line: lines[call] ?? ""))
    }

    private func report(_ change: Outbox.Change, _ reply: HubClient.Reply, _ end: Outbox.End) {
        guard end != .again else { return }
        // (what stands: nothing when it was taken back, an automation's newer one from another phone, or by hand)
        let over: AutoAnswer.Refusal = if case .answer(let there) = reply.standing {
            there.map { $0.isAutomatic ? .notTaken : .byHand } ?? .undone
        } else { .byHand }
        let why: AutoAnswer.Refusal? = switch reply.outcome {
        case .taken: nil
        case .closed: .closed
        case .notANotice: .notice
        case .notTaken, .countUsed: .notTaken
        case .refused: .off
        case .other: over
        }
        switch change.statement {
        case .answer(let answer, let call, _):
            if let why { drop(why, call: call) }
            else if outbox.unsent(.call(call)) == nil { phone.auto(.sent(answer, call: call, line: lines[call] ?? "")) }
        case .withdraw(let call): phone.auto(why.map { .notUndone($0, call: call) } ?? .undone(call: call))
        case .duty, .acknowledge: break
        }
    }

    // MARK: what the hub says

    /// Someone's answer or duty changed. `call`: nil for duty.
    public func hear(call: String?) { ring(call.map { .call($0) } ?? .duty) }

    /// Listening just began, or ended: look now.
    public func lookAgain() {
        rosterBell.ring()
        for bell in comingBells.values { bell.ring() }
    }

    private func ring(_ subject: Statement.Subject) {
        switch subject {
        case .call(let call): comingBells[call]?.ring()
        case .duty: rosterBell.ring()
        case .notice: break                                        // (the list of calls says it, as it says all of a notice)
        }
    }

    /// Reads who is coming to a call until cancelled.
    public func follow(_ call: String) async {
        let bell = comingBells[call] ?? Bell()
        comingBells[call] = bell
        await read(.call(call), on: bell, every: .seconds(5)) { hub throws(HubFailure) in
            let asked = ContinuousClock.now, list = try await hub.coming(to: call)
            guard !Task.isCancelled else { return true }
            (coming[call], isServed) = (list, true)
            guard isSettled(.call(call), asked) else { return false }
            answers[call] = list.mine
            if outbox.saw(list, for: call) { tapped.ring() }
            return true
        } failed: { failure in
            comingFailure[call] = failure
            if failure == .notServed { coming[call] = nil }
        }
    }

    /// Reads who is on duty until cancelled.
    public func followRoster() async {
        var isPersonKnown = await readPerson()
        await read(.duty, on: rosterBell, every: .seconds(15)) { hub throws(HubFailure) in
            if !isPersonKnown { isPersonKnown = await readPerson() }
            let asked = ContinuousClock.now, new = try await hub.roster()
            guard !Task.isCancelled else { return true }
            (roster, isServed) = (new, true)
            guard isSettled(.duty, asked) else { return false }
            duty = new.mine
            if outbox.saw(new) { tapped.ring() }
            return true
        } failed: { failure in
            rosterFailure = failure
            if failure == .notServed { (roster, isServed) = (nil, false) }
        }
    }

    /// Whether the hub has said.
    @discardableResult
    private func readPerson() async -> Bool {
        guard let hub else { return false }
        load()
        let before = forgets
        do throws(HubFailure) {
            let id = try await hub.person()
            guard !Task.isCancelled, before == forgets else { return false }
            outbox.person = id
            save()
            return true
        } catch { return false }
    }

    /// `one` returns whether the answer can be relied on for the person's own.
    private func read(_ subject: Statement.Subject, on bell: Bell, every interval: Duration, _ one: (any CrewHub) async throws(HubFailure) -> Bool, failed: (HubFailure?) -> Void) async {
        while !Task.isCancelled {
            let heard = bell.rings, start = ContinuousClock.now
            var wait = interval
            do throws(HubFailure) {
                guard let hub else { throw .signInNeeded }
                if try await !one(hub) { wait = settling }
                guard !Task.isCancelled else { return }
                failed(nil)
                save()
            } catch {
                guard !Task.isCancelled else { return }
                failed(error)
                if error == .notServed { wait = .seconds(60) }
            }
            // (every phone hears it at the same moment: they don't all ask in the same instant)
            if await bell.wait(since: heard, upTo: wait) != .nothing { try? await Task.sleep(for: spacing * Double.random(in: 0...0.3)) }
            try? await Task.sleep(until: start.advanced(by: spacing), clock: .continuous)
        }
    }

    private func isSettled(_ subject: Statement.Subject, _ asked: ContinuousClock.Instant) -> Bool {
        takenAt[subject].map { $0.advanced(by: settling) <= asked } ?? true
    }

    // MARK: keeping it

    private func load() {
        guard !isLoaded, let store else { return }
        do {
            let kept = try store.read()
            isLoaded = true
            if var kept, isStranger {
                kept.person = nil
                outbox = outbox == Outbox() ? kept : kept.adding(outbox)
            } else if let kept { outbox = outbox == Outbox() ? kept : kept.adding(outbox) }
        } catch {}                                               // (not unlocked yet: later)
    }

    private func save() {
        // (only when the kept outbox is known: before the phone's first unlock something may well wait in it)
        if isLoaded || store == nil, outbox.changes.isEmpty, isAwaiting != false {
            isAwaiting = false
            phone.wake(false)
        }
        guard isLoaded, outbox != saved, let store else { return }
        if (try? store.write(outbox)) != nil { saved = outbox }
    }
}

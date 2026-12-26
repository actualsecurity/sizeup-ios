import Foundation
import Observation

/// What `IncomingButton` needs of the hub.
public protocol IncomingHub: Sendable {
    func incoming() async throws(HubFailure) -> IncomingList
    func press(key: String, age: TimeInterval, isAnotherCall: Bool, details: CallDetails?) async throws(HubFailure) -> PressAnswer
    func describePress(key: String, details: CallDetails) async throws(HubFailure) -> DetailsAnswer
    func cancelPress(key: String) async throws(HubFailure) -> CancelAnswer
}

extension HubClient: IncomingHub {}

/// A press, or its cancel, that the hub hasn't answered yet. Kept until it has.
public struct PendingPress: Codable, Equatable, Sendable {
    let key: String
    let tap: Tap
    let isAnotherCall: Bool
    var isCancel = false
    /// (optional: one kept by an older version has none)
    var details: CallDetails?
}

public protocol PressStore: Sendable {
    func read() throws -> PendingPress?
    func write(_ press: PendingPress?) throws
}

public struct KeychainPress: PressStore {
    private struct Kept: Codable { var press: PendingPress? }
    private let keychain: Keychain
    public init(service: String) { keychain = Keychain(service: service, account: "incoming-page") }
    public func read() throws -> PendingPress? {
        let kept: Kept? = try keychain.value()
        return kept?.press
    }
    public func write(_ press: PendingPress?) throws { try keychain.set(Kept(press: press)) }
}

/// The incoming-page button: what this person pressed and what the hub says became of it.
///
/// Nothing is called sent until the hub says so, and one press has one key however often it is sent.
@Observable @MainActor
public final class IncomingButton {
    public enum Word: Equatable, Sendable {
        case sending
        /// No answer in time: it may not have been sent.
        case noAnswer
        case canceling
        case sent(PreAlert)
        /// Someone's is open already: nothing new went out.
        case alreadySent(PreAlert)
        case callIsIn(PreAlert)
        case canceled
        /// Theirs is withdrawn; the warning stays because the station phone rang.
        case withdrawn
        case dismissed, noCall
        case notSent(NotSent)
        /// The hub doesn't take the cancel: what was sent may still stand.
        case notCanceled
    }
    public enum NotSent: Equatable, Sendable { case tooLate, justCanceled, notAllowed, unavailable }

    /// What only the app can do, as `Crew.Phone` does for answers.
    @MainActor public struct Phone {
        /// Asks iOS to let the app go on for a moment after it leaves the screen; the closure is called when that is over.
        var stayAwake: @MainActor (@escaping @MainActor () -> Void) -> Void
        var rest: @MainActor () -> Void
        /// Tells the person, when the app isn't on screen, that a press may not have gone out, or that a cancel isn't through;
        /// and takes either back.
        var tellUnsent: @MainActor () -> Void
        var tellUncanceled: @MainActor () -> Void
        var takeBack: @MainActor () -> Void

        public init(stayAwake: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void, rest: @escaping @MainActor () -> Void,
                    tellUnsent: @escaping @MainActor () -> Void, tellUncanceled: @escaping @MainActor () -> Void,
                    takeBack: @escaping @MainActor () -> Void) {
            (self.stayAwake, self.rest, self.tellUnsent, self.tellUncanceled, self.takeBack) = (stayAwake, rest, tellUnsent, tellUncanceled, takeBack)
        }

        static let none = Phone(stayAwake: { _ in }, rest: {}, tellUnsent: {}, tellUncanceled: {}, takeBack: {})
    }

    /// Nil until read, and when this isn't offered.
    public private(set) var list: IncomingList?
    /// A press raises nothing until then.
    public private(set) var waitUntil: Date?

    public enum Saving: Sendable { case idle, saving, failed }
    /// How the last change to what this person said of their warning is going.
    public private(set) var saving = Saving.idle

    private var pending: PendingPress?
    private var isLate = false
    /// How the last press or cancel ended, until the person puts it away.
    private var ended: Ended?
    private struct Ended {
        let word: Word
        let pageID: String?
        let at = Date.now
        /// A list has had its page. Until one has, the list may only be behind.
        var isListed = false
        /// The person was told it may not have gone out to phones.
        var isToldUnsent = false
    }
    @ObservationIgnored private var endings = 0
    /// Canceled from this phone: the bar said so.
    private var canceledHere: Set<String> = []

    @ObservationIgnored private let hub: (any IncomingHub)?
    @ObservationIgnored private let store: (any PressStore)?
    @ObservationIgnored private let phone: Phone
    /// What iOS was last asked for time for.
    @ObservationIgnored private var held: PendingPress?
    /// How long it goes on trying before it says there is no answer, and how old a press the hub still takes.
    @ObservationIgnored private let patience: TimeInterval
    @ObservationIgnored private let tooOld: TimeInterval
    @ObservationIgnored private let retry: TimeInterval
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private let tapped = Bell()
    @ObservationIgnored private let changed = Bell()

    public convenience init(hub: (any IncomingHub)?, store: (any PressStore)?, phone: Phone) {
        self.init(hub: hub, store: store, phone: phone, patience: 30, tooOld: 60, retry: 3)
    }

    init(hub: (any IncomingHub)?, store: (any PressStore)?, phone: Phone? = nil, patience: TimeInterval, tooOld: TimeInterval, retry: TimeInterval) {
        (self.hub, self.store, self.phone) = (hub, store, phone ?? .none)
        (self.patience, self.tooOld, self.retry) = (patience, tooOld, retry)
    }

    /// Whether to show the button.
    public var canSend: Bool { list?.canSend ?? false }

    /// What a sender may say it is. Empty where the hub takes no details.
    public var types: [CallType] { list?.types ?? [] }

    /// A warning by the hub's number for it, while the hub still lists it.
    public func page(_ id: String) -> PreAlert? { list?.items.first { $0.id == id } }

    /// This person's own open warning, also one sent from another of their phones.
    public var mine: PreAlert? { list?.items.first(where: \.isMineAndOpen) }

    /// An open warning someone else sent with the button.
    public var others: PreAlert? { list?.items.first { $0.status == .open && $0.by != nil && $0.myKey == nil } }

    /// The station phone is ringing and nobody has pressed.
    public var isPhoneRinging: Bool { list?.items.contains { $0.status == .open && $0.phoneRang && $0.by == nil } ?? false }

    public var word: Word? {
        if let pending { return pending.isCancel ? .canceling : isLate ? .noAnswer : .sending }
        guard let ended else { return mine.map { .sent($0) } }
        // What became of that warning since.
        guard let id = ended.pageID, let page = list?.items.first(where: { $0.id == id }) else { return ended.word }
        switch (ended.word, page.status) {
        case (.sent, .open): return page.isMineAndOpen ? .sent(page) : .withdrawn
        case (.alreadySent, .open): return .alreadySent(page)
        case (.sent, .callIsIn), (.alreadySent, .callIsIn), (.withdrawn, .callIsIn): return .callIsIn(page)
        case (.sent, .canceled), (.alreadySent, .canceled), (.withdrawn, .canceled): return .canceled
        case (.sent, .dismissed), (.alreadySent, .dismissed), (.withdrawn, .dismissed): return .dismissed
        case (.sent, .noCall), (.alreadySent, .noCall), (.withdrawn, .noCall): return .noCall
        default: return ended.word
        }
    }

    /// The warnings the sender's own bar stands for: not shown a second time, as anyone's. One that stays open for the
    /// station phone after theirs is withdrawn is not among them.
    public var shownInBar: Set<String> {
        var ids = canceledHere
        switch word {
        case .sent(let page): ids.insert(page.id)
        case .canceling: if let id = mine?.id { ids.insert(id) }
        default: break
        }
        return ids
    }

    /// Whether one tap cancels something.
    public var canCancel: Bool {
        if let pending { return !pending.isCancel }
        if case .sent = word { return true }
        return false
    }

    /// A press or a cancel the hub hasn't answered.
    public var isUnanswered: Bool { pending != nil }

    /// One press. Nothing while one is still unanswered.
    public func press(isAnotherCall: Bool, details: CallDetails = CallDetails(), at tap: Tap = .now) {
        load()
        guard pending == nil else { return }
        keep(PendingPress(key: UUID().uuidString.lowercased(), tap: tap, isAnotherCall: isAnotherCall,
                          details: types.isEmpty || details.tidy.isEmpty ? nil : details.tidy))
        (ended, isLate, saving) = (nil, false, .idle)
        phone.takeBack()
        hold()
        tapped.ring()
    }

    /// Asks for the time until the pending press or cancel is answered: the phone goes back into the pocket right after the tap.
    private func hold() {
        guard let pending, held != pending else { return }
        held = pending
        phone.stayAwake { [weak self] in
            guard let self else { return }
            held = nil                                       // (asked for again when the app next runs)
            if let pending = self.pending { pending.isCancel ? phone.tellUncanceled() : phone.tellUnsent() }
            phone.rest()
        }
    }

    public func cancel() {
        load()
        if var press = pending {
            press.isCancel = true
            keep(press)
        // (the page the words on screen are about: a list that is behind may still have only an earlier one)
        } else if let key = sentKey {
            keep(PendingPress(key: key, tap: .now, isAnotherCall: false, isCancel: true))
        } else { return }
        (ended, isLate) = (nil, false)
        hold()
        tapped.ring()
    }

    /// Says, or changes, what this person's open warning may be. -> what the hub has now; nil when it didn't take it.
    public func describe(_ details: CallDetails) async -> CallDetails? {
        guard let hub, let key = sentKey, saving != .saving else { return nil }
        saving = .saving
        let said: DetailsAnswer?
        do throws(HubFailure) { said = try await hub.describePress(key: key, details: details.tidy) } catch { said = nil }
        // (canceled, or another sent, meanwhile: this is no longer on screen)
        guard sentKey == key else { saving = .idle; return nil }
        switch said?.result {
        case .saved, .over: saving = .idle
        case .notSaved, nil: saving = .failed
        }
        await read()
        return said?.result == .saved ? said?.page?.details : nil
    }

    private var sentKey: String? { if case .sent(let page) = word { page.myKey } else { nil } }

    /// The person has read how it ended.
    public func seen() {
        ended = nil
        phone.takeBack()
    }

    public func forget() {
        load()
        keep(nil)
        (list, ended, waitUntil, isLate, held, canceledHere, saving) = (nil, nil, nil, false, nil, [], .idle)
        phone.takeBack()
        phone.rest()
    }

    /// Sends what was pressed until the hub answers. Runs whenever the app does.
    public func deliver() async {
        load()
        while !Task.isCancelled {
            let heard = tapped.rings
            guard let press = pending else {
                _ = await tapped.wait(since: heard, upTo: .seconds(3600))
                continue
            }
            // (also one kept from before the app was ended)
            hold()
            let age = press.tap.age(at: .now)
            if !press.isCancel, age > patience {
                late()
                // (asked again only once the hub takes it no more: it says what happened, and raises nothing new)
                if age <= tooOld {
                    _ = await tapped.wait(since: heard, upTo: .seconds(tooOld - age + 0.5))
                    continue
                }
            }
            // (a request can hang: the word that there is no answer doesn't wait for it)
            let timer = press.isCancel || age > patience ? nil : Task {
                try? await Task.sleep(for: .seconds(patience - age))
                if !Task.isCancelled, pending?.key == press.key { late() }
            }
            let isAnswered = await send(press)
            timer?.cancel()
            if !isAnswered, !Task.isCancelled {
                _ = await tapped.wait(since: heard, upTo: .seconds(press.isCancel ? retry : min(retry, max(0.05, patience - press.tap.age(at: .now) + 0.05))))
            }
        }
    }

    /// No answer in time.
    private func late() {
        guard !isLate, pending?.isCancel == false else { return }
        isLate = true
        phone.tellUnsent()
    }

    /// Whether that was the end of it.
    private func send(_ press: PendingPress) async -> Bool {
        do throws(HubFailure) {
            guard let hub else { throw .signInNeeded }
            if press.isCancel {
                let said = try await hub.cancelPress(key: press.key)
                guard pending == press else { return true }
                finish(word(for: said), said.page, of: press)
            } else {
                let said = try await hub.press(key: press.key, age: press.tap.age(at: .now), isAnotherCall: press.isAnotherCall, details: press.details)
                // (canceled meanwhile: that goes next)
                guard pending == press else { return true }
                if case .coolingDown(let time) = said.result, time > 0 { waitUntil = .now.addingTimeInterval(time) }
                finish(word(for: said), said.page, of: press)
            }
            await read()
            return true
        } catch {
            guard pending == press else { return true }
            switch error {
            case .notAllowed where !press.isCancel: finish(.notSent(.notAllowed), nil, of: press)
            case .notServed: finish(press.isCancel ? .notCanceled : .notSent(.unavailable), nil, of: press)
            default: return false
            }
            await read()
            return true
        }
    }

    private func word(for said: PressAnswer) -> Word {
        if let page = said.page, page.status == .callIsIn { return .callIsIn(page) }
        switch said.result {
        case .raised:
            guard let page = said.page else { return .notSent(.unavailable) }
            // (a late answer about a warning that is over already)
            return switch page.status {
            case .open: page.by == nil ? .canceled : .sent(page)
            case .canceled: .canceled
            case .dismissed: .dismissed
            case .noCall, .callIsIn: .noCall
            }
        case .alreadyRaised: return said.page.map { $0.myKey == nil ? .alreadySent($0) : .sent($0) } ?? .notSent(.unavailable)
        // (also with no time left to wait: nothing went out)
        case .coolingDown: return .notSent(.justCanceled)
        case .tooLate: return .notSent(.tooLate)
        case .refused: return .notSent(.unavailable)
        }
    }

    private func word(for said: CancelAnswer) -> Word {
        switch said.result {
        case .canceled, .neverSent: .canceled
        case .withdrawn: .withdrawn
        case .alreadyOver:
            switch said.page?.status {
            case .callIsIn: .callIsIn(said.page!)
            case .dismissed: .dismissed
            case .noCall: .noCall
            default: .canceled
            }
        }
    }

    private func finish(_ word: Word, _ page: PreAlert?, of press: PendingPress) {
        keep(nil)
        isLate = false
        endings += 1
        ended = Ended(word: word, pageID: page?.id)
        if word == .canceled, let id = page?.id { canceledHere.insert(id) }
        let isUnsent = switch word {
        case .notSent: true
        case .sent(let page): page.phones == .notSent
        default: false
        }
        if word == .notCanceled { phone.tellUncanceled() }
        else if isUnsent, !press.isCancel {
            ended?.isToldUnsent = true
            phone.tellUnsent()
        } else { phone.takeBack() }
        held = nil
        phone.rest()
    }

    /// A warning is open, as last heard.
    public var isWarned: Bool { list?.items.contains { $0.status == .open } ?? false }

    /// How soon the list is read again: soon for who may send, and for everyone while a warning is open.
    var pause: Duration { .seconds(canSend || mine != nil || ended != nil || isWarned ? 5 : 60) }

    // MARK: reading

    /// Something changed at the hub.
    public func lookAgain() { changed.ring() }

    /// News that reaches every phone at the same moment (the stream's, an alert): all but the sender's wait a moment of their
    /// own before asking, so that they don't all ask in the same instant.
    var spread: Duration { mine != nil || isUnanswered ? .zero : .milliseconds(.random(in: 0...500)) }

    public func hearNews() {
        let wait = spread
        if wait == .zero { return lookAgain() }
        Task {
            try? await Task.sleep(for: wait)
            lookAgain()
        }
    }

    /// Reads until cancelled: often for someone who may send or while a warning is open, else now and then.
    public func follow() async {
        while !Task.isCancelled {
            let heard = changed.rings
            await read()
            _ = await changed.wait(since: heard, upTo: pause)
        }
    }

    public func read() async {
        do throws(HubFailure) {
            guard let hub else { throw .signInNeeded }
            let before = endings
            let read = try await hub.incoming()
            guard !Task.isCancelled else { return }
            list = read
            // Open ones are always listed, so one that is gone ended long ago: nothing is claimed of it any more.
            if let id = ended?.pageID, read.items.contains(where: { $0.id == id }) {
                ended?.isListed = true
            } else if before == endings, let ended, ended.pageID != nil, ended.isListed || Date.now.timeIntervalSince(ended.at) > 60 {
                switch ended.word {
                case .sent, .alreadySent, .withdrawn: self.ended = nil
                default: break
                }
            }
            // Said to be not sent, and the hub says since that it was: what the person was told is taken back.
            if pending == nil, ended?.isToldUnsent == true, case .sent? = read.items.first(where: { $0.id == ended?.pageID })?.phones {
                ended?.isToldUnsent = false
                phone.takeBack()
            }
            // Listed under the key of a press that has had no answer: it did get there.
            if let press = pending, !press.isCancel, let page = read.items.first(where: { $0.myKey == press.key }) {
                finish(word(for: PressAnswer(result: .raised, page: page)), page, of: press)
                ended?.isListed = true
                tapped.ring()
            }
            waitUntil = read.wait > 0 ? .now.addingTimeInterval(read.wait) : nil
        } catch {
            // (else what was known stays: a lost connection takes no button away)
            if error == .notServed { list = nil }
        }
    }

    // MARK: kept

    private func load() {
        guard !isLoaded, let store else { return }
        // (throws while the phone hasn't been unlocked: asked again next time)
        do {
            let kept = try store.read()
            isLoaded = true
            if pending == nil { pending = kept }
        } catch {}
    }

    private func keep(_ press: PendingPress?) {
        pending = press
        try? store?.write(press)
    }
}

import Foundation
import Observation
import SizeUpKit

/// What the hub last said, kept fresh while the app is on screen.
///
/// A failed refresh never empties the screen: what is known stays, and says how old it is.
@Observable @MainActor
final class LiveHub {
    private(set) var calls: [SizeUp] = []
    private(set) var alarms: [Alarm] = []
    private(set) var units: [Rig] = []
    private(set) var myRig: MyRig?
    private(set) var rigSharing: RigConsent?
    private(set) var people: [RigPerson] = []
    private(set) var dispatching: Dispatching?
    /// Where the units are, while a map that shows them is on screen.
    private(set) var places: [RigPlace] = []
    private var placesMark: String?
    private var placesReadAt: Date?
    private(set) var opened: [SizeUp.ID: SizeUp] = [:]
    /// What was heard or seen and may become a call. Kept while the hub doesn't say: it has its own age.
    private var heardBook = HeardBook()
    var heardAlerts: HeardAlerts { heardBook.list }
    /// Those opened, in full; one that can't be read stays as it was, until the hub says it is gone.
    var heardDetails: [HeardAlert.ID: HeardDetail] { heardBook.details }
    var heardReadAt: [HeardAlert.ID: Date] { heardBook.readAt }
    var heardFailure: [HeardAlert.ID: HubFailure] { heardBook.failures }
    private var heardBells: [HeardAlert.ID: Bell] = [:]
    /// What the hub knows around a call; none until it has answered. A failed read never replaces a good one.
    private(set) var surroundings: [SizeUp.ID: Around] = [:]
    /// The hub's clock when it last answered with the list; nil until it has.
    private(set) var boardAsOf: Date?
    /// The same by the phone's clock.
    private(set) var boardReadAt: Date?
    /// When that reading was asked for, by the phone's clock: nothing that happened since need be in it.
    private(set) var boardAskedAt: Date?
    /// What the phone's share of a rig knew as that reading was asked for, and who says so.
    private(set) var boardRigMoment: RigShare.Moment?
    /// The last list's word of the rig couldn't be read: `myRig` is the one before, and nothing new to tell of it.
    @ObservationIgnored private(set) var isMyRigUnread = false
    @ObservationIgnored var rigMoment: @MainActor () -> RigShare.Moment? = { nil }
    /// Why the list and the alarms, or one call, couldn't be read last time. Apart: one can work while the other doesn't.
    private(set) var boardFailure: HubFailure?
    private(set) var callFailure: [SizeUp.ID: HubFailure] = [:]

    struct Around {
        let around: Surroundings
        /// Where the call was when it was read.
        let place: CallPlace?
        /// The hydrants couldn't be read since `around.waterAsOf`.
        var isWaterOld: Bool
    }

    private let client: HubClient?
    /// The copies of site documents: kept only for calls that are open and on this phone.
    let documents: DocumentStore
    private let crew: Crew
    private let incoming: IncomingButton
    private let boardBell = Bell()
    /// Rings when who there is for the rigs changed.
    private let manningBell = Bell()
    /// The units as last read alone, with the hub's mark of them.
    private var unitList: UnitList?
    /// One for each call opened: two screens may show the same one.
    private var callBells: [SizeUp.ID: Bell] = [:]
    /// Rings for what can't wait out a back-off.
    private let pressing = Bell()
    private var pressingNews = PressingNews()
    /// The calls on screen now.
    private var looking: [SizeUp.ID: Int] = [:]
    /// The hub tells this phone at once when something changes.
    private(set) var isListening = false
    /// Places can be looked up with no call.
    private(set) var canLookUp = false
    private var hubIsAhead: TimeInterval = 0

    /// Who is in the area.
    let inArea: InArea

    init(client: HubClient?, crew: Crew, incoming: IncomingButton) {
        (self.client, self.crew, self.incoming) = (client, crew, incoming)
        documents = DocumentStore(client: client)
        inArea = InArea(hub: client)
    }

    /// The emergencies that stand and are not yet acknowledged.
    var urgent: Set<Alarm.ID> { Set(alarms.filter { $0.isUrgent && $0.stage == .raised }.map(\.id)) }

    /// The full call, or what the list already knew while it loads.
    func call(_ id: SizeUp.ID) -> SizeUp? { opened[id] ?? calls.first { $0.id == id } }

    /// The call as the list has it: `call` prefers the full one, which is as old as its last visit.
    func listed(_ id: SizeUp.ID) -> SizeUp? { calls.first { $0.id == id } ?? opened[id] }

    /// Nothing has come in for a while, though no read has failed yet: the app was just brought back, or the network is slow.
    func isBoardOld(at time: Date) -> Bool { boardReadAt.map { time.timeIntervalSince($0) > 15 } ?? false }

    /// The same for a call opened earlier: it shows its last visit until it is read again.
    func isCallOld(_ id: SizeUp.ID, at time: Date) -> Bool { opened[id].map { now(time).timeIntervalSince($0.asOf) > 15 } ?? false }

    /// Now by the hub's clock: how long a call has run must not depend on the phone's.
    func now(_ phone: Date = .now) -> Date { phone.addingTimeInterval(hubIsAhead) }

    /// As it was said last, in the list or on its own; nil before either has been read.
    func heardAlert(_ id: HeardAlert.ID) -> HeardAlert? { heardBook.alert(id) }

    /// Not there any more, or not for this person.
    func isHeardGone(_ id: HeardAlert.ID) -> Bool { heardBook.isGone(id) }

    /// Which one an alert is about. Before the list or the hub has said so, it is asked for as the alert goes by.
    func heardID(for alert: PushAlert.ID) -> HeardAlert.ID { heardBook.id(for: alert) }

    /// The one that says the same as this alarm, and more.
    /// Whether any call it is on has its status as worked out, not said.
    func isUnconfirmed(_ unit: Rig) -> Bool {
        unit.callIDs.contains { listed($0)?.units.contains { $0.id == unit.id && $0.isUnconfirmed } ?? false }
    }

    func heardAlert(of alarm: Alarm) -> HeardAlert? { heardAlerts.items.first { $0.alarmID == alarm.id } }

    /// Signed out: everything goes.
    func forget() {
        (calls, alarms, units, myRig) = ([], [], [], nil)
        (rigSharing, people) = (nil, [])
        (dispatching, unitList) = (nil, nil)
        (places, placesMark, placesReadAt) = ([], nil, nil)
        (opened, surroundings, callFailure) = ([:], [:], [:])
        heardBook = HeardBook()
        (boardAsOf, boardReadAt, boardAskedAt, boardFailure) = (nil, nil, nil, nil)
        pressingNews = PressingNews()
        canLookUp = false
        inArea.forget()
        Task { [documents] in await documents.wipe() }
    }

    /// Asks now and then whether places can be looked up, until cancelled. A failed ask changes nothing.
    func followLookUp() async {
        while !Task.isCancelled {
            var wait = 300
            do throws(HubFailure) {
                if let client {
                    let can = try await client.servesLookUp()
                    if !Task.isCancelled { canLookUp = can }
                }
            } catch { wait = 30 }
            try? await Task.sleep(for: .seconds(wait))
        }
    }

    func places(_ text: String) async throws(HubFailure) -> FoundPlaces {
        guard let client else { throw .signInNeeded }
        return try await client.places(text)
    }

    /// The calls closed in the last day.
    func closedCalls() async throws(HubFailure) -> [ClosedCall] {
        guard let client else { throw .signInNeeded }
        return try await client.closedCalls()
    }

    func placeSizeUp(_ id: String) async throws(HubFailure) -> PlaceAnswer {
        guard let client else { throw .signInNeeded }
        return try await client.placeSizeUp(id)
    }

    /// Reads the calls and alarms every few seconds until cancelled, whatever is on screen: a mayday waits for nothing else.
    func followBoard() async {
        var heard = boardBell.rings
        await keepReading(pressing: pressing, isUnderAlarm: isUnderAlarm) {
            heard = boardBell.rings
            return await readBoard()
        } usually: {
            await news(on: boardBell, since: heard, isGood: boardFailure == nil)
        }
    }

    /// Reads the units alone as soon as who there is for them changed, until cancelled: only while they are on screen.
    /// Otherwise the next reading of the board has it.
    func followManning() async {
        var heard = manningBell.rings
        while !Task.isCancelled {
            guard await manningBell.wait(since: heard, upTo: .seconds(600)) != .nothing else { continue }
            heard = manningBell.rings
            await readUnits()
        }
    }

    /// (a failure isn't said: the board is read every few seconds, and says it)
    private func readUnits() async {
        do throws(HubFailure) {
            guard let client else { return }
            let read = try await client.units(since: unitList?.mark)
            guard !Task.isCancelled else { return }
            if let read { unitList = read }
            // (nothing new: the units are as they were at that mark, whatever the board had since)
            guard let list = unitList, read == nil || list.asOf >= boardAsOf ?? .distantPast else { return }
            units = list.units
        } catch {}
    }

    /// Who was there minutes ago says nothing of now.
    private func dropOldManning() {
        guard let read = boardReadAt, Date.now.timeIntervalSince(read) > 300, units.contains(where: { $0.manning != nil }) else { return }
        for index in units.indices { units[index].manning = nil }
    }

    /// Until something changed, or for a few seconds. The app looks now and then also while the hub tells: a line can be
    /// dead for a while before anyone notices.
    private func news(on bell: Bell, since heard: Bell.Rings, isGood: Bool) async {
        let answer = await bell.wait(since: heard, upTo: isListening && isGood ? Self.idle : .seconds(3))
        // (every phone hears it at the same moment: they don't all ask in the same instant, and least of all for what can wait)
        switch answer {
        case .nothing: break
        case .urgent: try? await Task.sleep(for: .milliseconds(.random(in: 0...200)))
        case .news: try? await Task.sleep(for: .milliseconds(.random(in: 0...800)))
        }
    }

    private static let idle: Duration = {
        #if DEBUG
        // `SIZEUP_IDLE`: for the tests, so that only what the hub tells can be on time.
        if let seconds = ProcessInfo.processInfo.environment["SIZEUP_IDLE"].flatMap(Double.init) { return .seconds(seconds) }
        #endif
        return .seconds(5)
    }()

    /// Listens for changes until cancelled. Without it nothing is lost, only later.
    func listen() async {
        guard let client else { return }
        var failures = 0
        while !Task.isCancelled {
            var isServed = true
            do {
                for try await news in client.news() {
                    failures = 0
                    hear(news)
                }
            } catch { isServed = error as? HubFailure != .notServed }
            if isListening {
                // (whoever waits thinks the hub will tell: they look now, and go on as without it)
                isListening = false
                ringAll()
                crew.lookAgain()
                incoming.lookAgain()
            }
            failures += 1
            // (after a deploy every phone comes back at once: not all in the same second)
            let wait = isServed ? Double(min(failures * failures, 30)) : 60
            try? await Task.sleep(for: .seconds(wait + .random(in: 0...5)))
        }
    }

    private func isUnderAlarm() -> Bool { Alarm.isOpen(alarms, on: looking.keys) }

    private func hear(_ news: News) {
        if pressingNews.isPressing(news, listed: calls.map(\.id)) { pressing.ring() }
        switch news {
        case .listening:
            isListening = true
            ringAll()
            crew.lookAgain()
            incoming.lookAgain()
            inArea.hear()
        case .manning: manningBell.ring()
        case .area: inArea.hear()
        case .changed("incoming_page", _): incoming.hearNews()
        case .changed("incident", let id):
            boardBell.ring(isUrgent: true)
            callBells[id]?.ring(isUrgent: true)
        case .changed("alarm", _): boardBell.ring(isUrgent: true)
        case .changed("dispatching", _): boardBell.ring(isUrgent: true)
        // (it is in the list, which then wakes the screen that shows it)
        // (only the list says which: the id may be no one's, as when who may see them changed)
        case .changed("prealert", _): boardBell.ring(isUrgent: true)
        // (sixty people answer within a minute: nobody reads a whole call again for that)
        case .changed("responders", let call): crew.hear(call: call)
        case .changed("duty", _): crew.hear(call: nil)
        case .changed: ringAll()
        case .quiet, .closing: break
        }
    }

    private func ringAll() {
        boardBell.ring()
        for bell in callBells.values { bell.ring() }
    }

    /// Reads one call in full every few seconds until cancelled.
    func follow(_ id: SizeUp.ID) async {
        let bell = callBells[id] ?? Bell()
        callBells[id] = bell
        looking[id, default: 0] += 1
        defer {
            looking[id, default: 1] -= 1
            if looking[id] == 0 { looking[id] = nil }
        }
        var heard = bell.rings
        await keepReading(pressing: pressing, isUnderAlarm: isUnderAlarm) {
            heard = bell.rings
            return await readCall(id)
        } usually: {
            await news(on: bell, since: heard, isGood: callFailure[id] == nil)
        }
    }

    /// Reads one that was heard until cancelled: every few seconds while its radio may go on, since nothing tells of
    /// that, and after it only when something of it changed in the list.
    func follow(heard id: HeardAlert.ID) async {
        let bell = heardBells[id] ?? Bell()
        heardBells[id] = bell
        var rung = bell.rings
        await keepReading {
            rung = bell.rings
            return await read(heard: id)
        } usually: {
            // (a hub without them, or without this one: looked for now and then)
            let isMissing = heardFailure[id] != nil, isOver = !isMissing && heardDetails[id]?.isRadioOpen == false
            var answer = Bell.Answer.nothing
            repeat { answer = await bell.wait(since: rung, upTo: isMissing ? .seconds(30) : .seconds(5)) } while isOver && answer == .nothing && !Task.isCancelled
            // (every phone hears of a change at the same moment)
            if answer != .nothing { try? await Task.sleep(for: .milliseconds(.random(in: 0...800))) }
        }
    }

    private func read(heard id: HeardAlert.ID) async -> HubFailure? {
        do throws(HubFailure) {
            guard let client else { throw .signInNeeded }
            let read = try await client.heardAlert(id, since: heardBook.mark(of: id))
            guard !Task.isCancelled else { return nil }
            // (asked for by its alarm's or its twin's id, it answers with its own, and is read by that from then on)
            heardBook.take(read, for: id, at: now())
            return nil
        } catch {
            if !Task.isCancelled { heardBook.fail(error, for: id) }
            return error
        }
    }

    /// Reads what is around a call until cancelled: soon again while a part can't be read, else now and then, for
    /// a hydrant put out of service since.
    func followSurroundings(_ id: SizeUp.ID, at place: CallPlace?) async {
        if let known = surroundings[id] {
            // The call was moved: what was around the old place is wrong here, not just old.
            if known.place != place { surroundings[id] = nil }
            else if let read = known.around.waterAsOf, now().timeIntervalSince(read) > 90 { surroundings[id]?.isWaterOld = true }
        }
        var isWhole = false, pace = SurroundingsPace()
        await keepReading(pressing: pressing, isUnderAlarm: isUnderAlarm) {
            let read = await readSurroundings(id, at: place)
            isWhole = read.isWhole
            return read.failure
        } usually: {
            try? await Task.sleep(for: pace.pause(isWhole: isWhole, outside: surroundings[id]?.around.outside))
        }
    }

    /// Reads where the units are until cancelled: only while a map of them is on screen, since nothing tells of a move.
    func followRigs() async {
        while !Task.isCancelled {
            var wait = 5.0
            do throws(HubFailure) {
                guard let client else { return }
                let read = try await client.rigs(since: placesMark)
                guard !Task.isCancelled else { return }
                if let read { (places, people, placesMark) = (read.places, read.people, read.mark) }
                placesReadAt = .now
            } catch {
                // (a hub without them: ask now and then, for the day it has them)
                if error == .notServed { wait = 60; (places, people, placesMark) = ([], [], nil) }
                // (too old to show: a rig is somewhere else by now)
                else if placesReadAt.map({ Date.now.timeIntervalSince($0) > 300 }) ?? false { (places, people, placesMark) = ([], [], nil) }
            }
            try? await Task.sleep(for: .seconds(wait + .random(in: 0...0.5)))
        }
    }

    /// Whether every part was read, and why the hub gave no answer if it gave none.
    @discardableResult
    func readSurroundings(_ id: SizeUp.ID, at place: CallPlace?) async -> (isWhole: Bool, failure: HubFailure?) {
        var read = Surroundings.unread, failure: HubFailure?
        do throws(HubFailure) {
            if let client { read = try await client.surroundings(id) }
        } catch { failure = error }
        // (the call was moved while the hub answered: that answer is for the old place)
        guard !Task.isCancelled, place == call(id)?.whereabouts else { return (false, failure) }
        let last = surroundings[id].flatMap { $0.place == place ? $0.around : nil }
        surroundings[id] = Around(around: read.keeping(last), place: place, isWaterOld: read.water == .unread)
        // (none listed, or none handed out any more: no copy stays. Not read this time: the copies stay)
        switch read.documents {
        case .known(let listed): await documents.keep(listed, of: id)
        case .notKnown: await documents.keep([], of: id)
        case .unread: break
        }
        return (read.isWhole, failure)
    }

    /// Something says the list of calls is behind: it is read now rather than in its turn.
    func lookAtBoard() { boardBell.ring(isUrgent: true) }

    /// At once. Returns why it couldn't be read.
    @discardableResult
    func readBoard() async -> HubFailure? {
        dropOldManning()
        do throws(HubFailure) {
            guard let client else { throw .signInNeeded }
            let asked = Date.now, moment = rigMoment()
            let board = try await client.board()
            // (a new call may be the one a warning was for: that is read first, so the two never show together)
            if incoming.isWarned, board.calls.contains(where: { new in !calls.contains { $0.id == new.id } }) { await incoming.read() }
            guard !Task.isCancelled else { return nil }          // (signed out meanwhile, perhaps)
            calls = board.calls
            alarms = board.alarms
            // (the units may have been read alone since this was asked for)
            if board.asOf >= unitList?.asOf ?? .distantPast { units = board.units }
            if !board.isMyRigUnread { (myRig, rigSharing) = (board.myRig, board.rigSharing) }
            isMyRigUnread = board.isMyRigUnread
            if !board.isDispatchingUnread { dispatching = board.dispatching }
            if let list = board.heardAlerts {
                for id in heardBook.take(list) { heardBells[id]?.ring() }
            }
            boardRigMoment = moment
            boardAsOf = board.asOf
            boardReadAt = .now
            boardAskedAt = asked
            boardFailure = nil
            heard(board.asOf)
            await keepDocuments()
            return nil
        } catch {
            if !Task.isCancelled { boardFailure = error }
            if error == .accountInactive { await documents.wipe() }
            return error
        }
    }

    @discardableResult
    func readCall(_ id: SizeUp.ID) async -> HubFailure? {
        do throws(HubFailure) {
            guard let client else { throw .signInNeeded }
            let call = try await client.sizeUp(id)
            guard !Task.isCancelled else { return nil }
            opened[id] = call
            callFailure[id] = nil
            heard(call.asOf)
            if !call.isOpen { await keepDocuments() }
            return nil
        } catch {
            if !Task.isCancelled { callFailure[id] = error }
            return error
        }
    }

    /// Copies stay for the calls on the list, and for one on screen that is open (the list is capped).
    private func keepDocuments() async {
        let onScreen = looking.keys.filter { opened[$0]?.isOpen == true }
        let closed = Set(opened.values.filter { !$0.isOpen }.map(\.id))
        await documents.keep(calls: Set(calls.map(\.id)).union(onScreen).subtracting(closed))
    }

    private func heard(_ time: Date) {
        hubIsAhead = time.timeIntervalSinceNow
    }
}

/// Where a call is, as the hub looks around it: hydrants by its map point and street, earlier calls by its address too.
struct CallPlace: Equatable {
    let point: Point?
    let address: String
}

extension SizeUp {
    var whereabouts: CallPlace { CallPlace(point: point, address: address) }
}

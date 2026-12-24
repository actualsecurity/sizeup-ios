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
    private(set) var opened: [SizeUp.ID: SizeUp] = [:]
    /// What the hub knows around a call; none until it has answered. A failed read never replaces a good one.
    private(set) var surroundings: [SizeUp.ID: Around] = [:]
    /// The hub's clock when it last answered with the list; nil until it has.
    private(set) var boardAsOf: Date?
    /// The same by the phone's clock.
    private var boardReadAt: Date?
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
    private let bell = Bell()
    /// The hub tells this phone at once when something changes.
    private(set) var isListening = false
    private var hubIsAhead: TimeInterval = 0

    init(client: HubClient?) {
        self.client = client
    }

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

    /// Signed out: everything goes.
    func forget() {
        (calls, alarms, units) = ([], [], [])
        (opened, surroundings, callFailure) = ([:], [:], [:])
        (boardAsOf, boardReadAt, boardFailure) = (nil, nil, nil)
    }

    /// Reads the calls and alarms every few seconds until cancelled, whatever is on screen: a mayday waits for nothing else.
    func followBoard() async {
        while !Task.isCancelled {
            let heard = bell.rings
            await readBoard()
            await news(since: heard)
        }
    }

    /// Until something changed, or for a few seconds. While the hub tells, the app still looks now and then: a line can
    /// be dead for a while before anyone notices.
    private func news(since heard: Int) async {
        await bell.wait(since: heard, upTo: .seconds(isListening ? 10 : 3))
        // (every phone hears it at the same moment: they don't all ask at once, unless it can't wait)
        if bell.rings != heard, !bell.isUrgent { try? await Task.sleep(for: .milliseconds(.random(in: 0...800))) }
    }

    /// Listens for changes until cancelled. Without it nothing is lost, only later.
    func listen() async {
        guard let client else { return }
        var failures = 0
        while !Task.isCancelled {
            var isServed = true
            do {
                for try await news in client.news() {
                    failures = 0
                    switch news {
                    case .listening:
                        isListening = true
                        bell.ring()
                    case .changed(let kind, _): bell.ring(isUrgent: kind == "alarm" || kind == "incident")
                    case .quiet, .closing: break
                    }
                }
            } catch { isServed = error as? HubFailure != .notServed }
            isListening = false
            failures += 1
            // (after a deploy every phone comes back at once: not all in the same second)
            let wait = isServed ? Double(min(failures * failures, 30)) : 60
            try? await Task.sleep(for: .seconds(wait + .random(in: 0...4)))
        }
    }

    /// Reads one call in full every few seconds until cancelled.
    func follow(_ id: SizeUp.ID) async {
        while !Task.isCancelled {
            let heard = bell.rings
            await readCall(id)
            await news(since: heard)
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
        while !Task.isCancelled {
            let isWhole = await readSurroundings(id, at: place)
            try? await Task.sleep(for: .seconds(isWhole ? 60 : 5))
        }
    }

    /// Whether every part was read.
    @discardableResult
    func readSurroundings(_ id: SizeUp.ID, at place: CallPlace?) async -> Bool {
        let read = (try? await client?.surroundings(id)) ?? .unread
        // (the call was moved while the hub answered: that answer is for the old place)
        guard !Task.isCancelled, place == call(id)?.whereabouts else { return false }
        let last = surroundings[id].flatMap { $0.place == place ? $0.around : nil }
        surroundings[id] = Around(around: read.keeping(last), place: place, isWaterOld: read.water == .unread)
        return read.isWhole
    }

    func readBoard() async {
        do throws(HubFailure) {
            guard let client else { throw .signInNeeded }
            let board = try await client.board()
            guard !Task.isCancelled else { return }              // (signed out meanwhile, perhaps)
            calls = board.calls
            alarms = board.alarms
            units = board.units
            boardAsOf = board.asOf
            boardReadAt = .now
            boardFailure = nil
            heard(board.asOf)
        } catch { if !Task.isCancelled { boardFailure = error } }
    }

    func readCall(_ id: SizeUp.ID) async {
        do throws(HubFailure) {
            guard let client else { throw .signInNeeded }
            let call = try await client.sizeUp(id)
            guard !Task.isCancelled else { return }
            opened[id] = call
            callFailure[id] = nil
            heard(call.asOf)
        } catch { if !Task.isCancelled { callFailure[id] = error } }
    }

    private func heard(_ time: Date) {
        hubIsAhead = time.timeIntervalSinceNow
    }
}

/// Wakes whoever waits for it.
@MainActor
private final class Bell {
    private(set) var rings = 0
    /// The last ring can't wait: a mayday, or a call.
    private(set) var isUrgent = false
    private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]

    func ring(isUrgent: Bool = false) {
        rings += 1
        self.isUrgent = isUrgent
        for id in waiting.keys { wake(id) }
    }

    /// `heard`: the rings already answered to.
    func wait(since heard: Int, upTo limit: Duration) async {
        guard rings == heard else { return }
        let id = UUID()
        let timer = Task {
            try? await Task.sleep(for: limit)
            wake(id)
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation {
                waiting[id] = $0
                if Task.isCancelled { wake(id) }
            }
        } onCancel: { Task { @MainActor in wake(id) } }
        timer.cancel()
    }

    private func wake(_ id: UUID) { waiting.removeValue(forKey: id)?.resume() }
}

/// Where a call is, as the hub looks around it: hydrants by its map point and street, earlier calls by its address too.
struct CallPlace: Equatable {
    let point: Point?
    let address: String
}

extension SizeUp {
    var whereabouts: CallPlace { CallPlace(point: point, address: address) }
}

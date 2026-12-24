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
            await readBoard()
            try? await Task.sleep(for: .seconds(3))
        }
    }

    /// Reads one call in full every few seconds until cancelled.
    func follow(_ id: SizeUp.ID) async {
        while !Task.isCancelled {
            await readCall(id)
            try? await Task.sleep(for: .seconds(3))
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

/// Where a call is, as the hub looks around it: hydrants by its map point and street, earlier calls by its address too.
struct CallPlace: Equatable {
    let point: Point?
    let address: String
}

extension SizeUp {
    var whereabouts: CallPlace { CallPlace(point: point, address: address) }
}

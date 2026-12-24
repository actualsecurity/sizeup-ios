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
    private(set) var opened: [SizeUp.ID: SizeUp] = [:]
    /// What the hub knows around a call; none until it has answered. A failed read never replaces a good one.
    private(set) var surroundings: [SizeUp.ID: Around] = [:]
    /// The hub's clock when it last answered with the list; nil until it has.
    private(set) var boardAsOf: Date?
    private(set) var failure: HubFailure?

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

    /// Now by the hub's clock: how long a call has run must not depend on the phone's.
    func now(_ phone: Date = .now) -> Date { phone.addingTimeInterval(hubIsAhead) }

    /// Reads the calls, and the open one in full, every few seconds until cancelled.
    func follow(_ id: SizeUp.ID? = nil) async {
        while !Task.isCancelled {
            await refresh(id)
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

    /// Reads the calls and alarms, and one call in full. The two are read apart: a mayday is not held up by the call's
    /// answer, nor the call by the list's.
    func refresh(_ id: SizeUp.ID? = nil) async {
        guard let client else { return failure = .signInNeeded }
        async let list: HubFailure? = readBoard(client)
        async let one: HubFailure? = readCall(client, id)
        let failed = await (list, one)
        guard !Task.isCancelled else { return }
        failure = failed.1 ?? failed.0
    }

    private func readBoard(_ client: HubClient) async -> HubFailure? {
        do throws(HubFailure) {
            let board = try await client.board()
            calls = board.calls
            alarms = board.alarms
            boardAsOf = board.asOf
            heard(board.asOf)
            return nil
        } catch { return error }
    }

    private func readCall(_ client: HubClient, _ id: SizeUp.ID?) async -> HubFailure? {
        guard let id else { return nil }
        do throws(HubFailure) {
            let call = try await client.sizeUp(id)
            opened[id] = call
            heard(call.asOf)
            return nil
        } catch { return error }
    }

    /// When what a screen shows was last read: one call's, or the list's.
    func lastRead(_ id: SizeUp.ID?) -> Date? { if let id { opened[id]?.asOf ?? boardAsOf } else { boardAsOf } }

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

import Foundation
import Observation
import SizeUpKit

/// What the hub last said, kept fresh while the app is on screen.
///
/// A failed refresh never empties the screen: what is known stays, and says how old it is.
@Observable @MainActor
final class LiveHub {
    private(set) var calls: [SizeUp] = []
    private(set) var opened: [SizeUp.ID: SizeUp] = [:]
    /// What the hub knows around a call; none until it has answered. A failed read never replaces a good one.
    private(set) var surroundings: [SizeUp.ID: Around] = [:]
    /// The hub's clock when it last answered; nil until it has.
    private(set) var asOf: Date?
    private(set) var failure: HubFailure?

    struct Around {
        let around: Surroundings
        /// Where the call was when it was read.
        let point: Point?
        /// The hydrants couldn't be read since `around.waterAsOf`.
        var isWaterOld: Bool
    }

    private let client: HubClient?
    private var hubIsAhead: TimeInterval = 0

    init(client: HubClient?) {
        self.client = client
    }

    /// Now by the hub's clock: how long a call has run must not depend on the phone's.
    func now(_ phone: Date = .now) -> Date { phone.addingTimeInterval(hubIsAhead) }

    /// Reads the calls, and the open one in full, every few seconds until cancelled.
    func follow(_ id: SizeUp.ID? = nil) async {
        while !Task.isCancelled {
            await refresh(id)
            try? await Task.sleep(for: .seconds(3))
        }
    }

    /// Reads what is around a call's map point until cancelled: soon again while a part can't be read, else now and then, for
    /// a hydrant put out of service since.
    func followSurroundings(_ id: SizeUp.ID, at point: Point?) async {
        if let known = surroundings[id] {
            // The call was moved: what was around the old place is wrong here, not just old.
            if known.point != point { surroundings[id] = nil }
            else if let read = known.around.waterAsOf, now().timeIntervalSince(read) > 90 { surroundings[id]?.isWaterOld = true }
        }
        while !Task.isCancelled {
            let isWhole = await readSurroundings(id, at: point)
            try? await Task.sleep(for: .seconds(isWhole ? 60 : 5))
        }
    }

    /// Whether every part was read.
    @discardableResult
    func readSurroundings(_ id: SizeUp.ID, at point: Point?) async -> Bool {
        let read = (try? await client?.surroundings(id)) ?? .unread
        guard !Task.isCancelled else { return false }
        let last = surroundings[id].flatMap { $0.point == point ? $0.around : nil }
        surroundings[id] = Around(around: read.keeping(last), point: point, isWaterOld: read.water == .unread)
        return read.isWhole
    }

    func refresh(_ id: SizeUp.ID? = nil) async {
        guard let client else { return failure = .signInNeeded }
        do throws(HubFailure) {
            if let id {
                let call = try await client.sizeUp(id)
                opened[id] = call
                heard(call.asOf)
            } else {
                let board = try await client.board()
                calls = board.calls
                heard(board.asOf)
            }
        } catch {
            if !Task.isCancelled { failure = error }
        }
    }

    private func heard(_ time: Date) {
        asOf = time
        hubIsAhead = time.timeIntervalSinceNow
        failure = nil
    }
}

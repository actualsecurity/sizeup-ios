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
    /// What the hub said of the hydrants around a call; none until it has. A failed read never replaces a good one.
    private(set) var water: [SizeUp.ID: Known<Water>] = [:]
    /// The hub's clock when it last answered; nil until it has.
    private(set) var asOf: Date?
    private(set) var failure: HubFailure?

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

    /// Reads the hydrants around a call until cancelled: soon again while they can't be read, else now and then, for one
    /// put out of service since.
    func followWater(_ id: SizeUp.ID) async {
        while !Task.isCancelled {
            let read = (try? await client?.water(id)) ?? .unread
            if Task.isCancelled { return }
            let settled = read != .unread
            if settled || water[id] == nil { water[id] = read }
            try? await Task.sleep(for: .seconds(settled ? 60 : 5))
        }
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

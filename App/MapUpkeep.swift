import Foundation
import Network
import SizeUpKit

/// Keeps the map's files while the app is in front, and says what the phone is doing as they are fetched.
@MainActor final class MapUpkeep {
    private let monitor = NWPathMonitor()
    private let changed = Bell()
    /// Until iOS has said, the network is taken to be one that costs.
    private var isExpensive = true
    private var alertedAt: Date?
    /// When the newest call came in, by this phone's clock.
    var callCameAt: () -> Date? = { nil }

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let isExpensive = path.status != .satisfied || path.isExpensive || path.isConstrained
            Task { @MainActor in
                guard let self, self.isExpensive != isExpensive else { return }
                self.isExpensive = isExpensive
                self.changed.ring()
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    func alertArrived() { alertedAt = .now }

    var conditions: MapFetchConditions {
        MapFetchConditions(isExpensive: isExpensive, isLowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                           callCameAt: [callCameAt(), alertedAt].compactMap(\.self).max())
    }

    /// Until cancelled. `isReady`: the calls are in, so that a call that has just come is known of.
    func keep(_ data: MapData, isReady: () -> Bool) async {
        for _ in 0..<15 where !isReady() { try? await Task.sleep(for: .seconds(1)) }
        while !Task.isCancelled {
            let heard = changed.rings
            await data.updateFiles()
            // (the files look at each once a day; what was put off goes on at the next turn)
            _ = await changed.wait(since: heard, upTo: .seconds(120))
        }
    }
}

import Foundation
import Network
import SizeUpKit

/// Keeps the map's files while the app is in front, and says what the phone is doing as they are fetched.
@MainActor final class MapUpkeep {
    private let monitor = NWPathMonitor()
    private let changed = Bell()
    /// Until iOS has said, the network is taken to be one that costs.
    private var isExpensive = true
    /// Low Data Mode; taken to be on until iOS has said.
    private var isConstrained = true
    private var alertedAt: Date?
    /// When the newest call came in, by this phone's clock.
    var callCameAt: () -> Date? = { nil }

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let isExpensive = path.status != .satisfied || path.isExpensive, isConstrained = path.isConstrained
            Task { @MainActor in
                guard let self, (self.isExpensive, self.isConstrained) != (isExpensive, isConstrained) else { return }
                (self.isExpensive, self.isConstrained) = (isExpensive, isConstrained)
                self.changed.ring()
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    func alertArrived() { alertedAt = .now }

    var conditions: MapFetchConditions {
        MapFetchConditions(isExpensive: isExpensive, isLowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                           callCameAt: [callCameAt(), alertedAt].compactMap(\.self).max(), isConstrained: isConstrained)
    }

    /// Until cancelled (`MapData.keepFiles`).
    func keep(_ data: MapData, isReady: () -> Bool) async { await data.keepFiles(changed: changed, isReady: isReady) }
}

import MapLibre
import SizeUpKit
import SwiftUI

#if DEBUG
/// The proof that the streets draw with no network: a map alone, at `SIZEUP_MAP_PROOF` ("latitude,longitude,zoom"),
/// with every request of the map's refused and nothing kept from before.
private struct MapProof: UIViewRepresentable {
    let centre: CLLocationCoordinate2D
    let zoom: Double
    let turn: Date
    @Environment(\.colorScheme) private var scheme

    func makeUIView(context: Context) -> FramedMap {
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [Nowhere.self]
        MLNNetworkConfiguration.sharedManager.sessionConfiguration = session
        MLNOfflineStorage.shared.clearAmbientCache { _ in }
        let map = context.coordinator.make(isDark: scheme == .dark)
        map.setCenter(centre, zoomLevel: zoom, animated: false)
        return map
    }

    func updateUIView(_ map: FramedMap, context: Context) {
        context.coordinator.show(MapScene(name: "Proof map", said: context.coordinator.base), isDark: scheme == .dark, reduceMotion: true, on: map)
    }

    func makeCoordinator() -> MapCanvas { MapCanvas() }

    private final class Nowhere: URLProtocol {
        override class func canInit(with _: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
        override func stopLoading() {}
    }
}
#endif

/// The app, or in a test build the proof map when it is asked for.
struct MapProofGate<Content: View>: View {
    let content: Content

    var body: some View {
        #if DEBUG
        let asked = ProcessInfo.processInfo.environment["SIZEUP_MAP_PROOF"]?.split(separator: ",").compactMap { Double($0) } ?? []
        if asked.count == 3 {
            TimelineView(.periodic(from: .now, by: 1)) { time in
                MapProof(centre: .init(latitude: asked[0], longitude: asked[1]), zoom: asked[2], turn: time.date).ignoresSafeArea()
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

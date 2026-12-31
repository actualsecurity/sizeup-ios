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
        var scene = MapScene(name: "Proof map", said: context.coordinator.base)
        if ProcessInfo.processInfo.environment["SIZEUP_MAP_MARKS"] != nil { Self.mark(&scene, around: centre) }
        context.coordinator.show(scene, isDark: scheme == .dark, reduceMotion: true, on: map)
    }

    func makeCoordinator() -> MapCanvas { MapCanvas() }

    /// An invented call with its marks, to see them as the drawings have them. Metres east and north of the middle.
    private static func mark(_ scene: inout MapScene, around centre: CLLocationCoordinate2D) {
        func at(_ east: Double, _ north: Double) -> Point {
            Point(latitude: centre.latitude + north / 111_320, longitude: centre.longitude + east / (111_320 * cos(centre.latitude * .pi / 180)))
        }
        func box(_ east: Double, _ north: Double, _ wide: Double, _ deep: Double) -> [[Point]] {
            [[at(east - wide / 2, north - deep / 2), at(east + wide / 2, north - deep / 2), at(east + wide / 2, north + deep / 2), at(east - wide / 2, north + deep / 2)]]
        }
        let call = at(14, 16)
        scene.ofCall = call
        scene.address = "10 Richdale Avenue"
        scene.outlines = MapOutlines(shapes: [MapOutlines.Shape(id: "a", kind: .building, rings: box(14, 16, 14, 12), number: "10"),
                                              MapOutlines.Shape(id: "b", kind: .building, rings: box(-8, 30, 12, 10), number: "8"),
                                              MapOutlines.Shape(id: "c", kind: .building, rings: box(46, -2, 12, 14), number: "14"),
                                              MapOutlines.Shape(id: "d", kind: .building, rings: box(-40, -34, 14, 12), number: "3")],
                                     callBuildings: ["a"], credit: "")
        func add(_ id: String, _ rank: MapRank, _ look: MarkLook, _ point: Point) {
            scene.marks.append(MapMark(id: id, rank: rank, look: look, point: point, title: id, spoken: id))
        }
        add("Call", .call, .call(.fire, isQuiet: false), call)
        add("Rig one", .rig, MarkLook.rig(["E1"], .run, heading: 135), at(-42, 30))
        add("Rig two", .rig, MarkLook.rig(["TL2"], .other, heading: nil), at(36, -68))
        add("Rig three", .rig, MarkLook.rig(["R4"], .estimated, heading: nil), at(30, 66))
        add("Nearest hydrant", .nearestHydrant, .hydrant(HydrantSign(rating: "AA", isLeast: true, words: "150 ft AA")), at(-24, -2))
        add("Hydrant A", .hydrant, .hydrant(HydrantSign(rating: "A", isLeast: false)), at(52, 24))
        add("Hydrant C", .hydrant, .hydrant(HydrantSign(rating: "C", isLeast: false)), at(-60, -52))
        add("Hydrant out", .hydrant, .hydrant(HydrantSign(rating: nil, isLeast: false, isOut: true)), at(10, -58))
        add("Firehouse", .firehouse, .firehouse(codes: "E2 L3"), at(-55, 72))
        scene.lay = [at(-24, -2), at(2, -12), at(14, 8)]
        scene.closures = [MapClosure(id: "x", street: "Example Street", words: "Closed", isFull: true, shape: .line([at(20, -24), at(54, -44)]))]
    }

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
            // (the test's own say: the Simulator's switch does not always reach a running test)
            .preferredColorScheme(ProcessInfo.processInfo.environment["SIZEUP_MAP_NIGHT"] == nil ? .light : .dark)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

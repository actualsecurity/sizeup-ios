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
        if ProcessInfo.processInfo.environment["SIZEUP_MAP_DRIVE"] != nil { Self.drive(context.coordinator, map, centre: centre, isDark: scheme == .dark) }
        // (away to a place the file has no streets for, once they have been seen)
        let away = ProcessInfo.processInfo.environment["SIZEUP_MAP_MOVE"]?.split(separator: ",").compactMap { Double($0) } ?? []
        if away.count == 2 {
            Task { @MainActor [weak map] in
                try? await Task.sleep(for: .seconds(9))
                map?.setCenter(.init(latitude: away[0], longitude: away[1]), zoomLevel: zoom, animated: false)
            }
        }
        return map
    }

    func updateUIView(_ map: FramedMap, context: Context) {
        if ProcessInfo.processInfo.environment["SIZEUP_MAP_DRIVE"] != nil { return }
        var scene = MapScene(name: "Proof map", said: context.coordinator.base)
        if ProcessInfo.processInfo.environment["SIZEUP_MAP_MARKS"] != nil { Self.mark(&scene, around: centre) }
        if ProcessInfo.processInfo.environment["SIZEUP_MAP_STRIP"] != nil { Self.line(up: &scene, around: centre, zoom: zoom) }
        // (a photo on the gas shutoff, and what a tap opened said by the map: for the list of a stack)
        if ProcessInfo.processInfo.environment["SIZEUP_MAP_PHOTO"] != nil, let shutoff = scene.marks.first(where: { $0.id == "Gas shutoff" }) {
            var photo = MapMark(id: "photo:1", rank: .sitePoint, look: .photo(heading: nil), point: shutoff.point, title: "Photo of the meter")
            (photo.spoken, photo.from) = (photo.title, shutoff.from)
            scene.marks.append(photo)
        }
        context.coordinator.onPick = { id in Self.picked = id ?? "" }
        if !Self.picked.isEmpty { scene.said += ". picked " + Self.picked }
        context.coordinator.show(scene, isDark: scheme == .dark, reduceMotion: true, on: map)
    }

    private static var picked = ""

    func makeCoordinator() -> MapCanvas { MapCanvas() }

    /// The call as the drawings have it, to compare with them: invented marks, set out in metres east and north of
    /// the middle. The buildings, their numbers and the address come from a file outside the repository
    /// (`SIZEUP_SHAPES`): `{"address", "call", "shapes": [{"id", "number", "ring": [[latitude, longitude]]}]}`.
    private static func mark(_ scene: inout MapScene, around centre: CLLocationCoordinate2D) {
        func at(_ east: Double, _ north: Double) -> Point {
            Point(latitude: centre.latitude + north / 111_320, longitude: centre.longitude + east / (111_320 * cos(centre.latitude * .pi / 180)))
        }
        var call = at(0, 0)
        if let town {
            let shapes = town.shapes.map { shape in
                MapOutlines.Shape(id: shape.id, kind: .building, rings: [shape.ring.map { Point(latitude: $0[0], longitude: $0[1]) }], number: shape.number)
            }
            scene.outlines = MapOutlines(shapes: shapes, callBuildings: [town.call], credit: "")
            scene.address = town.address
            if let ring = shapes.first(where: { $0.id == town.call })?.rings.first {
                call = Point(latitude: ring.map(\.latitude).reduce(0, +) / Double(ring.count), longitude: ring.map(\.longitude).reduce(0, +) / Double(ring.count))
            }
        }
        scene.ofCall = call
        func add(_ id: String, _ rank: MapRank, _ look: MarkLook, _ point: Point) {
            scene.marks.append(MapMark(id: id, rank: rank, look: look, point: point, title: id, spoken: id))
        }
        add("Call", .call, .call(.fire, isQuiet: false), call)
        func rig(_ code: String, _ kind: VehicleKind, _ state: MarkLook.RigState, _ heading: Double?, _ point: Point) {
            add(code, .rig, .closure(isFull: true), point)
            scene.marks[scene.marks.count - 1].rig = RigSign(kind: kind, code: code, state: state, heading: heading)
            scene.marks[scene.marks.count - 1].order = scene.marks[scene.marks.count - 1].rig?.layer ?? 0
        }
        // (one at the scene, one a block away, two several blocks out; then an estimated one and an old one)
        rig("E99", .engine, .run, 40, at(-22, -24))
        rig("L99", .ladder, .run, 115, at(-105, 45))
        rig("TL99", .tower, .run, 205, at(175, 165))
        rig("R99", .rescue, .other, 300, at(120, -230))
        rig("E98", .engine, .estimated, nil, at(4, 14))
        rig("9999", .suv, .stale(minutes: 3), 220, at(-190, -120))
        rig("L98", .ladder, .estimated, nil, at(4, 14))
        // (two hazards on one wall)
        for (id, kind, point) in [("Gas shutoff", PreplanKind.gasShutoff, at(-16, -8)), ("Electric shutoff", .electricShutoff, at(-16, -5))] {
            add(id, .sitePoint, .point(kind, isNearby: false), point)
            scene.marks[scene.marks.count - 1].isHazard = true
            scene.marks[scene.marks.count - 1].from = MapLookFile.shared.zooms.callPoints
        }
        scene.hasRings = ProcessInfo.processInfo.environment["SIZEUP_MAP_RINGS"] != nil
        add("Nearest hydrant", .nearestHydrant, .hydrant(HydrantSign(rating: "AA", isLeast: true, words: "210 ft AA")), at(37, -41))
        scene.marks[scene.marks.count - 1].from = MapLookFile.shared.zooms.hose
        add("Nearest hydrant far", .nearestHydrant, .hydrantFar(isOut: false, isRestricted: false), at(37, -41))
        scene.marks[scene.marks.count - 1].upTo = MapLookFile.shared.zooms.hose
        add("Hydrant A", .hydrant, .hydrant(HydrantSign(rating: "A", isLeast: false)), at(-36, 70))
        add("Hydrant B", .hydrant, .hydrant(HydrantSign(rating: "B", isLeast: false)), at(-52, -62))
        add("Hydrant out", .hydrant, .hydrant(HydrantSign(rating: nil, isLeast: false, isOut: true)), at(52, 17))
        scene.lay = [at(37, -41), at(-5, -14), call]
        scene.closures = [MapClosure(id: "x", street: "Example Street", words: "Closed", isFull: true, shape: .line([at(14, 42), at(47, 26)])),
                          MapClosure(id: "y", street: "Example Avenue", words: "Partly closed", isFull: false, shape: .line([at(-40, -101), at(-8, -117)]))]
    }

    /// One rig of each kind at the same places on the screen whatever the zoom, to compare their sizes.
    private static func line(up scene: inout MapScene, around centre: CLLocationCoordinate2D, zoom: Double) {
        let metres = 40_075_016.7 * cos(centre.latitude * .pi / 180) / (512 * pow(2, zoom))
        let rigs: [(String, VehicleKind, MarkLook.RigState)] = [
            ("L99", .ladder, .run), ("TL99", .tower, .run), ("E99", .engine, .run), ("R99", .rescue, .other), ("C99", .suv, .stale(minutes: 12))]
        for (index, rig) in rigs.enumerated() {
            let east = (index.isMultiple(of: 2) ? -55.0 : 55) * metres, north = (110 - Double(index / 2) * 110) * metres
            let point = Point(latitude: centre.latitude + north / 111_320, longitude: centre.longitude + east / (111_320 * cos(centre.latitude * .pi / 180)))
            scene.marks.append(MapMark(id: rig.0, rank: .rig, look: .closure(isFull: true), point: point, title: rig.0, spoken: rig.0))
            scene.marks[index].rig = RigSign(kind: rig.1, code: rig.0, state: rig.2, heading: 20)
            scene.marks[index].order = scene.marks[index].rig?.layer ?? 0
        }
    }

    /// Ten rigs turning as they drive while the map goes out and in, twice over, and what the app holds in memory
    /// meanwhile: said as the map's value at the end.
    private static func drive(_ canvas: MapCanvas, _ map: FramedMap, centre: CLLocationCoordinate2D, isDark: Bool) {
        Task { @MainActor in
            let kinds: [VehicleKind] = [.engine, .ladder, .tower, .rescue, .suv]
            func scene(_ step: Int, said: String) -> MapScene {
                var scene = MapScene(name: "Proof map", said: said)
                for number in 0..<10 {
                    let point = Point(latitude: centre.latitude + Double(number / 2 - 2) * 0.00012, longitude: centre.longitude + (number % 2 == 0 ? -0.0001 : 0.0001))
                    scene.marks.append(MapMark(id: "\(number)", rank: .rig, look: .closure(isFull: true), point: point, title: "\(number)", spoken: "\(number)"))
                    scene.marks[number].rig = RigSign(kind: kinds[number % 5], code: "E\(90 + number)", state: number % 2 == 0 ? .run : .other,
                                                      heading: Double((step * 5 + number * 35) % 360))
                }
                return scene
            }
            try? await Task.sleep(for: .seconds(3))
            let base = footprint()
            var peak = base
            // (0.25 of a zoom at a time, 13 to 19.5 and back, twice)
            let up = stride(from: 13.0, through: 19.5, by: 0.25).map { $0 }
            let zooms = up + up.reversed() + up + up.reversed()
            for (step, zoom) in zooms.enumerated() {
                map.setCenter(centre, zoomLevel: zoom, animated: false)
                canvas.show(scene(step, said: "driving"), isDark: isDark, reduceMotion: true, on: map)
                try? await Task.sleep(for: .milliseconds(250))
                peak = max(peak, footprint())
            }
            try? await Task.sleep(for: .seconds(3))
            canvas.show(scene(0, said: "memory start \(base) peak \(peak) end \(footprint()) MB"), isDark: isDark, reduceMotion: true, on: map)
        }
    }

    /// What iOS counts against the app, in megabytes.
    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let said = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return said == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }

    private struct Town: Decodable {
        struct Shape: Decodable {
            let id, number: String
            let ring: [[Double]]
        }
        let address, call: String
        let shapes: [Shape]
    }

    private static let town: Town? = ProcessInfo.processInfo.environment["SIZEUP_SHAPES"]
        .flatMap { try? JSONDecoder().decode(Town.self, from: Data(contentsOf: URL(filePath: $0))) }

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

import Foundation
import Testing
@testable import SizeUpKit

@Test(arguments: [("engine", "E1", VehicleKind.engine), ("ladder", "L1", .ladder), ("tower", "TL1", .tower), ("rescue", "R1", .rescue),
                  ("chief", "2341", .suv), ("utility", "U1", .suv), ("", "AP7", .arff), ("other", " bat12 ", .suv),
                  ("agency", "FC1", .suv), ("", "CHIEF9", .suv), ("", "APX", .other), ("marine", "AP7", .other), ("", "M1", .other)])
func theKindOfARigIsAsTheHubDrawsIt(kind: String, name: String, is expected: VehicleKind) {
    #expect(VehicleKind(kind: kind, name: name) == expected)
}

@Test func anIconFromTheHubWinsAndAnUnknownOneDoesNot() {
    #expect(VehicleKind(kind: "engine", name: "E1", icon: "tower") == .tower)
    #expect(VehicleKind(kind: "engine", name: "E1", icon: "hovercraft") == .engine)
}

@Test func theRigsAreSizedByTheirRealOnes() {
    let scale = VehicleScale.standard
    #expect(VehicleScale.shared == scale)                        // (map-look.json says the same)
    let sizes = VehicleKind.allCases.map { scale.size($0, engine: 50) }
    #expect(sizes.map(\.length) == [50, 71, 68, 55, 34, 58, 34])
    #expect(sizes.map(\.width) == [21, 21, 21, 21, 17, 25, 16])
}

@Test(arguments: [50.0, 80, 130, 300])
func aLongerRigIsDrawnLongerAtEverySize(engine: Double) {
    let size = { (kind: VehicleKind) in VehicleScale.standard.size(kind, engine: engine) }
    let lengths = [VehicleKind.ladder, .tower, .arff, .rescue, .engine].map { size($0).length }
    #expect(zip(lengths, lengths.dropFirst()).allSatisfy { $0 > $1 })
    for car in [VehicleKind.suv, .other] {
        #expect(size(car).length < size(.engine).length && size(car).width < size(.engine).width)
    }
}

@Test func oneSizeUntilTheRealOneIsTheBigger() {
    let scale = VehicleScale.standard
    #expect(scale.engineLength(metersPerPoint: nil) == 50 && scale.engineLength(metersPerPoint: 1) == 50)
    #expect(scale.engineLength(metersPerPoint: 0.1) == 105)
    #expect(scale.size(.engine, engine: 300).width == 71)        // (2.5 m at the map's own scale: no longer widened)
}

/// Farther out than 15.5 a rig shrinks with the streets, to its least; closer in it is one size until the real one is bigger.
@Test(arguments: [(12.0, 16.2), (13, 16.2), (14, 17.7), (14.5, 25), (15.5, 50), (17, 50), (18.5, 66.9)])
func theSizeOfAnEngineOverTheZooms(zoom: Double, points: Double) {
    let scale = VehicleScale.standard
    let metersPerPoint = 40_075_016.7 * cos(42 * .pi / 180) / (512 * pow(2, zoom))
    #expect(abs(scale.engineLength(metersPerPoint: metersPerPoint) * scale.screenScale(zoom: zoom) - points) < 0.1)
}

@Test func aCarIsNeverUnderElevenPoints() {
    let scale = VehicleScale.standard
    let car = scale.size(.suv, engine: 50).length * scale.screenScale(zoom: 3)
    #expect(car >= 11 - 1e-9 && car < 11.1)
    #expect(abs(scale.screenScale(zoom: scale.leastZoom) - scale.screenScale(zoom: 3)) < 1e-9)
}

/// The SVG and what the app draws are one. `Tools/map-vehicles.sh` writes both.
@Test func theSvgOfTheVehiclesIsMadeFromWhatTheAppDraws() throws {
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../App/Resources/map-icons/map-vehicles.svg").standardized
    if ProcessInfo.processInfo.environment["WRITE_MAP_VEHICLES"] != nil {
        try VehicleShape.svg.write(to: file, atomically: true, encoding: .utf8)
    }
    #expect(try String(contentsOf: file, encoding: .utf8) == VehicleShape.svg, "run Tools/map-vehicles.sh")
    for kind in VehicleKind.allCases {
        let shape = VehicleShape.of(kind)
        #expect(shape.layers.contains { $0.style == "b" })
        #expect(shape.layers.allSatisfy { $0.path.wholeMatch(of: /[MLCZ0-9 .\-]+/) != nil })
    }
}

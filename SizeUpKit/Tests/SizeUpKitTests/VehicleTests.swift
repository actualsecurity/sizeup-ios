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
    #expect(VehicleScale.shared == scale)                        // (map-look.json, once it says, says the same)
    let page = VehicleKind.allCases.map { scale.size($0, engine: 44) }
    #expect(page.map(\.length) == [44, 62, 59, 48, 30, 51, 30] && page.map(\.width) == [18, 18, 18, 18, 15, 22, 14])
}

@Test(arguments: [44.0, 57.2, 80, 130, 300])
func aLongerRigIsDrawnLongerAtEverySize(engine: Double) {
    let size = { (kind: VehicleKind) in VehicleScale.standard.size(kind, engine: engine) }
    let lengths = [VehicleKind.ladder, .tower, .arff, .rescue, .engine].map { size($0).length }
    #expect(zip(lengths, lengths.dropFirst()).allSatisfy { $0 > $1 })
    for car in [VehicleKind.suv, .other] {
        #expect(size(car).length < size(.engine).length && size(car).width < size(.engine).width)
    }
}

@Test func theRealSizeTakesOverOnceItIsTheBigger() {
    let scale = VehicleScale.standard
    #expect(scale.engineLength(isInCall: false, metersPerPoint: 1) == 44)
    #expect(scale.engineLength(isInCall: true) == 44 * 1.3)
    #expect(scale.engineLength(isInCall: true, metersPerPoint: 0.1) == 105)
    #expect(scale.size(.engine, engine: 300).width == 71)        // (2.5 m at the map's own scale: no longer widened)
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

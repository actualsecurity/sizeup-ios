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

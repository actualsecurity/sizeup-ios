import Foundation
import Testing
@testable import SizeUpKit

private let metre = 1 / 111_320.0
/// A square house at the origin, on the equator.
private let house = [(-5.0, -5.0), (5, -5), (5, 5), (-5, 5)].map { (x: Double, y: Double) in Point(latitude: y * metre, longitude: x * metre) }
/// A street 30 m south of it.
private let south = [Point(latitude: -30 * metre, longitude: -100 * metre), Point(latitude: -30 * metre, longitude: 100 * metre)]

struct MapSidesTests {
    @Test func aFacesTheStreetOfTheAddressAndTheOthersGoClockwise() {
        let letters = MapSides.letters(around: house, address: "100 Example Ave.", streets: [.init(name: "Example Avenue", line: south)])
        #expect(letters.map(\.letter) == ["A", "B", "C", "D"])
        #expect(letters[0].point.latitude < 0 && letters[1].point.longitude < 0)
        #expect(letters[2].point.latitude > 0 && letters[3].point.longitude > 0)
    }

    @Test(arguments: ["Example Avenue", "100 Sample Street", ""]) func noLettersUnlessTheStreetIsSure(address: String) {
        #expect(MapSides.letters(around: house, address: address, streets: [.init(name: "Example Avenue", line: south)]).isEmpty)
    }

    @Test func theCallsOutlineFromTheHubIsTheOneNamed() {
        let shapes = [MapOutlines.Shape(id: "a", kind: .building, rings: [house])]
        #expect(MapOutlines(shapes: shapes, callBuilding: "a", credit: "").call?.id == "a")
        #expect(MapOutlines(shapes: shapes, callBuilding: nil, credit: "").call == nil)
        #expect(MapOutlines(shapes: shapes, callBuilding: "b", credit: "").call == nil)
    }

    @Test func whatAPersonSwitchedIsKeptByIdAndAnUnknownIdDoesNothing() {
        let rows = MapLayerGroup.all.flatMap(\.rows)
        var choices = MapLayerChoices(stored: #"{"later":true}"#)
        #expect(rows.filter { choices.isOn($0) }.map(\.id) == ["hydrants", "closures", "points", "rigs"])
        choices.set("rigs", false)
        choices.set("aerial", true)
        let kept = MapLayerChoices(stored: choices.stored)
        #expect(rows.filter { kept.isOn($0) }.map(\.id) == ["hydrants", "closures", "points", "aerial"])
        #expect(kept.chosen["later"] == true)
        #expect(MapLayerChoices(stored: "nonsense").chosen.isEmpty)
    }
}

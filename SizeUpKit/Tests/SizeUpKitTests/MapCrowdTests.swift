import Foundation
import Testing
@testable import SizeUpKit

struct MapCrowdTests {
    @Test func marksOnEachOtherAreOneAndTheHazardShows() {
        let spots = [MapStacks.Spot(id: "photo", priority: 5, x: 100, y: 100), MapStacks.Spot(id: "gas", priority: 0, x: 108, y: 100),
                     MapStacks.Spot(id: "electric", priority: 0, x: 104, y: 106), MapStacks.Spot(id: "away", priority: 3, x: 160, y: 100)]
        #expect(MapStacks.of(spots) == [["electric", "gas", "photo"], ["away"]])
        #expect(MapStacks.priority(.sitePoint, isHazard: true, isPhoto: false) < MapStacks.priority(.nearestHydrant, isHazard: false, isPhoto: false))
        #expect(MapStacks.priority(.sitePoint, isHazard: false, isPhoto: true) > MapStacks.priority(.firehouse, isHazard: false, isPhoto: false))
    }

    @Test func thePinsHeadGoesWhereItCoversNothing() {
        func free(_ taken: [MapTap.Box]) -> PinSide { PinSide.free(tip: { _ in (200, 200) }, wide: 46, long: 57, clearOf: taken) }
        func rig(_ x: Double, _ y: Double) -> MapTap.Box { MapTap.Box(id: "rig", rank: .rig, x: x, y: y, width: 30, height: 30) }
        #expect(free([]) == .above)
        #expect(free([rig(200, 155)]) == .left)
        #expect(free([rig(200, 155), rig(160, 200)]) == .right)
        #expect(free([rig(200, 155), rig(160, 200), rig(240, 200)]) == .below)
        #expect(free([rig(200, 155), rig(160, 200), rig(240, 200), rig(200, 245)]) == .above)
    }

    @Test func withNoSideFreeThePinTakesTheOneThatCoversLeast() {
        func rig(_ x: Double, _ y: Double, _ size: Double) -> MapTap.Box { MapTap.Box(id: "rig", rank: .rig, x: x, y: y, width: size, height: size) }
        let around = [rig(200, 160, 40), rig(160, 200, 40), rig(240, 200, 12), rig(200, 240, 40)]
        #expect(PinSide.free(tip: { _ in (200, 200) }, wide: 46, long: 57, clearOf: around) == .right)
    }

    @Test func aBuildingsPointsComeWithTheHoseLine() {
        #expect(MapLookFile.shared.zooms.callPoints == MapLookFile.shared.zooms.hose)
    }

    @Test func rigsAtOneSpotKeepTheirCodes() {
        #expect(MapStacks.codes(["E98"]) == "E98")
        #expect(MapStacks.codes(["E98", "L98"]) == "E98 · L98")
        #expect(MapStacks.codes(["E98", "L98", "R98"]) == "E98 +2")
    }

    @Test func aHydrantNeverStacksWithAHazardAndTheHazardStandsBesideIt() {
        let spots = [MapStacks.Spot(id: "gas", priority: 0, x: 100, y: 100, group: 0), MapStacks.Spot(id: "least", priority: 1, x: 100, y: 100, group: 1),
                     MapStacks.Spot(id: "other", priority: 3, x: 102, y: 100, group: 1)]
        #expect(MapStacks.of(spots) == [["gas"], ["least", "other"]])
        let hydrant = MapTap.Box(id: "least", rank: .nearestHydrant, x: 120, y: 100, width: 80, height: 40)
        let gas = MapTap.Box(id: "gas", rank: .sitePoint, x: 100, y: 100, width: 30, height: 30)
        let move = MapStacks.aside(gas, from: [hydrant], clearOf: [])
        #expect(abs(gas.x + move.x - hydrant.x) >= (gas.width + hydrant.width) / 2 - 0.01)
        #expect(MapStacks.aside(gas, from: [], clearOf: []) == .init())
    }

    private func hydrant(_ id: String, _ feet: Double, isOut: Bool = false, isLeast: Bool = false) -> MapStacks.Spot {
        MapStacks.spot(id, isLeast ? .nearestHydrant : .hydrant, isOut: isOut, order: feet, x: 100, y: 100)
    }

    @Test func aStackOfHydrantsShowsTheUsableOneWithTheLeastHose() {
        // ("restricted" is usable: it is shown where its hose is the least, its warning on its own sign)
        let stacks = MapStacks.of([hydrant("a-far", 450), hydrant("b-out", 100, isOut: true), hydrant("c-restricted", 210)])
        #expect(stacks.contains(["c-restricted", "a-far"]))
    }

    @Test func hydrantsOutOfServiceNeverJoinUsableOnesOnlyEachOther() {
        let stacks = MapStacks.of([hydrant("a", 210), hydrant("b-out", 100, isOut: true), hydrant("c-out", 300, isOut: true)])
        #expect(stacks.count == 2 && stacks.contains(["a"]) && stacks.contains(["b-out", "c-out"]))
    }

    @Test func theHydrantWithTheLeastHoseIsNeverPutUnderAnotherSign() {
        let stacks = MapStacks.of([hydrant("a", 100), hydrant("b-out", 50, isOut: true), hydrant("z-least", 210, isLeast: true),
                                   MapStacks.spot("gas", .sitePoint, isHazard: true, x: 100, y: 100)])
        #expect(stacks.contains(["z-least", "a"]))
    }

    @Test func aMarkGlidesOnlyOverAShortWayAfterAShortSilence() {
        let a = Point(latitude: 10, longitude: 20), near = Point(latitude: 10.002, longitude: 20), far = Point(latitude: 10.006, longitude: 20)
        #expect(Glide.isShown(from: a, to: near, after: 10, isEstimate: false))
        #expect(!Glide.isShown(from: a, to: near, after: 61, isEstimate: false))
        #expect(!Glide.isShown(from: a, to: far, after: 10, isEstimate: false))
        #expect(!Glide.isShown(from: a, to: near, after: 10, isEstimate: true))
    }

    @Test(arguments: [(50.0, 50.0), (51, 62), (62, 62), (90, 105), (200, 105)]) func picturesComeInFixedLengths(engine: Double, length: Double) {
        let picture = VehicleScale.picture(for: engine)
        #expect(picture.length == length && picture.scale <= 1 && abs(picture.length * picture.scale - min(engine, 105)) < 0.01)
    }

    @Test func aRigsUnitIsTheOneWithExactlyItsId() {
        struct Unit: Identifiable { let id: String }
        func mark(_ id: String) -> RigMark {
            RigMark(id: id, names: [id], point: Point(latitude: 0, longitude: 0), drawn: Point(latitude: 0, longitude: 0), sureness: .live, heading: nil,
                    isComing: true, away: 0)
        }
        #expect(mark("12").unit(among: [Unit(id: "1"), Unit(id: "12")])?.id == "12")
        #expect(mark("12+3").unit(among: [Unit(id: "1"), Unit(id: "3"), Unit(id: "12")])?.id == "12")
    }

    @Test func aBaseMapCoversWhatItsHeaderSays() throws {
        var header = [UInt8](repeating: 0, count: 127)
        header[100] = 5
        for (at, degrees) in [(102, -10.0), (106, 40), (110, -9), (114, 41)] {
            let bits = UInt32(bitPattern: Int32(degrees * 10_000_000))
            for byte in 0..<4 { header[at + byte] = UInt8(truncatingIfNeeded: bits >> (8 * byte)) }
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pmtiles")
        try Data(header).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(MapBaseFile.covers(file, Point(latitude: 40.5, longitude: -9.5), zoom: 14))
        #expect(!MapBaseFile.covers(file, Point(latitude: 42, longitude: -9.5), zoom: 14))
        #expect(!MapBaseFile.covers(file, Point(latitude: 40.5, longitude: -9.5), zoom: 4))
    }
}

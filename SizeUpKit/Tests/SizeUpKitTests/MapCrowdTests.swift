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

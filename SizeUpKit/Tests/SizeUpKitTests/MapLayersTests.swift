import Foundation
import Testing
@testable import SizeUpKit

/// An invented file: a highway running east at 41.6, tracks "1" and "2" running east at 41.7, and marks beside them.
private func file(marks: [(UInt8, Double, Double, String, String)] = [(0, 41.6, -73.497, "21", "I-95"), (1, 41.6003, -73.5, "12", ""),
                                                                     (2, 41.7, -73.497, "25", "")]) -> Data {
    var data = Data("SZML\u{1}".utf8)
    func number<T: FixedWidthInteger>(_ value: T) { data += withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    func text(_ value: String) { number(UInt8(value.utf8.count)); data += Data(value.utf8) }
    text("(c) Example"); text("2026-01-31")
    let lines: [(UInt8, String, Double)] = [(0, "", 41.6), (1, "2", 41.70004), (1, "1", 41.7)]
    number(UInt32(lines.count))
    for (kind, label, latitude) in lines {
        number(kind); text(label); number(UInt16(3))
        number(Int32((latitude * 1e5).rounded())); number(Int32(-7_351_000))
        for _ in 0..<2 { number(Int16(0)); number(Int16(1000)) }
    }
    number(UInt32(marks.count))
    for (kind, latitude, longitude, label, route) in marks {
        number(kind); number(Int32((latitude * 1e5).rounded())); number(Int32((longitude * 1e5).rounded())); text(label); text(route)
    }
    return data
}

private func around(_ latitude: Double, _ longitude: Double = -73.5) throws -> MapLayers.Around {
    try MapLayers(data: file()).around(Point(latitude: latitude, longitude: longitude))
}

/// A degree of latitude is 111.32 km.
private func north(of latitude: Double, metres: Double) -> Double { latitude + metres / 111_320 }

@Test func aCallOnAHighwayShowsItByItselfAndNamesTheNearest() throws {
    let here = try around(north(of: 41.6, metres: 10))
    #expect(here.mattering == [.highway] && here.offered == [.highway])
    let nearest = try #require(here.nearest.first)
    // (the milepost 25 m away, not the exit 250 m away)
    #expect(here.nearest.count == 1 && nearest.mark.kind == .highwayMilepost && nearest.mark.label == "12" && nearest.metres < 30)
    #expect(here.marks.map(\.label).sorted() == ["12", "21"])
}

@Test func acrossTheStreetsNothingIsSaidAndItMustBeAskedFor() throws {
    let house = try around(north(of: 41.6, metres: 200))
    #expect(house.mattering.isEmpty && house.nearest.isEmpty && house.offered == [.highway])
    #expect(!house.isShown(.highway, chosen: nil) && house.isShown(.highway, chosen: true))
    #expect(!house.isShown(.railroad, chosen: true))
    #expect(try around(north(of: 41.6, metres: 10)).isShown(.highway, chosen: false) == false)
}

@Test(arguments: [(30.0, true, true), (100, true, false), (170, false, false)])
func byTheTracksTheLimitsAre(metres: Double, shows: Bool, says: Bool) throws {
    let here = try around(north(of: 41.7, metres: -metres))
    #expect(here.mattering.contains(.railroad) == shows)
    #expect(here.nearest.contains { $0.mark.kind == .railMilepost && $0.mark.label == "25" } == says)
}

@Test func aMilepostThatIsNotReallyNearIsNotNamed() throws {
    // (on the highway, 900 m and more from every mark)
    let here = try around(41.6, -73.509)
    #expect(here.mattering == [.highway] && here.nearest.isEmpty && !here.marks.isEmpty)
}

@Test func theTracksNumbersStandApartAlongThem() throws {
    let tracks = try around(north(of: 41.7, metres: -20)).marks.filter { $0.kind == .track }
    #expect(tracks.map(\.label) == ["1", "2"])
    #expect(tracks[0].point.longitude < tracks[1].point.longitude)
}

@Test func whereTheDataDoesNotReachThereIsNothing() throws {
    #expect(try around(10, 20) == .nothing)
}

@Test(arguments: [Data(), Data("SZML\u{2}".utf8), file().dropLast(3)]) func aFileThatCantBeReadIsRefused(data: Data) {
    #expect(throws: (any Error).self) { try MapLayers(data: data) }
}

@Test func theAppsOwnCopyReadsAndCreditsItsSource() async throws {
    let layers = try #require(await MapLayers.builtIn.value)
    #expect(layers.credit.contains("OpenStreetMap") && layers.credit.contains("ODbL") && layers.date.count == 10)
    #expect(layers.lines.count > 10_000 && layers.marks.count > 3000)
    #expect(layers.around(Point(latitude: 10, longitude: 20)) == .nothing)
}

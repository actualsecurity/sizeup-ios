import Foundation
import Testing
@testable import SizeUpKit

private let here = Point(latitude: 10, longitude: 20)

/// A square of `side` metres whose middle is `east` metres from `here`.
private func square(east: Double, side: Double) -> [Point] {
    let metre = 1 / 111_320.0, half = side / 2, across = metre / cos(10 * .pi / 180)
    return [(-half, -half), (half, -half), (half, half), (-half, half)].map { (x: Double, y: Double) in
        Point(latitude: 10 + y * metre, longitude: 20 + (east + x) * across)
    }
}

struct MapDrawingTests {
    @Test func onlyTheHubsIdsLightABuilding() {
        let around = square(east: 0, side: 20), beside = square(east: 20, side: 20)
        let shapes = [OutlineShape(id: "a", kind: .building, rings: [around], number: ""), OutlineShape(id: "b", kind: .building, rings: [beside], number: "")]
        #expect(MapOutline.lit(MapOutlines(shapes: shapes, callBuildings: ["b"], credit: "")) == [[beside]])
        // (the point is in "a", and that is no reason to light it)
        #expect(MapOutline.lit(MapOutlines(shapes: shapes, callBuildings: [], credit: "")).isEmpty)
        #expect(MapOutline.lit(nil).isEmpty)
    }

    @Test func aTapTakesTheMostImportantMarkUnderItAndEveryMarkIsAtLeast44Points() {
        let boxes = [MapTap.Box(id: "hydrant", rank: .hydrant, x: 100, y: 100, width: 20, height: 20),
                     MapTap.Box(id: "call", rank: .call, x: 130, y: 100, width: 20, height: 20)]
        #expect(MapTap.hit(boxes, x: 79, y: 100) == "hydrant")
        #expect(MapTap.hit(boxes, x: 115, y: 100) == "call")
        #expect(MapTap.hit(boxes, x: 100, y: 130) == nil)
    }

    @Test func theCallTheRigsAndThePointsAreNeverLeftOut() {
        #expect(MapRank.call < .rig && MapRank.rig < .nearestHydrant && MapRank.nearestHydrant < .closure)
        #expect(MapRank.allCases.filter(\.isAlwaysShown) == [.call, .rig, .nearestHydrant, .sitePoint, .hydrant, .firehouse])
    }

    @Test(arguments: [MapLook.day, MapLook.night]) func theStyleHasStreetsAndBuildingsAndNoShopsOrHeights(look: MapLook) throws {
        let style = try #require(try JSONSerialization.jsonObject(with: MapStyle.json(look)) as? [String: Any])
        let layers = try #require(style["layers"] as? [[String: Any]])
        let drawn = Set(layers.compactMap { $0["source-layer"] as? String })
        #expect(drawn.isSuperset(of: ["transportation", "transportation_name", "building", "water"]))
        #expect(!drawn.contains("housenumber"))   // (numbers are written only in outlines)
        #expect(!drawn.contains("poi") && !layers.contains { $0["type"] as? String == "fill-extrusion" })
        let ids = layers.compactMap { $0["id"] as? String }
        #expect(Set(ids).count == ids.count && ids.contains(MapStyle.firstWords) && ids.contains(MapStyle.buildings))
    }

    /// The website's night map is one look at every zoom, and its railroad one thin dashed line.
    @Test func theNightLookIsTheSameAtEveryZoomAndTheRailroadOneDashedLine() throws {
        #expect(MapLook.night.far == MapLook.night.near)
        let style = try #require(try JSONSerialization.jsonObject(with: MapStyle.json(.night)) as? [String: Any])
        let layers = try #require(style["layers"] as? [[String: Any]])
        let rails = layers.filter { ($0["id"] as? String)?.hasPrefix("rail") == true }
        #expect(rails.count == 1)
        #expect((rails.first?["paint"] as? [String: Any])?["line-dasharray"] as? [Double] == [3, 2])
    }

    @Test func theStreetsCanComeFromAFileOnThePhone() throws {
        let data = MapStyle.json(.night, base: .file(URL(filePath: "/tmp/example.pmtiles")))
        let style = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let sources = try #require(style["sources"] as? [String: [String: String]])
        #expect(sources[MapStyle.source]?["url"] == "pmtiles://file:///tmp/example.pmtiles")
    }

    @Test func theLettersAreInTheApp() throws {
        let file = MapStyle.builtInGlyphs.replacingOccurrences(of: "{fontstack}", with: "Noto%20Sans%20Regular").replacingOccurrences(of: "{range}", with: "0-255")
        #expect(try Data(contentsOf: #require(URL(string: file))).count > 10_000)
    }
}

struct MapGlideTests {
    @Test func aMarkOnItsWayStopsWhereItIsGoing() {
        let there = Point(latitude: 11, longitude: 22)
        #expect(here.toward(there, by: 0.5) == Point(latitude: 10.5, longitude: 21))
        #expect(here.toward(there, by: 2) == there)
    }
}

struct GlideWayTests {
    private let corner = Point(latitude: 10, longitude: 20.001)
    private var street: [Point] { [Point(latitude: 10, longitude: 20), corner, Point(latitude: 10.001, longitude: 20.001)] }

    @Test func aMarkGoesRoundTheBendOfTheStreetThatWasAhead() {
        let there = Point(latitude: 10.0005, longitude: 20.001)
        let way = Glide.way(from: street[0], to: there, along: street)
        #expect(way == [street[0], corner, there])
        #expect(Glide.point(on: way, at: 1) == there)
        #expect(Glide.point(on: way, at: 0) == street[0])
    }

    @Test func aPlaceOffThatStreetIsGoneToStraight() {
        let there = Point(latitude: 10.0005, longitude: 20)
        #expect(Glide.way(from: street[0], to: there, along: street) == [street[0], there])
        #expect(Glide.way(from: street[0], to: there, along: []) == [street[0], there])
    }
}

struct MapHoseTests {
    @Test func theHoseEndsAtTheBuildingsWall() {
        func point(_ east: Double, _ north: Double) -> Point { Point(latitude: north / 1000, longitude: east / 1000) }
        let house = [point(-1, -1), point(1, -1), point(1, 1), point(-1, 1)]
        let way = MapOutline.way([point(5, -5), point(0, -5), point(0, 0)], upTo: house)
        #expect(way.count == 3 && way[2].metres(to: point(0, -1)) < 0.01)
        #expect(MapOutline.way([point(5, -5), point(3, -5)], upTo: house) == [point(5, -5), point(3, -5)])
    }
}

struct MapBesideTests {
    @Test func aLabelTakesTheFirstFreeSide() {
        let rig = MapTap.Box(id: "rig", rank: .rig, x: 100, y: 100, width: 40, height: 40)
        let right = MapTap.Box(id: "other", rank: .call, x: 150, y: 100, width: 40, height: 40)
        #expect(MapLabel.beside(rig, width: 40, height: 20, clearOf: []) == .init(x: 40))
        #expect(MapLabel.beside(rig, width: 40, height: 20, clearOf: [right]) == .init(x: -40))
    }

    @Test func itsOwnBoxNeverTakesASideFromALabel() {
        for tenth in 0..<200 {
            let x = 100 + Double(tenth) / 10.3
            let rig = MapTap.Box(id: "rig", rank: .rig, x: x, y: x, width: 29.7, height: 55.3)
            let pin = MapTap.Box(id: "call", rank: .call, x: x + 40, y: x, width: 41.6, height: 60)
            #expect(MapLabel.beside(rig, width: 71.3, height: 22, clearOf: [rig, pin]).x < 0)
        }
    }

    @Test func aTapOnRigsLyingTogetherMeansThemAll() {
        let rigs = ["one", "two"].map { MapTap.Box(id: $0, rank: .rig, x: 100, y: 100, width: 40, height: 40) }
        let far = MapTap.Box(id: "far", rank: .rig, x: 300, y: 100, width: 40, height: 40)
        #expect(MapTap.under(rigs + [far], x: 105, y: 100) == ["one", "two"])
        #expect(MapTap.hit(rigs + [far], x: 300, y: 100) == "far")
    }
}

@Test func aTapGoesToWhatIsDrawnOnTopAndAClosureIsUnderEveryMark() {
    let boxes = [MapRank.closure, .sitePoint, .hydrant, .firehouse].map { MapTap.Box(id: "\($0)", rank: $0, x: 100, y: 100, width: 40, height: 40) }
    #expect(MapTap.under(boxes, x: 100, y: 100) == ["sitePoint", "hydrant", "firehouse", "closure"])
}

@Test func aClosedStreetsLineLiesUnderTheHose() {
    #expect(MapGround.allCases == [.outlines, .building, .closures, .hose])
}

struct MapClosureTests {
    private let a = Point(latitude: 10, longitude: 20), b = Point(latitude: 10, longitude: 20.002), c = Point(latitude: 10.001, longitude: 20.002)

    private func closure(_ shape: MapClosure.Shape) -> MapClosure { MapClosure(id: "x", street: "Example Street", words: "Closed", isFull: true, shape: shape) }

    @Test func anAreaIsItsOutlineAndALineOfSeveralPartsKeepsThem() throws {
        #expect(closure(.area([[[a, b, c]]])).lines == [[a, b, c, a]])
        #expect(closure(.lines([[a, b], [c]])).lines == [[a, b]])
        #expect(closure(.point(a)).lines.isEmpty && closure(.point(a)).signAt == a)
        #expect(closure(.unplaced).signAt == nil)
        #expect(try #require(closure(.lines([[c, b], [a, b]])).signAt).metres(to: Point(latitude: 10, longitude: 20.001)) < 0.1)
    }
}

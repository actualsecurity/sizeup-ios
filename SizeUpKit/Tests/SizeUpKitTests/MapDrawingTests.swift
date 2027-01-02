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

/// A rig's layers change at one zoom. A mark in the layer under it only is a rig gone from the map close in, with its
/// name still written over the spot.
@Test func everyRigMarkIsDrawnByExactlyOneLayerAtEveryZoomItShows() {
    let cut = MapLookFile.shared.zooms.detail, pieces = MapBands.pieces(cutAt: cut)
    #expect(MapBands.areCut(.rig) && MapBands.areCut(.firehouse))
    // A rig anywhere, one in quarters, and a firehouse's chip farther out.
    for (from, upTo) in [(0, 24), (cut, 24), (0, cut)] {
        for zoom in stride(from: 0.0, to: 24, by: 0.1) {
            let drawing = pieces.filter { MapBands.holds($0.0, from: from, upTo: upTo) && zoom >= $0.0 && zoom < $0.1 }
            #expect(drawing.count == (zoom >= from && zoom < upTo ? 1 : 0), "shown \(from) to \(upTo), at \(zoom)")
        }
    }
}

struct MapPileTests {
    private func lies(_ a: MapTap.Box, on b: MapTap.Box) -> Bool {
        abs(a.x - b.x) < (a.width + b.width) / 2 - 0.01 && abs(a.y - b.y) < (a.height + b.height) / 2 - 0.01
    }

    /// Five rigs at a call, on one spot under the pin: live, estimated and old. Each one's words are read.
    @Test func labelsWithNoFreeSideGoOneBelowAnother() {
        let pin = MapTap.Box(id: "call", rank: .call, x: 100, y: 70, width: 44, height: 60)
        let rig = MapTap.Box(id: "rig", rank: .rig, x: 100, y: 100, width: 20, height: 40)
        // (what leaves no side free: something close on the left, on the right and underneath)
        let around = [(60.0, 100.0), (140, 100), (100, 130)].map { MapTap.Box(id: "near", rank: .hydrant, x: $0.0, y: $0.1, width: 40, height: 20) }
        var taken = [pin, rig] + around, placed: [MapTap.Box] = []
        for number in 0..<3 {
            let move = MapLabel.beside(rig, width: 70, height: 20, clearOf: taken)
            let label = MapTap.Box(id: "tag:\(number)", rank: .rig, x: rig.x + move.x, y: rig.y + move.y, width: 70, height: 20)
            #expect(!taken.contains { lies(label, on: $0) }, "label \(number)")
            (taken, placed) = (taken + [label], placed + [label])
        }
        #expect(placed.map(\.x) == [100, 100, 100], "the rig's own place, straight below")
        // Four points between two labels.
        #expect(placed[1].y - placed[0].y == 24 && placed[2].y - placed[1].y == 24)
    }

    @Test func aLabelKeepsSixPointsUnderThePin() {
        let pin = MapTap.Box(id: "call", rank: .call, x: 100, y: 70, width: 200, height: 60)
        let rig = MapTap.Box(id: "rig", rank: .rig, x: 100, y: 100, width: 20, height: 20)
        let move = MapLabel.beside(rig, width: 40, height: 20, clearOf: [rig, pin])
        #expect(rig.y + move.y - 10 >= pin.y + 30 + 6)
    }

    /// A call about 40 points from a firehouse: the pin's head goes to a side that leaves the firehouse, and the codes
    /// written under it, where they are.
    @Test func thePinsHeadGivesWayToAFirehouse() {
        let house = MapTap.Box(id: "firehouse", rank: .firehouse, x: 100, y: 60, width: 56, height: 44)
        func box(_ side: PinSide) -> MapTap.Box { side.box(x: 100, y: 100, wide: 44, long: 60) }
        #expect(lies(box(.above), on: house))
        let side = PinSide.free(tip: { _ in (100, 100) }, wide: 44, long: 60, clearOf: [house])
        #expect(side != .above && !lies(box(side), on: house))
    }
}

@Test func aFirehousesNameNeverStandsOnTheCodesOfItsRigsSent() {
    #expect(FirehouseName.sides(isSending: false) == [.right, .left, .below, .above])
    #expect(FirehouseName.sides(isSending: true) == [.right, .below, .above])
}

/// Old rigs in a row, their codes on their roofs. An age alone always reads as its own rig's: anywhere else it names it.
@Test func anAgeAwayFromItsRigSaysWhichRigItIs() {
    var named = 0, plain = 0
    for apart in stride(from: 25.0, through: 50, by: 5) {
        let rigs = (0..<4).map { MapTap.Box(id: "rig\($0)", rank: .rig, x: 100 + Double($0) * apart, y: 100, width: 16, height: 30) }
        let pin = MapTap.Box(id: "call", rank: .call, x: 100 + 1.5 * apart, y: 45, width: 44, height: 60)
        var taken = rigs + [pin]
        for rig in rigs {
            let placed = MapLabel.aged(rig, bare: (44, 18), named: (80, 18), clearOf: taken, rigs: rigs)
            let width = placed.isNamed ? 80.0 : 44
            let tag = MapTap.Box(id: "tag:" + rig.id, rank: .rig, x: rig.x + placed.move.x, y: rig.y + placed.move.y, width: width, height: 18)
            #expect(!taken.contains { abs(tag.x - $0.x) < (tag.width + $0.width) / 2 - 0.01 && abs(tag.y - $0.y) < (tag.height + $0.height) / 2 - 0.01 },
                    "\(rig.id) at \(apart)")
            if placed.isNamed {
                named += 1
            } else {
                plain += 1
                // (touching its own rig, and clear of every other)
                #expect(abs(placed.move.x) == (rig.width + 44) / 2 || abs(placed.move.y) == (rig.height + 18) / 2)
                for other in rigs where other.id != rig.id {
                    #expect(abs(tag.x - other.x) >= (44 + other.width) / 2 + 4 || abs(tag.y - other.y) >= (18 + other.height) / 2 + 4,
                            "\(rig.id)'s age beside \(other.id) at \(apart)")
                }
            }
            taken.append(tag)
        }
    }
    #expect(named > 0 && plain > 0)
}

import MapLibre
import SizeUpKit
import SwiftUI

/// One mark on a map, as the call's map and the Map page both give it.
struct MapMark: Equatable {
    let id: String
    let rank: MapRank
    let look: MarkLook
    var point: Point
    var title = ""
    var detail = ""
    /// For VoiceOver.
    var spoken = ""
    /// Among those of its rank, the lower is kept when two would cover each other.
    var order = 0.0
    /// The zooms it shows between.
    var from = 0.0
    var upTo = 24.0
    /// Moves to a new place smoothly.
    var glides = false
    /// The street on from `point`, for the way to the next one.
    var ahead: [Point] = []
    /// A rig: drawn as a vehicle, with its code on it or beside it, and `look` is not used.
    var rig: RigSign? = nil
    /// A rig in quarters, drawn in its bay in front of its firehouse's sign (`Bays`). `point` is the firehouse's.
    var isInBay = false
    /// Its firehouse's `out`: which way the noses of the rigs in quarters point.
    var out: Double? = nil
    /// A hazard, a shutoff, a connection, a key box or a hydrant out of service: its sign is the one shown of a stack.
    var isHazard = false
}

struct RigSign: Equatable {
    let kind: VehicleKind
    let code: String
    /// Several estimated to one spot share a mark: their codes.
    var codes: [String] = []
    var names: [String] { codes.isEmpty ? [code] : codes }
    let state: MarkLook.RigState
    /// Degrees true; nil when there is none: then it stands upright.
    let heading: Double?
    var isOnScene = false

    /// Out on the road with its place coming in as it goes.
    var isMoving: Bool { state == .run && !isOnScene }

    /// Its place is not the rig's word of now: old, or estimated.
    var isOld: Bool {
        switch state {
        case .stale, .estimated: true
        case .run, .other, .outOfService: false
        }
    }

    /// Which lies over which: old and estimated at the bottom, then idle, on scene, responding.
    var layer: Double {
        switch drawnAs {
        case .responding: 3
        case .onScene: 2
        case .idle, .outOfService: 1
        case .stale, .estimated: 0
        }
    }

    var drawnAs: MapVehicle.State {
        switch state {
        case .run: .responding
        case .other: isOnScene ? .onScene : .idle
        case .stale: .stale
        case .estimated: .estimated
        case .outOfService: .outOfService
        }
    }
}

/// Everything drawn on a map.
struct MapScene {
    /// What VoiceOver calls the map.
    var name: String
    var said = ""
    var marks: [MapMark] = []
    /// Where what is picked stands, on a page whose card goes with it.
    var pickedAt: Point? = nil
    /// The least hose, hydrant first.
    var lay: [Point] = []
    /// Red rings that pulse under the rigs responding: a layer of their own. Off.
    var hasRings = MapScene.ringsAreOn
    static let ringsAreOn = false
    var closures: [MapClosure] = []
    /// The call whose building is outlined, and its address: what says which side is A.
    var ofCall: Point? = nil
    var address = ""
    /// From the hub; without them no building is lit and no side is lettered.
    var outlines: MapOutlines? = nil
    /// VoiceOver's actions on the map as a whole: a name and what it picks.
    var actions: [(name: String, pick: String)] = []
}

/// Draws a scene with MapLibre's own layers, so that labels and icons make room for each other.
@MainActor final class MapCanvas: NSObject, @preconcurrency MLNMapViewDelegate, UIGestureRecognizerDelegate {
    /// A mark's id, or nil for a tap on nothing.
    var onPick: (String?) -> Void = { _ in }
    /// A tap on rigs lying together: their marks' ids. Without it the map only says which they are.
    var onPickSeveral: (([String]) -> Void)?
    var onMoved: () -> Void = {}
    /// What is in view, once it has stopped moving: for what is asked for by area.
    var onSettled: (MapArea, Double) -> Void = { _, _ in }
    /// A tap says what a mark is, on the map itself.
    var saysWhatIsTapped = true
    /// A call's map: a closure's sign never gives way.
    var isOfCall = false
    /// The person moved the map: leave it where they put it.
    var isTheirs = false

    private weak var map: FramedMap?
    private var scene = MapScene(name: "")
    private var isDark = false
    /// Where the streets come from just now.
    private var streets = MapBase.internet
    /// The same in a word: for the proof with no network.
    var base: String { streets == .internet ? "internet" : String(streets.url.suffix(32)) }
    private var reduceMotion = false
    private var isStyled = false
    /// Where each gliding mark is drawn just now, and its way to where it belongs.
    private var at: [String: Point] = [:]
    private var glides: [String: (way: [Point], since: CFTimeInterval)] = [:]
    private var link: CADisplayLink?
    /// The lit building's outsides, as drawn; nil: not drawn yet.
    private var lit: [[Point]]?
    /// Its sides' letters, looked for once for a building and its address, when the streets are there to say which is A.
    private var letters: [MapSides.Letter] = []
    private var lettersFor: String?
    private var isAwaitingStreets = false
    private var drawnOutlines: MapOutlines??
    /// What each source was last handed, and the pictures it names.
    private var sent: [String: String] = [:]
    private var used: [String: Set<String>] = [:]
    /// Each stack's members by the id of the one shown, and those not drawn for themselves.
    private var stacks: [String: [String]] = [:]
    private var hidden: Set<String> = []
    private var pinSides: [String: PinSide] = [:]
    /// Points standing beside a hydrant they would lie on, in points of the screen.
    private var aside: [String: CGVector] = [:]
    /// When each gliding mark was last heard of.
    private var heard: [String: CFTimeInterval] = [:]
    /// Rig pictures being drawn, and what each rig wore before.
    private var drawing: Set<MarkLook> = []
    private var worn: [String: MarkLook] = [:]
    private var iconScale = 1.0
    private var spoken: [String: MarkElement] = [:]
    private var whole: UIAccessibilityElement?
    /// Beats the rings under the rigs that are responding.
    private var pulse: CADisplayLink?
    private var images: [MarkLook: String] = [:]
    private var imageCount = 0
    private var bubble: UIStackView?
    private var bubbleAt: [String] = []
    private let credit = UILabel()
    /// Said when no streets have come: the marks are drawn all the same.
    private let missing = UILabel()
    /// The rigs in quarters, as `Bays` has set them out, and the way out of each firehouse once its street is known.
    private var bays: [String: (at: Bays.Spot, heading: Double)] = [:]
    /// Kept between a firehouse's middle and the nearest tail: its sign, and the ring round it when picked.
    private static let clearOfSign = 26.0
    /// The person's own move is going on.
    private var isMoving = false
    private var streetCheck: Task<Void, Never>?

    private static let buildingSource = "call-building", laySource = "hose", closureSource = "closures",
                       outlineSource = "outlines", numberSource = "numbers", sideSource = "sides",
                       tagSource = "rig-tags", ringSource = "rig-rings"

    func make(isDark: Bool) -> FramedMap {
        self.isDark = isDark
        streets = MapBaseStore.current()
        let map = FramedMap(frame: .zero, styleJSON: Self.style(isDark, streets))
        self.map = map
        map.delegate = self
        map.canvas = self
        map.allowsRotating = false
        map.allowsTilting = false
        map.logoView.isHidden = true
        map.attributionButton.isHidden = true             // (the credit is written on the map itself, always)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        for other in map.gestureRecognizers ?? [] where (other as? UITapGestureRecognizer)?.numberOfTapsRequired ?? 0 > 1 {
            tap.require(toFail: other)
        }
        tap.delegate = self
        map.addGestureRecognizer(tap)
        credit.font = .systemFont(ofSize: 10, weight: .medium)
        credit.numberOfLines = 2
        credit.isUserInteractionEnabled = false
        credit.translatesAutoresizingMaskIntoConstraints = false
        map.addSubview(credit)
        NSLayoutConstraint.activate([credit.leadingAnchor.constraint(equalTo: map.leadingAnchor, constant: 6),
                                     credit.bottomAnchor.constraint(equalTo: map.bottomAnchor, constant: -4),
                                     credit.trailingAnchor.constraint(lessThanOrEqualTo: map.trailingAnchor, constant: -6)])
        missing.font = .preferredFont(forTextStyle: .headline)
        missing.text = " " + String(localized: "Map not available") + " "
        missing.isHidden = true
        missing.isAccessibilityElement = false
        missing.translatesAutoresizingMaskIntoConstraints = false
        map.addSubview(missing)
        NSLayoutConstraint.activate([missing.leadingAnchor.constraint(equalTo: map.leadingAnchor, constant: 6),
                                     missing.bottomAnchor.constraint(equalTo: credit.topAnchor, constant: -6)])
        writeCredit()
        watchForStreets()
        adoptStyle()
        // (taken off by itself when this canvas goes)
        NotificationCenter.default.addObserver(self, selector: #selector(filesChanged), name: .mapDataChanged, object: nil)
        takeUpNewFiles()
        return map
    }

    /// Told off the main thread, by whoever fetched.
    @objc private nonisolated func filesChanged() {
        Task { @MainActor [weak self] in self?.takeUpNewFiles() }
    }

    /// A new base map is drawn where the view stands (a new style keeps the camera).
    private func takeUpNewFiles() {
        Task { [weak self] in
            await MapBaseStore.refresh()
            guard let self, let map else { return }
            show(scene, isDark: isDark, reduceMotion: reduceMotion, on: map)
            settled()
        }
    }

    private func settled() {
        guard let map, !map.bounds.isEmpty else { return }
        let box = map.visibleCoordinateBounds
        onSettled(MapArea(south: box.sw.latitude, west: box.sw.longitude, north: box.ne.latitude, east: box.ne.longitude), map.zoomLevel)
    }

    private static func style(_ isDark: Bool, _ base: MapBase) -> String {
        String(decoding: MapStyle.json(isDark ? .night : .day, base: base, aerial: MapStyle.aerial), as: UTF8.self)
    }

    /// A style given as text can be loaded before the map has anyone to tell: then nobody says it is ready.
    private func adoptStyle() {
        if !isStyled, let map, let style = map.style { mapView(map, didFinishLoading: style) }
    }

    func show(_ new: MapScene, isDark: Bool, reduceMotion: Bool, on map: FramedMap) {
        adoptStyle()
        self.reduceMotion = reduceMotion
        let isDrawn = new.marks != scene.marks || new.lay != scene.lay || new.closures != scene.closures
            || new.ofCall != scene.ofCall || new.outlines != scene.outlines || new.hasRings != scene.hasRings
        glide(to: new.marks)
        let isNewCall = new.ofCall != scene.ofCall
        let isNewList = Set(new.marks.map(\.id)) != Set(scene.marks.map(\.id))
        scene = new
        let base = MapBaseStore.current()
        if isDark != self.isDark || base != streets {
            (self.isDark, streets) = (isDark, base)
            (isStyled, missing.isHidden) = (false, true)
            watchForStreets()
            map.styleJSON = Self.style(isDark, base)
        } else if isDrawn, isStyled {
            draw()
        }
        writeCredit()
        if isNewCall { watchForStreets() }
        if isNewList { UIAccessibility.post(notification: .layoutChanged, argument: nil) }
    }

    private func writeCredit() {
        credit.text = " " + [MapStyle.credit, scene.outlines?.credit].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ") + " "
        credit.textColor = isDark ? .lightGray : .darkGray
        credit.backgroundColor = isDark ? .black : .white
        (missing.textColor, missing.backgroundColor) = (isDark ? .white : .black, credit.backgroundColor)
    }

    // MARK: Layers

    /// A layer of marks: those of one rank that show between the same zooms.
    private struct Band {
        let rank: MapRank
        let from, upTo: Double
        var name: String { "marks-\(rank.rawValue)-\(Int(from * 10))" }

        func has(_ mark: MapMark) -> Bool {
            guard mark.rank == rank else { return false }
            // (these ranks' bands cut the zooms into pieces: a mark is in each piece it shows in)
            if MapBands.areCut(rank) { return MapBands.holds(from, from: mark.from, upTo: mark.upTo) }
            return Self.of(mark)?.from == from
        }

        static func of(_ mark: MapMark) -> Band? { all.last { $0.rank == mark.rank && $0.from <= mark.from } }

        /// The most important first.
        static let all: [Band] = MapRank.allCases.flatMap { rank in
            let file = MapLookFile.shared.zooms
            // (a firehouse's chip farther out and its rigs close in)
            let zooms: [(Double, Double)] = switch rank {
            case .firehouse, .rig: MapBands.pieces(cutAt: file.detail)
            // (each zoom once, in order: two layers of one name end the app)
            case .layer: Set([0, file.exits, file.mileposts, file.tenths, file.tracks, file.poles]).sorted().map { ($0, 24) }
            case .sitePoint: [(0, 24), (file.sitePoints, 24), (file.callPoints, 24)]
            case .hydrant: [(0, file.hydrantClass), (file.hydrantClass, file.hose), (file.hose, 24)]
            case .nearestHydrant: [(0, file.hose), (file.hose, 24)]
            default: [(0, 24)]
            }
            return zooms.map { Band(rank: rank, from: $0.0, upTo: $0.1) }
        }
    }

    /// A value going from one to another as the streets change their look.
    private static func changing(_ values: [Double]) -> NSExpression {
        let look = MapLookFile.shared
        return NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)",
                     [look.change.from: values[0], look.change.to: values[1]])
    }

    private static func constant(_ value: Any) -> NSExpression { NSExpression(forConstantValue: value) }

    func mapView(_ map: MLNMapView, didFinishLoading style: MLNStyle) {
        isStyled = true
        // (told twice about one style: it has its layers already)
        guard style.source(withIdentifier: Self.buildingSource) == nil else { return }
        (images, lit, letters, lettersFor, drawnOutlines) = ([:], nil, [], nil, nil)
        (sent, used, iconScale) = ([:], [:], 1)
        let look = isDark ? MapLook.night : MapLook.day
        let file = MapLookFile.shared, widths = file.widths
        let red = UIColor(hex: file.colors.call)
        // (on the ground, under the street names)
        let words = style.layer(withIdentifier: MapStyle.firstWords)
        func ground(_ layer: MLNStyleLayer) {
            if let words { style.insertLayer(layer, below: words) } else { style.addLayer(layer) }
        }
        for part in MapGround.allCases {
            switch part {
            case .outlines:
                // (what the hub says stands there, over what the tiles say)
                let outlines = source(Self.outlineSource, style)
                let shapes = MLNFillStyleLayer(identifier: "outline-fill", source: outlines)
                func between(_ far: String, _ near: String) -> NSExpression {
                    let zooms: [Double: UIColor] = [file.change.from: UIColor(hex: far), file.change.to: UIColor(hex: near)]
                    return NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)", zooms)
                }
                shapes.fillColor = between(look.far.building, look.near.building)
                shapes.predicate = NSPredicate(format: "wall == 0")
                // (buildings come in from 15, ours and the streets' own alike)
                let zooms = [file.zooms.buildings: 0, file.zooms.buildingsFull: 1]
                let fading = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)", zooms)
                shapes.fillOpacity = fading
                shapes.minimumZoomLevel = Float(file.zooms.buildings)
                ground(shapes)
                let edges = line("outline-line", outlines, UIColor(hex: look.near.buildingEdge), width: Self.constant(widths.outlineLine))
                edges.lineColor = between(look.far.buildingEdge, look.near.buildingEdge)
                edges.lineOpacity = fading
                edges.minimumZoomLevel = Float(file.zooms.buildings)
                ground(edges)
            case .building:
                let building = source(Self.buildingSource, style)
                let fill = MLNFillStyleLayer(identifier: "call-building-fill", source: building)
                fill.fillColor = Self.constant(red)
                fill.fillOpacity = Self.changing(file.callBuildingOpacity)
                ground(fill)
                ground(line("call-building-line", building, red, width: Self.changing(widths.callBuildingLine)))
            case .closures:
                let closed = source(Self.closureSource, style)
                // (white on a white street can't be seen: by day a grey edge round the white)
                if !isDark { ground(line("closed-edge", closed, UIColor(hex: "#6B7280"), width: Self.constant(widths.closureRim + 2.5))) }
                ground(line("closed-rim", closed, .white, width: Self.constant(widths.closureRim)))
                for (name, isFull, width, dash) in [("closed-full", 1, widths.closureFull, [0.9, 0.7]), ("closed-part", 0, widths.closurePart, [0.6, 1.4])] {
                    let layer = line(name, closed, UIColor(hex: file.colors.closure), width: Self.constant(width))
                    layer.predicate = NSPredicate(format: "full == %d", isFull)
                    layer.lineCap = Self.constant("butt")
                    layer.lineDashPattern = Self.constant(dash)
                    ground(layer)
                }
            case .hose:
                let hose = source(Self.laySource, style)
                for layer in [line("hose-rim", hose, isDark ? .black : .white, width: Self.changing(widths.hoseRim)),
                              line("hose-line", hose, UIColor(hex: file.colors.hose), width: Self.changing(widths.hose))] {
                    layer.minimumZoomLevel = Float(file.zooms.hose)
                    ground(layer)
                }
            }
        }

        let numbers = MLNSymbolStyleLayer(identifier: Self.numberSource, source: source(Self.numberSource, style))
        numbers.text = NSExpression(forKeyPath: "number")
        numbers.textFontNames = Self.constant(["Noto Sans Bold"])
        numbers.textFontSize = Self.changing(file.text.houseNumber)
        numbers.textColor = Self.constant(UIColor(hex: look.near.houseNumber))
        numbers.textHaloColor = Self.constant(UIColor(hex: look.near.halo))
        numbers.textHaloWidth = Self.constant(1.3)
        numbers.minimumZoomLevel = Float(file.zooms.houseNumbers)
        style.addLayer(numbers)

        let beating = source(Self.ringSource, style)
        for number in 0...1 {
            let ring = MLNCircleStyleLayer(identifier: "rig-ring-\(number)", source: beating)
            ring.circleColor = Self.constant(red)
            ring.circleOpacity = Self.constant(number == 0 ? 0.14 : 0)
            ring.circleStrokeColor = Self.constant(red)
            ring.circleStrokeWidth = Self.constant(number == 0 ? 3 : 2)
            ground(ring)
        }
        // (the letters of the building's sides lie under every mark)
        let sides = MLNSymbolStyleLayer(identifier: Self.sideSource, source: source(Self.sideSource, style))
        sides.iconImageName = NSExpression(forKeyPath: "image")
        sides.iconAllowsOverlap = Self.constant(true)
        sides.iconIgnoresPlacement = Self.constant(true)
        sides.minimumZoomLevel = Float(file.zooms.sides)
        style.addLayer(sides)

        // (the least important first: what is added later lies on top, and is placed before what is under it)
        // (added first, so lowest: a closure's sign is under every other mark, on both maps)
        let bands = Band.all.reversed().filter { $0.rank == .closure } + Band.all.reversed().filter { $0.rank != .closure }
        for band in bands {
            let layer = MLNSymbolStyleLayer(identifier: band.name, source: source(band.name, style))
            layer.iconImageName = NSExpression(forKeyPath: "image")
            layer.symbolSortKey = NSExpression(forKeyPath: "sort")
            layer.iconAllowsOverlap = Self.constant(band.rank.isAlwaysShown || isOfCall && band.rank == .closure)
            layer.minimumZoomLevel = Float(band.from)
            layer.maximumZoomLevel = Float(band.upTo)
            // (the call's pin has its tip on its place, its head to whichever side is free; smaller zoomed out)
            if band.rank == .call {
                layer.iconAnchor = NSExpression(forKeyPath: "anchor")
                let zooms = [file.zooms.pinGrows: widths.pinScale[0], file.zooms.pinGrown: widths.pinScale[1]]
                layer.iconScale = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)", zooms)
            }
            // (a hydrant's words stand to one side of the sign that is on the place)
            // (and a point that would lie on a hydrant stands beside it)
            if Self.isOffset(band.rank) { layer.iconOffset = NSExpression(forKeyPath: "offset") }
            if band.rank == .firehouse { Self.name(layer, isDark: isDark, isByRigs: band.from > 0) }
            if band.rank == .rig {
                // (turned by the map, so that one picture serves every heading)
                layer.iconRotation = NSExpression(forKeyPath: "heading")
                layer.iconRotationAlignment = Self.constant("map")
                // (a picture has clear room about the rig: nothing gives way to it)
                layer.iconIgnoresPlacement = Self.constant(true)
            }
            style.addLayer(layer)
        }
        // (the rigs' codes where they aren't on a roof, over every mark)
        let tags = MLNSymbolStyleLayer(identifier: Self.tagSource, source: source(Self.tagSource, style))
        tags.iconImageName = NSExpression(forKeyPath: "image")
        tags.iconAllowsOverlap = Self.constant(true)
        tags.iconIgnoresPlacement = Self.constant(true)
        style.addLayer(tags)
        // (but the call's pin, which nothing lies over)
        for band in Band.all where band.rank == .call {
            guard let layer = style.layer(withIdentifier: band.name) else { continue }
            style.removeLayer(layer)
            style.addLayer(layer)
        }
        draw()
    }

    private func source(_ name: String, _ style: MLNStyle) -> MLNShapeSource {
        if let source = style.source(withIdentifier: name) as? MLNShapeSource { return source }
        let source = MLNShapeSource(identifier: name, shape: nil, options: nil)
        style.addSource(source)
        return source
    }

    private func line(_ name: String, _ source: MLNShapeSource, _ color: UIColor, width: NSExpression) -> MLNLineStyleLayer {
        let line = MLNLineStyleLayer(identifier: name, source: source)
        line.lineColor = Self.constant(color)
        line.lineWidth = width
        line.lineCap = Self.constant("round")
        line.lineJoin = Self.constant("round")
        return line
    }

    // MARK: Drawing

    private func draw() {
        guard let map, let style = map.style else { return }
        var closed: [MLNShape & MLNFeature] = []
        for closure in scene.closures {
            for points in closure.lines {
                let line = Self.polyline(points)
                line.attributes = ["full": closure.isFull ? 1 : 0]
                closed.append(line)
            }
        }
        set(Self.closureSource, closed, style, key: "\(scene.closures)")
        // (not again because a rig moved)
        if drawnOutlines != .some(scene.outlines) {
            drawnOutlines = .some(scene.outlines)
            drawOutlines(style)
        }
        drawBuilding()
        label()
    }

    private static func polyline(_ points: [Point]) -> MLNPolylineFeature {
        var coordinates = points.map(\.coordinate)
        return MLNPolylineFeature(coordinates: &coordinates, count: UInt(coordinates.count))
    }

    /// The first ring is the outside, any others are holes.
    private static func polygon(_ rings: [[Point]]) -> MLNPolygonFeature? {
        var outside = rings.first?.map(\.coordinate) ?? []
        guard outside.count > 2 else { return nil }
        let holes = rings.dropFirst().map { ring in
            var coordinates = ring.map(\.coordinate)
            return MLNPolygon(coordinates: &coordinates, count: UInt(coordinates.count))
        }
        return MLNPolygonFeature(coordinates: &outside, count: UInt(outside.count), interiorPolygons: holes)
    }

    private func drawOutlines(_ style: MLNStyle) {
        var shapes: [MLNShape & MLNFeature] = [], numbers: [MLNShape & MLNFeature] = []
        for shape in scene.outlines?.shapes ?? [] {
            if shape.kind == .wall {
                guard let points = shape.rings.first, points.count > 1 else { continue }
                let line = Self.polyline(points)
                line.attributes = ["wall": 1]
                shapes.append(line)
                continue
            }
            guard let polygon = Self.polygon(shape.rings), let ring = shape.rings.first else { continue }
            polygon.attributes = ["wall": 0]
            shapes.append(polygon)
            // (inside the outline, where the hub doesn't say: the middle of its corners)
            let middle = Point(latitude: ring.map(\.latitude).reduce(0, +) / Double(ring.count),
                               longitude: ring.map(\.longitude).reduce(0, +) / Double(ring.count))
            for number in shape.numbers {
                let point = MLNPointFeature()
                point.coordinate = (number.at ?? middle).coordinate
                point.attributes = ["number": number.label]
                numbers.append(point)
            }
        }
        set(Self.outlineSource, shapes, style)
        set(Self.numberSource, numbers, style)
    }

    private func drawMarks(_ band: Band, _ style: MLNStyle) {
        set(band.name, marks.filter { band.has($0) && !hidden.contains($0.id) }.map { mark in
            let point = MLNPointFeature()
            point.coordinate = place(of: mark).coordinate
            var attributes: [String: Any] = ["id": mark.id, "sort": mark.order]
            if band.rank == .firehouse {
                attributes["name"] = mark.title
                (attributes["anchor"], attributes["beside"]) = nameSide(of: mark)
            }
            if let rig = mark.rig {
                attributes["heading"] = heading(rig, id: mark.id)
                // (until its picture is drawn it wears the one it had)
                let wears = look(of: mark)
                if let name = image(wears, style) {
                    worn[mark.id] = wears
                    attributes["image"] = name
                } else if let name = worn[mark.id].flatMap({ images[$0] }) {
                    attributes["image"] = name
                }
            } else {
                attributes["image"] = image(look(of: mark), style)
            }
            if band.rank == .call { attributes["anchor"] = Self.anchor(pinSides[mark.id] ?? .above) }
            if Self.isOffset(band.rank) {
                let beside = aside[mark.id] ?? .zero
                attributes["offset"] = [Double(shift(of: mark) + beside.dx), Double(beside.dy)]
            }
            point.attributes = attributes
            return point
        }, style)
    }

    /// The sign's size and the name beside it, as on the website (map-style.js).
    private static func name(_ layer: MLNSymbolStyleLayer, isDark: Bool, isByRigs: Bool) {
        func growing(_ stops: [Double: Double]) -> NSExpression {
            NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)", stops)
        }
        layer.iconScale = growing([11: 0.75, 14: 1, 18: 1.25])
        layer.text = NSExpression(forKeyPath: "name")
        layer.textFontNames = constant(["Noto Sans Bold"])
        layer.textFontSize = growing([11: 11, 14: 13.5, 18: 16])
        layer.textColor = constant(UIColor(hex: isDark ? "#D6DADF" : MapLook.day.near.words))
        layer.textHaloColor = constant(UIColor(hex: isDark ? "#15181B" : MapLook.day.near.halo))
        layer.textHaloWidth = constant(1.8)
        // (by its rigs: on the side of the sign away from them)
        if isByRigs {
            layer.textAnchor = NSExpression(forKeyPath: "anchor")
            layer.textOffset = NSExpression(forKeyPath: "beside")
        } else {
            layer.textVariableAnchor = anchors(isSending: false)
            layer.textRadialOffset = constant(1.25)
        }
        layer.textJustification = constant("auto")
        layer.maximumTextWidth = constant(10)
        layer.textOptional = constant(true)
    }

    /// (an anchor is the side of the words that is at the sign: anchored left, they stand to its right)
    private static func anchors(isSending: Bool) -> NSExpression {
        let sides = FirehouseName.sides(isSending: isSending).map { side -> MLNTextAnchor in
            switch side {
            case .right: .left
            case .left: .right
            case .below: .top
            case .above: .bottom
            }
        }
        return constant(sides.map { NSValue(mlnTextAnchor: $0) })
    }

    private static func isOffset(_ rank: MapRank) -> Bool {
        rank == .hydrant || rank == .nearestHydrant || rank == .sitePoint || rank == .firehouse
    }

    private static func anchor(_ side: PinSide) -> String {
        switch side {
        case .above: "bottom"
        case .below: "top"
        case .left: "right"
        case .right: "left"
        }
    }

    /// Where a mark is drawn: where it is, whatever else is there. Only the call's pin, when its building is lit, has its
    /// tip on the building's edge on the side its head is, so that the building and its number can still be seen.
    private func place(of mark: MapMark) -> Point {
        if let bay = bays[mark.id], let map {
            let sign = map.convert(mark.point.coordinate, toPointTo: map)
            let there = map.convert(CGPoint(x: sign.x + bay.at.x, y: sign.y + bay.at.y), toCoordinateFrom: map)
            return Point(latitude: there.latitude, longitude: there.longitude)
        }
        if mark.rank == .call { return tip(of: mark, pinSides[mark.id] ?? .above) }
        return at[mark.id] ?? mark.point
    }

    private func tip(of mark: MapMark, _ side: PinSide) -> Point {
        guard mark.point == scene.ofCall, let ring = lit?.first, !ring.isEmpty else { return mark.point }
        let north = ring.map(\.latitude), east = ring.map(\.longitude)
        let (south, top, west, right) = (north.min() ?? 0, north.max() ?? 0, east.min() ?? 0, east.max() ?? 0)
        return switch side {
        case .above: Point(latitude: top, longitude: mark.point.longitude)
        case .below: Point(latitude: south, longitude: mark.point.longitude)
        case .left: Point(latitude: (south + top) / 2, longitude: west)
        case .right: Point(latitude: (south + top) / 2, longitude: right)
        }
    }

    /// An engine's length on the screen at this zoom, before it shrinks farther out.
    private var engine: Double {
        let metres = map.map { $0.metersPerPoint(atLatitude: $0.centerCoordinate.latitude) }
        return Double(MapVehicle.engineLength(metersPerPoint: metres))
    }

    /// How much of its full size a rig has at this zoom.
    private var rigScale: Double { VehicleScale.shared.screenScale(zoom: map?.zoomLevel ?? 99) }

    /// The length the pictures in use were drawn for.
    private var pictureLength: Int { Int(VehicleScale.picture(for: engine).length) }

    private func heading(_ rig: RigSign, id: String) -> Double { (bays[id]?.heading ?? rig.heading ?? 0).truncatingRemainder(dividingBy: 360) }

    /// The rigs in quarters set out in front of their firehouses, at this zoom's size.
    private func park(_ shown: [MapMark]) {
        bays = [:]
        guard map != nil else { return }
        let length = CGFloat(engine), scale = rigScale
        for marks in Dictionary(grouping: shown.filter { $0.isInBay && $0.rig != nil }, by: \.point).values {
            let door = marks[0].out ?? 0
            let rigs = marks.map { mark in
                let size = MapVehicle.size(mark.rig!.kind, length: length)
                return Bays.Rig(id: mark.id, width: Double(size.width) * scale, length: Double(size.height) * scale)
            }
            for (id, spot) in Bays.place(rigs, heading: door, clear: Self.clearOfSign) { bays[id] = (spot, door) }
        }
    }

    /// Where a firehouse's name stands with its rigs out: on the side away from their noses.
    private static func isSending(_ mark: MapMark) -> Bool {
        if case .firehouse(_, _, let away) = mark.look { !away.isEmpty } else { false }
    }

    private func nameSide(of sign: MapMark) -> (String, [Double]) {
        // (to the right without a row: what was sent is written on the left)
        let turn = (sign.out ?? 270) * .pi / 180
        let (x, y) = (sin(turn), -cos(turn))
        if abs(y) >= abs(x) { return y >= 0 ? ("bottom", [0, -1.4]) : ("top", [0, 1.4]) }
        // (never over the codes of rigs sent, which are on the left)
        if x >= 0, Self.isSending(sign) { return ("top", [0, 1.4]) }
        return x >= 0 ? ("right", [-1.5, 0]) : ("left", [1.5, 0])
    }

    /// Whether its code is read off the roof: at every zoom, where it fits there; else a label stands beside it.
    private func hasCodeOnRoof(_ rig: RigSign, id: String) -> Bool {
        rig.names.count == 1 && stacks[id] == nil && MapVehicle.showsNumber(rig.code, rig.kind, length: CGFloat(pictureLength))
    }

    private func look(of mark: MapMark) -> MarkLook {
        if case .call(let kind, let isQuiet, _) = mark.look, mark.rig == nil { return .call(kind, isQuiet: isQuiet, side: pinSides[mark.id] ?? .above) }
        guard let rig = mark.rig else { return mark.look }
        let isOnRoof = hasCodeOnRoof(rig, id: mark.id), turn = (heading(rig, id: mark.id) + 360).truncatingRemainder(dividingBy: 360)
        return .vehicle(rig.kind, rig.drawnAs, code: isOnRoof ? rig.code : nil, length: pictureLength, isSmall: rigScale < 0.6,
                        isOver: isOnRoof && turn > 180)
    }

    private var pinScale: CGFloat {
        let zooms = MapLookFile.shared.zooms, scale = MapLookFile.shared.widths.pinScale
        let part = ((map?.zoomLevel ?? 0) - zooms.pinGrows) / (zooms.pinGrown - zooms.pinGrows)
        return scale[0] + (scale[1] - scale[0]) * min(1, max(0, part))
    }

    /// What a mark takes up: a rig less than its picture.
    private func size(of mark: MapMark) -> CGSize {
        guard let rig = mark.rig else {
            let size = look(of: mark).image(isDark: isDark).size, scale = mark.rank == .call ? pinScale : 1
            return CGSize(width: size.width * scale, height: size.height * scale)
        }
        let drawn = MapVehicle.size(rig.kind, length: CGFloat(engine))
        let long = Double(drawn.height) * rigScale, wide = Double(drawn.width) * rigScale, turn = heading(rig, id: mark.id) * .pi / 180
        return CGSize(width: abs(long * sin(turn)) + abs(wide * cos(turn)), height: abs(long * cos(turn)) + abs(wide * sin(turn)))
    }

    private func set(_ name: String, _ features: [MLNShape & MLNFeature], _ style: MLNStyle, key: String? = nil) {
        // (only what changed: the map draws again for anything it is handed, and says so, and would be asked for ever)
        let said = key ?? features.map { feature in
            let attributes = feature.attributes.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ";")
            return "\(feature.coordinate.latitude),\(feature.coordinate.longitude);\(attributes)"
        }.joined(separator: "|")
        guard sent[name] != said else { return }
        sent[name] = said
        used[name] = Set(features.compactMap { $0.attributes["image"] as? String })
        (style.source(withIdentifier: name) as? MLNShapeSource)?.shape = MLNShapeCollectionFeature(shapes: features)
    }

    /// The picture's name in the style; nil while a rig's is still being drawn.
    private func image(_ look: MarkLook, _ style: MLNStyle) -> String? {
        if let name = images[look] { return name }
        if case .vehicle = look, !look.isReady(isDark: isDark) {
            draw(later: look)
            return nil
        }
        let name = "mark-\(imageCount)"
        imageCount += 1
        style.setImage(look.image(isDark: isDark), forName: name)
        images[look] = name
        return name
    }

    /// A rig's picture, off the main thread.
    private func draw(later look: MarkLook) {
        guard drawing.insert(look).inserted else { return }
        let isDark = isDark
        Task { [weak self] in
            let picture = await Task.detached(priority: .userInitiated) { look.vehiclePicture(isDark: isDark) }.value
            if let picture { look.keep(picture, isDark: isDark) }
            self?.drawing.remove(look)
            self?.label()
        }
    }

    /// Pictures no source names any more leave the style.
    private func dropUnused(_ style: MLNStyle) {
        let named = used.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        for (look, name) in images where !named.contains(name) {
            style.removeImage(forName: name)
            images[look] = nil
        }
    }

    /// The scene's marks, and one for each closure drawn: at its point, or on the middle of its line.
    private var marks: [MapMark] {
        scene.marks + scene.closures.compactMap { closure in
            guard let point = closure.signAt else { return nil }
            var mark = MapMark(id: "closure:\(closure.id)", rank: .closure, look: .closure(isFull: closure.isFull), point: point)
            (mark.title, mark.detail, mark.spoken) = (closure.street, closure.words, "\(closure.street), \(closure.words)")
            return mark
        }
    }

    // MARK: The call's building

    /// Only the hub's word lights a building; without it the hose goes on to the call.
    private func drawBuilding(isRetry: Bool = false) {
        guard let map, let style = map.style else { return }
        let rings = scene.ofCall == nil ? [] : MapOutline.lit(scene.outlines)
        let outsides = rings.compactMap(\.first)
        lit = outsides
        set(Self.buildingSource, rings.compactMap { Self.polygon($0) }, style, key: "\(rings)")
        let way = outsides.first.map { MapOutline.way(scene.lay, upTo: $0) } ?? scene.lay
        set(Self.laySource, way.count > 1 ? [Self.polyline(way)] : [], style, key: "\(way)")
        guard outsides.count == 1 else {
            (letters, lettersFor, isAwaitingStreets) = ([], nil, false)
            return
        }
        let wanted = "\(outsides)|\(scene.address)"
        guard lettersFor != wanted || (isRetry && letters.isEmpty) else { return }
        let streets = tileStreets(style)
        letters = MapSides.letters(around: outsides[0], address: scene.address, streets: streets)
        isAwaitingStreets = streets.isEmpty
        lettersFor = isAwaitingStreets ? nil : wanted
    }

    /// Each side's letter at its side; one the pin's head would cover goes beside the head.
    private func drawLetters(_ style: MLNStyle) {
        guard let map else { return }
        let pin = scene.marks.first { $0.rank == .call && $0.point == scene.ofCall }.map { frame(of: $0) }
        set(Self.sideSource, letters.map { letter in
            var here = letter.point.coordinate
            let size = MarkLook.side(letter.letter).image(isDark: isDark).size
            let at = map.convert(here, toPointTo: map)
            if let pin, pin.intersects(CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height)) {
                let x = at.x < pin.midX ? pin.minX - size.width / 2 : pin.maxX + size.width / 2
                here = map.convert(CGPoint(x: x, y: at.y), toCoordinateFrom: map)
            }
            let point = MLNPointFeature()
            point.coordinate = here
            point.attributes = image(.side(letter.letter), style).map { ["image": $0] } ?? [:]
            return point
        }, style)
    }

    private func tileFeatures(_ layer: String, _ style: MLNStyle) -> [MLNFeature] {
        (style.source(withIdentifier: MapStyle.source) as? MLNVectorTileSource)?.features(sourceLayerIdentifiers: [layer], predicate: nil) ?? []
    }

    private static func points(_ shape: MLNMultiPoint) -> [Point] {
        (0..<Int(shape.pointCount)).map { Point(latitude: shape.coordinates[$0].latitude, longitude: shape.coordinates[$0].longitude) }
    }

    private func tileRings(_ style: MLNStyle) -> [[Point]] {
        tileFeatures(MapStyle.buildings, style).flatMap { feature -> [[Point]] in
            if let polygon = feature as? MLNPolygon { return [Self.points(polygon)] }
            if let many = feature as? MLNMultiPolygon { return many.polygons.map { Self.points($0) } }
            return []
        }
    }

    private func tileStreets(_ style: MLNStyle) -> [MapSides.Street] {
        tileFeatures("transportation_name", style).flatMap { feature -> [MapSides.Street] in
            guard let name = (feature.attribute(forKey: "name_en") ?? feature.attribute(forKey: "name")) as? String else { return [] }
            if let line = feature as? MLNPolyline { return [MapSides.Street(name: name, line: Self.points(line))] }
            if let many = feature as? MLNMultiPolyline { return many.polylines.map { MapSides.Street(name: name, line: Self.points($0)) } }
            return []
        }
    }

    func mapViewDidFinishRenderingMap(_: MLNMapView, fullyRendered: Bool) {
        // (the street that says which side is A can come after the building)
        // (and the street a firehouse's rigs face)
        guard fullyRendered, isStyled, isAwaitingStreets else { return }
        drawBuilding()
        if !isAwaitingStreets { label() }
    }

    // MARK: No streets

    /// A view with no streets in it a few seconds on says so, and is looked at again until they come: at the start,
    /// and after the map has moved or a new call is shown. (MapLibre doesn't reliably say that tiles it can't fetch have
    /// failed.) A kept base file that says it has streets there and shows none is damaged, and goes.
    private func watchForStreets(after seconds: Double = 5, isAgain: Bool = false) {
        streetCheck?.cancel()
        streetCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, let map else { return }
            // (a map that isn't being looked at draws nothing, and that says nothing about its streets)
            guard map.window != nil, !map.bounds.isEmpty, UIApplication.shared.applicationState == .active else { return watchForStreets(after: 3) }
            let hasStreets = map.style.map { style in
                let ground = style.layers.filter { ($0 as? MLNVectorStyleLayer)?.sourceIdentifier == MapStyle.source }.map(\.identifier)
                return !map.visibleFeatures(in: map.bounds, styleLayerIdentifiers: Set(ground)).isEmpty
            } ?? false
            missing.isHidden = hasStreets
            guard !hasStreets else { return }
            let centre = Point(latitude: map.centerCoordinate.latitude, longitude: map.centerCoordinate.longitude)
            if isAgain, let file = streets.file, MapBaseFile.covers(file, centre, zoom: map.zoomLevel) {
                await MapBaseStore.drop(streets)
                show(scene, isDark: isDark, reduceMotion: reduceMotion, on: map)
            } else {
                watchForStreets(after: 3, isAgain: true)
            }
        }
    }

    // MARK: Gliding

    private func glide(to new: [MapMark]) {
        let now = CACurrentMediaTime()
        for mark in new where mark.glides {
            let drawn = at[mark.id] ?? scene.marks.first { $0.id == mark.id }?.point
            let silent = now - (heard[mark.id] ?? now)
            heard[mark.id] = now
            guard let drawn, drawn != mark.point, !reduceMotion,
                  Glide.isShown(from: drawn, to: mark.point, after: silent, isEstimate: mark.rig?.state == .estimated) else {
                (at[mark.id], glides[mark.id]) = (nil, nil)
                continue
            }
            let street = scene.marks.first { $0.id == mark.id }?.ahead ?? []
            if glides[mark.id]?.way.last != mark.point { (at[mark.id], glides[mark.id]) = (drawn, (Glide.way(from: drawn, to: mark.point, along: street), now)) }
        }
        let here = Set(new.map(\.id))
        (at, glides, heard) = (at.filter { here.contains($0.key) }, glides.filter { here.contains($0.key) }, heard.filter { here.contains($0.key) })
        if !glides.isEmpty, link == nil {
            let link = CADisplayLink(target: self, selector: #selector(step))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 10)
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    /// As long as it is until the next place comes.
    private static let glideTime = 5.0

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        for (id, glide) in glides {
            let part = (now - glide.since) / Self.glideTime
            at[id] = Glide.point(on: glide.way, at: part)
            if part >= 1 { glides[id] = nil }
        }
        label()
        // (the link holds on to us: it goes once nothing moves, or the map has gone)
        if glides.isEmpty || map?.window == nil {
            link.invalidate()
            self.link = nil
        }
    }

    /// The page left or came back: whatever was on its way is there now.
    fileprivate func finishGlides() {
        guard !glides.isEmpty || !at.isEmpty else { return }
        (at, glides) = ([:], [:])
        link?.invalidate()
        link = nil
        label()
    }

    // MARK: Moving, tapping, saying

    func mapView(_ map: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated _: Bool) {
        if !reason.isDisjoint(with: [.gesturePan, .gesturePinch, .gestureZoomIn, .gestureZoomOut, .gestureOneFingerZoom]) {
            (isTheirs, isMoving) = (true, true)
            (map as? FramedMap)?.letGo()
            onMoved()
        }
    }

    func mapViewRegionIsChanging(_: MLNMapView) { label() }

    func mapView(_ map: MLNMapView, regionDidChangeAnimated _: Bool) {
        // (moved by hand until what was picked is off the screen: its card goes)
        if isMoving, let picked = scene.pickedAt, !map.bounds.contains(map.convert(picked.coordinate, toPointTo: map)) { pick(nil) }
        isMoving = false
        if isStyled { drawBuilding(isRetry: true) }
        label()
        settled()
        if isStyled { watchForStreets() }
    }

    /// Which marks lie on each other: points, and rigs that stand still, at a call's scene or only estimated (a moving
    /// rig is never put away). Of rigs, the most urgent is the one drawn: on scene, then estimated, then out of service.
    private func stack(_ shown: [MapMark]) {
        guard let map else { return }
        func spot(_ mark: MapMark) -> MapStacks.Spot {
            let at = map.convert(place(of: mark).coordinate, toPointTo: map)
            // (rigs are stacked among themselves)
            if let rig = mark.rig {
                let stand: MapStacks.RigStand = switch rig.state {
                case .stale: .old
                case .estimated: .estimated
                case .run, .other, .outOfService: .live
                }
                // (a moving one never joins)
                return MapStacks.rig(mark.id, stand, isOnScene: rig.isOnScene && rig.state != .run, isOut: rig.state == .outOfService, x: at.x, y: at.y)
            }
            var isPhoto = false
            if case .photo = mark.look { isPhoto = true }
            var spot = MapStacks.spot(mark.id, mark.rank, isHazard: mark.isHazard, isPhoto: isPhoto, isOut: Self.isOut(mark), order: mark.order,
                                      x: at.x, y: at.y)
            if case .firehouse(_, _, let away) = mark.look { spot.isAlone = !away.isEmpty }
            return spot
        }
        let points: Set<MapRank> = [.nearestHydrant, .sitePoint, .hydrant, .firehouse]
        let all = MapStacks.of(shown.filter { $0.rig == nil && points.contains($0.rank) }.map(spot))
            + MapStacks.of(shown.filter { $0.rig != nil && !$0.isInBay }.map(spot))
        stacks = Dictionary(all.filter { $0.count > 1 }.map { ($0[0], $0) }) { first, _ in first }
        hidden = Set(all.flatMap { $0.dropFirst() })
    }

    private static func isOut(_ mark: MapMark) -> Bool {
        switch mark.look {
        case .hydrant(let sign): sign.isOut
        case .hydrantFar(let isOut, _): isOut
        default: false
        }
    }

    /// Usable hydrants stay where they are, with their words: one out of service, or a point, that would lie on one
    /// stands beside it.
    private func stepAside(_ shown: [MapMark]) {
        aside = [:]
        let isHydrant = { (mark: MapMark) in mark.rank == .hydrant || mark.rank == .nearestHydrant }
        let usable = shown.filter { isHydrant($0) && !Self.isOut($0) }.map { box($0) }
        var taken = shown.filter { $0.rank == .sitePoint || $0.rank == .firehouse }.map { box($0) }
        func step(_ mark: MapMark, from hydrants: [MapTap.Box]) {
            let move = MapStacks.aside(box(mark), from: hydrants, clearOf: taken.filter { $0.id != mark.id })
            guard move != .init() else { return }
            aside[mark.id] = CGVector(dx: move.x, dy: move.y)
            taken.append(box(mark))
        }
        for mark in shown where isHydrant(mark) && Self.isOut(mark) { step(mark, from: usable) }
        let hydrants = shown.filter(isHydrant).map { box($0) }
        for mark in shown where mark.rank == .sitePoint || mark.rank == .firehouse { step(mark, from: hydrants) }
    }

    /// The side of each call's pin that covers no rig, firehouse, hydrant or hazard.
    private func turnPins(_ shown: [MapMark]) {
        guard let map else { return }
        // (a firehouse never gives way to a call beside it; a rig driving past turns nothing)
        let taken = shown.filter {
            $0.rank == .rig && $0.rig?.isMoving != true || $0.rank == .firehouse || $0.rank == .hydrant || $0.rank == .nearestHydrant || $0.isHazard
        }.map { box($0) }
        let size = MarkLook.call(.fire, isQuiet: false, side: .above).image(isDark: isDark).size, scale = pinScale
        for mark in shown where mark.rank == .call {
            pinSides[mark.id] = PinSide.free(tip: { side in
                let at = map.convert(tip(of: mark, side).coordinate, toPointTo: map)
                return (at.x, at.y)
            }, wide: size.width * scale, long: size.height * scale, clearOf: taken)
        }
    }

    private func box(_ mark: MapMark) -> MapTap.Box {
        let around = frame(of: mark)
        return MapTap.Box(id: mark.id, rank: mark.rank, x: around.midX, y: around.midY, width: around.width, height: around.height)
    }

    /// Everything that depends on the zoom and on where things lie on the screen: the stacks, the pin's side, the letters,
    /// the marks, and what is written beside them. The rigs are drawn where they are, lying over each other if that is how
    /// it is; those responding may have rings.
    private func label() {
        defer { placeBubble() }
        guard let map, let style = map.style, isStyled, !map.bounds.isEmpty else { return }
        let all = marks, shown = all.filter { isShownAtThisZoom($0) }
        park(shown)
        stack(shown)
        let seen = shown.filter { !hidden.contains($0.id) }
        stepAside(seen)
        turnPins(seen)
        drawLetters(style)
        // (one picture for a range of lengths: the map draws it as big as it should be)
        let scale = VehicleScale.picture(for: engine).scale * rigScale
        if abs(scale - iconScale) > 0.004 {
            iconScale = scale
            for band in Band.all where band.rank == .rig {
                (style.layer(withIdentifier: band.name) as? MLNSymbolStyleLayer)?.iconScale = Self.constant(scale)
            }
        }
        // (those responding choose first: live ones, then estimated, then old)
        func turn(_ mark: MapMark) -> (Double, Int) { (mark.order, mark.rig?.state == .estimated ? 1 : 0) }
        let rigs = seen.filter { $0.rank == .rig }.sorted { turn($0) == turn($1) ? $0.id < $1.id : turn($0) > turn($1) }
        var taken = seen.filter { ($0.rank <= .closure || $0.rank == .firehouse) && $0.rig?.isMoving != true }.map { box($0) }
        var tags: [MLNShape & MLNFeature] = [], rings: [MLNShape & MLNFeature] = []
        func tag(_ look: MarkLook, x: Double, y: Double) {
            guard let name = image(look, style) else { return }
            let tag = MLNPointFeature()
            tag.coordinate = map.convert(CGPoint(x: x, y: y), toCoordinateFrom: map)
            tag.attributes = ["image": name]
            tags.append(tag)
        }
        for mark in rigs {
            guard let rig = mark.rig else { continue }
            if scene.hasRings, rig.state == .run {
                let ring = MLNPointFeature()
                ring.coordinate = place(of: mark).coordinate
                rings.append(ring)
            }
            // (an old place says how old, at every zoom; the code only where the roof has no room for it)
            // (an old or estimated one lying with another that isn't in its mark says its code, and its age, beside them)
            let here = map.convert(place(of: mark).coordinate, toPointTo: map)
            let isCovered = rig.isOld && rigs.contains { other in
                guard other.id != mark.id else { return false }
                let there = map.convert(place(of: other).coordinate, toPointTo: map)
                return hypot(there.x - here.x, there.y - here.y) < MapStacks.near
            }
            let isOnRoof = !isCovered && hasCodeOnRoof(rig, id: mark.id)
            // (several at one spot are written beside the one drawn)
            let codes = (stacks[mark.id] ?? [mark.id]).flatMap { id in all.first { $0.id == id }?.rig?.names ?? [] }
            let words: String
            // (the age alone, where its code is read off the roof: only right beside its own rig)
            var bare: String?
            switch rig.state {
            case .stale(let minutes):
                words = String(localized: "\(MapStacks.codes(codes)) · \(minutes) min")
                if isOnRoof { bare = String(localized: "\(minutes) min") }
            // (an estimated one's dotted edge says so, and its card; several have their count)
            case .run, .other, .estimated, .outOfService:
                if isOnRoof { continue }
                words = MapStacks.codes(codes)
            }
            func written(_ words: String) -> (look: MarkLook, size: CGSize) {
                let look = MarkLook.rigTag(words, isSmall: map.zoomLevel < VehicleScale.shared.fullFromZoom, isStruck: rig.state == .outOfService)
                return (look, look.image(isDark: isDark).size)
            }
            var (look, size) = written(words)
            let at = box(mark), move: MapLabel.Move
            if let bare {
                let short = written(bare)
                let placed = MapLabel.aged(at, bare: (short.size.width, short.size.height), named: (size.width, size.height), clearOf: taken,
                                           rigs: rigs.map { box($0) })
                move = placed.move
                if !placed.isNamed { (look, size) = short }
            } else {
                move = MapLabel.beside(at, width: size.width, height: size.height, clearOf: taken)
            }
            tag(look, x: at.x + move.x, y: at.y + move.y)
            // (a moving rig's words push no others, which would hop as it passes)
            if !rig.isMoving { taken.append(MapTap.Box(id: "tag:" + mark.id, rank: .rig, x: at.x + move.x, y: at.y + move.y, width: size.width, height: size.height)) }
        }
        // (how many points lie there, on the upper right of the one shown)
        for mark in seen where mark.rig == nil {
            guard let count = stacks[mark.id]?.count else { continue }
            let around = frame(of: mark)
            tag(.count(count), x: around.midX + 13, y: around.midY - 13)
        }
        let isSending = seen.contains(where: Self.isSending)
        for band in Band.all where band.rank == .firehouse && band.from == 0 {
            (style.layer(withIdentifier: band.name) as? MLNSymbolStyleLayer)?.textVariableAnchor = Self.anchors(isSending: isSending)
        }
        for band in Band.all { drawMarks(band, style) }
        set(Self.tagSource, tags, style)
        set(Self.ringSource, rings, style)
        beat(isNeeded: !rings.isEmpty)
        dropUnused(style)
    }

    /// How far a picture's middle is from the sign that stands on the place.
    private func shift(of mark: MapMark) -> CGFloat {
        mark.rank == .hydrant || mark.rank == .nearestHydrant ? look(of: mark).shift(isDark: isDark) : 0
    }

    /// Softly, and not at all for someone who asked for less motion or is saving the battery: then the ring stands still.
    private func beat(isNeeded: Bool) {
        let isStill = reduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled
        if isNeeded, !isStill {
            guard pulse == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(throb))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 12)
            link.add(to: .main, forMode: .common)
            pulse = link
        } else {
            pulse?.invalidate()
            pulse = nil
            if isNeeded { drawRings(at: [0.45, 0.9]) }
        }
    }

    @objc private func throb(_ link: CADisplayLink) {
        // (the link holds on to us: it goes once the map has gone)
        guard map != nil else {
            link.invalidate()
            pulse = nil
            return
        }
        let part = CACurrentMediaTime().truncatingRemainder(dividingBy: 1.6) / 1.6
        drawRings(at: [part, (part + 0.5).truncatingRemainder(dividingBy: 1)])
    }

    /// Each ring this far, 0 to 1, on its way out.
    private func drawRings(at parts: [Double]) {
        guard let style = map?.style, isStyled else { return }
        for (number, part) in parts.enumerated() {
            guard let layer = style.layer(withIdentifier: "rig-ring-\(number)") as? MLNCircleStyleLayer else { continue }
            layer.circleRadius = Self.constant(engine * rigScale * (0.5 + 0.5 * part))
            layer.circleStrokeOpacity = Self.constant(0.9 * (1 - part * 0.8))
        }
    }

    /// A mark's box on the screen.
    private func frame(of mark: MapMark) -> CGRect {
        guard let map else { return .zero }
        let point = map.convert(place(of: mark).coordinate, toPointTo: map)
        let extent = size(of: mark)
        if mark.rank == .call {
            // (turned to a side, the pin's picture is as wide as it was long)
            let isAcross = pinSides[mark.id] == .left || pinSides[mark.id] == .right
            let box = (pinSides[mark.id] ?? .above).box(x: point.x, y: point.y, wide: isAcross ? extent.height : extent.width,
                                                        long: isAcross ? extent.width : extent.height)
            return CGRect(x: box.x - box.width / 2, y: box.y - box.height / 2, width: box.width, height: box.height)
        }
        let beside = aside[mark.id] ?? .zero
        return CGRect(x: point.x - extent.width / 2 + shift(of: mark) + beside.dx, y: point.y - extent.height / 2 + beside.dy, width: extent.width,
                      height: extent.height)
    }

    private func isShownAtThisZoom(_ mark: MapMark) -> Bool {
        guard let map else { return false }
        return map.zoomLevel >= mark.from && map.zoomLevel < mark.upTo
    }

    func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard let map else { return }
        let here = tap.location(in: map), reach = MapTap.least / 2
        // (only what is drawn: not what has given way)
        let drawn = Set(map.visibleFeatures(in: CGRect(x: here.x - reach, y: here.y - reach, width: 2 * reach, height: 2 * reach),
                                            styleLayerIdentifiers: Set(Band.all.map(\.name))).compactMap { $0.attribute(forKey: "id") as? String })
        let boxes = marks.filter { drawn.contains($0.id) }.map { box($0) }
        let under = MapTap.under(boxes, x: here.x, y: here.y)
        guard let first = under.first else { return pick(nil) }
        let isRig = { (id: String) in boxes.contains { $0.id == id && $0.rank == .rig } }
        // (all the rigs under the finger, or all that one mark stands for)
        let meant = (isRig(first) ? under.filter(isRig) : [first]).flatMap { stacks[$0] ?? [$0] }
        if meant.count > 1 { pick(several: meant) } else { pick(first) }
    }

    private func pick(_ id: String?) {
        bubbleAt = saysWhatIsTapped && id?.hasPrefix("photo:") == false ? id.map { [$0] } ?? [] : []
        placeBubble()
        onPick(id)
    }

    private func pick(several ids: [String]) {
        bubbleAt = saysWhatIsTapped ? ids : []
        placeBubble()
        // (without a list of the page's own, the one here is what a row is tapped in: nothing opens before that)
        onPickSeveral?(ids)
    }

    /// What was tapped, said on the map: one mark's words, or of several a row for each, which a tap opens.
    private func placeBubble() {
        let said = bubbleAt.compactMap { id in marks.first { $0.id == id && !$0.title.isEmpty } }
        guard let map, let mark = said.first else {
            bubble?.removeFromSuperview()
            bubble = nil
            return
        }
        let ids = said.map(\.id)
        let list = bubble.flatMap { $0.accessibilityIdentifier == ids.joined(separator: " ") ? $0 : nil } ?? {
            bubble?.removeFromSuperview()
            let list = UIStackView(arrangedSubviews: said.map { row($0, isAlone: said.count == 1) })
            list.axis = .vertical
            list.accessibilityIdentifier = ids.joined(separator: " ")
            list.backgroundColor = .secondarySystemBackground
            list.layer.cornerRadius = 8
            list.layer.masksToBounds = true
            map.addSubview(list)
            bubble = list
            if said.count > 1 { UIAccessibility.post(notification: .layoutChanged, argument: list.arrangedSubviews.first) }
            return list
        }()
        let size = list.systemLayoutSizeFitting(CGSize(width: min(260, map.bounds.width - 24), height: 0),
                                                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        let under = frame(of: mark)
        list.frame = CGRect(x: min(max(8, under.midX - size.width / 2), max(8, map.bounds.width - size.width - 8)),
                            y: max(8, under.minY - size.height - 8), width: size.width, height: size.height)
    }

    private func row(_ mark: MapMark, isAlone: Bool) -> UIView {
        var look = UIButton.Configuration.plain()
        look.title = mark.title
        look.subtitle = mark.detail.isEmpty ? nil : mark.detail
        look.titleAlignment = .center
        look.baseForegroundColor = .label
        let row = UIButton(configuration: look)
        row.isUserInteractionEnabled = !isAlone
        row.isAccessibilityElement = !isAlone
        #if DEBUG
        // (the screen test of a rig's card must see it: VoiceOver otherwise reads the mark itself)
        if ProcessInfo.processInfo.environment["SIZEUP_ZOOM"] != nil { row.isAccessibilityElement = true }
        #endif
        row.accessibilityIdentifier = "row " + mark.id
        if !isAlone {
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: MapTap.least).isActive = true
            row.addAction(UIAction { [weak self] _ in self?.pick(mark.id) }, for: .touchUpInside)
        }
        return row
    }

    func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // (a tap on a row of the list is the row's)
        bubble.map { touch.view?.isDescendant(of: $0) != true } ?? true
    }

    /// The map as a whole first, then each mark in it, the most important first.
    fileprivate func elements(in map: FramedMap) -> [NSObject] {
        // (the same objects as long as their marks are there: VoiceOver keeps its place)
        let whole = self.whole ?? UIAccessibilityElement(accessibilityContainer: map)
        self.whole = whole
        whole.accessibilityLabel = scene.name
        whole.accessibilityValue = [scene.said, missing.isHidden ? "" : String(localized: "Map not available")].filter { !$0.isEmpty }.joined(separator: ". ")
        whole.accessibilityFrameInContainerSpace = map.bounds
        whole.accessibilityCustomActions = scene.actions.map { action in
            UIAccessibilityCustomAction(name: action.name) { [weak self] _ in
                self?.onPick(action.pick)
                return true
            }
        }
        let here = Set(marks.map(\.id))
        spoken = spoken.filter { here.contains($0.key) }
        // (a list of what lies together first, while it is open)
        let rows: [NSObject] = bubble.map { $0.arrangedSubviews.filter(\.isAccessibilityElement) } ?? []
        return [whole] + rows + marks.filter { isShownAtThisZoom($0) }.sorted { ($0.rank, $0.order) < ($1.rank, $1.order) }.compactMap { mark in
            let around = frame(of: mark)
            guard map.bounds.intersects(around) else { return nil }
            let element = spoken[mark.id] ?? MarkElement(accessibilityContainer: map)
            spoken[mark.id] = element
            element.accessibilityLabel = mark.spoken.isEmpty ? mark.title : mark.spoken
            element.accessibilityTraits = .button
            element.accessibilityFrameInContainerSpace = around.insetBy(dx: min(0, (around.width - MapTap.least) / 2),
                                                                       dy: min(0, (around.height - MapTap.least) / 2))
            element.activate = { [weak self] in self?.pick(mark.id) }
            return element
        }
    }
}

private final class MarkElement: UIAccessibilityElement {
    var activate: () -> Void = {}
    override func accessibilityActivate() -> Bool {
        activate()
        return true
    }
}

/// A map told what to show before it has a size, as SwiftUI does: it shows it once it has one, and again when that changes.
final class FramedMap: MLNMapView {
    private var wanted: MLNCoordinateBounds?
    private var fitted: CGSize = .zero
    var margin = UIEdgeInsets.zero
    weak var canvas: MapCanvas?
    private var said: [NSObject] = []

    override func didMoveToWindow() {
        super.didMoveToWindow()
        canvas?.finishGlides()
    }

    // (not one thing to VoiceOver, but what is drawn on it: MapLibre's own elements know nothing of the layers' marks)
    override var isAccessibilityElement: Bool {
        get { false }
        set {}
    }

    override func accessibilityElementCount() -> Int {
        said = canvas?.elements(in: self) ?? []
        return said.count
    }

    override func accessibilityElement(at index: Int) -> Any? {
        if said.isEmpty { said = canvas?.elements(in: self) ?? [] }
        return said.indices.contains(index) ? said[index] : nil
    }

    override func index(ofAccessibilityElement element: Any) -> Int {
        said.firstIndex { $0 === element as AnyObject } ?? NSNotFound
    }

    func frameOn(_ area: MapArea) {
        wanted = MLNCoordinateBounds(sw: .init(latitude: area.south, longitude: area.west), ne: .init(latitude: area.north, longitude: area.east))
        fitted = .zero
        setNeedsLayout()
    }

    /// The person moved it: a new size no longer moves it back.
    func letGo() { wanted = nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let wanted, !bounds.isEmpty, bounds.size != fitted else { return }
        fitted = bounds.size
        setVisibleCoordinateBounds(wanted, edgePadding: margin, animated: false, completionHandler: nil)
        #if DEBUG
        // (for the screen tests: a zoom and its middle, "latitude,longitude,zoom")
        let at = ProcessInfo.processInfo.environment["SIZEUP_ZOOM"]?.split(separator: ",").compactMap { Double($0) } ?? []
        if at.count == 3 { setCenter(.init(latitude: at[0], longitude: at[1]), zoomLevel: at[2], animated: false) }
        #endif
    }
}

extension Point {
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

extension UIColor {
    /// "#RRGGBB".
    convenience init(hex: String) {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(red: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}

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
}

struct RigSign: Equatable {
    let kind: VehicleKind
    let code: String
    let state: MarkLook.RigState
    /// Degrees true; nil when the rig gave none: then it points at the call.
    let heading: Double?
    var isOnScene = false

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
        }
    }
}

/// Everything drawn on a map.
struct MapScene {
    /// What VoiceOver calls the map.
    var name: String
    var said = ""
    var marks: [MapMark] = []
    /// The least hose, hydrant first.
    var lay: [Point] = []
    /// Red rings that pulse under the rigs responding: a layer of their own. Off.
    var hasRings = MapScene.ringsAreOn
    static let ringsAreOn = false
    var closures: [MapClosure] = []
    /// The call whose building is outlined, and its address: what says which side is A.
    var ofCall: Point? = nil
    var address = ""
    /// From the hub; without them the call's building is picked from the streets' own tiles.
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
    /// The call's building as found in the streets' tiles.
    private var building: (call: Point, ring: [Point]?)?
    /// The lit building's outsides, as drawn; nil: not drawn yet.
    private var lit: [[Point]]?
    /// Its sides' letters. (The streets that say which is A may come after the building.)
    private var letters: [MapSides.Letter] = []
    /// Beats the rings under the rigs that are responding.
    private var pulse: CADisplayLink?
    private var images: [MarkLook: String] = [:]
    private var bubble: UILabel?
    private var bubbleAt: [String] = []
    private let credit = UILabel()
    /// Said when no streets have come: the marks are drawn all the same.
    private let missing = UILabel()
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

        func has(_ mark: MapMark) -> Bool { mark.rank == rank && Self.of(mark)?.from == from }

        static func of(_ mark: MapMark) -> Band? { all.last { $0.rank == mark.rank && $0.from <= mark.from } }

        /// The most important first.
        static let all: [Band] = MapRank.allCases.flatMap { rank in
            let file = MapLookFile.shared.zooms
            let zooms: [(Double, Double)] = switch rank {
            case .layer: [(0, 24), (file.exits, 24), (file.mileposts, 24), (file.tracks, 24)]
            case .sitePoint: [(0, 24), (file.sitePoints, 24)]
            case .hydrant: [(0, file.hydrantClass), (file.hydrantClass, 24)]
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
        (images, lit, letters) = ([:], nil, [])
        let look = isDark ? MapLook.night : MapLook.day
        let file = MapLookFile.shared, widths = file.widths
        let red = UIColor(hex: file.colors.call)
        // (on the ground, under the street names)
        let words = style.layer(withIdentifier: MapStyle.firstWords)
        func ground(_ layer: MLNStyleLayer) {
            if let words { style.insertLayer(layer, below: words) } else { style.addLayer(layer) }
        }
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

        let building = source(Self.buildingSource, style)
        let fill = MLNFillStyleLayer(identifier: "call-building-fill", source: building)
        fill.fillColor = Self.constant(red)
        fill.fillOpacity = Self.changing(file.callBuildingOpacity)
        ground(fill)
        ground(line("call-building-line", building, red, width: Self.changing(widths.callBuildingLine)))

        let hose = source(Self.laySource, style)
        for layer in [line("hose-rim", hose, isDark ? .black : .white, width: Self.changing(widths.hoseRim)),
                      line("hose-line", hose, UIColor(hex: file.colors.hose), width: Self.changing(widths.hose))] {
            layer.minimumZoomLevel = Float(file.zooms.hose)
            ground(layer)
        }

        let closed = source(Self.closureSource, style)
        ground(line("closed-rim", closed, .white, width: Self.constant(widths.closureRim)))
        for (name, isFull, width, dash) in [("closed-full", 1, widths.closureFull, [0.9, 0.7]), ("closed-part", 0, widths.closurePart, [0.6, 1.4])] {
            let layer = line(name, closed, UIColor(hex: file.colors.closure), width: Self.constant(width))
            layer.predicate = NSPredicate(format: "full == %d", isFull)
            layer.lineCap = Self.constant("butt")
            layer.lineDashPattern = Self.constant(dash)
            ground(layer)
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
        for band in Band.all.reversed() {
            let layer = MLNSymbolStyleLayer(identifier: band.name, source: source(band.name, style))
            layer.iconImageName = NSExpression(forKeyPath: "image")
            layer.symbolSortKey = NSExpression(forKeyPath: "sort")
            layer.iconAllowsOverlap = Self.constant(band.rank.isAlwaysShown)
            layer.minimumZoomLevel = Float(band.from)
            layer.maximumZoomLevel = Float(band.upTo)
            // (the call's pin stands on its place, smaller zoomed out)
            if band.rank == .call {
                layer.iconAnchor = Self.constant("bottom")
                let zooms = [file.zooms.pinGrows: widths.pinScale[0], file.zooms.pinGrown: widths.pinScale[1]]
                layer.iconScale = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)", zooms)
            }
            if band.rank == .rig {
                // (a rig's picture is a square, mostly empty when it is turned: nothing gives way to its empty corners)
                layer.iconIgnoresPlacement = Self.constant(true)
                // (farther out it shrinks with the streets, to its least)
                let scale = VehicleScale.shared
                let zooms = [scale.leastZoom: scale.screenScale(zoom: scale.leastZoom), scale.fullFromZoom: 1]
                layer.iconScale = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'exponential', 2, %@)", zooms)
            }
            style.addLayer(layer)
        }
        // (the rigs' codes where they aren't on a roof, over every mark)
        let tags = MLNSymbolStyleLayer(identifier: Self.tagSource, source: source(Self.tagSource, style))
        tags.iconImageName = NSExpression(forKeyPath: "image")
        tags.iconAllowsOverlap = Self.constant(true)
        tags.iconIgnoresPlacement = Self.constant(true)
        style.addLayer(tags)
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
        set(Self.closureSource, closed, style)
        drawOutlines(style)
        lit = nil
        drawBuilding()
        for band in Band.all where band.rank != .rig { drawMarks(band, style) }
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
        set(band.name, marks.filter { band.has($0) }.map { mark in
            let point = MLNPointFeature()
            point.coordinate = place(of: mark).coordinate
            point.attributes = ["id": mark.id, "image": image(look(of: mark), style), "sort": mark.order]
            return point
        }, style)
    }

    /// Where a mark is drawn: where it is, whatever else is there. Only the call's pin, when its building is lit, has its
    /// tip on the building's top edge, so that the building and its number can still be seen.
    private func place(of mark: MapMark) -> Point {
        if mark.rank == .call, mark.point == scene.ofCall, let top = lit?.first?.map(\.latitude).max() {
            return Point(latitude: top, longitude: mark.point.longitude)
        }
        return at[mark.id] ?? mark.point
    }

    /// What every rig is drawn by: an engine's length on the screen, each kind to scale with it. The same at every
    /// zoom, until the map's own scale makes a rig bigger.
    private var engineLength: Int {
        let metres = map.map { $0.metersPerPoint(atLatitude: $0.centerCoordinate.latitude) }
        // (in whole points: a drawing for every fraction would be a lot of drawings)
        return Int(MapVehicle.engineLength(metersPerPoint: metres).rounded())
    }

    private func heading(of mark: MapMark, _ rig: RigSign) -> Int {
        var degrees = rig.heading ?? 0
        if rig.heading == nil, let call = scene.ofCall {
            let across = (call.longitude - mark.point.longitude) * cos(call.latitude * .pi / 180)
            degrees = atan2(across, call.latitude - mark.point.latitude) * 180 / .pi
        }
        // (to 5 degrees, for the same reason)
        return (Int((degrees / 5).rounded()) * 5 % 360 + 360) % 360
    }

    /// How much of their pictures the rigs are drawn at, at this zoom (the rig layers' own icon size).
    private var rigScale: CGFloat { VehicleScale.shared.screenScale(zoom: map?.zoomLevel ?? 99) }

    /// Whether its code is read off the roof: at every zoom, where it fits there; else a label stands beside it.
    private func hasCodeOnRoof(_ rig: RigSign) -> Bool { MapVehicle.showsNumber(rig.code, rig.kind, length: CGFloat(engineLength)) }

    private func look(of mark: MapMark) -> MarkLook {
        guard let rig = mark.rig else { return mark.look }
        return .vehicle(rig.kind, rig.drawnAs, code: hasCodeOnRoof(rig) ? rig.code : nil, heading: heading(of: mark, rig), length: engineLength,
                        isSmall: rigScale < 0.6)
    }

    private var pinScale: CGFloat {
        let zooms = MapLookFile.shared.zooms, scale = MapLookFile.shared.widths.pinScale
        let part = ((map?.zoomLevel ?? 0) - zooms.pinGrows) / (zooms.pinGrown - zooms.pinGrows)
        return scale[0] + (scale[1] - scale[0]) * min(1, max(0, part))
    }

    /// What a mark takes up: a rig less than its square picture.
    private func size(of mark: MapMark) -> CGSize {
        guard let rig = mark.rig else {
            let size = look(of: mark).image(isDark: isDark).size, scale = mark.rank == .call ? pinScale : 1
            return CGSize(width: size.width * scale, height: size.height * scale)
        }
        let drawn = MapVehicle.size(rig.kind, length: CGFloat(engineLength))
        let long = Double(drawn.height * rigScale), wide = Double(drawn.width * rigScale), turn = Double(heading(of: mark, rig)) * .pi / 180
        return CGSize(width: abs(long * sin(turn)) + abs(wide * cos(turn)), height: abs(long * cos(turn)) + abs(wide * sin(turn)))
    }

    private func set(_ name: String, _ features: [MLNShape & MLNFeature], _ style: MLNStyle) {
        (style.source(withIdentifier: name) as? MLNShapeSource)?.shape = MLNShapeCollectionFeature(shapes: features)
    }

    private func image(_ look: MarkLook, _ style: MLNStyle) -> String {
        if let name = images[look] { return name }
        let name = "mark-\(images.count)"
        style.setImage(look.image(isDark: isDark), forName: name)
        images[look] = name
        return name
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

    private func drawBuilding() {
        guard let map, let style = map.style else { return }
        guard let call = scene.ofCall else {
            building = nil
            light([], [], style)
            return
        }
        let rings: [[[Point]]]
        if let outlines = scene.outlines {
            // (those the hub names, and never "the nearest one")
            rings = outlines.called.map(\.rings)
        } else {
            // (the tiles have buildings only close in, and only once they have come: what was found is kept)
            if building?.call != call || building?.ring == nil { building = (call, MapOutline.ofCall(at: call, among: tileRings(style))) }
            rings = building?.ring.map { [[$0]] } ?? []
        }
        light(rings, rings.count == 1 ? MapSides.letters(around: rings[0].first ?? [], address: scene.address, streets: tileStreets(style)) : [], style)
    }

    /// Only what changed is handed to the map: it draws again for anything it is handed, and says so, and would be asked for ever.
    private func light(_ rings: [[[Point]]], _ sides: [MapSides.Letter], _ style: MLNStyle) {
        let outsides = rings.compactMap(\.first)
        let isNew = outsides != lit
        if isNew {
            lit = outsides
            set(Self.buildingSource, rings.compactMap { Self.polygon($0) }, style)
            let way = outsides.first.map { MapOutline.way(scene.lay, upTo: $0) } ?? scene.lay
            set(Self.laySource, way.count > 1 ? [Self.polyline(way)] : [], style)
        }
        guard isNew || sides != letters else { return }
        letters = sides
        for band in Band.all where band.rank == .call { drawMarks(band, style) }
        label()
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
            point.attributes = ["image": image(.side(letter.letter), style)]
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

    /// The tiles can come after the first drawing: the building found in them, and the street for its sides.
    private var isBuildingUnfinished: Bool { scene.ofCall != nil && (scene.outlines == nil && building?.ring == nil || letters.isEmpty) }

    func mapViewDidFinishRenderingMap(_: MLNMapView, fullyRendered: Bool) {
        if fullyRendered, isStyled, isBuildingUnfinished { drawBuilding() }
    }

    // MARK: No streets

    /// A style that has no streets a few seconds on says so, and is looked at again until they come. (MapLibre doesn't
    /// reliably say that tiles it can't fetch have failed.)
    private func watchForStreets(after seconds: Double = 5) {
        streetCheck?.cancel()
        streetCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, let map else { return }
            // (a style that never finished loading has none either)
            let hasStreets = map.style.map { style in ["transportation", "water", "landcover", "place"].contains { !tileFeatures($0, style).isEmpty } } ?? false
            missing.isHidden = hasStreets
            if !hasStreets { watchForStreets(after: 3) }
        }
    }

    // MARK: Gliding

    private func glide(to new: [MapMark]) {
        let now = CACurrentMediaTime()
        for mark in new where mark.glides {
            let drawn = at[mark.id] ?? scene.marks.first { $0.id == mark.id }?.point
            guard let drawn, drawn != mark.point, !reduceMotion else {
                (at[mark.id], glides[mark.id]) = (nil, nil)
                continue
            }
            let street = scene.marks.first { $0.id == mark.id }?.ahead ?? []
            if glides[mark.id]?.way.last != mark.point { (at[mark.id], glides[mark.id]) = (drawn, (Glide.way(from: drawn, to: mark.point, along: street), now)) }
        }
        let here = Set(new.map(\.id))
        (at, glides) = (at.filter { here.contains($0.key) }, glides.filter { here.contains($0.key) })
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

    // MARK: Moving, tapping, saying

    func mapView(_ map: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated _: Bool) {
        if !reason.isDisjoint(with: [.gesturePan, .gesturePinch, .gestureZoomIn, .gestureZoomOut, .gestureOneFingerZoom]) {
            isTheirs = true
            (map as? FramedMap)?.letGo()
            onMoved()
        }
    }

    func mapViewRegionIsChanging(_: MLNMapView) { label() }

    func mapView(_: MLNMapView, regionDidChangeAnimated _: Bool) {
        label()
        settled()
        if isBuildingUnfinished, isStyled { drawBuilding() }
    }

    /// What is written beside things: a side's letter, and a rig's code where it isn't on its roof, each on a free side.
    /// The rigs are drawn where they are, lying over each other if that is how it is; those responding may have rings.
    private func label() {
        defer { placeBubble() }
        guard let map, let style = map.style, isStyled, !map.bounds.isEmpty else { return }
        drawLetters(style)
        let shown = marks.filter { isShownAtThisZoom($0) }
        func box(_ mark: MapMark) -> MapTap.Box {
            let frame = frame(of: mark)
            return MapTap.Box(id: mark.id, rank: mark.rank, x: frame.midX, y: frame.midY, width: frame.width, height: frame.height)
        }
        // (those responding choose first)
        let rigs = shown.filter { $0.rank == .rig }.sorted { ($0.order, $1.id) > ($1.order, $0.id) }
        var taken = shown.filter { $0.rank <= .closure }.map(box)
        var tags: [MLNShape & MLNFeature] = [], rings: [MLNShape & MLNFeature] = []
        for mark in rigs {
            guard let rig = mark.rig else { continue }
            if scene.hasRings, rig.state == .run {
                let ring = MLNPointFeature()
                ring.coordinate = place(of: mark).coordinate
                rings.append(ring)
            }
            // (an old place says how old, at every zoom; the code only where the roof has no room for it)
            let isOnRoof = hasCodeOnRoof(rig)
            let words: String
            switch rig.state {
            case .stale(let minutes): words = isOnRoof ? String(localized: "\(minutes) min") : String(localized: "\(rig.code) · \(minutes) min")
            // (an estimated one's dotted edge says so, and its card)
            case .run, .other, .estimated:
                if isOnRoof { continue }
                words = rig.code
            }
            let look = MarkLook.rigTag(words, isRun: rig.state == .run), size = look.image(isDark: isDark).size
            let at = box(mark)
            let move = MapLabel.beside(at, width: size.width, height: size.height, clearOf: taken)
            let tag = MLNPointFeature()
            tag.coordinate = map.convert(CGPoint(x: at.x + move.x, y: at.y + move.y), toCoordinateFrom: map)
            tag.attributes = ["image": image(look, style)]
            tags.append(tag)
            taken.append(MapTap.Box(id: "tag:" + mark.id, rank: .rig, x: at.x + move.x, y: at.y + move.y, width: size.width, height: size.height))
        }
        for band in Band.all where band.rank == .rig { drawMarks(band, style) }
        // (close in the least hose's length is written beside it: the picture is off centre, the sign stays on its place)
        for band in Band.all where band.rank == .nearestHydrant {
            let shift = scene.marks.first { band.has($0) }.map { shift(of: $0) } ?? 0
            (style.layer(withIdentifier: band.name) as? MLNSymbolStyleLayer)?.iconOffset = Self.constant(NSValue(cgVector: CGVector(dx: shift, dy: 0)))
        }
        set(Self.tagSource, tags, style)
        set(Self.ringSource, rings, style)
        beat(isNeeded: !rings.isEmpty)
    }

    /// How far a picture's middle is from the sign that stands on the place.
    private func shift(of mark: MapMark) -> CGFloat { mark.rank == .nearestHydrant ? look(of: mark).shift(isDark: isDark) : 0 }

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
            layer.circleRadius = Self.constant(Double(engineLength) * rigScale * (0.5 + 0.5 * part))
            layer.circleStrokeOpacity = Self.constant(0.9 * (1 - part * 0.8))
        }
    }

    /// A mark's box on the screen.
    private func frame(of mark: MapMark) -> CGRect {
        guard let map else { return .zero }
        let point = map.convert(place(of: mark).coordinate, toPointTo: map)
        let size = size(of: mark)
        return CGRect(x: point.x - size.width / 2 + shift(of: mark), y: point.y - (mark.rank == .call ? size.height : size.height / 2),
                      width: size.width, height: size.height)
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
        let boxes = marks.filter { drawn.contains($0.id) }.map { mark in
            let frame = frame(of: mark)
            return MapTap.Box(id: mark.id, rank: mark.rank, x: frame.midX, y: frame.midY, width: frame.width, height: frame.height)
        }
        let under = MapTap.under(boxes, x: here.x, y: here.y)
        let rigs = under.filter { id in boxes.contains { $0.id == id && $0.rank == .rig } }
        if let first = under.first, rigs.contains(first), rigs.count > 1 {
            pick(several: rigs)
        } else {
            pick(under.first)
        }
    }

    private func pick(_ id: String?) {
        bubbleAt = saysWhatIsTapped && id?.hasPrefix("photo:") == false ? id.map { [$0] } ?? [] : []
        placeBubble()
        onPick(id)
    }

    private func pick(several ids: [String]) {
        bubbleAt = saysWhatIsTapped ? ids : []
        placeBubble()
        if let onPickSeveral { onPickSeveral(ids) } else { onPick(ids.first) }
    }

    private func placeBubble() {
        let said = bubbleAt.compactMap { id in marks.first { $0.id == id && !$0.title.isEmpty } }
        guard let map, let mark = said.first else {
            bubble?.removeFromSuperview()
            bubble = nil
            return
        }
        let label = bubble ?? UILabel()
        if bubble == nil {
            label.numberOfLines = 0
            label.textAlignment = .center
            label.font = .preferredFont(forTextStyle: .subheadline)
            label.backgroundColor = .secondarySystemBackground
            label.layer.cornerRadius = 8
            label.layer.masksToBounds = true
            label.isAccessibilityElement = false
            map.addSubview(label)
            bubble = label
        }
        label.text = said.map { [$0.title, $0.detail].filter { !$0.isEmpty }.joined(separator: said.count > 1 ? " · " : "\n") }.joined(separator: "\n")
        let size = label.sizeThatFits(CGSize(width: min(260, map.bounds.width - 24), height: 240))
        let under = frame(of: mark)
        label.frame = CGRect(x: min(max(8, under.midX - size.width / 2 - 8), max(8, map.bounds.width - size.width - 24)),
                             y: max(8, under.minY - size.height - 16), width: size.width + 16, height: size.height + 8)
    }

    /// The map as a whole first, then each mark in it, the most important first.
    fileprivate func elements(in map: FramedMap) -> [UIAccessibilityElement] {
        let whole = UIAccessibilityElement(accessibilityContainer: map)
        whole.accessibilityLabel = scene.name
        whole.accessibilityValue = [scene.said, missing.isHidden ? "" : String(localized: "Map not available")].filter { !$0.isEmpty }.joined(separator: ". ")
        whole.accessibilityFrameInContainerSpace = map.bounds
        whole.accessibilityCustomActions = scene.actions.map { action in
            UIAccessibilityCustomAction(name: action.name) { [weak self] _ in
                self?.onPick(action.pick)
                return true
            }
        }
        return [whole] + marks.filter { isShownAtThisZoom($0) }.sorted { ($0.rank, $0.order) < ($1.rank, $1.order) }.compactMap { mark in
            let frame = frame(of: mark)
            guard map.bounds.intersects(frame) else { return nil }
            let element = MarkElement(accessibilityContainer: map)
            element.accessibilityLabel = mark.spoken.isEmpty ? mark.title : mark.spoken
            element.accessibilityTraits = .button
            element.accessibilityFrameInContainerSpace = frame.insetBy(dx: min(0, (frame.width - MapTap.least) / 2),
                                                                       dy: min(0, (frame.height - MapTap.least) / 2))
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
    private var said: [UIAccessibilityElement] = []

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

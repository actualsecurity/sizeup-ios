import MapLibre
import SizeUpKit
import SwiftUI

/// The call and what is known around it, on the same map tiles as the website.
struct CallMap: UIViewRepresentable {
    let call: SizeUp
    let water: Known<Water>?
    /// What stands on the ground, from the hub; its ids say which building is the call's.
    var outlines: MapOutlines? = nil
    var rigs: [RigMark] = []
    /// The list of units: what kind of vehicle each rig is.
    var units: [SizeUpKit.Rig] = []
    /// On their way to a firehouse for one of these rigs: drawn where they fall in the view, never widening it.
    var people: [RigPerson] = []
    /// Photos of the place, each with the way it faces. A tap on one opens it.
    var photos: [SiteRecord.Photo] = []
    var onPhoto: (String) -> Void = { _ in }
    /// Of the layers built into the app: they give way to everything else.
    var layers: [MapLayers.Mark] = []
    /// Rows of the Layers list switched off.
    var hidden: Set<String> = []
    /// The closed streets around, as on the Map page. They never move the view.
    var closures: [MapClosure] = []
    /// The Layers button lies over the top left corner.
    var hasButton = false
    /// What VoiceOver calls it.
    var name: LocalizedStringResource = "Map of the call"
    /// The zoom it comes to rest at.
    var onZoom: (Double) -> Void = { _ in }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A rig farther off than this is left off the first view, so that the call's own streets can still be read.
    private static let farthestFramed = 8000.0
    private static let clearOfButton: CGFloat = 74

    func makeUIView(context: Context) -> FramedMap { context.coordinator.map(isDark: scheme == .dark) }

    func updateUIView(_ map: FramedMap, context: Context) {
        let last = context.coordinator
        let known: Water? = if case .known(let water) = water, !hidden.contains("hydrants") { water } else { nil }
        let pins = Pin.all(on: call, water: known, layers: layers).filter { !hidden.contains("points") || !$0.isSitePoint }
        let rigs = hidden.contains("rigs") ? [] : rigs, people = hidden.contains("rigs") ? [] : people
        // Only the least hose is drawn: every lay at once is a tangle.
        let lay = known?.best?.lay?.path ?? []
        last.onPick = { [onPhoto] id in if let id, id.hasPrefix("photo:") { onPhoto(String(id.dropFirst(6))) } }
        var scene = MapScene(name: String(localized: name))
        scene.marks = pins.enumerated().flatMap { $1.marks($0, call: call) } + rigs.map { $0.onMap(units) } + people.map(\.onMap) + photos.compactMap(\.onMap).map { photo in
            var photo = photo
            photo.from = MapLookFile.shared.zooms.callPoints
            return photo
        }
        scene.lay = lay
        scene.ofCall = call.point
        scene.address = call.street
        scene.outlines = outlines
        scene.closures = hidden.contains("closures") ? [] : closures
        let streets = scene.closures.filter { $0.signAt != nil }.map { "\($0.street), \($0.words)" }
        scene.said = (rigs.map(\.spoken) + pins.compactMap(\.spoken) + streets + photos.map { String(localized: "Photo \($0.facts)") })
            .joined(separator: ". ")
        scene.actions = photos.map { (String(localized: "Open photo \($0.facts)"), "photo:\($0.id)") }
        last.canvas.onSettled = { [onZoom] _, zoom in onZoom(zoom) }
        last.canvas.show(scene, isDark: scheme == .dark, reduceMotion: reduceMotion, on: map)
        let isButtonNews = hasButton != (map.margin.left >= Self.clearOfButton)
        // (framed anew when other rigs are coming or one has driven out of sight, not at every move)
        let coming = rigs.filter { $0.isComing && $0.away <= Self.farthestFramed }
        let isOutOfSight = !map.bounds.isEmpty && coming.contains { !MLNCoordinateInCoordinateBounds($0.drawn.coordinate, map.visibleCoordinateBounds) }
        let isNews = Set(coming.map(\.id)) != last.coming || isOutOfSight
        let isDrawn = pins != last.pins || lay != last.lay
        guard isDrawn || isNews || isButtonNews else { return }    // (nothing moved: the person may be looking around)
        if last.pins.first?.point != pins.first?.point { last.canvas.isTheirs = false }    // (the call itself moved: show it)
        if let point = call.point, !last.canvas.isTheirs {
            // Wide enough for the first hydrants, with the call kept in the middle.
            let shown = lay + (known?.usable.prefix(3).map(\.point) ?? [])
            let north = max(shown.map { abs($0.latitude - point.latitude) }.max() ?? 0, 0.0004) * 1.35
            let east = max(shown.map { abs($0.longitude - point.longitude) }.max() ?? 0, 0.0004) * 1.35
            var (south, west, top, right) = (point.latitude - north, point.longitude - east, point.latitude + north, point.longitude + east)
            for rig in coming {
                (south, top) = (min(south, rig.drawn.latitude), max(top, rig.drawn.latitude))
                (west, right) = (min(west, rig.drawn.longitude), max(right, rig.drawn.longitude))
            }
            // (a mark stands around its place, a hydrant's words under it, a rig's name to both sides: none cut off at the edge)
            // (nor a hydrant under the Layers button, nor the call's pin over the top)
            let side: CGFloat = hasButton ? Self.clearOfButton : coming.isEmpty ? 28 : 56
            map.margin = UIEdgeInsets(top: 56, left: side, bottom: 42, right: side)
            map.frameOn(MapArea(south: south, west: west, north: top, east: right))
        }
        last.coming = Set(coming.map(\.id))
        last.pins = pins
        last.lay = lay
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator {
        let canvas = MapCanvas()
        var pins: [Pin] = []
        var lay: [Point] = []
        var coming: Set<String> = []
        var onPick: (String?) -> Void = { _ in }

        func map(isDark: Bool) -> FramedMap {
            canvas.onPick = { [weak self] in self?.onPick($0) }
            // (under the pin, the rigs and every hydrant, and none left out)
            canvas.isOfCall = true
            return canvas.make(isDark: isDark)
        }
    }

    struct Pin: Hashable {
        let title: String, detail: String, point: Point, sign: MapSign
        var hydrant: Hydrant?
        /// A hazard, a shutoff, a connection or a key box.
        var isHazard = false
        /// Matched to the call by where it is, not by its address.
        var isNearby = false

        static func all(on call: SizeUp, water: Water?, layers: [MapLayers.Mark]) -> [Pin] {
            let here = call.point.map { Pin(title: call.address, detail: call.crossStreets, point: $0, sign: .call) }
            let known = SizeUp.Topic.allCases.flatMap { topic in
                call.facts[topic, default: []].compactMap { fact in fact.point.map {
                    let kind = PreplanKind(code: fact.kind)
                    return Pin(title: fact.title, detail: [fact.atAddress.map { "At \($0)" } ?? "", fact.text].filter { !$0.isEmpty }.joined(separator: ". "),
                               point: $0, sign: .preplan(kind), isHazard: topic == .hazards || kind.isHazard, isNearby: fact.nearby != nil)
                } }
            }
            let hydrants = ((water?.usable ?? []) + (water?.unusable ?? [])).map { hydrant in
                Pin(title: hydrant.name, detail: [hydrant.warning ?? "", hydrant.facts].filter { !$0.isEmpty }.joined(separator: " · "),
                    point: hydrant.point, sign: .hydrant(HydrantSign(hydrant, isLeast: hydrant.id == water?.best?.id)), hydrant: hydrant)
            }
            let built = layers.map { Pin(title: $0.title, detail: "", point: $0.point, sign: .layer($0)) }
            return [here].compactMap(\.self) + known + hydrants + built
        }

        /// For VoiceOver, to which the map is one thing. The call itself is said above the map.
        var spoken: String? {
            switch sign {
            case .call: nil
            case .preplan: detail.isEmpty ? title : "\(title), \(detail)"
            case .hydrant(let sign): sign.isLeast ? String(localized: "Least hose: \(hydrant?.spoken ?? title)") : hydrant?.spoken
            case .firehouse: title
            // (the nearest is written above the map)
            case .layer: nil
            }
        }

        var isSitePoint: Bool { if case .preplan = sign { true } else { false } }

        /// What it is on the map: a hydrant is two, one far out and one close in.
        func marks(_ order: Int, call: SizeUp) -> [MapMark] {
            var mark: MapMark
            var far: MapMark?
            var long: MapMark?
            switch sign {
            case .call: mark = MapMark(id: "call", rank: .call, look: .call(MapCallKind(kind: call.kind, detail: call.detail), isQuiet: false), point: point)
            case .preplan(let kind):
                mark = MapMark(id: "point:\(order)", rank: .sitePoint, look: .point(kind, isNearby: isNearby), point: point)
                // (farther out they all lie under the pin; their words are on the call's page)
                mark.from = MapLookFile.shared.zooms.callPoints
            case .hydrant(let sign):
                let id = "hydrant:\(hydrant?.id ?? title)"
                let rank: MapRank = sign.isLeast ? .nearestHydrant : .hydrant
                // (every hydrant says its hose length once the line is drawn; the others their class a little before)
                let zooms = MapLookFile.shared.zooms, close = sign.isLeast ? zooms.hose : zooms.hydrantClass
                mark = MapMark(id: id, rank: rank, look: .hydrant(sign), point: point)
                mark.from = close
                far = MapMark(id: id + "#far", rank: rank, look: .hydrantFar(isOut: sign.isOut, isRestricted: sign.isRestricted), point: point)
                far?.upTo = close
                if !sign.isLeast, !sign.words.isEmpty {
                    mark = MapMark(id: id, rank: rank, look: .hydrant(sign.withoutWords), point: point)
                    (mark.from, mark.upTo) = (close, zooms.hose)
                    long = MapMark(id: id + "#long", rank: rank, look: .hydrant(sign), point: point)
                    long?.from = zooms.hose
                }
            // (no firehouses on a call's map)
            case .firehouse: return []
            case .layer(let layer):
                mark = MapMark(id: "layer:\(order)", rank: .layer, look: .layer(layer.kind, label: layer.label), point: point)
                // (exits before mileposts before track numbers, the nearest of each first)
                (mark.from, mark.order) = (layer.fromZoom, Double(layer.rank * 10_000))
            }
            // (of hydrants lying together the one with the least hose is shown)
            if let hydrant { mark.order = Double(hydrant.lay?.feet ?? hydrant.straightFeet) * 1000 }
            mark.order += Double(order)
            far?.order = mark.order
            long?.order = mark.order
            return [mark, far, long].compactMap(\.self).map { mark in
                var mark = mark
                mark.isHazard = isHazard
                (mark.title, mark.detail) = (title, detail)
                mark.spoken = spoken ?? (detail.isEmpty ? title : "\(title), \(detail)")
                return mark
            }
        }
    }

}

private extension RigMark {
    var far: String { Measurement(value: away, unit: UnitLength.meters).formatted(.measurement(width: .wide, usage: .road)) }

    var detail: String {
        let how = switch sureness {
        case .live: isRun ? String(localized: "Live, responding or returning") : String(localized: "Live")
        case .stale(let minutes): String(localized: "Last heard \(minutes) min ago")
        case .estimated: String(localized: "Estimated, not from the rig")
        }
        return "\(how) · \(far)"
    }

    /// For VoiceOver, to which the map is one thing.
    var spoken: String {
        let how = switch sureness {
        case .live: isRun ? String(localized: "live, responding or returning") : String(localized: "live")
        case .stale(let minutes): String(localized: "last heard \(minutes) minutes ago")
        case .estimated: String(localized: "estimated")
        }
        return String(localized: "\(names.joined(separator: ", ")), \(how), \(far) from the call")
    }
}

private extension RigMark {
    func onMap(_ units: [SizeUpKit.Rig]) -> MapMark {
        let state: MarkLook.RigState = switch sureness {
        case .live: isRun ? .run : .other
        case .stale(let minutes): .stale(minutes: minutes)
        case .estimated: .estimated
        }
        // (several estimated to the same place share a mark: drawn as the first of them)
        let kind = VehicleKind(kind: unit(among: units)?.kind ?? "", name: names.first ?? "")
        var mark = MapMark(id: "rig:\(id)", rank: .rig, look: .closure(isFull: true), point: drawn)
        (mark.title, mark.detail, mark.spoken, mark.glides) = (names.joined(separator: ", "), detail, spoken, true)
        mark.ahead = ahead
        mark.rig = RigSign(kind: kind, code: names.first ?? "", codes: names, state: state, heading: heading, isOnScene: !isComing)
        mark.order = mark.rig?.layer ?? 0
        return mark
    }
}

private extension RigPerson {
    var onMap: MapMark {
        var mark = MapMark(id: "person:\(id)", rank: .person, look: .person(isStale: isStale), point: drawn)
        (mark.title, mark.detail) = (written, String(localized: "On the way for \(rig)"))
        mark.spoken = String(localized: "\(spoken), on the way for \(rig)")
        return mark
    }
}

private extension SiteRecord.Photo {
    var onMap: MapMark? {
        guard let point else { return nil }
        var mark = MapMark(id: "photo:\(id)", rank: .sitePoint, look: .photo(heading: heading), point: point)
        mark.title = String(localized: "Photo \(facts)")
        mark.spoken = mark.title
        return mark
    }
}

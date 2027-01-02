import MapLibre
import SizeUpKit
import SwiftUI

/// The Map page's map: plain values in, what was tapped out.
struct MapView: UIViewRepresentable {
    let content: AreaMap
    var hydrants: [Hydrant] = []
    /// The one that gets its hose line.
    var nearest: Hydrant.ID? = nil
    var layers: [MapLayers.Mark] = []
    var closures: [MapClosure] = []
    /// Buildings with site information.
    var sites: [MapSite] = []
    /// From the hub; without them the streets' own buildings are drawn.
    var outlines: MapOutlines? = nil
    /// The camera moves only when its `turn` changes.
    var frame: MapFrame? = nil
    var showsUser = false
    var name: LocalizedStringResource = "Map"
    /// What the page's own buttons lie over.
    var covered = EdgeInsets()
    /// What has its card open.
    var picked: MapPick? = nil
    var onPick: (MapPick?) -> Void = { _ in }
    var onMoved: () -> Void = {}
    /// The area in view and its zoom, each time it comes to rest.
    var onSettled: (MapArea, Double) -> Void = { _, _ in }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> FramedMap {
        let canvas = context.coordinator.canvas
        canvas.saysWhatIsTapped = false                   // (the page says it)
        return canvas.make(isDark: scheme == .dark)
    }

    func updateUIView(_ map: FramedMap, context: Context) {
        let last = context.coordinator
        var scene = MapScene(name: String(localized: name))
        var picks: [String: MapPick] = [:]
        func add(_ pick: MapPick, _ rank: MapRank, _ look: MarkLook, _ point: Point, id: String, title: String, detail: String = "",
                 order: Double = 0, from: Double = 0, glides: Bool = false) {
            picks[id] = pick
            scene.marks.append(MapMark(id: id, rank: rank, look: look, point: point, title: title, detail: detail,
                                       spoken: detail.isEmpty ? title : "\(title), \(detail)", order: order, from: from, glides: glides))
        }
        for call in content.calls {
            add(.call(call.id), .call, .call(MapCallKind(kind: call.kind, detail: call.detail), isQuiet: !call.isOurs && !call.isEmergency), call.point,
                id: "call:\(call.id)", title: call.kind, detail: call.address, order: call.isOurs ? 1 : 0)
        }
        for rig in content.rigs {
            let (state, how): (MarkLook.RigState, String) = switch rig.sureness {
            case .live: rig.isRun ? (.run, String(localized: "live, responding or returning")) : (.other, String(localized: "live"))
            case .stale(let minutes): (.stale(minutes: minutes), String(localized: "last heard \(minutes) minutes ago"))
            case .estimated: (.estimated, String(localized: "estimated"))
            }
            add(.rig(rig.id), .rig, .closure(isFull: true), rig.drawn ?? rig.point, id: "rig:\(rig.id)", title: rig.name,
                detail: [rig.said, how].filter { !$0.isEmpty }.joined(separator: ", "),
                glides: true)
            scene.marks[scene.marks.count - 1].ahead = rig.ahead
            scene.marks[scene.marks.count - 1].rig = RigSign(kind: rig.vehicle, code: rig.name, state: state, heading: rig.heading,
                                                             isOnScene: rig.call != nil && !rig.isGoing)
            scene.marks[scene.marks.count - 1].order = scene.marks[scene.marks.count - 1].rig?.layer ?? 0
        }
        let detail = MapLookFile.shared.zooms.detail
        // (sent but still at its firehouse: one mark beside the sign with their codes, not rigs of their own)
        let leaving = Dictionary(grouping: content.rigs.filter { rig in content.firehouses.contains { $0.id == rig.house } }, by: \.house)
        let gone = Set(leaving.values.joined().map { "rig:\($0.id)" })
        scene.marks.removeAll { gone.contains($0.id) }
        for house in content.firehouses {
            let isPicked = picked == .firehouse(house.id), said = house.counts
            let look = MapLookFile.shared
            let hasRow = house.hasRow(isPicked: isPicked, look.rigsInQuarters)
            let sent = (leaving[house.id] ?? []).map(\.name)
            let told = (leaving[house.id] ?? []).map(\.namedSaid)
            let spoken = [said, sent.isEmpty ? "" : String(localized: "Sent: \(told.joined(separator: ", "))")]
                .filter { !$0.isEmpty }.joined(separator: ". ")
            func sign(count: Int) -> MarkLook {
                .firehouse(count: count, isPicked: isPicked, away: sent.isEmpty ? "" : MapStacks.codes(sent))
            }
            add(.firehouse(house.id), .firehouse, sign(count: house.ready), house.point, id: "firehouse:\(house.id)#far",
                title: house.name, detail: spoken)
            scene.marks[scene.marks.count - 1].upTo = detail
            // (where every row is always out, the rigs themselves say how many close in)
            add(.firehouse(house.id), .firehouse, sign(count: look.rigsInQuarters == .always ? 0 : house.ready), house.point,
                id: "firehouse:\(house.id)", title: house.name, detail: spoken, from: detail)
            // (with its row out, the name goes to the side away from the noses)
            scene.marks[scene.marks.count - 1].out = hasRow ? house.out ?? 0 : nil
            for rig in hasRow ? house.rigs : [] {
                add(.firehouse(house.id), .rig, .closure(isFull: true), house.point, id: "quartered:\(rig.id)", title: rig.name,
                    detail: rig.isOutOfService ? String(localized: "OOS, in quarters") : String(localized: "in quarters"), order: 1, from: detail)
                scene.marks[scene.marks.count - 1].isInBay = true
                scene.marks[scene.marks.count - 1].out = house.out
                scene.marks[scene.marks.count - 1].rig = RigSign(kind: rig.vehicle, code: rig.name,
                                                                 state: rig.isOutOfService ? .outOfService : .other, heading: nil)
            }
        }
        for person in content.people {
            add(.person(person.id), .person, .person(isStale: person.isStale), person.drawn, id: "person:\(person.id)",
                title: person.spoken, detail: String(localized: "On the way for \(person.rig)"))
        }
        for hydrant in hydrants {
            let sign = HydrantSign(hydrant, isLeast: hydrant.id == nearest)
            // (outside a call hydrants show only close in)
            let rank: MapRank = sign.isLeast ? .nearestHydrant : .hydrant, id = "hydrant:\(hydrant.id)"
            let order = Double(hydrant.lay?.feet ?? hydrant.straightFeet)
            add(.hydrant(hydrant.id), rank, .hydrant(sign), hydrant.point, id: id, title: hydrant.spoken, order: order,
                from: sign.isLeast ? MapLookFile.shared.zooms.hose : MapLookFile.shared.zooms.hydrantClass)
            // (the least hose is on the map farther out too, as a plain hydrant)
            if sign.isLeast {
                add(.hydrant(hydrant.id), rank, .hydrantFar(isOut: sign.isOut, isRestricted: sign.isRestricted), hydrant.point, id: id + "#far", title: hydrant.spoken, order: order)
                scene.marks[scene.marks.count - 1].upTo = MapLookFile.shared.zooms.hose
            }
            if sign.isLeast { scene.lay = hydrant.lay?.path ?? [] }
        }
        for (order, mark) in layers.enumerated() {
            add(.layer(mark), .layer, .layer(mark.kind, label: mark.label), mark.point, id: "layer:\(order)", title: mark.title,
                order: Double(mark.rank * 10_000 + order), from: mark.fromZoom)
        }
        for site in sites {
            add(.site(site.id), .sitePoint, .siteInfo, site.point, id: "site:\(site.id)", title: site.name, order: 1,
                from: MapLookFile.shared.zooms.sitePoints)
        }
        scene.closures = closures
        for closure in closures { picks["closure:\(closure.id)"] = .closure(closure.id) }
        scene.outlines = outlines
        scene.pickedAt = picked.flatMap { picked in scene.marks.first { picks[$0.id] == picked }?.point }
        // (each thing once: a firehouse has a mark for each side of the zoom it changes at, and says its rigs itself)
        scene.said = scene.marks.filter { !($0.id.hasPrefix("hydrant:") && $0.id.hasSuffix("#far")) && !$0.id.hasPrefix("quartered:")
            && !($0.id.hasPrefix("firehouse:") && !$0.id.hasSuffix("#far")) }.map(\.spoken).joined(separator: ". ")
        last.canvas.onPick = { [onPick] id in onPick(id.flatMap { picks[$0] }) }
        let lines = Dictionary(scene.marks.map { ($0.id, [$0.title, $0.detail].filter { !$0.isEmpty }.joined(separator: " · ")) }) { first, _ in first }
        last.canvas.onPickSeveral = { [onPick] ids in
            let rigs = ids.compactMap { if case .rig(let id) = picks[$0] { id } else { String?.none } }
            // (rigs of one firehouse, or it and its rigs: its card lists them)
            if let first = ids.first.flatMap({ picks[$0] }), case .firehouse = first, ids.allSatisfy({ picks[$0] == first }) { return onPick(first) }
            onPick(rigs.count == ids.count ? .rigs(rigs) : .several(ids.compactMap { lines[$0] }))
        }
        last.canvas.onMoved = onMoved
        last.canvas.onSettled = onSettled
        if map.showsUserLocation != showsUser { map.showsUserLocation = showsUser }
        map.margin = UIEdgeInsets(top: covered.top + 28, left: covered.leading + 28, bottom: covered.bottom + 42, right: covered.trailing + 28)
        last.canvas.show(scene, isDark: scheme == .dark, reduceMotion: reduceMotion, on: map)
        if let frame, frame.turn != last.turn {
            last.turn = frame.turn
            map.frameOn(frame.area)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator {
        let canvas = MapCanvas()
        var turn: Int?
    }
}

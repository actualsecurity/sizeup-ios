import MapLibre
import SizeUpKit
import SwiftUI

/// The call and what is known around it, on the same map tiles as the website.
struct CallMap: UIViewRepresentable {
    let call: SizeUp
    let water: Known<Water>?
    var rigs: [RigMark] = []
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A rig farther off than this is left off the first view, so that the call's own streets can still be read.
    private static let farthestFramed = 8000.0

    func makeUIView(context: Context) -> FramedMap {
        let map = FramedMap(frame: .zero, styleURL: style)
        map.delegate = context.coordinator
        map.allowsRotating = false
        map.allowsTilting = false
        map.logoView.isHidden = true                      // (the attribution button stays: OpenStreetMap requires it)
        map.isAccessibilityElement = true
        map.accessibilityLabel = String(localized: "Map of the call")
        return map
    }

    func updateUIView(_ map: FramedMap, context: Context) {
        if map.styleURL != style { map.styleURL = style }
        let known: Water? = if case .known(let water) = water { water } else { nil }
        let pins = Pin.all(on: call, water: known)
        // Only the least hose is drawn: every lay at once is a tangle.
        let lay = known?.best?.lay?.path ?? []
        let last = context.coordinator
        move(rigs, on: map, last)
        map.rigsSaid = rigs.map(\.spoken).joined(separator: ". ")
        // (framed anew when other rigs are coming or one has driven out of sight, not at every move)
        let coming = rigs.filter { $0.isComing && $0.away <= Self.farthestFramed }
        let isOutOfSight = !map.bounds.isEmpty && coming.contains { !MLNCoordinateInCoordinateBounds($0.point.coordinate, map.visibleCoordinateBounds) }
        let isNews = Set(coming.map(\.id)) != last.coming || isOutOfSight
        let isDrawn = pins != last.pins || lay != last.lay
        guard isDrawn || isNews else { return }    // (nothing moved: the person may be looking around)
        if isDrawn {
            if let old = map.annotations?.filter({ !($0 is RigAnnotation) }) { map.removeAnnotations(old) }
            if lay.count > 1 {
                var line = lay.map(\.coordinate)
                map.addAnnotation(MLNPolyline(coordinates: &line, count: UInt(line.count)))
            }
            map.addAnnotations(pins.map(\.annotation))
        }
        if last.pins.first?.point != pins.first?.point { last.isTheirs = false }    // (the call itself moved: show it)
        if let point = call.point, !last.isTheirs {
            // Wide enough for the first hydrants, with the call kept in the middle.
            let shown = lay + (known?.usable.prefix(3).map(\.point) ?? [])
            let north = max(shown.map { abs($0.latitude - point.latitude) }.max() ?? 0, 0.0004) * 1.35
            let east = max(shown.map { abs($0.longitude - point.longitude) }.max() ?? 0, 0.0004) * 1.35
            var (south, west, top, right) = (point.latitude - north, point.longitude - east, point.latitude + north, point.longitude + east)
            for rig in coming {
                (south, top) = (min(south, rig.point.latitude), max(top, rig.point.latitude))
                (west, right) = (min(west, rig.point.longitude), max(right, rig.point.longitude))
            }
            // (a rig's name stands around its place: it must not be cut off at the edge)
            map.margin = coming.isEmpty ? .zero : UIEdgeInsets(top: 28, left: 56, bottom: 28, right: 56)
            map.frameOn(.init(sw: .init(latitude: south, longitude: west), ne: .init(latitude: top, longitude: right)))
        }
        last.coming = Set(coming.map(\.id))
        last.pins = pins
        last.lay = lay
    }

    /// Each mark keeps its view, and glides to where its rig is now.
    private func move(_ rigs: [RigMark], on map: MLNMapView, _ last: Coordinator) {
        for (id, old) in last.marks where !rigs.contains(where: { $0.id == id }) {
            map.removeAnnotation(old)
            last.marks[id] = nil
        }
        for rig in rigs {
            guard let shown = last.marks[rig.id] else {
                let new = RigAnnotation(rig)
                last.marks[rig.id] = new
                map.addAnnotation(new)
                continue
            }
            guard shown.mark != rig else { continue }
            let isMoved = shown.mark.point != rig.point
            shown.show(rig)
            (map.view(for: shown) as? RigView)?.show(rig)
            guard isMoved else { continue }
            if reduceMotion {
                shown.coordinate = rig.point.coordinate
            } else {
                // (as long as it is until the next place comes)
                UIView.animate(withDuration: 5, delay: 0, options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction]) {
                    shown.coordinate = rig.point.coordinate
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private var style: URL {
        // ("dark" is darker still, and its street names can't be read in a cab)
        URL(string: "https://tiles.openfreemap.org/styles/\(scheme == .dark ? "fiord" : "liberty")")!
    }

    struct Pin: Hashable {
        let title: String, detail: String, point: Point, symbol: String?
        var hydrant: Hydrant?

        static func all(on call: SizeUp, water: Water?) -> [Pin] {
            let here = call.point.map { Pin(title: call.address, detail: call.crossStreets, point: $0, symbol: nil) }
            let known = SizeUp.Topic.allCases.flatMap { call.facts[$0, default: []] }
                .compactMap { fact in fact.point.map { Pin(title: fact.title, detail: fact.text, point: $0, symbol: fact.symbol) } }
            let hydrants = ((water?.usable ?? []) + (water?.unusable ?? []))
                .map { Pin(title: $0.name, detail: [$0.warning ?? "", $0.facts].filter { !$0.isEmpty }.joined(separator: " · "), point: $0.point, symbol: "hydrant", hydrant: $0) }
            return [here].compactMap(\.self) + known + hydrants
        }

        var annotation: PinAnnotation { PinAnnotation(self) }
    }

    final class PinAnnotation: MLNPointAnnotation {
        let symbol: String?
        let hydrant: Hydrant?

        init(_ pin: Pin) {
            hydrant = pin.hydrant
            symbol = pin.symbol
            super.init()
            title = pin.title
            subtitle = pin.detail
            coordinate = pin.point.coordinate
        }

        required init?(coder: NSCoder) { fatalError("not from a storyboard") }
    }

    /// MapLibre calls its delegate on the main thread, but does not say so to Swift.
    @MainActor final class Coordinator: NSObject, @preconcurrency MLNMapViewDelegate {
        var pins: [Pin] = []
        var lay: [Point] = []
        var marks: [String: RigAnnotation] = [:]
        var coming: Set<String> = []
        /// The person moved the map: leave it where they put it.
        var isTheirs = false

        func mapView(_ map: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated _: Bool) {
            if !reason.isDisjoint(with: [.gesturePan, .gesturePinch, .gestureZoomIn, .gestureZoomOut, .gestureOneFingerZoom]) {
                isTheirs = true
                (map as? FramedMap)?.letGo()
            }
        }

        func mapView(_: MLNMapView, strokeColorForShapeAnnotation _: MLNShape) -> UIColor { .systemBlue }

        func mapView(_: MLNMapView, lineWidthForPolylineAnnotation _: MLNPolyline) -> CGFloat { 5 }

        func mapView(_ map: MLNMapView, viewFor annotation: any MLNAnnotation) -> MLNAnnotationView? {
            if let rig = annotation as? RigAnnotation { return RigView(rig.mark) }
            guard let pin = annotation as? PinAnnotation else { return nil }
            if let hydrant = pin.hydrant { return HydrantMark(hydrant) }
            let kind = pin.symbol ?? "call"
            if let ready = map.dequeueReusableAnnotationView(withIdentifier: kind) { return ready }
            let view = MLNAnnotationView(reuseIdentifier: kind)
            let size: CGFloat = 28
            view.frame = CGRect(x: 0, y: 0, width: size, height: size)
            view.layer.cornerRadius = size / 2
            view.layer.borderWidth = 2
            view.layer.borderColor = UIColor.white.cgColor
            view.backgroundColor = pin.symbol == nil ? UIColor(Color.critical) : .systemBlue
            let image = UIImageView(image: UIImage(systemName: pin.symbol ?? "house.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)))
            image.tintColor = .white
            image.contentMode = .center
            image.frame = view.bounds
            view.addSubview(image)
            view.layer.zPosition = pin.symbol == nil ? 2 : 0         // (the call over everything, hydrants over the rest)
            return view
        }

        func mapView(_: MLNMapView, annotationCanShowCallout _: any MLNAnnotation) -> Bool { true }

        func mapView(_ map: MLNMapView, didAdd _: [MLNAnnotationView]) { keepClear(map) }

        func mapViewRegionIsChanging(_ map: MLNMapView) { keepClear(map) }

        func mapView(_ map: MLNMapView, regionDidChangeAnimated _: Bool) { keepClear(map) }

        /// Zoomed out, a near hydrant falls under the call's pin. The pin stays on its point; the hydrant's mark is drawn
        /// just clear of it, on the same side, so that its length can still be read.
        private func keepClear(_ map: MLNMapView) {
            guard let call = pins.first, call.symbol == nil else { return }
            let pin = map.convert(call.point.coordinate, toPointTo: map)
            for annotation in map.annotations ?? [] {
                guard let hydrant = annotation as? PinAnnotation, hydrant.hydrant != nil, let view = map.view(for: hydrant) else { continue }
                let at = map.convert(hydrant.coordinate, toPointTo: map)
                let (east, south) = (at.x - pin.x, at.y - pin.y)
                // (centres this far apart, across or down, don't touch: half of each mark and a hair)
                let (wide, high) = (view.bounds.width / 2 + 16, view.bounds.height / 2 + 16)
                var offset = CGVector.zero
                if abs(east) < wide, abs(south) < high {
                    let out = min(east == 0 ? .infinity : wide / abs(east), south == 0 ? .infinity : high / abs(south))
                    offset = out.isFinite ? CGVector(dx: east * (out - 1), dy: south * (out - 1)) : CGVector(dx: 0, dy: high)
                }
                view.centerOffset = offset
            }
        }
    }
}

/// A rig's mark: not a PinAnnotation, which is redrawn whole when the call's notes change.
final class RigAnnotation: MLNPointAnnotation {
    private(set) var mark: RigMark

    init(_ mark: RigMark) {
        self.mark = mark
        super.init()
        coordinate = mark.point.coordinate
        show(mark)
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func show(_ mark: RigMark) {
        self.mark = mark
        title = mark.names.joined(separator: ", ")
        subtitle = mark.detail
    }
}

/// Live is filled and solid; old is grey and says how old; estimated is white with a dashed edge and says "est.".
/// The words differ as well as the looks.
private final class RigView: MLNAnnotationView {
    private let label = UILabel()
    private let edge = CAShapeLayer()

    init(_ mark: RigMark) {
        super.init(reuseIdentifier: nil)
        label.font = .systemFont(ofSize: 14, weight: .heavy)
        label.textAlignment = .center
        addSubview(label)
        edge.fillColor = nil
        layer.addSublayer(edge)
        show(mark)
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func show(_ mark: RigMark) {
        let names = mark.names.count > 3 ? "\(mark.names[0]) +\(mark.names.count - 1)" : mark.names.joined(separator: " ")
        let (text, fill, ink, line): (String, UIColor, UIColor, UIColor) = switch mark.sureness {
        case .live: ((mark.heading == nil ? "" : "\(Self.arrow(mark.heading!)) ") + names, .systemIndigo, .white, .white)
        case .stale(let minutes): ("\(names) · \(minutes) min", .darkGray, .white, .white)
        case .estimated: ("\(names) est.", .white, .black, .systemIndigo)
        }
        label.text = text
        label.textColor = ink
        label.sizeToFit()
        bounds = CGRect(x: 0, y: 0, width: label.bounds.width + 14, height: 26)
        label.frame = bounds
        backgroundColor = fill
        layer.cornerRadius = 7
        edge.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerRadius: 6).cgPath
        edge.strokeColor = line.cgColor
        edge.lineWidth = 2
        edge.lineDashPattern = mark.sureness == .estimated ? [4, 3] : nil
        // (over the hydrants, under the call)
        layer.zPosition = mark.sureness == .estimated ? 1.2 : 1.5
    }

    private static func arrow(_ heading: Double) -> String {
        ["↑", "↗", "→", "↘", "↓", "↙", "←", "↖"][Int((heading / 45).rounded()) % 8]
    }
}

private extension RigMark {
    var far: String { Measurement(value: away, unit: UnitLength.meters).formatted(.measurement(width: .wide, usage: .road)) }

    var detail: String {
        let how = switch sureness {
        case .live: String(localized: "Live")
        case .stale(let minutes): String(localized: "Last heard \(minutes) min ago")
        case .estimated: String(localized: "Estimated, not from the rig")
        }
        return "\(how) · \(far)"
    }

    /// For VoiceOver, to which the map is one thing.
    var spoken: String {
        let how = switch sureness {
        case .live: String(localized: "live")
        case .stale(let minutes): String(localized: "last heard \(minutes) minutes ago")
        case .estimated: String(localized: "estimated")
        }
        return String(localized: "\(names.joined(separator: ", ")), \(how), \(far) from the call")
    }
}

/// A map told what to show before it has a size, as SwiftUI does: it shows it once it has one, and again when that changes.
final class FramedMap: MLNMapView {
    private var wanted: MLNCoordinateBounds?
    private var fitted: CGSize = .zero
    var margin = UIEdgeInsets.zero
    /// The rigs, for VoiceOver. (MapLibre says its zoom and how many marks as the value, and takes none set from outside.)
    var rigsSaid = ""

    override var accessibilityValue: String? {
        get { rigsSaid.isEmpty ? super.accessibilityValue : rigsSaid }
        set { super.accessibilityValue = newValue }
    }

    func frameOn(_ area: MLNCoordinateBounds) {
        wanted = area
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

/// A hydrant on the map: its hose length and class, edged in the class's color. Dashed, with a question mark, when that class
/// is only assumed; a warning sign when it is restricted; a cross when it gives no water.
private final class HydrantMark: MLNAnnotationView {
    init(_ hydrant: Hydrant) {
        super.init(reuseIdentifier: nil)
        let label = UILabel()
        label.font = .systemFont(ofSize: 13, weight: .bold)
        label.textAlignment = .center
        label.textColor = hydrant.status.hasNoWater ? .white : .black
        label.text = hydrant.mark
        label.sizeToFit()
        frame = CGRect(x: 0, y: 0, width: max(26, label.bounds.width + 16), height: 26)
        label.frame = bounds
        layer.cornerRadius = 13
        let ring = CAShapeLayer()
        ring.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), cornerRadius: 11.5).cgPath
        ring.fillColor = nil
        ring.lineWidth = 3
        ring.strokeColor = hydrant.status.hasNoWater ? UIColor.white.cgColor : UIColor(hydrant.color).cgColor
        if !hydrant.isTested, !hydrant.status.hasNoWater { ring.lineDashPattern = [5, 3] }
        backgroundColor = hydrant.status.hasNoWater ? UIColor(Color.critical) : .white
        addSubview(label)
        layer.addSublayer(ring)
        layer.zPosition = 1
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }
}

private extension Point {
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

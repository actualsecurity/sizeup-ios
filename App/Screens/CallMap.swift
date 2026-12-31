import MapLibre
import SizeUpKit
import SwiftUI

/// The call and what is known around it, on the same map tiles as the website.
struct CallMap: UIViewRepresentable {
    let call: SizeUp
    let water: Known<Water>?
    var rigs: [RigMark] = []
    /// Drawn where they fall in the view; they never widen it.
    var firehouses: [Firehouse] = []
    /// On their way to a firehouse for one of these rigs: drawn where they fall in the view, never widening it.
    var people: [RigPerson] = []
    /// Photos of the place, each with the way it faces. A tap on one opens it.
    var photos: [SiteRecord.Photo] = []
    var onPhoto: (String) -> Void = { _ in }
    /// Of the layers built into the app: they give way to everything else.
    var layers: [MapLayers.Mark] = []
    /// The Layers button lies over the top left corner.
    var hasButton = false
    /// What VoiceOver calls it.
    var name: LocalizedStringResource = "Map of the call"
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A rig farther off than this is left off the first view, so that the call's own streets can still be read.
    private static let farthestFramed = 8000.0
    private static let clearOfButton: CGFloat = 74

    func makeUIView(context: Context) -> FramedMap {
        let map = FramedMap(frame: .zero, styleURL: style)
        map.delegate = context.coordinator
        map.allowsRotating = false
        map.allowsTilting = false
        map.logoView.isHidden = true                      // (the attribution button stays: OpenStreetMap requires it)
        map.isAccessibilityElement = true
        map.accessibilityLabel = String(localized: name)
        return map
    }

    func updateUIView(_ map: FramedMap, context: Context) {
        if map.styleURL != style { map.styleURL = style }
        let known: Water? = if case .known(let water) = water { water } else { nil }
        let pins = Pin.all(on: call, water: known, firehouses: firehouses, layers: layers)
        // Only the least hose is drawn: every lay at once is a tangle.
        let lay = known?.best?.lay?.path ?? []
        let last = context.coordinator
        let isRigNews = rigs != last.rigs
        last.rigs = rigs
        move(rigs, on: map, last)
        if people != last.people {
            map.removeAnnotations(map.annotations?.filter { $0 is PersonAnnotation } ?? [])
            last.people = people
            map.addAnnotations(people.map(PersonAnnotation.init))
        }
        last.onPhoto = onPhoto
        if photos != last.photos {
            map.removeAnnotations(map.annotations?.filter { $0 is PhotoAnnotation } ?? [])
            map.addAnnotations(photos.compactMap(PhotoAnnotation.init))
            // (VoiceOver takes the map as one thing: each photo is an action on it)
            map.accessibilityCustomActions = photos.map { photo in
                UIAccessibilityCustomAction(name: String(localized: "Open photo \(photo.facts)")) { _ in
                    onPhoto(photo.id)
                    return true
                }
            }
            last.photos = photos
        }
        defer { if isRigNews { last.keepClear(map) } }
        last.hasButton = hasButton
        let isButtonNews = hasButton != (map.margin.left >= Self.clearOfButton)
        map.said = (rigs.map(\.spoken) + pins.compactMap(\.spoken) + photos.map { String(localized: "Photo \($0.facts)") }).joined(separator: ". ")
        // (framed anew when other rigs are coming or one has driven out of sight, not at every move)
        let coming = rigs.filter { $0.isComing && $0.away <= Self.farthestFramed }
        let isOutOfSight = !map.bounds.isEmpty && coming.contains { !MLNCoordinateInCoordinateBounds($0.drawn.coordinate, map.visibleCoordinateBounds) }
        let isNews = Set(coming.map(\.id)) != last.coming || isOutOfSight
        let isDrawn = pins != last.pins || lay != last.lay
        guard isDrawn || isNews || isButtonNews else { return }    // (nothing moved: the person may be looking around)
        if isDrawn {
            if let old = map.annotations?.filter({ !($0 is RigAnnotation) && !($0 is PhotoAnnotation) }) { map.removeAnnotations(old) }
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
                (south, top) = (min(south, rig.drawn.latitude), max(top, rig.drawn.latitude))
                (west, right) = (min(west, rig.drawn.longitude), max(right, rig.drawn.longitude))
            }
            // (a mark stands around its place, a hydrant's words under it, a rig's name to both sides: none cut off at the edge)
            // (nor a hydrant under the Layers button)
            let side: CGFloat = hasButton ? Self.clearOfButton : coming.isEmpty ? 28 : 56
            map.margin = UIEdgeInsets(top: 28, left: side, bottom: 42, right: side)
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
            let isMoved = shown.mark.drawn != rig.drawn
            shown.show(rig)
            (map.view(for: shown) as? RigView)?.show(rig)
            guard isMoved else { continue }
            if reduceMotion {
                shown.coordinate = rig.drawn.coordinate
            } else {
                // (as long as it is until the next place comes)
                UIView.animate(withDuration: 5, delay: 0, options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction]) {
                    shown.coordinate = rig.drawn.coordinate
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
        let title: String, detail: String, point: Point, sign: MapSign
        var hydrant: Hydrant?
        /// Matched to the call by where it is, not by its address.
        var isNearby = false

        static func all(on call: SizeUp, water: Water?, firehouses: [Firehouse], layers: [MapLayers.Mark]) -> [Pin] {
            let here = call.point.map { Pin(title: call.address, detail: call.crossStreets, point: $0, sign: .call) }
            let known = SizeUp.Topic.allCases.flatMap { call.facts[$0, default: []] }
                .compactMap { fact in fact.point.map {
                    Pin(title: fact.title, detail: [fact.atAddress.map { "At \($0)" } ?? "", fact.text].filter { !$0.isEmpty }.joined(separator: ". "),
                        point: $0, sign: .preplan(PreplanKind(code: fact.kind)), isNearby: fact.nearby != nil)
                } }
            let hydrants = ((water?.usable ?? []) + (water?.unusable ?? [])).map { hydrant in
                Pin(title: hydrant.name, detail: [hydrant.warning ?? "", hydrant.facts].filter { !$0.isEmpty }.joined(separator: " · "),
                    point: hydrant.point, sign: .hydrant(HydrantSign(hydrant, isLeast: hydrant.id == water?.best?.id)), hydrant: hydrant)
            }
            let stations = firehouses.map { Pin(title: $0.name, detail: String(localized: "Firehouse"), point: $0.point, sign: .firehouse) }
            let built = layers.map { Pin(title: $0.title, detail: "", point: $0.point, sign: .layer($0)) }
            return [here].compactMap(\.self) + known + hydrants + stations + built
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

        var annotation: PinAnnotation { PinAnnotation(self) }
    }

    final class PinAnnotation: MLNPointAnnotation {
        let pin: Pin

        init(_ pin: Pin) {
            self.pin = pin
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
        var photos: [SiteRecord.Photo] = []
        var onPhoto: (String) -> Void = { _ in }
        var rigs: [RigMark] = []
        var people: [RigPerson] = []
        var hasButton = false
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
            if let person = annotation as? PersonAnnotation { return PersonView(person.person) }
            if let photo = annotation as? PhotoAnnotation { return PhotoMark(heading: photo.heading) }
            guard let pin = (annotation as? PinAnnotation)?.pin else { return nil }
            if case .hydrant(let sign) = pin.sign, let hydrant = pin.hydrant { return HydrantMark(sign, color: UIColor(hydrant.color)) }
            if case .layer(let mark) = pin.sign { return LayerMark(mark) }
            let view = MLNAnnotationView(reuseIdentifier: nil)
            let size: CGFloat = pin.sign == .call ? 28 : 30
            view.frame = CGRect(x: 0, y: 0, width: size, height: size)
            let image = UIImageView(frame: view.bounds)
            image.contentMode = .center
            switch pin.sign {
            case .preplan(let kind):
                image.image = MapArt.preplan(kind)
                view.alpha = pin.isNearby ? 0.75 : 1
                view.layer.zPosition = 0.5
            case .firehouse:
                image.image = MapArt.firehouse()
                view.layer.zPosition = 0.2
            case .call, .hydrant, .layer:
                view.layer.cornerRadius = size / 2
                view.layer.borderWidth = 2
                view.layer.borderColor = UIColor.white.cgColor
                view.backgroundColor = UIColor(Color.critical)
                image.image = UIImage(systemName: "house.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))
                image.tintColor = .white
                view.layer.zPosition = 2                      // (the call over everything)
            }
            view.addSubview(image)
            return view
        }

        func mapView(_: MLNMapView, annotationCanShowCallout annotation: any MLNAnnotation) -> Bool { !(annotation is PhotoAnnotation) }

        func mapView(_ map: MLNMapView, didSelect annotation: any MLNAnnotation) {
            guard let photo = annotation as? PhotoAnnotation else { return }
            map.deselectAnnotation(annotation, animated: false)
            onPhoto(photo.id)
        }

        func mapView(_ map: MLNMapView, didAdd _: [MLNAnnotationView]) { keepClear(map) }

        func mapViewRegionIsChanging(_ map: MLNMapView) { keepClear(map) }

        func mapView(_ map: MLNMapView, regionDidChangeAnimated _: Bool) { keepClear(map) }

        /// Zoomed out past a few streets, the points of the building give way to the hydrants and the call. And a near
        /// hydrant falls under the call's pin: the pin stays on its point, and the hydrant's mark is drawn just clear of it,
        /// on the same side, so that its length can still be read.
        fileprivate func keepClear(_ map: MLNMapView) {
            guard let call = pins.first, call.sign == .call else { return }
            let pin = map.convert(call.point.coordinate, toPointTo: map)
            for annotation in map.annotations ?? [] {
                guard let mark = annotation as? PinAnnotation else { continue }
                if case .preplan = mark.pin.sign { map.view(for: mark)?.isHidden = map.zoomLevel < 15 }
                guard let view = map.view(for: mark) as? HydrantMark else { continue }
                let at = map.convert(mark.coordinate, toPointTo: map)
                let (east, south) = (at.x - pin.x, at.y - pin.y)
                // (the middle of the mark as it rests, from the pin)
                let (across, down) = (east + view.rest.dx, south + view.rest.dy)
                // (centres this far apart, across or down, don't touch: half of each mark and a hair)
                let (wide, high) = (view.bounds.width / 2 + 16, view.bounds.height / 2 + 16)
                var offset = view.rest
                if abs(across) < wide, abs(down) < high {
                    // (how far out along the hydrant's own direction until one of the two gaps is wide enough)
                    let out = min(east == 0 ? .infinity : ((east > 0 ? wide : -wide) - across) / east,
                                  south == 0 ? .infinity : ((south > 0 ? high : -high) - down) / south)
                    if out.isFinite { (offset.dx, offset.dy) = (offset.dx + east * out, offset.dy + south * out) } else { offset.dy += high - down }
                }
                view.centerOffset = offset
            }
            giveWay(map)
        }

        /// The built-in layers' marks show from their own zoom, and only where they cover nothing else.
        private func giveWay(_ map: MLNMapView) {
            var taken: [CGRect] = hasButton ? [CGRect(x: 0, y: 0, width: 64, height: 64)] : []
            var built: [(Int, MapLayers.Mark, MLNAnnotationView, CGRect)] = []
            for annotation in map.annotations ?? [] {
                guard !(annotation is MLNPolyline), let view = map.view(for: annotation) else { continue }
                let at = map.convert(annotation.coordinate, toPointTo: map)
                let size = view.bounds.size
                let area = CGRect(x: at.x + view.centerOffset.dx - size.width / 2, y: at.y + view.centerOffset.dy - size.height / 2,
                                  width: size.width, height: size.height)
                if let pin = (annotation as? PinAnnotation)?.pin, case .layer(let mark) = pin.sign {
                    built.append((pins.firstIndex(of: pin) ?? 0, mark, view, area))
                } else if !view.isHidden {
                    taken.append(area)
                }
            }
            // (exits before mileposts before track numbers, the nearest of each first)
            for (_, mark, view, area) in built.sorted(by: { ($0.1.rank, $0.0) < ($1.1.rank, $1.0) }) {
                view.isHidden = map.zoomLevel < mark.fromZoom || taken.contains { $0.intersects(area.insetBy(dx: -2, dy: -2)) }
                if !view.isHidden { taken.append(area) }
            }
        }
    }
}

final class PersonAnnotation: MLNPointAnnotation {
    let person: RigPerson

    init(_ person: RigPerson) {
        self.person = person
        super.init()
        coordinate = person.drawn.coordinate
        title = person.written
        subtitle = String(localized: "On the way for \(person.rig)")
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }
}

/// A person, never a rig: a small pale round dot with no words on it, under the rigs and everything that matters more.
private final class PersonView: MLNAnnotationView {
    init(_ person: RigPerson) {
        super.init(reuseIdentifier: nil)
        frame = CGRect(x: 0, y: 0, width: 22, height: 22)
        layer.cornerRadius = 11
        layer.borderWidth = 2
        layer.borderColor = UIColor.systemIndigo.cgColor
        backgroundColor = .white
        alpha = person.isStale ? 0.45 : 0.8
        let image = UIImageView(frame: bounds)
        image.contentMode = .center
        image.image = UIImage(systemName: "figure.walk", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        image.tintColor = .systemIndigo
        addSubview(image)
        layer.zPosition = 0.8
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "\(person.spoken), on the way for \(person.rig)")
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }
}

/// A rig's mark: not a PinAnnotation, which is redrawn whole when the call's notes change.
final class RigAnnotation: MLNPointAnnotation {
    private(set) var mark: RigMark

    init(_ mark: RigMark) {
        self.mark = mark
        super.init()
        coordinate = mark.drawn.coordinate
        show(mark)
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func show(_ mark: RigMark) {
        self.mark = mark
        title = mark.names.joined(separator: ", ")
        subtitle = mark.detail
    }
}

/// Live is filled and solid, and fire engine red with a beacon while it responds or returns; old is grey and says how old; estimated is white with a dashed edge and says "est.".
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
        case .live: ((mark.heading == nil ? "" : "\(Self.arrow(mark.heading!)) ") + names, mark.isRun ? Self.engineRed : .systemIndigo, .white, .white)
        case .stale(let minutes): ("\(names) · \(minutes) min", .darkGray, .white, .white)
        case .estimated: ("\(names) est.", .white, .black, .systemIndigo)
        }
        label.textColor = ink
        // (the beacon tells it apart without colour)
        if mark.isRun, let beacon = UIImage(systemName: "light.beacon.max.fill", withConfiguration: UIImage.SymbolConfiguration(font: label.font))?.withTintColor(ink) {
            let said = NSMutableAttributedString(attachment: NSTextAttachment(image: beacon))
            said.append(NSAttributedString(string: " " + text))
            label.attributedText = said
        } else {
            label.text = text
        }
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

    /// #E8101C, the website's, in light and dark.
    private static let engineRed = UIColor(red: 0xE8 / 255, green: 0x10 / 255, blue: 0x1C / 255, alpha: 1)

    private static func arrow(_ heading: Double) -> String {
        ["↑", "↗", "→", "↘", "↓", "↙", "←", "↖"][Int((heading / 45).rounded()) % 8]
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

/// A map told what to show before it has a size, as SwiftUI does: it shows it once it has one, and again when that changes.
final class FramedMap: MLNMapView {
    private var wanted: MLNCoordinateBounds?
    private var fitted: CGSize = .zero
    var margin = UIEdgeInsets.zero
    /// The rigs and the marks, for VoiceOver. (MapLibre says its zoom and how many marks as the value, and takes none set
    /// from outside.)
    var said = ""

    override var accessibilityValue: String? {
        get { said.isEmpty ? super.accessibilityValue : said }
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

private extension Point {
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

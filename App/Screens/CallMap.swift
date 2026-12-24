import MapLibre
import SizeUpKit
import SwiftUI

/// The call and what is known around it, on the same map tiles as the website.
struct CallMap: UIViewRepresentable {
    let call: SizeUp
    let water: Known<Water>?
    @Environment(\.colorScheme) private var scheme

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
        guard pins != last.pins || lay != last.lay else { return }    // (nothing moved: the person may be looking around)
        if let old = map.annotations { map.removeAnnotations(old) }
        if lay.count > 1 {
            var line = lay.map(\.coordinate)
            map.addAnnotation(MLNPolyline(coordinates: &line, count: UInt(line.count)))
        }
        map.addAnnotations(pins.map(\.annotation))
        if last.pins.first?.point != pins.first?.point { last.isTheirs = false }    // (the call itself moved: show it)
        if let point = call.point, !last.isTheirs {
            // Wide enough for the first hydrants, with the call kept in the middle.
            let shown = lay + (known?.usable.prefix(3).map(\.point) ?? [])
            let north = max(shown.map { abs($0.latitude - point.latitude) }.max() ?? 0, 0.0004) * 1.35
            let east = max(shown.map { abs($0.longitude - point.longitude) }.max() ?? 0, 0.0004) * 1.35
            map.frameOn(.init(sw: .init(latitude: point.latitude - north, longitude: point.longitude - east),
                              ne: .init(latitude: point.latitude + north, longitude: point.longitude + east)))
        }
        last.pins = pins
        last.lay = lay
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
    }
}

/// A map told what to show before it has a size, as SwiftUI does: it shows it once it has one, and again when that changes.
final class FramedMap: MLNMapView {
    private var wanted: MLNCoordinateBounds?
    private var fitted: CGSize = .zero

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
        setVisibleCoordinateBounds(wanted, animated: false)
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

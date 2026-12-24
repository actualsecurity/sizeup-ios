import MapLibre
import SizeUpKit
import SwiftUI

/// The call and what is known around it, on the same map tiles as the website.
struct CallMap: UIViewRepresentable {
    let call: SizeUp
    @Environment(\.colorScheme) private var scheme

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: style)
        map.delegate = context.coordinator
        map.allowsRotating = false
        map.allowsTilting = false
        map.logoView.isHidden = true                      // (the attribution button stays: OpenStreetMap requires it)
        map.isAccessibilityElement = true
        map.accessibilityLabel = String(localized: "Map of the call")
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        if map.styleURL != style { map.styleURL = style }
        let pins = Pin.all(on: call)
        guard pins != context.coordinator.pins else { return }        // (nothing moved: the person may be looking around)
        if let old = map.annotations { map.removeAnnotations(old) }
        map.addAnnotations(pins.map(\.annotation))
        if let point = call.point, context.coordinator.pins.first != pins.first {
            map.setCenter(.init(latitude: point.latitude, longitude: point.longitude), zoomLevel: 17.5, animated: false)
        }
        context.coordinator.pins = pins
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private var style: URL {
        // ("dark" is darker still, and its street names can't be read in a cab)
        URL(string: "https://tiles.openfreemap.org/styles/\(scheme == .dark ? "fiord" : "liberty")")!
    }

    struct Pin: Hashable {
        let title: String, detail: String, point: Point, symbol: String?

        static func all(on call: SizeUp) -> [Pin] {
            let here = call.point.map { Pin(title: call.address, detail: call.crossStreets, point: $0, symbol: nil) }
            let known = SizeUp.Topic.allCases.flatMap { call.facts[$0, default: []] }
                .compactMap { fact in fact.point.map { Pin(title: fact.title, detail: fact.text, point: $0, symbol: fact.symbol) } }
            return [here].compactMap(\.self) + known
        }

        var annotation: PinAnnotation { PinAnnotation(self) }
    }

    final class PinAnnotation: MLNPointAnnotation {
        let symbol: String?

        init(_ pin: Pin) {
            symbol = pin.symbol
            super.init()
            title = pin.title
            subtitle = pin.detail
            coordinate = .init(latitude: pin.point.latitude, longitude: pin.point.longitude)
        }

        required init?(coder: NSCoder) { fatalError("not from a storyboard") }
    }

    /// MapLibre calls its delegate on the main thread, but does not say so to Swift.
    @MainActor final class Coordinator: NSObject, @preconcurrency MLNMapViewDelegate {
        var pins: [Pin] = []

        func mapView(_ map: MLNMapView, viewFor annotation: any MLNAnnotation) -> MLNAnnotationView? {
            guard let pin = annotation as? PinAnnotation else { return nil }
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
            return view
        }

        func mapView(_: MLNMapView, annotationCanShowCallout _: any MLNAnnotation) -> Bool { true }
    }
}

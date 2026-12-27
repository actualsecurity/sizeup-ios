import MapLibre
import SizeUpKit
import SwiftUI

/// A map to set a place on: the spot is what is under the crosshair in its middle.
struct SiteMap: UIViewRepresentable {
    /// Where to look. A new `Look` moves the map; the person's own moving doesn't.
    struct Look: Equatable {
        let point: Point
        var zoom = 18.0
        var turn = 0
    }

    let look: Look
    var points: [SiteRecord.SitePoint] = []
    var photos: [SiteRecord.Photo] = []
    /// The building that is meant, lit.
    var outline: [[Point]] = []
    /// Everything marked is brought into view, with room around it: for a map that is looked at, not set by.
    var showsAll = false
    /// The spot under the middle, and how close the map is, after each move.
    var moved: (Point, Double) -> Void = { _, _ in }
    var tapped: (String) -> Void = { _ in }
    @Environment(\.colorScheme) private var scheme

    func makeUIView(context: Context) -> MLNMapView {
        let map = FittingMap(frame: .zero, styleURL: style)
        map.delegate = context.coordinator
        map.allowsRotating = false                        // (north stays up: the arrow of a photo depends on it)
        map.allowsTilting = false
        map.logoView.isHidden = true
        map.automaticallyAdjustsContentInset = false
        map.isAccessibilityElement = true
        map.accessibilityLabel = String(localized: "Map of the place")
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        let last = context.coordinator
        if map.styleURL != style { map.styleURL = style }
        (last.moved, last.tapped) = (moved, tapped)
        if last.look != look {
            last.look = look
            map.setCenter(CLLocationCoordinate2D(latitude: look.point.latitude, longitude: look.point.longitude), zoomLevel: look.zoom, animated: false)
        }
        if last.points != points || last.photos != photos || last.outline != outline {
            (last.points, last.photos, last.outline) = (points, photos, outline)
            if let old = map.annotations { map.removeAnnotations(old) }
            for ring in outline {
                var corners = ring.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
                map.addAnnotation(MLNPolygon(coordinates: &corners, count: UInt(corners.count)))
            }
            map.addAnnotations(points.compactMap(PointAnnotation.init))
            map.addAnnotations(photos.compactMap(PhotoAnnotation.init))
            if showsAll {
                let marked = points.compactMap(\.point) + photos.compactMap(\.point) + outline.flatMap { $0 } + [look.point]
                (map as? FittingMap)?.toShow = marked.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private var style: URL { URL(string: "https://tiles.openfreemap.org/styles/\(scheme == .dark ? "fiord" : "liberty")")! }

    /// Fitted once the map has its size, which it hasn't yet when the marks arrive.
    final class FittingMap: MLNMapView {
        var toShow: [CLLocationCoordinate2D] = [] { didSet { if !toShow.isEmpty { setNeedsLayout() } } }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let first = toShow.first, bounds.width > 100, bounds.height > 100 else { return }
            let all = toShow.reduce(into: MLNCoordinateBounds(sw: first, ne: first)) { box, one in
                box.sw = CLLocationCoordinate2D(latitude: min(box.sw.latitude, one.latitude), longitude: min(box.sw.longitude, one.longitude))
                box.ne = CLLocationCoordinate2D(latitude: max(box.ne.latitude, one.latitude), longitude: max(box.ne.longitude, one.longitude))
            }
            toShow = []
            // (a mark is 44 points across, and drawn round its spot)
            setVisibleCoordinateBounds(all, edgePadding: UIEdgeInsets(top: 44, left: 44, bottom: 44, right: 44), animated: false, completionHandler: nil)
            // (one thing alone isn't shown closer than its street)
            if zoomLevel > 18 { zoomLevel = 18 }
        }
    }

    final class PointAnnotation: MLNPointAnnotation {
        var kind = ""

        convenience init?(_ point: SiteRecord.SitePoint) {
            guard let at = point.point else { return nil }
            self.init()
            (kind, title, subtitle) = (point.kind.code, point.kind.name, point.note)
            coordinate = CLLocationCoordinate2D(latitude: at.latitude, longitude: at.longitude)
        }
    }

    @MainActor final class Coordinator: NSObject, @preconcurrency MLNMapViewDelegate {
        var look: Look?
        var points: [SiteRecord.SitePoint] = []
        var photos: [SiteRecord.Photo] = []
        var outline: [[Point]] = []
        var moved: (Point, Double) -> Void = { _, _ in }
        var tapped: (String) -> Void = { _ in }

        func mapView(_ map: MLNMapView, regionDidChangeAnimated _: Bool) {
            guard !map.bounds.isEmpty else { return }
            let centre = map.centerCoordinate, zoom = map.zoomLevel, moved = moved
            // (MapLibre says so also while SwiftUI is drawing)
            Task { moved(Point(latitude: centre.latitude, longitude: centre.longitude), zoom) }
        }

        func mapView(_: MLNMapView, viewFor annotation: any MLNAnnotation) -> MLNAnnotationView? {
            if let photo = annotation as? PhotoAnnotation { return PhotoMark(heading: photo.heading) }
            guard let point = annotation as? PointAnnotation else { return nil }
            let view = MLNAnnotationView(reuseIdentifier: nil)
            view.frame = CGRect(x: 0, y: 0, width: 30, height: 30)
            let image = UIImageView(frame: view.bounds)
            image.image = MapArt.preplan(PreplanKind(code: point.kind))
            view.addSubview(image)
            return view
        }

        func mapView(_: MLNMapView, annotationCanShowCallout annotation: any MLNAnnotation) -> Bool {
            !(annotation is PhotoAnnotation || annotation is MLNPolygon)
        }

        func mapView(_: MLNMapView, fillColorForPolygonAnnotation _: MLNPolygon) -> UIColor { .systemOrange }
        func mapView(_: MLNMapView, strokeColorForShapeAnnotation _: MLNShape) -> UIColor { .systemRed }
        func mapView(_: MLNMapView, alphaForShapeAnnotation _: MLNShape) -> CGFloat { 0.45 }

        func mapView(_ map: MLNMapView, didSelect annotation: any MLNAnnotation) {
            guard let photo = annotation as? PhotoAnnotation else { return }
            map.deselectAnnotation(annotation, animated: false)
            tapped(photo.id)
        }
    }
}

final class PhotoAnnotation: MLNPointAnnotation {
    private(set) var id = ""
    private(set) var heading: Double?

    convenience init?(_ photo: SiteRecord.Photo) {
        guard let at = photo.point else { return nil }
        self.init()
        (id, heading) = (photo.id, photo.heading)
        coordinate = CLLocationCoordinate2D(latitude: at.latitude, longitude: at.longitude)
    }
}

/// A small camera, with a wedge toward where the photo looks. Small to see, large to touch.
final class PhotoMark: MLNAnnotationView {
    init(heading: Double?) {
        super.init(reuseIdentifier: nil)
        frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        if let heading {
            let wedge = CAShapeLayer()
            wedge.frame = bounds
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 22, y: 0))
            path.addLine(to: CGPoint(x: 32, y: 15))
            path.addLine(to: CGPoint(x: 12, y: 15))
            path.close()
            wedge.path = path.cgPath
            wedge.fillColor = UIColor.black.cgColor
            wedge.strokeColor = UIColor.white.cgColor
            wedge.lineWidth = 1.5
            wedge.transform = CATransform3DMakeRotation(heading * .pi / 180, 0, 0, 1)
            layer.addSublayer(wedge)
        }
        let dot = UIImageView(image: UIImage(systemName: "camera.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)))
        dot.frame = CGRect(x: 10, y: 10, width: 24, height: 24)
        dot.contentMode = .center
        dot.tintColor = .white
        dot.backgroundColor = .black
        dot.layer.cornerRadius = 12
        dot.layer.borderWidth = 2
        dot.layer.borderColor = UIColor.white.cgColor
        addSubview(dot)
        layer.zPosition = 1.8
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }
}

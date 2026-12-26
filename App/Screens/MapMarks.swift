import MapLibre
import SizeUpKit
import SwiftUI

/// The drawings on the call's map, all vector. The pre-plan kinds are the website's own drawings (preplan.js, 36 by 36);
/// the hydrant and the firehouse are drawn here.
enum MapArt {
    private static let ink = UIColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1)

    /// A pre-plan point: its kind's drawing on a light tile with a dark rim.
    static func preplan(_ kind: PreplanKind, side: CGFloat = 30) -> UIImage {
        draw(side: side, box: 36) { g in
            tile(UIColor(red: 0.93, green: 0.95, blue: 0.96, alpha: 1), rim: ink)
            ink.setFill()
            ink.setStroke()
            drawing(kind, in: g)
        }
    }

    /// A firehouse: the station, its gable and its bay door, red on white.
    static func firehouse(side: CGFloat = 30) -> UIImage {
        let red = UIColor(red: 0.70, green: 0.05, blue: 0.16, alpha: 1)
        return draw(side: side, box: 36) { _ in
            tile(.white, rim: red)
            red.setFill()
            path([(5, 16), (18, 6), (31, 16), (28, 16), (28, 30), (8, 30), (8, 16)], closed: true).fill()
            UIColor.white.setFill()
            UIBezierPath(rect: CGRect(x: 12, y: 18, width: 12, height: 12)).fill()
            red.setFill()
            for y in [21.0, 25.0] { UIBezierPath(rect: CGRect(x: 12, y: y, width: 12, height: 1.6)).fill() }
        }
    }

    /// A hydrant in `color`; hollow and crossed out when it gives no water.
    static func hydrant(_ sign: HydrantSign, color: UIColor, side: CGFloat) -> UIImage {
        draw(side: side, box: 32) { g in
            g.translateBy(x: 4, y: 4)
            let body = [
                UIBezierPath(roundedRect: CGRect(x: 10.5, y: 0.5, width: 3, height: 3), cornerRadius: 1),
                UIBezierPath(arcCenter: CGPoint(x: 12, y: 8), radius: 5.5, startAngle: .pi, endAngle: 0, clockwise: true),
                UIBezierPath(rect: CGRect(x: 5, y: 7.5, width: 14, height: 2.5)),
                UIBezierPath(rect: CGRect(x: 7.5, y: 10, width: 9, height: 10.5)),
                UIBezierPath(roundedRect: CGRect(x: 2.5, y: 11.5, width: 5.5, height: 5), cornerRadius: 1),
                UIBezierPath(roundedRect: CGRect(x: 16, y: 11.5, width: 5.5, height: 5), cornerRadius: 1),
                UIBezierPath(rect: CGRect(x: 5, y: 20.5, width: 14, height: 3)),
            ]
            // (dark outside light: it stands off a pale map and a dark one)
            for (width, rim) in [(4.5, ink), (2.8, .white)] {
                rim.setStroke()
                for part in body { part.lineWidth = width; part.lineJoinStyle = .round; part.stroke() }
            }
            (sign.isOut ? ink : color).setFill()
            for part in body { part.fill() }
            if sign.isOut {
                for (width, stroke) in [(6.0, UIColor.white), (3.4, UIColor(red: 0.90, green: 0.10, blue: 0.12, alpha: 1))] {
                    let cross = path([(3, 3), (21, 21)])
                    cross.append(path([(21, 3), (3, 21)]))
                    cross.lineWidth = width
                    cross.lineCapStyle = .round
                    stroke.setStroke()
                    cross.stroke()
                }
            }
            if sign.isRestricted, !sign.isOut {
                badge(at: CGPoint(x: 21, y: 3), UIColor(red: 0.96, green: 0.72, blue: 0.24, alpha: 1))
                ink.setFill()
                UIBezierPath(rect: CGRect(x: 20.1, y: -0.2, width: 1.8, height: 3.9)).fill()
                UIBezierPath(rect: CGRect(x: 20.1, y: 4.6, width: 1.8, height: 1.8)).fill()
            }
            if sign.isAssumed {
                badge(at: CGPoint(x: 3, y: 3), ink)
                let star = UIBezierPath()
                for spoke in 0..<3 {
                    let angle = CGFloat.pi / 2 + CGFloat(spoke) * .pi / 3
                    let (dx, dy) = (3.6 * cos(angle), 3.6 * sin(angle))
                    star.move(to: CGPoint(x: 3 - dx, y: 3 - dy))
                    star.addLine(to: CGPoint(x: 3 + dx, y: 3 + dy))
                }
                star.lineWidth = 1.5
                UIColor.white.setStroke()
                star.stroke()
            }
        }
    }

    private static func draw(side: CGFloat, box: CGFloat, _ paint: (CGContext) -> Void) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
            context.cgContext.scaleBy(x: side / box, y: side / box)
            paint(context.cgContext)
        }
    }

    private static func tile(_ fill: UIColor, rim: UIColor) {
        let tile = UIBezierPath(roundedRect: CGRect(x: 2, y: 2, width: 32, height: 32), cornerRadius: 6)
        tile.lineWidth = 2.2
        fill.setFill()
        rim.setStroke()
        tile.fill()
        tile.stroke()
    }

    private static func badge(at centre: CGPoint, _ color: UIColor) {
        UIColor.white.setFill()
        UIBezierPath(ovalIn: CGRect(x: centre.x - 6, y: centre.y - 6, width: 12, height: 12)).fill()
        color.setFill()
        UIBezierPath(ovalIn: CGRect(x: centre.x - 5, y: centre.y - 5, width: 10, height: 10)).fill()
    }

    private static func path(_ points: [(CGFloat, CGFloat)], closed: Bool = false, width: CGFloat = 2.6) -> UIBezierPath {
        let path = UIBezierPath()
        for (at, point) in points.enumerated() {
            let to = CGPoint(x: point.0, y: point.1)
            if at == 0 { path.move(to: to) } else { path.addLine(to: to) }
        }
        if closed { path.close() }
        (path.lineWidth, path.lineCapStyle, path.lineJoinStyle) = (width, .round, .round)
        return path
    }

    private static func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> UIBezierPath {
        UIBezierPath(ovalIn: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
    }

    private static func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        UIBezierPath(rect: CGRect(x: x, y: y, width: width, height: height)).fill()
    }

    private static func drawing(_ kind: PreplanKind, in g: CGContext) {
        switch kind {
        case .knoxBox:                                     // a key
            let bow = dot(12.5, 18, 4.5)
            bow.lineWidth = 2.6
            bow.stroke()
            path([(17, 18), (28, 18)]).stroke()
            path([(24.5, 18), (24.5, 22.5)]).stroke()
            path([(28, 18), (28, 21.5)]).stroke()
        case .fdc:                                         // the Siamese: two inlets into one
            path([(12, 12), (18, 20), (24, 12)]).stroke()
            path([(18, 20), (18, 29)]).stroke()
            for x in [12.0, 24.0] { dot(x, 11, 3.6).fill() }
        case .standpipeRiser:                              // a riser with an outlet each side
            box(16, 7, 4, 23)
            box(20, 12, 6, 3)
            dot(27, 13.5, 2.6).fill()
            box(10, 21, 6, 3)
            dot(9, 22.5, 2.6).fill()
        case .sprinklerValve:                              // a valve: the bow tie, its stem and wheel
            path([(8, 14), (8, 28), (18, 21)], closed: true).fill()
            path([(28, 14), (28, 28), (18, 21)], closed: true).fill()
            path([(18, 21), (18, 10)]).stroke()
            path([(12, 9), (24, 9)]).stroke()
        case .alarmPanel:                                  // a bell
            let bell = UIBezierPath()
            bell.move(to: CGPoint(x: 10, y: 25))
            bell.addQuadCurve(to: CGPoint(x: 18, y: 8.5), controlPoint: CGPoint(x: 11.5, y: 9))
            bell.addQuadCurve(to: CGPoint(x: 26, y: 25), controlPoint: CGPoint(x: 24.5, y: 9))
            bell.close()
            bell.fill()
            box(8, 24, 20, 2.6)
            dot(18, 28.5, 2.6).fill()
        case .gasShutoff:                                  // a flame
            let flame = UIBezierPath()
            flame.move(to: CGPoint(x: 18, y: 6))
            flame.addCurve(to: CGPoint(x: 18, y: 30), controlPoint1: CGPoint(x: 29, y: 15), controlPoint2: CGPoint(x: 27, y: 29))
            flame.addCurve(to: CGPoint(x: 14, y: 14), controlPoint1: CGPoint(x: 9, y: 29), controlPoint2: CGPoint(x: 8, y: 20))
            flame.addCurve(to: CGPoint(x: 18, y: 21), controlPoint1: CGPoint(x: 14, y: 19), controlPoint2: CGPoint(x: 16, y: 21))
            flame.addCurve(to: CGPoint(x: 18, y: 6), controlPoint1: CGPoint(x: 19, y: 16), controlPoint2: CGPoint(x: 16, y: 11))
            flame.fill()
        case .electricShutoff:                             // a bolt
            path([(21, 5), (10, 20), (17, 20), (14, 31), (26, 15), (19, 15), (22, 5)], closed: true).fill()
        case .waterShutoff:                                // a drop
            let drop = UIBezierPath()
            drop.move(to: CGPoint(x: 18, y: 6))
            drop.addQuadCurve(to: CGPoint(x: 26, y: 22), controlPoint: CGPoint(x: 26, y: 16))
            drop.addArc(withCenter: CGPoint(x: 18, y: 22), radius: 8, startAngle: 0, endAngle: .pi, clockwise: true)
            drop.addQuadCurve(to: CGPoint(x: 18, y: 6), controlPoint: CGPoint(x: 10, y: 16))
            drop.fill()
        case .elevator:                                    // a car, up and down
            g.setLineWidth(2.2)
            g.stroke(CGRect(x: 10, y: 7, width: 16, height: 22))
            path([(18, 10), (13.5, 16), (22.5, 16)], closed: true, width: 0).fill()
            path([(13.5, 20), (22.5, 20), (18, 26)], closed: true, width: 0).fill()
        case .roofAccess:                                  // a ladder
            path([(12, 6), (12, 30)]).stroke()
            path([(24, 6), (24, 30)]).stroke()
            for y in [10.0, 16, 22, 28] { path([(12, y), (24, y)]).stroke() }
        case .gateAccess:                                  // a gate: posts, rails and a brace
            box(7, 9, 3.4, 21)
            box(25.6, 9, 3.4, 21)
            for line in [[(10.0, 13.0), (26.0, 13.0)], [(10, 25), (26, 25)], [(10, 25), (26, 13)]] {
                path(line.map { (CGFloat($0.0), CGFloat($0.1)) }, width: 2.4).stroke()
            }
            for x in [8.7, 27.3] { dot(x, 8, 2.4).fill() }
        case .hazmatStorage:                               // the 704 diamond
            path([(18, 5), (31, 18), (18, 31), (5, 18)], closed: true, width: 2.4).stroke()
            path([(11.5, 11.5), (24.5, 24.5)], width: 1.6).stroke()
            path([(24.5, 11.5), (11.5, 24.5)], width: 1.6).stroke()
        case .solarDisconnect:                             // the sun
            dot(18, 18, 5).fill()
            for ray in 0..<8 {
                let angle = CGFloat(ray) * .pi / 4
                path([(18 + 8 * cos(angle), 18 + 8 * sin(angle)), (18 + 12 * cos(angle), 18 + 12 * sin(angle))], width: 2.2).stroke()
            }
        case .other:                                       // a ringed dot
            let ring = dot(18, 18, 8)
            ring.lineWidth = 2.4
            ring.stroke()
            dot(18, 18, 3).fill()
        }
    }
}

/// A hydrant on the map, its drawing centred on its point, its hose length and class under it.
final class HydrantMark: MLNAnnotationView {
    /// What moves the middle of the view down, so that it is the drawing that sits on the point.
    let rest: CGVector

    init(_ sign: HydrantSign, color: UIColor) {
        let side: CGFloat = sign.isLeast ? 42 : 32
        let label = UILabel()
        label.font = .systemFont(ofSize: sign.isLeast ? 15 : 13, weight: sign.isLeast ? .heavy : .bold)
        label.textAlignment = .center
        label.text = sign.words
        label.textColor = sign.isOut || sign.isLeast ? .white : .black
        label.backgroundColor = sign.isOut ? UIColor(Color.critical) : sign.isLeast ? .black : .white
        label.sizeToFit()
        let tag = CGSize(width: label.bounds.width + 10, height: label.bounds.height + 3)
        let size = CGSize(width: max(side, tag.width), height: side + tag.height)
        rest = CGVector(dx: 0, dy: tag.height / 2)
        super.init(reuseIdentifier: nil)
        frame = CGRect(origin: .zero, size: size)
        let drawing = UIImageView(image: MapArt.hydrant(sign, color: color, side: side))
        drawing.frame = CGRect(x: (size.width - side) / 2, y: 0, width: side, height: side)
        label.frame = CGRect(x: (size.width - tag.width) / 2, y: side, width: tag.width, height: tag.height)
        label.layer.cornerRadius = 5
        label.layer.masksToBounds = true
        label.layer.borderWidth = 2
        label.layer.borderColor = (sign.isLeast ? .white : color).cgColor
        addSubview(drawing)
        addSubview(label)
        centerOffset = rest
        layer.zPosition = sign.isLeast ? 1.1 : 1
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }
}

/// A mark of the map layers: an exit on green, a milepost on white, a track's number on grey, a pole's on yellow.
final class LayerMark: MLNAnnotationView {
    init(_ mark: MapLayers.Mark) {
        super.init(reuseIdentifier: nil)
        let green = UIColor(red: 0.07, green: 0.42, blue: 0.24, alpha: 1), grey = UIColor(white: 0.25, alpha: 1)
        let (words, fill, ink, rim): (String, UIColor, UIColor, UIColor) = switch mark.kind {
        case .exit: (String(localized: "Exit \(mark.label)"), green, .white, .white)
        case .highwayMilepost: (String(localized: "MP \(mark.label)"), .white, green, green)
        case .railMilepost: (String(localized: "MP \(mark.label)"), .white, .black, grey)
        case .track: (mark.label, grey, .white, .white)
        case .pole: (mark.label, UIColor(red: 0.98, green: 0.84, blue: 0.25, alpha: 1), .black, grey)
        }
        let label = UILabel()
        label.font = .systemFont(ofSize: 12, weight: .bold)
        label.textAlignment = .center
        label.text = words
        label.textColor = ink
        label.backgroundColor = fill
        label.sizeToFit()
        frame = CGRect(x: 0, y: 0, width: max(20, label.bounds.width + 10), height: 20)
        label.frame = bounds
        label.layer.cornerRadius = mark.kind == .track ? 10 : 5
        label.layer.masksToBounds = true
        label.layer.borderWidth = 1.5
        label.layer.borderColor = rim.cgColor
        addSubview(label)
        layer.zPosition = 0.05                                // (under everything that is about the call)
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }
}

extension MapLayers.Mark {
    var title: String {
        switch kind {
        case .exit: route.isEmpty ? String(localized: "Exit \(label)") : String(localized: "Exit \(label) (\(route))")
        case .highwayMilepost: route.isEmpty ? String(localized: "Highway milepost \(label)") : String(localized: "Highway milepost \(label) (\(route))")
        case .railMilepost: String(localized: "Railroad milepost \(label)")
        case .track: String(localized: "Track \(label)")
        case .pole: String(localized: "Pole \(label)")
        }
    }
}

extension MapLayers.Mark {
    /// Farther out than this, marks like it would crowd. The lower rank goes first when two would cover each other.
    var fromZoom: Double { isTenth ? max(kind.fromZoom, 15.5) : kind.fromZoom }
    var rank: Int { isTenth ? 2 : kind.rank }
}

extension MapLayers.Kind {
    /// Farther out than this, marks of its kind would crowd.
    var fromZoom: Double {
        switch self {
        case .exit: 13
        case .highwayMilepost, .railMilepost: 14
        case .track: 15.5
        case .pole: 16
        }
    }

    /// The lower goes first when two would cover each other.
    var rank: Int {
        switch self {
        case .exit: 0
        case .highwayMilepost, .railMilepost: 1
        case .pole: 2
        case .track: 3
        }
    }
}

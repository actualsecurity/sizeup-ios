import SizeUpKit
import SwiftUI

/// The pre-plan kinds: the website's own drawings (preplan.js, 36 by 36).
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
    var fromZoom: Double { isTenth ? max(kind.fromZoom, MapLookFile.shared.zooms.tenths) : kind.fromZoom }
    var rank: Int { isTenth ? 2 : kind.rank }
}

extension MapLayers.Kind {
    /// Farther out than this, marks of its kind would crowd.
    var fromZoom: Double {
        let zooms = MapLookFile.shared.zooms
        return switch self {
        case .exit: zooms.exits
        case .highwayMilepost, .railMilepost: zooms.mileposts
        case .track: zooms.tracks
        case .pole: zooms.poles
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

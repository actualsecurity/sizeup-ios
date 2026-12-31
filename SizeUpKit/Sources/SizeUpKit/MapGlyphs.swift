import Foundation

/// The white shapes on the map's signs, on a 24 by 24 box, written once: the app draws these, and
/// `App/Resources/map-icons/map-icons.svg` (for the website) is made from them.
public struct MapGlyph: Sendable {
    /// What a layer is painted with: the sign's mark, or the colour under it (a hole cut into the mark).
    public enum Ink: Sendable { case mark, ground }

    public struct Layer: Sendable {
        /// SVG path data: M L H V C S Z only.
        public let path: String
        public let ink: Ink
        /// Nil: filled, a path inside another being a hole in it. Else a line this wide, its ends and corners round.
        public let width: Double?
    }

    public let name: String
    /// The name of the colour it lies on, as the map's look knows it.
    public let ground: String
    public let layers: [Layer]
}

extension MapGlyph {
    private static func fill(_ path: String, _ ink: Ink = .mark) -> Layer { Layer(path: path, ink: ink, width: nil) }
    private static func line(_ path: String, _ width: Double = 2.4, _ ink: Ink = .mark) -> Layer { Layer(path: path, ink: ink, width: width) }

    private static func number(_ value: Double) -> String {
        var text = String(format: "%.3f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// A circle as four curves.
    private static func circle(_ x: Double, _ y: Double, _ r: Double) -> String {
        let k = r * 0.5523
        let p = { (values: [Double]) in values.map(number).joined(separator: " ") }
        return "M\(p([x + r, y]))C\(p([x + r, y + k, x + k, y + r, x, y + r]))C\(p([x - k, y + r, x - r, y + k, x - r, y]))"
            + "C\(p([x - r, y - k, x - k, y - r, x, y - r]))C\(p([x + k, y - r, x + r, y - k, x + r, y]))z"
    }

    private static let flame = "M12.6 1.5c.7 3.6-1 5.2-2.7 7.1C8.3 10.3 6 12.3 6 15.7 6 19.6 8.8 22.5 12.2 22.5s6.3-2.7 6.3-6.5c0-3.3-1.7-5.6-3-7-.2 1.5-.8 2.5-1.9 3.1.5-3.9-.1-7.7-1-10.6z"
    private static let bolt = "M13.5 1.5 4.5 13.5h6L9 22.5l10-13h-6.5z"
    private static let drop = "M12 2C12 2 5 10.5 5 15.2 5 19.1 8.1 22 12 22s7-2.9 7-6.8C19 10.5 12 2 12 2z"
    private static let bell = [fill("M12 3C8 3 6.8 6.2 6.8 10v5L4 18h16l-2.8-3v-5C17.2 6.2 16 3 12 3z"), fill(circle(12, 20.6, 2.2))]

    public static func call(_ kind: MapCallKind) -> MapGlyph {
        let layers: [Layer] = switch kind {
        case .fire: [fill(flame)]
        case .ems: [fill("M9.5 3h5v6.5H21v5h-6.5V21h-5v-6.5H3v-5h6.5z")]
        case .alarm: bell
        case .gas: [fill("M12 1 23 12 12 23 1 12zM10.7 6h2.6v7.5h-2.6zM10.7 15.2h2.6v2.6h-2.6z")]
        case .water: [fill(drop)]
        case .wires: [fill(bolt)]
        case .vehicle: [fill("M6.5 3.5h11L20 10h2v8h-2v3h-4v-3H8v3H4v-3H2v-8h2zM7.7 5.8 6.3 10h11.4l-1.4-4.2zM5 13v2.6h3.5V13zM15.5 13v2.6H19V13z")]
        case .rescue:                                      // a ring buoy
            [fill(circle(12, 12, 10.5)), line("M4.6 4.6 19.4 19.4M19.4 4.6 4.6 19.4", 3, .ground), fill(circle(12, 12, 4.8), .ground),
             line(circle(12, 12, 4.8), 1.6)]
        case .other: [fill("M10 2.5h4l-.8 12.5h-2.4z"), fill(circle(12, 19.5, 2.4))]
        }
        return MapGlyph(name: "call-\(kind)", ground: "call", layers: layers)
    }

    public enum Rig: String, CaseIterable, Sendable { case arrow, truck, chiefCar, privateCar }

    public static func rig(_ part: Rig) -> MapGlyph {
        let car = [fill("M1.5 17v-4.5l3-1.2L8 7h8l3.5 4.3 3 1.2V17z"), fill(circle(6.5, 17.5, 2.6)), fill(circle(17.5, 17.5, 2.6))]
        let layers: [Layer] = switch part {
        case .arrow: [fill("M12 2 21 22 12 17.5 3 22z")]
        case .truck: [fill("M1 6.5h13.5v10H1zM15.5 9h4.3L23 12.6v3.9h-7.5z"), fill(circle(6, 18, 2.6)), fill(circle(18, 18, 2.6))]
        // (the beacon is what tells a chief's car from anyone's)
        case .chiefCar: car + [fill("M9 5.8V3.6C9 2.7 9.7 2 10.6 2h2.8c.9 0 1.6.7 1.6 1.6v2.2z")]
        case .privateCar: car
        }
        return MapGlyph(name: "rig-\(part.rawValue)", ground: "rig", layers: layers)
    }

    public static func site(_ kind: PreplanKind) -> MapGlyph {
        let layers: [Layer] = switch kind {
        case .knoxBox: [line(circle(7, 12, 4)), line("M11 12h11M17.5 12v4.5M21.5 12v3.5")]                       // a key
        case .fdc: [line("M6.5 6.5 12 13l5.5-6.5M12 13v8.5"), fill(circle(6, 5.5, 3)), fill(circle(18, 5.5, 3))]  // two inlets into one
        case .standpipeRiser:                              // a riser with an outlet each side
            [fill("M10 2h4v20h-4z"), fill("M14 6.5h5v2.6h-5zM5 14.5h5v2.6H5z"), fill(circle(20, 7.8, 2.4)), fill(circle(4, 15.8, 2.4))]
        case .sprinklerValve: [fill("M3 10v11l9-5.5zM21 10v11l-9-5.5z"), line("M12 15.5V5M7 4.5h10")]             // a valve
        case .alarmPanel: bell
        case .gasShutoff: [fill(flame)]
        case .electricShutoff: [fill(bolt)]
        case .waterShutoff: [fill(drop)]
        case .elevator: [line("M5 3h14v18H5z"), fill("M12 5.5 15.8 10.5H8.2zM12 18.5 8.2 13.5h7.6z")]           // a car, up and down
        case .roofAccess: [line("M7 2v20M17 2v20M7 6h10M7 12h10M7 18h10")]
        case .gateAccess: [line("M4 6v16M20 6v16M4 10h16M4 18h16M4 18 20 10")]                                   // posts, rails, brace
        case .hazmatStorage: [line("M12 2 22 12 12 22 2 12z"), line("M7 7l10 10M17 7 7 17", 1.6)]                // the 704 diamond
        case .solarDisconnect:                             // the sun
            [fill(circle(12, 12, 4.6)), line("M12 1.5v3.5M12 19v3.5M1.5 12H5M19 12h3.5M4.6 4.6 7 7M17 17l2.4 2.4M19.4 4.6 17 7M7 17l-2.4 2.4")]
        case .other: [line(circle(12, 12, 8)), fill(circle(12, 12, 3))]                                          // a ringed dot
        }
        return MapGlyph(name: "site-\(kind.rawValue)", ground: "site", layers: layers)
    }

    public static let hydrant = MapGlyph(name: "hydrant", ground: "hydrant", layers: [
        fill("M9.5 2h5v1.7C16 4.5 17 5.8 17.2 7.5H19v2.3h-1.7v2h2.5v4.7h-2.5V20H19v2H5v-2h1.7v-3.5H4.2v-4.7h2.5v-2H5V7.5h1.8C7 5.8 8 4.5 9.5 3.7z")])
    public static let closure = MapGlyph(name: "closure", ground: "closure", layers: [fill("M5 10h14v4H5z")])
    /// Its mark is in the sign's ink, not white: it lies on a pale tile by day.
    public static let firehouse = MapGlyph(name: "firehouse", ground: "firehouse", layers: [
        fill("M12 2.5 1.5 10H4v11.5h16V10h2.5zM7.5 12h9v9.5h-9zM8.5 13.5v1.8h7v-1.8zM8.5 16.5v1.8h7v-1.8z")])

    public static var all: [MapGlyph] {
        MapCallKind.allCases.map(call) + Rig.allCases.map(rig) + PreplanKind.allCases.map(site) + [hydrant, closure, firehouse]
    }

    /// Every glyph as a symbol of one file. The mark takes the colour of the text; a hole takes `--ground`.
    public static var svg: String {
        let symbols = all.map { glyph in
            let paths = glyph.layers.map { layer in
                let color = layer.ink == .mark ? "currentColor" : "var(--ground)"
                return if let width = layer.width {
                    "    <path d=\"\(layer.path)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"\(number(width))\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>"
                } else {
                    "    <path d=\"\(layer.path)\" fill=\"\(color)\" fill-rule=\"evenodd\"/>"
                }
            }
            return "  <symbol id=\"\(glyph.name)\" viewBox=\"0 0 24 24\" data-ground=\"\(glyph.ground)\">\n\(paths.joined(separator: "\n"))\n  </symbol>"
        }
        return "<!-- Made from SizeUpKit's MapGlyphs.swift: Tools/map-icons.sh. Do not edit. -->\n<svg xmlns=\"http://www.w3.org/2000/svg\">\n"
            + symbols.joined(separator: "\n") + "\n</svg>\n"
    }
}

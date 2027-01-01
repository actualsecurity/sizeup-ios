import Foundation

/// The vehicles the maps draw from above, as the website does.
public enum VehicleKind: String, CaseIterable, Sendable {
    case engine, ladder, tower, rescue, suv, arff, other

    /// As `icon_of` in the hub's `mapview.py`: by the unit's `kind`, then, where that says nothing, by its code. An
    /// `icon` of the hub's, should one come, wins.
    public init(kind: String, name: String, icon: String? = nil) {
        if let said = icon.flatMap(VehicleKind.init(rawValue:)) {
            self = said
            return
        }
        switch kind {
        case "engine": self = .engine
        case "ladder": self = .ladder
        case "tower": self = .tower
        case "rescue": self = .rescue
        case "chief", "utility": self = .suv
        case "", "other", "agency":
            let code = name.trimmingCharacters(in: .whitespaces).uppercased()
            self = if code.wholeMatch(of: /AP\d+/) != nil { .arff }
                else if code.wholeMatch(of: /(BAT|FC)\d+/) != nil || code.hasPrefix("CHIEF") { .suv }
                else { .other }
        default: self = .other
        }
    }
}

/// One kind's drawing: our own, brought over from the website (`VehicleShapes.swift`).
public struct VehicleShape: Sendable {
    public struct Layer: Sendable {
        /// The website's class names, which say how it is painted (`cadmap.css`): "b" is the body.
        public let style: String
        /// SVG path data: M, L, C and Z only.
        public let path: String
        init(_ style: String, _ path: String) { (self.style, self.path) = (style, path) }
    }

    public let length, width, leastLength, leastWidth: Double
    public let layers: [Layer]

    /// Every kind as a symbol of one file, for whoever else draws them.
    public static var svg: String {
        let symbols = VehicleKind.allCases.map { kind in
            let shape = of(kind)
            let paths = shape.layers.map { "    <path class=\"\($0.style)\" d=\"\($0.path)\"/>" }.joined(separator: "\n")
            return "  <symbol id=\"vehicle-\(kind.rawValue)\" viewBox=\"0 0 \(Int((shape.width * 10).rounded())) "
                + "\(Int((shape.length * 10).rounded()))\" preserveAspectRatio=\"none\">\n\(paths)\n  </symbol>"
        }
        return "<!-- Made from SizeUpKit's VehicleShapes.swift: Tools/map-vehicles.sh. Do not edit. -->\n"
            + "<svg xmlns=\"http://www.w3.org/2000/svg\">\n" + symbols.joined(separator: "\n") + "\n</svg>\n"
    }
}

/// How big each kind is drawn: its real length and width (`VehicleShape`) by one rule, so that a ladder is longer than an
/// engine, and an engine longer and wider than a chief's car. Under "vehicles" in map-look.json.
public struct VehicleScale: Sendable, Decodable, Equatable {
    /// An engine's length on the screen, in points, at every zoom and on both maps: every length follows from it.
    public let engineLength: Double
    /// Points of width for a metre, wider than true so that the number fits.
    public let widthPerMeter: Double
    /// A car's least length: at its own scale there is no room for a number on it.
    public let carLength: Double
    /// Farther out than this zoom a rig keeps the size it has against the map there, and shrinks with the streets...
    public let fullFromZoom: Double
    /// ...down to this: an engine's and a car's least length on the screen, so that no rig is lost.
    public let leastEngine, leastCar: Double

    public static let standard = VehicleScale(engineLength: 50, widthPerMeter: 8.2, carLength: 34, fullFromZoom: 15.5, leastEngine: 16, leastCar: 11)

    public static let shared: VehicleScale = {
        struct Look: Decodable { let vehicles: VehicleScale? }
        let file = Bundle.module.url(forResource: "map-look", withExtension: "json")
        return file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Look.self, from: $0) }?.vehicles ?? standard
    }()

    /// The engine's length to draw everything by: one size, and once the map's own scale makes an engine longer than
    /// that, its real length. One figure for all kinds, so that they never change places in size.
    public func engineLength(metersPerPoint: Double?) -> Double {
        guard let metersPerPoint, metersPerPoint > 0 else { return engineLength }
        return max(engineLength, VehicleShape.of(.engine).length / metersPerPoint)
    }

    /// The lengths of an engine that pictures are made for; in between, the map scales them.
    public static let pictures: [Double] = [50, 62, 78, 105]

    /// The picture for an engine `engine` long: the next one up, and how much of it to draw.
    public static func picture(for engine: Double) -> (length: Double, scale: Double) {
        let engine = min(engine, pictures[pictures.count - 1])
        let length = pictures.first { $0 >= engine } ?? pictures[pictures.count - 1]
        return (length, engine / length)
    }

    /// How much of its picture a rig is drawn at: all of it from `fullFromZoom` inward, half of it for each zoom
    /// farther out, never less than leaves an engine `leastEngine` and a car `leastCar`.
    public func screenScale(zoom: Double) -> Double {
        min(1, max(max(leastEngine / engineLength, leastCar / carLength), pow(2, zoom - fullFromZoom)))
    }

    /// The zoom from which, going out, a rig is at its least.
    public var leastZoom: Double { fullFromZoom + log2(screenScale(zoom: -100)) }

    /// Nose to tail and across, in points, when an engine is `engine` long.
    public func size(_ kind: VehicleKind, engine: Double) -> (length: Double, width: Double) {
        let shape = VehicleShape.of(kind), perMeter = engine / VehicleShape.of(.engine).length
        var length = (shape.length * perMeter).rounded()
        if kind == .suv || kind == .other { length = max(length, carLength) }
        return (length, (shape.width * max(widthPerMeter, perMeter)).rounded())
    }
}

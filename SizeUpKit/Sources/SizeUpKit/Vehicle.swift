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
    /// An engine's length on the Map page, in points: every length follows from it.
    public let engineLength: Double
    /// How much bigger close in on a call.
    public let inCall: Double
    /// Points of width for a metre, wider than true so that the number fits.
    public let widthPerMeter: Double
    /// A car's least length: at its own scale there is no room for a number on it.
    public let carLength: Double

    public static let standard = VehicleScale(engineLength: 44, inCall: 1.3, widthPerMeter: 7.2, carLength: 30)

    public static let shared: VehicleScale = {
        struct Look: Decodable { let vehicles: VehicleScale? }
        let file = Bundle.module.url(forResource: "map-look", withExtension: "json")
        return file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Look.self, from: $0) }?.vehicles ?? standard
    }()

    /// The engine's length to draw everything by: the page's or the call's, and once the map's own scale makes an engine
    /// longer than that, its real length. One figure for all kinds, so that they never change places in size.
    public func engineLength(isInCall: Bool, metersPerPoint: Double? = nil) -> Double {
        let least = engineLength * (isInCall ? inCall : 1)
        guard let metersPerPoint, metersPerPoint > 0 else { return least }
        return max(least, VehicleShape.of(.engine).length / metersPerPoint)
    }

    /// Nose to tail and across, in points, when an engine is `engine` long.
    public func size(_ kind: VehicleKind, engine: Double) -> (length: Double, width: Double) {
        let shape = VehicleShape.of(kind), perMeter = engine / VehicleShape.of(.engine).length
        // (how far from the page's size towards the call's: the car's least and the widening grow with it, no further)
        let grown = min(engine, engineLength * inCall) / engineLength
        var length = (shape.length * perMeter + 1e-6).rounded(.down)
        if kind == .suv || kind == .other { length = max(length, (carLength * grown + 1e-6).rounded(.down)) }
        return (length, (shape.width * max(widthPerMeter * grown, perMeter)).rounded())
    }
}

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

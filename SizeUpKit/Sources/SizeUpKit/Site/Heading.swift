import Foundation

/// The direction a photo faces, in degrees clockwise from north.
public enum Heading {
    public static func normal(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        let rest = degrees.truncatingRemainder(dividingBy: 360)
        let turned = rest < 0 ? rest + 360 : rest
        return turned >= 360 ? 0 : turned
    }

    /// "N", "NE" ...
    public static func name(_ degrees: Double) -> String {
        ["N", "NE", "E", "SE", "S", "SW", "W", "NW"][Int((normal(degrees) / 45).rounded()) % 8]
    }

    /// The same, as it is said.
    public static func word(_ degrees: Double) -> String {
        ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"][Int((normal(degrees) / 45).rounded()) % 8]
    }

    /// Where the back camera points, from how the phone lies (Core Motion's rotation matrix, its x axis to north and z
    /// up): right whichever way up the phone is held. Nil when it looks more down or up than anywhere.
    public static func camera(m31: Double, m32: Double) -> Double? {
        guard (m31 * m31 + m32 * m32).squareRoot() > 0.3 else { return nil }
        return normal(atan2(m32, -m31) * 180 / .pi)
    }
}

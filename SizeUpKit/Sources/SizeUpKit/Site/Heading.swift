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

    /// The compass as iOS gives it: nil while it says it can't be trusted (a negative accuracy). Its true north needs
    /// the phone's position, and is negative without; magnetic north is then close enough to start the arrow from.
    public static func compass(true trueNorth: Double, magnetic: Double, accuracy: Double) -> Double? {
        guard accuracy >= 0 else { return nil }
        let degrees = trueNorth >= 0 ? trueNorth : magnetic
        return degrees >= 0 ? normal(degrees) : nil
    }
}

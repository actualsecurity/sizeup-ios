import Foundation

/// How long somebody goes on duty for, in whole hours: what the slider picks.
public enum DutyLength {
    public static let range = 1...24
    /// Where the slider stands for somebody who isn't on yet.
    public static let usual = 12

    /// The hours left until `end`, to the nearest one. Nil where no time ends it, or it has passed.
    public static func left(until end: Date?, at now: Date) -> Int? {
        guard let end, end > now else { return nil }
        let hours = (end.timeIntervalSince(now) / 3600).rounded()
        return Int(min(max(hours, Double(range.lowerBound)), Double(range.upperBound)))
    }

    public static func end(after hours: Int, from now: Date) -> Date { now.addingTimeInterval(TimeInterval(hours) * 3600) }

    public static func said(_ hours: Int) -> String { hours == 1 ? "1 hour" : "\(hours) hours" }
}

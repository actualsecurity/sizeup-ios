import Foundation

/// A word from the phone to its owner before the sign-in runs out: after that no alert comes, and nobody would notice.
public struct SignInWarning: Hashable, Sendable {
    /// Days before the end; 0 is the end itself.
    public let days: Int
    public let at: Date
    public var id: String { Self.id(days) }

    private static func id(_ days: Int) -> String { "sign-in:\(days)" }
    private static let allDays = [14, 3, 1, 0]
    public static let allIDs = allDays.map(id)
    /// From when the app itself says so.
    public static func isDue(_ ends: Date, now: Date) -> Bool { ends.timeIntervalSince(now) < 14 * 86400 }

    /// Those still to come. The early ones at ten in the morning: nobody signs in at the hour they happened to the last time.
    public static func coming(before ends: Date, now: Date, calendar: Calendar = .current) -> [SignInWarning] {
        allDays.compactMap { days in
            guard days > 0 else { return SignInWarning(days: 0, at: ends) }
            return calendar.date(byAdding: .day, value: -days, to: ends).flatMap { calendar.date(bySettingHour: 10, minute: 0, second: 0, of: $0) }
                .map { SignInWarning(days: days, at: $0) }
        }.filter { $0.at > now }
    }
}

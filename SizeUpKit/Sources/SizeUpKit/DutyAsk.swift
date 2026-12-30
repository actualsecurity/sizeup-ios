import Foundation

/// The one card on the list of calls that asks for automatic duty. Never on the same day as a card about location
/// sharing (`RigAsk`), in either order.
public enum DutyAsk {
    /// `isAskable`: `AreaSession.isAskable`. `rig`: the location card that wants to be up now. `rigShown`: when one last was.
    public static func isDue(isAskable: Bool, isQuiet: Bool, isAlertsAsked: Bool, rig: RigAsk?, rigShown: Date?, now: Date,
                             calendar: Calendar = .current) -> Bool {
        isAskable && isQuiet && isAlertsAsked && rig == nil && !(rigShown.map { calendar.isDate($0, inSameDayAs: now) } ?? false)
    }

    /// Automatic duty is on and iOS doesn't let it work: said at every opening, until it is put right or, where the
    /// person closed it, until the next day.
    public static func isNeedDue(_ need: LocationNeed?, isQuiet: Bool, closed: Date?, now: Date, calendar: Calendar = .current) -> Bool {
        need != nil && isQuiet && !(closed.map { calendar.isDate($0, inSameDayAs: now) } ?? false)
    }

    /// The other way round: a location card waits for another day.
    public static func holdsRig(dutyShown: Date?, now: Date, calendar: Calendar = .current) -> Bool {
        dutyShown.map { calendar.isDate($0, inSameDayAs: now) } ?? false
    }
}

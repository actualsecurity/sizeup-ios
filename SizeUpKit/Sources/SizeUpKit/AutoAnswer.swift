import Foundation

/// Which call an automation may answer (sizeup docs/mobile-api.md 10.3). The hub holds to the same, and its word is final.
public enum AutoAnswer {
    /// How long after it came in a call can still be answered by an automation.
    public static let window: TimeInterval = 30 * 60

    public enum Refusal: Hashable, Sendable {
        /// The hub doesn't take them.
        case off
        /// The person answered by hand, or took an answer back.
        case byHand
        /// The person took an automation's answer back: no other is taken for this call.
        case undone
        case closed, notice, notOurs, tooOld
        /// The hub said no, without saying more.
        case notTaken
    }

    /// What became of one that was asked for.
    public enum Sent: Hashable, Sendable {
        case sent
        /// Kept on this phone. `why`: nil when the hub hasn't been heard from at all.
        case waiting(why: HubFailure?)
        case refused(Refusal)
    }

    /// Something to tell the person, who may not be looking: what was sent for which call (`line`), and Undo.
    public enum News: Equatable, Sendable {
        case sent(Statement.Answer, call: String, line: String)
        case waiting(Statement.Answer, call: String, line: String)
        case dropped(Refusal, call: String, line: String)
        case undone(call: String)
        case notUndone(Refusal, call: String)
        /// Undo is said and waits for signal.
        case undoWaiting(call: String)
        /// Answered by hand: the word of the automation's, and its Undo, are out of date.
        case byHand(call: String)
    }

    /// Why `answer` may not be sent for this call now; nil when it may. `mine`: what the hub has of the person's own.
    public static func refusal(_ answer: Statement.Answer, for call: SizeUp, mine: Answer?) -> Refusal? {
        if !call.isOpen { return .closed }
        if call.isNotice { return .notice }
        if !call.isOurs { return .notOurs }
        if let mine, !mine.isAutomatic { return .byHand }
        // ("arrived" after an automation's own "coming": the drive can take longer)
        let isAfterComing = answer == .arrived && (mine?.said == .toStation || mine?.said == .toScene)
        if !isAfterComing, call.asOf.timeIntervalSince(call.created) > window { return .tooOld }
        return nil
    }
}

extension SizeUp {
    /// The call in a few words, for a notification.
    var line: String { "\(detail.isEmpty ? kind : "\(kind), \(detail)"), \(address)" }
}

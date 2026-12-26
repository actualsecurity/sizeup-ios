import SizeUpKit
import SwiftUI

/// What the app says it did, where no screen shows it by itself.
struct Said: Equatable {
    let title: String
    var detail = ""

    /// The two as one, for Siri.
    var sentence: String { detail.isEmpty ? title : "\(title). \(detail)" }

    /// Nil: the screen it leads to says it.
    init?(_ done: QuickActions.Done) {
        switch done {
        case .newest: return nil
        case .signedOut: self.init("Sign in first")
        case .locked: self.init("Unlock your iPhone first")
        case .noOpenCalls: self.init("No open calls")
        case .cannotRead(let failure): self.init("Can't get the calls", "\(failure.title). \(failure.advice)")
        case .onDuty(let until, let already):
            self.init(already ? "You're already on duty" : "You're on duty", until.map { "Until \($0.day(from: .now))" } ?? "")
        case .offDuty(let already): self.init(already ? "You're already off duty" : "You're off duty")
        case .dutyNotSent(let on, let why):
            let what = why.map { $0 == .unreachable ? "" : "\($0.title). " } ?? ""
            let when = what.isEmpty ? "when you have signal" : "by itself"
            self.init("Not sent yet", "\(what)\(on ? "On" : "Off") duty is saved on this iPhone. It goes \(when).")
        case .tooSlow: self.init("Taking too long", "Nothing was changed.")
        case .autoOff: self.init("Answering by shortcut isn't available yet")
        case .noCallToAnswer: self.init("No call to answer", "Nothing was sent.")
        case .which: self.init("More than one call", "Nothing was sent.")
        case .answered(.sent, let answer, _): self.init("Sent: \(answer.title)", "Undo it in Sizeup.")
        case .answered(.waiting(let why), let answer, _):
            let when = why.map { $0 == .unreachable ? "It goes when you have signal." : "\($0.title). It goes by itself." } ?? "It goes when you have signal."
            self.init("Not sent yet", "\(answer.title). \(when)")
        case .answered(.refused(let why), _, _): self.init(why.words, "Nothing was sent.")
        case .dutyNotRecorded: self.init("Not recorded", "Set your duty on the Duty tab.")
        case .noDuty: self.init("Duty isn't available")
        case .notAllowed: self.init("Your account can't set duty")
        }
    }

    private init(_ title: String, _ detail: String = "") { (self.title, self.detail) = (title, detail) }
}

extension AutoAnswer.Refusal {
    var words: String {
        switch self {
        case .off: String(localized: "Answering by shortcut isn't available")
        case .byHand: String(localized: "You answered this call yourself")
        case .undone: String(localized: "You undid the answer for this call")
        case .closed: String(localized: "That call is closed")
        case .notice, .notOurs: String(localized: "Not a call to answer")
        case .tooOld: String(localized: "That call is over 30 minutes old")
        case .notTaken: String(localized: "It wasn't taken")
        }
    }
}

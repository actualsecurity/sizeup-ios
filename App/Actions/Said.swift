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
        case .dutyNotRecorded: self.init("Not recorded", "Set your duty on the Duty tab.")
        case .noDuty: self.init("Duty isn't available")
        case .notAllowed: self.init("Your account can't set duty")
        }
    }

    private init(_ title: String, _ detail: String = "") { (self.title, self.detail) = (title, detail) }
}

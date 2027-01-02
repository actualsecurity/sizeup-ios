import SizeUpKit
import SwiftUI

/// How long a call has run, by the hub's clock.
struct Elapsed: View {
    let since: Date
    @Environment(LiveHub.self) private var live

    var body: some View {
        // (not known when: nothing rather than a made-up time)
        if since != .distantPast {
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                let seconds = max(0, live.now(tick.date).timeIntervalSince(since))
                Text(Duration.seconds(seconds), format: .time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond))
                    .monospacedDigit()
                    .accessibilityLabel(Text(Duration.seconds(seconds), format: .units(allowed: [.hours, .minutes], width: .wide)))
            }
        }
    }
}

extension Standing {
    /// How long a notice has left, in a few words.
    func left(now: Date) -> String {
        switch end(now: now) {
        case .open: String(localized: "No end time")
        case .left(_, let minutes): String(localized: "\(Duration.seconds(minutes * 60).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 2))) left")
        case .due(let until): String(localized: "Was due \(until.day(from: now))")
        }
    }
}

extension View {
    /// Asks where the units are while a map that shows them is in front, and only then.
    func followingRigs(_ live: LiveHub, while isInFront: Bool) -> some View {
        task(id: isInFront) { if isInFront { await live.followRigs() } }
    }
}

/// Shown while the hub can't be reached: the screen under it is the last thing known, not the present.
struct StaleBanner: View {
    /// The call on screen; nil for the list.
    var call: SizeUp.ID?
    /// `updating` comes and goes by itself: on a page with answers it is said where it moves none of them (#129).
    enum Part { case all, failures, updating }
    var part = Part.all
    /// Told how tall it is, when it says something.
    var measured: (CGFloat) -> Void = { _ in }
    @Environment(LiveHub.self) private var live

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { tick in
            let words = words(at: tick.date)
            if !words.isEmpty {
                StaleWords(words: words).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured($0) }
            }
        }
    }

    private func words(at time: Date) -> [String] {
        var words: [String] = []
        if part == .updating {
            return live.boardFailure == nil && call.flatMap({ live.callFailure[$0] }) == nil ? updating(at: time) : []
        }
        if let call, let failure = live.callFailure[call], let read = live.opened[call]?.asOf ?? live.boardAsOf {
            words.append("\(failure.title). Last update \(read.clock)")
        }
        if let failure = live.boardFailure {
            // Read apart from the call, so said apart: with the call up to date, a mayday could still not show.
            if call != nil { words.append(live.boardAsOf.map { "No maydays or alarms since \($0.clock)" } ?? "Not getting maydays or alarms") }
            else if let read = live.boardAsOf { words.append("\(failure.title). Last update \(read.clock)") }
        } else if words.isEmpty, part == .all {
            words = updating(at: time)
        }
        return words
    }

    private func updating(at time: Date) -> [String] {
        if let call, live.isCallOld(call, at: time), let read = live.opened[call]?.asOf { return ["Updating. Last update \(read.clock)"] }
        if live.isBoardOld(at: time), let read = live.boardAsOf { return ["Updating. Last update \(read.clock)"] }
        return []
    }
}

struct StaleWords: View {
    let words: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) { ForEach(words, id: \.self) { Label($0, systemImage: "wifi.exclamationmark") } }
            .font(.subheadline.bold())
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal).padding(.vertical, 10)
            .background(Color.stale, ignoresSafeAreaEdges: [])
            .accessibilityElement(children: .combine)
    }
}

/// The system's own list headings are too faint outdoors, and stop growing with the text size.
struct ListHeading: View {
    let title: LocalizedStringKey

    var body: some View { Text(title).font(.subheadline.bold()).foregroundStyle(.quiet).textCase(nil) }
}

extension Text {
    /// A unit's status: "OOS" for the eye, the words for VoiceOver.
    static func status(_ status: String) -> Text { Text(StatusWords.shown(status)).accessibilityLabel(StatusWords.spoken(status)) }
}

extension Date {
    /// "15:16": 24-hour whatever the phone is set to, as it is said on the radio.
    var clock: String {
        formatted(Date.VerbatimFormatStyle(format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian)))
    }
}

extension HubFailure {
    var title: String {
        switch self {
        case .signInNeeded: "Not signed in"
        case .accountInactive: "Account turned off"
        case .notAllowed: "Not allowed"
        case .tooManyPhones: "Too many phones"
        case .updateNeeded: "Update the app"
        case .phoneLocked: "Phone not unlocked yet"
        case .noSuchCall: "Call not found"
        case .notServed: "Not available yet"
        case .busy: "Sizeup is busy"
        case .unreachable: "No connection"
        case .unexpected: "Something went wrong"
        }
    }

    var advice: String {
        switch self {
        case .signInNeeded: "Sign in again."
        case .accountInactive, .notAllowed: "Ask a Sizeup admin."
        case .tooManyPhones: "Ask a Sizeup admin to remove one you no longer use."
        case .updateNeeded: "This version no longer works."
        case .phoneLocked: "Unlock it once."
        case .noSuchCall: "It may have been merged into another call."
        case .busy, .unreachable: "Trying again."
        case .unexpected, .notServed: "The app may need an update."
        }
    }
}

extension SizeUp {
    var title: String { detail.isEmpty ? kind : "\(kind) · \(detail)" }

    /// The call in Apple Maps, by its map point: an address alone may be found in another town.
    var directions: URL? {
        point.flatMap { URL(string: "https://maps.apple.com/?daddr=\($0.latitude),\($0.longitude)&dirflg=d") }
    }
}

extension SizeUp.Topic {
    var title: String {
        switch self {
        case .hazards: String(localized: "Hazards")
        case .access: String(localized: "Access")
        case .protection: String(localized: "Fire protection")
        case .shutoffs: String(localized: "Shutoffs")
        case .occupants: String(localized: "Occupants")
        case .other: String(localized: "Other")
        }
    }
}

extension ShapeStyle where Self == Color {
    /// For what matters less. Still 7:1: the system's own gray can't be read in sunlight.
    static var quiet: Color { Color(uiColor: UIColor { UIColor(white: $0.userInterfaceStyle == .dark ? 0.74 : 0.32, alpha: 1) }) }
}

extension Color {
    /// PCFD red, light enough to read as text on black.
    static let emergency = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.93, green: 0.39, blue: 0.46, alpha: 1) : UIColor(red: 0.78, green: 0.06, blue: 0.18, alpha: 1) })
    /// Behind white text: 6:1, by day and by night.
    static let critical = Color(red: 0.72, green: 0.05, blue: 0.16)
    static let good = Color(red: 0.10, green: 0.45, blue: 0.22)
    /// The same green as text, by day and by night.
    static let there = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.46, green: 0.82, blue: 0.56, alpha: 1) : UIColor(red: 0.10, green: 0.45, blue: 0.22, alpha: 1) })
    static let stale = Color(red: 0.94, green: 0.69, blue: 0.24)
    static let drill = Color(red: 0.16, green: 0.32, blue: 0.62)
    /// Behind white text: a rig shown first, the person's own.
    static let mine = Color(red: 0.00, green: 0.38, blue: 0.42)
    /// PCFD is dispatching: neither an alarm's red, a drill's blue nor the yellow of old news.
    static let ourDispatch = Color(red: 0.36, green: 0.16, blue: 0.56)
}

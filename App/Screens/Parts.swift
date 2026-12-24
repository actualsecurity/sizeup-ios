import SizeUpKit
import SwiftUI

/// How long a call has run, by the hub's clock.
struct Elapsed: View {
    let since: Date
    @Environment(LiveHub.self) private var live

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
            let seconds = max(0, live.now(tick.date).timeIntervalSince(since))
            Text(Duration.seconds(seconds), format: .time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond))
                .monospacedDigit()
                .accessibilityLabel(Text(Duration.seconds(seconds), format: .units(allowed: [.hours, .minutes], width: .wide)))
        }
    }
}

/// Shown while the hub can't be reached: the screen under it is the last thing known, not the present.
struct StaleBanner: View {
    /// The call on screen; nil for the list.
    var call: SizeUp.ID?
    @Environment(LiveHub.self) private var live

    var body: some View {
        if let words {
            Label(words, systemImage: "wifi.exclamationmark")
                .font(.subheadline.bold())
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal).padding(.vertical, 10)
                .background(Color.stale, ignoresSafeAreaEdges: [])
                .accessibilityElement(children: .combine)
        }
    }

    private var words: String? {
        if let call, let failure = live.callFailure[call], let read = live.opened[call]?.asOf ?? live.boardAsOf {
            return "\(failure.title). Last update \(read.clock)"
        }
        guard let failure = live.boardFailure else { return nil }
        // The call is up to date, or the list was never read: either way, a mayday would not show.
        guard let read = live.boardAsOf else { return call == nil ? nil : "Not getting maydays or alarms" }
        return call == nil ? "\(failure.title). Last update \(read.clock)" : "No maydays or alarms since \(read.clock)"
    }
}

extension Date {
    /// "15:16": 24-hour whatever the phone is set to, as it is said on the radio.
    var clock: String {
        formatted(Date.VerbatimFormatStyle(format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian)))
    }
}

extension Fact {
    /// Its pin on the map, and beside its line below.
    var symbol: String {
        switch kind {
        case "knox_box", "gate_access": "key.fill"
        case "fdc", "standpipe_riser", "sprinkler_valve": "drop.fill"
        case "alarm_panel": "bell.fill"
        case "gas_shutoff": "flame.fill"
        case "electric_shutoff": "bolt.fill"
        case "water_shutoff": "spigot.fill"
        case "solar_disconnect": "sun.max.fill"
        case "elevator": "arrow.up.arrow.down"
        case "roof_access": "arrow.up.to.line"
        case "hazmat_storage": "exclamationmark.triangle.fill"
        default: "mappin"
        }
    }
}

extension HubFailure {
    var title: String {
        switch self {
        case .signInNeeded: "Not signed in"
        case .accountInactive: "Account turned off"
        case .noSuchCall: "Call not found"
        case .busy: "Hub is busy"
        case .unreachable: "No connection"
        case .unexpected: "Can't read the hub"
        }
    }

    var advice: String {
        switch self {
        case .signInNeeded: "Sign-in isn't built yet."
        case .accountInactive: "Ask a sizeup admin."
        case .noSuchCall: "It may have been merged into another call."
        case .busy, .unreachable: "Trying again."
        case .unexpected: "The app may need an update."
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
    var title: LocalizedStringKey {
        switch self {
        case .hazards: "Hazards"
        case .access: "Access"
        case .protection: "Fire protection"
        case .shutoffs: "Shutoffs"
        case .occupants: "Occupants"
        case .other: "Other"
        }
    }
}

extension Color {
    /// PCFD red, light enough to read as text on black.
    static let emergency = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.93, green: 0.39, blue: 0.46, alpha: 1) : UIColor(red: 0.78, green: 0.06, blue: 0.18, alpha: 1) })
    /// Behind white text: 6:1, by day and by night.
    static let critical = Color(red: 0.72, green: 0.05, blue: 0.16)
    static let stale = Color(red: 0.94, green: 0.69, blue: 0.24)
    static let drill = Color(red: 0.16, green: 0.32, blue: 0.62)
}

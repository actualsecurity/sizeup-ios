import Foundation
import SizeUpAPI

/// What is happening around the address that changes how a crew arrives or works.
public struct Outside: Hashable, Sendable {
    public struct Weather: Hashable, Sendable {
        public let at: Date
        public let windMph, gustMph: Int?
        /// The compass point it blows from; empty when not known.
        public let windFrom: String
        public let temperature: Int?
        /// "freezing", "heat", or empty.
        public let concern: String
        /// Empty when there is none, or it isn't known.
        public let precipitation: String
    }

    public struct Alert: Hashable, Sendable {
        public let event, level: String
        public let until: Date?
        /// When it takes effect, if it wasn't in effect when the hub answered.
        public let starts: Date?
    }

    public struct Road: Hashable, Sendable {
        /// The hub's own sentence.
        public let text: String
        /// Its code ("full", "lanes"); empty when the source doesn't say.
        public let closure: String
        /// Empty when not known.
        public let road: String
        public let until, updated: Date?
        public let isOnWayIn: Bool
        public let stations: [String]
        public let feet: Int
    }

    public struct Roads: Hashable, Sendable {
        public let checked: Date?
        /// The feeds read lately.
        public let sources: [String]
        public let wayInChecked: Bool
        public let items: [Road]
    }

    /// A railroad or a highway beside the address.
    public struct Beside: Hashable, Sendable {
        public let name: String
        public let feet: Int
        public let note: String
    }

    /// nil: not known, as `alerts` and `roads`.
    public let weather: Weather?
    public let alerts: [Alert]?
    /// When the alerts were last read.
    public let alertsChecked: Date?
    public let roads: Roads?
    /// Empty: none beside it, or not known.
    public let rail, highways: [Beside]
}

/// One thing to say about the surroundings, in the order a crew needs them.
public struct OutsideLine: Hashable, Sendable, Identifiable {
    public enum Kind: Sendable { case alert, road, rail, highway, weather }

    public let id: String
    public let kind: Kind
    public let text: String
    /// Empty when there is nothing to add.
    public let detail: String
    /// A danger or something in the way, not only a fact.
    public let isWarning: Bool
    /// All of it, behind a tap; empty when the line already says it all.
    public let more: [String]
}

extension Outside {
    /// An observation is hourly; the other sources are read every few minutes.
    static let oldWeather: TimeInterval = 75 * 60
    static let oldReading: TimeInterval = 30 * 60
    /// From here the wind is something to act on, not only to know.
    static let strongWind = 15, strongGust = 25

    /// What there is to act on at `now`, by the hub's clock. Empty when there is nothing: the screen then shows no card.
    public func lines(now: Date, calendar: Calendar = .current) -> [OutsideLine] {
        var lines: [OutsideLine] = []
        func add(_ kind: OutsideLine.Kind, _ text: String, _ detail: [String], warning: Bool = true, more: [String] = []) {
            lines.append(.init(id: "\(lines.count)", kind: kind, text: text, detail: detail.filter { !$0.isEmpty }.joined(separator: " · "),
                               isWarning: warning, more: more.filter { !$0.isEmpty }))
        }
        func clock(_ date: Date) -> String { Self.time(date, now: now, calendar: calendar) }
        func age(_ read: Date?, _ limit: TimeInterval) -> String {
            guard let read, now.timeIntervalSince(read) > limit else { return "" }
            return "As of \(clock(read))"
        }
        func alert(_ alert: Alert) {
            let from = alert.starts.flatMap { $0 > now ? " from \(clock($0))" : nil } ?? ""
            let until = alert.until.map { " until \(clock($0))" } ?? ""
            add(.alert, alert.event + from + until, [age(alertsChecked, Self.oldReading)], warning: alert.level != "statement")
        }
        func closure(_ road: Road) {
            let feet = "\(road.feet.formatted()) ft"
            let word = Self.word(road.closure)
            let from = road.stations.isEmpty ? "" : " from \(road.stations.joined(separator: ", "))"
            let wayIn = road.isOnWayIn ? "Way in\(from)" : ""
            let until = road.until.map { "until \(clock($0))" } ?? ""
            // (the distance first: a long street name is cut at its end)
            add(.road, "\(feet) · \(road.road.isEmpty ? word : road.road)",
                [age(roads?.checked, Self.oldReading), road.road.isEmpty ? "" : word, wayIn, until],
                more: [Self.in24Hours(road.text), road.isOnWayIn ? "On the way in\(from)" : "", "\(feet) from the call",
                       road.updated.map { "Updated \(clock($0))" } ?? "", age(roads?.checked, Self.oldReading)])
        }
        func railroad(_ line: Beside) { add(.rail, "Railroad \(line.feet) ft: \(line.name)", [line.note]) }
        // (a kept answer may hold what has ended since)
        let inForce = (alerts ?? []).filter { $0.until.map { $0 > now } ?? true }
        let closures = (roads?.items ?? []).filter { $0.until.map { $0 > now } ?? true }
        let isMinor = { (alert: Alert) in alert.level == "advisory" || alert.level == "statement" }
        let isThirdRail = { (line: Beside) in line.note.localizedCaseInsensitiveContains("third rail") }
        // A closed road and a live rail come before an advisory.
        inForce.filter { !isMinor($0) }.forEach(alert)
        closures.filter { $0.closure == "full" }.forEach(closure)
        rail.filter(isThirdRail).forEach(railroad)
        inForce.filter(isMinor).forEach(alert)
        closures.filter { $0.closure != "full" }.forEach(closure)
        // (some closures listed must not read as all of them)
        if !closures.isEmpty, roads?.wayInChecked == false { add(.road, "Drive in not checked yet", [], warning: false) }
        rail.filter { !isThirdRail($0) }.forEach(railroad)
        for line in highways { add(.highway, "Highway \(line.feet) ft: \(line.name)", []) }
        if let weather {
            var parts: [String] = []
            if let temperature = weather.temperature, !weather.concern.isEmpty {
                let name = switch weather.concern {
                case "freezing": "Freezing "
                case "heat": "Heat "
                default: ""
                }
                parts.append("\(name)\(temperature)°F")
            }
            if !weather.precipitation.isEmpty { parts.append(weather.precipitation) }
            if Self.isStrong(weather), let wind = Self.wind(weather, withGusts: true) { parts.append(wind) }
            if !parts.isEmpty { add(.weather, parts.joined(separator: " · "), [age(weather.at, Self.oldWeather)]) }
        }
        return lines
    }

    /// What is only worth knowing, in one quiet line: who reported no closure (never that the way is clear), and a
    /// light wind. nil when there is nothing.
    public func quietLine(now: Date, calendar: Calendar = .current) -> String? {
        func aged(_ text: String, _ read: Date?, _ limit: TimeInterval) -> String {
            guard let read, now.timeIntervalSince(read) > limit else { return text }
            return "\(text), as of \(Self.time(read, now: now, calendar: calendar))"
        }
        var parts: [String] = []
        if let roads, roads.items.isEmpty, roads.wayInChecked, !roads.sources.isEmpty {
            parts.append(aged("No closures reported by \(roads.sources.joined(separator: ", "))", roads.checked, Self.oldReading))
        } else if roads?.items.isEmpty != false {
            // (with the drive in not looked at yet, "none" would say more than is known)
            parts.append("Road closures not known")
        }
        if let weather, !Self.isStrong(weather), let wind = Self.wind(weather, withGusts: false) {
            parts.append(aged(wind, weather.at, Self.oldWeather))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func isStrong(_ weather: Weather) -> Bool { (weather.windMph ?? 0) >= strongWind || (weather.gustMph ?? 0) >= strongGust }

    /// "Wind NW 6 mph", the direction it blows from.
    private static func wind(_ weather: Weather, withGusts: Bool) -> String? {
        let from = weather.windFrom.isEmpty ? "" : " \(weather.windFrom)"
        let gusts = withGusts ? weather.gustMph.map { ", gusts \($0)" } ?? "" : ""
        return switch weather.windMph {
        case 0: "Wind calm\(gusts)"
        case let speed?: "Wind\(from) \(speed) mph\(gusts)"
        case nil: weather.gustMph.map { "Wind\(from) gusts \($0) mph" }
        }
    }

    private static func word(_ closure: String) -> String {
        switch closure {
        case "full": "Road closed"
        case "ramp": "Ramp closed"
        case "lanes": "Lanes closed"
        case "alternating": "Alternating traffic"
        case "detour": "Detour"
        case "": "Road work"
        default: closure.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// The hub's sentences may say "3:00 PM": it is 15:00 on the radio and everywhere else here.
    static func in24Hours(_ text: String) -> String {
        text.replacing(/\b(1[0-2]|0?[1-9])(?::([0-5][0-9]))?\s*([AaPp])(?:\.[Mm]\.|[Mm]\b)/) { match in
            let hour = Int(match.1)! % 12 + (match.3.lowercased() == "p" ? 12 : 0)
            return "\(hour < 10 ? "0" : "")\(hour):\(match.2 ?? "00")"
        }
    }

    /// "15:16" today, "Sat 15:16" within days of it, else "Oct 18 15:16" (a weekday alone would read as the next one):
    /// 24-hour, as it is said on the radio.
    private static func time(_ date: Date, now: Date, calendar: Calendar) -> String {
        let clock: Date.FormatString = "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
        let style = Date.VerbatimFormatStyle(format: clock, timeZone: calendar.timeZone, calendar: calendar)
        guard !calendar.isDate(date, inSameDayAs: now) else { return date.formatted(style) }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        let format: Date.FormatString = abs(days) < 6 ? "\(weekday: .abbreviated)" : "\(month: .abbreviated) \(day: .defaultDigits)"
        let day = Date.VerbatimFormatStyle(format: format, locale: Locale(identifier: "en_US"), timeZone: calendar.timeZone, calendar: calendar)
        return "\(date.formatted(day)) \(date.formatted(style))"
    }
}

/// How soon to read a call's surroundings again.
public struct SurroundingsPace: Sendable {
    /// Quick looks for a drive in that isn't checked yet: a closure on it mustn't come a minute late.
    static let quickLooks = 4
    private var looked = 0

    public init() {}

    public mutating func pause(isWhole: Bool, outside: Known<Outside>?) -> Duration {
        guard isWhole else { return .seconds(5) }
        guard case .known(let outside)? = outside, outside.roads?.wayInChecked == false else {
            looked = 0
            return .seconds(60)
        }
        looked += 1
        return .seconds(looked <= Self.quickLooks ? 5 : 60)
    }
}

extension Outside {
    init(_ answer: Components.Schemas.Around) {
        let date = { (seconds: Double) in Date(timeIntervalSince1970: seconds) }
        weather = answer.weather.map { w in
            Weather(
                at: date(w.observedAt), windMph: w.wind?.mph, gustMph: w.wind?.gustMph, windFrom: w.wind?.from ?? "",
                temperature: w.tempF, concern: w.tempConcern ?? "", precipitation: w.precipitation ?? "")
        }
        alerts = answer.alerts.map { $0.items.map { Alert(event: $0.event, level: $0.level, until: $0.until.map(date), starts: $0.starts.map(date)) } }
        alertsChecked = answer.alerts.map { date($0.checkedAt) }
        roads = answer.roads.map { r in
            Roads(
                checked: r.checkedAt.map(date), sources: r.sources, wayInChecked: r.wayInChecked,
                items: r.items.map { Road(text: $0.text, closure: $0.closure, road: $0.road, until: $0.until.map(date), updated: $0.updated.map(date), isOnWayIn: $0._where == "way_in", stations: $0.stations, feet: $0.distanceFt) })
        }
        rail = answer.rail?.items.map { Beside(name: $0.name, feet: $0.distanceFt, note: $0.note) } ?? []
        highways = answer.highways?.items.map { Beside(name: $0.name, feet: $0.distanceFt, note: "") } ?? []
    }
}

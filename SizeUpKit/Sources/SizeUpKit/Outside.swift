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
    }

    public struct Road: Hashable, Sendable {
        public let text: String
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
}

extension Outside {
    /// An observation is hourly; the other sources are read every few minutes.
    static let oldWeather: TimeInterval = 75 * 60
    static let oldReading: TimeInterval = 30 * 60

    /// What there is to say at `now`, by the hub's clock. Empty when there is nothing: the screen then shows nothing.
    public func lines(now: Date, calendar: Calendar = .current) -> [OutsideLine] {
        var lines: [OutsideLine] = []
        func add(_ kind: OutsideLine.Kind, _ text: String, _ detail: [String], warning: Bool = true) {
            lines.append(.init(id: "\(lines.count)", kind: kind, text: text, detail: detail.filter { !$0.isEmpty }.joined(separator: " · "), isWarning: warning))
        }
        func age(_ read: Date?, _ limit: TimeInterval) -> String {
            guard let read, now.timeIntervalSince(read) > limit else { return "" }
            return "As of \(Self.time(read, now: now, calendar: calendar))"
        }
        for alert in alerts ?? [] {
            let until = alert.until.map { " until \(Self.time($0, now: now, calendar: calendar))" } ?? ""
            add(.alert, alert.event + until, [age(alertsChecked, Self.oldReading)], warning: alert.level != "statement")
        }
        for road in roads?.items ?? [] {
            let from = road.stations.isEmpty ? "" : " from \(road.stations.joined(separator: ", "))"
            let where_ = road.isOnWayIn ? "On the way in\(from)" : "\(road.feet.formatted()) ft from the call"
            add(.road, road.text, [where_, age(roads?.checked, Self.oldReading)])
        }
        for line in rail { add(.rail, "Railroad \(line.feet) ft: \(line.name)", [line.note]) }
        for line in highways { add(.highway, "Highway \(line.feet) ft: \(line.name)", []) }
        if let weather { Self.weatherLine(weather).map { add(.weather, $0.text, [age(weather.at, Self.oldWeather)], warning: $0.isWarning) } }
        return lines
    }

    /// What is said of the roads when there is no closure to show: who reported none, never that the way is clear.
    public func roadsNote(now: Date, calendar: Calendar = .current) -> String? {
        guard let roads else { return "Road closures not known" }
        // (with the drive in not looked at yet, "none" would say more than is known; the app asks again)
        guard roads.items.isEmpty, roads.wayInChecked, !roads.sources.isEmpty else { return nil }
        let note = "No closures reported by \(roads.sources.joined(separator: ", "))"
        guard let read = roads.checked, now.timeIntervalSince(read) > Self.oldReading else { return note }
        return "\(note), as of \(Self.time(read, now: now, calendar: calendar))"
    }

    private static func weatherLine(_ weather: Weather) -> (text: String, isWarning: Bool)? {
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
        let isWarning = !parts.isEmpty
        let from = weather.windFrom.isEmpty ? "" : " from \(weather.windFrom)"
        let gusts = weather.gustMph.map { "gusts \($0)" }
        switch weather.windMph {
        case 0: parts.append(["Wind calm", gusts].compactMap(\.self).joined(separator: ", "))
        case let speed?: parts.append(["Wind \(speed) mph\(from)", gusts].compactMap(\.self).joined(separator: ", "))
        case nil: if let gust = weather.gustMph { parts.append("Wind gusts \(gust) mph\(from)") }
        }
        return parts.isEmpty ? nil : (parts.joined(separator: " · "), isWarning)
    }

    /// "15:16" today, else "Sat 15:16": 24-hour, as it is said on the radio.
    private static func time(_ date: Date, now: Date, calendar: Calendar) -> String {
        let clock: Date.FormatString = "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
        let style = Date.VerbatimFormatStyle(format: clock, timeZone: calendar.timeZone, calendar: calendar)
        guard !calendar.isDate(date, inSameDayAs: now) else { return date.formatted(style) }
        let day = Date.VerbatimFormatStyle(format: "\(weekday: .abbreviated)", locale: Locale(identifier: "en_US"), timeZone: calendar.timeZone, calendar: calendar)
        return "\(date.formatted(day)) \(date.formatted(style))"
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
        alerts = answer.alerts.map { $0.items.map { Alert(event: $0.event, level: $0.level, until: $0.until.map(date)) } }
        alertsChecked = answer.alerts.map { date($0.checkedAt) }
        roads = answer.roads.map { r in
            Roads(
                checked: r.checkedAt.map(date), sources: r.sources, wayInChecked: r.wayInChecked,
                items: r.items.map { Road(text: $0.text, isOnWayIn: $0._where == "way_in", stations: $0.stations, feet: $0.distanceFt) })
        }
        rail = answer.rail?.items.map { Beside(name: $0.name, feet: $0.distanceFt, note: $0.note) } ?? []
        highways = answer.highways?.items.map { Beside(name: $0.name, feet: $0.distanceFt, note: "") } ?? []
    }
}

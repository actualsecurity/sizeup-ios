import Foundation
#if os(iOS)
import ActivityKit
#endif

/// Everything the lock screen says of a call. Anyone can read a lock screen, so it is the call's type and address, as an
/// alert shows them, and nothing about anyone: no names, no notes, nothing heard on the radio.
///
/// Times are seconds since 1970, so that a push from the hub can fill one in later.
public struct LockedCall: Codable, Hashable, Sendable {
    /// A mayday, an emergency button or an aircraft emergency that isn't over.
    public struct Alarm: Codable, Hashable, Sendable {
        /// "MAYDAY · FG1". Fixed words and the channel.
        public var words: String
        public var isDrill: Bool
        public init(words: String, isDrill: Bool) { (self.words, self.isDrill) = (words, isDrill) }
    }

    public var type, address: String
    public var isEmergency: Bool
    /// When the call came in, and the hub's clock when this was last read there.
    public var opened, asOf: Double
    /// The person's own answer, as the app words it; nil when they have given none.
    public var answer: String?
    /// How many are coming or there; nil when that isn't known.
    public var coming: Int?
    public var alarm: Alarm?

    public init(type: String, address: String, isEmergency: Bool, opened: Double, asOf: Double,
                answer: String? = nil, coming: Int? = nil, alarm: Alarm? = nil) {
        (self.type, self.address, self.isEmergency, self.opened, self.asOf) = (type, address, isEmergency, opened, asOf)
        (self.answer, self.coming, self.alarm) = (answer, coming, alarm)
    }

    /// Where a tap on the lock screen goes: the app, on this call.
    public static func link(to call: String) -> URL? {
        call.addingPercentEncoding(withAllowedCharacters: .alphanumerics).flatMap { URL(string: "\(scheme):\($0)") }
    }

    /// The call a tapped link is for; nil when it isn't one of these.
    public static func call(in link: URL) -> String? {
        guard link.scheme == scheme else { return nil }
        let id = link.absoluteString.dropFirst(scheme.count + 1)
        return id.isEmpty ? nil : String(id).removingPercentEncoding
    }

    private static let scheme = "sizeup-call"

    /// Which of the cards iOS lists is this call's: by its call, not the first one, which may be another's on its way out.
    public static func card(of call: String, among cards: [(id: String, call: String, isUp: Bool)], ending: Set<String>) -> String? {
        cards.first { $0.call == call && $0.isUp && !ending.contains($0.id) }?.id
    }
}

#if os(iOS)
/// One call's Live Activity.
public struct CallAttributes: ActivityAttributes {
    public typealias ContentState = LockedCall
    /// The hub's id of the call.
    public let call: String
    public init(call: String) { self.call = call }
}
#endif

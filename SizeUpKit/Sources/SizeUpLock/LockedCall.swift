import Foundation
#if os(iOS)
import ActivityKit
#endif

/// Everything the lock screen says of one call. Anyone can read a lock screen, so it is the call's type and address, as
/// an alert shows them, and nothing about anyone: no names, no notes, nothing heard on the radio.
///
/// Times are seconds since 1970, so that a push from the hub can fill one in later.
public struct LockedCall: Codable, Hashable, Sendable {
    public var id, type, address: String
    public var isEmergency: Bool
    /// When the call came in; 0 when that isn't known, and then no time is shown.
    public var opened: Double
    /// The person's own answer, as the app words it; empty when they have given none, nil when that isn't known.
    public var answer: String?
    /// How many are coming or there; nil when that isn't known.
    public var coming: Int?
    /// The person said they are on their way to it, or there.
    public var isGoing: Bool
    /// The rigs on scene or responding, in the hub's words; only a push from it says them.
    public var rigs: String?

    public init(id: String, type: String, address: String, isEmergency: Bool, opened: Double,
                answer: String? = nil, coming: Int? = nil, isGoing: Bool = false, rigs: String? = nil) {
        (self.id, self.type, self.address, self.isEmergency, self.opened) = (id, type, address, isEmergency, opened)
        (self.answer, self.coming, self.isGoing, self.rigs) = (answer, coming, isGoing, rigs)
    }

    /// A push may leave out, or send null for, anything but the id and the type: iOS drops a whole update that can't be
    /// read. A field added later must be one that may be missing; one this version doesn't know is ignored.
    public init(from decoder: any Decoder) throws {
        let call = try decoder.container(keyedBy: CodingKeys.self)
        id = try call.decode(String.self, forKey: .id)
        type = try call.decode(String.self, forKey: .type)
        address = try call.decodeIfPresent(String.self, forKey: .address) ?? ""
        isEmergency = try call.decodeIfPresent(Bool.self, forKey: .isEmergency) ?? false
        opened = try call.decodeIfPresent(Double.self, forKey: .opened) ?? 0
        answer = try call.decodeIfPresent(String.self, forKey: .answer)
        coming = try call.decodeIfPresent(Int.self, forKey: .coming)
        isGoing = try call.decodeIfPresent(Bool.self, forKey: .isGoing) ?? false
        rigs = try call.decodeIfPresent(String.self, forKey: .rigs)
    }

    /// The hub's test of the card says so in front of each call's type (cut to 60 characters, prefix and all).
    public static let testPrefix = "TEST · "
    public var isTest: Bool { type.hasPrefix(Self.testPrefix) }
    /// The type without that.
    public var plainType: String { isTest ? String(type.dropFirst(Self.testPrefix.count)) : type }

    /// Where a tap on the lock screen goes: the app, on this call.
    public static func link(to call: String) -> URL? {
        call.addingPercentEncoding(withAllowedCharacters: .alphanumerics).flatMap { URL(string: "\(scheme):\($0)") }
    }

    /// The app, on the list of calls.
    public static let listLink = URL(string: "\(scheme):")!

    /// The call a tapped link is for, empty for the list of calls; nil when it isn't one of these links.
    public static func call(in link: URL) -> String? {
        guard link.scheme == scheme else { return nil }
        return String(link.absoluteString.dropFirst(scheme.count + 1)).removingPercentEncoding
    }

    private static let scheme = "sizeup-call"
}

/// The one card for all the open calls: the first two, and how many more there are.
public struct LockedCard: Codable, Hashable, Sendable {
    /// A mayday, an emergency button or an aircraft emergency that isn't over.
    public struct Alarm: Codable, Hashable, Sendable {
        /// "MAYDAY · FG1". Fixed words and the channel.
        public var words: String
        public var isDrill: Bool
        public init(words: String, isDrill: Bool) { (self.words, self.isDrill) = (words, isDrill) }
        public init(from decoder: any Decoder) throws {
            let alarm = try decoder.container(keyedBy: CodingKeys.self)
            words = try alarm.decode(String.self, forKey: .words)
            isDrill = try alarm.decodeIfPresent(Bool.self, forKey: .isDrill) ?? false
        }
    }

    /// In the card's order.
    public var calls: [LockedCall]
    public var more: Int
    /// The hub's clock when the calls were last read there.
    public var asOf: Double
    public var alarm: Alarm?
    /// Calls the person is not coming to, and whether each was an emergency when they said so.
    public var declined: [String: Bool]

    public init(calls: [LockedCall], more: Int = 0, asOf: Double, alarm: Alarm? = nil, declined: [String: Bool] = [:]) {
        (self.calls, self.more, self.asOf, self.alarm, self.declined) = (calls, more, asOf, alarm, declined)
    }

    public var open: Int { calls.count + more }

    // MARK: what the card says

    /// One call is the whole card; two or more are a row each.
    public var isSingle: Bool { open == 1 }
    /// With a mayday over two rows, each call's answer moves up beside its type.
    public var isTight: Bool { !isSingle && alarm != nil }
    /// A test pushed while no call is open: one line "TEST", of nowhere and no time. Never a call.
    public var isBareTest: Bool {
        guard open == 1, let call = calls.first else { return false }
        return call.type == "TEST" && call.address.isEmpty && call.opened == 0
    }
    /// The card is showing the hub's test, over the calls there are or alone.
    public var isTest: Bool { isBareTest || calls.contains(where: \.isTest) }
    public var moreWords: String? { more > 0 ? "+ \(more) more \(more == 1 ? "call" : "calls")" : nil }

    /// Under a call: the person's answer and how many are coming. A row of several says when there is no answer.
    public func answers(_ call: LockedCall) -> String {
        let mine = call.answer.flatMap { $0.isEmpty ? (isSingle ? nil : "Not answered") : $0 }
        return [mine, call.coming.map { "\($0) coming" }].compactMap(\.self).joined(separator: " · ")
    }

    /// At once, without a read, when the person says "Not coming": the card with that call off it. Nil when it isn't on
    /// it, or when only a read can say what would take its place.
    public func declining(_ id: String) -> LockedCard? {
        guard let row = calls.firstIndex(where: { $0.id == id }), calls.count > 1 || more == 0 else { return nil }
        var card = self
        card.declined[id] = card.calls.remove(at: row).isEmergency
        return card
    }

    /// A card from before cards named their calls, given the name it was started with.
    public func naming(_ call: String) -> LockedCard {
        var card = self
        if !isBareTest, card.calls.count == 1, card.calls[0].id.isEmpty { card.calls[0].id = call }
        return card
    }

    private enum CodingKeys: String, CodingKey { case calls, more, asOf, alarm, declined }
    /// A card left by the version before this one: one call, with no id.
    private enum Old: String, CodingKey { case type, address, isEmergency, opened, answer, coming }

    public init(from decoder: any Decoder) throws {
        let card = try decoder.container(keyedBy: CodingKeys.self)
        asOf = try card.decode(Double.self, forKey: .asOf)
        alarm = try card.decodeIfPresent(Alarm.self, forKey: .alarm)
        more = try card.decodeIfPresent(Int.self, forKey: .more) ?? 0
        declined = try card.decodeIfPresent([String: Bool].self, forKey: .declined) ?? [:]
        if let calls = try card.decodeIfPresent([LockedCall].self, forKey: .calls) {
            self.calls = calls
        } else {
            let old = try decoder.container(keyedBy: Old.self)
            calls = [LockedCall(
                id: "", type: try old.decode(String.self, forKey: .type), address: try old.decode(String.self, forKey: .address),
                isEmergency: try old.decode(Bool.self, forKey: .isEmergency), opened: try old.decode(Double.self, forKey: .opened),
                answer: try old.decodeIfPresent(String.self, forKey: .answer), coming: try old.decodeIfPresent(Int.self, forKey: .coming))]
        }
    }

    /// Whether to put this in place of the one that is up. Never an older read; a newer one with nothing else new only
    /// now and then, for the age it shows.
    public func replaces(_ old: LockedCard, isLeaving: Bool = false) -> Bool {
        guard asOf >= old.asOf else { return false }
        var same = self
        same.asOf = old.asOf
        return same != old || asOf - old.asOf >= (isLeaving ? 1 : 30)
    }
}

#if os(iOS)
/// The Live Activity.
public struct CallAttributes: ActivityAttributes {
    public typealias ContentState = LockedCard
    /// The call it was started for. (A card from the version before this one says its call only here.)
    public let call: String
    public init(call: String) { self.call = call }
}
#endif

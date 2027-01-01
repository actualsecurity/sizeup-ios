import Foundation
import Observation
import SizeUpAPI

/// An address or a named place the search found.
public struct FoundPlace: Hashable, Sendable, Identifiable {
    /// The hub's, to ask about it with. Not for keeping: an old one may no longer be read.
    public let id: String
    public let label: String
    /// A named place's street address; empty for the other kinds.
    public let detail: String
    public let town: String
    public let point: Point
    /// The point is estimated from the neighbouring house numbers: what is around it is around an estimate.
    public let isApproximate: Bool

    init(_ place: Components.Schemas.Place) {
        (id, label, detail, town, isApproximate) = (place.id, place.label, place.detail, place.town, place.approximate)
        point = Point(latitude: place.lat, longitude: place.lon)
    }

    /// Under the name: "200 Example Ave, Exampleton".
    public var whereabouts: String { [detail, town].filter { !$0.isEmpty }.joined(separator: ", ") }
}

public struct FoundPlaces: Equatable, Sendable {
    public let places: [FoundPlace]
    /// Nothing is shown because only a street was named.
    public let needsNumber: Bool
}

/// A place's size-up: what a call there would show, with no call.
public struct PlaceSizeUp: Sendable {
    public let place: FoundPlace
    /// The notes, points and address, as a call's screen takes them. It is no call: it has no type, units or time.
    public let call: SizeUp
    public let around: Surroundings
    /// The notes or the pre-plan couldn't be read this time: there may be some.
    public let isNotesUnread: Bool

    /// The notices up at the building couldn't be read this time: ask again.
    public internal(set) var isNoticesUnread = false
    public var isWhole: Bool { !isNotesUnread && !isNoticesUnread && around.isWhole }

    /// This answer, with the last good one in place of what couldn't be read this time.
    public func keeping(_ last: PlaceSizeUp?) -> PlaceSizeUp {
        guard let last else { return self }
        var kept = isNotesUnread ? last.call : call
        kept.placeNotices = isNoticesUnread ? last.call.placeNotices : call.placeNotices
        var next = PlaceSizeUp(place: place, call: kept, around: around.keeping(last.around), isNotesUnread: isNotesUnread)
        next.isNoticesUnread = isNoticesUnread
        return next
    }

    public var noteCount: Int { call.buildingCounts(around).notes }
    public var documentCount: Int { call.buildingCounts(around).documents }

    public init(place: FoundPlace, call: SizeUp, around: Surroundings, isNotesUnread: Bool) {
        (self.place, self.call, self.around, self.isNotesUnread) = (place, call, around, isNotesUnread)
    }
}

extension SizeUp {
    /// What the Building tab holds to read, on a call and on a looked-up place alike: the notes that aren't up with the
    /// hazards, and the site documents.
    public func buildingCounts(_ around: Surroundings?) -> (notes: Int, documents: Int) {
        let documents = if case .known(let listed)? = around?.documents { listed.count } else { 0 }
        return (facts.values.joined().count { !$0.isHighPriority }, documents)
    }
}

/// What can't wait while something else is read over the whole screen: a mayday or emergency, and a call that has come in.
public struct Pressing: Equatable, Sendable {
    public let urgent: Set<Alarm.ID>
    /// The calls open now; a notice is none.
    public let calls: Set<SizeUp.ID>

    public init(urgent: Set<Alarm.ID>, calls: [SizeUp]) {
        (self.urgent, self.calls) = (urgent, Set(calls.calls.map(\.id)))
    }

    /// Something is here that wasn't before: what is being read makes way.
    public func interrupts(_ before: Pressing) -> Bool { !urgent.isSubset(of: before.urgent) || !calls.isSubset(of: before.calls) }
}

extension [SizeUp] {
    /// The calls that have come since `seen` was taken; never a notice.
    public func calls(since seen: Set<SizeUp.ID>) -> [SizeUp] { calls.filter { !seen.contains($0.id) } }
}

/// What asking about a place came to.
public enum PlaceAnswer: Sendable {
    case found(PlaceSizeUp)
    /// This person has opened as many places as they may for now.
    case limit(until: Date)
    /// The place can't be read any more: search again.
    case gone
}

extension HubClient {
    /// Whether the hub lets places be looked up.
    public func servesLookUp() async throws(HubFailure) -> Bool {
        switch try await reaching({ try await api.getMeta() }) {
        case .ok(let ok): return try reading { try ok.body.json }.features.additionalProperties["lookup"] == true
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func places(_ text: String) async throws(HubFailure) -> FoundPlaces {
        switch try await reaching({ try await api.searchPlaces(query: .init(q: text)) }) {
        case .ok(let ok):
            let found = try reading { try ok.body.json }
            return FoundPlaces(places: found.items.map(FoundPlace.init), needsNumber: found.numberNeeded)
        case .unauthorized: throw .signInNeeded
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .badRequest: throw .unexpected
        case .default(let status, _): throw status == 404 ? .notServed : status == 403 ? .notAllowed : HubFailure(status: status)
        }
    }

    public func placeSizeUp(_ id: String, now: Date = .now) async throws(HubFailure) -> PlaceAnswer {
        // (how long the hub says to wait comes back on the side)
        let note = RetryNote()
        let asked: Result<Operations.GetPlaceSizeUp.Output, HubFailure> = await RetryNote.$current.withValue(note) {
            do throws(HubFailure) { return .success(try await reaching { try await api.getPlaceSizeUp(query: .init(id: id)) }) }
            catch { return .failure(error) }
        }
        let answer = try asked.get()
        switch answer {
        case .ok(let ok): return .found(PlaceSizeUp(try reading { try ok.body.json }))
        case .notFound: return .gone
        case .tooManyRequests:
            // (a short wait is the app's to sit out; a long one is the person's to be told)
            guard let seconds = note.seconds, seconds > 15 else { throw .busy }
            return .limit(until: now.addingTimeInterval(seconds))
        case .unauthorized: throw .signInNeeded
        case .serviceUnavailable: throw .busy
        case .notModified: throw .unexpected
        case .default(let status, _): throw status == 403 ? .notAllowed : HubFailure(status: status)
        }
    }
}

extension PlaceSizeUp {
    init(_ answer: Components.Schemas.PlaceSizeUp, names: Names = .bundled) {
        let found = FoundPlace(answer.place)
        var around = Surroundings(hydrants: answer.hydrants, building: answer.building, history: answer.history,
                                  failed: answer.failed, serverTime: answer.serverTime, names: names)
        around.documents = Known(answer.documents, "documents", failed: answer.failed) { SiteDocument.listed($0) }
        around.buildings = answer.outlineIds
        self.init(place: found,
                  call: SizeUp(at: found, notes: answer.premise ?? [], points: answer.preplan ?? [],
                               notices: answer.placeNotices ?? [], asOf: answer.serverTime),
                  around: around,
                  isNotesUnread: answer.premise == nil || answer.preplan == nil)
        isNoticesUnread = answer.failed.contains("notices")
    }
}

/// Search as you type: asks after a pause, from 3 characters on, and only the answer to what is typed now is shown.
@Observable @MainActor
public final class PlaceFinder {
    public enum Answer: Equatable, Sendable {
        /// Too little typed to ask.
        case waiting
        case searching
        case found(FoundPlaces)
        case failed(HubFailure)
    }

    public static let shortest = 3, longest = 80
    /// Between one failed ask and the next: twice as long each time, up to this.
    static let longestPause = Duration.seconds(30)

    public var text = ""
    /// Of what was typed last; while the next is being asked, still the one before.
    public private(set) var answer = Answer.waiting

    private let ask: @Sendable (String) async throws(HubFailure) -> FoundPlaces
    private let pause, again: Duration

    public init(pause: Duration = .milliseconds(300), again: Duration = .seconds(2),
                ask: @escaping @Sendable (String) async throws(HubFailure) -> FoundPlaces) {
        (self.pause, self.again, self.ask) = (pause, again, ask)
    }

    private var query: String { String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(Self.longest)) }

    static func wait(after last: Duration) -> Duration { min(last * 2, longestPause) }

    /// Run again, and the last run cancelled, whenever `text` changes.
    public func look() async {
        let asked = query
        guard asked.count >= Self.shortest else { return answer = .waiting }
        if case .found = answer {} else { answer = .searching }
        do { try await Task.sleep(for: pause) } catch { return }
        var wait = again
        while !Task.isCancelled, asked == query {
            do throws(HubFailure) {
                let found = try await ask(asked)
                if !Task.isCancelled, asked == query { answer = .found(found) }
                return
            } catch {
                guard !Task.isCancelled, asked == query else { return }
                answer = .failed(error)
                guard error == .busy || error == .unreachable else { return }
            }
            do { try await Task.sleep(for: wait) } catch { return }
            wait = Self.wait(after: wait)
        }
    }
}
